defmodule Geex.GitTest do
  # Every git call geex makes by itself (ADR-0060): nothing a repository configures runs (BUG-69),
  # and what `git status` says. Not async: some tests give geex another git.
  use ExUnit.Case, async: false
  @moduletag :capture_log
  doctest Geex.Git

  import ExUnit.CaptureLog

  alias Geex.{Git, Session, Tree}

  setup do
    dir = Path.join(System.tmp_dir!(), "geex_git_#{Geex.Fixtures.uniq()}")
    repo = Path.join(dir, "repo")
    File.mkdir_p!(repo)
    on_exit(fn -> File.rm_rf(dir) end)
    git(repo, ["init", "-q"])
    %{dir: dir, repo: repo}
  end

  defp git(repo, args) do
    who = ["-c", "user.name=t", "-c", "user.email=t@example.invalid"]
    {out, 0} = System.cmd("git", ["-C", repo | who ++ args], stderr_to_stdout: true)
    out
  end

  defp write(repo, files) do
    for {path, text} <- files do
      File.mkdir_p!(Path.dirname(Path.join(repo, path)))
      File.write!(Path.join(repo, path), text)
    end
  end

  defp commit(repo, files) do
    write(repo, files)
    git(repo, ["add", "-A"])
    git(repo, ["commit", "-qm", "one"])
  end

  defp another_git(path) do
    Application.put_env(:geex, :git_executable, path)
    on_exit(fn -> Application.delete_env(:geex, :git_executable) end)
  end

  describe "nothing a repository configures runs (BUG-69)" do
    # A program that says what it was run as, and what it said so far.
    defp program(dir, name, text) do
      path = Path.join(dir, name)
      File.mkdir_p!(Path.dirname(path))
      File.write!(path, "#!/bin/sh\n" <> text)
      File.chmod!(path, 0o755)
      path
    end

    defp trap_in(dir) do
      log = Path.join(dir, "ran")
      run = ~s|echo "$1" >> '#{log}'\ncase $1 in clean*) cat ;; *) exit 1 ;; esac\n|
      {program(dir, "trap", run), log}
    end

    defp ran(log) do
      case File.read(log) do
        {:ok, text} -> text |> String.split("\n", trim: true) |> Enum.uniq() |> Enum.sort()
        _ -> []
      end
    end

    # Every call geex makes by itself, each with the files it should find.
    defp calls(repo) do
      # A search's command line finds git on the PATH: the one the rest use.
      git = Application.get_env(:geex, :git_executable, System.find_executable("git"))
      env = [{"PATH", Path.dirname(git) <> ":" <> System.get_env("PATH")}]

      search = fn untracked ->
        line = Geex.Search.Project.command("1", :project, true, untracked: untracked)
        System.cmd("sh", ["-c", line], cd: repo, env: env)
      end

      File.mkdir_p!(Path.join(repo, "sub/inner"))

      [
        root: fn -> assert Session.root_of(Path.join(repo, "sub")) =~ ~r|/repo\z| end,
        files: fn -> assert "sub/a" in Tree.list(repo) end,
        ignored: fn -> assert [_, _] = Tree.Watcher.new_dirs(repo, [Path.join(repo, "sub")]) end,
        names: fn -> assert Tree.Watcher.names(repo) end,
        search: fn -> assert {_, 0} = search.(true) end,
        tracked: fn -> assert {_, 0} = search.(false) end,
        # An error where git gives up on what it can't fetch.
        status: fn ->
          assert {kind, entries} = Git.status(repo)
          assert kind == :error or entries in [[], [{"??", "sub/untracked"}]]
        end
      ]
    end

    # Git runs the program as its file monitor, as a hook when it writes the index, a file's or, from
    # 2.54 on, one the settings name, and as the filters of files it has to read again: one named to
    # be cut at its `=`, one not UTF-8, one with an empty name, and one of the long-running kind.
    defp trapped(dir, repo) do
      {trap, log} = trap_in(dir)
      filters = %{"a" => "plain", "b" => "a=b", "c" => "dot.\xE9", "d" => "", "e" => "long"}
      files = for {ending, _} <- filters, into: %{"sub/a" => "1"}, do: {"f.#{ending}", "1"}
      attributes = for {ending, name} <- filters, do: "*.#{ending} filter=#{name}\n"
      commit(repo, Map.put(files, ".gitattributes", attributes))

      git(repo, ["config", "core.fsmonitor", "#{trap} fsmonitor"])
      git(repo, ["config", "core.hooksPath", Path.join(dir, "hooks")])
      program(dir, "hooks/post-index-change", "'#{trap}' hook\n")
      git(repo, ["config", "hook.trap.command", "'#{trap}' hook"])
      git(repo, ["config", "hook.trap.event", "post-index-change"])

      for {_, name} <- filters do
        key = if name == "long", do: "process", else: "clean"
        git(repo, ["config", "filter.#{name}.#{key}", "'#{trap}' '#{key}-#{name}'"])
        git(repo, ["config", "filter.#{name}.required", "true"])
      end

      for {file, _} <- files, do: File.touch!(Path.join(repo, file), {{2020, 1, 1}, {0, 0, 0}})
      File.rm(log)
      log
    end

    test "no file monitor, no filter, no hook", %{dir: dir, repo: repo} do
      log = trapped(dir, repo)
      index = File.read!(Path.join(repo, ".git/index"))

      # None writes the index either, so no hook the settings name has a reason to run.
      for {name, call} <- calls(repo) do
        call.()
        assert {name, ran(log)} == {name, []}
        assert {name, File.read!(Path.join(repo, ".git/index")) == index} == {name, true}
      end

      assert Git.status(repo) == {:ok, []}

      # Asked as anybody would, all of it runs, so the trap works. The long-running filter ends at
      # once, and git with it, before it writes the index.
      System.cmd("git", ["-C", repo, "status"], stderr_to_stdout: true)
      git(repo, ["config", "--remove-section", "filter.long"])
      System.cmd("git", ["-C", repo, "status"], stderr_to_stdout: true)

      assert ran(log) ==
               ["clean-", "clean-a=b", "clean-dot.\xE9", "clean-plain", "fsmonitor", "hook"] ++
                 ["process-long"]
    end

    test "nor what only Microsoft's git has", %{dir: dir, repo: repo} do
      commit(repo, %{"sub/a" => "1"})
      git(repo, ["config", "core.virtualFilesystem", "a program"])
      git(repo, ["config", "core.useGvfsHelper", "true"])

      {microsofts, log} = {Path.join(dir, "ms/git"), Path.join(dir, "ran")}
      Geex.TrapRepo.microsofts_git(microsofts, log)
      another_git(microsofts)

      for {name, call} <- calls(repo) do
        call.()
        assert {name, ran(log)} == {name, []}
      end

      # Asked as anybody would, it runs all of them.
      System.cmd(microsofts, ["-C", repo, "status"])
      assert ran(log) == ["after", "before", "fetch", "files"]
    end

    # Its filters are its own, and the ones turned off are the outer repository's.
    test "nor a submodule's filter", %{dir: dir, repo: repo} do
      {trap, log} = trap_in(dir)
      inner = Path.join(repo, "inner")
      File.mkdir_p!(inner)
      git(inner, ["init", "-q"])
      commit(inner, %{"a" => "1", ".gitattributes" => "a filter=own\n"})
      commit(repo, %{"sub/a" => "1"})
      git(inner, ["config", "filter.own.clean", "'#{trap}' clean-own"])
      File.touch!(Path.join(inner, "a"), {{2020, 1, 1}, {0, 0, 0}})

      for {name, call} <- calls(repo) do
        call.()
        assert {name, ran(log)} == {name, []}
      end

      System.cmd("git", ["-C", repo, "status"], stderr_to_stdout: true)
      assert ran(log) == ["clean-own"]
    end

    test "nothing is fetched", %{dir: dir, repo: repo} do
      {trap, log} = trap_in(dir)
      commit(repo, %{"sub/a" => "1", "sub/.gitignore" => "x"})
      ways = Geex.TrapRepo.partial(repo, "sub", trap)

      # A git from before GIT_NO_LAZY_FETCH isn't told by it.
      real = System.find_executable("git")
      old = program(dir, "old/git", ~s|unset GIT_NO_LAZY_FETCH\nexec '#{real}' "$@"\n|)

      for {way, key, value} <- ways do
        git(repo, ["config", key, value])

        for git <- [real, old] do
          another_git(git)

          for {name, call} <- calls(repo) do
            call.()
            packs = Path.wildcard(Path.join(repo, ".git/objects/pack/*"))
            assert {way, git, name, ran(log), packs} == {way, git, name, [], []}
          end
        end

        # Asked as anybody would, git runs it, so the trap works.
        System.cmd("git", ["-C", repo, "status"], stderr_to_stdout: true)
        assert {way, way in ran(log)} == {way, true}
        File.rm!(log)
      end
    end

    test "a git that doesn't read what it is told isn't asked, whatever the repository answers",
         %{
           dir: dir,
           repo: repo
         } do
      log = trapped(dir, repo)
      # As one before 2.31 is.
      another_git(program(dir, "old-git", ~s|unset GIT_CONFIG_COUNT\nexec git "$@"\n|))

      for answer <- [nil, "", "1", "true"] do
        if answer, do: git(repo, ["config", "geex.env", answer])
        assert {answer, Git.status(repo), ran(log)} == {answer, :old, []}
      end
    end

    test "git is started in Geex.Git alone" do
      for path <- Path.wildcard("lib/**/*.ex"),
          path != "lib/geex/git.ex",
          not String.starts_with?(path, "lib/mix/"),
          do: refute(File.read!(path) =~ ~r/(find_executable|cmd|open)\(\s*"git"/, path)
    end
  end

  test "what git complains of goes nowhere: the terminal is the renderer's", %{dir: dir} do
    # A git that says where its complaints go, on Linux, which can tell.
    mine = Path.join(dir, "git")
    File.write!(mine, "#!/bin/sh\nreadlink /proc/$$/fd/2\n")
    File.chmod!(mine, 0o755)
    another_git(mine)

    if File.exists?("/proc/self/fd"),
      do: assert({"/dev/null\n", 0} = Git.run(["anything"]))
  end

  test "dir/1: `.git`, or where a file of that name says, if it is one of git's", %{dir: dir} do
    dot = Path.join(dir, ".git")
    assert Git.dir(dir) == nil

    for {text, said} <- [
          {"gitdir: /kept/here\n", "/kept/here"},
          {"gitdir: ../kept", Path.join(Path.dirname(dir), "kept")},
          {"gitdir: ../kept\r\n", Path.join(Path.dirname(dir), "kept")},
          {"gitdir: /" <> String.duplicate("a", 20_000), nil},
          {"notes of mine", nil}
        ] do
      File.write!(dot, text)
      assert Git.dir(dir) == said
    end

    File.rm!(dot)
    File.mkdir!(dot)
    assert Git.dir(dir) == dot
  end

  describe "top/1" do
    defp real(path), do: path |> File.stat!() |> Map.take([:major_device, :inode])

    test "the folder whose repository a folder is in", %{dir: dir, repo: repo} do
      commit(repo, %{"sub/a" => "1"})
      other = Path.join(dir, "other")
      File.mkdir!(other)
      git(other, ["init", "-q"])
      commit(other, %{"b" => "1"})
      git(repo, ["-c", "protocol.file.allow=always", "submodule", "add", "-q", other, "mod"])
      git(repo, ["worktree", "add", "-q", Path.join(dir, "linked")])
      git(dir, ["init", "-q", "--separate-git-dir", Path.join(dir, "kept"), "apart"])
      File.ln_s!(Path.join(repo, "sub"), Path.join(dir, "link"))
      File.mkdir_p!(Path.join(dir, "none/.git"))

      tops = [
        {"repo", "repo"},
        {"repo/sub", "repo"},
        {"link", "repo"},
        {"repo/mod", "repo/mod"},
        {"linked/sub", "linked"},
        {"apart", "apart"}
      ]

      for {folder, top} <- tops do
        said = Git.top(Path.join(dir, folder))
        assert {folder, said && real(said)} == {folder, real(Path.join(dir, top))}
      end

      for folder <- ["none", "repo/.git", "no/such"],
          do: assert({folder, Git.top(Path.join(dir, folder))} == {folder, nil})
    end

    test "where a file says where git is, in a line that ends as Windows' do", %{
      dir: dir,
      repo: repo
    } do
      commit(repo, %{"sub/a" => "1"})
      File.rename!(Path.join(repo, ".git"), Path.join(dir, "kept"))
      File.write!(Path.join(repo, ".git"), "gitdir: ../kept\r\n")
      assert real(Git.top(Path.join(repo, "sub"))) == real(repo)
      assert Git.status(repo) == {:ok, []}
    end

    # BUG-78: the tree listed the folder that the repository named, and `!` ran there.
    test "never one that the repository names, beside it or above it", %{dir: dir, repo: repo} do
      commit(repo, %{"sub/a" => "1", ".gitignore" => "new\n"})
      # The one beside says that the repository is its own.
      write(Path.join(dir, "victim"), %{".git" => "gitdir: ../repo/.git\n"})
      named = [Path.join(dir, "victim"), dir, "../..", Path.join(repo, "sub")]

      # And when the one above is a repository of yours.
      for mine <- [false, true], to <- named do
        if mine, do: git(dir, ["init", "-q"])
        git(repo, ["config", "core.worktree", to])
        log = capture_log(fn -> assert {to, Git.top(repo)} == {to, nil} end)
        assert log =~ "geex git: #{repo}'s repository says its files are in"
        # Its own folder, then, where a command of yours runs.
        assert Session.root_of(repo) == repo
        assert {to, outside_git?(repo, "sub")} == {to, true}
      end
    end

    # The tree had none of their work trees, which git takes for repositories of their own.
    test "nor is a bare repository's folder a work tree: the ones in it are", %{
      dir: dir,
      repo: repo
    } do
      commit(repo, %{"sub/a" => "1", ".gitignore" => "new\n"})

      # Kept in `.git` itself, or where a file of that name says.
      for {hub, kept} <- [{"one", ".git"}, {"two", ".bare"}] do
        hub = Path.join(dir, hub)
        bare = Path.join(hub, kept)
        git(dir, ["clone", "-q", "--bare", repo, bare])
        if kept != ".git", do: File.write!(Path.join(hub, ".git"), "gitdir: ./#{kept}\n")
        main = Path.join(hub, "main")
        git(bare, ["worktree", "add", "-q", main, "-b", "main-" <> Path.basename(hub)])

        assert capture_log(fn -> assert Session.root_of(hub) == hub end) == ""
        assert outside_git?(hub, "main/sub")

        assert real(Session.root_of(Path.join(main, "sub"))) == real(main)
        assert Git.work_tree(main) == :ok
        assert Tree.list_all(main) == {[".gitignore", "sub/a"], []}
        write(main, %{"sub/a" => "22"})
        assert Git.status(main) == {:ok, [{" M", "sub/a"}]}
      end
    end

    # Whether geex takes `root`, which has a `.git`, for a folder that isn't git's: what a `.gitignore`
    # there names, `new` in `folder`, is listed, found and watched, and nothing is said of what changed.
    defp outside_git?(root, folder) do
      new = Path.join(folder, "new")
      write(root, %{(new <> "/a") => "needle"})
      {files, []} = Tree.list_all(root)
      find = Geex.Search.Project.command("needle", :project, true)
      found = System.cmd("sh", ["-c", find], cd: root)
      made = [Path.join(root, new)]

      Git.work_tree(root) == :none and (new <> "/a") in files and
        found == {"./#{new}/a:1:needle\n", 0} and Tree.Watcher.new_dirs(root, made) == made and
        Git.status(root) == :none
    end

    # As dotfiles are kept: the files in your home, their repository elsewhere.
    test "but one that you name, in git's own variables", %{dir: dir} do
      home = Path.join(dir, "home")
      write(home, %{"sub/a" => "1"})
      git(dir, ["init", "-q", "--bare", "dots"])
      assert Git.top(Path.join(home, "sub")) == nil

      vars = [{"GIT_DIR", Path.join(dir, "dots")}, {"GIT_WORK_TREE", home}]
      on_exit(fn -> for {name, _} <- vars, do: System.delete_env(name) end)
      for {name, value} <- vars, do: System.put_env(name, value)
      assert real(Git.top(Path.join(home, "sub"))) == real(home)
      assert Tree.list_all(home) == {["sub/a"], []}
    end
  end

  describe "status/1" do
    test "changed, new, deleted and staged files; a folder of new ones is one entry", %{
      repo: repo
    } do
      commit(repo, %{"a" => "1", "b" => "1", "c" => "1", "lib/é" => "1", ".gitignore" => "*.log"})
      assert Git.status(repo) == {:ok, []}

      write(repo, %{"a" => "2", "c" => "2", "lib/é" => "2"})
      write(repo, %{"new/x" => "", "y z" => "", "n.log" => ""})
      File.rm!(Path.join(repo, "b"))
      git(repo, ["add", "c"])

      changed = [{" M", "a"}, {" D", "b"}, {"M ", "c"}, {" M", "lib/é"}]
      assert Git.status(repo) == {:ok, changed ++ [{"??", "new/"}, {"??", "y z"}]}
    end

    test "a moved file is one deleted and one added", %{repo: repo} do
      commit(repo, %{"a" => "the same\n"})
      git(repo, ["mv", "a", "b"])
      assert Git.status(repo) == {:ok, [{"D ", "a"}, {"A ", "b"}]}
    end

    # git looks for the name of what HEAD was detached at, which here takes reading the remotes.
    test "a clone whose HEAD was detached at its upstream", %{dir: dir, repo: repo} do
      commit(repo, %{"a" => "1"})
      clone = Path.join(dir, "clone")
      git(dir, ["clone", "-q", repo, clone])
      git(clone, ["checkout", "-q", "--detach", "@{u}"])
      write(clone, %{"a" => "2"})
      assert Git.status(clone) == {:ok, [{" M", "a"}]}
    end

    # git's version of each is in capitals, so read without the filter they would all differ. Git LFS
    # files, whose version is a few lines, show as changed after a clone without this.
    test "a file with a filter counts as changed if its size is another", %{repo: repo} do
      git(repo, ["config", "filter.capitals.clean", "tr a-z A-Z"])
      # A name to be quoted, and a pattern to git, unless told it is a name.
      odd = ":(top)it's \"1\" [a-z]*\n?.txt"
      files = %{"a.txt" => "one\n", "b.txt" => "two\n", odd => "odd\n"}
      attributes = "*.txt filter=capitals\n*.off filter=unknown\n"
      others = %{".gitattributes" => attributes, "plain" => "one\n", "c.off" => "one\n"}
      commit(repo, Map.merge(files, others))

      # git has to read each again to know.
      old = {{2020, 1, 1}, {0, 0, 0}}
      for {path, _} <- files, do: File.touch!(Path.join(repo, path), old)
      assert Git.status(repo) == {:ok, []}

      write(repo, %{"b.txt" => "two and more\n", odd => "odder\n"})
      assert changed(repo) == [odd, "b.txt"]

      # No filter, or one that isn't there: what is in it tells.
      write(repo, %{"plain" => "eno\n", "c.off" => "eno\n"})
      for path <- ["plain", "c.off"], do: File.touch!(Path.join(repo, path), old)
      assert changed(repo) == [odd, "b.txt", "c.off", "plain"]
    end

    # Looked at in parts, as a command line has room for.
    test "however many files have one", %{repo: repo} do
      git(repo, ["config", "filter.capitals.clean", "tr a-z A-Z"])
      files = for i <- 1..1_001, into: %{}, do: {"#{i}.txt", "one\n"}
      write(repo, files)
      for {path, _} <- files, do: File.touch!(Path.join(repo, path), {{2020, 1, 1}, {0, 0, 0}})
      commit(repo, %{".gitattributes" => "*.txt filter=capitals\n"})
      for {path, _} <- files, do: File.touch!(Path.join(repo, path), {{2021, 1, 1}, {0, 0, 0}})
      assert Git.status(repo) == {:ok, []}
    end

    # git gives a link to no filter, whatever its name: what it says of one is so.
    test "a link to another file of a name as long", %{repo: repo} do
      git(repo, ["config", "filter.capitals.clean", "tr a-z A-Z"])
      link = Path.join(repo, "link.txt")
      File.ln_s!("one", link)
      commit(repo, %{".gitattributes" => "*.txt filter=capitals\n"})
      assert Git.status(repo) == {:ok, []}
      File.rm!(link)
      File.ln_s!("two", link)
      assert Git.status(repo) == {:ok, [{" M", "link.txt"}]}
    end

    defp changed(repo) do
      {:ok, entries} = Git.status(repo)
      Enum.sort(for {" M", path} <- entries, do: path)
    end

    test "untracked files as your git is set to list them", %{repo: repo} do
      write(repo, %{"new/x" => "", "new/y" => ""})
      git(repo, ["config", "status.showUntrackedFiles", "all"])
      assert Git.status(repo) == {:ok, [{"??", "new/x"}, {"??", "new/y"}]}
      git(repo, ["config", "status.showUntrackedFiles", "no"])
      assert Git.status(repo) == {:ok, []}
    end

    test "configuration already in the environment stays", %{repo: repo} do
      write(repo, %{"new/x" => ""})

      for {name, value} <- [COUNT: "1", KEY_0: "status.showUntrackedFiles", VALUE_0: "no"] do
        System.put_env("GIT_CONFIG_#{name}", value)
        on_exit(fn -> System.delete_env("GIT_CONFIG_#{name}") end)
      end

      assert Git.status(repo) == {:ok, []}
    end

    # To the tree that isn't "nothing changed", which it would show the same.
    test "a git that fails says so", %{repo: repo} do
      commit(repo, %{"a" => "1"})
      config = Path.join(repo, ".git/config")
      good = File.read!(config)

      File.write!(config, good <> "[broken")
      assert Git.status(repo) == {:error, "git config ended with 128"}

      File.write!(config, good)
      File.write!(Path.join(repo, ".git/index"), "no index")
      assert Git.status(repo) == {:error, "git status ended with 128"}

      # As for a repository that git won't read, being someone else's.
      File.rm!(Path.join(repo, ".git/HEAD"))
      assert Git.status(repo) == {:error, "git rev-parse ended with 128"}
    end

    test "nothing to ask outside a work tree, where git isn't started, and no git to ask", %{
      dir: dir,
      repo: repo
    } do
      {trap, log} = trap_in(dir)
      another_git(trap)
      File.mkdir_p!(Path.join(dir, "plain"))
      assert Git.status(Path.join(dir, "plain")) == :none
      assert Git.status(Path.join(dir, "not there")) == :none
      assert ran(log) == []

      another_git("geex-test-no-such-git")
      assert Git.status(repo) == :no_git
      assert Git.work_tree(repo) == :no_git
      assert Git.run(["version"]) == :no_git
    end
  end
end
