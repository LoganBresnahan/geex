defmodule Geex.History do
  @moduledoc """
  A buffer's history as a pure value: the document, the one undo history, and everything
  derived from or kept in step with it ([ADR-0033](../../doc/adr/0033-durable-ledger.md) §3).

  `Geex.Buffer` holds one of these and applies every transition through the functions here;
  the durable ledger replays a file's recorded transitions through the **same** functions, so
  a restored history is the value the live buffer had. Every function is `value -> value`.

  Fields:

    * `base` — the loaded `EditorState`. Replaying the commands over it gives every later state
      (ADR-0031), the §15c replay backbone.
    * `base_blame` — who wrote each line of `base`: all unwritten for a loaded file; for a
      compacted ledger, the blame its checkpoint carries, so undo keeps it (ADR-0033 §6).
    * `editor` — the current `EditorState`.
    * `commands` — the applied commands, **newest first** (O(1) prepend);
      `commands_oldest_first/1` for callers. `count` is how many.
    * `kept` — the document and its blame as they stood after every 100th command still applied,
      newest first, so an undo replays at most the 99 after one rather than all of them
      ([ADR-0058](../../doc/adr/0058-the-document-in-pieces-undo-from-a-kept-state.md) §4). A cache:
      a replay from `base` gives the same. Each with the bytes it takes beside the one before it,
      and only the newest, as many as fit in `keep_bytes`: one of a file that is a single long line
      takes a copy of it. An undo back past them replays from `base`, and keeps states again on the
      way.
    * `redo` — undone commands, newest first: the redo future. A new edit clears it.
    * `blame` — who last wrote each line (`Geex.Blame`): advanced by every applied command,
      rebuilt on undo, relabelled by an attestation.
    * `synced` — the disk text the buffer is in sync with (its baseline). Reconcile compares
      disk against this, not the possibly dirty text.
    * `dirty` — whether the text differs from disk as far as the buffer knows: every edit,
      undo and redo recomputes it against `synced`, so typing a space and deleting it leaves
      the buffer clean (roadmap item 18.2).
    * `seq` — a **monotonic** change clock, bumped by every transition that can change the
      text. Unlike the command count it never goes backwards on undo, so the highlight
      reactor orders its overlays by it (ADR-0031).
    * `next_group` — the id the next reconcile group gets. `group/3` stamps it, so ids come
      from the history itself and survive a restart through the ledger (ADR-0033 §2).
    * `next_step` — the undo step id the next group gets (`meta.step`, ADR-0031's 2026-11-12
      amendment). Later ids pass any id a replayed command carries (`group/4`'s `keep_steps:`).
  """

  alias Geex.{Blame, EditorState, Runner}
  alias Geex.Buffer.Doc
  alias Geex.Command.Meta

  # A state is kept after every this many commands, and all of them may take this many bytes.
  @keep_every 100
  @keep_bytes 64 * 1024 * 1024

  @enforce_keys [:base, :editor, :synced, :blame]
  defstruct [
    :base,
    :base_blame,
    :editor,
    :synced,
    :blame,
    commands: [],
    count: 0,
    kept: [],
    keep_bytes: @keep_bytes,
    redo: [],
    dirty: false,
    seq: 0,
    next_group: 1,
    next_step: 1
  ]

  @type t :: %__MODULE__{
          base: EditorState.t(),
          base_blame: Blame.t(),
          editor: EditorState.t(),
          synced: String.t(),
          blame: Blame.t(),
          commands: [struct()],
          count: non_neg_integer(),
          kept: [{pos_integer(), EditorState.t(), Blame.t(), non_neg_integer()}],
          keep_bytes: non_neg_integer(),
          redo: [struct()],
          dirty: boolean(),
          seq: non_neg_integer(),
          next_group: pos_integer(),
          next_step: pos_integer()
        }

  @doc """
  A fresh history for a document loaded as `text`: clean, nothing recorded.

      iex> h = Geex.History.new("a\\nb")
      iex> {Geex.History.text(h), h.dirty, h.commands}
      {"a\\nb", false, []}
  """
  @spec new(String.t()) :: t()
  def new(text) when is_binary(text) do
    editor = EditorState.new(text)
    blame = Blame.new(EditorState.doc(editor))
    %__MODULE__{base: editor, base_blame: blame, editor: editor, synced: text, blame: blame}
  end

  @doc """
  A history that starts from a compacted ledger's checkpoint (ADR-0033 §6): `text` with who wrote
  each line of it (`Geex.Blame.from_entries/2`), the disk text it was synced with, and the next
  reconcile group id. Nothing before it can be undone; who wrote each line is kept.
  """
  @spec from_checkpoint(String.t(), [Blame.entry()], String.t(), pos_integer()) :: t()
  def from_checkpoint(text, entries, synced, next_group) do
    editor = EditorState.new(text)
    blame = Blame.from_entries(entries, EditorState.line_count(editor))

    %__MODULE__{
      base: editor,
      base_blame: blame,
      editor: editor,
      synced: synced,
      dirty: text != synced,
      blame: blame,
      next_group: next_group
    }
  end

  @doc "The current text."
  @spec text(t()) :: String.t()
  def text(%__MODULE__{editor: editor}), do: EditorState.text(editor)

  @doc "The applied commands, oldest first."
  @spec commands_oldest_first(t()) :: [struct()]
  def commands_oldest_first(%__MODULE__{commands: commands}), do: Enum.reverse(commands)

  @doc """
  The document and its blame as they stood after the first `n` commands: replayed from the newest
  state kept at or before them, so at most 99 commands while there is one (ADR-0058 §4).

      iex> h = Geex.History.new("ab")
      iex> {:ok, c} = Geex.Commands.Insert.parse(%{line: 0, col: 0, text: "x"})
      iex> {:ok, h} = Geex.History.dispatch(h, Geex.Command.put_meta(c, Geex.Command.Meta.human()))
      iex> {:ok, editor, blame} = Geex.History.state_after(h, 0)
      iex> {Geex.EditorState.text(editor), Geex.Blame.entries(blame)}
      {"ab", [nil]}
  """
  @spec state_after(t(), non_neg_integer()) ::
          {:ok, EditorState.t(), Blame.t()} | {:error, term()}
  def state_after(%__MODULE__{count: count} = h, n) when n >= 0 and n <= count do
    with {:ok, %{editor: editor, blame: blame}} <- back_to(h, n), do: {:ok, editor, blame}
  end

  # The history as it stood after its first `n` commands, but for `commands`: those after the newest
  # state kept at or before them applied again, as they were, a state kept at every 100th.
  defp back_to(h, n) do
    kept = Enum.drop_while(h.kept, fn {at, _, _, _} -> at > n end)
    {from, editor, blame, _} = List.first(kept, {0, h.base, h.base_blame, 0})
    commands = h.commands |> Enum.slice(h.count - n, n - from) |> Enum.reverse()
    apply_all(%{h | editor: editor, blame: blame, count: from, kept: kept}, commands)
  end

  @doc """
  Apply one command and record it. A fresh edit clears the redo future; it is dirty unless it
  brought the text back to `synced`.
  Returns the new history, or the command's error with nothing changed.
  """
  @spec dispatch(t(), struct()) :: {:ok, t()} | {:error, term()}
  def dispatch(%__MODULE__{} = h, command) do
    with {:ok, h} <- apply_all(h, [command]) do
      {:ok,
       %{
         h
         | redo: [],
           dirty: differs?(h.editor, h.synced),
           seq: h.seq + 1,
           # A command replayed from a compacted ledger keeps its group's step; later ids pass it.
           next_step: max(h.next_step, (step_of(command) || 0) + 1)
       }}
    end
  end

  @doc """
  Apply `commands` in order as one atomic group: all of them land, or none do (the first
  error is returned). Each is recorded as its own entry, stamped with one undo step id
  (`meta.step`), so `undo_step/1` and `redo_step/1` move them together (ADR-0031's 2026-11-12
  amendment); `undo/1` and `redo/1` still walk one at a time, as the ledger replays them.

  `baseline` is the disk text the buffer is now in sync with (reconcile passes the bytes it
  read), or `nil`. With one, `synced` becomes it and `dirty` is recomputed, so a merge that
  keeps your unsaved edits stays dirty, and `commands` may be empty (disk changed to what the
  buffer already holds). Without one (a revert, ADR-0033 §7), `synced` stays and `dirty` is
  recomputed against it, so a revert back to the saved text is clean (roadmap item 18.2). An empty group
  keeps the redo future; a non-empty one clears it.

  Commands that carry a reconcile stamp get this history's `next_group` as their group id,
  whatever id they arrived with, so ids are durable and never collide across restarts.

  `keep_steps: true` is the ledger's replay (`Geex.Ledger.Restore`): commands keep the step id
  the ledger recorded, so a restored history is the live one; a group recorded before steps
  existed gets a fresh one.
  """
  @spec group(t(), [struct()], String.t() | nil, keyword()) :: {:ok, t()} | {:error, term()}
  def group(%__MODULE__{} = h, commands, baseline, opts \\ []) when is_list(commands) do
    {commands, next_group} = stamp_group(commands, h.next_group)

    {commands, next_step} =
      if opts[:keep_steps],
        do: keep_steps(commands, h.next_step),
        else: stamp_step(commands, h.next_step)

    with {:ok, h} <- apply_all(h, commands) do
      synced = baseline || h.synced

      {:ok,
       %{
         h
         | redo: if(commands == [], do: h.redo, else: []),
           synced: synced,
           dirty: differs?(h.editor, synced),
           seq: h.seq + 1,
           next_group: next_group,
           next_step: next_step
       }}
    end
  end

  @doc """
  Undo the newest command: it moves onto the redo stack, and the document and its blame are the
  ones before it (`state_after/2`, ADR-0031). Returns the new history and the undone command, or
  `{:error, :nothing_to_undo}`.
  """
  @spec undo(t()) :: {:ok, t(), struct()} | {:error, :nothing_to_undo}
  def undo(%__MODULE__{} = h) do
    with {:ok, h, [command]} <- undo_many(h, 1), do: {:ok, h, command}
  end

  @doc """
  Redo the newest undone command: re-applied to the current document (which, after the
  matching undo, is the state it was first applied to) and moved back onto the history.
  Returns the new history and the command, `{:error, :nothing_to_redo}`, or its error.
  """
  @spec redo(t()) :: {:ok, t(), struct()} | {:error, term()}
  def redo(%__MODULE__{redo: []}), do: {:error, :nothing_to_redo}

  def redo(%__MODULE__{redo: [command | rest_redo]} = h) do
    with {:ok, h} <- apply_all(h, [command]), do: {:ok, moved(h, rest_redo, 1), command}
  end

  @doc """
  Undo the newest **step**: every command sharing the newest command's `meta.step` (one group,
  ADR-0031's 2026-11-12 amendment), or the newest command alone when it has none. Never half a
  step. Returns the new history and the undone commands in the order they were undone (newest
  first), or `{:error, :nothing_to_undo}`. The same history as that many `undo/1`s, its change
  clock (`seq`) advanced as far, so a ledger that replays them one by one lands on it.

      iex> h = Geex.History.new("ab")
      iex> human = &Geex.Command.put_meta(&1, Geex.Command.Meta.human())
      iex> {:ok, c1} = Geex.Commands.Insert.parse(%{line: 0, col: 0, text: "x"})
      iex> {:ok, c2} = Geex.Commands.Insert.parse(%{line: 0, col: 0, text: "y"})
      iex> {c1, c2} = {human.(c1), human.(c2)}
      iex> {:ok, h} = Geex.History.group(h, [c1, c2], nil)
      iex> {:ok, h, undone} = Geex.History.undo_step(h)
      iex> {Geex.History.text(h), length(undone)}
      {"ab", 2}
      iex> {:ok, h, redone} = Geex.History.redo_step(h)
      iex> {Geex.History.text(h), length(redone)}
      {"yxab", 2}
  """
  @spec undo_step(t()) :: {:ok, t(), [struct()]} | {:error, :nothing_to_undo}
  def undo_step(%__MODULE__{commands: []}), do: {:error, :nothing_to_undo}

  def undo_step(%__MODULE__{commands: [newest | _] = commands} = h) do
    {taken, _rest} = take_step(commands, step_of(newest))
    undo_many(h, length(taken))
  end

  @doc """
  Undo the newest `k` commands at once: one replay, the value `k` `undo/1`s give, the change
  clock advanced as far. The ledger's replay folds a run of `undo` entries through it
  (`Geex.Ledger.Restore`). Returns the undone commands, newest first; `{:error,
  :nothing_to_undo}` when fewer than `k` (or none) are applied.
  """
  @spec undo_many(t(), pos_integer()) :: {:ok, t(), [struct()]} | {:error, :nothing_to_undo}
  def undo_many(%__MODULE__{count: count} = h, k) when is_integer(k) and k > 0 and k <= count do
    {taken, rest} = Enum.split(h.commands, k)

    case back_to(h, count - k) do
      {:ok, back} ->
        {:ok, moved(%{back | commands: rest}, Enum.reverse(taken) ++ h.redo, k), taken}

      # They all applied once, so a replay can't fail; if one ever did, nothing changes.
      {:error, _reason} ->
        {:error, :nothing_to_undo}
    end
  end

  def undo_many(%__MODULE__{}, _k), do: {:error, :nothing_to_undo}

  @doc """
  Redo the newest undone **step**: every command on top of the redo stack sharing its
  `meta.step`, re-applied in their order, or the one alone. Returns the new history and the
  redone commands in the order they were applied, `{:error, :nothing_to_redo}`, or the first
  error with nothing changed.
  """
  @spec redo_step(t()) :: {:ok, t(), [struct()]} | {:error, term()}
  def redo_step(%__MODULE__{redo: []}), do: {:error, :nothing_to_redo}

  def redo_step(%__MODULE__{redo: [first | _] = redo} = h) do
    {taken, rest_redo} = take_step(redo, step_of(first))

    with {:ok, h} <- apply_all(h, taken),
         do: {:ok, moved(h, rest_redo, length(taken)), taken}
  end

  # The run of `commands` at the top sharing `step`; a `nil` step is a run of one.
  defp take_step([command | rest], nil), do: {[command], rest}

  defp take_step(commands, step),
    do: Enum.split_while(commands, &(step_of(&1) == step))

  # Every recorded command carries a `Meta` (ADR-0005); one built bare (a test's) has no step.
  defp step_of(%{meta: %Meta{step: step}}), do: step
  defp step_of(_command), do: nil

  @doc """
  Relabel every command of reconcile `group` (and the lines they last wrote) with `actor`:
  an attestation took effect (ADR-0032). That includes the group's undone commands waiting on
  the redo stack, so a redo brings them back credited and the group never ends up half
  attested (BUG-8, found by the history property, ADR-0044). And the group's lines in the blames
  an undo starts from, so it keeps them credited: `base_blame`, which a compacted ledger's
  checkpoint carries for commands it folded in (BUG-9), and each kept state's. Replay is
  unaffected: `meta` never feeds `run/2`.
  """
  @spec attest(t(), pos_integer(), Meta.actor()) :: t()
  def attest(%__MODULE__{} = h, group, actor) do
    relabel = fn command ->
      if in_group?(command, group), do: put_actor(command, actor), else: command
    end

    %{
      h
      | commands: Enum.map(h.commands, relabel),
        redo: Enum.map(h.redo, relabel),
        blame: Blame.relabel(h.blame, group, actor),
        base_blame: Blame.relabel(h.base_blame, group, actor),
        kept:
          for {n, editor, blame, bytes} <- h.kept do
            {n, editor, Blame.relabel(blame, group, actor), bytes}
          end
    }
  end

  @doc "Disk now holds the current text (a save, or reconcile adopting it): clean."
  @spec sync(t()) :: t()
  def sync(%__MODULE__{} = h), do: %{h | synced: text(h), dirty: false}

  @doc "The reconcile stamp of the newest applied reconcile group, or `nil` (ADR-0032)."
  @spec newest_group(t()) :: map() | nil
  def newest_group(%__MODULE__{commands: commands}),
    do: Enum.find_value(commands, fn command -> command.meta.reconcile end)

  @doc """
  The reconcile stamps a late attestation may match, in the order to try them (ADR-0032's
  2026-11-09 amendment): the newest **undone** group, whose commands wait on the redo stack, then
  the newest applied group (`newest_group/1`); one entry when they are the same group, none
  when there is no reconcile group. The undone one comes first because it is the newer write:
  everything on the redo stack was applied after everything still applied.

      iex> h = Geex.History.new("a")
      iex> Geex.History.attestable_groups(h)
      []
  """
  @spec attestable_groups(t()) :: [map()]
  def attestable_groups(%__MODULE__{redo: redo} = h) do
    # The redo stack is newest-undone first, so its oldest write first: the newest write is last.
    undone = redo |> Enum.reverse() |> Enum.find_value(fn command -> command.meta.reconcile end)

    [undone, newest_group(h)]
    |> Enum.filter(&match?(%{group: group} when is_integer(group), &1))
    |> Enum.uniq_by(& &1.group)
  end

  @doc """
  Whether every command of reconcile `group`, applied or undone, is still the anonymous
  `:external`.
  """
  @spec unattested?(t(), pos_integer()) :: boolean()
  def unattested?(%__MODULE__{commands: commands, redo: redo}, group) do
    (commands ++ redo)
    |> Enum.filter(&in_group?(&1, group))
    |> Enum.all?(&(&1.meta.actor == :external))
  end

  @doc """
  The first line, counted from 0, that tool call `tool_use`'s write still has, or `nil`: none of it
  is left, or no write here is credited to that call. One fast-forward can take in the writes of
  several calls (its stamp's `:chain`), and its lines are then each of theirs.
  """
  @spec first_line_of(t(), String.t()) :: non_neg_integer() | nil
  def first_line_of(%__MODULE__{commands: commands, blame: blame}, tool_use) do
    groups =
      for %{meta: %Meta{reconcile: %{group: group, chain: chain}}} <- commands,
          tool_use in chain,
          uniq: true,
          do: group

    Blame.first_line(blame, fn
      {{:agent, %{tool_use: ^tool_use}}, _group} -> true
      {_actor, group} -> group in groups
      nil -> false
    end)
  end

  @doc "`command` with its actor replaced."
  @spec put_actor(struct(), Meta.actor()) :: struct()
  def put_actor(command, actor), do: %{command | meta: %{command.meta | actor: actor}}

  # Give a reconcile group's commands this history's next id; a group without a reconcile
  # stamp (a revert, a plain batch) leaves the counter alone.
  defp stamp_group(commands, id) do
    if Enum.any?(commands, &match?(%{meta: %Meta{reconcile: %{}}}, &1)) do
      stamped =
        Enum.map(commands, fn
          %{meta: %Meta{reconcile: %{} = stamp} = meta} = command ->
            %{command | meta: %{meta | reconcile: %{stamp | group: id}}}

          command ->
            command
        end)

      {stamped, id + 1}
    else
      {commands, id}
    end
  end

  # A replayed group's recorded step ids, the counter moved past them; a group recorded without
  # one (an older ledger) is stamped as a live one is.
  defp keep_steps(commands, id) do
    case Enum.find_value(commands, &step_of/1) do
      nil -> stamp_step(commands, id)
      step -> {commands, max(id, step + 1)}
    end
  end

  # Give a group's commands one undo step id. An empty group takes none.
  defp stamp_step([], id), do: {[], id}

  defp stamp_step(commands, id) do
    stamped =
      Enum.map(commands, fn
        %{meta: %Meta{} = meta} = command -> %{command | meta: %{meta | step: id}}
        command -> command
      end)

    {stamped, id + 1}
  end

  defp in_group?(command, group),
    do: match?(%{reconcile: %{group: ^group}}, command.meta)

  # The commands applied in order, each recorded with the document and blame it left, and the state
  # after every 100th kept. All of them land, or none do: the first error is returned.
  defp apply_all(h, commands) do
    Enum.reduce_while(commands, {:ok, h}, fn command, {:ok, h} ->
      case Runner.apply_command(command, h.editor) do
        {:ok, editor} -> {:cont, {:ok, applied(h, command, editor)}}
        {:error, _reason} = error -> {:halt, error}
      end
    end)
  end

  defp applied(h, command, editor) do
    {before, later} = {EditorState.doc(h.editor), EditorState.doc(editor)}
    blame = Blame.step(h.blame, before, later, Blame.writer(command))
    count = h.count + 1
    h = %{h | editor: editor, blame: blame, commands: [command | h.commands], count: count}
    if rem(count, @keep_every) == 0, do: keep(h), else: h
  end

  # The state as it is now kept, and the oldest let go that don't fit in `keep_bytes`. Not the one
  # before this, however big: an undo of the last command starts from it.
  defp keep(%{kept: kept} = h) do
    before = if kept == [], do: h.base, else: kept |> hd() |> elem(1)
    {doc, bytes} = Doc.share(EditorState.doc(h.editor), EditorState.doc(before))
    bytes = bytes + Blame.bytes(h.blame)
    {last, older} = Enum.split(kept, 1)
    left = Enum.reduce(last, h.keep_bytes - bytes, fn {_, _, _, bytes}, left -> left - bytes end)
    editor = %{h.editor | doc: doc}
    state = {h.count, editor, h.blame, bytes}
    %{h | editor: editor, kept: [state | last ++ fitting(older, left)]}
  end

  defp fitting([{_, _, _, bytes} = state | older], left) when bytes <= left,
    do: [state | fitting(older, left - bytes)]

  defp fitting(_older, _left), do: []

  # An undo or a redo of `k` commands, its document and commands in place: the redo stack, the
  # change clock bumped for each (an undo is a forward step on it, though it lowers the command
  # count), and `dirty` against the synced baseline again, since an undo can land exactly on it.
  defp moved(h, redo, k),
    do: %{h | redo: redo, dirty: differs?(h.editor, h.synced), seq: h.seq + k}

  defp differs?(editor, synced), do: not Doc.text?(EditorState.doc(editor), synced)
end
