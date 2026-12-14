defmodule Geex.Tree.Watcher do
  @moduledoc """
  Tells the loop when files under the tree's root are created, deleted or renamed, so the tree
  and the finder follow them by themselves ([ADR-0034](../../../doc/adr/0034-panes-tree-edits-hold.md)
  §5, amended).

  Each read of the tree (`Geex.Loop`'s reader process) hands over the directories that hold the
  files it listed, with `watch/4`. This process watches those, the root, and each one's
  immediate subdirectories (a dot folder too, never a version control folder or a symlinked one,
  BUG-24/25), **without** recursion: an ignored tree like `_build/` or `deps/` is never descended
  into, while a new directory beside the files
  is seen as soon as it is made. A create, delete or move there sends the loop
  `{:geex_tree_changed, root}` once, `delay_ms` after the first event of a burst; the loop reads
  the files again, off the loop (ADR-0035), and that read hands over the new directories.

  A change to a file's content doesn't move the tree, but may be one git has something to say about.
  Nor does one in the folder git keeps the repository in (`Geex.Git.dir/1`, watched too, without its
  subdirectories), where a commit leaves its traces and no other file changes. Either sends
  `{:geex_tree_touched, root}`, once a burst, unless the burst is already a `:geex_tree_changed`
  ([ADR-0060](../../../doc/adr/0060-what-git-says-in-the-tree.md)).

  A directory made (or moved in) is watched at once with everything under it that git doesn't
  ignore, and stays watched while it exists, even empty: `mkdir -p a/b`, then a file in `a/b`
  later, is seen. Without that, `a/b` would wait for a read to list a file in it.

  A directory you may not read is left out: one such ends the watch of all the others (BUG-57).

  The watch is one `Geex.Watch` (`inotifywait`) over every directory. When the set changes, a
  new watch starts before the old one stops, so nothing falls in between. If `inotify-tools` is
  missing, the tree is re-read only on `Alt+F`/`Alt+T`, as before, and the log says so once. A
  root with more than 4096 such directories is watched at the root and its own subdirectories
  only.
  """

  use GenServer
  require Logger

  @max_dirs 4096
  @default_delay_ms 150

  # What `file_system` calls them on Linux, then on macOS (BUG-71).
  @tree_events [:created, :deleted, :moved_to, :moved_from, :removed, :renamed]

  def start_link(opts \\ []) do
    GenServer.start_link(__MODULE__, opts, name: Keyword.get(opts, :name, __MODULE__))
  end

  @doc """
  Watch `root`, given the directories (relative to it, `"."` for the root) that hold the files
  just listed; tell `notify` of changes. A no-op when the watcher isn't running (tests,
  headless).
  """
  @spec watch(GenServer.server(), String.t(), [String.t()], pid()) :: :ok
  def watch(server \\ __MODULE__, root, dirs, notify) do
    if alive?(server), do: GenServer.cast(server, {:watch, root, dirs, notify})
    :ok
  end

  @doc """
  The directories that hold `files` (paths relative to the root), each once: what a read hands
  to `watch/4`.

      iex> Geex.Tree.Watcher.dirs_of(["README.md", "lib/a.ex", "lib/b/c.ex", "lib/d.ex"])
      [".", "lib", "lib/b"]
  """
  @spec dirs_of([String.t()]) :: [String.t()]
  def dirs_of(files), do: files |> Enum.map(&Path.dirname/1) |> Enum.uniq()

  @impl true
  def init(opts) do
    # `FileSystem.start_link/1` links the worker to us; a worker that dies must not take the
    # watcher down.
    Process.flag(:trap_exit, true)

    {:ok,
     %{
       root: nil,
       notify: nil,
       dirs: nil,
       # Where git keeps the repository.
       git: nil,
       # Directories made since the root was set, and what was under them (`new_dirs/2`).
       made: [],
       worker: nil,
       # What the burst under way will be told as: `:changed`, `:touched`, or nil for none.
       burst: nil,
       failures: 0,
       warned: false,
       delay_ms: Keyword.get(opts, :delay_ms, @default_delay_ms),
       start_worker: Keyword.get(opts, :start_worker, &start_filesystem/1)
     }}
  end

  @impl true
  def handle_cast({:watch, root, rel_dirs, notify}, state) do
    made = if state.root == root, do: Enum.filter(state.made, &watchable?/1), else: []
    git = Geex.Git.dir(root)
    state = %{state | notify: notify, made: made, git: git}
    besides = if git && watchable?(git), do: [git], else: []

    dirs =
      case watch_dirs(root, rel_dirs) do
        {:ok, dirs} ->
          Enum.sort(Enum.uniq(dirs ++ made ++ besides))

        {:capped, n, dirs} ->
          dirs = Enum.sort(Enum.uniq(dirs ++ besides))

          if state.dirs != dirs,
            do: Logger.warning("geex tree: #{root} has #{n} directories; only its top is watched")

          dirs
      end

    if state.worker != nil and state.root == root and state.dirs == dirs,
      do: {:noreply, state},
      else: {:noreply, restart(%{state | root: root}, dirs)}
  end

  @impl true
  def handle_info({:file_event, worker, {path, events}}, %{worker: worker} = state) do
    state = %{state | failures: 0}

    cond do
      state.git && String.starts_with?(path, state.git <> "/") ->
        # Of an index in two, git sets the larger part's date whenever it reads it, so geex's own
        # question would bring the next one, without end. When the index changes, `index` does.
        if String.starts_with?(Path.basename(path), "sharedindex."),
          do: {:noreply, state},
          else: {:noreply, burst(state, :touched)}

      Enum.any?(events, &(&1 in @tree_events)) ->
        made? = :isdir in events and Enum.any?(events, &(&1 in [:created, :moved_to]))
        state = if made?, do: made_dir(state, Path.expand(path)), else: state
        {:noreply, burst(state, :changed)}

      true ->
        {:noreply, burst(state, :touched)}
    end
  end

  def handle_info(:burst, state) do
    message = if state.burst == :changed, do: :geex_tree_changed, else: :geex_tree_touched
    if state.notify, do: send(state.notify, {message, state.root})
    {:noreply, %{state | burst: nil}}
  end

  # The worker stopped: `inotifywait` exited, as it does when a directory it was given is gone
  # by the time it starts. The loop reads the files again, and that read restarts the watch
  # with the directories as they are now. Twice in a row with no event between, it gives up
  # until the next read.
  def handle_info({:file_event, worker, :stop}, %{worker: worker} = state) do
    state = %{state | worker: nil, dirs: nil, failures: state.failures + 1}

    if state.failures <= 2 do
      if state.notify, do: send(state.notify, {:geex_tree_changed, state.root})
    else
      Logger.warning("geex tree: the file watch keeps stopping; new files show on Alt+F")
    end

    {:noreply, state}
  end

  def handle_info({:EXIT, worker, reason}, %{worker: worker} = state) when reason != :normal do
    Logger.warning("geex tree: the file watch ended (#{inspect(reason)})")
    {:noreply, %{state | worker: nil, dirs: nil}}
  end

  def handle_info(_msg, state), do: {:noreply, state}

  # One message a burst: that the tree changed says that its files were touched too, since a read of
  # the tree asks git about them.
  defp burst(%{burst: nil} = state, kind) do
    Process.send_after(self(), :burst, state.delay_ms)
    %{state | burst: kind}
  end

  defp burst(state, kind), do: if(kind == :changed, do: %{state | burst: kind}, else: state)

  # A directory was made or moved in: watch it and what's under it now, so files written there
  # later are seen whether or not a read has listed one yet. Its own subdirectories made later
  # come here by their own events.
  defp made_dir(%{dirs: dirs} = state, path) when is_list(dirs) do
    case new_dirs(state.root, [path]) -- dirs do
      [] ->
        state

      found ->
        made = Enum.uniq(state.made ++ found)
        restart(%{state | made: made}, Enum.sort(dirs ++ found))
    end
  end

  defp made_dir(state, _path), do: state

  @doc false
  # `dirs` and every directory under them, level by level, but version control's own folders
  # (`.git`, `.hg`, `.svn`; a dot folder is watched like any other, BUG-25) and what git ignores
  # under `root`, and what can't be watched (`watchable?/1`); at most @max_dirs.
  @spec new_dirs(String.t(), [String.t()]) :: [String.t()]
  def new_dirs(_root, []), do: []

  def new_dirs(root, dirs),
    do: new_dirs(if(Geex.Git.work_tree(root) == :ok, do: root), dirs, [])

  # The root is nil where git has nothing to say of it.
  defp new_dirs(_root, [], acc), do: acc

  defp new_dirs(root, level, acc) do
    level =
      level
      |> Enum.reject(&(Path.basename(&1) in ~w(.git .hg .svn)))
      |> Enum.filter(&watchable?/1)
      |> not_ignored(root)

    acc = acc ++ level

    if length(acc) >= @max_dirs,
      do: Enum.take(acc, @max_dirs),
      else: new_dirs(root, Enum.flat_map(level, &subdirs/1), acc)
  end

  # Drop the paths git ignores under `root`.
  defp not_ignored([], _root), do: []
  defp not_ignored(paths, nil), do: paths

  defp not_ignored(paths, root) do
    ignored =
      paths
      |> Enum.chunk_every(500)
      |> Enum.flat_map(fn chunk ->
        case Geex.Git.run(["-C", root, "check-ignore", "--" | chunk]) do
          {out, 0} -> String.split(out, "\n", trim: true)
          _none -> []
        end
      end)

    paths -- ignored
  end

  # Nothing to watch, the root not there (a file opened in a folder that doesn't exist yet): no
  # worker, as `inotifywait` given no folder only complains and exits (BUG-30). The next read
  # starts one if the root has come since.
  defp restart(state, []) do
    if state.worker, do: Process.exit(state.worker, :shutdown)
    Logger.debug("geex tree: #{state.root} isn't there; nothing to watch")
    %{state | worker: nil, dirs: nil}
  end

  # Start the new worker, then stop the old one, so no event falls between them.
  defp restart(state, dirs) do
    old = state.worker

    state =
      case state.start_worker.(dirs) do
        {:ok, worker} ->
          %{state | worker: worker, dirs: dirs}

        other ->
          unless state.warned do
            Logger.warning(
              "geex tree: can't watch #{state.root} (#{inspect(other)}); " <>
                "new files show on Alt+F or Alt+T"
            )
          end

          %{state | worker: nil, dirs: nil, warned: true}
      end

    if old, do: Process.exit(old, :shutdown)
    state
  end

  # The directories to watch, absolute, each one there and readable (`watchable?/1`): the root, each
  # that holds a listed file, and each one's immediate subdirectories, a dot folder too, never a
  # version control folder or a symlinked one (`subdirs/1`).
  defp watch_dirs(root, rel_dirs) do
    root = Path.expand(root)
    held = Enum.uniq([root | Enum.map(rel_dirs, &Path.expand(&1, root))])

    # Too many already: don't list each one's subdirectories to find out by how much.
    dirs =
      if length(held) > @max_dirs,
        do: held,
        else: Enum.uniq(held ++ Enum.flat_map(held, &subdirs/1)) |> Enum.filter(&watchable?/1)

    if length(dirs) > @max_dirs,
      do:
        {:capped, length(dirs), Enum.sort([root | subdirs(root)]) |> Enum.filter(&watchable?/1)},
      else: {:ok, Enum.sort(dirs)}
  end

  # `inotifywait` ends at the first directory it can't watch, whichever others it was given: one
  # that isn't there, or one you may not read, as a database container's data often is, git
  # ignoring it or not (BUG-57).
  defp watchable?(dir) do
    case Geex.Disk.stat(dir) do
      {:ok, %{type: :directory, access: access}} -> access in [:read, :read_write]
      _ -> false
    end
  end

  defp subdirs(dir) do
    case Geex.Disk.ls(dir) do
      {:ok, names} ->
        # A real folder only: a symlinked one is listed when opened and not watched (BUG-24), so
        # a link back to an ancestor can't loop here. Sorted: the directory's own order is the
        # filesystem's (ext4 hashes it), and the @max_dirs cut must not depend on it.
        for name <- Enum.sort(names),
            name not in ~w(.git .hg .svn),
            path = Path.join(dir, name),
            match?({:ok, %{type: :directory}}, Geex.Disk.lstat(path)),
            do: path

      {:error, _} ->
        []
    end
  end

  defp start_filesystem(dirs) do
    Geex.Watch.start_link(dirs)
  rescue
    exception -> {:error, Exception.message(exception)}
  end

  defp alive?(server) when is_atom(server), do: is_pid(Process.whereis(server))
  defp alive?(server) when is_pid(server), do: Process.alive?(server)
end
