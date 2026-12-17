# ADR-0061: A grammar's locals: a name defined in the text is coloured as its definition

- **Status:** Proposed 2026-12-16. Logan's pick of the fix, relayed by the mod the same day, for
  every catalog grammar that ships locals, not only Ruby; and of geex's additions to what upstream's
  locals leave out (§7), the same day
- **Date:** 2026-12-16
- **Amends:** [ADR-0059](0059-keep-the-syntax-tree.md) §1 (what a tree carries, and what `spans/3`
  gives) and §5 (what a byte is given, before the rule there decides),
  [ADR-0040](0040-bare-geex-and-the-catalog.md) §2 and §4 (what a grammar package carries and what
  installing one checks), ADR-0040's 2026-11-06 amendment (one more query in the load check)
- **Relates to:** [ADR-0035](0035-the-loop-never-waits.md) (the loop never waits),
  [ADR-0056](0056-a-background-under-typescript-only-syntax.md) §2 (one handle per grammar, with a
  query of geex's after the package's), [ADR-0057](0057-time-count-work-not-the-clock.md) (tests
  count work), [ADR-0041](0041-release-without-burrito.md)'s 2026-12-14 amendment (a version of
  `tree_sitter_wasm` for every change a release carries)

## Context

Ruby's `highlights.scm` (tree-sitter-ruby v0.23.1) begins:

```scheme
(identifier) @variable

((identifier) @function.method
 (#is-not? local))
```

A bare `identifier` in Ruby is a local variable or a call of a method with no receiver and no
arguments, and only what came before tells which. tree-sitter's answer is the grammar's
`locals.scm`: where scopes begin, which names it defines and which it refers to. Its highlighter,
the `tree-sitter-highlight` crate, works out which names are local and leaves out a pattern marked
`#is-not? local` for them. The Rust binding hands `is?` and `is-not?` to its caller as property
predicates and checks none of them. geex never used that crate (ADR-0059's alternatives), and
nothing in `tree_sitter_wasm` or geex looks at the predicate, so the pattern always matches.
`Geex.Highlight.Layers` then picks `function.method` (more dots) over `variable`, and every local
(`sum`, `cart`, a block's `i`) is drawn in the method colour.

Which of the catalog's grammars this touches, read from the 18 recipes' checkouts:

| grammar | its repository's `locals.scm` | `is-not? local` in its highlights |
| --- | --- | --- |
| ruby | `queries/locals.scm` (its `tree-sitter.json` names none, so tree-sitter's loader reads this one) | every bare `identifier` (`function.method`) |
| javascript | `queries/locals.scm` (the same) | `arguments`, `module`, `console`, `window`, `document` (`variable.builtin`); `require` (`function.builtin`) |
| typescript | its own `queries/locals.scm`, then JavaScript's (its `tree-sitter.json`) | JavaScript's, which its package inherits |
| tsx | JavaScript's only (its `tree-sitter.json`) | the same |

None of the other 14 ships a `locals.scm` or uses the predicate. Where a grammar's `tree-sitter.json`
names no locals, tree-sitter's loader takes `queries/locals.scm` if there is one, which is why the
upstream tools use Ruby's and JavaScript's.

## Decision

### 1. A package carries its grammar's `locals.scm`

A recipe names its locals as it names its highlights, inherited files included:

```elixir
locals: [{"typescript", "queries/locals.scm"}, {"javascript", "queries/locals.scm"}]
```

`mix geex.catalog` merges them into one `locals.scm` in the package, in that order (the order
decides which of two captures at one byte comes first, §3), and compiles it against the grammar
it built, as it does the highlights and geex's queries. A recipe with no `locals` gives no file.
The four recipes above get one; the catalog is `catalog-v6`, all of it rebuilt.

### 2. The library loads it with the grammar

`TreeSitterWasm.load_grammar/4` takes `locals: scm`. The grammar handle stays one value (ADR-0056
§2), holding two queries: the highlights and the locals, each compiled on its own. tree-sitter's
highlighter compiles the two as one query and tells them apart by where each pattern starts; two
queries keep the highlights' patterns numbered as they are, with nothing to tell apart.

At load the library notes, for each highlights pattern, whether it is marked `#is-not? local`, and
for each locals pattern whether its scope is marked `#set! local.scope-inherits false`. A locals
query the grammar doesn't take is an error from `load_grammar/4`, as a bad highlights query is.

### 3. A tree's locals are worked out when it is parsed, all of it, and kept with it

`parse/3`, with a grammar that has locals, asks the locals query about the whole text once the
tree is built and the parser is given back to the next file, and keeps the answer in the tree,
outside every process's heap: which nodes are definitions, and for each reference that resolves,
the definition it resolves to. This is tree-sitter-highlight's walk (`highlight.rs`, 0.26.9, the
version the library builds), rule for rule:

- **The captures go in about tree-sitter's order:** by the byte they start at, then by pattern, so at
  one byte a pattern earlier in `locals.scm` comes first. tree-sitter's own order is close to that but
  not the same: its `captures()` gives a finished match's capture, or one it knows will finish, as
  soon as no unfinished match has an earlier one waiting; a match that has captured nothing yet
  doesn't count, nor one whose captures have all been given (the verifier's N5, from tree-sitter
  0.26.9's `query.c`). A capture comes out ahead only of captures not found yet, and the cursor
  visits a node before what is inside it, so those are of nodes inside it. So a later pattern's
  capture can come out before an earlier pattern's capture of a node inside it at the same byte,
  when the later one's match is finished and the earlier one's has captured nothing yet (the
  verifier's N4, from upstream's cursor). Only there can the walks differ: when one of the two is a
  scope, for instance, it opens before the other capture in one walk and after it in the other, and
  what comes inside it can land in another scope (the verifier's probes: a definition in a scope
  that inherits, a reference in one that doesn't, a definition around a scope, and two scopes,
  which is its F2, §7). On the verifier's 1,758 files, with the package's locals alone and with
  geex's additions (§7) before them, the two walks were the same node by node: 0 differences.
- **A scope** (`local.scope`) is opened at its node and closed once a capture starts past the byte
  after its last: one that starts right after it is still in it, as upstream has it. In JavaScript's
  `{let a=1}a` the last `a` is the block's; minified code is where that shows. It inherits unless
  its pattern says `#set! local.scope-inherits` with a value other than `true` (with no value it
  inherits). Around everything is a scope that doesn't inherit. Ruby's `method` doesn't inherit;
  its blocks and lambdas do.
- **A definition** (`local.definition`) goes into the innermost open scope, with the bytes of its
  match's `local.definition-value`, if it has one. A name that isn't UTF-8 defines nothing.
- **A reference** (`local.reference`) is looked up by its text: in the innermost scope first, among
  the definitions seen so far, the latest; then outwards, scope by scope, stopping after one that
  doesn't inherit. A definition counts for a reference only if the reference starts at or after the
  end of the definition's value (upstream's `range.start >= def.value_range.end`; a definition with no
  value has an empty one at byte 0), so the `x` in `x = x + 1` is passed over, and so is one between
  the name and its value (`let x: typeof x = …`), for a grammar that marks the value. None of the
  catalog's four does, so in Ruby that `x` is the `x` it is assigned to, as upstream has it. A
  definition only counts once it has been seen, so a name used above its definition is not that
  definition's.
- **A node captured as both** a definition and a reference is a definition.
- **Other captures** in `locals.scm` are ignored, and so is a positive `#is? local`, as upstream
  ignores it.

Working out all of it, every time, is what keeps edits right. Defining a name at the top of a
file changes how every use of it below is coloured, far outside what the parse says changed. A
tree's locals come from that tree only, never from the tree before it, so a text typed one key at a
time gets the locals a text read from nothing gets, whenever the two trees are the same (§6 of
ADR-0059 already makes them the same for a text at rest).

**What it costs.** Asked with today's `matches/4`, which also turns every match into Elixir terms,
the locals query takes 1 ms for `csv.rb` (95 KB), 23 ms for rdoc's `markdown.rb` (400 KB), 11 ms
for `lodash.js` (546 KB), 33 ms for `react-dom.development.js` (1 MB) and 96 ms for a 2.3 MB,
63,600-line JavaScript file; a reparse after a typed character there takes 15 ms, the parse from
nothing 355 ms. Done natively it is no more, and for a file it is done in the pass: the pass runs in
its own process, a key never waits for one (ADR-0035), and a burst of keys is one pass. A stretch
inside another language can be read in a frame, within the frame's 4 ms (ADR-0059 §4); its locals
are then walked there too, inside those 4 ms, and if they don't fit, the stretch is left unread like
one whose parse didn't, for the next fill, off the frame. So
in a 50,000-line JavaScript file the colour of what was typed lands some 100 ms later than without
locals; in a file of a few thousand lines, a millisecond or two. What is kept is a table of the
file's locals, a few dozen bytes each (for the 2.3 MB file, under 4 MB), beside a tree of 10 to 60
times the text.

**Where it runs.** Inside `parse/3`'s own call, after the parse, in the same closure: so where the
parse runs. A text of 2 KB or less is tried on the caller's normal scheduler, parse and locals
together, for up to a millisecond; if the two don't fit in that, the locals' walk says it ran out,
as the parse does, and the whole call starts again on a thread of the library's own with the real
limit (ADR-0059 §7), as every bigger text's does. Not a dirty scheduler: no
scheduler of the VM's ever holds the 100 ms of a huge file.

**The limit.** The locals have what is left of the parse's limit (5 s for a file, ADR-0059 §4 for a
stretch), and look at the clock as a query does. If that runs out, the parse is `{:error, :timeout}`,
as one that ran out while parsing is: all or nothing. It is never a tree without locals. Nothing could
tell one from a tree with them, and nothing would read it again: a stretch whose text is unchanged is
kept, and a text at rest with no syntax error isn't read again, so the colours of a text at rest would
depend on how busy the machine was when it was read, which ADR-0059 §6 is there to rule out. And a
file whose locals finished in one pass and not the next would change colour between them. The reactor keeps the last pass that
landed, whose locals are its own tree's, so nothing older is carried into a newer tree; the next
change tries again. A text whose locals don't fit in 5 s is one the parser itself takes seconds over
(the locals cost a quarter of a parse from nothing, or less), and such a text is already given up
(ADR-0059 §4).

That is a trade: a text whose parse fits the limit but whose parse and locals together don't now has
no tree, and no colours until a pass fits, where 0.11.0 colours it (without locals). It is taken, not
built around: the 2.3 MB file's locals are 96 ms of the 5 s, a fiftieth, and its parse from nothing and
its locals together 450 ms, a tenth; a text past that is one made for it.

**The size cap** (added 2026-12-16, at the mod's word, after the verifier's measurements). A
reparse after a typed character pays for the whole file's locals, and that grows with the file
where the reparse doesn't. Measured on this machine, after one typed character (real files cut to
size, geex's additions of §7 in):

| bytes read | Ruby: reparse → with locals | JavaScript: reparse → with locals |
| --- | --- | --- |
| 0.5 MB | 1.1 → 29.6 ms | 6.9 → 17.7 ms |
| 1 MB | 2.0 → 54.9 ms | 3.0 → 28.2 ms |
| 2 MB | 6.4 → 96.9 ms | 2.6 → 68.0 ms |
| 3 MB | 10.7 → 143 ms | about 6.9 → 144 ms (the verifier's) |

and the verifier's: 11.7 MB of JavaScript 9.6 → 352 ms, 18 MB 44 → 801 ms, whose parse from nothing
goes from 2.9 to 3.6 s, near the 5 s limit, where a slower machine would leave it with no colours at
all. So geex parses a text with `locals: false` (the library's `parse/3` option) when it reads more
than **2,000,000 bytes** (`Geex.Highlight.Syntax`'s `@locals_max`, counted over the bytes it reads,
so a stretch inside another language counts its own), and such a text is coloured as by a grammar
without locals, as 0.11.0 colours it. Locals then add at most about 100 ms to a pass on this
machine, and which colours a file gets depends on the file, never on how busy the machine is. The
5 s limit still stands behind it, for a machine far slower than this one.

### 4. `spans/3` gives each capture what the locals make it

A frame still asks only about the bytes it shows (ADR-0059 §3). Of the captures found there:

- **A local** (a definition, or a reference that resolved to a definition that has a highlight)
  loses those of patterns marked `#is-not? local`.
- **A reference that resolved** has its own captures replaced by its definition's: those the
  highlights query has on the definition's node, without the `#is-not? local` ones, each with its
  pattern's place, so that of two names as particular the later pattern's wins for both. They are
  found by asking the highlights query about the definition's bytes, and kept in the tree: a
  definition is looked up once in a tree's life, by whichever call first needs it, and what one
  call looked up before it ran out is kept for the next. A screen of references to thousands of
  definitions far above (`const a0=0, …, a4999=4999;`, then rows of `f(a0, a1, …)`) costs its first
  frame those look-ups, and no frame after. As upstream has it:
  - a definition with none of those has no highlight; a reference to it is not a local, and keeps
    its own captures, `#is-not? local` ones too;
  - a reference with no capture of its own isn't given its definition's.

The rule of ADR-0059 §5 then picks among what a byte has, as before. A reference is given its
definition's captures rather than one name chosen in the library, so the same rule, on the same
names, makes the two the same colour: a Ruby block's `|i|` is `variable.parameter`, and so is every
`i` in the block. `matches/4` is unchanged: geex's own queries see the tree as it is.

geex's TypeScript query (ADR-0056) is compiled into the same highlights, so its captures are among
those a reference's are replaced with. None of its patterns captures an `identifier` node, only wider
nodes, keywords and types, so no reference loses or gains a `typescript` mark; a test holds the marks
the same with locals and without, so a later change to that query keeps it so.

`TreeSitterWasm.locals/2` gives what a tree's locals are over some bytes:
`{from, to, :definition}`, or `{from, to, {def_from, def_to}}` for a reference that resolved. It is
how the tests check the table against values; geex draws nothing from it.
`TreeSitterWasm.looked_up/1` counts the definitions `spans/3` has looked up in a tree so far, the
count a cost test holds (ADR-0057: no reduction counts a NIF's work).

### 5. geex

- **`Geex.Highlight.Grammars`** loads a package's `locals.scm`, if it has one, with its highlights
  (and geex's TypeScript query after them), and geex's additions before it (§7). If the engine
  turns the two down, the package's locals are loaded alone; if it turns those down, the grammar is
  loaded without locals. Each time a warning is logged, naming what was left out, as for geex's
  TypeScript query: the colours never fail for want of locals. A package without the file loads as today, and is coloured as today.
- **`Geex.Install`** takes a `locals.scm` in a grammar package, and checks it with the rest by
  loading the grammar with it: a package whose locals don't compile is refused, as one whose
  highlights don't. geex 0.11.0 refuses a package with that file (`{:bad_entry, "locals.scm"}`). Its
  catalog is the one built into it, `catalog-v5`, so only a package installed by hand from
  `catalog-v6` meets that; the message names the file.
- **The reactor, and `Geex.Highlight.Syntax` but for the cap below,** don't change: a stretch inside another language is a
  tree of its own (ADR-0059 §4), with locals of its own; one whose locals ran out is unread, as a
  stretch whose parse did; and the frame's look-up is `spans/3`'s.
- **`Geex.Highlight.Syntax`** parses a text of more than 2 MB read with `locals: false` (§3, the
  size cap).
- **The pin:** `tree_sitter_wasm` 0.1.3.

### 6. Where geex's colours differ from upstream's

Upstream picks, of the patterns on a node, the last; geex picks the narrowest, then the name with
more dots (ADR-0059 §5). Locals don't change that difference, but they carry it:

- **The highlight a reference takes** is the one geex picks for its definition. In TypeScript a
  parameter is `variable.parameter` (TypeScript's pattern) and `variable` (JavaScript's, later);
  upstream colours it and its uses `variable`, geex `variable.parameter`.
- **Upstream doesn't check the first pattern on a node** for `#is-not? local`, only those after it;
  geex leaves out every one, for a local. So a local whose captures are all marked keeps the first
  upstream, and has none in geex. In the catalog's grammars each `#is-not? local` pattern follows
  `(identifier) @variable`, which is on the same node, so the two agree: 0 cases in the
  verifier's 1.06 M highlighted nodes of real files.
- **Upstream ties a node's locals to its highlights** by meeting the captures of one node in a row;
  a capture of another node at the same byte, from a pattern between, breaks the row, and the node
  is not a local there. geex goes by the node, whatever lies between. 0 cases in the catalog's
  grammars, in the same run.
- **Upstream's highlight depends on the theme**: a name the theme doesn't colour gives a definition
  no highlight, and its references then aren't locals. geex's library doesn't know the theme; a
  definition has a highlight if a pattern captures it.

A run of upstream's crate beside geex's library, over the catalog's grammars and real files, counts
where the two differ, and is in the testing log.

### 7. geex's additions to what upstream's locals leave out

Upstream's locals leave out much of each language (the list was in this ADR's first draft): in Ruby,
a call's method name is a reference like any identifier, so in `name = user.name` the `.name` is the
local `name`; `def self.m`, a class and a module are no scopes; `rescue => e`, `for x in` and a
pattern match's names define nothing. Logan chose (2026-12-16, relayed by the mod) that geex add
what is left out, for every language that needs it, and that **the packages stay as upstream
publishes them**: the additions ship with geex, in `Geex.Highlight.Locals`, as geex's TypeScript
query does (ADR-0056 §2).

- **Where they go.** `Geex.Highlight.Grammars` puts them **before** the package's `locals.scm`, one
  query, so their patterns come first. At one byte, the walk takes captures in pattern order (§3,
  with how upstream's order can differ); the additions rely on it, and are written so that both
  orders give the same walk. The arrow's scope below is the node alone, whose match is finished at
  the arrow, so upstream gives it first too. Ruby's class and `class << x` bodies come first of
  all: a body can begin with a scope at its first byte (`def self.x`), and their match is finished
  at the body, before the cursor reaches that scope, so upstream opens the body first; after
  `singleton_method` geex would open the method's scope first and the body's inside it, and a
  method's names would be the class's (the verifier's F2, 35 classes in 28 of its 598 Ruby files).
- **The rule:** any change to the additions, or to a package's `locals.scm` (a catalog release with
  another upstream tag for ruby, javascript, typescript or tsx, or a grammar given locals for the
  first time), passes the run of the library beside upstream's crate, given the exact text geex
  loads, before it lands, or for a catalog before it ships: both runs, with the additions and with
  the packages' locals alone. The walk's order meets new patterns either way (the verifier's N6).
  Upstream's alone isn't enough (F2 passed it). The comment above the additions says so.
- **Only tree-sitter's own captures and settings** (`local.scope`, `local.scope-inherits`,
  `local.definition`). No capture of geex's own, so upstream's crate, given the same query, works
  them out as geex does, and the run beside it checks the additions too.
- **A name that is never a local** has no capture to say so. It is put in a scope of its own that
  doesn't inherit and defines nothing, where a reference finds nothing. In Ruby, a call's method
  name after a receiver is in the call's operator (`.`, `&.`, `::`) as such a scope: the name starts
  where the operator ends, and a scope is left only once a capture starts past the byte after its
  last, so the name is in it and nothing after it is. With no receiver and with arguments
  (`foo(1)`, `foo x`), the name is the scope, opened before upstream's pattern makes it a reference;
  what follows starts past it. With neither, `foo { … }` is left to upstream: the name as a scope
  would hold a block right after it (`foo{ x }`), whose names would find nothing.
- **Ruby:** that rule; `singleton_method`, `module`, and the bodies of `class` and
  `singleton_class`, as scopes that don't inherit, as Ruby's are (the body, so that `class Foo < x`
  and `class << x` read `x` where they are, as Ruby does: the verifier's F1, at the mod's word); `rescue => e`, `for x in`, and the names a pattern match binds (`in
  x`, `in [a, *r]`, `in {id: x}`, `in … => x`, `v => x`, `v in x`) as definitions; `_1` to `_9`
  as definitions where they are, each use its own.
- **JavaScript, TypeScript and TSX** (one set: their packages' locals include JavaScript's):
  `x =>`, `catch (e)` and `for (const x of …)` each a scope with its name defined in it; imports'
  names, the alias where there is one. Upstream makes `arrow_function` a scope already, but its
  pattern comes after the additions, and an arrow's first byte is its parameter's, so the additions
  open one first and define the parameter in it; without that, the parameter would be the scope
  around's too. In JavaScript locals change only the builtins' colours (`console`, `require`, …),
  so these matter for a name like those.
- **Left out, as locals can't say them.** The `x` of Ruby's `def x.m`: Ruby reads it where the
  `def` is, but the method's parameters and body need one scope that starts before them, and `x`
  comes first, so it is in that scope and finds nothing there (10 nodes in the verifier's 598 Ruby
  files were `class << x`, now right; `def x.m`, 5 in 4 files, stays a method). Ruby's `it`: a pattern can't tell the block's `it` from
  RSpec's `it "does" do`, a call, which would be drawn as a variable. Ruby's `in {name:}`: its only
  node is the key, a symbol, and a reference takes its definition's colour, so every use of `name`
  would be drawn as a symbol. JavaScript's `const {s} = o`: a reference takes its definition's
  colour only if it has one, and JavaScript's highlights give that node none, so it would change
  nothing. A Ruby method name on the line after its `.` (`user.\n  name`) is past the operator's
  scope, and is a reference again.
- **Checked** by `mix geex.catalog` with each package it builds, as the TypeScript query is: a
  grammar change that renames a node they name stops the build, and so does a grammar geex adds to
  whose recipe names no locals.
- **Cost:** on the files of §3, Ruby's whole-file locals go from 21.8 to 24.3 ms (398 KB) and 2.6
  to 2.8 ms (95 KB); JavaScript's are within the noise (13.3 ms at 546 KB, 100 ms at 2.3 MB).

## Consequences

- Ruby's locals are `variable` (or `variable.parameter`, for a parameter and its uses); a bare
  identifier that is no local is still a method. JavaScript's and TypeScript's locals named
  `console`, `document`, `require` and the rest are no longer builtins; their parameters' uses take
  the parameter colour, where they were `variable`.
- geex's additions (§7) fix most of what upstream's locals leave out; what they can't is listed
  there, and stays as upstream has it. A grammar that renames a node they name loads with the
  package's locals alone, with a warning, until geex's query follows it.
- A highlight pass in a file of those four languages costs the locals of all of it (§3).
- `catalog-v6` rebuilds every package. Only ruby (new), javascript, typescript and tsx change, by
  the one more file they carry; the rest are the same bytes with the same hash, under the new
  release's URL. The geex that ships with it is the first to install it from the
  catalog.
- A package from `catalog-v5` and earlier, or a local one without the file, is coloured as before.

**Left:**

- tree-sitter's exact order for the walk. It is the order its cursor gives captures over the query
  upstream compiles, the locals and the highlights in one, where an unfinished highlight's match
  can hold locals' captures back; following it would ask that whole query of every parse, beside
  the locals'. Meanwhile the rule above keeps the additions to what both orders agree on.
- Working out only what an edit changed. The table would be kept from the tree before and mended,
  where scopes, definitions and the names in them changed. Every mistake there is a wrong colour
  far from the edit, found by nothing; it is worth doing if a file of a size people edit shows the
  cost.
- Other uses of the table, such as marking a name's other uses under the cursor, wait for someone to
  want them.

## Alternatives

- **`tree-sitter-highlight` itself.** It reads a whole file each time and yields events from start
  to end, the reasons ADR-0059 gave; and it has no kept tree, no window and no rule of geex's.
- **Working out the locals in Elixir**, from `matches/4` over the whole text. The same walk, with
  every match turned into terms first and the table in the highlighter's heap, which ADR-0059 keeps
  from growing with the file.
- **In the frame**, from where the screen's scopes begin. A JavaScript file's outermost scope is all
  of it, so the frame would read from the top of the file.
- **Only what changed** (under *Left*).
- **The locals as patterns at the head of `highlights.scm`**, the way upstream compiles them, so that
  geex 0.11.0 could install the packages. It would then draw nothing new with them, and ask them in
  every frame for nothing.
- **geex's own `locals.scm` for Ruby**, in place of upstream's. It would fork a query upstream
  keeps, to be followed by hand at every tag, for what a few patterns before it do (§7).
- **A capture of geex's own** (a veto: "never a local"). Clearer than an empty scope, but upstream's
  crate wouldn't know it, so the run beside it couldn't check the additions.
- **Leaving out the `#is-not? local` patterns.** Ruby's method calls with no arguments would no
  longer look like methods, JavaScript's builtins like builtins, and a local's uses still wouldn't
  look like its definition.

## See

`tree_sitter_wasm`: `native/tree_sitter_wasm/src/{grammar,parse,query,locals}.rs`, its README and
tests; `lib/geex/highlight/locals.ex`, `lib/geex/highlight/grammars.ex`, `lib/geex/install.ex`, `lib/mix/tasks/geex.catalog.ex`,
`catalog/grammars.exs`; `tree-sitter-highlight` 0.26.9, `src/highlight.rs`;
[testing.md](../testing.md) 2026-12-16.
