# ADR-0039: The mouse

- **Status:** Accepted 2026-10-17 (the maintainer's asks, with the coordinator session's
  additions, relayed by the coordinator session and built autonomously at the maintainer's word).
  Step 1 of 3: the foundation, in the file panes. **Amended 2026-10-17, step 2:** the rest of
  the screen clickable (§6), and Alt+click extends a selection (§3). **Step 3, 2026-10-17:**
  resizing by drag handles, which amends [ADR-0038](0038-split-panes-and-tabs.md) §6.
  **Amended 2026-10-18:** the scroll bars take the mouse (§7), and the edits pane's handle no
  longer moves when the pane takes focus. **Amended 2026-11-06 ([ADR-0043](0043-markdown-preview.md)):** the mouse in a markdown preview, and its glyph on the tab bar. **Amended 2026-11-09 (recorded 2026-11-10):** the tab bar's wheel and marks, the output pane's handle, a CRLF line's end. **Amended 2026-11-12 by [ADR-0051](0051-panes-on-alt-angle-brackets-digits-free.md):** a list is focused by `Alt+<` / `Alt+>`, not `Alt+P`.
  **Amended 2026-11-23 by [ADR-0042](0042-shell-commands.md)'s amendment of that date** (accepted,
  built the same day): a click on a link in the output pane opens it.
- **Date:** 2026-10-17
- **Relates to:** [ADR-0026](0026-terminal-input-model.md) (the terminal input model),
  [ADR-0027](0027-grid-command-addressing.md) (width never addresses), [ADR-0029](0029-selection-primitive.md)
  (the selection), [ADR-0015](0015-clipboard-subsystem.md) (the clipboard), [ADR-0034](0034-panes-tree-edits-hold.md)
  and [ADR-0038](0038-split-panes-and-tabs.md) (the panes, which deferred the mouse),
  [ADR-0035](0035-the-loop-never-waits.md) (the key loop never waits), [ADR-0036](0036-installed-binary.md)
  (restoring the terminal on every way out)

## Context

geex was keyboard-only: `Geex.Input.Parser` dropped mouse reports. With split panes, tabs, the
tree and the edits pane on screen, the maintainer wanted to use them with the mouse as well:
click to place the cursor, drag to select, scroll with the wheel, click the tree and the tabs,
and drag pane borders.

Taking the mouse has a cost: while an app has it, the terminal's own click-and-drag selection
(and so its copy) stops working.

## Decision

### 1. The terminal reports the mouse

- `Geex.TerminalIO` turns on mouse reporting when it starts: modes 1000 (presses and releases),
  1002 (moves with a button held) and 1006 (the SGR form). Not 1003 (every move): geex has no use
  for hover yet.
- It turns them off on every orderly way out, in `terminate/2`: Ctrl-X, `quit`, SIGTERM,
  `Geex.stop/0`, the installed binary's orderly stop. After SIGCONT it turns them on again, if
  they were on: a shell that took the terminal back while geex was stopped may have reset them.
  That matches the stty flags (BUG-3). It also turns off modes 1005 and 1015 (other encodings)
  when it starts, in case something left them on.
- A `kill -9`, or a halt that skips `terminate/2` (an `at_exit` hook doesn't run on a halt),
  leaves them on, as it leaves the alternate screen; `reset` clears both.
- **The `mouse` verb** (and the palette entry) turns reporting off, so the terminal selects and
  copies text itself again, and on. It is off until the next start; there is no setting to start
  with it off yet (ADR-0025's config layer).

### 2. The parser reads the reports

The SGR form `ESC [ < b ; x ; y M` (`m` for a release) is decimal, so coordinates past 223 (the old
form's limit) arrive whole. `Geex.Input.Parser` turns it into
`{:mouse, %{action, button, x, y, mods}}`: `action` is `:press`, `:release`, `:drag`, `:wheel` or `:move`;
`button` is `:left`, `:middle`, `:right`, the wheel's `:up`/`:down`/`:wheel_left`/`:wheel_right`,
or a number for buttons 8 to 11; `x` and `y` are 0-based; `mods` lists `:shift`, `:alt`, `:ctrl`. A
terminal that doesn't know mode 1006 sends the old `ESC [ M` and three bytes; those are read
too, so they never land in the buffer as text. A report whose rest is late (a slow link) is
waited for, not flushed as typed keys after the Esc timeout: nobody types `ESC [ <` or `ESC [ M`
(`Parser.mouse_report?/1`). Split right after `ESC [`, it can still be typed; a terminal writes a
report whole, so that needs a split in the middle of one write. A move with no button (mode
1003, not asked for) is `:move`.

### 3. In a file pane

- **A press** focuses the pane (from the tree or the edits pane too) and places the cursor. A
  screen column becomes a grapheme by the drawing's own width walk (`Geex.Width.col_at_display/2`,
  after the gutter and the horizontal scroll): both columns of a wide character land on it, a
  click past a line's end lands at the end, and below the text at the end of the last line.
  Commands still address graphemes (ADR-0027). The tab bar's row is §6.
- **A drag** selects from the press to the pointer, through the selection the keys use
  (ADR-0029), so `Alt+C`, `Alt+X`, `Alt+V` and typing over it work as they do with `Alt+H`. Held
  past the text's edge (above, below, or past the side), it scrolls a line or a column every 50
  ms until the pointer comes back or the button is let go.
- **Shift+press or Alt+press** extends the selection (or starts one at the cursor) to the pointer.
  Alt as well, since Windows Terminal keeps Shift+click for its own selection (§5); the
  coordinator session decided this for the maintainer.
- **A double-click** (the same cell within 400 ms) selects the word: a run of letters, digits and
  `_`, of spaces, or of other characters.
- **The wheel** scrolls the pane under the pointer, focused or not, 3 lines a notch; Shift+wheel
  or a sideways wheel scrolls 6 columns. It doesn't move the cursor, and the cursor may leave the
  view.
- **The scroll the mouse sets is kept** while the cursor stays where the mouse left it (a tab's
  `hold`, `Geex.Loop.Panes`). So a click near the bottom doesn't scroll the text by the
  scroll-off margin from under the pointer, and a wheel's scroll isn't undone on the next frame.
  The first key that moves the cursor brings it back into view.
- While the minibuffer is open, only its pickers take the mouse (§6); a release still ends a
  drag.
- Where an event lands is `Geex.Loop.Mouse`, pure. Nothing here waits on slow work (ADR-0035): a
  mouse event reads the tab's buffer snapshot, as a frame does.

### 4. Copying reaches the system clipboard

With the mouse taken, the terminal can't copy a selection, so `Alt+C` and `Alt+X` (and grid mode's
`copy` and `cut`) now also put the text on the system clipboard with **OSC 52**
(`ESC ] 52 ; c ; <base64> BEL`, `Geex.TerminalIO.copy/1`), as well as geex's own clipboard
(ADR-0015, unchanged). Nothing comes back: a terminal that doesn't support it, or refuses it,
ignores it. Text over 100 KB goes to geex's clipboard only, since terminals cap what they take.
geex doesn't read the system clipboard. Pasting with the terminal's own paste key still types the
text in.

### 5. Terminals

- **Windows Terminal** (the maintainer's) supports modes 1000/1002/1006 and OSC 52. With an app
  holding the mouse, **Shift+drag selects text in the terminal itself**, bypassing geex. So
  there, Shift+click may never reach geex: the terminal selects instead. Alt+click extends a
  selection in geex there. The `mouse` verb is the other way back to the terminal's own
  selection.
- **tmux** passes the mouse to geex whether its own `mouse` option is on or off, since geex asks
  for it. It takes OSC 52 only with `set -g set-clipboard on`; the default, `external`, ignores
  an app's.

### 6. Everything else clickable (step 2)

- **The tab bar** (`Geex.Loop.TabBar`, pure, so drawing and a click read one layout). A tab now
  reads ` N name × `. A click on a tab focuses its pane and shows it (the tab already shown keeps
  its selection). A click on its `×` closes it by `Alt+K`'s rules: refused while its buffer has
  unsaved edits and no other pane has it, without switching to it. A pane that isn't the only
  one shows its own ` × ` in the bar's last three columns. A click there closes the pane and its
  tabs, and a buffer no other pane has closes with it. That is refused while one of those buffers
  has unsaved edits; the pane's tabs stay as they were. (Since 2026-12-29 both ask instead, and a yes discards the
  edits: [ADR-0034](0034-panes-tree-edits-hold.md)'s amendment.) The pane you were in stays current
  unless it is the one closing. The only pane has no `×` and never closes. A pane too small to
  draw takes no click.
- **The tree**: a click on a row highlights it and does what Enter does: a folder opens or
  closes, and a file opens in the current file pane, which gets focus. The second press of a
  double-click on a folder does nothing, so the folder stays open. Its title focuses it. The
  wheel scrolls it, 3 rows a notch, and leaves the highlighted row. The scroll holds until a key
  acts on the list or the list is focused (`Alt+P`); then it shows the highlight again
  (`list_view/4`). A click on a folder keeps the scroll. Keys now scroll the list only as far as
  keeps the highlight in view; before, Up from the bottom row scrolled at once.
- **The edits list**: a click on an entry opens it, as Enter does: the entry drawn there, even
  if a newer edit arrived since. Its title focuses it; the wheel scrolls it, as the tree's
  does.
- **The pickers** (the palette, the buffers, the finder): the wheel moves the highlight a row a
  notch, not wrapping. A click on a row runs that row: it is the row you saw, even while the
  finder's newer search is still running. A click off the list closes the picker. The other
  minibuffer modes (typed commands, grid) take no mouse.
- **The status line**: a click on "behind disk (Alt+J)" fast-forwards.
- The dividers, the tree's edge and the edits pane's title row are drag handles (step 3,
  [ADR-0038](0038-split-panes-and-tabs.md) §6): a press there resizes, before anything else
  takes it.

### 7. The scroll bars (amended 2026-10-18)

The maintainer asked for the scroll bars to take the mouse; the coordinator session relayed it.
The scroll bars geex draws are a file pane's two: the vertical bar in its last column beside the
text rows, shown when the text has more lines than rows, and the horizontal bar in its last row
under the text columns, shown when a line is wider than they are. The tree, the edits list and
the pickers draw none.

- **A press on the track jumps** so the thumb is centred on the pointer, rather than paging. One
  press reaches anywhere in a long file, and the press then continues as a drag from the thumb's
  middle, so jump and drag are one gesture.
- **A press on the thumb takes it** where it was pressed.
- **Dragging scrolls the pane live.** Each drag event puts the grabbed cell of the thumb under
  the pointer, along the bar; the pointer may wander off the bar sideways. Past either end, the
  scroll stops at the top, or with the last line at the bottom of the pane (the widest line's end
  at the right edge, for the horizontal bar). The release ends the drag.
- **The inverse is exact.** The scroll for a thumb position is the least offset whose thumb is
  drawn there (`ScrollBar.offset_at/2`), so a drag back and forth returns to the same scroll.
- **It is the wheel's kind of scroll.** The press focuses the pane, and the cursor stays where it
  is (the tab's `hold`, §3), in view or not. The first key that moves the cursor brings it back
  into view.
- **One layout for drawing and clicking.** Where the bars are, the thumb, the hit and the inverse
  are `Geex.Loop.ScrollBar`, which is pure. The drawing takes its thumb from it
  (`Loop.scrollbar_thumb/3` delegates), and a test checks the mouse finds the thumb where the
  frame drew it.
- **Grid mode is unaffected**, since the mouse goes to the minibuffer while grid mode is open
  (§6), so its ruler row never shifts a bar under the pointer.
- **Out of scope:** pointer shapes over a bar (OSC 22). The maintainer dropped them.

**A fix to step 3's handles.** The edits pane's `⠿` sat in the middle of the title's rule, and
the rule's length depends on the hint. A click on the title focuses the pane, which swaps
" Alt+P " for the longer " Enter opens · Esc back ", so the handle jumped about 8 columns left
from under the pointer. The maintainer reported it; the coordinator session found the cause. The
handle now sits at the pane's centre and moves only when a narrow pane's rule doesn't reach it,
staying between the name and the hint.

### Out of scope (deferred)

- Keeping the sizes the handles set across restarts.
- Middle-click paste, a right-click menu, triple-click, dragging by words after a double-click.
- Starting with the mouse off (a setting).

## Consequences

- The terminal's own click-and-drag selection needs Shift (Windows Terminal, most others) or
  `mouse`.
- Every tab carries `hold`; a frame keeps a tab's scroll while its cursor equals it.
- A `kill -9` leaves the terminal reporting the mouse: a shell then shows the reports as text
  until `reset`.


## Amendment — 2026-11-06: the mouse in a preview ([ADR-0043](0043-markdown-preview.md))

In a preview (§3, §7) a press focuses the pane and follows a relative link to a markdown file under
it, into the pane the preview came from (or the current file pane once that one is gone); it places
no caret, starts no selection or drag, and a double-click or Shift/Alt+press does no more. The wheel
and the vertical scroll bar move the preview's row scroll (the thumb held where it was pressed, as
here); there is no horizontal scroll and no hold. On the tab bar, a markdown file's tabs carry the
preview's glyph `◫` between the name and the `×` (drawn in the tab's colours, as its `×` is; not on
a preview's own tab; only while the preview can be offered); a click on it shows that tab, then toggles the preview, as a `×` shows its tab
before closing it.


## Amendment (2026-11-09, recorded 2026-11-10): the tab bar, the output pane's handle, a CRLF line's end

Item 18 of the roadmap ([ADR-0038](0038-split-panes-and-tabs.md)'s and
[ADR-0026](0026-terminal-input-model.md)'s 2026-11-09 amendments) changed what some mouse
events do:
- **The wheel over a tab bar scrolls the bar**, a tab a notch, either axis, leaving the shown tab
  (§3's "The wheel scrolls the pane under the pointer": over its tab bar, the bar, not the text).
- **A click on a tab bar's mark** (`‹N`, `N›`) scrolls it a tab that way.
- **The output pane's title row is the band's handle**, as the edits pane's is (§6): a press
  focuses the output pane and a drag resizes the band ([ADR-0042](0042-shell-commands.md)'s
  amendment).
- **A click past a CRLF line's end** lands before its `\r`, as End does (`Mouse.text_pos/5`).
- The mouse's width walks take the tab size, so a click on a tab lands on it
  ([ADR-0027](0027-grid-command-addressing.md)'s 2026-11-09 amendment).

## Amendment — 2026-12-11: a pane that gets shorter keeps its text (BUG-33)

The maintainer, coding in two panes side by side, found that showing the edits pane pushed one
pane's text up and left the other's. Each pane's view followed its cursor on every frame
(`scroll_for/4`, with a scroll-off margin of 3), so a pane whose cursor rode its bottom margin
was pushed by the edits pane's height and the others weren't; and §3's hold was kept only while
the pane kept its size, so a pane the wheel had scrolled jumped back to its cursor. Of three rules
offered (the text stays and a covered cursor moves into view; the text stays and a covered cursor
stays out of view until it moves; every pane moves together), the maintainer chose the second:

- **A pane that changes size keeps its scroll**, whatever made it change: the edits pane or the
  output band shown or dragged, a split, a divider dragged, the tree shown, the terminal resized.
  Its cursor stays where it is, out of view if the pane no longer shows it, and the pane follows
  it again when it moves, or when a key acts on the text (`source_key/2` drops the hold, as for
  the mouse).
- **§3's hold no longer needs the pane's size**: the scroll the wheel or a click left holds while
  the cursor stays where it was, through any resize. This reverses a review fix of §3 ("after a
  split or a resize, a click's scroll gives way and the cursor shows").
- **A split's new pane is a new view**: its copy of the tab holds nothing and was never drawn, so
  it opens on its cursor. The pane split keeps its text.
- Each tab records the cursor and the pane's size it was last drawn at (`drawn`,
  `Geex.Loop.Panes`). A frame that finds the size changed and the cursor where it was holds the
  scroll as the mouse does (`hold`), so the next frames keep it too.

## See

- `lib/geex/terminal_io.ex` (`set_mouse/1`, `copy/1`, `osc52/1`), `lib/geex/input/parser.ex`,
  `lib/geex/loop/mouse.ex`, `lib/geex/loop.ex` (`apply_mouse/2`, `press/4`, `drag_to/1`,
  `drag_scroll/1`, `wheel/4`, `draw_pane/6`), `lib/geex/loop/panes.ex` (`hold`).
- `lib/geex/loop/tab_bar.ex`, `lib/geex/loop/panes.ex` (`close_pane/2`), `lib/geex/loop.ex`
  (`region/3`, `tab_bar_press/4`, `close_pane/2`, `tree_press/3`, `edits_press/3`,
  `status_press/2`, `picker_mouse/2`, `pick/2`, `settle_lists/3`).
- `test/geex/loop/mouse_test.exs`, `test/geex/loop/mouse_click_test.exs`,
  `test/geex/input/parser_test.exs` ("mouse reports").
- §7: `lib/geex/loop/scroll_bar.ex`, `lib/geex/loop.ex` (`bar_or_text_press/4`,
  `scroll_bar_to/2`, `hold_scroll/5`, `draw_edits_pane/4`), `test/geex/loop/scroll_bar_test.exs`,
  `test/geex/loop/resize_test.exs` (the handle).
