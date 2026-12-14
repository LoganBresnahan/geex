defmodule Geex.Loop.Popup do
  @moduledoc """
  The popup over the minibuffer (ADR-0028 §3): what the command palette, the buffer list and the
  file finder list for what is typed, drawn on the rows directly above the input. Pure.

  The list reads top to bottom, the best match first; Alt+K moves the highlight *down on screen*
  toward the input, Alt+I up, as the editor's own keys do. It is on the palette's `panel`, as the input
  under it is and the file tree, the highlighted row on `picked`.
  """

  alias Geex.{Cell, Minibuffer, Screen, Theme, Width}
  alias Geex.Loop.State

  @modes [:palette, :buffers, :files]

  # The most rows shown at once; a longer list scrolls to keep the highlighted row in view.
  @rows 8

  @type candidate :: %{
          required(:name) => String.t(),
          required(:description) => String.t(),
          optional(atom()) => term()
        }

  @doc "The minibuffer modes that list candidates."
  @spec modes() :: [atom()]
  def modes, do: @modes

  @doc """
  Which of the candidates are shown, and where: `{start, rows, top}`, the first one's place in the
  list, how many rows, and the screen row of the first. The window scrolls so the highlighted row
  stays visible: once the selection passes the first page it rides the bottom. Drawing and a click
  both read it.
  """
  @spec window(State.t(), [candidate()]) ::
          {non_neg_integer(), non_neg_integer(), integer()}
  def window(%State{minibuffer: mb, h: h}, candidates) do
    count = length(candidates)
    rows = count |> min(@rows) |> min(max(h - 1, 0))
    start = mb.sel |> Kernel.-(rows - 1) |> max(0) |> min(max(count - rows, 0))
    {start, rows, h - 1 - rows}
  end

  @doc "Draw the popup over `screen`; nothing when the minibuffer is in another mode, or closed."
  @spec draw(Screen.t(), State.t(), [candidate()]) :: Screen.t()
  def draw(screen, %State{minibuffer: %Minibuffer{mode: mode} = mb} = state, candidates)
      when mode in @modes do
    {start, rows, top} = window(state, candidates)
    name_col = name_col(candidates, state.w)

    cond do
      candidates == [] ->
        draw_empty(screen, state)

      # No vertical room for even one candidate row (a degenerate ≤1-row terminal): draw nothing
      # rather than the empty hint, which would mislead.
      rows == 0 ->
        screen

      true ->
        candidates
        |> Enum.slice(start, rows)
        |> Enum.with_index()
        |> Enum.reduce(screen, fn {entry, i}, acc ->
          draw_row(acc, entry, top + i, start + i == mb.sel, state, name_col)
        end)
    end
  end

  def draw(screen, %State{}, _candidates), do: screen

  # Names line up at the longest one listed, plus two, up to half the width (ADR-0048 §3).
  defp name_col(candidates, w) do
    longest = candidates |> Enum.map(&Width.string(&1.name)) |> Enum.max(fn -> 0 end)
    min(longest + 2, max(div(w, 2), 1))
  end

  # One candidate row: its name, then from column `col` its description, dimmer so the name stands
  # out, on the palette's `panel`. Highlighted (the Enter target), it is on its `picked`, and the
  # description as bright as the name: a theme's dim colour can be the bar's own (Birds of
  # Paradise's is).
  defp draw_row(screen, entry, y, selected?, %State{w: w, theme: %Theme{palette: pal}}, col) do
    {name_fg, fg, bg, attrs} =
      if selected?,
        do: {pal.fg, pal.fg, pal.picked, pal.mark},
        else: {pal.active_line_number, pal.line_number, pal.panel, []}

    style = %Cell{fg: fg, bg: bg, attrs: attrs}

    screen
    |> Screen.fill_rect(0, y, w, 1, %{style | char: " ", fg: pal.fg})
    # A name longer than the column (a narrow terminal caps it at half the width) is clipped
    # to leave one space before its keys.
    |> Screen.draw_text(0, y, Width.clip(entry.name, col - 1), %{style | fg: name_fg})
    |> Screen.draw_text(col, y, Width.clip(entry.description, w - col), style)
  end

  # Nothing to list: a single dim hint row just above the input.
  defp draw_empty(screen, %State{w: w, h: h, theme: %Theme{palette: pal}} = state) do
    y = h - 2

    if y >= 0 do
      style = %Cell{fg: pal.line_number, bg: pal.panel}

      screen
      |> Screen.fill_rect(0, y, w, 1, %{style | char: " "})
      |> Screen.draw_text(0, y, Width.clip(empty_hint(state), w), style)
    else
      screen
    end
  end

  defp empty_hint(%State{minibuffer: %Minibuffer{mode: :buffers}}), do: "(no buffers match)"
  defp empty_hint(%State{minibuffer: %Minibuffer{mode: :palette}}), do: "(no commands match)"
  defp empty_hint(%State{tree: %{files: nil}}), do: "(reading the files…)"
  defp empty_hint(%State{finder: %{matching: {_, _}}}), do: "(searching…)"
  defp empty_hint(%State{}), do: "(no files match)"
end
