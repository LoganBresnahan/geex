defmodule Geex.Loop.FrameCostTest do
  # The regression guard for ADR-0035's frame rule: a frame costs what the screen shows, not what
  # the file holds. A big highlighted file is painted through the loop's own handle_info/2 from
  # its middle, and a repaint, a Down and a typed character are each counted in reductions, the
  # BEAM's count of work, which reads the same on a busy machine (ADR-0057). The 150 ms clock
  # bounds this replaces tripped whenever the machine was slow (BUG-32), and two of the
  # regressions below never reached them. Three counts, the least of five runs each (a run can
  # take in the highlighter's work for the run before):
  #
  # - the loop's own work, in this process;
  # - for a repaint and a Down, the highlighter's look-up, in its process: the frame waits for it;
  # - for a typed character, what its frame waits for in the highlighter and the buffer. That
  #   grows with the file today (BUG-35), so its bound only keeps it from growing unseen.
  #
  # Uses the global Session and Renderer, so not async.
  use ExUnit.Case, async: false

  alias Geex.{Loop, Screen, Session}
  alias Geex.Highlight.Reactor

  # The highlighter's look-up for the rows shown, measured 2026-12-11: about 1,000 reductions
  # on the TypeScript file below, 1,800 on the Elixir one. Taking every span instead costs about
  # 280,000 and 440,000; the TypeScript file's long declaration widening every look-up (its
  # ranges indexed with the spans), about 90,000.
  @look_up_bound 20_000

  setup do
    dir = Path.join(System.tmp_dir!(), "geex_frame_cost_#{Geex.Fixtures.uniq()}")
    File.mkdir_p!(dir)
    path = Path.join(dir, "big.ex")
    File.write!(path, big_elixir())
    Session.set_start(dir)

    on_exit(fn ->
      for %{pid: pid} <- Session.buffers(),
          do: DynamicSupervisor.terminate_child(Geex.BufferSupervisor, pid)

      Session.set_active_buffer(nil)
      File.rm_rf(dir)
    end)

    %{path: path}
  end

  # loop.ex, copied until it fills 900 KB and cut at the last line end before that: a real file
  # whose size stays put as loop.ex grows, so the bounds below keep their meaning.
  defp big_elixir do
    loop = File.read!("lib/geex/loop.ex")
    text = String.duplicate(loop, div(900_000, byte_size(loop)) + 1)
    {last_newline, 1} = text |> binary_part(0, 900_000) |> :binary.matches("\n") |> List.last()
    binary_part(text, 0, last_newline + 1)
  end

  defp io(state, event) do
    {:noreply, state} = Loop.handle_info({:geex_io, event}, state)
    state
  end

  defp repaint(state) do
    {:noreply, state} = Loop.handle_info(:repaint, state)
    state
  end

  # A repaint, a Down and a typed character, each counted. `loop_bound` bounds the loop's own
  # work; `typing_bound` what a typed character's frame waits for in the highlighter and the
  # buffer.
  defp check(name, state, reactor, buffer, loop_bound, typing_bound) do
    for {label, f} <- [
          repaint: fn -> repaint(state) end,
          down: fn -> state |> io({:key, :down}) |> repaint() end,
          typing: fn -> state |> io({:char, "x"}) |> repaint() end
        ] do
      [loop, highlighter, buf] = least_of_five(f, [reactor, buffer])

      assert loop < loop_bound,
             "#{name} #{label}: the loop's work, #{loop} reductions (bound #{loop_bound})"

      if label == :typing do
        assert highlighter + buf < typing_bound,
               "#{name} typing: the highlighter's #{highlighter} + the buffer's #{buf} " <>
                 "reductions (bound #{typing_bound}, BUG-35)"
      else
        assert highlighter < @look_up_bound,
               "#{name} #{label}: the highlighter's look-up, #{highlighter} reductions " <>
                 "(bound #{@look_up_bound})"
      end
    end
  end

  # `[this process, others…]`: the least each one's count came to over five runs of `f`.
  defp least_of_five(f, others) do
    for(_ <- 1..5, do: Geex.Cost.reductions(f, others))
    |> Enum.map(fn {mine, theirs, _} -> [mine | theirs] end)
    |> Enum.zip_with(&Enum.min/1)
  end

  # Measured 2026-12-11 on this file (900 KB, 23,456 lines, 176,000 spans): the loop's own work
  # about 1.2 M reductions a frame, two thirds of it bookkeeping over the file's lines, which
  # ADR-0035 left (`Loop.max_line_width/2` alone, 0.7 M, lists and sorts every line's length).
  # Taking every span from the highlighter instead of the screen's costs about 4.8 M, and walking
  # every grapheme of the file about 13.6 M. (Measuring every line's width, about 2.4 M, is too
  # close to tell apart.) A typed character's frame waits for about 4.3 M in the highlighter and
  # the buffer (BUG-35).
  test "a key and its frame on a big highlighted file cost the screen, not the file",
       %{path: path} do
    {:ok, pid} = Session.open_file(path)
    reactor = start_supervised!({Reactor, buffer: pid, language: "elixir"})
    {:ok, %{spans: spans}} = Reactor.await(reactor, 0, 30_000)
    assert length(spans) > 50_000, "#{length(spans)} spans"

    lines = length(:binary.matches(File.read!(path), "\n"))
    Session.set_cursor({div(lines, 2), 0})
    state = %{Loop.new_state(120, 40) | tree_shown: false, edits_shown: false}
    {:noreply, state} = Loop.handle_info({:geex_active_buffer, pid}, state)
    assert state.watched[pid].reactor == reactor
    state = repaint(state)
    assert {:ok, %{cursor: {line, 0}}} = Session.snapshot()
    assert line > 5_000

    # The window is the right one: the rows shown mid-file are highlighted.
    screen = Geex.Renderer.current()

    fgs =
      for y <- 0..(screen.h - 1),
          x <- 0..(screen.w - 1),
          cell = Screen.get_cell(screen, x, y),
          cell.char != " ",
          into: MapSet.new(),
          do: cell.fg

    assert MapSet.size(fgs) > 3

    check("Elixir", state, reactor, pid, 3_000_000, 12_000_000)
  end

  # ADR-0056: a TypeScript file whose one declaration runs through the screen and far past it.
  # Its range is drawn, and the frame still costs the screen: the ranges are indexed apart from
  # the spans, so the long range doesn't widen the spans' look-up (`@look_up_bound`).
  #
  # Measured 2026-12-11 on this file (444 KB, 108,000 spans): the loop's own work about 0.74 M
  # reductions a frame; taking every span from the highlighter instead, about 3.1 M, and walking
  # every grapheme, about 6.7 M. A typed character's frame waits for about 2.6 M in the
  # highlighter and the buffer (BUG-35).
  test "a big TypeScript file inside a long declaration costs the screen, not the file" do
    dir = Path.join(System.tmp_dir!(), "geex_frame_cost_ts_#{Geex.Fixtures.uniq()}")
    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf(dir) end)
    path = Path.join(dir, "big.ts")

    body = Enum.map_join(1..8_000, "", &"  interface I#{&1} { a: number; b?: string }\n")
    plain = Enum.map_join(1..2_000, "", &"function f#{&1}(a: number, b) { return a + b; }\n")
    File.write!(path, "declare namespace Big {\n" <> body <> "}\n" <> plain)

    {:ok, pid} = Session.open_file(path)
    reactor = start_supervised!({Reactor, buffer: pid, language: "typescript"}, id: :ts_reactor)
    {:ok, %{ranges: [{0, long} | _]}} = Reactor.await(reactor, 0, 30_000)
    assert long > 300_000

    Session.set_cursor({4_000, 0})
    # A theme with a TypeScript colour (the terminal's has none without its background).
    state = %{
      Loop.new_state(120, 40)
      | tree_shown: false,
        edits_shown: false,
        theme: Geex.Fixtures.birds()
    }

    {:noreply, state} = Loop.handle_info({:geex_active_buffer, pid}, state)
    state = repaint(state)

    # The rows shown, inside the declaration, are on its background past their indentation.
    screen = Geex.Renderer.current()
    ts = state.theme.palette.typescript
    assert ts == {:rgb, 0x36, 0x36, 0x42}
    assert Enum.any?(0..(screen.w - 1), &(Screen.get_cell(screen, &1, 5).bg == ts))

    check("TypeScript", state, reactor, pid, 2_000_000, 7_000_000)
  end
end
