defmodule Geex.Highlight.Once do
  @moduledoc """
  Work that is done once, though several processes ask for it at the same time: compiling a grammar
  (`Geex.Highlight.Grammars`, [ADR-0059](../../../doc/adr/0059-keep-the-syntax-tree.md) §7). The
  files of one language that a start opens each compiled it, and were at it longer for that.

  The first to ask starts a process that does it, registered by the work's key. Whoever asks while
  it is at it waits for the same one, and each gets what it gave.
  """

  use GenServer, restart: :temporary

  @doc "What `work` gives, or what it gives the process that is doing it already, by `key`."
  @spec run(term(), (-> result)) :: result when result: term()
  def run(key, work) when is_function(work, 0) do
    # `geex highlight` runs without the app, and alone.
    if Process.whereis(Geex.Registry), do: once(key, work), else: work.()
  end

  defp once(key, work) do
    name = {:via, Registry, {Geex.Registry, {__MODULE__, key}}}

    case GenServer.start(__MODULE__, work, name: name) do
      {:error, {:shutdown, {:done, result}}} -> result
      {:error, {:already_started, pid}} -> await(pid, key, work)
      {:error, reason} -> exit(reason)
    end
  end

  defp await(pid, key, work) do
    ref = Process.monitor(pid)

    receive do
      {:DOWN, ^ref, :process, _pid, {:shutdown, {:done, result}}} -> result
      # It was done before it could be watched.
      {:DOWN, ^ref, :process, _pid, :noproc} -> once(key, work)
      {:DOWN, ^ref, :process, _pid, reason} -> exit(reason)
    end
  end

  @impl true
  def init(work), do: {:stop, {:shutdown, {:done, work.()}}}
end
