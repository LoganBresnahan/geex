defmodule Geex.Loop.Verbs do
  @moduledoc """
  The **typed-verb parser** for the minibuffer's `:command` mode — the typed twin of
  `Geex.Loop.Keymap` ([ADR-0028](../../../doc/adr/0028-editor-shell-and-minibuffer.md)
  parity: every keyboard capability is also a typed command). Pure: one input string →
  one parsed verb; the loop applies it through the **same action vocabulary** the
  keymap resolves chords into, so `copy` and `Alt+C` converge on one code path.

  Grammar (case-insensitive, whitespace-trimmed). A name of more than one word is hyphenated
  (`select-all`, `search-project`); an argument comes after a space (`open PATH`, `tab N`,
  `search TEXT`), so `word back` is no command and `search all` searches the file for `all`
  (ADR-0047's 2026-11-13 amendment):

    * `42` / `line 42` — go to line ([ADR-0030](../../../doc/adr/0030-view-action-tool-category.md)
      `line` view action; the bare number is sugar). 1-based; `0` = the last line.
    * `copy` / `cut` / `paste` — the clipboard verbs (= `Alt+C`/`X`/`V`, ADR-0015).
    * `undo` / `redo` — the history operations (= `Alt+Z`/`Alt+Shift+Z`, ADR-0031).
    * `revert` / `revert-call` — take back the agent's (or outside) change under the cursor,
      one hunk (= `Alt+R`) or the whole change, every call a fast-forward took in with it
      (= `Alt+Shift+R`, ADR-0051), keeping later edits (ADR-0033 §7).
    * `highlight` / `select` — start a selection at the cursor (= `Alt+S`, ADR-0029);
      `highlight-all` / `select-all` — select the whole buffer (= `Alt+A`).
    * `save` — write the active buffer to disk (= `Ctrl-O`; an operation, ADR-0019); `save-all` —
      every one with unsaved edits; `cancel-save` — stop a save before it writes (ADR-0035).
    * `fast-forward` — take in the file's change on disk (= `Alt+D`, ADR-0034, ADR-0037).
    * `edits` / `tree` / `preview` — show or hide the edits pane / the file tree / a markdown
      file's preview (= `Alt+E` / `Alt+T` / `Alt+P`; `Alt+>` / `Alt+<` move between the panes).
      ADR-0034, ADR-0037, ADR-0043, ADR-0051.
    * `open PATH` — show a file, opening it if needed; a relative `PATH` is from the project
      root (and may not leave it), and keeps its case. `open` alone or `find` — the file finder (= `Alt+F`,
      ADR-0037). `buffers` — pick an open buffer. `close` — close this buffer (= `Alt+W`;
      asking y/n before discarding its unsaved edits). ADR-0034.
    * `new PATH` — create a file and open it (asking y/n before making a missing directory);
      `new DIR/` or `mkdir DIR` — make a directory; `delete` — delete this file, after a y/n;
      `rename PATH` / `mv PATH` — move this file, keeping its buffer, history and cursor
      (`rename` alone asks for the path). Their paths are from the project root and keep their
      case; one that leaves the root is refused unless it is absolute (`/…`, `~/…`). ADR-0019's
      2026-10-19 amendment.
    * `!COMMAND` — run a shell command in the project root, its output in the output pane;
      `!!` — run the last one again; `|COMMAND` — pipe the selection through a command and
      replace it with the output, one undoable edit. The command is kept as typed. ADR-0042.
    * `split` / `vsplit` — split the pane top and bottom / side by side (= `Alt+-` / `Alt+=`);
      `tab-next` / `tab-prev` / `tab N` — switch the pane's tab (= `Alt+.` / `Alt+,`; `tab N` has
      no key, ADR-0051). ADR-0038.
    * `mouse` — turn the mouse off, so the terminal selects and copies text itself, or back on
      (ADR-0039).
    * `theme` — list the themes; `theme NAME` — switch to one for this session, e.g. `theme
      terminal`, the terminal's own colours (ADR-0040).
    * `quit` / `exit` — leave the editor (= `Ctrl-X`).
    * `no` — the typed twin of Esc: clears a live selection (a plain cancel when
      nothing is selected). An empty line just cancels.
    * `search TEXT` / `search-project TEXT` / `search-all TEXT` (and their aliases `find-in-file`,
      `grep`) — the search, as if TEXT were typed in its prompt and Enter pressed; TEXT keeps its
      case (smart case reads it) and its inner spaces. Without TEXT, the prompt opens (ADR-0053).
    * `replace TEXT` / `replace-all TEXT` — replace the file search's matches in this file / the
      project search's in every file it listed, after a y/n; TEXT kept as a search's is (ADR-0053's
      2026-11-13 amendment).
    * every command that had only a key (ADR-0047): `up`, `word-back`, `line-start`, `page-down`,
      `resize-left`, `command-line`, `palette`, `grid`, `settings`, `pane-next`, `stop`,
      `line-break`, `indent`, `delete-back` … — `{:command, command}`, which the loop runs as its
      key would. Their names are the catalog's.

  Anything else is `:unknown`, which the loop says ("unknown command: …"). The names of the
  commands that had only a key, and of the searches, come from the catalog the palette lists
  ([`Geex.Command.Catalog`](../command/catalog.ex)); the rest are the clauses below, to be read
  from it too (roadmap item 2).
  """

  alias Geex.Coord

  # The names of the commands that run as their key does (ADR-0047), from the catalog.
  @commands for %{invoke: {:command, command}} = entry <- Geex.Command.Catalog.all(),
                name <- [entry.name | entry.aliases],
                into: %{},
                do: {name, command}

  # The search commands, by every name they are typed by, and the prompt each opens.
  @searches for %{invoke: {:command, mode}} = entry <- Geex.Command.Catalog.all(),
                mode in [:search, :search_project, :search_all],
                name <- [entry.name | entry.aliases],
                into: %{},
                do: {name, mode}

  @type verb ::
          {:line, non_neg_integer()}
          | {:action, atom() | {:tab, non_neg_integer()}}
          | {:open, String.t()}
          | {:new | :mkdir | :rename, String.t()}
          | {:shell | :pipe, String.t()}
          | {:command, term()}
          | {:search, :search | :search_project | :search_all, String.t()}
          | {:replace, :file | :all, String.t()}
          | :shell_again
          | :cancel
          | :unknown

  @type grid ::
          {:goto, Coord.t()}
          | {:copy, Coord.Range.t()}
          | {:cut, Coord.Range.t()}
          | :cancel
          | :unknown

  @doc """
  Parse one minibuffer input line into a verb. Pure.

      iex> Geex.Loop.Verbs.parse("new lib/New.ex")
      {:new, "lib/New.ex"}
      iex> Geex.Loop.Verbs.parse("new lib/util/")
      {:mkdir, "lib/util"}
      iex> Geex.Loop.Verbs.parse("mv b.ex")
      {:rename, "b.ex"}
  """
  @spec parse(String.t()) :: verb()
  def parse(input) when is_binary(input) do
    case String.trim(input) do
      "!!" -> :shell_again
      "!" <> cmd -> shell_verb(:shell, cmd)
      "|" <> cmd -> shell_verb(:pipe, cmd)
      trimmed -> parse_verb(trimmed)
    end
  end

  # A command line, kept as typed (ADR-0042).
  defp shell_verb(verb, cmd) do
    case String.trim(cmd) do
      "" -> :unknown
      cmd -> {verb, cmd}
    end
  end

  defp parse_verb(trimmed) do
    # A verb that takes a path, before the rest is lowercased: a path keeps its case.
    case String.split(trimmed, ~r/\s+/, parts: 2) do
      [verb, path] -> path_verb(String.downcase(verb), path)
      _ -> :lower
    end
    |> case do
      :lower -> trimmed |> String.downcase() |> do_parse()
      parsed -> parsed
    end
  end

  defp path_verb("open", path), do: {:open, path}
  # `new DIR/` makes a directory, as the tree's `a` does with a trailing `/` (ADR-0019).
  defp path_verb("new", path), do: new_or_mkdir(path)
  defp path_verb("mkdir", path), do: {:mkdir, trim_slash(path)}
  defp path_verb(verb, path) when verb in ["rename", "mv"], do: {:rename, path}
  # A search's text keeps its case too: smart case reads it (ADR-0053).
  defp path_verb(verb, text) when is_map_key(@searches, verb),
    do: {:search, Map.fetch!(@searches, verb), text}

  # A replacement keeps its case and inner spaces too (2026-11-13).
  defp path_verb("replace", text), do: {:replace, :file, text}
  defp path_verb("replace-all", text), do: {:replace, :all, text}

  defp path_verb(_verb, _path), do: :lower

  defp new_or_mkdir(path) do
    if String.ends_with?(path, "/") and trim_slash(path) != "",
      do: {:mkdir, trim_slash(path)},
      else: {:new, path}
  end

  defp trim_slash("/"), do: "/"
  defp trim_slash(path), do: String.trim_trailing(path, "/")

  @doc """
  Parse a `:grid`-mode line (ADR-0027): `copy`/`cut` over a coordinate **range**, `goto`
  (or a bare coordinate) over a single **coordinate**. The coordinates are *display columns*
  here (the ruler is up) — the loop casts `x` to a grapheme before resolving. `no`/empty
  cancels; a malformed line or the wrong shape for the verb (a coord where a range is needed)
  is `:unknown`. Pure — `Geex.Coord.parse/1` does the syntactic work.
  """
  @spec parse_grid(String.t()) :: grid()
  def parse_grid(input) when is_binary(input) do
    input |> String.trim() |> String.downcase() |> do_parse_grid()
  end

  defp do_parse_grid(""), do: :cancel
  defp do_parse_grid("no"), do: :cancel
  defp do_parse_grid("copy " <> rest), do: grid_range(rest, :copy)
  defp do_parse_grid("cut " <> rest), do: grid_range(rest, :cut)
  defp do_parse_grid("goto " <> rest), do: grid_coord(rest, :goto)
  # A bare coordinate (no verb) jumps the cursor there.
  defp do_parse_grid(rest), do: grid_coord(rest, :goto)

  defp grid_range(rest, verb) do
    case Coord.parse(rest) do
      {:ok, %Coord.Range{} = range} -> {verb, range}
      _ -> :unknown
    end
  end

  defp grid_coord(rest, verb) do
    case Coord.parse(rest) do
      {:ok, %Coord{} = coord} -> {verb, coord}
      _ -> :unknown
    end
  end

  defp do_parse(name) when is_map_key(@commands, name),
    do: {:command, Map.fetch!(@commands, name)}

  defp do_parse(""), do: :cancel
  # `no` is the true Esc twin: it *clears* a live selection (then the minibuffer closes
  # either way). With nothing selected it degrades to a plain cancel — same visible result.
  defp do_parse("no"), do: {:action, :select_clear}

  defp do_parse("line " <> rest), do: parse_line(String.trim(rest))

  defp do_parse("copy"), do: {:action, :copy}
  defp do_parse("cut"), do: {:action, :cut}
  defp do_parse("paste"), do: {:action, :paste}
  defp do_parse("undo"), do: {:action, :undo}
  defp do_parse("redo"), do: {:action, :redo}
  defp do_parse("revert"), do: {:action, :revert_hunk}
  defp do_parse("revert-call"), do: {:action, :revert_call}
  defp do_parse("highlight"), do: {:action, :select_start}
  defp do_parse("select"), do: {:action, :select_start}
  defp do_parse("highlight-all"), do: {:action, :select_all}
  defp do_parse("select-all"), do: {:action, :select_all}
  defp do_parse("save"), do: {:action, :save}
  defp do_parse("save-all"), do: {:action, :save_all}
  defp do_parse("cancel-save"), do: {:action, :cancel_save}
  # Bare, a replace asks for its text: the command line again, the query in it to edit.
  defp do_parse("replace"), do: {:replace, :file, ""}
  defp do_parse("replace-all"), do: {:replace, :all, ""}
  defp do_parse("fast-forward"), do: {:action, :fast_forward}
  # The file operations on the current file (ADR-0019's 2026-10-19 amendment): `delete` asks
  # y/n first; `rename` alone asks for the new path.
  defp do_parse("delete"), do: {:action, :delete_file}
  defp do_parse(verb) when verb in ["rename", "mv"], do: {:action, :rename_file}
  defp do_parse("buffers"), do: {:action, :buffers}
  defp do_parse("close"), do: {:action, :close}
  defp do_parse("edits"), do: {:action, :toggle_edits}
  defp do_parse("tree"), do: {:action, :toggle_tree}
  defp do_parse("preview"), do: {:action, :toggle_preview}
  defp do_parse("split"), do: {:action, :split_rows}
  defp do_parse("vsplit"), do: {:action, :split_cols}
  defp do_parse("tab-next"), do: {:action, :tab_next}
  defp do_parse("tab-prev"), do: {:action, :tab_prev}
  defp do_parse("tab " <> n), do: parse_tab(String.trim(n))
  # `open` with no path, or `find`: the file finder (= `Alt+F`, ADR-0037).
  defp do_parse("open"), do: {:action, :find_file}
  defp do_parse("find"), do: {:action, :find_file}
  defp do_parse("mouse"), do: {:action, :toggle_mouse}
  # `theme` lists the themes; `theme NAME` switches to one for this session (ADR-0040).
  defp do_parse("theme"), do: {:action, {:theme, nil}}
  defp do_parse("theme " <> name), do: {:action, {:theme, String.trim(name)}}
  defp do_parse("quit"), do: {:action, :quit}
  defp do_parse("exit"), do: {:action, :quit}

  # A bare number is go-to-line sugar (the original v1 minibuffer behaviour, kept).
  defp do_parse(input), do: parse_line(input)

  # Unsigned digit strings only: `Integer.parse` would also accept `-3`/`+5`/`-0`, and a
  # *signed* go-to-line is at best ambiguous (`-0` would silently mean "last line") — so a
  # sign is rejected, not interpreted.
  defp parse_line(<<c, _::binary>> = input) when c in ?0..?9 do
    case Integer.parse(input) do
      {n, ""} -> {:line, n}
      _ -> :unknown
    end
  end

  defp parse_line(_input), do: :unknown

  # `tab N`, 1-based as the tab bar numbers them.
  defp parse_tab(n) do
    case Integer.parse(n) do
      {i, ""} when i >= 1 -> {:action, {:tab, i - 1}}
      _ -> :unknown
    end
  end
end
