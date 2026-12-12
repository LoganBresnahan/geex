defmodule Geex.Highlight.RangesTest do
  # The background ranges (ADR-0056 §3): merged from a query's captures and windowed for a frame.
  # Pure, so properties (ADR-0044). What an edit does to them is `Geex.Edit.ShiftTest`'s.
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

  property "window: the ranges overlapping [from, to), as a scan of them all gives" do
    check all(
            {text, ranges} <- text_and_ranges(),
            from <- integer(-2..(byte_size(text) + 2)),
            len <- integer(0..20)
          ) do
      merged = Ranges.merge(ranges, text)
      index = Ranges.index(merged)
      to = from + len

      assert Ranges.window(index, from, to) ==
               Enum.filter(merged, fn {s, e} -> e > from and s < to end)

      assert Ranges.to_list(index) == merged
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
