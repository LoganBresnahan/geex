defmodule Geex.Runner do
  @moduledoc """
  The pure half of the one shared path ([ADR-0014](../../doc/adr/0014-editor-state-and-dispatch-ownership.md)):
  run a command against an `%Geex.EditorState{}`, or a recorded list of them.

  `apply_command/2` runs one already-stamped `%Command{}` and returns `{:ok, state} |
  {:error, reason}`. It does not stamp provenance and touches no process: the transport stamps
  the command (`Geex.Command.put_meta/2`) before it ever reaches here. `replay/2` folds a
  recorded command list over it. Because it re-runs the recorded values without re-stamping
  (each command keeps its original `meta.at`), replay is deterministic: the free, no-LLM
  regression backbone (§15c).

  `Geex.Dispatch` is the other half, the door every actor uses: it finds the buffer, whose
  process runs the command through here (by way of `Geex.History`) and records it. They are two
  modules so that the pure core (this module, the commands, `Geex.History`, `Geex.Blame` …)
  reaches no process, even through a module it only half uses; `test/geex/purity_test.exs` reads
  the compiled code to check it.
  """

  alias Geex.EditorState

  @doc """
  Apply one (already provenance-stamped) command to `state`. Pure.

  Returns `{:ok, state}` or `{:error, reason}`. A command whose `run/2` returns an
  unexpected shape becomes `{:error, {:bad_run_return, other}}`, and one that **raises
  or exits** is contained as `{:error, {:command_crashed, info}}` — so a buggy or
  adversarial command can never crash the owning `Geex.Buffer` process or violate the
  "a failing command leaves state and history untouched" invariant.
  """
  @spec apply_command(struct(), EditorState.t()) :: {:ok, EditorState.t()} | {:error, term()}
  def apply_command(command, %EditorState{} = state) when is_struct(command) do
    case command.__struct__.run(command, state) do
      {:ok, %EditorState{} = next} -> {:ok, next}
      {:error, reason} -> {:error, reason}
      other -> {:error, {:bad_run_return, other}}
    end
  rescue
    exception -> {:error, {:command_crashed, Exception.message(exception)}}
  catch
    kind, value -> {:error, {:command_crashed, inspect({kind, value})}}
  end

  @doc """
  Re-apply a recorded command list to `state`, preserving each command's `meta`.

  Returns `{:ok, state}` or `{:error, {reason, command}}` for the first failure.
  Deterministic: it re-runs recorded values, it does not re-stamp them (§15c).
  """
  @spec replay(EditorState.t(), [struct()]) ::
          {:ok, EditorState.t()} | {:error, {term(), struct()}}
  def replay(%EditorState{} = state, commands) when is_list(commands) do
    Enum.reduce_while(commands, {:ok, state}, fn command, {:ok, acc} ->
      case apply_command(command, acc) do
        {:ok, next} -> {:cont, {:ok, next}}
        {:error, reason} -> {:halt, {:error, {reason, command}}}
      end
    end)
  end
end
