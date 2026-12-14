defmodule Geex.Tree.Marks do
  @moduledoc """
  What git says of the files under the tree's root, for its rows to show
  ([ADR-0060](../../../doc/adr/0060-what-git-says-in-the-tree.md)): `:changed`, `:new`, or nothing.

  A file is `:new` when git has no earlier version of it, staged or not, and `:changed` when it has one
  and this isn't it, a merge's conflict included. A folder is `:changed` when anything in it is, a file
  deleted from it too, else `:new` when anything in it is. So a closed folder says what is inside.

  Made of what `Geex.Git.status/1` gives, which names a folder of nothing but new files once, without the
  files: they are `:new` for being in it. Pure.
  """

  @typedoc "What a row has to say."
  @type mark :: :changed | :new

  @typedoc "`paths`: each file git names and each folder above one. `new`: the folders git names whole."
  @type t :: %__MODULE__{paths: %{String.t() => mark()}, new: MapSet.t(String.t())}

  defstruct paths: %{}, new: MapSet.new()

  @doc """
  The marks `entries` make, each two letters, what changed in the index and what since, and a path.

      iex> marks = Geex.Tree.Marks.new([{" M", "lib/a.ex"}, {"A ", "lib/b.ex"}, {"??", "doc/"}])
      iex> for path <- ["lib", "lib/a.ex", "lib/b.ex", "lib/c.ex", "doc", "doc/x/y.md"],
      ...>   do: Geex.Tree.Marks.of(marks, path)
      [:changed, :changed, :new, nil, :new, :new]
  """
  @spec new([{String.t(), String.t()}]) :: t()
  def new(entries) do
    Enum.reduce(entries, %__MODULE__{}, fn {xy, path}, marks ->
      put(marks, String.trim_trailing(path, "/"), mark(xy), String.ends_with?(path, "/"))
    end)
  end

  @doc "What to show at `path`, relative to the root: a file, or a folder."
  @spec of(t(), String.t()) :: mark() | nil
  def of(%__MODULE__{paths: paths, new: new}, path) do
    case paths do
      %{^path => mark} -> mark
      _ -> if MapSet.size(new) > 0 and in_one?(new, Path.dirname(path)), do: :new
    end
  end

  defp in_one?(_folders, top) when top in [".", "/"], do: false

  defp in_one?(folders, folder),
    do: MapSet.member?(folders, folder) or in_one?(folders, Path.dirname(folder))

  # Not known to git, or only just added. `AA` and `AU`, `UA` are files a merge couldn't settle.
  defp mark("??"), do: :new
  defp mark(xy) when xy in ["AA", "AU", "UA"], do: :changed
  defp mark(<<x, y>>), do: if(?A in [x, y], do: :new, else: :changed)

  defp put(marks, path, mark, whole_folder?) do
    marks = %{marks | paths: put_up(marks.paths, path, mark)}
    if whole_folder?, do: %{marks | new: MapSet.put(marks.new, path)}, else: marks
  end

  # `mark` at `path` and at each folder above it, as far up as it says something they don't already.
  defp put_up(paths, ".", _mark), do: paths

  defp put_up(paths, path, mark) do
    case paths do
      %{^path => there} when there == mark or there == :changed -> paths
      _ -> paths |> Map.put(path, mark) |> put_up(Path.dirname(path), mark)
    end
  end
end
