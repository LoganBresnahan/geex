defmodule Geex.Highlight.Injections do
  @moduledoc """
  Where a text has other languages in it, what tree-sitter calls *injections*
  ([ADR-0059](../../../doc/adr/0059-keep-the-syntax-tree.md) §4): the code and the markup in a
  Markdown file, a script or a style in HTML, HEEx in Elixir and Elixir in HEEx.

  The queries are geex's own, kept for the grammars it knows as the preview's are (ADR-0043 §4).
  `mix geex.catalog` compiles each against the grammar it builds, so a release of one that renames
  a node is caught there. In a query:

  - a capture named for a grammar (`@heex`) is text read with it;
  - where the text itself names the language, as a fenced code block does, `@language` is the name
    and `@content` the code;
  - a `@hole` is a part of either that is the outer language's: the `> ` each line of a quote
    starts with, or a list item's indent. A match has one at most, so a stretch with several is
    matched once for each, and once more with none.

  Not read: a template in JavaScript, a macro in Rust, Markdown in Elixir's docs. And each EEx
  tag is read by itself, so a block's `else` and `end`, in tags of their own, are names there.
  """

  alias Geex.Highlight.Ranges

  @queries %{
    "markdown" => ~S"""
    (inline) @markdown_inline
    (inline (block_continuation) @hole) @markdown_inline
    (pipe_table_cell) @markdown_inline

    (fenced_code_block
      (info_string (language) @language)
      (code_fence_content) @content)
    (fenced_code_block
      (info_string (language) @language)
      (code_fence_content (block_continuation) @hole) @content)

    (html_block) @html
    (html_block (block_continuation) @hole) @html

    (minus_metadata) @yaml
    (plus_metadata) @toml
    """,
    "html" => ~S"""
    (script_element (raw_text) @javascript)
    (style_element (raw_text) @css)
    """,
    "elixir" => ~S"""
    (sigil (sigil_name) @_name (quoted_content) @heex (#eq? @_name "H"))
    """,
    "heex" => ~S"""
    [(expression_value) (partial_expression_value) (ending_expression_value)] @elixir
    """
  }

  # The grammar a name in a text means, where it isn't the grammar's own.
  @aliases %{
    "sh" => "bash",
    "shell" => "bash",
    "console" => "bash",
    "zsh" => "bash",
    "js" => "javascript",
    "ts" => "typescript",
    "py" => "python",
    "rb" => "ruby",
    "ex" => "elixir",
    "exs" => "elixir",
    "iex" => "elixir",
    "md" => "markdown",
    "jsonc" => "json",
    "yml" => "yaml",
    "erl" => "erlang",
    "rs" => "rust"
  }

  @typedoc """
  A stretch of a text in another language: its bytes, the grammar's name, and the `parts` of it
  that are that language, counted from its start.
  """
  @type region :: %{
          from: non_neg_integer(),
          to: non_neg_integer(),
          language: String.t(),
          parts: [Ranges.range()]
        }

  @doc """
  geex's query for the languages inside `language`, or `nil` for a grammar it keeps none for.

      iex> Geex.Highlight.Injections.query("html") =~ "@javascript"
      true
      iex> Geex.Highlight.Injections.query("json")
      nil
  """
  @spec query(String.t()) :: String.t() | nil
  def query(language), do: @queries[language]

  @doc """
  The grammar that `name` means where a text names its language, as a fenced code block's first
  word does: the one table for the highlighter, the preview and `mix geex.render` (ADR-0043 §4).

      iex> Geex.Highlight.Injections.language("sh")
      "bash"
      iex> Geex.Highlight.Injections.language("Rust")
      "rust"
  """
  @spec language(String.t()) :: String.t()
  def language(name) do
    word = String.downcase(name)
    Map.get(@aliases, word, word)
  end

  @doc """
  Whether a language's colours are added to those of the text around it, as Markdown's markup is
  to a heading's, rather than put in their place, as code's are.
  """
  @spec over?(String.t()) :: boolean()
  def over?(language), do: language == "markdown_inline"

  @doc """
  The stretches that `matches` (`TreeSitterWasm.matches/4`'s, of `query/1`) found in `text`, in
  order, none overlapping another. Only `parts` of the text are its own language's, and what is
  outside them is in no stretch's parts either.

      iex> matches = [[{3, 5, "language"}, {6, 20, "content"}], [{3, 5, "language"}, {6, 20, "content"}, {10, 12, "hole"}]]
      iex> Geex.Highlight.Injections.regions(matches, "```ex\\na = 1\\n> b = 2\\n", [{0, 21}])
      [%{from: 6, to: 20, language: "elixir", parts: [{0, 4}, {6, 14}]}]
  """
  @spec regions([[TreeSitterWasm.span()]], String.t(), [Ranges.range()]) :: [region()]
  def regions(matches, text, parts) do
    matches
    |> Enum.map(&stretch(&1, text))
    |> Enum.group_by(fn {range, language, _holes} -> {range, language} end, &elem(&1, 2))
    |> Enum.sort()
    |> Enum.reduce({[], 0}, fn {{{from, to}, language}, holes}, {regions, last} ->
      own = {from, to} |> Ranges.without(Enum.concat(holes)) |> Ranges.cut(parts)

      if from >= last and own != [] do
        region = %{from: from, to: to, language: language, parts: Ranges.move(own, -from)}
        {[region | regions], to}
      else
        {regions, last}
      end
    end)
    |> elem(0)
    |> Enum.reverse()
  end

  # A match as the stretch it found, the language it names and its holes.
  defp stretch(match, text) do
    Enum.reduce(match, {nil, nil, []}, fn
      {from, to, "hole"}, {range, language, holes} ->
        {range, language, [{from, to} | holes]}

      {from, to, "language"}, {range, _language, holes} ->
        {range, language(binary_part(text, from, to - from)), holes}

      {from, to, "content"}, {_range, language, holes} ->
        {{from, to}, language, holes}

      {_from, _to, "_" <> _}, found ->
        found

      {from, to, language}, {_range, _language, holes} ->
        {{from, to}, language, holes}
    end)
  end
end
