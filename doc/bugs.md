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

## BUG-94 — Tests fail when the machine stalls for some seconds

- **Status:** open. Seen twice on 2026-12-29, each time once, with other sessions' work on the machine. Tests only, as
  far as is known.
- **Symptom and cause, the tree's marks (verified):** `marker_test.exs`, "a process that dies asking is a failure, and
  the next question is asked": no `{:reading, …}` in 30 s. `Geex.Tree.Marker` rests nine times as long as its last
  question took, `rest_ms: 0` or not, so a question held up for 3.4 s has the next one wait more than 30 s, longer than
  the test does. An answer made 3.4 s late does that each time. That the machine stalled so long then isn't shown.
- **Symptom, a buffer's (cause not known):** ruby-syntax-verifier, at a load of 57 to 76: `synced_test.exs:63`,
  `edited_by_you_test.exs:74` and `save_undo_perf_test.exs:64` failed within 3 s of each other, each in
  `Buffer.dispatch_group`, past `GenServer.call`'s 5 s. The same seed was green after, and the three files three times.
  One stall of the whole VM would do it; nothing shows there was one.
- **Seen again** the same day, with two builds and a live geex beside the suite, at a load of 40 on 12 cores:
  `save_undo_perf_test.exs:64` once more, now in `Buffer.redo`, past the same 5 s. That redo takes 6 to 9 ms alone.
  And at a load of 52: `marker_test.exs` as above, `ledger_admin_test.exs:151` past the 5 s, in typing one character,
  and `frame_cost_test.exs:179`, by its work and not its time: a repaint took 325,315 reductions in the least of five,
  over a bound of 320,000. It takes 290,000, where it took 232,000 before BUG-95's change to loop.ex, whose text is what
  the test shows; the bound is 400,000 now. What added the other 35,000 isn't known. Each green three times after.
- **Fix, not made:** for the first, the marker's rest told by the test, as its clock would be. For the second, find what
  stalled first.

## BUG-92 — A test of a busy parser fails on a loaded machine: its helper's second try is never reached

- **Status:** open. Found 2026-12-29, running the highlight tests at a load of 30 to 44: once in a run of
  the folder, and once in 16 of its files that aren't async. Tests only; there since the test was written.
- **Symptom:** `reactor_busy_test.exs`, "keeps its colours when the text is read from nothing for a syntax error in it":
  "what the test waited for never came", at its wait for four more passes.
- **Cause (verified):** `Geex.BusyParser.during/3` holds JSON's parser for 200 ms, and does the work again with more time
  if the parser came free before the work was done. It checks that after the work, but this work waits, for passes that
  come only while the parser is held. Once it is free the reactor reads the text and stops, so the wait runs out and
  raises, and the second try never comes. With the parser held for 1 ms the test fails the same way, at the same line,
  each time. With every hold in the file that short, 5 of its 7 tests fail, most at an assertion inside the work: that
  raises before the check too (ruby-syntax-verifier).
- **Fix, not made:** `during/3` catches a failed assertion of the work's, and raises it only if the parser was held
  throughout; and the waits inside the work end when the parser comes free, so that a second try isn't 30 s away.

## BUG-79 — A named pipe called `.gitignore` keeps the tree waiting

- **Status:** open. Found 2026-12-13 by the second session, which tried odd things in a project. In every release.
- **Symptom:** with a named pipe (`mkfifo`) where git reads a file of its own, as `.gitignore`, the tree says
  "reading…" for good, and `git status` in a terminal waits as well. After geex is closed one git is left, waiting.
- **Cause (verified):** git opens the pipe and waits for somebody to write to it. The tree's reader waits for git.
- **Recommended fix:** a limit on how long geex waits for its git, with the git ended and the reason said. It
  takes someone to make such a pipe, and a clone can't bring one.

---

## BUG-74 — A submodule's folder isn't in the tree

- **Status:** open. Found 2026-12-13, while the tree's colours were compared with what git says. In every
  release.
- **Symptom:** in a project with a git submodule, the submodule's folder isn't in the tree, `Alt+F` doesn't
  offer what is in it, and a project search doesn't look there. A file in it opens by its path, and geex
  started in that folder shows it as a project of its own.
- **Cause (verified):** `git ls-files` names a submodule once, as a whole: what it holds is another
  repository's. The tree keeps a name that is a file or a link to a folder, and this is a folder.
- **Recommended fix:** show it as a linked folder has been since BUG-24: listed from the disk a level at a time,
  when it is opened. The finder and the search would go on without it, as they do with a link.
- **Ruled out:** having git list them all (`ls-files --recurse-submodules`). It refuses to together with
  untracked files.

---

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
