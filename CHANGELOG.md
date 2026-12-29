# Changelog

What each release of geex changed, for someone using it. Newest first. Each entry names the
decision record (`doc/adr/`) or the bug (`doc/bugs-fixed.md`) behind it. Install or upgrade with
`geex self update`, or see [doc/install.md](doc/install.md).

## 0.12.2 — 2026-12-29

A file with unsaved changes can be closed and its changes dropped, Erlang's names have the colours of what they are, and
Ruby's `new`, `private` and the like are coloured as keywords. Update with `geex self update`: no grammar or theme to
install again (still `catalog-v6`).

### Changed

- **Ruby's methods that read as keywords are coloured as keywords**, the ones VS Code's Ruby colours so: `new`,
  `raise`, `fail`, `catch`, `throw`, `loop`, `include`, `extend`, `prepend`, `refine`, `using`, the `attr` family,
  `private`, `protected`, `public`, `module_function`, `private_class_method`, `public_class_method`, and `require` and
  `require_relative`. In `Hash.new`, `new` is the colour of `do` and `end`, not of a method. A `def` of one
  (`def initialize`) keeps a method's colour, and a local with such a name the one it had, `|attr|` a variable's. No
  package to reinstall (BUG-91, ADR-0023).

### Fixed

- **A file with unsaved changes can be closed without saving them.** `Alt+W` and the `×` of a tab or a pane now ask,
  "close a.rb and discard its unsaved changes? (y/n)", where they refused. After changes on disk were taken in, undone
  and followed by others, no undo or redo might lead back to what the disk has, and such a file could never be closed.
  The file on disk isn't touched. Opened again it is as the disk has it, and `Alt+Z` brings the discarded changes back,
  unless another geex has the file open (BUG-95, ADR-0034).
- **Erlang's functions, modules, records and fields are drawn as what they are**, in the theme's colours for them. They
  were all drawn as atoms, as were attributes such as `-author` and macros named by an atom; and floats, `maybe`, `=>`,
  `:=` and `?=` had no colour. A theme can have one colour for two of these: in the terminal's own colours a module is
  still cyan, as an atom is. If you have Erlang installed there is nothing to reinstall; if not, it is in the catalog:
  `Alt+Y`, or `geex install erlang` (BUG-93, ADR-0023).

## 0.12.1 — 2026-12-17

A regex is coloured as a regex in Ruby, JavaScript and TypeScript, and in Birds of Paradise an escape and `self` have
their own colours. Update with `geex self update`: no grammar or theme to install again (still `catalog-v6`).

### Fixed

- **A regex is coloured as a regex** in Ruby, JavaScript and TypeScript, in the colour each theme has for one:
  in Birds of Paradise the purple Zed gives a regex. They were in the theme's colour for a special string, Birds
  of Paradise's blue for a symbol, and JavaScript's and TypeScript's slashes were drawn as division. No package to
  reinstall (BUG-90, ADR-0023).
- **In Birds of Paradise, an escape such as `\n` has its own colour**, in Ruby, Python, Go, Rust and JSON strings
  and in a Ruby regex, where it was the string's or the regex's. And `self`, `this` and `super` take the theme's
  colour for them, as in Zed, not a plain variable's; so do JavaScript's `console`, `window`, `document`, `module`
  and `arguments`, which its grammar's query names the same way. In geex's own theme, the terminal's colours, an
  escape is cyan, not the string's green (BUG-90).

## 0.12.0 — 2026-12-16

Ruby is in the catalog, and a name defined in the file is coloured as its definition: in Ruby a local is
a variable, not a method call. Update, then install Ruby, or install JavaScript, TypeScript and TSX again, from
`Alt+Y` or with `geex install`, to get the new packages (`catalog-v6`).

### Added

- **Ruby, in the catalog** (`catalog-v6`): `.rb`, `Gemfile`, `Rakefile` and the rest, and Ruby code blocks in
  Markdown fenced as `rb` too.
- **A name defined in the file is coloured as its definition.** Ruby's locals were all drawn as method calls;
  now a local is a variable, a parameter's uses look like the parameter, and a bare name defined nowhere is still
  a method. In JavaScript and TypeScript a local named `console`, `window` or `require` is no longer drawn as the
  builtin. geex adds what the grammars' own rules leave out: a call's method name is never a local, and Ruby's
  `rescue => e`, `for x in`, pattern matches and `def self.m`, and JavaScript's `x =>`, `catch (e)`, `for (const x
  of …)` and imports, all count. A file over 2 MB is coloured as before. It needs the grammars from `catalog-v6`;
  those installed from an older catalog colour as they did (ADR-0061).

### Fixed

- **Three places where TypeScript's background was wrong because the grammar misreads valid code.** A
  JavaScript variable named `as` (`let as = 1, b = 2`) and a method named `abstract` no longer get the
  background, and `export import X = require("x");` gets it whole. `public abstract override w?: number;`
  is still misread: what gets the background depends on what follows it (ADR-0056).
- **A theme you only move onto no longer says "✓ in use".** In `Alt+Y`'s Themes it says "previewing", and the mark
  stays on the theme you chose until Enter chooses another (ADR-0040).
- **`geex self update --force` installs the version you have again.** The message offered `--force`, and the command
  refused it (ADR-0041).

## 0.11.0 — 2026-12-14

A folder you were sent can no longer have geex run a program, so update if you open folders from others. The
file tree shows what git says, and in every theme what is around your files has a shade of its own.

### Security

- **Opening a file no longer runs what its repository says to.** A folder you were sent, with a `.git` made
  for it, could have geex run a program as soon as you opened a file there: git starts one its configuration
  names, and geex asks git which files there are. It now asks in a way that starts nothing (BUG-69, ADR-0060).
  The captAInHook script, which looks at a repository before an agent's shell command runs, had this rule
  already, but a repository made for it could get past it (BUG-70, ADR-0032). **Update geex if you open
  folders from others.**
- **Nor does such a repository choose the folder you are in.** One that named another for its files, your home
  say, had the tree show that one, and the commands you type (`!`) ran there (BUG-78, ADR-0060). Nor can it put
  files from outside the folder in the tree (BUG-84).

### Added

- **The tree shows what git says.** A file that changed since the last commit is yellow, a new one is green,
  and a folder is the colour of what is inside it. The tree keeps up by itself with what you save, what an
  agent writes and what git does, and geex says so if git can't be asked. A file open in a tab, whose name used
  to be light blue, has a dot before it instead. The yellow and the green are your theme's own, the ones it draws
  code in. It needs git 2.31 or newer (ADR-0060).

### Changed

- **What is around your files is a little darker than they are,** in every theme: the tree, and what opens at
  the bottom, which is the edits pane, a command's output, the pickers and the line you type in. Next to black
  it is a little lighter, since nothing darker shows there. The row you are on is plainer in the light themes,
  One Dark and Tokyo Night, where it was close to the background (ADR-0023).
- **Birds of Paradise looks more like it does in Zed.** The row you are on in the tree, the edits pane and
  the pickers is a light brown that stands out, where it was a brown close to the background's, and a Markdown
  file's links have colours. Get it with `geex install birds-of-paradise` (ADR-0023).
- **The cursor has the theme's colour,** and the terminal's own back when geex is done (ADR-0023).

### Fixed

- **A change from outside is seen after a checkout and back, too.** When a folder went and came back, by a
  branch that doesn't have it, a stash and its pop, or `rm -r` and `mkdir`, geex no longer heard of it: a file
  open there didn't say "behind disk", and the tree could miss what was new in it. After many checkouts in a
  row, or when the project's own folder was away for a moment, the tree followed nothing any more (BUG-75,
  BUG-76, BUG-81, BUG-82, ADR-0034).
- **The tree follows what git lists.** A folder added to a `.gitignore` in place, a file taken out of git with
  `git rm --cached` or an ignored one added with `git add -f` now shows, or goes, by itself (BUG-83).
- **geex goes on when the folder you started it in is deleted.** A checkout of a branch that doesn't have it was
  enough: from then on geex couldn't save, run a command or read the tree, even when the folder was back
  (BUG-80, ADR-0035).
- **A file with a line break in its name** no longer stops geex from following the folder it is in (BUG-77).
- **The tree is there during a merge conflict.** While a file in the project's top folder had one, the tree was
  empty, or followed nothing any more; and `Alt+F` offered such a file three times (BUG-73).
- **Project search works when git is set to go into submodules** (`submodule.recurse`). It failed for every
  query (BUG-72).
- **On a Mac, a file deleted or renamed outside geex leaves the tree.** It stayed until the tree was read
  again (BUG-71).
- **A release carries the licences of what is in it.** geex's own, and those of Erlang/OTP, Elixir,
  OpenSSL, the packages and the Rust crates it is made of, each with its version: `LICENSE`, `NOTICE` and
  `licenses/` in each version's folder. No release had any (BUG-68, ADR-0041).

## 0.10.0 — 2026-12-12

A key, a frame and an undo take about as long in a big file as in a small one, a language inside another
has its colours, and geex starts, and says what is wrong, where a slow, unreadable or oddly named file used
to stop it.

### Added

- **A language inside another is highlighted.** In a Markdown file, each fenced block in the language it
  names, the emphasis, links and inline code, HTML, and YAML or TOML front matter; in HTML, scripts and
  styles; in Elixir, `~H` templates, and the Elixir inside them. The preview's code blocks show them too.
  Each language needs its own grammar installed, and `markdown_inline` is the one for emphasis, links and
  inline code: `geex install markdown markdown_inline` (ADR-0059).

### Changed

- **What you type gets its colours sooner.** geex read the whole file again after each change, and now
  reads what changed. A typed character has its own colour after 43 ms where it took 130 in a 242 KB
  Elixir file, after 4 where it took 60 in a 505 KB TypeScript one, and after 6 where it took 250 in a 645
  KB Markdown one. A file's first colours come in about half the time, Markdown's in a little less than
  before (ADR-0059).
- **Markdown's headings, emphasis and links have colours in the terminal's own theme,** and its headings
  and emphasis in Birds of Paradise. A theme ported from Zed names them otherwise than Markdown's grammar
  does, and geex now tries those names. Headings in the preview follow: in Birds of Paradise they are the
  theme's orange, where they were its light blue (ADR-0059).

### Fixed

- **A last session that can't be opened isn't lost.** When all of its files were in a folder you may not
  enter just then, `geex` started empty without a word and forgot them. It now names them, and the session
  comes back once they can be read (BUG-66, ADR-0046).
- **`geex *` opens the files and leaves the folders to the tree.** Each folder had an empty tab, and with a
  thousand files beside it geex ended with a crash dump (BUG-67).
- **A save that fails says why.** `Ctrl-O` on a file you may not write, or on a full disk, left the `[+]` on
  the tab and said nothing. The status line now has the reason: "not saved: permission denied" (BUG-65).
- **`mix geex.ledger` reads every ledger.** `list` and `compact` ended with an error when one of them held a
  change taken back with `Alt+R` (BUG-64).
- **Any name a file can have is fine.** On Linux a name needn't be UTF-8, and `geex` ended with a crash on
  one that wasn't; one opened from the tree lost its tab at the first key typed. With one such file in a
  project `Alt+F` showed the same files whatever you typed, and with such a folder the tree didn't follow
  the project; outside a git project neither of them listed such a name. In the C locale, as in a container
  or over SSH, a name with an accent opened an empty file, and in a folder named so the tree was empty.
  Only to start inside a folder whose name isn't UTF-8 is still not possible, and geex says so where it
  ended with a crash dump (BUG-63).
- **A file changed while geex was starting is marked as changed.** With a slow file among those it
  opened, one that an agent or a script wrote meanwhile went on showing its old text, with nothing in the
  edits pane (BUG-62, ADR-0034).
- **An agent's change keeps its credit when geex is stopped early.** Quit while it was still opening a
  file with a very long history, and the agent's change to that file was an outside one from then on
  (BUG-61, ADR-0033).
- **A deeply nested file doesn't end geex.** One thousands of levels deep, as only generated code could
  be, closed it with a "Segmentation fault": an Erlang file when opened, a Markdown one when previewed.
  And a long Markdown paragraph with thousands of unclosed `*` or `_`, such as 128 KB of pasted Python
  signatures, took the preview 23 s and 5.8 GB of memory, and now takes under a second (BUG-60, ADR-0059).
- **A file with a byte that isn't UTF-8 has colours.** One accent in a Latin-1 file was enough to leave
  all of it plain, and `geex highlight` crashed on it (BUG-59).
- **A file geex can't open doesn't take the keyboard with it.** `geex FILE`, where you may not read the
  file, left a screen on which no key worked, `Ctrl-X` included. It now opens an empty buffer and says
  "couldn't open FILE: permission denied", with every key working. Named beside other files, it is
  said the same way and the others open. A file in a folder you may not enter is refused too, where it
  looked like a new, empty one (BUG-56).
- **Started in a folder that was deleted, geex says so.** It ended with the VM's own error and a crash
  dump. It now tells you to `cd` to another folder, or to the same one if it was made again (BUG-58).
- **The tree keeps following a project with a folder you can't read.** A database's data folder, owned by
  another user, was enough for files made outside geex to stop showing in the tree until `Alt+F` or
  `Alt+T` (BUG-57, ADR-0034).
- **One slow file doesn't cost you the others.** When a file took over five seconds to open, for a
  history of 100,000 edits or a slow disk, the rest of the last session, or of the files you named,
  didn't open, and the screen stayed empty meanwhile. They now all open, in order, and until then geex
  says which file it is opening and takes the keys that need no text, `Ctrl-X` among them (BUG-55,
  ADR-0035).
- **One accent in a very long line doesn't slow every key.** In a 2 MB line of minified code with a
  single © or accented letter, each key after it took 0.25 to 0.4 s, and now takes 0.02, as in a line
  without one. `Alt+\` there no longer reads 800 KB back for a bracket beside it, and `Alt+O`, `Alt+U`
  and `Alt+8` in a word of thousands of characters no longer read the whole line (BUG-53, ADR-0035).
- **Replacing thousands of matches on one line takes a moment.** `replace` in a minified file worked
  for a minute and a half before it asked, for 57,000 matches on a line of 2 MB, and now takes half a
  second (BUG-54).
- **A big rewrite from outside is taken in at once.** When a formatter, a script or an agent had
  changed thousands of lines of a file you have open, `Alt+D`, a save, or opening the file again held
  the editor for seconds: 6.3 for 2,000 lines changed of 4,000, and now 0.1. `revert-call` of such a
  change said it couldn't find it, and now takes it back as quickly (BUG-51, BUG-52, ADR-0035).
- **A quote typed on a very long line doesn't stall.** To know whether to close a quote for you, geex
  reads the line before it. Near the end of a 2 MB line of minified JSON that took 0.2 s for each
  quote typed, or 0.5 s with accented letters in the line, and now takes 17 ms, or 52 (BUG-50).
- **A file opens again in the moment after it was closed.** geex took the process that had just ended
  for the file's own, so nothing opened until the next try; and a highlighter ending in such a
  moment took the key loop down with it (BUG-49).
- **A file opens whatever has happened to its history.** geex keeps each file's history on disk. A
  line of it damaged in a way that left it valid JSON kept the file from opening, with no word why,
  or took the editor down as it drew the file. The history is now kept up to that line and the
  damaged one set aside, as with any other damage (BUG-47, ADR-0033).
- **geex ends when its editor can't go on, and says so.** If something made the editor fail each
  time it restarted, the screen went blank and geex stayed there until Ctrl-C. It now gives the
  terminal back, names its log, and exits with status 1. What you typed in a file without saving is
  there when you open the file again (BUG-48, ADR-0036).
- **An agent's edit on a line before the first is refused.** Through the MCP server (`mix
  geex.serve`), a `replace` from line -1 left the text in the file twice, and an `insert` there
  changed the last line. Both now answer `row_out_of_range`, as for a line past the end (BUG-46).
- **Holding a key down in a big highlighted file keeps up.** Each frame waited for the highlighter,
  which went through every coloured word of the file again for each character once you had typed 32
  since it last caught up. In a 900 KB Elixir file a held key's frame took 36 ms and now takes 3,
  as in a small file; in a 3 MB one, 147 and now 5, and single characters that took up to half a
  second now take at most 30 ms. Its memory goes with it: 290 MB for that first file, now 6. And
  what you type while a file is being highlighted for the first time no longer leaves its colours
  out of line (BUG-45, ADR-0035).
- **`Alt+R` on a change a compacted ledger no longer holds says so.** After `mix geex.ledger
  compact`, taking back an older change answered that it already read as it did before, which it
  didn't (BUG-44).
- **A long line typed in `Alt+M` stays in view.** Past the right edge of the bottom row, what you
  typed didn't show and the cursor stayed in the last column. The row now scrolls with the cursor,
  in every prompt, and a question too long for the terminal ends on how to answer it (BUG-43).
- **A file name in Chinese, Japanese or Korean, or with emoji, stays in its pane.** A long one
  ran out of the file tree and over the start of the editor's lines beside it, and in the finder
  and the edits pane it pushed what follows it out of line. Names are now cut and lined up by the
  columns they take on screen (BUG-42).
- **Typing in a big highlighted file costs what the screen shows.** Each typed character used to
  move every coloured span in the file and sort them all again before its frame could draw: on a
  900 KB file a typed character's frame took twice a repaint's time. Now only the spans on screen
  move, and once highlighting has caught up a typed character's frame takes about what a repaint
  does. Colours also catch up while you keep typing: a comment typed while highlighting runs is
  coloured as soon as a pass over it ends, where before it waited for the typing to pause (BUG-35,
  ADR-0035).
- **A big file draws as fast as a small one.** Each frame read the whole file: it measured every
  line again to size the horizontal scroll bar, and went through every line to find the rows on
  screen. Now a frame reads those rows, and a change measures the few dozen lines around it. On a
  900 KB file a repaint goes from 19 ms to 4 and a notch of the wheel from 28 to 4; on 900 KB of
  Chinese, whose lines took longer to measure, from 50 to 7 and from 71 to 7 (BUG-40, ADR-0035,
  ADR-0058).
- **A key in a big file takes about what it takes in a small one.** Each key read the whole file,
  most several times, to find the line it was about. Now it reads that line. In a 2.7 MB file,
  moving down goes from 17 ms to 3, Enter from 19 to 5 and `Alt+M` `line 500` from 33 to 4
  (ADR-0058).
- **Keys and frames on a big file copy less.** Each frame, and each key before it acted, copied
  the whole open file between geex's processes: every line, who wrote each one and the undo
  history, three times over for a typed character. Now they take the text and who wrote the rows
  on screen. On a 900 KB file a repaint went from 35 ms to 23 and a typed character from about
  60 ms to 40 (BUG-38, ADR-0035).
- **An edit on a big file costs about what it does on a small one.** Each edit walked every line
  of the file several times: to find its line, to rebuild the list, to check whether the file still
  matched the saved one and to work out who wrote what. The text is now kept in pieces of a few
  dozen lines, and an edit changes the one it is in: a few milliseconds saved a key on a 900 KB
  file (BUG-39, ADR-0058).
- **Undo is quick however much you have typed.** geex rebuilt the file from every edit it had
  recorded, in this session and earlier ones, to take back the last, and took no key meanwhile:
  after 5,000 edits an `Alt+Z` took over a second on a 320 KB file and over 4 on a 900 KB one. It
  now takes about 2 milliseconds there, after 5,000 edits or 20,000 (BUG-41, ADR-0058).
- **A file you have edited a lot opens quickly again.** geex replays a file's recorded edits as it
  opens it, and the bigger the file, the longer each one took: with 5,000 of them a 320 KB file
  took 1.4 seconds to open and a 900 KB one 4. Both now take about 0.1 (ADR-0058). A file that took
  more than five seconds ended geex as it started, with a crash of its VM; geex now starts, and
  shows the file when it is ready (BUG-48).
- **The listener's HTTP libraries are updated past their security advisories.** geex listens on
  127.0.0.1 for the captAInHook payload's attestations, and the versions it shipped had
  published advisories: a program on your machine could make geex spend a great deal of memory
  or CPU through them. Bandit, HPAX, Plug and Plug.Crypto are now past them (BUG-37).
- **A file pane that gets shorter keeps its text where it was.** Showing the edits pane used to
  push up the pane whose cursor sat near its bottom and leave the others, and a pane scrolled
  with the mouse wheel jumped back to its cursor. Now showing the edits pane, splitting, dragging
  a divider or resizing the terminal moves no pane's text: a cursor left out of view stays where
  it is, and the pane comes back to it on the next key that moves it or edits. A split's new pane
  opens on its cursor (BUG-33, ADR-0039).
- **A file watch that can't start is noticed.** A watch on a folder removed just as geex
  started watching it, or a watch past the system's limit on file watches, ended at once without
  a word. New files then didn't show in the tree until `Alt+T`, and a change made outside geex to
  an open file went unseen for the rest of the session. Now the tree tries its watch again (twice,
  then says so in the log), an open file's folder is watched again the next time a file there is
  opened, and the log says when a watch ends (BUG-34, ADR-0034).
- **The file watcher's messages no longer scramble the screen.** Opening a file in a folder that
  doesn't exist printed `inotifywait`'s "No files specified to watch!" and "Couldn't watch …"
  over the editor, and the bottom of the screen stayed garbled. geex no longer watches a folder
  that isn't there, and anything a watch has to say goes to geex's log (BUG-30, ADR-0034).
- **Stopping a `!` right after starting it ends it gently.** A Ctrl-G or `stop` that came before
  the command's shell had set up its process group was lost, and two seconds later the command
  was killed outright (exit 137) instead of stopped (143), with no chance to clean up. The stop now
  waits for the group, and a command that ignores it is killed two seconds after it arrived
  (BUG-27, ADR-0042).
- **`Alt+Y` marks what it cuts.** On a terminal too narrow for a line, a description stopped
  mid-word at the edge and read as complete: four in General and most of the Commands tab at 100
  columns. A line that doesn't fit now ends in "…", the help line at the bottom too (BUG-29,
  ADR-0040).
- **`Alt+Shift+R`'s description** said it takes back the whole tool call. It takes back the whole
  change that wrote the line: one tool call, or every call a single `Alt+D` took in together. The
  key help and the palette now say so (ADR-0033 §7, ADR-0034).

## 0.9.0 — 2026-12-08

### Added

- **TypeScript stands out from JavaScript.** In a `.ts`, `.mts`, `.cts` or `.tsx` file, what you
  would delete to turn it into JavaScript (type annotations, generics, interfaces, type aliases,
  enums, `declare`, namespaces, overloads, `public`/`private`/`readonly`, `as`, `satisfies`, the
  non-null `!`, type-only imports and exports) is drawn on a background of its own, under the
  syntax colours. A theme sets the colour as `"palette": {"typescript": "#…"}`; one that doesn't
  gets TypeScript's blue mixed into its background (`#363642` in Birds of Paradise), and the
  built-in terminal theme draws it only when the terminal tells geex its background (OSC 11).
  "TypeScript" in `Alt+Y`'s General tab turns it off (ADR-0056).

### Changed

- **Themes:** Birds of Paradise's selection is purple (`#603F7C`), easier to see than the faint
  orange it replaces, and its search matches follow. Kanagawa and Tokyo Night draw TypeScript in
  colours of their own (an aqua and a cyan), since the default blue looked like their selection.
  These come with the catalog this release names; update an installed theme from `Alt+Y`'s
  Themes tab (ADR-0056).

## 0.8.0 — 2026-11-23

### Added

- **Clickable output.** In the output pane, a `path:line` or `path:line:col` that names a file
  is underlined as a link: a click opens the file there, and `Alt+N` steps through the links,
  wrapping. The files are checked in the background as the output arrives, so drawing and
  stepping through the links never waits on a slow disk; opening one looks only at its file
  (ADR-0042's 2026-11-23 amendment).
- **Enter opens tsc's errors.** Enter (or a click) on `src/a.ts(3,5): error TS2322: …`, the form
  `tsc` prints without a terminal, opens the file at line 3, column 5 (ADR-0042's 2026-11-13
  amendment).
- **Replace.** `replace TEXT` replaces the file search's matches in this file, and `replace-all
  TEXT` the project search's matches in every file it listed, each after a y/n and as one undo
  step per file; `save-all` writes every file with unsaved changes (ADR-0053's amendment).
- **Each agent in its own colour.** Each agent session's edits get a colour of their own in the
  gutter and the edits pane (ADR-0032's amendment).
- **An agent's shell commands credited.** With the captAInHook payload registered on
  `pre-tool-use` too, a file an agent's Bash command changed is credited "changed while" that
  command ran, never "by" it; and every revert shows what it will take back before it does
  (ADR-0032's and ADR-0033's 2026-11-18 amendments).
- **Symlinks and dot folders in the file tree.** A symlinked folder is listed one level at a time
  as you open it, and folders such as `.github` show outside a git repository too (BUG-24, BUG-25,
  ADR-0034's amendment).
- **Saving off the key loop.** A save writes in the background: you can keep typing, and what you
  type during the save stays unsaved. Quitting waits for a save under way (ADR-0035's
  amendments).
- **Quitting with unsaved edits.** The first quit names the unsaved files, and a second leaves
  (ADR-0035's 2026-11-15 amendment).
- **Home and End** go to the top and the bottom of the file; the motion keys and Delete work in
  the command line (ADR-0049's amendment).

### Fixed

- One file that hung (a stalled network disk, a FIFO in a file's place) could stall every file
  call in geex and leave no key working; geex no longer goes through OTP's file server for your
  files, and never opens a FIFO (BUG-22).
- Stopping geex on a disk that hung could take 22 s, or forever; it now ends within 10 s
  (BUG-21).
- Closing the terminal ended geex at once and could cut a save's write; a save now finishes
  (BUG-20).
- A rename into a directory that isn't there reported success and left the file where it was
  (BUG-19).
- A first save that trimmed every line's trailing whitespace stalled for seconds (BUG-18).
- The markdown preview couldn't render a file holding a byte that isn't UTF-8 (BUG-16).
- `search-project` crashed through a link to a name past Latin-1 (BUG-23).
- One `Alt+N` over a project search's results could look at the disk once per result line,
  holding the keys on a slow disk (BUG-26).

### Known

- Stopping a `!` command on a busy machine can end it with KILL rather than TERM (BUG-27), and
  keys typed while the screen is stalled can arrive together, so Esc then a letter reads as
  Alt+letter (BUG-28). Both are open.

## 0.7.0 — 2026-11-13

- **Search.** `Alt+Q` searches the file, selecting the match as you type; `Alt+Shift+Q` searches
  the project into the output pane (`search-all` searches everything, a setting choosing which
  one `Alt+Shift+Q` runs); `Alt+N` goes to the next match or opens the next result (ADR-0053).
- Command names of more than one word are hyphenated, with an argument after a space
  (`search-all needle`, `select-all`) (ADR-0047's amendment).
- `!!` after a restart runs the last `!` command kept in the history (ADR-0042's amendment).
- Fixed: a long line holding an emoji or © before an invalid byte froze every key on it (BUG-17).

## 0.6.0 — 2026-11-12

- **Keys you can move:** every key runs a named command, listed in the Keys tab of `Alt+Y`
  (ADR-0047). **The default keys changed** to an IJKL motion cluster (ADR-0049); the palette ranks
  name matches first (ADR-0048).
- Tab indents a selection and Shift+Tab un-indents (ADR-0050); the panes on `Alt+<` and `Alt+>`
  (ADR-0051); editing keys: duplicate, select a character, word or line, the matching bracket,
  comments, moving lines and text (ADR-0052).
- Undo and redo by what one action did (ADR-0031's amendment); trailing whitespace trimmed on
  save, on by default (ADR-0054).
- Fixed: long lines cost the whole line on every key and frame (BUG-12, BUG-13); an invalid byte
  on screen, or undoing an agent's MCP edit, could crash (BUG-14, BUG-15).

## 0.5.0 — 2026-11-09

- **Editor comfort:** typing over a selection, `[+]` that follows the text, a resizable output
  pane, an optional final newline on save, a scrolling tab bar, `Alt+Y`'s Commands tab, resizing
  panes from the keyboard, and the last session brought back.
- **Typing assists:** brackets and quotes closed as you type them, Enter keeping the indent, an
  "Indent with" setting, bracketed paste (ADR-0045).
- Fixed: a tab drew zero columns wide (BUG-10); input went deaf after a byte that isn't UTF-8
  (BUG-11); an attestation missed undone edits, or a compacted ledger's blame (BUG-8, BUG-9).

## 0.4.0 — 2026-11-06

- **Markdown preview:** a read-only rendered preview of a markdown file beside it, redrawn when
  the file changes (ADR-0043). It needs the `markdown_inline` grammar from the catalog.
- From 0.4.0 the Apple silicon build may need macOS 15 (ADR-0041's amendment).
- Fixed: stale text after a terminal resize (BUG-7).

## 0.3.0 — 2026-10-19

The first geex you can install: a tarball per platform with its own Erlang, installed by
`curl … | sh` (Linux x64 and arm64 with glibc 2.35+, macOS on Apple silicon), no Erlang needed
(ADR-0041). geex ships with no grammar and no theme; `geex install` and `Alt+Y` add them from the
catalog (ADR-0040).

- 0.3.1: a build for Intel Macs.
- 0.3.2: `geex self update`, `rollback`, `prune` and `uninstall`.
- 0.3.3: install.sh points Windows users at WSL; stale attestation files are removed.
- 0.3.4: files created, deleted and renamed from the editor and the file tree (ADR-0019's
  amendment); `open PATH` from the project root; shell commands from the command line: `!`, `!!`,
  `|`, with a history (ADR-0042).
- 0.3.5: each release carries the captAInHook payload, linked at
  `~/.local/share/geex/integrations/geex-attest.sh` (ADR-0041's amendment).
- 0.3.6: a `!` command flooding output no longer swamps geex (ADR-0042's amendment).

## 0.2.0 and 0.1.0 — 2026-10-18

No geex was published at these versions: the v0.2.0 and v0.1.0 tags hold the first catalogs of
grammars and themes (v0.2.0 added fourteen themes), and geex was built from source. Catalog
releases are tagged `catalog-v<N>` since (ADR-0040, ADR-0041).
