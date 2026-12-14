defmodule Geex.Watch.Looker do
  @moduledoc """
  Looks, once a second, whether the folders that are watched are still where they were, for every
  `Geex.Watch`: the system doesn't say when a path comes to lead to another folder.

  It is one process for all of them, because a look at a disk that hangs takes as long as that does, and
  keeps one of the ten threads the VM has for files (`Geex.Disk`). If each watch looked for itself, ten
  files open in ten folders on such a disk would keep them all, and the terminal's writes wait for one.

  With nothing to look at it doesn't wake.
  """

  use GenServer

  @every_ms 1_000

  @typedoc "Which folder is at a path (`Geex.Watch.id/1`), or nil for none that can be watched."
  @type id :: {integer(), integer()} | nil

  @doc "Starts it. Options: `:name`, and `:every_ms`."
  def start_link(opts \\ []),
    do: GenServer.start_link(__MODULE__, opts, name: Keyword.get(opts, :name, __MODULE__))

  @doc """
  Have the calling process told, `{:geex_other, dirs}`, as soon as one or more of the folders in `ids` isn't
  the one given for it: once, and then no more until it asks again. Asking again takes the place of what it
  asked before.
  """
  @spec ask(GenServer.server(), %{String.t() => id()}) :: :ok
  def ask(looker \\ __MODULE__, ids), do: GenServer.cast(looker, {:ask, self(), ids})

  @impl true
  def init(opts),
    do: {:ok, %{asked: %{}, next: nil, every_ms: Keyword.get(opts, :every_ms, @every_ms)}}

  @impl true
  def handle_cast({:ask, pid, ids}, state) do
    ref =
      case state.asked do
        %{^pid => {ref, _}} -> ref
        _ -> Process.monitor(pid)
      end

    {:noreply, look_later(%{state | asked: Map.put(state.asked, pid, {ref, ids})})}
  end

  @impl true
  def handle_info(:look, state) do
    if state.next, do: Process.cancel_timer(state.next)

    asked =
      Map.filter(state.asked, fn {pid, {ref, ids}} ->
        case for {dir, id} <- ids, Geex.Watch.id(dir) != id, do: dir do
          [] ->
            true

          others ->
            Process.demonitor(ref, [:flush])
            send(pid, {:geex_other, others})
            false
        end
      end)

    {:noreply, look_later(%{state | asked: asked, next: nil})}
  end

  def handle_info({:DOWN, _ref, :process, pid, _reason}, state),
    do: {:noreply, %{state | asked: Map.delete(state.asked, pid)}}

  def handle_info(_msg, state), do: {:noreply, state}

  defp look_later(%{next: nil, asked: asked} = state) when asked != %{},
    do: %{state | next: Process.send_after(self(), :look, state.every_ms)}

  defp look_later(state), do: state
end
