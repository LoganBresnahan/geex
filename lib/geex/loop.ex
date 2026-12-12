defmodule Geex.Loop do
  @moduledoc """
  The interactive editor loop ([ADR-0024](../../doc/adr/0024-tui-core-extractable.md))
  — the **event-driven** frame owner.

  It sits *above* `Geex.Session` and **drives** the generic TUI core from editor
  state. Session owns the active buffer and its cursor; `Geex.Buffer` owns the text + history.
  The loop owns the file panes and their tabs (`Geex.Loop.Panes`, ADR-0038: every other tab's
  cursor, every tab's scroll) and the event→repaint cycle:

      Geex.TerminalIO          (resize, keys)        ┐
      Geex.Session             (active-buffer change) ├─▶ mark dirty ─▶ coalesce
      Geex.Buffer              (text change)          │        │
      Geex.Highlight.Reactor   (overlay ready)        ┘        ▼
                                          Geex.Highlight.Paint.to_screen + cursor
                                                               │
                                          Geex.Renderer.flush/2 (cells + hardware cursor)

  **Event-driven:** a frame is rebuilt only when something changes, and a burst of
  events coalesces to a single repaint (`schedule_repaint/1` sets a flag and posts
  one `:repaint` to self; further events while it is pending are folded in).

  Both halves are live: it paints the active buffer + the reactor's overlay, and
  routes keys to `%Command{}` edits on the one shared path (ADR-0003) or view-local
  cursor moves (via `Geex.Loop.Keymap`). The frame reserves its **bottom row** for a
  status line (buffer label · `line:col` · dirty flag); the buffer renders into the
  rows above, and a **scrolloff** margin keeps the cursor off the viewport edges. The
  next chrome slice is the line-number gutter — a left-column analog of the status
  row that shares the same viewport-region math.

  Needs a real terminal (`Geex.TerminalIO` over `:prim_tty`), so it starts only
  when the terminal is enabled — off under `mix test`, like `Geex.TerminalIO`. Its
  pure render core (`cursor_xy/4`, `frame/11`) is testable without a terminal.
  """

  use GenServer
  require Logger

  alias Geex.{
    Buffer,
    Cell,
    Clipboard,
    Command,
    Coord,
    Dispatch,
    Edits,
    Finder,
    Fuzzy,
    Highlight,
    Layout,
    Tree,
    Minibuffer,
    Reconcile,
    Renderer,
    Screen,
    Search,
    Selection,
    Session,
    TerminalIO,
    Theme,
    Width
  }

  alias Geex.Buffer.Doc
  alias Geex.Command.Catalog
  alias Geex.Command.Meta
  alias Geex.Commands.{Delete, Insert, Replace}
  alias Geex.Highlight.{Paint, Reactor}
  alias Geex.Markdown.{Place, Preview}

  alias Geex.LastSession

  alias Geex.Loop.{
    Bindings,
    EditsPane,
    FileOps,
    Keymap,
    Mouse,
    Output,
    Panes,
    SaveFlag,
    ScrollBar,
    Settings,
    TabBar,
    Verbs
  }

  alias Geex.Minibuffer.Recall
  alias Geex.Shell
  alias Geex.MCP.ViewActions

  # Rows of context kept between the cursor and the top/bottom of the viewport
  # (vim's `scrolloff`). A fixed default for now; a future per-user config knob
  # (ADR-0025). Clamped to half the window so the bands never cross.
  @scrolloff 3

  # A tab, pane or buffer closing while a save has it (ADR-0035's 2026-11-15 amendment).
  @being_saved "not closed: it's being saved (cancel-save stops it)"

  # Columns of context kept between the cursor and the left/right of the text area
  # (vim's `sidescrolloff`) — the horizontal analogue, applied via the same
  # `scroll_for/4` along the column axis.
  @hscrolloff 8

  # The most of a paste's first line the minibuffer takes (roadmap item 19).
  @paste_line 4096

  # How often the last session is kept while it changes (roadmap item 18.9).
  @session_ms 2_000

  # Most candidate rows the command palette (ADR-0028 §3) shows at once; a longer match list
  # scrolls to keep the highlighted row in view. The column the command name is padded to.
  @palette_rows 8
  # The most files the finder (Alt+F) keeps for a query: far more than the popup shows at once.
  @finder_limit 100
  # A text up to this many bytes is searched within the key that asked (ADR-0053, R10): measured
  # at 16 KB with a short query, 0.13 ms for ASCII and at most 1.4 ms for the slowest text
  # (combining marks, emoji before invalid bytes, folded); a longer one in a process of its own
  # (ADR-0035).
  @search_inline 16_384
  # And a query of at most this many graphemes: the scan compares each, so a long query on a
  # small text costs as much as a short one on a big text (a 4,000-grapheme query took 217 ms
  # on 16 KB inline, mod-verify's review).
  @search_query_inline 64

  # The project search's prompts (ADR-0053 §6).
  @project_modes [:search_project, :search_all]
  # The most result lines a project search keeps: the first (Q12).
  @search_results 5000

  # The minibuffer modes with a candidate popup.
  @pickers [:palette, :buffers, :files]

  # The status line's mark for a buffer behind its file on disk; a click on it fast-forwards.
  @behind "behind disk (Alt+D)"

  ## Public API

  def start_link(opts \\ []), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @doc """
  Leave as the terminal closing does (SIGTERM and SIGHUP, `Geex.CLI.Signals`): a save under way
  is let finish, for up to 30 s. With no editor loop running, `Geex.stop/0`.
  """
  @spec shutdown() :: :ok
  def shutdown do
    case Process.whereis(__MODULE__) do
      nil -> Geex.stop()
      loop -> send(loop, :geex_shutdown)
    end

    :ok
  end

  ## Pure render core (no terminal needed — unit-tested directly)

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
  The next `Geex.Screen`, the cursor's on-screen position, and the horizontal scroll, for
  the given inputs (the previous `hscroll` carries the column offset between frames).

  Reserves a **line-number gutter** of `gutter_width/1` columns on the left: the text is
  painted inset by that width, the gutter drawn over the left columns (1-based logical line
  numbers, [ADR-0027](../../doc/adr/0027-grid-command-addressing.md) — the number you read
  *is* the command grid's `y`). The text area `[gutter, w)` also scrolls **horizontally** to
  keep the cursor's column visible (the same `scroll_for/4` along the column axis, with an
  `@hscrolloff` margin); the cursor's `x` is shifted by the gutter width and the horizontal
  scroll to match. Returns the resolved `hscroll` so the caller can persist it. With `follow?`
  false the given `hscroll` is kept even if the cursor is out of view (the mouse scrolled it,
  ADR-0039). `tab` is the tab size a tab character draws to (roadmap item 18.7). `spans` is the
  highlight spans (or `%{spans: …, ranges: …}`, with the TypeScript background's ranges,
  ADR-0056), or a function giving them for the byte ranges the frame paints
  (`Geex.Highlight.Paint.to_screen/11`). `found` is a search's matches to show (ADR-0053), or
  `nil`.
  """
  @spec frame(
          String.t(),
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
  def frame(
        text,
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
    gw = gutter_width(text)
    text_w = max(w - gw, 0)
    {dcol, cy} = cursor_xy(text, cursor, scroll, tab)
    hscroll = if follow?, do: scroll_for(hscroll, dcol, text_w, @hscrolloff), else: hscroll

    screen =
      text
      |> Paint.to_screen(spans, theme, w, h, scroll, gw, hscroll, selection, tab, found)
      |> draw_gutter(text, theme, h, scroll, gw, cursor_line)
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

  @doc """
  The width in columns of the line-number gutter for `text`: enough digits for the
  highest line number (1-based) — minimum two — plus a one-column margin on each side.
  Grows as the file crosses a power of ten, so the numbers stay right-aligned.
  """
  @spec gutter_width(String.t()) :: pos_integer()
  def gutter_width(text), do: max(digits(line_count(text)), 2) + 2

  defp line_at(text, line), do: text |> String.split("\n") |> Enum.at(line, "")
  # One more than the newlines, found natively: no line is copied out (ADR-0035).
  defp line_count(text), do: length(:binary.matches(text, "\n")) + 1
  defp digits(n), do: n |> Integer.to_string() |> Geex.Text.length()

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
  The status line as one string of exactly `w` columns: `left` (the buffer label
  and any dirty marker) padded so `right` (`line:col`) sits flush against the right
  edge, each with a one-column margin from the edges. If the two segments together
  exceed `w` the string runs long and the renderer clips it at the screen edge — the
  right segment (the position) is the first to go.
  """
  @spec status_text(String.t(), String.t(), non_neg_integer()) :: String.t()
  def status_text(left, right, w) do
    l = " " <> left
    r = right <> " "
    # At least one space, so a long left segment (a notice) never runs into the position.
    pad = max(w - Width.string(l) - Width.string(r), 1)
    l <> String.duplicate(" ", pad) <> r
  end

  ## GenServer

  @impl true
  def init(_opts) do
    TerminalIO.subscribe()
    active = Session.subscribe()
    safe_subscribe_edits()
    {w, h} = safe_window_size()
    state = new_state(w, h) |> apply_settings(Geex.Settings.load()) |> load_history()
    # Say whether the mouse is on, in case this loop restarted after the `mouse` verb turned it
    # off, or the settings start it off.
    TerminalIO.set_mouse(state.mouse)
    {:ok, schedule_repaint(adopt_active(state, active))}
  end

  # The tab sizes the settings view offers (roadmap item 18.7).
  @tab_sizes [2, 4, 8]

  @doc false
  # What the settings view kept (`Geex.Settings`, ADR-0040 §7), over the defaults: the theme,
  # the mouse, whether the tree and the edits pane start shown, whether a save adds a final
  # newline, and the tab size. Anything malformed is ignored.
  def apply_settings(state, settings) do
    state =
      case settings["theme"] do
        name when is_binary(name) ->
          if name in Theme.names(), do: retheme(state, name), else: state

        _ ->
          state
      end

    [
      {"mouse", :mouse},
      {"tree", :tree_shown},
      {"edits", :edits_shown},
      {"final_newline", :final_newline},
      {"trim_trailing_whitespace", :trim_whitespace},
      {"auto_close", :auto_close},
      {"auto_indent", :auto_indent},
      {"typescript_background", :typescript_background}
    ]
    |> Enum.reduce(state, fn
      {key, field}, acc ->
        case settings[key] do
          on? when is_boolean(on?) -> Map.put(acc, field, on?)
          _ -> acc
        end
    end)
    |> then(fn state ->
      case settings["tab_size"] do
        n when n in @tab_sizes -> %{state | tab_size: n}
        _ -> state
      end
    end)
    |> then(fn state ->
      case settings["search_key"] do
        # "search all" is how it was kept before the names took hyphens.
        all when all in ["search-all", "search all"] ->
          %{state | keys: Map.put(state.keys, {:alt, ?Q}, :search_all)}

        _ ->
          state
      end
    end)
    |> then(fn state ->
      case settings["indent_with"] do
        w when w in ["follow", "spaces", "tabs"] ->
          %{state | indent_with: String.to_existing_atom(w)}

        _ ->
          state
      end
    end)
  end

  # The minibuffer's history from its file (ADR-0042), unless the `minibuffer_history` gate is
  # off. The file is bounded (500 entries a mode), so reading it here costs little.
  defp load_history(state) do
    if Application.get_env(:geex, :minibuffer_history, true) do
      file = Application.get_env(:geex, :history_file) || Recall.default_file()
      lists = Recall.load(file)

      recall =
        for {mode, _} <- state.recall, into: %{}, do: {mode, Recall.new(lists["#{mode}"] || [])}

      %{state | recall: recall, history_file: file}
    else
      state
    end
  end

  @doc false
  # The loop's state for a `w` × `h` terminal, attached to no buffer. Public so a test can
  # drive `handle_info/2` without a terminal.
  def new_state(w, h) do
    %{
      w: w,
      h: h,
      goal: 0,
      selection: nil,
      # Which command each bound key runs (ADR-0047), the defaults until remapping lands.
      keys: Bindings.defaults(),
      theme: Theme.default(),
      # The theme's name, as `theme NAME` takes it, and the terminal's background once it has
      # answered OSC 11 (`{:rgb, r, g, b}`), which the built-in terminal theme tints from
      # (ADR-0040 §1).
      theme_id: "terminal",
      terminal_bg: nil,
      # The settings view (`Alt+Y`, ADR-0040 §7): `Geex.Loop.Settings` while it is open, else
      # nil; the theme to put back if it closes without one being chosen; the installs it
      # started, `%{name => %{pid, ref, then}}`; and the languages a file's opening has already
      # hinted at (once each), the last of them first in the view.
      settings: nil,
      settings_theme: nil,
      # What settings.json keeps, read when the view opens and after each change it makes.
      settings_saved: %{},
      # A save adds a final newline the text lacks (roadmap item 18.4): settings.json's
      # `final_newline`, off unless it says true.
      final_newline: false,
      # A save trims trailing whitespace (ADR-0054): settings.json's `trim_trailing_whitespace`,
      # on unless it says false; Markdown, diffs and patches keep theirs.
      trim_whitespace: true,
      # The tab size (roadmap item 18.7): how many spaces Tab inserts and how wide a tab
      # character draws. settings.json's `tab_size`, 2 unless it says otherwise.
      tab_size: 2,
      # Typing assists (roadmap item 19, ADR-0045), settings.json's `auto_close` and
      # `auto_indent`, on unless they say false: pairs closed as you type them, the indent kept on
      # Enter.
      auto_close: true,
      auto_indent: true,
      # A background under TypeScript-only syntax (ADR-0056 §6): settings.json's
      # `typescript_background`, on unless it says false. Off, nothing is drawn; the highlight
      # pass still finds the ranges.
      typescript_background: true,
      # What an indent level is (roadmap item 19): settings.json's `indent_with`, "follow" (the
      # file's kind, else its indented lines), "spaces" or "tabs" (`Keymap.indent_with/3`).
      indent_with: :follow,
      # The pairs geex closed as they were typed and still tracks (roadmap item 19, VS Code's
      # "auto" rule: only these are stepped over or deleted whole), `%{buffer, seq, pairs}` with
      # `pairs` as `Keymap.track/4` keeps them, or nil. Dropped when the buffer changes under
      # them (another `seq`), or another tab is entered.
      closers: nil,
      # The versions (`{buffer, seq}`) the loop's own last edits made, newest first, so their
      # notifications don't undo what the loop kept (a wrap's selection, the review of item 19).
      own_edits: [],
      # The last session (roadmap item 18.9, `Geex.LastSession`): `:project` keeps the panes and
      # the sizes, `:sizes` (`geex FILE`) only the sizes, `nil` nothing; and what was kept last.
      # `session_kept` is what the writer last confirmed (for a `:sizes` session, the sizes
      # alone), `session_pending` what it was sent and hasn't answered, `session_writer` its pid.
      session: nil,
      session_kept: nil,
      session_pending: nil,
      session_writer: nil,
      installing: %{},
      hinted: [],
      # The file panes and their tabs (ADR-0038); `watched` every buffer in a tab: its monitor
      # and its highlight reactor, `%{pid => %{ref, reactor}}`.
      panes: Panes.new(),
      watched: %{},
      # The markdown previews (ADR-0043 §3), by buffer: its preview process (monitored), the rows
      # it last sent per width, its status, the grammars its code blocks name, the widths it was
      # last told, and the last rows of any width (drawn, clipped, until a tab's own arrive).
      previews: %{},
      repaint?: false,
      minibuffer: Minibuffer.new(),
      # A one-line message from the buffer (`{:geex_buffer_notice, …}`, e.g. a reconcile
      # conflict, ADR-0032), shown on the status line until the next key.
      notice: nil,
      # Ctrl-O was just refused over a leftover conflict block: the next key, if it is
      # Ctrl-O again, saves anyway (ADR-0034 §3).
      save_armed: false,
      # The save under way in a process of its own (Ctrl-O or `save-all`, ADR-0035's 2026-11-15
      # amendment), or nil: `%{pid, ref, flag, kind: :one | :all, paths, results, slow, quit,
      # cancel}`.
      # `flag` is the atomics cell the save and a cancel agree through (`@save_idle`…);
      # `results` each file's `{path, result}` as it is done, newest first; `slow` once it has
      # run past `@save_slow_ms`; `quit` nil, `:waiting` (quit once it is done), `:now` (a second
      # quit: leave once its write is done, or at `leave_by`) or `:shutdown` (the terminal
      # closing or a signal: leave once the save is done, or at `leave_by`); Esc calls off only
      # `:waiting`; `cut_after` the monotonic ms from which a quit may cut the save short
      # (`@cut_after_ms` after the warning went up); `leave_by` the deadline (`%{token, timer}`)
      # by which the save is cut short; `cancel` once a cancel came while a write was under way.
      saving: nil,
      # A quit was just stopped by unsaved edits: the next quit leaves (2026-11-15).
      quit_armed: false,
      # The file operations under way (`new`, `delete`, `rename`, the tree's a/d/r; ADR-0019's
      # 2026-10-19 amendment), each in a process of its own: `%{pid => monitor}`. `asking` is the
      # step to run when the minibuffer's `:confirm` gets a yes, or `{:rename, from}` while its
      # `:ask` waits for the new path.
      file_ops: %{},
      asking: nil,
      # `replace` / `replace-all` (2026-11-13): the process working one out or applying it,
      # `%{pid, ref, step: :plan | :apply, scope: :file | :all}`, or nil.
      replace: nil,
      # Shell commands (ADR-0042): the one running, `%{pid, ref, kind: :show | :pipe, …}` from
      # `Geex.Shell.start/2`; the output pane's `Geex.Loop.Output`, shown in the edits pane's
      # band while it is open; the last `!` command, for `!!`.
      shell: nil,
      output: nil,
      last_shell: nil,
      # Where the output pane's lines point (ADR-0042's 2026-11-23 amendment): the
      # `Geex.Loop.Resolver`, `%{pid, ref}`, one for the loop's life (started with the first pane);
      # `pane_seq` the id the last pane shown was given (each pane's answers carry it);
      # `resolver_opts` passed to it (tests: a disk that stalls).
      resolver: nil,
      pane_seq: 0,
      resolver_opts: [],
      # The selection a search made (a match, ADR-0053): while it is still the selection, a
      # plain move drops it instead of extending it.
      found: nil,
      # The minibuffer's history, per mode (`Geex.Minibuffer.Recall`), and the file it's kept in
      # (nil: in memory only, as under test).
      recall: %{command: Recall.new(), grid: Recall.new(), search: Recall.new()},
      history_file: nil,
      # The edits pane (ADR-0034 §6): shown at start when the terminal has 20 rows; `edits`
      # toggles it (Alt+E). `focus` is where keys go (`Alt+<`, `Alt+>`); `edits_sel` its highlighted entry.
      edits_shown: h >= 20,
      focus: :editor,
      edits_sel: 0,
      edits_view: %{top: 0, hold: nil, entries: []},
      # The file tree (ADR-0034 §5): shown at start from 100 columns (once geex knows its
      # root); `tree` toggles it. The files are read when it is first drawn, shown, or focused,
      # in a process of their own: `reading` is that process's `{pid, monitor}` until its
      # `index` arrives.
      tree_shown: w >= 100,
      # `files` is the same read's file list, packed for the finder (`Geex.Finder.pack/1`).
      # `top` is the first row shown and `hold` the `sel` the wheel last scrolled at
      # (`settle_lists/3`, ADR-0039).
      # `again` when the files changed on disk while a read ran (`Geex.Tree.Watcher`), so it
      # reads once more when that one answers.
      # `made` the directories made here (`mkdir`, the tree's `a`), shown while they exist even
      # empty, which a list of files can't show; `want` the path to highlight once a read
      # lists it (what `new`, `mkdir` or `rename` just made).
      tree: %{
        index: nil,
        files: nil,
        reading: nil,
        again: false,
        open: MapSet.new(),
        rows: [],
        sel: 0,
        top: 0,
        hold: nil,
        made: MapSet.new(),
        want: nil,
        # Symlinked folders being listed now they're open (BUG-24): `%{path => {pid, monitor}}`.
        links: %{}
      },
      # The file finder (Alt+F, `:files` minibuffer mode): the best paths for the typed query;
      # `matching` the search's `{pid, monitor}` until they arrive; `submit` when Enter came
      # first, so the top match opens on arrival.
      finder: %{matches: [], matching: nil, submit: false},
      # Search (ADR-0053): `query` the last one entered (one for every file, Q6); `active` while
      # its matches show and count (until Esc or a new search, Q1); `found` the matches of
      # `key` (`{buffer, seq, query}`, `Geex.Search`'s packed set); `task` the search running
      # for a key, `{pid, ref, key}`; `goal` what its answer selects, `{from, n, shown?}`: the
      # n-th match at or after `from`, `shown?` once its first answer was drawn; `prompt` while
      # the `search:` prompt is open, where it starts and what Esc puts back; `note` a word for
      # the prompt's end ("wrapped"); `inline` how big a text is searched in the key itself.
      search: %{
        # `last` what Alt+N steps: the file's matches, or a project search's results (`project`,
        # `%{query, mode, at}`: the result line Alt+N last opened).
        last: :file,
        project: nil,
        query: nil,
        active: false,
        found: nil,
        task: nil,
        goal: nil,
        prompt: nil,
        note: nil,
        inline: @search_inline
      },
      # The mouse (ADR-0039): whether the terminal reports it (the `mouse` verb); a drag under
      # way (`%{pane, anchor, at, timer}`: the pane it started in, the selection's fixed end,
      # the pointer, the auto-scroll's pending tick); the last press (`{ms, x, y}`), for a
      # double-click.
      mouse: true,
      drag: nil,
      click: nil,
      # Resizing by a handle (ADR-0039 step 3): what is being dragged, until the release. The
      # tree's width and the edits pane's height once dragged (`nil`: the default, by the
      # terminal's size); the splits keep their ratios in `panes`.
      resizing: nil,
      # A scroll bar's thumb held (ADR-0039 §7): `%{pane, buffer, axis, grab}`, the cell within
      # the thumb under the pointer. Until the release.
      scrolling: nil,
      tree_w: nil,
      edits_h: nil
    }
  end

  # --- events that dirty the frame ---

  @impl true
  def handle_info({:geex_active_buffer, pid}, state),
    do: {:noreply, schedule_repaint(adopt_active(state, pid))}

  # What `Geex.open_paths/1` found of the last session (roadmap item 18.9): the panes to show,
  # the sizes, and what this session keeps. Kept every couple of seconds from then on.
  def handle_info({:geex_restore, r}, state) do
    state = %{
      state
      | session: r.mode,
        tree_w: r[:tree_w] || state.tree_w,
        edits_h: r[:edits_h] || state.edits_h
    }

    state =
      case r[:panes] do
        nil -> state
        panes -> state |> put_panes(panes) |> enter()
      end

    if LastSession.enabled?(), do: Process.send_after(self(), :geex_session_tick, @session_ms)
    {:noreply, schedule_repaint(state)}
  end

  def handle_info(:geex_session_tick, state) do
    Process.send_after(self(), :geex_session_tick, @session_ms)
    {:noreply, keep_session(state, :tick)}
  end

  # The writer's answer: a session counts as kept only once it is written, so a failed write is
  # tried again on the next tick (the review of roadmap item 18.9).
  def handle_info({:geex_session_written, map, result}, state) do
    key = session_key(state.session, map)
    state = if result == :ok, do: %{state | session_kept: key}, else: state
    state = if key == state.session_pending, do: %{state | session_pending: nil}, else: state
    {:noreply, state}
  end

  def handle_info({:geex_open_tabs, [_ | _] = pids}, state) do
    state = leave(state)

    panes =
      Enum.reduce(pids, state.panes, fn pid, acc -> acc |> Panes.show(pid) |> elem(0) end)

    %{tabs: tabs} = pane = panes.panes[panes.pane]
    {given, others} = Enum.split_with(tabs, &(&1.buffer in pids))
    given = Enum.sort_by(given, fn tab -> Enum.find_index(pids, &(&1 == tab.buffer)) end)
    # Tab 0 shown: a scrolled tab bar lapses, as `Panes` does when it shows a tab (18.5).
    panes =
      put_in(panes.panes[panes.pane], %{Map.delete(pane, :bar) | tabs: given ++ others, at: 0})

    {:noreply, schedule_repaint(state |> put_panes(panes) |> enter())}
  end

  # Any buffer change drops the live selection: our own edits already cleared it, and an
  # out-of-band edit (agent/reconcile) would otherwise leave a stale selection whose carets
  # no longer match the text — a later copy/cut would grab the wrong region.
  # Any pane showing the buffer repaints; only the current tab's selection is affected.
  def handle_info({:geex_buffer_change, buffer, v, _footprint}, %{watched: w} = state)
      when is_map_key(w, buffer) do
    # A drag's anchor was in the text before the change: the drag ends with the selection.
    # The loop's own edit is already reflected (a wrap keeps its selection); any other change
    # drops it. The closers it tracks are checked against the buffer's version when the next key
    # arrives (`fresh_closers/2`), so a notification late behind queued keys can't drop them.
    state =
      if current_buffer(state) == buffer and v > newest_own_edit(state, buffer),
        do: %{state | selection: nil, drag: nil},
        else: state

    {:noreply, schedule_repaint(state)}
  end

  # A notice from a buffer you aren't looking at (another tab or pane) names its file, so it
  # doesn't read as being about the current one.
  def handle_info({:geex_buffer_notice, buffer, text}, %{watched: w} = state)
      when is_map_key(w, buffer) do
    text =
      if buffer == current_buffer(state),
        do: text,
        else: status_label(safe_status(buffer)[:path]) <> ": " <> text

    {:noreply, schedule_repaint(%{state | notice: text})}
  end

  # A late attestation relabelled an agent's lines (ADR-0032): repaint so the gutter mark and
  # the status-line author show now, not on the next keystroke.
  def handle_info({:geex_buffer_attested, buffer, _group, _actor}, %{watched: w} = state)
      when is_map_key(w, buffer),
      do: {:noreply, schedule_repaint(state)}

  # The file changed on disk, or caught up (ADR-0034): the status line says "behind disk".
  def handle_info({:geex_buffer_behind, buffer, _behind}, %{watched: w} = state)
      when is_map_key(w, buffer),
      do: {:noreply, schedule_repaint(state)}

  # The edits list changed: an agent wrote, a file changed on disk, you saved (ADR-0034 §6).
  def handle_info({:geex_edits, :changed}, %{edits_shown: true} = state),
    do: {:noreply, schedule_repaint(state)}

  def handle_info({:geex_highlights, buffer, _v}, %{watched: w} = state)
      when is_map_key(w, buffer),
      do: {:noreply, schedule_repaint(state)}

  # Someone else moved the view cursor (an agent's `line` view action, ADR-0030) — treat
  # it as the jump it is, mirroring jump_to_line: drop the live selection (its active end
  # is no longer the cursor — the same staleness rule as the buffer-change handler above)
  # and refresh the goal from the landing, then repaint so the move is visible. Our own
  # set_cursor calls are not echoed back, so this fires only for out-of-band moves.
  def handle_info({:geex_cursor, cursor}, state) do
    goal =
      case safe_session_view() do
        {:ok, %{text: text}} -> Keymap.goal_column(cursor, text)
        _ -> 0
      end

    {:noreply, schedule_repaint(%{state | selection: nil, goal: goal})}
  end

  def handle_info({:geex_io, {:resize, rows, cols}}, state) do
    Renderer.resize(cols, rows)
    {:noreply, schedule_repaint(%{state | w: cols, h: rows})}
  end

  # End of input (terminal closed / Ctrl-D) → quit the editor. Stopping the loop
  # alone would just restart it (a permanent child), so stop the VM — the app's
  # shutdown restores the terminal. There is no screen left to ask on: no unsaved-edits warning
  # (the ledger keeps them, ADR-0033), and a save under way finishes first (`shutdown/1`).
  def handle_info({:geex_io, :eof}, state), do: {:noreply, shutdown(state)}

  # SIGTERM or SIGHUP (`shutdown/0`, from `Geex.CLI.Signals`): the same.
  def handle_info(:geex_shutdown, state), do: {:noreply, shutdown(state)}

  # The wait for a save (a second quit's, a shutdown's) is over and it hasn't finished: leave
  # anyway. A word from an earlier one (its token not this save's) is nothing.
  def handle_info({:geex_leave_anyway, token}, %{saving: %{leave_by: %{token: token}}} = state),
    do: {:noreply, cut_short(state)}

  # The settings view (`Alt+Y`) takes the mouse while it is open (ADR-0040 §7, ADR-0039).
  def handle_info({:geex_io, {:mouse, m}}, %{settings: %Settings{} = view} = state) do
    {new, action} = Settings.mouse(view, m, settings_rows(view, state), {state.w, state.h})
    state = %{state | settings: same_tab_or_reselect(view, new, state)}
    {:noreply, schedule_repaint(settings_action(action, state))}
  end

  # The mouse (ADR-0039). A release ends a drag wherever it is; while the minibuffer is open, only
  # its pickers take the mouse.
  def handle_info({:geex_io, {:mouse, %{action: :release}}}, state),
    do: {:noreply, stop_drag(state)}

  def handle_info({:geex_io, {:mouse, m}}, %{minibuffer: %Minibuffer{mode: mode}} = state)
      when mode != :inactive,
      do: {:noreply, picker_mouse(m, state)}

  def handle_info({:geex_io, {:mouse, m}}, state), do: {:noreply, apply_mouse(m, state)}

  # A drag held past the edge of the text scrolls a line (or a column) at a time.
  def handle_info({:geex_drag_scroll, ref}, %{drag: %{timer: ref}} = state),
    do: {:noreply, drag_to(put_in(state.drag.timer, nil), :scroll)}

  # A grammar was installed (`Geex.Install`, ADR-0040 §4): every open file it covers starts
  # highlighting (or starts again with the new build), and the loop follows its new reactor.
  def handle_info({:geex_installed, :grammar, name}, state) do
    paths = Map.new(safe_buffers(), &{&1.pid, &1.path})

    state =
      Enum.reduce(state.watched, state, fn {pid, entry}, acc ->
        path = paths[pid]

        if is_binary(path) and Highlight.language_for_path(path) == {:ok, name} do
          if is_pid(entry.reactor), do: Reactor.unsubscribe(entry.reactor, self())
          Reactor.rewatch(pid, path)

          reactor =
            case Reactor.for_buffer(pid) do
              {:ok, r} ->
                Reactor.subscribe(r)
                r

              :error ->
                nil
            end

          put_in(acc.watched[pid].reactor, reactor)
        else
          acc
        end
      end)

    # A preview whose code blocks name the grammar, or one waiting on the Markdown grammars,
    # renders again (ADR-0043 §4: an install takes effect without a restart).
    for {_buf, %{pid: pid, languages: langs}} <- state.previews,
        is_pid(pid),
        name in langs or name in Geex.Markdown.grammars(),
        do: Preview.refresh(pid)

    notice =
      case Geex.Installed.grammar(name) do
        # Markdown's companion highlights nothing: it is what the preview needs (ADR-0043 §7).
        %{"display" => display, "for" => "markdown"} when is_binary(display) ->
          case Geex.Markdown.available() do
            :ok -> "#{display} installed: the Markdown preview is available"
            {:error, why} -> "#{display} installed: " <> Geex.Markdown.describe(why)
          end

        %{"display" => display} when is_binary(display) ->
          "#{display} highlighting installed"

        _ ->
          "#{name} highlighting installed"
      end

    {:noreply, schedule_repaint(%{state | notice: notice})}
  end

  # An install the settings view started has finished: say how it went there, and do what was
  # waiting on it (choosing the theme just installed).
  def handle_info({:geex_install_done, pid, name, result}, %{installing: installing} = state)
      when is_map_key(installing, name) do
    %{pid: ^pid, ref: ref, then: then} = installing[name]
    Process.demonitor(ref, [:flush])
    state = %{state | installing: Map.delete(installing, name)}
    # Read what's installed now (the install process did, but a read on the loop that began
    # before its swap could have put back the list without it), and keep the highlight on the
    # row it was on: an installed row can move.
    picked =
      case state.settings do
        %Settings{} = view -> (Enum.at(settings_rows(view, state), view.sel) || %{})[:name]
        nil -> nil
      end

    Geex.Installed.refresh()

    state =
      case state.settings do
        %Settings{} = view ->
          %{state | settings: Settings.reselect(view, settings_rows(view, state), picked)}

        nil ->
          state
      end

    message =
      case result do
        {:ok, %{unchanged: true, display: display}} -> "#{display} is up to date"
        {:ok, %{display: display}} -> "installed #{display}"
        {:error, reason} -> "#{name}: #{Geex.Install.describe(reason)}"
      end

    state = say(state, message)

    state =
      case {result, then} do
        {{:ok, _}, {:choose_theme, theme}} ->
          settings_action({:choose_theme, theme}, state)

        # Chosen again, from its new files; the notice says it was updated, not "kept".
        {{:ok, %{display: display}}, {:update_theme, theme}} ->
          {:choose_theme, theme} |> settings_action(state) |> say("updated #{display}")

        _ ->
          state
      end

    {:noreply, schedule_repaint(state)}
  end

  # A theme: the one in use is loaded again (an update); another is announced.
  def handle_info({:geex_installed, :theme, name}, %{theme_id: name} = state),
    do: {:noreply, schedule_repaint(%{retheme(state) | notice: "theme #{name} updated"})}

  def handle_info({:geex_installed, :theme, name}, state),
    do:
      {:noreply, schedule_repaint(%{state | notice: "theme #{name} installed (`theme #{name}`)"})}

  # The terminal's background (its answer to OSC 11, ADR-0040 §1). The terminal theme tints
  # its active line and selection from it. Not a key: nothing else about the state changes.
  def handle_info({:geex_io, {:osc, "11", spec}}, state) do
    case Theme.Terminal.parse_rgb(spec) do
      {:ok, bg} when state.theme_id == "terminal" ->
        {:noreply, retheme(%{state | terminal_bg: bg})}

      {:ok, bg} ->
        {:noreply, %{state | terminal_bg: bg}}

      :error ->
        {:noreply, state}
    end
  end

  def handle_info({:geex_io, {:osc, _ps, _pt}}, state), do: {:noreply, state}

  # A key. A bound key becomes the command it runs here, before anything reads it (ADR-0047);
  # the focused view's own keys come as they are. When the minibuffer is open it captures
  # input; otherwise resolve the key against the current text + cursor (read fresh from
  # Session) and apply via the one shared path (edits) or a view-local cursor move.
  # Page Up/Down are a preview's: anywhere else they do nothing at all, not even what any key
  # does (dismiss a notice, end a mouse hold, disarm a refused save).
  def handle_info({:geex_io, event}, state) do
    case Bindings.translate(event, state.keys) do
      {:cmd, page} when page in [:page_up, :page_down] ->
        if pages_preview?(state), do: io_event({:cmd, page}, state), else: {:noreply, state}

      event ->
        io_event(event, state)
    end
  end

  # The tree's files, from the process reload_tree/1 started. An answer from any other process
  # (a read that was superseded) falls through to the catch-all.
  def handle_info(
        {:geex_tree, pid, {files, index}},
        %{tree: %{reading: {pid, ref}} = tree} = state
      ) do
    Process.demonitor(ref, [:flush])
    # What was listed inside symlinked folders stays (their rows, the highlight) until listed
    # again just below (BUG-24's review, F2).
    index = Tree.carry(index, tree.index || %{}, tree.open)
    rows = Tree.rows(index, tree.open)
    wanted = tree.want && Enum.find_index(rows, &(&1.path == tree.want))

    # What a file operation just made, once listed; else the highlight stays on its row's path
    # when rows come or go above it.
    sel =
      with nil <- wanted,
           %{path: path} <- Enum.at(tree.rows, tree.sel),
           i when is_integer(i) <- Enum.find_index(rows, &(&1.path == path)) do
        i
      else
        i when is_integer(i) -> i
        _ -> min(tree.sel, max(length(rows) - 1, 0))
      end

    again = tree.again
    want = if wanted, do: nil, else: tree.want

    tree = %{
      tree
      | index: index,
        files: files,
        reading: nil,
        again: false,
        rows: rows,
        sel: sel,
        want: want
    }

    # An open finder searches the new list; if Enter is waiting and no search is needed (a blank
    # query), it opens the first file now. A symlinked folder you had open is listed again.
    state = refresh_matches(%{state | tree: tree}) |> list_open_levels(true)
    state = if again, do: reload_tree(state), else: state

    if state.finder.submit and state.finder.matching == nil and
         state.minibuffer.mode == :files,
       do: {:noreply, submit_minibuffer(state)},
       else: {:noreply, schedule_repaint(state)}
  end

  # A level listed inside a symlinked folder (BUG-24), put in (`Tree.put_listed/3`: one level,
  # built in the lister). A listing the loop isn't waiting for (from a reader since replaced, or
  # for a folder no reader lists) changes nothing.
  def handle_info({:geex_tree_link, pid, path, level}, %{tree: %{links: links}} = state) do
    case links do
      %{^path => {^pid, ref}} -> {:noreply, put_link_level(state, path, level, ref)}
      _ -> {:noreply, state}
    end
  end

  # The finder's search answered (`refresh_matches/1`); an answer for an older query falls
  # through to the catch-all. Enter pressed while it ran opens the top match now.
  def handle_info({:geex_matches, pid, matches}, %{finder: %{matching: {pid, ref}}} = state) do
    Process.demonitor(ref, [:flush])
    finder = %{state.finder | matches: matches, matching: nil}
    state = %{state | finder: finder}

    if finder.submit,
      do: {:noreply, submit_minibuffer(state)},
      else: {:noreply, schedule_repaint(state)}
  end

  # A buffer in a tab ended (closed elsewhere, or crashed): its tabs go, in every pane, and a
  # pane left with none closes. If it was the current tab, the tab now shown becomes current.
  def handle_info({:DOWN, _ref, :process, pid, _reason}, %{watched: w} = state)
      when is_map_key(w, pid) do
    was_current? = current_buffer(state) == pid
    state = put_panes(state, Panes.drop_buffer(state.panes, pid))

    state =
      cond do
        not was_current? -> state
        Panes.current(state.panes) -> enter(state)
        true -> fallback(state, pid)
      end

    {:noreply, schedule_repaint(state)}
  end

  # Files under the root came or went (`Geex.Tree.Watcher`): read them again, once the tree has
  # been read at all. A read under way reads once more when it answers.
  def handle_info({:geex_tree_changed, _root}, %{tree: %{index: nil}} = state),
    do: {:noreply, state}

  def handle_info({:geex_tree_changed, _root}, %{tree: %{reading: {_, _}}} = state),
    do: {:noreply, put_in(state.tree.again, true)}

  def handle_info({:geex_tree_changed, _root}, state), do: {:noreply, reload_tree(state)}

  # The tree's reader died before answering. Say so, and keep what is shown: an empty index
  # rather than none, so the next frame doesn't start another read that dies the same way.
  # Showing or focusing the tree tries again.
  def handle_info({:DOWN, ref, :process, _pid, reason}, %{tree: %{reading: {_, ref}}} = state) do
    Logger.warning("geex tree: reading the files failed: #{inspect(reason)}")
    tree = %{state.tree | reading: nil, again: false, index: state.tree.index || %{}}
    notice = "the file tree couldn't be read (see #{Geex.log_file()})"
    {:noreply, schedule_repaint(%{state | tree: tree, notice: notice})}
  end

  # A search's answer (ADR-0053): the first match from where it started, then every match. An
  # answer from a search since stopped (a newer query, an edit) falls to the catch-all.
  def handle_info({:geex_search, pid, msg}, %{search: %{task: %{pid: pid}}} = state),
    do: {:noreply, schedule_repaint(search_answered(msg, state))}

  # The save under way (ADR-0035's 2026-11-15 amendment): a file done, all of them done, past
  # the time a save starts showing, or its process died. One from a save since cancelled falls
  # to the catch-all.
  def handle_info({:geex_saved_file, pid, path, result}, %{saving: %{pid: pid}} = state),
    do: {:noreply, saved_file(path, result, state)}

  def handle_info({:geex_saved, pid}, %{saving: %{pid: pid, ref: ref} = saving} = state) do
    Process.demonitor(ref, [:flush])
    {:noreply, after_save(saving.quit, finish_save(:done, state))}
  end

  def handle_info({:geex_save_slow, pid}, %{saving: %{pid: pid}} = state),
    do: {:noreply, schedule_repaint(put_in(state.saving.slow, true))}

  def handle_info({:DOWN, ref, :process, _pid, reason}, %{saving: %{ref: ref} = saving} = state) do
    Logger.warning("geex save: the save failed: #{inspect(reason)}")
    {:noreply, after_save(saving.quit, finish_save(:failed, state))}
  end

  # A replace's plan or its result (2026-11-13), from the process `start_replace/3` started.
  def handle_info({:geex_replace, pid, answer}, %{replace: %{pid: pid, ref: ref}} = state) do
    Process.demonitor(ref, [:flush])
    {:noreply, schedule_repaint(replace_answer(answer, %{state | replace: nil}))}
  end

  def handle_info({:DOWN, ref, :process, _pid, _reason}, %{replace: %{ref: ref}} = state),
    do: {:noreply, schedule_repaint(%{state | replace: nil, notice: "the replace failed"})}

  # The search died before answering: say so, and stop waiting on it.
  def handle_info({:DOWN, ref, :process, _pid, reason}, %{search: %{task: %{ref: ref}}} = state) do
    Logger.warning("geex search: the search failed: #{inspect(reason)}")
    search = %{state.search | task: nil, goal: nil}
    notice = "the search failed (see #{Geex.log_file()})"
    {:noreply, schedule_repaint(%{state | search: search, notice: notice})}
  end

  # The finder's search died before answering: say so, and stop waiting on it.
  def handle_info({:DOWN, ref, :process, _pid, reason}, %{finder: %{matching: {_, ref}}} = state) do
    Logger.warning("geex finder: the search failed: #{inspect(reason)}")
    finder = %{state.finder | matching: nil, submit: false}
    notice = "the file search failed (see #{Geex.log_file()})"
    {:noreply, schedule_repaint(%{state | finder: finder, notice: notice})}
  end

  # The shell command running answered (`Geex.Shell`, ADR-0042).
  def handle_info({:geex_shell, pid, msg}, %{shell: %{pid: pid}} = state),
    do: {:noreply, schedule_repaint(shell_said(msg, state))}

  # Its runner died without saying how the command ended.
  def handle_info({:DOWN, ref, :process, _pid, reason}, %{shell: %{ref: ref}} = state) do
    Logger.warning("geex shell: the command's runner failed: #{inspect(reason)}")
    output = state.output && Output.finish(state.output, {:exit, -1}, now_ms())
    notice = "the command's runner failed (see #{Geex.log_file()})"
    state = feed_resolver(%{state | shell: nil, output: output, notice: notice})
    {:noreply, schedule_repaint(state)}
  end

  # Where a batch of the output pane's lines point (`Geex.Loop.Resolver`): kept with the lines,
  # and the next batch sent. An answer from a pane since replaced or closed falls through to the
  # catch-all below.
  def handle_info(
        {:geex_links, pid, id, first, answers},
        %{resolver: %{pid: pid}, output: %Output{id: id} = out} = state
      ) do
    output = Output.put_links(out, first, answers)
    {:noreply, schedule_repaint(feed_resolver(%{state | output: output}))}
  end

  # The resolver died: the pane's lines stay as they are, without links; the next pane starts a
  # new one.
  def handle_info({:DOWN, ref, :process, _pid, reason}, %{resolver: %{ref: ref}} = state) do
    Logger.warning("geex shell: the output's link resolver failed: #{inspect(reason)}")
    {:noreply, %{state | resolver: nil}}
  end

  # While a `!` runs, its title counts the seconds.
  def handle_info(:geex_shell_tick, %{shell: %{kind: :show}} = state) do
    Process.send_after(self(), :geex_shell_tick, 1_000)
    {:noreply, schedule_repaint(state)}
  end

  # A file operation's step answered (`start_file_op/2`).
  def handle_info({:geex_file_op, pid, answer}, %{file_ops: ops} = state)
      when is_map_key(ops, pid) do
    Process.demonitor(Map.fetch!(ops, pid), [:flush])
    state = %{state | file_ops: Map.delete(ops, pid)}
    # A linked folder isn't watched: what a file operation did inside an open one shows when its
    # levels are listed again (one level each).
    {:noreply, schedule_repaint(file_op_done(answer, state) |> list_open_levels(true))}
  end

  # A file operation's step died before answering: say so.
  def handle_info({:DOWN, _ref, :process, pid, reason}, %{file_ops: ops} = state)
      when is_map_key(ops, pid) do
    Logger.warning("geex files: a file operation failed: #{inspect(reason)}")
    state = %{state | file_ops: Map.delete(ops, pid)}
    notice = "the file operation failed (see #{Geex.log_file()})"
    {:noreply, schedule_repaint(%{state | notice: notice})}
  end

  # A symlinked folder's listing died without answering (BUG-24): it stays a folder not listed,
  # and says so; opening it again tries again.
  def handle_info({:DOWN, ref, :process, _pid, reason}, %{tree: %{links: links}} = state)
      when map_size(links) > 0 and reason != :normal do
    case Enum.find(links, fn {_path, {_pid, r}} -> r == ref end) do
      {path, _} ->
        state = put_in(state.tree.links, Map.delete(links, path))
        {:noreply, schedule_repaint(say(state, "couldn't list #{path}/ (#{inspect(reason)})"))}

      nil ->
        down(ref, reason, state)
    end
  end

  def handle_info({:DOWN, ref, :process, _pid, reason}, state), do: down(ref, reason, state)

  # Coalesced repaint — one per burst.
  def handle_info(:repaint, state), do: {:noreply, repaint(%{state | repaint?: false})}

  # A markdown preview's render (ADR-0043 §2, §3).
  def handle_info({:geex_preview, buf, msg}, state) when is_map_key(state.previews, buf),
    do: {:noreply, preview_rendered(state, buf, msg)}

  def handle_info(_msg, state), do: {:noreply, state}

  ## Internals

  # An install the settings view started died without answering, or a markdown preview's
  # process ended under its tabs (they keep their rows, and say it stopped, ADR-0043 §3); any
  # other `:DOWN` is nothing.
  defp down(ref, reason, state) do
    case Enum.find(state.installing, fn {_name, i} -> i.ref == ref end) do
      {name, _} ->
        state = %{state | installing: Map.delete(state.installing, name)}

        {:noreply,
         schedule_repaint(say(state, "#{name}: the install stopped (#{inspect(reason)})"))}

      nil ->
        case Enum.find(state.previews, fn {_buf, p} -> p.ref == ref end) do
          {buf, p} ->
            p = %{p | pid: nil, ref: nil, status: :stopped}
            {:noreply, schedule_repaint(put_in(state.previews[buf], p))}

          nil ->
            {:noreply, state}
        end
    end
  end

  # A key the editor takes.
  defp io_event(event, state) do
    # Any key dismisses a notice (it has been seen), and any key but save's disarms a refused save.
    # A key ends a drag (ADR-0039): what it does may take the drag's pane or text away.
    state = if state.notice, do: schedule_repaint(%{state | notice: nil}), else: state
    state = stop_drag(state)
    state = %{state | save_armed: state.save_armed and event == {:cmd, :save}}
    # Armed by unsaved edits, the next quit leaves: through the command line too, so its keys
    # keep it armed; any other key disarms it.
    keep_quit? =
      event in [{:cmd, :quit}, {:cmd, :minibuffer}, {:cmd, :palette}] or
        Minibuffer.active?(state.minibuffer)

    state = %{state | quit_armed: state.quit_armed and keep_quit?}

    case state do
      # A quit waiting on a save: Esc stays, and the save goes on. Not after a second quit, which
      # leaves whatever (2026-11-16, Logan).
      %{
        saving: %{quit: :waiting} = saving,
        minibuffer: %Minibuffer{mode: :inactive},
        settings: nil
      }
      when event in [{:key, :esc}, {:cmd, :select_clear}] ->
        # A `cancel-save` while it writes stands: a save-all stops after the file it is writing.
        said = if saving.cancel, do: "the save stops after this file", else: "the save goes on"
        stay = %{state | saving: %{saving | quit: nil}, notice: "staying; " <> said}
        {:noreply, schedule_repaint(stay)}

      _ ->
        {:noreply, dispatch_key(event, state)}
    end
  end

  # Where a key goes: the settings view while it's open,
  # then the keys that work from anywhere, then the minibuffer, then whatever has focus.
  defp dispatch_key(event, state) do
    # Outside the editor's text a move is its motion (ADR-0052 §8): Caps Lock still moves there.
    nav = Bindings.as_motion(event)

    cond do
      # The settings view, while it is open, takes every key (ADR-0040 §7).
      state.settings != nil ->
        {view, action} =
          Settings.key(state.settings, nav, settings_rows(state.settings, state), state.h)

        state = %{state | settings: same_tab_or_reselect(state.settings, view, state)}
        schedule_repaint(settings_action(action, state))

      event == {:cmd, :settings} and not Minibuffer.active?(state.minibuffer) ->
        schedule_repaint(open_settings(state))

      # Ctrl-G stops the shell command running, from anywhere (ADR-0042).
      event == {:cmd, :stop_shell} and state.shell != nil ->
        schedule_repaint(stop_shell(state))

      Minibuffer.active?(state.minibuffer) ->
        apply_minibuffer_key(nav, state)

      # Resizing from the keyboard, whatever has focus (roadmap item 18.8).
      match?({:cmd, {:resize, _}}, event) ->
        {:cmd, {:resize, dir}} = event
        schedule_repaint(resize_by_key(state, dir))

      # A pane can have gone (hidden by a resize); then the keys are the editor's again.
      state.focus != :editor ->
        case focused(state, layout(state)) do
          :output -> apply_output_key(nav, state)
          :edits -> apply_edits_key(nav, state)
          :tree -> apply_tree_key(nav, state)
          :editor -> apply_editor_key(event, %{state | focus: :editor})
        end

      true ->
        apply_editor_key(event, state)
    end
  end

  # A key for the editor: resolve it against the current text + cursor (read fresh from
  # Session).
  # A preview's keys go to a handler of their own: it is read-only (ADR-0043 §1).
  # A command named for one of the editor's own keys (`line-break` …, ADR-0047 §2) is that key.
  defp apply_editor_key(event, state) do
    event =
      with {:cmd, command} <- event,
           key when key != nil <- Bindings.own_key(command),
           do: key,
           else: (_ -> event)

    if preview_current?(state),
      do: preview_key(Bindings.as_motion(event), state),
      else: source_key(event, state)
  end

  defp source_key(event, state) do
    # The scroll the mouse set holds until a key acts on the text (ADR-0039): even one that
    # doesn't move the cursor (Delete, Alt+S) should show where it acts.
    state = %{state | panes: Panes.update_current(state.panes, &%{&1 | hold: nil})}

    case safe_session_view() do
      {:ok, %{text: text, cursor: cursor} = snap} ->
        apply_key(event, cursor, text, fresh_closers(state, snap))

      _ ->
        state
    end
  end

  # The closers the loop tracks hold while the text is as the loop's own last edit left it: the
  # buffer's version when this key arrives says (the review of item 19: checked here, not on the
  # change notifications, which a burst of keys arrives ahead of).
  defp fresh_closers(%{closers: %{seq: seq}} = state, %{seq: seq}), do: state
  defp fresh_closers(%{closers: nil} = state, _snap), do: state
  defp fresh_closers(state, _snap), do: %{state | closers: nil}

  # Note an edit the loop made, by the version it made.
  defp own_edit(state, %{seq: seq}) do
    edit = {current_buffer(state), seq}
    %{state | own_edits: Enum.take([edit | state.own_edits], 16)}
  end

  defp own_edit(state, _snap), do: state

  # The newest version the loop's own edits made to `buffer` (-1 for none): a notification up to
  # it is already reflected in what the loop did, the loop's own or one queued behind a key.
  defp newest_own_edit(state, buffer) do
    state.own_edits
    |> Enum.filter(&match?({^buffer, _}, &1))
    |> Enum.map(&elem(&1, 1))
    |> Enum.max(fn -> -1 end)
  end

  # Post exactly one :repaint for a burst of dirtying events.
  defp schedule_repaint(%{repaint?: true} = state), do: state

  defp schedule_repaint(state) do
    send(self(), :repaint)
    %{state | repaint?: true}
  end

  ## Panes and tabs (ADR-0038). Session's active buffer is the current pane's shown tab, so the
  ## keymap, the verbs and the MCP surface act on what you are looking at. The loop owns the
  ## other tabs' cursors and every tab's scroll (`Geex.Loop.Panes`).

  defp current_buffer(state) do
    case Panes.current(state.panes) do
      %{buffer: pid} -> pid
      nil -> nil
    end
  end

  # Session's active buffer changed (a file opened, a buffer picked, an agent's open): show it in
  # the current pane, in its tab there or a new one. The loop's own switches arrive here too,
  # already shown. An event that Session has since moved past is ignored, so two quick switches
  # can't bring back the first.
  defp adopt_active(state, nil), do: state

  defp adopt_active(state, pid) do
    cond do
      current_buffer(state) == pid ->
        state

      safe_active_buffer() != {:ok, pid} ->
        state

      true ->
        show_source(state, pid)
    end
  end

  # Show `pid`'s source tab in the current pane (a new one at the end if the pane has none, even
  # where it has the file's preview), at Session's cursor for a new tab, at the tab's own for one
  # the pane had. The loop's own opens come here directly, not through `adopt_active/2`, whose
  # early return fires exactly when the file's preview is current (ADR-0043 §1).
  defp show_source(state, pid) do
    cursor =
      case safe_session_view() do
        {:ok, %{cursor: cursor}} -> cursor
        _ -> {0, 0}
      end

    {panes, kind} = Panes.show(state.panes, pid, cursor)
    # A tab this pane already had keeps the cursor it had here.
    if kind == :existing, do: set_cursor(Panes.current(panes).cursor)
    state = put_panes(%{state | selection: nil, goal: 0, drag: nil}, panes)
    if kind == :existing, do: state, else: grammar_notice(state, pid)
  end

  # An open the loop made: show the file's source tab unless it is the current tab already.
  defp show_opened(state, pid) do
    case Panes.current(state.panes) do
      %{buffer: ^pid, view: :source} -> state
      _ -> if safe_active_buffer() == {:ok, pid}, do: show_source(state, pid), else: state
    end
  end

  # A newly shown file geex could highlight says how, once per language a session: its grammar
  # is in the catalog but not installed, or the one here is built for a tree-sitter ABI this
  # geex doesn't load (ADR-0040 §4, §5). `Alt+Y` then opens on that language.
  # Not while the settings view covers the screen: the hint would be used up unseen.
  defp grammar_notice(%{settings: %Settings{}} = state, _pid), do: state

  defp grammar_notice(state, pid) do
    with %{path: path} when is_binary(path) <- Enum.find(safe_buffers(), &(&1.pid == pid)),
         {status, display} when status in [:available, :needs_update] <-
           Highlight.grammar_status(path),
         %{"name" => lang} <- Geex.Catalog.for_path(path) || Geex.Installed.for_path(path),
         false <- lang in state.hinted do
      notice =
        if status == :available,
          do: "#{display} highlighting available: Alt+Y",
          else: "#{display} highlighting needs an update: Alt+Y"

      %{state | notice: notice, hinted: [lang | state.hinted]}
    else
      _ -> state
    end
  end

  # Open `path` as the current pane's tab, the loop's way: leave this tab, open, and show the
  # buffer now rather than when Session's event comes back, so a key queued behind this one acts
  # on the tab you see.
  defp open_tab(path, state) do
    state = leave(state)

    case safe_open_file(path) do
      {:ok, pid} -> {:ok, pid, show_opened(state, pid)}
      {:error, reason} -> {:error, reason, state}
    end
  end

  # Open `path` where a file pane already has it (`Panes.holding/2`: the current pane, else one
  # showing it, else one with it in another tab), focusing that pane; else as `open_tab/2` does,
  # in the current pane. For a line of output that names a file: stepping through results
  # shouldn't open a file again beside the pane already showing it.
  defp open_where_held(path, state) do
    state = leave(state)

    case safe_open_file(path) do
      {:ok, pid} ->
        state =
          case Panes.holding(state.panes, pid) do
            id when id in [nil, state.panes.pane] ->
              state

            id ->
              state
              |> put_panes(elem(Panes.show(Panes.focus(state.panes, id), pid), 0))
              |> enter()
          end

        {:ok, pid, show_opened(state, pid)}

      {:error, reason} ->
        {:error, reason, state}
    end
  end

  # Before the loop makes another tab current: copy Session's cursor (the current tab's while it
  # is current) into the tab.
  defp leave(state) do
    with %{buffer: pid, view: :source} <- Panes.current(state.panes),
         {:ok, ^pid} <- safe_active_buffer(),
         {:ok, %{cursor: cursor}} <- safe_session_view() do
      %{state | panes: Panes.update_current(state.panes, &%{&1 | cursor: cursor})}
    else
      _ -> state
    end
  end

  # Keep the last session: on the tick, when it changed since it was last kept and no write is
  # on its way, by the writer, off the key loop; on a quit (`:now`), always, waiting for the
  # write (after any still on its way) before the VM stops.
  defp keep_session(%{session: nil} = state, _how), do: state

  defp keep_session(state, how) do
    case safe_start().root do
      nil ->
        state

      root ->
        map = LastSession.encode(leave(state).panes, &path_of/1, state.tree_w, state.edits_h)
        key = session_key(state.session, map)
        opts = [sizes_only: state.session == :sizes]
        state = session_writer(state)

        cond do
          how == :now ->
            LastSession.keep_now(state.session_writer, root, map, opts, 2_000)
            state

          key in [state.session_kept, state.session_pending] ->
            state

          true ->
            LastSession.keep(state.session_writer, root, map, opts)
            %{state | session_pending: key}
        end
    end
  end

  # What a session's change is measured by: a `geex FILE` session keeps only the sizes, so only
  # they count.
  defp session_key(:sizes, map), do: Map.take(map, ["tree_w", "edits_h"])
  defp session_key(_mode, map), do: map

  defp session_writer(%{session_writer: pid} = state) when is_pid(pid) do
    if Process.alive?(pid), do: state, else: session_writer(%{state | session_writer: nil})
  end

  defp session_writer(state), do: %{state | session_writer: LastSession.writer(self())}

  defp path_of(pid), do: safe_status(pid)[:path]

  # How long the warning that a quit would cut a write short is up before a quit may.
  @cut_after_ms 1_000

  # How long a shutdown waits for a save under way (Logan: a slow network disk isn't cut).
  @shutdown_wait_ms 30_000

  @doc false
  # For the test that `Geex.CLI.Signals`'s backstop comes after this wait.
  def shutdown_wait_ms, do: @shutdown_wait_ms

  # Quit: Ctrl-X / Ctrl-Q / Ctrl-C, `quit` / `exit`, the settings view's (2026-11-15). A save under
  # way is waited for, and the status line warns that quitting again cuts it short (Esc: stay). Quit
  # again and geex leaves (2026-11-16, Logan: the first quit warns, the second forces the exit): a
  # save whose write hasn't begun is cancelled; a write under way gets `@cut_after_ms` to finish,
  # then is cut short. Further quits don't leave sooner: a burst of keys from one read, or a key
  # held down, is handled before any frame shows the warning (mod-verify's review). After a signal,
  # a quit cuts the save short the same way once that warning has been up `@cut_after_ms`. Unsaved
  # edits are named first, and the next quit leaves; the ledger keeps them either way (ADR-0033).
  # The second quit, like the first, closes the command line and the settings view, which would draw
  # over the warning.
  defp quit(%{saving: %{quit: q, cut_after: after_ms}} = state) when q in [:now, :shutdown] do
    if now_ms() >= after_ms, do: cut_short(state), else: schedule_repaint(state)
  end

  defp quit(%{saving: %{quit: :waiting}} = state), do: leave_now(to_status_line(state))

  defp quit(%{saving: %{} = saving} = state),
    do: schedule_repaint(%{to_status_line(state) | saving: %{saving | quit: :waiting}})

  defp quit(%{quit_armed: true} = state), do: exit_editor(state)

  defp quit(state) do
    case for(%{dirty: true} = buf <- safe_buffers(), do: buf) do
      [] ->
        exit_editor(state)

      unsaved ->
        notice = unsaved_notice(unsaved)
        schedule_repaint(%{to_status_line(state) | quit_armed: true, notice: notice})
    end
  end

  # A quit's warning, or its wait on a save, is said on the status line: the command line and the
  # settings view, which draw over it, close first (mod-verify's review).
  defp to_status_line(state) do
    state = if Minibuffer.active?(state.minibuffer), do: close_minibuffer(state), else: state
    if state.settings, do: settings_action(:close, state), else: state
  end

  # "unsaved: a.ts, b.ts (kept for next time); quit again to leave". Kept means the buffer has a
  # ledger (ADR-0033); one without (a scratch buffer, the ledger off) is named as not kept.
  defp unsaved_notice(unsaved) do
    names = Enum.map(unsaved, &name_of(&1[:path]))
    lost = for buf <- unsaved, not Map.get(buf, :kept, false), do: name_of(buf[:path])

    kept =
      case lost do
        [] -> " (kept for next time)"
        lost -> " (not kept: " <> few(lost) <> ")"
      end

    "unsaved: " <> few(names) <> kept <> "; quit again to leave"
  end

  # Up to three names, then how many more.
  defp few(names) when length(names) <= 3, do: Enum.join(names, ", ")

  defp few(names),
    do: Enum.join(Enum.take(names, 3), ", ") <> " and #{length(names) - 3} more"

  # Leave now, as a second quit during a save asks: a save whose write hasn't begun is cancelled;
  # one writing is let finish for up to `@cut_after_ms` (the loop doesn't wait on a write that
  # hangs; a disk that hangs still holds the VM's stop, BUG-21), then cut short.
  defp leave_now(state) do
    case cancel_save(state) do
      {:cancelled, state} ->
        exit_editor(state)

      {:writing, %{saving: saving} = state} ->
        cut_after = now_ms() + @cut_after_ms
        leave_by = deadline(@cut_after_ms)
        saving = %{saving | quit: :now, cut_after: cut_after, leave_by: leave_by}
        schedule_repaint(%{state | saving: saving})
    end
  end

  # Leave before the save is done: it begins no write from here (`cancel_save/1`), so none starts
  # while the VM stops, and one under way is cut short.
  defp cut_short(state) do
    {_, state} = cancel_save(state)
    exit_editor(state)
  end

  defp deadline(ms) do
    token = make_ref()
    %{token: token, timer: Process.send_after(self(), {:geex_leave_anyway, token}, ms)}
  end

  # The terminal closing, SIGTERM or SIGHUP: leave, with nobody to ask. A save under way runs on,
  # a save-all to its last file, for up to `@shutdown_wait_ms`, then is cut short: there is no
  # warning to see, so a save the user asked for isn't cancelled (2026-11-17, Logan). A
  # `cancel-save` already made stands. A shutdown while one waits keeps the first deadline; after
  # a second quit, which cut the save short, it changes nothing. Its warning is said on the
  # status line too, the command line and the settings view closed (SIGTERM with the terminal
  # still there; mod-verify's review).
  defp shutdown(%{saving: %{quit: :now}} = state), do: state

  defp shutdown(%{saving: %{}} = state) do
    %{saving: saving} = state = to_status_line(state)
    leave_by = saving.leave_by || deadline(@shutdown_wait_ms)
    saving = %{saving | quit: :shutdown, cut_after: now_ms() + @cut_after_ms, leave_by: leave_by}
    schedule_repaint(%{state | saving: saving})
  end

  defp shutdown(state), do: exit_editor(state)

  # Leave the editor: the last session kept first, then the VM stops (`Geex.stop/0`). The stop's
  # watchdog is armed first, so its 10 s run from the quit: a disk that hangs holds the keep too
  # (BUG-21, mod-verify's review).
  defp exit_editor(state) do
    :ok = Geex.StopWatchdog.arm()
    state = keep_session(state, :now)
    Geex.stop()
    state
  end

  # Make the current tab Session's active buffer, at the cursor it had in this pane. A selection
  # and the goal column belong to the tab you left.
  defp enter(state) do
    case Panes.current(state.panes) do
      # A preview makes its buffer active and leaves Session's cursor as it is: the file's,
      # never a preview's (ADR-0043 §1).
      %{buffer: pid, view: :preview} ->
        safe_set_active(pid)

      %{buffer: pid, cursor: cursor} ->
        safe_set_active(pid)
        set_cursor(cursor)

      nil ->
        :ok
    end

    %{state | selection: nil, goal: 0, drag: nil, closers: nil}
  end

  # The only pane lost its only buffer some other way than Alt+W (an agent closed it, it
  # crashed): show another open buffer, or a new scratch one, as `close_active/0` would.
  defp fallback(state, dead) do
    next =
      case Enum.find(safe_buffers(), &(&1.pid != dead)) do
        %{pid: pid} ->
          pid

        nil ->
          case Geex.BufferSupervisor.start_scratch() do
            {:ok, pid} -> pid
            _ -> nil
          end
      end

    if next do
      safe_set_active(next)
      adopt_active(state, next)
    else
      state
    end
  end

  defp safe_buffers do
    Session.buffers()
  catch
    :exit, _ -> []
  end

  # The last session `Geex.open_paths/1` found (roadmap item 18.9): what to show and keep.
  @doc false
  def restore(r) when is_map(r) do
    if loop = Process.whereis(__MODULE__), do: send(loop, {:geex_restore, r})
    :ok
  end

  # `geex a b c` (`Geex.open_paths/1`): the files as tabs in that order, the first shown. Their
  # opens' own events race this; whatever tabs those added stay, after these.
  @doc false
  def open_tabs(pids) do
    if loop = Process.whereis(__MODULE__), do: send(loop, {:geex_open_tabs, pids})
    :ok
  end

  # The smallest pane a split may make (`Geex.Layout.min_pane/0`): a tab bar, two text rows and the
  # scroll-bar row; a gutter and a few columns of text.
  {min_w, min_h} = Layout.min_pane()
  @min_pane_w min_w
  @min_pane_h min_h

  # Alt+- / Alt+=: split the current pane, unless the halves would be smaller than a pane can be.
  defp split(state, dir) do
    if room_to_split?(state, dir),
      do: switch(state, &Panes.split(&1, dir)),
      else: %{state | notice: "no room to split this pane"}
  end

  defp room_to_split?(state, dir) do
    rect =
      layout(state).editor
      |> Layout.split(state.panes.split)
      |> Enum.find_value(fn {id, rect} -> id == state.panes.pane && rect end)

    case {dir, rect} do
      {:rows, %Geex.Rect{h: h}} -> div(h, 2) >= @min_pane_h
      {:cols, %Geex.Rect{w: w}} -> div(w - 1, 2) >= @min_pane_w
      _ -> false
    end
  end

  ## The preview's toggle (ADR-0043 §1). From a source tab it opens the file's preview, the
  ## source keeping focus, or closes every preview of the file; from a preview it closes that one
  ## and focuses the pane it came from. No key reaches it yet.

  @doc false
  def toggle_preview(state) do
    case Panes.current(state.panes) do
      nil ->
        %{state | notice: "no file to preview"}

      %{view: :preview, from: from} ->
        id = state.panes.pane
        panes = Panes.close_tab_at(state.panes, id, state.panes.panes[id].at)
        panes = if Map.has_key?(panes.panes, from), do: Panes.focus(panes, from), else: panes
        state |> put_panes(panes) |> enter() |> schedule_repaint()

      %{buffer: buf} ->
        case Panes.previews(state.panes, buf) do
          [] -> open_preview(state, buf)
          tabs -> close_previews(state, tabs)
        end
    end
  end

  # With one pane, beside it (or in it, after the source, where a split has no room); with more,
  # in the next pane after the source's, after the tab that pane shows.
  defp open_preview(state, buf) do
    path = safe_status(buf)[:path]
    # Asked once: an install finishing between two asks mustn't change the answer mid-way.
    available = Geex.Markdown.available()

    cond do
      not Geex.Markdown.file?(path) ->
        %{state | notice: "no preview: not a markdown file"}

      # What to install, and Alt+Y opens on its row, as ADR-0040's hint does.
      match?({:error, _}, available) ->
        unavailable(state, elem(available, 1))

      true ->
        ps = state.panes
        tab = Panes.preview_tab(buf, ps.pane)

        state =
          cond do
            map_size(ps.panes) > 1 ->
              put_panes(state, Panes.add_tab(ps, Panes.next_pane(ps, ps.pane), tab))

            room_to_split?(state, :cols) ->
              put_panes(state, Panes.split_beside(ps, :cols, tab))

            true ->
              state = leave(state)
              state |> put_panes(Panes.add_tab(state.panes, ps.pane, tab)) |> enter()
          end

        schedule_repaint(state)
    end
  end

  defp unavailable(state, why) do
    name = Geex.Markdown.to_install(why)
    %{state | notice: Geex.Markdown.describe(why), hinted: [name | state.hinted -- [name]]}
  end

  defp close_previews(state, tabs) do
    # The highest index first in each pane, so the others keep theirs.
    panes =
      tabs
      |> Enum.sort_by(fn {id, i} -> {id, -i} end)
      |> Enum.reduce(state.panes, fn {id, i}, acc ->
        if Map.has_key?(acc.panes, id), do: Panes.close_tab_at(acc, id, i), else: acc
      end)

    state |> put_panes(panes) |> schedule_repaint()
  end

  ## A preview's keys: the scroll keys move it by rows; the keys that don't touch the text (the
  ## panes, the files, save, fast-forward, quit …) do what they do anywhere; the rest say why
  ## they don't (ADR-0043 §1).

  @read_only "the preview is read-only (Alt+P closes it)"
  @preview_actions [
    :select_clear,
    :minibuffer,
    :palette,
    :next_pane,
    :prev_pane,
    :find_file,
    :search,
    :next_match,
    :search_project,
    :search_all,
    :close,
    :toggle_tree,
    :toggle_edits,
    :split_rows,
    :split_cols,
    :tab_prev,
    :tab_next,
    :save,
    :fast_forward,
    :quit,
    :toggle_preview
  ]

  # A paste is an edit: refused, saying why, as other edit keys are (the review of item 19).
  defp preview_key({:paste, _}, state), do: schedule_repaint(%{state | notice: @read_only})

  defp preview_key(event, state) do
    case preview_scroll(event) do
      nil ->
        # A stand-in cursor with a grapheme on each side, so a key that would edit (Backspace,
        # Delete) resolves to its edit, not :ignore.
        case Keymap.resolve(event, {0, 1}, "  ") do
          :ignore -> state
          action when action in @preview_actions -> preview_action(event, state)
          {:tab, _} -> preview_action(event, state)
          _ -> schedule_repaint(%{state | notice: @read_only})
        end

      step ->
        schedule_repaint(scroll_preview(state, state.panes.pane, step))
    end
  end

  defp preview_action(event, state) do
    case safe_session_view() do
      {:ok, %{text: text, cursor: cursor}} -> apply_key(event, cursor, text, state)
      _ -> apply_key(event, {0, 0}, "", state)
    end
  end

  defp preview_scroll({:cmd, :up}), do: -1
  defp preview_scroll({:cmd, :down}), do: 1
  defp preview_scroll({:cmd, :page_up}), do: :page_up
  defp preview_scroll({:cmd, :page_down}), do: :page_down
  defp preview_scroll({:cmd, :line_start}), do: :top
  defp preview_scroll({:cmd, :line_end}), do: :bottom
  defp preview_scroll({:cmd, :top}), do: :top
  defp preview_scroll({:cmd, :bottom}), do: :bottom
  defp preview_scroll(_event), do: nil

  # Scroll pane `id`'s preview tab: by rows, a page (its text rows less one), or to the top or
  # bottom; never above the first row nor past the last row at the bottom of the pane.
  defp scroll_preview(state, id, step) do
    with %{view: :preview, scroll: scroll} = tab <- Panes.shown(state.panes, id),
         {^id, rect} <- pane_rect(state, id) do
      h = preview_text_rows(rect)
      %{rows: rows} = preview_rows(state, tab)
      bottom = max(length(rows) - h, 0)

      to =
        case step do
          :top -> 0
          :bottom -> bottom
          :page_up -> scroll - max(h - 1, 1)
          :page_down -> scroll + max(h - 1, 1)
          n -> scroll + n
        end

      to = to |> min(bottom) |> max(0)
      %{state | panes: Panes.update_shown(state.panes, id, &%{&1 | scroll: to})}
    else
      _ -> state
    end
  end

  # A preview pane's rows: the tab bar, the header, then the rendered rows. Its columns: one of
  # padding by the border, the text, the scroll bar's.
  defp preview_text_rows(rect), do: max(rect.h - 2, 0)
  defp preview_text_width(rect), do: max(rect.w - 2, 1)

  # Switch tabs or panes the loop's way: leave, change, enter.
  defp switch(state, fun), do: state |> leave() |> then(&put_panes(&1, fun.(&1.panes))) |> enter()

  # Set the panes, then watch every buffer in a tab: monitor it, subscribe to its changes and its
  # highlight reactor. Buffers no tab holds any more are let go.
  defp put_panes(state, panes) do
    want = Panes.buffers(panes)

    state =
      Enum.reduce(Map.keys(state.watched), state, fn pid, acc ->
        if MapSet.member?(want, pid), do: acc, else: unwatch(acc, pid)
      end)

    state =
      Enum.reduce(want, state, fn pid, acc ->
        if Map.has_key?(acc.watched, pid), do: acc, else: watch(acc, pid)
      end)

    sync_previews(%{state | panes: panes})
  end

  ## Markdown previews (ADR-0043). A buffer with a preview tab has its preview process attached
  ## (`Geex.Markdown.Preview`, monitored); one with none is let go. The loop owns every preview
  ## tab's row scroll, and tells each process its tabs' text widths.

  defp sync_previews(state) do
    want =
      for id <- Panes.ids(state.panes),
          t <- state.panes.panes[id].tabs,
          Panes.preview?(t),
          into: MapSet.new(),
          do: t.buffer

    state =
      Enum.reduce(Map.keys(state.previews), state, fn buf, acc ->
        if MapSet.member?(want, buf), do: acc, else: drop_preview(acc, buf)
      end)

    state =
      Enum.reduce(want, state, fn buf, acc ->
        if Map.has_key?(acc.previews, buf), do: acc, else: attach_preview(acc, buf)
      end)

    preview_widths(state)
  end

  defp attach_preview(state, buf) do
    entry = %{pid: nil, ref: nil, rows: %{}, last: nil, status: :ok, languages: [], widths: []}

    case Preview.attach(buf, self()) do
      {:ok, pid} -> put_in(state.previews[buf], %{entry | pid: pid, ref: Process.monitor(pid)})
      {:error, _} -> put_in(state.previews[buf], %{entry | status: :stopped})
    end
  end

  defp drop_preview(state, buf) do
    {p, previews} = Map.pop(state.previews, buf)
    if p.ref, do: Process.demonitor(p.ref, [:flush])
    if p.pid, do: Preview.unsubscribe(p.pid, self())
    %{state | previews: previews}
  end

  # Each preview process learns the text widths of its buffer's preview tabs (the pane's width
  # less the scroll bar's column), when they change: a tab opening, a resize, a split's drag. A tab
  # whose new width the loop already has rows of, for the text it shows, moves to them now, since
  # no render will come.
  defp preview_widths(%{previews: previews} = state) when previews == %{}, do: state

  defp preview_widths(state) do
    widths = pane_text_widths(state)

    Enum.reduce(state.previews, state, fn {buf, p}, acc ->
      tabs = Panes.previews(acc.panes, buf)

      ws =
        tabs
        |> Enum.map(fn {id, _i} -> widths[id] end)
        |> Enum.reject(&is_nil/1)
        |> Enum.uniq()
        |> Enum.sort()

      panes =
        Enum.reduce(tabs, acc.panes, fn {id, i}, panes ->
          Panes.update_tab(panes, id, i, &convert_width(&1, widths[id], p))
        end)

      acc = %{acc | panes: panes}

      if ws != p.widths and p.pid do
        Preview.widths(p.pid, ws)
        put_in(acc.previews[buf].widths, ws)
      else
        acc
      end
    end)
  end

  defp convert_width(%{rows_w: from, scroll: scroll} = tab, to, p)
       when is_integer(to) and from != to do
    case {p.rows[from], p.rows[to]} do
      {%{hash: hash} = old, %{hash: hash} = new} ->
        %{tab | scroll: Place.scroll(new.lines, Place.anchor(old.lines, scroll)), rows_w: to}

      _ ->
        tab
    end
  end

  defp convert_width(tab, _to, _p), do: tab

  defp pane_text_widths(state) do
    state
    |> layout()
    |> Map.fetch!(:editor)
    |> Layout.split(state.panes.split)
    |> Map.new(fn {id, rect} -> {id, preview_text_width(rect)} end)
  end

  # A render arrived: each of the buffer's preview tabs whose width it laid out moves to those rows
  # and keeps its place (`Geex.Markdown.Place`): the top row's source line in the rows its scroll
  # indexed, carried through the line map when the render maps from that text, or the line of
  # the user's save. Rows of widths no tab shows any more are let go.
  defp preview_rendered(state, buf, msg) do
    p = state.previews[buf]
    widths = pane_text_widths(state)
    tagged = Map.new(msg.rows, fn {w, rows} -> {w, Map.put(rows, :hash, msg[:hash])} end)

    panes =
      state.panes
      |> Panes.previews(buf)
      |> Enum.reduce(state.panes, fn {id, i}, acc ->
        with w when is_integer(w) <- widths[id],
             %{^w => new} <- tagged do
          Panes.update_tab(acc, id, i, fn tab ->
            old = if tab.rows_w, do: p.rows[tab.rows_w]
            %{tab | scroll: kept_scroll(tab.scroll, old, new, msg), rows_w: w}
          end)
        else
          _ -> acc
        end
      end)

    last =
      case Enum.max_by(tagged, fn {w, _} -> w end, fn -> nil end) do
        {_w, rows} -> rows
        nil -> p.last
      end

    keep =
      for {id, i} <- Panes.previews(panes, buf),
          w <- [widths[id], Enum.at(panes.panes[id].tabs, i).rows_w],
          w != nil,
          into: MapSet.new(),
          do: w

    # A render that finds the queries don't compile against the installed packages says what to
    # update, as opening one with a package missing does (the glyph goes too: `available/0`).
    state =
      case msg.status do
        {:unavailable, why} when p.status != msg.status -> unavailable(state, why)
        _ -> state
      end

    p = %{
      p
      | rows: p.rows |> Map.merge(tagged) |> Map.take(MapSet.to_list(keep)),
        last: last,
        status: msg.status,
        languages: msg.languages
    }

    schedule_repaint(%{state | panes: panes, previews: Map.put(state.previews, buf, p)})
  end

  defp kept_scroll(_scroll, nil, _new, _msg), do: 0

  defp kept_scroll(scroll, old, new, msg) do
    anchor = Place.anchor(old.lines, scroll)

    # The line map holds only from the text it maps from; rows of the same text need none; from
    # any other text the line is kept as it is.
    anchor =
      cond do
        old.hash == msg[:hash] -> anchor
        old.hash != nil and old.hash == msg[:from] -> Place.remap(msg.remap, anchor)
        true -> anchor
      end

    Place.scroll(new.lines, anchor)
  end

  # The rows a preview tab draws and scrolls by: those its scroll indexes, else the last rows of
  # any width (clipped or padded) until rows are applied to it (ADR-0035: one answer counts).
  defp preview_rows(state, %{buffer: buf, rows_w: w}) do
    case state.previews[buf] do
      %{rows: %{^w => rows}} -> rows
      %{last: %{} = rows} -> rows
      _ -> %{rows: [], lines: {}}
    end
  end

  defp preview_current?(state), do: Panes.preview?(Panes.current(state.panes))

  # Whether Page Up/Down would reach a preview: it is current and has the keys.
  defp pages_preview?(state) do
    state.settings == nil and not Minibuffer.active?(state.minibuffer) and
      preview_current?(state) and focused(state, layout(state)) == :editor
  end

  defp watch(state, pid) do
    ref = Process.monitor(pid)
    _ = safe_subscribe_buffer(pid)

    reactor =
      case Reactor.for_buffer(pid) do
        {:ok, r} ->
          Reactor.subscribe(r)
          r

        :error ->
          nil
      end

    put_in(state.watched[pid], %{ref: ref, reactor: reactor})
  end

  # Drop our subscriptions too, not just our monitor: otherwise the buffer and its reactor keep
  # us in their subscriber sets (and keep sending us changes) until they end.
  defp unwatch(state, pid) do
    {%{ref: ref, reactor: reactor}, watched} = Map.pop(state.watched, pid)
    Process.demonitor(ref, [:flush])
    Buffer.unsubscribe(pid, self())
    if is_pid(reactor), do: Reactor.unsubscribe(reactor, self())
    %{state | watched: watched}
  end

  defp reactor_of(state, pid) do
    case state.watched do
      %{^pid => %{reactor: reactor}} -> reactor
      _ -> nil
    end
  end

  ## The mouse (ADR-0039). A file pane under the pointer takes a press (focus it, place the
  ## cursor; Shift or Alt extends the selection, a double-click selects a word), a drag (select,
  ## with auto-scroll past the edge) and the wheel (scroll it, focused or not); its tab bar a
  ## click on a tab, a tab's `×` or the pane's `×`. The tree and the edits list take a click on a
  ## row and the wheel; the status line's "behind disk" a click. Where a cell lands in the text is
  ## `Geex.Loop.Mouse` (pure); on the tab bar, `Geex.Loop.TabBar`.

  # Lines the wheel scrolls per notch; columns, sideways. How often a drag held past the edge
  # scrolls.
  @wheel_lines 3
  @wheel_cols 6
  @drag_tick_ms 50

  defp apply_mouse(%{action: :wheel, button: button, mods: mods} = m, state) do
    step =
      case {button, :shift in mods} do
        {:up, false} -> {0, -@wheel_lines}
        {:down, false} -> {0, @wheel_lines}
        {b, _} when b in [:up, :wheel_left] -> {-@wheel_cols, 0}
        {b, _} when b in [:down, :wheel_right] -> {@wheel_cols, 0}
      end

    case region(state, m.x, m.y) do
      # Over a tab bar the wheel scrolls the bar, a tab a notch, either axis (roadmap item 18.5).
      {:file, id, %{y: y} = rect} when m.y == y ->
        {dx, dy} = step
        schedule_repaint(scroll_tab_bar(state, id, rect, if(dx + dy < 0, do: -1, else: 1)))

      {:file, id, rect} ->
        schedule_repaint(wheel(state, id, rect, step))

      {:tree, rect} ->
        schedule_repaint(scroll_tree(state, rect, elem(step, 1)))

      {:edits, rect} ->
        schedule_repaint(scroll_edits(state, rect, elem(step, 1)))

      {:output, _rect} ->
        schedule_repaint(%{state | output: Output.move(state.output, elem(step, 1))})

      _ ->
        state
    end
  end

  defp apply_mouse(%{action: :press, button: :left} = m, state) do
    # A press, like a key, dismisses a notice and disarms a refused save.
    state =
      schedule_repaint(%{stop_drag(state) | notice: nil, save_armed: false, quit_armed: false})

    case handle_at(state, m.x, m.y) do
      nil -> region_press(state, m)
      target -> start_resize(state, target, m)
    end
  end

  # A handle that moved isn't double-clicked by the next press where it was.
  defp apply_mouse(%{action: :drag, button: :left} = m, %{resizing: %{}} = state),
    do: schedule_repaint(resize_to(%{state | click: nil}, m.x, m.y))

  defp apply_mouse(%{action: :drag, button: :left} = m, %{scrolling: %{}} = state),
    do: schedule_repaint(scroll_bar_to(state, {m.x, m.y}))

  defp apply_mouse(%{action: :drag, button: :left} = m, %{drag: %{}} = state),
    do: drag_to(put_in(state.drag.at, {m.x, m.y}), :move)

  defp apply_mouse(_m, state), do: state

  defp region_press(state, m) do
    case region(state, m.x, m.y) do
      {:file, id, %{y: y} = rect} when m.y == y -> tab_bar_press(state, id, rect, m.x - rect.x)
      {:file, id, rect} -> bar_or_text_press(state, id, rect, m)
      {:tree, rect} -> tree_press(state, rect, m)
      {:edits, rect} -> edits_press(state, rect, m)
      {:output, rect} -> output_press(state, rect, m)
      :status -> status_press(state, m.x)
      nil -> state
    end
  end

  # Focus the pane, then place the cursor where the press landed. The tab bar's row only focuses.
  defp press(state, id, rect, m) do
    now = System.monotonic_time(:millisecond)
    double? = m.mods == [] and Mouse.double?(state.click, now, {m.x, m.y}, :text)
    # Alt as well as Shift: Windows Terminal keeps Shift+click for its own selection.
    extend? = :shift in m.mods or :alt in m.mods
    state = %{enter_pane({:file, id}, state) | click: {now, m.x, m.y, :text}}

    case pane_text(state, id) do
      {tab, text} when m.y > rect.y ->
        {{line, col} = pos, _edge} =
          Mouse.text_pos(text, rect, {tab.scroll, tab.hscroll}, {m.x, m.y}, state.tab_size)

        cond do
          double? ->
            {from, to} = Mouse.word_at(line_at(text, line), col)
            select_to(state, {id, rect}, {line, from}, {line, to}, text)

          extend? ->
            anchor =
              case {state.selection, safe_session_view()} do
                {%Selection{anchor: anchor}, _} -> anchor
                {nil, {:ok, %{cursor: cursor}}} -> cursor
                _ -> pos
              end

            state |> select_to({id, rect}, anchor, pos, text) |> start_drag(id, anchor)

          true ->
            state |> select_to({id, rect}, pos, pos, text) |> start_drag(id, pos)
        end

      _ ->
        state
    end
  end

  # Select from `anchor` to `active` (nothing, when they meet) with the cursor at `active`, and
  # keep the pane's scroll where it is while the cursor stays there (`Panes` `hold`): a cursor
  # placed by the mouse is on screen already, so it shouldn't scroll the text from under it.
  defp select_to(state, {id, rect}, anchor, active, text) do
    set_cursor(active)
    sel = if anchor != active, do: Selection.new(anchor) |> Selection.extend(active)
    panes = Panes.update_shown(state.panes, id, &%{&1 | hold: {active, {rect.w, rect.h}}})

    schedule_repaint(%{
      state
      | panes: panes,
        selection: sel,
        goal: Keymap.goal_column(active, text)
    })
  end

  # The drag remembers its buffer too: if the pane shows another tab when the pointer moves, the
  # anchor means nothing there, and the drag ends.
  defp start_drag(state, id, anchor) do
    buffer = Panes.shown(state.panes, id).buffer
    %{state | drag: %{pane: id, buffer: buffer, anchor: anchor, at: nil, timer: nil}}
  end

  defp stop_drag(state), do: %{state | drag: nil, resizing: nil, scrolling: nil}

  # The pointer moved with the button held (`:move`), or a drag past the edge is due its next
  # step (`:scroll`): select from the drag's anchor to the pointer. Past the edge of the text,
  # scroll that way every @drag_tick_ms until the pointer comes back, the text ends, or the
  # button is let go. The drag ends if its pane isn't current any more or shows another buffer.
  defp drag_to(%{drag: %{pane: id, buffer: buffer, anchor: anchor, at: at} = drag} = state, why) do
    with true <- id == state.panes.pane and not Minibuffer.active?(state.minibuffer),
         {^id, rect} <- pane_rect(state, id),
         {%{buffer: ^buffer} = tab, text} <- pane_text(state, id) do
      {_pos, edge} = Mouse.text_pos(text, rect, {tab.scroll, tab.hscroll}, at, state.tab_size)
      moved = if why == :scroll, do: scrolled(tab, text, rect, edge, state.tab_size), else: tab
      stuck? = why == :scroll and {moved.scroll, moved.hscroll} == {tab.scroll, tab.hscroll}
      state = %{state | panes: Panes.update_shown(state.panes, id, fn _ -> moved end)}

      {pos, edge} =
        Mouse.text_pos(text, rect, {moved.scroll, moved.hscroll}, at, state.tab_size)

      state = select_to(state, {id, rect}, anchor, pos, text)

      cond do
        edge == {0, 0} or stuck? ->
          put_in(state.drag.timer, nil)

        drag.timer ->
          state

        true ->
          ref = make_ref()
          Process.send_after(self(), {:geex_drag_scroll, ref}, @drag_tick_ms)
          put_in(state.drag.timer, ref)
      end
    else
      _ -> stop_drag(state)
    end
  end

  # The wheel over pane `id`: scroll it, keeping its cursor where it is.
  defp wheel(state, id, rect, step) do
    case Panes.shown(state.panes, id) do
      %{view: :preview} -> scroll_preview(state, id, elem(step, 1))
      _ -> wheel_text(state, id, rect, step)
    end
  end

  defp wheel_text(state, id, rect, step) do
    case pane_text(state, id) do
      {tab, text} ->
        hold_scroll(state, id, rect, scrolled(tab, text, rect, step, state.tab_size), text)

      nil ->
        state
    end
  end

  # Show `tab` (scrolled by the mouse) in pane `id`, keeping its cursor where it is, out of view
  # or not (`Panes` `hold`), until a key moves it.
  defp hold_scroll(state, id, rect, tab, text) do
    cursor =
      case {id == state.panes.pane, safe_active_buffer(), safe_session_view()} do
        {true, {:ok, pid}, {:ok, %{cursor: cursor}}} when pid == tab.buffer -> cursor
        _ -> clamp_cursor(tab.cursor, text)
      end

    tab = %{tab | hold: {cursor, {rect.w, rect.h}}}
    %{state | panes: Panes.update_shown(state.panes, id, fn _ -> tab end)}
  end

  ## The scroll bars (ADR-0039 §7). A press on a bar takes its thumb: on the thumb, where it was
  ## pressed; on the track, by the middle, so the text jumps there. Dragging then scrolls the
  ## pane live, the thumb staying under the pointer, until the release. Where the bars are is
  ## `Geex.Loop.ScrollBar` (pure), from the same text and scroll the frame drew.

  defp bar_or_text_press(state, id, rect, m) do
    case Panes.shown(state.panes, id) do
      %{view: :preview} = tab -> preview_press(state, id, rect, tab, m)
      _ -> source_press(state, id, rect, m)
    end
  end

  defp source_press(state, id, rect, m) do
    with {tab, text} <- pane_text(state, id),
         {bar, cell} <-
           ScrollBar.hit(
             ScrollBar.layout(text, rect, {tab.scroll, tab.hscroll}, state.tab_size),
             {m.x, m.y}
           ) do
      now = System.monotonic_time(:millisecond)
      state = %{enter_pane({:file, id}, state) | click: {now, m.x, m.y, :bar}}
      grab = ScrollBar.grab(bar, cell)
      state = %{state | scrolling: %{pane: id, buffer: tab.buffer, axis: bar.axis, grab: grab}}
      scroll_bar_to(state, {m.x, m.y})
    else
      _ -> press(state, id, rect, m)
    end
  end

  # The pointer at `{x, y}` with a thumb held: scroll so the thumb's grabbed cell is under it
  # (along the bar; the pointer may wander off it sideways). The drag ends if the pane shows
  # another buffer now, or has lost that bar.
  defp scroll_bar_to(%{scrolling: %{pane: id, buffer: buffer, axis: :preview}} = state, {_x, y}) do
    with {^id, rect} <- pane_rect(state, id),
         %{view: :preview, buffer: ^buffer} = tab <- Panes.shown(state.panes, id) do
      preview_bar_to(state, id, rect, tab, y)
    else
      _ -> stop_drag(state)
    end
  end

  defp scroll_bar_to(
         %{scrolling: %{pane: id, buffer: buffer, axis: axis, grab: grab}} = state,
         {x, y}
       ) do
    with {^id, rect} <- pane_rect(state, id),
         {%{buffer: ^buffer} = tab, text} <- pane_text(state, id),
         %ScrollBar{} = bar <-
           Enum.find(
             ScrollBar.layout(text, rect, {tab.scroll, tab.hscroll}, state.tab_size),
             &(&1.axis == axis)
           ) do
      at = if axis == :v, do: y - bar.y, else: x - bar.x
      offset = ScrollBar.offset_at(bar, at - grab)
      tab = if axis == :v, do: %{tab | scroll: offset}, else: %{tab | hscroll: offset}
      hold_scroll(state, id, rect, tab, text)
    else
      _ -> stop_drag(state)
    end
  end

  # Scroll a tab by `{columns, lines}`: not above the top or left of the text, and not further
  # down than its last line at the bottom of the pane (nor right than its widest line), unless it
  # was already there.
  defp scrolled(tab, text, rect, {dx, dy}, tab_size) do
    rows = max(rect.h - 2, 1)
    lines = line_count(text)
    bottom = max(lines - rows, 0)
    # The text columns: after the gutter, before the vertical scroll bar when there is one.
    cols = max(rect.w - gutter_width(text) - if(lines > rows, do: 1, else: 0), 1)
    right = max(max_line_width(text, tab_size) - cols, 0)

    %{
      tab
      | scroll: step_within(tab.scroll, dy, bottom),
        hscroll: step_within(tab.hscroll, dx, right)
    }
  end

  defp step_within(at, d, _max) when d < 0, do: max(at + d, 0)
  defp step_within(at, d, max) when d > 0, do: max(min(at + d, max), at)
  defp step_within(at, _d, _max), do: at

  ## Resizing (ADR-0039 step 3, ADR-0038's amendment). The handles: each split's boundary (a
  ## side-by-side split's divider column; a stacked split's second half's top row, where the tab
  ## bars have nothing), the tree's right edge and the band's title row (the edits pane's, or the
  ## output pane's while one is open). An edge dragged left and right shows
  ## `TabBar.handle(:cols)`, one dragged up and down `TabBar.handle(:rows)`. Dragging one
  ## resizes; a double-click on one puts it back (an even split, the default size).

  @handle_cols TabBar.handle(:cols)
  @handle_rows TabBar.handle(:rows)

  # The handle under `{x, y}`, or `nil`: `:tree`, `:edits`, or `{:split, path}`.
  defp handle_at(state, x, y) do
    l = layout(state)
    in_rows? = fn r -> y >= r.y and y < r.y + r.h end
    in_cols? = fn r -> x >= r.x and x < r.x + r.w end

    cond do
      y == l.status ->
        nil

      l.tree && x == l.tree.x + l.tree.w - 1 && in_rows?.(l.tree) ->
        :tree

      l.edits && y == l.edits.y && in_cols?.(l.edits) ->
        :edits

      true ->
        l.editor
        |> Layout.handles(state.panes.split)
        |> Enum.find_value(fn
          %{dir: :cols, node: n, at: at, path: path} ->
            x == at and in_rows?.(n) and {:split, path}

          %{dir: :rows, node: n, at: at, path: path} ->
            y == at and in_cols?.(n) and tab_bar_blank?(state, x, y) and {:split, path}
        end)
    end
  end

  # Whether `{x, y}` is on a tab bar where it has no tab and no `×`: its handle, or a blank.
  defp tab_bar_blank?(state, x, y) do
    case region(state, x, y) do
      {:file, id, %{y: ^y} = rect} ->
        TabBar.hit(tab_bar(state, state.panes.panes[id], rect), x - rect.x) in [nil, :handle]

      _ ->
        false
    end
  end

  # A press on a handle: a double-click puts it back; else the drag begins. The edits pane's
  # title still focuses it, and a stacked split's handle the pane it is on, as before.
  defp start_resize(state, target, m) do
    now = System.monotonic_time(:millisecond)
    double? = Mouse.double?(state.click, now, {m.x, m.y}, :handle)
    state = %{state | click: {now, m.x, m.y, :handle}}

    state =
      case {target, region(state, m.x, m.y)} do
        # The band's title row is one handle, whichever pane the band shows.
        {:edits, _} -> %{state | focus: if(state.output, do: :output, else: :edits)}
        {:tree, _} -> %{state | focus: :tree}
        {{:split, _}, {:file, id, _rect}} -> enter_pane({:file, id}, state)
        _ -> state
      end

    cond do
      # A split's drag remembers the split, in case a pane closes under it (`resize_to/3`).
      not double? -> %{state | resizing: %{target: target, node: node_of(state, target)}}
      target == :tree -> %{state | tree_w: nil}
      target == :edits -> %{state | edits_h: nil}
      true -> %{state | panes: Panes.set_ratio(state.panes, elem(target, 1), 0.5)}
    end
  end

  # The pointer moved with a handle held: put the edge under it. Stored as laid out (clamped), so
  # a later terminal resize starts from what you see.
  # A panel hidden while its edge was held (Alt+T, Alt+E) ends the drag, keeping its size.
  defp resize_to(%{resizing: %{target: :tree}} = state, x, _y) do
    case layout(%{state | tree_w: x + 1}).tree do
      nil -> stop_drag(state)
      tree -> %{state | tree_w: tree.w}
    end
  end

  defp resize_to(%{resizing: %{target: :edits}} = state, _x, y) do
    case layout(%{state | edits_h: state.h - 1 - y}).edits do
      nil -> stop_drag(state)
      edits -> %{state | edits_h: edits.h}
    end
  end

  defp resize_to(%{resizing: %{target: {:split, path} = target, node: was}} = state, x, y) do
    l = layout(state)
    same? = was == node_of(state, target)

    case Enum.find(Layout.handles(l.editor, state.panes.split), &(&1.path == path)) do
      %{dir: dir, node: node} when same? ->
        at = if dir == :cols, do: x, else: y
        ratio = Layout.ratio_at(node, split_at(state.panes.split, path), at)
        %{state | panes: Panes.set_ratio(state.panes, path, ratio)}

      _gone_or_changed ->
        stop_drag(state)
    end
  end

  # A split's direction and panes: the same path names another split after a pane closes.
  defp node_of(state, {:split, path}) do
    case split_at(state.panes.split, path) do
      {dir, _a, _b, _r} = node ->
        {dir, %Geex.Rect{x: 0, y: 0, w: 0, h: 0} |> Layout.split(node) |> ids()}

      _ ->
        nil
    end
  end

  defp node_of(_state, _target), do: nil

  defp ids(laid_out), do: Enum.map(laid_out, &elem(&1, 0))

  # Resizing from the keyboard (roadmap item 18.8): Alt with an arrow moves the focused
  # pane's nearest edge on that axis that way, by a fixed step, kept to the least
  # sizes as a drag is. From a file pane: its innermost split of that direction, else the tree's
  # edge (left and right) or the band's top (up and down). From the tree: its edge. From the
  # edits or output pane: the band's top.
  @resize_cols 4
  @resize_rows 2

  defp resize_by_key(state, dir) do
    axis = if dir in [:left, :right], do: :cols, else: :rows
    d = if dir in [:left, :up], do: -1, else: 1

    case {focused(state, layout(state)), axis} do
      {:tree, :cols} -> resize_tree(state, d * @resize_cols)
      {band, :rows} when band in [:edits, :output] -> resize_band(state, -d * @resize_rows)
      {:editor, axis} -> resize_pane(state, axis, d)
      _ -> state
    end
  end

  defp resize_pane(state, axis, d) do
    l = layout(state)
    path = pane_path(state.panes.split, state.panes.pane)

    inner =
      l.editor
      |> Layout.handles(state.panes.split)
      |> Enum.filter(&(&1.dir == axis and List.starts_with?(path || [], &1.path)))
      |> Enum.max_by(&length(&1.path), fn -> nil end)

    case {inner, axis} do
      {%{path: p, node: node, at: at}, _} ->
        step = if axis == :cols, do: @resize_cols, else: @resize_rows
        ratio = Layout.ratio_at(node, split_at(state.panes.split, p), at + d * step)
        %{state | panes: Panes.set_ratio(state.panes, p, ratio)}

      {nil, :cols} ->
        resize_tree(state, d * @resize_cols)

      {nil, :rows} ->
        resize_band(state, -d * @resize_rows)
    end
  end

  defp resize_tree(state, dw) do
    case layout(state).tree do
      nil -> state
      tree -> %{state | tree_w: layout(%{state | tree_w: tree.w + dw}).tree.w}
    end
  end

  defp resize_band(state, dh) do
    case layout(state).edits do
      nil -> state
      band -> %{state | edits_h: layout(%{state | edits_h: band.h + dh}).edits.h}
    end
  end

  # Where pane `id` is in the split, as `split_at/2`'s path, or `nil`.
  defp pane_path({:pane, id}, id), do: []
  defp pane_path({:pane, _other}, _id), do: nil

  defp pane_path({_dir, a, b, _r}, id) do
    case {pane_path(a, id), pane_path(b, id)} do
      {nil, nil} -> nil
      {nil, p} -> [:b | p]
      {p, _} -> [:a | p]
    end
  end

  defp split_at(split, []), do: split
  defp split_at({_dir, a, _b, _r}, [:a | path]), do: split_at(a, path)
  defp split_at({_dir, _a, b, _r}, [:b | path]), do: split_at(b, path)
  defp split_at(_leaf, _path), do: nil

  # What is under screen cell `{x, y}`: a file pane (`{:file, id, rect}`), the tree or the edits
  # pane (`{:tree | :edits, rect}`), the status line, or nothing (a divider).
  defp region(state, x, y) do
    l = layout(state)
    inside? = fn r -> r != nil and x >= r.x and x < r.x + r.w and y >= r.y and y < r.y + r.h end

    cond do
      y == l.status ->
        :status

      inside?.(l.tree) ->
        {:tree, l.tree}

      inside?.(l.edits) and state.output != nil ->
        {:output, l.edits}

      inside?.(l.edits) ->
        {:edits, l.edits}

      true ->
        # A pane too small to draw (`repaint/1` fills it) takes no click either.
        l.editor
        |> Layout.split(state.panes.split)
        |> Enum.find_value(fn {id, r} ->
          inside?.(r) && r.w >= 3 && r.h >= 3 && {:file, id, r}
        end)
    end
  end

  # A press on a pane's tab bar: a tab shows it, a tab's `×` closes it (as Alt+W does, refused
  # with unsaved edits), the pane's `×` closes the pane. Each focuses the pane first.
  defp tab_bar_press(state, id, rect, x) do
    pane = state.panes.panes[id]
    state = %{state | click: {System.monotonic_time(:millisecond), rect.x + x, rect.y, :tab}}

    case TabBar.hit(tab_bar(state, pane, rect), x) do
      # The pane you were in stays current, unless it is the one closing.
      :close_pane ->
        close_pane(state, id)

      # A mark counting the hidden tabs: scroll the bar a tab that way.
      {:scroll, d} ->
        scroll_tab_bar(state, id, rect, d)

      # The tab already shown, in the current pane: nothing to switch (and the selection stays).
      {:tab, i} when i == pane.at and id == state.panes.pane ->
        %{state | focus: :editor}

      {:tab, i} ->
        state |> enter_pane({:file, id}) |> switch(&Panes.select(&1, i))

      # The preview's glyph: show that tab, then toggle, as a tab's × shows it before closing.
      # The tab already shown in the current pane keeps its selection, as Alt+P does.
      {:toggle_preview, i} when i == pane.at and id == state.panes.pane ->
        toggle_preview(%{state | focus: :editor})

      {:toggle_preview, i} ->
        state |> enter_pane({:file, id}) |> switch(&Panes.select(&1, i)) |> toggle_preview()

      {:close_tab, i} ->
        %{buffer: buf} = tab = Enum.at(pane.tabs, i)

        # Refused without switching to it: the tab holds the only copy of unsaved edits, or of a
        # buffer being saved. A preview's × is never refused (ADR-0043 §1).
        only? = not Panes.preview?(tab) and not Panes.in_other_pane?(state.panes, buf, id)

        cond do
          only? and match?(%{dirty: true}, safe_status(buf)) ->
            name = status_label(safe_status(buf)[:path])

            %{
              state
              | notice: "not closed: #{name} has unsaved changes (save them, or undo them, first)"
            }

          only? and being_saved?(state, buf) ->
            %{state | notice: @being_saved}

          true ->
            state |> enter_pane({:file, id}) |> switch(&Panes.select(&1, i)) |> do_close()
        end

      _nothing_or_handle ->
        enter_pane({:file, id}, state)
    end
  end

  # The pane's `×` (ADR-0039): close the pane and its tabs. Refused while one of its tabs holds the
  # only copy of a buffer with unsaved edits; the only pane never closes. A buffer no other pane
  # has closes with it, as Alt+W's does.
  defp close_pane(state, id) do
    tabs = state.panes.panes[id].tabs

    # The buffers this pane has the only source tabs of; its previews just go.
    own =
      tabs
      |> Enum.reject(&Panes.preview?/1)
      |> Enum.map(& &1.buffer)
      |> Enum.uniq()
      |> Enum.reject(&Panes.in_other_pane?(state.panes, &1, id))

    cond do
      map_size(state.panes.panes) == 1 ->
        %{state | notice: "the only pane doesn't close"}

      dirty = Enum.find(own, &match?(%{dirty: true}, safe_status(&1))) ->
        name = status_label(safe_status(dirty)[:path])

        %{
          state
          | notice:
              "pane not closed: #{name} has unsaved changes (save them, or undo them, first)"
        }

      Enum.any?(own, &being_saved?(state, &1)) ->
        %{state | notice: "pane not closed: a file in it is being saved (cancel-save stops it)"}

      true ->
        state = switch(state, &Panes.close_pane(&1, id))
        Enum.each(own, &safe_close_buffer/1)
        %{state | notice: "closed the pane"}
    end
  end

  # A press on the tree: its title focuses it; a row is highlighted, and a directory opens or
  # closes, a file opens (as Enter does). Its right edge is the divider.
  defp tree_press(state, rect, m) do
    i = state.tree.top + m.y - rect.y - 1
    now = System.monotonic_time(:millisecond)
    # A double-click on a folder would open it and close it again: the second press does nothing.
    double? = Mouse.double?(state.click, now, {m.x, m.y}, :tree)
    state = %{state | focus: :tree, click: {now, m.x, m.y, :tree}}

    case Enum.at(state.tree.rows, i) do
      _ when m.x >= rect.x + rect.w - 1 ->
        state

      _ when m.y == rect.y ->
        state

      nil ->
        state

      %{dir?: true} when double? ->
        state

      row ->
        apply_tree_key({:key, :enter}, put_in(state.tree.sel, i)) |> then(&keep_tree(&1, row))
    end
  end

  # After a click on a directory, the tree stays where it is.
  defp keep_tree(state, %{dir?: true}), do: put_in(state.tree.hold, state.tree.sel)
  defp keep_tree(state, _file), do: state

  # A press on the edits list: its title focuses it; an entry opens, as Enter does.
  defp edits_press(state, rect, m) do
    i = state.edits_view.top + m.y - rect.y - 1
    state = %{state | focus: :edits}

    case m.y > rect.y && Enum.at(state.edits_view.entries, i) do
      %{kind: :earlier} -> state
      entry when is_map(entry) -> open_entry(entry, %{state | focus: :editor, edits_sel: i})
      _ -> state
    end
  end

  # A press in the output pane focuses it and highlights the line pressed (ADR-0042); a press on
  # a link opens it (ADR-0042's 2026-11-23 amendment). The rows have no drag, so the press is the
  # click.
  defp output_press(state, rect, m) do
    out = state.output
    i = Output.first_row(out) + m.y - rect.y - 1

    case m.y > rect.y && Output.link_cols(out, i) do
      {c0, c1} when m.x - rect.x >= c0 and m.x - rect.x < c1 ->
        state = %{state | focus: :output}
        if out.search, do: open_result(state, i), else: open_output_line(state, i)

      _ ->
        out =
          if m.y > rect.y, do: Output.move(out, out.top + m.y - rect.y - 1 - out.sel), else: out

        %{state | focus: :output, output: out}
    end
  end

  # A press on the status line's "behind disk (Alt+D)": fast-forward. Not while a quit waits on a
  # save: the warning leads the line then and the mark isn't drawn (`status_head/2`; mod-verify's
  # review: a press on the warning fast-forwarded).
  defp status_press(%{saving: %{quit: quit}} = state, _x) when quit != nil, do: state

  defp status_press(state, x) do
    with {:ok, %{behind: behind} = snap} when behind not in [nil, false] <-
           safe_session_view(),
         from =
           1 + Width.string(status_label(snap.path) <> if(snap.dirty, do: " [+]", else: "")) + 2,
         true <- x >= from and x < from + Width.string(@behind) do
      do_fast_forward(state)
    else
      _ -> state
    end
  end

  # The wheel over the tree or the edits list scrolls it, leaving its highlighted row (which may
  # go out of view until a key moves it).
  defp scroll_tree(%{tree: tree} = state, rect, d) do
    view =
      scroll_list(
        tree,
        min(tree.sel, max(length(tree.rows) - 1, 0)),
        rect.h - 1,
        length(tree.rows),
        d
      )

    %{state | tree: Map.merge(tree, view)}
  end

  defp scroll_edits(state, rect, d) do
    n = length(state.edits_view.entries)
    sel = min(state.edits_sel, max(n - 1, 0))
    %{state | edits_view: scroll_list(state.edits_view, sel, rect.h - 1, n, d)}
  end

  defp scroll_list(view, _sel, _rows, _count, 0), do: view

  defp scroll_list(%{top: top} = view, sel, rows, count, d),
    do: %{view | top: (top + d) |> min(max(count - rows, 0)) |> max(0), hold: sel}

  # The mouse while the minibuffer is open (ADR-0039): in a picker (the palette, the buffers, the
  # finder) the wheel moves the highlight and a click on a row picks it; a click off the list
  # closes the picker. The other modes take no mouse.
  defp picker_mouse(%{action: :wheel, button: b}, %{minibuffer: %{mode: mode}} = state)
       when mode in @pickers and b in [:up, :down] do
    count = length(candidates(state))
    sel = (state.minibuffer.sel + if(b == :up, do: -1, else: 1)) |> min(count - 1) |> max(0)
    schedule_repaint(%{state | minibuffer: Minibuffer.select(state.minibuffer, sel)})
  end

  defp picker_mouse(%{action: :press, button: :left, y: y}, %{minibuffer: %{mode: mode}} = state)
       when mode in @pickers do
    {candidates, start, rows, top} = popup_window(state)

    cond do
      y == state.h - 1 -> state
      y >= top and y < top + rows -> pick(Enum.at(candidates, start + y - top), state)
      true -> close_minibuffer(state)
    end
  end

  defp picker_mouse(_m, state), do: state

  defp pane_rect(state, id) do
    layout(state).editor
    |> Layout.split(state.panes.split)
    |> Enum.find(fn {pane, _rect} -> pane == id end)
  end

  # Pane `id`'s shown tab and its buffer's text, or `nil` when it has none.
  # A preview has no text to place a caret in, select or scroll by lines: nil (ADR-0043 §1).
  defp pane_text(state, id) do
    with %{buffer: pid, view: :source} = tab <- Panes.shown(state.panes, id),
         {:ok, %{text: text}} <- safe_buffer_view(pid) do
      {tab, text}
    else
      _ -> nil
    end
  end

  # One frame: each file pane (its tab bar, then the text), the dividers between side-by-side
  # panes, the tree and the edits pane, then the status line (the current tab's) or the
  # minibuffer, and the palette's popup on top.
  # The settings view covers the whole screen while it is open (ADR-0040 §7).
  defp repaint(%{settings: %Settings{} = view} = state) do
    screen =
      Settings.draw(
        view,
        settings_rows(view, state),
        state.theme.palette,
        {state.w, state.h},
        state.keys
      )

    Renderer.flush(screen, :hidden)
    state
  end

  defp repaint(state) do
    # A resize or a split's drag changes a preview tab's width: its process lays out again. A
    # search's matches follow the text and the file in view (ADR-0053).
    state = state |> ensure_tree() |> preview_widths()
    active = safe_session_view()
    {state, searched?} = refresh_search(state, active)
    active = if searched?, do: safe_session_view(), else: active
    layout = layout(state)
    entries = if layout.edits && !state.output, do: edits_entries(), else: []
    state = settle_lists(state, layout, entries)
    editing? = focused(state, layout) == :editor
    active_pid = safe_active_buffer()

    {screen, panes, cursor} =
      layout.editor
      |> Layout.split(state.panes.split)
      |> Enum.reduce({Screen.new(state.w, state.h), state.panes, :hidden}, fn {id, rect},
                                                                              {screen, panes,
                                                                               cursor} ->
        current? = id == panes.pane

        case pane_view(panes, id, current?, active, active_pid) do
          # A resize can leave a pane too small to draw (`split/2` refuses to make one): fill it,
          # so nothing the terminal showed there before the resize stays.
          _ when rect.w < 3 or rect.h < 3 ->
            {fill_pane(screen, rect, state.theme), panes, cursor}

          nil ->
            {draw_empty_pane(screen, rect, current? and editing?, state), panes, cursor}

          # A preview: its rows, no gutter, overlay, marks, selection or ruler, and the hardware
          # cursor hidden while it has focus (ADR-0043 §1).
          {tab, :preview} ->
            {pane, tab} = draw_preview(rect, tab, state)
            panes = Panes.update_shown(panes, id, fn _ -> tab end)
            cursor = if current? and editing?, do: :hidden, else: cursor

            screen =
              screen
              |> Screen.blit(pane, rect.x, rect.y)
              |> draw_tab_bar(rect, panes.panes[id], current? and editing?, state)

            {screen, panes, cursor}

          {tab, snap} ->
            {pane, tab, at} = draw_pane(rect, tab, snap, current?, current? and editing?, state)
            panes = Panes.update_shown(panes, id, fn _ -> tab end)
            cursor = if current? and editing?, do: at, else: cursor

            screen =
              screen
              |> Screen.blit(pane, rect.x, rect.y)
              |> draw_tab_bar(rect, panes.panes[id], current? and editing?, state)

            {screen, panes, cursor}
        end
      end)

    screen =
      layout.editor
      |> Layout.dividers(state.panes.split)
      |> Enum.reduce(screen, &draw_divider(&2, &1, state.theme))
      |> draw_tree(layout.tree, state)
      |> draw_band(layout.edits, state, entries)

    {screen, cursor} =
      case active do
        {:ok, snap} -> draw_bottom(screen, state, snap, cursor)
        _ -> draw_bottom(screen, state, nil, cursor)
      end

    # The palette popup (ADR-0028 §3) overlays the rows just above the minibuffer input —
    # painted last so it sits on top of the text; a no-op outside the picker modes.
    screen = draw_palette(screen, state)

    Renderer.flush(screen, cursor)
    %{state | panes: panes}
  end

  # What pane `id` shows: its tab and a view of the tab's buffer at the tab's cursor. The current
  # tab, while it is Session's active buffer, reads Session's view (its cursor lives there); any
  # other tab reads its buffer and keeps its own cursor, which the buffer clamps to the text
  # (another pane's edit can have shortened it).
  defp pane_view(panes, id, current?, active, active_pid) do
    case Panes.shown(panes, id) do
      nil ->
        nil

      %{view: :preview} = tab ->
        {tab, :preview}

      %{buffer: pid} = tab ->
        case {current?, active, active_pid} do
          {true, {:ok, snap}, {:ok, ^pid}} ->
            {tab, snap}

          _ ->
            case safe_buffer_view(pid, tab.cursor) do
              {:ok, snap} -> {tab, snap}
              :error -> nil
            end
        end
    end
  end

  # One file pane, drawn on a screen of its own size: the tab bar row (drawn after, over the
  # whole frame), the text, and the horizontal scroll-bar row at the bottom. Grid mode's ruler
  # (ADR-0027) takes the top text row of the current pane. Returns the pane's screen, the tab
  # with where it scrolled to, and the hardware cursor's place on the frame (or `:hidden`).
  defp draw_pane(rect, tab, snap, current?, focused?, state) do
    %{text: text, cursor: {line, _} = cursor} = snap
    grid? = current? and grid_mode?(state)
    top = if grid?, do: 1, else: 0
    # `est` is the pane as the single-editor drawing below knew it: its text rows, then the
    # scroll-bar row, then one row past the pane (where the old editor's status line sat).
    est = %{state | w: rect.w, h: rect.h}
    h_text = max(text_height(est.h) - top, 0)
    # Reserve the rightmost column for a vertical scroll bar when the buffer overflows the
    # viewport; the text then renders into a one-column-narrower area.
    total = line_count(text)
    vbar? = h_text > 0 and total > h_text
    tw = est.w - if(vbar?, do: 1, else: 0)

    # The scroll holds while the cursor stays where it was, even out of view: after the mouse
    # scrolled this tab or placed its cursor (ADR-0039), and after the pane changed size (the
    # edits pane shown, a split, the terminal resized), so its text stays where it was (BUG-33,
    # ADR-0039's 2026-12-11 amendment). A cursor that moves follows again, and a key that acts on
    # the text drops the hold (`source_key/2`).
    size = {rect.w, rect.h}
    held? = held?(tab, cursor, size)
    scroll = if held?, do: tab.scroll, else: scroll_for(tab.scroll, line, h_text, @scrolloff)

    # `text` (the snapshot) and the overlay (Reactor.render) are read from two processes, so
    # painting assumes they are the same buffer version. A concurrent MCP/reconcile edit landing
    # between the two reads can briefly pair text@vN with spans@v(N+1); the overlay only ever
    # clips (Paint tolerates out-of-range spans) and the change's own repaint corrects it.
    # Only the spans over what the frame shows: the paint asks for the byte ranges it draws, once
    # the horizontal scroll is final, so the reactor copies a screen's spans, not the file's
    # (ADR-0035), nor all of a long line's (BUG-13).
    reactor = reactor_of(state, tab.buffer)

    {screen, {cx, cy}, hscroll} =
      frame(
        text,
        &window_spans(reactor, &1, state.typescript_background),
        state.theme,
        cursor,
        tw,
        h_text,
        scroll,
        tab.hscroll,
        if(current?, do: state.selection),
        not held?,
        state.tab_size,
        search_found(state, tab.buffer, snap)
      )

    gw = gutter_width(text)
    text_w = max(tw - gw, 0)
    content_w = max_line_width(text, state.tab_size)

    # Who wrote the rows shown, from the buffer: the screen's rows, not the file's (BUG-38).
    blame = safe_blame(tab.buffer, scroll, h_text)

    screen =
      screen
      |> agent_marks(blame, 0, h_text, state.theme)
      |> revert_marks(
        if(current?, do: revert_lines(state), else: []),
        scroll,
        h_text,
        gw,
        tw,
        state.theme
      )
      |> Screen.resize(est.w, est.h)
      |> maybe_vscrollbar(vbar?, est.w - 1, h_text, scroll, total, state.theme)
      # Shift the text + scroll bar down past the reserved ruler row, then paint the
      # contextual grid chrome over the now-vacant top row + the text region.
      |> Screen.translate_y(top)
      |> draw_ruler(grid?, gw, text_w, hscroll, state.theme)
      |> draw_grid_lines(grid?, gw, text_w, h_text, top, hscroll, state.theme)
      |> draw_hbar(est, gw, text_w, content_w, hscroll)
      # Down one more, under the tab bar.
      |> Screen.translate_y(1)

    at =
      case {focused?, cursor_target(est.w, h_text, cx, cy, gw)} do
        {true, {x, y}} -> {x + rect.x, y + top + 1 + rect.y}
        _ -> :hidden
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

  # A preview pane on a screen of its own size: the tab bar's row (drawn after), the header, then
  # the rows from the tab's scroll, a vertical scroll bar when they overflow. Rows carry roles and
  # capture names; the theme colours them here (`Geex.Markdown.Style`).
  defp draw_preview(rect, tab, %{theme: %Theme{palette: pal} = theme} = state) do
    w = preview_text_width(rect)
    h = preview_text_rows(rect)
    %{rows: rows} = preview_rows(state, tab)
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
        draw_preview_row(acc, row, y, w, theme)
      end)

    body =
      Screen.new(rect.w, h)
      |> Screen.fill_rect(0, 0, rect.w, h, blank)
      |> Screen.blit(text, 1, 0)
      |> maybe_vscrollbar(total > h, rect.w - 1, h, scroll, total, theme)

    screen =
      Screen.new(rect.w, rect.h)
      |> Screen.fill_rect(0, 0, rect.w, rect.h, blank)
      |> Screen.blit(body, 0, 2)
      |> Screen.draw_text(
        0,
        1,
        palette_clip(" " <> preview_header(state, tab.buffer), rect.w),
        %Cell{
          fg: pal.line_number,
          bg: pal.bg
        }
      )

    {screen, %{tab | scroll: scroll}}
  end

  @cell_attrs [:bold, :italic, :underline, :reverse, :dim, :strike]

  defp draw_preview_row(screen, row, y, w, theme) do
    {screen, _x} =
      Enum.reduce(row.runs, {screen, 0}, fn run, {acc, x} ->
        {text, style} = Geex.Markdown.Style.run(theme, run)

        if x >= w do
          {acc, x}
        else
          cell = %Cell{
            fg: style.fg,
            bg: style.bg,
            attrs: Enum.filter(style.attrs, &(&1 in @cell_attrs))
          }

          {Screen.draw_text(acc, x, y, text, cell), x + Geex.Width.string(text)}
        end
      end)

    screen
  end

  ## The mouse in a preview (ADR-0043 §1): a press focuses the pane and follows a relative link
  ## under it; the vertical scroll bar takes a press and a drag. No caret, selection or drag of
  ## text.

  defp preview_press(state, id, rect, tab, m) do
    h = preview_text_rows(rect)
    %{rows: rows} = preview_rows(state, tab)

    state = %{
      enter_pane({:file, id}, state)
      | click: {System.monotonic_time(:millisecond), m.x, m.y, :bar}
    }

    cond do
      # On the thumb, it is held where it was pressed; on the track, by its middle (ADR-0039 §7).
      m.x == rect.x + rect.w - 1 and length(rows) > h and m.y >= rect.y + 2 ->
        grab = ScrollBar.grab(preview_bar(rect, h, rows, tab.scroll), m.y - rect.y - 2)
        state = %{state | scrolling: %{pane: id, buffer: tab.buffer, axis: :preview, grab: grab}}
        preview_bar_to(state, id, rect, tab, m.y)

      m.y >= rect.y + 2 ->
        row = Enum.at(rows, tab.scroll + m.y - rect.y - 2)
        follow_link(state, tab, row && href_at(row.runs, m.x - rect.x - 1))

      true ->
        state
    end
  end

  # The pointer at row `y` with a preview's thumb held: the scroll that puts the grabbed cell of
  # the thumb under it.
  defp preview_bar_to(state, id, rect, tab, y) do
    h = preview_text_rows(rect)
    %{rows: rows} = preview_rows(state, tab)
    grab = (state.scrolling || %{})[:grab] || 0
    scroll = ScrollBar.offset_at(preview_bar(rect, h, rows, tab.scroll), y - rect.y - 2 - grab)

    schedule_repaint(%{
      state
      | panes: Panes.update_shown(state.panes, id, &%{&1 | scroll: scroll})
    })
  end

  # A preview's vertical bar, as `Geex.Loop.ScrollBar` reads one: in the pane's last column, over
  # its text rows, over the rendered rows.
  defp preview_bar(rect, h, rows, scroll),
    do: %ScrollBar{
      axis: :v,
      x: rect.x + rect.w - 1,
      y: rect.y + 2,
      len: max(h, 1),
      content: length(rows),
      offset: scroll
    }

  defp href_at(runs, col) do
    Enum.reduce_while(runs, 0, fn {text, roles}, x ->
      w = Geex.Width.string(text)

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

  # A relative link to a markdown file opens it in the pane the preview came from (or the current
  # file pane once that one is gone). Other links aren't followed yet (ADR-0043's Deferred).
  defp follow_link(state, _tab, nil), do: state

  defp follow_link(state, tab, href) do
    path = href |> String.split("#") |> hd() |> URI.decode()
    from = safe_status(tab.buffer)[:path]

    cond do
      path == "" or String.match?(href, ~r{\A[a-zA-Z][a-zA-Z0-9+.-]*:}) or
        String.starts_with?(path, "/") or not is_binary(from) ->
        state

      not (String.ends_with?(path, ".md") or String.ends_with?(path, ".markdown")) ->
        %{state | notice: "only links to markdown files are followed: #{href}"}

      true ->
        # Joined first, so a leading `~` names a directory beside the file, not $HOME.
        full = from |> Path.dirname() |> Path.join(path) |> Path.expand()

        if Geex.Disk.regular?(full) do
          target =
            if Map.has_key?(state.panes.panes, tab.from), do: tab.from, else: state.panes.pane

          state = switch(state, &Panes.focus(&1, target))
          open_full(href, full, state)
        else
          %{state | notice: "no such file: #{href}"}
        end
    end
  end

  # The preview's header: the file, and when the preview isn't the buffer, why: `[+]` while the
  # buffer has unsaved edits, "behind" while the disk is ahead, or what the read or process says.
  defp preview_header(state, buf) do
    st = safe_status(buf) || %{}
    status = get_in(state.previews, [buf, :status]) || :ok

    [
      status_label(st[:path]),
      if(st[:dirty], do: "[+]"),
      if(st[:behind], do: "behind"),
      Preview.describe(status)
    ]
    |> Enum.reject(&is_nil/1)
    |> Enum.join(" · ")
  end

  defp fill_pane(screen, rect, %Theme{palette: pal}),
    do:
      Screen.fill_rect(screen, rect.x, rect.y, rect.w, rect.h, %Cell{
        char: " ",
        fg: pal.fg,
        bg: pal.bg
      })

  # A pane with no tabs: its tab bar, and a hint.
  defp draw_empty_pane(screen, rect, focused?, %{theme: %Theme{palette: pal}} = state) do
    screen
    |> Screen.fill_rect(rect.x, rect.y, rect.w, rect.h, %Cell{char: " ", fg: pal.fg, bg: pal.bg})
    |> draw_tab_bar(rect, %{tabs: [], at: 0}, focused?, state)
    |> Screen.draw_text(
      rect.x + 1,
      rect.y + 2,
      palette_clip("no file (Alt+F opens one)", rect.w - 1),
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
  defp draw_tab_bar(screen, rect, pane, focused?, %{theme: %Theme{palette: pal}} = state) do
    bar = tab_bar(state, pane, rect)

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
            i == pane.at -> %Cell{fg: pal.fg, bg: pal.active_line_bg}
            true -> %Cell{fg: pal.line_number, bg: pal.bg}
          end

        Screen.draw_text(acc, rect.x + x, rect.y, palette_clip(label, bar.w - x), style)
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

  # The tab bar's layout for a pane at `rect`: what is drawn, and what a click hits.
  # A pane below the editor's top row is the lower half of a stacked split: its bar keeps the
  # split's handle (ADR-0038 §6).
  defp tab_bar(state, %{tabs: tabs, at: at} = pane, rect) do
    offered? = Geex.Markdown.available() == :ok
    names = Enum.map(tabs, &tab_name(&1, offered?))
    handle? = rect.y > layout(state).editor.y
    first = Panes.bar_first(pane)
    TabBar.layout(names, at, rect.w, map_size(state.panes.panes) > 1, handle?, first)
  end

  # Scroll pane `id`'s tab bar `d` tabs (the wheel over it, a click on a mark): from where it
  # starts now, kept within the tabs by the layout (roadmap item 18.5).
  defp scroll_tab_bar(state, id, rect, d) do
    pane = state.panes.panes[id]
    bar = tab_bar(state, pane, rect)
    moved = tab_bar(state, Map.put(pane, :bar, {pane.at, bar.first + d}), rect)
    %{state | panes: Panes.scroll_bar(state.panes, id, moved.first)}
  end

  # A tab's name on the bar: a markdown file's source tab carries the preview's glyph, while the
  # preview can be offered; a preview's own tab doesn't, its × closes it (ADR-0043 §1).
  defp tab_name(%{view: :preview, buffer: pid}, _offered?), do: tab_label(pid)

  defp tab_name(%{buffer: pid}, true) do
    label = tab_label(pid)
    if Geex.Markdown.file?(safe_status(pid)[:path]), do: {label, :glyph}, else: label
  end

  defp tab_name(%{buffer: pid}, false), do: tab_label(pid)

  defp tab_label(pid) do
    case safe_status(pid) do
      %{path: path, dirty: dirty} -> status_label(path) <> if(dirty, do: " [+]", else: "")
      nil -> "?"
    end
  end

  # A side-by-side split's divider, its handle in the middle (ADR-0039 step 3).
  defp draw_divider(screen, %Geex.Rect{x: x, y: y, h: h}, %Theme{palette: pal}) do
    Enum.reduce(y..(y + h - 1)//1, screen, fn row, acc ->
      Screen.set_cell(acc, x, row, %Cell{char: "│", fg: pal.line_number, bg: pal.bg})
    end)
    |> Screen.set_cell(x, y + div(h, 2), %Cell{
      char: @handle_cols,
      fg: pal.active_line_number,
      bg: pal.bg
    })
  end

  # Two rows at the bottom are reserved: the status line (h-1) and the horizontal scroll
  # bar (h-2). The horizontal-bar row is *always* reserved — even when no line overflows —
  # so showing/hiding the bar never reflows the text vertically. The buffer gets the rest.
  defp text_height(h), do: max(h - 2, 0)

  # The bottom row is the status line, or the **minibuffer** when it is open — which takes
  # over the status row and owns the hardware cursor while active.
  defp draw_bottom(screen, %{minibuffer: mb} = state, snap, buffer_cursor) do
    cond do
      Minibuffer.active?(mb) -> {draw_minibuffer(screen, state), minibuffer_cursor(state)}
      snap == nil -> {draw_empty_status(screen, state), :hidden}
      true -> {draw_status(screen, state, snap), buffer_cursor}
    end
  end

  # Draw the minibuffer over the bottom row: the mode prompt + the typed input, on the
  # **active-line background** (the same tint the cursor's row gets — see cursor_line_overlay/5) so
  # the input field reads as a focused, distinct surface, yet stays clearly different from the
  # reverse-video status bar it replaces.
  # A pre-fill the first key replaces (`Minibuffer.prefill/2`) is drawn the other way round from
  # the row, as selected text reads: reversed, or plain where the row itself is reversed (the
  # terminal palette's `mark` when it doesn't know the terminal's background).
  defp draw_minibuffer(screen, %{w: w, h: h, theme: %Theme{palette: pal}, minibuffer: mb} = state) do
    line = Minibuffer.prompt(mb) <> Minibuffer.value(mb) <> prompt_tail(state)
    style = %Cell{fg: pal.fg, bg: pal.active_line_bg, attrs: pal.mark}

    screen =
      screen
      |> Screen.fill_rect(0, h - 1, w, 1, %{style | char: " "})
      |> Screen.draw_text(0, h - 1, line, style)

    if mb.fresh do
      flipped =
        if :reverse in style.attrs,
          do: List.delete(style.attrs, :reverse),
          else: [:reverse | style.attrs]

      x = Width.string(Minibuffer.prompt(mb))
      Screen.draw_text(screen, x, h - 1, Minibuffer.value(mb), %{style | attrs: flipped})
    else
      screen
    end
  end

  # What follows the search's query in its prompt: the count, and "wrapped" (Q3); the prompt is
  # drawn over the status line, where the count otherwise shows.
  defp prompt_tail(%{minibuffer: %Minibuffer{mode: :search} = mb} = state) do
    tail = [search_count(state), state.search.note] |> Enum.reject(&(&1 in [nil, ""]))
    if tail == [] or Minibuffer.value(mb) == "", do: "", else: "   " <> Enum.join(tail, " · ")
  end

  defp prompt_tail(_state), do: ""

  # The hardware cursor position within the minibuffer: after the prompt, at the input cursor
  # (counted in display columns so a wide glyph in the input shifts it by two).
  defp minibuffer_cursor(%{h: h, minibuffer: mb}) do
    before = Minibuffer.value(mb) |> Geex.Text.graphemes() |> Enum.take(mb.cursor) |> Enum.join()
    {Width.string(Minibuffer.prompt(mb)) + Width.string(before), h - 1}
  end

  # The command-palette popup (ADR-0028 §3): the fuzzy candidate list, drawn over the rows
  # directly **above** the minibuffer input row. The list reads top-to-bottom (best match at
  # the top of the block); pressing Alt+K moves the highlight *down on screen* toward the
  # input, Alt+I up — the on-screen direction matches the editor's own up/down. The highlighted
  # row takes the active-line tint (the same the input row wears), so eye + Enter agree.
  defp draw_palette(screen, %{minibuffer: %Minibuffer{mode: mode} = mb} = state)
       when mode in [:palette, :buffers, :files] do
    {candidates, start, rows, top} = popup_window(state)
    name_col = name_col(mode, candidates, state.w)

    cond do
      candidates == [] ->
        draw_palette_empty(screen, state, empty_hint(state))

      # No vertical room for even one candidate row (a degenerate ≤1-row terminal): draw nothing
      # rather than the empty hint, which would mislead.
      rows == 0 ->
        screen

      true ->
        candidates
        |> Enum.slice(start, rows)
        |> Enum.with_index()
        |> Enum.reduce(screen, fn {entry, i}, acc ->
          draw_palette_row(acc, entry, top + i, start + i == mb.sel, state, name_col)
        end)
    end
  end

  defp draw_palette(screen, _state), do: screen

  # The popup's candidates, the first one shown, how many rows, and the screen row of the first.
  # The window scrolls so the highlighted row (`sel`) stays visible: once the selection passes the
  # first page it rides the bottom of the window. Drawing and a click both read it.
  defp popup_window(%{minibuffer: mb} = state) do
    candidates = candidates(state)
    rows = min(length(candidates), min(@palette_rows, max(state.h - 1, 0)))
    start = mb.sel |> Kernel.-(rows - 1) |> max(0) |> min(max(length(candidates) - rows, 0))
    {candidates, start, rows, state.h - 1 - rows}
  end

  # The band under the editor: the output pane while one is open, else the edits pane.
  defp draw_band(screen, nil, _state, _entries), do: screen

  defp draw_band(screen, rect, %{output: %Output{}} = state, _entries),
    do: draw_output_pane(screen, rect, state)

  defp draw_band(screen, rect, state, entries), do: draw_edits_pane(screen, rect, state, entries)

  # The output pane (ADR-0042): a title row with the command and how it is going, then its
  # lines, the highlighted one tinted while the pane has focus.
  defp draw_output_pane(
         screen,
         %Geex.Rect{x: x, y: y, w: w, h: h},
         %{theme: %Theme{palette: pal}, output: out} = state
       ) do
    focused? = state.focus == :output

    hint =
      cond do
        state.shell && state.shell.kind == :show ->
          " Ctrl-G stops "

        focused? and Output.links?(out) ->
          " Enter opens · #{key_name(state, :next_match)} next · ! again · q closes "

        focused? ->
          " Enter opens · ! again · q closes "

        true ->
          " Alt+> "
      end

    head = "── " <> Output.title(out, now_ms()) <> " "
    rule = String.duplicate("─", max(w - Width.string(head) - Geex.Text.length(hint), 0))

    screen =
      screen
      |> Screen.fill_rect(x, y, w, h, %Cell{char: " ", fg: pal.fg, bg: pal.bg})
      |> Screen.draw_text(x, y, palette_clip(head <> rule <> hint, w), %Cell{
        fg: pal.line_number,
        bg: pal.bg
      })
      |> draw_band_handle({x, y, w}, Width.string(head), Geex.Text.length(hint), pal)

    top = Output.first_row(out)

    out
    |> Output.rows(h - 1)
    |> Enum.with_index()
    |> Enum.reduce(screen, fn {text, i}, acc ->
      row = y + 1 + i
      selected? = focused? and out.top + i == out.sel
      {fg, bg} = if selected?, do: {pal.accent, pal.active_line_bg}, else: {pal.fg, pal.bg}
      attrs = if selected?, do: pal.mark, else: []

      acc
      |> Screen.fill_rect(x, row, w, 1, %Cell{char: " ", fg: fg, bg: bg, attrs: attrs})
      |> Screen.draw_text(x, row, palette_clip(text, w), %Cell{fg: fg, bg: bg, attrs: attrs})
      |> draw_output_link({x, row, w}, out, top + i, text, %Cell{bg: bg, attrs: attrs}, pal)
    end)
  end

  # A line's link (where the resolver found it points, ADR-0042's 2026-11-23 amendment),
  # underlined in the accent over the row just drawn.
  defp draw_output_link(screen, {x, row, w}, out, i, text, %Cell{} = base, pal) do
    with %{at: at, len: len} <- Output.link(out, i),
         {c0, _c1} when c0 < w <- Output.link_cols(out, i) do
      link = text |> binary_part(at, len) |> palette_clip(w - c0)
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
    glyph_w = Geex.Width.string(@handle_rows)
    mid = (x + div(w - glyph_w, 2)) |> max(x + name_w) |> min(x + name_w + rule - glyph_w)

    if rule >= glyph_w,
      do:
        Screen.draw_text(screen, mid, y, @handle_rows, %Cell{
          fg: pal.active_line_number,
          bg: pal.bg
        }),
      else: screen
  end

  # The edits pane (ADR-0034 §6): a title row, then the entries, the highlighted one tinted
  # while the pane has focus (`draw_band/4` draws nothing when it isn't shown).
  defp draw_edits_pane(
         screen,
         %Geex.Rect{x: x, y: y, w: w, h: h},
         %{theme: %Theme{palette: pal}} = state,
         entries
       ) do
    focused? = state.focus == :edits
    hint = if focused?, do: " Enter opens · Esc back ", else: " Alt+> "
    title = "── edits " <> String.duplicate("─", max(w - 9 - Geex.Text.length(hint), 0)) <> hint

    screen =
      screen
      |> Screen.fill_rect(x, y, w, h, %Cell{char: " ", fg: pal.fg, bg: pal.bg})
      |> Screen.draw_text(x, y, palette_clip(title, w), %Cell{fg: pal.line_number, bg: pal.bg})

    screen = draw_band_handle(screen, {x, y, w}, 9, Geex.Text.length(hint), pal)

    if entries == [] do
      Screen.draw_text(screen, x + 2, y + 1, palette_clip("no edits yet", w - 2), %Cell{
        fg: pal.line_number,
        bg: pal.bg
      })
    else
      sel = min(state.edits_sel, length(entries) - 1)
      who_at = EditsPane.who_at(entries, safe_start().root, w)

      entries
      |> EditsPane.lines(safe_start().root, w, h - 1, sel, focused?, state.edits_view.top)
      |> Enum.with_index(y + 1)
      |> Enum.reduce(screen, fn {{text, entry, selected?}, row}, acc ->
        {bg, attrs} =
          if selected? and focused?, do: {pal.active_line_bg, pal.mark}, else: {pal.bg, []}

        # Focused, the highlighted entry is in the accent on the active-line bar, a "disk is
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
        |> Screen.draw_text(x, row, palette_clip(text, w), %Cell{fg: fg, bg: bg, attrs: attrs})
        |> agent_who(entry, text, who_at, {x, row, w}, selected? and focused?, state.theme)
      end)
    end
  end

  # An agent's row: its who column in the session's colour, the colour of its `▌` marks
  # (2026-11-13). The highlighted row keeps the accent, so the bar still reads as one. The row
  # is laid out by display width, so the column's grapheme offset becomes a screen column the
  # same way (a wide character in the file's name takes two; mod-verify's review).
  defp agent_who(screen, %{row: %{who: {:agent, _} = who}}, text, {col, n}, at, highlit?, theme) do
    {x, row, w} = at
    dx = Geex.Width.string(Geex.Text.slice(text, 0, col))

    case {highlit?, Theme.agent_colour(theme, who)} do
      {false, colour} when colour != nil and dx < w ->
        part = text |> Geex.Text.slice(col, n) |> clip_cells(w - dx)
        cell = Screen.get_cell(screen, x + dx, row)
        Screen.draw_text(screen, x + dx, row, part, %{cell | fg: colour})

      _ ->
        screen
    end
  end

  defp agent_who(screen, _entry, _text, _who_at, _at, _highlit?, _theme), do: screen

  # The longest start of `text` that fits in `cols` display columns.
  defp clip_cells(text, cols) do
    text
    |> Geex.Text.graphemes()
    |> Enum.reduce_while({[], 0}, fn g, {acc, used} ->
      used = used + Geex.Width.cells(g)
      if used <= cols, do: {:cont, {[g | acc], used}}, else: {:halt, {acc, used}}
    end)
    |> elem(0)
    |> Enum.reverse()
    |> Enum.join()
  end

  # The file tree (ADR-0034 §5): a title row, then the rows, with a divider on its right edge.
  defp draw_tree(screen, nil, _state), do: screen

  defp draw_tree(screen, %Geex.Rect{w: w, h: h}, %{theme: %Theme{palette: pal}} = state) do
    focused? = state.focus == :tree
    inner = max(w - 1, 0)
    hint = if focused?, do: " a d r · Enter ", else: ""

    title =
      "── files " <> String.duplicate("─", max(inner - 9 - Geex.Text.length(hint), 0)) <> hint

    screen =
      screen
      |> Screen.fill_rect(0, 0, w, h, %Cell{char: " ", fg: pal.fg, bg: pal.bg})
      |> Screen.draw_text(0, 0, palette_clip(title, inner), %Cell{fg: pal.line_number, bg: pal.bg})

    screen =
      Enum.reduce(0..(h - 1)//1, screen, fn row, acc ->
        Screen.draw_text(acc, inner, row, "│", %Cell{fg: pal.line_number, bg: pal.bg})
      end)
      # Its handle (ADR-0039 step 3): drag the edge to resize.
      |> Screen.draw_text(inner, div(h, 2), @handle_cols, %Cell{
        fg: pal.active_line_number,
        bg: pal.bg
      })

    rows = state.tree.rows
    n = max(h - 1, 0)

    if rows == [] do
      empty = if state.tree.reading, do: "reading…", else: "no files"

      Screen.draw_text(screen, 1, 1, palette_clip(empty, inner - 1), %Cell{
        fg: pal.line_number,
        bg: pal.bg
      })
    else
      sel = min(state.tree.sel, length(rows) - 1)
      start = state.tree.top
      {open, current} = tab_files(state)

      rows
      |> Enum.with_index()
      |> Enum.slice(start, n)
      |> Enum.with_index(1)
      |> Enum.reduce(screen, fn {{row, i}, y}, acc ->
        {bg, attrs} =
          if i == sel and focused?, do: {pal.active_line_bg, pal.mark}, else: {pal.bg, []}

        # A file open in a tab is in the accent; the current tab's in bold as well. Focused, the
        # highlighted row is in the accent too, as the edits pane's is.
        bold = if row.path == current and not row.dir?, do: [:bold], else: []

        {fg, attrs} =
          cond do
            i == sel and focused? -> {pal.accent, bold ++ attrs}
            row.dir? -> {pal.line_number, attrs}
            row.path == current -> {pal.accent, [:bold | attrs]}
            MapSet.member?(open, row.path) -> {pal.accent, attrs}
            true -> {pal.fg, attrs}
          end

        mark = if row.dir?, do: if(row.open?, do: "▾ ", else: "▸ "), else: "  "

        text =
          String.duplicate("  ", row.depth) <>
            mark <>
            row.name <>
            if(row.dir?, do: "/", else: "") <>
            if(row[:link?], do: " ↗", else: "")

        acc
        |> Screen.fill_rect(0, y, inner, 1, %Cell{char: " ", fg: fg, bg: bg, attrs: attrs})
        |> Screen.draw_text(0, y, palette_clip(text, inner), %Cell{fg: fg, bg: bg, attrs: attrs})
      end)
    end
  end

  # The files open in a tab of any pane, as the tree's rows name them (relative to its root), and
  # the current tab's. Read each frame, so opening or closing a tab shows on the next one.
  defp tab_files(state) do
    root = safe_start().root
    paths = Map.new(safe_buffers(), &{&1.pid, &1.path})

    rel = fn pid ->
      case paths[pid] do
        path when is_binary(path) and is_binary(root) -> Path.relative_to(path, root)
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

  # The layout for this frame: the tree only once geex knows its root.
  defp layout(state) do
    Layout.resolve(state.w, state.h, %{
      # The band under the editor holds the output pane while one is open (ADR-0042).
      edits: state.edits_shown or state.output != nil,
      tree: state.tree_shown and safe_start().root != nil,
      tree_w: state.tree_w,
      edits_h: state.edits_h,
      least: Layout.least(state.panes.split)
    })
  end

  # Where the tree and the edits list start (ADR-0039): the row the wheel scrolled them to, until a
  # key acts on the list; else where they were, scrolled only as far as keeps the highlighted row in
  # view. (Before the mouse, the window was a function of the highlight alone, so Up from the
  # bottom row scrolled at once.)
  defp settle_lists(state, layout, entries) do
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
    top = if held?, do: top, else: scroll_for(top, sel, rows, 0)
    %{top: top |> min(max(count - rows, 0)) |> max(0), hold: if(held?, do: hold)}
  end

  # Which pane has focus, of those on screen (a pane a resize hid gives it back to the editor).
  defp focused(state, layout) do
    case state.focus do
      :output when layout.edits != nil and state.output != nil -> :output
      :edits when layout.edits != nil and state.output == nil -> :edits
      :tree when layout.tree != nil -> :tree
      _ -> :editor
    end
  end

  ## The settings view (`Alt+Y`, ADR-0040 §7). `Geex.Loop.Settings` is the view; here is what its
  ## actions do to the editor.

  defp open_settings(state) do
    view =
      case state.hinted do
        [lang | _] -> Settings.open(:languages, settings_ctx(state), lang)
        [] -> Settings.open(:languages, settings_ctx(state))
      end

    # Another geex may have installed something since: read the directories again.
    Geex.Installed.refresh()

    %{
      state
      | settings: view,
        settings_theme: state.theme_id,
        settings_saved: Geex.Settings.load()
    }
  end

  defp settings_ctx(state) do
    %{
      theme_id: state.theme_id,
      saved: state.settings_saved,
      tab_size: state.tab_size,
      indent_with: state.indent_with,
      search_key: Map.get(state.keys, {:alt, ?Q}, :search_project),
      installing: MapSet.new(Map.keys(state.installing)),
      keys: state.keys
    }
  end

  defp settings_rows(view, state), do: Settings.rows(view, settings_ctx(state))

  # What Alt+Shift+Q runs: `search-project`, or `search-all` by the General setting.
  defp search_key(state), do: Map.get(state.keys, {:alt, ?Q}, :search_project)

  defp say(%{settings: %Settings{} = view} = state, message),
    do: %{state | settings: Settings.say(view, message)}

  defp say(state, message), do: %{state | notice: message}

  defp settings_action(:none, state), do: state
  defp settings_action(:quit, state), do: apply_action(:quit, {0, 0}, "", state)

  # Closing without choosing a theme puts back the one in use when the view opened.
  defp settings_action(:close, state) do
    state = drop_pending_choices(%{state | settings: nil})

    if state.theme_id != state.settings_theme and is_binary(state.settings_theme),
      do: retheme(state, state.settings_theme),
      else: state
  end

  defp settings_action({:install, name}, state), do: start_install(state, name, nil)

  # An installed theme's update, then the theme chosen, read again from the new files.
  defp settings_action({:update_theme, name}, state),
    do: start_install(drop_pending_choices(state), name, {:update_theme, name})

  defp settings_action({:preview_theme, name}, state), do: retheme(state, name)

  defp settings_action({:choose_theme, name}, state) do
    if name in Theme.names() do
      state = retheme(drop_pending_choices(state), name)

      if state.theme_id == name do
        keep(%{state | settings_theme: name}, "theme", name, "theme #{name} kept")
      else
        state
      end
    else
      start_install(state, name, {:choose_theme, name})
    end
  end

  # General's toggles turn over what geex starts with (settings.json), and the session follows.
  # Unset, the mouse starts on, and the tree and edits pane start as they are now.
  defp settings_action({:toggle, :mouse}, state) do
    on? = state.settings_saved["mouse"] == false
    TerminalIO.set_mouse(on?)
    keep(%{state | mouse: on?, drag: nil}, "mouse", on?, "the mouse is #{onoff(on?)} at start")
  end

  defp settings_action({:toggle, :tree}, state) do
    shown = not at_start(state, "tree", state.tree_shown)
    state = %{state | tree_shown: shown, focus: if(shown, do: state.focus, else: :editor)}
    state = if shown, do: reload_tree(state), else: state
    keep(state, "tree", shown, "the tree is #{onoff(shown)} at start")
  end

  defp settings_action({:toggle, :edits}, state) do
    shown = not at_start(state, "edits", state.edits_shown)
    state = %{state | edits_shown: shown, focus: if(shown, do: state.focus, else: :editor)}
    keep(state, "edits", shown, "the edits pane is #{onoff(shown)} at start")
  end

  # Enter steps through the sizes, 2, 4, 8 and round again.
  defp settings_action({:toggle, :tab_size}, state) do
    i = Enum.find_index(@tab_sizes, &(&1 == state.tab_size)) || -1
    n = Enum.at(@tab_sizes, rem(i + 1, length(@tab_sizes)))
    keep(%{state | tab_size: n}, "tab_size", n, "the tab size is #{n}")
  end

  # Enter steps through follow the file, spaces, tabs.
  defp settings_action({:toggle, :indent_with}, state) do
    next = %{follow: :spaces, spaces: :tabs, tabs: :follow}[state.indent_with]

    keep(
      %{state | indent_with: next},
      "indent_with",
      Atom.to_string(next),
      "indent with: #{indent_label(next)}"
    )
  end

  # What Alt+Shift+Q runs (ADR-0053's 2026-11-13 amendment): `search-project` or `search-all`,
  # kept in settings.json as `search_key`; the bindings take it, so the help shows it.
  defp settings_action({:toggle, :search_key}, state) do
    next = if search_key(state) == :search_all, do: :search_project, else: :search_all
    label = if next == :search_all, do: "search-all", else: "search-project"

    keep(
      %{state | keys: Map.put(state.keys, {:alt, ?Q}, next)},
      "search_key",
      label,
      "Alt+Shift+Q runs #{label}"
    )
  end

  defp settings_action({:toggle, :auto_close}, state) do
    on? = not state.auto_close

    keep(
      %{state | auto_close: on?},
      "auto_close",
      on?,
      "closing pairs as you type is #{onoff(on?)}"
    )
  end

  defp settings_action({:toggle, :typescript_background}, state) do
    on? = not state.typescript_background

    keep(
      %{state | typescript_background: on?},
      "typescript_background",
      on?,
      "the background under TypeScript-only syntax is #{onoff(on?)}"
    )
  end

  defp settings_action({:toggle, :auto_indent}, state) do
    on? = not state.auto_indent

    keep(
      %{state | auto_indent: on?},
      "auto_indent",
      on?,
      "keeping the indent on Enter is #{onoff(on?)}"
    )
  end

  defp settings_action({:toggle, :trim_whitespace}, state) do
    on? = not state.trim_whitespace

    keep(
      %{state | trim_whitespace: on?},
      "trim_trailing_whitespace",
      on?,
      "trimming trailing whitespace on save is #{onoff(on?)}"
    )
  end

  defp settings_action({:toggle, :final_newline}, state) do
    on? = not state.final_newline

    keep(
      %{state | final_newline: on?},
      "final_newline",
      on?,
      "a final newline on save is #{onoff(on?)}"
    )
  end

  defp at_start(state, key, unset) do
    case state.settings_saved[key] do
      on? when is_boolean(on?) -> on?
      _ -> unset
    end
  end

  defp indent_label(:follow), do: "follow the file"
  defp indent_label(other), do: Atom.to_string(other)

  defp onoff(true), do: "on"
  defp onoff(false), do: "off"

  # Keep a setting across starts (`Geex.Settings`), and say so, or that it couldn't be written.
  defp keep(state, key, value, message) do
    case Geex.Settings.put(key, value) do
      :ok ->
        say(%{state | settings_saved: Map.put(state.settings_saved, key, value)}, message)

      {:error, :unreadable} ->
        say(state, "#{message} for now: #{Geex.Settings.path()} isn't valid JSON, left alone")

      {:error, reason} ->
        say(state, "#{message} for now: #{Geex.Settings.path()}: #{inspect(reason)}")
    end
  end

  # The view moved to another tab: highlight that tab's row in use (a theme), else its top.
  defp same_tab_or_reselect(%Settings{tab: tab}, %Settings{tab: tab} = view, _state), do: view

  defp same_tab_or_reselect(_old, view, state),
    do: Settings.reselect(view, settings_rows(view, state))

  # No install still running may choose a theme any more: the user chose, or left.
  defp drop_pending_choices(state),
    do: %{state | installing: Map.new(state.installing, fn {n, i} -> {n, %{i | then: nil}} end)}

  # An install runs in a process of its own (ADR-0035: a download is slow work), which answers
  # `{:geex_install_done, …}`. `then` is what to do when it succeeds.
  defp start_install(state, name, then) do
    if Map.has_key?(state.installing, name) do
      state
    else
      loop = self()

      {pid, ref} =
        spawn_monitor(fn ->
          send(loop, {:geex_install_done, self(), name, Geex.Install.install(name)})
        end)

      state = %{
        state
        | installing: Map.put(state.installing, name, %{pid: pid, ref: ref, then: then})
      }

      say(state, "installing #{name}…")
    end
  end

  # Show the theme named `id`, built again: the terminal theme from the terminal's background as
  # known now, an installed one from its file. A file that won't load keeps the theme shown, and
  # its name.
  defp retheme(state, id \\ nil)

  defp retheme(state, nil), do: retheme(state, state.theme_id)

  defp retheme(state, "terminal" = id),
    do: schedule_repaint(%{state | theme_id: id, theme: Theme.Terminal.theme(state.terminal_bg)})

  defp retheme(state, id) do
    case Theme.named(id) do
      {:ok, theme} ->
        schedule_repaint(%{state | theme_id: id, theme: theme})

      {:error, reason} ->
        schedule_repaint(say(state, "theme #{id} didn't load: #{inspect(reason)}"))
    end
  end

  # Read the root's files the first time the tree is drawn.
  defp ensure_tree(%{tree_shown: true, tree: %{index: nil}} = state), do: reload_tree(state)
  defp ensure_tree(state), do: state

  # Read the root's files in a process of their own, so a huge root never holds up the editor:
  # the rows shown stay until its `{:geex_tree, …}` arrives. One read at a time. Monitored,
  # not linked: if it crashes, the loop says so and carries on.
  defp reload_tree(%{tree: %{reading: {_, _}}} = state), do: state

  defp reload_tree(state) do
    case safe_start().root do
      nil ->
        state

      root ->
        loop = self()
        made = MapSet.to_list(state.tree.made)

        reader =
          spawn_monitor(fn -> send(loop, {:geex_tree, self(), read_tree(root, made, loop)}) end)

        put_in(state.tree.reading, reader)
    end
  end

  # The read also hands the watcher the directories it found, so new files there are seen. The
  # directories made here that still exist are listed too, empty or not.
  defp read_tree(root, made, loop) do
    {files, links} = Tree.list_all(root)
    Tree.Watcher.watch(root, Tree.Watcher.dirs_of(files), loop)
    made = Enum.filter(made, &Geex.Disk.dir?(Path.join(root, &1)))
    {Finder.pack(files), files |> Tree.index() |> Tree.put_links(links) |> Tree.put_dirs(made)}
  end

  # A folder inside a symlinked folder's territory (BUG-24) is listed one level at a time, when it
  # is opened, in a process of its own: a link can point anywhere, somewhere huge or slow. One
  # listing per folder at a time; its answer is `{:geex_tree_link, …}`, the level ready to put in
  # (built in the process, never on the loop: ADR-0035). It starts for a folder not listed yet,
  # or, after a reload, to list again one listed before; for nothing else.
  defp list_level(%{tree: %{index: index} = tree} = state, path) when is_map(index) do
    with true <- Tree.unlisted?(index, path) or Tree.listed_level?(index, path),
         false <- Map.has_key?(tree.links, path),
         root when is_binary(root) <- safe_start().root do
      loop = self()

      reader =
        spawn_monitor(fn ->
          send(loop, {:geex_tree_link, self(), path, Tree.list_level(root, path)})
        end)

      put_in(state.tree.links[path], reader)
    else
      _ -> state
    end
  end

  defp list_level(state, _path), do: state

  # A reader's level put in (its `{:geex_tree_link, …}` answer). The highlight stays on its row's
  # path, or goes to what a file operation just made (`want`) once it shows.
  defp put_link_level(%{tree: %{links: links} = tree} = state, path, level, ref) do
    Process.demonitor(ref, [:flush])
    index = Tree.put_listed(tree.index || %{}, path, level)
    rows = Tree.rows(index, tree.open)
    wanted = tree.want && Enum.find_index(rows, &(&1.path == tree.want))

    sel =
      with nil <- wanted,
           %{path: kept} <- Enum.at(tree.rows, tree.sel),
           i when is_integer(i) <- Enum.find_index(rows, &(&1.path == kept)) do
        i
      else
        i when is_integer(i) -> i
        _ -> min(tree.sel, max(length(rows) - 1, 0))
      end

    want = if wanted, do: nil, else: tree.want

    tree = %{
      tree
      | index: index,
        rows: rows,
        sel: sel,
        want: want,
        links: Map.delete(links, path)
    }

    schedule_repaint(list_open_levels(%{state | tree: tree}))
  end

  # The open folders not listed yet: listed (a level that just arrived can hold one, after a
  # rename or a reload). With `again?` (after a reload), the open levels listed before are
  # listed again too, to stay current; their rows stay on screen meanwhile (`Tree.carry/2`).
  defp list_open_levels(%{tree: tree} = state, again? \\ false) do
    index = tree.index || %{}

    tree.open
    |> Enum.sort()
    |> Enum.filter(&(Tree.unlisted?(index, &1) or (again? and Tree.listed_level?(index, &1))))
    |> Enum.reduce(state, &list_level(&2, &1))
  end

  # Search the files for the finder's query (Alt+F), in a process of its own: the list can be
  # huge (ADR-0035). The previous search is dropped first, so only the newest query's answer
  # counts. A blank query lists the files in order, which costs nothing. No list yet: the
  # tree's read is on its way, and its answer calls this again.
  defp refresh_matches(
         %{minibuffer: %Minibuffer{mode: :files} = mb, tree: %{files: files}} = state
       )
       when is_binary(files) do
    state = stop_matching(state)
    query = Minibuffer.value(mb)

    if String.trim(query) == "" do
      put_in(state.finder.matches, Finder.first(files, @finder_limit))
    else
      loop = self()

      matcher =
        spawn_monitor(fn ->
          send(loop, {:geex_matches, self(), Finder.match(files, query, @finder_limit)})
        end)

      put_in(state.finder.matching, matcher)
    end
  end

  defp refresh_matches(state), do: state

  defp stop_matching(%{finder: %{matching: {pid, ref}}} = state) do
    Process.demonitor(ref, [:flush])
    Process.exit(pid, :kill)
    put_in(state.finder.matching, nil)
  end

  defp stop_matching(state), do: state

  defp edits_entries do
    EditsPane.entries(Session.buffers(), safe_edits_rows(), safe_start().root)
  catch
    :exit, _ -> []
  end

  # Alt+> (`step` 1): the next pane on screen, in the order tree · each file pane (reading
  # order) · edits, wrapping (ADR-0038); Alt+< (`step` -1) the one before (ADR-0051).
  defp next_pane(state, step \\ 1) do
    l = layout(state)
    files = for id <- Panes.ids(state.panes), do: {:file, id}
    band = if state.output, do: :output, else: :edits
    panes = if(l.tree, do: [:tree], else: []) ++ files ++ if(l.edits, do: [band], else: [])

    case panes do
      [{:file, _}] ->
        %{state | notice: "no other pane: the tree and edits pane are hidden (Alt+T, Alt+E)"}

      _ ->
        here =
          case focused(state, l) do
            :editor -> {:file, state.panes.pane}
            pane -> pane
          end

        i = Enum.find_index(panes, &(&1 == here)) || 0
        enter_pane(Enum.at(panes, Integer.mod(i + step, length(panes))), state)
    end
  end

  # The edits pane starts at its newest entry (past the "earlier" divider, when this run has
  # none); the tree re-reads the files; a file pane becomes current, and its tab Session's
  # active buffer.
  defp enter_pane(:edits, state) do
    sel = past_divider(edits_entries(), 0, +1)
    %{state | focus: :edits, edits_sel: sel, edits_view: %{state.edits_view | hold: nil}}
  end

  defp enter_pane(:output, state), do: %{state | focus: :output}

  defp enter_pane(:tree, state) do
    state = reload_tree(state)
    %{state | focus: :tree, tree: %{state.tree | hold: nil}}
  end

  defp enter_pane(state, {:file, _id} = pane), do: enter_pane(pane, state)

  defp enter_pane({:file, id}, state) do
    state = if id == state.panes.pane, do: state, else: switch(state, &Panes.focus(&1, id))
    %{state | focus: :editor}
  end

  # Keys while the tree has focus: up and down move, Enter opens a file or opens/closes a
  # directory, right opens one, left closes one (or, on a file, goes up to its directory), Esc
  # goes back. The motion commands are whatever keys run them (the arrows, Alt+I/J/K/L). The
  # panel chords work as in the edits pane (`panel_chord/2`); other keys do nothing.
  defp apply_tree_key(event, state) do
    # A key shows the highlighted row again, wherever the wheel left the list (ADR-0039).
    tree_key(event, put_in(state.tree.hold, nil))
  end

  defp tree_key(event, %{tree: tree} = state) do
    count = length(tree.rows)
    row = Enum.at(tree.rows, min(tree.sel, count - 1))

    case event do
      {:cmd, :up} ->
        schedule_repaint(put_in(state.tree.sel, max(min(tree.sel, count - 1) - 1, 0)))

      {:cmd, :down} ->
        schedule_repaint(put_in(state.tree.sel, min(tree.sel + 1, max(count - 1, 0))))

      {:cmd, :top} ->
        schedule_repaint(put_in(state.tree.sel, 0))

      {:cmd, :bottom} ->
        schedule_repaint(put_in(state.tree.sel, max(count - 1, 0)))

      {:key, :enter} when is_map(row) and row.dir? ->
        schedule_repaint(set_open(state, row.path, not row.open?))

      {:key, :enter} when is_map(row) ->
        schedule_repaint(
          do_open(Path.join(safe_start().root, row.path), %{state | focus: :editor})
        )

      {:cmd, :right} when is_map(row) and row.dir? ->
        schedule_repaint(set_open(state, row.path, true))

      {:cmd, :left} when is_map(row) and row.dir? and row.open? ->
        schedule_repaint(set_open(state, row.path, false))

      # On a file or a closed directory, Left goes up to the directory it is in.
      {:cmd, :left} when is_map(row) ->
        parent = Path.dirname(row.path)
        i = Enum.find_index(tree.rows, &(&1.path == parent))
        schedule_repaint(if i, do: put_in(state.tree.sel, i), else: state)

      e when e in [{:key, :esc}] ->
        schedule_repaint(%{state | focus: :editor})

      # Add, delete, rename (ADR-0019's 2026-10-19 amendment): the typed verbs' twins, through
      # the same steps.
      {:char, c} when c in ["a", "A"] ->
        dir = if(is_map(row), do: if(row.dir?, do: row.path, else: Path.dirname(row.path)))
        prefix = if dir in [nil, "."], do: "new ", else: "new #{dir}/"
        schedule_repaint(%{state | minibuffer: Minibuffer.open(:command, prefix)})

      {:char, c} when c in ["d", "D"] and is_map(row) ->
        start_file_op(state, {:delete, Path.join(file_root(), row.path)})

      {:char, c} when c in ["r", "R"] and is_map(row) ->
        shown = if row.dir?, do: row.path <> "/", else: row.path
        ask_rename(state, Path.join(file_root(), row.path), shown, row.path)

      _ ->
        panel_chord(event, state)
    end
  end

  ## File operations (ADR-0019's 2026-10-19 amendment): `new`, `mkdir`, `delete`, `rename`, and
  ## the tree's a/d/r. Each step touches the disk, so it runs in a process of its own (ADR-0035)
  ## and the loop acts on its answer (`Geex.Loop.FileOps`).

  # Where a typed path is from: the project root (the tree's root), else where geex started.
  defp file_root do
    start = safe_start()
    start.root || start.dir || File.cwd!()
  end

  defp start_file_op(state, op) do
    loop = self()
    root = file_root()

    {pid, ref} =
      spawn_monitor(fn -> send(loop, {:geex_file_op, self(), FileOps.step(op, root)}) end)

    %{state | file_ops: Map.put(state.file_ops, pid, ref)}
  end

  # A typed path to an absolute one, then `fun` on it; a relative one that leaves the root is
  # refused.
  defp with_path(state, path, fun) do
    case FileOps.resolve(path, file_root()) do
      {:ok, full} ->
        fun.(full)

      {:error, :outside_root} ->
        notice = "#{path} is outside the project root; type an absolute path to go there"
        %{state | notice: notice}
    end
  end

  # The current tab's file, or a notice for a buffer with none.
  defp with_current_file(state, verb, fun) do
    case current_buffer(state) && safe_status(current_buffer(state)) do
      %{path: path} when is_binary(path) -> fun.(path)
      _ -> %{state | notice: "nothing to #{verb}: this buffer has no file"}
    end
  end

  # Ask for the new path of `from`, pre-filled with `input`.
  defp ask_rename(state, from, shown, input) do
    mb = Minibuffer.ask(:ask, "rename #{shown} to: ", input)
    schedule_repaint(%{state | minibuffer: mb, asking: {:rename, from}})
  end

  defp file_op_done({:done, notice}, state), do: %{state | notice: notice}

  defp file_op_done({:confirm, question, op}, state),
    do: %{state | minibuffer: Minibuffer.ask(:confirm, question), asking: op}

  # The directories above a new file count as made here (`new` may have made them): they stay
  # listed while they exist, even once the file is gone.
  defp file_op_done({:open, full, notice}, state) do
    state =
      case tree_path(full) do
        nil -> state
        rel -> update_in(state.tree.made, &Enum.into(ancestors(Path.dirname(rel)), &1))
      end

    state = want_in_tree(state, full)
    state = do_open(full, state)
    %{state | notice: state.notice || notice}
  end

  defp file_op_done({:made_dir, full, notice}, state) do
    state =
      case tree_path(full) do
        nil -> state
        rel -> update_in(state.tree.made, &MapSet.put(&1, rel))
      end

    %{want_in_tree(state, full) | notice: notice}
  end

  # A moved directory keeps its place in the tree: open, or made here, under its new name.
  defp file_op_done({:renamed, from, to, notice}, state) do
    # A buffer's previews read the file at its new path (`Buffer.rename/2` tells no one).
    for {_buf, %{pid: pid}} <- state.previews, is_pid(pid), do: Preview.reread(pid)

    state =
      case {tree_path(from), tree_path(to)} do
        {from_rel, to_rel} when is_binary(from_rel) and is_binary(to_rel) ->
          move = fn set -> MapSet.new(set, &moved(&1, from_rel, to_rel)) end
          state = update_in(state.tree.open, move)
          update_in(state.tree.made, move)

        _ ->
          state
      end

    %{want_in_tree(state, to) | notice: notice}
  end

  defp moved(path, from, to) do
    cond do
      path == from -> to
      String.starts_with?(path, from <> "/") -> String.replace_prefix(path, from, to)
      true -> path
    end
  end

  # The tree's path for `full` (relative to the root), or nil outside it.
  defp tree_path(full) do
    root = safe_start().root
    if root && String.starts_with?(full, root <> "/"), do: Path.relative_to(full, root)
  end

  # Highlight `full` in the tree once a read lists it, with the directories above it open.
  defp want_in_tree(state, full) do
    case tree_path(full) do
      nil ->
        state

      rel ->
        open =
          rel
          |> Path.dirname()
          |> ancestors()
          |> Enum.reduce(state.tree.open, &MapSet.put(&2, &1))

        rows = Tree.rows(state.tree.index || %{}, open)
        %{state | tree: %{state.tree | open: open, rows: rows, want: rel}}
    end
  end

  ## Shell commands (ADR-0042): `!cmd` shows its output in the output pane, `!!` runs the last
  ## one again, `|cmd` replaces the selection with what the selection piped through `cmd` gives.
  ## `Geex.Shell` runs each in a process of its own; its answers come to `shell_said/2`.

  defp now_ms, do: System.monotonic_time(:millisecond)

  @running "a command is still running (Ctrl-G stops it)"
  @needs_tty "this needs a real terminal: run it in a terminal split"
  @overflow "it printed faster than geex can show it: stopped (pipe it through head or tail)"

  defp run_shell(%{shell: %{}} = state, _cmd), do: %{state | notice: @running}

  defp run_shell(state, cmd) do
    if Geex.Shell.Text.full_screen?(cmd),
      do: %{state | notice: @needs_tty, last_shell: cmd},
      else: start_show(state, cmd)
  end

  defp start_show(state, cmd) do
    {pid, ref} = Shell.start(cmd, cwd: file_root())
    Process.send_after(self(), :geex_shell_tick, 1_000)

    %{
      state
      | shell: %{pid: pid, ref: ref, kind: :show, stopping: false, tty: false},
        last_shell: cmd,
        focus: :output,
        search: %{state.search | last: :output}
    }
    |> put_output(Output.new(cmd, :show, now_ms()))
  end

  # Show `out` in the output pane as a new pane, its id announced to the resolver so the work
  # still queued for the old one is dropped (ADR-0042's 2026-11-23 amendment). One resolver
  # serves every pane: a stalled disk holds one of its calls, never one per pane.
  defp put_output(state, out) do
    state = state |> new_pane() |> ensure_resolver()
    feed_resolver(%{state | output: %{out | id: state.pane_seq}})
  end

  # A new pane id, announced: what the resolver has queued for an older pane is dropped. Closing
  # the pane takes one too, so nothing is resolved for a pane no longer shown.
  defp new_pane(state) do
    id = state.pane_seq + 1
    if state.resolver, do: Geex.Loop.Resolver.pane(state.resolver.pid, id)
    %{state | pane_seq: id}
  end

  defp ensure_resolver(%{resolver: %{}} = state), do: state

  defp ensure_resolver(state) do
    {pid, ref} = Geex.Loop.Resolver.start(state.resolver_opts)
    Geex.Loop.Resolver.pane(pid, state.pane_seq)
    %{state | resolver: %{pid: pid, ref: ref}}
  end

  # Send the resolver the finished lines it hasn't seen, unless a batch is still out.
  defp feed_resolver(%{output: %Output{} = out, resolver: %{pid: pid}} = state) do
    case Output.take_unsent(out) do
      {_out, _first, []} ->
        state

      {out, first, lines} ->
        kind = if out.search, do: :search, else: :show
        Geex.Loop.Resolver.resolve(pid, out.id, kind, file_root(), first, lines)
        %{state | output: out}
    end
  end

  defp feed_resolver(state), do: state

  defp run_pipe(%{shell: %{}} = state, _cmd), do: %{state | notice: @running}

  defp run_pipe(state, cmd) do
    if preview_current?(state), do: read_only(state), else: start_pipe(state, cmd)
  end

  defp read_only(state), do: schedule_repaint(%{state | notice: @read_only})

  defp start_pipe(state, cmd) do
    with false <- Geex.Shell.Text.full_screen?(cmd),
         %Selection{anchor: a, active: b} = sel when a != b <- state.selection,
         {:ok, pid} <- safe_active_buffer(),
         {:ok, %{text: text}} <- safe_buffer_view(pid),
         range = Selection.range(sel),
         {:ok, input} <- Doc.slice(Doc.new(text), range) do
      {rpid, ref} = Shell.start(cmd, cwd: file_root(), input: input)

      shell = %{
        pid: rpid,
        ref: ref,
        kind: :pipe,
        stopping: false,
        tty: false,
        cmd: cmd,
        buffer: pid,
        text: text,
        range: range,
        input: input,
        started: now_ms()
      }

      %{state | shell: shell, notice: "running | #{cmd} (Ctrl-G stops it)"}
    else
      true -> %{state | notice: @needs_tty}
      _ -> %{state | notice: "| needs a selection to pipe (Alt+S starts one)"}
    end
  end

  defp stop_shell(%{shell: shell} = state) do
    Shell.stop(shell.pid)
    %{state | shell: %{shell | stopping: true}, notice: "stopping…"}
  end

  defp shell_said({:lines, lines, partial}, %{output: %Output{}} = state),
    do: feed_resolver(%{state | output: Output.add(state.output, lines, partial)})

  # The pane was closed while the command ran: its output goes nowhere.
  defp shell_said({:lines, _, _}, state), do: state

  defp shell_said(:needs_tty, state),
    do: %{state | shell: %{state.shell | tty: true}, notice: @needs_tty}

  # A project search's first lines came; the rest go unread (Q12).
  defp shell_said(:capped, %{output: %Output{} = out} = state),
    do: %{state | shell: Map.put(state.shell, :capped, true), output: %{out | capped: true}}

  defp shell_said(:capped, state), do: state

  defp shell_said(:overflow, state),
    do: %{state | shell: Map.put(state.shell, :overflow, true), notice: @overflow}

  defp shell_said({:exit, status}, %{shell: shell} = state) do
    Process.demonitor(shell.ref, [:flush])

    how =
      cond do
        shell.tty -> :needs_tty
        shell[:overflow] -> :overflow
        true -> {:exit, status}
      end

    output = state.output && Output.finish(state.output, how, now_ms())

    notice =
      cond do
        shell.tty -> @needs_tty
        shell[:overflow] -> @overflow
        shell[:capped] -> "the first #{@search_results} lines are shown; the rest weren't read"
        match?(%Output{search: %{}, count: 0}, output) and status == 1 -> "no matches"
        shell.stopping and state.notice == "stopping…" -> nil
        true -> state.notice
      end

    feed_resolver(%{state | shell: nil, output: output, notice: notice})
  end

  defp shell_said({:piped, status, out, err}, %{shell: shell} = state) do
    Process.demonitor(shell.ref, [:flush])
    state = %{state | shell: nil}

    cond do
      shell.tty ->
        %{state | notice: @needs_tty <> "; the text is unchanged"}

      shell.stopping ->
        %{state | notice: "| #{shell.cmd} stopped; the text is unchanged"}

      out == :too_big ->
        notice = "| #{shell.cmd} printed more than 64 MB: stopped; the text is unchanged"
        %{state | notice: notice}

      status != 0 ->
        output =
          Output.new(shell.cmd, :pipe, shell.started)
          |> Output.append(err)
          |> Output.finish({:exit, status}, now_ms())

        notice = "| #{shell.cmd} failed (exit #{status}); the text is unchanged"
        search = %{state.search | last: :output}
        put_output(%{state | focus: :output, notice: notice, search: search}, output)

      true ->
        replace_selection(state, shell, out)
    end
  end

  # The selection's text, piped, becomes the command's stdout: one recorded edit, yours, so one
  # Alt+Z takes it back. Only while the buffer is the one shown and unchanged since it began.
  # Output ending in a newline loses it when the selection didn't end in one (`sort`, `fmt` …).
  defp replace_selection(state, shell, out) do
    if preview_current?(state), do: read_only(state), else: replace_selection!(state, shell, out)
  end

  defp replace_selection!(state, shell, out) do
    text = shell.text

    same? =
      safe_active_buffer() == {:ok, shell.buffer} and
        match?({:ok, %{text: ^text}}, safe_buffer_view(shell.buffer))

    if same? do
      out =
        if String.ends_with?(out, "\n") and not String.ends_with?(shell.input, "\n"),
          do: Geex.Text.slice(out, 0..-2//1),
          else: out

      {from, _to} = shell.range
      landing = cursor_after_insert(from, out, text)
      state = apply_clipboard_edit(state, replace_cmd(shell.range, out), landing)
      %{state | notice: "| #{shell.cmd} replaced the selection (Alt+Z takes it back)"}
    else
      %{state | notice: "the text changed while | #{shell.cmd} ran; nothing replaced"}
    end
  end

  # Keys while the output pane has focus: up and down move, line start and end (and top and
  # bottom, Home and End) go to the top and the bottom, Enter opens the `path:line` on the
  # highlighted line, `!` runs the command again, `q` closes the pane (stopping the command), Esc
  # goes back.
  defp apply_output_key(event, %{output: out} = state) do
    case event do
      {:cmd, :up} ->
        schedule_repaint(%{state | output: Output.move(out, -1)})

      {:cmd, :down} ->
        schedule_repaint(%{state | output: Output.move(out, +1)})

      {:cmd, top} when top in [:line_start, :top] ->
        schedule_repaint(%{state | output: Output.move(out, -out.sel)})

      {:cmd, bottom} when bottom in [:line_end, :bottom] ->
        schedule_repaint(%{state | output: Output.move(out, Output.size(out))})

      {:key, :enter} when out.search != nil ->
        schedule_repaint(open_result(state, out.sel))

      {:key, :enter} ->
        schedule_repaint(open_output_line(state, out.sel))

      {:char, "!"} ->
        cond do
          state.shell != nil -> %{state | notice: @running}
          out.kind == :pipe -> %{state | notice: "Alt+M, then Up, runs a | again"}
          true -> schedule_repaint(run_shell(state, out.cmd))
        end

      {:char, c} when c in ["q", "Q"] ->
        schedule_repaint(close_output(state))

      {:key, :esc} ->
        schedule_repaint(%{state | focus: :editor})

      _ ->
        panel_chord(event, state)
    end
  end

  defp close_output(state) do
    state = if state.shell && state.shell.kind == :show, do: stop_shell(state), else: state
    %{new_pane(state) | output: nil, focus: :editor}
  end

  # Open line `i` of a `!` command's output (Enter, a click or Alt+N), which becomes the line
  # Alt+N steps on from (ADR-0042's 2026-11-23 amendment). Where the resolver found it points,
  # else (not answered yet, or naming no file from the root) as the line reads.
  defp open_output_line(%{output: out} = state, i, wrapped? \\ false) do
    state = %{state | output: %{out | sel: i, follow: false, at: i}}
    state = put_in(state.search.last, :output)

    case Output.link(out, i) do
      %{full: full, path: path, line: line, col: col} ->
        state = open_at(state, full, path, line, col)
        if wrapped?, do: %{state | notice: "wrapped to the first location"}, else: state

      nil ->
        open_location(state, Output.line(out, i))
    end
  end

  # Open the file a line of output names, at its line and column.
  defp open_location(state, nil), do: state

  defp open_location(state, text) do
    case Geex.Shell.Text.location(text) do
      nil ->
        %{state | notice: "no path:line on this line"}

      {path, line, col} ->
        case FileOps.resolve(path, file_root()) do
          {:ok, full} -> open_at(state, full, path, line, col)
          _ -> %{state | notice: "no such file here: #{path}"}
        end
    end
  end

  # Open `full` (named `path`) at `line` and `col` (1-based, `col` nil for the line's start). One
  # look at the disk, for the one file opened: a link's file may have gone since it was found.
  defp open_at(state, full, path, line, col) do
    if Geex.Disk.regular?(full) do
      # The cursor moves only once the file is shown: a failed open leaves the tab you were on
      # (perhaps a preview, whose buffer's cursor it must not move) as it was.
      case open_where_held(full, state) do
        {:ok, _pid, state} ->
          set_cursor({line - 1, (col || 1) - 1})
          %{state | focus: :editor, goal: (col || 1) - 1, selection: nil}

        {:error, reason, state} ->
          %{state | notice: "couldn't open #{path}: #{inspect(reason)}"}
      end
    else
      %{state | notice: "no such file here: #{path}"}
    end
  end

  # "a/b" → ["a", "a/b"]; "." → [].
  defp ancestors("."), do: []

  defp ancestors(dir) do
    dir
    |> Path.split()
    |> Enum.scan(&Path.join(&2, &1))
  end

  # The chords that work from either panel (ADR-0037): the minibuffer, the palette, the next
  # pane or the one before (ADR-0051), open a file, show or hide the tree and the edits pane, and quitting. The openers go
  # through the same branches the editor's keys use (`apply_key/4`); `apply_action/4` has no
  # clause for them.
  @panel_actions [
    :next_pane,
    :prev_pane,
    :find_file,
    :search,
    :next_match,
    :search_project,
    :search_all,
    :toggle_tree,
    :toggle_edits,
    :quit
  ]

  defp panel_chord(event, state) do
    case Keymap.resolve(event, {0, 0}, "") do
      :minibuffer -> open_minibuffer(state)
      :palette -> schedule_repaint(%{state | minibuffer: Minibuffer.open(:palette)})
      action when action in @panel_actions -> apply_action(action, {0, 0}, "", state)
      _ -> state
    end
  end

  defp set_open(%{tree: tree} = state, dir, open?) do
    open = if open?, do: MapSet.put(tree.open, dir), else: MapSet.delete(tree.open, dir)
    state = %{state | tree: %{tree | open: open, rows: Tree.rows(tree.index || %{}, open)}}
    # Opened: listed, or listed again if it was (what it held may have changed while closed: N1).
    if open?, do: list_level(state, dir), else: state
  end

  # Keys while the edits pane has focus: move, Enter, back to the editor. The minibuffer, the
  # palette and quitting work from here too; other keys do nothing (they'd edit a buffer you
  # aren't looking at).
  defp apply_edits_key(event, state) do
    state = put_in(state.edits_view.hold, nil)
    entries = edits_entries()
    count = length(entries)

    case event do
      {:cmd, :up} ->
        sel = max(min(state.edits_sel, count - 1) - 1, 0)
        schedule_repaint(%{state | edits_sel: past_divider(entries, sel, -1)})

      {:cmd, :down} ->
        sel = min(state.edits_sel + 1, max(count - 1, 0))
        schedule_repaint(%{state | edits_sel: past_divider(entries, sel, +1)})

      {:cmd, :top} ->
        schedule_repaint(%{state | edits_sel: past_divider(entries, 0, +1)})

      {:cmd, :bottom} ->
        schedule_repaint(%{state | edits_sel: past_divider(entries, max(count - 1, 0), -1)})

      {:key, :enter} ->
        case Enum.at(edits_entries(), min(state.edits_sel, count - 1)) do
          nil -> state
          entry -> schedule_repaint(open_entry(entry, %{state | focus: :editor}))
        end

      {:key, :esc} ->
        schedule_repaint(%{state | focus: :editor})

      _ ->
        panel_chord(event, state)
    end
  end

  # The "earlier" divider is never highlighted: a step onto it goes one further, unless there is
  # no further (the divider first or last), when it stays where it was.
  defp past_divider(entries, sel, step) do
    case Enum.at(entries, sel) do
      %{kind: :earlier} ->
        next = sel + step
        if next >= 0 and next < length(entries), do: next, else: sel - step

      _ ->
        sel
    end
  end

  # Enter on an entry: a "disk is newer" row opens the file and fast-forwards it; any other row
  # opens the file as it is now, at the first line that write changed when its group is still in
  # the history. A file gone since (and not open) says so: opening it would start an empty one.
  defp open_entry(%{kind: :earlier}, state), do: state

  defp open_entry(%{kind: :behind, path: path}, state) do
    case open_tab(path, state) do
      {:ok, _pid, state} -> do_fast_forward(state)
      {:error, reason, state} -> %{state | notice: "couldn't open #{path}: #{inspect(reason)}"}
    end
  end

  defp open_entry(%{kind: :edit, path: path, row: row}, state) do
    there? = Geex.Disk.exists?(path) or Geex.BufferSupervisor.whereis(path) != :error

    case if(there?, do: open_tab(path, state), else: {:gone, state}) do
      {:gone, state} ->
        %{state | notice: "#{EditsPane.relative(path, safe_start().root)} no longer exists"}

      {:ok, pid, state} ->
        if line = row.tool_use && first_line_of(pid, row.tool_use), do: set_cursor({line, 0})
        state

      {:error, reason, state} ->
        %{state | notice: "couldn't open #{path}: #{inspect(reason)}"}
    end
  end

  # The first line still credited to the group that tool call's write landed in.
  defp first_line_of(pid, tool_use) do
    snap = Buffer.snapshot(pid)

    group =
      Enum.find_value(snap.history, fn %{meta: meta} ->
        with %{group: group} = stamp <- meta.reconcile,
             true <-
               match?({:agent, %{tool_use: ^tool_use}}, meta.actor) or
                 tool_use in Map.get(stamp, :chain, []) do
          group
        else
          _ -> nil
        end
      end)

    group && Enum.find_index(snap.blame, &match?({_actor, ^group}, &1))
  catch
    :exit, _ -> nil
  end

  defp safe_edits_rows do
    Edits.rows()
  catch
    :exit, _ -> []
  end

  defp safe_subscribe_edits do
    Edits.subscribe(self())
  catch
    :exit, _ -> :ok
  end

  defp safe_start do
    Session.start()
  catch
    :exit, _ -> %{dir: nil, root: nil}
  end

  # What the popup lists: the command catalog, the open buffers (ADR-0034), or the finder's
  # files, filtered by the input. Draw, Enter and the highlight moves all read it, so they agree
  # on what is where.
  # A command's keys before what it does (ADR-0047), read from the bindings. Ranked in
  # ADR-0048's bands: a good name match, then what the key the query names runs (`alt+k`,
  # `enter`), then the loose matches. Found by its key, an entry for several commands is the
  # one that key runs (`alt+5` is `tab 5`).
  defp candidates(%{minibuffer: %Minibuffer{mode: :palette} = mb} = state) do
    query = Minibuffer.value(mb)
    key_of = &Bindings.named_command(state.keys, Catalog.commands(&1), query)

    for entry <- Catalog.search(query, &(key_of.(&1) != nil)) do
      entry =
        case key_of.(entry) do
          nil -> entry
          command -> Catalog.narrow(entry, command)
        end

      commands = Catalog.commands(entry)

      case Bindings.labels(state.keys, commands, range: length(commands) > 1) do
        "" -> entry
        keys -> %{entry | description: keys <> " · " <> entry.description}
      end
    end
  end

  defp candidates(%{minibuffer: %Minibuffer{mode: :buffers} = mb}),
    do: buffer_candidates(Minibuffer.value(mb))

  # The file's name, then the directory it is in.
  defp candidates(%{minibuffer: %Minibuffer{mode: :files}, finder: finder}) do
    for path <- finder.matches do
      dir = Path.dirname(path)

      %{
        name: Path.basename(path),
        description: if(dir == ".", do: "", else: dir),
        invoke: {:file, path}
      }
    end
  end

  # One row per open buffer, most recent first: the file name (with ` [+]` when it has unsaved
  # edits) and where it is. A filter keeps the rows it fuzzy-matches, best first.
  defp buffer_candidates(query) do
    rows =
      for %{pid: pid, path: path, dirty: dirty} <- Session.buffers() do
        %{
          name: status_label(path) <> if(dirty, do: " [+]", else: ""),
          description: if(path, do: EditsPane.relative(path, safe_start().root), else: ""),
          invoke: {:buffer, pid}
        }
      end

    case String.trim(query) do
      "" ->
        rows

      q ->
        rows
        |> Enum.map(&{&1, Fuzzy.score(&1.name <> " " <> &1.description, q)})
        |> Enum.reject(fn {_row, score} -> is_nil(score) end)
        |> Enum.sort_by(fn {_row, score} -> -score end)
        |> Enum.map(fn {row, _score} -> row end)
    end
  end

  # Names line up at the longest one listed, plus two, up to half the width (ADR-0048 §3).
  defp name_col(_mode, candidates, w) do
    longest = candidates |> Enum.map(&Geex.Text.length(&1.name)) |> Enum.max(fn -> 0 end)
    min(longest + 2, max(div(w, 2), 1))
  end

  # One candidate row: `name` padded to a column, then its description, on the theme bg —
  # or the active-line tint when highlighted (the Enter target).
  defp draw_palette_row(screen, entry, y, selected?, %{w: w, theme: %Theme{palette: pal}}, col) do
    {bg, attrs} = if selected?, do: {pal.active_line_bg, pal.mark}, else: {pal.bg, []}
    name_fg = if selected?, do: pal.fg, else: pal.active_line_number
    # A name longer than the column (a narrow terminal caps it at half the width) is clipped
    # to leave one space before its keys.
    label = entry.name |> Geex.Text.slice(0, max(col - 1, 0)) |> String.pad_trailing(col)

    screen
    |> Screen.fill_rect(0, y, w, 1, %Cell{char: " ", fg: pal.fg, bg: bg, attrs: attrs})
    |> Screen.draw_text(0, y, palette_clip(label <> entry.description, w), %Cell{
      fg: name_fg,
      bg: bg,
      attrs: attrs
    })
    # Re-tint the description (past the name column) in the dimmer fg so the name stands out.
    |> Screen.draw_text(
      col,
      y,
      palette_clip(entry.description, w - col),
      %Cell{
        fg: pal.line_number,
        bg: bg,
        attrs: attrs
      }
    )
  end

  defp empty_hint(%{minibuffer: %Minibuffer{mode: :buffers}}), do: "(no buffers match)"
  defp empty_hint(%{minibuffer: %Minibuffer{mode: :palette}}), do: "(no commands match)"
  defp empty_hint(%{tree: %{files: nil}}), do: "(reading the files…)"
  defp empty_hint(%{finder: %{matching: {_, _}}}), do: "(searching…)"
  defp empty_hint(_state), do: "(no files match)"

  # Nothing to list: a single dim hint row just above the input.
  defp draw_palette_empty(screen, %{w: w, h: h, theme: %Theme{palette: pal}}, hint) do
    y = h - 2

    if y >= 0 do
      screen
      |> Screen.fill_rect(0, y, w, 1, %Cell{char: " ", fg: pal.line_number, bg: pal.bg})
      |> Screen.draw_text(0, y, palette_clip(hint, w), %Cell{
        fg: pal.line_number,
        bg: pal.bg
      })
    else
      screen
    end
  end

  defp palette_clip(text, w),
    do: text |> Geex.Text.graphemes() |> Enum.take(max(w, 0)) |> Enum.join()

  # Overlay the status line on the bottom row of `screen`: the buffer label + dirty
  # marker on the left, the 1-based `line:col` flush right, on a reverse-video bar
  # (theme fg/bg swapped — always-readable, theme-faithful chrome).
  # With a preview current: the file, `[+]` or behind, and "preview"; no line:col or author, since
  # a preview has no cursor (ADR-0043 §1).
  defp draw_status(screen, %{w: w, h: h, theme: theme} = state, snap) do
    if preview_current?(state) do
      left =
        status_head(state, snap) <>
          "  preview" <>
          if(state.notice, do: "  " <> state.notice, else: "")

      Screen.draw_text(screen, 0, h - 1, status_text(left, "", w), status_style(theme))
    else
      draw_source_status(screen, state, snap)
    end
  end

  defp draw_source_status(screen, %{w: w, h: h, theme: theme} = state, snap) do
    left = status_head(state, snap) <> if(state.notice, do: "  " <> state.notice, else: "")

    {line, _col} = snap.cursor

    found =
      if search_found(state, current_buffer(state), snap),
        do: search_count(state) <> "  ",
        else: ""

    right =
      case author_label(safe_blame(current_buffer(state), line, 1), 0) do
        nil -> found <> position(snap.cursor)
        author -> found <> author <> "  " <> position(snap.cursor)
      end

    Screen.draw_text(screen, 0, h - 1, status_text(left, right, w), status_style(theme))
  end

  @doc """
  The status-line author of `line`, from the buffer's blame (`Geex.Blame`): who last wrote
  it, when that was an agent. An attested write reads `✎ <harness>/<session>`, the session
  cut to 8 characters (the tag captAInHook writes into shell history), then the turn cut
  to 4. A credit by time adds ` · while <program>` (or the tool, with no program): the line
  changed while that call ran, which isn't a claim the call wrote it (ADR-0032's 2026-11-18
  amendment). An MCP edit reads `✎ llm/<model>`. `nil` for your own lines, lines as loaded, and
  unattested out-of-band writes (ADR-0032).
  """
  @spec author_label(Geex.Blame.t(), non_neg_integer()) :: String.t() | nil
  def author_label(blame, line) do
    case Enum.at(blame, line) do
      {{:agent, %{harness: harness, session: session} = who}, _group} ->
        "✎ " <>
          harness <>
          "/" <>
          Geex.Text.slice(session, 0, 8) <>
          turn_label(who[:turn]) <>
          edited_by_you(who) <>
          while_label(who)

      {{:llm, model}, _group} ->
        "✎ llm/" <> to_string(model)

      _ ->
        nil
    end
  end

  defp turn_label(turn) when is_binary(turn), do: " · turn " <> Geex.Text.slice(turn, 0, 4) <> "…"
  defp turn_label(_turn), do: ""

  # You edited the agent's change in the permission prompt before accepting it (ADR-0034 §8).
  defp edited_by_you(%{user_modified: true}), do: " · edited by you"
  defp edited_by_you(_who), do: ""

  # A credit by time: changed while the call ran, not shown as written by it.
  defp while_label(%{during: during} = who) when is_binary(during),
    do: " · while " <> (who[:program] || during)

  defp while_label(_who), do: ""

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

  defp revert_lines(%{asking: {:revert, _pid, %{lines: lines}, _info}}), do: lines
  defp revert_lines(_state), do: []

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
  @spec agent_marks(Screen.t(), Geex.Blame.t(), non_neg_integer(), non_neg_integer(), Theme.t()) ::
          Screen.t()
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

  defp draw_empty_status(screen, %{w: w, h: h, theme: theme}) do
    Screen.draw_text(screen, 0, h - 1, status_text("[no buffer]", "", w), status_style(theme))
  end

  # The status line's start: the file, `[+]`, behind, and the save under way. While a quit waits
  # on a save, its warning comes first: the line is clipped at its edge, and the warning is all
  # that stands before a forced exit, so the name, `[+]` and behind give way (the label ends with
  # the file's name; mod-verify's review: on 80 columns an ordinary name clipped it).
  defp status_head(%{saving: %{quit: quit}} = state, _snap) when quit != nil,
    do: String.trim_leading(saving_label(state))

  defp status_head(state, snap) do
    status_label(snap.path) <>
      if(snap.dirty, do: " [+]", else: "") <>
      if(snap[:behind], do: "  " <> @behind, else: "") <>
      saving_label(state)
  end

  defp status_label(nil), do: "[scratch]"
  defp status_label(path) when is_binary(path), do: Path.basename(path)

  defp position({line, col}), do: "#{line + 1}:#{col + 1}"

  # Reverse video, not fg and bg swapped: the terminal theme's are both `:default` (ADR-0040).
  defp status_style(%Theme{palette: p}), do: %Cell{fg: p.fg, bg: p.bg, attrs: [:reverse]}

  # Draw the line-number gutter over the left `gw` columns: each visible text row gets
  # its 1-based logical line number, right-aligned, in the theme's line-number colour —
  # the cursor's line brightened (active_line_number). Rows past end-of-file keep the
  # background Paint already filled. (ADR-0027: this number is the command grid's `y`.)
  defp draw_gutter(screen, text, %Theme{palette: pal}, h, scroll, gw, cursor_line) do
    lines = line_count(text)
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

  # Tint the cursor's whole row (gutter + text) with the theme's active-line background —
  # the "current line" highlight that follows the cursor. Only the cell backgrounds change
  # (chars + fg, incl. the brightened active line number, are untouched). A no-op off-screen.
  @doc """
  A scroll bar thumb as `{offset, length}` along one axis: for a `viewport` of cells showing
  `content` cells total, scrolled to `offset`, the thumb length is proportional to the visible
  fraction (at least one cell) and its position is proportional to how far the scroll is. Used
  for both the vertical bar (rows over lines) and the horizontal bar (columns over line width).
  """
  @spec scrollbar_thumb(pos_integer(), pos_integer(), non_neg_integer()) ::
          {non_neg_integer(), pos_integer()}
  def scrollbar_thumb(viewport, content, offset), do: ScrollBar.thumb(viewport, content, offset)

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

  # Draw the vertical scroll bar in column `x` over rows `0..h-1`: a dim track with a brighter
  # thumb (the accent/cursor colour) marking the visible slice. Shown only when the buffer
  # overflows the viewport (the caller's `vbar?`).
  defp maybe_vscrollbar(screen, false, _x, _h, _scroll, _total, _theme), do: screen

  defp maybe_vscrollbar(screen, true, x, h, scroll, total, %Theme{palette: pal}) do
    {top, len} = scrollbar_thumb(h, total, scroll)
    # A light vertical track with a heavy, accent-coloured thumb — both centred rules (not a
    # full block), so the bar reads as a thin line, matching the horizontal bar's weight.
    track = %Cell{char: "│", fg: pal.line_number, bg: pal.bg}
    thumb = %Cell{char: "┃", fg: pal.cursor, bg: pal.bg}

    Enum.reduce(0..(h - 1)//1, screen, fn row, acc ->
      Screen.set_cell(acc, x, row, if(row >= top and row < top + len, do: thumb, else: track))
    end)
  end

  # Draw the (permanently reserved) horizontal scroll bar row at `h-2`: first fill it with the
  # theme background (so the reserved space is themed even with no bar), then — only when a
  # visible line is wider than the text area — draw a dim track + bright thumb across the text
  # columns `[gw, gw + text_w)`, the thumb sized/placed by `hscroll` over the widest line.
  defp draw_hbar(
         screen,
         %{w: w, h: h, theme: %Theme{palette: pal}},
         gw,
         text_w,
         content_w,
         hscroll
       ) do
    row = h - 2
    screen = Screen.fill_rect(screen, 0, row, w, 1, %Cell{char: " ", fg: pal.fg, bg: pal.bg})

    if row >= 0 and text_w > 0 and content_w > text_w do
      {left, len} = scrollbar_thumb(text_w, content_w, hscroll)
      # Both are vertically-centred horizontal rules (not full blocks), so the bar reads as a
      # thin line rather than a chunky band: a light track with a heavy, accent-coloured thumb.
      track = %Cell{char: "─", fg: pal.line_number, bg: pal.bg}
      thumb = %Cell{char: "━", fg: pal.cursor, bg: pal.bg}

      Enum.reduce(0..(text_w - 1)//1, screen, fn i, acc ->
        Screen.set_cell(
          acc,
          gw + i,
          row,
          if(i >= left and i < left + len, do: thumb, else: track)
        )
      end)
    else
      screen
    end
  end

  # Hidden left of the text, too: a held scroll can leave the cursor's grapheme (a tab, a wide
  # glyph) starting under the gutter.
  defp cursor_target(w, h_text, x, y, gw) when x >= gw and x < w and y >= 0 and y < h_text,
    do: {x, y}

  defp cursor_target(_w, _h_text, _x, _y, _gw), do: :hidden

  # Grid mode is active iff the minibuffer is open in `:grid` mode — the trigger for the
  # contextual ruler + grid-line overlay (ADR-0027 §"Render": chrome only while composing).
  defp grid_mode?(%{minibuffer: %Minibuffer{mode: :grid}}), do: true
  defp grid_mode?(_state), do: false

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

  # Resolve a key to an action and apply it. The event-shaped results ({:move, ...},
  # {:edit, ...}, :minibuffer, :ignore) are handled here; every plain action atom goes
  # through apply_action/4 — the **shared action vocabulary** the typed verbs
  # (`Geex.Loop.Verbs`) also apply through, so `copy` and `Alt+C` converge on one code
  # path (the ADR-0028 parity principle, ADR-0003 in miniature).
  # A bracketed paste (ADR-0026's 2026-11-09 amendment): the text as it is, its line breaks the
  # file's own, at the cursor or over the selection, one recorded edit, no typing assists.
  defp apply_key({:paste, pasted}, cursor, text, state) do
    pasted = paste_text(pasted, Keymap.eol(text))
    state = %{state | closers: nil}

    cond do
      pasted == "" ->
        state

      match?(%Selection{anchor: a, active: b} when a != b, state.selection) ->
        schedule_repaint(type_over(state, Selection.range(state.selection), pasted, text))

      true ->
        landing = cursor_after_insert(cursor, pasted, text)
        schedule_repaint(apply_clipboard_edit(state, insert_cmd(cursor, pasted), landing))
    end
  end

  # Tab, Shift+Tab and `indent-other` (ADR-0050): over a live selection they indent or un-indent
  # its lines; Shift+Tab un-indents the cursor's line without one. With no selection, Tab and
  # `indent-other` insert at the cursor (`resolve_key/4`).
  defp apply_key(event, cursor, text, state)
       when event in [{:key, :tab}, {:key, :shift_tab}, {:cmd, :indent_other}] do
    sel =
      with %Selection{anchor: a, active: b} = sel when a != b <- state.selection,
           do: sel,
           else: (_ -> nil)

    how =
      case event do
        {:key, :shift_tab} -> {:unindent, state.tab_size}
        _ when sel == nil -> nil
        {:key, :tab} -> {:indent, indent_unit(text, state)}
        {:cmd, :indent_other} -> {:indent, other_unit(text, state)}
      end

    if how do
      {line, _col} = cursor
      lines = if sel, do: Keymap.selected_lines(Selection.range(sel)), else: {line, line}
      schedule_repaint(shift_lines(state, text, lines, how, sel, cursor))
    else
      resolve_key(event, cursor, text, state)
    end
  end

  defp apply_key(event, cursor, text, state) do
    case {over_selection(event, state.selection), wrap_closer(event, state)} do
      {nil, _} ->
        resolve_key(event, cursor, text, state)

      {{range, g}, closer} when is_binary(closer) ->
        schedule_repaint(wrap(%{state | closers: nil}, range, g, closer, text))

      {{range, typed}, nil} ->
        # Enter over a selection is the file's line break.
        typed = if typed == "\n", do: Keymap.eol(text), else: typed
        schedule_repaint(type_over(%{state | closers: nil}, range, typed, text))
    end
  end

  # Indent or un-indent `lines`, one recorded edit (ADR-0050 §3); the cursor and the selection's
  # ends move with their text (§4). Nothing to change records nothing, and keeps the tracked
  # closers; an edit leaves them behind its version, so `fresh_closers/2` drops them.
  defp shift_lines(state, text, lines, how, sel, cursor) do
    with {cmd, shifts} <- Keymap.shift_lines(text, lines, how),
         {:ok, %{text: after_text} = snap} <- safe_dispatch(cmd) do
      new_cursor = Keymap.shift_caret(cursor, shifts)
      set_cursor(new_cursor)

      selection =
        sel &&
          %Selection{
            anchor: Keymap.shift_caret(sel.anchor, shifts),
            active: Keymap.shift_caret(sel.active, shifts)
          }

      own_edit(
        %{state | goal: Keymap.goal_column(new_cursor, after_text), selection: selection},
        snap
      )
    else
      _ -> state
    end
  end

  ## The editing keys (ADR-0052): each one recorded edit, or a new selection.

  # The sideways moves of selected text, and how `Keymap.move_text/3` names each.
  @move_text %{
    move_left: :left,
    move_right: :right,
    move_word_back: :word_back,
    move_word_forward: :word_forward,
    move_line_start: :line_start,
    move_line_end: :line_end
  }

  # A selection that selects something, or nil.
  defp live_selection(%{selection: %Selection{anchor: a, active: b} = sel}) when a != b, do: sel
  defp live_selection(_state), do: nil

  # The lines an edit of lines acts on: the selection's (ADR-0050 §1), or the cursor's.
  defp edit_lines(state, {line, _col}) do
    case live_selection(state) do
      nil -> {line, line}
      sel -> Keymap.selected_lines(Selection.range(sel))
    end
  end

  # Dispatch `cmd`; the cursor and the selection's ends land where `caret` puts them.
  defp edit_carets(state, cmd, cursor, caret) do
    sel = live_selection(state)

    case safe_dispatch(cmd) do
      {:ok, %{text: after_text} = snap} ->
        new_cursor = caret.(cursor)
        set_cursor(new_cursor)
        selection = sel && %Selection{anchor: caret.(sel.anchor), active: caret.(sel.active)}

        own_edit(
          %{state | goal: Keymap.goal_column(new_cursor, after_text), selection: selection},
          snap
        )

      _ ->
        state
    end
  end

  defp duplicate(state, cursor, text) do
    lines = edit_lines(state, cursor)
    {cmd, n} = Keymap.duplicate_lines(text, lines)
    edit_carets(state, cmd, cursor, &Keymap.follow_lines(&1, lines, n))
  end

  defp move_lines(state, cursor, text, dir) do
    lines = edit_lines(state, cursor)

    case Keymap.move_lines(text, lines, dir) do
      nil -> state
      {cmd, d} -> edit_carets(state, cmd, cursor, &Keymap.follow_lines(&1, lines, d))
    end
  end

  defp comment(state, cursor, text) do
    path = current_path(state)

    with marker when is_binary(marker) <- Keymap.comment_marker(path),
         {cmd, changes} <- Keymap.comment_lines(text, edit_lines(state, cursor), marker) do
      edit_carets(state, cmd, cursor, &Keymap.comment_caret(&1, changes))
    else
      nil when is_binary(path) ->
        if Keymap.comment_marker(path),
          do: state,
          else: %{state | notice: "no line comment known for #{Path.basename(path)}"}

      _ ->
        %{state | notice: "no line comment: this buffer has no file name"}
    end
  end

  defp select_more(state, kind, cursor, text) do
    kind = %{select_char: :char, select_word: :word, select_line: :line}[kind]
    range = with %Selection{} = sel <- live_selection(state), do: Selection.range(sel)

    case Keymap.select_more(kind, text, cursor, range) do
      nil ->
        state

      {anchor, active} ->
        set_cursor(active)

        %{
          state
          | selection: Selection.new(anchor) |> Selection.extend(active),
            goal: Keymap.goal_column(active, text)
        }
    end
  end

  # Move the selected text along its line; the selection stays on it, its ends as they were.
  defp move_text(state, how, text) do
    with %Selection{anchor: anchor, active: active} <- live_selection(state),
         {cmd, from, to} <- Keymap.move_text(text, Selection.range(live_selection(state)), how),
         {:ok, %{text: after_text} = snap} <- safe_dispatch(cmd) do
      {anchor, active} = if anchor <= active, do: {from, to}, else: {to, from}
      set_cursor(active)

      own_edit(
        %{
          state
          | selection: %Selection{anchor: anchor, active: active},
            goal: Keymap.goal_column(active, after_text)
        },
        snap
      )
    else
      _ -> state
    end
  end

  # An opener or a quote typed over a selection wraps it, while pairs close as you type
  # (roadmap item 19).
  defp wrap_closer({:char, g}, %{auto_close: true}), do: Keymap.wrap_closer(g)
  defp wrap_closer(_event, _state), do: nil

  # Wrap the selection in `open`…`close`; the selection stays on what it held, moved in by the
  # opener, with the cursor at its end. One recorded edit on one line; across lines two inserts,
  # the closer then the opener (two Alt+Z), so the lines between keep who wrote them (blame
  # spans whatever one command changes, the review of item 19).
  defp wrap(state, {{l1, c1} = from, {l2, c2} = to} = range, open, close, text) do
    {result, state} =
      if l1 == l2 do
        with {:ok, inner} <- Doc.slice(Doc.new(text), range),
             {:ok, snap} = ok <- safe_dispatch(replace_cmd(range, open <> inner <> close)),
             do: {ok, own_edit(state, snap)},
             else: (other -> {other, state})
      else
        with {:ok, first} <- safe_dispatch(insert_cmd(to, close)),
             {:ok, second} = ok <- safe_dispatch(insert_cmd(from, open)),
             do: {ok, state |> own_edit(first) |> own_edit(second)},
             else: (other -> {other, state})
      end

    case result do
      {:ok, %{text: after_text}} ->
        from = put_elem(from, 1, c1 + 1)
        to = {l2, if(l1 == l2, do: c2 + 1, else: c2)}
        set_cursor(to)

        %{
          state
          | selection: Selection.new(from) |> Selection.extend(to),
            goal: Keymap.goal_column(to, after_text)
        }

      _ ->
        %{state | selection: nil}
    end
  end

  # A key that types over a selection (roadmap item 18.1): the range it replaces and with what,
  # or `nil` when there is no selection (or a collapsed one) or the key acts as it would without.
  defp over_selection(_event, nil), do: nil
  defp over_selection(_event, %Selection{anchor: a, active: a}), do: nil

  defp over_selection(event, %Selection{} = sel) do
    case Keymap.over_selection(event) do
      nil -> nil
      typed -> {Selection.range(sel), typed}
    end
  end

  # Replace the selection with what was typed, one recorded edit on the shared path; the cursor
  # lands after it and the selection is gone.
  defp type_over(state, {from, _to} = range, typed, text),
    do:
      apply_clipboard_edit(
        state,
        replace_cmd(range, typed),
        cursor_after_insert(from, typed, text)
      )

  # The typing assists (roadmap item 19, ADR-0045), while their settings are on: an action for
  # the key, or `nil` to let the keymap resolve it as it would without them.
  defp assist({:char, _} = event, cursor, text, %{auto_close: true} = state, pairs),
    do: Keymap.autoclose(event, cursor, text, pairs, Keymap.kind_opts(current_path(state)))

  defp assist({:key, :backspace}, cursor, text, state, pairs) do
    (state.auto_close && Keymap.unpair(cursor, text, pairs)) ||
      (state.auto_indent && Keymap.dedent(cursor, text, state.tab_size)) || nil
  end

  defp assist({:key, :enter}, cursor, text, %{auto_indent: true} = state, _pairs) do
    Keymap.newline(cursor, text, indent_unit(text, state), Keymap.kind_opts(current_path(state)))
  end

  defp assist(_event, _cursor, _text, _state, _pairs), do: nil

  # The closers the loop tracks for the current tab, unless a selection is live (a step-over
  # mustn't extend it, the review of item 19).
  defp live_pairs(%{closers: %{buffer: b, pairs: pairs}, selection: nil} = state),
    do: if(current_buffer(state) == b, do: pairs, else: [])

  defp live_pairs(_state), do: []

  defp current_path(state),
    do: with(pid when is_pid(pid) <- current_buffer(state), do: safe_status(pid)[:path])

  # One indent level for the current file holding `text`: a tab or the tab size's spaces, by the
  # "Indent with" setting, the file's kind and its indented lines (`Keymap.indent_with/3`).
  defp indent_unit(text, state) do
    case indent_with(text, state) do
      :tabs -> "\t"
      :spaces -> String.duplicate(" ", state.tab_size)
    end
  end

  defp indent_with(text, state),
    do: Keymap.indent_with(text, current_path(state), state.indent_with)

  # The other kind of indent level from `indent_unit/2`'s (`indent-other`, ADR-0050).
  defp other_unit(text, state) do
    case Keymap.other_indent(indent_with(text, state)) do
      :tabs -> "\t"
      :spaces -> String.duplicate(" ", state.tab_size)
    end
  end

  defp resolve_key(event, cursor, text, state) do
    # Tab follows the file: a tab where it indents with tabs, else the tab size's spaces, which
    # the keymap doesn't hold (roadmap item 18.7).
    pairs = live_pairs(state)

    # Tab inserts what the file indents with; `indent-other` (Alt+1) the other kind (ADR-0050).
    # The tab size and the file's kind are the loop's, not the keymap's.
    action =
      case event do
        {:key, :tab} ->
          Keymap.indent(cursor, state.tab_size, indent_with(text, state))

        {:cmd, :indent_other} ->
          Keymap.indent(cursor, state.tab_size, Keymap.other_indent(indent_with(text, state)))

        _ ->
          assist(event, cursor, text, state, pairs) || Keymap.resolve(event, cursor, text)
      end

    # The tracked closers after this key; a move keeps them at the buffer's version, an edit
    # takes the version it made (below), anything else drops them.
    tracked = Keymap.track(pairs, event, action, cursor)
    seen = state.closers

    case action do
      :ignore ->
        state

      :minibuffer ->
        open_minibuffer(state)

      :grid ->
        # Open the minibuffer in grid mode; the repaint shows the ruler + grid-line overlay
        # (ADR-0027). Handled here, not in apply_action: a typed `grid` reaches it too (ADR-0047
        # §6), after submit_minibuffer has closed the command line, so nothing clobbers the mode.
        schedule_repaint(%{state | minibuffer: Minibuffer.open(:grid)})

      :palette ->
        # Open the command palette (ADR-0028 §3): the repaint shows the fuzzy candidate popup
        # over `Geex.Command.Catalog`. Like grid, handled here; a typed `palette` reaches it
        # once the command line has closed.
        schedule_repaint(%{state | minibuffer: Minibuffer.open(:palette)})

      {:move, new_cursor} ->
        state = %{state | closers: (seen && tracked != [] && %{seen | pairs: tracked}) || nil}
        schedule_repaint(apply_move(state, event, new_cursor, text))

      {:edit, cmd, new_cursor} ->
        # An edit is never a vertical move; refresh the goal from the post-edit cursor +
        # text (so typing at a line end leaves the goal at `:eol`, tracking ends below).
        # Editing collapses any selection (you replaced/typed over the region of interest).
        # Edits go through the **one shared path** (Dispatch.run, human provenance); the
        # buffer's change notification also repaints, but schedule one anyway so a failed
        # dispatch still refreshes.
        state =
          case safe_dispatch(cmd) do
            {:ok, %{text: text_after} = snap} ->
              set_cursor(new_cursor)

              closers =
                if tracked != [],
                  do: %{buffer: current_buffer(state), seq: snap[:seq], pairs: tracked}

              %{
                state
                | goal: Keymap.goal_column(new_cursor, text_after),
                  selection: nil,
                  closers: closers
              }
              |> own_edit(snap)

            _ ->
              %{state | closers: nil}
          end

        schedule_repaint(state)

      action when is_atom(action) or is_tuple(action) ->
        apply_action(action, cursor, text, state)
    end
  end

  # Apply one plain action against the current cursor + text — reached from a chord
  # (apply_key) or a typed verb (submit_minibuffer). Quit stops the VM so the app's
  # shutdown restores the terminal.
  defp apply_action(action, cursor, text, state) do
    case action do
      :search ->
        open_search(state)

      :next_match ->
        schedule_repaint(next_match(state))

      mode when mode in [:search_project, :search_all] ->
        schedule_repaint(open_project_search(state, mode))

      :toggle_preview ->
        schedule_repaint(toggle_preview(state))

      :select_start ->
        # Anchor a selection at the cursor; subsequent motion extends it (ADR-0029).
        schedule_repaint(%{state | selection: Selection.new(cursor)})

      :select_all ->
        last = end_caret(text)
        set_cursor(last)
        sel = Selection.new({0, 0}) |> Selection.extend(last)
        schedule_repaint(%{state | selection: sel, goal: Keymap.goal_column(last, text)})

      # Esc also stops showing a search's matches (Q1).
      :select_clear ->
        schedule_repaint(%{
          state
          | selection: nil,
            search: %{state.search | active: false, goal: nil}
        })

      # The editing keys (ADR-0052).
      :duplicate ->
        schedule_repaint(duplicate(state, cursor, text))

      move when move in [:move_up, :move_down] ->
        schedule_repaint(
          move_lines(state, cursor, text, if(move == :move_up, do: :up, else: :down))
        )

      :comment ->
        schedule_repaint(comment(state, cursor, text))

      select when select in [:select_char, :select_word, :select_line] ->
        schedule_repaint(select_more(state, select, cursor, text))

      move when is_map_key(@move_text, move) ->
        schedule_repaint(move_text(state, @move_text[move], text))

      :copy ->
        schedule_repaint(do_copy(state, text))

      :cut ->
        schedule_repaint(do_cut(state, text))

      :paste ->
        schedule_repaint(do_paste(state, cursor, text))

      :undo ->
        schedule_repaint(do_undo(state))

      :revert_hunk ->
        schedule_repaint(do_revert(state, cursor, :hunk))

      :revert_call ->
        schedule_repaint(do_revert(state, cursor, :call))

      :redo ->
        schedule_repaint(do_redo(state))

      :save ->
        do_save(state)

      :fast_forward ->
        schedule_repaint(do_fast_forward(state))

      :next_pane ->
        schedule_repaint(next_pane(state))

      :prev_pane ->
        schedule_repaint(next_pane(state, -1))

      # Split panes and tabs (ADR-0038). The new pane shows the same tab and becomes current.
      :split_rows ->
        schedule_repaint(split(state, :rows))

      :split_cols ->
        schedule_repaint(split(state, :cols))

      :tab_next ->
        schedule_repaint(switch(state, &Panes.step(&1, 1)))

      :tab_prev ->
        schedule_repaint(switch(state, &Panes.step(&1, -1)))

      {:tab, i} ->
        schedule_repaint(switch(state, &Panes.select(&1, i)))

      # Alt+F (ADR-0037): the file finder over the root's files, read again in the background
      # so new files show up. With no root (geex started on nothing), the minibuffer, ready for
      # `open PATH`.
      :find_file ->
        if safe_start().root do
          state = %{state | minibuffer: Minibuffer.open(:files)}
          schedule_repaint(state |> reload_tree() |> refresh_matches())
        else
          schedule_repaint(%{state | minibuffer: Minibuffer.open(:command, "open ")})
        end

      :toggle_tree ->
        shown = not state.tree_shown
        state = %{state | tree_shown: shown, focus: if(shown, do: state.focus, else: :editor)}
        schedule_repaint(if shown, do: reload_tree(state), else: state)

      :toggle_edits ->
        shown = not state.edits_shown

        schedule_repaint(%{
          state
          | edits_shown: shown,
            focus: if(shown, do: state.focus, else: :editor)
        })

      :buffers ->
        # The open buffers in the palette's popup, the previous one highlighted (ADR-0034).
        mb = Minibuffer.open(:buffers)
        mb = if length(Session.buffers()) > 1, do: Minibuffer.select(mb, 1), else: mb
        schedule_repaint(%{state | minibuffer: mb})

      :close ->
        schedule_repaint(do_close(state))

      :toggle_mouse ->
        on? = not state.mouse
        TerminalIO.set_mouse(on?)

        notice =
          if on?,
            do: "mouse on",
            else:
              "mouse off: the terminal selects and copies text again (`mouse` turns it back on)"

        schedule_repaint(%{state | mouse: on?, drag: nil, notice: notice})

      # `theme` and `theme NAME` (ADR-0040): this session only, until the settings view keeps one.
      {:theme, nil} ->
        names =
          Enum.map_join(Theme.names(), ", ", &if(&1 == state.theme_id, do: "#{&1} *", else: &1))

        schedule_repaint(%{state | notice: "themes: #{names}"})

      {:theme, name} ->
        if name in Theme.names(),
          do: retheme(state, name),
          else: schedule_repaint(%{state | notice: "no theme #{name} (`theme` lists them)"})

      :quit ->
        quit(state)
    end
  end

  # Save the active buffer (Ctrl-O / the `save` verb) — an operation, not an edit
  # (ADR-0019): no command, no history, but for the final newline a buffer with unsaved edits
  # may get, recorded in the same step as a successful write (`Buffer.save/2`, roadmap item
  # 18.4). Visible feedback is the status line's dirty marker clearing; repaint explicitly. A buffer
  # that is behind merges first (ADR-0034 §3); a merge with conflicts doesn't write, and the
  # buffer's own notice says so. A failure (`{:error, :no_path}` on a scratch buffer, a posix
  # error) leaves the marker set — a real echo/message area is a deferred minibuffer slice.
  defp do_save(%{saving: %{}} = state), do: schedule_repaint(%{state | notice: "still saving"})

  defp do_save(state) do
    opts = [
      force: state.save_armed,
      final_newline: state.final_newline,
      trim_trailing_whitespace:
        state.trim_whitespace and Keymap.trims_on_save?(current_path(state))
    ]

    case on_active_buffer(&{:ok, &1}) do
      {:ok, pid} ->
        files = [{pid, current_path(state), opts}]
        schedule_repaint(start_save(:one, files, %{state | save_armed: false}))

      _none ->
        state
    end
  end

  ## Saving off the key loop (ADR-0035's 2026-11-15 amendment)
  #
  # Ctrl-O and `save-all` run `Reconcile.save/2` in a process of its own, file by file: the
  # catch-up, the conflict-block scan and the write all leave the loop, and the write leaves the
  # buffer too (`Buffer.save/2`), so typing and frames go on; edits made meanwhile stay unsaved.
  # "saving…" shows once it runs past `@save_slow_ms`. A cancel (`cancel-save`, a second quit)
  # agrees with the save through `Geex.Loop.SaveFlag`: before a file's write has begun the
  # process is stopped there; once a write has begun it finishes, and the files after it aren't
  # saved. So a file is never half-written.

  @save_slow_ms 150

  defp start_save(kind, files, state) do
    flag = SaveFlag.new()
    loop = self()
    {pid, ref} = spawn_monitor(fn -> save_files(files, flag, loop) end)
    Process.send_after(loop, {:geex_save_slow, pid}, @save_slow_ms)

    saving = %{
      pid: pid,
      ref: ref,
      flag: flag,
      kind: kind,
      paths: Enum.map(files, &elem(&1, 1)),
      results: [],
      slow: false,
      quit: nil,
      cut_after: nil,
      leave_by: nil,
      cancel: false
    }

    %{state | saving: saving}
  end

  # In the save's process: each file in turn, its result sent before `SaveFlag.done/1` (so a
  # cancel that takes the idle cell finds every finished file's result already sent). A cancelled
  # save starts no more files.
  defp save_files(files, flag, loop) do
    Enum.reduce_while(files, nil, fn {pid, path, opts}, nil ->
      if SaveFlag.cancelled?(flag) do
        {:halt, nil}
      else
        result = safe_save(pid, [{:gate, fn -> SaveFlag.write?(flag) end} | opts])
        send(loop, {:geex_saved_file, self(), path, result})

        case SaveFlag.done(flag) do
          :go -> {:cont, nil}
          :stop -> {:halt, nil}
        end
      end
    end)

    send(loop, {:geex_saved, self()})
  end

  # Cancel the save under way. With no write under way it is over now: what it finished is
  # reported, and its process, which can begin no write from here, ends on its own (it isn't
  # killed: a kill mid `git merge-file` would leave its temporary directory, mod-verify's review).
  # While a write is under way, it finishes that write and stops after it.
  defp cancel_save(%{saving: %{flag: flag, pid: pid, ref: ref}} = state) do
    case SaveFlag.cancel(flag) do
      :cancelled ->
        Process.demonitor(ref, [:flush])
        {:cancelled, finish_save(:cancelled, drain_saved(pid, state))}

      :writing ->
        {:writing, put_in(state.saving.cancel, true)}
    end
  end

  # The results a stopped save sent before it stopped.
  defp drain_saved(pid, state) do
    receive do
      {:geex_saved_file, ^pid, path, result} -> drain_saved(pid, saved_file(path, result, state))
      {:geex_saved, ^pid} -> drain_saved(pid, state)
      {:geex_save_slow, ^pid} -> drain_saved(pid, state)
    after
      0 -> state
    end
  end

  defp saved_file(path, result, %{saving: saving} = state) do
    with {:ok, written} <- result, do: Edits.saved(written)
    %{state | saving: %{saving | results: [{path, result} | saving.results]}}
  end

  # The save is over (`how`: :done, :cancelled, :failed): say how it went.
  defp finish_save(how, %{saving: saving} = state) do
    results = Enum.reverse(saving.results)
    how = if how == :done and saving.cancel, do: :cancelled, else: how
    schedule_repaint(save_said(saving.kind, results, saving.paths, how, %{state | saving: nil}))
  end

  @save_failed "the save failed (see the log)"

  # Ctrl-O's one file, as before (a conflict, a leftover conflict block, `ADR-0034 §3`).
  # A cancel that came while its write was under way: the write finished.
  defp save_said(:one, [{_path, {:ok, _}}], _paths, :cancelled, state),
    do: %{state | notice: "saved (it was already writing)"}

  defp save_said(:one, [{_path, result}], _paths, _how, state), do: one_saved(result, state)
  defp save_said(:one, [], _paths, :cancelled, state), do: %{state | notice: "save cancelled"}
  defp save_said(:one, [], _paths, _how, state), do: %{state | notice: @save_failed}

  # `save-all`: how many were written, and which weren't (refused, failed, or never reached).
  defp save_said(:all, results, paths, how, state) do
    saved = Enum.count(results, &match?({_, {:ok, _}}, &1))
    done = Map.new(results)

    not_saved =
      for path <- paths, not match?({:ok, _}, done[path]), do: name_of(path)

    counted = "saved #{plural(saved, "file", "files")}"
    unsaved = if not_saved == [], do: "", else: "; not saved: " <> Enum.join(not_saved, ", ")

    lead =
      cond do
        how == :failed -> "save-all failed (see the log): "
        how == :cancelled and not_saved != [] -> "save-all cancelled: "
        true -> ""
      end

    %{state | notice: lead <> counted <> unsaved}
  end

  defp one_saved({:ok, _path}, state), do: state

  defp one_saved({:markers, line}, state) do
    %{
      state
      | notice:
          "not saved: a conflict block is left at line #{line + 1} (Ctrl-O again saves anyway)",
        save_armed: true
    }
  end

  defp one_saved({:error, :cancelled}, state), do: %{state | notice: "save cancelled"}

  defp one_saved({:error, :saving}, state),
    do: %{state | notice: "not saved: another save is writing it"}

  defp one_saved({:error, :held}, state),
    do: %{state | notice: "not saved: it is being renamed, deleted or closed"}

  # Never opened: one would wait for a reader that may never come (`Geex.Disk`, BUG-22).
  defp one_saved({:error, :not_regular}, state),
    do: %{state | notice: "not saved: the file is now a FIFO, a device or a socket"}

  # A conflict says so through the buffer's own notice; a failed write leaves the [+] marker.
  defp one_saved(_reported, state), do: state

  # After a save: leave, as a quit asked; or quit now it is done (the unsaved check again).
  defp after_save(quit, state) when quit in [:now, :shutdown], do: exit_editor(state)
  defp after_save(:waiting, state), do: quit(state)
  defp after_save(nil, state), do: state

  # The save under way on the status line once it has run past `@save_slow_ms`, and what a quit
  # waiting on it can do.
  # What a quit can do comes first and the file last, short, so a narrow status line clips the
  # name, not the warning (mod-verify's review).
  defp saving_label(%{saving: %{quit: :waiting} = saving}) do
    "  quits once saved (quit again cuts the save short; Esc: stay): saving " <>
      saving_names(saving) <> "…"
  end

  defp saving_label(%{saving: %{quit: :now} = saving}) do
    "  leaving once written (cut short after #{div(@cut_after_ms, 1000)} s): writing " <>
      writing_name(saving) <> "…"
  end

  defp saving_label(%{saving: %{quit: :shutdown} = saving}),
    do: "  leaving once saved (quit again cuts it short): saving #{writing_name(saving)}…"

  defp saving_label(%{saving: %{slow: true} = saving}), do: "  saving #{saving_names(saving)}…"
  defp saving_label(_state), do: ""

  defp saving_names(%{paths: [path]}), do: Path.basename(path)
  defp saving_names(%{paths: paths}), do: plural(length(paths), "file", "files")

  # The file being saved: the first one not answered yet.
  defp writing_name(%{paths: paths, results: results}) do
    done = Map.new(results)
    paths |> Enum.find(List.last(paths), &(not Map.has_key?(done, &1))) |> Path.basename()
  end

  ## replace / replace-all / save-all (2026-11-13, ADR-0053's amendment)
  #
  # `replace TEXT` replaces the file search's matches (the last `Alt+Q` query) in the file you're
  # in; `replace-all TEXT` the project search's (`search-all` / `search-project`) in every file its
  # results list. The matches are worked out per file by the file search's own rules
  # (`Geex.Replace`), off the key loop: one `Replace` command per file, so each file's change is
  # one undo step. A y/n question says how many; a yes dispatches each file's command through
  # the one shared path (`Dispatch.run_on/3`), refused for a file that changed since it was
  # worked out. The files are left unsaved: `save-all` writes them.

  @search_first "nothing to replace: search the file first (Alt+Q)"
  @search_all_first "nothing to replace: search the project first (search-all)"

  defp start_replace(_scope, _text, %{replace: %{}} = state),
    do: %{state | notice: "a replace is still being worked out"}

  # Bare: the command line again, with the query to edit into the replacement.
  defp start_replace(:file, "", state) do
    case state.search.query do
      q when q in [nil, ""] -> %{state | notice: @search_first}
      q -> schedule_repaint(%{state | minibuffer: Minibuffer.open(:command, "replace " <> q)})
    end
  end

  defp start_replace(:all, "", state) do
    case state.output do
      %Output{search: %{query: q}} ->
        schedule_repaint(%{state | minibuffer: Minibuffer.open(:command, "replace-all " <> q)})

      _ ->
        %{state | notice: @search_all_first}
    end
  end

  defp start_replace(:file, text, state) do
    cond do
      preview_current?(state) ->
        %{state | notice: @read_only}

      state.search.query in [nil, ""] ->
        %{state | notice: @search_first}

      true ->
        case safe_active_buffer() do
          {:ok, pid} ->
            query = state.search.query
            path = safe_status(pid)[:path]
            replace_task(state, :plan, :file, fn -> plan_buffer(pid, path, query, text) end)

          _ ->
            %{state | notice: @search_first}
        end
    end
  end

  defp start_replace(:all, text, %{output: %Output{search: %{query: query}} = out} = state) do
    cond do
      out.status == :running ->
        %{state | notice: "the search is still running"}

      out.capped ->
        %{state | notice: "the results were cut short; search for something narrower first"}

      true ->
        lines = for i <- 0..(Output.size(out) - 1)//1, do: Output.line(out, i)
        replace_task(state, :plan, :all, fn -> plan_results(lines, query, text) end)
    end
  end

  defp start_replace(:all, _text, state), do: %{state | notice: @search_all_first}

  # Run `fun` in a process of its own; its answer comes back as `{:geex_replace, pid, answer}`.
  defp replace_task(state, step, scope, fun) do
    loop = self()

    {pid, ref} =
      spawn_monitor(fn -> send(loop, {:geex_replace, self(), {step, scope, fun.()}}) end)

    %{state | replace: %{pid: pid, ref: ref, step: step, scope: scope}}
  end

  # The open buffer's plan: from its view, so the command carries the change clock it was
  # worked out at.
  defp plan_buffer(pid, path, query, text) do
    snap = Buffer.view(pid)

    case Geex.Replace.plan(snap.text, query, text) do
      {:ok, cmd, n} -> [%{path: path, pid: pid, seq: snap.seq, sha: nil, cmd: cmd, count: n}]
      :none -> []
    end
  catch
    :exit, _ -> []
  end

  # Each file a project search's results name, once, in their order: an open buffer's plan from
  # the buffer, a closed file's from the disk (it is opened only on a yes, and only if the disk
  # still holds what the plan was worked out from). Never a file under a `.git` directory: outside
  # git, `search-all` greps everything, nested repositories' insides too (mod-verify's review).
  defp plan_results(lines, query, text) do
    root = file_root()

    lines
    |> Enum.flat_map(fn line ->
      case result_target(line) do
        {full, _path, _line} -> [full]
        nil -> []
      end
    end)
    |> Enum.uniq()
    |> Enum.reject(&in_git_dir?(&1, root))
    |> Enum.flat_map(fn full ->
      case Geex.BufferSupervisor.whereis(full) do
        {:ok, pid} -> plan_buffer(pid, full, query, text)
        :error -> plan_disk(full, query, text)
      end
    end)
  end

  defp in_git_dir?(full, root), do: ".git" in Path.split(Path.relative_to(full, root))

  defp plan_disk(full, query, text) do
    with {:ok, disk} <- Geex.Disk.read(full),
         {:ok, cmd, n} <- Geex.Replace.plan(disk, query, text) do
      [%{path: full, pid: nil, seq: nil, sha: :crypto.hash(:sha256, disk), cmd: cmd, count: n}]
    else
      _ -> []
    end
  end

  # A plan worked out: ask; nothing to replace says so. A replace done: say what happened.
  defp replace_answer({:plan, _scope, []}, state),
    do: %{state | notice: "nothing to replace: no match"}

  defp replace_answer({:plan, scope, plans}, state) do
    n = plans |> Enum.map(& &1.count) |> Enum.sum()
    files = length(plans)

    question =
      case scope do
        :file ->
          "replace #{plural(n, "match", "matches")}? (y/n) "

        :all ->
          "replace #{plural(n, "match", "matches")} in #{plural(files, "file", "files")}? (y/n) "
      end

    %{state | minibuffer: Minibuffer.ask(:confirm, question), asking: {:replace, scope, plans}}
  end

  defp replace_answer({:apply, scope, results}, state) do
    done = for {:ok, plan} <- results, do: plan
    changed = for {:changed, plan} <- results, do: name_of(plan.path)
    n = done |> Enum.map(& &1.count) |> Enum.sum()

    replaced =
      case scope do
        :file ->
          "replaced #{plural(n, "match", "matches")}"

        :all ->
          "replaced #{plural(n, "match", "matches")} in #{plural(length(done), "file", "files")}"
      end

    unsaved = if done == [], do: "", else: " (unsaved: save-all writes them)"

    skipped =
      if changed == [],
        do: "",
        else: "; changed since, not replaced: " <> Enum.join(changed, ", ")

    %{state | notice: replaced <> unsaved <> skipped}
  end

  defp plural(1, one, _many), do: "1 " <> one
  defp plural(n, _one, many), do: "#{n} " <> many

  defp name_of(nil), do: "[scratch]"
  defp name_of(path), do: FileOps.name(path, file_root())

  # A yes: each file's command through the one shared path, off the key loop.
  defp apply_replace(state, scope, plans),
    do: replace_task(state, :apply, scope, fn -> Enum.map(plans, &apply_plan/1) end)

  # An open buffer: only at the change clock the plan was worked out at. A closed file: opened in
  # the background, only if it still holds the text the plan was worked out from; one this call
  # opened and then refused is closed again.
  defp apply_plan(%{pid: nil} = plan) do
    opened_here? = Geex.BufferSupervisor.whereis(plan.path) == :error

    case Session.open_in_background(plan.path) do
      {:ok, pid} ->
        snap = Buffer.view(pid)

        if :crypto.hash(:sha256, snap.text) == plan.sha do
          apply_plan(%{plan | pid: pid, seq: snap.seq})
        else
          if opened_here?, do: Session.close_buffer(pid)
          {:changed, plan}
        end

      {:error, _reason} ->
        {:changed, plan}
    end
  catch
    :exit, _ -> {:changed, plan}
  end

  defp apply_plan(plan) do
    case Dispatch.run_on(plan.pid, plan.cmd, expect_seq: plan.seq) do
      {:ok, _snapshot} -> {:ok, plan}
      {:error, _reason} -> {:changed, plan}
    end
  catch
    :exit, _ -> {:changed, plan}
  end

  # `save-all`: every buffer with unsaved edits, saved as Ctrl-O saves the one you're in
  # (`Reconcile.save/2`: one behind merges first; a conflict or a leftover conflict block isn't
  # written), off the key loop like it. The notice counts them and names the ones not saved.
  defp save_all(%{saving: %{}} = state), do: schedule_repaint(%{state | notice: "still saving"})

  defp save_all(state) do
    opts = [final_newline: state.final_newline]

    files =
      for %{pid: pid, dirty: true} = buf <- safe_buffers(), is_binary(buf[:path]) do
        trim = state.trim_whitespace and Keymap.trims_on_save?(buf.path)
        {pid, buf.path, [{:trim_trailing_whitespace, trim} | opts]}
      end

    case files do
      [] -> schedule_repaint(%{state | notice: "nothing to save"})
      files -> schedule_repaint(start_save(:all, files, state))
    end
  end

  defp safe_save(pid, opts) do
    Reconcile.save(pid, opts)
  catch
    :exit, _ -> {:error, :down}
  end

  # Show `path`, opening it if needed (`open PATH`, ADR-0034). A relative path is from the
  # project root, as for the file operations and the finder, and may not leave it; an absolute
  # one goes anywhere (ADR-0037's 2026-10-19 amendment).
  defp do_open(path, state), do: with_path(state, path, &open_full(path, &1, state))

  defp open_full(path, full, state) do
    cond do
      Geex.Disk.dir?(full) ->
        %{state | notice: "#{path} is a directory"}

      true ->
        # The file you opened is what you look at next, from whichever pane you opened it: a
        # tab in the current file pane.
        case open_tab(full, state) do
          {:ok, _pid, state} ->
            %{state | focus: :editor}

          {:error, reason, state} ->
            %{state | notice: "couldn't open #{path}: #{inspect(reason)}"}
        end
    end
  end

  # Alt+W / `close` (ADR-0038): close the current tab. A buffer still in another tab or pane stays
  # open; otherwise the buffer closes too, refused while it has unsaved edits. The pane then shows
  # the tab before; a pane left with none closes, unless it is the only one, which shows the
  # buffer before (Session's `close_active/0`, a new scratch buffer when none is left).
  @dirty "not closed: unsaved changes (save them, or undo them, first)"

  # The buffer is in the loop's save, or another save is writing it (ADR-0035's 2026-11-15
  # amendment): a tab or pane closing it would end it mid-save.
  defp being_saved?(state, pid) do
    status = safe_status(pid) || %{}
    status[:saving] == true or (state.saving != nil and status[:path] in state.saving.paths)
  end

  defp do_close(state) do
    case Panes.current(state.panes) do
      nil ->
        close_active(state)

      # A preview closes alone, never the buffer, never refused (ADR-0043 §1).
      %{view: :preview} ->
        state = state |> put_panes(Panes.close_tab(state.panes)) |> enter()
        %{state | notice: "closed the preview"}

      %{buffer: pid} ->
        name = status_label(safe_status(pid)[:path])
        rest = Panes.close_tab(state.panes)
        # The file's last source tab closes the file, and its previews with it.
        gone = Panes.drop_buffer(rest, pid)

        cond do
          Panes.elsewhere?(state.panes, pid) ->
            state = state |> put_panes(rest) |> enter()
            %{state | notice: "closed the tab; #{name} is still open in another pane"}

          match?(%{dirty: true}, safe_status(pid)) ->
            %{state | notice: @dirty}

          being_saved?(state, pid) ->
            %{state | notice: @being_saved}

          # The only pane's last tab: Session closes it and picks what to show next, which
          # `adopt_active/2` then shows. Only while Session agrees what that tab is.
          Panes.current(gone) == nil ->
            if safe_active_buffer() == {:ok, pid},
              do: close_active(put_panes(state, gone)),
              else: state

          true ->
            state = state |> put_panes(gone) |> enter()

            case safe_close_buffer(pid) do
              {:ok, label} -> %{state | notice: "closed " <> Path.basename(label)}
              {:error, :dirty} -> %{state | notice: @dirty}
              {:error, :saving} -> %{state | notice: @being_saved}
              {:error, _} -> state
            end
        end
    end
  end

  defp close_active(state) do
    notice =
      case Session.close_active() do
        {:ok, label} -> "closed " <> Path.basename(label)
        {:error, :dirty} -> @dirty
        {:error, :saving} -> @being_saved
        {:error, :no_active_buffer} -> nil
      end

    %{state | notice: notice}
  end

  # Take in what the disk holds now (Alt+D / `fast-forward`, ADR-0034 §1). The buffer's change
  # notification repaints; a merge with conflicts sends its own notice.
  defp do_fast_forward(state) do
    notice =
      case on_active_buffer(&Reconcile.fast_forward/1) do
        {:fast_forwarded, snapshot, 0} -> "caught up with the disk" <> credited(snapshot)
        {:fast_forwarded, _snapshot, _conflicts} -> nil
        :up_to_date -> "already up to date with the disk"
        {:error, :saving} -> "a save is writing the file; try again when it's done"
        {:error, :not_regular} -> "not read: the file is now a FIFO, a device or a socket"
        {:error, _reason} -> "couldn't read the file from disk"
      end

    %{state | notice: notice || state.notice, selection: nil}
  end

  defp credited(%{history: [_ | _] = history}) do
    case List.last(history).meta.actor do
      {:agent, _} = actor -> " (" <> credit(actor) <> ")"
      _ -> ""
    end
  end

  defp credited(_snapshot), do: ""

  # A vertical move keeps the goal column (re-derive the landing column from it, so the
  # horizontal position is preserved across a run of up/down and sticks to line ends);
  # any other cursor move refreshes the goal from where it landed. A live selection
  # extends to the new cursor (the cursor *is* its active end, ADR-0029), unless it is still the
  # match a search selected: the move drops that, as other editors do (ADR-0053, 2026-11-13).
  defp apply_move(state, event, new_cursor, text) do
    {final, goal} =
      if Keymap.vertical?(event) do
        {Keymap.apply_goal(new_cursor, state.goal, text), state.goal}
      else
        {new_cursor, Keymap.goal_column(new_cursor, text)}
      end

    set_cursor(final)
    state = %{state | goal: goal}

    cond do
      state.selection == nil -> state
      state.selection == state.found -> %{state | selection: nil, found: nil}
      true -> %{state | selection: Selection.extend(state.selection, final)}
    end
  end

  # The caret at the very end of the buffer — `{last line, its length}` — for select-all.
  defp end_caret(text) do
    lines = String.split(text, "\n")
    {length(lines) - 1, Geex.Text.length(List.last(lines))}
  end

  ## Clipboard ops (ADR-0015). copy = ring push only (no edit); cut = ring push + a
  ## recorded delete; paste = a recorded insert (or replace, over a selection) baking the
  ## literal text. All consume + clear the selection.

  # A collapsed selection (e.g. Alt+S with no motion yet) selects nothing — copy/cut are
  # no-ops that leave you in highlight mode, never pushing "" or recording a no-op delete.
  defp do_copy(%{selection: nil} = state, _text), do: state

  defp do_copy(%{selection: sel} = state, _text)
       when is_struct(sel, Selection) and sel.anchor == sel.active, do: state

  defp do_copy(%{selection: sel} = state, text) do
    with {:ok, copied} <- Doc.slice(Doc.new(text), Selection.range(sel)),
         do: clip(copied)

    %{state | selection: nil}
  end

  defp do_cut(%{selection: nil} = state, _text), do: state

  defp do_cut(%{selection: sel} = state, _text)
       when is_struct(sel, Selection) and sel.anchor == sel.active, do: state

  defp do_cut(%{selection: sel} = state, text) do
    range = Selection.range(sel)
    {from, _to} = range

    with {:ok, cut_text} <- Doc.slice(Doc.new(text), range) do
      clip(cut_text)
      apply_clipboard_edit(state, replace_cmd(range, ""), from)
    else
      _ -> %{state | selection: nil}
    end
  end

  # geex's own clipboard, and the system's through the terminal (OSC 52, ADR-0039): with the mouse
  # on, the terminal's own selection can't copy.
  defp clip(text) do
    Clipboard.push(text)
    TerminalIO.copy(text)
  end

  defp do_paste(state, cursor, text) do
    case Clipboard.top() do
      "" ->
        state

      pasted ->
        {cmd, landing} =
          case state.selection do
            %Selection{} = sel ->
              {from, _to} = range = Selection.range(sel)
              {replace_cmd(range, pasted), cursor_after_insert(from, pasted, text)}

            nil ->
              {insert_cmd(cursor, pasted), cursor_after_insert(cursor, pasted, text)}
          end

        apply_clipboard_edit(state, cmd, landing)
    end
  end

  # Dispatch a clipboard-produced edit on the one shared path, then place the cursor and
  # refresh the goal from the post-edit text; always clears the selection.
  defp apply_clipboard_edit(state, cmd, landing) do
    case safe_dispatch(cmd) do
      {:ok, %{text: after_text}} ->
        set_cursor(landing)
        %{state | selection: nil, goal: Keymap.goal_column(landing, after_text)}

      _ ->
        %{state | selection: nil}
    end
  end

  defp replace_cmd({{r1, c1}, {r2, c2}}, text) do
    {:ok, cmd} =
      Replace.parse(%{start_line: r1, start_col: c1, end_line: r2, end_col: c2, text: text})

    cmd
  end

  defp insert_cmd({line, col}, text) do
    {:ok, cmd} = Insert.parse(%{line: line, col: col, text: text})
    cmd
  end

  # Where the cursor lands after inserting `text` at a caret — past the inserted bytes,
  # accounting for any newlines (a multi-line paste ends on the last inserted line).
  #
  # Counted on the line as it ends up, so a pasted combining mark that joins the grapheme before
  # it doesn't move the cursor a grapheme too far (the review of item 19).
  # Without the text (a redo's landing): counted by the inserted graphemes alone.
  defp cursor_after_insert({line, col}, inserted) do
    case String.split(inserted, "\n") do
      [single] -> {line, col + Geex.Text.length(single)}
      segments -> {line + length(segments) - 1, Geex.Text.length(List.last(segments))}
    end
  end

  defp cursor_after_insert({line, col}, inserted, text) do
    case String.split(inserted, "\n") do
      [single] -> {line, Geex.Text.length(Geex.Text.slice(line_at(text, line), 0, col) <> single)}
      segments -> {line + length(segments) - 1, Geex.Text.length(List.last(segments))}
    end
  end

  # A paste's text as it goes in: its line breaks the file's `eol`, and the control characters
  # that would draw as nothing (escapes, NUL …) dropped, tabs and line breaks kept.
  defp paste_text(pasted, eol) do
    pasted
    |> String.replace(~r/[\x{0}-\x{8}\x{B}\x{C}\x{E}-\x{1F}\x{7F}-\x{9F}]/u, "")
    |> String.replace(["\r\n", "\r"], "\n")
    |> then(&if(eol == "\r\n", do: String.replace(&1, "\n", "\r\n"), else: &1))
  end

  ## Undo/redo (ADR-0031). History operations on the active buffer — not recorded edits. The
  ## buffer reverts/replays the text and hands back the affected command; the *view* (here)
  ## places the cursor: undo lands where the edit began, redo where it originally left off.

  # A step of several commands (a fast-forward's hunks, a revert's, a trimming save: ADR-0031's
  # 2026-11-12 amendment) moves in one press; the notice says how many edits it was.
  defp do_undo(state) do
    case safe_undo() do
      {:ok, %{text: text} = snap, command} ->
        state
        |> place_after_history_op(edit_start(command, snap), text)
        |> step_notice("undid", snap)

      _ ->
        state
    end
  end

  defp do_redo(state) do
    case safe_redo() do
      {:ok, %{text: text} = snap, command} ->
        state
        |> place_after_history_op(edit_landing(command, snap), text)
        |> step_notice("redid", snap)

      _ ->
        state
    end
  end

  defp step_notice(state, verb, %{step: n}) when n > 1,
    do: %{state | notice: "#{verb} #{n} edits"}

  defp step_notice(state, _verb, _snap), do: state

  # Move the cursor to `target` (clamped to the post-op text), refresh the goal, drop any
  # selection. The buffer's change notification also scheduled a repaint and cleared the
  # selection; positioning the cursor is what undo/redo add on top.
  defp place_after_history_op(state, target, text) do
    cursor = clamp_cursor(target, text)
    set_cursor(cursor)
    %{state | selection: nil, goal: Keymap.goal_column(cursor, text)}
  end

  # Where an undone/redone edit sits, from the command's baked coordinates. Undo lands at the
  # edit's *start* (its effect is gone); redo lands where the edit originally left the cursor.
  # A command with no coordinates of its own (the MCP `edit` tool's search/replace blocks, or any
  # command kind added later) lands where the text changed, as the buffer reports it: its start
  # for an undo, its end for a redo (BUG-14: those raised here).
  defp edit_start(%Insert{line: l, col: c}, _snap), do: {l, c}
  defp edit_start(%Delete{line: l, col: c}, _snap), do: {l, c}
  defp edit_start(%Replace{start_line: l, start_col: c}, _snap), do: {l, c}
  defp edit_start(_command, snap), do: changed(snap, 0)

  defp edit_landing(%Insert{line: l, col: c, text: t}, _snap), do: cursor_after_insert({l, c}, t)
  defp edit_landing(%Delete{line: l, col: c}, _snap), do: {l, c}

  defp edit_landing(%Replace{start_line: l, start_col: c, text: t}, _snap),
    do: cursor_after_insert({l, c}, t)

  defp edit_landing(_command, snap), do: changed(snap, 1)

  defp changed(%{changed: changed}, i), do: elem(changed, i)
  defp changed(_snap, _i), do: {0, 0}

  # Clamp a {line, col} to a valid caret in `text` (a restored/removed line may be shorter).
  defp clamp_cursor({line, col}, text) do
    lines = String.split(text, "\n")
    line = line |> max(0) |> min(length(lines) - 1)
    col = col |> max(0) |> min(Geex.Text.length(Enum.at(lines, line, "")))
    {line, col}
  end

  # Take back the change under the cursor (ADR-0033 §7), after showing it: the lines it would
  # change are marked and the minibuffer asks (ADR-0033's 2026-11-18 amendment). A refusal is
  # said at once. The buffer's change notification repaints once it is applied.
  defp do_revert(state, {line, _col}, scope) do
    planned =
      on_active_buffer(fn pid ->
        with {:ok, plan, info} <- Buffer.plan_revert(pid, line, scope), do: {:ok, pid, plan, info}
      end)

    case planned do
      {:ok, pid, plan, %{actor: actor, hunks: n} = info} ->
        question = "revert #{n} #{hunks(n)} (#{credit(actor)})? (y/n)"

        %{
          state
          | minibuffer: Minibuffer.ask(:confirm, question),
            asking: {:revert, pid, plan, info},
            selection: nil
        }

      refused ->
        %{state | notice: revert_notice(refused), selection: nil}
    end
  end

  # A yes to the revert's question: made exactly as planned, unless the buffer changed meanwhile.
  defp apply_revert(state, pid, plan, info) do
    result =
      try do
        Buffer.apply_revert(pid, plan)
      catch
        :exit, _ -> {:error, :down}
      end

    notice =
      case result do
        {:ok, _snapshot} -> revert_notice({:ok, nil, info})
        {:error, :stale} -> "not reverted: the file changed while you were deciding"
        other -> revert_notice(other)
      end

    %{state | notice: notice, selection: nil}
  end

  # Who a change is credited to, and the change itself, in words. A credit by time says what was
  # proved: the lines changed while the call ran (ADR-0032's 2026-11-18 amendment).
  defp credit({:agent, who} = actor) do
    if Geex.Attest.while?(who),
      do: "changed while #{who(actor)} ran #{who[:program] || who.during}",
      else: who(actor)
  end

  defp credit(actor), do: who(actor)

  defp change_of({:agent, who} = actor) do
    if Geex.Attest.while?(who),
      do: "the change made while #{who(actor)} ran #{who[:program] || who.during}",
      else: "#{who(actor)}'s change"
  end

  defp change_of(actor), do: "#{who(actor)}'s change"

  defp hunks(1), do: "hunk"
  defp hunks(_n), do: "hunks"

  defp revert_notice(result) do
    case result do
      {:ok, _snapshot, %{actor: actor, hunks: n}} ->
        "reverted #{change_of(actor)} (#{n} #{hunks(n)})"

      {:error, {:overlap, actor, ranges}} ->
        "can't revert: #{line_list(ranges)} changed after #{change_of(actor)}"

      {:error, :not_a_change} ->
        "nothing to revert: no agent or outside change last wrote this line"

      {:error, :already_reverted} ->
        "that change already reads as it did before"

      {:error, _reason} ->
        "couldn't find that change in the history"
    end
  end

  defp who({:agent, %{harness: harness, session: session}}),
    do: harness <> "/" <> Geex.Text.slice(session, 0, 8)

  defp who({:llm, model}), do: "llm/" <> to_string(model)
  defp who(_external), do: "an outside writer"

  defp line_list(ranges) do
    ranges
    |> Enum.map(fn
      {n, n} -> "line #{n}"
      {a, b} -> "lines #{a}–#{b}"
    end)
    |> Enum.join(", ")
  end

  defp safe_undo, do: on_active_buffer(&Buffer.undo/1)
  defp safe_redo, do: on_active_buffer(&Buffer.redo/1)

  defp on_active_buffer(fun) do
    case Session.active_buffer() do
      {:ok, pid} -> fun.(pid)
      :error -> {:error, :no_active_buffer}
    end
  catch
    :exit, _ -> {:error, :down}
  end

  defp safe_dispatch(cmd) do
    Dispatch.run(Command.put_meta(cmd, Meta.human()), reply: :view)
  catch
    :exit, _ -> {:error, :down}
  end

  ## Search (ADR-0053): Alt+Q searches the file as the query is typed, its match the selection;
  ## Alt+N selects the next match. One set of matches (`Geex.Search`) serves the selection, the
  ## count and the highlights; a text past `@search_inline` bytes is searched in a process of its
  ## own, and only the newest search's answer counts (ADR-0035).

  # Alt+Q: open the `search:` prompt on the last file pane (Q7), pre-filled with a one-line
  # selection's text, the search starting where the selection does (R4).
  defp open_search(state) do
    state = %{state | focus: :editor} |> off_preview()

    with false <- preview_current?(state),
         {:ok, %{text: text, cursor: cursor} = snap} <- safe_session_view() do
      range = state.selection && Selection.range(state.selection)
      tab = Panes.current(state.panes)

      saved = %{
        cursor: cursor,
        selection: state.selection,
        goal: state.goal,
        seq: snap.seq,
        view: tab && Map.take(tab, [:scroll, :hscroll, :hold])
      }

      prompt = %{start: Search.start_position(range, cursor), saved: saved}
      fill = one_line_text(range, text)
      search = %{state.search | prompt: prompt, note: nil, last: :file}
      state = %{state | search: search, minibuffer: Minibuffer.prefill(:search, fill)}
      schedule_repaint(if fill == "", do: state, else: search_typed(state))
    else
      true -> %{state | notice: "nothing to search here: a preview has no text to select"}
      _ -> state
    end
  end

  # From a preview, the pane it was opened from, when that pane still shows a file.
  defp off_preview(state) do
    with true <- preview_current?(state),
         %{from: from} <- Panes.current(state.panes),
         %{} <- state.panes.panes[from] do
      switch(state, &Panes.focus(&1, from))
    else
      _ -> state
    end
  end

  # The selection's text when it is on one line and not empty: what the prompt starts with.
  defp one_line_text({{l, a}, {l, b}}, text) when b > a do
    case String.split(text, "\n", parts: l + 2) do
      lines when length(lines) > l -> lines |> Enum.at(l) |> Geex.Text.slice(a, b - a)
      _ -> ""
    end
  end

  defp one_line_text(_range, _text), do: ""

  # The prompt's query changed: select its first match from where the search started, or, for
  # an empty query, put back what was there (R4: nothing searched, not "no match").
  defp search_typed(%{search: %{prompt: %{} = prompt}} = state) do
    search = %{state.search | note: nil}
    state = %{state | search: search}

    case Minibuffer.value(state.minibuffer) do
      "" ->
        state = stop_search(state)
        put_back(%{state | search: %{state.search | active: false, goal: nil}}, prompt.saved)

      query ->
        find(%{state | search: %{state.search | active: true}}, query, {prompt.start, 1}, :type)
    end
  end

  defp search_typed(state), do: state

  # Alt+N: the next match after the selection, or the cursor (R4), wrapping. In the prompt, of
  # what is typed (Logan: it stays open); outside, of the last query, else the selection's text.
  defp next_match(%{search: %{prompt: %{}}} = state) do
    with query when query != "" <- Minibuffer.value(state.minibuffer),
         {:ok, snap} <- safe_session_view() do
      find(state, query, {next_from(state, snap), 1}, :press, snap)
    else
      _ -> state
    end
  end

  # A `!` command's locations (ADR-0042's 2026-11-23 amendment). While more may come (the command
  # runs, or lines wait on the resolver), a press with none yet searches the file but keeps the
  # output as what Alt+N steps; with none to come, the file's matches are Alt+N's again.
  defp next_match(%{search: %{last: :output}} = state) do
    case output_steps(state) do
      {:step, out} ->
        case Output.next_link(out, out.at) do
          {i, wrapped?} -> open_output_line(state, i, wrapped?)
          nil -> next_match(put_in(state.search.last, :file))
        end

      :later ->
        state = next_match(put_in(state.search.last, :file))
        put_in(state.search.last, :output)

      :none ->
        next_match(put_in(state.search.last, :file))
    end
  end

  defp next_match(%{search: %{last: :project}} = state) do
    if project_results?(state),
      do: next_result(state),
      else: next_match(put_in(state.search.last, :file))
  end

  defp next_match(state) do
    state = %{state | focus: :editor} |> off_preview()

    with {:ok, %{text: text} = snap} <- safe_session_view(),
         query when is_binary(query) and query != "" <-
           state.search.query ||
             one_line_text(state.selection && Selection.range(state.selection), text) do
      search = %{state.search | query: query, active: true, note: nil}
      find(%{state | search: search}, query, {next_from(state, snap), 1}, :press, snap)
    else
      _ -> %{state | notice: "nothing to search for (#{key_name(state, :search)} searches)"}
    end
  end

  defp next_from(state, %{cursor: cursor}),
    do: Search.after_position(state.selection && Selection.range(state.selection), cursor)

  # The key the bindings give `command`, as the help writes it, or its name.
  defp key_name(state, command) do
    case Bindings.keys(state.keys, command) do
      [key | _] -> Bindings.label(key)
      [] -> "`#{command}`"
    end
  end

  # Search the current buffer for `query`, then select the `n`-th match at or after `from`
  # (`goal`). The answer for this buffer, version and query is kept, so Alt+N after it costs a
  # binary search; a small text is searched here; a bigger one in a process of its own, and a
  # press while it runs adds to the goal rather than starting again (R8).
  defp find(state, query, goal, how, snap \\ nil) do
    with {:ok, %{text: text} = snap} <- if(snap, do: {:ok, snap}, else: safe_session_view()),
         buffer when is_pid(buffer) <- current_buffer(state) do
      key = {buffer, snap.seq, query}

      inline? =
        byte_size(text) <= state.search.inline and query_cost(query) <= @search_query_inline

      case state.search do
        %{found: %{key: ^key, packed: packed}} ->
          apply_found(state, packed, goal)

        # Pressed again while the search runs, nothing moved since: one match further (R8).
        %{task: %{key: ^key}, goal: %{shown: false, at: at} = g} when how == :press ->
          if at == here(state, snap),
            do: put_in(state.search.goal, %{g | n: g.n + 1}),
            else: put_in(state.search.goal, pending(state, snap, goal))

        %{task: %{key: ^key}} when how == :press ->
          put_in(state.search.goal, pending(state, snap, goal))

        _ when inline? ->
          packed = Search.matches(text, query)
          state = stop_search(state)
          state = put_in(state.search.found, %{key: key, packed: packed})
          apply_found(state, packed, goal)

        _ ->
          start_search(state, text, key, pending(state, snap, goal))
      end
    else
      _ -> state
    end
  end

  # How costly a query is to scan for: its graphemes (the scan compares each, R10). Counted no
  # further than the limit.
  defp query_cost(query),
    do: query |> Geex.Text.slice(0, @search_query_inline + 1) |> Geex.Text.length()

  # What an answer still to come selects (`{from, n}`, or nil to select nothing), and what must
  # not have changed by then: the buffer, the cursor and the selection as the key left them. An
  # answer arriving after Esc, a motion or another file selects nothing (it is kept, as `found`).
  defp pending(_state, _snap, nil), do: nil

  defp pending(state, snap, {from, n}),
    do: %{from: from, n: n, shown: false, buffer: current_buffer(state), at: here(state, snap)}

  defp here(state, %{cursor: cursor}), do: {cursor, state.selection}

  # Whether the goal still holds: the same buffer in view, the cursor and selection untouched.
  defp goal_holds?(state, %{buffer: buffer, at: at}) do
    with ^buffer <- current_buffer(state),
         {:ok, snap} <- safe_session_view() do
      here(state, snap) == at
    else
      _ -> false
    end
  end

  # The search in a process of its own: the first match from the goal's start as soon as it is
  # found (R7), then every match. The one it replaces is stopped (R6).
  defp start_search(state, text, {_buffer, _seq, query} = key, goal) do
    state = stop_search(state)
    loop = self()
    first = goal && goal.n == 1 && goal.from

    {pid, ref} =
      spawn_monitor(fn ->
        if first,
          do:
            send(
              loop,
              {:geex_search, self(), {:first, first, Search.first_from(text, query, first)}}
            )

        send(loop, {:geex_search, self(), {:all, Search.matches(text, query)}})
      end)

    search = %{state.search | task: %{pid: pid, ref: ref, key: key}, goal: goal}
    %{state | search: search}
  end

  defp stop_search(%{search: %{task: %{pid: pid, ref: ref}}} = state) do
    Process.demonitor(ref, [:flush])
    Process.exit(pid, :kill)
    put_in(state.search.task, nil)
  end

  defp stop_search(state), do: state

  # The first match, for a goal still starting where it was asked from (a press after a move
  # starts a goal of its own, which this answer isn't for).
  defp search_answered(
         {:first, from, first},
         %{search: %{goal: %{n: 1, shown: false, from: from} = g}} = state
       ) do
    if goal_holds?(state, g) do
      state =
        case first do
          nil -> no_match(state)
          {match, wrapped?} -> select_match(state, match, wrapped?)
        end

      # Shown: what it selected is what the goal now holds, so the full answer leaves it be.
      with {:ok, snap} <- safe_session_view() do
        put_in(state.search.goal, %{g | shown: true, at: here(state, snap)})
      else
        _ -> put_in(state.search.goal, nil)
      end
    else
      put_in(state.search.goal, nil)
    end
  end

  defp search_answered({:first, _from, _first}, state), do: state

  defp search_answered({:all, packed}, %{search: %{task: %{ref: ref, key: key}}} = state) do
    Process.demonitor(ref, [:flush])
    goal = state.search.goal
    search = %{state.search | task: nil, goal: nil, found: %{key: key, packed: packed}}
    state = %{state | search: search}

    case goal do
      %{shown: false, from: from, n: n} = g ->
        if goal_holds?(state, g), do: apply_found(state, packed, {from, n}), else: state

      _ ->
        state
    end
  end

  # Select the `n`-th match at or after `from` in `packed`, wrapping; none: say so.
  defp apply_found(state, _packed, nil), do: state

  defp apply_found(state, packed, {from, n}) do
    case Search.next_at(packed, from) do
      nil ->
        no_match(state)

      {_match, i, wrapped?} ->
        count = Search.count(packed)
        j = i + n - 1
        select_match(state, Search.at(packed, rem(j, count)), wrapped? or j >= count)
    end
  end

  defp select_match(state, {l, s, e}, wrapped?) do
    set_cursor({l, e})
    sel = Selection.new({l, s}) |> Selection.extend({l, e})
    panes = Panes.update_current(state.panes, &%{&1 | hold: nil})
    note = if wrapped?, do: "wrapped to the top"
    state = %{state | selection: sel, found: sel, goal: e, panes: panes}

    if state.search.prompt,
      do: put_in(state.search.note, note),
      else: %{state | notice: note || state.notice}
  end

  # No match: in the prompt the selection clears and the cursor goes back to where the search
  # started; outside it, a notice.
  defp no_match(%{search: %{prompt: %{saved: saved}}} = state) do
    set_cursor(saved.cursor)
    %{state | selection: nil}
  end

  defp no_match(state),
    do: %{state | notice: "no match for “#{Geex.Text.slice(state.search.query || "", 0, 40)}”"}

  # Put back the cursor, selection, goal and scroll the prompt opened on (Esc, an emptied
  # query). A selection made before the text changed under the prompt no longer fits it (R9).
  defp put_back(state, saved) do
    set_cursor(saved.cursor)

    fresh? =
      case safe_session_view() do
        {:ok, %{seq: seq}} -> seq == saved.seq
        _ -> false
      end

    panes =
      case saved.view do
        nil -> state.panes
        view -> Panes.update_current(state.panes, &Map.merge(&1, view))
      end

    %{state | selection: if(fresh?, do: saved.selection), goal: saved.goal, panes: panes}
  end

  # Enter: keep the match selected, the query remembered; an empty prompt runs the last query
  # again (Q4).
  defp submit_search(state) do
    query = Minibuffer.value(state.minibuffer)

    cond do
      query != "" ->
        state = remember(state)
        close_search(%{state | search: %{state.search | query: query, active: true}})

      state.search.query ->
        # Like `/` then Enter: the last query's next match after where the search started.
        query = state.search.query
        state = %{state | minibuffer: Minibuffer.open(:search, query)}
        search = %{state.search | active: true, note: nil}

        with {:ok, snap} <- safe_session_view() do
          from = next_from(state, snap)
          %{state | search: search} |> find(query, {from, 1}, :type, snap) |> close_search()
        else
          _ -> close_search(state)
        end

      true ->
        cancel_search(state)
    end
  end

  defp close_search(state), do: close_minibuffer(state)

  # Esc: everything as it was, the matches no longer shown.
  defp cancel_search(%{search: %{prompt: %{saved: saved}}} = state) do
    state = stop_search(state)
    state = put_back(state, saved)
    close_search(%{state | search: %{state.search | active: false, goal: nil}})
  end

  defp cancel_search(state), do: close_search(state)

  # Before a frame: the matches shown follow the text (Q2) and the file in view. A search whose
  # key no longer fits starts again; with the prompt open it selects again from where the
  # search started, clamped to the text (R9).
  # Takes the frame's own snapshot of the active buffer (one read, not two); says whether it
  # searched, as a search can move the cursor the frame then draws.
  defp refresh_search(%{search: %{active: true}} = state, {:ok, %{seq: seq, text: text} = snap}) do
    query = active_query(state)

    with true <- is_binary(query) and query != "",
         buffer when is_pid(buffer) <- current_buffer(state),
         key = {buffer, seq, query},
         false <- match?(%{found: %{key: ^key}}, state.search),
         false <- match?(%{task: %{key: ^key}}, state.search) do
      # Only with the prompt open does a refresh select (and so move the cursor the frame draws).
      case state.search.prompt do
        %{start: start} ->
          {find(state, query, {clamp_cursor(start, text), 1}, :type, snap), true}

        nil ->
          {find(state, query, nil, :refresh, snap), false}
      end
    else
      _ -> {state, false}
    end
  end

  defp refresh_search(state, _active), do: {state, false}

  defp active_query(%{search: %{prompt: %{}}, minibuffer: mb}), do: Minibuffer.value(mb)
  defp active_query(%{search: %{query: query}}), do: query

  # The matches to draw on `buffer` at this version, when a search is showing them.
  defp search_found(
         %{search: %{active: true, found: %{key: {buffer, seq, q}, packed: p}}} = st,
         buffer,
         %{seq: seq}
       ) do
    if q == active_query(st), do: p
  end

  defp search_found(_state, _buffer, _snap), do: nil

  # "3 of 12": where the selection is among the matches, or how many there are; "…" while
  # they're being counted; "no match".
  defp search_count(%{search: %{task: %{}}}), do: "…"

  defp search_count(%{search: %{found: %{key: {_, _, q}, packed: packed}}} = state) do
    cond do
      q != active_query(state) ->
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

  defp search_count(_state), do: ""

  defp selected_match(sel) do
    case Selection.range(sel) do
      {{l, s}, {l, e}} when e > s -> {l, s, e}
      _ -> nil
    end
  end

  ## Project search (ADR-0053 §6–§7): Alt+Shift+Q (`search-project`, or `search-all` by the
  ## General setting) runs `git grep` (or `grep -r`) through `Geex.Shell` into the output pane,
  ## the first 5,000 lines kept; Alt+N then opens the next result, selecting its match.

  defp open_project_search(state, mode) do
    fill =
      case safe_session_view() do
        {:ok, %{text: text}} ->
          one_line_text(state.selection && Selection.range(state.selection), text)

        _ ->
          ""
      end

    %{state | minibuffer: Minibuffer.prefill(mode, fill)}
  end

  defp run_project_search(%{shell: %{}} = state, _query, _mode), do: %{state | notice: @running}

  defp run_project_search(state, query, mode) do
    root = file_root()
    git? = Geex.Disk.exists?(Path.join(root, ".git"))

    home = System.get_env("HOME") || System.user_home()
    real = &Geex.Search.Project.real_path/1

    case Geex.Search.Project.plan(query, real.(root), git?, home && real.(home)) do
      {:ok, opts} ->
        kind = if mode == :search_all, do: :all, else: :project
        cmd = Geex.Search.Project.command(query, kind, git?, opts)
        {pid, ref} = Shell.start(cmd, cwd: root, first: @search_results)
        Process.send_after(self(), :geex_shell_tick, 1_000)

        out =
          Output.new(cmd, :show, now_ms(),
            max: @search_results,
            search: %{query: query, mode: mode}
          )

        project = %{query: query, mode: mode, at: nil}

        %{
          state
          | shell: %{pid: pid, ref: ref, kind: :show, stopping: false, tty: false},
            focus: :output,
            notice: opts[:note] || state.notice,
            search: %{state.search | last: :project, project: project}
        }
        |> put_output(out)

      {:error, why} ->
        %{state | notice: why}
    end
  end

  # Whether the output pane still holds the last project search's results (a later `!` replaces
  # them: Alt+N is the file's again, Q14).
  defp project_results?(%{output: %Output{search: %{query: q}}, search: %{project: %{query: q}}}),
    do: true

  defp project_results?(_state), do: false

  # Whether Alt+N can step the output pane's locations now, later, or not at all.
  defp output_steps(%{output: %Output{search: nil} = out} = state) do
    cond do
      Output.links?(out) -> {:step, out}
      state.shell != nil or (state.resolver != nil and Output.pending?(out)) -> :later
      true -> :none
    end
  end

  defp output_steps(_state), do: :none

  # Alt+N: the next result line after the one last opened (or the pane's highlight), wrapping:
  # one stop per line (Q13), lines that name no file passed over. The resolver's answers say
  # which do (ADR-0042's 2026-11-23 amendment): no look at the disk here (BUG-26).
  defp next_result(%{output: out, search: %{project: project}} = state) do
    case Output.next_link(out, project.at) do
      nil -> %{state | notice: "no results to step through"}
      {i, wrapped?} -> open_result(state, i, wrapped?)
    end
  end

  # Open result line `i` at its line and select its match there (or the line's start, R14).
  defp open_result(state, i, wrapped? \\ false) do
    out = state.output

    case result_link(out, i) do
      nil ->
        %{state | notice: "no path:line on this line"}

      {full, path, line} ->
        # The line becomes the one Alt+N steps on from, whether or not its file opens, so a
        # result whose file went is passed, not stuck on.
        state = %{state | output: %{out | sel: i, follow: false}}

        state =
          put_in(state.search.project, %{
            (state.search.project || %{query: out.search.query, mode: out.search.mode})
            | at: i
          })

        state = Map.update!(state, :search, &Map.put(&1, :last, :project))

        # One look at the disk, for the one file opened: an answer's file may have gone since
        # it was found, and opening it would make an empty buffer that a save writes back
        # (geex-verifier's F1).
        with true <- Geex.Disk.regular?(full),
             {:ok, pid, state} <- open_where_held(full, state) do
          select_result(%{state | focus: :editor}, pid, line - 1, out.search.query, wrapped?)
        else
          false ->
            %{state | notice: "no such file here: #{path}"}

          {:error, reason, state} ->
            %{state | notice: "couldn't open #{path}: #{inspect(reason)}"}
        end
    end
  end

  # The file result line `i` names and its line: as the resolver found it; for a line it hasn't
  # answered yet (Enter or a click before the answer), read here, for that one line.
  defp result_link(out, i) do
    case Output.link(out, i) do
      %{full: full, path: path, line: line} ->
        {full, path, line}

      nil ->
        if Output.answered?(out, i), do: nil, else: result_target(Output.line(out, i))
    end
  end

  # The file a result line names under the project root, and its line: the first reading of the
  # line that names a file (`Geex.Search.Project.locations/1`).
  defp result_target(nil), do: nil

  defp result_target(text) do
    root = file_root()

    Enum.find_value(Geex.Search.Project.locations(text), fn {path, line} ->
      with {:ok, full} <- FileOps.resolve(path, root),
           true <- Geex.Disk.regular?(full),
           do: {full, path, line},
           else: (_ -> nil)
    end)
  end

  defp select_result(state, pid, line, query, wrapped?) do
    note = if wrapped?, do: "wrapped to the first result"

    with {:ok, %{text: text}} <- safe_buffer_view(pid),
         l when is_binary(l) <- nth_line(text, line),
         [{s, e} | _] <- Search.line_matches(l, query) do
      set_cursor({line, e})
      sel = Selection.new({line, s}) |> Selection.extend({line, e})
      %{state | selection: sel, found: sel, goal: e, notice: note}
    else
      _ ->
        set_cursor({line, 0})

        %{
          state
          | selection: nil,
            goal: 0,
            notice:
              "the match isn't on line #{line + 1} here (an unsaved edit, or bytes git matched)"
        }
    end
  end

  # Line `n` of `text`, reading no further than it.
  defp nth_line(text, n) do
    case String.split(text, "\n", parts: n + 2) do
      lines when length(lines) > n -> Enum.at(lines, n)
      _ -> nil
    end
  end

  ## Minibuffer (the command surface, ADR-0028)

  defp open_minibuffer(state),
    do: schedule_repaint(%{state | minibuffer: Minibuffer.open(:command)})

  defp close_minibuffer(state) do
    state = stop_matching(state)
    finder = %{state.finder | matches: [], submit: false}
    recall = Map.new(state.recall, fn {mode, r} -> {mode, Recall.reset(r)} end)

    schedule_repaint(%{
      state
      | minibuffer: Minibuffer.new(),
        finder: finder,
        asking: nil,
        recall: recall,
        search: %{state.search | prompt: nil, note: nil}
    })
  end

  # The line entered, kept in its mode's history (ADR-0042) and written to the history file in
  # a process of its own.
  defp remember(%{minibuffer: %Minibuffer{mode: mode} = mb} = state)
       when is_map_key(state.recall, mode) or mode in @project_modes do
    mode = recall_list(mode)
    state = update_in(state.recall[mode], &Recall.push(&1, Minibuffer.value(mb)))

    if file = state.history_file do
      lists = Map.new(state.recall, fn {m, r} -> {to_string(m), r.entries} end)
      spawn(fn -> Recall.save(file, lists) end)
    end

    state
  end

  defp remember(state), do: state

  # Which history list a mode keeps its lines in: the project searches share the file search's
  # (Q8).
  defp recall_list(mode) when mode in @project_modes, do: :search
  defp recall_list(mode), do: mode

  # Up and Down in the minibuffer: an older or newer line from its mode's history.
  defp recall(%{minibuffer: %Minibuffer{mode: mode} = mb} = state, dir) do
    list = recall_list(mode)
    r = state.recall[list]
    step = if dir == :older, do: Recall.older(r, Minibuffer.value(mb)), else: Recall.newer(r)

    case step do
      {r, text} ->
        state = put_in(state.recall[list], r)
        schedule_repaint(%{state | minibuffer: Minibuffer.open(mode, text)})

      :none ->
        state
    end
  end

  # A y/n question before a file operation (`Geex.Loop.FileOps`): `y` runs it; `n`, Enter, Esc
  # and `no` don't. Other keys wait for an answer; quitting still quits.
  defp apply_minibuffer_key(event, %{minibuffer: %Minibuffer{mode: :confirm}} = state) do
    case event do
      {:char, c} when c in ["y", "Y"] ->
        case state.asking do
          {:replace, scope, plans} -> apply_replace(close_minibuffer(state), scope, plans)
          {:revert, pid, plan, info} -> apply_revert(close_minibuffer(state), pid, plan, info)
          op -> start_file_op(close_minibuffer(state), op)
        end

      e when e in [{:char, "n"}, {:char, "N"}, {:key, :enter}, {:key, :esc}] ->
        %{close_minibuffer(state) | notice: "nothing done"}

      {:cmd, :select_clear} ->
        %{close_minibuffer(state) | notice: "nothing done"}

      {:cmd, :quit} ->
        quit(state)

      _ ->
        state
    end
  end

  # Keys while the minibuffer is open go to its input; Enter submits, Esc / `no`
  # cancels, and quitting still quits (so you are never trapped). Everything else is ignored.
  #
  # The motion commands are the editor's (ADR-0047), whatever keys run them: in a picker, up and
  # down move the highlight; elsewhere they bring back what was entered before; left and right
  # move the input's cursor. A plain `w`/`s` still types into the filter: only a bound key is a
  # command.
  # The `search:` prompt (ADR-0053): typing searches as it goes (below), Enter keeps the match,
  # Esc puts everything back, Alt+N the next match with the prompt open (Logan's answer).
  defp apply_minibuffer_key(event, %{minibuffer: %Minibuffer{mode: :search}} = state)
       when event in [{:key, :enter}, {:key, :esc}, {:cmd, :select_clear}, {:cmd, :next_match}] do
    case event do
      {:key, :enter} -> submit_search(state)
      {:cmd, :next_match} -> schedule_repaint(next_match(state))
      _ -> cancel_search(state)
    end
  end

  defp apply_minibuffer_key(event, %{minibuffer: mb} = state) do
    case event do
      {:cmd, :up} when mb.mode in @pickers ->
        move_palette(state, -1)

      {:cmd, :down} when mb.mode in @pickers ->
        move_palette(state, +1)

      {:cmd, :up} when is_map_key(state.recall, mb.mode) or mb.mode in @project_modes ->
        state |> recall(:older) |> search_typed()

      {:cmd, :down} when is_map_key(state.recall, mb.mode) or mb.mode in @project_modes ->
        state |> recall(:newer) |> search_typed()

      {:char, g} ->
        schedule_repaint(typed(%{state | minibuffer: Minibuffer.insert(mb, g)}))

      # A paste: its first line, at most @paste_line graphemes, in one insert (the minibuffer is
      # one line, and inserting grapheme by grapheme re-splits the input every time).
      {:paste, pasted} ->
        line = pasted |> String.split(["\r\n", "\r", "\n"], parts: 2) |> hd()
        line = line |> paste_text("\n") |> Geex.Text.slice(0, @paste_line)
        schedule_repaint(typed(%{state | minibuffer: Minibuffer.insert(mb, line)}))

      {:key, :backspace} ->
        schedule_repaint(typed(%{state | minibuffer: Minibuffer.backspace(mb)}))

      {:cmd, :left} ->
        schedule_repaint(%{state | minibuffer: Minibuffer.left(mb)})

      {:cmd, :right} ->
        schedule_repaint(%{state | minibuffer: Minibuffer.right(mb)})

      # The rest of the motion cluster on the input (2026-11-13): a word back and forward by the
      # editor's own word rule, the line's start and end, and Home and End as the same.
      {:cmd, word} when word in [:word_back, :word_forward] ->
        {:move, {0, col}} = Keymap.resolve({:cmd, word}, {0, mb.cursor}, mb.input)
        schedule_repaint(%{state | minibuffer: Minibuffer.move_to(mb, col)})

      {:cmd, start} when start in [:line_start, :top] ->
        schedule_repaint(%{state | minibuffer: Minibuffer.move_to(mb, 0)})

      {:cmd, finish} when finish in [:line_end, :bottom] ->
        schedule_repaint(%{state | minibuffer: Minibuffer.move_to(mb, :end)})

      {:key, :delete} ->
        schedule_repaint(typed(%{state | minibuffer: Minibuffer.delete(mb)}))

      {:key, :enter} ->
        submit_minibuffer(state)

      {:key, :esc} ->
        close_minibuffer(state)

      {:cmd, :select_clear} ->
        close_minibuffer(state)

      {:cmd, :quit} ->
        quit(state)

      _ ->
        state
    end
  end

  # What the minibuffer's input changing sets off: the finder's search, or the file's (ADR-0053).
  defp typed(state), do: state |> refresh_matches() |> search_typed()

  # Run the typed command, then close. The grammar is `Geex.Loop.Verbs` (the keymap's
  # typed twin, ADR-0028 parity): `line N` / a bare number resolve through the same
  # `Geex.MCP.ViewActions.line/1` an agent's `tools/call line` hits (ADR-0030 — the
  # old in-loop go-to-line hack is retired), and plain verbs (`copy`, `undo`, `save`,
  # …) apply through the same apply_action/4 the chords use. Unknown input is a no-op.
  # Grid commands (ADR-0027) and the palette (ADR-0028 §3); search and the finder are next.
  # Anything submitted but a quit disarms a quit that unsaved edits stopped (mod-verify's review).
  defp submit_minibuffer(state),
    do: submit_now(%{state | quit_armed: state.quit_armed and submits_quit?(state)})

  defp submits_quit?(%{minibuffer: %Minibuffer{mode: :command} = mb}),
    do: Verbs.parse(Minibuffer.value(mb)) == {:action, :quit}

  defp submits_quit?(%{minibuffer: %Minibuffer{mode: :palette} = mb} = state),
    do: match?(%{invoke: {:action, :quit}}, Enum.at(candidates(state), mb.sel))

  defp submits_quit?(_state), do: false

  defp submit_now(%{minibuffer: %Minibuffer{mode: :grid}} = state) do
    state = remember(state)

    # A preview can have become current while grid mode was open (the tab before closed): its
    # buffer is read-only from here.
    if preview_current?(state),
      do: state |> close_minibuffer() |> read_only(),
      else: close_minibuffer(do_grid(Verbs.parse_grid(Minibuffer.value(state.minibuffer)), state))
  end

  # A project search: Enter runs it; an empty prompt the last one again (Q4).
  defp submit_now(%{minibuffer: %Minibuffer{mode: mode} = mb} = state)
       when mode in @project_modes do
    query = Minibuffer.value(mb)

    query =
      if query == "" and state.search.project, do: state.search.project.query, else: query

    state =
      if query == "", do: close_minibuffer(state), else: state |> remember() |> close_minibuffer()

    if query == "", do: state, else: run_project_search(state, query, mode)
  end

  # The palette: Enter runs the **highlighted** candidate. Re-derive the candidate list from
  # the current input (the same `candidates/1` the popup renders, so what Enter runs is
  # exactly what is highlighted), pick the `sel`-th, and dispatch it (`dispatch_palette/2`).
  # No match under the cursor (empty list) just closes.
  defp submit_now(%{minibuffer: %Minibuffer{mode: :palette} = mb} = state) do
    pick(Enum.at(candidates(state), mb.sel), state)
  end

  # The buffer picker: Enter shows the highlighted buffer.
  defp submit_now(%{minibuffer: %Minibuffer{mode: :buffers} = mb} = state) do
    pick(Enum.at(candidates(state), mb.sel), state)
  end

  # The finder: Enter opens the highlighted file. While the files are still being read, or the
  # search for what was typed is still running, wait for it: its answer opens the top match
  # (`submit`).
  defp submit_now(%{minibuffer: %Minibuffer{mode: :files}} = state)
       when state.tree.files == nil or state.finder.matching != nil,
       do: put_in(state.finder.submit, true)

  defp submit_now(%{minibuffer: %Minibuffer{mode: :files} = mb} = state) do
    query = String.trim(Minibuffer.value(mb))

    case Enum.at(candidates(state), if(state.finder.submit, do: 0, else: mb.sel)) do
      %{invoke: {:file, _path}} = entry ->
        pick(entry, state)

      nil when query != "" and is_binary(state.tree.files) ->
        %{close_minibuffer(state) | notice: "no file matches “#{query}”"}

      nil ->
        close_minibuffer(state)
    end
  end

  # The new path for a rename (`rename` alone, the tree's `r`); an empty one changes nothing.
  defp submit_now(%{minibuffer: %Minibuffer{mode: :ask} = mb, asking: {:rename, from}} = state) do
    state = close_minibuffer(state)

    case String.trim(Minibuffer.value(mb)) do
      "" -> state
      to -> with_path(state, to, &start_file_op(state, {:rename, from, &1}))
    end
  end

  # Close first, then act: an action may open the minibuffer again (`buffers` opens its picker).
  defp submit_now(state) do
    input = Minibuffer.value(state.minibuffer)
    state = state |> remember() |> close_minibuffer()

    case Verbs.parse(input) do
      {:line, n} -> if preview_current?(state), do: read_only(state), else: jump_to_line(n, state)
      {:open, path} -> do_open(path, state)
      {:new, path} -> with_path(state, path, &start_file_op(state, {:new, &1}))
      {:mkdir, path} -> with_path(state, path, &start_file_op(state, {:mkdir, &1}))
      {:rename, path} -> rename_current(state, path)
      {:shell, cmd} -> run_shell(state, cmd)
      :shell_again -> shell_again(state)
      {:pipe, cmd} -> run_pipe(state, cmd)
      {:command, command} -> typed_command(command, state)
      {:search, mode, text} -> typed_search(mode, text, state)
      {:replace, scope, text} -> start_replace(scope, text, state)
      {:action, action} -> apply_verb(action, state)
      :cancel -> state
      :unknown -> %{state | notice: "unknown command: #{String.trim(input)}"}
    end
  end

  # `search TEXT`, `search-project TEXT`, `search-all TEXT`: the command's prompt, opened as its
  # key opens it, then TEXT in it in place of any pre-fill, then Enter, as if typed there. A
  # prompt that didn't open (a preview has no text to search) leaves its notice.
  defp typed_search(mode, text, state) do
    state = typed_command(mode, state)

    case state.minibuffer do
      %Minibuffer{mode: ^mode} ->
        state = %{state | minibuffer: Minibuffer.open(mode, text)}
        state = if mode == :search, do: search_typed(state), else: state
        apply_minibuffer_key({:key, :enter}, state)

      _ ->
        state
    end
  end

  # `!!`: the last `!` command run here, else (after a restart) the newest one in the kept
  # history of typed lines; it runs only because `!!` was typed.
  defp shell_again(state) do
    kept =
      Enum.find_value(state.recall.command.entries, fn line ->
        with {:shell, cmd} <- Verbs.parse(line), do: cmd, else: (_ -> nil)
      end)

    case state.last_shell || kept do
      nil -> %{state | notice: "no ! command yet"}
      cmd -> run_shell(state, cmd)
    end
  end

  defp rename_current(state, path) do
    with_current_file(state, "rename", fn from ->
      with_path(state, path, &start_file_op(state, {:rename, from, &1}))
    end)
  end

  # Run a picker's candidate, by Enter or a click (ADR-0039): a file opens, a buffer shows, a
  # command runs. Nothing (an empty list) just closes.
  defp pick(%{invoke: {:file, path}}, state),
    do: do_open(Path.join(safe_start().root, path), close_minibuffer(state))

  defp pick(%{invoke: {:buffer, pid}}, state) do
    state = leave(state)
    safe_set_active(pid)
    close_minibuffer(show_opened(state, pid))
  end

  defp pick(%{invoke: invoke}, state), do: dispatch_palette(invoke, state)
  defp pick(nil, state), do: close_minibuffer(state)

  # Move the palette highlight by `delta` (Alt+I/K, arrows), **wrapping** at the ends so a long
  # list cycles. Clamp against the *current* candidate count (the filter may have narrowed it);
  # an empty list leaves `sel` untouched.
  defp move_palette(%{minibuffer: mb} = state, delta) do
    case length(candidates(state)) do
      0 ->
        state

      count ->
        schedule_repaint(%{
          state
          | minibuffer: Minibuffer.select(mb, Integer.mod(mb.sel + delta, count))
        })
    end
  end

  # Run a picked palette command. A zero-arg `{:action, atom}` dispatches through the shared
  # `apply_verb`/`apply_action` vocabulary (the same path `Alt+C` / a typed `copy` take) then
  # closes. A `{:typed, prefix}` command still needs an argument, so instead of running it we
  # **hand off** to `:command` mode pre-filled with the verb (e.g. `line `) for the user to
  # complete — the palette is a launcher, the typed parser finishes the job.
  defp dispatch_palette({:action, action}, state), do: apply_verb(action, close_minibuffer(state))

  # A command that had only a key (ADR-0047), picked: as if typed.
  defp dispatch_palette({:command, command}, state),
    do: typed_command(command, close_minibuffer(state))

  defp dispatch_palette({:typed, prefix}, state),
    do: schedule_repaint(%{state | minibuffer: Minibuffer.open(:command, prefix <> " ")})

  # A typed or picked command (ADR-0047 §6). Those whose keys work from anywhere (`settings`,
  # `stop`, `resize …`) run as their key does, on what has focus; the rest act on the file you
  # were last in, whatever has focus, as the older typed verbs do (`apply_verb/2`), and focus
  # stays. `pane-next` reads the focus too (it goes to the pane after the focused one), since
  # moving focus is what it does.
  defp typed_command(command, state) do
    if command in [:settings, :stop_shell] or match?({:resize, _}, command),
      do: dispatch_key({:cmd, command}, state),
      else: apply_editor_key({:cmd, command}, state)
  end

  ## Grid commands (ADR-0027). The coordinates typed in `:grid` mode are **display columns**
  ## (the ruler is up); cast `x` to a grapheme against the target line, resolve to a caret /
  ## span (pure `Geex.Coord`), then apply — `goto` moves the cursor, `copy`/`cut` run over the
  ## resolved range through the existing clipboard ops (which also shows it as a selection).

  defp do_grid(:cancel, state), do: state
  defp do_grid(:unknown, state), do: state
  defp do_grid({:goto, coord}, state), do: grid_goto(coord, state)
  defp do_grid({:copy, range}, state), do: grid_clip(range, state, :copy)
  defp do_grid({:cut, range}, state), do: grid_clip(range, state, :cut)

  defp grid_goto(coord, state) do
    with {:ok, %{text: text}} <- safe_session_view(),
         {:ok, cursor} <- Coord.to_caret(cast_coord(coord, text, state.tab_size), Doc.new(text)) do
      set_cursor(cursor)
      %{state | goal: Keymap.goal_column(cursor, text), selection: nil}
    else
      _ -> state
    end
  end

  defp grid_clip(range, state, op) do
    with {:ok, %{text: text}} <- safe_session_view(),
         {:ok, {from, to}} <-
           Coord.to_span(cast_range(range, text, state.tab_size), Doc.new(text)) do
      if from == to do
        # Both endpoints clamped to the same caret (each overshot a short line, the "to end of
        # line" idiom on both ends) → a genuine no-op. Clear the selection so the next motion has
        # nothing stale to extend: do_copy/do_cut's collapsed guard would *return state unchanged*,
        # leaving a truthy-but-collapsed %Selection{} that apply_move would turn into a phantom
        # highlight. (The non-grid path never synthesizes a selection, so it can't hit this.)
        %{state | selection: nil}
      else
        # Set the resolved span as the selection (so the region is visible), then reuse the
        # clipboard op — copy = slice+push, cut = push + a recorded delete; both clear it.
        state = %{state | selection: Selection.new(from) |> Selection.extend(to)}
        if op == :copy, do: do_copy(state, text), else: do_cut(state, text)
      end
    else
      _ -> state
    end
  end

  # Cast a display-column coordinate to a grapheme one against its target line (ADR-0027 §"display
  # ruler"). `y` past EOF leaves `x` cast against "" — harmless, since `to_caret`/`to_span` reject
  # the out-of-range `y` anyway.
  defp cast_coord(%Coord{x: x, y: y}, text, tab),
    do: %Coord{x: Width.col_at_display(line_at(text, y - 1), x, tab), y: y}

  defp cast_range(%Coord.Range{from: from, to: to} = range, text, tab),
    do: %{range | from: cast_coord(from, text, tab), to: cast_coord(to, text, tab)}

  # Go-to-line through the one shared resolution (ViewActions sets the cursor); on
  # success refresh the view-local goal from the landing. A jump clears the selection
  # (it is a jump, not motion — only motion extends a selection, ADR-0029).
  defp jump_to_line(n, state) do
    with {:ok, cursor} <- safe_view_line(n),
         {:ok, %{text: text}} <- safe_session_view() do
      %{state | goal: Keymap.goal_column(cursor, text), selection: nil}
    else
      _ -> state
    end
  end

  # ViewActions.line/1 makes bare Session calls (the MCP door has the protocol's -32603
  # containment); on the loop's door, contain an exit like every other Session/Buffer
  # touch here — a typed `line N` must never crash the loop.
  defp safe_view_line(n) do
    ViewActions.line(n)
  catch
    :exit, _ -> {:error, :down}
  end

  # A typed verb needs the same cursor + text context a keystroke has — fetch it fresh.
  # :quit must work with no buffer open (you can always type `quit`); the rest no-op.
  defp apply_verb(:quit, state), do: apply_action(:quit, {0, 0}, "", state)

  # While a preview is current, its buffer is Session's active one: only the verbs that need no
  # cursor reach it (ADR-0043 §1).
  defp apply_verb(action, state) do
    if preview_current?(state) and not preview_verb?(action),
      do: schedule_repaint(%{state | notice: @read_only}),
      else: verb(action, state)
  end

  defp preview_verb?({kind, _}) when kind in [:tab, :theme], do: true

  defp preview_verb?(action),
    do:
      action in [
        :find_file,
        :buffers,
        :close,
        :toggle_tree,
        :toggle_edits,
        :split_rows,
        :split_cols,
        :tab_next,
        :tab_prev,
        :toggle_mouse,
        :save,
        :save_all,
        :cancel_save,
        :fast_forward,
        :select_clear,
        :delete_file,
        :rename_file,
        :toggle_preview
      ]

  defp verb(:save_all, state), do: save_all(state)

  # `cancel-save` (2026-11-15): stop the save under way before its write begins.
  defp verb(:cancel_save, %{saving: nil} = state),
    do: schedule_repaint(%{state | notice: "nothing is being saved"})

  defp verb(:cancel_save, %{saving: %{quit: quit}} = state) do
    case cancel_save(state) do
      {:cancelled, state} ->
        after_save(quit, state)

      {:writing, state} ->
        schedule_repaint(%{state | notice: "already writing: it finishes that file, then stops"})
    end
  end

  # `delete` checks what's there and asks y/n (`Geex.Loop.FileOps`); `rename` alone asks for
  # the path.
  defp verb(:delete_file, state),
    do: with_current_file(state, "delete", &start_file_op(state, {:delete, &1}))

  defp verb(:rename_file, state) do
    with_current_file(state, "rename", fn from ->
      shown = FileOps.name(from, file_root())
      ask_rename(state, from, shown, shown)
    end)
  end

  # Switching and closing buffers need no text either (and work with none active).
  defp verb(action, state)
       when action in [:buffers, :close, :toggle_edits, :toggle_tree] or
              action in [:find_file] or
              action in [:toggle_mouse, :toggle_preview] or
              action in [:split_rows, :split_cols, :tab_next, :tab_prev] or
              (is_tuple(action) and elem(action, 0) in [:tab, :theme]),
       do: apply_action(action, {0, 0}, "", state)

  defp verb(action, state) do
    case safe_session_view() do
      {:ok, %{text: text, cursor: cursor}} -> apply_action(action, cursor, text, state)
      _ -> state
    end
  end

  defp set_cursor(cursor) do
    Session.set_cursor(cursor)
  catch
    :exit, _ -> :ok
  end

  # The overlay's spans and background ranges (ADR-0056) over byte `ranges`, ranges a few KB
  # apart asked for as one, so a frame scrolled sideways asks once, not once per row.
  # With the setting off (ADR-0056 §6) the ranges are left out, so none is drawn.
  defp window_spans(nil, _ranges, _ts?), do: []

  defp window_spans(reactor, ranges, ts?) do
    windows =
      ranges
      |> Enum.reduce([], fn
        {from, to}, [{f, t} | rest] when from - t < 4096 -> [{f, max(t, to)} | rest]
        range, acc -> [range | acc]
      end)
      |> Enum.reverse()
      |> Enum.map(fn {from, to} -> safe_highlights(reactor, from, to) end)

    %{
      spans: Enum.flat_map(windows, &((&1 && &1.spans) || [])),
      ranges: if(ts?, do: Enum.flat_map(windows, &((&1 && &1[:ranges]) || [])), else: [])
    }
  end

  # A transient/absent TerminalIO must not crash the loop on startup; fall back to
  # a sane default size (the next :resize corrects it). window_size/0 returns
  # {cols, rows}, which is geex's {w, h} directly.
  defp safe_window_size do
    case TerminalIO.window_size() do
      {:ok, {cols, rows}} -> {cols, rows}
      _ -> {80, 24}
    end
  catch
    :exit, _ -> {80, 24}
  end

  defp safe_subscribe_buffer(pid) do
    Buffer.subscribe(pid, self())
  catch
    :exit, _ -> :error
  end

  # The active buffer as a key reads it and a frame draws it, with the cursor (`Session.view/0`):
  # its text, not the lines, blame and history a snapshot copies, which grow with the file and
  # the session (BUG-38).
  defp safe_session_view do
    Session.view()
  catch
    :exit, _ -> {:error, :down}
  end

  defp safe_active_buffer do
    Session.active_buffer()
  catch
    :exit, _ -> :error
  end

  defp safe_set_active(pid) do
    Session.set_active_buffer(pid)
  catch
    :exit, _ -> :ok
  end

  defp safe_open_file(path) do
    Session.open_file(path)
  catch
    :exit, _ -> {:error, :down}
  end

  defp safe_close_buffer(pid) do
    Session.close_buffer(pid)
  catch
    :exit, _ -> {:error, :down}
  end

  # A buffer's text as `safe_session_view/0` reads the active one's (`Buffer.view/2`), with
  # `cursor` clamped to it when one is given.
  defp safe_buffer_view(pid, cursor \\ nil) do
    {:ok, Buffer.view(pid, cursor)}
  catch
    :exit, _ -> :error
  end

  # Who last wrote `count` lines from `from` (`Buffer.blame/3`): the rows a frame draws, `[]`
  # when the buffer is gone.
  defp safe_blame(pid, from, count) when is_pid(pid) do
    Buffer.blame(pid, from, count)
  catch
    :exit, _ -> []
  end

  defp safe_blame(_pid, _from, _count), do: []

  defp safe_status(pid) do
    Buffer.status(pid)
  catch
    :exit, _ -> nil
  end

  # The overlay to paint: the optimistically-shifted overlay when a recent edit's
  # exact re-highlight is still in flight, else the exact result — so the edited
  # line's colours stay aligned across a keystroke (ADR-0022; no tail flicker).
  defp safe_highlights(reactor, from, to) do
    Reactor.render(reactor, from, to)
  catch
    :exit, _ -> nil
  end
end
