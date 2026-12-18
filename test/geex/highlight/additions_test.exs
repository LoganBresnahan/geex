defmodule Geex.Highlight.AdditionsTest do
  # geex's additions to a package's highlights (ADR-0023's 2026-12-17 amendment): with the
  # catalog's TypeScript package, what a byte is given, by the one rule (ADR-0059 §5), and the
  # colour a theme gives it.
  use ExUnit.Case, async: true

  alias Geex.Highlight.{Layers, Syntax}
  alias Geex.Theme

  doctest Geex.Highlight.Additions

  # The capture that wins the byte at `word`'s first place in `text`.
  defp drawn(text, language, word) do
    {:ok, syntax} = Syntax.read(text, language, [{0, byte_size(text)}])
    {:ok, found} = Syntax.whole(syntax)
    {at, _} = :binary.match(text, word)
    bytes = Layers.bytes(found, [{at, at + 1}], & &1, fn _, name -> name end, fn _, n -> n end)
    bytes[at]
  end

  test "a regex in TypeScript is a regex, in the colour a theme has for one" do
    text = "const r = /^a\\d+$/gi;\nconst s = \"plain\";\n"

    # The package's query has it as `string.special`, as other grammars have a symbol.
    for word <- ["^a", "+$", "gi"],
        do: assert(drawn(text, "typescript", word) == "string.special.regex")

    # Its slashes too, which the package's rule for the operator `/` takes; a division stays one.
    assert drawn(text, "typescript", "/^") == "string.special.regex"
    assert drawn(text, "typescript", "/gi") == "string.special.regex"
    assert drawn("const h = w / 2;\n", "typescript", "/") == "operator"
    assert drawn(text, "typescript", "\"plain") == "string"

    birds = Geex.Fixtures.birds()

    assert Theme.style_for(birds, "string.special.regex") ==
             Theme.style_for(birds, "string.regex")

    refute Theme.style_for(birds, "string.regex") == Theme.style_for(birds, "string.special")
  end
end
