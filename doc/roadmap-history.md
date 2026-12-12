# geex — Roadmap history

What the roadmap's "Where we are" said until 2026-12-12, as it was written: one paragraph added to for
two months, then the ones from June under it. It is kept for what it says of when each thing was
built and reviewed. The keys, the test counts and what it calls next are as of their own dates: for
now, see [roadmap.md](roadmap.md#where-we-are).

---

## Where we were

**Current (2026-12-12):** 2067 tests + 106 properties + 256 doctests green, `--warnings-as-errors`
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
