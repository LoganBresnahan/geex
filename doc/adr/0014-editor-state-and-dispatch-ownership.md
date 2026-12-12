# ADR-0014: Editor-state & dispatch ownership

- **Status:** Accepted
- **Date:** 2026-06-03
- **Refines:** [ADR-0003](0003-one-shared-path.md)
- **Amended:** 2026-12-11 (the pure layer is a module of its own, and a test holds it pure; a
  frame is drawn from values, by modules the same test holds)

## Context

v0.1 shipped `Geex.Dispatch.run(command, doc)` — the dispatchable "world" was a
`Doc`. A vision-alignment audit (2026-06-03) found this contradicts the design's own
commands: `copy` needs the clipboard, insert-at-cursor needs the cursor. A Doc-only
contract would force those commands to bypass the one dispatcher — breaking the
load-bearing invariant ([ADR-0003](0003-one-shared-path.md)) — or be re-typed. The
audit also surfaced that the docs canonically promise `Geex.Dispatch.run/1` (resolve
the active buffer) while only a pure `run/3` exists.

## Decision

1. **`EditorState` is the recorded, replayable, buffer-scoped state** the pure runner
   operates on. Today ≈ `{doc}`; it grows to `{doc, marks, …}` as real recorded buffer
   state appears. A command's pure runner becomes `run(command, %EditorState{}) ->
   {:ok, state} | {:error, reason}` (widening v0.1's `run(command, doc)`).
2. **Cursor / selection / scroll are view-local and ephemeral** — NOT commands, NOT in
   the undo history. Navigation updates `View` directly. A cursor-relative edit
   **resolves the cursor into absolute coordinates and bakes them into the command** at
   dispatch — *a command is self-contained absolute data by dispatch time*. This keeps
   replay deterministic and the history pure-edits. (The LLM never navigates — it edits
   by coordinate — so the shared path is precisely the edit vocabulary.)
3. **Two dispatch layers.** The public **`Geex.Dispatch.run/1`** takes a
   provenance-stamped `%Command{}` (the transport stamps it via `put_provenance` —
   mcp-ai-integration.md §4), then **gather → pure run → scatter + record**: gather the
   `EditorState` from its owner, call the pure per-command `run/2`, scatter the new
   state back, append the command to the buffer's single history. The per-command
   `run/2` is the pure inner layer; v0.1's `run/3` is its transitional form.

The **`Geex.Buffer` process owns the `EditorState` and the one undo history**.
`Geex.Session` owns only cross-buffer / global state (the active-buffer pointer, the
minibuffer input being typed).

## Consequences

- One-path / one-history holds for **edits**; navigation is a separate, cheaper,
  non-recorded view concern ([ADR-0003](0003-one-shared-path.md) tightened to "every
  edit", not "all input").
- Replay stays deterministic: commands carry resolved absolute data (cursor/clipboard
  snapshotted in), so the runner and `replay/2` stay pure; only `run/1`'s gather/scatter
  is impure.
- Distributed state is handled by gather/scatter **in `run/1`**, not by spreading the
  runner across processes — the audit's hardest concern, resolved.
- Per-pane independent cursors (v0.3) work, because cursors are view-local.
- The v0.1 widening is shallow (`dispatch.ex` + the two command bodies; the macro is
  untouched) — do it **before** more Doc-typed commands accrete.
- The clipboard is deliberately **not** in `EditorState` — see
  [ADR-0015](0015-clipboard-subsystem.md).

## Amendment — 2026-12-11: the two layers are two modules, and a test holds the pure one

**Context.** Decision 3's two layers lived in one module. `Geex.Dispatch` held the pure
`apply_command/2` and `replay/2`, and the public `run/1`, which calls `Geex.Session` and
`Geex.Buffer`. So `Geex.History` and `Geex.Blame`, pure values both, depended through it on the
processes that own them: 18 modules in one dependency cycle, the ledger, the reconciler and the
highlighter among them. Nothing impure ran in a replay, but nothing would have said so if it had:
invariant 3 was held by review.

**Decision.**

1. **`Geex.Runner` is the pure layer**: `apply_command/2` and `replay/2`, unchanged. It is the
   "runner" this ADR already names. **`Geex.Dispatch` keeps the door**, `run/2` and `run_on/3`, the
   name [ADR-0003](0003-one-shared-path.md) and every caller's docs use. An older ADR's
   `Dispatch.apply_command/2` or `Dispatch.replay/2` is the runner's function of that name.
2. **A pure module reaches no process, clock, file or random number, however far its calls
   lead.** `test/geex/purity_test.exs` reads the compiled code of the core invariant 3 names, of
   every command, and of the other modules documented as pure, and of every geex module they call.
   What they may call outside geex is a list of modules and functions that only work out a value;
   anything else fails, named with the way there (`Geex.History > Geex.Dispatch > Geex.Session
   calls GenServer.call/2`). A new kind of call is added to the list on purpose, or not at all.
3. **The unit is the module, not the function.** A check that followed single functions would have
   passed before this change: `apply_command/2` itself never touched a process. Holding whole
   modules to it is what keeps the layers apart.

**Consequences.**

- The cycle is 11 modules now (`mix xref graph --format cycles`). `Blame`, `History`, `Revert`,
  `Dispatch` and `Session` left it, and the highlight reactor with its supervisor is a cycle of
  its own.
- The test names its exceptions, each for one module. `Geex.Ascii` and `Geex.Shell.Text` keep
  their compiled patterns in `:persistent_term` (BUG-36): a constant, the same whenever it is
  read. The runner calls a command's `run/2`, and `Geex.MCP.Schema` its `__command__/0` and
  `__fields__/0`, on a module known only when it runs: every command module is checked itself.
- `Geex.Revert` and `Geex.Replace` build stamped commands, so they read the clock for `meta.at`
  and aren't on the list. Their docs say so now.
- The reader (`Geex.Calls`, test support) reads the compiled abstract code, not the import table,
  which doesn't list a captured function (`&File.read/1`) or a `receive`. The network test
  ([ADR-0040](0040-bare-geex-and-the-catalog.md) §3: only `Geex.Install` makes a request) read import
  tables, so a captured `&:httpc.request/1` would have passed it. It uses the same reader now.

## Amendment — 2026-12-11: a frame is drawn from values

**Context.** Drawing was 1,500 lines of `Geex.Loop` with the reads it needs mixed in: the current
buffer, each pane's text, each tab's file, who wrote the lines, the highlighting. What a frame
shows could be checked only with an editor running, and one frame asked for the same thing more
than once.

**Decision.**

1. **The loop reads, `Geex.Loop.Frame` draws.** For each frame the loop makes one
   `Geex.Loop.Reads`, all a frame needs besides the loop's own state, and `Frame.draw/2` gives the
   screen, the hardware cursor, and the state with where each pane and list scrolled to. A drawing
   function that needs something new gets it there; it never asks a process.
2. **`test/geex/purity_test.exs` holds the drawing to that**, by function where it holds the core
   by module: the drawing asks `Geex.Theme` for a colour, and that module can read theme files too.
3. **Two reads are functions in `Reads`**, the highlighting and who wrote the lines: what is shown
   depends on how far a pane scrolled, which only drawing it works out
   ([ADR-0035](0035-the-loop-never-waits.md): a frame copies a screen's worth, not the file's).

**Consequences.**

- A frame can be drawn in a test with nothing running. Two laws hold for any state
  ([ADR-0044](0044-property-tests-with-stream-data.md)): drawing what was just drawn changes
  nothing, and no wide glyph is cut in half.
- A frame asks other processes for 13 things where it asked for 21 (one pane, five tabs), and for
  15 where it asked for 26 (two panes).
- A key still changes the state in `Geex.Loop`, and the settings view draws itself
  (`Geex.Loop.Settings`).
- Older docs name the moved functions by the loop: `Loop.cursor_xy/4`, `scroll_for/4` and
  `line_count/1` are `Geex.Loop.Viewport`'s, `Loop.max_line_width/2` is `Geex.Loop.Extent`'s, and
  `Loop.agent_marks/5` is `Geex.Loop.TextPane`'s.

## See

[vision.md](../vision.md) §1–2, [mcp-ai-integration.md](../mcp-ai-integration.md)
§2 / §3a / §4, [ADR-0002](0002-commands-as-values.md),
[ADR-0003](0003-one-shared-path.md), [ADR-0005](0005-provenance-on-every-command.md),
[ADR-0015](0015-clipboard-subsystem.md).
