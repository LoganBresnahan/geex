defmodule Geex.Tree.Marker do
  @moduledoc """
  Asks git what changed under the tree's root, and tells the loop
  ([ADR-0060](../../../doc/adr/0060-what-git-says-in-the-tree.md)).

  The loop asks (`ask/2`) when the tree's files were read again and when it hears of a change to one: from
  the tree's watcher, for git's own folder too, from the edits list, or from an open buffer. The answer
  comes to it as `{:geex_tree_marks, root, marks}` (`Geex.Tree.Marks`), read in a process of its own
  (ADR-0035).

  Where git can't say, that isn't told as "nothing changed": the message has `:failed` for marks. It comes
  once, and once to the log with the reason, until git answers again or has another reason. No git, or one
  too old to be asked, is in the log alone, as no program to watch the files with is: there are no marks.

  One question is out at a time, and after an answer the next one waits: a second, and nine times as
  long as the last one took, so that a program writing without a pause has git at work for a tenth of the
  time at most, however big the repository. Whatever came meanwhile is one question, asked then.
  """

  use GenServer
  require Logger

  alias Geex.Tree.Marks

  @rest_ms 1_000
  @rest_times 9

  @doc "Starts it. Options: `:name`, and for tests `:read` (as `read/1` below) and `:rest_ms`."
  def start_link(opts \\ []) do
    GenServer.start_link(__MODULE__, opts, name: Keyword.get(opts, :name, __MODULE__))
  end

  @doc """
  Have the marks under `root` sent to the calling process. A no-op when no marker runs (tests,
  headless).
  """
  @spec ask(GenServer.server(), String.t()) :: :ok
  def ask(server \\ __MODULE__, root), do: GenServer.cast(server, {:ask, root, self()})

  @impl true
  def init(opts) do
    {:ok,
     %{
       # The last question: where, and for whom.
       root: nil,
       notify: nil,
       # The process that reads the marks, `{pid, ref, when it began}`; after it `resting`, a timer.
       reading: nil,
       resting: nil,
       # A question came meanwhile.
       again: false,
       # Why there was nothing to tell the last time, or nil.
       why: nil,
       read: Keyword.get(opts, :read, &read/1),
       rest_ms: Keyword.get(opts, :rest_ms, @rest_ms)
     }}
  end

  # What there is to tell of `root`, and why it isn't git's answer, or nil.
  defp read(root) do
    case Geex.Git.status(root) do
      {:ok, entries} ->
        {Marks.new(entries), nil}

      :none ->
        {%Marks{}, nil}

      :no_git ->
        {%Marks{}, "without git the tree doesn't say what changed"}

      :old ->
        {%Marks{}, "git is older than 2.31, so the tree doesn't say what changed"}

      {:error, why} ->
        {:failed, "git couldn't say what changed: #{why}; `git status` in #{root} says why"}
    end
  end

  @impl true
  def handle_cast({:ask, root, notify}, state) do
    # Another loop hasn't been told.
    why = if notify == state.notify, do: state.why
    {:noreply, start(%{state | root: root, notify: notify, why: why})}
  end

  @impl true
  def handle_info({:marks, pid, root, {marks, why}}, %{reading: {pid, ref, _began}} = state) do
    Process.demonitor(ref, [:flush])
    {:noreply, state |> tell(root, marks, why) |> rest()}
  end

  def handle_info({:DOWN, ref, :process, _, reason}, %{reading: {_, ref, _began}} = state) do
    why = "asking git what changed failed: #{inspect(reason)}"
    {:noreply, state |> tell(state.root, :failed, why) |> rest()}
  end

  def handle_info(:rested, %{again: again?} = state) do
    state = %{state | resting: nil}
    {:noreply, if(again?, do: start(state), else: state)}
  end

  def handle_info(_msg, state), do: {:noreply, state}

  defp start(%{reading: nil, resting: nil, root: root, read: read} = state) do
    marker = self()
    {pid, ref} = spawn_monitor(fn -> send(marker, {:marks, self(), root, read.(root)}) end)
    %{state | reading: {pid, ref, now()}, again: false}
  end

  defp start(state), do: %{state | again: true}

  defp tell(state, root, marks, why) do
    said? = why != nil and why == state.why
    if why && not said?, do: Logger.warning("geex tree: " <> why)
    unless marks == :failed and said?, do: send(state.notify, {:geex_tree_marks, root, marks})
    %{state | why: why}
  end

  defp rest(%{reading: {_, _, began}} = state) do
    rested = Process.send_after(self(), :rested, rest_ms(now() - began, state.rest_ms))
    %{state | reading: nil, resting: rested}
  end

  @doc """
  How long to wait after a question that took `took` ms, at least `least`.

      iex> {Geex.Tree.Marker.rest_ms(30, 1_000), Geex.Tree.Marker.rest_ms(400, 1_000)}
      {1_000, 3_600}
  """
  @spec rest_ms(non_neg_integer(), non_neg_integer()) :: non_neg_integer()
  def rest_ms(took, least), do: max(least, @rest_times * took)

  defp now, do: System.monotonic_time(:millisecond)
end
