defmodule Geex.Wait do
  @moduledoc """
  A test's wait for something no message tells it of
  ([ADR-0057](../../doc/adr/0057-time-count-work-not-the-clock.md) §3): asked again and again until
  it holds, for as long as `assert_receive` waits for a message (`test_helper.exs`), so a busy
  machine is no failure.
  """

  import ExUnit.Assertions, only: [flunk: 1]

  @doc "Waits until `holds` answers something true, and returns it; `never` says what didn't come."
  @spec until((-> result), String.t()) :: result when result: term()
  def until(holds, never \\ "what the test waited for never came") when is_function(holds, 0),
    do: until(holds, never, now() + Application.fetch_env!(:ex_unit, :assert_receive_timeout))

  defp until(holds, never, deadline) do
    cond do
      held = holds.() -> held
      now() > deadline -> flunk(never)
      true -> Process.sleep(5) && until(holds, never, deadline)
    end
  end

  defp now, do: System.monotonic_time(:millisecond)
end
