defmodule Geex.Loop.SizeCostTest do
  # ADR-0035's frame rule, held to the size of the file itself: what the loop does for a key or the
  # mouse, and for the frame after it, doesn't grow with the file, nor what it waits for the buffer
  # to do. `frame_cost_test.exs` bounds what that costs on one file, where a walk of every line
  # hides in what drawing takes. Uses the global Session, Renderer and Clipboard and a trace, so
  # not async.
  use ExUnit.Case, async: false

  alias Geex.{Buffer, Calls, Clipboard, Cost, Loop, Selection, Session}
  alias Geex.Buffer.Doc

  # The cursor is put on its `(`, and what is selected is `(a, b)`. Each has its number, as lines
  # that are all alike cost a line added every comparison after it.
  @line "  def add(a, b), do: a + b"
  @col 9
  @row 500

  setup do
    dir = Path.join(System.tmp_dir!(), "geex_size_cost_#{Geex.Fixtures.uniq()}")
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

  # A loop on a file of `lines` lines, its cursor in the middle, drawn once.
  defp open(dir, lines) do
    path = Path.join(dir, "#{lines}.ex")
    File.write!(path, Enum.map_join(1..lines, "\n", &"#{@line} + #{1_000_000 + &1}"))
    {:ok, pid} = Session.open_file(path)
    state = %{Loop.new_state(120, 40) | tree_shown: false, edits_shown: false}
    {:noreply, state} = Loop.handle_info({:geex_active_buffer, pid}, state)
    cursor = {div(lines, 2), @col}
    Session.set_cursor(cursor)
    {repaint(state), pid, cursor}
  end

  defp repaint(state), do: elem(Loop.handle_info(:repaint, state), 1)
  defp io(state, event), do: elem(Loop.handle_info({:geex_io, event}, state), 1)

  # `text` typed in the minibuffer that `opener` opens, and Enter.
  defp typed_in(state, opener, text) do
    state = Enum.reduce(String.graphemes(text), io(state, {:cmd, opener}), &io(&2, {:char, &1}))
    io(state, {:key, :enter})
  end

  defp undo_all(pid), do: with({:ok, _, _} <- Buffer.undo(pid, reply: :view), do: undo_all(pid))

  # What is done, by name: what comes before it, not counted, then what is.
  defp deeds do
    mouse = fn action, button ->
      {:mouse, %{action: action, button: button, x: 20, y: 10, mods: []}}
    end

    keys =
      [
        wheel: mouse.(:wheel, :down),
        click: mouse.(:press, :left),
        typed: {:char, "x"},
        typed_opener: {:char, "("},
        typed_quote: {:char, "\""},
        enter: {:key, :enter},
        tab: {:key, :tab},
        shift_tab: {:key, :shift_tab},
        backspace: {:key, :backspace},
        delete: {:key, :delete},
        pasted: {:paste, "one\ntwo"}
      ] ++
        for command <-
              ~w(up down left right word_back word_forward line_start line_end top bottom
                 matching_bracket select_char select_word select_line select_all duplicate move_up
                 move_down comment paste)a,
            do: {command, {:cmd, command}}

    selected =
      [x_over: {:char, "x"}, bracket_over: {:char, "["}, tab_over: {:key, :tab}] ++
        for command <- ~w(copy cut move_left move_right move_word_back move_line_start)a,
            do: {:"#{command}_selected", {:cmd, command}}

    same = fn state -> state end
    typed = &io(&1, {:char, "x"})

    select = fn state ->
      {:ok, %{cursor: {row, col}}} = Session.view()
      selection = Selection.new({row, col}) |> Selection.extend({row, col + 6})
      %{state | selection: selection}
    end

    [
      {:nothing, same, same},
      {:an_agents_cursor, same, &elem(Loop.handle_info({:geex_cursor, {@row, 1}}, &1), 1)},
      {:undo, typed, &io(&1, {:cmd, :undo})},
      {:redo, &(&1 |> typed.() |> io({:cmd, :undo})), &io(&1, {:cmd, :redo})},
      {:line, same, &typed_in(&1, :minibuffer, "line #{@row}")},
      {:grid_goto, same, &typed_in(&1, :grid, "x3 y#{@row}")},
      {:grid_copy, same, &typed_in(&1, :grid, "copy x3 y#{@row} - x9 y#{@row}")},
      {:search_prompt, select, &io(&1, {:cmd, :search_project})}
    ] ++
      for({name, event} <- keys, do: {name, same, &io(&1, event)}) ++
      for {name, event} <- selected, do: {name, select, &io(&1, event)}
  end

  # `run.(state, deed)` on the file as opened and drawn, its cursor on `cursor`, after what the deed
  # needs before it.
  defp on_opened({state, pid, cursor}, before, deed, run) do
    Clipboard.push("a + b")
    Session.set_cursor(cursor)
    answer = state |> repaint() |> before.() |> run.(deed)
    undo_all(pid)
    answer
  end

  # Counted in reductions (ADR-0057), the least of five runs, in a file of 1,000 lines and in one
  # of 100,000 whose screen is alike but for the numbers. What is let through is passing over the
  # pieces of the text (ADR-0058), one for every 64 lines. Measured 2026-12-12: the loop's at most
  # 1.11 times the short file's, where keys that read the text as a whole took 1.8 (`down`) to 5.6
  # (`grid_copy`); the buffer's at most 35,000 more, 22 for each piece more, where an undo that
  # compared the text before it with the text after took 2.6 million.
  test "a key and its frame cost the same in a file a hundred times as long", %{dir: dir} do
    [short, long] =
      for lines <- [1_000, 100_000] do
        {_, pid, _} = opened = open(dir, lines)

        work = fn state, deed ->
          {mine, [buffer], _} = Cost.reductions(fn -> state |> deed.() |> repaint() end, [pid])
          {mine, buffer}
        end

        for {name, before, deed} <- deeds(), into: %{} do
          {mine, buffer} =
            Enum.unzip(for _ <- 1..5, do: on_opened(opened, before, deed, work))

          {name, {Enum.min(mine), Enum.min(buffer)}}
        end
      end

    # A walk of the lines costs at least one for each of the 99,000 more.
    grown =
      for {name, {mine, buffer} = count} <- long,
          {short_mine, short_buffer} = short[name],
          mine > 1.25 * short_mine or buffer > short_buffer + 50_000,
          do: {name, short[name], count}

    assert grown == [],
           "more in the long file, {loop, buffer} short and long: " <>
             inspect(grown, limit: :infinity)
  end

  # What reads a text as a whole, or asks a buffer for all of it. A BIF walks a text faster than
  # passing over its pieces, so the count above doesn't see one walk: this looks for the call.
  @wholes [{Doc, :new, 1}, {Doc, :text, 1}, {Doc, :lines, 1}, {Buffer, :snapshot, 1}] ++
            [{Buffer, :snapshot, 2}, {Session, :snapshot, 0}] ++
            for(f <- [:match, :matches, :split], arity <- [2, 3], do: {:binary, f, arity}) ++
            [{:binary, :longest_common_prefix, 1}, {:binary, :longest_common_suffix, 1}]

  test "no key and no frame reads the text as a whole", %{dir: dir} do
    opened = open(dir, 1_000)

    # The file is 26 KB, and a piece of it under 2 KB.
    given = fn
      name, [%Doc{} = doc] -> {name, Doc.bytes(doc) > 8_192}
      name, [text | _] when is_binary(text) -> {name, byte_size(text) > 8_192}
      name, [[_, _] = texts] -> {name, Enum.any?(texts, &(byte_size(&1) > 8_192))}
      name, _ -> {name, true}
    end

    {_, buffer, _} = opened

    # The buffer joins the text once after a change, for whoever asks it for the text.
    for {pid, may} <- [{self(), []}, {buffer, [:text]}] do
      calls = fn state, deed ->
        elem(Cost.calls([pid], @wholes, given, fn -> state |> deed.() |> repaint() end), 0)
      end

      whole =
        for {name, before, deed} <- deeds(),
            {call, true} <- on_opened(opened, before, deed, calls),
            call not in may,
            do: {name, call}

      assert whole == [], "read as a whole: #{inspect(whole, limit: :infinity)}"
    end
  end

  # A snapshot copies the text's lines, the blame and the history to whoever asks. What needs a
  # line or a flag asks for that: `Buffer.view/2`, `status/1`, `first_line_of/2`.
  test "only taking in an outside change and the MCP surface copy a whole snapshot" do
    callers =
      for module <- Calls.modules(),
          module != Buffer,
          {{name, arity}, calls} <- Calls.functions(module),
          Enum.any?(calls, &match?({to, :snapshot, _} when to in [Buffer, Session], &1)),
          do: {module, name, arity}

    assert Enum.sort(callers) == [
             {Geex.MCP.Grid, :snapshot, 0},
             {Geex.Reconcile, :run, 3},
             # `Session.snapshot/0`, what the grid asks
             {Geex.Session, :handle_call, 3}
           ]
  end
end
