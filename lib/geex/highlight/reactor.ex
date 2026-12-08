defmodule Geex.Highlight.Reactor do
  @moduledoc """
  The capability **reactor** for syntax highlighting — one process per buffer
  ([ADR-0022](../../../doc/adr/0022-capability-reactor.md)).

  It subscribes to the buffer's change stream (the post-dispatch emit, ADR-0022)
  and turns each change into an **async, coalesced, latest-wins** highlight pass:
  the actual `Geex.Highlight.overlay/3` call runs in a throwaway task, so the buffer
  and the command path **never wait** on highlighting, and at most one pass is in
  flight (a burst of keystrokes collapses to one re-highlight of the newest text).
  The resulting spans are a **view-local overlay** kept in this process, with the byte ranges
  a background is drawn under (geex's TypeScript query's, ADR-0056 §3), split off and merged in
  the same task — read via
  `highlights/1`, never written back through `Dispatch`, never in undo history
  (highlighting has no correctness contract; staleness is free).

  Separate from `Geex.Buffer` for async-by-construction, **crash isolation** (a bad
  grammar kills the reactor, not the buffer — unsaved edits stay safe; it is a
  `:temporary` child and it monitors the buffer, so it follows the buffer's life),
  and separation of concerns.

  Whole-buffer for now; viewport-first and a debounce interval are the tuning
  refinements ADR-0022 leaves open.
  """

  use GenServer, restart: :temporary

  require Logger

  alias Geex.Highlight
  alias Geex.Highlight.{Ranges, Span, SpanIndex}

  @default_timeout_ms 5_000

  ## Public API

  @doc """
  Start a reactor for `buffer` (a pid) highlighting in `language`. Registered by
  buffer in `Geex.Registry`, so a second start for the same buffer is a no-op
  (`{:error, {:already_started, pid}}`).
  """
  def start_link(opts) do
    buffer = Keyword.fetch!(opts, :buffer)
    GenServer.start_link(__MODULE__, opts, name: via(buffer))
  end

  @doc "The running reactor for `buffer`, or `:error`."
  @spec for_buffer(pid()) :: {:ok, pid()} | :error
  def for_buffer(buffer) when is_pid(buffer) do
    case Registry.lookup(Geex.Registry, {:highlight_reactor, buffer}) do
      [{pid, _}] -> {:ok, pid}
      [] -> :error
    end
  end

  @typedoc """
  An overlay: the buffer version it was computed for, the syntax spans, and the background
  ranges (sorted, none overlapping; `[]` for a language with none, ADR-0056 §3).
  """
  @type overlay :: %{
          version: non_neg_integer(),
          spans: [Span.t()],
          ranges: [Ranges.range()]
        }

  @doc """
  The latest highlight overlay (`t:overlay/0`), or `nil` before the first pass completes.
  """
  @spec highlights(GenServer.server()) :: overlay() | nil
  def highlights(reactor), do: GenServer.call(reactor, :highlights)

  @doc """
  The overlay to **paint** — the optimistically-shifted overlay if one is live (a recent
  edit whose exact re-highlight hasn't landed yet), else the exact `highlights/1` result.
  Every edit — forward, undo, or redo — carries a byte footprint and advances the buffer's
  monotonic `seq` ([ADR-0031](`e:doc/adr/0031-undo-redo-history-operations.md`)), so the
  shifted overlay stays the freshest one and there is no special undo case. Use this from the
  render loop; use `highlights/1`/`await/3` when the *exact* overlay is wanted.
  """
  @spec render(GenServer.server()) :: overlay() | nil
  def render(reactor), do: GenServer.call(reactor, :render)

  @doc """
  `render/1`'s overlay with only the spans and the ranges that overlap bytes `[from, to)`: what
  a frame paints. The reactor indexes each overlay once (`Geex.Highlight.SpanIndex` for the
  spans, `Geex.Highlight.Ranges.index/1` for the ranges, apart, so a long range never widens
  the spans' look-up, ADR-0056 §3), so a frame gets the window by binary search, in this
  process, and copies only that (ADR-0035).
  """
  @spec render(GenServer.server(), non_neg_integer(), non_neg_integer()) :: overlay() | nil
  def render(reactor, from, to), do: GenServer.call(reactor, {:render, from, to})

  @doc """
  Subscribe `pid` (default: caller) to **overlay-ready** notifications. After each
  completed pass the reactor sends the subscriber:

      {:geex_highlights, buffer, version}

  so an event-driven consumer (the editor loop) repaints when fresh colours land
  rather than polling. Returns the current overlay (or `nil`) so the subscriber
  can paint immediately and then receive updates. The subscriber is monitored and
  dropped on exit.
  """
  @spec subscribe(GenServer.server(), pid()) :: overlay() | nil
  def subscribe(reactor, pid \\ self()), do: GenServer.call(reactor, {:subscribe, pid})

  @doc """
  Stop sending overlay-ready notifications to `pid` — drops its subscription and the
  reactor's monitor of it. Fire-and-forget; a no-op for a pid that is not subscribed.
  Used by `Geex.Loop` when it re-attaches to another buffer.
  """
  @spec unsubscribe(GenServer.server(), pid()) :: :ok
  def unsubscribe(reactor, pid \\ self()), do: GenServer.cast(reactor, {:unsubscribe, pid})

  @doc """
  Block until the reactor has an overlay for buffer version `>= min_version` (or
  `timeout_ms` elapses). Polls `highlights/1` — for tests and callers that want to
  observe a specific edit's highlighting. Returns `{:ok, overlay}` or
  `{:error, :timeout}`. The default wait is long (10 s): it returns as soon as the overlay is
  there, and a first pass compiles a grammar, which on a loaded machine took over the 1 s this
  once allowed.
  """
  @spec await(GenServer.server(), non_neg_integer(), non_neg_integer()) ::
          {:ok, map()} | {:error, :timeout}
  def await(reactor, min_version, timeout_ms \\ 10_000) do
    deadline = System.monotonic_time(:millisecond) + timeout_ms
    do_await(reactor, min_version, deadline)
  end

  defp do_await(reactor, min_version, deadline) do
    case highlights(reactor) do
      %{version: v} = overlay when v >= min_version ->
        {:ok, overlay}

      _ ->
        if System.monotonic_time(:millisecond) >= deadline do
          {:error, :timeout}
        else
          Process.sleep(5)
          do_await(reactor, min_version, deadline)
        end
    end
  end

  @doc """
  Start highlighting `buffer` (path-derived language) **if** the `:start_highlight`
  gate is on — the `Geex.Session.open_file/1` hook, mirroring `Geex.Reconcile.watch/1`.
  A no-op when gated off, when the language is unsupported, or when a reactor is
  already running for the buffer.
  """
  @spec watch(pid(), String.t()) :: :ok
  def watch(buffer, path) when is_pid(buffer) and is_binary(path) do
    if Application.get_env(:geex, :start_highlight, false) do
      with {:ok, lang} <- Highlight.language_for_path(path),
           :error <- for_buffer(buffer) do
        Geex.Highlight.ReactorSupervisor.start_reactor(buffer, lang)
      end
    end

    :ok
  end

  @doc """
  Re-evaluate highlighting after a buffer is re-keyed to `path` (a rename,
  ADR-0019): stop any reactor running for `buffer`, then `watch/2` the new path —
  so the grammar follows the new extension (and stops if the new language is
  unsupported). A no-op when gated off. Mirrors `Geex.Reconcile.watch/1` being
  re-called on rename.
  """
  @spec rewatch(pid(), String.t()) :: :ok
  def rewatch(buffer, path) when is_pid(buffer) and is_binary(path) do
    case for_buffer(buffer) do
      {:ok, pid} -> safe_stop(pid)
      :error -> :ok
    end

    watch(buffer, path)
  end

  @doc """
  Stop a reactor, **synchronously releasing its per-buffer registration** so a
  replacement (`rewatch/2`) can register immediately without racing the Registry's
  async monitor cleanup of the dead entry.
  """
  @spec stop(GenServer.server()) :: :ok
  def stop(reactor), do: GenServer.call(reactor, :stop)

  defp safe_stop(pid) do
    stop(pid)
  catch
    :exit, _ -> :ok
  end

  ## GenServer

  @impl true
  def init(opts) do
    buffer = Keyword.fetch!(opts, :buffer)
    lang = Keyword.fetch!(opts, :language)
    timeout = Keyword.get(opts, :timeout_ms, @default_timeout_ms)

    buffer_ref = Process.monitor(buffer)
    {:ok, _version} = Geex.Buffer.subscribe(buffer, self())

    state = %{
      buffer: buffer,
      buffer_ref: buffer_ref,
      lang: lang,
      timeout_ms: timeout,
      result: nil,
      # An optimistically byte-shifted overlay at a version newer than `result`,
      # painted while the async re-highlight for that version is still in flight
      # (so the edited line's tail stays colour-aligned and doesn't flicker). `nil`
      # when `result` is current or the edit's footprint was `:unknown`.
      optimistic: nil,
      subscribers: %{},
      in_flight: nil,
      # An initial pass over already-loaded content, before any edit.
      pending: true,
      pass_counter: 0,
      # The overlay `render/3` last indexed: `{which, version, {SpanIndex, Ranges index}}`,
      # `which` being `:optimistic` or `:result` (each overlay is one per version of its kind).
      index: nil
    }

    {:ok, maybe_start(state)}
  end

  @impl true
  def handle_call(:highlights, _from, state), do: {:reply, state.result, state}

  # The optimistically-shifted overlay if one is live (any edit — forward, undo, or redo — shifts
  # it; ADR-0031 made undo/redo ordinary byte-footprint changes), else the exact result. The
  # buffer's monotonic `seq` keeps "optimistic is the freshest" true even across an undo.
  def handle_call(:render, _from, state), do: {:reply, state.optimistic || state.result, state}

  def handle_call({:render, from, to}, _from, state) do
    {which, overlay} =
      if state.optimistic, do: {:optimistic, state.optimistic}, else: {:result, state.result}

    case overlay do
      nil ->
        {:reply, nil, state}

      %{version: version, spans: spans, ranges: ranges} ->
        index =
          case state.index do
            {^which, ^version, index} -> index
            _ -> {SpanIndex.build(spans), Ranges.index(ranges)}
          end

        {spans_index, ranges_index} = index

        window = %{
          overlay
          | spans: SpanIndex.window(spans_index, from, to),
            ranges: Ranges.window(ranges_index, from, to)
        }

        {:reply, window, %{state | index: {which, version, index}}}
    end
  end

  def handle_call({:subscribe, pid}, _from, state) do
    ref = Process.monitor(pid)
    {:reply, state.result, %{state | subscribers: Map.put(state.subscribers, ref, pid)}}
  end

  # Unregister in-process (we own the registration) before stopping, so the key
  # is free the instant the caller's `stop/1` returns.
  def handle_call(:stop, _from, state) do
    Registry.unregister(Geex.Registry, {:highlight_reactor, state.buffer})
    {:stop, :normal, :ok, state}
  end

  @impl true
  def handle_cast({:unsubscribe, pid}, state) do
    {:noreply, %{state | subscribers: drop_subscriber(state.subscribers, pid)}}
  end

  @impl true
  def handle_info({:geex_buffer_change, buffer, version, footprint}, %{buffer: buffer} = state) do
    {:noreply,
     maybe_start(%{state | pending: true, optimistic: shift_overlay(state, version, footprint)})}
  end

  def handle_info({:pass_result, id, version, result}, %{in_flight: %{id: id, ref: ref}} = state) do
    Process.demonitor(ref, [:flush])

    state =
      case result do
        {:ok, %{spans: spans, ranges: ranges}} ->
          fresh = %{
            state
            | in_flight: nil,
              result: %{version: version, spans: spans, ranges: ranges},
              optimistic: keep_optimistic(state.optimistic, version)
          }

          notify(fresh, version)
          fresh

        {:error, reason} ->
          Logger.debug(
            "geex highlight reactor: pass failed (#{inspect(reason)}); keeping prior overlay"
          )

          %{state | in_flight: nil}
      end

    {:noreply, maybe_start(state)}
  end

  # A result from a superseded pass — ignore.
  def handle_info({:pass_result, _id, _version, _result}, state), do: {:noreply, state}

  # The buffer died — the reactor follows it (no orphaned per-buffer process).
  def handle_info({:DOWN, ref, :process, _pid, _reason}, %{buffer_ref: ref} = state) do
    {:stop, :normal, state}
  end

  # The highlight task died without a result (shouldn't happen — overlay/3 returns
  # tuples, never raises) — drop the pass and re-check.
  def handle_info({:DOWN, ref, :process, _pid, _reason}, %{in_flight: %{ref: ref}} = state) do
    {:noreply, maybe_start(%{state | in_flight: nil})}
  end

  # A subscriber died — drop it from the overlay-notify set.
  def handle_info({:DOWN, ref, :process, _pid, _reason}, %{subscribers: subs} = state)
      when is_map_key(subs, ref) do
    {:noreply, %{state | subscribers: Map.delete(subs, ref)}}
  end

  def handle_info({:DOWN, _ref, :process, _pid, _reason}, state), do: {:noreply, state}

  # Everything else the buffer tells its subscribers (`:geex_buffer_behind`, `_attested`,
  # `_notice`, and whatever comes later) is the loop's business, not ours. Without this the
  # first one crashed the reactor, and it is `:temporary`: the file stayed uncoloured until
  # reopened.
  def handle_info(_msg, state), do: {:noreply, state}

  ## Internal — the latest-wins pass loop

  defp notify(%{subscribers: subs, buffer: buffer}, version) do
    msg = {:geex_highlights, buffer, version}
    Enum.each(Map.values(subs), &send(&1, msg))
  end

  # Byte-shift the freshest overlay we have (optimistic, else exact result) across the
  # edit's `footprint`, tagging it with the new `version` (the buffer's monotonic `seq`) —
  # the optimistic overlay the render loop paints until the exact re-highlight lands. Undo/redo
  # ride this path too (ADR-0031): their footprint is the minimal splice between the pre- and
  # post-revert text, so the overlay shifts in step rather than resetting.
  #
  # `:unknown` footprint (the multi-block `edit` tool) can't be byte-shifted, so we
  # **keep** the prior overlay *at its own version* rather than dropping to `nil`:
  # dropping would regress render to the (possibly much older) exact `result`,
  # misaligning the whole buffer until the next pass; keeping it leaves the prefix
  # before the unknown splice correctly aligned, with only that region stale.
  defp shift_overlay(state, _version, :unknown), do: state.optimistic || state.result

  defp shift_overlay(state, version, footprint) do
    case state.optimistic || state.result do
      %{spans: spans, ranges: ranges} ->
        %{
          version: version,
          spans: Span.shift_all(spans, footprint),
          ranges: Ranges.shift(ranges, footprint)
        }

      nil ->
        nil
    end
  end

  # After an exact pass completes for `version`, keep the optimistic overlay only if it
  # is still *ahead* (more edits arrived while the pass ran); otherwise the exact result
  # has caught up and supersedes it.
  defp keep_optimistic(%{version: ov} = optimistic, version) when ov > version, do: optimistic
  defp keep_optimistic(_optimistic, _version), do: nil

  # Remove every subscription held by `pid` and demonitor it — the explicit
  # counterpart to a subscriber's `:DOWN` cleanup (used on `unsubscribe/2`).
  defp drop_subscriber(subscribers, pid) do
    Enum.reduce(subscribers, subscribers, fn
      {ref, ^pid}, acc ->
        Process.demonitor(ref, [:flush])
        Map.delete(acc, ref)

      {_ref, _other}, acc ->
        acc
    end)
  end

  defp maybe_start(%{in_flight: nil, pending: true} = state), do: start_pass(state)
  defp maybe_start(state), do: state

  # Fetch the freshest buffer text and highlight it in a throwaway task. `pending`
  # is cleared here; any change arriving during the pass sets it again, and the
  # pass-completion handler re-checks — so bursts coalesce to the newest text.
  defp start_pass(state) do
    case safe_snapshot(state.buffer) do
      :down ->
        # Buffer gone; the monitor :DOWN will stop us. Leave state as-is.
        state

      {version, text} ->
        id = state.pass_counter + 1
        parent = self()
        {lang, timeout} = {state.lang, state.timeout_ms}

        pid =
          spawn(fn ->
            # The ranges are split off and merged here, off the reactor and the loop.
            send(parent, {:pass_result, id, version, Highlight.overlay(text, lang, timeout)})
          end)

        ref = Process.monitor(pid)

        %{
          state
          | in_flight: %{id: id, ref: ref, version: version},
            pending: false,
            pass_counter: id
        }
    end
  end

  # The reactor's "version" (the tag on every overlay and in-flight pass) is the buffer's
  # **monotonic `seq`**, NOT `length(history)`: it must keep increasing across an undo (which
  # lowers `length(history)`) so `keep_optimistic`'s "newer = higher" ordering holds (ADR-0031).
  # For a forward-only history the two coincide, so existing version assertions are unaffected.
  defp safe_snapshot(buffer) do
    snap = Geex.Buffer.snapshot(buffer)
    {snap.seq, snap.text}
  catch
    :exit, _ -> :down
  end

  defp via(buffer), do: {:via, Registry, {Geex.Registry, {:highlight_reactor, buffer}}}
end
