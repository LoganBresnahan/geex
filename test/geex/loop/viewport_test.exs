defmodule Geex.Loop.ViewportTest do
  use ExUnit.Case, async: true

  doctest Geex.Loop.Viewport

  alias Geex.Loop.Viewport

  describe "cursor_xy/4 — width-correct cursor position" do
    test "ASCII: x is the grapheme count, y is the line minus scroll" do
      assert Viewport.cursor_xy("hello", {0, 3}, 0) == {3, 0}
    end

    test "a wide glyph before the cursor shifts x by two" do
      # "a中" before the cursor occupies 1 + 2 = 3 columns (U+4E2D is wide).
      assert Viewport.cursor_xy("a\u{4E2D}b", {0, 2}, 0) == {3, 0}
    end

    test "the cursor's line selects the line; col counts within it" do
      assert Viewport.cursor_xy("ab\ncd", {1, 1}, 0) == {1, 1}
    end

    test "scroll lifts the row" do
      assert Viewport.cursor_xy("a\nb\nc", {2, 0}, 1) == {0, 1}
    end

    test "col past the line end clamps to the line width" do
      assert Viewport.cursor_xy("ab", {0, 9}, 0) == {2, 0}
    end

    test "a line past the text end is empty (x = 0)" do
      assert Viewport.cursor_xy("ab", {3, 0}, 0) == {0, 3}
    end
  end

  describe "gutter_width/1 — line-number gutter sizing" do
    test "a small file gets the two-digit minimum (4 columns)" do
      assert Viewport.gutter_width("") == 4
      assert Viewport.gutter_width("a\nb\nc") == 4
    end

    test "grows when the line count crosses a power of ten" do
      assert Viewport.gutter_width(String.duplicate("x\n", 98) <> "x") == 4
      assert Viewport.gutter_width(String.duplicate("x\n", 99) <> "x") == 5
    end
  end

  describe "max_line_width/2 — widest line in the whole buffer" do
    test "is the widest display width across all lines" do
      # "ijklmno" is the widest at 7 — regardless of which lines are on screen.
      assert Viewport.max_line_width("ab\ncdef\ngh\nijklmno", 2) == 7
    end

    test "counts display columns, so a wide glyph is two" do
      # "a中" = 1 + 2 = 3 columns.
      assert Viewport.max_line_width("a\u{4E2D}", 2) == 3
    end
  end

  describe "scroll_for/3 — keep the cursor's line in the viewport" do
    test "a visible cursor leaves the viewport put" do
      assert Viewport.scroll_for(0, 5, 10) == 0
      assert Viewport.scroll_for(3, 5, 10) == 3
    end

    test "a cursor below the viewport scrolls down so it lands on the bottom row" do
      # line 12 in a 10-row window → scroll 3 (shows lines 3..12; cursor at row 9)
      assert Viewport.scroll_for(0, 12, 10) == 3
    end

    test "a cursor above the viewport scrolls up so it lands on the top row" do
      assert Viewport.scroll_for(5, 3, 10) == 3
    end

    test "the top of the file pins scroll at 0" do
      assert Viewport.scroll_for(4, 0, 10) == 0
    end

    test "a zero-height viewport is a no-op" do
      assert Viewport.scroll_for(7, 100, 0) == 7
    end
  end

  describe "scroll_for/4 — with a scrolloff margin" do
    test "scrolls early to keep the margin below the cursor" do
      # 20-row window, scrolloff 3: the cursor must stay 3 rows off the bottom, so a
      # cursor on line 10 (already visible at row 10) still doesn't scroll...
      assert Viewport.scroll_for(0, 10, 20, 3) == 0
      # ...but line 17 is within 3 of the bottom (row 17 of 0..19) → scroll by 1.
      assert Viewport.scroll_for(0, 17, 20, 3) == 1
    end

    test "scrolls early to keep the margin above the cursor" do
      # Viewport shows lines 10..29; cursor on line 11 is within 3 of the top → scroll up.
      assert Viewport.scroll_for(10, 11, 20, 3) == 8
    end

    test "the top of the file pins scroll at 0 — the cursor rides above the margin" do
      assert Viewport.scroll_for(0, 0, 20, 3) == 0
      assert Viewport.scroll_for(0, 2, 20, 3) == 0
    end

    test "the margin is clamped to half the window so the bands never cross" do
      # h = 5 → margin clamps to div(4, 2) = 2, not the requested 10.
      assert Viewport.scroll_for(0, 3, 5, 10) == 1
    end

    test "scrolloff 0 matches the no-margin edge alignment" do
      assert Viewport.scroll_for(0, 12, 10, 0) == Viewport.scroll_for(0, 12, 10)
    end
  end
end
