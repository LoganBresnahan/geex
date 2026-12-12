defmodule Geex.SaveUndoPerfTest do
  # mod-verify's review of `save-undo`: a big trimming save was quadratic (one command per line),
  # and a reopen after undoing a big step replayed the document once per undone command. Each
  # costs about one pass over the document, counted in the reductions of the buffer's process
  # (ADR-0057). Each bound has what it costs and what those two cost beside it, 2026-12-12; since
  # ADR-0058 the second takes under a second, which the clock bounds here before let through.
  use ExUnit.Case, async: true

  alias Geex.{Buffer, Cost, Reconcile}

  setup do
    dir = Path.join(System.tmp_dir!(), "geex_save_undo_perf_#{Geex.Fixtures.uniq()}")
    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf(dir) end)
    %{ledger: Path.join(dir, "ledger"), doc: Path.join(dir, "big.txt")}
  end

  defp open(ctx) do
    {:ok, buf} = Buffer.start_link(path: ctx.doc, ledger_dir: ctx.ledger)
    Process.unlink(buf)
    buf
  end

  defp close(buf), do: GenServer.stop(buf, :shutdown)

  # The work `fun` gives the buffer.
  defp work(buf, fun) do
    {_mine, [work], result} = Cost.reductions(fun, [buf])
    {work, result}
  end

  # The work of a buffer just opened: all it has done is open and give its text.
  defp opened(buf) do
    text = Buffer.get_text(buf)
    {:reductions, work} = Process.info(buf, :reductions)
    {work, text}
  end

  test "a trimming save of 20,000 lines, every one trailing, is one pass; so is its reopen",
       ctx do
    text = Enum.map_join(1..20_000, &"line #{&1}  \n")
    File.write!(ctx.doc, text)
    buf = open(ctx)

    {work, {:ok, _}} =
      work(buf, fn -> Buffer.save(buf, trim_trailing_whitespace: true, final_newline: true) end)

    # 2.3 million; a command per line, 240.
    assert work < 15_000_000, "the save cost #{work} reductions"
    assert File.read!(ctx.doc) == Enum.map_join(1..20_000, &"line #{&1}\n")

    # 51,000; a command per line, 4.3 million.
    {work, {:ok, %{step: 1}, _}} = work(buf, fn -> Buffer.undo(buf) end)
    assert work < 500_000, "the undo cost #{work} reductions"
    close(buf)

    # 1.9 million; a command per line, 72.
    buf = open(ctx)
    assert {work, ^text} = opened(buf)
    assert work < 12_000_000, "the reopen cost #{work} reductions"
    close(buf)
  end

  test "a reopen after undoing a step of 1,000 hunks folds the undos into one replay", ctx do
    lines = Enum.map(1..2_000, &"l#{&1}")
    File.write!(ctx.doc, Enum.join(lines, "\n") <> "\n")
    buf = open(ctx)

    # An outside write changing every other line: 1,000 hunks, one step.
    disk =
      lines
      |> Enum.with_index()
      |> Enum.map_join("\n", fn {l, i} -> if rem(i, 2) == 0, do: l <> "!", else: l end)
      |> Kernel.<>("\n")

    File.write!(ctx.doc, disk)
    {:reconciled, _} = Reconcile.reconcile(buf, disk)
    {:ok, %{step: 1000}, _} = Buffer.undo(buf)
    close(buf)

    # 1.4 million; a replay for each command undone, 74.
    buf = open(ctx)
    {work, _text} = opened(buf)
    assert work < 10_000_000, "the reopen cost #{work} reductions"
    assert {:ok, %{step: 1000}, _} = Buffer.redo(buf)
    close(buf)
  end
end
