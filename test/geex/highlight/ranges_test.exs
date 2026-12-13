defmodule Geex.Highlight.RangesTest do
  # Ranges of bytes: the background's, merged from a query's captures (ADR-0056 §3), and those a
  # text is read and asked about by (ADR-0059). Pure, so properties (ADR-0044), held to sets of
  # bytes. What an edit does to them is `Geex.Edit.ShiftTest`'s.
  use ExUnit.Case, async: true
  use ExUnitProperties

  alias Geex.Gen
  alias Geex.Highlight.Ranges

  doctest Ranges

  # A text and up to 12 byte ranges within it, empty ones and overlaps among them.
  defp text_and_ranges do
    gen all(
          text <- Gen.text(),
          size = byte_size(text),
          pairs <- list_of(tuple({integer(0..size), integer(0..size)}), max_length: 12)
        ) do
      {text, for({a, b} <- pairs, do: {min(a, b), max(a, b)})}
    end
  end

  defp covered(ranges), do: MapSet.new(for {s, e} <- ranges, b <- s..(e - 1)//1, do: b)

  defp blank?(bytes), do: bytes =~ ~r/\A[ \t]+\z/

  property "merge: sorted, disjoint, covering every captured byte, adding only same-line gaps of spaces or tabs" do
    check all({text, ranges} <- text_and_ranges()) do
      merged = Ranges.merge(ranges, text)
      inside = covered(ranges)
      out = covered(merged)

      # Each range is non-empty, and each starts past the one before it ends: sorted, none
      # overlapping or touching.
      for {s, e} <- merged, do: assert(s < e)

      for [{_, e1}, {s2, _}] <- Enum.chunk_every(merged, 2, 1, :discard) do
        assert e1 < s2
        # Not joined: the gap holds something other than spaces and tabs.
        refute blank?(binary_part(text, e1, s2 - e1))
      end

      # Every captured byte is covered.
      assert MapSet.subset?(inside, out)

      # A byte added is a space or a tab, in a gap whose every byte is one (so on one line).
      for b <- MapSet.difference(out, inside) do
        assert binary_part(text, b, 1) in [" ", "\t"]
      end

      # Each range starts and ends where a captured range does.
      for {s, e} <- merged do
        assert s in inside and (e - 1) in inside
      end
    end
  end

  # Ranges in order, none overlapping or touching, as `join/2` leaves them.
  defp joined do
    map(list_of(tuple({integer(0..40), integer(0..12)}), max_length: 6), fn pairs ->
      Ranges.join(for {from, len} <- pairs, do: {from, from + len})
    end)
  end

  property "join: one range for those that overlap, touch or are near, and no byte of another" do
    check all(
            pairs <- list_of(tuple({integer(0..40), integer(0..12)}), max_length: 8),
            gap <- integer(0..6)
          ) do
      ranges = for {from, len} <- pairs, do: {from, from + len}
      joined = Ranges.join(ranges, gap)

      for [{_, to}, {from, _}] <- Enum.chunk_every(joined, 2, 1, :discard) do
        assert from - to > gap
      end

      inside = covered(ranges)
      added = MapSet.difference(covered(joined), inside)
      assert MapSet.subset?(inside, covered(joined))
      # Every byte added lies in a gap no longer than `gap` between two that were there.
      for byte <- added do
        before = inside |> Enum.filter(&(&1 < byte)) |> Enum.max()
        next = inside |> Enum.filter(&(&1 > byte)) |> Enum.min()
        assert next - before - 1 <= gap
      end
    end
  end

  property "cut, without, within? and over? are what the bytes say, and come in order" do
    check all(
            a <- joined(),
            b <- joined(),
            from <- integer(0..50),
            len <- integer(1..10),
            holes <- list_of(tuple({integer(0..60), integer(0..4)}), max_length: 5)
          ) do
      {in_a, in_b} = {covered(a), covered(b)}
      whole = {from, from + len}
      # In any order, overlapping or not.
      holes = for {at, size} <- holes, do: {at, at + size}

      assert covered(Ranges.cut(a, b)) == MapSet.intersection(in_a, in_b)
      left = Ranges.without(whole, holes)
      assert covered(left) == MapSet.difference(covered([whole]), covered(holes))
      assert Ranges.within?(a, b) == MapSet.subset?(in_a, in_b)
      assert Ranges.over?(b, whole) == not MapSet.disjoint?(covered([whole]), in_b)
      assert Ranges.move(Ranges.move(a, 7), -7) == a

      for ranges <- [Ranges.cut(a, b), left],
          do: assert(ranges == Ranges.join(ranges) or touching?(ranges))
    end
  end

  # In order and none overlapping, if side by side: what two cuts of one range can be.
  defp touching?(ranges) do
    Enum.all?(Enum.chunk_every(ranges, 2, 1, :discard), fn [{_, to}, {from, _}] -> to <= from end)
  end

  describe "merge" do
    test "joins a gap of spaces and tabs on one line, never across a newline" do
      text = "a \t b\nc"
      assert Ranges.merge([{0, 1}, {4, 5}], text) == [{0, 5}]
      assert Ranges.merge([{4, 5}, {6, 7}], text) == [{4, 5}, {6, 7}]
    end

    test "a no-break space is not a space for the gap" do
      text = "a b"
      assert Ranges.merge([{0, 1}, {3, 4}], text) == [{0, 1}, {3, 4}]
    end

    test "a capture past the text's end (stale) never joins across the gap" do
      assert Ranges.merge([{0, 1}, {8, 9}], "ab") == [{0, 1}, {8, 9}]
    end
  end
end
