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
  `:stop`, and the watch process ends. A second process reads the shell's stdin, and when the VM
  closes it (the watch was stopped, or the VM died, however it died), it KILLs the shell's process
  group. The group holds only this watch, because the VM starts each port program in a session of
  its own (`Geex.Shell`). It kills the group, not `inotifywait`'s pid: once the shell has reaped
  `inotifywait`, that pid can be given to another process, but a group lasts while any of its
  processes is there. So a shell KILLed alone no longer leaves `inotifywait` running after the VM
  (ADR-0041 §6): the reader still ends it. A reader KILLed alone does leave it, since nothing then
  reads the stdin.

  The owner is the caller, and it is told everything from the start. A subscription made after the
  start (`FileSystem.subscribe/1`) could miss the `:stop` of a watch that ended at once.

  The shell's stderr, `inotifywait`'s complaints included, goes to the `:watch_log` file when that
  is set. The terminal UI sets it to the log (BUG-30), so nothing is written under the renderer.
  Without `inotifywait` (inotify-tools) no watch starts: `:ignore`, with a warning.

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
  # - `exec 3<&0` keeps the port's stdin for the reader: a command run in the background gets
  #   /dev/null as its stdin.
  # - The reader's stdout is /dev/null, so it never holds the port's output open after the shell
  #   and `inotifywait` are gone.
  # - When `inotifywait` ends, the shell KILLs the reader by its pid, which is safe: the reader is
  #   the shell's own child and isn't reaped yet. Then it exits with `inotifywait`'s status.
  @script ~S"""
  log=$1
  shift
  if [ -n "$log" ] && { true >>"$log"; } 2>/dev/null; then exec 2>>"$log"; fi
  exec 3<&0
  "$@" 3<&- &
  p=$!
  { read -r a <&3; kill -s KILL -- "-$$" 2>/dev/null; } >/dev/null &
  r=$!
  wait "$p"
  s=$?
  kill -s KILL "$r" 2>/dev/null
  exit "$s"
  """

  @doc """
  Watches `dirs` for the caller (see the moduledoc). Options, on Linux only: `:inotifywait`, the
  program (default: the one on the PATH; `nil` means there is none), and `:log`, where the shell's
  stderr goes (default: the `:watch_log` setting; `nil` means the VM's own stderr).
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
    program =
      Keyword.get_lazy(opts, :inotifywait, fn -> System.find_executable("inotifywait") end)

    log = Keyword.get_lazy(opts, :log, fn -> Application.get_env(:geex, :watch_log) end)

    if program do
      # The port's exit arrives as a message. The owner is the parent: its exit stops the watch.
      Process.flag(:trap_exit, true)
      {:ok, args} = FSInotify.parse_options(dirs: dirs, recursive: false)
      sh = System.find_executable("sh") || "/bin/sh"
      args = ["-c", @script, "geex-watch", log || "", program | args]
      port = Port.open({:spawn_executable, sh}, [:binary, :exit_status, line: 16_384, args: args])
      {:ok, %{port: port, owner: owner, dirs: dirs}}
    else
      Logger.warning(
        "geex watch: no inotifywait on the PATH (inotify-tools): changes made outside geex " <>
          "aren't seen"
      )

      :ignore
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
