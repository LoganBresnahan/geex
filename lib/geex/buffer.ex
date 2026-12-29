defmodule Geex.Buffer do
  @moduledoc """
  One process per open file. **Owns the `Geex.EditorState` and the one undo
  history** for that buffer (ADR-0014), plus its path / dirty flag.

  Every edit reaches the buffer as a provenance-stamped `%Command{}` through
  `dispatch/2` (the public path is `Geex.Dispatch.run/1`, which resolves the active
  buffer and calls this). The buffer performs the impure half of dispatch
  atomically inside its own process: **gather** its `EditorState`, **apply** the
  command via the pure `Geex.Runner.apply_command/2`, **scatter** the new state back, and
  **record** the command in history. A failing command leaves the state and history
  untouched.

  **Undo/redo** (`undo/1` / `redo/1`, [ADR-0031](../../doc/adr/0031-undo-redo-history-operations.md))
  are *history operations*, not recorded edits: `undo/1` moves the newest step (a command, or every
  one a group applied) onto a redo stack, and the document is the one before it, replayed from the
  newest state the history keeps, one every 100 commands (`Geex.History`, ADR-0058 §4);
  `redo/1` re-applies it; a fresh `dispatch/2` clears the redo stack. They emit a normal byte-
  footprint change (the smallest splice from the text before to the one after) on a **monotonic
  `seq`**, so a byte-oriented overlay shifts across it just like a forward edit (no re-highlight
  flash); and they return the affected `%Command{}` so the *view* can place the cursor (the cursor
  stays view-local, ADR-0014).

  `snapshot/1` / `get_text/1` / `history/1` are the **read-only** query surface
  (§15b): they return buffer text + the provenance-tagged command history *as data*,
  so headless callers (an LLM, a test) inspect state without a renderer. They never
  write — the `dispatch/2` chokepoint stands (ADR-0003). The cursor is **not** here;
  it is view-local (`Geex.View`) and surfaces via `Geex.Session.snapshot/0`.

  **File I/O.** A buffer started with a `:path` loads that file's contents (a missing
  path is a fresh empty buffer — the file is created on first `save/1`; an *unreadable*
  existing file fails the start cleanly with `{:error, {:load_error, posix}}`). An
  explicit `:text` overrides (in-memory/test buffers). `save/1` writes the current text
  back to the path, clears `dirty`, and returns `{:ok, path}`. Loading and saving are
  *not* recorded edit commands — they are I/O lifecycle, like navigation (ADR-0003) —
  so a save never enters the undo history; only content edits (insert/delete/replace)
  do, what the settings have a save add or trim among them (`save/2`). `Doc` keeps a file's
  bytes as they are, so `load → save` is byte-stable whatever its line endings or
  encoding. The buffer also tracks a **`synced` baseline** — the disk content it is in
  sync with (set on load, `save/1`, and `mark_synced/1`) — which reconcile (ADR-0017)
  compares disk against, so unsaved edits diverging from an *unchanged* file are never
  mistaken for an external change.

  **Holding** ([ADR-0034](../../doc/adr/0034-panes-tree-edits-hold.md)). A change on disk doesn't
  change the buffer. The watcher reports it (`disk_changed/2`) and the buffer is marked
  **behind** until a fast-forward (`Geex.Reconcile.fast_forward/1`) takes it in. Agent writes
  it hasn't taken in yet are **held**, and the fast-forward credits them by the spool's chain
  rule. `save/1` refuses to write over a disk that changed (`{:error, :behind}`);
  `Geex.Reconcile.save/2` merges first.

  **Crash policy.** A buffer is a `:temporary` child (`Geex.BufferSupervisor`): if it
  crashes it stays down. It is deliberately *not* restarted — a restart would reload
  the file from disk with a fresh empty history, silently discarding unsaved in-memory
  edits and reverting to stale bytes. Recovery is an explicit re-open (which loads from
  disk on purpose). On death its `Geex.Registry` entry clears, so re-opening the path
  starts a fresh buffer.
  """

  use GenServer, restart: :temporary

  alias Geex.{Blame, EditorState, History, Ledger, Reconcile, Revert}
  alias Geex.Buffer.Doc
  alias Geex.Ledger.{Restore, Spool}
  alias Geex.Edit.{Footprint, Merge}

  require Logger

  @doc """
  Start a buffer. Options: `:path` (file path; its contents are loaded if the file
  exists, else a fresh empty buffer), `:text` (explicit initial contents, overrides
  loading — for in-memory/test buffers), and `:name` (a process name, typically a
  `{:via, Registry, …}` tuple so the buffer is addressable by path — see
  `Geex.BufferSupervisor`).
  """
  def start_link(opts \\ []) do
    {name, opts} = Keyword.pop(opts, :name)
    GenServer.start_link(__MODULE__, opts, name_opt(name))
  end

  defp name_opt(nil), do: []
  defp name_opt(name), do: [name: name]

  @doc """
  Write the buffer's current text to its `:path` and clear `dirty`. Returns
  `{:ok, path}`, `{:error, :no_path}` (buffer has no backing file), `{:error, :behind}` (the
  file on disk is no longer the `synced` text, so writing would discard someone else's change:
  fast-forward first, ADR-0034), `{:error, :saving}` (another save of this buffer is writing),
  or `{:error, posix}`. Not an edit — a save does not touch
  the undo history, with one exception: `final_newline: true` adds the final line break a
  non-empty text lacks, on every save (roadmap item 18.4, ADR-0019's 2026-11-09 amendment). It
  is a recorded `:human` insert, in the file's own line ending, made in the same step as the write
  and kept only if the write succeeds: a failed save leaves the buffer as it was. And
  `trim_trailing_whitespace: true` takes every line's trailing spaces and tabs off the same way
  (ADR-0054), one replace per line, with the final newline one group, one undo step.

  The file is read and written **in the caller**, between `begin_write/2` and `end_write/2`, not
  in the buffer (ADR-0035's 2026-11-15 amendment): the frames that read the buffer don't wait on
  a big file's write, and edits made meanwhile land (they stay unsaved). `gate:` is a function
  called first: `:ok` goes on, `:cancelled` stops before anything is begun
  (`{:error, :cancelled}`); the loop's save uses it so a cancel never cuts a write short.
  """
  @spec save(GenServer.server(), keyword()) :: {:ok, String.t()} | {:error, term()}
  def save(server, opts \\ []) do
    {gate, opts} = Keyword.pop(opts, :gate, fn -> :ok end)

    with :ok <- gate_open(gate.()),
         {:ok, %{path: path, text: text, synced: synced}} <- begin_write(server, opts) do
      written =
        case Geex.Disk.read(path) do
          {:ok, disk} when disk != synced -> {:error, :behind}
          {:error, :not_regular} = error -> error
          _ -> Geex.Disk.write(path, text)
        end

      end_write(server, written)
    end
  end

  defp gate_open(:ok), do: :ok
  defp gate_open(:cancelled), do: {:error, :cancelled}

  @doc """
  Begin a save whose write runs in the caller (`save/2`, ADR-0035's 2026-11-15 amendment). The
  save's own edits (`final_newline:`, `trim_trailing_whitespace:`) are worked out now but not
  kept yet, and the text to write becomes the buffer's **pending write**: the watcher's sight of
  it on disk is geex's own write, never an outside one, and a fast-forward waits until it is
  done. Returns `{:ok, %{path, text, synced}}` (the file, the text to write, and the synced disk
  text the file should still hold, or it is behind), or `{:error, :no_path | :saving | :held}`
  (`:held`: a rename, delete or close is taking the file away, `hold/1`). The caller answers with
  `end_write/2`; if it dies first, the write counts as failed.
  """
  @spec begin_write(GenServer.server(), keyword()) ::
          {:ok, %{path: String.t(), text: String.t(), synced: String.t()}} | {:error, atom()}
  def begin_write(server, opts \\ []), do: GenServer.call(server, {:begin_write, opts})

  @doc """
  Finish the save `begin_write/2` began, with how the write went: `:ok` or `{:error, reason}`.
  After a write that succeeded the written text is the synced one. When nothing changed meanwhile
  the save's own edits are kept (one step) and the buffer is clean; when edits landed during the
  write they stay, unsaved, and the save's own edits are not made in the buffer (the file has
  them; the next save makes them again). A failed write leaves the buffer as it was. Returns
  `{:ok, path}` or the error; `{:error, :not_writing}` from a process that didn't begin it.
  """
  @spec end_write(GenServer.server(), :ok | {:error, term()}) ::
          {:ok, String.t()} | {:error, term()}
  def end_write(server, result), do: GenServer.call(server, {:end_write, result})

  @doc """
  About to take this buffer's file away (a rename, a delete, a close: `Geex.Session`): `:ok`,
  and no save begins from here until `rename/2` re-keys the buffer, `release/1` lets saves begin
  again, or the buffer ends; or `{:error, :saving}` while a save is writing, so nothing is
  touched (a write that had already read its path would bring the old file back). ADR-0035's
  2026-11-15 amendment.
  """
  @spec hold(GenServer.server()) :: :ok | {:error, :saving}
  def hold(server), do: GenServer.call(server, :hold)

  @doc "Let saves begin again after `hold/1`, the file not taken away after all."
  @spec release(GenServer.server()) :: :ok
  def release(server), do: GenServer.call(server, :release)

  @doc """
  Mark the buffer as **in sync with its backing file** — clears `dirty` and sets the
  `synced` baseline to the current text, *without* writing. Used by reconcile (ADR-0017)
  after adopting an out-of-band disk change: the `EditorState` already equals disk
  byte-for-byte, so the buffer is clean and that text is the new baseline (a save would
  re-write identical bytes), even though the adopting `replace` ran through `dispatch/2`.
  Returns the updated snapshot.
  """
  @spec mark_synced(GenServer.server()) :: map()
  def mark_synced(server), do: GenServer.call(server, :mark_synced)

  @doc """
  The watcher read `disk_text` from this buffer's file (ADR-0034 §1). The buffer doesn't change:
  it is marked **behind** when the disk differs from its `synced` text, and the mark clears when
  they match again. Subscribers get `{:geex_buffer_behind, buffer, behind}` when the mark
  changes, where `behind` is `nil` or `%{sha256, at}`. Returns `:behind` or `:in_sync`.
  """
  @spec disk_changed(GenServer.server(), String.t()) :: :behind | :in_sync
  def disk_changed(server, disk_text) when is_binary(disk_text),
    do: GenServer.call(server, {:disk_changed, disk_text})

  @doc """
  Re-key this buffer to `new_path` (the buffer side of `Geex.Session.rename_file/2`).

  The buffer **re-registers itself** in `Geex.Registry` from its old path to `new_path`
  and updates its internal `:path`, so `whereis(new_path)` finds it and a later `save/1`
  writes to the new file — while its `EditorState` and undo history are preserved (it is
  the same process; the active-buffer pid is unchanged). Registration is owned by the
  registered process, which is why this lives here rather than in the supervisor. Returns
  `:ok`, or `{:error, :destination_registered}` if a buffer is already registered under
  `new_path` (the old registration is left intact in that case).
  """
  @spec rename(GenServer.server(), String.t()) :: :ok | {:error, :destination_registered}
  def rename(server, new_path) when is_binary(new_path),
    do: GenServer.call(server, {:rename, new_path})

  @doc """
  Release this buffer's `Geex.Registry` path registration **synchronously**, ahead of
  termination (`Geex.Session.close_file/1` / `delete_file/1` evict via this then a
  supervisor terminate). The Registry otherwise clears a dead process's entry only when
  it later handles the monitor `:DOWN`, so a re-open / re-create of the path immediately
  after an evict could momentarily resolve to the dying pid; unregistering here closes
  that window. A no-op for a pathless (never-registered) buffer. Returns `:ok`.
  """
  @spec unregister(GenServer.server()) :: :ok
  def unregister(server), do: GenServer.call(server, :unregister)

  @doc """
  Apply a provenance-stamped `command` to this buffer. Returns `{:ok, snapshot}`
  (text + history as data) or `{:error, reason}`, leaving state unchanged on error.

  With `expect_seq: n`, apply it only if the buffer's change clock (`snapshot.seq`) still equals
  `n`, else `{:error, :stale}` and nothing changes: for a caller that worked the command out from
  a snapshot off the key loop (`replace-all`, 2026-11-13), as `dispatch_group/3`'s option is for
  reconcile. With `reply: :view`, the answer is `view/2`'s map rather than a snapshot: what the
  key loop reads after its own edit, without copying the lines, blame and history (BUG-38).
  """
  @spec dispatch(GenServer.server(), struct(), keyword()) :: {:ok, map()} | {:error, term()}
  def dispatch(server, command, opts \\ []) when is_struct(command) do
    reply = Keyword.get(opts, :reply, :snapshot)
    GenServer.call(server, {:dispatch, command, Keyword.get(opts, :expect_seq), reply})
  end

  @doc """
  Apply `commands` in order as **one atomic group**: all of them land, or none do.
  Each is recorded as its own history entry (so undo walks back one at a time), the
  redo stack is cleared, and subscribers get **one** change notification covering the
  whole group. Reconcile uses this to record one out-of-band write as one command per
  changed hunk (ADR-0032). Returns `{:ok, snapshot}` or the first command's error.

  Options, both applied in the same call so nothing can interleave:

    * `:baseline` — the disk text the buffer is now in sync with (reconcile passes the
      bytes it read). `synced` becomes it and `dirty` is recomputed, so a merge that keeps
      your unsaved edits stays dirty. Without it the buffer is simply marked dirty. With a
      baseline, `commands` may be empty (disk changed to what the buffer already holds).
    * `:notice` — a one-line message for the human, broadcast to subscribers as
      `{:geex_buffer_notice, buffer, text}` after the change notification.
    * `:expect_seq` — apply only if the buffer's change clock (`snapshot.seq`) still equals
      this; otherwise return `{:error, :stale}` and change nothing. For a caller that
      computed `commands` from a snapshot (reconcile), so an edit that landed in between
      can't make them apply at the wrong place.
  """
  def dispatch_group(server, commands, opts \\ []) when is_list(commands) do
    if commands == [] and not Keyword.has_key?(opts, :baseline),
      do: raise(ArgumentError, "dispatch_group/3 needs commands, or a :baseline")

    GenServer.call(server, {:dispatch_group, commands, opts})
  end

  @doc """
  Undo the most recent step (ADR-0031): the newest command, or every command one group applied
  with it (a fast-forward's hunks, a revert's; its 2026-11-12 amendment), onto the redo stack. The
  document is the one before it, replayed from the newest state the history keeps (ADR-0058 §4).
  Returns `{:ok, snapshot, command}` (the snapshot of the reverted buffer, its `:step` the number
  of commands undone, + the step's topmost **undone** command, so the view can place its cursor
  where the change began), or `{:error, :nothing_to_undo}` when there is nothing to undo. Not
  itself a recorded edit; emits a byte-footprint change so overlays shift. With `reply: :view`,
  `view/2`'s map in place of the snapshot, as for `dispatch/3`.
  """
  @spec undo(GenServer.server(), keyword()) ::
          {:ok, map(), struct()} | {:error, :nothing_to_undo}
  def undo(server, opts \\ []),
    do: GenServer.call(server, {:undo, Keyword.get(opts, :reply, :snapshot)})

  @doc """
  Redo the most recently undone step (ADR-0031) — re-applies its commands to the current state
  and moves them from the redo stack back onto history. Returns `{:ok, snapshot, command}`
  (`:step` the number redone, and the step's newest **redone** command, for cursor placement) or
  `{:error, :nothing_to_redo}`. The redo stack is cleared by any fresh `dispatch/2`, so redo is
  only available on an unbroken run of undos. `reply: :view` as for `undo/2`.
  """
  @spec redo(GenServer.server(), keyword()) ::
          {:ok, map(), struct()} | {:error, :nothing_to_redo}
  def redo(server, opts \\ []),
    do: GenServer.call(server, {:redo, Keyword.get(opts, :reply, :snapshot)})

  @doc """
  Subscribe `pid` to this buffer's change stream. After every successful
  `dispatch/2` the buffer sends each subscriber `{:geex_buffer_change, buffer_pid,
  version, footprint}` — the post-dispatch emit that makes the command pipeline the
  editor's "after change" hook ([ADR-0022](../../doc/adr/0022-capability-reactor.md)).
  `footprint` is the edit's byte footprint `%{at, removed, added}` (or `:unknown`), so
  a byte-oriented consumer can shift its overlay across the edit. The
  capability reactor (highlighting, later LSP) is the consumer; the buffer knows
  only "subscribers", not what they do, and never blocks on them (it `send`s).

  Subscribers are monitored and dropped on death, so a crashed reactor leaves no
  residue. Returns `{:ok, version}` — the current version — so a subscriber can do
  an initial pass over already-loaded content before any edit arrives.
  """
  @spec subscribe(GenServer.server(), pid()) :: {:ok, non_neg_integer()}
  def subscribe(server, pid) when is_pid(pid), do: GenServer.call(server, {:subscribe, pid})

  @doc """
  Stop sending change notifications to `pid` — drops its subscription and the
  buffer's monitor of it. Fire-and-forget; safe to call for a pid that is not
  subscribed (a no-op). Used by `Geex.Loop` when it re-attaches to another buffer.
  """
  @spec unsubscribe(GenServer.server(), pid()) :: :ok
  def unsubscribe(server, pid) when is_pid(pid), do: GenServer.cast(server, {:unsubscribe, pid})

  @doc """
  Read-only snapshot: text, lines, version (`length(history)`), the monotonic change `seq`
  (ADR-0031), dirty, path, the `synced` disk baseline (what reconcile compares against), and
  command history. With a `cursor`, `:cursor` too: that cursor clamped to the text
  (`Geex.Buffer.Doc.clamp/2`), how `Geex.Session.snapshot/0` reads it.
  """
  @spec snapshot(GenServer.server(), Doc.pos() | nil) :: map()
  def snapshot(server, cursor \\ nil), do: GenServer.call(server, {:snapshot, cursor})

  @doc """
  The cheap status: `%{path, dirty, behind, synced, kept, saving}`, without the text or history
  `snapshot/1` builds. For lists drawn on every repaint (the buffer picker, the edits pane,
  ADR-0034). `synced` is the sha256 of the synced disk text, what the markdown preview checks a
  read against (ADR-0043 §2); it is hashed once per baseline, not per call. `kept` is whether
  the buffer has a ledger, which keeps unsaved edits across a quit (ADR-0033); `saving`, whether
  a save is writing it (`begin_write/2`).
  """
  @spec status(GenServer.server()) :: %{
          path: String.t() | nil,
          dirty: boolean(),
          behind: map() | nil,
          synced: String.t(),
          kept: boolean(),
          saving: boolean()
        }
  def status(server), do: GenServer.call(server, :status)

  @doc """
  The first line (0-based) that tool call `tool_use`'s write still has, or `nil`
  (`Geex.History.first_line_of/2`): where the edits pane opens an agent's row.
  """
  @spec first_line_of(GenServer.server(), String.t()) :: non_neg_integer() | nil
  def first_line_of(server, tool_use), do: GenServer.call(server, {:first_line_of, tool_use})

  @doc "Current buffer text."
  @spec get_text(GenServer.server()) :: String.t()
  def get_text(server), do: GenServer.call(server, :get_text)

  @doc """
  The text and the change clock it is at (`seq`, ADR-0031), read together: what a highlight pass
  needs (`Geex.Highlight.Reactor`). Unlike `snapshot/1` it copies no lines, blame or history,
  which grow with the file and the session: on a 900 KB file a snapshot is about 230,000 words to
  copy, this 11 (BUG-35).
  """
  @spec seq_text(GenServer.server()) :: {non_neg_integer(), String.t()}
  def seq_text(server), do: GenServer.call(server, :seq_text)

  @doc """
  What a frame draws of the buffer and what a key reads: the text (`text`, all of it, and `doc`,
  the `Geex.Buffer.Doc` a line or a few are read from) and its change clock (`seq`, ADR-0031), the
  path, `dirty` and `behind`, and with a `cursor`, `:cursor`: that cursor clamped to the text
  (`Doc.clamp/2`). Unlike `snapshot/1` it copies no lines, blame or history, which grow with the
  file and the session: on a 900 KB file a snapshot is about 230,000 words to copy, this about
  5,000, the `Doc`'s pieces, whose bytes are shared rather than copied (BUG-38, ADR-0058).
  """
  @spec view(GenServer.server(), Doc.pos() | nil) :: %{
          required(:path) => String.t() | nil,
          required(:text) => String.t(),
          required(:doc) => Doc.t(),
          required(:seq) => non_neg_integer(),
          required(:dirty) => boolean(),
          required(:behind) => map() | nil,
          optional(:cursor) => Doc.pos()
        }
  def view(server, cursor \\ nil), do: GenServer.call(server, {:view, cursor})

  @doc """
  Who last wrote each of `count` lines from line `from` (`Geex.Blame`), fewer past the end: the
  rows a frame's gutter marks and status line draw, not the file's (BUG-38).
  """
  @spec blame(GenServer.server(), non_neg_integer(), non_neg_integer()) :: [Blame.entry()]
  def blame(server, from, count), do: GenServer.call(server, {:blame, from, count})

  @doc "The recorded command history, oldest first (each carrying its `meta`)."
  @spec history(GenServer.server()) :: [struct()]
  def history(server), do: GenServer.call(server, :history)

  @doc """
  Attribute an out-of-band write to the agent that made it (ADR-0032). `attestation` is a
  validated `Geex.Attest` map (`before`, `sha256`, `harness`, `session`, optional `turn` /
  `tool_use`).

  It upgrades the buffer's **newest reconcile group**, every command of it, once, from
  `:external` to `{:agent, %{harness, session, turn, tool_use}}`, only when **both**
  `before` and `sha256` equal the group's `before_sha256` and `sha256`. The groups tried are
  the newest undone one (its commands on the redo stack, so a redo brings them back credited),
  then the newest applied one (`History.attestable_groups/1`); the first that matches and is
  still unattested is credited. `before` may instead equal `before_sha256_lf`, the baseline with
  each `\\r\\n` turned into `\\n`: Claude Code reports a CRLF file's prior text that way. `sha256`
  is always exact. Replay is unaffected: `meta` never feeds a command's `run/2`.

  Otherwise the write hasn't been taken in yet (the buffer holds, ADR-0034), so the attestation
  is **held** (at most 256 per buffer) and the next fast-forward credits it by the spool's
  chain rule. The payload doesn't count `:held` as taken, so it also spools the attestation,
  and a crash before the fast-forward still credits the write on reopen.

  Returns `:attested`, `:held`, or `:ignored` (no `before`, from an older payload's message;
  or the matching group is already attested).
  """
  @spec attest(GenServer.server(), map()) :: :attested | :held | :ignored
  def attest(server, attestation) when is_map(attestation),
    do: GenServer.call(server, {:attest, attestation})

  @doc """
  Take back the change that last wrote `line` (0-based): one agent's (or outside) change,
  without touching anything written after it ([ADR-0033](../../doc/adr/0033-durable-ledger.md)
  §7). `scope` is `:hunk` (the hunk under the line) or `:call` (the whole group: its tool call,
  or every call one fast-forward took in). Planned
  and applied in one call (`Geex.Revert.plan/3`), recorded as a new group of `:human` commands
  with `meta.reverts`, so it is an ordinary, undoable edit. Returns `{:ok, snapshot, info}` or
  `{:error, reason}` (see `Geex.Revert`), changing nothing on error.
  """
  @spec revert(GenServer.server(), non_neg_integer(), Revert.scope()) ::
          {:ok, map(), Revert.info()} | {:error, Revert.reason()}
  def revert(server, line, scope) when scope in [:hunk, :call],
    do: GenServer.call(server, {:revert, line, scope})

  @doc """
  Work out the revert `revert/3` would make, without making it: every revert shows what it takes
  back first ([ADR-0033](../../doc/adr/0033-durable-ledger.md)'s 2026-11-18 amendment). Returns
  `{:ok, plan, info}` (the plan holds the commands, the change clock they were worked out
  against and the lines they change, `Geex.Revert.lines/1`) or `{:error, reason}`.
  """
  @spec plan_revert(GenServer.server(), non_neg_integer(), Revert.scope()) ::
          {:ok, map(), Revert.info()} | {:error, Revert.reason()}
  def plan_revert(server, line, scope) when scope in [:hunk, :call],
    do: GenServer.call(server, {:plan_revert, line, scope})

  @doc """
  Make a revert `plan_revert/3` worked out, exactly as `revert/3` would have: `:ok`.
  `{:error, :stale}`, changing nothing, when the buffer changed since (its change clock moved).
  """
  @spec apply_revert(GenServer.server(), map()) :: :ok | {:error, term()}
  def apply_revert(server, %{commands: _, seq: _} = plan),
    do: GenServer.call(server, {:apply_revert, plan})

  @doc """
  Take back every unsaved change (`Geex.Revert.unsaved/1`): the text is the one last in sync with
  the disk again, recorded as one group of `:human` commands, so the ledger doesn't bring the changes
  back when the file is next opened, and an undo does. `:ok`, or `{:error, :saving}` while a save is
  writing. For a buffer about to close (`Geex.Session.close_buffer/2`'s `discard: true`), so waited
  for however long it takes: 2 s for 1,000 changes in 100,000 lines, more beside other work.
  """
  @spec discard_unsaved(GenServer.server()) :: :ok | {:error, term()}
  def discard_unsaved(server), do: GenServer.call(server, :discard_unsaved, :infinity)

  # The fast-forward notice's credit; a credit by time says what was proved (ADR-0032's
  # 2026-11-18 amendment).
  defp credited_to(who) do
    name = "#{who.harness}/#{Geex.Text.slice(who.session, 0, 8)}"

    if Geex.Attest.while?(who),
      do: "; changed while #{name} ran #{who[:program] || who.during} ",
      else: "; credited to #{name} "
  end

  # A revert's commands, recorded as one group of the human's commands (ADR-0033 §7).
  defp revert_with(commands, state) do
    with {:ok, history} <- History.group(state.history, commands, nil) do
      entry = group_entry(:group, history, length(commands), nil)
      new_state = record(%{state | history: history}, entry)
      notify_change(new_state, between(state.history, history))
      {:ok, new_state}
    end
  end

  # Held attestations per buffer (ADR-0034), as many as the payload keeps in a spool.
  @held_max 256

  @impl true
  def init(opts) do
    path = Keyword.get(opts, :path)

    case load_text(opts, path) do
      {:ok, text} ->
        {history, ledger, notice, opening, spool} = open_history(opts, path, text)

        state = %{
          path: path,
          # The document, the one undo history and what is kept in step with it (blame, the
          # synced baseline, dirty, the change clock): a pure value whose transitions the
          # durable ledger replays (`Geex.History`, ADR-0033).
          history: history,
          # The durable ledger (ADR-0033): every transition is appended to it. `nil` for a
          # buffer that isn't logged (no path, explicit `:text`, or the ledger is off).
          ledger: ledger,
          # The pending fsync timer: at most one a second while entries are unsynced.
          ledger_timer: nil,
          # A message about how the buffer was opened (unsaved edits restored, a change made
          # while geex was closed, another geex holding the ledger). Every subscriber gets it
          # until the first change.
          opened_notice: notice,
          # Change-stream subscribers (ADR-0022): %{monitor_ref => pid}. Empty by
          # default — the buffer notifies no one unless something subscribes.
          subscribers: %{},
          # Attestations (ADR-0032) for writes not taken in yet, newest first (ADR-0034). The
          # next fast-forward credits its group from them by the chain rule, then clears them.
          held: [],
          # `{synced text, its sha256}`, computed when first asked for after the baseline moves.
          synced_sha256: nil,
          # `{editor, its text}`, joined when first asked for after the text changes (`text_of/1`).
          text: nil,
          # `nil`, or `%{sha256, at}`: the disk differs from `synced` (ADR-0034 §1).
          behind: nil,
          # A save writing in another process (`begin_write/2` to `end_write/2`, ADR-0035's
          # 2026-11-15 amendment), or `nil`: the writer (monitored), the text being written, the
          # history with the save's own edits and those edits (kept if nothing changes before the
          # write is done), the change clock when it began, and whether the watcher saw the file
          # hold something else meanwhile (read again once the write is done).
          pending: nil,
          # A rename, delete or close is taking the file away (`hold/1`): no save begins.
          file_held: false
        }

        # What opening itself records (a verification after a crash, a gap) is not a first
        # change: keep the notice.
        state = Enum.reduce(opening, state, &record(&2, &1))
        drop_spool(state.ledger, spool)
        {:ok, %{state | opened_notice: notice}}

      # A genuinely unreadable existing file (`:eacces`, a TOCTOU `:enoent`/`:eisdir`)
      # fails the start cleanly — non-bang `Geex.Disk.read/1` keeps the I/O error out of a
      # raised `File.Error`+stacktrace, so `open_file` surfaces a tidy posix reason
      # rather than dumping internals into the model's tool result.
      {:error, posix} ->
        {:stop, {:load_error, posix}}
    end
  end

  # `:text` overrides loading; with no path, or one that isn't a string, the buffer is empty.
  defp load_text(opts, path) do
    cond do
      Keyword.has_key?(opts, :text) -> {:ok, Keyword.get(opts, :text)}
      is_binary(path) -> load_file(path)
      true -> {:ok, ""}
    end
  end

  # A regular file is read. One that isn't there yet is empty (created on first save), and so is
  # anything else that is there (a directory, a FIFO, a device), which `Geex.Disk` never opens. One
  # that can't even be looked at (in a folder you may not enter, a link that leads to itself) is an
  # error, as one you may not read is: empty, it looked like a new file (BUG-56).
  defp load_file(path) do
    case Geex.Disk.stat(path) do
      {:ok, %{type: :regular}} -> Geex.Disk.read(path)
      {:ok, _fifo_device_or_directory} -> {:ok, ""}
      {:error, :enoent} -> {:ok, ""}
      {:error, _reason} = error -> error
    end
  end

  @impl true
  def handle_call({:dispatch, _command, seq, _reply}, _from, %{history: %{seq: now}} = state)
      when seq != nil and seq != now,
      do: {:reply, {:error, :stale}, state}

  def handle_call({:dispatch, command, _seq, reply}, _from, state) do
    with :ok <- in_rows([command]),
         {:ok, history} <- History.dispatch(state.history, command) do
      {answer, new_state} = state |> applied(history, command) |> answer_of(reply)
      {:reply, {:ok, answer}, new_state}
    else
      {:error, _reason} = error -> {:reply, error, state}
    end
  end

  # A fast-forward reads the file: not while a save is writing it (ADR-0035's 2026-11-15 amendment).
  def handle_call({:dispatch_group, _commands, _opts}, _from, %{pending: %{}} = state),
    do: {:reply, {:error, :saving}, state}

  def handle_call({:dispatch_group, commands, opts}, _from, state) do
    case Keyword.fetch(opts, :expect_seq) do
      {:ok, seq} when seq != state.history.seq -> {:reply, {:error, :stale}, state}
      _ -> apply_group(commands, opts, state)
    end
  end

  def handle_call({:undo, reply}, _from, state),
    do: history_op(state, :undo, History.undo_step(state.history), reply)

  def handle_call({:redo, reply}, _from, state),
    do: history_op(state, :redo, History.redo_step(state.history), reply)

  def handle_call({:revert, line, scope}, _from, state) do
    with {:ok, commands, info} <- Revert.plan(state.history, line, scope),
         {:ok, new_state} <- revert_with(commands, state) do
      {snapshot, new_state} = snapshot_of(new_state)
      {:reply, {:ok, snapshot, info}, new_state}
    else
      {:error, _reason} = error -> {:reply, error, state}
    end
  end

  def handle_call({:plan_revert, line, scope}, _from, state) do
    case Revert.plan(state.history, line, scope) do
      {:ok, commands, info} ->
        plan = %{commands: commands, seq: state.history.seq, lines: Revert.lines(commands)}
        {:reply, {:ok, plan, info}, state}

      {:error, _reason} = error ->
        {:reply, error, state}
    end
  end

  def handle_call({:apply_revert, %{seq: seq}}, _from, %{history: %{seq: now}} = state)
      when seq != now,
      do: {:reply, {:error, :stale}, state}

  def handle_call({:apply_revert, %{commands: commands}}, _from, state) do
    case revert_with(commands, state) do
      {:ok, new_state} -> {:reply, :ok, new_state}
      {:error, _reason} = error -> {:reply, error, state}
    end
  end

  def handle_call(:discard_unsaved, _from, %{pending: %{}} = state),
    do: {:reply, {:error, :saving}, state}

  def handle_call(:discard_unsaved, _from, %{history: %{dirty: false}} = state),
    do: {:reply, :ok, state}

  def handle_call(:discard_unsaved, _from, state) do
    case revert_with(Revert.unsaved(state.history), state) do
      {:ok, new_state} -> {:reply, :ok, new_state}
      {:error, _reason} = error -> {:reply, error, state}
    end
  end

  def handle_call({:attest, %{before: nil}}, _from, state), do: {:reply, :ignored, state}

  def handle_call({:attest, attestation}, _from, state) do
    matching =
      state.history
      |> History.attestable_groups()
      |> Enum.filter(&Geex.Attest.matches?(attestation, &1))

    # The first matching group still all :external is credited. One already attested doesn't
    # shadow the next (the same transition can be both the newest undone group and the newest
    # applied one).
    case {Enum.find(matching, &History.unattested?(state.history, &1.group)), matching} do
      {%{group: group}, _matching} ->
        actor = agent_actor(attestation)

        new_state =
          record(
            %{state | history: History.attest(state.history, group, actor)},
            {:attest, group, actor}
          )

        notify_attested(new_state, group, actor)
        {:reply, :attested, new_state}

      # Every match already attested: a repeat says nothing new, and parking it could let it
      # match a later, unrelated write of the same transition.
      {nil, [_ | _]} ->
        {:reply, :ignored, state}

      # No group matches: the write hasn't been taken in yet.
      {nil, []} ->
        {:reply, :held, hold(state, attestation)}
    end
  end

  # During a save's write (ADR-0035's 2026-11-15 amendment) the file holding the text being written
  # is geex's own write, not behind. Anything else (the file half-written, or an outside write
  # racing geex's) is read again when the write is done (`end_write/2`) instead of marked now.
  def handle_call({:disk_changed, disk_text}, _from, %{pending: %{} = pending} = state)
      when disk_text != state.history.synced do
    if disk_text == pending.text,
      do: {:reply, :in_sync, set_behind(state, nil)},
      else: {:reply, :in_sync, %{state | pending: %{pending | disk_seen: true}}}
  end

  def handle_call({:disk_changed, disk_text}, _from, state) do
    behind =
      cond do
        disk_text == state.history.synced -> nil
        state.behind && state.behind.sha256 == Restore.sha256(disk_text) -> state.behind
        true -> %{sha256: Restore.sha256(disk_text), at: DateTime.utc_now()}
      end

    state = set_behind(state, behind)
    {:reply, if(behind, do: :behind, else: :in_sync), state}
  end

  def handle_call({:subscribe, pid}, _from, state) do
    ref = Process.monitor(pid)
    if state.opened_notice, do: send(pid, {:geex_buffer_notice, self(), state.opened_notice})
    {:reply, {:ok, state.history.count}, put_in(state.subscribers[ref], pid)}
  end

  def handle_call({:snapshot, cursor}, _from, state) do
    {snapshot, state} = snapshot_of(state)

    snapshot =
      if cursor,
        do: Map.put(snapshot, :cursor, Doc.clamp(EditorState.doc(state.history.editor), cursor)),
        else: snapshot

    {:reply, snapshot, state}
  end

  def handle_call({:view, cursor}, _from, state) do
    {view, state} = view_of(state, cursor)
    {:reply, view, state}
  end

  def handle_call({:blame, from, count}, _from, state),
    do: {:reply, Blame.entries(state.history.blame, from, count), state}

  def handle_call({:first_line_of, tool_use}, _from, state),
    do: {:reply, History.first_line_of(state.history, tool_use), state}

  def handle_call(:status, _from, state) do
    {sha, state} = synced_sha256(state)

    kept = state.ledger != nil and not Ledger.off?(state.ledger)

    {:reply,
     %{
       path: state.path,
       dirty: state.history.dirty,
       behind: state.behind,
       synced: sha,
       kept: kept,
       saving: state.pending != nil
     }, state}
  end

  def handle_call(:get_text, _from, state) do
    {text, state} = text_of(state)
    {:reply, text, state}
  end

  def handle_call(:seq_text, _from, state) do
    {text, state} = text_of(state)
    {:reply, {state.history.seq, text}, state}
  end

  def handle_call(:history, _from, state),
    do: {:reply, History.commands_oldest_first(state.history), state}

  def handle_call(:mark_synced, _from, state) do
    state = %{state | history: History.sync(state.history)} |> record_sync() |> notify_synced()
    {snapshot, state} = snapshot_of(state)
    {:reply, snapshot, state}
  end

  def handle_call({:rename, new_path}, _from, state) do
    # Register the new key first; only on success unregister the old one, so a
    # collision leaves us reachable under the original path (no orphaning).
    case Registry.register(Geex.Registry, new_path, nil) do
      {:ok, _owner} ->
        if is_binary(state.path), do: Registry.unregister(Geex.Registry, state.path)
        ledger = state.ledger && Ledger.rename(state.ledger, new_path, state.history)
        {:reply, :ok, %{state | path: new_path, ledger: ledger, file_held: false}}

      {:error, {:already_registered, _pid}} ->
        {:reply, {:error, :destination_registered}, %{state | file_held: false}}
    end
  end

  def handle_call(:unregister, _from, state) do
    if is_binary(state.path), do: Registry.unregister(Geex.Registry, state.path)
    {:reply, :ok, state}
  end

  def handle_call({:begin_write, _opts}, _from, %{path: nil} = state),
    do: {:reply, {:error, :no_path}, state}

  def handle_call({:begin_write, _opts}, _from, %{pending: %{}} = state),
    do: {:reply, {:error, :saving}, state}

  def handle_call({:begin_write, _opts}, _from, %{file_held: true} = state),
    do: {:reply, {:error, :held}, state}

  def handle_call({:begin_write, opts}, {writer, _tag}, state) do
    {history, edits} = save_edits(state.history, opts)
    text = History.text(history)

    pending = %{
      writer: writer,
      ref: Process.monitor(writer),
      text: text,
      # The history it began on, and that history with the save's own edits.
      base: state.history,
      history: history,
      edits: edits,
      seq: state.history.seq,
      disk_seen: false
    }

    {:reply, {:ok, %{path: state.path, text: text, synced: state.history.synced}},
     %{state | pending: pending}}
  end

  def handle_call({:end_write, result}, {writer, _tag}, %{pending: %{writer: writer}} = state) do
    pending = state.pending
    Process.demonitor(pending.ref, [:flush])
    state = %{state | pending: nil}

    case result do
      :ok ->
        state = written(state, pending)
        if pending.disk_seen, do: recheck(state)
        # A save is a natural durability point: don't wait for the timer.
        {:reply, {:ok, state.path}, %{state | ledger: state.ledger && Ledger.sync(state.ledger)}}

      # The file may hold part or all of the write (an error on close): read it again.
      {:error, _reason} = error ->
        recheck(state)
        {:reply, error, state}
    end
  end

  def handle_call(:hold, _from, %{pending: %{}} = state), do: {:reply, {:error, :saving}, state}
  def handle_call(:hold, _from, state), do: {:reply, :ok, %{state | file_held: true}}
  def handle_call(:release, _from, state), do: {:reply, :ok, %{state | file_held: false}}

  def handle_call({:end_write, _result}, _from, state),
    do: {:reply, {:error, :not_writing}, state}

  # A row before the first is no row, and is refused as one past the last is: `Doc` counts it from
  # the end, and a replace across such rows left the text there twice (BUG-46). Refused here and
  # not by the command, because a ledger recorded before this may hold one, and its replay must
  # make what it made (invariant 3).
  defp in_rows(commands),
    do: if(Enum.any?(commands, &before_first?/1), do: {:error, :row_out_of_range}, else: :ok)

  defp before_first?(%{start_line: from, end_line: to}), do: from < 0 or to < 0
  defp before_first?(%{line: line}), do: line < 0
  defp before_first?(_command), do: false

  # A dispatched command took effect (`history` is `state.history` with it applied): record it
  # and tell the subscribers. The edit's byte footprint against the *pre-edit* doc lets a
  # byte-oriented overlay (highlighting) shift optimistically across the edit (ADR-0022).
  defp applied(state, history, command) do
    footprint = Footprint.of(EditorState.doc(state.history.editor), command)
    new_state = record(%{state | history: history}, {:cmd, command})
    notify_change(new_state, footprint)
    new_state
  end

  # What a save changes before it writes (ADR-0019's 2026-11-09 amendment, ADR-0054): trailing
  # whitespace trimmed and the final line break, the history with them applied and the edits.
  # The trims and the newline together are one group, one undo step (ADR-0031's 2026-11-12
  # amendment); a newline alone is dispatched as before. `{history, []}` when there is nothing.
  defp save_edits(history, opts) do
    trims = trim_commands(history, opts[:trim_trailing_whitespace] == true)
    newline = opts[:final_newline] == true

    case trims do
      [] ->
        case final_newline(history, newline) do
          {history, nil} -> {history, []}
          {with_newline, cmd} -> {with_newline, {:cmd, cmd}}
        end

      trims ->
        # The newline goes where the trimmed text ends: work it out on the trimmed editor, then
        # apply the trim and it as one group (at most two commands, one step).
        {:ok, trimmed_editor} = Geex.Runner.apply_command(hd(trims), history.editor)
        commands = trims ++ List.wrap(newline_command(trimmed_editor, newline))
        {:ok, both} = History.group(history, commands, nil)
        {both, {:group, commands}}
    end
  end

  defp keep_save_edits(state, _history, []), do: state
  defp keep_save_edits(state, history, {:cmd, cmd}), do: applied(state, history, cmd)

  defp keep_save_edits(state, history, {:group, commands}) do
    entry = group_entry(:group, history, length(commands), nil)
    new_state = record(%{state | history: history}, entry)
    notify_change(new_state, between(state.history, history))
    new_state
  end

  # The trim (ADR-0054 §2, §4): one replace from the first line with trailing spaces or tabs to
  # the last, each line's taken off by grapheme before a CRLF line's `\r`
  # (`Geex.Text.trim_trailing_blanks/1`, which finds them by bytes, BUG-18), so a line of only
  # whitespace becomes empty, a form feed or a no-break space stays, and a space a Prepend
  # character joins to stays (one grapheme, not whitespace). One command, so a save costs the
  # document once however many lines it trims (mod-verify's review: one per line was quadratic);
  # blame still marks only the trimmed lines (`Geex.Blame.step/4`). `[]` when nothing changes.
  defp trim_commands(_history, false), do: []

  defp trim_commands(history, true) do
    lines = EditorState.lines(history.editor)

    changed =
      lines
      |> Enum.with_index()
      |> Enum.flat_map(fn {line, i} ->
        case Geex.Text.trim_trailing_blanks(line) do
          ^line -> []
          trimmed -> [{i, trimmed}]
        end
      end)

    case changed do
      [] ->
        []

      [{first, _} | _] ->
        {last, _} = List.last(changed)
        trimmed = Map.new(changed)

        text =
          lines
          |> Enum.slice(first..last)
          |> Enum.with_index(first)
          |> Enum.map_join("\n", fn {line, i} -> Map.get(trimmed, i, line) end)

        {:ok, cmd} =
          Geex.Commands.Replace.parse(%{
            start_line: first,
            start_col: 0,
            end_line: last,
            end_col: Geex.Text.length(Enum.at(lines, last)),
            text: text
          })

        [Geex.Command.put_meta(cmd, Geex.Command.Meta.human())]
    end
  end

  # A save's final newline (roadmap item 18.4): the history with the line break a non-empty text
  # lacks, and the insert that adds it, or the history as it is and `nil`. On every save, edited
  # or not (the maintainer's word: a team's standard). The break is the text's own: CRLF when its
  # last line ends in one, else LF; a text that already ends in a bare `\r` (a CRLF file whose
  # last line break lost its `\n`) gets just the `\n`.
  defp final_newline(history, true) do
    case newline_command(history.editor, true) do
      nil ->
        {history, nil}

      cmd ->
        {:ok, with_newline} = History.dispatch(history, cmd)
        {with_newline, cmd}
    end
  end

  defp final_newline(history, false), do: {history, nil}

  # The insert that adds the final line break `editor`'s text lacks, or `nil`.
  defp newline_command(_editor, false), do: nil

  defp newline_command(editor, true) do
    doc = EditorState.doc(editor)
    last = Doc.line(doc, -1)

    # An empty last line is a text that ends in a line break, or an empty one.
    if last != "" do
      eol =
        cond do
          String.ends_with?(last, "\r") -> "\n"
          String.ends_with?(Doc.line(doc, -2) || "", "\r") -> "\r\n"
          true -> "\n"
        end

      {:ok, cmd} =
        Geex.Commands.Insert.parse(%{
          line: Doc.line_count(doc) - 1,
          col: Geex.Text.length(last),
          text: eol
        })

      Geex.Command.put_meta(cmd, Geex.Command.Meta.human())
    end
  end

  # The file is still what the buffer last synced (or gone, or unreadable: nothing to lose).
  # Read at the write, so a change the watcher hasn't reported yet is caught too (ADR-0034 §3).
  # The pending write is on disk: it is the synced text now. With nothing changed since the save
  # began, the save's own edits are kept, as one step, and the buffer is clean. Edits made during
  # the write stay, unsaved; the save's own edits were made against the text before them, so they
  # are left out of the buffer (the file has them, and the next save makes them again), and an
  # empty group records the new synced text, as reconcile's does (ADR-0033).
  defp written(%{history: base} = state, %{base: base} = pending),
    do: keep_written(state, pending.history, pending.edits)

  # The history changed without a change to the text (an attestation credited during the write):
  # the save's own edits are made again on it, so the credit isn't lost (mod-verify's review).
  defp written(%{history: %{seq: seq}} = state, %{seq: seq} = pending) do
    {history, edits} = remake(state.history, pending.edits)
    keep_written(state, history, edits)
  end

  defp written(state, pending) do
    {:ok, history} = History.group(state.history, [], pending.text)
    state = record(%{state | history: history}, group_entry(:group, history, 0, pending.text))
    state |> set_behind(nil) |> notify_synced()
  end

  defp keep_written(state, history, edits) do
    state = keep_save_edits(state, history, edits)
    state = %{state | history: History.sync(state.history)} |> record_sync()
    state |> set_behind(nil) |> notify_synced()
  end

  # `save_edits/2`'s edits made again on `history` (the same text they were worked out on).
  defp remake(history, []), do: {history, []}

  defp remake(history, {:cmd, cmd}) do
    {:ok, history} = History.dispatch(history, cmd)
    {history, {:cmd, cmd}}
  end

  defp remake(history, {:group, commands}) do
    {:ok, history} = History.group(history, commands, nil)
    {history, {:group, commands}}
  end

  # The watcher saw the file hold something other than geex's write while it was being written,
  # or the writer died mid-write: have reconcile read it again now (ADR-0035's 2026-11-15
  # amendment). A no-op when reconcile isn't running.
  defp recheck(%{path: path}) when is_binary(path) do
    if pid = Process.whereis(Geex.Reconcile), do: send(pid, {:recheck, path})
    :ok
  end

  defp recheck(_state), do: :ok

  @impl true
  def handle_cast({:unsubscribe, pid}, state) do
    {:noreply, %{state | subscribers: drop_subscriber(state.subscribers, pid)}}
  end

  # The writer died before `end_write/2`: a failed save. The file may hold part of the write, so
  # reconcile reads it again.
  @impl true
  def handle_info({:DOWN, ref, :process, _pid, _reason}, %{pending: %{ref: ref}} = state) do
    state = %{state | pending: nil}
    recheck(state)
    {:noreply, state}
  end

  # A monitored subscriber died — drop it. Keeps the subscriber set free of stale
  # pids (a crashed reactor leaves no residue). Guarded to *subscriber* refs only,
  # so a future monitor added to the buffer can't be silently swallowed here.
  def handle_info({:DOWN, ref, :process, _pid, _reason}, %{subscribers: subscribers} = state)
      when is_map_key(subscribers, ref) do
    {:noreply, %{state | subscribers: Map.delete(subscribers, ref)}}
  end

  def handle_info(:ledger_fsync, state),
    do: {:noreply, %{state | ledger: Ledger.sync(state.ledger), ledger_timer: nil}}

  # The buffer traps exits when it keeps a ledger (so a shutdown runs terminate/2 and writes
  # the close entry). An exit from anything else it is linked to is not its concern.
  def handle_info({:EXIT, _pid, _reason}, state), do: {:noreply, state}

  # A clean close (a supervisor shutdown, `close_file`, quitting): the ledger's `close` entry,
  # an fsync, and the lock released.
  @impl true
  def terminate(_reason, %{ledger: %Ledger{} = ledger} = state) do
    Ledger.close(ledger, state.history)
    :ok
  end

  def terminate(_reason, _state), do: :ok

  # Remove every subscription held by `pid` and demonitor it — the explicit
  # counterpart to a subscriber's `:DOWN` cleanup (used on `unsubscribe/2`).
  defp drop_subscriber(subscribers, pid) do
    Enum.reduce(subscribers, subscribers, fn
      {ref, ^pid}, acc ->
        Process.demonitor(ref, [:flush])
        Map.delete(acc, ref)

      {_ref, _other}, acc ->
        acc
    end)
  end

  # Post-dispatch emit (ADR-0022): tell each subscriber the buffer changed, tagged with the
  # monotonic **`seq`** (NOT `length(history)` — that goes backwards on undo, breaking the
  # reactor's "newer = higher" ordering) **and the edit's byte footprint** (`%{at, removed,
  # added}`, or `:unknown`) so a byte-oriented overlay can shift optimistically across the
  # edit. A plain `send` — the buffer never blocks on a reactor.
  defp apply_group(commands, opts, state) do
    baseline = Keyword.get(opts, :baseline)
    {commands, credited?} = credit_held(commands, baseline, state)

    with :ok <- in_rows(commands),
         {:ok, history} <- History.group(state.history, commands, baseline) do
      state = if credited?, do: drop_held(state), else: state
      state = if baseline, do: caught_up(state, baseline), else: state
      entry = group_entry(:group, history, length(commands), Keyword.get(opts, :baseline))
      new_state = record(%{state | history: history}, entry)
      # One notification for the group: the byte footprint is the diff of the whole
      # transition (the same exact splice undo/redo uses), not a per-command footprint.
      notify_change(new_state, between(state.history, history))
      new_state = if baseline, do: notify_synced(new_state), else: new_state
      if notice = opts[:notice], do: notify_notice(new_state, notice)
      {snapshot, new_state} = snapshot_of(new_state)
      {:reply, {:ok, snapshot}, new_state}
    else
      {:error, _reason} = error -> {:reply, error, state}
    end
  end

  # --- attestation (ADR-0032) ---

  defp agent_actor(attestation), do: {:agent, Geex.Attest.who(attestation)}

  # A reconcile group about to be recorded (a fast-forward, ADR-0034) is credited from the held
  # attestations and the file's spool by the chain rule (ADR-0033 F): one write, or a chain all
  # from one session, taking `synced` exactly to the disk. Its commands are then recorded
  # already attested. The spool's lines come first: the payload appends each one after this
  # buffer answered `held`, so both lists are in time order and a write in both links once.
  defp credit_held([%{meta: %{reconcile: %{}}} | _] = commands, disk_text, state)
       when is_binary(disk_text) do
    entries = spool_entries(state) ++ Enum.reverse(state.held)

    case Spool.chain(entries, state.history.synced, disk_text) do
      {:ok, actor, tool_uses} -> {Enum.map(commands, &credit(&1, actor, tool_uses)), true}
      :none -> {commands, false}
    end
  end

  defp credit_held(commands, _disk_text, _state), do: {commands, false}

  defp hold(state, attestation),
    do: %{state | held: Enum.take([attestation | state.held], @held_max)}

  # Once a fast-forward has used them, the held attestations and the spool describe states the
  # file has moved past (the rule a reopen follows).
  defp drop_held(state) do
    if state.ledger, do: Spool.discard(Ledger.file(state.ledger.dir, state.ledger.path))
    %{state | held: []}
  end

  defp spool_entries(%{ledger: %Ledger{dir: dir, path: path}}),
    do: Spool.read(Ledger.file(dir, path))

  defp spool_entries(_state), do: []

  # The buffer took in `disk_text`: no longer behind, unless the disk has moved on again since.
  defp caught_up(%{behind: %{sha256: sha}} = state, disk_text) do
    if sha == Restore.sha256(disk_text), do: set_behind(state, nil), else: state
  end

  defp caught_up(state, _disk_text), do: state

  defp set_behind(%{behind: same} = state, same), do: state

  defp set_behind(state, behind) do
    for {_ref, pid} <- state.subscribers, do: send(pid, {:geex_buffer_behind, self(), behind})
    %{state | behind: behind}
  end

  # The synced baseline moved (a save, a fast-forward, mark_synced): the markdown preview reads
  # the file again on this (ADR-0043 §2), since "on save" alone would miss a fast-forward that
  # takes in a write the watcher hasn't reported.
  defp notify_synced(state) do
    {sha, state} = synced_sha256(state)
    for {_ref, pid} <- state.subscribers, do: send(pid, {:geex_buffer_synced, self(), sha})
    state
  end

  # The synced text's sha256, kept with the text it hashed so it is computed once per baseline.
  defp synced_sha256(%{synced_sha256: {text, sha}} = state) when text == state.history.synced,
    do: {sha, state}

  defp synced_sha256(state) do
    sha = Restore.sha256(state.history.synced)
    {sha, %{state | synced_sha256: {state.history.synced, sha}}}
  end

  defp notify_attested(state, group, actor) do
    for {_ref, pid} <- state.subscribers,
        do: send(pid, {:geex_buffer_attested, self(), group, actor})

    :ok
  end

  defp notify_notice(state, text) do
    for {_ref, pid} <- state.subscribers, do: send(pid, {:geex_buffer_notice, self(), text})
    :ok
  end

  # Where the text of one history became the other's.
  defp between(before, later),
    do: Footprint.between(EditorState.doc(before.editor), EditorState.doc(later.editor))

  defp notify_change(state, footprint) do
    msg = {:geex_buffer_change, self(), state.history.seq, footprint}
    for {_ref, pid} <- state.subscribers, do: send(pid, msg)
    :ok
  end

  # An undo/redo result: swap in the new history and emit its byte footprint, the diff of the
  # document before it and after (ADR-0031). One undo/redo reverts exactly one contiguous
  # command, so the minimal splice is exact and the overlay shifts like a forward edit rather
  # than resetting (no re-highlight flash). Returns the affected command so the view can place
  # the cursor.
  # A step of several commands (ADR-0031's 2026-11-12 amendment) is written as one ledger entry
  # per command, so a ledger replays through the single-command `History.undo/1` and `redo/1`
  # unchanged. The reply carries the command the view places the cursor by: for an undo the
  # step's topmost (a group's hunks run bottom up, so an earlier line's coordinates hold in the
  # text it left), for a redo its newest; and its `step` says how many moved.
  defp history_op(state, entry, {:ok, history, commands}, reply) do
    new_state =
      Enum.reduce(commands, %{state | history: history}, fn _command, acc ->
        record(acc, entry)
      end)

    command =
      if entry == :undo,
        do: Enum.min_by(commands, &edit_start/1),
        else: List.last(commands)

    footprint = between(state.history, history)
    notify_change(new_state, footprint)

    {answer, new_state} = answer_of(new_state, reply)
    answer = Map.put(answer, :step, length(commands))

    # Where the text changed, in the text it left, for a command with no coordinates of its own
    # (the MCP `edit` tool's search/replace blocks): the view places the cursor by it (BUG-14).
    # Only then: it reads the text up to the change.
    answer =
      if elem(edit_start(command), 0) == 1 do
        changed =
          {position_at(answer.text, footprint.at),
           position_at(answer.text, footprint.at + footprint.added)}

        Map.put(answer, :changed, changed)
      else
        answer
      end

    {:reply, {:ok, answer, command}, new_state}
  end

  defp history_op(state, _entry, {:error, _reason} = error, _reply), do: {:reply, error, state}

  # A command's start, to pick a step's topmost; one with no coordinates sorts after any that
  # has them (BUG-14: an MCP `edit` raised here).
  defp edit_start(%{start_line: line, start_col: col}), do: {0, line, col}
  defp edit_start(%{line: line, col: col}), do: {0, line, col}
  defp edit_start(_command), do: {1, 0, 0}

  # The {line, grapheme column} at byte `at` of `text`: the graphemes of its line that end at or
  # before `at`, so a cut inside a character (a split UTF-8 sequence, a grapheme of several
  # codepoints) lands before it, and a byte that isn't UTF-8 counts as one, as Doc counts it.
  defp position_at(text, at) do
    at = min(at, byte_size(text))
    breaks = :binary.matches(binary_part(text, 0, at), "\n")

    line_start =
      case List.last(breaks) do
        nil -> 0
        {b, 1} -> b + 1
      end

    line_end =
      case :binary.match(text, "\n", scope: {at, byte_size(text) - at}) do
        {b, 1} -> b
        :nomatch -> byte_size(text)
      end

    line = binary_part(text, line_start, line_end - line_start)
    {length(breaks), graphemes_within(line, at - line_start, 0, 0)}
  end

  defp graphemes_within(line, cut, off, n) do
    case Geex.Text.next_grapheme(binary_part(line, off, byte_size(line) - off)) do
      {g, _} when off + byte_size(g) <= cut ->
        graphemes_within(line, cut, off + byte_size(g), n + 1)

      _ ->
        n
    end
  end

  # --- the durable ledger (ADR-0033) ---

  # The history to start from, the ledger, a message for the human, a gap entry to record, and the
  # spool it was credited from, to drop once that is done (`drop_spool/2`).
  # A path-backed buffer loaded from disk restores its ledger; the disk is then checked
  # against the replayed synced text (the same content-hash join as attestation).
  defp open_history(opts, path, disk_text) do
    case ledger_dir(opts, path) do
      nil ->
        {History.new(disk_text), nil, nil, [], []}

      dir ->
        # Trap exits so a shutdown runs terminate/2 and the ledger closes cleanly.
        Process.flag(:trap_exit, true)

        {ledger, held} =
          case Ledger.claim(Ledger.new(dir, path)) do
            {:ok, ledger} ->
              {ledger, nil}

            {:error, reason, ledger} ->
              Logger.warning("geex ledger: not recording #{path}: #{inspect(reason)}")
              {ledger, "another geex is recording this file's history; edits here aren't logged"}
          end

        spool = Spool.read(Ledger.file(dir, path))

        case Ledger.load(ledger) do
          :none ->
            {History.new(disk_text), ledger, held, [], spool}

          {:ok, restored} ->
            {history, notice, gap} = rejoin(restored, disk_text, spool)
            Logger.info("geex ledger: restored #{path} (#{restored.entries} entries)")
            {history, ledger, held || notice, verification(restored) ++ List.wrap(gap), spool}
        end
    end
  end

  # The spool goes only once the ledger has what it explained: geex can be stopped while a long
  # history is replayed, and the credit would go with it. Whatever it didn't explain describes a
  # state the file has moved past. A ledger another geex holds, or that couldn't record the gap,
  # leaves it for the next open.
  defp drop_spool(nil, _spool), do: :ok

  defp drop_spool(%Ledger{dir: dir, path: path} = ledger, spool) do
    if Ledger.off?(ledger), do: :ok, else: Spool.discard(Ledger.file(dir, path), spool)
  end

  # The last session crashed (no `close`): verify the restored state now, rather than at the
  # next clean close.
  defp verification(%{clean: true}), do: []

  defp verification(%{history: h}) do
    [
      {:close,
       %{text_sha256: Restore.sha256(History.text(h)), synced_sha256: Restore.sha256(h.synced)}}
    ]
  end

  # Disk matches the replayed synced text: restore as is (unsaved edits come back, dirty).
  # Otherwise the file changed while geex was closed: record the difference as one gap group,
  # merged by the step (b) rule (disk wins overlaps). It is `:external` unless the spool shows
  # one session's edits taking the file exactly from its last known content to the disk.
  defp rejoin(%{history: h}, disk_text, _spool) when h.synced == disk_text do
    notice = if h.dirty, do: "restored unsaved changes from your last session"
    {h, notice, nil}
  end

  defp rejoin(%{history: h}, disk_text, spool) do
    text = History.text(h)

    {target, conflicts} =
      if text == h.synced, do: {disk_text, 0}, else: Merge.merge(h.synced, text, disk_text)

    commands = Reconcile.external_commands(text, target, h.synced, disk_text)

    {commands, credited} =
      case Spool.chain(spool, h.synced, disk_text) do
        {:ok, {:agent, who} = actor, tool_uses} ->
          {Enum.map(commands, &credit(&1, actor, tool_uses)),
           credited_to(who) <>
             "(#{length(tool_uses)} edit#{if length(tool_uses) == 1, do: "", else: "s"})"}

        :none ->
          {commands, "; recorded as an outside change"}
      end

    case History.group(h, commands, disk_text) do
      {:ok, rejoined} ->
        notice =
          "the file changed while geex was closed" <>
            credited <>
            if(conflicts > 0, do: " (#{conflicts} unsaved hunk(s) took disk)", else: "")

        {rejoined, notice, group_entry(:gap, rejoined, length(commands), disk_text)}

      {:error, reason} ->
        Logger.warning(
          "geex ledger: could not rejoin the disk (#{inspect(reason)}); starting fresh"
        )

        {History.new(disk_text), nil, nil}
    end
  end

  defp credit(%{meta: meta} = command, actor, tool_uses) do
    %{
      command
      | meta: %{meta | actor: actor, reconcile: Map.put(meta.reconcile, :chain, tool_uses)}
    }
  end

  defp ledger_dir(opts, path) do
    cond do
      not is_binary(path) or Keyword.has_key?(opts, :text) ->
        nil

      dir = Keyword.get(opts, :ledger_dir) ->
        dir

      Application.get_env(:geex, :ledger, false) ->
        Application.get_env(:geex, :ledger_dir) || Ledger.default_dir()

      true ->
        nil
    end
  end

  # A group's ledger entry: the `count` commands just recorded (as stamped, with their group
  # id) and how `synced` moved: not at all, to the resulting text, or to a different disk text.
  defp group_entry(kind, history, count, baseline) do
    commands = history.commands |> Enum.take(count) |> Enum.reverse()

    mode =
      cond do
        is_nil(baseline) -> :none
        baseline == History.text(history) -> :result
        true -> baseline
      end

    {kind, commands, mode}
  end

  defp record_sync(state),
    do: record(state, {:sync, Ledger.Restore.sha256(state.history.synced)})

  # Append one transition, then make sure an fsync follows within a second. The first change
  # retires the opened notice; a ledger that just turned off says so once.
  defp record(%{ledger: nil} = state, _entry), do: %{state | opened_notice: nil}

  defp record(state, entry) do
    was_off = Ledger.off?(state.ledger)
    ledger = Ledger.append(state.ledger, entry, state.history)

    if Ledger.off?(ledger) and not was_off,
      do: notify_notice(state, "the history ledger stopped recording (see the log)")

    timer =
      if ledger.unsynced and is_nil(state.ledger_timer),
        do: Process.send_after(self(), :ledger_fsync, 1_000),
        else: state.ledger_timer

    %{state | ledger: ledger, ledger_timer: timer, opened_notice: nil}
  end

  # What a call that changed the text answers with: the key loop's get the view.
  defp answer_of(state, :view), do: view_of(state, nil)
  defp answer_of(state, :snapshot), do: snapshot_of(state)

  # The snapshot (`snapshot/2`), and the state keeping the text it joined (`text_of/1`).
  defp snapshot_of(%{history: h} = state) do
    {text, state} = text_of(state)

    snapshot = %{
      path: state.path,
      text: text,
      lines: EditorState.lines(h.editor),
      version: h.count,
      # The monotonic change clock (ADR-0031): the reactor reads this (not `version`) so its
      # overlay ordering survives an undo, which lowers `version` but advances `seq`.
      seq: h.seq,
      dirty: h.dirty,
      synced: h.synced,
      # `nil`, or `%{sha256, at}`: the file on disk has changed since `synced` (ADR-0034).
      behind: state.behind,
      history: History.commands_oldest_first(h),
      # One writer per line (`Geex.Blame.entries/1`): who last wrote it.
      blame: Blame.entries(h.blame)
    }

    {snapshot, state}
  end

  # What `view/2` answers, and the state keeping the text it joined (`text_of/1`).
  defp view_of(%{history: h} = state, cursor) do
    {text, state} = text_of(state)
    doc = EditorState.doc(h.editor)

    view = %{
      path: state.path,
      text: text,
      doc: doc,
      seq: h.seq,
      dirty: h.dirty,
      behind: state.behind
    }

    view = if cursor, do: Map.put(view, :cursor, Doc.clamp(doc, cursor)), else: view

    {view, state}
  end

  # The text, joined once per change: a key and its frame each read it, and on a 900 KB file
  # joining the lines costs about 38,000 reductions (BUG-38). Kept with the editor it was joined
  # from, so nothing has to forget it when the history moves: an editor left as it was is the
  # same term, which matches at once, and one an edit changed doesn't match.
  defp text_of(%{history: %{editor: editor}, text: {editor, text}} = state), do: {text, state}

  defp text_of(%{history: %{editor: editor} = h} = state) do
    text = History.text(h)
    {text, %{state | text: {editor, text}}}
  end
end
