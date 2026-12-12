defmodule Geex.Loop.Reads do
  @moduledoc """
  What a frame is drawn from besides the loop's own state (`Geex.Loop.State`): what the loop read
  for it from the processes that have it. `Geex.Loop` makes one for each frame, and the drawing
  (`Geex.Loop.Frame`) reads nothing itself, so each thing is asked for once a frame and a frame
  can be drawn with no editor running.

  - `layout` — where the tree, the file panes and the band go (`Geex.Layout.resolve/3`).
  - `active` — the current buffer as a key reads it (`Geex.Session.view/0`), or `nil`.
  - `views` — each file pane's text and cursor, by the pane's id (`Geex.Buffer.view/2`); none for
    a pane with no tab, with a preview, or whose buffer is gone.
  - `files` — each buffer in a tab, by its pid (`t:file/0`), or `nil` for one that is gone.
  - `entries` — the edits pane's entries (`Geex.Loop.EditsPane.entries/3`), while it is shown.
  - `root` — the project's root, which the tree's rows are named from.
  - `candidates` — what the palette's popup lists, while one is open.
  - `now` — the time, in monotonic milliseconds, for how long a command has run.

  Two reads depend on how far a pane scrolls, which drawing it works out, so they are functions
  it calls for the part it shows:

  - `spans` — `(buffer, byte ranges)`: the highlighting there (`t:Geex.Highlight.Paint.highlight/0`).
  - `blame` — `(buffer, from, count)`: who last wrote those lines (`Geex.Buffer.blame/3`).
  """

  alias Geex.Highlight.Paint

  defstruct layout: nil,
            active: nil,
            views: %{},
            files: %{},
            entries: [],
            root: nil,
            candidates: [],
            now: 0,
            spans: nil,
            blame: nil

  @typedoc """
  A buffer in a tab: its `Geex.Buffer.status/1`, and `preview?`, whether the markdown preview can
  be offered for it.
  """
  @type file :: %{
          required(:path) => String.t() | nil,
          required(:dirty) => boolean(),
          required(:preview?) => boolean(),
          optional(atom()) => term()
        }

  @type t :: %__MODULE__{
          layout: Geex.Layout.t() | nil,
          active: map() | nil,
          views: %{pos_integer() => map()},
          files: %{pid() => file() | nil},
          entries: [Geex.Loop.EditsPane.entry()],
          root: String.t() | nil,
          candidates: [map()],
          now: integer(),
          spans: (pid(), [{non_neg_integer(), non_neg_integer()}] -> Paint.highlight()) | nil,
          blame: (pid() | nil, non_neg_integer(), non_neg_integer() -> [Geex.Blame.entry()]) | nil
        }
end
