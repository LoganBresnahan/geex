defmodule Geex.View do
  @moduledoc """
  What the current tab looks at: the active buffer and the cursor in it, held by `Geex.Session`
  (ADR-0014 §2). A cursor never lives on the buffer: the same buffer in another tab has its own,
  which `Geex.Loop.Panes` keeps with each tab's scroll (ADR-0038). The selection is the key
  loop's (`Geex.Loop.State`, ADR-0029).
  """

  defstruct buffer_pid: nil, cursor: {0, 0}

  @type cursor :: {non_neg_integer(), non_neg_integer()}

  @type t :: %__MODULE__{buffer_pid: pid() | nil, cursor: cursor()}
end
