defmodule Geex.Highlight.Additions do
  @moduledoc """
  geex's additions to a package's `highlights.scm`, for what the package's own query colours as
  something plainer than it is ([ADR-0023](../../../doc/adr/0023-theming-and-extension-loading.md)'s
  2026-12-17 amendment). The packages stay as upstream publishes them; these ship with geex, as the
  TypeScript query does (ADR-0056 §2), and are compiled after the package's query into the one
  handle (`Geex.Highlight.Grammars.handle/1`). `mix geex.catalog`'s load check compiles them against
  the grammars it builds, so a release of one that renames a node they name is caught there.

  Their captures are names the grammars use already, which a theme resolves as it does the
  package's own (`Geex.Theme.style_for/2`). Of two captures over the same bytes, the one with more
  dots is drawn (`Geex.Highlight.Layers`), so an addition wins over the package's capture of the
  same node.

  - **A regex in JavaScript, TypeScript and TSX** is `string.special` in their packages, a name
    other grammars use for a symbol or a key. geex captures it as `string.special.regex` too,
    Ruby's name for one, which a theme ported from Zed styles as `string.regex`. Its two slashes
    are in it, as Ruby's are: the packages' rule for the operator `/` takes them too.
  """

  @regex ~S"""
  ;; geex: a regex is a regex (ADR-0023's 2026-12-17 amendment)
  (regex) @string.special.regex
  (regex "/" @string.special.regex)
  """

  @queries %{"javascript" => @regex, "typescript" => @regex, "tsx" => @regex}

  @doc """
  geex's additions to `language`'s highlights, or `nil` for a language it adds nothing to.

      iex> Geex.Highlight.Additions.query("tsx") == Geex.Highlight.Additions.query("javascript")
      true
      iex> Geex.Highlight.Additions.query("ruby")
      nil
  """
  @spec query(String.t()) :: String.t() | nil
  def query(language) when is_binary(language), do: Map.get(@queries, language)
end
