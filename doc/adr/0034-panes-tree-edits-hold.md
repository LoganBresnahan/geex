# ADR-0034: Panes, the file tree, the edits pane, and holding open buffers

- **Status:** Accepted 2026-10-15 (open decisions A, F–K taken as recommended). **Amended**
  2026-11-22: dot folders and symlinks in the tree (BUG-24, BUG-25). **Built**
  2026-10-15: the hold (1), more than one buffer (2), the edits pane with the layout and `Alt+O`
  (3), the file tree (4), "edited by you" (5). **Amended** 2026-10-16: the tree has no cap, and
  is read in a process of its own. **Keys amended** 2026-10-17 by
  [ADR-0037](0037-pane-and-file-keys.md): `Alt+P` is the next pane, `Alt+L` the edits pane,
  `Alt+J` fast-forward, `Alt+O` opens a file. **Splits and tabs** (deferred here) built
  2026-10-17 by [ADR-0038](0038-split-panes-and-tabs.md). **Amended** 2026-10-18: the tree
  follows files coming and going (`Geex.Tree.Watcher`), and reconcile's watch isn't recursive.
  Rewritten the same day after the maintainer's redirect: the first draft's follow pane is dropped.
  **Amended** 2026-10-18 again: the edits list is kept across restarts (`edits.jsonl`).
  **Amended** 2026-10-19: the tree's file operations (empty directories made here show; what an
  operation made is highlighted; edits rows keep a renamed file's old path). **Amended**
  2026-12-11, three times: the file watches (BUG-30; BUG-34, and what it left), and the first of
  them again 2026-12-12 (BUG-57). **Amended** 2026-12-13 by
  [ADR-0060](0060-what-git-says-in-the-tree.md): the tree's watcher also watches git's folder and
  tells of a file's edits, for the tree to show what changed; and it knows macOS's names for a file
  deleted or renamed (BUG-71), and has the tree read when only git's list changed (BUG-83). **Amended** 2026-12-13:
  a watch keeps itself up, whatever happens to its folder (BUG-75, BUG-76, BUG-77, BUG-81, BUG-82).
  **Amended** 2026-12-29: closing a file with unsaved edits asks, and a yes discards them (BUG-95).
- **Date:** 2026-10-15
- **Relates to:** [ADR-0028](0028-editor-shell-and-minibuffer.md) (the shell; it deferred tabs and
  the file tree "behind the pane system"), [ADR-0014](0014-editor-state-and-dispatch-ownership.md)
  (the cursor is view-local), [ADR-0017](0017-reconcile-file-watch.md) (reconcile; this replaces
  "adopt on every disk event" for open buffers), [ADR-0032](0032-listener-first-agent-integration.md)
  (the intake and payload; this replaces step b's "disk wins" merge),
  [ADR-0033](0033-durable-ledger.md) (the spool and its chain rule, reused for held buffers),
  [ADR-0026](0026-terminal-input-model.md) (keys)

## Context

The maintainer wants three things in geex (decided in the coordinator session):

- **A file tree**, plain: names only, no who/when column.
- **An edits pane**: a list of edits (file · who · when). Selecting a row opens that file.
- **Open buffers hold.** When an open file changes on disk, the buffer does not change: "changes
  don't magically appear". geex marks the buffer as behind, the edits pane shows a "disk is newer"
  row, and selecting it fast-forwards the buffer to disk. This applies to a clean buffer too.

And a principle: "preferably all of that can be determined by git … we just display what git says."

The first draft of this ADR proposed **follow** (the agent's file opening in a side pane as it is
written). The maintainer replaced it with the above; it is dropped, together with rebuilding a
file's before text from the tool's `structuredPatch` and the creates rule that came with it.

What exists today:

- **One buffer on screen.** `Geex.Loop` renders the active buffer full-screen. `Geex.Session` holds
  one `Geex.View` and an unused `layout`. There is no open/switch verb.
- **Reconcile adopts every disk change at once** (`Geex.Reconcile.reconcile/2`): a clean buffer takes
  the disk text; a dirty one is three-way merged by `Geex.Edit.Merge` (base = `synced`, ours = the
  buffer, theirs = disk), where an overlapping hunk of yours takes the disk version (one undo away)
  and you get a notice.
- **The payload POSTs every `Write` / `Edit` / `NotebookEdit` to every running geex.** A geex without
  the file open answers `not_open`. The payload counts only `attested`, `pending` and `ignored` as
  taken; if nobody took it, it appends it to the file's spool (ADR-0033 F).
- **No mouse.** `Geex.Input.Parser` drops mouse reports. (The mouse came later:
  [ADR-0039](0039-mouse.md).)

Holding creates a danger: `Ctrl-O` on a buffer that hasn't taken a disk change would write over the
agent's change. So saving a buffer that is behind must merge first, and that ships together with
the hold.

## Decision

### 1. Open buffers hold; fast-forward on demand

- **Behind.** A buffer is behind when the file on disk differs from its `synced` text (what it last
  loaded, saved or took in from disk). The watcher still reads each settled change. Instead of
  reconciling, it marks the buffer behind, or clears the mark when the disk matches `synced` again
  (an agent undoing its own change, a `git checkout` back). The text, cursor and history don't move.
  *Amended 2026-12-12 (BUG-62):* it looks at a file once as it begins to watch it too, since nothing
  tells of a change between the buffer's read of it and then.
- **Shown** on the status line ("behind disk") and as a "disk is newer" row in the edits pane (§6).
- **Fast-forward** (`Alt+L`, the verb `fast-forward`, or Enter on that row) reads the disk now and runs
  the reconcile core once, from `synced` to disk. A clean buffer takes the disk text, and a dirty one
  is merged (§2). It is one group; `Alt+Z` undoes it.
- **Credit: a held buffer treats agent writes the way ADR-0033 F treats a closed file.**
  - An attestation that matches no recorded group is **held**: kept in the buffer (at most 256) and
    answered `held`.
  - The payload counts `held` as not taken, so it also spools the attestation, and the payload needs
    no change. The payload spools only for a file with a ledger, so a crash while holding still
    credits the write on reopen only when the ledger is on (it is by default).
  - Duplicates and races are harmless. The chain rule links an entry only when its `before` is the
    current link, so a write that is both held and spooled can't link twice. A payload append that
    lands just after a fast-forward clears the spool leaves one stale line, which can't link because
    `synced` has moved past its `before`. A test pins each case.
  - Fast-forward credits its group by the spool's chain rule, over the held entries and the spool:
    one write, or a chain all from one session, credits that session; anything else stays
    `:external`. It then clears both.
  - An attestation arriving after the fast-forward still upgrades the newest group by exact match, as
    today.
  - The pending table and its 10 s expiry go away, since under the hold nothing reconciles within
    10 s.
- **The cost:** two sessions writing the same open file between two fast-forwards land as one
  `:external` group, where today each write is its own credited group. Per-write groups would need
  each intermediate text. The watcher does read them, so keeping them (bounded) is a later option.
- **Opening a file is unchanged**: it shows the disk (ADR-0033 restore, plus a gap if the file
  changed). Opening a file means you asked to see it.

### 2. The merge is `git merge-file`

- When a fast-forward (or a save, §3) meets a dirty buffer, geex runs
  `git merge-file -p -L buffer -L base -L disk <ours> <base> <theirs>`, with base = `synced`,
  ours = the buffer, theirs = disk. The three inputs go in a private `0700` temp directory, removed
  afterwards. It works outside any repository.
- **Exit 0, a clean merge:** the merged text enters as hunk commands (`LineDiff`, buffer → merged)
  through the shared path, as one group. Your unsaved changes stay unsaved.
- **Exit N > 0, N conflicts:** the merged text, with git's `<<<<<<< buffer` / `=======` /
  `>>>>>>> disk` blocks, enters the same way. A notice says "N conflicts: resolve the marked blocks,
  then save". Nothing of yours is replaced unseen.
- **Checked here** (git 2.43): a clean merge exits 0; one overlapping hunk exits 1 with the labelled
  block; a file with a NUL byte exits 255. `merge.conflictStyle` (even `zdiff3`) doesn't change
  `merge-file`'s output, so the markers §3 looks for are stable.
- **Line endings:** if one side is CRLF and the other LF, git conflicts the whole file, giving one
  block. That is what git says. It is rare, because Claude Code keeps a CRLF file's line endings.
- **This replaces ADR-0032 step b's "disk wins, you're told"** for open buffers. `Geex.Edit.Merge`
  stays: per-agent revert uses it to refuse on overlap (ADR-0033 §7), and it is the fallback.
- **Without git**, or on a git error (a binary file), geex uses its own merge and logs a warning: an
  overlapping hunk takes the disk version, one undo away.
- **Purity:** the merge runs in reconcile, outside the pure core. Only the commands it produces are
  recorded, so replay stays deterministic (invariant 3).

### 3. Saving a buffer that is behind (ships with §1)

- `Ctrl-O` reads the disk first. If it differs from `synced`, the save fast-forwards first, whether or
  not the watcher has noticed the change yet.
- **A clean merge** writes the merged text. **Conflicts** don't write: the markers are in the buffer,
  you resolve them, and you save again.
- **Leftover markers:** `Ctrl-O` refuses while the buffer still holds a `<<<<<<< buffer` …
  `>>>>>>> disk` block, and names its line. A second `Ctrl-O` in a row saves anyway, because a file
  can legitimately contain those lines.
- A write landing between the read and the write is still overwritten. The window is milliseconds,
  as in any editor.

### 4. Panes

```
┌ files ──────────┐┌ lib/geex/buffer.ex ───────────── behind disk ┐
│ ▾ lib           ││ ▌ 41 def attest(pid, a) do                   │
│   ▾ geex        ││ ▌ 42   GenServer.call(pid, {:attest, a})     │
│     buffer.ex   ││   43 end                                     │
│     ledger.ex   │└──────────────────────────────────────────────┘
│ ▸ test          │┌ edits ───────────────────────────────────────┐
│   mix.exs       ││ ▸ buffer.ex  disk is newer             17:21 │
│   README.md     ││   buffer.ex  claude-code/7ccbf3d1      17:21 │
│                 ││   ledger.ex  claude-code/7ccbf3d1      17:19 │
│                 ││   README.md  you                       17:18 │
└─────────────────┘└──────────────────────────────────────────────┘
 buffer.ex  behind disk (Alt+L)                                41:3
```

- **A fixed shape, not a general split tree yet:** the file tree on the left, the editor on the right,
  and the edits pane under the editor. A pure `Geex.Layout` maps the terminal size, and which panels
  are shown, to `Geex.Rect`s.
- **`Geex.Session` holds the panels, which ones are shown, and the focus.** The editor pane is today's
  View, and its buffer is `Session.active_buffer/0`, so the frozen MCP surface and every existing verb
  keep meaning "the buffer you're in". With both panels hidden, the screen is exactly today's.
- **Shown at start when there's room** (the tree from 100 columns, the edits pane from 20 rows);
  `tree` and `edits` toggle them.
- **Rendering:** each pane draws in its rectangle with a title on its top border. There is one status
  line for the editor. Only the editor shows the hardware cursor; a focused panel shows a selection
  bar.
- **More than one buffer:** `open PATH` (or Enter in the tree or the edits pane) shows a file in the
  editor pane, opening it if needed. `buffers` picks an open buffer through the palette's picker.
  `close` closes the current buffer and refuses a dirty one. `Geex.run/1` accepts several paths,
  or a directory, which opens the tree rooted there over an empty scratch buffer.

### 5. The file tree

- **The root comes from the path you give geex:** `git -C <dir> rev-parse --show-toplevel`, where
  `<dir>` is the directory you named or the first file's directory; outside a repository, `<dir>`
  itself. With no path, the tree is hidden. The working directory doesn't work as a root, because
  geex runs through mix from its own checkout. *2026-12-13 (BUG-78):* a repository can't name another
  folder for it ([ADR-0060](0060-what-git-says-in-the-tree.md) §1).
- **The list comes from git:** inside a work tree,
  `git ls-files --cached --others --exclude-standard -z` (tracked files, plus untracked ones that
  aren't ignored). Outside a repository, it is a directory walk that skips dot-directories. (Capped
  at 10,000 entries until the 2026-10-16 amendment below: now no cap.)
- **Plain:** names only. Directories start collapsed. Enter toggles a directory or opens a file.
- **Re-read** whenever the tree is shown or takes focus. There is no directory watcher. (Until
  the 2026-10-18 amendment below: now it follows files coming and going by itself.)

### 6. The edits pane

- **`Geex.Edits`** keeps a bounded in-memory list (500 rows) and broadcasts each change to
  subscribers. It is not persisted, because the ledgers are the durable record. (Amended
  2026-10-18: it is, in `edits.jsonl`; see the amendment below.)
- **A row** is file · who · when, newest first. "Who" is `claude-code/7ccbf3d1` (the status-line
  author's form), `you`, or `outside`.
- **Sources:**
  - attestations that reach the intake for files under the tree's root, open or not. The time is when
    geex got it, which is right after the write;
  - your saves;
  - disk changes to open files, keyed by the disk hash. A change an attestation explains is that
    agent's row. One nothing explains shows `outside`, and becomes the agent's row if the attestation
    arrives later;
  - one **disk is newer** row per buffer that is behind, pinned at the top until it fast-forwards.
- **Enter** opens the row's file in the editor, at the write's first changed line when its group is in
  the history. On a "disk is newer" row it opens the file and fast-forwards it.
- **What git says:** git can tell what changed since a commit, but not who changed it while it is
  uncommitted, so "who" comes from attestations. Where git does answer, geex asks git: the tree's file
  list, the merge, and later a diff view (`git diff --no-index` buffer vs disk, or against `HEAD`).

### 7. Keys and verbs (typed twins, ADR-0028 parity)

- **`Alt+O`** moves to the next pane. It is the lowercase chord: `Alt+Shift+O` sends `ESC O`, which is
  an SS3 prefix.
- **`Alt+L`** fast-forwards the current buffer.
- **In a panel:** the arrows move, Enter acts, and Esc returns to the editor.
- **Verbs:** `fast-forward`, `tree`, `edits`, `open PATH`, `buffers`, `close`.
- **Mouse:** Enter for now. Clicking a row (SGR 1006 mouse reports) is a follow-up.

### 8. Writes you edited in the permission prompt (optional)

- Claude Code's responses carry `userModified`: true when you edited the agent's proposed change
  before accepting it. The payload passes it as an optional `user_modified`, the actor records it,
  and the edits row and the status line say "edited by you".

### Out of scope for this ADR

- **Follow**, rebuilding the before text from `structuredPatch`, and attesting creates with
  `before = sha256("")`. All are dropped; ADR-0032's creates rule stays.
- **A shell write** (`sed`, a script) to a file geex doesn't have open makes no row: the hook has no
  content to attest, and nothing watches that file. A recursive watcher would come later.
- **A deleted file** leaves its buffer as it is, not behind, as today.
- A diff view, splitting the editor, resizing panes by hand, tabs, the mouse, and rebuilding the edits
  list from ledgers.
- Per-write groups across sessions while a buffer is held (§1).

### Built: step 1, the hold (2026-10-15)

- `Geex.Buffer.disk_changed/2` marks a buffer behind (`snapshot.behind`, `{:geex_buffer_behind, …}`);
  the watcher calls it instead of reconciling. `Geex.Reconcile.fast_forward/1` and `save/2` run the
  reconcile core; `Buffer.save/1` refuses with `{:error, :behind}` when the disk differs from `synced`,
  read at the write.
- `Geex.Edit.GitMerge` runs `git merge-file` under `sh` so git's stderr never reaches the terminal, and
  `unresolved/1` finds a block that is left. The fallback is `Geex.Edit.Merge` (an `:git_executable` app
  env seam lets a test see it).
- Held attestations replace the pending table. The credit is `Spool.chain` over the spool's lines, then
  the held list.
- **As built, beyond the text above:**
  - the frozen MCP `save_file` goes through `Buffer.save/1`, so on a buffer that is behind it now
    returns the `:behind` error instead of overwriting; it does not merge (no MCP change beyond that);
  - in a conflicting merge, the marker lines carry the group's credit (the `▌` mark), since the whole
    group is credited;
  - a buffer opened and never edited has no ledger entries, so a crash while holding reopens it fresh,
    as ADR-0033 does for any file it never recorded (the payload doesn't spool for it either).

### Built: step 2, more than one buffer (2026-10-15)

- **Re-sequenced:** step 2 shipped the buffers only. `Geex.Layout`, the panes and `Alt+O` move to
  step 3 with the edits pane: with one pane on screen they would have nothing to switch to (the
  named-consumer rule).
- `open PATH` (verb and palette): a relative path is resolved from the **current file's
  directory**, since the working directory is geex's own checkout. (Since 2026-10-19 it is from
  the project root: [ADR-0037](0037-pane-and-file-keys.md)'s amendment.) A directory is refused
  with a notice. The path keeps its case (the verb parser lowercases everything else).
- `buffers`: the palette's popup over the open buffers, most recent first, with the **previous**
  one highlighted, so `buffers` + Enter goes back. It is fuzzy-filtered by name and path.
- `close`: refuses a buffer with unsaved edits, then shows the previous buffer, or a new empty
  scratch buffer when none is left (`Geex.Session.close_active/0`). The frozen MCP `close_file`
  is unchanged.
- **Each buffer keeps its own cursor** (`Geex.Session`) **and scroll** (`Geex.Loop`) across
  switches. `Geex.run/1` takes a list of paths (the first shown) or a directory (a scratch
  buffer). The scratch buffer is now supervised (`BufferSupervisor.start_scratch/0`).
- **Found while dogfooding:** a typed verb's submit closed the minibuffer *after* running the
  action, so `buffers` opened its picker and closed it at once. Submits now close first.

### Built: step 3, the edits pane (2026-10-15)

- `Geex.Edits` (always on, in memory, 500 rows) gets attestations from the intake
  (`Geex.Attest.submit/1`, open file or not), disk changes from the watcher (when a buffer goes
  behind) and your saves (`Ctrl-O`). A change and its attestation are one row, joined by
  `{path, sha256}` in either order.
- `Geex.Layout` (pure) puts the edits pane in a band under the editor: a title row and up to 8
  rows. It is shown at start from 20 rows and dropped below 12. The editor renders as if the
  terminal ended at its own rectangle, so the frame code is unchanged. The "disk is newer" rows
  come from the buffers' cheap status (`Geex.Buffer.status/1`) at each repaint, not from storage.
- **The root** (`Geex.Session.set_start/1`, from the first path given to `Geex.run/1`) filters
  the pane to files under the git top level. It also fixes a step-2 bug the coordinator found:
  a relative `open` from a pathless buffer resolved against geex's own checkout. It now uses the
  directory geex was started in. Buffer-picker rows show paths relative to the root.
- `Alt+O` moves into the pane (highlighting the newest entry) and back. In the pane, arrows or
  `Alt+W`/`Alt+S` move, Enter acts, and Esc goes back. The minibuffer, the palette and quit still
  work; other keys do nothing. The `edits` verb shows and hides it.
- **Not built:** the tree's left column and its 100-column rule (step 4).

### Built: step 4, the file tree (2026-10-15)

- `Geex.Tree.list/1`: `git ls-files --cached --others --exclude-standard` under the root (less
  files deleted from disk), or a walk that skips dot-directories and symlinks outside a
  repository; at most 10,000 files. `Geex.Tree.rows/2` (pure): directories first, alphabetical,
  the open ones expanded. Git-tracked dot-directories (`.claude/`) are listed: it is what git
  says.
- `Geex.Layout` gains the left column: a quarter of the width, 20 to 36 columns, none below 60.
  It is shown at start from 100 columns once the root is known, and `tree` toggles it. The editor
  renders at its own width and moves right (`Geex.Screen.translate_x/2`). The edits pane sits
  under the editor, beside the tree.
- `Alt+O` cycles the panes on screen: tree · editor · edits. In the tree, arrows or `Alt+W`/`Alt+S`
  move; Enter opens a file (focus goes back to the editor) or opens/closes a directory;
  Right/Left open/close one; Esc goes back. The files are re-read when the tree is shown or
  takes focus.
- **Fixed from step 3** (the coordinator's live test of `8e041a6`): `Alt+M` or `Alt+P` with the
  edits pane focused crashed `Geex.Loop` (no `apply_action/4` clause for the openers). The
  supervisor restarted it, so focus, scrolls and the selection were lost and the next keys went
  to the buffer. Both panels now open them through the editor's own branches.
- **Also fixed:** `Geex.Attest.Discovery` traps exits, so its start-up sweep's `kill -0` ports
  each sent it an `EXIT` with no matching clause, logged as an error whenever stale discovery
  files existed. That predates ADR-0034; it surfaced in this step's dogfood log.

### Built: step 5, "edited by you" (2026-10-15)

- The payload adds `"user_modified": true` when Claude Code's `tool_response.userModified` is
  true, and nothing otherwise, so every other message is byte-identical to before. The intake
  takes `user_modified` as an optional boolean (anything else is refused).
- `Geex.Attest.who/1` builds the agent's actor for the buffer, the edits list and the spool's
  chain: `user_modified: true` is added only when set, so an unedited write's actor is exactly
  as before. A chain is marked if you edited any of its writes. The ledger codec keeps the key,
  so a reopen keeps it.
- The status line reads `✎ claude-code/7ccbf3d1 · turn b60e… · edited by you`, and the edits row
  reads `claude-code/7ccbf3d1, edited by you`.
- **Tree, from the coordinator's live test of step 4:** Left on a file (or a closed directory)
  goes up to the directory it is in, so a long open directory is two keys from closed. Its
  report of an unhighlighted first row turned out to be a `tmux capture-pane -e` artifact: it
  omits a background equal to the end of the line above, which there was the editor's
  current-line tint. With the editor's cursor elsewhere, the row's highlight is emitted.
- **Not live with a real prompt:** this session's Claude Code runs without permission prompts,
  so `userModified: true` was posted by hand. The field path is the one the coordinator found
  in real `toolUseResult` records (always `false` in the captured fixtures).

### Amended 2026-10-16: no cap, and the tree is read in the background

The coordinator's live test of `a64fb05` found that the cap cut the list without saying so, and on the
git path too. Git lists untracked files last, so in a big repository they were the ones dropped. The
maintainer's call: no cap; if a root is too big, let it fail rather than cut it. Measured first, a
root that big didn't fail, it hung: opened in the home directory (937,594 files, not a repository),
the loop read it for 60 s (18 s warm) before drawing, and again whenever the tree took focus, and each
directory open or close rebuilt the rows from every file (14 s).

- **No cap** on either path.
- **Read in a process of its own.** The loop starts a reader (`spawn_monitor`, not linked) when the
  tree is first drawn, shown or focused, one at a time. The rows shown stay until its
  `{:geex_tree, pid, index}` arrives; until the first one, the tree says "reading…". An answer from
  any other process is ignored. If the reader dies first, the loop logs it, says "the file tree
  couldn't be read", and doesn't try again until the tree is shown or focused.
- **In parallel inside the reader.** The walk lists a level of directories at a time, one process
  each (`Task.async_stream`). The git path drops deleted files in batches of 500, in parallel.
  `Geex.Tree.index/1` builds the directories' index, one process per top-level directory.
- **The rows come from the index** (`Geex.Tree.rows/2` takes it, not the file list), visiting only
  the open directories, so opening or closing one costs what is shown.
- **Measured** on the home directory, warm: walk 8.0 s (18 s one at a time), sort 1.5 s, index
  4.1 s (8.5 s in one process). Live, the editor took keys 0.8 s after launch and the tree filled at
  17 s; a directory opened or closed in about 60 ms; the VM held about 500 MB. The geex repository's
  tree still shows within a second of launch.

### Amended 2026-10-18: the tree follows files coming and going

The maintainer, watching an agent add `NOTICE` and `README.md` to geex with `geex .` open, saw
neither appear: the tree was read again only on `Alt+O` or `Alt+T`. Relayed by the coordinator
session.

- **`Geex.Tree.Watcher`**, started with the loop, watches the directories each read found:
  the root, each that holds a listed file, and each one's immediate subdirectories but
  dot-directories. **Not recursive**, so an ignored tree (`_build/`, `deps/`, `.git/`,
  `node_modules/`) is never descended into; its top directory is watched, so a new directory
  beside the files is seen when it is made, and its files from the next read on. The reader
  process hands the directories over (`Geex.Tree.Watcher.watch/4`), so the loop never touches
  the file list.
- **What counts:** a create, delete or move in those directories. A file's edits don't. The
  first event of a burst sends the loop `{:geex_tree_changed, root}` 150 ms later, once. The loop
  reads the files again in the background, as on `Alt+T`; a change during a read reads once more
  after it. The highlight stays on its row's file when rows come or go above it.
- **The watch** is one `:file_system` worker (`inotifywait`, no `-r`) over every directory.
  When the set changes, a new worker starts before the old one stops. A worker that stops (a
  directory gone before `inotifywait` started) asks for a read, which restarts it; after two
  stops in a row with no event between, it waits for the next read. Without `inotify-tools`
  it logs once and the tree is read on `Alt+O`/`Alt+T` as before.
- **Big roots:** past 4096 directories, only the root and its own subdirectories are watched.
  The home directory of the 2026-10-16 measurement stays usable; new files deeper down show on
  `Alt+O`.
- **Reconcile's watch is no longer recursive either.** It watched each open file's directory
  with `inotifywait -r`, so a file at the root put the whole tree, `_build/` and `.git/`
  included, under inotify. Each open file's directory has its own watch, so recursion added
  only noise.
- **A directory made is watched at once, with what's under it.** On a create or move-in of a
  directory, the watcher adds it and every directory below it that isn't a dot-directory or
  ignored by git (`git check-ignore`, level by level, so an ignored subtree is never walked).
  They stay watched while they exist, even empty. The coordinator's live check of the first
  version found the gap this closes: `mkdir -p e1/e2`, then a file in `e1/e2` a second later,
  never showed, because a read lists no file in an empty directory, so `e1/e2` was never
  watched. Agents do exactly this (`mkdir -p` in a shell, a `Write` later).

### Amended 2026-10-18: the edits list is kept across restarts

§6 kept the list in memory only, "because the ledgers are the durable record". But a ledger is
per file and holds contents. Nothing answered "what changed in this project while I was away,
and who did it" once geex restarted. The maintainer asked for the list to survive a restart; the
coordinator session proposed the design.

- **The file** (`Geex.Edits.Log`): `$XDG_STATE_HOME/geex/edits.jsonl` (default
  `~/.local/state/geex/`), `0600` in a `0700` directory, beside `ledger/`.
  - One JSON line per row: `path`, `who` (`"you"`, `"outside"`, or `{"agent": {harness,
    session, turn, tool_use}}`), `at` (local time), `sha256`, `tool_use`.
  - No file contents.
  - The `edits_log` gate (off under test) and `edits_file` choose it.
- **Written as it happens.** Each row added, and each upgrade (`outside` becoming an agent's
  when its attestation arrives), is one line: open in append mode, one `write`, close.
  - Several geex instances share the file. Each line is a single short append-mode write, so it
    lands whole, and no instance holds the file open between writes.
  - A test runs two writers of 300 lines each, and all 600 come back whole.
  - **Each write starts a fresh line**: `"\n"`, the row, `"\n"`, as one write. A write torn
    mid-line (a full disk, a crash) leaves the file ending in a fragment. The coordinator
    session's review found that the next row, written straight after it, joined the fragment
    and was lost with it. The leading newline ends the fragment first; loading skips the empty
    lines this leaves.
  - A write that fails (a full disk, a directory that can't be made) is logged once; the list
    carries on in memory.
- **On start** the file is read in `Geex.Edits`' own process, not the loop's.
  - Its rows are folded as they were first added (`Edits.fold/1`, which equals adding each with
    `add/2`, keyed rather than scanned: 1,579 rows load in 12 ms), so an upgrade line joins its
    row.
  - Those rows are the earlier ones. The pane lists them after this run's, under an `── earlier
    ──` divider, the newest 500 under the current root, each dated (`Oct 17 14:46`).
- **Robust.** A last line with no newline (a torn write, or another instance's write in
  progress) is skipped, not cut, and so is any line that isn't a row. A file of garbage loads
  as no rows. The count skipped is logged.
- **Bounded by rotation, not compaction.** Past 512 KB (about 2,500 rows) the file is renamed
  `edits.1.jsonl`, replacing the one before. Loading reads both generations.
  - Rewriting the file in place to keep the newest rows per root would lose a line another
    instance appended during the rewrite. A rename can't: a write already under way lands in
    the renamed file, which is still read.
  - The size is read again just before the rename, so two instances crossing the bound
    together usually rename once. **A window stays:** A and B both read the big size, A
    renames, C appends a new small `edits.jsonl`, and B renames that over the generation A just
    kept. That costs about 2,500 rows. It needs three instances writing within moments of each
    other at the bound, so it is accepted, not locked against.
  - The cost of rotation: rows go by age across all roots, not per root. A quiet project's rows
    can age out behind a busy one's after a few thousand edits.
- **What a kept row's actions do.**
  - **The divider** takes no selection. The keys step over it, a click on it does nothing, and
    focusing the pane starts past it.
  - **Enter on a kept row** opens the file as it is now, at the write's first changed line only
    while the buffer's history still credits that tool call (the ledger restores it). Otherwise
    it opens at the top.
  - **A file gone since, and not open,** says "<file> no longer exists" instead of opening an
    empty new buffer. This applies to this run's rows too.
  - A file that changed since opens as it is; the row keeps its hash, so a later diff view
    could show what that write was.
- **The gap.** Edits made while no geex runs aren't in the list: captAInHook's POSTs have
  nowhere to go. (The payload spools attestations for the ledgers, ADR-0033, but not rows for
  this list.) A backfill from captAInHook's own log could come later; it is out of scope here.

### Amended 2026-10-19: the tree's file operations

[ADR-0019](0019-file-lifecycle-and-operation-tools.md)'s 2026-10-19 amendment gives the tree
`a`, `d` and `r` (add, delete, rename) and the minibuffer `new`, `mkdir`, `delete` and `rename`.
For the tree and the edits list:

- **An empty directory made here shows.** The tree is built from a list of files, so a directory
  with none never had a row. The loop keeps the directories this run made (`mkdir`, a trailing
  `/`, or the parents `new` made), and each read adds the ones that still exist
  (`Geex.Tree.put_dirs/2`). Deleting one is how an empty directory leaves the tree. A directory
  that was empty before geex started still doesn't show.
- **What an operation made is highlighted** once the next read lists it, with the directories
  above it opened. A renamed directory stays open under its new name.
- **The tree follows by itself.** The operation doesn't read the tree again: the watcher (the
  2026-10-18 amendment) sees the create, delete or move and the read follows, as for a change
  made outside geex. Checked live (testing.md, 2026-10-19).
- **The edits list keeps old paths.** A rename doesn't rewrite rows: they record what happened
  to that path then, and `edits.jsonl` is append-only. Enter on one says the file no longer
  exists.

## Consequences

- An open buffer changes only when you ask: on a fast-forward, on a save, or by your own editing. For
  open buffers, this replaces ADR-0017's adopt-on-every-event and ADR-0032 step b's disk-wins merge.
- Saving never silently overwrites a change made on disk: the save merges first, and a conflicting
  merge doesn't write.
- Attribution is slightly coarser while a buffer is held (§1).
- The frozen MCP surface reads the buffer, so an MCP client sees the held text until a fast-forward.
  Agents that edit natively read the disk and aren't affected.
- geex calls git at runtime (the merge and the tree's file list). Both still work without git.
- The hold needs no payload change. The payload's comment will list `held` as not taken. The optional
  `user_modified` (§8) is a payload and intake change within message `v: 1`.
- Memory stays bounded: 500 edit rows, and 256 held attestations per buffer.

**Build order:**

1. The hold, fast-forward, the git merge, save-while-behind, and "behind disk" on the status line.
   This needs no panes, and the coordinator will live-test it.
2. Panes and buffers: `Geex.Layout`, `Alt+O`, `open`, `buffers`, `close`.
3. The edits pane.
4. The file tree.
5. `user_modified`.

## Decisions for the maintainer

Already decided in the coordinator session (2026-10-15):

- drop follow;
- a plain tree;
- edits pane rows with file · who · when;
- hold even clean buffers;
- selecting the row fast-forwards;
- save-while-behind ships with the hold;
- git merge-file markers, where a conflicting merge doesn't write;
- Enter now, mouse later.

Open, then taken as recommended on 2026-10-15. For J, the maintainer asked whether the no-git
fallback should write git-style markers from `Merge.plan/3`. It isn't worth a second marker
writer, so the fallback stays the existing merge.

| | Question | Decision | Alternatives |
|---|---|---|---|
| A | Layout | **Tree left · editor right · edits pane under the editor**; shown when there's room, toggled with `tree` / `edits` | Three columns: tree · editor · edits; panels only on demand |
| F | Which edits the pane lists | **Agent writes to files under the tree's root (the git top level of the path you opened), your saves, outside changes to open files, "disk is newer" rows** | Every file the hook reports, machine-wide |
| G | Keys | **`Alt+O` next pane, `Alt+L` fast-forward**; verbs `fast-forward`, `tree`, `edits`, `open`, `buffers`, `close` | Other bindings (free Alt keys: I, J, K, T, Y) |
| H | Writes you edited in the permission prompt (`userModified`) | **Record it and show "edited by you"** | Ignore it |
| I | Saving with conflict markers left | **Refuse and name the line; a second `Ctrl-O` saves anyway** | Save without checking; warn and save |
| J | No git on the machine | **Fall back to geex's own merge (disk wins, one undo away) and log a warning** | Refuse to fast-forward a dirty buffer |
| K | Build order | **The hold first** (it changes the save path; no panes needed) | Panes first |

## See

`lib/geex/reconcile.ex` (`reconcile/2`, the watcher's `on_disk_change/1`); `lib/geex/buffer.ex` (the
`synced` baseline, `attest`, the pending table, `save`); `lib/geex/edit/merge.ex`;
`lib/geex/ledger/spool.ex` (the chain rule); `integrations/captainhook/geex-attest.sh` (what counts
as taken); `lib/geex/view.ex`, `lib/geex/rect.ex`, `lib/geex/session.ex`; `lib/geex/loop.ex`,
`lib/geex/loop/keymap.ex`.

## Amendment — 2026-11-22: dot folders and symlinks in the tree (BUG-24, BUG-25)

The maintainer, 2026-11-22: "symlinked files and/or folders don't show in geex", and dot folders
may not either. Both reproduced: outside a git work tree the walk skipped every dot folder and
every symlink (the "skips dot-directories and symlinks" above), and inside one a symlink to a
folder was dropped (git lists a link as one entry, and the tree kept only regular files). Decided
with the maintainer:

- **Dot folders are listed like any other**, outside a work tree too, and watched; never a
  version control folder (`.git`, `.hg`, `.svn`). Inside a work tree, git's rules still decide
  (an ignored dot folder stays out).
- **A symlink to a file is a file**, inside a work tree or out.
- **A symlink to a folder is a folder listed when it is opened, one level at a time** (the
  maintainer's choices; the second after geex-verifier's review measured a whole-subtree listing:
  a link to `/usr` walked 104k files in 3.7 s, and one to `/mnt/c` would walk the drive). It can
  point anywhere, somewhere huge or slow (`~/.aws -> /mnt/c/…` under WSL), or back at an
  ancestor. In the index it is `:link` until opened; opening it lists what is directly in it, in
  a process of its own that builds the level ready to put in (`Geex.Tree.list_level/2`,
  ADR-0035): a file, a link (`:link` again, never followed on its own, so no loop can run away)
  or a real folder (`:dir`, listed the same way when opened). A link out of the project is
  followed when opened too. It is drawn `name/ ↗`, before and after it is listed. A reload keeps
  the open levels on screen, the highlight with them (`Geex.Tree.carry/3`, along the open paths
  only, so a reload costs what is open, never the tree's size), and lists them again; a closed
  level goes back to not listed, and opening a listed one lists it again (what it held may have
  changed). A file operation lists the open levels again (any file operation, wherever it was;
  one level each, nothing at all with no link open), since a linked folder isn't watched. A
  folder made inside a level not listed yet waits for it (it never broke
  a read again: the review's F1). A link that names nothing is left out.
- **Costs:** the fuzzy finder (`Alt+F`) doesn't see inside a linked folder (its files aren't in
  the tree's list), and neither does `search-project` (outside git its `grep -r` skips every link,
  a linked file the tree shows included; `git grep` doesn't follow links); a linked folder isn't
  watched (a change made inside it from outside geex shows at the next reload or reopen); the
  watcher never follows a link either, so a link back up can't loop there.

## Amendment — 2026-12-11: the watches keep off the terminal, and watch only folders that are there (BUG-30)

The maintainer, 2026-12-08: opening a file in a folder that doesn't exist put `inotifywait`'s
"No files specified to watch!" and "Couldn't watch …" on the screen, under the renderer, and the
bottom of the screen stayed scrambled. Each watch is an `inotifywait` run by the `file_system`
library as `/bin/sh -c "<executable_file> \"$0\" \"$@\" & PID=$!; read a; kill -KILL $PID"`, with
no redirection, so what the program or its shell writes to stderr goes to the terminal; and both
watchers started a watch on a folder that wasn't there.

- **A watch's stderr goes to the log.** In the terminal UI, `Geex.redirect_logs_to_file/0` sets
  the library's `executable_file` to `exec 2>>'LOG'; 'INOTIFYWAIT'` (`Geex.inotifywait_command/2`):
  the shell's stderr goes to the log, so `inotifywait`'s complaints go there, and so does the
  shell's own `kill: No such process` when a watch ends after `inotifywait` has exited. `$!` is
  still `inotifywait`'s pid, so the library's kill still reaches it. This leans on how
  `file_system` 1.1.1 runs the program (the path is put into the shell's command unquoted); the
  `:inotify` tests (`test/geex/inotifywait_test.exs`, run by CI) fail if a new version runs it
  another way. Without `inotifywait` nothing is set, and a watch is declined as before.
  `FILESYSTEM_FSINOTIFY_EXECUTABLE_FILE`, if the user sets it, still wins (the library reads it
  first).
- **No watch on a folder that isn't there.** The tree's watcher starts no worker when the root is
  missing, and stops the one it had; the next read starts one once the root exists.
  `Geex.Reconcile` skips an open file's folder that isn't there, so the next open of a file there
  watches it. *2026-12-12 (BUG-57):* nor on a folder you may not read. One watch covers the whole
  tree, and `inotifywait` ends at the first folder it can't watch, so a database container's data
  folder, owned by another user, was enough to stop the tree following the project.
- **Found on the way (BUG-34):** §5's "a worker that stops (a directory gone before `inotifywait`
  started) asks for a read" doesn't happen. When `inotifywait` exits on its own, the library's
  shell is still waiting on its stdin, so no exit reaches the worker and nothing tells the
  watcher: that watch is dead until it is replaced. The skips above remove its common cause (a
  folder missing at the start); a folder removed in the moment before the watch starts and the
  kernel's limits on inotify remain.
- macOS's watcher (`mac_listener`) writes to stderr only on macOS versions geex doesn't run on,
  so it is left as it is.

## Amendment — 2026-12-11, the same day: a watch that ends says so (BUG-34)

The BUG-30 amendment found that §5's "a worker that stops … asks for a read" never happened. When
`inotifywait` exited on its own, the `file_system` library's shell
(`inotifywait … & PID=$!; read a; kill -KILL $PID`) went on waiting on its stdin. No exit reached
the worker, no `:stop` reached the watcher, and the watch stayed dead with nothing to say so.

- **On Linux, geex runs `inotifywait` itself** (`Geex.Watch`), with the library's arguments and
  its parser (`FSInotify.parse_options/1`, `parse_line/1`), so the events are the same. Its shell
  runs `inotifywait` in the background, waits for it, and ends with it. The port's exit then tells
  the watch's owner `{:file_event, watch, :stop}`, and the watch process ends. The tree's watcher,
  `Geex.Reconcile` and the installed packages' watcher take their watches from it; macOS keeps the
  library's worker.
- **A second process reads the shell's stdin.** When the VM's end closes (the watch is stopped, or
  the VM dies, however it dies), it KILLs the shell's process group, which holds only this watch:
  the VM starts each port program in a session of its own. It kills the group, not a pid: once the
  shell has reaped `inotifywait`, that pid can be given to another process, but a group lasts
  while any of its processes is there.
- **The owner is told from the start.** The caller owns the watch, and nothing subscribes after
  the start (`FileSystem.subscribe/1`), which could miss the `:stop` of a watch that ended at
  once. An ended watch doesn't linger as an idle process either, as the library's worker does
  after its backend stops.
- **The installed packages' watcher hears `:stop`** as the other two do: it drops the watch and
  logs a warning. An install by another geex then shows after a restart.
- **BUG-30's redirection moves with it.** The terminal UI sets `:watch_log` to the log, and the
  shell sends its stderr there. The log's path is passed as an argument, not put into the command.
  A log it can't open leaves stderr where it was instead of ending the watch: a failed redirection
  on `exec`, a special builtin, ends a POSIX shell, so the shell first tries the file with `true`.
  `Geex.inotifywait_command/2` is gone. `FILESYSTEM_FSINOTIFY_EXECUTABLE_FILE` no longer applies on
  Linux: geex finds `inotifywait` on the PATH. BUG-30's tests moved to `test/geex/watch_test.exs`.
- **Costs:** geex keeps 13 lines of shell and a small process that the library used to provide. A
  change to the library's inotify backend no longer reaches Linux, though changes to the argument
  and parsing functions geex calls still do.

## Amendment — 2026-12-11, later: whichever of a watch's processes is killed, none is left (what BUG-34 left)

One process read the shell's stdin, to end the watch when the VM's end closed. KILLed alone, it
left the shell and `inotifywait` running for good, since nothing read the stdin any more: the hole
[ADR-0041](0041-release-without-burrito.md) §6 names, which BUG-34's fix had moved there.

- **Two guards.** The first reads the stdin, as before. The second reads a pipe from the first and
  KILLs the group when the first ends, however it ended. So a watch whose shell, `inotifywait` or
  either guard is KILLed leaves nothing after it; only both guards KILLed together would. Killing
  the first ends the watch there and then, and its owner is told, where the watch had gone on with
  nothing left to end it.
- **`FILESYSTEM_FSINOTIFY_EXECUTABLE_FILE` names the `inotifywait` to run**, as it does for the
  library, which the last amendment had dropped. It is a program's path, not a piece of shell. When
  there is no such program no watch starts, and the log names what it looked for.
- **Cost:** one more process for each watch, a shell that takes 110 KB, 44 of them its own.

## Amendment — 2026-12-13: a watch is on a folder, not on its name (BUG-75, BUG-76, BUG-77, BUG-81, BUG-82)

Check out a branch that lacks a folder, and come back: the folder is there as it was, and geex was deaf
to it. A file open there no longer said "behind disk", whatever an agent wrote to it, and in half of the
ways tried the tree missed what was made there next. `inotifywait` watches a folder, and not whatever is at
its path. One that was deleted and made again is another, and the watch goes on, on the one that is gone,
without a word. The second session found it while it checked
[ADR-0060](0060-what-git-says-in-the-tree.md). It is in every release.

- **A watch keeps itself up.** `Geex.Watch` says when it is in place (`:ready`), and from then on it is the
  watch that sees to it, not whoever started it. It is put in place again when a folder comes to its path that
  isn't the one watched, or is there at last, and when its `inotifywait` ended by itself. That one is tried
  without end: after 100 ms at first, every five seconds once it has failed some times in a row, and once a
  minute after half a minute of that, with one line in the log that gives `inotifywait`'s reason. The row is
  over once a watch was in place for as long as it had been waited for. Before, the tree's watch was given up
  after three ends in a row, until `Alt+F` or `Alt+T` (BUG-81), and an open file's after one, until another file
  there was opened.
- **It tells when a folder of its is gone,** once (`{dir, [:gone]}`), and before it tells what came in its
  place. What the folder says of itself isn't enough. A deleted one that a process is in, a shell say, says so
  only when that one leaves, and one that goes along with a folder above it says nothing. Where the folder
  above is watched too, that one's events tell.
- **Any other is looked at once a second,** by one process for all the watches (`Geex.Watch.Looker`): whether
  the folder at its path is still the one watched, by its device and its number there. That is one question to
  the disk for the project's root and one for the folder of each open file, some microseconds each. It is one
  process because a question to a disk that hangs keeps one of the ten threads the VM has for files
  ([ADR-0035](0035-the-loop-never-waits.md)'s 2026-11-18 amendment). If each watch asked by itself, ten open
  folders on such a disk would keep them all, and the terminal's writes wait for one. While one look hangs the
  other folders aren't looked at, and only what `inotifywait` tells of them is known.
- **What changes before a watch is in place is no event,** and `inotifywait` takes a few milliseconds to start,
  some hundreds beside busy cores. The new worker that starts before the old one stops (2026-10-18) doesn't
  make up for it, since the old one knows nothing of the new folders. So whoever has a watch looks for itself
  each time it is in place: the tree is read once more, every open file in the folder is looked at, and the
  installed packages are read.
- **The tree's watcher** drops a folder that is gone from those it watches, with all in it, and has the tree
  read; what that read finds is watched again. The root is watched whether or not it is there, so a project
  that was away for a moment is back in the tree by itself (BUG-82). Every folder on the way to a file is
  watched, one that only holds folders too: a new one in there had gone unseen. And a folder that is shut or
  opened (`chmod`) has the tree read. Where there are more than 4,096 folders, so that only the top is watched
  (§5), a new watch brings no read: one of a home directory with 330,000 folders takes 25 seconds, and geex
  isn't told later of most of what it would find. Folders that come within 150 ms are looked into together. git
  was asked about each by itself before, a thousand times when a thousand came. And one that came and was then
  replaced by a link isn't looked into any more, nor what is under it: a linked folder isn't watched
  (2026-11-22).
- **What a file is called doesn't end a watch** (BUG-77). A name with a line break in it comes as two lines.
  The second is no event, and the library's parser raises on it.
- **`inotifywait` isn't quiet any more,** for its word that the watches are in place. That comes on its
  stderr, which is now read with the events.
- **Costs:** one more read of the tree for each new watch, off the loop: 16 ms in this repository, 130 with
  50,000 files. A watch was in place after 2.4 ms for one folder and 25 for 4,000, and after some 200 for
  one beside 24 busy loops on 8 cores. A look is some 2 µs a folder.
- **Not covered:** a file in a folder whose own name has a line break in it, or the character that the events
  are taken apart by (`\x01`). More than 16,384 events that wait at once: the system drops the rest, and
  `inotifywait` doesn't say so. It kept up with 30,000 files checked out at once; stopped meanwhile, it missed an
  open one. A disk that is mounted on a folder of the project is no event in the one above: an open file there
  is followed, but the tree shows it at its next read. And on macOS, where the library's worker is kept up in
  the same way, none of this was tried; on Linux it was, with the library's worker for Linux in its place.
- **Ruled out:** watching the folders above an open file's too, for nothing but their going, which is how this
  was first built. `inotifywait` takes one list of events for all its folders, so each of those told of every
  write in it, once for each open folder: while a log was written in the project's root, with files open in 20
  folders, geex kept nearly two cores busy. And having whoever started a watch put it in place again, as before:
  three of them did so, each in its own way, and each gave up at some point.

## Amendment — 2026-12-29: closing asks, and can discard (BUG-95)

`close` refused a buffer with unsaved edits: save them, or undo them, first. Neither may be possible. A change
taken in from the disk and undone is only a redo away, and the next change clears the redos: then no undo leads to
the disk's text, and saving would write over it. Quitting is no way out either, since the ledger brings the edits
back (ADR-0033). The maintainer asked for a way to close such a file and forget its changes.

- **`Alt+W`, `close`, a tab's `×` and a pane's `×` ask,** as `delete` does: "close a.rb and discard its unsaved
  changes? (y/n)". For a pane it asks about each such file in it, one at a time, so that none is discarded that no
  question named; nothing closes before the last yes. Only `y` does it. A file still open
  in another tab or pane isn't asked about, a file being saved is refused as before, and one in the pane that got
  unsaved edits while the question was up is asked about in its turn. This replaces "refused while it has unsaved
  edits" here, in [ADR-0038](0038-split-panes-and-tabs.md) §4 and in [ADR-0039](0039-mouse.md).
- **Discarding is an edit:** one group of `:human` commands that takes the text to the one last in sync with the disk
  (`Geex.Revert.unsaved/1`, `Geex.Buffer.discard_unsaved/1`), through the shared path into the ledger, and then the
  buffer closes. So the file opens as the disk has it, with its history, and one undo there has the discarded edits
  again. A change on disk that wasn't taken in yet comes in at that open, as any does, and is one undo more. A file
  another geex has open keeps no ledger here, nor does a scratch buffer: there a yes is final.
- **Credit:** a line of an agent's that you had undone and that discarding puts back is credited to you: you put it
  back.
- **Cost:** it grows with the lines times the places that differ: 0.1 s in a file of 100,000 lines, 2.2 s when 1,000
  places in it differ, and 27 s with 4,000 in 400,000 lines on a busy machine. The key loop waits for it, as it does
  for a fast-forward's, and however long it takes: a close cut off half-way would leave the buffer open and said to be
  closed. A ledger on a disk that hangs would hold the editor there; a signal still ends it.
- **Ruled out:** dropping the file's ledger, or cutting it back to the last sync: the history of what agents wrote
  goes with it, and a `y` by mistake couldn't be taken back. Keeping the redos when a change is taken in: they were
  made on another text. And a command that gives an open file the disk's text without closing it: not asked for;
  closing and opening it does that.
