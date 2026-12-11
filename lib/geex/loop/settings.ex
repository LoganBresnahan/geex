defmodule Geex.Loop.Settings do
  @moduledoc """
  The settings view, `Alt+Y` ([ADR-0040](../../../doc/adr/0040-bare-geex-and-the-catalog.md) §7):
  a full-screen view with five tabs.

    * **Languages** — the catalog's grammars: name, size, and installed, available, an update,
      or installing. Enter (or a click) installs or updates one.
    * **Themes** — the built-in terminal theme, the catalog's and the installed ones. Moving
      the highlight previews a theme live; Enter (or a click) chooses it, installing it first
      if it isn't yet, and geex keeps the choice (`Geex.Settings`). Leaving without choosing
      puts the theme back.
    * **Keys** — every key (`Geex.Loop.KeyHelp`); typing filters it.
    * **Commands** — every command typed after `Alt+M` (`Geex.Command.Catalog`, the palette's
      list), how it is typed, its keys (`Geex.Loop.Bindings`, ADR-0047) and what it does;
      typing filters it, by a key too (roadmap item 18.6).
    * **General** — the mouse, whether the tree and the edits pane start shown, the tab size,
      closing pairs and keeping the indent as you type, whether a save adds a final newline, the
      background under TypeScript-only syntax (ADR-0056 §6), and where geex keeps its settings,
      packages and caches.

  Esc or `Alt+Y` closes it; Tab, Left, Right, `Alt+J` and `Alt+L` move between tabs; Up, Down,
  `Alt+I` and `Alt+K` move the highlight; the mouse clicks tabs and rows and scrolls (ADR-0039).

  This module is the view's state, how a key or a click changes it (`key/3`, `click/4`), which
  rows it shows (`rows/2`) and how it is drawn (`draw/4`). What an action does to the editor
  (an install, a theme, the mouse) is the loop's, from the action `key/3` returns.
  """

  alias Geex.{Catalog, Cell, Installed, Screen, Width}
  alias Geex.Command.Catalog, as: Commands
  alias Geex.Loop.{Bindings, KeyHelp}

  @tabs [:languages, :themes, :keys, :commands, :general]
  @labels %{
    languages: "Languages",
    themes: "Themes",
    keys: "Keys",
    commands: "Commands",
    general: "General"
  }
  # The tabs typing searches.
  @searched [:keys, :commands]

  defstruct tab: :languages, sel: 0, top: 0, query: "", message: nil

  @type tab :: :languages | :themes | :keys | :commands | :general
  @type t :: %__MODULE__{
          tab: tab(),
          sel: non_neg_integer(),
          top: non_neg_integer(),
          query: String.t(),
          message: String.t() | nil
        }

  @type action ::
          :none
          | :close
          | :quit
          | {:install, String.t()}
          | {:preview_theme, String.t()}
          | {:choose_theme, String.t()}
          | {:update_theme, String.t()}
          | {:toggle, atom()}

  @doc """
  The view, opened on `tab`; with `select`, that row's name highlighted (the language a file
  just opened needs, say).
  """
  @spec open(tab(), map(), String.t() | nil) :: t()
  def open(tab \\ :languages, ctx \\ %{}, select \\ nil) do
    view = %__MODULE__{tab: tab}
    rows = rows(view, ctx)
    sel = Enum.find_index(rows, &(&1[:name] == select)) || current_row(rows)
    %{view | sel: sel}
  end

  # On Themes, the theme in use; elsewhere, the top.
  defp current_row(rows), do: Enum.find_index(rows, &(&1[:current] == true)) || 0

  ## Rows

  @doc """
  The rows the view's tab shows, each a map with `:name` (what an action names, if anything),
  `:cells` (the columns drawn), on Themes `:current`, and on Languages and Themes `:installed`:
  a package that is installed (an update or not), or the theme in use, drawn in the palette's
  `accent` colour. `ctx` is what the editor knows:
  `:theme_id`, `:mouse`, `:tree_shown`, `:edits_shown`, `:installing` (a set of names).
  """
  @spec rows(t(), map()) :: [map()]
  def rows(%__MODULE__{tab: :languages}, ctx) do
    installing = Map.get(ctx, :installing, MapSet.new())

    for e <- Catalog.grammars() do
      status =
        cond do
          e["name"] in installing -> "installing…"
          pkg = Installed.grammar(e["name"]) -> package_status(pkg)
          true -> "available"
        end

      %{
        name: e["name"],
        cells: [Geex.Markdown.label(e), kb(e["size"]), status],
        status: status,
        installed: status in ["installed", "update available"]
      }
    end
  end

  def rows(%__MODULE__{tab: :themes}, ctx) do
    installing = Map.get(ctx, :installing, MapSet.new())
    current = Map.get(ctx, :theme_id)
    catalog = Map.new(Catalog.themes(), &{&1["name"], &1})
    installed = Map.new(Installed.themes(), &{&1["name"], &1})
    names = Geex.Theme.names() |> Enum.concat(Map.keys(catalog)) |> Enum.uniq()

    for name <- names do
      status =
        cond do
          name == Geex.Theme.Terminal.name() -> "built in: your terminal's colours"
          name in installing -> "installing…"
          pkg = installed[name] -> package_status(pkg)
          true -> "available"
        end

      display = (catalog[name] || installed[name] || %{})["display"]
      label = if is_binary(display), do: display, else: name

      %{
        name: name,
        cells: [label, status, if(name == current, do: "✓ in use", else: "")],
        status: status,
        current: name == current,
        installed: name == current or status in ["installed", "update available"]
      }
    end
  end

  def rows(%__MODULE__{tab: :keys, query: query}, ctx) do
    for {group, keys, what} <- KeyHelp.search(query, bindings(ctx)),
        do: %{name: nil, cells: [keys, what, group]}
  end

  # Each command with its keys (ADR-0047); typing ranks as the palette does (ADR-0048): a good
  # name match, then the commands of the key the query names (`alt+k`, `enter`), then the rest.
  def rows(%__MODULE__{tab: :commands, query: query}, ctx) do
    b = bindings(ctx)
    keyed? = &Bindings.names_key?(b, Commands.commands(&1), query)

    for entry <- Commands.search(query, keyed?),
        do: %{name: nil, cells: [Commands.typed(entry), keys_of(b, entry), entry.description]}
  end

  # What geex starts with, as `settings.json` keeps it (`ctx.saved`): not this session's state,
  # which `mouse`, `Alt+T` and `Alt+E` change without keeping. A tree or edits pane left unset
  # shows when the terminal is wide enough.
  def rows(%__MODULE__{tab: :general}, ctx) do
    saved = Map.get(ctx, :saved, %{})

    at_start = fn key, unset ->
      case saved[key] do
        true -> "on"
        false -> "off"
        _ -> unset
      end
    end

    [
      %{
        name: :mouse,
        cells: ["Mouse", at_start.("mouse", "on"), "at start; Enter turns it over"]
      },
      %{
        name: :tree,
        cells: ["File tree", at_start.("tree", "auto"), "at start (auto: wide terminals)"]
      },
      %{
        name: :edits,
        cells: ["Edits pane", at_start.("edits", "auto"), "at start (auto: wide terminals)"]
      },
      %{
        name: :tab_size,
        cells: [
          "Tab size",
          "#{Map.get(ctx, :tab_size, 2)}",
          "Tab's spaces (a tab-indented file gets a tab), a tab's width; Enter: 2, 4, 8"
        ]
      },
      %{
        name: :indent_with,
        cells: [
          "Indent with",
          indent_label(Map.get(ctx, :indent_with, :follow)),
          "Tab and Enter; Makefiles always tabs; Enter: follow, spaces, tabs"
        ]
      },
      %{
        name: :auto_close,
        cells: [
          "Close pairs",
          at_start.("auto_close", "on"),
          "( [ { ' \" ` typed with their closer"
        ]
      },
      %{
        name: :auto_indent,
        cells: [
          "Auto-indent",
          at_start.("auto_indent", "on"),
          "Enter keeps the indent, one more after an opener"
        ]
      },
      %{
        name: :final_newline,
        cells: [
          "Final newline",
          at_start.("final_newline", "off"),
          "every save adds one if missing"
        ]
      },
      %{
        name: :trim_whitespace,
        cells: [
          "Trim whitespace",
          at_start.("trim_trailing_whitespace", "on"),
          "every save trims trailing spaces and tabs; not Markdown, diffs or patches"
        ]
      },
      %{
        name: :typescript_background,
        cells: [
          "TypeScript",
          at_start.("typescript_background", "on"),
          "a background under TypeScript-only syntax, the theme's colour"
        ]
      },
      %{
        name: :search_key,
        cells: [
          "Alt+Shift+Q",
          search_key_label(Map.get(ctx, :search_key, :search_project)),
          "search-project skips build and dependency folders; search-all reads everything"
        ]
      },
      %{name: nil, cells: ["Settings", tilde(Geex.Settings.path()), ""], left_cut: 1},
      %{name: nil, cells: ["Packages", tilde(Installed.root()), ""], left_cut: 1},
      %{
        name: nil,
        cells: ["Compiled grammars", tilde(Geex.Highlight.Grammars.cache_dir() || "(off)"), ""],
        left_cut: 1
      }
    ]
  end

  defp search_key_label(:search_all), do: "search-all"
  defp search_key_label(_), do: "search-project"

  defp indent_label(:follow), do: "follow the file"
  defp indent_label(other), do: Atom.to_string(other)

  # `~` for the home directory, so a path fits.
  defp tilde(path) do
    home = System.user_home() || ""

    if home != "" and String.starts_with?(path, home <> "/"),
      do: "~" <> String.replace_prefix(path, home, ""),
      else: path
  end

  defp package_status(pkg),
    do: if(Installed.update?(pkg), do: "update available", else: "installed")

  defp kb(size) when is_integer(size), do: "#{div(size + 1023, 1024)} KB"
  defp kb(_), do: ""

  ## Keys

  @doc """
  A key in the view: the view as it is now, and what the editor should do. `rows` are the
  rows shown, `h` the screen's height (for scrolling). A bound key comes as the command it runs
  (`{:cmd, :up}`, ADR-0047); the view's own keys (Enter, Esc, Tab, typing) as they are.
  """
  @spec key(t(), tuple(), [map()], pos_integer()) :: {t(), action()}
  def key(view, event, rows, h) do
    case event do
      {:key, :esc} ->
        {view, :close}

      {:cmd, :settings} ->
        {view, :close}

      {:cmd, :quit} ->
        {view, :quit}

      {:key, :tab} ->
        {switch(view, +1), :none}

      # The editor's motion commands, whatever keys run them (ADR-0047): right and left switch
      # tabs, up and down move the highlight. A bound key is never typed into the search.
      {:cmd, :right} ->
        {switch(view, +1), :none}

      {:cmd, :left} ->
        {switch(view, -1), :none}

      {:cmd, :up} ->
        move(view, -1, rows, h)

      {:cmd, :down} ->
        move(view, +1, rows, h)

      {:cmd, :top} ->
        move(view, -view.sel, rows, h)

      {:cmd, :bottom} ->
        move(view, length(rows), rows, h)

      {:key, :enter} ->
        {view, act(view, rows)}

      {:key, :backspace} when view.tab in @searched ->
        {search(view, String.slice(view.query, 0..-2//1)), :none}

      # A paste into the search: its first line (the review of roadmap item 19).
      {:paste, text} when view.tab in @searched ->
        line =
          text |> String.split(["\r\n", "\r", "\n"], parts: 2) |> hd() |> String.slice(0, 200)

        {search(view, view.query <> line), :none}

      {:char, g} when view.tab in @searched ->
        {search(view, view.query <> g), :none}

      _ ->
        {view, :none}
    end
  end

  defp bindings(ctx), do: Map.get(ctx, :keys) || Bindings.defaults()

  # An entry's keys; a family (`tab N`'s nine) as its first and last.
  defp keys_of(bindings, entry) do
    commands = Commands.commands(entry)
    Bindings.labels(bindings, commands, range: length(commands) > 1)
  end

  defp switch(view, step) do
    i = Enum.find_index(@tabs, &(&1 == view.tab))
    tab = Enum.at(@tabs, Integer.mod(i + step, length(@tabs)))
    %{view | tab: tab, sel: 0, top: 0, message: nil}
  end

  @doc """
  After a tab change (or rows that moved): highlight the row named `name`, else on Themes the
  theme in use, else the top. The caller passes the new tab's rows.
  """
  @spec reselect(t(), [map()], term()) :: t()
  def reselect(view, rows, name \\ nil) do
    sel =
      (name && Enum.find_index(rows, &(&1[:name] == name))) || current_row(rows)

    %{view | sel: sel, top: 0}
  end

  defp search(view, query), do: %{view | query: query, sel: 0, top: 0}

  defp move(view, step, rows, h) do
    sel = max(min(view.sel + step, length(rows) - 1), 0)
    view = scroll(%{view | sel: sel}, h)
    {view, preview(view, rows)}
  end

  # On Themes, the highlighted theme is shown as you move.
  defp preview(%{tab: :themes, sel: sel}, rows) do
    case Enum.at(rows, sel) do
      %{name: name, status: status} when status not in ["available", "installing…"] ->
        {:preview_theme, name}

      _ ->
        :none
    end
  end

  defp preview(_view, _rows), do: :none

  defp act(%{sel: sel} = view, rows) do
    case {view.tab, Enum.at(rows, sel)} do
      {:languages, %{name: name, status: status}}
      when status in ["available", "update available"] ->
        {:install, name}

      # An installed theme with an update: Enter updates it, then chooses it, as the footer says.
      {:themes, %{name: name, status: "update available"}} ->
        {:update_theme, name}

      {:themes, %{name: name}} ->
        {:choose_theme, name}

      {:general, %{name: id}}
      when id in [
             :mouse,
             :tree,
             :edits,
             :tab_size,
             :indent_with,
             :auto_close,
             :auto_indent,
             :final_newline,
             :trim_whitespace,
             :typescript_background,
             :search_key
           ] ->
        {:toggle, id}

      _ ->
        :none
    end
  end

  # Keep the highlight within the list's rows on screen.
  defp scroll(view, h) do
    n = list_height(h)

    cond do
      view.sel < view.top -> %{view | top: view.sel}
      view.sel >= view.top + n -> %{view | top: view.sel - n + 1}
      true -> view
    end
  end

  @doc "Say `message` on the view's message line."
  @spec say(t(), String.t() | nil) :: t()
  def say(view, message), do: %{view | message: message}

  ## The mouse

  @doc """
  A press at `{x, y}`: a tab (switch to it), or a row (highlight it, and act as Enter does), or
  the wheel (`:up`/`:down`, scroll the highlight). Returns the view and the action.
  """
  @spec mouse(t(), map(), [map()], {pos_integer(), pos_integer()}) :: {t(), action()}
  def mouse(view, %{action: :wheel, button: button}, rows, {_w, h}) when button in [:up, :down] do
    {view, action} = move(view, if(button == :up, do: -3, else: 3), rows, h)
    {view, action}
  end

  def mouse(view, %{action: :press, button: :left, x: x, y: y}, rows, {w, h}) do
    cond do
      y == 0 ->
        case Enum.find(tab_spans(w), fn {_tab, x0, x1} -> x >= x0 and x < x1 end) do
          {tab, _, _} -> {%{view | tab: tab, sel: 0, top: 0, message: nil}, :none}
          nil -> {view, :none}
        end

      y >= 2 and y < 2 + list_height(h) and view.top + y - 2 < length(rows) ->
        view = %{view | sel: view.top + y - 2}
        action = act(view, rows)
        action = if action == :none, do: preview(view, rows), else: action
        {view, action}

      true ->
        {view, :none}
    end
  end

  def mouse(view, _event, _rows, _size), do: {view, :none}

  ## Drawing

  # The rows a list has: the screen less the tabs, the rule, the message and the help line. None
  # on a screen too short for them; then a click lands on no row.
  defp list_height(h), do: max(h - 4, 0)

  # Each tab's label on the top row: `{tab, x0, x1}`.
  defp tab_spans(_w) do
    {spans, _x} =
      Enum.map_reduce(@tabs, 1, fn tab, x ->
        width = Width.string(" #{@labels[tab]} ")
        {{tab, x, x + width}, x + width + 1}
      end)

    spans
  end

  @doc """
  Draw the view over the whole `w` × `h` screen in `palette`'s colours. The highlighted row and
  the current tab use the palette's active-line colour (or its `mark`). An installed row's text
  is in the palette's `accent` colour, highlighted or not: the highlight is its background
  (or reverse video), so both show. A row, a message or the help line too long for the screen
  ends in "…" where it is cut.
  """
  @spec draw(t(), [map()], Geex.Theme.Palette.t(), {pos_integer(), pos_integer()}, Bindings.t()) ::
          Screen.t()
  def draw(view, rows, pal, {w, h}, bindings \\ Bindings.defaults()) do
    plain = %Cell{char: " ", fg: pal.fg, bg: pal.bg}
    dim = %Cell{fg: pal.line_number, bg: pal.bg}
    picked = %Cell{fg: pal.fg, bg: pal.active_line_bg, attrs: pal.mark}

    screen = Screen.fill_rect(Screen.new(w, h), 0, 0, w, h, plain)

    screen =
      Enum.reduce(tab_spans(w), screen, fn {tab, x, _}, acc ->
        style =
          if tab == view.tab, do: %Cell{fg: pal.fg, bg: pal.bg, attrs: [:reverse]}, else: dim

        Screen.draw_text(acc, x, 0, " #{@labels[tab]} ", style)
      end)

    rule =
      if view.tab in @searched,
        do: " Search: " <> view.query <> "▏",
        else: String.duplicate("─", w)

    screen = Screen.draw_text(screen, 0, 1, clip(rule, w), dim)
    widths = column_widths(rows, w)

    # The highlight stays on screen, even after the terminal shrank.
    %{top: top} = scroll(view, h)

    screen =
      rows
      |> Enum.with_index()
      |> Enum.slice(top, list_height(h))
      |> Enum.with_index(2)
      |> Enum.reduce(screen, fn {{row, i}, y}, acc ->
        style = if i == view.sel, do: picked, else: %Cell{fg: pal.fg, bg: pal.bg}
        style = if row[:installed], do: %{style | fg: pal.accent}, else: style

        # The padding at the end carries nothing (the row's background is filled), so only text
        # past the edge is cut.
        line =
          row.cells
          |> fit_left(row[:left_cut], widths, w - 1)
          |> Enum.zip(widths)
          |> Enum.map_join("  ", fn {cell, width} -> pad(cell, width) end)
          |> String.trim_trailing(" ")

        acc
        |> Screen.fill_rect(0, y, w, 1, %{style | char: " "})
        |> Screen.draw_text(1, y, cut(line, w - 1), style)
      end)

    screen =
      if view.message,
        do:
          Screen.draw_text(screen, 1, h - 2, cut(view.message, w - 1), %Cell{
            fg: pal.cursor,
            bg: pal.bg
          }),
        else: screen

    footer = cut(help(view.tab, bindings), w)

    Screen.draw_text(screen, 0, h - 1, footer, %Cell{
      fg: pal.fg,
      bg: pal.bg,
      attrs: [:reverse]
    })
    |> Screen.fill_rect(Width.string(footer), h - 1, w, 1, %Cell{
      char: " ",
      fg: pal.fg,
      bg: pal.bg,
      attrs: [:reverse]
    })
  end

  # The footer names the keys the bindings give (ADR-0047): the arrows always, then any chord
  # bound to left and right, and to `settings`.
  defp help(tab, b) do
    tabs = "← →" <> also(b, [:left, :right]) <> " tabs"
    closes = "Esc" <> also(b, [:settings]) <> " closes"

    case tab do
      :languages -> " Enter installs or updates · #{tabs} · #{closes} "
      :themes -> " ↑ ↓ preview · Enter chooses · Esc puts it back · #{tabs} "
      :general -> " Enter turns it on or off · #{tabs} · #{closes} "
      _searched -> " type to search · #{tabs} · #{closes} "
    end
  end

  defp also(b, commands) do
    case for(c <- commands, k <- Bindings.keys(b, c), not match?({:key, _}, k), do: k) do
      [] -> ""
      chords -> " or " <> Enum.map_join(chords, " ", &Bindings.label/1)
    end
  end

  # Each column as wide as its widest cell, the last taking what's left.
  defp column_widths([], _w), do: []

  # Each column as wide as its widest cell, a path that is cut to fit aside (`left_cut`).
  defp column_widths(rows, _w) do
    rows
    |> Enum.map(fn row ->
      for {cell, i} <- Enum.with_index(row.cells),
          do: if(row[:left_cut] == i, do: 0, else: Width.string(cell))
    end)
    |> Enum.zip_with(&Enum.max/1)
  end

  defp pad(text, width), do: text <> String.duplicate(" ", max(width - Width.string(text), 0))

  # A cell that must keep its end (a path's file name): cut from the left, with "…", to what the
  # line leaves it.
  defp fit_left(cells, nil, _widths, _w), do: cells

  defp fit_left(cells, i, widths, w) do
    # What the line leaves the cell: the columns before it, and the separators around it.
    before = widths |> Enum.take(i) |> Enum.sum()
    room = max(w - before - 2 * i, 1)

    List.update_at(cells, i, fn cell ->
      if Width.string(cell) <= room, do: cell, else: "…" <> take_end(cell, room - 1)
    end)
  end

  defp take_end(text, n) do
    text
    |> String.graphemes()
    |> Enum.reverse()
    |> Enum.reduce_while({"", 0}, fn g, {acc, used} ->
      gw = Width.string(g)
      if used + gw > n, do: {:halt, {acc, used}}, else: {:cont, {g <> acc, used + gw}}
    end)
    |> elem(0)
  end

  defp clip(text, w) do
    if Width.string(text) <= w, do: text, else: take(text, w)
  end

  # Cut to `w` columns with "…" at the end, so a cut text doesn't read as all there is (BUG-29:
  # descriptions stopped mid-word at the screen's edge).
  defp cut(text, w) do
    cond do
      Width.string(text) <= w -> text
      w < 1 -> ""
      true -> take(text, w - 1) <> "…"
    end
  end

  defp take(text, w) do
    text
    |> String.graphemes()
    |> Enum.reduce_while({"", 0}, fn g, {acc, n} ->
      gw = Width.string(g)
      if n + gw > w, do: {:halt, {acc, n}}, else: {:cont, {acc <> g, n + gw}}
    end)
    |> elem(0)
  end
end
