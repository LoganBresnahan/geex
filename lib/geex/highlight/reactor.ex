defmodule Geex.Highlight.Reactor do
  @moduledoc """
  The capability **reactor** for syntax highlighting — one process per buffer
  ([ADR-0022](../../../doc/adr/0022-capability-reactor.md)).

  It subscribes to the buffer's change stream (the post-dispatch emit, ADR-0022)
  and turns each change into an **async, coalesced, latest-wins** highlight pass:
  the text is read in a throwaway process, so the buffer and the command path **never
  wait** on highlighting, and at most one pass is in flight (a burst of keystrokes
  collapses to one pass over the newest text). What it finds is a **view-local overlay**
  kept in this process, never written back through `Dispatch`, never in undo history
  (highlighting has no correctness contract; staleness is free).

  What it keeps is the text's syntax (`Geex.Highlight.Syntax`,
  [ADR-0059](../../../doc/adr/0059-keep-the-syntax-tree.md)), not its spans. A pass after an edit
  reads what changed. A frame's spans are asked of the syntax when the frame asks (`render/2`),
  and moved by the edits since the pass (`Geex.Highlight.Optimistic`): so a key and a frame cost
  the screen (BUG-35). And nothing this process does grows with the file, its garbage collections
  included, since a frame waits for those too: a tree is a reference, outside its heap (BUG-45).

  The languages inside a text (the code in a Markdown file) are read around what the last frames
  showed. A frame that comes to one not read yet reads it there and then, if that takes a few
  milliseconds; else it goes without, and the subscribers are told when a fill has read it.

  A grammar reads one text at a time, so files of one language wait for each other: a pass for its
  turn, however long that is, and then it has 5 s. For the languages inside, a pass or a fill waits a
  moment only, and the next fill tries those again.

  Where a text has a syntax error, reading only what changed can, now and then, find other
  colours around the error than reading it all. So a while after the last change such a text is
  read from nothing, and the colours of a text left alone depend on the text only.

  Separate from `Geex.Buffer` for async-by-construction, **crash isolation** (a bad
  grammar kills the reactor, not the buffer — unsaved edits stay safe; it is a
  `:temporary` child and it monitors the buffer, so it follows the buffer's life),
  and separation of concerns.

  One pass that a change came during is followed by the next at once: there is no debounce.
  """

  use GenServer, restart: :temporary

  require Logger

  alias Geex.Highlight
  alias Geex.Highlight.{Injections, Layers, Optimistic, Ranges, Syntax}

  @default_timeout_ms 5_000

  # How long after the last change a text with a syntax error is read from nothing.
  @default_settle_ms 1_000

  # The longest a frame waits for what is over the bytes it shows (a text nested thousands deep
  # can take seconds), and before that for the languages inside that weren't read yet. Both are in
  # the config.
  @default_look_ms 20
  @default_fill_ms 4

  # How long a pass or a fill waits for the parser of a language inside while another file is read
  # with it. What it had no turn for is tried again by the next fill, and between the two the
  # file's own changes are read. In the config too.
  @default_wait_ms 100

  # How many look-ups in a row may take longer than that before the text goes without colours for
  # a while. For how long, the first time, and how often that doubles.
  @late 3
  @default_rest_ms 1_000
  @doublings 6

  # How far around what a frame shows the languages inside are read (bytes), so a page further
  # they are there already, and how far they have to be known for that to wait: read on at every
  # row scrolled, all that is known would be handed to a fill and back for each. And for how many
  # of the last frames: while one is drawn, only the one before has asked for all its panes show.
  @around 4_096
  @enough 2_048
  @frames 2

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
  def for_buffer(buffer) when is_pid(buffer),
    do: Geex.BufferSupervisor.running({:highlight_reactor, buffer})

  @doc """
  The last pass that landed, exactly as it was and whole (`t:Geex.Highlight.Layers.found/0`,
  its version the one of the text it read), or `nil` before the first one. Its spans are looked up
  in the caller, the file's languages inside read all over it first.
  """
  @spec highlights(GenServer.server()) :: Layers.found() | nil
  def highlights(reactor), do: reactor |> overlay() |> exact()

  defp exact(%Optimistic{pass: nil}), do: nil

  defp exact(%Optimistic{pass: %{version: version, syntax: syntax}}) do
    {:ok, found} = Syntax.whole(syntax)
    Map.put(found, :version, version)
  end

  @doc """
  The overlay to **paint**, whole: the last pass with every edit made since it applied (a recent
  edit whose exact re-highlight hasn't landed yet). Every edit — forward, undo, or redo — carries
  a byte footprint and advances the buffer's monotonic `seq`
  ([ADR-0031](../../../doc/adr/0031-undo-redo-history-operations.md)), so there is no special undo
  case. The render loop asks for its window (`render/2`); use `highlights/1`/`await/3` when the
  *exact* overlay is wanted.
  """
  @spec render(GenServer.server()) :: Layers.found() | nil
  def render(reactor) do
    overlay = overlay(reactor)

    with %{} = found <- exact(overlay),
         do: Optimistic.show(overlay, found, [{0, Geex.Edit.Shift.past()}])
  end

  @doc """
  `render/1`'s overlay with only what overlaps the bytes `ranges` (in order, none overlapping):
  what a pane paints, asked in one call. It is looked up in this process and only that is copied
  (ADR-0035, BUG-35). Of the languages inside, those read so far.

  `frame` is the same for every pane that shows the file in one frame, and another one in the next:
  what is read and kept of the languages inside is for all that the last frames showed.
  """
  @spec render(GenServer.server(), [Ranges.range()], reference()) :: Layers.found() | nil
  def render(reactor, ranges, frame \\ make_ref()),
    do: GenServer.call(reactor, {:render, ranges, frame})

  # Handed over whole it is a few words: its trees are references. So what takes every span out of
  # one is the caller's work, not this process's.
  defp overlay(reactor), do: GenServer.call(reactor, :overlay)

  @doc """
  Subscribe `pid` (default: caller) to **overlay-ready** notifications. After each
  completed pass the reactor sends the subscriber:

      {:geex_highlights, buffer, version}

  so an event-driven consumer (the editor loop) repaints when fresh colours land
  rather than polling. The same comes when a fill has read a language inside that a frame went
  without. A subscriber that comes after a pass landed asks for what it shows (`render/2`), as a
  frame does. It is monitored and dropped on exit.
  """
  @spec subscribe(GenServer.server(), pid()) :: :ok
  def subscribe(reactor, pid \\ self()), do: GenServer.call(reactor, {:subscribe, pid})

  @doc """
  Stop sending overlay-ready notifications to `pid` — drops its subscription and the
  reactor's monitor of it. Fire-and-forget; a no-op for a pid that is not subscribed.
  Used by `Geex.Loop` when it re-attaches to another buffer.
  """
  @spec unsubscribe(GenServer.server(), pid()) :: :ok
  def unsubscribe(reactor, pid \\ self()), do: GenServer.cast(reactor, {:unsubscribe, pid})

  @doc """
  Block until the reactor has a pass for buffer version `>= min_version` (or
  `timeout_ms` elapses). Polls for it — for tests and callers that want to
  observe a specific edit's highlighting. Returns `{:ok, overlay}` (`highlights/1`'s) or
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
    case overlay(reactor) do
      %Optimistic{pass: %{version: v}} = overlay when v >= min_version ->
        {:ok, exact(overlay)}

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
  Read the text again, if its language can have others inside (`Geex.Highlight.Injections`): a
  grammar was installed or replaced, and one of them may need it. (For the file's own, `rewatch/2`.)
  """
  @spec refresh(GenServer.server()) :: :ok
  def refresh(reactor), do: GenServer.cast(reactor, :refresh)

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
      settle_ms: Keyword.get(opts, :settle_ms, @default_settle_ms),
      rest_ms: Keyword.get(opts, :rest_ms, @default_rest_ms),
      look_ms: wait(opts, :look_ms, :highlight_look_ms, @default_look_ms),
      fill_ms: wait(opts, :fill_ms, :highlight_fill_ms, @default_fill_ms),
      wait_ms: wait(opts, :wait_ms, :highlight_wait_ms, @default_wait_ms),
      # The last pass that landed and the edits made since, applied to what a frame asks for, so
      # the edited line's tail stays colour-aligned and doesn't flicker while the next pass runs.
      overlay: Optimistic.new(),
      subscribers: %{},
      # The bytes the last frames asked about, the newest first, each `{frame, [ranges]}` with those
      # of every pane.
      frames: [],
      # Whether a frame went without a language inside that wasn't read yet.
      waiting: false,
      # How many look-ups in a row took longer than a frame waits, and the timer until the next one
      # while the text rests from them.
      late: 0,
      rest: nil,
      # The timer after which the text is read from nothing, if it is to be.
      settle: nil,
      in_flight: nil,
      # Whether a pass is due: `true`, one that reads what changed; `:whole`, one that reads it
      # all, as the first does, over already-loaded content and before any edit; or `:settle`, one
      # that does that for the colours around a syntax error alone.
      pending: :whole,
      pass_counter: 0
    }

    {:ok, maybe_start(state)}
  end

  defp wait(opts, option, config, default),
    do: Keyword.get(opts, option, Application.get_env(:geex, config, default))

  @impl true
  def handle_call(:overlay, _from, state), do: {:reply, state.overlay, state}

  def handle_call({:render, ranges, frame}, _from, state) do
    frames =
      case state.frames do
        [{^frame, asked} | before] -> [{frame, [ranges | asked]} | before]
        before -> Enum.take([{frame, [ranges]} | before], @frames)
      end

    {window, state} = look(%{state | frames: frames}, ranges)
    {:reply, window, maybe_start(state)}
  end

  def handle_call({:subscribe, pid}, _from, state) do
    ref = Process.monitor(pid)
    {:reply, :ok, %{state | subscribers: Map.put(state.subscribers, ref, pid)}}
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

  def handle_cast(:refresh, state) do
    if Injections.query(state.lang),
      do: {:noreply, read_again(state, :whole)},
      else: {:noreply, state}
  end

  # The trees a pass or a fill put others in the place of go now, with this process's last
  # reference to them: a reference is a few words, so the collector, which only counts words,
  # wouldn't come for megabytes of them.
  @impl true
  def handle_continue(:let_go, state) do
    :erlang.garbage_collect()
    {:noreply, state}
  end

  @impl true
  # Kept for the frames to apply, not applied to every span (BUG-35).
  def handle_info({:geex_buffer_change, buffer, version, footprint}, %{buffer: buffer} = state) do
    overlay = Optimistic.edit(state.overlay, version, footprint)
    pending = if state.pending == :whole, do: :whole, else: true
    {:noreply, maybe_start(%{state | pending: pending, overlay: overlay})}
  end

  def handle_info({:pass_result, id, result}, %{in_flight: %{id: id} = pass} = state) do
    Process.demonitor(pass.ref, [:flush])
    state = maybe_start(landed(%{state | in_flight: nil}, pass, result))
    {:noreply, state, {:continue, :let_go}}
  end

  # A result from a superseded pass — ignore.
  def handle_info({:pass_result, _id, _result}, state), do: {:noreply, state}

  # Nothing changed since what changed of the text at `version` was read: read it from nothing.
  def handle_info({:settle, version}, %{pending: false} = state) do
    case state do
      %{in_flight: %{kind: :read}} -> {:noreply, state}
      %{overlay: %{pass: %{version: ^version}}} -> {:noreply, read_again(state, :settle)}
      _ -> {:noreply, state}
    end
  end

  # The text had its rest from being looked up.
  def handle_info(:rested, state) do
    notify(state, state.overlay.pass.version)
    {:noreply, %{state | rest: nil}}
  end

  # The buffer died — the reactor follows it (no orphaned per-buffer process).
  def handle_info({:DOWN, ref, :process, _pid, _reason}, %{buffer_ref: ref} = state) do
    {:stop, :normal, state}
  end

  # The highlight task died without a result (shouldn't happen — reading a text returns
  # tuples, never raises). The next one would too, as like as not, so only a pass that is due for a
  # change starts now: a fill for what is unread waits for a frame to ask.
  def handle_info({:DOWN, ref, :process, _pid, _reason}, %{in_flight: %{ref: ref}} = state) do
    state = %{state | in_flight: nil}
    {:noreply, if(state.pending, do: maybe_start(state), else: state)}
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

  # What a pane paints over `ranges`. The languages inside that weren't read yet are read here if
  # that is quick and no pass is about to change what there is to read.
  defp look(%{overlay: %{pass: nil}} = state, _ranges), do: {nil, state}
  defp look(%{rest: rest} = state, _ranges) when rest != nil, do: {nil, state}

  defp look(%{overlay: overlay} = state, ranges) do
    asked = Optimistic.ask(overlay, ranges)
    syntax = read_now(overlay.pass.syntax, asked, state)

    case Syntax.window(syntax, asked, state.look_ms) do
      {:ok, found} ->
        waiting = state.waiting or not Syntax.filled?(syntax, asked)
        state = put_in(state.overlay.pass.syntax, syntax)
        {Optimistic.show(overlay, found, ranges), %{state | waiting: waiting, late: 0}}

      # Out of time, or the system had no thread for it.
      {:error, _reason} ->
        {nil, late(%{state | late: state.late + 1})}
    end
  end

  defp read_now(syntax, _asked, %{in_flight: %{}}), do: syntax

  defp read_now(syntax, asked, %{fill_ms: limit}),
    do: Syntax.fill(syntax, asked, inside_ms: limit, compile: false)

  # A look-up took longer than a frame waits. The machine may have been busy with something else,
  # so the subscribers are told to ask again. Of a text that is slow each time every frame would
  # wait as long, so after a few it has no colours for a while, and then twice as long each time it
  # is slow still. One that changed is given one frame's time (`landed/3`).
  defp late(%{late: late, overlay: overlay} = state) when late < @late do
    notify(state, overlay.pass.version)
    state
  end

  defp late(%{late: late} = state) do
    ms = state.rest_ms * 2 ** min(late - @late, @doublings)
    Logger.debug("geex highlight reactor: the text is slow to look up; no colours for #{ms} ms")
    %{state | rest: Process.send_after(self(), :rested, ms)}
  end

  defp read_again(state, how), do: maybe_start(%{state | pending: how})

  # A pass is due, or the last one's text has a language inside, near what is shown, that is
  # unread: one or the other at a time.
  defp maybe_start(%{in_flight: nil, pending: false, overlay: overlay} = state) do
    enough = Optimistic.ask(overlay, around(state, @enough)) || []

    if enough == [] or Syntax.filled?(overlay.pass.syntax, enough),
      do: state,
      else: start_fill(state, overlay.pass, Optimistic.ask(overlay, around(state, @around)))
  end

  defp maybe_start(%{in_flight: nil} = state), do: start_pass(state)
  defp maybe_start(state), do: state

  defp around(%{frames: frames}, bytes) do
    Ranges.join(
      for {_frame, asked} <- frames,
          ranges <- asked,
          {from, to} <- ranges,
          do: {max(from - bytes, 0), to + bytes}
    )
  end

  # Fetch the freshest buffer text and read it in a throwaway process. `pending` is cleared here;
  # any change arriving during the pass sets it again, and the pass-completion handler re-checks —
  # so bursts coalesce to the newest text.
  defp start_pass(%{overlay: overlay, pending: pending} = state) do
    case safe_snapshot(state.buffer) do
      :down ->
        # Buffer gone; the monitor :DOWN will stop us. Leave state as-is.
        state

      {version, text} ->
        before = if pending == true and overlay.pass, do: overlay.pass.syntax
        {lang, around} = {state.lang, around(state, @around)}

        # A grammar that a language inside needs may have to be compiled, which the file's own
        # colours don't wait for: a fill does it after. By the time a text is settled that is done,
        # and a grammar that still isn't compiled can't be, which only trying to tells.
        opts = [after: before, compile: pending == :settle] ++ limits(state)

        run(
          %{state | pending: false, overlay: Optimistic.started(overlay, version)},
          %{kind: :read, version: version, settles: pending == :settle and around},
          fn ->
            with {:ok, syntax} <- Syntax.read(text, lang, around, opts),
                 do: {:ok, syntax, before != nil and Syntax.error?(syntax)}
          end
        )
    end
  end

  # What was read around earlier frames goes: what this process holds, and looks through for a
  # frame, is for the last few, however far the file was scrolled.
  defp start_fill(state, %{version: version, syntax: syntax}, asked) do
    syntax = Syntax.only(syntax, asked)
    opts = limits(state)

    run(state, %{kind: :fill, version: version}, fn -> {:ok, Syntax.fill(syntax, asked, opts)} end)
  end

  defp limits(%{timeout_ms: timeout, wait_ms: wait}), do: [timeout_ms: timeout, wait_ms: wait]

  defp run(state, pass, work) do
    id = state.pass_counter + 1
    parent = self()
    {_pid, ref} = spawn_monitor(fn -> send(parent, {:pass_result, id, work.()}) end)
    %{state | in_flight: Map.merge(pass, %{id: id, ref: ref}), pass_counter: id}
  end

  # The text is the one that is shown, so if the parser of a language inside was at another file, it
  # keeps the colours it has there, and is read again later.
  defp landed(state, %{kind: :read, settles: around} = pass, {:ok, syntax, again?}) do
    if around && not Syntax.filled?(syntax, around),
      do: settle(state, pass.version),
      else: show(state, pass.version, syntax, again?)
  end

  # It can have read nothing: the parsers it needed were all at other files.
  defp landed(%{overlay: %{pass: %{} = pass}} = state, %{kind: :fill}, {:ok, syntax}) do
    tell? = state.waiting and syntax.inner != pass.syntax.inner
    if tell?, do: notify(state, pass.version)
    overlay = %{state.overlay | pass: %{pass | syntax: syntax}}
    %{state | waiting: state.waiting and not tell?, overlay: overlay}
  end

  defp landed(state, %{kind: :fill}, _result), do: state

  defp landed(state, %{kind: :read}, {:error, reason}) do
    Logger.debug(
      "geex highlight reactor: pass failed (#{inspect(reason)}); keeping prior overlay"
    )

    state
  end

  defp show(state, version, syntax, again?) do
    notify(state, version)
    for timer <- [state.settle, state.rest], timer, do: Process.cancel_timer(timer)
    overlay = Optimistic.landed(state.overlay, version, syntax)
    state = %{state | waiting: false, rest: nil, settle: nil, overlay: overlay}
    if again?, do: settle(state, version), else: state
  end

  defp settle(state, version),
    do: %{state | settle: Process.send_after(self(), {:settle, version}, state.settle_ms)}

  # The reactor's "version" (the tag on every overlay and in-flight pass) is the buffer's
  # **monotonic `seq`**, NOT `length(history)`: it must keep increasing across an undo (which
  # lowers `length(history)`) so `Optimistic`'s "newer = higher" ordering holds (ADR-0031).
  # For a forward-only history the two coincide, so existing version assertions are unaffected.
  # The text and its `seq` alone: a pass starts on every keystroke, and a full snapshot copies
  # every line, the blame and the history out of the buffer (BUG-35).
  defp safe_snapshot(buffer) do
    Geex.Buffer.seq_text(buffer)
  catch
    :exit, _ -> :down
  end

  defp via(buffer), do: {:via, Registry, {Geex.Registry, {:highlight_reactor, buffer}}}
end
