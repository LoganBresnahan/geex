defmodule Geex.Tree.MarksTest do
  # What `git status` says, as marks for the tree's rows (ADR-0060).
  use ExUnit.Case, async: true
  use ExUnitProperties

  alias Geex.Tree.Marks

  doctest Marks

  # The two letters of every entry `git status --porcelain=v1 --no-renames` gives: what changed in the
  # index, and what since. The last line is of files a merge couldn't settle.
  @new ["??", "A ", "AM", "AT", "AD", " A"]
  @changed ["M ", " M", "MM", "MT", "MD", "T ", " T", "TM", "TT", "TD", "D ", " D"] ++
             ["DD", "AU", "UD", "UA", "DU", "AA", "UU"]

  defp letters, do: for(xy <- @new, do: {xy, :new}) ++ for(xy <- @changed, do: {xy, :changed})

  # Few names, so that paths share folders; one isn't UTF-8, one ends in a space.
  defp path do
    ["a", "b", "ab", "é", "\xE9", "c "]
    |> member_of()
    |> list_of(min_length: 1, max_length: 4)
    |> map(&Enum.join(&1, "/"))
  end

  # A file with what is said of it, or a folder of nothing but new files, listed whole.
  defp entry do
    one_of([
      map({member_of(letters()), path()}, fn {{xy, mark}, path} -> {xy, mark, path, false} end),
      map(path(), &{"??", :new, &1, true})
    ])
  end

  # As `Geex.Git.status/1` gives it.
  defp said({xy, _, path, whole?}), do: {xy, if(whole?, do: path <> "/", else: path)}

  # The same by looking at every entry: what is at `path` or under it, then what it is in.
  defp by_looking(entries, path) do
    here = for {_, mark, at, _} <- entries, under?(at, path), do: mark

    cond do
      :changed in here -> :changed
      :new in here -> :new
      Enum.any?(entries, fn {_, _, at, whole?} -> whole? and under?(path, at) end) -> :new
      true -> nil
    end
  end

  defp under?(path, folder), do: path == folder or String.starts_with?(path, folder <> "/")

  property "a row's mark is the one its entries give it" do
    check all(
            entries <- list_of(entry(), max_length: 12),
            others <- list_of(path(), max_length: 6)
          ) do
      marks = entries |> Enum.map(&said/1) |> Marks.new()

      for path <- others ++ for({_, _, path, _} <- entries, do: path),
          do: assert({path, Marks.of(marks, path)} == {path, by_looking(entries, path)})
    end
  end

  test "no change, no marks" do
    assert Marks.new([]) == %Marks{}
    assert Marks.of(%Marks{}, "a/b") == nil
  end

  # There was no end to the way up from there.
  test "a path that begins with a slash is in no folder of git's" do
    assert Marks.of(Marks.new([{"??", "a/"}]), "/a/b") == nil
  end

  # `git rm --cached` of one file in a folder leaves the folder untracked, and the file deleted.
  test "a folder both new and changed is changed, the files in it as they are" do
    marks = Marks.new([{"D ", "a/x"}, {"??", "a/"}])

    assert for(path <- ["a", "a/x", "a/y"], do: Marks.of(marks, path)) == [
             :changed,
             :changed,
             :new
           ]
  end
end
