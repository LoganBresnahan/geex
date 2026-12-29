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
    {:ok, %{grammar: grammar}} = Grammars.handle("typescript")
    {:ok, raw} = TreeSitterWasm.highlight(handle || grammar, text)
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

  # One line per kind ADR-0056 §1 names, each with the runs it gets, exactly. Every pattern of
  # the query has a line whose runs change if the pattern is deleted (ts-verifier's mutants on
  # 608d833): a pattern's marks never only repeat another's.
  @kinds [
    # Annotations.
    {"function a1(x: number) {}", [": number"]},
    {"function a2(x: unknown): asserts x {}", [": unknown", ": asserts x"]},
    {"function a3(x: unknown): x is string {}", [": unknown", ": x is string"]},
    {"function f2(o?) {}", ["?"]},
    {"let v1!: number;", ["!: number"]},
    {"function t1(this: Window) {}", ["this: Window"]},
    # Generics.
    {"class G1<T> {}", ["<T>"]},
    {"g1<string>();", ["<string>"]},
    # Declarations, whole.
    {"interface I1 {}", ["interface I1 {}"]},
    {"type T1 = number;", ["type T1 = number;"]},
    {"enum E1 { A }", ["enum E1 { A }"]},
    {"declare const D1: number;", ["declare const D1: number;"]},
    {"namespace N1 {}", ["namespace N1 {}"]},
    {"module M1 {}", ["module M1 {}"]},
    {"function o1(x: string): void;", ["function o1(x: string): void;"]},
    {"class C1 { m(x: string): void; m(x) {} }", ["m(x: string): void"]},
    {"abstract class C2 { abstract m(): void; abstract f: number; }",
     ["abstract", "abstract m(): void", "abstract f: number"]},
    {"class F4 { declare d: number; }", ["declare d: number"]},
    {"class C3 { [k: string]: number; }", ["[k: string]: number"]},
    # Modifiers and clauses.
    {"class C4 { private a = 1; }", ["private"]},
    {"class C5 extends B { override m() {} }", ["override"]},
    {"class C6 implements I1 {}", ["implements I1"]},
    {"class C7 { readonly r = 1; }", ["readonly"]},
    {"class C8 { constructor(readonly p, readonly q?) {} }", ["readonly", "readonly", "?"]},
    {"class F1 { o?: number; }", ["?: number"]},
    {"class F2 { d!: number; }", ["!: number"]},
    {"class F3 { m?() {} }", ["?"]},
    # Expressions.
    {"x1 as number;", ["as number"]},
    {"x2 as const;", ["as const"]},
    {"x3 satisfies number;", ["satisfies number"]},
    {"x4!;", ["!"]},
    # Imports and exports.
    {~s|import type { A } from "a";|, [~s|import type { A } from "a";|]},
    {~s|import { type B } from "b";|, ["type B"]},
    {~s|export type { C } from "c";|, [~s|export type { C } from "c";|]},
    {~s|export { type T2 } from "t";|, ["type T2"]},
    {~s|import r1 = require("r");|, [~s|import r1 = require("r");|]},
    {"export = r1;", ["export = r1;"]},
    {"import A2 = N1.X;", ["import A2 = N1.X;"]},
    {"export as namespace U;", ["export as namespace U;"]},
    # `export` with a TypeScript-only declaration goes with it; with a class it stays.
    {"export interface I2 {}", ["export interface I2 {}"]},
    {"export type T3 = number;", ["export type T3 = number;"]},
    {"export enum E2 { A }", ["export enum E2 { A }"]},
    {"export declare const D2: number;", ["export declare const D2: number;"]},
    {"export namespace N2 {}", ["export namespace N2 {}"]},
    {"export module M2 {}", ["export module M2 {}"]},
    {"export function o2(x: string): void;", ["export function o2(x: string): void;"]},
    {"export import A3 = N1.X;", ["export import A3 = N1.X;"]},
    {"export abstract class C9 {}", ["abstract"]},
    # A JavaScript field named `abstract` (ts-verifier's N1 on 6cead28): no mark.
    {"class K1 { abstract = 3; }", []},
    {"class K2 { protected abstract y: number; abstract readonly z: number; }",
     ["protected abstract y: number", "abstract readonly z: number"]}
  ]

  test "each kind gets exactly its runs: what you would delete to make the file JavaScript" do
    text = Enum.map_join(@kinds, "\n", &elem(&1, 0)) <> "\n"
    {:ok, %{ranges: ranges}} = Highlight.overlay(text, "typescript")
    runs = for {s, e} <- ranges, do: binary_part(text, s, e - s)
    assert runs == Enum.flat_map(@kinds, &elem(&1, 1))
  end

  test "the larger sample: JavaScript inside a TypeScript construct isn't marked on its own" do
    marks = marked(@sample)

    for expected <- [
          ~s|import type { Config } from "./config";|,
          "type Stats",
          "export interface User {\n  id: number;\n}",
          "protected abstract size(): number",
          "Partial<Config>",
          "<string, number>"
        ] do
      assert expected in marks, "#{inspect(expected)} not marked in #{inspect(marks)}"
    end

    # A field's name, a function's name, a class's `export` stay unmarked.
    refute "items" in marks
    refute Enum.any?(marks, &String.contains?(&1, "greet"))
    refute Enum.any?(marks, &String.contains?(&1, "class Base"))
  end

  test "a plain JavaScript function in a .ts file gets no mark" do
    assert marked(@plain) == []
  end

  test "the syntax spans are the package's alone: the typescript captures are left out" do
    {:ok, %{spans: spans}} = Highlight.overlay(@sample, "typescript")
    refute Enum.any?(spans, &(&1.capture == "typescript"))

    # The same spans a handle of the package alone gives, its locals with it (ADR-0061): appending patterns adds captures, it
    # changes none of the package's.
    dir = Fixtures.grammar_dir("typescript")

    {:ok, bare} =
      TreeSitterWasm.load_grammar(
        File.read!(Path.join(dir, "parser.wasm")),
        "typescript",
        File.read!(Path.join(dir, "highlights.scm")),
        locals: File.read!(Path.join(dir, "locals.scm"))
      )

    {:ok, raw} = TreeSitterWasm.highlight(bare, @sample)
    assert Enum.sort(for(s <- spans, do: {s.start_byte, s.end_byte, s.capture})) == Enum.sort(raw)
  end

  test "overlay/3 gives the captures merged into ranges" do
    text = "const n = x as number;\nfunction f(a?: string) {}\n"
    {:ok, %{ranges: ranges}} = Highlight.overlay(text, "typescript")

    # `as` and `number` are captured apart, and joined across the space; `?` and `: string`
    # touch, so they are one.
    assert for({s, e} <- ranges, do: binary_part(text, s, e - s)) == ["as number", "?: string"]

    assert {:ok, %{ranges: []}} = Highlight.overlay("x = 1\n", "elixir")
  end

  # ADR-0056's 2026-12-16 amendment: where tree-sitter-typescript v0.23.2 misreads valid code, a
  # pattern marked `WORKAROUND tree-sitter-typescript:` gives the marks the code should have.
  describe "tree-sitter-typescript's misreads, worked around" do
    defp runs(text) do
      {:ok, %{ranges: ranges}} = Highlight.overlay(text, "typescript")
      for {s, e} <- ranges, do: binary_part(text, s, e - s)
    end

    test "a JavaScript variable named `as` is no `as` expression" do
      assert runs("let as = 1, b = 2;\n") == []
      # Still marked: the type after `as`, with comments between or after (a run stops at one).
      assert runs("let n = x as /* c */ number;\n") == ["as", "number"]
      assert runs("let n = x as number /* c */;\n") == ["as number"]
      assert runs("let m = y satisfies // why\n  T;\n") == ["satisfies", "T"]
      assert runs("let p = (a as b) as const;\n") == ["as b", "as const"]
    end

    test "a JavaScript method named `abstract` is no abstract signature" do
      assert runs("class K { abstract() {} }\n") == []
      # Still marked: one in an abstract class.
      text = "abstract class A { abstract m(): void; protected abstract n?(): void; }\n"
      assert runs(text) == ["abstract", "abstract m(): void", "protected abstract n?(): void"]

      # And one whose class body is lost to an error further on (here a stray `*/`; in real files,
      # syntax the grammar doesn't know, such as `for await (using x of …)`): it is still a class's.
      assert runs("abstract class A {\n  abstract m(): void;\n  */\n") == ["abstract m(): void"]
    end

    test "`export import X = require(…)` is marked whole" do
      assert runs(~s|export import X = require("x");\n|) == [~s|export import X = require("x");|]
      # A call after a plain alias, or one not named `require`, is JavaScript.
      assert runs(~s|export import Y = A.B;\n("x");\n|) == ["export import Y = A.B;"]
      # Nor after a valid alias of a namespace named `require`.
      assert runs(~s|export import X = require;\n("x");\n|) == ["export import X = require;"]
    end

    test "a pattern's own captures (`@_name`) are no colour" do
      text = ~s|export import X = require("x");\nabstract class A { abstract m(): void; }\n|
      {:ok, %{spans: spans}} = Highlight.overlay(text, "typescript")
      refute Enum.any?(spans, &String.starts_with?(&1.capture, "_"))
    end

    test "still misread, left open: `public abstract override w?: number;`" do
      # The misread's tree depends on what follows the member (an ERROR of three modifiers, or one
      # holding an abstract signature that runs into the next member), so no pattern recognises it.
      # As the last member, or before a field or a member led by another modifier (`static`,
      # `private`…), it is an ERROR of its own and only two of its modifiers are marked; before a
      # method led by its name, an accessor, a generator or an `abstract` member, the misread
      # signature is marked through that member's head (ruby-syntax-verifier's D-TS1).
      text = "abstract class Q { public abstract override w?: number; }\n"
      assert runs(text) == ["abstract", "public", "override"]

      text = "abstract class Q { public abstract override w?: number;\n  x = 1;\n}\n"
      assert runs(text) == ["abstract", "public", "override"]

      text = "abstract class Q { public abstract override w?: number;\n  m() {}\n}\n"
      assert runs(text) == ["abstract", "public abstract override w?: number;\n  m()"]
    end
  end

  test "a grammar that rejects the query is highlighted without it, with a warning" do
    log =
      capture_log(fn ->
        assert {:ok, handle} =
                 Grammars.compile_highlights("typescript", "(no_such_node) @typescript")

        send(self(), {:handle, handle})
      end)

    assert log =~ "geex highlight: typescript doesn't load geex's own query"

    assert_received {:handle, handle}
    assert marked(@sample, handle) == []
    {:ok, raw} = TreeSitterWasm.highlight(handle, @sample)
    assert raw != []
  end

  # ruby-syntax-verifier's N3: a package that rejects only geex's additions keeps the backgrounds.
  test "a grammar that rejects geex's additions keeps the TypeScript query, with a warning" do
    ts = TypeScript.query("typescript")

    assert Grammars.fallbacks("typescript") == [Grammars.own_query("typescript"), ts]
    assert Grammars.fallbacks("javascript") == [Geex.Highlight.Additions.query("javascript")]
    assert Grammars.fallbacks("json") == []

    log =
      capture_log(fn ->
        additions = "(no_such_node) @string.special.regex\n"
        assert {:ok, handle} = Grammars.compile_highlights("typescript", [additions <> ts, ts])
        send(self(), {:handle, handle})
      end)

    assert log =~
             "typescript doesn't load geex's own query, highlighting with its TypeScript query alone"

    assert_received {:handle, handle}
    assert marked(@sample, handle) == marked(@sample)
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

    refute log =~ "geex's own query"
  end

  test "a grammar geex keeps no query for compiles as before" do
    assert TypeScript.query("elixir") == nil
    assert {:ok, _} = Grammars.compile_highlights("json")
  end

  describe "mix geex.catalog's load check" do
    defp fixture(name, file), do: File.read!(Path.join(Fixtures.grammar_dir(name), file))

    test "compiles geex's own query after the highlights against the grammar it built" do
      wasm = fixture("typescript", "parser.wasm")
      highlights = fixture("typescript", "highlights.scm")
      assert Mix.Tasks.Geex.Catalog.check_own_query!("typescript", wasm, highlights) == :ok

      # A grammar geex keeps no query for has nothing to check.
      json = fixture("json", "parser.wasm")
      assert Mix.Tasks.Geex.Catalog.check_own_query!("json", json, "") == :ok

      for name <- ["ruby", "erlang"] do
        assert Mix.Tasks.Geex.Catalog.check_own_query!(name, fixture(name, "parser.wasm"), "") ==
                 :ok
      end
    end

    test "stops the build when the query names a node the grammar doesn't have" do
      wasm = fixture("typescript", "parser.wasm")
      highlights = fixture("typescript", "highlights.scm")

      assert_raise Mix.Error, ~r/typescript doesn't load geex's own query/, fn ->
        Mix.Tasks.Geex.Catalog.check_own_query!(
          "typescript",
          wasm,
          highlights,
          "(no_such_node) @typescript"
        )
      end
    end
  end
end
