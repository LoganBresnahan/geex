defmodule Geex.Blame do
  @moduledoc """
  Who last wrote each line, derived from the buffer's one undo history: `git blame` over
  geex's history (ADR-0032 step e, display only).

  A blame is a list with one entry per document line: `nil` for a line as loaded, or a
  `{actor, group}` writer, the `meta.actor` of the last command that changed the line and
  its reconcile group id (`nil` for anything but a reconcile), so a late attestation can
  relabel the group's lines in place (`relabel/3`).

  A command's lines are the ones between the longest common prefix and the longest common
  suffix of the document's lines before and after it. When that middle has as many lines after
  as before, only the lines that differ are the command's: a line it left as it was keeps its
  writer, position by position (ADR-0032's 2026-11-12 amendment), so trimming a file's trailing
  whitespace or indenting a selection with a blank line in it marks only the lines it changed.
  So an agent's hunk marks exactly the lines it rewrote, pressing Enter at the end of a line
  marks only the new line, and typing on an agent's line makes that line yours, as in
  `git blame`. An undone command's lines lose
  its mark because the blame is rebuilt from the remaining history (`replay/2`).

  Pure: `value -> value`, like the dispatch core.
  """

  alias Geex.{Dispatch, EditorState}
  alias Geex.Command.Meta

  @type writer :: {Meta.actor(), pos_integer() | nil}
  @type t :: [writer() | nil]

  @doc """
  The blame of a freshly loaded document: every line unwritten.

      iex> Geex.Blame.new(["a", "b"])
      [nil, nil]
  """
  @spec new([String.t()]) :: t()
  def new(lines) when is_list(lines), do: List.duplicate(nil, length(lines))

  @doc "The writer a recorded command stamps on the lines it changes."
  @spec writer(struct()) :: writer()
  def writer(%{meta: %Meta{actor: actor} = meta}), do: {actor, group(meta)}

  @doc """
  Advance `blame` across one command that turned `before` lines into `after` lines: the
  changed lines take `writer`; the common prefix and suffix keep theirs, and so does a line
  between them that the command left as it was, when it kept the line count of that middle.

      iex> Geex.Blame.step([nil, nil, nil], ["a", "b", "c"], ["a", "B", "c"], {:human, nil})
      [nil, {:human, nil}, nil]

      iex> Geex.Blame.step([nil, nil], ["a", "b"], ["a", "", "b"], {:human, nil})
      [nil, {:human, nil}, nil]

      iex> agent = {:external, 3}
      iex> Geex.Blame.step([nil, agent, nil], ["a ", "b", "c "], ["a", "b", "c"], {:human, nil})
      [{:human, nil}, {:external, 3}, {:human, nil}]
  """
  @spec step(t(), [String.t()], [String.t()], writer()) :: t()
  def step(blame, before, after_lines, writer) do
    {old_rest, new_rest, head, rest} = split_common_prefix(before, after_lines, blame, [])
    old_count = length(old_rest)
    new_count = length(new_rest)
    suffix = common_suffix_length(old_rest, old_count, new_rest, new_count)
    old_mid = old_count - suffix
    new_mid = new_count - suffix

    middle =
      if old_mid == new_mid do
        # The same number of lines: position by position, a line left as it was keeps its writer.
        [Enum.take(old_rest, old_mid), Enum.take(new_rest, new_mid), Enum.take(rest, old_mid)]
        |> Enum.zip_with(fn [old, new, was] -> if old == new, do: was, else: writer end)
      else
        List.duplicate(writer, new_mid)
      end

    # The blame's last `suffix` entries, shared rather than copied (BUG-39).
    tail = Enum.drop(rest, max(length(rest) - suffix, 0))
    :lists.reverse(head, middle ++ tail)
  end

  @doc """
  Replay `commands` (oldest first) over `base`, the way `Geex.Dispatch.replay/2` does, and
  build the blame alongside, starting from `base_blame` (by default every line unwritten; a
  compacted ledger's checkpoint carries the blame its base had). Returns the resulting editor
  state and its blame.
  """
  @spec replay(EditorState.t(), [struct()], t() | nil) ::
          {:ok, EditorState.t(), t()} | {:error, {term(), struct()}}
  def replay(%EditorState{} = base, commands, base_blame \\ nil) when is_list(commands) do
    start = base_blame || new(EditorState.lines(base))

    Enum.reduce_while(commands, {:ok, base, start}, fn command, {:ok, editor, blame} ->
      case Dispatch.apply_command(command, editor) do
        {:ok, next} ->
          blame = step(blame, EditorState.lines(editor), EditorState.lines(next), writer(command))
          {:cont, {:ok, next, blame}}

        {:error, reason} ->
          {:halt, {:error, {reason, command}}}
      end
    end)
  end

  @doc """
  A late attestation: the lines last written by reconcile `group` now carry `actor`.

      iex> Geex.Blame.relabel([{:external, 7}, nil, {:external, 8}], 7, {:agent, %{}})
      [{{:agent, %{}}, 7}, nil, {:external, 8}]
  """
  @spec relabel(t(), pos_integer(), Meta.actor()) :: t()
  def relabel(blame, group, actor) do
    Enum.map(blame, fn
      {_old, ^group} -> {actor, group}
      entry -> entry
    end)
  end

  defp group(%Meta{reconcile: %{group: group}}), do: group
  defp group(_meta), do: nil

  # The lines after the common prefix on both sides, and the blame split there: its entries for
  # the prefix (nearest first, for the caller to build once) and the rest, as `Enum.split/2`
  # makes them, all in one walk (BUG-39).
  defp split_common_prefix([line | before], [line | after_lines], [entry | blame], head),
    do: split_common_prefix(before, after_lines, blame, [entry | head])

  defp split_common_prefix([line | before], [line | after_lines], [], head),
    do: split_common_prefix(before, after_lines, [], head)

  defp split_common_prefix(before, after_lines, blame, head),
    do: {before, after_lines, head, blame}

  # The longest common suffix of two lists of `a` and `b` lines: the longer one's extra lines
  # dropped from its front, so the two end together, then the run of equal pairs that ends them
  # (BUG-39: two reversed copies walked it before).
  defp common_suffix_length(before, a, after_lines, b) do
    m = min(a, b)
    trailing_equal(Enum.drop(before, a - m), Enum.drop(after_lines, b - m), m)
  end

  # The run of equal pairs that ends two lists of `left` lines each. Where a run starts, the
  # lists after it are compared whole: equal, the run ends the lists, a look that costs nothing
  # when they are the same list (the lines after an edit are the ones it was given,
  # `Geex.Buffer.Doc`); not, the look stopped at the pair where the run does, and the walk goes
  # on from there, so it stays linear. Reaching the end, the last pair differed.
  defp trailing_equal([], [], _left), do: 0

  defp trailing_equal([line | before], [line | after_lines], left) do
    if before === after_lines,
      do: left,
      else: past_run(before, after_lines, left - 1)
  end

  defp trailing_equal([_ | before], [_ | after_lines], left),
    do: trailing_equal(before, after_lines, left - 1)

  # The rest of a run that doesn't end the lists, up to the pair that differs.
  defp past_run([line | before], [line | after_lines], left),
    do: past_run(before, after_lines, left - 1)

  defp past_run(before, after_lines, left), do: trailing_equal(before, after_lines, left)
end
