# ADR-0035: The key loop never waits on slow work

- **Status:** Accepted 2026-10-16 (proposed by the coordinator session; the maintainer took
  "adopt the rule, park the rest"); amended 2026-10-18 (a frame costs the screen, not the
  file); amended 2026-11-12 (a long line costs its screen, not the line: BUG-12, BUG-13); amended
  2026-11-15 (a save leaves the key loop and the buffer; a quit waits for it and names unsaved
  edits); amended 2026-11-16 (shutdown during a save: a second quit leaves within 1 s, cutting a
  write that hangs; SIGTERM, SIGHUP and the terminal closing let a save finish for up to 30 s);
  amended 2026-11-18 (the user's files without OTP's file server; a FIFO is never opened: BUG-22);
  amended five times 2026-12-11 (what a frame and a typed character wait for on a big file: BUG-32,
  BUG-35, BUG-38, BUG-39, BUG-40); amended 2026-12-12 (the highlighter keeps no file on its heap,
  and the edits since its last pass as one move: BUG-45); again (a diff's time follows the texts,
  not how much they differ: BUG-51); again (the ASCII of a long line is read by its bytes
  wherever it is: BUG-53); again (the start reads its files outside the session: BUG-55); and again
  (the highlighter keeps the syntax tree and a frame asks it, [ADR-0059](0059-keep-the-syntax-tree.md));
  amended 2026-12-13 (geex leaves a folder that is gone: BUG-80).
  First instance built: the file tree's reader (`6a6e3df`,
  [ADR-0034](0034-panes-tree-edits-hold.md)'s 2026-10-16 amendment).
- **Date:** 2026-10-16
- **Relates to:** [ADR-0028](0028-editor-shell-and-minibuffer.md) (the shell and its loop),
  [ADR-0034](0034-panes-tree-edits-hold.md) (the tree, read in the background),
  [ADR-0014](0014-editor-state-and-dispatch-ownership.md) and
  [ADR-0033](0033-durable-ledger.md) (the buffer owns the one history), and the sacred invariant
  "the terminal belongs to the renderer"

## Context

`Geex.Loop` is one process. It takes every key and builds every frame, so anything it calls and
waits on stalls typing. `6a6e3df` showed how badly: with the tree's 10,000-file cap gone, geex
opened in the home directory (937,594 files) froze the loop for 18–60 s while the tree was read.
Reading it in a monitored process fixed that: the editor took keys 0.8 s after launch while the
tree filled in.

The maintainer asked what else in geex could use more than one process. The coordinator session
read the code. Already concurrent: one process per buffer, the highlight reactor (asynchronous,
newest result wins, crash-isolated), the renderer, the reconcile watcher, a Bandit process per
attestation, and now the tree's reader. It proposed a rule and four places still inline in the
loop; this session measured them first.

## Decision

### 1. The rule

`Geex.Loop` does no slow work inline. **Slow** means work whose cost grows with something the
person at the keyboard doesn't control: a file's size, the number of files, a history's length, an
external program. Such work runs in a process of its own:

- **Monitored, not linked.** If it crashes, the loop logs it, says so in a notice, and carries on.
  It doesn't retry by itself in a way that crashes again on the next frame.
- **The loop keeps going.** It keeps taking keys and shows what it has, such as "reading…" or the
  rows from the last read, then draws the result when it arrives.
- **One answer counts.** An answer from a process the loop no longer waits on (a superseded read
  or search) is ignored.

### 2. Applied when a real case measures slow

This is not a rewrite of the loop. A place moves off the loop when a real file or repository
makes it measurably slow (the named-consumer rule). New features that are slow by nature, like
search across files, start that way.

### 3. Limits

- **One history per buffer.** Edits to one buffer stay serialized through its history. Background
  work that changes a buffer goes through the buffer, and edits to that buffer wait or queue
  while it runs.
- **Only the renderer writes to the terminal.** Workers send results to the loop; they never draw.

### 4. Measured and parked

Measured on 2026-10-16 with `MIX_ENV=test` in a scratch directory, with a real `git merge-file`.
Each is parked in the roadmap until a real case hits it:

- **Save and fast-forward** run in the loop: they read the file, and a save with changes on both
  sides runs `git merge-file`. A clean merge and save took 93 ms on a 1 MB file and 759 ms on
  10 MB; a fast-forward took 29 ms and 445 ms. Source-sized files take a few milliseconds. Moving
  them needs a "saving…" status, and edits to that buffer queue meanwhile (§3).
- **Opening a file** replays its ledger in `Buffer.init/1` while the loop waits: 9 ms with
  1,000 entries, 137 ms with 10,000 (`mix geex.ledger compact` shortens one). Opening runs no
  git; `git rev-parse` runs once at launch (`Session.set_start/1`). `geex a b c` could also start
  its buffers in parallel.
- **Reconcile** handles disk changes one file at a time, in its own process, so it never blocks
  typing. Handling each file in parallel (each buffer reading its own file) would only make the
  "behind" marks of a 50-file rewrite land sooner.

### 5. New work it makes cheap (not decided)

The first is decided and built since ([ADR-0053](0053-search.md)), the second built and proposed
([ADR-0060](0060-what-git-says-in-the-tree.md)).

- **Project search:** files searched in parallel (`Task.async_stream`), results streamed into a
  pane as they're found; a new query kills the old search.
- **Git status marks on tree rows**, from a background process refreshed by the watcher's events.
  This is groundwork for the diff view.
- **Idle housekeeping:** `Ledger.compact`, and highlighting buffers that aren't shown.

## Consequences

- A huge root, file or history costs time or memory, never the editor's responsiveness. The tree
  shows the trade: about 500–900 MB of memory with the home directory loaded, and keys live
  throughout.
- Each place moved off the loop gains a waiting state ("reading…", "saving…") and a message
  protocol, which tests can drive without a terminal (deliver the worker's answer to
  `Loop.handle_info/2`, as `panes_test` does).
- Until a place is moved, it still blocks; §4 lists the known ones and their costs.

## See

- `6a6e3df` (the tree's reader); `lib/geex/loop.ex` `reload_tree/1` and the `{:geex_tree, …}` and
  `DOWN` clauses; `test/geex/loop/panes_test.exs`.
- [roadmap.md](../roadmap.md), command surface item 9 (the parked candidates).
- [testing.md](../testing.md), 2026-10-16 entries (the measurements and the coordinator's live check).

## Amendment (2026-10-18): a frame costs the screen, not the file

**Context.** The maintainer found every key slow in `lib/geex/loop.ex` (141 KB, about 28,000
highlight spans). The loop did work in proportion to the whole file on every frame, inline:

- `Paint.to_screen` walked every grapheme of the file (686,000 of them) to reach the visible
  rows;
- it built a byte → style map over every span in the file, not just the visible ones;
- `Loop.max_line_width/1` split the whole text and measured every line;
- `Loop.line_count/1` split the whole text;
- `Reactor.render/1` copied all 28,000 spans into the loop's mailbox.

Measured in-process (no terminal), one frame took 323 ms, and Down plus its frame took 1,388 ms.

**Decision.** This is the rule's other half. Work that grows with the file doesn't move to another
process here: it stops happening. A frame does work in proportion to what the screen shows.

- **Paint walks only the visible rows.** `Paint.visible_lines/3` takes their bytes out of the text
  using the newline offsets from one native scan (`:binary.matches/2`). Styles are resolved only
  for spans overlapping those bytes.
- **The reactor sends only the visible spans.** `Reactor.render/3` takes a byte window. The
  reactor indexes each overlay once, off the loop (`Geex.Highlight.SpanIndex`: spans sorted by
  start, plus the longest span's length), and answers with a binary search. The loop asks for the
  rows it shows, after it has decided where they scroll to.
- **The loop's whole-text measures get cheaper.** `line_count/1` counts newline offsets.
  `max_line_width/1` measures lines longest-in-bytes first and stops once no line left can be
  wider (a line's width is at most its byte length: a two-column glyph takes three or four bytes).

**Measured** on loop.ex, highlighted, at 120 × 40, in-process:

| | Before | After |
|---|---|---|
| a frame | 323 ms | 9 ms |
| Down and its frame | 1,388 ms | 10 ms |
| a typed character and its frame | — | 14 ms |
| a tab switch and its frame | — | 9 ms |

A typed character alone costs 0.2 ms, and `render/3` 0.01 ms. What's left is the frame's own
`Screen` building and diffing, in proportion to the screen.

**The guard.** `test/geex/loop/frame_cost_test.exs` paints a highlighted ~420 KB file (loop.ex
three times, about 84,000 spans) from its middle, through `Loop.handle_info/2`. It times a frame,
Down plus a frame, and a typed character plus a frame. The best of five runs must be under 150 ms.
The old code took 1,264 ms there, and the new code about 10 ms, so the bound has room for a loaded
machine and still catches a regression.

**Not done** (only if a real file needs it):

- The `max_line_width/1` scan still runs over the whole text on every frame. It is native and
  stops early, but a single very long line still makes it measure that line.
- Tree-sitter reparses the whole file on each edit, off the loop. Incremental reparse and a
  query restricted to a byte range would need changes to the NIF.

## Amendment (2026-11-12): a long line costs its screen, not the line (BUG-12, BUG-13)

**Context.** The 2026-10-18 amendment made a frame cost its rows. A file with one 2 MB line (a
minified bundle, a log line) still cost the whole of that row: with the cursor near its end a
repaint took about 2.3 s, a word motion or `Alt+\` up to 0.9 s, a typed character about 1 s. Each
walked the line from its start a grapheme at a time: the paint placed all 2.1 million graphemes,
the cursor's display column and the widest line measured it, `Keymap` and the typing assists split
it, and `Geex.Buffer.Doc` split it into a grapheme list on every edit.

**Decision.** The same rule, along the row: a key and a frame do work in proportion to the columns
they touch.

- **`Geex.Width.seek/3`** finds a grapheme column or a display column measuring a line's ASCII up
  to its first other character by its bytes (its tabs and control characters one by one), and
  from there walking it a grapheme at a time as before, so a line that isn't ASCII costs no more
  than it did. The byte patterns the search uses are compiled once (`Geex.Ascii`): given as plain
  lists they were compiled on every call, which made the first cut of this 50× slower than main
  on French or Japanese text (mod-verify's review). The cursor's display column, the widest line and the mouse's display →
  grapheme cast use it. Width still only paints and casts a click (ADR-0027).
- **The paint draws each row's window:** from the first grapheme that draws into the horizontal
  scroll's column to the last that starts before the right edge. Styles are resolved over those
  bytes only, and the reactor is asked for those bytes only: `frame/11` takes the spans or a
  function of the byte ranges it paints (`Paint.visible_ranges/6`).
- **`Keymap` reads a line over 4 KB through a window** of 1,024 graphemes either side of the
  columns a key needs, and reads the whole line again when an answer reaches a side of the window
  that isn't the line's, so no answer depends on the window. The typing assists read only the
  characters either side of the cursor (the line before it only for a quote).
- **`Doc` cuts a line at a column by its bytes** where the line is ASCII up to there, else with
  `String.split_at/2`. The results are the same as before (its property holds them to the old
  grapheme lists), so replay is unchanged (the cassette is green unregenerated).

**Measured** on the 2 MB line, the cursor near its end, through `Loop.handle_info/2`: a repaint
2.3 s → 11 ms; a word motion, `Alt+8` or a move 0.5–0.9 s → 7–11 ms; `Alt+\` 0.9 s → 30 ms; a typed
character, Enter or Backspace 0.5–1.4 s → 10–12 ms.

**The guard.** `test/geex/loop/long_line_loop_test.exs` times keys, typing (a quote on a line full
of strings too) and the repaint after each on the 2 MB line: a key under 50 ms, a repaint under
100 ms. A non-ASCII long line still costs a walk up to the cursor or the scroll, several times
cheaper than before (doc/bugs-fixed.md, BUG-12's remainder).

## Amendment (2026-11-15): a save leaves the key loop and the buffer; a quit waits for it and names unsaved edits

The maintainer's answers of 2026-11-15 (roadmap item 9, "saving off the key loop"), built on the
branch `save-off-loop`. §4 parked saves: at 10 MB (100,000 lines) Ctrl-O held the loop 418 ms with
nothing to trim (the fast-forward check 141 ms and the conflict-block scan 71 ms in the loop, about
200 ms in the buffer) and 801 ms when a merge came first. Moving the save into a process wasn't
enough on its own: every frame reads the buffer (`Session.snapshot/0` calls `Buffer.snapshot/1`), so
the screen would still have waited while the buffer saved.

**Decision.**

- **A save runs in a process of its own.** Ctrl-O and `save-all` start one, which runs
  `Reconcile.save/2` for each file in turn, sending each file's result and then a last word; the
  loop draws them as they come. The catch-up, the conflict-block scan and the write leave the loop.
- **The write leaves the buffer.** `Buffer.save/2` runs in its caller around two short calls:
  `begin_write/2` works out the save's own edits (the final newline, the trim) and keeps the text to
  write as the buffer's **pending write**, without keeping those edits yet; the caller checks the
  file still holds the synced text (else `{:error, :behind}`, as before), writes it in place, and
  answers `end_write/2`. With nothing changed meanwhile the save's edits are kept, one step, and the
  buffer is clean, as before. **Edits made during the write land** and stay unsaved: the written
  text becomes the synced one (an empty group records it, as reconcile's do, ADR-0033), and the
  save's own edits, worked out against the text before them, are left to the file; the next save
  makes them again. A history that changed without its text (an attestation credited during the
  write) gets the save's edits made again on it, so the credit stays (mod-verify's review). A failed
  write leaves the buffer as it was, and the file is read again (it may hold part of the write). A
  writer that dies before `end_write/2` is a failed save (the buffer monitors it). One write at a
  time per buffer (`{:error, :saving}`).
- **A rename, delete or close waits for no write: it is refused while one is under way**
  (`{:error, :saving}`, "not renamed: a.ts to b.ts: it's being saved", "not closed: it's being saved
  (cancel-save stops it)"), so a write that had read its path can't bring the old file back
  (mod-verify's review). `Geex.Session` holds each buffer first (`Buffer.hold/1`): refused while it
  writes, else no save begins until the rename re-keys it, the buffer ends, or `Buffer.release/1`
  (a rename the disk refused). The loop also refuses to close a tab or pane whose buffer its own
  save has. `Buffer.status/1` gains `saving`.
- **Reconcile knows geex's own write** ([ADR-0017](0017-reconcile-file-watch.md)'s amendment of the
  same date): while a save writes, the watcher's sight of the pending text isn't behind; anything
  else is read again once the write is done; a fast-forward is refused (`{:error, :saving}`; the
  loop says "a save is writing the file; try again when it's done").
- **Ctrl-O or `save-all` again while a save runs: "still saving".** "saving a.ts…" shows on the
  status line once a save has run 150 ms.
- **`cancel-save`** stops a save whose write hasn't begun ("save cancelled"). One whose write has
  begun finishes ("already writing: it finishes that file, then stops", then "saved (it was already
  writing)"), and a `save-all` stops after it, naming the files not saved. The loop and the save
  agree through one atomics cell (`Geex.Loop.SaveFlag`): the save takes it just before each write
  begins; a cancel takes it only while no write is under way, and from then the save begins no
  write and starts no more files. So a cancel never cuts a write short: written in place, a cut
  write would leave half a file. The save's process isn't killed (a kill during `git merge-file`
  would leave its temporary directory, mod-verify's review): what it was doing before the write
  finishes, and it ends. So a catch-up already under way still lands after "save cancelled" (for a
  buffer that was behind, maybe a merge with conflict blocks): a recorded step Alt+Z takes back, as
  after Alt+D.
- **A quit waits for a save:** "saving a.ts… quits when done (quit again: leave now; Esc: stay)". A
  second quit leaves now: a save whose write hasn't begun is cancelled, one that is writing finishes
  first. Esc stays, and the save goes on; after a second quit its cancel stands ("staying; the save
  stops after this file"). The terminal closing is a quit that leaves now. A quit's warning or wait
  closes the command line and the settings view first, which would draw over the status line.
- **A quit names unsaved edits first:** "unsaved: a.ts, b.ts (kept for next time); quit again to
  leave". The next quit leaves: any quit key, or `quit` / `exit` typed (the command line's keys keep
  it armed); any other key, or any other command run from the command line or the palette, disarms
  it. Every way out runs the one `quit` command (Ctrl-X, Ctrl-Q,
  Ctrl-C, `quit`, `exit`, the settings view's), so this covers them all; Ctrl-Z isn't bound, and
  closing a tab already refuses unsaved edits. The ledger keeps unsaved edits across a quit
  (ADR-0033), which is why quit never asked; a buffer without one (a scratch buffer, the ledger off)
  is named "not kept" (`Buffer.status/1` gains `kept`).
- **Written in place**, as before, not to a temporary file renamed over the original (the
  maintainer's answer: a rename changes the inode, breaks hard links and needs the permissions
  copied).

**Measured** at 10 MB (100,000 lines, `MIX_ENV=test`, a buffer with a ledger), a save in another
process while a reader polls the buffer: with nothing to trim the save takes 146–150 ms and a read
of the buffer waits at most 26–27 ms; a first save that trims every line takes 353–397 ms and a
read waits at most 172–186 ms (applying the trim in `begin_write/2`, 149 ms, and keeping it, its
history entry and ledger line, in `end_write/2`, 159 ms). The key loop waits on none of it. A
fast-forward takes one snapshot now, not three (each builds the whole text in the buffer). A save
with a key typed during its write spends ~60 ms in `end_write/2` at 10 MB and appends the whole
written text to the ledger, as the empty group's synced text (the shape of reconcile's).

**What still waits.** The save's own edits are applied and recorded in the buffer, as every edit
is: on a big file's first trimming save the frames wait up to ~150 ms twice, and a key typed then
waits for the buffer too. `Alt+D`'s fast-forward still runs in the loop. And on a 100,000-line file
a key takes ~230 ms to show with no save at all, on main as here; `Session.snapshot/0` is 21 ms of
it, and the rest isn't traced yet (roadmap item 9). That cost, not the save's, is most of what a
key typed during a save on such a file waits for (live, a key typed 50 ms into a first trimming save
showed after 471–537 ms here, 582–609 ms on main).

**Open, for the maintainer** (mod-verify's review; answered 2026-11-16, below). A signal that
stops geex (SIGTERM) during a write can cut it: the save's process isn't supervised and doesn't
trap exits, where the old save ran inside the buffer, which a shutdown let finish. And by the
answers above a quit waits for a write under way, so a write that hangs (a stalled network disk)
leaves only a kill.

**Tests.** `test/geex/buffer/pending_write_test.exs` (the buffer answering mid-write, an edit
during the write and the ledger keeping its synced text, a failed or dead writer, the watcher, the
gate), `test/geex/loop/save_flag_test.exs` (every order of a cancel against a write; a property),
`test/geex/loop/save_loop_test.exs` (still saving, saving…, cancel-save, quit while saving, quit
with unsaved edits, the warning from the command line and the settings view, a rename, delete or
close refused mid-write). The loop tests that save let it finish (`Geex.LoopSave.finish/1`).

**See** `lib/geex/buffer.ex` (`save/2`, `begin_write/2`, `end_write/2`, `hold/1`),
`lib/geex/session.ex` (`held_buffers/1`), `lib/geex/reconcile.ex`
(`save/2`'s `gate:`, `{:recheck, path}`), `lib/geex/loop.ex` (`start_save/3`, `cancel_save/1`,
`quit/1`), `lib/geex/loop/save_flag.ex`.

## Amendment (2026-11-16): shutdown during a save

The maintainer's answers of 2026-11-16 to the open question above: a quit may cut a write short
once geex has said that it will ("if we appropriately alerted them before the second ctrl kill
key that's fine"), and two quits are the whole of it: "if they try to exit we warn and then if
they exit again it forces the exit".

- **The first quit warns; the second leaves.** The first quit during a save waits for it, and the
  status line says what the next does: "quits once saved (quit again cuts the save short; Esc:
  stay): saving a.ts…". A second quit leaves, closing the command line and the settings view
  first as the first quit does: a save whose write hasn't begun is cancelled and geex leaves at
  once (as on 2026-11-15); a write under way gets 1 s (`@cut_after_ms`) to finish, the status line
  saying "leaving once written (cut short after 1 s): writing a.ts…", and is cut short then, the
  file maybe left part-written. Esc no longer stays after the second quit. The 1 s covers every
  local write measured, from the gate to the save's return: ~10 ms at 1 MB, 54–129 ms at 10 MB,
  187–212 ms at 30 MB, 257–281 ms for a first trimming save of 10 MB (mod-verify's measure, the
  ledger on); a quick double quit fits inside those, which is why a write under way isn't cut
  at the key. Quits after the second don't leave sooner than its 1 s: a burst of keys from one
  read is handled before any frame is painted, and a key held down repeats.
- **The warning comes first, the file last.** The status line is clipped at its edge, so each
  label puts what a quit does before the file's name (its basename), and while a quit waits the
  label leads the line: the name, `[+]` and behind give way (the label ends with the name). On 80
  columns each warning shows whole with a 28-character name, `[+]` and behind (mod-verify's
  reviews found the earlier wording, the relative path first, clipped there and at 100, and the
  two-quit warning, after the name, clipped for ordinary names).
- **SIGTERM and SIGHUP leave as the terminal closing does** (`Geex.Loop.shutdown/0`, from
  `Geex.CLI.Signals`): there is nobody to warn, so no save is cancelled. A save under way runs on,
  whether or not its write has begun, a save-all to its last file (the maintainer, 2026-11-17: a
  save cancelled by closing the window, with no warning to see, would leave the user believing
  the file saved), for up to 30 s (`@shutdown_wait_ms`; the maintainer chose 30 over 5, so a slow
  network disk isn't cut), then the orderly stop (`Geex.stop/0`), the last session kept. A
  `cancel-save` already made stands. This wait is its own (`:shutdown`): Esc doesn't call it off,
  and the status line says "leaving once saved (quit again cuts it short): saving a.ts…"; a quit
  once that has been up 1 s cuts the save short as a second quit does. Cut short, by that quit or
  by the deadline, a save whose write hasn't begun is cancelled first, so no write begins while
  the VM stops. Each deadline carries a token, so a word from an earlier one is nothing; a second
  signal keeps the first deadline, and a signal after a second quit, which already cut the save
  short, changes nothing (its 1 s stands). Should the loop not get as far as stopping, geex stops
  anyway after 35 s (`Geex.CLI` told under the binary, `System.stop/0` under `mix run`), past the
  wait so it never cuts a save the loop would let finish.
- **A disk that hangs still holds the stop** ([bugs-fixed.md](../bugs-fixed.md) BUG-21, open). The second
  quit and the shutdown's deadline leave the loop on time, but a file read that never returns
  holds OTP's one file server, every `File` call behind it, so the stop itself waits: 22 s from
  the installed binary (its tree's children killed at their shutdown timeouts, then the halt),
  and forever under `mix run` (Mix's own stop lists files through the stuck file server, and
  nothing on `init:stop/0`'s way has a time limit). Checked live with a FIFO in place of the open
  file. *Bounded 2026-11-17:* the stop's watchdog halts 10 s after the quit
  ([ADR-0036](0036-installed-binary.md)'s 2026-11-17 amendment). *2026-11-18:* no file of the
  user's goes through the file server now, and a FIFO is never opened (the amendment below).
- **A cut write can be recovered.** With the ledger on, reopening the file shows the cut text as
  one change from outside, and one undo brings back the buffer's text from before the save
  (checked with a script: the write cut halfway, the buffer stopped, reopened).
- **SIGHUP is handled** (BUG-20). Its OS default ended the VM at once: closing the terminal window
  left the ledger lock and the discovery file (swept at the next start), the last session up to
  2 s old, and could cut a write under way. [ADR-0036](0036-installed-binary.md)'s 2026-11-16
  amendment.
- **The terminal process stays after the end of input.** `Geex.TerminalIO` stopped `:normal`
  there; a permanent child, it was restarted into the same end of input until its supervisor gave
  up and took the tree down, the loop and the save it waited for with it. It now says `:eof` to
  each subscriber, and to any that subscribes later (a restarted loop), and stays until the loop
  stops the VM.

Checked live in tmux, under `mix run` and from a release installed in a scratch directory: the
terminal closed 0–0.6 s into a first trimming save of a 9.5 MB file left the file whole (written)
every time, geex gone within 1.5 s, no lock or discovery file left; SIGTERM the same, exit 0.
With SIGHUP handled but before the `TerminalIO` change, five of five such closes under `mix run`
left the VM running with no application. After the second answer, under `mix run`: a 70 MB file of
700 lines with one edit, Ctrl-O and a quit drew "quits once saved (quit again cuts the save short;
Esc: stay): saving wide.txt…" whole on 120 columns, and the second quit left within 1.3 s, the
file whole each time (written once, and once the save cancelled before its write, the file as it
was).

**Tests.** `test/geex/loop/save_loop_test.exs` (the second quit's 1 s timer read and its end;
quits after it not leaving sooner; three quits back to back; Esc not calling a second quit off;
the second quit closing the command line and the settings view; both warnings whole on 80 columns
with a nested name and `[+]`; save-all's warning naming the file being written; the terminal
closing and a signal letting a save run, before and during its write, a save-all to its last
file, a `cancel-save` standing, the 30 s timer read; the wait ending, and a stale word; a quit or
the deadline after a signal cancelling a save not yet writing; a signal after a second quit
changing nothing; Esc not calling a shutdown off),
`test/geex/cli_test.exs` (SIGTERM and SIGHUP through the loop, or `Geex.stop/0` with no loop),
`test/geex/terminal_io_test.exs` (the end of input said, to a later subscriber too; the process
stays).

**See** `lib/geex/loop.ex` (`shutdown/0`, `shutdown/1`, `quit/1`, `saving_label/1`),
`lib/geex/cli/signals.ex`, `lib/geex/terminal_io.ex`, [bugs-fixed.md](../bugs-fixed.md) BUG-20 and BUG-21.

## Amendment (2026-11-18): the user's files without OTP's file server (BUG-22)

The maintainer's yes (2026-11-18) to BUG-21's follow-up. One file that hung stalled every file
call in geex, the loop's own among them: Elixir's `File` calls that aren't `:raw` all go through
OTP's one file server, `file_server_2`, which makes each call itself, so one that never returns
holds every other behind it, on any file. A clean open file replaced by a FIFO was enough: the
watcher read it, the next `open` asked `File.exists?/1`, and no key worked until a signal
([bugs-fixed.md](../bugs-fixed.md) BUG-22).

- **The user's files go through `Geex.Disk`.** Each call runs in the caller: `:raw` (a read, a
  write, a stat, a delete), or `:prim_file`, which the file server itself calls, where `:file` has
  no raw form (listing a directory, a rename, making and removing a directory, reading a link). A
  call that hangs holds only its own process (until ten do, below): a save stuck on a stalled disk
  holds the save's process, which `cancel-save` and a second quit already deal with, and the rest
  of geex goes on.
  Every module that touches the user's files uses it: the buffer's load and save, reconcile's
  reads, the session's create, rename and delete, the loop's and file ops' checks, the tree and
  its watcher, the markdown preview, search's link following, and `geex FILE`'s checks. A test
  reads those modules' code and fails on a `File`, `:file`, `:filelib` or `Path.wildcard` call.
  `:prim_file` isn't a documented module; its functions are the ones `:file`'s raw calls and the
  file server use, and a release that dropped one would warn at compile time, which the build
  refuses.
- **A FIFO, a device or a socket is never opened.** Opening a FIFO waits for the other end, and
  raw or not that would hold whoever opened it, so `Geex.Disk.read/1` and `write/2` look first and
  say `{:error, :not_regular}` at once (a link to one too). The watcher skips the file, as it
  skips one deleted; Ctrl-O says "not saved: the file is now a FIFO, a device or a socket", and
  the buffer keeps its edits; `fast-forward` says "not read: …"; the preview "not a regular file
  (a FIFO, a device or a socket)". Opening a buffer already left such a file empty. `geex
  highlight FILE` still reads one: it has no loop to hold, and reading a pipe there is the point.
- **Geex's own files stay on `File`.** The ledger, settings, the log, the history and the last
  session live under `$XDG_STATE_HOME` and `$XDG_CONFIG_HOME`; with no file of the user's going
  through the file server, nothing a user can open holds it.
- **Left as is.** A call on a disk that hangs still holds the process that made it. The loop
  makes a few itself (an `open`'s check, and Alt+D's read, measured and parked in §4) and waits on
  the session's (a rename, a delete), so on a stalled network mount those still wedge it; the
  watcher's read holds the watcher, and no other file's change is seen until the disk answers.
  Each hung call keeps one of the VM's dirty I/O schedulers (10 by default) until it returns, and
  with all ten held every other file call waits, the terminal's writes among them (mod-verify's
  probe); the tree's read checks its files 8 at a time here (`System.schedulers_online/0`), so one
  tree read on a stalled project disk takes most of them. A lower limit there is an option, not
  taken.
- **`search-project` followed a link to a name past Latin-1** (BUG-23, found in the review, older
  than this): `real_path/1` turned the link's target, characters, into bytes with
  `list_to_binary/1`, which raised on a `ł` and crashed the loop (restarted; the search never ran)
  and made an `é` a Latin-1 byte. The characters go back to the file name encoding's bytes now.

Checked live in tmux, a clean `a.txt` replaced by a FIFO, then `open b.txt`: the `bug-21` build
wedged (two Ctrl-X did nothing; a SIGTERM ended it at 45.1 s); this build opened `b.txt`, took
keys, and left 1.2 s after the second quit under `mix run`, 0.06 s from a release installed in a
scratch directory, nothing left behind. An edit, the FIFO, Ctrl-O: the old build's "saving a.txt…"
never ended, and the second quit left at the watchdog's 10.0 s; this build said "not saved: the
file is now a FIFO, a device or a socket" at once and left as quickly, the FIFO untouched.

**Tests.** `test/geex/disk_test.exs` (each call as `File`'s; a FIFO, a link to one and a device
refused at once, the FIFO left; with the file server held by a read of a FIFO, `File.exists?/1`
waiting and every `Geex.Disk` call answering; the modules' code read for a call through the file
server), `test/geex/reconcile_test.exs` (the watcher skipping a FIFO at once; the catch-up, the
save and the buffer's own save answering `:not_regular`, the edit kept),
`test/geex/loop/save_loop_test.exs` (Ctrl-O's and `fast-forward`'s notices),
`test/geex/search/project_test.exs` (links to `projł`, `日本` and `café`, BUG-23), and
`test/support/fifo.ex` (a FIFO, and the writer that ends a read left waiting on it).

**See** `lib/geex/disk.ex`, [bugs-fixed.md](../bugs-fixed.md) BUG-22 and BUG-23.

## Amendment (2026-12-11): the frame guard counts work; a typed character's frame waits on the file (BUG-32, BUG-35)

**The guard counts work.** The 2026-10-18 amendment's guard timed each frame against 150 ms; it
tripped whenever the machine was slow (BUG-32), and never saw two regressions: every span taken
from the highlighter, and a look-up widened by a long declaration. `frame_cost_test.exs` now
counts reductions ([ADR-0057](0057-time-count-work-not-the-clock.md)'s 2026-12-11 amendment): the
loop's own work, the highlighter's look-up, and what a typed character's frame waits for. Its
Elixir file is loop.ex copied to 900 KB and cut at a line end, so its size stays put as loop.ex
grows (the guard's "~420 KB" had become 943 KB).

**Measured on the way:** a frame's own work is two thirds bookkeeping over the file's lines
(`max_line_width/2` lists and sorts every line's length each frame: 0.7 million of 1.2 million
reductions on that file), left by this ADR as cheap. And a typed character's frame waits on work
that grows with the file, against the rule: the reactor shifts every span (`Span.shift_all/2`) and
the frame's `render/3` sorts a new index for the shifted overlay (`SpanIndex.build/1`), about 4
million reductions on that file; the buffer's insert costs about half a reduction per byte of the
file. Filed as BUG-35; the guard's typing bound is a ratchet until it is fixed.

## Amendment (2026-12-11, later): a typed character costs the screen (BUG-35)

**The overlay keeps the edits, and a frame applies them to what it shows.** What a frame paints
is `Geex.Highlight.Optimistic`: the last highlight pass, indexed in the pass's own process
(`SpanIndex.build/1`, the one sort), and the edits made since it, each a byte footprint with its
version. An edit is kept, not applied. `Reactor.render/3` looks the window up in the pass's
index, widened by the bytes the edits added (no span moved right by more than that), the bytes
they removed (nor left), and the longest span. It shifts only the spans found, through each edit
in turn (`Span.shift/2`: `shift_all/2`'s rules for one span), and keeps those over the window.
That is what shifting every span across each edit gave. A property checks it against
`shift_all/2` and a fresh index (`test/geex/highlight/optimistic_test.exs`), 10,000 runs deep.

**A pass that lands rebases the overlay.** The overlay takes the new pass's spans and keeps only
the edits made after the text that pass highlighted (`Optimistic.landed/4`). Versions are the
buffer's `seq`, so [ADR-0031](0031-undo-redo-history-operations.md)'s "newer is higher" holds as
it did for `keep_optimistic`, which this replaces. Before, an overlay with an edit newer than the
landed pass kept its old base until a pass caught up with the typing, so a comment typed while
passes ran stayed uncoloured until the typing paused. Now each pass's colours show when it lands,
shifted across the edits made since.

**Bounded.** (Until 2026-12-12: the last amendment ends this bound.) Each edit kept costs a frame
the screen's spans once more: on the 900 KB Elixir file
about 4,400 reductions an edit, against a look-up's 1,700. A pass over that file takes about half
a second, so typing leaves a few edits outstanding. Past 32, each further edit applies the oldest
to every span (the cost before the fix, less its sort, since a shift keeps the order), and a pass
older than that base is dropped, the overlay being newer. An `:unknown` footprint (the
multi-block `edit` tool) is kept, moves nothing, and leaves the version where the edits before it
put it, as before.

**A pass reads the text, not a snapshot.** The reactor took a full `Buffer.snapshot/1` to start
each pass: every line, the blame and the history, about 230,000 words copied out of the buffer on
that file, 3 ms against 1.2 ms for the text. It reads `Buffer.seq_text/1` now, the text and its
`seq` together.

**Measured** on that file, a 120 × 40 screen, the least of five runs: a typed character's frame
waited for 3.9 million reductions in the highlighter, and now about 14,000 with one edit
outstanding (on the 444 KB TypeScript file, 2.5 million and now 5,300). On the clock, the median of
21 with the machine idle: a typed character's frame took 103 ms once the highlighter had caught
up and 122 ms typing on, against a repaint's 49 ms; now 57 ms and 81 ms, against 46 ms. Typing
on, a pass over the whole file runs beside every frame, in its own process.

**The guard's typing bound is split** (`frame_cost_test.exs`): the highlighter's work under 60,000
reductions on both files; the words the messages it receives for the character copy into it under
1,000 (52 now; a copy is work no reduction counts, so it is counted by what the highlighter
receives, as [ADR-0057](0057-time-count-work-not-the-clock.md)'s 2026-12-11 amendment says of work
the count misses); and the buffer's work under 0.8 million and 0.4 million, a ratchet (BUG-39).
Every edit shifting every span fails it with 2.0 million reductions, an index built per frame with
2.5 million, and the full snapshot with 229,372 words.

**Left, and filed.** The buffer's insert walks its list of lines four times, about 305,000
reductions on that file (BUG-39). Each frame's `Session.snapshot/0` copies the whole snapshot out of
the buffer and again out of the Session, 5.2 ms a frame on that file, where the text alone takes
1 ms (BUG-38).

**See** `lib/geex/highlight/optimistic.ex`, `test/geex/highlight/optimistic_test.exs`,
`test/geex/loop/frame_cost_test.exs`, [bugs-fixed.md](../bugs-fixed.md) BUG-35, BUG-38 and BUG-39.

## Amendment (2026-12-11, later still): a frame copies what it draws (BUG-38)

**A key and a frame read a view, not a snapshot.** `Buffer.view/2` answers with the text, its
`seq`, the path, dirty and behind, and the cursor it is given, clamped to the text by the buffer
(`Doc.clamp/2`: the rule `Session.snapshot/0` clamped with, which now takes it from there too).
`Session.view/0` is that for the active buffer at the view's cursor. The loop reads views for its
keys, for its frames and for another pane's buffer, and asks its own edits to answer with one
(`Buffer.dispatch/3`'s `reply: :view`). A frame's gutter marks and its status line's author take
the blame of the rows they draw (`Buffer.blame/3`). A snapshot copies every line, the blame and
the history, which grow with the file and the session: about 230,000 words on
`frame_cost_test.exs`'s 900 KB Elixir file, out of the buffer and again out of the Session, once
for a repaint, twice for a Down and three times for a typed character. `Session.snapshot/0`
keeps its answer for the frozen MCP surface
([ADR-0032](0032-listener-first-agent-integration.md)); the snapshots the first-line look-up of
an edit (`first_line_of/2`) and reconcile take stay.

**The text is joined once per change.** A view's text is the buffer's lines joined, about 38,000
reductions on that file, and a key and its frame each read it. The buffer keeps the text with the
editor it joined it from and serves it while the editor is the same term, which matches in a
word; an editor a change made doesn't match, so nothing has to forget the text when the history
moves.

**Measured** on that file, 120 × 40, the cursor mid-file, before and after: the words a frame's
messages copy into the loop, 233,635 and 6,108 for a repaint, 462,693 and 6,594 for a Down,
692,262 and 6,866 for a typed character, nearly all of them now the highlighter's spans for the
rows shown. On the clock (medians of 21, the machine idle): a repaint 35.5 and 22.9 ms, a Down
46.0 and 30.4–31.9 ms, a typed character 57–63 and 39–43 ms.

**The guard counts the loop's words** (`frame_cost_test.exs`): under 20,000 for a repaint, a
Down and a typed character, on both files; a frame that reads a snapshot fails it with 229,000.
`Geex.Cost.words_received/3` counts them in a process of its own, so the counted process can be
the test's, the loop's. `frame_reads_test.exs` counts a split's frame on a 2,000-line file, about
400 words where one snapshot is 15,000, and checks the marks and the author where the frame draws
them, scrolled, in both panes.

**Left.** The view's cursor clamp and the blame's rows walk the buffer's list of lines to the row
asked for: about 35,000 reductions in the buffer for a repaint mid-file on that file, the list
BUG-39 is about. And the frame's own bookkeeping over the file's lines (`max_line_width/2`, about
0.7 million reductions), which the first 2026-12-11 amendment noted.

## Amendment (2026-12-11, last): an edit walks to its row, not the file (BUG-39)

**An edit walks the list of lines once, to the row it changes, and shares the lines after it.**
`Doc.insert/3`, `delete/3` and `replace/3` take the lines before the row in one walk and put them
back in front of the edited lines and the old list's tail, where they had found the row with
`Enum.at/2` and rebuilt the whole list with `List.replace_at/3` and `List.flatten/1`.
`Doc.byte_offset/2`, the edit's footprint for the highlighter, counts its bytes in the same one
walk. A Doc keeps its byte size beside its lines (`Doc.bytes/1`), so `History`'s dirty check
compares sizes without summing every line's. `Blame.step/4` splits the blame in the walk that
finds the lines the edit kept above it, and finds the ones it kept below by aligning the two
lists' ends, where it had reversed both: where a run of equal lines starts, it compares the rest
of the two lists whole, which costs nothing when they are the same list, as an edit's tail now
is. Negative rows, which nothing documents but a recorded command could hold, make what they
made: replay rebuilds the same state (invariant 3).

**Measured** on `frame_cost_test.exs`'s 900 KB Elixir file, a typed character's work in the
buffer, its frame's reads included, before and after: 187,569 and 43,863 reductions on row 100,
348,155 and 124,910 mid-file, 510,057 and 203,078 on the last row. Mid-file, the insert's pieces:
`Doc.byte_offset/2` 71,854 and 11,743, `Doc.insert/3` 82,138 and 11,955, `History.dispatch/2`
190,758 and 26,169, `Blame.step/4` 38,239 and 14,193. On the TypeScript file, 137,087 and
47,649. On the clock it is a few milliseconds of a 40 ms frame there: the frame is the loop's.

**The guard** (`frame_cost_test.exs`) bounds that work at 160,000 reductions on the Elixir file
and 62,000 on the TypeScript one, where it was 800,000 and 400,000, a ratchet: one walk of every
line for each edit again, `History`'s sum (+70,000 there) or `List.flatten/1` (+42,000), fails
both. `doc_walks_test.exs` holds the edits, `byte_offset/2` and `Blame.step/4` to the list
functions they replaced, kept in the test as they were, on every input, negative and
out-of-range rows and blames of the wrong length included, and checks that an edit shares the
lines after it.

**Left.** An edit still walks to its row, and a read to the rows it reads: a list of lines can't
be entered in the middle. A `Doc` whose lines sit in a tree holding each part's size and line
count would walk one path; it changes the pure core every command runs on and needs an ADR of its
own, not written. And the loop's bookkeeping over every line each frame, which the first
2026-12-11 amendment noted, is BUG-40 now: `max_line_width/2` alone is 10.8 ms of a 23 ms
repaint on that file. (2026-12-12: that ADR is
[0058](0058-the-document-in-pieces-undo-from-a-kept-state.md), and it is built: an edit rebuilds
the piece of the text it is in, and the walks this section describes are gone.)

## Amendment (2026-12-11, after the drawing moved): a text is measured once per change (BUG-40)

**The loop keeps how far each file on screen reaches** (`Geex.Loop.Extent`: its lines and its widest
line's columns, which size the scroll bars and bound the mouse's scroll), with the buffer's change
clock and the tab size it was measured at. A frame measures again only a file whose text or tab
size changed since the last one; a repaint, a moved cursor and a scroll measure nothing. A file off
the screen isn't kept.

**Measuring doesn't sort.** The line that could draw the widest (a column for each byte, the tab
size for a tab) is measured first, and then only lines that could still beat it: one line, in ASCII
text. Every line's length had been listed and sorted to find it.

**Measured**, a frame's work in the loop on `frame_cost_test.exs`'s 900 KB Elixir file: 1.10 million
reductions before and 0.39 after for a repaint, 1.14 and 0.62 for a typed character. On the clock,
medians of 41 on the idle machine, before and after: a repaint 18.8 and 7.3 ms, a notch of the wheel
28.3 and 8.1, a typed character 24.6 and 16.4. On 900 KB of Chinese, whose lines draw narrower than
their bytes, so that most had to be measured: 49.5 and 7.6, 71.0 and 7.2, 54.0 and 34.7. On a 20 KB
file a frame takes 3 to 5 ms either way.

**The guard** (`frame_cost_test.exs`) bounds a repaint and a Down at 550,000 reductions there, where
it was 3 million, and a typed character at 780,000: one more measure of the file (200,000) trips
either.

**Left.** A change measures the whole text once, and a frame still finds its rows by every newline
in it. [ADR-0058](0058-the-document-in-pieces-undo-from-a-kept-state.md)'s pieces make both the
piece they are in. (2026-12-12: built, that ADR's third amendment, and the keys after it, its
fourth. A key and its frame cost about the same in a file of 1,000 lines and in one of 100,000, and
`size_cost_test.exs` holds them to that.)

## Amendment (2026-12-12): the highlighter keeps no file on its heap, and the edits as one move (BUG-45)

**A frame waits for everything the highlighter's process does, its garbage collections
included.** It kept a pass's spans as terms: 176,000 of them on `frame_cost_test.exs`'s 900 KB
Elixir file, 1.5 million on a 100,000-line one, where a collection that walked them took up to
0.18 s. And the first 2026-12-11 amendment's bound was too low for what it is for. A pass over the
900 KB file takes about a second and a held key sends 30 characters in it, so a frame soon found
more than 32 edits outstanding, and each one past that moved every span in the file again.

**The spans and the ranges are packed into binaries** (`SpanIndex.build/1`, 12 bytes a span;
`Ranges.index/1`, 10 bytes a range), in the pass's own process. A binary that size lives outside
every process's heap: a collection doesn't walk it, and a message hands it over without a copy. A
frame's look-up is the same binary search, and unpacks only what it finds.

**The edits since a pass are one move** (`Geex.Edit.Shift`), however many there are. One edit's rule
for where a span starts, and its rule for where one ends, each cut the old text into stretches
whose bytes all move by the same amount or all land on one byte. One rule after another does that
too, so a run of edits is two lists of stretches. An edit adds two at most, and none when it
carries on from the last, as typing and deleting do. The spans a frame finds are moved once by
that, not once an edit, and the window to find them in is the same move taken backwards. So no
edit is ever applied to every span, and the bound and its slow path are gone. It moves a span
exactly as the edits do one after another, which a property holds it to
(`test/geex/edit/shift_test.exs`, against `Geex.ShiftReference`, the rule written out).

**A pass's edits are kept from its start.** `Optimistic` keeps the edits since the last pass's
text, and apart from them those since the text of the pass that is running, which become the
overlay's when it lands. That replaces each edit's version. It holds for a file's first pass as
well: what was typed while that ran used to put its colours out of line until the second one
landed.

**Subscribing answers `:ok`.** It answered the overlay, every span of it, which the loop threw away
each time it showed a file that had been highlighted before.

**Measured**, a key and its frame in milliseconds, the median and the slowest of 60 to 150, before
and after:

| | 900 KB, before | after | 3.2 MB, before | after |
|---|---|---|---|---|
| typed, 10 a second | 5.4, 61 | 5.0, 13 | 10.6, 576 | 7.5, 30 |
| a key held | 36, 102 | 2.9, 6.8 | 147, 316 | 5.0, 17 |
| `Alt+2` held | 23, 101 | 9.0, 21 | 180, 357 | 11, 28 |
| `Alt+Z` held | 15, 121 | 6.1, 15 | 140, 351 | 12, 27 |

On a 29 KB file a held key's frame takes 2.4. The highlighter's process held 290 MB for the first
file and 1.1 GB for the second, and now 0.4 MB with a binary of 5 and 18 MB beside it.

**The guard** (`frame_cost_test.exs`): the highlighter's work for a repaint, a Down, a typed
character and each of 100 characters of a held key is under 20,000 reductions (5,000 to 6,300;
the held key's was 1.5 million a character); what a typed character and the pass it starts copy
into it is under 1,000 words, the pass's result included (about 200, and 3.1 million); and its
heap is under 100,000 words (11,000, and 15 million).

**Left.** A pass still reads and walks the whole file, about a second for 900 KB, nine tenths of it
in tree-sitter. Nobody waits for it: until it lands, what was typed has no colour of its own. Parsing only
what changed is the engine's to offer (`../tree_sitter_wasm`).

**See** `lib/geex/edit/shift.ex`, `lib/geex/highlight/optimistic.ex`,
`lib/geex/highlight/span_index.ex`, `test/geex/highlight/optimistic_test.exs`,
[bugs-fixed.md](../bugs-fixed.md) BUG-45.

## Amendment (2026-12-12, later): a diff's time follows the texts, not how much they differ (BUG-51)

**Context.** Taking in a change on disk (`Alt+D`) still runs in the loop, parked in §4 after being
timed on big files with a small change. The file isn't what it costs. `Geex.Edit.LineDiff` looked for
the shortest way from one text to the other (`List.myers_difference/2`), and the time for that grows
with the square of the lines that differ: 10 s for 4,000 lines changed of 8,000, which is what a
formatter does to a file.

**Decision.**

- **`Geex.Edit.LineMatch` says which lines match,** for every diff of lines: a change taken in from
  disk, a revert, geex's own merge, and the preview's line map, whose bounded matching
  ([ADR-0043](0043-markdown-preview.md) §6) it is made from. First the lines both texts begin and end
  with. Then the shortest way through the rest, if it removes and adds at most 200 lines in all. Past
  that, the lines that occur once on each side, as many as are in the same order, and each gap
  between two of them again the same way, at most 10 times over. What is left is one change.
- **A change of up to 200 lines is recorded as small as it can be,** as before, however far apart its
  parts are. A bigger one is about as small: over the 244 such changes in two repositories' history,
  3% more lines in all.
- **A change that could begin at any of a few lines begins at the last,** as before and as git has
  it: a function added under another is its own lines, not the `end` of the one above and all but its
  own.
- **One pass for the rest.** A hunk's lines are looked up, not counted from the top; a merge puts its
  hunks in going down the file once, and compares yours with theirs only where they meet.

**Measured,** live in tmux, until the screen shows it:

| | 2,000 lines changed of 4,000, before | after | 4,000 of 8,000, after |
|---|---|---|---|
| `Alt+D` | 6.3 s | 104 ms | 201 ms |
| `revert-call`, until it asks | failed after 5 s | 55 ms | 131 ms |
| the revert made | | 77 ms | 864 ms |

**The guard** (`line_match_test.exs`, `line_diff_test.exs`, `merge_test.exs`) is in reductions: 32 to
370 a line for four kinds of big change, one of them made to need a split for each line, under a
bound of 1,000. The shortest way took 20,000 for every other line of 8,000.

**Left,** and fixed the same day: the last number in the table. Each command walked the blame's runs
above its line, and after one such change there are thousands of them (BUG-52,
[ADR-0058](0058-the-document-in-pieces-undo-from-a-kept-state.md)'s sixth amendment).

**See** `lib/geex/edit/line_match.ex`, `lib/geex/edit/merge.ex`, [bugs-fixed.md](../bugs-fixed.md)
BUG-51.

## Amendment (2026-12-12, last): the ASCII of a long line is read by its bytes wherever it is (BUG-53)

**Context.** The 2026-11-12 amendment measured a line by its bytes as far as its first character that
isn't ASCII, and walked it a character at a time from there. So one © at the start of a minified file
made each key and each frame cost what they did before that amendment. Two reads had the same shape:
`Alt+\` read the last 800 KB before the cursor of a line that isn't ASCII, and a motion that ran out
of its 1,024 characters read the whole line.

**Decision.**

- **`Geex.Width.seek/3` measures each run of printable ASCII by its bytes,** eight at a time, and
  looks up only the characters between the runs. The last character of a run is looked up with what
  comes after it, which can join it (a combining mark). What it answers is what walking the line
  answers.
- **`Alt+\` reads such a line back from the cursor 4 KB at a time,** each piece starting between two
  printable ASCII characters, where no character can be cut. It still reads 200,000 characters, or
  800 KB of one line, at most.
- **A window too small for a word is tried again 64 times as wide,** up to the whole line. A word of
  some thousand characters costs a few milliseconds. One that is the whole line costs about what it
  did.

**Measured** live in tmux, a key at the end of a 2 MB line until the screen shows it, in
milliseconds, before and after:

| | ASCII | one © near its start | in a word of 20,000 characters | two accents every 37 |
|---|---|---|---|---|
| a comma typed | 25, 20 | 388, 19 | 26, 23 | 427, 118 |
| Left | 17, 15 | 259, 16 | 19, 16 | 399, 90 |
| a quote typed | 38, 32 | 399, 32 | 37, 33 | 460, 156 |
| `Alt+\` on a brace | 21, 19 | 549, 17 | 24, 21 | 579, 101 |
| `Alt+U` | 462, 322 | 453, 497 | 419, 22 | 459, 521 |

`Alt+U` in the other three lines goes over 2 MB without a space.

**The guard** is in reductions: `long_line_loop_test.exs` holds each key and repaint on a line with an
accent near its start to the bounds of one without, and `long_lines_test.exs` `Alt+\` and the motions.

**Left.** A line dense with other characters is still walked, three times a frame: in Japanese a key
takes 70 ms on a line of 200 KB, and over a second on one of 2 MB. A motion over a word of megabytes
reads all of it. Double-clicking a word splits its line whole, and so does a search, off the loop.

**See** `lib/geex/width.ex`, `lib/geex/loop/keymap.ex`, [bugs-fixed.md](../bugs-fixed.md) BUG-53.

## Amendment (2026-12-12, after the long lines): the start reads its files outside the session (BUG-55)

**Context.** `Geex.Session.open_file/1` has the session start the buffer, and a buffer reads its file and
replays its history as it starts. `Geex.open_paths/1` asked for its files so, one after another. A key
and a frame ask the session too, so they waited behind the file it was reading, and so did the next
file, for five seconds at most: a slow one ended the start in the middle.

**Decision.**

- **The start has each buffer read its file before it asks the session for any**
  (`Geex.BufferSupervisor.open/1`, with no time limit). The session then finds them all open, shows the
  last first and so ends on the first, and the loop is handed the tabs or the panes.
- **The empty pane names the file being read,** and every key that needs no text works, as it does from
  the tree (BUG-56).
- **No other file is opened until the start is through.** Buffers are started one at a time, so the
  session would wait behind the slow one after all, and the loop behind the session. The loop answers
  without asking: "can't open two.txt yet: still opening big.ex".
- **A quit then waits two seconds at most,** where a normal one may take ten (BUG-21). Nothing has been
  typed yet, and a history is only opened for writing at the first edit.

**Measured** live, `geex one.txt big.ex two.txt` with 400,000 edits in `big.ex`'s history, 97 MB, which
take 17 s to replay: before, nothing on screen until then, and after that two tabs of the three, the
wrong one shown; now its name from the first frame, and all three, the first shown. A kept session of
two panes holding it came back as one pane of two tabs, and now comes back whole.

**Left.** A file opened from inside: the session reads that one, and the loop waits for it.

**See** `lib/geex.ex` (`open_each/1`), [bugs-fixed.md](../bugs-fixed.md) BUG-55 and BUG-56.

## Amendment (2026-12-12, the kept tree): the highlighter keeps no spans, and a frame asks its tree ([ADR-0059](0059-keep-the-syntax-tree.md))

The "Left" of the BUG-45 amendment, that a pass reads and walks the whole file, is done: a pass reads
what changed, and walks nothing. With no list of spans there is none to index or pack, so
`SpanIndex`, `Ranges.index/1` and what the 2026-10-18 and later amendments say of them are gone. The
edits since a pass are one move, as they were.

**A frame waits for the look-up now**, in the highlighter's process: 0.1 to 0.5 ms for a screen. The
parser could take seconds over a text nested thousands deep, so a look-up has 20 ms, and reading the
languages inside that a frame came to first has 4. Past those the frame is drawn without, and drawn
again when they are there. A slow text and a busy machine look the same to a deadline, so a text goes
without colours only after three slow look-ups in a row, and then for a second at first.

**A frame waits for no other file's pass.** One parser reads one text at a time, and a call into it
used to hold one of the BEAM's schedulers for dirty work, of which there is one for each core. With 24
files read at once, a frame that asked for 3 KB of one waited up to 700 ms. Each long call now has a
thread of its own, and the slowest such frame took 8 to 22 ms.

**The guard** (`frame_cost_test.exs`) has a third file: 466 KB of Markdown with 12,000 stretches of
other languages in it. The highlighter's work is under 20,000 reductions (8,000 to 13,000 measured)
and under 40,000 for that file (11,000 to 16,000); looking up the whole file instead costs 5.0 M, 3.4
M and 5.7 M. A typed character and its pass copy about 300 words into the highlighter, and 11,600 for
that file, the stretches around the screen; all of them would be 634,000. On a busy machine it can be
3,000 more: a look-up that takes over a millisecond is answered from the library's own thread, and the
screen's spans come in a message. The loop's own work for a frame came down from about 250,000 to
220,000 on the Elixir file, and its bound with it, to 320,000.

## Amendment (2026-12-13): geex leaves a folder that is gone (BUG-80)

The 2026-11-18 amendment has one place for the user's files, since a file call could hold up every other
one. Starting a program has such a trap too. The VM asks where it is before it starts one, whichever folder
that one is to run in, and when the folder it is in was deleted there is no answer and no program. A checkout
of a branch that lacks the folder geex was started in was enough, and coming back didn't help, since the
folder is another one then. From there on nothing was saved, no command ran, and the tree stayed as it was,
for as long as geex ran.

- **Every program is started by `Geex.Program`:** `cmd/3` is `System.cmd/3`, and `open/2` is `Port.open/2`. A
  test reads the compiled code and fails on one started elsewhere.
- **A start that fails because something isn't there** has geex leave its folder, if that is gone: for the
  folder it was started in, if there is one again, or for the nearest above it that is there. Then the program
  is started once more. One that isn't installed fails the same way as before.
- **Nothing is asked when a start works,** which is nearly always. Asking first whether the folder is there
  wouldn't do either: it can go between the question and the start.

**Ruled out:** leaving for the project's root, or for `/` as a server does, as soon as geex is up. tmux and
some terminals can open a new split where the program in the old one is, and ask the system for that.

**See** `lib/geex/program.ex`, [bugs-fixed.md](../bugs-fixed.md) BUG-80.
