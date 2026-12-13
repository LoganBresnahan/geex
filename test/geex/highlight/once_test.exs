defmodule Geex.Highlight.OnceTest do
  # Work that several processes ask for at once is done by one of them (ADR-0059 §7).
  use ExUnit.Case, async: true

  alias Geex.Highlight.Once

  # The work of `key`, which tells the test that it began and waits for what to give.
  defp asked(test) do
    fn ->
      send(test, {:began, self()})

      receive do
        {:give, result} -> result
        {:fail, reason} -> exit(reason)
      end
    end
  end

  # Watched, not linked: what the work fails with ends those that wait for it.
  defp ask(key, work) do
    {pid, _ref} = spawn_monitor(fn -> exit({:got, Once.run(key, work)}) end)
    pid
  end

  defp gets(pid) do
    assert_receive {:DOWN, _, :process, ^pid, reason}
    reason
  end

  # Whether `pid` waits for the process that does the work.
  defp waits?(pid, doer), do: Process.info(pid, :monitors) == {:monitors, [process: doer]}

  test "all who ask while it is being done get what it gives, each key its own" do
    test = self()
    key = make_ref()
    first = ask(key, asked(test))
    assert_receive {:began, doer}

    others = for _ <- 1..5, do: ask(key, fn -> flunk("done twice") end)
    for pid <- others, do: Geex.Wait.until(fn -> waits?(pid, doer) end)

    assert gets(ask(make_ref(), fn -> :another end)) == {:got, :another}

    send(doer, {:give, :handle})
    for pid <- [first | others], do: assert(gets(pid) == {:got, :handle})

    # It is done again for whoever asks after that: to keep what it gives is up to them.
    assert gets(ask(key, fn -> :again end)) == {:got, :again}
  end

  @tag :capture_log
  test "work that fails ends those that asked, and not who asks next" do
    key = make_ref()
    first = ask(key, asked(self()))
    assert_receive {:began, doer}
    other = ask(key, fn -> flunk("done twice") end)
    Geex.Wait.until(fn -> waits?(other, doer) end)

    send(doer, {:fail, :broken})
    assert gets(first) == :broken
    assert gets(other) == :broken
    assert gets(ask(key, fn -> :mended end)) == {:got, :mended}
  end

  # Work this short is often over between finding who does it and watching them.
  test "one that is over before it can be watched is asked for again" do
    key = make_ref()
    ask = fn -> for _ <- 1..1_000, do: Once.run(key, fn -> :done end) end
    answers = for _ <- 1..4, do: Task.async(ask)
    assert answers |> Task.await_many(:infinity) |> List.flatten() |> Enum.uniq() == [:done]
  end
end
