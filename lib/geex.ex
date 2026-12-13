defmodule Geex do
  @moduledoc """
  Top-level namespace. Implementation lives under `Geex.*` —
  see `Geex.Application` for the supervision tree entry point.
  """

  require Logger

  @doc """
  Boot geex as an interactive terminal editor and open `path` (if given).

  Starts the application — which brings up `Geex.TerminalIO` (raw-mode
  `:prim_tty`) and the event-driven `Geex.Loop` that paints the active buffer,
  highlights it live, and turns keys into commands on the one shared path — then
  opens `path` as the active buffer and blocks. **Quit with Ctrl-X, Ctrl-Q or Ctrl-C** (the
  loop calls `Geex.stop/0`, so the app's shutdown restores the terminal).

  Launch *outside* iex so `:prim_tty` has exclusive terminal ownership. The `--erl`
  flags matter:

    * `-noshell -noinput` — keep the Erlang shell off stdin so `:prim_tty` owns it.
    * `+Bd` — **disable the ERTS break handler.** The BEAM normally reserves
      `SIGINT`/Ctrl-C for its `BREAK:` inspect-a-live-node menu (which is why a bare
      Ctrl-C doesn't quit and `sigint` is absent from `os:set_signal/2`). Ctrl-C itself
      never sends SIGINT here: `Geex.TerminalIO` turns the tty's signal keys off, so it
      arrives as a key ([BUG-3](../doc/bugs-fixed.md)). With the menu off, a SIGINT from outside
      ends the VM instead of the menu taking the terminal. (`SIGTERM` and `SIGHUP` leave in
      order through `Geex.CLI.Signals`, the terminal restored and a write under way let finish,
      so `kill` is safe.)

  Use `--no-start` so logging is redirected to a file *before* the app (and its
  terminal) come up — otherwise startup logs (e.g. the file-watcher's warnings)
  splatter onto the alt-screen:

      elixir --erl "-noshell -noinput +Bd" -S mix run --no-start -e 'Geex.run("lib/geex/loop.ex")'

  Quit with **Ctrl-X**, Ctrl-Q or Ctrl-C. Logs go to `Geex.log_file/0` (default
  `~/.local/state/geex/geex.log`). With no path, geex boots to an empty screen. The live dogfood: watch geex recolour its own source as you type.

  `path` may also be a **list** of paths, all opened, the first one shown (`buffers` switches,
  ADR-0034), or a **directory**, which opens an empty scratch buffer.
  """
  @spec run(String.t() | [String.t()] | nil) :: no_return()
  def run(path \\ nil) do
    redirect_logs_to_file()
    {:ok, _} = Application.ensure_all_started(:geex)
    tree = Process.monitor(Geex.Supervisor)
    # SIGTERM and SIGHUP leave as the installed binary's do, a write under way let finish.
    _ = Geex.CLI.Signals.install()
    open_paths(path)
    :failed = Geex.CLI.wait(tree)

    # A quit ends the tree too, as part of the VM's own stop (`stop/0`), which then ends this.
    if match?({:stopping, _}, :init.get_status()),
      do: Process.sleep(:infinity),
      else: Geex.CLI.give_up()
  end

  @doc """
  Quit the editor: what `Ctrl-X`, the `quit` verb and the end of input call.

  Under `mix run` this is `System.stop/0`: the application stops in order, and
  `Geex.TerminalIO` restores the terminal on the way down. The installed binary's application
  never finishes starting (`Geex.CLI`), and a `System.stop/0` there skips that orderly stop.
  So when `Geex.CLI` is running, it is told instead, and it stops the tree itself.

  Either way the stop is bounded (`Geex.StopWatchdog`, BUG-21): a disk that hangs can hold it
  forever, so after `Geex.StopWatchdog.limit_ms/0` the terminal is put back and the VM halts.
  """
  @spec stop() :: :ok
  def stop do
    :ok = Geex.StopWatchdog.arm()

    case Process.whereis(Geex.CLI) do
      nil -> System.stop()
      cli -> send(cli, :geex_quit)
    end

    :ok
  end

  @doc false
  # Open what geex was started on: `run/1` above, and the installed binary's `Geex.CLI`.
  @spec open_paths(String.t() | [String.t()] | nil) :: :ok
  def open_paths(path) do
    paths = path |> List.wrap() |> Enum.map(&Path.expand/1)
    # Before the first look at the disk: a look can take as long as a read.
    Geex.Loop.opening(List.first(paths) || File.cwd!())

    case last_session(paths) do
      {:ok, dir, saved, files} ->
        Geex.Session.set_start(dir)
        restore(saved, files)

      :none ->
        # Where geex was started, for the edits pane's root and a relative `open` (ADR-0034 §5).
        with [first | _] <- paths, do: Geex.Session.set_start(first)
        open(paths)
        remember(paths)
    end

    :ok
  after
    Geex.Loop.opening(nil)
  end

  # The last session (roadmap item 18.9, `Geex.LastSession`), and the files of it still there: a
  # bare `geex` or `geex DIR` brings back the project's, when one was kept; `geex FILE` doesn't.
  defp last_session(paths) do
    dir =
      case paths do
        [] -> File.cwd!()
        [one] -> if Geex.Disk.dir?(one), do: one
        _ -> nil
      end

    with true <- dir != nil and Geex.LastSession.enabled?(),
         {:ok, saved} <- Geex.LastSession.read(Geex.Session.root_of(dir)),
         [_ | _] = files <- Enum.reject(Geex.LastSession.paths(saved), &gone?/1) do
      {:ok, dir, saved, files}
    else
      _ -> :none
    end
  end

  # No file any more, so there is nothing to say of it. One that can't be looked at today (a folder
  # you may not read, a disk with an error) is still the session's: its read says why it won't open.
  defp gone?(path) do
    case Geex.Disk.stat(path) do
      {:ok, %{type: type}} -> type == :directory
      {:error, reason} -> reason in [:enoent, :enotdir]
    end
  end

  # Open the session's `files` and hand the loop the panes they rebuild. None opened: a scratch
  # buffer, as with no file, and they stay kept until this session has a file.
  defp restore(saved, files) do
    {opened, failed} = open_each(files)

    case Geex.LastSession.panes(saved, Map.new(opened)) do
      nil ->
        open([])
        Geex.Loop.restore(%{mode: :unopened, tree_w: saved.tree_w, edits_h: saved.edits_h})

      panes ->
        Geex.Loop.restore(%{
          mode: :project,
          panes: panes,
          tree_w: saved.tree_w,
          edits_h: saved.edits_h
        })
    end

    say_not_opened(failed)
  end

  # Nothing to bring back: a project session (`geex DIR`) starts keeping one; `geex FILE` keeps
  # only the sizes, and takes the remembered ones. A bare `geex` with no session has no project.
  defp remember(paths) do
    if Geex.LastSession.enabled?() do
      case paths do
        [one] -> sizes(if Geex.Disk.dir?(one), do: :project, else: :sizes)
        [_ | _] -> sizes(:sizes)
        [] -> :ok
      end
    end
  end

  # The remembered sizes, if any, and what this session keeps (`mode`). `Geex.Session` has no root
  # when it ended and began anew while the files were read.
  defp sizes(mode) do
    with root when root != nil <- Geex.Session.start().root,
         {:ok, saved} <- Geex.LastSession.read(root) do
      Geex.Loop.restore(%{mode: mode, tree_w: saved.tree_w, edits_h: saved.edits_h})
    else
      _ -> Geex.Loop.restore(%{mode: mode})
    end
  end

  # The editor shows the files as tabs in argument order (ADR-0038); a directory among them has
  # only its tree to show. None that opens: a scratch buffer, as with no file, so there is always
  # text a key can act on (BUG-56).
  defp open([_ | _] = paths) do
    {opened, failed} = paths |> Stream.reject(&Geex.Disk.dir?/1) |> open_each()

    case opened do
      [] -> open([])
      _ -> Geex.Loop.open_tabs(for {_path, pid} <- opened, do: pid)
    end

    say_not_opened(failed)
  end

  # No file given: start a pathless scratch buffer and make it active, so the editor
  # is usable (typing needs an active buffer).
  defp open([]) do
    with {:ok, buf} <- Geex.BufferSupervisor.start_scratch(),
         do: Geex.Session.set_active_buffer(buf)
  end

  # Open `paths`: what opened, `[{path, pid}]`, and what didn't, `[{path, reason}]`, each in order.
  #
  # Each is read before any is shown, by its own buffer. Reading a file and its history takes as
  # long as it takes, and had the session waited for it, so would whatever asks the session
  # anything: every key, every frame, and the next file, which gave up after five seconds (BUG-55).
  # Then they are shown the last first, so the first is the one left showing and the recent list
  # reads in order.
  defp open_each(paths) do
    read = for path <- paths, do: {path, read(path)}
    results = for({path, result} <- Enum.reverse(read), do: {path, show(path, result)})
    results = Enum.reverse(results)

    {for({path, {:ok, pid}} <- results, do: {path, pid}),
     for({path, {:error, reason}} <- results, do: {path, reason})}
  end

  defp read(path) do
    Geex.Loop.opening(path)
    Geex.BufferSupervisor.open(path)
  end

  defp show(path, {:ok, _pid}), do: Geex.Session.open_file(path)
  defp show(_path, {:error, _reason} = error), do: error

  # A file that was named and didn't open is said on the status line, and kept in the log.
  defp say_not_opened([]), do: :ok

  defp say_not_opened(failed) do
    for {path, reason} <- failed,
        do: Logger.warning("geex: couldn't open #{path}: #{inspect(reason)}")

    Geex.Loop.say_not_opened(failed)
  end

  # geex draws on the terminal via :prim_tty, so any console/Logger output would
  # splatter onto the alt-screen mid-render (e.g. a file watch's warning when inotify-tools
  # is missing). Send logs to a file and detach every
  # other handler — done *before* the app starts (hence `mix run --no-start`).
  # Best-effort: a logging hiccup must never stop the editor from booting.
  #
  # The file is `log_file/0`, in geex's own 0700 state directory: a fixed name in a shared
  # temporary directory could be planted (a symlink) by another user of the machine. It rotates
  # at 1 MB, keeping one previous file (`geex.log.0`).
  #
  # What a file watch writes to stderr goes there too (`Geex.Watch`'s `:watch_log`, BUG-30): each
  # watch is an `inotifywait` under a shell, and what either writes to stderr would otherwise land
  # on the terminal geex draws on, under the renderer, and scramble the screen.
  @doc false
  def redirect_logs_to_file do
    dir = state_dir()
    _ = File.mkdir_p(dir)
    _ = File.chmod(dir, 0o700)
    file = String.to_charlist(log_file())

    _ =
      :logger.add_handler(:geex_file, :logger_std_h, %{
        config: %{type: {:file, file}, max_no_bytes: 1_000_000, max_no_files: 1}
      })

    for id <- :logger.get_handler_ids(), id != :geex_file, do: :logger.remove_handler(id)
    Application.put_env(:geex, :watch_log, log_file())
    :ok
  rescue
    _ -> :ok
  catch
    _, _ -> :ok
  end

  @doc """
  geex's state directory: `$XDG_STATE_HOME/geex`, else `~/.local/state/geex`. It holds the
  ledgers, the edits list, the minibuffer's history, the last sessions (`sessions/`), the log
  and a VM crash dump, and geex keeps it 0700.
  """
  @spec state_dir() :: Path.t()
  def state_dir do
    case System.get_env("XDG_STATE_HOME") do
      state when is_binary(state) and state != "" -> Path.join(state, "geex")
      _ -> Path.join([System.user_home!(), ".local", "state", "geex"])
    end
  end

  @doc "The editor's log, in `state_dir/0` (`Logger` writes there once the editor starts)."
  @spec log_file() :: Path.t()
  def log_file, do: Path.join(state_dir(), "geex.log")
end
