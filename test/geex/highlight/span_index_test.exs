defmodule Geex.Highlight.SpanIndexTest do
  use ExUnit.Case, async: true
  use ExUnitProperties

  alias Geex.Highlight.{Span, SpanIndex}

  doctest SpanIndex

  # ADR-0044: for any spans and any windows, the index finds what a walk over every span keeps.
  property "a window holds exactly the spans a walk over all of them would keep" do
    check all(
            spans <- list_of(span(), max_length: 300),
            # A window an edit took bytes out of can end before it starts, in the old text.
            windows <-
              list_of(tuple({integer(0..2_400), integer(-50..500)}),
                min_length: 1,
                max_length: 20
              )
          ) do
      index = SpanIndex.build(spans)
      # Two that start together stay in the order they came.
      in_order = Enum.sort_by(spans, & &1.start_byte)

      for {from, width} <- windows do
        to = from + width
        walked = Enum.filter(in_order, &(&1.end_byte > from and &1.start_byte < to))
        assert SpanIndex.window(index, from, to) == walked
      end

      assert SpanIndex.to_list(index) == in_order
    end
  end

  # The same colour is one name however many spans have it, and names come in any order.
  defp span do
    gen all(
          start <- integer(0..2_000),
          length <- integer(0..300),
          capture <- member_of(~w(keyword string string.escape comment function))
        ) do
      %Span{start_byte: start, end_byte: start + length, capture: capture}
    end
  end

  # A pass over a big file has more spans than a 16-bit number counts, and bytes past 32 bits'
  # worth are still told apart.
  test "far into a big file" do
    far = 5_000_000_000
    spans = for i <- 0..69_999, do: %Span{start_byte: i * 10, end_byte: i * 10 + 4, capture: "a"}
    last = %Span{start_byte: far, end_byte: far + 3, capture: "b"}
    index = SpanIndex.build([last | spans])
    assert SpanIndex.window(index, 699_990, 699_999) == [List.last(spans)]
    assert SpanIndex.window(index, far + 1, far + 2) == [last]
  end

  test "no spans: every window is empty" do
    assert SpanIndex.window(SpanIndex.build([]), 0, 100) == []
  end
end
