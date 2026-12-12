defmodule Geex.Loop.TextPaneTest do
  use ExUnit.Case, async: true

  alias Geex.Screen
  alias Geex.Buffer.Doc
  alias Geex.Loop.{TextPane, Viewport}

  describe "paint/12 — screen + cursor (with the line-number gutter)" do
    setup do: %{theme: Geex.Fixtures.birds()}

    test "paints the text inset past the gutter and offsets the cursor", %{theme: theme} do
      # "def\nend": 2 lines → gutter_width 4, so text starts at column 4.
      {screen, cursor, _hscroll} =
        TextPane.paint(Doc.new("def\nend"), [], theme, {1, 2}, 20, 3, 0)

      assert %Screen{} = screen
      assert Viewport.gutter_width(2) == 4
      assert Screen.get_cell(screen, 4, 0).char == "d"
      assert Screen.get_cell(screen, 4, 1).char == "e"
      # after "en" on line 1 → x 2 within the line, + 4 gutter columns = {6, 1}
      assert cursor == {6, 1}
    end

    test "draws right-aligned 1-based line numbers in the gutter", %{theme: theme} do
      {screen, _cursor, _hscroll} =
        TextPane.paint(Doc.new("def\nend"), [], theme, {0, 0}, 20, 3, 0)

      # 4-col gutter "  1 " / "  2 " → the digit lands at column 2.
      assert Screen.get_cell(screen, 2, 0).char == "1"
      assert Screen.get_cell(screen, 2, 1).char == "2"
    end

    test "brightens the cursor's line number, dims the rest", %{theme: theme} do
      pal = theme.palette

      {screen, _cursor, _hscroll} =
        TextPane.paint(Doc.new("def\nend"), [], theme, {1, 0}, 20, 3, 0)

      assert Screen.get_cell(screen, 2, 1).fg == pal.active_line_number
      assert Screen.get_cell(screen, 2, 0).fg == pal.line_number
    end

    test "rows past end-of-file carry no number", %{theme: theme} do
      {screen, _cursor, _hscroll} = TextPane.paint(Doc.new("only"), [], theme, {0, 0}, 20, 3, 0)
      assert Screen.get_cell(screen, 2, 0).char == "1"
      assert Screen.get_cell(screen, 2, 1).char == " "
    end
  end

  describe "paint/12 — horizontal scroll" do
    setup do: %{theme: Geex.Fixtures.birds()}

    test "a line that fits leaves hscroll at 0", %{theme: theme} do
      {_screen, {cx, _cy}, hscroll} =
        TextPane.paint(Doc.new("abc"), [], theme, {0, 3}, 20, 3, 0, 0)

      assert hscroll == 0
      assert cx == 7
    end

    test "the cursor past the right edge scrolls the text left", %{theme: theme} do
      long = "abcdefghijklmnopqrst"
      # w 14, gutter 4 → text area 10 wide; cursor at column 15 is off the right.
      {screen, {cx, _cy}, hscroll} =
        TextPane.paint(Doc.new(long), [], theme, {0, 15}, 14, 3, 0, 0)

      assert hscroll > 0
      # cursor stays inside the text area [4, 14)
      assert cx >= 4 and cx < 14
      # the first text column is no longer "a" — the line scrolled left
      assert Screen.get_cell(screen, 4, 0).char != "a"
    end

    test "moving back to the line start snaps hscroll to 0", %{theme: theme} do
      long = "abcdefghijklmnopqrst"

      {_screen, {cx, _cy}, hscroll} =
        TextPane.paint(Doc.new(long), [], theme, {0, 1}, 14, 3, 0, 10)

      assert hscroll == 0
      assert cx == 5
    end
  end

  describe "paint/12 — current-line highlight" do
    setup do: %{theme: Geex.Fixtures.birds()}

    test "tints the cursor's whole row (gutter + text) with active_line_bg", %{theme: theme} do
      pal = theme.palette

      {screen, _cursor, _hscroll} =
        TextPane.paint(Doc.new("ab\ncd\nef"), [], theme, {1, 0}, 20, 3, 0)

      # cursor on line 1 → its gutter cell and text cell carry the active-line background...
      assert Screen.get_cell(screen, 0, 1).bg == pal.active_line_bg
      assert Screen.get_cell(screen, 4, 1).bg == pal.active_line_bg
      # ...while another row keeps the plain editor background.
      assert Screen.get_cell(screen, 4, 0).bg == pal.bg
    end
  end

  describe "agent_marks/5 — the gutter's mark on an agent's lines (ADR-0032 step e)" do
    @agent {:agent,
            %{
              harness: "claude-code",
              session: "7ccbf3d1-9f0e-4a1b-8c2d-000000000000",
              turn: "d23f4e5a-0000",
              tool_use: "toolu_1"
            }}

    test "▌ in the gutter's margin on agent rows only, bg kept" do
      theme = Geex.Fixtures.birds()
      text = "alpha\nBETA-sed\nGAMMA-agent\ndelta"
      blame = [nil, {:external, 1}, {@agent, 2}, nil]
      {screen, _cursor, _h} = TextPane.paint(Doc.new(text), [], theme, {2, 0}, 30, 4, 0)

      marked = TextPane.agent_marks(screen, blame, 0, 4, theme)

      assert Screen.get_cell(marked, 0, 2).char == "▌"
      assert Screen.get_cell(marked, 0, 2).fg == Geex.Theme.agent_colour(theme, @agent)
      # the cursor row's tint survives under the mark
      assert Screen.get_cell(marked, 0, 2).bg == Screen.get_cell(screen, 0, 2).bg

      for row <- [0, 1, 3],
          do: assert(Screen.get_cell(marked, 0, row) == Screen.get_cell(screen, 0, row))
    end

    # 2026-11-13: each agent session its own colour, the same every frame; an MCP edit has
    # one too; :external and :human lines get no mark (invariant 6: nothing inferred).
    test "two sessions in their own colours, from the theme's" do
      theme = Geex.Fixtures.birds()
      {:agent, who} = @agent
      [one, two] = find_two_sessions(theme, who)
      blame = [{one, 1}, {two, 2}, {{:llm, "claude"}, nil}, {:external, 3}, {:human, nil}]

      {screen, _cursor, _h} =
        TextPane.paint(Doc.new("a\nb\nc\nd\ne"), [], theme, {4, 0}, 20, 5, 0)

      marked = TextPane.agent_marks(screen, blame, 0, 5, theme)
      colours = Geex.Theme.agent_colours(theme)

      assert Screen.get_cell(marked, 0, 0).fg == Geex.Theme.agent_colour(theme, one)
      assert Screen.get_cell(marked, 0, 1).fg == Geex.Theme.agent_colour(theme, two)
      assert Screen.get_cell(marked, 0, 0).fg != Screen.get_cell(marked, 0, 1).fg
      assert Screen.get_cell(marked, 0, 2).fg in colours

      for row <- [3, 4],
          do: assert(Screen.get_cell(marked, 0, row) == Screen.get_cell(screen, 0, row))

      assert TextPane.agent_marks(screen, blame, 0, 5, theme) == marked
    end

    test "the theme's agent colours: none is its fg or bg; the terminal theme's are ANSI" do
      birds = Geex.Fixtures.birds()
      colours = Geex.Theme.agent_colours(birds)
      assert length(colours) >= 3
      assert colours == Enum.uniq(colours)
      refute Enum.any?(colours, &(&1 in [birds.palette.fg, birds.palette.bg]))

      assert Enum.all?(
               Geex.Theme.agent_colours(Geex.Theme.default()),
               &match?({:ansi, n} when n in 0..15, &1)
             )
    end

    test "follows the scroll; rows past the blame are untouched" do
      theme = Geex.Fixtures.birds()
      blame = [nil, nil, {@agent, 2}]
      {screen, _cursor, _h} = TextPane.paint(Doc.new("a\nb\nc"), [], theme, {2, 0}, 20, 4, 2)

      marked = TextPane.agent_marks(screen, blame, 2, 4, theme)
      assert Screen.get_cell(marked, 0, 0).char == "▌"
      assert Screen.get_cell(marked, 0, 1) == Screen.get_cell(screen, 0, 1)
    end
  end

  # Two sessions whose colours differ (two random ids can share one of the theme's few).
  defp find_two_sessions(theme, who) do
    one = {:agent, %{who | session: "session-0"}}

    two =
      Enum.find_value(1..50, fn i ->
        two = {:agent, %{who | session: "session-#{i}"}}
        if Geex.Theme.agent_colour(theme, two) != Geex.Theme.agent_colour(theme, one), do: two
      end)

    [one, two]
  end
end
