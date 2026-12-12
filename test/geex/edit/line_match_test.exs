defmodule Geex.Edit.LineMatchTest do
  use ExUnit.Case, async: true
  use ExUnitProperties
  doctest Geex.Edit.LineMatch

  alias Geex.{Cost, Gen}
  alias Geex.Edit.LineMatch

  # The runs of two texts, after what holds for any two: the lines of a run are the same in both, the
  # runs go down both and none touch, and lines only added or only removed are as far down as they
  # can be.
  defp runs(old, new) do
    {old, new} = {List.to_tuple(old), List.to_tuple(new)}
    runs = LineMatch.runs(old, new)

    for {o, n, count} <- runs do
      assert count > 0
      for i <- 0..(count - 1), do: assert(elem(old, o + i) == elem(new, n + i))
    end

    for [{o, n, count}, {o2, n2, _}] <- Enum.chunk_every(runs, 2, 1, :discard) do
      assert o + count <= o2 and n + count <= n2
      refute {o + count, n + count} == {o2, n2}, "two runs touch"

      if o + count == o2 or n + count == n2 do
        refute elem(old, o + count) == elem(new, n + count), "this change could be further down"
      end
    end

    runs
  end

  defp matched(runs), do: runs |> Enum.map(&elem(&1, 2)) |> Enum.sum()

  # `old` with `ops` done to its lines in turn, over and over.
  defp changed(old, ops) do
    old
    |> Enum.zip(Stream.cycle(ops))
    |> Enum.with_index()
    |> Enum.flat_map(fn
      {{line, :keep}, _} -> [line]
      {{_, :drop}, _} -> []
      {{_, :change}, i} -> ["changed #{i}"]
      {{line, :add}, i} -> [line, "added #{i}"]
    end)
  end

  defp ops, do: list_of(member_of([:keep, :keep, :add, :change, :drop]), length: 1..9)
  defp over(lines, count), do: lines |> Stream.cycle() |> Enum.take(count)
  defp lines(name, count), do: Enum.map(1..count, &"#{name} #{&1}")

  property "as many lines match as can, while the texts differ little" do
    check all(old <- Gen.text(max_lines: 20), new <- Gen.text(max_lines: 20)) do
      {old, new} = {String.split(old, "\n"), String.split(new, "\n")}
      same = for {:eq, lines} <- List.myers_difference(old, new), line <- lines, do: line
      assert matched(runs(old, new)) == length(same)
    end
  end

  property "changed all over, the lines still there match, where each occurs once" do
    check all(ops <- ops()) do
      old = lines("line", 600)

      kept =
        old |> Enum.zip(Stream.cycle(ops)) |> Enum.count(fn {_, op} -> op in [:keep, :add] end)

      assert old |> runs(changed(old, ops)) |> matched() == kept
    end
  end

  property "a few lines over and over, changed all over" do
    check all(
            few <- list_of(Gen.line(), length: 1..12),
            ops <- ops(),
            every <- integer(2..90)
          ) do
      # Now and then, one that occurs once.
      old =
        few
        |> over(600)
        |> Enum.with_index()
        |> Enum.map(fn {line, i} -> if rem(i, every) == 0, do: "#{i}", else: line end)

      new = changed(old, ops)
      runs(old, new)
      runs(new, old)
      assert runs(old, old) == [{0, 0, 600}]
    end
  end

  test "two changes far apart match all that is between them, though no line occurs once" do
    old = over(["{", "  0,", "},"], 3_000)
    new = old |> List.replace_at(10, "  1,") |> List.replace_at(2_990, "  2,")
    assert runs(old, new) == [{0, 0, 10}, {11, 11, 2_979}, {2_991, 2_991, 9}]
  end

  test "all above and below a big change matches, though no line occurs once" do
    old = over(["{", "  0,", "},"], 3_000)
    new = Enum.take(old, 900) ++ lines("new", 400) ++ Enum.drop(old, 1_200)
    assert runs(old, new) == [{0, 0, 900}, {1_200, 1_300, 1_800}]
  end

  test "more than 200 lines changed, none of them there once, are one change" do
    assert runs(over(["a", "b"], 600), over(["b", "a", "a"], 600)) == []
  end

  test "a function put in under another begins at its own first line" do
    old = ["# was", "def a do", "  1", "end", "", "def c do", "  3", "end"]
    new = ["# is"] ++ Enum.slice(old, 1, 4) ++ ["def b do", "  2", "end", ""] ++ Enum.drop(old, 5)
    assert runs(old, new) == [{1, 1, 4}, {5, 9, 3}]
  end

  test "a line changed in each of 300 functions is 300 changes of a line" do
    text = fn name ->
      Enum.flat_map(1..300, &["", "def #{name}#{&1} do", "  run(#{&1})", "  :ok", "end"])
    end

    assert runs(text.("old"), text.("new")) ==
             [{0, 0, 1}] ++ Enum.map(0..298, &{&1 * 5 + 2, &1 * 5 + 2, 4}) ++ [{1_497, 1_497, 3}]
  end

  test "a line that occurs once in each part of the texts matches there" do
    text = fn name ->
      Enum.flat_map(1..3, fn part ->
        ["part #{part}" | Enum.flat_map(1..200, &["step #{&1}", "#{name} #{&1}"])]
      end)
    end

    assert text.("old") |> runs(text.("new")) |> matched() == 3 * 201
  end

  test "of lines moved and those they moved past, the fewer have changed" do
    old = lines("line", 600)
    # 201 lines, down past 300 and up past 300.
    assert old |> runs(Enum.slide(old, 50..250, 550)) |> matched() == 600 - 201
    assert old |> runs(Enum.slide(old, 350..550, 50)) |> matched() == 600 - 201
  end

  # BUG-51, in reductions: the shortest way through 4,000 lines changed of 8,000 took 10 s, and
  # through 8,000, 30.
  test "what it costs grows with the texts, not with how much of them differs" do
    old = lines("line", 8_000)
    two = over(["a", "b"], 8_000)

    # Each number occurs twice, the second time after the next one, so only the last occurs once,
    # and without it only the one before: a split for each, of a gap one line shorter.
    chain = Enum.flat_map(1..2_000, &["#{&1}", "#{&1 - 1}"])

    among = fn name ->
      chain |> Enum.with_index() |> Enum.flat_map(fn {line, i} -> [line, "#{name} #{i}"] end)
    end

    for {what, old, new} <- [
          {"every other line changed", old, changed(old, [:change, :keep])},
          {"every line changed", old, lines("other", 8_000)},
          {"no line occurs once", two, changed(two, [:keep, :keep, :drop, :keep, :add])},
          {"a split for each line", among.("x"), among.("y")}
        ] do
      {old, new} = {List.to_tuple(old), List.to_tuple(new)}
      {reductions, _} = Cost.reductions(fn -> LineMatch.runs(old, new) end)
      per_line = div(reductions, tuple_size(old) + tuple_size(new))
      assert per_line < 1_000, "#{what}: #{per_line} reductions a line"
    end
  end
end
