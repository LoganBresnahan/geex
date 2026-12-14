defmodule Geex.Loop.State do
  @moduledoc """
  The key loop's state (`Geex.Loop`): what a key changes and a frame is drawn from, and the
  questions both ask of it.

  A struct, so the compiler catches a field that isn't there. It can only where it knows a value
  is this struct, and it forgets that of one returned from a private function, so every function
  that takes the state says so in its head, `%State{} = state` (`state_test.exs` checks them).
  """

  alias Geex.{Minibuffer, Theme}
  alias Geex.Loop.{Bindings, Panes}
  alias Geex.Minibuffer.Recall

  # A text up to this many bytes is searched within the key that asked (ADR-0053, R10): measured
  # at 16 KB with a short query, 0.13 ms for ASCII and at most 1.4 ms for the slowest text
  # (combining marks, emoji before invalid bytes, folded); a longer one in a process of its own
  # (ADR-0035).
  @search_inline 16_384

  # How long the warning that a quit would cut a write short is up before a quit may.
  @cut_after_ms 1_000

  # What `new/2` works out or makes; the rest start as they are written below.
  @enforce_keys [
    :w,
    :h,
    :keys,
    :theme,
    :panes,
    :minibuffer,
    :recall,
    :edits_shown,
    :tree_shown,
    :tree
  ]

  defstruct [
    :w,
    :h,
    # The column Up and Down aim for (`Keymap.goal_column/2`: a grapheme column, or `:eol`), and
    # the current tab's selection (`Geex.Selection`).
    goal: 0,
    selection: nil,
    # Which command each bound key runs (ADR-0047), the defaults until remapping lands.
    keys: nil,
    theme: nil,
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
    installing: %{},
    hinted: [],
    # What settings.json keeps, read when the view opens and after each change it makes.
    settings_saved: %{},
    # What the start is at (`Geex.open_paths/1`): what geex was started on, then each file as it is
    # read, and nil once it is through. The empty pane names it, and no other file is opened until
    # then (BUG-55).
    opening: nil,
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
    # the sizes, `:sizes` (`geex FILE`) only the sizes, `nil` nothing, and `:unopened`, when none of
    # the last session's files could be opened, only the sizes until a file is open; and what was
    # kept last. `session_kept` is what the writer last confirmed (the sizes alone, when only they
    # are kept), `session_pending` what it was sent and hasn't answered, `session_writer` its pid.
    session: nil,
    session_kept: nil,
    session_pending: nil,
    session_writer: nil,
    # The file panes and their tabs (ADR-0038); `watched` every buffer in a tab: its monitor
    # and its highlight reactor, `%{pid => %{ref, reactor}}`.
    panes: nil,
    watched: %{},
    # How far the text of each file on screen reaches (`Geex.Loop.Extent`), by buffer, as the last
    # frame measured it.
    extents: %{},
    # The markdown previews (ADR-0043 §3), by buffer: its preview process (monitored), the rows
    # it last sent per width, its status, the grammars its code blocks name, the widths it was
    # last told, and the last rows of any width (drawn, clipped, until a tab's own arrive).
    previews: %{},
    # A `:repaint` is posted and hasn't come yet: further changes fold into it.
    repaint?: false,
    minibuffer: nil,
    # A one-line message from the buffer (`{:geex_buffer_notice, …}`, e.g. a reconcile
    # conflict, ADR-0032), shown on the status line until the next key.
    notice: nil,
    # While what the start couldn't open is said: the messages to show after it, oldest first.
    notices: nil,
    # Ctrl-O was just refused over a leftover conflict block: the next key, if it is
    # Ctrl-O again, saves anyway (ADR-0034 §3).
    save_armed: false,
    # The save under way in a process of its own (Ctrl-O or `save-all`, ADR-0035's 2026-11-15
    # amendment), or nil: `%{pid, ref, flag, kind: :one | :all, paths, results, slow, quit,
    # cancel}`.
    # `flag` is the atomics cell the save and a cancel agree through (`Geex.Loop.SaveFlag`);
    # `results` each file's `{path, result}` as it is done, newest first; `slow` once it has
    # run past the loop's `@save_slow_ms`; `quit` nil, `:waiting` (quit once it is done), `:now` (a second
    # quit: leave once its write is done, or at `leave_by`) or `:shutdown` (the terminal
    # closing or a signal: leave once the save is done, or at `leave_by`); Esc calls off only
    # `:waiting`; `cut_after` the monotonic ms from which a quit may cut the save short
    # (`cut_after_ms/0` after the warning went up); `leave_by` the deadline (`%{token, timer}`)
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
    recall: nil,
    history_file: nil,
    # The edits pane (ADR-0034 §6): shown at start when the terminal has 20 rows; `edits`
    # toggles it (Alt+E). `focus` is where keys go (`Alt+<`, `Alt+>`); `edits_sel` its
    # highlighted entry.
    edits_shown: nil,
    focus: :editor,
    edits_sel: 0,
    edits_view: %{top: 0, hold: nil, entries: []},
    # The file tree (ADR-0034 §5): shown at start from 100 columns (once geex knows its
    # root); `tree` toggles it. The files are read when it is first drawn, shown, or focused,
    # in a process of their own: `reading` is that process's `{pid, monitor}` until its
    # `index` arrives.
    # `files` is the same read's file list, packed for the finder (`Geex.Finder.pack/1`).
    # `top` is the first row shown and `hold` the `sel` the wheel last scrolled at
    # (`Geex.Loop.Frame` settles them, ADR-0039).
    # `again` when the files changed on disk while a read ran (`Geex.Tree.Watcher`), so it
    # reads once more when that one answers.
    # `made` the directories made here (`mkdir`, the tree's `a`), shown while they exist even
    # empty, which a list of files can't show; `want` the path to highlight once a read
    # lists it (what `new`, `mkdir` or `rename` just made).
    # `links` the symlinked folders being listed now they're open (BUG-24), by path:
    # `{pid, monitor}`.
    # `marks` what git said of the files when it was last asked (`Geex.Tree.Marks`, ADR-0060).
    tree_shown: nil,
    tree: nil,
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
    # `last` is what Alt+N steps: the file's matches, or a project search's results (`project`,
    # `%{query, mode, at}`: the result line Alt+N last opened).
    search: %{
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
    tree_w: nil,
    edits_h: nil,
    # A scroll bar's thumb held (ADR-0039 §7): `%{pane, buffer, axis, grab}`, the cell within
    # the thumb under the pointer. Until the release.
    scrolling: nil
  ]

  @type t :: %__MODULE__{}

  @doc "The state of a loop on a `w` × `h` terminal, attached to no buffer."
  @spec new(pos_integer(), pos_integer()) :: t()
  def new(w, h) do
    %__MODULE__{
      w: w,
      h: h,
      keys: Bindings.defaults(),
      theme: Theme.default(),
      panes: Panes.new(),
      minibuffer: Minibuffer.new(),
      recall: %{command: Recall.new(), grid: Recall.new(), search: Recall.new()},
      edits_shown: h >= 20,
      tree_shown: w >= 100,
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
        links: %{},
        marks: %Geex.Tree.Marks{}
      }
    }
  end

  @doc "The current tab's buffer, or `nil` when the current pane has no tab."
  @spec current_buffer(t()) :: pid() | nil
  def current_buffer(%__MODULE__{} = state) do
    case Panes.current(state.panes) do
      %{buffer: pid} -> pid
      nil -> nil
    end
  end

  @doc "Whether the current tab is a markdown preview (ADR-0043)."
  @spec preview_current?(t()) :: boolean()
  def preview_current?(%__MODULE__{} = state), do: Panes.preview?(Panes.current(state.panes))

  @doc """
  Which pane has focus, of those `layout` has room for: one a resize hid gives it back to the
  editor.
  """
  @spec focused(t(), Geex.Layout.t()) :: :editor | :tree | :edits | :output
  def focused(%__MODULE__{} = state, layout) do
    case state.focus do
      :output when layout.edits != nil and state.output != nil -> :output
      :edits when layout.edits != nil and state.output == nil -> :edits
      :tree when layout.tree != nil -> :tree
      _ -> :editor
    end
  end

  @doc "What is being searched for: the prompt's query while it is open, else the last one entered."
  @spec active_query(t()) :: String.t() | nil
  def active_query(%__MODULE__{search: %{prompt: %{}}, minibuffer: mb}), do: Minibuffer.value(mb)
  def active_query(%__MODULE__{search: %{query: query}}), do: query

  @doc """
  The matches to draw on `buffer` as `view` read it (`Geex.Search`'s packed set), when a search is
  showing them and they are this version's; else `nil` (ADR-0053).
  """
  @spec shown_matches(t(), pid() | nil, map()) :: binary() | nil
  def shown_matches(
        %__MODULE__{search: %{active: true, found: %{key: {buffer, seq, q}, packed: p}}} = state,
        buffer,
        %{seq: seq}
      ) do
    if q == active_query(state), do: p
  end

  def shown_matches(_state, _buffer, _view), do: nil

  @doc """
  How long, in milliseconds, the warning that a quit would cut a save's write short is up before a
  quit may: the loop waits it out, and the status line says it.
  """
  @spec cut_after_ms() :: pos_integer()
  def cut_after_ms, do: @cut_after_ms
end
