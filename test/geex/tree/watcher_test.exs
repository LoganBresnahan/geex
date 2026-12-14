defmodule Geex.Tree.WatcherTest do
  # The tree's watcher (ADR-0034 §5): which directories it watches, which events it reports, and
  # (where inotify-tools is installed) a real watch end to end.
  use ExUnit.Case, async: true
  use ExUnitProperties
  @moduletag :capture_log

  alias Geex.Tree.Watcher

  doctest Watcher

  setup do
    dir = Path.join(System.tmp_dir!(), "geex_tree_watch_#{Geex.Fixtures.uniq()}")

    for d <- ["lib/geex", "_build/dev", ".git/objects", "empty"],
        do: File.mkdir_p!(Path.join(dir, d))

    for f <- ["README.md", "lib/geex/a.ex"], do: File.write!(Path.join(dir, f), "")
    on_exit(fn -> File.rm_rf(dir) end)
    %{root: dir}
  end

  # A stand-in worker that answers FileSystem.subscribe/1, and says which directories it got.
  defp stub(test) do
    fn dirs ->
      worker =
        spawn_link(fn ->
          receive do
            {:"$gen_call", from, :subscribe} -> GenServer.reply(from, :ok)
          end

          Process.sleep(:infinity)
        end)

      send(test, {:started, worker, dirs})
      {:ok, worker}
    end
  end

  defp start(opts) do
    start_supervised!(
      {Watcher, [name: :"tree_watch_#{System.unique_integer([:positive])}"] ++ opts}
    )
  end

  test "watches the root, the directories holding files, and their subdirectories, not deeper",
       %{root: root} do
    w = start(start_worker: stub(self()))
    Watcher.watch(w, root, Watcher.dirs_of(["README.md", "lib/geex/a.ex"]), self())
    assert_receive {:started, _worker, dirs}

    # `_build` and `empty` are seen (a new file in them shows up), `_build/dev` isn't. `.git` is for
    # what git does (ADR-0060), not what is under it.
    assert dirs == [root | Enum.map(~w(.git _build empty lib lib/geex), &Path.join(root, &1))]

    # The same directories again: the same worker (once the cast is handled, no restart came).
    Watcher.watch(w, root, ["lib/geex", "."], self())
    :sys.get_state(w)
    refute_received {:started, _, _}
  end

  # Sends the watcher `events`, each a path under `root` and what happened (or `:ready`), as one burst: it
  # finds them all waiting. Returns what it told, once nothing more can come.
  defp told(w, worker, root, events) do
    :sys.suspend(w)

    for event <- events do
      event = with {path, what} <- event, do: {Path.join(root, path), what}
      send(w, {:file_event, worker, event})
    end

    :sys.resume(w)
    Geex.Wait.until(fn -> :sys.get_state(w).burst == nil end)
    told()
  end

  defp told do
    receive do
      {kind, _root} when kind in [:geex_tree_changed, :geex_tree_touched] -> [kind | told()]
    after
      0 -> []
    end
  end

  test "a burst of creates, deletes and moves is one message; so is one of a file's edits",
       %{root: root} do
    w = start(start_worker: stub(self()), delay_ms: 0)
    Watcher.watch(w, root, ["."], self())
    assert_receive {:started, worker, _dirs}

    gone = [:deleted, :moved_from, :removed]
    came = [:created, :moved_to, :renamed]

    # macOS says `:removed` and `:renamed` (BUG-71).
    for what <- came ++ gone,
        do: assert({what, told(w, worker, root, [{"x", [what]}])} == {what, [:geex_tree_changed]})

    # A folder's `chmod`: what is in it can be read now, or can't any more. A file's is no such thing.
    assert told(w, worker, root, [{"x", [:attribute, :isdir]}]) == [:geex_tree_changed]
    assert told(w, worker, root, [{"x", [:attribute]}]) == [:geex_tree_touched]

    edit = {"a.txt", [:modified, :closed]}
    assert told(w, worker, root, [edit, edit, edit]) == [:geex_tree_touched]

    # Which files git lists is another matter after this one (BUG-83).
    ignore = {"lib/.gitignore", [:modified, :closed]}
    assert told(w, worker, root, [edit, ignore, edit]) == [:geex_tree_changed]

    # The read that a change of the tree brings asks git too, so that is all there is to say.
    burst = [edit | for(what <- came ++ gone, do: {"x", [what]})] ++ [edit]
    assert told(w, worker, root, burst) == [:geex_tree_changed]

    # An event from a worker it has replaced is ignored.
    assert told(w, self(), root, [{"y", [:created]}, edit]) == []
  end

  # What git writes in its folder is files made, moved and deleted, and none of them the tree's.
  test "in git's folder, whatever comes and goes is a file's edit (ADR-0060)", %{root: root} do
    came = for path <- ~w(index.lock ORIG_HEAD), do: {path, [:created]}
    events = [{"rebase-merge", [:created, :isdir]}, {"HEAD.lock", [:moved_from]} | came]
    git = Path.join(root, ".git")

    w = start(start_worker: stub(self()), delay_ms: 0)
    Watcher.watch(w, root, ["."], self())
    assert_receive {:started, worker, dirs}
    assert git in dirs

    File.mkdir_p!(Path.join(git, "rebase-merge"))
    assert told(w, worker, git, events) == [:geex_tree_touched]
    # This one isn't a repository: no index has names.
    assert told(w, worker, git, [{"index", [:moved_to]} | events]) == [:geex_tree_touched]
    refute_received {:started, _, _}

    # The project's own, though they begin as git's folder does.
    for path <- ~w(.gitignore .github),
        do: assert(told(w, worker, root, [{path, [:created]}]) == [:geex_tree_changed])

    # The larger part of an index in two, as every look at the index leaves it.
    assert told(w, worker, git, [{"sharedindex.1a2b", [:attribute]}]) == []

    # A linked work tree's is elsewhere, where the file `.git` says.
    linked = Path.join(root, "lib")
    there = Path.join(git, "worktrees/lib")
    File.mkdir_p!(there)

    for at <- [there, "../.git/worktrees/lib"] do
      File.write!(Path.join(linked, ".git"), "gitdir: #{at}\n")
      Watcher.watch(w, root, ["."], self())
      Watcher.watch(w, linked, ["."], self())
      assert_receive {:started, worker, [^there, ^linked | _]}
      assert told(w, worker, there, events) == [:geex_tree_touched]
    end
  end

  # A rebase writes it at every step, and so does many a `git status`, with the names that were in it: in a
  # large project geex read the files without a pause.
  test "a change of git's index has the files read when other names are in it (BUG-83)", %{
    root: root
  } do
    repo = Path.join(root, "repo")
    linked = Path.join(root, "linked")
    File.mkdir!(repo)

    git = fn dir, args ->
      who = ["-c", "user.name=t", "-c", "user.email=t@example.invalid"]
      {_, 0} = System.cmd("git", ["-C", dir | who] ++ args, stderr_to_stdout: true)
    end

    for {file, text} <- [{"a", ""}, {"b.log", ""}, {".gitignore", "*.log\n"}],
        do: File.write!(Path.join(repo, file), text)

    for args <- [~w(init -q), ~w(add -A), ~w(commit -qm one), ~w(worktree add -q ../linked)],
        do: git.(repo, args)

    File.write!(Path.join(linked, "b.log"), "")

    for dir <- [repo, linked] do
      # Where its index is: a linked work tree's is elsewhere.
      kept = Geex.Git.dir(dir)
      w = start(start_worker: stub(self()), delay_ms: 0)
      Watcher.watch(w, dir, ["."], self())
      assert_receive {:started, worker, dirs}
      assert kept in dirs

      steps = [
        # What was in it before isn't known yet.
        {:geex_tree_changed, ~w(commit -q --allow-empty -m two)},
        {:geex_tree_touched, ~w(commit -q --allow-empty -m three)},
        {:geex_tree_changed, ~w(add -f b.log)},
        {:geex_tree_touched, ~w(commit -qm four)},
        {:geex_tree_changed, ~w(rm -q --cached a)},
        {:geex_tree_touched, ~w(status)}
      ]

      for {kind, args} <- steps do
        # One that isn't in it, and has an event of its own.
        put(dir, "other/" <> Enum.join(args))
        git.(dir, args)
        assert {args, told(w, worker, kept, [{"index", [:moved_to]}])} == {args, [kind]}
      end

      # With a file that came, it is one read.
      both = [{Path.join(kept, "index"), [:moved_to]}, {Path.join(dir, "new"), [:created]}]
      assert told(w, worker, "/", both) == [:geex_tree_changed]

      # git isn't asked for any other file's sake.
      git.(dir, ~w(rm -q --cached b.log))
      assert told(w, worker, dir, [{"a", [:modified]}]) == [:geex_tree_touched]
      stop_supervised!(Watcher)
    end
  end

  test "outside a repository only the tree is watched", %{root: root} do
    plain = Path.join(root, "lib")
    w = start(start_worker: stub(self()))

    # No `.git`, one that says nothing, one that names a folder that isn't there.
    for text <- [nil, "", "gitdir: /no/such/folder\n"] do
      if text, do: File.write!(Path.join(plain, ".git"), text)
      Watcher.watch(w, root, ["."], self())
      Watcher.watch(w, plain, ["."], self())
      assert_receive {:started, _worker, dirs} when hd(dirs) == plain
      assert dirs == [plain, Path.join(plain, "geex")]
    end
  end

  test "a new set of directories starts a new worker and stops the old one", %{root: root} do
    w = start(start_worker: stub(self()))
    Watcher.watch(w, root, ["."], self())
    assert_receive {:started, old, _}
    ref = Process.monitor(old)

    File.mkdir_p!(Path.join(root, "new"))
    Watcher.watch(w, root, ["."], self())
    assert_receive {:started, new, dirs}
    assert Path.join(root, "new") in dirs
    assert_receive {:DOWN, ^ref, :process, ^old, _}
    assert :sys.get_state(w).worker == new
  end

  test "a watch that crashed is started by the next read", %{root: root} do
    w = start(start_worker: stub(self()), delay_ms: 0)
    Watcher.watch(w, root, ["."], self())
    assert_receive {:started, worker, dirs}

    log =
      ExUnit.CaptureLog.capture_log(fn ->
        Process.exit(worker, :crashed)
        Geex.Wait.until(fn -> :sys.get_state(w).worker == nil end)
      end)

    assert log =~ "geex tree: the file watch ended (:crashed)"
    # Nothing it said before is of use now.
    assert told(w, worker, root, [{"x", [:created]}]) == []
    Watcher.watch(w, root, ["."], self())
    assert_receive {:started, _worker, ^dirs}
  end

  # BUG-82: it was watched when it was there at the read, and no read came once it wasn't. The watch looks
  # for one that isn't (`Geex.WatchTest`).
  test "a root that isn't there is watched all the same, and one read is asked when it goes or comes",
       %{root: root} do
    w = start(start_worker: stub(self()), delay_ms: 0)
    later = Path.join(root, "later")
    assert settle(w, later) == [[later]]

    for _ <- 1..2 do
      File.mkdir_p!(Path.join(later, "a/b"))
      File.write!(Path.join(later, "a/b/c"), "")
      %{worker: worker} = :sys.get_state(w)
      assert told(w, worker, later, [:ready]) == [:geex_tree_changed]
      assert settle(w, later) == [[later, Path.join(later, "a"), Path.join(later, "a/b")]]

      File.rm_rf!(later)
      %{worker: worker} = :sys.get_state(w)
      assert told(w, worker, root, [{"later", [:gone]}]) == [:geex_tree_changed]
      assert settle(w, later) == []
      assert :sys.get_state(w).dirs == [later]
    end
  end

  test "without a backend it says so once and stays up", %{root: root} do
    w = start(start_worker: fn _dirs -> :ignore end)
    Watcher.watch(w, root, ["."], self())
    Watcher.watch(w, root, ["."], self())
    assert %{worker: nil, warned: true} = :sys.get_state(w)
  end

  test "a directory made is watched at once with what's under it, but not what git ignores",
       %{root: root} do
    {_, 0} = System.cmd("git", ["init", "-q", root])
    # git quotes a name that isn't ASCII unless told not to, and `été` went unrecognised.
    File.write!(Path.join(root, ".gitignore"), "/new/out/\n/new/été/\n")

    for d <- ["new/a/b", "new/out/deep", "new/été/deep", "new/.hidden", "new/.git/objects"],
        do: File.mkdir_p!(Path.join(root, d))

    # A symlinked folder is never watched, so a link back up can't loop (BUG-24).
    File.ln_s!(root, Path.join(root, "new/a/up"))

    # A dot folder is watched like any other (BUG-25); version control's own isn't.
    assert Watcher.new_dirs(root, [Path.join(root, "new")]) ==
             Enum.map(["new", "new/.hidden", "new/a", "new/a/b"], &Path.join(root, &1))

    w = start(start_worker: stub(self()), delay_ms: 20)
    Watcher.watch(w, root, ["."], self())
    assert_receive {:started, worker, _}
    send(w, {:file_event, worker, {Path.join(root, "new"), [:created, :isdir]}})
    # The restart runs `git check-ignore`: slow on a loaded machine, so a long wait.
    assert_receive {:started, _new_worker, dirs}
    assert Path.join(root, "new/a/b") in dirs
    refute Path.join(root, "new/out") in dirs
    assert_receive {:geex_tree_changed, ^root}

    # The next read lists no file under `new/`, and it stays watched. Once the watcher has
    # handled the cast (get_state waits for that), a restart would already have said so.
    Watcher.watch(w, root, ["."], self())
    assert Path.join(root, "new/a/b") in :sys.get_state(w).dirs
    refute_received {:started, _, _}
  end

  property "dirs_of/1 is each folder with a file somewhere under it, and `.` for one that is in none" do
    path = list_of(member_of(~w(a b lib src é .x)), min_length: 1, max_length: 5)

    check all(paths <- list_of(path, max_length: 25)) do
      above = fn path ->
        for n <- 1..(length(path) - 1)//1, do: Enum.join(Enum.take(path, n), "/")
      end

      dirs = Enum.flat_map(paths, &if(length(&1) == 1, do: ["."], else: above.(&1)))
      found = Watcher.dirs_of(Enum.map(paths, &Enum.join(&1, "/")))
      assert Enum.sort(found) == dirs |> Enum.uniq() |> Enum.sort()
    end
  end

  # A home directory has millions of files in hundreds of thousands of folders. Walking up from each
  # took minutes, and the full path of each half a one, with the watcher deaf meanwhile.
  test "each folder is walked through once, and past the limit they are only counted", %{
    root: root
  } do
    above = Enum.map_join(1..8, "/", &"folder#{&1}")
    # As git lists them: each a part of one long text, which the watcher mustn't hold on to.
    listed = Enum.map_join(1..10_000, <<0>>, &"#{above}/d#{&1}/file.ex")
    files = String.split(listed, <<0>>)
    {work, dirs} = Geex.Cost.reductions(fn -> Watcher.dirs_of(files) end)
    assert length(dirs) == 10_008
    assert Enum.all?(dirs, &(:binary.referenced_byte_size(&1) < 200))
    # 45 a file; 918 when each is walked up from anew.
    assert work < 150 * 10_000

    w = start(start_worker: stub(self()), max_dirs: 10_000)

    {_, [work], _} =
      Geex.Cost.reductions(
        fn ->
          Watcher.watch(w, root, dirs, self())
          :sys.get_state(w)
        end,
        [w]
      )

    assert_receive {:started, _worker, top}
    assert top == [root | Enum.map(~w(.git _build empty lib), &Path.join(root, &1))]
    assert {work, work < 200_000} == {work, true}
  end

  # What the loop and a real watch do, until nothing more comes of it: each change has the files read
  # again, and each watch says once that it is in place. Returns the directories of each one started.
  defp settle(w, root, seen \\ []) do
    assert length(seen) < 10, "a watch after a watch, with nothing changing"
    {files, _links} = Geex.Tree.list_all(root)
    Watcher.watch(w, root, Watcher.dirs_of(files), self())
    :sys.get_state(w)
    started = in_place(w)
    Geex.Wait.until(fn -> :sys.get_state(w).burst == nil end)
    if told() == [], do: seen ++ started, else: settle(w, root, seen ++ started)
  end

  defp in_place(w) do
    receive do
      {:started, worker, dirs} ->
        send(w, {:file_event, worker, :ready})
        :sys.get_state(w)
        [dirs | in_place(w)]
    after
      0 -> []
    end
  end

  # The read left out what was made, and the watch after it brought that back, without end.
  test "a project with too many folders is watched at its top, whatever is made in it",
       %{root: root} do
    for args <- [~w(init -q), ~w(add -A)], do: {_, 0} = System.cmd("git", ["-C", root | args])
    w = start(start_worker: stub(self()), delay_ms: 0, max_dirs: 4)
    top = [root | Enum.map(~w(.git _build empty lib), &Path.join(root, &1))]

    log =
      ExUnit.CaptureLog.capture_log(fn ->
        Watcher.watch(w, root, ["lib", "."], self())
        assert_receive {:started, worker, ^top}

        # No second read: it can be a long one. Nor one for each commit.
        assert told(w, worker, root, [:ready]) == []
        assert told(w, worker, root, [{".git/index", [:moved_to]}]) == [:geex_tree_touched]

        # Further down: for the read to find, not for the watch.
        File.mkdir_p!(Path.join(root, "lib/new"))
        File.write!(Path.join(root, "lib/new/a"), "")
        made = [{"lib/new", [:created, :isdir]}]
        assert told(w, worker, root, made) == [:geex_tree_changed]
        assert settle(w, root) == []

        # At the top.
        File.mkdir!(Path.join(root, "new"))
        assert told(w, worker, root, [{"new", [:created, :isdir]}]) == [:geex_tree_changed]
        assert settle(w, root) == [top ++ [Path.join(root, "new")]]
      end)

    assert length(String.split(log, "only its top is watched")) == 2
  end

  test "one that gets too many folders at once is watched at its top from then on", %{root: root} do
    w = start(start_worker: stub(self()), delay_ms: 0, max_dirs: 8)
    assert [dirs] = settle(w, root)
    assert Path.join(root, "lib/geex") in dirs
    %{worker: worker} = :sys.get_state(w)

    for i <- 1..6 do
      File.mkdir_p!(Path.join(root, "vendor/#{i}"))
      File.write!(Path.join(root, "vendor/#{i}/a"), "")
    end

    assert told(w, worker, root, [{"vendor", [:created, :isdir]}]) == [:geex_tree_changed]
    top = [root | Enum.map(~w(.git _build empty lib vendor), &Path.join(root, &1))]
    assert [all, ^top] = settle(w, root)
    assert Path.join(root, "vendor/6") in all
    assert settle(w, root) == []
  end

  # CI caught new_dirs/2 in the filesystem's own order (ext4 hashes it): each level is sorted, so
  # the order, and the @max_dirs cut, never depend on the disk.
  test "new_dirs/2 lists each level sorted, whatever order the folders were made in", %{
    root: root
  } do
    names = Enum.shuffle(~w(zeta .dot alpha Mid beta _under 9num))
    for n <- names, do: File.mkdir_p!(Path.join([root, "top", n, "inner"]))

    found =
      Watcher.new_dirs(root, [Path.join(root, "top")]) |> Enum.map(&Path.relative_to(&1, root))

    level1 = Enum.filter(found, &(length(Path.split(&1)) == 2))
    level2 = Enum.filter(found, &(length(Path.split(&1)) == 3))
    assert level1 == Enum.sort(level1)
    assert level2 == Enum.sort(level2)
    assert length(level1) == length(names)
  end

  # BUG-75: it stayed in the set, so whatever was there next was taken for watched.
  test "a folder that went is watched again when it is there again", %{root: root} do
    w = start(start_worker: stub(self()), delay_ms: 0)
    files = Watcher.dirs_of(["README.md", "lib/geex/a.ex"])
    Watcher.watch(w, root, files, self())
    assert_receive {:started, worker, dirs}
    lib = Path.join(root, "lib")
    assert lib in dirs

    # Made again before the next read, or as that read finds it.
    gone = [{"lib/geex", [:gone]}, {"lib", [:gone]}]
    assert told(w, worker, root, gone) == [:geex_tree_changed]
    refute_received {:started, _, _}
    assert told(w, worker, root, [{"lib", [:created, :isdir]}]) == [:geex_tree_changed]
    assert_receive {:started, worker, again}
    assert again == dirs

    assert told(w, worker, root, gone) == [:geex_tree_changed]
    Watcher.watch(w, root, files, self())
    assert_receive {:started, worker, ^dirs}

    # Where git keeps the repository, too: `rm -r .git; git init`.
    assert told(w, worker, root, [{".git", [:gone]}]) == [:geex_tree_changed]
    Watcher.watch(w, root, files, self())
    assert_receive {:started, worker, ^dirs}

    # Not there at the next read: the watch on the others does for what is left.
    File.rm_rf!(lib)
    assert told(w, worker, root, gone) == [:geex_tree_changed]
    Watcher.watch(w, root, ["."], self())
    assert lib not in :sys.get_state(w).dirs
    refute_received {:started, _, _}
  end

  # What came or went between the read and then is no event.
  test "a new watch asks for a read once it is in place, unless one is coming", %{root: root} do
    w = start(start_worker: stub(self()), delay_ms: 0)
    Watcher.watch(w, root, ["."], self())
    assert_receive {:started, worker, _}
    say = fn events -> for what <- events, do: send(w, {:file_event, worker, what}) end

    for events <- [[:ready], [{Path.join(root, "a"), [:created]}, :ready]] do
      :sys.suspend(w)
      say.(events)
      :sys.resume(w)
      Geex.Wait.until(fn -> :sys.get_state(w).burst == nil end)
      assert told() == [:geex_tree_changed]
    end
  end

  test "a folder between, with no file of its own, is watched with what is in it", %{root: root} do
    File.mkdir_p!(Path.join(root, "src/main/java/com/x"))
    File.mkdir_p!(Path.join(root, "src/main/res/values"))
    w = start(start_worker: stub(self()))
    Watcher.watch(w, root, Watcher.dirs_of(["src/main/java/com/x/Foo.java"]), self())
    assert_receive {:started, _worker, dirs}
    assert Path.join(root, "src/main") in dirs
    assert Path.join(root, "src/main/res") in dirs
    refute Path.join(root, "src/main/res/values") in dirs
  end

  # `a/b` is made while the watch that `a` brought is starting: nothing tells of it, and no read
  # lists a folder without a file.
  test "folders made in a new one before its watch is in place are watched too", %{root: root} do
    w = start(start_worker: stub(self()))
    Watcher.watch(w, root, ["."], self())
    assert_receive {:started, worker, _}
    [a, b, c] = for path <- ~w(a a/b a/b/c), do: Path.join(root, path)
    File.mkdir!(a)
    send(w, {:file_event, worker, {a, [:created, :isdir]}})
    assert_receive {:started, worker, dirs}
    assert a in dirs and b not in dirs

    File.mkdir_p!(c)
    send(w, {:file_event, worker, :ready})
    assert_receive {:started, worker, dirs}
    assert b in dirs and c in dirs

    send(w, {:file_event, worker, :ready})
    :sys.get_state(w)
    refute_received {:started, _, _}
  end

  # Each was asked about, and watched, by itself.
  test "folders that come together bring one new watch", %{root: root} do
    w = start(start_worker: stub(self()), delay_ms: 0)
    Watcher.watch(w, root, ["."], self())
    assert_receive {:started, worker, _}
    made = for i <- 1..20, do: "made#{i}"
    for path <- made, do: File.mkdir_p!(Path.join([root, path, "in"]))

    assert told(w, worker, root, for(path <- made, do: {path, [:created, :isdir]})) ==
             [:geex_tree_changed]

    assert_received {:started, _worker, dirs}
    refute_received {:started, _, _}
    assert for(path <- made, do: Path.join([root, path, "in"])) -- dirs == []
    assert :sys.get_state(w).coming == []
  end

  # The folders behind it were taken for made too, and with many of them only the top was watched.
  test "a link in the place of a folder that was made isn't followed", %{root: root} do
    elsewhere = Path.join(root, "_build/dev")
    File.mkdir_p!(Path.join(elsewhere, "b/c"))
    [a, b, c] = for path <- ~w(a a/b a/b/c), do: Path.join(root, path)

    # In its own place, and in that of the folder above it.
    for {folder, linked, kept} <- [{b, Path.join(elsewhere, "b"), [a]}, {a, elsewhere, []}] do
      w = start(start_worker: stub(self()), delay_ms: 0)
      Watcher.watch(w, root, ["."], self())
      assert_receive {:started, worker, before}
      File.mkdir_p!(c)
      came = [{Path.relative_to(folder, root), [:created, :isdir]}]
      assert told(w, worker, root, [{"a", [:created, :isdir]}]) == [:geex_tree_changed]
      assert_receive {:started, _worker, dirs}
      assert dirs -- before == [a, b, c]

      File.rm_rf!(folder)
      File.ln_s!(linked, folder)
      assert File.dir?(c)
      Watcher.watch(w, root, ["."], self())
      assert_receive {:started, worker, dirs}
      assert dirs -- before == kept
      assert told(w, worker, root, [:ready | came]) == [:geex_tree_changed]
      refute_received {:started, _, _}

      stop_supervised!(Watcher)
      File.rm_rf!(a)
    end
  end

  # A directory nobody may read, root excepted: then it is watched like any other.
  defp lock!(dir) do
    File.mkdir_p!(dir)
    File.chmod!(dir, 0o000)
    on_exit(fn -> File.chmod(dir, 0o700) end)
    File.ls(dir) == {:error, :eacces}
  end

  # `inotifywait` given one it can't watch ends, the rest unwatched (BUG-57).
  test "a directory you may not read is left out", %{root: root} do
    if lock!(Path.join(root, "data")) and lock!(Path.join(root, "lib/geex/cache")) do
      w = start(start_worker: stub(self()))
      files = Watcher.dirs_of(["README.md", "lib/geex/a.ex"])
      Watcher.watch(w, root, files, self())
      assert_receive {:started, worker, dirs}
      assert dirs == [root | Enum.map(~w(.git _build empty lib lib/geex), &Path.join(root, &1))]

      # One made later, and one under it.
      made = Path.join(root, "made")
      File.mkdir_p!(Path.join(made, "open"))
      lock!(Path.join(made, "shut"))
      send(w, {:file_event, worker, {made, [:created, :isdir]}})
      assert_receive {:started, _worker, dirs}
      assert Enum.filter(dirs, &String.starts_with?(&1, made)) == [made, Path.join(made, "open")]

      # One that was watched, and is shut by the next read.
      lock!(Path.join(made, "open"))
      Watcher.watch(w, root, files, self())
      assert_receive {:started, _worker, dirs}
      assert Enum.filter(dirs, &String.starts_with?(&1, made)) == [made]

      # And in a tree of too many, of which only the top is watched.
      many = for i <- 1..5_000, do: "gone/#{i}"
      Watcher.watch(w, root, many, self())
      assert_receive {:started, _worker, dirs}
      assert dirs == [root | Enum.map(~w(.git _build empty lib made), &Path.join(root, &1))]
    end
  end

  test "watch/4 is a no-op when no watcher runs" do
    assert Watcher.watch(:no_such_tree_watcher, "/x", ["."], self()) == :ok
  end

  describe "with inotify" do
    # Excluded by test_helper.exs where there's no `inotifywait`.
    @describetag :inotify

    # `inotifywait` sets its watches some time after it starts; on a loaded machine longer than
    # any fixed sleep (300 ms wasn't). So: make a file in `dir` until its event arrives, then
    # drop whatever else that brought. After this, `dir` is watched.
    defp watching(root, dir) do
      assert Enum.any?(1..100, fn i ->
               File.write!(Path.join(dir, ".probe-#{i}"), "")

               receive do
                 {:geex_tree_changed, ^root} -> true
               after
                 100 -> false
               end
             end),
             "#{dir} never watched"

      drain(root)
    end

    defp drain(root) do
      receive do
        {:geex_tree_changed, ^root} -> drain(root)
      after
        200 -> :ok
      end
    end

    # A commit can touch no file, and a file can come to git's list or leave it, the disk as it was
    # (BUG-83).
    test "what git does without touching a file is told (ADR-0060)", %{root: root} do
      repo = Path.join(root, "repo")
      who = ["-c", "user.name=t", "-c", "user.email=t@example.invalid"]
      git = fn args -> {_, 0} = System.cmd("git", ["-C", repo | who] ++ args) end
      File.mkdir!(repo)

      for {file, text} <- [{"a", ""}, {"b.log", ""}, {".gitignore", "*.log\n"}],
          do: File.write!(Path.join(repo, file), text)

      git.(~w(init -q))
      git.(~w(add -A))
      git.(~w(commit -qm one))

      for {what, listed?} <- [
            {~w(commit -q --allow-empty -m two), false},
            {~w(reset -q --soft HEAD~1), false},
            {~w(rm -q --cached a), true},
            {~w(add -f b.log), true},
            {"a\n", true}
          ] do
        w = start(delay_ms: 20)
        Watcher.watch(w, repo, ["."], self())
        # It is in place.
        assert_receive {:geex_tree_changed, ^repo}

        # The text in place: an editor that writes another file and moves it there was heard.
        if is_list(what),
          do: git.(what),
          else: File.write!(Path.join(repo, ".gitignore"), what, [:append])

        assert_receive {kind, ^repo} when kind == :geex_tree_changed or not listed?
        stop_supervised!(Watcher)
        told()
      end
    end

    # Told, it would be asked again, and so on for as long as the repository is open.
    test "geex's own questions to git aren't told (ADR-0060)", %{root: root} do
      repo = Path.join(root, "repo")
      git = Path.join(repo, ".git")
      {_, 0} = System.cmd("git", ["init", "-q", repo])
      for path <- ["lib/a", "new/b"], do: put(repo, path)

      # A git that keeps what it finds out about the files in the index, and one that has it in two.
      for args <- [
            ["config", "core.untrackedCache", "true"],
            ["add", "lib"],
            ["update-index", "--untracked-cache", "--split-index"]
          ],
          do: {_, 0} = System.cmd("git", ["-C", repo | args])

      {:ok, watch} = Geex.Watch.start_link([git])
      assert_receive {:file_event, ^watch, :ready}
      assert Geex.Git.status(repo) == {:ok, [{"A ", "lib/a"}, {"??", "new/"}]}
      assert Geex.Tree.list_all(repo) == {["lib/a", "new/b"], []}
      assert Watcher.new_dirs(repo, [Path.join(repo, "new")]) == [Path.join(repo, "new")]
      last = Path.join(git, "last")
      File.write!(last, "")
      events = seen(watch, last)

      w = start(start_worker: stub(self()), delay_ms: 0)
      Watcher.watch(w, repo, ["."], self())
      assert_receive {:started, worker, _dirs}
      assert {events, told(w, worker, "/", events)} == {events, []}
    end

    defp put(root, path) do
      File.mkdir_p!(Path.dirname(Path.join(root, path)))
      File.write!(Path.join(root, path), "")
    end

    defp seen(watch, last) do
      assert_receive {:file_event, ^watch, {path, _what} = event}
      if path == last, do: [], else: [event | seen(watch, last)]
    end

    # BUG-75. The read that the loop makes, whenever it is told that the tree changed, is made here.
    test "a folder that goes and comes back, however it does, is watched again", %{root: root} do
      git = fn args ->
        who = ["-c", "user.name=t", "-c", "user.email=t@example.invalid"]
        {_, 0} = System.cmd("git", ["-C", root | who] ++ args, stderr_to_stdout: true)
      end

      File.rm_rf!(Path.join(root, ".git"))
      git.(~w(init -q -b main))
      git.(~w(add -A))
      git.(~w(commit -qm one))
      git.(~w(rm -rq lib))
      git.(~w(commit -qm two))
      git.(~w(branch without))
      git.(~w(reset -q --hard HEAD~1))
      File.mkdir_p!(Path.join(root, "src/main/java"))
      File.write!(Path.join(root, "src/main/java/Foo.java"), "")

      w = start(delay_ms: 20)
      :erlang.trace(w, true, [:receive])
      read(w, root)
      lib = Path.join(root, "lib/geex")
      heard(w, root, lib)

      away = fn path -> File.rename!(Path.join(root, path), Path.join(root, "was")) end

      # Until the tree was read without `dir`, and nothing more comes of that.
      left = fn dir -> fn -> left(w, root, dir) end end
      beside = root <> ".away"
      on_exit(fn -> File.rm_rf(beside) end)
      File.chmod!(lib, 0)
      shut? = File.ls(lib) == {:error, :eacces}
      File.chmod!(lib, 0o700)

      trips = [
        {"made again", lib, [fn -> File.rm_rf!(lib) end, fn -> File.mkdir!(lib) end]},
        {"checkout and back", lib,
         [fn -> git.(~w(checkout -qf without)) end, fn -> git.(~w(checkout -q main)) end]},
        {"stashed and back", Path.join(root, "src/main"),
         [fn -> git.(~w(stash -qu)) end, fn -> git.(~w(stash pop -q)) end]},
        {"moved away, another made", lib, [fn -> away.("lib") end, fn -> File.mkdir_p!(lib) end]},
        {"shut for a while", lib,
         [fn -> File.chmod!(lib, 0) end, left.(lib), fn -> File.chmod!(lib, 0o700) end]},
        {"git's own folder", Path.join(root, ".git"),
         [fn -> File.rm_rf!(Path.join(root, ".git")) end, fn -> git.(~w(init -q)) end]},
        # BUG-82. Nothing is watched above the root.
        {"the root, and back at once", lib,
         [fn -> File.rename!(root, beside) end, fn -> File.rename!(beside, root) end]},
        {"the root, and back later", lib,
         [fn -> File.rename!(root, beside) end, left.(lib), fn -> File.rename!(beside, root) end]},
        {"the root, made again later", lib,
         [fn -> File.rm_rf!(root) end, left.(lib), fn -> File.mkdir_p!(lib) end]}
      ]

      for {what, dir, trip} <- trips, shut? or not (what =~ "shut") do
        File.write!(Path.join(dir, "kept"), "")
        Enum.each(trip, & &1.())
        assert File.dir?(dir), what
        heard(w, root, dir)
      end
    end

    defp read(w, root) do
      {files, _links} = Geex.Tree.list_all(root)
      Watcher.watch(w, root, Watcher.dirs_of(files), self())
    end

    defp left(w, root, dir) do
      Geex.Wait.until(
        fn ->
          send(Geex.Watch.Looker, :look)
          heard(w, root)
          %{dirs: dirs, burst: burst} = :sys.get_state(w)
          burst == nil and dir not in dirs
        end,
        "#{dir} is still watched"
      )
    end

    # Makes files in `dir` until the watcher hears of one.
    defp heard(w, root, dir) do
      Geex.Wait.until(
        fn ->
          send(Geex.Watch.Looker, :look)
          probe = Path.join(dir, "probe-#{System.unique_integer([:positive])}")
          File.write!(probe, "")
          Enum.any?(heard(w, root), &String.starts_with?(&1, Path.join(dir, "probe-")))
        end,
        "nothing was heard of #{dir}"
      )
    end

    defp heard(w, root) do
      receive do
        {:geex_tree_changed, ^root} ->
          read(w, root)
          heard(w, root)

        {:trace, ^w, :receive, {:file_event, _watch, {path, events}}} when events != [:gone] ->
          [path | heard(w, root)]

        {:trace, ^w, :receive, _other} ->
          heard(w, root)
      after
        0 -> []
      end
    end

    test "a directory you may not read doesn't stop the watch of the others", %{root: root} do
      lock!(Path.join(root, "data"))
      w = start(delay_ms: 20)
      Watcher.watch(w, root, ["."], self())
      watching(root, root)
      File.write!(Path.join(root, "lib/b.ex"), "")
      assert_receive {:geex_tree_changed, ^root}
    end

    test "a new file, a file in a new directory, and a deleted file are each reported",
         %{root: root} do
      w = start(delay_ms: 20)
      Watcher.watch(w, root, Watcher.dirs_of(["README.md", "lib/geex/a.ex"]), self())
      watching(root, Path.join(root, "lib/geex"))

      File.write!(Path.join(root, "lib/geex/b.ex"), "")
      assert_receive {:geex_tree_changed, ^root}

      File.mkdir_p!(Path.join(root, "notes"))
      assert_receive {:geex_tree_changed, ^root}
      # The loop's next read hands over the new directory.
      Watcher.watch(w, root, Watcher.dirs_of(["README.md", "lib/geex/a.ex"]), self())
      watching(root, Path.join(root, "notes"))
      File.write!(Path.join(root, "notes/today.md"), "")
      assert_receive {:geex_tree_changed, ^root}

      File.rm!(Path.join(root, "README.md"))
      assert_receive {:geex_tree_changed, ^root}

      # The coordinator's case: empty nested directories, a file in the deepest one later. The
      # watch on e1/e2 comes from the creation event alone: no read hands it over.
      File.mkdir_p!(Path.join(root, "e1/e2"))
      assert_receive {:geex_tree_changed, ^root}
      watching(root, Path.join(root, "e1/e2"))
      File.write!(Path.join(root, "e1/e2/late.txt"), "hi\n")
      assert_receive {:geex_tree_changed, ^root}

      # Nothing under `_build/dev` is watched: it isn't in the set (the deterministic half),
      # and, with the steps above drained (a late event once landed here), a file there says
      # nothing.
      refute Path.join(root, "_build/dev") in :sys.get_state(w).dirs
      drain(root)
      File.write!(Path.join(root, "_build/dev/x.beam"), "")
      refute_receive {:geex_tree_changed, _}, 300
    end
  end
end
