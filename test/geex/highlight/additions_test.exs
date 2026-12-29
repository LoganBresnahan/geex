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

  test "what an atom names in Erlang is drawn as that, not as an atom" do
    text = ~S"""
    -module(cart).
    -behaviour(gen_server).
    -author("x").
    -import(lists, [foldl/3]).
    -record(line, {price = 1.5}).
    -define(_GUARD, true).
    -define(debug, true).
    -spec total([line()]) -> number().
    total(Items) when is_list(Items) ->
        maybe {ok, X} ?= stock:check(Items, fun sum/2), #line{price = X} end,
        ?_GUARD, #{key => _Unused}, half / 2.
    """

    for {word, capture} <- [
          {"cart", "module.special.symbol"},
          {"gen_server", "module.special.symbol"},
          {"lists", "module.special.symbol"},
          {"stock", "module.special.symbol"},
          {"foldl", "function.special.symbol"},
          {"total(", "function.special.symbol"},
          {"total(Items)", "function.special.symbol"},
          {"is_list", "function.special.symbol"},
          {"check", "function.special.symbol"},
          {"sum", "function.special.symbol"},
          {"half", "function.special.symbol"},
          {"line,", "type.special.symbol"},
          {"line{", "type.special.symbol"},
          {"price =", "property.special.symbol"},
          {"author", "keyword.special.symbol"},
          {"debug", "keyword.directive.symbol"},
          {"_GUARD,", "constant.macro"},
          {"1.5", "number"},
          {"maybe", "keyword"},
          {"?=", "operator"},
          {"=>", "operator"},
          # What names nothing is an atom still, and a variable that goes unused is one.
          {"ok", "string.special.symbol"},
          {"key", "string.special.symbol"},
          {"_Unused", "comment.discard"}
        ],
        do: assert({word, drawn(text, "erlang", word)} == {word, capture})

    # Each place a macro's name stands.
    assert all_drawn(text, "erlang", "_GUARD") == ["constant.macro", "constant.macro"]

    # `1` over a name is no function's arity unless it is a `/`.
    assert drawn("f() -> ok == 1.\n", "erlang", "ok") == "string.special.symbol"

    # A function's name, while its body is being typed.
    assert drawn("total([H | _]) ->\n    case H of\n", "erlang", "total") ==
             "function.special.symbol"

    # Not the atom before a `fun` being typed.
    for text <- ["f() ->\n    {ok, fun(X)", "f() ->\n    case g() of\n        ok -> fun(X) ->"],
        do: assert({text, drawn(text, "erlang", "ok")} == {text, "string.special.symbol"})

    # A macro with arguments is no constant.
    assert all_drawn("-define(ADD(A), A + 1).\nf() -> ?ADD(2).\n", "erlang", "ADD") ==
             ["keyword.directive", "keyword.directive"]

    # The rarer places a name stands.
    text = ~S"""
    #!/usr/bin/env escript
    -import_record(shop, [aisle]).
    -export_record([basket]).
    -ifdef(testing).
    -ifndef(shipping).
    -endif.
    -endif.
    -type price() :: number().
    -callback handle(term()) -> ok.
    -spec outside:known(term()) -> ok.
    f(X) ->
        {X#line.cost, #depot:crate{}, ?lower, lists:map}.
    """

    for {word, capture} <- [
          {"#!", "comment"},
          {"shop", "module.special.symbol"},
          {"aisle", "type.special.symbol"},
          {"basket", "type.special.symbol"},
          {"testing", "keyword.directive.symbol"},
          {"shipping", "keyword.directive.symbol"},
          {"price", "function.special.symbol"},
          {"handle", "function.special.symbol"},
          {"outside", "module.special.symbol"},
          {"known", "function.special.symbol"},
          {"cost", "property.special.symbol"},
          {"crate", "type.special.symbol"},
          {"depot", "module.special.symbol"},
          {"lower", "keyword.directive.symbol"},
          {"map", "function.special.symbol"}
        ],
        do: assert({word, drawn(text, "erlang", word)} == {word, capture})

    # What the package's query leaves out.
    text = ~S"""
    -feature(maybe_expr, enable).
    -deprecated([old/1]).
    -nominal small() :: 1..9.
    -export_record([basket]).
    -import_record(shop, [aisle]).
    f(M, B) ->
        M#{a := 1, b => 2},
        maybe {ok, C} ?= g(), C end,
        [X || <<X>> <= B],
        [X || X <:- M && Y <- B],
        [X || <<X>> <:= B].
    """

    for word <- ~w(feature deprecated nominal export_record import_record) ++ ["maybe {"],
        do: assert({word, drawn(text, "erlang", word)} == {word, "keyword"})

    for word <- ~w(.. := => ?= <= <:- && <:=),
        do: assert({word, drawn(text, "erlang", word)} == {word, "operator"})

    # In a theme with a colour for each, what they name.
    birds = Geex.Fixtures.birds()

    for name <- ["function", "module", "type", "property", "keyword"] do
      style = Theme.style_for(birds, "#{name}.special.symbol")
      assert style == Theme.style_for(birds, name)
      refute style == Theme.style_for(birds, "string.special.symbol")
    end
  end
end
