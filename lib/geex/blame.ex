defmodule Geex.Blame do
  @moduledoc """
  Who last wrote each line, derived from the buffer's one undo history: `git blame` over
  geex's history (ADR-0032 step e, display only).

  A line's entry is `nil` as loaded, or a `{actor, group}` writer, the `meta.actor` of the last
  command that changed the line and its reconcile group id (`nil` for anything but a reconcile), so
  a late attestation can relabel the group's lines in place (`relabel/3`). A blame holds **runs**,
  `{lines, entry}`: that many lines in a row with the same entry
  ([ADR-0058](../../doc/adr/0058-the-document-in-pieces-undo-from-a-kept-state.md)). So its size
  follows how often the writer changes down the file, not how many lines there are. And it is
  **open** at the line the last command changed, the runs above that nearest first and the runs
  below, so a command costs the runs between its line and the last one's, not all those above it
  (BUG-52). Where it is open is nobody else's business: `runs/1` is the whole of it from the top,
  and `entries/1` and `entries/3` give one entry per line.

  A command's lines are the ones between the longest common prefix and the longest common
  suffix of the document's lines before and after it. When that middle has as many lines after
  as before, only the lines that differ are the command's: a line it left as it was keeps its
  writer, position by position (ADR-0032's 2026-11-12 amendment), so trimming a file's trailing
  whitespace or indenting a selection with a blank line in it marks only the lines it changed.
  So an agent's hunk marks exactly the lines it rewrote, pressing Enter at the end of a line
  marks only the new line, and typing on an agent's line makes that line yours, as in
  `git blame`. An undone command's lines lose
  its mark because the blame is rebuilt from the commands that are left (`Geex.History`).

  Pure: `value -> value`, like the dispatch core.
  """

  alias Geex.Buffer.Doc
  alias Geex.Command.Meta

  @type writer :: {Meta.actor(), pos_integer() | nil}
  @type entry :: writer() | nil
  @type run :: {lines :: pos_integer(), entry()}

  # Where it is open, with the runs above that line, nearest first, and those from it on. No two
  # neighbours of either list are alike, so a blame open at one line has one form.
  @opaque t :: {above :: [run()], line :: non_neg_integer(), below :: [run()]}

  @doc "The blame of a freshly loaded document: every line unwritten."
  @spec new(Doc.t()) :: t()
  def new(doc), do: unwritten(Doc.line_count(doc))

  defp unwritten(count), do: {[], 0, [{count, nil}]}

  @doc """
  The runs of `blame`, from the top, as few as they can be: those of two blames are equal just when
  their lines have the same writers.

      iex> Geex.Blame.runs(Geex.Blame.new(Geex.Buffer.Doc.new("a\\nb")))
      [{2, nil}]
  """
  @spec runs(t()) :: [run()]
  def runs({above, _line, below}), do: List.foldl(above, below, &push/2)

  @doc """
  The blame of `entries`, one per line, for a document of `count` lines. Any other number of them,
  as a damaged checkpoint can have, says nothing of whose a line is, so every line is unwritten.

      iex> you = {:human, nil}
      iex> Geex.Blame.runs(Geex.Blame.from_entries([you, you, nil], 3))
      [{2, {:human, nil}}, {1, nil}]
      iex> Geex.Blame.runs(Geex.Blame.from_entries([you, nil], 3))
      [{3, nil}]
  """
  @spec from_entries([entry()], pos_integer()) :: t()
  def from_entries(entries, count) when length(entries) == count,
    do: {[], 0, List.foldr(entries, [], &push({1, &1}, &2))}

  def from_entries(_entries, count), do: unwritten(count)

  @doc """
  The memory `blame` takes, in bytes, if it shares no run with another: a list cell and a tuple for
  each run.

      iex> [before, later] = Enum.map(["a\\nb\\nc", "a\\nB\\nc"], &Geex.Buffer.Doc.new/1)
      iex> Geex.Blame.new(before) |> Geex.Blame.step(before, later, {:human, nil}) |> Geex.Blame.bytes()
      120
  """
  @spec bytes(t()) :: non_neg_integer()
  def bytes({above, _line, below}), do: 40 * (length(above) + length(below))

  @doc """
  Every line's entry, in order.

      iex> Geex.Blame.entries(Geex.Blame.new(Geex.Buffer.Doc.new("a\\nb")))
      [nil, nil]
  """
  @spec entries(t()) :: [entry()]
  def entries(blame), do: blame |> runs() |> each_line()

  @doc """
  The entries of the `n` lines from line `from` on, fewer past the end.

      iex> blame = Geex.Blame.from_entries([{:human, nil}, {:human, nil}, nil], 3)
      iex> Geex.Blame.entries(blame, 1, 5)
      [{:human, nil}, nil]
  """
  @spec entries(t(), non_neg_integer(), non_neg_integer()) :: [entry()]
  def entries(blame, from, n) do
    {_above, _line, below} = open(blame, from)
    {runs, _rest} = take(below, n, [])
    runs |> Enum.reverse() |> each_line()
  end

  defp each_line(runs),
    do: Enum.flat_map(runs, fn {lines, entry} -> List.duplicate(entry, lines) end)

  @doc """
  The first line, counted from 0, whose entry `fun` says yes to, or `nil`.

      iex> blame = Geex.Blame.from_entries([nil, nil, {:human, nil}], 3)
      iex> Geex.Blame.first_line(blame, &(&1 != nil))
      2
      iex> Geex.Blame.first_line(blame, &(&1 == :someone))
      nil
  """
  @spec first_line(t(), (entry() -> boolean())) :: non_neg_integer() | nil
  def first_line(blame, fun), do: blame |> runs() |> first_line(fun, 0)

  defp first_line([], _fun, _line), do: nil

  defp first_line([{lines, entry} | runs], fun, line),
    do: if(fun.(entry), do: line, else: first_line(runs, fun, line + lines))

  @doc "The writer a recorded command stamps on the lines it changes."
  @spec writer(struct()) :: writer()
  def writer(%{meta: %Meta{actor: actor} = meta}), do: {actor, group(meta)}

  @doc """
  Advance `blame` across one command that turned document `before` into `later`: the
  changed lines take `writer`; the common prefix and suffix keep theirs, and so does a line
  between them that the command left as it was, when it kept the line count of that middle.

      iex> [before, later] = Enum.map(["a\\nb\\nc", "a\\nB\\nc"], &Geex.Buffer.Doc.new/1)
      iex> Geex.Blame.new(before) |> Geex.Blame.step(before, later, {:human, nil}) |> Geex.Blame.entries()
      [nil, {:human, nil}, nil]

      iex> [before, later] = Enum.map(["a\\nb", "a\\n\\nb"], &Geex.Buffer.Doc.new/1)
      iex> Geex.Blame.new(before) |> Geex.Blame.step(before, later, {:human, nil}) |> Geex.Blame.entries()
      [nil, {:human, nil}, nil]

      iex> [before, later] = Enum.map(["a \\nb\\nc ", "a\\nb\\nc"], &Geex.Buffer.Doc.new/1)
      iex> was = Geex.Blame.from_entries([nil, {:external, 3}, nil], 3)
      iex> was |> Geex.Blame.step(before, later, {:human, nil}) |> Geex.Blame.entries()
      [{:human, nil}, {:external, 3}, {:human, nil}]
  """
  @spec step(t(), Doc.t(), Doc.t(), writer()) :: t()
  def step(blame, before, later, writer) do
    {first, last} = Doc.shared(before, later)
    old = Doc.line_count(before) - first - last
    new = Doc.line_count(later) - first - last
    {above, ^first, rest} = open(blame, first)
    {was, below} = take(rest, old, [])

    # The same number of lines: position by position, a line left as it was keeps its writer. (One
    # line differs, or it would be one they share.)
    middle =
      if old == new and new > 1 do
        [
          Doc.lines(before, first, old),
          Doc.lines(later, first, new),
          each_line(Enum.reverse(was))
        ]
        |> Enum.zip_with(fn [line, now, entry] ->
          {1, if(line == now, do: entry, else: writer)}
        end)
      else
        [{new, writer}]
      end

    {above, first, List.foldr(middle, below, &push/2)}
  end

  @doc """
  A late attestation: the lines last written by reconcile `group` now carry `actor`. The runs of
  each side past the last of them are shared, not copied, and a blame without any is the one given:
  the history relabels each state it keeps (`Geex.History.attest/3`), and most share their runs.

      iex> blame = Geex.Blame.from_entries([{:external, 7}, nil, {:external, 8}], 3)
      iex> blame |> Geex.Blame.relabel(7, {:agent, %{}}) |> Geex.Blame.entries()
      [{{:agent, %{}}, 7}, nil, {:external, 8}]
  """
  @spec relabel(t(), pos_integer(), Meta.actor()) :: t()
  def relabel({above, line, below} = blame, group, actor) do
    case {relabelled(above, group, actor), relabelled(below, group, actor)} do
      {nil, nil} -> blame
      {new_above, new_below} -> {new_above || above, line, new_below || below}
    end
  end

  # `nil` when none of the runs is the group's.
  defp relabelled([], _group, _actor), do: nil

  defp relabelled([{lines, {_old, group}} | runs], group, actor),
    do: push({lines, {actor, group}}, relabelled(runs, group, actor) || runs)

  defp relabelled([run | runs], group, actor) do
    runs = relabelled(runs, group, actor)
    runs && push(run, runs)
  end

  defp group(%Meta{reconcile: %{group: group}}), do: group
  defp group(_meta), do: nil

  # A run in front of `runs`, joined with the first when they have the same entry.
  defp push({0, _entry}, runs), do: runs
  defp push({lines, entry}, [{more, entry} | runs]), do: [{lines + more, entry} | runs]
  defp push(run, runs), do: [run | runs]

  # The same blame, open at `line`.
  defp open({above, at, below}, line) when line >= at do
    {above, below} = take(below, line - at, above)
    {above, line, below}
  end

  defp open({above, at, below}, line) do
    {below, above} = take(above, at - line, below)
    {above, line, below}
  end

  # The runs of the first `wanted` lines of `runs` moved onto `taken`, and the rest.
  defp take([{lines, _entry} = run | runs], wanted, taken) when lines <= wanted,
    do: take(runs, wanted - lines, push(run, taken))

  defp take([{lines, entry} | runs], wanted, taken) when wanted > 0,
    do: {push({wanted, entry}, taken), [{lines - wanted, entry} | runs]}

  defp take(runs, _wanted, taken), do: {taken, runs}
end
