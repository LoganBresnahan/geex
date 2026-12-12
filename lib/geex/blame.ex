defmodule Geex.Blame do
  @moduledoc """
  Who last wrote each line, derived from the buffer's one undo history: `git blame` over
  geex's history (ADR-0032 step e, display only).

  A line's entry is `nil` as loaded, or a `{actor, group}` writer, the `meta.actor` of the last
  command that changed the line and its reconcile group id (`nil` for anything but a reconcile), so
  a late attestation can relabel the group's lines in place (`relabel/3`). A blame is a list of
  **runs**, `{lines, entry}`: that many lines in a row with the same entry, neighbours never alike
  ([ADR-0058](../../doc/adr/0058-the-document-in-pieces-undo-from-a-kept-state.md)). So its length
  follows how often the writer changes down the file, not how many lines there are. `entries/1` and
  `entries/3` give one entry per line.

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

  alias Geex.{EditorState, Runner}
  alias Geex.Buffer.Doc
  alias Geex.Command.Meta

  @type writer :: {Meta.actor(), pos_integer() | nil}
  @type entry :: writer() | nil
  @type t :: [{lines :: pos_integer(), entry()}]

  @doc """
  The blame of a freshly loaded document: every line unwritten.

      iex> Geex.Blame.new(Geex.Buffer.Doc.new("a\\nb"))
      [{2, nil}]
  """
  @spec new(Doc.t()) :: t()
  def new(doc), do: [{Doc.line_count(doc), nil}]

  @doc """
  The blame of `entries`, one per line, for a document of `count` lines: entries past its end are
  dropped and lines with none are unwritten, as a ledger's checkpoint whose blame doesn't match
  its text is read (ADR-0058).

      iex> you = {:human, nil}
      iex> Geex.Blame.from_entries([you, you, nil], 3)
      [{2, {:human, nil}}, {1, nil}]
      iex> Geex.Blame.from_entries([you, you, nil], 1)
      [{1, {:human, nil}}]
      iex> Geex.Blame.from_entries([you], 3)
      [{1, {:human, nil}}, {2, nil}]
  """
  @spec from_entries([entry()], pos_integer()) :: t()
  def from_entries(entries, count) do
    entries = Enum.take(entries, count)
    runs = push({count - length(entries), nil}, [])
    List.foldr(entries, runs, &push({1, &1}, &2))
  end

  @doc """
  Every line's entry, in order.

      iex> Geex.Blame.entries([{2, {:human, nil}}, {1, nil}])
      [{:human, nil}, {:human, nil}, nil]
  """
  @spec entries(t()) :: [entry()]
  def entries(blame),
    do: Enum.flat_map(blame, fn {lines, entry} -> List.duplicate(entry, lines) end)

  @doc """
  The entries of the `n` lines from line `from` on, fewer past the end.

      iex> Geex.Blame.entries([{2, {:human, nil}}, {1, nil}], 1, 5)
      [{:human, nil}, nil]
  """
  @spec entries(t(), non_neg_integer(), non_neg_integer()) :: [entry()]
  def entries([], _from, _n), do: []
  def entries(_blame, _from, 0), do: []

  def entries([{lines, _entry} | blame], from, n) when from >= lines,
    do: entries(blame, from - lines, n)

  def entries([{lines, entry} | blame], from, n) do
    here = min(lines - from, n)
    List.duplicate(entry, here) ++ entries(blame, 0, n - here)
  end

  @doc """
  The first line, counted from 0, whose entry `fun` says yes to, or `nil`.

      iex> Geex.Blame.first_line([{2, nil}, {1, {:human, nil}}], &(&1 != nil))
      2
      iex> Geex.Blame.first_line([{2, nil}], &(&1 != nil))
      nil
  """
  @spec first_line(t(), (entry() -> boolean())) :: non_neg_integer() | nil
  def first_line(blame, fun), do: first_line(blame, fun, 0)

  defp first_line([], _fun, _line), do: nil

  defp first_line([{lines, entry} | blame], fun, line),
    do: if(fun.(entry), do: line, else: first_line(blame, fun, line + lines))

  @doc "The writer a recorded command stamps on the lines it changes."
  @spec writer(struct()) :: writer()
  def writer(%{meta: %Meta{actor: actor} = meta}), do: {actor, group(meta)}

  @doc """
  Advance `blame` across one command that turned document `before` into `later`: the
  changed lines take `writer`; the common prefix and suffix keep theirs, and so does a line
  between them that the command left as it was, when it kept the line count of that middle.

      iex> doc = &Geex.Buffer.Doc.new/1
      iex> Geex.Blame.step([{3, nil}], doc.("a\\nb\\nc"), doc.("a\\nB\\nc"), {:human, nil})
      [{1, nil}, {1, {:human, nil}}, {1, nil}]

      iex> doc = &Geex.Buffer.Doc.new/1
      iex> Geex.Blame.step([{2, nil}], doc.("a\\nb"), doc.("a\\n\\nb"), {:human, nil})
      [{1, nil}, {1, {:human, nil}}, {1, nil}]

      iex> doc = &Geex.Buffer.Doc.new/1
      iex> agent = {:external, 3}
      iex> was = [{1, nil}, {1, agent}, {1, nil}]
      iex> Geex.Blame.step(was, doc.("a \\nb\\nc "), doc.("a\\nb\\nc"), {:human, nil})
      [{1, {:human, nil}}, {1, {:external, 3}}, {1, {:human, nil}}]
  """
  @spec step(t(), Doc.t(), Doc.t(), writer()) :: t()
  def step(blame, before, later, writer) do
    {first, last} = Doc.shared(before, later)
    old = Doc.line_count(before) - first - last
    new = Doc.line_count(later) - first - last
    {head, rest} = split(blame, first, [])
    {was, tail} = split(rest, old, [])

    # The same number of lines: position by position, a line left as it was keeps its writer. (One
    # line differs, or it would be one they share.)
    middle =
      if old == new and new > 1 do
        [Doc.lines(before, first, old), Doc.lines(later, first, new), entries(Enum.reverse(was))]
        |> Enum.zip_with(fn [line, now, entry] ->
          {1, if(line == now, do: entry, else: writer)}
        end)
      else
        [{new, writer}]
      end

    # The runs after the change are shared, not copied.
    List.foldl(head, List.foldr(middle, tail, &push/2), &push/2)
  end

  @doc """
  Replay `commands` (oldest first) over `base`, the way `Geex.Runner.replay/2` does, and
  build the blame alongside, starting from `base_blame` (by default every line unwritten; a
  compacted ledger's checkpoint carries the blame its base had). Returns the resulting editor
  state and its blame.
  """
  @spec replay(EditorState.t(), [struct()], t() | nil) ::
          {:ok, EditorState.t(), t()} | {:error, {term(), struct()}}
  def replay(%EditorState{} = base, commands, base_blame \\ nil) when is_list(commands) do
    start = base_blame || new(EditorState.doc(base))

    Enum.reduce_while(commands, {:ok, base, start}, fn command, {:ok, editor, blame} ->
      case Runner.apply_command(command, editor) do
        {:ok, next} ->
          blame = step(blame, EditorState.doc(editor), EditorState.doc(next), writer(command))
          {:cont, {:ok, next, blame}}

        {:error, reason} ->
          {:halt, {:error, {reason, command}}}
      end
    end)
  end

  @doc """
  A late attestation: the lines last written by reconcile `group` now carry `actor`.

      iex> Geex.Blame.relabel([{1, {:external, 7}}, {2, nil}, {1, {:external, 8}}], 7, {:agent, %{}})
      [{1, {{:agent, %{}}, 7}}, {2, nil}, {1, {:external, 8}}]
  """
  @spec relabel(t(), pos_integer(), Meta.actor()) :: t()
  def relabel(blame, group, actor) do
    List.foldr(blame, [], fn
      {lines, {_old, ^group}}, runs -> push({lines, {actor, group}}, runs)
      run, runs -> push(run, runs)
    end)
  end

  defp group(%Meta{reconcile: %{group: group}}), do: group
  defp group(_meta), do: nil

  # A run in front of `runs`, joined with the first when they have the same entry.
  defp push({0, _entry}, runs), do: runs
  defp push({lines, entry}, [{more, entry} | runs]), do: [{lines + more, entry} | runs]
  defp push(run, runs), do: [run | runs]

  # The runs of the first `lines` lines, nearest first, and the rest.
  defp split(runs, 0, taken), do: {taken, runs}

  defp split([{lines, _entry} = run | runs], wanted, taken) when lines <= wanted,
    do: split(runs, wanted - lines, [run | taken])

  defp split([{lines, entry} | runs], wanted, taken),
    do: {[{wanted, entry} | taken], [{lines - wanted, entry} | runs]}
end
