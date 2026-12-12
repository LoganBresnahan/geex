# geex — Open bugs (the triage shelf)

Bugs found and **not fixed yet**, kept so they aren't lost and so a fix starts from a real root
cause, not a guess. Each entry: symptom, status, the *verified* cause, the recommended fix, and
what was ruled out.

- **A new bug** takes the next number after the highest in this file and in
  [bugs-fixed.md](bugs-fixed.md).
- **When one is fixed,** its entry moves to the top of [bugs-fixed.md](bugs-fixed.md), with the fix,
  in the commit that fixes it, and how that was checked goes in [testing.md](testing.md).
- **Parked** means the maintainer has decided to leave it for now.

---

## BUG-55 — One file that takes over five seconds to open keeps the others from opening

- **Status:** open. Found 2026-12-12, checking the deploy of `a298bd9`. Far off in practice: on a
  fast disk it takes a history of about 100,000 edits in one file (each typed character is one, and
  nothing shortens a history by itself), or a file of well over a gigabyte. A slow disk gets there
  sooner. Version 0.9.0 got there with 5,000 edits in a 900 KB file, and ended with a VM crash.
- **Symptom:** in a project whose last session holds such a file, `geex` brings back that file alone,
  without the other tabs and panes, and `geex one.txt big.ex two.txt` shows only `big.ex`. The log
  says `couldn't open what it was started on: {:timeout, …`. The kept session isn't written over, so
  a start that is quick enough brings it all back. Opened from inside (`Alt+F`), the file shows when
  it is ready, and until then nothing is drawn and no key is taken.
- **Cause (verified):** `Geex.Session.open_file/1` is a call with the default limit of five seconds,
  and the session starts the buffer before it answers: `Geex.Buffer` reads the file and replays its
  ledger first. At the start the exit leaves `Geex.open_paths/1` in the middle of its files, before
  the loop is handed the tabs or the panes, and `Geex.CLI` logs it. The session goes on, and makes
  the file the active one when it is ready, which is why that one shows. From inside, the key loop
  waits for the call, and after it each frame's read of the active buffer waits behind the open.
- **Recommended fix:** open a file in a process of its own and show it when it is ready, as the
  tree's reader does (ADR-0035), so neither the start nor the key loop waits: what the roadmap's
  item 9 parks ("several files open one after the other"). Smaller, and enough for the start: one
  file's failure caught on its own, so it doesn't take the others along.
- **Until then:** from a checkout, `mix geex.ledger compact PATH` keeps a history's last 1,000 edits
  (undo stops there) and who wrote each line. 200,000 edits went from 47 MB to 0.6, and all three
  files opened. The installed program has no command for it.

## BUG-28 — Keys typed while the screen was stalled arrive together, and Esc then a letter reads as Alt+letter

- **Status:** parked (2026-12-11, at the maintainer's word; to revisit if it shows outside a
  stall). Seen 2026-11-23 by geex-verifier, on a disk made to stall (a FUSE stub) with
  the first build of clickable output: after the terminal's writes waited and then recovered,
  the keys typed meanwhile were read in one go, and Esc followed by `t` ran `Alt+T`. Predates that
  branch: any stall that lets input pile up (a loaded machine, a suspended terminal) does it.
- **Why they piled up:** the terminal's reader (`Geex.TerminalIO`) was waiting for a dirty I/O
  scheduler too, all ten held by stalled stats (geex-verifier), so nothing was read until one came
  free.
- **Cause (observed, the parser's design):** a terminal sends Alt+key as Esc then the key, so the
  parser (`Geex.Input.Parser`) reads an Esc followed at once by a key in the same read as one
  Alt chord; only an Esc alone at the end of a read (or after its timeout) is a plain Esc. Bytes
  that arrive together after a stall look exactly like an Alt chord.
- **Recommended fix:** none certain. The terminal gives no timing in the bytes themselves; the
  Kitty keyboard protocol (ADR-0026's capability-gated extras) reports Esc and Alt as distinct
  keys where the terminal supports it. Worth weighing only if it bites outside a stall.
- **Ruled out:** a loss of bytes: every key arrived, in order.
