# ADR-0056: A background under TypeScript-only syntax

- **Status:** Accepted 2026-12-07 (the maintainer's ask and answers; the design accepted at their
  word the same day, to be built on the branch `typescript-backgrounds`)
- **Date:** 2026-12-07
- **Amends:** [ADR-0023](0023-theming-and-extension-loading.md) (a palette slot, `typescript`),
  [ADR-0040](0040-bare-geex-and-the-catalog.md) §7 (a General setting) and its 2026-11-06
  amendment (the catalog's load check compiles one more query of geex's own)
- **Relates to:** [ADR-0043](0043-markdown-preview.md) §4 (geex keeps queries of its own for a
  grammar), [ADR-0053](0053-search.md) (search's palette slot and its fallback, the model here),
  [ADR-0022](0022-capability-reactor.md) (the highlight pass and its overlay),
  [ADR-0035](0035-the-loop-never-waits.md) (what a frame costs)

## Context

The maintainer, 2026-12-07, learning TypeScript: tree-sitter tells TypeScript from JavaScript in
the tree it builds, so geex could give TypeScript's own syntax a background, per theme ("i use
birds of paradise for instance"), to see at a glance which is which.

tree-sitter's TypeScript grammar is its JavaScript grammar plus 75 node types (two of them
abstract groupings, `type` and `primary_type`), counted between the catalog's
tree-sitter-javascript (`44c892e`) and tree-sitter-typescript v0.23.2. A node type JavaScript
lacks isn't the same as TypeScript syntax, though. TypeScript's grammar wraps every parameter in
`required_parameter` or `optional_parameter`, names every class field `public_field_definition`
(JavaScript's is `field_definition`), and calls a class's `extends` an `extends_clause`. A rule by
node type would tint `function f(a, b)` and `class P { x = 0 }`, which are plain JavaScript.

The maintainer's answers the same day: on by default, with no key; whole declarations tinted,
their members too ("at least to start so I can see it"); `#363642` for Birds of Paradise to start.
They may change that colour later, and Birds of Paradise's selection and search colours too,
which they find hard to see.

## Decision

**1. What is marked: what you would delete to turn the file into JavaScript,** plus the
declarations JavaScript has no form for. A query picks them out, by kind:

- **Annotations:** `: T` after a parameter, a variable, a field or a return, the colon included;
  `asserts x` and `x is T` as a return type; the `?` of an optional parameter, field or method;
  the `!` of `let x!: T` and of a definite field (`x!: T`); a `this` parameter, whole.
- **Generics:** type parameters (`<T extends U>`) and type arguments (`f<string>()`,
  `new Map<K, V>()`, the `<T>` of a `<T>x` cast).
- **Declarations, whole:** `interface`, `type`, `enum`, `declare …`, `namespace` and `module`,
  overload signatures (a function's and a class method's), abstract members (methods and
  fields), `declare` fields, index signatures.
- **Modifiers and clauses:** `public`, `private`, `protected`, `override`, `readonly` (on a field
  or a parameter property, optional or not), `abstract` on a class, `implements …`.
- **Expressions:** `as T`, `as const`, `satisfies T`, the non-null `!`.
- **Imports and exports, whole:** `import type … from …` and `export type { … }`, the whole
  statement; a type-only specifier (`type X` inside `import { … }` or `export { … }`);
  `export` with a declaration JavaScript has no form for (an interface, a type, an enum, a
  `declare`, a namespace or module, an overload signature, an `import A = B.C`), the whole
  statement, while `export` before a class, abstract or not, stays unmarked since the class does;
  `import x = require(…)`, `import A = B.C`, `export = x` and `export as namespace X`.

JSX belongs to JavaScript and isn't marked; nor are decorators. Checked on samples against the
catalog's two grammars, `typescript` and `tsx`: a plain JavaScript function in a `.ts` file gets
no mark.

**2. The query is geex's, and runs in the highlight pass.** geex keeps it for the `typescript`
and `tsx` grammars, as it keeps the markdown preview's render queries (ADR-0043 §4), and compiles
it after the package's `highlights.scm` into the one handle. So the ranges come from the same
parse as the colours, off the key loop, and the NIF doesn't change. Its captures are named
`typescript`. If the engine rejects the two together (a later grammar that renamed a node), the
handle is compiled from `highlights.scm` alone and a warning is logged, so the colours never
depend on it. `mix geex.catalog`'s load check compiles it against the `typescript` and `tsx` it
builds, as it does the render queries (ADR-0040's 2026-11-06 amendment). The test fixture is the
catalog's `typescript` package, pinned to the recipe's commit by a test.

**3. The ranges are kept apart from the colours.** The pass takes the `typescript` captures out
of the spans and merges them into sorted ranges that don't overlap. Two ranges on one line with
only spaces or tabs between them become one (`as number` is one run). The reactor indexes the
ranges separately from the syntax spans: one long declaration among the colours would widen every
frame's look-up of them, since `SpanIndex` searches back by the longest span (ADR-0035). An edit
shifts the ranges as it shifts the colours, until the next pass lands.

**4. Drawing.** A character inside a range gets the range's background under its syntax colour,
unless its syntax style has a background of its own. A line's leading indentation and the space
past its end stay unmarked, so the background follows the text. Search matches and the selection
draw over a range. On the cursor's line a range keeps its colour: the line's tint takes only the
cells on the editor's background, as with search matches. Only the file panes draw the ranges,
not the markdown preview's code blocks or `geex highlight`.

**5. The colour is a palette slot, `typescript`.** A theme sets it as
`"palette": { "typescript": "#363642" }`. A theme that doesn't set it gets TypeScript's blue
(`#3178C6`) mixed 18% into its background, as search gets a colour from the background and the
selection (ADR-0053). For Birds of Paradise (`#372725`) that is `#363642`, the maintainer's
colour, so its catalog copy needn't change for this. The built-in terminal theme mixes the blue
into the background the terminal reports (OSC 11), and draws nothing while it knows none.

It isn't a syntax entry because a syntax entry needs a foreground today, so `{"bg": …}` alone
doesn't load, and an older geex given a theme with one would fail to load the theme. An older
geex ignores a palette key it doesn't know.

**6. A General setting, on by default, with no key.** "TypeScript" in `Alt+Y`'s General tab
(`typescript_background` in `settings.json`, ADR-0040 §7), on unless the file says false; Enter
turns it over, as for the other General settings. No key and no command, at the maintainer's
word. Turned off, nothing is drawn; the pass still finds the ranges.

**7. Not now.**

- The markdown preview's code blocks.
- Other backgrounds (JSX, a language inside another). By the named-consumer rule they wait for a
  consumer; each would add a capture name and a palette slot.
- A colour of your own outside a theme: the user config ([ADR-0025](0025-user-config-layer.md))
  isn't built. Until it is, the palette line goes in the installed theme's file
  (`~/.local/share/geex/themes/<name>/<name>.json`), which updating the theme replaces.
- Birds of Paradise's catalog copy. Its colour comes from §5's rule. Writing it out, together
  with any selection or search colours the maintainer chooses, is one catalog release
  (`catalog-v4`, ADR-0040 §2).

## Build

On the branch `typescript-backgrounds`, each step with its tests:

1. The query and the handle: geex's query for `typescript` and `tsx`, compiled after
   `highlights.scm`, with the fallback and its warning; the catalog's `typescript` package as a
   test fixture, pinned to the recipe's commit; the catalog's load check.
2. The ranges: taken out of the spans and merged (pure, with a property: sorted, disjoint,
   covering every captured byte, and adding only same-line gaps of spaces or tabs); the reactor
   indexing them separately and shifting them across an edit.
3. The palette slot and its fallback, for file themes and the terminal theme.
4. Drawing: the background under the colours, the indentation and line ends left alone, search,
   the selection and the cursor line over it.
5. The setting in `Alt+Y`, kept in `settings.json`.
6. A live check through tmux (`/dogfood`), then the roadmap, testing.md's log and CHANGELOG.

## Consequences

- Every `.ts`, `.mts`, `.cts` and `.tsx` file shows its TypeScript-only syntax on a tinted
  background, in every theme, until the setting turns it off. `.tsx` needs the `tsx` grammar
  installed (`geex install tsx`).
- TypeScript's highlight query grows by about 35 patterns, still with one parse. The pass returns
  the ranges with the colours and splits them off before anything indexes them.
- A catalog grammar update that renames a node the query names stops `mix geex.catalog` at the
  load check, as it would for the render queries.
- The repo gains the TypeScript test grammar, 1.4 MB, about the size of the Elixir one.
- In a theme whose selection is blue, the selection may look close to a range. The selection
  draws over a range, so a selected range shows the selection.
- Known limits of tree-sitter-typescript v0.23.2, not worked around: it misparses the valid
  `let as = 1, …` into an error and an `as` expression, so `as` and `1` are marked; and it
  doesn't parse `export import X = require(…)`, so that statement's mark stops at `require`.

## See

- `lib/geex/highlight/grammars.ex` (the handle), `lib/geex/highlight/reactor.ex` (the pass and
  its overlay), `lib/geex/highlight/span_index.ex`, `lib/geex/highlight/paint.ex` (drawing),
  `lib/geex/theme.ex`, `lib/geex/theme/palette.ex` and `lib/geex/theme/terminal.ex` (the slot),
  `lib/geex/loop/settings.ex` and `lib/geex/loop.ex` (the setting),
  `lib/mix/tasks/geex.catalog.ex` (the load check)
