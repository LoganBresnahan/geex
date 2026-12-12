defmodule Geex.Edit.Shift do
  @moduledoc """
  Where the bytes of a text went in a run of edits: their footprints (`Geex.Edit.Footprint`), one
  after another, kept as one move. The highlighter keeps its last pass's spans on the text with it
  until the next pass lands (`Geex.Highlight.Optimistic`,
  [ADR-0035](../../../doc/adr/0035-the-loop-never-waits.md)). Pure.

  One edit replaces the `removed` bytes at `at` with `added` new ones. A byte before `at` stays,
  one past the removed bytes moves by `added - removed`, and one among them lands on `at`. At `at`
  itself the two ends of a span part: a span that starts there moves past the new bytes, and one
  that ends there stays. So a character typed between two coloured tokens takes neither's colour.

  Each of those two rules cuts the text into stretches of bytes that either all move by the same
  amount or all land on one byte, in order, and so does one such rule after another. So a run of
  edits is two lists of stretches, one for where spans start and one for where they end. An edit
  adds two at most, and none when it carries on from the last, as typing and deleting do: adding
  an edit and looking a span up cost the places edited, however many edits there were, and neither
  costs the text or the spans (BUG-45).
  """

  alias Geex.Edit.Footprint

  # No text is this long: `Geex.Highlight.SpanIndex` keeps a byte's place in 40 bits.
  @past 0x100_0000_0000

  @typedoc "Old bytes `[from, to)`, which all move `by` an amount or all land `at` one byte."
  @type stretch ::
          {from :: non_neg_integer(), to :: pos_integer(),
           {:by, integer()} | {:at, non_neg_integer()}}

  @typedoc "Where spans start and where they end: each list covers every byte, in order."
  @type t :: {starts :: [stretch()], ends :: [stretch()]}

  @doc "A place past the end of every text."
  @spec past() :: pos_integer()
  def past, do: @past

  @doc "No edit: every byte is where it was."
  @spec none() :: t()
  def none, do: {[{0, @past, {:by, 0}}], [{0, @past, {:by, 0}}]}

  @doc """
  `shift`, then one more edit, whose footprint is in the text as `shift` left it.

      iex> alias Geex.Edit.Shift
      iex> typed = Shift.none() |> Shift.add(%{at: 4, removed: 0, added: 1}) |> Shift.add(%{at: 5, removed: 0, added: 1})
      iex> {Shift.span(typed, 0, 4), Shift.span(typed, 4, 9)}
      {{0, 4}, {6, 11}}
  """
  @spec add(t(), Footprint.t()) :: t()
  def add({starts, ends}, %{at: at, removed: removed, added: added}) do
    by = added - removed

    {follow(starts, at, at + removed, at, by),
     follow(ends, at + 1, max(at + removed, at + 1), at, by)}
  end

  @doc """
  Where a span of the old bytes `[from, to)` is now, or `nil` when the edits left nothing of it.

      iex> alias Geex.Edit.Shift
      iex> deleted = Shift.add(Shift.none(), %{at: 2, removed: 8, added: 0})
      iex> {Shift.span(deleted, 0, 12), Shift.span(deleted, 4, 9)}
      {{0, 4}, nil}
  """
  @spec span(t(), non_neg_integer(), non_neg_integer()) ::
          {non_neg_integer(), non_neg_integer()} | nil
  def span({starts, ends}, from, to) do
    from = now(starts, from)
    to = now(ends, to)
    if to > from, do: {from, to}
  end

  @doc """
  Which old bytes to look among for the spans over bytes `[from, to)` now: `{from, to}`, such that
  a span is over them now if it started before that `to`, ended after that `from`, and the edits
  left something of it.

      iex> alias Geex.Edit.Shift
      iex> Shift.none() |> Shift.add(%{at: 0, removed: 0, added: 50}) |> Shift.window(60, 70)
      {10, 20}
  """
  @spec window(t(), integer(), integer()) :: {integer(), integer()}
  def window({starts, ends}, from, to), do: {reaching(ends, from + 1) - 1, reaching(starts, to)}

  # `stretches`, then a step that leaves what is below `lo`, puts `[lo, hi)` at `at` and moves the
  # rest `by`.
  defp follow(stretches, lo, hi, at, by) do
    stretches
    |> Enum.flat_map(fn
      {from, to, {:at, byte}} when byte < lo -> [{from, to, {:at, byte}}]
      {from, to, {:at, byte}} when byte < hi -> [{from, to, {:at, at}}]
      {from, to, {:at, byte}} -> [{from, to, {:at, byte + by}}]
      {from, to, {:by, moved}} -> cut(from, to, moved, lo - moved, hi - moved, at, by)
    end)
    |> join()
  end

  # A stretch that moved by `moved`, cut where the step's `lo` and `hi` were in the old text.
  defp cut(from, to, moved, lo, hi, at, by) do
    lo = lo |> max(from) |> min(to)
    hi = hi |> max(from) |> min(to)

    for {a, b, _} = stretch <- [
          {from, lo, {:by, moved}},
          {lo, hi, {:at, at}},
          {hi, to, {:by, moved + by}}
        ],
        a < b,
        do: stretch
  end

  # Two stretches side by side that move alike are one. A stretch of one byte is said to land on
  # its byte, never to move by an amount: Backspace brings each span that ended on a byte it took
  # to the byte before, so a key held there would otherwise leave a stretch for each.
  defp join([{from, to, {:by, moved}} | rest]) when to - from == 1,
    do: join([{from, to, {:at, from + moved}} | rest])

  defp join([{from, _, move}, {_, to, move} | rest]), do: join([{from, to, move} | rest])
  defp join([stretch | rest]), do: [stretch | join(rest)]
  defp join([]), do: []

  defp now([{_from, to, _move} | rest], byte) when byte >= to, do: now(rest, byte)
  defp now([{_from, _to, {:by, moved}} | _], byte), do: byte + moved
  defp now([{_from, _to, {:at, at}} | _], _byte), do: at

  # The first old byte that is now at `byte` or past it. No byte ever moves past another, so
  # every byte after that one is too.
  defp reaching([{_from, to, {:by, moved}} | rest], byte) when to + moved <= byte,
    do: reaching(rest, byte)

  defp reaching([{from, _to, {:by, moved}} | _], byte), do: max(from, byte - moved)

  defp reaching([{_from, _to, {:at, at}} | rest], byte) when at < byte, do: reaching(rest, byte)
  defp reaching([{from, _to, {:at, _at}} | _], _byte), do: from
  defp reaching([], _byte), do: @past
end
