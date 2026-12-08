defmodule Geex.Highlight.Ranges do
  @moduledoc """
  The byte ranges a background is drawn under ([ADR-0056](../../../doc/adr/0056-a-background-under-typescript-only-syntax.md)
  §3): sorted, none overlapping, kept apart from the syntax spans. Pure.

  `merge/2` makes them from a query's captures, in the highlight pass. They are indexed apart
  from the colours (`index/1`, `window/3`): one long declaration among the spans would widen every
  frame's look-up of them, since `Geex.Highlight.SpanIndex` searches back by the longest span
  (ADR-0035). Sorted and disjoint, their ends are sorted too, so a window is found by binary
  search however long a range is. `shift/2` moves them across an edit, as
  `Geex.Highlight.Span.shift_all/2` moves the colours, until the next pass lands.
  """

  alias Geex.Highlight.Span

  @typedoc "A range of bytes, `[start, end)`."
  @type range :: {non_neg_integer(), non_neg_integer()}

  @typedoc "Ranges indexed for a frame's look-up: `index/1`."
  @type index :: tuple()

  @doc """
  The captured byte `ranges` of `text` as sorted ranges that don't overlap: overlapping and
  touching ones are one, empty ones are dropped, and two with only spaces or tabs between them
  (on one line, then) become one, so `as number` is one run.

      iex> text = "x as number;"
      iex> Geex.Highlight.Ranges.merge([{5, 11}, {2, 4}], text)
      [{2, 11}]
      iex> Geex.Highlight.Ranges.merge([{0, 1}, {3, 4}, {3, 3}], "a\\n b")
      [{0, 1}, {3, 4}]
  """
  @spec merge([range()], binary()) :: [range()]
  def merge(ranges, text) when is_binary(text) do
    ranges
    |> Enum.filter(fn {s, e} -> e > s end)
    |> Enum.sort()
    |> Enum.reduce([], fn
      {s, e}, [{ps, pe} | rest] when s <= pe ->
        [{ps, max(e, pe)} | rest]

      {s, e}, [{ps, pe} | rest] = acc ->
        if blank_gap?(text, pe, s), do: [{ps, e} | rest], else: [{s, e} | acc]

      range, [] ->
        [range]
    end)
    |> Enum.reverse()
  end

  # Whether bytes `[from, to)` of `text` are all spaces or tabs. A gap past the text's end (a
  # stale capture) never joins.
  defp blank_gap?(text, from, to) when to <= byte_size(text),
    do: blank?(binary_part(text, from, to - from))

  defp blank_gap?(_text, _from, _to), do: false

  defp blank?(<<>>), do: true
  defp blank?(<<c, rest::binary>>) when c in [?\s, ?\t], do: blank?(rest)
  defp blank?(_), do: false

  @doc """
  Shift `ranges` across an edit's byte `footprint` (`%{at, removed, added}`), as
  `Geex.Highlight.Span.shift_all/2` shifts the colours: bytes typed at a range's end aren't in
  it, a range wholly deleted is dropped. Order is kept and no two overlap after.

      iex> Geex.Highlight.Ranges.shift([{0, 3}, {5, 8}], %{at: 4, removed: 0, added: 2})
      [{0, 3}, {7, 10}]
  """
  @spec shift([range()], %{
          at: non_neg_integer(),
          removed: non_neg_integer(),
          added: non_neg_integer()
        }) :: [range()]
  def shift(ranges, footprint) do
    ranges
    |> Enum.map(fn {s, e} -> %Span{start_byte: s, end_byte: e, capture: nil} end)
    |> Span.shift_all(footprint)
    |> Enum.map(&{&1.start_byte, &1.end_byte})
  end

  @doc "Index sorted, disjoint `ranges` for `window/3`."
  @spec index([range()]) :: index()
  def index(ranges), do: List.to_tuple(ranges)

  @doc """
  The ranges that overlap bytes `[from, to)`, in order.

      iex> alias Geex.Highlight.Ranges
      iex> index = Ranges.index([{0, 2}, {3, 300}, {310, 312}])
      iex> Ranges.window(index, 200, 311)
      [{3, 300}, {310, 312}]
      iex> Ranges.window(index, 300, 310)
      []
  """
  @spec window(index(), non_neg_integer(), non_neg_integer()) :: [range()]
  def window(index, from, to) do
    first = search(index, from, 0, tuple_size(index))
    take(index, first, to, [])
  end

  # The index of the first range ending past `from` (ends are sorted, the ranges being sorted and
  # disjoint).
  defp search(_index, _from, lo, hi) when lo >= hi, do: lo

  defp search(index, from, lo, hi) do
    mid = div(lo + hi, 2)

    if elem(elem(index, mid), 1) <= from,
      do: search(index, from, mid + 1, hi),
      else: search(index, from, lo, mid)
  end

  defp take(index, i, to, acc) when i < tuple_size(index) do
    case elem(index, i) do
      {s, _e} = range when s < to -> take(index, i + 1, to, [range | acc])
      _ -> Enum.reverse(acc)
    end
  end

  defp take(_index, _i, _to, acc), do: Enum.reverse(acc)
end
