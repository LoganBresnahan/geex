# geex — Roadmap

Project-level stages, spanning the **editor core** and the **AI layer**. This is the
wide view; the AI-layer detail lives in [mcp-ai-integration.md](mcp-ai-integration.md)
§12, and the rationale for each call is in [adr/](adr/).

Guiding rule (from [vision.md](vision.md)): **build the *world* well; the *brain* is
bring-your-own.** The load-bearing early work is the command system — get it right and
undo, replay, collab, provenance, MCP export, and the dogfood loop all fall out of it.

---

## Where we are

**Current (2026-12-12):** 2021 tests + 90 properties + 248 doctests green, `--warnings-as-errors`
clean, under Elixir 1.20.5; 0.9.0 is the latest release, naming the catalog's `catalog-v4`. **2026-10-18:** geex and `tree_sitter_wasm` are Apache-2.0 ([LICENSE](../LICENSE), [NOTICE](../NOTICE)). In flight: geex ships bare, with grammars and themes from a catalog (item 12 of the command-surface track, [adr/0040](adr/0040-bare-geex-and-the-catalog.md)). geex installs as a local binary: `mix geex.deploy` builds it with Burrito and links `~/.local/bin/geex` ([adr/0036](adr/0036-installed-binary.md)). **2026-10-19:** Burrito is gone; a release is a tarball per target with its own OTP, installed by `install.sh` (`curl … | sh`), and `mix geex.deploy` installs a local build the same way (item 13, [adr/0041](adr/0041-release-without-burrito.md)). Later that day: files are created, deleted and renamed from the TUI, by typed verbs and the tree's `a`/`d`/`r` (item 14); shell commands run from the minibuffer (`!`, `!!`, `|`, item 15); both ship in 0.3.4. From 0.3.5 the captAInHook payload ships in each release, linked at `~/.local/share/geex/integrations/geex-attest.sh` (ADR-0041's amendment). **2026-11-06:** a read-only markdown preview (item 16, [adr/0043](adr/0043-markdown-preview.md)): `Alt+Shift+P` opens a markdown file's rendered preview beside it, re-rendered when the file on disk changes; it needs the `markdown_inline` companion grammar, published in `catalog-v3`. Merged to main after the maintainer's look and released in 0.4.0; 1314 tests + 116 doctests green. **2026-11-09:** property tests with StreamData (item 17, [adr/0044](adr/0044-property-tests-with-stream-data.md)): slice 1 moved six seeded loops over to generated, shrinking cases; slice 2 covered the attestation path and found and fixed BUG-8 (an attestation missed a group's undone hunks); slice 3 covered addressing and the parse round-trip; a verify pass completed BUG-8's fix and strengthened three properties, and found BUG-9, fixed the same day; 1313 tests + 19 properties + 118 doctests green. Later that day, on the branch `editor-comfort`: the maintainer's editor-comfort list (item 18): typing over a selection, `[+]` that follows the text, the output pane's handle, a final newline on save, a scrolling tab bar, `Alt+Y`'s Commands tab, the tab size (fixing BUG-10), resizing from the keyboard, and the last session brought back; 1370 tests + 22 properties + 130 doctests green; merged to main after geex-d3's verify and the maintainer's OK. Then the typing assists (item 19, [adr/0045](adr/0045-typing-assists.md)): pairs closed as you type them (VS Code's rule for stepping over), Enter keeping the indent, an "Indent with" setting, bracketed paste, and BUG-11 (input deaf after a byte that isn't UTF-8) fixed; 1418 tests + 27 properties + 143 doctests green, merged after three geex-d3 passes. All three items released in 0.5.0. **2026-11-11:** keys you can move (item 20,
[adr/0047](adr/0047-every-key-runs-a-named-command.md)), merged after three mod-verify passes: `Alt+Shift+W/A/S/D`
stop resizing, and every key runs a named command from one table of bindings, typed in `Alt+M`.
Then the palette ranks a good name match, then the key the query names, then the loose matches
([adr/0048](adr/0048-the-palette-ranks-names-keys-then-loose.md)), and the default keys moved to
IJKL ([adr/0049](adr/0049-ijkl-default-keys.md)), each merged after mod-verify's review.
**2026-11-12:** Tab indents a selection and Shift+Tab un-indents
([adr/0050](adr/0050-tab-indents-a-selection-shift-tab-unindents.md)), the panes go both ways on
`Alt+<`/`Alt+>` with the digits left free ([adr/0051](adr/0051-panes-on-alt-angle-brackets-digits-free.md)),
and the editing keys (duplicate, select a character, word or line, the matching bracket,
comments, moving lines and text, [adr/0052](adr/0052-editing-keys.md)), merged after four
mod-verify passes; 1531 tests + 38 properties + 169 doctests green. Later that day: undo by
step ([adr/0031](adr/0031-undo-redo-history-operations.md)'s amendment), trim trailing whitespace on
save ([adr/0054](adr/0054-trim-trailing-whitespace-on-save.md)), long lines costing their screen
(BUG-12, BUG-13, [adr/0035](adr/0035-the-loop-never-waits.md)'s amendment), no crash on an invalid
byte or an undone MCP edit (BUG-14, BUG-15), and the shared property generators widened
([adr/0044](adr/0044-property-tests-with-stream-data.md)'s amendment), each merged after
mod-verify's review; 1583 tests + 54 properties + 183 doctests green. All of 2026-11-11 and
2026-11-12 released in 0.6.0. Search ([adr/0053](adr/0053-search.md), accepted) and remapping are
next. **2026-11-13:** search merged to main (released in 0.7.0 with the hyphenated names that follow); then every command name of more than one word took
hyphens and an argument comes after a space (`search-all needle`, `tab 3`), and a line `Alt+M`
doesn't know says so ([adr/0047](adr/0047-every-key-runs-a-named-command.md)'s amendment). Later
that day, after the 0.7.0 tag: Home and End go to the top and the bottom, and the motion cluster
and Delete work in the minibuffer ([adr/0049](adr/0049-ijkl-default-keys.md)); Enter on a `tsc`
error's `path(line,col)` in the output pane opens it ([adr/0042](adr/0042-shell-commands.md)); each
agent session gets its own colour in the gutter and the edits pane
([adr/0032](adr/0032-listener-first-agent-integration.md)); and `replace`, `replace-all` and
`save-all`, one undo step per file, the changed files left unsaved
([adr/0053](adr/0053-search.md)'s amendment). **2026-11-15 to 2026-11-18:** a save runs off the
key loop (item 9, [adr/0035](adr/0035-the-loop-never-waits.md)'s amendments): edits typed during a
save land and stay unsaved, and a quit waits for the save and names unsaved edits; the first quit
warns and the second leaves, and closing the terminal lets a save finish
([adr/0036](adr/0036-installed-binary.md)); a stop that hangs on a disk ends within 10 s (BUG-21);
the user's files go through `Geex.Disk`, without OTP's file server, and a FIFO is never opened
(BUG-22); BUG-16, BUG-18, BUG-19, BUG-20 and BUG-23 are fixed; each of these branches merged
after mod-verify's review. **2026-11-19 to 2026-11-23:** an agent's Bash changes credited "while"
and every revert showing what it takes back ([adr/0032](adr/0032-listener-first-agent-integration.md)'s
and [adr/0033](adr/0033-durable-ledger.md)'s amendments); symlinks and dot folders in the file tree,
a linked folder listed one level at a time (BUG-24, BUG-25,
[adr/0034](adr/0034-panes-tree-edits-hold.md)'s amendment); checks on save
([adr/0055](adr/0055-checks-on-save.md)) parked, and in its place the output pane's locations drawn
as links, a click opening one and `Alt+N` stepping them, resolved off the key loop (item 24,
[adr/0042](adr/0042-shell-commands.md)'s amendment, fixing BUG-26), each merged after review. Everything since the 0.7.0 tag is released in 0.8.0. **2026-12-07:** a
background under TypeScript-only syntax (item 25, [adr/0056](adr/0056-a-background-under-typescript-only-syntax.md)),
merged after the maintainer's look and released in 0.9.0 (2026-12-08), with the catalog's
`catalog-v4` (Birds of Paradise's purple selection; TypeScript colours for Kanagawa and Tokyo
Night). Since the
narrative below: the interactive TUI loop, highlighting, selection + clipboard, undo/redo, the
minibuffer's typed verbs, grid mode (human + agent halves) and the command palette all shipped.
**Direction changed on 2026-10-14 ([adr/0032](adr/0032-listener-first-agent-integration.md)):**
the MCP door is frozen; v0.5 is now the **ledger track** (reconcile as the primary agent path,
attested by captAInHook). Items 1–7 are built (item 5's display; item 6 the durable ledger, ADR-0033; item 7 panes, the file tree, the edits pane and holding open buffers, ADR-0034). Next is the maintainer's UI-testing review of the parked decisions (command-surface items 7–8; item 9 parks the slow work still in the key loop, [adr/0035](adr/0035-the-loop-never-waits.md)); the command-surface track at the
end of this file continues alongside it, since editor comfort is the other half of the point. The reconcile watcher is
now shown live against a real `inotify` backend. (Test counts quoted further down are as of their
own dates.)

The command system is built **and wired into the running app** (ADR-0014). The
dispatch "world" is `Geex.EditorState` (today `{doc}`); a command's pure runner is
`run(command, %EditorState{})`. `Geex.Runner` is the pure inner layer
(`apply_command/2` + deterministic `replay/2`) and `Geex.Dispatch` the public `run/1` (resolve
active buffer → gather → apply → scatter → record). `Geex.Buffer` owns the `EditorState` + the
one undo history and exposes the read-only `snapshot/1` / `get_text/1` / `history/1`
surface; `Geex.Session` owns the active-buffer pointer + the view-local cursor and
exposes `snapshot/0` (§15b). `Geex.CommandRegistry` (seeded with `Insert`/`Delete`) is in
the supervision tree. The macro (`Geex.Command`), `Command.{Meta,Field,Type}`,
`Geex.Buffer.Doc`, the virtual screen (`Cell`/`Screen`/`Renderer`/`Rect`), `TerminalIO`,
and `Input.Parser` round it out, plus the §15c-ii golden-pair cassette
([test/geex/cassette_test.exs](../test/geex/cassette_test.exs)) — the v0.1 replay exit
criterion, proven with no LLM.

**The MCP layer (Direction A) is now building:** `Geex.MCP.Schema` (field-spec →
JSON-Schema tool descriptors, the §3a/§4 free projection), `Geex.MCP.Protocol`
(pure `handle_line/1` — JSON-RPC envelope, `initialize`/`tools/list`/`tools/call`/`ping`,
provenance via `Dispatch.run/1`, version 2025-11-25), and `Geex.MCP.HTTP` (the **loopback
Streamable HTTP transport** — a Bandit/Plug listener bound to `127.0.0.1`, feature-gated by
`start_http_mcp`). A real harness can connect over loopback HTTP and edit the live buffer
with provenance — dogfood == production ([adr/0018](adr/0018-mcp-transport-streamable-http.md)).
Edit coverage now includes a range `replace` ([test/geex/buffer/doc_test.exs](../test/geex/buffer/doc_test.exs)),
`Geex.Buffer` has **file I/O** (load-on-open + `save/1`), and the **file lifecycle +
multi-buffer + MCP operation tools** are built: `Geex.Session.open_file/1` (find-or-start a
path-registered buffer, make it active), and a third MCP tool category — `open_file`/`save_file`
**operation tools** ([Geex.MCP.Operations](../lib/geex/mcp/operations.ex)) that act on
`Session`/disk and are **not** recorded as edits ([adr/0019](adr/0019-file-lifecycle-and-operation-tools.md)).
`tools/call` routes by category and `tools/list` merges all three. A real harness can now
**open, edit, and save real files on disk** over loopback. The **reconcile floor** is built
too ([adr/0017](adr/0017-reconcile-file-watch.md)): `Geex.Reconcile` watches each open
buffer's backing file (the `:file_system` watcher) and replays out-of-band disk writes as
`:external`-tagged `%Command{}`s into the one undo history, with content-comparison
echo-suppression — Rung 0, the always-on honest floor under every enforcement rung. **Deps:**
Bandit + Plug (HTTP), `:file_system` (watcher); JSON + diffing stay built-in. **212 tests +
8 doctests green.** What's verified by hand is logged in [testing.md](testing.md).

The file layer is now complete: the **diff / search-replace `edit` tool** is built
([Geex.Commands.Edit](../lib/geex/commands/edit.ex) + the pure
[Geex.Edit.Resolve](../lib/geex/edit/resolve.ex), [adr/0020](adr/0020-diff-edit-tool.md),
[research](research/diff-edit-tool.md)). An LLM edits by quoting old text → new text; geex
resolves it (exact-unique, then whitespace-normalized window + reindent; refuse-never-guess,
stricter than DeepSeek-Moby) and compiles each block to the `replace` primitive as **one
atomic command** (all-or-nothing). **251 tests + 8 doctests green.** The v0.5 MCP write
surface — edit tools (`insert`/`delete`/`replace`/`edit`), the read snapshot, and the
operation tools (`open_file`/`save_file`) — is in place.

Cursor-relative resolution and the `Geex.Clipboard` subsystem are designed
([adr/0014](adr/0014-editor-state-and-dispatch-ownership.md),
[adr/0015](adr/0015-clipboard-subsystem.md)) but deferred to their first real consumer
(interactive TUI typing; copy/cut/paste) per the named-consumer rule.

The v0.5 AI-layer shape is also now decided: how geex works with pre-built harnesses
(per-harness presets + the enforcement ladder, [adr/0016](adr/0016-external-harness-integration.md)),
the honest reconcile floor ([adr/0017](adr/0017-reconcile-file-watch.md)), and the MCP
transport (loopback Streamable HTTP, dogfood == production,
[adr/0018](adr/0018-mcp-transport-streamable-http.md)) — the OS-sandbox enforced rung is
smoke-tested ([evidence](evidence/rung2-sandbox-smoke/)).

---

## v0.1 — The command system + a usable TUI (the foundation)

**Goal:** one path exists, and a human can edit a buffer in the terminal.

Ships:
- **`Geex.Command` macro** → struct + runner + help + the serialization-neutral
  **field-spec** ([adr/0004](adr/0004-neutral-field-spec.md)).
- **`parse/1`** (one parser; minibuffer + future MCP args share it), **`CommandRegistry`**,
  **`Geex.Dispatch.run/1`** — the single shared path ([adr/0003](adr/0003-one-shared-path.md)).
- **`%Command.Meta{}`** provenance (`actor` / `at` / `prompt_hash` / `origin`) from day
  one ([adr/0005](adr/0005-provenance-on-every-command.md)).
- **`Buffer`** real edit ops + a read-only query surface (`get_text/1`, `Session.snapshot/0`).
- **Minibuffer** + TUI editing on `prim_tty` (the human consumer of commands).

Exit criteria: a human edits a buffer through `%Command{}`s into one undo history; the
`%Command{}`-sequence cassette (§15c-ii) replays deterministically in CI — **free,
no LLM** — proving the replay property before any AI work.

## v0.2 — Command coverage + the MCP projection

**Goal:** the command set is rich, and it can be *projected* without new machinery.

Ships:
- Real editing command coverage (motion, edit, clipboard `cut a1-b5`, etc.).
- **MCP tool export** — `tools/list` + the field-spec→JSON-Schema renderer
  ([adr/0004](adr/0004-neutral-field-spec.md)). Free once the macro emits the neutral spec.
- Property tests + Dialyzer for the round-trip and (soon) the JSON-RPC envelope (§15a).

Exit criteria: every command auto-exports as an MCP tool schema with no hand-sync.

## v0.5 — The ledger: agents edit natively, geex records, captAInHook attributes

**Redefined 2026-10-14 by [adr/0032](adr/0032-listener-first-agent-integration.md).** The
original v0.5 headline (the agent edits *through* geex over MCP, steered there by a preset) is
**frozen**: it works and stays tested, but it's no longer the plan. **Goal now:** whatever an
agent writes with its own native tools lands in geex's one undo history as reviewable,
undoable hunks, attributed to the harness, session and tool call by a captAInHook payload.

The ledger track, in order (each builds on the one before):

1. **Line-level reconcile diffs** — **built 2026-10-14**: `Geex.Edit.LineDiff` (myers over
   lines → bottom-up `replace` spans, verified to reproduce the disk bytes or fall back to one
   whole-text replace), `Buffer.dispatch_group/2` (all-or-nothing, one history entry per hunk,
   one change notification), each reconcile stamped `meta.reconcile = %{group, before_sha256,
   sha256}` (baseline and new disk bytes, 64 lowercase hex), and
   the per-path quiet period (`settle_ms`, default 50, 0 under test). Live-verified: a native
   Claude Code `Write` touching two lines appeared live as two hunks; `Alt+Z` undid them one
   at a time. Original plan: replace the whole-buffer `replace` with a myers line diff →
   one minimal `replace` per hunk, dispatched as one atomic group, so undoing an agent's
   change undoes *that hunk*, not the file. (Pairs with ADR-0020's diff work; pure, so
   table-testable.) **Plus write completion** (ADR-0032 amendment item 4): a per-path quiet
   period before diffing, so a mid-write read never lands as a half-edit hunk (`file_system`
   reports `MODIFY` and `CLOSE_WRITE` as the same `:modified` event).
2. **Conflict UX** — **built 2026-10-14** (ADR-0032 step-b amendment): a three-way merge
   (`Geex.Edit.Merge`) — disk hunks always land, your non-overlapping unsaved hunks are kept
   (still dirty), an overlapping one takes disk with a status-line notice and stays one undo
   away; applied with `expect_seq` (stale snapshot → retry). Original plan: decide
   and build the merge/prompt (non-overlapping hunks merge; overlapping ones ask), plus
   deletion handling and burst coalescing.
3. **Attestation intake** — **built 2026-10-14** (live-verified both orders; see testing.md).
   `Buffer.attest/2` (a history operation, ADR-0031-style)
   upgrades the buffer's **newest reconcile group**, whole and once, from `:external` to
   `{:agent, %{harness, session, …}}`, only when **both** the attestation's `before` and
   `sha256` equal the group's `before_sha256` and `sha256` (stamped since step 1). That one
   rule covers coalesced writes, no-op writes and stale entries (ADR-0032's later amendment).
   **Attestation-first is the primary path:** Claude Code writes atomically and reconcile waits
   out the quiet period, so an early attestation waits in a bounded **pending table** keyed
   (path, sha256), consumed by the matching group. `POST /attest` on the loopback listener,
   now started in TUI mode too; hashes must be 64 lowercase hex, and anything else is rejected
   with a 400. A `0600` discovery file (URL + token + pid) under `$XDG_RUNTIME_DIR/geex/`,
   removed on clean exit.
4. **The captAInHook payload** — **built 2026-10-15** (ADR-0032 step-d amendment):
   `integrations/captainhook/geex-attest.sh`, a fail-open `post-tool-use` oneshot handler the
   user registers in `~/.captainHook/handlers.json`; captAInHook itself stays unaware of geex.
   It attests only `Write` / `Edit` / `NotebookEdit` from `claude-code` (anything else sends
   nothing), parses with `jq`, sends `before` = sha256 of `originalFile` / `original_file` and
   `sha256` = sha256 of the disk, plus `prompt_id` (turn) and `tool_use_id`, and POSTs to every
   live discovery entry in parallel before exiting. A **CRLF** file matches because reconcile
   also stamps `before_sha256_lf` (the baseline with `\r\n` as `\n`, how Claude Code reports
   it). Tested against captAInHook's real envelopes (`test/fixtures/claude-code/`, from
   `3ddb467`). **From 0.3.5** each release carries it, and install.sh links the current
   version's copy at `~/.local/share/geex/integrations/geex-attest.sh`, the path to register
   (ADR-0041's 2026-10-19 amendment).
5. **Surfacing in the TUI** — **display built 2026-10-15** (ADR-0032 step-e amendment): a `▌`
   gutter mark on each line an agent last wrote, and `✎ <harness>/<session8> · turn …` on the
   status line for the line under the cursor, both derived from `Geex.Blame` (a per-line
   `git blame` over the one history: shifts with edits, cleared by undo, relabelled on a late
   attestation). Shell and other unattested writes stay unmarked. Undo of a specific agent hunk
   without touching your own later edits shipped as the forward revert of item 6, step 3.
6. **The durable ledger** ([adr/0033](adr/0033-durable-ledger.md), accepted 2026-10-15): an
   append-only JSONL history log per file in `~/.local/state/geex/ledger/`, so quitting or a
   crash loses nothing. Reopening restores history, blame and unsaved edits when the disk
   matches the replayed synced hash, and otherwise records an `:external` gap. Build order:
   (1) extract the pure `Geex.History` (no behavior change) — **built 2026-10-15**; (2) the ledger codec, write path and
   restore — **built 2026-10-15**; (2b) the hash-only spool that credits agent edits made while a file isn't open — **built 2026-10-15**
   (single writes and same-session runs); (3) per-agent revert (`revert` on `Alt+R` since ADR-0049, first `Alt+U`;
   `revert-call` on `Alt+Shift+R` since ADR-0051; refused when your later edits overlap) — **built 2026-10-15**; (4) `mix geex.ledger compact` /
   `forget` / `list` — **built 2026-10-15**. All of ADR-0033 is built.
7. **Panes, the file tree, the edits pane, and holding open buffers**
   ([adr/0034](adr/0034-panes-tree-edits-hold.md), accepted 2026-10-15). An open buffer no
   longer changes when its file does. It is marked "behind disk" and fast-forwards on demand
   (`Alt+D` since ADR-0049; first `Alt+L`, then `Alt+J` by ADR-0037; `fast-forward`; or Enter on its "disk is newer" row). Agent writes it holds are
   credited at the fast-forward by the spool's chain rule. A dirty buffer, and a save of a buffer
   that is behind, merge with `git merge-file`: conflicts become markers in the buffer, and a
   conflicting merge doesn't write. Panes are a tree (git's file list, rooted at the path's git
   top level) · editor · edits pane (file · who · when). Build order: (1) the hold,
   fast-forward, the git merge and save-while-behind — **built 2026-10-15**; (2) more than one
   buffer (`open`, `buffers`, `close`, a cursor and scroll per buffer) — **built 2026-10-15**;
   (3) `Geex.Layout`, panes and `Alt+O` (moved here from step 2: their first consumer) with the
   edits pane — **built 2026-10-15**; (4) the file tree — **built 2026-10-15**; (5)
   `user_modified` ("edited by you") — **built 2026-10-15**. All of ADR-0034 is built. The follow pane in the first draft was dropped.
   **The edits list kept across restarts** — **built 2026-10-18** (ADR-0034's amendment, the
   maintainer's yes to the coordinator session's proposal): `~/.local/state/geex/edits.jsonl`,
   earlier rows under a divider. Later, maybe: a backfill from captAInHook's log for edits made
   while no geex ran.

Exit criteria: with captAInHook installed and the payload registered, an agent session
(Claude Code first) edits a file open in geex with its **native** tools; each change appears
live in the edits pane and lands as a hunk attributed to that session when you fast-forward
(ADR-0034); a shell write appears as `:external`; any of
them can be undone individually; replay still reproduces the state.

### What v0.5 shipped before the redefinition (Direction A — now frozen)

- **`Geex.MCP.{Protocol,Dispatch,…}`** — the transport-agnostic protocol core first
  (`handle_line/1`, `tools/list` from the field-spec, `tools/call → Dispatch.run/1`,
  provenance), the pharos-ported pure-`handle_line` discipline
  ([adr/0006](adr/0006-elixir-not-gleam.md)), feature-gated (default-off).
- **Loopback Streamable HTTP transport (the live dogfood)** served from `geex --serve`
  (`Bandit`+`Plug` — geex's first dep); a real harness *connects* and edits land in the
  live session ([adr/0018](adr/0018-mcp-transport-streamable-http.md)). stdio is demoted
  to a hermetic CI/conformance harness.
- **File lifecycle + operation tools (done)** — `Geex.Buffer` load/save, multi-buffer +
  path addressing (`Session.open_file/1`, path-registered buffers), and MCP **operation
  tools** (`open_file`/`save_file` — a third tool category; not recorded as edits,
  [adr/0019](adr/0019-file-lifecycle-and-operation-tools.md)).
- **The `edit` (diff / search-replace) tool (done)** — harness-ergonomic editing that
  compiles to the `replace` primitive as one atomic command (ports DeepSeek-Moby's tiered
  matcher, stricter — refuse-never-guess, [adr/0020](adr/0020-diff-edit-tool.md)).
- **The reconcile floor (done)** — `Geex.Reconcile` (the `:file_system` watcher;
  out-of-band disk writes → `%Command{}` tagged `:external`, never silent; echo-suppressed
  by content comparison) ([adr/0017](adr/0017-reconcile-file-watch.md)).
- **Per-harness presets + the serve switch (done; Claude Code flagship)** — `mix geex.serve`
  (`GEEX_SERVE=1` via `config/runtime.exs`) brings up the loopback MCP listener, and
  `presets/claude-code/` ships the **Rung 1** preset — an `.mcp.json` pointing the harness at
  geex plus a `permissions.deny` of its structured writers
  ([adr/0016](adr/0016-external-harness-integration.md), advisory-by-cooperation; shell writes
  stay Rung 0's job). Verified end-to-end *over the wire*: an external `curl` client did
  `initialize → tools/list → open_file → insert → save_file` against a running geex and the
  edit landed as a provenance-tagged `%Command{}` on disk ([testing.md](testing.md)). Still
  pending: a live *claude-code-honoring-the-preset* run (vs. the `curl` proof), and the
  other first-class presets (Codex, Gemini, Continue, Roo, OpenCode).
- **MCP-client connection to an external pharos** for LSP — **disk-truth only**; pharos
  is *not bundled* ([adr/0008](adr/0008-pharos-not-bundled.md),
  [adr/0010](adr/0010-disk-truth-lsp-v05.md)). Not started — **deferred off the critical
  path by [adr/0032](adr/0032-listener-first-agent-integration.md)** (pharos serves agents;
  LSP in the human editor is a later nice-to-have).

Original exit criteria (Direction A, frozen): a real harness (claude-code first) connects to the running geex over
loopback HTTP and edits buffers; every edit is a provenance-tagged `%Command{}` in the
live shared undo history; out-of-band writes are reconciled as `:external`; sessions
replay. **Status:** the *connect + edit + provenance + save* clauses are proven live (an
external loopback MCP client; the named-harness-honoring-the-preset run is the open item);
`:external` reconcile is shown live (2026-10-14, once `inotify-tools` was installed on the dev
box: an out-of-band disk write to an open buffer's file was reconciled into the live buffer via
the real watcher — see [testing.md](testing.md)); replay is proven by the §15c cassette (`Runner.replay/2`), not
re-shown in the dogfood.

v0.5 **non-goals** (deferred, [mcp-ai-integration.md](mcp-ai-integration.md) §12):
unsaved-state LSP, WASM extension host, third-party extension API, distributed Erlang,
*remote* HTTP / WS / TLS / multi-client (v0.5 HTTP is **loopback only**), image/resource
content blocks, OS-sandbox *enforced* rung (lean on harnesses' own sandboxes; geex builds
none — [adr/0016](adr/0016-external-harness-integration.md)).

## Post-0.5 — Direction B, extensions, distribution

Each gated on a **named consumer** (the brain/world test, [vision.md](vision.md) §3):

- **Distribution** — *portable releases* ([adr/0041](adr/0041-release-without-burrito.md),
  superseding [adr/0036](adr/0036-installed-binary.md)'s Burrito binary): a tarball per target
  (linux-x64, linux-arm64, darwin-arm64), each built natively in CI with its own OTP, installed
  by `install.sh`. See command-surface item 13.
- **Direction B (geex-calls-LLM)** — in-editor AI features (rename-suggestion,
  commit-message) on the thin `balance_beam` extraction helper; results become
  `%Command{}`s via the §2 composition rule ([adr/0011](adr/0011-direction-b-balance-beam.md)).
  LLM-response cassettes (§15c-i) + eval ride on this.
- **Editor-state contract / pharos co-location (§8)** — only if a feature needs
  unsaved-state answers *and* stdio warmup is a measured bottleneck.
- **Enforcement ladder, upper rungs ([adr/0016](adr/0016-external-harness-integration.md))**
  — Rung 2 *OS-sandbox enforced* config (lean on Codex/Claude Code shipped sandboxes;
  optional geex bubblewrap wrapper for sandbox-less harnesses); Rung 3 *WASI-P2/wasmex*
  for thin geex-authored guests only. Gated on a named consumer.
- **Extension tiers 2–3 (§14)** — wasmex sandbox; Gleam typed extension API — when a
  real (untrusted / third-party) extension author exists.
- **Layers 3–4 (remote)** — distributed-Erlang collab; *remote* HTTP/WS+TLS + multi-client
  — when a remote/browser consumer + security model exist (v0.5 already ships loopback
  HTTP, [adr/0018](adr/0018-mcp-transport-streamable-http.md); the trust gate for remote is
  the work).
- **ACP host / bring-your-own-agent** — a *third* protocol seam alongside the MCP **server**
  (Direction A) and the MCP **client** (pharos): geex as an Agent Client Protocol *editor*,
  spawning an agent subprocess over JSON-RPC ("LSP for agents", Zed's
  [bring-your-own-agent](https://zed.dev/blog/bring-your-own-agent-to-zed)). Gated on a named
  consumer — the proposed first one is **porting DeepSeek Moby** (today the VS Code extension)
  to an ACP agent. Currently an open question in [notes.md](notes.md) "Agent integration";
  *needs an ADR before code.* (Distinct from the already-built Moby *matcher* in the `edit`
  tool, [adr/0020](adr/0020-diff-edit-tool.md).)

---

## The editor-experience layer (highlighting · themes · TUI)

Orthogonal to the AI-layer staging above — this is the *"build the world well"* axis
([vision.md](vision.md)) that makes geex a place a human (and an LLM) actually edits.

**Built:**
- **Highlighter** — tree-sitter on the WASM tier via the standalone `tree_sitter_wasm` NIF;
  emits capture-tagged spans ([adr/0021](adr/0021-capability-connections.md)).
- **The capability reactor** — a per-buffer process that fires highlighting off the command
  stream (async, coalesced, latest-wins) and exposes the overlay
  ([adr/0022](adr/0022-capability-reactor.md)).
- **Themes are data** — native JSON keyed on tree-sitter captures, longest-prefix resolution,
  truecolor SGR + alpha-flatten; Birds of Paradise is the reference, in the catalog since geex
  went bare ([adr/0040](adr/0040-bare-geex-and-the-catalog.md)); a Zed importer reads the
  in-vocabulary ecosystem ([adr/0023](adr/0023-theming-and-extension-loading.md)).
- **The TUI core** — `TerminalIO` (`:prim_tty`, NIF-free) + `Screen`/`Cell`/`Renderer`/`Sgr`
  (cell diff → bytes); extractable but kept in geex for now
  ([adr/0024](adr/0024-tui-core-extractable.md)).
- **Display width** — `Geex.Width` (`:unicode_util`-backed, NIF-free): wide/CJK/emoji glyphs take
  two columns via a lead + continuation cell, zero-width marks take none. Closes the first of
  ADR-0024's "half a toolkit" gaps.
- **The interactive TUI loop** — `Geex.Loop` renders the reactor's overlay each frame against the
  open buffers ([adr/0024](adr/0024-tui-core-extractable.md)), with a line-number gutter, the
  active-line tint, both scroll bars, and the cursor and clipboard consumers
  ([adr/0014](adr/0014-editor-state-and-dispatch-ownership.md),
  [adr/0015](adr/0015-clipboard-subsystem.md)). Its keys, minibuffer, panes, tabs and mouse grew
  in the command-surface track below (the bindings as data,
  [adr/0047](adr/0047-every-key-runs-a-named-command.md); IJKL,
  [adr/0049](adr/0049-ijkl-default-keys.md); the mouse, [adr/0039](adr/0039-mouse.md)). The
  default theme is the terminal's own colours ([adr/0040](adr/0040-bare-geex-and-the-catalog.md)).

**Pending (each gated on its named consumer):**
- **The hand-edited user config** — `~/.config/geex/config.toml`
  ([adr/0025](adr/0025-user-config-layer.md), *Accepted*, unbuilt), read over the `settings.json`
  that `Alt+Y` writes (ADR-0040 §7). Its first consumer was to be checks on save (item 23 of
  the command-surface track, ADR-0055), parked 2026-11-23, so it waits for a consumer again. Choosing a theme and installing grammars and themes no longer
  wait on it (`Alt+Y`, `geex install`, ADR-0040); a grammar from your own path (`[grammars] lang =
  "path.wasm"`, ADR-0023) still does. So do extension paths (`[extensions]`, ADR-0025 §4), which
  wait on extensions themselves (ADR-0009).
- **Colour degradation** — truecolor → 256/16 colours on a terminal without truecolor: nothing
  detects what the terminal supports yet (no `COLORTERM` check), so a theme's truecolor reaches
  every terminal. The default "terminal" theme is the way around it today: its text is in the
  terminal's 16 ANSI colours (only its tints are truecolor: the active line, the selection and a
  search's other matches, blended from the background the terminal reports).

### The command surface & shell (in flight — the minibuffer track)

The minibuffer is built, with its modes: typed commands, grid, the palette, the file finder, the
buffer picker and search (items 2, 4 and 20.5), plus its y/n and path prompts. These are its
steps, ordered by dependency. Shared
design in [adr/0028](adr/0028-editor-shell-and-minibuffer.md) (shell + parity),
[adr/0027](adr/0027-grid-command-addressing.md) (grid + ruler), and
[notes.md](notes.md) "Editing & selection bindings".

1. **The `Selection` primitive** (`%Selection{anchor, active}`) — the shared dependency under
   both the interactive selection (`Alt+S` since ADR-0049, first `Alt+H` highlight mode) and grid
   ranges (declarative); one span, two input surfaces. **Built and live-verified**
   ([adr/0029](adr/0029-selection-primitive.md), *Accepted*): the pure core, the interactive
   wiring (loop selection field, `Alt+S` + `Alt+A` select-all since ADR-0049, first `Alt+H` +
   `Alt+B`, render highlight incl. the multi-line / CRLF cases, Esc clear, `Alt+N` too until
   ADR-0049),
   and clipboard `cut`/`copy`/`paste` (`Alt+X/C/V`) consuming `range/1`. The typed verbs are
   built (`select`, `select-all`, `copy`, `cut`, `paste`: item 2's typed surface), and grid mode's
   `copy`/`cut` take ranges; what remains is a grid range as the selection, item 4's coordinate
   `select`.
2. **The command catalog + the view-action tool category** — **built, first slice**
   ([adr/0030](adr/0030-view-action-tool-category.md), *Accepted*): `Geex.MCP.ViewActions`
   (field-spec → `tools/list`; the fourth `tools/call` route) with **`line`** as the first
   member, and the **typed-verb surface** `Geex.Loop.Verbs` — chords and typed verbs share one
   action vocabulary through the loop's `apply_action` (the parity mechanism); an agent-moved
   cursor now repaints (`{:geex_cursor}` notify). The agent's grid tools (`goto`, `copy`) landed
   as their own category, `Geex.MCP.Grid` (item 4). Remaining: re-basing the rest of the `Verbs`
   table on `Geex.Command.Catalog` (the commands that run as their key does, and the searches,
   resolve through the catalog since ADR-0047 and ADR-0053; the hand-written clauses remain).
   The agent members once planned here (`scroll`, coordinate `select`, undo/redo/paste as tools)
   are frozen with the MCP ([adr/0032](adr/0032-listener-first-agent-integration.md) §5).
3. ~~**Refactor go-to-line through the real system**~~ — **done** (rode item 2): the
   `run_command` hack is deleted; bare `N`, typed `line N`, and `tools/call line` converge on
   `ViewActions.line/1`.
4. **The remaining minibuffer modes** ([adr/0028](adr/0028-editor-shell-and-minibuffer.md) §2):
   - **grid** (`Alt+G`) — **built, first slice** ([adr/0027](adr/0027-grid-command-addressing.md)
     amendment): `Geex.Coord` (`parse`/`to_caret`/`to_span`) + `Width.col_at_display` (the
     display→grapheme cast) + the contextual display-column **ruler** and dotted **grid-line
     overlay**; `copy`/`cut`/`goto` over coordinates, live-verified against a wide glyph.
     The **agent half is built** too (ADR-0027 grid-agent amendment): `Geex.Command.Type`
     `:coord`/`:coord_range` (the same `Coord.parse/1` grammar, resolved as buffer-absolute
     graphemes) + `Geex.MCP.Grid` (`goto`, `copy` onto the shared clipboard ring). Remaining:
     coordinate `select` in grid mode, block/multi ranges, the `cursor_x`-oracle *automated* cast
     test; the agent's `cut` is frozen with the MCP (ADR-0032 §5).
   - **palette** (`Alt+B` since ADR-0049; first `Alt+P`, then `Alt+I` by ADR-0037) — **built**
     (ADR-0028 §3 amendment): `Geex.Fuzzy` + `Geex.Command.Catalog` + the `:palette` minibuffer
     mode with a candidate popup (up and down navigate: `Alt+I`/`Alt+K` since ADR-0049, first
     `Alt+W`/`Alt+S`, or the arrows; Enter runs).
   - **file finder** (`Alt+F` since ADR-0049, first `Alt+O`) — **built 2026-10-17** (ADR-0028's
     2026-10-17 amendment): `Geex.Finder` over the tree's file list, searched off the loop; the
     buffer picker (`buffers`) shipped with ADR-0034.
   - **search** — **built 2026-11-13** as item 20.5 ([adr/0053](adr/0053-search.md), which amends
     ADR-0028's search mode): `Alt+Q`, the match selected as the query is typed; released in 0.7.0.
   - Remaining: path **tab-completion** (where the one `Completion` abstraction, sources per mode,
     would earn its keep).
5. **undo / redo** — **built** ([adr/0031](adr/0031-undo-redo-history-operations.md)): history
   operations on `Alt+Z` / `Alt+Shift+Z` (replay-from-base over the recorded history + the loaded
   `base`, [adr/0014](adr/0014-editor-state-and-dispatch-ownership.md)); a fresh edit clears the
   redo stack, the cursor lands from the returned command, and overlays shift across the revert
   on a byte-footprint diff + monotonic `seq` (the ADR-0031 §5 revision — flicker-free). The
   typed `undo`/`redo` verbs are **built** (item 2's verb surface); insert coalescing is
   deferred polish.
6. **Discharge the parity backlog** ([adr/0028](adr/0028-editor-shell-and-minibuffer.md)
   amendment §2) — **done**: `quit`/`exit` typed verbs, `save` on `Ctrl-O`
   ([adr/0026](adr/0026-terminal-input-model.md)) *and* as a typed verb, the clipboard,
   selection and undo/redo verb twins (all rode item 2), and typed twins for the other operation
   tools: `open` and `close` came with more than one buffer (ledger item 7's step 2, 2026-10-15),
   and `new`, `delete` and `rename` with item 14 (2026-10-19). What they still lack is path
   tab-completion, item 4's remaining.
7. **Special keys awaiting a decision** — *to review during UI testing* (noted 2026-10-15). The
   input parser now reads every terminal control sequence whole (`ebeca5a`, `23a886d`;
   [adr/0026](adr/0026-terminal-input-model.md) is the input model): arrows, Home, End and Delete
   work, and every other special key is **dropped** (never typed as text). Each of these needs a
   decision about what it should do, then a small build:
   *(Checked against the code 2026-11-13: Home, End, Delete and Alt+arrows work in the editor;
   what is still open below says so.)*
   - **Home / End / Delete inside the minibuffer.** **Built 2026-11-13** on `keys-batch`
     ([ADR-0049](adr/0049-ijkl-default-keys.md)'s 2026-11-13 amendment), with the maintainer's
     answers: Home and End became `top` and `bottom` everywhere (a file's first and last line, a
     list's first and last row, a preview's top and bottom; `Alt+H`/`Alt+;` stay the line's ends),
     and the minibuffer takes the whole motion cluster (`Alt+U`/`Alt+O` a word, `Alt+H`/`Alt+;`
     and Home/End its start and end) and Delete.
   - **Page Up / Page Down.** Done for a preview: `page_up` / `page_down` scroll the markdown
     preview (`8ec8604`, 2026-11-06); elsewhere they do nothing (a correction of 2026-11-13's
     first note here, which said they move a screen in the editor; they don't).
   - **Ctrl+Left / Ctrl+Right.** Still open. Likely word motion, which exists as `Alt+U` / `Alt+O`
     (ADR-0049). The parser decodes only Alt's arrow modifier (`ESC [ 1 ; 3 X`); Ctrl's is
     `ESC [ 1 ; 5 C`. Small.
   - **Shift+arrows.** Still open, same parser gap (`ESC [ 1 ; 2 X`). The common convention is
     "extend the selection" (selection exists, `Alt+S`, ADR-0049). Decide whether to adopt it.
     Small to medium.
   - **Alt + a digit or symbol** (`Alt+1` sends `ESC 1`). Done: digits since ADR-0038, symbols as
     they got commands (`Alt+;`, `Alt+<`, `Alt+>`; ADR-0049, ADR-0051).
   - **F-keys, Insert.** Nothing to bind them to yet (no overwrite mode). Leave them dropped until
     something wants one.
   - **The Esc timeout** (40 ms, `Geex.TerminalIO`). Watch for slow remote (SSH) links that split a
     key's bytes past it; the symptom would be a key's tail typed as text.
8. **Attribution ideas awaiting a decision** — *to review during UI testing* (noted 2026-10-15;
   design in [adr/0032](adr/0032-listener-first-agent-integration.md) and
   [adr/0033](adr/0033-durable-ledger.md)). Floated while building the ledger; none is decided:
   - **A mark colour per agent session.** **Built 2026-11-13** on `agent-colours`
     ([ADR-0032](adr/0032-listener-first-agent-integration.md)'s 2026-11-13 amendment), with the
     maintainer's addition: the edits pane's who column in the same colour. The colours are the
     theme's syntax colours (ANSI under the terminal theme), picked by a hash of the session.
   - **Labelling shell writes.** A `sed` or script run through an agent's Bash tool is recorded
     `:external`: the hook sees the command text but has no before/after content to prove what
     it changed. *(2026-11-13: a hash-proved first step is now
     [geex#3](https://github.com/LoganBresnahan/geex/issues/3): a git snapshot before the call and
     a compare after it, sent as the existing attestation; the "while" label below becomes its
     fallback.)* *(2026-11-18: drafted as [ADR-0032](adr/0032-listener-first-agent-integration.md)'s
     amendment, accepted and **built 2026-11-19** on `bash-credit`: hash-proved over the call's
     window, so it too says "while", never "by"; reviewed by mod. Every revert now shows what it
     takes back first, ADR-0033's amendment. Registered on `pre-tool-use` the
     same day, at the maintainer's word, and live with a real Claude Code session through
     captAInHook, testing.md 2026-11-19.)* Proposed: a hook before each Bash call and the existing one after it bracket the
     call in time, and changes to open files in between are labelled "changed **while** session X
     ran `cmd`", never "by", so attribution by timing never claims authorship (ADR-0032's rule).
     Needs a `pre-tool-use` registration in `~/.captainHook/handlers.json`, a new message to geex,
     and an ADR amendment. About the size of ADR-0032 step c.
   - **`revert-call` from a line you rewrote.** It takes back the tool call that last wrote the
     cursor's line, so on a line you've since edited it says "nothing to revert" even when other
     lines of that call are still the agent's. Fine as designed; the alternative is to also look
     at the call's other lines, or offer a picker of recent agent calls.
   - **Credit for two or more agent writes in a row to a CRLF file** (confirmed live by the
     coordinator session, 2026-10-15; already listed as a limitation in ADR-0033 F). A single
     write is credited. A chain isn't: the payload's `before` hashes Claude Code's text with
     `\r\n` turned into `\n`, but its `sha256` hashes the CRLF bytes on disk, so write 2's `before`
     never equals write 1's `sha256`. The chain stays `:external` (a missed credit, never a wrong
     one), whether held (ADR-0034) or reopened. Two fixes:
     - the payload sends an optional `sha256_lf` (the after bytes folded the same one-pass way;
       `sed 's/\r$//'` gets a lone `\r` wrong) and chains link on either hash. This covers held
       and reopened files and stays within message `v: 1`. `perl -0777 -pe 's/\r\n/\n/g'` is
       a byte-exact fold on Linux and macOS (the coordinator checked): `sed -z` is GNU-only and
       `jq` mangles non-UTF-8 bytes;
     - geex records both hashes of each disk text the watcher reads while a buffer is held. This
       needs no payload change but covers held buffers only.
     Small; it matters only for CRLF files.
9. **Slow work still in the key loop** — *parked* ([adr/0035](adr/0035-the-loop-never-waits.md),
   accepted 2026-10-16: the loop never waits on slow work; the tree's reader, `6a6e3df`, is the
   first instance). Move each when a real file makes it measurably slow:
   - **The frame** — **built 2026-10-18** (ADR-0035's amendment): every key cost the whole file
     (323 ms a frame on loop.ex). Paint now walks only the visible rows, and the reactor sends
     only their spans, so a frame is about 10 ms. `test/geex/loop/frame_cost_test.exs` guards
     it.
   - **Save** — **built 2026-11-15** on the branch `save-off-loop` (ADR-0035's 2026-11-15
     amendment, the maintainer's answers): Ctrl-O and `save-all` run in a process of their own, and
     the write runs outside the buffer (`Buffer.begin_write/2` … `end_write/2`, a pending write
     reconcile takes as geex's own, ADR-0017's amendment); edits typed meanwhile land and stay
     unsaved; Ctrl-O again says "still saving"; "saving a.ts…" after 150 ms; `cancel-save` stops a
     save before its write begins and never cuts one short (`Geex.Loop.SaveFlag`); a rename, delete
     or close is refused while a save writes (`Buffer.hold/1`); a quit waits for a save (quit
     again cuts the save short; Esc: stay) and names unsaved edits first ("kept for next time";
     quit again to leave). Written in place, as before. Shutdown during a save (2026-11-16, the
     maintainer's answers, ADR-0035's 2026-11-16 amendment): the first quit warns and the second
     leaves, a write under way given 1 s to finish and then cut short; SIGTERM, SIGHUP (now
     handled, BUG-20) and the terminal closing let a save finish for up to 30 s, then leave in
     order. At 10 MB a save's reads of the buffer wait at most
     ~27 ms with nothing to trim; a first save that trims every line still holds the buffer ~150 ms
     twice (applying and recording the trim, as any edit). Measured before: a clean merge and save
     93 ms at 1 MB, 759 ms at 10 MB; on 2026-11-13 the loop's save 418 ms at 10 MB, a
     behind save that merges 801 ms; a first trimming save 3,561 ms (BUG-18, *fixed 2026-11-15*:
     300 ms).
   - **Fast-forward** (`Alt+D`) still runs in the loop: 29 ms at 1 MB, 445 ms at 10 MB. It takes
     one snapshot now, not three.
   - **A key on a 100,000-line file** shows ~230 ms after it is typed with no save at all (live,
     2026-11-15, main and `save-off-loop` alike). `Session.snapshot/0` is 21 ms of it; the rest
     isn't traced yet. It is most of what a key typed during a big save waits for.
   - **Opening a file** replays its ledger in `Buffer.init/1`: 9 ms at 1,000 entries, 137 ms at
     10,000. It grew with the file too (5,000 edits took 1.4 s on a 320 KB file) until ADR-0058's
     pieces (2026-12-12: 0.1 s). `geex a b c` could also start its buffers in parallel.
   - **Reconcile, one file at a time.** It never blocks typing; parallel would only land a big
     rewrite's "behind" marks sooner.
   Cheap on the rule, not decided: **project search** (files in parallel, results streamed into a
   pane, a new query kills the old search); **git status marks** on tree rows (groundwork for the
   diff view); **idle housekeeping** (`Ledger.compact`, highlighting buffers that aren't shown).

10. **Panes and files** — the maintainer's 2026-10-17 list, relayed by the coordinator session and
   built in three steps (the keys below are that day's: ADR-0049 and ADR-0051 moved most of them,
   and `lib/geex/loop/bindings.ex` holds the current table):
   1. **The pane and file keys** ([adr/0037](adr/0037-pane-and-file-keys.md)) — **built
      2026-10-17**: `Alt+P` next pane, `Alt+I` palette, `Alt+O` open, `Alt+K` close, `Alt+T` tree,
      `Alt+L` edits pane, `Alt+J` fast-forward; the pane chords work from the panes, and
      `Alt+A`/`Alt+D` move the tree.
   2. **`Alt+O` fuzzy file open** — **built 2026-10-17** (ADR-0028's 2026-10-17 amendment):
      item 4's fuzzy finder over the tree's file list (git, or the walk outside a repository),
      searched in parallel off the key loop; Enter before the answer waits for it.
   3. **Split panes with tabs per pane** ([adr/0038](adr/0038-split-panes-and-tabs.md)) —
      **built 2026-10-17**: `Alt+-`/`Alt+=` split evenly, each pane's tabs (`Alt+,`/`Alt+.`,
      `Alt+1..9`, a tab bar), one buffer per file with a cursor per pane, `Alt+K` closes a tab and
      an emptied pane. Deferred: the mouse, resizing by hand, keeping the layout across restarts.

11. **The mouse** ([adr/0039](adr/0039-mouse.md)) — the maintainer's 2026-10-17 asks, relayed by the
   coordinator session, in three steps:
   1. **The foundation** — **built 2026-10-17**: SGR mouse reports on at start and off on every
      way out (on again after SIGCONT), the parser's mouse events, and in the file panes a click
      to focus and place the cursor, a drag to select (scrolling past the edge), Shift+click,
      double-click for a word, the wheel under the pointer; the `mouse` verb; `Alt+C`/`Alt+X` also
      copy to the system clipboard (OSC 52).
   2. **Everything clickable** — **built 2026-10-17**: the tree, the edits pane, the tabs and a
      `×` on each, a `×` per pane, the pickers, the status line's "behind disk"; Alt+click
      extends a selection (Windows Terminal keeps Shift+click).
   3. **Resizing** — **built 2026-10-17** ([adr/0038](adr/0038-split-panes-and-tabs.md) §6): drag
      handles (`⠿`) on the split dividers, the tree's edge and the edits pane's title row; splits
      keep a ratio, kept to the least pane size, across terminal resizes; a double-click evens.
      Deferred: keeping the layout and sizes across restarts.
   4. **The scroll bars** — **built 2026-10-18** (ADR-0039 §7, the maintainer's ask relayed by
      the coordinator session): a press on a file pane's bar takes its thumb, and a press on the
      track jumps there, centring the thumb. Dragging scrolls live, on both bars. The edits pane's
      handle now stays put when a click focuses the pane.
   - Later (the coordinator's note, 2026-10-17): an `outside` edits entry opens its file where the
     cursor was, as Enter does; only tool-call entries jump to their first changed line. Jumping
     to an outside change's first line would be a nicety.
12. **geex ships bare; grammars and themes from a catalog** ([adr/0040](adr/0040-bare-geex-and-the-catalog.md))
   — the maintainer's 2026-10-18 decisions, relayed by the coordinator session, after the
   relicense to Apache-2.0 (step 0, done 2026-10-18):
   1. **The decision** — **ADR-0040, 2026-10-18.**
   2. **A disk cache for compiled wasm** — **built 2026-10-18**, in `tree_sitter_wasm` (wasmtime's
      cache: Elixir's wasm loads in 5 ms instead of ~145; its query still takes ~67 ms).
   3. **The built-in palette and the "terminal" syntax theme** — **built 2026-10-18** (the
      terminal's own colours; OSC 11 for tints; Windows Terminal answers, hand-verified).
   4. **The catalog builder** — **built 2026-10-18**: `catalog/` recipes, `mix geex.catalog`
      (deterministic), the first 16 grammars and Birds of Paradise, released as `v0.1.0`.
   5. **Install and load at runtime** — **built 2026-10-18**: `:httpc` + sha256,
      `$XDG_DATA_HOME/geex/{grammars,themes}`, the extension map from the manifests,
      `geex install`, no request at startup, installs noticed without a restart.
   6. **`Alt+Y`, the settings view** — **built 2026-10-18**: Languages, Themes, Keys, General;
      the "highlighting available" hint; `settings.json` (ADR-0037 amended).
   7. **Go bare** — **built 2026-10-18**: no `priv/`; the terminal theme is the default; tests
      install `test/fixtures` grammars and the theme (`Geex.Fixtures`).
   - **Not covered: injections** (HEEx inside `~H`, JavaScript inside `<script>`). The NIF runs one
     grammar per file; embedded languages stay the host's colour. Needs the NIF to run
     `injections.scm` and combine the layers.
   - The user config (`config.toml`, [adr/0025](adr/0025-user-config-layer.md)) is still unbuilt;
     ADR-0023's `[grammars]` path line waits for it. `geex install ./path` is the offline path
     meanwhile.

13. **Portable builds, with less Burrito or none at all** — the maintainer's decision 2026-10-18,
   relayed by the coordinator session. See [adr/0036](adr/0036-installed-binary.md)
   (the binary, and §6 the fork) and [adr/0040](adr/0040-bare-geex-and-the-catalog.md) (packages
   on GitHub releases).
   **Built 2026-10-19 ([adr/0041](adr/0041-release-without-burrito.md)), shipping as 0.3.0.**
   Built:
   - Burrito is removed.
   - The runtime build (`rel/build-runtime.sh`), the launcher, the package, `install.sh`, and
     `mix geex.deploy` through it.
   - CI: `ci.yml` (the suite on every push), `release.yml` (linux-x64, linux-arm64 and
     darwin-arm64, each built and smoke-tested natively; publishes on a `v*` tag) and
     `smoke.yml` (the post-release check from the public URL).

   The release dry run is green on all three targets, and the darwin build passed the smoke
   test on the maintainer's M1. The open questions below are answered: each app keeps its own
   workflows (ADR-0041 §8 is the shared recipe), and OTP is built from source in CI.
   **0.3.1 adds darwin-x64** (macOS on Intel, built on macos-15-intel, its NIFs signed ad hoc),
   so a release has four targets. **0.3.2 lets the program manage itself:** `install.sh
   --prune`, the installer inside each version, and `geex self update|rollback|prune|uninstall`
   (ADR-0041 §4's amendment). **0.3.3** brings three things: install.sh's "on Windows, run it
   inside WSL"; the smoke check that a SIGKILLed geex leaves no file watcher (no bosun: ADR-0041
   §6's amendment); and stale attestation discovery files removed at start and by the payload
   (ADR-0032's amendment). **0.3.4** is the first release with new editing features since the
   move: creating, deleting and renaming files from the TUI (`c05ad88`, item 14), `open PATH`
   from the project root (`9a37a12`), and shell commands from the minibuffer (`01725a7`, item 15,
   ADR-0042). Its smoke test runs a `!` command and checks that `!vim` is refused, so macOS
   covers them too. **0.3.5** carries the captAInHook payload in each version, and install.sh
   links the current one's at `~/.local/share/geex/integrations/geex-attest.sh` (`92cf2d2`,
   ADR-0041's amendment), so a handlers.json can name the installed copy instead of a checkout.
   **0.3.6** keeps a `!` flood's mailbox at its cap under load (`2dca0e5`, ADR-0042's
   amendment), and ci.yml no longer runs on tags. **0.4.0** ships the read-only markdown preview
   (item 16, ADR-0043: `Alt+Shift+P`, merged to main as `f1ef1e7`), names the `catalog-v3`
   catalog (the `markdown_inline` companion grammar), and redraws the whole screen after a
   terminal resize (BUG-7). **0.5.0** ships property tests over the pure core (item 17,
   ADR-0044, which found and fixed BUG-8 and BUG-9), the maintainer's editor-comfort list (item
   18: typing over a selection, the last session brought back, tab stops fixing BUG-10, resizing
   from the keyboard and more), and typing assists with bracketed paste (item 19, ADR-0045:
   pairs closed as you type them, the indent kept on Enter, BUG-11 fixed). **0.6.0** ships keys
   you can move (item 20: every key a named command, ADR-0047; the palette's ranking, ADR-0048;
   the default keys on IJKL, ADR-0049; Tab over a selection, ADR-0050; the panes on `Alt+<`/`Alt+>`
   and the digits free, ADR-0051; the editing keys, ADR-0052), undo by step (ADR-0031's
   amendment), trim trailing whitespace on save (ADR-0054, on by default), long lines costing
   their screen (BUG-12, BUG-13), and no crash on an invalid byte or an undone MCP edit (BUG-14,
   BUG-15). The default keys changed: see ADR-0049 and the Keys tab in `Alt+Y`. **0.7.0** ships
   search (item 20.5, ADR-0053: `Alt+Q` in the file, `Alt+Shift+Q` across the project, `Alt+N`
   the next match or result), command names of more than one word hyphenated with an argument
   after a space (ADR-0047's amendment: `search-all needle`, `select-all`), `!!` after a restart
   (ADR-0042's amendment), and the fix for BUG-17 (a long line with an emoji before an invalid
   byte froze every key, in 0.6.0). **0.8.0** ships the output pane's clickable locations (item
   24, ADR-0042's 2026-11-23 amendment: links drawn, a click opens one, `Alt+N` steps them; Enter
   on tsc's `path(line,col)` too), `replace`, `replace-all` and `save-all` (ADR-0053's amendment),
   each agent session in its own colour and an agent's Bash changes credited "while" (ADR-0032's
   amendments), every revert showing what it takes back (ADR-0033's amendment), symlinks and dot
   folders in the file tree (ADR-0034's amendment), a save off the key loop with quit waiting for
   it, the first quit warning and the second leaving (ADR-0035's amendments), Home and End the top
   and the bottom (ADR-0049), and the fixes for BUG-16 and BUG-18 to BUG-26. Each release's changes
   are in [CHANGELOG.md](../CHANGELOG.md) from 0.8.0 (ADR-0041's amendment).
   1. **Goal:** depend on Burrito less, then not at all. Until then, the patched fork
      (`LoganBresnahan/burrito`, fork-only, never upstream) is the stopgap.
   2. **Approach:** plain release tarballs per target, built in GitHub Actions.
      - Targets: linux-x86_64 (its own ERTS, no system OpenSSL), linux-aarch64, macos-arm64 and
        macos-x86_64. No Windows: Windows users run geex in WSL (the maintainer's decision,
        2026-10-19).
      - The tree_sitter_wasm NIF cross-built per target, in the manner of rustler_precompiled.
   3. **Install:** a curl installer, with the tarballs hosted on GitHub Releases.
      - It unpacks into a versioned folder (by version or content hash), atomically, then flips
        a `geex` link.
      - It removes old versions only when no process uses them.
      - There is no self-extracting wrapper, so Burrito's unpack-and-cleanup problem can't arise.
   4. **Shared:** pharos-mcp, whose npm platform packages could carry the unpacked release
      directly, and possibly captAInHook. One pipeline, not three.
   5. **Not a blocker:** GitHub's CI provides macOS and Linux arm runners.
   6. **Decided:** no npm for geex.
   7. **Open:**
      - where the shared pipeline lives (its own repository, or a workflow in each app);
      - how the ERTS is built (from source in CI, or from a trusted precompiled source).
14. **Create, delete and rename files from the TUI** — the maintainer's ask, relayed by the
   coordinator session 2026-10-19. **Built 2026-10-19** ([adr/0019](adr/0019-file-lifecycle-and-operation-tools.md)'s
   amendment; tree keys in [adr/0037](adr/0037-pane-and-file-keys.md)'s, the tree in
   [adr/0034](adr/0034-panes-tree-edits-hold.md)'s). The typed `new PATH` (asks y/n before
   making a missing directory), `new DIR/` and `mkdir DIR`, `delete` (y/n, naming unsaved edits)
   and `rename PATH` / `mv PATH` (the buffer, history and cursor move with it; never overwrites).
   In the tree: `a`, `d` (an empty directory only) and `r`. Paths are from the project root,
   and every step runs off the key loop. For the next release.
   - **Done the same day** (the maintainer's answer): `open PATH` resolves from the project root
     too, as the finder (`Alt+O`) already did ([adr/0037](adr/0037-pane-and-file-keys.md)'s
     amendment).
15. **Shell commands from the minibuffer** ([adr/0042](adr/0042-shell-commands.md)) — the
   maintainer's ask, relayed by the coordinator session 2026-10-19. **Built 2026-10-19:** `!cmd`
   in the project root with no terminal and its own process group (Ctrl-G stops it), the output
   pane (follows at the bottom, Enter opens `path:line`, `!` again, `q` closes), `!!`, `|cmd`
   replacing the selection as one undoable edit, and the minibuffer's history kept in
   `history.json`. For the next release.
   - **2026-11-13, on `tsc-locations`** ([ADR-0042](adr/0042-shell-commands.md)'s amendment):
     Enter also opens tsc's `path(line,col): error` (what `!tsc` prints with no terminal), and
     MSBuild's; built.
   - **Later, if wanted:** colours in the output pane (SGR into cells); a status-line mark for a
     `|` still running.
16. **A read-only markdown preview** ([adr/0043](adr/0043-markdown-preview.md), built, merged to
   main 2026-11-06 after the maintainer's look, released in 0.4.0) — the
   maintainer's ask 2026-11-06: `Alt+Shift+P` opens a markdown file's preview beside it, the file
   on disk re-rendered whole on each save or disk change. **Spike built 2026-11-06:**
   `mix geex.render FILE` prints a file as the preview would draw it, and the installed
   tree-sitter grammars render geex's docs well enough (ADR-0043 §8). **Reviewed 2026-11-06:** an
   adversarial review against the code revised the ADR before any of it was built (ADR-0043 §9).
   - **Next (accepted 2026-11-06), on the branch `markdown-preview`,** in six slices, each
     verified before the next: (1) the `markdown_inline` companion package, the fixture grammars
     and the render handles; (2) the layout for real (ADR-0043 §4's corrections, §5, §6); (3) the
     buffer's synced message and the preview process, with no UI; (4) preview tabs and the gate on
     the active buffer, not reachable from the UI yet; (5) the UI: keys, glyph, mouse, drawing,
     with Page Up/Down in the parser and `Geex.Cell`'s `:strike`; (6) the ADR amendments and the
     docs. The maintainer looks at it once it's built; merging to main and releasing wait for
     that.
   - **Built so far:** (1) 2026-11-06: `markdown_inline` in the catalog (`for: "markdown"`), the
     render queries checked by `mix geex.catalog`, the fixtures, the cached render handles.
     (2) 2026-11-06: the layout: `Geex.Markdown.parse/2` and `rows/2`, code colours resolved when
     drawn, the grammars' gaps corrected, per-line sources and `Geex.Markdown.Place`.
     (3) 2026-11-06: `{:geex_buffer_synced, …}` and `status/1`'s hash; `Geex.Markdown.Preview`
     under `PreviewSupervisor`; the anchor remapped through a line diff. (4) 2026-11-06: preview
     tabs in `Panes` and the loop, the toggle (no key yet), the close paths, the gate. (5)
     2026-11-06: `Alt+Shift+P`, the glyph, links, the scroll bar, the status line, Page Up/Down,
     `:strike`, key help; dogfooded in tmux. (6) 2026-11-06: the six ADRs amended, ADR-0043's §4
     and §6 amendments, the docs. Each slice was checked by a second session, with adversarial
     reviews after slices 4 and 5; BUG-7 (stale text after a resize) was found and fixed on the
     way.
   - **`catalog-v3` published** 2026-11-06 (the maintainer's word): the full catalog with
     `markdown_inline`, a not-latest pre-release (ADR-0041 §5).
   - **Later, if wanted:** included ranges in the NIF (faster inline parsing, and injections for
     source highlighting); marking the blocks the last write changed, by who wrote them.

17. **Property tests with StreamData** ([adr/0044](adr/0044-property-tests-with-stream-data.md),
   accepted 2026-11-09) — the maintainer's ask 2026-11-09, for the agentic workflow: laws over the
   pure core checked by generated, shrinking cases instead of the fixed-seed `:rand` loops.
   - **Next,** in slices (ADR-0044 §8): (1) `stream_data` test-only, `Geex.Gen`, and six of the
     seven seeded loops rewritten as properties stating the same laws (the ledger one drives a live
     buffer and waits); (2) the attestation path: `Ledger.Spool.chain/3`, `Buffer`'s hash check
     extracted pure, `Blame.relabel/3`; (3) addressing (`Width`, `Coord`) and the minibuffer/MCP
     parse round-trip. Later ones (markdown anchors, `Fuzzy`, `Selection`) wait for a consumer.
   - **Built so far:** (1) 2026-11-09: `stream_data` 1.4 (test only), `Geex.Gen`,
     `GEEX_PROPERTY_RUNS`, and the resolve, line-diff, merge, history, edits-fold and span-index
     loops as properties; 10,000 runs each found nothing; every generated list bounded (ADR-0044's
     amendment). (2) 2026-11-09: the attestation path: `Spool.chain/3` against a naive
     longest-chain oracle and the one-byte line, `Attest.matches?/2` (extracted from `Buffer`) from
     the contents, `Blame.relabel/3`, and the history's transitions widened to reconcile groups,
     attestations and saves; the new law "a group has one actor" found and fixed BUG-8.
     (3) 2026-11-09: addressing (`col_at_display/2` against a naive model and against
     `Loop.cursor_xy/3`; `Coord.to_span/2` through `Doc.slice`) and the parse round-trip (every
     registered command's `parse/1` over native, raw-string and MCP-JSON arguments; the grid's
     human and agent surfaces). The three planned slices are built, released in 0.5.0; §8.4's
     wait for consumers.
   - **Verify pass** 2026-11-09 (session geex-d3): BUG-8's fix completed for a fully undone group
     (an attestation may match the newest undone group, then the newest applied one); a targeted
     BUG-8 property; the spool oracle pins the whole credited chain across harnesses; the relabel
     property no longer restates the function; the grid property reaches its empty-range branch;
     the painter joins the width walks. BUG-9 (a checkpoint's blame not relabelled) logged, then
     fixed the same day with a property through the real compaction (attesting commutes with
     undo and redo).

18. **Editor comfort** — the maintainer's list from using geex, 2026-11-09, decided the same day.
   **Built 2026-11-09** on the branch `editor-comfort` (all nine; ADR-0038's, 0019's, 0026's,
   0027's, 0029's, 0031's and 0040's amendments; dogfooded in tmux), verified by session geex-d3
   over three passes, merged to main at the maintainer's word, and released in 0.5.0.
   The maintainer's later answers (relayed by session geex-d3, 2026-11-09): the final newline is
   off by default and, on, applies to every save; Tab follows the file, Shift+Tab forces a tab (since 2026-11-10 the other kind, 19.5)
   (`Alt+Tab`, first asked for, never reaches a terminal on Windows or most desktops):
   1. **Delete and Backspace over a selection delete it**, any selection (a mouse drag or
      `Alt+H`), as one undoable edit; typing over a selection replaces it.
   2. **`[+]` clears whenever the text is back to what's saved**, by any edit (a space, then
      Backspace), not only by `Alt+Z`, which already did.
   3. **The output pane (`!`) gets the `⠛⠛` handle**; dragging its title row resizes the band, as
      the edits pane's does.
   4. **A final newline on save** — a General setting, off by default; on, every save adds the
      missing one, edited or not (the maintainer: "many companies want the newline at the end as
      their standard"). It goes in as a recorded `:human` insert in the file's own line ending,
      made with a successful write after the save catches up with the disk; `Alt+Z` takes it back.
   5. **The tab bar scrolls** when a pane's tabs don't fit: a mark at each end counts the hidden
      tabs, the wheel over the bar scrolls it, and switching tabs brings the current one back
      into view. No list of
      tabs (the `buffers` search is enough); `Alt+,`/`Alt+.` stay the keys.
   6. **A Commands tab in `Alt+Y`**: every typed command with what it does, searchable, read from
      `Geex.Command.Catalog` (the palette's list), with a test that every verb the minibuffer
      accepts is in it.
   7. **Tab size** — a General setting, default 2: a tab character draws to the next tab stop of
      that size (BUG-10: it drew zero columns wide), and Tab follows the file: a tab where the
      file's indented lines mostly start with one, else that many spaces; Shift+Tab inserts
      the other kind (19.5). Width stays a render concern (ADR-0027).
   8. **Resize from the keyboard** (`Alt+Shift+W/A/S/D` dropped 2026-11-11, the maintainer:
      "alt arrow keys is enough"): `Alt+arrows` and `Alt+Shift+W/A/S/D` move the focused pane's
      edge that way by a fixed step, kept to the least pane size. The parser learns modified
      arrows (`ESC [ 1 ; 3 A`); `Alt+Shift+W/A/S/D` become case-sensitive, as `Alt+Shift+Z` is
      (with Caps Lock on they resize; the maintainer accepted that).
   9. **The last session comes back** ([adr/0038](adr/0038-split-panes-and-tabs.md)'s deferred
      item): a bare `geex` or `geex .` reopens the project's last panes, their tabs and every size;
      `geex FILE` opens just that file but keeps the sizes. Built as ADR-0038's amendment;
      recorded as [adr/0046](adr/0046-the-last-session.md) of its own 2026-11-10.

19. **Typing assists** ([adr/0045](adr/0045-typing-assists.md)) — the maintainer's asks 2026-11-09,
   with the rules proposed in the same conversation and accepted whole. **Built 2026-11-09** on
   the branch `editor-assist`, verified by session geex-d3 over three adversarial passes, and
   merged to main at the maintainer's word, and released in 0.5.0:
   1. **Pairs close as you type them**: `( [ { ' " `` ` `` with the cursor between, a General
      setting on by default; only at a line's end or before a space or punctuation; quotes not
      after a word character or the same quote; a closer steps over its twin; Backspace takes an
      empty pair; an opener or quote over a selection wraps it.
   2. **Enter keeps the indent**, a General setting on by default: one level more after
      `{ [ ( :`, a pair opens up onto three lines, a whitespace-only line is cleared, Backspace in
      leading spaces takes a level; the level follows the file (a tab or the tab size's spaces).
   3. **Bracketed paste**, found dogfooding 19.2 (a paste was typed key by key, and the assists
      doubled its indents): the terminal marks a paste, and geex inserts it as it is, one edit
      (ADR-0026's amendment).
   - **Reviewed 2026-11-09** (session geex-d3, 13 findings, each run, all fixed): the step-over
     and Backspace follow VS Code's "auto" rule (only closers geex inserted; the maintainer's
     word), quotes don't pair where they'd close a string, CRLF lines, `:` only in Python, YAML
     and Makefiles, a multi-line wrap keeps the blame of the lines between, the paste's cost,
     line breaks and control characters, and BUG-11 (input going deaf on a byte that isn't
     UTF-8, older than this branch; fixed here at the maintainer's word). **Re-verified** the same
     day: five more found in the tracking (keys arriving together, a wrap's selection, quotes in
     the other string, CRLF End, a save between keys), all fixed; End and the other moves now
     stop before a CRLF line's `\r`.
   4. **Indent with**, the maintainer's yes 2026-11-09: a General setting, follow the file (the
      default: Go, tab-separated data and git's config files get tabs by their kind, any other
      file as its indented lines say), spaces or tabs, for Tab and Enter; a Makefile gets tabs
      whatever it says.
   5. **Shift+Tab inserts the other kind** (2026-11-10, the maintainer's word, ADR-0026's
      amendment): a tab where Tab gives spaces, spaces where Tab gives a tab.
   - **Later, if wanted:** indent from the syntax tree (tree-sitter indent queries in the
     catalog's packages); reading `.editorconfig`.

20. **Keys you can move** ([adr/0047](adr/0047-every-key-runs-a-named-command.md)) — the
   maintainer, 2026-11-11: every key gets a named command you can type, so keys can be remapped;
   the defaults change after that, to what feels right ("wasd seemed like a good idea because
   its classic for gamers but i'm not even a gamer"). In this order:
   1. **`Alt+Shift+W/A/S/D` stop resizing** (decided 2026-11-10, "alt arrow keys is enough"):
      they move the cursor again, like their lower case. **Built 2026-11-11** on `named-keys`.
   2. **Every key runs a named command; the bindings are data** (ADR-0047). `Geex.Loop.Bindings`,
      the loop translating a key into its command as it arrives, every view reading commands,
      about 25 new catalog names, the key help, the Commands tab, the palette and the settings
      footer reading the keys from the bindings. No default changed. **Built 2026-11-11** on
      `named-keys`.
   2a. **The palette ranks names, then keys, then loose matches** (ADR-0048, after the reviews of
      2): `enter` finds Enter's command and `delete` still the `delete` command; `alt+5` runs tab 5;
      the name column fits the names; `newline` is renamed `line break`. **Built 2026-11-11** on
      `palette-ranks`.
   3. **Remapping**: your changes to the bindings kept in `settings.json`, edited in `Alt+Y`'s
      Commands tab (Enter on a row, press the new key, a clash refused); a chord's written form
      and its parser; the notices that name a key read the bindings; a chord bound to an own
      command (`line break`, `indent` …) acting as its key in every view, not only the editor.
      ADR-0047 §7 has the rules.
   4. **New defaults** (ADR-0049): the maintainer chose IJKL, the right hand moving and the left
      hand's commands by their letter. **Built 2026-11-11**, merged after mod-verify's review and released in 0.6.0, ahead of 3. `Alt+N` no
      longer clears (Esc does), kept for find. Still on the table: presets for the left or the
      right hand. The macOS terminals that take `Option+←/→`
      (ADR-0026's 2026-11-11 amendment) want a note in `Alt+Y` and install.md.
   5. **Find**: `Alt+Q` in the file, `Alt+Shift+Q` across the project (the maintainer, 2026-11-11),
      `Alt+N` the next match (the keys kept by ADR-0049 §2a). Its ADR is
      [ADR-0053](adr/0053-search.md) (Accepted 2026-11-12, amended 2026-11-13): the query typed in
      the minibuffer, the match selected, `Alt+N` wrapping and stepping a project search's results;
      `Alt+Shift+N` waits for multiple cursors. **Built 2026-11-13** in three slices on `search`
      (the pure core; search in the file: `Alt+Q`, `Alt+N`, the matches drawn and counted; project
      search: `Alt+Shift+Q`, `search-all`, `Alt+N` through the results), each after mod-verify's
      review, merged 2026-11-13; then the maintainer's answers (a result goes to the pane that has
      its file, a move drops the match, the first key replaces a pre-fill), released in 0.7.0.
   6. **Tab over a selection** (ADR-0050, the maintainer, 2026-11-11): Tab indents the selected
      lines, Shift+Tab un-indents (always, the cursor's line without a selection), and the other
      kind of indent moves from Shift+Tab to `Alt+1` (first `` Alt+` ``, which GNOME and KDE take;
      moved by ADR-0051). **Built 2026-11-11**, merged 2026-11-12 after mod-verify's review, released in 0.6.0.
   7. **The panes both ways, the digits free** (ADR-0051, the maintainer, 2026-11-12): `Alt+>` the
      next pane, `Alt+<` the new `pane prev`; `Alt+P` the markdown preview; `Alt+1` `indent
      other`; `Alt+2` … `Alt+0` left for the user (`tab N` typed until remapping binds them);
      `Alt+Shift+R` `revert-call`. **Built 2026-11-12**, merged after mod-verify's review, released in 0.6.0.
      *(Since then (2026-11-13, from `Loop.Bindings`): item 8 took `Alt+2` (duplicate) and
      `Alt+7`/`8`/`9` (select), and `Alt+5` is kept for multiple cursors, so only `Alt+3`, `Alt+4`,
      `Alt+6` and `Alt+0` are free.)*
   8. **Editing keys** (ADR-0052, the maintainer, 2026-11-12): `Alt+2` duplicates the line or the
      selection's lines; `Alt+7`, `Alt+8`, `Alt+9` select a character, a word, a line (again takes
      in the next); `` Alt+\ `` the matching bracket; `Alt+/` comments lines out and back;
      `Alt+Shift+I/K` move lines; `Alt+Shift+J/L/U/O/H/;` move selected text along its line. Caps
      Lock makes the motion cluster the moves in the editor; elsewhere a move is its motion.
      **Built 2026-11-12**, merged after mod-verify's reviews (BUG-12, long lines, since fixed), released in 0.6.0. Next: multiple cursors (`Alt+5`, `Alt+Shift+N`),
      their own ADR.
   9. **Undo by step** (ADR-0031's 2026-11-12 amendment, the maintainer's yes): `Alt+Z` and
      `Alt+Shift+Z` move what one action applied together (a fast-forward's hunks, a revert's), so
      a `revert-call` of three hunks comes back in one press; typing stays a step per key. The
      ledger keeps one entry per command. **Built 2026-11-12** on `save-undo`.
   10. **Trim trailing whitespace on save** ([ADR-0054](adr/0054-trim-trailing-whitespace-on-save.md),
      the maintainer, 2026-11-12): a General setting, on by default; every save trims each line's
      trailing spaces and tabs, but Markdown, diffs and patches keep theirs; one step with the
      final newline. **Built 2026-11-12** on `save-undo`.
21. **Asks from 2026-11-13, filed as issues** (the maintainer, while setting up the
   [stack](stack.md)); none was started then, and each needed its ADR or amendment first. Where
   each stands:
   - **Attest an agent's Bash changes** ([geex#3](https://github.com/LoganBresnahan/geex/issues/3);
     ADR-0032's amendment, **built 2026-11-19** on `bash-credit`, before ADR-0055's build:
     agents now change files through Bash more often than through Edit/Write):
     a git snapshot before the call and a compare after, sent as the existing attestation, so
     `sed -i`, formatters and scripts get credited like Edit and Write. Registered on
     `pre-tool-use` the same day and live with a real Claude Code session; geex#3 is closed.
   - **`replace` / `replace-all`** ([geex#4](https://github.com/LoganBresnahan/geex/issues/4)): over
     the current search's matches; the changed files left unsaved. **Built 2026-11-13** on
     `replace-all` with `save-all` ([ADR-0053](adr/0053-search.md)'s amendment): the maintainer
     then chose one undo step per file over one undo across files (which stays sketched in the
     issue; today a step lives in one buffer's history, ADR-0031's amendment).
   - **A diff view** ([geex#5](https://github.com/LoganBresnahan/geex/issues/5)): a git mark on tabs
     and tree rows beside `[+]`, a read-only diff tab beside the file (like the markdown preview),
     Alt+N through the changed sections, and `diff-all` in the output pane for reviewing an agent's
     turn.
   - **The pharos-dependent work:** [geex#1](https://github.com/LoganBresnahan/geex/issues/1)
     (crediting pharos's multi-file writes) is parked until the pharos trial's verdict
     ([stack.md](stack.md#the-pharos-trial)); [geex#2](https://github.com/LoganBresnahan/geex/issues/2)
     (geex as an MCP client of pharos) was closed as not planned on 2026-11-23, when geex's pharos
     integration was parked, and reopens if it is unparked.
22. **Autocomplete** — a future item (the maintainer, 2026-11-18); not started, needs its ADR
   first. Two sources, the first on its own or both:
   - **Words already in the file:** candidates from the buffer's own text (later perhaps the
     other open buffers), matched against the word before the cursor; all of the logic is geex's,
     pure over the text, needing no grammar and no server. The usual shape: a candidate list
     under the cursor while typing or on a key, a key to accept. Open for the ADR: when it
     appears, the key that accepts (Tab already indents, ADR-0045 and ADR-0050), the
     ranking (nearby or frequent words), and keeping a big file's scan off the key loop
     (ADR-0035). Accepting is the human's edit through the shared path, like any typing.
   - **From a language server.** This doesn't depend on pharos or the trial: completion as you
     type is not one of the pharos MCP consumers sketched in
     [adr/0021](adr/0021-capability-connections.md)'s amendment, which (like stack.md's "Decided
     against, or not yet") names a direct-LSP adapter in geex behind ADR-0021 as the road for it,
     "decided then". It also asks about unsaved text, which
     [adr/0010](adr/0010-disk-truth-lsp-v05.md)'s disk-truth rule leaves out. It waits on an ADR
     deciding how geex reaches language servers for completion (a direct adapter per ADR-0021's
     amendment, or pharos with a bridge for unsaved text) and on the maintainer's go. It touches
     that stack.md entry, so it goes through stack.md's owner first.
   - The minibuffer's path tab-completion (item 4's remaining `Completion` abstraction) is a
     separate list; the ADR can decide whether the two share one.
23. **Checks on save** ([adr/0055](adr/0055-checks-on-save.md), *accepted* 2026-11-18, the
   maintainer's direction; **parked 2026-11-23**, nothing built: less invasive first, item 24;
   pharos as the only source was weighed and set aside for now, see ADR-0055's "Parked"): a save runs the user's own check commands
   (tsc, `mix compile`) off the key loop, and their diagnostics mark the code: the line number
   coloured and a glyph in the gutter, the message on the status line, `problems` in the output
   pane stepped with `Alt+N`. Vim's and Emacs's second layer (ALE, flymake), on top of the `!`
   and output pane geex has. Marks are keyed by the checked text's hash, move with unsaved edits
   and dim (ADR-0010). Checks come only from the user's config, never a project's.
   `pharos diagnostics --json` is one more check (tier 1), through stack.md's owner first; a
   language-server client (tier 2) would feed the same overlay later (item 22). Decided with
   it: checks in ADR-0025's `config.toml` (its first build), the disk trigger in the first build
   (off unless a check asks), pharos in the first build as a capability, not a default.
24. **Clickable output** ([adr/0042](adr/0042-shell-commands.md)'s amendment of 2026-11-23,
   *accepted*; **built 2026-11-23** on `clickable-output`, fixing BUG-26): run a checker with `!` and its output's locations are drawn as
   links, a click opens one, and `Alt+N` steps through them. Layer 1 made easier, in place of
   item 23 for now.
25. **A background under TypeScript-only syntax** ([adr/0056](adr/0056-a-background-under-typescript-only-syntax.md),
   *accepted* 2026-12-07, the maintainer's ask while learning TypeScript; **built 2026-12-07** on
   `typescript-backgrounds`, **released in 0.9.0** 2026-12-08): what you would delete to turn a `.ts` or `.tsx` file
   into JavaScript is drawn on a background, under the syntax colours, so TypeScript reads apart
   from JavaScript at a glance. A query of geex's own, compiled after the package's highlights;
   the palette's `typescript` slot, else TypeScript's blue mixed 18% into the theme's background
   (`#363642` in Birds of Paradise); "TypeScript" in `Alt+Y`'s General tab, on by default, no
   key. 2026-12-08, at the maintainer's word: Birds of Paradise's selection becomes purple
   (`#603F7C`) and keeps the blue for TypeScript, while Kanagawa and Tokyo Night get a `typescript`
   colour of their own, since their selections sat close to the fallback. Those colours are in the
   catalog's theme copies, shipped in `catalog-v4` with geex 0.9.0.
26. **The code kept easy to change** — the maintainer's go 2026-12-11, after a look at how the
   code is organized: the layers are sound, but the key loop is one module of 8,227 lines, a
   fifth of `lib/`, and grows about 2,000 a month. In order:
   1. **The pure core reaches no process** — **built 2026-12-11**
      ([adr/0014](adr/0014-editor-state-and-dispatch-ownership.md)'s amendment): `Geex.Runner`
      is the pure half of `Geex.Dispatch`, and a test reads the compiled code to hold it.
   2. **A tree-based `Doc`, decided 2026-12-11**
      ([adr/0058](adr/0058-the-document-in-pieces-undo-from-a-kept-state.md)): the document in
      pieces of whole lines, the blame in runs, and a state kept every 100 commands. Measuring it
      found BUG-41, which matters more than the typing it was for: one undo replays every edit the
      file has recorded, 2.2 s after 5,000 on a 320 KB file, while the key loop waits.
   3. **A struct for the loop's state** (`Geex.Loop.State`), so the compiler catches a misspelled
      field — **built 2026-12-11**. Every function that takes the state names the struct in its
      head, which a test holds: the compiler forgets it otherwise.
   4. **The frame drawn outside `loop.ex`** — **built 2026-12-11** (ADR-0014's second amendment
      that day): the loop reads what a frame needs, and pure modules draw it, so a test draws one
      with nothing running. `loop.ex` is 6,600 lines, from 8,100. Found on the way and fixed:
      BUG-42 and BUG-43.
   5. **BUG-40** — **fixed 2026-12-11** (ADR-0035's amendment): a text is measured for the scroll
      bars once per change, not for every frame.
   6. **What BUG-34 left** — **fixed 2026-12-11** (ADR-0034's last amendment): the user's own
      `inotifywait` path, a test's fixed sleep, and the processes a killed watch reader left.
   7. **The tree-based `Doc`, built** (ADR-0058), in three parts. The document in pieces and the
      blame in runs — **built 2026-12-12**: an edit, an undo's replay and a reopened file's cost
      about the same per command whatever the file's size, which ends BUG-39. Undo from a kept
      state — **built 2026-12-12**: an undo replays at most 99 commands however many the file has
      recorded, which ends BUG-41. Then the loop reading from the pieces: a frame and the mouse —
      **built 2026-12-12**, so a frame costs the same in a file of any size, which ends BUG-40 —
      and next the keys (`Geex.Loop.Keymap`).
   8. **The docs tidied**: fixed bugs in an archive of their own, this file's bug paragraph
      shortened.

   Then, as each is next worked on: one helper for the loop's background work, and more pieces
   out of `loop.ex` (search, the tree, the minibuffer, the mouse).

**Bugs shelf:** [bugs.md](bugs.md) — BUG-1 (renderer atomicity) and BUG-2 (highlighter two-pass
tail flicker) are both **FIXED** (2026-06-09), and BUG-3 (Ctrl-C/Z/\\ and Ctrl-S/Q taken by the
tty) is **FIXED** (2026-10-16), and BUG-4 (a deploy removed a running geex's unpack) is **FIXED** (2026-10-18); BUG-5 and BUG-6 are **FIXED** (2026-10-18). BUG-7 (stale text after a terminal resize, found
while dogfooding the markdown preview) is **FIXED** (2026-11-06). BUG-8 (an attestation missed the
undone hunks of its group, found by a property test) is **FIXED** (2026-11-09). BUG-9 (an attestation didn't
relabel a compacted ledger's checkpoint blame, found by the verify pass) is **FIXED**
(2026-11-09). BUG-10 (a tab character drew zero columns wide, found looking at item 18.7) is
**FIXED** (2026-11-09, on the `editor-comfort` branch). BUG-11 (a byte that isn't UTF-8 made the
input go deaf, found by geex-d3's review of item 19) is **FIXED** (2026-11-09, on the
`editor-assist` branch). BUG-12 (far into a very long line, the word motions, the editing keys and typing stalled
the key loop; found by mod-verify's review of ADR-0052) and BUG-13 (every frame painted the whole
of a long line, found measuring BUG-12) are **FIXED** (2026-11-12, on the `long-lines` branch). BUG-14 (Alt+Z after
an MCP `edit` command crashed the loop) and BUG-15 (an invalid UTF-8 byte on screen could crash a
paint), both older than that branch and found by mod-verify's review of it, are **FIXED**
(2026-11-12, on the `crash-fixes` branch). BUG-16 (the markdown preview can't render a file with
a byte that isn't UTF-8; it says "render failed", gracefully) is **FIXED** (2026-11-16, on the
`save-followups` branch). BUG-17 (a long line with
an emoji or © before an invalid byte froze every key on it; in 0.6.0) is **FIXED** (2026-11-13,
on the `search` branch), released in 0.7.0. BUG-18 (a first save trimming every line's trailing
whitespace stalled for seconds on a big file; found measuring item 9) is **FIXED** (2026-11-15, on
the `bug-18` branch). BUG-19 (a rename into a directory that isn't there reports success and
leaves the file; found writing a test on `save-off-loop`) and BUG-20 (closing the terminal ended
geex at once, and could cut a save's write) are **FIXED** (2026-11-16, on the `save-followups`
branch). BUG-21 (a disk that hung held geex's stop: 22 s from the installed binary, forever under
`mix run`; found checking a hung write live, 2026-11-16) is **FIXED** (2026-11-17, on the `bug-21`
branch: the stop is bounded at 10 s). BUG-22 (one file that hung stalled every file call in geex,
and could leave no key working; BUG-21's follow-up) is **FIXED** (2026-11-18, on the `raw-files`
branch: the user's files go through `Geex.Disk`, without OTP's file server, and a FIFO is never
opened). BUG-23 (`search-project` crashed the loop through a link to a name past Latin-1; found in
BUG-22's review) is **FIXED** on the same branch. BUG-24 (symlinked folders never in the tree,
and outside git no symlink) and BUG-25 (dot folders missing outside git), both reported by the
maintainer, are **FIXED** (2026-11-22, on the `tree-links` branch: a symlinked folder is listed
when opened, one level at a time, ADR-0034's amendment). BUG-26 (one `Alt+N` over a project
search's results can stat every result line in the key loop; found 2026-11-23 reviewing item 24)
is **FIXED** (2026-11-23, with item 24: the result lines are resolved off the loop). BUG-27
(under load, stopping a `!` can KILL it before its TERM lands; seen in a test) is **FIXED**
(2026-12-11: the TERM went to a process group not made yet; it now waits for the group, and the
KILL counts from the TERM; ADR-0042's amendment). BUG-28 (keys typed during a stall arrive
together; Esc then a letter reads as Alt+letter) is parked (below).
BUG-16 and BUG-18 to BUG-26, fixed since the 0.7.0 tag, are released in 0.8.0. BUG-29 (`Alt+Y`'s
descriptions cut at 100 columns: four in General, most in Commands, widened 2026-12-11) is
**FIXED** (2026-12-11: a cut line ends in "…"; ADR-0040's amendment). BUG-30 (`inotifywait`'s errors written to the terminal, scrambling the
screen; filed 2026-12-08) is **FIXED** (2026-12-11: a watch's stderr goes to the log, and no watch
starts on a folder that isn't there; ADR-0034's amendment). BUG-31 (a test timing a long line's insert by the wall clock
failed CI under load, on a commit that only changed an image) is **FIXED** (2026-12-11: it counts
the insert's reductions; ADR-0057 makes that the rule). BUG-32 (`frame_cost_test.exs`'s 150 ms
clock bounds trip when the machine is busy) is **FIXED** (2026-12-11: it counts reductions, in each
process a frame waits on; ADR-0057's amendment). BUG-33 (showing the
edits pane moved some file panes' text and not others) is **FIXED** (2026-12-11, the maintainer's
rule: a pane that changes size keeps its text until its cursor moves; ADR-0039's amendment).
BUG-35 (a typed character's frame waits on work that grows with the file; found measuring BUG-32)
is **FIXED** (2026-12-11: the highlighter keeps the edits since its last pass, and a frame shifts
only the spans it shows; a pass reads the text, not a snapshot; ADR-0035's amendment). Found on the
way: BUG-38 (each frame copies the buffer's whole snapshot, twice) is **FIXED** (2026-12-11: a key
and a frame read a view of the text and the blame of the rows shown, the text joined once per
change; ADR-0035's amendment), and BUG-39 (an insert costs the buffer work that grows with the
file's lines) is **FIXED** (2026-12-12: the text is kept in pieces, and an edit rebuilds the one
it is in; ADR-0058). Found measuring that:
BUG-40 (each frame measures every line of the file for the horizontal scroll bar, half a repaint
on a 900 KB file) is **FIXED** (2026-12-11: measured once per change, ADR-0035's amendment; and
2026-12-12: only the piece of the text that changed, ADR-0058's). Found
deciding the tree: BUG-41 (one undo
replays every edit the file has recorded, and the key loop waits for it) is **FIXED** (2026-12-12:
the history keeps a state every 100 commands, and an undo starts from one; ADR-0058), and found
building that, BUG-44 (taking back a change the ledger compacted away said it already read as it
did) is **FIXED** (2026-12-12: it says the change isn't in the history).
BUG-42 (a file name in wide characters draws over the editor's text) is **FIXED** (2026-12-11:
names are cut and padded by display columns). Found moving the drawing out of `loop.ex`: BUG-43 (a
line typed past the minibuffer's right edge is out of sight) is **FIXED** (2026-12-11: the row
scrolls with the cursor). BUG-34 (a file watch whose
`inotifywait` exits at start is dead, and nothing says so; found fixing BUG-30) is **FIXED**
(2026-12-11: on Linux geex runs `inotifywait` itself, under a shell that ends with it, so the
watchers hear `:stop`; ADR-0034's amendment). BUG-36 (`long_line_loop_test.exs`'s non-ASCII
clock check trips on a busy machine; found checking BUG-27) is **FIXED** (2026-12-11: it counts
reductions, and a call trace checks the byte sets stay compiled, which no count sees; ADR-0057's
amendment). BUG-28 is **parked** (2026-12-11, the maintainer's word; no
fix is certain, the one candidate being a keyboard protocol that tells Esc from Alt).
BUG-37 (the HTTP listener's libraries had published security advisories, which CI printed and
passed) is **FIXED** (2026-12-11: bandit 1.16.0, hpax 1.1.1, plug 1.20.5, plug_crypto 2.2.1, and
CI runs `mix hex.audit`, which fails on the next advisory).

---

## The throughline

Everything above is one bet, staged: **make the command the universal unit, run it
through one dispatcher, and tag it with provenance.** The TUI, the MCP server, the AI
features, collab, and the test harness are all just *consumers and projections* of that
one object. Get v0.1 right and the rest is addition, not redesign.
