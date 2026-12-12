defmodule Geex.Loop.Viewport do
  @moduledoc """
  How a file pane looks onto its text: where the cursor lands, how far the pane scrolls to keep
  it in view, how wide the line-number gutter is and how far the text reaches. Pure. Drawing
  (`Geex.Loop.TextPane`), the scroll bars (`Geex.Loop.ScrollBar`) and a click
  (`Geex.Loop.Mouse`) all measure with these, so they agree on what is where.
  """

  alias Geex.Width

  @doc """
  The on-screen `{x, y}` of the buffer cursor. `cursor` is `{line, col}` in
  **grapheme** coordinates (Doc semantics); `x` accounts for **display width** (a
  wide glyph before the cursor shifts it by two — [`Geex.Width`](`Geex.Width`)) and
  `y` is the buffer line minus `scroll`. A tab before it runs to its stop, every `tab` columns
  (roadmap item 18.7).
  """
  @spec cursor_xy(
          String.t(),
          {non_neg_integer(), non_neg_integer()},
          non_neg_integer(),
          pos_integer()
        ) :: {non_neg_integer(), integer()}
  def cursor_xy(text, {line, col}, scroll, tab \\ 2) do
    # Measured up to the cursor only, an ASCII run by its bytes (`Width.seek/3`, BUG-13).
    {_byte, _col, x} = text |> line_at(line) |> Width.seek({:col, col}, tab)
    {x, line - scroll}
  end

  @doc """
  The width in columns of the line-number gutter for a text, or for its count of lines: enough
  digits for the highest line number (1-based), at least two, plus a one-column margin on each
  side. Grows as the file crosses a power of ten, so the numbers stay right-aligned.

      iex> Enum.map([1, 99, 100, 1000], &Geex.Loop.Viewport.gutter_width/1)
      [4, 4, 5, 6]
      iex> Geex.Loop.Viewport.gutter_width("one\\ntwo")
      4
  """
  @spec gutter_width(String.t() | pos_integer()) :: pos_integer()
  def gutter_width(text) when is_binary(text), do: text |> line_count() |> gutter_width()
  def gutter_width(lines), do: max(length(Integer.digits(lines)), 2) + 2

  @doc """
  How many lines `text` has: one more than its newlines, found natively, so no line is copied out
  (ADR-0035).
  """
  @spec line_count(String.t()) :: pos_integer()
  def line_count(text), do: length(:binary.matches(text, "\n")) + 1

  @doc "Line `line` of `text` (0-based), or `\"\"` past its end."
  @spec line_at(String.t(), integer()) :: String.t()
  def line_at(text, line), do: text |> String.split("\n") |> Enum.at(line, "")

  @doc """
  The viewport top (first visible buffer line) that keeps cursor `line` visible in
  a window of `h` rows, given the previous `scroll`. Keeps `scrolloff` rows of
  context between the cursor and the top/bottom edge: scrolls when the cursor comes
  within the margin, otherwise leaves the viewport put. The margin is clamped to
  half the window (so the top and bottom bands never cross) and the top of the file
  still pins `scroll` at 0 — near line 0 the cursor simply rides above the margin.
  """
  @spec scroll_for(non_neg_integer(), non_neg_integer(), non_neg_integer(), non_neg_integer()) ::
          non_neg_integer()
  def scroll_for(scroll, line, h, scrolloff \\ 0)

  def scroll_for(scroll, line, h, scrolloff) when h > 0 do
    margin = min(max(scrolloff, 0), div(h - 1, 2))

    cond do
      line - margin < scroll -> max(line - margin, 0)
      line + margin > scroll + h - 1 -> line + margin - h + 1
      true -> scroll
    end
  end

  def scroll_for(scroll, _line, _h, _scrolloff), do: scroll

  @doc """
  The widest display width among **all** lines of `text` — the horizontal extent the buffer
  can scroll to. Used (not the visible-only width) so the horizontal bar's presence and thumb
  size stay stable as you scroll *vertically*; only the thumb position tracks `hscroll`.
  """
  #
  # A line's display width is at most its byte length, so lines are measured longest (in
  # bytes) first, stopping at the first one shorter than the widest found: one line for ASCII
  # text, not every line each frame (ADR-0035).
  #
  # A tab can draw wider than its byte (roadmap item 18.7), so a line's bound is its byte length
  # plus `tab - 1` for each tab in it; with no tab in the text the bound is the byte length.
  @spec max_line_width(String.t(), pos_integer()) :: non_neg_integer()
  def max_line_width(text, tab) do
    size = byte_size(text)
    ends = for({at, 1} <- :binary.matches(text, "\n"), do: at) ++ [size]
    tabs = for({at, 1} <- :binary.matches(text, "\t"), do: at)

    {spans, _} =
      Enum.map_reduce(ends, {0, tabs}, fn stop, {start, tabs} ->
        {mine, rest} = Enum.split_while(tabs, &(&1 < stop))
        {{start, stop - start, stop - start + length(mine) * (tab - 1)}, {stop + 1, rest}}
      end)

    spans
    |> Enum.sort_by(&elem(&1, 2), :desc)
    |> Enum.reduce_while(0, fn {start, len, bound}, best ->
      if bound <= best,
        do: {:halt, best},
        else: {:cont, max(best, Width.line(binary_part(text, start, len), tab))}
    end)
  end
end
