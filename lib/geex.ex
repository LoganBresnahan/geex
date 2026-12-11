defmodule Geex do
  @moduledoc """
  Top-level namespace. Implementation lives under `Geex.*` —
  see `Geex.Application` for the supervision tree entry point.
  """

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
      arrives as a key ([BUG-3](../doc/bugs.md)). With the menu off, a SIGINT from outside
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
    # SIGTERM and SIGHUP leave as the installed binary's do, a write under way let finish.
    _ = Geex.CLI.Signals.install()
    open_paths(path)
    Process.sleep(:infinity)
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
    case last_session(List.wrap(path)) do
      {:ok, dir, saved} ->
        Geex.Session.set_start(dir)
        restore(saved)

      :none ->
        # Where geex was started, for the edits pane's root and a relative `open` (ADR-0034 §5).
        with [first | _] <- List.wrap(path), do: Geex.Session.set_start(first)
        open(path)
        remember(List.wrap(path))
    end

    :ok
  end

  # The last session (roadmap item 18.9, `Geex.LastSession`): a bare `geex` or `geex DIR` brings
  # back the project's, when one was kept; `geex FILE` doesn't.
  defp last_session(paths) do
    dir =
      case paths do
        [] -> File.cwd!()
        [one] -> if Geex.Disk.dir?(one), do: one
        _ -> nil
      end

    with true <- dir != nil and Geex.LastSession.enabled?(),
         {:ok, saved} <- Geex.LastSession.read(Geex.Session.root_of(dir)),
         [_ | _] <- Enum.filter(Geex.LastSession.paths(saved), &Geex.Disk.regular?/1) do
      {:ok, dir, saved}
    else
      _ -> :none
    end
  end

  # Open the session's files (the first shown last, so it is the recent list's first) and hand
  # the loop the panes they rebuild. None opened: a scratch buffer, as with no file.
  defp restore(saved) do
    pids =
      for path <- saved |> Geex.LastSession.paths() |> Enum.reverse(),
          Geex.Disk.regular?(path),
          {:ok, pid} <- [Geex.Session.open_file(path)],
          into: %{},
          do: {path, pid}

    case Geex.LastSession.panes(saved, pids) do
      nil ->
        open(nil)
        Geex.Loop.restore(%{mode: :project, tree_w: saved.tree_w, edits_h: saved.edits_h})

      panes ->
        Geex.Loop.restore(%{
          mode: :project,
          panes: panes,
          tree_w: saved.tree_w,
          edits_h: saved.edits_h
        })
    end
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

  # The remembered sizes, if any, and what this session keeps (`mode`).
  defp sizes(mode) do
    case Geex.LastSession.read(Geex.Session.start().root) do
      {:ok, saved} ->
        Geex.Loop.restore(%{mode: mode, tree_w: saved.tree_w, edits_h: saved.edits_h})

      :none ->
        Geex.Loop.restore(%{mode: mode})
    end
  end

  defp open([]), do: open(nil)

  # Open the last first, so the first is shown and the recent list reads in argument order. The
  # editor shows them as tabs in argument order (ADR-0038).
  defp open([_ | _] = paths) do
    pids = paths |> Enum.reverse() |> Enum.map(&open/1) |> Enum.reverse()
    Geex.Loop.open_tabs(for {:ok, pid} <- pids, do: pid)
  end

  defp open(path) when is_binary(path) do
    if Geex.Disk.dir?(path), do: open(nil), else: Geex.Session.open_file(path)
  end

  # No file given: start a pathless scratch buffer and make it active, so the editor
  # is usable (typing needs an active buffer — with none, the loop ignores keys).
  defp open(nil) do
    {:ok, buf} = Geex.BufferSupervisor.start_scratch()
    Geex.Session.set_active_buffer(buf)
    {:ok, buf}
  end

  # geex draws on the terminal via :prim_tty, so any console/Logger output would
  # splatter onto the alt-screen mid-render (e.g. the file_system watcher's startup
  # warnings when inotify-tools is missing). Send logs to a file and detach every
  # other handler — done *before* the app starts (hence `mix run --no-start`).
  # Best-effort: a logging hiccup must never stop the editor from booting.
  #
  # The file is `log_file/0`, in geex's own 0700 state directory: a fixed name in a shared
  # temporary directory could be planted (a symlink) by another user of the machine. It rotates
  # at 1 MB, keeping one previous file (`geex.log.0`).
  #
  # What a file watch writes to stderr goes there too (`quiet_inotifywait/2`, BUG-30).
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
    quiet_inotifywait(System.find_executable("inotifywait"), log_file())
    :ok
  rescue
    _ -> :ok
  catch
    _, _ -> :ok
  end

  # Each file watch is an `inotifywait`, run by the `file_system` library as
  # `/bin/sh -c "<executable_file> \"$0\" \"$@\" & PID=$!; read a; kill -KILL $PID"` with no
  # redirection, so what either writes to stderr lands on the terminal geex draws on, under the
  # renderer, and scrambles the screen (BUG-30): `inotifywait`'s complaints (a folder it can't
  # watch, the limit on watches reached), and the shell's own `kill: No such process` when the
  # watch ends after `inotifywait` has exited. So the `executable_file` given here begins with
  # `exec 2>>LOG;`, which sends that shell's stderr, and its children's, to the log; `$!` is
  # still `inotifywait`'s pid, so the library's kill still reaches it. Without `inotifywait`
  # nothing is set: the library declines to start a watch and says so in the log, as before.
  defp quiet_inotifywait(nil, _log), do: :ok

  defp quiet_inotifywait(inotifywait, log) do
    env = Application.get_env(:file_system, :fs_inotify, [])
    command = inotifywait_command(Path.expand(inotifywait), log)
    Application.put_env(:file_system, :fs_inotify, Keyword.put(env, :executable_file, command))
  end

  @doc false
  # What `quiet_inotifywait/2` sets as `file_system`'s `executable_file`: the shell's stderr to
  # `log`, then `inotifywait`, each path quoted for the shell the library hands it to.
  @spec inotifywait_command(Path.t(), Path.t()) :: String.t()
  def inotifywait_command(inotifywait, log),
    do: "exec 2>>#{sh_quote(log)}; #{sh_quote(inotifywait)}"

  defp sh_quote(s), do: "'" <> String.replace(s, "'", ~S('\'')) <> "'"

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
