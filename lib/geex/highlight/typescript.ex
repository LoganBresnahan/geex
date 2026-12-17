defmodule Geex.Highlight.TypeScript do
  @moduledoc """
  geex's own query for TypeScript-only syntax ([ADR-0056](../../../doc/adr/0056-a-background-under-typescript-only-syntax.md)):
  what you would delete to turn a TypeScript file into JavaScript, plus the declarations
  JavaScript has no form for. Its captures are all named `typescript`.

  It is kept for the `typescript` and `tsx` grammars, as the markdown preview keeps its render
  queries (ADR-0043 §4), and compiled after the package's `highlights.scm` into the one handle
  (`Geex.Highlight.Grammars.handle/1`), so the ranges come from the same parse as the colours.
  `mix geex.catalog`'s load check compiles it against the two grammars it builds.

  JSX belongs to JavaScript and isn't marked; nor are decorators. Node types TypeScript's grammar
  renames from JavaScript's (`required_parameter`, `public_field_definition`, `extends_clause`)
  are plain JavaScript and aren't marked by type, only by the TypeScript parts inside them.

  Where tree-sitter-typescript misreads valid code into a tree a pattern can tell apart, a pattern
  works around it (ADR-0056's 2026-12-16 amendment): each is marked `WORKAROUND
  tree-sitter-typescript:`, naming the misread and the plain rule to put back once the grammar reads
  it right, and has a test of the right marks.
  """

  @capture "typescript"

  @query ~S"""
  ;; geex: TypeScript-only syntax (ADR-0056)

  ; `: T` after a parameter, a variable, a field or a return, the colon included.
  (type_annotation) @typescript
  (asserts_annotation) @typescript
  (type_predicate_annotation) @typescript

  ; Generics: `<T>` where declared, `<string>` where used.
  (type_parameters) @typescript
  (type_arguments) @typescript

  ; Declarations JavaScript has no form for, whole.
  (interface_declaration) @typescript
  (type_alias_declaration) @typescript
  (enum_declaration) @typescript
  (ambient_declaration) @typescript
  (internal_module) @typescript
  (module) @typescript
  (function_signature) @typescript
  ; An overload in a class body (elsewhere it is inside an interface or a type, marked whole).
  (method_signature) @typescript
  ; WORKAROUND tree-sitter-typescript: `class K { abstract() {} }`, a JavaScript method named
  ; `abstract`, is read as an abstract signature whose name is missing (empty). Only one with a
  ; name is marked. Plain rule: (abstract_method_signature).
  (abstract_method_signature name: (_) @_name (#not-eq? @_name "")) @typescript
  ; Anchored to the name: a JavaScript field named `abstract` (`abstract = 3`) misparses as an
  ; abstract field with an error before its name, and isn't marked.
  (public_field_definition "abstract" . name: (_)) @typescript
  (public_field_definition "declare") @typescript
  (index_signature) @typescript

  ; Modifiers and clauses.
  (accessibility_modifier) @typescript
  (override_modifier) @typescript
  (implements_clause) @typescript
  (abstract_class_declaration "abstract" @typescript)
  (public_field_definition "readonly" @typescript)
  (required_parameter "readonly" @typescript)
  (optional_parameter "readonly" @typescript)
  (optional_parameter "?" @typescript)

  ; An optional field's or method's `?`, a definite field's `!`.
  (public_field_definition "?" @typescript)
  (method_definition "?" @typescript)
  (public_field_definition "!" @typescript)

  ; Expressions: `x as T`, `x as const`, `x satisfies T`, `x!`.
  ; WORKAROUND tree-sitter-typescript: `let as = 1, b = 2;`, a JavaScript variable named `as`, is
  ; read as `let as` and the type `1`, with an ERROR (the `=`) between. The type has to be the
  ; first thing after the keyword, comments aside, and the last. Plain rule:
  ; (as_expression "as" @typescript (_) @typescript .), and the same for `satisfies`.
  (as_expression "as" @typescript . (comment)* . (_) @typescript .)
  (as_expression "as" @typescript "const" @typescript)
  (satisfies_expression "satisfies" @typescript . (comment)* . (_) @typescript .)
  (non_null_expression "!" @typescript)

  ; Type-only imports and exports, whole: in JavaScript they are gone.
  (import_statement "type") @typescript
  (import_specifier "type") @typescript
  (export_statement "type") @typescript
  (export_specifier "type") @typescript

  ; `export` with a declaration JavaScript has no form for: the whole statement goes. (With a
  ; class, abstract or not, the class stays, and so does its `export`.)
  (export_statement
    declaration: [
      (interface_declaration)
      (type_alias_declaration)
      (enum_declaration)
      (ambient_declaration)
      (internal_module)
      (module)
      (function_signature)
      (import_alias)
    ]) @typescript

  ; Definite assignment: `let x!: number`.
  (variable_declarator "!" @typescript)

  ; The module forms TypeScript adds, whole: `import x = require(…)`, `export = x`,
  ; `import A = B.C`, `export as namespace X`.
  (import_statement (import_require_clause)) @typescript
  (export_statement "=") @typescript
  (import_alias) @typescript
  (export_statement "as" "namespace") @typescript
  ; WORKAROUND tree-sitter-typescript: `export import X = require("x");` is read as `export import
  ; X = require` with a missing `;`, then a statement of its own, `("x");`. That statement is
  ; marked with it, only after the missing `;` (`export import X = require;` is a valid alias of a
  ; namespace named `require`). Plain rule: none; the `import_alias` above marks it whole.
  ((export_statement
     declaration: (import_alias (identifier) (identifier) @_require . (MISSING ";")))
   .
   (expression_statement (parenthesized_expression (string))) @typescript
   (#eq? @_require "require"))

  ; A `this` parameter: a JavaScript function can't declare one.
  (required_parameter pattern: (this)) @typescript
  """

  @languages ["typescript", "tsx"]

  @doc "The capture name the query's patterns use."
  @spec capture() :: String.t()
  def capture, do: @capture

  @doc """
  geex's query for `language`'s grammar, or `nil` for a grammar it keeps none for.

      iex> Geex.Highlight.TypeScript.query("tsx") == Geex.Highlight.TypeScript.query("typescript")
      true
      iex> Geex.Highlight.TypeScript.query("javascript")
      nil
  """
  @spec query(String.t()) :: String.t() | nil
  def query(language) when language in @languages, do: @query
  def query(_language), do: nil
end
