defmodule Geex.Highlight.OptimisticTest do
  # The overlay a frame paints keeps the edits since the last pass and applies them only to the
  # spans a frame asks for (BUG-35, BUG-45). The law: that gives what moving every span across
  # each edit in turn does (`Geex.ShiftReference`, the rule written out).
  use ExUnit.Case, async: true
  use ExUnitProperties

  alias Geex.{Cost, Gen, ShiftReference}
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

  # A pass: the spans and ranges it found.
  defp pass(size), do: tuple({spans(size), ranges()})

  # Edits one after another on a text of `size` bytes, some `:unknown`.
  defp edits(size, max) do
    gen all(
          footprints <- Gen.footprints(size, max),
          unknown <- list_of(integer(0..9), length: length(footprints))
        ) do
      Enum.zip_with(footprints, unknown, fn
        _footprint, 0 -> :unknown
        footprint, _ -> footprint
      end)
    end
  end

  # What a frame is to get: a pass over the text at `version`, every span and range moved across
  # each of the `edits` after it.
  defp one_by_one({spans, ranges}, version, edits) do
    numbered = Enum.with_index(edits, version + 1)
    known = for {%{} = footprint, _} <- numbered, do: footprint

    %{
      version:
        Enum.reduce(numbered, version, fn {e, v}, last -> if is_map(e), do: v, else: last end),
      spans: Enum.reduce(known, spans, &ShiftReference.spans(&2, &1)),
      ranges: Enum.reduce(known, ranges, &ShiftReference.ranges(&2, &1))
    }
  end

  defp over(whole, from, to) do
    %{
      whole
      | spans: Enum.filter(whole.spans, &(&1.start_byte < to and &1.end_byte > from)),
        ranges: Enum.filter(whole.ranges, fn {s, e} -> s < to and e > from end)
    }
  end

  defp edit(overlay, version, edits) do
    edits
    |> Enum.with_index(version + 1)
    |> Enum.reduce(overlay, fn {footprint, v}, o -> Optimistic.edit(o, v, footprint) end)
  end

  defp land(overlay, version, {spans, ranges}),
    do: Optimistic.landed(overlay, version, SpanIndex.build(spans), Ranges.index(ranges))

  defp landed(version, pass),
    do: Optimistic.new() |> Optimistic.started(version) |> land(version, pass)

  property "a window of the overlay is the window of every span moved across every edit" do
    check all(
            size <- integer(0..200),
            pass <- pass(size),
            edits <- edits(size, 60),
            version <- integer(0..5),
            from <- integer(-5..(size + 60)),
            len <- integer(0..60)
          ) do
      overlay = version |> landed(pass) |> edit(version, edits)
      whole = one_by_one(pass, version, edits)

      assert Optimistic.window(overlay, from, from + len) == over(whole, from, from + len)
      assert Optimistic.whole(overlay) == whole
      # What the pass found is kept as it was.
      assert Optimistic.exact(overlay) ==
               %{version: version, spans: elem(pass, 0), ranges: elem(pass, 1)}
    end
  end

  # A pass reads the text as it is after `before`, and lands after `during` came too. The
  # reactor can hear of some of the edits the pass read only after it started the pass.
  property "a pass that lands shows its spans moved across only the edits made after its text" do
    check all(
            size <- integer(0..200),
            older <- one_of([constant(nil), pass(size)]),
            before <- edits(size, 20),
            heard_late <- integer(0..length(before)),
            pass <- pass(size + 60),
            during <- edits(size + 60, 40),
            after_it <- edits(size + 60, 10)
          ) do
      first = if older, do: landed(0, older), else: Optimistic.new()
      read = length(before)
      {in_time, late} = Enum.split(before, read - heard_late)

      running =
        first
        |> edit(0, in_time)
        |> Optimistic.started(read)
        |> edit(read - heard_late, late)
        |> edit(read, during)

      # Until it lands the overlay is the older pass's.
      shown = if older, do: one_by_one(older, 0, before ++ during)
      assert Optimistic.whole(running) == shown
      assert Optimistic.whole(land(running, read, pass)) == one_by_one(pass, read, during)

      # It fails instead, and the next to start lands: its edits are those made since its text.
      next = read + length(during)
      again = running |> Optimistic.started(next) |> edit(next, after_it)
      assert Optimistic.whole(land(again, next, pass)) == one_by_one(pass, next, after_it)
    end
  end

  describe "examples" do
    defp span(s, e, c \\ "k"), do: %Span{start_byte: s, end_byte: e, capture: c}

    test "an edit moves the spans after it and leaves those before it" do
      o =
        0
        |> landed({[span(0, 3), span(10, 14)], []})
        |> Optimistic.edit(1, %{at: 5, removed: 0, added: 2})

      assert Optimistic.window(o, 0, 100).spans == [span(0, 3), span(12, 16)]
      assert Optimistic.window(o, 13, 14).spans == [span(12, 16)]
      assert Optimistic.window(o, 3, 12).spans == []
    end

    test "a span the edits moved into the window is found, from either side" do
      o = landed(0, {[span(0, 2), span(100, 104)], []})

      # 90 bytes deleted before it: from 100 to 10.
      left = Optimistic.edit(o, 1, %{at: 5, removed: 90, added: 0})
      assert Optimistic.window(left, 10, 12).spans == [span(10, 14)]

      # 50 bytes typed before a span at 0: from 0 to 50.
      right = Optimistic.edit(o, 1, %{at: 0, removed: 0, added: 50})
      assert Optimistic.window(right, 50, 51).spans == [span(50, 52)]
    end

    test "nothing to paint before the first pass, and what was typed meanwhile moves what it finds" do
      o =
        Optimistic.new()
        |> Optimistic.started(0)
        |> Optimistic.edit(1, %{at: 0, removed: 0, added: 5})

      assert Optimistic.window(o, 0, 100) == nil
      assert Optimistic.whole(o) == nil
      assert Optimistic.exact(o) == nil

      o = land(o, 0, {[span(0, 2)], [{4, 6}]})
      assert Optimistic.window(o, 0, 100) == %{version: 1, spans: [span(5, 7)], ranges: [{9, 11}]}
    end

    test "an :unknown edit moves nothing and keeps the version of the last edit that did" do
      o =
        0
        |> landed({[span(4, 6)], []})
        |> Optimistic.edit(1, %{at: 0, removed: 0, added: 1})
        |> Optimistic.edit(2, :unknown)

      assert Optimistic.window(o, 0, 100) == %{version: 1, spans: [span(5, 7)], ranges: []}
    end
  end

  # BUG-45: every edit past the 32nd since a pass moved every span in the file, so a key held
  # down in a big one fell further behind with each character. Here 500 edits, each in a place of
  # its own, which is the most there is to keep, then a frame's window: the same work on 1,000
  # spans and on 100,000, in a process that holds the overlay alone, as the highlighter does.
  test "an edit and a window cost the same however many spans the file has" do
    edits =
      for i <- 1..500, do: %{at: rem(i * 7_919, 9_000), removed: rem(i, 3), added: rem(i, 5)}

    [small, big] =
      for count <- [1_000, 100_000] do
        starts = Enum.map(0..(count - 1), &(&1 * 10))

        overlay =
          landed(0, {Enum.map(starts, &span(&1, &1 + 6)), Enum.map(starts, &{&1, &1 + 3})})

        Task.await(
          Task.async(fn ->
            {reductions, window} =
              Cost.reductions(fn ->
                overlay |> edit(0, edits) |> Optimistic.window(4_000, 6_000)
              end)

            assert %{spans: [_ | _], ranges: [_ | _]} = window
            reductions
          end)
        )
      end

    assert big < small * 1.25, "#{small} reductions over 1,000 spans, #{big} over 100,000"
  end
end
