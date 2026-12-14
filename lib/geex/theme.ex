defmodule Geex.Theme do
  @moduledoc """
  A theme: capture name → `Style` (syntax) plus a `Palette` (editor chrome).

  [ADR-0023](../../doc/adr/0023-theming-and-extension-loading.md): a theme is
  **swappable data, never code**. Its vocabulary is the **tree-sitter capture
  name** (the engine↔theme contract from
  [ADR-0021](../../doc/adr/0021-capability-connections.md)) — *not* any external
  format. External formats (Zed/Helix/VS Code) are importer-adapters that
  produce this struct; because Zed/Helix already key on tree-sitter captures,
  that import is near-lossless (`Geex.Theme.Import.Zed`).

  A theme is **loaded from a JSON data file**, not written in code — `load/1`
  reads + validates one, and `named/1` loads an installed one ([ADR-0040](../../doc/adr/0040-bare-geex-and-the-catalog.md):
  geex ships none; Birds of Paradise, the author's Zed port, is in the catalog). `default/0` is
  the built-in terminal theme (`Geex.Theme.Terminal`), code rather than a file. The native
  shape:

      {
        "name": "Birds of Paradise",
        "appearance": "dark",
        "palette": { "bg": "#372725", "fg": "#E6E1C4", ... },
        "syntax": {
          "keyword": "#EF5D32",                         // bare hex = fg only
          "comment": { "fg": "#6B4E32", "italic": true } // object adds attrs
        }
      }

  Resolution is **longest-prefix**: a capture like `string.escape` falls back to
  `string` if the theme doesn't style the more specific name, and
  `comment.doc.__attribute__` falls back through `comment.doc` to `comment`. Markdown's markup
  has two sets of names: its grammar's (`text.title`), which fall back to Zed's (`title`).
  """

  alias Geex.Theme.{Palette, Style}

  @enforce_keys [:name, :appearance, :styles, :palette]
  defstruct [:name, :appearance, :styles, :palette]

  @type appearance :: :dark | :light
  @type t :: %__MODULE__{
          name: String.t(),
          appearance: appearance(),
          styles: %{optional(String.t()) => Style.t()},
          palette: Palette.t()
        }

  # What Markdown's grammar captures its markup as (nvim-treesitter's names), and what a theme
  # ported from Zed styles the same thing as.
  @zed %{
    "text.title" => "title",
    "text.emphasis" => "emphasis",
    "text.strong" => "emphasis.strong",
    "text.uri" => "link_uri",
    "text.reference" => "link_text"
  }

  @doc """
  Resolve a capture name to a `Style` via longest-prefix fallback, or `nil` if
  neither it nor any prefix is styled (the renderer then leaves default fg).

      iex> {:ok, theme} = Geex.Theme.from_json(%{
      ...>   "name" => "t",
      ...>   "palette" => %{"bg" => "#000000", "fg" => "#FFFFFF"},
      ...>   "syntax" => %{"string" => "#00FF00", "title" => "#FF0000"}
      ...> })
      iex> colour = fn name -> with %{fg: fg} <- Geex.Theme.style_for(theme, name), do: fg end
      iex> {colour.("string.escape"), colour.("text.title"), colour.("text.uri")}
      {{:rgb, 0, 255, 0}, {:rgb, 255, 0, 0}, nil}
  """
  @spec style_for(t(), String.t()) :: Style.t() | nil
  def style_for(%__MODULE__{styles: styles}, capture) when is_binary(capture) do
    case {styles, @zed} do
      {%{^capture => style}, _} -> style
      {_, %{^capture => zed}} -> resolve(styles, zed) || resolve(styles, capture)
      _ -> resolve(styles, capture)
    end
  end

  defp resolve(styles, capture) do
    case Map.fetch(styles, capture) do
      {:ok, style} ->
        style

      :error ->
        case drop_last_segment(capture) do
          :done -> nil
          shorter -> resolve(styles, shorter)
        end
    end
  end

  defp drop_last_segment(capture) do
    case String.split(capture, ".") do
      [_only] -> :done
      parts -> parts |> Enum.drop(-1) |> Enum.join(".")
    end
  end

  ## Loading (themes are data — ADR-0023)

  @doc """
  geex's default theme: the built-in terminal theme, the user's own terminal colours, before
  it knows the terminal's background (ADR-0040 §1). geex ships no theme file.
  """
  @spec default() :: t()
  def default, do: Geex.Theme.Terminal.theme(nil)

  @doc """
  The themes there are by name: the built-in `"terminal"` (`Geex.Theme.Terminal`, the terminal's
  own colours, ADR-0040) and each installed one.
  """
  @spec names() :: [String.t()]
  def names do
    installed = Enum.map(Geex.Installed.themes(), & &1["name"])
    terminal = Geex.Theme.Terminal.name()
    # The built-in name always means the built-in theme.
    [terminal | Enum.sort(Enum.uniq(installed) -- [terminal])]
  end

  @doc """
  Load the installed theme named `name` (ADR-0040 §4). The built-in `"terminal"` theme isn't a
  file; see `Geex.Theme.Terminal`.
  """
  @spec named(String.t()) :: {:ok, t()} | {:error, term()}
  def named(name) when is_binary(name) do
    case Geex.Installed.theme(name) do
      %{"dir" => dir} -> load(Path.join(dir, name <> ".json"))
      nil -> {:error, {:not_installed, name}}
    end
  end

  @doc """
  Load + validate a native theme JSON file. Returns `{:ok, t}` or `{:error, reason}`
  (`{:read, posix}` / `{:bad_json, _}` / `{:missing, field}` / `{:bad_color, where,
  value}` / …) — never raises on a bad file.
  """
  @spec load(Path.t()) :: {:ok, t()} | {:error, term()}
  def load(path) when is_binary(path) do
    with {:ok, content} <- read(path),
         {:ok, data} <- decode(content) do
      from_json(data)
    end
  end

  # The captures an agent session's colour is picked from, in this order: colours every theme
  # gives and draws readable on its background (2026-11-13), not the theme's plain foreground
  # or background. None of them is red under the terminal theme; a theme whose keywords or tags
  # are red (gruvbox's, One Dark's) gives that red too.
  @agent_captures ~w(keyword string function type number tag)

  @doc """
  The colours agent sessions are told apart by: the foregrounds of a few syntax captures, each
  once, in order, leaving out the theme's own foreground and background. Under the terminal
  theme they are ANSI colours (magenta, green, blue, cyan, yellow), never truecolor. A theme with
  none of them gives its cursor colour alone.

      iex> Geex.Theme.agent_colours(Geex.Theme.default())
      [ansi: 5, ansi: 2, ansi: 4, ansi: 6, ansi: 3]
  """
  @spec agent_colours(t()) :: [term()]
  def agent_colours(%__MODULE__{palette: pal} = theme) do
    colours =
      @agent_captures
      |> Enum.map(&(style_for(theme, &1) || %Style{}).fg)
      |> Enum.reject(&(&1 in [nil, :default, pal.fg, pal.bg]))
      |> Enum.uniq()

    if colours == [], do: [pal.cursor], else: colours
  end

  @doc """
  The colour of an agent writer, the same every time for the same session (the harness and the
  session id, hashed), or `nil` for anyone else: you, an outside writer, a line as loaded.
  Only an attested writer (`{:agent, _}`) or an MCP edit (`{:llm, _}`) has one (invariant 6:
  nothing is inferred). Two sessions can share a colour; the status line names them apart.

      iex> t = Geex.Theme.default()
      iex> a = {:agent, %{harness: "claude-code", session: "7ccbf3d1-aaaa"}}
      iex> Geex.Theme.agent_colour(t, a) == Geex.Theme.agent_colour(t, a)
      true
      iex> Geex.Theme.agent_colour(t, a) in Geex.Theme.agent_colours(t)
      true
      iex> {Geex.Theme.agent_colour(t, :external), Geex.Theme.agent_colour(t, :human)}
      {nil, nil}
  """
  @spec agent_colour(t(), term()) :: term() | nil
  def agent_colour(theme, {:agent, %{} = who}),
    do: pick(theme, {Map.get(who, :harness), Map.get(who, :session)})

  def agent_colour(theme, {:llm, name}), do: pick(theme, {:llm, name})
  def agent_colour(_theme, _writer), do: nil

  defp pick(theme, key) do
    colours = agent_colours(theme)
    Enum.at(colours, :erlang.phash2(key, length(colours)))
  end

  @doc "Build a theme from a decoded native-format map (the validating core)."
  @spec from_json(map()) :: {:ok, t()} | {:error, term()}
  def from_json(%{} = data) do
    with {:ok, name} <- req_string(data, "name"),
         {:ok, appearance} <- appearance(data),
         {:ok, palette} <- build_palette(data, appearance),
         {:ok, syntax} <- build_syntax(Map.get(data, "syntax", %{}), palette.bg) do
      {:ok, %__MODULE__{name: name, appearance: appearance, palette: palette, styles: syntax}}
    end
  end

  def from_json(_), do: {:error, :not_a_theme_object}

  defp read(path) do
    case File.read(path) do
      {:ok, content} -> {:ok, content}
      {:error, posix} -> {:error, {:read, posix}}
    end
  end

  defp decode(content) do
    case JSON.decode(content) do
      {:ok, data} -> {:ok, data}
      {:error, reason} -> {:error, {:bad_json, reason}}
    end
  end

  defp req_string(data, key) do
    case Map.fetch(data, key) do
      {:ok, v} when is_binary(v) -> {:ok, v}
      {:ok, v} -> {:error, {:bad_field, key, v}}
      :error -> {:error, {:missing, key}}
    end
  end

  defp appearance(data) do
    case Map.get(data, "appearance", "dark") do
      "dark" -> {:ok, :dark}
      "light" -> {:ok, :light}
      other -> {:error, {:bad_appearance, other}}
    end
  end

  defp build_palette(%{"palette" => pal}, appearance) when is_map(pal) do
    with {:ok, bg} <- req_color(pal, "bg", nil),
         {:ok, fg} <- req_color(pal, "fg", bg),
         {:ok, line_number} <- opt_color(pal, "line_number", bg, bg),
         {:ok, active_line_number} <- opt_color(pal, "active_line_number", bg, fg),
         {:ok, active_line_bg} <- opt_color(pal, "active_line_bg", bg, bg),
         {:ok, picked} <- opt_color(pal, "picked", bg, active_line_bg),
         {:ok, panel} <- opt_color(pal, "panel", bg, bg),
         {:ok, cursor} <- opt_color(pal, "cursor", bg, fg),
         {:ok, selection} <- opt_color(pal, "selection", bg, fg),
         {:ok, search} <- opt_color(pal, "search", bg, halfway(bg, selection)),
         {:ok, typescript} <- opt_color(pal, "typescript", bg, typescript_bg(bg)),
         {:ok, accent} <- opt_color(pal, "accent", bg, accent_default(appearance)),
         {:ok, changed} <- opt_color(pal, "changed", bg, changed_default(appearance)),
         {:ok, new} <- opt_color(pal, "new", bg, new_default(appearance)) do
      {:ok,
       %Palette{
         bg: bg,
         fg: fg,
         line_number: line_number,
         active_line_number: active_line_number,
         active_line_bg: active_line_bg,
         picked: picked,
         panel: panel,
         cursor: cursor,
         selection: selection,
         search: search,
         typescript: typescript,
         accent: accent,
         changed: changed,
         new: new
       }}
    end
  end

  defp build_palette(_, _appearance), do: {:error, {:missing, "palette"}}

  # A search's other matches, for a theme that doesn't say: halfway from the background to the
  # selection, dimmer than the selection (the current match) itself.
  defp halfway({:rgb, r, g, b}, {:rgb, r2, g2, b2}),
    do: {:rgb, div(r + r2, 2), div(g + g2, 2), div(b + b2, 2)}

  defp halfway(_bg, _selection), do: nil

  @typescript_blue {0x31, 0x78, 0xC6}

  @doc """
  The background under TypeScript-only syntax for a theme that doesn't set its palette's
  `"typescript"` (ADR-0056 §5): TypeScript's blue, `#3178C6`, mixed 18% into the background
  `bg`, each channel rounded half up. `nil` for a background that isn't a colour (the terminal's
  own, unknown).

      iex> Geex.Theme.typescript_bg({:rgb, 0x37, 0x27, 0x25})
      {:rgb, 0x36, 0x36, 0x42}
      iex> Geex.Theme.typescript_bg(:default)
      nil
  """
  @spec typescript_bg(Geex.Cell.colour()) :: Geex.Cell.colour() | nil
  def typescript_bg({:rgb, r, g, b}) do
    {blue_r, blue_g, blue_b} = @typescript_blue
    {:rgb, mix18(r, blue_r), mix18(g, blue_g), mix18(b, blue_b)}
  end

  def typescript_bg(_bg), do: nil

  defp mix18(from, blue), do: div(from * 82 + blue * 18 + 50, 100)

  # A theme that doesn't say: the terminal's light blue on a dark theme (bright cyan, which
  # Windows Terminal's Campbell draws #61D6D6), its blue on a light one, where cyan washes out.
  defp accent_default(:dark), do: {:ansi, 14}
  defp accent_default(:light), do: {:ansi, 4}

  # A yellow and a green (ADR-0060). Not the terminal's: those are made for its own background, and on
  # a light theme's many a yellow can't be read.
  defp changed_default(:dark), do: {:rgb, 0xD2, 0x99, 0x22}
  defp changed_default(:light), do: {:rgb, 0x9A, 0x67, 0x00}

  defp new_default(:dark), do: {:rgb, 0x3F, 0xB9, 0x50}
  defp new_default(:light), do: {:rgb, 0x1A, 0x7F, 0x37}

  defp build_syntax(syntax, bg) when is_map(syntax) do
    Enum.reduce_while(syntax, {:ok, %{}}, fn {capture, spec}, {:ok, acc} ->
      case style(spec, bg, capture) do
        {:ok, st} -> {:cont, {:ok, Map.put(acc, capture, st)}}
        {:error, _} = err -> {:halt, err}
      end
    end)
  end

  defp build_syntax(_, _bg), do: {:error, {:bad_field, "syntax", :not_a_map}}

  # A syntax spec is a bare hex string (fg only) or an object {fg, bg?, attrs…}.
  defp style(hex, bg, capture) when is_binary(hex) do
    with {:ok, fg} <- color(hex, bg, capture), do: {:ok, %Style{fg: fg}}
  end

  defp style(%{} = obj, bg, capture) do
    with {:ok, fg} <- req_color(obj, "fg", bg, capture),
         {:ok, bg_c} <- opt_color(obj, "bg", bg, :default, capture) do
      {:ok, %Style{fg: fg, bg: bg_c, attrs: attrs(obj)}}
    end
  end

  defp style(other, _bg, capture), do: {:error, {:bad_style, capture, other}}

  defp attrs(obj) do
    for {key, attr} <- [
          {"bold", :bold},
          {"italic", :italic},
          {"underline", :underline},
          {"dim", :dim},
          {"reverse", :reverse}
        ],
        Map.get(obj, key) == true,
        do: attr
  end

  # Colour helpers. `label` is what an error names (a palette key or a capture).
  defp req_color(map, key, bg, label \\ nil) do
    case Map.fetch(map, key) do
      {:ok, hex} -> color(hex, bg, label || key)
      :error -> {:error, {:missing, dotted(label, key)}}
    end
  end

  defp opt_color(map, key, bg, default, label \\ nil) do
    case Map.fetch(map, key) do
      {:ok, hex} -> color(hex, bg, label || key)
      :error -> {:ok, default}
    end
  end

  defp color(hex, bg, label) do
    case Geex.Color.parse(hex, bg) do
      {:ok, rgb} -> {:ok, rgb}
      :error -> {:error, {:bad_color, label, hex}}
    end
  end

  defp dotted(nil, key), do: key
  defp dotted(label, _key), do: label
end
