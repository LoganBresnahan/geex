defmodule Geex.Cost do
  @moduledoc """
  What a call costs, counted in reductions: the BEAM's count of the work a process does
  ([ADR-0057](../../doc/adr/0057-time-count-work-not-the-clock.md)). A wall-clock reading also
  counts every moment the process waits for a scheduler, so a cost check on the clock fails
  whenever the machine is busy (BUG-31: a 1 ms insert read 20 ms on CI). Reductions count only
  the work, and give the same answer under any load.

  They count this process's work only: what a call hands to another process, a NIF or an outside
  program isn't in them. Check that by what it did, or on the clock with room to spare
  (ADR-0057 §2). Reductions are OTP's own accounting and can shift between releases, so a bound
  sits far from both the measured cost and the regression's, each noted beside it.
  """

  @doc "The reductions `fun` costs this process, and what it returned."
  @spec reductions((-> result)) :: {non_neg_integer(), result} when result: term()
  def reductions(fun) when is_function(fun, 0) do
    {:reductions, before} = Process.info(self(), :reductions)
    result = fun.()
    {:reductions, after_call} = Process.info(self(), :reductions)
    {after_call - before, result}
  end
end
