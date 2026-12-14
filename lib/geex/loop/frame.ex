defmodule Geex.Loop.Frame do
  @moduledoc """
  One frame: each file pane (its tab bar, then the text or a markdown preview), the dividers between
  side-by-side panes, the tree, the edits pane or a command's output, then the bottom row
  (`Geex.Loop.StatusLine`), and the palette's popup on top (`Geex.Loop.Popup`).

  Pure: `draw/2` takes the loop's state and what it read (`Geex.Loop.Reads`), and gives the screen,
  the hardware cursor and the state as drawn, with where each pane and list scrolled to. `Geex.Loop`
  hands the first two to `Geex.Renderer`. The settings view, which covers the whole screen
  while it is open (ADR-0040 §7), draws itself (`Geex.Loop.Settings`).
  """

  alias Geex.{Cell, Layout, Rect, Screen, Theme, Width}
  alias Geex.Tree.Marks

  alias Geex.Loop.{
    Bindings,
    EditsPane,
    Extent,
    Output,
    Panes,
    Popup,
    PreviewPane,
    Reads,
    State,
    StatusLine,
    TabBar,
    TextPane,
    Viewport
  }

  # The grips on the edges a drag moves (ADR-0038 §6).
  @handle_cols TabBar.handle(:cols)
  @handle_rows TabBar.handle(:rows)

  @doc """
  The frame for `state` and `reads`: its screen, the hardware cursor's place (or `:hidden`), and the
  state with where each list and tab scrolled to.
  """
  @spec draw(State.t(), Reads.t()) ::
          {Screen.t(), {non_neg_integer(), non_neg_integer()} | :hidden, State.t()}
  def draw(%State{} = state, %Reads{layout: layout} = reads) do
    state = state |> measure(reads) |> settle_lists(reads)
    {screen, panes, cursor} = draw_panes(state, reads)

    {screen, cursor} =
      layout.editor
      |> Layout.dividers(state.panes.split)
      |> Enum.reduce(screen, &draw_divider(&2, &1, state.theme))
      |> draw_tree(layout.tree, state, reads)
      |> draw_band(layout.edits, state, reads)
      |> StatusLine.draw(state, reads, cursor)

    # Last, so it sits on top of the text.
    {Popup.draw(screen, state, reads.candidates), cursor, %{state | panes: panes}}
  end

  # How far the text of each file on screen reaches, measured again where it changed (BUG-40).
  defp measure(%State{panes: panes, extents: last} = state, %Reads{views: views}) do
    extents =
      Enum.reduce(views, %{}, fn {id, view}, extents ->
        %{buffer: buffer} = Panes.shown(panes, id)
        Map.put_new_lazy(extents, buffer, fn -> Extent.of(last[buffer], view, state.tab_size) end)
      end)

    %{state | extents: extents}
  end

  # Where the tree and the edits list start (ADR-0039): the row the wheel scrolled them to, until a
  # key acts on the list; else where they were, scrolled only as far as keeps the highlighted row in
  # view. (Before the mouse, the window was a function of the highlight alone, so Up from the
  # bottom row scrolled at once.)
  defp settle_lists(%State{} = state, %Reads{layout: layout, entries: entries}) do
    state =
      case layout.tree do
        nil ->
          state

        rect ->
          rows = length(state.tree.rows)
          view = list_view(state.tree, min(state.tree.sel, max(rows - 1, 0)), rect.h - 1, rows)
          %{state | tree: Map.merge(state.tree, view)}
      end

    case layout.edits do
      nil ->
        state

      rect when state.output != nil ->
        %{state | output: Output.settle(state.output, rect.h - 1)}

      rect ->
        n = length(entries)
        sel = min(state.edits_sel, max(n - 1, 0))
        view = list_view(state.edits_view, sel, rect.h - 1, n)
        # The entries as drawn: a click picks from what you saw.
        %{state | edits_view: Map.merge(state.edits_view, Map.put(view, :entries, entries))}
    end
  end

  defp list_view(%{top: top, hold: hold}, sel, rows, count) do
    held? = hold != nil and hold == sel
    top = if held?, do: top, else: Viewport.scroll_for(top, sel, rows, 0)
    %{top: top |> min(max(count - rows, 0)) |> max(0), hold: if(held?, do: hold)}
  end

  ## The file panes

  # Every file pane on a screen of the frame's size, the panes with where each tab scrolled to, and
  # the focused one's cursor.
  defp draw_panes(%State{panes: panes} = state, reads) do
    editing? = State.focused(state, reads.layout) == :editor

    reads.layout.editor
    |> Layout.split(panes.split)
    |> Enum.reduce({Screen.new(state.w, state.h), panes, :hidden}, fn {id, rect}, {acc, ps, at} ->
      focused? = editing? and id == panes.pane
      {screen, tab, cursor} = draw_pane(acc, state, reads, id, rect, focused?)
      ps = if tab, do: Panes.update_shown(ps, id, fn _ -> tab end), else: ps
      {screen, ps, if(focused?, do: cursor, else: at)}
    end)
  end

  # Pane `id` drawn over `screen` at `rect`: its tab with where it scrolled to (nil when it draws
  # none), and its cursor.
  defp draw_pane(screen, %State{} = state, reads, id, rect, focused?) do
    tab = Panes.shown(state.panes, id)
    view = reads.views[id]

    cond do
      # A resize can leave a pane too small to draw (a split never makes one): fill it, so nothing
      # the terminal showed there before the resize stays.
      rect.w < 3 or rect.h < 3 ->
        {fill(screen, rect, state.theme), nil, :hidden}

      # A preview has no cursor of its own (ADR-0043 §1).
      Panes.preview?(tab) ->
        {pane, tab} = PreviewPane.draw(state, reads, rect, tab)
        {place_pane(screen, pane, state, reads, id, rect, focused?), tab, :hidden}

      view == nil ->
        {draw_empty_pane(screen, rect, focused?, state, reads), nil, :hidden}

      true ->
        {pane, tab, at} = TextPane.draw(state, reads, rect, tab, view, id == state.panes.pane)
        {place_pane(screen, pane, state, reads, id, rect, focused?), tab, at}
    end
  end

  defp place_pane(screen, pane, %State{} = state, reads, id, rect, focused?) do
    screen
    |> Screen.blit(pane, rect.x, rect.y)
    |> draw_tab_bar(rect, state.panes.panes[id], focused?, state, reads)
  end

  defp fill(screen, rect, %Theme{palette: pal}) do
    blank = %Cell{char: " ", fg: pal.fg, bg: pal.bg}
    Screen.fill_rect(screen, rect.x, rect.y, rect.w, rect.h, blank)
  end

  # A pane with no tabs: its tab bar, and a hint, or which file the start is reading.
  defp draw_empty_pane(screen, rect, focused?, %State{theme: theme} = state, reads) do
    %Theme{palette: pal} = theme

    hint =
      if state.opening,
        do: "opening #{TabBar.file_name(state.opening)}…",
        else: "no file (Alt+F opens one)"

    screen
    |> fill(rect, theme)
    |> draw_tab_bar(rect, %{tabs: [], at: 0}, focused?, state, reads)
    |> Screen.draw_text(
      rect.x + 1,
      rect.y + 2,
      Width.clip(hint, rect.w - 1),
      %Cell{
        fg: pal.line_number,
        bg: pal.bg
      }
    )
  end

  # The pane's tab bar (ADR-0038) on its top row (`Geex.Loop.TabBar`): each tab numbered (`tab N`)
  # with its file name, ` [+]` for unsaved edits and a `×` that closes it; the shown tab tinted,
  # brighter in the focused pane; the pane's own `×` at the right end when it isn't the only one
  # (ADR-0039).
  defp draw_tab_bar(screen, rect, pane, focused?, %State{} = state, reads) do
    %Theme{palette: pal} = state.theme
    bar = tab_bar(state, reads, pane, rect)

    screen =
      Screen.fill_rect(screen, rect.x, rect.y, rect.w, 1, %Cell{
        char: " ",
        fg: pal.line_number,
        bg: pal.bg
      })

    screen =
      Enum.reduce(bar.tabs, screen, fn %{i: i, x: x, label: label}, acc ->
        style =
          cond do
            i == pane.at and focused? -> %Cell{fg: pal.fg, bg: pal.bg, attrs: [:reverse]}
            # With no tint (the terminal palette, unanswered), underlined instead.
            i == pane.at and pal.mark != [] -> %Cell{fg: pal.fg, bg: pal.bg, attrs: [:underline]}
            i == pane.at -> %Cell{fg: pal.fg, bg: pal.picked}
            true -> %Cell{fg: pal.line_number, bg: pal.bg}
          end

        Screen.draw_text(acc, rect.x + x, rect.y, Width.clip(label, bar.w - x), style)
      end)

    # The marks counting the tabs out of view (roadmap item 18.5).
    screen =
      [bar.left, bar.right]
      |> Enum.reject(&is_nil/1)
      |> Enum.reduce(screen, fn %{x: x, text: text}, acc ->
        Screen.draw_text(acc, rect.x + x, rect.y, text, %Cell{fg: pal.accent, bg: pal.bg})
      end)

    screen =
      case bar.handle do
        nil ->
          screen

        x ->
          Screen.draw_text(screen, rect.x + x, rect.y, @handle_rows, %Cell{
            fg: pal.active_line_number,
            bg: pal.bg
          })
      end

    case bar.close do
      nil ->
        screen

      x ->
        Screen.draw_text(screen, rect.x + x, rect.y, TabBar.pane_close(), %Cell{
          fg: pal.line_number,
          bg: pal.bg
        })
    end
  end

  @doc """
  The tab bar of `pane` at `rect` (`Geex.Loop.TabBar.layout/6`): what is drawn, and what a click
  hits. It needs the `layout` and the pane's `files` of `reads`. A pane below the editor's top row is
  the lower half of a stacked split: its bar keeps the split's handle (ADR-0038 §6).
  """
  @spec tab_bar(State.t(), Reads.t(), Panes.pane(), Rect.t()) :: TabBar.t()
  def tab_bar(%State{} = state, %Reads{} = reads, %{tabs: tabs, at: at} = pane, rect) do
    names = Enum.map(tabs, &tab_name(&1, reads.files[&1.buffer]))
    handle? = rect.y > reads.layout.editor.y
    closable? = map_size(state.panes.panes) > 1
    TabBar.layout(names, at, rect.w, closable?, handle?, Panes.bar_first(pane))
  end

  # A markdown file's source tab carries the preview's glyph, while the preview can be offered; a
  # preview's own tab doesn't, its × closes it (ADR-0043 §1).
  defp tab_name(_tab, nil), do: "?"

  defp tab_name(tab, file) do
    label = TabBar.file_name(file.path) <> if(file.dirty, do: " [+]", else: "")
    if file.preview? and not Panes.preview?(tab), do: {label, :glyph}, else: label
  end

  # A side-by-side split's divider, its handle in the middle (ADR-0039 step 3).
  defp draw_divider(screen, %Rect{x: x, y: y, h: h}, %Theme{palette: pal}) do
    Enum.reduce(y..(y + h - 1)//1, screen, fn row, acc ->
      Screen.set_cell(acc, x, row, %Cell{char: "│", fg: pal.line_number, bg: pal.bg})
    end)
    |> Screen.set_cell(x, y + div(h, 2), %Cell{
      char: @handle_cols,
      fg: pal.active_line_number,
      bg: pal.bg
    })
  end

  ## The tree

  # The file tree (ADR-0034 §5): a title row, then the rows, with a divider on its right edge, all
  # on the palette's `panel`.
  defp draw_tree(screen, nil, _state, _reads), do: screen

  defp draw_tree(screen, %Rect{w: w, h: h}, %State{} = state, reads) do
    %Theme{palette: pal} = state.theme
    focused? = state.focus == :tree
    inner = max(w - 1, 0)
    hint = if focused?, do: " a d r · Enter ", else: ""

    title =
      "── files " <> String.duplicate("─", max(inner - 9 - Geex.Text.length(hint), 0)) <> hint

    screen =
      screen
      |> Screen.fill_rect(0, 0, w, h, %Cell{char: " ", fg: pal.fg, bg: pal.panel})
      |> Screen.draw_text(0, 0, Width.clip(title, inner), %Cell{
        fg: pal.line_number,
        bg: pal.panel
      })

    screen =
      Enum.reduce(0..(h - 1)//1, screen, fn row, acc ->
        Screen.draw_text(acc, inner, row, "│", %Cell{fg: pal.line_number, bg: pal.panel})
      end)
      # Its handle (ADR-0039 step 3): drag the edge to resize.
      |> Screen.draw_text(inner, div(h, 2), @handle_cols, %Cell{
        fg: pal.active_line_number,
        bg: pal.panel
      })

    rows = state.tree.rows
    n = max(h - 1, 0)

    if rows == [] do
      empty = if state.tree.reading, do: "reading…", else: "no files"

      Screen.draw_text(screen, 1, 1, Width.clip(empty, inner - 1), %Cell{
        fg: pal.line_number,
        bg: pal.panel
      })
    else
      sel = min(state.tree.sel, length(rows) - 1)
      start = state.tree.top
      {open, current} = tab_files(state, reads)

      rows
      |> Enum.with_index()
      |> Enum.slice(start, n)
      |> Enum.with_index(1)
      |> Enum.reduce(screen, fn {{row, i}, y}, acc ->
        picked? = i == sel and focused?
        open? = not row.dir? and MapSet.member?(open, row.path)

        # A name's colour is what git says of it (ADR-0060), picked or not. Else the picked row is in
        # the accent, as the edits pane's is, and a folder is dim.
        fg =
          case Marks.of(state.tree.marks, row.path) do
            :changed -> pal.changed
            :new -> pal.new
            nil when picked? -> pal.accent
            nil -> if(row.dir?, do: pal.line_number, else: pal.fg)
          end

        # The current tab's file is in bold.
        bold = if open? and row.path == current, do: [:bold], else: []
        bg = if picked?, do: pal.picked, else: pal.panel
        cell = %Cell{fg: fg, bg: bg, attrs: if(picked?, do: bold ++ pal.mark, else: bold)}

        # A folder's arrow, or the dot of a file that is open in a tab.
        mark =
          cond do
            row.dir? -> if(row.open?, do: "▾ ", else: "▸ ")
            open? -> "• "
            true -> "  "
          end

        indent = String.duplicate("  ", row.depth)

        name =
          row.name <> if(row.dir?, do: "/", else: "") <> if(row[:link?], do: " ↗", else: "")

        acc =
          acc
          |> Screen.fill_rect(0, y, inner, 1, %{cell | char: " "})
          |> Screen.draw_text(0, y, Width.clip(indent <> mark <> name, inner), cell)

        # The dot is in the accent, but on the picked row, all in one colour.
        dot = 2 * row.depth

        if open? and not picked? and dot < inner,
          do: Screen.draw_text(acc, dot, y, "•", %{cell | fg: pal.accent}),
          else: acc
      end)
    end
  end

  # The files open in a tab of any pane, as the tree's rows name them (relative to its root), and
  # the current tab's.
  defp tab_files(%State{} = state, %Reads{root: root, files: files}) do
    rel = fn pid ->
      case files[pid] do
        %{path: path} when is_binary(path) and is_binary(root) -> Path.relative_to(path, root)
        _ -> nil
      end
    end

    open =
      for {_id, pane} <- state.panes.panes,
          tab <- pane.tabs,
          path = rel.(tab.buffer),
          into: MapSet.new(),
          do: path

    current =
      case Panes.current(state.panes) do
        %{buffer: pid} -> rel.(pid)
        _ -> nil
      end

    {open, current}
  end

  ## The band: the edits pane or a command's output

  # The band under the editor: the output pane while one is open, else the edits pane. On the palette's
  # `panel`, as the tree is.
  defp draw_band(screen, nil, _state, _reads), do: screen

  defp draw_band(screen, rect, %State{output: %Output{}} = state, reads),
    do: draw_output_pane(screen, rect, state, reads.now)

  defp draw_band(screen, rect, %State{} = state, reads),
    do: draw_edits_pane(screen, rect, state, reads.entries)

  # The output pane (ADR-0042): a title row with the command and how it is going, then its
  # lines, the highlighted one tinted while the pane has focus.
  defp draw_output_pane(
         screen,
         %Rect{x: x, y: y, w: w, h: h},
         %State{theme: %Theme{palette: pal}, output: out} = state,
         now
       ) do
    focused? = state.focus == :output

    hint =
      cond do
        state.shell && state.shell.kind == :show ->
          " Ctrl-G stops "

        focused? and Output.links?(out) ->
          " Enter opens · #{Bindings.key_name(state.keys, :next_match)} next · ! again · q closes "

        focused? ->
          " Enter opens · ! again · q closes "

        true ->
          " Alt+> "
      end

    head = "── " <> Output.title(out, now) <> " "
    rule = String.duplicate("─", max(w - Width.string(head) - Geex.Text.length(hint), 0))

    screen =
      screen
      |> Screen.fill_rect(x, y, w, h, %Cell{char: " ", fg: pal.fg, bg: pal.panel})
      |> Screen.draw_text(x, y, Width.clip(head <> rule <> hint, w), %Cell{
        fg: pal.line_number,
        bg: pal.panel
      })
      |> draw_band_handle({x, y, w}, Width.string(head), Geex.Text.length(hint), pal)

    top = Output.first_row(out)

    out
    |> Output.rows(h - 1)
    |> Enum.with_index()
    |> Enum.reduce(screen, fn {text, i}, acc ->
      row = y + 1 + i
      selected? = focused? and out.top + i == out.sel
      {fg, bg} = if selected?, do: {pal.accent, pal.picked}, else: {pal.fg, pal.panel}
      attrs = if selected?, do: pal.mark, else: []

      acc
      |> Screen.fill_rect(x, row, w, 1, %Cell{char: " ", fg: fg, bg: bg, attrs: attrs})
      |> Screen.draw_text(x, row, Width.clip(text, w), %Cell{fg: fg, bg: bg, attrs: attrs})
      |> draw_output_link({x, row, w}, out, top + i, text, %Cell{bg: bg, attrs: attrs}, pal)
    end)
  end

  # A line's link (where the resolver found it points, ADR-0042's 2026-11-23 amendment),
  # underlined in the accent over the row just drawn.
  defp draw_output_link(screen, {x, row, w}, out, i, text, %Cell{} = base, pal) do
    with %{at: at, len: len} <- Output.link(out, i),
         {c0, _c1} when c0 < w <- Output.link_cols(out, i) do
      link = text |> binary_part(at, len) |> Width.clip(w - c0)
      attrs = Enum.uniq(base.attrs ++ [:underline])
      Screen.draw_text(screen, x + c0, row, link, %Cell{base | fg: pal.accent, attrs: attrs})
    else
      _ -> screen
    end
  end

  # The band's handle (ADR-0038 §6), on the edits pane's and the output pane's title row: drag
  # the row to resize. At the band's centre, so focusing the pane (a click on the title does) and
  # its longer hint don't move it from under the pointer; kept within the rule, between the
  # title's `name_w` columns and the hint's `hint_w`, when the band is too narrow.
  defp draw_band_handle(screen, {x, y, w}, name_w, hint_w, pal) do
    rule = max(w - name_w - hint_w, 0)
    glyph_w = Width.string(@handle_rows)
    mid = (x + div(w - glyph_w, 2)) |> max(x + name_w) |> min(x + name_w + rule - glyph_w)

    if rule >= glyph_w,
      do:
        Screen.draw_text(screen, mid, y, @handle_rows, %Cell{
          fg: pal.active_line_number,
          bg: pal.panel
        }),
      else: screen
  end

  # The edits pane (ADR-0034 §6): a title row, then the entries, the highlighted one tinted
  # while the pane has focus (`draw_band/4` draws nothing when it isn't shown).
  defp draw_edits_pane(
         screen,
         %Rect{x: x, y: y, w: w, h: h},
         %State{theme: %Theme{palette: pal}} = state,
         entries
       ) do
    focused? = state.focus == :edits
    hint = if focused?, do: " Enter opens · Esc back ", else: " Alt+> "
    title = "── edits " <> String.duplicate("─", max(w - 9 - Geex.Text.length(hint), 0)) <> hint

    screen =
      screen
      |> Screen.fill_rect(x, y, w, h, %Cell{char: " ", fg: pal.fg, bg: pal.panel})
      |> Screen.draw_text(x, y, Width.clip(title, w), %Cell{fg: pal.line_number, bg: pal.panel})

    screen = draw_band_handle(screen, {x, y, w}, 9, Geex.Text.length(hint), pal)

    if entries == [] do
      Screen.draw_text(screen, x + 2, y + 1, Width.clip("no edits yet", w - 2), %Cell{
        fg: pal.line_number,
        bg: pal.panel
      })
    else
      sel = min(state.edits_sel, length(entries) - 1)
      who_at = EditsPane.who_at(entries, w)

      entries
      |> EditsPane.lines(w, h - 1, sel, focused?, state.edits_view.top)
      |> Enum.with_index(y + 1)
      |> Enum.reduce(screen, fn {{text, entry, selected?}, row}, acc ->
        {bg, attrs} =
          if selected? and focused?, do: {pal.picked, pal.mark}, else: {pal.panel, []}

        # Focused, the highlighted entry is in the accent on the picked row's bar, a "disk is
        # newer" one too. With the terminal theme's reverse video (its background unknown) the
        # accent becomes the bar itself, which still reads as one.
        fg =
          cond do
            selected? and focused? -> pal.accent
            entry.kind == :behind -> pal.cursor
            true -> pal.fg
          end

        acc
        |> Screen.fill_rect(x, row, w, 1, %Cell{char: " ", fg: fg, bg: bg, attrs: attrs})
        |> Screen.draw_text(x, row, Width.clip(text, w), %Cell{fg: fg, bg: bg, attrs: attrs})
        |> agent_who(entry, who_at, {x, row, w}, selected? and focused?, state.theme)
      end)
    end
  end

  # An agent's row: its who column in the session's colour, the colour of its `▌` marks
  # (2026-11-13). The highlighted row keeps the accent, so the bar still reads as one.
  defp agent_who(screen, %{row: %{who: {:agent, _} = who}}, {col, n}, at, highlit?, theme) do
    {x, row, w} = at

    case {highlit?, Theme.agent_colour(theme, who)} do
      {false, colour} when colour != nil ->
        Enum.reduce(col..(min(col + n, w) - 1)//1, screen, fn dx, acc ->
          Screen.set_cell(acc, x + dx, row, %{Screen.get_cell(acc, x + dx, row) | fg: colour})
        end)

      _ ->
        screen
    end
  end

  defp agent_who(screen, _entry, _who_at, _at, _highlit?, _theme), do: screen
end
