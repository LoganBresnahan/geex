defmodule Geex.Cost do
  @moduledoc """
  What a call costs, counted in reductions: the BEAM's count of the work a process does
  ([ADR-0057](../../doc/adr/0057-time-count-work-not-the-clock.md)). A wall-clock reading also
  counts every moment the process waits for a scheduler, so a cost check on the clock fails
  whenever the machine is busy (BUG-31: a 1 ms insert read 20 ms on CI). Reductions count only
  the work, and give the same answer under any load.

  `reductions/1` counts this process's work only. What a call hands to another process is
  counted there by `reductions/2`, for a process that does nothing else meanwhile. A NIF's, a
  BIF's (`:binary.match` compiling a pattern inside the call) or an outside program's work isn't
  in any count: check that by what it did, or on the clock with room to spare (ADR-0057 §2 and
  its amendments). Nor is a message's copy into the process that receives it: `words_received/3`
  counts that. Reductions are OTP's own accounting and can shift between releases, so a
  bound sits far from both the measured cost and the regression's, each noted beside it.
  """

  @doc "The reductions `fun` costs this process, and what it returned."
  @spec reductions((-> result)) :: {non_neg_integer(), result} when result: term()
  def reductions(fun) when is_function(fun, 0) do
    {:reductions, before} = Process.info(self(), :reductions)
    result = fun.()
    {:reductions, after_call} = Process.info(self(), :reductions)
    {after_call - before, result}
  end

  @doc """
  The reductions `fun` costs this process and each of `others` while it runs, and what it
  returned: `{mine, theirs, result}`, `theirs` in the order of `others`. Another process's count
  is all the work it did meanwhile, so it is a call's cost there only when that process does
  nothing else (ADR-0057 §2's 2026-12-11 amendment).
  """
  @spec reductions((-> result), [pid()]) :: {non_neg_integer(), [non_neg_integer()], result}
        when result: term()
  def reductions(fun, others) when is_function(fun, 0) and is_list(others) do
    before = Enum.map(others, &count/1)
    {mine, result} = reductions(fun)
    theirs = others |> Enum.map(&count/1) |> Enum.zip_with(before, &(&1 - &2))
    {mine, theirs, result}
  end

  defp count(pid) do
    {:reductions, n} = Process.info(pid, :reductions)
    n
  end

  @doc """
  The words the messages `pid` receives while `fun` runs copy into it, those `skip?` matches
  aside, and what `fun` returned: `{words, result}`. A copy is work no reduction counts
  (ADR-0057 §2's 2026-12-11 amendment), so it is counted by what came in: each message's size as
  `:erts_debug.flat_size/1` gives it, the bytes of a binary over 64 bytes shared rather than
  copied. Collected by a process of its own, so `pid` can be this one.
  """
  @spec words_received(pid(), (-> result), (term() -> boolean())) :: {non_neg_integer(), result}
        when result: term()
  def words_received(pid, fun, skip? \\ fn _message -> false end) when is_function(fun, 0) do
    collector = spawn_link(fn -> collect_words(pid, skip?, 0) end)
    1 = :erlang.trace(pid, true, [:receive, {:tracer, collector}])

    result =
      try do
        fun.()
      after
        :erlang.trace(pid, false, [:receive])
      end

    # Every trace message sent so far is in the collector's queue before this answer comes.
    ref = :erlang.trace_delivered(pid)
    await({:trace_delivered, pid, ref})
    send(collector, {:total, self()})
    {await({:words, collector}), result}
  end

  defp await({:trace_delivered, pid, ref}) do
    receive do
      {:trace_delivered, ^pid, ^ref} -> :ok
    after
      10_000 -> raise "the trace of #{inspect(pid)} was not delivered"
    end
  end

  defp await({:words, collector}) do
    receive do
      {:words, ^collector, words} -> words
    after
      10_000 -> raise "no count of the words received"
    end
  end

  defp collect_words(pid, skip?, words) do
    receive do
      {:trace, ^pid, :receive, message} ->
        words = if skip?.(message), do: words, else: words + :erts_debug.flat_size(message)
        collect_words(pid, skip?, words)

      {:total, from} ->
        send(from, {:words, self(), words})
    end
  end
end
