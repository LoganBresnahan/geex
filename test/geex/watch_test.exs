defmodule Geex.WatchTest do
  # A file watch (`Geex.Watch`): `inotifywait` under a shell of geex's own that ends when it does
  # and tells the watch's owner (BUG-34), its stderr going to the log the terminal UI names
  # (BUG-30). Not async: a watch's processes are found by the folder they name.
  use ExUnit.Case, async: false
  @moduletag :capture_log

  import ExUnit.CaptureLog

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
      assert_receive {:file_event, ^watch, :stop}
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
      assert reports?(watch, dir)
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
      assert reports?(watch, watched)

      # The shell, its two guards and `inotifywait`: what any of them writes to stderr (the
      # shell's own complaints too) goes where `inotifywait`'s does, never to the terminal.
      pids = processes(watched)
      assert length(pids) == 4
      for pid <- pids, do: assert({:ok, ^log} = File.read_link("/proc/#{pid}/fd/2"))

      GenServer.stop(watch)
      Geex.Wait.until(fn -> processes(watched) == [] end, "a watch process outlived its watch")
    end

    test "a folder whose name isn't UTF-8 is watched as the others are",
         %{dir: dir, watched: watched, log: log} do
      odd = Path.join(dir, <<"caf", 0xE9>>)
      File.mkdir!(odd)
      {:ok, watch} = Geex.Watch.start_link([odd, watched], log: log)
      # Every folder is watched before the first event is told.
      assert reports?(watch, watched)
      path = Path.join(odd, "a.txt")
      File.write!(path, "")
      assert_receive {:file_event, ^watch, {^path, _events}}
      GenServer.stop(watch)
    end

    test "inotifywait's complaint about a folder goes to the log", %{dir: dir, log: log} do
      missing = Path.join(dir, "missing")
      {:ok, _watch} = Geex.Watch.start_link([missing], log: log)
      Geex.Wait.until(fn -> logged?(log, "Couldn't watch #{missing}") end)
    end

    # BUG-34: the library's shell waited on its stdin, so no `:stop` came, and the watch was dead.
    test "a watch on a folder that isn't there tells its owner it stopped, and ends whole",
         %{dir: dir, log: log} do
      missing = Path.join(dir, "missing")
      {:ok, watch} = Geex.Watch.start_link([missing], log: log)
      ref = Process.monitor(watch)

      assert_receive {:file_event, ^watch, :stop}
      assert_receive {:DOWN, ^ref, :process, ^watch, :normal}
      Geex.Wait.until(fn -> processes(missing) == [] end, "a watch process outlived its watch")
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
      {:os_pid, shell} = Port.info(:sys.get_state(watch).port, :os_pid)
      kill(shell)
      Geex.Wait.until(fn -> length(processes(watched)) == 3 end)

      assert reports?(watch, watched)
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

        # The VM's end closes, if the watch didn't end by itself.
        if Process.alive?(watch), do: GenServer.stop(watch)
        Geex.Wait.until(fn -> processes(watched) == [] end, "process #{i} KILLed left others")
      end
    end

    test "a log it can't open leaves stderr where it was, and the watch runs",
         %{dir: dir, watched: watched} do
      {:ok, watch} = Geex.Watch.start_link([watched], log: Path.join(dir, "no/such/dir.log"))
      assert reports?(watch, watched)
      assert length(processes(watched)) == 4
    end
  end

  defp kill(pid), do: {_, 0} = System.cmd("kill", ["-s", "KILL", to_string(pid)])

  # `inotifywait` sets its watch some time after it starts: write until an event comes.
  defp reports?(watch, dir) do
    Enum.any?(1..100, fn i ->
      File.write!(Path.join(dir, "probe-#{i}"), "")

      receive do
        {:file_event, ^watch, {_path, _events}} -> true
      after
        100 -> false
      end
    end)
  end

  # The processes of a watch on `dir`: the shell, its two guards (copies of the shell) and
  # `inotifywait`, each naming `dir` last on its command line.
  defp processes(dir) do
    {out, _} = System.cmd("pgrep", ["-f", "inotifywait.* #{dir}$"])
    String.split(out)
  end

  defp logged?(log, text) do
    case File.read(log) do
      {:ok, logged} -> logged =~ text
      {:error, _} -> false
    end
  end
end
