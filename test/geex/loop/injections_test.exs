defmodule Geex.Loop.InjectionsTest do
  # The languages inside a file as the loop draws them (ADR-0059): a Markdown file open with its
  # highlighter, painted through handle_info/2, with a grammar installed while it is open. Uses
  # the global Session and Renderer and moves an installed grammar aside, so not async.
  use ExUnit.Case, async: false

  alias Geex.{Installed, Loop, Renderer, Screen, Session}
  alias Geex.Highlight.{Grammars, Reactor}

  setup do
    dir = Path.join(System.tmp_dir!(), "geex_injections_#{Geex.Fixtures.uniq()}")
    File.mkdir_p!(dir)
    Session.set_start(dir)
    json = Installed.dir(:grammar, "json")

    on_exit(fn ->
      for %{pid: pid} <- Session.buffers(),
          do: DynamicSupervisor.terminate_child(Geex.BufferSupervisor, pid)

      Session.set_active_buffer(nil)
      File.rm_rf(dir)
      restore(json)
    end)

    path = Path.join(dir, "a.md")
    File.write!(path, "# Title\n\n```json\n[1]\n```\n\n```elixir\ndef f, do: :a\n```\n")
    %{path: path, json: json}
  end

  defp aside(dir) do
    File.rename!(dir, dir <> ".aside")
    Grammars.forget("json")
    Installed.refresh()
  end

  defp restore(dir) do
    if File.exists?(dir <> ".aside"), do: File.rename!(dir <> ".aside", dir)
    Installed.refresh()
  end

  defp open(path) do
    {:ok, pid} = Session.open_file(path)
    reactor = start_supervised!({Reactor, buffer: pid, language: "markdown"})
    {:ok, _} = Reactor.await(reactor, 0)
    Session.set_cursor({0, 0})
    state = Loop.new_state(60, 16)
    state = %{state | tree_shown: false, edits_shown: false, theme: Geex.Fixtures.birds()}
    {:noreply, state} = Loop.handle_info({:geex_active_buffer, pid}, state)
    {pid, state}
  end

  defp repaint(state) do
    {:noreply, _state} = Loop.handle_info(:repaint, state)
    Renderer.current()
  end

  # The colour `text` is drawn in, wherever it is on the screen.
  defp colour(screen, text) do
    Enum.find_value(0..(screen.h - 1), fn y ->
      row = Enum.map_join(0..(screen.w - 1), &Screen.get_cell(screen, &1, y).char)

      case :binary.match(row, text) do
        {x, _} -> Screen.get_cell(screen, x, y).fg
        :nomatch -> nil
      end
    end)
  end

  defp fg(capture), do: Geex.Theme.style_for(Geex.Fixtures.birds(), capture).fg

  test "code is drawn in its language's colours, and one installed later from then on",
       %{path: path, json: json} do
    aside(json)
    {pid, state} = open(path)

    # The Elixir is there at the first paint, or as soon as it is read.
    drawn = fn text, capture ->
      Geex.Wait.until(fn -> colour(repaint(state), text) == fg(capture) end, "#{text} is plain")
    end

    drawn.("def f", "keyword")
    assert colour(repaint(state), "1]") not in [nil, fg("number")]

    restore(json)
    {:noreply, state} = Loop.handle_info({:geex_installed, :grammar, "json"}, state)
    # The highlighter has read the file again, and says so: the loop draws it.
    assert_receive {:geex_highlights, ^pid, 0}
    {:noreply, _state} = Loop.handle_info({:geex_highlights, pid, 0}, state)
    drawn.("1]", "number")
    drawn.("def f", "keyword")
  end

  # The highlighter keeps the languages inside around what the last two frames showed. Were each
  # pane a frame to it, a third pane on the file would push out the first one's, at every repaint.
  test "the panes that show one file ask for it as one frame", %{path: path} do
    {pid, state} = open(path)
    {:ok, reactor} = Reactor.for_buffer(pid)

    state =
      for event <- [{:resize, 30, 150}, {:alt, ?=}, {:alt, ?=}], reduce: state do
        state ->
          {:noreply, state} = Loop.handle_info({:geex_io, event}, state)
          state
      end

    assert length(Geex.Loop.Panes.ids(state.panes)) == 3
    repaint(state)
    assert [{frame, [_, _, _] = asked}] = :sys.get_state(reactor).frames
    repaint(state)
    assert [{next, ^asked}, {^frame, ^asked}] = :sys.get_state(reactor).frames
    assert next != frame
  end
end
