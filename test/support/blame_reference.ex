defmodule Geex.BlameReference do
  @moduledoc """
  What the blame and the document of a history are, written out plainly: every command applied over
  the base, the blame taken along. `Geex.History` keeps states on the way and starts an undo from
  one of them (ADR-0058 §4); its tests hold it to this.
  """

  alias Geex.{Blame, EditorState, Runner}

  @doc """
  `commands`, oldest first, replayed over `base`, whose lines were written by `base_blame` (nobody,
  when not given): `{:ok, editor, blame}`, or the first error with its command.
  """
  def replay(%EditorState{} = base, commands, base_blame \\ nil) do
    start = base_blame || Blame.new(EditorState.doc(base))

    Enum.reduce_while(commands, {:ok, base, start}, fn command, {:ok, editor, blame} ->
      case Runner.apply_command(command, editor) do
        {:ok, next} ->
          {before, later} = {EditorState.doc(editor), EditorState.doc(next)}
          {:cont, {:ok, next, Blame.step(blame, before, later, Blame.writer(command))}}

        {:error, reason} ->
          {:halt, {:error, {reason, command}}}
      end
    end)
  end
end
