defmodule Geex.Loop.StatusLineTest do
  use ExUnit.Case, async: true

  alias Geex.Loop.{Reads, State, StatusLine}
  alias Geex.Screen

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
