defmodule Geex.TrapRepo do
  @moduledoc """
  A repository whose own configuration has git run a program, for the tests of what may not run when
  geex, or its captAInHook payload, asks git about one (BUG-69, BUG-70).
  """

  @doc """
  Make `repo` a partial clone that lacks `folder/.gitignore`, which it has committed: git knows that
  the file is there, and to read it fetches it.

  Returns the ways for that fetch to run `trap`, a program: each a name, the word `trap` is given then,
  and the setting of `repo` it takes, to be tried in turn. The bundle is last, since git finds in it
  what it missed, and isn't there for a git before 2.40, which fetches without one. What a way needs
  besides is put beside `trap`.
  """
  @spec partial(Path.t(), String.t(), Path.t()) :: [{String.t(), String.t(), String.t()}]
  def partial(repo, folder, trap) do
    beside = Path.dirname(trap)
    bundle = Path.join(beside, "bundle")
    git(repo, ["bundle", "create", "-q", bundle, "--all"])

    path = Path.join(folder, ".gitignore")
    <<prefix::binary-size(2), rest::binary>> = git(repo, ["rev-parse", ":" <> path])
    git(repo, ["update-index", "--skip-worktree", path])
    File.rm!(Path.join(repo, path))
    File.rm!(Path.join([repo, ".git/objects", prefix, rest]))

    # git reads a folder's `.gitignore` when it has an untracked file to ask it about.
    File.write!(Path.join([repo, folder, "untracked"]), "")

    hook = Path.join(beside, "hooks/reference-transaction")
    File.mkdir_p!(Path.dirname(hook))
    File.write!(hook, "#!/bin/sh\n'#{trap}' bundle\n")
    File.chmod!(hook, 0o755)

    for {key, value} <- [
          {"core.repositoryformatversion", "1"},
          {"extensions.partialClone", "origin"},
          {"remote.origin.uploadpack", "'#{trap}' program"},
          {"core.sshCommand", "'#{trap}' ssh"},
          {"protocol.ext.allow", "always"},
          # A remote's helper is the command `remote-NAME`. This one is for no name at all.
          {"alias.remote-", "!'#{trap}' alias"},
          {"core.hooksPath", Path.dirname(hook)}
        ],
        do: git(repo, ["config", key, value])

    urls = [
      {"program", "file:///nowhere"},
      {"ssh", "ssh://nowhere/x"},
      {"ext", "ext::#{trap} ext"},
      {"alias", "::x"}
    ]

    for({name, url} <- urls, do: {name, "remote.origin.url", url}) ++
      if(bundles?(), do: [{"bundle", "fetch.bundleURI", bundle}], else: [])
  end

  @doc """
  Write a git at `path` that has what Microsoft's has besides, the git for very large repositories: a
  hook it runs before any command and one it runs after, and two settings, for a program that says which
  files there are and for one that fetches. Each that a call doesn't turn off is said in `log`: `before`,
  `after`, `files`, `fetch`. The one after runs even when that git ends on a bad setting before it has read
  where the hooks are, unless it's told that a hook is at work already.
  """
  @spec microsofts_git(Path.t(), Path.t()) :: :ok
  def microsofts_git(path, log) do
    File.mkdir_p!(Path.dirname(path))

    File.write!(path, """
    #!/bin/sh
    git='#{System.find_executable("git")}'
    # A setting as this call has it: asked with the options that come before the command.
    told() (
      key=$1 options=
      shift
      while :; do
        case $1 in
          -c | -C) options="$options '$1' '$2'" && shift 2 ;;
          -*) options="$options '$1'" && shift ;;
          *) break ;;
        esac
      done
      eval "\\"\\$git\\" $options config $key"
    )
    [ "$(told core.hooksPath "$@")" = /dev/null ] || echo before >>'#{log}'
    [ "$COMMAND_HOOK_LOCK" = true ] || echo after >>'#{log}'
    [ -z "$(told core.virtualFilesystem "$@")" ] || echo files >>'#{log}'
    [ "$(told core.useGvfsHelper "$@")" != true ] || echo fetch >>'#{log}'
    exec "$git" "$@"
    """)

    File.chmod!(path, 0o755)
  end

  defp bundles? do
    {out, 0} = System.cmd("git", ["version"])
    [_, major, minor] = Regex.run(~r/(\d+)\.(\d+)/, out)
    {String.to_integer(major), String.to_integer(minor)} >= {2, 40}
  end

  defp git(repo, args) do
    {out, 0} = System.cmd("git", ["-C", repo | args], stderr_to_stdout: true)
    String.trim(out)
  end
end
