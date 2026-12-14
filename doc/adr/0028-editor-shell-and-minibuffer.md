# ADR-0028: The editor shell — screen regions, the minibuffer, and the buffer/view/pane model

- **Status:** Accepted. **Keys amended** 2026-10-17 by [ADR-0037](0037-pane-and-file-keys.md):
  the palette is `Alt+I` (`Alt+P` became the next pane; the preview since ADR-0051). **Amended 2026-11-09 (recorded 2026-11-10):** catalog entries carry `usage` and `aliases`, and the catalog covers every typed verb (for `Alt+Y`'s Commands tab). **Amended 2026-11-11 by [ADR-0047](0047-every-key-runs-a-named-command.md):** parity is per key now: every key runs a named command, typed in `Alt+M`. **Amended 2026-11-11 by [ADR-0048](0048-the-palette-ranks-names-keys-then-loose.md):** the palette ranks in bands. **Amended 2026-11-11 by [ADR-0049](0049-ijkl-default-keys.md):** `Alt+N` no longer closes the minibuffer; Esc and `no` do; the palette is `Alt+B`, the finder `Alt+F`, and a popup's highlight moves with `Alt+I`/`Alt+K` (first `Alt+W`/`Alt+S`) or the arrows. **Amended 2026-11-12 by [ADR-0053](0053-search.md):** search is `Alt+Q`, not the `/` trigger §2 suggests (`Alt+/` comments, ADR-0052), the match selected as the query is typed; `Alt+Shift+Q` searches the project into the output pane. **Amended** 2026-10-17: the file finder
  is built (`Alt+O`, `Alt+F` since ADR-0049). Tabs and splits built 2026-10-17 by
  [ADR-0038](0038-split-panes-and-tabs.md). **Amended 2026-12-13 by
  [ADR-0023](0023-theming-and-extension-loading.md)'s amendment of that day:** the input row and the popup
  over it are on the theme's `panel`, as the file tree is, and the highlighted row on its `picked`, not on
  the active-line tint.
- **Date:** 2026-06-08
- **Relates to:** [ADR-0027](0027-grid-command-addressing.md) (grid commands — the minibuffer's
  marquee mode), [ADR-0019](0019-file-lifecycle-and-operation-tools.md) (multi-buffer / `max_children`),
  [ADR-0009](0009-three-tier-extension-model.md) (extension / panel tiers), [ADR-0026](0026-terminal-input-model.md)
  (keymap — `Alt+M`, `Alt+WASD`), [ADR-0014](0014-editor-state-and-dispatch-ownership.md) (Session owns the
  `:minibuffer` / `:layout` placeholders), [ADR-0002](0002-commands-as-values.md) / [ADR-0003](0003-one-shared-path.md)
  (commands-as-values, the one shared path)

## Context

geex renders a **single full-screen buffer view** today: `Geex.Loop` composes the chrome we built
incrementally — a left-inset line-number gutter, the text area, a right-inset vertical scroll bar, and
two reserved bottom rows (a horizontal scroll bar + the status line). That was built ad hoc, but a
pattern emerged: **the frame is composed of regions reserved from its edges**, and the buffer renders
into what's left. That implicit model now wants a name, because the next features all add regions.

The open shell questions: **where does the user type commands** (`copy x5 y7`, [ADR-0027](0027-grid-command-addressing.md);
also search, ex-style commands)? **How many files open** — 4, more, unbounded? **Tabs** for open files?
A **menu bar** (File/Edit/Selection)? A **file tree**? `Geex.Session` already reserves two placeholders
for this future — `:minibuffer` (`%{mode, input, cursor}`) and `:layout` ("meaningful in v0.3 when panes
split"). And geex is LLM-native on **one shared command path** ([ADR-0003](0003-one-shared-path.md)): the
human's command surface should reach the *same* path an agent does.

## Decision

**1. The model & vocabulary — and regions are reservations.** Pin the terms: a **buffer** is a file's
content + history (`Geex.Buffer`); a **view** is a cursor/scroll/selection onto one buffer (`Geex.View`);
a **pane** is a frame *region* showing one view; a **tab** is a per-pane affordance to switch *which
buffer* a pane shows; the **frame** is the whole terminal. The frame is composed of **regions reserved
from its edges** — gutter = left inset, vertical bar = right inset, status + horizontal bar = bottom
rows, the minibuffer = a bottom row when active, panes = sub-rectangles of the remainder. Formalize the
"viewport-region math" already built into a small layout notion the loop carves; every new piece of
chrome is *additive* on it.

**2. The minibuffer is the next build, and it is the command surface.** A bottom-of-frame input line
that shares the status row (the status reverts when it closes). It is **modal**: grid commands
([ADR-0027](0027-grid-command-addressing.md)), incremental **search**, a **command palette**, and a
**fuzzy file/buffer finder**. Opened by **`Alt+M`** (primary) plus mode triggers (e.g. `/` for search, the
grid trigger). It is the human's door onto the **one shared path**: a `copy x5 y7` typed here becomes the
same `%Command{}` an agent emits over MCP/ACP ([ADR-0002](0002-commands-as-values.md) /
[ADR-0003](0003-one-shared-path.md)), and the palette and finder are just *command/target pickers* — free
because commands are values.

**3. No menu bar — a command palette instead.** Reject a File/Edit/Selection menu bar: it is
mouse-centric GUI convention (no serious TUI editor ships one) and redundant with the command surface.
Discoverability comes from the **command palette** — a minibuffer mode that fuzzy-lists and dispatches the
registered commands — keyboard-native and almost free given commands-as-values.

**4. File navigation: no small cap — navigate, don't limit.** Open as many buffers as you like; they are
cheap BEAM processes. The `max_children: 1024` of [ADR-0019](0019-file-lifecycle-and-operation-tools.md)
is a *safety ceiling*, **not** a UX number (and **not** 4). Scale by a **fuzzy switcher** over open
buffers + workspace files — not a hard limit, and not (initially) tabs.

**5. Tabs and the file tree are pane-level, deferred behind the pane system.** A tab switches a pane's
buffer; a file tree is a sidebar **panel**. Both need the **pane / layout system** (`Session`'s `:layout`
placeholder — the ~v0.3 milestone); until panes exist they have nowhere to live, and the fuzzy finder
covers the need. When they land: **tabs** as an *optional* per-pane affordance (the finder stays primary
when many files are open, e.g. agent-opened); the **file tree** as a **built-in panel** that the
extension/panel API may later also expose ([ADR-0009](0009-three-tier-extension-model.md)) — **not** an
extension *before* that panel API is mature (that would be backwards).

**6. The status bar is composable segments.** Left / center / right segment groups so features slot in
without redesign: filetype, encoding + line-ending (`LF`/`CRLF`), an LSP diagnostics count (when pharos
lands), search-match / selection-size counts, and a distinctly LLM-native **provenance / "agent editing"
indicator** — the one shared path made visible.

## Consequences

- **A coherent shell roadmap:** minibuffer **next** (unlocks the [ADR-0027](0027-grid-command-addressing.md)
  differentiator *and* the palette *and* the finder — i.e. it answers command-entry, file-navigation, and
  command-discovery at once), then the **pane/layout system** (unlocks file tree, tabs, splits), with
  **status segments** incremental as capabilities arrive.
- The region-composition we built ad hoc gets a name; the minibuffer and panes are additive on it.
- The human command surface and the agent command surface **converge on one path** — distinctive to geex,
  and the reason the minibuffer is high-leverage rather than just chrome.
- **Costs:** the pane/layout system is real deferred work; the minibuffer needs its modes plus the
  command-palette and finder indices.
- **Keymap:** **`Alt+M`** opens the minibuffer; movement is *also* bound to **`Alt+WASD`** as an
  arrow-key alternative (arrows aren't on every keyboard) — both per [ADR-0026](0026-terminal-input-model.md)
  (Alt is the secondary namespace; on tiling WMs Alt is often the mod key, so these stay remappable).

## Amendment (2026-06-08): the exit convention & keybinding↔typed-command parity

**1. Closing the minibuffer: `Esc`, `Alt+N`, and the typed `no`.** Three ways to back out,
all reaching `close/1`: `Esc` (conventional), `Alt+N` (the no/op chord, ADR-0026), and
**typing `no` + Enter** — the *typed twin* of `Alt+N`, same no/op mnemonic, for a user
whose hands are already on the keys. (`no` is reserved as a minibuffer cancel verb; it is
not a buffer-name or coordinate, so there's no clash.) Submitting any unrecognized empty
intent is a no-op close, not an error.

**2. The parity principle — capability parity, not literal per-key twins.** Every
*capability* reachable from the keyboard should also be reachable as a typed command on the
one shared path (§2), so a human and an agent drive the same verbs. But "twin" is at the
**capability** level, not a literal "every chord ⇒ a same-named command": the canonical
*typed* form of a capability may differ from its chord. The parity map (2026-06-08) shows
where this stands:

- **Edits already have parity** — typing / Enter / Tab / Backspace resolve to
  `insert`/`delete`/`replace`, the exact `%Command{}`s an agent emits (`keymap.ex`); the
  pair differs only in `Meta` provenance (`human` vs `llm`). This is the model to extend.
- **Motion's typed form is *addressing*, not "move-left".** Arrow / `Alt+WASD` / word /
  line-start-end chords are interactive *relative* motion; their typed twin is the
  **grid/`goto` absolute coordinate** ([ADR-0027](0027-grid-command-addressing.md)) and the
  `line N` view-action — you don't type "move left one", you type where to go. So parity
  here means "a typed way to position the cursor exists," satisfied by grid + `line`, not a
  literal twin per motion chord.
- **Gaps to close (the parity backlog):** **quit** has no typed verb (chords call
  `System.stop` directly — add a `quit`/`exit` command); the six **operation tools**
  (`save`/`open`/`close`/…) have no chords yet (`save` is already slated for **Ctrl-O** in
  [ADR-0026](0026-terminal-input-model.md) §1 — just unbuilt); and **go-to-line** is still a
  hardcoded hack in `loop.ex` rather than a registered view-action (see §4).

**3. Palette & highlight modes — the new minibuffer modes and their twins.** The palette
(§3) is opened by **`Alt+P`** *or* by typing **`palette`** / **`catalog`** at the `Alt+M`
prompt — the same widget in browse mode over the command catalog (the `tools/list` union),
not a new component. **Highlight mode** is entered by **`Alt+H`** or the typed
**`highlight`** / **`select`**, and exited the same way every mode is — `Esc` / `Alt+N` /
`no`. The **grid-line overlay** (the ADR-0027-amendment column-following aid) is a toggle
with both a chord and a typed twin (e.g. `grid`/`lines`), contextual to grid-command
composition. **`undo`/`redo`** are history-navigation verbs (not recorded `%Command{}`s) on
the keys **`Alt+Z`** / **`Alt+Shift+Z`** (`Alt+B` is **select-all**) — `Alt+Shift+letter` is
byte-distinct from `Alt+letter` (ESC `Z` vs ESC `z`), so it is deliverable on legacy
terminals, unlike `Ctrl+Shift+letter` (see [notes.md](../notes.md) "Editing & selection bindings").

**4. The view-action tool category — the mechanism for all of the above.** The typed twins
for motion/scroll/select/undo/`line N` need a home: a **fourth tool category** — *view
actions* — registered with field-specs like the operation tools, so they render into
`tools/list` (discoverable in the palette, callable by an agent) **without** being recorded
edits. Building it is what turns the `line N` hack into a real `line` command and gives the
palette its non-edit entries. This is a roadmap item ([roadmap.md](../roadmap.md), the
command-surface track), gated on the catalog/palette build; the parity backlog in §2 is
discharged as each verb lands in this category.

## Amendment (2026-06-09): the minibuffer's rendered surface

Driving grid mode surfaced three small legibility calls about how the minibuffer *looks*,
settled here so the convention is fixed before search/palette/finder modes inherit it:

- **A per-mode prompt that names the mode.** **`geex:`** for `:command` (the editor's own name as the
  default-mode label), **`grid:`** for `:grid` — the prompt *is* the mode indicator, so the
  user always sees which language the line parses in. Search/palette/finder follow the same shape
  (`/`, `palette:`, etc.). The prompt is never part of the typed `value`, so it never reaches a
  parser.
- **The input row is painted on the active-line background, not the theme bg.** The minibuffer
  reuses `palette.active_line_bg` — the exact tint the cursor's row gets — so the field reads as a
  *focused surface* (where your attention now is) while staying clearly distinct from the
  reverse-video **status bar** it replaces. Three visually separable states on one row: idle status
  (reverse-video), active input (active-line tint), text (plain bg).
- **The ruler labels tens columns with the tens digit** ([ADR-0027](0027-grid-command-addressing.md)
  amendment) so a two-digit `x` is read at a glance, not counted off anonymous `0`-marks.

These are rendering conventions, not new structure — `draw_minibuffer/2` and `Minibuffer.prompt/1`
in `lib/geex/loop.ex` / `lib/geex/minibuffer.ex`.

## Amendment (2026-06-09): the command palette — built (decision "A")

The palette (§3) shipped — the first **discovery** surface, and the seam the verb tables will
eventually re-base on. Scope **A** of the build choice: a human-side catalog that dispatches the
existing action vocabulary, *not* a full migration of every verb into agent-visible tools (that
folds into the grid-agent-parity work next).

- **`Geex.Fuzzy`** — a pure subsequence matcher (`score/2`): a single greedy O(n) walk where a
  contiguous run compounds and a word-boundary match earns a bonus, so prefixes float over
  scattered acronyms (`sa` → `save` above `select all`). Content-only, so the file finder reuses it.
- **`Geex.Command.Catalog`** (+ `Catalog.Entry`) — the one structured list the palette browses:
  each entry is `{name, description, invoke}` where `invoke` is `{:action, atom}` (dispatched
  through the loop's shared `apply_action/4`) or `{:typed, prefix}` (hand off to `:command` mode
  pre-filled). v1 lists the clipboard / history / selection verbs + `save` / `quit` / `line` — the
  vocabulary that was implicit in the hardcoded `Geex.Loop.Verbs` table, now a browsable value.
  `search/1` bands name matches above description-only matches so typing `clip` still finds
  `copy`/`cut`/`paste` (by description) but never above a literal name hit.
- **`:palette` minibuffer mode** — `Alt+P` opens it; the `input` is the fuzzy filter, `sel` the
  highlighted candidate (reset to the top match on every edit). A **candidate popup** renders over
  the rows just above the input (paint-over, no reflow), top-to-bottom best-first, the highlighted
  row wearing the active-line tint (so eye and Enter agree). `Alt+W`/`Alt+S` (the editor's own
  up/down — *not* Ctrl-N/P; the Alt modifier is what separates "move" from "type into the filter")
  and the arrow alias move the highlight, wrapping at the ends; `Enter` runs the highlighted command
  (zero-arg → dispatch; arg-taker → pre-filled hand-off); `Esc`/`Alt+N` close.
- **Deferred (unchanged direction):** the path-operations (`open`/`close`/`create`/…) wait on the
  **fuzzy finder** to supply a path; the raw edit primitives stay agent-only (you *type* to edit);
  and exposing the *non-coordinate* action-verbs (`undo`/`paste`/…) as agent-visible MCP tools — so
  `tools/list` and the palette read one fully-unified catalog and `Verbs` resolves against it — is a
  follow-up. (The grid-agent-parity chunk that came next built the *coordinate* tools `goto`/`copy` —
  ADR-0027 amendment 2026-06-10 — and the `:coord` type they share, but not this verb unification.)

Live-verified via tmux (open → filter → `Alt+W/S` navigate → `Enter` on both an `{:action}` and a
`{:typed}` hand-off → `Alt+N` close). `lib/geex/fuzzy.ex`, `lib/geex/command/catalog.ex`,
`lib/geex/minibuffer.ex`, `lib/geex/loop.ex` (`draw_palette/2`, `move_palette/2`, `dispatch_palette/2`).

## Amendment (2026-10-17): the file finder — built (`Alt+O`)

The fuzzy finder §2 promised, for files (the maintainer's list, step 2 of roadmap item 10;
[ADR-0037](0037-pane-and-file-keys.md) put it on `Alt+O`).

- **A `:files` minibuffer mode** (`open:`) with the palette's popup and keys: typing filters,
  `Alt+W`/`Alt+S` or the arrows move, Enter opens the highlighted file into the editor (which
  takes the keys), `Esc`/`Alt+N` close. A row shows the file name, then its directory. The typed
  twins are `open` with no path and `find`; the palette's `open` entry runs the finder. `open PATH`
  still opens a path directly.
- **The files are the tree's own list** (`Geex.Tree.list/1`), read again in the background each
  time the finder opens, so new files show up: `git ls-files` inside a repository, and outside one
  the tree's walk, which skips dot-directories and has no cap (the maintainer chose no cap for the
  tree on 2026-10-16, and the finder shares its list). Until the read lands, the popup says
  "reading the files…". With no root at all (geex started on nothing), `Alt+O` falls back to the
  minibuffer with `open ` typed.
- **Ranking** (`Geex.Finder`): a query is a subsequence of the path (`Geex.Fuzzy`). A match
  within the file name ranks above any match spread across directories; ties go to the shorter
  path, then alphabetical order. A blank query lists the files in order.
- **Off the key loop** ([ADR-0035](0035-the-loop-never-waits.md)): each change to the query
  starts a search in a monitored process and kills the previous one; only the newest answer
  counts. The list is kept packed, one binary with a path per line, which processes share rather
  than copy, and a search scores it in byte ranges in parallel. Measured with a million paths
  (49 MB): 0.2–0.3 s a query on 8 schedulers; handing the list to a search costs about 1 µs.
  Until a search answers, the popup keeps the last results. Enter pressed before it answers (or
  before the files are read) waits and opens the top match when the answer comes.
- **The `Completion` abstraction stays deferred.** The palette, the buffer picker and the finder
  each compute their own rows; one abstraction waits for path tab-completion, its next consumer.


## Amendment (2026-11-09, recorded 2026-11-10): the catalog's usage and aliases, for `Alt+Y`'s Commands tab

Roadmap item 18.6 (with [ADR-0040](0040-bare-geex-and-the-catalog.md)'s 2026-11-09 amendment)
made the settings view list every typed command from `Geex.Command.Catalog`, which changed the
catalog itself:
- `Catalog.Entry` gains `usage` (how a command taking an argument is typed: `new PATH`,
  `rename [PATH]`, `line N`; `nil` when the name is all) and `aliases` (the other names the
  minibuffer takes: `exit`, `mv`, `find`, `select`, `highlight all`, `N`). `Catalog.typed/1`
  joins them for display.
- The catalog gains the typed commands it lacked: `no` (clear the selection), `!!` (the last
  shell command again, typed) and `tab N` (typed).
- `Catalog.search/1` ranks a match on any alias as a name match, so the palette finds `quit` from
  `exit`.
- A test reads the minibuffer parser's own source (`Geex.Loop.Verbs`' `do_parse` and `path_verb`
  heads and `when verb in` lists, plus `!!`, `!`, `|`) and fails on any word that is neither a
  command's name nor an alias. Command mode only: grid mode's verbs aren't commands.
The typed parser still resolves its own clauses (this ADR's "decision A" stands); the catalog is
now held to them by that test.

## Amendment (2026-11-11): every key runs a named command ([ADR-0047](0047-every-key-runs-a-named-command.md))

The 2026-06-08 amendment's §2 chose parity at the capability level: motion's typed form was
addressing (`line N`, grid), since "you don't type 'move left one'". The maintainer's word,
2026-11-11: every key gets a named command you can type, so that keys can be remapped. The
reason for a name is now the binding; typing it is a side benefit. ADR-0047 has the decision:
`up`, `word back`, `line start`, `resize left`, `command line`, `palette`, `grid`, `settings`,
`pane next`, `stop`, and the editor's own keys (`newline`, `indent`, `delete back` …) join the
catalog; a typed one does what its key does in the editor, on the file you were last in
(ADR-0047 §6). Addressing stays the way to go
somewhere by number.

`palette` (and `catalog`, §3's other name for it) can now be typed, as §3 said; the parser hadn't
taken them. `grid` opens grid mode; §3's overlay toggle (`grid`/`lines`) was never built. The catalog's descriptions no longer name keys: the palette and the
Commands tab show each command's keys from the bindings (`Geex.Loop.Bindings`).

## Amendment (2026-11-11): the palette ranks in bands ([ADR-0048](0048-the-palette-ranks-names-keys-then-loose.md))

§3's palette "fuzzy-lists" the commands. It now lists them in three bands: a command whose name
matches well (each word of the query starts a word of the name, in order), then the commands of
the key the query names (`enter`, `alt+k`), then every other match, as before. `Geex.Fuzzy` is
unchanged and orders within a band. The names line up at the longest one listed, as the buffer
and file lists already did.

## Amendment (2026-11-11): `Alt+N` leaves the exit convention ([ADR-0049](0049-ijkl-default-keys.md))

§1's three ways out are two: Esc and the typed `no`. `Alt+N` is no longer bound to `no`; the key
is kept for find's next match. A remapped chord bound to `no` still closes the command line.

## See

[ADR-0027](0027-grid-command-addressing.md) (the grid commands the minibuffer hosts),
[ADR-0019](0019-file-lifecycle-and-operation-tools.md) (multi-buffer + the `max_children` ceiling),
[ADR-0009](0009-three-tier-extension-model.md) (the panel/extension tiers a file tree would use),
[ADR-0026](0026-terminal-input-model.md) (`Alt+M` / `Alt+WASD`), [ADR-0014](0014-editor-state-and-dispatch-ownership.md)
(`Session` `:minibuffer` / `:layout`), [ADR-0002](0002-commands-as-values.md) / [ADR-0003](0003-one-shared-path.md)
(why the palette/finder/grid all reduce to dispatching one kind of value), `lib/geex/session.ex`,
`lib/geex/loop.ex` (where the regions are composed today).
