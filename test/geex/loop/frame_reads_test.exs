defmodule Geex.Loop.FrameReadsTest do
  # BUG-38: a frame reads the rows it draws from the buffer, not a snapshot of the whole file. The
  # gutter's agent marks and the status line's author come from the buffer's blame for those rows;
  # here they are checked where the frame draws them, scrolled far into a file, in one pane and in
  # both panes of a split. Through the loop's own handle_info/2, read back from `Geex.Renderer`;
  # uses the global Session and Renderer, so not async.
  use ExUnit.Case, async: false

  alias Geex.{Buffer, Loop, Screen, Session}

  setup do
    dir = Path.join(System.tmp_dir!(), "geex_frame_reads_#{Geex.Fixtures.uniq()}")
    File.mkdir_p!(dir)
    path = Path.join(dir, "long.txt")
    File.write!(path, Enum.map_join(0..1_999, "", &"line #{&1}\n"))
    Session.set_start(dir)

    on_exit(fn ->
      for %{pid: pid} <- Session.buffers(),
          do: DynamicSupervisor.terminate_child(Geex.BufferSupervisor, pid)

      Session.set_active_buffer(nil)
      File.rm_rf(dir)
    end)

    {:ok, pid} = Session.open_file(path)
    state = %{Loop.new_state(100, 24) | tree_shown: false, edits_shown: false}
    {:noreply, state} = Loop.handle_info({:geex_active_buffer, pid}, state)

    # An agent's edit far down the file (an MCP edit: `{:llm, model}` marks and names it).
    {:ok, cmd} = Geex.Commands.Insert.parse(%{line: 150, col: 0, text: "AGENT "})
    {:ok, _} = Buffer.dispatch(pid, Geex.Command.put_meta(cmd, Geex.Command.Meta.llm("m")))

    %{state: state, pid: pid}
  end

  defp key(state, event) do
    {:noreply, state} = Loop.handle_info({:geex_io, event}, state)
    state
  end

  # Repaint, and read the frame back.
  defp frame(state) do
    {:noreply, state} = Loop.handle_info(:repaint, state)
    %Screen{} = screen = Geex.Renderer.current()

    rows =
      for y <- 0..(screen.h - 1),
          do: Enum.map_join(0..(screen.w - 1), &Screen.get_cell(screen, &1, y).char)

    {state, screen, rows}
  end

  # The rows whose cell at column `x` is an agent's mark.
  defp marked_rows(screen, x),
    do: for(y <- 0..(screen.h - 2), Screen.get_cell(screen, x, y).char == "▌", do: y)

  test "scrolled to the agent's line, the mark is on its row and the status line names it",
       %{state: state} do
    Session.set_cursor({150, 0})
    {state, screen, rows} = frame(state)

    y = Enum.find_index(rows, &(&1 =~ "AGENT line 150"))
    assert y > 0, "line 150 is on the screen"
    assert marked_rows(screen, 0) == [y]
    assert List.last(rows) =~ "✎ llm/m"

    # Up out of the agent's line: its mark stays where its row is, the status line names no one.
    state = key(state, {:key, :up})
    {_state, screen, rows} = frame(state)
    assert marked_rows(screen, 0) == [Enum.find_index(rows, &(&1 =~ "AGENT line 150"))]
    refute List.last(rows) =~ "✎"
  end

  test "far from the agent's line, no row is marked", %{state: state} do
    Session.set_cursor({20, 0})
    {_state, screen, rows} = frame(state)
    refute Enum.any?(rows, &(&1 =~ "AGENT"))
    assert marked_rows(screen, 0) == []
    refute List.last(rows) =~ "✎"
  end

  test "split side by side, each pane marks the agent's row it draws", %{state: state} do
    Session.set_cursor({150, 0})
    state = key(state, {:alt, ?=})
    {_state, screen, rows} = frame(state)

    y = Enum.find_index(rows, &(&1 =~ ~r/AGENT line 150.*│.*AGENT line 150/))
    assert y, Enum.join(rows, "\n")

    # The right pane starts past the left one's scroll bar and the divider, both drawn `│` there.
    bar = Enum.find(0..(screen.w - 1), &(Screen.get_cell(screen, &1, y).char == "│"))
    right = Enum.find(bar..(screen.w - 1), &(Screen.get_cell(screen, &1, y).char != "│"))
    assert marked_rows(screen, 0) == [y]
    assert marked_rows(screen, right) == [y]
  end

  # Both panes' reads, the current one's through Session and the other's from the buffer itself:
  # measured 2026-12-11, a frame copies about 400 words into the loop, where one snapshot of this
  # file's buffer is about 15,000 (`Geex.Cost.words_received/3`).
  test "a split's frame copies into the loop the rows it draws, not the file", %{state: state} do
    Session.set_cursor({150, 0})
    state = key(state, {:alt, ?=})
    {state, _screen, _rows} = frame(state)
    {words, _} = Geex.Cost.words_received(self(), fn -> Loop.handle_info(:repaint, state) end)
    assert words < 4_000, "#{words} words copied into the loop for a frame (BUG-38)"
  end

  # ADR-0058 §5: an undo and a redo answered with a snapshot, every line, the blame and the history.
  test "an undo and a redo copy into the loop the text, not the file", %{state: state} do
    for event <- [{:alt, ?z}, {:alt, ?Z}] do
      {words, _} = Geex.Cost.words_received(self(), fn -> key(state, event) end)
      assert words < 4_000, "#{words} words copied into the loop for #{inspect(event)}"
    end

    assert_received {:geex_buffer_change, _, _, _}
  end
end
