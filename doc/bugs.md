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

## BUG-58 — Started in a folder that has been deleted, geex ends with the VM's own error

- **Status:** open. Found 2026-12-12, starting the installed program in odd ways. Seldom: the folder
  you are in was deleted, or a branch without it was checked out.
- **Symptom:** `geex` prints `Invalid current directory or invalid filename mode: loader cannot read
  current directory` and `Runtime terminating during boot`, leaves a crash dump in the state directory,
  and exits 1.
- **Cause (seen):** the VM's own loader refuses to start there, before any of geex's code runs.
- **Recommended fix:** the launcher (`rel/launcher.sh.eex`) looks first, and says the folder is gone.

## BUG-57 — One folder that can't be read stops the tree following the whole project

- **Status:** open. Found 2026-12-12, the same way. A database container's data folder, owned by
  another user, is enough, whether git ignores it or not.
- **Symptom:** a file made outside geex doesn't show in the tree by itself: not within six seconds,
  where it takes 0.16 in a project without such a folder. `Alt+F` and `Alt+T` read the tree again and
  show it. Only the log says so: `geex tree: the file watch keeps stopping; new files show on Alt+F`.
- **Cause (verified):** `Geex.Tree.Watcher` names each folder to `inotifywait`, the root's own
  subfolders among them, and `inotifywait` exits at the first it can't watch (`Couldn't watch
  …/pgdata: Permission denied`). It is started again with the same folders, and given up on the third
  time.
- **Recommended fix:** leave out of the list a folder that can't be read (`watch_dirs/2`, `new_dirs/2`).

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
- **Recommended fix,** tried in a scratch copy: `Geex.open_paths/1` starts the buffers itself
  (`Geex.BufferSupervisor.start_buffer/1`, which waits as long as it takes) before it asks the session
  for any, so the session only has to find them. With a file made to take 12 seconds,
  `geex one.txt slow.txt two.txt` and a kept session in two panes both came back whole. The screen says
  "no file (Alt+F opens one)" meanwhile, and should name what it is opening. Opening from inside the
  editor still waits: that takes a process for each open (ADR-0035), where a key typed right after
  Enter must still go to the new file, and belongs to the roadmap's item 9.
- **Ruled out:** catching each file's failure on its own, which this entry recommended at first. The
  next file waits behind the slow one, and with 12 seconds it ran out of its own five.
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
- **Looked at again 2026-12-12, and left parked.** It is there on the installed build: stopped with
  SIGSTOP, sent Esc and half a second later `t`, then continued, geex toggles the tree; running, it
  types the `t`. Taking Esc and a letter read together for two keys would instead break every Alt
  chord, since a terminal sends those in one go. So the protocol is the fix, and it belongs with
  choosing your own keys (roadmap item 20.3), where the chords only it can report are worth most.
  Windows Terminal has it since
  [1.25](https://devblogs.microsoft.com/commandline/windows-terminal-preview-1-25-release/).
