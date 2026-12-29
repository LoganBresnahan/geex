defmodule Geex.Highlight.AdditionsTest do
  # geex's additions to a package's highlights (ADR-0023's 2026-12-17 and 2026-12-29 amendments):
  # with the catalog's TypeScript and Ruby packages, what a byte is given, by the one rule
  # (ADR-0059 §5), and the colour a theme gives it.
  use ExUnit.Case, async: true

  alias Geex.Highlight.{Layers, Syntax}
  alias Geex.Theme

  doctest Geex.Highlight.Additions

  # The capture that wins the byte at `word`'s first place in `text`.
  defp drawn(text, language, word), do: text |> all_drawn(language, word) |> hd()

  # And at each of its places.
  defp all_drawn(text, language, word) do
    {:ok, syntax} = Syntax.read(text, language, [{0, byte_size(text)}])
    {:ok, found} = Syntax.whole(syntax)

    for {at, _} <- :binary.matches(text, word) do
      bytes = Layers.bytes(found, [{at, at + 1}], & &1, fn _, name -> name end, fn _, n -> n end)
      bytes[at]
    end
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

  @special "keyword.other.special-method"

  test "Ruby's methods that read as keywords are drawn as VS Code draws them" do
    for word <- ~w(initialize new loop include extend prepend raise fail attr_reader attr_writer
                   attr_accessor attr catch throw private private_class_method module_function
                   public public_class_method protected refine using) do
      # Alone, with an argument, after a receiver, and in an interpolation.
      for text <- [
            "#{word}\n",
            "#{word} :x\n",
            "Foo::Bar.#{word}(1)\n",
            ~S|"a #{| <> word <> ~S|}"|
          ],
          do: assert({text, drawn(text, "ruby", word)} == {text, @special})
    end

    for word <- ~w(require require_relative),
        do: assert(drawn("#{word} 'set'\n", "ruby", word) == @special)

    # Other methods are methods, and so is one that only begins or ends like a listed one.
    for {text, word} <- [
          {"xs.each\n", "each"},
          {"load 'x'\n", "load"},
          {"xs.include?(1)\n", "include?"},
          {"renew 1\n", "renew"}
        ],
        do: assert({text, drawn(text, "ruby", word)} == {text, "function.method"})

    # In the keywords' colour.
    for theme <- [Geex.Fixtures.birds(), Theme.default()],
        do: assert(Theme.style_for(theme, @special) == Theme.style_for(theme, "keyword"))
  end

  test "a listed Ruby name that isn't a call of the method keeps its colour" do
    # Where it is defined.
    for text <- ["def new\nend\n", "def self.new(a) = a\n", "def new=(v)\nend\n"],
        do: assert({text, drawn(text, "ruby", "new")} == {text, "function.method.definition"})

    # And while it is being typed, an error to the grammar until its `end`.
    for text <- [
          "class A\n  def new",
          "class A\n  def new(a, b\nend\n",
          "class A\n  def new(a)\n    @a = a\n",
          "class A\n  def self.new(\nend\n"
        ],
        do: assert({text, drawn(text, "ruby", "new")} == {text, "function.method.definition"})

    # A local, but not the method of that name called on it.
    text = "xs.each { |attr| attr.attr }\n"

    assert all_drawn(text, "ruby", "attr") == [
             "variable.parameter",
             "variable.parameter",
             @special
           ]

    assert all_drawn("new = 1\np new\n", "ruby", "new") == ["variable", "variable"]

    # A symbol, a key and a keyword argument.
    for text <- ["send(:new)\n", "{ new: 1 }\n"],
        do: assert(drawn(text, "ruby", "new") == "string.special.symbol")

    refute drawn("def go(new: 1)\nend\n", "ruby", "new") == @special

    # Rails' `params.require` isn't Ruby's `require`.
    refute drawn("params.require(:user)\n", "ruby", "require") == @special
  end
end
