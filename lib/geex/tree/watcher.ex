defmodule Geex.Tree.Watcher do
  @moduledoc """
  Tells the loop when files under the tree's root are created, deleted or renamed, so the tree
  and the finder follow them by themselves ([ADR-0034](../../../doc/adr/0034-panes-tree-edits-hold.md)
  §5, amended).

  Each read of the tree (`Geex.Loop`'s reader process) hands over the directories that the files it
  listed are in, with `watch/4`. This process watches those, the root, and each one's
  immediate subdirectories (a dot folder too, never a version control folder or a symlinked one,
  BUG-24/25), **without** recursion: an ignored tree like `_build/` or `deps/` is never descended
  into, while a new directory beside the files
  is seen as soon as it is made. A create, delete or move there, or a directory that was shut or opened
  (`chmod`), sends the loop `{:geex_tree_changed, root}` once, `delay_ms` after the first event of a
  burst; the loop reads the files again, off the loop (ADR-0035), and that read hands over the new
  directories.

  A change to a file's content doesn't move the tree, but may be one git has something to say about.
  Nor does one in the folder git keeps the repository in (`Geex.Git.dir/1`, watched too, without its
  subdirectories), where a commit leaves its traces and no other file changes. Either sends
  `{:geex_tree_touched, root}`, once a burst, unless the burst is already a `:geex_tree_changed`
  ([ADR-0060](../../../doc/adr/0060-what-git-says-in-the-tree.md)). But what git lists changes with a
  `.gitignore` and with its index (`git rm --cached`, `git add -f`), though no file comes or goes: those
  have the files read again (BUG-83), the index only when other names are in it. git writes it at every
  commit and many a `git status` too, with the names it had.

  A directory made (or moved in) is watched, at the burst's end, with everything under it that git doesn't
  ignore, and stays watched while it exists, even empty: `mkdir -p a/b`, then a file in `a/b`
  later, is seen. Without that, `a/b` would wait for a read to list a file in it.

  A directory that goes is out of the set at once, with everything under it, whether or not another is
  there by the time anyone looks: a watch is on the directory, not on its name. So the one made in its
  place (a checkout and back, a stash and its pop) is a new one, and is watched (BUG-75).

  A directory you may not read is left out: one such ends the watch of all the others (BUG-57).

  The watch is one `Geex.Watch` (`inotifywait`) over every directory, which keeps itself up. When the set
  changes, a new one takes its place. What happens before a watch is in place is no event, so the tree is
  read once more each time one says that it is. That finds a root again that was gone for a while, too
  (BUG-82): the watch looks for it. If `inotify-tools` is missing, the tree is re-read only on
  `Alt+F`/`Alt+T`, as before, and the log says so once. A root with more than 4096 such directories is
  watched at the root and its own subdirectories only, without that second read, and a directory made
  there is for the next one to find.
  """

  use GenServer
  require Logger

  import Geex.Watch, only: [watchable?: 1]

  @max_dirs 4096
  @default_delay_ms 150

  # What `file_system` calls them on Linux, then on macOS (BUG-71).
  @tree_events [:created, :deleted, :moved_to, :moved_from, :removed, :renamed]

  def start_link(opts \\ []) do
    GenServer.start_link(__MODULE__, opts, name: Keyword.get(opts, :name, __MODULE__))
  end

  @doc """
  Watch `root`, given the directories (relative to it, `"."` for the root) that the files just listed
  are in (`dirs_of/1`); tell `notify` of changes. A no-op when the watcher isn't running (tests,
  headless).
  """
  @spec watch(GenServer.server(), String.t(), [String.t()], pid()) :: :ok
  def watch(server \\ __MODULE__, root, dirs, notify) do
    if alive?(server), do: GenServer.cast(server, {:watch, root, dirs, notify})
    :ok
  end

  @doc """
  The directories that `files` (paths relative to the root) are in, each once, those with no file
  directly in them too: what a read hands to `watch/4`.

      iex> files = ["README.md", "lib/a.ex", "lib/b/c.ex", "src/main/java/D.java"]
      iex> Geex.Tree.Watcher.dirs_of(files) |> Enum.sort()
      [".", "lib", "lib/b", "src", "src/main", "src/main/java"]
  """
  @spec dirs_of([String.t()]) :: [String.t()]
  def dirs_of(files),
    do: files |> Enum.reduce(%{}, &with_above(parent(&1) || ".", &2)) |> Map.keys()

  # `dir` and those above it, as far as one that is there already: there can be millions of files. A
  # copy, as a part of it would keep all that git listed.
  defp with_above(nil, dirs), do: dirs
  defp with_above(dir, dirs) when is_map_key(dirs, dir), do: dirs
  defp with_above(dir, dirs), do: with_above(parent(dir), Map.put(dirs, :binary.copy(dir), true))

  # `Path.dirname/1` goes through a path from its start, and takes ten times as long.
  defp parent(path), do: parent(path, byte_size(path) - 1)
  defp parent(_path, -1), do: nil

  defp parent(path, at) do
    if :binary.at(path, at) == ?/, do: binary_part(path, 0, at), else: parent(path, at - 1)
  end

  @impl true
  def init(opts) do
    # A watch is linked to us; one that dies must not take the watcher down.
    Process.flag(:trap_exit, true)

    {:ok,
     %{
       root: nil,
       notify: nil,
       dirs: nil,
       # Where git keeps the repository.
       git: nil,
       # Directories made since the root was set, and what was under them (`new_dirs/2`); and those that
       # the burst under way brought.
       made: [],
       coming: [],
       # There are more than `max_dirs`, so only the top is watched.
       capped: false,
       worker: nil,
       # What the burst under way will be told as: `:changed`, `:touched`, or nil for none.
       burst: nil,
       # Whether git's index changed in it, and the names there were at the last such change (`names/1`).
       index?: false,
       names: nil,
       warned: false,
       delay_ms: Keyword.get(opts, :delay_ms, @default_delay_ms),
       max_dirs: Keyword.get(opts, :max_dirs, @max_dirs),
       start_worker: Keyword.get(opts, :start_worker, &start_filesystem/1)
     }}
  end

  @impl true
  def handle_cast({:watch, root, rel_dirs, notify}, state) do
    same_root? = state.root == root
    made = if same_root?, do: Enum.filter(state.made, &folder?(&1, root)), else: []
    git = Geex.Git.dir(root)
    besides = if git && watchable?(git), do: [git], else: []
    {n, dirs} = watch_dirs(root, rel_dirs, made, state.max_dirs)
    dirs = Enum.sort(Enum.uniq(dirs ++ besides))
    capped? = n > state.max_dirs

    if capped? and not (same_root? and state.capped),
      do: Logger.warning("geex tree: #{root} has #{n} directories; only its top is watched")

    state = %{state | notify: notify, made: made, git: git, capped: capped?}

    if state.worker != nil and same_root? and state.dirs == dirs,
      do: {:noreply, state},
      else: {:noreply, restart(%{state | root: root}, dirs)}
  end

  # What changed between the read that named the directories and now is no event: the files are read
  # again, and the directories that came with no file in them are looked for, which no read lists. Not
  # where only the top is watched: a read can take long there (a home directory's 25 seconds), and most
  # of what it could find isn't told of later either.
  @impl true
  def handle_info({:file_event, worker, :ready}, %{worker: worker} = state) do
    state = made_dirs(state, state.made)
    {:noreply, if(state.capped, do: state, else: burst(state, :changed))}
  end

  # With those in it. If it is there again, it comes back by its own event, or by the read that this
  # brings. For the root the watch itself looks.
  def handle_info({:file_event, worker, {dir, [:gone]}}, %{worker: worker} = state) do
    dirs = Enum.reject(state.dirs, &(&1 == dir or String.starts_with?(&1, dir <> "/")))
    dirs = if dir == Path.expand(state.root), do: Enum.sort([dir | dirs]), else: dirs
    {:noreply, burst(%{state | dirs: dirs}, :changed)}
  end

  def handle_info({:file_event, worker, {path, events}}, %{worker: worker} = state) do
    cond do
      state.git && String.starts_with?(path, state.git <> "/") ->
        case Path.relative_to(path, state.git) do
          # Of an index in two, git sets the larger part's date whenever it reads it, so geex's own
          # question would bring the next one, without end. When the index changes, `index` does.
          "sharedindex." <> _ -> {:noreply, state}
          # It comes as another file, moved there. A long read isn't worth it (as after `:ready`).
          "index" when not state.capped -> {:noreply, burst(%{state | index?: true}, :touched)}
          _ -> {:noreply, burst(state, :touched)}
        end

      Enum.any?(events, &(&1 in @tree_events)) or (:isdir in events and :attribute in events) ->
        came? = :isdir in events and Enum.any?(events, &(&1 in [:created, :moved_to]))
        coming = if came?, do: [Path.expand(path) | state.coming], else: state.coming
        {:noreply, burst(%{state | coming: coming}, :changed)}

      Path.basename(path) == ".gitignore" ->
        {:noreply, burst(state, :changed)}

      true ->
        {:noreply, burst(state, :touched)}
    end
  end

  def handle_info(:burst, state) do
    state = made_dirs(%{state | coming: []}, Enum.uniq(state.coming))
    state = if state.index?, do: index(state), else: state
    message = if state.burst == :changed, do: :geex_tree_changed, else: :geex_tree_touched
    if state.notify, do: send(state.notify, {message, state.root})
    {:noreply, %{state | burst: nil}}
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

  # A read looks at every file, which takes seconds of CPU for 100,000 of them, and the names some 50 ms.
  defp index(state) do
    names = names(state.root)
    burst = if names == state.names, do: state.burst, else: :changed
    %{state | index?: false, names: names, burst: burst}
  end

  @doc false
  # What the names in git's index come to: the same as long as they are. Nil where git has none to say.
  @spec names(String.t()) :: binary() | nil
  def names(root) do
    case Geex.Git.run(["-C", root, "ls-files", "--cached", "-z"]) do
      {out, 0} -> :erlang.md5(out)
      _ -> nil
    end
  end

  # Directories were made or moved in: watch them and what's under them now, so files written there
  # later are seen whether or not a read has listed one yet. Their own subdirectories made later
  # come here by their own events. Not where only the top is watched: the next read would leave them out
  # again, and the watch after it bring them back, without end.
  defp made_dirs(state, []), do: state

  defp made_dirs(%{dirs: dirs, capped: false} = state, paths) when is_list(dirs) do
    case new_dirs(state.root, paths) -- dirs do
      [] ->
        state

      found ->
        made = Enum.uniq(state.made ++ found)
        restart(%{state | made: made}, Enum.sort(dirs ++ found))
    end
  end

  defp made_dirs(state, _paths), do: state

  @doc false
  # `dirs`, those that are a folder under `root` (`folder?/2`), and every directory under them, each once,
  # level by level, but version control's own folders (`.git`, `.hg`, `.svn`; a dot folder is watched like
  # any other, BUG-25) and what git ignores, and what can't be watched (`Geex.Watch.watchable?/1`); at most
  # @max_dirs.
  @spec new_dirs(String.t(), [String.t()]) :: [String.t()]
  def new_dirs(root, dirs) do
    case Enum.filter(dirs, &folder?(&1, root)) do
      [] -> []
      dirs -> new_dirs(if(Geex.Git.work_tree(root) == :ok, do: root), dirs, [])
    end
  end

  # Whether `dir` can be watched, and no link is on the way to it from `root`. A link can come in the place
  # of a folder that was made, or of one above it, and a linked folder isn't watched (BUG-24).
  defp folder?(dir, root), do: watchable?(dir) and unlinked?(dir, Path.expand(root))

  defp unlinked?(root, root), do: true
  defp unlinked?("/", _root), do: false

  defp unlinked?(dir, root) do
    match?({:ok, %{type: :directory}}, Geex.Disk.lstat(dir)) and
      unlinked?(Path.dirname(dir), root)
  end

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
      else: new_dirs(root, Enum.flat_map(level, &subdirs/1) -- acc, acc)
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

  # The directories to watch, absolute: the root, there or not (a file opened in a folder that doesn't
  # exist yet), and of these each one there and readable (`Geex.Watch.watchable?/1`, which leaves out what
  # a database container keeps, BUG-57): each that a listed file is in, and each one's immediate
  # subdirectories, a dot folder too, never a version control folder or a symlinked one (`subdirs/1`), and
  # those `made`. And how many that is; past `max`, they are the root and its own subdirectories.
  defp watch_dirs(root, rel_dirs, _made, max) when length(rel_dirs) > max,
    do: {length(rel_dirs), root |> Path.expand() |> top()}

  defp watch_dirs(root, rel_dirs, made, max) do
    root = Path.expand(root)
    held = Enum.uniq([root | Enum.map(rel_dirs, &Path.expand(&1, root))])
    others = Enum.uniq(held ++ Enum.flat_map(held, &subdirs/1) ++ made) -- [root]
    dirs = [root | Enum.filter(others, &watchable?/1)]
    {length(dirs), if(length(dirs) > max, do: top(root), else: dirs)}
  end

  defp top(root), do: [root | root |> subdirs() |> Enum.filter(&watchable?/1)]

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
