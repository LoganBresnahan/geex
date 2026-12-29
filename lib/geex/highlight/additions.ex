defmodule Geex.Highlight.Additions do
  @moduledoc """
  geex's additions to a package's `highlights.scm`, for what the package's own query colours as
  something plainer than it is ([ADR-0023](../../../doc/adr/0023-theming-and-extension-loading.md)'s
  2026-12-17 and 2026-12-29 amendments). The packages stay as upstream publishes them; these ship with geex, as the
  TypeScript query does (ADR-0056 §2), and are compiled after the package's query into the one
  handle (`Geex.Highlight.Grammars.handle/1`). `mix geex.catalog`'s load check compiles them against
  the grammars it builds, so a release of one that renames a node they name is caught there.

  Their captures are names the grammars use already, which a theme resolves as it does the
  package's own (`Geex.Theme.style_for/2`). Of two captures over the same bytes, the one with more
  dots is drawn, and of two with as many the later (`Geex.Highlight.Layers`), so an addition wins
  over the package's capture of the same node.

  - **A regex in JavaScript, TypeScript and TSX** is `string.special` in their packages, a name
    other grammars use for a symbol or a key. geex captures it as `string.special.regex` too,
    Ruby's name for one, which a theme ported from Zed styles as `string.regex`. Its two slashes
    are in it, as Ruby's are: the packages' rule for the operator `/` takes them too.
  - **Ruby's methods that read as keywords** (`new`, `raise`, `attr_reader`, `private` …) are
    `function.method` in its package, as every call is. geex captures the ones VS Code's Ruby
    grammar lists as `keyword.other.special-method`, VS Code's name for them, which a theme styles
    as `keyword`. As in VS Code, a `def` of one keeps a method's colour, and `require` is one only
    without a receiver. A local with such a name is drawn as before, `|attr|` a variable
    (ADR-0061).
  - **What an atom names in Erlang**, a function, a module, a record, a field or an attribute, its
    package captures as such after it captures every atom as `string.special.symbol`, and counts on
    the last one being drawn. That one has more dots, so geex drew nearly every name in a file as
    an atom. geex captures them again as `function.special.symbol` and so on. It adds what the
    package leaves out too: floats, `maybe`, `=>`, `:=` and `?=`.
  """

  @regex ~S"""
  ;; geex: a regex is a regex (ADR-0023's 2026-12-17 amendment)
  (regex) @string.special.regex
  (regex "/" @string.special.regex)
  """

  # VS Code's list (`extensions/ruby/syntaxes/ruby.tmLanguage.json`, `special-method`), whole.
  @special ~w(initialize new loop include extend prepend raise fail attr_reader attr_writer
              attr_accessor attr catch throw private private_class_method module_function public
              public_class_method protected refine using)
           |> Enum.map_join(" ", &inspect/1)

  # The first takes in every identifier that isn't a local, a call's method too. The name a `def`
  # gives is one like any other, so it is taken back, by a name with as many dots in a later pattern.
  @ruby """
  ;; geex: Ruby's methods that read as keywords (ADR-0023's 2026-12-29 amendment)
  ((identifier) @keyword.other.special-method
   (#is-not? local)
   (#any-of? @keyword.other.special-method #{@special}))
  (call
   !receiver
   method: (identifier) @keyword.other.special-method
   (#any-of? @keyword.other.special-method "require" "require_relative"))

  ;; geex: but a method's name where it is defined
  (method name: (identifier) @function.method.definition
   (#any-of? @function.method.definition #{@special}))
  (singleton_method name: (identifier) @function.method.definition
   (#any-of? @function.method.definition #{@special}))
  (setter (identifier) @function.method.definition
   (#any-of? @function.method.definition #{@special}))

  ;; geex: nor while its `def` is being typed, which the grammar has as an error until it ends
  (ERROR "def" . (identifier) @function.method.definition
   (#any-of? @function.method.definition #{@special}))
  (ERROR "def" . (_) . "." . (identifier) @function.method.definition
   (#any-of? @function.method.definition #{@special}))
  """

  # The package's own patterns for what an atom names, under names with as many dots as the
  # `string.special.symbol` it gives every atom. A theme finds `function` in the first, and so on.
  @erlang ~S"""
  ;; geex: an atom that names something is drawn as what it names (ADR-0023's 2026-12-29 amendment)
  (fa fun: (atom) @function.special.symbol)
  (type_name name: (atom) @function.special.symbol)
  (call expr: (atom) @function.special.symbol)
  (function_clause name: (atom) @function.special.symbol)
  (internal_fun fun: (atom) @function.special.symbol)
  (remote fun: (atom) @function.special.symbol)
  (spec fun: (atom) @function.special.symbol)
  (callback fun: (atom) @function.special.symbol)
  (binary_op_expr lhs: (atom) @function.special.symbol "/" rhs: (integer))
  ; and a function's name while its body is being typed, an error to the grammar until it ends
  (ERROR (atom) @function.special.symbol . (expr_args))
  ; but not the atom before a `fun (`, which the `.` above passes over, unless it is called with it
  (ERROR (atom) @string.special.symbol . "fun" . (expr_args))
  (ERROR (atom) @function.special.symbol . "(" . "fun" . (expr_args))

  (remote_module module: (atom) @module.special.symbol)
  (module name: (atom) @module.special.symbol)
  (module_attribute name: (atom) @module.special.symbol)
  (behaviour_attribute name: (atom) @module.special.symbol)
  (import_attribute module: (atom) @module.special.symbol)
  (import_record_attribute module: (atom) @module.special.symbol)

  (record_decl name: (atom) @type.special.symbol)
  (record_name name: (atom) @type.special.symbol)
  (qualified_record_name name: (atom) @type.special.symbol)
  (import_record_names names: (atom) @type.special.symbol)
  (export_record_attribute records: (atom) @type.special.symbol)

  (record_field name: (atom) @property.special.symbol)
  (record_field_name name: (atom) @property.special.symbol)

  (macro_call_expr name: (atom) @keyword.directive.symbol)
  (pp_define lhs: (macro_lhs name: (atom) @keyword.directive.symbol))
  (pp_ifdef name: (atom) @keyword.directive.symbol)
  (pp_ifndef name: (atom) @keyword.directive.symbol)
  (wild_attribute name: (attr_name name: (atom) @keyword.special.symbol))

  ;; geex: a macro named `_X` isn't a variable that goes unused
  (macro_lhs name: (var) @constant.macro !args)
  (macro_call_expr name: (var) @constant.macro !args)

  ;; geex: what the package's query leaves out
  (float) @number
  (shebang) @comment
  ["maybe" "deprecated" "feature" "nominal" "export_record" "import_record"] @keyword
  ["=>" ":=" "?=" "<=" "<:-" "<:=" "&&" ".."] @operator
  """

  @queries %{
    "javascript" => @regex,
    "typescript" => @regex,
    "tsx" => @regex,
    "ruby" => @ruby,
    "erlang" => @erlang
  }

  @doc """
  geex's additions to `language`'s highlights, or `nil` for a language it adds nothing to.

      iex> Geex.Highlight.Additions.query("tsx") == Geex.Highlight.Additions.query("javascript")
      true
      iex> Geex.Highlight.Additions.query("python")
      nil
  """
  @spec query(String.t()) :: String.t() | nil
  def query(language) when is_binary(language), do: Map.get(@queries, language)
end
