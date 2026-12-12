defmodule Geex.Loop.LongLineLoopTest do
  # BUG-12 and BUG-13 through the loop's own handle_info/2: on a file with one 2 MB line, with
  # the cursor near its end, a key, a typed character and the repaint after each read what is
  # around the cursor and on screen. Before, a repaint took about 2.3 s and a typed character about
  # 1 s. Counted in reductions (ADR-0057). Uses the global Session and a trace, so not async.
  use ExUnit.Case, async: false

  alias Geex.{Buffer, Loop, Session}

  setup do
    dir = Path.join(System.tmp_dir!(), "geex_long_line_loop_#{Geex.Fixtures.uniq()}")
    File.mkdir_p!(dir)
    Session.set_start(dir)

    on_exit(fn ->
      for %{pid: pid} <- Session.buffers(),
          do: DynamicSupervisor.terminate_child(Geex.BufferSupervisor, pid)

      Session.set_active_buffer(nil)
      File.rm_rf(dir)
    end)

    %{dir: dir}
  end

  defp open(dir, line) do
    path = Path.join(dir, "big.txt")
    File.write!(path, "x(\n" <> line <> "\n)\n")
    {:ok, pid} = Session.open_file(path)
    state = %{Loop.new_state(100, 30) | tree_shown: false, edits_shown: false}
    {:noreply, state} = Loop.handle_info({:geex_active_buffer, pid}, state)
    {state, pid}
  end

  # The work `event` costs from the cursor at `at`, and the repaint after it, in the loop and in
  # the buffer it waits for. Most of it is finding that the 2 MB are ASCII, 260,000 a time.
  defp key_and_paint(state, buffer, at, event) do
    Session.set_cursor(at)
    key = fn -> Loop.handle_info({:geex_io, event}, state) end
    {mine, [buffers], {:noreply, after_key}} = Geex.Cost.reductions(key, [buffer])
    {mine + buffers, work(frame(after_key), buffer)}
  end

  for {name, start} <- [{"a 2 MB line", ""}, {"a 2 MB line with an accent near its start", "é"}] do
    test "keys, typing and the repaint near the end of #{name}", %{dir: dir} do
      line = unquote(start) <> String.duplicate("ab, cd ", 300_000)
      {state, buffer} = open(dir, line)
      at = {1, String.length(line) - 10}
      Session.set_cursor(at)
      {:noreply, state} = Loop.handle_info(:repaint, state)

      for event <- [
            {:alt, ?o},
            {:alt, ?u},
            {:alt, ?8},
            {:alt, ?\\},
            {:alt, ?l},
            {:char, "x"},
            {:char, "("},
            {:key, :enter},
            {:key, :backspace}
          ] do
        {key, paint} = key_and_paint(state, buffer, at, event)

        # Alt+\\ may read its whole 200,000-character budget (ADR-0052 §4): 3.7 million, 6 with
        # the accent. Every other key reads a window: at most 1.4 million, and a repaint 1.1. A
        # line read character by character is 34 million.
        bound = if event == {:alt, ?\\}, do: 10_000_000, else: 4_000_000
        assert key < bound, "#{inspect(event)}: the key, #{key} reductions"
        assert paint < 4_000_000, "#{inspect(event)}: the repaint, #{paint} reductions"
      end
    end
  end

  test "a quote typed near the end of a 2 MB line full of strings", %{dir: dir} do
    # A minified line: strings everywhere, so deciding whether a quote opens one reads them all.
    line = String.duplicate(~s|{"k":"v\\"w",'x':1} |, 100_000)
    {state, buffer} = open(dir, line)
    {key, _paint} = key_and_paint(state, buffer, {1, String.length(line)}, {:char, "\""})
    # 1.3 a byte, the line read once. It was 3, and 183 ms, most of that for the garbage a list of
    # the line's quotes makes, which no count shows (BUG-50).
    assert key < 2 * byte_size(line), "#{key} reductions for #{byte_size(line)} bytes"
    # Outside any string at the line's end: the quote got its closer.
    [_, typed | _] = buffer |> Buffer.get_text() |> String.split("\n")
    assert String.ends_with?(typed, ~s|""|)
  end

  @ascii_line "the quick brown fox jumps over the lazy dog again and again"
  @non_ascii [
    {"fr.txt", "Le cœur a ses raisons que la raison ne connaît point, déjà vu"},
    {"ja.txt", "吾輩は猫である。名前はまだ無い。どこで生れたかとんと見当がつかぬ。"}
  ]

  # A 1,000-line file of `line`, open and painted with the cursor on line 500: the loop's state
  # and the buffer.
  defp file_open(dir, name, line) do
    path = Path.join(dir, name)
    File.write!(path, Enum.map_join(1..1000, "\n", &"#{&1} #{line}") <> "\n")
    {:ok, pid} = Session.open_file(path)
    state = %{Loop.new_state(100, 30) | tree_shown: false, edits_shown: false}
    {:noreply, state} = Loop.handle_info({:geex_active_buffer, pid}, state)
    Session.set_cursor({500, 20})
    {:noreply, state} = Loop.handle_info(:repaint, state)
    {state, pid}
  end

  defp frame(state), do: fn -> Loop.handle_info(:repaint, state) end

  defp typed(state) do
    fn ->
      Session.set_cursor({500, 20})
      {:noreply, after_key} = Loop.handle_info({:geex_io, {:char, "x"}}, state)
      Loop.handle_info(:repaint, after_key)
    end
  end

  # The work `f` costs (ADR-0057): in this process, where the loop runs, and in the buffer it
  # waits on, the least of five runs.
  defp work(f, buffer) do
    for(_ <- 1..5, do: Geex.Cost.reductions(f, [buffer]))
    |> Enum.map(fn {mine, [buffers], _} -> mine + buffers end)
    |> Enum.min()
  end

  # A frame, and a typed key and its frame, on a 1,000-line file of `line`: the work of each.
  defp file_cost(dir, name, line) do
    {state, buffer} = file_open(dir, name, line)
    {work(frame(state), buffer), work(typed(state), buffer)}
  end

  test "non-ASCII files cost what an ASCII one does: French, Japanese", %{dir: dir} do
    # mod-verify's review of the first cut: a frame of a French or Japanese 1,000-line file took
    # 0.5–0.7 s. Counted, not timed (BUG-36: the clock counts waiting for a scheduler too).
    # Measured 2026-12-11: a frame about 260,000 reductions in ASCII and 1.4 million in French or
    # Japanese (a grapheme costs more than a byte, in proportion to the line); a typed key and its
    # frame about 285,000 in ASCII, 300,000 in French and 1.4 million in Japanese.
    {ascii_frame, ascii_key} = file_cost(dir, "a.txt", @ascii_line)

    for {name, line} <- @non_ascii do
      {frame, key} = file_cost(dir, name, line)

      assert frame < 8 * ascii_frame,
             "#{name}: a frame, #{frame} reductions (ASCII #{ascii_frame})"

      assert key < 8 * ascii_key,
             "#{name}: a typed key and its frame, #{key} reductions (ASCII #{ascii_key})"
    end
  end

  test "a frame hands :binary no byte set to compile on every call", %{dir: dir} do
    # What made that first cut slow (52ecdfc): Geex.Ascii's byte sets went to :binary.match as
    # lists, so each call, about two a character, compiled one. That work is the BIF's, and no
    # reduction count sees it: measured 2026-12-11 with the sets left uncompiled, a French frame
    # cost the same 1.39 million reductions, in 28 ms against 7. So this checks what the frames
    # did: each pattern :binary's match, matches and split were given, in the loop and in the
    # buffer, is compiled, a binary, or a list of a few.
    for {name, line} <- @non_ascii do
      {state, buffer} = file_open(dir, name, line)

      patterns =
        given_patterns([self(), buffer], fn ->
          frame(state).()
          typed(state).()
        end)

      assert Enum.any?(patterns, &compiled?/1), "#{name}: no compiled pattern seen"
      sets = for p when is_list(p) and length(p) > 4 <- patterns, uniq: true, do: length(p)
      assert sets == [], "#{name}: byte sets of #{inspect(sets)} compiled on every call"
    end
  end

  defp compiled?({kind, ref}) when kind in [:ac, :bm], do: is_reference(ref)
  defp compiled?(_pattern), do: false

  # Every pattern `:binary.match/2,3`, `matches/2,3` and `split/2,3` were given in `pids` while
  # `f` ran.
  defp given_patterns(pids, f) do
    functions = for fun <- [:match, :matches, :split], arity <- [2, 3], do: {:binary, fun, arity}
    pattern = fn _name, [_subject, pattern | _] -> pattern end
    {patterns, _} = Geex.Cost.calls(pids, functions, pattern, f)
    patterns
  end

  test "a long non-ASCII line is measured in one walk" do
    # About 26 and 30 reductions a character.
    for {line, characters} <- [{"aé", 2}, {"日", 1}] do
      line = String.duplicate(line, 500_000)
      {reductions, _} = Geex.Cost.reductions(fn -> Geex.Width.line(line, 2) end)
      each = div(reductions, characters * 500_000)
      assert each < 100, "#{byte_size(line)} bytes: #{each} reductions a character"
    end
  end
end
