defmodule Geex.WidthTest do
  use ExUnit.Case, async: true
  use ExUnitProperties

  doctest Geex.Width

  alias Geex.{Gen, Screen, Width}
  alias Geex.Buffer.Doc
  alias Geex.Highlight.Paint
  alias Geex.Loop.Viewport

  describe "cells/1 — column width of a grapheme" do
    test "ASCII printable is one column" do
      assert Width.cells("a") == 1
      assert Width.cells("Z") == 1
      assert Width.cells("0") == 1
      assert Width.cells(" ") == 1
      assert Width.cells("~") == 1
    end

    test "East-Asian wide characters are two columns" do
      # U+5B57 字, U+4E2D 中, U+FF21 fullwidth Latin capital A.
      assert Width.cells("\u{5B57}") == 2
      assert Width.cells("\u{4E2D}") == 2
      assert Width.cells("\u{FF21}") == 2
    end

    test "wide emoji is two columns" do
      # U+1F389 PARTY POPPER.
      assert Width.cells("\u{1F389}") == 2
    end

    test "a precomposed accented letter is one column" do
      # U+00E9 é.
      assert Width.cells("é") == 1
    end

    test "a base + combining mark is one grapheme, one column (the mark adds 0)" do
      # "e" + U+0301 COMBINING ACUTE ACCENT — one grapheme cluster.
      assert Width.cells("é") == 1
    end

    test "a lone non-spacing combining mark is zero columns" do
      # U+0301 COMBINING ACUTE ACCENT on its own.
      assert Width.cells("́") == 0
    end

    test "explicit zero-width format characters are zero columns" do
      assert Width.cells("​") == 0
      assert Width.cells("‍") == 0
      assert Width.cells("﻿") == 0
    end

    test "control codes are zero columns" do
      assert Width.cells("\t") == 0
      assert Width.cells("\n") == 0
      assert Width.cells("\e") == 0
      assert Width.cells("\d") == 0
    end

    test "the empty string is zero columns" do
      assert Width.cells("") == 0
    end
  end

  describe "string/1 — total column width of a string" do
    test "ASCII sums to its length" do
      assert Width.string("hello") == 5
      assert Width.string("") == 0
    end

    test "a wide glyph counts two" do
      # "a" (1) + U+4E2D 中 (2) + "b" (1) = 4 columns.
      assert Width.string("a\u{4E2D}b") == 4
    end

    test "a combining mark adds zero" do
      # "e" + U+0301 COMBINING ACUTE ACCENT is one grapheme, one column.
      assert Width.string("e\u{0301}") == 1
    end
  end

  describe "col_at_display/3 — display column to 1-based grapheme x (the grid ruler cast)" do
    test "ASCII: display column == grapheme x" do
      assert Width.col_at_display("abcdef", 1) == 1
      assert Width.col_at_display("abcdef", 4) == 4
    end

    test "a wide glyph owns two display columns, both mapping to its grapheme" do
      # "a中b": a=col1, 中=cols2-3 (grapheme 2), b=col4 (grapheme 3).
      line = "a\u{4E2D}b"
      assert Width.col_at_display(line, 1) == 1
      assert Width.col_at_display(line, 2) == 2
      assert Width.col_at_display(line, 3) == 2
      assert Width.col_at_display(line, 4) == 3
    end

    test "a zero-width grapheme owns no column (skipped in the display walk)" do
      # "e" + combining acute is one grapheme of width 1 -> col 1; the next char is col 2.
      line = "e\u{0301}x"
      assert Width.col_at_display(line, 1) == 1
      assert Width.col_at_display(line, 2) == 2
    end

    test "past the drawn width returns the caret after the last grapheme (clamped by the resolver)" do
      assert Width.col_at_display("abc", 99) == 4
      assert Width.col_at_display("", 1) == 1
    end
  end

  # ADR-0044 §8.3, ADR-0027 §2: width renders, never addresses. Every display column maps to the
  # grapheme drawn there: a wide glyph owns two columns, a zero-width grapheme none, a tab every
  # column to its stop (roadmap item 18.7), and past the drawn width is the caret after the last
  # grapheme.
  property "col_at_display/3 maps each display column to the grapheme drawn in it" do
    check all(line <- Gen.fragment(max_length: 20), extra <- integer(1..4), tab <- integer(1..8)) do
      graphemes = Geex.Text.graphemes(line)
      columns = model_columns(graphemes, tab)

      for display_x <- 1..(length(columns) + extra) do
        assert Width.col_at_display(line, display_x, tab) ==
                 Enum.at(columns, display_x - 1, length(graphemes) + 1)
      end
    end
  end

  # BUG-53: printable ASCII is counted by its bytes, eight at a time, wherever it is on the line.
  # Every place is the one a walk over the graphemes finds: a mark after a run joins its last
  # character, and a character that joins the next one takes a run's first.
  property "seek/3 finds the place a walk over the graphemes does" do
    run = string(?\s..?~, max_length: 24)
    control = member_of(["\0", "\e", "\d"])

    check all(
            parts <- list_of(one_of([run, Gen.fragment(max_length: 3), control]), max_length: 5),
            tab <- integer(1..8)
          ) do
      line = Enum.join(parts)
      places = places(line, tab)
      {_, columns, width} = line_end = List.last(places)
      assert Width.seek(line, :end, tab) == line_end

      for c <- 0..(columns + 1),
          do: assert(Width.seek(line, {:col, c}, tab) == Enum.at(places, c, line_end))

      for t <- -1..(width + 1) do
        past = places |> tl() |> Enum.find_index(fn {_, _, v} -> v > t end)

        assert Width.seek(line, {:vcol, t}, tab) ==
                 if(past, do: Enum.at(places, past), else: line_end)
      end
    end
  end

  # Where each grapheme of `line` starts, and where the line ends: `{byte, column, display column}`.
  defp places(line, tab) do
    places =
      line
      |> Geex.Text.graphemes()
      |> Enum.scan({0, 0, 0}, fn g, {p, col, v} ->
        {p + byte_size(g), col + 1, v + Width.advance(g, v, tab)}
      end)

    [{0, 0, 0} | places]
  end

  # The draw walk (`Viewport.cursor_xy/4`, where a grapheme's cursor is painted) and the address walk
  # (`col_at_display/3`, which grapheme a display column names) are two implementations of one
  # mapping; they must agree, or a click or a grid line would address a grapheme other than the
  # one drawn there.
  property "the cursor's display column addresses the grapheme it sits on" do
    check all(line <- Gen.fragment(max_length: 20), tab <- integer(1..8)) do
      graphemes = Geex.Text.graphemes(line)
      columns = model_columns(graphemes, tab)

      for {_g, col} <- Enum.with_index(graphemes), (col + 1) in columns do
        {x, 0} = Viewport.cursor_xy(Doc.new(line), {0, col}, 0, tab)
        assert Width.col_at_display(line, x + 1, tab) == col + 1
      end

      {end_x, 0} = Viewport.cursor_xy(Doc.new(line), {0, length(graphemes)}, 0, tab)
      assert end_x == length(columns)
      assert Width.col_at_display(line, end_x + 1, tab) == length(graphemes) + 1
    end
  end

  # What chrome is laid out with (BUG-42): `clip/2` keeps as much of a text as its columns hold, and
  # no grapheme is cut.
  property "clip/2 is the longest start of a text that draws in so many columns" do
    check all(text <- Gen.fragment(max_length: 20), cols <- integer(-2..24)) do
      clip = Width.clip(text, cols)
      kept = Geex.Text.graphemes(clip)
      {start, rest} = Enum.split(Geex.Text.graphemes(text), length(kept))

      assert start == kept
      assert Width.string(clip) <= max(cols, 0)
      if rest != [], do: assert(Width.string(clip) + Width.cells(hd(rest)) > cols)
    end
  end

  property "clip_start/2 is the text, or the longest end of it that draws after a …" do
    check all(text <- Gen.fragment(max_length: 20), cols <- integer(-2..24)) do
      graphemes = Geex.Text.graphemes(text)
      width = &(&1 |> Enum.map(fn grapheme -> Width.cells(grapheme) end) |> Enum.sum())

      clipped =
        cond do
          width.(graphemes) <= cols ->
            text

          cols < 1 ->
            ""

          true ->
            ends = for dropped <- 1..length(graphemes), do: Enum.drop(graphemes, dropped)
            "…" <> Enum.join(Enum.find(ends, &(width.(&1) < cols)))
        end

      assert Width.clip_start(text, cols) == clipped
    end
  end

  property "pad/2 draws in the columns asked for, or in the text's own when it is wider" do
    check all(text <- Gen.fragment(max_length: 20), cols <- integer(-2..24)) do
      padded = Width.pad(text, cols)
      assert String.starts_with?(padded, text)
      assert Width.string(padded) == max(cols, Width.string(text))
    end
  end

  # The property's first counterexample: the Arabic number sign joins the space after it.
  test "pad/2 after a character that joins the next one" do
    assert Width.string(Width.pad("\u{0600}", 2)) == 2
  end

  # The third walk: the painter (`Highlight.Paint.to_screen/10`, through `Screen.put_grapheme/4`)
  # puts each grapheme in the column `col_at_display/3` says it occupies: a wide glyph's lead in
  # its first column and a continuation ("") in its second, nothing for a zero-width one, blanks
  # in every column of a tab (roadmap item 18.7), and the background past the drawn width. The
  # text starts after a gutter of `x0` columns and is scrolled `hscroll` columns: a tab's stops
  # count from the line's start, not the screen's, and a wide glyph whose lead is scrolled off
  # leaves a blank.
  property "the painter draws each grapheme in the columns col_at_display/3 gives it" do
    theme = Geex.Fixtures.birds()

    check all(
            line <- Gen.fragment(max_length: 20),
            tab <- integer(1..8),
            x0 <- integer(0..5),
            hscroll <- integer(0..24)
          ) do
      graphemes = Geex.Text.graphemes(line)
      width = Width.line(line, tab)
      w = x0 + width + 2
      screen = Paint.to_screen(Doc.new(line), [], theme, w, 1, 0, x0, hscroll, nil, tab)

      for display_x <- (hscroll + 1)..(width + 2)//1 do
        gx = Width.col_at_display(line, display_x, tab)
        cell = Screen.get_cell(screen, x0 + display_x - 1 - hscroll, 0)

        cond do
          gx > length(graphemes) ->
            assert cell.char == " "

          Enum.at(graphemes, gx - 1) == "\t" ->
            assert cell.char == " "

          display_x > 1 and Width.col_at_display(line, display_x - 1, tab) == gx ->
            # A wide glyph's second column: its continuation, or a blank when its lead is off.
            assert cell.char == if(display_x - 1 > hscroll, do: "", else: " ")

          # A byte that isn't UTF-8 is drawn as U+FFFD (BUG-15, ADR-0027's amendment).
          true ->
            g = Enum.at(graphemes, gx - 1)
            assert cell.char == if(String.valid?(g), do: g, else: "\u{FFFD}")
        end
      end
    end
  end

  # The naive model: one entry per display column, naming the grapheme (1-based) drawn there. A
  # tab fills to the next multiple of `tab`; everything else takes `cells/1`.
  defp model_columns(graphemes, tab) do
    graphemes
    |> Enum.with_index(1)
    |> Enum.reduce([], fn {g, gx}, acc ->
      w = if g == "\t", do: tab - rem(length(acc), tab), else: Width.cells(g)
      acc ++ List.duplicate(gx, w)
    end)
  end
end
