defmodule Geex.Highlight.Locals do
  @moduledoc """
  geex's additions to a grammar's locals ([ADR-0061](../../../doc/adr/0061-locals.md) §7): what
  upstream's `locals.scm` leaves out, for the languages whose packages carry one. The packages stay
  as upstream publishes them; these ship with geex, as the TypeScript query does (ADR-0056 §2), and
  `Geex.Highlight.Grammars` puts them **before** the package's `locals.scm` when it loads one, so
  that at one byte their captures come first (ADR-0061 §3). `mix geex.catalog`'s load check compiles
  them with each package it builds.

  They use tree-sitter's own captures only, so tree-sitter's highlighter, given the same query,
  works them out the same.

  A call's method name is never a local. Ruby's `(identifier) @local.reference` takes in every
  identifier, a call's method too, so in `name = user.name` the `.name` was the local `name`. No
  capture says "not a reference", so the method name is put in a scope of its own that doesn't
  inherit and holds no definition, where a reference finds nothing:

    * after a receiver, that scope is the call's `.` (or `&.`, `::`). The name starts where it ends,
      and a scope is left only once a capture starts past the byte after its last (ADR-0061 §3), so
      the name is in it, and a block right after the name (`items.each{ … }`) is not;
    * with no receiver and arguments (`foo(1)`, `foo x`), it is the name itself, opened before
      upstream's pattern takes it as a reference. What comes after the name starts past it.

  A call with no receiver and no arguments, `foo { … }`, is left to upstream: its name as a scope
  would hold a block that starts right after it (`foo{ x }`), whose `x` would find nothing.

  Left out, as locals can't say them: the `x` of Ruby's `def x.m`, which Ruby reads where the `def`
  is, but which is inside the scope the method's parameters and body need, one that starts before
  them; Ruby's `it` (a pattern can't tell the block's `it` from
  RSpec's `it "does" do`, a call), and `in {name:}`, whose only node is the key, a symbol, whose
  colour every use of `name` would take. JavaScript's `const {s} = o`: a use of a name takes its
  definition's colour only if the definition has one (ADR-0061 §3), and JavaScript's highlights give
  that node none.
  """

  # A change to these, or to a package's locals.scm, passes the run of the library beside upstream's
  # crate, given the exact text geex loads, before it lands (ADR-0061 §7): the walk's order only
  # approximates upstream's (§3), and what upstream's crate gives alone isn't what geex gives.
  @ruby ~S"""
  ;; geex: Ruby's locals, what upstream's leave out (ADR-0061 §7)

  ; Ruby's own scopes that see nothing around them, as a method doesn't. Of a class and `class << x`,
  ; the body: `class Foo < x` and `class << x` read `x` where they are. These two first: a body can
  ; begin with a scope (`def self.x`) at its first byte, and tree-sitter's cursor gives the body's
  ; capture first, its match finished at the body; were they after `singleton_method`, geex would
  ; open the method's scope first and the body's inside it (ADR-0061 §3, §7).
  (class body: (_) @local.scope (#set! local.scope-inherits false))
  (singleton_class body: (_) @local.scope (#set! local.scope-inherits false))

  ; A call's method name is never a local: in a scope of its own that finds nothing.
  (call
    operator: _ @local.scope
    (#set! local.scope-inherits false)
    method: (identifier))
  (call
    !receiver
    method: (identifier) @local.scope
    (#set! local.scope-inherits false)
    arguments: (argument_list))

  ; The rest of Ruby's scopes that see nothing around them.
  ((singleton_method) @local.scope (#set! local.scope-inherits false))
  ((module) @local.scope (#set! local.scope-inherits false))

  ; Names bound by `rescue => e` and `for x in`.
  (exception_variable (identifier) @local.definition)
  (for pattern: (identifier) @local.definition)

  ; Names a pattern match binds: `in x`, `in [a, b]`, `in {id: x}`, `in … => x`, `v => x`,
  ; `v in x`.
  (in_clause pattern: (identifier) @local.definition)
  (match_pattern pattern: (identifier) @local.definition)
  (test_pattern pattern: (identifier) @local.definition)
  (array_pattern (identifier) @local.definition)
  (find_pattern (identifier) @local.definition)
  (as_pattern name: (identifier) @local.definition)
  (keyword_pattern value: (identifier) @local.definition)

  ; A block's numbered parameters, `_1` to `_9`: each use is one.
  ((identifier) @local.definition (#match? @local.definition "^_[1-9]$"))
  """

  @javascript ~S"""
  ;; geex: JavaScript's locals, what upstream's leave out (ADR-0061 §7)

  ; `x => …`. Upstream's arrow_function scope comes after these at its first byte, which is the
  ; parameter's: a scope of geex's own first, so the parameter is defined in it, not the one around.
  (arrow_function) @local.scope
  (arrow_function parameter: (identifier) @local.definition)

  ; `catch (e)`, `for (const x of …)`: each a scope, with its name defined in it.
  (catch_clause) @local.scope
  (catch_clause parameter: (identifier) @local.definition)
  (for_in_statement) @local.scope
  (for_in_statement kind: _ left: (identifier) @local.definition)

  ; Imports: the name bound here, the alias where there is one.
  (import_clause (identifier) @local.definition)
  (namespace_import (identifier) @local.definition)
  (import_specifier name: (identifier) @local.definition !alias)
  (import_specifier alias: (identifier) @local.definition)
  """

  @doc """
  geex's additions to `language`'s locals, or `nil` for a grammar it keeps none for. TypeScript's
  and TSX's are JavaScript's, as their packages' locals include JavaScript's.

      iex> Geex.Highlight.Locals.query("tsx") == Geex.Highlight.Locals.query("javascript")
      true
      iex> Geex.Highlight.Locals.query("python")
      nil
  """
  @spec query(String.t()) :: String.t() | nil
  def query("ruby"), do: @ruby
  def query(language) when language in ["javascript", "typescript", "tsx"], do: @javascript
  def query(_language), do: nil
end
