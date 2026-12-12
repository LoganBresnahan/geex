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
  # - the highlighter's work, in its process: the frame waits for it. It is a look-up, the spans
  #   found moved by the edits since the last pass (BUG-35), however many there are (BUG-45);
  # - for a typed character, the buffer's work: the piece of the text it edits, and the pieces
  #   joined once per change, but no walk of every line (BUG-39, ADR-0058).
  #
  # And the words the messages the loop receives copy into it, and for a typed character those the
  # highlighter receives: a copy is work no reduction counts. Last, what the highlighter keeps on
  # its heap: a frame that asks while it collects its garbage waits until it has walked that.
  #
  # Uses the global Session and Renderer, so not async.
  use ExUnit.Case, async: false

  alias Geex.{Loop, Screen, Session}
  alias Geex.Highlight.Reactor

  # The highlighter's work for a repaint, a Down or a typed character, measured 2026-12-12: 5,000
  # to 6,300 reductions on both files below. Taking every span instead costs 1.8 M on the
  # TypeScript file and 3.0 M on the Elixir one; a look-up from the file's first span, as the
  # TypeScript file's long declaration would make it were its ranges indexed with the spans, 41,000
  # and 97,000. For a key held down, the same a character. Past 32 characters since the last pass
  # each moved every span before BUG-45's fix: 0.3 M and 1.5 M a character.
  @highlighter_bound 20_000

  # The words its messages copy into the highlighter for a typed character and the pass it
  # starts: about 200, the pass's spans being a binary. As terms they were 1.8 M and 3.1 M
  # (BUG-45); the snapshot of the whole buffer it took to start each pass, before BUG-35's fix,
  # about 230,000.
  @highlighter_words_bound 1_000

  # The words of its heap once that pass is in: 11,000 to 18,000, most of it room to work in. With
  # the spans there as terms, 3 M and 15 M, which each collection walked (BUG-45).
  @highlighter_heap_bound 100_000

  # The words a frame's messages copy into the loop, measured 2026-12-12: about 11,000 for a
  # repaint and 21,000 for a typed character on the Elixir file below. About 6,000 of them are the
  # highlighter's spans for the rows shown, and each view of the text is 5,000, its pieces
  # (ADR-0058; their bytes are shared): one for a frame, one for the key before it, one the edit
  # answers with. Before BUG-38's fix each of those was the buffer's whole snapshot, about 230,000
  # words, 690,000 for a typed character.
  @frame_words_bound 40_000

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

  # A repaint, a Down and a typed character, each counted. `loop_bound` bounds the loop's own work,
  # and `buffer_bound` a typed character's work in the buffer (BUG-39): set where one walk of every
  # line trips it. In the loop's, `size_cost_test.exs` finds one.
  defp check(name, state, reactor, buffer, loop_bound, buffer_bound) do
    for {label, f} <- [
          {:repaint, fn -> repaint(state) end},
          {:down, fn -> state |> io({:key, :down}) |> repaint() end},
          {:typing, fn -> state |> io({:char, "x"}) |> repaint() end}
        ] do
      [loop, highlighter, buf] = least_of_five(f, [reactor, buffer])

      assert loop < loop_bound,
             "#{name} #{label}: the loop's work, #{loop} reductions (bound #{loop_bound})"

      loop_words = words_received(self(), f)

      assert loop_words < @frame_words_bound,
             "#{name} #{label}: #{loop_words} words copied into the loop " <>
               "(bound #{@frame_words_bound}, BUG-38)"

      assert highlighter < @highlighter_bound,
             "#{name} #{label}: the highlighter's work, #{highlighter} reductions " <>
               "(bound #{@highlighter_bound}, BUG-35)"

      if label == :typing do
        assert buf < buffer_bound,
               "#{name} typing: the buffer's work, #{buf} reductions " <>
                 "(bound #{buffer_bound}, BUG-39)"

        # A key held down, so that many edits come while one pass runs.
        {_, [held], _} = Geex.Cost.reductions(fn -> for _ <- 1..100, do: f.() end, [reactor])

        assert held < 100 * @highlighter_bound,
               "#{name} a key held: the highlighter's work, #{held} reductions for 100 characters " <>
                 "(bound #{100 * @highlighter_bound}, BUG-45)"

        # Once the highlighter has caught up, so the character starts a pass, and to its end.
        caught_up(buffer)

        words =
          words_received(reactor, fn ->
            f.()
            caught_up(buffer)
          end)

        assert words < @highlighter_words_bound,
               "#{name} typing: #{words} words copied into the highlighter " <>
                 "(bound #{@highlighter_words_bound}, BUG-35, BUG-45)"

        {:total_heap_size, heap} = Process.info(reactor, :total_heap_size)

        assert heap < @highlighter_heap_bound,
               "#{name}: #{heap} words on the highlighter's heap " <>
                 "(bound #{@highlighter_heap_bound}, BUG-45)"
      end
    end
  end

  # Wait until a pass over the buffer's text as it is has landed. This process is the loop, so the
  # highlighter tells it, where asking (`Reactor.await/3`) would add to what is counted.
  defp caught_up(buffer) do
    {seq, _text} = Geex.Buffer.seq_text(buffer)
    assert_receive {:geex_highlights, ^buffer, ^seq}, 30_000
  end

  # The words the messages `pid` receives while `f` runs copy into it (`Geex.Cost`).
  defp words_received(pid, f) do
    {words, _} = Geex.Cost.words_received(pid, f)
    words
  end

  # `[this process, others…]`: the least each one's count came to over five runs of `f`.
  defp least_of_five(f, others) do
    for(_ <- 1..5, do: Geex.Cost.reductions(f, others))
    |> Enum.map(fn {mine, theirs, _} -> [mine | theirs] end)
    |> Enum.zip_with(&Enum.min/1)
  end

  # Measured 2026-12-12 on this file (900 KB, 23,400 lines, 176,000 spans): the loop's own work
  # about 280,000 reductions for a repaint, 285,000 for a Down and 300,000 for a typed character.
  # Measuring the whole text for every frame, as before BUG-40's fix and sorting every line by its
  # length besides, made a repaint about 1.1 M.
  # Taking every span from the highlighter instead of the screen's costs about 3.6 M more, and
  # walking every grapheme of the file about 12 M. A typed character's frame waited for about 4.3 M
  # in the highlighter and the buffer before BUG-35's fix; now the highlighter's is about 6,000.
  # The buffer's was about 350,000 before BUG-39's fix and 128,000 with the text in a list of
  # lines; in pieces (ADR-0058), it is about 9,100.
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

    check("Elixir", state, reactor, pid, 420_000, 20_000)
  end

  # ADR-0056: a TypeScript file whose one declaration runs through the screen and far past it.
  # Its range is drawn, and the frame still costs the screen: the ranges are indexed apart from
  # the spans, so the long range doesn't widen the spans' look-up (`@highlighter_bound`).
  #
  # Measured 2026-12-12 on this file (444 KB, 10,000 lines, 108,000 spans): the loop's own work
  # about 0.41 M reductions a frame and 0.46 M for a Down or a typed character; taking every span from the
  # highlighter instead, about 2.4 M more, and walking every grapheme, about 6 M. A typed
  # character's frame waited for about 2.6 M in the highlighter and the buffer before BUG-35's fix;
  # now the highlighter's is about 6,000. The buffer's was about 137,000 before BUG-39's fix and
  # 48,000 with the text in a list of lines; in pieces (ADR-0058), it is about 5,400.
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

    check("TypeScript", state, reactor, pid, 640_000, 12_000)
  end
end
