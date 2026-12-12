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
  # - the highlighter's work, in its process: the frame waits for it. For a repaint and a Down
  #   that is a look-up; for a typed character, the look-up shifted through the edits since the
  #   last pass (BUG-35);
  # - for a typed character, the buffer's work: walks to the row it edits and reads, and a join
  #   of the text once per change, but no walk of every line for the edit (BUG-39).
  #
  # And the words the messages the loop receives copy into it, and for a typed character those the
  # highlighter receives: a copy is work no reduction counts.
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

  # A typed character's work in the highlighter, measured 2026-12-11 with BUG-35 fixed: about
  # 14,000 reductions on the Elixir file below and 5,300 on the TypeScript one with one edit made
  # since the last pass, and about 4,400 and 2,400 more for each further edit (a pass over the
  # Elixir file takes about half a second). Before the fix it shifted every span (1.4 M on the
  # Elixir file) and indexed them all again (2.5 M).
  @typing_bound 60_000

  # And the words its messages copy into the highlighter: about 50, a pass's result aside (it
  # lands when the pass ends, not for the key). A full snapshot of the Elixir file's buffer, which
  # the highlighter took for each pass before BUG-35's fix, is about 230,000.
  @typing_words_bound 1_000

  # The words a frame's messages copy into the loop, measured 2026-12-11 with BUG-38 fixed: about
  # 6,100 for a repaint and 6,900 for a typed character on the Elixir file below, nearly all of
  # them the highlighter's spans for the rows shown. Before the fix the loop took the buffer's
  # whole snapshot through Session for each frame and each key, and as a dispatch's answer: about
  # 230,000 words each, 690,000 for a typed character.
  @frame_words_bound 20_000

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

  # A repaint, a Down and a typed character, each counted. `frame_bound` bounds the loop's own work
  # for the first two, whose text is the last frame's, and `typing_bound` for the third, which
  # measures its text once (BUG-40). `buffer_bound` bounds a typed character's work in the buffer
  # (BUG-39): set where one more walk of every line for each edit, like the ones BUG-39 took out,
  # trips it.
  defp check(name, state, reactor, buffer, {frame_bound, typing_bound}, buffer_bound) do
    for {label, loop_bound, f} <- [
          {:repaint, frame_bound, fn -> repaint(state) end},
          {:down, frame_bound, fn -> state |> io({:key, :down}) |> repaint() end},
          {:typing, typing_bound, fn -> state |> io({:char, "x"}) |> repaint() end}
        ] do
      [loop, highlighter, buf] = least_of_five(f, [reactor, buffer])

      assert loop < loop_bound,
             "#{name} #{label}: the loop's work, #{loop} reductions (bound #{loop_bound})"

      loop_words = words_received(self(), f)

      assert loop_words < @frame_words_bound,
             "#{name} #{label}: #{loop_words} words copied into the loop " <>
               "(bound #{@frame_words_bound}, BUG-38)"

      if label == :typing do
        assert highlighter < @typing_bound,
               "#{name} typing: the highlighter's work, #{highlighter} reductions " <>
                 "(bound #{@typing_bound}, BUG-35)"

        assert buf < buffer_bound,
               "#{name} typing: the buffer's work, #{buf} reductions " <>
                 "(bound #{buffer_bound}, BUG-39)"

        # Once the highlighter has caught up, so the character starts a pass.
        {seq, _text} = Geex.Buffer.seq_text(buffer)
        {:ok, _} = Reactor.await(reactor, seq, 30_000)
        words = words_received(reactor, f)

        assert words < @typing_words_bound,
               "#{name} typing: #{words} words copied into the highlighter " <>
                 "(bound #{@typing_words_bound}, BUG-35)"
      else
        assert highlighter < @look_up_bound,
               "#{name} #{label}: the highlighter's look-up, #{highlighter} reductions " <>
                 "(bound #{@look_up_bound})"
      end
    end
  end

  # The words the messages `pid` receives while `f` runs copy into it (`Geex.Cost`), a highlight
  # pass's result aside: it lands when the pass ends, not for the key.
  defp words_received(pid, f) do
    {words, _} = Geex.Cost.words_received(pid, f, &match?({:pass_result, _, _, _}, &1))
    words
  end

  # `[this process, others…]`: the least each one's count came to over five runs of `f`.
  defp least_of_five(f, others) do
    for(_ <- 1..5, do: Geex.Cost.reductions(f, others))
    |> Enum.map(fn {mine, theirs, _} -> [mine | theirs] end)
    |> Enum.zip_with(&Enum.min/1)
  end

  # Measured 2026-12-11 on this file (900 KB, 23,400 lines, 176,000 spans): the loop's own work
  # about 385,000 reductions for a repaint, 425,000 for a Down and 620,000 for a typed character,
  # 200,000 of that one measure of the text (`Geex.Loop.Extent`). Measuring it for every frame, as
  # before BUG-40's fix and sorting every line by its length besides, made a repaint about 1.1 M.
  # Taking every span from the highlighter instead of the screen's costs about 3.6 M more, and
  # walking every grapheme of the file about 12 M. A typed character's frame waited for about 4.3 M
  # in the highlighter and the buffer before BUG-35's fix; now the highlighter's is about 14,000.
  # The buffer's was about 350,000 before BUG-39's fix, its walks of every line for each edit
  # 40,000 to 70,000 apiece, and is about 128,000 now.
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

    check("Elixir", state, reactor, pid, {550_000, 780_000}, 160_000)
  end

  # ADR-0056: a TypeScript file whose one declaration runs through the screen and far past it.
  # Its range is drawn, and the frame still costs the screen: the ranges are indexed apart from
  # the spans, so the long range doesn't widen the spans' look-up (`@look_up_bound`).
  #
  # Measured 2026-12-11 on this file (444 KB, 10,000 lines, 108,000 spans): the loop's own work
  # about 0.55 M reductions a frame and 0.64 M for a typed character; taking every span from the
  # highlighter instead, about 2.4 M more, and walking every grapheme, about 6 M. A typed character's frame waited for about 2.6 M in the
  # highlighter and the buffer before BUG-35's fix; now the highlighter's is about 5,300. The
  # buffer's was about 137,000 before BUG-39's fix, its walks of every line 20,000 to 30,000
  # apiece, and is about 48,000 now.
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

    check("TypeScript", state, reactor, pid, {700_000, 800_000}, 62_000)
  end
end
