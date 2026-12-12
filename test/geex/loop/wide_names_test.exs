defmodule Geex.Loop.WideNamesTest do
  # BUG-42: a file's name is cut and padded by the columns it draws in, not by its characters, so
  # one in Chinese stays in its pane. Through the loop's own handle_info/2, read back from
  # `Geex.Renderer`; uses the global Session and Renderer, so not async.
  use ExUnit.Case, async: false

  alias Geex.{Loop, Screen, Session, Width}

  @long String.duplicate("漢字", 20) <> ".md"
  @short "漢字.md"

  setup do
    dir = Path.join(System.tmp_dir!(), "geex_wide_#{Geex.Fixtures.uniq()}")
    File.mkdir_p!(Path.join(dir, "lib"))
    File.write!(Path.join(dir, "a.txt"), Enum.map_join(1..30, "", &"line #{&1}\n"))
    for f <- [@long, "lib/" <> @short, "lib/b.ex"], do: File.write!(Path.join(dir, f), "x\n")
    Session.set_start(dir)
    {:ok, pid} = Session.open_file(Path.join(dir, "a.txt"))
    {:noreply, state} = Loop.handle_info({:geex_active_buffer, pid}, Loop.new_state(120, 30))

    on_exit(fn ->
      for %{pid: pid} <- Session.buffers(),
          do: DynamicSupervisor.terminate_child(Geex.BufferSupervisor, pid)

      Session.set_active_buffer(nil)
      File.rm_rf(dir)
    end)

    %{dir: dir, state: %{state | edits_shown: false}}
  end

  defp key(state, event) do
    {:noreply, state} = Loop.handle_info({:geex_io, event}, state)
    state
  end

  # The files read and shown in the tree.
  defp tree(state) do
    {state, _screen} = frame(state)
    assert_receive {:geex_tree, _pid, _answer} = msg, 5_000
    {:noreply, state} = Loop.handle_info(msg, state)
    state
  end

  # A frame, in which no wide glyph may be cut in half: the terminal would draw over its neighbour.
  defp frame(state) do
    {:noreply, state} = Loop.handle_info(:repaint, state)
    %Screen{} = screen = Geex.Renderer.current()

    for y <- 0..(screen.h - 1), x <- 0..(screen.w - 1), Width.cells(char(screen, x, y)) == 2 do
      assert char(screen, x + 1, y) == "", "a wide glyph cut in half at #{x},#{y}"
    end

    {state, screen}
  end

  defp char(screen, x, y), do: Screen.get_cell(screen, x, y).char
  defp row(screen, y), do: Enum.map_join(0..(screen.w - 1), &char(screen, &1, y))

  # The column `text` (narrow characters) starts at on row `y`.
  defp column(screen, y, text) do
    size = String.length(text)
    at? = fn x -> Enum.map_join(x..(x + size - 1), &char(screen, &1, y)) == text end
    Enum.find(0..(screen.w - size), at?)
  end

  test "in the tree, a wide name stops at the tree's edge", %{state: state} do
    {_state, screen} = state |> tree() |> frame()
    edge = column(screen, 0, "│")

    y = Enum.find(1..28, &(row(screen, &1) =~ "漢字漢字"))
    assert row(screen, y) =~ ~r/[漢字] ?│ +#{y} line #{y}\b/
    for y <- 0..28, do: assert(char(screen, edge, y) in ["│", "⣿"])
  end

  test "on a tab too wide for its bar, it is cut before the split's divider",
       %{state: state, dir: dir} do
    {:ok, pid} = Session.open_file(Path.join(dir, @long))
    {:noreply, state} = Loop.handle_info({:geex_active_buffer, pid}, %{state | tree_shown: false})
    {_state, screen} = state |> key({:alt, ?=}) |> frame()
    assert row(screen, 0) =~ ~r/漢字.* × ?│.*漢字/
  end

  test "in the finder, the folder starts at one column whatever the name", %{state: state} do
    state = state |> tree() |> key({:alt, ?f}) |> key({:char, "l"}) |> key({:char, "i"})
    assert_receive {:geex_matches, _pid, _answer} = msg, 5_000
    {:noreply, state} = Loop.handle_info(msg, state)
    {_state, screen} = frame(state)

    [wide, narrow] =
      for name <- ["漢字.md", "b.ex"],
          y = Enum.find(0..28, &(row(screen, &1) =~ ~r/^#{name} +lib +$/)),
          do: column(screen, y, "lib")

    assert wide == narrow
  end
end
