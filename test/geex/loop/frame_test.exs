defmodule Geex.Loop.FrameTest do
  # A frame is drawn from values alone (`Geex.Loop.State`, `Geex.Loop.Reads`), so these draw one
  # with no editor running: no buffer, Session or Renderer.
  use ExUnit.Case, async: true
  use ExUnitProperties

  alias Geex.{Gen, Layout, Minibuffer, Screen, Width}
  alias Geex.Buffer.Doc
  alias Geex.Loop.{Frame, Output, Panes, Reads, State}

  defp row(screen, y), do: Enum.map_join(0..(screen.w - 1), &Screen.get_cell(screen, &1, y).char)

  # A loop on a `w` × `h` terminal with one file open.
  defp open(w, h, cursor) do
    state = State.new(w, h)
    {panes, :new} = Panes.show(state.panes, self(), cursor)
    %{state | panes: panes}
  end

  # What the loop would read for a frame of `state`, its file reading `text`.
  defp reads(state, text) do
    file = %{path: "/p/a.ex", dirty: true, behind: nil, preview?: false}

    %Reads{
      layout:
        Layout.resolve(state.w, state.h, %{
          edits: state.edits_shown or state.output != nil,
          tree: state.tree_shown,
          least: Layout.least(state.panes.split)
        }),
      active: view(state, state.panes.pane, text),
      views: Map.new(Panes.ids(state.panes), &{&1, view(state, &1, text)}),
      files: %{self() => file},
      root: "/p",
      spans: fn _buffer, _ranges -> [] end,
      blame: fn _buffer, _from, _count -> [] end
    }
  end

  defp view(state, id, text) do
    tab = Panes.shown(state.panes, id)
    doc = Doc.new(text)
    cursor = if Panes.preview?(tab), do: {0, 0}, else: Doc.clamp(doc, tab.cursor)
    %{path: "/p/a.ex", text: text, doc: doc, seq: 1, dirty: true, behind: nil, cursor: cursor}
  end

  # Beside the current pane, the file's preview of one row per text, scrolled to `top`.
  defp preview(state, texts, top) do
    rows = for text <- texts, do: %{runs: [{text, []}], src: 0}
    tab = %{Panes.preview_tab(self(), state.panes.pane) | scroll: top}

    %{
      state
      | panes: Panes.split_beside(state.panes, :cols, tab),
        previews: %{self() => %{status: :ok, rows: %{}, last: %{rows: rows, lines: %{}}}}
    }
  end

  test "the tree, a file, the edits pane and the status line, from values alone" do
    state = open(100, 24, {1, 2})
    tree_row = &%{path: &1, name: &1, depth: 0, dir?: false, open?: false}
    state = put_in(state.tree.rows, [tree_row.("a.ex"), tree_row.("b.ex")])
    reads = reads(state, "one\ntwo\nthree")
    edit = %{kind: :edit, path: "/p/b.ex", name: "b.ex", who: "you", time: "10:00", row: nil}

    {screen, cursor, drawn} = Frame.draw(state, %{reads | entries: [edit]})

    assert row(screen, 0) =~ ~r/^── files ─+│ 1 a\.ex \[\+\] × +$/u
    assert row(screen, 1) =~ ~r/^• a\.ex +│  1 one +$/u
    assert row(screen, 2) =~ ~r/^  b\.ex +│  2 two +$/u
    assert row(screen, 15) =~ "── edits ─"
    assert row(screen, 16) =~ ~r/  b\.ex  you +10:00 $/u
    assert row(screen, 23) =~ ~r/^ a\.ex \[\+\] +2:3 $/u
    # After "tw", past the tree and the gutter.
    assert cursor == {reads.layout.editor.x + 4 + 2, 2}
    assert drawn.edits_view.entries == [edit]
  end

  # ADR-0023's 2026-12-13 amendment.
  test "what is around the files is on the theme's `panel`; picked rows, and the tab of a pane without focus, on `picked`" do
    birds = Geex.Fixtures.birds()
    {picked, panel} = {{:rgb, 1, 1, 1}, {:rgb, 2, 2, 2}}
    pal = %{birds.palette | picked: picked, panel: panel}
    state = %{open(100, 24, {1, 0}) | theme: %{birds | palette: pal}}
    tree_row = &%{path: &1, name: &1, depth: 0, dir?: false, open?: false}
    state = put_in(state.tree.rows, [tree_row.("a.ex"), tree_row.("b.ex")])
    edit = %{kind: :edit, path: "/p/b.ex", name: "b.ex", who: "you", time: "10:00", row: nil}
    out = Output.new("ls", :show, 0) |> Output.append("one\ntwo\n")

    reads = fn state ->
      candidates = [%{name: "copy", description: "Alt+C"}, %{name: "cut", description: "Alt+X"}]
      %{reads(state, "one\ntwo") | entries: [edit], candidates: candidates}
    end

    # The columns on `colour`, by row, as ranges.
    on = fn state, colour ->
      {screen, _cursor, _drawn} = Frame.draw(state, reads.(state))

      for y <- 0..23,
          xs = Enum.filter(0..99, &(Screen.get_cell(screen, &1, y).bg == colour)),
          xs != [],
          into: %{},
          do: {y, Enum.min(xs)..Enum.max(xs)}
    end

    %{tree: tree, editor: editor, edits: band} = reads.(state).layout
    tab = editor.x..(editor.x + String.length(" 1 a.ex [+] × ") - 1)

    # The tree from top to bottom, and the edits pane beside it, up to the status line.
    whole = Map.new(0..22, &{&1, if(&1 < band.y, do: 0..(tree.w - 1), else: 0..99)})
    assert {tree.h, band.y + band.h, map_size(whole)} == {23, 23, 23}

    # With the editor focused: nothing picked, the tree all `panel`, the cursor's line its own tint.
    assert on.(state, picked) == %{}
    assert on.(state, panel) == whole
    assert Map.keys(on.(state, pal.active_line_bg)) == [2]

    # The tree's highlighted row, up to its divider, and the file pane's tab.
    in_tree = %{state | focus: :tree, tree: %{state.tree | sel: 1}}
    assert on.(in_tree, picked) == %{0 => tab, 2 => 0..(tree.w - 2)}
    assert on.(in_tree, panel) == %{whole | 2 => (tree.w - 1)..(tree.w - 1)}

    # The edits pane's entry, and a command's output. The rest of the band is `panel`, its row of the tree
    # beside a picked one too, and an edits pane with nothing in it.
    in_edits = %{state | focus: :edits}
    assert %{0 => ^tab, 16 => entry} = on.(in_edits, picked)
    assert entry == band.x..99
    assert map_size(on.(in_edits, picked)) == 2
    assert on.(in_edits, panel) == %{whole | 16 => 0..(tree.w - 1)}
    in_output = %{state | focus: :output, output: %{out | sel: 1}}
    assert %{0 => ^tab, 17 => ^entry} = on.(in_output, picked)
    assert map_size(on.(in_output, picked)) == 2
    assert on.(in_output, panel) == %{whole | 17 => 0..(tree.w - 1)}
    nothing = %{state | edits_sel: 0}
    {screen, _, _} = Frame.draw(nothing, %{reads.(nothing) | entries: []})

    assert Enum.uniq(for y <- band.y..22, x <- band.x..99, do: Screen.get_cell(screen, x, y).bg) ==
             [panel]

    # A picker's candidate. Its description is as bright as its name, the others' stay dim: a dim
    # colour can be the bar's own.
    palette = %{state | minibuffer: Minibuffer.open(:palette, "")}
    assert %{21 => 0..99} = on.(palette, picked)

    # It and the input under it are on `panel`, as is a picker's word that nothing matches.
    assert on.(palette, panel) ==
             whole |> Map.delete(21) |> Map.merge(%{22 => 0..99, 23 => 0..99})

    none = %{reads.(palette) | candidates: []}
    {screen, _cursor, _drawn} = Frame.draw(palette, none)
    assert Enum.uniq(for y <- 22..23, x <- 0..99, do: Screen.get_cell(screen, x, y).bg) == [panel]
    {screen, _cursor, _drawn} = Frame.draw(palette, reads.(palette))
    fg = fn y, name -> Screen.get_cell(screen, String.length(name) + 2, y).fg end
    assert {fg.(21, "copy"), fg.(22, "copy")} == {pal.fg, pal.line_number}
  end

  # ADR-0060. What the tree's colours say is git's word, but for a picked row git says nothing of.
  test "a name in the tree is in the colour of what git says of it, picked or not" do
    state = open(100, 24, {1, 0})
    {changed, new} = {{:rgb, 3, 3, 3}, {:rgb, 4, 4, 4}}
    pal = %{state.theme.palette | changed: changed, new: new}
    state = put_in(state.theme.palette, pal)

    # `a.ex` is open in a tab.
    row = fn path, depth, dir? ->
      %{path: path, name: Path.basename(path), depth: depth, dir?: dir?, open?: depth == 0}
    end

    rows = [
      row.("lib", 0, true),
      row.("lib/new", 1, true),
      row.("lib/new/x", 2, false),
      row.("lib/same", 1, false),
      row.("test", 0, true),
      row.("a.ex", 1, false),
      row.("b.ex", 0, false)
    ]

    marks = Geex.Tree.Marks.new([{" M", "lib/gone"}, {"??", "lib/new/"}, {" M", "a.ex"}])
    state = %{state | tree: %{state.tree | rows: rows, marks: marks}}

    # Each row's name, the colour of its first letter, and that of the mark before it.
    drawn = fn state ->
      {screen, _cursor, _drawn} = Frame.draw(state, reads(state, "one\ntwo"))

      for {row, y} <- Enum.with_index(state.tree.rows, 1) do
        x = 2 * row.depth
        assert Screen.get_cell(screen, x + 2, y).char == String.first(row.name)
        mark = Screen.get_cell(screen, x, y)
        {row.name, Screen.get_cell(screen, x + 2, y).fg, mark.char, mark.fg}
      end
    end

    plain = [
      {"lib", changed, "▾", changed},
      {"new", new, "▸", new},
      {"x", new, " ", new},
      {"same", pal.fg, " ", pal.fg},
      {"test", pal.line_number, "▾", pal.line_number},
      {"a.ex", changed, "•", pal.accent},
      {"b.ex", pal.fg, " ", pal.fg}
    ]

    assert drawn.(state) == plain

    # Picked, one that git says nothing of is in the accent; the dot is in its row's one colour.
    for {row, i} <- Enum.with_index(rows) do
      picked = drawn.(%{state | focus: :tree, tree: %{state.tree | sel: i}})
      {name, fg, mark, _} = Enum.at(plain, i)
      fg = if fg in [changed, new], do: fg, else: pal.accent
      assert {row, picked} == {row, List.replace_at(plain, i, {name, fg, mark, fg})}
    end

    # A folder where the open file was has its arrow.
    folder = put_in(state.tree.rows, [row.("a.ex", 0, true)])
    assert drawn.(folder) == [{"a.ex", changed, "▾", changed}]
  end

  test "a pane with no file says how to open one, or which one the start is reading (BUG-55)" do
    state = %{State.new(60, 12) | tree_shown: false, edits_shown: false}
    reads = %{reads(open(60, 12, {0, 0}), "") | active: nil, views: %{}, files: %{}}

    hint = fn state -> state |> Frame.draw(reads) |> elem(0) |> row(2) |> String.trim() end
    assert hint.(state) == "no file (Alt+F opens one)"
    assert hint.(%{state | opening: "/p/lib/slow.ex"}) == "opening slow.ex…"
  end

  # A frame is drawn for many reasons: a scroll that held for one only would jump back at the next
  # notice or tick.
  test "where the wheel scrolled to stays, frame after frame, until the cursor moves" do
    text = Enum.map_join(1..60, "\n", &"line #{&1}")
    state = open(80, 12, {0, 0})
    held = &%{&1 | scroll: 20, hold: {{0, 0}, {1, 1}}}
    state = %{state | panes: Panes.update_current(state.panes, held)}
    reads = reads(state, text)

    {screen, :hidden, drawn} = Frame.draw(state, reads)
    assert row(screen, 1) =~ " 21 line 21"
    assert {^screen, :hidden, ^drawn} = Frame.draw(drawn, reads)

    {screen, cursor, _drawn} = Frame.draw(drawn, put_in(reads.views[1].cursor, {1, 0}))
    assert row(screen, 2) =~ "  2 line 2"
    assert {_x, 2} = cursor
  end

  # A click on a preview's row reads the row from the tab's scroll.
  test "a preview scrolled past the rows it has now shows its last ones, and its tab says so" do
    state = open(80, 12, {0, 0}) |> preview(for(i <- 1..20, do: "row #{i}."), 50)
    state = %{state | edits_shown: false}
    {screen, _cursor, drawn} = Frame.draw(state, reads(state, "text"))

    # Under the tab bar and the header, over the status line: 9 rows of the 20.
    assert row(screen, 2) =~ "row 12."
    assert row(screen, 10) =~ "row 20."
    assert Panes.shown(drawn.panes, 2).scroll == 11
  end

  # What the panes and lists hold, in every script and size a terminal comes in, scrolled by the
  # wheel or not.
  defp frames do
    gen all(
          w <- integer(1..130),
          h <- integer(1..40),
          text <- Gen.text(max_lines: 60),
          cursor <- tuple({integer(0..60), integer(0..20)}),
          split <- member_of([nil, :rows, :cols, :preview]),
          names <- list_of(Gen.fragment(invalid: false), max_length: 30),
          sel <- integer(0..30),
          top <- integer(0..40),
          held? <- boolean(),
          focus <- member_of([:editor, :tree, :edits]),
          band <- member_of([:edits, :output]),
          mode <- member_of([:inactive, :command, :grid, :search, :palette, :files]),
          input <- Gen.fragment(invalid: false, max_length: 40),
          col <- integer(0..60)
        ) do
      state = open(w, h, cursor)

      state =
        case split do
          nil -> state
          :preview -> preview(state, names, top)
          split -> %{state | panes: Panes.split(state.panes, split)}
        end

      at = Doc.clamp(Doc.new(text), cursor)

      wheel =
        &if held?, do: %{&1 | scroll: top, hscroll: div(top, 4), hold: {at, {w, h}}}, else: &1

      list = %{top: top, hold: if(held?, do: sel)}
      out = Enum.reduce(names, Output.new("ls", :show, 0), &Output.append(&2, &1 <> "\n"))

      state = %{
        state
        | panes: Panes.update_current(state.panes, wheel),
          focus: focus,
          edits_sel: sel,
          edits_view: Map.merge(state.edits_view, list),
          output: if(band == :output, do: out),
          minibuffer:
            if(mode == :inactive,
              do: Minibuffer.new(),
              else: mode |> Minibuffer.open(input) |> Minibuffer.move_to(col)
            )
      }

      rows = for n <- names, do: %{path: n, name: n, depth: 1, dir?: false, open?: false}
      tree = Map.merge(state.tree, Map.merge(list, %{rows: rows, sel: sel, files: names}))
      state = %{state | tree: tree}

      entries =
        for n <- names,
            do: %{kind: :edit, path: n, name: n, who: n, time: "10:00", row: nil}

      candidates = for n <- names, do: %{name: n, description: n}
      files = Map.new([self()], &{&1, %{path: "/p/中文.md", dirty: true, preview?: true}})
      reads = reads(state, text)
      {state, %{reads | entries: entries, candidates: candidates, files: files}}
    end
  end

  property "drawing what was just drawn changes nothing" do
    check all({state, reads} <- frames()) do
      {screen, cursor, drawn} = Frame.draw(state, reads)
      assert {^screen, ^cursor, ^drawn} = Frame.draw(drawn, reads)
    end
  end

  property "the cursor is on the frame or hidden, and no wide glyph is cut in half" do
    check all({state, reads} <- frames()) do
      {screen, cursor, _drawn} = Frame.draw(state, reads)

      with {x, y} <- cursor, do: assert(Screen.in_bounds?(screen, x, y))

      for y <- 0..(screen.h - 1), x <- 0..(screen.w - 1) do
        char = Screen.get_cell(screen, x, y).char
        next = if x + 1 < screen.w, do: Screen.get_cell(screen, x + 1, y).char

        if Width.cells(char) == 2,
          do: assert(next == "", "#{inspect(char)} at #{x},#{y} is cut in half")
      end
    end
  end
end
