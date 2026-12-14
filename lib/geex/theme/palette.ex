defmodule Geex.Theme.Palette do
  @moduledoc """
  The editor-chrome colours of a theme — everything that is *not* a syntax
  capture ([ADR-0023](../../../doc/adr/0023-theming-and-extension-loading.md)):
  the editor background/foreground, line numbers, the active line, the cursor,
  and the selection. Colours are opaque `{:rgb, …}` (alpha already flattened), or for the
  built-in terminal palette (`Geex.Theme.Terminal`) `:default` and `{:ansi, n}`.

  `panel` is the background of what is around the files, so that it can be told from them: the tree,
  and what opens at the bottom (the edits pane, a command's output, the pickers and the minibuffer). A
  theme sets it as `"panel"`; one that doesn't gets its `bg` a little darker (`Geex.Theme.panel_bg/2`,
  ADR-0023's 2026-12-13 amendment).

  `picked` is the background of what is picked in a list: the highlighted row of the tree, the
  edits pane, a command's output, the pickers and the settings view, and the shown tab of a pane
  without focus. A theme sets it as `"picked"`; one that doesn't gets its `active_line_bg`, or where
  that is about the colour of what is around it, one that stands out (`Geex.Theme.picked_bg/4`).

  `cursor` also colours the terminal's own cursor, when it is a real colour
  (`Geex.TerminalIO.set_cursor/1`).

  `mark` is the attrs added to a picked row, the selection and the minibuffer's line: `[]` for a theme
  with real colours there, and `[:reverse]` for the terminal palette when it doesn't know the
  terminal's background, so the pick still shows.

  `search` is the background of a search's other matches on screen (ADR-0053's 2026-11-13
  amendment): a theme sets it as `"search"`; one that doesn't gets the colour halfway between
  its background and its selection. `nil` (the terminal palette without the terminal's
  background, where the selection is reverse video) draws them underlined instead.

  `typescript` is the background under TypeScript-only syntax ([ADR-0056](../../../doc/adr/0056-a-background-under-typescript-only-syntax.md)
  §5): a theme sets it as `"typescript"`; one that doesn't gets TypeScript's blue (`#3178C6`)
  mixed 18% into its background (`Geex.Theme.typescript_bg/1`). `nil` (the terminal palette
  without the terminal's background) draws none.

  `accent` is a light blue for what is yours or in hand: what is installed in the `Alt+Y` view
  (a grammar, a theme, the theme in use), the dot of a file open in a tab in the tree, and the
  highlighted entry of the tree or the edits pane while it has focus (ADR-0040 §7). A theme file
  sets it as
  `"accent"`; one that doesn't gets ANSI bright cyan when dark, blue when light.

  `changed` and `new` are the names of the files git says changed, and has no earlier version of, in
  the tree ([ADR-0060](../../../doc/adr/0060-what-git-says-in-the-tree.md)): a yellow and a green. A
  theme sets them as `"changed"` and `"new"`; one that doesn't gets the yellow and the green it draws
  code in, or if it has none, a pair that reads on a dark background, or on a light one. The terminal
  palette's are the terminal's own.
  """

  @enforce_keys [:bg, :fg]
  defstruct [
    :bg,
    :fg,
    :line_number,
    :active_line_number,
    :active_line_bg,
    :picked,
    :panel,
    :cursor,
    :selection,
    search: nil,
    typescript: nil,
    accent: {:ansi, 14},
    changed: {:ansi, 3},
    new: {:ansi, 2},
    mark: []
  ]

  @type t :: %__MODULE__{
          bg: Geex.Cell.colour(),
          fg: Geex.Cell.colour(),
          line_number: Geex.Cell.colour(),
          active_line_number: Geex.Cell.colour(),
          active_line_bg: Geex.Cell.colour(),
          picked: Geex.Cell.colour(),
          panel: Geex.Cell.colour(),
          cursor: Geex.Cell.colour(),
          selection: Geex.Cell.colour(),
          search: Geex.Cell.colour() | nil,
          typescript: Geex.Cell.colour() | nil,
          accent: Geex.Cell.colour(),
          changed: Geex.Cell.colour(),
          new: Geex.Cell.colour(),
          mark: [Geex.Cell.attr()]
        }
end
