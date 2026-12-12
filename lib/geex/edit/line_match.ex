defmodule Geex.Edit.LineMatch do
  @moduledoc """
  Which lines of one text are which lines of another: what a diff of lines
  (`Geex.Edit.LineDiff`) and the preview's line map (`Geex.Markdown.Place`) are made from.

  The shortest way from one text to the other takes time in proportion to the square of how much
  they differ, and a formatter or an agent can change every line of a big file (BUG-51: 10 s for
  4,000 lines changed of 8,000). Here the time grows with the texts alone:

    1. the lines both begin with, and those both end with, match;
    2. of what is between, if up to 200 lines are removed and added in all, the shortest way there
       is matches the rest (Myers' algorithm), however far apart they are;
    3. past that, the lines that occur once on each side match, as many as are in the same order
       (a patience diff), and each gap between two of them is matched again, from 1;
    4. a gap with no such line matches nothing, so that a diff has it as one change.

  Lines added, or removed, can often be taken to begin at any of a few places: a new function ends
  in the same `end` and blank line as the one before it. They are taken to begin at the last, so
  with the function's own first line, as git has it.

  Pure.
  """

  @typedoc "`count` lines in a row that match, from line `old` of one text and line `new` of the other."
  @type run ::
          {old :: non_neg_integer(), new :: non_neg_integer(), count :: pos_integer()}

  # The longest way looked for, in lines removed and added. Giving up on it costs half its square,
  # and only a gap of more lines than this can make it give up.
  @longest_way 200

  # How many times a gap is split again. None of 12,700 changes in six repositories' history needed
  # more than 3, and a text can be made that would take thousands, each reading every line.
  @splits 10

  @doc """
  The matching lines of `old` and `new`, each a tuple of lines, as the longest runs of them, top to
  bottom.

      iex> Geex.Edit.LineMatch.runs({"a", "b", "c"}, {"a", "new", "b", "c"})
      [{0, 0, 1}, {1, 2, 2}]
  """
  @spec runs(tuple(), tuple()) :: [run()]
  def runs(old, new) when is_tuple(old) and is_tuple(new) do
    texts = {old, new}

    texts
    |> match({0, tuple_size(old), 0, tuple_size(new)}, @splits, [])
    |> Enum.reverse()
    |> settled(texts)
  end

  # Where lines are only added or only removed between two runs, the first run goes on as far as it
  # can, and the second begins that much later: the change moves down. Two that touch become one.
  defp settled([{o, n, count} = run, {o2, n2, more} = next | rest], texts)
       when o + count == o2 or n + count == n2 do
    case same_down(texts, {o + count, o2 + more, n + count, n2 + more}, 0) do
      0 -> [run | settled([next | rest], texts)]
      ^more -> settled([{o, n, count + more} | rest], texts)
      k -> [{o, n, count + k} | settled([{o2 + k, n2 + k, more - k} | rest], texts)]
    end
  end

  defp settled([run | rest], texts), do: [run | settled(rest, texts)]
  defp settled([], _texts), do: []

  # The runs of lines `os` to `oe` of one text and `ns` to `ne` of the other, put before `runs`.
  defp match(texts, {os, oe, ns, ne}, splits, runs) do
    start = same_down(texts, {os, oe, ns, ne}, 0)
    {o, n} = {os + start, ns + start}
    ending = same_up(texts, {o, oe, n, ne}, 0)
    gap = {o, oe - ending, n, ne - ending}
    runs = between(texts, gap, splits, run(os, ns, start, runs))
    run(oe - ending, ne - ending, ending, runs)
  end

  defp run(_o, _n, 0, runs), do: runs
  defp run(o, n, count, runs), do: [{o, n, count} | runs]

  defp same_down({old, new} = texts, {os, oe, ns, ne} = range, count) do
    if os + count < oe and ns + count < ne and elem(old, os + count) == elem(new, ns + count),
      do: same_down(texts, range, count + 1),
      else: count
  end

  defp same_up({old, new} = texts, {os, oe, ns, ne} = range, count) do
    {o, n} = {oe - count - 1, ne - count - 1}

    if o >= os and n >= ns and elem(old, o) == elem(new, n),
      do: same_up(texts, range, count + 1),
      else: count
  end

  defp between(_texts, {os, oe, ns, ne}, _splits, runs) when os == oe or ns == ne, do: runs

  defp between(texts, {os, _, ns, _} = gap, splits, runs) do
    case shortest([{os, ns, runs}], texts, gap, @longest_way) do
      {:ok, runs} -> runs
      :longer when splits > 0 -> split(texts, gap, splits - 1, runs)
      :longer -> runs
    end
  end

  ## The shortest way (Myers' greedy search)

  # `ways` are the furthest ways through with so many lines removed or added, one for each
  # difference between the two numbers, from most added to most removed: the line each is at in both
  # texts, and its runs. One may leave a text, and then never comes to the end of both.
  defp shortest(ways, texts, {_, oe, _, ne} = gap, left) do
    ways = Enum.map(ways, &along(&1, texts, oe, ne))

    case Enum.find(ways, &match?({^oe, ^ne, _runs}, &1)) do
      {_, _, runs} -> {:ok, runs}
      nil when left == 0 -> :longer
      nil -> shortest([added(hd(ways)) | one_more(ways)], texts, gap, left - 1)
    end
  end

  defp along({o, n, runs}, texts, oe, ne) do
    same = same_down(texts, {o, oe, n, ne}, 0)
    {o + same, n + same, run(o, n, same, runs)}
  end

  # One line more: a way removes it and the next one adds it, and of the two, which come to the same
  # difference, the further is kept.
  defp one_more([last]), do: [removed(last)]

  defp one_more([way | [next | _] = rest]),
    do: [further(removed(way), added(next)) | one_more(rest)]

  defp removed({o, n, runs}), do: {o + 1, n, runs}
  defp added({o, n, runs}), do: {o, n + 1, runs}

  defp further({o, _, _} = way, {other, _, _}) when o >= other, do: way
  defp further(_way, other), do: other

  ## The lines that occur once

  defp split({old, new} = texts, {os, oe, ns, ne}, splits, runs) do
    in_new = once(new, ns, ne)
    both = for {line, o} <- once(old, os, oe), o, n = in_new[line], do: {o, n}

    case both |> Enum.sort() |> in_order() do
      [] ->
        runs

      lines ->
        {o, n, runs} =
          Enum.reduce(lines, {os, ns, runs}, fn {o2, n2}, {o, n, runs} ->
            {o2 + 1, n2 + 1, run(o2, n2, 1, match(texts, {o, o2, n, n2}, splits, runs))}
          end)

        match(texts, {o, oe, n, ne}, splits, runs)
    end
  end

  # Where each line from `from` to `to` is, `nil` for one that occurs again.
  defp once(text, from, to) do
    Enum.reduce(from..(to - 1)//1, %{}, fn i, at ->
      Map.update(at, elem(text, i), i, fn _ -> nil end)
    end)
  end

  # The most of `pairs`, in order of their first, whose second goes up too (patience sorting: the
  # last of each pile's, and for each pair the one before it on the pile to its left).
  defp in_order([]), do: []

  defp in_order(pairs) do
    {piles, before} =
      Enum.reduce(pairs, {%{}, %{}}, fn {_, n} = pair, {piles, before} ->
        pile = pile_for(piles, n, 0, map_size(piles))
        {Map.put(piles, pile, pair), Map.put(before, pair, piles[pile - 1])}
      end)

    piles[map_size(piles) - 1]
    |> Stream.iterate(&before[&1])
    |> Enum.take_while(& &1)
    |> Enum.reverse()
  end

  # The first pile whose top is past `n`, of those from `lo` to `hi`, or a new one.
  defp pile_for(_piles, _n, at, at), do: at

  defp pile_for(piles, n, lo, hi) do
    mid = div(lo + hi, 2)

    if elem(piles[mid], 1) < n,
      do: pile_for(piles, n, mid + 1, hi),
      else: pile_for(piles, n, lo, mid)
  end
end
