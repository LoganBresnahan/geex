defmodule Geex.Highlight.OptimisticTest do
  # The overlay a frame paints keeps the edits since the last pass and applies them only to the
  # spans a frame asks for (BUG-35). The law: that gives what shifting every span across each edit
  # did before (`Span.shift_all/2`, `Ranges.shift/2`, then an index of the result).
  use ExUnit.Case, async: true
  use ExUnitProperties

  alias Geex.Highlight.{Optimistic, Ranges, Span, SpanIndex}

  doctest Optimistic

  # Spans over a text of `size` bytes, in start order, some nested or overlapping, as a pass
  # gives them.
  defp spans(size) do
    gen all(
          list <-
            list_of(tuple({integer(0..size), integer(1..12), member_of(~w(a b c))}),
              max_length: 30
            )
        ) do
      list
      |> Enum.map(fn {s, len, c} -> %Span{start_byte: s, end_byte: s + len, capture: c} end)
      |> Enum.sort_by(& &1.start_byte)
    end
  end

  # Background ranges: in order, none overlapping (`Ranges.merge/2`'s).
  defp ranges do
    gen all(parts <- list_of(tuple({integer(0..15), integer(1..20)}), max_length: 5)) do
      {ranges, _end} =
        Enum.map_reduce(parts, 0, fn {gap, len}, at ->
          {{at + gap, at + gap + len}, at + gap + len}
        end)

      ranges
    end
  end

  # Edits one after another on a text of `size` bytes, each a splice within the text as it is by
  # then, some `:unknown`; up to 40, past the 32 kept.
  defp edits(size) do
    gen all(
          raw <-
            list_of(
              tuple({integer(0..1_000), integer(0..12), integer(0..12), integer(0..9)}),
              max_length: 40
            )
        ) do
      {edits, _size} =
        Enum.map_reduce(raw, size, fn
          {_at, _removed, _added, 0}, size ->
            {:unknown, size}

          {at, removed, added, _}, size ->
            at = rem(at, size + 1)
            removed = min(removed, size - at)
            {%{at: at, removed: removed, added: added}, size - removed + added}
        end)

      edits
    end
  end

  # What the frame got before BUG-35: every span and range shifted across each edit in turn,
  # indexed again, and the window looked up.
  defp eager(base_version, spans, ranges, edits, from, to) do
    numbered = Enum.with_index(edits, base_version + 1)
    known = for {fp, _v} <- numbered, fp != :unknown, do: fp
    shifted = Enum.reduce(known, spans, &Span.shift_all(&2, &1))
    shifted_ranges = Enum.reduce(known, ranges, &Ranges.shift(&2, &1))

    version =
      numbered
      |> Enum.filter(fn {fp, _v} -> fp != :unknown end)
      |> List.last({nil, base_version})
      |> elem(1)

    {%{version: version, spans: shifted, ranges: shifted_ranges},
     %{
       version: version,
       spans: SpanIndex.window(SpanIndex.build(shifted), from, to),
       ranges: Ranges.window(Ranges.index(shifted_ranges), from, to)
     }}
  end

  defp overlay(base_version, spans, ranges, edits) do
    edits
    |> Enum.with_index(base_version + 1)
    |> Enum.reduce(Optimistic.new(base_version, SpanIndex.build(spans), ranges), fn {fp, v}, o ->
      Optimistic.edit(o, v, fp)
    end)
  end

  property "a window of the overlay is the window of every span shifted across every edit" do
    check all(
            size <- integer(0..200),
            spans <- spans(size),
            ranges <- ranges(),
            edits <- edits(size),
            base <- integer(0..5),
            from <- integer(-5..(size + 60)),
            len <- integer(0..60)
          ) do
      to = from + len
      overlay = overlay(base, spans, ranges, edits)
      {whole, window} = eager(base, spans, ranges, edits, from, to)

      assert Optimistic.window(overlay, from, to) == window
      assert Optimistic.whole(overlay) == whole
    end
  end

  property "a pass that lands shows its spans shifted across only the edits made after its text" do
    check all(
            size <- integer(0..200),
            spans <- spans(size),
            ranges <- ranges(),
            edits <- edits(size),
            base <- integer(0..5),
            # The pass highlighted the text after its first `k` edits.
            k <- integer(0..length(edits)),
            pass_spans <- spans(size + 60),
            pass_ranges <- ranges(),
            from <- integer(-5..(size + 60)),
            len <- integer(0..60)
          ) do
      to = from + len
      overlay = overlay(base, spans, ranges, edits)
      landed = Optimistic.landed(overlay, base + k, SpanIndex.build(pass_spans), pass_ranges)

      # A pass older than the overlay's base (past 32 edits) is left out: the overlay is newer.
      {whole, window} =
        if base + k >= overlay.base_version,
          do: eager(base + k, pass_spans, pass_ranges, Enum.drop(edits, k), from, to),
          else: eager(base, spans, ranges, edits, from, to)

      assert Optimistic.window(landed, from, to) == window
      assert Optimistic.whole(landed) == whole
    end
  end

  # Shrunk counterexamples and the cases the property reaches only rarely.
  describe "examples" do
    defp span(s, e, c \\ "k"), do: %Span{start_byte: s, end_byte: e, capture: c}

    test "an edit moves the spans after it and leaves those before it" do
      o =
        Optimistic.new(0, SpanIndex.build([span(0, 3), span(10, 14)]), [])
        |> Optimistic.edit(1, %{at: 5, removed: 0, added: 2})

      assert Optimistic.window(o, 0, 100).spans == [span(0, 3), span(12, 16)]
      assert Optimistic.window(o, 13, 14).spans == [span(12, 16)]
      assert Optimistic.window(o, 3, 12).spans == []
    end

    test "a span the edits moved into the window is found, from either side" do
      far = span(100, 104)
      o = Optimistic.new(0, SpanIndex.build([span(0, 2), far]), [])

      # 90 bytes deleted before it: from 100 to 10.
      left = Optimistic.edit(o, 1, %{at: 5, removed: 90, added: 0})
      assert Optimistic.window(left, 10, 12).spans == [span(10, 14)]

      # 50 bytes typed before a span at 0: from 0 to 50.
      right = Optimistic.edit(o, 1, %{at: 0, removed: 0, added: 50})
      assert Optimistic.window(right, 50, 51).spans == [span(50, 52)]
    end

    test "a pass that lands rebases the overlay, keeping only the edits after its text" do
      fp = %{at: 0, removed: 0, added: 1}

      o =
        Optimistic.new(4, SpanIndex.build([span(0, 2)]), [])
        |> Optimistic.edit(5, fp)
        |> Optimistic.edit(6, fp)
        |> Optimistic.edit(7, fp)

      landed = Optimistic.landed(o, 6, SpanIndex.build([span(0, 2, "new")]), [{0, 1}])
      assert %Optimistic{base_version: 6, edits: [{7, ^fp}]} = landed

      assert Optimistic.window(landed, 0, 10) == %{
               version: 7,
               spans: [span(1, 3, "new")],
               ranges: [{1, 2}]
             }

      # Caught up: nothing left to shift.
      assert %{edits: []} = Optimistic.landed(o, 7, SpanIndex.build([]), [])
    end

    test "past 32 edits the oldest is applied to every span, and the window is unchanged" do
      fp = %{at: 0, removed: 0, added: 1}

      o =
        Enum.reduce(
          1..40,
          Optimistic.new(0, SpanIndex.build([span(0, 2)]), []),
          &Optimistic.edit(&2, &1, fp)
        )

      assert length(o.edits) == 32
      assert o.base_version == 8
      assert Optimistic.window(o, 0, 100) == %{version: 40, spans: [span(40, 42)], ranges: []}
      # A pass older than that base would move the overlay back: it is left as it is.
      assert Optimistic.landed(o, 5, SpanIndex.build([]), []) == o
    end

    test "an :unknown edit moves nothing and keeps the version of the last edit that did" do
      o =
        Optimistic.new(0, SpanIndex.build([span(4, 6)]), [])
        |> Optimistic.edit(1, %{at: 0, removed: 0, added: 1})
        |> Optimistic.edit(2, :unknown)

      assert Optimistic.window(o, 0, 100) == %{version: 1, spans: [span(5, 7)], ranges: []}
    end
  end
end
