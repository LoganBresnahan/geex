defmodule Geex.Git do
  @moduledoc """
  git, as geex runs it by itself: to find the project's root, list its files, leave out what is
  ignored, search, merge, and say what changed. Every call geex makes goes through here, for two
  rules ([ADR-0060](../../doc/adr/0060-what-git-says-in-the-tree.md)).

  **Nothing a repository configures runs.** A repository's `.git/config` can name programs for git to
  run, and a folder you were given or unpacked can bring one along. Opening a file there is not a word
  to run them (BUG-69). So, in every call:

  - no file monitor (`core.fsmonitor`), which commands as different as `ls-files`, `check-ignore` and
    `status` start. It is set to nothing, not to `false`, which a git before 2.36 takes for the name of
    a program;
  - no hook (`core.hooksPath`). From git 2.54 on the settings can name one too, which that leaves on:
    it runs when git writes its index or a ref, and nothing geex asks does;
  - no fetching. A repository can call itself a partial clone, and then git goes for an object that
    isn't there, a `.gitignore` say, in a way the repository chooses, and there are many: its remote's
    program, an alias, a helper asked for a password, a hook. `GIT_NO_LAZY_FETCH` says not to. A git
    from before May 2024 may not know it, so a fetch there ends where it begins, reading its settings:
    one of them is a word git can't take for a yes or a no. That is `fetch.prune` for `git fetch`, and
    `remote.geex.mirror` for a git before 2.29, which fetches without it. Nothing else geex asks reads
    them, but that `status` may look the remotes up. So it goes without the second, which no git it is
    asked of needs;
  - nothing of what Microsoft's git has besides, for very large repositories: a program that says which
    files there are (`core.virtualFilesystem`), one that fetches (`core.useGvfsHelper`), and a hook
    after every command, which runs even when that git ends on a bad setting before it has read where the
    hooks are (`COMMAND_HOOK_LOCK` tells it that one is at work already). No other git knows the three, or
    minds them.

  `status/1` has filters to turn off besides.

  **Nor does it choose the folder.** It can name another for its work tree (`core.worktree`), your home
  say. The project is the one it is in (`top/1`, BUG-78), and geex asks git about a project's files only
  where git has that very folder for the work tree (`work_tree/1`). Anywhere else, in the folder of a
  bare repository too, the project is a folder outside git.

  **One repository at a time.** With `submodule.recurse` set, a search of untracked files is refused
  (BUG-72).

  **git's stderr is dropped.** In the TUI the terminal belongs to the renderer (invariant 4).

  A shell command you type (`!`, `|`) is yours, and runs as you typed it (`Geex.Shell`).
  """

  require Logger

  @vars ["GIT_NO_LAZY_FETCH=1", "COMMAND_HOOK_LOCK=true"]

  @config Enum.flat_map(
            [
              "core.fsmonitor=",
              "core.hooksPath=/dev/null",
              "fetch.prune=geex-never-fetches",
              "core.virtualFilesystem=",
              "core.useGvfsHelper=false",
              "submodule.recurse=false",
              # Paths as they are, not quoted: one with an `é` would come back as `"\\303\\251"`.
              "core.quotePath=false",
              # A match without its column, which git counts in bytes.
              "grep.column=false"
            ],
            &["-c", &1]
          )

  @before_2_29 ["-c", "remote.geex.mirror=geex-never-fetches"]

  # The shell is there for git's stderr, and for the variables: `System.cmd/3` leaves out one whose
  # value is empty. They come first, then the word `git`, then git's arguments, none of it ever part
  # of the script.
  @script ~S|while [ "$1" != git ]; do export "$1"; shift; done; shift; exec "$0" "$@" 2>/dev/null|

  @doc """
  The words of a shell's command line that runs `git` with `args` as geex does.

      iex> {vars, ["git" | words]} = Geex.Git.words(["grep", "-n"]) |> Enum.split_while(&(&1 != "git"))
      iex> {vars, words |> Enum.reject(&(&1 == "-c"))}
      {["GIT_NO_LAZY_FETCH=1", "COMMAND_HOOK_LOCK=true"],
       ["core.fsmonitor=", "core.hooksPath=/dev/null", "fetch.prune=geex-never-fetches",
        "core.virtualFilesystem=", "core.useGvfsHelper=false", "submodule.recurse=false",
        "core.quotePath=false", "grep.column=false", "remote.geex.mirror=geex-never-fetches",
        "grep", "-n"]}
  """
  @spec words([String.t()]) :: [String.t()]
  def words(args), do: @vars ++ ["git" | @config ++ @before_2_29 ++ args]

  @doc """
  Run `git` with `args` as geex does, and with `vars` (each a `"NAME=value"`) in its environment:
  its output and exit status, or `:no_git`.
  """
  @spec run([String.t()], [String.t()]) :: {binary(), non_neg_integer()} | :no_git
  def run(args, vars \\ []), do: start(vars ++ words(args))

  defp start(words) do
    # `:git_executable` (app env) only so a test can have no git, or another one.
    case System.find_executable(Application.get_env(:geex, :git_executable, "git")) do
      nil -> :no_git
      git -> Geex.Program.cmd("sh", ["-c", @script, git | words])
    end
  end

  @doc """
  The project `dir` is in: the folder whose repository git finds there. `nil` outside one, without git,
  and when the repository names another folder for its work tree, one above it too. The tree would list
  that one, and the commands you type (`!`) would run there.

  With `GIT_DIR` or `GIT_WORK_TREE` set, git's answer is taken as it is. You set them, or the git that
  geex is the editor of, for a commit in a submodule.
  """
  @spec top(String.t()) :: String.t() | nil
  def top(dir) do
    ask = ["-C", dir, "rev-parse", "--is-inside-work-tree", "--git-dir", "--show-toplevel"]
    told? = Enum.any?(~w(GIT_DIR GIT_WORK_TREE), &(System.get_env(&1, "") != ""))

    # A newline in one of the paths makes it more than three lines, and those can't be told apart.
    with {out, 0} <- run(ask),
         [inside, kept, top, ""] <- split(out, "\n") do
      if told? or (inside == "true" and same?(dir(top), Path.expand(kept, dir))) do
        top
      else
        Logger.warning("geex git: #{dir}'s repository says its files are in #{top}: not taken")
        nil
      end
    else
      _ -> nil
    end
  end

  @doc """
  Whether git has `root` for the top of a work tree, so whether to ask it about the files there: `:ok`;
  `:none` in a folder outside git, in a bare repository's, which can have work trees in it, and in one
  whose repository has its files elsewhere; `:no_git`; and `{:error, why}` when git can't say, as of a
  repository that is someone else's.
  """
  @spec work_tree(String.t()) :: :ok | :none | :no_git | {:error, String.t()}
  def work_tree(root) do
    case run(["-C", root, "rev-parse", "--is-inside-work-tree", "--show-toplevel"]) do
      {"true\n" <> top, 0} ->
        if same?(String.replace_suffix(top, "\n", ""), root), do: :ok, else: :none

      {"", ended} ->
        {:error, "git rev-parse ended with #{ended}"}

      {_false, _} ->
        :none

      :no_git ->
        :no_git
    end
  end

  @doc """
  A shell's test of whether the folder it is in is a work tree's top to git (`work_tree/1`), for a
  command line.
  """
  @spec work_tree_test() :: String.t()
  def work_tree_test do
    top = Enum.join(words(["rev-parse", "--show-toplevel"]), " ")
    ~s|[ "$(#{top} 2>/dev/null)" -ef . ]|
  end

  # One folder, under two names when one goes through a link.
  defp same?(nil, _), do: false

  defp same?(a, b) do
    with {:ok, %{major_device: device, inode: inode}} <- Geex.Disk.stat(a),
         do: match?({:ok, %{major_device: ^device, inode: ^inode}}, Geex.Disk.stat(b)),
         else: (_ -> false)
  end

  @doc """
  The folder git keeps the work tree at `root` in (its index, its `HEAD`), or `nil`: `.git`, or the
  one a file of that name points to, as in a linked work tree.
  """
  @spec dir(String.t()) :: String.t() | nil
  def dir(root) do
    dot = Path.join(root, ".git")

    case Geex.Disk.stat(dot) do
      {:ok, %{type: :directory}} -> dot
      # A path and a newline: a bigger one isn't git's.
      {:ok, %{type: :regular, size: size}} when size < 10_000 -> pointed_to(dot, root)
      _ -> nil
    end
  end

  defp pointed_to(file, root) do
    case Geex.Disk.read(file) do
      # The line's end isn't the path's, Windows' neither.
      {:ok, "gitdir: " <> dir} -> dir |> String.replace(~r/[\r\n]+\z/, "") |> Path.expand(root)
      _ -> nil
    end
  end

  @typedoc "Two letters of `git status`'s, and a path, with a `/` at its end for a folder of new files."
  @type entry :: {String.t(), String.t()}

  @doc """
  What `git status` says of the work tree at `root`: an entry for each path that isn't as committed, of
  its two letters, what changed in the index and what since, and the path. `:none` when there is no `.git`
  in `root`, or it isn't a work tree (`work_tree/1`); `:no_git`; `:old` when git can't be told to leave
  the filters alone (below); and `{:error, why}` when it fails, which isn't to say that nothing changed.

  Untracked files are listed as your git is set to list them (`status.showUntrackedFiles`), a folder
  of nothing else as one entry. A renamed file is one deleted and one added. Submodules aren't looked
  into. The index isn't written, as `git status` does to save the next one work: that runs a hook, and
  would hold the lock a git command of yours wants.

  A file whose attributes name a filter, as Git LFS's do, is read through that filter, which is a
  program. None runs here, yours and the system's neither, since a repository can have those run
  programs of its choosing (git-lfs's extensions do). When git has to read such a file to tell, as it
  does one just checked out, the file counts as changed only if its size did.

  The filters are emptied in the environment (`GIT_CONFIG_COUNT`), not in `-c` options, where one
  named `a=b` would be cut at its `=` and run. A git before 2.31 (March 2021) doesn't read it, and
  isn't asked.
  """
  @spec status(String.t()) :: {:ok, [entry()]} | :none | :no_git | :old | {:error, String.t()}
  def status(root) do
    ask = ["-C", root, "--no-optional-locks", "status", "--porcelain=v1", "-z"]
    ask = ask ++ ["--no-renames", "--ignore-submodules=all"]

    with true <- dir(root) != nil,
         {:ok, filters} <- filters(root),
         :ok <- work_tree(root),
         {out, 0} <- start(emptied(filters) ++ @vars ++ ["git" | @config ++ ask]) do
      entries =
        for <<letters::binary-size(2), " ", path::binary>> <- split(out), do: {letters, path}

      {:ok, if(filters == [], do: entries, else: sure(entries, root, filters))}
    else
      {_, ended} when is_integer(ended) -> {:error, "git status ended with #{ended}"}
      false -> :none
      none_no_git_old_or_error -> none_no_git_old_or_error
    end
  end

  # The names of the filters there are in `root`. An old git can't be given variables to empty them:
  # `geex.env` is ours, given the same way, and has to come back, with a value that a repository can't
  # have known. The C locale, since in a UTF-8 one a pattern may not match a name that isn't UTF-8, and
  # that filter would run.
  defp filters(root) do
    get = ["-C", root, "config", "-z", "--get-regexp", ~S"^(geex|filter)\."]
    ours = Base.encode16(:crypto.strong_rand_bytes(16))

    case run(get, ["LC_ALL=C" | config([{"geex.env", ours}])]) do
      # 1 is for nothing found, not even ours.
      {out, ended} when ended in [0, 1] ->
        # Each entry is the key, a newline and the value, or the key alone.
        entries = split(out)

        if "geex.env\n#{ours}" in entries,
          do: {:ok, entries |> Enum.flat_map(&driver(hd(split(&1, "\n")))) |> Enum.uniq()},
          else: :old

      {_, ended} ->
        {:error, "git config ended with #{ended}"}

      :no_git ->
        :no_git
    end
  end

  defp emptied(filters) do
    config(
      for filter <- filters,
          {key, value} <- [clean: "", smudge: "", process: "", required: "false"],
          do: {"filter.#{filter}.#{key}", value}
    )
  end

  # `entries` without the files that differ from git's version only for being read without their filter.
  defp sure(entries, root, filters) do
    read = for {" M", path} <- entries, do: path
    same = read |> in_parts(&filtered(&1, root, filters)) |> in_parts(&same_size(&1, root))
    dropped = MapSet.new(same, &{" M", &1})
    Enum.reject(entries, &(&1 in dropped))
  end

  # A command line has room for so many.
  defp in_parts(paths, some), do: paths |> Enum.chunk_every(500) |> Enum.flat_map(some)

  # Those of `paths` whose attributes name one of `filters`.
  defp filtered(paths, root, filters) do
    case run(["-C", root, "check-attr", "-z", "filter", "--" | paths]) do
      {out, 0} ->
        for [path, "filter", name] <- out |> split() |> Enum.chunk_every(3),
            name in filters,
            do: path

      _ ->
        []
    end
  end

  # The files of `paths` as long as when git last looked: its index has the size, in 32 bits. A link isn't
  # one, and goes through no filter.
  defp same_size(paths, root) do
    case run(["-C", root, "--literal-pathspecs", "ls-files", "-z", "--debug", "--" | paths]) do
      {out, 0} ->
        for [_, path, size] <-
              Regex.scan(~r/([^\0]+)\0  ctime: [^\0]*?\n  size: (\d+)\t.*\n/, out),
            {:ok, %{type: :regular, size: now}} <- [Geex.Disk.lstat(Path.join(root, path))],
            rem(now, 0x1_0000_0000) == String.to_integer(size),
            do: path

      _ ->
        []
    end
  end

  # `filter.NAME.clean`'s name, which can hold dots, and can be empty.
  defp driver("filter." <> rest) do
    case rest |> split(".") |> Enum.split(-1) do
      {[], _} -> []
      {name, _key} -> [Enum.join(name, ".")]
    end
  end

  defp driver(_other), do: []

  # `pairs` of git's configuration as the environment gives them, after any it already does.
  defp config(pairs) do
    from =
      case Integer.parse(System.get_env("GIT_CONFIG_COUNT", "")) do
        {n, ""} when n > 0 -> n
        _ -> 0
      end

    numbered =
      for {{key, value}, i} <- Enum.with_index(pairs, from),
          var <- ["GIT_CONFIG_KEY_#{i}=#{key}", "GIT_CONFIG_VALUE_#{i}=#{value}"],
          do: var

    ["GIT_CONFIG_COUNT=#{from + length(pairs)}" | numbered]
  end

  defp split(text, separator \\ <<0>>), do: :binary.split(text, separator, [:global])
end
