defmodule Geex.Watch do
  @moduledoc """
  A file watch: the changes in `dirs` (not in their subdirectories), sent to the process that
  started it as `{:file_event, watch, what}`, for as long as that process is there or until it ends the
  watch. `what` is:

  - `:ready`, once the watch is in place, and each time it is again. What changed before that isn't told,
    so whoever can't miss a change looks for itself then. It takes a few milliseconds, and some hundreds
    beside busy cores;
  - `{path, events}`, a change;
  - `{dir, [:gone]}`, once, when the folder at `dir`, one of `dirs`, isn't the one watched any more, and so
    none in it is: it was deleted or moved away, or another was put in its place, or a folder it is in was.
    Or it wasn't there to be watched.

  The tree's watcher, `Geex.Reconcile` and the installed packages' watcher start their watches here.

  ## It is kept up

  **A watch is on a folder, not on its name** (BUG-75, BUG-76). What comes to be at `dir` then, at a checkout
  and back, say, is another folder, which this watch isn't on. Where the folder above is one of `dirs` too,
  that one's events tell of it, and watching it is for the owner to ask. Any other is looked for: the watch
  is put in place again once there is a folder at its path, which may be at once.

  The system tells that a folder itself went, but not that one above it did, nor of a deleted one while a
  process is in it, a shell, say. So `Geex.Watch.Looker` looks, once a second, whether the folder at its
  path is the one watched.

  The watch is put in place again as well when `inotifywait` ended by itself: one of its folders went as it
  started, or the system's limits on inotify are reached. That is tried without end, sooner at first,
  every five seconds after some tries in a row, and once a minute after half a minute of them (BUG-81); the
  log says so once, with the reason `inotifywait` gave.

  ## On Linux it is geex's own

  (BUG-34.) It is one `inotifywait`, given the arguments the
  `file_system` library gives it and read with the library's parser
  (`FileSystem.Backends.FSInotify.parse_options/1` and `parse_line/1`), so the events are the
  library's, but under a shell of geex's own. The library's shell
  (`inotifywait … & PID=$!; read a; kill -KILL $PID`) waits on its stdin until the VM closes it.
  So an `inotifywait` that exited on its own left that shell and the port open: nothing came any more, and
  nothing to say so.

  This shell waits for `inotifywait` and ends with it, and so does the port. Two more processes guard it.
  The first reads the shell's stdin, and when the VM closes it (the watch was stopped, or the VM died,
  however it died), it KILLs the shell's process group. The second reads a pipe from the first, and does
  the same when the first ends, however it ended. So whichever one process of a watch is KILLed, none of the
  others outlives the watch (ADR-0034's 2026-12-11 amendment on BUG-34's leftovers).

  The group holds only this watch, because the VM starts each port program in a session of its own
  (`Geex.Shell`). The guards kill the group, not `inotifywait`'s pid: once the shell has reaped
  `inotifywait`, that pid can be given to another process, but a group lasts while any of its
  processes is there.

  The shell's stderr goes to the `:watch_log` file when that is set. The terminal UI sets it to the log
  (BUG-30), so nothing is written under the renderer. `inotifywait`'s is read with its events: it says
  there when its watches are in place, and what it complains of.
  Without `inotifywait` (inotify-tools) no watch starts: `:ignore`, with a warning. It is the one on
  the PATH, or the one `FILESYSTEM_FSINOTIFY_EXECUTABLE_FILE` names, the library's own variable.

  ## Elsewhere

  On macOS it is the library's own worker, kept up in the same way.
  """

  use GenServer
  require Logger

  alias FileSystem.Backends.FSInotify
  alias Geex.Watch.Looker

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
  # - `inotifywait`'s stderr is the port's too, for its word that the watches are in place.
  # - The shell ends with `inotifywait`'s status. The guards are left to the port's end: it closes
  #   with the watch, and the first one to notice takes the other with it.
  @script ~S"""
  log=$1
  shift
  if [ -n "$log" ] && { true >>"$log"; } 2>/dev/null; then exec 2>>"$log"; fi
  end_all() { kill -s KILL -- "-$$" 2>/dev/null; }
  exec 3<&0
  "$@" 3<&- 2>&1 &
  p=$!
  { read -r a <&3; end_all; } | { exec >/dev/null; read -r a; end_all; } &
  wait "$p"
  """

  # Names the `inotifywait` to run, as it does for the `file_system` library.
  @named "FILESYSTEM_FSINOTIFY_EXECUTABLE_FILE"

  # What the library has `inotifywait` put between a folder, the events and a name.
  @between <<1>>

  # What happens to a name when it comes to be something else's, or nothing's.
  @other [:deleted, :moved_from, :created, :moved_to]

  # How long until it is put in place again: the first of these, and when `inotifywait` ended by itself, up
  # to the second. After so many ends in a row, half a minute of them, it is the third: it won't be soon, and
  # every file open may have a watch that waits.
  @first_ms 100
  @most_ms 5_000
  @often 12
  @seldom_ms 60_000
  # So many of them, and the log says it: a checkout can have a folder gone at some.
  @worth_saying 6

  @doc """
  Watches `dirs` for the caller (see the moduledoc). Options:

  - `:inotifywait`, the program's name or path (default: see the moduledoc), or `:library` for the
    library's own worker, which is the default on other systems than Linux;
  - `:log`, where the shell's stderr goes (default: the `:watch_log` setting; `nil` means the VM's own
    stderr).
  """
  @spec start_link([Path.t()], keyword()) :: GenServer.on_start()
  def start_link(dirs, opts \\ []), do: GenServer.start_link(__MODULE__, {dirs, self(), opts})

  @doc """
  Which folder is at `dir`, by its device and its number there. Nil when there is none that can be watched:
  nothing is there or no folder, or you may not read it. `inotifywait` ends at the
  first one it can't watch, whichever others it was given: one that isn't there, or one you may not
  read, as a database container's data often is, git ignoring it or not (BUG-57).
  """
  @spec id(Path.t()) :: Looker.id()
  def id(dir) do
    case Geex.Disk.stat(dir) do
      {:ok, %{type: :directory, access: access} = stat} when access in [:read, :read_write] ->
        {stat.major_device, stat.inode}

      _ ->
        nil
    end
  end

  @doc "Whether `dir` can be watched (`id/1`)."
  @spec watchable?(Path.t()) :: boolean()
  def watchable?(dir), do: id(dir) != nil

  @impl true
  def init({dirs, owner, opts}) do
    # What runs for this watch is linked to it, and may end. The owner is the parent: its exit stops the watch.
    Process.flag(:trap_exit, true)

    case program(opts) do
      nil ->
        :ignore

      program ->
        dirs = MapSet.new(dirs, &Path.absname/1)
        # Those with none of the others right above them, which would tell of them.
        tops = Enum.reject(dirs, &(Path.dirname(&1) in dirs and &1 != "/"))

        state = %{
          owner: owner,
          program: program,
          log: Keyword.get_lazy(opts, :log, fn -> Application.get_env(:geex, :watch_log) end),
          dirs: dirs,
          # Which folder each of those is (`id/1`): `:new` at first, nil once the owner was told of it gone.
          tops: Map.new(tops, &{&1, :new}),
          looker: nil,
          # The port of the shell, or the library's worker. Nil while there is nothing to watch, and while
          # waiting for `again`, a timer.
          running: nil,
          again: nil,
          # Since when it is in place, if it is, how often in a row it ended by itself, and whether the log
          # has it.
          since: nil,
          ends: 0,
          said?: false,
          # What `inotifywait` said last that isn't an event: why it ends.
          odd: nil
        }

        # A disk that hangs holds this process, not the owner.
        {:ok, state, {:continue, :place}}
    end
  end

  defp program(opts) do
    default = if match?({:unix, :linux}, :os.type()), do: inotifywait(), else: :library

    case Keyword.get(opts, :inotifywait, default) do
      :library ->
        with {:ok, _} <- FileSystem.Backend.backend(nil), do: :library, else: (_ -> nil)

      name ->
        found = System.find_executable(name)

        unless found do
          Logger.warning(
            "geex watch: no #{name} to run (inotify-tools): changes made outside geex aren't seen"
          )
        end

        found
    end
  end

  defp inotifywait do
    case System.get_env(@named, "") do
      "" -> "inotifywait"
      path -> path
    end
  end

  @impl true
  def handle_continue(:place, state), do: {:noreply, place(state)}

  @impl true
  def handle_info({:timeout, timer, :again}, %{again: timer} = state),
    do: {:noreply, place(%{state | again: nil})}

  # One of `tops` isn't what it was: there is another folder at its path, or one again, or none now. While
  # waiting to try again, that is yet to be found out.
  def handle_info({:geex_other, dirs}, %{again: nil} = state),
    do: {:noreply, dirs |> Enum.reduce(state, &gone/2) |> anew()}

  # The looker that comes after it doesn't know what it was asked.
  def handle_info({:DOWN, looker, :process, _, _}, %{looker: looker} = state) do
    Process.send_after(self(), :ask, @first_ms)
    {:noreply, %{state | looker: nil}}
  end

  def handle_info(:ask, state), do: {:noreply, ask(state)}

  def handle_info({port, {:data, {:eol, line}}}, %{running: port} = state),
    do: {:noreply, line(String.split(line, @between), line, state)}

  # `inotifywait` ended, and its shell with it.
  def handle_info({port, {:exit_status, status}}, %{running: port} = state),
    do: {:noreply, ended(state, "status #{status}")}

  def handle_info({:EXIT, running, reason}, %{running: running} = state),
    do: {:noreply, ended(state, inspect(reason))}

  # The library's worker doesn't exit when its program does: it says so, and stays.
  def handle_info({:file_event, worker, :stop}, %{running: worker} = state),
    do: {:noreply, ended(state, "its program stopped")}

  def handle_info({:file_event, worker, what}, %{running: worker} = state),
    do: {:noreply, tell(state, what)}

  def handle_info(_msg, state), do: {:noreply, state}

  # The library's worker doesn't end with a watch that was stopped.
  @impl true
  def terminate(_reason, state), do: stop(state.running)

  defp tell(state, what) do
    send(state.owner, {:file_event, self(), what})
    state
  end

  defp line([_], "Setting up watches" <> _, state), do: state
  defp line([_], "Watches established" <> _, state), do: ready(state)

  # The folder itself went. The library's parser has no word for it.
  defp line([dir, what, ""], _line, state)
       when dir != "" and what in ["DELETE_SELF", "MOVE_SELF"],
       do: went(folder(dir), state)

  defp line([dir, what, _name], line, state) when dir != "" and what != "" do
    {path, events} = FSInotify.parse_line(line)
    state = if Enum.any?(events, &(&1 in @other)), do: went(path, state), else: state
    tell(state, {path, events})
  end

  # What it has to say before it ends, or the rest of a name with a line break in it.
  defp line(_parts, line, state), do: %{state | odd: line}

  # A folder as it was given: `inotifywait` ends each with a slash.
  defp folder("/"), do: "/"
  defp folder(dir), do: String.trim_trailing(dir, "/")

  # What is at `path` isn't what was there. If that is a folder watched, it is gone; and looked for, if
  # nothing else tells what comes in its place.
  defp went(path, state) do
    cond do
      path not in state.dirs -> state
      is_map_key(state.tops, path) -> path |> gone(state) |> anew()
      true -> gone(path, state)
    end
  end

  # Tell the owner, unless it knows, before it is told what came instead. The folders in it went with it.
  defp gone(dir, %{dirs: dirs, tops: tops} = state) do
    cond do
      dir not in dirs or Map.get(tops, dir, :new) == nil ->
        state

      is_map_key(tops, dir) ->
        tops = tops |> Map.reject(fn {top, _} -> in?(top, dir) end) |> Map.put(dir, nil)
        tell(%{state | dirs: MapSet.reject(dirs, &in?(&1, dir)), tops: tops}, {dir, [:gone]})

      true ->
        tops = Map.reject(tops, fn {top, _} -> in?(top, dir) end)
        dirs = MapSet.reject(dirs, &(&1 == dir or in?(&1, dir)))
        tell(%{state | dirs: dirs, tops: tops}, {dir, [:gone]})
    end
  end

  defp in?(path, "/"), do: path != "/"
  defp in?(path, dir), do: String.starts_with?(path, dir <> "/")

  # Watch those of `dirs` that are there. Which folder each is gets asked before: one that comes in its
  # place meanwhile is another one to the looker.
  defp place(state) do
    ids = Map.new(state.dirs, &{&1, id(&1)})
    missing = for {dir, nil} <- ids, do: dir
    state = Enum.reduce(Enum.sort(missing), state, &gone/2)
    there = Enum.filter(state.dirs, &ids[&1])
    state = %{state | tops: Map.new(state.tops, fn {top, _} -> {top, ids[top]} end)}
    state = ask(state)

    if there == [] do
      Logger.info("geex watch: not there, watched once it is: #{inspect(Map.keys(state.tops))}")
      state
    else
      start(state, there)
    end
  end

  # To be told when one of `tops` is another, or is there.
  defp ask(state) do
    Looker.ask(state.tops)
    %{state | looker: state.looker || Process.monitor(Looker)}
  end

  defp start(%{program: :library} = state, dirs) do
    # The library starts its program in a process of its own.
    Geex.Program.leave_gone()

    case FileSystem.start_link(dirs: dirs, recursive: false) do
      {:ok, worker} ->
        FileSystem.subscribe(worker)
        # It doesn't say when it is in place.
        ready(%{state | running: worker})

      other ->
        ended(state, inspect(other))
    end
  end

  defp start(state, dirs) do
    # The folders are added here, as the bytes they are: the library makes characters of them,
    # and raises on a name that isn't UTF-8, which stopped the watch of every folder beside it.
    {:ok, args} = FSInotify.parse_options(dirs: [], recursive: false)
    # Not quiet, so that it says when it is in place; and it tells of the folders themselves.
    args = (args -- [~c"--quiet"]) ++ ~w(-e delete_self -e move_self)
    args = ["-c", @script, "geex-watch", state.log || "", state.program | args ++ dirs]
    sh = System.find_executable("sh") || "/bin/sh"
    options = [:binary, :exit_status, line: 16_384, args: args]
    %{state | running: Geex.Program.open({:spawn_executable, sh}, options)}
  rescue
    # As when the VM can't have another process or file.
    error in ErlangError -> ended(state, Exception.message(error))
  end

  defp ready(state), do: tell(%{state | since: now()}, :ready)

  # There is another folder, or none, where one was watched. If the watch was in place, what ended before
  # that isn't in a row with what ends next.
  defp anew(state), do: again(if(state.since, do: %{state | ends: 0}, else: state), @first_ms)

  # Ended by itself, or never began.
  defp ended(state, how) do
    ends = in_a_row(state.ends, state.since && now() - state.since)
    said? = ends > 1 and state.said?

    if ends >= @worth_saying and not said? do
      Logger.warning(
        "geex watch: can't watch #{inspect(Enum.sort(state.dirs), limit: 5)} (#{how}" <>
          "#{if state.odd, do: ": " <> inspect(state.odd, printable_limit: 500)}); it is tried " <>
          "again and again, and until then changes made outside geex aren't seen"
      )
    end

    again(%{state | ends: ends, said?: said? or ends >= @worth_saying}, wait_ms(ends))
  end

  # Not in place, or not on every folder it should be: end what there is, and try again in a while.
  defp again(state, ms) do
    stop(state.running)
    %{state | running: nil, since: nil, again: :erlang.start_timer(ms, self(), :again)}
  end

  @doc """
  How many ends in a row it is with one after `ends` others, of a watch that was in place for `held` ms, or
  nil for not at all. The row is over once one was in place for as long as it had been waited for, or five
  seconds. So one that ends as soon as it is in place is waited for longer each time.

      iex> {Geex.Watch.in_a_row(0, nil), Geex.Watch.in_a_row(3, nil), Geex.Watch.in_a_row(3, 399)}
      {1, 4, 4}
      iex> {Geex.Watch.in_a_row(3, 400), Geex.Watch.in_a_row(50, 4_999), Geex.Watch.in_a_row(50, 5_000)}
      {1, 51, 1}
  """
  @spec in_a_row(non_neg_integer(), integer() | nil) :: pos_integer()
  def in_a_row(ends, nil), do: ends + 1

  def in_a_row(ends, held),
    do: if(held >= min(wait_ms(max(ends, 1)), @most_ms), do: 1, else: ends + 1)

  @doc """
  How long to wait after so many ends in a row.

      iex> Enum.map(1..14, &Geex.Watch.wait_ms/1)
      [100, 200, 400, 800, 1600, 3200, 5000, 5000, 5000, 5000, 5000, 5000, 60000, 60000]
  """
  @spec wait_ms(pos_integer()) :: pos_integer()
  def wait_ms(ends) when ends > @often, do: @seldom_ms
  def wait_ms(ends), do: min(@first_ms * 2 ** (ends - 1), @most_ms)

  defp stop(nil), do: :ok

  # The VM's end of the shell's stdin closes, and the guards see to the rest.
  defp stop(port) when is_port(port) do
    Port.close(port)
  rescue
    # It closed by itself just now.
    ArgumentError -> :ok
  end

  defp stop(worker) do
    Process.unlink(worker)
    Process.exit(worker, :shutdown)
  end

  defp now, do: System.monotonic_time(:millisecond)
end
