defmodule Geex.Loop.PreviewPane do
  @moduledoc """
  A file pane showing a markdown preview ([ADR-0043](../../../doc/adr/0043-markdown-preview.md)):
  a header, then the rendered rows from the tab's scroll, and a scroll bar when they overflow.
  Pure. No gutter, marks or cursor.

  The pane's rows: the tab bar, drawn by the frame, the header, then the rendered rows. Its
  columns: one of padding by the border, the text, the scroll bar's. Drawing, scrolling and a
  click all read them here.
  """

  alias Geex.{Cell, Rect, Screen, Theme, Width}
  alias Geex.Loop.{Panes, Reads, ScrollBar, State, TabBar}
  alias Geex.Markdown.{Layout, Preview, Style}

  # What a cell can show of a style's attributes.
  @cell_attrs [:bold, :italic, :underline, :reverse, :dim, :strike]

  @doc "How many rendered rows the pane at `rect` shows."
  @spec text_rows(Rect.t()) :: non_neg_integer()
  def text_rows(%Rect{} = rect), do: max(rect.h - 2, 0)

  @doc "The columns of text the pane at `rect` has: the width its preview is laid out at."
  @spec text_width(Rect.t()) :: pos_integer()
  def text_width(%Rect{} = rect), do: max(rect.w - 2, 1)

  @doc """
  The rows `tab` draws and scrolls by, as its preview process sent them (`%{rows: rows, …}`): those
  its scroll indexes, else the last rows of any width (clipped or padded) until rows are applied to
  it (ADR-0035: one answer counts).
  """
  @spec rows(State.t(), Panes.preview_tab()) :: %{
          :rows => [Layout.row()],
          optional(atom()) => term()
        }
  def rows(%State{} = state, %{buffer: buf, rows_w: w}) do
    case state.previews[buf] do
      %{rows: %{^w => rows}} -> rows
      %{last: %{} = rows} -> rows
      _ -> %{rows: [], lines: %{}}
    end
  end

  @doc """
  The vertical bar of the pane at `rect`, over `rows` scrolled to `scroll`: in its last column,
  beside its text rows. It is drawn, and takes a press, while there are more rows than fit.
  """
  @spec bar(Rect.t(), [Layout.row()], non_neg_integer()) :: ScrollBar.t()
  def bar(%Rect{} = rect, rows, scroll) do
    %ScrollBar{
      axis: :v,
      x: rect.x + rect.w - 1,
      y: rect.y + 2,
      len: max(text_rows(rect), 1),
      content: length(rows),
      offset: scroll
    }
  end

  @doc "The link under display column `col` (0-based) of a row's `runs`, or `nil`."
  @spec href_at([{String.t(), [term()]}], integer()) :: String.t() | nil
  def href_at(runs, col) do
    Enum.reduce_while(runs, 0, fn {text, roles}, x ->
      w = Width.string(text)

      cond do
        col < x + w ->
          {:halt, Enum.find_value(roles, fn r -> match?({:href, _}, r) && elem(r, 1) end)}

        true ->
          {:cont, x + w}
      end
    end)
    |> case do
      href when is_binary(href) -> href
      _ -> nil
    end
  end

  @doc """
  The pane at `rect` showing the preview `tab`, on a screen of its own size, and the tab with its
  scroll kept within the rows. Rows carry roles and capture names; the theme colours them here
  (`Geex.Markdown.Style`).
  """
  @spec draw(State.t(), Reads.t(), Rect.t(), Panes.preview_tab()) ::
          {Screen.t(), Panes.preview_tab()}
  def draw(%State{theme: theme} = state, %Reads{} = reads, %Rect{} = rect, tab) do
    %Theme{palette: pal} = theme
    w = text_width(rect)
    h = text_rows(rect)
    %{rows: rows} = rows(state, tab)
    total = length(rows)
    scroll = tab.scroll |> min(max(total - h, 0)) |> max(0)
    blank = %Cell{char: " ", fg: pal.fg, bg: pal.bg}

    # The rows on a screen as wide as the text, so rows of another width (drawn until this tab's
    # own arrive) stop short of the scroll bar's column, a wide glyph at the edge included; set a
    # column in from the border, as the editor's text sits off its line numbers.
    text =
      rows
      |> Enum.drop(scroll)
      |> Enum.take(h)
      |> Enum.with_index()
      |> Enum.reduce(Screen.fill_rect(Screen.new(w, h), 0, 0, w, h, blank), fn {row, y}, acc ->
        draw_row(acc, row, y, w, theme)
      end)

    header = Width.clip(" " <> header(state, reads, tab.buffer), rect.w)
    bar = if total > h, do: bar(%{rect | x: 0, y: 0}, rows, scroll)

    screen =
      Screen.new(rect.w, rect.h)
      |> Screen.fill_rect(0, 0, rect.w, rect.h, blank)
      |> Screen.blit(text, 1, 2)
      |> ScrollBar.draw(bar, theme)
      |> Screen.draw_text(0, 1, header, %Cell{fg: pal.line_number, bg: pal.bg})

    {screen, %{tab | scroll: scroll}}
  end

  defp draw_row(screen, row, y, w, theme) do
    {screen, _x} =
      Enum.reduce(row.runs, {screen, 0}, fn run, {acc, x} ->
        {text, style} = Style.run(theme, run)

        if x >= w do
          {acc, x}
        else
          cell = %Cell{
            fg: style.fg,
            bg: style.bg,
            attrs: Enum.filter(style.attrs, &(&1 in @cell_attrs))
          }

          {Screen.draw_text(acc, x, y, text, cell), x + Width.string(text)}
        end
      end)

    screen
  end

  # The preview's header: the file, and when the preview isn't the buffer, why: `[+]` while the
  # buffer has unsaved edits, "behind" while the disk is ahead, or what the read or process says.
  defp header(%State{} = state, reads, buf) do
    file = reads.files[buf] || %{}
    status = get_in(state.previews, [buf, :status]) || :ok

    [
      TabBar.file_name(file[:path]),
      if(file[:dirty], do: "[+]"),
      if(file[:behind], do: "behind"),
      Preview.describe(status)
    ]
    |> Enum.reject(&is_nil/1)
    |> Enum.join(" · ")
  end
end
