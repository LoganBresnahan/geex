defmodule Geex.Highlight.PaintTypeScriptTest do
  # Drawing the TypeScript background (ADR-0056 §4): the range's background under the syntax
  # colour, leading indentation and the space past a line's end left alone, search and the
  # selection over it. Asserted on Screen cells.
  use ExUnit.Case, async: true

  alias Geex.{Screen, Search, Selection}
  alias Geex.Buffer.Doc
  alias Geex.Highlight.{Paint, Span}
  alias Geex.Theme.Style

  @ts {:rgb, 0x36, 0x36, 0x42}

  defp theme, do: Geex.Fixtures.birds()
  defp bg, do: theme().palette.bg

  # The background of each cell of `row`, `from` to `to` columns.
  defp bgs(screen, row, cols), do: for(x <- cols, do: Screen.get_cell(screen, x, row).bg)

  test "a character in a range gets the range's background under its syntax colour" do
    text = "x as number;"
    keyword = %Span{start_byte: 2, end_byte: 4, capture: "keyword"}
    hl = %{spans: [keyword], ranges: [{2, 11}]}
    screen = Paint.to_screen(Doc.new(text), hl, theme(), 20, 1)

    assert theme().palette.typescript == @ts
    assert bgs(screen, 0, 0..1) == [bg(), bg()]
    assert bgs(screen, 0, 2..10) == List.duplicate(@ts, 9)
    # `;` and past the end: the editor's background.
    assert bgs(screen, 0, 11..14) == List.duplicate(bg(), 4)
    # The keyword keeps its colour on the range's background.
    a = Screen.get_cell(screen, 2, 0)
    assert a.fg == Geex.Theme.style_for(theme(), "keyword").fg
  end

  test "a syntax style with a background of its own keeps it" do
    own = {:rgb, 1, 2, 3}

    theme = %{
      theme()
      | styles: Map.put(theme().styles, "keyword", %Style{fg: {:rgb, 9, 9, 9}, bg: own})
    }

    hl = %{spans: [%Span{start_byte: 0, end_byte: 2, capture: "keyword"}], ranges: [{0, 4}]}
    screen = Paint.to_screen(Doc.new("as T"), hl, theme, 10, 1)
    assert bgs(screen, 0, 0..3) == [own, own, @ts, @ts]
  end

  test "a line's leading indentation and the space past its end stay unmarked" do
    text = "interface A {\n  \tx: number;\n\n}"
    hl = %{spans: [], ranges: [{0, byte_size(text)}]}
    screen = Paint.to_screen(Doc.new(text), hl, theme(), 20, 4, 0, 0, 0, nil, 2)

    # Row 0: the text, then the editor's background past it.
    assert bgs(screen, 0, 0..12) == List.duplicate(@ts, 13)
    assert bgs(screen, 0, 13..19) == List.duplicate(bg(), 7)
    # Row 1: two spaces and a tab (two columns) unmarked, then the text.
    assert bgs(screen, 1, 0..3) == List.duplicate(bg(), 4)
    assert bgs(screen, 1, 4..13) == List.duplicate(@ts, 10)
    assert bgs(screen, 1, 14..19) == List.duplicate(bg(), 6)
    # An empty line inside the range: nothing to mark.
    assert bgs(screen, 2, 0..19) == List.duplicate(bg(), 20)
    assert bgs(screen, 3, 0..0) == [@ts]
  end

  test "nor is the code's own indentation marked in a quote, whose marks aren't in the range" do
    text = "> interface A {\n>     x: number;"
    hl = %{spans: [], ranges: [{2, 15}, {18, 32}]}
    screen = Paint.to_screen(Doc.new(text), hl, theme(), 20, 2)
    assert bgs(screen, 0, 0..14) == [bg(), bg()] ++ List.duplicate(@ts, 13)
    assert bgs(screen, 1, 0..15) == List.duplicate(bg(), 6) ++ List.duplicate(@ts, 10)
  end

  test "a grapheme partly in a range is marked whole (ts-verifier's N1 on fc24f1b)" do
    # The range starts inside the ZWJ family's bytes [1, 19): the cluster is tinted, `a` and `b`
    # are not.
    screen = Paint.to_screen(Doc.new("a👨‍👩‍👧b"), %{spans: [], ranges: [{5, 19}]}, theme(), 10, 1)
    assert bgs(screen, 0, 0..3) == [bg(), @ts, @ts, bg()]
  end

  test "a range ending inside a grapheme marks it whole (ts-verifier's P4c)" do
    # The range [0, 5) ends inside the ZWJ family's bytes [1, 19): `a` and the whole cluster are
    # tinted, `b` is not.
    screen = Paint.to_screen(Doc.new("a👨‍👩‍👧b"), %{spans: [], ranges: [{0, 5}]}, theme(), 10, 1)
    assert bgs(screen, 0, 0..3) == [@ts, @ts, @ts, bg()]
  end

  test "scrolled sideways, the indentation still on screen stays unmarked (N2 on fc24f1b)" do
    hl = %{spans: [], ranges: [{0, 15}]}
    screen = Paint.to_screen(Doc.new("    abc: number"), hl, theme(), 12, 1, 0, 0, 2, nil, 2)
    assert bgs(screen, 0, 0..11) == [bg(), bg()] ++ List.duplicate(@ts, 10)
  end

  test "a tab after the text is marked across its columns" do
    hl = %{spans: [], ranges: [{0, 4}]}
    screen = Paint.to_screen(Doc.new("a\tbc"), hl, theme(), 10, 1, 0, 0, 0, nil, 4)
    assert bgs(screen, 0, 0..4) == List.duplicate(@ts, 5)
  end

  test "search matches and the selection draw over a range" do
    text = "x as number;"
    hl = %{spans: [], ranges: [{2, 11}]}
    found = Search.matches(text, "num")
    sel = Selection.new({0, 9}) |> Selection.extend({0, 11})

    screen = Paint.to_screen(Doc.new(text), hl, theme(), 20, 1, 0, 0, 0, sel, 2, found)
    p = theme().palette

    assert bgs(screen, 0, 2..4) == List.duplicate(@ts, 3)
    assert bgs(screen, 0, 5..7) == List.duplicate(p.search, 3)
    assert bgs(screen, 0, 8..8) == [@ts]
    assert bgs(screen, 0, 9..10) == [p.selection, p.selection]
  end

  test "a palette with no TypeScript colour draws none" do
    theme = put_in(theme().palette.typescript, nil)
    screen = Paint.to_screen(Doc.new("as T"), %{spans: [], ranges: [{0, 4}]}, theme, 10, 1)
    assert bgs(screen, 0, 0..3) == List.duplicate(theme.palette.bg, 4)
  end

  test "given by a function of the bytes drawn, a range is drawn as it is given" do
    text = "type A = {\n  a: string;\n};\nconst x = 1;"
    range = {0, 26}

    fetch = fn drawn ->
      assert drawn == [{0, byte_size(text)}]
      %{spans: [], ranges: [range]}
    end

    by_fun = Paint.to_screen(Doc.new(text), fetch, theme(), 20, 4)
    whole = Paint.to_screen(Doc.new(text), %{spans: [], ranges: [range]}, theme(), 20, 4)

    assert by_fun == whole
    assert bgs(whole, 1, 0..1) == [bg(), bg()]
    assert bgs(whole, 1, 2..11) == List.duplicate(@ts, 10)
    assert bgs(whole, 3, 0..11) == List.duplicate(bg(), 12)
  end

  test "spans alone draw as before" do
    spans = [%Span{start_byte: 0, end_byte: 2, capture: "keyword"}]

    assert Paint.to_screen(Doc.new("as T"), spans, theme(), 10, 1) ==
             Paint.to_screen(Doc.new("as T"), %{spans: spans, ranges: []}, theme(), 10, 1)
  end

  test "on the cursor's line a range keeps its colour; the line's tint takes the rest" do
    text = "let n: number = 1;\nx;"
    hl = %{spans: [], ranges: [{5, 13}]}

    {screen, _cursor, _hscroll} =
      Geex.Loop.TextPane.paint(Doc.new(text), hl, theme(), {0, 0}, 30, 2, 0)

    gw = Geex.Loop.Viewport.gutter_width(2)
    tint = theme().palette.active_line_bg

    assert bgs(screen, 0, (gw + 0)..(gw + 4)) == List.duplicate(tint, 5)
    assert bgs(screen, 0, (gw + 5)..(gw + 12)) == List.duplicate(@ts, 8)
    assert bgs(screen, 0, (gw + 13)..(gw + 20)) == List.duplicate(tint, 8)
  end
end
