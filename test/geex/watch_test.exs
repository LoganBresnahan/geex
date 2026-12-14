defmodule Geex.WatchTest do
  # A file watch (`Geex.Watch`): `inotifywait` under a shell of geex's own that ends when it does
  # (BUG-34), its stderr going to the log the terminal UI names (BUG-30), and put in place again when it
  # ended or its folder is another. Not async: a watch's processes are found by the folder they name, and
  # one test ends the looker.
  use ExUnit.Case, async: false
  @moduletag :capture_log

  import ExUnit.CaptureLog
  alias Geex.Watch.Looker

  doctest Geex.Watch

  setup do
    dir = Path.join(System.tmp_dir!(), "geex_watch_#{Geex.Fixtures.uniq()}")
    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf(dir) end)
    %{dir: dir}
  end

  test "without inotifywait no watch starts, and the log says why" do
    log =
      capture_log(fn ->
        assert :ignore = Geex.Watch.start_link([System.tmp_dir!()], inotifywait: "inotifywait-no")
      end)

    assert log =~ "geex watch: no inotifywait"
  end

  # BUG-81: a watch that ended went on being dead, for the tree after three times, for a file at once.
  test "an inotifywait that ends is started again, however often, and the log says why once",
       %{dir: dir} do
    mine = Path.join(dir, "mine")

    File.write!(mine, ~S"""
    #!/bin/sh
    echo run >> "$(dirname "$0")/runs"
    if [ -e "$(dirname "$0")/limit" ]; then echo 'upper limit reached!' >&2; exit 3; fi
    echo 'Setting up watches.' >&2
    echo 'Watches established.' >&2
    exec sleep 1000
    """)

    File.chmod!(mine, 0o755)
    [limit, runs] = for name <- ~w(limit runs), do: Path.join(dir, name)
    File.write!(limit, "")

    log =
      capture_log(fn ->
        {:ok, watch} = Geex.Watch.start_link([dir], inotifywait: mine, log: nil)
        for n <- 1..7, do: watch |> ended(n) |> over(watch)
        timer = ended(watch, 8)
        File.rm!(limit)
        refute_received {:file_event, ^watch, _}
        over(timer, watch)
        assert_receive {:file_event, ^watch, :ready}
        # The first, and one after each end.
        assert File.read!(runs) == String.duplicate("run\n", 9)

        # It was in place, so when another folder comes there, the next end is the first in a row.
        send(watch, {:geex_other, [dir]})
        assert_receive {:file_event, ^watch, :ready}
        assert :sys.get_state(watch).ends == 0

        # And when it can't be put in place again, that it was there long isn't said of each try.
        File.write!(limit, "")
        since = System.monotonic_time(:millisecond) - :timer.hours(1)
        %{running: port} = :sys.replace_state(watch, &%{&1 | since: since})
        send(watch, {port, {:exit_status, 3}})
        for n <- 1..3, do: watch |> ended(n) |> over(watch)
        GenServer.stop(watch)
      end)

    assert [_, said] = String.split(log, "geex watch: can't watch")
    assert said =~ "status 3"
    assert said =~ "upper limit reached!"
  end

  # Ends in a row make the wait longer, up to a minute, and only a watch that was in place ends the row.
  test "another folder at its path, before the watch is in place, ends no row", %{dir: dir} do
    mine = Path.join(dir, "mine")
    File.write!(mine, "#!/bin/sh\nexec sleep 1000\n")
    File.chmod!(mine, 0o755)
    {:ok, watch} = Geex.Watch.start_link([dir], inotifywait: mine, log: nil)
    Geex.Wait.until(fn -> :sys.get_state(watch).running end)
    :sys.replace_state(watch, &%{&1 | ends: 3})
    send(watch, {:geex_other, [dir]})
    assert_receive {:file_event, ^watch, {^dir, [:gone]}}
    assert :sys.get_state(watch).ends == 3
    GenServer.stop(watch)
  end

  # The timer of the wait after the `n`th end in a row.
  defp ended(watch, n) do
    waiting = fn ->
      with %{ends: ^n, again: timer} <- :sys.get_state(watch), do: timer, else: (_ -> nil)
    end

    timer = Geex.Wait.until(waiting, "end #{n} didn't come")
    assert :erlang.read_timer(timer) in 0..Geex.Watch.wait_ms(n)
    timer
  end

  # That wait is over now.
  defp over(timer, watch), do: send(watch, {:timeout, timer, :again})

  # The `file_system` library's own variable for it, read first there too.
  describe "FILESYSTEM_FSINOTIFY_EXECUTABLE_FILE" do
    setup do
      name = "FILESYSTEM_FSINOTIFY_EXECUTABLE_FILE"
      was = System.get_env(name)

      on_exit(fn ->
        if was, do: System.put_env(name, was), else: System.delete_env(name)
      end)

      %{name: name}
    end

    test "names the inotifywait to run", %{name: name, dir: dir} do
      # One that reports a single event for the folder it is given last, and ends.
      mine = Path.join(dir, "my inotifywait")

      File.write!(mine, ~S"""
      #!/bin/sh
      for last; do :; done
      printf '%s/\001CREATE\001mine\n' "$last"
      """)

      File.chmod!(mine, 0o755)
      System.put_env(name, mine)

      {:ok, watch} = Geex.Watch.start_link([dir], log: nil)
      path = Path.join(dir, "mine")
      assert_receive {:file_event, ^watch, {^path, [:created]}}
      GenServer.stop(watch)
    end

    test "when it names no program, no watch starts, and the log names it",
         %{name: name, dir: dir} do
      missing = Path.join(dir, "missing")
      System.put_env(name, missing)
      log = capture_log(fn -> assert :ignore = Geex.Watch.start_link([dir]) end)
      assert log =~ "geex watch: no #{missing}"
    end

    @tag :inotify
    test "empty, it is as if unset", %{name: name, dir: dir} do
      System.put_env(name, "")
      {:ok, watch} = Geex.Watch.start_link([dir], log: nil)
      heard(watch, dir)
    end
  end

  describe "with inotify" do
    # Excluded by test_helper.exs where there's no `inotifywait`.
    @describetag :inotify

    setup %{dir: dir} do
      watched = Path.join(dir, "watched")
      File.mkdir!(watched)
      # A space and a quote in the log's name: the shell must take the path whole.
      %{watched: watched, log: Path.join(dir, "it's a.log")}
    end

    test "a watch reports changes to its owner, writes stderr only to the log, and ends whole",
         %{watched: watched, log: log} do
      {:ok, watch} = Geex.Watch.start_link([watched], log: log)
      heard(watch, watched)

      # The shell and its two guards: what any of them writes to stderr goes to the log, never to the
      # terminal. `inotifywait`'s is read with its events.
      pids = processes(watched)
      assert length(pids) == 4
      stderrs = for pid <- pids, do: File.read_link!("/proc/#{pid}/fd/2")
      assert [^log, ^log, ^log, "pipe:" <> _] = Enum.sort(stderrs)

      GenServer.stop(watch)
      Geex.Wait.until(fn -> processes(watched) == [] end, "a watch process outlived its watch")
    end

    test "a folder whose name isn't UTF-8 is watched as the others are",
         %{dir: dir, watched: watched, log: log} do
      odd = Path.join(dir, <<"caf", 0xE9>>)
      File.mkdir!(odd)
      {:ok, watch} = Geex.Watch.start_link([odd, watched], log: log)
      # Every folder is watched before the first event is told.
      heard(watch, watched)
      path = Path.join(odd, "a.txt")
      File.write!(path, "")
      assert_receive {:file_event, ^watch, {^path, _events}}
      GenServer.stop(watch)
    end

    test "it says when it is in place, and from then on every change is told",
         %{dir: dir, watched: watched, log: log} do
      for _ <- 1..5 do
        {:ok, watch} = Geex.Watch.start_link([dir, watched], log: log)
        assert_receive {:file_event, ^watch, :ready}
        path = Path.join(watched, "once")
        File.write!(path, "")
        assert_receive {:file_event, ^watch, {^path, [:created]}}
        File.rm!(path)
        GenServer.stop(watch)
      end
    end

    # BUG-76: it went on, on a folder that was gone, with nothing to say.
    test "a folder that is deleted, moved away or put in another's place is told of as gone, once",
         %{dir: dir, watched: watched, log: log} do
      [moved, under, new, alike] =
        for name <- ~w(moved moved/under new moved2), do: Path.join(dir, name)

      Enum.each([moved, under, new, alike], &File.mkdir!/1)

      {:ok, watch} = Geex.Watch.start_link([dir, watched, moved, under, alike], log: log)
      assert_receive {:file_event, ^watch, :ready}

      # What is in a folder moves with it, and none of it is told by the system.
      File.rename!(moved, Path.join(dir, "elsewhere"))
      File.rename!(new, watched)
      File.write!(Path.join(dir, "last"), "")
      said = until_last(watch)
      assert for({gone, [:gone]} <- said, do: gone) |> Enum.sort() == [moved, watched]

      # First that it is gone, then what came: what is there now is for the owner to watch.
      came = Enum.find_index(said, &match?({^watched, [:moved_to, :isdir]}, &1))
      assert Enum.find_index(said, &(&1 == {watched, [:gone]})) < came
      refute_received {:file_event, ^watch, :ready}
      assert :sys.get_state(watch).dirs == MapSet.new([dir, alike])
    end

    # So it is watched again a tenth of a second later, and not at the looker's next look.
    test "the system tells when a folder itself goes", %{dir: dir, watched: watched, log: log} do
      {:ok, watch} = Geex.Watch.start_link([watched], log: log)
      assert_receive {:file_event, ^watch, :ready}
      :sys.suspend(Looker)

      try do
        for go <- [&File.rmdir!/1, &File.rename!(&1, Path.join(dir, "elsewhere"))] do
          go.(watched)
          File.mkdir!(watched)
          assert_receive {:file_event, ^watch, {^watched, [:gone]}}
          assert_receive {:file_event, ^watch, :ready}
        end
      after
        :sys.resume(Looker)
      end
    end

    # Nothing tells what comes in its place.
    test "one that is in none of the others is looked for, and watched again", %{
      dir: dir,
      watched: watched,
      log: log
    } do
      above = Path.join(dir, "above")
      at = Path.join(above, "at")
      File.mkdir_p!(at)
      {:ok, watch} = Geex.Watch.start_link([at, watched], log: log)
      assert_receive {:file_event, ^watch, :ready}

      # A process in it, which holds it: the system says that it is gone only once that one leaves.
      args = [:binary, args: ["-c", "echo in; read a"], cd: at]

      inside = fn ->
        port = Port.open({:spawn_executable, "/bin/sh"}, args)
        assert_receive {^port, {:data, "in\n"}}
      end

      away = fn path -> File.rename!(path, path <> ".#{System.unique_integer([:positive])}") end

      shut = fn -> File.chmod!(at, 0) end
      shut.()
      # For root it stays open.
      shut? = File.ls(at) == {:error, :eacces}
      File.chmod!(at, 0o700)

      trips = [
        {"made again", fn -> File.rmdir!(at) end, fn -> File.mkdir!(at) end},
        {"another in its place", fn -> away.(at) end, fn -> File.mkdir!(at) end},
        {"the folder above", fn -> away.(above) end, fn -> File.mkdir_p!(at) end},
        {"a process in it", fn -> {inside.(), File.rm_rf!(at)} end, fn -> File.mkdir!(at) end},
        {"a process in it, and another in its place at once",
         fn -> {inside.(), File.rm_rf!(at), File.mkdir!(at)} end, fn -> :ok end}
        | if(shut?, do: [{"shut", shut, fn -> File.chmod!(at, 0o700) end}], else: [])
      ]

      for {what, go, come} <- trips do
        go.()
        told(watch, {at, [:gone]}, what)
        # The other one is watched all the while.
        heard(watch, watched, what)
        come.()
        heard(watch, at, what)
      end
    end

    test "and so is one that isn't there yet: nothing runs until it is", %{dir: dir, log: log} do
      later = Path.join(dir, "later/on")
      {:ok, watch} = Geex.Watch.start_link([later], log: log)
      assert_receive {:file_event, ^watch, {^later, [:gone]}}
      assert %{running: nil, again: nil} = :sys.get_state(watch)
      # `inotifywait` given no folder only complains, on the terminal, and ends (BUG-30).
      assert processes(later) == []

      File.mkdir_p!(later)
      # It isn't gone again by that.
      assert first(watch) == :ready
      File.write!(Path.join(later, "last"), "")
      assert until_last(watch) == [{Path.join(later, "last"), [:created]}]
    end

    test "a looker that begins anew is asked anew", %{dir: dir, log: log} do
      later = Path.join(dir, "later")
      {:ok, watch} = Geex.Watch.start_link([later], log: log)
      assert_receive {:file_event, ^watch, {^later, [:gone]}}
      looker = Process.whereis(Looker)
      ref = Process.monitor(looker)
      Process.exit(looker, :kill)
      assert_receive {:DOWN, ^ref, :process, ^looker, :killed}
      Geex.Wait.until(fn -> Process.whereis(Looker) end)
      File.mkdir!(later)
      told(watch, :ready, "made")
    end

    # BUG-77: the rest of the name is a line of its own, which ended the watch.
    test "whatever a file is called, the watch goes on", %{watched: watched, log: log} do
      {:ok, watch} = Geex.Watch.start_link([watched], log: log)
      assert_receive {:file_event, ^watch, :ready}

      # The last ones' second lines have the form of an event, with nothing in its places.
      odd = [
        "with a\nline break",
        "\n\n",
        "the parser's own \x01",
        "\n\x01\x01",
        "\n\x01X\x01",
        "\nX\x01\x01"
      ]

      for name <- odd ++ ["plain"], do: File.write!(Path.join(watched, name), "")

      path = Path.join(watched, "plain")
      assert_receive {:file_event, ^watch, {^path, [:created]}}
    end

    # The VM's end of the port closes as it does when the VM dies: the reader ends the group.
    test "a watch whose owner is killed leaves nothing running", %{watched: watched, log: log} do
      test = self()

      owner =
        spawn(fn ->
          {:ok, watch} = Geex.Watch.start_link([watched], log: log)
          send(test, {:watch, watch})
          Process.sleep(:infinity)
        end)

      assert_receive {:watch, watch}
      Geex.Wait.until(fn -> length(processes(watched)) == 4 end)
      ref = Process.monitor(watch)
      Process.exit(owner, :kill)

      assert_receive {:DOWN, ^ref, :process, ^watch, :killed}
      Geex.Wait.until(fn -> processes(watched) == [] end, "a watch process outlived its owner")
    end

    # ADR-0041 §6's hole, closed: the guards end the group, which outlasts the shell.
    test "a shell KILLed alone leaves the watch running, and its end still ends inotifywait",
         %{watched: watched, log: log} do
      {:ok, watch} = Geex.Watch.start_link([watched], log: log)
      Geex.Wait.until(fn -> length(processes(watched)) == 4 end)
      {:os_pid, shell} = Port.info(:sys.get_state(watch).running, :os_pid)
      kill(shell)
      Geex.Wait.until(fn -> length(processes(watched)) == 3 end)

      heard(watch, watched)
      GenServer.stop(watch)
      Geex.Wait.until(fn -> processes(watched) == [] end, "inotifywait outlived its watch")
    end

    # With the shell's stdin read by one process, KILLing that one left the rest running for good.
    test "whichever one of its processes is KILLed, the end of the watch leaves none",
         %{watched: watched, log: log} do
      for i <- 0..3 do
        {:ok, watch} = Geex.Watch.start_link([watched], log: log)
        Geex.Wait.until(fn -> length(processes(watched)) == 4 end)
        pid = watched |> processes() |> Enum.at(i)
        kill(pid)
        Geex.Wait.until(fn -> pid not in processes(watched) end)
        GenServer.stop(watch)
        Geex.Wait.until(fn -> processes(watched) == [] end, "process #{i} KILLed left others")
      end
    end

    test "inotifywait KILLed is started again, and says so", %{watched: watched, log: log} do
      {:ok, watch} = Geex.Watch.start_link([watched], log: log)
      assert_receive {:file_event, ^watch, :ready}

      # The second as soon as it is in place, and the third long after: not in a row any more.
      for {held, ends} <- [{-1, 1}, {-1, 2}, {1, 1}] do
        since = System.monotonic_time(:millisecond) - held * :timer.hours(1)
        :sys.replace_state(watch, &%{&1 | since: since})
        {all, 0} = System.cmd("pgrep", ["-x", "inotifywait"])
        [pid] = Enum.filter(processes(watched), &(&1 in String.split(all)))
        kill(pid)
        assert_receive {:file_event, ^watch, :ready}
        assert :sys.get_state(watch).ends == ends
      end

      heard(watch, watched)
      assert length(processes(watched)) == 4
      GenServer.stop(watch)
      Geex.Wait.until(fn -> processes(watched) == [] end, "a watch process outlived its watch")
    end

    # macOS has no `inotifywait`. The library's worker is kept up in the same way, and on Linux has one.
    test "the library's own worker in its place", %{dir: dir, watched: watched} do
      {:ok, watch} = Geex.Watch.start_link([watched], inotifywait: :library)
      assert_receive {:file_event, ^watch, :ready}
      heard(watch, watched)

      # Its program ended.
      %{running: worker} = :sys.get_state(watch)
      ref = Process.monitor(worker)
      send(watch, {:file_event, worker, :stop})
      assert_receive {:DOWN, ^ref, :process, ^worker, :shutdown}
      assert_receive {:file_event, ^watch, :ready}
      heard(watch, watched)

      File.rename!(watched, Path.join(dir, "elsewhere"))
      told(watch, {watched, [:gone]}, "moved away")
      File.mkdir!(watched)
      told(watch, :ready, "made")
      heard(watch, watched)

      %{running: worker} = :sys.get_state(watch)
      ref = Process.monitor(worker)
      GenServer.stop(watch)
      assert_receive {:DOWN, ^ref, :process, ^worker, :shutdown}
    end

    test "a log it can't open leaves stderr where it was, and the watch runs",
         %{dir: dir, watched: watched} do
      {:ok, watch} = Geex.Watch.start_link([watched], log: Path.join(dir, "no/such/dir.log"))
      heard(watch, watched)
      assert length(processes(watched)) == 4
    end
  end

  # What `watch` tells, until the file `last` is made.
  defp until_last(watch) do
    receive do
      {:file_event, ^watch, {path, events} = told} ->
        if Path.basename(path) == "last" and :created in events,
          do: [told],
          else: [told | until_last(watch)]
    after
      Application.fetch_env!(:ex_unit, :assert_receive_timeout) ->
        flunk("the last file never came")
    end
  end

  defp kill(pid), do: {_, 0} = System.cmd("kill", ["-s", "KILL", to_string(pid)])

  # `inotifywait` sets its watches some time after it starts, and a folder that came back is looked for:
  # make files in `dir` until `watch` tells of one. Not of one made for the last question.
  defp heard(watch, dir, why \\ "never watched") do
    probe = Path.join(dir, "probe-#{System.unique_integer([:positive])}-")

    until_told(watch, "#{dir}: #{why}", fn what ->
      File.write!(probe <> "#{System.unique_integer([:positive])}", "")
      match?({path, _} when is_binary(path), what) and String.starts_with?(elem(what, 0), probe)
    end)
  end

  # The first that `watch` tells.
  defp first(watch) do
    Geex.Wait.until(fn ->
      send(Looker, :look)
      receive(do: ({:file_event, ^watch, what} -> what), after: (0 -> nil))
    end)
  end

  # What `watch` tells, until it is `what`.
  defp told(watch, what, why), do: until_told(watch, "no #{inspect(what)}: #{why}", &(&1 == what))

  # The looker looks all the time, and what `watch` tells is read, until `fun` says it is that.
  defp until_told(watch, why, fun) do
    Geex.Wait.until(
      fn ->
        send(Looker, :look)

        receive do
          {:file_event, ^watch, what} -> fun.(what)
        after
          0 -> fun.(nil)
        end
      end,
      why
    )
  end

  # The processes of a watch on `dir`: the shell, its two guards (copies of the shell) and
  # `inotifywait`, each naming `dir` last on its command line.
  defp processes(dir) do
    {out, _} = System.cmd("pgrep", ["-f", "inotifywait.* #{dir}$"])
    String.split(out)
  end
end
