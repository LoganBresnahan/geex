# ADR-0060: What git says, in the tree; and geex's own git runs nothing a repository configures

- **Status:** Proposed 2026-12-13. It should have come before the code and was written with it, so it is for
  the maintainer to accept, change or turn down, and nothing of it is released. They asked for the colours
  with pictures of Zed: yellow "when there are git changes which we haven't built yet but we would want
  similar". The rule of §1 is their word of 2026-11-19 for the captAInHook payload, kept in the rest of geex
  too. **§1 stands by itself, and is the urgent part:** it closes BUG-69 and BUG-78, which are in every release
  so far, and can be accepted and released whatever becomes of §2 to §6
- **Date:** 2026-12-13
- **Amends:** [ADR-0034](0034-panes-tree-edits-hold.md) §5 (what the tree's watcher watches, and what it
  tells), [ADR-0040](0040-bare-geex-and-the-catalog.md) §7 (how the tree shows an open file),
  [ADR-0023](0023-theming-and-extension-loading.md) (two more colours in a theme's palette),
  [ADR-0053](0053-search.md)'s project results (the command line), and
  [ADR-0032](0032-listener-first-agent-integration.md)'s Bash credit (ways past its own rule)
- **Relates to:** [ADR-0035](0035-the-loop-never-waits.md) (the loop never waits; its §5 had sketched
  this)

## Context

The tree said where a file is and which ones you have open. It didn't say which have changed since the
last commit. That matters more here than in most editors: an agent writes to files you don't have open,
and you go to the tree to find them.

It had been sketched, and decided nowhere. ADR-0034 §6 has the principle: where git can answer, geex asks
git. ADR-0035 §5 lists "git status marks on tree rows, from a background process refreshed by the
watcher's events" as cheap under its rule, "not decided". And
[geex#5](https://github.com/LoganBresnahan/geex/issues/5), the maintainer's ask of 2026-11-13 for a diff
view, begins with them. [What was planned](#what-was-planned-and-what-this-is) has the two side by side.

Saying it takes `git status`, and git runs programs. A repository's own `.git/config` can name some: a
file monitor, the filters a file is read through, a folder of hooks, what fetches an object that isn't
there. A folder you were sent or unpacked can bring such a `.git` along. The captAInHook payload has
kept to a rule about it since November: nothing a repository configures runs, because git runs there
before anyone has agreed to anything. Opening a file is no different. And looking into how to ask for
the status showed that the questions geex already asked broke the rule (BUG-69).

## Decision

**1. geex's own git runs nothing a repository configures.** Every git call geex makes by itself goes
through `Geex.Git`, which starts git with:

- **no file monitor** (`core.fsmonitor=`, set to nothing). `ls-files`, `check-ignore`, `status` and
  `grep` all start the one a repository names. Not `false`: up to 2.35 the setting was only ever a
  program's name, and those gits start one called `false`;
- **no hook** (`core.hooksPath=/dev/null`). From 2.54 on a repository's settings can name hooks too, and
  this leaves those on. They run when git writes its index or a ref, and nothing geex asks writes either;
- **no fetching.** A repository can call itself a partial clone. Then git goes for an object that isn't
  there, a `.gitignore` say, and how is the repository's to choose: its remote's program, `ssh`'s, an
  alias, whatever is asked for a password, a hook. `GIT_NO_LAZY_FETCH=1` tells git not to. A git from
  before May 2024 may not know it, so there a fetch ends where it begins, reading its settings: two of
  them are set to a word git can't take for a yes or a no. `fetch.prune` ends `git fetch`.
  `remote.geex.mirror` ends what a git before 2.29 does instead, which fetches without it. `status` goes
  without the second. It may look the remotes up (in a clone whose `HEAD` was detached at its upstream, it
  does), and no git that old is asked it (§2);
- **nothing that only Microsoft's git has,** the one for very large repositories: a program that says which
  files there are (`core.virtualFilesystem=`), and one that fetches (`core.useGvfsHelper=false`). It has a
  hook before every command and one after besides, which are off with the others, but for a command that ends
  on a bad setting before that git has read where the hooks are: the one after still ran then, out of the
  repository's own folder. `COMMAND_HOOK_LOCK=true` tells it that a hook is at work already, and it runs
  neither. Other gits know none of the three and pass them over;
- **no other folder.** A repository can say that its files are somewhere else (`core.worktree`), in your home
  say. Then the tree listed that folder, a search looked there, and a command you typed (`!`) ran there
  (BUG-78). Now the project is the folder the repository is in: git is asked which repository it finds, and
  what it says of the folder counts only if that is its repository, and the folder you opened is in it
  (`Geex.Git.top/1`). And geex asks git about a project's files only where git has that very folder for the
  work tree (`Geex.Git.work_tree/1`). Anywhere else the project is a folder outside git: that of a bare
  repository too, whose work trees, in it or beside it, are each a project of their own. With git's own
  variables set (`GIT_DIR`, `GIT_WORK_TREE`) its answer is taken. They are yours, or from the git that geex
  is the editor of;
- **one repository at a time** (`submodule.recurse=false`). With that on, git refuses to search untracked
  files (BUG-72);
- **names as they are** (`core.quotePath=false`), so that one with an accent is recognised in an answer, and
  a match without git's column (`grep.column=false`), which counts bytes.

And **no name that leads elsewhere** is taken from its list: `../notes.txt`, `/etc/hosts`, `.git/config`. git makes
none of these and takes none from another repository, but it prints those of an index made by hand, and then the
tree had files from outside the project in it (BUG-84).

`status` would write the index too, to make the next `git status` cheaper. geex's doesn't
(`--no-optional-locks`), so no hook has a reason to run, and it never holds the lock a git command of
yours wants. And it can run filters. §2 says how those are done without.

A command you type (`!`, `|`) is yours, and runs as you typed it.

The tests set these traps and make every call there, and one reads the source for a git started anywhere
else. Microsoft's git has a stand-in there, which says what a call leaves on. It and what only an old git
falls for were tried on real ones, from 2.20 on ([testing.md](../testing.md), 2026-12-13).

Two ways of stopping a fetch were tried and weren't enough. Allowing no protocol
(`GIT_ALLOW_PROTOCOL=`) lets in a remote whose helper has no name, which an alias can then be; and
allowing one that doesn't exist lets in an alias of that name. And `git fetch` gets its bundles before it
looks at protocols at all. Telling git which folder the files are in (`GIT_WORK_TREE=.`), where it is now
asked, keeps it out of another, but makes a work tree of a bare repository's folder too, and then the tree
leaves out the real ones in there.

**2. A filter isn't run, so a filtered file goes by its size.** git may have to read a file to know
whether it changed, and it reads one through the filter its attributes name: Git LFS's, git-crypt's, a
notebook cleaner. `status` empties every filter there is, the system's and yours too, since a repository
can have those run programs of its choosing (git-lfs's extensions do).

Without its filter such a file always differs from git's version. After a clone that would be every
filtered file written in the last second of it, since git has to read those to be sure. So geex takes
`status`'s word for a filtered file only if its size isn't the one the index has for it.

The filters are named through the environment (`GIT_CONFIG_COUNT`), where no name needs quoting. A git
before 2.31 (March 2021) doesn't read that, and isn't asked: geex first gives it a word the same way, a
new one each time, so that a repository can't have the answer ready, and has to hear it back.

**3. git is asked off the loop, and not all the time.** `Geex.Tree.Marker` runs the question in a
process of its own, and tells the loop the answer. It is a process beside the tree's watcher, where the
loop itself starts the tree's reader, since it has a pace to keep (below). The loop asks once the tree has
been read, and whenever it hears of a file that may have changed since:

- from the watcher, when a file in a watched folder was written to, or something in git's own folder
  changed. That one is watched without what is under it: a commit changes no file of yours, and leaves its
  traces there. With a split index (`core.splitIndex`), git sets the date of its larger part
  (`sharedindex.*`) each time it reads it, so geex's own question would bring the next one for good. That part
  is passed over: whatever changes it changes `index` too. A change of `index`, which is the list of the files
  as well, or of a `.gitignore` has the tree read first (BUG-83): no file comes or goes with `git rm --cached`.
  The index only when other names are in it than before, for which the watcher asks git. git writes it at every
  commit, with the names it had, and a read looks at each file: 2.5 seconds of CPU where there are 100,000;
- from the edits list (ADR-0034 §6), for your saves and for what an agent's hook has told geex of;
- from a buffer that its file has got ahead of.

In most projects the watcher tells all of this. In one too big to be watched whole, the other two are how
the tree hears of what geex knows already.

One question is out at a time, and whatever comes meanwhile is one more, asked after it. Between two
there is a rest, at least a second and nine times as long as the last one took. So a program that writes
without a pause has git at work a tenth of the time at most, whatever the size of the repository. While
the tree is hidden nothing is asked, and outside a repository git isn't started.

**When git can't say, geex says that.** A tree without a colour says that nothing changed, so a question
that failed mustn't look like one. The names keep the colours they had, and a notice says once that git
couldn't say, until git answers again. The log has how git ended, and that `git status` there says why. No
git, or one too old to be asked (§2), is in the log alone, as the lack of `inotifywait` is.

**4. What a row says** (`Geex.Tree.Marks`, pure). A file is *new* when git has no earlier version of it,
staged or not, and *changed* when it has one and this isn't it. One that was staged with a change and then
put back is still changed, for what is staged. New files are the ones your git lists, so with
`status.showUntrackedFiles=no` they have no colour. A folder is changed when something in it is, a deleted
file too, else new when something in it is new. So a closed folder says what is inside.

**5. A name's colour is git's.** Yellow for changed, green for new. For that, two things had to give that
are in ADR-0040 §7 as the maintainer's, of 2026-10-18. They were built before the maintainer was asked:

- **A file you have open** had its name in the accent colour, which was their ask. That is a blue, in some
  themes close to the green (in Birds of Paradise they are 11 apart by CIEDE2000, and in Rosé Pine they are
  the same colour), and a name can't have two. So a file open in a tab now has a dot in the accent before
  its name, in the column where a folder has its arrow. The current tab's file is in bold, as it was.
- **The picked row** had its name in the accent while the tree has the keys, which was their yes. It still
  has, unless git has a colour for it.

Short of the dot, an open file that git has nothing to say about could keep the accent, at the price of a
blue and a green to be told apart.

**6. The colours are the theme's:** `"changed"` and `"new"` in its palette. Each theme in the catalog
names two it already draws code in. A theme that names none, as every one installed before this, gets the
yellow and the green that it draws code in: of its colours for code the one nearest that hue, a strong one
before a pale one, but not its plain text's, and only one that can be read on the tree's background. For 26 of
the catalog's 30 that is the very colour it names, and the maintainer asked for it: the first form gave them
all one pair. That pair, which reads on a dark background or on a light one, is for a theme with no such
colour. The terminal's own theme has the terminal's yellow and green. A theme brought in from Zed gets the
ones it has there.

## What was planned, and what this is

| geex#5, ADR-0035 §5 and ADR-0040 §7 | Here |
|---|---|
| A mark on tree rows, apart from a tab's `[+]` | The name's colour, as in the pictures. A folder's too |
| A mark on tab labels, the maintainer's own ask of 2026-11-13 | **Not built** |
| `git status`, off the key loop, from a background process | The same |
| Refreshed as the tree's watcher or reconcile sees a change | The same, and by git's own folder and the edits list (§3) |
| No marks outside git | The same |
| git as a program geex runs, and works without | The same. That a repository could have it run others was planned for nowhere, and is §1 |
| A file open in a tab has its name in the accent | **Changed:** a dot in the accent (§5) |
| So has the picked row, while the tree has the keys | **Changed** where git has a colour for it (§5) |

Against the invariants: nothing here edits a buffer or records a command, so the one shared path, its
provenance and the replay aren't touched, nor is the frozen MCP surface. A colour says *that* a file
changed and never who changed it: that stays with attestations (ADR-0034 §6). What a file is to git is the
editor's world and not an agent's brain (ADR-0007). `Marks` is in the purity test's list, `Geex.Git` in the
one for the user's files. And §1 is what makes ADR-0040 §3 true, that geex never makes a network request
you didn't ask for: until now, listing the files of a partial clone could.

## Consequences

- What an agent, a build or a git command changed is in the tree a second or so later, for files you
  never opened.
- Three git commands for each question, `config`, `rev-parse` and `status`, and two more where a filtered
  file seems to have changed. With 50,000 files in 2,000 folders they take about 40 ms. The tree's read takes one
  more than it did, `rev-parse`, which is some 3 ms.
- What makes your own `git status` quick isn't there for geex's: your file monitor is off, and what it finds
  out isn't kept in the index. 4,000 files that all had new dates, as in a copied work tree, took 28 ms each
  time, and 12 once a `git status` of yours had looked.
- **Not seen at once:** in a tree of more than 4,096 folders only the top is watched (ADR-0034 §5), and a change
  of the index has it asked what changed, and not read again. A write further down that geex doesn't know of by
  itself shows with the next change it hears of, or the next look at the tree. So does what you change in
  `.git/info/exclude` or in an ignore file of your own outside the project, which aren't watched.
- **Asked for nothing:** a program that writes to a file git ignores, in a folder that is watched, has geex
  ask as any other does. The watcher can't tell one from the other without asking git.
- **Missed:** an edit of a filtered file that leaves its size as it was, and a change of its mode alone.
- **A repository that keeps its files elsewhere** by its settings, as some have their dotfiles, is shown where
  it is, and not there. Start geex with git's variables set to have the other.
- **A later git can bring a setting that runs something.** Every documented one up to 2.56.1 was tried, by itself and
  among others. `git help --config` names all that a git knows, so what a new one adds can be looked up.
- A file you haven't saved isn't changed to git. Its tab says `[+]`.
- Without a repository, without git or with an old one, no name has a colour, and everything else works as
  before.
- In a repository git won't or can't read, geex says so each time it is opened: someone else's
  (`safe.directory`), or a clone made without its trees (`--filter=tree:0`) that lacks what git has to
  compare with, since geex doesn't fetch it.

## Not built

- **The same on a tab's label.** That is the maintainer's own ask in geex#5, where "tabs show that a file has
  git changes, the way `[+]` shows unsaved ones", and the mark on the tree's rows came in with the issue's text.
  The pictures this was built from showed the tree. What a tab takes is here: the marks are by path, and would
  have to be asked for while the tree is hidden too.
- **A colour for a conflict.** A file a merge couldn't settle is yellow like any changed one.
- **A setting to turn it off.** Nobody has asked.
- **Marks inside a symlinked folder or a submodule,** whose files are another repository's.

## See

[ADR-0032](0032-listener-first-agent-integration.md) (the rule, and how it was found),
[bugs-fixed.md](../bugs-fixed.md) BUG-69 to BUG-73, BUG-78, BUG-83 and BUG-84, `test/geex/git_test.exs`
