# geex — Testing & verification

Two parts:

1. **[Strategy](#strategy)** — how geex is tested and why it's testable (the short
   version of [mcp-ai-integration.md](mcp-ai-integration.md) §15, which has the
   rationale).
2. **[Verification log](#verification-log)** — an **append-only, dated, commit-anchored
   record of what was checked by hand and considered "good" at a point in time.** This
   is history to refer back to, not a plan; never rewrite past entries.

---

## Strategy

geex is testable bottom-up because its hot paths are **pure** and its write path is a
**value** (a `%Command{}`), not a side effect. The discipline, everywhere: **assert
against the value** — buffer text, cursor, the command history — *never against rendered
bytes*.

The pyramid (detail + rationale in §15a):

1. **Pure unit** — the highest-value, most portable layer. The macro-generated
   `parse/1`, `Geex.Runner.apply_command/2` and `replay/2` over an
   `%EditorState{}`, `Geex.EditorState` ops, `Geex.History`, `Geex.Blame`, a frame drawn by
   `Geex.Loop.Frame` from what the loop read for it, `MCP.Protocol.handle_line/1`
   and the field-spec→JSON-Schema renderer. All pure `value -> value`, and
   `test/geex/purity_test.exs` reads the compiled code to hold them to it
   ([ADR-0014](adr/0014-editor-state-and-dispatch-ownership.md)).
2. **Property** ([ADR-0044](adr/0044-property-tests-with-stream-data.md), StreamData, test
   only) — laws over the pure core, checked on generated cases that shrink to the smallest
   failure: round-trips (`LineDiff`), identities (`Merge`), replay rebuilding the history's
   text and blame, an index agreeing with a walk. Texts come from `Geex.Gen`
   (`test/support/gen.ex`), weighted toward CRLF, combining marks, wide and ZWJ graphemes. A
   property failure is a bug, never a flake: its shrunk case becomes an example test.
   `GEEX_PROPERTY_RUNS=N mix test` runs deeper. Also covered (ADR-0044 §8.2–3): the attestation
   path (`Spool.chain/3`, `Attest.matches?/2`, one actor per reconcile group), addressing (the
   draw and address width walks agree; `Coord.to_span/2` covers its range inclusive), and the §1
   round-trip the compiler can't enforce: every command's `parse/1` gives one struct for native,
   raw-string and MCP-JSON arguments, and the human's grid line and the agent's grid argument
   parse to the same coordinates. Dialyzer (§5) is not adopted.
3. **Integration** — `Dispatch.run/1 → Buffer → undo history` with provenance present
   and correct; feature-gated supervision subtrees start/stop cleanly (mirroring the
   `terminal_io_child/0` gate).
4. **The real editor, by hand or by a script** — the TUI driven through a tmux pty and its screen
   read back, the MCP server spoken to over loopback. `mix test` never starts a terminal, so what
   someone would see is checked here, after each change they would (the `/dogfood` skill has the
   how), and what was seen goes in the log below.

### Time in tests ([ADR-0057](adr/0057-time-count-work-not-the-clock.md))

A wall-clock reading counts the work and every moment the test waited for a scheduler, and the
suite keeps the machine busy on purpose: async modules 8 at a time on CI's 4 cores, the grammar
NIF on dirty CPU threads, outside programs. Of the nine CI runs that failed before BUG-31's fix,
four were clock checks that read the waiting as cost. So:

- **A cost check counts work.** For work in the test's own process, `Geex.Cost.reductions/1`,
  with the bound far from both the measured cost and the regression's, each noted beside it. The
  collecting of garbage isn't in the count, so where a regression's cost is mostly that, the bound
  is nearer and says so.
- **Work elsewhere:** another process's is counted there, `Geex.Cost.reductions/2` around the
  call (`frame_cost_test.exs`); a NIF's, a BIF's (`:binary.match` compiling a pattern inside the
  call) or a program's is checked by what it did: rows painted, connections made, or the calls
  themselves, traced by `Geex.Cost.calls/4` (`long_line_loop_test.exs`, `size_cost_test.exs`).
- **Wait for the event:** `assert_receive`, or `Geex.Wait.until/2` for what no message tells. Both
  wait 30 s before they fail (`test_helper.exs`), and no test sets a time of its own.
  `refute_receive` for "nothing came". Never a fixed `Process.sleep`, nor "nothing came for a
  while" taken for the end of something: ask the state whether it is over.
- **Drive geex's timers:** shrink a duration through config (reconcile's quiet period is 0 under
  test), set a deadline in state (a save's `cut_after`), or send the timer's message yourself.
- **A timing failure is a bug** in the test or the code, never a flake to re-run.

### The two cassette layers (keep them separate — §15c)

- **(ii) `%Command{}`-sequence cassette** — geex-native, the spine. A recorded command
  list replayed through `Geex.Runner.replay/2`, **diffed against a recorded golden state**
  (a *pair* — never against a state the same replay regenerated). Deterministic, free,
  no key, no model. It is the v0.1 exit criterion. See
  [`test/geex/cassette_test.exs`](../test/geex/cassette_test.exs) +
  [`test/fixtures/cassettes/`](../test/fixtures/cassettes/).
- **(i) LLM-response cassette** — records the model's `{prompt → response}` so
  Direction B replays with no API key. *Post-0.5, gated on the balance_beam decision.*

---

## Verification log

> Each entry: what shipped, the automated suite state, what was driven **by hand** and
> the **observed** result, honest gaps, and the commit it was blessed at. Append only.

### 2026-06-04 — Wire the command system into the running app (ADR-0014)

**Scope.** Widened the dispatch "world" from a bare `Doc` to `Geex.EditorState`; gave
`Geex.Buffer` ownership of the `EditorState` + the one undo history; added the public
`Geex.Dispatch.run/1` (resolve active buffer → gather → apply → scatter → record); added
the read-only `Session.snapshot/0` / `Buffer.{snapshot,get_text,history}` surface; wired
`Geex.CommandRegistry` (seeded with `Insert`/`Delete`) into the supervision tree.

**Automated.** `mix test` → **8 doctests, 102 tests, 0 failures** (was 83+8).
`mix compile --warnings-as-errors` clean. New tests: `editor_state_test`, `buffer_test`,
`session_test`, `supervision_test`, `cassette_test`; `dispatch_test` rewritten to the
`EditorState` shape. The §15c-ii golden-pair cassette replays and is asserted against an
independently-authored golden (`["world"]`), not a replay-regenerated state.

**Manual verification** — driven against the live OTP app, terminal off
(`MIX_ENV=test mix run`), exercising the whole spine end-to-end through the real
supervision tree. Observed:

| Step | Observed |
|---|---|
| `CommandRegistry.all/0` (in-tree) | `:delete`, `:insert` present; `lookup(:insert) → {:ok, Geex.Commands.Insert}` |
| Open buffer + `Session.set_active_buffer/1` | `Session.active_buffer/0 → {:ok, #PID<…>}` |
| Human edit via `Dispatch.run/1` | text → `"hello"` |
| **LLM edit via the SAME path** | text → `"hello world"` |
| `Session.snapshot/0` | `text: "hello world"`, `cursor: {0, 0}` (view-local), `version: 2`, history actors `[:human, {:llm, "claude-opus-4-8"}]` |
| Out-of-range edit | `{:error, :row_out_of_range}`; state unchanged `{"hello world", 2}`, **not recorded** |
| `Dispatch.replay/2` (frozen `at`) | text → `"world"`; replaying twice is `==` (deterministic) |

**Good as of:** the commit carrying this entry (2026-06-04). The one-path / one-history
invariant holds for edits across human + LLM origins, with honest provenance, and the
replay property is proven before any AI code exists.

**Not tested / deferred (honest gaps):**

- **Cursor-relative resolution at dispatch** (the *gather-the-cursor* step of Fork-1=A):
  the architecture is in place (cursor is view-local on `Geex.View`, out of
  `EditorState`/history, surfaced read-only by `snapshot/0`), but there is **no
  cursor-relative command yet** to resolve, so no resolve step was built. Deferred to the
  first real consumer (interactive TUI typing), per the named-consumer rule
  ([vision.md](vision.md) §3) — building it now would be speculative.
- **Clipboard subsystem** (`Geex.Clipboard`, copy/cut/paste) — ADR-0015, not yet started.
- **Buffer load/save** — `Buffer` holds text in memory; no file I/O round-trip yet.
- **Property tests + Dialyzer** — arrive with the MCP projection (v0.2, §15a-2).
- **MCP headless slice** — the §15b dogfood loop is unlocked but not yet built.

### 2026-06-04 — MCP tool-schema renderer (`Geex.MCP.Schema`, ADR-0018 step 1)

**Scope.** First `Geex.MCP.*` module: project the neutral field-spec
([Field](../lib/geex/command/field.ex)) → MCP tool descriptors (the `tools/list` payload)
— the §3a/§4 "free projection." Pure and **dependency-free** (Elixir 1.19's built-in
`JSON`); the first dep (Bandit/Plug) doesn't arrive until the HTTP transport.

**Automated.** `mix test` → **112 tests, 8 doctests, 0 failures** (was 102+8).
`warnings-as-errors` clean. New: [schema_test.exs](../test/geex/mcp/schema_test.exs) — real
`Insert`/`Delete` plus synthetic field-specs for the edge cases (no-description omitted,
empty-string description omitted, defaulted arg not required, declaration-order `required`,
**unknown arg type raises** so Type↔Schema drift surfaces, and a JSON round-trip proving
the schema is wire-stable).

**Manual verification** — rendered the `tools/list` payload from the live
`CommandRegistry`, encoded with built-in `JSON`. Observed:

- `insert` → `required: [line, col, text]`; `text:string`, `line`/`col:integer`.
- `delete` → `required: [line, col]` (`count` defaulted ⇒ optional); `count:integer`.
- every `inputSchema` is `type:"object"`, `additionalProperties:false`, and round-trips
  through `JSON.encode!/decode!`.

**Good as of:** the commit carrying this entry. Adding a command now auto-exports its MCP
tool schema with no hand-sync — the ADR-0004 promise, realized.

**Not tested / deferred:** the JSON-RPC envelope (`Protocol.handle_line/1`), `tools/call`
wiring (name → `parse/1` → provenance → `Dispatch.run/1`), and the loopback HTTP transport
are the next steps; only `:string`/`:integer`/`:boolean` are mapped (richer editor types
raise loudly until a row is added).

### 2026-06-04 — MCP protocol core (`Geex.MCP.Protocol`, ADR-0018 step 1) + adversarial review

**Scope.** The pure JSON-RPC/MCP core: `handle_line/1` (the three outcomes), method
routing (`initialize` with version negotiation, `tools/list` via `Schema`, `tools/call`,
`ping`, the two notifications), and `tools/call` wiring (name → `parse/1` → `Meta.llm`
provenance → `Dispatch.run/1`). Still **dependency-free** (built-in `JSON`).

**Adversarial review.** A 3-agent workflow checked the implementation against the live MCP
(2025-11-25) + JSON-RPC 2.0 specs. It **confirmed correct**: version negotiation, the
`initialize`/`tools/list`/`tools/call` result shapes, error-code usage, `ping`,
notification handling, parse/non-object/`-32600` classification, present-null-id =
request, and the `isError` mechanism. It caught **two real, empirically-reproduced crash
paths**, both now fixed:

1. `handle_line/1` could **exit uncaught** when a dependency GenServer
   (CommandRegistry/Session/Buffer) was down → now contained at the protocol boundary as
   `-32603` (filling the §11 internal-error gap the code never produced).
2. A command whose `run/2` **raises** crashed the shared `Geex.Buffer` → now contained in
   `Dispatch.apply_command/2` as `{:error, {:command_crashed, _}}`; the buffer stays
   alive, state/history untouched, and the tool-call returns `isError: true`.

Also applied (review "should-fix"): bumped the preferred protocol version to **2025-11-25**
(2025-06-18 still supported); per **SEP-1303**, a found tool's invalid arguments now return
an `isError` result (model self-corrects) rather than `-32602` (reserved for unknown
tool / malformed call). Reconciled the docs (§11 currency, §11/§13 `listChanged` —
advertise only when emitted; v0.5 ships bare `{tools: {}}`).

**Automated.** `mix test` → **134 tests, 8 doctests, 0 failures** (was 112+8).
`warnings-as-errors` clean. New: [protocol_test.exs](../test/geex/mcp/protocol_test.exs)
(envelope, id-echo, negotiation incl. back-compat, `tools/list`, `tools/call` incl.
SEP-1303 `isError`, **dead-buffer → -32603**, one-parser round-trip) + crash-containment
tests in `dispatch_test`/`buffer_test`.

**Manual verification** — drove a full session through `handle_line/1` against a live
buffer: `initialize` (negotiated 2025-11-25, advertised `tools: {}`) → `notifications/
initialized` (no reply) → `tools/list` (projected schema) → two `tools/call` inserts
(`hello` → `hello world`, `isError: false`); `Session.snapshot/0` showed the live edits
with history actors `[{:llm,"unknown"}, {:llm,"unknown"}]`.

**Good as of:** the commit carrying this entry. An LLM can drive the full MCP protocol
(list + call) into the live shared undo history with provenance — over an in-memory call;
the **loopback HTTP transport** (Bandit/Plug, first dep) is the next step and makes it a
real connection.

**Not tested / deferred:** the HTTP transport; connection-aware provenance (real `model`
from `clientInfo` + `turn_id`, threaded by the session layer — today `{:llm,"unknown"}`);
`error.data`; `tools/list` pagination; the `listChanged` emission path (§13).

### 2026-06-04 — Loopback MCP HTTP transport (`Geex.MCP.HTTP`, ADR-0018 step 2) + adversarial review

**Scope.** The **Mode 2** transport: a harness *connects* to the running geex over MCP
Streamable HTTP (loopback), so edits land in the live session — dogfood == production.
`Geex.MCP.HTTP` (a `Plug.Router`) adapts `POST /mcp` → `Protocol.handle_line/1`; a Bandit
child bound to `127.0.0.1` is feature-gated in `Geex.Application` (`start_http_mcp`, default
off). **geex's first dependency** (Bandit/Plug — "rent the transport"); JSON stays built-in.

**Adversarial review.** A 3-agent workflow checked it against the live MCP Streamable HTTP
spec + an HTTP security threat model. It **independently re-verified there is no Origin
bypass** (the primary ask) and confirmed the status-code mapping, the `127.0.0.1` bind, and
the body cap. Findings applied:

- **MUST (spec):** validate the `MCP-Protocol-Version` header — present-but-unsupported →
  **400** (2025-11-25 requires it); absent is allowed. Supported list now exposed via
  `Protocol.supported_versions/0` (one source of truth for negotiation + the header check).
- **Should-fix:** Origin host comparison is now **case-insensitive** (`http://LOCALHOST`
  was wrongly rejected); a parse error (`:protocol_error`, no client id) now maps to **400**
  (input the server can't accept) while a well-formed request whose *result* is a JSON-RPC
  error still rides 200; non-POST methods on `/mcp` (GET/DELETE/…) → **405** (was 404).

I also caught and fixed, while writing the live smoke, an **Origin prefix-match bypass**
(`http://localhost.evil.com` would have passed) → exact-host via `URI.parse`.

**Automated.** `mix test` → **152 tests, 8 doctests, 0 failures** (was 134+8).
`warnings-as-errors` clean. New: [http_test.exs](../test/geex/mcp/http_test.exs) — outcome
mapping (200/202/400), `initialize`, body-cap 413, Origin (loopback incl. uppercase, evil,
look-alike-bypass, empty/null/absent asymmetry), the protocol-version header (400/200/absent),
GET/DELETE → 405, 404, and a `tools/call` editing the live buffer.

**Manual verification** — a real Bandit listener on `127.0.0.1:4599` driven over the socket
with a raw `gen_tcp` HTTP/1.1 client: `initialize` → `200` (negotiated 2025-11-25) →
`notifications/initialized` → `202` → `tools/call insert` → `200` (`"hello over http"`,
`isError:false`) → `GET` → `405` → `Origin: https://evil.example.com` → `403`; the live
buffer ended `"hello over http"`. *(`:httpc` hit an OTP `:http_util` quirk; `gen_tcp`
proved the wire directly.)*

**Good as of:** the commit carrying this entry. **A real harness can now connect to a
running geex over loopback HTTP and edit the live shared buffer with provenance** — the
dogfood == production path. The enforced-sandbox rung uses this same connect transport.

**Not tested / deferred:** `geex --serve` CLI ergonomics (today: config `start_http_mcp:
true`); sessions + connection-aware provenance (real model/turn — still `{:llm,"unknown"}`);
IPv6 (`::1`) binding (listener is IPv4-only; `::1` Origin allowed for forward-compat);
remote HTTP / WS / TLS / auth (post-0.5). And the **write-tool surface** (only Insert/Delete
today) must grow to create/edit/delete/rename before a harness's built-in writers can be
denied (ADR-0016 coverage gate).

### 2026-06-04 — Range edit primitive: `replace` (write-tool coverage, coordinate vocab)

**Scope.** The general coordinate/range edit (decided vocabulary: coordinate primitives
first). `Geex.Buffer.Doc.replace/3` replaces a grapheme-indexed `{{r1,c1},{r2,c2}}` range
with text (empty or multi-line); `Geex.Commands.Replace` exposes it as a command/MCP tool.
It **subsumes** multi-line delete (`text: ""`), point insert (empty range), and in-place
edit — so the buffer-level write vocabulary is essentially complete for contiguous edits
(the [ADR-0016](adr/0016-external-harness-integration.md) coverage gate, buffer half).
Registered in the supervision tree alongside Insert/Delete. Still in-memory (file
lifecycle + reconcile is the deliberate next increment).

**Automated.** `mix test` → **163 tests, 8 doctests, 0 failures** (was 152+8).
`warnings-as-errors` clean. New: exhaustive `Doc.replace/3` cases in
[doc_test.exs](../test/geex/buffer/doc_test.exs) (single-line, empty-range insert,
empty-text multi-line delete, multi-line→multi-line, collapse-to-one-line, whole-line,
grapheme-aware, **reversed-range → error**, out-of-range row/col), a `Replace`-through-the-
dispatcher test in `buffer_test`, a `tools/call replace` test in `protocol_test`, and the
`tools/list`/registry assertions updated to include `replace`.

**Manual verification** — over `handle_line/1` against a live buffer: `tools/list` →
`["delete","insert","replace"]`; `tools/call insert "hello world"` then `tools/call replace`
range `{0,0}`–`{0,5}` with `"goodbye"` → buffer `"goodbye world"` (`isError:false`).

**Good as of:** the commit carrying this entry. An LLM can now insert, delete, and replace
ranges in the live buffer over MCP. Buffer-level edit coverage is essentially complete.

**Not tested / deferred:** named line-ops (sugar over `replace`, add if ergonomics warrant);
a diff / search-replace tool (the harness-ergonomic layer that compiles to coordinate
commands — reference: the user's DeepSeek-Moby diff work + hex diff libs); file lifecycle
(open/create/save/rename + multi-buffer + path addressing), which pairs with reconcile.

### 2026-06-04 — File lifecycle slice 2: multi-buffer + MCP operation tools

**Scope.** The third MCP tool category (ADR-0019): hand-written **operation tools**
(`open_file`/`save_file`) that act on `Session`/disk and are **not** recorded as edits.
`Geex.Session.open_file/1` is a race-free find-or-start (serialized in the Session
GenServer; `Path.expand`-normalized; reused without clobbering unsaved edits), buffers now
register by path in `Geex.Registry` (`Geex.BufferSupervisor` + `whereis/1`), and
`Geex.MCP.Protocol` routes `tools/call` by category (operation → `Geex.MCP.Operations`,
else the edit registry) and merges both into `tools/list`. Operation tools project
`inputSchema` through the same `Geex.MCP.Schema` and validate args through the shared
`Geex.Command.cast_args/2` — no drift. A real harness can now **open, edit, and save real
files on disk** over loopback — the precondition for "geex editing geex".

**Hardened by an adversarial review workflow** (4 dimension finders → per-finding
adversarial verification; 17 confirmed). Fixed before commit: ① `Geex.Buffer` is now a
`:temporary` child — a crash no longer silently resurrects it from disk (which would drop
unsaved edits); ② `Buffer.init` uses non-bang `File.read` → an unreadable file fails the
start cleanly as `{:error, {:load_error, posix}}` instead of leaking a `%File.Error{}`+
stacktrace into the model's tool result; ③ `Buffer.save/1` returns `{:ok, path}` so
`save_file` needs one call (no save-succeeded-but-reported-as-`-32603` window, no gratuitous
snapshot); ④ an explicit `"arguments": null` coalesces to empty args (was a hard `-32602`);
⑤ `BufferSupervisor` caps open buffers (`max_children: 1024`) so a runaway open-loop fails
cleanly. Out-of-scope findings (active-buffer monitoring, symlink confinement, plugin name
collisions) were left as documented notes — they belong to concurrent-client / sandbox /
plugin work, not this loopback slice.

**Automated.** `mix test` → **195 tests, 8 doctests, 0 failures** (was 163+8).
`warnings-as-errors` clean. New: [operations_test.exs](../test/geex/mcp/operations_test.exs)
(descriptors, lookup, `{:ok}`/`{:error}`/`{:invalid_args}` shapes, name-disjointness guard),
operation-tool coverage in [protocol_test.exs](../test/geex/mcp/protocol_test.exs) (the full
open→edit→save loop, history-invariant assertion, `args: null`, no-path/no-active-buffer
isError, reuse-without-clobber), `open_file` cases in
[session_test.exs](../test/geex/session_test.exs) (find-or-start, reuse, path normalization,
registry registration), and an unreadable-file clean-error case in
[buffer_io_test.exs](../test/geex/buffer_io_test.exs).

**Manual verification** — a live OTP tree (`Registry` + `CommandRegistry` + `BufferSupervisor`
+ `Session`) driven through `Geex.MCP.Protocol.handle_line/1`: `tools/list` →
`["delete","insert","open_file","replace","save_file"]`; `open_file` a 2-line file → returned
its text (`isError:false`); `insert` → `"hello there\nworld\n"`; `save_file` → `"saved
/tmp/…"` and the bytes landed on disk; `Session.snapshot` showed `history_len: 1` (open +
save recorded **nothing** — the ADR-0019 invariant, live); `save_file` with `"arguments":
null` → succeeded (no `-32602`).

**Good as of:** the commit carrying this entry. A harness can open/edit/save real files on
disk over loopback MCP, every edit a provenance-tagged `%Command{}` in the one undo history,
operations deliberately outside it.

**Not tested / deferred:** `close_file` (no buffer eviction yet — the `max_children` cap is
the interim guard); reconcile (out-of-band disk writes → `:external`, the `:file_system`
watcher — the deliberate next increment, ADR-0017); the diff / search-replace `edit` tool
(ADR-0020); active-buffer death monitoring + Session self-heal (surfaced as `-32603` today,
self-heals on re-open); symlink/hard-link path aliasing (dedup is by lexical path);
concurrent multi-file editing (per-edit targets).

### 2026-06-05 — Reconcile: file-watch + `:external` provenance (Rung 0, the honest floor)

**Scope.** `Geex.Reconcile` (ADR-0017): when something writes an open buffer's backing
file behind geex's back, geex diffs disk against its `EditorState` and replays the change
as a provenance-tagged `%Command{}` — "the file-watcher is just another transport producing
commands". Two layers like `Geex.MCP.Protocol`: a directly-testable **core**
(`reconcile/2` — content-comparison echo-suppression → synthesize one `:external`
whole-buffer `replace` → `Buffer.dispatch` into the changed buffer's history → `mark_synced`)
and a **watcher GenServer** (`:file_system` per-directory; resolves buffers by path via
`Geex.Registry`; degrades to a logged no-op when `inotify-tools` is absent). `:external` is
never fabricated as `{:llm,_}`/`:human`; surfaced-never-silent = `Logger` + the `:external`
command in queryable history; geex-as-observer (disk is truth) is the default, and even an
overwrite of unsaved edits is one **undoable** `:external` command. **geex's ~3rd dependency:
`:file_system`** (Bandit/Plug were 1st/2nd; JSON + diffing stay built-in).

**Hardened by an adversarial review workflow** (4 dimension finders → per-finding
verification; 13 confirmed). Fixed before commit: ① the `:file_system` worker survives a
*normal* backend exit and forwards `:stop` without an `{:EXIT,…}` — the old code dropped
`:stop`, leaving a directory permanently "watched" by a zombie worker (silently never
reconciling again); now `:stop` *and* a trapped `:EXIT` both free the directory for
re-watching. ② `reconcile/2`'s bare `GenServer.call`s could let a target buffer's death
crash the reconciler and cascade-kill every linked watcher → now contained as `{:error,
{:buffer_down, _}}`. ③ reconcile left the buffer `dirty: true` though memory now equals disk
→ added `Buffer.mark_synced/1`, called after a reconcile (geex-as-observer post-condition).
④ ADR-0017's "runs through `Dispatch.run/1`" was inaccurate (run/1 only hits the active
buffer) — amended to `Buffer.dispatch/2` targeting the changed buffer. Verifier-refuted /
out-of-scope findings left as notes: close-event filtering/debounce for mid-write partials
(the proposed `:closed` filter was *wrong* — the backend maps CLOSE_WRITE→`:modified`; needs
a timer, deferred), `@max_watched_dirs` (transitively bounded by `@max_buffers`), symlink
canonicalization (doesn't fire on the Linux/inotify backend).

**Automated.** `mix test` → **212 tests, 8 doctests, 0 failures** (was 195+8).
`warnings-as-errors` clean. New: [reconcile_test.exs](../test/geex/reconcile_test.exs) — the
core (echo-suppression; `:external` synthesis; empty↔content; unicode; non-active-target;
dirty cleared; dead-buffer containment), the watcher glue via injected `:file_event` (changed
file reconciles; equal disk = echo ignored; no-open-buffer no-op; deleted file not reconciled
to empty; `:stop`/unknown ignored), watcher cleanup (`:stop`/`:EXIT` free the dir; unknown
watcher no-op), and `watch/2` lifecycle (no-op when gated off; graceful backend-missing
degradation).

**Manual verification** — a live OTP tree (`Registry`+`CommandRegistry`+`BufferSupervisor`+
`Session`+`Reconcile`): `Session.open_file` triggered `Reconcile.watch` (degraded cleanly —
no `inotify-tools` here — logged, no crash); an external write + the injected watch event
reconciled the buffer to the disk content with `history actors: [:external]`, `version: 1`,
**`dirty: false`**; a second geex save + watch event added no new `:external` (echo
suppressed); and `reconcile/2` on a killed buffer returned `{:error, {:buffer_down, :noproc}}`
with the reconciler still alive.

**Good as of:** the commit carrying this entry. Out-of-band disk writes to an open buffer are
now reconciled into the one undo history as honest `:external` commands — the always-on Rung 0
floor under every enforcement rung (ADR-0016) is real.

**Not tested / deferred:** the real `inotify`/`fsevents` event *source* (the library's job;
`inotify-tools` is absent in this env, so the watcher was exercised via injected events and
the live backend smoke awaits a provisioned host); debounce / close-event coalescing for
non-atomic mid-write reads; deletion + conflict ("reload?") merge UX (geex-as-primary); finer
line-level reconcile diffs (pair with the ADR-0020 `edit` tool); a UI consumer for the
surfaced divergence event.

### 2026-06-05 — The `edit` (search/replace) tool — harness-ergonomic editing on the spine

**Scope.** `Geex.Commands.Edit` + the pure `Geex.Edit.Resolve` (ADR-0020): an LLM edits by
quoting old text and giving new text (the way it's trained), and geex compiles that to the
coordinate `Doc.replace` primitive. Two deterministic tiers **apply** — exact-unique
substring (grapheme-correct: positions via string-prefix splitting, no byte math) and a
whitespace-normalized line window with re-indentation — both **unique-or-refuse**. No fuzzy
*apply* beyond that: a line-presence classifier only shapes the refusal (`:stale` re-read /
`:ambiguous` add-context / `:not_found` quote-exact), which is **stricter than Moby** and
deletes the exact path that caused Moby's silent-duplication scar. `Edit` is **one atomic
command**: `run/2` applies blocks sequentially (each re-resolved against the post-edit doc),
and `Buffer`'s untouched-on-`{:error}` semantics give all-or-nothing rollback for free. One
new arg type `:edits` (the first non-scalar) in `Type.cast` + `Schema.json_type`; Protocol
surfaces the self-correction message. **No new dependency** (built-ins only).

**Two deliberate refinements of ADR-0020** (now amended into the ADR + research): the
matcher applies only the two deterministic tiers (the staleness/anchor reasoning informs the
*refusal*, never a fuzzy apply); and `Edit` is one atomic command applying via `Doc.replace`,
not N separately-dispatched `Replace` commands (the latter gave no atomicity).

**Hardened by an adversarial review workflow** (4 dimension finders → per-finding
verification; 17 confirmed). Fixed before commit: ① **self-overlapping-search miscount** —
`String.split` counts non-overlapping, so `"end\nend"` in `"end\nend\nend"` looked unique
and would have silently edited the first of two real (overlapping) matches; now counts
overlapping occurrences and refuses `:ambiguous` (the exact silent-wrong-location failure the
design exists to prevent). ② **CRLF→LF silent rewrite** — tier 2 trimmed `\r`, flipping a
CRLF buffer to LF on edited lines; now preserves the matched window's line endings.
③ **empty `edits: []`** ran as a no-op that dirtied the buffer + recorded a phantom history
entry; now rejected at the cast boundary (clean isError). ④ the ADR/research were stale
(described the abandoned N-Replace + applying-anchor design) — amended. Verifier-refuted /
cosmetic findings (additionalProperties strictness — a pre-existing house pattern;
non-string-description coercion; perf; message ergonomics) left as-is.

**Automated.** `mix test` → **251 tests, 8 doctests, 0 failures** (was 212+8).
`warnings-as-errors` clean. New: [resolve_test.exs](../test/geex/edit/resolve_test.exs) (the
tiers; self-overlap ambiguity; CRLF preservation; tab + over-indent-clamp reindent; refusal
classification; and a **seeded grapheme-correctness property** — 400 random UTF-8 cases
asserting `resolve + Doc.replace == naive String.replace`, the ADR's #1-risk mitigation made
real), [edit_test.exs](../test/geex/commands/edit_test.exs) (parse/cast; sequential apply;
multi-block drift-induced ambiguity; all-or-nothing rollback through the dispatcher; **replay
determinism** of a recorded `%Edit{}`), plus `:edits` cases in the Type and Schema tests and
edit-tool cases in the Protocol test. *(Three of my own test expectations were initially
wrong — tier-1 exact-substring is more surgical than I'd assumed; the implementation was
correct and I fixed the tests.)*

**Manual verification** — a live OTP tree driving `Geex.MCP.Protocol.handle_line/1`: an
`edit` quoting `"def bar, do: 1"` flush-left against a 2-space-indented buffer matched via
tier 2 and applied **re-indented** to `"  def bar, do: 2"` (`isError:false`); an unmatched
block returned `isError:true` with `"...no matching text found — quote the old text exactly
as it appears in the buffer. No edits were applied."`; `tools/list` exposed `edit` with the
array `inputSchema`.

**Good as of:** the commit carrying this entry. An LLM can now edit by quoting code — the way
it's trained to — while every mutation is still a provenance-tagged `%Command{}` in the one
undo history, applied atomically or refused with guidance, never silently mis-located.

**Not tested / deferred:** empty-search "prepend/create" (refused for now); a generated
(vs seeded-random) property harness (no stream_data dep); the anchor/order *applying* tier
(deliberately not built — refuse-and-re-quote is the safe default); a broader line-ending
contract in `Doc` (the edit tool preserves CRLF in tier 2, but `Doc` still treats `\r` as
content model-wide); an `%Edit{}` in the §15c golden cassette (covered by a dedicated replay
test instead).

### 2026-06-05 — File-operation tools (create/delete/rename/close_file) + reconcile baseline (ADR-0019, amends ADR-0017)

**Scope.** The four **operation tools** that complete the write surface (the ADR-0016
coverage gate, so a harness's built-in writers can be denied): `create_file` (pure disk
create — refuse if file *or* buffer exists), `delete_file` (rm + evict any open buffer),
`rename_file` (disk rename + re-key the open buffer), `close_file` (free a buffer, disk
untouched). Orchestration in the serialized `Geex.Session`; buffer re-keying + synchronous
`unregister` in `Geex.Buffer`; `terminate/1` in `Geex.BufferSupervisor`. Operations are
**not** recorded `%Command{}`s (ADR-0003/0019): they never enter a buffer's undo history.
Invariants enforced: **refuse-never-clobber** (create/rename refuse an existing target);
**never-silently-lose-work** (discarding a dirty buffer on close/delete is *reported*, never
silent); **Registry/buffer consistency** (an evict unregisters synchronously so a re-open
right after sees a clean registry, not the dying pid).

**The rename × reconcile interaction → the buffer-baseline model (an ADR-0017 amendment).** A
dirty `rename_file` is the operation whose post-op disk state can fool the always-on reconcile
floor (ADR-0017): `File.rename` moves the OLD bytes to the new path while the buffer holds
unsaved NEW text, so the destination's own file-watch event looked like an *external* change
and reconcile adopted OLD back over the edits (an undoable `:external` revert, but a surprising
one — and asymmetric with delete/create, which are deliberately reconcile-immune). We surveyed
what mature editors do (VS Code / Emacs / JetBrains all re-key the buffer, preserve the dirty
edits, and treat their *own* file ops as not-external) and landed on the **baseline** model:
every `Geex.Buffer` now tracks a **`synced` baseline** — the disk content it is in sync with
(set on load / `save/1` / `mark_synced/1`) — and `reconcile/2` compares disk against **that
baseline, not the live (dirty) text**. An event whose disk still equals the baseline is no
external change, so unsaved edits are never reverted; the re-keyed buffer carries its baseline
along, so a rename echo-suppresses **for free** with zero rename-specific code. This
*strengthens* the singular command pipeline (it removes a watcher-timing-dependent phantom
`:external` command from history, improving replay determinism) and **subsumes a latent bug**:
previously *any* dirty buffer could be reverted by a spurious event on an unchanged file (the
core compared disk to current text); now it cannot. The root insight — reconcile must compare
disk to a per-buffer *baseline*, the editor-standard model — is exactly how VS Code/Emacs/
JetBrains decide "did the file change underneath me?".

**Hardened by three adversarial review-workflow rounds** (multi-dimension finders →
per-finding independent verification). **Round 1** (the operation tools, 5 dimensions, 10
confirmed of 12): fixed ① **`drop_buffer` crash** — `Buffer.unregister` was an unguarded
`GenServer.call`, so a buffer dying mid-evict crashed the whole serialized Session (its
siblings `dirty?`/`buffer_status` already `catch :exit`; `evict/1` now does too); ②
**scratch-buffer leak** — `terminate/1` returns `{:error, :not_found}` for a non-child
(pathless) buffer, which was left *alive* while reported "closed (discarded unsaved edits)" —
a double lie; `evict/1` now stops it directly; ③ **`rekey_buffer` crash** — `Buffer.rename`
unguarded post-`File.rename`-commit (now `safe_rename/2`, degrading a buffer death to the
logged stale-path branch); ④ **never-saved rename** — a buffer opened on a not-yet-saved path
couldn't be renamed (`File.rename` → `:enoent`); now an in-memory re-key. **Round 2** (review
of the fixes, 8 confirmed of 10) found the *first* echo-suppression design (a one-shot
consumed on the first event) was itself buggy — a cross-directory rename whose dest dir isn't
watched at move time never delivers the move event, leaking a stale mask that could later
swallow a genuine write; a coalesced second event could still revert. **Redesigned to the
standing-until-divergence rule above**, which tolerates the move event arriving late, twice,
or never. **Round 3** (focused review of the redesign, 4 confirmed of 6): the standing rule
is *correct* (the one "high" finding was a docstring **over-claim**, not a code bug — the low
verifier confirmed no work is lost; suppression only fires when disk equals the moved bytes,
i.e. no external *change*, and preserves the unsaved edits); narrowed the over-stated
docstrings to be honest about the accepted save-granularity coarseness, and closed three test
gaps including a **mutation-verified** deterministic test for the `safe_rename` crash-guard (a
stand-in process that exits on the re-key call — removing the `catch` now reliably reddens it).

The three rounds converged the rename suppression on a *correct* but workaround-shaped
mechanism (a standing, content-keyed `expect_echo` mask in the reconcile transport). Round 3
made clear it was patching one symptom of a deeper issue — the reconcile core compared disk to
the buffer's **live text**, which is wrong for *any* dirty buffer — so **before commit we
replaced the entire echo-suppression with the buffer-baseline model** above. Net effect: −~40
lines of transport bookkeeping (`expect_echo`, the `expected` map, the rename-seed helpers),
+1 `Buffer` field and a one-line core comparison; late / duplicate / never-delivered events
become non-issues (the comparison is stateless); and the general dirty-buffer revert is fixed
too. Mutation-verified: reverting the core to compare current text instead of the baseline
reddens 4 tests (the dirty-buffer and rename-preservation cases).

**Automated.** `mix test` → **297 tests, 8 doctests, 0 failures** (was 284+8).
`warnings-as-errors` clean; deterministic across seeds. New coverage: a **dirty buffer is not
reverted** by an event for an unchanged file (`disk == synced` baseline) and **adopts** a
genuine divergent change — at the `reconcile/2` core *and* through the watcher glue; `save/1`
**moves the baseline** (the save echo is ignored, a later external change still caught) and an
adopt **re-baselines** (a re-delivered identical event is ignored) — both mutation-verified;
dirty-rename **not** reverted by the reconcile floor (injected `:moved_to`, repeated); a genuine
divergent post-rename write **is** adopted as `:external` (never-miss half); an event for the
unchanged backing file ignored even after further edits; the `safe_rename` crash-guard
(mutation-verified); the scratch-buffer close (honest, no leak); `close_file` on a *dead*
active buffer (clean result, no Session crash); never-saved-path rename.

**Manual verification** — a live OTP tree driving `Geex.MCP.Protocol.handle_line/1`:
`create_file` returned `isError:false "created …"` and refused a recreate with
`isError:true "already exists: … (use open_file to edit an existing file)"`; `open_file` then
an `insert` left the buffer dirty (`"X-hello\n"`); `rename_file` returned `isError:false` and
**`snapshot.text` stayed `"X-hello\n"`** (unsaved edits preserved) while disk held the moved
`"hello\n"`; `delete_file` reported `"deleted … (discarded unsaved edits)"` and cleared the
active pointer; a missing-file delete refused `:enoent`; a never-saved `open_file` + `close_file`
freed the buffer with the disk untouched.

**Good as of:** the commit carrying this entry. A harness can now create/delete/rename/close
files through geex with refuse-never-clobber + honest discard reporting, and a dirty buffer
(renamed or not) is never reverted by the reconcile floor — it compares disk to each buffer's
`synced` baseline, not its live text, so only a *genuine* change to the backing file is adopted.

**Not tested / deferred:** reconcile is exercised by **injected** `:file_event`s, not a live
`inotify` backend (`inotify-tools` is absent on this WSL box, so the watcher degrades to a
logged no-op there); a live end-to-end watcher test awaits a host with the backend. Coalescing
coarseness remains (a disk that flips away from and back to the baseline inside one coalesced
event reads as unchanged — the transient is lost, but disk equals the baseline so there is no
net change and the edits are preserved): the accepted ADR-0017 save-granularity behavior, not
refined here. The `synced` baseline is whole-file (not yet a line-level diff anchor — the
ADR-0020 myers work could refine the adopted `:external` command without touching the
comparison).

### 2026-06-05 — Per-harness presets + the live loopback dogfood (ADR-0016 Rung 1, ADR-0018)

The slice that closes v0.5's *transport* headline: a real external client connects to a
running geex over loopback **Streamable HTTP** (ADR-0018) and edits a real file through the
**one** command path, with provenance. Plus the checked-in **Rung 1 preset** (ADR-0016) that
points a harness at geex and denies its structured writers — shippable now that the write
surface meets the coverage gate (create/edit/delete/rename over MCP).

New surface: a **serve switch** — `config/runtime.exs` reads `GEEX_SERVE=1` to flip
`:start_http_mcp` on and `:start_terminal` off (a serving node runs headless), with the port
from `GEEX_MCP_PORT` (default `Geex.Application.default_http_mcp_port/0` = 4000); `mix geex.serve
[--port N]` is sugar that sets those then delegates to `mix run --no-halt`. The listener still
binds `127.0.0.1` only. The **Claude Code preset** (`presets/claude-code/`): `.mcp.json`
(`type: "http"`, `http://127.0.0.1:4000/mcp`) + `.claude/settings.json`
(`permissions.deny` = `Write`/`Edit`/`MultiEdit`/`NotebookEdit`). `presets/README.md` frames
the enforcement ladder — a preset is **advisory-by-cooperation, not enforcement**; shell/
subprocess writes are deliberately *not* denied (that is the Rung 1 subprocess-write gap, left
to Rung 0 reconcile's `:external` tagging, closed only by Rung 2 OS-sandbox).

**Manual verification — a live `mix geex.serve` on `127.0.0.1:4000`, driven by an external
`curl` process (a separate OS client speaking the real wire):** `initialize` →
`{protocolVersion 2025-11-25, serverInfo geex 0.1.0}`; `notifications/initialized` → HTTP 202;
`tools/list` → all ten tools (`insert`/`delete`/`replace`/`edit` + `open_file`/`save_file`/
`create_file`/`delete_file`/`rename_file`/`close_file`); `open_file` a real file → its text;
`insert` at `line 0 col 5` → the mutated text returned; `save_file` → `"saved …"` and the
**disk file changed** (`hello world` → `hello, geex world`, confirmed by `cat`). A second proof
drove an edit with `curl` and then read the buffer's live undo history in-process: **one
`Geex.Commands.Insert` with `meta.actor: {:llm, "unknown"}`** — the loopback-HTTP edit is a
provenance-tagged `%Command{}` in the one history. (`{:llm, "unknown"}` is the honest stateless
provenance: an MCP tool-call genuinely arrived through the LLM door; the *model* identity is
connection state the stateless `Geex.MCP.Protocol` core does not yet thread — a deliberate
follow-up.)

**Automated.** `mix test` → **302 tests, 8 doctests, 0 failures** (was 297+8).
`warnings-as-errors` clean; formatted. New coverage: `test/geex/presets_test.exs` pins the
preset invariants with teeth — the MCP endpoint is **loopback only** and on geex's
single-source default port (`Geex.Application.default_http_mcp_port/0`, not a bare literal); the
deny-list covers **all four** structured writers (incl. legacy `MultiEdit`, so it can't silently
drop); and it **does not** deny Bash (pinning the ADR-0016 "shell writes are Rung 0's job"
decision — a future `Bash(...)` deny reddens it) nor Read. The serve port parse is defended:
an empty `GEEX_MCP_PORT` falls back to the default, and a non-numeric / out-of-range value (env
*or* `--port`) fails the boot with a message **naming the variable**, not an opaque
`String.to_integer` / `:gen_tcp.listen` `:badarg` (smoke-checked).

**Hardened by an adversarial review** (4-dimension finders → independent per-finding
verification; 8 confirmed, 2 rejected). Fixed: the deny-list test omitted `MultiEdit` (the one
writer it forgot to pin — a drift hole); `MultiEdit` was presented as a *current* Claude Code
tool when it was folded into `Edit` in 2.0 (README now marks it legacy/back-compat); empty/bad
`GEEX_MCP_PORT` and out-of-range `--port` crashed boot opaquely (now validated + named); the
port test hardcoded `4000` instead of the serve default (now single-source); and — the honesty
fix — the README overclaimed Claude Code "verified end-to-end ✅", when `curl` proved the *wire*
but **not the named harness honoring the preset** (Status now reads "wire + tools + provenance +
save verified with an external client; a live claude-code-honoring-the-preset run still
pending"). Rejected: a "guard against copying the preset to geex's own root" (user-error, not a
defect — though the README now cautions against it) and a `{:llm,"unknown"}` provenance nit
(already honestly documented).

**Good as of:** the commit carrying this entry. `mix geex.serve` brings up a loopback MCP
endpoint; an external client connects, opens/edits/saves real files, and every edit is a
provenance-tagged `%Command{}` in the one undo history — dogfood == production for the transport.

**Not tested / deferred (honest scope of this dogfood):**
- **The named harness itself was not run.** The wire was exercised with `curl`/an external HTTP
  client, which genuinely proves the loopback Streamable-HTTP transport, the tool surface,
  provenance, and save. It does **not** prove that *claude-code* — honoring the checked-in
  `.mcp.json` + deny-list — routes an edit through geex. That live preset-honoring run is the
  open item before the Claude Code preset can be called "verified end-to-end."
- **The reconcile / `:external` clause of the v0.5 criteria was not demonstrated live here.**
  The watcher degrades to a logged no-op on this WSL box (`inotify-tools` absent), so an
  out-of-band write was not auto-reconciled end-to-end; the reconcile **core** is unit-tested
  (the 2026-06-05 file-ops entry above) and a live backend awaits a provisioned host.
- **"Sessions replay" is carried by the §15c cassette, not this dogfood.** Deterministic replay
  is proven by `Geex.Dispatch.replay/2` + the golden-pair cassette test (a pure command-list
  replay over an `EditorState`); there is no `Geex.Session`-level replay entry point yet, and no
  replay step ran in this transcript. This slice closes the *connect + edit + provenance + save*
  clauses; replay stands on the earlier, separate proof.
- **Other first-class presets** (Codex, Gemini, Continue, Roo, OpenCode) are not checked in —
  the same two pieces in each harness's own config dialect, added as named consumers appear
  (presets are ongoing, version-sensitive maintenance — ADR-0016).

### 2026-06-07 — Syntax highlighting: tree-sitter-on-wasm engine + Birds of Paradise theme (ADR-0021/0023)

geex's first **host-in** capability. A net-new BEAM package, `tree_sitter_wasm` (sibling repo,
path dep), is the ARCH-1 highlighter: a Rustler NIF (tree-sitter 0.26.9 `wasm` feature → embedded
wasmtime) that loads a **portable grammar `.wasm`** (`tree-sitter build --wasm`, wasi-sdk) via
`WasmStore::load_language` and returns capture spans `{byte_start, byte_end, capture}`. Wired into
geex behind `Geex.Highlight` (the contract), with bundled json + elixir grammars; rendered by a
capture→`Style`→truecolor-ANSI pipeline (`Geex.Theme`/`Geex.Color`/`Geex.Ansi`) and the **Birds of
Paradise** theme (the author's Zed port, the template others follow).

**Verified:** package suite **8 tests** (load, capture contract, cache reuse, large-input/0 ms
**`:timeout`**, the **parser-reset regression**, malformed-bytes/bad-query error tuples); geex suite
**322 tests + 8 doctests** green, `highlight_test` deterministic across 3 seeds. `mix geex.highlight`
renders the elixir sample live in 24-bit truecolor — keyword-red, string-yellow-italic, an
**escape-purple nested inside the string**, number/atom-blue, comment-brown-italic — Birds of
Paradise faithfully in the terminal. Hardened: the compiled grammar (parser+store+query) is cached
in a `ResourceArc` behind a `Mutex`; the parse is bounded by a wall-clock deadline; a cancelled parse
**resets** the cached parser (the bug the determinism run caught). An adversarial-review workflow
(4 lenses, 12 agents, findings verified) confirmed **no critical/concurrency defects**; two real fixes
landed — `Application.app_dir/2` now returns a tagged `{:app_not_loaded, :geex}` instead of raising,
and `mix geex.highlight` `Mix.raise`s cleanly on an unreadable file (was `File.read!`).

**Good as of:** the commit carrying this entry. `mix geex.highlight lib/geex/ansi.ex` (or any
`.ex`/`.json`, or no arg) prints truecolor-highlighted source; `Geex.Highlight.spans/3` is the
synchronous seam the reactor will call.

**Not tested / deferred (honest scope):**
- **The reactor is NOT built** ([ADR-0022](adr/0022-capability-reactor.md)) — *when* highlighting
  fires (async, debounced, viewport-first off the command stream) is its own later slice;
  `spans/3` is synchronous and runs nothing on its own.
- **Not wired to the live display.** `Geex.Ansi` renders a styled *string*; teaching
  `Geex.Renderer` to emit SGR per `Geex.Cell` (so a buffer paints on the `Screen` grid) is the
  connected follow-up — the colour/attr vocabulary already matches `Geex.Cell`.
- **Only json + elixir grammars are bundled;** user/config-path grammars + the theme importers
  (Zed/Helix near-lossless, VS Code lossy) land with the user-config layer ([ADR-0023](adr/0023-theming-and-extension-loading.md)).
- **`tree_sitter_wasm` is unpublished** (local path dep) and ships **no precompiled NIF**
  (`rustler_precompiled`) yet; its `Highlighter`-convenience-wrapper wasm support is untested
  (the NIF uses `Query`/`QueryCursor` directly), and incremental reparse (persistent `Tree`) is a
  noted follow-up.

### 2026-06-07 — The highlight reactor + display wiring (ADR-0022)

Highlighting now **fires off the command stream** and **paints the screen grid**, closing the two
items the previous entry deferred. Two slices + a review pass.

**Reactor.** `Geex.Buffer` gained a post-dispatch change emit (`subscribe/2` + a monitored-subscriber
set; `{:geex_buffer_change, buffer, version}` after each successful dispatch — a plain `send`, never
blocking). `Geex.Highlight.Reactor` is one `:temporary` process per buffer: it subscribes, and turns
each change into an **async, coalesced, latest-wins** whole-buffer pass run in a throwaway task
(`<=1` in flight; a burst collapses to one re-highlight of the newest text), keeping the spans as a
**view-local overlay** (`highlights/1`) — never through `Dispatch`, never in history. It monitors its
buffer and follows its life (crash isolation). Started from `Session.open_file` via `watch/2`, gated
`:start_highlight` (off under `mix test`, like reconcile).

**Display.** `Geex.Sgr` encodes any `Geex.Cell` colour (`:default`/`{:ansi}`/`{:xterm}`/`{:rgb}`) to
SGR. `Geex.Highlight.Paint.to_screen/6` projects text + spans + theme onto a `Geex.Screen` (grapheme
walk tracks the byte offset for multibyte; `scroll` picks the first visible line). `Geex.Renderer`
now emits SGR — one cursor-move + escape + chars + reset per same-style run; a **plain run emits no
SGR**, so all prior renderer output is byte-identical. `Geex.Ansi` was refactored onto the shared
`Paint` + `Sgr` with identical public behaviour.

**Verified:** **339 tests + 8 doctests** green; the reactor + paint suites deterministic across 3
seeds. Reactor tests cover the initial pass, **fires-on-edit** (a dispatched insert re-highlights),
**latest-wins coalescing** (a burst converges to the newest version), buffer-death cleanup, and the
race-free `stop`/`rewatch`. Display tests cover SGR runs/splits/plain-unchanged, projection
(styled/unstyled/scroll/multibyte/CRLF), and **end-to-end** (`Highlight.spans` → `to_screen` →
`Renderer.diff` → truecolor bytes). A 3-lens adversarial-review workflow (concurrency / render /
lifecycle) found **no critical defects**; four real fixes landed: CRLF-as-one-grapheme in the
projection, mid-grapheme style lookup, a stale reactor grammar after a rename (added
`Reactor.rewatch/2` + synchronous-unregister `stop/1`), and a too-broad buffer `:DOWN` clause.

**Good as of:** the commit carrying this entry. In dev, opening a `.ex`/`.json` file starts a reactor
that re-highlights on every edit; `Geex.Highlight.Paint.to_screen/6` + `Geex.Renderer` render it in
truecolor.

**Not tested / deferred (honest scope):**
- **No live editor loop yet** — nothing currently *calls* `to_screen` against an open buffer's
  overlay each frame; the projection + reactor are proven by tests and the `Renderer.diff` path, not
  by an interactive TUI (that is the minibuffer/TUI thread). So a human has not yet *watched* a
  buffer recolour as they type; the wiring underneath it is in and tested.
- **Whole-buffer** highlight + projection — **viewport-first** (reactor) and viewport-scoped
  projection are the paired ADR-0022 tuning refinements, along with a **debounce** interval (today
  coalescing is purely in-flight-gated).
- **`rename` to a different language is re-evaluated, but only when `:start_highlight` is on;** under
  `mix test` the rewatch stops the stale reactor and does not restart (gate off), as the test asserts.

### 2026-06-08 — Dynamic MCP port + themes-as-data (ADR-0018 / ADR-0023 / ADR-0024)

Three threads from a design discussion, built overnight.

**Dynamic MCP port (ADR-0018).** geex stops hardcoding 4000 — it asks the **host** for a free port
(like pharos's `port = 0`). `Geex.MCP.Port.resolve/1` (`0` → a free loopback port via bind-0/read/
close; `N` → `N`), `announce/1` (log `geex MCP: serving <url>` + write `GEEX_MCP_PORT_FILE` when set,
for headless discovery). `Geex.Application` resolves the requested port (default `0`) and orders a
run-once announcer Task **after** Bandit, so a bind failure leaves no stale port file. `mix geex.serve`
/ `GEEX_SERVE` default to auto; `--port N`/`GEEX_MCP_PORT=N` pin; the checked-in presets stay the
pinned-4000 example. **Verified:** 6 `Geex.MCP.Port` tests + **smoke-verified end-to-end twice** —
`mix geex.serve --port 0` bound `:43760`/`:45854`, announced + wrote the port file, and a real MCP
`initialize` round-tripped. The announcer-after-Bandit ordering came from the adversarial review (a
stale-port-file-on-bind-failure finding).

**Themes are data (ADR-0023).** BoP shipped as a hardcoded Elixir module — a violation of ADR-0023
§1 ("themes are data, never code"). Now: a **native JSON theme format** keyed on tree-sitter captures
(bare hex = fg; object adds bg + attrs); `Geex.Theme.load/1`/`from_json/1` (validating, **never raises
on a bad file** — tagged `{:read,_}`/`{:bad_json,_}`/`{:missing,_}`/`{:bad_color,_,_}`), `bundled/1` +
`default/0`; `Geex.Color.parse/2` the safe parser. `priv/themes/birds-of-paradise.json` is the bundled
default **and** the reference. `Geex.Theme.Import.Zed` reshapes a Zed theme onto the native map + reuses
the loader (near-lossless — Zed keys on captures). **Verified:** 16 tests incl. validate/malformed/
missing-field paths and importing the **frozen real Zed BoP fixture**, asserting it matches the native
port for shared captures; the data-file `default()` reproduces the old hardcoded theme exactly (all
prior theme/paint assertions unchanged). Full suite: **357 tests + 8 doctests**.

**TUI extraction + dogfooding ([ADR-0024](adr/0024-tui-core-extractable.md)).** Decision recorded, not
code: the NIF-free `:prim_tty` TUI core is an extractable package candidate but stays in geex until
mature (wcwidth/mouse) + a second consumer; and the **live visual dogfood is gated on the interactive
TUI loop** (not built) — the wiring underneath is tested, the loop is the next visible milestone.

**Not tested / deferred:** config-path **user themes** (the install story — declare a path in config)
land with the user-config layer, now specified in [ADR-0025](adr/0025-user-config-layer.md); the
loader/format here is what they'll use. The dynamic port is
resolved up front (small pre-bind window) rather than read back from Bandit (pharos's `after_start`) —
acceptable on loopback; a Bandit read-back is the zero-window follow-up.

### 2026-06-08 — Display width (wcwidth) + the user-config ADR (ADR-0024 / ADR-0025)

**Display width — `Geex.Width` (ADR-0024 toolkit gap #1).** The render path assumed *one grapheme =
one column*; a single double-width glyph (`字`, wide emoji) desynced every cell after it on the line.
Now `Geex.Width.cells/1 → 0 | 1 | 2`, backed by OTP's pure-Erlang `:unicode_util.is_wide/1` +
`lookup/1` (the same oracle `:prim_tty` falls back to) — **NIF-free**, so the extractable TUI core
stays clean. Wide CJK/emoji → 2, combining marks / controls / explicit zero-width format chars → 0,
ASCII fast path → 1. Wired through a **continuation-cell model**: `Geex.Screen.put_grapheme/4` places
the glyph in a *lead* cell + an empty-`char` *continuation* cell (sharing the lead's style) for the
right half; `draw_text` and `Geex.Highlight.Paint.to_screen/6` advance by display width. The
`Geex.Renderer` needed **no change** — a `""` continuation emits no character and the terminal's own
auto-advance covers column two. **Verified:** 19 tests (width unit — expectations checked against OTP
first, not assumed; `put_grapheme` lead+continuation; Paint wide projection; Renderer emits the glyph
once + the continuation nothing). Full suite **375 tests + 8 doctests**.

**Adversarial review (`width-slice-review`, 2 dimensions × find→refute).** Found **1 critical**, all
else refuted (the width oracle and the lone-continuation invariant held). The critical: a wide glyph
whose **lead is the last column** placed the glyph there while its continuation clipped off-screen —
the renderer then drew a double-width glyph in the final column and overflowed the line (trigger:
`Screen.new(2,1) |> draw_text(0,0,"a中")`). **Fixed:** `put_grapheme/4` now refuses to draw a wide
glyph with no room for its second column — it pads the column blank and advances — with two regression
tests. (The prior test that *asserted* the half-drawn lead was the bug-as-spec; it was removed.)

**User-config layer — [ADR-0025](adr/0025-user-config-layer.md) (Proposed, not code).** Separates the
human's **user config** (theme/grammar/extension paths, later the keymap) from geex's **app/runtime
config** (boot flags/deps). TOML at `~/.config/geex/config.toml` (XDG), precedence `defaults < global
< project < GEEX_* env` cached in `:persistent_term` (pharos pattern). The shipped `Geex.Theme.load/1`
is the path-ready reader; this is the layer that points at it (the userpath-theme install story).
Format **decided: TOML** (comments + pharos parity; the §2a pointer-layer rule — config selects/points
at data files, never inlines them — keeps it shallow so TOML's arrays-of-tables weakness never bites).
The
roadmap gained an **editor-experience** section so this slice is tracked there, not just in ADRs.

**Not tested / deferred:** `Geex.Width` is unit-/render-tested but **not yet seen live** (gated on the
interactive TUI loop, like the rest of the display path); horizontal scroll + a **left-clipped** wide
glyph (its right half at column 0) is a future edge — geex has no horizontal scroll yet. ADR-0025 is a
**decision**, not an implementation: the `Geex.Config` reader, the TOML dep, and the env projection are
the build it specifies.

### 2026-06-08 — The interactive editor loop (ADR-0024), render + input halves

The ADR-0024 milestone: an **event-driven** loop (`Geex.Loop`) that renders the active buffer + its
highlight overlay and accepts typing — the thing that makes the live-highlighting dogfood real.

**Render half (commit `5192f53`).** `Geex.Loop` sits above `Geex.Session` and drives the generic core.
It subscribes to four event sources and coalesces a burst into one repaint (a `repaint?` flag + one
self-posted `:repaint`): **TerminalIO** (resize/keys), **Session** (active-buffer change — new
`Session.subscribe/1` → `{:geex_active_buffer, pid｜nil}`), **Buffer** (text change), and the
**Reactor** (overlay ready — new `Reactor.subscribe/2` → `{:geex_highlights, buffer, version}`, so the
loop wakes on fresh colours instead of polling). A repaint reads `Session.snapshot`, builds the screen
via `Paint.to_screen`, and places a **width-correct hardware cursor** through the new `Renderer.flush/2`
(cell diff + cursor in one write, so the cursor lands after the cells).

**Input half (commit `afb14ba`).** `Geex.Loop.Keymap` maps a key + cursor + text to an action, **purely**:
printable→`Insert`, Enter→newline, Tab→spaces, Backspace→`Delete` (or a `Replace` line-join at column 0,
since `Delete` is single-line), arrows→cursor motion **clamped + wrapping**, Ctrl-Q→quit. Edits dispatch
through `Dispatch.run` on the **one shared path** (human provenance); the cursor moves via the new
`Session.set_cursor/1`. So a human keystroke and an LLM edit travel the identical route.

**Verified:** the pure surfaces — `Loop.cursor_xy`/`frame`, `Renderer.cursor_seq`, the whole `Keymap`
(motion edges, line-join, command coordinates), `Session.subscribe`/`set_cursor`, `Reactor`/`Buffer`
subscribe+unsubscribe. **Full suite 410 tests + 8 doctests.** **Adversarial review** (`loop-slice-review`,
2 dims × find→refute) found **2 confirmed leaks, both fixed**: `Loop.detach` demonitored the old buffer
but never **unsubscribed** from it or its reactor, so across buffer switches the old processes kept the
loop subscribed (sending now-dropped messages) until death — fixed with `Buffer.unsubscribe/2` +
`Reactor.unsubscribe/2` called from `detach` (+ regression tests).

**Still deferred:** vertical/horizontal **scroll** (renders from the top, cursor off-screen-below is
hidden), the **configurable keymap** (this one is hardcoded; the user-config keymap is ADR-0025), mouse,
and truecolor→256/16 degradation.

### 2026-06-08 — Live dogfood, driven autonomously via a tmux pty (commit `cd234e8`)

The `Geex.Loop` GenServer needs a real terminal (raw-mode `:prim_tty`), which this dev box's agent shell
lacks. **tmux supplies one**: run geex inside `tmux new-session` (its own pty), `tmux send-keys` to type,
and `tmux capture-pane -p` (`-e` for ANSI) to read the rendered character grid back — so the TUI is
**drivable and observable headlessly**, no human screenshot needed. The full launch:

    elixir --erl "-noshell -noinput +Bd" -S mix run --no-start -e 'Geex.run("lib/geex/loop.ex")'

**Verified live:** geex paints the file in Birds-of-Paradise truecolor (box-drawing intact), typing
inserts + **re-highlights live**, Enter splits the line, a no-arg launch opens a typeable scratch buffer,
Ctrl-X quits cleanly (terminal restored), and logs land in `<tmp>/geex.log` (no alt-screen splatter).

**Bugs the live run caught — only a real terminal surfaces these — all fixed (`cd234e8`):**
- **Width/height swap.** `:prim_tty.window_size/1` returns `{cols, rows}`; `TerminalIO` + `Loop` read it
  as `{rows, cols}`, so a 100×32 terminal rendered **32 columns wide**. Fixed in the initial size and the
  resize event.
- **Quit keys.** Ctrl-Q is XON (flow control), Ctrl-C is SIGINT — swallowed before a raw-mode app sees
  them. Accept Ctrl-X (reliable) + Ctrl-Q/Ctrl-C; EOF (Ctrl-D) now quits (was: restart the loop).
- **The BEAM break handler.** The runtime reserves SIGINT/Ctrl-C for its `BREAK:` inspect-a-node menu
  (`sigint` isn't in `os:set_signal/2`), so the launch passes **`+Bd`** to disable it; SIGTERM stays
  graceful (so `kill` restores the tty).
- **Log splatter.** Startup `Logger` output painted over the alt-screen; `Geex.run/1` redirects logs to a
  file first (hence `--no-start`, so the redirect precedes the app boot).

**Vertical scroll — added + verified live (commit `54156cb`).** `Geex.Loop.scroll_for/3` (pure) tracks
the cursor: the viewport top edge-aligns when the cursor crosses a boundary, otherwise stays put;
`repaint` threads it through `Paint.to_screen` + `cursor_xy`. Verified in an 80×14 tmux pane on
`loop.ex`: 20 Downs scrolled the view down with the cursor pinned to the bottom row (`cursor_y=13`), 25
Ups scrolled back to the file top (`cursor_y=0`). No scrolloff margin yet (a config knob); horizontal
scroll still deferred.

**Editor chrome — added + verified live (commits `e014d8b` bg-fill, `0c413c8` status+scrolloff, gutter
next).** Three slices, each confirmed in a 100×30 tmux pane on `loop.ex`:
- **Theme background fill** (`Paint.to_screen`): the whole pane carries the BoP editor bg (`{:rgb,55,39,37}`)
  — blank lines + the gaps after short lines + below-buffer all brown; the bg SGR emits once and persists,
  no reset-to-default in the ANSI capture.
- **Status line + scrolloff** (`Loop`): the bottom row shows `loop.ex … line:col` on a reverse-video bar
  (`38;2;55;39;37` on `48;2;230;225;196` — theme fg/bg swapped); `scroll_for/4`'s margin held the cursor
  **exactly 3 rows** off the bottom edge (`cursor_y=25` in a 30-row pane, text rows 0..28) while scrolling,
  with the top-of-file pin riding the cursor above the margin.
- **Line-number gutter** (`Loop.frame` + `gutter_width/1`, [ADR-0027](adr/0027-grid-command-addressing.md)):
  right-aligned 1-based numbers in a width-`f(line count)` left inset (5 cols on the ~370-line file); text
  inset to column 5 and the cursor offset to match (`cursor_x=5` at line start); the **active line's number
  is cream `active_line_number`, inactive ones dim brown `line_number`** (a tmux-capture gotcha: the active
  number inherits the trailing bg-fill's cream and so emits no fresh SGR — confirmed via the top row, which
  has no preceding cell and shows an explicit `38;2;230;225;196`). Numbers track **buffer lines** under
  scroll (showed 9,10,11… not screen ordinals) and restart at 1 at the file top — matching ADR-0027's "the
  gutter number is the command grid's `y`". 431 tests + 8 doctests green.

**SIGWINCH resize — verified live.** `tmux resize-window` on a running geex: 80×24 → 120×30 grew the
status bar from 80 to 120 columns and re-laid-out the pane; → 50×12 shrank it back (status 50 wide, ~11
text rows). Both directions, width and height — the `:prim_tty` resize event reaches `TerminalIO` →
`{:geex_io, {:resize, rows, cols}}` → `Loop` (`Renderer.resize` + repaint). Closes the last unverified
display path.

**Horizontal scroll — added + verified live (ADR-0027-consistent).** `Paint.to_screen` gained an
`hscroll` column offset + a `place/5` helper that clips the **left** edge (which `put_grapheme` doesn't):
a grapheme scrolled past the gutter is dropped, and a wide glyph straddling the left edge shows a blank
in its visible half (the deferred wide-glyph edge from the width slice, now closed; unit-tested with
`中文`). `Loop.frame` reuses the **same `scroll_for/4`** along the column axis (an `@hscrolloff` margin)
and returns the resolved `hscroll` for the loop to persist. Verified in a 50×20 tmux pane on `loop.ex`:
moving the cursor right to column 56 of a long line scrolled the text left by 19 columns (`The
interactive e…` → `ditor loop ([ADR-0024]…`) with the **gutter pinned** and the whole viewport shifting
together (line 1 showed just its tail ` do`); the cursor stayed in the text area (`x=41`); walking back
to the line start **snapped `hscroll` to 0**. 436 tests + 8 doctests green.

**Current-line highlight + vertical scroll bar — added + verified live.** (1) **Cursor-line highlight**:
`Loop.frame` tints the cursor's whole row (gutter + text) with the theme's `active_line_bg` (the last
unused palette colour; BoP `#281C1C66` flattens to ≈`rgb(49,35,33)`, a subtle darkening) — only cell
backgrounds change, the brightened active line number stays. Verified in a 100×30 pane: the cursor row
carried `48;2;49;35;33`; moving down 5 reverted the old row to plain `48;2;55;39;37` and tinted the new
one — the highlight follows the cursor, no bleed. (2) **Vertical scroll bar**: when the buffer overflows
the viewport, the rightmost column is reserved (text renders one column narrower) and shows a dim `│`
track with a bright `█` thumb in the accent/cursor colour (`Loop.vscroll_thumb/3` sizes it ∝ visible
fraction, positions it ∝ scroll). Verified: thumb at the top at scroll 0, travelling to the bottom of the
track after jumping to line 206. The cursor never lands on the bar (it stays in `[gutter, w−1)`). 440
tests + 8 doctests green.

**Horizontal scroll bar — added + verified live.** A **permanently reserved row** above the status line
(row `h-2`; `text_height/1` now `h-2`, so showing/hiding the bar never reflows the text). It fills with the
theme background when there's no overflow and draws a dim `─` track + bright `█` thumb across the text
columns when a *visible* line is wider than the text area (`max_visible_width/3` × `scrollbar_thumb/3`, the
geometry now shared with the vertical bar). Verified in a 60×20 pane: scrolling right to column 71 of a
long line slid the thumb off the left edge (`───████───`); and the **vertical** thumb, after scrolling the
view down to line 163, travelled from the top to the middle of its track — confirming both bars track the
viewport (not the cursor) and move on real scrolling. 442 tests + 8 doctests green.

**Minibuffer (first slice) + Alt keys — added + verified live (ADR-0028).** The bottom row now doubles
as a **modal command input**: `Geex.Minibuffer` (a pure struct — mode / input / grapheme cursor) opened by
**`Alt+M`**, which takes over the status row (a `:` prompt on the plain theme bg, distinct from the
reverse-video status bar) and owns the hardware cursor while open. The `Geex.Input.Parser` learned
**`Alt`/Meta-letter** decoding (`\e`+letter → `{:alt, c}`, atomic so it doesn't clash with bare ESC or
CSI), and the keymap routes `Alt+M` → open and **`Alt+WASD`** → the same motion as the arrows (the
arrow-key alternative). v1 command: a bare line number jumps to that line (clamped); **`0` jumps to the last line**. The motion
keymap grew an arrow-free left-hand Alt cluster: **WASD** (up/left/down/right), **Q/E** (word back/forward,
whitespace-delimited, within-line), and **R/F** (line start/end). (An earlier ERTYUIOP layout was retired
at the user's request in favour of this tighter cluster.)
Cancel is **Alt+N** (paired with Alt+M open) — Ctrl-G dropped at the user's request; Esc still works when it
arrives (a bare ESC otherwise stays in the parser's leftover). Verified live in a 100×30 pane on loop.ex:
`Alt+M`→`:200`→Enter jumped to line 200 (viewport scrolled); `:abc`→**Alt+N** cancelled with no jump,
status restored; `:0`→Enter jumped to the last line (576:1, 575 newlines); from line 1, `Alt+I`→`1:23`
(line end), `Alt+U`→`1:1` (start), `Alt+Y`→`1:11` (word forward, start of `Geex.Loop`). 459 tests +
9 doctests green.

**Still unverified live / not built:** the keymap-capability/Kitty-protocol model
([ADR-0026](adr/0026-terminal-input-model.md)); **mouse** (so the scroll bars can't be dragged yet —
captured as a follow-up); **scroll keybindings** (PageUp/Down, line-scroll, horizontal — part of the
keymap work, [ADR-0026](adr/0026-terminal-input-model.md)); truecolor→256/16 degradation.

### 2026-06-09 — BUG-1 (typing flicker) fixed: atomic frames + conditional cursor

Closed [bugs.md](bugs.md) BUG-1. A research workflow's adversarial pass pinned the root cause against
the code: the renderer already diffs and writes one frame per syscall, but each frame was **not atomic**
(no synchronized-output) and **re-emitted `\e[?25h`** every frame, resetting the cursor blink — *not*
the "cursor teleports across changed runs" theory (refuted by 2 of 3 skeptics: the cursor is emitted
last in a single `:prim_tty.write` *by design*, [renderer.ex](../lib/geex/renderer.ex) `flush/2`). The
wide-glyph continuation-cell `""` one skeptic flagged was checked and is correct-by-design, not a bug.

**Fix** in `Geex.Renderer`: a pure **`frame/3`** wraps each frame's `[diff, cursor-delta]` in
`\e[?2026h … \e[?2026l` (DEC mode 2026 — terminals that lack it ignore the unknown private mode), shows
the cursor (`\e[?25h`) only on a hidden/nil→shown transition, and repositions it only when the diff
moved it or the cursor itself moved — so a settled cursor on an unchanged frame writes nothing. The
GenServer remembers the last-emitted cursor (`cursor:` in state); `flush/1` (cells only) invalidates it
to `nil`.

**Verified.** 8 new `frame/3` unit tests pin every cursor transition + the BSU/ESU wrap (a settled
no-op frame → `[]`; first frame shows+positions; hidden↔shown; reposition-without-show when only the
diff moved). **466 tests + 9 doctests** green, `--warnings-as-errors` clean. **Live (100×30 tmux pane
on loop.ex):** renders normally (gutter / text / vertical scroll bar / status `1:1`); typing `ABC`
advanced the cursor `5:0`→`8:0` and inserted into row 1; `Alt+S`×3 moved it to `8:3` (column preserved)
and it held stable; `Ctrl-X` quit clean; the source on disk was untouched (typed, never saved). The
*visual* "flicker is gone" call is the user's — `capture-pane` shows final cell state, not intermediate
frames — but the byte-level fix is proven by `frame/3` and the live run confirms no render regression.

**Deferred (bugs.md note):** trimming per-keystroke damage (`highlight_line/4` re-tints the active
line's whole-width bg every frame) is a layered perf win on non-2026 terminals, not part of this fix.

### 2026-06-09 — BUG-2 (line-tail flicker) fixed: optimistic highlight-overlay shift

Closed [bugs.md](bugs.md) BUG-2. After BUG-1, the user still saw the **tail of the edited line
shimmer while typing**, and confirmed the tell: a **no-grammar scratch buffer doesn't flicker**,
so it was the **highlighter's two-pass repaint**, not the renderer. The immediate post-keystroke
repaint painted with the *previous* text's spans (byte offsets now shifted by the edit) → colours
past the cursor misaligned for one frame until the async re-highlight landed; the misalignment
clusters at token boundaries near line ends.

**Fix.** The buffer emits the edit's **byte footprint** `%{at, removed, added}` on its change event
(`Geex.Edit.Footprint.of/2` + the new `Doc.byte_offset/2`) — carried on the *event*, so it works
for human, agent, and reconcile edits alike. The reactor shifts its overlay across the footprint
(`Geex.Highlight.Span.shift_all/2`) into an **optimistic** overlay exposed by a new `Reactor.render/1`,
which the loop paints — so the immediate frame is colour-aligned; the exact re-highlight supersedes
it. `highlights/1`/`await/3` stay exact, so nothing else is perturbed. The loop already repaints on
every buffer-change, so pointing it at `render/1` was the whole loop change.

**Adversarial review** (`bug2-optimistic-overlay-review`, 4 dimensions × find→verify, 14 agents):
**5 confirmed of 10, all fixed.** Two `medium` were real residual flicker of the same class — the
span-shift boundary was asymmetric-wrong (a char typed at a token's *start* stretched the token
over it; fixed with `shift_start` strict-`<` / `shift_end` inclusive-`<=`, with the symmetric tests),
and an `:unknown` footprint (multi-block `edit`) regressed the overlay buffer-wide (now retains the
prior overlay, with a reactor test). Two `low`: the loop's two-read text/overlay version-skew window
(documented at the read site — one-frame, self-correcting, reachable only via a concurrent MCP/
reconcile edit) and a stale `subscribe/2` docstring (fixed).

**Verified.** New pure tests pin the shift math (`span_test` incl. the start/end boundary asymmetry
+ the "typed char between two tokens stays neutral" case; `footprint_test` incl. multibyte/CRLF/
cross-line; `doc_test` `byte_offset`) and the wiring (`reactor_test`: `render/1` returns the shifted
overlay while `highlights/1` stays exact; `:unknown` keeps the overlay; `buffer_test`: the 4-tuple
footprint event). **503 tests + 9 doctests** green, `--warnings-as-errors` clean. **Live (100×30 tmux
on loop.ex):** typing `xyz` then a 13-key burst into highlighted Elixir inserted correctly, the cursor
tracked `5:0`→`8:0`→`18:0`, the final colouring was correct, nothing crashed, the source on disk was
untouched. As with BUG-1 the *visual* "flicker gone" is the user's call — `capture-pane` shows only
the settled frame, not the optimistic one — but the shift math is proven by the unit tests.

**Groundwork:** the `{at, removed, added}` footprint is exactly tree-sitter's `Tree.edit` input — the
deferred incremental-reparse optimization (ADR-0022) now has its plumbing.

### 2026-06-09 — Sticky goal column for vertical motion (a user nice-to-have)

Up/down used to clamp the cursor to each line's end and let the column erode toward the front through
short lines. Now vertical motion keeps a **goal column**: pure helpers on `Geex.Loop.Keymap`
(`vertical?/1`, `goal_column/2` → `:eol | col`, `apply_goal/3`) decide what to keep, and `Geex.Loop`
holds the goal in its state (frontend-local, like scroll). The goal **refreshes** after every
non-vertical cursor change (a move/edit/go-to-line) and **persists** across a run of up/down; it is
`:eol` when the cursor sits at a line end, so vertical motion then **tracks the end** of each line
(empty lines included). 5 new pure keymap tests.

**Live-verified** (100×30 tmux, a crafted file `L0=10 / L1="hi" / L2=empty / L3=13`):
- **Goal survives short + empty lines:** col 7 → Down clamps to col 2 (`hi`) → Down to the empty line
  (col 0) → Down **restores col 7** on L3 (`cursor_x` 11→6→4→11).
- **End-stickiness:** `Alt+F` to L0's end (col 10) → Down to `hi`'s end (col 2) → Down to the empty
  line (col 0) → Down to **L3's end** (col 13) (`cursor_x` 14→6→4→17).
- **Horizontal move breaks stickiness:** from L3's end, `Left` refreshes the goal to col 12; Up to the
  empty line then Down returns to **col 12, not 13** (`cursor_x` 16, confirming the `:eol` goal was
  correctly replaced). **508 tests + 9 doctests** green.

### 2026-06-09 — Selection + clipboard (highlight mode, copy/cut/paste)

The Selection primitive (ADR-0029, now **Accepted**) wired into the interactive loop + the clipboard
(ADR-0015), in three verified commits. **A** (`0225098`): `Geex.Clipboard` (global ring register;
push/top/ring, capped, empty-push is a no-op) + `Doc.slice/2` (the read sibling of `replace/3` — text in
a half-open grapheme range; `slice` then `replace`-with-`""` is a cut). **B** (`8d7a4c2`): the loop holds
a live `%Selection{}` (frontend-local, cursor = active end); `Alt+H` starts, motion extends, `Alt+Z`
select-all, `Alt+N`/Esc clear, and edit / go-to-line / buffer-switch / **any buffer change** clear it;
`Paint.to_screen` tints selected cells with `palette.selection`, the cursor-line tint suppressed while
selecting. **C** (`aa47d27`): `Alt+C`/`X`/`V` copy/cut/paste — copy = slice → push (no edit); cut = push
+ a recorded `Replace(range,"")`; paste = `Clipboard.top` baked into an `Insert` (or a `Replace` over a
selection — paste replaces a selection), cursor lands past the inserted text.

**Live-verified in tmux:** Alt+H + Right×6 tints "defmod" (half-open `[0,6)`) with `48;2;92;50;40` while
keeping the keyword-red fg; Alt+Z tints the whole visible buffer + jumps to the end; Alt+N clears (SGR
count 1→0); in a scratch buffer cut→paste round-trips, copy→paste **duplicates** ("hello" → "hellohello"),
paste **replaces** a selection, a partial cut leaves the remainder.

**Adversarial review** (`selection-clipboard-review`, 4 dimensions × find→verify, 15 agents): **8 of 11
confirmed.** Fixed: a **collapsed selection** (Alt+H with no motion) copy/cut pushed `""` and (cut)
recorded a no-op edit + dirty flag → copy/cut now no-op on `collapsed?`, and `Clipboard.push("")` is a
guarded no-op (defense-in-depth, unit-tested); a **stale selection survived out-of-band agent/reconcile
edits** (a later copy/cut would slice the wrong region) → the loop now clears the selection on every
buffer change. Deferred (low, documented in `paint.ex`): a multi-line selection's ragged right edge / no
tint on empty lines' trailing region; the CRLF `\r` selection-vs-render column mismatch (the pre-existing
cursor-vs-Paint CRLF gap). **Re-verified live:** after the fixes, a collapsed-selection copy is a no-op
(paste still yields "abcabc", clipboard not clobbered). **526 tests + 9 doctests** green,
`--warnings-as-errors` clean.

**Scoping:** the **typed** `copy`/`cut`/`paste` verbs ride the later catalog/palette chunk (they need the
command parser); the `Alt` bindings ship now.

### 2026-06-09 — Undo/redo engine (ADR-0031) + the two deferred Paint selection fixes

Two threads in one pass. **(1) The deferred selection-render polish from the 2026-06-09 selection chunk**
(documented in `paint.ex`): `Paint.to_screen` now **splits on `\n` like `Doc`** and walks each line's
graphemes, so a `\r` is content at its Doc column (CRLF lines keep the cursor/selection column model;
`\r\n` is no longer folded into one terminator grapheme) — and a line whose **trailing newline** falls in
the selection fills from its content end to the right edge, so a multi-line selection reads as fully
selected instead of ragged. Byte offsets stay aligned (`+1` per `\n`), so span colouring is unchanged.
New paint tests cover both (the multi-line newline fill + the CRLF `\r` column); the existing CRLF test
still passes (the `\r` is zero-width, so it draws nothing — only the column model moved).

**(2) Undo/redo, freshly built** ([ADR-0031](adr/0031-undo-redo-history-operations.md), **Accepted**) — the
history existed (ADR-0014) but nothing reverted it. `Geex.Buffer.undo/1` / `redo/1` via **replay-from-base**
(an immutable `base` `EditorState` + `Dispatch.replay/2` over the remaining history — the §15c backbone's
second use); a `redo` stack cleared by any fresh `dispatch/2`; `dirty` recomputed against the `synced`
baseline (undoing back to saved is clean); each returns the **affected command** so the *view* places the
cursor (undo → the edit's start, redo → its landing) — the cursor stays view-local (ADR-0014). Undo/redo
emit a `:reset` change; the reactor **drops its optimistic overlay** on `:reset` (undo makes `version =
length(history)` go *backwards*, which would otherwise freeze a stale higher-version overlay across a run
of undos). Keys: `Alt+Z` undo, `Alt+Shift+Z` redo (the one case-sensitive Alt chord); select-all moved to
`Alt+B`.

**Live-verified in tmux** (`/tmp/geex_undo_test.ex`, a real `.ex` buffer → grammar/reactor live): type
`XYZ` → `Alt+Z`×3 reverts char-by-char with the cursor landing at each undone edit's start and highlighting
re-deriving; `Alt+Shift+Z`×3 rebuilds with the cursor at each landing; an extra redo and undo-**past-base**
are clean no-ops (editor stays responsive, types `Q` after); `Alt+B` tints the whole buffer (`48;2;92;50;40`)
incl. the multi-line newline fill while keeping syntax fg; quit via Ctrl-X; the disk file is **never written**.

**Adversarial review** (`undo-redo-paint-review`, 5 dimensions × find→verify, 10 agents): **2 of 5
confirmed** (both medium, both the reactor `:reset` path; the undo mechanism, Paint restructure, loop
cursor, and keymap dimensions found nothing real). Fixed: (a) dropping the optimistic overlay on `:reset`
was only **half** the fix — `render/1` still served the stale pre-undo **`result`** for the *whole* async
re-highlight window (not "one frame"), painting byte-misaligned colours on the reverted region until the
corrective pass landed → a pure `render_overlay/1` now **suppresses a `result` stranded ahead of an
in-flight pass at a lower version** (serves `nil` → unstyled, which beats wrong colours); (b) the `:reset`
path had **no test** → added a `:reset` integration test (mirroring the `:unknown` one) + five pure
`render_overlay/1` branch tests. **Both fixes mutation-confirmed** (reverting either makes exactly those two
tests fail). **541 tests + 9 doctests** green, `--warnings-as-errors` clean.

**Scoping:** the **typed** `undo`/`redo` verbs (agent/palette twin) ride the catalog + view-action build
([ADR-0030](adr/0030-view-action-tool-category.md)); insert **coalescing** (per-keystroke undo for now) and
the `O(n)` replay-per-undo are documented deferrals.

### 2026-06-09 — Undo/redo flicker fix: ride the forward-edit overlay path (ADR-0031 §5 revised)

The user reported a **flicker on undo/redo**. Diagnosis (and honest self-correction): the first cut emitted a
`:reset` change → the reactor dropped its optimistic overlay and re-highlighted from scratch → the reverted
region painted **unstyled** for the whole async re-highlight window. That was *more* visible than the
near-aligned stale frame it replaced — the review fix optimized correctness over flicker. The proper fix makes
undo/redo ride the **same optimistic byte-shift path as forward typing** (which doesn't flicker — BUG-2's win):

- **`Geex.Edit.Footprint.between/2`** — the minimal byte splice between two texts (`:binary.longest_common_
  prefix`/`suffix`, capped so they can't overlap), in the *before* frame. A single undo/redo reverts exactly
  one contiguous command, so this splice is **exact**; undo/redo emit it instead of `:reset`, and the reactor
  shifts its overlay across the revert just like a forward edit.
- **A monotonic `seq` on `Geex.Buffer`** (incremented on every dispatch/undo/redo; *distinct* from `version =
  length(history)`, which goes backwards on undo). The reactor now orders overlays by `seq`, so its
  `keep_optimistic` "newer = higher" assumption survives an undo — which is exactly why the blunt `:reset` was
  needed before. With the byte-shift + the monotonic seq, undo/redo need **no special reactor case**: the
  `:reset` `shift_overlay` clause AND the interim `render_overlay/1` version-guard are both **removed**
  (`render` is back to `optimistic || result`).

**Live-verified** (tmux, demo `.ex` buffer): typing `x` before `defmodule` breaks the keyword (no longer
keyword-red); `Alt+Z` undo **restores** the keyword colour and the text — undo re-highlights correctly through
the normal path. (The flicker itself is an intermediate frame `capture-pane` can't show, so the "flicker gone"
call is the user's — same caveat as BUG-1/BUG-2; the mechanism is proven by the unit tests below.)

**Tests:** 7 `Footprint.between/2` cases (append/inverse/middle/replace/multibyte/overlap-cap/empty); buffer
tests for the byte-footprint emit on undo + `seq` monotonic across dispatch/undo/redo while `version` tracks
history length; reactor tests that an undo-shaped (removing) footprint **shifts** the overlay (not reset) and
that undo re-highlights end-to-end on the monotonic seq (`await(seq=2)` after an undo, comment capture gone).
Removed the now-obsolete `:reset` + `render_overlay/1` tests. **545 tests + 9 doctests** green,
`--warnings-as-errors` clean.

**Adversarial review** (`undo-flicker-fix-review`, 4 dimensions × find→verify, 7 agents): **0 of 3 confirmed**
— all three findings refuted on verification (the `between/2` splice validity, the `seq` increment paths, and
the `optimistic || result` simplification all held up). ADR-0031 §5 rewritten (byte-footprint + monotonic seq;
the `:reset` first cut kept as a revised-from note).

### 2026-06-09 — The typed command surface: `line` view action + minibuffer verbs (ADR-0030 → Accepted)

The user green-lit "commands starting with `line 1` etc." — the ADR-0030 build. **(1) The fourth tool
category is real:** `Geex.MCP.ViewActions` ([view_actions.ex](../lib/geex/mcp/view_actions.ex)), field-spec
→ `tools/list` (now 11 tools: 4 edit + 6 operation + `line`), a fourth `tools/call` route. `line/1` is **the**
go-to-line resolution: 1-based, `0` = last line, clamped; the loop's `run_command` hack is **deleted** — bare
`N`, typed `line N`, and `tools/call line` converge on it (ADR-0030 §3 as decided). **(2) The typed verb
surface:** `Geex.Loop.Verbs` (pure parser) + the loop's extracted `apply_action/4` — chords (`Keymap`) and
verbs share **one action vocabulary**, so `copy` ≡ `Alt+C` by construction. Verbs: `line N`/bare `N`,
`copy`/`cut`/`paste`, `undo`/`redo`, `highlight`/`select` (+ ` all`), `save`, `quit`/`exit`, `no`. **(3)
Parity extras:** `Ctrl-O` = save (the ADR-0026 reserved chord — the TUI previously had *no* save path);
typed `save`/`quit`. **(4) Agent visibility:** `Session.set_cursor` now notifies view subscribers
(`{:geex_cursor, cursor}`, **excluding the setter** so the loop's own moves aren't echoed into double
repaints) — an agent's `line` call repaints the TUI.

**Live-verified in tmux:** `:3`, `:line 1`, `:0` (last) all jump (status 3:1/1:1/4:1); typed
`copy`→`paste` duplicates and `undo` reverts; `Ctrl-O` clears the dirty marker and writes disk; typed
`quit` exits; an in-VM "agent" calling `ViewActions.line(3)` at t+12s moved the cursor 1:1→3:1 **with zero
keystrokes**, and (after the review fix) **cleared a live selection** (tinted rows 1→0).

**Adversarial review** (`typed-commands-review`, 4 dimensions × find→verify, 17 agents): **7 of 13
confirmed** (3 were one defect found thrice). Fixed: (a) MEDIUM — the `{:geex_cursor}` handler only
repainted, leaving the loop's **selection and goal stale** (a following motion would extend a phantom
selection across the jump; a cut would grab anchor→landing) → the handler now mirrors `jump_to_line`
(clear selection, refresh goal); (b) MEDIUM — `ViewActions.line/1` makes bare Session calls, so typed
`line N` **lost the loop's exit-containment** (a dead Session/stale buffer pid could crash the Loop, a
regression vs the deleted hack) → `safe_view_line` catch on the loop door (the MCP door already had
-32603 containment), plus the root hardening: Session's `:snapshot` now **guards the buffer call**
(dead pid → `:no_active_buffer`, never takes Session down) and **clamps the merged cursor to the text**
(the stored view cursor is unvalidated and can be stale-of-range after a race or buffer switch); (c) LOW
— `Verbs` accepted **signed** numbers (`-0` would silently mean "last line", `+5` parse as 5) → digit-
gated; (d) LOW — typed `no` parsed as a plain cancel, so the typed surface **couldn't clear a selection**
→ `no` is now the true `Alt+N` twin (`:select_clear`; degrades to cancel with nothing selected).
**576 tests + 9 doctests** green, `--warnings-as-errors` clean.

**Scoping:** the verb table is hardcoded v1 — it re-bases on the **catalog** when the palette lands
(ADR-0028); `scroll` / coordinate `select` / grid `goto x y` are the next view-action members; typed
`open`/`new`/`close` wait for path completion (the finder).

### 2026-06-09 — Grid commands: the human picking surface (ADR-0027 built)

The differentiator. Coordinate-addressed `copy`/`cut`/`goto` with a display-column **ruler** + **grid-line
overlay**. Two commits. **A** (`11d7af1`) — the pure, replay-safe core: `Geex.Coord` (`%Coord{x,y}` +
`Coord.Range`; `parse/1`, `to_caret/2`, `to_span/2` — inclusive→half-open, clamp-x, EOF-error) +
`Width.col_at_display/2` (display column → 1-based grapheme `x`; a wide glyph owns two display columns, both
map to it) + `Screen.translate_y/2`. All grapheme/pure — the ADR-0027 §2 safety property (a width-table
change can mis-*render* but never mis-*address*). **B** — grid mode: `Alt+G` opens the minibuffer in `:grid`
mode and the repaint shows the **contextual** ruler (top row, `hscroll`-locked, reserved via `translate_y`)
+ the **dotted `┊` grid-line overlay** (every 5th display column, every 10th brightened, two-tone palette-
derived, drawn only on blank cells — indent-guide style, never over a glyph). `Verbs.parse_grid` parses
`copy`/`cut <range>` and `goto`/bare `<coord>`; the loop casts display→grapheme per endpoint, resolves via
`Coord`, and `copy`/`cut` reuse the clipboard ops by setting the resolved span as the (briefly visible)
selection. The key simplification: `y` is the gutter number (already logical, scroll-independent), and the
display→grapheme cast is **pure** (`hscroll` only positions ruler ticks) — so the "viewport-relative" mode
the ADR fretted over is just a pure cast.

**Live-verified in tmux** — incl. the one fragile seam (the display↔grapheme cast, ADR-0027 §"Verification"):
the ruler shows `…7890123…`, the dotted rules land in the blank cells under their ticks; `goto x5 y2` →
status 2:5; `copy x3 y2 - x5 y2` then paste duplicates "def". On a **wide-glyph** line `x中yz hello`:
`goto x4` lands on grapheme 3 (`y`, *not* 4), `x2`/`x3` both map to `中`'s grapheme, and `cut x7-x11` removes
"hello" — the cast honours `中`'s two columns exactly. Chrome clears on submit. (Manual confirmation; the
`cursor_x`-oracle *automated* test stays deferred.)

**Adversarial review** (`grid-commands-review`, 4 dimensions × find→verify, 6 agents): **1 of 2 confirmed**
(live-reproduced). Fixed (medium): `grid_clip` built the selection **unconditionally**, so a range whose
endpoints both overshoot a short line (`copy x5 y1 - x9 y1` on a 2-char line) resolves to a **collapsed**
span; `do_copy`/`do_cut`'s collapsed-guard early-returns *without* nilling it, leaving a truthy-but-collapsed
`%Selection{}` that the next motion turns into a **phantom highlight** → `grid_clip` now nils the selection on
the collapsed path (a real no-op). Re-verified live: a collapsed grid-copy + motion shows **0** selection-
tinted cells. **606 tests + 9 doctests** green, `--warnings-as-errors` clean.

**Scoping:** this is the **human** picking surface only. The **agent/buffer-absolute** grapheme form (a
`Geex.Command.Type` `:coord` cast + a grid edit tool), **block**/**multi** ranges, easy-motion jump labels,
and the `cursor_x`-oracle automated cast test are documented deferrals (ADR-0027 amendment).

### 2026-06-09 — Command palette: `Alt+P` fuzzy browser over the catalog (ADR-0028 §3, commit `62d52e0`)

*Entry written 2026-10-14 from the commit record and session notes — the slice shipped without one.*

The first discovery surface. `Geex.Fuzzy` (pure subsequence `score/2`: greedy O(n) walk, compounding
contiguous-run + word-boundary bonuses, so prefixes beat scattered acronyms — `sa` ranks `save` above
`select all`); `Geex.Command.Catalog` (+ `Catalog.Entry`, its own file) = the one structured
`{name, description, invoke}` list, `invoke` either `{:action, atom}` (→ the shared `apply_action/4`) or
`{:typed, prefix}` (→ hand off to `:command` mode pre-filled, e.g. `line `); `search/1` bands name matches
above description-only ones. The `:palette` minibuffer mode: `input` = filter, a new `sel` field = the
highlighted row (reset on every edit), a candidate popup painted over the rows above the input (no reflow),
`Alt+W`/`Alt+S` + arrows navigate with wrap, Enter runs the pick.

**Live-verified via tmux:** open → filter → `Alt+W`/`Alt+S` → Enter on both an `{:action}` entry and a
`{:typed}` hand-off → `Alt+N` close. **629 tests + 9 doctests** green.

**Not tested / deferred:** Esc-close inherits the documented bare-ESC linger (all modes); path operations
(open/close/create) wait on the fuzzy finder; the `Verbs` table is not yet re-based on the catalog.

### 2026-06-10 — Grid-agent parity: the agent's grapheme-coordinate surface (ADR-0027 amendment, commit `c643941`)

*Entry written 2026-10-14 from the commit record and session notes — the slice shipped without one.*

The agent half of grid: an agent speaks the same `"x5 y7"` / `"x5 y7 - x12 y9"` grammar a human types in
`:grid` mode, resolved as **buffer-absolute graphemes** (no display cast — text readers are already in
graphemes). `Geex.Command.Type` `:coord`/`:coord_range` cast through the same `Geex.Coord.parse/1`; a wrong
shape is a clean argument error; the schema renders both as string args. `Geex.MCP.Grid`: `goto` (move the
active cursor — the 2-D `line`, riding the same cursor-notify repaint path) and `copy` (`Coord.to_span` →
`Doc.slice` → `Clipboard.push` onto the ring the human pastes from with `Alt+V`). A collapsed span is a
clean error, not an empty copy. `Protocol.tool_call` became a `with`-chain (one lookup per category).

**Verified through the real protocol path** (`tools/call` `goto`/`copy` via the JSON-RPC handler) + `Grid` /
`Type` unit tests — **not** live over HTTP at the time. **649 tests + 9 doctests** green. (The 2026-10-14
entry below confirms `goto`/`copy` appear in a live `tools/list`.)

**Not tested / deferred:** agent `cut` (= copy + a recorded `replace`), coordinate `select` (selection is
loop-local), and exposing undo/redo/paste as agent tools (the `Verbs` ↔ catalog unification).

### 2026-10-14 — Project tooling, live reconcile, and a sibling-dep fix (after a four-month gap)

First session back since `c643941`. Suite re-run first: **649 tests + 9 doctests**, clean.

- **Repo tooling, in line with the other projects** (captAInHook, pharos-mcp, DeepSeek Moby):
  `CLAUDE.md` (invariants + where to look) and the skills `/orient`, `/shipshape`, `/dogfood` under
  `.claude/skills/`. The `/dogfood` recipes were run before being written down: a TUI pass in a
  private-socket tmux pty (typed into a scratch file, read the grid + `cursor_x,y` back, Ctrl-X quit) and an
  MCP pass (`mix geex.serve` on an auto port via `GEEX_MCP_PORT_FILE` → `initialize`, `notifications/initialized`
  → 202, `tools/list` → all 13 tools incl. `line`/`goto`/`copy`, `open_file` → the text; foreign `Origin` → 403,
  GET → 405).
- **`inotify-tools` installed on the dev box → the reconcile floor shown live** (the open item from the
  2026-06-05 presets entry). Under `mix geex.serve`: `open_file` a scratch file (`before`), overwrite it from
  the shell, and the server logs `geex reconcile: external change to …/t.txt`; the buffer then reads
  `after (out-of-band)`. First live demonstration of `:external` reconcile against the real watcher.
- **That install exposed a host-dependent test.** `reconcile_test` "degrades gracefully when the watch backend
  is unavailable" only passed because inotify was *absent*. Fixed with a backend seam:
  `Geex.Reconcile` takes a `:start_watcher` option (default: the real `FileSystem.start_link/1`); the test
  stubs it as `:ignore`, and a new test stubs a successful backend to pin the success path (dir recorded once,
  second `watch` is a no-op). **650 tests + 9 doctests**, green twice, now with no inotify noise.
- **`plug` 1.19.2 → 1.20.3** (+ `plug_crypto` 2.2.0), lockfile-only, in-range; suite green twice.
- **Sibling `../tree_sitter_wasm` committed clean** (`6c4d23c`): an uncommitted fix was sitting in the path
  dep — reset the cached parser after a cancelled/failed parse (otherwise the next highlight on the same
  grammar handle resumes the halted parse and returns corrupted spans), with its regression test. Its suite
  green twice before committing; geex now compiles against a committed sibling.

**Not tested:** no TUI-visible geex code changed, so no new TUI behaviour to verify; the live Claude Code
preset run (Handle 3 of `/dogfood`) is still the open v0.5 item; provenance of the reconciled edit was not
read from the in-process history this pass (the log line + buffer text are the evidence).

### 2026-10-14 — Ledger step (a): line-level reconcile hunks + the write-completion quiet period (ADR-0032)

Reconcile no longer adopts an out-of-band write as one whole-buffer `replace`. New pure module
`Geex.Edit.LineDiff`: `List.myers_difference/2` over the two texts' lines → hunks → `Doc.replace/3`
spans ordered **bottom-up** (each stays valid as the ones below it apply); `spans/2` checks that the
spans reproduce the disk text byte for byte and otherwise returns `:error`, and reconcile falls back to
one whole-text replace. New `Buffer.dispatch_group/2`: applies a list of commands all-or-nothing, records
each as its own history entry (so undo walks back hunk by hunk), clears redo, and sends **one** change
notification whose footprint is the whole transition's byte diff. Every command from one reconcile carries
`meta.reconcile = %{group, before_sha256, sha256}`: a shared monotonic group id, the sha256 of the
**baseline disk bytes** the write replaced (`synced`, not the possibly-dirty buffer text), and the sha256
of the **disk bytes read**, both 64 lowercase hex. A future attestation must match both (ADR-0032). The watcher now waits for a per-path
**quiet period** (`settle_ms`, default 50 ms; `0` under test via `config.exs`, so "nothing changed"
assertions can't pass vacuously) before reading, re-arming on each event and dropping superseded timers
by ref. `:crypto` added to `extra_applications`.

**Live-verified:**
- **How Claude Code writes** (the amendment's dogfood question), observed with `inotifywait` on a scratch
  dir while this session used its own tools: both `Edit` and `Write` create `<name>.tmp.<pid>.<hex>`, write
  and close it, then **rename it over the target** (`MOVED_FROM` tmp → `MOVED_TO <name>`). So Claude Code's
  writes reach reconcile as one complete `moved_to`; the quiet period matters for in-place writers (shell,
  other editors). The temp-file events hit no open buffer and are ignored.
- **The ledger end to end, in the TUI:** geex open (tmux pty) on a 6-line file; this session's native
  `Write` changed lines 2 and 5; the TUI showed both live; one `Alt+Z` reverted only line 2, a second
  reverted line 5, cursor landed on the reverted hunk, status `[+]` (buffer ≠ disk). Disk untouched.

**Automated:** `line_diff_test` (table cases at top/middle/end, trailing newline, empty doc, CRLF + wide
graphemes, bottom-up order, a 500-pair seeded randomized round-trip; an ad-hoc 3,000-pair fuzz also gave
zero fallbacks), `buffer_test` `dispatch_group/2` (applies + one notify, all-or-nothing, undo per command),
`reconcile_test` (multi-hunk group shares group + both hashes; `before_sha256` is the synced baseline even on a dirty buffer; separate writes are separate groups; undo
walks hunks; a burst inside the quiet period reconciles once, to the final bytes, never reading the
half-write). **669 tests + 10 doctests**, green twice, `--warnings-as-errors` clean.

**Not tested:** a write that outlasts the quiet period (adopted in pieces, by design); a large-file
performance check of the line diff; conflict handling on a dirty buffer (step b: still last-writer-wins).

### 2026-10-14 — Ledger step (b): merging a disk change into a dirty buffer (ADR-0032)

The maintainer's rule: **disk wins on overlap, and you're told.** New pure `Geex.Edit.Merge.merge/3`
(base = synced disk text, ours = buffer, theirs = new disk text, all as `LineDiff` hunks in base
coordinates): every disk hunk is applied; each unsaved hunk of yours is kept unless it overlaps one
(intersecting removed ranges, inserts at the same point, or an insert strictly inside the other's range;
adjacent-line changes don't conflict); the count of replaced hunks excludes identical changes.
Reconcile now diffs the buffer text against the merged text (so it lands as the usual hunk group,
stamped with the **disk-bytes** hashes) and passes three new `Buffer.dispatch_group/3` options:
`baseline:` (re-sync `synced` to the disk bytes and recompute `dirty` in the same call), `notice:`
(broadcast `{:geex_buffer_notice, buffer, text}`), and `expect_seq:` (refuse with `:stale` if an edit
landed after reconcile's snapshot; reconcile retries up to 3 times — closes a race the whole-buffer
replace also had). The TUI shows the notice on the status line until the next key; the status line now
keeps at least one space before `line:col` (a long notice had run into it).

**Live-verified in the TUI** (tmux pty, 100×12): typed unsaved edits on lines 1 and 5 (`MINE alpha`,
`epsilalso-mine on`); this session's native `Write` then changed lines 1 and 4. Result: line 1 took the
disk text `ALPHA (agent)` (overlap), line 4 merged `DELTA (agent)`, line 5 kept the unsaved edit, status
`doc.txt [+]  disk changed: 1 of your unsaved hunks took the disk version (Alt+Z restores yours)`; one
`Alt+Z` restored `MINE alpha` (and dismissed the notice) while line 4's agent change stayed.

**Automated:** `merge_test` (disjoint, adjacent, overlap + count, identical change, delete-vs-edit,
same-point inserts, different-point inserts, a 300-case seeded identity check; doctests), `reconcile_test`
(disjoint merge keeps yours and stays dirty with no notice; overlap → disk + notice + undo restores;
disk equal to buffer records nothing and re-syncs; merged group keeps disk-bytes hashes), `buffer_test`
(`expect_seq` refuses stale; `baseline` re-syncs + `notice` reaches subscribers), `loop_test` (status gap).
**684 tests + 12 doctests**, green twice, `--warnings-as-errors` clean.

**Not tested:** the `:stale` retry under a real keystroke race (the guard itself is unit-tested); a
notice when the buffer isn't the active one (only the attached loop shows it).

### 2026-10-14 — Ledger step (c): the attestation intake (ADR-0032)

`Buffer.attest/2` upgrades the buffer's **newest reconcile group** (every command, once) from `:external`
to `{:agent, %{harness, session, turn, tool_use}}` only when the attestation's `before` and `sha256` both
equal the group's stamped hashes; otherwise the attestation is parked in a per-buffer pending table (64
entries, 10 s TTL), and `apply_group` consumes a matching one as the group is recorded, so the group lands
already attested. A repeat for an already-attested group returns `:ignored`; a message with no `before` (a
created file) is `:ignored`. Subscribers get `{:geex_buffer_attested, buffer, group, actor}`. `Geex.Attest`
validates the v1 message strictly (hashes exactly 64 lowercase hex, absolute path, harness + session
required, unknown fields ignored) and routes it to the open buffer (`:not_open` otherwise).
`Geex.Attest.HTTP` = `POST /attest` (Bearer token, constant-time compare; `Origin` → 403); the listener now
starts on every non-test boot, serving **only** `/attest` in TUI mode (the full MCP router, which hands
`/attest` on, under `mix geex.serve`). `Geex.Attest.Discovery` publishes `$XDG_RUNTIME_DIR/geex/<os_pid>.json`
(`{v, url, token, pid}`, file `0600`, dir `0700`, temp-write + rename) and removes it on a clean stop.
Reconcile's log line names the agent when a parked attestation was consumed.

**Live-verified** (TUI in a tmux pty, real listener + discovery file, this session's native `Write`, curl as
the payload): discovery file `0600` in a `0700` dir with a 64-char token; no token → **401**; an attestation
POSTed **before** the write → `pending`, then the write's group was recorded attested (`geex reconcile:
external change to …doc.txt (attested: claude-code session live-test)`); a second write, attested **after**
→ `attested` (logged `attributed to claude-code session live-test`); the same message again → `ignored`;
quitting removed the discovery file.

**Automated:** `attest_test` (parse: minimal / optional fields / hash format / version / path / identity;
the both-hashes rule: late, early, coalesced sed+agent stays `:external`, identical-bytes never matches,
only the newest group, human edits after don't block, no-`before` ignored, pending expiry, replay unchanged
by an upgrade; `submit` not_open; HTTP 401/403/400/200 incl. end-to-end on an open buffer and via the MCP
router; discovery file modes, contents and cleanup). **705 tests + 14 doctests**, green twice,
`--warnings-as-errors` clean.

**Not tested:** the payload itself (step d) and real captAInHook envelopes; whether Claude Code's
`originalFile` matches the disk bytes for every file (the step-d dogfood check); two geex instances with
the same file open.

### 2026-10-15 — Ledger step (d): the captAInHook payload, and CRLF (ADR-0032)

`integrations/captainhook/geex-attest.sh`, a fail-open oneshot `post-tool-use` handler: for a `claude-code`
`PostToolUse` of `Write` / `Edit` / `NotebookEdit` it POSTs `{v, path, before, sha256, harness, session,
turn, tool_use}` (`before` = sha256 of `originalFile` / `original_file`, `sha256` = sha256 of the disk) to
every live geex discovery entry, in parallel, then exits 0 with empty stdout. Everything else sends nothing.
geex side: reconcile also stamps `before_sha256_lf` (the baseline with each `\r\n` as `\n`) when the baseline
holds `\r\n`, and `Buffer.attest/2` accepts either before hash; `sha256` stays exact. The rule came from the
coordinator's live check on Claude Code 2.1.299 (one left-to-right `\r\n` → `\n`; a lone `\r` stays).
Fixtures: captAInHook `3ddb467`, copied verbatim to `test/fixtures/claude-code/`.

**Live-verified** with the handler registered in `~/.captainHook/handlers.json` (backup
`handlers.json.bak-20261015-090908`; hot reload logged `added 1, kept 7`). Two geex TUIs in a tmux pty, one
on an LF file and one on a CRLF file, so every POST went to two instances. This session's native tools:
- LF `Edit` → `geex attest: … attributed to claude-code session d25a8b6d…`. The reconcile landed first, so
  this was the late path.
- CRLF `Edit` → CRLF kept on disk (`od -c`); the attestation arrived first (`pending`), then `geex
  reconcile: … (attested: claude-code session d25a8b6d…)`.
- `Write` over the CRLF file → rewritten as LF on disk, and attested the same way.
- `sed -i` via Bash → reconciled with no attestation (stays `:external`).
- Quitting both TUIs removed both discovery files.
- captAInHook trail: 20 runs of the handler across this machine's sessions, avg 15 ms, min 4 ms, max 92 ms
  (the first Edit; geex's first `/attest` request), no non-zero exit, no stderr rows.
- Measured beforehand against `mix geex.serve` (stripped env, n=20/20/10): non-writer ~3 ms, small Edit
  ~15 ms, a 2.7 MB file (8 MB envelope) ~250 ms.

**Automated:** `attest_test` (the coordinator's five line-ending rows, with `originalFile` written out
literally; the pending path; the after hash is never loosened; no `\r\n`, no second hash; the residual: a
CRLF→LF conversion coalesced with an agent edit is credited to it). `attest_payload_test`, 16 tests: the
three writer fixtures give the exact message and bearer token; Write-create, Read (text, notebook), Bash, a
`PreToolUse` line, another harness and a NotebookEdit with an `error` send nothing; garbage in → exit 0 plus
a stderr note; no geex → exit 0; discovery: two live instances both receive, while a dead pid, a `localhost`
url and a non-hex token are skipped and a refused POST is reported; the macOS `shasum -a 256` fallback with
no `sha256sum` on PATH; end to end through the real `POST /attest`, an Edit credited with the fixture's
session / prompt / tool-use ids, and a CRLF Write. **730 tests + 14 doctests**, green twice,
`--warnings-as-errors` clean.

**Not tested:** `NotebookEdit` and `MultiEdit` live (NotebookEdit is fixture-tested only); geex on macOS
(its `file_system` FSEvents backend has never run here); a hung but alive geex (the 1 s cap is curl's); two
geex instances with the same file open; harnesses other than Claude Code (they send nothing by design).

### 2026-10-15 — Ledger step (e), display only: who wrote this line (ADR-0032)

`Geex.Blame` (pure): one writer per line, `{actor, reconcile group}`, from the history, `git blame` style
(a command writes the lines between the common prefix and suffix of before/after). `Geex.Buffer` advances
it per applied command (dispatch, group, redo), rebuilds it in undo's replay (`Blame.replay/2`), relabels a
group on a late attestation, and returns it in the snapshot as `blame`. The TUI draws `▌` (theme accent) in
the gutter's left margin on lines an agent last wrote (`{:agent, …}` / `{:llm, …}`), shows `✎
<harness>/<session8> · turn <4>…` left of the position for the cursor's line, and repaints on
`{:geex_buffer_attested, …}`.

**Live-verified** (geex TUI in a tmux pty on a scratch `doc.txt`, the step (d) hook registered):
- This session's native `Edit` of line 3: `▌` appeared on line 3 **with no keypress** (attestation pending,
  then the group landed attested).
- `sed -i` via Bash on line 2: no mark; the status line on line 2 shows only the position.
- Cursor on line 3: `✎ claude-code/d25a8b6d · turn 3466…  3:1`.
- Typing `x` on line 3 removed its mark (now yours); `Alt+Z` restored it. Two more `Alt+Z` undid the `sed`
  and the agent hunk, and the mark went. `Alt+Shift+Z` brought it back, then the `sed` line.
- **Two sessions:** the coordinator session (oof-af, now `oof-41`) changed line 4 with its native `Edit`.
  Line 4 got its own `▌`; the status line read `✎ claude-code/7ccbf3d1 · turn 441b…` on line 4 and
  `✎ claude-code/d25a8b6d …` on line 3.
- Quitting removed the discovery file.

**Automated:** `blame_test` (4 doctests + 10: step for edit / insert / delete / no-op / multi-line;
`replay/2` ends where `Dispatch.replay/2` does with one entry per line; in a buffer: an attested hunk marks
its line and a shell write stays `:external`, attested-first lands marked, two sessions keep their own
labels, typing makes a line yours while Enter at its end doesn't, undo clears and redo restores, your
edits shift an agent line without unmarking it). `loop_test` (`author_label/2`: agent with/without turn,
MCP, none for human/external/loaded/out of range; `agent_marks/5`: agent rows only, accent fg, bg kept,
follows the scroll). **744 tests + 18 doctests**, green twice, `--warnings-as-errors` clean.

**Not tested:** a late attestation's repaint in isolation (live, the attestation arrived first both times;
the handler is a one-line repaint); blame cost on a very large file or a long history (one O(lines)
prefix/suffix pass per command, plus undo's existing replay); grid mode with marks (the ruler shifts rows,
and the mark is painted before that shift, as the text is).

### 2026-10-15 — Durable ledger build step 1: the pure `Geex.History` (ADR-0033)

`Geex.Buffer`'s history transitions moved into a pure value, `Geex.History` (base, editor, commands
newest-first, redo, blame, synced, dirty, seq): `dispatch/2`, `group/3`, `undo/1`, `redo/1`,
`attest/3`, `sync/1`, plus the group queries `newest_group/1` and `unattested?/2`. The buffer keeps
only the process concerns: path, subscribers and notifications, the pending-attestation table, file
I/O. Its state is `%{path, history: %History{}, subscribers, pending, pending_ttl_ms}`. The snapshot
and every public `Geex.Buffer` function are unchanged. buffer.ex went from 664 to 524 lines. No
behavior change intended. This is the seam the ledger will replay through (ADR-0033 §3).

**Live smoke** (TUI in a tmux pty): typing `hi `, three `Alt+Z` (back to clean, `[+]` cleared), one
`Alt+Shift+Z`. Then this session's native `Edit` of line 2 while line 1 held an unsaved edit: the merge
kept the unsaved `h`, the buffer stayed dirty, line 2 was credited (`attested: claude-code session
d25a8b6d…`), and the `▌` mark and `✎ claude-code/d25a8b6d · turn e2dc…` showed. Quitting removed the
discovery file.

**Automated:** `history_test` (1 doctest + 9): dispatch clears redo, dirties and bumps `seq`; a failing
command changes nothing; a group is all-or-nothing; a baseline re-syncs and recomputes dirty; an empty
group keeps redo; undo onto the synced text is clean and redo re-dirties; nothing to undo or redo;
sync; attest relabels only its group's commands and blame. **The ledger's rule, pinned:** after 300
seeded random dispatch/undo/redo steps with mixed actors, replaying the recorded commands over `base`
rebuilds the same editor and the same blame. The whole existing suite passes unchanged. **753 tests +
19 doctests**, green twice, `--warnings-as-errors` clean.

**Not tested:** none of the ledger itself exists yet (build step 2). Group ids are still
`System.unique_integer/1` until step 2 makes them durable.

### 2026-10-15 — Durable ledger build step 2: the ledger, write path and restore (ADR-0033)

Every path-backed buffer appends one JSON line per history transition to
`$XDG_STATE_HOME/geex/ledger/<key>.jsonl` (`Geex.Ledger.Codec` / `Restore` / `Ledger`), and replays it on
open. The disk is then checked against the replayed synced text: a match restores everything (unsaved
edits come back dirty); a difference becomes one `:external` gap group. Group ids now come from
`Geex.History.next_group`. Config gate `ledger` (off under test).

**Live-verified** (geex TUI in a tmux pty, `XDG_STATE_HOME` pointed at a scratch dir; the ledger file and
its `jq`-read entries checked at each step):
- **Session 1.** The first keystroke created the ledger (`0600` file, `0700` dir) and its lock. Then this
  session's native `Edit` of line 3 (credited, marked), `Ctrl-O`, and an unsaved `y`. Entries: `open, cmd,
  group, attest, sync, cmd`; quitting added `close` and removed the lock.
- **Session 2.** The status line read `restored unsaved changes from your last session`, the buffer was
  dirty with the `y`, line 3 kept its `▌` and `✎ claude-code/d25a8b6d · turn 74cd…`. `Alt+Z` removed the
  `y` (clean again: equal to the saved file); a second `Alt+Z` undid session 1's agent hunk. Two
  `Alt+Shift+Z`, then quit, leaving the `y` unsaved.
- **Changed while closed.** `sed` rewrote line 2 (`beta`, where the unsaved `y` was) with geex closed.
  Relaunch: `the file changed while geex was closed; recorded as an outside change (1 unsaved hunk(s)
  took disk)`. Line 2 showed the disk text with no author; a `gap` entry was appended; `Alt+Z` brought
  back the unsaved `byeta`.
- **Hard crash.** Typed `CRASH-`, then `kill -9` on the BEAM. The ledger held every keystroke (last entry
  the `-`), no `close`; the lock file and the discovery file were left behind. Relaunch: `restored unsaved
  changes…`, `CRASH-xalpha` back, the stale lock taken over by the new pid and released on quit. (I
  removed the dead instance's leftover discovery file by hand.)

**Automated:** `ledger_test`, 18 tests:
- every entry type round-trips, with every actor kind, a reconcile stamp, an origin and non-UTF-8 bytes;
- other versions, unknown types and garbage are rejected;
- **reopen:** a clean close restores history, blame and undo across sessions; unsaved edits survive a
  crash with a notice; **a crash right after an agent reconcile into a clean buffer finds no gap** (the
  coordinator's case); a closed-file change becomes an `:external` gap (and a second reopen adds
  nothing); a closed-file change merges with unsaved edits; **CRLF + BOM + no final newline rejoins
  with no gap**; group ids continue across a reopen;
- **damage:** a torn last line is dropped and cut off; a corrupt middle line stops replay there, with
  the original kept aside; a tampered `sync` hash stops at the last verified point;
- **file and lock:** nothing is written for a buffer that never changes; `0600`/`0700`; a second buffer
  on the same file doesn't record and says so; a stale lock is taken over; a rename moves the ledger;
- **ADR-0033 §3, pinned:** after 150 seeded random edits, undos, redos, outside writes, credits and saves
  through the real buffer, restoring the ledger gives exactly the live `History` value.

`history_test` gained the group-id tests. **772 tests + 19 doctests**, green twice,
`--warnings-as-errors` clean.

**Not tested:** fsync timing (the timer path ran live, not under test); a power loss; a disk-full write
error (the code turns the ledger off with a notice); very long ledgers (replay is synchronous in the
buffer's init); two geex *processes* racing for one lock (tested within one VM); macOS.

### 2026-10-15 — Durable ledger build step 2b: the spool, plus two crash cleanups (ADR-0033 F)

`geex-attest.sh` now notices whether any geex took the attestation. When none did (no geex running, or
every answer `not_open`) and geex keeps a ledger for the file, it appends the attestation plus an `at` time
to `<ledger dir>/<key>.spool.jsonl` (`0600`, last 256 lines). On reopen, `Geex.Ledger.Spool.chain/3` credits
a gap when one entry, or an exactly linked same-session chain, takes the replayed synced hash to the disk
hash. The spool is then discarded. Also: a ledger left without a `close` (a crash) is verified with one
on reopen, and `Geex.Attest.Discovery` sweeps discovery files of dead pids on start.

**Live-verified** with the real registered hook and the real `~/.local/state/geex/ledger/` (scratch file;
its ledger removed afterwards):
- geex opened the file, `0` + `Ctrl-O`, quit: ledger `b29afff362fca901.jsonl`, the same key the payload
  computes with `sha256sum`.
- **geex closed** (no instance running). This session's native `Edit` of line 2: the payload wrote one
  spool line (session `d25a8b6d`, its `tool_use`, `at`). Reopen: line 2 marked, `✎ claude-code/d25a8b6d ·
  turn 4764…`, the spool gone; the ledger's `gap` entry carried the agent actor and `chain: [toolu_…]`.
- **A chain.** Quit, then two native `Edit`s (lines 3, then 1): two spool lines. Reopen, before any key:
  `the file changed while geex was closed; credited to claude-code/d25a8b6d (2 edits)`, lines 1–3 all
  marked.

**Automated:** `ledger_test` +5: reopening after a crash writes a verifying `close`; one spooled write is
credited (actor with turn and tool_use, `chain`, spool removed, the credit survives another reopen); a
same-session chain with an unrelated entry in between is credited with the last write's ids; a
two-session chain and a missing link stay `:external`; a CRLF file's single write matches through the
`\r\n`-as-`\n` before. `Spool.chain/3` doctest. `attest_payload_test` +4: spooled (`0600`) when no geex
runs and a ledger exists; nothing without a ledger; no spool when a geex answered `pending`, a spool when
the only geex answered `not_open`; **end to end:** the real payload spools while the file is closed and a
real buffer reopening it credits the gap with the fixture's session/prompt/tool-use ids. `attest_test` +1:
a dead pid's discovery file is swept on start, a live one kept. **782 tests + 20 doctests**, green twice,
`--warnings-as-errors` clean.

**Not tested:** the 256-line cap (one `tail`), two hooks appending to one spool at once, a CRLF chain
(stays `:external` by design), `XDG_STATE_HOME` set in geex but not passed to the hook (they would look
in different places), and NotebookEdit through the spool.

### 2026-10-15 — Durable ledger build step 3: per-agent revert (ADR-0033 §7)

`Geex.Revert.plan/3` (pure) takes back the change that last wrote the cursor's line, one hunk (`revert`) or
its whole tool call (`revert-call`), by three-way merging its undo into the current text over the replayed
after-state (`Merge.plan/3`). It is refused, with the lines named, when a later change overlaps. Applied by
`Buffer.revert/3` as a group of `:human` replaces carrying `meta.reverts` (ledger round-trip). Typed verbs
and palette entries; status-line notices; `Alt+U` reverts the hunk under the cursor (the maintainer's pick;
`Alt+R` is the line-start motion).

**Live-verified** (geex TUI in a tmux pty, isolated `XDG_STATE_HOME`). One native `Edit` from this session
changed lines 2 and 4 in one tool call (two hunks, both marked); then `my-` typed on line 1.
- `Alt+M` `revert` on line 4: line 4 back to `four` and unmarked, line 2 still the agent's, `my-one` kept;
  notice `reverted claude-code/d25a8b6d's change (1 hunk)`.
- `Alt+Z` undid the revert (line 4 the agent's again); `x` typed on line 4; `revert-call` from line 2:
  refused, `can't revert: line 4 changed …`, nothing changed. (Its wording was then fixed from "… wrote
  them" to "… changed after claude-code/d25a8b6d's edit".)
- `revert` on line 2 (its hunk alone): reverted.
- The ledger's two revert groups carry `"actor":"human","reverts":{"group":1,"scope":"hunk"}`.
- After binding the key: `Alt+U` on a fresh agent line reverted it (`reverted claude-code/d25a8b6d's change
  (1 hunk)`), and `Alt+Z` brought the agent's line and its mark back.

**Automated:** `revert_test`, 13 tests: revert-call takes back both hunks and keeps your later edit
(commands `:human` with `reverts`, no agent mark left); one hunk only; your edit on the agent's line refuses
the call and names it (exactly `{4, 4}`; two adjacent edits read as `{1, 2}`) while the other hunk alone
still goes; lines shifted by a later insert map to the right hunk; a later agent change on an adjacent line
doesn't block; loaded and human lines are `:not_a_change`; a deletion comes back with revert-call; an
`:external` change reverts too; the verbs parse; through the buffer, undo restores the agent's change and
mark, a refused revert changes nothing, and the revert's provenance survives the ledger (restore == live).
Plus a keymap test (`Alt+U` → revert; `Alt+R` still line start). **796 tests + 20 doctests**, green twice,
`--warnings-as-errors` clean.

**Not tested:** reverting a group that was partly undone; reverting across a ledger gap; MCP `{:llm, _}`
edits (not reconcile groups, so not revertible); `:already_reverted` (defensive, hard to reach from a
marked line).

### 2026-10-15 — Independent live check of step 2b (the coordinator session)

The captAInHook coordinator (session `7ccbf3d1`) checked `05cecdd` from its own session in the real
`~/.local/state`, with `XDG_STATE_HOME` unset. A single native `Edit` to a closed file was credited on
reopen (`credited to claude-code/7ccbf3d1 (1 edit)`, mark, turn on the status line, spool consumed). Three
`Edit`s sent in parallel in one assistant message spooled in a correctly linked order and were credited as
`(3 edits)`, all three lines marked. An agent `Edit` followed by a shell `>>` append broke the chain: the gap
was recorded as an outside change, both lines unmarked, and the leftover spool entry dropped. A lock was
never left behind by a clean `Ctrl-X` (checked after each clean quit). Its scratch ledgers were removed
afterwards.

### 2026-10-15 — Input: special keys no longer type escape-sequence junk into the buffer

**Bug** (found by the coordinator session while checking step 3): `Geex.Input.Parser` recognised only the
four arrow CSIs. Any other escape sequence fell to "ESC + unknown byte": the ESC became `{:key, :esc}` and
the rest was inserted as text. Pressing End in tmux typed `[4~` into the file; Delete typed `[3~`, Page
Up/Down `[5~`/`[6~`, Ctrl+Right `[1;5C`, and F1 (`ESC O P`) fired Alt+O and typed `P`. Confirmed by
parsing each sequence before the fix.

**Fix:** a control sequence is read as one unit: a CSI (`ESC [`, parameter bytes `0x30–0x3F`, intermediates
`0x20–0x2F`, final `0x40–0x7E`) or an SS3 (`ESC O` + one byte). Arrows, Home (`ESC [ H`, `1~`, `7~`, `ESC O
H`), End (`ESC [ F`, `4~`, `8~`, `ESC O F`) and Delete (`3~`) map to keys; every other sequence is dropped.
An incomplete one stays leftover (at most 32 bytes); a byte outside the CSI ranges means it wasn't a
sequence, and the rest is re-read. The keymap gained Home / End (line start / end, as Alt+R / Alt+F) and
Delete (the grapheme under the cursor; at a line's end, join the next line).

**Live-verified** (TUI in a tmux pty, keys sent by name): End → `1:12`, Home → `1:1`, Delete removed the
`h`; then Page Up, Page Down, Ctrl+Right, Shift+Up, F1, F5 and Insert changed nothing; End then Delete
joined line 2 onto line 1.

**Automated:** `parser_test` +7 (the three forms of Home/End and Delete, SS3 arrows; ten unsupported
sequences dropped; text around a dropped sequence; an incomplete sequence across chunks; unbounded garbage
dropped; `ESC [` + a control byte re-read; a lone `ESC O` is Alt+Shift+O). `keymap_test` +4 (Home/End;
Delete mid-line, at a line's end, at the buffer's end). **807 tests + 20 doctests**, green twice,
`--warnings-as-errors` clean.

**Not handled yet (dropped, by choice):** Page Up/Down, modified arrows (Ctrl/Shift), F-keys, Insert. Home,
End and Delete do nothing in the minibuffer (it ignores keys it doesn't know). Alt + a non-letter
(`ESC 1`) still emits ESC and types the character, as before.

### 2026-10-15 — Input: a leftover Esc is delivered after 40 ms (fixes a regression in `ebeca5a`)

**Regression** (found by the coordinator session the same hour): a bare Esc stays leftover until the next
chunk. With whole-CSI parsing, Esc then `[` then `a`, typed as separate keystrokes, built `ESC [ a`, a
complete CSI that was dropped, losing all three. Before `ebeca5a` they arrived as Esc, `[`, `a`. Reproduced
by parsing the three chunks in sequence.

**Fix:** `Geex.TerminalIO` starts a 40 ms timer whenever a read leaves leftover bytes. Any new bytes make it
stale. If nothing followed, the bytes were typed by a person, not sent as one sequence (a terminal writes a
whole sequence at once), so `Geex.Input.Parser.flush/1` delivers them: each ESC as the Esc key, the rest as
ordinary input. This also ends the old lag where a bare Esc waited for your next key.

**Live-verified** (TUI in a tmux pty, keys 200 ms apart): Esc, `[`, `a` typed `[a`; Esc alone closed the
open minibuffer with no further key; End still moved to the line's end.

**Automated:** `parser_test` +3 and 2 doctests (`flush/1`: bare Esc, `ESC [`, an incomplete CSI, two Escs,
and Esc / `[` / `a` as separate chunks). **810 tests + 22 doctests**, green twice, `--warnings-as-errors`
clean.

**Not tested:** the timer under a slow or remote terminal (an SSH link that splits a sequence across more
than 40 ms would now type its tail; raising `@esc_timeout_ms` is the knob).

### 2026-10-15 — Durable ledger build step 4: `mix geex.ledger list | forget | compact` (ADR-0033 §6)

`Geex.Ledger.Compact` rewrites a ledger as a `checkpoint` plus its last N commands (with a `sync` or
baseline entry and a `close`), checked by replaying it against the original before it replaces the file.
`Geex.History` gained `base_blame` / `from_checkpoint/4` so undo after a compaction keeps the checkpoint's
credits. `Geex.Ledger.list/1`, `forget/1`, `compact/2` and the `mix geex.ledger` task. Fix found by the new
`list` test: a rename before the buffer's first write in a session now records the rename in the ledger.

**Live-verified** (geex TUI in a tmux pty, `XDG_STATE_HOME` pointed at a scratch dir, the real `mix
geex.ledger`): typed and saved, then this session's native `Edit` of line 3 (credited), then unsaved
typing.
- With geex open: `list` showed the file with `23 entries, 5.7 KB … [open]`; `compact` was refused: `a
  running geex has this file open (180501 <0.557.0>); close it first`.
- After quitting: `compact --keep 3` gave `5.9 KB -> 1.6 KB; kept the last 3 command(s), folded 18 into the
  checkpoint`; `list` then showed 6 entries.
- Reopen: `restored unsaved changes from your last session`, the text exact, line 3's `▌` and `✎
  claude-code/d25a8b6d · turn 381b…` intact. Five `Alt+Z` undid only the 3 kept keystrokes (`unsaved ` →
  `unsav`) and stopped at the checkpoint, the agent line still credited.
- `forget` without `--yes` only said what it would delete; with `--yes` it removed the ledger; `list` then
  said `no ledgers`.

**Automated:** `ledger_admin_test`, 8 tests: compaction keeps text, blame, synced text and unsaved edits,
writes a checkpoint first line, shrinks the file, and undo stops at the checkpoint with the agent's credit
kept; `--keep 0`, then group ids continue (2 after 1); compacting twice, and recording after a compaction;
`compact` and `forget` refused while a buffer has the file open; a misplaced checkpoint stops replay;
`forget` removes the ledger, spool and set-aside copies; `list` follows a rename and shows `open`,
`spooled 1`, `orphan` (cleared once the file exists); the mix task end to end (list, compact, forget dry
run and `--yes`). `ledger_test`'s round-trip gained two checkpoint entries. **818 tests + 22 doctests**,
green twice, `--warnings-as-errors` clean.

**Not tested:** compacting a ledger whose replay had stopped early (a copy is set aside first); very large
ledgers (compaction replays the whole history once); `--dir` with a key from another directory.

### 2026-10-15 — Holding open buffers, build step 1: fast-forward and save-while-behind (ADR-0034)

An open buffer no longer changes when its file does. The watcher calls `Geex.Buffer.disk_changed/2`, which
marks the buffer behind (`behind disk (Alt+L)` on the status line) or clears the mark. `Alt+L` /
`fast-forward` (`Geex.Reconcile.fast_forward/1`) takes the change in. `Ctrl-O` (`Geex.Reconcile.save/2`)
fast-forwards a buffer that is behind before it writes, and `Buffer.save/1` itself refuses (`:behind`) to
write over a changed disk. A dirty buffer merges with `git merge-file` (`Geex.Edit.GitMerge`): a conflict is
git's `<<<<<<< buffer` … `>>>>>>> disk` block in the buffer, and a save with conflicts doesn't write; a
block left in the buffer refuses `Ctrl-O` until it is pressed twice in a row. Attestations for writes not
taken in yet are answered `held` (the payload then spools them too) and credited at the fast-forward by the
spool chain rule; the 10 s pending table is gone.

**Live-verified** (geex TUI in a tmux pty, `XDG_STATE_HOME` pointed at a scratch dir, the live captAInHook
hook attesting this session's native `Edit` calls):
- an `Edit` of line 3 while geex had the file open: the buffer kept `three`, the status line said `behind
  disk (Alt+L)`, the intake logged `held`; `Alt+L` brought in `THREE (agent, held)` with its `▌` mark and
  `✎ claude-code/d25a8b6d · turn b60e…`;
- typed `MINE ` on line 1 (unsaved), then an `Edit` of line 5: `[+]  behind disk`; `Ctrl-O` merged and
  wrote both, line 5 credited;
- typed ` (mine)` on line 2, then an `Edit` of the same line: `Ctrl-O` put git's block in the buffer with
  `1 conflict with the disk: resolve the marked block, then save`, and the disk kept the agent's version;
  the next `Ctrl-O` said `not saved: a conflict block is left at line 2 (Ctrl-O again saves anyway)`; after
  an arrow key, `Ctrl-O` refused again; two in a row wrote the file with the block;
- a `printf` over the file (no attestation): `Alt+L` said `caught up with the disk`, again `already up to
  date with the disk`; `Alt+Z` gave back the previous text, dirty and not behind.
- `/tmp/geex.log` had no warnings; nothing was written to the real `~/.local/state/geex/ledger`.

**Automated:** `hold_test` (17): behind/in-sync and its notification; fast-forward of a clean buffer as one
undoable group; up to date, and a stale mark cleared; a dirty buffer's clean merge and its conflict block
with the notice; credit for a held write, a same-session chain (`chain: ["u1","u2"]`) and a mixed-session
one (`:external`); a write both held and spooled links once; a spool line landing after the fast-forward
can't link later; a crash while holding credits the write on reopen; a late attestation still upgrades;
`Buffer.save/1` refuses an unreported disk change; save-while-behind clean, merged, conflicting, the marker
refusal and `force`, and a resolved block; `Alt+L` / the verb / the palette entry. `git_merge_test` (6 + a
doctest): clean, a labelled conflict counted, a missing final newline, CRLF blocks, a binary file's error,
no temp files left. `attest_payload_test` +1: the real payload against a held buffer spools the
attestation, and a crash before the fast-forward keeps the credit. `reconcile_test`, `attest_test`,
`blame_test`, `session_test` updated (`held` for `pending`, git blocks for disk-wins, the watcher marks
behind) plus the no-git fallback (`:git_executable` set to a missing binary: disk wins, one undo away).
**844 tests + 23 doctests**, green twice, `--warnings-as-errors` clean.

**Not tested:** the no-git fallback live (only through the app-env seam); a file deleted while open (left
as is, not behind, as before); two geex instances holding the same file; the frozen MCP `save_file` on a
buffer that is behind (returns the `:behind` error; only reasoned from `Buffer.save/1`); very large files
(each save now reads the file once to compare).

### 2026-10-15 — Fix: a round trip no longer blocks the next session's credit (ADR-0033 F amendment)

Found by the coordinator session's live test of `b764891` (7 of 7 checks passed). After session X wrote a
line and wrote it back while the buffer was held, session Y's next write fast-forwarded as `:external`. Root
cause: `Spool.chain/3` walked one chain; X's round trip linked first and left the walk at X, so Y's entry
(whose `before` was the last known content) failed the same-session test and nothing restarted. The same
failure existed on reopen (ADR-0033). The chain search now keeps the longest chain ending at each
(content, session) and starts one at any entry whose `before` is the last known content. A no-op write
(`before == sha256`) is skipped.

**Live-verified** (geex TUI in a tmux pty, scratch `XDG_STATE_HOME`): this session's native `Edit` changed
line 2 and changed it back (two `held`), then a `printf` changed line 3 and a hand-made attestation for it
from session `ffffffff-…` was POSTed to the intake (`{"status":"held"}`). `Alt+L` said `caught up with the
disk (claude-code/ffffffff)`, `▌` on line 3. Before the fix the coordinator saw `:external` here.

**Automated:** `hold_test` +1 (the held round trip, then another session's write), `ledger_test` +3 (the
same on reopen; `Spool.chain/3` directly: a restart, the round trip continued by the same session as one
longer chain, mixed sessions never linking, time order, a skipped no-op, duplicates linking once). The new
tests fail on the old walk (4 failures). **848 tests + 23 doctests**, green twice, `--warnings-as-errors`
clean.

**Not tested:** a very long spool of interleaved sessions (bounded by entries, not measured).

### 2026-10-15 — More than one buffer, build step 2 (ADR-0034)

`open PATH`, a `buffers` picker and `close`, as typed verbs and palette entries. `Geex.Session` keeps the
buffers that have been active (most recent first, monitored) and each one's cursor; `Geex.Loop` keeps each
one's scroll. `close` (`Session.close_active/0`) refuses unsaved edits and falls back to the previous buffer,
or a new scratch buffer. `Geex.run/1` takes a list of paths or a directory. `Geex.Layout`, panes and `Alt+O`
moved to step 3 (the edits pane is their first consumer).

**Live-verified** (geex TUI in a tmux pty, scratch `XDG_STATE_HOME`, `Geex.run([a.txt, b.txt])`): `a.txt`
shown first. The first try showed a bug: `buffers` typed in the minibuffer opened the picker and the
submit's close shut it, so the following Enter typed a newline into `a.txt`. Fixed (close, then act); then
`buffers` listed `a.txt [+]` and `b.txt` with paths, and Enter went to `b.txt`. Back to `a.txt` via the
picker: the cursor was at `3:12` where it had been left. `open sub/c.txt` (relative to `a.txt`'s directory)
opened a new empty buffer; `close` with typing in it said `not closed: unsaved changes (save them, or undo
them, first)`; after `Ctrl-O`, `close` said `closed c.txt`, showed `a.txt` at `3:12`, and `sub/c.txt` held
the text on disk. `open sub` said `sub is a directory`. The palette filtered by `buf` listed `buffers`
first, and Enter on it opened the picker (the palette's action path had the same close-after-act order,
also fixed); `c.txt` was no longer listed. Incidentally, quitting with the stray newline unsaved and
relaunching brought it back as `restored unsaved changes from your last session` (ADR-0033), as designed.

**Automated:** `buffers_test` (7): the recent list follows switches; a cursor per buffer; `close_active/0`
refuses a dirty buffer, then goes back to the previous one; closing the last leaves a scratch buffer; a
buffer that ends drops out of the list; `open PATH` keeps its case (`buffers`, `close`, `line 3` still
parse); the palette entries. `reconcile_test`'s quiet-period test widened from 40 to 150 ms after one
loaded full-suite run fired the timer before the "nothing read yet" check (a pre-existing race).
**855 tests + 23 doctests**, green twice, `--warnings-as-errors` clean.

**Not tested:** the loop's picker and the submit order (no automated test drives the loop process; only
the dogfood above); per-buffer scroll (live only, no tall file); `Geex.run/1` with a directory (reasoned:
it opens a scratch buffer); many open buffers (the picker shows 8 rows and scrolls, as the palette does).

### 2026-10-15 — The edits pane, build step 3 (ADR-0034)

`Geex.Edits`: an in-memory list (500 rows) of agent writes (every attestation the intake gets, open
file or not), disk changes to open files (when the watcher marks a buffer behind) and your saves. A
change and its attestation are one row, joined by `{path, sha256}`. `Geex.Layout` puts the pane under
the editor. "Disk is newer" rows are read from `Geex.Buffer.status/1` at each repaint. `Alt+O` moves in
and out, the `edits` verb shows or hides it. The root (`Geex.Session.set_start/1`, the git top level of
the first path given) scopes the pane, and is the base for a relative `open` from a pathless buffer.
That fixes the coordinator's step-2 finding (`geex DIR` then `open a.txt` opened `~/geex/a.txt`).

**Live-verified** (geex TUI in a tmux pty, 90×24, scratch `XDG_STATE_HOME`; the live hook attesting this
session's native `Edit` calls):
- `Geex.run([a.txt, b.txt])`: the pane showed `no edits yet` under the editor.
- An `Edit` of `b.txt` (open, not shown) and a `printf` over `a.txt` (shown): the pane listed `a.txt
  disk is newer`, `b.txt disk is newer`, `a.txt outside`, `b.txt claude-code/d25a8b6d`, all `16:05`
  (local time); the status line said `behind disk (Alt+L)`.
- `Alt+O` (title switched to `Enter opens · Esc back`), Down, Enter on `b.txt disk is newer`: `b.txt`
  shown, fast-forwarded, `caught up with the disk (claude-code/d25a8b6d)`, `▌` on line 2, its pinned
  row gone, focus back in the editor.
- Enter on the agent's `b.txt` row put the cursor on the line that write changed (`2:1`). Typing and
  `Ctrl-O` added `b.txt you`. The `edits` verb hid the pane; `Alt+O` then said `no other pane: the
  edits pane is hidden`.
- After a restart with `Geex.run(multi/)`: `open a.txt` opened `multi/a.txt`, with no stray
  `~/geex/a.txt`. An `Edit` of `b.txt` while it wasn't open listed `b.txt claude-code/d25a8b6d`, and an
  `Edit` of a file outside the root wasn't listed. Enter on the `b.txt` row opened it.
- One adjustment from the run: the highlight kept its old position when re-entering the pane; `Alt+O`
  now starts at the newest entry.
- `/tmp/geex.log` had no warnings; nothing new in the real `~/.local/state/geex/ledger`.

**Automated:** `edits_test` (8 + `Geex.Layout` and `Geex.Loop.EditsPane` doctests): rows newest first
with a notification; a disk change an attestation explains adds nothing; an outside row becomes the
agent's, and a repeat adds nothing; another change to the same file is its own row; the bound; the
pane's entries (pinned first, root-scoped, everything without a root); rows scroll to the selection
and cut long names; the layout drops the band in a short terminal. `buffers_test` +1
(`set_start/1`: a named directory, a file's directory, this checkout's top level) and the `edits` verb
and palette entry; `keymap_test`: `Alt+O` is `:next_pane` now (no longer an ignored letter).
**865 tests + 27 doctests**, green twice, `--warnings-as-errors` clean.

**Not tested:** the pane's drawing and its keys (no automated test drives the loop process; only the
run above); the scroll of a list longer than the pane; a resize below 12 rows with the pane focused
(reasoned: keys and the hardware cursor go back to the editor while the pane is gone).

### 2026-10-15 — The file tree, build step 4 (ADR-0034)

`Geex.Tree`: the root's files from `git ls-files --cached --others --exclude-standard` (less those
deleted from disk), or a walk outside a repository (dot-directories and symlinks skipped), at most
10,000; `rows/2` turns them and the opened directories into rows. `Geex.Layout` gains the left column
(a quarter of the width, 20–36 columns, none below 60; shown at start from 100 columns), the editor
renders at its own width and moves over (`Geex.Screen.translate_x/2`), and `Alt+O` cycles tree ·
editor · edits. `tree` toggles it. Also fixed: `Geex.Attest.Discovery`'s start-up sweep logged an
"unexpected message" error for each `kill -0` port's exit when stale discovery files existed
(pre-existing; surfaced in this run's log). And a step-3 crash found by the coordinator's live test
of `8e041a6`: `Alt+M` / `Alt+P` with the edits pane focused hit `apply_action/4`, which has no clause
for the openers (`CaseClauseError`); the loop restarted, losing focus, scrolls and the selection.
The tree pane had copied the pattern. Both panels now share one helper (`panel_chord/2`) that opens
them as the editor's keys do.

**Live-verified** (geex TUI in a tmux pty, 120×30, scratch `XDG_STATE_HOME`, `Geex.run("~/geex/mix.exs")`,
navigation only): the tree listed `.claude/ config/ doc/ integrations/ lib/ presets/ priv/ test/` then
`.gitignore CLAUDE.md mix.exs mix.lock` (what git tracks), a `│` divider, the editor beside it with its
scroll bar at the right edge, and the edits pane under the editor only. `Alt+O` twice went editor →
edits → tree (title showed `Enter`); Down ×4 and Enter opened `lib/` (`▾ lib/` with `geex/`, `mix/`,
`geex.ex`); Down ×3 and Enter opened `lib/geex.ex` in the editor, focus back there. `tree` hid it (the
editor took the full width); `Alt+O` ×2 then went editor → edits → editor; `tree` again showed it with
`lib/` still open. Nothing was typed or saved. The log's one error line was the Discovery one above
(every geex logs to the same `/tmp/geex.log`; the coordinator's live geex was running alongside).

**Automated:** `tree_test` (6 + a doctest): the walk skips dot-directories; in a real `git init` work
tree, tracked + untracked, not ignored, not deleted; rows (directories first, an open directory under a
closed one stays hidden); the layout's column bounds; `Screen.translate_x/2`; the `tree` verb and palette
entry. `attest_test`'s sweep test now captures the log and refutes "unexpected message" (fails without
the fix). `loop/panes_test` (6), the first tests that drive the loop's `handle_info/2` (from a state
built by the new `Geex.Loop.new_state/2`, no terminal): `Alt+M` / `Alt+P` open the minibuffer and the
palette from the edits pane and from the tree (with the old routing put back, 2 fail with the
coordinator's `CaseClauseError`); other keys don't reach a buffer, Esc goes back; `Alt+O` cycles
editor → edits → tree → editor; Enter opens a directory. **877 tests + 28 doctests**, green twice,
`--warnings-as-errors` clean.

**Not tested:** the tree's drawing and keys beyond the run above (Right/Left, a list longer than the
pane); a repository with 10,000+ files (the cap is unit-reasoned, not measured); the walk's cap.

### 2026-10-15 — "Edited by you", build step 5 (ADR-0034 §8)

When you edit an agent's proposed change in Claude Code's permission prompt before accepting it, its
`tool_response.userModified` is `true`. The payload now sends `"user_modified": true` then (nothing
otherwise: every other message is byte-identical). The intake reads it as an optional boolean.
`Geex.Attest.who/1` builds the agent actor for the buffer, the edits list and the spool's chain, adding
`user_modified: true` only when set; the ledger codec keeps the key. The status line and the edits pane
say "edited by you". This is the last step: all of ADR-0034 is built.

**Live-verified** (geex TUI in a tmux pty, 100×24, scratch `XDG_STATE_HOME`): a `printf` changed line
2 of the open file, then a hand-made attestation with `"user_modified": true` was POSTed to every
running geex (this one answered `held`, the coordinator's `not_open`). The edits pane listed `hold.txt
claude-code/d25a8b6d, edited by you`; after `Alt+L` the line had its `▌` and the status line read `✎
claude-code/d25a8b6d · turn turn… · edited by you`. The tree beside it was a walk of the scratch
directory (not a repository). Before that, the edited payload script passed `sh -n` and the full
payload suite (the message unchanged when the flag is false), and the coordinator was told before the
live script changed.

**Automated:** `edited_by_you_test` (5): the intake's `user_modified` (true, false, absent, refused
otherwise); the actor keeps it through a held fast-forward, and an unedited write's actor has no such key;
a chain is marked if any write was edited; a reopen keeps it (the ledger); the status-line label and the
edits-pane row. `attest_payload_test` +1 (a real envelope with `userModified: true` sends
`user_modified`); `Geex.Attest.who/1` doctest. **883 tests + 29 doctests**, green twice,
`--warnings-as-errors` clean.

Also from the coordinator's live test of `ea6ec63` (the tree: all checks passed, including Right/Left,
a list longer than the pane, files added while unfocused, ignored and deleted files hidden, 59/60/120
columns, and the `Alt+M` / `Alt+P` fix): Left on a file now goes up to its directory (`panes_test`).
Its "first row never highlighted" report was checked here: with the editor's cursor on line 1, `tmux
capture-pane -e` showed the tree's row 0 with no background code, because it equals the end of the line
above (the editor's current-line tint) and tmux omits it; with the cursor on line 3 the row's
`48;2;49;35;33` is emitted. Not a bug. **883 tests + 29 doctests** after it.

**Not tested:** a real `userModified: true` from Claude Code's permission prompt (this session runs
without prompts; the captured fixtures all say `false`).

### 2026-10-16 — The tree: no cap, read in the background (ADR-0034 amendment)

The coordinator's live test of `a64fb05` passed (a 10,000-file repository listed in about a second,
Left to the parent, the walk outside a repository) and found that the 10,000-file cap cut the list
without saying so, on the git path too. The maintainer chose no cap. Measured first: geex opened in the
home directory (937,594 files, not a repository) froze the loop for 60 s cold, 18 s warm, at launch and
whenever the tree took focus, and each directory open or close took 14 s. Now the tree is read in a
monitored process of its own, in parallel inside it, and the rows come from an index built there.

**Live-verified** (geex TUI in a tmux pty, 140×40, scratch `XDG_STATE_HOME`), `Geex.run("/home/oof")`:
the tree said "reading…" and keys typed 0.8 s after launch landed in the scratch buffer; the tree filled
at 17 s. `Alt+O` into the tree (which starts a re-read; the rows stayed), down to `captAInHook/`, Enter:
it opened in about 60 ms and closed in about 60 ms (the polling's granularity is 50 ms). After the re-read
landed, the open directory and the selection were still there. RSS about 500 MB. No warnings or errors
in the log. Then `mix.exs` in the geex repository: the tree showed 0.8 s after launch.

**Measured** (`mix run`, warm cache, 8 schedulers): the walk 8.0 s in parallel (18.0 s one directory at a
time; 32 or 64 at once were no faster), sort 1.5 s, `Tree.index/1` 4.1 s in parallel (8.5 s in one process).

**Automated:** `tree_test` +1: 11,000 files, all listed by the walk and by git, and indexed;
`Tree.index/1` doctest; the rows tests now go through the index. `panes_test` +2: the loop doesn't wait
(the reader is recorded, no rows yet), a second focus starts no second read, an answer from another
process changes nothing, the answer brings the index; a reader that dies first gives the notice and an
empty index (so no re-read on the next frame). The pane tests deliver the reader's answer. **886 tests + 30
doctests**, green twice, `--warnings-as-errors` clean.

**Not tested:** a reader that really crashes (the test hands the loop a `DOWN` from a process that
exits `:boom`); a root too big for memory; the reader outliving a crashed loop (it finishes, and its
answer goes nowhere).

### 2026-10-16 — The coordinator's live check of `6a6e3df`; slow work measured for ADR-0035

**Live-verified by the coordinator session** (from this session's clean tree): it passed.
- **A 100,000-file git repository** (200 directories × 500 files, committed): the editor was up 0.77 s
  after launch; the tree said "reading…", then showed rows about 1 s after launch. `Alt+O` into the
  tree started a re-read; Down Down Enter sent during it opened `d002/`, and the selection stayed on it.
- **The home directory** (not a repository, warm cache): keys were live at once, and typing in the
  scratch buffer during the read worked. With the tree focused and still "reading…" (no rows), Down,
  Enter, Right, Left and Up did nothing, and nothing crashed. The tree filled about 10 s after launch.
  Refocusing started a re-read; during it the old rows, the open folders and the selection stayed, and
  navigation worked; all three were still there when the re-read landed. `Ctrl-X` exited cleanly (the
  BEAM gone within about 2 s). RSS about 0.9 GB there (about 500 MB in this session's run).

**Measured** for [ADR-0035](adr/0035-the-loop-never-waits.md) (`MIX_ENV=test mix run`, a scratch
directory, real `git merge-file`; nothing in the repository): a clean merge and save 93 ms on a 1 MB file
and 759 ms on 10 MB; a fast-forward 29 ms and 445 ms; opening a 1 MB file 5 ms, 10 MB 27 ms; reopening a
file with a ledger of 1,000 entries 9 ms, 10,000 entries 137 ms. Read from the code, not timed: opening
runs no git (`git rev-parse` runs once, from `Session.set_start/1`), and reconcile handles disk changes
in its own process, one file at a time.

No code changed; still **886 tests + 30 doctests**.

### 2026-10-16 — Fix: a highlighted buffer's reactor crashed on the buffer's other notices

Found live by the coordinator session in the maintainer's geex: with `lib/geex/ansi.ex` open, an agent
`Edit` made it go behind, and the log showed `Geex.Highlight.Reactor` terminating with a
`FunctionClauseError` on `{:geex_buffer_behind, …}`. The reactor subscribes to its buffer for
`{:geex_buffer_change, …}` and so receives everything the buffer sends its subscribers:
`:geex_buffer_behind` (since `b764891`), `:geex_buffer_attested` (since `a56cb85`, 2026-10-14) and
`:geex_buffer_notice` (since `36766ed`, 2026-10-14, also sent at subscribe when the buffer opened with a
notice). It had no clause for any of them. It is `:temporary`, so the file stayed uncoloured until it was
reopened (the loop paints no highlights when the reactor is gone; no loop crash). Every hold test and
live run since used `.txt` files, which have no grammar and so no reactor. Fixed with a catch-all
`handle_info/2` in the reactor, as the loop has.

**Live-verified** (geex TUI in a tmux pty, 100×24, scratch `XDG_STATE_HOME`; the maintainer's own geex
left running and the shared log not truncated): a scratch `hl.ex` showed 6 distinct foreground colours
on its 4 lines; a `printf` rewrote line 3 on disk, the status line read "behind disk (Alt+L)", and the
colours were still 6 after a keypress; after `Alt+L` ("caught up with the disk") line 3 read `x + 2` and
the colours were still 6. No `terminating` line from this instance (the two in the log are the
maintainer's, at 09:22).

**Automated:** `reactor_test` +2: a reactor sent `behind`, `attested` and `notice` messages still
highlights the next edit (a comment); a buffer on a real `.ex` file going behind through
`Buffer.disk_changed/2` leaves its reactor running. Both fail with the reported `FunctionClauseError`
without the fix. **888 tests + 30 doctests**, green twice, `--warnings-as-errors` clean.

**Not tested:** the maintainer's running geex (it still has the old code; it needs a restart, since
reopening the buffer starts the old reactor again).


### 2026-10-16 — The installed binary: Burrito, `mix geex.deploy` (ADR-0036)

Built by the coordinator session at the maintainer's request. Several things changed during the
build because the live checks failed first:

- **Elixir's CLI evaluates the arguments.** Checked with plain `erl … -s elixir start_cli -extra
  foo.txt`: it evaluates `foo.txt`, and with no argument the VM halts right after boot. So the
  binary works inside `Application.start/2` and never returns from it.
- **`System.stop/0` skipped every `terminate/2` under the binary.** The first build quit with
  status 0 but left the alternate screen, the discovery file and a ledger lock. Hence `Geex.stop/0`
  and the orderly stop in `Geex.CLI`.
- **The terminal restore was racy.** After that change, one of two SIGTERM runs still left the
  alternate screen on: `:prim_tty.write/2` is asynchronous, and the halt beat it. Hence the
  synchronous restore in `TerminalIO.terminate/2`.
- **Pointing Burrito's `custom_erts` at the asdf Erlang wasn't used.** Its copy step deletes the
  matching NIF files in the source tree. Burrito's phases are cut down instead.

**Live-verified** on `burrito_out/geex_linux` `0.1.0+797edb8a.dirty` (22 MB), in tmux with scratch
`XDG_STATE_HOME`/`TMPDIR`. The maintainer's running geex instances were left alone.

- **CLI:**
  - `--version` prints `geex 0.1.0+797edb8a.dirty` and exits 0, in 1.6 s on the first run (unpack)
    and 0.24 s after.
  - `-h` prints usage and exits 0; `--frob` prints the error and usage and exits 2.
  - `maintenance directory` names the unpack directory.
- **The trap:** `geex trap.exs a.txt`, where `trap.exs` is `IO.puts("EVALUATED")`, opened both, and
  nothing was printed.
- **TUI:**
  - The Elixir file was coloured, so the NIF loads in the release. The VM's command line has
    `-Bd`.
  - Typing and `Ctrl-O` saved to disk.
  - Bare `geex` in a repo, and `geex repo` from its parent, both showed the tree over a scratch
    buffer.
  - `cd sub; geex n1.txt ../b.txt` opened both; `buffers` listed `sub/n1.txt` and `b.txt`.
  - A clean quit removes the ledger lock and writes the ledger, under the scratch state dir.
- **Quitting:**
  - Three `Ctrl-X` and three SIGTERM runs each exited 0 with the alternate screen off, the cursor
    shown, the discovery file removed and no `terminating`/`error` lines in the log.
  - `mix run` launch, through the new `Geex.stop/0`: `Ctrl-X` exited 0, the terminal was restored
    and the discovery file removed.
- **Attestation through the binary:**
  - With `new.txt` open, the coordinator's own `Edit` went through captAInHook's payload. The log
    said `held` and the status line said "behind disk (Alt+L)".
  - `Alt+L` read "caught up with the disk (claude-code/7ccbf3d1)", and the edits pane listed
    `new.txt claude-code/7ccbf3d1`.

**Found, not fixed:** Ctrl-C hard-kills geex, under `mix run` too ([BUG-3](bugs.md)).
`prim_tty`'s raw mode leaves `isig` on (`stty`: `ixon isig -icanon -echo`).

**Automated:** `cli_test` +8 tests and 5 doctests:
- `parse/1`: paths, `--` anywhere, version and help, unknown options;
- `standalone?/0` off under test;
- `Geex.stop/0` and SIGTERM send `:geex_quit` to a registered `Geex.CLI`;
- other signals are ignored.

**896 tests + 35 doctests**, `--warnings-as-errors` clean.

**Not tested:**
- the install itself (`mix geex.deploy`'s copy, link and rollback), which runs after this commit
  from a clean tree;
- a Mac or another Linux machine (the binary isn't portable, by design);
- `GEEX_SERVE=1` under the binary.

### 2026-10-16 — The first real install, and `mix geex.deploy` prunes old unpacks (ADR-0036)

`mix geex.deploy` was run from the clean tree at `4c31f8c`:
- It built and installed `geex 0.1.0+4c31f8cd` at `~/.local/share/geex/bin/geex`, with the link
  `~/.local/bin/geex`. Neither existed before.
- `which geex` resolves to the link, and `geex --version` prints the commit's version.
- `--no-build` reinstalled and kept `geex.prev`. `--rollback` swapped them and printed the
  version now installed.

**Found and fixed:** Burrito removes only versions that sort *older*, and semver ignores build
metadata. The earlier `0.1.0+797edb8a.dirty` unpack (89 MB) stayed after `0.1.0+4c31f8cd` ran.
`mix geex.deploy` now removes every `geex_erts-*` beside the new version's directory. Checked:
`--no-build` printed "removed the old unpack geex_erts-16.1_0.1.0+797edb8a.dirty", and only the
new version's directory remains. The ADR-0036 consequence that claimed Burrito cleans up was
corrected.

**Live-verified** with the installed `geex` from the PATH, in tmux with scratch
`XDG_STATE_HOME`/`TMPDIR`: `geex b.txt` in the scratch repo showed the tree and the file. `Ctrl-X`
exited 0 with the alternate screen off, the discovery file removed and no `terminating`/`error`
in the log.

### 2026-10-16 — Ctrl-C and the other tty keys reach geex (BUG-3)

`Geex.TerminalIO` runs `stty -isig -ixon` on the tty after `:prim_tty` takes it, and puts the
`stty -g` settings from before back in `terminate/2`. `stty` runs on the VM's stdin device
(`/proc/<pid>/fd/0`): a probe showed that a port's child can't open `/dev/tty` ("No such device
or address"), since it has no controlling terminal. The same probe confirmed BUG-3's flags.
After `:prim_tty.init/1`, the tty read `ixon isig -icanon -echo`; after the `stty`, `-ixon -isig`;
after the VM halted, the shell's `ixon isig icanon` were back.

**Live-verified** under `mix run` in tmux (`runhold.sh`, scratch `XDG_STATE_HOME`), with bash in
the pane as the job-control shell:
- While geex ran, `stty -F <pane tty> -a` read `-ixon -isig`.
- Ctrl-Z: the process stayed `Sl+`, not `T`, and the frame stayed up.
- Ctrl-\\: still running; nothing was inserted.
- Ctrl-S, then `Z`: the `Z` appeared at once, so the screen didn't freeze.
- Alt+M, then Ctrl-C in the minibuffer: exit 0. The alternate screen was off, the discovery file
  and the ledger lock were removed, and the shell had `ixon isig` back.
- `kill -STOP`: bash took the terminal back (`ixon isig` restored, geex a stopped job), so
  `kill -CONT` left geex stopped in the background, as the coordinator saw. `fg` continued it in
  the foreground with `-ixon -isig` set again (the SIGCONT path). Ctrl-Q from the editor then quit
  cleanly.
- The installed binary (`0.1.0+c686550f`, without this fix) has the tty on its VM's fd 0, as
  `mix run` does. Ctrl-X exited 0.

**Automated:** +3 tests.
- `parser_test`: bytes 0 and 28–31 parse as `{:ctrl, ?@ | ?\\ | ?] | ?^ | ?_}`, not text. Ctrl-Z
  and Ctrl-S parse as Ctrl keys.
- `panes_test`: Ctrl-X, Ctrl-Q and Ctrl-C quit from the editor, both panes and the minibuffer.
  The minibuffer took only Ctrl-X before.

**899 tests + 35 doctests**, green twice, `--warnings-as-errors` clean.

**Also in this commit:**
- the shipshape IO gate allows `cli.ex`'s prints, matching CLAUDE.md;
- `rel/vm.args.eex`, `Geex.run/1`'s doc and the dogfood skill no longer say Ctrl-C is a signal
  or that Ctrl-Q and Ctrl-C are flaky quit keys;
- ADR-0036's consequence notes the fix.

**Not tested:**
- the fix under the installed binary, which needs a deploy from a clean tree;
- Windows Terminal, where the maintainer runs geex;
- a terminal where `stty` fails: geex logs a warning and runs with the keys as before (the code
  path is a `with`/`else`, not exercised live).

### 2026-10-16 — `geex 0.1.0+f9e59088` deployed: BUG-3's fix under the installed binary

`mix geex.deploy` from the clean tree at `f9e5908` (899 tests + 35 doctests green twice just
before it). It installed `0.1.0+f9e59088`, kept `0.1.0+c686550f` as `geex.prev`, and removed the
old unpack `geex_erts-16.1_0.1.0+c686550f`. No binary geex was running.

**Live-verified** with `geex` from the PATH in tmux (`-L deploy`), with bash as the pane's shell
and scratch `XDG_STATE_HOME`/`TMPDIR`, in a scratch repo:
- `geex --version` printed the version and exited 0; `geex --frob` exited 2.
- `geex a.txt` showed the tree and the file. The VM had the tty on fd 0, and the tty read
  `-ixon -isig`. The discovery file existed.
- Ctrl-Z and Ctrl-\ left it running (`Sl+`). After Ctrl-S, typed `q` went in, and Ctrl-O wrote
  `qalpha` to disk.
- Ctrl-C exited 0 with the shell's `ixon isig` back and the discovery file gone.
- `geex <dir>`, bare `geex` in the repo, and `geex notes.txt` (holding `IO.puts("x")`, not
  printed) each opened as expected. Ctrl-X exited 0 with the cursor visible and the alternate
  screen off.
- `$TMPDIR/geex.log` had no `terminating` lines.

**The coordinator's check** of the same binary, in its own tmux session with scratch state:
- `-isig -ixon` while running; Ctrl-S didn't freeze.
- Resizes 120×30 → 160×40 → 100×25 redrew at each size; Alt+O twice drew the pane hints right.
- Ctrl-Q exited with the discovery file gone; no `terminating` in the log.
- **Edge case, not a regression:** after an outside `kill -STOP`, `kill %1` (SIGTERM, then
  SIGCONT) left geex stopped again. It resumes in the background and touches the tty (most
  likely `prim_tty`'s raw-mode reset on SIGCONT), so the terminal stops it with SIGTTOU or
  SIGTTIN. `fg` then finished the quit: exit, discovery file gone, the shell back on the main
  screen with `isig`/`ixon`. `0.1.0+c686550f` behaved the same. With Ctrl-Z now a key, only a
  SIGSTOP from outside gets geex there.

**Not tested:** Windows Terminal; `--rollback` this time (it was checked at the first install).

### 2026-10-17 — The pane and file keys (ADR-0037)

The maintainer's keymap, relayed by the coordinator: `Alt+P` next pane, `Alt+I` palette, `Alt+O`
open a file (the minibuffer with `open ` typed, until the fuzzy finder lands), `Alt+K` close,
`Alt+T` tree, `Alt+L` edits pane, `Alt+J` fast-forward. The pane chords work from the tree and the
edits pane, the tree takes `Alt+A`/`Alt+D` as Left/Right, and opening a file gives the editor the
keys.

**Live-verified** under `mix run` in tmux (120×30, scratch `XDG_STATE_HOME`, a scratch git repo
with `a.txt`, `notes.txt`, `sub/s.txt`):
- `Alt+P` went editor → edits → tree; the edits pane's header reads `Alt+P`, and the tree's
  `Enter` hint showed when focused.
- In the tree, `Alt+W`/`Alt+S` moved, `Alt+D` on `sub/` opened it (`▾ sub/`, `s.txt` under it),
  and `Alt+A` closed it.
- From the tree: `Alt+I` opened the palette, whose `open` entry names `Alt+O`; `Alt+O` showed
  `geex:open `. Typing `notes.txt` and Enter opened it, and the next key typed into it, so the
  editor had the keys.
- `Alt+K` (after `Alt+Z` undid the typing) said "closed notes.txt" and showed `a.txt`.
- `Alt+J` said "already up to date with the disk". After `a.txt` changed on disk, the status line
  read "behind disk (Alt+J)", and `Alt+J` caught up and showed the new line.
- `Alt+L` hid and showed the edits pane; `Alt+T` hid and showed the tree.
- Ctrl-X exited 0, with no errors in the log.

**Automated:** +6 tests: `keymap_test` (the seven keys, both cases), `panes_test` (`Alt+O`,
`Alt+T`, `Alt+L` and `Alt+P` from each pane; the tree's `Alt+A`/`Alt+D`; `Alt+O` then Enter
focuses the editor; `Alt+K` closes). The `Alt+O`/`Alt+P`/`Alt+L` tests moved to the new keys.

**904 tests + 35 doctests**, green twice, `--warnings-as-errors` clean.

**Not tested:** Windows Terminal (where the maintainer runs geex); `Alt+K` on a buffer with
unsaved edits live (the refusal is the `close` verb's, unchanged and tested).

### 2026-10-17 — `Alt+O`, the fuzzy file finder (ADR-0028 amendment)

A `:files` minibuffer mode over the tree's file list, ranked by `Geex.Finder` (a file-name
match above any match across directories, then the shorter path), each query searched in a
monitored process that the next key kills. The list is packed into one binary so a search gets it
by reference. Enter before the answer (or before the read) waits and opens the top match.

**Measured** (`MIX_ENV=test mix run`, a million synthetic paths, 49 MB packed, 8 schedulers):
pack 150 ms; a query 208–303 ms; the first 100 of a blank query 12 µs; spawning a process that
holds the list 1 µs.

**Live-verified** under `mix run` in tmux (120×30, scratch `XDG_STATE_HOME`):
- In geex's own repo: `Alt+O` listed the files (name, then directory). `keym` put `keymap.ex`
  (`lib/geex/loop`) and `keymap_test.exs` first; `Alt+S` moved the highlight; Enter opened
  `keymap_test.exs` with the editor focused. `finder.ex` typed and Enter sent at once opened
  `lib/geex/finder.ex`. `qqqzzz` showed "(no files match)", and Enter said "no file matches
  “qqqzzz”". Ctrl-X exited 0, with no warnings or errors in the log.
- In the home directory (not a repository; the walk, about 937k files): `Alt+O` at once showed
  "(reading the files…)" while the tree said "reading…". Once read (about 33 s under load), typing
  `geex/lib/geex/finder.ex` and Enter opened it 0.8 s later, typing included. `keymap` kept the
  last results until its search answered (under 2 s), then listed `keymap.ex` and
  `keymap_test.exs` first. RSS was about 760 MB with the home directory loaded.

**Automated:** `finder_test` (3 tests + 4 doctests: matches the slow reference ranking over
30,000 paths and more than ten byte ranges; blank queries; the name band and tie order) and
`loop/finder_test` (9: the background read and blank listing; search then Enter; Enter before the
search; Enter before the read; a new key kills the old search and its late answer is ignored; Esc
stops it; no match; a search that dies; the `open` and `find` verbs). `panes_test` and
`buffers_test` moved to the new `open`.

**916 tests + 39 doctests**, green twice, `--warnings-as-errors` clean.

**Not tested:** Windows Terminal; a path containing a newline (it would split into two rows; git
quotes such names, the walk doesn't).

### 2026-10-17 — `geex 0.1.0+e0beef53` deployed (the keys and the finder)

`mix geex.deploy` from the clean tree at `e0beef5` (916 tests + 39 doctests green twice just
before it). It installed `0.1.0+e0beef53`, kept `0.1.0+f9e59088` as `geex.prev`, and removed the
old unpack. No binary geex was running.

**Live-verified** with `geex` from the PATH in tmux (`-L deploy`, scratch `XDG_STATE_HOME`/
`TMPDIR`, a scratch repo): `--version` printed it and `--frob` exited 2; `geex a.txt` showed the
tree and the file with the discovery file present; `Alt+O`, `s.txt`, Enter opened `sub/s.txt`;
typing and Ctrl-O wrote it; Ctrl-X exited 0 with the cursor visible, the alternate screen off and
the discovery file gone. `geex <dir>`, bare `geex` and `geex notes.txt` (holding `IO.puts("x")`,
not printed) opened as expected. The log had no `terminating` lines.

**Not tested:** Windows Terminal; `--rollback` (checked at the first install).

### 2026-10-17 — Split panes, each with its own tabs (ADR-0038)

File panes split the editor evenly (`Alt+-` top/bottom, `Alt+=` side by side), each with its own
tabs (`Alt+,`/`Alt+.`, `Alt+1..9`, a tab bar). The same file in two panes is one buffer with a
cursor per pane. Session's active buffer is the current pane's shown tab. `Alt+K` closes a tab;
an emptied pane closes; the only pane falls back to the buffer before. `Geex.Loop.Panes` is the
pure model, `Geex.Layout.split/2` the rectangles, and `Session.close_buffer/1` the one new Session
call.

**Adversarial review** (three reviewers, in parallel, read-only, each refuting its own
candidates against the code before reporting; nine findings survived, all fixed with tests):
- *Hand-off with Session:*
  - an edits-pane jump onto a background tab was overwritten by the tab's old cursor;
  - a key queued behind an open acted on the old tab (Alt+K could close the file just opened).
  Both fixed: an open now shows its tab in the same step. Also:
  - a tab left by an outside switch kept a stale cursor (fixed: each repaint copies the current
    tab's cursor);
  - `geex a b c` gave one to three tabs in reverse order, depending on scheduling (fixed:
    `Geex.Loop.open_tabs/1` makes them tabs a, b, c, a shown);
  - the only pane emptied by a crashed buffer stayed empty (fixed: it falls back to another
    open buffer or a scratch one).
- *Model and layout:*
  - a zero-width pane crashed the loop (also found by the render lens): splitting is now refused
    below 12×4 per half ("no room to split this pane"), and a pane a resize leaves under 3×3
    isn't drawn;
  - splitting an empty pane made an unclosable empty pane (fixed: it isn't split);
  - a buffer ending showed the next tab, not the one before (fixed).
- *Rendering:* a notice from another tab's buffer read as about the current file (fixed: it
  names its file).
- *Refuted* (checked, no defect): Panes invariants over 3,000 × 30 random operations; Layout
  tiling over 5,000 random trees; the parser's new Alt chords against CSI/SS3 and a lone Esc;
  the verbs' `tab` prefixes; the row arithmetic and hardware cursor; the tab bar with CJK and
  emoji names; subscription leaks.

**Live-verified** under `mix run` in tmux (scratch repo):
- `Alt+=` then `Alt+-`: three panes with dividers and tab bars.
- `Alt+O` opened `notes.txt` as tab 2 of the current pane.
- `Alt+P` went tree → each pane → edits.
- Typing in one pane showed in the other pane on the same buffer.
- `Alt+K`:
  - closed a tab whose buffer was in another pane, leaving the buffer open;
  - refused a dirty buffer;
  - after undo, closed the buffer;
  - closed a pane by its last tab;
  - closed the only pane's last tab to a scratch buffer.
- `geex a.txt notes.txt sub/s.txt` showed tabs 1–3 in order with `a.txt` shown.
- A third `Alt+=` in a narrow pane said "no room to split this pane".
- A resize to 20×6 and back drew without a crash.
- Ctrl-X exited 0, with no warnings or errors in the log.

**Automated:** `panes_model_test` (9: show, step/select, split, closing panes, the only pane, a
buffer ending, elsewhere?), `split_test` (14: the frame read back from the Renderer for side-by-side
panes and the tab bar; a cursor per pane; tabs; every Alt+K case; a buffer ending; a stale event;
an agent's edit in both panes; the verbs and palette; the size limit; an open showing at once;
startup tabs; another buffer's notice), plus `Layout.split/2`/`dividers/2` doctests.

**939 tests + 41 doctests**, green twice, `--warnings-as-errors` clean.

**Not tested:** Windows Terminal (`Alt+digit`, `Alt+-`, `Alt+=` there); the MCP surface driving
opens while the TUI runs (not served together today); a cursor in another pane shifting with an
edit above it (deferred: it is clamped, not moved).

### 2026-10-17 — `geex 0.1.0+f4ea2e76` deployed (split panes and tabs)

`mix geex.deploy` from the clean tree at `f4ea2e7` (939 tests + 41 doctests green twice just
before it). It installed `0.1.0+f4ea2e76`, kept `0.1.0+e0beef53` as
`geex.prev`, and removed the old unpack. No binary geex was running (a `pgrep -f` check matched
only its own shell; `ps` confirmed none).

**Live-verified** with `geex` from the PATH in tmux (`-L deploy`, scratch `XDG_STATE_HOME`/
`TMPDIR`, a scratch repo):
- `--version` printed it, and `--frob` exited 2.
- `geex a.txt notes.txt` showed tabs `1 a.txt  2 notes.txt`, with the discovery file present.
- `Alt+=` split the pane, and `Alt+O` `s.txt` opened as tab 2 of the new pane. Typing and Ctrl-O
  wrote it, and `Alt+.` switched to tab 1.
- Ctrl-X exited 0 with the cursor visible, the alternate screen off and the discovery file gone.
- `geex <dir>` and `geex notes.txt` (holding `IO.puts("x")`, not printed) opened as expected.
- The log had no `terminating` lines.

**Not tested:** Windows Terminal; `--rollback` (checked at the first install).

### 2026-10-17 — The coordinator's step 3 review: two nits fixed

The coordinator approved `f4ea2e7` after its own live test of the installed binary:
- tabs from the command line, splits, `Alt+O` into a pane, tab switching;
- shared-buffer typing, every `Alt+K` case, `Alt+P`;
- the split limit, a resize to 20×6.

It also read the maintainer's Windows Terminal settings: the only Alt binding added is
`alt+shift+d`, and the terminal's own pane and tab keys all need Shift or Ctrl, so `Alt+digit`,
`Alt+-`, `Alt+=`, `Alt+,` and `Alt+.` should reach geex there.

Fixed:
- The notice now reads "closed the tab; … is still open in another pane": a pane holds a
  buffer in one tab at most, so "another" always meant another pane.
- At 20×6 with four side-by-side panes, the two narrowest showed a stale `──` on their top row.
  A pane too small to draw was skipped, and after a resize the renderer assumes a blank
  terminal, so whatever the terminal showed there before stayed. Skipped panes are now filled
  with the theme background. Live: four panes, a resize to 20×6 drew the narrow ones blank, and
  back to 140×34 they came back.

**Automated:** `split_test` asserts the notice and the filled background. Both assertions fail
without the fix. **939 tests + 41 doctests**, green twice.

### 2026-10-17 — `geex 0.1.0+426290c1` deployed (the step 3 nits)

`mix geex.deploy` from the clean tree at `426290c` (939 tests + 41 doctests green twice). It
installed `0.1.0+426290c1`, kept `0.1.0+f4ea2e76` as `geex.prev`, and removed the old unpack; the
only BEAM VMs running were pharos's (checked by executable path, not `pgrep -f`, which matches its
own shell). Live with `geex` from the PATH: `geex a.txt notes.txt`, `Alt+=`, then `Alt+K` on the
new pane's tab closed the pane with "closed the tab; a.txt is still open in another pane"; Ctrl-X
exited 0, and the log had no `terminating` lines.

### 2026-10-17 — The mouse, step 1: the foundation in the file panes (ADR-0039)

Live in tmux (`-L geexdf`, 100×30, `set-clipboard on`, a scratch `XDG_STATE_HOME`), with the
mouse sent as raw SGR reports through `send-keys -l`:
- At start tmux showed mouse modes on (`mouse_any_flag`, `mouse_sgr_flag`, `mouse_button_flag`).
- A click on "baz" put the cursor at 2:9. A drag from the line's start over "foo_bar baz", then
  `Alt+C`, put `foo_bar baz` in tmux's buffer: the OSC 52 copy arrived.
- In a 200-line file: four wheel notches scrolled to line 13 with the cursor left at 1:1. A
  double-click on "number" selected the word (copied, it read `number`). A drag held on the
  scroll-bar row for half a second scrolled 9 lines and selected lines 21 to 38.
- A drag held on a long line's last column scrolled right. After the wheel, Delete edited line 1
  and the view came back to it.
- `mouse` turned the modes off, with its notice, and on again.
- The modes were reset by hand while geex was stopped, and bash's `fg` brought them back
  (SIGCONT). An outside `kill -STOP`/`-CONT` from a shell job stops geex again on its next read,
  as bash has taken the terminal; that is job control, not geex.
- Ctrl-X and SIGTERM both left the modes off and the alternate screen closed.

Reviewed adversarially (two agents: the loop and model; the terminal, parser and docs). Fixed:
- a click on the vertical scroll bar's column placed the cursor on text hidden under it;
- a drag to the right edge of a pane against the terminal's edge never scrolled right;
- a drag outlived a tab switch, an outside open or an edit, and selected from a stale anchor;
- a click's held scroll survived a split or a resize, leaving the cursor out of view (`hold`
  now carries the pane's size);
- after the wheel, a key that edits in place (Delete) acted out of view (any key in the editor now
  ends the hold);
- the auto-scroll kept going under the palette (a key now ends a drag; a tick checks the
  minibuffer);
- a double-click on a byte that isn't UTF-8 crashed the loop;
- Shift+wheel stopped short of the widest line's end when there was a vertical scroll bar;
- a mouse report split across reads more than 40 ms apart was typed into the buffer after the
  Esc timeout (now waited for, `Parser.mouse_report?/1`);
- the loop and TerminalIO could disagree on the mouse after a restart (the loop now sets it on
  init); modes 1005/1015 are turned off at start; a buttonless move decodes as `:move`;
- the ADR claimed tmux needs `mouse on` (it passes the mouse either way) and that the `at_exit`
  hook covers a halt (it doesn't run on one).

**Automated:** `test/geex/loop/mouse_test.exs` (22 tests: clicks by display column, focus, drag,
Shift+click, double-click, the wheel under the pointer, the held scroll, auto-scroll both ways,
the minibuffer, the verb, OSC 52 through a stand-in TerminalIO, and the review's cases) and the
parser's "mouse reports" (SGR, past 223, the wheel, modifiers, extra buttons, split reads, the old
form). **968 tests + 46 doctests**, green twice.

**Not tested:** Windows Terminal (its Shift+drag bypass, its OSC 52); a real mouse (reports were
typed in as bytes); the installed binary (next, with /deploy).

### 2026-10-17 — `geex 0.1.0+3647bb7c` deployed (the mouse, step 1)

`mix geex.deploy` from the clean tree at `3647bb7` (968 tests + 46 doctests green twice). It
installed `0.1.0+3647bb7c` and removed the old unpack; no other geex was running (checked by
executable path). Live with `geex` from the PATH in tmux (`-L deploy`, 120×30, scratch state):
- `--version` printed `geex 0.1.0+3647bb7c` (exit 0); `--frob` exited 2.
- `geex a.txt notes.txt` showed both tabs, and `notes.txt` (holding `IO.puts("x")`) opened
  without printing. Mouse modes were on, and the discovery file was present.
- A drag over `foo_bar` and `Alt+C` put `foo_bar` in tmux's buffer (OSC 52). Typing and Ctrl-O
  wrote the file.
- Ctrl-X and SIGTERM both left the mouse modes off, the alternate screen closed and the cursor
  visible. The discovery file was gone, and the log had no `terminating` lines.

**Not tested:** Windows Terminal; a real mouse; `--rollback` (checked at the first install).

### 2026-10-17 — The mouse, step 2: everything clickable (ADR-0039 §6)

The coordinator approved step 1 (`3647bb7`) after its own live test of the installed binary:
clicks on the right grapheme (after `日本語`, on the second half of `本`), drag, Shift+click and
double-click copies through OSC 52 (`日本語` too), the wheel, a held drag to line 54. It asked for
Alt+click to extend a selection as well, since Windows Terminal keeps Shift+click; built here.

Live in tmux (`-L geexdf`, 120×30, the tree and the edits pane shown), with raw SGR reports:
- Clicking the tree's `long.txt` opened it as tab 2, and a click on tab 1 showed `a.txt`.
  Clicking `sub/` opened it, and a second click closed it.
- Tab 2's `×` closed it ("closed long.txt"). `Alt+=` drew a `×` at each pane's right end; the
  second pane's `×` closed it ("closed the pane").
- `Alt+I`, `vsplit`, and a click on its row split the pane.
- After a save, the edits list's `a.txt  you` entry opened `a.txt` on a click.
- `a.txt` was written from outside. A click on "behind disk (Alt+J)" said "caught up with the
  disk" and showed the new line.
- Ctrl-X left the mouse modes off.

Reviewed adversarially (one agent). Fixed:
- a pane too small to draw closed from its invisible `×`;
- the wheel's hold on the tree or edits list survived a key that moved nothing, and focusing the
  list (`Alt+P`), so the highlight stayed out of view; Shift+wheel held a list it didn't scroll;
- a double-click on a folder opened and closed it;
- a dirty tab's `×` switched to the tab before refusing (now refused in place, naming the file);
- a click on the edits list read the entries again, so an edit arriving since the last frame
  shifted the rows (it now uses the rows drawn);
- a pane's `×` on another pane moved the current pane to its heir;
- a click on the tab already shown dropped the selection.

**Automated:** `test/geex/loop/mouse_click_test.exs` (20 tests: tabs, both `×`s and their
refusals, the tree, the edits list, the status line, the pickers, Alt+click, the review's cases);
`split_test` reads the new tab bar. **988 tests + 47 doctests**, green twice.

**Not tested:** Windows Terminal; a real mouse; the installed binary (next, with /deploy).

### 2026-10-17 — `geex 0.1.0+5370ea4c` deployed (the mouse, step 2)

`mix geex.deploy` from the clean tree at `5370ea4` (988 tests + 47 doctests green twice). It
installed `0.1.0+5370ea4c`; no other geex was running. Live with `geex` from the PATH in tmux
(`-L deploy`, 120×30, scratch state):
- `--version` printed `geex 0.1.0+5370ea4c`; `--frob` exited 2.
- `geex a.txt notes.txt` drew `1 a.txt ×  2 notes.txt ×`, with the discovery file present.
- A click on tab 1 showed it. A click on the tree's `long.txt` opened it as tab 3. `Alt+=`, then
  the new pane's `×`, closed the pane ("closed the pane").
- Typing and Ctrl-O wrote the file.
- Ctrl-X left the mouse modes off, the alternate screen closed and the cursor visible. The
  discovery file was gone, and the log had no `terminating` lines.

**Not tested:** Windows Terminal; a real mouse.

### 2026-10-17 — The mouse, step 3: resizing by drag handles (ADR-0038 §6)

The coordinator approved step 2 (`5370ea4`) after its own live test of the installed binary,
with nothing to fix. It noted that an `outside` edits entry opens where the cursor was (only
tool-call entries jump to their line), as Enter does; that is on the roadmap as a later nicety.

Live in tmux (`-L geexdf`, 120×30, the tree and the edits pane shown), with raw SGR reports:
- `Alt+=` then `Alt+-` drew `⠿` on the divider's middle, on the lower right pane's tab bar just
  before its `×`, on the tree's edge, and in the edits title's rule.
- Dragging the stacked handle from row 10 to row 5 moved pane 3's tab bar to row 5.
- Dragging the divider from column 74 to 59 narrowed the left pane; a double-click on it put it
  back to even.
- Dragging the tree's edge to column 40 and the edits title up to row 14 resized them (seen
  before the review fixes).
- The terminal resized to 90×24 kept the proportions.
- Ctrl-X left the mouse modes off.

Reviewed adversarially (two agents: the layout and model math, with sweeps over hundreds of
split trees and every size up to 110×45; the loop's mouse interplay). Even splits lay out as
before wherever the old layout kept panes at least 12×4. Fixed:
- short of room, a dragged split could collapse a pane to 0 rows or columns, and `ratio_at`
  could pass 1 (the least sizes now shrink in proportion);
- a dragged tree or edits pane could squeeze the editor below what its splits need
  (`Layout.least/1` now bounds them);
- a drag whose split changed under it (a pane closed) moved another split;
- the stacked handle was drawn on any blank cell, a tab's space included, where a press didn't
  take it, and a full tab bar left no cell to grab (each bar on a boundary now keeps a handle
  cell, drawn and hit-tested by `TabBar`);
- a press where a handle had been dragged from, or on a tab bar blanked by a `×`, counted as a
  double-click (presses now carry their kind);
- the edits handle vanished under the focused title's longer hint; a press on the tree's edge
  stopped focusing the tree; hiding a panel mid-drag reset its size.

**Automated:** `test/geex/loop/resize_test.exs` (15 tests: dividers, clamps, double-click, a
stacked and a nested split, a terminal resize, the tree and edits sizes, the drawn handles, a
full tab bar, the review's cases), Layout doctests (`ratio_at/3`, `handles/2`, `least/1`,
`resolve/3`'s sizes), `Panes.set_ratio/3`. **1003 tests + 51 doctests**, green twice.

**Not tested:** Windows Terminal; a real mouse; the installed binary (next, with /deploy).

### 2026-10-17 — `geex 0.1.0+839c64cb` deployed (the mouse, step 3)

`mix geex.deploy` from the clean tree at `839c64c` (1003 tests + 51 doctests green twice). It
installed `0.1.0+839c64cb`; no other geex was running. Live with `geex` from the PATH in tmux
(`-L deploy`, 120×30, scratch state):
- `--version` printed `geex 0.1.0+839c64cb`; `--frob` exited 2.
- `geex a.txt notes.txt` opened, with the discovery file present.
- `Alt+=`, then dragging the divider from column 74 to 54 and the tree's edge from 29 to 39,
  resized both. The press on the tree's edge focused the tree, so the next keys went there.
- In a second run, typing and Ctrl-O wrote `a.txt`.
- Ctrl-X and SIGTERM left the mouse modes off and the alternate screen closed. The discovery
  file was gone, and the log had no `terminating` lines.

**Not tested:** Windows Terminal; a real mouse.

### 2026-10-18 — Apache-2.0: LICENSE, NOTICE and a README

geex had no licence; it is now Apache-2.0 (`LICENSE`, the standard text, byte-identical to
captAInHook's), with a `NOTICE` for the third-party material in the tree. Checked by hand:
- `priv/grammars/{elixir,json}/parser.wasm` are byte-identical to the `.wasm` built in
  `~/tree-sitter-elixir` (commit 7937d3b, Apache-2.0 with MIT generated parser, per its own
  NOTICE) and `~/tree-sitter-json` (001c28d, MIT), and each `highlights.scm` to that commit's
  `queries/highlights.scm`. NOTICE names the commits and carries their licences.
- `priv/themes/birds-of-paradise.json` is the Zed port's palette; NOTICE carries the BSD
  3-Clause text from `~/birds-of-paradise-zed/LICENSE` (Joe Bergantine 2010, and the port).
- `mix.exs` has no package block, so there is no `licenses` field to set.
- The new top-level `README.md` says to clone `tree_sitter_wasm` beside geex (the path dep).

`~/tree_sitter_wasm` moved from MIT to Apache-2.0 in its own commit (0bcc4ac): LICENSE, a NOTICE
for its tree-sitter-json test fixtures (the same build, MIT), and the licence in `mix.exs` and
`Cargo.toml`; its 8 tests green. geex: **1003 tests + 51 doctests**, green twice.

**Not tested:** nothing runs differently; the clone-and-build steps in README.md were not run on
a fresh machine.

### 2026-10-18 — A deploy keeps the unpack a running geex uses (BUG-4); `geex 0.1.0+5b995d0f` deployed

Three deploys:
- **`dcce38b`** installed a binary that printed `0.1.0+839c64cb`: the commit changed no module,
  so Mix kept the old `geex.app` (the release directory said `+dcce38ba`). Its prune also
  removed `+839c64cb`'s unpack under the maintainer's open geex, which crashed (BUG-4; the
  coordinator session stopped it with SIGTERM, cleanly).
- **`9a366ef`** removes `geex.app` before building. It installed `0.1.0+9a366eff` and was
  checked live (`--version`, `--frob` exit 2, `geex a.txt notes.txt` with the discovery file,
  typing + Ctrl-O wrote `a.txt`, `notes.txt`'s `IO.puts` not run, Ctrl-X left the alternate
  screen and the mouse modes off, the discovery file gone, no `terminating` lines). No geex was
  running.
- **`5b995d0`** is the BUG-4 fix. Live, with scratch state in tmux (`-L deploy`): one geex
  from `geex.prev` (unpack `+dcce38ba`, which the deploy would not keep as prev) and one from
  `~/.local/bin/geex` (`+9a366eff`, about to become prev), both running through the deploy. It
  printed `kept geex_erts-16.1_0.1.0+dcce38ba, in use by pid …` and installed `0.1.0+5b995d0f`;
  all three unpacks stayed. Afterwards both geex opened `notes.txt` with `Alt+O`, toggled the
  tree, and quit with Ctrl-X: exit 0, alternate screen and mouse off, no `terminating`, `undef`
  or crash lines in either log, both discovery files gone.

One of the two, started in the same second as the other, printed Burrito's "Failed to load the
metadata file" for `+dcce38ba` before taking the screen: its start-up cleanup
(`do_clean_old_versions`) read that directory while the other was still unpacking it. It skips
such a directory. It never removes a geex unpack itself (semver ignores `+<sha>`).

**Automated:** `test/geex/deploy_test.exs` runs a process from a fake unpack and reads it back
from `/proc`; the `stale_unpacks/3` doctest. **1004 tests + 52 doctests**, green twice.

**Not tested:** a dirty deploy over a running geex of the same dirty version (it stops, by
reading the code); `--rollback` to the kept `geex.prev` unpack.

### 2026-10-18 — The tree follows files coming and going (ADR-0034 amendment)

The maintainer saw `NOTICE` and `README.md` never appear in an open `geex .`'s tree.
`Geex.Tree.Watcher` now watches, without recursion, the root, the directories holding listed
files and their immediate subdirectories, and the loop reads the files again on a create,
delete or move.

**Live** (`mix run` in tmux, `-L geexdf`, 120×30, a scratch repository with `lib/m.ex`, `a.txt`
and an ignored `_build/dev`):
- `inotifywait` ran with no `-r`, over the root, `_build` and `lib`.
- `echo n > NOTICE` from outside: `NOTICE` showed within a second.
- `mkdir notes`, then a file in it: `notes/` showed. The watch was restarted over the root,
  `_build`, `lib` and `notes`, one `inotifywait` at a time. A second file in `notes/` raised no
  error.
- `rm a.txt`: gone from the tree. `mv lib/m.ex lib/n.ex`, and later (with `lib/` opened by a
  click) `renamed.ex` to `again.ex`: the open folder showed the new name in place.
- A `touch _build/dev/x.beam` changed nothing.
- After Ctrl-X no `inotifywait` was left, and the log had no warnings or errors.

**Automated:** `test/geex/tree/watcher_test.exs` (7 tests + a doctest): the directories it
watches, a burst being one message and edits none, a new set starting a new worker before the
old one stops, a stopped worker asking for a read and giving up after two, no backend, and,
where `inotifywait` exists, a real watch (a new file, a file in a new directory after the next
read, a deletion, nothing from `_build/dev`). `panes_test.exs`: a change reads again, a change
during a read reads once more, and the highlight keeps its file when a row comes in above it.
**1012 tests + 53 doctests**, green twice.

**Not tested:** a root past 4096 directories; reconcile's watch, now non-recursive, beyond the
suite (each open file's directory still has its own watch).

### 2026-10-18 — An agent's created file reaches the edits pane (ADR-0032); a new directory is watched at once

Two follow-ups:
- **Created files.** The payload now sends `created: true` for a `Write` that created its
  file, and geex lists it as the agent's.
- **Nested directories.** The coordinator's live check of `31a56fa` found that `mkdir -p e1/e2`,
  then a file in `e1/e2` a second later, never showed. A directory made is now watched at once
  with what's under it that git doesn't ignore.

**Live** (`mix run` in tmux, 140×34, a scratch repository with `/_build/` ignored, scratch
`XDG_RUNTIME_DIR` and state):
- `geex-attest.sh` with the real `write-create.jsonl` envelope, aimed at a new
  `made-by-agent.txt` (`GEEX_ATTEST_DIR` set to this geex's discovery directory), exited 0. The
  tree showed the file, and the edits pane a row `made-by-agent.txt  claude-code/56544d6f`.
- `mkdir -p e1/e2 _build/prod/x`, 1.5 s, `echo hi > e1/e2/late.txt`: `e1/` appeared. The watch
  covered `e1` and `e1/e2`, not `_build/prod`.
- After Ctrl-X: no `inotifywait` left, and no warnings in the log.

**Automated:**
- `attest_payload_test.exs`:
  - `write-create.jsonl` sends `created`, `sha256` and the ids, with no `before`;
  - a writer with null prior text that isn't a create sends nothing;
  - through the real `POST /attest`, an unopened created file is an agent row;
  - a fresh empty buffer credits the create on fast-forward;
  - a buffer that held text keeps `:external`.
- `ledger_test.exs`: a spooled `created` line starts from `""`.
- `watcher_test.exs`:
  - `new_dirs/2` skips dot-directories and git-ignored ones;
  - a directory-create event restarts the watch over its subtree, which outlasts the next read;
  - the real-inotify test now covers the late nested file.
- **1017 tests + 54 doctests**: the new tests passed 30 repeats. Of 30 full-suite runs, one had a
  failure whose test I didn't capture; 28 further runs were clean.

**Not tested:** a real Claude Code `Write` creating a file through captAInHook (the envelope is
the captured fixture); the flaky failure above.

### 2026-10-18 — `geex 0.1.0+658e67d5` deployed (the tree watcher, created files)

`mix geex.deploy` from the clean tree at `658e67d` (1017 tests + 54 doctests green). It installed
`0.1.0+658e67d5`, removed the `+9a366eff` and `+dcce38ba` unpacks (none in use) and kept
`geex.prev`'s `+5b995d0f`. Live with `geex` from the PATH in tmux (`-L deploy`, scratch state):
- `--version` printed `geex 0.1.0+658e67d5`; `--frob` exited 2.
- `geex a.txt notes.txt` opened both, with the discovery file present. `notes.txt` holds
  `IO.puts("x")`; nothing was printed.
- `NOTICE` created from outside, and `d1/` (`mkdir -p d1/d2`, then a file in `d1/d2` 1.5 s later),
  showed in the tree.
- Typing and Ctrl-O wrote `a.txt`.
- Ctrl-X: alternate screen and mouse off, discovery file gone, no `terminating` lines, no
  `inotifywait` left.

**Not tested:** Windows Terminal.

### 2026-10-18 — Compiled grammars cached on disk (ADR-0040 step 2)

`tree_sitter_wasm` 0bc6629 adds wasmtime's compilation cache (`load_grammar/4`, `cache_dir:`).
geex passes `$XDG_CACHE_HOME/geex/wasm`.

**Measured** (8 cores, release NIF):
- **The NIF alone,** five loads per VM:
  - Elixir's `parser.wasm`: 141–145 ms each with no cache, 5 ms from the cache. That held in a
    second VM, so the cache is on disk and not in memory.
  - JSON: 9 ms with no cache, 0.4 ms from the cache.
  - Timing each phase put the rest of Elixir's load (~67 ms) in `Query::new` (its
    `highlights.scm`), which isn't wasm.
- **Through `Geex.Highlight.Grammars.handle/1`,** a new VM each time with a scratch
  `XDG_CACHE_HOME`: Elixir 154 ms, then 72 ms; JSON 3 ms, then 0.

**Read, not run:** that a wasmtime upgrade misses the cache. The key hashes
`Config::module_version`, and loading a cached artifact checks the version again. The test
"an entry wasmtime can't load is compiled again" damages every entry, and the next load compiles
and highlights the same.

**Automated:**
- `tree_sitter_wasm`, 11 tests:
  - the cache's files appear, and a cached load highlights the same;
  - a damaged entry is recompiled;
  - a file where the directory should be, or a path under that file, loads with no cache;
  - a bad grammar is still an error.
- geex: `grammars_cache_test.exs` (where the cache goes; off under test). **1018 tests + 54
  doctests**, green twice.

**Not tested:** the installed binary's first start with an empty cache against a warm one (next,
with the deploy); a wasmtime version bump for real.

### 2026-10-18 — `geex 0.1.0+10439898` deployed (the wasm cache, a stripped NIF)

**Two deploys from `1043989`**, both from a clean tree with 1018 tests + 54 doctests green:
- The first had the cache, with the NIF unstripped.
- The second followed `tree_sitter_wasm` 89a8723 (`strip = true`).

Both are `0.1.0+10439898`, since the version names geex's commit only. So `geex.prev` is now the
first of the two and shares the new one's unpack directory name: a `--rollback` to it would run
from the stripped build's files. That is harmless here, since the code is the same, but a
version doesn't name a changed sibling dependency.

**Sizes:**
- **The NIF:** 17.1 MB before (the coordinator's measurement), 18.7 MB with wasmtime's cache
  feature, 14.5 MB stripped.
- **The installed binary:** 22.6 MB, then 22.1 MB.

**Live** (`geex` from the PATH in tmux, `-L deploy`, scratch state, `TMPDIR` and
`XDG_CACHE_HOME`):
- `--version` printed `geex 0.1.0+10439898`.
- `geex a.ex b.json` highlighted `defmodule` in Birds of Paradise's keyword orange.
- After the first run, the cache held three compiled modules (tree-sitter's stdlib, Elixir,
  JSON). A second run added none.
- Ctrl-X both times: alternate screen and mouse off, no `terminating` lines, the discovery file
  gone.

**Not tested:** how much sooner the first frame is highlighted with a warm cache; the
measurement is the step's NIF and `Grammars` numbers above.

### 2026-10-18 — The built-in terminal theme, and the terminal's background (ADR-0040 step 3)

`Geex.Theme.Terminal` (the terminal's own colours), the OSC 11 query and the parsing of its
answer, the palette's `mark` fallback, and the `theme` verb.

**Live** (`mix run` in tmux, 120×30, `a.ex`):
- `theme terminal` drew in 16-colour SGR only: `defmodule`/`do`/`def` in 35, `A` in 36, `f` in
  34, the string in 32, the comment in `3;90`. The divider and the line numbers were in 90.
- tmux with no client attached doesn't answer OSC 11, so this was the fallback: select-all
  showed `ESC [7m` on the text.
- Sending `ESC ] 11 ; rgb:1e1e/1e1e/2e2e ESC \` into the pane, as a late answer would come:
  the selection turned `48;2;80;80;92`. Sent again with BEL: the cursor's line took
  `48;2;46;46;61`.
- No character of either answer reached the buffer.
- Birds of Paradise, the default, still shows its active line (`48;2;49;35;33`).
- Ctrl-X was clean, and the log had no errors.

**Automated:**
- `parser_test.exs` "OSC answers":
  - BEL and ST endings, with keys around;
  - an answer split at every byte, held and read whole;
  - a late answer after a key, and another OSC;
  - Alt+] held, then flushed as keys;
  - an ESC inside that isn't ST;
  - an endless OSC dropped past its cap;
  - the `osc_reply?/2` doctests.
- `theme_test.exs`:
  - every capture Birds of Paradise styles has a 16-colour or default style;
  - the SGR it draws in;
  - light and dark, and the tint;
  - `Theme.names/0`;
  - the `Theme.Terminal` doctests (the tint numbers, `parse_rgb/1`).
- `loop/theme_test.exs`:
  - `theme`, `theme terminal` and an unknown name;
  - an answer tints the terminal theme and is only kept under another;
  - a bad answer or OSC 10 changes nothing and types nothing;
  - with no answer, the picked tree row and the selection are reversed in the Screen;
  - Birds of Paradise has no mark.
- **1031 tests + 58 doctests**, green twice.

**Not tested:** Windows Terminal's answer to OSC 11 (the maintainer's terminal; the ADR's
"verify" item); a light terminal live.

### 2026-10-18 — `geex 0.1.0+4a5b7268.89a87236` deployed (the terminal theme; the version names the NIF)

`mix geex.deploy` from the clean trees at geex `4a5b726` and `tree_sitter_wasm` `89a8723`
(1031 tests + 58 doctests green twice).
- **The version:** it installed `0.1.0+4a5b7268.89a87236`, the first version of the new shape
  (`60dadc9`). Its unpack sits beside `geex.prev`'s `+10439898`; no other was left to prune.
- **Live** with `geex` from the PATH in tmux (`-L deploy`, scratch state):
  - `--version` printed it; `--frob` exited 2.
  - `geex a.ex notes.txt` opened, with the discovery file present; `notes.txt`'s `IO.puts` didn't
    run.
  - `theme terminal` redrew in 16-colour SGR (`defmodule` 35, `A` 36).
  - Typing and Ctrl-O wrote `a.ex`.
  - Ctrl-X: alternate screen and mouse off, the discovery file gone, no `terminating` lines.

**Not tested:** Windows Terminal.

### 2026-10-18 — The step 3 review's fixes, and the catalog builder (ADR-0040 step 4)

**The review's fixes (`da47ac9`):** an adversarial review of `60dadc9..4a5b726` (a subagent; it
ran parser probes, and `isatty` under a pty) found these, each fixed and, where it can be
tested, tested:
- the status line drew no bar under the terminal theme;
- with stdout not a terminal, Alt+] was held about 18 years;
- a held `ESC ] 11 ;` had no timeout;
- "not an OSC after all" lost the `]` or a paste;
- `build_id` read the shell's directory and lost geex's sha without a git sibling;
- a failed theme took the theme's name;
- ANSI 8 comments vanish in Solarized Dark.

**The builder:** `mix geex.catalog`, from scratch, with an empty `_build/catalog/src`.
- It cloned the 15 repositories (TypeScript and TSX share one), checked each tag's commit, built
  16 grammars with the tree-sitter CLI 0.26.9, and loaded each in the NIF. It packed them and
  Birds of Paradise and wrote `catalog/catalog.json`, in 40 s.
- A second run wrote a byte-identical `catalog.json`, so the wasm build and the zips are
  deterministic.
- Seven packages, unzipped and loaded, highlighted a sample with the expected captures:
  - TypeScript got JavaScript's `function` and `keyword` from the merged queries;
  - TSX got `tag` and `attribute`;
  - HEEx, Erlang, YAML, Python and Markdown each got theirs.
- Each grammar package holds `parser.wasm`, `highlights.scm`, `manifest.json` and its licence
  files (Elixir's NOTICE too).

**Automated:** `catalog_test.exs`:
- every recipe is in the catalog, and nothing else;
- each entry has a 64-hex sha256, an asset named by it, an https URL ending in it, a size and a
  licence;
- each grammar has endings or file names, an ABI in 13–15 and a 40-hex commit;
- no ending is claimed twice;
- file names map to the right grammar (`.ts` and `.tsx`, `rebar.config`, `.bashrc`,
  `index.html.heex`; a bare `.md` is none);
- the `Package` doctests: a deterministic zip, sha256, the asset name, the ABI.

**1036 tests + 63 doctests**, green twice.

**Not tested:** the packages from the release host (it doesn't exist yet); installing them
(step 5).

### 2026-10-18 — Windows Terminal answers OSC 11 (step 3, hand-verified by the maintainer)

The maintainer ran `theme terminal` in Windows Terminal (`0.1.0+4a5b7268.89a87236`) on
`lib/geex.ex` and sent the coordinator session a screenshot:
- the cursor's line (104) was tinted, which needs the terminal's answer to OSC 11;
- the syntax was in the scheme's own ANSI colours.

This closes step 3's "Windows Terminal" item. In the same screenshot:
- the edits pane listed `NOTICE`, `CLAUDE.md`, ADR-0040 and `testing.md` as this session's
  (`claude-code/d25a8b6d`), through the live captAInHook path;
- the tree showed `catalog/` as it was being made.

### 2026-10-18 — `geex 0.1.0+7b5a2931.89a87236` deployed (the review's fixes, the catalog)

`mix geex.deploy` from the clean trees at `7b5a293` and `tree_sitter_wasm` `89a8723` (1036
tests + 63 doctests green). It installed `0.1.0+7b5a2931.89a87236` and removed the unused
`+10439898` unpack. Live with `geex` from the PATH in tmux (`-L deploy`, scratch state):
- `--version` printed it; `--frob` exited 2.
- `geex a.ex notes.txt` opened, with the discovery file present; `IO.puts` didn't run.
- `theme terminal`: the comment drew dim and italic (`2;3m`), the status line in reverse video
  (`7m`).
- Ctrl-X was clean: no discovery file left, no `terminating` lines.

**Not tested:** installing a package (step 5; the catalog is embedded, nothing reads it yet).

### 2026-10-18 — Installing grammars and themes, and loading what's installed (ADR-0040 step 5)

**Live, against the real release** (`v0.1.0`, created by the coordinator session), with scratch
`XDG_DATA_HOME` and `XDG_CACHE_HOME`:
- **`Install.install/1`:**
  - `rust` installed; the download went through GitHub's 302 to the asset CDN, with full TLS
    verification.
  - `birds-of-paradise` installed in 147 ms.
  - `nope` was `{:not_in_catalog, "nope"}`.
- **Afterwards:**
  - `rust`'s directory held `parser.wasm`, `highlights.scm`, `manifest.json`, `LICENSE` and
    `installed.json` (sha256, `source: catalog`, time).
  - `language_for_path("a.rs")` was `{:ok, "rust"}`, and Rust highlighted.
  - `grammar_status("a.py")` was `{:available, "Python"}`.
- **`Install.fetch/1` against badssl.com:**
  - `wrong.host`, `self-signed` and `expired` were each refused at the TLS handshake
    (`handshake_failure`, `bad_certificate`, `certificate_expired`);
  - `badssl.com` itself fetched;
  - a missing GitHub asset was `{:http_status, 404}`.
- **`geex install --list`** (as `Geex.CLI.install(["--list"])`) printed the 17 packages with
  kind, size and status: available, installed, or bundled for elixir and json.
- **The TUI, without a restart:**
  - `a.py` was open as plain text in a `mix run` geex.
  - `geex install python` ran in a second process with the same data directory.
  - About 2 s later the open file showed Python's colours, and the status line said "Python
    highlighting installed".
  - The first try didn't colour: the loop subscribed to the new reactor with
    `Reactor.subscribe(r) && r`, and `subscribe` answers the overlay, `nil` before the first
    pass, so the loop kept `nil`. Fixed, with a test.

**Automated:**
- `install_test.exs` (15 tests and a doctest):
  - a local grammar directory installs, is used and is recorded as local, then is replaced in
    place by a zip;
  - a local theme zip installs, and `theme` lists and loads it;
  - entries are refused: `../evil`, `sub/…`, `run.sh`, `/abs`;
  - a "symlink" entry lands as a plain file;
  - more than 64 MB unpacked is refused;
  - a manifest naming another kind or a bad name is refused;
  - a grammar of ABI 16 is refused;
  - an installed one of ABI 16 is `needs_update`, with no language and `{:abi, 16}`;
  - opening such a file shows the hint, and a later install gives it a reactor the loop
    follows;
  - a catalog download whose sha256 differs is refused (`GEEX_CATALOG_URL=file://`);
  - `update?/1`;
  - over loopback HTTP (Bandit): a redirect, a redirect loop, a 404, a 40 MB body cut off;
  - the `redirect/2` doctests (no https→http);
  - another geex's install is noticed once per burst, and not again for the same sha256, with
    a stub and with inotify;
  - only `Geex.Install` reaches the network (the import tables).
- `catalog_test.exs`, the CLI doctests (`install`, `-- install`).
- **1051 tests + 66 doctests**, green twice.

**Not tested:** the installed binary's own download (next, with the deploy: the release must
carry `:inets` and `:ssl`); a zip whose headers lie about sizes (the heap cap is there, not
exercised).

### 2026-10-18 — Step 5 in the binary; the step 5 review's fixes; a flaky-test fix

**In the binary** (`0.1.0+743a7fc7.89a87236`, then the `.dirty` builds of the halt fix):
- **The release:** `geex.rel` lists `{inets, "9.4.2", load}`. The first try failed to build:
  Mix refuses `:load` for a dependency of a permanent app, and `:ssl` is ThousandIsland's.
- **Installing:** `geex install go nope` installed Go from the real `v0.1.0` release in 1.06 s.
  It said "nope isn't in this geex's catalog" and exited 1. `--list` then showed go installed.
- **Pipes:** `geex install --list | head -1` hung (exit 124 under a 15 s timeout). The fix is
  one write for the table, and a halt with `flush_timeout: 2_000`, since the default halt waits
  to flush a closed pipe. After it: exit 0.
- **The TUI:** `geex m.go r.rs` (Rust not installed), then `geex install rust` in another
  terminal, then `r.rs`: `fn` turned keyword-orange with "Rust highlighting installed". The same
  held installing first and then `open r2.rs` at once. Python and Go files highlighted from
  their installs.

**The review** (an adversarial subagent over `73b3120`, with probes): its findings are in
ADR-0040's step 5 notes, each fixed. They have tests in `install_test.exs` "review fixes":
- a live lock means busy, and a dead one's lock is taken over, leaving nothing beside the
  package;
- a manifest listed over 64 KB is refused;
- null, empty or non-string file names are refused, and `match/2` ignores them;
- a package directory ignores other files, refuses a link, and writes 0644;
- reserved names and wrong types are refused;
- a stale cached grammar is compiled again.

**Flaky tests:** a full-suite run failed in `tree/watcher_test.exs` twice, in different tests,
seed 291424 the second time. Both were an `assert_receive` with ExUnit's default 100 ms, which
the watcher's restart (a `git check-ignore`, a new worker) can exceed under the full suite's
load; 30 runs of the file alone passed. `test_helper.exs` now sets `assert_receive_timeout:
1_000`, and 10 full runs in a row passed. This is likely also the earlier failure whose name
wasn't captured.

**1057 tests + 66 doctests**, green 10 times in a row.

### 2026-10-18 — `geex 0.1.0+2ec264e7.89a87236` deployed (step 5 and its review's fixes)

`mix geex.deploy` from the clean trees at `2ec264e` and `tree_sitter_wasm` `89a8723`. Live with
`geex` from the PATH, scratch `XDG_DATA_HOME`, `XDG_CACHE_HOME` and state:
- `--version` printed it; `--frob` exited 2.
- `geex install --list | head -1` exited 0.
- `geex install typescript birds-of-paradise` installed both from the real release, exit 0.
- `geex a.ts notes.txt` highlighted `const` and `x` from the installed TypeScript grammar, with
  the discovery file present.
- Ctrl-X was clean: no discovery file left, no `terminating` lines.

**Not tested:** Windows Terminal with the new binary.

### 2026-10-18 — `Alt+Y`, the settings view (ADR-0040 step 6)

**Live** (`mix run` in tmux, 110×26, scratch `XDG_CONFIG_HOME`, `XDG_DATA_HOME` and
`XDG_CACHE_HOME`, `a.js` holding a template string):
- **The hint:** opening `a.js` said "JavaScript highlighting available: Alt+Y".
- **Languages:** `Alt+Y` showed the four tabs and the 16 languages (sizes; elixir and json
  "bundled"), with JavaScript already highlighted.
- **Installing:** Enter installed it from the real release; the row turned "installed", and the
  message line said "installed JavaScript". After Esc, `export` and `function` were in keyword
  colour.
- **Themes:** a click on "Themes" (SGR press at column 16, row 1) switched tabs. ↑ previewed
  `terminal`, its row in reverse video (tmux doesn't answer OSC 11). Esc put Birds of Paradise
  back.
- **Keys:** typing `split` listed `Alt+-  Alt+=` and the ⠿ handle.
- **Nothing kept:** nothing had been chosen, so no `settings.json` was written. The log had no
  errors.
- **A wrong label, fixed:** the bundled Birds of Paradise showed "available"; it says "bundled"
  now.

**Automated:**
- `loop/settings_test.exs` (10 tests and the `KeyHelp` doctest):
  - Languages rows and statuses, and Enter installing only what's available;
  - tabs, moving, closing and quitting, and Keys' search with Backspace;
  - Themes: the preview on moving, choosing on Enter, "in use";
  - the mouse on a tab, a row (acting as Enter), the wheel;
  - in the editor: `Alt+Y` full screen (the reversed tab, the rows), keys not reaching the
    buffer, Esc and `Alt+Y` closing;
  - a previewed theme put back on Esc, a chosen one kept in `settings.json` and applied at the
    next start;
  - the mouse and tree toggles kept and applied, a malformed value ignored;
  - an install from the view running off the loop, its "installing…" status and its error
    message (a `file://` catalog with wrong bytes);
  - the hint once, and `Alt+Y` opening on that language;
  - an up-to-date install fetching nothing, while `force: true` does fetch.
- **1067 tests + 67 doctests**, green twice.

**Not tested:** Windows Terminal; the view at very small sizes (under ~40×10).

### 2026-10-18 — `geex 0.1.0+ae9b714f.89a87236` deployed (the settings view)

Live with `geex` from the PATH, scratch XDG directories:
- `geex install go` installed it; again, it said "go is already installed (up to date; --force
  installs it again)" and fetched nothing.
- `geex a.py m.go` said "Python highlighting available: Alt+Y".
- `Alt+Y`, Tab, ↑, Enter chose `terminal`: "✓ in use", "theme terminal kept", and
  `settings.json` held `{"theme":"terminal"}`.
- Ctrl-X was clean, with no `terminating` lines.

**Not tested:** Windows Terminal.

### 2026-10-18 — geex is bare (ADR-0040 step 7)

`priv/` is gone. The Elixir and JSON grammars and Birds of Paradise are test fixtures, installed
into the test data directory by `test_helper.exs`.

**Live** (`mix run` in tmux, scratch XDG directories, so nothing installed and no settings):
- `a.ex` drew in the terminal's own colours (39/90, no truecolor), as plain text. The status
  line said "Elixir highlighting available: Alt+Y".
- `geex install elixir` from another process: about 2 s later `defmodule`/`do` were magenta
  (35) and `A` cyan (36), in the terminal theme.
- The log had no errors.

**Automated:** every test that used the bundled grammars or theme now uses the fixtures (as
installed packages, or via `Geex.Fixtures.birds/0` for the colour checks). New: `default/0` is
the terminal theme; `named/1` loads an installed theme and refuses one that isn't. **1067 tests
+ 67 doctests**, green twice.

**Not deployed yet:** held, at the coordinator session's request, until the step 6 review's fixes
are in. After it lands, the maintainer's geex shows plain text until `geex install elixir`.

### 2026-10-18 — The step 6 review's fixes; General's paths

An adversarial review of `ae9b714` (a subagent with probes) found three state bugs, one latent
bug that step 7 made reachable, and smaller ones. ADR-0040's step 6 notes list them; each is
fixed. `loop/settings_test.exs` "review fixes" has a test each:
- a slow install no longer chooses its theme after the user chose another;
- Tab to Themes highlights the theme in use;
- General shows and turns over what's kept, not the session (`{"tree": true}` with the tree
  hidden reads "on", and Enter keeps false);
- a `settings.json` that isn't JSON is left alone, and the view says so;
- a hint from a file opened behind the view is kept for later;
- a 3-row screen's help line takes no click, and drawing at 10×2 doesn't crash;
- `--force` alone, or with `--list`, lists;
- General's paths keep their file name at 40 columns, cut from the left with "…".

**BUG-5:** a new flake, the reconcile quiet-period test finding the buffer behind an empty
file, happened once in ~13 full runs (seed 125550; not reproduced in 3 runs of that seed). It is
in `bugs.md` with what is known. Nothing in this run's code explains it.

**1075 tests + 67 doctests.** One run of three hit BUG-5; ten more had one hit (that one), the
rest green.

### 2026-10-18 — `geex 0.1.0+1cbe3f34.89a87236` deployed: geex is bare (step 7)

- **First deploy:** `99cd35eb`, from the clean tree at `99cd35e` (steps 7 and the review's
  fixes), as the coordinator session asked: after the step 6 review's fixes, with the release up.
- **Live with the binary,** scratch XDG directories, nothing installed:
  - `--version`, `--frob` (2).
  - `geex install --force` listed the catalog, exit 0.
  - `geex a.ex notes.txt`: plain text in the terminal's colours, with "Elixir highlighting
    available: Alt+Y".
  - `Alt+Y` opened on Elixir ("available"); Enter turned it "installed" with "installed Elixir".
    After Esc, `defmodule` was magenta (35).
  - Ctrl-X was clean, with the discovery file gone.
- **The binary showed a layout bug:** General's "Compiled grammars" label overflowed its column,
  and its path was cut on the right. `1cbe3f3` fixed it.
- **Redeploy:** `1cbe3f34`. General at 100 columns aligned, each path cut from the left with
  "…", ending in `settings.json`, `geex` and `wasm`. Ctrl-X was clean, with no `terminating`
  lines.

**For the maintainer:** their installed geex now shows plain text until `geex install elixir`
(or `Alt+Y`). The coordinator session told them beforehand.

**Not tested:** Windows Terminal with the bare binary.

### 2026-10-18 — BUG-6: one release in the binary; `geex 0.1.0+bf7ccc25.89a87236` deployed

The coordinator session found 23 geex releases in the bare binary's unpack, some carrying the old
`priv/grammars` and `priv/themes` (BUG-6). After `bf7ccc2`'s deploy:
- **The unpack:** `lib/` holds one `geex-*` directory, and
  `find <unpack> -name '*.wasm' -o -name 'birds*'` finds nothing.
- **Sizes:**

  | | Before (`1cbe3f34`) | After (`bf7ccc25`) |
  |---|---|---|
  | Unpack | ~114 MB | 86 MB |
  | Binary | 22,334,760 bytes | 21,938,408 bytes |

  The old releases compressed well, so the binary shrinks less than the unpack.
- **Burrito:** no `/tmp/burrito_build_*` was left after the build. 15 from earlier deploys,
  about 1.8 GB, were removed by hand; each held a geex release.
- **Live** (`geex` from the PATH, scratch XDG directories):
  - `--version`; `--frob` (2);
  - `geex install elixir`, then `geex a.ex notes.txt`, with `defmodule` magenta (35);
  - Ctrl-X clean: no discovery file left, no `terminating` lines.

**1075 tests + 67 doctests**, green twice.

### 2026-10-18 — `Alt+A` / `Alt+D` change tabs in the settings view

**Live** (`mix run` in tmux): `Alt+Y`, then `Alt+D` reversed "Themes". Three `Alt+A` reached
Keys, with its search still empty. The footer read "← → or Alt+A Alt+D tabs".

**Automated:** `settings_test.exs` (`Alt+D`/`Alt+A` in both cases, wrapping, never typed into
the search; KeyHelp lists them). **1076 tests + 67 doctests**, green twice.

**Deployed** as `0.1.0+ce000aec.89a87236`. In the installed binary (tmux, scratch XDG directories)
`Alt+Y` then `Alt+D` reversed "Themes", and Ctrl-X was clean.

### 2026-10-18 — BUG-5: the quiet-period test assumed a deadline (fixed), and its kin

**Reproduced.** The method, the coordinator session's:
- CPU load: `yes > /dev/null` ×8, then ×16, on 8 cores;
- `mix test test/geex/reconcile_test.exs --repeat-until-failure` alongside.

It failed on the second pass. A temporary copy of the old test alone, repeated under ×16, failed
again; this time the buffer was behind the sha256 of "v2 done\n".

**The verified cause:** the test's own reconciler, doing what it should. The test writes "v2 half",
sends an event, writes "v2 done\n", sends another, then checks it is "still quiet", assuming the
150 ms quiet period outlasts all that. Under load the test process is descheduled past 150 ms:
- **after both writes:** the reconciler reads the final bytes (the reproduction);
- **mid-`File.write!`**, after the truncate and before the bytes: it reads `""` (the first
  sighting).

A temporary probe in `Buffer.disk_changed/2`, logging any call with `""` and its caller,
recorded none in the reproduction, so no other process read the file. `lib/` was put back
byte-for-byte.

**The fix:** the test no longer races a clock.
- Its reconciler's quiet period is an hour, and the test delivers the reconciler's own
  `{:settled, path, ref}` timers itself. The superseded first one must read nothing, the last
  must read the final bytes, once.
- A new test checks that a real 20 ms quiet period runs out by itself, waiting up to 5 s for the
  result instead of asserting a deadline.
- `session_test.exs` started the global reconciler three times with the real `inotifywait`
  backend on the shared temp directory, while saying "no real inotify". That was a hazard but
  not the cause; they use the stub now.

**Its kin, found by the same load:** at ×8 load, three more tests assumed an idle machine.
- `tree/watcher_test.exs` slept 300 ms for `inotifywait` to set its watches. It now creates
  probe files until one's event arrives.
- It also waited 1 s for a restart that runs `git check-ignore` (now 10 s), and checked "no
  restart" with a 50 ms `refute_receive` (now `:sys.get_state/1`, then `refute_received`).
- `Reactor.await/3` (tests only) gave a first pass, which compiles a grammar, 1 s. It now
  defaults to 10 s, returning as soon as it's there.
- At ×16, `tree_test.exs`'s 10,000-file test passed ExUnit's 60 s per-test limit. It has 300 s.

**Checked:**
- under ×16, `reconcile_test.exs` repeated with no failure;
- under ×8, four full suites (random seeds) green;
- unloaded, green twice;
- under ×16 the full suite takes over 140 s, past what I ran it for: oversubscribed twice over.

**1077 tests + 67 doctests.**

### 2026-10-18 — a frame costs the screen, not the file (ADR-0035 amendment)

Every key was slow in `lib/geex/loop.ex` (141 KB, 27,772 spans). `:eprof` showed the frame
doing whole-file work:

- `Paint.to_screen` walked all 686,000 graphemes, and its byte → style map covered every span;
- `max_line_width/1` and `line_count/1` split the whole text;
- `Reactor.render/1` copied every span to the loop.

Now:

- Paint slices out only the visible rows (`Paint.visible_lines/3`, one `:binary.matches/2`
  scan) and resolves only the spans over their bytes.
- The reactor indexes each overlay once (`Geex.Highlight.SpanIndex`), and `Reactor.render/3`
  answers a byte window by binary search.
- `line_count/1` counts newline offsets, and `max_line_width/1` stops at the first line too
  short in bytes to be wider.

**Measured** in-process: a scratch script started the app with highlighting on, opened loop.ex
at 120 × 40, and took the median of 10 runs.

| | Before | After |
|---|---|---|
| a frame | 323 ms | 9.8 ms |
| Down and its frame | 1,388 ms | 10.6 ms |
| a typed `x` and its frame | — | 13.8 ms |
| `Alt+1` tab switch and its frame | — | 8.8 ms |
| a typed `x` alone | — | 0.18 ms |
| `render/3` alone | — | 0.012 ms |

**Guard:** `test/geex/loop/frame_cost_test.exs`. It paints loop.ex three times over (~420 KB,
over 50,000 spans) from line 5,568, through `Loop.handle_info/2`. The best of five runs for a
frame, Down plus a frame, and `x` plus a frame must each be under 150 ms. With `lib/` stashed
(the old code) it fails at 1,264 ms for a frame; with the new code it passes.

**Also tested:**
- `span_index_test.exs`: two doctests, plus 200 random windows over 2,000 random spans, each
  equal to a walk over all of them;
- `reactor_test.exs`: `render/3` equals `render/1` filtered to the window, exact and across an
  optimistic shift;
- `Paint.visible_lines/3` doctests, wired in through `doctest Paint`.

**Folded in:** the coordinator session's follow-up to BUG-5. The inotify test of
`tree/watcher_test.exs` asserts that `_build/dev` is not in the watcher's directories, and
drains late events before writing there.

**Not checked here:** the key-to-screen time in the installed binary, through a terminal. That
goes in the deploy entry.

**1081 tests + 70 doctests**, green twice.

**Deployed** as `0.1.0+571a2782.89a87236` and timed in the installed binary. Setup: tmux at
120 × 40 with scratch XDG directories, in a scratch repository holding a copy of loop.ex. The
time runs from `send-keys` until `capture-pane` shows the new cursor position on the status
line, so it includes tmux's round trip. Medians of 11 runs:

| | Time |
|---|---|
| Down at line 1,200 of loop.ex | 15 ms (12–24) |
| a typed character there | 19 ms (15–24) |
| the same round trip on a one-line file (the floor) | 10 ms (8–12) |
| Down in the previous binary (`geex.prev`, `0.1.0+ce000aec`), 7 runs | 364 ms (360–392) |

So geex's own share of a key on loop.ex is about 5 ms for Down and 9 ms for typing.

**Also checked:**
- `--version`, and `--frob` exits 2;
- `geex notes.txt` (holding `IO.puts("x")`) opened the file, and typing and `Ctrl-O` saved it;
- `geex .` showed the tree and a scratch buffer;
- `Ctrl-X` gave the shell back;
- the attestation file was there while geex ran and gone after;
- the log had no `terminating` lines.

**Not checked:** a terminal other than tmux.

### 2026-10-18 — the scroll bars take the mouse; the edits handle stays put (ADR-0039 §7)

**What changed:**
- A press on a file pane's vertical or horizontal bar takes the thumb. On the track, the thumb
  jumps to centre on the pointer.
- Dragging scrolls live, and the release ends it. The cursor stays where it was until a key
  moves it.
- `Geex.Loop.ScrollBar` is pure: the layout, the thumb, the hit test and the exact inverse. The
  drawing and the mouse share it.
- The coordinator session relayed the maintainer's bug report and its cause: the edits pane's
  `⠿` jumped about 8 columns when a click focused the pane, because it was centred in a rule
  whose length depends on the hint. It now sits at the pane's centre, clamped into the rule.

**Automated:**
- `scroll_bar_test.exs` (7 tests + 5 doctests):
  - the bar the mouse finds is where the frame draws the thumb;
  - a track press jumps there (the thumb's middle on the pointer) and leaves the cursor;
  - a thumb dragged row by row keeps the grabbed row under the pointer;
  - a drag past the ends stops at the top, or with the last line at the bottom, off the bar too;
  - a key brings the cursor back into view;
  - the horizontal bar jumps and drags;
  - a press on the other pane's bar focuses that pane;
  - with no bar, the last column is text.
- `resize_test.exs`: the handle at the pane's centre, focused and not; a click on the title
  leaves it under the pointer (the old code moved it to column 67); a narrow pane keeps it
  between the name and the hint.

**Live, dev build in tmux** (120 × 30, scratch XDG directories, loop.ex), with raw SGR reports
sent by `send-keys -l`:
- a press on the track's last row jumped to the end (line 3,713 at the bottom);
- a drag to row 10 put line 1,740 at the top, with the thumb at row 10;
- a drag off the bar to row 2 went back to line 1;
- the cursor stayed at 1:1 throughout;
- the edits handle stayed at column 60 when a click on it focused the pane and swapped the hint;
- the log had no errors.

**Not checked:**
- the horizontal bar live (loop.ex had no line wider than the pane);
- a real mouse in Windows Terminal.

**1090 tests + 75 doctests**, green twice.

**Deployed** as `0.1.0+08c39067.89a87236` and checked in the installed binary. Setup: tmux at
120 × 30, scratch XDG directories, the tree and the edits pane hidden, and a 60-line file whose
lines grow to 300 columns. Raw SGR reports were sent by `send-keys -l`.

- **The horizontal bar:** a press at the track's right end moved the thumb to the end. A press on
  the thumb, dragged left past the start, brought it back to column 0.
- **The vertical bar:** a press at the bottom of the track put the last line at the bottom, with
  the cursor still at 1:1. Down then moved the cursor to 2:1 and scrolled back to it.
- `Ctrl-X` gave the shell back.
- The log had no errors.

The deploy entry above covers the rest of the binary's checks.

### 2026-10-18 — the release trimmed: 21.9 → 9.6 MB (ADR-0036 §5)

**What changed:** a release step (`trim_release/1`) between assembling and Burrito's wrap.
- `erts-*/bin` keeps only `beam.smp`, `erlexec`, `erl_child_setup` and `inet_gethost`, each
  stripped with `--strip-debug`.
- The step stops the build if geex's code reaches a module the release lacks.
- Every OTP application stays.

**Measured.** I built the binary from the uncommitted tree and copied the installed
`0.1.0+08c39067` for the "before". Both were unpacked into a scratch `GEEX_INSTALL_DIR`; the
launch was timed in tmux to the first frame.

| | Before | After |
|---|---|---|
| the binary | 21,949,432 B | 9,624,376 B |
| unpacked | 86,816,974 B | 38,842,716 B |
| first run (unpack and `--version`) | 1,519 ms | 808 ms |
| warm `--version`, median of 7 | 228 ms | 225 ms |
| warm launch to first frame, median of 5 | 363 ms | 360 ms |

**The closure check:**
- On the old release it found the six expected names: `Mix`, `Mix.Task`, `:dbg`, `:erl_syntax`,
  `:erl_syntax_lib` and `:Dict`.
- The trimmed build passed it.
- `deploy_test.exs` checks it on fake beams (a call through a dependency to a missing module is
  found; a module geex doesn't reach is ignored), and again on the last built release.

**Live smoke of the trimmed binary.** Scratch XDG directories and a scratch repository.
- `install --list` worked.
- `install elixir` ran over the network (httpc, TLS, DNS through `inet_gethost`) in 0.77 s.
- `install ./json.zip` installed a local package.
- In the TUI on loop.ex:
  - highlighting was on (the terminal theme's colours, comments dim italic);
  - an attest POST returned `not_open` for an unopened file and `held` for the open one, and a
    wrong token got 401;
  - the buffer showed "behind disk", and `Alt+J` caught up, attributed to claude-code/smoke, with
    both entries in the edits pane;
  - typing and `Ctrl-O` saved;
  - `Alt+O` found notes.txt;
  - `Alt+Y` showed the tabs; `Alt+D` switched; Enter on Bash installed it;
  - a click placed the cursor (4:14), a press at the scroll bar's bottom jumped to the end, and
    the wheel scrolled;
  - `Ctrl-X` gave the shell back, and the discovery file was removed;
  - the log had no `undef`, `nofile`, `terminating` or crash lines.
- **The crash path:** SIGUSR1 to the VM. The stripped `beam.smp` wrote `erl_crash.dump`
  (5.3 MB, "Received SIGUSR1") and exited 1, and the shell came back. As with any signal that
  skips `Geex.stop/0`, the alternate screen wasn't restored and the discovery file stayed; I
  removed it.

**1093 tests + 75 doctests**, green twice.

**Not checked:**
- a remote shell or distribution, now impossible (no `epmd`);
- the release's own `bin/geex` script, broken by the missing `erl` and unused by Burrito.

**Deployed** as `0.1.0+712750a1.89a87236`: the binary is 9,632,232 B, and its unpack in
`~/.local/share/.burrito` is 40 MB, with only the four programs in `erts-16.1/bin`.

**Checked in the installed binary** (tmux, scratch state):
- `--version`, and `--frob` exits 2;
- `geex notes.txt` opened the file without running it, and typing and `Ctrl-O` saved;
- `geex .` showed the tree;
- the discovery file was there while geex ran and gone after `Ctrl-X`;
- `Ctrl-X` gave the shell back;
- the log had no `terminating`, `undef` or `nofile` lines.

### 2026-10-18 — the handles show which way they move: `⣿` and `⠛⠛` (ADR-0038 §6)

**What changed:**
- The maintainer's choice, relayed by the coordinator session: the same grip turned.
- An edge dragged left and right shows `⣿`: a side-by-side divider, the tree's edge.
- An edge dragged up and down shows `⠛⠛`: a stacked split's bar, the edits pane's title. It
  fills the two columns the bar's hit area already had.
- Each glyph is one constant in `Geex.Loop.TabBar` (`handle/1`).
- The edits title centres the two columns, clamped into its rule.
- The Keys tab names both glyphs, and now also the scroll bar (a click jumps; drag the thumb).

**Automated:** in `resize_test.exs`:
- each orientation draws its own glyph: the divider and the tree's edge `⣿`, a stacked split's
  bar and the edits title `⠛⠛`, and the two differ;
- the edits handle stays put when a click focuses the pane;
- a narrow pane keeps it between the name and the hint;
- a doctest pins the two glyphs.

**Live, dev build in tmux** (120 × 30, a side-by-side split): `⣿` mid-divider (column 75) and
at the tree's edge (column 30), and `⠛⠛` at the edits title's centre.

**Not checked live:** a stacked split's bar (the tests cover it).

**1093 tests + 76 doctests**, green twice.

**Deployed** as `0.1.0+3852ff83.89a87236`. In the installed binary (tmux, scratch state),
`geex .` then `Alt+=` showed the same three handles. `Ctrl-X` gave the shell back, and the log
had no `terminating` or `undef` lines.

### 2026-10-18 — the edits list is kept across restarts (ADR-0034 amendment)

**What changed:**
- `Geex.Edits.Log` appends each row added or upgraded to `$XDG_STATE_HOME/geex/edits.jsonl`
  (`0600` in `0700`): one open-append-write-close per line, no contents. It rotates to
  `edits.1.jsonl` past 512 KB, and loads both, skipping torn and unusable lines.
- `Geex.Edits` reads the file in its own process on start and folds it (`fold/1`, keyed) into
  the earlier rows.
- The pane lists those after this run's, under an `── earlier ──` divider, dated, the newest 500
  under the root.
- The divider takes no selection.
- Enter on a row whose file is gone and not open says so.

**Automated:**
- `edits_test.exs` (6 new tests, 3 new doctest blocks):
  - rows come back as earlier ones, in order, with an upgrade as one row and the modes
    0600/0700;
  - a torn line, non-JSON, a wrong version and bad bytes are skipped, a file of random bytes
    loads as none, and the list still works;
  - an unwritable file stops only the writing;
  - rotation at three lines' worth keeps the newest generation pair;
  - two concurrent writers of 300 lines each give 600 whole rows;
  - `fold/1` equals adding row by row, over 50 random 60-row sequences.
- `mouse_click_test.exs`: the divider and the dated rows on screen; Down and Up step over the
  divider; a click on it does nothing; Enter on a gone file gives the notice; focusing the pane
  with no rows of this run's starts past the divider.

**Measured:** 6,000 agent rows written rotate to a 512 KB and a 37 KB generation. Loading those
1,578 rows takes 5 ms to read. Starting `Geex.Edits` and its first `rows/1` took 43 ms with
`add/2`'s scan, and 12 ms with the keyed `fold/1`.

**Live, dev build in tmux** (scratch `XDG_STATE_HOME`, a scratch repository):
- an attest POST for a.txt and a save of notes.txt each wrote one line, with the file `600` and
  the directory `700`;
- after a restart both came back under `── earlier ──`, dated `Oct 18 15:2…`, beside a
  hand-added `doomed.txt` row whose file I had deleted;
- `Alt+P` into the pane selected `doomed.txt`, past the divider;
- Enter on `doomed.txt` said "doomed.txt no longer exists";
- Enter on a.txt's agent row opened it at the top: its write isn't in this buffer's history;
- the log had no errors or warnings.

**1100 tests + 79 doctests**, green twice.

**Not checked:**
- two live geex instances sharing the file (the concurrent-writer test covers the appends);
- a rotation in a running geex.

**Deployed** as `0.1.0+c1a9cb7e.89a87236`. Checked in the installed binary (tmux, scratch
`XDG_STATE_HOME`):
- `geex notes.txt`, a typed character and `Ctrl-O` wrote one line, mode `600`;
- `Ctrl-X` gave the shell back;
- `geex .` started again and showed the save under `── earlier ──`, dated;
- the log had no `terminating`, `undef` or warning lines.

From this build on, the maintainer's own geex keeps its list in
`~/.local/state/geex/edits.jsonl`.

### 2026-10-18 — a row after a torn line was lost (found in review, fixed)

**Found by** the coordinator session, in `0.1.0+c1a9cb7e` with scratch XDG directories:
1. Two saves gave two rows.
2. A fragment was appended with no newline (`{"at":"…","path":"/x/torn`), as a full disk or a
   crash mid-write leaves.
3. Then geex relaunched and saved twice.

The first new row joined the fragment's line, so it failed to decode and was lost for good: the
pane showed 3 earlier rows, not 4.

**Fix:** `Log.append/3` writes `"\n"`, the row, `"\n"` as one write, so a row always starts a
line of its own. Loading already skipped empty lines.

**Automated:** a new `edits_test.exs` test replays the repro: two saves, a torn fragment, a
restart, two more saves. `load/1` gives all four rows with one line skipped, and a restarted list
shows 4. With `log.ex` stashed (the old code) it fails, missing `/r/c.ex`. The rotation test now
counts the extra byte per row.

**Also from that review:** rotation's remaining window (three instances at the bound at once
can clobber one generation) is now named in ADR-0034's amendment and in `log.ex`, and accepted.

**1101 tests + 79 doctests**, green twice.

**Deployed** as `0.1.0+573091e7.89a87236`. I ran the coordinator's repro in the installed
binary (tmux, scratch `XDG_STATE_HOME`): two saves, a torn fragment, a relaunch, two more saves.
The next start showed all four rows under `── earlier ──`.

### 2026-10-18 — installed rows in light blue in the Alt+Y view (ADR-0040 §7)

**What changed:**
- `Geex.Theme.Palette` has an `installed` slot: a theme's `"installed"`, else ANSI 14 when dark
  and ANSI 4 when light. The terminal theme picks the same way by its background.
- Languages and Themes rows carry `installed`: an installed package (an update or not), or the
  theme in use.
- `Settings.draw/4` draws such a row's text in the slot, highlighted or not.

**Automated:**
- `settings_test.exs`, through `Settings.draw/4` with a distinct slot colour:
  - Elixir (installed) draws in the slot and Rust (available) in `fg`;
  - highlighted, Elixir keeps the slot on the highlight's background;
  - on Themes, the built-in theme counts only while in use.
- `theme/load_test.exs`: a theme's `"installed"` is read; unset it gives 4 when light and 14
  when dark; a bad value is an error.
- `theme_test.exs`: the terminal palette gives 14 with no background or a dark one, and 4 on a
  light one.

**Live, dev build in tmux** (120 × 30, the maintainer's own data directory, Birds of Paradise
in use):
- On Languages, Bash, CSS, Elixir and HTML (installed) drew in SGR 96, bright cyan, and Erlang,
  Go and HEEx (available) in Birds' `fg`.
- The highlighted Bash row was cyan on Birds' active-line background.
- On Themes, Birds of Paradise (installed, in use) was cyan, and the terminal theme plain.

**1104 tests + 79 doctests**, green twice.

**Not checked:**
- a light theme live;
- Birds of Paradise with its own slot colour (the catalog package isn't changed: that needs a
  rebuild and an upload).

### 2026-10-18 — Birds of Paradise's installed colour: #86B4BB (ADR-0040 §7)

**What changed:** `catalog/themes/birds-of-paradise.json` sets `"installed": "#86B4BB"`, its
lightest blue (the `tag` colour). This was the maintainer's choice over the deeper `#6C99BB`.
`mix geex.catalog --only birds-of-paradise` rebuilt its package and entry: asset
`theme-birds-of-paradise-aa8d2d44b5d2.zip` (1,917 bytes), still under the v0.1.0 base.

**Checked:**
- A second build gave the same bytes (sha256 `aa8d2d44…c081f`).
- With `GEEX_CATALOG_URL` pointed at `_build/catalog/dist/` and scratch data and config
  directories, `Install.install("birds-of-paradise")` installed it, hash verified, and the
  palette read `{:rgb, 134, 180, 187}`.
- Live in the dev build via tmux, with Birds in use, its Themes row drew in
  `38;2;134;180;187`.

**Not done here:** the upload. The zip must be on the release its URL names before a binary
pinning it is deployed, so this commit isn't deployed.

**1104 tests + 79 doctests** (unchanged: the test fixture keeps the old file).

### 2026-10-18 — the accent: open files in the tree, the focused edits entry (ADR-0040 §7)

**What changed:**
- The slot is renamed `accent` (theme key `"accent"`), since it now has three uses. Birds of
  Paradise's file follows, and its package is rebuilt: `theme-birds-of-paradise-200e35e52d56.zip`.
- **The tree:** a file open in a tab of any pane is in the accent, and the current tab's file is
  bold as well, read from the panes each frame.
- **The edits pane:** focused, its highlighted entry is in the accent on the active-line bar (a
  "disk is newer" one too). The palette's `mark` stays.
- **The tree:** focused, its highlighted row is in the accent too (the maintainer's yes).

**Automated:** `mouse_click_test.exs`:
- in the tree, a.txt is in the accent and bold while current; after b.txt opens, b.txt is accent
  and bold while a.txt is accent only; Alt+K on b.txt returns it to `fg` and a.txt to bold;
  the focused tree's highlighted row is `accent` on `active_line_bg`;
- the focused edits pane's highlighted entry is `accent` on `active_line_bg`, and `fg` when not
  focused.
- The renamed slot's tests are in `theme/load_test.exs`, `theme_test.exs` and
  `settings_test.exs`.

**Live, dev build in tmux** (the maintainer's Birds of Paradise, installed before the slot, so
the fallback): a.txt open drew SGR 96, and notes.txt open and current drew bold SGR 96. Focused,
the edits pane's `▸ notes.txt  you` was SGR 96 on Birds' active-line background.

**Before this, a test run failed once and wasn't seen.** `4cd2fd3` was committed after the
second of two full runs showed `1 failure`. My command piped `mix test` through `tail`, so its
exit status was lost and the commit went ahead. 19 more full runs passed, and I couldn't find the
failing test. Commits are now gated on `mix test`'s own exit status.

**1106 tests + 79 doctests**, green twice.

**Not checked:** a light theme live (the 14 themes, next, include six).

### 2026-10-18 — fourteen more themes, and the v0.2.0 catalog (ADR-0040 amendment)

**What changed:**
- Catppuccin Mocha and Latte, Gruvbox Dark and Light, Solarized Dark and Light, Rosé Pine and
  Dawn, One Dark and One Light, Tokyo Night, Dracula, Nord and Kanagawa, each as JSON plus a
  LICENSE in `catalog/themes/`, with a recipe in `themes.exs`.
- `mix.exs` has `catalog_release: "v0.2.0"` (the catalog task's base), and geex's version is
  0.2.0.
- A full `mix geex.catalog` first empties `dist`.

**How the themes were made:**
- Five subagents, one per family, fetched each upstream: palette repository and editor port.
  Each read the licence file at a recorded commit, copied it verbatim into the `.LICENSE`, and
  mapped 55 captures from the official palette after the port.
- All 14 are MIT.
  - Nord: nordtheme/nord and nordtheme/vim, not the GPL-2.0 nord.nvim.
  - Tokyo Night: the MIT VS Code theme, not the Apache-2.0 Neovim port.
  - Gruvbox's original repository has no LICENSE file: its README says MIT/X11, and that is
    copied verbatim beside gruvbox.nvim's MIT LICENSE.
- I then checked contrast across all of them and raised what geex's chrome needs, each time to
  the theme's own nearest colour:
  - `line_number` (it also draws the tree's directories): Tokyo Night 1.55 → 2.50, Nord 1.69 →
    2.43 (comments too: nord-vim's `#616E88`), Kanagawa 2.23 → 3.33;
  - Catppuccin Latte's `cursor` (notices): 2.34 → 3.48, maroon.

**Contrast, as shipped** (WCAG; `al` = `active_line_bg`):

| Theme | fg/bg | fg/al | fg/selection | line number/bg | cursor/bg | accent/bg | accent/al |
|---|---|---|---|---|---|---|---|
| Catppuccin Latte | 7.06 | 6.04 | 5.17 | 3.49 | 3.48 | 4.34 | 3.71 |
| Catppuccin Mocha | 11.34 | 9.62 | 6.31 | 3.36 | 12.95 | 8.69 | 7.37 |
| Dracula | 13.36 | 11.06 | 8.59 | 3.03 | 8.36 | 10.29 | 8.52 |
| Gruvbox Dark | 10.75 | 8.45 | 4.75 | 3.03 | 5.84 | 5.48 | 4.31 |
| Gruvbox Light | 10.22 | 8.45 | 5.32 | 3.24 | 5.40 | 5.82 | 4.81 |
| Kanagawa | 11.26 | 8.16 | 8.93 | 3.33 | 7.94 | 7.23 | 5.24 |
| Nord | 9.25 | 7.45 | 6.39 | 2.43 | 8.00 | 6.24 | 5.03 |
| One Dark | 6.57 | 6.03 | 4.58 | 2.70 | 4.33 | 5.92 | 5.44 |
| One Light | 10.86 | 9.96 | 9.01 | 5.01 | 3.96 | 4.00 | 3.67 |
| Rosé Pine | 13.39 | 11.51 | 7.93 | 3.42 | 10.77 | 10.37 | 8.91 |
| Rosé Pine Dawn | 8.69 | 7.92 | 6.86 | 4.02 | 3.84 | 5.59 | 5.09 |
| Solarized Dark | 4.75 | 4.11 | 3.22 | 2.79 | 4.68 | 4.08 | 3.53 |
| Solarized Light | 4.13 | 3.64 | 2.98 | 2.48 | 4.27 | 3.41 | 3.00 |
| Tokyo Night | 8.10 | 7.64 | 6.27 | 2.50 | 8.55 | 9.96 | 9.41 |

Solarized's soft contrast is its design and is kept. Catppuccin Latte's and One Light's accents
(4.34 and 4.00) are the best blues their palettes have.

**The catalog build:**
- `mix geex.catalog` took 34 s and wrote 31 assets (1.4 MB), all under `.../download/v0.2.0/`.
- The 16 grammar assets are named exactly as in v0.1.0 (same bytes).
- A second full build gave the identical sha256 for every asset.

**Live** (the dev build in tmux, 120 × 32, scratch XDG directories). All 15 themes and Elixir,
JSON and Markdown were installed from `_build/catalog/dist` through `GEEX_CATALOG_URL`. For each
of the 14, a script:
- opened `sample.ex` (lib/geex/edits.ex), `sample.json` (catalog.json) and `sample.md` (an ADR)
  as tabs;
- typed and saved (an edits row);
- dragged a mouse selection;
- focused the edits pane, showed each tab, and opened Alt+Y.

`check_shots.py` parsed the SGR colours actually drawn and checked, per theme:
- the editor background, the keyword and function colours, and the moduledoc;
- the selection background, the scroll-bar thumb in `cursor`, the handle in
  `active_line_number`, and the line numbers;
- the tree's open file in `accent`, and the current one in `accent` bold;
- the focused edits entry in `accent` on `active_line_bg`;
- JSON's string colour, Markdown's heading colour, and Alt+Y's installed rows in `accent`.

All 14 passed every check. With Nord's JSON checked against Dracula's screens, every check
failed, so the checks discriminate. No run logged an error.

**1106 tests + 79 doctests**, green twice.

**Not checked:**
- a human eye on each theme (the checks are numeric);
- the themes in a 256- or 16-colour terminal (geex draws truecolor);
- installing from the real v0.2.0 release, which doesn't exist yet.

### 2026-10-18 — the v0.1.0 → v0.2.0 upgrade path, in the binary (ADR-0040)

**The build first:** the first prod build after `1d24eaa` stopped at the release's closure
check (ADR-0036 §5). `Mix.Tasks.Geex.Catalog` now calls `Mix.Project` (for `catalog_release`),
which no release carries. It is a mix task's call, unreachable at runtime, so `Mix.Project`
joins the expected list beside `Mix` and `Mix.Task`. The next build passed.

**The check** was the coordinator session's list. I used the binary `0.2.0+1d24eaaa.…dirty`
with a scratch `GEEX_INSTALL_DIR` and XDG directories. The data directory held copies of the
maintainer's real v0.1.0 installs: Elixir, JSON, and Birds of Paradise `038a23106e99…`.
- `install --list`: Elixir and JSON are `installed` (their bytes are unchanged), Birds of
  Paradise shows `update`, and the new themes show `available`. No network is used: the list
  is embedded.
- The TUI with the old Birds of Paradise in use drew it (background `#372725`).
  `GEEX_CATALOG_URL` pointed at a directory that doesn't exist, so any fetch would have failed
  loudly. The log had no install or catalog line, and `installed.json` was unchanged: nothing
  downloads by itself.
- `install birds-of-paradise` from `_build/catalog/dist` replaced it in place:
  - one directory, no leftovers, `installed.json` with sha256 `200e35e52d56…`;
  - the list now says `installed`;
  - Alt+Y draws its row in the new accent, `38;2;134;180;187`.

**1106 tests + 79 doctests**; `deploy_test.exs` green on the new expected list.

### 2026-10-18 — a new version's first run deletes older unpacks (found at deploy, guarded)

**Found:** the first `mix geex.deploy` of 0.2.0 stopped. Its `--version` check got
"[l] Uninstalled older version (v0.1.0+573091e7.89a87236)" and "(v0.1.0+c1a9cb7e…)" before
`geex 0.2.0+db1e67f2.89a87236`.

**The verified cause,** in Burrito 1.5's `src/wrapper.zig` and `maintenance.zig`:
- every run calls `do_clean_old_versions`, which deletes each `geex_erts-*` whose version is
  semver-older than its own, whatever is running from it;
- within 0.1.0 every build compared equal (semver ignores `+<sha>`), so this never happened.

No geex was running then (checked from `/proc`). An open one would have crashed, as BUG-4's
did.

**Fixed in `mix geex.deploy`:**
- before the new binary first runs, it lists the unpacks of older versions that a running
  process uses (`older_in_use/3`, doctested) and refuses, naming them;
- `check/1` finds the `geex …` line among Burrito's.

**Checked live:**
- with the installed 0.1.0 geex running in tmux, `mix geex.deploy --no-build` refused:
  "…a running geex uses geex_erts-16.1_0.1.0+573091e7.89a87236 (pid 591045, 591051); quit it
  first";
- the 0.1.0 unpack stayed, and that geex kept running.

**Not covered** (ADR-0036's amendment): starting the new `geex` later while an older one is
open. Restart open editors after a version change.

**1106 tests + 80 doctests**, green twice.

**Deployed** as `0.2.0+e4582ae8.89a87236`, after the coordinator session had created the v0.2.0
release (31 assets, each downloaded back and its sha256 checked). No geex was running. Its first
run removed the 0.1.0 unpack, as above; `geex.prev` unpacks again if it is ever run.

**Over the real network** (tmux, scratch `GEEX_INSTALL_DIR` and XDG directories, nothing
installed):
- Alt+Y, then Themes, listed the 15 catalog themes as `available`.
- Enter on Catppuccin Latte downloaded it from v0.2.0: sha256 `3965053aae66…`, as the catalog
  pins.
- It was installed, chosen (`✓ in use`) and kept in `settings.json`.
- The editor then drew Latte's background `#EFF1F5` and its active line `#DCE0E8`.
- The log shows the install and no error.

**Also checked:** `--version`, `--frob` exits 2, `Ctrl-X` gives the shell back, the discovery
file is removed, and the log has no `terminating` or `undef` lines.

### 2026-10-18 — Enter on a theme with an update didn't update it (found by the maintainer, fixed)

**Found:** Alt+Y → Themes, Enter on Birds of Paradise ("update available") said "theme
birds-of-paradise kept". The maintainer's `installed.json` still held `038a23106e99…`, and the
log had no install after the 0.2.0 deploy.

**Cause,** as the coordinator session read it:
- `Settings.act/2` mapped every Themes row to `{:choose_theme, name}`;
- the loop installs on that only when the theme isn't installed at all.

Languages maps "update available" to `{:install, …}`. My v0.2.0 upgrade check used
`geex install` from the shell, not the view.

**Fix:**
- an "update available" Themes row is `{:update_theme, name}`;
- the loop installs it off the loop, then chooses it again from the new files and says
  "updated Birds of Paradise".
- `mix geex.catalog`'s theme packing is public now (`theme_zip/1`), so a test can rebuild
  exactly what the catalog pins.

**Automated:** a new `settings_test.exs` test.
- Setup: Birds of Paradise as a catalog install of an old package, and the catalog's own
  package rebuilt by `theme_zip/1`, which matches the catalog's sha256 and is served through
  `GEEX_CATALOG_URL`.
- Enter on the row starts the install. When it is done, `installed.json` holds the new hash,
  the notice says "updated Birds of Paradise", the row is "installed" and in use, and the
  accent is `#86B4BB`, drawn on the row.
- With the old `settings.ex` and `loop.ex` the test fails at the install.

**Live,** the dev build in tmux with scratch XDG directories and a copy of the maintainer's
Birds of Paradise (`038a23106e99…`) in use:
- the row read "update available";
- Enter downloaded the update from the real v0.2.0 release: `installed.json` went to
  `200e35e52d56…` and the row to "installed";
- the log shows the install.

**1107 tests + 80 doctests**, green twice.

**Deployed** as `0.2.0+af7a4c59.89a87236`. The geex running from `0.2.0+e4582ae8` kept its
unpack: the version is the same, so Burrito deletes nothing, and the deploy keeps unpacks in
use.

**Checked in the installed binary** (tmux, scratch XDG directories, a copy of the maintainer's
`038a23106e99…` Birds of Paradise in use):
- Enter on "update available" made the row "installed", drawn in `38;2;134;180;187`;
- the notice read "updated Birds of Paradise", and `installed.json` holds `200e35e52d56…`;
- `Ctrl-X` gave the shell back, and the log was clean.

The maintainer's own Birds of Paradise updates the same way, with Alt+Y, then Themes, then
Enter on it.

### 2026-10-18 — a Burrito fork: real embedded mode, and cleanup that spares a running unpack (ADR-0036 §6)

**What changed:**
- The fork `LoganBresnahan/burrito`, branch `geex`, is `e008df9`: one commit on v1.5.0
  (`ec6c8cc`), described in its `FORK.md`. geex's `mix.exs` takes Burrito from it, by sha.
- geex logs its code-loading mode at boot.
- `trim_release/1` also emulates the boot (`boot_problems/2`).
- The `older_in_use` deploy guard is removed.

**Embedded mode,** checked in a fork build:
- `geex.log` reads "geex: 0.2.0+…, loading code in embedded mode";
- `/proc/<pid>/cmdline` has `-noshell -mode embedded -setcookie …`, with `-mode` and `embedded`
  separate;
- the boot script preloads 1,068 modules.

**The cost** (`measure.sh`, a scratch `GEEX_INSTALL_DIR`, the same code with Hex Burrito against
the fork):

| | Interactive | Embedded |
|---|---|---|
| first run (unpack and `--version`) | 801 ms | 967 ms |
| warm `--version`, median of 7 | 229 ms | 422 ms |
| warm launch to the first frame, median of 5 | 356 ms | 480 ms |

**The lock:** the running `beam.smp` holds `<unpack>/.burrito-in-use` as fd 4, and
`/proc/locks` shows a `FLOCK ADVISORY READ` held by the beam's pid.

**Across versions,** with fork builds of 0.2.0 and a fake 0.2.1 (the version bumped and built
alongside), sharing one install directory:
- With 0.2.0 open in tmux, `0.2.1 --version` ran and both unpacks stayed.
- The open 0.2.0 geex then saved a file, and Alt+Y installed Markdown over the network, which
  spawned `inet_gethost` from its unpack.
- After 0.2.0 quit, the next `0.2.1 --version` printed "Uninstalled older version
  (v0.2.0+…)", and the unpack was gone.
- With a pre-fork 0.2.0 build running (no lock file), 0.2.1 kept its unpack, seen in `/proc`,
  and removed it once that geex had quit.

**The unpack deleted by hand under a running embedded geex** (`rm -rf`):
- saving, Alt+Y, Alt+O and a split still worked;
- the first network install killed the VM: "Can not execute …/erts-16.1/bin/inet_gethost :
  enoent", a crash dump, exit 1, the terminal not restored. ERTS treats a port program that
  won't start as fatal, and `inet_gethost` starts on the first DNS lookup;
- `erl_child_setup` starts at boot, so `git` and `inotifywait` were unaffected.

**Automated:** `deploy_test.exs`:
- `boot_problems/2` on a fake script finds a missing path and a missing module, and on a good
  one finds none;
- the built release's script has no problems.

Patch B, in Zig, is checked live only.

**Deployed** as `0.2.0+08883564.89a87236`, built with the fork by its git sha. The lock changes
only Burrito's entry: hpax and mint stay at 1.0.3 and 1.10.2.

**Checked in the installed binary** (tmux, scratch state, `geex .`):
- the log reads "loading code in embedded mode";
- `beam.smp` holds `.burrito-in-use` (fd 3), as `/proc/locks` shows.
- **The coordinator's question:** do port programs inherit the lock? No. `erl_child_setup`
  (the beam's child) and the `inotifywait`s it starts have no descriptor for it, so a port
  program that outlives the VM can't keep an old unpack alive.
- After `Ctrl-X` the shell came back, the lock was gone from `/proc/locks`, and the log had no
  `terminating` or `undef` lines.

### 2026-10-18 — two test suites at once shared temp files (the unexplained failure, found and fixed)

**Found** by the coordinator session: its full suite, run from an export of `d61f9cf`, failed
`TreeTest "outside a repository: a walk that skips dot-directories"` once, then passed three
times. This is very likely the "1 failure" behind `4cd2fd3` too. Both sessions were running
suites then.

**The cause** has two parts.
- **Temp names that repeat across VMs:** 28 tests named their temp directories or files
  `"…_#{System.unique_integer([:positive])}"`, and so did `Geex.Edit.GitMerge`'s private merge
  directory. A unique integer is unique only within one VM: a second suite, from another
  checkout and in the same `/tmp`, makes the same names, and each sees, or deletes, the other's
  files.
- **A shared data directory:** under test, `data_dir` and `settings_path` were
  `/tmp/geex-test-data-<user>` and `…-settings-<user>.json`. These were the same for every suite,
  and `test_helper.exs` `rm_rf`s the data directory and reinstalls the fixtures at each suite's
  start, so one suite's start wiped the other's installed grammars and theme mid-run.

**Proof, before the fix:** two copies of HEAD (`d61f9cf`) ran their full suites concurrently,
three rounds. Round one had 4 failures in one and 1 in the other:
- three theme tests ("names/0 starts with the built-in one", "named/1 loads an installed
  theme", two in `Loop.ThemeTest`): Birds of Paradise was gone from the shared data directory;
- "two writers at once: every line lands whole" found 95 rows, not 600: the other suite was
  writing to the same temp directory.

**The fix:**
- `Geex.Fixtures.uniq/0` is the OS pid plus a unique integer, and every temp name in the tests
  uses it.
- `GitMerge`'s directory adds the OS pid too. That is a product fix: two geex merging at the same
  moment shared it the same way.
- `config/config.exs` names the test data directory and settings file for the run's OS pid.
- `test_helper.exs` removes both when the suite ends.
- Process names (atoms) stay as they were, since they are per-VM.

**Proof, after:** this tree and a copy of it ran their full suites concurrently, four rounds.
All 8 runs were green, and no `geex-test-data-*` directory was left behind.

**1109 tests + 79 doctests**, green.

**Deployed** as `0.2.0+f34b407c.89a87236`, for the `GitMerge` fix. Two geex were running from
`0.2.0+08883564`, and the deploy kept that unpack, since it was in use. In tmux with scratch
state, the log read "loading code in embedded mode", typing and `Ctrl-O` saved, `Ctrl-X` gave
the shell back, and the log was clean.

### 2026-10-18 — Burrito fork `4407714` in geex: the wrapper's output on stderr, `maintenance purge`

**Deployed** as `0.2.0+429ff9dd.89a87236`. `mix.exs` pins the fork at `4407714`, and in the lock
only Burrito's entry changed.

**Checked in the installed binary:**
- with `GEEX_INSTALL_DIR` set to a scratch directory, `geex --version 2>/dev/null` printed only
  `geex 0.2.0+429ff9dd.89a87236`;
- `geex maintenance purge` there printed "removed geex_erts-16.1_0.2.0+429ff9dd…" and "1
  removed, 0 kept" (its own unpack, idle). Burrito takes `maintenance` before geex's CLI does;
- purge runs before anything is unpacked: for a version not unpacked yet it removes nothing of
  its own (the coordinator session's question). Before this commit, a scratch base with no
  unpacks printed "0 removed, 0 kept".

The fork's own checks before its commit are in `FORK.md`: purge over four unpacks removed two
and kept two running ones, each with its reason.

**A correction to the entry above.** Its "two geex were running from `0.2.0+08883564`" came from
a `pgrep` pattern that also matched pharos-mcp's processes. No geex was running. The deploy kept
that unpack because it was `geex.prev`'s, not because it was in use. This time `/proc/<pid>/exe`
was read for every `beam.smp`: the only ones running were pharos-mcp's.

**1109 tests + 79 doctests**, green twice.

### 2026-10-19 — Burrito out: the launcher, the package, install.sh, the runtime build (ADR-0041)

**What changed:**
- `mix release` now runs `trim_release/1` and then `package/1` instead of Burrito's wrap.
- The package is `_build/package/geex-<version>-<os>-<arch>.tar.gz` plus `SHA256SUMS`, and
  `bin/geex` is geex's own POSIX launcher.
- `install.sh` installs a release or a local build. `mix geex.deploy` runs it from
  `_build/package`.
- `Geex.CLI.standalone?/0` reads `-geex standalone true` (no `__BURRITO`).
- `geex highlight FILE` is new.
- The native-library check runs in the release step.
- `rel/build-runtime.sh` builds OTP 28.1.1 with static OpenSSL 3.5.9 and static ncurses 6.5.
- Burrito is gone from `mix.exs` and the lock.

**The runtime, built here** (`rel/build-runtime.sh` into scratch; 2 min on 8 cores):

| | Before | After |
|---|---|---|
| `beam.smp` | `libtinfo` `libz` `libstdc++` `libgcc_s` `libm` `libc` | `libm`, `libc` and the loader only |
| `crypto.so` | `libcrypto.so.3` | `libc` only |

- The first try linked the system's `libtinfo.so`: OTP's configure tries `-ltinfo` first, and
  the ncurses build made only `libncursesw.a`. It is now built `--with-termlib --disable-widec`.
- An earlier try failed installing ncurses's terminfo data into `/usr/share`. Only the
  libraries and headers are installed now.

**terminfo with the static ncurses.** These runs used the release built with this runtime, under
tmux, in a user and mount namespace (`unshare -rm`) with an empty directory bind-mounted over
`/usr/share/terminfo`:
- `TERM` set to `xterm-256color`, `tmux-256color` or `linux` drew the file. Those come from the
  compiled-in fallbacks.
- `rxvt-unicode-256color`, which has no fallback, exited 1, as any geex does without a terminfo
  entry.
- With the database present, `rxvt-unicode-256color` drew.
- The compiled-in search path is `/etc/terminfo:/lib/terminfo:/usr/share/terminfo:/usr/lib/terminfo`.
  This machine has no separate `/lib/terminfo` (`/lib` is `/usr/lib`), so the Debian-only
  location wasn't exercised on its own.

**The package and install.sh, live,** in scratch `HOME`/`XDG_*` directories:
- The build with asdf's OTP printed the native note: libtinfo, libz, libstdc++ and libcrypto,
  and glibc 2.38.
- The build with the new runtime printed only glibc 2.38, since this machine is Ubuntu 24.04;
  CI builds on 22.04.
- Packed sizes: 13.8 MB (asdf) and 16.3 MB (static).
- The first install failed closed: the launcher lacked `RELEASE_SYS_CONFIG`, and the new
  `--version` crashed in Elixir's config provider. install.sh refused to switch the link.
- Fixed, the install unpacked into `versions/<version>` (40 MB) and linked `~/.local/bin/geex`.
- `geex --version` printed the version; `geex --frob` exited 2.
- In tmux:
  - `geex notes.txt` (holding `IO.puts("x")`) opened the file without evaluating it;
  - typing worked;
  - `Ctrl-X` exited 0;
  - the attestation file existed while geex ran and was gone after;
  - the log read "loading code in embedded mode", with no `terminating` lines.

**Launch time** (`measure.sh` in scratch, a copy of the installed Burrito binary against the
asdf-built package of the same commit, both in scratch homes, two rounds each):

| | Burrito `0.2.0+429ff9dd` | launcher |
|---|---|---|
| warm `--version`, median of 7 | 436, 486 ms | 471, 466 ms |
| launch to the first frame, median of 5 | 532, 555 ms | 525, 521 ms |

**Tests:**
- `install_sh_test.exs` runs install.sh with `sh` (dash) over fake packages. It covers:
  - install, link and idempotence;
  - keeping the current and previous versions, and pruning the rest;
  - a version named on a running process's command line is kept, then pruned once free;
  - a hash mismatch, and a missing `SHA256SUMS` line, unpack nothing;
  - `--force`, `--rollback` both ways, a foreign link left alone, and `--uninstall`.
- `deploy_test.exs`:
  - the native check on a copied `ls` and an empty release;
  - the target name;
  - the built package's launcher.
  - The `/proc` pruning tests went with the code.
- `cli_test.exs`: `highlight/1` colours JSON with the fixture grammar, and its three failures.

**1123 tests + 86 doctests**, green twice.

**Not tested:**
- macOS: no Mac build yet. CI's macos-14 runner is the first one.
- linux-arm64.
- A real release download (there is none yet).
- shellcheck: it isn't installed here; CI will run it.

### 2026-10-19 — CI and the release dry run, three targets; geex 0.3.0 ready to tag (ADR-0041)

**What landed after `b43cc32`,** on the branch `ci/geex-e1` (the coordinator session pushed it;
GitHub Actions was degraded for the first hour):
- `ci.yml`, `release.yml`, `smoke.yml`, the `setup` action, and `rel/smoke.sh`.
- install.sh:
  - a signal now exits;
  - `--uninstall` checks for a running geex first;
  - shellcheck is clean;
  - every message spells a directory one way.
- A one-line message instead of a stack trace when geex can't drive the terminal.
- `geex.log` and the VM's crash dump moved to the 0700 state directory. They used to be
  `<tmp>/geex.log` and the working directory.
- The version is 0.3.0.

**CI round 1 (`93489e1`).**
- linux-x64 and linux-arm64 built and passed their smoke tests on the first run.
- Three failures:
  - darwin-arm64's native check flagged the NIF's own install name (`otool -D` prints it
    unindented; fixed by `otool_id/1`). Every Mach-O's signature verified, the stripped and
    re-signed erts included.
  - `WatcherTest` returned `{:skip, …}` from a setup. Now `:inotify` tests are excluded without
    `inotifywait`, and CI installs inotify-tools.
  - `SettingsTest` rebuilt the Birds package and expected the catalog's sha256. Deflate depends
    on the VM's zlib: CI's runtime uses OTP's own copy. The test now reads the published package
    from `test/fixtures/catalog/`.

**CI round 2 (`42d62a1`), all green:**
- `ci`: 1124 tests + 90 doctests, 0 failures on ubuntu-22.04 with the built runtime, the
  inotify tests included. shellcheck passed.
- `release` (dry run, `GEEX_RELEASE=1`), each target:
  - built `geex-0.3.0-<target>.tar.gz`;
  - passed the native check (Linux: libc family plus `libgcc_s`, glibc ≤ 2.35; macOS: OS
    libraries only, signatures valid);
  - passed `rel/smoke.sh` on its own runner: `--version` is `geex 0.3.0`, `--frob` exits 2,
    `geex install json` from the real catalog, `geex highlight` colours, and `--uninstall`.
  - On Linux, also the tmux open and `Ctrl-X`, with exit 0 and a clean log.
  - Packed sizes: 16.3 MB (linux-x64), 14.0 MB (darwin-arm64).
- The second run restored the runtime and cargo caches.

**Round 3 (`d8f3765`, then `5640bb1`).**
- `d8f3765` installed tmux on the macOS runners. Its `ci` run failed: it had restored the
  `_build` that round 2 cached, so Mix took tree_sitter_wasm as compiled. The NIF's `.so` lives
  in tree_sitter_wasm's gitignored `priv/`, so it was missing from the fresh checkout and never
  loaded, and every highlighting test failed.
- `5640bb1` caches `deps/` only. With it everything was green, judged per job (the run-level
  status was unreliable during GitHub's incident):
  - `ci`: 1124 tests + 90 doctests, 0 failures, with the NIF built fresh.
  - `release`: all three builds and smoke tests passed. On darwin-arm64 (macos-14, the OS's
    ncurses) that now includes the terminal check: geex opened the file in tmux and quit on
    `Ctrl-X` with 0, and the log was clean.

**On the maintainer's M1** (macOS 26.7.1, arm64, with no Erlang and no tmux on the PATH), the
coordinator session installed the darwin-arm64 artifact from that dry run, from `file://` into a
scratch `HOME`, with install.sh:
- `rel/smoke.sh` passed: `geex 0.3.0`, `--frob` 2, `geex install json` over TLS against the macOS
  trust store, `geex highlight` colour, uninstall;
- 4.4 s for the whole run;
- the only note was the `/private/var` vs `/var` spelling, now fixed.

**Not tested here:**
- The post-release smoke from the public URL. It runs after the tag.
- darwin-x64, which isn't built.
- The TUI on a real Mac by hand: the M1 has no tmux. macos-14 in CI is the TUI check on macOS.

### 2026-10-19 — bandit 1.13.1, hpax 1.1.0, thousand_island 1.6.0 (advisories)

**Why.** CI's `mix deps.get` (the current Hex) flagged two locked packages as vulnerable:
- **bandit 1.11.1:** EEF-CVE-2026-74836 and -105659 (HIGH, HTTP/2 DoS), -65623 (HIGH),
  -105660 (an HTTP/1 absolute-form request-target sets `conn.host`/`port`) and -75484 (HTTP/2
  header values with CR, LF or NUL passed unvalidated).
- **hpax 1.0.3:** EEF-CVE-2026-58226 (HIGH, unbounded HPACK integer decoding).

The new lock lines came from `mix deps.update bandit hpax thousand_island` in a scratch copy and
were applied by hand. `mix deps.get` left the lock as it was. Nothing else moved.

**-105660 against geex.** Neither listener reads `conn.host`:
- the MCP router checks the `Origin` header, parsed by host;
- `/attest` refuses any `Origin` and needs the bearer token;
- both bind 127.0.0.1.

**Live** (`mix geex.serve`, scratch `XDG_STATE_HOME` and `XDG_RUNTIME_DIR`):
- MCP `initialize` → 200, serverInfo geex 0.3.0. `tools/list` returned 13 tools.
- `Origin: http://localhost.evil.com` → 403.
- An absolute-form request-target `POST http://localhost.evil.com:80/mcp` with that Origin
  → 403.
- `/attest` with the discovery file's token → 200 `{"status":"not_open"}`; without it → 401
  (also in absolute form, with `Host: evil.example`); with an `Origin` → 403.
- On exit the discovery file was gone, and the log had no errors.

**1124 tests + 90 doctests**, green twice.

### 2026-10-19 — geex 0.3.0 published; the post-release smoke is green on six runners

The coordinator session fast-forwarded main to `0761713` and pushed the annotated tag `v0.3.0`.

**release run 39289557694**, judged per job:
- The darwin-arm64, linux-arm64 and linux-x64 builds each rebuilt with `GEEX_RELEASE=1` and
  passed their smoke tests.
- `publish` made a normal release (not a pre-release, not a draft). It has
  `geex-0.3.0-darwin-arm64.tar.gz` (14.0 MB), `geex-0.3.0-linux-arm64.tar.gz` (16.2 MB),
  `geex-0.3.0-linux-x64.tar.gz` (16.3 MB), `install.sh` and `SHA256SUMS`.
- `releases/latest` resolves to `v0.3.0`, through the API and through the redirect install.sh
  follows.

**The post-release smoke** (`smoke.yml`, called by the release) ran on six fresh runners:
ubuntu-22.04, ubuntu-24.04, ubuntu-22.04-arm, ubuntu-24.04-arm, macos-14 and macos-15. Each one
did `curl …/releases/download/v0.3.0/install.sh | sh -s -- --version 0.3.0` from the public URL,
then ran `rel/smoke.sh`, and all six passed:
- `geex 0.3.0`, and `--frob` exits 2;
- `geex install json` from the catalog;
- `geex highlight` colours;
- the tmux open and `Ctrl-X` quit with 0 (macOS included);
- uninstall.

**Not tested:**
- The bare one-liner (`…/releases/latest/download/install.sh | sh`, no `--version`) on a runner.
  The smoke pins the version; only the redirect it relies on was checked above.
- darwin-x64.

**Later the same day:** the coordinator session ran the bare one-liner, with no `--version`, on
the maintainer's M1, into a throwaway `HOME`.
- It resolved and installed 0.3.0, and `geex --version` printed `geex 0.3.0`.
- Run again, it said "geex 0.3.0 is already installed (--force installs it again)".

That covers the unpinned path above on a real Mac. `install.sh --uninstall`'s "kept" lines now
spell the settings and state directories physically too (macOS's `/private/var`), as the rest
of the script does.

### 2026-10-19 — darwin-x64 joins the release; NIFs signed on macOS (ADR-0041 §1, §5)

**What changed:**
- `96fd4de`: on macOS, `trim_release/1` signs every NIF's `.so` ad hoc. pharos-mcp's
  macos-15-intel run found `crypto.so` unsigned: the x86_64 linker doesn't sign.
- `42e1baa`: darwin-x64 on macos-15-intel joins `release.yml` and `smoke.yml`.

**Release dry run 39298580711** (dispatched on main at `42e1baa`; publish and smoke stay gated
on tags), judged per job:
- all four builds green;
- darwin-x64 passed the native check (every Mach-O's signature valid) and `rel/smoke.sh` in full:
  `geex 0.3.0`, `--frob` 2, `geex install json`, `geex highlight`, the tmux open and `Ctrl-X`,
  uninstall;
- darwin-arm64, with its NIFs now re-signed, passed the same, as did both Linux targets.

**Not tested:** an Intel Mac in hand, or a published darwin-x64 asset (0.3.0 has none; the next
tag carries it).

### 2026-10-19 — 0.3.1: the release that adds darwin-x64 (ADR-0041 §5)

**What changed:**
- `@version` is now 0.3.1. The maintainer asked for a release so that Intel Macs have a build;
  the coordinator session relayed the request.
- 0.3.1's code is 0.3.0's plus `96fd4de` (NIFs signed ad hoc on macOS) and `42e1baa` (darwin-x64
  in `release.yml` and `smoke.yml`). Its tag builds and smoke-tests all four targets.
- `install.md`, the README and the roadmap now name 0.3.1 as the first release for Intel Macs.
  They also say "on Windows, use WSL" (the maintainer's decision: no Windows build).

**Verified:**
- `mix compile --warnings-as-errors` is clean.
- `mix test` passed twice (1124 tests + 90 doctests).
- The four-target build was last checked in the dry run 39298580711 (the entry above).

**Not tested yet:** the v0.3.1 tag's own release run and post-release smoke. The coordinator
pushes the tag and runs those.

**Later the same day, the coordinator's report:** release run 39318958315, judged per job.
- All four builds passed, darwin-x64 on macos-15-intel among them.
- Publishing produced a normal release with four tarballs, `install.sh` and `SHA256SUMS`.
- The post-release smoke passed on all 7 runners, macos-15-intel included.

The maintainer's machine went from 0.3.0 to 0.3.1 through the public one-liner, with `previous`
set to 0.3.0, and the M1 says `geex 0.3.1`.

### 2026-10-19 — `geex self`, `install.sh --prune`, the installer in each version (ADR-0041 §4)

**What changed:**
- `286d128` adds `install.sh --prune`.
- `22e42d0` adds:
  - `install.sh` in the tarball;
  - the launcher's `self update|rollback|prune|uninstall`;
  - `Geex.CLI.self_command/1` for the cases the launcher leaves to the VM;
  - the smoke test's `self` checks.
- This entry's commit is the docs pass. It added the ADR-0041 amendment, then checked README.md
  and `install.md` against the code and the published 0.3.1 assets. Fixes:
  - RHEL 9 was listed, but its glibc is 2.34, below the floor. The list now names RHEL 10, and
    Fedora 36 for Fedora.
  - The paths table gained the cache and the crash dump.
  - The from-source version had a stale literal; it is now the version's format.
  - `self` and `--prune` are documented.
  - The README gained a short "Using it" section; its commands and keys were checked against
    `Geex.CLI`'s usage and `Loop.Settings`.

**Verified:**
- `install_sh_test.exs` gained 2 tests: `--prune` keeps a version a running process names and
  removes it once that process is gone; with nothing installed, it removes nothing.
- `launcher_test.exs` (new, 5 tests) renders the launcher in a stub layout:
  - rollback, prune and uninstall reach the bundled installer with `GEEX_INSTALL_DIR` and the
    link's `GEEX_BIN_DIR`, and with no `versions/` on its command line;
  - a user's `GEEX_BIN_DIR` wins;
  - `update` runs the downloaded installer and removes the temp file, and a failed download
    exits 1;
  - anything else, or a release outside `versions/`, reaches the VM.
- The deploy test checks the tarball's `install.sh` against the checkout's.
- The real local package (0.3.1+286d128b…dirty), in a sandbox `HOME` from `file://`:
  - `self prune` keeps current;
  - `self rollback` with nothing to roll back to exits 1;
  - `self update --version` through `file://` says "already installed";
  - `self frob` exits 2 with the usage;
  - `self uninstall` removes the versions and the link;
  - an unpacked release outside `versions/` prints the one-liner and exits 1.
- `rel/smoke.sh` on that package passed in full, including `self prune` keeping a version that a
  running geex (in tmux) uses, then removing it.
- 1131 tests + 93 doctests green twice; compile warnings-clean.

**Not tested:**
- shellcheck: none is installed here; CI runs it.
- macOS (CI's release matrix runs the smoke there).
- `self update` against GitHub (it runs only in the post-release smoke).
- The new smoke run against a version before 0.3.2: `smoke.yml` dispatched for 0.3.1 with this
  `smoke.sh` would fail at `self`.

### 2026-10-19 — 0.3.2: the release with `geex self` (ADR-0041 §4)

`@version` is now 0.3.2, the first release with `geex self` and `install.sh --prune` (the entry
above). 1131 tests + 93 doctests green twice; compile warnings-clean. **Not tested yet:** the
v0.3.2 tag's release run and post-release smoke, which the coordinator pushes and watches. That
smoke is the first to run `geex self update` against GitHub.

**Later the same day, the coordinator's report:**
- Before the tag, CI run 39321846010 and release dry run 39321846238 on `ci/geex-70` (78b0170)
  were green at job level: all four builds, the macOS smokes with `self`, and shellcheck.
- Release run 39322474462, judged per job: four builds, then publish, then the post-release
  smoke on all 7 runners, macos-15-intel included. That smoke is the first `geex self update`
  against GitHub; it found the version installed, as it should.
- The maintainer's machine:
  - The curl one-liner took it from 0.3.1 (which has no `self`) to 0.3.2. It pruned 0.3.0 and
    kept 0.3.1 as the previous version.
  - `geex self prune` printed the kept lines.
  - `geex self update` said "already installed".
  - `versions/0.3.2/install.sh` is present.

### 2026-10-19 — install.sh: "on Windows, run it inside WSL"

`install.sh`'s error on a system other than Linux or macOS now ends "(on Windows, run it inside
WSL)". The maintainer decided geex has no Windows build, and pharos's installer uses the same
words.

This change also exposed a flaw in 22e42d0's package test. It compared the last local build's
bundled `install.sh` byte for byte with the checkout's, so any `install.sh` edit made after a
build failed the suite. It now checks only that the bundled file is geex's installer.

**Verified:**
- 1131 tests + 93 doctests green twice; compile warnings-clean.
- `dash -n` passes; shellcheck runs in CI.

**Not tested:** the message on a Windows shell (MSYS, Git Bash).

### 2026-10-19 — a SIGKILLed geex leaves no watcher; no bosun (ADR-0041 §6's amendment)

**Measured:** before wiring bosun v0.2.0 (the coordinator's task), the leak it would fix was
reproduced on 0.3.1+286d128b…dirty, sandboxed in tmux on a git repo with three watchers up.
- SIGKILL of `beam.smp`: no `inotifywait` was left within 2 s. `file_system`'s `sh -c '… & read
  a; kill -KILL $PID'` wrapper kills it on the port's EOF.
- SIGKILL of one wrapper shell alone: its `inotifywait` was orphaned (reparented), and it
  survived a later SIGKILL of the VM. It was then killed by pid.

The coordinator decided against bosun in geex. The bosun v0.2.0 digests were checked anyway: they
match the coordinator's list, the release's `SHA256SUMS`, and `sha256sum` of the downloads.

**What changed:**
- `rel/smoke.sh` on Linux SIGKILLs geex's VM with its watchers up (the open file's, the installed
  packages', and the tree's in a repo it makes) and fails if any `inotifywait` naming the box
  survives 5 s.
- The smoke's `XDG_RUNTIME_DIR` is now inside the box, so the SIGKILLed geex's attestation
  discovery file doesn't land in the real runtime directory.
- `release.yml` and `smoke.yml` install inotify-tools on Linux, so the check runs in CI.

**Verified:**
- `rel/smoke.sh` on the local package passed in full.
- A scratch copy that plants a detached `inotifywait` in the box before the kill failed with
  "a SIGKILLed geex left inotifywait running", as it should.
- The suite is green twice.

**Not tested:** the new step in CI, which runs at the next release or dispatched run.

**Later the same day, the coordinator's report:** after `c5984d3` was pushed, a release dry run
was dispatched on main (39330516335).
- It was green on all four builds.
- Both Linux build logs show "smoke: ok: a SIGKILLed geex left no file watcher running", so the
  check runs on CI's runners, which now have inotify-tools.
- main's CI run 39330517012 was green, shellcheck of the new `rel/smoke.sh` included.

### 2026-10-19 — stale attestation discovery files are removed (ADR-0032's amendment)

**What changed:**
- `Geex.Attest.Discovery`'s start-up sweep already removed files whose JSON `pid` was gone. It
  now goes by the file's name, and removes only:
  - a `<digits>.json`;
  - that is a regular file (`File.lstat`, so a link stays);
  - owned by this user (`id -u`; with no uid, nothing is removed);
  - whose pid `kill -0` can't signal (the ledger's stale-lock test).

  It logs one line with the count when it removes any.
- `geex-attest.sh`, on skipping a dead pid, also removes that file when it's a plain file of
  ours (not a link) named `<that pid>.json`.

**Verified:**
- `attest_test.exs`:
  - removed: a dead pid's file, with the count logged;
  - kept: a sleeper's file, `<pid>x.json` and `notes.json` (each holding a dead pid), and a
    link named `<dead pid>.json` (its target untouched);
  - geex's own file is written after the sweep;
  - a sweep that removes nothing logs nothing.
- `attest_payload_test.exs`: the payload drops a dead pid's own file, and keeps a link, another
  name and a live pid's file.
- 1133 tests + 93 doctests green twice; compile warnings-clean.

**Live:** the maintainer's `handlers.json` runs this checkout's `geex-attest.sh`, so the
payload change took effect as it was saved. No geex was running here: `$XDG_RUNTIME_DIR/geex`
doesn't exist.

**Not tested:**
- macOS.
- A pid reused by another process of the same user before either sweep runs: that still looks
  live (ADR-0032's amendment names it).

### 2026-10-19 — 0.3.3 (ADR-0041)

`@version` is now 0.3.3. The maintainer asked for this release. Since 0.3.2 it has:
- `cce4010`: install.sh's error on an unsupported system says "on Windows, run it inside WSL".
- `c5984d3`: the smoke check that a SIGKILLed geex leaves no file watcher, and inotify-tools on
  CI's Linux runners.
- `7d94935`: stale attestation discovery files are removed at geex's start and by
  `geex-attest.sh`.

1133 tests + 93 doctests green twice; compile warnings-clean.

**Not tested yet:**
- the v0.3.3 tag's release run and post-release smoke;
- the first real `geex self update`, from 0.3.2 on the maintainer's machine.

**Later the same day, the coordinator's report:**
- Release run 39337142108: four builds, then publish, then the post-release smoke on all 7
  runners, all succeeded. All 11 logs have exactly one "smoke: geex … passed" line and no FAIL,
  macos-15-intel included.
- The first real `geex self update`, on the maintainer's machine from 0.3.2: it downloaded
  geex-0.3.3-linux-x64, installed `versions/0.3.3` and relinked; it removed 0.3.1 and kept
  0.3.2 (previous) and 0.3.3 (current). `geex --version` → `geex 0.3.3`.

### 2026-10-19 — create, delete and rename files from the TUI (ADR-0019's amendment)

The maintainer's ask, relayed by the coordinator session: typed `new`, `mkdir`, `delete`,
`rename`/`mv`, and the tree's `a`, `d` and `r` (ADR-0019's, ADR-0034's and ADR-0037's 2026-10-19
amendments).

**Tests** (1156 + 98 doctests, green twice; compile warnings-clean):
- `verbs_test`: the new verbs parse, paths keep case and spaces, a trailing `/` on `new` makes a
  directory, bare `new`/`mkdir` are unknown.
- `file_ops_test`: `resolve/2` (the root, `..` refused, absolute and `~` allowed); each step
  against a scratch root (exists refused, a missing parent asked about first, a dirty buffer
  named in the question, a non-empty directory refused, rename never overwrites); and the same
  through `Loop.handle_info/2` with each step's answer delivered: typed `new`, `delete` with n
  then y, `mv` keeping buffer, history and cursor, the tree's `a` (a directory), `d` and `r` (a
  directory with a file open under it), and the parents `new` made staying in the tree.
- `session_test`: rename keeps the cursor and undo; a directory rename re-keys the buffers under
  it and nothing else; `make_dir/1` and `remove_dir/1`.

**Live, in tmux** (`mix run`, a scratch git repository, scratch `XDG_*` dirs), with the real
inotify tree watcher:
- Tree `a` on `lib/` showed `geex:new lib/`; `util/` made an empty `lib/util/`, which showed in
  the tree. `a` there and `x.ex` created the file and opened it in a tab; typing and Ctrl-O saved
  it.
- With an unsaved edit, tree `r` asked `rename lib/util/x.ex to:` pre-filled. `y.ex` renamed it:
  the tab read `y.ex [+]`, the cursor stayed at 1:12, the tree showed `y.ex` (the watcher's
  read), and `Alt+Z` undid the last typed character.
- Tree `d` on `lib/util/` (not empty) said "not deleted: lib/util/ isn't empty". `d` on the dirty
  `y.ex` asked "delete lib/util/y.ex? Its unsaved edits go with it. (y/n)"; `n` said "nothing
  done" and kept it; `d` then `y` deleted it and closed its tab. `d` on the now-empty `util/`
  then `y` removed it.
- Typed: `new ../escape.ex` was refused (outside the root; nothing written); `new README.md` said
  it exists; `new deep/er/Z.ex` asked "deep/er/ doesn't exist; create it? (y/n)" and `y` made and
  opened it; `mkdir docs`; `rename deep/Y.ex` moved it; `delete` and `y` deleted it.
- Found live and fixed: the directories `new` made dropped out of the tree once their file was
  deleted (now kept, as `mkdir`'s are; checked again in a second run with `new p/q/r.ex` then
  `delete`). The outside-root notice named the whole root and was cut off; it now says "outside
  the project root".
- Both runs quit cleanly with Ctrl-X; the log had no errors, and the discovery file was gone.

**Not tested:**
- a directory rename with an unsaved buffer under it, live (tested in `file_ops_test` and
  `session_test` only);
- the tree without inotify-tools, where it shows an operation's result on the next `Alt+T`/`Alt+O`;
- the installed release (this is `mix run`); it goes out with the next release.

### 2026-10-19 — `open PATH` is from the project root, as the finder (ADR-0037's amendment)

The maintainer's answer to the question the entry above left open, relayed by the coordinator
session. `open PATH` now resolves a relative path from the project root (through
`FileOps.resolve/2`, as the file operations do); one that leaves the root is refused, and
absolute and `~` paths go anywhere. The finder was already rooted, so its code didn't change.

**Tests** (1158 + 98 doctests, green twice; compile warnings-clean): `file_ops_test` gains two
loop tests, both from `lib/a.ex` with a `README.md` at the root and another in `lib/`. One checks
that `open README.md` opens the root's, `open ../README.md` is refused, and an absolute path opens
lib's. The other checks that `Alt+O` lists `README.md` and `lib/a.ex` from the root and Enter
on "readme" opens the root's.

**Live, in tmux** (`mix run` on `lib/a.ex` in the scratch repository, `README.md` at the root and
in `lib/`):
- `Alt+O` listed `README.md` and `README.md  lib` (name, then directory); Enter on the top match
  opened the root's.
- From `a.ex`, `open lib/README.md` opened lib's; `open ../x` was refused with the
  outside-the-root notice.
- It quit cleanly; the log had no errors.

### 2026-10-19 — shell commands from the minibuffer (ADR-0042)

The maintainer's ask, relayed by the coordinator session: `!cmd`, the output pane, `!!`, `|cmd`
and the minibuffer's history.

**Measured first:** a port program's process is already a session and group leader
(`erl_child_setup` calls `setsid()`): a `sh` port started `sleep` twice, `ps` showed all three in
the shell's group, and `kill -TERM -- -<pid>` ended them all (exit 143, nothing left). dash's
`set -m` was not an option: without a tty it turns job control off.

**Tests** (1179 + 106 doctests at the first full run, before the flood work below; green twice;
compile warnings-clean):
- `shell_test`, against real `sh`:
  - output with its exit status, in the directory given;
  - `TERM`/`PAGER`/`GIT_PAGER`, with stdin empty and not a tty;
  - `stop/1` ending a grandchild `sleep`, checked in `ps` before and after;
  - an alternate-screen switch split across two writes;
  - `|` keeping stdout and stderr apart, and a failing `|` leaving no temporary files.
- `Geex.Shell.Text` doctests: cleaning, the alternate screen, `path:line[:col]` (a URL's port isn't
  one), the full-screen check.
- `loop/shell_test`, through `Loop.handle_info/2` with the runner's answers delivered:
  - `!` output and exit, and Enter on `lib/a.ex:3:2` opening it at 3:2;
  - `!` in the pane, `q`, `!!`;
  - Ctrl-G, and a second command refused while one runs;
  - the alternate-screen stop, and `!vim` not started;
  - `|sort` as one `:human` edit that one undo takes back;
  - the trailing newline rule, a failure leaving the text and showing stderr, and nothing
    replaced when the text changed meanwhile;
  - the output pane's following and line cap;
  - Up and Down walking the history back to the draft, and the history file's mode and a corrupt
    file.

**Live, in tmux** (`mix run`, the scratch repository, scratch `XDG_*` dirs):
- `!echo start; git status --short; echo "lib/a.ex:3:2: look here"` showed its lines under
  "exit 0 · 0.0s". Enter on the last line opened `lib/a.ex` at 3:2.
- `!echo working; sleep 60` counted "running 3s" with "Ctrl-G stops" in the title. Ctrl-G made
  it "exit 143 · 3.5s", and no `sleep 60` was left.
- **`!vi list.txt` found a gap,** now closed: under `TERM=dumb`, vim printed "Output is not to a
  terminal", drew a dumb frame and waited (running 9s) without ever switching screens. Ctrl-G
  stopped it. Since then a known full-screen program isn't started: after a restart, `!vim
  list.txt` said "this needs a real terminal: run it in a terminal split", and no vim ran.
- `!date +%N`, then `!` in the pane, printed a new value; `q` gave the band back to the edits
  pane.
- `Alt+B` and `|sort` turned `c b a` into `a b c` ("replaced the selection"); one `Alt+Z` put it
  back.
- `|sort --bogus` showed sort's two stderr lines under "| sort --bogus · exit 2". The text was
  unchanged.
- Up in the command line gave `|sort --bogus`, then `|sort`. `history.json` was `0600` with the
  six commands, and after a restart Up gave `|sort --bogus` again.
- Both runs quit cleanly; the log had no errors or warnings.

**A flood, found live and fixed.** `!seq 1 5000000` froze the editor: the title stayed at
"running 0s" and a typed key didn't land until the command ended. The loop was splitting and
cleaning every chunk. Now the runner does that and sends batches (ADR-0042 §1).
- `yes` under the full suite's load then showed the runner itself falling behind: up to 9,943
  chunks waiting (about 650 MB). Passing over waiting chunks, and a stop at 2,048, bound it.
- That first version lost the output's end, since a passed-over chunk could be the last; the
  newest chunk is now always split. `shell_test` pins it, with every chunk treated as behind.
- On an idle machine `!seq 1 20000000` still hit the cap. The runner's cleaning cost 18.7 ms
  per 5,000 lines, against 0.5 ms with the control-byte check compiled once. With the
  plain-line fast path, the peak queue went from about 450 chunks to 70–124.
- Live after the fixes: `!seq 1 20000000` ended in 0.4 s and `!seq 1 50000000` in 1.0 s, each
  with its last number shown. During `!yes` a typed `W` landed at once and the clock counted;
  Ctrl-G gave "exit 143 · 6.2s".

Final count: 1185 tests + 107 doctests, green twice.

**Not tested:**
- macOS: the process group rests on the same `erl_child_setup` code, but this was checked on Linux
  only;
- the mouse in the output pane, live;
- the installed release.

### 2026-10-19 — the smoke test runs a `!` command (ADR-0042)

The coordinator's ask, so the release's smoke covers `!` on every runner, macOS included. In
`rel/smoke.sh`'s tmux section, after the file shows:
- `Alt+M`, then `!echo smoke-$((40+2))`. The pane must show `smoke-42` (the output, not the
  command's own text, which the title shows) and `exit 0`. `q` must close it.
- `!vim smoke.json` must be refused ("needs a real terminal").

Two helpers, `shows` and `gone`, wait on the pane for up to 10 s.

**Checked** against a local release build (`0.3.3+01725a78.89a87236.dirty`, from
`_build/package` through `GEEX_DOWNLOAD_URL`, in the smoke's own temporary HOME). All 12 smoke
lines passed, the two new ones included: "a ! command's output showed with its exit, and q closed
the pane" and "!vim was refused: it needs a real terminal". This was the first run of `!` in an
installed release, on Linux. Not checked: shellcheck isn't installed here, so CI's run is the
first; `sh -n` passes.

### 2026-10-19 — 0.3.4 (ADR-0041)

`@version` is now 0.3.4. The maintainer wants it out with this day's editor features. Since 0.3.3:
- `c05ad88`: creating, deleting and renaming files from the TUI (ADR-0019's amendment);
- `9a37a12`: `open PATH` from the project root (ADR-0037's amendment);
- `01725a7`: shell commands from the minibuffer, `!`, `!!`, `|`, and the minibuffer's history
  (ADR-0042);
- the smoke steps above.

1185 tests + 107 doctests green twice; compile warnings-clean.

**Not tested yet:** the release dry run and the v0.3.4 tag's release run and post-release smoke,
which the coordinator dispatches; the maintainer's `geex self update` from 0.3.3.

**Later the same day, the coordinator's report:**
- Dry run 39351958593 on `f0ae4eb`: all 4 builds green. Every build log has "a ! command's
  output showed with its exit, and q closed the pane" and "!vim was refused: it needs a real
  terminal", macos-14 and macos-15-intel included: the first macOS run of `!` (ADR-0042 had
  "macOS not tested"). The main CI run on `f0ae4eb` is green, so shellcheck accepted the SC2016
  disable on its first run.
- Release run 39352222044: 4 builds, then publish, then the post-release smoke on 7 runners;
  every log has one "passed" line and no FAIL.
- The maintainer's `geex self update`: 0.3.3 → 0.3.4; it removed 0.3.2 and kept 0.3.3 as the
  previous version.

### 2026-10-19 — the captAInHook payload ships with each release (ADR-0041's amendment)

The coordinator relayed the maintainer's ask: `geex-attest.sh` lived only in the source
repository, so a handlers.json had to name a checkout. That doesn't work on a machine with only
the installed geex (the maintainer's Mac), and on this one every edit to the checkout went live
in the hook.
- `package/1` puts `integrations/captainhook/geex-attest.sh` (0755) and its README in the
  release.
- install.sh keeps `$GEEX_INSTALL_DIR/integrations/geex-attest.sh`, a file symlink switched by
  rename, at the current version's payload: on an install, a reinstall of the current version
  and a rollback; it prints the path. A version without a payload removes the link; a non-link
  there is left alone; uninstall removes the link and the emptied directory. It never touches
  handlers.json.
- Docs: install.md's "captAInHook" section and the integration README show the handler entry
  with `~/.local/share/geex/integrations/geex-attest.sh`, and say to write the absolute path
  before captAInHook 0.1.3 (which expands `~/`). The README's log path was stale
  (`<tmp>/geex.log`); it is `~/.local/state/geex/geex.log`.
- `rel/smoke.sh`: the link exists, is executable, names this version's payload and runs with no
  envelope (exit 0); `geex self uninstall` removes it.

**Tests:** five in `install_sh_test.exs` (the link follows installs and a rollback, and the
payload runs through it; a reinstall puts a removed link back; a switch to a version without a
payload removes it; uninstall removes it and its directory; a user's file there is left alone),
and `deploy_test.exs` checks that the last build's tarball holds the payload, executable, and
its README. 1190 tests + 107 doctests green twice; compile warnings-clean.

**Checked** against a local release build (`0.3.4+f0ae4eb3.89a87236.dirty`, built with
`MIX_ENV=prod mix release`, installed by the smoke from `_build/package` through
`GEEX_DOWNLOAD_URL` into its own temporary HOME): all 13 smoke lines passed, the new one
included ("the captAInHook payload is linked at …/.local/share/geex/integrations/geex-attest.sh"),
and the uninstall removed the link. install.sh printed the path on install and the removal on
uninstall.

**Not tested yet:** shellcheck isn't installed here, so CI's run is the first (`dash -n` passes);
the macOS runners (the dry run); a real attestation through the installed link (the payload is
the same file `attest_payload_test.exs` runs); the maintainer's handlers.json pointing at the
link, which their dotfiles own.

### 2026-10-19 — 0.3.5 (ADR-0041)

`@version` is now 0.3.5, at the coordinator's ask: this release is what lets the maintainer's live
handler move from the checkout to the installed payload. Since 0.3.4:
- `92cf2d2`: the captAInHook payload in each version, linked at
  `~/.local/share/geex/integrations/geex-attest.sh` (ADR-0041's amendment).

1190 tests + 107 doctests green twice; compile warnings-clean. Main CI on `92cf2d2` (run
39360757576) is green, so shellcheck accepted the new install.sh and smoke lines.

**Not tested yet:**
- the release dry run: the first macOS run of the payload link;
- the v0.3.5 tag's release run and post-release smoke, which the coordinator dispatches;
- the maintainer's `geex self update` from 0.3.4, and their handlers.json pointing at the link.

**Later the same day, the coordinator's report:** release run 39362084444 passed all 11 jobs.
The maintainer is on 0.3.5 with the payload link in place. The ci.yml run on the v0.3.5 tag
(39362084449) failed one test, where main's run on the same commit (39361424277) passed:
`a flood the runner can't keep up with stays bounded`, with 2,948 chunks waiting against a bound
of 2,600. Next entry.

### 2026-10-19 — a flood's mailbox stays at the cap under load (ADR-0042's amendment)

**Product or test?** The product. A scratch script sampled the runner's mailbox every 10 ms for
3 s under `yes`, five runs each. With 24 `yes` CPU hogs outside the VM it stayed low (240–1,041,
never at the cap), but with busy processes inside the VM, as the suite's async tests are, it
went past the cap and grew with the load: 2,485–3,314 with 16, 3,211–6,927 with 64. Two gaps let
it through:
- `drain/3` passed over a backlog without checking the cap, so the mailbox could fill again
  while it worked;
- `stop_group/2` sent the TERM with `System.cmd("sh", …)`, and the runner waited for that `sh` to
  start while the port kept delivering.

**The fix** (`Geex.Shell`): the drain checks the cap at every chunk and stops the command when
it's passed; the TERM goes from a spawned process, so the runner keeps passing over output. The
same script then peaked at 2,007–2,048 (16), 1,967–2,034 (64) and 1,977–2,032 (256), every run
draining to 0 after the stop.

**The test** now samples every 20 ms for 2 s (it took two samples, a second apart) and asserts the
peak is under 2,048 + 512, with a comment giving the measurements; the old code's loaded peaks
were 1.2–3.4 times the cap.

**ci.yml** runs on branch pushes only. A tag names a commit main's run already covered, and
release.yml builds and smoke-tests it (ADR-0041 §5's amendment).

**Checked:** the full suite 20 times in a row, all green; the flood test 31 times
(`--repeat-until-failure 30`) beside 24 `yes` CPU hogs, all green. The shell tests (27 + 9
doctests) green. 1190 tests + 107 doctests green twice; compile warnings-clean.

**Not tested yet:** the ci.yml trigger change (the next push to main runs it; the next tag
should start no ci run).

### 2026-10-19 — 0.3.6 (ADR-0041)

`@version` is now 0.3.6, at the coordinator's ask: the maintainer wants the flood fix out now.
Since 0.3.5:
- `2dca0e5`: a `!` flood's mailbox stays at the cap under load (ADR-0042's amendment), and
  ci.yml runs on branch pushes only (ADR-0041 §5's amendment). Main CI on it (run 39364323427)
  is green, so the branch trigger works.

1190 tests + 107 doctests green twice; compile warnings-clean.

**Not tested yet:**
- the release dry run, and the v0.3.6 tag's release run and post-release smoke, which the
  coordinator dispatches;
- that the v0.3.6 tag starts no ci.yml run;
- the maintainer's `geex self update` from 0.3.5.

**Later the same day, the coordinator's report:** the v0.3.6 tag on `387aac9` started
release.yml only, no ci.yml run, so the branch-only trigger from `2dca0e5` holds (that entry's
"Not tested yet"). Release run 39365443242: the 4 builds each smoke green, the publish
succeeded, and all 7 post-release smoke runners say "geex 0.3.6 … passed", FAIL=0. On the
maintainer's machine `geex self update` installed 0.3.6, kept 0.3.5 as previous and removed
0.3.4. Still not run: the release dry run.

### 2026-11-06 — the markdown preview's spike, `mix geex.render` (ADR-0043)

The maintainer asked for a markdown preview: read-only, the whole of it re-rendered on save,
toggled by `Alt+Shift+P`. ADR-0043 (Proposed) plans it. The spike answers its open question,
whether the installed tree-sitter grammars render well enough. Nothing in the editor changed.

**Built:** `Geex.Markdown.Parse` (the Markdown grammar loaded a second time with a structural
query, `markdown_inline` run once per paragraph, heading and table cell, the nested captures
rebuilt as a byte-ranged tree), `Geex.Markdown.Layout` (pure: rows of `{text, roles}` runs, each
tagged with its block's source byte), `Geex.Markdown.Style` (roles to theme colours, falling back
to the palette) and `mix geex.render FILE` (`--width`, `--theme`, `--map`, `--stats`, `--plain`).
The inline grammar was built from the catalog's clone with `tree-sitter build --wasm` into
`_build/markdown_inline/parser.wasm`; it isn't packaged yet.

**Checked:**
- Seven docs (README, vision.md, roadmap.md, testing.md, the ADR index, ADR-0042 and ADR-0043),
  about 6,100 rows at 100 columns, searched in `--plain` output for markup that survived (`**`,
  backticks, `](`, raw `#` or `>`, escapes). Two hits are the docs' own, and GitHub renders them
  the same way: this file's line 2999 starts with `+ `, a list item, so its `**` never closes;
  and the ADR index's ADR-0041 row had bare `|` inside a code span, which splits the cell
  (escaped in the next commit). One is the grammar's: a two-backtick code span holding a
  three-backtick run closes on the run's first two backticks.
- By eye, in `--plain` output: headings and their rules, wrapped paragraphs, loose and tight
  lists with hanging indents, quotes, tables (wrapped cells, a right-aligned column), code fenced
  inside a list item with the list's indent removed, the `--map` gutter.
- A sample of inline cases: both kinds of hard break, defined and undefined reference links
  (`[+]` stays text), images, entities, escapes, autolinks, a bold link, and `\|` in a table
  cell's code span (shown as `|`, as GFM does).
- Widths of 40, 20, 8 and 3 columns render every doc without an error.
- Timings: README (4 KB, 7 highlighted code blocks) ~30 ms; ADR-0042 (8 KB) ~15 ms; roadmap.md
  (46 KB) ~90 ms; this file (300 KB) 0.45–0.7 s, of which 1,918 inline calls 185–235 ms.

Fixed on the way: a crash on docs with autolinks or escapes (swapped arguments), the `--map`
gutter labelling the blank row before a block, table columns narrower than their longest word,
and `\|` in a table cell's code span keeping its backslash.

1190 tests + 108 doctests green twice (the new doctest is the tree builder's); compile
warnings-clean.

**Not tested:** the preview itself (not built); parsing under `mix test` (the fixtures carry no
markdown grammars); the colours on screen (checked here only as escape sequences: the heading
bold in Birds of Paradise's accent on its background); any theme but Birds of Paradise.

### 2026-11-06 — ADR-0043 reviewed against the code before building (adversarial review)

**Adversarial review.** An 8-agent workflow checked ADR-0043 (Proposed) against the code before
any of the preview was built: four reviewers (focus and the cursor model; buffer messages and the
process; keys, the tab bar and the mouse; packaging and the renderer), each followed by a skeptic
who opened every cited line and tried to refute each finding. 36 findings survived and none were
refuted, about 28 once the ones two reviewers found independently are merged; the skeptics
corrected several of the proposed amendments. Spot-checked here: `do_close/1` tests
`Panes.elsewhere?/2` before the unsaved-edits refusal, and `Panes.show/3` finds a tab by its
buffer alone.

The design changes it forced are in ADR-0043, revised and still Proposed: a preview isn't one of
its buffer's views; one predicate gates what reaches the active buffer while a preview is current;
the trigger is the buffer's synced text moving (`{:geex_buffer_synced, …}`), not a save; and rows
name their source lines, so a tall table keeps the reader's place. Its probes also found five
differences from GitHub that geex's docs don't contain (an empty `||` cell, `$5 and $10` as math,
a heading's closing `#`s, `1. 1. 1.` lists, stray rows in CRLF files), which the ADR now
corrects. The maintainer chose: save and take-in work from a preview, Page Up/Down join the
parser, and `$…$` is math only by GitHub's rule.

No code changed, so the suite is as it was.

**Not tested:** all of it is design; none of the preview is built.

### 2026-11-06 — the markdown preview, slice 1: the companion package, fixtures, render handles (ADR-0043 §4, §7)

The first of roadmap item 16's six slices, on the branch `markdown-preview`. Nothing in the
editor's UI changed except three labels.

**Built:**
- **`markdown_inline` in the catalog**, Markdown's companion: markdown's repository, tag and
  commit at `tree-sitter-markdown-inline`, no file endings, its own highlights, and a new recipe
  key carried into the manifest, `for: "markdown"`. `catalog_release` is now `catalog-v3` and the
  whole catalog was rebuilt: every other package zipped to the same bytes (same sha256 and asset
  name), so only their URLs moved. Alt+Y's Languages tab and `geex install --list` label it
  "Markdown inline (preview)" (it sorts right after Markdown), and installing it says "the
  Markdown preview is available" instead of "… highlighting installed".
- **The render queries are checked by the catalog build**: `mix geex.catalog` compiles
  `Geex.Markdown.Parse.query/1`'s block and inline queries against the markdown and
  markdown_inline it builds, and stops if either fails (it passed for v0.5.3).
- **Fixtures**: `test/fixtures/grammars/{markdown,markdown_inline}`, the catalog packages'
  `parser.wasm`, `highlights.scm` and `manifest.json`, installed by `Geex.Fixtures` with the
  others and listed in `NOTICE`. A test pins their upstream to the recipe's repository, tag and
  commit, so a recipe bump that leaves them behind fails the suite.
- **The render handles**: `Grammars.render_handle/2` loads a grammar with geex's own query,
  cached under `{Grammars, :render, name}` and tagged with the install's sha256 and the query's
  hash, behind the same ABI gate as `handle/1`; `forget/1` drops it with the highlight handle.
  `Geex.Markdown.handles/1` gives both or why not: `{:missing, names}`, or `:update` for an ABI
  geex doesn't load or a query that doesn't compile, described as "Markdown preview needs an
  update (Alt+Y)", never the engine's message. `mix geex.render` now reads both from the install;
  `_build/markdown_inline` is no longer used.

**Tests for the review's failure cases (F31, F32):** the catalog test's file-endings rule exempts a
grammar with `for` and checks it names a catalog grammar; an ABI-12 companion gives `:update`
without reaching the engine; a query naming an unknown node gives `{:engine, _}` from the handle,
is not cached, and `:update` from `handles/1`; a replaced package (another sha256) is compiled
again; `forget/1` drops both handles; the catalog's check raises on a broken query; the three
labels. The label and notice tests were written first and seen failing; the handle tests were
written after the code.

**Checked by hand:** `mix geex.catalog` (17 grammars, 15 themes), its catalog.json diffed against
the previous one (one new entry; every other entry differs only in `url`); in a scratch
`data_dir`, `mix geex.render README.md` first fails with "geex install markdown markdown_inline",
then both install from `GEEX_CATALOG_URL=file://…/_build/catalog/dist` (the zips pass `Install`'s
checks with `for` and no endings), `--list` shows the label, and README renders.

1204 tests + 111 doctests green twice; compile warnings-clean.

**Not tested:** installing from the public catalog. **Merge blocker:** `catalog-v3` isn't published,
so on this branch every install from the built-in catalog fails until it is. Publishing it is a
release and waits for the maintainer; until then dogfood with `GEEX_CATALOG_URL` pointed at
`_build/catalog/dist`.

### 2026-11-06 — the markdown preview, slice 2: the layout for real (ADR-0043 §4's corrections, §5, §6)

The spike's layout made the preview's. Still no UI.

**Built:**
- **`Geex.Markdown.parse/2`**: `\r\n` → `\n`, the tree, and each fenced block highlighted once
  by the installed grammar for its info word, kept as spans (capture names) by `{code, word}`,
  with the languages the blocks name (for slice 3: an install re-renders). `Geex.Markdown.rows/2`
  lays one out. The info-word alias table moved here from `mix geex.render` (`language/1`).
- **Code colours are resolved when drawing**: a code run carries `{:captures, names}`, narrowest
  first and the most dotted first at equal width; `Style` takes the first one the theme styles,
  which is `Paint`'s choice for the byte. `Style.run/2` draws a run (text and style); a code
  row's gutter column is `▏` in `line_number` when the palette has no tint.
- **The grammars' gaps**: a table cell's column comes from the unescaped pipes before it, less
  one for a leading pipe; a heading drops its closing `#`s (not `\#`, not `foo#`); an ordered list
  counts up from its first number, each item keeping its delimiter; `$…$` is code only by
  GitHub's rule (`$$…$$` too), otherwise plain text.
- **Rows name their source lines**: each table row (borders take the row beside them), code line
  (the label takes the fence line), HTML and front-matter line. `Geex.Markdown.Place` (pure):
  `lines/2` (0-based, `nil` for a blank row), `anchor/2` and `scroll/2` (the first row of the
  line or the nearest earlier one, plus the offset, clamped to the line's run).
- **Every row fits the width**: rows are cut to it at the end, so lists nested deeper than a
  narrow pane allows no longer spill (found by the sweep below: 532 rows of roadmap.md at 8).
- The verifier's slice-1 findings: `geex highlight`'s "installed: …" lists only languages
  (`Grammars.languages/0` leaves out a grammar with `for`); `check_render_query!/3`'s spec takes
  `:geex`.

**Tests first (F29, F30/F18, F33–F36):** `test/geex/markdown/layout_test.exs`, each review case a
`describe`, written against a thin API over the spike's layout and seen failing (12 of 17) before
the fixes: the empty `||` cell, no-leading-pipe rows, a pipe in a code span, `\|`, extra cells;
closing `#`s; `1. 1. 1.`, `3)`, `9.`/`10.`; `$5 and $10`, `$HOME`, `$x^2$`, `$x $`, `$ x$`, `$x$5`,
`$x$b`, `$5 and 10$`; a CRLF file against its LF twin (rows and lines); the `▏` bar under the
terminal theme with no OSC 11 answer, and the tint under Birds of Paradise; per-byte colours equal
to `Paint.styles/2` under two themes, from one layout; aliases; per-line sources in a 40-row
table, code and HTML; a re-render after an appended row keeping line 30; a wrapped row's offset,
clamped when wider; a line with no rows. Also the fits-the-width test and the `geex highlight`
list, both seen failing first. Two expectations were mine to fix: a table's column widths, and
`[x]: http://x`, which the grammar reads as a paragraph (`[foo]: /url "title"` is a definition).

**Checked by hand:** the seven docs of §8 at 100, 60, 40, 20, 8 and 3 columns, no errors and (after
the fix) no row wider than its width; at 100 columns, parse + layout: README 20 + 4 ms (first
highlight compiling), vision 7 + 1, roadmap 57 + 11, testing 324 + 113, the ADR index 12 + 6,
ADR-0042 7 + 1, ADR-0043 35 + 8. The `--plain` search for surviving `**` and `](` finds only the
docs' own, as in the spike.

1222 tests + 114 doctests green twice; compile warnings-clean.

**Not tested:** colours on screen (the preview isn't drawn yet; `Style.run/2` is tested by value);
place-keeping in the loop (slice 4); `Geex.Cell`'s `:strike` (slice 5).

### 2026-11-06 — the markdown preview, slice 3: the buffer's synced message and the preview process (ADR-0043 §2, §3)

No UI yet: the process renders for whoever subscribes.

**Built:**
- **`{:geex_buffer_synced, buffer, sha256}`**, sent wherever the synced baseline moves: a save,
  `mark_synced/1`, and every group with a `:baseline` (each fast-forward, conflicted or not, and
  one with no commands). `Buffer.status/1` gains `synced`, the hash, computed once per baseline.
- **`Geex.Markdown.Preview`**, a `:temporary` child of the new `Geex.Markdown.PreviewSupervisor`
  (beside `ReactorSupervisor`), registered `{:markdown_preview, buffer}`; `attach/2` starts it
  idempotently and subscribes (starting again if the one found is stopping). Its init reads
  nothing. It monitors the buffer and its subscribers and unregisters before it stops. Work runs
  in a spawned, monitored worker: read, check the hash against the buffer's (behind's, else
  synced's), parse, lay out each wanted width, `Place.lines/2` per width. Pending work merges (a
  re-read, the new widths, the save anchor), nothing runs while no width is wanted, a same-hash
  read lays out only new widths, a mismatched read retries after 50 ms and the third is drawn as
  `:changing`, a missing file is `{:read, :enoent}` with no rows, a crash is `{:failed, _}` with
  the rows kept. Each render carries the old→new line map.
- **`Place.line_map/2` and `remap/2`** (the verifier's slice-2 finding: by line number alone an
  edit above the reader moved them): common prefix and suffix, `List.myers_difference/2` on the
  middle; a removed line's anchor goes to the nearest earlier kept line. To be recorded as an
  ADR-0043 §6 amendment in slice 6.
- **Captures built once per read** (the verifier's advisory): `parse/2` keeps
  `Layout.captures/1` per block; a width change no longer walks the spans.

**Tests first:** `test/geex/buffer/synced_test.exs` (status's hash; save, mark_synced, F15's
fast-forward with no disk_changed, an empty fast-forward; none for an edit, an undo or behind),
4 of 5 seen failing; `test/geex/markdown/preview_test.exs` (F11 not on disk then saved; F12
supervisor, idempotent attach, stops with the last subscriber and with the buffer, reads nothing at
init, a crashed render keeps the process; F13 a save and a width arriving mid-render both run;
F15 the disk moving ahead renders before a take-in; F16 three mismatched reads then `:changing`;
a same-hash synced message renders nothing, nor does a keystroke; F17 the anchor rides a render;
F19 a rename reads the new path; the remap), written before the module (they failed on its
absence); the remap tests in `layout_test.exs`, failing first on `line_map/2`. The F13 test was
mine to fix once: the worker took the hash before the save and read after it, and rightly
retried. A mutation (a width change clearing the pending re-read) fails it.

**Checked by hand:** `doc/testing.md` copied to a scratch file, through a real buffer and
`attach/2`: first render at two widths 685 ms, a third width 136 ms, an agent's write above (a
heading prepended, `disk_changed`) 1.05 s with line 100 remapped to 102.

1242 tests + 116 doctests green twice; compile warnings-clean.

**Not tested:** the loop's side (subscribing, widths on resize, the anchor on its save, drawing,
re-rendering on an install, monitoring the process: slices 4 and 5).

### 2026-11-06 — the markdown preview: a bounded line map, and catalog-v3 published (ADR-0043)

**The line map** (the verifier's slice-3 finding): `Place.line_map/2` ran `List.myers_difference/2`
on the whole middle, O(N·D): 34 s on `doc/testing.md` with every line changed, 8.4 s with every
other one, before the render's rows were sent. Now it is bounded: prefix and suffix match
directly, a middle of up to 200 lines (both sides) goes through Myers, and a larger one is
anchored on the lines that occur once on each side in their longest common order (patience
diff, O(n log n)), each gap matched again the same way; unmatched lines are `nil`. On
testing.md: every line changed 6 ms, every other line 9 ms (2,398 of 4,796 kept, the unchanged
half), one line inserted 1 ms, the file reversed 7 ms. Tests first: a wholesale rewrite and an
every-other-line change of testing.md within a second (failed: the old map passed 5 s), and a
3,000-line file with every 7th line changed, a block inserted and a line removed, whose kept
lines all map to the same text in order. Also the verifier's nit: a width dropped while a render
ran is neither kept nor sent.

**catalog-v3 published** at the maintainer's word ("option 1 is fine"): the 32 zips of
`_build/catalog/dist`, first checked against the committed `catalog.json` (every asset present,
sha256 and size equal, no extras), as a pre-release, not latest, targeting `26e12dc` (the commit
whose catalog.json names it). Checked from the public URL with no `GEEX_CATALOG_URL`: markdown,
markdown_inline and json install into a fresh data_dir. The branch's merge blocker is cleared.

1244 tests + 116 doctests green twice; compile warnings-clean.

### 2026-11-06 — the markdown preview, slice 4: preview tabs and the gate (ADR-0043 §1)

Not reachable from the UI yet: `Loop.toggle_preview/1` (`@doc false`) stands in for the key.

**Built:**
- **`Panes`**: a source tab carries `view: :source`; a preview is `%{buffer, view: :preview,
  scroll, from}`. `show/3`, `elsewhere?/2` and `in_other_pane?/3` count source tabs only;
  `buffers/1` and `drop_buffer/2` count previews. New: `preview_tab/2`, `preview?/1`,
  `add_tab/3` (after a pane's shown tab, shown, focus unchanged), `split_beside/3`,
  `next_pane/2`, `close_tab_at/3`, `previews/2`, `source?/2`, `update_tab/4`.
- **The toggle**: from a source tab it opens the preview beside it with one pane (in the same
  pane, after the source, where a split has no room), or in the next pane after the source's,
  after that pane's shown tab; the source keeps focus, its selection and goal column. Again from
  the source it closes every preview of the file; from a preview it closes that one and focuses
  the pane it came from. A file that isn't markdown, or missing grammars (checked from the
  manifests by `Geex.Markdown.available/0`, compiling nothing), say so.
- **The loop**: `put_panes` attaches a buffer's preview process while it has a preview tab and
  lets it go after; each is told its tabs' text widths (also on each repaint, for resizes). A
  render keeps every preview tab's place (`Place.anchor` → `remap` → `scroll`, or the save's
  line). A preview's process ending marks its tabs "stopped". `enter/1` makes a preview's
  buffer active without touching Session's cursor; `leave/1` copies nothing; the loop's opens
  show the source tab through `show_source/2`, not `adopt_active/2`'s early return.
- **Closing**: Alt+K on a preview closes only it, never refused; the last source tab closes the
  file and drops its previews at once (refused while unsaved, the previews no longer counting as
  "open in another pane"); a preview's × is never refused; a pane's × closes only the buffers it
  has the only source tabs of.
- **The gate**, one predicate: a preview's keys go to their own handler (Up/Down, Alt+W/S, Page
  Up/Down, Home/End scroll by rows; the allowed actions run; the rest say "the preview is
  read-only"); typed verbs and the palette (`apply_verb/2` after `:quit`); `line N`; `|` and its
  result; the mouse (a press only focuses; the wheel scrolls rows).
- **Drawing**, enough for slice 5 to finish: a header (the file, `[+]`, behind, the status), the
  rows coloured by `Style.run/2`, a vertical scroll bar, the hardware cursor hidden.
- A user's save from a source tab sends the preview its cursor line; an install of a grammar a
  code block names (or a Markdown one) and a rename re-read.

**Tests first:** `test/geex/loop/panes_preview_test.exs` (F2/F20, F3, F4, F8/F21 in the pure
model; 10 of 10 failed first) and `test/geex/loop/preview_tabs_test.exs` (where a preview opens
with one pane, no room, three panes; the toggle both ways and on a non-markdown file; F2/F20
closing; F3 `open` from the preview's pane; F4/F7 Session's cursor round trip and a frame; F1/F22
ten edit keys, six gated verbs, allowed `tree` and `save`, Ctrl-O; scrolling; an agent's edit
above keeping the row and a save scrolling to its line; the width told), written before the loop
code. They found two bugs: the no-room open lost the source tab's cursor (panes taken before
`leave/1`), and the last source tab's close left the preview in the only pane. `available/0`'s
test came after its code.

**The verifier's flake** (committed alone, `8a841ac`): a stopped preview kills its render
under way, in `stop/1` and in `terminate/2` (it traps exits); ten runs of the markdown, preview,
buffer and loop preview tests under 8 CPU hogs, 0 failures.

1274 tests + 116 doctests green twice; compile warnings-clean.

**Not tested:** any of it live (no key reaches it: slice 5 dogfoods it in tmux); the install and
rename re-reads; the scroll bar and the status line in a preview (slice 5).

### 2026-11-06 — the markdown preview, slice 5 (first part): the parser, :strike, the glyph's layout, key help (ADR-0043 §1, §5)

The parts of slice 5 that don't touch slice 4's loop internals, built while the adversarial review
of slice 4 runs.

**Built:**
- **Page Up/Down**: the parser reads `ESC [ 5 ~` and `ESC [ 6 ~` as `{:key, :page_up}` and
  `{:key, :page_down}`; modified forms (`ESC [ 5 ; 5 ~`) stay dropped. Everywhere but a preview
  they resolve to nothing. `ESC P` is `{:alt, ?P}` (pinned by a test).
- **`Geex.Cell`'s `:strike`**, written as SGR 9 by `Geex.Sgr`; the preview draws it, and `mix
  geex.render` no longer writes it by hand.
- **The glyph**, `◫` (U+25EB, East Asian Width Neutral; in DejaVu Sans Mono, so Menlo, JetBrains
  Mono and FreeMono; Cascadia, Consolas and SF Mono not checked here): `TabBar.layout/5` takes a
  name as `{name, :source | :preview}`, draws it between the name and the `×` (` N name ◫ × `,
  the `×` keeping the last two columns), says where in each tab's `glyph` (lit on a preview), and
  `TabBar.hit/2` answers `{:toggle_preview, i}` on it and the space after it.
- **Key help** gains a Panes row for `Alt+Shift+P` and a Mouse row for a click on the glyph; the
  palette lists `preview` ("… (Alt+Shift+P; read-only)"), and the typed verb `preview` parses to
  `{:action, :toggle_preview}`, which reaches `toggle_preview/1` through one `apply_action/4`
  clause (the key itself waits for the review).

**Tests first:** the parser's mapped and dropped lists and `ESC P` (F10/F24); `:strike` as SGR 9;
the glyph's label, position, hits and width (F26/F27); the palette entry, the verb and the key help
rows (F28); a loop test that typing `preview` opens and closes it; Page Up/Down changing nothing
in the editor, the minibuffer, the tree, the edits pane or the settings view. Each failed first;
two of my expectations were wrong (a column number; a test layout with the tree hidden).

1283 tests + 116 doctests green twice; compile warnings-clean.

**Not yet:** Alt+Shift+P in the keymap, the glyph drawn and clicked, link clicks, the preview's
scroll bar, the status line, the dogfood (after the review).

### 2026-11-06 — the markdown preview: slice 4's adversarial review, fixed (ADR-0043 §1–§3, §6)

**Adversarial review.** The verifier ran an 8-agent workflow against `25699b7` (slice 4): 15
findings kept, 0 refuted, 9 distinct once merged: 1 high, 4 medium, 4 low. Its sweep of every key
event the parser emits, with a preview current, changed no text, no Session cursor, no selection
or drag and opened no grid mode, and the quit keys still quit: the gate held. All 9 are fixed here,
each with a test written first and seen failing:
1. **High: a width change threw the preview to the top** (resize, split, tree drag): with no rows
   at the new width, the scroll was reset. Each preview tab now carries `rows_w`, the width its
   scroll indexes; it draws those rows until its own width's arrive, and a render moves it by the
   anchor in them. A width the loop already holds rows of (the same text) converts at once.
2. **Medium: every width's rows were kept forever**: a returning width drew old text, its anchor was
   taken from stale rows, and the loop's heap grew per width. Each render now carries `hash`
   (its text) and `from` (the text its line map maps from); the remap is applied only to rows of
   `from` (rows of the same text need none), and the loop keeps only the wanted widths' rows and
   each tab's `rows_w`.
3. **Medium: an install's re-read did nothing** (the same bytes were `:same`). `Preview.refresh/1`
   forces a parse (carried through retries); the loop's install path uses it, a rename's
   `reread/1` stays cheap.
4. **Medium: a new width with no parse crashed the worker** (after a failed read or with grammars
   missing). A width-only job with no parse reads again.
5. **Medium: rows spilled into the scroll bar's column.** Rows are drawn on a screen as wide as the
   text, then the bar's column is added.
6. **Low: "changing" or "render failed" stuck** after the write settled. A same-text read reports
   its status, and a changed status is sent without rows.
7. **Low: Delete was silent** in a preview: the stand-in text is now two spaces, so Delete resolves
   to its edit and shows the hint (added to the gated keys).
8. **Low: a failed output-pane jump moved the cursor** of the buffer behind the preview:
   `open_location/2` sets it only once the file is shown.
9. **Low: a `.md` file with Markdown missing was told "not a markdown file"**: `Markdown.file?/1`
   asks the installed manifests or the catalog, so the user is told what to install.

Also the verifier's font check (Cascadia Mono and Code have `◫`, Consolas doesn't) is in the
glyph's comment.

Under the verifier's load recipe (8 CPU hogs, ten runs of the markdown, preview, buffer and loop
preview tests): 0 failures. 1292 tests + 116 doctests green twice; compile warnings-clean.

### 2026-11-06 — the markdown preview, slice 5: the UI, dogfooded in tmux (ADR-0043 §1, §5)

**Built:** `Alt+Shift+P` (`{:alt, ?P}` → `:toggle_preview`; `Alt+P` alone is the next pane, so
both are case-sensitive now, like `Alt+Z`), allowed from a preview and doing nothing from the
tree, edits or output pane; the glyph drawn on a markdown file's tabs (while the preview can be
offered), lit in `accent` on a preview, and a click on it showing that tab then toggling; a press
in a preview following a relative markdown link (`{:href, dest}` on link runs, a reference link
taking its definition's destination, which the block query now captures) into the pane the
preview came from; the preview's vertical scroll bar taking a press and a drag; the status line
with a preview current (the file, `[+]` or behind, "preview", no position); the verb with a
grammar missing saying what to install and Alt+Y opening on its row (`Markdown.to_install/1`).

**Tests first:** the keymap (Alt+P, Alt+Shift+P, Page keys inert), link destinations in the layout,
and seven loop tests (the chord both ways and inert from panels; the glyph on the bar, lit, and its
click; no glyph and the hint with `markdown_inline` missing; a relative link opening in the from
pane while a web link opens nothing; the scroll bar's press and drag leaving the cursor and
selection alone; the status line); all failed first. One was mine to fix (it found the link text
in the source pane's half of the row first).

**Dogfooded** (the /dogfood skill's handle 1: private tmux socket `geexdf`, a scratch project with
a test doc, `other.md` and a copy of the ADR index, `XDG_STATE_HOME` and geex's `data_dir` (set
through the app env) in the session scratchpad, grammars installed from the published
`catalog-v3`, the terminal theme with no OSC 11 answer):
- `M-P` at 120 columns splits side by side, the cursor staying in the source; the preview shows
  the heading without its closing `##`, the rule, emphasis, `$5 and $10` as text and `$x^2$` as
  code, `1. 2. 3.` from `1. 1. 1.`, `☐`/`☑`, the table with its empty middle cell in place, the
  quote bar, code with the `▏` bar (no tint) and its label.
- In the preview: Page Down and End scroll, the hardware cursor is hidden, `x` and Delete say "the
  preview is read-only (Alt+Shift+P closes it)", the status line reads `doc.md  preview`.
- From the source: `line 60`, typing, Ctrl-O: the preview re-renders with the edit at its top.
- A write from outside (two lines prepended): the header says `doc.md · behind`, the preview keeps
  "EDITED Paragraph 14" at its top (line 60 → 62); Alt+J takes it in.
- An SGR mouse report on "the other file" opens `other.md` in pane 1 (the from pane); on "the web"
  it only focuses the preview. The scroll bar's press near the bottom and a drag to the top move
  the rows. A click on the tab's glyph opens the preview; with `-e` the glyph is ANSI 90 on the
  source tab and 96 (accent) on the preview, the heading bold blue.
- At 24 columns `M-P` opens the preview in the source's pane (tab 2), and `M-P` there closes it.
- The log has no errors.

**Found, not the preview's:** BUG-7 (doc/bugs.md): after `resize-window` stale text stays in cells
the new frame leaves blank. main (`464bd3b`) does the same; the cause is the renderer's model
reset to a blank screen of the new size (no `\e[2J`), confirmed by trying the one-line fix in a
throwaway worktree. Left for the maintainer (outside the preview's scope). The preview kept its
place across that resize (its rows' text was right, the stale cells aside).

1301 tests + 116 doctests green twice; compile warnings-clean.

**Not tested:** a truecolor theme on screen (Birds of Paradise is checked by value only); a real
terminal's own mouse (tmux injected SGR reports); a split's drag; the install-triggered refresh
live.

### 2026-11-06 — the markdown preview: slice 5's adversarial review, fixed (ADR-0043)

**Adversarial review.** The verifier's second 8-agent workflow against `6c81a3a` (keys; the mouse,
links and the scroll bar; drawing and the status line; the whole feature against ADR-0043 §1–§7
and the docs): 17 findings kept, 2 refuted, about 13 distinct. Its own dogfood, from its worktree on
its own tmux socket and sandbox, passed everything but BUG-7 (front matter, reference links, an
image, the table's escaped pipe, Alt+K's refusal and the preview's close, a resize keeping the
place, the 52- and 22-column layouts, a clean exit). Fixed here, each with a test written first and
seen failing (12 needed no test: a fix in a doc):
1. A width change reset the status to `:ok`: width-only jobs carry the status they had, and a
   same-text read reports its own; "needs an update" stands until a parse decides.
2. Alt+Shift+P's refusals weren't drawn: the action queues a repaint.
3. Link destinations weren't decoded: escapes and entities come off in the layout, and the opener
   percent-decodes the path (`my%20file.md` opens `my file.md`).
4. A render query that didn't compile still offered the preview: `Markdown.handles/1` remembers a
   failure per install (both sha256s) and `available/0` reads it, so the glyph and the key go with
   no compile in the loop; an unavailable render says what to update and Alt+Y opens on it.
   Recorded for ADR-0043 §4's amendment.
5. Page Up/Down outside a preview acted like any key (a hold released, the notice dismissed, a
   refused save disarmed): they're dropped before anything else unless a preview has them.
6. `open_preview` asked `available/0` twice (an install between them would crash the loop): once.
7. Grid mode's submit wasn't gated: it is, when a preview has become current.
8. A glyph click on the tab already shown cleared the selection: it toggles without switching.
9. The preview's scroll bar jumped on a press on the thumb and didn't keep the grabbed cell under
   the pointer: it uses `Geex.Loop.ScrollBar`'s grab and offset, as the source bars do.
10. A `~/x.md` link went to `$HOME`: it is joined to the linking file's directory first.
11. `[a [b] c](x.md)` renders raw (the inline grammar): recorded as a known gap in ADR-0043 §4.
12. Installing markdown_inline with Markdown missing said the preview was available: it names
    what is still missing.

Under the load recipe (8 CPU hogs, ten runs of the markdown, preview, buffer and loop preview
tests): 0 failures. 1313 tests + 116 doctests green twice; compile warnings-clean.

**Not tested:** the fixes live in tmux (the verifier's final pass dogfoods them); 6's race itself
(the fix removes the second call).

### 2026-11-06 — BUG-7: a resize redraws the whole screen

At the maintainer's word ("yeah fix bug 7 too", relayed by the verifying session), on the branch
`markdown-preview`, in its own commit.

**Fixed:** `Geex.Renderer.handle_cast({:resize, w, h}, …)` set the model of the terminal to a blank
screen of the new size, so the next flush diffed cell by cell (no `\e[2J`) and left the old text,
which tmux had reflowed, wherever the new frame is blank. It now resets the model to
`Screen.new(0, 0)`, as `init/1` does: the next flush takes the dimension-change path the moduledoc
describes, clearing the screen and drawing every non-blank cell.

**Test first:** `renderer_test.exs`: after `{:resize, w, h}` (to a new size and to the same one),
the next diff starts with `\e[2J` and draws the new frame's text, and the model kept can't pass for
a frame of that size. It failed first (the diff was `\e[2;1Hab` alone).

**Checked by hand** in tmux (private socket, the scratch project, a preview open): `resize-window`
120 → 100 → 22 → 120 draws a clean frame at each size, both panes; no stale text anywhere on the
120-column screen afterwards (before: `1 Agent intro line. line.`); the log is clean.

1314 tests + 116 doctests green twice; compile warnings-clean.

**Not tested:** a real terminal emulator's own resize (tmux only); a resize in the middle of a
frame being written.

### 2026-11-06 — the markdown preview, slice 6: the ADR amendments and the docs (ADR-0043)

Docs only. **Amended:** ADR-0026 (Page Up/Down read for the preview, and dropped everywhere else),
ADR-0031 (`Alt+Shift+Z` no longer the one case-sensitive chord), ADR-0037 (P case-sensitive,
`Alt+Shift+P` the editor's), ADR-0038 (preview tabs aren't a buffer's views; closing; what reaches
the active buffer while one is current; opens land on text), ADR-0039 (the mouse in a preview, the
tab glyph), ADR-0040 (the `markdown_inline` companion, the render queries in the catalog's load
check, the render handles, `catalog-v3`), each with a Status note and its index row. ADR-0043's
status says built; its §1 says Page Up/Down are dropped outside a preview; §4 gains the amendment
that a query which doesn't compile is found by the worker and remembered per install (the slice-5
review's finding 4), and the second grammar gap (`[a [b] c](x.md)`, finding 11); §6 gains the
amendment that the anchor follows the edit (the line map, `rows_w`); the glyph and the header's
save time are settled; its See lists the code and tests. The roadmap's "Where we are" and item 16
say built, waiting for the maintainer's look; CLAUDE.md lists `Geex.Markdown.*` and `mix
geex.render` and the test count.

**What two earlier entries didn't test** (the verifier's finding 13; past entries stay as written):
"a bounded line map, and catalog-v3 published" didn't test the line map inside a live preview (the
verifier probed it), nor installing from the public catalog in a real `geex install` (only through
`Geex.CLI.install/1` under `mix run`); "slice 4's adversarial review, fixed" didn't test the fixes
live in tmux (slice 5's dogfood covered the resize and the scroll bar's column), nor a split's drag.

1314 tests + 116 doctests green twice; compile warnings-clean.

**Not tested:** the docs render on GitHub (links and tables were read as text only).

### 2026-11-06 — the markdown preview: the maintainer's look (glyph colours, no save jump, padding) (ADR-0043)

The maintainer tried the branch and asked for four changes:
- **The glyph's colours:** on a shown, focused tab it was drawn in `line_number` over the tab's
  reverse video, so it showed a brown background on a light tab. It is now just part of the label,
  drawn in the tab's style exactly as the `×` is, in every state (`draw_glyph` is gone).
- **No glyph on a preview's own tab:** its `×` closes it. `TabBar.layout/5` takes `{name, :glyph}`,
  and a tab's `glyph` is its column (no "lit").
- **A save doesn't scroll the preview:** it keeps the reader's place through the line map like any
  re-render. The save anchor (`Preview.saved/2`, the render's `anchor`, the loop's
  `saved_anchor/1`) is removed.
- **Padding:** the rows sit one column in from the pane's left border; the text width is the pane's
  less that column and the scroll bar's (`preview_text_width/1`); a link click's column is
  measured from the padded edge.

**Tests first:** the glyph test (`{name, :glyph}`, no glyph on a third, plain tab); the loop's
glyph test (the preview tab reads ` 1 a.md × `; the glyph cell's fg, bg and attrs equal its `×`'s);
the save test (para 10's line edited and saved: the preview stays on para 30, line 62, after every
render the save brings; it failed first at 22, once the test took all the renders, not just the
first); the padding (`│ Title`); a render carries no `anchor` and `Preview.saved/2` is gone. ADR-0043
§1 (glyph, drawing) and §6 (save) and ADR-0039's amendment say so.

**Checked by hand** in tmux (private socket, the scratch project): the glyph's SGR is the same as its
`×`'s; the preview tab reads ` 1 doc.md × `; ` Agent intro line.` sits a column in; Page Down to the
table, then `line 70`, typing and Ctrl-O from the source: the preview re-rendered and stayed on the
table rows.

1314 tests + 116 doctests green twice; compile warnings-clean.

**Not tested:** Birds of Paradise or another truecolor theme on screen (the brown came from the
maintainer's theme; the fix makes the glyph take the tab's style whatever the theme).

### 2026-11-06 — 0.4.0 (ADR-0041)

At the maintainer's word ("merge it into main have the verifier do a pass and create a new release
for this and publish it"): `markdown-preview` fast-forwarded into main at `f1ef1e7`, the verifier's
pass over it, and `@version` 0.4.0. Since 0.3.6:
- the read-only markdown preview (ADR-0043, roadmap item 16), built in six slices with two
  adversarial reviews and the maintainer's four changes after trying it;
- `catalog_release` is `catalog-v3` (published 2026-11-06), with the `markdown_inline` companion;
- BUG-7: a terminal resize redraws the whole screen (`56a8cba`).

1314 tests + 116 doctests green twice; compile warnings-clean.

**Not tested yet:** the v0.4.0 tag's release run, its four builds' smoke, the publish and the
post-release smoke (followed below when they run); `geex self update` from 0.3.6 on the
maintainer's machine.

**0.4.0, later the same day: released.** The first v0.4.0 tag (on `a5df88f`) started release run
42335717543; its darwin-arm64 job was cancelled before its first step ("The configuration
'macos-14-arm64-us-default' is not supported": GitHub retired macos-14), so nothing was published,
and the run was cancelled. With the maintainer's choices (build on macos-15 and accept that macOS 15
may be required; move the unpublished tag), `251245a` moved darwin-arm64 to macos-15 and dropped
macos-14 from smoke.yml (ADR-0041's amendment), main CI on it went green, and the tag was moved
there after checking no release existed. Release run 42336195006: the four builds each smoke
"geex 0.4.0 passed", the publish succeeded, and all six post-release smoke runners (ubuntu-22.04,
24.04, both arm, macos-15, macos-15-intel) say "geex 0.4.0 passed". "Latest" is geex 0.4.0;
`releases/latest` redirects to `tag/v0.4.0` and `latest/download/install.sh` to v0.4.0's asset;
`catalog-v3` is still a pre-release. The release notes gained a "What's new" section. Still not
run: the maintainer's `geex self update` from 0.3.6.

### 2026-11-09 — property tests, slice 1: StreamData, `Geex.Gen`, six seeded loops moved over (ADR-0044)

The maintainer's ask (property tests for the agentic workflow), decided in ADR-0044 (accepted
`c3e265f`). Slice 1 (§8.1): no new laws, the same ones on generated, shrinking inputs.

- `{:stream_data, "~> 1.4", only: :test}` (1.4.0 locked). Release builds run
  `mix deps.get --only prod`, so the tarball never fetches it.
- `Geex.Gen` (`test/support/gen.ex`): `piece/0`, `fragment/1`, `line/0`, `text/1`, `insertion/0`,
  `actor/0`. Texts mix recurring lines (so two texts share lines and a diff has something to
  align) with awkward pieces: `\r` and CRLF line ends, precomposed/decomposed/lone combining
  marks, wide CJK, a skin-tone emoji, a ZWJ family, a flag, zero-width characters, tabs; with or
  without a trailing newline.
- Six fixed-seed `:rand` loops became `check all` properties stating the same laws: `Resolve`
  (exact-unique resolve + `Doc.replace` = `String.replace`, with its vacuity guard kept as a
  counter: more than a fifth of runs must reach the exact tier; measured ~72%), `LineDiff`
  (round-trip), `Merge` (identities), `History` (any dispatch/undo/redo sequence replays to the
  same text and blame; the sequence is a generated list of operations, so it shrinks), `Edits.fold/1`
  (equals adding one by one), `SpanIndex` (a window equals a walk; several windows per index).
  The ledger loop stays seeded: it drives a live `Buffer` and real files (ADR-0044 §2).
- `GEEX_PROPERTY_RUNS=N` in `config/runtime.exs` (test env only) sets StreamData's `max_runs`; a
  bad value stops the boot naming the variable.

**Checked by hand.** A deliberately false law over `Gen.text()` failed after 4 runs and shrank
to the one-grapheme text `"é"`. `GEEX_PROPERTY_RUNS=abc` stops the boot with the message;
`=5000` reaches `Application.get_env(:stream_data, :max_runs)`. A sample of `Gen.text()` shows
CRLF texts, `x\r` lines, the ZWJ family and empty texts. **Deep runs:** all six properties at
10,000 runs each, seeds 1 and 2: 0 failures (~10 s). The first deep run found that list sizes
grow with the run count (StreamData's generation size rises by one per run, unbounded): the
history and edits properties timed out on lists of thousands of elements. Every generated list
now has a `max_length` (ADR-0044 §5's amendment).

**Automated.** `mix test` → **1308 tests + 6 properties + 116 doctests, 0 failures**, twice
(14.5 s and 15.0 s; 14.4 s before). The six properties take ~56 ms together at 100 runs (the
loops took ~37 ms). `mix compile --warnings-as-errors` clean in dev and test.

**Not tested / deferred:** slices 2–3 (the attestation path, addressing, the parse round-trip);
the ledger loop; no property found a bug in the code at 10,000 runs, so no counterexample has
become an example test yet. No `.formatter.exs` exists, so `mix format` writes
`check all(...)` with parentheses; left so.

### 2026-11-09 — property tests, slice 2: the attestation path; BUG-8 found and fixed (ADR-0044)

Slice 2 (ADR-0044 §8.2), at the maintainer's word ("yes" to slice 1's commit and starting slice 2).

- `Geex.Attest.matches?/2`: `Buffer`'s private hash check, extracted unchanged and public (§2),
  with a doctest. Its property (`attest_test.exs`) starts from contents: the stamp
  `Reconcile.external_commands/4` records for `baseline` to `disk`, and an attestation hashing the
  true text, its LF form, a byte changed, a byte added, or another text; it must match exactly when
  the after is the disk and the before is the baseline, or its LF form for a baseline with a CRLF.
  One stamp per group is checked on the way.
- `Ledger.Spool.chain/3` (new `test/geex/ledger/spool_test.exs`): against a naive oracle (the
  longest exact chain by dynamic programming over the entries); a credit is in time order, links
  exactly from the synced text or its LF form to the disk, is one session's, and names the last
  write's turn, tool call and `user_modified`. And: a chain that explains the disk explains nothing
  once the disk differs by one byte. Each scenario also tells its writes as text, so a
  counterexample reads as contents, not hashes.
- `Blame.relabel/3` changes only its group's lines (`blame_test.exs`).
- The history property's transitions now include reconcile groups (`external_commands` +
  `History.group/3`), an attestation of the newest group taken as `Buffer` takes it, and saves; a
  second property over them: the blame names only recorded writers, and a reconcile group's
  commands carry one actor.

**BUG-8, found and fixed.** The "one actor" law failed on its first run (1 of 5 seeds at 100
runs), shrunk to `""` → disk `"a"` → disk `"\na\n"` (two hunks) → undo → attest → redo: group 2's
actors `[:external, agent]`. `History.attest/3` relabelled `h.commands` only; it now relabels
`h.redo` too (bugs.md BUG-8, ADR-0032's 2026-11-09 amendment). The counterexample is an example
test; it failed before the fix and passes after, with the blame exactly `[{agent, 2}, {:external,
1}, {agent, 2}]`.

**Checked by hand.** Planted bugs, each reverted: `chain/3` keyed by harness only (ignoring the
session) failed and shrank to two writes from two sessions, `"" -> "a" -> ""`; `matches?/2`
without its `before` check failed and shrank to a before one byte off the empty baseline. Probes of
the generators: the chain property credits in ~30% of runs and a multi-write chain in 11–17%
(after making writes mostly follow on from the previous one; 5–9% before); the matches property
weights the true contents so about a quarter of runs match. **Deep runs:** all 11 properties at
10,000 runs, seeds 11 and 12: 0 failures (~15 s each).

**Automated.** `mix test` → **1309 tests + 11 properties + 117 doctests, 0 failures**, twice (15.6
s, 15.0 s). The 11 properties take ~121 ms together at 100 runs. `mix compile --warnings-as-errors
--force` clean in dev and test.

**Not tested / deferred:** `Buffer.attest/2` itself (the process: newest group, `unattested?`,
holding) stays example-tested; the held-attestation path through `credit_held` is covered only via
`chain/3`; slice 3 (addressing, the parse round-trip); the ledger loop.

### 2026-11-09 — property tests, slice 3: addressing and the parse round-trip (ADR-0044)

Slice 3 (ADR-0044 §8.3), at the maintainer's word ("yes" to slice 2's commit; slice 3 next).
Tests only; no code under `lib/` changed.

- **Width** (`width_test.exs`): `col_at_display/2` maps every display column to the grapheme
  drawn there (a naive model: one entry per column, naming its grapheme; past the drawn width,
  the caret after the last), and it agrees with the draw walk: for every grapheme with a width,
  `Loop.cursor_xy/3`'s display column addresses that grapheme, and the end caret's column
  addresses the caret after the last. Two implementations of one mapping, now pinned together
  (ADR-0027 §2).
- **Coord** (`coord_test.exs`): `to_span/2` stays inside the document (ordered, rows and columns
  in range, or `:line_out_of_range` exactly when the end's `y` is past the last line) and
  `Doc.slice` of the span is exactly the graphemes between the ends, inclusive, by a naive walk
  over `{y, x}` coordinates (a line's newline at `x = length + 1`; a start past a line's end
  starts at its newline, an end past it stops at its last grapheme).
- **The grid's two surfaces** (`coord_test.exs`): the same text, in any case and spacing, parses
  to the same `Coord`/`Range` through the human's `Verbs.parse_grid/1` (`goto`, a bare
  coordinate, `copy`) and through the agent's `goto`/`copy` tool field-specs
  (`Command.cast_args/2`); both refuse a zero, an empty and a reversed range.
- **The parse round-trip** (`command_test.exs`): over every command in the running
  `CommandRegistry` (insert, delete, replace, edit), generated arguments parse to one struct as
  native atom-keyed values, as raw strings (every scalar), and as JSON-encoded-then-decoded
  string-keyed maps (what `tools/call` hands `parse/1`); optional fields are sometimes left out
  (the default lands). An argument type with no generator fails the property by name. The
  minibuffer has no typed grammar for the edit commands, so its side of testing.md's §1 promise
  is the raw-string form `Type.cast/2` documents; `edit`'s `:edits` array has no raw form and is
  checked native and JSON only.

**Checked by hand.** Planted bugs, each reverted: `to_span/2`'s inclusive end off by one (shrank
to `"end"`, `x1 y1 - x2 y1`); `col_at_display/2`'s wide-glyph test narrowed (shrank to `"中"`,
display column 2); `cursor_xy/3` counting a zero-width grapheme as a column (shrank to `"\ra"`,
caught by the agreement law); `Type.cast(:string, _)` trimming (shrank to `insert` with text
`"a\n"`). **Deep runs:** all 16 properties at 10,000 runs, seeds 21 and 22: 0 failures. Nothing
found in the code this slice.

**Automated.** `mix test` → **1309 tests + 16 properties + 117 doctests, 0 failures**, twice
(15.6 s, 16.4 s; the run-to-run spread on this machine is about a second). The 16 properties
take ~142 ms together at 100 runs. `mix compile --warnings-as-errors --force` clean in dev and
test.

**Not tested / deferred:** the loop's own display-to-grapheme cast in grid mode (it calls
`col_at_display/2`, pinned here, but the loop step itself is example-tested); the JSON-RPC
envelope's properties (the MCP surface is frozen); ADR-0044 §8.4's later properties (markdown
anchors, `Fuzzy`, `Selection`) wait for a consumer; the ledger loop.

### 2026-11-09 — property tests: the verify pass; BUG-8 completed, BUG-9 logged (ADR-0044)

A second session (geex-d3) adversarially verified slices 1–3 (`c3e265f..e50081d`) at the
maintainer's request; the maintainer chose to fix everything it found except BUG-9, which is
logged. Its report confirmed the suite, the deep runs, `GEEX_PROPERTY_RUNS`, the lock cleanup,
restore == live for attest-then-redo, and the §8.3 reading; and found the gaps below. Earlier
entries' claims that this corrects: slice 2's BUG-8 fix covered a partly undone group only;
slice 3's "two implementations of one mapping" missed the painter, and its grid property barely
reached the empty-range branch it claimed.

- **BUG-8 completed** (`lib/geex/history.ex`, `lib/geex/buffer.ex`): `History.attestable_groups/1`
  (the newest undone group, then the newest applied one, deduplicated; doctest), `Buffer.attest/2`
  takes the first that matches both hashes, `unattested?/2` counts undone commands. Two `Buffer`
  examples (`attest_test.exs`): a late attestation after both hunks were undone is `:attested`
  and the redo brings both back credited (this failed with `:held` before the change, as
  geex-d3 reported), and with a newer group undone the newest applied group still matches
  (passed before and after).
- **A targeted BUG-8 property** (`history_test.exs`): a multi-hunk group (distinct lines, every
  other one rewritten), any number undone (an older group's too), an attestation, any number
  redone: the group stays attestable and every command of it, applied or undone, and every line it
  wrote carry the agent. With the redo relabelling removed: fails on 10 seeds in 10 at 100 runs;
  with undone groups not attestable: 10 in 10. The general property's attestation step now
  follows `attestable_groups/1`, and its "one actor" law covers the redo stack.
- **Spool** (`spool_test.exs`): writers are `claude-code/s1`, `claude-code/s2` and `codex/s1`;
  the oracle returns the very chain to credit (best predecessor = longest, earliest among equals;
  the earliest of the longest ending at the disk), compared with `chain/3`'s tool calls. geex-d3's
  `who = e.session` and ties going to the last found each fail on 5 seeds in 5.
- **Blame**: the relabel property is now "relabelling a replayed blame equals replaying with the
  group's commands relabelled"; relabelling every group's lines fails it (shrank to one human
  insert).
- **Grid** (`coord_test.exs`): the second point is the first one time in five; `cut` (human
  only) and the refusal of an invalid bare coordinate are asserted. geex-d3's empty-range
  mutation of `Coord.parse` now fails on 10 seeds in 10 (it passed 20 in 20).
- **Width** (`width_test.exs`): a third walk, the painter: `Paint.to_screen/9` puts each grapheme
  in the columns `col_at_display/2` gives it (lead, continuation `""`, background past the end).
  The painter advancing one column per zero-width grapheme fails (shrank to `"\ra"`), as does a
  wide glyph's continuation drawn as a space (`"中"`).
- **BUG-9 reproduced and logged**, not fixed (bugs.md): after `from_checkpoint` with a group's
  lines in the checkpoint blame, attest, then an edit and its undo, the checkpoint line is back
  to `{:external, 7}` with `unattested?` false. Cause: `History.attest/3` doesn't relabel
  `base_blame`.
- **The recheck** (geex-d3, before this commit): the first version of `Buffer.attest/2` stopped
  at the first matching group and answered `:ignored` when it was already attested, so an
  attested undone group shadowed an applied group with the same hashes: the agent writes a → b,
  you put "a" back and save, it writes a → b again, s2's attestation credits the second, you undo
  it, and s1's late attestation for the first was `:ignored` (at the previous commit's code it
  was `:attested`). Now it credits the first match still unattested. The steps are an example
  test (`attest_test.exs`, real file, save in between): `:ignored` before the change,
  `:attested` with the first group credited after. The recheck also confirmed: no loss on the
  held-then-full-undo path (an early attestation is credited when the group is recorded, before
  any undo); restore replays `{:attest, group, actor}` by the recorded group id, so the new order
  can't make restore differ from live; the older of two fully undone groups is still not
  attestable (ADR-0032's "only the newest group"; now said so in the docs).
- **Documented, not changed:** slice 1's default runs use smaller inputs than the loops they
  replaced (lists capped at the generation size, ≤100 at 100 runs); ADR-0044's verify-pass
  amendment states the numbers.

**Automated.** `mix test` → **1312 tests + 18 properties + 118 doctests, 0 failures**, twice
(14.8 s, 15.1 s, after the recheck's fix). The 18 properties take ~171 ms together at 100 runs.
All 18 at 10,000 runs, seeds 31 and 32 (before the recheck) and 51 (after): 0 failures. `mix compile --warnings-as-errors --force` clean in dev and test. Every
planted bug above was reverted (`git checkout` of the file, or the saved copy for
`history.ex`); `git status` shows only the intended changes.

**Not tested / deferred:** BUG-9's fix; a fully undone group whose attestation is held *and*
spooled (the fast-forward path is unchanged; the late path now credits it); the ledger loop
(still seeded); ADR-0044 §8.4.

### 2026-11-09 — BUG-9: an attestation credits a checkpoint's lines (ADR-0032, ADR-0044)

At the maintainer's word, relayed by session geex-d3: fix BUG-9 (found by geex-d3's verify pass,
logged in `b312b57`), test it, and hand it back for an adversarial verify before committing.

- **Fix** (`lib/geex/history.ex`): `History.attest/3` also relabels `base_blame`, the blame a
  compacted ledger's checkpoint carries for the commands it folded in, so the blame an undo
  rebuilds from it keeps the group's lines credited. The doc says so; ADR-0032's 2026-11-09
  amendment ("what crediting does") too.
- **Example test** (`history_test.exs`, bugs.md's repro): `from_checkpoint` with group 7's two
  lines in the checkpoint blame, a group-7 command on line 1, attest, then an insert and its
  undo: the blame stays `[{agent, 7}, {agent, 7}]`, `base_blame` likewise, `unattested?` false.
  Before the fix it failed at the assertion after the undo: line 0 was `{:external, 7}`.
- **A property through the real compaction** (`history_test.exs`): a multi-hunk group after an
  earlier one, up to three typed edits, then `Ledger.Compact.entries` → `Codec.encode` →
  `Restore.restore` (as `mix geex.ledger compact` does), `Compact.check` against the live
  history, and, while the group is attestable, any undo/redo sequence: attesting then stepping
  equals stepping then attesting (the whole `History` value), and every line the group wrote is
  the agent's. `keep` aims at splitting the group three times in four; a probe counted the
  bug-relevant case (a split group, attestable, with an undo among the steps) in 48–50% of runs
  (14–16% before the aim).
- **Planted bugs, each reverted** (from a saved copy of the fixed file): the fix removed fails
  the property on 10 seeds in 10 and the example test always; relabelling the whole checkpoint
  blame (crediting too much) fails on 5 seeds in 5, caught by the commutation law (the "group's
  lines are the agent's" check alone would not have caught it).
- **Both orders are generated.** The law's right-hand side undoes first and attests second, so
  "every kept command undone, then the attestation" is covered: geex-d3 planted `attest/3`
  skipping the redo stack when none of the group is applied, and the property failed on 5 seeds
  in 5, shrunk to steps `[:undo]` (the one kept command undone).

**geex-d3's verify** (before this commit): the fix is correct and complete (undo is the only
place that rebuilds blame from `base_blame`; a checkpoint's group ids are all below `next_group`,
so relabelling it can't touch another group; `Compact.entries` replays from `base_blame`, so the
fix also keeps a second compaction from being refused); the whole-struct comparison is sound
(`attest/3` touches only commands, redo, blame and base_blame); suite green twice and the 8
attestation and history properties at 10,000 runs, seed 71. Its wording fixes are in: the
property's comment and BUG-9's entry now say a compaction folding **every** command of a group
drops its stamp, so a late attestation for it is lost even for the newest write (older than
this fix; close, compact, reopen, then the attestation).

**Automated.** `mix test` → **1313 tests + 19 properties + 118 doctests, 0 failures**, twice
(15.0 s, 19.1 s; the second under load, the same counts). The 19 properties take ~265 ms together
at 100 runs (the new one ~30 ms). The attestation and history properties (history, attest,
spool, blame: 8) at 10,000 runs, seeds 61 and 62: 0 failures. `mix compile --warnings-as-errors
--force` clean in dev and test.

**Not tested / deferred:** a fully folded group stays unattestable (the known limit above, not
fixed); a second compaction after such an attestation (reasoned from the code by geex-d3, not
run); the ledger loop (still seeded).

### 2026-11-09 — editor comfort: the maintainer's list (roadmap item 18; ADR-0038, 0019, 0026, 0027, 0029, 0031, 0040)

Built on the branch `editor-comfort` (worktree `~/geex-comfort`), uncommitted, rebased onto main at
5ec166b (the stream session's BUG-9 commit; conflicts in `bugs.md`, `history_test.exs` and
`width_test.exs`, both sides kept).

**Hand-verified in tmux** (private socket, `XDG_STATE_HOME` and `XDG_CONFIG_HOME` in a scratch
dir, 100 × 30, the worktree's build through `mix run --no-start`):
- **18.1:** `Alt+H` + five `Alt+D` then Delete took `hello` and left one `[+]`; `Alt+Z` gave it
  back. A mouse drag over `hello` (raw SGR press, drag, release) then Delete deleted it: the
  maintainer's case.
- **18.2:** Space then Backspace: `[+]` came and went.
- **18.3:** `! ls`: the output pane's title row drew `⠛⠛`; dragging it moved the band's top from
  row 21 to row 15.
- **18.4:** `nn.txt` (no final newline) saved with Ctrl-O ends in `\n` on disk (`od -c`); no
  `[+]` after.
- **18.5:** ten tabs at 100 columns: `‹5` at the left; the wheel up over the bar gave `‹2 … 3›`,
  down `‹3 … 2›`; `Alt+.` (wrapping to tab 1) followed it back to the start, `5›`.
- **18.6:** `Alt+Y`'s tabs read `Languages Themes Keys Commands General`; Commands lists every
  command with its usage and aliases; typing `exit` puts `quit, exit` first.
- **18.7:** a Go file indented with tabs drew 2 columns a tab, the hardware cursor after the tab
  at the column the status line names; General's Tab size Enter → 4: tabs 4 wide,
  `{"tab_size":4}` in settings.json, Tab inserted 4 spaces.
- **18.8:** `M-Right` / `M-A` moved the tree's edge 24 → 28 → 24 columns; `M-Down`, `M-W`,
  `M-Up` moved the edits band 2 rows a press; `M-Left` twice in the right half of a side-by-side
  split moved its divider (ratio 0.5 → 0.399); lower-case `M-d` still moved the cursor.
- **18.9:** `geex FILE` kept only sizes (`{"tree_w":25,"edits_h":17,…,"tabs":[]}`, `0600`);
  `geex DIR` then took those sizes, and its split, ten tabs and cursor (pane 2's `f3.txt` at 2:1)
  were kept within the 2 s tick; after Ctrl-X, `geex DIR` and a bare `geex` started inside the
  project each brought back the same split, tabs (`6›`), current pane, cursor, tree width and band
  height, with no scratch tab. The new, never-saved `m.go.txt` was left out. `geex.log`: no
  error.

**Automated.** New: `test/geex/loop/comfort_test.exs` (21 through the loop's `handle_info/2`:
typing over a selection, `[+]`, the final newline, the tab bar's marks, wheel and mark clicks,
the tab size, keyboard resizing), `test/geex/last_session_test.exs` (9 + doctests: encode,
decode, rebuild, the file, sizes only, the loop's restore and tick, `geex DIR` / `geex FILE`
startup), the dirty property (`history_test.exs`: after any generated transition, `dirty` is
whether the text differs from `synced`), the width properties extended with a generated tab size
(the model, the cursor, the painter), the catalog's coverage test (every word in the parser's
source is a command's name or alias), and examples in the parser, settings, resize and panes
tests. Changed on purpose: `panes_test.exs`'s tree test (`Alt+Shift+A` now resizes, as decided)
and `width_test.exs`'s two properties from slice 3, whose model drew a tab zero wide (BUG-10).
`mix test` → **1353 tests + 20 properties + 126 doctests, 0 failures**, twice;
`GEEX_PROPERTY_RUNS=10000 mix test --only property` → 20 properties, 0 failures;
`mix compile --warnings-as-errors --force` clean in dev and test.

**Not tested / deferred:** a real tab from the Tab key (the maintainer's `Alt+Tab` can't arrive;
the options are with the maintainer); Tab over a selection (indenting it, undecided); tabs in the
markdown preview's code blocks; restoring preview tabs; session saves after a SIGTERM land within
the 2 s tick, not at the signal; Windows Terminal's own `Alt+arrow` bindings (whether it passes
them through without its panes) — tmux only here; the frame-cost guard ran in the suite, not
measured by hand with tabs.

### 2026-11-09 — editor comfort: geex-d3's review answered (roadmap item 18)

geex-d3's adversarial verify of the branch found seven defects and three gaps, each run; all
fixed here, still uncommitted on `editor-comfort`:
1. **18.4, a clean buffer whose file changed merged with conflict markers on Ctrl-O** (the newline
   went in before the save caught up). Now `Buffer.save/2` takes `final_newline:` and makes the
   insert inside the buffer, in the same step as the write, after `Reconcile.save/2`'s catch-up.
2. **18.4, a failed save left the newline in the buffer.** It is kept only if the write succeeds:
   read-only, no path and behind leave the buffer as it was.
3. **18.4, a bare LF on a CRLF file, and an untouched file rewritten.** The break is the file's
   own; only a buffer with unsaved edits gets one (whether that and the default suit the
   maintainer is with the maintainer).
4. **18.9, a failed session write was never retried.** One writer process per loop, in order; a
   session counts as kept only when the writer says so; a quit always writes and waits.
5. **18.9, a sizes-only write replaced a session it couldn't read.** Left alone now
   (`{:error, :unreadable}`); the sizes alone are written only when there is no file.
6. **18.7, the horizontal scroll bar's mouse handling measured tabs at 2.** `ScrollBar.layout/4`
   takes the tab size; `max_line_width/2`, `Mouse.text_pos/5` and it have no default, so the
   compiler finds a caller that forgets it.
7. **18.2, a revert back to the saved text kept `[+]`.** `History.group/3` without a baseline
   recomputes `dirty` too.
8. **18.5, an old tab-bar scroll came back** after leaving the tab and returning: showing a tab
   drops the scroll.
9. **18.5, a `0›` mark that counted nothing**, and marks overlapping in narrow bars: neither now.
10. **18.7, nothing pinned the loop's tab-size threading.** A loop-level test at tab size 4
    through `handle_info/2`: the frame, the bar, a click, a drag, a drag's auto-scroll, the
    wheel, a scroll-bar press, grid goto and copy.

Also from the review: the hardware cursor is hidden left of the text (a held scroll could put it
over the gutter); session paths must be absolute; the writer logs a failure once
(`geex session: …`), fsyncs and closes on every path; a `geex FILE` instance writes only when the
sizes change; stale arities and docs; Keymap's doctests now run; the parser's type names the Alt
arrows; the tree's resize test measures the edge.

**Planted bugs, each reverted:** the old `group/3` dirty rule fails the new example test and the
dirty property (at 5,000 runs; the property's transitions now include deletes and reverts). Each
of the loop's tab-size sites set to 2, one at a time, fails the threading test, except
`drag_to/2`'s first `text_pos`, whose position is discarded (only its edge, from geometry, is
used). The painter counting stops from the screen column fails the painter property, which now
generates the gutter width and the horizontal scroll.

**Hand-verified in tmux** (scratch XDG dirs): a clean `x\ny` whose file became `x\nz` on disk,
then Ctrl-O: the buffer reads `x\nz`, the disk is `x\nz` (no line break added, no markers); `a\r\nb`
edited and saved ends `\r\n`. `geex.log`: no error.

**Automated.** `mix test` → **1366 tests + 21 properties + 129 doctests, 0 failures**, twice;
`GEEX_PROPERTY_RUNS=10000 mix test --only property` → 21 properties, 0 failures (new: encode,
JSON and decode give back the panes); `mix compile --warnings-as-errors --force` clean in dev and
test.

**Not tested / deferred (decided):** a lock on the session file (a `geex FILE` and a project
instance at once can lose one's write until its next change; stated in ADR-0038's amendment);
SIGTERM keeps the session as last kept, at most 2 s old (`Geex.CLI.Signals` says so); restored
files open one after another at startup, as `geex a b c`'s do; `max_line_width/2` on a tab-heavy
file costs more per frame than before (geex-d3 measured 29.7 ms against 20.1 ms on a 400 KB TSV
at tab size 8), not optimized; a held hscroll isn't clamped when the tab size shrinks (the next key
releases it); urxvt and old tmux send Alt+arrow as `ESC ESC [ A`, not read. Reported by the
review from reading, not reproduced here: in grid mode the ruler row may put a click one line
low (`Mouse.text_pos/5` doesn't know the ruler), older than this branch.

### 2026-11-09 — editor comfort: the maintainer's two answers, and geex-d3's last pass (roadmap item 18)

The maintainer's answers (relayed by session geex-d3): **the final newline is off by default and,
on, applies to every save**, edited or not ("many companies want the newline at the end as
their standard"); **Tab follows the file, Shift+Tab forces a tab**. Built, still uncommitted on
`editor-comfort`:
- **18.4:** `final_newline` defaults to false (the loop, `apply_settings/2`, the General row);
  `Buffer.save/2` drops its "unsaved edits" condition; still made after the catch-up and kept only
  with a successful write. geex-d3's new bug: a text ending in a bare `\r` (a CRLF file whose last
  break lost its `\n`) got `\r\r\n`; now just `\n`.
- **18.7:** `Keymap.indent_style/1` (pure): the first 1000 lines' indented ones vote, tab-led
  against space-led, blank ones don't count, a tie or none is spaces. Tab inserts `\t` in a
  `:tabs` file, else the tab size's spaces; Shift+Tab (`ESC [ Z`, now `{:key, :shift_tab}`)
  always `\t`. A pasted tab arrives as the Tab key, so in a tab-indented file it now stays a tab
  (in a space-indented one it still becomes spaces).
- geex-d3's nits: the session writer monitors its loop and stops with it (no idle writer left per
  loop restart); `{:geex_open_tabs, …}` drops a tab-bar scroll as `Panes` does.

**Hand-verified in tmux** (scratch XDG dirs, no settings.json): in `tab.go` (tab-indented) Tab
inserted `\t`, and Ctrl-O left the file with no final newline (off by default); in `sp.rb`
(space-indented) Tab inserted 2 spaces and Shift+Tab (`BTab`) a `\t` (`od -c`). `geex.log`: no
error.

**Automated.** New: the indent-style property (the majority law over generated tab-led,
space-led, unindented and blank lines) and its 1000-line bound, the parser's `ESC [ Z`, Tab and
Shift+Tab through the loop (and harmless in the tree, the edits pane, the settings view and the
minibuffer), the final-newline tests reworked for off by default and every save (an untouched
file gets one; the bare-CR case; a clean buffer whose file changed catches up, then gets it).
`mix test` → **1370 tests + 22 properties + 130 doctests, 0 failures**, twice;
`GEEX_PROPERTY_RUNS=10000 mix test --only property` → 22 properties, 0 failures;
`mix compile --warnings-as-errors --force` clean in dev and test.

**Not tested / deferred:** Shift+Tab over a selection (like Tab, it doesn't replace it;
indenting a selection is undecided); terminals that send Shift+Tab other than `ESC [ Z`; with no
left mark when the bar is too narrow for marks, the hidden tabs at the left have no count
(geex-d3's note, accepted for panes that narrow).

### 2026-11-09 — typing assists: pairs closed as you type them, the indent kept on Enter (roadmap item 19, ADR-0045)

Built on the branch `editor-assist` (worktree `~/geex-comfort`, from main at c3f6f58),
uncommitted. `Keymap.autoclose/3`, `unpair/2`, `wrap_closer/1`, `newline/3` and `dedent/3`, pure;
the loop asks them while `auto_close` / `auto_indent` are on (both on by default, two General
rows, two `settings.json` keys); each edit one command.

**Hand-verified in tmux** (scratch XDG dirs, an empty `as.js`): typing `function f(a) {` gave
`function f(a) {}` (the `(` paired, `)` stepped over its twin, `{` paired); Enter between the
braces gave three lines, the cursor indented 2 and `}` on its own line; `return "hi` gave
`return "hi"` with the cursor before the closing quote (status `2:13`); the saved file read so
(`od -c`). `geex.log`: no error.

**Automated.** New: `test/geex/loop/assist_test.exs` (10 through `handle_info/2`: pairing,
stepping over, one `Alt+Z`, no pair before a word or after a letter, a quote pair and a fence of
three backticks, Backspace on an empty pair, wrapping a selection twice, off; Enter's indent, an
opener, a pair opening up, a whitespace-only line cleared, Backspace by a level, a tab-indented
file, off; the settings), Keymap doctests, and two properties: an auto-closed pair and Backspace
undo each other; Enter adds only whitespace and keeps the indent before the cursor. The second
found, at 10,000 runs, a combining accent right after an indent (`"    ́aaaa"`): it joins the
last space into a grapheme that isn't whitespace. The code counted it right by luck; the indent
is now counted by grapheme in both the code and the property, and the shrunk case is an example
test. `mix test` → **1382 tests + 24 properties + 135 doctests, 0 failures**, twice;
`GEEX_PROPERTY_RUNS=10000 mix test --only property` → 24 properties, 0 failures;
`mix compile --warnings-as-errors --force` clean in dev and test.

**Found dogfooding, fixed in the slice: a paste was typed key by key.** `tmux paste-buffer` of
`if (x) {` / `  y("a");` / `}` came out with its indent doubled and an extra `}`. Now
`Geex.TerminalIO` turns on bracketed paste (mode 2004) and the parser reads a paste as one
`{:paste, text}`; the editor inserts it as it is (one edit, `\r` as `\n`, over a selection too),
the minibuffer its first line. Live: `tmux paste-buffer -p` of the same block into a fresh file
saved exactly `if (x) {\n  y("a");\n}\n`. Tests: the parser (whole, in pieces, flushed, invalid
UTF-8), the loop (as it is, one Alt+Z, over a selection, into the minibuffer). Totals after it:
**1385 tests + 24 properties + 136 doctests, 0 failures**.

**Indent with** (the maintainer's yes, built after): `Keymap.indent_with/3`, a General row
(follow the file / spaces / tabs, Enter steps, `indent_with` kept), for Tab and Enter; Go,
`.tsv`, `.gitconfig` and `.gitmodules` get tabs by kind when following; a Makefile (`Makefile`,
`GNUmakefile`, `.mk` …) always. Tests: the kinds against each setting, Tab and Enter in a new
Makefile, Go file and Python file, the setting forcing either way with a Makefile kept, the
settings cycle and `settings.json`. Live: typing `all:`, Enter and `echo hi` in an empty
`Makefile` saved `all:\n\techo hi` (`od -c`: Enter's level after `:` is a tab there). Final
totals: **1390 tests + 24 properties + 137 doctests, 0 failures**, twice;
`GEEX_PROPERTY_RUNS=10000 mix test --only property` → 24 properties, 0 failures;
`mix compile --warnings-as-errors --force` clean in dev and test.

**Not tested / deferred:** indent from the syntax tree (ADR-0045 §5); reading `.editorconfig`; Enter over a selection
(a bare line break); a typed closer dedenting its line; terminals without bracketed paste (a
paste is typed, assists and all); the minibuffer has no assists; Windows Terminal's paste
checked only through tmux.

### 2026-11-09 — typing assists: geex-d3's review answered (roadmap item 19, ADR-0045, ADR-0026, BUG-11)

Session geex-d3's adversarial review of the branch found 13 problems, each run; all fixed here,
still uncommitted on `editor-assist`. The maintainer decided the two design points ("yes do what
vscode does and yes fix #7 bug"):
1. **Quotes paired where they close a string** (`print(f"{x}")` → `…")")`): a quote doesn't pair
   after an odd number of unescaped copies of it on the line, nor after a closer or an accented
   letter; `'` doesn't pair in prose, Rust, OCaml or the Lisps.
2. **Step-over swallowed closers the text needed**: VS Code's "auto" rule. The loop tracks the
   pairs geex closed (`Keymap.track/4`, `closers` in the loop's state with the buffer and its
   `seq`); only those are stepped over or deleted whole by Backspace.
3. **CRLF**: a line's `\r` is its end (pairs close there, the cursor after it counts as the end,
   an indent-only line is cleared), and every break the assists insert is the file's own.
4. **A multi-line wrap re-blamed the lines between**: across lines it is two inserts now.
5. **Alt+H then a closer moved and extended the selection**: no step-over while a selection is
   live.
6. **Paste**: (a) the minibuffer takes a paste in one insert, capped at 4096 graphemes (20k
   graphemes took 13.9 s before); (b) `Geex.Input.Paste` gathers a split paste, searching only the
   new bytes (16 MB was ~50 s of dead input before); (c) its line breaks follow the file.
7. **BUG-11, input deaf after a byte that isn't UTF-8** (older than the branch): `TerminalIO`
   answers `:prim_tty`'s handshake as `user_drv` does.
8. **`:` indented in every file**: only Python, YAML and Makefiles (`Keymap.kind_opts/1`).
9. **Test gaps**: `Geex.Gen.code_fragment/1` (weighted toward brackets, quotes and colons), the
   Enter property's oracle is the line's construction now, examples on indented lines.
The review's smaller items, taken: past 1 MB a paste is handed on in pieces, never typed; a
stalled paste ends after 3 s; control characters dropped from a paste (not tabs or breaks); a
pasted combining mark doesn't move the cursor too far (shared with `Alt+V`); a paste into a
preview says why it's refused; the settings search takes a paste; `paste?/1`'s doctest escaped;
quotes after combining marks; no auto-indent in `.tsv`/`.csv`; more Makefile names
(`BSDmakefile`, `Makefile.am`/`.in`, `.mk.in`); a key reads the text only up to its line; the wrap
sets the goal column; Backspace keeps a hand-typed pair's closer; a form feed isn't indent.

**Planted bugs, each reverted:** the opener's level without the line's indent (`inner = unit`,
the review's plant) fails 2; the tracking not shifting on inserts fails 4 (the tracking property
among them); dropping the odd-quote rule fails 2.

**Hand-verified in tmux** (scratch XDG dirs): BUG-11: `x`, `send-keys -H ff`, `y` showed `xÿy`, and
Ctrl-Q quit (before: deaf); typing `print(f"{x}")` in a `.py` saved exactly that; a 1,982,000-byte
paste (`paste-buffer -p`) showed in 0.21 s and saved byte for byte; `geex.log`: no error.

**Automated.** New: `test/geex/input/paste_test.exs` (split at every byte through ESC, NUL, CRLF,
é and the end marker; random reads as a property; the 1 MB hand-on; a stalled end; the unicode
handshake driven with a stub), the tracking property (every tracked pair sits on a real opener
and closer around the cursor, over generated typing, Backspace and moves), the review's cases
through `handle_info/2` in `assist_test.exs`, and Keymap examples (CRLF, quotes, kinds).
`mix test` → **1409 tests + 26 properties + 143 doctests, 0 failures**, twice;
`GEEX_PROPERTY_RUNS=10000 mix test --only property` → 26 properties, 0 failures;
`mix compile --warnings-as-errors --force` clean in dev and test.

**Not tested / deferred:** a paste that stalls past 3 s keeps the rest as keys (assists and all);
a broken terminal's unended paste swallows 3 s of keys; mode 2004 left on after a halt (as the
mouse modes are); `'` in other languages where it isn't a quote; Enter over a selection; indent
from the syntax tree.

### 2026-11-09 — typing assists: geex-d3's re-verify answered (roadmap item 19, ADR-0045, ADR-0026)

The re-verify confirmed the first list fixed and BUG-11 and paste working live, and found five
more in the closer tracking, each run with the buffer's change notifications delivered as the
live loop gets them (no test did that before). All fixed, still uncommitted on `editor-assist`:
1. **Keys arriving together double-closed** (`(` and `x` in one read, then `)` → `f(x))`): each
   key's own notification, behind the queued keys, dropped the pairs. The tracked pairs are now
   checked against the buffer's version when each key arrives (`fresh_closers/2`, from the
   session snapshot the key reads anyway), never on notifications.
2. **A wrap's selection was cleared by its own notification**: the loop remembers the versions
   its own edits made (`own_edits`), and a notification up to its newest one clears nothing.
3. **A quote inside the other kind of string was counted** (`x = "it's" + '` didn't pair):
   string state is read across all three quotes, a backslash in a string escaping what follows.
4. **CRLF: End put the cursor after the `\r`**, so a paste or a wrap wrote past it: End, Right,
   the vertical moves, a click past the end and the session's clamp stop before a trailing `\r`.
   That also fixes Backspace and Delete joining CRLF lines (they left a stray `\r`, older than
   the branch); Enter with auto-indent off, and over a selection, inserts the file's break.
5. **A save between keys dropped the pairs**: actions that change neither text nor cursor keep
   them.
Lower items taken: `` ` `` doesn't pair in the Lisps, OCaml or LaTeX, nor `'` in F#, SML, Haskell
or LaTeX; `:` ending a `#` comment doesn't indent; `Makefile.toml` isn't a Makefile; ADR-0045's
cost claim and its See arities corrected. Accepted as limits (ADR-0045): mixed line endings, a
lone combining mark inside a pair, a >1 MB minibuffer paste, a click keeping pairs.

**Tests.** `assist_test.exs`'s keys now deliver the notifications they cause (`flush/1`), and a
`burst/2` queues keys before them; new cases for each finding, moving inside a pair and out, and
an agent's change whose notice comes late. A new property: a pair geex closed, filled, the cursor
moved about inside and back, still steps over. **Planted, each reverted:** a move forgetting
every pair fails 2 (the review's plant: before, 0); no version check at the key fails 1; dropping
pairs on notifications again (the original #1) fails 1.

**Hand-verified in tmux** (scratch XDG dirs): `f(x) and g("a", [1, 2]) + {k: v}` sent in one write
(`send-keys -l`, the burst case) saved exactly that; in `foo\r\nbar`, End then a bracketed paste
of `X\nY` saved `fooX\r\nY\r\nbar` (`od -c`). `geex.log`: no error.

**Automated.** `mix test` → **1417 tests + 27 properties + 143 doctests, 0 failures**, twice;
`GEEX_PROPERTY_RUNS=10000 mix test --only property` → 27 properties, 0 failures;
`mix compile --warnings-as-errors --force` clean in dev and test.

**Not tested / deferred:** as the entry before, and ADR-0045's known limits.

geex-d3's third pass (seed 131, notifications delivered, live in tmux): all good. Its one optional
note, taken: a line's end trims only the line ending's `\r` (`String.replace_suffix/3`, in
`Keymap`, `Session`'s clamp and `Mouse.text_pos/5`), so on `a\r\r\nb` End stops at `{0, 2}`, before
the last one only; an example test pins it. Re-run after it: see the totals just below.
Totals after it: **1418 tests + 27 properties + 143 doctests, 0 failures**, twice;
`GEEX_PROPERTY_RUNS=10000 mix test --only property` → 27 properties, 0 failures;
`mix compile --warnings-as-errors --force` clean in dev and test.

### 2026-11-09 — 0.5.0 (ADR-0041)

At the maintainer's word ("lets release"), once roadmap items 17–19 were on main and pushed
(`b8c0152`, CI green): `@version` 0.5.0, cut by session geex-d3. Since 0.4.0:
- property tests with StreamData over the pure core (ADR-0044, roadmap item 17), which found
  BUG-8 (an attestation missed a group's undone hunks) and, in a verify pass, BUG-9 (a checkpoint's
  blame not relabelled); both fixed;
- the maintainer's editor-comfort list (roadmap item 18, merged as `c3f6f58`): typing over a
  selection, `[+]` that follows the text, the output pane's handle, an optional final newline on
  save, a scrolling tab bar, `Alt+Y`'s Commands tab, tab stops (BUG-10), resizing from the
  keyboard, and the last session brought back;
- typing assists (ADR-0045, roadmap item 19, merged as `b8c0152`): pairs closed as you type them
  (VS Code's rule for stepping over), Enter keeping the indent, "Indent with", Shift+Tab for a
  real tab, bracketed paste, and BUG-11 (input deaf after a byte that isn't UTF-8);
- `tree_sitter_wasm` stays at its pin (`89a8723`, pushed), the catalog at `catalog-v3`.

**1418 tests + 27 properties + 143 doctests, 0 failures**, twice (17.8 s, 15.2 s);
`GEEX_PROPERTY_RUNS=10000 mix test --only property --seed 141` → 27 properties, 0 failures;
`mix compile --warnings-as-errors --force` clean in dev and test.

**Not tested yet:** the v0.5.0 tag's release run, its builds' smoke, the publish and the
post-release smoke (followed below when they run); `geex self update` from 0.4.0 on the
maintainer's machine.

**0.5.0, the same night: released.** The v0.5.0 tag (on `6c21d9d`, after main CI went green on
it) started release run 42759818048: the four builds (darwin-arm64 on macos-15, darwin-x64 on
macos-15-intel, linux-x64 and linux-arm64 on ubuntu-22.04) each passed their smoke, the publish
succeeded at 05:20 UTC, and all six post-release smoke runners (ubuntu-22.04, 24.04, both arm,
macos-15, macos-15-intel) passed. `releases/latest` is v0.5.0. Tarballs: 13.5 MB (darwin-arm64),
13.9 MB (darwin-x64), 15.5 MB (linux-arm64), 15.6 MB (linux-x64), the same as 0.4.0's to the
tenth. Still not run: the maintainer's `geex self update` from 0.4.0.

### 2026-11-10 — Shift+Tab inserts the other kind of indent (ADR-0026's amendment, roadmap item 19.5)

The maintainer's question, then word: Shift+Tab inserts whichever kind Tab doesn't, not always a
tab. `Keymap.other_indent/1`; the loop resolves Shift+Tab by ADR-0045 §3's rule, flipped.
Uncommitted on the branch `shift-tab-other`.

**Hand-verified in tmux** (scratch XDG dirs): in an empty `st.go`, Tab then Shift+Tab then `x`
saved `\t  x`; in an empty `st.py`, `  \tx` (`od -c`). `geex.log`: no error.

**Automated.** The old "Shift+Tab always a tab" case now reads "a tab where Tab doesn't"; a new
case: Shift+Tab inserts 4 spaces (tab size 4) in a new Go file, a Makefile, a tab-indented C
file and a Python file with `Indent with: tabs`; `other_indent/1`'s doctest. `mix test` →
**1419 tests + 27 properties + 144 doctests, 0 failures**, twice; `mix compile
--warnings-as-errors --force` clean.

**Not tested / deferred:** Shift+Tab as un-indent (rejected for now, ADR-0026's amendment);
indenting a selection.

### 2026-11-11 — `Alt+Shift+W/A/S/D` stop resizing (ADR-0026's amendment, roadmap item 20.1)

The maintainer, 2026-11-10: "lets remove alt+shift+wasd for resizing, alt arrow keys is enough".
`Keymap.resize_dir/1` keeps only Alt with an arrow; `Alt+Shift+W/A/S/D` move the cursor like their
lower case, and in the tree `Alt+Shift+A`/`D` are Left and Right again. Branch `named-keys`.

**Automated.** The resize test now drives `Alt+←`/`Alt+↑` only; a new case: `Alt+D`, `Alt+Shift+D`,
`Alt+Shift+A` move the cursor and leave the sizes alone; in the tree, `Alt+Shift+D` opens a
directory and the tree's width stays. `mix test` → **1419 tests + 27 properties + 144 doctests,
0 failures**.

**Not tested:** live, on its own (it rode the next entry's tmux run).

### 2026-11-11 — Every key runs a named command; the bindings are data (ADR-0047, roadmap item 20.2)

The maintainer's ask: every key gets a named command, typed in `Alt+M`, so keys can be remapped.
`Geex.Loop.Bindings` holds the default bindings; the loop translates a bound key into
`{:cmd, command}` as it arrives, and the keymap, the tree, the edits and output panes, the
preview, the minibuffer and the settings view match commands. 25 new catalog names; the key
help, the Commands tab (a keys column, searchable by key), the palette and the settings footer
read the keys from the bindings. Branch `named-keys`.

**Hand-verified in tmux** (scratch XDG dirs, the worktree's build): `Alt+Y`'s Commands tab lists
each command with its keys (`up  Alt+W ↑`, `redo  Alt+Shift+Z`, `tab N  Alt+1 … Alt+9`), and
typing `alt+w` leaves only `up`; the Keys tab writes its rows from the bindings, and its footer
reads "← → or Alt+A Alt+D tabs · Esc or Alt+Y closes"; the palette shows `word forward  Alt+E ·
Move to the start of the next word.`, and picking it moved the cursor to 1:7; in the command
line `abc`, `Alt+A` twice then `X` gave `aXbc`; typed `line end` moved the cursor to 1:12.
`geex.log`: no error.

**Automated.** `bindings_test.exs`: properties (translating twice is translating once; a bound
key runs its command, the view's own keys, characters and pastes pass; Caps Lock: an unbound
Alt+Shift+letter runs Alt+letter's command, or arrives as it came), every pre-ADR key runs what
it ran, every bound command has a catalog name that parses to it and that the keymap runs (or
the loop's front takes), every label distinct, a key bound twice won't compile.
`named_keys_test.exs` (through the loop): typed motions, `newline` and `delete back` (one
history entry), `settings`, `palette`, `grid`, `resize left`, `stop` with nothing running, a
command picked from the palette; `Alt+A`/`Alt+D`/`Alt+W`/`Alt+S` in the command line; `Alt+R`/
`Alt+F` in the output pane and a preview; `up` moved to `Alt+I`: it runs in the editor, a picker, the tree and
the settings view, and `Alt+W` does nothing; the footer and the Commands tab show moved keys.
The keymap, settings, revert and hold tests give chords through the default bindings. Planted
bugs (no Caps Lock fallback; the minibuffer reading the raw ←) failed 5 tests. `mix test` →
**1443 tests + 30 properties + 151 doctests, 0 failures**, twice; `GEEX_PROPERTY_RUNS=10000 mix
test --only property` → 30 properties, 0 failures; `mix compile --warnings-as-errors --force`
clean.

**Not tested / deferred:** remapping itself (no user file yet, roadmap 20.3); about fifteen
notices still name a default key in their text; the preview's and the output pane's
`Alt+R`/`Alt+F` by hand (tested through the loop).

### 2026-11-11 — named keys: mod-verify's review, fixed; typed commands act on the editor (ADR-0047 §6)

Session mod-verify reviewed `named-keys` (a1f128c, 5ccc7fb). It ran a differential harness:
the same seeded key sequences through `Loop.handle_info` on main and on the branch, comparing a
snapshot after every key. That was 69k random steps plus 480 scripted key/state pairs: the confirm
prompt, an armed save, the output pane, a running `!`, the command line, grid, the palette, the
settings view, the tree, the edits pane and a preview. Every divergence was one ADR-0047 declares,
or the palette's longer list. Its findings, each fixed here:

- **Typed commands disagreed on focus.** With the tree focused, the older typed verbs acted on the
  editor's file and the new names on the tree. The maintainer's word, after the question: a typed
  or picked command acts on the file you were last in, whatever has focus, and focus stays. Only
  `settings`, `stop` and `resize …` follow the focus, as their keys do (§6 rewritten). This settles
  the typed `newline` in a panel too.
- **The palette no longer found a command by its key.** Main's descriptions had held "(Alt+K)".
  The palette and the Commands tab now match a query that is a whole key (`alt+k`, `Alt+5`,
  `ctrl+o`), first. Whole means `alt+s` is `down`, not `Alt+Shift+Z`
  (`Bindings.names_key?/3`).
- **The keymap resolved `indent` and `newline` itself** (two spaces, a bare `\n`), which a remapped
  chord would have hit. The loop alone turns these into their keys now, and a test binds Ctrl-T to
  `indent` with tab size 4.
- **Test gaps.** New: the Caps Lock fallback never goes from lower to upper case; every key's label,
  exactly; `bound_twice/1` against the defaults. The previous entry's "a key bound twice won't
  compile" was only a compile-time check, never exercised; this entry corrects it. The bindings
  generator now takes a random part of the defaults.
- **Docs.** ADR-0043's amendment (`Alt+R`/`Alt+F` in a preview), ADR-0038's index row, the
  roadmap's "Where we are", about twenty notices (not fifteen), and ADR-0028's wording. `catalog`
  now opens the palette, as §3 said it would.

Left as it is: `new line` (with a space) makes a file named `line`, as `new PATH` always has.

**Automated.** `mix test` → **1448 tests + 30 properties + 153 doctests, 0 failures**, twice;
`GEEX_PROPERTY_RUNS=10000 mix test --only property` → 30 properties, 0 failures; `mix compile
--warnings-as-errors --force` clean. It caught `dispatch_palette/2` clauses split by the new helper,
which `mix test` doesn't.

**Not tested:** mod-verify's harness rerun on these fixes, and a tmux run of the tree-focused typed
command (the loop test covers it).

### 2026-11-11 — named keys: mod-verify's second review, fixed (ADR-0047)

mod-verify re-ran its main-vs-branch harness on e1b9e02. The random walk and the scripted pairs
were byte-identical to the earlier run, and every typed and picked command matched its key under
§6. One regression: the palette and the Commands tab read a bare key's name as that key, so
`delete` + Enter ran `delete forward` (main asks to delete the file), and `tab`, `backspace`
indented and deleted. Fixed: only a chord (`alt+…`, `ctrl+…`) reads as a key; `alt+left` now
reads as `Alt+←`. `pane next` added to §6's commands that read the focus; the stale "never from a
typed verb" comments on grid and palette corrected; roadmap 20.3 notes that a chord bound to an
own command acts as its key only in the editor so far.

Tests added for the review's uncaught plants: typed and picked `stop` stopping a running `!`
(P8), the palette with the tree focused (P16), an unbound lower case not borrowing its Shift
chord's command (P1, pinned as an example), and bare key names in the palette and the Commands
tab. P8 and P16 re-planted here: each now fails its new test.

1453 tests + 30 properties + 153 doctests green twice; `GEEX_PROPERTY_RUNS=10000` green;
`mix compile --warnings-as-errors --force` clean. Not tested: no tmux pass for this change (it is
the palette's ordering, covered through the loop). Left: `enter` in the palette fuzzy-matches the
name `indent other` (letters in order), a ranking result of the longer list, not key search; the
palette's 14-column name runs into its keys (`delete forward`), as `theme terminal` did on main;
`alt+5` hands off to `tab ` rather than running tab 5.

### 2026-11-11 — the palette ranks names, then keys, then loose matches (ADR-0048)

Built on `palette-ranks`, from main at fd826d6, after the maintainer asked what `enter` in the
palette should pick ("the command the Enter key runs"). `Catalog.search/2` lists three bands: a
command whose name matches well (each query word starts a name word, in order), then the commands
of the key the query names (bare or a chord, `Bindings.named_command/3`), then every other match
by `Geex.Fuzzy` as before; the Commands tab uses the same. Found by its key, `tab N` is narrowed
to the tab that key shows and runs (`Catalog.narrow/2`). The palette's name column fits the
longest name listed. `newline` is named `line break` (alias `newline`).

Tests: a property for the bands (good names, then keyed, then the rest, each entry once, the set
equal to search/1 plus the keyed), with the rule written apart from the code; examples for
`enter`, `line e`, `sel al`, `delete`, `narrow/2`; through the loop: `delete` asks to delete the
file, `tab` edits nothing, `enter`/`backspace`/`home` run their key's command, `alt+1` runs tab 1,
`tab` still hands off, the Commands tab's first rows, and the drawn row `delete forward  Delete`.
Planted here, each caught: keys above names, no good-name band, no narrowing, the fixed 14
column.

Live in tmux (100×24, scratch XDG dirs): `delete f` lists `delete forward  Delete · …` with the
column fitted; `delete` lists the file command first and Enter asks "delete a.txt? (y/n)";
`enter` lists `line break  Enter` first and Enter breaks the line; `alt+3` lists `tab 3  Alt+3`;
Ctrl-X quits with the terminal restored.

1461 tests + 31 properties + 155 doctests green twice; `GEEX_PROPERTY_RUNS=10000` green;
`mix compile --warnings-as-errors --force` clean. Not tested: the Commands tab drawn live (its rows
are tested as values). Left: a query naming no key and matching no name well still picks the best
loose match.

### 2026-11-11 — palette ranks: mod-verify's review, fixed (ADR-0048)

mod-verify reviewed 0b3510c against main: the random walk and the scripted pairs byte-identical
to main, the §6 oracles identical but for the rename, and over 571 queries the palette's top pick
changed in 29, all declared or better (`lb` → `line break`). Two gaps fixed:

- The order within a band was unpinned (sorting by band alone changed 128 top picks and failed
  no test). Pinned by four examples where the catalog's order and the score disagree
  (`clipboard` → paste, `clear` → no, `create` → new, `character` → delete back) and by the band
  property, now also checking the score never rises within a band (`Geex.Fuzzy` as its oracle).
- On a terminal narrower than about 32 columns the name column is half the width and a longer
  name ran into its keys. A name is now clipped to leave one space; a test at 26 columns pins the
  cap and the clip.

Planted here, each caught: sort by band only, no clip, no cap. 1463 tests + 31 properties + 155
doctests green twice; `mix compile --warnings-as-errors --force` clean.

### 2026-11-11 — the default keys move to IJKL (ADR-0049)

Built on `ijkl-keys`, from main at abaa961, to the maintainer's layout: motion on the right hand
(`Alt+I/J/K/L`, `Alt+U`/`Alt+O` a word, `Alt+H`/`Alt+;` the line's ends), and the commands that
had keys there on the left hand by their letter (`Alt+A` select all, `Alt+B` palette, `Alt+F`
open, `Alt+W` close, `Alt+S` select, `Alt+R` revert, `Alt+D` fast-forward, `Alt+E` edits). The
parser reads `ESC ;` as `Alt+;`. `Alt+Q`/`Alt+Shift+Q` and `Alt+N`/`Alt+Shift+N` are kept for
find, unbound; `Alt+N` no longer clears a selection (Esc does).

The change is the defaults table, one parser clause and the notices that name a key ("behind
disk (Alt+D)", "no file (Alt+F opens one)", "close it with Alt+W", "Alt+S starts one", "Alt+T,
Alt+E", the tree watcher's). The tests pressed keys by chord: a script moved each old chord to
the new chord for the same command (and the key names in comments and titles), so each test
still checks what it checked; the slash shorthands (`Alt+W/S`) and the lowercase palette queries
(`alt+k` → `alt+w`) were fixed by hand. New: `ESC ;` parses as `Alt+;`, `;` in the bindings
property's generator, the defaults pinned by name, `Alt+Q` and `Alt+N` unbound.

Live in tmux (100×24 and 100×30, scratch XDG dirs, Alt+; sent as raw `ESC ;` since tmux reads `;`
as a separator): Alt+K, Alt+;, Alt+H, Alt+O, Alt+L, Alt+U, Alt+J and Alt+I each moved the cursor
as named; Alt+S, five Alt+L and Alt+C copied "hello", Esc, Alt+K, Alt+; and Alt+V pasted it at the
end of line 2; Alt+B opened the palette, Alt+F the finder; `Alt+Y`'s Keys tab listed every key in
its new place and its footer read "← → or Alt+J Alt+L tabs".

1464 tests + 31 properties + 155 doctests green twice; `GEEX_PROPERTY_RUNS=10000` green;
`mix compile --warnings-as-errors --force` clean. Not tested: a real macOS terminal's Option+;
(Ghostty's `macos-option-as-alt` decides it, as for every Alt key).

### 2026-11-11 — mod-verify's review of the IJKL keys: an SS3 needs its final byte; the notices pinned

mod-verify reviewed 041e40f by differential against main (each old key pressed as its new one:
60k random keys byte-identical, Alt+N aside, which Esc now covers wherever main's did
anything), fuzzed `Alt+;` (200k byte strings, nothing misread) and drove it in tmux. Nothing
blocking; three fixes:

- **Caps Lock + Alt+O typed text.** The parser took `ESC O` and any one byte as an SS3, so two
  Caps Lock Alt+O presses in one read (`ESC O ESC O`) typed an "O", and Alt+O then Down typed
  "[B" (mod-verify saw both in tmux). Main had the same clause, under the finder's key; ADR-0049
  puts word forward there, a key people hold. An SS3 now needs its final byte (`0x40–0x7E`, after
  any parameter bytes `0x30–0x3F`); otherwise `ESC O` is Alt+Shift+O and the rest is read again.
  `ESC O` and a letter in one read stays ambiguous.
- **The five notices that name a key are pinned**: a test checks each against the key the
  defaults bind to its command (pipe with no selection, the next pane with one pane, behind disk,
  an empty pane, deleting a file never saved). Each planted old key fails it.
- **Stale key text**: the dogfood skill's tmux cheat sheet, the orient skill's pointer (now
  `bindings.ex`), two roadmap lines, `Alt+N` meaning Alt+digit in two moduledocs and a test
  title, and ADR-0049's layout note (French AZERTY types `;` without Shift).

Live in tmux (100×24): `ESC O ESC O` sent in one write moved the cursor two words and typed
nothing; `ESC O ESC [ B` moved a word, then down. The file was unchanged. 1471 tests + 31
properties + 155 doctests green twice; `GEEX_PROPERTY_RUNS=10000` green; warnings-as-errors
clean. Not tested: a real Caps Lock on a macOS terminal.

### 2026-11-11 — Tab indents a selection, Shift+Tab un-indents, Alt+` the other kind (ADR-0050)

Built on `indent-keys` from main at 19d6d13, to the maintainer's word ("yes always, and alt+`
for the opposite"). Tab over a live selection indents every line it touches (an empty one aside,
a last line reached only at column 0 left out) and keeps the selection; Shift+Tab un-indents
those lines, or the cursor's line with none (a tab, or spaces back to the previous tab stop);
each is one recorded replace, one `Alt+Z`. `indent other` moves from Shift+Tab to `` Alt+` ``,
which the parser now reads; Shift+Tab's own command is the new `unindent` (aliases `outdent`,
`dedent`). The help lists the three keys.

New: `Keymap.selected_lines/1`, `shift_lines/3` and `shift_caret/2` (pure, with doctests) and a
property that indenting then un-indenting by the same kind gives the lines back (spaces only
from whole levels) and leaves the lines outside the range alone; `indent_lines_test.exs`
through the loop (12 tests: the selection kept and moved, column-0 ends, a Go file's tabs, CRLF,
nothing to take records nothing, typed `unindent`/`outdent`/`indent other`, `` Alt+` `` with and
without a selection and in the files whose Tab gives a tab); `` ESC ` `` parses; the defaults
pin `` Alt+` ``. Two comfort tests moved from Shift+Tab to `` Alt+` ``.

Live in tmux (100×24, scratch XDG dirs, `` Alt+` `` sent as raw `ESC ``): Alt+S and three Alt+K
from line 1 (to column 0 of line 4), then Tab indented lines 1 and 3 and left the empty line 2
and line 4 alone; Tab again, another level; Shift+Tab twice took both back, a third changed
nothing. With no selection, Shift+Tab took line 4's four spaces to two and the cursor moved with
them; `` Alt+` `` inserted a tab at the cursor and `Alt+Z` took it back. The palette's `unin`
listed `unindent` beside Shift+Tab.

1483 tests + 32 properties + 158 doctests green twice; `GEEX_PROPERTY_RUNS=10000` green;
`mix compile --warnings-as-errors --force` clean. Not tested: `` Alt+` `` on a layout where `` ` ``
is a dead key, or a macOS terminal.

### 2026-11-11 — mod-verify's review of ADR-0050: a no-op Shift+Tab keeps the closer; edge tests

mod-verify reviewed dc625b7: a differential against main (Shift+Tab pressed as `` Alt+` ``), a
model of ADR-0050 checked against `Keymap.shift_lines/3` over 20,000 cases (CRLF, multi-codepoint
graphemes, either caret order, tab sizes 1-8), 200k parser fuzz strings with `` ` ``, 21
planted bugs and a tmux run. Everything but the declared changes was byte-identical. Fixed:

- **A Shift+Tab that changed nothing dropped an auto-closed pair's closer**: "alpha(", Shift+Tab,
  ")" gave "alpha())". The loop cleared the tracked closers before knowing anything would
  change; now it leaves them, and an edit's new version drops them as any edit's does.
- **A blank line of only whitespace was indented**, gaining trailing whitespace; it is left alone
  now, as an empty one was (ADR-0050 §1 reworded).
- **Tests for what the suite didn't catch**: a backwards selection, é and an emoji on the last
  changed line (and in the property's generator), un-indenting at tab size 4, the goal column, a
  collapsed selection, the closer kept. The closer test fails with the bug planted back.
- ADR-0050 notes the desktops that take `` Alt+` `` (GNOME, KDE: one application's windows),
  that un-indent counts characters so mixed indent moves unevenly (VS Code measures width;
  left for later), and that undo after Tab drops the selection.

1490 tests + 32 properties + 158 doctests green twice; `GEEX_PROPERTY_RUNS=10000` green;
`mix compile --warnings-as-errors --force` clean.

### 2026-11-12 — ADR-0051: the panes on `Alt+<` and `Alt+>`, the preview on `Alt+P`, `indent other` on `Alt+1`, the digits free

Built on `indent-keys` at the maintainer's word: `Alt+>` the next pane and the new `pane prev` on
`Alt+<` (the parser reads `ESC <` and `ESC >`), `Alt+P` the markdown preview, `indent other` on
`Alt+1` (GNOME and KDE take `` Alt+` ``), `Alt+2` … `Alt+0` bound to nothing, `revert-call` on
`Alt+Shift+R`. The Keys tab hides a row whose commands have no key ("tab 1 to 9"); the edits
and output panes' titles name `Alt+>`.

Live-verified via tmux (120×30, a scratch project): `Alt+>` from the editor went to the edits
pane, then the tree, then back to the editor; `Alt+<` went the other way (tree, edits, editor).
`Alt+1` in `ab` inserted a tab (1:2 → 1:3), Tab then two spaces, `Alt+5` did nothing, and two
`Alt+Z`s gave `ab` back. `Alt+P` on `n.md` opened its preview beside it; `Alt+Shift+P` (falling
back to `Alt+P`) closed it. An outside write to `n.md` taken in with `Alt+D`, then
`Alt+Shift+R`: "reverted an outside writer's change (2 hunks)", the whole change at once.

1492 tests + 32 properties + 159 doctests green twice; `GEEX_PROPERTY_RUNS=10000` green;
`mix compile --warnings-as-errors --force` clean. Not tested: `Alt+<`/`Alt+>` on a layout where
`<` isn't Shift+`,` (German), or in a macOS terminal.

### 2026-11-12 — ADR-0050/0051 review fixes (mod-verify's review of f054a0a and 5d1b05a)

- **Tab then Shift+Tab didn't give a whitespace-only line back:** Tab left `"    "` alone but
  Shift+Tab took a level from it. Now neither touches a blank line, so the two always round-trip
  (ADR-0050 §1, §2). "Blank" is exactly spaces and tabs (and a CRLF's `\r`): a form feed or a
  no-break space is text. The property checks both directions; its generator takes `\f` and
  U+00A0; an example test pins mod-verify's probe.
- **Tests for plants the suite didn't catch**, each failing with its plant:
  - `Alt+<`, `Alt+>`, `pane prev` and `pane next` move out of a preview, never refused;
  - the preview's read-only notice and the edits and output panes' titles name the bound keys;
  - every key the defaults bind appears in a Keys tab row (it found Page Up/Down missing: added).
- `pane prev` and `pane next` take the aliases `previous pane` and `next pane`; the Keys row says
  "the previous pane, the next pane".
- Docs:
  - ADR-0051 amends ADR-0033 and notes Caps Lock turning `Alt+R` into `revert-call`, and one
    `Alt+Z` giving back one hunk of a `revert-call`;
  - amendment pointers in ADR-0031, 0033, 0039, 0042 and 0048, and the index;
  - the dogfood skill's tmux keys; the roadmap's stale "Alt + a digit" item; a backwards comment
    in `panes_test`.

Not changed: undoing a `revert-call` of several hunks as one step (noted in ADR-0051, for later).

1497 tests + 32 properties + 159 doctests green twice; `GEEX_PROPERTY_RUNS=10000` green;
`mix compile --warnings-as-errors --force` clean.

### 2026-11-12 — ADR-0052: the editing keys

Built on `editing-keys` (from `indent-keys`) at the maintainer's word: `Alt+2` `duplicate`,
`Alt+7`/`Alt+8`/`Alt+9` `select character`/`select word`/`select line`, `` Alt+\ `` `matching
bracket`, `Alt+/` `comment`, `Alt+Shift+I`/`K` `move up`/`move down`, and `Alt+Shift+J/L/U/O/H/;`
moving selected text along its line. Each edit is one recorded replace or insert on the shared
path. The parser reads `ESC \` (outside a string reply), `ESC /` and `ESC :`. Where there is no
text to move (the tree, the panes, the pickers, the settings view, the command line, a preview) a
move is its motion, so Caps Lock moves the highlight there as before; in the editor it moves
text (ADR-0052 §8). Six properties: moving lines there and back (endings stay put), duplicating
adds exactly the lines, commenting twice gives the lines back, moving selected text keeps it and
the line's graphemes (there and back), a bracket's pair's pair, a bigger selection holds the
smaller. A planted bug (a whole-line selection's end not following its lines) failed two loop
tests.

Decided while building, now in ADR-0052: a word for `Alt+8` and the word moves runs from space
to space, as the motions jump (the maintainer's call, after a first build that took letters,
digits and `_`); the comment marker comes from the file's name and
extension, as the typing assists read a file's kind, so no grammar need be installed; the
bracket search looks 10,000 lines each way; the empty line after a final line break isn't one to
swap a line with.

Live-verified via tmux (100×20, a scratch git project, `a.ex`): `Alt+;` then `Alt+8` on
`foo(bar, baz)` selected `baz`, `Alt+Shift+U` gave `foo(baz, bar)`; `Alt+/` gave
`# foo(baz, bar)` at the indent and `Alt+/` took it off; `Alt+Shift+K` moved the line below
`end`, `Alt+Shift+I` back; `Alt+2` copied it below, the cursor on the copy; `` Alt+\ `` went to
the `(` around the cursor, then to its `)`; `Alt+9` twice took in two lines; six `Alt+Z` gave the
file back.
That run was before words went space to space: `Alt+8` there now selects `baz)`, and the swap
gives `baz) foo(bar,`; the tests and the property check the new rule, not tmux.

1519 tests + 38 properties + 169 doctests green twice (1524 once rebased onto the ADR-0050/0051 review fixes); `GEEX_PROPERTY_RUNS=10000` green;
`mix compile --warnings-as-errors --force` clean. Not tested: a macOS terminal, a layout where `\`
or `/` needs AltGr, Caps Lock itself (a terminal sends it as Shift; the tests send the capital).

### 2026-11-12 — ADR-0052 review fixes (mod-verify's review of e78e271)

- **CRLF lines:** `Alt+8` took a CRLF line's `\r` into its last word, and `Alt+Shift+L`,
  `Alt+Shift+O` and `Alt+Shift+;` carried it into the line (saved as `" beta gamma\ralpha"`).
  `Keymap.line_tuple/2` now drops the `\r`, so no word, motion or move takes it. The move
  property's lines may end in `\r`, and the selection property checks a word ends by the line's
  last character; both fail with the bug planted back.
- **The bracket search** stops at 200,000 characters as well as 10,000 lines: a pair 2 MB away
  along one line took 1.1–1.3 s, now 38 ms (and isn't found). Far into such a line a press is
  still slow, as `Alt+O` on main is: BUG-12.
- **Comment on mixed indent:** the marker goes after the indent the lines share (where tabs and
  spaces part), so the markers line up and none lands inside another line's indent. A blank line
  is only spaces and tabs, as for Tab.
- **Moving to a line end keeps the spacing:** `  foo bar` with `foo` and `Alt+Shift+;` gives
  `  bar foo`, not `   barfoo`; text after the indent goes no farther.
- `.s` comments with `#` (GNU as), `.asm` with `;` (NASM).
- **Tests for plants the suite missed**, each failing with its plant: the bracket cap (lines and
  characters); Caps Lock in the output pane, the edits pane, the settings view and a preview; a
  backwards selection's direction after a sideways move; the `previous pane`/`next pane` aliases.
- The unreachable pane entries in `preview_verb?/1` and `verb/2`'s list are gone.
- ADR-0052 §4–§7 say the above; §6 states its one cost generally.

1530 tests + 38 properties + 169 doctests green twice; `GEEX_PROPERTY_RUNS=10000` green;
`mix compile --warnings-as-errors --force` clean. Live-verified via tmux (100×20): mod-verify's
reproduction, `alpha beta gamma` in a CRLF file, `Alt+8` on `alpha`, `Alt+Shift+;`, Ctrl-O: the
screen showed `beta gamma alpha` and the file on disk is `beta gamma alpha\r\nnext\r\n`.

### 2026-11-12 — ADR-0052 second review fixes (mod-verify's review of 4c8e2aa)

- **Sideways moves glued words when the selection carried its own space:** `Alt+S`, `Alt+O` on
  `bar` selects `bar `, and `Alt+Shift+O` gave `foo bazbar `. A word or line-end move now takes
  the selection's words and leaves spaces at its ends as gap: `foo baz bar`, the selection then
  the words alone. Only spaces after the text is the end already (`  foo  ` no longer turns its
  trailing spaces into indent). The move property trims the selection the same way; four example
  cases pin the moves.
- `.s` → `#` and `.asm` → `;` are tested.
- Not fixed: `` Alt+\ `` backward stops at a line longer than its remaining budget even with the
  pair at that line's end; written into ADR-0052 §4 and BUG-12 (the same windowed read).

1531 tests + 38 properties + 169 doctests green twice; `GEEX_PROPERTY_RUNS=10000` green;
`mix compile --warnings-as-errors --force` clean. Live-verified via tmux: `alpha beta gamma`,
`Alt+O`, `Alt+S`, `Alt+O` (selecting `beta `), `Alt+Shift+O` gave `alpha gamma beta`; `Alt+Z` gave
the line back.

### 2026-11-12 — Undo by step (ADR-0031's 2026-11-12 amendment)

Built on `save-undo` at the maintainer's word: `History.group/3` stamps each command it applies
with one step id (`meta.step`); `History.undo_step/1` and `redo_step/1` move a whole step (a
command applied alone is a step of one), and `Geex.Buffer`'s undo and redo use them, writing one
ledger `undo`/`redo` entry per command so every ledger replays through the single-command
`undo/1`/`redo/1` as before. A step advances the change clock once per command, so a replayed
ledger lands on the live history. The codec writes `step` when there is one and restore keeps it
(`History.group/4`'s `keep_steps:`); a group recorded before steps gets a fresh id as it replays.
After an undo the cursor goes to the step's topmost edit; a step of several says "undid N edits" /
"redid N edits".

- A property: with step-wise undo and redo, no step is ever split between the history and the
  redo stack; a step undone is the same history as that many single undos; undone then redone is
  the history it was (its clock aside). Fails with a half-step undo planted.
- Examples: a two-hunk fast-forward is one `Alt+Z` and one `Alt+Shift+Z` through the loop, with
  the notice and the cursor; typing stays one step per key; a `revert-call` of two hunks undone
  and redone in one step; a reopened file undoes an outside write in one step (two `undo` entries
  in the ledger); a ledger written before steps (steps stripped, one single undo appended)
  replays as it did, its remaining group undoing in one step.
- Five tests that pinned one command per undo now pin the step (buffer, hold, reconcile ×2,
  attest).

1537 tests + 39 properties + 170 doctests green twice; `GEEX_PROPERTY_RUNS=10000` green;
`mix compile --warnings-as-errors --force` clean.

### 2026-11-12 — Trim trailing whitespace on save (ADR-0054)

Built on `save-undo` at the maintainer's word: a General setting, "Trim whitespace"
(`trim_trailing_whitespace` in settings.json, on unless it says false); a save trims every line's
trailing spaces and tabs (before a CRLF's `\r`; a whitespace-only line becomes empty; a form feed
or a no-break space stays), except in Markdown, diffs and patches (`Keymap.trims_on_save?/1`).
The edits are made inside `Buffer.save/2` in the same step as the write, kept only if it succeeds:
one `:human` `Replace` per line, with the final newline, as one group, one undo step.

- Through the loop: trims and one `Alt+Z` gives them all back ("undid 4 edits"); blame marks only
  the trimmed line; CRLF, form feed and no-break space; each of `.md`, `.markdown`, `.mdx`,
  `.diff`, `.patch` kept; with the final newline on, one step; nothing to trim, no edit; the
  cursor past a trimmed end clamps to it; a failed save (read-only) leaves no edit; off writes the
  text as it is; settings.json's key read, and the General row turns it over and keeps it.
- The ledger: a trimming save with the final newline replays to the live history and undoes in
  one step after a reopen.

1549 tests + 39 properties + 171 doctests green twice; `GEEX_PROPERTY_RUNS=10000` green;
`mix compile --warnings-as-errors --force` clean.

### 2026-11-12 — `save-undo` review fixes (mod-verify's review of a974b34 and 3c71a21)

- **A reopen after undoing a big step timed out:** restore replayed each `undo` entry through
  `History.undo/1`, a full replay each (a step of 1,000: over 12 s; `Session.open_file` waits
  5 s). `Geex.Ledger.Restore` now folds a run of `undo` entries into one `History.undo_many/2`
  (one replay, the value that many single undos give: a new property). A reopen after undoing a
  1,000-hunk step: under 3 s bound, measured well under 1 s; 49.6 s with the fold planted away.
- **A big trimming save was quadratic** (one command per line, each costing the document: 20,000
  lines took 29 s and timed out), and applied the trims twice with the final newline on. The trim
  is now one replace from the first changed line to the last, applied once with the newline, a
  step of at most two. `Geex.Blame.step/4` keeps the writer of a line a same-line-count middle
  left equal (ADR-0032's 2026-11-12 amendment), so blame still marks only the trimmed lines, and
  Tab over a selection no longer marks a blank line between (ADR-0050 §3 amended). A 20,000-line
  trim save, its `Alt+Z` and the reopen after: each under its bound in `save_undo_perf_test`.
- **Compaction could keep half a step:** `Compact.entries` moves its cut back to a step boundary,
  keeping the step whole; a property (each kept step has all its commands; the check passes) and
  mod-verify's repro (a 3-hunk write, compact to 2, reopen: one `Alt+Z` gives all 3 back), which
  also needs the codec to write `step`.
- **A space joined to a Prepend character** (`x؀ `, `yൎ `) recorded an empty replace on every
  save: lines are trimmed by grapheme now, and a line left as it was makes no command.
- A codec round trip of a command with a step; stale docs in `meta.ex` and `history.ex`; ADR-0019's
  status separator; ADR-0054 §4 and ADR-0031's amendment say the above.

### 2026-11-12 — BUG-12: a long line read near the cursor (branch `long-lines`)

The word motions, `Alt+8`, the sideways moves and `` Alt+\ `` read a long line (over 4 KB) only
around the columns they need: an ASCII line by bytes, another with `String.split_at/2`; a read
that runs into the window's side runs again on the whole line. `` Alt+\ `` reads a long line
above the cursor's from its end, so a pair at the end of a 1 MB line is found.

Measured on one 2 MB ASCII line (`"ab, cd "` × 300,000), the cursor 10 from its end, in
`Keymap` (before → after): `Alt+O` 399 → 1 ms, `Alt+U` 384 → 1 ms, `Alt+8` 260 → 1 ms and again
309 → 1 ms, a word move 391 → 7 ms, a character move 407 → 2 ms, `` Alt+\ `` enclosing 659 →
31 ms; the pair at the end of a 1 MB line above the cursor's: not found → found in 0 ms. Through
`Loop.handle_info/2` the keys took 502–896 ms, now 6–48 ms.

Found measuring it, not fixed (doc/bugs.md): every repaint on that line takes about 2.3 s
(BUG-13: the paint places all 2.1 M graphemes), and a typed character about 1 s (the typing
assists read the line up to the cursor, BUG-12's remainder). On such a line the keys still feel
slow until BUG-13 is fixed.

Tests (`test/geex/loop/long_lines_test.exs`): three properties hold the windowed answers to
whole-line ones on generated lines over 4.5 KB (ASCII or not, CRLF, words and gaps longer than
the window) for the word motions and `Alt+8`, the moves, and a bracket's pair; timings on the
2 MB line (each key under 50 ms, the best of three); mod-verify's backward cases; a combining mark
just past an ASCII window, and a bracket a mark joins. Plants caught: the window's edge check
off, the word search's edge fallback off (either side), the byte after an ASCII window unchecked,
the bracket reads' ASCII checks one byte short.

1538 tests + 41 properties + 169 doctests green twice; `GEEX_PROPERTY_RUNS=10000` green (1 min 53 s:
the three long-line properties take most of it); `mix compile --warnings-as-errors --force`
clean. Live via tmux (100×20) on a file with one 2 MB line: End, then `Alt+U` moved the cursor
from 2:2100001 to 2:2099998, but the screen showed it 1.9 s after the key: the repaint, BUG-13.

### 2026-11-12 — BUG-12 and BUG-13: a long line costs its screen (branch `long-lines`)

At the maintainer's word, the rest of the long-line work on the same branch, before any commit:
the repaint (BUG-13) and typing (BUG-12's remainder). ADR-0035's 2026-11-12 amendment has the
decision.

- **The paint** draws, of each row, the graphemes from the first that draws into the horizontal
  scroll's column to the last that starts before the right edge (`Paint.visible_ranges/6`), and
  resolves and fetches the spans over those bytes only (`frame/11` takes a function of the
  ranges; the loop asks the reactor per range, ranges under 4 KB apart as one).
- **`Geex.Width.seek/3`** measures an ASCII run by its bytes; `Width.line/2`,
  `Width.col_at_display/3` and `Loop.cursor_xy/4` use it.
- **Typing:** `Keymap.autoclose/5` reads the characters either side of the cursor and the line
  before it only for a quote (ASCII by its quotes and backslashes); `newline/4`, `dedent/3`,
  `unpair/3` and the leading whitespace read near the cursor or from the line's start only as
  far as they need.
- **`Geex.Buffer.Doc`** cuts a line at a column by its bytes where it is ASCII up to there, else
  with `String.split_at/2`, for insert, delete, replace, slice and the byte offset.

Measured on one 2 MB ASCII line, the cursor 10 from its end, through `Loop.handle_info/2`
(before → after): a repaint 1.9–2.6 s → 11–13 ms; Alt+O 584 → 8 ms, Alt+U 528 → 8 ms, Alt+8
502 → 9 ms, `` Alt+\ `` 896 → 30 ms; `x` 961 → 11 ms, `(` 746 → 12 ms, `"` 676 → 12 ms, Enter
1,366 → 10 ms, Backspace 511 → 11 ms. Live via tmux (100×20) on that file, each key's change on
screen 33–69 ms after it (tmux's polling included): Alt+U, Alt+O, `x`, `y`, `(`, Backspace
(taking the pair), Enter, Backspace (joining the lines back).

Tests:
- `test/geex/highlight/paint_window_test.exs`: the windowed paint against the full paint as it
  was (`Geex.PaintReference`, test/support, the old `to_screen/10`), on rows with tabs, wide CJK,
  emoji, combining marks, control characters and `\r`, short and long, with random spans and
  selections, scrolled 0–300 columns, tab sizes 1–8; spans fetched by range paint as all of them
  do; `Width.seek/3` against a grapheme walk; a highlighted 2 MB line's colours at a scroll of
  2,000,004; a plain 2 MB line under 100 ms.
- `test/geex/buffer/doc_split_test.exs`: `Doc`'s insert, delete, replace, slice and byte offset
  against the grapheme lists, on rows where ASCII meets a combining mark at the column, long and
  short; an insert near the end of a 2 MB line under 20 ms.
- `test/geex/loop/long_line_loop_test.exs`: keys, typing and the repaint after each on the 2 MB
  line, a key under 50 ms and a repaint under 100 ms; a quote on a 2 MB line full of strings.
- Plants caught: the seek one column late, the ASCII run's display column off by one, a tab
  advancing a whole stop, the byte before a non-ASCII one taken into the ASCII run, `Doc`'s ASCII
  check one byte short. Not caught, both harmless: the paint's walk stopping a few columns past
  the edge (the screen clips them), and seeking from the column before the scroll (the same
  graphemes show).

Not changed: a non-ASCII long line still costs a walk up to the cursor (`Keymap`, `Doc`:
`String.split_at/2`, 40–80 ms at 2 MB) or up to the scroll (the paint, a grapheme at a time past
its ASCII runs); the comment toggle and Tab's indent read the line they rewrite.

1543 tests + 45 properties + 171 doctests green twice; `GEEX_PROPERTY_RUNS=10000` green (45
properties); `mix compile --warnings-as-errors --force` clean; the cassette green unregenerated.

### 2026-11-12 — `long-lines` review fixes (mod-verify's review of 9c718bd)

- **Non-ASCII text was about 50× slower than main** (a frame of a 1,000-line French file 511 ms,
  a typed key 524 ms, `Width.line` on a 1.5 MB "aé" line 66 s): `Width.seek/3` searched with the
  128 high bytes and the 33 control bytes as plain pattern lists, which `:binary.match/3` compiles
  again on every call, about twice a non-ASCII character. The patterns are now compiled once and
  kept in `:persistent_term` (`Geex.Ascii`, also used by `Doc` and `Keymap`), and a line is
  measured by its bytes only up to its first non-ASCII character, then walked a grapheme at a time
  as before, so non-ASCII text never costs more than it did.
- **The ranges property failed at 10,000 runs** (seed 718496): scrolled sideways, a span over two
  rows' windows was fetched twice, the copy after an equal-width span of another capture, and
  `styles/3`'s stable sort gave the copy the tie. Fetched spans are counted once (`Enum.uniq/1`,
  first occurrences); an example test pins it (fails without the fix); the property's spans come
  in start order, as the reactor's index answers.
- BUG-14 (Alt+Z after an MCP `edit` command) and BUG-15 (an invalid UTF-8 byte can crash a paint)
  recorded in doc/bugs.md, both older than this branch, not fixed here.

Measured in this session against a scratch checkout of main (4a04dcb), 1,000-line files at
100×30, the best of five (main → `long-lines`): ASCII frame 2.3 → 2.6 ms; French frame 13.1 →
7.2 ms, a typed key and its frame 4.5 → 3.8 ms; Japanese frame 11.1 → 11.8 ms, key 12.0 → 12.6
ms; `Width.line` on a 1.5 MB "aé" line 248 → 134 ms, on a 1.8 MB CJK line 209 → 107 ms. The first
cut (9c718bd) on the same probes: French frame 154 ms, the "aé" line 17 s.

Guards (`test/geex/loop/long_line_loop_test.exs`): a frame and a typed key on French and
Japanese 1,000-line files under 30 ms or five times the ASCII file's; `Width.line` on the 1.5 MB
"aé" and 1.8 MB CJK lines under 1 s. Both fail on 9c718bd's code (French frame 154 ms; the "aé"
line 17 s).

1546 tests + 46 properties + 174 doctests green twice (with `test/geex/ascii_test.exs`: the
compiled search against a byte scan); `GEEX_PROPERTY_RUNS=10000` green twice (seeds 507869,
86704), and the paint properties at 10,000 runs with mod-verify's seed 718496;
`mix compile --warnings-as-errors --force` clean. Live via tmux (100×20) on a 1,000-line French
file, at the end of line 11: `é`, `x`, `(`, Backspace (the pair), Enter, Backspace, Alt+U each
on screen 17–39 ms after the key (tmux's polling included).

### 2026-11-12 — BUG-14, BUG-15 and the compaction counts (branch `crash-fixes`)

Built at the maintainer's word, three fixes from mod-verify's reviews of `long-lines` and
`save-undo`:

- **BUG-14:** Alt+Z or Alt+Shift+Z after an MCP `edit` (search/replace blocks, no coordinates of
  its own) raised `FunctionClauseError` in `Loop.edit_start/1`. The buffer's undo/redo reply now
  carries where the text changed (`changed`, from `Footprint.between/2`), and the loop places the
  cursor there for any command it has no clause for: the start for an undo, the end for a redo.
  The MCP surface is untouched (ADR-0032). Tests through `Loop.handle_info/2`: an `Edit`
  dispatched, then Alt+Z (cursor at the change's start) and Alt+Shift+Z (its end); a change inside
  a line lands at its first different character, a split `é`'s lead byte backed off. The test
  fails with the fallback clause removed.
- **BUG-15:** `Geex.Text` (new) gives `String`'s grapheme functions, identical wherever `String`
  doesn't raise, and where OTP's segmentation raises (an emoji right before an invalid byte)
  segments the valid stretches as `String` does with each invalid byte a grapheme of its own.
  Width, Paint, Screen, Doc, Coord, Keymap, Session, Buffer, Reconcile, Revert, the edit resolver,
  the mouse and the loop use it. `Width.cells/1` counts an invalid byte as one cell;
  `Screen.put_grapheme/4` draws it as `�`, so no invalid byte reaches the terminal; Keymap's
  `word?/1` no longer runs a Unicode regex on one (it raised on any invalid byte, so typing beside
  a Latin-1 `é` crashed). `Width.seek/3` checks a column target before measuring the grapheme
  there (mod-verify's note). ADR-0027's amendment. Tests (`test/geex/invalid_bytes_test.exs`):
  a property that painting (no cell holds an invalid byte), `max_line_width`, `cursor_xy` at every
  column and `col_at_display` at every display column never raise on text of `Geex.Gen` pieces,
  emoji (skin tones, a ZWJ family, a flag, a keycap), CJK, combining marks, tabs and `\r` mixed
  with random invalid bytes; a property that Doc inserts and deletes address each invalid byte as
  one; a property that `Geex.Text` equals `String` wherever `String` doesn't raise; examples
  (`caf\xE9`, `👍` + `<<0xFF, 0xFE>>`, a line starting with an invalid byte, valid emoji
  untouched). Three plants (an invalid byte raising in `cells/1`, `Geex.Text.graphemes/1` without
  its fallback, `�` not substituted) each fail them. The windowed paint's property still holds
  every valid frame to the reference paint.
- **Compaction counts:** `Ledger.compact/2` reported `kept: min(keep, total)`; the cut moves back
  to a step boundary, so it now counts the commands the rewrite kept (mod-verify's repro: a
  3-hunk write, keep 2, reports kept 3, dropped 0).

Live-verified via tmux (90×14): a Latin-1 file drew `caf� au lait` and `na�ve r�sum�`; moving
through it, typing `X` beside the `é`, and `(` worked. A small binary (a PNG header with
`\xf0\x9f\x91\x8d\xff\xfe` and a trailing `\xc3`) drew `�PNG` and `IHDR👍��binary�`; on that line
typing `Z`, `Alt+8` (selected the line's one word), Backspace and two `Alt+Z` worked; Ctrl-X quit
with exit 0 and no error in the log. The first live run found `Session.clamp_cursor/2` still
calling `String.length/1` (the Session crashed on the binary's line); it and the other modules
that address text now use `Geex.Text`.

**A paint property failing on main too** ("spans fetched for the painted ranges paint what all of
them do", seed 507480 on main 8864273): its shrunk case listed one span twice with an equal-width
span between, and the fetched path's `Enum.uniq` (keeping the first copy) handed the tie to the
other span where the list path gave it to the second copy. Fixed in `Paint.styles/3`, which both
paths go through: a span listed twice counts once, at its **last** place, which is the tie rule the
paint always had (the later of equal-width spans wins); and fetched spans are put in start order
(stable) first, as the highlighter lists them, so a span fetched once per window sits where the
whole list has it. The `long-lines` example test now lists its spans in start order and fetches the
later window first; a new example checks four duplicate orders against the reference paint. Seeds
507480, 718496 (mod-verify's earlier one), 281843, 1 and 2 pass at 10,000 runs.

1576 tests + 52 properties + 177 doctests green four times in a row; `GEEX_PROPERTY_RUNS=10000`
green three times; `mix compile --warnings-as-errors --force` clean. (The span dedupe runs after
the visible filter: deduping a 175,000-span list first made the highlighted 2 MB paint's 500 ms
bound flaky.)

### 2026-11-12 — `crash-fixes` review fixes (mod-verify's review of 216e97b)

- **Alt+\ still crashed** on an extended pictographic right before an invalid byte (Latin-1
  `(™\xE9 bracket)`, Alt+\ on `(`): `Keymap.forward_from/3` unfolded with `String.next_grapheme`.
  It uses `Geex.Text.next_grapheme` now. EditsPane's name widths and padding and the markdown
  layout's math check go through `Geex.Text` (and a Unicode regex only runs on valid text).
- **`Geex.Text`'s fallbacks cost only what they read:** `next_grapheme`'s rescue looks at the valid
  run before the first invalid byte (or that byte alone), not the rest of the text; `split_at`,
  `slice` and `at` at a non-negative position walk to it a grapheme at a time. Before, one
  `©\xE9` near the start of a 2 MB French line cost a frame and `cursor_xy` ~0.5 s, a 32 KB line of
  `™\xE9` pairs 58 s a frame, `Doc.insert` 0.35 s a key; now a frame 0 ms, `cursor_xy` at the line's
  end 83 ms (the non-ASCII walk to the cursor, as on main), the pairs' frame 0 ms, `Doc.insert`
  near the start 0 ms. Guards (bounds generous for CI): those three under 300 ms, 300 ms and 20 ms;
  the old fallback planted back fails them. `doctest Geex.Text` runs its six examples.
- **BUG-14's landing** counted the bytes before the cut alone, so a byte 0xC0–0xFF right before the
  change landed a column early: it now counts the graphemes of the cut's line that end at or
  before the cut (`caf\xE9X` → col 4, `a\xC3Xb` → col 2, a change inside `e` + combining acute
  lands before it). Computed only for a command with no coordinates. Tests; a plant that counts a
  cut grapheme fails two.
- **Tests for plants the suite missed:** a property drives random keys, typing, clicks, undo and a
  frame after each through `Loop.handle_info/2` on text with invalid bytes and pictographic-plus-
  invalid pairs (`test/geex/loop/invalid_bytes_loop_test.exs`); it fails with `String.length` put
  back in Keymap's `line_len`, `Session.clamp_cursor`, `Loop.clamp_cursor` and the mouse, with
  `String.graphemes` in Keymap's backward read, with `word?`'s guard removed, and with Alt+\'s
  forward unfold. The long-line backward tail (a line over 800 KB above the cursor) has an example
  test instead, which fails with its plant. The fetched-span sort has an example (spans fetched in
  reverse window order paint as the whole list does; fails without the sort).
- The styles dedupe is gone: with the fetched spans sorted by start, a later copy only overwrites
  what it already set. The deep run passes the seeds that failed before (507480, 718496).
- `Loop.changed/2`'s fallback returns `{0, 0}` (it read the Session, unreachable).
- BUG-16 recorded (the markdown preview can't render a file with an invalid byte; graceful,
  older than this branch).

1581 tests + 53 properties + 183 doctests green twice; `GEEX_PROPERTY_RUNS=10000` green twice
(the loop property takes about a minute at that depth, so it has a 15-minute timeout);
`mix compile --warnings-as-errors --force` clean. Live-verified via tmux: a Latin-1 file
`(™\xE9 bracket)` and `next (©\xFF x)`; Alt+\ on `(` went to `)` (1:12), back (1:1), and on line 2
(2:11); Ctrl-X quit with exit 0 and no error in the log.

### 2026-11-12 — The shared generators by default, wider (ADR-0044's 2026-11-12 amendment)

Built on `gen-inputs` (from `crash-fixes`) at the maintainer's word ("i agree with just 2"):
`Geex.Gen` gained a keycap, VS16 alone, Prepend characters (U+0600, U+0D4E), a no-break space, a
form feed, a vertical tab and U+3000; invalid UTF-8 bytes by default, rarely (`invalid: false` to
opt out, with the reason in a comment); and `long_line/1`, lines past 4 KB, in a deep run only
(or `long: true`). The editing keys' and Tab's line generators, the long-line properties, the
paste body and the invalid-bytes pieces now mix in the shared ones; property oracles read
graphemes with `Geex.Text`.

**Found by the wider generators, fixed:**
- `Alt+\` raised on a line with an emoji right before an invalid byte: the bracket search read
  forward with `String.next_grapheme/1` (`Keymap.graphemes_fwd/2`), missed by BUG-15's fix. Now
  `Geex.Text.next_grapheme/1`; an example test pins `"(😀\x80 x)"`.
- Uncommenting a line whose text starts with a combining mark or a lone VS16 deleted the mark:
  commenting puts `# ` before it, the space and the mark are one grapheme, and taking off "the
  marker and one space" took that grapheme. Uncommenting now removes the marker's bytes and one
  space byte. An example test pins four such lines.

**Properties that were wrong, made explicit:**
- The width and seek oracles, and the history, coord, blame, resolve, doc-split, editing-keys and
  keymap helpers used `String.graphemes/length/at`, which raise where geex doesn't: now
  `Geex.Text`.
- The painter's law: an invalid byte's cell is `�` (BUG-15). The paste's law: the bytes between
  the markers with invalid ones replaced (BUG-11).
- The comment property's "blank" used `String.trim` (a no-break space counted as blank); ADR-0052
  §5's blank is spaces and tabs only.
- A move that joins or parts graphemes at its seams (a Prepend character joins what follows it):
  the long-line move property compares bytes, and positions only where the segmentation is
  unchanged.
- A line ending in `\r\r`: which `\r` is the ending can't be told, so the endings laws (move,
  duplicate) leave such lines out, said in a comment.
- Opted out of invalid bytes, with the reason: the command field-spec's JSON round trip (JSON
  strings are UTF-8) and the windowed-vs-reference paint (the reference predates BUG-15).

1578 tests + 52 properties + 177 doctests green twice; default `mix test` 34.5 s (40.4 s before,
the same machine, so no slower). `mix compile --warnings-as-errors --force` clean.
`GEEX_PROPERTY_RUNS=10000 mix test --only property`: 1 min 31–35 s (1 min 15 s before; the long
lines). Six full deep runs: five green, and one in which "drawing and measuring text with invalid
bytes never raises" failed once. Its output wasn't kept (the run's output was filtered to the
summary line), and it hasn't come back: not in four more full deep runs with the output saved, 41
seeds at 10,000 runs, or 5 seeds at 100,000 runs of that property alone (it is pure and
deterministic, and takes 4.3 s at 10,000 runs alone). **Open, not explained**: a property failure
is a bug, not a flake (ADR-0044), so the next deep run that fails keeps its output.

Rebased onto `crash-fixes`' review fixes (69a728d), whose Alt+\ fix is the same as this branch's
(one kept): 1583 tests + 53 properties + 183 doctests green twice; `GEEX_PROPERTY_RUNS=10000`
green four times with full output kept (seeds 697863, 105210, 497535, 419809). The one deep-run
failure of "drawing and measuring text with invalid bytes never raises" seen before the rebase
didn't recur; still recorded as open until a run reproduces or a cause is found.

Before merging, from mod-verify's re-review of 69a728d and aab5496 (both passed): its reference
property for `Geex.Text`'s walks is added to InvalidBytesTest (split_at, slice/3, slice/2, at and
a next_grapheme walk against the whole text's segmentation, valid stretches by String and each bad
byte alone, at positions -20..20); it catches both plants the suite missed (walk_split past the
end, slice/2's positive range off by one). ADR-0044's Consequences say one crash, not two; the
reference paint's opt-out comment says when it raises.

### 2026-11-13 — Deployed `0.5.0+73113e85.89a87236` (main 73113e8)

`mix geex.deploy` after the ship bar (1583 tests + 54 properties + 183 doctests green twice,
`--warnings-as-errors` clean); install.sh kept 0.5.0 as the previous version and removed 0.4.0.
Checked live with scratch `XDG_STATE_HOME`/`XDG_CONFIG_HOME` in a tmux pty: `geex --version`
prints the version (exit 0), `geex --frob` exits 2; `geex a.txt` shows the file, `Alt+;` then `!`
then Ctrl-O saved it; trim on save on `t.txt` wrote `trim me\nkeep\n`; bare `geex` in the repo
shows the tree with a scratch buffer; `geex notes.txt` holding `IO.puts("x")` opens it and prints
no `x`; `geex highlight some.json` prints in colour; each Ctrl-X exited 0 with the prompt back;
the attestation discovery file existed while running and was gone after; the log reads "loading
code in embedded mode" with no `terminating` lines and no crash dump. Not checked: the new keys,
long lines and invalid bytes in the installed program (the suite and the branches' tmux runs cover
them), a macOS build, the release CI.

### 2026-11-13 — 0.6.0 (ADR-0041)

At the maintainer's word ("lets do a 0.6.0 release"), with main at 4b4cded, pushed and CI green:
`@version` 0.6.0. Since 0.5.0:
- keys you can move (roadmap item 20): every key a named command (ADR-0047), the palette's ranking
  (ADR-0048), the default keys on IJKL (ADR-0049), Tab indents a selection and Shift+Tab
  un-indents (ADR-0050), the panes on `Alt+<`/`Alt+>` with the digits free (ADR-0051), and the
  editing keys: duplicate, select a character, word or line, the matching bracket, comments,
  moving lines and text (ADR-0052);
- undo and redo by what one action applied (ADR-0031's amendment);
- trim trailing whitespace on save, on by default (ADR-0054);
- long lines costing their screen, not the line (BUG-12, BUG-13, ADR-0035's amendment);
- no crash on an invalid byte or an undone MCP edit (BUG-14, BUG-15, ADR-0027's amendment);
- the shared property generators carrying invalid bytes, rare characters and long lines
  (ADR-0044's amendment).

The default keys changed wholesale (ADR-0049); the Keys tab in `Alt+Y` lists them.

**The deep run's occasional failure, explained** (recorded as open on 2026-11-12, `gen-inputs`):
a timeout, not a counterexample. ExUnit gives each test 60 s; in a deep run the long-line move
property takes up to 55 s and undo by step 47.5 s on a loaded machine (`--slowest`), so one now and
then went past and failed with no shrunk case, and its seed never reproduced it. Shown by giving
the long-line move property 15 s at 10,000 runs: "property timed out after 15000ms". A deep run
now gives each test 20 minutes (`test_helper.exs`); the default run keeps 60 s. Seven deep runs
in a row green before the change, two after.

### 2026-11-13 — Search slice A: the pure core, the minibuffer and history on any bytes (ADR-0053)

On the branch `search`, the maintainer's go-ahead to build search overnight with mod-verify
reviewing each slice. ADR-0053's 2026-11-13 amendment records the decisions taken first (the
maintainer's four answers, mod-verify's sixteen questions accepted, and its design notes R1–R17).
- `Geex.Search` (pure): each line's leftmost non-overlapping matches from its start, never across
  a line end, the text split on `"\n"` before segmenting and a CRLF line's `\r` dropped; graphemes
  from `Geex.Text` (a byte that isn't UTF-8 is one grapheme, matching only itself); smart case (a
  capital is a grapheme lowercasing changes; both sides lowercased per grapheme, positions the
  original's); an empty query matches nothing. The answer is one packed binary, 12 bytes a match,
  shared rather than copied between processes and read by binary search: `count/1`, `at/2`,
  `next_at/2` (wrapping), `index_of/2` ("3 of 12"), `on_lines/3` (what is on screen);
  `first_from/3` finds the first match at or after a position without counting them all;
  `after_position/2` and `start_position/2` are where `Alt+N` and the search as typed start. An
  ASCII line searched for an ASCII query goes by `:binary.matches/2`.
- `Geex.Minibuffer` addresses its input through `Geex.Text` (a pre-fill of a Latin-1 selection,
  © right before an invalid byte, no longer raises) and keeps at most 4,096 graphemes of one (R1).
- `Geex.Minibuffer.Recall` keeps no line that isn't valid UTF-8 and leaves any out of a save, so
  one can't stop every later save (R2).

Tests: three properties over `Geex.Gen` text (invalid bytes, emoji, long lines in a deep run)
against a reference that shares nothing with the implementation (every occurrence over plain
grapheme lists, then the leftmost non-overlapping, R12); `next_at`, `index_of`, `on_lines` and
`first_from` checked against the one match set (R3); cases for `aa` in `aaaa` on both paths, CRLF,
ß, ǅ, the Kelvin sign, U+023A, é precomposed against decomposed, invalid bytes; a million matches
packed into 12 MB and found by binary search; the minibuffer and history with invalid bytes. Each
of eight planted bugs fails a test (overlapping matches on the grapheme path needed its own case).

1596 tests + 57 properties + 194 doctests green twice; `GEEX_PROPERTY_RUNS=10000` green;
`mix compile --warnings-as-errors --force` clean. Not yet: anything a user sees (slices B and C).

**Slice A, after mod-verify's review (passed):** BUG-17 fixed (`Geex.Text.chunked/1`
tail-recursive, `Text.length` counting without building the list; a 256 KB Latin-1 line with one
pair at its start drew `Text.length` in 3.8 s, now within three times the clean line's: a guard
that fails on main's code); `Search.on_line/4` reads one screen row's window of a line (a line of
a million matches: 51 for a 100-column row, under 50 ms); a query holding a non-ASCII byte skips
ASCII lines, and an ASCII grapheme folds by itself; Minibuffer.right over the pair is tested; the
ADR index row and ADR-0053's See name the new pieces.

1600 tests + 57 properties + 195 doctests green twice; `GEEX_PROPERTY_RUNS=10000` green;
`mix compile --warnings-as-errors --force` clean.

### 2026-11-13 — ADR-0053 slice B: search in the file (branch `search`)

Built on `search` after slice A (8720b1d): `Alt+Q` `search` opens the `search:` prompt (pre-filled
from a one-line selection, the exact bytes), each key selecting the first match from where it
started, wrapping; Enter keeps the match and the query (one history list, "search"), Enter on an
empty prompt runs the last query again; Esc puts back the cursor, the selection and the scroll; an
emptied query puts back what was there. `Alt+N` `next match` steps from the selection's end, in
the prompt (which stays open) and out of it, with the last query (every file's), else the
selection's text, else a notice naming `Alt+Q`. The matches show in the palette's new `search`
colour (a theme's `"search"`, else halfway to its selection; underlined in the terminal theme
without its background) and follow edits and the file in view; the count shows at the prompt's end
and on the status line; `Esc` in the editor stops showing them. A text past 16 KB is searched in a
monitored process (first match, then every match; a newer search stops it; presses while it runs
add up; a text changed under the open prompt is searched again). From a panel or a preview,
`Alt+Q` searches the file pane. The cursor's line tints only the editor background's cells, so a
match on it keeps its colour.

Tests: `search_loop_test.exs` (21, through `Loop.handle_info/2`: incremental selection, smart
case, wrapping, Esc restoring the scroll, emptied query and no match, pre-fill with an invalid
byte, empty Enter, from the tree and a preview, Alt+N in and out of the prompt, the last query
across files, the async path's first-then-all, a superseded search stopped, pending presses, the
text changed under the prompt, the highlights in a theme's colour and underlined in the terminal
theme, following an edit, a line of a million matches); the invalid-bytes loop property presses
`Alt+Q` and `Alt+N`; the Alt+N notice pinned in key_notices_test; the defaults and keymap tests.

Live-verified via tmux (100×12, a scratch project): on an ASCII file typing `be`/`beta` selected
the first match ("1 of 3"), `Alt+N` in the prompt "2 of 3", Enter kept it (status "2 of 3"), two
`Alt+N` wrapped ("wrapped to the top", "1 of 3"), a pre-filled `betazzz` said "no match", Esc put
the cursor back; on a French file `caf` found `CAFÉ` too ("1 of 3", `Alt+N` "2 of 3"); on a Latin-1
file `caf` found both `caf\xE9` ("1 of 2"); the other matches underlined (SGR 4), the selected one
reverse video.

1622 tests + 57 properties + 195 doctests green twice; `GEEX_PROPERTY_RUNS=10000` green;
`mix compile --warnings-as-errors --force` clean. Not tested here: project search (slice C), a
macOS terminal, a theme file that sets `"search"` (the fallback and the terminal theme are).

**Slice B, after mod-verify's review (not yet passed):**
- **An answer still to come selected whatever happened since** (it checked only the pid): Esc,
  a motion or another file shown before a big file's search answered, and the match was selected
  anyway (live: a 10 MB file, `x`, `Alt+N`, Esc; 8 s later the cursor jumped), in another file at
  the old file's coordinates. The goal now holds the buffer and the cursor and selection as the key
  left them; an answer applies only while they hold, and is otherwise kept as `found` (the count,
  the highlights, the next `Alt+N`). Esc in the editor clears the goal too.
- Tests for the five plants that passed the suite, each failing with its plant: Esc after the text
  changed under the prompt (no stale selection put back); queued presses wrapping past the last
  match; only the shown query's matches drawn; a pre-fill after `©` + `\xE9`; a superseded search
  stopped while it still runs (4 MB). The stale-answer cases (Esc, a motion, another file) each
  fail with `goal_holds?/2` made always true, Esc's also with Esc not clearing the goal.
- A frame reads the active buffer's snapshot once and hands it to the search's refresh (again only
  when that search moved the cursor); `find`/`next_from` take the caller's snapshot.
- The inline gate also limits the query: 64 graphemes (a 4,000-grapheme query took 217 ms inline
  on 16 KB); ADR-0053's 1.4 ms is for short queries.

Live-verified via tmux: a 12 MB file, `needle` searched and kept, Esc, line 1, `x`, `Alt+N` then
Esc at once: ten seconds later the cursor was still at 1:2, nothing selected; a fresh `Alt+N` then
used the kept answer at once ("1 of 1", 200001:7).

1630 tests + 57 properties + 195 doctests green twice; `GEEX_PROPERTY_RUNS=10000` green;
`mix compile --warnings-as-errors --force` clean. Left for the maintainer: a motion after a search
extends the match's selection (geex's selection model), as mod-verify noted.

### 2026-11-13 — ADR-0053 slice C: project search; slice B's pass follow-ups (branch `search`)

**Slice B follow-ups (mod-verify's pass):** tests for five paths the code handled but nothing
pinned, each failing with its plant: a selection started after the press is kept (the goal
counts the selection); a press after a move starts there (not one match further); two presses
then a move, or another file, selects nothing (the full answer checks the goal); a query past 64
graphemes goes to a process of its own; a frame after the text changed under the prompt draws the
moved cursor. Writing the second, a first answer computed from an old starting place could apply
to a fresh goal: `{:first, from, …}` now carries where it was asked from and applies only to a
goal starting there. A frame reads the snapshot again only when the prompt is open (only then
can the refresh move the cursor), correcting the slice-B entry above; the first answer's
snapshot read uses `with`.

**Slice C:** `Alt+Shift+Q` (`search project`, or `search all` by the General setting
"Alt+Shift+Q", kept as `search_key`), prompts pre-filled from a one-line selection and sharing the
search history; `git grep` with `--untracked` and the common directories excluded at any depth
(`search all`: ignored files too, nothing excluded); outside git `grep -r`, refused from the home
directory or `/`; quoted for `sh`, a NUL byte refused; through `Geex.Shell`'s new `:first` mode
(the first 5,000 lines, none passed over, the command stopped) into the output pane, whose title
says how it went ("3 lines", "no matches", "the first 5000 lines"); results read by their own
parser (spaces, `é`, colons in paths); `Alt+N` opens the next result line with its match
selected (the line's start and a notice when the match isn't there), wrapping; Enter on a result
does the same; a `!` replacing the results makes `Alt+N` the file's again.

Tests: `project_search_test.exs` (12, against real repositories through `Loop.handle_info/2`:
tracked, untracked, a space and `é` in a path, `_build` and nested `deps` left out, `search all`
finding an ignored and an excluded file, `' $ ` and `\` searched as typed, no matches, smart case,
the 5,000 cap, `Alt+N` stepping and wrapping and Enter on a result, the unsaved-edit fallback, a
`!` replacing the results, `grep -r` outside git, the refusal at `$HOME`, the setting);
`search/project_test.exs` (the quoting round-tripped through `sh`, the flags, the refusals, the
result parser, doctests); `shell_test.exs` (`:first` keeps the first lines, none passed over,
under `behind: -1` and `keep: 100`, and sends no `:capped` with fewer). Plants caught: no
`--untracked`, the quoting not escaping, the shell keeping the newest, the parser rejecting a
space, no wrap notice, `Alt+N` not falling back after a `!`.

Live-verified via tmux (110×16, scratch state): in a git repository, `Alt+Shift+Q` `needle` showed
"search project “needle” · 3 lines" (`lib/a.ex`, the untracked `new.txt`, `sub dir/café notes.txt`;
`_build/out.txt` not among them); `Alt+N` opened `a.ex` at 1:13, then `new.txt` at 1:17, then
`café notes.txt` at 2:11 (`Needle` selected), and wrapped to `a.ex` with "wrapped to the first
result"; typed `search all` with `needle` showed 4 lines, `_build/out.txt` among them (its prompt
had been pre-filled with the selected `Needle` first, as Q9 has it); outside git `./p.txt` found
and `node_modules` left out; with `HOME` pointed at the started directory (`-env HOME`), the search
said "not searching your whole home directory: start geex in a project".

1655 tests + 57 properties + 199 doctests green twice; `GEEX_PROPERTY_RUNS=10000` green;
`mix compile --warnings-as-errors --force` clean. Not tested: a macOS terminal, a `C`-locale
system's case folding (documented, Q15), a repository past a few thousand files.

**Slice C, after mod-verify's review (not yet passed):**
- **A Latin-1 query broke git's search:** smart case added `-i`, and git refuses a pattern that
  isn't UTF-8 under it ("fatal: -e option, 'caf\xE9': UTF-8 error", exit 128). Such a query now gets
  no `-i` (an invalid byte matches only itself, as in the file's search). A loop test selects
  `caf\xE9`, runs `Alt+Shift+Q` and finds the Latin-1 line.
- **Outside git, grep runs with `LC_ALL=C`** (decided overnight, pending the maintainer): under a
  UTF-8 locale GNU grep took a Latin-1 file for binary and `-I` skipped it silently. Outside git,
  `-i` now folds only A–Z (ADR-0053, beside Q15). A test finds a Latin-1 file outside git.
- **Refusal** (decided overnight, pending the maintainer): symlinks followed
  (`Geex.Search.Project.real_path/1`), any directory above the home directory refused too, and a
  home directory kept in git searched without `--untracked` (its tracked files only) with a notice;
  `refusal/4` became `plan/4`. Tests for each.
- **The parser** reads every `path:line` with a lookahead, so `notes:12:7:text` includes
  `{"notes:12", 7}`. **The title** says "1 line".
- **Tests for the three missed plants**: a query starting with `-` searched as typed (fails without
  `-e`); `:first` stopping the whole process group and sending `:capped` once; Alt+N after the
  highlight was moved starting from it. Every plant of this round caught: no `-e`, `:first` not
  stopping, the highlight ignored, `-i` on an invalid query, no `LC_ALL`, no lookahead, no symlink
  resolution, no above-home refusal, `--untracked` kept at home, "1 lines".

Live-verified via tmux: a Latin-1 file in a git repository, `caf\xE9` selected, `Alt+Shift+Q`,
Enter: "search project “caf�” · 1 line", `l1.txt:1:le caf� noir`; the same outside git:
`./l1.txt:1:le caf� noir`.

1666 tests + 57 properties + 199 doctests green twice; `GEEX_PROPERTY_RUNS=10000` green;
`mix compile --warnings-as-errors --force` clean. For the maintainer: the C locale outside git,
the refusal rules (symlinks, above home, home in git), and whether the first key should replace a
pre-filled prompt (today typing appends).

**Slice C, mod-verify's second re-review:** `Project.real_path/1` raised `UnicodeConversionError`
in the loop on a project path holding a byte that isn't UTF-8 (`String.to_charlist/1` on
`…/caf\xE9/proj`, seen live: geex opened there, then Alt+Shift+Q killed the loop). The name now
goes to `:file.read_link_all/1` as the binary it is, and a link's target comes back as raw bytes.
A test with a Latin-1 directory and a link to it (real_path and plan) fails with the old call.
1667 tests + 57 properties + 199 doctests green twice; `GEEX_PROPERTY_RUNS=10000` green;
`mix compile --warnings-as-errors --force` clean.

### 2026-11-13 — Merged `search` (7ff344a); deployed `0.6.0+7ff344a2.89a87236`

`search` merged into main with `--no-ff` (main had not moved, so the tree is `search`'s tip).
`mix geex.deploy` after the ship bar on the merge (1667 tests + 57 properties + 199 doctests green
twice, `--warnings-as-errors --force` clean); install.sh kept 0.6.0 as the previous version and
removed 0.5.0. Checked live with a scratch `XDG_STATE_HOME` in a tmux pty, in a scratch git repo
with a tracked `a.txt`, an untracked `c.txt` and a `node_modules/` file: `geex --version` prints the
version (exit 0), `geex --frob` exits 2; `geex a.txt` shows the tree and the file; `Alt+Q` then
`needle` read `1 of 3` (smart case took `Needle` too), `Alt+N` twice read `3 of 3`; `Alt+Shift+Q`
listed `search project “needle” · 4 lines` with `c.txt` and without `node_modules/`; `geex
notes.txt` holding `IO.puts("x")` opens it and prints no `x`; Ctrl-X exited with the shell back;
the attestation discovery file was gone after; the log reads "loading code in embedded mode" with
no `terminating` lines and no crash dump. Seen again: a project-search prompt pre-filled from the
search's selection appends what is typed (`Needleneedle`), morning question 2 in ADR-0053. Not
checked: `geex highlight`, a bare `geex`, `search all`, the `search_key` setting, a macOS build,
the release CI.

### 2026-11-13 — A search result goes to the pane that has its file (ADR-0053 amendment; branch `result-pane`)

The maintainer, on the deployed build: with two file panes, each showing a file with a match,
`Alt+N` after `search all` opened the other pane's file as a tab in the current pane. Now a
result (by `Alt+N`, or Enter on its line) opens where a file pane already has the file:
`Panes.holding/2` takes the current pane when it has a tab of it, else the first pane showing it,
else the first with it in a tab behind, whose tab is shown; that pane becomes current. Three loop
tests (shown in the other pane; behind another tab there; Enter on a result line) fail on the old
code and pass; one doctest. 1670 tests + 57 properties + 200 doctests green twice,
`--warnings-as-errors --force` clean. Live in a tmux pty (the dev build, scratch
`XDG_STATE_HOME`): two side-by-side panes holding `a.txt` and `b.txt` alone, `Alt+Shift+Q needle`,
then `Alt+N` three times put the cursor after the match in the left pane, the right pane, the left
pane again, each pane keeping its one tab. Not checked live: a file behind another tab, a preview
tab, three or more panes. Not run: the deep property run (no property's code changed).

### 2026-11-13 — Command names hyphenated, an argument after a space, `search TEXT` (ADR-0047 amendment; branch `hyphen-names`)

The maintainer's call: every command name of more than one word is hyphenated (`search-all`,
`tab-next`, `word-back` …), and an argument comes after a space; `all`/`project` stay part of the
name (asked: as arguments, `search all` couldn't say whether it searches for "all"). Every catalog
name and alias renamed (`theme terminal` kept: it is `theme NAME`); the parser's clauses, the
prompts (`search-project:`), the output title, the settings label and stored value (`search all`
still read). `search TEXT` / `search-project TEXT` / `search-all TEXT` (and `find-in-file`, `grep`)
run as if TEXT were typed in the prompt and Enter pressed, its case and inner spaces kept; an
unknown `Alt+M` line says "unknown command: …". The palette and Commands tab split names at
hyphens and match a typed space to a hyphen. Tests: the parser (hyphenated names, the spaced
spelling unknown, the search text), the loop (`search needle` selects and Alt+N goes on, inline and
off the loop; the pre-fill replaced; unknown said; `search-all needle` and `search-project needle`
run at once; the old setting value read), the catalog (no name has a space; `search all`,
`search-all`, `sea al` rank `search-all` first), and the band property's oracle now splitting at
hyphens. 1676 tests + 57 properties + 199 doctests green twice, `--warnings-as-errors --force`
clean. Live in a tmux pty (the branch's dev build, scratch `XDG_STATE_HOME`): `search Needle`
said no match in a file with only `needle` (smart case), `word back` said "unknown command: word
back", `search-all needle` listed both files' lines at once under "search-all “needle”", and
`search all` in the palette put `search-all` first. Not checked: the deep property run, Alt+Y's
Commands tab live, recalled history lines from before.

### 2026-11-13 — Deployed `0.6.0+b78ceb97.89a87236` (main b78ceb9: result-pane and hyphen-names merged)

`mix geex.deploy` after the ship bar on the merge (1679 tests + 57 properties + 200 doctests green
twice, `--warnings-as-errors --force` clean); install.sh kept `0.6.0+7ff344a2.89a87236` as the
previous version and removed 0.6.0. Checked live with a scratch `XDG_STATE_HOME` in a tmux pty, in a
scratch git repo: `geex --version` prints the version, `geex --frob` exits 2; two side-by-side
panes holding `a.txt` and `b.txt` alone, `search-all needle` typed at `Alt+M` ran at once
("search-all “needle” · 2 lines"), and `Alt+N` three times went left pane, right pane, left pane
with no tab added; `select all` said "unknown command: select all"; `geex notes.txt` holding
`IO.puts("x")` opens it and prints no `x`; each Ctrl-X exited with the shell back; the attestation
discovery file was gone after; the log reads "loading code in embedded mode" with no `terminating`
lines and no crash dump. Not checked: `geex highlight`, a bare `geex`, Alt+Y's Commands tab, a
macOS build, the release CI.

### 2026-11-13 — The maintainer's answers: a move drops a search's match, the first key replaces a pre-fill, `!!` after a restart (ADR-0053, ADR-0042 amendments)

The first plain move after a search (Enter, `Alt+N`, a project result) drops the match instead of
extending it (the loop keeps the search's selection as `found`); a selection made any other way
extends as before. A search prompt's pre-fill (`Minibuffer.prefill/2`) is replaced by the first
typed key or paste, kept by Backspace or an arrow, and drawn the other way round from the prompt's
row. `!!` with no `!` run since the start runs the newest `!` line in the kept history. The
overnight decisions of slice C's review accepted, recorded in ADR-0053. Tests: the move dropping
the match from Enter and from `Alt+N`, `Alt+S`'s selection still extending, typing over the
match; the pre-fill replaced, kept by Backspace, drawn flipped and back; `!!` with nothing kept
and with a kept `!echo kept` behind other lines; `prefill/2`'s doctests. 1683 tests + 57 properties
+ 201 doctests green twice, `--warnings-as-errors --force` clean. Live in a tmux pty (dev build,
scratch `XDG_STATE_HOME`): Right after a search moved the cursor one column with no selection
left; `Alt+8` then `Alt+Q` showed the word reversed after `search:`, and typing `Needle` replaced
it; `!echo from-before`, Ctrl-X, a new geex, `!!` ran it again. Not checked: the terminal palette
without a known background live (the flip is tested), the deep property run.

### 2026-11-13 — The deep run's counterexample: a multi-word query lost its description matches (ADR-0047 amendment)

The deep run before 0.7.0 (`GEEX_PROPERTY_RUNS=10000`) failed the palette's band property after
4,602 runs: `"split cut"` with `copy` and `search-project` keyed ordered that band unlike the
test's scorer. The cause, in today's hyphenated names: `Catalog`'s rank turned a query's spaces
into hyphens before *every* score, the description's too, so a query of several words no longer
matched a description (words between spaces), and the test's own scorer still used the query as
typed. Fixed: a name scores the better of the query as typed and with its spaces as hyphens (so
`search all` still finds `search-all`, and `theme term` `theme terminal`); a description the query
as typed; the test's scorer says the same. An example test (`every file` finds `search-all` by its
description) fails on the old code. The failing seed green at 10,000 runs; then 1683 tests + 57
properties + 201 doctests green twice and the whole deep run green, `--warnings-as-errors --force`
clean.

### 2026-11-13 — 0.7.0 (ADR-0041)

At the maintainer's word (a 0.7.0 from main rather than a 0.6.1 patch for BUG-17): `@version`
0.7.0. Since 0.6.0:
- search (roadmap item 20.5, ADR-0053): `Alt+Q` in the file, the match selected as the query is
  typed, the other matches drawn and counted; `Alt+Shift+Q` across the project (`git grep`, the
  build and dependency folders left out; `search-all` everything, a General setting choosing
  which `Alt+Shift+Q` runs) into the output pane; `Alt+N` the next match or result, a result going
  to the pane that has its file; a move dropping the match, the first key replacing a pre-fill;
- command names of more than one word hyphenated, an argument after a space, `search TEXT`, an
  unknown command said (ADR-0047's amendment);
- `!!` after a restart (ADR-0042's amendment);
- BUG-17 fixed (a long line with an emoji before an invalid byte froze every key, in 0.6.0).

The command names changed: `select all` is `select-all`, `word back` `word-back` and so on;
the palette still finds them typed with spaces.

Before the tag: 1683 tests + 57 properties + 201 doctests green twice, `--warnings-as-errors
--force` clean, `GEEX_PROPERTY_RUNS=10000` green (after the counterexample above was fixed).

### 2026-11-13 — 0.7.0 published, smoke green (ADR-0041)

`v0.7.0` tagged on 2434290 after `ci` passed on main (run 43461009836). The release run
(43461780078, 22m51s) built all four targets (linux-x64, linux-arm64, darwin-arm64, darwin-x64),
published six assets, and its smoke jobs installed the release from the public URL and ran it on
ubuntu-22.04, ubuntu-24.04, ubuntu-22.04-arm, ubuntu-24.04-arm, macos-15 and macos-15-intel, all
green; `v0.7.0` is the latest release. Not checked: the maintainer's `geex self update` to it.

### 2026-11-13 — The maintainer's install of 0.7.0, found by `/orient` (ADR-0041)

The entry above left the maintainer's move to 0.7.0 unchecked; it had happened. Read from the
install, not watched: `~/.local/bin/geex` links `versions/0.7.0/bin/geex` and `geex --version`
says `geex 0.7.0`; `previous` names `0.6.0+b78ceb97.89a87236`; `integrations/geex-attest.sh`
links 0.7.0's payload. The link, `previous` and the payload link were written at 12:09 CST, after
the release was published (10:32 CST). It is the release's own tarball, not a local build: its
files carry the release run's build time (10:22 CST, kept by `tar`), it carries erts 16.1.1
(`rel/build-runtime.sh`'s; the OTP here is erts 16.1), and `_build/package/` holds no 0.7.0
tarball. Not checked: whether `geex self update` or the curl installer put it there (both run
the release's `install.sh`), or a live session in the installed 0.7.0.

mod-verify's review the same evening checked it against the release itself: the published
linux-x64 tarball's sha256 matches the release's `SHA256SUMS`, and the installed tree matches it
in all 1,275 entries (contents, modes and mtimes; the tar's owner is the CI runner).

### 2026-11-13 — Home and End the top and the bottom; the minibuffer's moves and Delete (ADR-0049)

On `keys-batch` (base 71d999e). Home and End run `top`/`bottom`; `Alt+H`/`Alt+;` stay the line's
ends; the minibuffer takes `Alt+U`/`Alt+O`, `Alt+H`/`Alt+;`, Home/End and Delete.

Live in a tmux pty (dogfood, the worktree's build, scratch `XDG_STATE_HOME` and a scratch repo of
`a.txt` and an 80-line `notes.md`):
- In `a.txt` (3 lines and a final newline) from 2:3: End → 4:1 (the empty last line), Home → 1:1,
  `Alt+;` → 1:16, `Alt+H` → 1:1. The status line's position read after each key.
- `Alt+M`, `search-all foo bar` typed (cursor at 23, the prompt `geex:` 5 wide): `Alt+U` → 20,
  `Alt+U` → 16, `Alt+O` → 20, `Alt+H` → 5, Delete → the input `earch-all foo bar`, cursor 5; End →
  22, Home → 5, `Alt+;` → 22; Esc closed it; the buffer unchanged (no `[+]`), the cursor at 1:1.
- `!seq 1 60`: in the output pane, End highlighted `60`, Home `1`.
- The tree (`Alt+<`): End highlighted `notes.md`, Home `a.txt`.
- Page Up/Down (the maintainer's keyboard has them on a volume rocker): in the editor they do
  nothing (1:1 before and after, as built); in `notes.md`'s preview (`Alt+P`, focused with
  `Alt+>`), Page Down scrolled to "line 8", End to the bottom, Page Up a page back ("line 63"),
  Home to the title.
- `Ctrl-X` quit clean; the log has no `terminating` line.

Tests: `Keymap` (Home/End top and bottom, a CRLF last line, not vertical; `Alt+;` keeps the
CRLF rule), `Bindings` (the defaults pinned), `Minibuffer` doctests (`move_to/2`, `delete/1`),
the loop (`named_keys_test`: the editor, a selection extended by End, the minibuffer's moves and
Delete leaving the buffer alone, a picker's filter, the output pane, the tree, settings;
`mouse_click_test`: the edits pane past its divider). 1689 tests + 203 doctests + 57 properties,
green twice; `mix compile --warnings-as-errors --force` clean. Not checked: Home/End in the edits
pane and `Alt+Y` live (tests only), and a terminal that sends Home/End some other way than the
four the parser reads.

### 2026-11-13 — Enter opens tsc's `path(line,col): error` (ADR-0042)

On `tsc-locations`, stacked on `keys-batch`. Live in a tmux pty (the worktree's build, scratch
`XDG_STATE_HOME`): a scratch project with `src/a.ts` (`let s: string = n;` on line 2, `n` a
number) and a strict `tsconfig.json`; `geex` on the directory, `Alt+M` `!tsc`: the output pane
showed `! tsc · exit 2` and `src/a.ts(2,5): error TS2322: Type 'number' is not assignable to type
'string'.`; Enter opened `a.ts` with the cursor at 2:5 (the status line). The globally installed
`tsc` was used. `Ctrl-X` quit clean, no `terminating` in the log.

Tests: `test/geex/shell/text_test.exs` (tsc's and MSBuild's lines, a line with no column, other
severities, calls in ordinary output not read, the leftmost form winning, the colon form as
before, two properties), the doctests, and `test/geex/loop/shell_test.exs` (Enter on a tsc line
opens the file there). 1694 tests + 203 doctests + 59 properties, green twice; the two new
properties also at `GEEX_PROPERTY_RUNS=10000`. Not checked: `npx tsc` (a local install) and
MSBuild's output live; a path with spaces (neither form reads one, as before).

### 2026-11-13 — Each agent session in its own colour: the gutter and the edits pane (ADR-0032)

On `agent-colours`, stacked on `tsc-locations`. Live in a tmux pty (the worktree's build, scratch
`XDG_STATE_HOME` and `XDG_RUNTIME_DIR`, so no real geex got the attestations), the real payload
(`integrations/captainhook/geex-attest.sh`) fed hand-made PostToolUse Edit envelopes with
`GEEX_ATTEST_DIR` at the scratch discovery dir:
- Sessions `eeee5555-…` and `ffff6666-…` each edited `f.txt` (the file's exact text as
  `originalFile`), each followed by `Alt+D` (the buffer held the write): line 3 got a blue `▌`
  (`ESC[34m`, ANSI 4) and line 1 a cyan one (`ESC[36m`, ANSI 6).
- The edits pane (`Alt+E`): each row's `claude-code/<session>` in its session's colour, the
  file name in the pane's foreground; `ffff6666` cyan and `eeee5555` blue, as their marks. Six
  sessions shared the terminal theme's five colours, three of them yellow.
- Found on the way, not changed: four sessions' writes made while the buffer was held and then
  taken in by one `Alt+D` stayed `:external` (no marks), as ADR-0034 has it for writes combined
  by one fast-forward, though each has its row in the edits pane. A first try sent
  `originalFile` without the file's final newline (shell `$(cat)`), so nothing matched; that was
  the test's mistake.
- `Ctrl-X` quit clean; no `terminating` in the log; the discovery file removed.

Tests: `Geex.Theme` now doctested (`agent_colours/1`: the terminal theme's five ANSI colours;
`agent_colour/2`: the same session the same colour, one of the theme's, none for `:external` or
`:human`); `loop_test` (two sessions in different colours, an MCP edit coloured, `:external` and
`:human` unmarked, the same frame twice the same; Birds of Paradise's colours distinct and none
its fg or bg; the terminal theme's all ANSI); `mouse_click_test` (an agent's edits row: the who
column in the session's colour, the file name in the foreground). 1697 tests + 206 doctests + 59
properties, green twice. Not checked: a light theme live; the colours against every catalog
theme by eye.

mod-verify's review found the edits row's colour drawn at the who column's grapheme offset while
the row is laid out by display width, so a wide character in the file's name put it a column to
the left per character; it is now placed by display width and clipped to the pane. A test with
`文档.txt` (fails on the first version: the label's tail was left showing after the coloured
copy) and the other row tests pass; 1698 tests + 206 doctests + 59 properties, green twice. The
ADR no longer says red is left out: the terminal theme has none among the agent colours, but a
theme whose keywords or tags are red gives that red; filtering reds is the maintainer's call.

### 2026-11-13 — `replace`, `replace-all` and `save-all` (ADR-0053)

On `replace-all`, stacked on `agent-colours`. Live in a tmux pty (the worktree's build, scratch
`XDG_STATE_HOME` and `XDG_RUNTIME_DIR`), a scratch git repo of `a.ts` (`let foo = 1;` /
`foo += foo;`), `b.ts` (`export const foo = 2;`) and `c.ts` (no match), `a.ts` open:
- `Alt+Q` `foo` Enter, then `replace count`: the question "replace 3 matches? (y/n)"; `y`: both
  lines read `count`, the status line `a.ts [+]  replaced 3 matches (unsaved: save-all writes
  them)`; one `Alt+Z` put all three back (`[+]` gone).
- `search-all foo`: three result lines (a.ts twice, b.ts); `replace-all bar`: "replace 4 matches
  in 2 files? (y/n)"; `y`: `a.ts` reads `bar`, "replaced 4 matches in 2 files (unsaved …)", and
  `b.ts` on disk still `foo` (its buffer opened in the background, unsaved).
- `save-all`: "saved 2 files"; on disk `a.ts` and `b.ts` both read `bar`.
- `Ctrl-X` quit clean; no `terminating` or error line in the log.

Tests: `Geex.Replace` (examples: smart case, CRLF kept, an invalid byte and wide characters, a
replacement holding the query not searched again, an empty replacement, the human's command; a
property against an independent oracle, with the deep run's counterexample (a combining mark as
the replacement, the first oracle's mistake) kept as an example; the property green at
`GEEX_PROPERTY_RUNS=10000`); `Buffer.dispatch/3` and `Dispatch.run_on/3` with `expect_seq:`;
`Verbs` (`replace TEXT`, `replace-all TEXT`, bare, `save-all`); the loop
(`replace_loop_test.exs`: the y/n, one undo step, unsaved, `n`, bare, no search, no match, an
edit between the question and the yes refused; `replace-all` over an open and a closed file, the
closed one not opened before the yes, the view kept, the buffer listed, `save-all` and "nothing
to save", a closed file changed on disk after the plan refused, cut-short and running results
refused). 1716 tests + 207 doctests + 60 properties, green twice; `mix compile
--warnings-as-errors --force` clean. Not checked: a large project (hundreds of files) live; a
file with no trailing newline or CRLF live (tests only); the buffers list showing the background
buffer live (a test checks `Session.buffers/0`).

Item 4 of the evening's list, saving off the key loop, was measured and deferred to the
maintainer instead of built; roadmap item 9 has the numbers and why.

mod-verify's review found replace-all would rewrite files under a nested repository's `.git`
(outside git, `search-all` greps everything); `plan_results` now drops any file with a `.git`
segment under the root, and a background file opened only to be refused is closed again. Tests:
a result naming `sub/.git/config` skipped while `sub/notes.txt` is replaced; the refused closed
file left closed (both fail on the first version). 1717 tests + 207 doctests + 60 properties,
green twice.

### 2026-11-15 — BUG-18: a save's trim cuts each line's trailing blanks by bytes (ADR-0054)

On `bug-18`. The per-line trim moved from `Geex.Buffer` to `Geex.Text.trim_trailing_blanks/1`
with the same results: the trailing run of space and tab bytes is cut, and the segmenter is
asked only about the run's edge (the last 4 bytes and the first space) when the byte before the
run isn't ASCII, since only a Prepend character there joins the space.

Measured with a script (`MIX_ENV=test`, `Buffer.save` on lines of 100 bytes, each ending in a
space, the buffer with a ledger as a real one has): at 10 MB the trimming save took 300 ms,
against 112 ms without the trim (3,248 ms before the fix, the same script); at 2 MB 55 ms
against 30 (235 ms before). The trim itself is 16 ms for the 100,000 lines; the rest is the one
replace, its history entry and the write, all still in the buffer (roadmap item 9).

Live in a tmux pty (the worktree's build, scratch `XDG_*`): `small.txt` holding `a  `, `x` +
U+0600 + a space, `b` + a tab, `c ` with a CRLF, and `keep`; `Ctrl-O` wrote `a`, `x` + U+0600 +
the space (kept: one grapheme), `b`, `c` with its `\r\n`, `keep`. A 10 MB file of 100,000 lines
with trailing spaces: 285 ms from sending `Ctrl-O` to the file on disk at its trimmed size
(tmux's latency included), the cursor moving on the next key. `Ctrl-X` quit clean, no
`terminating` in the log.

Tests: `test/geex/text_trim_test.exs` (a property against the old grapheme walk over generated
lines, with Prepend characters of 2, 3 and 4 bytes, a 4-byte character, a combining mark, ZWJ, a
no-break space and bytes that aren't UTF-8 at the run's edge; Prepend examples, including a tab
after one; stray bytes before the run; lines of only blanks; and a time guard: 10,000 lines of
1,000 bytes trimmed within three times 10,000 short lines with the same end (a space, or é and a
space), plus 20 ms, the fastest of three, which the old walk fails at 583 ms against 25 ms), the
doctests, and the existing `trim_on_save_test.exs`. 1721 tests + 208 doctests + 61 properties,
green twice; `mix compile --warnings-as-errors --force` clean; the new property also at
`GEEX_PROPERTY_RUNS=10000` and 100000. Not checked: a live save before the fix (the 3.5 s is the
script's); the frame during the 285 ms (item 9's, unchanged).

### 2026-11-15 — Saving off the key loop and the buffer; a quit waits for a save and names unsaved edits (ADR-0035)

On `save-off-loop`, to the maintainer's answers (roadmap item 9). Ctrl-O and `save-all` run in a
process of their own; the write runs outside the buffer (`Buffer.begin_write/2` … `end_write/2`,
the pending write reconcile takes as geex's own, ADR-0017's amendment); "still saving", "saving
a.ts…" after 150 ms, `cancel-save` (`Geex.Loop.SaveFlag`), a quit that waits for a save, and a quit
that names unsaved edits first.

Measured with scripts (`MIX_ENV=test`, 10 MB of 100,000 lines, a buffer with a ledger, a reader
polling `Buffer.status/1` every millisecond while `Reconcile.save/2` ran in a task): nothing to
trim, the save 146–150 ms, the longest read 26–27 ms; every line trimmed, the save 353–397 ms, the
longest read 172–186 ms (`begin_write/2` 149 ms and `end_write/2` 159 ms, applying and keeping the
trim; 19 and 22 ms with nothing to trim). `Buffer.snapshot/1` 11–13 ms, `Session.snapshot/0` 21 ms.

Live in a tmux pty (the worktree's build, scratch `XDG_*`, the ledger on), on 10 MB files of
100,000 lines:
- Ctrl-O, then `abc` typed 80 ms later: the file written trimmed, `abc` in the buffer, the status
  `[+]` (typed during the save, so unsaved).
- Ctrl-X with that unsaved: "unsaved: big.txt (kept for next time); quit again to leave"; Ctrl-X
  again quit. Reopened: "restored unsaved changes from your last session", `abcline 1…`, `[+]`.
- A first trimming save: "saving big3.txt…" on the status line from about 550 ms until the save
  ended at about 650 ms; Ctrl-O again during it: "still saving".
- Ctrl-O then Ctrl-X: "saving big4.txt… quits when done (quit again: leave now; Esc: stay)", and
  geex quit by itself once the file was written (trimmed).
- Ctrl-O then `cancel-save`: "save cancelled", the file untouched (10,000,000 bytes), the buffer
  clean; `cancel-save` again: "nothing is being saved"; Ctrl-X quit at once. No `terminating` or
  "the save failed" in the log.
- Key latency (a key typed 50 ms into a first trimming save, until it showed): 471–537 ms here,
  582–609 ms on main. With nothing to trim the runs were too noisy to tell apart (534 and 841 ms
  here, 563 and 700 on main), because a key on such a file shows ~230 ms after it is typed with no
  save at all, on main too (roadmap item 9: `Session.snapshot/0` is 21 ms of it, the rest not
  traced).

Tests: `test/geex/buffer/pending_write_test.exs` (9: the buffer answering between begin and end,
an edit during the write with the ledger reopening its synced text, a failed write, one write at a
time, the watcher seeing the pending text, anything else read again after, a dying writer, the
gate, a file changed on disk), `test/geex/loop/save_flag_test.exs` (5 + 3 doctests + a property
over where a cancel lands), `test/geex/loop/save_loop_test.exs` (21: Ctrl-O off the loop, still
saving, saving…, a key typed during a save, cancel-save before and during a write, save-all
stopped between files and during one, a real save cancelled never half-written, quit while saving
waiting, Esc, quit again before and during a write, the terminal closing, quit with unsaved edits
and disarming, `exit` typed, kept for next time with the ledger on); the loop tests that save let
it finish (`Geex.LoopSave.finish/1`); the catalog's `cancel-save` reworded off "under" (a search
test). 1756 tests + 211 doctests + 62 properties, green twice; `mix compile --warnings-as-errors
--force` clean; the new property also at `GEEX_PROPERTY_RUNS=10000`. Not checked: a save on a slow
or network disk; a save racing an outside write live (the re-read is tested); `save-all` over many
big files live; Alt+D during a save live (a test covers the refusal).

mod-verify's review found three more, each with a failing repro, all fixed: an attestation credited
during the write was lost when `end_write/2` put back the history it began on (an attestation
doesn't move the change clock; the save's edits are now made again on the current history); a
rename or delete during a write brought the old file back, and a close ended the buffer mid-save
(Session now holds the buffer first, `Buffer.hold/1`, refusing while a save writes; the loop refuses
to close a tab or pane its save has); and the quit warning and wait were drawn under the command
line and the settings view (a quit now closes them first). And nits taken: a command run from the
command line disarms the quit; Esc after a second quit says the cancel stands; a failed write
always has the file read again; the fast-forward's one snapshot is taken after its read again; a
cancel no longer kills the save's process (a kill during `git merge-file` left its temporary
directory); the Ctrl-O test in `assist_test.exs` lets its save finish; Alt+D for fast-forward in the
docs. Tests: in `pending_write_test.exs` the attestation (fails on the first version), a failed
write read again, the hold; in `save_loop_test.exs` the warning from the command line and the
settings view, a command disarming, a palette quit, Esc after a second quit, the wait from the
command line, a rename, delete and close refused mid-write with a rename going once it is done, a
rename the disk refuses releasing the hold, a tab close refused (each R test fails on its
mutant). 1766 tests + 212 doctests + 62 properties, green twice; `mix compile --warnings-as-errors
--force` clean.
Found, older than this branch and not fixed: renaming into a directory that isn't there re-keys
the buffer in memory and reports success, the file left where it was (`Session.rename_file`
reads `:enoent` as a never-saved buffer).

### 2026-11-16 — BUG-19 (a rename into a missing directory) and BUG-16 (the preview of a file that isn't UTF-8) fixed

On `save-followups`, after `save-off-loop` was merged to local main. BUG-19:
`Session.rename_file/2` refuses a destination whose directory isn't there
(`{:error, :no_directory}`), before touching anything; the TUI says "not renamed: src/ doesn't
exist" (or "lib/a.ex/ isn't a directory"). BUG-16: `Geex.Markdown.parse/2` turns each byte that
isn't UTF-8 into U+FFFD before the grammars see the text, so the preview renders it.

Tests: `session_test.exs` and `file_ops_test.exs` (BUG-19: an open file, a never-saved buffer, a
file as the directory, the words), `layout_test.exs` (BUG-16: a Latin-1 byte in a heading, bold, a
list item and a code block, rendered as the file with `?` in its place; fails on the old parse with
`ArgumentError`); the save-loop rename test that needed a disk failure now renames into a read-only
directory. Not checked: the preview of a non-UTF-8 file live (the layout test renders it). Reviewed
by mod-verify with the shutdown work on the same branch (the next entry).
1769 tests + 212 doctests + 62 properties, green twice; `mix compile --warnings-as-errors --force`
clean.

### 2026-11-16 — Shutdown during a save; BUG-20 (closing the terminal) fixed, BUG-21 logged (ADR-0035, ADR-0036)

On `save-followups`, after `save-off-loop` was merged to local main. The maintainer's answers on
shutdown during a save: a quit may cut a write short once geex has said it will, and two quits are
the whole of it ("if they try to exit we warn and then if they exit again it forces the exit"). So
the first quit during a save says "quits once saved (quit again cuts the save short; Esc: stay):
saving a.ts…"; the second leaves, cancelling a save whose write hasn't begun, or giving a write
under way 1 s ("leaving once written (cut short after 1 s): writing a.ts…") and then cutting it.
SIGTERM, SIGHUP and the terminal closing (`Geex.Loop.shutdown/0`) let a save finish for up to
30 s, whether or not its write has begun (2026-11-17), then leave in order. (Built first with a third quit to cut a write, the second only letting
it finish, and a 5 s shutdown wait; the review below is of that, and the last paragraph says what
changed.)

Found on the way (BUG-20): closing the terminal window (SIGHUP) ended the installed 0.7.0 on the
spot, its ledger lock and discovery file left (tmux `kill-server`, scratch `XDG_*`); `kill -HUP`
of a bare `elixir -e` exits 129. With SIGHUP handled, `Geex.TerminalIO`'s stop at the end of input
brought the tree down while the loop waited for a save: five of five closes during a 10 MB save
under `mix run` left the VM up with no application and `init` never asked to stop (inspected over
distribution: the geex application gone, `init:get_status/0` answering `{:starting, :started}`,
not stopping, the main process asleep in `Geex.run/1`). `TerminalIO` now stays after the end of
input and tells later subscribers.

Live in a tmux pty (scratch `XDG_*`, the ledger on), a 9.5 MB file of 100,000 lines each ending in
two spaces, Ctrl-O then the terminal closed (`kill-server`) or SIGTERM after a delay:
- Under `mix run` (the worktree's build): closed at 0, 0.15, 0.25, 0.3, 0.35 and 0.6 s, the file
  whole and trimmed every time, geex gone 1.2–1.5 s after, no lock, no discovery file, no
  "exited: shutdown" in the log. SIGTERM alone: exit 0, the shell's screen back. SIGHUP alone
  (`kill -HUP`, terminal open): exit 0, nothing left. A plain close with no save: gone, nothing
  left.
- From a release installed in a scratch directory (`GEEX_INSTALL_DIR`, `GEEX_BIN_DIR`; the real
  install untouched, still 0.7.0): closed at 0, 0.2 and 0.35 s and SIGTERM at 0.1 and 0.3 s, the
  file whole and trimmed every time, geex gone 0.15–0.55 s after, no lock, no discovery file, no
  `terminating` in the log.

Tests: `save_loop_test.exs` (the second quit's 1 s timer read and its end; quits after it not
leaving sooner; three quits back to back; Esc not calling a second quit off; the second quit and a
signal each closing the command line and the settings view; both warnings whole on 80 columns with
`lib/geex/loop/settings.ex [+]`; save-all's warning naming the file being written; the terminal
closing and `:geex_shutdown`, before and during a write, the 30 s timer read; after a signal, no cut
within 1 s; the wait ending, a stale word, a second signal keeping the first deadline, and a signal
after a second quit keeping its 1 s; Esc not calling a shutdown off), `cli_test.exs` (SIGTERM and
SIGHUP through a stand-in loop, or `Geex.stop/0` with none; SIGUSR2 ignored), `terminal_io_test.exs`
(new: the end of input said, to a later subscriber too, the process staying; fails on the old
stop). Not checked: SIGHUP on macOS; and, from the last paragraphs, a quit landing while a write
is under way live.

mod-verify's review found one required fix, with failing repros: the warning before the quit that
cuts wasn't reliably on screen. On 80 and 100 columns, a nested file with `[+]`, the status line
clipped it ("…then leaving (quit again: l"), and the first quit's "Esc: stay" too; a second quit
from the command line or the settings view, which draw over the status line, armed the cut with
the warning hidden; and three quits from one read (TerminalIO publishes a read's keys back to back,
ahead of the `:repaint`) cut the write before any frame showed it. And a write is not
milliseconds: ~10 ms at 1 MB, 54–129 ms at 10 MB, 187–212 ms at 30 MB, 257–281 ms for a first
trimming save of 10 MB (its measure, the ledger on). Fixed: the warning first and the basename
last; the second quit closes the command line and the settings view; a cut only once the warning
has been up 1 s. Nits taken: a shutdown is its own wait, which Esc doesn't call off (Esc after a
signal had left geex running under `mix run`, and its timer could cut a later wait short), its
deadline carrying a token and the test reading the timer (≈5,000 ms), its warning said on the
status line too and a cut held 1 s after it as after a second quit (the re-review's nits); the
10 s backstop under `mix run` too (`System.stop/0`), as OTP's handler stopped a wedged loop
there; `signals.ex` formatted and the long prose lines rewrapped; save-all's warning tested. Its
recovery check, run here too: a write cut halfway, the buffer stopped and reopened shows the cut
file, not dirty, and one undo brings back the text from before the save. Its repros (R1–R5) fail
on this code, and its re-review passed (10 of 13 mutants caught; the three it left are the cut
held 1 s after a signal, since tested, the first label's relative path, harmless with the warning
first, and the `mix run` backstop, which a test would risk ending the run through
`System.stop/0`). A terminal closed at 0.1 and 0.3 s into the
9.5 MB save under `mix run` after the fix: the file whole, geex gone within 2 s, nothing left.

Then the maintainer's answers to the two questions left open: the shutdown wait is 30 s, not 5 (a
slow network disk isn't cut), and the second quit forces the exit. So the third quit is gone: the
second leaves, a write under way given 1 s (`@cut_after_ms`, now also the deadline's timer, the
shutdown's `leave_by` reused) and then cut short; Esc no longer calls it off; quits after it
don't leave sooner (the burst and the held key, as before); a signal after it keeps its 1 s. A save
not yet writing at a shutdown is still cancelled: with nobody to warn, a shutdown is the second
quit, and the edits are in the ledger. The backstop in `Geex.CLI.Signals` is 35 s, past the wait.
Live under `mix run` (scratch `XDG_STATE_HOME`, `XDG_CONFIG_HOME`, `XDG_RUNTIME_DIR`; the data
dir is mise's too, so a scratch `XDG_DATA_HOME` breaks the launch): a 70 MB file of 700 lines, one
edit, Ctrl-O and a quit drew "quits once saved (quit again cuts the save short; Esc: stay): saving
wide.txt…" whole on 120 columns; the second quit left within 1.3 s, the file whole both times
(once written, once the save cancelled before its write, the file as it was). A 19.8 MB file of
300,000 lines each ending in two spaces: the first save's trim holds the buffer, so the quits
queued until the save was done and geex left 2.7 s after the second, the file whole and trimmed
(the per-key cost of a big file, not this change). A million-line file: one key took over 1.5 s
to paint, so the quits were handled before the save's write began, and it was cancelled. A FIFO in
place of the open file, to make a read hang (a stalled network disk): the save, stuck in its first
read, was cancelled at the second quit and the loop left at once, but the VM didn't stop: 22 s
from the scratch release, never under `mix run`. Logged as BUG-21, open: OTP's one file server
stuck in the read (the crash dump), every `File` call that isn't `:raw` queued behind it; under
`mix run` Mix's own stop is one of them, and nothing on `init:stop/0`'s way has a time limit
(mod-verify's re-review corrected my first reading, that the file server couldn't be killed). Not
checked live: a quit landing while a write is under way (the fast-forward's read comes first and
hangs the same way; the 1 s path is checked by tests).

mod-verify's re-review of the two quits: passed, 17 of 19 mutants caught. The two it left are
pinned now: a test waits for the real 1 s timer (a timer carrying another token passed, since
every test sent the word itself), and `cli_test.exs` asserts the backstop comes after the wait and
the last session's 2 s keep. The first warning, 9 columns longer and after the file's name, was
clipped on 80 columns for ordinary names (only up to 4 characters with behind on the line), so
while a quit waits the warning leads the status line, the name, `[+]` and behind giving way; the
80-column test has a 28-character name, `[+]` and behind, and reads all three warnings from the
start of the row; and a press where "behind disk" would be, on the warning then, no longer
fast-forwards (its verify of that found it; a test). The `:now` label's "1 s" comes from
`@cut_after_ms`; the Esc clause's comment
names `cancel-save`, the only way left to its "stops after this file". Its view of my reading of a
shutdown as the second quit: safe (nothing on disk touched, the edits in the ledger), but it loses
Ctrl-O then the window closed at once, before the save's gate; its lean is to let that save run
under the 30 s deadline. Asked of the maintainer.

2026-11-17, the maintainer's answer: the warning covers a quit, but closing the window shows none,
so a save the user asked for isn't cancelled there. A shutdown now lets the save run, whether or not
its write has begun, a save-all to its last file, under the same 30 s deadline ("leaving once saved
(quit again cuts it short): saving a.ts…"); a `cancel-save` already made stands; a signal after a
second quit changes nothing (its 1 s stands). Cut short, by a quit once the warning has been up 1 s
or by the deadline, a save not yet writing is cancelled first, so no write begins while the VM
stops. Tests: the terminal closing and a signal letting the save run before and during its write, a
save-all to its last file, a `cancel-save` standing, the 30 s timer read, a quit or the deadline
after a signal cancelling a save not yet writing; four mutants (the quit and the deadline leaving
without that cancel, a signal after a second quit taking it over, a shutdown cancelling as before)
each fail one. Live under `mix run` (scratch state, config and runtime dirs): a 70 MB file of 700
lines, an edit on its first line and its last line changed on disk, so the save merges first; Ctrl-O
and the terminal closed (`kill-server`) 0.05 and 0.2 s later, the test suite running alongside: the
file written 1.4 s after the close with both changes, geex gone 2.8–3.0 s after it, no lock or
discovery file left; a close with no save, gone in 1.2 s. Not reviewed by mod-verify: the maintainer
okayed the commit with the change.
1788 tests + 212 doctests + 62 properties, green twice; `mix compile --warnings-as-errors --force`
clean.

### 2026-11-17 — BUG-21 fixed: the stop is bounded at 10 s (ADR-0036)

On `bug-21`, from local main 1cb860d (save-followups merged). `Geex.StopWatchdog`: the loop arms it
as it leaves, and so do `Geex.stop/0`, `Geex.CLI` on its quit and the signals' backstop; 10 s after
the quit it asks `Geex.TerminalIO` to put the terminal back (`restore/1`), logs a warning and syncs
the log (given 1 s), and halts with status 0. Its group leader is the VM's `user` process, so geex's
application master doesn't kill it as the application stops; off under `mix test` (`stop_watchdog`).
`Geex.TerminalIO` finds `sh` once at start: a probe in a plain VM with a read hung on a FIFO found
`File.exists?/1`, `:os.find_executable/1` and `System.cmd("sh", …)` all waiting behind the file
server, while `System.cmd("/bin/sh", …)`, a `spawn_executable` port, `:raw` reads and `:prim_file`
answered at once.

Live in a tmux pty (scratch `XDG_STATE_HOME`, `XDG_CONFIG_HOME`, `XDG_RUNTIME_DIR`), geex started
from an interactive shell in the pane: a small file, an edit, the file replaced by a FIFO, Ctrl-O,
two quits. The old build (the save-followups build in the scratch install): gone 22.0 s after the
second quit, the lock and the discovery file left; the shell's tty modes read after it were `isig
ixon icanon echo`, so the VM put them back as it exited, and the `sh` change only shortens the
restore. The new build under `mix run`: gone 10.1 s after the second quit (it never was), the
warning in the log, the modes back. From a release built from this branch and installed in a scratch
directory (`GEEX_INSTALL_DIR`, `GEEX_BIN_DIR`; the real install untouched, still 0.7.0): gone 10.1 s
after, the same. (Armed first at `Geex.stop/0`, it was 12.1 s: the last session's 2 s keep, which
times out behind the stuck read, then the 10 s; the loop now arms it before the keep.) The loop
itself wedged (mod-verify's recipe: a clean open file swapped for a FIFO, which the watcher reads,
then `open b.txt`), SIGTERM: gone 45.1 s after it from the release and under `mix run`, the
backstop's 35 s then the watchdog's 10 s, the modes back. The lock and the discovery file are still
left (swept at the next start). A normal edit, Ctrl-O and quit: 0.1 s from the release, 1.1 s under
`mix run`, nothing left, no warning, the file saved.

Tests: `stop_watchdog_test.exs` (new: off under test, `Geex.stop/0` arming nothing, and with the
gate on arming it; the restore first, then the halt, the warning logged; a second arm keeping the
first deadline; its group leader the VM's `user` process when armed from a process led by another;
halting with the terminal process gone; the limit's range), `terminal_io_test.exs` (a restored
terminal left by a second restore and by the stop; nothing drawn after it). Eight mutants (no group
leader, the gate ignored, no restore, the stop or a second restore redoing it, `Geex.stop/0` not
arming, the halt before the restore, drawing after the restore) each fail one. Not checked: the
binary's entry process stuck in its first opens (the backstop's own arm covers it; found by
reading); the 1 s cap on the log's sync live; macOS; the save's own read and write `:raw` (not done:
until the stop, one file that hangs still stalls every other `File` call).

mod-verify's review: passed, with two test gaps and a hole taken. A `Geex.stop/0` that armed nothing
passed the suite (a test with the gate on), and so did a halt before the restore (`assert_receive`
doesn't see order). Under the binary the backstop reached the watchdog only through `Geex.CLI`'s
`receive`, which comes after its startup opens: a path on a disk that hangs would leave it stuck
there, so the backstop arms the watchdog itself. Nits taken: the warning and the log's sync in a
process given 1 s (a log rotating behind the stuck file server made the sync wait 5 s and lose the
line, its probe); `Geex.TerminalIO` drawing nothing once restored; the loop arming it before the
last session's keep, so the 10 s run from the quit; the status worded as a normal stop's (exit 0
kept: a nonzero one would make git abort a commit with geex as `$EDITOR`); the signals' and the
watchdog's docs. Its probes: a `user`-led process outlives an application's stop, and fired with the
application's stop callback hung; 50 arms at once, 20 rounds, one watchdog each time; a normal stop
is at most about 5 s plus under 1 s (the buffers' shutdown cap; a ledger's close entry and fsync are
`:raw`), so 10 s never cuts one. Its trace of the FIFO run under `mix run`: the watchdog's
`restore/1` put the terminal back, `terminate/2` never ran. It also reviewed b7d89f0 (a shutdown
letting a save run): passed, eight mutants caught.
1797 tests + 212 doctests + 62 properties, green twice; `mix compile --warnings-as-errors --force`
clean.

### 2026-11-18 — BUG-22 fixed: the user's files without OTP's file server; a FIFO is never opened; BUG-23 fixed (ADR-0035)

On `raw-files`, from main b6a10f2 (BUG-21 merged and pushed). `Geex.Disk`: geex's calls on the
user's files run in the caller, `:raw` or through `:prim_file`, and `read/1` and `write/2` refuse
a FIFO, a device or a socket at once (`{:error, :not_regular}`). The buffer's load and save,
reconcile's reads, the session, the loop's and file ops' checks, the tree and its watcher, the
preview, search's link following and `geex FILE`'s checks use it; geex's own files stay on `File`.
Ctrl-O, `fast-forward` and the preview say a file is now a FIFO. A probe in a plain VM, the file
server held by a read of a FIFO, sorted the calls that wait from those that don't (bugs.md BUG-22);
among them `File.regular?(path, raw: true)` waits, `[:raw]` doesn't. A missing `:prim_file`
function fails `mix compile --warnings-as-errors` (checked with a misspelled one).

Live in a tmux pty (scratch `XDG_STATE_HOME`, `XDG_CONFIG_HOME`, `XDG_RUNTIME_DIR`), geex started
from a shell in the pane, each case on a fresh scratch repo. A clean `a.txt` replaced by a FIFO,
then `open b.txt`: the `bug-21` build (a release in the scratch install, 0.7.0+1cb860dc…dirty)
wedged with the command line still showing, two Ctrl-X did nothing, and a SIGTERM ended it at 45.1 s
(the watchdog's warning in the log). This branch under `mix run`: `b.txt` opened, typing landed,
the tree dropped `a.txt`; gone 1.17 s after the second quit (the first named `b.txt` unsaved), exit
0, the shell's modes `isig ixon icanon echo`, no lock or discovery file, no warning. From a release
of this branch installed in a scratch directory (0.7.0+b6a10f28…dirty; the real install still
0.7.0): the same, gone in 0.06 s. An edit, the FIFO, Ctrl-O, two quits: the old build showed
"saving a.txt…" until the second quit, gone at 10.0 s (the watchdog); this branch said "not saved:
the file is now a FIFO, a device or a socket" at once, the buffer kept `[+]`, gone in 1.19 s
(`mix run`) and 0.06 s (release), the FIFO untouched. A normal edit and Ctrl-O from the release
wrote the file; `open b.txt` after an outside append showed it.

Tests: `disk_test.exs` (new: each call as `File`'s, a name with `é` and a space among them; a
FIFO, a link to one and `/dev/null` refused at once, the FIFO left; the file server held by a read
of a FIFO, `File.exists?/1` waiting and each of fourteen `Geex.Disk` calls answering; the modules
that touch the user's files read for a `File`, `:file`, `:filelib` or `Path.wildcard` call),
`reconcile_test.exs` (the watcher skipping a FIFO at once; `fast_forward/1`, `save/2` and
`Buffer.save/2` answering `:not_regular`, the edit kept), `save_loop_test.exs` (Ctrl-O's and
`fast-forward`'s notices), `test/support/fifo.ex`. Eight mutants (`Disk.read/1` or `Disk.ls/1`
through `File`, no FIFO check, the save's read, the watcher's read, the preview's reader or the
loop's `open` check back on `File`, no Ctrl-O notice) each fail a test. Not checked: a real network
mount that stalls (the FIFO and the held server stand in); macOS (CI is Linux; `mkfifo` and the
read-write open that ends a test's read are POSIX and Linux); the loop's own checks on a stalled
mount, left as is.

mod-verify's review: passed. It sorted every `File`, `:file`, `:filelib`, `Path.wildcard`,
`Path.expand`, `System.cmd`, `find_executable` and `tmp_dir` call in `lib/` and traced every request
`file_server_2` got through a broad live session under `mix run` (open, edits, Ctrl-O, an outside
append and `fast-forward`, the preview, new, mkdir, rename, delete, `search-project`, replace-all,
`!ls`, the tree, edits, Alt+F, a symlinked file, save-all, two quits): 2,073 calls, none naming a
project path. It found `:prim_file` and `File` the same on names with a Latin-1 byte, a NUL, an
empty name, a trailing slash, iodata, a 300-byte name, a link loop, a write through a dangling
link, missing permissions and relative paths after `File.cd!/1`; ran the held-server test 40
times, and 40 more under 12 busy loops, clean; and repeated both live cases (gone in 1.05 s and
1.06 s). Taken: BUG-23 (a link to `projł` crashed the loop on `search-project`, older than this; a
test follows links to `projł`, `日本` and `café`, and the old line fails it); "holds only the
caller" said to last until ten calls hang (its probe: ten hung reads of FIFOs stop every other file
call and the terminal's writes; the tree checks 8 files at a time), with a lower limit for the
tree's checks noted, not taken; the look-then-open gap in `Geex.Disk`'s doc; CLAUDE.md naming
geex's config and data directories too; the test releasing its second FIFO.
1808 tests + 212 doctests + 62 properties, green twice; `mix compile --warnings-as-errors --force`
clean.

### 2026-11-18 — Deployed `0.7.0+ff1f2607.89a87236` (main ff1f260: everything since 0.7.0)

`mix geex.deploy` at the maintainer's word, after the ship bar on ff1f260 (1808 tests + 62
properties + 212 doctests green twice, `--warnings-as-errors --force` clean; `tree_sitter_wasm`
clean at 89a87236). install.sh kept 0.7.0 as the previous version and removed
`0.6.0+b78ceb97.89a87236`. Checked live with a scratch `XDG_STATE_HOME` in a tmux pty, in a
scratch git repo: `geex --version` prints the version and exits 0, `geex --frob` exits 2;
`geex highlight some.json` prints it in colour; `geex a.txt`, typing `Zz ` and Ctrl-O wrote
`Zz hello` to disk, and one Ctrl-X left (status 0, nothing unsaved); the attestation discovery
file named the installed `beam.smp` while it ran and was gone after; `geex notes.txt` holding
`IO.puts("x")` opens it and prints no `x`; `geex .` shows the tree with a `[scratch]` buffer;
after each Ctrl-X tmux reported the alternate screen off and the cursor visible, read before
anything was typed at the prompt; the log reads "loading code in embedded mode" for this version
with no `terminating` lines, and there's no crash dump. Not checked: a bare `geex` in a repo, the
last session coming back, the first quit's warning with unsaved edits, a save off the key loop on
a big file, closing the terminal during a save, a macOS build; no release was cut, so not the
release CI.

### 2026-11-19 — An agent's Bash changes credited "while"; every revert shows what it takes back (ADR-0032, ADR-0033)

On the branch `bash-credit`, ADR-0032's and ADR-0033's 2026-11-18 amendments (accepted
2026-11-19). `geex-attest.sh` gains a PreToolUse step that snapshots the git work trees a Bash
call may touch, and its PostToolUse step sends each changed file with `"during": "Bash"` and the
program's name; geex reads both, keeps them through the actor, the spool's chain, the ledger and
the edits log, and says "while" wherever it names the writer. `Alt+R` and `Alt+Shift+R` now
plan, mark the lines and ask y/n before reverting (`Buffer.plan_revert/3`,
`Buffer.apply_revert/2`, `Geex.Revert.lines/1`).

Tests: the payload against `bash.jsonl` in scratch git repositories (a clean, a dirty, a created
and a deleted file; a file written back unchanged; CRLF under `core.autocrlf`; a `cd`, a
`git -C` and an absolute path into three work trees from a cwd outside git; the program past
`cd`, assignments and wrappers, never the command line; a background call; no git; a silent,
`0600` PreToolUse that writes no `*.json`; a PreToolUse for another tool writing nothing; a
denied call's snapshot swept; spooled with `during` and without `program`); one end to end from
the payload through `POST /attest` into a held buffer credited at the fast-forward; the intake's
refusal of a garbled `during` and its dropping of a bad `program`; the actor, chain, ledger, edits
log and reopen notice; the status line, edits pane and `╎`; the revert preview's question, `y`,
`n`/Esc, one hunk, a buffer changed while asking, an immediate refusal, and the tint, the cursor's
line included. 1836 tests + 62 properties + 213 doctests green twice; `mix compile
--warnings-as-errors --force` clean.

Live, in a tmux pty with scratch `XDG_STATE_HOME` and `XDG_RUNTIME_DIR`, geex from the branch on a
scratch repository's file: the real payload run around `cd repo && sed -i …` (PreToolUse, the
change, PostToolUse, with the session's cwd elsewhere); geex held the file behind disk; `Alt+D`
showed `╎` on the two changed lines in the session's colour and `✎ claude-code/56544d6f · turn
a333… · while sed` on the status line; the edits pane read `notes.txt  claude-code/56544d6f
(while Bash)`; `Alt+Shift+R` asked "revert 2 hunks (changed while claude-code/56544d6f ran sed)?
(y/n)" with both lines tinted; `y` reverted both ("reverted the change made while …"), and on a
second run Esc said "nothing done" and left them. The live run found the cursor's line untinted
(the current-line tint painted first); fixed, with a test, and seen fixed on the rerun. Measured:
the PreToolUse step ~1.3 ms for a non-Bash call; for Bash ~16 ms in geex's repository, ~60 ms in
a 60,000-file one, ~128 ms there with 50 changed files.

Not tested: a real Claude Code session through captAInHook (it needs the maintainer's PreToolUse
registration), so whether the envelope's `cwd` follows an earlier `cd` is unseen; macOS (`shasum`,
BSD `find`); a git older than 2.43; the deep property run (no property changed).

### 2026-11-19 — The verifiers' findings on the Bash credit, fixed (ADR-0032, ADR-0033)

On `bash-credit`, after ba6883f: `verifier` checked the payload and `verifier-two` geex's side,
each in a standalone clone. Fixed, each with a test: PreToolUse spinning on a `~` that isn't a
home (`npm install lodash@~4.17.21`, `git show @~2`: under a second now); `created` claimed for
files that existed (inside an untracked directory, ignored, `git rm --cached`): new only when the
snapshot proved the path absent; an edit staged in the same call missed (before from HEAD); a
call with no nameable program sending nothing; paths with a space dropped (`-z`); symlinks
hashed; PostToolUse over budget (now ~600 ms at its 150-file cap with a live listener, was
3,017 ms for 200) and leaving temp files when cut (none now, checked with a SIGTERM to its
process group); `.snap.tmp.*` never swept; the snapshot carrying no session or time (another
session's or an hour-old one is refused); the program past `sudo -u`, `nice -n`, `env -u`; the
spool reading a garbled `during` as absent (dropped now); the `Alt+D` notice and the log lines
without "while"; the tint invisible under the terminal theme (reverse video now); the tint
spilling onto the line after a taken-back insertion; a damaged `during` in geex's own files read
as absent ("unknown" now). The two mutants verifier-two found surviving (the frame wiring,
`Revert.lines/1`'s merge) now die: a test reads the painted frame through the renderer, and
`doctest Geex.Revert` runs.

1850 tests + 62 properties + 215 doctests green twice; `mix compile --warnings-as-errors --force`
clean.

Held for the maintainer: git running repository-configured code (fsmonitor, smudge filters) in
work trees a command merely names, before the permission prompt.

Not tested: a real Claude Code session through captAInHook; macOS.

### 2026-11-19 — The Bash credit's second review: the starting commit (ADR-0032)

`verifier`'s re-check of the rev 2 payload confirmed every first-round fix and found one new
wrong claim: a `git reset --soft HEAD~1` (or a mixed reset) in the call credited a file whose
disk never changed, because a clean file's before was read from HEAD after the call moved it.
Fixed: the snapshot records each tree's HEAD at PreToolUse and reads `<sha>:path`. Also fixed:
duplicate POSTs when one changed file was unreadable (the `shasum` fallback hashed the list a
second time; one hasher now), the 150-file skip silent (a stderr line now, counted before any
per-file work), delivery's temporary directories left by a budget kill, a nested repository
sending a file twice (deduplicated by path), a named path through a symlinked directory (resolved;
one leaving the tree skipped), and the program behind `time -p`, a subshell, a `# comment` line
and `\` continuations. Tests for each: resets soft and mixed and a commit in the call (nothing
claimed; the commit is a miss), an unreadable file, the skip's stderr, the four program shapes,
the symlinked directories. The script's header, the ADR and the README now say what is and
isn't credited, a named ignored file the call makes included.

### 2026-11-19 — The Bash credit's third review: the cap counts real changes (ADR-0032)

`verifier`'s rev 3 check confirmed every rev 2 fix (resets and a commit in the call claim
nothing, an unreadable file costs only its credit, the skip's stderr line, nested repositories,
symlinked directories, the four program shapes) and hunted the new code without a find (an
unborn and a detached HEAD, `git checkout other`, a link loop, a symlinked cwd, an outer tree
tracking an inner one's file). One regression: the 150-file cap counted every file listed, not
the files that changed, so 160 untouched untracked files hid a real edit and the stderr line
said "161 files changed". Fixed: the cap counts a moved hash, an absent file that now exists, and
a file listed only now, before any per-file git. Also: a new file's location is resolved again
at PostToolUse, so a dangling link the call makes real can't credit a file outside the tree (and a
new file at the top of the tree still is). Tests for both; the 151-change skip still says so.

### 2026-11-19 — The Bash credit runs nothing a repository configures (ADR-0032, item 8)

`verifier` verified rev 4's payload (the cap counting real changes, the PostToolUse
re-resolve; no regressions; timing under budget). Then item 8, at the maintainer's word: the
payload runs git before the permission prompt, in work trees a command merely names. Shown in a
scratch repository first: a plain `git status` ran a configured clean filter (on a file touched
since the last status) and `core.fsmonitor`; with the overrides set through `GIT_CONFIG_*`,
neither ran, `cat-file --filters` returned the raw bytes, and `--no-optional-locks` left
`.git/index` alone. Built: one wrapper (`gs`) for every git call in the Bash steps, a file with a
filter attribute skipped, `--ignore-submodules=all`. Test: a repository with a trap on
`core.fsmonitor` and a filter's clean, smudge and process, named by a `cat` and a `sed` from a cwd
outside it: no trap ran, the index's mtime is unchanged, the plain file is credited with the
right before and the filtered one isn't; the same test fails with the overrides removed. The
150-file skip now says "files to compare" (a reset can list files whose disk never changed).

### 2026-11-19 — The Bash credit: no lazy fetch, git 2.31 or newer, one timeout per hung geex (ADR-0032)

`verifier`'s check of item 8 found two more ways a repository's code could run, both shown with
a planted program: a partial clone's lazy fetch (its remote's `uploadpack`, from `git status`
at PreToolUse when `core.autocrlf` reads a missing index blob, and from `cat-file --filters` at
PostToolUse), and any git older than 2.31, which ignores `GIT_CONFIG_COUNT` (a 2.30.9 build ran
the fsmonitor, the filters and the fetch). Fixed: `GIT_NO_LAZY_FETCH=1` on every git call, a
tree with `extensions.partialClone` or a `remote.*.promisor` refused, and a `git version` check
(below 2.31: no snapshot, no Bash credit, one stderr line). Also: the overrides exported once
per tree (PostToolUse at 150 files ~670 ms warm here; `verifier` measured a median of 858 ms
over five runs, still under the budget), and a geex that never answers skipped after
one timeout. Tests: a partial clone with a trapped `uploadpack` at both steps (refused, nothing
runs, nothing sent); a fake `git version` of 2.30.9 (no snapshot, the stderr line, nothing
sent); a socket that accepts and never answers beside a live listener, 32 files in under 2.5 s,
all 32 delivered to the live one. The version gate's and the hung-geex skip's tests fail with
each removed.

### 2026-11-19 — Merged `bash-credit` (b31d68f); deployed `0.7.0+b31d68f9.89a87236` (ADR-0041)

At the maintainer's word: `bash-credit` merged into main and pushed, then `mix geex.deploy` after
the ship bar on the merge (1861 tests + 62 properties + 215 doctests green twice,
`--warnings-as-errors --force` clean; `tree_sitter_wasm` clean at 89a87236). install.sh kept 0.7.0
as the previous version and removed `0.7.0+ff1f2607.89a87236`; the payload link now names the new
version's `geex-attest.sh` (the verified script, sha256 b5bd9853…). Checked live with scratch
`XDG_STATE_HOME` and `XDG_RUNTIME_DIR` in a tmux pty: `geex --version` names the build; the
installed geex on a scratch repository's file, the installed payload run around `cd repo && sed
-i …` from a cwd outside it; after `Alt+D` the line shows `╎` and `✎ claude-code/56544d6f · turn
a333… · while sed`; geex.log says "credited while claude-code session … ran sed"; Ctrl-X left with
status 0, the alternate screen off and the cursor shown; the discovery file gone; no
`terminating` lines. Not checked: a real Claude Code session through captAInHook (it needs the
maintainer's pre-tool-use registration, which this build makes useful), macOS.

### 2026-11-19 — The Bash credit, live with a real Claude Code session through captAInHook (ADR-0032)

The first live run. mod added `pre-tool-use` to the `geex-attest` entry in
`~/.captainHook/handlers.json` at the maintainer's word (a backup kept; `handlers.json` is a link
into dotfiles, and captAInHook reloaded it only after a `touch -h` on the link, filed with
captAInHook); mod saw the PreToolUse step answer a Noop in 39 ms. This session's own Bash calls
were the agent, against the installed `0.7.0+b31d68f9` geex (scratch `XDG_STATE_HOME`, the real
`XDG_RUNTIME_DIR`) on a scratch repository's file:
- `cd <repo> && sed -i s/beta/BETA/ notes.txt`: held, and after `Alt+D` the line showed `╎` and
  `✎ claude-code/88820b29 · turn 9227… · while sed` (this session's id); geex.log "credited while
  claude-code session 88820b29-… ran sed".
- A `cd <repo>` left in Claude Code's shell by an earlier call, then `pwd; sed -i s/gamma/GAMMA/
  notes.txt` with no `cd` and a relative name: credited too. So the envelope's `cwd` follows an
  earlier `cd`, which answers ADR-0032's open question; the cwd's tree alone found the file.
- PostToolUse under captAInHook delivered both; no errors; a clean quit; no `terminating` lines.

Found: the second credit read "while pwd", the program rule taking the command's first part (the
maintainer's yes to skipping parts that only read, next).

### 2026-11-19 — The Bash credit's program skips parts that only read (ADR-0032)

On the branch `bash-label`, at the maintainer's yes after the live run's "while pwd": the payload
names the first part of the command that does more than read; a read-only program (`pwd`, `ls`,
`cat`, `grep`, `echo` …) is passed over unless that part redirects into a file other than
`/dev/null`. Test: `pwd; sed …` → sed, `ls -la && cat a | grep 0; python3 x.py` → python3,
`echo start; echo hi > a.txt` → echo, `ls > /dev/null; perl -pi …` → perl, `sed … 2>&1; echo
done` → sed, `cat a.txt` alone → cat. Writing it found a jq trap: an argument is a closure re-run
on the current `.`, so the word list built from the part broke `sudo -u root sed` (it read
"root") until it was bound to a variable first; the existing wrapper test caught it.
`verifier`'s check then found two label regressions, fixed with a test for each shape: a copied
descriptor after a read-only part labelled "1" or "2" (`cat a 2>&1; sed …`, `echo hi >&2; sed …`:
the `&` split `2>&1`), and `>|` or `&>` gave the file name or nothing. Redirections are now
normalised before the split (a copied descriptor dropped; `&>`, `&>>`, `>&`, `>|` read as `>`);
an assignment-only part (`FOO=1; sed …`) no longer wins; a quoted `"/dev/null"`, `/dev/stdout`,
`/dev/stderr`, `/dev/tty` or `/dev/fd/N` isn't a write; `command -v x` is a lookup, not `x`.

### 2026-11-19 — Merged `bash-label` (466d4ff); deployed `0.7.0+466d4ff0.89a87236` (ADR-0041)

At the maintainer's word: `bash-label` merged into main and pushed (with the live-run entry,
afdbbe8), then `mix geex.deploy` after the ship bar on the merge (1862 tests + 62 properties + 215
doctests green twice, `--warnings-as-errors --force` clean). install.sh kept `0.7.0+b31d68f9` as
the previous version and removed 0.7.0; the payload link names the verified script (sha256
8180e1e3…). Live, through captAInHook: this session's `cd <repo> && pwd; sed -i s/beta/BETA/
notes.txt` against the installed geex (scratch `XDG_STATE_HOME`, the real `XDG_RUNTIME_DIR`)
showed `╎` and `✎ claude-code/88820b29 · turn 70d8… · while sed` after `Alt+D` (it read "while
pwd" before), geex.log "credited while … ran sed", a clean quit. Not checked: macOS.

### 2026-11-22 — BUG-24, BUG-25: symlinks and dot folders in the tree (ADR-0034)

On the branch `tree-links`, the maintainer's report and choices (ADR-0034's amendment): a dot
folder is listed and watched like any other, never `.git`, `.hg` or `.svn`; a symlink to a file is
a file; a symlink to a folder is a folder marked `↗`, listed when opened in a process of its own,
a link inside it a link again (no loop can run away), a reload listing the open ones again; a
dangling link left out. Reproduced first in a scratch repository, git mode and walk mode (the
table in bugs.md). Tests: `Geex.Tree` in both modes (a linked file, a linked folder inside the
root and one outside it, a dangling link, a link inside a linked folder back to the root; dot
folders and the three version control ones); the index and rows (`put_links/2`, `put_listed/3`,
`unlisted_link?/1`, a listed link still marked); the watcher (a dot folder watched, `.git` and a
link back up not); through the loop (a linked folder unlisted until Enter, listed on its answer,
not listed twice, listed again after a reload; the painted tree's `linked/ ↗` and `.config/`).
1868 tests + 62 properties + 218 doctests green twice; `mix compile --warnings-as-errors --force`
clean. Live in a tmux pty
(the branch under `mix run`, a scratch `XDG_STATE_HOME`), on a home-like folder outside git: the
tree showed `.aws/ ↗` (a link to a folder elsewhere), `.config/` and a linked file; Enter on
`.aws/` listed its `config` and it stayed marked `↗`; `.config/app/conf.toml` opened down;
Enter on the linked file opened it; no `terminating` in the log. Not tested: a linked folder on a
slow mount (it lists in its own process, the loop never waits), macOS.

### 2026-11-22 — BUG-24's review: a linked folder listed one level at a time (ADR-0034)

geex-verifier's review of the `tree-links` patch (4d202bdb) passed the ship bar, the git and walk
modes, the watcher, a link loop opened three deep, a dying listing, the `:DOWN` refactor and a
live run (mouse, `d`, `r`, Ctrl-O through a link, Alt+F), and failed three: F1, a folder made
inside a linked folder (`mkdir .aws/foo`, or a new file's ancestors) broke every later read of
the tree (`put_dir` reached into `:link`: BadMapError in the reader); F2, a reload hid an open
linked folder's rows and moved the highlight off them (to another row, where Enter or `d` would
act); F3, the loop indexed a linked folder's whole listing (670 ms for a link to `/usr`'s 104k
files, again after each reload). With the maintainer's choice, a linked folder is now listed one
level at a time (`Tree.list_level/2`, the level built in the lister: F3 is one directory); a
folder in it is `:dir` until opened; `put_dir` stops at a folder not listed yet (F1); a reload
carries the listed levels into the fresh index and lists the open ones again (`Tree.carry/2`,
F2); `want` is honoured when a level lands. Tests: the level listing (a `:dir`, a link back to
the root, no `.git`), `put_listed/3` merging a re-listing without losing what's open below,
`put_dirs` stopping at `:link` and `:dir`, `carry/2`; through the loop, one level then the next,
F1 (a made folder under a link, then a reload, then a new file shows), F2 (the highlight on a file
inside an open link survives a reload and its re-listing), and `want`. The F1 and F2 tests fail
with each fix undone. The watcher's doc comments and BUG-24's fix description corrected. 1874
tests + 62 properties + 219 doctests green twice; `mix compile --warnings-as-errors --force` clean.

### 2026-11-22 — BUG-24's second review: carried along the open paths only (ADR-0034)

geex-verifier's check of rev 2 (6e9ac513) confirmed F1–F3 fixed (made folders three deep under a
`:link` and a `:dir`, three open levels keeping the highlight through a reload and its
re-listings, 4 ms in the loop for a 5,000-entry level, `want`, rename and delete with levels
open, a child listing in flight while its parent re-lists) and failed two new ones, both from
`Tree.carry/2`: N1, a closed linked folder reopened after a reload showed its old listing
(`carry` kept closed levels, and opening listed only unlisted ones); N2, `carry` rebuilt the whole
fresh index on every reload, links or not (150–300 ms at 1M files: an O(N) cost in the loop the
branch had added). Now `Tree.carry/3` walks only the open paths (a reload with nothing open
returns the fresh index itself, the same term), a closed level goes back to not listed, opening a
listed level lists it again, a file operation lists the open levels again (a `mkdir` inside an
open linked folder showed only at some later reload), and a re-listing drops what was listed below
a folder whose kind changed on disk (it kept a `:dir`'s listing under a new link, without its ↗).
Tests: `carry/3` (open kept, closed back to `:link`, `:erts_debug.same/2` for nothing open, a link
gone or a plain folder not carried), the kind change, and through the loop: reopening relists,
and a file operation's answer relists. ADR-0034's costs now name `search-project` too; the roadmap
says one level at a time. 1877 tests + 62 properties + 219 doctests green twice;
`mix compile --warnings-as-errors --force` clean.

### 2026-11-23 — CI red on the tree-links merge: the watcher's folders in the disk's order (ADR-0034)

CI on main failed one test after 6eded10 was pushed (geex-mod's report): watcher_test expected
`["new", "new/.hidden", "new/a", "new/a/b"]` and the runner gave `new/a` before `new/.hidden`. The
same set: `Watcher.new_dirs/2` kept each level in `Geex.Disk.ls` order, which is the filesystem's
(ext4 hashes it); before BUG-25's fix `.hidden` was skipped and the level held one folder, so the
order never showed. A test bug the branch brought in, passing here by luck. Now `subdirs/1` sorts
each level, so the order, and the `@max_dirs` cut past the cap, never depend on the disk. Test:
folders made in a shuffled order come back sorted per level; it fails three runs out of three
with the sort removed. The other tests added with BUG-24/25 compare sorted lists, maps, rows in
`Tree.rows/2`'s own sorted order, or rows looked up by path (checked). The runner's order can't
be reproduced here (ext4 hashes with a per-filesystem seed); geex-verifier checked instead with
`Geex.Disk.ls` reversed and shuffled: unfixed, only this test failed in the whole suite; fixed, it
passed under all ten orders. CI confirms on the push.

### 2026-11-23 — Clickable output: links in the output pane, a click opens one, Alt+N steps them; BUG-26 (ADR-0042)

Built on `clickable-output` from ADR-0042's amendment of the day (in place of ADR-0055, parked).
`Geex.Loop.Resolver` finds where each finished output line points off the loop (one process per
pane, one batch in flight, each path asked about once); `Geex.Loop.Output` keeps the answers by
line number through trims; links draw underlined in the accent; a click on one opens it; `Alt+N`
steps a `!` command's locations (the list started last), and a project search's by the same
answers, so it no longer looks at the disk per line in the loop (BUG-26).

Tests (`test/geex/loop/clickable_output_test.exs`, 12 + the resolver's doctests): two properties
(a line has a link exactly when its answer names a file, through batches answered in any order,
more lines and trims; `next_link/2` stops at the next linked line, wraps, skips none), the trim
example, the resolver (answers in order, each path asked once; it ends with its owner; `stop/2`
ends one held by a disk that never answers), and through the loop: only real files under the
root are links (a clock, `localhost:5173`, a missing file are not) and their cells are underlined
in the accent; the hint names Alt+N only while a line is a link; a click beside a link highlights,
on it opens at line:col; a link whose file was deleted says "no such file here"; Enter before the
answer still opens; Alt+N one stop per line with the wrap notice, then `q` and Alt+N searches the
file; a `!` naming no file gives Alt+N back; a project search whose resolver calls lib/a.ex
missing steps past it though the file is there (the loop doesn't look); a stalled disk: no links,
keys and Enter still work, `q` kills the held resolver. `location_span/1`'s property (the span is
exactly the location's text, either form, any indent) in text_test; the project-search and shell
tests deliver the resolver's answers in their `ran/1`. `disk_test`'s module list gains
resolver.ex. Properties also at 3,000 runs.

Live (handle 1, tmux `geexdf`, a scratch project, `XDG_STATE_HOME` in scratch): a `!printf` of
five lines drew `lib/a.ex:4:6` and `lib/b.ex(2,1)` underlined in the accent (SGR 4;96, the second
on the highlighted row in reverse) and the clock, `localhost:5173` and `gone.ex:2` plain; an SGR
mouse press on the first link opened `a.ex` at 4:6, the cursor on the `中`; Alt+N opened `b.ex`
2:1, then "wrapped to the first location"; `Alt+>`, `q`, Alt+N said "nothing to search for (Alt+Q
searches)"; a short `!echo lib/b.ex:3` showed "Enter opens · Alt+N next · ! again · q closes";
`search-project dos` (grep, no git) drew `./lib/b.ex:2` as a link and Alt+N opened it with `dos`
selected (2:4). The log had no warning or error; Ctrl-X left no VM.

**Not tested:** a real stalled network mount (a stub that never returns stands in for it); a
command printing tens of thousands of lines with locations (the one-batch-in-flight bound is
tested in the pure property, not under a live flood); a mouse click in a terminal other than
tmux; mix's multi-line messages (only the `└─` line links, by design); columns past the line's
end or in other units (unchanged from Enter's behaviour).

Suite: 1890 tests + 65 properties + 225 doctests, green twice in a row, then one failure in the
third full run (output not kept) and five more runs green; 40 runs of the shell, project-search
and clickable-output files failed once, in `shell_test`'s "`stop` picked in the palette" (exit
137 for 143): logged as BUG-27, the stop's TERM racing its KILL under load, outside this branch.
`mix compile --warnings-as-errors --force` clean.

### 2026-11-23 — Clickable output, review fixes: one resolver for the loop, a gone result's file (ADR-0042)

geex-verifier's review of bab7821 (diff 5c2472cc) failed two:

- **F1 (must, a regression, live):** a project search, then a result's file deleted, then Alt+N,
  Enter or a click opened an empty buffer for it ("the match isn't on line 2 here"), which a save
  would write back. `open_result` trusted the resolver's answer with no look at the disk (the old
  `result_target` had looked). Now it looks once for the file opened, as `open_at` does, and
  says "no such file here"; the line still becomes Alt+N's stepping point. Test: Alt+N, Enter and
  a click each give the notice, no buffer is opened, the deleted file has none; it fails with the
  look removed.
- **F2 (should, live on a FUSE disk whose lookups never answer):** a killed resolver's stat keeps
  its dirty I/O scheduler until the disk answers, so one resolver per pane took one more per pane;
  at ten the terminal's writes waited and the TUI froze (it recovered when the disk answered; no
  process or port leaked). Now one resolver serves the loop's life: panes get ids, batches and
  answers carry them, a new pane (or a closed one) announces its id and the resolver drops older
  work between chunks. Tests: the resolver drops a held pane's later chunk and answers the new pane
  with its id; through the loop, a stalled resolver serves eleven panes (opened, replaced, closed)
  as one process, keys and Enter still working.

Also from the review: the two failures in geex-verifier's loaded runs (load ~35 on 8 cores) were
`frame_cost_test.exs`'s typing bound (188 and 199 ms against 150; ~46 ms unloaded on main and the
branch alike): its comment now says what it measures today (~45 ms) and that an oversubscribed
machine trips it. The one full-suite failure lost earlier may have been it. BUG-28 logged: keys
typed during a stall arrive together, and Esc then a letter reads as Alt+letter (the parser's
design, predating the branch). Everything else in geex-verifier's scope held: the loop live while
a resolver is held, exact spans (tsc, mix `└─`, Go `./`, wide characters, a tab), no false links,
BUG-26 traced at no disk call in the loop over 4,000 results, a 3M-line flood with mailboxes at 0,
stale answers dropped after a search was replaced mid-batch.
1892 tests + 65 properties + 225 doctests green twice; live via tmux, two `!` panes in a row
through the one resolver (the second's `lib/b.ex:3:1` underlined, Alt+N opened it at 3:1), log
clean.

### 2026-11-23 — Clickable output, third pass: the mutants only the probes caught, pinned (ADR-0042)

geex-verifier verified rev 2 (5ff08ea) on everything but the held full-suite runs: F2 live on its
FUSE stub (12 stalled panes, one resolver, exactly one dirty I/O thread held, keys whole, links
when the disk woke), F1 live and in a probe, and rev 2's new paths. Correction to the entry above:
with F1's look, a project search's Alt+N makes one disk call per press (for the file it opens) and
none per line passed over (geex-verifier traced 11 calls for 11 presses passing ~3,980 lines).

Of its 28 mutants on rev 2, eight passed this suite (caught only by its probes); a test each now:
answers for an older pane (r01) or a new pane keeping the old id (r09) never land on the pane
shown; a new pane asks the disk again (r04); a dead resolver is dropped and the next pane starts
another (r07); Alt+N while the command runs keeps the output as its list (m15); lines that came
while a batch was out are sent when it is answered (m18); Enter on a result answered "no file"
doesn't read it again in the loop (m22); a closed pane's remaining lines aren't asked about (r05).
Docs: the ADR says what a resolver's death means for the pane shown; frame_cost's comment says
"measured", not why; BUG-28 notes the tty reader waited too; BUG-27 notes it was seen at a light
load and not reproduced, so its cause is open.
Each of the eight new tests fails with its mutant applied (eight of eight caught, `lib/` restored
after each). The slice's files (clickable_output, shell, project_search, text, disk) green three
times, 76 tests + 5 properties + 10 doctests; the full suite ×2 waits for mod's window (pharos's
timing-sensitive runs), as does geex-verifier's held run.
Then, before the held runs (geex-verifier's note): the m18 and r05 tests gave the loop their
runner batches by hand instead of resting on `sleep 0.5` splitting the output or on how `sed`'s
writes are chunked; both still fail with their mutants, and the file is green ×3.

### 2026-11-23 — Clickable output VERIFIED, merged (ADR-0042)

geex-verifier on 121c19f, in mod's window: the full suite ×2 unloaded (1899 tests + 65 properties
+ 225 doctests, 0 failures), the readdir-order adversary ×2 (`Geex.Disk.ls` reversed, and
shuffled), two runs alongside a second suite (load ~8–13), all green; under 8 CPU burners (load
~14–15) two failures a run, both older than the branch: BUG-27 (it fails on main too under the
same burners) and frame_cost's typing bound (157 and 167 ms against 150). Its nit N1, fixed before
the merge: the m18 test's stopped `sleep` runner opened its port after the test had removed its
root, printing "spawn: Could not cd" into the next test; `by_hand/1` now waits for the runner's
DOWN. clickable_output_test green ×3 with no stray output.

### 2026-11-23 — 0.8.0 (ADR-0041)

At the maintainer's word ("yes 0.8.0", relayed by geex-mod): `@version` 0.8.0, from main at
6a78b64 with tree_sitter_wasm at the pinned 89a8723. Since 0.7.0:
- the output pane's locations drawn as links, a click opening one, `Alt+N` stepping them, all
  resolved off the key loop (item 24, ADR-0042's 2026-11-23 amendment, fixing BUG-26); Enter on
  tsc's `path(line,col): error` (ADR-0042's 2026-11-13 amendment);
- `replace`, `replace-all` and `save-all`, one undo step per file (ADR-0053's amendment);
- each agent session in its own colour; an agent's Bash changes credited "while", and every revert
  showing what it takes back (ADR-0032's and ADR-0033's amendments);
- symlinks and dot folders in the file tree, a linked folder listed one level at a time (BUG-24,
  BUG-25, ADR-0034's amendment);
- a save off the key loop, a quit waiting for it and naming unsaved edits; the first quit warns
  and the second leaves; closing the terminal lets a save finish (ADR-0035's amendments, ADR-0036,
  BUG-20); a stop that hangs on a disk bounded at 10 s (BUG-21); the user's files without OTP's
  file server, a FIFO never opened (BUG-22);
- Home and End the top and the bottom, the motion cluster and Delete in the minibuffer (ADR-0049);
- BUG-16, BUG-18, BUG-19 and BUG-23 fixed too.
Open and shipped as they are: BUG-27 (stopping a `!` under load can KILL before TERM) and BUG-28
(keys typed during a stall; Esc then a letter as Alt+letter), kept in bugs.md (no GitHub issues,
the maintainer's call).
With it, at the maintainer's ask: a new `CHANGELOG.md` (0.8.0 in full, headline sections back to
0.3.0 with its patch releases, and a note that the v0.1.0 and v0.2.0 tags hold the catalog), the
README brought up to date (quitting with unsaved edits, the output pane's links, search and
replace, "With an agent", the changelog), release.yml's notes linking the changelog at the tag,
and ADR-0041's amendment (each release commit writes its changelog section); and, at the
maintainer's yes, CLAUDE.md's docs discipline: a user-visible change adds its line under the
changelog's `## Unreleased` heading as it lands.
Before the tag: 1899 tests + 65 properties + 225 doctests green twice on 6a78b64 with the bump
(geex-verifier, seeds 870335 and 85231, in mod's window), `mix compile --warnings-as-errors
--force` clean in dev and test (geex-verifier, and here); shipshape clean (geex-verifier: the ADR
index in sync, links resolving, the invariant greps, `deps.unlock --check-unused`,
tree_sitter_wasm clean at its pin);
`GEEX_PROPERTY_RUNS=10000 mix test --only property` green (65 properties, seed 633683, 262 s,
geex-verifier). Not yet: the local `GEEX_RELEASE=1` build and `rel/smoke.sh --version 0.8.0`
(after the commit, before the tag), the v0.8.0 tag's release run and post-release smoke.

### 2026-11-23 — 0.8.0 published, smoke green; the maintainer's install (ADR-0041)

At the maintainer's word ("do it", to geex-mod), geex-mod ran the release the entry above
prepared: committed c49d824, tagged `v0.8.0` ("geex 0.8.0") on it, and pushed main and the tag.

- **Before the tag.** The entry above's local `GEEX_RELEASE=1` build can't run here: a release
  build enforces the native-library check, which only `rel/build-runtime.sh`'s OTP passes, and
  this machine's OTP (mise's, erts 16.1) needs glibc 2.38 and links libtinfo, libz, libstdc++ and
  libcrypto (`Mix.Tasks.Geex.Deploy`'s moduledoc says as much). In its place: a plain
  `MIX_ENV=prod mix release` of c49d824 (`0.8.0+c49d8246.89a87236`: the trim enforced, the native
  check a note) and `rel/smoke.sh` on it, every check green (the install and its version, the
  payload's link, an unknown option exits 2, `geex install json` from the catalog, `geex
  highlight`, a `!` command's output and `q`, `!vim` refused, the file in tmux and Ctrl-X, no
  watcher left by a SIGKILL, `self prune`, the uninstall). Two leftovers had to be cleared first,
  both from building twice by hand, not from the release: `_build/prod/rel/geex` held earlier
  releases' `start.script` (the trim expects one; `mix geex.deploy` removes the directory), and
  `_build/prod/lib/geex/ebin/geex.app` kept `vsn "0.8.0"` from the refused `GEEX_RELEASE=1`
  compile, so install.sh read the wrong version.
- **The release.** The release run (45321655101, 16m02s) built all four targets, published six
  assets, and its smoke jobs installed the release from the public URL and ran it on
  ubuntu-22.04, ubuntu-24.04, ubuntu-22.04-arm, ubuntu-24.04-arm, macos-15 and macos-15-intel,
  all green; `ci` on c49d824 green (45321650737). `v0.8.0` is the latest release, and its notes
  link `CHANGELOG.md` at the tag (the file is there).
- **The maintainer's install**, at their word: `geex self update` installed 0.8.0 from the
  release (`versions/0.8.0`; `previous` is `0.7.0+466d4ff0.89a87236`; `0.7.0+b31d68f9` pruned; the
  payload's link moved to 0.8.0's `integrations/captainhook/geex-attest.sh`). Live, through a
  private tmux socket with a scratch `XDG_STATE_HOME` and a scratch repository: `geex --version`
  says `geex 0.8.0`, `--frob` exits 2, `geex highlight` colours JSON; `geex a.txt` shows the file,
  and typing then Ctrl-O saved it; `!printf "a.txt:3\n"` drew `a.txt:3` underlined in the output
  pane, and `Alt+N` moved the cursor to 3:1; the discovery file was there while it ran and gone
  after Ctrl-X; the log says embedded mode, with no `terminating` line and no crash dump; `geex
  notes.txt` (holding `IO.puts("x")`) opened it without printing `x`; a bare `geex` shows the
  tree and a scratch buffer; after Ctrl-X the shell's prompt is back (the cursor shown, the
  alternate screen off) and takes a command.

Not checked: a mouse click on a link in the installed program; an agent's edits credited by the
payload in a real Claude Code session on 0.8.0 (live on 0.7.0+466d4ff0, and the attestation code
and payload are unchanged since 466d4ff); the arm and macOS installs beyond the release's smoke
jobs.

### 2026-12-07 — A background under TypeScript-only syntax, built on `typescript-backgrounds` (ADR-0056)

Built by ts-builder in six steps on `typescript-backgrounds` (608d833, 3f0c970, a8e47cc, 6cead28,
fc24f1b, 4bd40a6, a4d7a41, and this docs commit), each verified by ts-verifier in its own
worktree, moderated by geex-98; not merged, not pushed, not deployed (the maintainer looks
first).

- **The query** (`Geex.Highlight.TypeScript`), compiled after the typescript/tsx package's
  highlights.scm into the one handle; a handle whose combined query the engine rejects falls back
  to highlights.scm alone with a warning, and a package that doesn't load on its own is its own
  error. 608d833 was NOT VERIFIED (three §1 kinds unmarked, a test that 13 pattern deletions
  survived); 6cead28 fixed them, widened §1 by its own rule at geex-98's ruling, and pinned every
  pattern by an exact-runs test: 53/53 line-deletion mutants killed (ts-verifier's loop and mine).
  ts-verifier also probed 22 lines of plain JavaScript in a .ts file and JS names `type`,
  `readonly`, `declare`, `abstract`, `public`, `private`, `override` used as identifiers: no marks
  but the upstream misparses ADR-0056's Consequences names. The query's own cost is within noise:
  on lib.dom.d.ts (2.3 MB) a pass took 227 ms with it and 228 ms with highlights.scm alone, with
  23% more captures (ts-verifier's 608d833 check); overlay/3's split and merge add about 4% over
  the NIF call alone, 240 vs 231 ms on the same file (its 3f0c970 check).
- **The ranges** (`Geex.Highlight.Ranges`): properties for merge, shift and window, a 10,000-run
  deep pass of ranges_test green; the reactor indexes them apart from the SpanIndex (a 200-field
  interface doesn't widen the spans' longest).
- **The palette slot**: Birds of Paradise's fixture (no `typescript` key) resolves to `#363642`
  by the fallback rule, pinned by a test; the terminal theme mixes the same rule into its OSC 11
  background and has none without one.
- **Drawing and the setting**: Screen-cell tests; frame_cost_test's new case (a ~430 KB .ts file,
  one `declare namespace` of 8,000 interfaces, painted mid-declaration) under the 150 ms bound.
  ts-verifier's fc24f1b check measured it (best of 5, load ~1.5, three runs): repaint
  9.7–12.5 ms, down 13.6–13.8 ms, typing 25.7–32.6 ms, against the Elixir case's 18.7–20.6,
  27.6–29.5 and 61–68.6 ms in the same runs; and a single 1.04 MB TypeScript line (72,000
  ranges, the cursor at column 500,000) costs the same drawn or not (repaint 9.6–12.3 vs
  8.8–12.6 ms, typing 51–72 vs 48.8–81.4 ms), so BUG-13 holds. Its paint mutants: 11 of 14
  killed at fc24f1b; the three left (a grapheme partly in a range, the indentation under a
  sideways scroll) are pinned by two tests added after it. It also probed wide, combining and
  ZWJ graphemes, invalid UTF-8, CRLF, stale and reversed ranges, and the left edge under
  hscroll on Screen cells.

**Live, through tmux** (private socket `geexdf`, 100×30 then 34×22; scratch `XDG_STATE_HOME`,
`XDG_DATA_HOME`, `XDG_CONFIG_HOME` and `XDG_CACHE_HOME` with the fixture typescript grammar and
Birds of Paradise installed, the theme chosen in the scratch settings.json; a 19-line .ts sample
with a tab-indented line, a plain JS function and `中文`). Read back with `capture-pane -e`,
cell by cell (background 54;54;66 = `#363642`):
- `import type … ;` and `export interface User { … }` whole, `type Stats`, `<T> implements
  Iterable<T>`, `private`, `: T[]`, `public readonly`, `: string`, `as number`, `!: number`
  marked; the plain function and `class Base` not; the tab-indented line's
  indentation unmarked, its text marked; nothing past a line's end.
- On the cursor's line the range kept `#363642` and the active-line tint (49;35;33) took the rest,
  `as number` on line 18 included.
- Typing `yy` at the start of line 1 made `yyimport …` (no longer an import): its mark went with
  the next pass; deleting it brought the mark back. Typing `zz` before `plain` on line 18: after
  the pass `as number` was marked at its new columns; the cursor sat at x 16, as `18:13` says.
- `Alt+Y` → General: "TypeScript  on" after "Trim whitespace" (its description was cut at 100
  columns, shortened in a4d7a41); Enter → "off", settings.json `"typescript_background":false`,
  and after Esc no cell on the background. Quit and restart: still off; Enter again → on, 11
  marked rows back, settings.json true.
- Resized to 34×22 and scrolled sideways to line 15's end: `ly` of `readonly`, `: string`,
  `erable<T>`, `ber` marked at their scrolled columns; ` label` and ` {` not.
- The built-in terminal theme under tmux: no OSC 11 answer, so no background drawn (§5). With an
  answer (ts-verifier's live check at 8565dac): tmux 3.4 with `window-style bg=#203040` answered
  `rgb:2020/3030/4040`, and geex drew the marks in 35;61;88, `typescript_bg/1`'s colour for
  `#203040`; the editor's cells stayed on the terminal's own background, and on the cursor's line
  the tint (48;62;77) took everything but the range.
- The scratch geex.log: no error, warning or crash line.

1938 tests + 68 properties + 230 doctests green, `mix compile --warnings-as-errors` clean.

Not tested: a `.tsx` file live (no tsx fixture; the catalog tsx package was checked by
`check_typescript_query!` and by hand with geex-98's harness, sample.tsx marked as expected); the
fallback warning live (unit-tested); a mouse click or selection drag over a range live (selection over a
range is unit-tested); the installed program (not deployed, at the maintainer's word); the
catalog's other themes on screen (ts-verifier computed their fallback colours: Kanagawa's
selection is ΔE 1.9 from it, Tokyo Night's 5.0, noted in ADR-0056).

### 2026-12-08 — The maintainer's look at `typescript-backgrounds`: one test, the catalog's colours (ADR-0056)

The maintainer ran the branch on their own TypeScript, kept the blue, and chose the follow-ups
(geex-98, on `typescript-backgrounds`, not merged).

- **ts-verifier's P4c**, a range that ends inside a grapheme: a test in
  paint_typescript_test.exs (`[0, 5)` over `a` and a ZWJ family: `a` and the whole cluster tinted,
  `b` not). It fails with the end half of `marked_at?/3`'s overlap made strict
  (`e >= byte + size`), the mutant nothing pinned before; restored, green.
- **The catalog's theme copies** (they reach installs with `catalog-v4`, which isn't built yet):
  Birds of Paradise's selection `#EF5D3233` → `#603F7C`, Kanagawa's `typescript` `#333D42`,
  Tokyo Night's `#183746`. Each loads with `Geex.Theme.load/1` to those colours (the search's
  other matches derived `#4B3350` for Birds of Paradise). The two TypeScript colours were picked
  from each theme's own colours by CIEDE2000 ΔE against the background, selection, search and
  cursor line, keeping the theme's foreground at contrast ≥ 6 (ADR-0056 As built has the
  numbers). The purple was picked from seven candidates (a swatch script drew each in the
  terminal) and seen live by the maintainer in their installed theme, edited by hand in
  `~/.local/share/geex/themes/birds-of-paradise/` at their word: "looks great".
- **BUG-30** filed (c22b59a), reproduced on the installed 0.8.0.
- **Suite:** `mix compile --warnings-as-errors` clean; 230 doctests, 68 properties, 1939 tests,
  0 failures, twice (seeds 655453, 251187).

**Not tested:** the catalog build itself (`mix geex.catalog` with `catalog_release` bumped to
`catalog-v4`, the packages' upload, a theme updated from `Alt+Y`'s Themes tab): that's the 0.9.0
release's work; Kanagawa's and Tokyo Night's new colours on screen (measured only).

### 2026-12-08 — 0.9.0, naming `catalog-v4` (ADR-0041)

At the maintainer's word ("do all 4": merge, push, deploy, release 0.9.0 with the catalog's
updates): `@version` 0.9.0 and `catalog_release` `catalog-v4`, from main at 21d2293 (CI green,
run 48097428330) with tree_sitter_wasm at the pinned 89a8723, clean. Since 0.8.0:
- a background under TypeScript-only syntax, on by default, "TypeScript" in `Alt+Y`'s General tab
  (item 25, ADR-0056);
- in the catalog: Birds of Paradise's selection purple (`#603F7C`), and TypeScript colours of their
  own for Kanagawa (`#333D42`) and Tokyo Night (`#183746`);
- BUG-29 and BUG-30 filed, open, shipped as they are; the README's languages section names the
  TypeScript background.
**catalog-v4**, `mix geex.catalog` with the bump: 17 grammars and 15 themes, the full set (32
assets) in `_build/catalog/dist`. Against catalog-v3's `catalog.json`: every grammar's sha256 and
size equal (rebuilt byte for byte), and only birds-of-paradise, kanagawa and tokyo-night changed;
every URL names `catalog-v4`. `test/fixtures/catalog/` now holds Birds of Paradise's catalog-v4
package (settings_test's update-from-the-catalog case reads it by its pinned name).
Before the tag: 1939 tests + 68 properties + 230 doctests, 0 failures, twice (seeds 418141 and
956558); `mix compile --warnings-as-errors --force` clean. Not yet: catalog-v4 published (the
smoke installs `json` from it), the local prod build and `rel/smoke.sh` (`mix geex.deploy`), the
v0.9.0 tag's release run and post-release smoke.

### 2026-12-08 — 0.9.0 published, smoke green; deployed and installed (ADR-0041)

- **catalog-v4** published before the tag (the smoke installs `json` from it): the 32 zips of
  `_build/catalog/dist`, first checked against the committed `catalog.json` (every asset present,
  sha256 and size equal, no extras), as a pre-release, not latest, targeting 04d6b5e (the commit
  whose catalog.json names it). Checked from the public URLs: birds-of-paradise, kanagawa,
  tokyo-night, json and typescript downloaded with their pinned sha256.
- **Before the tag**, `mix geex.deploy` built and installed `0.9.0+04d6b5e4.89a87236` (0.8.0 kept
  as previous), and `rel/smoke.sh --version 0.9.0+04d6b5e4.89a87236` on its package
  (`GEEX_DOWNLOAD_URL=file://…/_build/package`) passed: version, payload link, exit 2,
  `geex install json` from catalog-v4, highlight, the `!` pane, tmux open and quit, no watcher
  left after SIGKILL, prune, uninstall. Live, with scratch state in a private tmux:
  `--version`, `--frob` (2), `highlight` of JSON in colour, the maintainer's 07-unions.ts with the
  tree, the blue TypeScript background (`as const`, the whole `type Channel = …`), a selection
  drawn purple (`#603F7C`, from their installed theme), the discovery file there while running
  and gone after, Ctrl-X exit 0, the log's "loading code in embedded mode" and no `terminating`,
  `IO.puts("x")` in notes.txt not evaluated.
- **v0.9.0** tagged ("geex 0.9.0") on 04d6b5e and pushed: release run 48099367618 green (four
  builds, publish, six post-release smokes from the public URL), CI on 04d6b5e green
  (48099016462). Latest is v0.9.0: four tarballs, install.sh, SHA256SUMS.
- **Installed** with `geex self update`: `geex 0.9.0`; the deploy's build kept as previous, 0.8.0
  removed (no geex was running). Live: the TypeScript background on 07-unions.ts, the discovery
  file, exit 0, the log in embedded mode.

**Not checked:** the macOS and arm64 builds beyond CI's smokes; a theme updated from `Alt+Y`'s
Themes tab against catalog-v4 (the maintainer's Birds of Paradise was edited by hand, and its
installed.json still names the catalog-v3 package, so it shows "update available", which brings
the same purple).

### 2026-12-08 — The README rewritten, with the logo and a captAInHook section; NOTICE lists the catalog's themes; `Alt+Shift+R`'s description

- **README.md** rewritten for a new reader: the logo (`doc/images/geex.jpg`, the maintainer's
  image cropped to its frame, 726×592), install with the Linux `inotify-tools` and macOS
  Option-as-Meta notes, first steps, a captAInHook section (what it is, what the payload adds, the
  hash rule, the setup), grouped key tables, the command line, languages and themes, building.
  Each claim was checked against the code (`bindings.ex`, `key_help.ex`, `catalog.ex`, `cli.ex`,
  `settings.ex`, the ADRs' amendments), then by an independent verifier: 18 problems and 5
  omissions in the first draft and 4 more in the second, all fixed (among them: credit claimed for
  every agent change, "nothing is lost" without the scratch buffer, a revert that asks first, the
  final newline off by default). Every relative link and anchor resolves. `mix geex.render
  README.md` draws it with its tables whole; the logo's HTML block shows as raw text there, since
  the preview doesn't render HTML.
- **Docs:** `doc/install.md` says Linux needs `inotify-tools` (it never did); `doc/README.md`'s
  Status said "v0.1 in progress", and its map gains `install.md` and `bugs.md`; roadmap item 25's
  colours "shipped" in `catalog-v4`.
- **NOTICE** lists the fourteen catalog themes besides Birds of Paradise, with their sources and
  copyright lines; their licences stay in full in `catalog/themes/*.LICENSE`.
- **`Alt+Shift+R`'s key help and palette entry** say "the whole change that wrote this line", not
  "the whole tool call": one `Alt+D` takes in a group that can hold several calls, and
  `revert-call` takes back the group (`Geex.Revert`, `:call`). Drawn at 100 columns
  (`Settings.draw/5`): the Keys tab's row fits whole; the Commands tab cuts it after 59 columns,
  as it cuts `revert`'s.
- `mix compile --warnings-as-errors` clean; `mix test` 1939 tests + 68 properties + 230 doctests,
  0 failures, twice.

**Not checked:** GitHub's rendering of the README before the push; the macOS notes on a Mac; the
new text live in a running geex (it was drawn through `Settings.draw/5`, not through the TUI).

### 2026-12-11 — BUG-31: the long line's insert check counts reductions, not wall-clock time; BUG-29 widened to the Commands tab

- **CI was red on main from 2026-12-08:** `e9d02d8` (the README's new logo, no code) failed
  `doc_split_test.exs`'s "a long ASCII line is cut by its bytes: an insert near its end is fast",
  20 ms against `assert ms < 20` on GitHub's runner (seed 171835); `50e4757`, the same code, had
  passed. `/orient` found it three days later (BUG-31). It had failed the same way on 2026-11-19
  (`9d4e496`, seed 8015), unrecorded. Of CI's nine failed runs since it began (2026-10-19, 117
  runs), four were wall-clock checks: this one twice, `long_lines_test.exs` with
  `long_line_loop_test.exs` (2026-11-12) and `invalid_bytes_test.exs` (2026-11-13), the last two
  loosened right after (`8864273`, `30bccc8`).
- **Cause, reproduced:** the check timed the insert by the wall clock, which counts waiting for a
  scheduler. On one scheduler (`ERL_FLAGS="+S 1:1"`) with busy processes beside it, the old
  measure went from 1 ms to 65 ms with 20 busy processes and 342 ms with 100, while the insert's
  reductions stayed at about 7,980.
- **Fix:** the test counts the insert's reductions and holds them under 500,000 (the byte cut about
  8,000; a walk with `String.split_at/2` about 6.3 million). It passes alone, on one scheduler,
  and in the full suite. Mutation: with `split_col/2` forced onto the walk it fails at 7,002,145
  reductions; reverted, `git diff lib/` empty.
- **BUG-29 widened to the Commands tab**, drawn with `Settings.draw/5` at 100 columns: with the
  whole list, descriptions start at column 54 with 46 columns left, and 53 of 86 rows end
  mid-word; a search for "revert" leaves 60 columns and 7 of its 8 rows cut. The HTML `<img>` that
  `099cfe4` deferred needs no entry: ADR-0043's table draws raw HTML as written.
- `mix compile --warnings-as-errors` clean; `mix test` 1939 tests + 68 properties + 230 doctests,
  0 failures, twice.

**Not checked:** the fix on GitHub's runner (CI runs it after a push). The wall-clock checks in
twelve other test files are unchanged; the nearest are `invalid_bytes_test.exs`'s `Doc.insert`
against 20 ms and `long_lines_test.exs`'s `fast/2` (BUG-31).

### 2026-12-11 — ADR-0057: time in tests and code; BUG-31's two twins count reductions (`Geex.Cost`)

- **CI:** `ed9cdf8`, BUG-31's fix, pushed at the maintainer's word; CI green on it (run
  48871742845), so main is green again.
- **ADR-0057**, accepted at the maintainer's word: a test measures work, not time; work elsewhere
  is checked by what it did, or on the clock with room in a sync module; tests wait for events,
  never a fixed sleep; geex's timers can be driven by a test; the monotonic clock for durations,
  the wall clock for timestamps and display. CLAUDE.md's conventions and § Time in tests above
  carry it.
- **`Geex.Cost.reductions/1`** (`test/support/cost.ex`): BUG-31's insert moves onto it, and its
  two nearest twins with it. `invalid_bytes_test.exs`'s `Doc.insert`, 20 ms on the clock
  before, costs about 800–3,100 reductions (bound 500,000). `long_lines_test.exs`'s `fast/2` is
  `cheap/2`: the window operations cost about 7,000–14,000 (bound 500,000), and `Alt+\` about
  3.2 million for its 200,000-character budget (bound 10 million).
- **Mutations, each reverted** (`git diff lib/` empty): `Keymap`'s `@window` widened past the
  line fails the window tests at 5,556,122 and 10,928,148 reductions; `@bracket_graphemes`
  lifted fails `Alt+\` at 33,026,594; `Geex.Text.split_at`'s invalid-byte fallback segmenting
  the whole line fails the insert at 22,149,002.
- **The clock rule in `lib/`:** the wall clock read in eight places, each for a timestamp or a
  name, so every duration and deadline runs on `System.monotonic_time` or a BEAM timer; the VM
  in multi-time-warp mode (OTP 28's default, plain `erl` on this machine; the launcher sets no
  other).
- **The 22 `Process.sleep` calls in the tests:** ten park a stub process for good, four pace a
  polled wait, two pace or age something on purpose, six stand in for an event (`shell_test.exs`
  twice, `install_test.exs`, `disk_test.exs`, `stop_watchdog_test.exs`, `last_session_test.exs`).
- `mix compile --warnings-as-errors --force` clean, and under `MIX_ENV=test` as CI compiles it,
  `test/support` included. The first full run failed one test, `frame_cost_test.exs`'s first, in
  a run that took 85 s against the day's 59–61 s; the change doesn't touch it, and it passed
  alone at once. Its failure message wasn't kept. Filed as BUG-32 rather than put down to chance
  (ADR-0057 §6). The next two full runs green in a row: 1939 tests + 68 properties + 230
  doctests, 0 failures.

**Not checked:** the new checks on GitHub's runner, until a push. The eleven files that still
hold a clock check and the six sleeps that stand in for an event are unchanged; they move when a
change touches them (ADR-0057 §7). How `frame_cost_test.exs`'s work splits between its own
process and the others (BUG-32).

### 2026-12-11 — BUG-33: a pane that gets shorter keeps its text; the wheel's scroll survives a resize (ADR-0039)

- **The rule, the maintainer's choice** (rule 2 of three offered): a file pane that changes size
  keeps its scroll; a cursor left out of view stays where it is until it moves or a key acts on
  the text; the wheel's or a click's hold no longer needs the pane's size; a split's new pane
  opens on its cursor. ADR-0039's 2026-12-11 amendment.
- **Tests:** `split_test.exs`'s new test (two panes side by side, the right pane's cursor on its
  bottom margin, the left's mid-pane: the edits pane shown, hidden and shown again moves neither;
  the right pane's next `Down` brings its cursor 3 rows above the bottom); `mouse_test.exs`: the
  wheel's scroll holds through `Alt+E`, and the old "after a split or a resize, a click's scroll
  gives way" test split in two and turned round (the new pane opens on its cursor while the pane
  split keeps its text; after a resize the click's scroll holds until the cursor moves).
- **Mutation:** with `held?/3` put back to the old rule (a hold counts only at the size it was
  taken), all four fail, each with the old behaviour: the right pane pushed to 36, the wheel's
  scroll back to 0, the resize scrolled to 15, the pane split scrolled. Put back.
- **Dogfood** (tmux 120×40, scratch `XDG_STATE_HOME`, the same two files as the report's
  reproduction): the right pane's cursor ridden to line 51 and the left on line 11, `Alt+E` moved
  neither (tops 18 and 1); one `Down` in the right pane brought line 52 into view, 3 rows above
  the bottom; the left pane wheeled to line 76, past its cursor, stayed there through `Alt+E`; a
  terminal resize to 26 rows and back moved neither pane. Clean exit, the log clean.
- `mix compile --warnings-as-errors --force` clean, and under `MIX_ENV=test`; `mix test` 1942
  tests + 68 properties + 230 doctests, 0 failures, twice.

**Not checked:** dragging a divider, the edits pane's or the output band's handle, and showing the
tree, each a change in a pane's size through the same frame rule (`held?/3` doesn't know the
cause), not driven one by one; the grid ruler (it shortens the text area inside a pane of the
same size, so it still follows the cursor, as before).

### 2026-12-11 — BUG-30: a file watch's stderr goes to the log; no watch on a folder that isn't there (ADR-0034)

- **The fix:** in the terminal UI `Geex.redirect_logs_to_file/0` sets `file_system`'s
  `executable_file` to `exec 2>>'LOG'; 'INOTIFYWAIT'` (`Geex.inotifywait_command/2`), which the
  library puts into its `sh -c`, so the shell's stderr and `inotifywait`'s go to the log;
  `Geex.Tree.Watcher` starts no worker when there's nothing to watch (and stops the one it had);
  `Geex.Reconcile` skips an open file's folder that isn't there. ADR-0034's 2026-12-11 amendment.
- **Found on the way:** a third message on the same path, the library shell's own
  `kill: No such process` (seen in a probe: a watch on a missing folder, then the VM stopping),
  which the redirect covers; and a watch whose `inotifywait` exits at start is never reported to
  its watcher (probe: the shell alive, `inotifywait` a zombie, worker and backend alive, no
  `:stop` after 2.5 s), filed as BUG-34. A stopped worker does take its backend, shell and
  `inotifywait` with it (probe: `Process.exit(worker, :shutdown)` and `GenServer.stop/1` each left
  no process).
- **Tests:** `test/geex/inotifywait_test.exs` (new): the command's quoting (a space and a quote in
  the log's path); with real `inotifywait` (`:inotify`), the complaint about a missing folder lands
  in the log, and a watch through the command reports a change, has both its shell's and
  `inotifywait`'s fd 2 on the log (`/proc/PID/fd/2`), and leaves no process once its worker
  stops. `tree/watcher_test.exs`: a missing root starts no worker, one made later does, and a
  root that goes stops its worker. `reconcile_test.exs`: a missing folder starts no watcher and
  logs no "cannot watch", and once made it is watched.
- **Mutation:** no redirect: all three new tests fail; the redirect on `inotifywait` only (not its
  shell): the fd test fails; Tree.Watcher's empty case removed: its test fails; Reconcile's check
  removed: its test fails. Each put back and compared byte for byte.
- **Dogfood** (tmux 100×30, scratch `XDG_STATE_HOME`): the report's case, `Geex.run` on
  `<scratch>/nodir/file.ts`, drew no message, started no watch for `nodir` (only the installed
  packages' watch ran), and logged the two skips at debug. With a stand-in `inotifywait` first on
  `PATH` (a line on stderr at each start; exits at once for a folder named `doomed`) and a file
  in `proj/doomed/`: none of its five lines reached the screen, all five were in the log; on
  quitting, the two failed watches' shells wrote `kill: No such process` to the log, the pane
  after the exit held only the launcher's marker, and no watch process was left. Control, the
  same with `FILESYSTEM_FSINOTIFY_EXECUTABLE_FILE` set (the library reads it first, so geex's
  setting is skipped): the stand-in's lines landed in the frame and the renderer cut through them
  (BUG-30 as reported). No error or crash line in the log over the three runs.
- `mix compile --warnings-as-errors --force` clean, and under `MIX_ENV=test`. `mix test`: three
  runs failed only `frame_cost_test.exs` on its 150 ms clock bound (BUG-32; typing 180, 202, 181
  ms) while the machine was slow for a while; the test alone failed in 6.0 s, passed in 2.2 s with
  this change stashed, and passed three times in 2.2–2.5 s with it back. Then 1947 tests + 68
  properties + 230 doctests, 0 failures, twice (59.9 s, 60.7 s).

**Not checked:** the inotify limits (`max_user_watches`, `max_user_instances`), whose messages
take the same path as the stand-in's; a folder removed between the watcher's check and the
watch's start (BUG-34); the release (`rel/smoke.sh` counts `inotifywait` by program name and
checks a SIGKILLed geex leaves none, and the command doesn't change either; not run, as no
release was built); macOS, whose watcher isn't changed.

### 2026-12-11 — BUG-32: `frame_cost_test.exs` counts reductions; BUG-35 found (ADR-0057, ADR-0035)

- **The split, measured** (a temporary probe, deleted: each process's reductions around the call,
  on the test's files, the machine idle): a repaint, a Down and a typed character each cost the
  loop 1.1–1.2 million reductions on the 943 KB Elixir file (0.72–0.76 million on the 444 KB
  TypeScript one); the frame waits for the highlighter's look-up (1,000–1,800) and the buffer
  (20,000–90,000); a typed character's frame also waits for 4.15–4.28 million in the highlighter
  (2.46–2.55 million on TypeScript) and 450,000 in the buffer (186,000), where `SpanIndex.build/1`
  of 185,040 spans alone costs 2.67 million. Two thirds of the loop's work is bookkeeping over
  the lines: `max_line_width/2` 691,000, `Paint.visible_lines/3` 72,000 (on the 900 KB input).
  Filed: BUG-35.
- **The regressions, brought back one at a time** (the least of five, the new test's own
  counts): the paint walking every grapheme, 13.6 million (Elixir) and 6.7 million (TypeScript);
  every span taken from the highlighter, 4.8 and 3.1 million in the loop, 444,000 and 276,000 in
  the highlighter; the long declaration widening every look-up (ranges indexed with the spans),
  about 90,000 in the highlighter; every line's width measured, 2.4 million (under the bound,
  too close to tell apart). On the clock, every span read 105 ms and the widened look-up 13 ms,
  under the old 150 ms bound: the old test never caught either. Each change was put back and
  compared byte for byte.
- **The test:** bounds per file on the loop's work (3 million Elixir, 2 million TypeScript), the
  highlighter's look-up for a repaint and a Down (20,000), and a typed character's wait in the
  highlighter and the buffer (12 and 7 million, a ratchet for BUG-35); the least of five runs, with
  `Geex.Cost.reductions/2` (new). The Elixir file is loop.ex copied to 900 KB and cut at a line
  end (23,456 lines, 176,000 spans), as the old "three copies" had grown from 420 KB to 943 KB.
  Alone: 2.1–2.3 s, three runs.
- **Under load:** the old test (a renamed copy from `HEAD`, deleted after) and the new one side by
  side. With 8 CPU burners both passed three runs of three; with 24 (load 32 on 8 cores) the old
  one failed both its cases in every run (Down 175–193 ms, typing 187–272 ms, TypeScript typing
  187–240 ms against 150) and the new one passed every run.
- `mix compile --warnings-as-errors --force` clean, and under `MIX_ENV=test`; `mix test` 1947
  tests + 68 properties + 230 doctests, 0 failures, twice (58.6 s, 58.3 s).

**Not checked:** the new test on GitHub's runner (CI runs it after a push); reductions under
another OTP release (each bound sits at least 1.6 times from both sides). The ten other test
files with a clock check are unchanged (ADR-0057 §7).

### 2026-12-11 — BUG-29: `Alt+Y` ends a cut line in "…" (ADR-0040)

- **The law, on every tab:** `settings_test.exs` draws each of the five tabs 300 columns wide
  (the whole row: a column's width doesn't depend on the screen's) and at 24, 63, 100 and 140;
  each of the list's rows is the whole row where it fits, or its start with "…" at the last
  column (or one before, after a wide glyph), and General's paths, cut from the left, never end
  in "…". A second test pins the report: at 100 columns General's four long descriptions end in
  "…" at column 99 (Tab size's after "a tab's width; "), Mouse's is whole, a long message ends
  in "…", and at 40 columns the help line ends "or Alt+…".
- **Mutations**, each put back and compared byte for byte: the rows clipped as before (both
  tests fail), the row's end padding kept (every fitting row gets a "…": the law test, the
  report's test and the paths test fail), the message clipped (the report's test), the help line
  clipped (the report's test).
- **Live** (tmux, private socket, scratch `XDG_STATE_HOME`): at 100 columns General's Tab size,
  Indent with, Trim whitespace and Alt+Shift+Q rows end in "…", the rest and the three paths are
  whole; Commands showed 26 rows, 15 ending in "…", each exactly 100 columns, the widest other
  94. At 60 columns every row that doesn't fit ends in "…", and so does the help line, "Esc or
  Alt+Y cl…". It had stopped at "Esc or Alt+Y clo" in the first live run, before the fix
  covered it. Quit clean; no error or warning in the log.
- `mix compile --warnings-as-errors --force` clean, and under `MIX_ENV=test`; `mix test` 1949
  tests + 68 properties + 230 doctests, 0 failures, twice (61.7 s, 66.4 s).

**Not checked:** a terminal that draws "…" (U+2026, East Asian Ambiguous) two columns wide: geex
counts it as one, as it does in the edits pane and General's paths. The search line (row 1)
still cuts a long query at the edge without a mark; it is the line being typed, and was left.

### 2026-12-11 — BUG-27: a stop waits for the shell's process group; the KILL counts from the TERM (ADR-0042)

- **Reproduced first, with its cause:** a temporary probe (start a `!`, stop it at once, many
  times) and an instrumented stop that logged each TERM's `kill` exit code, how long it took, and
  `ps` of the pid right after (both removed; `shell.ex` compared byte for byte). Unloaded: 100 of
  100 exit 143, the TERM 5 ms after the stop. Under 24 CPU burners alone (load 28): 300 of 300
  exit 143, the TERM 119–483 ms after. In a full run under 8 burners (load about 13, 363 s): the
  probe got 137 once in 20, after 2,100 ms; 3 of 34 TERMs failed "No such process" while `ps` a
  moment later showed the group (pgid = sid = pid, `Ss`), each followed by the KILL; the slowest
  TERM took 1,424 ms. OTP 28.1's `erl_child_setup.c` (the release's source) shows why: the child
  resets SIGTERM first, then reads its command, `chdir`s, `dup2`s, and calls `setsid()` just
  before its `exec`, while the VM has had the pid since the fork.
- **Tests** (`shell_test.exs`): a shell made to do on cue what that child does (TERM ignored, in
  its parent's group, until the test makes a file; then TERM back, `setsid`, a sleep). The stop's
  TERM waits for the group and ends it with 143, and nothing ends it before (a KILL counted from
  the stop would, at 50 ms). One that never makes its group is KILLed once the TERM's tries are
  spent (137). And through `Shell.start`, a command that ignores TERM is KILLed: no test covered
  the KILL before. The first two are tagged `:setsid` (util-linux), left out where it's missing.
- **Mutations**, each put back and compared byte for byte: the TERM tried once (the first test
  fails), the TERM and the grace started together as before (the first), the KILL to the group
  only (the second), no KILL (the second and the third).
- **Under load, fixed:** the full suite under 8 burners (377 s) with the probe's 100 immediate
  stops inside it: 100 of 100 exit 143; one real stop found no group and TERMed it on its second
  try, 15 ms later; no KILL but the new tests' own. One unrelated failure, a clock check:
  `long_line_loop_test.exs`'s non-ASCII files (`ja.txt: frame 42 ms (ASCII 6)`), filed as BUG-36.
- **Live** (tmux, private socket, scratch `XDG_STATE_HOME`): `!echo go; sleep 30` then Ctrl-G at
  once: "exit 143 · 0.0s". `!trap '' TERM; echo ready; sleep 30` then Ctrl-G: "stopping…", then
  "exit 137 · 2.0s". Quit clean; no process left; no error or warning in the log.
- `mix compile --warnings-as-errors --force` clean, and under `MIX_ENV=test`; `mix test` 1952
  tests + 68 properties + 230 doctests, 0 failures, twice.

**Not checked:** macOS (its `/bin/sh` is another shell; `erl_child_setup` is the same code); a
shell really stuck before its `exec` (a mount that hangs): the test stands in for it with one that
never makes its group. Under the 8-burner load the race test's TERM started only after the test
made the file, so there it ran its plain path; unloaded it ran the retry (the mutations show it).

### 2026-12-11 — Elixir 1.20.5's type checker: what it flags, fixed; 1.19.5 still builds it

- **The trial, the toolchain untouched:** 1.20.5's `elixir-otp-28.zip` from its GitHub release, its
  sha256 checked against the release's `.sha256sum` (`47720f3b…`), run on OTP 28.1.1 (CI's) in a
  scratch clone with its own Mix home, the NIF loaded from the sibling's built library. The deps
  compile without a warning. Both versions carry Unicode 17.0.0, so graphemes split the same.
- **What it flagged, 27 warnings, none a bug.** In `lib/`, 11: five sizes taken from outside a
  binary match, now pinned (`Input.Parser`; 1.19 takes the pin too); four `false ->` clauses in
  `Buffer.Doc`'s `with`s that no step can return since `split_at_col/2` came in (9c718bd); a guard
  the checker can't type (`Loop`'s tree-link answer called `elem/2` on a map's value), now a
  pattern; a `draw_edits_pane/4` clause for `nil` that `draw_band/4` never lets through. In the
  tests, 16: five more pins, five `send(…) && x` that only ran two things in order, three rebound
  `state`s never read, an `is_binary` the checker proves (now a match on a non-empty binary, which
  still fails on `nil`), a default no caller uses, and `last_session_test.exs`'s `wait_for/2`,
  called by nothing but itself since c3f6f58.
- **A test the guard lacked** (`tree_links_test.exs`): a listing from a reader since replaced, or
  for a folder no reader lists, changes nothing; the waited-for reader's is put in. With the pid
  unpinned it fails (put back, compared byte for byte).
- **1.20.5:** `mix compile --warnings-as-errors --force` clean, and under `MIX_ENV=test`;
  `mix test --warnings-as-errors` 1953 tests + 68 properties + 230 doctests, 0 failures, no
  warning (1.20's summary reads "Result: 2251 passed (…)"; nothing here parses it).
- **The cost tests on both versions**, every `Geex.Cost` count recorded (an instrumented copy,
  same seed): within 2% of each other, but for `invalid_bytes_test.exs`'s insert, 1,679 → 1,886
  reductions against a bound of 500,000. The frame guard's loop at most 1.18 million (bound 3
  million), a typed character's highlighter and buffer 4.31 million (bound 12 million).
- **The formatter:** 1.20.5's flags the same 18 files 1.19.5's does, all unformatted before this
  (geex has no `.formatter.exs`).
- **1.19.5 (the repo's):** `mix compile --warnings-as-errors --force` clean, and under
  `MIX_ENV=test`; `mix test` 1953 tests + 68 properties + 230 doctests, 0 failures, twice, the
  second with `--warnings-as-errors`.

**Not checked:** a release built on 1.20.5, and CI on it (the switch is its own commit); macOS.

### 2026-12-11 — Elixir 1.20.5 for CI, releases and this machine (ADR-0041)

- **The switch:** `rel/build-runtime.sh` fetches 1.20.5's `elixir-otp-28.zip`, its sha256
  (`47720f3b…`) the release's own `.sha256sum`, checked in the trial; `mix.exs` requires
  `~> 1.20`; CI's suite runs with `--warnings-as-errors`, and so does `/shipshape`'s second run.
- **This machine:** mise's global Elixir is `1.20.5-otp-28` (the maintainer's choice; 1.19.5 stays
  installed). Its Mix home got Hex 2.8.0, rebar3, and the maintainer's `mix_gleam` 0.7.0 archive
  copied as it was (0.7.0 isn't on Hex; the archive asks for `~> 1.15`).
- **`mix deps.get`:** the lock unchanged. Hex 2.8.0 reports security advisories the Hex before it
  (2.4.2) never showed: bandit 1.13.1 (eleven high, two medium), hpax 1.1.0, plug 1.20.3 and
  plug_crypto 2.2.0 (medium). Filed as BUG-37, fixed next.
- **The repo on 1.20.5:** `mix compile --warnings-as-errors --force` clean, and under
  `MIX_ENV=test` (the NIF went through cargo, already built); `mix test` 1953 tests + 68
  properties + 230 doctests, 0 failures, twice, the second with `--warnings-as-errors`, no
  warning in either.
- **A release on 1.20.5:** `MIX_ENV=prod mix release --overwrite`, as `mix geex.deploy` builds it,
  then `rel/smoke.sh` with `GEEX_DOWNLOAD_URL` at the package, in its own HOME: every check
  passed (the version, the payload's link, `geex install json`, `geex highlight`, a `!` command's
  pane, `!vim` refused, open and Ctrl-X in tmux, no watcher left after a SIGKILL, `geex self
  prune`, the uninstall). The native-library notes are a local build's usual ones.

**Not checked:** CI's runtime built with 1.20.5 (the script's hash is its cache key, so the first
push rebuilds it, about 15 minutes a target), and a release made from that runtime (the next `v*`
tag); macOS.

### 2026-12-11 — BUG-37: the listener's libraries past their advisories; CI fails on the next one

- **Found:** under Hex 2.8.0, `mix deps.get` reported advisories on bandit 1.13.1, hpax 1.1.0,
  plug 1.20.3 and plug_crypto 2.2.0. CI's run on 4f5549e (48899650672) had printed the same four
  and passed. **A correction to the entry above** (Elixir 1.20.5's): it says the Hex before 2.8.0
  never showed these. That was never asked locally, and CI, already on Hex 2.8.0, printed them on
  that push; older runs' logs couldn't be fetched.
- **The update:** `mix deps.update bandit plug hpax plug_crypto`: bandit 1.16.0, hpax 1.1.1, plug
  1.20.5, plug_crypto 2.2.1, with telemetry 1.4.3 and websock 0.5.4. Then `mix deps.get` reports
  nothing, `mix hex.audit` exits 0, `mix deps.unlock --check-unused` is clean, and `mix
  hex.outdated` shows everything current. bandit's changelog from 1.14.1 to 1.16.0 read: nothing
  geex sets changes (1.16.0 raises the default header limit and lowers gzip's level; 1.15.0
  hibernates an idle connection). bandit 1.16.0 came out the same day.
- **`mix hex.audit` on the old lock** (the scratch clone): exit 1, "Found packages with security
  advisories", nothing compiled. CI runs it after the suite.
- **Live** (`mix geex.serve`, scratch `XDG_STATE_HOME` and `XDG_RUNTIME_DIR`, stopped by its own
  pid): MCP `initialize` 200 (geex 0.9.0), `notifications/initialized` 202, `tools/list` 13
  tools; `open_file`, then an `insert` after a wide glyph, `x中!yz hello`; `tools/list` over
  HTTP/2 with prior knowledge 200, and with a chunked body 200; `Origin: http://localhost.evil.com`
  403, a GET 405. `/attest`: no token 401, an `Origin` 403, the token and `{}` 400 (over HTTP/2
  too), 2 MB 413. On the TERM the discovery file went, and the log had no error or warning.
- `mix compile --warnings-as-errors --force` clean, and under `MIX_ENV=test`; `mix test
  --warnings-as-errors` 1953 tests + 68 properties + 230 doctests, 0 failures, twice before the
  docs and once after.

**Not checked:** the advisories' attacks (no denial of service was tried); CI's audit step on a
real run (the next push).

### 2026-12-11 — BUG-36: the non-ASCII check counts work, and a trace checks the byte sets stay compiled (ADR-0057)

- **Measured first** (a probe, deleted): a frame and a typed key on the test's 1,000-line files,
  counted in the loop, the buffer and Session. A frame: ASCII about 260,000 reductions, French
  1.39 million, Japanese 1.42 million. A typed key and its frame, loop and buffer: 285,000, about
  300,000 and 1.44 million. The buffer's share is 2,000–19,000 and Session's under 5,000. Linear
  in the line: Japanese lines of 5, 10, 20 and 40 characters cost 329,000 to 1.68 million, about
  38,000 a character a line, against ASCII's 3,200.
- **The regression it guards, put back** (`Geex.Ascii`'s byte sets uncompiled, as before
  52ecdfc): a French frame 7 → 28 ms on the clock but 1,387,768 → 1,389,068 reductions, a
  Japanese one 12 → 28 ms. The old bound, `max(30, 5 × ASCII)` ms, let it pass unloaded.
- **The trace:** on OTP 28 call tracing reaches `:binary`'s BIFs. A Japanese frame and key gave
  `match` and `matches` 2,056 compiled patterns each (`{:ac, ref}`), and otherwise binaries of one
  byte and lists of one.
- **Mutations**, each put back and compared byte for byte: the byte sets uncompiled (the trace
  test fails, the count passes); a quadratic walk in `Width.seek` (the count fails, a French frame
  4,435,663 reductions against ASCII's 263,655; the file's `Width.line` clock test fails too).
- **Under 24 CPU burners** (load 30–33 on 8 cores), the non-ASCII test alone, four runs: the old
  one failed three (a Japanese frame at 41 and 39 ms, a key at 47 ms), the two new ones passed
  every run.
- `mix compile --warnings-as-errors --force` clean, and under `MIX_ENV=test`; `mix test
  --warnings-as-errors` 1954 tests + 68 properties + 230 doctests, 0 failures, twice.

**Not checked:** the trace on macOS (the same BEAM call tracing).

### 2026-12-11 — BUG-34: a file watch that ends tells its owner; on Linux geex runs `inotifywait` itself (ADR-0034, ADR-0041)

- **The shell, probed first** (scripts in the scratchpad, `/bin/sh` = dash): a port program leads
  its own process group and session (pid = pgrp = sid, read from `/proc/$$/stat`). On a missing
  folder the new shell ended in 1 ms with `inotifywait`'s status 1 and left nothing behind. A
  closed port, a killed owner and a SIGKILLed VM each ended all three processes, the VM's case
  within 0.2 s. Under dash, bash and busybox sh, the missing folder ended the shell in 3–5 ms with
  status 1, whether or not the log could be opened.
- **Found while probing:** the first version tried the log with `:`. That is a special builtin,
  so when the log couldn't be opened, the failed redirection ended dash at once (exit 2). `true`
  doesn't end it; M3 below pins this.
- **ADR-0041 §6's hole, probed:** with the shell SIGKILLed alone, the watch went on reporting (no
  exit reached the port, since `inotifywait` holds its output), and the port's close ended the
  other two processes. With the reader SIGKILLed alone, the shell and `inotifywait` outlived the
  probe's VM; afterwards I killed them by their group ID.
- **Mutations**, each put back and checked identical with `cmp`:
  - M1, the library's watch on Linux: every watch test fails, the BUG-34 one with "no matching
    message" and an empty mailbox;
  - M2, no `exec 3<&0`: four fail, because the reader reads /dev/null and ends the group at once;
  - M3, `:` instead of `true`: the unwritable-log test fails.
- **Live**, the TUI through tmux on a scratch git repo, with scratch XDG_STATE_HOME and
  XDG_RUNTIME_DIR:
  - Three watches, nine processes, each process's stderr the scratch log. A file made from
    outside showed in the tree.
  - Killing the tree watch's `inotifywait` brought a new watch with new pids, and a file made after
    that showed.
  - Killing Reconcile's logged "watcher for … ended (:stopped)…". Opening a file in that folder
    (`Alt+F`) watched it again, and an outside write then marked `t.txt` "behind disk".
  - Killing the installed packages' watch logged "the watch on … ended…".
  - Ctrl-X left no watch process, and neither did a SIGKILL of the VM.
- **Release:** `MIX_ENV=prod mix release` built the package `0.9.0+a61aba0e.89a87236.dirty`, and
  `rel/smoke.sh` passed every check in a temp HOME, "a SIGKILLed geex left no file watcher
  running" among them.
- `mix compile --warnings-as-errors --force` clean, and under `MIX_ENV=test`. `mix test
  --warnings-as-errors`: 1959 tests + 68 properties + 230 doctests, 0 failures, three times (once
  before this entry, twice after it).

**Not checked:**
- the inotify limits themselves: raising or exhausting them changes them for the whole machine;
- macOS, whose watch is still the library's;
- a reader KILLed alone in the real app (probed only);
- FreeBSD, for which geex ships no build.

### 2026-12-11 — BUG-35: a typed character costs the screen; the highlighter keeps the edits since its last pass (ADR-0035)

- **Measured first** (a probe on `frame_cost_test.exs`'s 900 KB Elixir file: 176,138 spans, 23,451
  lines; each process's reductions, the least of five runs): a typed character's frame waited for
  3,916,785 reductions in the highlighter (`Span.shift_all/2` 1,409,112, `SpanIndex.build/1`
  2,468,890) and 392,857 in the buffer. A pass gives its spans in start order (checked on that
  file); 30,397 of them overlap the next.
- **The laws:** two properties in `optimistic_test.exs`. A window of the overlay is the window of
  every span shifted across every edit and indexed again; a pass that lands shows its spans
  shifted across only the edits after its text. Up to 40 edits a case, past the 32 kept, with
  `:unknown`s among them. 100 runs each in the suite, and 10,000 in a deep run
  (`GEEX_PROPERTY_RUNS=10000`), green.
- **Mutations**, each put back and checked identical with `cmp`:
  - in `Optimistic`, nine: the window not widened by the bytes added (M1) or removed (M2), the
    ranges' window not widened (M3), a landing pass keeping every edit (M4) or its own (M5), the
    cap leaving the base version (M6), the edits applied newest first (M7), the version always the
    pass's (M8), the cap never applying (M9). Each fails a test; M9 only the example test, since it
    is a cost bound the laws can't see;
  - in the reactor, three: a landing pass dropping the outstanding edits (R1), the old design's
    newer overlay keeping its stale base (R2), a buffer change not kept (R3). Each fails;
  - against the frame guard, three: a full snapshot per pass (229,372 words copied into the
    highlighter on the Elixir file and 120,573 on the TypeScript one, against a bound of 1,000),
    every edit shifting every span (1,973,414 and 1,221,153 reductions, against 60,000), an index
    built per frame (2,533,527 and 1,538,973). Each fails both files.
- **After:** a typed character costs the highlighter about 14,000 reductions on the Elixir file
  with one edit since the last pass, and about 4,400 more for each further edit (TypeScript:
  5,300, and 2,400). The messages it receives for the character copy 52 words into it. A
  pass over the Elixir file takes 527 ms.
- **On the clock**, on the Elixir file with a 120 × 40 screen, the medians of 21 with the machine
  idle. The committed code was measured by stashing the four library files and putting them back
  (checked identical with `cmp`):
  - before the fix: a repaint 49 ms, a typed character's frame 122 ms typing on and 103 ms once
    the highlighter had caught up, the key alone 18 ms;
  - after it: a repaint 46–52 ms and a typed character 78–84 ms typing on (three runs); 51–57 ms
    caught up and the key alone 14–16 ms (two). With no highlighter: a repaint 34–38 ms, a typed
    character 45–48 ms.
  - `Buffer.snapshot/1` takes 2.4–3.2 ms against 0.9–1.4 ms for `Buffer.seq_text/1`, and
    `Session.snapshot/0`, which every frame calls, 5.2 ms.
- **Found on the way, filed:** BUG-38 (each frame copies the buffer's whole snapshot through the
  Session: 229,642 words, of which every line is 181,909 and the blame 46,907; a repaint's calls to
  the buffer, traced: `:snapshot`, `:status`, `:status`) and BUG-39 (an insert's four walks of the
  buffer's list of lines: `Doc.byte_offset/2` 71,848 reductions, `Doc.insert` 82,133,
  `History.differs?/2` 70,363, `Blame.step/4` 38,237).
- **Live** (`/dogfood`, the TUI through tmux on a scratch git repo holding the same 900 KB file,
  scratch XDG_STATE_HOME and XDG_RUNTIME_DIR, the installed Elixir grammar and Birds of Paradise,
  colours read from `capture-pane -e`):
  - line 12077 (`top = if held?, do: top, else: scroll_for(…)`): 0.15 s after typing `abc_` before
    `top`, the four new characters were uncoloured and every token after them kept its colour at
    its new place. 2.5 s later, `abc_top` was one variable;
  - on a new last line, `# again` and then a `z` every 120 ms for 3.6 s: at 128 ms nothing was
    coloured. From 643 ms on, the comment colour (`#6b4e32`) covered a prefix that grew with each
    landed pass, about every 640 ms, while the typing went on; only the last 4 to 8 characters
    were uncoloured at each look. 2 s after the typing stopped, all of it. Before the fix, the
    comment stayed uncoloured until the typing paused;
  - the log held only its two lifecycle lines. The first Ctrl-X named the unsaved file ("kept for
    next time") and the second quit, leaving no VM and no discovery file.
- `mix compile --warnings-as-errors --force` clean, and under `MIX_ENV=test`. `mix test`: 1966
  tests + 70 properties + 232 doctests, 0 failures, three times (once before this entry, then twice
  after it, the second with `--warnings-as-errors`).

**Not checked:**
- a pass outrun by more than 32 edits in the real app: key repeat on a file whose pass takes more
  than about a second (the example test and the property cover the overlay's side);
- the TypeScript file live (its ranges shift the same way; the guard and the reactor's tests
  cover them);
- macOS, and a loaded machine on the clock (the counts are the checks).

### 2026-12-11 — BUG-38: a key and a frame read a view of the buffer, not its snapshot (ADR-0035)

- **Measured first** (a probe on `frame_cost_test.exs`'s 900 KB Elixir file, 120 × 40, the
  cursor mid-file; each message the loop received traced and its words counted, each process's
  reductions the least of five runs): a repaint copied 233,635 words into the loop, one snapshot
  through the Session (228,870); a Down 462,693, two; a typed character 692,262, three (the key's
  read before acting, its dispatch's answer, the frame's). Each read cost the buffer a join of the
  text: 43,087 reductions for a repaint, `Doc.text/1` 38,234 of them.
- **After:** a repaint copies 6,108 words, a Down 6,594, a typed character 6,866, of which the
  highlighter's spans for the rows shown are 5,876–6,145. `Buffer.get_text/1` costs the buffer 22
  reductions once the text is joined (38,696 before). The buffer's part of a repaint is 35,397
  reductions: the cursor's clamp and the two blame reads, each a walk of the list to its row
  (BUG-39's list).
- **On the clock**, the same file, medians of 21, the machine idle, two runs: a repaint 35.5 ms
  before and 22.9–23.0 after; a Down 46.0 and 30.4–31.9; a typed character 57.1–63.3 and
  39.2–43.1. `Session.snapshot/0`, which only MCP calls now, still takes 4.5–5.8 ms.
- **Tests:** `Buffer.view/2`, `snapshot/2` and `blame/3`, a dispatch's `reply: :view`, `Doc.clamp/2`
  (examples and its doctest, which no test ran before: `doctest Geex.Buffer.Doc` is new),
  `Session.view/0` against `snapshot/0`'s cursor. A property: whatever edits, undos, redos, groups
  and syncs a buffer goes through, the text it serves (`get_text/1`, `view/2`, `seq_text/1`) is its
  lines joined. `frame_reads_test.exs` (new): scrolled to line 150 of 2,000, the agent's mark is on
  the row the frame draws it on and the status line names the agent; split, both panes mark it;
  a split's frame copies 407 words into the loop, where one snapshot of that buffer is 15,152.
  `frame_cost_test.exs` bounds the words a frame copies into the loop at 20,000 on both files.
  `Geex.Cost.words_received/3` is the counter, moved out of `frame_cost_test.exs`.
- **Mutations**, eleven, each put back and checked identical with `cmp`: the loop reading
  Session's snapshot (M1: fails the guard on both files and the split's count), another pane's
  buffer read as a snapshot (M2: the split's count), its dispatch answered with a snapshot (M3:
  the guard's typed character, both files), the blame read from the file's top (M4) or shifted by
  the scroll twice (M5: the scrolled and split frames), the status line's author from line 0 (M6),
  a stale text served from the buffer's cache (M7: the property and 18 tests), `Doc.clamp/2`
  without the CRLF rule (M8) or without clamping a negative row (M11), the dispatch's `reply`
  ignored (M9), a view's cursor not clamped (M10). Each fails.
- **Live** (`/dogfood`, the TUI through tmux on a scratch git repo with the 900 KB file and a CRLF
  file, scratch XDG_STATE_HOME and XDG_RUNTIME_DIR): `line 11700`, then `abc` typed: the text, the
  hardware cursor (37,25 → 40,25) and the status line (`11700:4`, `[+]`) agreed. `Alt+=` and a
  `d`: both panes showed `abcd` on that line, the other pane through its own view, the status and
  cursor on the current one. `open crlf.txt` from line 11700: the new tab at `1:1`. Down and
  `Alt+;` on `beta gamma\r`: `2:11`, before the `\r`, and a typed `!` went there. The log held only
  its two lifecycle lines; the first Ctrl-X named both unsaved files and the second quit, leaving
  no VM and no discovery file.
- `mix compile --warnings-as-errors --force` clean, and under `MIX_ENV=test`. `mix test`: 1979
  tests + 71 properties + 233 doctests, 0 failures, three times (once before this entry, then twice
  after it, the second with `--warnings-as-errors`).

**Not checked:**
- an agent's marks live (an attested write needs the captAInHook payload; the frame test checks
  them through the loop's own frames);
- the TypeScript file live (the guard covers it);
- macOS, and a loaded machine on the clock (the counts are the checks).

### 2026-12-11 — BUG-39 (partly): an edit walks to its row, not the file (ADR-0035)

- **Measured first** (`frame_cost_test.exs`'s 900 KB Elixir file, a one-character insert
  mid-file, each piece's reductions the least of five): `Doc.byte_offset/2` 71,854;
  `Doc.insert/3` 82,138; `History.dispatch/2` 190,758 (the insert, the dirty check's sum of every
  line's size, 70,366, and `Blame.step/4`, 38,239). A typed character's work in the buffer, its
  frame's reads included: about 350,000 reductions.
- **After:** `byte_offset/2` 11,743; `insert/3` 11,955; `History.dispatch/2` 26,169;
  `Blame.step/4` 14,193 (25,921 before its two walks over the lines kept above the edit became
  one). A typed character's buffer work on row 100, mid-file and the last row: 43,863, 124,910
  and 203,078 (187,569, 348,155 and 510,057 before); on the TypeScript file 47,649 (137,087).
- **On the clock** (medians of 21): a typed character's frame with the highlighter caught up,
  41.4 ms before and 37.5–40.4 after. The key alone doesn't compare on the clock: each key starts
  a highlight pass over the file, and the passes compete with the next key for the machine.
- **Tests:** `doc_walks_test.exs` (new) holds `Doc.insert/3`, `delete/3`, `replace/3`,
  `byte_offset/2` and `Blame.step/4` to the list functions they replaced, kept in the test as they
  were at 342b7ba, on every input: negative and past-the-end rows, reversed ranges, blames of the
  wrong length. A property: a Doc's bytes is its text's size after any chain of edits. Examples:
  `byte_offset/2` on a row past the end, `Blame.step/4` on six blames of the wrong length, and an
  edit sharing the lines after it (`:erts_debug.same/2`). `GEEX_PROPERTY_RUNS=10000` over
  `doc_walks_test.exs`, `blame_test.exs` and `history_test.exs`: green. The cassette's golden
  takes its byte size from its own recorded lines; the golden is unchanged.
- **The guard:** `frame_cost_test.exs`'s bounds on the buffer's work, 800,000 → 160,000 on the
  Elixir file and 400,000 → 62,000 on the TypeScript one. Two mutations that walk every line for
  each edit again fail both: the dirty check's sum (199,923 and 76,396) and `List.flatten/1` in
  `insert/3` (170,349 and 68,192).
- **Mutations**, thirteen, each put back and checked identical with `cmp`: negative rows out of
  range (N1); the bytes of an insert, a delete, a replace (N2–N4); a row past the end reading no
  line (N5); a range's end walked from after its start (N6); the lines after an edit copied (N7,
  the sharing test alone); the whole-tail look one short (N8); a run walked past without looking
  again (N9); the blame's tail taken by the old middle (N10); the prefix walk stopping when the
  blame runs out (N11, the example alone); the dirty check needing both differences (N12); the
  end counting a run (N13). Each fails. A first round had three survivors: N5 and N11, rare in the
  generators, now pinned by examples and wider row buckets; and a run counter no input could
  change the answer of, removed.
- **Live** (`/dogfood`, the TUI through tmux on a scratch git repo with the 900 KB file, scratch
  XDG_STATE_HOME and XDG_RUNTIME_DIR): at line 11700, `abc` typed (`[+]`, `11700:4`), then three
  Backspaces: clean again at `11700:1`, the dirty check comparing the text when the sizes match.
  Four Rights and Enter: the line split, `[+]`; `Alt+z`: whole and clean; `Alt+Z`: split, `[+]`;
  `Alt+z`: clean. A line appended to the file outside geex: "behind disk"; `Alt+D`: the line at
  23452, "caught up with the disk", the log's reconcile line. `zz` typed at line 11700, `Ctrl-O`:
  the file on disk was byte for byte the original with `zz` and the appended line (899,980
  bytes), the buffer clean. `Ctrl-X` quit in 1.2 s, leaving no VM and no discovery file; the log
  held its lifecycle lines and the reconcile one.
- **Found:** BUG-40, each frame measuring every line for the horizontal scroll bar
  (`Loop.max_line_width/2`: 693,679 reductions and 10.8 ms per pane per frame on that file),
  filed.
- `mix compile --warnings-as-errors --force` clean, and under `MIX_ENV=test`. `mix test`: 1982
  tests + 77 properties + 234 doctests, 0 failures, three times (once before this entry, then
  twice after it, the second with `--warnings-as-errors`).

**Not checked:**
- a tree `Doc` (not built; it needs an ADR);
- an agent's edit through MCP live (frozen; the reconcile path was live);
- macOS, and a loaded machine on the clock.

### 2026-12-11 — The pure core reaches no process (roadmap item 26.1, ADR-0014's amendment)

- **`Geex.Runner`** takes `apply_command/2` and `replay/2` from `Geex.Dispatch`, unchanged;
  `Dispatch` keeps `run/2` and `run_on/3`. Their tests move with them (`runner_test.exs`, was
  `dispatch_test.exs`). `mix xref graph --format cycles`: the 18-module cycle is 11, without
  `Blame`, `History`, `Revert`, `Dispatch` and `Session`.
- **`purity_test.exs`** reads the compiled code of 31 modules and every command, and of each geex
  module they lead to, and fails on any call that isn't on its list of functions that only work
  out a value, naming the way there. It can't pass by finding nothing: `Geex.Dispatch` must be
  caught (`Geex.Dispatch > Geex.Session calls GenServer.call/2`), and a module compiled in the
  test with a call, a capture, two receives, a send, an `apply/3` and a call on a module known
  late must give exactly those, its macro's `File.read!/1` left out.
- **Mutations**, nine, in a scratch copy of the repo, each caught: `Blame` asking `Session`;
  `Coord` reading the clock; the runner reading its own pid; `History` capturing
  `File.read/1`; `Search` shuffling; a `receive` in the runner; `Coord` calling a module known
  late; `History` back to `Dispatch`; a command writing a file.
- **The network test** (only `Geex.Install` makes a request) uses the same reader. A captured
  `&:httpc.request/1` planted in `Geex.Fuzzy` passed the old one, which read import tables, and
  fails the new one.
- **Closing a gap in the BUG-39 entry above.** The 10,000-run property pass it reports ran before
  `Blame.step/4`'s last simplification and before the generators were widened. Run again on the
  final code: `doc_walks_test.exs`, `blame_test.exs` and `history_test.exs`, 15 properties at
  10,000 runs each, 49 passed.
- `mix compile --warnings-as-errors --force` clean, and under `MIX_ENV=test`. `mix test`: 1985
  tests + 77 properties + 234 doctests, 0 failures, twice, the second with `--warnings-as-errors`.

**Not checked:**
- live: nothing a person or an agent sees changed.

### 2026-12-11 — A tree `Doc`, measured and decided (roadmap item 26.2, ADR-0058; docs only)

- **What a tree would save** (prefixes of `loop.ex`, repeated to size; medians): a character typed
  mid-file in 900 KB costs the buffer about 1.2 ms, 0.75 of it joining the text.
- **Found: BUG-41.** One undo replays every recorded command. On a real `Geex.Buffer`, 5,000
  characters typed through `Buffer.dispatch/3`, then `Buffer.undo/1` twice: 32.0 and 30.1 ms on 20
  KB, 2,247 and 1,991 ms on 320 KB, and on 900 KB both calls timed out at 5 s. Once the buffer
  answered again its text was one byte shorter: the undo lands after the loop has given up on it.
- **Reopening** (`Ledger.Restore.restore/1` on entries made by `Ledger.Codec`, no ledger of the
  maintainer's read; only the sizes of the files in the ledger directory were listed): 5,000
  edits take 146 ms, 579 ms, 2,087 ms and 6,559 ms on 20, 100, 320 and 900 KB, decoding about 25
  ms of each.
- **The prototype** (in the scratchpad, not committed): pieces of 32, 64, 128 and 256 lines, a
  blame in runs, 1,000 and 5,000 inserts replayed on 20, 320 and 900 KB. The text and the blame
  are the list version's every time. ADR-0058 has the numbers for 64.

**Not checked:**
- the prototype on deletes, replaces across pieces, negative rows or a text that isn't UTF-8:
  `doc_walks_test.exs` is for the real one.

### 2026-12-11 — A struct for the loop's state (roadmap item 26.3)

- **What the compiler checks** (Elixir 1.20.5, a small module compiled by hand): a field that
  isn't there is caught where a value is known to be the struct, inside a closure and through a
  call to a private function too. It isn't on a value a private function *returned*, unless the
  function it goes to next names the struct. So all 495 heads of `loop.ex` that take the state
  name it (`%State{} = state`), and `state_test.exs` fails on one that doesn't.
- **No misspelled field found**: the first strict compile after the change was clean.
- **Mutations**, in a scratch copy of the repo. Caught by the compiler: a wrong field read,
  updated, read after a private function returned the state, matched in a head, and read in a
  closure. Caught by tests: a head that takes the state plain, one that takes it as a bare map,
  and a wrong field in the table `apply_settings/2` walks, which raises now where it added a key
  (the `edits` setting had no test; it has one).
- **Live, old against new**: one scripted session in tmux (130×40) on a scratch project, 56
  screens kept with their colours and cursor: typing with closed pairs, undo and redo, select all,
  the edits pane and the tree, two splits, the finder, a wide-glyph line scrolled right, the grid,
  the markdown preview, a search and a project search, shell output, the palette, the settings
  tabs, indent and comment, a save, a resize down and back, a close, an outside write, and the
  quit that asks first. The build before gave the same 56 twice; this one gives the same 56, with
  no error in the log.
- `mix compile --warnings-as-errors --force` clean, and under `MIX_ENV=test`, in the time it took
  before (5 s). `mix test`: 1986 tests + 77 properties + 234 doctests, 0 failures, twice, the
  second with `--warnings-as-errors`.

**Not checked:**
- the mouse and the grammar installs, live: the suite drives both.

### 2026-12-11 — File names cut and lined up by display columns (BUG-42)

- **Seen live first** (tmux, 110×24, a scratch project with two long file names in Chinese): the
  tree's rows for them covered the divider, and the editor's second and third lines couldn't be
  read. After the fix each name stops at the tree's edge and the lines are there; the finder, a
  tab cut to its bar and a split's two bars keep theirs too. No error in the log.
- **Tests:** `wide_names_test.exs` draws the tree, a tab too wide for its bar in a split, and the
  finder, through the loop, and fails on any frame with a wide glyph cut in half. `edits_test.exs`:
  each row of the edits pane draws in the pane's width less one, who at the column `who_at/3`
  gives. All four fail on the code before.
- **Properties:** `Width.clip/2` is the longest start of a text that draws in so many columns, and
  `Width.pad/2` draws in the columns asked for, 10,000 runs each. The second failed first, on the
  Arabic number sign, which joins the space put after it; it has an example test.
- **Nothing else moved:** the scripted session's 56 screens (the entry above) are the same as
  before.
- `mix compile --warnings-as-errors --force` clean, and under `MIX_ENV=test`. `mix test`: 1991
  tests + 79 properties + 236 doctests, 0 failures, twice, the second with `--warnings-as-errors`.

**Not checked:**
- a terminal that draws a character at another width than geex measures (an emoji newer than the
  terminal's tables): its row can still be a column off there.

### 2026-12-11 — A frame is drawn from values (roadmap item 26.4, ADR-0014's second amendment)

- **What moved:** the drawing, out of `loop.ex` (8,071 lines, now 6,590) into pure modules:
  `Geex.Loop.Frame`, `TextPane`, `PreviewPane`, `StatusLine`, `Popup` and `Viewport`. The loop reads
  what a frame shows (`Geex.Loop.Reads`) and hands it over.
- **The same frames, every one the suite draws:** a copy of the code before and one of the code
  after, each made to record its frames, ran the suite with the same seed. 126 tests draw 1,514
  frames; all are the same in text, colour and cursor, apart from what is random in both (a
  session's id and the colour it gives, the minute, a file name made from a counter).
- **Live, old against new:** the scripted session's 56 screens (two entries above), the same.
- **With nothing running:** `frame_test.exs` draws frames from a state and reads made by hand, and
  two properties hold over any of them (10,000 runs each): drawing what was just drawn changes
  nothing, and the cursor is on the frame or hidden with no wide glyph cut in half. The second
  found BUG-43 (a long minibuffer input runs off the row, open), and one place BUG-42's fix had
  missed: a popup row drew its description twice, cut differently when it starts with a character
  that joins the one before it. Each part is drawn once now.
- **Calls to other processes for one frame**, counted with a trace: 13 where it was 21 (one pane,
  five tabs), 15 where it was 26 (two panes). The loop's own work is the same.
- **The purity test follows functions for the drawing** and whole modules for the core. Planted in
  a scratch copy, it names a Session read in `Frame`, a clock read in the status line and a file
  read in the preview, each with the way there.
- **Mutations:** 22 more planted in the drawing and the reads. Five passed the suite at first, all
  gaps from before the move, and each has a test now: a wheel's scroll kept for one frame only, the
  time a command has run, the two ends of the "behind disk" mark a click takes, and a preview
  scrolled past its last row.
- `mix compile --warnings-as-errors --force` clean, and under `MIX_ENV=test`. `mix test`: 1997
  tests + 81 properties + 240 doctests, 0 failures, twice, the second with `--warnings-as-errors`.

**Not checked:**
- the settings view, which still draws itself from the loop's reads.

### 2026-12-11 — The minibuffer's row scrolls with its cursor (BUG-43)

- **Seen live first** (tmux, 60 columns): a 72-column command showed its first 60, the cursor in the
  last column whatever was pressed. After: typing shows the end, twenty steps left put the cursor
  mid-row with text on both sides, two letters typed there land there, Home shows the prompt, and
  Chinese typed at the end lines up with the cursor. The command ran as typed.
- **Tests:** seven, each failing on the code before except the one where everything fits: the end
  while typing, the middle, the start, a search's note after a long query, a question that ends on
  its answer, a wide character cut by the left edge, a marked pre-fill, and the screen's own rule
  for that cut. The frame's property has no exception for the minibuffer any more, and draws every
  mode with an input and its cursor anywhere (10,000 runs).
- **Mutations**, in a scratch copy: 12, all caught.
- `mix compile --warnings-as-errors --force` clean, and under `MIX_ENV=test`. `mix test`: 2004
  tests + 81 properties + 240 doctests, 0 failures, twice, the second with `--warnings-as-errors`.

**Not checked:**
- a paste of megabytes into the minibuffer: each key walks the whole input, as before.

### 2026-12-11 — A text is measured once per change, not per frame (BUG-40, roadmap item 26.5)

- **Timed first**, each part of a repaint of the 900 KB Elixir file (16.5 ms, medians of 21): the
  widest line 8.1, the line count three times over 2.4, the cursor's line 1.0, the rows shown 1.4;
  drawing the screen is the 3.6 left. And on 900 KB of Chinese, made for this: 50 ms, 23 of it the
  widest line, whose order by bytes says little there.
- **After** (medians of 41, idle machine; before and after in ms): repaint 18.8 and 7.3, Down 22.0
  and 12.2, a notch of the wheel 28.3 and 8.1, a typed character 24.6 and 16.4; in Chinese 49.5 and
  7.6, 48.9 and 8.3, 71.0 and 7.2, 54.0 and 34.7. At 100 KB between 3 and 12 before, 3 and 9 after;
  at 20 KB the same, 3 to 5.
- **In reductions**, the same test on the code before and after: a repaint 1.10 million and 0.39, a
  typed character 1.14 and 0.62. `frame_cost_test.exs` bounds them at 550,000 and 780,000 (it was 3
  million for both).
- **Tests:** `extent_test.exs`: a property holds the lines and the widest to every line measured
  (tabs anywhere, tab sizes 1 to 8), and what is kept is measured again only when the clock or the
  tab size changes. `mouse_test.exs`: a wheel between a paste and its frame scrolls over what was
  pasted.
- **Mutations**, in a scratch copy: ten, all caught, the wheel's after its test was written.
- `mix compile --warnings-as-errors --force` clean, and under `MIX_ENV=test`. `mix test`: 2006
  tests + 82 properties + 241 doctests, 0 failures, twice, the second with `--warnings-as-errors`.
- **Live:** the scripted session's 56 screens are the same as before.

**Not checked:**
- a Chinese file typed into, live: a typed character there still measures the whole text, which
  item 26.7 changes.

### 2026-12-11 — What BUG-34 left: a watch's second guard, the named `inotifywait`, a test's sleep (roadmap item 26.6)

- **Tests first:** seven of `watch_test.exs`'s eleven failed on the old code: two on the named
  program, four that count a watch's processes, and one that KILLs each of them in turn, ends the
  watch, and finds nothing left. They found a fault in the first draft: `{ …; } >/dev/null` keeps a saved copy of the port's output, so the VM
  never saw a watch end on its own. `exec >/dev/null` in the guard drops it.
- **Three shells:** the tests pass with dash (this machine's `sh`), bash and busybox as `sh`, twice
  each.
- **Live**, in a scratch repository under tmux (three watches: the file's, the tree's, the installed
  packages'), with `FILESYSTEM_FSINOTIFY_EXECUTABLE_FILE` naming a wrapper: the wrapper ran three
  times and an outside write showed as "behind disk". Then one process of each watch KILLed:
  `inotifywait` or the first guard ends the watch, nothing of it is left, and the log says so; the
  second guard leaves the other three running. A KILLed VM left nothing in each case.
- **`install_test.exs`** installs until the watcher notices one, where it slept 300 ms first. A deaf
  watcher, one that tells nobody and one watching another folder each fail it.
- **Mutations**, in a scratch copy: eight in `watch.ex` and three in the installed packages'
  watcher, all caught.
- `mix compile --warnings-as-errors --force` clean, and under `MIX_ENV=test`. `mix test`: 2010
  tests + 82 properties + 241 doctests, 0 failures, twice, the second with `--warnings-as-errors`.

**Not checked:**
- both guards KILLed at once, which still leaves the shell and `inotifywait`;
- the release's smoke check, which counts `inotifywait`s by name and wasn't changed but for its
  comment: CI runs it on a release.

### 2026-12-12 — The document in pieces, the blame in runs (roadmap item 26.7, the first part; BUG-39, ADR-0058)

- **Tests first:** `doc_walks_test.exs` holds every edit, `byte_offset/2`, `line/2`, `lines/3`,
  `slice/2`, `shared/2` and `Blame.step/4` to plain lists, on texts cut into pieces anywhere
  (`Geex.Gen.doc/1`) as well as by their size. After each edit the pieces must count their own lines, join
  into the text and stay within twice a new one's size, and a blame's runs must be as few as they
  can be. At 10,000 runs each (`GEEX_PROPERTY_RUNS`): the first deep run failed on the generator,
  which drew pieces no Doc can have from a deep run's long lines. Corrected, all pass.
- **The cassette's golden is as recorded.** The replayed Doc's lines, text and counts are held to
  the golden's lines; nothing is rebuilt by the code under test.
- **Measured**, the code before and after with one script (medians, an idle machine): ADR-0058's
  amendment has the table. Piece sizes of 32, 64, 128 and 256 lines were compared; 64 and 8 KB stay.
  Through the loop, a typed character with its frame on the 900 KB Elixir file takes 13.5 ms,
  where it took 17; a repaint, a Down and the wheel are the same within a millisecond, and so is
  everything at 20 and 100 KB.
- **In reductions** (`frame_cost_test.exs`): a typed character's work in the buffer is about 9,100
  on the Elixir file and 5,400 on the TypeScript one, where it was 128,000 and 48,000. The bounds are now
  20,000 and 12,000, and one walk of every line, or of every line's writer, trips them.
- **Mutations**, in a scratch copy: 41. Two survived at first: a caret one row past the end, which now
  has its test, and a CRLF file's final newline, whose test my run had left out.
- `mix compile --warnings-as-errors --force` clean, and under `MIX_ENV=test`. `mix test`: 2012
  tests + 86 properties + 247 doctests, 0 failures, twice, the second with `--warnings-as-errors`.
- **Live:** the scripted session's screens are the same as before.

**Not checked:**
- a file of more than 900 KB, or of more than about 24,000 lines;
- the maintainer's own ledgers, which weren't read.

### 2026-12-12 — Undo from a kept state (roadmap item 26.7, the second part; BUG-41, ADR-0058)

- **Tests first**, each failing on the code before: the states a history keeps are held to a replay
  from the base after every kind of transition, over runs that start just short of the 100th or
  200th command so that the rest cross it both ways; `History.state_after/2` to a replay of the
  first commands; an undo after 5,000 edits to the reductions of one after 200; and the words an
  undo and a redo copy into the key loop (15,234 before, 210 now).
- **At 10,000 runs** (`GEEX_PROPERTY_RUNS`), `history_test.exs`'s ten properties pass, in 4.5
  minutes.
- **Mutations**, in a scratch copy: 27. Four survived at first and have tests now: an attestation
  that credits no kept state; a kept state not used by an undo that lands right on it; a ledger
  with more undos than commands; the version `subscribe/2` answers with.
- **`save_undo_perf_test.exs` counts reductions** where it timed (ADR-0057 §7). With the document
  in pieces, a replay for each undone command takes 0.8 s, so its 3 s bound had stopped catching
  the regression it is there for. Counted, it costs 50 times what the fold does.
- **Measured** on a real `Geex.Buffer`, the code before ADR-0058 and now: ADR-0058's second
  amendment has the table. 1,000 undos in a row on the 900 KB file: 1.4 ms each in the middle, 4.9
  the longest; with 20,000 edits recorded, 11 the longest.
- **Live**, a 900 KB file with 5,000 edits recorded and not saved, reopened in tmux on a scratch
  ledger: geex says the changes were restored, and one `Alt+Z` reaches the screen in 63 ms, where
  it took 1.8 s. 40 more sent at once have all landed, at the right line, when the screen is read
  two seconds later; the code before hadn't finished them, and didn't answer Ctrl-X. The scripted
  session's 56 screens are the same as before, its log without errors.
- `mix compile --warnings-as-errors --force` clean, and under `MIX_ENV=test`. `mix test`: 2017
  tests + 88 properties + 248 doctests, 0 failures, twice, the second with `--warnings-as-errors`.

**Found:** a revert of a line whose change a compaction folded into the checkpoint answers that the
change already reads as it did before (BUG-44, next).

**Not checked:** the maintainer's own ledgers, which weren't read.

### 2026-12-12 — A change the ledger compacted away isn't "already reverted" (BUG-44)

- `revert_test.exs`: a line whose change is in a compacted ledger's checkpoint plans to
  `:not_found`, for the hunk and for the whole call, with nothing typed since, with an edit of
  yours and with a later outside change. It failed before the fix, with `:already_reverted`.
- **Live**, a compacted ledger reopened in tmux: `Alt+R` and `Alt+Shift+R` on the line say
  "couldn't find that change in the history".
- `mix test`: 2018 tests + 88 properties + 248 doctests, 0 failures, twice, the second with
  `--warnings-as-errors`.

### 2026-12-12 — A frame drawn from the pieces (roadmap item 26.7, the third part's first half; BUG-40, ADR-0058)

- **Tests first**, 21 failing on the code before. `size_cost_test.exs` is new: a frame, and one
  after a notch of the wheel, in a file of 1,000 lines and in one of 100,000, counted. The code
  before takes 169,000 and 539,000 reductions for them, this 166,000 and 168,000.
  `doc_walks_test.exs` holds `Doc.by_piece/3` to asking for every piece, and for only those between
  the ends two documents share. `extent_test.exs` takes an extent through edits (the widest line cut
  among them) and changes of the tab size, and compares it with every line measured each time.
  `paint_window_test.exs` gives the painter a text cut anywhere.
- **Mutations**, in a scratch copy: 20. Two survived at first and have a test now: a click below the
  last line, and one past the end of a line that ends in `\r\n`.
- **Counted**, the loop's own work on `frame_cost_test.exs`'s files, before and after: on the 900 KB
  Elixir one a repaint 385,000 and 278,000 reductions, a `Down` 425,000 and 285,000, a typed
  character 620,000 and 300,000; on the TypeScript one 0.55 million and 0.41 for a repaint, 0.64 and
  0.46 for a typed character. Its bounds are lower by about as much. The words copied into the loop go up,
  from 6,900 to 21,000 for a typed character: each view carries the text's pieces now.
- **Timed** (ADR-0058's third amendment has the table), and the same screen at three file sizes: a
  repaint takes 2.1 ms in a 27 KB file and 2.5 in a 2.7 MB one, and in Chinese 6.8 ms at 113 KB and
  7.9 at 11 MB. A `Down` still takes 17 ms at 2.7 MB and 22 at 11, which is the key's own reading of the
  text, next.
- **Live:** the scripted session's 56 screens are the same as before, its log without errors.
- `mix compile --warnings-as-errors --force` clean, and under `MIX_ENV=test`. `mix test`: 2021
  tests + 90 properties + 248 doctests, 0 failures, three times, one with `--warnings-as-errors`.

### 2026-12-12 — The keys read the lines they are about (roadmap item 26.7, the end of the third part; ADR-0058)

- **Tests first.** `size_cost_test.exs` now does 48 things in each file, keys, the mouse and typed
  commands: on the code before, 43 cost over 1.25 times as much in a file of 100,000 lines as in one
  of 1,000, and 46 handed the whole text to a call that reads all of what it is given. `nothing` and
  the wheel are the two that didn't. Now none does either. `doc_walks_test.exs` holds
  `Doc.lines_from/2` and `lines_back/2` to the list of lines, from any row, and to reading no further
  than they are taken. `editing_keys_pure_test.exs` gives every function of the keymap a text cut
  into pieces anywhere.
- **The old keymap against this one**, a one-off in a scratch copy: every function, on 60,000 random
  files with CRLF lines, tabs, brackets and wide characters, the same answers for every cursor in the
  text. Below the text the old bracket search crashed and this one stays put; the buffer clamps the
  cursor, so the loop never asks.
- **Mutations**, in a scratch copy: 34. Twelve survived at first. Ten have tests now, most for what no
  test covered before this: a cursor below the text, a file whose only `\r` ends no line, the bracket
  search's last line either way, select-all's cursor, a wheel over a pane whose file got shorter, a
  pipe's landing, a grid address past wide characters, the column kept after typing over a
  selection. The last two change nothing: an undo's target is always in the text, and a search from
  past a line's end finds what one from its end does.
- **Timed** (ADR-0058's fourth amendment has the table). 15 keys in a 2.7 MB file took 9 to 33 ms each
  with the frame and take 3 to 5, where the same screen of a 27 KB file takes 2 to 3. The bracket
  search's worst case, 200,000 characters with no bracket, is no slower.
- **Live:** the scripted session's 56 screens are the same as before. A second script for these keys
  (motions, selections, moves, pairs, clipboard, undo, a pipe, the grid, a split) ran on the code
  before and on this, on a CRLF file with wide characters and on the 2.7 MB one: 113 screens with the
  same text and cursor. On the big file two screens' colours differed, caught while a highlight pass
  was running; the new code run twice differs from itself on the same two.
- `mix compile --warnings-as-errors --force` clean, and under `MIX_ENV=test`. `mix test`: 2029
  tests + 92 properties + 250 doctests, 0 failures, twice, the second with `--warnings-as-errors`.

**Found:** opening an entry of the edits pane, and closing or deleting a file, each copy a whole
snapshot of the buffer for a line or a flag (5 ms on a 900 KB file with 5,000 edits). Next.

### 2026-12-12 — No snapshot for a line, a flag or nothing (roadmap item 26.7's last piece; ADR-0058)

- **Four places took a whole snapshot of a buffer for one answer:** opening an agent's row in the
  edits pane (the first line its call still has), `y` to a revert (the answer was thrown away),
  closing or deleting a file (unsaved or not), and each file of a `replace-all`.
- **Tests.** Nothing covered where a row opens, so that test came first and passed on the old code:
  the call's first line, the next one once you type on the first, and the file's own cursor once
  none is left. `History.first_line_of/2` has three of its own (a call's write, a fast-forward
  credited to several calls, a write a compaction folded into the checkpoint, which the old code
  didn't find) and `Blame.first_line/2` a property against `Enum.find_index/2`.
  `size_cost_test.exs` reads the compiled code for who takes a snapshot: the old code's three extra
  callers fail it.
- **Mutations**, in a scratch copy: 16, one survived (the label a buffer that died closes under),
  which an assertion catches now.
- **Timed** in the loop, a 900 KB file with 5,000 edits: a row opened 5.9 → 0.3 ms, a revert's `y`
  6.8 → 0.9, a close 7.3 → 0.3.
- **Live** in tmux, with a real attestation over loopback: an agent's write held, taken in with
  `Alt+D` and credited; its row opened from another file on line 40, the call's first; `Alt+R` and
  `y` took back the hunk under the cursor; a second revert there refused; `Alt+W` refused with
  unsaved edits. All 12 screens are the same on the code before.
- `mix compile --warnings-as-errors --force` clean, and under `MIX_ENV=test`. `mix test`: 2034
  tests + 93 properties + 251 doctests, 0 failures, twice, the second with `--warnings-as-errors`.

### 2026-12-12 — The fixed bugs in a file of their own (roadmap item 26.8; docs)

- `bugs.md` was 1,329 lines with one open bug in them. The 43 fixed entries are now in
  `bugs-fixed.md`, and `bugs.md` keeps BUG-28. A script made the split and checked it: every entry is
  in exactly one of the two files, word for word, and every line that was under an entry still is.
- The roadmap's bug paragraph, 80 lines naming each fixed bug, is four lines naming the open one.
  Every number it named has its entry.
- Links that meant a fixed bug lead to the new file. A script follows every relative link in the docs
  and the moduledocs, and each heading a link names: in the docs all of them arrive. Seven in the
  moduledocs of `lib/geex/mcp/` are a folder short, from before this, and are next.
- `mix compile --warnings-as-errors --force` clean, and under `MIX_ENV=test`. `mix test`: 2034
  tests + 93 properties + 251 doctests, 0 failures, twice, the second with `--warnings-as-errors`.

### 2026-12-12 — A key held in a big highlighted file (BUG-45; ADR-0035's amendment)

- **Found** typing into a 100,000-line Elixir file in tmux, to check what the roadmap says of one:
  most keys showed in 18 ms, some in 200 to 290. A trace of the highlighter's garbage collections
  put 41 of 58 slow frames across one; the rest came past the 32nd edit since a pass.
- **Tests.** `Geex.Edit.Shift` has the law that it moves a span as the edits do one after another
  (two properties, against `Geex.ShiftReference`), and `Optimistic` the same for its windows and for
  a pass that starts, lands or fails with edits before, during and after. 10,000 runs of each.
  `frame_cost_test.exs` counts a held key, the pass's result and the highlighter's heap: the code
  before costs it 146 million reductions for 100 characters where the bound is 2 million, 3.1
  million words where it is 1,000, and 15 million where it is 100,000.
- **A test of mine failed one run in five**, and the cause was the test: it sent the highlighter a
  change its buffer never made, so the next pass read a text older than the last edit heard, which
  a buffer can't do. Five tests did that. They make real edits now, and ask while the highlighter is
  held, so the answer can't depend on when a pass lands. Eighteen runs of the highlighter's tests beside ten
  busy loops passed.
- **Mutations**, in a scratch copy: 38, one survived, which changes nothing (what it lets through is
  dropped by the filter after it).
- **Timed** in the loop: ADR-0035's amendment has the table.
- **Live** in tmux, the same file, 60 characters as fast as a held key sends them: the last was on
  screen 3.5 s after it was sent, and is now in 2 ms. Read 14 times on the way, the line's colours
  were on their words. The scripted session's 56 screens are the same as before, three runs over.
- `mix compile --warnings-as-errors --force` clean, and under `MIX_ENV=test`. `mix test`: 2031
  tests + 94 properties + 251 doctests, 0 failures, twice, the second with `--warnings-as-errors`.

### 2026-12-12 — A damaged line in a file's history (BUG-47; ADR-0033's amendment)

- **Corrections to the entry above.** I wrote that eighteen runs beside busy loops passed, and had
  counted none. Counted since: 25, of which 24 passed. The one that failed is an older test, on the
  clock (`paint_window_test.exs`, a 2 MB line painted in 1,290 ms where it lets through 500), and
  isn't fixed yet. Six tests had sent made-up changes, not five, and there were 36 mutations, not 38.
  And before the three runs with all 56 screens the same there was one, on a loaded machine, with a
  screen that differed: the redo hadn't been drawn when the script took it. The next screen has it.
- **Found** by a second agent's review of the document core, and reproduced: each of five damaged
  lines stopped a buffer from starting. A fuzz of mine, any JSON value in the place of any other,
  found the ones that decoded and raised later. The same fuzz of the spool, the edits list, the last
  session, a theme and a manifest, 20,000 each, raised nothing.
- **Tests.** An empty object in the place of each value of a ledger is refused; a group's id is a
  whole number from 1; a buffer opens such a file with its history up to the damage, the original
  set aside; and a property, any JSON anywhere in a ledger with every kind of entry, 10,000 runs.
  All four fail on the code before.
- **Mutations**, in a scratch copy: 23 in the decoder. 22 were caught; the last, arguments given as
  base64, got an example of its own, which catches it.
- **The real ledgers**, counted and compared, not shown: 35, with 65,689 lines. Each decodes to the
  same entry as before and none is refused.
- **Live** in tmux, a file whose history has a number for a reconcile stamp: it didn't open, and now
  does, with what was typed before. One whose agent has a number for a session: the terminal went
  blank, and now the file is there. geex stayed running behind that blank terminal until Ctrl-C,
  which is a bug of its own, next.
- `mix compile --warnings-as-errors --force` clean, and under `MIX_ENV=test`. `mix test`: 2034
  tests + 95 properties + 251 doctests, 0 failures, twice, the second with `--warnings-as-errors`.

### 2026-12-12 — An edit on a line before the first (BUG-46)

- **Found** by the same review, at the buffer. Here it was sent over the wire, to `mix geex.serve` on
  loopback: three lines, `replace` from {-1, 0} to {-1, 2}. The answer was five lines with the whole
  text in them again; now it is `error: :row_out_of_range`, the text as it was, and an edit on line 0
  after it works.
- **Tests:** each command on line -1, and a `replace` ending on line 0, refused alone, for a view, and
  in a group, with the text, the history and the change clock unchanged; the same through
  `tools/call`; and a ledger that recorded two such commands replays to the text they made. The
  first two fail on the code before, the third passes on both. A negative column or count was
  refused already.
- **Mutations**, in a scratch copy: five, all caught.
- `mix compile --warnings-as-errors --force` clean, and under `MIX_ENV=test`. `mix test`: 2037
  tests + 95 properties + 251 doctests, 0 failures, twice, the second with `--warnings-as-errors`.

### 2026-12-12 — An editor that keeps failing (BUG-48; ADR-0036's amendment)

- **Found** watching the terminal after BUG-47's file took the key loop down: blank within a second
  and still blank after 25, in the installed 0.9.0 and under `mix run`, with the process alive and
  the terminal's own settings back.
- **Tests:** the wait hears a quit and the tree's end, and a VM of its own, started as the launcher
  starts geex but with no terminal, has one of its processes killed four times: it says that it
  stopped and where its log is, with status 1. On the code before, that VM is still up when its 30 s
  are over. The test takes half a second.
- **Mutations**, in a scratch copy: five, all caught.
- **Live** in tmux, with a release built in a scratch copy and under `mix run`, both with BUG-47's old
  decoder so that the damaged file takes the editor down. Text typed in one file and not saved, then
  that file opened: geex ended within 0.1 s, the message on screen and the terminal as it was. The
  first file, opened again, had the text. Ctrl-X and SIGTERM end it as before, with status 0 and
  nothing said.
- **By hand**, three times of three: the tree ending while geex waits for its first file to open ends
  it the same way, the call that failed in the log. No test has that: it would depend on a race.
- **Not tested:** macOS.
- `mix compile --warnings-as-errors --force` clean, and under `MIX_ENV=test`. `mix test`: 2039
  tests + 95 properties + 251 doctests, 0 failures, twice, the second with `--warnings-as-errors`.

### 2026-12-12 — What the kept states hold, and where an undo changed the text (ADR-0058's fifth amendment)

- **Found** by the second agent's review of the document core, and each measured again here before
  and after. Memory is what a process holds after a garbage collection: 3,000 characters typed in a
  file of one 5 MB line, 150 MB beside the line, now 60. An attestation of one line, with 4,000 runs
  of writers and 70 states kept: the live heap went from 3.9 to 7.6 MB, and now stays. An undo in
  100,000 lines (3.9 MB): 4.9 ms, now 2.8; a redo 2.7, now 0.5.
- **The count of what a state takes**, beside what it took, on seven kinds of file and editing: from
  a little under to twice as much for edits all over a big file, the kind that adds up. The first
  way of counting was eight times over there, and its second version lost the whole document when
  two texts ended differently, which the doctest passed and the measuring didn't.
- **Every undo of 3,000 on the 5 MB line:** 28 ms the median, one of 1.0 s where it passes the oldest
  state kept and one of 0.36 s further back.
- **Tests.** With any limit, the states kept are the newest, each what a replay from the base gives,
  and no more than fit but for the last two; a long line's history measured by the binaries its
  process has; a document shared with another is the same document, counts exactly what isn't the
  other's memory, and finds every piece the edits left alone; a relabelled blame is the same term
  where nothing changed; the footprint equals the old one on any two documents however cut. The
  `size_cost_test.exs` check of every key counts the buffer's process, and its file has lines that
  differ: with all alike, a line added made every comparison after it miss by one.
- **The changed properties at 10,000 runs each**, 28, passed.
- **Mutations**, in a scratch copy: 30. One showed a branch that did nothing, which is gone; one
  needed a test, which it has; the others were caught.
- **Not tested:** a file of more than 100,000 lines.
- **Live** in tmux: the scripted session's 56 screens, undo, redo and a revert among them, are the
  same as before.
- `mix compile --warnings-as-errors --force` clean, and under `MIX_ENV=test`. `mix test`: 2044
  tests + 99 properties + 255 doctests, 0 failures, twice, the second with `--warnings-as-errors`.

### 2026-12-12 — What the review of the key loop found (BUG-49; a regression of ADR-0058's third part)

- **Found** by the first agent's review of the loop, and each made to happen again here first.
- **BUG-49, before:** with the registry's own processes held up, the file's buffer was looked up after
  it had ended, and the answer was the ended process: the file didn't open. With a highlighter that
  ends as the loop asks it for its passes, the loop went down, worse than the review had it. After:
  a new buffer, listed once the registry goes on, and the file shown without colours. Both are tests,
  and each fails on the code before.
- **A long line that isn't ASCII was measured twice for the scroll bar** by each change to it: it is
  the longest by its bytes, and then one of those that could be wider. ADR-0058's third part brought
  that in, so no release has it. The review timed a key on a line of 2 MB at 401 ms, against 256
  before it. A line of 200,000 bytes took 6.7 million reductions here and takes 3.4, what measuring
  it once does, which a test holds.
- **The log** said "git merge-file unavailable" for any error of git's, a binary file's too. It says
  now that git didn't merge the file, and why.
- **Left:** a combining mark typed first in a prompt isn't drawn, as one that starts a line of the
  text isn't (read in the code, not run).
- **Live** in tmux: the scripted session's 56 screens are the same as before.
- `mix compile --warnings-as-errors --force` clean, and under `MIX_ENV=test`. `mix test`, twice, the
  second with `--warnings-as-errors`, in a copy that held this commit alone: 2047 tests + 99
  properties + 255 doctests. One failed there both times, the one that asks git for the checkout it
  is in, and passed once the copy had a `.git`.

### 2026-12-12 — No test reads the clock for a cost, and one wait for them all (ADR-0057's amendment; BUG-50)

- **Nine files moved** off the clock, each bound set from what the work costs and what its regression
  does. Sixteen regressions were planted in a scratch copy, one at a time, and all are caught: a step
  over a bad byte that segments the rest, BUG-17's old walk, a paste into the minibuffer a character
  at a time, a row that reads all of its line's matches, a line map that is one plain diff, a painted
  row or a key that walks the whole line, and the like.
- **One of them passed at first,** and that was the test: it painted a line of a million matches after
  waiting 200 ms for the search, which takes longer, so there were none to paint. It asks the loop's
  state now whether a search still runs, as 20 other waits of that file do.
- **BUG-50,** which the old check let through: a quote typed at the end of 2 MB of minified JSON, 202
  ms before and 17 after, and 464 and 52 with accented letters, timed alone. A property holds that a
  quote gets its closer exactly when a walk by characters finds no string open, on code and on
  awkward text, at 10,000 runs; six mutants, all caught. Live in tmux, a quote typed after a comma at
  the end of 2 MB of JSON with fewer strings in it shows in 39 ms, was 106, where a comma takes 27.
  With accents, 622, was 1,199, where a comma takes 445: a key still walks such a line from its first
  character that isn't ASCII up to the cursor, BUG-12's remainder.
- **The suite on a starved machine:** beside 32 busy loops on 8 cores, stopped after 13 minutes with
  about 1,700 of its tests done. No check of a cost and no wait for a message failed. Five tests ran
  out of time another way: three as wholes (60 s, or 300 for the one that makes 11,000 files), one
  waiting 30 s for two writers, and an undo of 1,000 commands, each its own write to the ledger, out
  of a call's 5 s. Timing that last one alone led to BUG-51.
- **Live** in tmux: the scripted session's 56 screens are the same as before.
- `mix compile --warnings-as-errors --force` clean, and under `MIX_ENV=test`. `mix test`: 2047
  tests + 100 properties + 255 doctests, 0 failures, twice, the second with `--warnings-as-errors`.
- **Not tested:** the starved run to its end.

### 2026-12-12 — A big outside rewrite taken in at once (BUG-51, ADR-0035's amendment)

- **What it cost,** found by timing an undo alone: 10 s to diff 4,000 lines changed of 8,000, and 30
  with every line changed; the undo itself 13 ms. The same diffs take 11 and 6 ms now.
- **Against the old diff,** on every change of a file in two repositories' history: of 6,761 changes
  of up to 200 lines each one has as many lines in its hunks as before, and 6,518 the very same
  hunks (209 of the other 243 have fewer, two joined into one). The 244 bigger ones have 3% more
  lines in all, and the slowest took 90 s before and 0.2 s now. Every one applied gives the new text.
  In six repositories, none of 12,706 changes needed a gap split more than 3 times; 10 are allowed.
- **Properties,** at 10,000 runs: as many lines match as in the shortest way, while that is short;
  the lines of a run are the same, the runs go down both texts and none touch; a change is as far
  down as it can be; a merge is what comparing every pair of hunks and putting them in one at a time
  gives.
- **Mutations:** 24 planted in a scratch copy, all caught in the end. Five got by at first, each a
  case no test had: a second split, a change moved down by two lines, a block moved down past a
  longer one, a big change between lines that all repeat, a repeated line taken for one that occurs
  once. A sixth showed guards the search didn't need, now gone.
- **Live** in tmux, a file rewritten on disk while open: 2,000 lines changed of 4,000 taken in with
  `Alt+D` in 104 ms, was 6.3 s; undone in 40, redone in 67; `revert-call` asks in 55 ms and is made
  in 77, where before it answered "couldn't find that change in the history" after 5 s. For 4,000 of
  8,000: 201, 88, 127, 131 and 864 ms, the last of which is BUG-52. The scripted session's 56
  screens are the same as before.
- `mix compile --warnings-as-errors --force` clean, and under `MIX_ENV=test`. `mix test`: 2057
  tests + 104 properties + 257 doctests, 0 failures, twice, the second with `--warnings-as-errors`.
- **Not tested:** a save while behind and a reopened file, live, on such a rewrite; they take the same
  diff.

### 2026-12-12 — A blame open where the last command changed it (BUG-52, ADR-0058's sixth amendment)

- **What it costs:** the 4,000 commands of a change going up a file with a run for each of its 8,000
  lines step its blame in 3 million reductions (25 ms), and in 68 million before (526 ms). Taking
  such a change in and back, the diffs and all, is 17 million (0.16 s), and was 81 with BUG-51's fix
  alone and 1,420 (91 s) without.
- **Held to the old rule:** a property takes a blame along up to 12 edits anywhere in a file and
  compares it, whole and read from any line, with the one on a plain list of entries from before
  BUG-39. The kept states' and the attestations' properties hold as they were.
- **Mutations:** 15 planted in a scratch copy, all caught, one of them after the doctest of a blame's
  size was given one open in its middle.
- **Live** in tmux: `revert-call` of 4,000 hunks in 8,000 lines is made in 155 ms, was 864. The
  scripted session's 56 screens are the same as before, and so are the 12 of an agent's attested
  edit, its marks and its revert, but for the time of day.
- `mix compile --warnings-as-errors --force` clean, and under `MIX_ENV=test`. `mix test`: 2059
  tests + 105 properties + 257 doctests, 0 failures, twice, the second with `--warnings-as-errors`.

### 2026-12-12 — Very long lines: one accent doesn't slow every key, and a replace goes along once (BUG-53, BUG-54)

- **BUG-53, live** in tmux, a key at the end of a 2 MB line until the screen shows it, the median of
  seven, in milliseconds, before and after:

  | | ASCII | one © near its start | in a word of 20,000 characters | two accents every 37 |
  |---|---|---|---|---|
  | a comma typed | 25, 20 | 388, 19 | 26, 23 | 427, 118 |
  | Left | 17, 15 | 259, 16 | 19, 16 | 399, 90 |
  | a quote typed | 38, 32 | 399, 32 | 37, 33 | 460, 156 |
  | `Alt+\` on a brace | 21, 19 | 549, 17 | 24, 21 | 579, 101 |
  | `Alt+U` | 462, 322 | 453, 497 | 419, 22 | 459, 521 |

  `Alt+U` in the other three goes over 2 MB without a space. A line of 200 KB in Japanese takes
  what it did: a comma 70, Left 45, a quote 90.

- **In one process:** measuring a 2 MB line of JSON with an é at its start, 152 → 1.1 ms; all ASCII,
  2.3 → 1.1; two accents every 37 characters, 147 → 22; French, 160 → 89; Japanese and Russian as
  before (about 100 and 200). `Alt+\` beside its brace at the end of such a line, 203 → 2 ms. `Alt+O`
  from inside a word of 7,000 characters on a 4 MB line, 360 → 7 ms.
- **BUG-54:** replacing 57,000 matches on one line of 2 MB, 98 s → 0.6, and 1.0 with an accent in it
  (35 s with each match cut out by `String.split_at/2`, which was tried first). 8,000 on 280 KB, 1,350 →
  82 ms.
- **Held to the old answers:** a property compares each place `Width.seek/3` finds, by column, by
  display column and at the end, with a walk over the line's characters; another compares `Alt+\` on
  long lines, from anywhere and from each bracket, with a plain read of the whole line. Both also pass
  on the code before. 22 mutants planted in a scratch copy: 19 caught at first, two more once a test was
  added for what they showed (DEL's width; a search that must end where it stopped reading), and one
  changed no answer, counting fewer characters at a time than it may.
- `mix compile --warnings-as-errors --force` clean, and under `MIX_ENV=test`. `mix test`: 2067
  tests + 106 properties + 256 doctests, 0 failures, twice, the second with `--warnings-as-errors`.
  The 30 properties near these two fixes and BUG-52's: 10,000 runs each, green. The
  scripted session's 56 screens are the same as before.
- **Not tested:** a frame or a key on a long line of a script that joins letters (Hindi, Arabic),
  beyond what the generators hold.

### 2026-12-12 — The docs say where geex is now (roadmap item 26.8)

- **The roadmap opens with what is built and a table of what is open,** each row checked against the
  item it names and against the code: no Ctrl or Shift arrow in `Input.Parser`, Page Up/Down only in a
  preview, no Tab completion in the minibuffer, no `select` over coordinates in `Verbs`, nothing that
  reads `COLORTERM` or a `config.toml`. Its old opening is in `roadmap-history.md`: a diff of that file
  against the last commit's roadmap shows one line changed, the heading.
- **Every moduledoc read against the code** (in 140 files), and 36 files corrected. The furthest
  from it: `Reconcile` (one whole-buffer replace, the watcher taking a change in, the merge still to
  come), `Buffer` (an undo replaying from the base), `CommandRegistry` (not started with the
  application, and read by a completion that doesn't exist), and what the catalog, the verbs and the
  MCP modules were waiting for, which the freeze (ADR-0032) settled. `Session`'s and `View`'s are left for
  the commit after this one, which takes out the fields nothing reads. A script that drops the docs and
  comments finds the code of all 36 the same as the last commit's.
- **Corrected in the docs:** this file's strategy (the pure core is `Geex.Runner`'s, the MCP dogfood
  isn't next), the MCP design's status (it said unimplemented), seven links in the `lib/geex/mcp` docs
  that were one folder short, eight written ExDoc's way, which geex doesn't use, and one in BUG-51's
  entry to an ADR by a name it never had, the test counts in `CLAUDE.md`, and what the `orient` and
  `shipshape` skills read first.
- **Looked up by script:** every relative link in the docs and moduledocs resolves, anchors included
  (1,376); every module, function and file that `CLAUDE.md`, the README, the living docs, the skills and
  the moduledocs name is there, but for what the MCP design names that was never built. A function named
  without its module is in the module that names it: that found four with the wrong arity and two that
  are gone. By hand: each key in the README does what its table says in `Loop.Bindings`.
- **Nearly lost:** the entry above this one. The last commit took it from a script and not from the
  working file, so this one would have deleted it. `/shipshape` now checks that the log is only added to.
- `mix compile --warnings-as-errors --force` clean, and under `MIX_ENV=test`. `mix test`: 2067
  tests + 106 properties + 256 doctests, 0 failures, twice, the second with `--warnings-as-errors`.
- **Not checked:** the ADRs' own text, which is as of each decision, and what `notes.md` and the
  research files say.

### 2026-12-12 — The session and the view hold only what is read

- `Geex.Session` held a clipboard, a minibuffer and a layout, placeholders from before each had a place of
  its own, and `Geex.View` a selection, a scroll and a viewport. Nothing read them, in `lib` or in a test,
  and they are gone; their descriptions say what is there now and where the rest lives.
- A scan of the compiled code for a struct field that is never read, by its name, finds `View.viewport` in
  the build before this one and nothing now, in 33 structs. One that shares its name with a field that is
  read would pass it, as `View`'s other two did.
- The scripted session in tmux (typing, undo, panes, searches, a preview, settings, a save, an outside
  change, quitting): its 56 screens are the same as before.
- `mix compile --warnings-as-errors --force` clean, and under `MIX_ENV=test`. `mix test`: 2067
  tests + 106 properties + 256 doctests, 0 failures, twice, the second with `--warnings-as-errors`.

### 2026-12-12 — Deployed: this machine's `geex` is `0.9.0+a298bd9d.89a87236`

- **Installed** at the maintainer's word with `mix geex.deploy` from a clean tree at `a298bd9`, after the
  suite green twice there (2067 tests + 106 properties + 256 doctests). `0.9.0` is kept as the previous
  version; the build before it was pruned. The editor running at the time went on until it was quit.
- **Live, the installed program** in a private tmux with scratch files and state: `--version`; `--frob`
  prints the usage and exits 2; a file, a directory and a bare `geex`; typing, `Ctrl-O`, `Alt+Z`,
  `Alt+Shift+Z`, a change made outside taken in with `Alt+D`; `Ctrl-X` gives back the shell, the cursor
  shown and the alternate screen gone; the discovery file is there at `0600` while it runs and gone after;
  `notes.txt` holding `IO.puts("x")` opens and isn't run; `geex highlight` colours a JSON file. No error
  in the log, four starts.
- **Both installed versions timed** on a 900 KB Elixir file, until each thing shows on screen:

  | | 0.9.0, 2,000 edits recorded | this build, 2,000 | this build, 5,000 |
  |---|---|---|---|
  | opening it, from the shell | 4.9 s | 0.9 s | 1.2 s |
  | a character typed | 111 ms | 17 ms | 28 ms |
  | `Alt+Z` | 4.9 s | 16 ms | 21 ms |
  | the last of 60 held characters, late by | 282 ms | 4 ms | 6 ms |
  | memory | 467 MB | 334 MB | 301 MB |

  With 5,000 edits 0.9.0 didn't open it: the open took more than the five seconds it is given, and the
  start ended in a VM crash. A plain file of 500 MB shows after 3.2 s, one of 1.1 GB after 5.2.
- **Found: BUG-55.** That limit of five seconds is still there. A file with 200,000 edits in its history
  passed it, and the rest of the last session, or of the files named, didn't open.
- **Going back is safe:** 0.9.0's own code opened a history this build wrote (150 edits, a change from
  outside, an undo, a redo, two saves): the same text, and 60 undos and redos through it.
- **A mistake of these checks, cleaned up:** timing scripts run this morning for BUG-51 and BUG-52 opened
  buffers without a `ledger_dir`, so they left 18 ledgers of scratch files in the real state directory,
  74 of its 87 MB. Removed with `mix geex.ledger forget`; a copy made first showed nothing else changed.
- **Not checked:** a build for another machine (CI's), and days of real use, which is what this deploy is
  for before a release.

### 2026-12-12 — A file that can't be opened: named, and the keys still work (BUG-56)

- **Live, from the checkout** in a private tmux with scratch files and state. `geex secret.txt`, a file
  with no permissions: a scratch buffer, and "couldn't open secret.txt: permission denied" on the status
  line; `Alt+F`, a name, Enter opens that file; `Alt+M`, Esc and `Ctrl-X` work. The same file beside a
  fine one: the fine one opens and takes typing, and the first `Ctrl-X` names the unsaved edit. A link to
  itself: "too many levels of symbolic links". Two that can't be opened: both named in one line. `open
  secret.txt` typed in the editor: the same words. Each is in the log as a warning.
- **The tests, checked by undoing the fix:** each of its nine parts was taken out of a scratch copy on its
  own, and a test of that part failed. The first round of this found a fault in a new test, not in the
  code: it passed only when another test had run before it and left a project root behind. It sets its
  own now, and the file passes under 21 seeds.
- **BUG-28 looked at again** on the installed build, and left parked: what was seen is in its entry.
- `mix compile --warnings-as-errors --force` clean, and under `MIX_ENV=test`. `mix test`: 2078 tests + 106
  properties + 257 doctests, 0 failures, twice, the second with `--warnings-as-errors`.
- **Not checked:** macOS, and a file that stops being readable while it is open.

### 2026-12-12 — A start with a slow file opens them all, and says which it is at (BUG-55)

- **Live, the installed build against the checkout,** in a private tmux with scratch files and state: `geex
  one.txt big.ex two.txt`, `big.ex` with 400,000 edits in its history (97 MB), which take 17 s to replay.

  | | `a298bd9`, installed | this checkout |
  |---|---|---|
  | while it is read | nothing drawn | the tree, and "opening big.ex…" |
  | then | `two.txt` and `big.ex`, `big.ex` shown | all three, `one.txt` shown |
  | a session of two panes holding it | one pane of two tabs | both panes, their tabs, the one you were in |

- **Keys while it is read:** `Alt+T` hides the tree and shows it; `open two.txt` is answered "can't open
  two.txt yet: still opening big.ex"; `Alt+Y` opens the settings and Esc closes them; `Ctrl-X` ends geex 2.0
  s later, the shell back and usable, one warning in the log.
- **The tests, checked by undoing the fix:** each of its eight parts was taken out of a scratch copy on its
  own, and a test of that part failed. None waits for a time: what starts a buffer is held still, and the
  session has to answer meanwhile.
- `mix compile --warnings-as-errors --force` clean, and under `MIX_ENV=test`. `mix test`: 2082 tests + 106
  properties + 257 doctests, 0 failures, twice, the second with `--warnings-as-errors`.
- **Not checked:** a disk that is itself slow, and a file that slow opened from inside, which still holds
  the editor (roadmap item 9).

### 2026-12-12 — The tree follows a project with a folder nobody may read (BUG-57)

- **Live, the installed build against the checkout,** in a private tmux with scratch files and state: a git
  project with `pgdata/`, no permissions on it, git-ignored and then not. The installed `a298bd9` shows a
  new file not within 5 s, and its log has "the file watch keeps stopping". The checkout shows it 0.16 s
  after it is made, at the root and in a folder that is unfolded, with nothing in the log.
- **`inotifywait` and `access` asked directly:** a folder without read permission ends the first ("Couldn't
  watch noread: Permission denied") and is `:write` to the second; one you may read but not enter is
  watched, and `:read_write`. So what is left out is what it would fail on.
- **The tests, checked by undoing the fix:** each of its four places was put back in a scratch copy on its
  own, and a test failed. The first round found one without a test, a folder shut after it was watched; it
  has one now. One runs the real `inotifywait`.
- `mix compile --warnings-as-errors --force` clean, and under `MIX_ENV=test`. `mix test`: 2084 tests + 106
  properties + 257 doctests, 0 failures, twice, the second with `--warnings-as-errors`.
- **Not checked:** macOS, whose watch is the library's own program, and a run as root, who may read
  everything: there the new tests have nothing to leave out, and the first passes without asking.

### 2026-12-12 — Started in a deleted folder, geex says so (BUG-58)

- **Each shell asked** in a folder that is there, deleted, deleted and made again, and moved: dash, bash,
  `bash --posix` and busybox's. `pwd -P` prints nothing in the second and third, the new place in the
  fourth. Its exit status is 0 in dash and busybox all the same.
- **The real launcher and VM,** a copy of the installed release with the new launcher in it: in a deleted
  folder the old one ends with "cannot start loader", `Runtime terminating during boot` and a crash dump;
  the new one prints two lines and exits 1, with no dump. dash itself complains first (`getcwd() failed`),
  before the launcher has started. From a folder that is there, `--version` answers as before.
- **The tests** run the launcher in every one of those shells this machine has, also after `self prune`,
  which has to work there. Four wrong versions in a scratch copy each failed one: no check, the exit
  status, whether `$PWD` is there, and the check before `geex self`.
- **CI's smoke test has the step too,** for macOS's `sh`. Not run yet: it runs with the next release build.
- `mix compile --warnings-as-errors --force` clean, and under `MIX_ENV=test`. `mix test`: 2087 tests + 106
  properties + 257 doctests, 0 failures, twice, the second with `--warnings-as-errors`.
- **Not checked:** macOS.

### 2026-12-12 — The syntax tree is kept, and the languages inside a file have colours (ADR-0059, BUG-59, BUG-60)

- **A part of a text has the colours it has in the whole.** 25,300 stretches of real files, each asked of
  the tree alone and cut out of all of the file's colours: the same. So were 379,000 in 31,600 texts that
  are nested deep or can be read in many ways.
- **Reading what changed finds what reading it all does.** Over real files in 14 languages edited at random,
  the two differed in 2 of 253,543 texts without a syntax error and in 169 of 333,593 with one. That is why
  a text at rest is read from nothing (ADR-0059 §6).
- **The line changed in tree-sitter,** with it and without: whole trees of 85,959 readings of files on this
  machine, 17 grammars, 1 GB, thousands of them with errors. None differs, and none is slower by 0.3 s.
- **Texts made to be hard,** each run under a cap of 6 GB: 100 KB of every construct that nests, in all 17
  grammars. None ended the VM, and the most one took was 328 MB.
- **Live, the installed `a298bd9` against this checkout,** in a private tmux with scratch files and state:

  | | `a298bd9`, installed | this checkout |
  |---|---|---|
  | 24 KB of `a=>` in an Erlang file, a key typed | "Segmentation fault" | opens, takes typing |
  | 32 KB of `[a]([a](` in Markdown, previewed | "Segmentation fault" | shown |
  | 128 KB of pasted Python signatures, previewed | 23 s and 5.8 GB | 0.75 s, 75 MB more |
  | a Markdown file with front matter, markup and five fenced languages | the blocks one colour, the markup none | each in its own colours, `~H` in the Elixir block too |

  The scripted session's 56 screens have the same text as before. The colours of 30 differ, and only in
  Markdown: its headings, emphasis, inline code and the Elixir in a fenced block.
- **Files that want one parser at once:** 30 of 899 KB, 80 of 248 KB, and 20 with three other programs on
  each core, nine times. None was left unread. While 24 Markdown files were read whole again, the slowest of
  1,000 frames took 16 ms.
- **By a second session, which didn't write it:** 693 random sessions over 1,622 files, with parsers kept
  busy and three other programs on each core: no pane was left plain or in wrong colours. Nor was one in the
  editor itself, the same keys typed in `1b603ba` and here, or after 36 rounds of editing redrawn and opened
  afresh. Grammars replaced while passes waited: 1,144 texts, the same. It found three faults, each fixed
  with a test. A text left alone lost a block's colours for a moment if that language's parser was busy. One
  whose grammar file couldn't be read was read again every second. And a block that no parser gets through
  held up the colours of every key typed in its file by five seconds.
- **What it found and is left:** with three other programs on each core, a frame in some thousands goes
  without colours once, and is drawn again. A grammar installed while a block's parser is at another file
  leaves that block plain until it is free, up to a second.
- **The tests, checked by undoing the fix:** each rule was broken on its own in a scratch copy, over 200
  times in geex and 68 in the library. A test failed each time but for 6 and 7, which change nothing a test
  could see, need a text of over 4 MB, or are about a panic nothing raises.
- **`reactor_test.exs` and `reactor_compile_test.exs`** 40 times beside another suite: 40 passed. An earlier
  version had failed once in 40, which is how it was found that two files could each compile a grammar, and
  hold parsers of their own (ADR-0059 §7).
- **`frame_cost_test.exs`** holds the Elixir and TypeScript files to 10,000 words copied into the
  highlighter for a typed character. 300 are usual. On a busy machine the library answers a frame's
  look-up from a thread of its own, and the screen's spans come in a message, up to 3,400 words.
- `mix compile --warnings-as-errors --force` clean, and under `MIX_ENV=test`. `mix test`: 2176 tests + 109
  properties + 263 doctests, 0 failures, twice, the second with `--warnings-as-errors`. The library's 52
  tests passed twice, and in a fresh clone.
- **Not checked:** macOS, and days of real use.

### 2026-12-12 — An agent's credit outlives a geex stopped while it opens the file (BUG-61)

- **Live, a release build of `1b603ba` against one of this,** in a private tmux with scratch files and
  state: `geex slow.txt`, a file with 400,000 edits in its history and one agent's write noted since,
  stopped after 2 s and started again.

  | | `1b603ba` | this |
  |---|---|---|
  | `Ctrl-X`, and a SIGTERM, take | 2.1 s | 2.1 s |
  | the note of the agent's write, then | gone | there |
  | the next start says | "recorded as an outside change" | "credited to claude-code/sess-123 (1 edit)" |

- **The tests** hold the read of the ledger, with a FIFO in its place, and look at the spool meanwhile:
  it is there, and an entry added then is still there once the first is credited. A spool left behind
  after its credit was recorded credits nothing twice.
- `mix compile --warnings-as-errors --force` clean, and under `MIX_ENV=test`. `mix test`: 2180 tests + 109
  properties + 263 doctests, 0 failures, twice, the second with `--warnings-as-errors`.
- **Not checked:** macOS.

### 2026-12-12 — A change made while geex was starting is seen (BUG-62)

- **Live, a release build of `1b603ba` against one of this,** in a private tmux with scratch files and
  state: three files, one with 200,000 edits in its history, and another program that writes `one.txt` 1.6 s
  after the start. `1b603ba` shows its old text, without a mark, and "no edits yet". This shows "behind disk
  (Alt+D)", and the change has its row in the edits pane.
- `mix compile --warnings-as-errors --force` clean, and under `MIX_ENV=test`. `mix test`: 2181 tests + 109
  properties + 263 doctests, 0 failures, twice, the second with `--warnings-as-errors`.
- **Not checked:** macOS.

### 2026-12-12 — A block given up once is tried once more (ADR-0059)

- **Why:** a block inside a file has its second to be read, on the clock. With geex stopped (`SIGSTOP`) for
  three seconds at a random moment of the first 120 ms, one block in 36 files lost its colours, and had them
  back only when it was edited itself. A machine short of memory, or a virtual one whose host slept, could
  do that. A busy one didn't: with 60 busy loops on geex's one core, none of 88 blocks was given up.
- **A healthy block given up,** its limit set to nothing for a moment, has its colours back after a key or a
  new line above it, a page down and back, or a key in it. With nothing typed it stays plain.
- **A block no parser gets through** costs the first key typed elsewhere one second more, 1,011 ms, and the
  next ones 0 or 1 ms, as before. In the block each key still takes its second.
- **The test, checked by undoing the rule** five ways in a scratch copy: caught each time.
- `mix compile --warnings-as-errors --force` clean, and under `MIX_ENV=test`. `mix test`: 2181 tests + 109
  properties + 263 doctests, 0 failures, twice, the second with `--warnings-as-errors`.
- **Not checked:** a machine that really slept.

### 2026-12-12 — Any name a file can have (BUG-63)

- **Live, a release build of `1b603ba` against one of this,** in a private tmux with scratch files and
  state:

  | | `1b603ba` | this |
  |---|---|---|
  | `geex $'caf\xe9.txt'` | exit 1, a crash dump | opens as `caf�.txt`; what is typed is saved to the same name |
  | the same from the tree, one key typed | the tab closes, the key is lost | typed |
  | `LC_ALL=C geex café.txt` in a folder `dér` | a tab `cafÃ©.txt` without text, "no files" in the tree | the file, and the tree |
  | a folder `caf\xe9/` in the project, a file made by another program | "can't watch", and it doesn't show | it shows |
  | `Alt+F` and `hist` in a project with one such file | every file, whatever is typed | `hist.txt`; `noir` finds `caf� noir.txt` |
  | started inside `caf\xe9/` | 15 lines, exit 1, a crash dump after 3 to 4 s | two lines, exit 1, no dump |

  The `Alt+F` row is this checkout's. The last one also in the C locale, below such a folder, through a
  link to it, with `GEEX_SERVE=1`, and in a terminal. From above, `geex $'caf\xe9'` opens it, and all in it
  can be edited and saved.
- **Asked of the VM itself:** an argument that isn't UTF-8 comes as `{:error, read, rest}`, and
  `:file.get_cwd/0` in such a folder as `{:ok, {:error, _}}`.
- **Back to 0.9.0 with `geex self rollback`,** by a second session: such a file open in a tab, and another in
  a folder `d\xe9/`, renamed and typed in without a save. A first version wrote the path as bytes alone, and
  0.9.0 dropped the whole session for it, and the history from the rename on, what was typed with it. With
  the name beside the bytes 0.9.0 brings back the other tabs, all of the history and the unsaved edit.
- **The codec's own examples** weren't run by any test, and now are.
- **The tests** give the codec, the kept session and the edits list paths of any bytes, and start two VMs
  in such a folder. `rel/smoke.sh` asks the installed program, on Linux, in the C locale and in a UTF-8 one.
  It passed with this build.
- `mix compile --warnings-as-errors --force` clean, and under `MIX_ENV=test`. `mix test`: 2192 tests + 109
  properties + 265 doctests, 0 failures, twice, the second with `--warnings-as-errors`.
- **Not checked:** macOS, which takes only UTF-8 names, and `shellcheck` on the new lines of `smoke.sh`:
  CI has it.

### 2026-12-12 — `mix geex.ledger` reads a ledger with a revert in it (BUG-64)

- **A VM of its own** with only the codec's modules loaded, as the task has: a ledger with one `Alt+R` in it
  failed to read, and now reads. The test does the same. The editor, which loads every module as it starts,
  never had this.
- `mix compile --warnings-as-errors --force` clean, and under `MIX_ENV=test`. `mix test`: 2193 tests + 109
  properties + 265 doctests, 0 failures, twice, the second with `--warnings-as-errors`.

### 2026-12-12 — Outside a git project too, every name is listed (BUG-63)

- **Live, the installed `a298bd9` against this checkout,** in a folder that isn't a git repository, with
  `caf\xe9.txt` and `docs/caf\xe9 noir.txt` in it: `Alt+F` and `caf` says "no files match" there, and
  lists both here.
- **The tests** list such a file and a folder, in a git project and outside one. A folder with nothing else
  in it was also taken for an empty one when you asked to delete it.
- `mix compile --warnings-as-errors --force` clean, and under `MIX_ENV=test`. `mix test`: 2195 tests + 109
  properties + 265 doctests, 0 failures, twice, the second with `--warnings-as-errors`.
- **Not checked:** macOS, which takes only UTF-8 names.

### 2026-12-12 — A save that fails says why (BUG-65)

- **Live, a release build of `1b603ba` against one of this,** in a private tmux with scratch files and
  state: a file with mode 444, a key typed, `Ctrl-O`. `1b603ba` shows `ro.txt [+]` and nothing else; this
  shows `ro.txt [+]  not saved: permission denied`.
- **The tests** save where the file's folder is gone, where a folder is in the file's place, and in a buffer
  without a file. What is said for a full disk, for a file that keeps changing under the save and for a
  buffer that failed is checked by giving the loop that answer.
- `mix compile --warnings-as-errors --force` clean, and under `MIX_ENV=test`. `mix test`: 2198 tests + 109
  properties + 265 doctests, 0 failures, twice, the second with `--warnings-as-errors`.
- **Not checked:** a disk that is really full.

### 2026-12-12 — What a review of the start found (BUG-66, BUG-67, and more to BUG-55 and BUG-56)

- **Live, a release build of `1b603ba` against one of this,** in a private tmux with scratch files and
  state:

  | | `1b603ba` | this |
  |---|---|---|
  | `geex *`, 1,022 files and a folder | a `[scratch]` tab more | the files |
  | the same with 1,024 files | exit 1, a crash dump | the files |
  | the same with 1,100 | exit 1, a crash dump | 1,024 of them, and "couldn't open f1025.txt (too many files are open), …" |
  | `geex`, its last session's two files in a folder with no permissions | `[scratch]`, no word, the session emptied | both named, "(permission denied)"; the session as it was, and back once the folder is open |

- **1,800 random starts:** a slow file among those named, and keys, clicks, pastes and commands sent while
  it was read, renaming, deleting and replacing among them. None stopped the editor or held it for a
  second, and each ended with a tab for every file that can be opened, and none for one that is gone.
- **The tests, checked by undoing the fixes** of BUG-61 to BUG-63 and BUG-65 to BUG-67 one at a time, 88
  times, in scratch copies. The suite failed for 84 and the smoke test for three. One changes nothing a
  test could see.
- `mix compile --warnings-as-errors --force` clean, and under `MIX_ENV=test`. `mix test`: 2210 tests + 110
  properties + 266 doctests, 0 failures, twice, the second with `--warnings-as-errors`.
- **Not checked:** macOS.

### 2026-12-12 — 0.10.0, naming `catalog-v4` (ADR-0041)

At the maintainer's word: `@version` 0.10.0 from main at `a1b3a98` (CI green, run 49052596060), with
tree_sitter_wasm at the pinned `c7aa985`, both trees clean. No grammar or theme changed since 0.9.0, so there
is no catalog release. What did change is in the changelog.

- **Upgraded from the public 0.9.0,** by a second session, with `geex self update` over a state that had been
  worked in. The first screen is the same, but for which of the start's messages shows. Eleven settings, the
  theme, 17 languages, the command history and the unsaved edits are there. 444 undo and redo steps through
  15 histories give the same text in both versions, and an agent's edit made while geex was closed is
  credited in both.
- **And back, with `geex self rollback`,** after work in the new version: 0.9.0 shows the same first screen
  and edits pane, and 599 steps through 14 histories give the same text and command. Forward again after work
  in that: the same for 763 steps. No warning or error in either's log, nothing set aside as damaged.
- **Random histories,** begun in one version and continued in the other, either way round: 144,417 undo and
  redo steps give the same text. For a file that changed on disk while it was closed, the two can match its
  lines differently: over unsaved edits, two files got a blank line more, or a line in another place. In the
  one read line by line, nothing of either side was missing.
- **Both at once:** 0.9.0 still running through the update, the same file open in both. The new one says that
  another geex records its history, and nothing was lost when both had quit.
- These four ran on builds without the last small changes (`b00b3ea`, `05c76c5`); the release build gets the
  first two again.
- **The highlighter on `a1b3a98`,** by the session that had checked it before: 263 random sessions over 648
  files, and 1,429 texts. No pane was left plain or in wrong colours. 42 files with odd names, a newline or an
  escape sequence among them, are read as their language.
- **Every property 10,000 times:** 110 of them, 0 failures (seed 78367).
- **The release workflow, dry:** all four targets build and pass the smoke, with the library's own C code for
  the first time on both Macs and on arm64. The first run was stopped on the Intel Mac, where Homebrew had
  been compiling tmux for 18 minutes and was still at CMake (the message of `4f28378` says over 20, which it
  hadn't got to). With the tmux project's own build that step takes a second. The smoke also passed, on both
  Macs, in a folder that was deleted, which BUG-58 had left open.
- `mix compile --warnings-as-errors --force` clean, and under `MIX_ENV=test`. `mix test`: 2210 tests + 110
  properties + 266 doctests, 0 failures, twice, the second with `--warnings-as-errors`.
- **Not yet:** this machine's build and its smoke (`mix geex.deploy`), and the `v0.10.0` tag with its release
  run and the smoke from the public URL.

### 2026-12-12 — 0.10.0 published, smoke green; deployed and installed (ADR-0041)

- **Before the tag**, `mix geex.deploy` built and installed `0.10.0+b09d0f78.c7aa985b` from `b09d0f7`, and
  `rel/smoke.sh --version 0.10.0+b09d0f78.c7aa985b` on its package passed, its new checks among them: a folder
  that was deleted, and names that aren't UTF-8, in the C locale and in a UTF-8 one. CI on `b09d0f7` green
  (49053520195), and the release workflow dry on the same commit, all four targets (49053528155).
- **Live**, the installed build in a private tmux with scratch state: a file, typing, `Ctrl-O`, undo and redo, a
  change from outside taken in with `Alt+D`, `Ctrl-X` back to a usable prompt, a folder and a bare `geex`,
  `--frob` (2), the discovery file `0600` while it runs and gone after, and no warning in the log. With an empty
  data folder, all 17 languages and Birds of Paradise installed from the public `catalog-v4`, and
  `geex highlight` gave a Markdown file with seven languages in its fences, front matter and a script in HTML
  their colours. A file with a Latin-1 name was found with `Alt+F`, typed in and saved.
- **Upgrade and rollback with the release build:** the same second session, from the public 0.9.0. The
  first screen is the same after the update, after `geex self rollback` and after updating again, but for which
  start message shows, and so is the edits pane. 599 undo and redo steps through 15 files agree after the
  rollback, and 763 after the second update. Names that aren't UTF-8 and ledgers the new version had compacted
  read the same, and no log has a warning. Two more random histories, 16,160 steps: no difference. In 40,000
  random merges the new version gives up slightly fewer unsaved lines to the disk's than 0.9.0, 11,576 against
  11,906, and neither lost one added on disk.
- **v0.10.0** tagged ("geex 0.10.0") on `b09d0f7` and pushed: release run 49054087335 green in seven minutes,
  with four builds, the publish, and six post-release smokes from the public URL, the Intel Mac's among them.
  Latest is v0.10.0: four tarballs, install.sh, SHA256SUMS.
- **Installed** with `geex self update`: `geex 0.10.0`, the deploy's build kept as previous, `0.9.0+a298bd9d`
  removed (no geex was running). The live checks again on the public build; and on a copy of the maintainer's
  own state, their kept sessions: every tab back, nothing to say about any file, no warning.
- **The public release, by the second session:** a plain `geex self update` from 0.9.0, and the same path with
  the same numbers. All 146 of geex's and the library's modules have the same code as in the build checked
  before the tag; the native library is GitHub's own, and colours six files alike.
- **Found meanwhile, and open:** a release carries no licence texts, its own or of what it ships (BUG-68). 0.9.0
  is the same.

**Not checked:** the macOS and arm64 builds beyond CI's smokes.

### 2026-12-12 — The licences of what a release ships (BUG-68, ADR-0041)

- **What the list says is right, checked against others'.** For the parts of Erlang/OTP that geex ships it names
  the same terms as the bill of materials OTP 28.1.1 is published with, and for Elixir the same as 1.20.5's. Every
  one of the 44 crates whose paths the compiled library still has in it is in the list. No file OTP's bill leaves
  without a licence is one geex ships: the rest are for Windows.
- **What a part didn't say, traced to where it came from.** `file_system`'s program for macOS is byte for byte
  synrc/fs's of April 2017, ISC then, and its two compatibility files are rb-fsevent 0.9.4's, MIT. The C library
  inside tree-sitter's source names its functions in a list beside it, and all but the allocator are wasi-libc's.
  Rust's own page leaves out five crates its standard library is built with, `miniz_oxide` and `adler2` among
  them, which are nowhere else in geex.
- **`rel/build-runtime.sh` for real,** twice, on this machine: 1.4 MB in `PREFIX/licenses`, all 26 of
  `public_key`'s files that aren't under OTP's licence among them.
- **A release built with that runtime:** 17 parts with Erlang/OTP, 12 with Elixir and the Hex packages, and 113
  crates, 84 texts in all, each once. 47 KB of the 16.8 MB package. No Windows program in it.
- **`rel/smoke.sh` on that package,** from install to uninstall, passed, with its new check; and the form of that
  check a public version gets, by itself, on the same files.
- **A release build's rule** (`GEEX_RELEASE=1`), on the step by itself: it stops with this machine's OTP, which
  has no licences, and names it; with the runtime above it goes on.
- **The bug, as it was:** the public 0.3.0, 0.4.0 and 0.8.0 for linux-x64 have no licence file either, and each
  has the Windows program.
- `mix compile --warnings-as-errors --force` clean, and under `MIX_ENV=test`. `mix test`: 2218 tests + 110
  properties + 268 doctests, 0 failures, twice, the second with `--warnings-as-errors`. The new tests pass on that
  runtime too, where they check its parts as well.
- **Not checked:** macOS and arm64, and the release workflow. CI's runtimes are built anew for this, since the
  script changed.

### 2026-12-13 — Birds of Paradise nearer to Zed's, and the cursor in the theme's colour (ADR-0023)

- **Against the maintainer's pictures of Zed:** every pixel looked at is the colour the Zed theme's file gives
  for it: the file, the tree, a picked row, the row under the mouse, the cursor's line, the selection, the
  cursor, and the names git has something to say about. geex's two new colours are that file's.
- **Live**, this checkout in a private tmux on a scratch project: the tree darker than the file, its picked row
  plain to see, and readable in the edits pane, a command's output, the palette, the finder and the settings,
  descriptions too; the tab of a pane without focus; a Markdown file's links in the file and in the preview.
- **The cursor, byte by byte, on a pty of its own:** `OSC 12 #EF5D32` at the start with Birds of Paradise in the
  settings, again after a stop and a continue, and `OSC 112` on Ctrl-X and on SIGTERM, both leaving with 0.
  With the terminal theme nothing is sent; `theme birds-of-paradise` sends the colour, `theme terminal` gives the
  terminal's back, and the way out then sends nothing.
- **Selection and search in both colours**, geex's purple and Zed's brown, for the maintainer to choose from.
  Zed's is 11.4 from the file by CIEDE2000, the purple 24.2; a comment on either is hard to read (contrast 1.4
  and 1.1), being the dim brown.
- `mix compile --warnings-as-errors --force` clean, and under `MIX_ENV=test`. `mix test`: 2223 tests + 110
  properties + 269 doctests, 0 failures, twice, the second with `--warnings-as-errors`.
- **Not checked:** the maintainer's own terminal (Windows Terminal), where the cursor's colour is for them to
  see; macOS's.

### 2026-12-13 — geex's git runs nothing a repository names, nor goes where it says (BUG-69, BUG-70, BUG-72, BUG-78, BUG-84, ADR-0060)

- **The bugs, on 0.10.0 as installed:** opening a file in a repository whose `core.fsmonitor` names a program ran
  it. That release's captAInHook payload, on the repositories below, ran something in 66 of 207 tries.
- **Every call geex makes by itself,** on twelve repositories that each try it another way. One has a file
  monitor, hooks, in files and named in its settings, five filters, a submodule with a filter of its own, a program
  for Microsoft's git to ask which files there are, and an answer ready for geex's own question. The others have a
  fetch run something: the remote's program, `ssh`, `ext::`, a `git://` proxy, an alias where a helper is looked
  for, a bundle with a hook, a bundle over https that asks for a password. With git 2.20.5, 2.25.1, 2.28.0,
  2.30.2, 2.34.1, 2.39.3, 2.44.0, 2.45.0 and 2.56.1, built for this, Microsoft's 2.56.1, which the second session
  built, and Ubuntu's 2.43.0 as it is and as it was before it learned `GIT_NO_LAZY_FETCH`, each with a program
  called `false` first on the PATH. Nothing ran, in 144 of 144. Asked as anybody would, the same gits ran something
  in 125: the rest are ways they don't have.
- **The payload** on the same repositories, before an agent's command and after it, once calling themselves
  partial clones and once not, with the gits from 2.30 on: nothing ran, in 207 of 207. With 2.30.2 it doesn't look.
- **Microsoft's own way to fetch** runs a program of that git's, which a repository can't name, so it was watched
  for with `GIT_TRACE`. Listing the files, looking for ignored folders and asking what changed started it four times
  each without its setting turned off, and not once with it.
- **Hooks named in the settings,** from 2.54 on: `core.hooksPath` leaves them on. 2.56.1 runs one when it writes the
  index, and none of geex's calls does: the index is the same after each, which a test holds.
- **Each guard taken out, one at a time:** what it is there for ran. A test fails for each but
  `remote.geex.mirror`, which takes a git before 2.29 to miss. The second session did the same, 109 times over
  everything new, and what no test of ours noticed then has one now: a submodule's filter in the payload, where git
  complains, a filtered link, how long the marker rests, and a folder beside that claims the repository.
- **The folder a repository names** (BUG-78), in a private tmux, with `core.worktree` set to the folder above and to
  one beside: 0.10.0 lists that folder, and `!pwd` says it; this checkout stays in the one opened. The same without
  the setting. In 50 kinds of folders, which the second session thought of, the root, the files and a search are
  0.10.0's: submodules, linked and moved work trees, bare repositories with work trees in them and beside them,
  separate git folders, links, dotfiles kept in three ways, a `.git` that is broken or empty, git's own folder.
  What differs is the folders whose repository names another, and a search, which failed where `.git` is broken,
  and in a bare repository's folder left out the work trees in it. With this as git's editor, a commit in a
  submodule has the submodule's root, as before.
- **An index made by hand** (BUG-84), with `../xx/secret.txt` and `.git/config` among its names, in a private tmux:
  0.10.0's tree has both, this checkout's neither. A repository whose `.git` is a file with Windows' line end is
  taken in both; the first fix for BUG-78 had turned that one away.
- **By the second session,** who was asked to get past it, and six times did. The first fix told git that no
  protocol is allowed: on a git from before May 2024 an alias, a password helper and a hook still ran, and a
  repository could answer geex's own question. Then the setting that stops a fetch before 2.29 left `git status`
  without an answer in a clone whose `HEAD` was detached at its upstream. Then the two settings only Microsoft's
  git has; looking into that one showed that the payload asked git's version with hooks still on, which that git
  runs one for. Then that git's hook after a command, which runs when a bad setting has ended the command early.
  Then the folder for the project (BUG-78), and last the names in an index made by hand (BUG-84).
- **Past what is there now nothing ran,** in what it tried last: 3,198 settings, every documented one up to 2.56.1,
  one at a time in geex's eight calls, on four gits; the same in repositories where git does fetch, 31,980 calls on
  four gits; 48,000 rounds of about 190 settings at once, on six gits; 1,400 rounds of the payload; and 41
  repositories made for it, on 13 gits.
- **The whole suite on this step by itself:** 2253 tests + 110 properties + 270 doctests, 0 failures, twice, the
  second with `--warnings-as-errors`.
- **The tests that run git,** 336 of them on all the steps together, pass with 2.34.1, 2.39.3, the older 2.43.0,
  2.44.0, 2.45.0, 2.56.1 and Microsoft's 2.56.1 first on the PATH too. With 2.20.5, 2.25.1, 2.28.0 and 2.30.2 some 50
  fail: the colours and the payload's credit need 2.31, and the tests use commands that the oldest don't know. With
  the tests changed to allow for that, the ones of the project's folder (BUG-78) pass on all four. One thing is
  the git's: up to 2.28 a search of tracked files fails in a partial clone that lacks what git would fetch.
- **Not checked:** a git before 2.31 on the payload's side beyond that it stays away; Windows' and Apple's builds
  of git.

### 2026-12-13 — The tree during a merge conflict (BUG-73)

- **The released 0.10.0,** in a private tmux: started while `README.md` has a conflict, the tree says "no files",
  and "the file tree couldn't be read" below; already open, it says so as the merge stops.
- **This checkout:** every file is there both times, and the files with a conflict are yellow.
- **Other ways to one,** each with the tree as git says it is: a rebase, a cherry-pick and a `stash pop` that
  stopped, a file added on both sides, one deleted on one, a file that is a folder on the other, and links to a
  file and to a folder. No state of a repository tried besides left anything out but a submodule (BUG-74): one
  without a commit, a sparse checkout, a file only announced (`add -N`) or told to be left alone.
- `mix test` on this step by itself: 2254 tests + 110 properties + 270 doctests, 0 failures, twice, the second with
  `--warnings-as-errors`.

### 2026-12-13 — What git says in the tree (BUG-71, ADR-0060)

- **Live,** this checkout in a private tmux on a scratch project, a linked work tree and a folder without git. Five
  git commands at the start and none in six idle seconds. The colours followed a write from outside and its
  undoing, `git add`, a commit, a checkout, a branch switch, a deletion, and a save in geex and its undoing. With a
  split index: one question at the start, none in eight idle seconds. In a clone whose `HEAD` was detached at its
  upstream a change shows.
- **Live, when git can't say:** with `HEAD`'s commit made unreadable the names kept their colours, a notice came once,
  the log has the reason once, and the next write after it was readable again brought the colours up to date. A
  repository that git calls someone else's (`GIT_TEST_ASSUME_DIFFERENT_OWNER`) starts with that notice. Outside a
  repository a program that wrote for six seconds had geex start no git at all.
- **What it costs:** with 50,000 files in 2,000 folders a question takes 39 ms (35 to 45), with 1,000 filtered files
  that git reads again 53. 50,000 changed files take 165 ms to ask about and 52 to take in, off the loop, and 2 ms
  on it. 4,000 files with new dates take 28 ms at each question until a `git status` of yours has looked, and 12
  after. In this repository it is 9 ms.
- **Filtered files:** after a fresh clone, 20 of 20 showed as changed until size decided, and none since.
- **The colours against each catalog theme's tree:** the pair for a theme that names none has a contrast of 4.3 or
  more on all 15. The themes' own are what they draw code in, so a light one's yellow is as faint here as there:
  2.1 in Rosé Pine Dawn, 2.3 in Catppuccin Latte.
- **By the second session,** against git's own word: 2,150 random steps, and 3,720 bursts of a few at once, in a
  plain, a linked, a sparse and a submodule work tree, with 176,441 rows compared with an answer worked out
  separately. Every row's colour was right. One burst left the tree without what was new in a folder that had
  gone and come back, which is older than the colours (BUG-75). It also found a link with a filter's name whose
  target changed to one as long, which had no colour, and has.
- **Against the plans and the architecture,** after it was built: read beside the decisions and geex#5, where it
  had been sketched, by this session and, without its conclusions, by a third (ADR-0060, "What was planned, and what
  this is"). Nothing had to move. What was missing has a test each now: a git that failed looked like one that says
  nothing changed; what reconcile saw or an agent's hook told didn't ask again, which in a tree too big to watch is
  the only news there is; git was started outside a repository; and the test that keeps the user's files off
  OTP's file server didn't read `Geex.Git`. The third session then tried the fixes live, in a project of 4,304
  folders: an outside write to the open file and an agent's to one that isn't open each show after 0.1 s. Outside a
  repository, 20 seconds of writing had started git 40 times, and now not once. And with `HEAD`'s commit unreadable
  the notice came once over four writes.
- `mix compile --warnings-as-errors --force` clean, and under `MIX_ENV=test`. `mix test` on this step by itself:
  2280 tests + 111 properties + 272 doctests, 0 failures, twice, the second with `--warnings-as-errors`. Of two runs
  more, one had a failure, on a race in a test that 0.10.0 has: it looks whether a watch is alive, and then
  stops it, and one whose `inotifywait` was KILLed may end in between. The next entry's watch doesn't end.
- **Not checked:** macOS, where BUG-71 was found by reading; Git LFS itself, for which the tests have a filter of
  their own; a project on a network disk.

### 2026-12-13 — A folder that goes and comes back, and geex's own (BUG-75, BUG-76, BUG-77, BUG-80 to BUG-83, ADR-0034, ADR-0035)

- **How it was tried live:** a release of this code, built and started as an installed one is, beside the released
  0.10.0, each in a private tmux. Where it says "both", they do the same.
- **A file open, its folder taken away and put back, and then an edit from outside:** by a checkout of a branch
  without it and back, the same with four seconds between, a stash and its pop, the folder moved away and checked
  out again, the one above it too, and a checkout while a shell sat in it. 0.10.0 notices the edit in none of the
  six, this code in all; with nothing done before it, both do.
- **The tree,** ten ways: a folder deleted and made again, moved and moved back, another put in its place, a stash,
  a checkout, a repository made anew, a new folder where there were only folders. What was made there next was
  missed in five by 0.10.0, and in none now.
- **The project's own folder away for a moment** (BUG-82): moved away for two seconds, deleted and cloned again two
  seconds later, and at once. The tree says "no files" meanwhile and is right again by itself, with the same folder
  open, and new files and an edit from outside are seen. After the clone two seconds later 0.10.0's tree stays empty,
  and after both clones it doesn't notice the edit.
- **geex started in a subfolder, and a branch checked out that doesn't have it** (BUG-80): an edit from outside is
  seen, a save merges with it and marks where the two differ, `!pwd` runs, and the terminal is as it was after
  quitting. 0.10.0 says "the save failed
  (see the log)", the command doesn't run, and the tree can't be read.
- **What changes git's list alone** (BUG-83): `git add -f` of an ignored file, `git rm --cached`, a folder added to
  `.gitignore` in place. The tree follows each; 0.10.0's follows none.
- **33 situations of one change each,** which the second session wrote: 30 are right, and 4 with 0.10.0. The three
  are a folder with a line break in its name, one with `\x01` in it, and one that git can't read either.
- **300 bursts of random changes,** up to twelve at once, with files open, half of them with an `inotifywait` that
  starts slowly: after each the tree is what git lists, and an edit of each open file is noticed. The first run of
  them found the tree stale after a folder was shut with `chmod`, as 0.10.0's is, and has it read now.
- **Checkouts back and forth without a pause,** 1, 10 and 200 times, three tries each, with a quick and a slow
  `inotifywait`: the tree and the open file are followed after all. 0.10.0's open file after none.
- **What inotify tells** was tried before it was relied on. `DELETE_SELF` doesn't come while a process is in the
  folder, and nothing comes for the folders in one that is moved. `inotifywait` said "Watches established" after
  2.4 ms for one folder, 25 for 4,000, and 204 (384 at worst) for one beside 24 busy loops on 8 cores. Stopped while
  9,000 files were made, it lost what came after 16,384 events, without a word.
- **A name with a line break in it** (BUG-77), an empty one, and lines that only look like an event: the watch goes
  on.
- **What it costs:** at the start geex asks git 12 times, where it was 5 with the colours alone, since the tree is
  read once more when its watch is in place; then not at all while nothing changes. A look at a folder takes 2 µs.
  With files open in 20 folders, ten seconds of a log written in the project's root as fast as it goes take the VM
  30 ms of CPU, 80 at a hundred lines a second, and 150 when nothing is written; with 0.10.0 they are 20, 30 and
  40. A read of the tree takes 16 ms in this repository and 130 with 50,000 files. A thousand folders that come at
  once are 9 questions to git about what it ignores, where there were 1,000.
- **Faults of the first fixes,** found before any of this was committed, by this session and the second: a tree of
  more than 4,096 folders was read without end; a bare repository's folder was taken for a work tree; the folders
  above an open file's were watched too, and a log written there kept nearly two cores busy; and a folder that was
  made and then replaced by a link to a big one had only the top of the tree followed. Each has a test.
- **Each piece taken out, one at a time,** 64 of them: a test fails for each. Ten had none before that.
- **By the second session,** on the code as it was then, in its last round: 470 more bursts, in which it also
  killed the watches' own processes and the one that looks, 324 on single watches, and 120 across a lowered limit of
  folders, with none bad; the editor in 28 situations, quiet afterwards in each; and no process left after a quit,
  a SIGTERM, a closed window or a `kill -9`, 30 of those in the middle of checkouts. It found one fault: the ends
  of a watch were counted as in a row though it had been in place in between, so after some checkouts in a row it
  took up to 5 s to be there again. It is 0.8 s at most now. Two costs that it measured are down too:
- **200 folders open where the system allows 128 watches:** the 73 that have none were tried 584 times in 40 s, and
  now 146 times, and less often after that; all of it took 65 ms of CPU a second, and now 19.
- **git at work in a repository of 100,000 files,** while one types in the editor: a loop of commits had the tree
  read for each, for which the VM took 2.3 cores, and now it takes 0.35; 0.10.0, which doesn't follow the index,
  takes 0.17. A loop of `touch` and `git status`: 2.3, 0.3 and 0.14. A key took 4 to 5 ms with all three.
- `mix compile --warnings-as-errors --force` clean, and under `MIX_ENV=test`. `mix test`: 2315 tests + 112
  properties + 274 doctests, 0 failures, twice, the second with `--warnings-as-errors`.
- **Not checked:** macOS, where the library's own worker is kept up in the same way (on Linux it was tried, with the
  library's worker for Linux); a project on a network or a Windows disk, though a hanging disk was made up by the
  second session; `inotifywait` 4.26, which is written anew in Rust.

### 2026-12-13 — Every theme's tree and bottom panes a little darker than its files, in its own colours (ADR-0023, ADR-0060 §6)

- **All 15 themes of the catalog, in the real program:** this checkout in a private tmux on a scratch project, with the
  tree's keys on a folder and the edits pane open, then the command palette over them. In each the tree and the bottom
  are one shade and the file another, the picked row and the tab of a pane without focus are plain to see, and changed
  files, new ones and folders have the theme's colours. In three of them, a light one among them, a command's output,
  the file finder and the settings too.
- **With the theme files of 0.10.0,** which name none of the new colours, six of them: the same look. What differs is
  Birds of Paradise's picked row, a greyer brown, and three of git's names: Dracula's changed files are in its orange,
  Gruvbox Dark's new ones in its aqua, and Rosé Pine Dawn's changed ones in the yellow for themes without one, since its
  own can't be read there.
- **The terminal's own theme** in a near black terminal, in a light one, and in one that doesn't say what it is: the
  tree is a little lighter than the files, a little darker, and the same.
- **Figures,** from geex's own values for the 15 themes: by CIEDE2000 the tree is 2.1 to 3.5 from the files, and a picked
  row 3.4 or more from either. In the dark themes every name in the tree has more contrast than before, in the light
  ones a little less. The weakest is the yellow of a changed file: 1.8 to 1 in Rosé Pine Dawn and 2.1 in Catppuccin
  Latte. Those are the themes' own, which have 2.1 and 2.3 on their page.
- **Beside the themes' own projects,** whose files for VS Code and Zed were downloaded for it: seven have a side bar
  darker than their files in VS Code, and the rule is within 1.3 of each. For git's names Catppuccin and Nord have the
  very pair that the catalog's files name. Rosé Pine has the same green, and a rose for changed files where ours is
  its gold, the yellow that was asked for.
- **Each piece taken out, one at a time,** 41 of them: a test fails for each. Five had none before that.
- **Faults of the first tries:** 15% of the text's colour under every picked row made the dark themes' grey. Told from
  the tree's background alone, One Dark's couldn't be told on the files', where the tabs and the settings are. The law
  for it was written for any two colours, and the property found it false for two strong ones as bright as each other.
- **The purity test** noticed that a new editor's state now reaches `:math.pow`, by way of the contrast. Erlang's `:math`
  only works out values, and is on the test's list of such modules now.
- `mix compile --warnings-as-errors --force` clean, and under `MIX_ENV=test`. `mix test`: 2316 tests + 114
  properties + 280 doctests, 0 failures, twice, the second with `--warnings-as-errors`.
- **Not checked:** the maintainer's own terminal (Windows Terminal), where the look is for them to judge; macOS's; and a
  theme from elsewhere, beyond what the tests make up.

### 2026-12-14 — 0.11.0, naming `catalog-v5` (ADR-0041)

At the maintainer's word: `@version` 0.11.0 and `catalog_release` `catalog-v5`, on the eight commits since 0.10.0,
with tree_sitter_wasm at the pinned `05e9d4e`, whose NOTICE is all that changed in it. What changed in geex is in
the changelog.

- **catalog-v5,** `mix geex.catalog` with the bump: 17 grammars and 15 themes, the full set (32 assets). Beside
  catalog-v4 every grammar is the same, byte for byte. Every theme has the two colours for what git says, Birds of
  Paradise its picked row, its tree and its links besides, and no colour that was there is another.
  `test/fixtures/catalog/` has its package.
- **The project's folder,** which the last session is found by, as 0.10.0 works it out and as this one does: the same
  for 30 folders, in repositories, work trees, submodules and bare repositories, by links and outside git.
- `mix compile --warnings-as-errors --force` clean, and under `MIX_ENV=test`. `mix test`: 2316 tests + 114
  properties + 280 doctests, 0 failures, twice, the second with `--warnings-as-errors`.
- **Not yet:** the release workflow on all four targets, catalog-v5 published, which its smoke installs `json` from,
  the `v0.11.0` tag with its release run, and the smoke from the public URL.

### 2026-12-14 — 0.11.0 published, smoke green (ADR-0041)

- **catalog-v5** published first, since the smoke installs `json` from it: the 32 packages of `_build/catalog/dist`,
  checked against the committed `catalog.json`, as a pre-release, not latest, on `489915d`. All 32, downloaded from
  their public addresses, have the sha256 that geex pins.
- **Before the tag:** CI on `489915d` green (49222919207), and the release workflow dry on the same commit, all four
  targets (49222966003). Their runtimes were built anew, so the licences were gathered on both Macs and on arm64 for
  the first time: each package has them, and none a Windows program. On this machine a build of that commit, with the
  release's own runtime, passed `rel/smoke.sh`. Every property 10,000 times: 114 of them, 0 failures (seed 664471).
- **v0.11.0** tagged ("geex 0.11.0") on `489915d` and pushed: release run 49224004129 green in six minutes, with four
  builds, the publish, and six post-release smokes from the public URL. Latest is v0.11.0: four tarballs, install.sh,
  SHA256SUMS.
- **From the public 0.10.0 with a plain `geex self update`,** over a session with a theme, two panes, unsaved words and an
  edits list: the same first screen, but for the dot before an open file's name, with the new colours on the theme
  file it had. `geex install birds-of-paradise` then brings the new one. The build above went back with
  `geex self rollback` too, where 0.10.0 showed what it had, with the new theme file in place, and forward again. No
  warning in the log, either way.
- **On a copy of the maintainer's own state,** three kept sessions, in 0.10.0 and in that build: every tab back, and no
  warning.
- **BUG-69 and BUG-78 on the public programs.** In a folder whose git settings name a program, 0.10.0 runs it when a
  file is opened; in one that says its files are in another folder, its tree shows that one and `!pwd` says it ran
  there. 0.11.0 does neither.
- **Its code:** all 152 of geex's and the library's modules are the same as in the build checked before the tag.

**Not checked:** the macOS and arm64 builds beyond CI's smokes. Not installed on the maintainer's machine: that is
theirs to do.

### 2026-12-14 — tree_sitter_wasm: v0.1.2 tagged, and its tests run on GitHub (ADR-0041)

At the maintainer's word, this day. Nothing in geex's code changed.

- **The tag:** `v0.1.2` ("tree_sitter_wasm 0.1.2") on `05e9d4e`, the commit geex 0.11.0 is built with, pushed. A fresh
  clone of that commit, built cold here: 52 tests, 0 failures, twice. A new project that depends on it by
  `tag: "v0.1.2"` got that commit, compiled it and gave the README's first answer.
- **The library's `ci.yml`** (its `a3b8bad`), run 49344205268 on its master: 52 tests, 0 failures, on each of Linux x64, Linux
  arm64, an Apple silicon Mac and an Intel one. A cold build took 1.5 to 11.5 minutes, the Intel Mac the longest, one from
  the cache 8 s to a minute, and the tests 12 to 48 s.
- **It was tried on a branch first,** where GitHub twice had no Apple silicon Mac to give within 15 minutes and ended that job as
  "cancelled", so the run was red with no test failed. Such a job can be run again by itself
  (`gh run rerun --job ID`). Of geex's 54 earlier jobs on those Macs, 47 waited 10 s or less, and the longest 10 minutes.
- **geex:** `mix.exs` names the version in a comment above the pin, and CI's pattern still finds the pin.
  `mix compile --warnings-as-errors` clean. `mix test`: 2316 tests + 114 properties + 280 doctests, 0 failures, twice,
  both with `--warnings-as-errors`.

**Not checked:** the library on an Erlang or Elixir older than geex's. Its `mix.exs` allows Elixir 1.17, and nothing tests that.

### 2026-12-14 — A previewed theme says so, and `geex self update --force` (ADR-0040 §7, ADR-0041 §4)

Two reports by the maintainer, on 0.11.0.

- **Themes said "✓ in use" of a theme only moved onto.** The view knew just the theme on screen. It is told the one
  chosen as well now. In tmux, with scratch settings: moving onto Birds of Paradise it said "previewing" and the
  terminal theme kept its mark; Enter (which updated it first) moved the mark; moving up again previewed the terminal
  theme; after Esc and `Alt+Y` the mark was where Enter had put it. No error in the log.
- **`geex self update --force` printed the usage,** though the message before it offered `--force`. On a scratch install of
  the public 0.11.0 with this launcher in it: a plain update left the version there alone; `--force`, alone and with
  `--version 0.11.0`, downloaded it and put it in again; `--frob` is still the usage and exit 2.
- `mix compile --warnings-as-errors --force` clean. `mix test --warnings-as-errors`: 2317 tests + 114 properties +
  280 doctests, 0 failures, twice.

**Not checked:** the launcher on macOS, whose `sh` is another; CI's smoke runs it there, but not `--force`.

### 2026-12-16 — Ruby, and a grammar's locals (ADR-0061)

The maintainer's pick, relayed by the mod: Ruby's locals were all drawn as method calls (`#is-not? local` was never
honoured). Built by ruby-syntax-builder; the library's rev 1 (`7f39e78`) was VERIFIED by ruby-syntax-verifier and pushed,
untagged.

- **The library against upstream** (ruby-syntax-verifier, rev 1): `locals/2` and `spans/3` against tree-sitter-highlight
  0.26.9's own decisions over 1,758 real files (Ruby, JS, TS, `.d.ts`, TSX; 1.06 M highlighted nodes, 121,419 locals):
  0 differences; the same with no `locals.scm` shows every local as one. Spans asked in 3,000-byte pieces equal the whole
  text's. 2,084 random edits over 88 files, each reparsed from the tree before and compared with a fresh parse: 21 differ,
  all in 2 files, and all also without locals, on 0.1.2, and in native tree-sitter: its own error recovery after an
  unterminated `"`.
- **geex's additions (§7) beside upstream:** a sample with each addition, through upstream's crate given the package's
  locals, then geex's additions before them, and through geex: every word the additions change (23 in Ruby; 12 in
  JavaScript on each of javascript, typescript and tsx) changes the same way in both, and nothing else differs but §6's.
  Each addition fails its test when the additions are taken out, and the arrow's own scope fails its test when that
  alone is.
- **Real files, which bytes locals change** (upstream: the package's locals and geex's against none; geex: with
  against without): csv.rb, rdoc's markdown.rb, fileutils.rb, optparse.rb, net/http.rb, ipaddr.rb, lodash.js,
  argparse.js — the same bytes the same way in both, 54,994 in Ruby and 24,374 in JavaScript. openai's client.ts,
  ajv's core.ts, KaTeX's Parser.ts and buildCommon.ts: the same, plus 659, 1,237, 511 and 786 bytes geex alone changes,
  all §6's: a parameter's uses `variable.parameter` (8 of them over `constructor`), where upstream keeps `variable`.
- **Cost** (reparse after one typed character → with locals, real files cut to size): Ruby 2.0 → 54.9 ms at 1 MB,
  6.4 → 96.9 ms at 2 MB, 10.7 → 143 ms at 3 MB; JavaScript 3.0 → 28.2, 2.6 → 68.0 ms at 1 and 2 MB. geex's additions
  add 21.8 → 24.3 ms to the 400 KB markdown.rb's locals, nothing measurable to JavaScript's. Above 2 MB read a text is
  parsed without locals (§3's cap, the mod's word after the verifier's 11.7 and 18 MB numbers).
- **A frame** on a 647 KB, 36,000-line Ruby file with 48,000 locals (`frame_cost_test.exs`): the loop 0.33 M
  reductions, the highlighter 9,000, 24 definitions looked up for the screen and none on a repaint.
- **Catalog:** `mix geex.catalog` from nothing, twice: 18 grammars, 15 themes, exit 0, `catalog.json` the same bytes;
  only ruby (new), javascript, typescript and tsx change. Not published.
- **Dogfood,** tmux on a private socket, scratch XDG data/state/config/runtime dirs with the fixtures and Birds of
  Paradise: in a Ruby method `sum`, `cart`, `tax`, `i` and `name =` in the variable colour, `each`, `price`, `user`,
  `.name` and an undefined `rate` in the method colour; typing `rate = 2` above turned the use of `rate` to the variable
  colour, and `Alt+Z` back. In TypeScript a parameter named `console` and its use in the variable colour (this theme
  draws `variable.builtin` the same). No warning or error in the log.
- `mix compile --warnings-as-errors` clean. `mix test --warnings-as-errors`: 2340 tests + 115 properties + 281 doctests,
  0 failures, twice. The library: 73 tests, twice, and with `--warnings-as-errors`; cargo fmt and clippy clean.

**Not checked:** the geex rev and the library's rev 2 by the verifier, at this writing; a `catalog-v6` package installed
from a published release (not published); the grammars on macOS; the cap's edge in a running editor (a test has it).

### 2026-12-16 — Locals: the verifier's run, a class's body as its scope, and the walk's order (ADR-0061)

- **Verified by ruby-syntax-verifier** (library `6a7683a`, geex `e113fde`, both pushed): upstream 0.26.9's own walk and
  emission given geex's exact locals (its additions, then the v6 package's), against geex through `Syntax`, over 1,758
  files (1.06 M highlighted nodes, 143,541 locals): 0 differences in walk, spans, or upstream's quirks. 1,963 random
  edits with geex's full locals: 0 mismatches against a fresh parse. Old packages render byte-identical ANSI to 0.1.2.
  The 2 MB cap at its edge through `Syntax` and live in the TUI. A 970 KB Ruby file in the TUI: `foo = 1` typed at line
  1 recoloured line 39,994, the screen equal to a fresh open, and undo to the first.
- **Its F1, at the mod's word:** a whole `class` or `class << x` as the scope put `class Foo < x`'s and `class << x`'s
  `x` inside it, a method where Ruby reads the local. Now their body is the scope: in upstream's walk that changes the
  verifier's 10 corpus nodes and nothing else, and upstream's crate agrees with geex on a sample of the three shapes.
  `def x.m`'s `x` stays a method, left out (ADR-0061 §7). The new test fails on the old patterns.
- **Its F2,** in that first fix: a class body beginning with `def self.x` had geex open the method's scope first and the
  body's inside it (pattern order), where upstream's cursor opens the body first, so a method's parameters reached
  class-level blocks (`configure { options }`; 35 classes in 28 of its 598 Ruby files). The two body patterns now
  come first of the additions; its test, from the verifier, fails without that. ADR-0061 §7 now has the rule: a change
  to the additions passes the library beside upstream's crate on their exact text (upstream's alone passed F1).
- **Its N4, D1 and D2:** the walk takes captures by start, then pattern, which tree-sitter's cursor only approximates;
  the library's comment and README, and ADR §3, say where the two can differ, in the verifier's wording. Following the
  cursor's exact order is under ADR-0061's *Left*.
- `mix compile --warnings-as-errors` clean. `mix test --warnings-as-errors`: 2343 tests + 115 properties + 281 doctests,
  0 failures, twice. The library: 73 tests.

**Not checked:** this rev by the verifier, at this writing.

### 2026-12-16 — Locals, round 3 verified and pushed (ADR-0061)

- **ruby-syntax-verifier, on library `b9c1567` and geex `ac91aaf`:** upstream 0.26.9 given the exact text geex loads
  (the additions, then v6's locals) against geex through `Syntax`: 0 differences on 1,758 files (1,061,371 highlighted
  nodes, 143,551 locals each side); the packages' locals alone: 0 (121,419). `class << x` changes exactly the 10 nodes
  against e113fde's additions. The F2 test fails, alone, with the bodies moved back. In the TUI the block's `options` in
  its leak.rb is the method colour, as `configure`. Its recount from the parse tree: 35 class bodies begin with a
  `singleton_method`, in 28 of 598 files. Suite twice plus `--warnings-as-errors`: 2343 tests + 115 properties + 281
  doctests. Pushed: the library's master to `b9c1567`, geex's main to `ac91aaf`.
- **Its N6:** ADR-0061 §7's rule now covers a change to a package's `locals.scm` as well as to the additions.

**Not checked:** the library's tag and `catalog-v6` (the maintainer's word); CI on the pushed commits, at this writing.

### 2026-12-16 — tree-sitter-typescript's misreads, worked around (ADR-0056's 2026-12-16 amendment)

The maintainer's choice, relayed by the mod: work around tree-sitter-typescript v0.23.2's misreads in geex's query.

- **Three workarounds**, each marked `WORKAROUND tree-sitter-typescript:` with its plain rule: `let as = 1, …` (the
  type after `as`/`satisfies` the first thing after it, comments aside, and the last), a method named `abstract` (only a
  signature with a name), `export import X = require(…)` (the stray `("x");` marked with it). Left open: `public
  abstract override w?: number;`, whose misread tree changes with what follows. A capture named `_…` is no colour now.
- **Tests:** one per workaround, with the valid forms that must stay marked (comments between `as` and its type, a
  nested `as`, an abstract class's methods, one in a class lost to a later error, a plain alias followed by a call).
  Six mutants (each plain rule, the anchor without comments for `as` and `satisfies`, a class-body anchor, no
  `require` pattern): all killed.
- **Corpus:** all 22,436 distinct `.ts`/`.tsx` files on this machine outside `.d.ts` (1,825 TSX), the catalog-v6
  typescript and tsx grammars, the old query against the new: 6 files differ, every one already read with an error,
  five for the better and one a wash (listed in ADR-0056's amendment). A first try anchored to the class body lost real abstract methods
  in 5 files whose class body the grammar loses to an error (puppeteer's `Frame.ts`, after `for await (using …)`); its
  shrunk form is a test.
- **ruby-syntax-verifier's round 4**, fixed before the push: F-TS1, the `require` pattern marked a valid statement after
  `export import X = require;` (a namespace named `require`), now only after a MISSING `;`; D-TS1, the open case's marks
  depend on what follows it (both kinds pinned); D-TS2, the corpus list (one `let as`, and
  `Atom.ts` a wash).
- **Live** (tmux, `-e`, Birds of Paradise, the installed typescript grammar): `let as = 1, b = 2;` and `class K {
  abstract() {} }` on the pane's own background; `export import X = require("x");` on the TypeScript one to its `;`;
  `as number` and an abstract class's `abstract m(): void` still on it.
- `mix compile --warnings-as-errors` clean. `mix test --warnings-as-errors`: 2348 tests + 115 properties + 281 doctests, 0 failures, twice.

**Not checked:** `.d.ts` files (the query marks them whole as declarations either way); tsx beyond the corpus and the
catalog's load check (no tsx fixture in the tests).

### 2026-12-16 — tree_sitter_wasm's deadline tests count work, not time (the library's `453d7f6`)

The library's CI failed on macos-15 at `b9c1567` in "the limit holds where every look at the clock would fall on a
match": its two deadline tests compared `:timer.tc` times (a 1 ms call against a whole one, 10 ms against 29 there),
with the code that had passed at `6a7683a`. Not re-run (ADR-0057). The mod's go: the tests compare `query_work/1` now,
how often a query over the tree asked whether to go on, the same for a whole run every time (21,001 and 321,034 for
the first test's two trees; 64,802 for four of the second's five, 61,802 for the one with a `null,` before), at most
6.7% of it by 1 ms here. A cursor callback, or a loop over matches, that ignored the deadline fails its test (two mutants). The
library's tests read no clock. geex pins `453d7f6`; nothing in geex calls `query_work/1`.

- Library: 73 tests green twice, and with `--warnings-as-errors`; cargo fmt and clippy `-D warnings` clean.
- geex: `mix compile --warnings-as-errors` clean; `mix test --warnings-as-errors` green twice (counts as in the entry above).

**Library CI:** green on the four systems at `453d7f6` once pushed (run 49980491566, 73 tests on each).

### 2026-12-16 — Release 0.12.0 prepared (ADR-0041)

The maintainer's word: tag `tree_sitter_wasm` `v0.1.3`, publish `catalog-v6`, release geex 0.12.0. `@version`
0.12.0; the CHANGELOG's Unreleased named `0.12.0 — 2026-12-16`; the roadmap's latest release and item 12.10.
`catalog_release` was already `catalog-v6`, and geex pins the library's `453d7f6`, whose version is 0.1.3.

- `catalog-v6` rebuilt from nothing by the verifier, in its own clone of `8718bf2` + `453d7f6`: all 33 assets
  byte-identical to the ones built here, `catalog.json` identical to the committed one. Against `catalog-v5`, 29 assets
  are the same bytes (14 grammars, 15 themes); javascript, typescript and tsx are v5's package plus a `locals.scm`,
  their other files byte-identical; ruby is new.
- `mix compile --warnings-as-errors` clean; `mix test --warnings-as-errors` green twice: 2348 tests + 115 properties
  + 281 doctests, 0 failures.

`tree_sitter_wasm`'s `v0.1.3` is tagged on `453d7f6` and pushed. **Not yet:** the release workflow's dry run,
`catalog-v6` published, geex's `v0.12.0` tag and its runs (next, in that order).

### 2026-12-17 — 0.12.0 published, smoke green (ADR-0041)

- `catalog-v6` published (pre-release, not latest) with the 33 assets built here and rebuilt identically by the
  verifier; the ruby and json packages downloaded back from it are byte-identical. `tree_sitter_wasm`'s `v0.1.3` tag
  is on `453d7f6`, the commit geex pins.
- The release workflow's dry run on `a9533eb` (49990322562) failed both Linux builds at "Check the launcher":
  shellcheck's SC1007 on `want= force=`, from `7ccdca1`'s `--force`, never released. `bbd7530` writes
  `want='' force=''`, verified by the second session under dash, bash, `bash --posix` and busybox sh; its dry run
  (49991452172) green on the four builds. ci.yml doesn't shellcheck the launcher, a template, so a push didn't
  catch it: next.
- `v0.12.0` tagged on `bbd7530`: release run 49992233756 green, the four builds, publish, and the six smokes from
  the public URL (ubuntu-22.04 and 24.04, x64 and arm, macos-15 and macos-15-intel). The release is the latest,
  with six assets.
- The maintainer's install: `geex self update` from 0.11.0 gave 0.12.0 (0.11.0 kept as previous, 0.10.0 removed);
  `geex install ruby`, `javascript` and `typescript` put the `catalog-v6` packages in, each with its `locals.scm`.
  `geex highlight` on a Ruby sample draws locals and parameters (`sum`, `i`, `discount`, `cart`) as variables, and
  `attr_reader`'s `items`, `.sum`, `.price` and `puts` as methods. Three geex 0.11.0 editors were running and
  were left alone: they show the new colours once restarted.

**Not checked:** the macOS packages beyond CI's smokes.

### 2026-12-17 — Three test bugs fixed (BUG-85, 86, 87), and CI shellchecks the launcher (ADR-0057, ADR-0041)

The mod's brief, from ruby-syntax-verifier's hunt for the one failure no test named among about 31 runs on 2026-12-16.

- **BUG-85** (`stop_watchdog_test.exs`): with the test process suspended for 60 ms just after the arm
  (`:erlang.suspend_process/1`), the old test failed 3 of 3 and the new one passed 3 of 3. Mutants, each killed: the
  limit not waited (`Process.sleep(0)`), the halt before the restore, nothing logged, a second arm replacing the
  first, a second arm running too.
- **BUG-86** (`shell_test.exs`): the TERM sent to the shell alone, not its group, passed both old tests and the new ones
  at first (the KILL after the grace ended the sleep, which held the output pipe open); with a grace longer than any
  wait, both new tests fail on it, beside BUG-27's.
- **BUG-87**: the four temporary folders named by `Geex.Fixtures.uniq/0`; a grep of `test/` finds no other shared path
  named by the count alone.
- **CI:** ci.yml's "Shell scripts" step renders `rel/launcher.sh.eex` with stand-in values and runs `shellcheck -s sh`
  and `dash -n` on it (not here: no shellcheck on this machine). On GitHub, `50edaa9` pushed as `ci/launcher-shellcheck`:
  ci 49994649926 green, the step and the suite (and the release dry run 49994649830 green on the four builds, publish
  skipped); the same plus `bbd7530`'s old line back, as `ci/launcher-shellcheck-old-line`: ci 49994646366 fails at
  "Shell scripts" with SC1007 on `want= force=`, as the release dry run 49994646371 does at "Check the launcher".
- `mix compile --warnings-as-errors` clean; `mix test --warnings-as-errors` green twice: 2348 tests + 115 properties +
  281 doctests, 0 failures.

**Not checked:** the suite under load (the verifier's); `shell_test.exs`'s other waits (a `refute_receive …, 300` in a
BUG-27 test, a `Process.sleep(20)` in the sink test) and `cli_test.exs`'s `refute_receive :geex_quit, 50`, left for
another brief.

### 2026-12-17 — The three waits left after BUG-85 to 87 (BUG-88, BUG-89, ADR-0057)

The mod's brief: an event where the code orders one, else the reason it can't be and the wait left.

- **`cli_test.exs`'s "other signals OTP's handler ignores are ignored":** `refute_receive :geex_quit, 50` is now
  `refute_received`. A quit is sent before `handle_event/2` returns (`Geex.stop/0` sends it), so nothing that would come
  is still to come. Mutant, killed: `:sigusr2` taken as a quit.
- **`shell_test.exs`'s "a flood the runner can't keep up with stays bounded":** its 100 × `Process.sleep(20)` samples
  are now `Geex.Wait.until/2` (every 5 ms) until the runner has sent the sink 40 batches (one each 50 ms flush), the
  peak kept, or at once when the bound is broken or the runner is gone (ruby-syntax-verifier's F2: waiting only for the
  batches, a runner with no drain and no overflow stop filled the machine's memory for up to 30 s). A runner that ended
  passes: on a loaded machine a correct one stops the command past its overflow cap (an assert of 40 batches failed
  so, beside 12 busy loops). Mutant, killed: no drain and no overflow stop ("chunks waiting, at most: 2591"). Not
  caught, as before (2fe8eed's tests too): no drain alone, which the overflow stop keeps bounded.
- **F2b, the tests that start `yes`:** each kills its runner on exit, and "past the cap the command is stopped…" and
  "`|`: stdout past the cap…" wait for their message with `await_unflooded/2`, which fails as soon as the runner holds
  more than 4,096 chunks or 64 MB. Whole-file runs under `MemoryMax=1500M`: no drain and no overflow stop, 7962d78's
  file passed 1.4 GB and was killed, this one fails two tests in 5 s at 342 MiB; the pipe's cap broken, it fails its
  test in 7 s at 353 MiB.
- **BUG-89** (found running the file beside 12 busy loops): "an unfinished line…" failed 3 of 15 runs; the command now
  waits for the test's cue, 0 of 8 under the same load. Its loop also ends once the test's folder is gone
  (ruby-syntax-verifier's F3): with the `half` assert made to fail, the cue's shell was left polling under init without
  that, and none is left with it.
- **The pipe test** asserts its runner's `DOWN :normal` before its `on_exit` kill can cut short the removal of its temp
  files (the verifier's N1), and `await_unflooded/2` shows what the runner said when the wait fails (N2): made to want
  `{:piped, 0, …}`, it fails with "it said: [{:piped, 143, :too_big, ""}]". It keeps only the last five (N3).
- **`shell_test.exs`'s BUG-27 test "its TERM waits for the group…":** its `refute_receive …, 300` is left. What it
  refutes is a KILL that a wrong stopper sends on a clock (the 50 ms grace, counted from the stop, or after a TERM
  tried once), and only time shows such a KILL absent: there is no event to wait for instead. Found reading it: BUG-88,
  the 200 TERM tries ran out ~2 s after the stop, so a test held off that long failed. Suspended 2.5 s after the stop,
  the old test failed 3 of 3 (`ended 137`), the new one (100,000 tries) passed 3 of 3. Mutant, still killed: a TERM
  tried once.
- `mix compile --warnings-as-errors` clean; `mix test --warnings-as-errors` green twice: 2348 tests + 115 properties + 281 doctests, 0 failures.

### 2026-12-17 — A regex is coloured as one, and Zed's names for an escape and `self` (BUG-90, ADR-0023)

The maintainer: "i think we missed syntax highlighting for regex in ruby".

- **Found:** with 0.12.0 and Birds of Paradise, `geex highlight` drew a Ruby regex in `string.special`'s blue
  (108,153,187, italic), as a constant, where the theme's regex colour is `#8856D2`. Every capture in the highlight
  queries of the catalog's 18 grammars resolved against the 15 themes: `string.special.regex` (Ruby) is named by none and fell to
  `string.special` in all 15; `escape` (Go, JSON, Python, Ruby, Rust) fell to nothing in Birds of Paradise and
  `variable.builtin` to `variable`, where the other 14 name both, equal to their `string.escape` and
  `variable.special`. JavaScript's and TypeScript's packages capture a regex as `string.special`, and its slashes as
  `operator`.
- **Theme test:** Birds of Paradise's colours for `string.special.regex`, `escape` and `variable.builtin` are its
  `string.regex`, `string.escape` and `variable.special`; a theme naming the grammar's own keeps it; one with neither
  goes by `string` and `variable`; one naming `string.special` and neither regex nor escape name draws a regex as
  `string.special` and gives an escape nothing, as before; the built-in theme styles all three. Without the change it
  fails: the regex is 108,153,187.
- **Additions test** (the TypeScript fixture): a regex's pattern, flags and both slashes are `string.special.regex`,
  a division stays `operator`. Without the addition for typescript it fails (`string.special`), and so does the
  doctest.
- **The catalog's packages:** catalog-v6's javascript, typescript and tsx pass `check_own_query!`; ruby has no
  additions.
- **Fallback:** a typescript package that rejects the additions keeps the TypeScript backgrounds (the same marks as
  the fixture's own), with a warning. Mutant, killed: falling straight to the package alone.
- **Real code:** 2,951 files from `~/node_modules` (1,451 JavaScript with a regex, 1,500 TypeScript), each byte's
  winning capture with and without the additions, the TypeScript query and the locals on both sides. Changed:
  JavaScript 224,288 bytes `string.special` → `string.special.regex` and 15,398 `operator` → it (in 1,379 files);
  TypeScript 14,732 and 718 (140 files). Nothing else.
- **`mix geex.highlight`**, Birds of Paradise: a Ruby regex `#8856D2`, its `\A`, `\w`, `\d`, `\s` `#BE73FD`, as
  `"tab\tend"`'s `\t` and Python's `"a\nb"`'s `\n`; Ruby's `self` and JavaScript's `this` `#C699BB`; JavaScript's
  and TypeScript's `/x+/g` `#8856D2`, slashes and flags included.
- **Live** (/dogfood handle 1: this checkout's TUI in a private tmux, scratch state): the Ruby sample's regexes and
  escapes as above; `xy` typed before line 1's regex, which stayed aligned, `xyEMAIL` now a variable; the JavaScript
  sample's `/x+/g` purple whole and `this` `#C699BB`. The log has no error.
- **ruby-syntax-verifier**, on the first commit (16dd536): NOT VERIFIED, with F1 to F3 and N1 to N3, all taken.
  F1: Zed's name was tried with its shorter ones before the grammar's, so a theme with `string.special` and no
  `string.regex` drew a regex as a plain string; now only Zed's name itself is tried first (the verifier's tested
  fix and pinning test). F2: an escape in Birds of Paradise wasn't plain text but its string's or regex's colour.
  F3: geex's own terminal theme changes too, escapes from green to cyan. N1: `variable.builtin` is also `super` and
  JavaScript's `console`, `window`, `document`, `module`, `arguments`. N2: the catalog has 18 grammars. N3: the
  fallback above. Its checks otherwise as claimed, in its own clone: Layers over 53 bytes in 8 languages and 4
  themes, only JavaScript's, TypeScript's and TSX's regex bytes changed; the Markdown preview and the TypeScript
  backgrounds untouched; the commit's mutants killed; the suite green once.
- `mix compile --warnings-as-errors --force` clean; `mix test --warnings-as-errors` green twice: 2351 tests + 115
  properties + 282 doctests, 0 failures.

**Not checked:** the 14 other themes on screen (by their keys only); a TSX file (its package by the load check
only); a user's own theme (by the tests' only); the installed program (nothing deployed).

### 2026-12-17 — Release 0.12.1 prepared (ADR-0041)

The maintainer's word: "commit push and cut a new release", once ruby-syntax-verifier had verified BUG-90's fix
(414e466, VERIFIED in its third round, pushed). `@version` 0.12.1; the CHANGELOG's Unreleased named
`0.12.1 — 2026-12-17`; the roadmap's latest release. Nothing else changes: `catalog_release` stays `catalog-v6`,
whose packages BUG-90's fix leaves as they are, and geex still pins the library's `453d7f6` (0.1.3), so neither gets
a release of its own.

- `mix compile --warnings-as-errors` clean; `mix test --warnings-as-errors` green twice: 2351 tests + 115 properties +
  282 doctests, 0 failures.

**Not yet:** the release workflow's dry run, geex's `v0.12.1` tag and its runs (next, in that order).

### 2026-12-17 — 0.12.1 published, smoke green (ADR-0041)

- The release workflow's dry run on `0553bf7` (50195005334): the four builds green. ci.yml green on `414e466`
  (50194467942) and `0553bf7` (50195006632).
- `v0.12.1` tagged on `0553bf7`: release run 50195544339, three attempts, none for geex's code. The first had the
  three other builds green and darwin-arm64 cancelled: "The job was not acquired by Runner of type hosted even after
  multiple attempts", GitHub's macOS arm64 capacity. Re-run, it built, and publish failed: `gh release create` got
  "HTTP 408: Upload body timed out due to inactivity" uploading `geex-0.12.1-darwin-x64.tar.gz`, and left no draft
  (the API lists none). Re-run once more: publish green, and the six smokes from the public URL (ubuntu-22.04 and
  24.04, x64 and arm, macos-15 and macos-15-intel). The release is the latest, with six assets; the public
  `releases/latest/download/SHA256SUMS` names the four 0.12.1 packages.
- `catalog-v6` and `tree_sitter_wasm` unchanged: no release of either.

**Not checked:** the macOS packages beyond CI's smokes; the maintainer's install, still 0.12.0 (theirs to update).

### 2026-12-29 — Ruby's methods that read as keywords, VS Code's list (BUG-91, ADR-0023)

The maintainer asked why `new` in `Hash.new` has the class's colour, and chose VS Code's whole list of three offered.

- **Against VS Code's own tokenizer** (vscode-textmate and its Ruby grammar), over 2,500 Ruby files (10.2 MB, the gems
  and standard library of a local Ruby 4.0.3): of 24,775 places a listed word stands (`load` counted too, which is on
  neither side), the two agree on 24,654. Of the 121 others, 99 are locals and parameters (`|attr|`), which geex knows
  and VS Code doesn't; 13 are strings, a heredoc's text and regexes one side reads otherwise; 5 are a local named
  `public`, a keyword by the package's own pattern; 4 are `require` as a name in `alias` or a local.
- **Before and after,** every byte of those files: 102,531 bytes `function.method` to `keyword.other.special-method`,
  10,969 `function.method.builtin` (`require`) to the same, and 17,632 `function.method` to
  `function.method.definition`, the same colour in all 15 themes. Nothing else changed.
- **Themes:** in all 15, `keyword.other.special-method` is the `keyword` colour, and that isn't the method's.
- **catalog-v6's Ruby package** passes `mix geex.catalog`'s check of geex's own query.
- **Mutants,** each killed: the local check, `require`'s no-receiver, the three patterns for a `def`'s name, and a word
  off the list. One more survived, a pattern for a call's method by itself: it can't matter, as a local takes its
  definition's colour whatever else matches (ADR-0061 §3), so it was removed; the 2,500 files came out byte-identical.
- **Live** (/dogfood handle 1: this checkout's TUI in a private tmux, scratch state, Birds of Paradise): `new` in
  `Struct.new` and `Hash.new`, `include`, `attr_reader`, `raise`, `require` and `private` in the colour of `do` and
  `end`; `def initialize` and `params.require` in the method's; `|attr|` a variable. `raise 1; ` typed before line 1's
  `require` was coloured and the line stayed aligned. No error in the log.
- `mix compile --warnings-as-errors --force` clean; `mix test --warnings-as-errors` green twice, each time in three
  partitions side by side: 2353 tests + 115 properties + 282 doctests, 0 failures.
- **One failure after that,** in a run of the highlight tests alone while other work had the machine at a load of 44:
  `reactor_busy_test.exs`, which reads Markdown and JSON, not Ruby. Seen once more in 16 runs of the files that aren't
  async, traced to its helper, and made to fail each time by holding the parser for 1 ms: BUG-92, logged, not fixed.

- **ruby-syntax-verifier,** first round: NOT VERIFIED, F1 and F2, both taken. F1: until its `end` is typed a `def` is an
  error to the grammar, and its name was a keyword, in 499 of 855 states of 8 `def`s at every typed prefix; with the
  verifier's fix (two patterns under `ERROR`, and a test) in none, and 7,202 whole files are drawn as they were. F2: the
  docs had every local a variable, which an assigned `public` or a local `require` isn't, nor was before. Its own
  pipeline gives the numbers above exactly; 4,702 more files agree with VS Code in 55,911 of 56,353 places, with
  nothing wrongly a keyword; Ruby in a Markdown code block is right; 8 mutants killed; the suite green once.

**Not checked:** the 14 other themes on screen (by their keys only); the installed program (nothing deployed).

### 2026-12-29 — Erlang's names in their own colours (BUG-93, ADR-0023)

The maintainer asked for Erlang's highlighting. The catalog had it, drawn nearly all as atoms.

- **Against Zed's query** for the same grammar, read as it means to be (the narrowest, then the last pattern), over the
  1,472 files under 80 KB of OTP 28.1 and geex's dependencies (25.6 MB): 5,065,083 bytes drawn otherwise before, 84,570
  after: 62,728 of macros named by an atom, 20,386 of operators Zed's query leaves out, 1,435 of a module in
  `fun m:f/1`, 21 of `-feature`. All meant.
- **Each pattern matters:** taken out one at a time, every one changes the test's samples.
- **While typing:** three functions cut at every byte, in three places, 888 states: the function's name has its colour
  in 861 with the pattern for an unfinished one, 791 without. In the other 27 its `(` isn't closed yet.
- **Live** (/dogfood handle 1: this checkout's TUI in a private tmux, scratch state, catalog-v6's package, Birds of
  Paradise): functions, modules and the record amber, fields plain, `1.5` blue. `half(X) -> X / 2, foo` typed above
  `-module`: coloured as typed, the lines below still right. No warning or error in the log.
- `mix geex.catalog`'s check of geex's own query passes on the package's parser (a test).
- `mix compile --warnings-as-errors --force` clean; `mix test --warnings-as-errors`, in three partitions side by side:
  2354 tests + 115 properties + 282 doctests. Green twice; a run before those had one failure, `marker_test.exs`, which
  asks git nothing of Erlang: BUG-94, logged with three the verifier saw, not fixed.
- **ruby-syntax-verifier,** first round: NOT VERIFIED, F1 and F2, both taken. F1: the changelog had every kind of name in
  a colour of its own, which six themes don't have: the terminal's (a module and a record are an atom's cyan), both
  Rosé Pines (a module), both Gruvboxes and Kanagawa (a field). F2: in `ok -> fun(X)`, half typed, `ok` was drawn as a
  function, as the pattern for an unfinished one passes over the `fun`; with the verifier's two patterns it isn't, no
  function is lost, and 2,278 whole files are drawn as they were. Its own pipeline gives the numbers above exactly; on
  806 more files 4,653,442 bytes were drawn otherwise and 145,640 are, of the same kinds. The query passes on the
  grammar's 0.23.0 too. The operators and newer attributes, which no test named, have one now.

**Not checked:** the 14 other themes on screen (by their keys only); the installed program (nothing deployed);
an `.escript` and `rebar.config` in the editor (both are right by `geex highlight`).

### 2026-12-29 — Closing a file with unsaved changes asks, and can discard them (BUG-95, ADR-0034)

The maintainer had files, changed by an agent, that no undo or redo brought back to the disk's text, and that wouldn't
close.

- **The stuck state, made on purpose:** a change on disk taken in and undone, then another taken in: no undo or redo has
  the disk's text, `Alt+D` finds nothing to take in, `close` refuses. A test does it with a ledger, closes the file with
  its changes discarded, and opens it again: the disk's text, nothing unsaved, and one undo has the changes. The same
  with the disk changed once more before the close.
- **A property:** after any sequence of transitions, the unsaved changes taken back leave the text last in sync with the
  disk, and an undo has the text and its credits as they were.
- **Live** (/dogfood handle 1: this checkout's TUI in a private tmux, scratch state): the same steps with `Alt+D` and
  `Alt+Z`. `Alt+W` asked, `n` left it open, `y` closed it, and `open a.txt` showed what the disk has. A click on a tab's `×`
  and on a pane's asked too, and a `y` closed the pane. The files on disk were as they were. No error in the log.
- **Time:** a file of 100,000 lines: 0.1 s for one change, 0.8 for all of them, 2.2 for 1,000 apart.
- `mix compile --warnings-as-errors` clean; `mix test --warnings-as-errors`, in three partitions side by side: 2358 tests
  + 116 properties + 283 doctests, green twice, and 2360 tests with the verifier's two. A run before those had one failure, `save_undo_perf_test.exs:64`, a redo
  past 5 s at a load of 40: BUG-94, logged.
- **ruby-syntax-verifier,** three rounds. The first, on reading: a pane with four unsaved files or more named three and
  "1 more", and a yes discarded them all; it asks about one at a time now. The second: NOT VERIFIED, for a promise in
  the docs, that an undo brings the edits back, which isn't so for a file another geex has open. The code held: files in
  15 states (CRLF, a conflict block, no final newline, never saved, deleted, replaced by a folder, behind, invalid bytes
  and others) all closed, and nothing moved while the question was up went wrong. Two tests of its own are taken in: a
  pane gone before the yes, and a discard during a save. VERIFIED in the third. It also found that this change left
  `frame_cost_test.exs` little room, not by its cost but by its text: the test shows loop.ex's own lines, 232,000
  reductions of them before and 290,000 now, over a bound of 320,000. That is 400,000 now; what it guards against costs
  0.8 M more. Not pinned by a test: that a preview's tab isn't taken for the
  file's.

**Not checked:** the installed program (nothing deployed); a real second geex holding the file's ledger (the verifier
used a lock file).

### 2026-12-29 — Release 0.12.2 prepared (ADR-0041)

The maintainer's word: "yes to all", to committing BUG-95's fix once verified, to plug 1.21.0, and to a 0.12.2 release and
their own install of it with Erlang. `@version` 0.12.2; the CHANGELOG's Unreleased named `0.12.2 — 2026-12-29`; the
roadmap's latest release; Ruby, in the catalog since 0.12.0, in the README's list of grammars. Since 0.12.1: BUG-91
(188d9f4), BUG-93 (86dd658), plug 1.21.0 (54dd3ed) and BUG-95. `catalog_release` stays `catalog-v6` and geex still pins
the library's `453d7f6` (0.1.3), so neither gets a release of its own.

- **plug 1.21.0** is for CVE-2026-155471 (low), in uploads, which geex takes none of; `mix hex.audit` stops CI for it. On
  it `mix geex.serve` answered `initialize` and `open_file`, and refused a foreign Origin (403) and a GET (405).
- `mix compile --warnings-as-errors` clean; `mix test --warnings-as-errors`, in four partitions side by side: 2360 tests +
  116 properties + 283 doctests, 0 failures.

**Not yet:** the release workflow's dry run, geex's `v0.12.2` tag and its runs (next, in that order).

### 2026-12-29 — 0.12.2 published, smoke green (ADR-0041)

- The release workflow's dry run on `e2b3d44` (52616929020): the four builds green, darwin-arm64 at its fifth attempt.
  The four before were cancelled after some 15 minutes each: "The job was not acquired by Runner of type hosted even
  after multiple attempts", GitHub's macOS arm64 capacity, as for 0.12.1. ci.yml green on `e2b3d44` (52616935106).
- `v0.12.2` tagged on `e2b3d44`: release run 52629724670, three attempts, for the same reason: the first without a
  machine for the darwin-arm64 build, the second for its smoke. Published in the second with six assets, the latest
  release; the six smokes from the public URL green (ubuntu-22.04 and 24.04, x64 and arm, macos-15 and macos-15-intel).
- The maintainer installed it from the public URL on an M1 Mac: `geex --version` is 0.12.2.
- **The maintainer's install here,** at their word: `geex self update` from 0.12.1, which is kept, and
  `geex install erlang`. Checked in a private tmux with scratch state: an Erlang file has its colours, `Alt+W` on it with
  unsaved changes asked and `y` closed it, the file on disk as it was; `Ctrl-X` gave the terminal back, the discovery
  file was gone, no error in the log.
- `catalog-v6` and `tree_sitter_wasm` unchanged: no release of either.

**Not checked:** the macOS packages beyond CI's smokes and `--version` on the M1.
