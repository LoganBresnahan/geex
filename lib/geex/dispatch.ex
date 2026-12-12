defmodule Geex.Dispatch do
  @moduledoc """
  The single shared path (ADR-0003, mcp-ai-integration.md §2): the door every actor's edits go
  through (minibuffer, MCP tool-call, in-pane agent, remote peer).

  `run/2` takes a provenance-stamped command, resolves the **active buffer** from
  `Geex.Session`, and asks that `Geex.Buffer` process to **gather → apply → scatter →
  record**: gather its `EditorState`, apply the command, scatter the new state back, and
  append the command to its one undo history. That happens atomically inside the buffer
  process, so distributed state never spreads the pure runner across processes (ADR-0014).

  The applying itself is `Geex.Runner`'s, which is pure and knows nothing of buffers.
  """

  @doc """
  Run a provenance-stamped `command` against the active buffer's `EditorState`,
  recording it in that buffer's one undo history. Returns `{:ok, snapshot}` (see
  `Geex.Buffer.snapshot/2`) or `{:error, reason}` — `{:error, :no_active_buffer}`
  if no buffer is active. `opts` as `Geex.Buffer.dispatch/3`'s: `reply: :view` answers with
  `Geex.Buffer.view/2`'s map instead, which the key loop reads (BUG-38).

  The transport is expected to have stamped provenance (`Geex.Command.put_meta/2`)
  before calling this — `run/2` does not stamp.
  """
  @spec run(struct(), keyword()) :: {:ok, map()} | {:error, term()}
  def run(command, opts \\ []) when is_struct(command) do
    case Geex.Session.active_buffer() do
      {:ok, pid} -> Geex.Buffer.dispatch(pid, command, opts)
      :error -> {:error, :no_active_buffer}
    end
  end

  @doc """
  `run/2` against a named buffer rather than the active one: `replace-all` changes files you
  aren't looking at (2026-11-13). The same door into the buffer's one history; `opts` as
  `Geex.Buffer.dispatch/3`'s (`expect_seq:`). Provenance is the caller's, as for `run/2`.
  """
  @spec run_on(pid(), struct(), keyword()) :: {:ok, map()} | {:error, term()}
  def run_on(pid, command, opts \\ []) when is_pid(pid) and is_struct(command),
    do: Geex.Buffer.dispatch(pid, command, opts)
end
