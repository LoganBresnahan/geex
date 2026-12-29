# ADR-0023: Theming & how themes / grammars / extensions are loaded

- **Status:** Accepted. **§5 and §7 amended 2026-10-18 by
  [ADR-0040](0040-bare-geex-and-the-catalog.md):** geex ships no grammar or theme, and installs
  them, on the user's word only, from a catalog each release pins by sha256. §4 and §6 stand.
  **Amended 2026-12-07 by [ADR-0056](0056-a-background-under-typescript-only-syntax.md):** a
  palette slot, `typescript`, the background under TypeScript-only syntax. **Amended 2026-12-13**
  (below): two more, `picked` for a picked row and `panel` for what is around the files, by rule in a
  theme that sets neither, and the terminal's cursor in the theme's colour; and by
  [ADR-0060](0060-what-git-says-in-the-tree.md) §6: `changed` and `new`, the names of such files.
- **Date:** 2026-06-07
- **Refines:** [ADR-0021](0021-capability-connections.md), [ADR-0009](0009-three-tier-extension-model.md)

## Context

[ADR-0021](0021-capability-connections.md) made the highlighter **tree-sitter on the WASM tier**,
producing token spans tagged with **capture names**. That leaves two questions: how a *theme*
turns those captures into terminal color (and what format a theme is), and — more generally — how
a user **installs** anything geex doesn't bundle (a theme, a grammar for a new language, an
extension). The discussion surfaced a recurring conflation (themes vs WASM vs adapters vs a
"marketplace") that this ADR resolves by sorting installable things by **what they are**.

## Decision

### Theming

**1. The capture name is the engine↔theme contract; the theme is a swappable *data* layer.**
The pipeline is three decoupled stages:

```
tree-sitter (WASM)        Theme (data)                 Renderer
 text → capture spans  →  capture name → Style      →  Style → truecolor ANSI cell
```

The `Highlight` contract emits **capture names, not colors** (engine- *and* theme-agnostic). A
**Theme** is `capture-name → Style` (`fg`, optional `bg`, `bold?`/`italic?`/`underline?`) plus a
small **TUI palette** (editor bg/fg, line numbers, active line, cursor/selection). Swapping themes
re-renders only (no re-highlight); swapping engines keeps the same theme. Themes are **always
data, never code** — which keeps them safe (no sandbox), portable (any format → import), and
trivially loadable.

**2. geex's native theme format is the tree-sitter-capture vocabulary — not "Zed's format."**
The engine choice already fixed the vocabulary: a theme keys on tree-sitter captures (`keyword`,
`string.escape`, `punctuation.bracket`, …). Resolution is **longest-prefix** (`string.escape`
falls back to `string`). Terminal rendering is **24-bit truecolor SGR** (`\e[38;2;r;g;bm`;
`italic`→`\e[3m`, `font_weight:700`→`\e[1m`); the loader **flattens alpha** (`#RRGGBBAA`) against
the background since terminals have no alpha. First theme: **Birds of Paradise** (the author's Zed
port, [birds-of-paradise-zed](../../../birds-of-paradise-zed)), ported once into the native format.

**3. External theme formats are importer-adapters; build them in vocabulary-fit order.** Same
ports-and-adapters shape as [ADR-0021](0021-capability-connections.md): geex owns the native
`Theme`; external formats are *importers*. **Format affinity follows *engine* affinity** —

- **Zed / Helix / Neovim themes** key on tree-sitter captures (those editors also use
  tree-sitter), so they are *already in geex's vocabulary* → near-lossless import. This is the
  large, in-vocabulary ecosystem.
- **VS Code themes** key on **TextMate scopes** (a different, finer taxonomy) → importing needs a
  **lossy `scope → capture` table**, a real maintenance burden. More themes, wrong vocabulary.

So a runtime tree-sitter-vocabulary importer (Zed/Helix) is cheap and comes first (gated on a
"use my theme" consumer); a TextMate/VS Code importer is explicitly **lossy and deferred**, never
the native format. (Importers are trivial pure transforms — built-in core readers, not pluggable
WASM.)

### Loading — sort installable things by *what they are*

**4. Three kinds, three loading pipelines.** The conflation to kill: **a theme is data, not code;
only *code* and *parsers* are `.wasm`.** Nobody hosts "a `.wasm` of a theme."

| Kind | What it is | Format | Loaded how | Sandbox? | Bundled |
|---|---|---|---|---|---|
| **Theme** | data (colors) | native / Zed / Helix | **read & validate a file** | No (data) | a few defaults |
| **Grammar** | a parser (compute) | tree-sitter `.wasm` | **`wasmtime` (inside the tree-sitter NIF) instantiates** | Yes (WASM) | curated default set |
| **Extension / adapter** | code (logic) | native hex (trusted) **or** `.wasm` (untrusted) | hex (build) / **`wasmex`** (runtime) | per trust | first-party native |

> **Grammar loading — verified architecture** (2026-06-07 WASM de-risk research, 8/8 confirmed):
> a grammar `.wasm` is *inert* without the tree-sitter runtime, so it is **not** loaded by
> `wasmex`. The highlighter is one small native NIF — the `tree-sitter` crate (`wasm` feature,
> embedding `wasmtime`) + `tree-sitter-highlight` — that loads portable grammar `.wasm` at runtime
> (`WasmStore::load_language`). The user-facing promise is unchanged (drop a `.wasm`, declare its
> path, sandboxed by `wasmtime`); only the *host* differs. `wasmex` remains the host for the
> **untrusted-extension** tier ([ADR-0009](0009-three-tier-extension-model.md)), not grammars.
> See [ADR-0021](0021-capability-connections.md) point 7 and the
> [research notes](../research/capability-connections.md).

**5. Loading is config-path-based; geex fetches nothing.** A user adds anything geex doesn't
bundle by putting the file on disk and **declaring its path in user config** (distinct from the
app/runtime config). geex never pulls code off the network — the user vets and places the bytes;
config points at a local path. For **code** (grammars/extensions) explicit-path config is the
*right* default, not just convenient: loading executable code should be a **declared, auditable**
act, not auto-scan magic (a stray `.wasm` in a scanned dir must not run). Data (themes) may also
be auto-scanned from a `themes/` dir since it is harmless.

```toml
# ~/.config/geex/config.toml
theme = "birds-of-paradise"                 # bundled/native (DATA: parse + validate)
# theme = { path = "~/themes/birds.json" }  # …or an explicit file
[grammars]                                  # CODE: explicit path → sandbox + interface-check
rust = "~/grammars/tree-sitter-rust.wasm"
[extensions]                                # CODE: explicit path → sandbox + contract-check
my-highlighter = "~/ext/foo.wasm"
```

**6. WASM loading is a three-layer safety pipeline.** For anything that executes:
**(a) authorization** — an explicit config path = the user chose to load *this* file;
**(b) containment** — the WASM sandbox runs it (`wasmtime` in the tree-sitter NIF for grammars,
`wasmex` for extensions); a grammar gets *nothing* — text in, tree out; a malformed/non-grammar
`.wasm` traps to `{:error, _}`, never a BEAM crash;
**(c) correctness** — geex validates it satisfies the expected interface (tree-sitter grammar ABI
/ the [ADR-0021](0021-capability-connections.md) contract), else rejects with a clear error (e.g.
"rebuild with tree-sitter X.Y" on ABI skew).

**7. No marketplace.** "Drop a file, declare its path" *is* the install story. `geex install
<url>` (auto-fetch into a dir) is optional sugar on top and deferrable; a marketplace
(discovery/distribution/signing) is post-everything, gated on a real ecosystem — geex builds none
now.

### Packaging the highlighter NIF

**8. The ARCH 1 NIF is net-new and ships as a standalone, extractable package — geex *rents* the
extension runtime, builds only the one runtime nobody else has.** The 2026-06 survey found **no
BEAM package** that loads portable grammar `.wasm` at runtime: every existing binding
(`autumnus`/`lumis`, `treesitter_elixir`, `puretype/ex_tree_sitter`, `ex_tree_sitter_highlight`)
**statically links** grammars at compile time (= ARCH 3 — recompile to add a language). So geex
must build it. Two decisions fix its *form*:

- **Standalone hex package, not buried in geex** (geex-agnostic name, e.g. `tree_sitter_wasm`). It
  is a general BEAM capability (a NIF is callable from Elixir/Erlang/Gleam alike), it fills a real
  ecosystem gap, and a focused package is the clean vehicle for the `rustler_precompiled` builds
  geex's binary distribution needs anyway. geex then *consumes* it as a dep — "rent the runtime,
  own the contracts," except geex creates this runtime only because none exists. **Staged
  extraction:** build it as a local `path:`/`github:` dep while the `highlight/3` API is still
  being discovered; publish to hex once the load path is proven and the API stabilizes — the same
  build-extractable discipline as the Pharos adapter ([ADR-0021](0021-capability-connections.md)).
  Publishing is opt-in generosity on top of the obligation (geex needs the NIF either way) and
  carries a real cost: a precompiled-NIF CI matrix + version bumps against the tree-sitter crate.
- **Rent `wasmex` for the untrusted-extension tier; do not roll our own wasmtime host.** "Make a
  NIF for the wasmtime runtime instead of `wasmex`" literally = *rewrite `wasmex`* (itself a
  Rustler NIF over wasmtime, with WASI / component-model / fuel / epoch / `StoreLimits` /
  scheduler-safety / precompiled distribution already done). The binary therefore carries **two
  wasmtime copies** — one vendored inside the tree-sitter NIF (specialized for grammar loading,
  never exposed) and one in `wasmex` (a general embedding for extensions). Accepted as a minor
  cost; revisit only on a *measured* binary-size problem, where the fix is upstreaming
  grammar-loading into `wasmex`, not a bespoke host.

## Consequences

- Theming is the lightest subsystem: pure data, loaded like config, **zero security surface** (a
  bad theme fails validation or looks ugly). It is decoupled from the engine (capture vocabulary)
  and from the reactor ([ADR-0022](0022-capability-reactor.md)) — it is consulted only at render.
- geex sits in the **tree-sitter-vocabulary theme club** (Zed/Helix/nvim) — a large importable
  ecosystem — without adopting any external format as native; VS Code's bigger ecosystem stays
  reachable only through an explicit, lossy, deferred importer.
- The install model is **fetch-nothing / declare-paths**, which sidesteps download-trust, TLS,
  and cache-invalidation, and makes executing third-party code a deliberate act — the WASM
  sandbox ([ADR-0009](0009-three-tier-extension-model.md)) contains it regardless.
- geex **owns one new NIF** — the `tree_sitter_wasm` highlighter (net-new on the BEAM) — and may
  publish it standalone; `wasmex` and the tree-sitter crate are *rented*, so the only Rust geex
  maintains is the thin runtime+highlight wrapper. Two vendored wasmtime copies in the binary.
- **Cost:** geex needs a **user-config** layer (theme selection + grammar/extension paths),
  distinct from the app/runtime config; a native `Theme` representation + renderer truecolor/alpha
  support; a curated default grammar bundle; the Zed/Helix importer + the lossy VS Code one are
  per-format, consumer-gated work.

## Amendment (2026-12-13): a picked row, what is around the files, and the cursor have colours of their own

The maintainer asked for another colour than the dark brown behind the tree's highlighted row, and sent
pictures of Birds of Paradise in Zed to go by: there a picked row is a light brown, the tree is darker
than the file beside it, the line the cursor is on is darker than the file, and the cursor is orange.
With that built for Birds of Paradise alone, they asked for the rest: a tree a little darker than the
files in every theme, its colours from the theme's own, and the same background for what opens at the
bottom.

geex drew a picked row on `active_line_bg`, the colour of the cursor's line, so one couldn't be lighter
than the file while the other was darker.

- **`panel`** is the background of what is around the files: the tree, the edits pane, a command's output,
  the pickers, and the line typed in under them. A theme sets it as `"panel"`. Any other gets its own `bg` a
  little darker: a fifth of the way to black in a dark theme, a twentieth in a light one. By CIEDE2000, where
  under 2 takes a close look and 10 is plain, that is 2.1 to 3.5 in the catalog's themes, and Zed's own for
  Birds of Paradise is 2.8. Next to black nothing darker shows, so a background with all of red, green and
  blue under 20 gets a twentieth of white instead. In VS Code seven of the catalog's themes have a side bar
  darker than their files. The rule is within 1.3 of each, and gives Catppuccin Mocha's own colour.
- **`picked`** is the background of what is picked in a list: the highlighted row of the tree, the edits
  pane, a command's output, the pickers and the settings view, and the shown tab of a pane without focus.
  A theme sets it as `"picked"`. Any other has its `active_line_bg` there, as before, if that can be told
  from both the files' background and the panel, by a contrast of 1.1 in WCAG's measure. In a light theme it
  can't, since line and panel are each the page a little darker (0.6 to 3.3 apart), nor in One Dark and Tokyo
  Night, whose line is 2.2 from the files. These get 15% of their text's colour, mixed into whichever of the
  two backgrounds is nearer to it, and so past both: 4.4 to 9.3 from either.
- **The terminal's own theme** goes by the same two rules once the terminal has said what its background is.
  Until it has, nothing is shaded, and a picked row is in reverse video, as before.
- **Still on `active_line_bg`:** the cursor's line, and code in the Markdown preview. The tabs, the scroll
  bars and the settings view, which takes the whole screen, are on `bg`, and the status line is in reverse
  video.
- **The tree's other colours** were each theme's own already: its text for a file, its dim one for a folder,
  its accent for the dot and the picked row. The two for what git says are now as well
  ([ADR-0060](0060-what-git-says-in-the-tree.md) §6).
- **The cursor** is drawn by the terminal, and geex now asks for it in the theme's `cursor` (OSC 12), again
  when the theme changes and after SIGCONT, and gives the terminal its own back on the way out (OSC 112).
  geex's terminal theme leaves it alone. A terminal that knows neither sequence ignores them. A light theme
  in a dark terminal gains most: the terminal's own cursor is usually light, on what is then a light page.
- **A picked row in a picker** has its description as bright as its name: Birds of Paradise's dim colour is
  the new bar's, so a dim description would be gone.
- **Birds of Paradise** takes Zed's values: `picked` `#6B4E32`, `panel` `#2D1F1D`. The picked row was 1.7 from
  the rows around it and is now 19.9. It is the one theme of the catalog that names either.
- **An imported Zed theme** gets them from `ghost_element.selected` (or `element.selected`) and
  `panel.background`.

Not taken from Zed: the border around the row the arrow keys are on, since a row of a terminal has no room
for one, and the maintainer doesn't want it; the colour under the mouse, since geex asks for presses and
drags only (ADR-0039 §1), and a hover needs every move; and Zed's brown selection, which the maintainer
had geex leave for purple in 0.9.0 ([ADR-0056](0056-a-background-under-typescript-only-syntax.md), As
built, 2026-12-08), as hard to see.

## Amendment (2026-12-17): a regex is a regex, and a grammar's name for a thing finds Zed's

The maintainer saw that Ruby's regexes weren't coloured as regexes (BUG-90). Every theme of the catalog
has a colour for one, `string.regex`, Zed's name, and Elixir's `~r` gets it. But tree-sitter-ruby captures a
regex as `string.special.regex`, which no theme names, so it fell back to `string.special`, in Birds of
Paradise a symbol's and a constant's blue. JavaScript's and TypeScript's packages capture one as
`string.special` itself, and their rule for the operator `/` takes its slashes. Birds of Paradise, which has
Zed's names only (§2), had two more of the kind. An escape, `escape` in Go, JSON, Python, Ruby and Rust, had
no colour of its own and was drawn in what it is in, a string's or a regex's. And `variable.builtin` (`self`,
`this`, `super`, and JavaScript's `console`, `window`, `document`, `module` and `arguments`) was a plain
variable. The other 14 themes name both, each in its `string.escape`'s and `variable.special`'s colour.

- **A grammar's name finds Zed's** (`Geex.Theme.style_for/2`): `string.special.regex` finds `string.regex`,
  `escape` `string.escape`, and `variable.builtin` `variable.special`. A theme that names the grammar's own
  keeps its colour. One that names neither goes by the grammar's name's shorter ones, as before:
  unlike Markdown's markup (ADR-0059's Consequences), Zed's name's shorter ones aren't tried, or a theme with
  `string.special` and no `string.regex` would draw a regex as a plain string, and one with neither escape
  name an escape in a regex as a string (ruby-syntax-verifier's F1).
- **geex adds to a package's highlights** what its query colours as something plainer
  (`Geex.Highlight.Additions`). The packages stay as upstream publishes them, as with the locals
  ([ADR-0061](0061-locals.md) §7). For JavaScript, TypeScript and TSX: `(regex) @string.special.regex`,
  and the same for its two slashes. Of two captures over the same bytes the one with more dots is drawn
  ([ADR-0059](0059-keep-the-syntax-tree.md) §5), so these win. They are compiled after the package's query
  with the TypeScript query (ADR-0056 §2). If the engine rejects them, the TypeScript query is tried alone,
  so the TypeScript backgrounds don't depend on them, then the package's query alone, with a warning.
  `mix geex.catalog`'s check of geex's own query compiles all of it.
- **What changes:** in 2,951 files of real JavaScript and TypeScript, only a regex's bytes are drawn
  otherwise, 239,020 that were `string.special` and 16,116 slashes that were `operator`. In 9 of the 15
  themes `string.regex` is another colour than `string.special`, and Birds of Paradise's is the purple Zed
  gives it. In Birds of Paradise an escape, in a string or a Ruby regex (`\d`, `\s`), takes the escape's
  colour, and the names above `variable.special`'s. In geex's own theme, the terminal's colours, which names
  `string.escape` and not `escape`, an escape is cyan, not the string's green. The other 14 themes change only
  for a regex.
- **Not done:** the inside of a regex (its groups, classes and counts) has no colours of its own: that is a
  grammar for regexes, injected, which the catalog doesn't have. Python's and Go's regexes are strings to
  their grammars, and stay strings.

## Amendment (2026-12-29): Ruby's methods that read as keywords

The maintainer asked why `new` in `Hash.new` has the class's colour and not that of `do` and `end`, as in other
editors. The grammar has `new` as any method call, as Zed's, Neovim's and Helix's queries do, and Birds of Paradise
gives a class and a method one colour. VS Code's Ruby grammar lists 22 methods it names
`keyword.other.special-method`, and `require` and `require_relative` with them. Offered Zed's keywords, those and
`new`, or VS Code's whole list, the maintainer chose the last.

- **geex adds VS Code's list to Ruby's highlights** (`Geex.Highlight.Additions`), under VS Code's own name for it. No
  theme names it, so it falls back to `keyword`; one that wants these apart can name it. It has more dots than
  `function.method` and as many as `function.method.builtin`, the package's name for `require`, and comes later, so
  it is drawn (ADR-0059 §5).
- **It follows VS Code in where, too.** A listed name is a keyword called on anything (`Hash.new`, `config.include`);
  `require` only without a receiver, so Rails' `params.require` is a method. The name in a `def` (`def initialize`,
  `def self.new`) stays a method's: a later pattern captures it as `function.method.definition`. So does one still
  being typed, which the grammar has as an error until its `end` (ruby-syntax-verifier's F1).
- **It differs from VS Code for a local**, which geex knows (ADR-0061): a local is drawn as it was before. `|attr|` and its
  uses are variables, where VS Code draws every use as a keyword. Four names the package's own query takes whether
  they are locals or not: an assigned `private`, `protected` or `public` is a keyword, and a local `require` a method.
- **`private`, `protected` and `public`** were meant to be keywords by the package's own query, which geex's rule for
  two captures passed over (BUG-91). The rule isn't changed here, though other packages can lose a colour to it too:
  Erlang's does, seen the same day.
- **What changes:** in 2,500 real Ruby files, only the bytes of those words. Of their 24,775 places, VS Code's own
  tokenizer agrees with geex on 24,654. In 99 of the rest geex has a local; of the 22 others, half are strings and
  regexes that VS Code's grammar loses its place in.
- **Not done:** VS Code's other lists, its Kernel functions (`puts`, `load`), and keywords the grammar's query leaves
  out (`redo`, `undef`, `not`).

## Amendment (2026-12-29): what an atom names in Erlang

The maintainer asked for Erlang. It was in the catalog, but nearly every name in a file was drawn as an atom (BUG-93).
Its query captures every atom as `string.special.symbol` and then what some of them name, as `function` or `module`,
for the last to be drawn; geex draws the one with more dots.

- **geex captures them again** (`Geex.Highlight.Additions`), as `function.special.symbol`, `module.special.symbol` and
  so on: as many dots as the atom's, and later. A theme finds its `function` and `module` in them, as before.
- **It adds what the query leaves out:** floats, `maybe` and the newer attributes, `=>`, `:=`, `?=` and the other newer
  operators, an escript's first line. A macro named `_X`, as a header's guard is, isn't a variable that goes unused. A
  function's name keeps its colour while its body is being typed, and the atom before a `fun` being typed stays one.
- **Zed's query for the same grammar is the reference,** read as it means to be, the last pattern drawn. In 1,472 files
  of OTP and geex's dependencies (25.6 MB), 5,065,083 bytes were drawn as something else, and 84,570 are now, each by
  choice: a macro named by an atom has one colour where it is defined and used, the operators above have one, and the
  module in `fun lists:map/2` is a module.
- **Not the rule itself.** That geex goes by dots and upstream by order has now cost two packages a colour (BUG-91,
  BUG-93). Going by order would change every language, some for the worse: a TypeScript parameter would be a plain
  variable (ADR-0061 §6). A new package's query is best read for it.
- **Not done:** Markdown in `-doc` and `-moduledoc`; the package's newer versions (0.23.0; the catalog has 0.21.0), whose
  query is the same; `.xrl` and `.yrl` files.

## See

[ADR-0021](0021-capability-connections.md), [ADR-0022](0022-capability-reactor.md),
[ADR-0009](0009-three-tier-extension-model.md), [ADR-0004](0004-neutral-field-spec.md)
(the same neutral-spec-projects-outward pattern), the
[research notes](../research/capability-connections.md) (tree-sitter / theme vocabulary),
[birds-of-paradise-zed](../../../birds-of-paradise-zed) (the reference theme).
