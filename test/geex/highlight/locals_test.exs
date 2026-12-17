defmodule Geex.Highlight.LocalsTest do
  # A grammar's locals (ADR-0061): a name defined in the text is drawn as its definition, and a
  # pattern marked `#is-not? local` isn't for it. With the catalog's Ruby and TypeScript packages,
  # whose locals.scm are upstream's: what a byte is given, by the one rule (ADR-0059 §5).
  use ExUnit.Case, async: true
  use ExUnitProperties

  alias Geex.Highlight.{Grammars, Layers, Syntax}
  alias Mix.Tasks.Geex.Catalog

  doctest Geex.Highlight.Locals

  # What the byte at the `nth` place `word` is at in `text`, as a word of its own, is given: the
  # capture that wins it.
  defp drawn(text, language, word, nth \\ 0) do
    {:ok, syntax} = Syntax.read(text, language, [{0, byte_size(text)}])
    {:ok, found} = Syntax.whole(syntax)
    at = text |> places(word) |> Enum.at(nth)

    bytes =
      Layers.bytes(found, [{at, at + 1}], & &1, fn _, name -> name end, fn _, name -> name end)

    bytes[at]
  end

  defp places(text, word) do
    after_word = if String.match?(word, ~r/\w$/), do: "(?!\\w)", else: ""
    regex = Regex.compile!("(?<!\\w)" <> Regex.escape(word) <> after_word)
    for [{at, _}] <- Regex.scan(regex, text, return: :index), do: at
  end

  describe "Ruby" do
    # The report that started it: every local was drawn as a method.
    @cart """
    def total(cart, tax)
      sum = 0
      cart.each { |i| sum += i.price }
      sum * tax + rate
    end
    """

    test "a local is a variable, and a parameter's uses are the parameter; a bare name that is none is a method" do
      assert drawn(@cart, "ruby", "sum") == "variable"
      assert drawn(@cart, "ruby", "sum", 1) == "variable"
      assert drawn(@cart, "ruby", "sum", 2) == "variable"
      assert drawn(@cart, "ruby", "cart") == "variable.parameter"
      assert drawn(@cart, "ruby", "cart", 1) == "variable.parameter"
      assert drawn(@cart, "ruby", "i|") == "variable.parameter"
      assert drawn(@cart, "ruby", "i.price") == "variable.parameter"
      assert drawn(@cart, "ruby", "tax", 1) == "variable.parameter"
      # Defined nowhere: a call of a method with no arguments.
      assert drawn(@cart, "ruby", "rate") == "function.method"
      assert drawn(@cart, "ruby", "price") == "function.method"
    end

    test "a method doesn't see the names around it; a block does" do
      text = "x = 1\ndef m\n  x\nend\n[1].each { x }\n"
      assert drawn(text, "ruby", "x") == "variable"
      assert drawn(text, "ruby", "x", 1) == "function.method"
      assert drawn(text, "ruby", "x", 2) == "variable"
    end

    test "a name used above its definition is no local there" do
      text = "puts y\ny = 2\nputs y\n"
      assert drawn(text, "ruby", "y") == "function.method"
      assert drawn(text, "ruby", "y", 2) == "variable"
    end

    # geex's additions (ADR-0061 §7, `Geex.Highlight.Locals`), one test each.
    test "a call's method name is never a local, with a receiver or arguments" do
      text = "name = 1\ncount = 2\nfoo = 3\nuser.name\nitems&.count\nfoo(1)\nfoo name\nA::foo\n"
      assert drawn(text, "ruby", "name", 1) == "function.method"
      assert drawn(text, "ruby", "count", 1) == "function.method"
      assert drawn(text, "ruby", "foo", 1) == "function.method"
      assert drawn(text, "ruby", "foo", 2) == "function.method"
      assert drawn(text, "ruby", "foo", 3) == "function.method"
      # What comes after the name is out of its scope: the argument, and a block's insides.
      assert drawn(text, "ruby", "name", 2) == "variable"
      assert drawn(text, "ruby", "user") == "function.method"
      block = "x = 1\nitems.each{ x }\nitems.each { |i| x }\n"
      assert drawn(block, "ruby", "x", 1) == "variable"
      assert drawn(block, "ruby", "x", 2) == "variable"
    end

    test "rescue => e and for x in define locals" do
      text = "begin\nrescue Foo => e\n  e\nend\nfor w in list\n  w\nend\n"
      assert drawn(text, "ruby", "e") == "variable"
      assert drawn(text, "ruby", "e", 1) == "variable"
      assert drawn(text, "ruby", "w") == "variable"
      assert drawn(text, "ruby", "w", 1) == "variable"
    end

    test "a pattern match's bindings are locals" do
      text = """
      case v
      in [a, *r] then a
      in {id: b} => all then b + all
      in c then c
      end
      v => z
      z
      v in u
      u
      """

      for {word, nth} <- [{"a", 1}, {"b", 1}, {"all", 1}, {"c", 1}, {"z", 1}, {"u", 1}] do
        assert drawn(text, "ruby", word, nth) == "variable", word
      end
    end

    test "def self.m, a class, a module and class << self don't see the names around them" do
      text =
        "x = 1\ndef self.s(q)\n  x\nend\nclass K\n  x\n  y = 2\n  y\nend\nmodule M\n  x\nend\nclass << self\n  x\nend\n"

      for nth <- 1..4, do: assert(drawn(text, "ruby", "x", nth) == "function.method", "x #{nth}")
      # A local of the class's own body is one there.
      assert drawn(text, "ruby", "y", 1) == "variable"
    end

    test "class Foo < x and class << x read x where they are; a class body's locals stay in it" do
      text =
        "base = Object\nclass Foo < base\n  z = 1\nend\nobj = Object.new\nclass << obj\nend\nz\n"

      assert drawn(text, "ruby", "base", 1) == "variable"
      assert drawn(text, "ruby", "obj", 1) == "variable"
      assert drawn(text, "ruby", "z", 1) == "function.method"
    end

    test "a class body that begins with def self.x: the method's names stay in the method" do
      # The verifier's F2: the body's scope opens first, as upstream's cursor has it.
      text =
        "class Foo\n  def self.build(options)\n    options\n  end\n  configure { options }\nend\n"

      assert drawn(text, "ruby", "options", 1) == "variable.parameter"
      assert drawn(text, "ruby", "options", 2) == "function.method"
    end

    test "left out: def x.m's x, inside the method's scope" do
      text = "obj = Object.new\ndef obj.greet; end\n"
      assert drawn(text, "ruby", "obj", 1) == "function.method"
    end

    test "_1 is a block's numbered parameter, never a method" do
      assert drawn("list.map { _1 + 1 }\n", "ruby", "_1") == "variable"
    end

    test "left out, as locals can't say them: it and in {name:}" do
      assert drawn("list.map { it }\n", "ruby", "it") == "function.method"
      text = "case v\nin {name:} then name\nend\n"
      assert drawn(text, "ruby", "name", 1) == "function.method"
    end
  end

  describe "TypeScript" do
    test "a local named as a builtin is no builtin; a parameter's uses are the parameter" do
      text = "function f(console: number) { return console + 1; }\nconsole.log(1);\n"
      assert drawn(text, "typescript", "console", 1) == "variable.parameter"
      assert drawn(text, "typescript", "console", 2) == "variable.builtin"
    end

    test "of names as particular as each other, a reference takes its definition's last" do
      # `Foo` is `variable`, `function` and `constructor`, all without a dot: the later pattern's.
      text = "const Foo = () => 1;\nFoo();\n"
      assert drawn(text, "typescript", "Foo") == drawn(text, "typescript", "Foo", 1)
      assert drawn(text, "typescript", "Foo", 1) == "constructor"
    end

    test "geex's additions: x =>, catch (e), for (const x of …) and imports define locals" do
      text = """
      const f = module => module;
      try { g(); } catch (console) { console; }
      for (const window of ws) { window; }
      import document from "m";
      import { a as arguments } from "m";
      import * as require from "n";
      document; arguments; require();
      """

      for word <- ~w(module console window document arguments require) do
        uses = length(places(text, word)) - 1
        assert drawn(text, "typescript", word, uses) == "variable", word
      end

      # The parameter of `x =>` is the arrow's alone.
      text = "const f = window => window;\nwindow;\n"
      assert drawn(text, "typescript", "window", 2) == "variable.builtin"
    end

    test "left out: a name from {s} takes no colour of its definition's, which has none" do
      text = "const { console } = o;\nconsole;\n"
      assert drawn(text, "typescript", "console", 1) == "variable.builtin"
    end

    test "the TypeScript marks are the same with locals and without" do
      text = """
      function greet(name: string, n?: number): void { console.log(name as string, n!); }
      const id = <T,>(x: T): T => x;
      interface P { a: number }
      """

      {:ok, %{grammar: with}} = Grammars.handle("typescript")
      dir = Geex.Fixtures.grammar_dir("typescript")

      query =
        File.read!(Path.join(dir, "highlights.scm")) <>
          "\n" <> Geex.Highlight.TypeScript.query("typescript")

      {:ok, without} =
        TreeSitterWasm.load_grammar(
          File.read!(Path.join(dir, "parser.wasm")),
          "typescript",
          query
        )

      marks = fn grammar ->
        {:ok, spans} = TreeSitterWasm.highlight(grammar, text)
        for {from, to, "typescript"} <- spans, do: {from, to}
      end

      assert {:ok, tree} = TreeSitterWasm.parse(with, text)
      assert [_ | _] = TreeSitterWasm.locals(tree)
      assert [_ | _] = marks.(with)
      assert marks.(with) == marks.(without)
    end
  end

  describe "a text too big for them" do
    # ADR-0061 §3: above `Syntax.locals_max/0` bytes read, a text has no locals, and is coloured as
    # by a grammar without them: by the file's size, never the machine's load.
    test "up to the limit a text has its locals; past it, none" do
      max = Syntax.locals_max()
      at_max = String.duplicate("x = 1\nx\n", div(max, 8))
      assert byte_size(at_max) == max

      {:ok, syntax} = Syntax.read(at_max, "ruby", [], timeout_ms: 60_000)
      assert [_ | _] = TreeSitterWasm.locals(syntax.tree, [{0, 8}])

      over = at_max <> "y\n"
      {:ok, syntax} = Syntax.read(over, "ruby", [], timeout_ms: 60_000)
      assert TreeSitterWasm.locals(syntax.tree) == nil
      assert drawn(binary_part(over, 0, 8), "ruby", "x", 1) == "variable"
      {:ok, found} = Syntax.window(syntax, [{6, 7}])
      bytes = Layers.bytes(found, [{6, 7}], & &1, fn _, name -> name end, fn _, name -> name end)
      assert bytes[6] == "function.method"
    end
  end

  describe "mix geex.catalog's load check" do
    defp fixture(name, file), do: File.read!(Path.join(Geex.Fixtures.grammar_dir(name), file))

    test "compiles geex's additions before the package's locals, against the grammar it built" do
      for name <- ["ruby", "typescript"] do
        wasm = fixture(name, "parser.wasm")
        highlights = fixture(name, "highlights.scm")

        assert Catalog.check_locals_query!(name, wasm, highlights, fixture(name, "locals.scm")) ==
                 :ok
      end

      # A grammar geex adds nothing to has nothing to check.
      assert Catalog.check_locals_query!("json", fixture("json", "parser.wasm"), "", nil) == :ok
    end

    test "stops the build on a node the grammar doesn't have, or additions with no locals" do
      wasm = fixture("ruby", "parser.wasm")
      highlights = fixture("ruby", "highlights.scm")
      locals = fixture("ruby", "locals.scm")

      assert_raise Mix.Error, ~r/ruby doesn't load geex's additions to its locals/, fn ->
        Catalog.check_locals_query!(
          "ruby",
          wasm,
          highlights,
          locals,
          "(no_such_node) @local.scope"
        )
      end

      assert_raise Mix.Error, ~r/geex adds to ruby's locals, but its recipe names none/, fn ->
        Catalog.check_locals_query!("ruby", wasm, highlights, nil)
      end
    end
  end

  describe "a stretch inside another language" do
    test "one a frame had no time for is unread, and the next fill reads it with its locals" do
      text = "# Notes\n\n```rb\nsum = 0\nputs sum\n```\n"
      all = [{0, byte_size(text)}]
      {:ok, syntax} = Syntax.read(text, "markdown", [], compile: true)

      # A frame with no time left: the stretch isn't read, and is left for the next fill.
      framed = Syntax.fill(syntax, all, inside_ms: 0)
      refute Syntax.filled?(framed, all)

      filled = Syntax.fill(framed, all)
      assert Syntax.filled?(filled, all)

      assert [_ | _] =
               for(
                 %{syntax: %{language: "ruby", tree: tree}} <- filled.inner,
                 do: TreeSitterWasm.locals(tree)
               )
               |> List.flatten()

      {:ok, found} = Syntax.window(filled, all)
      {at, _} = :binary.match(text, "puts sum")
      at = at + 5

      bytes =
        Layers.bytes(found, [{at, at + 1}], & &1, fn _, name -> name end, fn _, name -> name end)

      assert bytes[at] == "variable"
    end
  end

  describe "after edits" do
    # The law (ADR-0061 §3): a tree's locals are its own, so a text read one edit at a time has the
    # locals and the colours of the same text read from nothing. The programs parse without an
    # error, so the two trees are the same (ADR-0059 §6).
    property "a text read one edit at a time has the locals of the text read from nothing" do
      {:ok, %{grammar: ruby}} = Grammars.handle("ruby")

      check all(
              first <- Geex.Gen.ruby(),
              edits <- list_of(edit(), min_length: 1, max_length: 8)
            ) do
        Enum.reduce(edits, {first, parse!(ruby, Enum.join(first))}, fn edit, {statements, tree} ->
          statements = apply_edit(statements, edit)
          text = Enum.join(statements)
          again = parse!(ruby, text, after: tree)
          fresh = parse!(ruby, text)

          refute TreeSitterWasm.error?(fresh), text
          assert TreeSitterWasm.locals(again) == TreeSitterWasm.locals(fresh), text
          assert TreeSitterWasm.spans(again) == TreeSitterWasm.spans(fresh), text
          {statements, again}
        end)
      end
    end

    # Put a statement in at a place, take one out, or put one in another's place: whole statements,
    # so every text parses as a program.
    defp edit do
      one_of([
        tuple({constant(:insert), integer(0..12), Geex.Gen.ruby_statement()}),
        tuple({constant(:delete), integer(0..12)}),
        tuple({constant(:replace), integer(0..12), Geex.Gen.ruby_statement()})
      ])
    end

    defp apply_edit(statements, {:insert, at, statement}),
      do: List.insert_at(statements, at, statement)

    defp apply_edit(statements, {:delete, at}), do: List.delete_at(statements, at)

    defp apply_edit(statements, {:replace, at, statement}) do
      if at < length(statements), do: List.replace_at(statements, at, statement), else: statements
    end

    defp parse!(grammar, text, opts \\ []) do
      assert {:ok, tree} = TreeSitterWasm.parse(grammar, text, opts)
      tree
    end
  end
end
