defmodule Geex.Edit.MergeTest do
  use ExUnit.Case, async: true
  use ExUnitProperties
  doctest Geex.Edit.Merge

  alias Geex.Edit.{LineDiff, Merge}
  alias Geex.{Cost, Gen}

  @base "1\n2\n3\n4\n5\n"

  test "disjoint changes: both kept, no conflict" do
    assert Merge.merge(@base, "1\nMINE\n3\n4\n5\n", "1\n2\n3\n4\nDISK\n") ==
             {"1\nMINE\n3\n4\nDISK\n", 0}
  end

  test "changes to adjacent lines don't conflict" do
    assert Merge.merge(@base, "1\nMINE\n3\n4\n5\n", "1\n2\nDISK\n4\n5\n") ==
             {"1\nMINE\nDISK\n4\n5\n", 0}
  end

  test "an overlapping hunk takes the disk version; the rest of yours is kept" do
    ours = "1\nMINE\n3\n4\nmine too\n"
    theirs = "1\nDISK\n3\n4\n5\n"
    assert Merge.merge(@base, ours, theirs) == {"1\nDISK\n3\n4\nmine too\n", 1}
  end

  test "the identical change on both sides is not a conflict" do
    assert Merge.merge(@base, "1\nX\n3\n4\n5\n", "1\nX\n3\n4\n5\n") == {"1\nX\n3\n4\n5\n", 0}
  end

  test "disk deleting a line you edited: the delete wins, counted" do
    assert Merge.merge("a\nb\nc", "a\nb!\nc", "a\nc") == {"a\nc", 1}
  end

  test "both inserting at the same point conflicts; disk's insert wins" do
    assert Merge.merge("a\nc", "a\nmine\nc", "a\ndisk\nc") == {"a\ndisk\nc", 1}
  end

  test "inserts at different points both land" do
    assert Merge.merge("1\n2\n3", "1\n2\n3\nmine", "0\n1\n2\n3") == {"0\n1\n2\n3\nmine", 0}
  end

  # ADR-0044: the merge's identities, for any two texts.
  property "identities: no disk change keeps yours; no unsaved edits takes disk" do
    check all(base <- Gen.text(), other <- Gen.text()) do
      assert Merge.merge(base, other, base) == {other, 0}
      assert Merge.merge(base, base, other) == {other, 0}
    end
  end

  property "the plan: every pair of hunks compared, and the kept ones put in one at a time" do
    check all(base <- Gen.text(), ours <- Gen.text(), theirs <- Gen.text()) do
      {mine, disk} = {LineDiff.hunks(base, ours), LineDiff.hunks(base, theirs)}
      {replaced, kept} = Enum.split_with(mine, fn o -> Enum.any?(disk, &overlap?(o, &1)) end)

      merged =
        (kept ++ disk)
        |> Enum.sort_by(&{&1.line, &1.removed}, :desc)
        |> Enum.reduce(String.split(base, "\n"), fn hunk, lines ->
          {above, below} = Enum.split(lines, hunk.line)
          above ++ hunk.added ++ Enum.drop(below, hunk.removed)
        end)

      assert Merge.plan(base, ours, theirs) == %{
               merged: Enum.join(merged, "\n"),
               ours: mine,
               conflicts: Enum.reject(replaced, &(&1 in disk))
             }
    end
  end

  # As the moduledoc has it: both remove a line, both insert at one point, or one inserts strictly
  # inside what the other removes.
  defp overlap?(%{removed: 0} = a, %{removed: 0} = b), do: a.line == b.line
  defp overlap?(%{removed: 0} = a, b), do: a.line > b.line and a.line < b.line + b.removed
  defp overlap?(a, %{removed: 0} = b), do: overlap?(b, a)

  defp overlap?(a, b),
    do: max(a.line, b.line) < min(a.line + a.removed, b.line + b.removed)

  # BUG-51, in reductions: 3 million, and 67 with each of yours compared with all of theirs.
  test "thousands of hunks on both sides cost about their lines" do
    changed = fn at, mark ->
      Enum.map_join(
        1..8_000,
        "\n",
        &if(rem(&1, 2) == at, do: "line #{&1}#{mark}", else: "line #{&1}")
      )
    end

    {base, ours, theirs} = {changed.(2, ""), changed.(0, "!"), changed.(1, "?")}
    {reductions, plan} = Cost.reductions(fn -> Merge.plan(base, ours, theirs) end)
    assert %{conflicts: [], ours: ours} = plan
    assert length(ours) == 4_000
    assert reductions < 12_000_000, "#{reductions} reductions"
  end
end
