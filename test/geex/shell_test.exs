defmodule Geex.ShellTest do
  # The runner against real `sh` (ADR-0042): output, exit, env, cwd, the `|` pipe, stopping the
  # whole process group, and a program that wants the alternate screen.
  use ExUnit.Case, async: true

  alias Geex.Shell

  doctest Geex.Shell.Text

  setup do
    dir = Path.join(System.tmp_dir!(), "geex_shell_#{Geex.Fixtures.uniq()}")
    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf(dir) end)
    %{dir: dir}
  end

  # The lines of a `!`, in order, each ended with a newline, and how it ended. The unfinished
  # line each batch carries is shown, not kept: the command's end sends it as a line.
  defp collect(pid, acc \\ []) do
    receive do
      {:geex_shell, ^pid, {:lines, lines, _partial}} -> collect(pid, acc ++ lines)
      {:geex_shell, ^pid, :needs_tty} -> collect(pid, acc ++ ["<needs_tty>"])
      {:geex_shell, ^pid, {:exit, status}} -> {Enum.map_join(acc, &(&1 <> "\n")), status}
    after
      10_000 -> flunk("no exit from the command")
    end
  end

  test "`!`: stdout and stderr together, the exit status, in the directory given", %{dir: dir} do
    {pid, _ref} = Shell.start("pwd; echo out; echo err >&2; exit 3", cwd: dir)
    {out, 3} = collect(pid)
    assert out =~ "#{Path.basename(dir)}\nout\nerr\n"
  end

  test "no terminal: stdin is empty, TERM is dumb, the pagers are cat", %{dir: dir} do
    {pid, _ref} = Shell.start(~s|cat; echo "$TERM $PAGER $GIT_PAGER"; tty|, cwd: dir)
    {out, _status} = collect(pid)
    assert out =~ "dumb cat cat\n"
    assert out =~ "not a tty"
  end

  test "stop/1 ends the whole process group, children too", %{dir: dir} do
    # A sleep started by a child shell of the command's, which says its pid. No KILL in the
    # time the test waits: it would end the group too, so only the TERM to it passes.
    {pid, _ref} =
      Shell.start("sh -c 'sleep 3000 & echo $!; wait' & wait", cwd: dir, grace_ms: 3_600_000)

    assert_receive {:geex_shell, ^pid, {:lines, [sleep], ""}}
    assert sleeping?(sleep)

    Shell.stop(pid)
    {_out, status} = collect(pid)
    assert status == 128 + 15
    Geex.Wait.until(fn -> not sleeping?(sleep) end, "the child's sleep outlived the stop")
  end

  # Whether the process `pid` (a string) is still a `sleep`: asked of that pid alone, not of every
  # process on the machine, and asked until it isn't, not once after a fixed time (BUG-86).
  defp sleeping?(pid) do
    {args, _status} = System.cmd("ps", ["-o", "args=", "-p", pid])
    String.starts_with?(args, "sleep ")
  end

  test "a command that ignores TERM is KILLed, the grace after the TERM", %{dir: dir} do
    {pid, _ref} = Shell.start("trap '' TERM; echo ready; sleep 30", cwd: dir, grace_ms: 100)
    assert_receive {:geex_shell, ^pid, {:lines, ["ready"], ""}}

    Shell.stop(pid)
    {_out, status} = collect(pid)
    assert status == 128 + 9
  end

  describe "a stop before the shell has made its process group (BUG-27)" do
    # The VM knows a command's shell's pid as it forks it; just after the fork the shell ignores
    # TERM, and it makes its own process group only just before its `exec` (`erl_child_setup`).
    # This shell does the same, on cue: it ignores TERM, in its parent's group, until the test
    # makes the file `go`; then it takes TERM again, makes its group (`setsid`) and runs a sleep.
    # Its parent prints its pid, then how it ended.
    @describetag :setsid

    setup %{dir: dir} do
      go = Path.join(dir, "go")

      script = ~S"""
      sh -c 'trap "" TERM; until [ -e "$0" ]; do sleep 0.01; done; trap - TERM; exec setsid sleep 30' "$1" &
      echo "$!"
      wait "$!"
      echo "ended $?"
      """

      args = ["-c", script, "sh", go]
      port = Port.open({:spawn_executable, "/bin/sh"}, [:binary, :exit_status, args: args])
      {:os_pid, parent} = Port.info(port, :os_pid)
      assert_receive {^port, {:data, line}}
      shell = line |> String.trim() |> String.to_integer()

      on_exit(fn ->
        kill = ~s|kill -s KILL -- "-$0" "$0" "-$1" "$1" 2>/dev/null|
        System.cmd("/bin/sh", ["-c", kill, "#{shell}", "#{parent}"])
      end)

      # What the stop watches: a runner that ends only with the test.
      runner = spawn(fn -> receive(do: (:done -> :ok)) end)
      on_exit(fn -> send(runner, :done) end)
      %{go: go, port: port, shell: shell, runner: runner}
    end

    test "its TERM waits for the group, and the KILL counts its grace from the TERM", ctx do
      %{port: port} = ctx
      # Tries enough for ~1,000 s: the 200 a stop has run out ~2 s after it, so a test held off a
      # scheduler that long saw the shell KILLed (BUG-88).
      spawn(fn -> Shell.stopper(ctx.shell, 50, ctx.runner, 100_000) end)

      # No group yet, and TERM ignored: nothing may end the shell. A KILL counted from the stop
      # (50 ms) would, and a TERM tried once would have given up for it. That KILL would come on
      # a clock, the grace's, so only time shows it doesn't: a wait that can't be an event.
      refute_receive {^port, {:data, "ended" <> _}}, 300

      File.write!(ctx.go, "")
      assert_receive {^port, {:data, "ended 143\n"}}
    end

    test "a shell that never makes its group is KILLed once its TERM's tries are spent", ctx do
      %{port: port} = ctx
      spawn(fn -> Shell.stopper(ctx.shell, 50, ctx.runner, 3) end)
      assert_receive {^port, {:data, "ended 137\n"}}
    end
  end

  test "a program that switches to the alternate screen is stopped", %{dir: dir} do
    {pid, _ref} = Shell.start(~S|printf 'x\033[?10'; printf '49h'; sleep 30|, cwd: dir)
    {out, status} = collect(pid)
    assert out =~ "<needs_tty>"
    assert status == 128 + 15
  end

  test "a flood arrives in a few bounded batches, the newest lines kept", %{dir: dir} do
    {pid, _ref} = Shell.start("seq 1 300000", cwd: dir, keep: 100)

    batches =
      Stream.repeatedly(fn ->
        receive do
          {:geex_shell, ^pid, {:lines, lines, _}} -> lines
          {:geex_shell, ^pid, {:exit, 0}} -> :done
        after
          10_000 -> flunk("no exit")
        end
      end)
      |> Enum.take_while(&(&1 != :done))

    assert Enum.all?(batches, &(length(&1) <= 100))
    assert length(batches) < 100
    assert List.last(List.last(batches)) == "300000"
  end

  test "when chunks are passed over, the output's last lines still arrive", %{dir: dir} do
    # `behind: -1`: every chunk counts as behind, as on a loaded machine.
    {pid, _ref} = Shell.start("seq 1 300000", cwd: dir, behind: -1)
    {out, 0} = collect(pid)
    assert String.ends_with?(out, "299999\n300000\n")
  end

  test "`:first`: the first lines kept, in order, none passed over, the command stopped", %{
    dir: dir
  } do
    # `behind: -1` too: keeping the first lines, no chunk may be passed over.
    # `keep: 100` too: keeping the first lines, the newest-kept trimming doesn't apply.
    {pid, _ref} = Shell.start("seq 1 300000", cwd: dir, first: 5000, behind: -1, keep: 100)

    lines =
      Stream.repeatedly(fn ->
        receive do
          {:geex_shell, ^pid, {:lines, lines, _}} -> lines
          {:geex_shell, ^pid, :capped} -> []
          {:geex_shell, ^pid, {:exit, _}} -> :done
        after
          10_000 -> flunk("no exit")
        end
      end)
      |> Enum.take_while(&(&1 != :done))
      |> Enum.concat()

    assert lines == Enum.map(1..5000, &Integer.to_string/1)
  end

  test "`:first` stops the whole process group once the lines came, and says so once", %{
    dir: dir
  } do
    # The lines wait for the sleep's pid in a file, so the cap can't stop the group before the
    # sleep has started, which would pass with nothing to stop.
    command =
      "sh -c 'sleep 3000 & echo $! > sleep.pid; wait' & " <>
        "until [ -s sleep.pid ]; do sleep 0.01; done; seq 1 1000; wait"

    {pid, _ref} = Shell.start(command, cwd: dir, first: 100, grace_ms: 3_600_000)
    msgs = drain_all(pid)
    assert Enum.count(msgs, &(&1 == :capped)) == 1
    assert List.last(msgs) == {:exit, 128 + 15}
    sleep = dir |> Path.join("sleep.pid") |> File.read!() |> String.trim()
    Geex.Wait.until(fn -> not sleeping?(sleep) end, "the child's sleep outlived the cap")
  end

  defp drain_all(pid, acc \\ []) do
    receive do
      {:geex_shell, ^pid, {:exit, _} = e} -> Enum.reverse([e | acc])
      {:geex_shell, ^pid, msg} -> drain_all(pid, [msg | acc])
    after
      10_000 -> flunk("no exit")
    end
  end

  test "`:first` with fewer lines than that: all of them, and no :capped", %{dir: dir} do
    {pid, _ref} = Shell.start("seq 1 10", cwd: dir, first: 5000)
    {out, 0} = collect(pid)
    assert out == Enum.map_join(1..10, &"#{&1}\n")
    refute_received {:geex_shell, ^pid, :capped}
  end

  test "an unfinished line is shown as it stands, and ends as a line", %{dir: dir} do
    # The rest of the line waits for the test to have seen the start: a `sleep 0.3` between them
    # was one flush on a loaded machine (BUG-89). Or for the test's folder to go, as it does when
    # the test fails before its cue: no shell left polling for good (ruby-syntax-verifier's F3).
    command =
      "printf 'half'; until [ -e go ] || [ ! -d '#{dir}' ]; do sleep 0.01; done; printf ' done'"

    {pid, _ref} = Shell.start(command, cwd: dir)
    assert_receive {:geex_shell, ^pid, {:lines, [], "half"}}
    File.write!(Path.join(dir, "go"), "")
    assert {"half done\n", 0} = collect(pid)
  end

  test "`|`: the input on stdin, stdout and stderr apart", %{dir: dir} do
    {pid, _ref} = Shell.start("sort; echo note >&2", cwd: dir, input: "b\na\n")
    assert_receive {:geex_shell, ^pid, {:piped, 0, "a\nb\n", "note\n"}}
  end

  # Measured 2026-10-19: under `yes`, 76–610 chunks wait on an idle machine, level over 10 s;
  # under the full suite's load up to 9,943 before the cap. Without the drop it grew by
  # thousands a second. Then with 16 and 64 busy processes in the VM, sampled every 10 ms: the
  # mailbox peaked at 2,500–6,900, growing with the load, while a drain went unchecked and the
  # runner waited on `sh` to send the TERM; with the cap checked in the drain and the TERM sent
  # from its own process, it peaked at 1,967–2,048 under 16, 64 and 256.
  test "a flood the runner can't keep up with stays bounded", %{dir: dir} do
    sink = spawn(fn -> Process.sleep(:infinity) end)
    {pid, ref} = Shell.start("yes geex", cwd: dir, owner: sink)
    # Should the test fail, no runner flooding on for the rest of the run: its owner, a sink, is
    # unlinked, and nothing else would stop it (ruby-syntax-verifier's F2b). Gone already on a
    # pass, so the kill does nothing then.
    on_exit(fn -> Process.exit(pid, :kill) end)

    # The cap is 2,048, checked at every chunk; the headroom is for the chunks that arrive while
    # the runner handles one. Before the fix, loaded peaks were 1.2–3.4 times the cap.
    bound = 2_048 + 512

    # Looked at until the runner has sent the sink 40 batches (one each `@flush_ms`, about 2 s):
    # as long as the runner's own work takes, not a time of the test's (ADR-0057). And no longer
    # once the bound is broken or the runner is gone, so a runner that doesn't keep the flood
    # bounded fails at once rather than filling the machine's memory (ruby-syntax-verifier's F2).
    Geex.Wait.until(
      fn ->
        with {:message_queue_len, n} <- Process.info(pid, :message_queue_len),
             do: Process.put(:waiting, max(n, Process.get(:waiting, 0)))

        {:message_queue_len, batches} = Process.info(sink, :message_queue_len)
        batches >= 40 or Process.get(:waiting, 0) >= bound or not Process.alive?(pid)
      end,
      "the runner sent the sink fewer than 40 batches"
    )

    # A runner that ended stopped the command past its overflow cap, as a loaded machine can make
    # it do: the mailbox stayed bounded all the same.
    waiting = Process.get(:waiting, 0)
    assert waiting < bound, "chunks waiting, at most: #{waiting}"
    Shell.stop(pid)
    assert_receive {:DOWN, ^ref, :process, ^pid, :normal}
  end

  test "past the cap the command is stopped, and says why", %{dir: dir} do
    {pid, _ref} = Shell.start("yes geex", cwd: dir, overflow: 1)
    on_exit(fn -> Process.exit(pid, :kill) end)
    await_unflooded(pid, &(&1 == :overflow))
    assert {_out, 143} = collect(pid)
  end

  test "`|`: stdout past the cap stops the command", %{dir: dir} do
    {pid, ref} = Shell.start("yes", cwd: dir, input: "", max_piped: 100_000)
    on_exit(fn -> Process.exit(pid, :kill) end)
    await_unflooded(pid, &(&1 == {:piped, 143, :too_big, ""}))
    # Ended by itself, its temp files gone, before the kill could cut that short.
    assert_receive {:DOWN, ^ref, :process, ^pid, :normal}
  end

  # Waits for the runner `pid` to say what `wanted?` takes, and fails as soon as it holds a flood:
  # more chunks waiting, or more output, than a runner that keeps to its caps ever does. A runner
  # that doesn't fills the machine's memory within seconds, long before a wait for the message
  # would end (ruby-syntax-verifier's F2b); the `on_exit` kill then ends it.
  defp await_unflooded(pid, wanted?) do
    Geex.Wait.until(
      fn ->
        receive do
          {:geex_shell, ^pid, msg} ->
            # The last five, newest first: a runner that keeps sending could fill the test's memory.
            Process.put(:said, Enum.take([msg | Process.get(:said, [])], 5))
            wanted?.(msg)
        after
          0 ->
            {chunks, bytes} = holding(pid)

            if chunks > 4_096 or bytes > 64 * 1024 * 1024,
              do: flunk("a flood not stopped: #{chunks} chunks waiting, #{bytes} bytes held")

            false
        end
      end,
      "the runner never said it stopped"
    )
  rescue
    # What it said instead, as `assert_receive` would show the mailbox.
    error in ExUnit.AssertionError ->
      said = :said |> Process.get([]) |> Enum.reverse()
      reraise %{error | message: "#{error.message}; it said: #{inspect(said)}"}, __STACKTRACE__
  end

  # The chunks waiting in `pid`'s mailbox, and the bytes of the binaries it holds.
  defp holding(pid) do
    case Process.info(pid, [:message_queue_len, :binary]) do
      [message_queue_len: chunks, binary: binaries] ->
        {chunks, binaries |> Enum.map(&elem(&1, 1)) |> Enum.sum()}

      nil ->
        {0, 0}
    end
  end

  test "`|`: a failure keeps its status and stderr, and the temp files go", %{dir: dir} do
    before = File.ls!(System.tmp_dir!()) |> Enum.filter(&String.starts_with?(&1, "geex-pipe-"))
    {pid, ref} = Shell.start("echo nope >&2; exit 2", cwd: dir, input: "x")
    assert_receive {:geex_shell, ^pid, {:piped, 2, "", "nope\n"}}
    assert_receive {:DOWN, ^ref, :process, ^pid, :normal}
    left = File.ls!(System.tmp_dir!()) |> Enum.filter(&String.starts_with?(&1, "geex-pipe-"))
    assert left -- before == []
  end
end
