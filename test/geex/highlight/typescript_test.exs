defmodule Geex.Highlight.TypeScriptTest do
  # geex's TypeScript query (ADR-0056 §1, §2): compiled after the typescript package's
  # highlights.scm into the one handle, its captures named `typescript`, and left out of the
  # syntax spans. Against the fixture typescript package, the catalog's own. One test rewrites
  # the installed package's highlights.scm in the test data directory, so not async.
  use ExUnit.Case, async: false

  import ExUnit.CaptureLog

  alias Geex.Fixtures
  alias Geex.Highlight
  alias Geex.Highlight.{Grammars, TypeScript}

  doctest TypeScript

  @sample ~S"""
  import type { Config } from "./config";
  import { readFile, type Stats } from "node:fs";

  export interface User {
    id: number;
  }

  type Id = string | number;
  enum Color { Red, Green }
  declare const VERSION: string;

  abstract class Base<T> implements Iterable<T> {
    private items: T[] = [];
    protected abstract size(): number;
    constructor(public readonly label: string) {}
  }

  function greet(user: User, greeting?: string): string {
    const id = user.id as number;
    const el = document.getElementById("app")!;
    const conf = { port: 80 } satisfies Partial<Config>;
    const seen = new Map<string, number>();
    return `${greeting ?? "hi"} ${id}`;
  }

  function isString(x: unknown): x is string { return typeof x === "string"; }
  let late!: number;
  const frozen = [1, 2] as const;
  import fs = require("fs");
  export type { User } from "./user";
  function onClick(this: HTMLElement, e: Event) {}
  export = fs;
  """

  @plain ~S"""
  function plain(a, b = 2, ...rest) {
    class Point { x = 0; }
    return a + b + rest.length;
  }
  """

  # The text of each `typescript` capture the handle gives for `text`, in order.
  defp marked(text, handle \\ nil) do
    {:ok, handle} = if handle, do: {:ok, handle}, else: Grammars.handle("typescript")
    {:ok, raw} = TreeSitterWasm.highlight(handle, text)
    for {s, e, "typescript"} <- raw, do: binary_part(text, s, e - s)
  end

  test "the fixture is the catalog's typescript package, at the recipe's commit" do
    {recipes, _} = Code.eval_file("catalog/grammars.exs")
    recipe = Enum.find(recipes, &(&1.name == "typescript"))

    fixture =
      JSON.decode!(File.read!(Path.join(Fixtures.grammar_dir("typescript"), "manifest.json")))

    # A recipe bump that leaves the fixture behind fails here: the query would be tested against
    # a grammar users no longer get.
    assert fixture["upstream"] == %{
             "repo" => recipe.repo,
             "tag" => recipe.tag,
             "commit" => recipe.commit
           }

    assert fixture["abi"] == Geex.Catalog.grammar("typescript")["abi"]
  end

  test "the handle marks what you would delete to make the file JavaScript" do
    marks = marked(@sample)

    for expected <- [
          # Imports and exports.
          "type",
          "import fs = require(\"fs\");",
          "export = fs;",
          # Declarations, whole.
          "interface User {\n  id: number;\n}",
          "type Id = string | number;",
          "enum Color { Red, Green }",
          "declare const VERSION: string;",
          "protected abstract size(): number",
          # Modifiers and clauses.
          "abstract",
          "private",
          "public",
          "readonly",
          "implements Iterable<T>",
          "<T>",
          # Annotations.
          ": number",
          ": User",
          "?",
          ": string",
          ": unknown",
          ": x is string",
          "!",
          "this: HTMLElement",
          # Expressions and generics.
          "as",
          "number",
          "const",
          "satisfies",
          "Partial<Config>",
          "<string, number>"
        ] do
      assert expected in marks, "#{inspect(expected)} not marked in #{inspect(marks)}"
    end

    # JavaScript inside a TypeScript declaration isn't marked on its own: `export` before an
    # interface, a field's name, a function's name.
    refute "export" in marks
    refute Enum.any?(marks, &String.starts_with?(&1, "export interface"))
    refute "items" in marks
    refute Enum.any?(marks, &String.contains?(&1, "greet"))
  end

  test "a plain JavaScript function in a .ts file gets no mark" do
    assert marked(@plain) == []
  end

  test "the syntax spans are the package's alone: the typescript captures are left out" do
    {:ok, spans} = Highlight.spans(@sample, "typescript")
    refute Enum.any?(spans, &(&1.capture == "typescript"))

    # The same spans a handle without geex's query gives: appending patterns adds captures, it
    # changes none of the package's.
    dir = Fixtures.grammar_dir("typescript")

    {:ok, bare} =
      TreeSitterWasm.load_grammar(
        File.read!(Path.join(dir, "parser.wasm")),
        "typescript",
        File.read!(Path.join(dir, "highlights.scm"))
      )

    {:ok, raw} = TreeSitterWasm.highlight(bare, @sample)
    assert Enum.sort(for(s <- spans, do: {s.start_byte, s.end_byte, s.capture})) == Enum.sort(raw)
  end

  test "overlay/3 gives the spans and the captures merged into ranges" do
    text = "const n = x as number;\nfunction f(a?: string) {}\n"
    {:ok, %{spans: spans, ranges: ranges}} = Highlight.overlay(text, "typescript")
    assert {:ok, spans} == Highlight.spans(text, "typescript")

    # `as` and `number` are captured apart, and joined across the space; `?` and `: string`
    # touch, so they are one.
    assert for({s, e} <- ranges, do: binary_part(text, s, e - s)) == ["as number", "?: string"]

    assert {:ok, %{ranges: []}} = Highlight.overlay("x = 1\n", "elixir")
  end

  test "a grammar that rejects the query is highlighted without it, with a warning" do
    log =
      capture_log(fn ->
        assert {:ok, handle} =
                 Grammars.compile_highlights("typescript", "(no_such_node) @typescript")

        send(self(), {:handle, handle})
      end)

    assert log =~ "geex highlight: typescript doesn't load geex's TypeScript query"

    assert_received {:handle, handle}
    assert marked(@sample, handle) == []
    {:ok, raw} = TreeSitterWasm.highlight(handle, @sample)
    assert raw != []
  end

  test "a package whose own query doesn't load is its own error: nothing said about geex's" do
    path = Path.join(Geex.Installed.dir(:grammar, "typescript"), "highlights.scm")
    good = File.read!(path)
    on_exit(fn -> File.write!(path, good) end)
    File.write!(path, "(no_such_node) @keyword\n")

    log =
      capture_log(fn ->
        assert {:error, {:engine, _}} = Grammars.compile_highlights("typescript")
      end)

    refute log =~ "TypeScript query"
  end

  test "a grammar geex keeps no query for compiles as before" do
    assert TypeScript.query("elixir") == nil
    assert {:ok, _} = Grammars.compile_highlights("json")
  end

  describe "mix geex.catalog's load check" do
    defp fixture(name, file), do: File.read!(Path.join(Fixtures.grammar_dir(name), file))

    test "compiles the TypeScript query after the highlights against the grammar it built" do
      wasm = fixture("typescript", "parser.wasm")
      highlights = fixture("typescript", "highlights.scm")
      assert Mix.Tasks.Geex.Catalog.check_typescript_query!("typescript", wasm, highlights) == :ok

      # A grammar with no TypeScript query has nothing to check.
      json = fixture("json", "parser.wasm")
      assert Mix.Tasks.Geex.Catalog.check_typescript_query!("json", json, "") == :ok
    end

    test "stops the build when the query names a node the grammar doesn't have" do
      wasm = fixture("typescript", "parser.wasm")
      highlights = fixture("typescript", "highlights.scm")

      assert_raise Mix.Error, ~r/typescript doesn't load geex's TypeScript query/, fn ->
        Mix.Tasks.Geex.Catalog.check_typescript_query!(
          "typescript",
          wasm,
          highlights,
          "(no_such_node) @typescript"
        )
      end
    end
  end
end
