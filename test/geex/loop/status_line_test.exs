defmodule Geex.Loop.StatusLineTest do
  use ExUnit.Case, async: true

  alias Geex.Loop.{Reads, State, StatusLine}
  alias Geex.{Minibuffer, Screen}

  describe "text/3 — fixed-width status line" do
    test "pads the label left and the position flush right" do
      bar = StatusLine.text("foo.ex", "12:4", 20)
      assert String.length(bar) == 20
      assert String.starts_with?(bar, " foo.ex")
      assert String.ends_with?(bar, "12:4 ")
    end

    test "an empty right segment still fills the width" do
      bar = StatusLine.text("[no buffer]", "", 20)
      assert String.length(bar) == 20
      assert String.starts_with?(bar, " [no buffer]")
    end

    test "over-long content runs past the width (the renderer clips it)" do
      # left + right already exceed 8 columns, so there is no padding and the string
      # runs long; the screen clips it at the edge rather than this truncating.
      bar = StatusLine.text("a-very-long-name.ex", "999:42", 8)
      assert String.length(bar) > 8
    end

    test "a too-long left segment still keeps a space before the position" do
      assert StatusLine.text("doc.txt  a long notice", "5:16", 20) =~ "notice 5:16"
    end
  end

  test "with no buffer there is still a line for a notice (BUG-56)" do
    state = %{State.new(44, 5) | notice: "still opening big.ex"}
    {screen, :hidden} = StatusLine.draw(Screen.new(44, 5), state, %Reads{active: nil}, :hidden)
    row = Enum.map_join(0..43, &Screen.get_cell(screen, &1, 4).char)
    assert String.trim(row) == "[no buffer]  still opening big.ex"
  end

  test "a notice as long as there is room for ends at the line's edge" do
    state = State.new(40, 5)
    tab = %{1 => %{tabs: [Geex.Loop.Panes.preview_tab(self(), 0)], at: 0}}
    preview = put_in(state.panes.panes, tab)
    view = %{path: "/p/a.md", dirty: false, behind: nil, text: "", cursor: {0, 0}, seq: 0}

    for {state, view, before} <- [
          {state, nil, "[no buffer]"},
          {state, view, "a.md"},
          {state, %{view | dirty: true}, "a.md [+]"},
          {preview, view, "a.md  preview"}
        ] do
      notice = String.duplicate("n", StatusLine.room(state, view))
      reads = %Reads{active: view, blame: fn _buffer, _from, _count -> [nil] end}
      state = %{state | notice: notice}
      {screen, _cursor} = StatusLine.draw(Screen.new(40, 5), state, reads, :hidden)
      row = Enum.map_join(0..39, &Screen.get_cell(screen, &1, 4).char)
      assert row == " #{before}  #{notice}"
    end
  end

  describe "the minibuffer, when what it holds is longer than the row (BUG-43)" do
    # The bottom row of a 20-column frame, and the cursor's column on it.
    defp minibuffer(mb, search \\ nil) do
      state = State.new(20, 5)
      state = %{state | minibuffer: mb, search: search || state.search}
      {screen, {x, 4}} = StatusLine.draw(Screen.new(20, 5), state, %Reads{}, :hidden)
      {Enum.map_join(0..19, &Screen.get_cell(screen, &1, 4).char), x, screen}
    end

    test "what fits is drawn from the prompt, the cursor after it" do
      assert {"geex:save as b.txt  ", 18, _} =
               minibuffer(Minibuffer.open(:command, "save as b.txt"))
    end

    test "the row follows the cursor: the end while typing, what is around it further back" do
      mb = Minibuffer.open(:command, "!echo one two three four five")
      assert {"two three four five ", 19, _} = minibuffer(mb)
      # In the middle of the row while there is text on both sides.
      assert {"!echo one two three ", 10, _} = minibuffer(Minibuffer.move_to(mb, 10))
      assert {"geex:!echo one two t", 5, _} = minibuffer(Minibuffer.move_to(mb, 0))
    end

    test "what a search says after its query shows too" do
      state = State.new(20, 5)
      mb = Minibuffer.open(:search, "a long query")
      assert {"long query   wrapped", 10, _} = minibuffer(mb, %{state.search | note: "wrapped"})
    end

    test "a question too long for the row ends on how to answer it" do
      mb = Minibuffer.ask(:confirm, "delete lib/a/long/path.ex? (y/n) ")
      assert {"ong/path.ex? (y/n)  ", 19, _} = minibuffer(mb)
    end

    test "a wide character cut by the left edge is blank, and the cursor stays in line" do
      assert {row, 19, screen} = minibuffer(Minibuffer.open(:command, String.duplicate("中", 12)))
      assert row == " " <> String.duplicate("中", 9) <> " "
      assert Screen.get_cell(screen, 1, 4).char == "中"
    end

    test "a pre-fill the first key replaces stays marked" do
      {_row, 19, screen} = minibuffer(Minibuffer.prefill(:command, "a-path-longer-than-the-row"))
      plain = Screen.get_cell(screen, 19, 4).attrs
      assert Enum.all?(0..18, &(Screen.get_cell(screen, &1, 4).attrs != plain))
    end
  end

  # A click there fast-forwards, so it may not reach past what it says.
  test "the mark that the file changed on disk is a click's where it is drawn, and only there" do
    state = State.new(60, 10)
    behind = "behind disk (Alt+D)"

    for path <- ["/p/a.ex", "/p/文档.txt"], dirty <- [true, false] do
      view = %{path: path, dirty: dirty, behind: %{}, text: "", cursor: {0, 0}, seq: 0}
      reads = %Reads{active: view, blame: fn _buffer, _from, _count -> [nil] end}
      {screen, _cursor} = StatusLine.draw(Screen.new(60, 10), state, reads, :hidden)

      columns = Enum.filter(0..59, &StatusLine.on_behind?(state, view, &1))
      assert Enum.map_join(columns, &Screen.get_cell(screen, &1, 9).char) == behind
      refute Enum.any?(0..59, &StatusLine.on_behind?(state, %{view | behind: nil}, &1))
    end
  end

  describe "author/2 — who last wrote the cursor's line (ADR-0032 step e)" do
    @agent {:agent,
            %{
              harness: "claude-code",
              session: "7ccbf3d1-9f0e-4a1b-8c2d-000000000000",
              turn: "d23f4e5a-0000",
              tool_use: "toolu_1"
            }}

    test "harness/session8 and the turn, only for agent-written lines" do
      blame = [nil, {@agent, 3}, {:external, 4}, {:human, nil}, {{:llm, "unknown"}, nil}]

      assert StatusLine.author(blame, 1) == "✎ claude-code/7ccbf3d1 · turn d23f…"
      assert StatusLine.author(blame, 4) == "✎ llm/unknown"
      for line <- [0, 2, 3, 99], do: assert(StatusLine.author(blame, line) == nil)
    end

    test "no turn, no turn segment" do
      {:agent, who} = @agent
      blame = [{{:agent, %{who | turn: nil}}, 1}]
      assert StatusLine.author(blame, 0) == "✎ claude-code/7ccbf3d1"
    end
  end
end
