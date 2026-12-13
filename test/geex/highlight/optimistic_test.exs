defmodule Geex.Highlight.OptimisticTest do
  # The overlay a frame paints keeps the edits since the last pass, asks the pass about the bytes
  # a frame shows, and applies the edits only to what is found there (BUG-35, BUG-45, ADR-0059).
  # The law: that gives what moving every span across each edit in turn does
  # (`Geex.ShiftReference`, the rule written out).
  use ExUnit.Case, async: true
  use ExUnitProperties

  alias Geex.{Cost, Gen, ShiftReference}
  alias Geex.Highlight.{Optimistic, Ranges, Span}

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

  # A pass: the spans and ranges it found, and the languages inside.
  defp pass(size) do
    gen all(
          spans <- spans(size),
          ranges <- ranges(),
          inner <- list_of(tuple({boolean(), ranges(), spans(size)}), max_length: 3)
        ) do
      %{
        spans: spans,
        ranges: ranges,
        inner: for({over, parts, spans} <- inner, do: %{over: over, parts: parts, spans: spans})
      }
    end
  end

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

  # What a frame is to get: a pass over the text at `version`, all it found moved across each of
  # the `edits` after it, and of that what is over the bytes `ranges`.
  defp one_by_one(pass, version, edits, ranges \\ everywhere()) do
    numbered = Enum.with_index(edits, version + 1)
    known = for {%{} = footprint, _} <- numbered, do: footprint

    spans = fn spans ->
      known
      |> Enum.reduce(spans, &ShiftReference.spans(&2, &1))
      |> Enum.filter(&Ranges.over?(ranges, {&1.start_byte, &1.end_byte}))
    end

    parts = fn parts ->
      known
      |> Enum.reduce(parts, &ShiftReference.ranges(&2, &1))
      |> Enum.filter(&Ranges.over?(ranges, &1))
    end

    %{
      version:
        Enum.reduce(numbered, version, fn {e, v}, last -> if is_map(e), do: v, else: last end),
      spans: spans.(pass.spans),
      ranges: parts.(pass.ranges),
      inner:
        for(
          layer <- pass.inner,
          parts = parts.(layer.parts),
          parts != [],
          do: %{layer | parts: parts, spans: spans.(layer.spans)}
        )
    }
  end

  defp everywhere, do: [{0, Geex.Edit.Shift.past()}]

  defp edit(overlay, version, edits) do
    edits
    |> Enum.with_index(version + 1)
    |> Enum.reduce(overlay, fn {footprint, v}, o -> Optimistic.edit(o, v, footprint) end)
  end

  # What a pass found stands in for the syntax the overlay keeps of it.
  defp landed(version, pass),
    do: Optimistic.new() |> Optimistic.started(version) |> Optimistic.landed(version, pass)

  # What a frame showing `ranges` gets, as the highlighter asks: the pass is asked about the bytes
  # `ask/2` names, and gives what is over them, nothing else.
  defp window(overlay, ranges \\ everywhere()) do
    with asked when asked != nil <- Optimistic.ask(overlay, ranges) do
      pass = overlay.pass.syntax

      spans =
        &Enum.filter(&1, fn span -> Ranges.over?(asked, {span.start_byte, span.end_byte}) end)

      parts = &Enum.filter(&1, fn part -> Ranges.over?(asked, part) end)

      found = %{
        spans: spans.(pass.spans),
        ranges: parts.(pass.ranges),
        inner: for(layer <- pass.inner, do: %{layer | spans: spans.(layer.spans)})
      }

      Optimistic.show(overlay, found, ranges)
    end
  end

  property "what a frame gets is all of it moved across every edit, over the bytes it shows" do
    check all(
            size <- integer(0..200),
            pass <- pass(size),
            edits <- edits(size, 60),
            version <- integer(0..5),
            shown <- list_of(tuple({integer(0..(size + 60)), integer(0..60)}), max_length: 4)
          ) do
      overlay = version |> landed(pass) |> edit(version, edits)
      ranges = Ranges.join(for {from, len} <- shown, do: {from, from + len})

      assert window(overlay, ranges) == one_by_one(pass, version, edits, ranges)
      assert window(overlay) == one_by_one(pass, version, edits)
      # What is asked is in order, none overlapping, as the tree takes it.
      asked = Optimistic.ask(overlay, ranges)
      assert asked == Ranges.join(asked)
      # What the pass found is kept as it was.
      assert overlay.pass == %{version: version, syntax: pass}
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
      assert window(running) == if(older, do: one_by_one(older, 0, before ++ during))
      assert window(Optimistic.landed(running, read, pass)) == one_by_one(pass, read, during)

      # It fails instead, and the next to start lands: its edits are those made since its text.
      next = read + length(during)
      again = running |> Optimistic.started(next) |> edit(next, after_it)
      assert window(Optimistic.landed(again, next, pass)) == one_by_one(pass, next, after_it)
    end
  end

  describe "examples" do
    defp span(s, e, c \\ "k"), do: %Span{start_byte: s, end_byte: e, capture: c}
    defp found(spans, ranges \\ []), do: %{spans: spans, ranges: ranges, inner: []}

    test "an edit moves the spans after it and leaves those before it" do
      o =
        0
        |> landed(found([span(0, 3), span(10, 14)]))
        |> Optimistic.edit(1, %{at: 5, removed: 0, added: 2})

      assert window(o, [{0, 100}]).spans == [span(0, 3), span(12, 16)]
      assert window(o, [{13, 14}]).spans == [span(12, 16)]
      assert window(o, [{3, 12}]).spans == []
    end

    test "a span the edits moved into the window is found, from either side" do
      o = landed(0, found([span(0, 2), span(100, 104)]))

      # 90 bytes deleted before it: from 100 to 10.
      left = Optimistic.edit(o, 1, %{at: 5, removed: 90, added: 0})
      assert window(left, [{10, 12}]).spans == [span(10, 14)]

      # 50 bytes typed before a span at 0: from 0 to 50.
      right = Optimistic.edit(o, 1, %{at: 0, removed: 0, added: 50})
      assert window(right, [{50, 51}]).spans == [span(50, 52)]
    end

    test "bytes typed inside a span, and nothing else on screen, are in its colour" do
      # None of them is a byte of the text the pass read: it is asked what lies across the place.
      o = 0 |> landed(found([span(0, 40)])) |> Optimistic.edit(1, %{at: 20, removed: 0, added: 9})
      assert Optimistic.ask(o, [{22, 27}]) == [{19, 21}]
      assert window(o, [{22, 27}]).spans == [span(0, 49)]
    end

    test "nothing to paint before the first pass, and what was typed meanwhile moves what it finds" do
      o =
        Optimistic.new()
        |> Optimistic.started(0)
        |> Optimistic.edit(1, %{at: 0, removed: 0, added: 5})

      assert Optimistic.ask(o, [{0, 100}]) == nil

      o = Optimistic.landed(o, 0, found([span(0, 2)], [{4, 6}]))
      shown = %{version: 1, spans: [span(5, 7)], ranges: [{9, 11}], inner: []}
      assert window(o, [{0, 100}]) == shown
    end

    test "an :unknown edit moves nothing and keeps the version of the last edit that did" do
      o =
        0
        |> landed(found([span(4, 6)]))
        |> Optimistic.edit(1, %{at: 0, removed: 0, added: 1})
        |> Optimistic.edit(2, :unknown)

      assert window(o, [{0, 100}]) == Map.put(found([span(5, 7)]), :version, 1)
    end
  end

  # BUG-45: every edit past the 32nd since a pass moved every span in the file, so a key held
  # down in a big one fell further behind with each character. Here 500 edits, each in a place of
  # its own, which is the most there is to keep, then a frame: what it asks of the pass and shows
  # is the same work whatever the pass holds, since none of that is in this process.
  test "an edit and a frame cost the places edited and what is shown" do
    edits =
      for i <- 1..500, do: %{at: rem(i * 7_919, 9_000), removed: rem(i, 3), added: rem(i, 5)}

    overlay = edit(landed(0, :a_tree), 0, edits)
    ranges = [{4_000, 6_000}]
    # Every span of 6 bytes, 10 apart, that can be over them.
    [{from, to}] = Optimistic.ask(overlay, ranges)
    found = found(for at <- from..to//10, do: span(at, at + 6))

    {reductions, window} =
      Cost.reductions(fn ->
        Optimistic.ask(overlay, ranges)
        Optimistic.show(overlay, found, ranges)
      end)

    assert length(window.spans) == 190
    # 139,000: each of the 190 looked for among the 760 places spans start at and the 580 they
    # end at.
    assert reductions < 500_000, "#{reductions} reductions"

    {reductions, _} = Cost.reductions(fn -> edit(overlay, 500, [hd(edits)]) end)
    # 20,000: it goes over those places once.
    assert reductions < 100_000, "#{reductions} reductions"
  end
end
