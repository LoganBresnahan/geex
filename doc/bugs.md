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

## BUG-68 — A release doesn't carry the licences of what is in it

- **Status:** open. Found 2026-12-12, while 0.10.0 was being published. The public 0.9.0 is the same.
- **Symptom:** nothing you see as geex runs. But its tarball holds no licence at all: not geex's own `LICENSE`
  and `NOTICE`, nor those of what it ships: Erlang/OTP and Elixir; OpenSSL and, on Linux, ncurses, both linked
  in; the Hex packages; and the Rust crates in the highlighter's library, tree-sitter and wasmtime among them.
  Most of those licences ask that their text go with a copy.
- **Cause (verified):** `mix release` copies an application's compiled code and its `priv`, and geex's own
  steps add the launcher, `install.sh` and the captAInHook payload. Nothing gathers licences.
- **Recommended fix:** a release step that puts them all in one folder. geex's are in the repo, most of the Hex
  packages carry theirs, and those of OTP, Elixir, OpenSSL and ncurses come with the sources
  `rel/build-runtime.sh` downloads. The 150 or so crates need a tool that lists them, such as `cargo about`: a
  new build dependency, so the maintainer's call.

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
