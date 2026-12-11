defmodule Geex.InotifywaitTest do
  # BUG-30: each file watch is an `inotifywait` under a shell (the `file_system` library's), and
  # what either writes to stderr would land on the terminal geex draws on. In the terminal UI geex
  # gives the library a command that sends both to its log (`Geex.inotifywait_command/2`). Not
  # async: the command is `file_system`'s application env, which every watch reads.
  use ExUnit.Case, async: false
  @moduletag :capture_log

  test "the command sends the shell's stderr to the log, each path quoted for the shell" do
    assert Geex.inotifywait_command("/usr/bin/inotifywait", "/home/a b/it's.log") ==
             ~S(exec 2>>'/home/a b/it'\''s.log'; '/usr/bin/inotifywait')
  end

  describe "with inotify" do
    # Excluded by test_helper.exs where there's no `inotifywait`.
    @describetag :inotify

    setup do
      dir = Path.join(System.tmp_dir!(), "geex_inotifywait_#{Geex.Fixtures.uniq()}")
      File.mkdir_p!(Path.join(dir, "watched"))
      # A space and a quote in the log's name: the shell must take each path whole.
      log = Path.join(dir, "it's a.log")
      before = Application.fetch_env(:file_system, :fs_inotify)
      command = Geex.inotifywait_command(System.find_executable("inotifywait"), log)
      Application.put_env(:file_system, :fs_inotify, executable_file: command)

      on_exit(fn ->
        case before do
          {:ok, env} -> Application.put_env(:file_system, :fs_inotify, env)
          :error -> Application.delete_env(:file_system, :fs_inotify)
        end

        File.rm_rf(dir)
      end)

      %{dir: dir, log: log}
    end

    test "inotifywait's complaint about a folder goes to the log", %{dir: dir, log: log} do
      missing = Path.join(dir, "missing")
      {:ok, worker} = FileSystem.start_link(dirs: [missing], recursive: false)
      assert until(fn -> logged?(log, "Couldn't watch #{missing}") end)
      GenServer.stop(worker)
    end

    test "a watch through it reports changes, writes stderr only to the log, and ends whole",
         %{dir: dir, log: log} do
      watched = Path.join(dir, "watched")
      {:ok, worker} = FileSystem.start_link(dirs: [watched], recursive: false)
      FileSystem.subscribe(worker)

      # `inotifywait` sets its watch some time after it starts: write until an event comes.
      assert Enum.any?(1..100, fn i ->
               File.write!(Path.join(watched, "probe-#{i}"), "")

               receive do
                 {:file_event, ^worker, {_path, _events}} -> true
               after
                 100 -> false
               end
             end),
             "no event from #{watched}"

      # The shell and `inotifywait` both: the shell's own complaint (`kill: No such process`,
      # when the watch ends after `inotifywait` has exited) goes where `inotifywait`'s do.
      pids = watchers(watched)
      assert length(pids) == 2
      for pid <- pids, do: assert({:ok, ^log} = File.read_link("/proc/#{pid}/fd/2"))

      # `$!` is `inotifywait` itself, so the library's kill reaches it: nothing outlives the watch.
      GenServer.stop(worker)
      assert until(fn -> watchers(watched) == [] end), "a watch process outlived its worker"
    end
  end

  # The processes of a watch on `dir`: the library's shell and its `inotifywait`, each naming
  # `dir` on its command line.
  defp watchers(dir) do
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
