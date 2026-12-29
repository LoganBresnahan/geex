defmodule Geex.HistoryTest do
  use ExUnit.Case, async: true
  use ExUnitProperties
  doctest Geex.History

  alias Geex.{Blame, BlameReference, Command, EditorState, Gen, History, Reconcile, Runner}
  alias Geex.Ledger.{Codec, Compact, Restore}
  alias Geex.Command.Meta
  alias Geex.Commands.{Delete, Insert, Replace}

  defp human(cmd), do: Command.put_meta(cmd, Meta.human())

  defp insert(line, col, text) do
    {:ok, cmd} = Insert.parse(%{line: line, col: col, text: text})
    human(cmd)
  end

  defp replace(line, text, actor \\ :external, group \\ 1) do
    {:ok, cmd} =
      Replace.parse(%{start_line: line, start_col: 0, end_line: line, end_col: 1, text: text})

    Command.put_meta(cmd, Meta.new(actor, reconcile: %{group: group, sha256: "x"}))
  end

  describe "dispatch/2" do
    test "records, dirties, clears redo and bumps the clock" do
      h = History.new("a\n")
      {:ok, h} = History.dispatch(h, insert(0, 0, "x"))
      {:ok, h, _} = History.undo(h)
      {:ok, h} = History.dispatch(h, insert(0, 0, "y"))

      assert History.text(h) == "ya\n"
      assert h.redo == []
      assert h.dirty
      assert h.seq == 3
    end

    # Roadmap item 18.2's review: a revert (a group with no baseline) back to the saved text
    # is clean.
    test "a revert back to the saved text is clean" do
      h = History.new("a\n")
      commands = Reconcile.external_commands("a\n", "b\n", "a\n", "b\n")
      {:ok, h} = History.group(h, commands, "b\n")
      {:ok, h, _} = History.undo(h)
      h = History.sync(h)
      {:ok, h, _} = History.redo(h)
      assert {History.text(h), h.synced, h.dirty} == {"b\n", "a\n", true}

      {:ok, revert, _} = Geex.Revert.plan(h, 0, :hunk)
      {:ok, h} = History.group(h, revert, nil)
      assert {History.text(h), h.dirty} == {"a\n", false}
    end

    # Roadmap item 18.2: a space typed and deleted by hand (not undone) is back to the saved text.
    test "an edit that brings the text back to synced is clean" do
      h = History.new("a\n")
      {:ok, h} = History.dispatch(h, insert(0, 1, " "))
      assert h.dirty
      {:ok, del} = Delete.parse(%{line: 0, col: 1})
      {:ok, h} = History.dispatch(h, human(del))
      assert History.text(h) == "a\n"
      refute h.dirty
      assert length(h.commands) == 2

      # The same size, different text: still dirty.
      {:ok, h} = History.dispatch(h, replace(0, "b"))
      assert {History.text(h), h.dirty} == {"b\n", true}
    end

    test "a failing command changes nothing" do
      h = History.new("a")
      {:ok, bad} = Delete.parse(%{line: 9, col: 0})
      assert {:error, _} = History.dispatch(h, human(bad))
    end
  end

  describe "group/3" do
    test "all or nothing" do
      h = History.new("a\nb\n")
      {:ok, bad} = Delete.parse(%{line: 9, col: 0})
      assert {:error, _} = History.group(h, [replace(0, "A"), human(bad)], nil)
    end

    test "a baseline re-syncs and recomputes dirty; an empty group keeps redo" do
      h = History.new("a\n")
      {:ok, h} = History.group(h, [replace(0, "A")], "A\n")
      refute h.dirty
      assert h.synced == "A\n"

      {:ok, h, _} = History.undo(h)
      {:ok, h} = History.group(h, [], "a\n")
      assert length(h.redo) == 1
      refute h.dirty
    end
  end

  describe "undo/1, redo/1, sync/1" do
    test "undo onto the synced text is clean; redo is dirty again" do
      h = History.new("a\n")
      {:ok, h} = History.dispatch(h, insert(0, 0, "x"))
      {:ok, h, cmd} = History.undo(h)
      assert cmd.text == "x"
      refute h.dirty
      {:ok, h, _} = History.redo(h)
      assert h.dirty
      assert History.text(h) == "xa\n"
    end

    test "nothing to undo or redo" do
      h = History.new("")
      assert History.undo(h) == {:error, :nothing_to_undo}
      assert History.redo(h) == {:error, :nothing_to_redo}
    end

    test "sync makes the current text the clean baseline" do
      {:ok, h} = History.dispatch(History.new("a"), insert(0, 1, "b"))
      h = History.sync(h)
      assert {h.synced, h.dirty} == {"ab", false}
    end
  end

  describe "attest/3 and the group queries" do
    test "group ids come from the history, and attest relabels only its group" do
      h = History.new("a\nb\n")
      # whatever id a command arrives with, the history numbers its reconcile groups
      {:ok, h} = History.group(h, [replace(0, "A", :external, 99)], nil)
      {:ok, h} = History.group(h, [replace(1, "B", :external, 99)], nil)
      assert History.newest_group(h).group == 2
      assert h.next_group == 3

      agent = {:agent, %{harness: "claude-code", session: "s"}}
      h = History.attest(h, 1, agent)

      assert Enum.map(History.commands_oldest_first(h), & &1.meta.actor) == [agent, :external]
      assert Blame.entries(h.blame) == [{agent, 1}, {:external, 2}, nil]
      refute History.unattested?(h, 1)
      assert History.unattested?(h, 2)
    end

    # The history property's first counterexample (ADR-0044 §4), shrunk to five transitions:
    # the attestation came while one of the group's two commands was undone, and the redo
    # brought that command back still :external, so the group was half credited and a repeat
    # attestation was ignored (`unattested?/2` false).
    test "attest credits the group's undone commands too, so a redo stays credited" do
      ops = [{:reconcile, "a"}, {:reconcile, "\na\n"}, :undo, {:attest, "s1", 0}, :redo]
      h = Enum.reduce(ops, History.new(""), &run_op/2)

      agent = {:agent, %{harness: "claude-code", session: "s1"}}
      group = Enum.filter(h.commands, &match?(%{meta: %{reconcile: %{group: 2}}}, &1))
      assert Enum.map(group, & &1.meta.actor) == [agent, agent]
      # "\na\n": group 2 wrote the empty lines around group 1's "a"
      assert Blame.entries(h.blame) == [{agent, 2}, {:external, 1}, {agent, 2}]
      refute History.unattested?(h, 2)
    end

    # BUG-9: a compaction folded some of group 7's commands into the checkpoint (their lines carry
    # `{:external, 7}` in the checkpoint's blame) and kept one. The attestation must credit the
    # checkpoint's lines too, or the next undo, which rebuilds the blame from the checkpoint's,
    # brings them back `:external` while `unattested?/2` says the group is credited.
    test "attest credits the group's lines in a checkpoint's blame, through an undo" do
      h = History.from_checkpoint("a\nb", [{:external, 7}, {:external, 7}], "a\nb", 8)
      {:ok, h} = History.dispatch(h, replace(1, "B", :external, 7))
      agent = {:agent, %{harness: "claude-code", session: "s1"}}
      h = History.attest(h, 7, agent)
      assert Blame.runs(h.blame) == [{2, {agent, 7}}]

      {:ok, h} = History.dispatch(h, insert(1, 1, "!"))
      {:ok, h, _} = History.undo(h)
      assert Blame.runs(h.blame) == [{2, {agent, 7}}]
      assert Blame.runs(h.base_blame) == [{2, {agent, 7}}]
      refute History.unattested?(h, 7)
    end

    # ADR-0058 §4: an undo past the 100th command starts from the state kept there, whose blame
    # must name the agent too.
    test "attest credits the group's lines in a kept state, through an undo" do
      {:ok, h} = History.group(History.new("a\nb"), [replace(1, "B")], "a\nB")
      h = run_op({:typed, 110}, h)
      assert [{100, _, _, _}] = h.kept
      agent = {:agent, %{harness: "claude-code", session: "s1"}}
      {:ok, h, _} = h |> History.attest(1, agent) |> History.undo()
      assert List.last(Blame.entries(h.blame)) == {agent, 1}
    end

    # A ledger geex wrote always has one entry per line; one edited by hand may not, and then
    # nothing says which line an entry was about.
    test "a checkpoint with a writer too few or too many credits no line" do
      you = {:human, nil}

      for {entries, blame} <- [
            {[you, nil, nil], [{1, you}, {2, nil}]},
            {[you], [{3, nil}]},
            {[you, you, you, you], [{3, nil}]}
          ] do
        h = History.from_checkpoint("a\nb\nc", entries, "a\nb\nc", 1)
        assert Blame.runs(h.blame) == blame
        assert Blame.runs(h.base_blame) == blame
      end
    end

    test "first_line_of/2 is the first line a call's write still has" do
      agent = fn call -> {:agent, %{harness: "claude-code", session: "s1", tool_use: call}} end
      {:ok, h} = History.group(History.new("a\nb\nc"), [replace(1, "B"), replace(2, "C")], nil)
      assert History.first_line_of(h, "u1") == nil

      h = History.attest(h, 1, agent.("u1"))
      assert History.first_line_of(h, "u1") == 1
      assert History.first_line_of(h, "u2") == nil

      # Your own edit of its first line takes that one from it; undone, the line is the call's.
      {:ok, typed} = History.dispatch(h, insert(1, 0, "x"))
      assert History.first_line_of(typed, "u1") == 2
      {:ok, undone, _} = History.undo(typed)
      assert History.first_line_of(undone, "u1") == 1

      {:ok, undone, _} = History.undo_step(undone)
      assert History.first_line_of(undone, "u1") == nil
    end

    test "first_line_of/2: a fast-forward credited to a chain of calls is each one's" do
      agent = {:agent, %{harness: "claude-code", session: "s1", tool_use: "u2"}}
      command = replace(1, "B", agent)
      stamp = Map.put(command.meta.reconcile, :chain, ["u1", nil, "u2"])
      command = %{command | meta: %{command.meta | reconcile: stamp}}
      {:ok, h} = History.group(History.new("a\nb\nc"), [command], nil)
      for call <- ["u1", "u2"], do: assert(History.first_line_of(h, call) == 1)
      assert History.first_line_of(h, "u3") == nil
    end

    test "first_line_of/2 finds a write a compaction folded into the checkpoint" do
      agent = {:agent, %{harness: "claude-code", session: "s1", tool_use: "u1"}}
      h = History.from_checkpoint("a\nb", [nil, {agent, 7}], "a\nb", 8)
      assert History.first_line_of(h, "u1") == 1
    end

    test "a group with no reconcile stamp leaves the counter alone" do
      {:ok, h} = History.group(History.new("a"), [insert(0, 0, "x")], nil)
      assert h.next_group == 1
    end
  end

  # The rule the durable ledger rests on (ADR-0033 §3): whatever sequence of transitions ran,
  # replaying the recorded commands over `base` rebuilds the same document and the same blame.
  # ADR-0044 §6: the sequence is generated, so a failure shrinks to the fewest operations.
  property "after any sequence of transitions, replay rebuilds the document and the blame" do
    check all({base, ops} <- transitions()) do
      final = Enum.reduce(ops, History.new(base), &run_op/2)

      {:ok, via_runner} = Runner.replay(final.base, History.commands_oldest_first(final))
      commands = History.commands_oldest_first(final)
      {:ok, editor, blame} = BlameReference.replay(final.base, commands)

      assert EditorState.text(via_runner) == History.text(final)
      assert editor == final.editor
      assert blame == final.blame
      assert length(Blame.entries(final.blame)) == EditorState.line_count(final.editor)
    end
  end

  # ADR-0058 §4: the history keeps a state every 100 commands for an undo to start from. Each is a
  # cache of what the commands before it make of the base, and one past an undo is gone. The newest
  # are kept, as many as fit in `keep_bytes` and the last two in any case, so an undo of more may
  # find none to start from.
  property "a state kept is what a replay from the base gives, after any transition" do
    check all(
            {base, ops} <- transitions(),
            back <- list_of({:undo_many, integer(1..300)}, max_length: 3),
            typed <- list_of({:typed, integer(0..250)}, length: length(back) + 1),
            keep_bytes <- frequency([{1, constant(nil)}, {2, integer(0..12_000)}])
          ) do
      start = History.new(base)
      start = if keep_bytes, do: %{start | keep_bytes: keep_bytes}, else: start

      Enum.reduce(Enum.intersperse(typed, :undo) ++ back ++ ops, start, fn op, was ->
        h = run_op(op, was)
        assert h.count == length(h.commands)

        every = Enum.map(div(h.count, 100)..1//-1, &(&1 * 100))
        kept = Enum.map(h.kept, &elem(&1, 0))
        assert kept == Enum.take(every, length(kept))
        if every != [], do: assert(kept != [])
        if keep_bytes == nil, do: assert(kept == every)
        assert length(kept) <= 2 or Enum.sum_by(h.kept, &elem(&1, 3)) <= h.keep_bytes
        for {_, _, blame, bytes} <- h.kept, do: assert(bytes >= Blame.bytes(blame))

        # What they hold changes when one is kept or let go, and when an attestation credits them.
        if h.kept != was.kept or match?({:attest, _, _}, op) do
          commands = History.commands_oldest_first(h)

          for {n, editor, blame, _bytes} <- h.kept do
            first = Enum.take(commands, n)
            assert BlameReference.replay(h.base, first, h.base_blame) == {:ok, editor, blame}
          end
        end

        h
      end)
    end
  end

  property "state_after/2 is a replay of the first commands from the base" do
    check all({base, ops} <- transitions(), seed <- non_negative_integer()) do
      h = Enum.reduce(ops, History.new(base), &run_op/2)
      n = rem(seed, h.count + 1)
      first = h |> History.commands_oldest_first() |> Enum.take(n)
      assert History.state_after(h, n) == BlameReference.replay(h.base, first, h.base_blame)
    end
  end

  # BUG-41: an undo replayed every command the file has recorded, while the key loop waited. After
  # 200 and after 5,000 it goes back to one command short of a kept state, so it replays 99, the
  # most there is; after 201 to a kept state, which is there already.
  # And so it does where no two states fit in what may be kept.
  test "an undo after 5,000 edits costs what it does after 200" do
    cost = fn typed, keep_bytes ->
      h = %{History.new(String.duplicate("a line of text\n", 2_000)) | keep_bytes: keep_bytes}
      h = run_op({:typed, typed}, h)
      {reductions, {:ok, _, _}} = Geex.Cost.reductions(fn -> History.undo_step(h) end)
      reductions
    end

    enough = History.new("").keep_bytes

    for keep_bytes <- [enough, 0],
        do: assert(cost.(5_000, keep_bytes) < 2 * cost.(200, enough))

    assert cost.(201, enough) < cost.(200, enough) / 10
  end

  # 1,000 lines are 16 pieces. The first hundred edits are in one of them, the next in another.
  test "a kept state counts what it takes beside the one before it, not all since the base" do
    h = History.new(Enum.map_join(1..1_000, "\n", &"line #{&1} of a file"))

    h =
      for line <- [10, 900], _ <- 1..100, reduce: h do
        h ->
          {:ok, h} = History.dispatch(h, insert(line, 0, "x"))
          h
      end

    assert [{200, _, _, second}, {100, _, _, first}] = h.kept
    assert first > 1_000
    assert second < 1.5 * first
  end

  # A state kept of a file that is one long line has a copy of that line: 3,000 characters typed in
  # one of 5 MB held 150 MB (ADR-0058's amendment of 2026-12-12). Measured here by the binaries the
  # process has: ten states of 100 KB, the base's and the last document's.
  test "what the history of a long line holds is bounded" do
    held = fn typed ->
      fn ->
        h = %{History.new(String.duplicate("a", 100_000)) | keep_bytes: 1_050_000}

        h =
          Enum.reduce(1..typed, h, fn i, h ->
            {:ok, h} = History.dispatch(h, insert(0, i, "x"))
            h
          end)

        :erlang.garbage_collect()
        {:binary, held} = Process.info(self(), :binary)
        {length(h.kept), held |> Enum.uniq_by(&elem(&1, 0)) |> Enum.sum_by(&elem(&1, 1))}
      end
      |> Task.async()
      |> Task.await()
    end

    assert {5, _} = held.(500)
    assert {10, bytes} = held.(3_000)
    assert bytes < 1_300_000
  end

  # ADR-0044 §8.2: attribution is the history's. Whoever the blame names for a line is the writer
  # of a recorded command, and an attestation credits a reconcile group as a whole: all of its
  # commands, applied or undone, carry one actor.
  property "the blame names only recorded writers, and a group has one actor" do
    check all({base, ops} <- transitions()) do
      final = Enum.reduce(ops, History.new(base), &run_op/2)
      writers = MapSet.new(final.commands, &Blame.writer/1)

      for {_lines, writer} <- Blame.runs(final.blame),
          writer != nil,
          do: assert(writer in writers, "#{inspect(writer)} wrote no recorded command")

      (final.commands ++ final.redo)
      |> Enum.filter(&match?(%{meta: %{reconcile: %{group: g}}} when is_integer(g), &1))
      |> Enum.group_by(& &1.meta.reconcile.group, & &1.meta.actor)
      |> Enum.each(fn {group, actors} ->
        assert length(Enum.uniq(actors)) == 1, "group #{group} has actors #{inspect(actors)}"
      end)
    end
  end

  # BUG-8's law, aimed at directly (the general property above reaches it only now and then): a
  # reconcile group of several hunks, any number of them undone (all of them, and an older group's
  # too), then a late attestation, then any number redone. The group stays attestable, and the
  # attestation credits every command of it, applied or undone, and every line it wrote.
  property "an attestation credits its whole group, however much of it was undone" do
    check all(
            start <- Gen.text(max_lines: 3),
            lines <- list_of(Gen.line(), min_length: 3, max_length: 8),
            flips <- list_of(boolean(), length: length(lines)),
            undos <- integer(0..8),
            redos <- integer(0..8),
            session <- member_of(["s1", "s2"])
          ) do
      # distinct lines, and every other one rewritten (the first always), so the group has
      # separate hunks
      before = lines |> Enum.with_index() |> Enum.map(fn {l, i} -> "#{l}~#{i}" end)

      disk =
        before
        |> Enum.zip(flips)
        |> Enum.with_index()
        |> Enum.map(fn {{l, flip}, i} ->
          if rem(i, 2) == 0 and (flip or i == 0), do: "agent #{i}", else: l
        end)

      h = run_op({:reconcile, Enum.join(before, "\n")}, History.new(start))
      group = h.next_group
      h = run_op({:reconcile, Enum.join(disk, "\n")}, h)
      h = Enum.reduce(List.duplicate(:undo, undos), h, &run_op/2)

      assert group in Enum.map(History.attestable_groups(h), & &1.group)
      agent = {:agent, %{harness: "claude-code", session: session}}
      h = History.attest(h, group, agent)
      h = Enum.reduce(List.duplicate(:redo, redos), h, &run_op/2)

      ours =
        Enum.filter(h.commands ++ h.redo, &match?(%{meta: %{reconcile: %{group: ^group}}}, &1))

      assert ours != []
      assert Enum.all?(ours, &(&1.meta.actor == agent))
      refute History.unattested?(h, group)

      for {_lines, {_actor, ^group} = writer} <- Blame.runs(h.blame),
          do: assert(writer == {agent, group})
    end
  end

  # BUG-9's law: a compaction (the real `Ledger.Compact` rewrite, encoded and restored as a
  # ledger would be) may fold some of a group's commands into the checkpoint and keep the rest;
  # an attestation for the group then credits every line it wrote, the checkpoint's included,
  # through any undo and redo after it. Stated as attesting commuting with undo and redo (the
  # whole history value alike either way round), which also catches crediting too much.
  property "after a compaction splits a group, an attestation credits all its lines" do
    check all(
            start <- Gen.text(max_lines: 3),
            lines <- list_of(Gen.line(), min_length: 3, max_length: 8),
            flips <- list_of(boolean(), length: length(lines)),
            typed <-
              list_of(
                tuple({non_negative_integer(), non_negative_integer(), member_of(["x", "\n"])}),
                max_length: 3
              ),
            keep_seed <- non_negative_integer(),
            aim_split <- frequency([{3, constant(true)}, {1, constant(false)}]),
            steps <- list_of(member_of([:undo, :redo]), max_length: 12),
            session <- member_of(["s1", "s2"])
          ) do
      before = lines |> Enum.with_index() |> Enum.map(fn {l, i} -> "#{l}~#{i}" end)

      disk =
        before
        |> Enum.zip(flips)
        |> Enum.with_index()
        |> Enum.map(fn {{l, flip}, i} ->
          if rem(i, 2) == 0 and (flip or i == 0), do: "agent #{i}", else: l
        end)

      h = run_op({:reconcile, Enum.join(before, "\n")}, History.new(start))
      group = h.next_group
      h = run_op({:reconcile, Enum.join(disk, "\n")}, h)
      h = Enum.reduce(typed, h, fn {l, c, t}, h -> run_op({:insert, l, c, t, :human}, h) end)

      # Mostly a `keep` that splits the group (all the typed commands and some, not all, of the
      # group's); otherwise any.
      ours = Enum.count(h.commands, &match?(%{meta: %{reconcile: %{group: ^group}}}, &1))

      keep =
        if aim_split and ours > 1,
          do: length(typed) + 1 + rem(keep_seed, ours - 1),
          else: rem(keep_seed, length(h.commands) + 1)

      restored = compact(h, keep)
      assert Compact.check(restored, h) == :ok

      # Attestable only while one of its commands is kept: a compaction that folds every command
      # of the group into the checkpoint (keep <= the typed edits, when not aiming) drops its
      # stamp, so a late attestation finds no group, even for the newest write (a known limit,
      # bugs-fixed.md BUG-9).
      if group in Enum.map(History.attestable_groups(restored), & &1.group) do
        agent = {:agent, %{harness: "claude-code", session: session}}
        h = Enum.reduce(steps, History.attest(restored, group, agent), &run_op/2)

        assert h == History.attest(Enum.reduce(steps, restored, &run_op/2), group, agent)

        for {_lines, {_actor, ^group} = writer} <- Blame.runs(h.blame),
            do: assert(writer == {agent, group})

        refute History.unattested?(h, group)
      end
    end
  end

  # ADR-0031's 2026-11-12 amendment, mod-verify's review: compaction never cuts an undo step in
  # two. Every step the compacted ledger kept is kept whole, as many commands as the live history
  # has of it, and the restore still matches the live history.
  property "compaction keeps an undo step whole" do
    check all(
            {base, ops} <- transitions(),
            keep_seed <- non_negative_integer()
          ) do
      h = Enum.reduce(ops, History.new(base), &run_op/2)
      keep = rem(keep_seed, length(h.commands) + 1)
      restored = compact(h, keep)

      assert Compact.check(restored, h) == :ok
      assert length(restored.commands) >= keep

      count = fn commands, step -> Enum.count(commands, &(&1.meta.step == step)) end

      for step <- restored.commands |> Enum.map(& &1.meta.step) |> Enum.uniq(), step != nil do
        assert count.(restored.commands, step) == count.(h.commands, step)
      end
    end
  end

  # `h` compacted to its last `keep` commands and restored, as `mix geex.ledger compact` does.
  # The line split mirrors `Geex.Ledger`'s private `split_lines/1`; keep the two alike.
  defp compact(h, keep) do
    at = ~U[2026-11-09 12:00:00Z]
    bytes = h |> Compact.entries("/r/f", keep, "test") |> Enum.map_join(&Codec.encode(&1, at))

    {lines, _end} =
      bytes
      |> :binary.split("\n", [:global])
      |> Enum.drop(-1)
      |> Enum.map_reduce(0, fn line, offset ->
        next = offset + byte_size(line) + 1
        {{line, next}, next}
      end)

    {:ok, %{history: restored, stopped: nil}} = Restore.restore(lines)
    restored
  end

  # Roadmap item 18.2: the buffer is clean exactly when its text is the disk text it knows,
  # whichever transition got it there (an edit that undoes another by hand included).
  property "dirty is whether the text differs from synced, after any transition" do
    check all({base, ops} <- transitions()) do
      Enum.reduce(ops, History.new(base), fn op, h ->
        h = run_op(op, h)
        assert h.dirty == (History.text(h) != h.synced), "after #{inspect(op)}"
        h
      end)
    end
  end

  # ADR-0034's 2026-12-29 amendment: whatever happened, undone changes from the disk included, the
  # unsaved ones can be taken back in one step (BUG-95), and one undo brings them back.
  property "unsaved changes taken back leave the synced text; an undo brings them back" do
    check all({base, ops} <- transitions()) do
      h = Enum.reduce(ops, History.new(base), &run_op/2)

      case Geex.Revert.unsaved(h) do
        [] ->
          refute h.dirty

        commands ->
          assert h.dirty
          {:ok, clean} = History.group(h, commands, nil)
          assert {History.text(clean), clean.dirty} == {h.synced, false}
          {:ok, back, _} = History.undo_step(clean)
          assert {History.text(back), back.blame} == {History.text(h), h.blame}
      end
    end
  end

  # ADR-0031's 2026-11-12 amendment: undo and redo by step move what one group applied together.
  # With only step-wise undo and redo, no step is ever split between the history and the redo
  # stack; a step undone then redone is the history it was (its change clock aside); and a step
  # undone is the same history as that many single undos, as the ledger replays it.
  property "undo and redo by step move whole groups; a step is that many single undos" do
    check all({base, ops} <- transitions()) do
      Enum.reduce(ops, History.new(base), fn op, h ->
        op = %{undo: :undo_step, redo: :redo_step}[op] || op
        h = run_op(op, h)

        applied = h.commands |> Enum.map(& &1.meta.step) |> Enum.reject(&is_nil/1) |> MapSet.new()
        undone = h.redo |> Enum.map(& &1.meta.step) |> Enum.reject(&is_nil/1) |> MapSet.new()
        assert MapSet.disjoint?(applied, undone), "a step split after #{inspect(op)}"

        with {:ok, undone_h, taken} <- History.undo_step(h) do
          singles =
            Enum.reduce(taken, h, fn _, acc ->
              {:ok, acc, _} = History.undo(acc)
              acc
            end)

          assert undone_h == singles
          {:ok, back, redone} = History.redo_step(undone_h)
          assert Enum.reverse(redone) == taken
          assert %{back | seq: h.seq} == h
        end

        h
      end)
    end
  end

  # mod-verify's review: the ledger's replay folds a run of `undo` entries into one
  # `History.undo_many/2`, which must be the value that many single undos give.
  property "undo_many is that many single undos" do
    check all(
            {base, ops} <- transitions(),
            k_seed <- positive_integer()
          ) do
      h = Enum.reduce(ops, History.new(base), &run_op/2)
      n = length(h.commands)

      if n == 0 do
        assert History.undo_many(h, 1) == {:error, :nothing_to_undo}
      else
        k = rem(k_seed - 1, n) + 1

        singles =
          Enum.reduce(1..k, h, fn _, acc ->
            {:ok, acc, _} = History.undo(acc)
            acc
          end)

        assert {:ok, ^singles, taken} = History.undo_many(h, k)
        assert length(taken) == k
        assert History.undo_many(h, n + 1) == {:error, :nothing_to_undo}
      end
    end
  end

  # Half of them start by typing for about as long as it takes to reach a state the history keeps
  # (ADR-0058 §4), so the rest go back and forth over one.
  defp transitions do
    gen all(
          base <- Gen.text(),
          typed <- frequency([{1, constant(0)}, {1, integer(95..205)}]),
          ops <- list_of(transition(), max_length: 100)
        ) do
      {base, [{:typed, typed} | ops]}
    end
  end

  # What a buffer's history goes through: edits (an insert's line and column are seeds, taken
  # modulo the document as it is when the insert runs, so every insert lands somewhere valid and
  # shrinks toward 0:0), undo and redo, the disk changing (a reconcile group adopting it), a late
  # attestation for one of the groups `Geex.Buffer` would try (hashes aside), and a save.
  defp transition do
    frequency([
      {1, constant(:undo)},
      {1, constant(:redo)},
      {3,
       tuple(
         {constant(:insert), non_negative_integer(), non_negative_integer(), Gen.insertion(),
          Gen.actor()}
       )},
      {1, tuple({constant(:reconcile), Gen.text(max_lines: 5)})},
      {1, tuple({constant(:attest), member_of(["s1", "s2"]), non_negative_integer()})},
      {1, constant(:sync)},
      # Roadmap item 18.2's review: an edit that removes text, and a revert (a group with no
      # baseline, `Buffer`'s Alt+R / revert-call path).
      {1,
       tuple({constant(:delete), non_negative_integer(), non_negative_integer(), Gen.actor()})},
      {1, tuple({constant(:revert), non_negative_integer(), member_of([:hunk, :call])})}
    ])
  end

  defp run_op(:undo_step, h), do: step(History.undo_step(h), h)
  defp run_op(:redo_step, h), do: step(History.redo_step(h), h)
  defp run_op(:undo, h), do: step(History.undo(h), h)
  defp run_op(:redo, h), do: step(History.redo(h), h)
  defp run_op(:sync, h), do: History.sync(h)

  defp run_op({:undo_many, k}, h), do: step(History.undo_many(h, min(k, h.count)), h)

  defp run_op({:typed, n}, h) do
    Enum.reduce(1..n//1, h, fn i, h ->
      {:ok, h} = History.dispatch(h, insert(0, 0, if(rem(i, 9) == 0, do: "\n", else: "x")))
      h
    end)
  end

  defp run_op({:delete, line_seed, col_seed, actor}, h) do
    lines = EditorState.lines(h.editor)
    line = rem(line_seed, length(lines))
    len = Geex.Text.length(Enum.at(lines, line))

    if len == 0 do
      h
    else
      {:ok, cmd} = Delete.parse(%{line: line, col: rem(col_seed, len)})
      {:ok, h} = History.dispatch(h, Command.put_meta(cmd, Meta.new(actor)))
      h
    end
  end

  defp run_op({:revert, line_seed, scope}, h) do
    line = rem(line_seed, length(EditorState.lines(h.editor)))

    with {:ok, commands, _info} <- Geex.Revert.plan(h, line, scope),
         {:ok, h} <- History.group(h, commands, nil) do
      h
    else
      _ -> h
    end
  end

  defp run_op({:insert, line_seed, col_seed, text, actor}, h) do
    lines = EditorState.lines(h.editor)
    line = rem(line_seed, length(lines))
    col = rem(col_seed, Geex.Text.length(Enum.at(lines, line)) + 1)
    {:ok, cmd} = Insert.parse(%{line: line, col: col, text: text})

    case History.dispatch(h, Command.put_meta(cmd, Meta.new(actor))) do
      {:ok, h} -> h
      {:error, _} -> h
    end
  end

  defp run_op({:reconcile, disk}, h) do
    commands = Reconcile.external_commands(History.text(h), disk, h.synced, disk)

    case History.group(h, commands, disk) do
      {:ok, h} -> h
      {:error, _} -> h
    end
  end

  # Buffer's rule: one of the groups it tries (the newest undone, the newest applied; `pick`
  # stands for which one the attestation's hashes match), once, while all of it is :external.
  defp run_op({:attest, session, pick}, h) do
    case History.attestable_groups(h) do
      [] ->
        h

      stamps ->
        %{group: group} = Enum.at(stamps, rem(pick, length(stamps)))

        if History.unattested?(h, group),
          do: History.attest(h, group, {:agent, %{harness: "claude-code", session: session}}),
          else: h
    end
  end

  defp step({:ok, h, _command}, _h), do: h
  defp step({:error, _}, h), do: h
end
