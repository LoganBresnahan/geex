# ADR-0058: The document in pieces, and undo from a kept state

- **Status:** Accepted 2026-12-11 (the maintainer's go for a tree-based `Doc`, with leave to
  accept the ADR), item 26.7 of the [roadmap](../roadmap.md). Built 2026-12-12 (the amendments
  below)
- **Date:** 2026-12-11
- **Amends:** [ADR-0031](0031-undo-redo-history-operations.md) §2 (an undo replays from the base),
  [ADR-0032](0032-listener-first-agent-integration.md)'s step-e amendment (a blame is one entry per
  line)
- **Relates to:** [ADR-0014](0014-editor-state-and-dispatch-ownership.md) (the pure core),
  [ADR-0033](0033-durable-ledger.md) (a reopened file replays its ledger),
  [ADR-0035](0035-the-loop-never-waits.md) (the key loop never waits on work that grows with the
  file or its history)

## Context

`Geex.Buffer.Doc` is a list of lines, and a `Geex.Blame` a list of writers, one per line. BUG-39
made an edit walk those lists once, to its row. A tree was left as the rest of the fix. Measured
before deciding, the typing it was meant for is the smaller half.

**A keystroke.** One character typed in the middle of a 900 KB file (23,453 lines) costs the
buffer about 1.2 ms: the insert 0.08, its byte offset 0.09, its blame 0.12, and joining the lines
into the text the frame draws 0.75.

**An undo.** ADR-0031 replays the base and every command but the last, "acceptable for v1", with a
stack of past states as the fix "if profiling ever shows it bites". It does. Every character typed
is a command, a ledger keeps them across restarts, and nothing drops old ones unless someone runs
`mix geex.ledger compact`. The key loop waits for the answer. One undo after 5,000 typed
characters, on a real `Geex.Buffer`:

| file | one undo |
| --- | --- |
| 20 KB | 32 ms |
| 320 KB (geex's own `loop.ex` is 310) | 2.2 s |
| 900 KB | more than 5 s: the call times out, and the loop shows nothing |

A 5,000-edit ledger of a 100 KB file is 1.2 MB, and the largest ledger on the maintainer's machine
is that size. This is BUG-41.

**Reopening.** The buffer replays the whole ledger as it starts: 5,000 edits take 0.15 s on a 20
KB file, 0.6 s on 100 KB, 2.1 s on 320 KB and 6.6 s on 900 KB, of which decoding the lines is
0.03 s.

All three are one cost, a command's, which grows with the file. An undo and a reopening pay it
once for each command in the history.

## Decision

1. **A `Doc` is a list of pieces.** A piece is a run of whole lines kept as one binary, with its
   line count. A new text is cut at line ends into pieces of about 64 lines, or 8 KB where the
   lines are long; a line is never split between two. An edit finds its piece by the counts,
   rebuilds that piece (cut again when it has grown past twice the size) and shares the others. The
   text is the pieces joined. A `Doc` keeps its line count as it keeps its byte size.

   This is a tree one level deep. On the 900 KB file it has 367 pieces, which are walked in two or
   three microseconds.

2. **Everything else asks `Doc`.** No module outside it reads its fields. One that needs a line,
   a range or a count asks for that, and one that needs every line asks for the list, which is
   made then.

3. **A blame is a list of runs**, `{lines, writer}`, neighbours with the same writer joined. The
   lines a command changed are found as now, by the longest prefix and then the longest suffix of
   lines the two documents share, with a piece both hold passed over whole. The rule for whose a
   line is doesn't change. A ledger's checkpoint keeps its one entry per line on disk, and one
   whose blame doesn't match its text's line count is brought to that count as it is read.

4. **The history keeps a state every 100 commands**: the document and the blame as they stood
   then. An undo replays from the newest one at or before where it is going, at most 99 commands,
   and so does what a per-agent revert replays. These states are a cache. Replaying from the base
   gives the same values, and a property holds the two together.

5. **Undo and redo answer the loop with a view**, as its edits do (BUG-38): not every line, the
   blame and the history.

6. **What a command makes doesn't change**: the same text, coordinates, errors and blame for every
   input, negative rows included. `doc_walks_test.exs` holds the new `Doc` to the list functions it
   replaces. The cassette's golden stays as recorded (invariant 3).

## Consequences

Measured on a prototype, which gives the same text and the same blame as today's code after
5,000 replayed edits on each file (medians, mid-file):

| | lists | pieces of 64 lines |
| --- | --- | --- |
| an insert, 900 KB | 84 µs | 3 µs |
| its byte offset | 86 µs | 2.4 µs |
| its blame | 122 µs | 11 µs |
| the text joined | 745 µs | 48 µs |
| 5,000 commands replayed, 900 KB | 1,570 ms | 81 ms |
| the same, 320 KB | 438 ms | 64 ms |
| the same, 20 KB | 28 ms | 55 ms |
| the document in memory, 900 KB | 182,000 words | 4,800 words |

- With a state kept every 100 commands, an undo replays about a millisecond's work whatever the
  file and however long its history.
- Reopening still replays every command. It stops growing with the file: about 0.1 s for 5,000
  edits. It still grows with the history; compacting on idle is the roadmap's, undecided.
- On a small file one command's replay costs more than the lists' (11 µs against 6 on 20 KB),
  nearly all of it comparing the edited piece line by line for the blame. The bytes the two
  pieces share, which the BEAM compares natively, should find the same lines; settled, with the
  piece size, when it is built.
- Two `Doc`s with the same text can be cut differently. How one is cut follows from the text it
  was loaded from and the commands applied since, so a replay still makes an equal value;
  anything else compares texts.
- An edited piece is a new binary of a few KB, where the list shared each line. The kept states
  hold about one such piece for each piece edited since the last.

## Alternatives

- **Kept states on the lists.** This bounds an undo too, at about 30 ms on the 900 KB file, but
  each state copies the list down to its last edited row (up to 0.75 MB there), and a reopening is
  no faster.
- **A balanced tree** (weight-balanced, or a finger tree). Every operation walks one path, and the
  2–3 µs spent walking 367 pieces become less than one. That difference shows past about 100,000
  lines, where the rest of geex costs far more; it isn't worth a rebalancing proof in the core
  every command runs on. Pieces become its leaves if it ever is.
- **A list opened at the last edit** (a zipper). Typing in one place costs nothing, but a jump
  costs what it does today, and the text is still joined line by line.
- **Keystrokes recorded a word at a time** (ADR-0031's deferred coalescing). Fewer commands to
  replay, but it changes what an undo takes back and what the ledger records. A question of its
  own.

## See

[bugs-fixed.md](../bugs-fixed.md) BUG-39 and BUG-41; `lib/geex/buffer/doc.ex`, `blame.ex`, `history.ex`;
`test/geex/buffer/doc_walks_test.exs`.

---

## Amendment (2026-12-12): the pieces and the runs, as built

§1 to §3 and §6, with what the decision left to the building:

- **Where a text is cut.** A new piece takes as many whole lines as fit in both 64 lines and 8 KB,
  and at least one, so a line longer than that is a piece of its own and an edit beside it doesn't
  copy it. An edited piece is cut again past twice either. Nothing joins pieces that edits made
  small: a piece always holds a line, so there are never more of them than lines, and only text
  typed or pasted adds any.
- **64 lines stays.** Pieces of 32 lines and 4 KB replay a small file's commands a third faster
  and are no quicker on the largest file, where they are twice as many to hand to the loop for a
  frame; 128 lines is slower for every file.
- **The lines two documents share** are found from the bytes they share, natively (`Doc.shared/2`).
  That takes the cost a small file would have paid: a typed character there costs what it did.
- **A blame's runs are always as few as they can be**, so two blames with the same writers are
  equal (2026-12-12: have the same `runs/1`, the sixth amendment). `Geex.Buffer.blame/3`, a snapshot and a ledger's checkpoint give one entry per line.

Measured on the code before and after, the same day (medians, mid-file, an idle machine):

| | 20 KB | 320 KB | 900 KB |
| --- | --- | --- | --- |
| a typed character in the history | 5.2 → 4.6 µs | 100 → 5.5 µs | 290 → 9.8 µs |
| the text joined | 11 → 0.6 µs | 230 → 10 µs | 700 → 39 µs |
| 5,000 commands replayed | 24 → 36 ms | 490 → 40 ms | 1,950 → 52 ms |
| a ledger of 5,000 edits reopened | 102 → 70 ms | 1,400 → 105 ms | 4,000 → 143 ms |
| one undo after them | 67 → 35 ms | 1,050 → 62 ms | 4,800 → 104 ms |
| the document in memory, in words | 4,076 → 129 | 65,599 → 1,741 | 185,219 → 4,887 |

A typed character with its frame takes 13.5 ms on the 900 KB file, where it took 17: what is left
there is the loop's, which still reads the text as a whole.

---

## Amendment (2026-12-12, second): the kept states, as built

§4 and §5:

- **`Geex.History` keeps `{n, document, blame}`** after every 100th command still applied, newest
  first, with how many commands are applied. `History.state_after/2` gives the document and blame
  after the first `n`, replayed from the newest one kept at or before them. An undo, a per-agent
  revert and a ledger's compaction all ask it, so the three replay at most 99 commands. An undo
  past a kept state drops it.
- **A cache, held to the replay.** A property takes a history through every kind of transition,
  half of the runs starting with 95 to 205 typed characters so that the rest cross a kept state
  both ways, and compares each kept state with a replay from the base. An attestation credits the
  group's lines in the kept blames as it does in the base's (ADR-0033's BUG-9).
- **`Buffer.undo/2` and `redo/2` take `reply: :view`**, as `dispatch/3` does, and the loop asks for
  it. An undo on a 2,000-line file copied 15,000 words into the loop, and copies 210.

One undo after 5,000 edits, where the key loop waits for it (a real `Geex.Buffer`, the code before
this ADR and now):

| | 20 KB | 320 KB | 900 KB |
| --- | --- | --- | --- |
| one undo | 28 → 1 ms | 1,330 → 1.3 ms | 4,300 → 2 ms |

After 20,000 edits it is the same 2 ms. In the terminal, `Alt+Z` on the 900 KB file reaches the
screen in 63 ms, where it took 1.8 s. The 50 states kept by 5,000 edits take about 440 KB there.
Opening the file still replays every command (§ Consequences).

---

## Amendment (2026-12-12, third): a frame drawn from the pieces

§2, for what the loop draws. A buffer's view (`Geex.Buffer.view/2`) carries its `Doc` beside the
text, and a frame and the mouse ask that for the rows on screen, the byte the first of them starts
at, the cursor's line and the line count. Each of those split or scanned the whole text.

- **How far a file reaches is kept by its pieces.** `Doc.by_piece/3` gives what a function answers
  for each piece of a text, and keeps an earlier call's answers for the pieces the two documents
  start and end with. The widest line (`Geex.Loop.Extent`) is the widest of the pieces', so a
  change measures the piece it is in. What a piece is stays the `Doc`'s own business.
- **The view still has the text**, whole, for what reads all of it: a search, a replace's plan, a
  hash. Its bytes are shared between processes; the pieces are copied with each view, 4,900 words
  on the 900 KB file.
- **A frame costs the same in a file of any size.** `size_cost_test.exs` draws one, and one after a
  notch of the wheel, in a file of 1,000 lines and in one of 100,000: 166,000 reductions and
  168,000, where the code before took 169,000 and 539,000.

A frame on 900 KB, with the key before it (medians of 41, an idle machine):

| | Elixir | Chinese |
| --- | --- | --- |
| a repaint | 7.1 → 3.6 ms | 7.6 → 6.8 ms |
| a notch of the wheel | 7.2 → 3.5 ms | 7.2 → 6.9 ms |
| `Down` | 11.8 → 7.6 ms | 8.0 → 7.2 ms |
| a typed character | 13.7 → 8.1 ms | 33 → 6.4 ms |

What a `Down` and a typed character still take over a repaint is the key's own work, which reads
the text as a whole (`Geex.Loop.Keymap`). It is next.

## Amendment (2026-12-12, fourth): a key reads the lines it is about

§2, for the keys. `Geex.Loop.Keymap`, and what the loop works out around it (where the cursor lands
after an insert, the column Up and Down keep, a copied selection, a grid address), took the text
and split it, most keys several times. They take the `Doc` now and ask it for a line, for a few, or
for the lines from one on: `Doc.lines_from/2` and `lines_back/2` read a piece at a time as they are
taken, for the bracket search and the next word.

- **Each key does what it did.** The keymap from before and this one gave the same answers on
  60,000 random files, each cut into pieces anywhere.
- **`line N` took a snapshot** for the number of lines: every line, the blame and the history,
  copied twice (`Geex.MCP.ViewActions.line/1`). It reads the view.
- **`size_cost_test.exs` holds them to it, two ways.** Each of 48 keys, mouse actions and typed
  commands, with its frame, costs at most 1.25 times as many reductions in a file of 100,000 lines
  as in one of 1,000 (1.14 measured; before, 43 of them cost more, up to 5.6 times). And none calls
  what reads a text whole: `Doc.text/1`, `lines/1`, `new/1`, a snapshot, or `:binary`'s `match`,
  `matches` and `split` on more than a few pieces' bytes. One walk by a BIF is too cheap for the
  first check to see: 46 made such a call before, and it passed three of those.
- **No snapshot for one answer** (later the same day). Opening an agent's row in the edits pane,
  answering `y` to a revert, and closing or deleting a file each took a whole one, for a line, for
  nothing and for a flag. They ask for that instead: `Buffer.first_line_of/2`, `apply_revert/2`'s
  `:ok`, `Buffer.status/1`. In a 900 KB file with 5,000 edits each goes from about 6 or 7 ms to
  under 1. Only taking in an outside change and the frozen MCP surface take one now, and a test
  reads the compiled code for that.

A key and the frame after it, in 2.7 MB (100,000 lines), before and now, and in a file of 27 KB with
the same screen (medians of 61, an idle machine):

| | 2.7 MB | 27 KB |
| --- | --- | --- |
| `Down` | 16.9 → 3.2 ms | 2.2 ms |
| a typed character | 10.3 → 4.0 ms | 2.4 ms |
| Enter | 19.1 → 4.6 ms | 2.8 ms |
| Backspace | 17.8 → 4.4 ms | 2.9 ms |
| a selection copied | 10.1 → 3.1 ms | 3.0 ms |
| `line 500`, typed | 33.1 → 3.8 ms | 2.9 ms |

**What still reads all of a text** is what is about all of it: a search, a replace's plan, a hash,
a save. Those that take long run off the key loop ([ADR-0035](0035-the-loop-never-waits.md)).

## Amendment (2026-12-12, fifth): what the kept states hold, and where an undo changed the text

A review of all four amendments above, by a second agent, found three costs they missed and one rule
that reads a damaged ledger wrong.

- **What the kept states take is bounded** (§4, and the last of the Consequences). A state holds the
  pieces edited since the one before it, and a piece is a line of any length: 3,000 characters typed
  in a file that is one 5 MB line kept 30 copies of that line, 150 MB. Each state now has the bytes
  it takes beside the one before it (`Doc.share/2`: the text of the pieces only it has, its list of
  pieces, its blame's runs), and the history keeps the newest that fit in 64 MB, the last two
  whatever they take. Typing in that file now keeps 60 MB. An undo back past the oldest replays from
  the base, once, and keeps states again on its way: there, one second at the 1,101st undo in a row,
  and 30 ms for most of the others. In a file of ordinary lines a state is counted at a few KB, or a
  few hundred where the edits are all over 100,000 lines, so 64 MB holds tens of thousands of edits.
- **An attestation shares what it doesn't change.** It credits a group's lines in every kept blame
  (the second amendment), and copied each of those blames to do it, even with none of the group's
  lines left in them. With 4,000 runs and 70 states kept, 4 MB for each write an agent makes; now
  nothing.
- **Where an undo changed the text is found from the pieces** (§2). The fourth amendment says none of
  its 48 keys costs more in a long file. It counted the loop's work, and not the buffer's, which the
  loop waits for. The highlighter is told where an undo, a redo, a revert or a fast-forward changed
  the text, and that was found by comparing the whole text before with the whole text after: 2.6
  million reductions in 100,000 lines, and 27,000 in 1,000. `Footprint.between/2` takes the two
  documents and starts from the lines they share. It gives the same answer, which a property holds
  to the old one, for 38,000. `size_cost_test.exs` counts the buffer's work too now, and looks there
  for what reads a text as a whole. In 100,000 lines (3.9 MB) an undo goes from 4.9 ms to 2.8 and a
  redo from 2.7 to 0.5.
- **A checkpoint with a writer too few or too many credits no line.** §3 had its blame "brought to
  that count". One entry lost moves every writer after it to the line before its own, so nearly
  every line was credited to its neighbour's. Only a ledger damaged or edited by hand has one, and
  who wrote its lines is no longer known.

The reference a kept state is held to, every command replayed over the base, is now in the tests
(`test/support/blame_reference.ex`): nothing in `lib/` replays that way.

## Amendment (2026-12-12, sixth): a blame is open where the last command changed it (BUG-52)

§3 made a blame's size follow how often the writer changes down the file, and a command still walked
and copied every run above its line. A formatter that changes every other line leaves a run for each
line, and then a change of thousands of hunks costs their number squared: 3.6 s to take back 8,000.

- **A blame has a line it is open at,** with the runs above that line, nearest first, and the runs
  from it on. A command moves what is between its line and that one from one side to the other, and
  leaves the blame open at its own. Commands come near each other, a change's hunks from the bottom
  up and typing on one line, so that is nearly nothing.
- **Where it is open is the module's own business.** `Geex.Blame.t` is opaque. `runs/1` gives the runs
  from the top, as few as they can be, and those of two blames are equal just when their lines have
  the same writers. Comparing two blames compares that, where the same commands didn't make both.
- **The kept states share more:** two with typing between them have the runs above it in common as
  well as those below.

Taking back a change of 4,000 hunks in 8,000 lines, in the buffer: 540 ms → 93; 8,000 in 16,000,
3.6 s → 0.39. A test counts the 4,000 commands' steps, 3 million reductions and 68 million before,
and another the whole of taking such a change in and back, 17 million and 1,420 (81 with BUG-51's fix
alone).
