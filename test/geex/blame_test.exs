defmodule Geex.BlameTest do
  use ExUnit.Case, async: true
  use ExUnitProperties
  doctest Geex.Blame

  alias Geex.{Blame, BlameReference, Buffer, Command, Cost, EditorState, Gen, Reconcile}
  alias Geex.Buffer.Doc
  alias Geex.Command.Meta
  alias Geex.Commands.{Insert, Replace}

  defp hex(text), do: :crypto.hash(:sha256, text) |> Base.encode16(case: :lower)

  defp agent(session),
    do: {:agent, %{harness: "claude-code", session: session, turn: "t1", tool_use: "u1"}}

  defp attest(buf, before, after_text, session \\ "s1") do
    Buffer.attest(buf, %{
      before: hex(before),
      sha256: hex(after_text),
      harness: "claude-code",
      session: session,
      turn: "t1",
      tool_use: "u1"
    })
  end

  defp type(buf, line, col, text) do
    {:ok, cmd} = Insert.parse(%{line: line, col: col, text: text})
    {:ok, _} = Buffer.dispatch(buf, Command.put_meta(cmd, Meta.human()))
  end

  defp actors(buf), do: buf |> Buffer.snapshot() |> Map.fetch!(:blame) |> Enum.map(&actor/1)
  defp actor(nil), do: nil
  defp actor({actor, _group}), do: actor

  describe "step/4 — the changed lines take the writer" do
    # `entries`, one per line of `before`, after the command that made `later` of it.
    defp step(entries, before, later, writer) do
      [before, later] = for lines <- [before, later], do: lines |> Enum.join("\n") |> Doc.new()

      entries
      |> Blame.from_entries(Doc.line_count(before))
      |> Blame.step(before, later, writer)
      |> Blame.entries()
    end

    test "a deletion drops the deleted lines' entries" do
      assert step([:a, :b, :c], ~w(a b c), ~w(a c), {:human, nil}) == [:a, :c]
    end

    test "no change keeps everything" do
      assert step([:a, :b], ~w(a b), ~w(a b), {:human, nil}) == [:a, :b]
    end

    test "a change spanning lines marks only the rewritten middle" do
      w = {:external, 1}
      assert step([:a, :b, :c, :d], ~w(a b c d), ~w(a X Y Z d), w) == [:a, w, w, w, :d]
    end

    test "lines the same writer wrote next to each other are one run" do
      w = {:human, nil}
      doc = Doc.new("a\nb\nc")
      {:ok, later} = Doc.insert(doc, {1, 1}, "!")
      blame = Blame.from_entries([w, nil, w], 3)
      assert blame |> Blame.step(doc, later, w) |> Blame.runs() == [{3, w}]

      {was, agent} = {{:external, 7}, {agent("s9"), 7}}
      blame = Blame.from_entries([was, agent, agent, {:external, 8}], 4)

      assert blame |> Blame.relabel(7, agent("s9")) |> Blame.runs() ==
               [{3, agent}, {1, {:external, 8}}]
    end

    # BUG-52, in reductions: 3 million for 4,000 commands going up a file with a run for each of its
    # 8,000 lines, and 68 with the runs above each walked and copied.
    test "a command costs the runs between its line and the last one's" do
      blame = 1..8_000 |> Enum.map(&{:external, &1}) |> Blame.from_entries(8_000)
      doc = Doc.new(Enum.map_join(1..8_000, "\n", &"line #{&1}"))

      {docs, _} =
        Enum.map_reduce(7_999..1//-2, doc, fn line, doc ->
          {:ok, later} = Doc.insert(doc, {line, 0}, "x")
          {{doc, later}, later}
        end)

      {reductions, blame} =
        Cost.reductions(fn ->
          Enum.reduce(docs, blame, fn {before, later}, blame ->
            Blame.step(blame, before, later, {:human, nil})
          end)
        end)

      assert Blame.entries(blame, 0, 4) ==
               [{:external, 1}, {:human, nil}, {:external, 3}, {:human, nil}]

      assert reductions < 12_000_000, "#{reductions} reductions"
    end
  end

  describe "a blame taken along two commands" do
    test "has one entry per line, each its last writer's" do
      base = EditorState.new("one\ntwo\n")
      {:ok, c1} = Insert.parse(%{line: 1, col: 0, text: "new\n"})

      {:ok, c2} =
        Replace.parse(%{start_line: 0, start_col: 0, end_line: 0, end_col: 3, text: "ONE"})

      cmds = [Command.put_meta(c1, Meta.human()), Command.put_meta(c2, Meta.new(agent("s9")))]

      {:ok, editor, blame} = BlameReference.replay(base, cmds)
      entries = Blame.entries(blame)
      assert length(entries) == length(EditorState.lines(editor))
      assert Enum.map(entries, &actor/1) == [agent("s9"), :human, nil, nil]
    end
  end

  describe "a buffer's blame follows its history" do
    test "an attested agent hunk marks its lines; a shell write doesn't" do
      buf = start_supervised!({Buffer, text: "a\nb\nc\nd\n"})
      {:reconciled, _} = Reconcile.reconcile(buf, "a\nB-agent\nc\nd\n")
      :attested = attest(buf, "a\nb\nc\nd\n", "a\nB-agent\nc\nd\n")
      {:reconciled, _} = Reconcile.reconcile(buf, "a\nB-agent\nc\nD-sed\n")

      assert [nil, agent("s1"), nil, :external, nil] == actors(buf)
    end

    test "attested first (held): the group lands already marked" do
      buf = start_supervised!({Buffer, text: "a\nb\n"})
      :held = attest(buf, "a\nb\n", "A\nb\n")
      {:reconciled, snap} = Reconcile.reconcile(buf, "A\nb\n")
      assert [{agent_actor, _group}, nil, nil] = snap.blame
      assert agent_actor == agent("s1")
    end

    test "two sessions' hunks keep their own labels" do
      buf = start_supervised!({Buffer, text: "a\nb\nc\n"})
      {:reconciled, _} = Reconcile.reconcile(buf, "A\nb\nc\n")
      :attested = attest(buf, "a\nb\nc\n", "A\nb\nc\n", "one")
      {:reconciled, _} = Reconcile.reconcile(buf, "A\nb\nC\n")
      :attested = attest(buf, "A\nb\nc\n", "A\nb\nC\n", "two")

      assert [agent("one"), nil, agent("two"), nil] == actors(buf)
    end

    test "typing on an agent's line makes it yours; Enter at its end doesn't" do
      buf = start_supervised!({Buffer, text: "a\nb\n"})
      {:reconciled, _} = Reconcile.reconcile(buf, "A\nB\n")
      :attested = attest(buf, "a\nb\n", "A\nB\n")

      type(buf, 0, 1, "\n")
      assert [agent("s1"), :human, agent("s1"), nil] == actors(buf)

      type(buf, 2, 0, "x")
      assert [agent("s1"), :human, :human, nil] == actors(buf)
    end

    test "undo clears an agent hunk's mark; redo restores it" do
      buf = start_supervised!({Buffer, text: "a\nb\n"})
      {:reconciled, _} = Reconcile.reconcile(buf, "a\nB\n")
      :attested = attest(buf, "a\nb\n", "a\nB\n")

      {:ok, _, _} = Buffer.undo(buf)
      assert [nil, nil, nil] == actors(buf)
      {:ok, _, _} = Buffer.redo(buf)
      assert [nil, agent("s1"), nil] == actors(buf)
    end

    test "an attested group's later lines keep its mark as your edits shift them" do
      buf = start_supervised!({Buffer, text: "a\nb\n"})
      {:reconciled, _} = Reconcile.reconcile(buf, "a\nB\n")
      :attested = attest(buf, "a\nb\n", "a\nB\n")
      type(buf, 0, 0, "top\n")
      assert [:human, nil, agent("s1"), nil] == actors(buf)
    end
  end

  property "first_line/2 is where the entries first say yes" do
    writer = tuple({Gen.actor(), integer(1..3)})

    check all(
            entries <- list_of(one_of([constant(nil), writer]), min_length: 1, max_length: 30),
            group <- integer(1..3)
          ) do
      blame = Blame.from_entries(entries, length(entries))

      for yes? <- [&is_nil/1, &match?({_, ^group}, &1), &match?({:human, _}, &1)],
          do: assert(Blame.first_line(blame, yes?) == Enum.find_index(entries, yes?))
    end
  end

  # ADR-0044 §8.2: an attestation relabels its own group's lines and nothing else. Stated without
  # restating `relabel/3`: relabelling a replayed blame gives the blame of replaying the same
  # commands with that group's actors relabelled (`History.attest/3` relies on the two agreeing).
  property "relabel/3 equals replaying with the group's commands relabelled" do
    check all(
            base <- Gen.text(max_lines: 4),
            ops <-
              list_of(
                tuple(
                  {non_negative_integer(), non_negative_integer(), Gen.insertion(), Gen.actor(),
                   one_of([constant(nil), integer(1..3)])}
                ),
                max_length: 30
              ),
            group <- integer(1..3),
            actor <- Gen.actor()
          ) do
      start = EditorState.new(base)
      commands = commands_for(start, ops)
      {:ok, _editor, blame} = BlameReference.replay(start, commands)

      relabelled =
        Enum.map(commands, fn
          %{meta: %Meta{reconcile: %{group: ^group}} = meta} = c ->
            %{c | meta: %{meta | actor: actor}}

          c ->
            c
        end)

      {:ok, _editor, expected} = BlameReference.replay(start, relabelled)
      assert Blame.relabel(blame, group, actor) == expected
      assert Blame.runs(Blame.relabel(blame, group, actor)) == Blame.runs(expected)
    end
  end

  # The history relabels each state it keeps (ADR-0058 §4), and an attestation comes with every
  # write an agent makes: a copy of each blame was 4 MB for 60 states of 2,000 runs.
  test "relabel/3 copies the runs up to the last it changes, and a blame with none is itself" do
    entries = Enum.flat_map(1..1_000, &[{:external, &1}, {:human, nil}, {:human, nil}])
    blame = Blame.from_entries(entries, 3_000)
    assert :erts_debug.same(Blame.relabel(blame, 1_001, agent("s1")), blame)

    relabelled = Blame.relabel(blame, 7, agent("s1"))
    assert Blame.entries(relabelled) == List.replace_at(entries, 18, {agent("s1"), 7})
    # A word for each thing the two hold between them: under 100 more than for one.
    assert :erts_debug.size({blame, relabelled}) < :erts_debug.size(blame) + 100
  end

  # Valid inserts against the document as it evolves: each op's line and column are seeds taken
  # modulo the document then; its group, if any, is stamped as reconcile stamps it.
  defp commands_for(start, ops) do
    {commands, _editor} =
      Enum.reduce(ops, {[], start}, fn {line_seed, col_seed, text, actor, group}, {acc, editor} ->
        lines = EditorState.lines(editor)
        line = rem(line_seed, length(lines))
        col = rem(col_seed, Geex.Text.length(Enum.at(lines, line)) + 1)
        {:ok, cmd} = Insert.parse(%{line: line, col: col, text: text})

        stamp =
          group && %{group: group, before_sha256: "b", before_sha256_lf: nil, sha256: "d"}

        cmd = Command.put_meta(cmd, Meta.new(actor, reconcile: stamp))

        case Geex.Runner.apply_command(cmd, editor) do
          {:ok, next} -> {[cmd | acc], next}
          {:error, _} -> {acc, editor}
        end
      end)

    Enum.reverse(commands)
  end
end
