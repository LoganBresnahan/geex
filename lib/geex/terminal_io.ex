defmodule Geex.TerminalIO do
  @moduledoc """
  Owns the `:prim_tty` handle.

  Wraps `:prim_tty` (OTP 26+ internal terminal primitive) to provide:

    * raw-mode terminal setup on init, restore on teardown; Ctrl-C, Ctrl-Z, Ctrl-\\, Ctrl-S
      and Ctrl-Q arrive as keys, not as the tty's signals and flow control
    * mouse reports ([ADR-0039](../../doc/adr/0039-mouse.md)): on at start, off on the way out
      and while `set_mouse(false)`, on again after SIGCONT; the system clipboard through
      OSC 52 (`copy/1`); and the cursor in the theme's colour (`set_cursor/1`), the terminal's own
      again on the way out
    * input bytes parsed into key/resize events via `Geex.Input.Parser`
    * event publication to subscribed processes
    * write API for downstream renderers

  Subscribers receive messages tagged `{:geex_io, event}`:

      {:geex_io, {:char, "a"}}
      {:geex_io, {:key, :up}}
      {:geex_io, {:ctrl, ?c}}
      {:geex_io, {:mouse, %{action: :press, button: :left, x: 4, y: 2, mods: []}}}
      {:geex_io, {:resize, rows, cols}}
      {:geex_io, :eof}

  ## Running

  `:prim_tty` needs exclusive ownership of the terminal — running this
  alongside iex's shell will conflict. The installed `geex` starts it (`Geex.CLI`). From a
  checkout, `Geex.run/1` does, whose doc says what each flag is for:

      elixir --erl "-noshell -noinput +Bd" -S mix run --no-start -e 'Geex.run("path/to/file")'
  """

  use GenServer

  require Logger

  alias Geex.Input.{Paste, Parser}

  ## Public API

  def start_link(opts \\ []) do
    GenServer.start_link(__MODULE__, opts, name: __MODULE__)
  end

  @doc "Subscribe the given pid (default: caller) to input/resize events."
  def subscribe(pid \\ self()) do
    GenServer.cast(__MODULE__, {:subscribe, pid})
  end

  @doc "Stop receiving events for the given pid."
  def unsubscribe(pid \\ self()) do
    GenServer.cast(__MODULE__, {:unsubscribe, pid})
  end

  @doc "Write iodata to the terminal (fire-and-forget)."
  def write(iodata) do
    GenServer.cast(__MODULE__, {:write, iodata})
  end

  @doc """
  Turn the terminal's mouse reports on or off. Off, the terminal selects and copies text itself
  again (the `mouse` verb). Fire-and-forget.
  """
  @spec set_mouse(boolean()) :: :ok
  def set_mouse(on?) when is_boolean(on?), do: GenServer.cast(__MODULE__, {:mouse, on?})

  @doc """
  Put `text` on the system clipboard through the terminal (OSC 52, `osc52/1`). The terminal may
  not support it or may refuse it; nothing comes back either way. Fire-and-forget.
  """
  @spec copy(String.t()) :: :ok
  def copy(text) when is_binary(text), do: write(osc52(text))

  @doc """
  Draw the terminal's cursor in `colour`, a theme's `cursor`: a `{:rgb, r, g, b}` through OSC 12,
  anything else (an ANSI colour, the terminal's default) the cursor as the terminal has it, which
  OSC 112 puts back, as the way out does. A terminal without them ignores both. Fire-and-forget.
  """
  @spec set_cursor(Geex.Cell.colour() | nil) :: :ok
  def set_cursor(colour), do: GenServer.cast(__MODULE__, {:cursor, colour})

  # Mouse reports: 1000 presses and releases, 1002 drags with a button held, 1006 the SGR form
  # (decimal coordinates, any size; `Geex.Input.Parser`). Turned off in the reverse order.
  # 1005 and 1015 (other encodings) are turned off, in case something left them on.
  @mouse_on ["\e[?1005l", "\e[?1015l", "\e[?1000h", "\e[?1002h", "\e[?1006h"]
  @mouse_off ["\e[?1006l", "\e[?1002l", "\e[?1000l"]
  # Bracketed paste (mode 2004, ADR-0026's 2026-11-09 amendment): the terminal marks a paste's
  # start and end, so it arrives as one event, not as typed keys the typing assists would act on.
  @paste_on "\e[?2004h"
  @paste_off "\e[?2004l"
  # How long a paste may stall with no end before what came is taken as the paste (a slow link
  # gets this long; a broken terminal that never ends one costs this long of keys typed into it).
  @paste_idle_ms 3_000

  # The query for the terminal's background (OSC 11), ended by ST, and how long after it a
  # bare `ESC ]` counts as the start of its answer rather than Alt+].
  @ask_bg "\e]11;?\e\\"
  @bg_wait_ms 1_000

  # The most text sent to the system clipboard at once. A terminal caps what it takes (xterm a
  # few hundred kilobytes by default) and can stall on more; past this, only geex's own clipboard
  # has the text.
  @osc52_max 100_000

  @doc """
  The OSC 52 sequence that puts `text` on the system clipboard: `ESC ] 52 ; c ; <base64> BEL`.
  Empty for text over #{@osc52_max} bytes.

      iex> Geex.TerminalIO.osc52("hi")
      "\\e]52;c;aGk=\\a"
  """
  @spec osc52(String.t()) :: String.t()
  def osc52(text) when byte_size(text) > @osc52_max, do: ""
  def osc52(text), do: "\e]52;c;" <> Base.encode64(text) <> "\a"

  # The terminal's own cursor colour back (OSC 112).
  @cursor_off "\e]112\a"

  @doc """
  The sequence that colours the cursor `colour`: `ESC ] 12 ; #RRGGBB BEL`, or for anything but
  an RGB colour the one that gives the terminal its own back, `ESC ] 112 BEL`.

      iex> Geex.TerminalIO.osc12({:rgb, 0xEF, 0x5D, 0x32})
      "\\e]12;#EF5D32\\a"
      iex> {Geex.TerminalIO.osc12(nil), Geex.TerminalIO.osc12({:ansi, 3})}
      {"\\e]112\\a", "\\e]112\\a"}
  """
  @spec osc12(Geex.Cell.colour() | nil) :: String.t()
  def osc12({:rgb, r, g, b}), do: "\e]12;#" <> Base.encode16(<<r, g, b>>) <> "\a"
  def osc12(_own), do: @cursor_off

  @doc """
  Get the current `{cols, rows}` of the terminal — width first, then height, the
  order `:prim_tty.window_size/1` itself returns (`{State#state.cols, rows}`).
  """
  def window_size do
    GenServer.call(__MODULE__, :window_size)
  end

  @doc """
  Put the terminal back now, as the process's stop would (the screen, the tty's modes), waiting
  up to `timeout` ms: the stop watchdog's (`Geex.StopWatchdog`, BUG-21), for a stop that hasn't
  got this far. Its stop then leaves it.
  """
  @spec restore(timeout()) :: :ok
  def restore(timeout), do: GenServer.call(__MODULE__, :restore, timeout)

  ## gen_server callbacks

  @impl true
  def init(_opts) do
    Process.flag(:trap_exit, true)

    # Belt-and-suspenders: also restore when the VM's main script ends on its own. A halt
    # (`:erlang.halt/0`, `System.halt/1`, the `+Bd` SIGINT halt) runs no `at_exit` hook, so after
    # one the terminal stays as geex left it, as after a `kill -9`.
    System.at_exit(fn _ ->
      IO.write(:stdio, [@mouse_off, @paste_off, @cursor_off, "\e[?25h", "\e[?1049l"])
    end)

    tty = :prim_tty.init(%{input: :raw, output: :raw})
    %{read: reader_ref} = :prim_tty.handles(tty)
    # `sh` found once, while the file server answers: `System.cmd("sh", …)` looks it up through
    # the file server, and a file read that never returns holds that, so the tty's modes put
    # back on the way out would wait behind it (BUG-21).
    sh = System.find_executable("sh")
    {tty_dev, tty_modes} = take_keys(sh)

    # Ask the terminal for its background (OSC 11) for the built-in terminal theme's tints
    # (ADR-0040 §1), only when both ends are a terminal. The answer arrives as input, maybe never.
    ask_bg? = :prim_tty.isatty(:stdin) == true and :prim_tty.isatty(:stdout) == true

    :prim_tty.write(tty, [
      "\e[?1049h",
      "\e[?25l",
      "\e[2J",
      "\e[H",
      @mouse_on,
      @paste_on,
      if(ask_bg?, do: @ask_bg, else: [])
    ])

    # Arm the first read. `:prim_tty` sends `{ReaderRef, {data, bytes}}`
    # back to us when data arrives; we re-arm after each chunk.
    :prim_tty.read(tty, 1024)

    state = %{
      tty: tty,
      reader_ref: reader_ref,
      # The tty's device and its `stty -g` settings from before `take_keys/1`, put back on exit,
      # and the `sh` that runs `stty`, an absolute path.
      tty_dev: tty_dev,
      tty_modes: tty_modes,
      sh: sh,
      # The terminal is put back already (`restore/1`, the stop watchdog's): `terminate/2`
      # leaves it.
      restored: false,
      # Whether mouse reports are on (`set_mouse/1`), so SIGCONT turns them on only if they were.
      mouse: true,
      # The colour the cursor was given (`set_cursor/1`), or nil for the terminal's own: given
      # again after SIGCONT, and taken back on the way out only if it was given.
      cursor: nil,
      esc_buf: <<>>,
      # The pending flush of `esc_buf` (a ref), stale once more bytes arrive.
      esc_flush: nil,
      # A bracketed paste whose end hasn't come yet (`Geex.Input.Paste`), or nil.
      paste: nil,
      # Until when (monotonic ms) the start of an OSC 11 answer is waited for, not flushed as
      # Alt+] (`Parser.osc_reply?/2`); and the answer once it came, for later subscribers.
      bg_asked_until: if(ask_bg?, do: now_ms() + @bg_wait_ms),
      bg_answer: nil,
      subscribers: MapSet.new(),
      monitors: %{},
      # The terminal is gone (end of input): each new subscriber is told.
      eof: false
    }

    {:ok, state}
  end

  @impl true
  def handle_cast({:subscribe, pid}, state) do
    if MapSet.member?(state.subscribers, pid) do
      {:noreply, state}
    else
      ref = Process.monitor(pid)

      state = %{
        state
        | subscribers: MapSet.put(state.subscribers, pid),
          monitors: Map.put(state.monitors, ref, pid)
      }

      # The background may have answered before this subscriber came, or the terminal gone.
      if state.bg_answer, do: send(pid, {:geex_io, state.bg_answer})
      if state.eof, do: send(pid, {:geex_io, :eof})
      {:noreply, state}
    end
  end

  def handle_cast({:unsubscribe, pid}, state) do
    case Enum.find(state.monitors, fn {_ref, p} -> p == pid end) do
      {ref, _} ->
        Process.demonitor(ref, [:flush])

        state = %{
          state
          | subscribers: MapSet.delete(state.subscribers, pid),
            monitors: Map.delete(state.monitors, ref)
        }

        {:noreply, state}

      nil ->
        {:noreply, state}
    end
  end

  # Once the terminal is put back (`restore/1`, the stop watchdog's), nothing more is drawn: a
  # frame from a loop still running would land on the shell's screen (mod-verify's review).
  def handle_cast({op, _}, %{restored: true} = state) when op in [:mouse, :cursor, :write],
    do: {:noreply, state}

  def handle_cast({:mouse, on?}, state) do
    :prim_tty.write(state.tty, if(on?, do: @mouse_on, else: @mouse_off))
    {:noreply, %{state | mouse: on?}}
  end

  def handle_cast({:cursor, colour}, state) do
    colour = if match?({:rgb, _, _, _}, colour), do: colour
    if colour != state.cursor, do: :prim_tty.write(state.tty, osc12(colour))
    {:noreply, %{state | cursor: colour}}
  end

  def handle_cast({:write, iodata}, state) do
    :prim_tty.write(state.tty, iodata)
    {:noreply, state}
  end

  @impl true
  def handle_call(:restore, _from, %{restored: true} = state), do: {:reply, :ok, state}
  def handle_call(:restore, _from, state), do: {:reply, :ok, put_back(state)}

  def handle_call(:window_size, _from, state) do
    {:reply, :prim_tty.window_size(state.tty), state}
  end

  @impl true
  # A paste on its way in: fed to it, never re-parsed (the review of roadmap item 19); once its
  # end came, what followed is input as usual.
  def handle_info({ref, {:data, bytes}}, %{reader_ref: ref, paste: %Paste{} = paste} = state) do
    case Paste.feed(paste, bytes) do
      {:more, paste, events} ->
        Enum.each(events, fn ev -> publish({:geex_io, ev}, state) end)
        :prim_tty.read(state.tty, 1024)
        {:noreply, %{state | paste: paste, esc_flush: flush_later(@paste_idle_ms)}}

      {:done, events, rest} ->
        Enum.each(events, fn ev -> publish({:geex_io, ev}, state) end)
        input(rest, %{state | paste: nil, esc_flush: nil})
    end
  end

  def handle_info({ref, {:data, bytes}}, %{reader_ref: ref} = state), do: input(bytes, state)

  # OTP's `:prim_tty` reader met bytes that aren't UTF-8 (a paste of binary, a stray byte) and
  # waits, blocked, for its parent to agree to read them as Latin-1. Unanswered (the catch-all
  # below dropped it), the input went deaf, Ctrl-Q included. Answered as OTP's `user_drv` does,
  # then back to UTF-8 for what follows (the review of roadmap item 19, BUG-11).
  def handle_info({reader, :set_unicode_state, false}, state) when is_pid(reader) do
    Logger.debug("geex terminal: input that isn't UTF-8, read as Latin-1")
    {:noreply, %{state | tty: answer_unicode(state.tty, reader, &:prim_tty.unicode/2)}}
  end

  # A paste stalled @paste_idle_ms with no end: what came is the paste.
  def handle_info({:flush_esc, ref}, %{esc_flush: ref, paste: %Paste{} = paste} = state) do
    Enum.each(Paste.finish(paste), fn ev -> publish({:geex_io, ev}, state) end)
    {:noreply, %{state | paste: nil, esc_flush: nil}}
  end

  # Nothing followed the leftover within @esc_timeout_ms: it was typed, not sent as one
  # sequence (a bare Esc, or Esc then `[`). Deliver it (`Parser.flush/1`).
  def handle_info({:flush_esc, ref}, %{esc_flush: ref, esc_buf: buf} = state) do
    # The start of an OSC 11 answer whose rest never came is the terminal's, not typed: dropped.
    unless Parser.osc_reply?(buf, false),
      do: Enum.each(Parser.flush(buf), fn ev -> publish({:geex_io, ev}, state) end)

    {:noreply, %{state | esc_buf: <<>>, esc_flush: nil}}
  end

  def handle_info({:flush_esc, _stale}, state), do: {:noreply, state}

  # End of input: the terminal is gone. Said to each subscriber, and to any that comes later (a
  # restarted loop), and this process stays until the loop stops the VM. Stopping here, as a
  # permanent child, it was restarted into the same end of input until its supervisor gave up and
  # took the tree down, the loop and the save it was waiting for with it (2026-11-16).
  def handle_info({ref, :eof}, %{reader_ref: ref} = state) do
    publish({:geex_io, :eof}, state)
    {:noreply, %{state | eof: true}}
  end

  # `:prim_tty`'s reader process forwards terminal signals to us as
  # `{ReaderRef, {signal, sigwinch}}`. We hand it back to `prim_tty` to
  # update its internal geometry, then publish a resize event.
  def handle_info({ref, {:signal, signal}}, %{reader_ref: ref} = state) do
    new_tty = :prim_tty.handle_signal(state.tty, signal)
    # On SIGCONT (after an outside `kill -STOP`), `prim_tty` sets its raw mode again, which turns
    # the signal and flow-control keys back on.
    if signal == :sigcont and state.tty_dev, do: stty(state.sh, state.tty_dev, ["-isig", "-ixon"])
    # A shell that took the terminal back while geex was stopped may have reset its modes.
    if signal == :sigcont and state.mouse, do: :prim_tty.write(new_tty, @mouse_on)
    if signal == :sigcont, do: :prim_tty.write(new_tty, @paste_on)
    if signal == :sigcont and state.cursor, do: :prim_tty.write(new_tty, osc12(state.cursor))

    # `:prim_tty.window_size/1` returns {cols, rows}; the resize event carries
    # {rows, cols} (its documented order), so swap on the way out.
    case :prim_tty.window_size(new_tty) do
      {:ok, {cols, rows}} -> publish({:geex_io, {:resize, rows, cols}}, state)
      _ -> :ok
    end

    {:noreply, %{state | tty: new_tty}}
  end

  def handle_info({:DOWN, ref, :process, pid, _reason}, state) do
    state = %{
      state
      | subscribers: MapSet.delete(state.subscribers, pid),
        monitors: Map.delete(state.monitors, ref)
    }

    {:noreply, state}
  end

  def handle_info(_msg, state), do: {:noreply, state}

  @impl true
  def terminate(_reason, %{restored: true}), do: :ok

  def terminate(_reason, state) do
    _ = put_back(state)
    :ok
  end

  # The screen, the reader and the tty's modes as they were before geex.
  defp put_back(state) do
    restore_screen(state.tty, if(state.cursor, do: @cursor_off, else: []))
    _ = :prim_tty.reader_stop(state.tty)
    if state.tty_modes, do: stty(state.sh, state.tty_dev, [state.tty_modes])
    %{state | restored: true}
  end

  # `:prim_tty`'s raw mode leaves the tty's signal keys on (ISIG: Ctrl-C, Ctrl-Z, Ctrl-\) and its
  # flow control (IXON: Ctrl-S, Ctrl-Q), so those keys never reach geex: Ctrl-C killed the VM
  # with no cleanup, Ctrl-Z suspended it, Ctrl-S froze the screen (BUG-3). Turn both off so they
  # arrive as keys. Returns the tty's device and its settings from before, or `{nil, nil}` when
  # that fails; geex runs on with the keys as they were.
  defp take_keys(sh) do
    with {:ok, dev} <- File.read_link("/proc/#{System.pid()}/fd/0"),
         {modes, 0} <- stty(sh, dev, ["-g"]),
         {_, 0} <- stty(sh, dev, ["-isig", "-ixon"]) do
      {dev, String.trim(modes)}
    else
      failed ->
        Logger.warning(
          "geex terminal: couldn't turn off the tty's signal keys (#{inspect(failed)}); " <>
            "Ctrl-C, Ctrl-Z and Ctrl-S act on the terminal, not geex"
        )

        {nil, nil}
    end
  end

  # `stty` on the VM's own stdin device: a port's child has no controlling terminal, so it can't
  # use `/dev/tty`. Its errors come back as a nonzero status, never raised.
  defp stty(nil, _dev, _args), do: {"no sh found", :no_sh}

  defp stty(sh, dev, args) do
    Geex.Program.cmd(sh, ["-c", ~s|exec stty "$@" < "$0"|, dev | args], stderr_to_stdout: true)
  rescue
    e in ErlangError -> {Exception.message(e), :no_sh}
  end

  # `:prim_tty.write/2` only hands the bytes to its writer process. The installed binary halts
  # right after the tree stops (ADR-0036), which can kill the writer before it writes, and the
  # terminal stays on the alternate screen. So wait, briefly, for the writer to say it wrote.
  @restore_timeout_ms 500

  defp restore_screen(tty, cursor) do
    %{write: writer_ref} = :prim_tty.handles(tty)

    {:ok, monitor} =
      :prim_tty.write(tty, [@mouse_off, @paste_off, cursor, "\e[?25h", "\e[?1049l"], self())

    receive do
      {^writer_ref, :ok} -> :ok
      {:DOWN, ^monitor, :process, _pid, _reason} -> :ok
    after
      @restore_timeout_ms -> :ok
    end

    Process.demonitor(monitor, [:flush])
  end

  ## Internals

  defp publish(message, state) do
    Enum.each(state.subscribers, fn pid -> send(pid, message) end)
  end

  # Bytes from the terminal, not in a paste: parsed; a paste's start whose end hasn't come goes to
  # `Geex.Input.Paste`, which gathers it.
  defp input(bytes, state) do
    {events, leftover} = Parser.parse(state.esc_buf <> bytes)
    Enum.each(events, fn ev -> publish({:geex_io, ev}, state) end)
    :prim_tty.read(state.tty, 1024)

    bg_answer =
      Enum.find(Enum.reverse(events), state.bg_answer, &match?({:osc, "11", _}, &1))

    state = %{state | bg_answer: bg_answer}

    if Parser.paste?(leftover) do
      {:more, paste, early} = Paste.start(leftover)
      Enum.each(early, fn ev -> publish({:geex_io, ev}, state) end)

      {:noreply, %{state | esc_buf: <<>>, paste: paste, esc_flush: flush_later(@paste_idle_ms)}}
    else
      {:noreply,
       %{state | esc_buf: leftover, esc_flush: schedule_flush(leftover, state.bg_asked_until)}}
    end
  end

  @doc false
  # The reply to the reader's `{reader, :set_unicode_state, false}`: what OTP's `user_drv` does
  # (`unicode` is `:prim_tty.unicode/2`, which tells the reader), then UTF-8 again. A function of
  # its own so a test can drive it without a terminal.
  def answer_unicode(tty, reader, unicode) do
    tty = unicode.(tty, false)
    send(reader, {self(), :set_unicode_state, true})
    unicode.(tty, true)
  end

  # A terminal writes a whole control sequence at once, so a leftover that sits this long was
  # typed by a person. 25–50 ms is the usual range in terminal editors.
  @esc_timeout_ms 40

  defp schedule_flush(<<>>, _asked_until), do: nil

  # `asked_until` is nil when no query went out (monotonic time can be negative, so no number
  # stands for "never").
  defp schedule_flush(leftover, asked_until) do
    wait = if asked_until, do: asked_until - now_ms(), else: 0

    cond do
      Parser.mouse_report?(leftover) -> nil
      # An answer's start: its rest gets a second, then it is dropped (the flush, above).
      Parser.osc_reply?(leftover, false) -> flush_later(@bg_wait_ms)
      # Maybe the answer's start: wait out the query's window, then it was typed.
      wait > 0 and Parser.osc_reply?(leftover, true) -> flush_later(wait + @esc_timeout_ms)
      true -> flush_later(@esc_timeout_ms)
    end
  end

  defp flush_later(ms) do
    ref = make_ref()
    Process.send_after(self(), {:flush_esc, ref}, ms)
    ref
  end

  defp now_ms, do: System.monotonic_time(:millisecond)
end
