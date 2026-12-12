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
