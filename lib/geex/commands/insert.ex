defmodule Geex.Commands.Insert do
  @moduledoc """
  Insert text at a `{line, col}` position: the simplest command, to read the whole
  spine by: macro → struct → field-spec → `parse/1` → `Geex.Dispatch` →
  `Geex.EditorState` → `Geex.Buffer.Doc`.
  """

  use Geex.Command

  alias Geex.Buffer.Doc
  alias Geex.EditorState

  command :insert do
    description "Insert text at a (line, col) position"
    arg :line, :integer, description: "0-based line index"
    arg :col, :integer, description: "0-based column (grapheme) index"
    arg :text, :string, description: "Text to insert (may contain newlines)"

    run cmd, state do
      EditorState.update_doc(state, &Doc.insert(&1, {cmd.line, cmd.col}, cmd.text))
    end
  end
end
