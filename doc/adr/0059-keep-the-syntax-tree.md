# ADR-0059: Keep the syntax tree: read what changed, ask about what is shown, and read the languages inside

- **Status:** Accepted 2026-12-12 (the maintainer's go for what `tree_sitter_wasm`'s README named as
  its next step, an incremental reparse from a kept tree, with leave to change both repositories).
  Built the same day, with `tree_sitter_wasm` 0.1.1 and 0.1.2
- **Date:** 2026-12-12
- **Amends:** [ADR-0035](0035-the-loop-never-waits.md) (what the highlighter keeps, and how a frame
  finds its colours), [ADR-0040](0040-bare-geex-and-the-catalog.md) §9 (no languages inside others),
  [ADR-0043](0043-markdown-preview.md) §4 (how the preview reads inline markup),
  [ADR-0056](0056-a-background-under-typescript-only-syntax.md) §3 (how its ranges are kept)
- **Relates to:** [ADR-0021](0021-capability-connections.md) §7 (one native parser, grammars as wasm),
  [ADR-0022](0022-capability-reactor.md) (one highlighter process per buffer, which §3 there already
  meant to reparse incrementally and show the screen first)

## Context

`TreeSitterWasm.highlight/3` parsed a text, walked all of its tree for captures, returned them and
threw the tree away. Two things followed.

**A pass cost the file.** After each change geex read the whole file again. What was typed got its
own colour when that was done: 128 ms later in geex's own `loop.ex` (242 KB), and half a second
later in a 900 KB file. No frame waits for a pass (ADR-0035), but a second core ran beside every
key. Much of geex's code was there to make the result bearable: 176,000 spans packed into a binary
with a search index of its own.

**A file had one language.** The code in a Markdown file, and its emphasis, links and inline code,
were all one colour, as was the HEEx in an Elixir file. Which bytes are another language is
something only the tree knows, and reading just those bytes needs a parser that can be told to.

tree-sitter does both: a tree can be given to the next parse, which uses what didn't change, and a
parse can be given the ranges to read. The library didn't offer either.

## Decision

**1. The library hands out the tree.** `parse/3` gives one; `spans/3` asks it for the captures over
some bytes; `matches/4` asks it a query of geex's own. A tree is a reference: it never changes, any
process can ask it, and its memory, outside every process's heap, goes with the last reference.

The next parse takes the last tree (`:after`) and no edit. The library finds what changed by
comparing the two texts, natively. So an undo, a merge, a formatter's rewrite and an edit nobody
described are all followed as a keystroke is, and no caller can describe one wrongly.

**2. A text stays read** (`Geex.Highlight.Syntax`): its language, its tree, and the same for the
languages inside it. The highlighter process keeps the one its last pass made. The next pass starts
from it and reads what changed.

**3. A frame asks for the bytes it shows.** Nothing is indexed or packed, and no list of spans
exists for the whole file. The edits since the pass still move what is found
(`Geex.Highlight.Optimistic`, unchanged in what it gives), the question being moved back across them
first.

This is work in the frame's way, so it is bounded. A text nested thousands deep can take seconds to
ask. (One that is only long doesn't: 4,000 lines of strings joined by an operator take 3 ms, a
pipeline of 4,000 calls 4 to 8.) A look-up that takes 20 ms gives the frame no colours, and the frame
is drawn again in case the machine was busy. After three in a row the text rests: it has no colours
for a second and is then asked again, and each time it is slow again it rests twice as long, up to
64 s. A pass that lands is given one frame's time.

**4. The languages inside.** `Geex.Highlight.Injections` keeps queries of geex's own, as the preview
does (ADR-0043 §4), for where a text has another language in it:

| in | what |
| --- | --- |
| Markdown | emphasis, links and code in headings, paragraphs and table cells; fenced code by the language it names; HTML; YAML and TOML front matter |
| HTML | scripts, styles |
| Elixir | `~H` |
| HEEx | what is between braces and in EEx tags |

- **Each stretch is a text of its own**, with a tree of its own and languages inside it in turn, four
  deep. A quote's `> ` at the start of each line isn't the stretch's: the parser is given the rest,
  and the `> ` keeps the quote's colour.
- **They are read around what the last two frames showed**, in every pane that shows the file: 4 KB
  each way, and again once less than 2 KB of that is left. A 466 KB Markdown file can have 12,000 of
  them. A frame that comes to ones not read yet reads them itself if 4 ms will do; else they are read
  in the background, and the frame is drawn again.
- **One whose text didn't change is kept**, wherever an edit moved it. The one that was edited is
  read from its last tree, but for Markdown's inline markup, read from nothing. Whether a `*` begins an
  emphasis is up to the text after it, and that grammar doesn't tell tree-sitter that it read on to
  see: from the last tree, a `*` typed to end an emphasis could leave none. It is a paragraph at most.
- **A grammar that isn't installed, or that turned geex's query down, costs only its own colours:**
  the text keeps those of the language around it. One installed later is picked up by the files that
  are open. One not compiled yet is never waited for.
- **One that takes too long is given up too.** A stretch has a second, and 4 ms more for each KB,
  where the file has 5 s. A few words that make no sense in a language can keep its parser at them for
  a minute (`for p-*/*/*/*/*/*/e in`, read as Python), and the colours of all the file wait for the
  stretch you type in. The next read tries it once more, since the machine may have stood still the
  first time, and after that it is left until its text is another. Of 86,000 real files none took more
  than 5 % of that limit, but for whole files read as one paragraph of Markdown.
- `mix geex.catalog` compiles each query against the grammar it builds, so an upstream release that
  renames a node stops the build, not a user's colours.

**5. One rule decides a byte** (`Geex.Highlight.Layers`), for the editor, `geex highlight` and the
preview's code blocks, which each had their own. Within a language the narrowest span wins, then the
more particular name. A language inside takes its own bytes from the one around it, colours and all,
so a block of code is drawn as a file of it would be. Markdown's inline markup is the exception: it
is laid over, so emphasis in a heading adds its italics, and its colour if the theme gives it one.

**6. A text with a syntax error, left alone for a second, is read from nothing.** Reading only what
changed can find other colours around an error than reading it all. Over real files in 14 languages,
edited at random, the two differed 169 times in 333,593 texts with an error, and twice in 253,543
without. So the colours of a text at rest depend on the text, not on how it was typed. If the parser
of a language inside has no turn for it then (§7), the text keeps the colours it has and is read again a
second later.

**7. Files of one language take turns.** A grammar's parser reads one text at a time, and a start
can open thirty files that want the same one.

- **A file waits for its turn however long that is**, and its 5 s begin when it has the parser.
  Counted from the asking, they were over before the last files had a turn, and those stayed plain
  until they were edited.
- **For a language inside, a pass or a fill waits 100 ms in all**, so another file's long read doesn't
  hold up this one's own changes. What had no turn is left unread, and the next fill tries again. One
  that was edited is waited for up to 5 s: its colours would go and come back.
- **A frame's 4 ms (§4) count the wait too.** A wait and a read each get what is left of them, so it can
  be twice that.
- **A grammar is compiled once**, however many files ask for it at the same time
  (`Geex.Highlight.Once`), and that the engine turned it down is kept until its package is replaced.
- **No parse holds one of the BEAM's schedulers.** The library tries a call for up to a millisecond
  where it was made, without waiting there for a parser, and goes on with it in a thread of its own.
  When the system has no thread to give it says so (`:system_limit`), and the colours stay as they were
  until the next change.

**8. The library builds its own copy of tree-sitter, with one line changed.** At the end of a text
tree-sitter copied all it had read once for each way the text could be read, which can be thousands,
with no look at the clock. 128 KB of Python signatures (`*args, **kwargs`) pasted into one Markdown
paragraph took 24 s and 5.6 GB, whatever the limit, and 50 KB of `a=>` in Erlang 12 s and 3.4 GB. It
takes 64 ways to the end at most now, as many as it already followed at once: 0.4 s and 0.15 s, in tens
of megabytes. With the line and without, the whole trees of 86,000 readings of files in 17 languages
are the same. tree-sitter's newest release, 0.27.2, has the old line. So another version of it means
putting the published crate in the library's `vendor/` and changing the line again; a test of the
library's fails without it.

## Consequences

Measured 2026-12-12 on the maintainer's machine (8 cores), geex 0.9.0 and this, the grammars compiled
(medians; a typed character is one of 15 in a row mid-file, until its pass has landed):

| file | first pass, before | after | a typed character, before | after |
| --- | --- | --- | --- | --- |
| `loop.ex`, 242 KB | 130 ms | 70 ms | 130 ms | 43 ms |
| Elixir, 878 KB | 550 ms | 255 ms | 550 ms | 165 ms |
| TypeScript, 505 KB | 60 ms | 35 ms | 60 ms | 4 ms |
| `roadmap.md`, 77 KB | 30 ms | 27 ms | 28 ms | 5 ms |
| `testing.md`, 645 KB | 250 ms | 225 ms | 250 ms | 6 ms |

- **How much is used again is up to the grammar.** Elixir's leaves much of a tree unusable, so a
  large Elixir file gains least. The first character after a whole read can cost more than the next:
  110 ms in `testing.md`.
- **A frame's look-up costs more than it did:** 0.1 to 0.5 ms for 3,000 bytes, where the index took
  0.1 at most. In reductions, the loop's and the highlighter's together are no more than they were.
- **Memory.** A tree takes 10 to 60 times its text, 36 MB for `testing.md`. Typing 100 characters in a
  file took geex, over what it takes with none open, 45 MB for `loop.ex` (75 before), 105 for the 878
  KB file (200) and 85 for `testing.md` (95).
- **What the highlighter's process holds doesn't grow with the file**, or with how far it was
  scrolled: it forgets the languages it read around earlier frames. A pass over a Markdown file does
  copy into it what it knows of those around the screen, some 11,600 words where other files' take
  300.
- **A file with bytes that aren't UTF-8 has colours.** The old call refused it (BUG-59).
- **However deep a text is nested, the editor stays.** tree-sitter calls itself for each level of a text
  it read in more ways than one. 12 KB of `a=>a=>a=>` in an Erlang file ran out of a scheduler's stack,
  and the VM went with it, in every release so far (BUG-60). The thread a long parse has (§7) has a
  stack for the text, and §8 keeps what it holds meanwhile to megabytes.
- **What a text made for it can still do.** tree-sitter doesn't look at the clock within one token, so
  32 KB of NUL bytes in a Bash file take 11 s of a core, with the file's colours late. And memory has no
  limit of its own: 256 KB of nothing but `![` in one paragraph take 1.1 GB for three seconds. Of 113
  real files in 17 grammars none came near either: reading one took 48 MB at most.
- **The preview** leaves a quote's marks out by range, where it copied each paragraph with them
  blanked. Of 195 documents' trees 193 are as they were, and in the others a few links no longer take
  in the next line's indent; every row is drawn the same. Its code blocks show the languages inside
  them too.
- **Markdown's markup needs colours from the theme.** Its grammar's names for it (`text.title`,
  `text.emphasis`) aren't those a theme ported from Zed has (`title`, `emphasis`), so
  `Geex.Theme.style_for/2` tries those second. Birds of Paradise's headings are therefore its title
  colour, in the preview as well, which used the accent.
- **Gone:** `Geex.Highlight.SpanIndex`, the packed ranges, `Geex.Highlight.spans/3`,
  `Geex.Markdown.language/1` (now `Injections.language/1`).

**Left:**

- A block written across several EEx tags is read a tag at a time, so its `<% else %>` and
  `<% end %>` are names, not keywords. Reading the tags as one text needs all of a file's at once,
  which the window rules out.
- No query for a template in JavaScript, SQL in a string, or the Markdown in Elixir's docs. Each is a
  few lines in `Injections`, when somebody misses it.

## Alternatives

- **The edit from geex, not from comparing texts.** tree-sitter wants each edit's place, and geex
  has it for most commands. One wrong footprint gives a wrong tree with nothing to show it, and some
  edits have none. Comparing costs microseconds.
- **Incremental parsing alone, the spans as before.** It leaves the walk of the whole tree, a third
  of a pass, and the packing of what it finds.
- **`tree-sitter-highlight`**, the crate that does injections. It reads a whole file each time and
  yields events from start to end: no kept tree, and no window.
- **Upstream's `injections.scm`, packaged with each grammar.** They lean on directives
  (`#offset!`, `injection.combined`) each editor implements for itself, and would need a catalog
  release before anyone saw a colour. geex's queries are a few lines each and ship with geex.
- **All the languages inside read at once.** 12,000 trees for one Markdown file, and every pass
  handing them over.
- **A limit on a parse's memory instead of §8.** tree-sitter can be given functions to allocate with, but
  no way to stop in the step that took it all.

## See

`lib/geex/highlight/{syntax,injections,layers,optimistic,reactor,grammars,once,ranges}.ex`,
`lib/geex/markdown/parse.ex`;
`test/geex/highlight/{syntax,injections,layers,once,reactor,reactor_busy,reactor_compile}_test.exs`,
`test/geex/loop/{injections,frame_cost}_test.exs`; `tree_sitter_wasm`'s README;
[testing.md](../testing.md) 2026-12-12.
