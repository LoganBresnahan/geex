defmodule Geex.Highlight.Ranges do
  @moduledoc """
  Ranges of a text's bytes, sorted and none overlapping: what a background is drawn under
  ([ADR-0056](../../../doc/adr/0056-a-background-under-typescript-only-syntax.md) §3), which bytes
  a language is read from, and which a frame asks about
  ([ADR-0059](../../../doc/adr/0059-keep-the-syntax-tree.md)). Pure.

  `merge/2` makes the first from a query's captures, kept apart from the syntax spans. Until the
  next pass lands, the edits move them as they move the colours (`Geex.Highlight.Optimistic`).
  """

  @typedoc "A range of bytes, `[start, end)`."
  @type range :: {non_neg_integer(), non_neg_integer()}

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
  def merge(ranges, text) when is_binary(text), do: join(ranges, &blank_gap?(text, &1, &2))

  @doc """
  `ranges`, in any order and overlapping or not, as sorted ranges that don't: two that overlap,
  touch or are at most `gap` bytes apart are one, and empty ones are dropped.

      iex> Geex.Highlight.Ranges.join([{8, 9}, {0, 4}, {2, 5}, {5, 6}, {7, 7}])
      [{0, 6}, {8, 9}]
      iex> Geex.Highlight.Ranges.join([{0, 6}, {8, 9}, {20, 21}], 2)
      [{0, 9}, {20, 21}]
  """
  @spec join([range()], non_neg_integer() | (non_neg_integer(), non_neg_integer() -> boolean())) ::
          [range()]
  def join(ranges, gap \\ 0)

  def join(ranges, gap) when is_integer(gap), do: join(ranges, &(&2 - &1 <= gap))

  def join(ranges, joined?) do
    ranges
    |> Enum.filter(fn {s, e} -> e > s end)
    |> Enum.sort()
    |> Enum.reduce([], fn
      {s, e}, [{ps, pe} | rest] = acc ->
        if s <= pe or joined?.(pe, s), do: [{ps, max(e, pe)} | rest], else: [{s, e} | acc]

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
  The bytes in both.

      iex> Geex.Highlight.Ranges.cut([{0, 10}, {12, 20}], [{4, 14}, {19, 30}])
      [{4, 10}, {12, 14}, {19, 20}]
  """
  @spec cut([{integer(), integer()}], [range()]) :: [range()]
  def cut(ranges, others) do
    for {a, b} <- ranges,
        {c, d} <- others,
        {from, to} = {max(a, c), min(b, d)},
        from < to,
        do: {from, to}
  end

  @doc """
  What is left of `[from, to)` without `holes`.

      iex> Geex.Highlight.Ranges.without({2, 12}, [{0, 3}, {5, 7}, {7, 8}, {11, 14}])
      [{3, 5}, {8, 11}]
  """
  @spec without(range(), [range()]) :: [range()]
  def without({from, to}, holes) do
    {parts, last} =
      holes
      |> join()
      |> Enum.flat_map_reduce(from, fn {s, e}, at -> {[{at, min(s, to)}], max(at, e)} end)

    for {s, e} <- parts ++ [{last, to}], s < e, do: {s, e}
  end

  @doc """
  Whether every byte of `ranges` is in one of `others`.

      iex> alias Geex.Highlight.Ranges
      iex> {Ranges.within?([{2, 4}, {7, 9}], [{0, 5}, {6, 9}]), Ranges.within?([{2, 7}], [{0, 5}, {6, 9}])}
      {true, false}
  """
  @spec within?([range()], [range()]) :: boolean()
  def within?(ranges, others),
    do: Enum.all?(ranges, fn {s, e} -> Enum.any?(others, fn {a, b} -> a <= s and e <= b end) end)

  @doc """
  Whether `[from, to)` overlaps one of `ranges`.

      iex> Enum.map([{0, 3}, {3, 5}, {4, 20}, {9, 12}], &Geex.Highlight.Ranges.over?([{3, 4}, {6, 9}], &1))
      [false, true, true, false]
  """
  @spec over?([{integer(), integer()}], range()) :: boolean()
  def over?(ranges, {from, to}), do: Enum.any?(ranges, fn {s, e} -> s < to and e > from end)

  @doc "Each of `ranges`, `by` bytes on."
  @spec move([{integer(), integer()}], integer()) :: [{integer(), integer()}]
  def move(ranges, by), do: for({s, e} <- ranges, do: {s + by, e + by})
end
