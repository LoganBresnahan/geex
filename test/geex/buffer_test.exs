defmodule Geex.BufferTest.Crashing do
  @moduledoc false
  defstruct [:meta]
  def run(_command, _state), do: raise("boom")
end

defmodule Geex.BufferTest do
  use ExUnit.Case, async: true

  alias Geex.Buffer
  alias Geex.Command
  alias Geex.Command.Meta
  alias Geex.Commands.{Delete, Insert}

  defp insert(line, col, text) do
    {:ok, cmd} = Insert.parse(%{line: line, col: col, text: text})
    Command.put_meta(cmd, Meta.human())
  end

  defp delete(line, col, count) do
    {:ok, cmd} = Delete.parse(%{line: line, col: col, count: count})
    Command.put_meta(cmd, Meta.human())
  end

  defp replace(sl, sc, el, ec, text) do
    {:ok, cmd} =
      Geex.Commands.Replace.parse(%{
        start_line: sl,
        start_col: sc,
        end_line: el,
        end_col: ec,
        text: text
      })

    Command.put_meta(cmd, Meta.human())
  end

  setup do
    %{buf: start_supervised!({Buffer, text: ""})}
  end

  test "subscribe/2 notifies on change; unsubscribe/2 stops the notifications", %{buf: buf} do
    {:ok, _v} = Buffer.subscribe(buf, self())
    {:ok, _} = Buffer.dispatch(buf, insert(0, 0, "a"))
    # version + the edit's byte footprint (ADR-0022 optimistic overlay)
    assert_receive {:geex_buffer_change, ^buf, _, %{at: 0, removed: 0, added: 1}}, 500

    :ok = Buffer.unsubscribe(buf, self())
    # A sync round-trip ensures the unsubscribe cast is processed before the next edit.
    _ = Buffer.snapshot(buf)
    {:ok, _} = Buffer.dispatch(buf, insert(0, 1, "b"))
    refute_receive {:geex_buffer_change, ^buf, _, _}, 200
  end

  test "dispatch threads a command into the EditorState and records it with provenance", %{
    buf: buf
  } do
    cmd = insert(0, 0, "hello") |> Command.put_meta(Meta.llm("claude-opus-4-8"))
    assert {:ok, snap} = Buffer.dispatch(buf, cmd)
    assert snap.text == "hello"
    assert snap.version == 1
    assert [recorded] = snap.history
    assert recorded.meta.actor == {:llm, "claude-opus-4-8"}
  end

  test "history preserves order and provenance across multiple dispatches", %{buf: buf} do
    {:ok, _} = Buffer.dispatch(buf, insert(0, 0, "hello"))
    {:ok, _} = Buffer.dispatch(buf, insert(0, 5, " world"))
    {:ok, snap} = Buffer.dispatch(buf, delete(0, 0, 6))

    assert snap.text == "world"
    assert snap.version == 3
    assert Enum.map(snap.history, & &1.__struct__) == [Insert, Insert, Delete]
    assert Enum.all?(snap.history, &(&1.meta.actor == :human))
  end

  test "a failing command leaves state and history unchanged and is not recorded", %{buf: buf} do
    {:ok, _} = Buffer.dispatch(buf, insert(0, 0, "abc"))
    assert {:error, :row_out_of_range} = Buffer.dispatch(buf, insert(9, 0, "x"))

    snap = Buffer.snapshot(buf)
    assert snap.text == "abc"
    assert snap.version == 1
    assert length(snap.history) == 1
  end

  test "read-only query surface: get_text/1, snapshot/1, history/1 (§15b)", %{buf: buf} do
    {:ok, _} = Buffer.dispatch(buf, insert(0, 0, "data"))

    assert Buffer.get_text(buf) == "data"

    snap = Buffer.snapshot(buf)
    assert snap.text == "data"
    assert snap.lines == ["data"]
    assert snap.dirty == true
    assert snap.path == nil

    assert [%Insert{}] = Buffer.history(buf)
  end

  test "seq_text/1 is the snapshot's text and seq, read together; the seq advances on an undo",
       %{buf: buf} do
    {:ok, _} = Buffer.dispatch(buf, insert(0, 0, "data"))
    snap = Buffer.snapshot(buf)
    assert Buffer.seq_text(buf) == {snap.seq, "data"}

    {:ok, _, _} = Buffer.undo(buf)
    assert {seq, ""} = Buffer.seq_text(buf)
    assert seq > snap.seq
  end

  test "a Replace command edits a multi-line range through the dispatcher", %{buf: buf} do
    {:ok, _} = Buffer.dispatch(buf, insert(0, 0, "one\ntwo\nthree"))
    {:ok, snap} = Buffer.dispatch(buf, replace(0, 1, 2, 2, "X\nY"))
    assert snap.text == "oX\nYree"
    assert snap.version == 2

    assert Enum.map(snap.history, & &1.__struct__) == [
             Geex.Commands.Insert,
             Geex.Commands.Replace
           ]
  end

  test "a raising command is contained: buffer stays alive, state + history untouched", %{
    buf: buf
  } do
    {:ok, _} = Buffer.dispatch(buf, insert(0, 0, "ok"))
    assert {:error, {:command_crashed, _}} = Buffer.dispatch(buf, %Geex.BufferTest.Crashing{})
    assert Process.alive?(buf)
    snap = Buffer.snapshot(buf)
    assert snap.text == "ok"
    assert snap.version == 1
  end

  test "a fresh buffer is clean with empty history", %{buf: buf} do
    snap = Buffer.snapshot(buf)
    assert snap.text == ""
    assert snap.version == 0
    assert snap.dirty == false
    assert snap.history == []
  end

  describe "undo/redo (ADR-0031)" do
    test "undo reverts the newest edit and returns the undone command; redo re-applies it", %{
      buf: buf
    } do
      {:ok, _} = Buffer.dispatch(buf, insert(0, 0, "hello"))
      {:ok, _} = Buffer.dispatch(buf, insert(0, 5, " world"))

      assert {:ok, snap, %Insert{col: 5, text: " world"}} = Buffer.undo(buf)
      assert snap.text == "hello"
      assert snap.version == 1
      assert Enum.map(snap.history, & &1.__struct__) == [Insert]

      assert {:ok, snap, %Insert{col: 5, text: " world"}} = Buffer.redo(buf)
      assert snap.text == "hello world"
      assert snap.version == 2
    end

    test "undo on empty history / redo with nothing undone are errors", %{buf: buf} do
      assert {:error, :nothing_to_undo} = Buffer.undo(buf)
      assert {:error, :nothing_to_redo} = Buffer.redo(buf)

      {:ok, _} = Buffer.dispatch(buf, insert(0, 0, "x"))
      assert {:error, :nothing_to_redo} = Buffer.redo(buf)
    end

    test "a fresh edit after an undo clears the redo future", %{buf: buf} do
      {:ok, _} = Buffer.dispatch(buf, insert(0, 0, "a"))
      {:ok, _} = Buffer.dispatch(buf, insert(0, 1, "b"))
      {:ok, _, _} = Buffer.undo(buf)
      {:ok, snap} = Buffer.dispatch(buf, insert(0, 1, "c"))
      assert snap.text == "ac"
      assert {:error, :nothing_to_redo} = Buffer.redo(buf)
    end

    test "undo back to the synced baseline clears the dirty flag" do
      buf = start_supervised!(Supervisor.child_spec({Buffer, text: "base"}, id: :baseline_buf))
      {:ok, snap} = Buffer.dispatch(buf, insert(0, 4, "!"))
      assert snap.dirty == true
      assert {:ok, snap, _} = Buffer.undo(buf)
      assert snap.text == "base"
      assert snap.dirty == false
    end

    test "undo/redo round-trips a mixed Insert/Delete/Replace history (replay-from-base)", %{
      buf: buf
    } do
      {:ok, _} = Buffer.dispatch(buf, insert(0, 0, "one\ntwo\nthree"))
      {:ok, _} = Buffer.dispatch(buf, replace(0, 1, 2, 2, "X\nY"))
      {:ok, s3} = Buffer.dispatch(buf, delete(0, 0, 1))
      assert s3.text == "X\nYree"

      {:ok, u1, %Delete{}} = Buffer.undo(buf)
      assert u1.text == "oX\nYree"
      {:ok, u2, %Geex.Commands.Replace{}} = Buffer.undo(buf)
      assert u2.text == "one\ntwo\nthree"
      {:ok, u3, %Insert{}} = Buffer.undo(buf)
      assert u3.text == ""
      assert u3.version == 0
      assert u3.dirty == false

      {:ok, r1, %Insert{}} = Buffer.redo(buf)
      assert r1.text == "one\ntwo\nthree"
      {:ok, r2, %Geex.Commands.Replace{}} = Buffer.redo(buf)
      assert r2.text == "oX\nYree"
      {:ok, r3, %Delete{}} = Buffer.redo(buf)
      assert r3.text == "X\nYree"
    end

    test "undo emits a byte-footprint change on the monotonic seq (overlays shift, not reset)", %{
      buf: buf
    } do
      {:ok, _} = Buffer.dispatch(buf, insert(0, 0, "a"))
      {:ok, _v} = Buffer.subscribe(buf, self())
      {:ok, _, _} = Buffer.undo(buf)
      # Undo of insert "a" is a delete of 1 byte at offset 0; the seq advanced 1 -> 2 even though
      # version (length history) dropped 1 -> 0 — so the reactor shifts its overlay (ADR-0031).
      assert_receive {:geex_buffer_change, ^buf, 2, %{at: 0, removed: 1, added: 0}}, 500
    end

    test "seq advances monotonically across dispatch/undo/redo while version tracks history length",
         %{buf: buf} do
      {:ok, s1} = Buffer.dispatch(buf, insert(0, 0, "a"))
      assert {s1.version, s1.seq} == {1, 1}
      {:ok, s2} = Buffer.dispatch(buf, insert(0, 1, "b"))
      assert {s2.version, s2.seq} == {2, 2}
      # undo lowers version (fewer applied commands) but seq keeps climbing
      {:ok, u, _} = Buffer.undo(buf)
      assert {u.version, u.seq} == {1, 3}
      {:ok, r, _} = Buffer.redo(buf)
      assert {r.version, r.seq} == {2, 4}
    end
  end

  describe "dispatch_group/2 (ADR-0032)" do
    setup do
      %{buf: start_supervised!({Buffer, text: "a\nb\nc\n"}, id: :group_buf)}
    end

    test "applies every command, records each, notifies once", %{buf: buf} do
      {:ok, _v} = Buffer.subscribe(buf, self())

      assert {:ok, snap} =
               Buffer.dispatch_group(buf, [replace(2, 0, 2, 1, "C"), replace(0, 0, 0, 1, "A")])

      assert snap.text == "A\nb\nC\n"
      assert length(snap.history) == 2
      assert snap.dirty
      assert_receive {:geex_buffer_change, ^buf, _seq, %{}}, 500
      refute_receive {:geex_buffer_change, ^buf, _, _}, 100
    end

    test "is all-or-nothing: a failing command leaves text and history untouched", %{buf: buf} do
      assert {:error, _} =
               Buffer.dispatch_group(buf, [replace(0, 0, 0, 1, "A"), replace(9, 0, 9, 1, "?")])

      assert Buffer.get_text(buf) == "a\nb\nc\n"
      assert Buffer.history(buf) == []
    end

    test "expect_seq refuses a group computed from a stale snapshot", %{buf: buf} do
      seq = Buffer.snapshot(buf).seq
      {:ok, _} = Buffer.dispatch(buf, insert(0, 0, "x"))

      assert Buffer.dispatch_group(buf, [replace(0, 0, 0, 1, "A")], expect_seq: seq) ==
               {:error, :stale}

      assert Buffer.get_text(buf) == "xa\nb\nc\n"
    end

    # `replace-all` (2026-11-13): one command worked out off the key loop, applied only at the
    # change clock it was worked out at.
    test "dispatch/3 with expect_seq: applies at that clock, refuses after a change", %{buf: buf} do
      seq = Buffer.snapshot(buf).seq
      assert {:ok, _} = Buffer.dispatch(buf, insert(0, 0, "x"), expect_seq: seq)
      assert Buffer.dispatch(buf, insert(0, 0, "y"), expect_seq: seq) == {:error, :stale}
      assert Buffer.get_text(buf) == "xa\nb\nc\n"
      assert {:ok, _} = Geex.Dispatch.run_on(buf, insert(0, 0, "z"), expect_seq: seq + 1)
      assert Buffer.get_text(buf) == "zxa\nb\nc\n"
    end

    test "baseline: re-syncs and recomputes dirty; a notice reaches subscribers", %{buf: buf} do
      {:ok, _v} = Buffer.subscribe(buf, self())

      assert {:ok, snap} =
               Buffer.dispatch_group(buf, [replace(0, 0, 0, 1, "A")],
                 baseline: "A\nb\nc\n",
                 notice: "hello"
               )

      refute snap.dirty
      assert snap.synced == "A\nb\nc\n"
      assert_receive {:geex_buffer_notice, ^buf, "hello"}, 500
    end

    test "undo takes the group back as one step, redo puts it all back (ADR-0031)", %{buf: buf} do
      {:ok, _} = Buffer.dispatch_group(buf, [replace(2, 0, 2, 1, "C"), replace(0, 0, 0, 1, "A")])

      # The cursor goes by the step's topmost command.
      assert {:ok, snap, %{start_line: 0}} = Buffer.undo(buf)
      assert {snap.text, snap.step} == {"a\nb\nc\n", 2}
      assert {:error, :nothing_to_undo} = Buffer.undo(buf)

      assert {:ok, snap, %{start_line: 0}} = Buffer.redo(buf)
      assert {snap.text, snap.step} == {"A\nb\nC\n", 2}
      assert {:error, :nothing_to_redo} = Buffer.redo(buf)
    end

    test "a command dispatched alone is a step of one, beside a group", %{buf: buf} do
      {:ok, _} = Buffer.dispatch_group(buf, [replace(2, 0, 2, 1, "C"), replace(0, 0, 0, 1, "A")])
      {:ok, _} = Buffer.dispatch(buf, replace(1, 0, 1, 1, "B"))

      assert {:ok, %{text: "A\nb\nC\n", step: 1}, _} = Buffer.undo(buf)
      assert {:ok, %{text: "a\nb\nc\n", step: 2}, _} = Buffer.undo(buf)
    end
  end
end
