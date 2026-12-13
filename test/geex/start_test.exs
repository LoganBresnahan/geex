defmodule Geex.StartTest do
  # What geex does with what it was started on (`Geex.open_paths/1`), and the key loop while it has
  # no text to act on (BUG-55, BUG-56). The test stands in for the loop, to see what the start tells
  # it, or for `Geex.CLI`, to see a quit. Uses the global Session, so not async.
  use ExUnit.Case, async: false

  import ExUnit.CaptureLog

  alias Geex.{Buffer, Command, Disk, Fifo, LastSession, Ledger, Loop, Minibuffer, Session}
  alias Geex.Loop.{Bindings, Output, Panes, State}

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

  describe "a directory" do
    test "among files has no tab of its own", %{dir: dir} do
      stand_in_for(Loop)
      [a, b] = for f <- ["a.txt", "b.txt"], do: Path.join(dir, f)

      Geex.open_paths([a, dir, b])
      assert Enum.map(Session.buffers(), & &1.path) == [a, b]
      assert_received {:geex_open_tabs, [_, _]}

      for pid <- children(), do: DynamicSupervisor.terminate_child(Geex.BufferSupervisor, pid)
      Geex.open_paths([dir, b])
      assert Enum.map(Session.buffers(), & &1.path) == [b]
    end

    test "with no file that opens shows one scratch buffer", %{dir: dir} do
      Geex.open_paths([dir, dir])
      assert [%{pid: scratch, path: nil}] = Session.buffers()
      assert Session.active_buffer() == {:ok, scratch}
    end

    test "with as many buffers open as there can be is no crash", %{dir: dir} do
      stand_in_for(Loop)

      on_exit(fn ->
        for pid <- children(), do: DynamicSupervisor.terminate_child(Geex.BufferSupervisor, pid)
      end)

      full = {:error, :max_children}
      assert Enum.find(Stream.repeatedly(&Geex.BufferSupervisor.start_scratch/0), &(&1 == full))

      a = Path.join(dir, "a.txt")
      capture_log(fn -> assert Geex.open_paths([a, dir]) == :ok end)
      assert_received {:geex_not_opened, [{^a, :max_children}]}
    end

    defp children do
      for {_, pid, _, _} <- DynamicSupervisor.which_children(Geex.BufferSupervisor), do: pid
    end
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

      keep_sessions_in(dir)
      on_exit(fn -> File.chmod(b, 0o600) end)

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

    # It was dropped without a word, and the empty session kept in its place 2 s later.
    test "in the last session, with none that does: named, the session left as it was", %{
      dir: dir
    } do
      keep_sessions_in(dir)
      loop = Path.join(dir, "loop")
      panes = %{Panes.new() | panes: %{1 => %{tabs: [Panes.tab(self())], at: 0}}}
      keep = &LastSession.write(dir, LastSession.encode(panes, fn _ -> &1 end, 40, nil))
      :ok = keep.(loop)
      stand_in_for(Loop)

      capture_log(fn -> Geex.open_paths(dir) end)
      assert [%{pid: scratch, path: nil}] = Session.buffers()
      assert Session.active_buffer() == {:ok, scratch}
      assert_received {:geex_not_opened, [{^loop, {:load_error, :eloop}}]}
      assert_received {:geex_restore, %{mode: :unopened, tree_w: 40}}

      # One that has gone since, or is a directory now, has nothing to bring back.
      File.rm!(loop)
      File.mkdir!(Path.join(dir, "folder"))

      for gone <- [loop, Path.join(dir, "folder"), Path.join(dir, "a.txt/in.txt")] do
        :ok = keep.(gone)
        Geex.open_paths(dir)
        assert_received {:geex_restore, %{mode: :project, tree_w: 40}}
        refute_received {:geex_not_opened, _}
        assert Enum.all?(Session.buffers(), &(&1.path == nil)), "#{gone} was opened"
      end
    end

    defp keep_sessions_in(dir) do
      Application.put_env(:geex, :sessions_dir, Path.join(dir, "sessions"))
      Application.put_env(:geex, :session_memory, true)

      on_exit(fn ->
        Application.delete_env(:geex, :sessions_dir)
        Application.put_env(:geex, :session_memory, false)
      end)
    end

    test "the status line says it in words", %{dir: dir} do
      state = Loop.new_state(100, 24)
      [a, b] = for f <- ["a.txt", "b.txt"], do: Path.join(dir, f)

      told = fn failed -> elem(Loop.handle_info({:geex_not_opened, failed}, state), 1).notice end
      assert told.([{a, {:load_error, :eacces}}]) == "couldn't open a.txt: permission denied"

      assert told.([{a, {:load_error, :eacces}}, {b, :max_children}]) ==
               "couldn't open a.txt (permission denied), b.txt (too many files are open)"
    end

    # A long path left no room for why, which is what there is to say.
    test "the line cuts a path's start, not what is said of it", %{dir: dir} do
      {:ok, pid} = Session.open_file(Path.join(dir, "a.txt"))
      long = fn name -> Path.join(["/" | List.duplicate("folder", 20)] ++ [name]) end
      bad = {long.("bad.txt"), {:load_error, :eacces}}

      row = fn w, failed ->
        state = %{Loop.new_state(w, 24) | tree_shown: false, edits_shown: false}
        state = handle(state, {:geex_active_buffer, pid})
        Enum.reduce([{:geex_not_opened, failed}, :repaint], state, &handle(&2, &1))
        screen = Geex.Renderer.current()
        Enum.map_join(0..(w - 1), &Geex.Screen.get_cell(screen, &1, 23).char)
      end

      assert row.(240, [bad]) =~ " a.txt  couldn't open #{elem(bad, 0)}: permission denied "

      assert row.(80, [bad]) ==
               " a.txt  couldn't open …er/folder/folder/folder/folder/bad.txt: permission denied"

      assert row.(100, [bad, {long.("b.txt"), :max_children}]) ==
               " a.txt  couldn't open …folder/bad.txt (permission denied), …r/folder/b.txt " <>
                 "(too many files are open)"

      Loop.new_state(80, 24) |> handle({:geex_active_buffer, pid}) |> key({:char, "x"})

      assert row.(80, [bad]) ==
               " a.txt [+]  couldn't open …older/folder/folder/folder/bad.txt: permission denied"
    end

    # One replaced the other, so about half the starts named the file.
    test "and what a buffer has to say are both said, whichever comes first", %{dir: dir} do
      {:ok, pid} = Session.open_file(Path.join(dir, "a.txt"))
      start = handle(Loop.new_state(100, 24), {:geex_active_buffer, pid})
      loop = {Path.join(dir, "loop"), {:load_error, :eacces}}
      restored = {:geex_buffer_notice, pid, "restored unsaved changes"}
      key = fn state, event -> state |> handle({:geex_io, event}) |> handle(:repaint) end

      # Said of the current buffer it needs no name; one that waits may be shown over another.
      for failed <- [[loop], [loop, loop]],
          {both, then} <- [
            {[{:geex_not_opened, failed}, restored], "a.txt: restored unsaved changes"},
            {[restored, {:geex_not_opened, failed}], "restored unsaved changes"}
          ] do
        state = Enum.reduce(both ++ [:repaint], start, &handle(&2, &1))
        assert state.notice =~ "couldn't open loop"

        shown = key.(state, {:key, :right})
        assert shown.notice == then
        none = key.(shown, {:key, :right})
        assert none.notice == nil
        assert handle(none, restored).notice == "restored unsaved changes"

        # A key with an answer of its own, and what covers the status line, only put it off.
        answered = key.(state, {:alt, ?r})
        assert answered.notice =~ "nothing to revert"
        assert key.(answered, {:key, :right}).notice == then

        for over <- [{:alt, ?m}, {:alt, ?y}] do
          covered = state |> key.(over) |> key.({:char, "x"})
          assert covered.notice == nil
          assert key.(covered, {:key, :esc}).notice == then
        end

        # The settings view says it itself.
        settings = start |> key.({:alt, ?y}) |> handle({:geex_not_opened, failed})
        assert settings.settings.message =~ "couldn't open loop"
      end
    end

    defp handle(state, message), do: elem(Loop.handle_info(message, state), 1)
  end

  describe "while a file is being read" do
    test "the session answers, the loop hears which file, and then all are shown", %{dir: dir} do
      stand_in_for(Loop)
      [a, b] = for f <- ["a.txt", "b.txt"], do: Path.join(dir, f)

      # What starts a buffer, and so reads its file, held still: a file that takes long.
      on_exit(fn -> :sys.resume(Geex.BufferSupervisor) end)
      :ok = :sys.suspend(Geex.BufferSupervisor)
      start = Task.async(fn -> Geex.open_paths([a, b]) end)
      # As the start begins, and as it reads the file.
      for _ <- 1..2, do: assert_receive({:geex_opening, ^a})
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

    # A disk can be as slow to be looked at: for as long as it was, the loop said it had no file, and
    # one opened meanwhile was gone from the tabs once the start was through.
    test "the loop hears of the start before its first look at the disk", %{dir: dir} do
      stand_in_for(Loop)
      each = [{Loop, :opening, 1}, {Disk, :_, :_}]
      in_order = fn name, args -> {System.unique_integer([:monotonic]), name, args} end

      started_on = fn paths ->
        {calls, :ok} = Geex.Cost.calls([self()], each, in_order, fn -> Geex.open_paths(paths) end)
        Enum.sort(calls)
      end

      assert [{_, :opening, [^dir]}, {_, :dir?, [^dir]} | _] = started_on.(dir)
      cwd = File.cwd!()
      assert [{_, :opening, [^cwd]} | _] = started_on.(nil)
    end

    # It ended geex, with a crash dump.
    test "a session that failed meanwhile, and began anew, stops nothing", %{dir: dir} do
      stand_in_for(Loop)
      keep_sessions_in(dir)
      a = Path.join(dir, "a.txt")
      on_exit(fn -> :sys.resume(Geex.BufferSupervisor) end)
      :ok = :sys.suspend(Geex.BufferSupervisor)
      start = Task.async(fn -> Geex.open_paths(a) end)
      for _ <- 1..2, do: assert_receive({:geex_opening, ^a})

      # One that began anew wasn't told where geex was started.
      :sys.replace_state(Session, &%{&1 | dir: nil, root: nil})
      :ok = :sys.resume(Geex.BufferSupervisor)
      assert Task.await(start) == :ok
      assert_received {:geex_open_tabs, [_]}
      assert_received {:geex_restore, %{mode: :sizes}}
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

    test "an open the session doesn't answer in time, or at all, is said", %{state: state} do
      typed = state |> key({:alt, ?m}) |> type("open a.txt")
      in_order = fn name, _args -> {System.unique_integer([:monotonic]), name} end

      for {reason, said} <- [
            timeout: "still opening a.txt",
            killed: "couldn't open a.txt: try again"
          ] do
        session = fail_opens(reason)
        enter = fn -> key(typed, {:key, :enter}) end
        {asked, state} = Geex.Cost.calls([self()], [{Session, :_, :_}], in_order, enter)
        Process.register(session, Session)

        assert state.notice == said
        # The key that waited asks it nothing more, which would be waited for again.
        assert {_, :open_file} = asked |> Enum.sort() |> List.last()
      end
    end

    # A process stands in for the session, and hands on to it all it is asked but to open a file,
    # which ends it with `reason`: `:timeout` is how a call that had no answer in time ends too.
    defp fail_opens(reason) do
      session = Process.whereis(Session)
      on_exit(fn -> if !Process.whereis(Session), do: Process.register(session, Session) end)
      Process.unregister(Session)
      Process.register(spawn(fn -> hand_on(session, reason) end), Session)
      session
    end

    defp hand_on(session, reason) do
      receive do
        {:"$gen_call", _from, {:open_file, _path}} -> exit(reason)
        message -> send(session, message)
      end

      hand_on(session, reason)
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

    # Each would wait for the file being read, the session for it, and the start for the session.
    test "nothing is deleted, renamed, made or replaced until then either", %{
      state: state,
      dir: dir
    } do
      state = put_in(%{state | tree_shown: true, focus: :tree}.tree.index, %{})
      {:noreply, state} = Loop.handle_info({:geex_tree_changed, nil}, state)
      assert_receive {:geex_tree, _pid, _index} = listed
      {:noreply, state} = Loop.handle_info(listed, state)
      assert hd(state.tree.rows).path == "a.txt"

      found = Output.new("search-all", :show, 0) |> Output.add(["a.txt:1:a.txt"], "")
      found = %{found | search: %{query: "txt", mode: :search_all}, status: {:exit, 0}}
      typed = &(&1 |> key({:alt, ?m}) |> type(&2) |> key({:key, :enter}))

      asked = [
        {"delete a.txt", &key(&1, {:char, "d"})},
        {"rename a.txt", &key(&1, {:char, "r"})},
        {"create new.txt", &typed.(&1, "new new.txt")},
        {"create sub", &typed.(&1, "mkdir sub")},
        {"replace", &typed.(%{&1 | output: found}, "replace-all b")}
      ]

      {:noreply, reading} = Loop.handle_info({:geex_opening, Path.join(dir, "slow.txt")}, state)

      for {what, ask} <- asked do
        state = ask.(reading)
        assert state.notice == "can't #{what} yet: still opening slow.txt"
        assert {state.file_ops, state.replace, state.minibuffer.mode} == {%{}, nil, :inactive}

        {:noreply, state} = Loop.handle_info({:geex_opening, nil}, reading)
        state = ask.(state)
        begun? = state.file_ops != %{} or state.replace != nil or state.minibuffer.mode == :ask
        assert begun?, "#{what} didn't begin once the start was through"
      end

      # Nor is a yes to what was asked just before.
      for {op, what} <- [new_parents: "create a.txt", rm: "delete a.txt", rmdir: "delete a.txt"] do
        question = Minibuffer.ask(:confirm, "?")
        asking = %{reading | minibuffer: question, asking: {op, Path.join(dir, "a.txt")}}
        state = key(asking, {:char, "y"})
        assert state.notice == "can't #{what} yet: still opening slow.txt"
        assert {state.file_ops, state.minibuffer.mode} == {%{}, :inactive}
      end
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
