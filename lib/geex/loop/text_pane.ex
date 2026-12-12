defmodule Geex.Loop.TextPane do
  @moduledoc """
  A file pane showing a buffer: its highlighted text, the line-number gutter with an agent's marks
  (ADR-0032), the cursor's line, the selection, a search's matches and a revert's preview, the
  scroll bars, and grid mode's ruler and rules (ADR-0027). Pure: `draw/6` gives the pane on a screen
  of its own size, which `Geex.Loop.Frame` puts in its place.

  The pane's rows (ADR-0038): the tab bar, drawn by the frame, then the text, then the horizontal
  scroll bar's, kept even when no line is wider than the pane, so that the bar coming and going
  never moves the text. Grid mode's ruler takes the first text row.
  """

  alias Geex.{Cell, Rect, Screen, Selection, Theme}
  alias Geex.Buffer.Doc
  alias Geex.Highlight.Paint
  alias Geex.Loop.{Extent, Panes, Reads, ScrollBar, State, Viewport}

  # Rows of context kept between the cursor and the top/bottom of the viewport
  # (vim's `scrolloff`). A fixed default for now; a future per-user config knob
  # (ADR-0025). Clamped to half the window so the bands never cross.
  @scrolloff 3

  # Columns of context kept between the cursor and the left/right of the text area
  # (vim's `sidescrolloff`) — the horizontal analogue, applied via the same
  # `Viewport.scroll_for/4` along the column axis.
  @hscrolloff 8

  @doc """
  The pane at `rect` showing `tab`, whose buffer reads `view` (`Geex.Buffer.view/2`, the cursor in
  it): its screen, the tab with where it scrolled to, and the cursor's place on the frame, or
  `:hidden` when it is out of view. Only the `current?` pane shows the selection, a revert's
  preview and grid mode's ruler.
  """
  @spec draw(State.t(), Reads.t(), Rect.t(), Panes.source_tab(), map(), boolean()) ::
          {Screen.t(), Panes.source_tab(), {non_neg_integer(), non_neg_integer()} | :hidden}
  def draw(%State{theme: theme} = state, %Reads{} = reads, %Rect{} = rect, tab, view, current?) do
    %{doc: doc, cursor: {line, _} = cursor} = view
    %Extent{lines: total, widest: widest} = state.extents[tab.buffer]
    grid? = current? and state.minibuffer.mode == :grid
    top = if grid?, do: 1, else: 0
    h = max(rect.h - 2 - top, 0)
    # The rightmost column is the vertical scroll bar's while the buffer overflows the viewport;
    # the text then renders into a one-column-narrower area.
    vbar? = h > 0 and total > h
    w = rect.w - if(vbar?, do: 1, else: 0)

    # The scroll holds while the cursor stays where it was, even out of view: after the mouse
    # scrolled this tab or placed its cursor (ADR-0039), and after the pane changed size (the
    # edits pane shown, a split, the terminal resized), so its text stays where it was (BUG-33,
    # ADR-0039's 2026-12-11 amendment). A cursor that moves follows again, and a key that acts on
    # the text drops the hold (`Geex.Loop`'s `source_key/2`).
    size = {rect.w, rect.h}
    held? = held?(tab, cursor, size)
    scroll = if held?, do: tab.scroll, else: Viewport.scroll_for(tab.scroll, line, h, @scrolloff)

    # `text` (the view) and the overlay (Reactor.render) are read from two processes, so
    # painting assumes they are the same buffer version. A concurrent MCP/reconcile edit landing
    # between the two reads can briefly pair text@vN with spans@v(N+1); the overlay only ever
    # clips (Paint tolerates out-of-range spans) and the change's own repaint corrects it.
    # Only the spans over what the frame shows: the paint asks for the byte ranges it draws, once
    # the horizontal scroll is final, so the reactor copies a screen's spans, not the file's
    # (ADR-0035), nor all of a long line's (BUG-13).
    {screen, {cx, cy}, hscroll} =
      paint(
        doc,
        &reads.spans.(tab.buffer, &1),
        theme,
        cursor,
        w,
        h,
        scroll,
        tab.hscroll,
        if(current?, do: state.selection),
        not held?,
        state.tab_size,
        State.shown_matches(state, tab.buffer, view)
      )

    gw = Viewport.gutter_width(total)
    text_w = max(w - gw, 0)

    vbar =
      if vbar?,
        do: %ScrollBar{axis: :v, x: rect.w - 1, y: 0, len: h, content: total, offset: scroll}

    # The horizontal bar's row is kept, and themed, even with no bar.
    hbar_y = rect.h - 2

    hbar =
      if text_w > 0 and widest > text_w,
        do: %ScrollBar{
          axis: :h,
          x: gw,
          y: hbar_y,
          len: text_w,
          content: widest,
          offset: hscroll
        }

    screen =
      screen
      # Who wrote the rows shown, from the buffer: the screen's rows, not the file's (BUG-38).
      |> agent_marks(reads.blame.(tab.buffer, scroll, h), 0, h, theme)
      |> revert_marks(if(current?, do: revert_lines(state), else: []), scroll, h, gw, w, theme)
      |> Screen.resize(rect.w, rect.h)
      |> ScrollBar.draw(vbar, theme)
      # Shift the text + scroll bar down past the reserved ruler row, then paint the
      # contextual grid chrome over the now-vacant top row + the text region.
      |> Screen.translate_y(top)
      |> draw_ruler(grid?, gw, text_w, hscroll, theme)
      |> draw_grid_lines(grid?, gw, text_w, h, top, hscroll, theme)
      |> Screen.fill_rect(0, hbar_y, rect.w, 1, %Cell{
        char: " ",
        fg: theme.palette.fg,
        bg: theme.palette.bg
      })
      |> ScrollBar.draw(hbar, theme)
      # Down one more, under the tab bar.
      |> Screen.translate_y(1)

    at =
      case cursor_target(rect.w, h, cx, cy, gw) do
        {x, y} -> {x + rect.x, y + top + 1 + rect.y}
        :hidden -> :hidden
      end

    # The current tab's cursor is Session's; keep a copy, for when Session moves on without the
    # loop (an outside open). A scroll held for the pane's new size stays held at the next frame.
    hold = if held?, do: {cursor, size}

    tab = %{
      tab
      | scroll: scroll,
        hscroll: hscroll,
        cursor: cursor,
        hold: hold,
        drawn: {cursor, size}
    }

    {screen, tab, at}
  end

  # Whether a file pane keeps its scroll this frame: its cursor is where the scroll was held (the
  # pane's size since doesn't matter), or the pane is drawn at a new size with its cursor where the
  # last frame left it. A tab never drawn (a new one, a split's copy) follows its cursor.
  defp held?(%{hold: {cursor, _held_at}}, cursor, _size), do: true

  defp held?(%{drawn: {cursor, drawn_at}}, cursor, size) when drawn_at != size, do: true

  defp held?(_tab, _cursor, _size), do: false

  @doc """
  The next `Geex.Screen`, the cursor's on-screen position, and the horizontal scroll, for
  the given inputs (the previous `hscroll` carries the column offset between frames).

  Reserves a **line-number gutter** of `Viewport.gutter_width/1` columns on the left: the text is
  painted inset by that width, the gutter drawn over the left columns (1-based logical line
  numbers, [ADR-0027](../../../doc/adr/0027-grid-command-addressing.md) — the number you read
  *is* the command grid's `y`). The text area `[gutter, w)` also scrolls **horizontally** to
  keep the cursor's column visible (the same `Viewport.scroll_for/4` along the column axis, with an
  `@hscrolloff` margin); the cursor's `x` is shifted by the gutter width and the horizontal
  scroll to match. Returns the resolved `hscroll` so the caller can persist it. With `follow?`
  false the given `hscroll` is kept even if the cursor is out of view (the mouse scrolled it,
  ADR-0039). `tab` is the tab size a tab character draws to (roadmap item 18.7). `spans` is the
  highlight spans (or `%{spans: …, ranges: …}`, with the TypeScript background's ranges,
  ADR-0056), or a function giving them for the byte ranges the frame paints
  (`Geex.Highlight.Paint.to_screen/11`). `found` is a search's matches to show (ADR-0053), or
  `nil`.
  """
  @spec paint(
          Doc.t(),
          Paint.highlight() | ([{non_neg_integer(), non_neg_integer()}] -> Paint.highlight()),
          Theme.t(),
          {non_neg_integer(), non_neg_integer()},
          non_neg_integer(),
          non_neg_integer(),
          non_neg_integer(),
          non_neg_integer(),
          Selection.t() | nil,
          boolean(),
          pos_integer(),
          binary() | nil
        ) ::
          {Screen.t(), {non_neg_integer(), integer()}, non_neg_integer()}
  def paint(
        doc,
        spans,
        %Theme{} = theme,
        {cursor_line, _} = cursor,
        w,
        h,
        scroll,
        hscroll \\ 0,
        selection \\ nil,
        follow? \\ true,
        tab \\ 2,
        found \\ nil
      ) do
    lines = Doc.line_count(doc)
    gw = Viewport.gutter_width(lines)
    text_w = max(w - gw, 0)
    {dcol, cy} = Viewport.cursor_xy(doc, cursor, scroll, tab)

    hscroll =
      if follow?, do: Viewport.scroll_for(hscroll, dcol, text_w, @hscrolloff), else: hscroll

    screen =
      doc
      |> Paint.to_screen(spans, theme, w, h, scroll, gw, hscroll, selection, tab, found)
      |> draw_gutter(lines, theme, h, scroll, gw, cursor_line)
      |> cursor_line_overlay(theme, w, cy, selection)

    {screen, {gw + dcol - hscroll, cy}, hscroll}
  end

  # The current-line tint and the selection are two background overlays; show the
  # cursor-line tint only when nothing is selected (Paint already drew the selection),
  # so the two never fight over the cursor's row.
  defp cursor_line_overlay(screen, _theme, _w, _cy, %Selection{}), do: screen

  # Only the cells on the editor's background take the tint: a search's matches keep theirs
  # (ADR-0053), so the match on the cursor's line still shows.
  defp cursor_line_overlay(screen, theme, w, cy, nil) when cy >= 0 do
    %{bg: bg, active_line_bg: tint} = theme.palette

    Enum.reduce(0..(w - 1)//1, screen, fn x, acc ->
      case Screen.get_cell(acc, x, cy) do
        %{bg: ^bg} = cell -> Screen.set_cell(acc, x, cy, %{cell | bg: tint})
        _ -> acc
      end
    end)
  end

  defp cursor_line_overlay(screen, _theme, _w, _cy, nil), do: screen

  # Draw the line-number gutter over the left `gw` columns: each visible text row gets
  # its 1-based logical line number, right-aligned, in the theme's line-number colour —
  # the cursor's line brightened (active_line_number). Rows past end-of-file keep the
  # background Paint already filled. (ADR-0027: this number is the command grid's `y`.)
  defp draw_gutter(screen, lines, %Theme{palette: pal}, h, scroll, gw, cursor_line) do
    digits = gw - 2

    Enum.reduce(0..(h - 1)//1, screen, fn row, acc ->
      line = scroll + row

      if line < lines do
        label = " " <> String.pad_leading(Integer.to_string(line + 1), digits) <> " "
        fg = if line == cursor_line, do: pal.active_line_number, else: pal.line_number
        Screen.draw_text(acc, 0, row, label, %Cell{fg: fg, bg: pal.bg})
      else
        acc
      end
    end)
  end

  # Hidden left of the text, too: a held scroll can leave the cursor's grapheme (a tab, a wide
  # glyph) starting under the gutter.
  defp cursor_target(w, h_text, x, y, gw) when x >= gw and x < w and y >= 0 and y < h_text,
    do: {x, y}

  defp cursor_target(_w, _h_text, _x, _y, _gw), do: :hidden

  # The x-axis **ruler** (ADR-0027 amendment) on the reserved top row: a spreadsheet-style
  # display-column header over the text columns `[gw, gw + text_w)`, locked to `hscroll`. Most
  # columns show their 1-based **display** column's units digit (`…789…`); every **tens** column
  # (a multiple of 10) shows its *tens* digit instead, brightened — so column 40 reads `4`, 45 is
  # five cells past it, and a two-digit `x` like `45` is legible at a glance rather than counting
  # 0-markers. (Past 99 the tens digit cycles: 100 → `0`, 110 → `1`.)
  defp draw_ruler(screen, false, _gw, _text_w, _hscroll, _theme), do: screen

  defp draw_ruler(screen, true, gw, text_w, hscroll, %Theme{palette: pal}) do
    screen =
      Screen.fill_rect(screen, 0, 0, gw + text_w, 1, %Cell{
        char: " ",
        fg: pal.line_number,
        bg: pal.bg
      })

    Enum.reduce(0..(text_w - 1)//1, screen, fn i, acc ->
      d = i + hscroll + 1
      tens? = rem(d, 10) == 0
      digit = if tens?, do: rem(div(d, 10), 10), else: rem(d, 10)
      fg = if tens?, do: pal.active_line_number, else: pal.line_number

      Screen.set_cell(acc, gw + i, 0, %Cell{
        char: Integer.to_string(digit),
        fg: fg,
        bg: pal.bg
      })
    end)
  end

  # The **grid-line overlay** (the user's marking aid): faint dotted vertical rules every 5th
  # display column across the text rows, the every-10th rules brightened (the accent colour) —
  # two-tone "multicoloured", palette-derived. Drawn only on **blank** cells (indent gaps, short-
  # line tails, empty lines) — indent-guide style, so a glyph is never overwritten; a wide glyph's
  # continuation cell (char "") is skipped too. The rule sits under its ruler tick (same column).
  defp draw_grid_lines(screen, false, _gw, _text_w, _h_text, _top, _hscroll, _theme), do: screen

  defp draw_grid_lines(screen, true, _gw, 0, _h_text, _top, _hscroll, _theme), do: screen

  defp draw_grid_lines(screen, true, gw, text_w, h_text, top, hscroll, %Theme{palette: pal}) do
    rows = top..(top + h_text - 1)//1

    Enum.reduce((hscroll + 1)..(hscroll + text_w)//1, screen, fn d, acc ->
      if rem(d, 5) == 0 do
        sx = gw + (d - 1 - hscroll)
        fg = if rem(d, 10) == 0, do: pal.cursor, else: pal.line_number

        Enum.reduce(rows, acc, fn row, acc2 ->
          if Screen.get_cell(acc2, sx, row).char == " ",
            do:
              Screen.set_cell(acc2, sx, row, %{Screen.get_cell(acc2, sx, row) | char: "┊", fg: fg}),
            else: acc2
        end)
      else
        acc
      end
    end)
  end

  @doc """
  Mark the gutter's left margin column with `▌` on each visible row whose line an agent last
  wrote (an attested write or an MCP edit), or a lighter `╎` when the credit is by time (the
  line changed while the agent's Bash call ran, ADR-0032's 2026-11-18 amendment), in that agent
  session's colour
  (`Geex.Theme.agent_colour/2`, 2026-11-13), so two sessions' lines tell apart at a glance and
  match their rows in the edits pane. The cell's background is kept, so the mark sits on the
  cursor-line tint too. Derived from the blame on every frame, so an edit, undo or late
  attestation moves or clears it.
  """
  @spec agent_marks(
          Screen.t(),
          [Geex.Blame.entry()],
          non_neg_integer(),
          non_neg_integer(),
          Theme.t()
        ) :: Screen.t()
  def agent_marks(screen, blame, scroll, h, %Theme{palette: pal} = theme) do
    blame
    |> Enum.slice(scroll, h)
    |> Enum.with_index()
    |> Enum.reduce(screen, fn
      {{{kind, who} = actor, _group}, row}, acc when kind in [:agent, :llm] ->
        fg = Theme.agent_colour(theme, actor) || pal.cursor
        char = if kind == :agent and Geex.Attest.while?(who), do: "╎", else: "▌"
        Screen.set_cell(acc, 0, row, %{Screen.get_cell(acc, 0, row) | char: char, fg: fg})

      _unmarked, acc ->
        acc
    end)
  end

  @doc """
  Tint the text of each visible row a revert's preview would change (`ranges`, 0-based inclusive
  line ranges, `Geex.Revert.lines/1`) with the selection's colour while its question is up
  (ADR-0033's 2026-11-18 amendment). Only cells on the editor's background or the current-line
  tint take it (the cursor's line is always one the revert changes), so a search's matches keep
  theirs. No ranges, no change.
  """
  @spec revert_marks(
          Screen.t(),
          [{non_neg_integer(), non_neg_integer()}],
          non_neg_integer(),
          non_neg_integer(),
          non_neg_integer(),
          non_neg_integer(),
          Theme.t()
        ) :: Screen.t()
  def revert_marks(screen, [], _scroll, _h, _gw, _w, _theme), do: screen

  def revert_marks(screen, ranges, scroll, h, gw, w, %Theme{palette: pal}) do
    for row <- 0..(h - 1)//1,
        line = scroll + row,
        Enum.any?(ranges, fn {first, last} -> line >= first and line <= last end),
        x <- gw..(w - 1)//1,
        reduce: screen do
      acc ->
        case Screen.get_cell(acc, x, row) do
          # The selection's colour, and its reverse video when the palette has none (ADR-0040 §1),
          # as Paint marks a selection.
          %{bg: bg} = cell when bg in [pal.bg, pal.active_line_bg] ->
            Screen.set_cell(acc, x, row, %{
              cell
              | bg: pal.selection,
                attrs: cell.attrs ++ pal.mark
            })

          _ ->
            acc
        end
    end
  end

  defp revert_lines(%State{asking: {:revert, _pid, %{lines: lines}, _info}}), do: lines

  defp revert_lines(_state), do: []
end
