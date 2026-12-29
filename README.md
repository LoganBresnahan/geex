<p align="center">
  <img src="doc/images/geex.jpg" alt="geex, a TUI text editor in Elixir" width="400">
</p>

# geex

**A terminal text editor that keeps one undo history for you and your AI agents.**

Everything that changes a file you have open goes through one path into one undo history: your
typing, an agent's edit, any other write to disk. Each change records who made it. You can undo an
agent's change without losing your own later edits, and the history survives quitting and crashes.

The agent is yours to choose: geex owns the world (the files, the history, who did what), not the
brain. Claude Code, or any other agent, edits files with its own tools, and geex notices when a
file you have open changes. With [captAInHook](#captainhook-who-wrote-that), geex can also say
which agent made the change: the session, the turn and the tool call (Claude Code, for now).

geex is written in Elixir and runs on the BEAM. It is early, it lives in your terminal, and it runs
on Linux, macOS, and Windows through WSL.

## Install

```sh
curl -fsSL https://github.com/LoganBresnahan/geex/releases/latest/download/install.sh | sh
```

Releases are built for Linux (x64 and arm64, glibc 2.35 or newer) and macOS (Apple silicon and
Intel). Each one carries its own Erlang, so you don't need Erlang or Elixir installed. The script
checks the download's sha256, needs no sudo, and links `~/.local/bin/geex`.
[doc/install.md](doc/install.md) has the details: where files go, a particular version, rolling
back and uninstalling.

- **On Linux**, install `inotify-tools` too (`sudo apt install inotify-tools`, or your
  distribution's package). geex watches your open files through `inotifywait`. Without it, geex
  doesn't see a change on disk as it happens (no *behind disk* mark), though `Alt+D` or reopening
  the file still takes the change in.
- **On macOS**, set your terminal's Option key to act as Meta (Alt), since nearly every geex key is
  an Alt chord. Ghostty and Terminal.app also send Option+← and Option+→ as `Alt+B` and `Alt+F`
  (the palette and the finder) until you unbind them there.

geex ships with no grammars and no themes, so install the ones you use:

```sh
geex install elixir typescript json   # highlighting for these languages
geex install --list                   # everything in the catalog
```

Then choose a theme in `Alt+Y`'s Themes tab (see [Languages and themes](#languages-and-themes)).

An installed geex updates itself with `geex self update`. `geex self rollback` goes back to the
version before, and `geex self prune` and `geex self uninstall` clean up.

## First steps

```sh
geex                  # the project you're in: its file tree, and your last session there
geex DIR              # DIR's project, the same way
geex a.txt sub/b.ex   # open these files, showing the first
geex highlight FILE   # print FILE highlighted, without opening the editor
geex --help           # the command-line usage
```

The project is the git work tree holding what you open (the current directory, for a bare `geex`),
or that directory itself outside git. Paths, shell commands and searches start from its root. In the
file tree, a name is yellow when git says the file has changed and green when it's new, a folder is
the colour of what's inside it, and a dot marks the files you have open. (The colours need git 2.31 or
newer.)

Five keys to know first: `Ctrl-O` saves, `Ctrl-X` quits, `Alt+Z` undoes, `Alt+F` opens a file by
name, and `Alt+Y` opens the settings. Most other keys are `Alt` plus a letter, and the cursor moves
with the arrows or `Alt+I` `J` `K` `L`. The mouse works too: click to place the cursor, drag to
select, scroll with the wheel.

With unsaved edits, the first quit names the files and a second one leaves. A file's unsaved edits
are kept for next time, and the warning names any that aren't (a scratch buffer, or a file another
geex has open). Every save trims
trailing spaces and tabs (not in Markdown, diffs or patches); "Trim whitespace" in `Alt+Y`'s
General tab turns that off.

Closing a file with unsaved edits (`Alt+W`, or a tab's or pane's `×`) asks first, and a yes discards
them. The file on disk isn't touched, and opening it again shows what the disk has. If you said yes by
mistake, `Alt+Z` there brings the edits back (twice, if the file had changed on disk meanwhile), unless
another geex has the file open.

Quitting, or geex crashing, doesn't lose a file's history. Reopen the file and its undo history,
who wrote each line and your unsaved edits are back. If the file changed while geex was closed,
that change comes in as one more change, credited to an agent only when captAInHook's saved reports
explain it exactly.

## Agents and captAInHook

Agents edit files the way they always do, with their own tools. geex watches the files you have
open:

- **Your text stays put.** When a file you have open changes on disk, geex marks it *behind disk*
  and leaves your text as it is.
- **`Alt+D` takes the change in.** A click on the mark, or a save, does it too. The change lands as
  hunks in the file's undo history, merged with your unsaved edits. Where the two overlap, git's
  merge leaves conflict markers (without git, the disk's version wins and `Alt+Z` brings yours
  back).
- **`Alt+R` takes back** the change under the cursor, one hunk at a time. It marks the lines and
  asks first, and it refuses if you've edited those lines since.
- **`Alt+E` shows the edits pane:** which file changed, who changed it, and when.

On its own, geex records these changes as made outside geex. captAInHook tells it who made them.

### captAInHook: who wrote that?

[**captAInHook**](https://github.com/LoganBresnahan/captAInHook) is a lifecycle-hooks framework
for AI agents. It runs your code at fixed points in an agent's loop, such as before and after each
tool call, every time, whether or not the model would have asked for it. geex ships a small
payload for it, `geex-attest.sh`. With the payload registered:

- a change made by Claude Code's Write, Edit or NotebookEdit tool is credited to the session, the
  turn and the tool call that made it (calls taken in by one `Alt+D` are credited together, under
  the last);
- each agent session is drawn in a colour from the theme, in the gutter and the edits pane, and
  the status line names who last wrote the line under the cursor;
- `Alt+Shift+R` takes back the whole change the line came from (one tool call, or all the calls
  taken in with it), asking first;
- a file in a git work tree that changed while an agent's shell command ran is credited "changed
  while" that command ran;
- the edits pane also lists an agent's writes to files you don't have open.

geex never guesses who wrote something. The payload sends the file's hash before and after each
write, and geex credits a change in a file's history only when both hashes match what it recorded.
Anything else stays marked as made outside geex. A shell command's change says "while", never
"by": a hash proves when a file changed, not which command changed it.

To set it up:

1. Install [captAInHook](https://github.com/LoganBresnahan/captAInHook), 0.1.3 or newer (an older
   one needs the full path in `command` below).
2. Install geex. Each release carries the payload and links it at
   `~/.local/share/geex/integrations/geex-attest.sh`.
3. Add this entry to the `handlers` list in `~/.captainHook/handlers.json`. captAInHook picks the
   change up as you save, and nothing but you edits that file.

```json
{
  "name": "geex-attest",
  "command": "~/.local/share/geex/integrations/geex-attest.sh",
  "events": ["pre-tool-use", "post-tool-use"],
  "mode": "oneshot",
  "failMode": "open",
  "budgetMs": 1500,
  "passEnv": ["XDG_RUNTIME_DIR"]
}
```

The payload needs `jq`, `curl` and `sha256sum` (`shasum` on macOS), plus git 2.31 or newer for
shell commands. If you set `XDG_STATE_HOME`, add it to `passEnv`. The payload fails open: a bug in
it costs a credit, never a tool call.
[integrations/captainhook/README.md](integrations/captainhook/README.md) says what it sends, and
what is and isn't credited.

## Keys

The motion keys sit under the right hand (`Alt+I` `J` `K` `L`), and many commands take their own
letter (`Alt+F` find, `Alt+T` tree, `Alt+S` select). Every key runs a named command, so you can
also type any of them in the command line (`Alt+M`) or pick them from the palette (`Alt+B`).
`Alt+Y`'s Keys tab lists every key.

**Move**

| Key | Does |
|---|---|
| arrows, or `Alt+I` `Alt+J` `Alt+K` `Alt+L` | up, left, down, right |
| `Alt+U` / `Alt+O` | a word back / forward |
| `Alt+H` / `Alt+;` | the line's start / end |
| `Home` / `End` | the top / bottom of the file |
| `Alt+\` | the matching bracket |

**Select and edit**

| Key | Does |
|---|---|
| `Alt+S` | start a selection; moving extends it |
| `Alt+A` | select the whole file |
| `Alt+7` / `Alt+8` / `Alt+9` | select a character / word / line; press again to take in the next |
| `Alt+C` / `Alt+X` / `Alt+V` | copy / cut / paste |
| `Alt+Z` / `Alt+Shift+Z` | undo / redo |
| `Tab` / `Shift+Tab` | indent / un-indent (with a selection, its lines) |
| `Alt+2` | duplicate the line or the selected lines |
| `Alt+/` | comment the lines out, or back in |
| `Alt+Shift+I` / `Alt+Shift+K` | move the lines up / down |
| `Ctrl-O` | save |

Copy and cut also put the text on the system clipboard, where your terminal allows it. `Alt+V`
pastes geex's own clipboard, and your terminal's paste key pastes the system's. In a terminal with
bracketed paste, a paste goes in as it is, in one edit.

Brackets and quotes close as you type them, and Enter keeps the indent ("Close pairs" and
"Auto-indent" in `Alt+Y`'s General tab turn them off).

**Files and panes**

| Key | Does |
|---|---|
| `Alt+F` | find a file by name and open it |
| `Alt+T` | show or hide the file tree (in it, `a` adds, `d` deletes, `r` renames) |
| `Alt+E` | show or hide the edits pane |
| `Alt+<` / `Alt+>` | the previous / next pane |
| `Alt+-` / `Alt+=` | split the pane top and bottom / side by side |
| `Alt+,` / `Alt+.` | the previous / next tab |
| `Alt+W` | close the tab |
| `Alt+P` | show or hide a markdown file's preview, beside it |
| `Alt` + an arrow | resize the pane |

**Search**

| Key | Does |
|---|---|
| `Alt+Q` | search the file; the first match is selected as you type |
| `Alt+Shift+Q` | search the project; the results show in the output pane |
| `Alt+N` | the next match, or the next result |

**Agents**

| Key | Does |
|---|---|
| `Alt+D` | take in the file's change on disk |
| `Alt+R` | take back the change under the cursor |
| `Alt+Shift+R` | take back the whole change that wrote this line |

**Everything else**

| Key | Does |
|---|---|
| `Alt+M` | the command line |
| `Alt+B` | the command palette |
| `Alt+G` | grid mode: pick a place or a range by row and column |
| `Alt+Y` | settings: languages, themes, keys, commands, general options |
| `Ctrl-G` | stop the running shell command |
| `Ctrl-X` | quit (`Ctrl-Q` and `Ctrl-C` too) |

## The command line

`Alt+M` opens the command line. Type any command by name, or one of these.

**Files.** Paths start from the project root, and an absolute path (`/…`, `~/…`) goes anywhere.

```text
new lib/thing.ex      # create a file and open it (asks before making a missing directory)
new lib/util/         # a trailing / makes a directory; so does `mkdir lib/util`
rename lib/other.ex   # move this file, keeping its unsaved edits and undo history (also `mv`)
delete                # delete this file, after a y/n
```

**Shell commands** run in the project root:

```text
!mix test             # run it; its output shows in a pane below the editor
!!                    # run the last one again
|sort                 # pipe the selection through a command and replace it (Alt+Z undoes it)
```

In the output pane, a `path:line` (or tsc's `path(line,col): error`) that names a file in the
project is a link. Click it, or press Enter on its line, to open the file there, and `Alt+N` steps
through the links. `!` runs the command again, `q` closes the pane, and `Ctrl-G` stops a command
that's running. Commands run without a terminal, so a full-screen program (vim, top, ssh) belongs in
a terminal of its own. Up and Down bring back what you typed before.

**Search and replace**, after a search (`Alt+Q` or `Alt+Shift+Q`):

```text
replace TEXT          # replace the file search's matches in this file, after a y/n
replace-all TEXT      # replace the project search's matches in every file it listed, after a y/n
save-all              # write every file with unsaved changes (replace-all leaves them unsaved)
```

Each replace is one undo step per file.

## Languages and themes

Out of the box geex highlights nothing and draws in your terminal's own colours. Each release
names a catalog of tree-sitter grammars and themes, each package pinned by its sha256. Install
what you use with `geex install NAME`, or from `Alt+Y`'s Languages and Themes tabs. In the Themes
tab, moving the highlight previews an installed theme, and Enter chooses one, installing it first
if needed. geex goes to the network only for an install you ask for, and what you've installed
works offline ([ADR-0040](doc/adr/0040-bare-geex-and-the-catalog.md)).

- **Grammars:** Bash, CSS, Elixir, Erlang, Go, HEEx, HTML, JavaScript, JSON, Markdown, Python,
  Ruby, Rust, TOML, TSX, TypeScript, YAML.
- **Themes:** Birds of Paradise, Catppuccin Latte and Mocha, Dracula, Gruvbox Dark and Light,
  Kanagawa, Nord, One Dark and One Light, Rosé Pine and Rosé Pine Dawn, Solarized Dark and Light,
  Tokyo Night.

`geex install --list` shows the catalog your geex was built with, and what you've installed.

**TypeScript reads apart from JavaScript.** In a TypeScript file, everything you'd delete to turn
it into JavaScript (types, generics, interfaces, `as`, `readonly` and the rest) is drawn on a
background of its own, under the syntax colours. A theme can set that colour, and "TypeScript" in
`Alt+Y`'s General tab turns it off. With your terminal's own colours, it shows only if the terminal
reports its background colour
([ADR-0056](doc/adr/0056-a-background-under-typescript-only-syntax.md)).

**A language inside another is highlighted as its own:** the code in a Markdown file, scripts and
styles in HTML, HEEx in Elixir. Each needs its grammar installed
([ADR-0059](doc/adr/0059-keep-the-syntax-tree.md)).

**Markdown has a preview.** `Alt+P` opens a markdown file's rendered preview beside it. It shows
the file as saved, and redraws when the file on disk changes. It needs two grammars:
`geex install markdown markdown_inline`. The second also colours the emphasis, links and inline code
in the file itself.

## Building from source

geex uses [tree_sitter_wasm](https://github.com/LoganBresnahan/tree_sitter_wasm) (a Rust NIF) as
a path dependency, so clone the two side by side:

```sh
git clone https://github.com/LoganBresnahan/geex
git clone https://github.com/LoganBresnahan/tree_sitter_wasm
cd geex
mix deps.get
mix test
```

You need Elixir 1.20 or newer (CI and releases use Elixir 1.20.5 on Erlang/OTP 28), a Rust
toolchain (the first build compiles wasmtime and takes minutes), `git`, and on Linux
`inotify-tools`.

```sh
# run the editor from the checkout, in a real terminal
elixir --erl "-noshell -noinput +Bd" -S mix run --no-start -e 'Geex.run("path")'

# or build this checkout and install it as ~/.local/bin/geex, the way a release installs
mix geex.deploy
```

## Learn more

- [doc/vision.md](doc/vision.md): what geex is, and what it isn't
- [doc/roadmap.md](doc/roadmap.md): what's built and what's next
- [CHANGELOG.md](CHANGELOG.md): what each release changed
- [doc/README.md](doc/README.md): a map of the design documents
- [doc/adr/](doc/adr/): every design decision, and why

## License

[Apache-2.0](LICENSE). Third-party material in the tree, the catalog's themes and the test
fixtures, keeps its own licence, and [NOTICE](NOTICE) lists each one. Each catalog package
carries its own licence too, and each release those of everything in it, in its `licenses/` folder.
