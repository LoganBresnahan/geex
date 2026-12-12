defmodule Geex.Edit.Merge do
  @moduledoc """
  Three-way line merge for an out-of-band write to a **dirty** buffer (ADR-0032 step b).

  `base` is the disk text geex last synced, `ours` is the buffer (base plus your unsaved
  edits), `theirs` is the new disk text (base plus the other writer's change). The rule the
  maintainer chose: **disk wins, and you're told.**

    * Every hunk of `theirs` is applied: disk is the writer's ground truth for its next step.
    * Each of your unsaved hunks is kept unless it overlaps one of theirs; an overlapping one
      is replaced by the disk version, and counted as a conflict (unless it is the identical
      change, which loses nothing).

  The caller diffs `ours` against the merged text with `Geex.Edit.LineDiff`, so the merge
  lands as ordinary hunk commands and your replaced text stays one undo away.

  Hunks are compared in `base` line coordinates (`LineDiff.hunks/2`). Two hunks overlap when
  their removed ranges intersect, when both insert at the same point, or when one inserts
  strictly inside the other's removed range. Hunks that only touch at an edge (changing
  adjacent lines) do not conflict; both are kept.
  """

  alias Geex.Edit.LineDiff

  @doc """
  Merge `theirs` into `ours` over `base`. Returns `{merged_text, conflicts}`, where
  `conflicts` is how many of your unsaved hunks were replaced by the disk version.

      iex> Geex.Edit.Merge.merge("a\\nb\\nc", "A\\nb\\nc", "a\\nb\\nC")
      {"A\\nb\\nC", 0}

      iex> Geex.Edit.Merge.merge("a\\nb\\nc", "a\\nmine\\nc", "a\\ndisk\\nc")
      {"a\\ndisk\\nc", 1}
  """
  @spec merge(String.t(), String.t(), String.t()) :: {String.t(), non_neg_integer()}
  def merge(base, ours, theirs) when is_binary(base) and is_binary(ours) and is_binary(theirs) do
    %{merged: merged, conflicts: conflicts} = plan(base, ours, theirs)
    {merged, length(conflicts)}
  end

  @doc """
  The same merge as data: the merged text, your hunks (`ours`, in `base` line coordinates) in
  the order `LineDiff.hunks/2` gives them, and which of them were replaced because they overlap
  one of theirs (an identical change on both sides isn't counted). A per-agent revert
  (`Geex.Revert`) refuses when there are any, and names their lines.
  """
  @spec plan(String.t(), String.t(), String.t()) :: %{
          merged: String.t(),
          ours: [LineDiff.hunk()],
          conflicts: [LineDiff.hunk()]
        }
  def plan(base, ours, theirs) when is_binary(base) and is_binary(ours) and is_binary(theirs) do
    ours_hunks = LineDiff.hunks(base, ours)
    theirs_hunks = LineDiff.hunks(base, theirs)
    {replaced, kept} = split_by_overlap(ours_hunks, theirs_hunks)
    merged = base |> String.split("\n") |> apply_hunks(kept ++ theirs_hunks) |> Enum.join("\n")
    %{merged: merged, ours: ours_hunks, conflicts: replaced -- theirs_hunks}
  end

  # The hunks of yours that overlap one of theirs, and the others. Both lists go down the file, so
  # one of theirs that is above one of yours is above all that follow it too.
  defp split_by_overlap(ours, theirs) do
    {ours, _} =
      Enum.map_reduce(ours, theirs, fn o, theirs ->
        theirs = Enum.drop_while(theirs, &(&1.line + &1.removed < o.line))
        near = Enum.take_while(theirs, &(&1.line <= o.line + o.removed))
        {{o, Enum.any?(near, &overlap?(o, &1))}, theirs}
      end)

    {for({o, true} <- ours, do: o), for({o, false} <- ours, do: o)}
  end

  # Removed ranges are [line, line + removed); a pure insert (removed 0) sits at `line`.
  defp overlap?(%{line: a, removed: n}, %{line: b, removed: m}) do
    cond do
      n > 0 and m > 0 -> a < b + m and b < a + n
      n == 0 and m == 0 -> a == b
      n == 0 -> b < a and a < b + m
      true -> a < b and b < a + n
    end
  end

  @doc """
  Apply non-overlapping hunks (all in the coordinates of `lines`), in one pass over the lines. At
  one line, what an insert adds lands ahead of what a replacement puts there.

      iex> insert = %{line: 1, removed: 0, added: ["new"]}
      iex> Geex.Edit.Merge.apply_hunks(["a", "b", "c"], [%{line: 1, removed: 1, added: ["B"]}, insert])
      ["a", "new", "B", "c"]
  """
  @spec apply_hunks([String.t()], [LineDiff.hunk()]) :: [String.t()]
  def apply_hunks(lines, hunks) do
    {done, rest, _at} =
      hunks
      |> Enum.sort_by(&{&1.line, &1.removed})
      |> Enum.reduce({[], lines, 0}, fn %{line: line, removed: n, added: added},
                                        {done, rest, at} ->
        {kept, rest} = Enum.split(rest, line - at)
        {[added, kept | done], Enum.drop(rest, n), line + n}
      end)

    Enum.concat(Enum.reverse([rest | done]))
  end
end
