defmodule Geex.Watch do
  @moduledoc """
  A file watch: the changes in `dirs` (not in their subdirectories), sent to the process that
  started it as `{:file_event, watch, {path, events}}`, and as `{:file_event, watch, :stop}` when
  the watch ends on its own. The tree's watcher, `Geex.Reconcile` and the installed packages'
  watcher start their watches here.

  **On Linux the watch is geex's own** (BUG-34): one `inotifywait`, given the arguments the
  `file_system` library gives it and read with the library's parser
  (`FileSystem.Backends.FSInotify.parse_options/1` and `parse_line/1`), so the events are the
  library's, but under a shell of geex's own. The library's shell
  (`inotifywait … & PID=$!; read a; kill -KILL $PID`) waits on its stdin until the VM closes it.
  So an `inotifywait` that exited on its own (a folder gone as it started, the kernel's limits on
  inotify) left that shell and the port open: no `:stop` came, and the watch stayed dead with
  nothing to say so.

  This shell waits for `inotifywait` and ends with it. The port's exit then tells the owner
  `:stop`, and the watch process ends. Two more processes guard it. The first reads the shell's
  stdin, and when the VM closes it (the watch was stopped, or the VM died, however it died), it
  KILLs the shell's process group. The second reads a pipe from the first, and does the same when
  the first ends, however it ended. So whichever one process of a watch is KILLed, none of the
  others outlives the watch (ADR-0034's 2026-12-11 amendment on BUG-34's leftovers).

  The group holds only this watch, because the VM starts each port program in a session of its own
  (`Geex.Shell`). The guards kill the group, not `inotifywait`'s pid: once the shell has reaped
  `inotifywait`, that pid can be given to another process, but a group lasts while any of its
  processes is there.

  The owner is the caller, and it is told everything from the start. A subscription made after the
  start (`FileSystem.subscribe/1`) could miss the `:stop` of a watch that ended at once.

  The shell's stderr, `inotifywait`'s complaints included, goes to the `:watch_log` file when that
  is set. The terminal UI sets it to the log (BUG-30), so nothing is written under the renderer.
  Without `inotifywait` (inotify-tools) no watch starts: `:ignore`, with a warning. It is the one on
  the PATH, or the one `FILESYSTEM_FSINOTIFY_EXECUTABLE_FILE` names, the library's own variable.

  **Elsewhere** (macOS) the watch is the library's own worker, subscribed for the caller.
  """

  use GenServer
  require Logger

  alias FileSystem.Backends.FSInotify

  # The shell around `inotifywait`: $1 is where its stderr goes ("" for the VM's own), and the rest
  # is `inotifywait` and its arguments.
  #
  # - The log is tried with `true` before `exec` takes it. A redirection that fails on `exec` (a
  #   special builtin) ends the shell, and so the watch; one on `true` doesn't.
  # - `exec 3<&0` keeps the port's stdin for the first guard: a command run in the background gets
  #   /dev/null as its stdin.
  # - Neither guard has the port's output, so neither holds it open after the shell and
  #   `inotifywait` are gone: the first one's is the pipe to the second, the second's is /dev/null.
  #   That takes an `exec`: a redirection on the braces keeps the old output, to put back after.
  # - The shell ends with `inotifywait`'s status. The guards are left to the port's end: it closes
  #   with the watch, and the first one to notice takes the other with it.
  @script ~S"""
  log=$1
  shift
  if [ -n "$log" ] && { true >>"$log"; } 2>/dev/null; then exec 2>>"$log"; fi
  end_all() { kill -s KILL -- "-$$" 2>/dev/null; }
  exec 3<&0
  "$@" 3<&- &
  p=$!
  { read -r a <&3; end_all; } | { exec >/dev/null; read -r a; end_all; } &
  wait "$p"
  """

  # Names the `inotifywait` to run, as it does for the `file_system` library.
  @named "FILESYSTEM_FSINOTIFY_EXECUTABLE_FILE"

  @doc """
  Watches `dirs` for the caller (see the moduledoc). Options, on Linux only: `:inotifywait`, the
  program's name or path (default: see the moduledoc), and `:log`, where the shell's stderr goes
  (default: the `:watch_log` setting; `nil` means the VM's own stderr).
  """
  @spec start_link([Path.t()], keyword()) :: GenServer.on_start()
  def start_link(dirs, opts \\ []) do
    if match?({:unix, :linux}, :os.type()),
      do: GenServer.start_link(__MODULE__, {dirs, self(), opts}),
      else: library(dirs)
  end

  defp library(dirs) do
    with {:ok, worker} <- FileSystem.start_link(dirs: dirs, recursive: false) do
      FileSystem.subscribe(worker)
      {:ok, worker}
    end
  end

  @impl true
  def init({dirs, owner, opts}) do
    name = Keyword.get_lazy(opts, :inotifywait, &inotifywait/0)
    log = Keyword.get_lazy(opts, :log, fn -> Application.get_env(:geex, :watch_log) end)

    if program = System.find_executable(name) do
      # The port's exit arrives as a message. The owner is the parent: its exit stops the watch.
      Process.flag(:trap_exit, true)
      # The folders are added here, as the bytes they are: the library makes characters of them,
      # and raises on a name that isn't UTF-8, which stopped the watch of every folder beside it.
      {:ok, args} = FSInotify.parse_options(dirs: [], recursive: false)
      args = [program | args ++ Enum.map(dirs, &Path.absname/1)]
      sh = System.find_executable("sh") || "/bin/sh"
      args = ["-c", @script, "geex-watch", log || "" | args]
      port = Port.open({:spawn_executable, sh}, [:binary, :exit_status, line: 16_384, args: args])
      {:ok, %{port: port, owner: owner, dirs: dirs}}
    else
      Logger.warning(
        "geex watch: no #{name} to run (inotify-tools): changes made outside geex aren't seen"
      )

      :ignore
    end
  end

  defp inotifywait do
    case System.get_env(@named, "") do
      "" -> "inotifywait"
      path -> path
    end
  end

  @impl true
  def handle_info({port, {:data, {:eol, line}}}, %{port: port} = state) do
    send(state.owner, {:file_event, self(), FSInotify.parse_line(line)})
    {:noreply, state}
  end

  # `inotifywait` ended, and its shell with it.
  def handle_info({port, {:exit_status, status}}, %{port: port} = state) do
    Logger.debug("geex watch: inotifywait ended (#{status}) on #{inspect(state.dirs, limit: 5)}")
    stop(state)
  end

  def handle_info({:EXIT, port, _reason}, %{port: port} = state), do: stop(state)
  def handle_info(_msg, state), do: {:noreply, state}

  defp stop(state) do
    send(state.owner, {:file_event, self(), :stop})
    {:stop, :normal, state}
  end
end
