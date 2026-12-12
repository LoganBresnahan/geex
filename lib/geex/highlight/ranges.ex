defmodule Geex.Highlight.Ranges do
  @moduledoc """
  The byte ranges a background is drawn under ([ADR-0056](../../../doc/adr/0056-a-background-under-typescript-only-syntax.md)
  §3): sorted, none overlapping, kept apart from the syntax spans. Pure.

  `merge/2` makes them from a query's captures, in the highlight pass. They are indexed apart
  from the colours (`index/1`, `window/3`): one long declaration among the spans would widen every
  frame's look-up of them, since `Geex.Highlight.SpanIndex` searches back by the longest span
  (ADR-0035). Sorted and disjoint, their ends are sorted too, so a window is found by binary
  search however long a range is. They are packed into a binary, as the spans are and for the same
  reason. Until the next pass lands, the edits move them as they move the colours
  (`Geex.Highlight.Optimistic`).
  """

  # A range is 10 bytes: its start and its end, 40 bits each.
  @size 10

  @typedoc "A range of bytes, `[start, end)`."
  @type range :: {non_neg_integer(), non_neg_integer()}

  @typedoc "Ranges indexed for a frame's look-up: `index/1`."
  @type index :: binary()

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

  @doc "Index sorted, disjoint `ranges` for `window/3`."
  @spec index([range()]) :: index()
  def index(ranges), do: for({from, to} <- ranges, into: <<>>, do: <<from::40, to::40>>)

  @doc "The indexed ranges, in order."
  @spec to_list(index()) :: [range()]
  def to_list(index), do: for(<<from::40, to::40 <- index>>, do: {from, to})

  @doc """
  The ranges that overlap bytes `[from, to)`, in order.

      iex> alias Geex.Highlight.Ranges
      iex> index = Ranges.index([{0, 2}, {3, 300}, {310, 312}])
      iex> Ranges.window(index, 200, 311)
      [{3, 300}, {310, 312}]
      iex> Ranges.window(index, 300, 310)
      []
  """
  @spec window(index(), integer(), integer()) :: [range()]
  def window(index, from, to) do
    before = search(index, from, 0, div(byte_size(index), @size)) * @size
    index |> binary_part(before, byte_size(index) - before) |> take(to)
  end

  # How many ranges end at `from` or before it (ends are sorted, the ranges being sorted and
  # disjoint).
  defp search(_index, _from, lo, hi) when lo >= hi, do: lo

  defp search(index, from, lo, hi) do
    mid = div(lo + hi, 2)
    before = mid * @size
    <<_::binary-size(^before), _start::40, last::40, _::binary>> = index

    if last <= from,
      do: search(index, from, mid + 1, hi),
      else: search(index, from, lo, mid)
  end

  defp take(<<from::40, last::40, rest::binary>>, to) when from < to,
    do: [{from, last} | take(rest, to)]

  defp take(_index, _to), do: []
end
