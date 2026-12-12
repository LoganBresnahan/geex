defmodule Geex.WatchTest do
  # A file watch (`Geex.Watch`): `inotifywait` under a shell of geex's own that ends when it does
  # and tells the watch's owner (BUG-34), its stderr going to the log the terminal UI names
  # (BUG-30). Not async: a watch's processes are found by the folder they name.
  use ExUnit.Case, async: false
  @moduletag :capture_log

  import ExUnit.CaptureLog

  test "without inotifywait no watch starts, and the log says why" do
    log =
      capture_log(fn ->
        assert :ignore = Geex.Watch.start_link([System.tmp_dir!()], inotifywait: nil)
      end)

    assert log =~ "geex watch: no inotifywait"
  end

  describe "with inotify" do
    # Excluded by test_helper.exs where there's no `inotifywait`.
    @describetag :inotify

    setup do
      dir = Path.join(System.tmp_dir!(), "geex_watch_#{Geex.Fixtures.uniq()}")
      File.mkdir_p!(Path.join(dir, "watched"))
      on_exit(fn -> File.rm_rf(dir) end)
      # A space and a quote in the log's name: the shell must take the path whole.
      %{dir: dir, watched: Path.join(dir, "watched"), log: Path.join(dir, "it's a.log")}
    end

    test "a watch reports changes to its owner, writes stderr only to the log, and ends whole",
         %{watched: watched, log: log} do
      {:ok, watch} = Geex.Watch.start_link([watched], log: log)
      assert reports?(watch, watched)

      # The shell, its stdin's reader and `inotifywait`: what any of them writes to stderr (the
      # shell's own complaints too) goes where `inotifywait`'s does, never to the terminal.
      pids = processes(watched)
      assert length(pids) == 3
      for pid <- pids, do: assert({:ok, ^log} = File.read_link("/proc/#{pid}/fd/2"))

      GenServer.stop(watch)
      assert until(fn -> processes(watched) == [] end), "a watch process outlived its watch"
    end

    test "inotifywait's complaint about a folder goes to the log", %{dir: dir, log: log} do
      missing = Path.join(dir, "missing")
      {:ok, _watch} = Geex.Watch.start_link([missing], log: log)
      assert until(fn -> logged?(log, "Couldn't watch #{missing}") end)
    end

    # BUG-34: the library's shell waited on its stdin, so no `:stop` came, and the watch was dead.
    test "a watch on a folder that isn't there tells its owner it stopped, and ends whole",
         %{dir: dir, log: log} do
      missing = Path.join(dir, "missing")
      {:ok, watch} = Geex.Watch.start_link([missing], log: log)
      ref = Process.monitor(watch)

      assert_receive {:file_event, ^watch, :stop}
      assert_receive {:DOWN, ^ref, :process, ^watch, :normal}
      assert until(fn -> processes(missing) == [] end), "a watch process outlived its watch"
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
      assert until(fn -> length(processes(watched)) == 3 end)
      ref = Process.monitor(watch)
      Process.exit(owner, :kill)

      assert_receive {:DOWN, ^ref, :process, ^watch, :killed}
      assert until(fn -> processes(watched) == [] end), "a watch process outlived its owner"
    end

    # ADR-0041 §6's hole, closed: the reader ends the group, which outlasts the shell.
    test "a shell KILLed alone leaves the watch running, and its end still ends inotifywait",
         %{watched: watched, log: log} do
      {:ok, watch} = Geex.Watch.start_link([watched], log: log)
      assert until(fn -> length(processes(watched)) == 3 end)
      {:os_pid, shell} = Port.info(:sys.get_state(watch).port, :os_pid)
      {_, 0} = System.cmd("kill", ["-s", "KILL", to_string(shell)])
      assert until(fn -> length(processes(watched)) == 2 end)

      assert reports?(watch, watched)
      GenServer.stop(watch)
      assert until(fn -> processes(watched) == [] end), "inotifywait outlived its watch"
    end

    test "a log it can't open leaves stderr where it was, and the watch runs",
         %{dir: dir, watched: watched} do
      {:ok, watch} = Geex.Watch.start_link([watched], log: Path.join(dir, "no/such/dir.log"))
      assert reports?(watch, watched)
      assert length(processes(watched)) == 3
    end
  end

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

  # The processes of a watch on `dir`: the shell, its stdin's reader (a copy of the shell) and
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

  # Polls `fun` until it's true, for up to 5 s.
  defp until(fun, deadline \\ System.monotonic_time(:millisecond) + 5_000) do
    cond do
      fun.() ->
        true

      System.monotonic_time(:millisecond) > deadline ->
        false

      true ->
        Process.sleep(20)
        until(fun, deadline)
    end
  end
end
