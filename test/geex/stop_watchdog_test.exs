defmodule Geex.StopWatchdogTest do
  # BUG-21: a disk that hangs held geex's stop (22 s from the binary, forever under `mix run`),
  # so `Geex.stop/0` arms a watchdog that puts the terminal back and halts. Off under `mix test`
  # (a halt would end the run): each test arms it with its own restore and halt. Its name is
  # global, so not async.
  use ExUnit.Case, async: false
  @moduletag :capture_log

  import ExUnit.CaptureLog

  alias Geex.StopWatchdog

  # A `:logger` handler that sends each line's text to `to`: the warning is logged in a process of
  # the watchdog's own, and `capture_log/1`'s handler only sends it on to its buffer, so neither the
  # halt nor a sleep says it is there yet; this message does.
  defmodule Forward do
    @moduledoc false
    def log(%{msg: {:string, text}}, %{config: %{to: to}}),
      do: send(to, {:logged, IO.chardata_to_string(text)})

    def log(_event, _config), do: :ok
  end

  setup do
    on_exit(fn ->
      if pid = Process.whereis(StopWatchdog), do: Process.exit(pid, :kill)
    end)
  end

  defp arm(ms, tag) do
    me = self()

    StopWatchdog.arm(
      enabled: true,
      after: ms,
      # When, so a test can say the deadline held without a wait of its own (BUG-85).
      restore: fn -> send(me, {tag, {:restored, System.monotonic_time(:millisecond)}}) end,
      halt: fn -> send(me, {tag, :halted}) end
    )
  end

  # `Geex.stop/0` would call `System.stop/0` with nothing registered: a stand-in for the binary's
  # entry process.
  defp stand_in_cli do
    Process.register(self(), Geex.CLI)
    on_exit(fn -> if Process.whereis(Geex.CLI), do: Process.unregister(Geex.CLI) end)
  end

  test "off under test: Geex.stop/0 arms nothing" do
    stand_in_cli()
    assert Geex.stop() == :ok
    assert_received :geex_quit
    assert StopWatchdog.arm() == :ok
    refute Process.whereis(StopWatchdog)
  end

  # mod-verify's mutant: a `Geex.stop/0` that armed nothing passed the suite.
  test "with the gate on, Geex.stop/0 arms it" do
    stand_in_cli()
    Application.put_env(:geex, :stop_watchdog, true)
    on_exit(fn -> Application.put_env(:geex, :stop_watchdog, false) end)

    assert Geex.stop() == :ok
    Application.put_env(:geex, :stop_watchdog, false)
    pid = Process.whereis(StopWatchdog)
    # It carries the real halt: gone before its 10 s are.
    if pid, do: Process.exit(pid, :kill)
    assert is_pid(pid)
    assert_received :geex_quit
  end

  test "once the limit is past: the terminal put back, then the halt, said in the log" do
    id = :"stop_watchdog_test_#{System.unique_integer([:positive])}"
    :ok = :logger.add_handler(id, Forward, %{config: %{to: self()}})
    on_exit(fn -> :logger.remove_handler(id) end)

    # Nothing before the limit: what came is the restore, and it says when (BUG-85: a
    # `refute_receive` for 20 ms failed when this process was held off a scheduler that long).
    armed = System.monotonic_time(:millisecond)
    assert arm(50, :a) == :ok
    # The terminal first (mod-verify's mutant: `assert_receive` alone doesn't see the order).
    assert_receive {:a, first}
    assert {:restored, at} = first
    assert at - armed >= 50
    assert_receive {:a, :halted}
    assert_receive {:logged, "geex: the stop didn't finish in 0 s" <> _ = line}
    assert line =~ "BUG-21"
  end

  test "a second arm leaves the first deadline" do
    arm(100, :first)
    first = Process.whereis(StopWatchdog)
    # The second starts nothing: the first keeps the name, so no `{:second, _}` can come, however
    # long this process is held off (BUG-85's sibling: a `refute_receive` for 60 ms waited for
    # nothing to come).
    arm(10, :second)
    assert Process.whereis(StopWatchdog) == first
    assert_receive {:first, :halted}
    refute_received {:second, _}
  end

  # An application's master kills every process it leads when the application stops: the
  # watchdog must outlive geex's.
  test "it runs outside the caller's application: its group leader is the VM's user process" do
    me = self()
    # A caller led by something else, as geex's processes are led by its application master.
    master = spawn_link(fn -> Process.sleep(:infinity) end)

    caller =
      spawn_link(fn ->
        receive(do: (:go -> arm(5_000, :gl)))
        send(me, :armed)
      end)

    Process.group_leader(caller, master)
    send(caller, :go)
    assert_receive :armed
    assert {:group_leader, gl} = Process.info(Process.whereis(StopWatchdog), :group_leader)
    assert gl == Process.whereis(:user)
    refute gl == master
  end

  test "with the terminal process already gone, it still halts" do
    me = self()
    refute Process.whereis(Geex.TerminalIO)

    capture_log(fn ->
      StopWatchdog.arm(enabled: true, after: 10, halt: fn -> send(me, :halted) end)
      assert_receive :halted
    end)
  end

  test "its limit is past every normal stop, and ends well before the binary's 22 s" do
    assert StopWatchdog.limit_ms() in 5_000..15_000
  end
end
