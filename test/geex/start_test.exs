defmodule Geex.StartTest do
  # What geex does with what it was started on (`Geex.open_paths/1`), and the key loop while it has
  # no text to act on (BUG-55, BUG-56). The test stands in for the loop, to see what the start tells
  # it, or for `Geex.CLI`, to see a quit. Uses the global Session, so not async.
  use ExUnit.Case, async: false

  import ExUnit.CaptureLog

  alias Geex.{Buffer, Command, Disk, Fifo, LastSession, Ledger, Loop, Session}
  alias Geex.Loop.{Bindings, Panes, State}

  setup do
    dir = Path.join(System.tmp_dir!(), "geex_start_#{Geex.Fixtures.uniq()}")
    File.mkdir_p!(dir)
    for f <- ["a.txt", "b.txt"], do: File.write!(Path.join(dir, f), "#{f}\n")
    # A file nobody can open, root included: a link to itself.
    File.ln_s!("loop", Path.join(dir, "loop"))

    on_exit(fn ->
      for %{pid: pid} <- Session.buffers(),
          do: DynamicSupervisor.terminate_child(Geex.BufferSupervisor, pid)

      Session.set_active_buffer(nil)
      File.rm_rf(dir)
    end)

    Session.set_active_buffer(nil)
    Session.set_start(dir)
    %{dir: dir}
  end

  defp stand_in_for(name) do
    Process.register(self(), name)
    on_exit(fn -> if Process.whereis(name), do: Process.unregister(name) end)
  end

  test "a file whose name isn't UTF-8 opens, and is saved back to the same name", %{dir: dir} do
    name = <<"caf", 0xE9, ".txt">>
    path = Path.join(dir, name)
    File.write!(path, "a\n")

    Geex.open_paths([path])
    assert [%{pid: pid, path: ^path}] = Session.buffers()
    {:ok, cmd} = Geex.Commands.Insert.parse(%{line: 0, col: 0, text: "x"})
    {:ok, _} = Geex.Dispatch.run(Command.put_meta(cmd, Command.Meta.human()))
    {:ok, _} = Buffer.save(pid)
    assert File.read!(path) == "xa\n"
    {:ok, names} = :file.list_dir_all(dir)
    assert Enum.sort(names -- [name]) == [~c"a.txt", ~c"b.txt", ~c"loop"]
  end

  describe "a file that can't be opened" do
    test "alone: a scratch buffer is shown, and the loop is told which file and why", %{dir: dir} do
      stand_in_for(Loop)
      loop = Path.join(dir, "loop")

      log = capture_log(fn -> Geex.open_paths([loop]) end)
      assert log =~ "[warning] geex: couldn't open #{loop}: {:load_error, :eloop}"

      assert [%{pid: scratch, path: nil}] = Session.buffers()
      assert Session.active_buffer() == {:ok, scratch}
      assert_received {:geex_not_opened, [{^loop, {:load_error, :eloop}}]}
    end

    test "named from the folder it is in, it is told by its whole path", %{dir: dir} do
      stand_in_for(Loop)
      capture_log(fn -> File.cd!(dir, fn -> Geex.open_paths("loop") end) end)
      loop = Path.join(dir, "loop")
      assert_received {:geex_not_opened, [{^loop, _}]}
    end

    test "beside others: they open, in order, the first shown", %{dir: dir} do
      stand_in_for(Loop)
      [a, loop, b] = paths = for f <- ["a.txt", "loop", "b.txt"], do: Path.join(dir, f)

      capture_log(fn -> Geex.open_paths(paths) end)

      assert Enum.map(Session.buffers(), & &1.path) == [a, b]
      assert_received {:geex_open_tabs, pids}
      assert Enum.map(pids, &Geex.Buffer.status(&1).path) == [a, b]
      assert_received {:geex_not_opened, [{^loop, _}]}
    end

    test "in the last session: the rest come back, and it is named", %{dir: dir} do
      [a, b] = paths = for f <- ["a.txt", "b.txt"], do: Path.join(dir, f)
      [pa, pb] = for p <- paths, do: elem(Session.open_file(p), 1)

      Application.put_env(:geex, :sessions_dir, Path.join(dir, "sessions"))
      Application.put_env(:geex, :session_memory, true)

      on_exit(fn ->
        Application.delete_env(:geex, :sessions_dir)
        Application.put_env(:geex, :session_memory, false)
        File.chmod(b, 0o600)
      end)

      panes = %{Panes.new() | panes: %{1 => %{tabs: [Panes.tab(pa), Panes.tab(pb)], at: 1}}}
      path_of = &Geex.Buffer.status(&1).path
      :ok = LastSession.write(dir, LastSession.encode(panes, path_of, nil, nil))
      for p <- [pa, pb], do: DynamicSupervisor.terminate_child(Geex.BufferSupervisor, p)
      File.chmod!(b, 0o000)

      # root reads it whatever its mode: then there is nothing to name.
      if File.read(b) == {:error, :eacces} do
        stand_in_for(Loop)
        capture_log(fn -> Geex.open_paths(dir) end)

        assert Enum.map(Session.buffers(), & &1.path) == [a]

        assert_received {:geex_restore,
                         %{mode: :project, panes: %{panes: %{1 => %{tabs: [tab]}}}}}

        assert path_of.(tab.buffer) == a
        assert_received {:geex_not_opened, [{^b, {:load_error, :eacces}}]}
      end
    end

    test "the status line says it in words", %{dir: dir} do
      state = Loop.new_state(100, 24)
      [a, b] = for f <- ["a.txt", "b.txt"], do: Path.join(dir, f)

      told = fn failed -> elem(Loop.handle_info({:geex_not_opened, failed}, state), 1).notice end
      assert told.([{a, {:load_error, :eacces}}]) == "couldn't open a.txt: permission denied"

      assert told.([{a, {:load_error, :eacces}}, {b, :max_children}]) ==
               "couldn't open a.txt (permission denied), b.txt (too many files are open)"
    end
  end

  describe "while a file is being read" do
    test "the session answers, the loop hears which file, and then all are shown", %{dir: dir} do
      stand_in_for(Loop)
      [a, b] = for f <- ["a.txt", "b.txt"], do: Path.join(dir, f)

      # What starts a buffer, and so reads its file, held still: a file that takes long.
      on_exit(fn -> :sys.resume(Geex.BufferSupervisor) end)
      :ok = :sys.suspend(Geex.BufferSupervisor)
      start = Task.async(fn -> Geex.open_paths([a, b]) end)
      assert_receive {:geex_opening, ^a}
      # It isn't waiting for the file, so neither is a key or a frame, which ask it.
      assert Session.active_buffer() == :error
      refute_received {:geex_open_tabs, _}

      :ok = :sys.resume(Geex.BufferSupervisor)
      assert Task.await(start) == :ok
      assert_received {:geex_opening, ^b}
      assert_received {:geex_open_tabs, [pa, pb]}
      assert_received {:geex_opening, nil}
      assert Enum.map([pa, pb], &Geex.Buffer.status(&1).path) == [a, b]
      assert Session.active_buffer() == {:ok, pa}
    end

    # A quit then doesn't wait for it, so a credit dropped before the ledger had it was lost.
    @tag :capture_log
    test "the spool keeps an agent's credit until the ledger has it", %{dir: dir} do
      path = Path.join(dir, "a.txt")
      opts = [path: path, ledger_dir: Path.join(dir, "ledger")]
      ledger = Ledger.file(opts[:ledger_dir], path)
      spool = Ledger.Spool.file(ledger)

      open = fn ->
        {:ok, buf} = Buffer.start_link(opts)
        Process.unlink(buf)
        buf
      end

      buf = open.()
      {:ok, cmd} = Geex.Commands.Insert.parse(%{line: 0, col: 0, text: "mine "})
      {:ok, _} = Buffer.dispatch(buf, Command.put_meta(cmd, Command.Meta.human()))
      {:ok, _} = Buffer.save(buf)
      GenServer.stop(buf, :shutdown)

      File.write!(path, "an agent's\n")
      told = attested("mine a.txt\n", "an agent's\n")
      File.write!(spool, told)

      held = Fifo.hold!(ledger)
      on_exit(fn -> Fifo.release(ledger) end)
      opening = Task.async(open)
      assert_receive {^held, {:data, "reading\n"}}
      assert Disk.read(spool) == {:ok, told}
      # The agent goes on meanwhile, and the buffer can't answer the payload.
      later = attested("an agent's\n", "more of it\n")
      :ok = Disk.write(spool, [told, later])

      :ok = Fifo.resume(held)
      buf = Task.await(opening)
      assert {:agent, %{session: "s1"}} = List.last(Buffer.history(buf)).meta.actor
      assert File.read!(spool) == later
      GenServer.stop(buf, :shutdown)
    end

    defp attested(before, after_text) do
      JSON.encode!(%{
        "before" => Ledger.Restore.sha256(before),
        "sha256" => Ledger.Restore.sha256(after_text),
        "harness" => "claude-code",
        "session" => "s1"
      }) <> "\n"
    end
  end

  # A start still reading its files, or a session that doesn't answer.
  describe "with no text to act on" do
    setup do
      stand_in_for(Geex.CLI)
      %{state: %{Loop.new_state(100, 24) | tree_shown: false, edits_shown: false}}
    end

    defp key(state, event) do
      assert {:noreply, %State{} = state} = Loop.handle_info({:geex_io, event}, state)
      state
    end

    defp type(state, text),
      do: text |> String.graphemes() |> Enum.reduce(state, &key(&2, {:char, &1}))

    test "every quit key quits", %{state: state} do
      for c <- [?x, ?q, ?c] do
        key(state, {:ctrl, c})
        assert_received :geex_quit, "Ctrl-#{<<c>>} didn't quit"
      end
    end

    test "the command line opens, and opens a file", %{state: state, dir: dir} do
      state |> key({:alt, ?m}) |> type("open a.txt") |> key({:key, :enter})
      assert [%{path: path}] = Session.buffers()
      assert path == Path.join(dir, "a.txt")
    end

    test "another file waits until the start is through, and nothing waits for it", %{
      state: state,
      dir: dir
    } do
      ask = &(&1 |> key({:alt, ?m}) |> type("open a.txt") |> key({:key, :enter}))
      {:noreply, state} = Loop.handle_info({:geex_opening, Path.join(dir, "slow.txt")}, state)

      state = ask.(state)
      assert state.notice == "can't open a.txt yet: still opening slow.txt"
      assert Session.buffers() == []

      {:noreply, state} = Loop.handle_info({:geex_opening, nil}, state)
      assert ask.(state).notice == nil
      assert [%{}] = Session.buffers()
    end

    test "a quit waits less for a file the start is still reading", %{state: state, dir: dir} do
      limit = fn state ->
        arm = [{Geex.StopWatchdog, :arm, 1}]
        quit = fn -> key(state, {:ctrl, ?x}) end
        {[[after: ms]], _} = Geex.Cost.calls([self()], arm, fn :arm, [opts] -> opts end, quit)
        assert_received :geex_quit
        ms
      end

      {:noreply, reading} = Loop.handle_info({:geex_opening, Path.join(dir, "slow.txt")}, state)
      assert limit.(state) == Geex.StopWatchdog.limit_ms()
      assert limit.(reading) == 2_000
    end

    test "Alt+F, Alt+B, Alt+T and Alt+E do what they do from the tree", %{state: state} do
      assert key(state, {:alt, ?f}).minibuffer.mode == :files
      assert key(state, {:alt, ?b}).minibuffer.mode == :palette
      assert key(state, {:alt, ?t}).tree_shown
      assert key(state, {:alt, ?e}).edits_shown
    end

    test "no key stops the loop", %{state: state} do
      typed = [{:char, "a"}, {:paste, "two\nlines"}]
      own = for k <- [:enter, :esc, :tab, :shift_tab, :backspace, :delete], do: {:key, k}
      for event <- Map.keys(Bindings.defaults()) ++ own ++ typed, do: key(state, event)
      assert Session.buffers() == []
    end
  end
end
