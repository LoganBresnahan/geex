defmodule Geex.Highlight.RangesTest do
  # The background ranges (ADR-0056 §3): merged from a query's captures, shifted across an edit,
  # windowed for a frame. Pure, so properties (ADR-0044).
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

  property "shift: still sorted and none overlapping; bytes typed at a range's edge aren't in it" do
    check all(
            {text, ranges} <- text_and_ranges(),
            at <- integer(0..byte_size(text)),
            removed <- integer(0..(byte_size(text) - at)),
            added <- integer(0..6)
          ) do
      merged = Ranges.merge(ranges, text)
      shifted = Ranges.shift(merged, %{at: at, removed: removed, added: added})

      for {s, e} <- shifted, do: assert(s < e)

      for [{_, e1}, {s2, _}] <- Enum.chunk_every(shifted, 2, 1, :discard),
          do: assert(e1 <= s2)

      # Bytes inserted (nothing removed) are in a range only if the edit was inside one: typed at
      # a range's edge, they inherit neither neighbour.
      if removed == 0 do
        typed = MapSet.new(at..(at + added - 1)//1)
        inside? = Enum.any?(merged, fn {s, e} -> s < at and at < e end)
        assert MapSet.disjoint?(typed, covered(shifted)) == (not inside? or added == 0)
      end
    end
  end

  property "window: the ranges overlapping [from, to), as a scan of them all gives" do
    check all(
            {text, ranges} <- text_and_ranges(),
            from <- integer(0..(byte_size(text) + 2)),
            len <- integer(0..20),
            at <- integer(0..byte_size(text)),
            removed <- integer(0..(byte_size(text) - at)),
            added <- integer(0..6)
          ) do
      merged = Ranges.merge(ranges, text)
      # The reactor windows shifted ranges too, which may touch (ts-verifier's N2 on 3f0c970).
      shifted = Ranges.shift(merged, %{at: at, removed: removed, added: added})
      to = from + len

      for rs <- [merged, shifted] do
        expected = Enum.filter(rs, fn {s, e} -> e > from and s < to end)
        assert Ranges.window(Ranges.index(rs), from, to) == expected
      end
    end
  end

  describe "shift" do
    # The shift property's first, wrong law shrank to this: bytes replaced at a range's start
    # stay inside it, as Span.shift_all/2 keeps a span over bytes replaced within it.
    test "a replacement at a range's start stays inside it" do
      assert Ranges.shift([{0, 2}], %{at: 0, removed: 1, added: 1}) == [{0, 2}]
    end

    test "text typed at either edge is outside, typed inside is in" do
      assert Ranges.shift([{2, 4}], %{at: 2, removed: 0, added: 1}) == [{3, 5}]
      assert Ranges.shift([{2, 4}], %{at: 4, removed: 0, added: 1}) == [{2, 4}]
      assert Ranges.shift([{2, 4}], %{at: 3, removed: 0, added: 1}) == [{2, 5}]
    end

    test "a range wholly deleted is dropped" do
      assert Ranges.shift([{2, 4}, {6, 8}], %{at: 1, removed: 4, added: 0}) == [{2, 4}]
    end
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
