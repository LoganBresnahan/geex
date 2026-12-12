defmodule Geex.Edit.ShiftTest do
  # A run of edits kept as one move (BUG-45). The law: it moves every span as the edits do one
  # after another (`Geex.ShiftReference`, the rule written out), whatever the edits.
  use ExUnit.Case, async: true
  use ExUnitProperties

  alias Geex.Edit.Shift
  alias Geex.{Gen, ShiftReference}
  alias Geex.Highlight.Span

  doctest Shift

  defp span(from, to, capture \\ "x"),
    do: %Span{start_byte: from, end_byte: to, capture: capture}

  defp shift(footprints), do: Enum.reduce(footprints, Shift.none(), &Shift.add(&2, &1))

  defp spans(size) do
    StreamData.list_of(
      StreamData.map({StreamData.integer(0..size), StreamData.integer(1..20)}, fn {from, len} ->
        {from, from + len}
      end),
      min_length: 1,
      max_length: 30
    )
  end

  # `spans` after `footprints`, by the rule, each nil once an edit drops it.
  defp one_by_one({from, to}, footprints) do
    case Enum.reduce(footprints, [span(from, to)], &ShiftReference.spans(&2, &1)) do
      [%Span{start_byte: from, end_byte: to}] -> {from, to}
      [] -> nil
    end
  end

  property "a run of edits moves a span as the edits do one after another" do
    check all(
            size <- integer(0..200),
            footprints <- Gen.footprints(size, 40),
            spans <- spans(size)
          ) do
      shift = shift(footprints)

      for {from, to} = span <- spans,
          do: assert(Shift.span(shift, from, to) == one_by_one(span, footprints))
    end
  end

  # What a frame asks: which of the old spans are over the bytes it shows now.
  property "the old bytes of a window are those a span had to be over to be over it now" do
    check all(
            size <- integer(0..200),
            footprints <- Gen.footprints(size, 40),
            spans <- spans(size),
            from <- integer(-5..260),
            len <- integer(0..80)
          ) do
      to = from + len
      shift = shift(footprints)
      {old_from, old_to} = Shift.window(shift, from, to)

      for {s, e} = span <- spans, {now_s, now_e} <- List.wrap(one_by_one(span, footprints)) do
        assert (s < old_to and e > old_from) == (now_s < to and now_e > from),
               "#{inspect(span)} is now #{inspect({now_s, now_e})}"
      end
    end
  end

  # What an edit and a look-up cost: the stretches there are. Typing and deleting go on from the
  # last edit, so however long a key is held they add none.
  describe "the stretches kept" do
    defp stretches({starts, ends}), do: max(length(starts), length(ends))

    test "a character typed after another adds none" do
      typed = for i <- 0..999, do: %{at: 50 + i, removed: 0, added: 1}
      assert stretches(shift(typed)) == 2
      assert Shift.span(shift(typed), 50, 60) == {1_050, 1_060}
    end

    test "nor does a Backspace after another, over what was typed and then what was there" do
      typed = for i <- 0..9, do: %{at: 50 + i, removed: 0, added: 1}
      back = for i <- 59..30//-1, do: %{at: i, removed: 1, added: 0}
      shift = shift(typed ++ back)
      assert stretches(shift) <= 3
      assert Shift.span(shift, 30, 60) == {30, 40}
      assert Shift.span(shift, 30, 50) == nil
    end

    test "an edit somewhere else adds two at most" do
      edits = for i <- 1..200, do: %{at: rem(i * 7_919, 100_000), removed: 3, added: 2}

      for k <- [1, 10, 200], do: assert(stretches(shift(Enum.take(edits, k))) <= 2 * k + 1)
    end
  end

  # The cases the rule is about, each the first shrunk or thought of.
  describe "one edit" do
    test "typed before a span, it moves; after it, it stays" do
      assert Shift.span(shift([%{at: 5, removed: 0, added: 2}]), 10, 15) == {12, 17}
      assert Shift.span(shift([%{at: 20, removed: 0, added: 3}]), 2, 8) == {2, 8}
    end

    test "typed inside a span, it's in it" do
      assert Shift.span(shift([%{at: 15, removed: 0, added: 1}]), 10, 20) == {10, 21}
    end

    test "typed between two spans, it's in neither" do
      between = shift([%{at: 5, removed: 0, added: 2}])
      assert Shift.span(between, 2, 5) == {2, 5}
      assert Shift.span(between, 5, 9) == {7, 11}
    end

    test "deleted before a span, it moves back; around it, it's gone; over its start, what's left" do
      assert Shift.span(shift([%{at: 5, removed: 3, added: 0}]), 10, 15) == {7, 12}
      assert Shift.span(shift([%{at: 5, removed: 10, added: 0}]), 7, 12) == nil
      assert Shift.span(shift([%{at: 5, removed: 10, added: 0}]), 6, 20) == {5, 10}
    end

    test "replaced, what follows moves by the difference, and a span over the start keeps it" do
      assert Shift.span(shift([%{at: 4, removed: 2, added: 5}]), 10, 14) == {13, 17}
      assert Shift.span(shift([%{at: 0, removed: 1, added: 1}]), 0, 2) == {0, 2}
    end
  end

  # Kept as one move, not as one footprint: a footprint over both would colour the typed byte.
  test "typed where something was deleted, it isn't in the span whose start went with it" do
    edits = [%{at: 6, removed: 2, added: 0}, %{at: 6, removed: 0, added: 1}]
    assert Shift.span(shift(edits), 6, 11) == {7, 10}
  end
end
