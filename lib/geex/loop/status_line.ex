defmodule Geex.Loop.StatusLine do
  @moduledoc """
  The frame's bottom row: the status line, or the minibuffer over it while one is open. Pure.

  The status line names the current file, `[+]` for unsaved edits and whether the disk is ahead,
  then a save under way and the last notice; at its right end, who wrote the cursor's line when an
  agent did, and the cursor's `line:col`. With a preview current it has no author or place, since
  a preview has no cursor (ADR-0043 §1).
  """

  alias Geex.{Cell, Minibuffer, Screen, Search, Selection, Text, Theme, Width}
  alias Geex.Loop.{Reads, State, TabBar}

  # The mark for a buffer behind its file on disk; a click on it fast-forwards.
  @behind "behind disk (Alt+D)"

  @type cursor :: {non_neg_integer(), non_neg_integer()} | :hidden

  @doc """
  Draw the bottom row over `screen`, and give the frame's hardware cursor: `cursor` (the text's),
  or the input's place while the minibuffer is open.
  """
  @spec draw(Screen.t(), State.t(), Reads.t(), cursor()) :: {Screen.t(), cursor()}
  def draw(screen, %State{minibuffer: mb} = state, %Reads{active: view} = reads, cursor) do
    cond do
      Minibuffer.active?(mb) ->
        draw_minibuffer(screen, state)

      view == nil ->
        {draw_status(screen, state, label(state, nil) <> notice(state), ""), :hidden}

      State.preview_current?(state) ->
        {draw_status(screen, state, label(state, view) <> notice(state), ""), cursor}

      true ->
        left = label(state, view) <> notice(state)
        {draw_status(screen, state, left, place(state, reads, view)), cursor}
    end
  end

  @doc """
  The columns the status line has for a notice, with the buffer read as `view` (`nil`: none)
  current: those after what comes before it. The position, at the right end, gives way to it.
  """
  @spec room(State.t(), map() | nil) :: integer()
  def room(%State{w: w} = state, view), do: w - Width.string(" " <> label(state, view) <> "  ")

  # What comes before the notice.
  defp label(%State{}, nil), do: "[no buffer]"

  defp label(%State{} = state, view),
    do: head(state, view) <> if(State.preview_current?(state), do: "  preview", else: "")

  # On a reverse-video bar: theme-faithful, always readable. Reverse video, not fg and bg swapped:
  # the terminal theme's are both `:default` (ADR-0040).
  defp draw_status(screen, %State{w: w, h: h, theme: %Theme{palette: pal}}, left, right) do
    style = %Cell{fg: pal.fg, bg: pal.bg, attrs: [:reverse]}
    Screen.draw_text(screen, 0, h - 1, text(left, right, w), style)
  end

  @doc """
  The status line as one string of exactly `w` columns: `left` (the buffer label
  and any dirty marker) padded so `right` (`line:col`) sits flush against the right
  edge, each with a one-column margin from the edges. If the two segments together
  exceed `w` the string runs long and the renderer clips it at the screen edge — the
  right segment (the position) is the first to go.
  """
  @spec text(String.t(), String.t(), non_neg_integer()) :: String.t()
  def text(left, right, w) do
    l = " " <> left
    r = right <> " "
    # At least one space, so a long left segment (a notice) never runs into the position.
    pad = max(w - Width.string(l) - Width.string(r), 1)
    l <> String.duplicate(" ", pad) <> r
  end

  # The line's start: the file, `[+]`, behind, and the save under way. While a quit waits
  # on a save, its warning comes first: the line is clipped at its edge, and the warning is all
  # that stands before a forced exit, so the name, `[+]` and behind give way (the label ends with
  # the file's name; mod-verify's review: on 80 columns an ordinary name clipped it).
  defp head(%State{saving: %{quit: quit}} = state, _view) when quit != nil,
    do: String.trim_leading(saving_label(state))

  defp head(%State{} = state, view) do
    name(view) <> if(view[:behind], do: "  " <> @behind, else: "") <> saving_label(state)
  end

  defp name(view), do: TabBar.file_name(view.path) <> if(view.dirty, do: " [+]", else: "")

  defp notice(%State{notice: nil}), do: ""
  defp notice(%State{notice: notice}), do: "  " <> notice

  @doc """
  Whether column `x` of the status line, for the buffer read as `view`, is on the mark that its file
  changed on disk. Never while a quit waits on a save: the warning leads the line then, and the
  mark isn't drawn (mod-verify's review: a press on the warning fast-forwarded).
  """
  @spec on_behind?(State.t(), map(), integer()) :: boolean()
  def on_behind?(%State{saving: %{quit: quit}}, _view, _x) when quit != nil, do: false
  def on_behind?(%State{}, %{behind: behind}, _x) when behind in [nil, false], do: false

  def on_behind?(%State{}, view, x) do
    from = 1 + Width.string(name(view)) + 2
    x >= from and x < from + Width.string(@behind)
  end

  # The right end: a search's count, who wrote the cursor's line, and the cursor's place.
  defp place(%State{} = state, reads, %{cursor: {line, col}} = view) do
    buffer = State.current_buffer(state)

    [
      State.shown_matches(state, buffer, view) && search_count(state),
      author(reads.blame.(buffer, line, 1), 0),
      "#{line + 1}:#{col + 1}"
    ]
    |> Enum.reject(&is_nil/1)
    |> Enum.join("  ")
  end

  @doc """
  The status-line author of `line`, from who wrote each line (`Geex.Blame`): who last wrote
  it, when that was an agent. An attested write reads `✎ <harness>/<session>`, the session
  cut to 8 characters (the tag captAInHook writes into shell history), then the turn cut
  to 4. A credit by time adds ` · while <program>` (or the tool, with no program): the line
  changed while that call ran, which isn't a claim the call wrote it (ADR-0032's 2026-11-18
  amendment). An MCP edit reads `✎ llm/<model>`. `nil` for your own lines, lines as loaded, and
  unattested out-of-band writes (ADR-0032).
  """
  @spec author([Geex.Blame.entry()], non_neg_integer()) :: String.t() | nil
  def author(blame, line) do
    case Enum.at(blame, line) do
      {{:agent, %{harness: harness, session: session} = who}, _group} ->
        "✎ " <>
          harness <>
          "/" <>
          Text.slice(session, 0, 8) <>
          turn_label(who[:turn]) <>
          edited_by_you(who) <>
          while_label(who)

      {{:llm, model}, _group} ->
        "✎ llm/" <> to_string(model)

      _ ->
        nil
    end
  end

  defp turn_label(turn) when is_binary(turn), do: " · turn " <> Text.slice(turn, 0, 4) <> "…"
  defp turn_label(_turn), do: ""

  # You edited the agent's change in the permission prompt before accepting it (ADR-0034 §8).
  defp edited_by_you(%{user_modified: true}), do: " · edited by you"
  defp edited_by_you(_who), do: ""

  # A credit by time: changed while the call ran, not shown as written by it.
  defp while_label(%{during: during} = who) when is_binary(during),
    do: " · while " <> (who[:program] || during)

  defp while_label(_who), do: ""

  # The save under way once it has run a moment (`Geex.Loop`'s `@save_slow_ms`), and what a quit
  # waiting on it can do. What a quit can do comes first and the file last, short, so a narrow
  # status line clips the name, not the warning (mod-verify's review).
  defp saving_label(%State{saving: %{quit: :waiting} = saving}) do
    "  quits once saved (quit again cuts the save short; Esc: stay): saving " <>
      saving_names(saving) <> "…"
  end

  defp saving_label(%State{saving: %{quit: :now} = saving}) do
    "  leaving once written (cut short after #{div(State.cut_after_ms(), 1000)} s): writing " <>
      writing_name(saving) <> "…"
  end

  defp saving_label(%State{saving: %{quit: :shutdown} = saving}),
    do: "  leaving once saved (quit again cuts it short): saving #{writing_name(saving)}…"

  defp saving_label(%State{saving: %{slow: true} = saving}),
    do: "  saving #{saving_names(saving)}…"

  defp saving_label(%State{}), do: ""

  defp saving_names(%{paths: [path]}), do: Path.basename(path)
  defp saving_names(%{paths: paths}), do: "#{length(paths)} files"

  # The file being saved: the first one not answered yet.
  defp writing_name(%{paths: paths, results: results}) do
    done = Map.new(results)
    paths |> Enum.find(List.last(paths), &(not Map.has_key?(done, &1))) |> Path.basename()
  end

  # The minibuffer over the bottom row: the mode prompt + the typed input, on the
  # **active-line background** (the same tint the cursor's row gets) so
  # the input field reads as a focused, distinct surface, yet stays clearly different from the
  # reverse-video status bar it replaces.
  # The hardware cursor is at the input's, counted in display columns (a wide glyph before it
  # shifts it by two).
  defp draw_minibuffer(
         screen,
         %State{w: w, h: h, theme: %Theme{palette: pal}, minibuffer: mb} = state
       ) do
    {prompt, value, tail} = {Minibuffer.prompt(mb), Minibuffer.value(mb), prompt_tail(state)}
    {before, _after} = Text.split_at(value, mb.cursor)
    input = Width.string(prompt)
    stop = input + Width.string(value)
    cursor = input + Width.string(before)

    # What doesn't fit scrolls (BUG-43): the cursor in the middle of the row, or nearer its end
    # when the text ends there.
    left = (cursor - div(w, 2)) |> min(stop + Width.string(tail) + 1 - w) |> max(0)
    style = %Cell{fg: pal.fg, bg: pal.active_line_bg, attrs: pal.mark}

    screen =
      screen
      |> Screen.fill_rect(0, h - 1, w, 1, %{style | char: " "})
      |> Screen.draw_text(-left, h - 1, prompt, style)
      |> Screen.draw_text(input - left, h - 1, value, value_style(style, mb.fresh))
      |> Screen.draw_text(stop - left, h - 1, tail, style)

    {screen, {cursor - left, h - 1}}
  end

  # A pre-fill the first key replaces (`Minibuffer.prefill/2`) is drawn the other way round from
  # the row, as selected text reads: reversed, or plain where the row itself is reversed (the
  # terminal palette's `mark` when it doesn't know the terminal's background).
  defp value_style(style, false), do: style

  defp value_style(%Cell{attrs: attrs} = style, true) do
    reversed? = :reverse in attrs
    %{style | attrs: if(reversed?, do: List.delete(attrs, :reverse), else: [:reverse | attrs])}
  end

  # What follows the search's query in its prompt: the count, and "wrapped" (Q3); the prompt is
  # drawn over the status line, where the count otherwise shows.
  defp prompt_tail(%State{minibuffer: %Minibuffer{mode: :search} = mb} = state) do
    tail = [search_count(state), state.search.note] |> Enum.reject(&(&1 in [nil, ""]))
    if tail == [] or Minibuffer.value(mb) == "", do: "", else: "   " <> Enum.join(tail, " · ")
  end

  defp prompt_tail(%State{}), do: ""

  # "3 of 12": where the selection is among the matches, or how many there are; "…" while
  # they're being counted; "no match".
  defp search_count(%State{search: %{task: %{}}}), do: "…"

  defp search_count(%State{search: %{found: %{key: {_, _, q}, packed: packed}}} = state) do
    cond do
      q != State.active_query(state) ->
        ""

      Search.count(packed) == 0 ->
        "no match"

      true ->
        n = Search.count(packed)

        i =
          state.selection &&
            selected_match(state.selection) |> then(&(&1 && Search.index_of(packed, &1)))

        if i, do: "#{i} of #{n}", else: "#{n} #{if n == 1, do: "match", else: "matches"}"
    end
  end

  defp search_count(%State{}), do: ""

  defp selected_match(sel) do
    case Selection.range(sel) do
      {{l, s}, {l, e}} when e > s -> {l, s, e}
      _ -> nil
    end
  end
end
