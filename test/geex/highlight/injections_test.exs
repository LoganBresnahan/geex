defmodule Geex.Highlight.InjectionsTest do
  # Where a text has other languages in it (ADR-0059 §4): geex's queries, against the fixture
  # grammars (the catalog's own), and the stretches made of what they match.
  use ExUnit.Case, async: true
  use ExUnitProperties

  import ExUnit.CaptureLog

  alias Geex.Fixtures
  alias Geex.Highlight.{Grammars, Injections, Ranges}

  doctest Injections

  defp fixture(name, file), do: File.read!(Path.join(Fixtures.grammar_dir(name), file))

  # `{language, text}` of each stretch found in `text`, its holes left out.
  defp found(text, language) do
    {:ok, %{grammar: grammar, injections: query}} = Grammars.handle(language)
    {:ok, tree} = TreeSitterWasm.parse(grammar, text)
    {:ok, matches} = TreeSitterWasm.matches(tree, query)

    for region <- Injections.regions(matches, text, [{0, byte_size(text)}]) do
      parts = for {from, to} <- Ranges.move(region.parts, region.from), do: {from, to - from}
      {region.language, Enum.map_join(parts, fn {at, len} -> binary_part(text, at, len) end)}
    end
  end

  describe "in Markdown" do
    test "a fenced block's code, by its first word; one that names no language is none" do
      text = """
      ```ex
      a
      ```

      ~~~js title="b.js"
      b
      ~~~

      ```
      c
      ```

          indented
      """

      assert found(text, "markdown") == [{"elixir", "a\n"}, {"javascript", "b\n"}]
    end

    test "every line of one in a quote or a list, without what the quote or the list puts first" do
      text = "> ```ex\n> a\n>\n> b\n> ```\n\n- ```ex\n  c\n\n  d\n  ```\n"
      assert found(text, "markdown") == [{"elixir", "a\n\nb\n"}, {"elixir", "c\n\nd\n"}]
    end

    test "an empty one is none" do
      assert found("```ex\n```\n", "markdown") == []
    end

    test "markup in headings, paragraphs and table cells, HTML, and front matter" do
      text = "---\na: 1\n---\n\nb\n===\n\n> c\n> d\n\n| e |\n|---|\n| f |\n\n<p>\ng\n</p>\n"

      assert found(text, "markdown") == [
               {"yaml", "---\na: 1\n---\n"},
               {"markdown_inline", "b"},
               {"markdown_inline", "c\nd"},
               {"markdown_inline", "e "},
               {"markdown_inline", "f "},
               {"html", "<p>\ng\n</p>\n"}
             ]

      assert [{"toml", "+++\na = 1\n+++\n"}, _] = found("+++\na = 1\n+++\n\nb\n", "markdown")
      assert found("> <p>\n> a\n> </p>\n", "markdown") == [{"html", "<p>\na\n</p>\n"}]
    end
  end

  test "in HTML: scripts and styles" do
    text = "<script type=\"module\">let a</script>\n<style>\np {}\n</style>\n<p>b</p>\n"
    assert found(text, "html") == [{"javascript", "let a"}, {"css", "\np {}\n"}]
  end

  test "in Elixir: an ~H sigil, and no other" do
    text = ~S|~H"<p>" <> ~s(b) <> ~HTML"<i>" <> ~h(<b>)|
    assert found(text, "elixir") == [{"heex", "<p>"}]
  end

  test "in HEEx: what is between braces and in EEx tags" do
    text = ~S|<p :if={@a} {@b}>{@c}<%= for d <- @d do %>e<% end %><%= @f %></p>|

    assert found(text, "heex") == [
             {"elixir", "@a"},
             {"elixir", "@b"},
             {"elixir", "@c"},
             {"elixir", " for d <- @d do"},
             {"elixir", " end"},
             {"elixir", " @f"}
           ]
  end

  # Matches as a query gives them: a stretch once for each of its holes, or alone, in any order.
  defp matches do
    gen all(
          stretches <-
            list_of(
              gen all(
                    from <- integer(0..40),
                    len <- integer(1..20),
                    language <- member_of(~w(a b)),
                    holes <- list_of(tuple({integer(0..20), integer(0..4)}), max_length: 3)
                  ) do
                holes = for {at, size} <- holes, at < len, do: {from + at, from + at + size}
                whole = {from, from + len, language}
                [[whole] | for({a, b} <- holes, do: [whole, {a, min(b, from + len), "hole"}])]
              end,
              max_length: 5
            ),
          matches <- shuffle(Enum.concat(stretches))
        ) do
      matches
    end
  end

  property "the stretches are in order, apart, and nothing of them is a hole or another's" do
    check all(matches <- matches(), parts <- list_of(integer(0..70), max_length: 6)) do
      parts = for [a, b] <- parts |> Enum.sort() |> Enum.chunk_every(2, 2, :discard), do: {a, b}
      parts = Ranges.join(parts)
      regions = Injections.regions(matches, String.duplicate("x", 70), parts)

      for [one, next] <- Enum.chunk_every(regions, 2, 1, :discard),
          do: assert(one.to <= next.from)

      for %{from: from, to: to, parts: own} = region <- regions do
        own = Ranges.move(own, from)
        whole = {from, to, region.language}

        holes =
          for match <- matches, whole in match, {a, b, "hole"} <- match, do: {a, b}

        assert own != []
        assert own == {from, to} |> Ranges.without(holes) |> Ranges.cut(parts)
      end

      # One is left out only for lying over the one before, or for having no byte of its own.
      for [{from, to, language} | _] <- matches,
          not Enum.any?(regions, &(&1.from == from and &1.to == to and &1.language == language)) do
        holes =
          for match <- matches, {from, to, language} in match, {a, b, "hole"} <- match, do: {a, b}

        empty? = {from, to} |> Ranges.without(holes) |> Ranges.cut(parts) == []
        assert empty? or Enum.any?(regions, &(&1.from < to and &1.to > from))
      end
    end
  end

  test "a grammar that rejects geex's query is highlighted without what is inside it" do
    {:ok, %{grammar: grammar}} = Grammars.handle("html")

    log =
      capture_log(fn ->
        assert Grammars.injections(grammar, "html", "(no_such_node) @css") == {:ok, nil}
      end)

    assert log =~ "geex highlight: html doesn't load geex's query for the languages inside it"
  end

  describe "mix geex.catalog's load check" do
    test "compiles the query against the grammar it built" do
      for name <- ~w(markdown html elixir heex) do
        assert Injections.query(name)
        wasm = fixture(name, "parser.wasm")
        assert Mix.Tasks.Geex.Catalog.check_injections_query!(name, wasm) == :ok
      end

      # A grammar with none has nothing to check.
      json = fixture("json", "parser.wasm")
      assert Mix.Tasks.Geex.Catalog.check_injections_query!("json", json) == :ok
    end

    test "stops the build when the query names a node the grammar doesn't have" do
      wasm = fixture("html", "parser.wasm")

      assert_raise Mix.Error,
                   ~r/html doesn't load geex's query for the languages inside it/,
                   fn ->
                     Mix.Tasks.Geex.Catalog.check_injections_query!(
                       "html",
                       wasm,
                       "(no_such_node) @css"
                     )
                   end
    end
  end

  test "the html and heex fixtures are the catalog's packages, at the recipes' commits" do
    {recipes, _} = Code.eval_file("catalog/grammars.exs")

    for name <- ~w(html heex) do
      recipe = Enum.find(recipes, &(&1.name == name))
      fixture = JSON.decode!(fixture(name, "manifest.json"))

      # A recipe bump that leaves a fixture behind fails here: the queries would be tested
      # against a grammar users no longer get.
      assert fixture["upstream"] ==
               %{"repo" => recipe.repo, "tag" => recipe.tag, "commit" => recipe.commit}

      assert fixture["abi"] == Geex.Catalog.grammar(name)["abi"]
    end
  end
end
