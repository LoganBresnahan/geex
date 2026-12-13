defmodule Geex.BusyParser do
  @moduledoc """
  JSON's parser while it is at another text: a grammar reads one at a time
  ([ADR-0059](../../doc/adr/0059-keep-the-syntax-tree.md) §7). For the tests of what waits for its
  turn and what doesn't. Not for an async one: other tests' texts have the same parser.
  """

  import ExUnit.Assertions, only: [flunk: 1]

  alias Geex.Highlight.Grammars

  # All errors, which the parser goes back and forth over: it would be at this for a minute.
  @long String.duplicate(":{", 64_000)

  @doc """
  What `work` gives, handed what `prepare` gave, while the parser is at another text for `ms`.

  On a busy machine that can be over before `work` is. Then both are done again, with more time.
  """
  @spec during((-> prepared), (prepared -> result), pos_integer()) :: result
        when prepared: term(), result: term()
  def during(prepare \\ fn -> nil end, work, ms \\ 200)

  def during(_prepare, _work, ms) when ms > 20_000,
    do: flunk("it was never done before the parser came free")

  def during(prepare, work, ms) do
    {:ok, %{grammar: grammar}} = Grammars.handle("json")
    prepared = prepare.()
    reader = Task.async(fn -> TreeSitterWasm.parse(grammar, @long, timeout_ms: ms) end)
    at_it? = fn -> TreeSitterWasm.parse(grammar, "1", wait_ms: 0) == {:error, :busy} end

    Geex.Wait.until(fn -> at_it?.() or not Process.alive?(reader.pid) end)
    result = work.(prepared)
    in_time? = Process.alive?(reader.pid) and at_it?.()
    {:error, :timeout} = Task.await(reader, :infinity)

    if in_time?, do: result, else: during(prepare, work, 2 * ms)
  end
end
