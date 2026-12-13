defmodule Geex.LedgerTest do
  # Each test has its own files and ledger directory, so they run concurrently.
  use ExUnit.Case, async: true
  use ExUnitProperties
  # The damage tests log warnings on purpose.
  @moduletag :capture_log
  doctest Geex.Ledger.Codec
  doctest Geex.Ledger.Spool

  alias Geex.{Buffer, Command, Ledger, Reconcile}
  alias Geex.Command.Meta
  alias Geex.Commands.{Delete, Edit, Insert, Replace}
  alias Geex.Ledger.{Codec, Restore, Spool}

  @agent {:agent, %{harness: "claude-code", session: "s1", turn: "t1", tool_use: "u1"}}

  setup do
    dir = Path.join(System.tmp_dir!(), "geex_ledger_#{Geex.Fixtures.uniq()}")
    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf(dir) end)
    %{dir: dir, ledger: Path.join(dir, "ledger"), doc: Path.join(dir, "doc.txt")}
  end

  defp hex(text), do: Restore.sha256(text)

  defp open(ctx, path \\ nil) do
    path = path || ctx.doc
    {:ok, buf} = Buffer.start_link(path: path, ledger_dir: ctx.ledger)
    Process.unlink(buf)
    buf
  end

  defp close(buf), do: GenServer.stop(buf, :shutdown)

  defp crash(buf) do
    ref = Process.monitor(buf)
    Process.exit(buf, :kill)
    assert_receive {:DOWN, ^ref, _, _, _}
  end

  defp type(buf, line, col, text) do
    {:ok, cmd} = Insert.parse(%{line: line, col: col, text: text})
    {:ok, _} = Buffer.dispatch(buf, Command.put_meta(cmd, Meta.human()))
  end

  defp agent_writes(buf, file, before, after_text) do
    File.write!(file, after_text)
    {:reconciled, _} = Reconcile.reconcile(buf, after_text)

    :attested =
      Buffer.attest(buf, %{
        before: hex(before),
        sha256: hex(after_text),
        harness: "claude-code",
        session: "s1",
        turn: "t1",
        tool_use: "u1"
      })
  end

  defp live(buf), do: :sys.get_state(buf).history
  defp actors(buf), do: Enum.map(Buffer.history(buf), & &1.meta.actor)

  defp ledger_lines(ctx, path \\ nil),
    do: Ledger.file(ctx.ledger, path || ctx.doc) |> File.read!() |> String.split("\n", trim: true)

  describe "the line format" do
    test "every entry round-trips, with every actor, a stamp, an origin and non-UTF-8 bytes" do
      at = ~U[2026-10-15 12:00:00.123456Z]
      raw = <<"caf", 0xE9, "\n">>
      {:ok, ins} = Insert.parse(%{line: 0, col: 0, text: raw})
      {:ok, del} = Delete.parse(%{line: 0, col: 0, count: 2})

      {:ok, rep} =
        Replace.parse(%{start_line: 0, start_col: 0, end_line: 0, end_col: 1, text: "x"})

      {:ok, edit} = Edit.parse(%{"edits" => [%{"search" => "a", "replace" => "b"}]})

      stamp = %{group: 3, before_sha256: hex("a"), before_sha256_lf: nil, sha256: hex("b")}

      commands = [
        Command.put_meta(ins, Meta.new(:human, at: at)),
        Command.put_meta(
          del,
          Meta.new({:llm, "m"}, at: at, prompt_hash: "p", origin: %{turn_id: "t", seq: 2})
        ),
        Command.put_meta(rep, Meta.new(@agent, at: at, reconcile: stamp)),
        Command.put_meta(edit, Meta.new(:external, at: at)),
        # An undo step id rides along (ADR-0031's 2026-11-12 amendment).
        Command.put_meta(ins, %{Meta.new(:human, at: at) | step: 7})
      ]

      entries = [
        {:open, %{path: "/f", base: raw, geex: "0.1.0"}},
        {:open, %{path: "/" <> raw, base: "", geex: "0.1.0"}},
        {:cmd, hd(commands)},
        {:group, commands, :none},
        {:gap, commands, :result},
        {:group, [], raw},
        :undo,
        :redo,
        {:attest, 3, @agent},
        {:sync, hex("x")},
        {:rename, "/g"},
        {:rename, "/" <> raw},
        {:close, %{text_sha256: hex("x"), synced_sha256: hex("y")}},
        {:checkpoint,
         %{
           path: "/f",
           text: raw,
           blame: [nil, {@agent, 3}, {:human, nil}],
           synced: "disk",
           next_group: 4,
           geex: "0.1.0"
         }},
        {:checkpoint,
         %{path: "/f", text: "t", blame: [nil], synced: "t", next_group: 1, geex: "0.1.0"}},
        {:checkpoint,
         %{path: "/" <> raw, text: "", blame: [nil], synced: "", next_group: 1, geex: "0.1.0"}}
      ]

      for entry <- entries do
        line = Codec.encode(entry, at)
        assert String.ends_with?(line, "\n")
        assert Codec.decode(String.trim_trailing(line, "\n")) == {:ok, entry}
      end
    end

    test "rejects other versions, unknown types and garbage" do
      assert {:error, _} = Codec.decode(~s|{"v":2,"t":"undo"}|)
      assert {:error, _} = Codec.decode(~s|{"v":1,"t":"checkpoint"}|)
      assert {:error, _} = Codec.decode("{nope")
    end

    # BUG-47. Nothing a line holds is an empty object, so one put anywhere in it is damage. Read
    # past: when the line was written, an edit block's description, and how a credit by time names
    # its call, which reads as "unknown" so that it stays one (ADR-0032's 2026-11-18 amendment).
    test "an empty object in place of any value is refused" do
      for line <- sample() ++ compacted(sample()),
          value = JSON.decode!(line),
          at <- nodes(value),
          at != ["at"] and List.last(at) not in ["description", "during", "program"] do
        assert {:error, reason} = Codec.decode(JSON.encode!(damage(value, at, %{})))
        assert is_binary(reason), "#{inspect(at)} in #{line}"
      end
    end

    test "a group's id is a whole number from 1" do
      for id <- [0, -1, 1.5, "1"], line <- sample() ++ compacted(sample()) do
        value = JSON.decode!(line)

        for at <- nodes(value), at != [], List.last(at) in ["group", "next_group"] do
          assert {:error, _} = Codec.decode(JSON.encode!(damage(value, at, id)))
        end
      end
    end
  end

  describe "reopening" do
    # The first command typed ended the buffer: its name couldn't be written in the ledger.
    test "a file whose name isn't UTF-8 has a history as any other", ctx do
      path = Path.join(ctx.dir, <<"caf", 0xE9, ".txt">>)
      File.write!(path, "a\n")
      buf = open(ctx, path)
      type(buf, 0, 0, "x")
      {:ok, _} = Buffer.save(buf)
      close(buf)
      assert File.read!(path) == "xa\n"
      assert [%{path: ^path, orphan: false}] = Ledger.list(ctx.ledger)

      buf = open(ctx, path)
      assert actors(buf) == [:human]
      assert {:ok, %{text: "a\n"}, _} = Buffer.undo(buf)
      close(buf)
    end

    # geex 0.9 stopped at a rename or a checkpoint whose path wasn't a string, and what followed it
    # was gone from the history: this geex writes one whatever the name, for the way back.
    test "a path is always a string beside its bytes, for an older geex" do
      path = <<"/d", 0xE9, "/a.txt">>
      checkpoint = %{path: path, text: "", blame: [], synced: "", next_group: 1, geex: "1"}

      for entry <- [
            {:open, %{path: path, base: "", geex: "1"}},
            {:rename, path},
            {:checkpoint, checkpoint}
          ] do
        line = Codec.encode(entry, ~U[2026-12-12 12:00:00Z])
        assert JSON.decode!(line)["path"] == "/d\uFFFD/a.txt"
        assert Codec.decode(line) == {:ok, entry}
      end
    end

    test "a clean close restores history, blame and undo across sessions", ctx do
      File.write!(ctx.doc, "a\nb\n")
      buf = open(ctx)
      type(buf, 0, 0, "x")
      {:ok, _} = Buffer.save(buf)
      agent_writes(buf, ctx.doc, "xa\nb\n", "xa\nB\n")
      before = live(buf)
      close(buf)

      buf = open(ctx)
      assert live(buf) == before
      assert actors(buf) == [:human, @agent]
      assert [{:human, nil}, {@agent, 1}, nil] = Buffer.snapshot(buf).blame

      {:ok, _, _} = Buffer.undo(buf)
      {:ok, snap, _} = Buffer.undo(buf)
      assert snap.text == "a\nb\n"
      close(buf)
    end

    test "unsaved edits survive a crash and come back dirty, with a notice", ctx do
      File.write!(ctx.doc, "a\n")
      buf = open(ctx)
      type(buf, 0, 1, "bc")
      crash(buf)

      buf = open(ctx)
      {:ok, _} = Buffer.subscribe(buf, self())
      assert_receive {:geex_buffer_notice, ^buf, "restored unsaved changes" <> _}
      snap = Buffer.snapshot(buf)
      assert {snap.text, snap.dirty} == {"abc\n", true}
      close(buf)
    end

    test "a crash right after an agent edit reconciled into a clean buffer finds no gap", ctx do
      File.write!(ctx.doc, "a\n")
      buf = open(ctx)
      agent_writes(buf, ctx.doc, "a\n", "A\n")
      before = live(buf)
      crash(buf)

      buf = open(ctx)
      {:ok, _} = Buffer.subscribe(buf, self())
      refute_receive {:geex_buffer_notice, _, _}, 50
      assert live(buf) == before
      refute Buffer.snapshot(buf).dirty
      close(buf)
    end

    test "a change made while geex was closed is recorded as an :external gap", ctx do
      File.write!(ctx.doc, "a\nb\n")
      buf = open(ctx)
      type(buf, 0, 0, "x")
      {:ok, _} = Buffer.save(buf)
      close(buf)
      File.write!(ctx.doc, "xa\nB\n")

      buf = open(ctx)
      {:ok, _} = Buffer.subscribe(buf, self())
      assert_receive {:geex_buffer_notice, ^buf, "the file changed while geex was closed" <> _}
      snap = Buffer.snapshot(buf)
      assert {snap.text, snap.dirty} == {"xa\nB\n", false}
      assert actors(buf) == [:human, :external]
      assert Enum.any?(ledger_lines(ctx), &(&1 =~ ~s|"t":"gap"|))

      # and it is part of the history now: a reopen finds nothing new
      close(buf)
      buf = open(ctx)
      assert actors(buf) == [:human, :external]
      close(buf)
    end

    test "a closed-file change merges with unsaved edits: yours are kept, still dirty", ctx do
      File.write!(ctx.doc, "a\nb\nc\n")
      buf = open(ctx)
      type(buf, 0, 0, "MY-")
      close(buf)
      File.write!(ctx.doc, "a\nb\nDISK\n")

      buf = open(ctx)
      snap = Buffer.snapshot(buf)
      assert {snap.text, snap.dirty} == {"MY-a\nb\nDISK\n", true}
      close(buf)
    end

    test "CRLF, a BOM and no final newline: the saved bytes rejoin with no gap", ctx do
      File.write!(ctx.doc, "﻿one\r\ntwo")
      buf = open(ctx)
      type(buf, 1, 0, "x")
      {:ok, _} = Buffer.save(buf)
      close(buf)

      buf = open(ctx)
      {:ok, _} = Buffer.subscribe(buf, self())
      refute_receive {:geex_buffer_notice, _, _}, 50
      assert actors(buf) == [:human]
      assert Buffer.snapshot(buf).text == "﻿one\r\nxtwo"
      close(buf)
    end

    test "group ids are durable: a new group after a reopen continues the count", ctx do
      File.write!(ctx.doc, "a\n")
      buf = open(ctx)
      agent_writes(buf, ctx.doc, "a\n", "b\n")
      close(buf)

      buf = open(ctx)
      File.write!(ctx.doc, "c\n")
      {:reconciled, snap} = Reconcile.reconcile(buf, "c\n")
      assert Enum.map(snap.history, & &1.meta.reconcile.group) == [1, 2]
      close(buf)
    end
  end

  describe "damage" do
    test "a torn last line is dropped and cut off the file", ctx do
      File.write!(ctx.doc, "a\n")
      buf = open(ctx)
      type(buf, 0, 0, "x")
      close(buf)
      file = Ledger.file(ctx.ledger, ctx.doc)
      good = File.read!(file)
      File.write!(file, ~s|{"v":1,"t":"cmd","cm|, [:append])

      buf = open(ctx)
      assert Buffer.snapshot(buf).text == "xa\n"
      assert File.read!(file) == good
      close(buf)
    end

    test "a corrupt middle line stops replay there; the original is kept aside", ctx do
      File.write!(ctx.doc, "a\n")
      buf = open(ctx)
      type(buf, 0, 0, "1")
      type(buf, 0, 0, "2")
      type(buf, 0, 0, "3")
      close(buf)
      file = Ledger.file(ctx.ledger, ctx.doc)
      [open_line, one, _two, three | rest] = File.read!(file) |> String.split("\n")
      File.write!(file, Enum.join([open_line, one, "garbage", three | rest], "\n"))

      buf = open(ctx)
      assert Buffer.snapshot(buf).text == "1a\n"
      assert [_aside] = Path.wildcard(file <> ".corrupt-*")
      # the usable prefix, then the reopen's verification of it
      assert Enum.map(ledger_lines(ctx), &JSON.decode!(&1)["t"]) == ["open", "cmd", "close"]
      close(buf)
    end

    test "more undos than commands stop replay at the one too many", ctx do
      File.write!(ctx.doc, "a\n")
      buf = open(ctx)
      type(buf, 0, 0, "1")
      {:ok, _, _} = Buffer.undo(buf)
      crash(buf)
      file = Ledger.file(ctx.ledger, ctx.doc)
      undo = List.last(ledger_lines(ctx))
      assert JSON.decode!(undo)["t"] == "undo"
      File.write!(file, undo <> "\n", [:append])

      buf = open(ctx)
      assert Buffer.snapshot(buf).text == "a\n"
      assert {:ok, %{text: "1a\n"}, _} = Buffer.redo(buf)
      assert [_aside] = Path.wildcard(file <> ".corrupt-*")
      close(buf)
    end

    # BUG-47: each of these raised as the file was opened, so it couldn't be.
    test "a value of the wrong type stops replay there, as garbage does", ctx do
      File.write!(ctx.doc, "a\n")
      buf = open(ctx)
      type(buf, 0, 0, "1")
      type(buf, 0, 0, "2")
      crash(buf)
      file = Ledger.file(ctx.ledger, ctx.doc)
      [open_line, one, two] = ledger_lines(ctx)
      at = &put_in(JSON.decode!(two), &1, &2)

      for damaged <- [
            at.(["cmd", "args"], []),
            at.(["cmd", "args"], %{"$b64" => "undo"}),
            at.(["cmd", "args", "text"], %{"$b64" => nil}),
            at.(["cmd", "meta", "at"], 0),
            at.(["cmd", "meta", "reconcile"], 0),
            at.(["cmd", "meta", "reconcile"], %{"before_sha256" => "a", "sha256" => "b"})
          ] do
        File.write!(file, Enum.map([open_line, one, JSON.encode!(damaged)], &[&1, "\n"]))
        buf = open(ctx)
        assert Buffer.snapshot(buf).text == "1a\n"
        assert [aside] = Path.wildcard(file <> ".corrupt-*")
        assert File.read!(aside) =~ JSON.encode!(damaged)
        File.rm!(aside)
        crash(buf)
      end

      # A first line replay can't use: the ledger is set aside, and the file opens as it is on disk.
      no_base = put_in(JSON.decode!(open_line), ["base"], %{"$b64" => nil})
      File.write!(file, [JSON.encode!(no_base), "\n", one, "\n"])
      buf = open(ctx)
      assert Buffer.snapshot(buf).text == "a\n"
      assert [_aside] = Path.wildcard(file <> ".corrupt-*")
      close(buf)
    end

    # A frame names the agent of the cursor's line: a session that wasn't a string took the whole
    # editor down.
    property "whatever a line's JSON becomes, the ledger opens and its history can be read" do
      ledgers = [sample(), compacted(sample())]
      for lines <- ledgers, do: assert({:ok, %{stopped: nil}} = restore(lines))

      check all(
              lines <- member_of(ledgers),
              line <- integer(0..(length(lines) - 1)),
              value = JSON.decode!(Enum.at(lines, line)),
              at <- member_of(nodes(value)),
              damage <- frequency([{1, constant(:gone)}, {5, json()}])
            ) do
        damaged = JSON.encode!(damage(value, at, damage))

        case lines |> List.replace_at(line, damaged) |> restore() do
          {:ok, %{history: history, path: path}} ->
            assert is_binary(path)
            read_all(history)

          {:error, reason} ->
            assert is_binary(reason)
        end
      end
    end

    test "a sync whose hash doesn't match stops at the last verified point", ctx do
      File.write!(ctx.doc, "a\n")
      buf = open(ctx)
      type(buf, 0, 0, "1")
      {:ok, _} = Buffer.save(buf)
      type(buf, 0, 0, "2")
      {:ok, _} = Buffer.save(buf)
      close(buf)
      file = Ledger.file(ctx.ledger, ctx.doc)
      bytes = File.read!(file)
      # tamper with the second save's hash
      second = hex("21a\n")
      File.write!(file, String.replace(bytes, second, String.duplicate("0", 64)))

      buf = open(ctx)
      # back to the first verified save; the disk ("21a") then reads as a later change
      assert actors(buf) == [:human, :external]
      assert Buffer.snapshot(buf).text == "21a\n"
      close(buf)
    end
  end

  # A ledger with every kind of entry in it, and every kind of writer.
  defp sample do
    at = ~U[2026-10-15 12:00:00Z]
    made = fn {:ok, command}, meta -> Command.put_meta(command, meta) end
    stamp = &%{group: &1, before_sha256: hex("a"), before_sha256_lf: nil, sha256: hex("b")}
    {:agent, who} = @agent
    during = {:agent, Map.merge(who, %{user_modified: true, during: "Bash", program: "sed"})}

    replace = fn line, text ->
      Replace.parse(%{start_line: line, start_col: 0, end_line: line, end_col: 1, text: text})
    end

    entries = [
      {:open, %{path: <<"/f", 0xE9>>, base: <<"caf", 0xE9, "\ntwo\nthree">>, geex: "0.9.0"}},
      {:cmd, made.(Insert.parse(%{line: 0, col: 0, text: "x\n"}), Meta.human(at: at))},
      {:group,
       [
         made.(replace.(2, "T"), Meta.new(:external, at: at, reconcile: stamp.(1))),
         made.(replace.(1, "C"), Meta.new(:external, at: at, reconcile: stamp.(1)))
       ], :result},
      {:attest, 1, during},
      {:cmd,
       made.(
         Edit.parse(%{edits: [%{search: "three", replace: "3"}]}),
         Meta.llm("m", at: at, prompt_hash: "p", origin: %{turn_id: "t", seq: 2})
       )},
      :undo,
      :redo,
      {:group, [made.(replace.(0, "y"), Meta.human(at: at, reverts: %{group: 1, scope: :hunk}))],
       :none},
      {:gap,
       [
         made.(
           Delete.parse(%{line: 3, col: 0, count: 1}),
           Meta.new(@agent, at: at, reconcile: Map.put(stamp.(2), :chain, ["u1", nil]))
         )
       ], "disk"},
      {:rename, <<"/g", 0xE9>>}
    ]

    Enum.map(entries, &(&1 |> Codec.encode(at) |> String.trim_trailing("\n")))
  end

  # The same history as a compacted ledger has it: a checkpoint, and its last two commands.
  defp compacted(lines) do
    {:ok, %{history: history, path: path}} = restore(lines)

    for entry <- Geex.Ledger.Compact.entries(history, path, 2, "0.9.0"),
        do: entry |> Codec.encode(~U[2026-10-15 12:00:00Z]) |> String.trim_trailing("\n")
  end

  defp restore(lines), do: lines |> Enum.with_index(1) |> Restore.restore()

  # What geex asks of a history it has: for a frame, a revert, an attestation, a compaction.
  defp read_all(history) do
    entries = Geex.Blame.entries(history.blame)

    for {entry, line} <- Enum.with_index(entries) do
      Geex.Loop.StatusLine.author(entries, line)
      if entry, do: Geex.Theme.agent_colour(Geex.Theme.default(), elem(entry, 0))
      for scope <- [:hunk, :call], do: Geex.Revert.plan(history, line, scope)
    end

    Geex.History.first_line_of(history, "u1")

    for stamp <- Geex.History.attestable_groups(history) do
      Geex.Attest.matches?(%{before: hex("a"), sha256: hex("b")}, stamp)
      Geex.History.unattested?(history, stamp.group)
    end

    for entry <- Geex.Ledger.Compact.entries(history, "/f", 1, "0.9.0"),
        do: Codec.encode(entry, ~U[2026-10-15 12:00:00Z])
  end

  # Any JSON, the words a ledger uses among it.
  defp json do
    words = ~w(human external result undo insert a) ++ ["", "é"]

    keys =
      ~w($b64 path path_b64 agent llm extension text group chain harness session during turn_id) ++
        ~w(seq name args)

    leaf =
      one_of([constant(nil), boolean(), integer(), constant(1.5), member_of(words)])

    tree(leaf, fn inner ->
      one_of([
        list_of(inner, max_length: 3),
        map_of(member_of(keys), inner, max_length: 3)
      ])
    end)
  end

  # The path to every value in `json`, the whole of it first.
  defp nodes(json, at \\ [])
  defp nodes(%{} = map, at), do: [at | Enum.flat_map(map, fn {k, v} -> nodes(v, at ++ [k]) end)]

  defp nodes(list, at) when is_list(list),
    do: [at | list |> Enum.with_index() |> Enum.flat_map(fn {v, i} -> nodes(v, at ++ [i]) end)]

  defp nodes(_leaf, at), do: [at]

  # `json` with the value at that path another, or gone.
  defp damage(_json, [], :gone), do: nil
  defp damage(_json, [], value), do: value
  defp damage(%{} = map, [key], :gone), do: Map.delete(map, key)
  defp damage(%{} = map, [key | at], value), do: Map.update!(map, key, &damage(&1, at, value))
  defp damage(list, [i], :gone), do: List.delete_at(list, i)
  defp damage(list, [i | at], value), do: List.update_at(list, i, &damage(&1, at, value))

  # BUG-46: a buffer refuses such a row now, but a ledger from before may hold a command that
  # counted one from the end, and it must make what it made (invariant 3).
  test "a command recorded on a row before the first replays as it did", ctx do
    File.write!(ctx.doc, "a\nb")
    File.mkdir_p!(ctx.ledger)
    {:ok, insert} = Insert.parse(%{line: -1, col: 0, text: "Z"})

    {:ok, replace} =
      Replace.parse(%{start_line: -1, start_col: 0, end_line: -1, end_col: 1, text: "Y"})

    entries = [
      {:open, %{path: ctx.doc, base: "a\nb", geex: "0.9.0"}},
      {:cmd, Command.put_meta(insert, Meta.human())},
      {:cmd, Command.put_meta(replace, Meta.human())}
    ]

    lines = Enum.map(entries, &Codec.encode(&1, DateTime.utc_now()))
    File.write!(Ledger.file(ctx.ledger, ctx.doc), lines)

    buf = open(ctx)
    assert Buffer.snapshot(buf).text == "Zb\nYb\na\nZb"
    assert {:ok, %{text: "a\nZb"}, _} = Buffer.undo(buf)
    close(buf)
  end

  describe "the file and its lock" do
    test "nothing is written for a buffer that never changes", ctx do
      File.write!(ctx.doc, "a\n")
      buf = open(ctx)
      close(buf)
      assert File.ls!(ctx.ledger) == []
    end

    test "0600 files in a 0700 directory", ctx do
      buf = open(ctx)
      type(buf, 0, 0, "x")
      close(buf)
      assert File.stat!(ctx.ledger).mode |> Bitwise.band(0o777) == 0o700
      assert File.stat!(Ledger.file(ctx.ledger, ctx.doc)).mode |> Bitwise.band(0o777) == 0o600
    end

    test "a second buffer on the same file doesn't record, and says so", ctx do
      first = open(ctx)
      second = open(ctx)
      {:ok, _} = Buffer.subscribe(second, self())
      assert_receive {:geex_buffer_notice, ^second, "another geex is recording" <> _}

      type(second, 0, 0, "ignored")
      type(first, 0, 0, "kept")
      close(second)
      close(first)

      buf = open(ctx)
      assert Buffer.snapshot(buf).text == "kept"
      close(buf)
    end

    test "a stale lock (its owner is gone) is taken over", ctx do
      File.mkdir_p!(ctx.ledger)
      {dead, 0} = System.cmd("sh", ["-c", "echo $$"])
      lock = String.replace_suffix(Ledger.file(ctx.ledger, ctx.doc), ".jsonl", ".lock")
      File.write!(lock, String.trim(dead) <> " <0.1.0>")

      buf = open(ctx)
      type(buf, 0, 0, "x")
      close(buf)
      assert File.exists?(Ledger.file(ctx.ledger, ctx.doc))
      refute File.exists?(lock)
    end

    test "a rename moves the ledger to the new path", ctx do
      File.write!(ctx.doc, "a\n")
      buf = open(ctx)
      type(buf, 0, 0, "x")
      moved = Path.join(ctx.dir, "moved.txt")
      :ok = Buffer.rename(buf, moved)
      type(buf, 0, 0, "y")
      {:ok, _} = Buffer.save(buf)
      close(buf)

      refute File.exists?(Ledger.file(ctx.ledger, ctx.doc))
      buf = open(ctx, moved)
      assert actors(buf) == [:human, :human]
      assert Buffer.snapshot(buf).text == "yxa\n"
      close(buf)
    end
  end

  describe "reopening after a crash" do
    test "the restored state is verified at once with a close entry", ctx do
      File.write!(ctx.doc, "a\n")
      buf = open(ctx)
      type(buf, 0, 0, "x")
      crash(buf)
      refute List.last(ledger_lines(ctx)) =~ ~s|"t":"close"|

      buf = open(ctx)
      assert List.last(ledger_lines(ctx)) =~ ~s|"t":"close"|
      close(buf)
    end
  end

  describe "Spool.chain/3, the rule itself" do
    defp e(before, after_text, session, tool_use),
      do: %{
        before: hex(before),
        sha256: hex(after_text),
        harness: "claude-code",
        session: session,
        turn: nil,
        tool_use: tool_use
      }

    test "a spooled created file starts from the empty text; one with neither is skipped", ctx do
      ledger_file = Path.join(ctx.dir, "k.jsonl")
      base = %{"v" => 1, "path" => "/f", "harness" => "claude-code", "session" => "s"}

      lines = [
        Map.merge(base, %{"created" => true, "sha256" => hex("new\n")}),
        Map.merge(base, %{"sha256" => hex("x")})
      ]

      File.write!(Spool.file(ledger_file), Enum.map_join(lines, "\n", &JSON.encode!/1))
      assert [%{before: before, sha256: sha}] = Spool.read(ledger_file)
      assert {before, sha} == {hex(""), hex("new\n")}

      assert {:ok, {:agent, %{session: "s"}}, [nil]} =
               Spool.chain(Spool.read(ledger_file), "", "new\n")
    end

    test "a chain restarts from the last known content; mixed sessions never link" do
      round_trip = [e("a", "b", "x", "u1"), e("b", "a", "x", "u2")]

      assert {:ok, {:agent, %{session: "y"}}, ["u3"]} =
               Spool.chain(round_trip ++ [e("a", "c", "y", "u3")], "a", "c")

      # the round trip and a continuation by the same session is one longer chain
      assert {:ok, {:agent, %{session: "x"}}, ["u1", "u2", "u4"]} =
               Spool.chain(round_trip ++ [e("a", "c", "x", "u4")], "a", "c")

      assert Spool.chain([e("a", "b", "x", "u1"), e("b", "c", "y", "u2")], "a", "c") == :none
    end

    test "time order matters; a no-op write is skipped; duplicates link once" do
      assert Spool.chain([e("b", "c", "x", "u2"), e("a", "b", "x", "u1")], "a", "c") == :none

      assert {:ok, _, ["u1"]} =
               Spool.chain([e("a", "a", "x", "u0"), e("a", "b", "x", "u1")], "a", "b")

      twice = [e("a", "b", "x", "u1"), e("b", "c", "x", "u2")]
      assert {:ok, _, ["u1", "u2"]} = Spool.chain(twice ++ twice, "a", "c")
    end
  end

  describe "the spool: credit for edits made while the file wasn't open (ADR-0033 F)" do
    defp spool(ctx, entries) do
      lines =
        Enum.map(entries, fn {before, after_text, session, tool_use} ->
          JSON.encode!(%{
            "v" => 1,
            "path" => ctx.doc,
            "before" => hex(before),
            "sha256" => hex(after_text),
            "harness" => "claude-code",
            "session" => session,
            "turn" => "t-" <> tool_use,
            "tool_use" => tool_use,
            "at" => "2026-10-15T12:00:00Z"
          }) <> "\n"
        end)

      File.write!(Spool.file(Ledger.file(ctx.ledger, ctx.doc)), lines)
    end

    defp saved_and_closed(ctx, text) do
      File.write!(ctx.doc, text)
      buf = open(ctx)
      type(buf, 0, 0, "0")
      {:ok, _} = Buffer.save(buf)
      close(buf)
      "0" <> text
    end

    test "one spooled write that explains the change is credited", ctx do
      base = saved_and_closed(ctx, "a\nb\n")
      File.write!(ctx.doc, "0a\nB\n")
      spool(ctx, [{base, "0a\nB\n", "s1", "u1"}])

      buf = open(ctx)
      {:ok, _} = Buffer.subscribe(buf, self())
      assert_receive {:geex_buffer_notice, ^buf, notice}
      assert notice =~ "credited to claude-code/s1 (1 edit)"

      [_typed, gap] = Buffer.history(buf)

      assert gap.meta.actor ==
               {:agent, %{harness: "claude-code", session: "s1", turn: "t-u1", tool_use: "u1"}}

      assert gap.meta.reconcile.chain == ["u1"]
      refute File.exists?(Spool.file(Ledger.file(ctx.ledger, ctx.doc)))
      close(buf)

      # the credit is in the ledger: a reopen keeps it
      buf = open(ctx)
      assert {:agent, %{session: "s1"}} = List.last(Buffer.history(buf)).meta.actor
      close(buf)
    end

    test "a same-session chain is credited to that session, last write's ids", ctx do
      base = saved_and_closed(ctx, "a\n")
      File.write!(ctx.doc, "0a\nb\nc\n")

      spool(ctx, [
        {base, "0a\nb\n", "s1", "u1"},
        {"unrelated", "noise", "s1", "u9"},
        {"0a\nb\n", "0a\nb\nc\n", "s1", "u2"}
      ])

      buf = open(ctx)
      gap = List.last(Buffer.history(buf))
      assert {:agent, %{session: "s1", tool_use: "u2", turn: "t-u2"}} = gap.meta.actor
      assert gap.meta.reconcile.chain == ["u1", "u2"]
      close(buf)
    end

    test "one session's round trip doesn't stop another session's write being credited", ctx do
      base = saved_and_closed(ctx, "a\n")
      File.write!(ctx.doc, "0a\nY\n")

      spool(ctx, [
        {base, "0a\nX\n", "s1", "u1"},
        {"0a\nX\n", base, "s1", "u2"},
        {base, "0a\nY\n", "s2", "u3"}
      ])

      buf = open(ctx)
      gap = List.last(Buffer.history(buf))
      assert {:agent, %{session: "s2", tool_use: "u3"}} = gap.meta.actor
      assert gap.meta.reconcile.chain == ["u3"]
      close(buf)
    end

    test "a chain across two sessions, or with a missing link, stays :external", ctx do
      base = saved_and_closed(ctx, "a\n")
      File.write!(ctx.doc, "0a\nb\nc\n")
      spool(ctx, [{base, "0a\nb\n", "s1", "u1"}, {"0a\nb\n", "0a\nb\nc\n", "s2", "u2"}])

      buf = open(ctx)
      assert List.last(Buffer.history(buf)).meta.actor == :external
      refute File.exists?(Spool.file(Ledger.file(ctx.ledger, ctx.doc)))
      close(buf)

      File.write!(ctx.doc, "0a\nb\nc\nd\n")
      spool(ctx, [{"0a\nb\nc\nZZZ\n", "0a\nb\nc\nd\n", "s1", "u3"}])
      buf = open(ctx)
      assert List.last(Buffer.history(buf)).meta.actor == :external
      close(buf)
    end

    # As a geex stopped between the two leaves them: the credit in the ledger, the spool not dropped.
    test "read again after its credit was recorded, it credits nothing twice", ctx do
      base = saved_and_closed(ctx, "a\n")
      File.write!(ctx.doc, "0a\nB\n")
      spool(ctx, [{base, "0a\nB\n", "s1", "u1"}])
      buf = open(ctx)
      credited = Buffer.history(buf)
      crash(buf)
      spool(ctx, [{base, "0a\nB\n", "s1", "u1"}])

      buf = open(ctx)
      assert Buffer.history(buf) == credited
      refute File.exists?(Spool.file(Ledger.file(ctx.ledger, ctx.doc)))
      crash(buf)

      # Nor does it credit what came after to the same session.
      spool(ctx, [{base, "0a\nB\n", "s1", "u1"}])
      File.write!(ctx.doc, "0a\nC\n")
      buf = open(ctx)
      assert List.last(Buffer.history(buf)).meta.actor == :external
      close(buf)
    end

    # The payload spools what a buffer still replaying its history doesn't answer.
    test "what was added since it was read stays in it", ctx do
      ledger = Ledger.file(ctx.ledger, ctx.doc)
      file = Spool.file(ledger)
      saved_and_closed(ctx, "a\n")
      spool(ctx, [{"a\n", "b\n", "s1", "u1"}])
      {read, first} = {Spool.read(ledger), File.read!(file)}
      spool(ctx, [{"b\n", "c\n", "s1", "u2"}])
      added = File.read!(file)
      File.write!(file, [first, "no attestation\n", added])

      :ok = Spool.discard(ledger, read)
      assert File.read!(file) == added
      :ok = Spool.discard(ledger, Spool.read(ledger))
      refute File.exists?(file)
    end

    test "a credit the ledger couldn't record is still there for the next open", ctx do
      base = saved_and_closed(ctx, "a\n")
      File.write!(ctx.doc, "0a\nB\n")
      spool(ctx, [{base, "0a\nB\n", "s1", "u1"}])
      ledger = Ledger.file(ctx.ledger, ctx.doc)
      File.chmod!(ledger, 0o400)

      # root writes it whatever its mode: then it is recorded the first time.
      if File.write(ledger, "", [:append]) == {:error, :eacces} do
        close(open(ctx))
        File.chmod!(ledger, 0o600)
        buf = open(ctx)
        assert {:agent, %{session: "s1"}} = List.last(Buffer.history(buf)).meta.actor
        close(buf)
      end
    end

    test "a CRLF file's single write matches through the \\r\\n-as-\\n before", ctx do
      base = saved_and_closed(ctx, "a\r\nb\r\n")
      File.write!(ctx.doc, "0a\r\nB\r\n")
      spool(ctx, [{String.replace(base, "\r\n", "\n"), "0a\r\nB\r\n", "s1", "u1"}])

      buf = open(ctx)
      assert {:agent, %{session: "s1"}} = List.last(Buffer.history(buf)).meta.actor
      close(buf)
    end
  end

  # ADR-0031's 2026-11-12 amendment: a step is written one entry per command, and restore keeps
  # the steps, so a reopened file still undoes a group in one press.
  describe "undo by step" do
    test "a reopened file undoes an outside write's hunks in one step", ctx do
      File.write!(ctx.doc, "1\n2\n3\n")
      buf = open(ctx)
      File.write!(ctx.doc, "ONE\n2\nTHREE\n")
      {:reconciled, _} = Reconcile.reconcile(buf, "ONE\n2\nTHREE\n")
      {:ok, %{step: 2}, _} = Buffer.undo(buf)
      {:ok, %{step: 2}, _} = Buffer.redo(buf)
      before = live(buf)
      close(buf)

      # Two undo and two redo entries, one per command.
      kinds = ledger_lines(ctx) |> Enum.map(&Jason.decode!(&1)["t"])
      assert Enum.count(kinds, &(&1 == "undo")) == 2
      assert Enum.count(kinds, &(&1 == "redo")) == 2

      buf = open(ctx)
      assert live(buf) == before
      assert {:ok, %{text: "1\n2\n3\n", step: 2}, _} = Buffer.undo(buf)
      close(buf)
    end

    test "a trimming save replays from the ledger, its trims and newline one step (ADR-0054)",
         ctx do
      File.write!(ctx.doc, "a  \nb\t\nc ")
      buf = open(ctx)

      {:ok, _} =
        Buffer.save(buf, trim_trailing_whitespace: true, final_newline: true)

      assert File.read!(ctx.doc) == "a\nb\nc\n"
      before = live(buf)
      close(buf)

      buf = open(ctx)
      assert live(buf) == before
      # The trim is one replace, the newline one insert: a step of two.
      assert {:ok, %{text: "a  \nb\t\nc ", step: 2}, _} = Buffer.undo(buf)
      close(buf)
    end

    test "a ledger written before steps replays as it did, its groups undoing by step", ctx do
      File.write!(ctx.doc, "1\n2\n3\n")
      buf = open(ctx)
      File.write!(ctx.doc, "ONE\n2\nTHREE\n")
      {:reconciled, _} = Reconcile.reconcile(buf, "ONE\n2\nTHREE\n")
      close(buf)

      # Strip every step, as an older geex wrote it, and add one single undo, as it could.
      file = Ledger.file(ctx.ledger, ctx.doc)

      lines =
        file
        |> File.read!()
        |> String.split("\n", trim: true)
        |> Enum.map(fn line ->
          line |> Jason.decode!() |> strip_steps() |> Jason.encode!()
        end)

      refute Enum.any?(lines, &String.contains?(&1, "\"step\""))
      # The close entry's hashes are of the text before this undo: drop it, as a crash would.
      {_close, rest} = List.pop_at(lines, -1)

      undo =
        Jason.encode!(%{"v" => 1, "t" => "undo", "at" => DateTime.to_iso8601(DateTime.utc_now())})

      File.write!(file, Enum.join(rest ++ [undo], "\n") <> "\n")

      {:ok, restored} = Ledger.load(%{Ledger.new(ctx.ledger, ctx.doc) | locked: true})
      assert restored.stopped == nil
      # The one undo took back one hunk, as it always did.
      assert Geex.History.text(restored.history) in ["1\n2\nTHREE\n", "ONE\n2\n3\n"]
      assert length(restored.history.redo) == 1

      # Its commands were stamped one step as the group replayed: the rest goes in one undo.
      {:ok, h, [_]} = Geex.History.undo_step(restored.history)
      assert Geex.History.text(h) == "1\n2\n3\n"
    end
  end

  defp strip_steps(%{} = map),
    do: map |> Map.delete("step") |> Map.new(fn {k, v} -> {k, strip_steps(v)} end)

  defp strip_steps(list) when is_list(list), do: Enum.map(list, &strip_steps/1)
  defp strip_steps(other), do: other

  # ADR-0033 §3: restoring the ledger yields the history value the live buffer had.
  test "after random edits, undos, redos, outside writes, credits and saves, restore == live",
       ctx do
    :rand.seed(:exsss, {7, 8, 9})
    File.write!(ctx.doc, "one\ntwo\nthree\n")
    buf = open(ctx)

    for _ <- 1..150 do
      text = Buffer.get_text(buf)
      lines = String.split(text, "\n")

      case :rand.uniform(7) do
        1 ->
          Buffer.undo(buf)

        2 ->
          Buffer.redo(buf)

        3 ->
          {:ok, _} = Buffer.save(buf)

        4 ->
          line = :rand.uniform(length(lines)) - 1
          disk = lines |> List.replace_at(line, "disk#{:rand.uniform(99)}") |> Enum.join("\n")
          File.write!(ctx.doc, disk)
          Reconcile.reconcile(buf, disk)
          synced = Buffer.snapshot(buf).synced

          Buffer.attest(buf, %{
            before: hex(text),
            sha256: hex(synced),
            harness: "claude-code",
            session: "s#{:rand.uniform(3)}",
            turn: nil,
            tool_use: nil
          })

        _ ->
          line = :rand.uniform(length(lines)) - 1
          type(buf, line, 0, Enum.random(["x", "\n", "y\nz"]))
      end
    end

    before = live(buf)
    close(buf)
    {:ok, restored} = Ledger.load(%{Ledger.new(ctx.ledger, ctx.doc) | locked: true})
    assert restored.stopped == nil
    assert restored.history == before
  end
end
