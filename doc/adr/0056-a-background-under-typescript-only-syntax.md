# ADR-0056: A background under TypeScript-only syntax

- **Status:** Accepted 2026-12-07 (the maintainer's ask and answers; the design accepted at their
  word the same day); built 2026-12-07 on the branch `typescript-backgrounds`; merged and
  released in 0.9.0 (2026-12-08). Amended 2026-12-12 by [ADR-0059](0059-keep-the-syntax-tree.md): how
  §3's ranges are kept, and TypeScript inside Markdown; amended 2026-12-16: three of the grammar's
  misreads worked around (the maintainer's choice, relayed by the mod)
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
- Birds of Paradise's TypeScript colour in its catalog copy: it comes from §5's rule.
  (2026-12-08: the maintainer kept the blue and chose a new selection colour instead; see As
  built.)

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
  draws over a range, so a selected range shows the selection. Measured on the catalog's themes
  (CIE76 ΔE between each theme's fallback colour and its selection): Kanagawa's selection is 1.9
  from it, so plain TypeScript there looks selected, and Tokyo Night's is 5.0. Fixed
  2026-12-08 by a palette `typescript` in those two themes' catalog copies (see As built), for
  the catalog release geex 0.9.0 names; no code change.
- Known limits of tree-sitter-typescript v0.23.2 (three worked around since, by the 2026-12-16
  amendment; the fourth open): it misparses the valid
  `let as = 1, …` into an error and an `as` expression, so `as` and `1` are marked; it doesn't
  parse `export import X = require(…)`, so that statement's mark stops at `require`; it misparses
  a JavaScript method named `abstract` (`class K { abstract() {} }`) as an abstract signature
  with a missing name, so `abstract()` is marked; and it doesn't parse
  `public abstract override w?: number;`, so only `public` and `override` are marked there. (A
  field named `abstract`, `abstract = 3`, also misparses, but the query's pattern is anchored to
  the name and leaves it unmarked.)

## As built

Built 2026-12-07 on `typescript-backgrounds`, in six steps, each verified by a second session:

- The query is `Geex.Highlight.TypeScript` (`lib/geex/highlight/typescript.ex`); the handle
  appends it in `Geex.Highlight.Grammars.compile_highlights/2`. When the two don't compile
  together, `highlights.scm` is compiled alone first, and the warning is logged only if that
  loads: a package that doesn't load on its own is its own error, with nothing said about geex's
  query.
- `Geex.Highlight.spans/3` leaves the `typescript` captures out; `Geex.Highlight.overlay/3`
  returns the spans and the ranges from one parse, and the reactor's pass runs it in its task.
- The ranges are `Geex.Highlight.Ranges` (`lib/geex/highlight/ranges.ex`): `merge/2`,
  `shift/2`, `index/1`, `window/3`. An edit shifts them as `Span.shift_all/2` shifts the colours:
  bytes that replace bytes inside a range, or at its start, stay in it; bytes typed at either
  edge stay out. That holds only until the exact pass lands. A shift can leave two ranges
  touching; they stay sorted and disjoint, so the window's binary search on their ends holds.
  (2026-12-12: `shift/2` is gone. An edit moves the ranges and the colours alike through
  `Geex.Edit.Shift`, by the same rule, and the index stays the pass's own:
  [ADR-0035](0035-the-loop-never-waits.md)'s amendment of that day.)
- `Paint.to_screen/11` takes the highlight as spans or `%{spans, ranges}`. The loop's window
  fetch gets both from the reactor in the same calls as before, and leaves the ranges out when
  the setting is off.
- The fallback colour is `Geex.Theme.typescript_bg/1`, per channel
  `div(bg * 82 + blue * 18 + 50, 100)`, used by file themes and the terminal theme alike.
- §1's list grew while it was verified, by its own first sentence: the `?`/`!` of fields and
  methods, `declare` and abstract fields, class method overloads, type-only imports, exports and
  specifiers whole, `export` with a TypeScript-only declaration, `import A = B.C` and
  `export as namespace`. Every pattern has a test line whose runs change if the pattern is
  deleted.
- The test fixture `test/fixtures/grammars/typescript` is the catalog's `typescript` package
  (catalog-v3); there is no `tsx` fixture, so the `tsx` grammar is checked only by
  `mix geex.catalog`'s load check and by hand.
- 2026-12-08, at the maintainer's word, in the catalog's theme copies (released with the
  catalog that geex 0.9.0 names, `catalog-v4`; until then only a theme installed by hand has
  them):
  - Birds of Paradise keeps the blue for TypeScript. Its selection becomes purple, `#603F7C`
    (its violet `#8856D2` mixed 50% into the background), in place of `#EF5D3233`, which the
    maintainer found hard to see. Its search's other matches follow, halfway, `#4B3350`.
  - Kanagawa's `typescript` is `#333D42` (its aqua `#7AA89F` mixed 22% into the background),
    and Tokyo Night's is `#183746` (its cyan `#0DB9D7` at 18%). A blue near each one's blue
    selection couldn't be told apart from it. Measured as CIEDE2000 ΔE: from the background,
    selection, search and cursor line, Kanagawa's is 11.5 / 9.9 / 9.8 / 10.0 (the fallback's
    selection was 1.3), Tokyo Night's 13.9 / 11.6 / 11.9 / 13.2 (4.1). Birds of Paradise's blue
    is 11.5 / 19.5 / 15.8 / 11.6 by the same measure.
  - By that measure a few other themes sit about 4–5.5 from one of those colours (Nord, One
    Dark, Catppuccin Latte, Dracula's cursor line): close but distinct, left as they are.

## Amendment (2026-12-12): the ranges come from the kept tree ([ADR-0059](0059-keep-the-syntax-tree.md))

§3's index of the ranges is gone with the one for the spans. A frame asks the file's tree for the
bytes it shows, so a long declaration costs no more than a short one. Two ranges are still one when
only blanks lie between, so a frame that begins or ends among blanks asks as far as the next byte that
isn't one.

TypeScript in a Markdown file's code block has the background too, in the file pane, its own
indentation left unmarked (§4) also in a quote, where it comes after the `> `. The preview's code
blocks still don't draw it.

## Amendment (2026-12-16): the grammar's misreads, worked around where a pattern can tell them

The maintainer chose to work around tree-sitter-typescript v0.23.2's misreads in geex's query
rather than patch the grammar, which the catalog builds as upstream publishes it. Where the misread
tree has a shape a pattern can tell from what valid code gives, a pattern of `Geex.Highlight.TypeScript`
marks the code as it should be. Each is marked `WORKAROUND tree-sitter-typescript:` in the query,
naming the misread and the plain rule to put back once the grammar reads it right, and has a test
of the right marks:

- **`let as = 1, …`** (worked around): read as `let as` and the type `1`, with an ERROR (the `=`)
  between. The type after `as` (and after `satisfies`) must now be the first thing after the
  keyword, comments aside, and the last.
- **`class K { abstract() {} }`** (worked around): read as an abstract signature whose name is
  missing, an empty node. Only a signature with a name is marked. A pattern anchored to the class
  body instead lost real abstract methods in files the grammar can't read (the class body is then
  lost to an ERROR: 5 files of the run below, puppeteer's `Frame.ts` among them).
- **`export import X = require("x");`** (worked around): read as `export import X = require`
  with a missing `;`, then `("x");` as a statement of its own, which is now marked with it: only
  after a missing `;`, since `export import X = require;` is a valid alias of a namespace named
  `require` (the verifier's F-TS1).
- **`public abstract override w?: number;`** (open): misread in a way that depends on what follows
  it, so no one shape to tell. As the class's last member, or before a field or a member led by
  another modifier (`static`, `private`, `async`, `readonly`, a decorator…), it is an ERROR of its
  own, and of it only `public` and `override` are marked. Before a method led by its name (`m() {}`,
  `#p() {}`, `[k]() {}`), a `get` or `set` accessor, a generator or an `abstract` member, it is an
  abstract signature that runs into that member, marked through the member's head (`m()` of
  `m() {}`). Both as before this amendment (the verifier's D-TS1).

A capture named with a `_` first (`@_name`, for a predicate) is no colour: `Geex.Highlight.Syntax`
leaves it out of the spans, tree-sitter's convention.

**Checked** over every distinct `.ts` and `.tsx` file on the maintainer's machine outside `.d.ts`
(22,436, 1,825 of them TSX), the old query against the new: 6 files' marks differ, all files the
grammar already reads with an error. Five are for the better: a `let as`, a `satisfies` that ran on
over a stretch of code, an `as` in a doc comment, an `export import type = require(…)` now marked
whole, a method named `abstract<T>()` no longer marked. One is a wash: effect's `Atom.ts`, where the
grammar loses the `const` of `} as const` and the next statement to an ERROR, lost a right mark (the
`as`) and a wrong one (the next method's name). No file without an error changed (the verifier's
D-TS2, which also found no other span changed, and none in 811 files of its own).

## See

- `lib/geex/highlight/typescript.ex` (the query), `lib/geex/highlight/grammars.ex` (the handle),
  `lib/geex/highlight/ranges.ex` (the ranges), `lib/geex/highlight/syntax.ex` (finding them),
  `lib/geex/highlight/reactor.ex` (the pass and its overlay), `lib/geex/highlight/paint.ex` (drawing),
  `lib/geex/theme.ex`, `lib/geex/theme/palette.ex` and `lib/geex/theme/terminal.ex` (the slot),
  `lib/geex/loop/settings.ex` and `lib/geex/loop.ex` (the setting),
  `lib/mix/tasks/geex.catalog.ex` (the load check)
