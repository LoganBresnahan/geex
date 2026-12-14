# geex

An **LLM-native text editor on the BEAM**: human keystrokes, MCP tool-calls,
extensions and remote peers all become the same `%Command{}` value, run through
one dispatcher into one undo history, each tagged with provenance. See
[doc/README.md](doc/README.md) for the map, [doc/vision.md](doc/vision.md) for
the north star.

**This file is the always-loaded static layer — invariants + where to look. It
is NOT project state.** What shipped and what's next lives in git log and
[doc/roadmap.md](doc/roadmap.md); rationale in [doc/adr/](doc/adr/); what was
hand-verified and when in [doc/testing.md](doc/testing.md) (the verification
log). Those are authoritative and current; this file and memory are
as-of-write-time and can drift. When in doubt, read the code.

## Start here

- **`/orient`** — read-only session-start bearing: reconstructs "you are here"
  from commits + roadmap + the verification log. Run it first in a fresh window.
- **`/shipshape`** — verifies the repo is in order (tests ×2 / docs / conventions
  / deps). Run before commits. It *proposes* fixes; it does not apply them
  unless asked.
- **`/dogfood`** — drives the real app where `mix test` can't reach: the TUI
  through a tmux pty, the MCP server through a live loopback handshake. Run
  after any change a human or agent would *see*.

- **`/deploy`** — builds this checkout into the release tarball and installs it as
  `~/.local/bin/geex` through `install.sh`, the way a release installs (`mix geex.deploy`,
  ADR-0041), then checks it live. Run when the `geex` command should be the current build.

A local build carries the OTP that runs Mix, so it runs on this machine. Portable releases
(linux-x64/arm64, darwin-arm64/x64) are CI's: `release.yml` on a `v*` tag builds each target
with `rel/build-runtime.sh`'s OTP and smoke-tests it; users install with
`curl …/releases/latest/download/install.sh | sh` ([doc/install.md](doc/install.md), ADR-0041).
Development still runs from this checkout via `mix`.

## Architecture in one breath

One Mix app, `:geex`, under `lib/geex/`:

- **Command system** — `Geex.Command` (the macro DSL → a serialization-neutral
  field-spec), `Geex.Commands.*` (each a pure `run(cmd, %EditorState{})`),
  `Geex.Runner` (pure: `apply_command/2` + deterministic `replay/2`), `Geex.Dispatch` (the
  public `run/1` = resolve active buffer → gather → apply → scatter → record).
- **World** — `Geex.Buffer` (GenServer: owns the ONE undo history as a pure
  `Geex.History` value, every transition going through it (ADR-0033), undone from a state it keeps
  every 100 commands (ADR-0058); `Geex.Blame`
  derives who last wrote each line, in runs; `Buffer.Doc` is the text, in pieces of whole lines only
  it knows of (ADR-0058)), `Geex.Session` (active-buffer pointer, the
  recent buffers, and each buffer's view-local cursor), `Geex.Reconcile` (file-watch marks an open buffer *behind*; a fast-forward or
  save records the change as `:external` commands, merging with `git merge-file`, ADR-0034), `Geex.Watch`
  (a file watch that keeps itself up, whatever happens to its folders, ADR-0034's 2026-12-13 amendment),
  `Geex.Git` (the one place geex starts git, ADR-0060).
- **Projections** — `Geex.MCP.*` (Protocol is pure; HTTP is the loopback
  Bandit/Plug transport; tool categories: edits, `Operations`, `ViewActions`,
  `Grid`) — **frozen by ADR-0032**: keep it green, add no tools; and the TUI: `Geex.Loop` (+ `loop/`;
  its state is the struct `Loop.State`, named in the head of every function that takes it), which
  reads what a frame needs (`Loop.Reads`) and has `Loop.Frame` draw it (pure, ADR-0014: each part is
  a module, `TextPane`, `PreviewPane`, `TabBar`, `EditsPane`, `StatusLine`, `Popup`, `ScrollBar`, and
  `Viewport` and `Extent` measure), `Screen`/`Cell`/`Renderer`,
  `TerminalIO` (`:prim_tty`, no NIF), `Input.Parser`, `Minibuffer`, `Layout` (pure: where
  the tree, the file panes and the edits pane go), `Loop.Panes` (pure: the split file panes
  and each one's tabs, ADR-0038), `Loop.Mouse` (pure: where a mouse event lands, ADR-0039), `Loop.Settings` (the `Alt+Y` view, ADR-0040), `Loop.Bindings` (pure: which named command each key runs, translated as a key arrives, ADR-0047), `Geex.Finder` (`Alt+F`'s fuzzy file ranking, run off the loop), `Geex.Tree` (the tree's files, from `git
  ls-files`; `Tree.Watcher` re-reads them as files come and go; `Tree.Marker` asks `git status` what
  changed and `Tree.Marks`, pure, says it of a row, ADR-0060), and `Geex.Edits` (the in-memory edits list behind the edits pane, ADR-0034).
- **Capabilities** — `Geex.Highlight.*` (tree-sitter-on-wasm via the sibling path dep
  `../tree_sitter_wasm`; a `Reactor` per buffer keeps the file's syntax tree, `Syntax`, which a frame
  asks about the rows it shows, and `Injections` finds the languages inside another, ADR-0059),
  `Geex.Theme` (+ `Theme.Terminal`, the terminal's own
  colours), `Geex.Catalog` (the embedded `catalog/catalog.json`), `Geex.Install` /
  `Geex.Installed` (installing and listing grammars and themes, ADR-0040), `Geex.Markdown.*` (the
  read-only markdown preview, ADR-0043: geex's own tree-sitter render queries, a pure layout, a
  per-buffer preview process rendering the file on disk; `Loop.Panes` preview tabs). geex ships **no**
  grammar or theme: tests install `test/fixtures/{grammars,themes}` (`Geex.Fixtures`, from
  `test_helper.exs`), and Birds of Paradise lives in `catalog/themes`.

## Sacred invariants — breaking one breaks the project

1. **One shared path.** Every buffer mutation — human, agent, reconcile — is a
   `%Command{}` through `Geex.Dispatch.run/1` into `Buffer.dispatch/2`. No side
   door that edits a `Doc` and skips the history. (ADR-0002/0003/0014.)
2. **Provenance on every command.** Every recorded command carries `meta.actor`
   (`:human` / `{:llm, _}` / `:external`). (ADR-0005.)
3. **The pure core stays pure and replay stays deterministic.** `Geex.Runner`, the
   commands' `run/2` bodies, `History`, `Blame`, `Coord`, `Fuzzy`, `Selection`, `Width` are
   `value -> value`, and nothing they call reaches a process, the clock, a file or chance:
   `test/geex/purity_test.exs` reads the compiled code, theirs and that of every other module
   listed there as pure (ADR-0014). A recorded command list replays to the same state — the
   §15c golden-pair cassette (`test/geex/cassette_test.exs`) pins it; never
   regenerate the golden from the replay under test.
4. **The terminal belongs to the renderer.** In TUI mode only
   `Geex.TerminalIO` writes the tty; `Logger` is redirected to
   `Geex.log_file/0` before the app boots (`Geex.run/1`, hence `--no-start`).
   A child process inherits the tty as its stderr, so every program
   the editor starts sends its stderr to stdout, a file or `/dev/null`; the file watches'
   (`inotifywait` and geex's shell around it, `Geex.Watch`) go to the log (BUG-30).
   No `IO.puts`/`IO.write` in `lib/` outside `terminal_io.ex`, the
   `lib/mix/tasks/` CLI tasks, and `cli.ex`'s `--version`/`--help`/usage/`install`/
   `highlight`/`self`, its start-failure line and the one for an editor that kept failing (printed
   before the terminal is taken, instead of it, or once it's given back, then the VM halts), nor in
   `config/` but for `runtime.exs`'s two lines in a folder whose path isn't UTF-8. Anything that
   stops the VM goes through `Geex.stop/0`, never `System.stop/0`: the
   installed program's application never finishes starting, so only an
   explicit stop restores the terminal there (ADR-0036 §3).
5. **Grapheme addressing; width never addresses.** Commands address graphemes
   (and logical lines); display width (`Geex.Width`) is a *render* concern only
   — width can mis-render, never mis-address. Display→grapheme casts are pure.
   (ADR-0027.)
6. **Agents edit natively; geex records, captAInHook attributes** (ADR-0032).
   Reconcile is the primary agent path. Attribution comes only from an
   attestation that matches the exact content hash; a Bash call's attestation
   is bracketed by its window and is shown as "while", never "by" (ADR-0032's
   2026-11-18 amendment); with no match the command stays `:external`. Never
   infer authorship from timing.
7. **World, not brain.** geex owns buffers / the shared path / undo / replay /
   provenance; agent orchestration, planning, context and cost are
   bring-your-own. Apply this test before proposing any feature. (ADR-0007.)
8. **Loopback only.** The MCP listener binds `127.0.0.1`; `Origin` is matched by
   parsed host, never a prefix. `quit` stays human-only — no agent tool may
   stop the VM.

## Build / test / run

```sh
mix compile --warnings-as-errors   # the bar locally, Elixir 1.20's type warnings too; ci.yml runs it and the suite on every push
mix test                           # ~2320 tests + ~110 properties + ~280 doctests, ~75s; green TWICE is the ship bar
mix test --warnings-as-errors      # CI's form: a warning in a test file fails it too
mix test test/geex/mcp/grid_test.exs
GEEX_PROPERTY_RUNS=10000 mix test --only property   # a deep run of the properties (ADR-0044)
mix geex.serve                     # headless + loopback MCP on a free port (logged)
mix geex.serve --port 4000         # pin 4000 to match presets/claude-code/.mcp.json
mix geex.highlight <file>          # one-shot highlighted dump (engine check)
mix geex.render <file.md>          # a markdown file as the preview draws it (--width, --map, --stats)
mix geex.ledger list               # the durable ledgers (ADR-0033); also forget / compact
# every non-test boot also listens on loopback POST /attest (ADR-0032); in TUI
# mode that is the ONLY route — the frozen MCP surface needs mix geex.serve
# the interactive TUI (needs a real tty — /dogfood drives it through tmux):
elixir --erl "-noshell -noinput +Bd" -S mix run --no-start -e 'Geex.run("path")'
mix geex.deploy                    # build the release tarball, install it with install.sh (ADR-0041)
mix geex.deploy --rollback         # switch back to the previous version (install.sh --rollback)
rel/smoke.sh --version X           # install a release into a temp HOME and run it (CI's smoke)
mix geex.catalog                   # build the grammar/theme packages from catalog/*.exs into
                                   # _build/catalog/dist, write catalog/catalog.json (ADR-0040)
MIX_ENV=prod mix geex.licenses     # what a release carries from others, and its licences (ADR-0041)
```

Feature gates live in `config/config.exs` (`start_terminal` / `start_reconcile`
/ `start_highlight` / `ledger` / `stop_watchdog` are all **off under `mix test`** — tests
start what they need explicitly) and `config/runtime.exs` (`GEEX_SERVE=1` flips the HTTP
listener on and the terminal off; `GEEX_MCP_PORT`, `GEEX_MCP_PORT_FILE`).

The reconcile watcher shells out to `inotifywait` (`inotify-tools`, installed
here). Without it the watcher degrades to a logged no-op — geex still runs,
but out-of-band writes aren't noticed. Merging a buffer that is behind shells out to
`git merge-file`; without git it falls back to geex's own merge (ADR-0034). Tests never depend on it: they
inject a stub via `Geex.Reconcile`'s `:start_watcher` option.

## Conventions when you touch code

- **Pure fn naming:** `Runner.apply_command/2`, never `apply/2` (collides with
  `Kernel.apply`). Check for name collisions in the module before adding a
  helper (`Protocol.route/2` is the JSON-RPC router).
- **Assert against values, never rendered bytes** — buffer text, cursor, the
  command history, `Screen` cells. (testing.md § Strategy.)
- **A pure function with a law gets a property; a shrunk counterexample gets an
  example test** (ADR-0044). Generators shared by properties live in `Geex.Gen`
  (`test/support/gen.ex`); bound every generated list (`max_length`). A property
  failure is a bug, never a flake: never re-run it green.
- **A test measures work, not time, and waits for events, not a fixed time** (ADR-0057): a
  cost check on work in the test's own process counts reductions (`Geex.Cost.reductions/1`,
  `test/support/cost.ex`), never the clock, which also counts waiting for a scheduler (BUG-31).
  Work in another process is counted there (`Geex.Cost.reductions/2`); a NIF's, a BIF's or a
  program's is checked by what it did (a call trace, as BUG-36's test does). Wait with
  `assert_receive`, or `Geex.Wait.until/2` for what no message tells, both as long as
  `test_helper.exs` says: never a fixed `Process.sleep`, nor for nothing to come for a while, nor a
  deadline of the test's own. A timing failure is a bug, never a flake.
- **Named-consumer rule:** don't build a subsystem until its first real
  consumer lands (the clipboard waited for copy/paste; per-participant Views
  wait for multi-participant).
- **The key loop never waits on slow work** (ADR-0035): anything that grows with file size,
  file count, history length or an external program runs in a monitored process, and
  `Geex.Loop` draws its answer when it arrives (the tree's reader is the model).
- **Durations and deadlines use the monotonic clock** (ADR-0057): `System.monotonic_time` or
  a BEAM timer; the wall clock (`DateTime.utc_now`, `System.os_time`) is for timestamps, names
  and display only. This machine's wall clock jumps by about 86 s (captAInHook's
  `doc/platform.md`), and a duration taken from it can come out negative.
- **geex's own git goes through `Geex.Git`**, which keeps it from running anything a repository
  configures (no file monitor, filter, hook or fetch, BUG-69), and the repository from choosing the
  project's folder (BUG-78, ADR-0060). `git_test.exs` sets the traps, makes every call, and fails on a git
  started elsewhere. A new subcommand gets a trap there first.
- **Programs are started by `Geex.Program`**, never `System.cmd` or `Port.open` (BUG-80, ADR-0035's
  2026-12-13 amendment): the VM starts none once the folder it was started in was deleted, and
  `Geex.Program` leaves that folder. `program_test.exs` fails on one started elsewhere.
- **The user's files go through `Geex.Disk`**, never `File` (BUG-22, ADR-0035's 2026-11-18
  amendment): `File`'s calls share one OTP file server, and one that hangs stalls them all.
  geex's own files (its state, config and data directories) stay on `File`; `disk_test.exs`
  reads the modules that touch the user's files and fails on a call through the server.
- **Log lines** are prefixed by subsystem: `"geex reconcile: …"`,
  `"geex MCP: …"`. Lifecycle = `info`, degraded-but-running = `warning`,
  per-event chatter = `debug`.
- **`~s(...)` with inner parens breaks the parser** — use `~s|...|`.
- **A nested struct used in its parent's compile-time `@attr`** must live in
  its own file (see `Geex.Command.Catalog.Entry`).
- Adversarial review of a slice is a house habit — `.claude/workflows/*.js`
  are the per-slice multi-agent reviews; copy one as a template.

## Docs discipline

- **Decisions → ADR** (`doc/adr/NNNN-kebab-title.md`; Status · Context ·
  Decision · Consequences · See). A new dependency, changed contract, or a
  pattern adopted/rejected needs one, or an **amendment** to the ADR it extends
  (the common case here). Add a row to `doc/adr/README.md`'s index.
- **What was verified → [doc/testing.md](doc/testing.md) verification log** —
  one dated entry per increment: what was hand-checked, the test count, what
  was *not* tested. Append-only; never rewrite past entries.
- **What's next → [doc/roadmap.md](doc/roadmap.md).** Update the item in the commit that lands it,
  and "Where we are": its test counts, and its table of what is open. What was done when goes in the
  item, the ADR and the log, not there.
- **What changed for users → [CHANGELOG.md](CHANGELOG.md).** A user-visible change
  adds a line under the `## Unreleased` heading above the newest release (starting
  it if there isn't one) in the commit that lands it; the release commit renames
  that heading to the version and its date, `## X.Y.Z — YYYY-MM-DD` (ADR-0041's
  2026-11-23 amendment).
- **Bugs found but not fixed → [doc/bugs.md](doc/bugs.md)**, with the verified
  root cause; when one is fixed, its entry moves to the top of
  [doc/bugs-fixed.md](doc/bugs-fixed.md), and the verification goes to testing.md.
- **[doc/notes.md](doc/notes.md)** is design-space exploration and brain-dumps
  — non-authoritative; don't cite it as a plan.

## Commits

`<Area>: <what> (ADR-NNNN)` subject (e.g. "Grid mode: Alt+G ruler + grid-line
overlay + copy/cut/goto over coordinates (ADR-0027)"); `Docs:` for docs-only.
Body: the slice as bullets, then **Deferred:** and how it was verified
("Live-verified via tmux …", "N tests + M doctests green"). End with the
session's `Co-Authored-By` trailer.

## Names & paths

- app `:geex`, modules `Geex.*`, repo `~/geex`
- env: `GEEX_SERVE`, `GEEX_MCP_PORT`, `GEEX_MCP_PORT_FILE`; `GEEX_PROPERTY_RUNS` (tests only)
- attestation discovery file (ADR-0032): `$XDG_RUNTIME_DIR/geex/<os_pid>.json`
  (`<tmp>/geex-<user>/` without it), `0600`, removed on clean exit; app gate
  `:start_attest` (off under test)
- attestation payload (ADR-0032 step d): `integrations/captainhook/geex-attest.sh`, which the
  user registers in `~/.captainHook/handlers.json` (never edit that file without asking);
  tested against `test/fixtures/claude-code/` (verbatim captAInHook captures). From 0.3.5 each
  release carries it (`versions/<v>/integrations/captainhook/`), and install.sh links the current
  version's at `$GEEX_INSTALL_DIR/integrations/geex-attest.sh`, the path to register; install.sh
  never edits handlers.json. Registered on `pre-tool-use` too, it credits an agent's Bash changes
  "while" (ADR-0032's 2026-11-18 amendment), its snapshots in `<discovery dir>/bash/` (`0600`,
  never `*.json` there)
- settings the `Alt+Y` view keeps (ADR-0040 §7): `$XDG_CONFIG_HOME/geex/settings.json` (default
  `~/.config/geex/`), written by geex (`Geex.Settings`); tests get their own `settings_path`
- installed grammars and themes (ADR-0040): `$XDG_DATA_HOME/geex/{grammars,themes}/<name>/`
  (default `~/.local/share/geex/`), each with `installed.json` written last; `geex install NAME |
  --list | ./pkg`; `GEEX_CATALOG_URL` (a `file://` dir or `http(s)://` base) replaces the release
  host. Tests get their own `data_dir`. Only `Geex.Install` touches the network, and only on
  the user's word (a test reads the compiled code). Compiled grammars cache in
  `$XDG_CACHE_HOME/geex/wasm` (off under test: `wasm_cache`)
- durable ledger (ADR-0033): `$XDG_STATE_HOME/geex/ledger/<key>.jsonl` (default
  `~/.local/state/geex/ledger/`; `<key>` = 16 hex of the sha256 of the absolute path),
  `0600` in `0700`, plus `<key>.lock` while a buffer has it open and `<key>.spool.jsonl` (the
  payload's attestations for the file while no geex had it open); app gates `ledger` (off under
  test; tests pass `:ledger_dir`) and `ledger_dir`. Dogfood with `XDG_STATE_HOME` pointed at a
  scratch dir to keep the real one clean
- edits list kept across restarts (ADR-0034's 2026-10-18 amendment): `$XDG_STATE_HOME/geex/edits.jsonl`
  (+ `edits.1.jsonl`, the previous generation), `0600`; app gate `edits_log` (off under test;
  tests pass `:file`), `edits_file` overrides
- minibuffer history (ADR-0042): `$XDG_STATE_HOME/geex/history.json` (`{"command": [...],
  "grid": [...]}`, newest first, 500 each), `0600`; app gate `minibuffer_history` (off under test),
  `history_file` overrides. Shell commands (`!`, `|`) run in the project root via `Geex.Shell`
- the last session (roadmap item 18.9, ADR-0046):
  `$XDG_STATE_HOME/geex/sessions/<key>.json` (`<key>` = 16 hex of the sha256 of the project root),
  `0600` in `0700`, kept by the loop every 2 s while it changes and on quit (`Geex.LastSession`);
  a bare `geex` / `geex DIR` restores it, `geex FILE` keeps only sizes; app gate `session_memory`
  (off under test), `sessions_dir` overrides
- TUI log: `$XDG_STATE_HOME/geex/geex.log` (`Geex.log_file/0`, default `~/.local/state/geex/`,
  0700, rotates at 1 MB); a VM crash dump lands beside it (`erl_crash.dump`, the launcher's
  `ERL_CRASH_DUMP`)
- installed program (ADR-0041): built to `_build/package/geex-<version>-<os>-<arch>.tar.gz` +
  `SHA256SUMS`; `install.sh` unpacks it to `$GEEX_INSTALL_DIR/versions/<version>/` (default
  `${XDG_DATA_HOME:-~/.local/share}/geex`) and links `$GEEX_BIN_DIR/geex` (default
  `~/.local/bin`) to its `bin/geex` launcher; `previous` names the rollback version;
  `GEEX_DOWNLOAD_URL` replaces the release download dir (`file://` works). A local prod build's
  version is `<mix.exs version>+<geex sha8>.<tree_sitter_wasm sha8>` (`.dirty` when either tree is
  uncommitted); a release build (`GEEX_RELEASE=1`) is the plain version, at
  `@tree_sitter_wasm_ref`. The launcher passes `-geex standalone true` (`Geex.CLI.standalone?/0`).
  Each version carries its `install.sh`, and the licences of what is in it (`LICENSE`, `NOTICE`,
  `licenses/`: `Mix.Tasks.Geex.Licenses`, which stops a release build on a part without one);
  `geex self update|rollback|prune|uninstall` is the
  launcher's own (sh, no VM: a running geex is what prune and uninstall leave alone), and only a
  bad `self` or a release install.sh didn't install reaches `Geex.CLI`
- releases: `v*` tags are geex versions (`release.yml` publishes, `smoke.yml` checks from the
  public URL); catalog releases keep `v0.1.0`/`v0.2.0` and are `catalog-v<N>` from now on,
  published as not-latest (ADR-0041 §5)
- sibling path dep: `~/tree_sitter_wasm` (Rustler NIF; must exist to compile). Every change to it
  that a geex release carries, however small, gets a version of its own there (`mix.exs`, `Cargo.toml`,
  `Cargo.lock`) and a pushed `v<version>` tag; geex pins that commit by its hash (ADR-0041's 2026-12-14
  amendment). Its tests run on its own pushes, on the four systems geex ships for
- harness presets: `presets/<harness>/` — copy into a *target* project, never
  geex's own root (it would deny your editor's writers here).
