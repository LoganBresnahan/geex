defmodule Geex.Highlight.Paint do
  @moduledoc """
  Resolve highlight spans + a theme into per-byte styles, and project them onto a
  `Geex.Screen` ([ADR-0022](../../../doc/adr/0022-capability-reactor.md) display
  side / [ADR-0023](../../../doc/adr/0023-theming-and-extension-loading.md)).

  Spans can overlap (an `escape` inside a `string`; a `string.special.key` over a
  `string`). `styles/2` paints **widest span first**, so a narrower — more
  specific — span wins its bytes; equal-width ties go to the more-dotted (more
  specific) capture. The same resolution backs both the terminal-string render
  (`Geex.Ansi`) and the on-screen cell render here.
  """

  alias Geex.{Cell, Screen, Selection, Theme, Width}
  alias Geex.Theme.Style

  @typedoc "Highlight spans, alone or with the byte ranges of a background (ADR-0056)."
  @type highlight ::
          [Geex.Highlight.Span.t()]
          | %{spans: [Geex.Highlight.Span.t()], ranges: [{non_neg_integer(), non_neg_integer()}]}

  @doc """
  A map of `byte offset => Style` for `spans` under `theme`. Unstyled bytes are
  simply absent (the caller uses the theme's default foreground there).
  """
  @spec styles(Theme.t(), [Geex.Highlight.Span.t()]) :: %{non_neg_integer() => Style.t()}
  def styles(%Theme{} = theme, spans), do: styles(theme, spans, [{0, :infinity}])

  # The same, for the bytes in the `[from, to)` ranges only: a frame needs the bytes it shows,
  # not the whole file's (ADR-0035), nor the whole of a long line (BUG-13). Precedence is
  # decided by each span's whole width, so a span clamped to a range still loses to a narrower
  # one, as it does unclamped.
  defp styles(theme, spans, ranges) do
    within = fn span, {from, to} ->
      span.end_byte > from and (to == :infinity or span.start_byte < to)
    end

    spans
    |> Enum.filter(fn span -> Enum.any?(ranges, &within.(span, &1)) end)
    |> Enum.map(fn span -> {span, Theme.style_for(theme, span.capture)} end)
    |> Enum.reject(fn {_span, style} -> is_nil(style) end)
    |> Enum.sort_by(fn {span, _style} ->
      {-(span.end_byte - span.start_byte), dot_count(span.capture)}
    end)
    |> Enum.reduce(%{}, fn {span, style}, acc ->
      Enum.reduce(ranges, acc, fn {from, to}, acc ->
        first = max(span.start_byte, from)
        last = if to == :infinity, do: span.end_byte, else: min(span.end_byte, to)
        Enum.reduce(first..(last - 1)//1, acc, &Map.put(&2, &1, style))
      end)
    end)
  end

  @doc """
  Project `text` highlighted by `spans` under `theme` onto a `w`×`h` `Geex.Screen`,
  scrolled down by `scroll` rows (the first visible buffer line), inset from the left by
  `x0` columns (the line-number gutter — text begins at column `x0`), and scrolled right
  by `hscroll` display columns (the first `hscroll` columns of each line are off-screen).

  Splits on `\n` into lines — the **same split `Geex.Buffer.Doc` uses**, so a `\r` is
  ordinary line content at its Doc column (a CRLF line's `\r` is *not* folded into a `\r\n`
  terminator grapheme), and Paint's column model matches the cursor's and a selection's.
  Each line is then walked grapheme by grapheme, tracking the byte offset (so multibyte
  characters map to the right span — the `\n` between lines is the one byte that keeps these
  offsets aligned with the original text) and the line's **virtual column** (its display
  column had nothing scrolled, starting at `x0`). Each grapheme's screen column is
  `virtual − hscroll`; it advances the virtual column by the grapheme's **display width**
  ([`Geex.Width`](`Geex.Width`)) — a wide glyph takes two, a zero-width one (a combining
  mark, or a `\r`) none. The **whole pane is filled with the theme's editor background**
  first, then glyphs overlay it — so blank lines and the gaps after short lines carry the
  theme background. The `x0` gutter columns are left as background for the caller to draw
  over. Text is clipped to the rect `[x0, w)`: the right edge by `Geex.Screen`, the **left
  edge here** (a grapheme scrolled past `x0` is dropped; a wide glyph straddling `x0` — its
  lead scrolled off, its second column visible — shows a blank in that column).

  When a `selection` is given, each selected grapheme's cell takes the palette's selection
  background, and a line whose **trailing newline** falls inside the selection (an interior
  line of a multi-line span) has the run from its content end to the right edge filled with
  the selection background too — so a spanned line reads as fully selected rather than
  stopping ragged at its last glyph.

  `found` is a search's matches (`Geex.Search`'s packed set, ADR-0053) or `nil`: the cells of a
  match on screen take the palette's `search` background (underlined where it has none), under
  the selection, which is drawn over them. Each row reads only its own window of the set
  (`Geex.Search.on_line/4`), so a line of a million matches costs its row.

  `spans` may also be `%{spans: spans, ranges: ranges}` (or a function giving that): `ranges` are
  byte ranges drawn on the palette's `typescript` background (ADR-0056 §4), sorted, the same
  range possibly listed again by a later window. A character in one gets that background under
  its syntax colour, unless its syntax style has a background of its own; a line's leading spaces
  and tabs and the space past its end stay unmarked, so the background follows the text. Search
  matches and the selection draw over it. A palette with no `typescript` colour draws none.
  """
  @spec to_screen(
          String.t(),
          highlight() | ([{non_neg_integer(), non_neg_integer()}] -> highlight()),
          Theme.t(),
          non_neg_integer(),
          non_neg_integer(),
          non_neg_integer(),
          non_neg_integer(),
          non_neg_integer(),
          Selection.t() | nil,
          pos_integer(),
          binary() | nil
        ) ::
          Screen.t()
  def to_screen(
        text,
        spans,
        %Theme{} = theme,
        w,
        h,
        scroll \\ 0,
        x0 \\ 0,
        hscroll \\ 0,
        selection \\ nil,
        tab \\ 2,
        found \\ nil
      )
      when is_binary(text) and w >= 0 and h >= 0 and scroll >= 0 and x0 >= 0 and hscroll >= 0 do
    # Only the rows on screen are walked, sliced out of the text by their byte offsets (one
    # native scan for the newlines), and of each row only the graphemes that can show, from the
    # horizontal scroll to the pane's right edge (BUG-13: a 2 MB line costs its 100 columns, not
    # its 2 million characters). Only the spans over those bytes are resolved: a frame costs
    # what the screen shows, not what the file holds (ADR-0035).
    windows = windows(text, scroll, h, max(w - x0, 0), hscroll, tab)
    # Fetched by window, a span comes once per window it crosses, and the windows' answers in any
    # order. Sorted by start (stable), as the highlighter lists them, every copy sits beside the
    # span's place in the whole list, so an equal-width tie goes where the whole list sends it
    # (`styles/3`'s sort is stable, and a later copy only overwrites what it already set).
    {spans, marked} =
      if is_function(spans, 1) do
        {spans, marked} = split(spans.(ranges(windows)))
        {Enum.sort_by(spans, & &1.start_byte), marked}
      else
        split(spans)
      end

    ts_bg = theme.palette.typescript
    # A window lists a range it shares with the one before again.
    marked = if ts_bg, do: marked |> Enum.uniq() |> Enum.sort(), else: []

    by_byte = styles(theme, spans, ranges(windows))
    fg = theme.palette.fg
    bg = theme.palette.bg
    sel_bg = theme.palette.selection
    # Reverse video for the selection when the palette has no colour for it (ADR-0040 §1).
    sel_attrs = theme.palette.mark
    found_cell = found_style(theme.palette.search)

    # Paint the whole pane with the theme's editor background first, then overlay
    # the glyphs — so blank lines, the gaps after short lines, and the area below
    # the buffer all show the theme background, not the terminal's default.
    base = Screen.fill_rect(Screen.new(w, h), 0, 0, w, h, %Cell{char: " ", fg: fg, bg: bg})

    # Each row's graphemes carry their byte (for the spans), their column (so a
    # `Geex.Selection`, in caret coordinates, tints the right cells) and their display column.
    Enum.reduce(windows, base, fn %{row: row, byte0: byte0} = win, screen ->
      sy = row - scroll
      marks = found_on(found, row, win.graphemes)
      {row_marked, indent} = marked_on(marked, win)

      screen =
        Enum.reduce(win.graphemes, screen, fn {g, byte, col, v, wd}, screen ->
          style = style_at(by_byte, byte0 + byte, byte_size(g))
          cell = cell_for(g, style, fg, bg)

          cell =
            if byte >= indent and marked_at?(row_marked, byte0 + byte, byte_size(g)),
              do: under(cell, style, ts_bg),
              else: cell

          cell = if found_at?(marks, col), do: found_cell.(cell), else: cell

          cell =
            if selected?(selection, row, col),
              do: %{cell | bg: sel_bg, attrs: cell.attrs ++ sel_attrs},
              else: cell

          place(screen, x0 + v - hscroll, sy, cell, wd, x0)
        end)

      # A multi-line selection covers this line's *newline* (the EOL caret {row, len} is in
      # range): tint the trailing run from the content end to the right edge so the spanned
      # line reads as fully selected, not ragged. The last buffer line has no newline, so its
      # EOL caret is never `< end` — this never fires there. A line that runs past the right
      # edge has no run to tint.
      case win.end do
        {len, end_v} ->
          if selected?(selection, row, len) do
            fill_eol(screen, sy, max(x0 + end_v - hscroll, x0), w, %Cell{
              char: " ",
              fg: fg,
              bg: sel_bg,
              attrs: sel_attrs
            })
          else
            screen
          end

        :past_edge ->
          screen
      end
    end)
  end

  @doc """
  The byte ranges of `text` a frame paints, scrolled down by `scroll` rows and right by
  `hscroll` display columns, `cols` text columns wide, `h` rows high: for each row the bytes of
  the graphemes that can show (a wide glyph straddling the left edge among them: it shows its
  second half), adjacent rows' ranges merged. What a frame needs highlighted.

      iex> Geex.Highlight.Paint.visible_ranges("ab\\ncdefgh\\ni", 0, 3, 3, 2)
      [{2, 2}, {5, 8}, {11, 11}]
  """
  @spec visible_ranges(
          String.t(),
          non_neg_integer(),
          non_neg_integer(),
          non_neg_integer(),
          non_neg_integer(),
          pos_integer()
        ) :: [{non_neg_integer(), non_neg_integer()}]
  def visible_ranges(text, scroll, h, cols, hscroll, tab \\ 2),
    do: ranges(windows(text, scroll, h, cols, hscroll, tab))

  # Each visible row's window: the graphemes from the first that draws into display column
  # `hscroll` or past it (so a wide glyph or a tab straddling the left edge, which shows its
  # second half) to the last that starts before `hscroll + cols`, as `{grapheme, byte, col, vcol, width}` (byte and
  # column within the line, vcol from the line's start), and how the row ends: `{len, vcol}`
  # when the line ends on screen, `:past_edge` when it runs on past the right edge.
  defp windows(text, scroll, h, cols, hscroll, tab) do
    {lines, first_byte, _last} = visible_lines(text, scroll, h)

    {windows, _byte} =
      Enum.map_reduce(lines, first_byte, fn {line, row}, byte0 ->
        {b, col, v} = Width.seek(line, {:vcol, hscroll}, tab)
        {graphemes, ending} = walk(line, b, col, v, hscroll + cols, tab, [])
        from = if graphemes == [], do: b, else: elem(hd(graphemes), 1)
        to = window_end(line, graphemes, ending, b)

        {%{
           row: row,
           byte0: byte0,
           line: line,
           graphemes: graphemes,
           end: ending,
           bytes: {from, to}
         }, byte0 + byte_size(line) + 1}
      end)

    windows
  end

  defp walk(line, b, col, v, stop, tab, acc) do
    case Geex.Text.next_grapheme(binary_part(line, b, byte_size(line) - b)) do
      nil ->
        {Enum.reverse(acc), {col, v}}

      {_g, _rest} when v >= stop ->
        {Enum.reverse(acc), :past_edge}

      {g, _rest} ->
        wd = Width.advance(g, v, tab)
        walk(line, b + byte_size(g), col + 1, v + wd, stop, tab, [{g, b, col, v, wd} | acc])
    end
  end

  defp window_end(line, [], {_len, _v}, _b), do: byte_size(line)
  defp window_end(_line, [], :past_edge, b), do: b

  defp window_end(line, graphemes, ending, _b) do
    {g, byte, _col, _v, _wd} = List.last(graphemes)
    if ending == :past_edge, do: byte + byte_size(g), else: byte_size(line)
  end

  # The windows' byte ranges in the text, adjacent ones merged.
  defp ranges(windows) do
    windows
    |> Enum.map(fn %{byte0: byte0, bytes: {from, to}} -> {byte0 + from, byte0 + to} end)
    |> Enum.reduce([], fn
      {from, to}, [{f, t} | rest] when from <= t + 1 -> [{f, max(to, t)} | rest]
      range, acc -> [range | acc]
    end)
    |> Enum.reverse()
  end

  @doc """
  The lines from row `scroll` on, at most `h` of them, as `{line, row}`, with the byte range
  they cover in `text`: `{lines, first_byte, end_byte}`, where `end_byte` is past the last
  shown line. Lines split on `\n` only, as `Geex.Buffer.Doc` splits them.

      iex> Geex.Highlight.Paint.visible_lines("a\\nbb\\nccc\\nd", 1, 2)
      {[{"bb", 1}, {"ccc", 2}], 2, 8}
      iex> Geex.Highlight.Paint.visible_lines("a\\n", 1, 5)
      {[{"", 1}], 2, 2}
      iex> Geex.Highlight.Paint.visible_lines("a", 3, 5)
      {[], 1, 1}
  """
  @spec visible_lines(String.t(), non_neg_integer(), non_neg_integer()) ::
          {[{String.t(), non_neg_integer()}], non_neg_integer(), non_neg_integer()}
  def visible_lines(text, scroll, h) do
    # Every line's start: 0, then one past each newline.
    starts = List.to_tuple([0 | for({at, 1} <- :binary.matches(text, "\n"), do: at + 1)])
    count = tuple_size(starts)
    size = byte_size(text)
    rows = Enum.to_list(scroll..min(scroll + h - 1, count - 1)//1)
    line_end = fn row -> if row + 1 < count, do: elem(starts, row + 1) - 1, else: size end

    lines =
      for row <- rows do
        start = elem(starts, row)
        {binary_part(text, start, line_end.(row) - start), row}
      end

    case rows do
      [] -> {[], size, size}
      [first | _] -> {lines, elem(starts, first), line_end.(List.last(rows))}
    end
  end

  # Tint screen-row `sy` from column `sx` to the right edge `w` with `cell` — the selection
  # fill for a line whose newline is selected. A no-op above the viewport or once the content
  # already reaches the edge; `Geex.Screen` drops any cell below it.
  defp fill_eol(screen, sy, sx, w, cell) when sy >= 0 and sx < w,
    do: Enum.reduce(sx..(w - 1)//1, screen, fn x, acc -> Screen.set_cell(acc, x, sy, cell) end)

  defp fill_eol(screen, _sy, _sx, _w, _cell), do: screen

  # A highlight given as spans alone, or as spans and background ranges.
  defp split(%{spans: spans, ranges: ranges}), do: {spans, ranges}
  defp split(spans) when is_list(spans), do: {spans, []}

  # The background ranges over a row's window, and how many bytes of leading spaces and tabs its
  # line has (unmarked, ADR-0056 §4). Counted only for a row a range reaches.
  defp marked_on([], _win), do: {[], 0}

  defp marked_on(marked, %{byte0: byte0, bytes: {from, to}, line: line}) do
    case for({s, e} <- marked, e > byte0 + from, s < byte0 + to, do: {s, e}) do
      [] ->
        {[], 0}

      row ->
        [{0, indent}] = Regex.run(~r/\A[ \t]*/, line, return: :index)
        {row, indent}
    end
  end

  defp marked_at?(row, byte, size), do: Enum.any?(row, fn {s, e} -> s < byte + size and e > byte end)

  # A cell in a range: the range's background, unless its syntax style has one of its own.
  defp under(cell, %Style{bg: own}, _ts_bg) when own != :default, do: cell
  defp under(cell, _style, ts_bg), do: %{cell | bg: ts_bg}

  # A search's matches on `row` within the columns its window shows.
  defp found_on(nil, _row, _graphemes), do: []
  defp found_on(_found, _row, []), do: []

  defp found_on(found, row, [{_, _, first, _, _} | _] = graphemes) do
    {_, _, last, _, _} = List.last(graphemes)
    Geex.Search.on_line(found, row, first, last + 1)
  end

  defp found_at?(marks, col), do: Enum.any?(marks, fn {_l, s, e} -> col >= s and col < e end)

  # How a match's cell changes: the palette's search background, or underlined without one.
  defp found_style(nil), do: fn cell -> %{cell | attrs: Enum.uniq([:underline | cell.attrs])} end
  defp found_style(colour), do: fn cell -> %{cell | bg: colour} end

  defp selected?(nil, _row, _col), do: false
  defp selected?(%Selection{} = sel, row, col), do: Selection.contains?(sel, {row, col})

  # Place a grapheme at screen column `x` on `row`, given its display width `wd` and the
  # left edge `x0` of the text rect (the gutter inset). `Geex.Screen.put_grapheme/4` handles
  # the **right** edge (a wide glyph in the last column is padded); this adds the **left**
  # edge that horizontal scroll needs:
  #   * zero-width grapheme — draw nothing;
  #   * lead at or past `x0` — normal placement (put_grapheme, right edge handled);
  #   * wide glyph straddling `x0` (lead at `x0-1`, second column at `x0`) — its left half is
  #     scrolled off, so its visible column shows a blank in the glyph's style;
  #   * anything fully left of `x0` — dropped.
  defp place(screen, _x, _row, _cell, 0, _x0), do: screen

  # A tab (roadmap item 18.7): blanks to its stop, in its style, each column clipped as one.
  defp place(screen, x, row, %Cell{char: "\t"} = cell, wd, x0) do
    Enum.reduce(0..(wd - 1)//1, screen, &place(&2, x + &1, row, %{cell | char: " "}, 1, x0))
  end

  defp place(screen, x, row, cell, _wd, x0) when x >= x0,
    do: elem(Screen.put_grapheme(screen, x, row, cell), 0)

  defp place(screen, x, row, cell, 2, x0) when x == x0 - 1,
    do: Screen.set_cell(screen, x0, row, %{cell | char: " "})

  defp place(screen, _x, _row, _cell, _wd, _x0), do: screen

  # A grapheme can span several bytes; take the style of the first styled byte in
  # its range, so a span that begins mid-grapheme still colours the grapheme.
  defp style_at(by_byte, byte, size) do
    Enum.find_value(byte..(byte + size - 1)//1, fn b -> Map.get(by_byte, b) end)
  end

  defp cell_for(g, nil, fg, bg), do: %Cell{char: g, fg: fg, bg: bg}

  defp cell_for(g, %Style{} = s, fg, bg),
    do: %Cell{char: g, fg: pick(s.fg, fg), bg: pick(s.bg, bg), attrs: s.attrs}

  defp pick(:default, fallback), do: fallback
  defp pick(colour, _fallback), do: colour

  defp dot_count(capture), do: capture |> String.graphemes() |> Enum.count(&(&1 == "."))
end
