# geex — Fixed bugs

Every bug fixed so far, the highest number first: what was seen, the *verified* cause, the fix and
what was ruled out. An entry is as of the day it was fixed, so the code it names may have moved or
gone since. The bugs still open are in [bugs.md](bugs.md), how each fix was checked is in
[testing.md](testing.md), and which release has it is in [CHANGELOG.md](../CHANGELOG.md), from
0.8.0 on.

---

## BUG-95 — A file whose unsaved changes can't be undone back to the disk's text can never be closed  ✅ FIXED (2026-12-29)

- **Status:** fixed 2026-12-29 (verification in testing.md). Found the same day by the maintainer, in files an agent was
  writing; there since buffers hold and closing refuses unsaved edits (ADR-0034, 2026-10-15).
- **Symptom:** a file has unsaved changes, no number of undos and redos makes it what the disk has, `Alt+D` has nothing
  to take in, and it won't close: "not closed: unsaved changes (save them, or undo them, first)". Quitting doesn't help:
  the ledger brings the changes back.
- **Cause (verified, by a test):** take in a change from the disk and undo it, and the text is the one before it, unsaved
  now against the disk's. The disk's text is only a redo away, and the next change, typed or taken in from the disk,
  clears the redos. From then on nothing in the history is the disk's text. Taking in the disk doesn't give it back: the
  file hasn't changed since, and what differs is your side of the merge.
- **Fix:** closing asks, and a yes discards (ADR-0034's 2026-12-29 amendment). The history is as it was: an undo of the
  disk's change is a change of yours, as any undo is.

---

## BUG-93 — In Erlang nearly every name is drawn as an atom  ✅ FIXED (2026-12-29)

- **Status:** fixed 2026-12-29 (verification in testing.md). Found the same day, when the maintainer asked for Erlang;
  there at the latest since geex's rule for two captures (ADR-0059, 0.10.0).
- **Symptom:** a function's name, a module's, a record's and a field's are all in the colour of an atom (Birds of
  Paradise's blue), as `ok` is. Floats, `maybe`, `=>`, `:=` and `?=` have none.
- **Cause (verified):** the package's query captures every atom as `string.special.symbol`, then those that name
  something as `function`, `module`, `type`, `property`, `keyword` or `keyword.directive`, and says "Last match wins in
  this file". geex draws the capture with more dots (ADR-0059 §5), the atom's: BUG-91's cause, over a whole language.
  The rest the query doesn't name.
- **Fix:** geex adds the package's patterns again under names with as many dots, `function.special.symbol` and so on,
  and what it leaves out (`Geex.Highlight.Additions`, ADR-0023's second amendment of 2026-12-29). No package changes.

---

## BUG-91 — Ruby's `private`, `protected` and `public` aren't coloured as keywords, though its grammar's query says so  ✅ FIXED (2026-12-29)

- **Status:** fixed 2026-12-29 (verification in testing.md). Found 2026-12-18, looking into the maintainer's question
  why `new` in `Hash.new` has the class's colour; there since Ruby came into the catalog in 0.12.0.
- **Symptom:** a bare `private` in a Ruby class is drawn as a method call, not in the colour of `def` and `end`.
- **Cause (verified):** tree-sitter-ruby's query captures those three as `keyword`, and every identifier that isn't a
  local as `function.method`. Upstream takes the last pattern, `keyword`; geex takes the name with more dots
  (ADR-0059 §5), `function.method`.
- **Fix:** geex adds them to Ruby's highlights as `keyword.other.special-method`, with the rest of VS Code's list,
  which the maintainer chose (`Geex.Highlight.Additions`, ADR-0023's 2026-12-29 amendment). `new` itself was no bug:
  the grammar has it as a method, as Zed does, and Birds of Paradise gives a class and a method one colour.

---

## BUG-90 — A regex isn't coloured as one in Ruby, JavaScript or TypeScript; in Birds of Paradise an escape has no colour of its own  ✅ FIXED (2026-12-17)

- **Status:** fixed 2026-12-17 (verification in testing.md). Reported by the maintainer the same day, for Ruby's
  regexes; there since Ruby came into the catalog in 0.12.0, and for JavaScript's since it did.
- **Symptom:** `/^foo(bar)?$/` in a Ruby file is drawn in the colour of a symbol or a constant (Birds of Paradise's
  blue), not the theme's regex colour (its purple); in JavaScript and TypeScript too, with the slashes in the
  operators' colour. In Birds of Paradise the `\n` in `"a\nb"` has no colour of its own in Ruby, Python, Go, Rust
  and JSON, and is drawn in the string's (in a Ruby regex, the regex's); `self`, `this`, `super` and JavaScript's
  `console` are a plain variable.
- **Cause (verified):** a theme ported from Zed names a regex `string.regex`, and all 15 of the catalog's do, but
  tree-sitter-ruby captures one as `string.special.regex`, which none names: the lookup dropped the last part and
  found `string.special`. JavaScript's and TypeScript's packages capture a regex as `string.special` itself, and
  their rule for the operator `/` takes its slashes. Birds of Paradise has Zed's names only, `string.escape` and
  `variable.special`; the other 14 themes name `escape` and `variable.builtin` too, which the grammars use.
- **Fix:** `Geex.Theme.style_for/2` tries Zed's name for those three after the grammar's own, then the grammar's
  name's shorter ones, as before; and geex adds `(regex) @string.special.regex`, and the same for its slashes, to
  JavaScript's, TypeScript's and TSX's highlights (`Geex.Highlight.Additions`, ADR-0023's 2026-12-17 amendment),
  falling back to the TypeScript query alone if a package rejects them. No package changes. geex's own theme, the
  terminal's colours, names `string.escape` and not `escape`, so its escapes are cyan now, not the string's green.

---

## BUG-89 — A shell test fails on a loaded machine: two writes 300 ms apart came in one flush  ✅ FIXED (2026-12-17)

- **Status:** fixed 2026-12-17 (verification in testing.md). Found the same day, running `shell_test.exs` beside 12
  busy loops for ruby-syntax-verifier's F2b; there before this round. Tests only.
- **Symptom:** "an unfinished line is shown as it stands, and ends as a line" waits 30 s for `{:lines, [], "half"}` and
  fails; its mailbox has `{:lines, [], "half done"}`.
- **Cause (verified):** the command was `printf 'half'; sleep 0.3; printf ' done'`, and the runner sends what waits
  every 50 ms. On a loaded machine the 300 ms passed before a flush, so the two writes went in one batch: 3 failures in
  15 runs of the file beside 12 busy loops.
- **Fix:** the command prints the rest only once the test, having seen `half`, makes a file (`go`), or once the test's
  folder is gone, as it is after a failure, so no shell is left polling: 0 failures in 8 runs under the same load.

---

## BUG-88 — A shell test fails when it is held off a scheduler for 2 s  ✅ FIXED (2026-12-17)

- **Status:** fixed 2026-12-17 (verification in testing.md). Found the same day, reading the BUG-27 tests for the
  mod's brief on the waits left after BUG-85 to 87; never seen to fail on its own. Tests only.
- **Symptom:** `shell_test.exs`'s "its TERM waits for the group, and the KILL counts its grace from the TERM"
  receives `ended 137` where it refutes any `ended`.
- **Cause (verified):** the stopper tries its TERM 200 times, 10 ms apart, while the shell has no group, then
  KILLs. The test makes the group (writes `go`) after its own 300 ms `refute_receive`, so a test process held off a
  scheduler for about 2 s lets the tries run out: suspended for 2.5 s, it failed 3 of 3.
- **Fix:** the test gives the stopper 100,000 tries (about 1,000 s). Its `refute_receive …, 300` stays: what it
  refutes is a KILL a wrong stopper sends on a clock, the grace's, so only time shows it absent.

---

## BUG-87 — Two test runs at once can share a temporary folder  ✅ FIXED (2026-12-17)

- **Status:** fixed 2026-12-17 (verification in testing.md). Found 2026-12-16 by ruby-syntax-verifier, hunting one
  failure no test named among about 31 runs. Tests only; no release is affected.
- **Symptom:** none seen for certain. Two suites run at once on one machine (two checkouts, or a clone beside
  `~/geex`) can make the same folder in the system's temporary directory and delete each other's files.
- **Cause (verified):** `search/project_test.exs` (three tests, `geex_real_<n>`) and `cli_test.exs` (`geex-cli-<n>`)
  named the folder by `System.unique_integer/1` alone, a count each VM starts again, so two VMs can give the
  same numbers. `Geex.Fixtures.uniq/0` puts the VM's OS pid first for this; the rest of the suite already used it.
- **Fix:** the four names use `Geex.Fixtures.uniq/0`. No other test names a shared path by the count alone.

---

## BUG-86 — Two shell tests ask every process on the machine, after a fixed wait  ✅ FIXED (2026-12-17)

- **Status:** fixed 2026-12-17 (verification in testing.md). Found 2026-12-16 by ruby-syntax-verifier. Tests only.
- **Symptom:** none seen. `shell_test.exs`'s "stop/1 ends the whole process group, children too" and "`:first`
  stops the whole process group…" could fail on a busy machine, or pass when they shouldn't.
- **Cause (verified):** each looked for `sleep <n>` in `ps -eo args`, every process on the machine, once, 100 ms
  after the stop (ADR-0057: no fixed wait, nothing machine-wide). And both passed with the TERM sent to the shell
  alone, not its group: the sleep kept the output pipe open, so the command ran on until the KILL after the grace
  ended the group. The `:first` test could also pass with nothing to stop, had the cap stopped the group before the
  sleep began.
- **Fix:** the sleep's own pid, from the shell that starts it (`$!`), is asked about (`ps -p`) until it is gone
  (`Geex.Wait.until/2`); the grace is longer than any wait, so only the TERM to the group passes; in the `:first`
  test the lines wait for the sleep's pid in a file.

---

## BUG-85 — The watchdog's test fails when it is held off a scheduler  ✅ FIXED (2026-12-17)

- **Status:** fixed 2026-12-17 (verification in testing.md). Found 2026-12-16 by ruby-syntax-verifier, likely (not
  proven) the one failure no test named among about 31 runs that day. Tests only.
- **Symptom:** `stop_watchdog_test.exs`'s "once the limit is past…" fails on `refute_receive {:a, _}, 20`.
- **Cause (verified):** after `arm(50, :a)`, `refute_receive …, 20` fails if the test process is held off a
  scheduler for about 30 ms or more: when it runs again, the BEAM reads its mailbox before the timeout that has
  fired, and the restore is there. `:erlang.suspend_process/1` for 60 ms makes it fail every time. The same file had
  two more waits ADR-0057 rules out: `Process.sleep(20)` before reading the captured log, which comes from a
  process of the watchdog's own through a handler that doesn't wait for the line to land, and a `refute_receive …,
  60` that waited for nothing to come.
- **Fix:** the restore says when it ran (`System.monotonic_time/1`), and the test asserts it was at least 50 ms
  after the arm; a `:logger` handler of the test's own sends it the warning, which it waits for with
  `assert_receive`; the second arm's test asserts the first watchdog still has the name, which the code makes so.

---

## BUG-84 — An index made by hand puts files from outside the project in the tree  ✅ FIXED (2026-12-13)

- **Status:** fixed 2026-12-13 (verification in testing.md). Found the same day by the second session, trying to
  get past BUG-78's fix. In every release.
- **Symptom:** a folder you were given has a `.git` whose index, the list of its files, was made by hand with names
  such as `../../notes.txt` or `.git/config`. The tree has them as the project's files, and opens the one outside
  when you pick it; the folders it is in are watched. Nothing is opened or run by itself.
- **Cause (verified):** `git ls-files` prints the names an index has. git makes none of these, and refuses them in
  a clone or a checkout, so geex took them all for names inside the project.
- **Fix:** a name that leads out of the project, or into git's own folder, is left out.

---

## BUG-83 — The tree doesn't follow what only changes git's list of files  ✅ FIXED (2026-12-13)

- **Status:** fixed 2026-12-13 (verification in testing.md). Found the same day by the second session. In every
  release.
- **Symptom:** you add a folder to `.gitignore` with `echo tmp/ >> .gitignore`, take a file out of git with
  `git rm --cached`, or add an ignored one with `git add -f`. The tree stays as it was until a file comes or goes
  somewhere, or until `Alt+F` or `Alt+T`.
- **Cause (verified):** the tree is read again when a file comes, goes or is renamed. Here none does: a file's text
  changed, or git's index. A `.gitignore` saved by an editor that writes another file and renames it was seen.
- **Fix:** a `.gitignore` that changes has the tree read too, and so has the index, when other names are in it
  than before. What is in `.git/info/exclude`, or in an ignore file outside the project, still waits for the next
  read ([ADR-0060](adr/0060-what-git-says-in-the-tree.md) §3).

---

## BUG-82 — The tree stays empty once the project's folder was away for a moment  ✅ FIXED (2026-12-13)

- **Status:** fixed 2026-12-13 (verification in testing.md). Found the same day by the second session, in its
  pass over BUG-75's fix. On Linux, in every release.
- **Symptom:** geex is open, and the project's folder is deleted and cloned again. The tree is empty, or shows
  the files and follows nothing that comes or goes, until `Alt+F` or `Alt+T`.
- **Cause (verified):** the tree's watcher didn't watch a root that wasn't there when it was read, and the next
  read was to come from an event of that watch. Where the new folder was there in time, BUG-75 did it.
- **Fix:** the root is watched, there or not: the watch looks for it and says when it is in place
  ([ADR-0034](adr/0034-panes-tree-edits-hold.md)'s amendment of 2026-12-13).

---

## BUG-81 — After many checkouts in a row, the tree follows nothing any more  ✅ FIXED (2026-12-13)

- **Status:** fixed 2026-12-13 (verification in testing.md). Found the same day by the second session. On Linux,
  in every release.
- **Symptom:** a script goes back and forth between two branches, one of which lacks a folder. Afterwards the
  tree is right, but new files don't show in it until `Alt+F` or `Alt+T`. It took 200 times there and back for
  two in ten.
- **Cause (verified):** `inotifywait` ends when one of the folders it is given isn't there any more as it starts.
  After three such ends in a row the tree's watcher gave up, and so it did where the system's limit on watches
  was reached. An open file's watch wasn't started again at all, until you opened another file there.
- **Fix:** a watch that ended is put in place again, however often: after a tenth of a second at first, and
  after a minute at most ([ADR-0034](adr/0034-panes-tree-edits-hold.md)'s amendment of 2026-12-13).

---

## BUG-80 — geex can't save or run anything once the folder it was started in is gone  ✅ FIXED (2026-12-13)

- **Status:** fixed 2026-12-13 (verification in testing.md). Found the same day by the second session. In every
  release.
- **Symptom:** you start geex in a folder of the project, and check out a branch that doesn't have that folder.
  `Ctrl-O` says "the save failed (see the log)" and the file is as it was; a `!` command says "the command's
  runner failed"; the tree stays as it is, with "the file tree couldn't be read". Coming back to your branch
  changes nothing.
- **Cause (verified):** the VM asks where it is before it starts any program, also one that is to run elsewhere,
  and starts none when its folder was deleted. The folder that is there again is another one. geex asks git
  about nearly everything, a save too.
- **Fix:** when a program can't be started for that reason, geex goes to the folder it was started in, if there is
  one again, or to the nearest above it, and starts it once more
  ([ADR-0035](adr/0035-the-loop-never-waits.md)'s amendment of 2026-12-13).
- **What was ruled out:** leaving that folder as soon as geex is up. tmux and some terminals open a new split
  where the program in the old one is.

---

## BUG-78 — A repository can choose the folder geex takes for the project  ✅ FIXED (2026-12-13)

- **Status:** fixed 2026-12-13 (verification in testing.md). Found the same day by the second session, in its
  last pass over BUG-69's fix. In every release.
- **Symptom:** open a file in a folder whose `.git/config` sets `core.worktree` to another one, beside it or
  above it, such as your home. The tree lists that one, a project search looks there, and a command you type
  (`!make`) runs there. Nothing runs by itself. Like BUG-69, it takes a folder that came with its `.git`.
- **Cause (verified):** geex takes for the root what `git rev-parse --show-toplevel` says, and that is whatever
  the setting names.
- **Fix:** the folder counts only if the repository it has is the one git found, and if what you opened is in
  it. Otherwise the root is the folder you opened. And geex asks git about a project's files only where git has
  that very folder for the work tree; anywhere else it is a folder outside git
  ([ADR-0060](adr/0060-what-git-says-in-the-tree.md) §1).
- **What was ruled out:** only asking git whether you are inside the work tree (`--is-inside-work-tree`). In a
  folder above, such as your home, you are. And telling git the folder in every call (`GIT_WORK_TREE=.`), which
  makes a work tree of a bare repository's folder: the tree then left out the real ones in it.

---

## BUG-77 — A file with a line break in its name ends the watch of its folder  ✅ FIXED (2026-12-13)

- **Status:** fixed 2026-12-13 (verification in testing.md). Found the same day, while BUG-75 was fixed. On Linux,
  in every release.
- **Symptom:** make a file whose name has a line break in it, and the watch it is under ends: that of the whole
  tree, or of the open files in its folder. The tree starts another with its next read, and the open files got
  one when you opened another file there. What changed in between wasn't seen.
- **Cause (verified):** `inotifywait` prints a name as it is, so this one comes as two lines. The second isn't an
  event, and the `file_system` library's parser raises on it, which ended the process that reads them.
- **Fix:** a line that isn't an event is left to the log, one that only looks like it too.

---

## BUG-76 — An open file isn't marked "behind disk" once its folder went and came back  ✅ FIXED (2026-12-13)

- **Status:** fixed 2026-12-13 (verification in testing.md). Found the same day by the second session. On Linux, in
  every release.
- **Symptom:** you have a file open. You check out a branch that doesn't have its folder, and come back. From then
  on geex doesn't notice what anybody else writes to that file, nor to another open one in the folder: no "behind
  disk". A save still took it in, so nothing was lost. The same after a stash and its pop, if the folder is new,
  and after one is moved away and another put in its place.
- **Cause (verified):** a watch is on the folder itself. The one that comes back under its name is another, and the
  watch went on, on the one that was gone, so nothing ever asked for a new one.
- **Fix:** a watch keeps itself up: it sees when its folder is gone or another, and is put in place again as soon as
  there is one ([ADR-0034](adr/0034-panes-tree-edits-hold.md)'s amendment of 2026-12-13).
- **What was ruled out:** going by what the system tells. A folder that a shell is in says nothing when it is
  deleted, until the shell leaves, and one that goes along with a folder above it never does. And watching the
  folders above it too, the first fix: a log written in the project's root then kept geex busy.

---

## BUG-75 — The tree doesn't follow a folder that went and came back  ✅ FIXED (2026-12-13)

- **Status:** fixed 2026-12-13 (verification in testing.md). Found the same day by the second session, which
  compared the tree with git after some thousand steps. On Linux, in every release.
- **Symptom:** a folder is deleted and made again in one go, as by `rm -r` and `mkdir`, or a stash and its pop.
  What is made in it later isn't in the tree until something else has the tree watch other folders.
- **Cause (verified):** as BUG-76: the new folder is another one. The read of the tree that followed found the same
  names, so the watch was kept.
- **Fix:** the watch tells which of its folders is gone, and that one is no longer counted as watched.
- **Found with it:** a folder that only holds folders, as `src/main` in a Java project, wasn't watched, so a new one
  beside them wasn't seen. What changed in the few milliseconds a new watch takes to be in place was nobody's: the
  tree is read once more then. And a folder shut or opened with `chmod` didn't have the tree read.

---

## BUG-73 — The tree is empty while a file at the project's top has a merge conflict  ✅ FIXED (2026-12-13)

- **Status:** fixed 2026-12-13 (verification in testing.md). Found the same day by the second session, while it
  compared the tree's colours with what git says. In every release.
- **Symptom:** a merge, a rebase or a `git stash pop` stops at a conflict in a file of the project's top folder.
  geex started then shows "no files", and "the file tree couldn't be read" below. One already open keeps the
  tree it had, and follows nothing any more, until the conflict is settled. When the conflict is in a folder the
  tree is right, but `Alt+F` offers that file three times.
- **Cause (verified):** until you settle a conflict, git's index has the file once for each side, and
  `git ls-files` names it as often. The tree took a name at the top for a file only if it came once. Otherwise it
  looked for what is under it, of which there is nothing, and its reader failed.
- **Fix:** a name that comes again is dropped as the list is read, for the tree and for the finder.

---

## BUG-72 — Project search fails when git is set to go into submodules  ✅ FIXED (2026-12-13)

- **Status:** fixed 2026-12-13 (verification in testing.md). Found the same day, while setting traps for
  BUG-69. Since there is a project search (0.7.0).
- **Symptom:** with `submodule.recurse` set to true, as someone who works with submodules may have it for
  every repository, `search-project` and `search-all` find nothing, and their pane says "fatal: --untracked
  not supported with --recurse-submodules".
- **Cause (verified):** that setting gives `git grep` a `--recurse-submodules`, and git refuses it together
  with the untracked files geex asks for.
- **Fix:** geex's git is told not to go into submodules, whatever the setting says. Their files aren't in the
  tree either.
- **Found with it:** with `grep.column` set, each result had git's column in it, which counts bytes, so it is off
  where an `é` comes before the match. geex finds the match by itself, and the results are without it now.

---

## BUG-71 — On macOS, a file deleted or renamed outside geex stays in the tree  ✅ FIXED (2026-12-13)

- **Status:** fixed 2026-12-13, by reading the code and not seen on a Mac (verification in testing.md).
  Found the same day, while the tree's watcher learned to tell of a file's edits. In every release.
- **Symptom:** delete or rename a file in a terminal, and the tree goes on showing the old name until
  something else has it read again, as `Alt+T` does.
- **Cause (by reading):** the tree's watcher knows a deleted file as `:deleted` and a moved one as
  `:moved_from` and `:moved_to`, which is what `inotifywait` says on Linux. macOS's watch says `:removed`
  and `:renamed` (`FileSystem.Backends.FSMac`), and those were let pass.
- **Fix:** the watcher knows both.

---

## BUG-70 — The captAInHook payload could run a filter, or a fetch, that a repository names  ✅ FIXED (2026-12-13)

- **Status:** fixed 2026-12-13 (verification in testing.md). Found the same day, by trying BUG-69's traps on
  the payload. In every release since it credits shell commands (0.8.0).
- **Symptom:** nothing you see. But `geex-attest.sh` looks at a git repository before an agent's shell
  command is allowed to run, and one made for it could have that look run a program of its choosing.
- **Cause (verified):** the payload empties every filter a repository names, and refuses a partial clone,
  whose missing objects git fetches by running the remote's program. Both are found by name, and three names
  got past: a filter whose name isn't UTF-8, where the locale is; a filter whose name is empty, which git
  takes as well; and a remote with a `partialCloneFilter`, which to git is one to fetch from, whatever else
  it says.
- **Fix:** the names are listed in the C locale, an empty one too, and no git call fetches, whatever the
  repository calls itself and whichever git it is
  ([ADR-0032](adr/0032-listener-first-agent-integration.md)'s Bash credit, its last paragraph).
- **What was ruled out:** allowing git no protocol, the first fix. The second session found three ways past it
  for a git from before May 2024, among them a remote whose helper has no name.
- **Found with it:** the file monitor was turned off with `false`, which a git before 2.36 takes for the name
  of a program, and runs. And Microsoft's git, the one for very large repositories, has two settings more, for a
  program that says which files there are and for one that fetches, and a hook before every command and after
  it. The payload left the two on, and asked that git for its version before it turned hooks off; and the hook
  after a command ran in spite of that when a bad setting had ended the command early.

---

## BUG-69 — Opening a file runs a program the repository names  ✅ FIXED (2026-12-13)

- **Status:** fixed 2026-12-13 (verification in testing.md). Found the same day, while working out how to ask
  git what changed. In every release.
- **Symptom:** nothing you see. A folder whose `.git/config` sets `core.fsmonitor` to a program has it run
  when you open a file there in geex, and again when a folder is made in it. It runs as you, with no
  question asked. A clone doesn't carry its `.git/config`, so this takes a folder that came with its `.git`:
  an unpacked archive, or a shared disk.
- **Cause (verified):** geex asks git for the files of the tree (`ls-files`) and for what is ignored
  (`check-ignore`), and both start the file monitor a repository names. In a partial clone that lacks a
  `.gitignore`, they also fetched it, by running the program the repository names for that. Searching a home
  directory kept in git started the monitor too, as the one search of tracked files only.
- **Fix:** `Geex.Git` starts git for geex, and nowhere else does: no file monitor, no hook, no fetching, and for
  the new question, what changed, no filter ([ADR-0060](adr/0060-what-git-says-in-the-tree.md) §1).
- **What was ruled out:** asking git about a repository only once you have said you trust it, as some editors
  do. The questions don't need anything a repository can configure, so there is nothing to decide.
- **Found with it:** an ignored folder with an accent in its name was watched as if it weren't ignored, since
  git gave its name in quotes. And with Microsoft's git, the one for very large repositories, the same took one of
  two settings more, or a hook that it runs after a command, which no other git has. They are off too.

---

## BUG-68 — A release doesn't carry the licences of what is in it  ✅ FIXED (2026-12-12)

- **Status:** fixed 2026-12-12 (verification in testing.md). Found the same day, while 0.10.0 was being
  published. In every release up to that one.
- **Symptom:** nothing you see as geex runs. But its tarball held no licence at all: not geex's own
  `LICENSE` and `NOTICE`, nor those of what it ships: Erlang/OTP and Elixir; OpenSSL and, on Linux,
  ncurses, both linked in; the Hex packages; and the Rust crates in the highlighter's library, tree-sitter and
  wasmtime among them. Most of those licences ask that their text go with a copy.
- **Cause (verified):** `mix release` copies an application's compiled code and its `priv`, and geex's
  own steps added the launcher, `install.sh` and the captAInHook payload. Nothing gathered licences.
- **Fix:** a release step does, from what each part says of itself, and a release build stops on one whose
  licence nobody has read or whose text isn't there
  ([ADR-0041](adr/0041-release-without-burrito.md)'s last amendment).
- **What was ruled out:** `cargo about`, which the first plan named for the crates. `cargo metadata` lists
  them with their licences, and their texts are in the sources cargo downloaded to build them.
- **Found with it:** a Windows program in every release, `file_system`'s `inotifywait.exe`. It is gone.

---

## BUG-67 — A folder among the files named opens an empty tab, and can end geex  ✅ FIXED (2026-12-12)

- **Status:** fixed 2026-12-12 (verification in testing.md). Found the same day, in a review of the start.
  In every release.
- **Symptom:** `geex *` where there are folders opens a `[scratch]` tab for each. With some 1,000 files and
  a folder, geex ends with a crash dump.
- **Cause (verified):** for each folder a scratch buffer was started, so that the tree has something
  beside it. Past the most buffers there can be open, 1,024, that fails, and the start counted on it.
- **Fix:** among several names a folder is left out, since the tree shows it. The scratch buffer is for a
  start that opened nothing else.

---

## BUG-66 — A start that can't open the last session's files forgets that session  ✅ FIXED (2026-12-12)

- **Status:** fixed 2026-12-12 (verification in testing.md). Found the same day, in a review of the start.
  In every release since sessions are kept (0.5.0).
- **Symptom:** `geex` in a project where all the files of its last session are in a folder you may not
  enter just now: an empty buffer, and no word about them. Two seconds later an empty session is kept over
  that one.
- **Cause (verified):** a file that couldn't be looked at was taken for one that is gone, and the new
  session was kept whether or not it had a file in it.
- **Fix:** only a file that isn't there is left out. The others are named with the reason, like any file
  that doesn't open (BUG-56), and the old session is kept until the new one has a file.
- **What remains:** where some of them do open, those that don't are forgotten with the next keep
  ([ADR-0046](adr/0046-the-last-session.md)).

---

## BUG-65 — A save that fails doesn't say so  ✅ FIXED (2026-12-12)

- **Status:** fixed 2026-12-12 (verification in testing.md). Found the same day, in a review of the start.
  In every release.
- **Symptom:** `Ctrl-O` on a file you may not write, on a full disk, or in a buffer that has no file: the
  tab keeps its `[+]`, and nothing on the screen says that the file wasn't written, or why.
- **Cause (verified):** the loop left a failure at that mark, from before it had a line to say things on.
- **Fix:** the status line says "not saved: permission denied", or whatever it was, in the words used for a
  file that can't be opened (BUG-56).

---

## BUG-64 — `mix geex.ledger` stops at a ledger that holds an `Alt+R`  ✅ FIXED (2026-12-12)

- **Status:** fixed 2026-12-12 (verification in testing.md). Found the same day, checking a rollback. In
  every release, though only a checkout of the source has the task: the editor itself reads such a ledger.
- **Symptom:** `mix geex.ledger list`, or `compact`, ends with an error and lists nothing, as soon as one
  ledger has a change that was taken back with `Alt+R`.
- **Cause (verified):** the codec turned a revert's scope into an atom that has to exist already, and the
  module that names it isn't loaded in the task.
- **Fix:** the codec names the two scopes itself.

---

## BUG-63 — A name that isn't UTF-8 ends geex, and without a locale any name with an accent is another file  ✅ FIXED (2026-12-12)

- **Status:** fixed 2026-12-12 (verification in testing.md). Found the same day, starting the installed
  program in odd ways. On Linux a name can be any bytes, and those from old archives and other systems'
  disks often aren't UTF-8. In every release up to 0.9.0.
- **Symptom,** for a name like `caf\xe9`, which is "café" in Latin-1:
  - `geex` on such a file ends with a crash dump. Opened from the tree, its tab closes at the first key
    typed, and the key is lost.
  - With a folder like that in a project, files made outside geex don't show in its tree.
  - With one such file in a project, `Alt+F` doesn't search: it goes on showing the first files of the list,
    whatever is typed.
  - Started inside one, geex ends with 15 lines of the VM's error and a crash dump, for `--version` too.
  - In the C locale, which a container has, and an SSH session that was given none, `geex café.txt` shows
    an empty file named `cafÃ©.txt`, and inside a folder with an accent in its name the tree is empty.
- **Cause (verified):** the VM makes characters of names, by the locale. An argument that isn't UTF-8 it
  hands over in two pieces, what it could read and the rest, which geex took for text. The ledger, the kept
  session and the edits list wrote a path as JSON, which has to be UTF-8. The library that starts
  `inotifywait` made characters of the folders, and the finder made them of every path it looks through. And
  in a folder whose path isn't UTF-8 the VM can't say where it is, which Plug asks as it starts.
- **Fix:** geex puts such an argument together again, and names the folders to `inotifywait` itself. The
  finder finds such a file by the rest of its name. Those three files hold its path as geex shows it, and
  the bytes beside it. The installed program tells the VM that names are UTF-8, whatever the locale
  (`+fnu`). Started in a folder whose path isn't, geex says so in two lines and exits 1. From above, it
  opens what is in there like anything else.
- **After a review, the same day:** outside a git project the tree and `Alt+F` left such files and folders
  out, with no word: so does the VM's own way to list a folder. geex now asks for every name.
- **What remains:** after a rollback to 0.9.0, its session comes back without the tabs of such files.

---

## BUG-62 — A file changed while geex is opening it isn't marked as changed  ✅ FIXED (2026-12-12)

- **Status:** fixed 2026-12-12 (verification in testing.md). Found the same day, in a review of the start.
  In every release for a file that is itself slow to open, and since BUG-55's fix, which no release has,
  for any file opened together with a slow one.
- **Symptom:** an agent or a script writes a file after geex has read it and before the start is through.
  The tab goes on showing the old text, without "behind disk (Alt+D)" and with no row in the edits pane,
  until the file changes again.
- **Cause (verified):** a file's folder is watched from when the file is open, and nothing tells of what
  happened in it before.
- **Fix:** as it begins to watch a file, the reconciler looks at it once, as if it had just changed.

---

## BUG-61 — geex stopped while it opens a file, and an agent's change to that file loses its credit  ✅ FIXED (2026-12-12)

- **Status:** fixed 2026-12-12 (verification in testing.md). Found the same day, in a review of BUG-55's
  fix, which lets `Ctrl-X` go ahead while a start is still reading its files. In every release, where it
  took a closed terminal or a `kill` at that moment.
- **Symptom:** an agent writes a file while no geex has it open. The next geex is stopped while it is
  opening that file, which takes seconds for one with some 100,000 edits in its history. From then on the
  agent's change is "recorded as an outside change".
- **Cause (verified):** what an agent writes meanwhile is noted in a spool beside the file's ledger.
  Opening the file read the spool and deleted it, then replayed the history, and credited the change last.
- **Fix:** the spool goes once the ledger has the credit, and only the part that was read: a note added
  meanwhile stays for the next open. So does all of it when the ledger can't be written, or another geex
  holds it ([ADR-0033](adr/0033-durable-ledger.md)).

---

## BUG-60 — A text nested thousands deep ends geex  ✅ FIXED (2026-12-12)

- **Status:** fixed 2026-12-12 (verification in testing.md), in `tree_sitter_wasm` 0.1.1 and 0.1.2. Found
  the same day in a review of that library, building [ADR-0059](adr/0059-keep-the-syntax-tree.md). In
  every release up to 0.9.0. No file people write was seen to do it; a generated one could.
- **Symptom:** geex ends with `Segmentation fault` and leaves the terminal as it was, so the shell's
  prompt comes up inside the last screen. An Erlang file with 12 KB of `a=>a=>a=>` did it when opened, and
  a Markdown one with 16 KB of `[a]([a](` when previewed. What had been typed in another file and not
  saved was there when that was next opened, from its history (ADR-0033).
- **Cause (verified):** tree-sitter keeps every reading of a text it can't decide on yet, and calls itself
  once for each level when it lets go of them (`stack_node_release`, 112 bytes a level). geex parsed on
  one of the VM's dirty schedulers, whose stack is 320 KB. Running out of it is a fault of the whole
  process, which nothing in the VM can catch. And with a stack for it, such a text took gigabytes: at its
  end tree-sitter copied all it had read once for each way it could be read (`ts_stack_pop_all`), with no
  look at the clock, so a pass's limit didn't stop it. 50 KB of `a=>` took 12 s and 3.4 GB, and 128 KB of
  Python signatures pasted into one Markdown paragraph, for their `*args, **kwargs`, 24 s and 5.6 GB.
- **Fix:** the library parses on a thread of its own, with a stack for the deepest the text could be, at up
  to a millisecond more for a parse. A text of 2 KB or less can't be that deep, and is tried where it was.
  And it builds its own copy of tree-sitter, with one line changed: 64 ways are taken to the end at most
  (ADR-0059 §8). Those two texts take 0.15 and 0.4 s, in tens of megabytes.
- **Not fixed:** memory has no limit of its own. 256 KB of nothing but `![` in one Markdown paragraph take
  1.1 GB for three seconds.
- **Ruled out:** a limit on depth, which tree-sitter doesn't have, and a bigger stack for all of the VM's
  schedulers (`+sssdcpu`): a text can always be deeper.

---

## BUG-59 — A file with a byte that isn't UTF-8 has no colours, and `geex highlight` crashes on it  ✅ FIXED (2026-12-12)

- **Status:** fixed 2026-12-12 (verification in testing.md). Found the same day, building
  [ADR-0059](adr/0059-keep-the-syntax-tree.md). One such byte is enough, as in a Latin-1 file with an
  accent in a comment. In every release up to 0.9.0.
- **Symptom:** the file opens, and edits, without any colour. The log has an `ArgumentError` from
  `TreeSitterWasm.highlight` for each pass. `geex highlight FILE` prints nothing but a VM crash, and
  leaves a crash dump.
- **Cause (verified):** the NIF took the text as a Rust `String`, which has to be UTF-8, so the call itself
  was refused. The highlighter's pass runs in a process of its own, which died without a result.
- **Fix:** the parser takes bytes (`TreeSitterWasm.parse/3`), and tree-sitter reads past the ones it
  can't decode. `geex highlight` prints each as `�`, as the editor draws it: `IO.write/1` refuses them
  too. The preview had its own fix, which stays (BUG-16).

---

## BUG-58 — Started in a folder that has been deleted, geex ends with the VM's own error  ✅ FIXED (2026-12-12)

- **Status:** fixed 2026-12-12 (verification in testing.md). Found the same day, starting the installed
  program in odd ways. Seldom: the folder you are in was deleted, or a branch without it was checked out.
  In every release so far.
- **Symptom:** `geex` printed `Invalid current directory or invalid filename mode: loader cannot read
  current directory` and `Runtime terminating during boot`, left a crash dump in the state directory,
  and exited 1.
- **Cause (seen):** the VM's own loader refuses to start there, before any of geex's code runs.
- **Fix:** the launcher asks where it is first. It says that the folder was deleted, and to `cd` to
  another or, if it was made again, to the same one, and exits 1. `geex self` still works there.
- **Ruled out:** going by `pwd -P`'s exit status. dash and busybox print nothing and answer 0. And going
  by whether `$PWD` is there: in bash it names the folder that was made again, which isn't the one the
  shell is in.

---

## BUG-57 — One folder that can't be read stops the tree following the whole project  ✅ FIXED (2026-12-12)

- **Status:** fixed 2026-12-12 (verification in testing.md). Found the same day, starting the installed
  program in odd ways. A database container's data folder, owned by another user, was enough, whether git
  ignores it or not. In every release so far.
- **Symptom:** a file made outside geex didn't show in the tree by itself: not within six seconds, where it
  takes 0.16 in a project without such a folder. `Alt+F` and `Alt+T` read the tree again and showed it.
  Only the log said so: `geex tree: the file watch keeps stopping; new files show on Alt+F`.
- **Cause (verified):** `Geex.Tree.Watcher` names each folder to one `inotifywait`, the root's own
  subfolders among them, and `inotifywait` exits at the first it can't watch (`Couldn't watch …/pgdata:
  Permission denied`). It was started again with the same folders, and given up on the third time.
- **Fix:** a folder you may not read is left out, wherever it comes from: a read of the tree, one made
  while geex runs, one shut since, the top of a tree too big to watch whole. git can't list what is in it
  either, so the tree has nothing to show of it.
- **Not touched:** the watch on open files has an `inotifywait` for each folder, so one that fails takes
  no other with it.

---

## BUG-56 — Started on a file it can't read, geex takes no key, not even to quit  ✅ FIXED (2026-12-12)

- **Status:** fixed 2026-12-12 (verification in testing.md). Found the same day, looking into BUG-55. In
  every release up to 0.9.0.
- **Symptom:** `geex FILE`, where you may not read the file, shows the tree, "no file (Alt+F opens one)"
  and "[no buffer]". `Alt+F`, `Alt+M`, `Ctrl-X`, `Ctrl-Q` and `Ctrl-C` then do nothing, and neither the
  screen nor the log says why. A click on another file in the tree opens it and gives the keys back;
  otherwise geex has to be killed from outside. The same while a start waits for a slow file (BUG-55).
- **Cause (verified):** nothing opened, so there was no active buffer (`Geex.open_paths/1` started a
  scratch one only when no file was named), and `Geex.Loop`'s `source_key/2` dropped every key when it
  had no text to act on, the ones that need none included.
- **Fix:** three parts. With no text, the keys that need none do what they do from the tree: quitting,
  the command line, the finder, searching the project, showing the tree and the edits. A start that
  opened nothing shows a scratch buffer. And the status line names each file that didn't open and says
  why in words ("couldn't open secret.txt: permission denied"), as does opening one from inside, which
  showed `{:load_error, :eacces}`; the log has it too.
- **After a review, the same day:** what a buffer says as it opens, that its unsaved edits are back for
  one, could take the place of the file that didn't open, or the other way around. The file is said first
  now, and the rest at the next key. And a long path gives way at its start, so that the reason stays on
  the line.
- **Found with it:** a file that can't even be looked at, in a folder you may not enter or a link that
  leads to itself, opened as an empty buffer, as a new file does. It is now refused the same way. A
  folder in the path that isn't there yet, or the file itself, still opens as a new file.

---

## BUG-55 — One file that takes over five seconds to open keeps the others from opening  ✅ FIXED (2026-12-12)

- **Status:** fixed 2026-12-12 (verification in testing.md). Found the same day, checking the deploy of
  `a298bd9`. Far off in practice: on a fast disk it takes a history of about 100,000 edits in one file
  (each typed character is one, and nothing shortens a history by itself), or a file of well over a
  gigabyte. A slow disk gets there sooner. Version 0.9.0 got there with 5,000 edits in a 900 KB file,
  and ended with a VM crash.
- **Symptom:** in a project whose last session holds such a file, `geex` brought back that file alone,
  without the other tabs and panes, and `geex one.txt big.ex two.txt` showed two of the three, not the
  first. Nothing was drawn until the file was read. The log said `couldn't open what it was started on:
  {:timeout, …`. The kept session wasn't written over, so a start that was quick enough brought it back.
- **Cause (verified):** the start asked `Geex.Session.open_file/1` for each file, a call with the default
  limit of five seconds, and the session starts the buffer before it answers: `Geex.Buffer` reads the
  file and replays its ledger first. The exit left `Geex.open_paths/1` in the middle of its files, before
  the loop was handed the tabs or the panes. The session went on with the slow file, and made it the
  active one when it was ready.
- **Fix:** the start has each buffer read its own file before it asks the session for any, for as long as
  that takes, so the session, which every key and frame asks, only finds them
  ([ADR-0035](adr/0035-the-loop-never-waits.md)'s amendment). The empty pane says "opening big.ex…"
  meanwhile and the keys that need no text work. Another file asked for then is refused at once, with
  the reason, and a quit takes two seconds at most.
- **After a review, the same day:** renaming, deleting or making a file, and replacing across files, are
  refused in the same way while a start reads its files: each would have waited for the slow one, and the
  start for it. "opening …" shows from before the first look at the disk, which can take as long as a
  read. And a session process that ends and begins anew meanwhile doesn't end the start.
- **What remains:** opened from inside (`Alt+F`), such a file still holds the editor until it is read
  (roadmap item 9).
- **Ruled out:** catching each file's failure on its own, which this entry recommended at first. The next
  file waits behind the slow one, and with a file of 12 seconds it ran out of its own five.

---

## BUG-54 — Replacing many matches on one long line takes minutes  ✅ FIXED (2026-12-12)

- **Status:** fixed 2026-12-12 (verification in testing.md). Found looking for what else goes along a
  long line, after BUG-53. In every release with `replace` (0.8.0 on).
- **Symptom:** `replace` in a minified file, 57,000 matches on its one line of 2 MB, says nothing for
  98 s and then asks. Typing goes on meanwhile. A line of 280 KB with 8,000 takes 1.4 s.
- **Cause (verified):** what is kept before each match was counted off from the line's start, so the
  time grew with the matches times the line.
- **Fix:** the line's characters are walked once, each match found from where the one before it ended:
  0.6 s for those 57,000.
- **Ruled out:** cutting the line at each match with `String.split_at/2`. In Elixir 1.20 it reads on to
  the end of the ASCII before it cuts, so that took 35 s.

---

## BUG-53 — One accent in a very long line makes each key there slow  ✅ FIXED (2026-12-12)

- **Status:** fixed 2026-12-12 (verification in testing.md). What BUG-12's and BUG-13's fixes left,
  found timing BUG-50's. In every release.
- **Symptom:** a line of 2 MB with one character that isn't ASCII, the © of a minified file's banner
  for one: each key after it takes 0.25 to 0.4 s, where a line without it takes 0.02. `Alt+\` takes
  0.3 s more, however near the bracket. And on any line as long, `Alt+O`, `Alt+U` and `Alt+8` take 0.4
  s when the cursor is in a word of over 1,000 characters, an image written into the text for one.
- **Cause (verified):** a line was measured by its bytes only as far as its first other character, and a
  character at a time from there, three times a frame. `Alt+\` read the 800 KB before the cursor and
  then looked for the bracket. A motion that ran out of the 1,024 characters it reads had the whole
  line read.
- **Fix:** the ASCII in a line is measured by its bytes wherever it is, `Alt+\` reads back 4 KB at a
  time, and a motion reads 64 times as much before it reads it all
  ([ADR-0035](adr/0035-the-loop-never-waits.md)'s amendment).
- **What remains:** a line dense with other characters is still walked. At 2 MB a key takes about 0.1
  s with two accents every 37 characters, and over a second in Japanese, where 200 KB take 0.07. A
  word that is the whole line costs what it did.

---

## BUG-52 — A change of thousands of hunks is slow in a file whose lines alternate between writers  ✅ FIXED (2026-12-12)

- **Status:** fixed 2026-12-12 (verification in testing.md). Found the same day, timing BUG-51's fix. In
  every release, behind BUG-51.
- **Symptom:** a rewrite of every other line of an 8,000-line file is taken in at once, but taking it
  back holds the editor 0.5 s, and 3.6 s for twice the lines. So does taking in the next such rewrite.
- **Cause (verified):** `Geex.Blame` was a list of runs of lines, read from the top. After the first
  rewrite there is a run for each line, and every command of the next walked and copied all the runs
  above its own.
- **Fix:** a blame is open at the line the last command changed, the runs above it nearest first and
  the runs below, so a command costs the runs between its line and the last one's
  ([ADR-0058](adr/0058-the-document-in-pieces-undo-from-a-kept-state.md)'s sixth amendment). Those
  two take 0.1 and 0.4 s.

---

## BUG-51 — Taking in a big outside rewrite stalls the editor, and taking it back fails  ✅ FIXED (2026-12-12)

- **Status:** fixed 2026-12-12 (verification in testing.md). Found timing an undo that had run out of
  its 5 s on a starved machine. In every release: it came with the line diff of
  [ADR-0032](adr/0032-listener-first-agent-integration.md)'s step a.
- **Symptom:** a formatter, a script or an agent changes thousands of lines of a file open in geex.
  `Alt+D` then holds the editor 6.3 s for 2,000 lines changed of 4,000, and more than 10 for 4,000 of
  8,000. A save of such a file and opening one that changed while geex was closed wait as long.
  `revert-call` of the change says "couldn't find that change in the history" after 5 s.
- **Cause (verified):** the diff was `List.myers_difference/2`, the shortest way from one text to the
  other, whose time grows with the square of the lines that differ: 0.1 s for 500 lines, 10 for
  4,000, 30 for 8,000. A revert makes several, and the editor waits 5 s for it. Less of it: each
  hunk's place was counted from the top of the file, each of your changes was compared with every
  one of theirs, and the merged file was put together again for each.
- **Fix:** `Geex.Edit.LineMatch`: still the shortest way for a change of up to 200 lines; for a bigger
  one the lines that occur once on each side are matched first, and then what is between them
  ([ADR-0035](adr/0035-the-loop-never-waits.md)'s amendment). The rest is one pass. `Alt+D` takes 0.1
  s for those 2,000 lines and 0.2 for 4,000, and a revert of either works. A real change in another
  repository's history, 90 s before, takes 0.2.

---

## BUG-50 — A quote typed at the end of a long line full of strings stalls the editor  ✅ FIXED (2026-12-12)

- **Status:** fixed 2026-12-12 (verification in testing.md). Found moving the tests' last cost checks
  off the clock ([ADR-0057](adr/0057-time-count-work-not-the-clock.md)'s amendment): this one kept
  the quickest of three presses, and only the first does the work. Since 0.5.0, which closes a quote
  as you type it.
- **Symptom:** near the end of a line of 2 MB of minified JSON, each `"`, `'` or `` ` `` typed where
  a string could start (after a comma, a colon or a space) waits 0.2 s for geex to read the line,
  and 0.5 s where the line has accented letters.
- **Cause (verified):** a quote gets its closer only outside a string, so geex reads the line before
  the cursor for strings. That made a list of every quote and backslash in it, 800,000 here, or of
  every character in a line that isn't ASCII, and then went through the list.
- **Fix:** one pass over the line's bytes that keeps nothing: 17 ms, and 52 with the accents, 28 of
  them finding where in the line the cursor is. A quote right before a combining mark, one character
  on screen, now counts as the quote it is.

---

## BUG-49 — A file opened just after its buffer ended doesn't open; a highlighter ending then takes the key loop down  ✅ FIXED (2026-12-12)

- **Status:** fixed 2026-12-12 (verification in testing.md). Found by a review of the key loop, which
  read it and then made the moment happen. Pre-existing; never seen in use.
- **Symptom:** a file whose buffer's process ended a moment before doesn't open: another tab stays,
  with no word why, and the next try works. And a file's highlighter ending just as the loop takes
  the file up takes the loop down with it.
- **Cause (verified):** `Registry.lookup/2` answers with what its table holds, and the registry takes
  an ended process out when it hears of the end, a moment later, longer on a busy machine. geex
  took the ended process for the file's buffer, and the same for its highlighter and its preview.
  The loop then asked that highlighter for its passes without expecting it gone.
- **Fix:** all three ask `Registry.whereis_name/1`, which answers only with a process that runs
  (`Geex.BufferSupervisor.running/1`), and the loop takes a highlighter that ends meanwhile as none.

---

## BUG-48 — geex stays running behind an empty terminal when its editor keeps failing  ✅ FIXED (2026-12-12)

- **Status:** fixed 2026-12-12 ([ADR-0036](adr/0036-installed-binary.md)'s amendment; verification in
  testing.md). Found looking at what BUG-47 left on screen. Pre-existing since the installed program.
- **Symptom (seen live, in the installed 0.9.0 and under `mix run`):** when something takes the key
  loop down each time it starts, the screen goes blank within a few milliseconds and stays so. Nothing
  says what happened, no key does anything, and only Ctrl-C gets the shell back.
- **Cause (verified):** after the fourth failure in 5 s the supervisor stops everything, which puts the
  terminal back, and ends. The process that started it was waiting for a quit and nothing else. It is
  OTP's own for starting an application, which traps exits, so the supervisor's end didn't take it
  along. `Geex.run/1` slept forever.
- **Fix:** both wait for that end as well. geex then says that it stopped, where its log is and that
  unsaved text is kept, and exits with status 1.

---

## BUG-47 — A damaged line in a file's history keeps the file from opening  ✅ FIXED (2026-12-12)

- **Status:** fixed 2026-12-12 ([ADR-0033](adr/0033-durable-ledger.md)'s amendment; verification in
  testing.md). Found by a review of the document core, which put damaged ledgers to it. Pre-existing
  since the ledger was built.
- **Symptom (seen live):** geex keeps a file's history in its ledger, one JSON entry a line. With a
  value of the wrong type in one of them, the file doesn't open: no tab, and no word why. With an
  agent's session that isn't a string it opens, and geex goes down as it draws that line's author.
- **Cause (verified):** `Geex.Ledger.Codec.decode/1` refused what it didn't recognize and let the
  rest through as it came. Some of it raised there, as a number for a reconcile stamp does, in the
  buffer's start, so there was no buffer. Some raised further on: a stamp with no group in the
  history, and the agent's session in the status line.
- **Fix:** the decoder checks the type of every value. A line it wouldn't have written is an error,
  where replay stops as it does at any damage: the history up to there is kept, and the original set
  aside.
- **Who could meet it:** someone whose disk damaged a ledger, or who edited one. geex writes no such
  line: the 65,689 in the maintainer's 35 ledgers decode to what they did.

---

## BUG-46 — An edit on a line before the first changes the last, or doubles the text  ✅ FIXED (2026-12-12)

- **Status:** fixed 2026-12-12 (verification in testing.md). Found by a review of the document core.
  Pre-existing since the first edit tools; BUG-39's and ADR-0058's rewrites kept it on purpose, so
  that old ledgers replay the same.
- **Symptom (seen live, over loopback):** the MCP server's `replace` from line -1 to line -1 of three
  lines answers with five: the last line edited, and the whole text again after it. `insert` and
  `delete` on line -1 edit the last line. No key or typed command makes such an edit.
- **Cause (verified):** a row before the first counts from the end, as `Enum.at/2` does. Lines are
  numbered from 0 for an agent, so an off-by-one gives -1. A row past the end is refused, a column
  before the first is too, and this was not.
- **Fix:** the buffer refuses it, alone or in a group, with the same `:row_out_of_range`. The
  commands themselves still take one, because a ledger may have recorded it and must replay to what
  it made (invariant 3).

---

## BUG-45 — A key held down in a big highlighted file falls behind  ✅ FIXED (2026-12-12)

- **Status:** fixed 2026-12-12, the day it was found
  ([ADR-0035](adr/0035-the-loop-never-waits.md)'s amendment; verification in testing.md). Found
  timing real keys in a 100,000-line file, to check what the roadmap says of one. Older than
  BUG-35's fix, which left both causes.
- **Symptom:** in a highlighted file of 900 KB, holding a key down takes 36 ms a frame where a small
  file takes 2, and up to 0.1 s; in one of 3 MB, 147 ms and up to 0.3 s. Typed slowly there, a
  character now and then shows half a second late. geex uses 290 MB for the first file's colours
  and 1.1 GB for the second's.
- **Cause (verified, with a trace of the highlighter's garbage collections and a count of its
  work):** a frame asks the highlighter's process for the colours on screen, and waits for whatever
  it is doing. It kept every coloured span of the file on its heap, so each collection walked them
  all, up to 0.18 s for 1.5 million. And past 32 edits since its last pass, each further one moved
  every span in the file. A pass takes about a second on the first file and four on the second, so
  a held key passes 32 in both, and ordinary typing does in the second.
- **Fix:** the spans are packed in a binary, which no collection walks and no message copies, and
  the edits since a pass are kept as one move (`Geex.Edit.Shift`), however many there are. So
  nothing the highlighter does between passes grows with the file.
- **Found with it:** what was typed while a file's first pass ran put its colours out of line until
  the next pass landed; they are in line now. And each time the loop came to a file that was
  already highlighted, every span was copied into it for an answer it threw away.
- **Ruled out:** the pass itself, which runs in a process of its own, and nothing waits for it.

---

## BUG-44 — Taking back a change the ledger compacted away says it already reads as it did  ✅ FIXED (2026-12-12)

- **Status:** fixed 2026-12-12 (verification in testing.md). Found building undo from a kept state
  (BUG-41). Pre-existing since compaction was built.
- **Symptom:** after `mix geex.ledger compact`, `Alt+R` or `Alt+Shift+R` on a line an agent or an
  outside program wrote before the cut answers "that change already reads as it did before",
  with the line still as they left it.
- **Cause (verified: a compacted ledger reopened, `Buffer.plan_revert/3` on its line):** the
  checkpoint keeps who wrote each line, with the change's id, and not its commands.
  `Geex.Revert.plan/3` looked for them, found none, and compared the text with itself.
- **Fix:** with none of the change's commands in the history the answer is `:not_found`, which the
  editor says as "couldn't find that change in the history".

---

## BUG-43 — A line typed past the right edge of the minibuffer is out of sight  ✅ FIXED (2026-12-11)

- **Status:** fixed 2026-12-11, the day it was found (verification in testing.md). Found by the
  first property over a whole frame (roadmap item 26.4): the cursor was off the screen. Pre-existing
  since the minibuffer was built.
- **Symptom (seen live, 60 columns):** type a command longer than the row in `Alt+M`, or open a
  prompt whose question and pre-filled path don't fit together, and what you type past the edge
  doesn't show. The cursor stays in the last column, wherever you are in the line.
- **Cause (verified):** `Geex.Loop.StatusLine` drew the prompt and the input from column 0 and let
  the screen clip them, and placed the cursor at its column in the whole line. Nothing scrolled the
  row, as `TextPane.paint/12` does a line of text.
- **Fix:** what doesn't fit scrolls: the cursor is in the middle of the row, or nearer its right end
  when the text ends there. So typing shows the end, stepping back shows what is around the cursor,
  and a question too long for the row ends on how to answer it. `Screen.put_grapheme/4` draws a wide
  character cut by the left edge as a blank, as it did one cut by the right.

---

## BUG-42 — A file name in wide characters draws over the editor's text  ✅ FIXED (2026-12-11)

- **Status:** fixed 2026-12-11, the day it was found (verification in testing.md). Found reading
  the drawing code to move it out of `loop.ex` (roadmap item 26.4). Pre-existing since the tree.
- **Symptom (seen live):** a file with a long name in Chinese, Japanese or Korean, or with emoji,
  runs out of the file tree: its row covers the divider and the start of the editor's line beside
  it, which can't be read. In the finder and the palette such a name runs into the folder after
  it, in the edits pane it pushes who wrote the file and the time out of line, and on a tab cut to
  fit its bar a character can lose its right half.
- **Cause (verified):** those rows were cut and padded to a pane's width by graphemes
  (`Loop.palette_clip/2`, `EditsPane.fit/2`, the palette's name column), and a wide one draws in
  two columns. One place had been put right before (the edits pane's who column), by measuring
  afterwards.
- **Fix:** `Geex.Width.clip/2` and `pad/2`, by display columns, wherever the chrome cuts or pads a
  text; the settings view, which measured by columns already, uses them in place of its own.
- **Ruled out:** the file's text, which Paint clips by columns.

---

## BUG-41 — One undo replays every edit the file has recorded, and the key loop waits for it  ✅ FIXED (2026-12-12)

- **Status:** fixed 2026-12-12
  ([ADR-0058](adr/0058-the-document-in-pieces-undo-from-a-kept-state.md), roadmap item 26.7;
  verification in testing.md). Found 2026-12-11 measuring what a tree `Doc` would save.
  Pre-existing since undo was built: ADR-0031 §2 accepted the replay for v1 and named a stack of
  past states as the fix "if profiling ever shows it bites".
- **Symptom:** `Alt+Z` gets slower the more has been typed into the file, in this session or an
  earlier one, and the larger the file is; the editor takes no key meanwhile. After 5,000 typed
  characters one undo takes 32 ms on a 20 KB file and 2.2 s on a 320 KB one. On a 900 KB file it
  passes 5 s: nothing happens on screen, and the undo lands when the buffer gets to it, without
  the cursor moving to it.
- **Cause (verified: timed on a real `Geex.Buffer`, the text typed through `Buffer.dispatch/3`):**
  `History.undo_step/1` rebuilds the document and the blame by replaying the base and every
  remaining command (`Blame.replay/3`), and a command's cost grows with the file's lines (BUG-39):
  about 0.3 ms each on the 900 KB file, with the lists' garbage to collect besides. A history is
  never trimmed by itself: the ledger keeps every command across restarts until
  `mix geex.ledger compact`. The loop calls `Buffer.undo/1` and waits (`Loop.safe_undo/0`); past the
  call's 5 s it catches the exit and changes nothing. `redo` applies one step and is quick.
- **The same cost on opening:** `Buffer.init/1` replays the file's ledger: 5,000 edits take 0.15 s
  on a 20 KB file, 0.6 s on 100 KB, 2.1 s on 320 KB and 6.6 s on 900 KB.
- **Fix, in two parts:** the document in pieces and the blame in runs, so a command costs about the
  same on any file; and the history keeps the document and blame after every 100th command
  (`History.state_after/2`), so an undo replays at most 99, and a revert and a compaction with it.
  After 5,000 edits one undo takes 2 ms on the 900 KB file, and the same after 20,000. It answers
  the loop with the text, not a snapshot.
- **Left:** opening the file still replays every command: 0.14 s for 5,000 edits on the 900 KB
  file, where it took 4.0.
- **Ruled out:** the ledger's decoding (25 ms of a 5,000-edit reopening).

---

## BUG-40 — Each frame measures every line of the file for the horizontal scroll bar  ✅ FIXED (2026-12-11)

- **Status:** fixed 2026-12-11 (ADR-0035's amendment of that day), the rest of it 2026-12-12
  (ADR-0058's third); verification of each in testing.md.
  Found measuring BUG-39's fix. Pre-existing: ADR-0035's first 2026-12-11 amendment noted the
  loop's bookkeeping over the file's lines as left.
- **Symptom:** on a big file every frame takes longer the more lines the file has, whatever the
  screen shows. On `frame_cost_test.exs`'s 900 KB Elixir file a repaint takes about 23 ms and a
  typed character's frame about 40 ms (medians of 21, the machine idle); on a 20 KB file a repaint
  takes about 4 ms.
- **Cause (verified: counted and timed on that file):** `Loop.max_line_width/2`, the widest
  line's display width that sizes the horizontal scroll bar, runs on the whole text for each pane
  on each frame. It lists every newline and every tab (`:binary.matches/2`), builds a span for
  each line and sorts them all by their byte length before measuring the longest: 693,679
  reductions and 10.8 ms (the median of 21), more than half of a repaint's work in the loop
  (about 1.2 million reductions). A split of the same file pays it twice. A mouse event's hit test
  (`ScrollBar.layout/4`) and a scroll's clamp call it too.
- **Worse in Chinese** (found fixing it): the longest lines by their bytes were measured until one
  was shorter in bytes than the widest in columns, and a Chinese line has three bytes for two
  columns, so most lines were: 23 ms of a 50 ms repaint on a 900 KB file.
- **Fix:** the loop keeps each shown file's extent (`Geex.Loop.Extent`) with the buffer's change
  clock (`seq`) and the tab size, so only a change measures the text, once, and without the sort. A
  repaint of the Elixir file takes 7.3 ms, where it took 18.8 the same day, and the Chinese one 7.6.
- **The rest, fixed 2026-12-12** (ADR-0058's third amendment): a typed character's frame still
  measured the whole text once (about 3 ms there, and about 25 in Chinese), and every frame found
  its rows by every newline in it. With the text in pieces a change measures the piece it is in,
  and a frame reads the rows it shows.
- **Ruled out:** the buffer (BUG-38 and BUG-39: about 35,000 reductions for a repaint and
  125,000 for a typed character mid-file) and the highlighter (BUG-35: about 14,000).

---

## BUG-39 — An insert costs the buffer work that grows with the file's lines  ✅ FIXED (2026-12-12)

- **Status:** fixed in two steps (verification of each in testing.md): the walks made fewer on
  2026-12-11, the day it was found (ADR-0035's fourth amendment of that day), and the document in
  pieces on 2026-12-12 ([ADR-0058](adr/0058-the-document-in-pieces-undo-from-a-kept-state.md)).
  Found tracing BUG-35's buffer half. Pre-existing: the buffer's text was a list of lines
  (`Geex.Buffer.Doc`), and an insert walked it.
- **Symptom:** a key on a big file takes longer the more lines the file has, before its frame
  starts. On `frame_cost_test.exs`'s 900 KB Elixir file (23,451 lines) a typed character costs the
  buffer about 350,000 reductions, and the key alone, without its frame, takes 13–16 ms (the
  median of 21, the machine idle).
- **Cause (verified: each piece's reductions counted on that file, a one-character insert
  mid-file):** dispatching the insert costs the buffer about 305,000 reductions, in four walks of
  the list: `Footprint.of/2`'s `Doc.byte_offset/2` sums the sizes of the lines before the edit
  (71,848); `Doc.insert` splits the list there and rebuilds it (82,133); `History.differs?/2` sums
  every line's size to compare with the saved text (70,363); and `Blame.step/4` compares the lines
  before and after (38,237). The rest of a typed character's buffer work is its frame's snapshot
  (BUG-38) and the text a highlight pass reads (`Doc.text/1`, 38,234).
- **The first step:** an edit walked the list once, to its row, and shared the lines after it; a
  Doc keeps its byte size (`Doc.bytes/1`), so `History.differs?/2` compares sizes without a walk.
  On that file a typed character's buffer work, its frame included, went from 348,155 reductions
  to 124,910 mid-file.
- **The fix:** a Doc keeps its text in pieces of up to 64 whole lines, each with its line count, and
  an edit rebuilds the piece it is in; a blame is runs of lines with one writer, and the lines an
  edit changed are found piece by piece. The same work is now about 9,100 reductions, 290 µs of
  dispatch down to 10. `frame_cost_test.exs` bounds it at 20,000, where one walk of every line per
  edit fails, and `doc_walks_test.exs` holds both to the list functions they replaced, on every
  input and however the text is cut.
- **Ruled out:** the highlighter (BUG-35, fixed: its part of a key is about 14,000 reductions).

---

## BUG-38 — Each frame copies the buffer's whole snapshot, twice  ✅ FIXED (2026-12-11)

- **Status:** fixed 2026-12-11, the day it was found (ADR-0035's third 2026-12-11 amendment;
  verification in testing.md). Found measuring BUG-35's fix. Pre-existing.
- **Symptom:** nothing on screen by itself; on a big file each frame spends time copying what it
  doesn't draw. On `frame_cost_test.exs`'s 900 KB Elixir file a repaint takes 46–52 ms, and
  `Session.snapshot/0`, which every frame calls, takes 5.2 ms of it, where the text alone takes
  1 ms (medians of 21, the machine idle).
- **Cause (verified):** the frame calls `Session.snapshot/0`, a call into the Session, which calls
  `Buffer.snapshot/1`. A snapshot holds every line (181,909 words on that file), the blame (46,907)
  and the command history, 229,642 words in all, copied from the buffer to the Session and again
  from the Session to the loop. A copy is work no reduction counts, so `frame_cost_test.exs`
  doesn't see it: a repaint counts about 41,000 reductions in the buffer, most of them joining the
  text. A repaint's calls to the buffer, traced: `:snapshot`, `:status`, `:status`.
- **Also (traced fixing it):** a key read the same snapshot through the Session before acting
  (`source_key/2`), and its edit's dispatch answered with another, so a Down copied two and a
  typed character three: 462,693 and 692,262 words into the loop. Each read joined the text
  again, about 38,000 reductions on that file.
- **Fix:** a key and a frame read a view: `Buffer.view/2`'s text, `seq`, path, dirty and behind,
  and the cursor clamped to the text by the buffer (`Doc.clamp/2`, the rule Session's snapshot
  clamped with); `Session.view/0` for the active buffer. The loop's own edits answer with one
  (`reply: :view`), and the gutter marks and the status line's author take the blame of the rows
  drawn (`Buffer.blame/3`). The buffer joins the text once per change, keeping it with the editor
  it came from. On that file a frame's messages now copy about 6,100 words into the loop (6,900
  for a typed character), nearly all of them the highlighter's spans for the rows shown; a repaint
  takes 23 ms and a typed character 39–43 ms (they took 35.5 and 57–63). `frame_cost_test.exs`
  bounds the loop's words at 20,000, and `frame_reads_test.exs` a split's frame on a 2,000-line
  file at 4,000. `Session.snapshot/0` keeps its answer for the MCP surface.
- **Ruled out:** the highlighter, which took a full snapshot for each pass until BUG-35's fix and
  now reads `Buffer.seq_text/1`.

---

## BUG-37 — The HTTP listener's libraries had published security advisories, and CI only printed them  ✅ FIXED (2026-12-11)

- **Status:** fixed 2026-12-11, the day it was found (verification in testing.md), when `mix
  deps.get` ran under the new toolchain (Elixir 1.20.5, Hex 2.8.0). The same had happened on
  2026-10-19 (bandit 1.11.1, hpax 1.0.3), found then by reading CI's output.
- **Symptom:** `mix deps.get` prints "VULNERABLE!" under four locked packages: bandit 1.13.1
  (eleven high, two medium; among them HTTP/1.1 bodies of 1-byte chunks that multiply memory, a
  huge `Content-Length` or Host port parsed in quadratic time, HTTP/2 flow control and HPACK state
  without bounds, and requests smuggled through chunk extensions), hpax 1.1.0 (three medium),
  plug 1.20.3 (a multipart length limit) and plug_crypto 2.2.0 (a secret key base in a stack
  trace). CI's last run before the fix (48899650672, on 4f5549e) printed all four in its Compile
  step and passed. Older runs' logs couldn't be fetched, so when they first showed isn't known.
- **Cause:** the lock pinned versions from before the fixes, and nothing fails on an advisory:
  `mix deps.get` only prints one, and a run that passes is a log nobody reads. geex's listener
  (127.0.0.1 in every boot but the tests': `/attest`, and MCP under `mix geex.serve`) runs Bandit
  with its defaults, so it speaks HTTP/1.1 and HTTP/2 (h2c with prior knowledge, checked live).
  The parser advisories were reachable by any program that can connect to the port; at worst a
  denial of service, the VM made to spend memory or CPU. Not reachable: the WebSocket ones (geex
  never upgrades a connection), multipart (no `Plug.Parsers`), and the secret key base (geex calls
  Plug.Crypto only for `secure_compare/2`).
- **Fix:** `mix deps.update bandit plug hpax plug_crypto`: bandit 1.16.0, hpax 1.1.1, plug 1.20.5
  and plug_crypto 2.2.1 (telemetry 1.4.3 and websock 0.5.4 came with bandit); `mix.exs`'s
  requirements unchanged. CI runs `mix hex.audit` after the suite, which exits 1 on a locked
  package with an advisory, so the next one fails the run; `/shipshape`'s deps gate runs it too.

---

## BUG-36 — `long_line_loop_test.exs`'s non-ASCII check trips on a busy machine (a clock check)  ✅ FIXED (2026-12-11)

- **Status:** fixed 2026-12-11, the day it was seen (ADR-0057's second 2026-12-11 amendment;
  verification in testing.md). Seen once, in a full run under 8 CPU burners (load about 11)
  checking BUG-27's fix; never on CI or in a plain run. Test only.
- **Symptom:** "non-ASCII files cost what an ASCII one does: French, Japanese" failed with
  `ja.txt: frame 42 ms (ASCII 6)`, against the bound `max(30, 5 × 6)` ms.
- **Cause:** it timed the loop's own frame and key with `:timer.tc` (the best of five), and the
  clock counts the time the test waited for a scheduler (ADR-0057). It was one of the ten test
  files with a clock check (ADR-0057 §7); it still is, for three other tests.
- **Also found:** the check no longer caught the regression it was written for. With
  `Geex.Ascii`'s byte sets left uncompiled (as before 52ecdfc), an unloaded French or Japanese
  frame took 28 ms, under the 30 ms floor. And reductions don't see that regression at all:
  compiling a pattern given as a list is the BIF's work, inside one call (a French frame cost
  1.39 million reductions either way).
- **Fix:** two tests. The work a frame and a typed key cost, in reductions (the loop's and the
  buffer's, `Geex.Cost.reductions/2`, the least of five), under 8 times the ASCII file's: 5.4
  measured, a grapheme costing more than a byte in proportion to the line (linear, measured from
  5 to 40 characters a line). And what the frames did, by a call trace on the loop and the
  buffer: every pattern `:binary`'s `match`, `matches` and `split` were given is compiled, a
  binary, or a list of a few. The uncompiled byte sets fail the second; a walk made quadratic
  fails the first (16.8 times ASCII).

---

## BUG-35 — A typed character's frame waits on work that grows with the file  ✅ FIXED (2026-12-11)

- **Status:** fixed 2026-12-11, the day it was found (ADR-0035's second 2026-12-11 amendment;
  verification in testing.md). Found measuring BUG-32. Pre-existing: the cost was ADR-0022's
  shifted overlay and ADR-0035's index, which grow with the file's spans. The buffer's half is
  BUG-39.
- **Symptom:** on a big highlighted file each typed character's frame takes longer than a repaint
  or a Down, more the bigger the file: on `frame_cost_test.exs`'s 943 KB Elixir file (185,040
  spans), 68–100 ms against 25–44 ms; on its 444 KB TypeScript file (108,007 spans), 48–68 ms
  against 13–20 ms (2026-12-11, the machine idle). ADR-0035's rule is that a key costs the screen.
- **Cause (verified, each process's reductions counted around the call):** inserting a character
  sends the reactor the buffer's change, and it shifts every span of its overlay
  (`shift_overlay/3`, `Span.shift_all/2`). The frame's `Reactor.render/3` then finds no index for
  the shifted overlay's version and builds one (`SpanIndex.build/1`, a sort of every span). The
  loop waits for both, as `render/3` is a call: about 4.2 million reductions in the reactor on
  the Elixir file (the index build alone 2.67 million), about 2.5 million on the TypeScript file,
  where a repaint's look-up costs 1–2 thousand. The buffer's insert also grows with the file:
  about 450,000 reductions on the 943 KB file and 186,000 on the 444 KB one (cause not traced).
- **Fix:** the edit is kept and applied at look-up time (`Geex.Highlight.Optimistic`). The
  overlay a frame paints is the last pass, indexed once in the pass's own process, and the edits
  made since it. A frame looks its window up in the pass's index, widened by the bytes the edits
  added and removed, and shifts only the spans found. A pass that lands rebases the overlay,
  keeping the edits made after its text; past 32 edits the oldest is applied to every span. A pass
  reads `Buffer.seq_text/1`, not a full snapshot. On `frame_cost_test.exs`'s 900 KB Elixir file, a
  typed character now costs the highlighter about 14,000 reductions, and its frame takes 57 ms
  once the highlighter has caught up, against a repaint's 46 ms (it took 103 ms). The test bounds
  the highlighter's work, the words copied into it, and the buffer's work apart. The buffer's
  per-byte cost, traced, is BUG-39.
- **Ruled out:** the loop's own work (about the same for a repaint, a Down and a typed character:
  1.1–1.2 million reductions); the renderer (it runs after the frame, not inside it).

---

## BUG-34 — A file watch whose `inotifywait` exits at start is dead, and nothing says so  ✅ FIXED (2026-12-11)

- **Status:** fixed 2026-12-11, the day it was found (ADR-0034's and ADR-0041's 2026-12-11 BUG-34
  amendments; verification in testing.md). Found while fixing BUG-30. It had been there since geex
  first used the `file_system` library, and BUG-30's fix removed its common cause.
- **Symptom:** none on screen. A watch that couldn't start saw no change. A file made in the tree's
  folders didn't show until `Alt+T`, and an outside write to an open file went unnoticed for the
  rest of the session. The log said nothing about it.
- **Cause (verified):** the library runs each watch as
  `/bin/sh -c "inotifywait … & PID=$!; read a; kill -KILL $PID"`. When `inotifywait` exits on its
  own (a folder that isn't there when it starts, the kernel's limit on inotify watches or
  instances), the shell is still waiting in `read` on the port's stdin, which only the VM
  closes. The port stays open, so no `exit_status` reaches the backend and no `:stop` reaches
  the worker's subscribers. Probe (2026-12-11, `file_system` 1.1.1, dash): a worker started on a
  missing folder had its shell alive and its `inotifywait` a zombie after 1.5 s, worker and
  backend alive, and no `:stop` after 2.5 s. So `Geex.Tree.Watcher`'s `:stop` handler (ask for a
  read, retry twice; ADR-0034 §5) and `Geex.Reconcile`'s (drop the watch so the next open
  watches again) never run for it: before BUG-30's fix, a file opened in a missing folder left
  Reconcile holding a dead watch on that folder, so creating the folder never brought a watch.
- **Triggers left after BUG-30's fix:** a folder removed between the watcher's check and
  `inotifywait`'s start, and the inotify limits (`fs.inotify.max_user_watches`,
  `max_user_instances`, 128 by default, shared by every program the user runs).
- **Fix:** on Linux, geex runs `inotifywait` itself (`Geex.Watch`), with the library's arguments
  and parser. Its shell waits for `inotifywait` and exits with it, so the port's exit tells the
  watch's owner `:stop`, and the watchers' handlers run: the tree retries twice and then logs a
  warning, Reconcile drops the watch for the next open and logs, and the installed packages'
  watcher, which ignored `:stop` before, now drops the watch and logs. A second process reads the
  stdin and KILLs the shell's process group when the VM's end closes, so a VM that dies, however
  it dies, still leaves no watcher behind. The owner is the caller from the start, so a watch that
  ends at once can't slip past a later subscription. Also found: the library's worker outlives its
  backend, so each `:stop` would have left an idle process behind; a `Geex.Watch` ends with its
  `inotifywait`.
- **What that left, fixed later the same day** (ADR-0034's last amendment): the reader KILLed alone
  left the shell and `inotifywait` behind, so a second process now guards the first;
  `FILESYSTEM_FSINOTIFY_EXECUTABLE_FILE` names the `inotifywait` again, as it does for the library;
  and the installed packages' test waits for its watch by installing until one is noticed, not for
  300 ms.

---

## BUG-33 — Showing the edits pane moves some file panes' text and not others  ✅ FIXED (2026-12-11)

- **Status:** fixed 2026-12-11, the same day, by the rule the maintainer chose (rule 2 below):
  a pane that changes size keeps its text, and the wheel's scroll survives a resize (ADR-0039's
  2026-12-11 amendment; verification in testing.md). Reported by the maintainer, coding in two
  panes side by side: "the file on the left tends to not be pushed up … but on the right file we
  always push the text up." Reproduced the same day (dogfood: tmux at 120×40, two panes side by
  side, an edits pane of 9 rows). Neither the side nor which pane is current decided it; each
  pane's cursor did.
- **Symptom:** `Alt+E` shortens every file pane by the same rows, but a pane whose cursor sits near
  its bottom is pushed up by as much as the edits pane's height, while the others stay where they
  were. A pane scrolled away from its cursor with the wheel jumps back to its cursor instead.
- **Cause (verified; the code's rule):** each pane's scroll comes from `Geex.Loop.scroll_for/4`
  with `@scrolloff` 3 (`draw_pane/6`): a pane scrolls only when its cursor would come within 3
  rows of its bottom edge, and then just far enough to keep it 3 rows up. Moving down with the
  arrow keys leaves the cursor riding that margin, so the pane you moved down through is pushed by
  the whole height the edits pane takes; a pane whose cursor is higher stays. The wheel's scroll
  is kept only while the pane keeps its size (`tab.hold` holds `{rect.w, rect.h}`, ADR-0039), so
  any resize drops it and the view goes back to the cursor. Lowering the edits pane scrolls
  nothing back: a pushed pane's cursor is mid-pane then, and the next `Alt+E` moves nothing, so the
  same pane moves some times and not others.
- **Reproduced (2026-12-11; each pane's top line before → after `Alt+E`):**
  - A: right cursor moved down to line 51, left on line 11, left current: right 18 → 27, left 1 → 1.
  - B: left moved down to line 61, right on line 41, right current: left 28 → 37, right 27 → 27.
  - D: right moved down to line 51 and current, left on line 11: right 18 → 27, left 1 → 1.
  - C: left wheeled to line 100, its cursor on line 61: left 100 → 58.

  Any change in a pane's height does the same: a split, a dragged divider, a terminal resize.
- **The decision:** what a pane's text does when the pane gets shorter. (1) It stays put, and a
  cursor the edits pane would cover moves up into the rows left (vim's `splitkeep=screen`). (2)
  It stays put, and a covered cursor stays where it is, out of view until it moves, as the wheel's
  hold already allowed (`splitkeep=topline`). (3) Every pane moves together, keeping its bottom
  line. The maintainer chose (2), with the wheel's scroll surviving a resize.
- **Fix:** each tab records the cursor and the pane's size it was last drawn at (`drawn`,
  `Geex.Loop.Panes`). A frame that finds the pane's size changed and its cursor where it was keeps
  the scroll and holds it (`hold`, `Geex.Loop.held?/3`), and the hold is now kept while the cursor
  stays, whatever the size. A cursor that moves, or a key that acts on the text, follows again. A
  split's new pane starts as a new view (`Panes.split/2`), so it opens on its cursor.
- **Ruled out:** the layout (the edits pane is one band under the editor, so every pane loses the
  same rows: `Geex.Layout.resolve/3`), the pane's side (A, B), and which pane is current (A, D).

---

## BUG-32 — `frame_cost_test.exs`'s 150 ms clock bounds trip when the machine is busy  ✅ FIXED (2026-12-11)

- **Status:** fixed 2026-12-11: the test counts reductions, not milliseconds (ADR-0057's and
  ADR-0035's 2026-12-11 amendments; verification in testing.md). Measuring the split found
  BUG-35. Test only; never seen on CI. "A key and its frame on a big highlighted file
  cost the screen, not the file" failed once in a full local run on 2026-12-11, while ADR-0057 was
  being checked: that run took 85 s against the day's other runs' 59–61 s, and the test passed
  alone straight after (3.2 s). Which assertion failed wasn't kept: the run's output was cut to
  its summary line. The test's other assertions are deterministic or wait 30 s for the
  highlighter, so most likely one of its three clock bounds. Those bounds failed before, in
  geex-verifier's loaded runs of 2026-11-23: typing at 188 and 199 ms at a load of about 35 on 8
  cores, and at 157 and 167 ms under 8 CPU burners (testing.md, that day's clickable-output
  entries). Seen again 2026-12-11 at 16:14, in the first full run of BUG-30's gates, this time
  with its message: `typing: 179.945 ms (bound 150 ms)`. The two full runs after it failed it too
  (typing 201.6 and 181.1 ms), each run taking 84–91 s against the day's usual 58–61 s. Run
  alone, the test failed twice in 6.0 s (typing 208.7 and 189.7 ms); with BUG-30's changes
  stashed it passed twice in 2.2 s, and with them back it passed three times in 2.2–2.5 s, then
  two full runs passed in 60 s. The same code was slow and then fast minutes apart (16:14–16:22):
  the machine was slow for a while, which WSL's load average (1.3–1.6) doesn't show, as it doesn't
  count the host's own work; CPU pressure's 300 s average was 3.6%, then falling.
- **Symptom:** `ms < @bound_ms` (150) fails for a repaint, a key or typing.
- **Cause (seen under load 2026-11-23; inferred for 2026-12-11):** each bound times the least of
  five runs by the wall clock, which counts waiting for a scheduler as well as work (BUG-31's
  mechanism, reproduced there). Unloaded, a frame costs about 45 ms (the test's comment, measured
  2026-11-23), so 150 ms leaves about three times the work.
- **Fix:** the split, measured (each process's reductions around the call): a frame's own work
  is the test process's, about 1.2 million reductions on the Elixir file; it waits for the
  highlighter's look-up (1–2 thousand) and the buffer (40–90 thousand); and a typed character's
  frame also waits for about 4 million in the highlighter (BUG-35). The test now counts, the
  least of five runs, the loop's work (bound 3 million; 2 million on the TypeScript file), the
  highlighter's look-up for a repaint and a Down (20,000), and a typed character's wait in the
  highlighter and the buffer (a ratchet: 12 million and 7 million), with `Geex.Cost.reductions/2`.
  Two regressions the clock never caught now fail it: every span taken from the highlighter, and
  a look-up widened by a long declaration. Its Elixir file is fixed at 900 KB (loop.ex copied
  and cut), as loop.ex had grown it from 420 KB to 943 KB.
- **Ruled out:** the change being checked when it failed: it touched three other tests, a test
  helper and docs, not this test or the code it runs, and the next two full runs were green.

---

## BUG-31 — Flaky: a timing check on a long line's insert failed CI on a commit that only changed an image  ✅ FIXED (2026-12-11)

- **Status:** **FIXED** 2026-12-11: the check counts the insert's reductions, not its wall-clock
  time. Was open from 2026-11-19, when CI first failed it on `9d4e496`, unrecorded; again on
  2026-12-08 on `e9d02d8` (the README's new logo, no code), while `50e4757`, the same code, had
  passed minutes before. Found 2026-12-11 by `/orient`: the session that pushed `e9d02d8` ended
  while that CI run was still going, so main stayed red for three days. Test only: the check
  came with `9c718bd` (2026-11-12).
- **Symptom:** `test/geex/buffer/doc_split_test.exs`, "a long ASCII line is cut by its bytes: an
  insert near its end is fast", failed on GitHub's runner, both times `20 ms` against
  `assert ms < 20`, the least of three runs (seeds 8015 and 171835, `max_cases: 8`). Here the
  insert takes about 1 ms.
- **Verified cause (reproduced):** the check timed the insert by the wall clock, which counts the
  time the test process waits for a scheduler as well as the work it does. The insert is about
  8,000 reductions: a native scan of the 2.1 MB line for a byte that isn't ASCII
  (`Geex.Ascii.prefix?/2`) and one copy. On one scheduler
  (`ERL_FLAGS="+S 1:1"`) with busy processes beside it, the old measure went from 1 ms idle to
  65 ms with 20 busy processes and 342 ms with 100, while the insert's reductions stayed at about
  7,980. On CI, the suite's other async cases are those processes.
- **Fix:** the test counts the insert's reductions (`Process.info(self(), :reductions)` before and
  after) and holds them under 500,000. The byte cut costs about 8,000 (OTP 28), walking the line
  with `String.split_at/2` about 6.3 million, an Elixir loop over its bytes at least one a byte.
  With the cut forced onto the walk (a mutation, reverted), the test fails at 7,002,145.
- **The rest of the class (ADR-0057, later the same day):** BUG-31's fix touched one test, when
  twelve other test files held wall-clock checks (`:timer.tc`), and any whose
  bound is tight against its work can fail the same way under load. They have: of the nine
  failed CI runs since CI began (2026-10-19, 117 runs), four were wall-clock checks: this one
  twice, `long_lines_test.exs` with `long_line_loop_test.exs` on 2026-11-12 (`Alt+\`, 112 ms and
  62 ms; the bound raised to 250 in `8864273`), and `invalid_bytes_test.exs` on 2026-11-13
  (313 ms against 300; made relative in `30bccc8`). The nearest twins: `invalid_bytes_test.exs`
  times a `Doc.insert` on a 2 MB line against 20 ms too, and `long_lines_test.exs`'s `fast/2`
  times BUG-12's 2 MB-line operations the same way (the least of three, bound 50 ms, 250 for the
  bracket match). ADR-0057 makes counting work the rule: both twins count reductions now
  (`Geex.Cost`), and the eleven files still holding a clock check move when next touched.

---

## BUG-30 — `inotifywait`'s errors are written to the terminal, under the renderer, and scramble the screen  ✅ FIXED (2026-12-11)

- **Status:** fixed 2026-12-11, both parts (ADR-0034's 2026-12-11 amendment; verification in
  testing.md). The fix found a third message on the same path, the library shell's own
  `kill: No such process` when a watch ends after `inotifywait` has exited, and a watch that dies
  unreported (BUG-34). Seen 2026-12-08 by the maintainer, opening a file whose folder doesn't exist
  (`Geex.run("some/file.ts")` from `~/geex`, so `/home/oof/geex/some/file.ts`). Predates
  `typescript-backgrounds`: reproduced the same day with the installed 0.8.0
  (`geex <scratch>/nodir/file.ts`, scratch XDG dirs, tmux): both messages below landed on the
  screen.
- **Symptom:** "No files specified to watch!" and "Couldn't watch <dir>: No such file or
  directory" appear in the frame, and the bottom of the screen is scrambled from then on: rows
  shifted, stale fragments of the edits pane and the status line left behind. Geex's cell diff
  believes the cells hold what it drew, so it doesn't repaint them. The terminal no longer
  belongs to the renderer (CLAUDE.md invariant 4).
- **Cause (verified):** two parts.
  1. `file_system` 1.1.1's inotify backend starts `inotifywait` through
     `Port.open({:spawn_executable, ~c"/bin/sh"}, …)` with no stderr option
     (`deps/file_system/lib/file_system/backends/fs_inotify.ex`, `init/1`). The child inherits
     the VM's stderr, which in the TUI is the terminal. No other child geex starts does this:
     every `System.cmd`/`Port.open` in `lib/` sends stderr to stdout, a file or `/dev/null`.
  2. Geex starts watches on a folder that isn't there. `Geex.Tree.Watcher`'s `watch_dirs/2` drops
     the missing root in its `Geex.Disk.dir?/1` filter and returns `{:ok, []}`, so `restart/2`
     starts `inotifywait` with no folder ("No files specified to watch!"). `Geex.Reconcile`'s
     `start_watcher/2` watches the open file's folder (`dirs: [dir]`) without checking that it
     exists ("Couldn't watch …").
- **Other triggers (not reproduced):** any message `inotifywait` writes does the same, e.g.
  "upper limit on inotify watches reached" on a large tree, or a watched folder removed before
  the watch starts (Tree.Watcher's `:stop` handler already expects that case and retries).
- **Fix:** (a) in the terminal UI, `Geex.redirect_logs_to_file/0` sets
  `config :file_system, :fs_inotify, executable_file:` to `exec 2>>'LOG'; 'INOTIFYWAIT'`
  (`Geex.inotifywait_command/2`). The library puts that into its `sh -c` command, so the shell's
  stderr, and its children's, goes to the log: `inotifywait`'s complaints and the shell's own
  `kill` message. `$!` is still `inotifywait`, so the library's kill still reaches it. That is
  smaller than the wrapper script first recommended, and a wrapper couldn't have caught the
  shell's own message. (b) `Geex.Tree.Watcher` starts no worker when there's nothing to watch,
  and stops the one it had; `Geex.Reconcile` skips an open file's folder that isn't there (a
  debug line each).
- **Ruled out:** the TypeScript background branch (the same on 0.8.0, and the branch touches
  no watcher); the renderer (it draws what it intends; the outside bytes are what it can't see).

---

## BUG-29 — At 100 columns, `Alt+Y`'s descriptions are cut short: four in General, most in Commands  ✅ FIXED (2026-12-11)

- **Status:** fixed 2026-12-11: a cut line ends in "…" (ADR-0040's amendment; verification in
  testing.md). Found 2026-12-07 by ts-verifier's check of ADR-0056 (the TypeScript row's
  description was cut in the live check; shortened there, it fits). Predates that branch.
  Widened 2026-12-11 to the Commands tab (deferred in `50e4757`'s message, filed nowhere).
- **Symptom:** in a 100-column terminal, the descriptions of "Tab size" (76 columns), "Indent
  with" (65), "Trim whitespace" (73) and "Alt+Shift+Q" (78) end mid-word; the rest fit.
- **Also the Commands tab (2026-12-11, drawn with `Settings.draw/5`):** with the whole list
  shown, its name column is 29 wide and its keys column 20, so each description starts at column
  54 with 46 columns left, and 53 of its 86 rows end mid-word ("Move up a line; in a list, up a
  row; in the co"). A search sizes the columns to the rows it leaves: "revert" leaves 60
  columns, and 7 of its 8 rows are still cut.
- **Cause (verified in `Geex.Loop.Settings.draw/5` and `column_widths/2`):** each column is as
  wide as its widest cell, so the label column is 17 ("Compiled grammars") and the value column
  15 ("follow the file"); with the row's one-column inset and the two-space separators, every
  description starts at column 37. The line is clipped at `w - 1`, which leaves a description 63
  columns at 100: the four above are longer.
- **Fix:** `Settings.draw/5` cuts a line that runs past the edge to the last column with "…"
  there: every row, the message and the help line (which stopped at "Esc or Alt+Y clo" at 60
  columns, seen in the live check). A row's padding at the end is trimmed first, so a row that
  fits isn't marked. The descriptions themselves are unchanged, and the columns keep their
  widths: wrapping, or narrowing the name column on a narrow terminal, would show more of each.
- **Ruled out:** the scratch paths of a dogfood run: the path rows are cut to fit (`left_cut`) and
  don't widen the value column.

---

## BUG-27 — Under load, stopping a `!` can KILL it before its TERM lands (exit 137, not 143)  ✅ FIXED (2026-12-11)

- **Status:** fixed 2026-12-11: the TERM waits for the shell's group, and the KILL counts from the
  TERM (ADR-0042's amendment; verification in testing.md). Seen 2026-11-23 while building clickable output: `shell_test.exs`'s "`stop`
  picked in the palette stops it too" failed once in 40 runs of three test files (and one full
  suite run failed once, its output not kept), expecting `{:exit, 143}` and getting
  `{:exit, 137}`. Not caused by that branch: it doesn't touch `Geex.Shell`'s stop.
- **Symptom:** `Ctrl-G` (or `stop`) on a `!` started a moment before, on a loaded machine, ends it
  with KILL instead of TERM: the title says "exit 137", and the command gets no chance to clean up.
- **Seen again** 2026-11-23 by geex-verifier at a LIGHT load (3.6; seed 814068, `+S 2:2`,
  `--max-cases 2`), and not reproduced by replaying that seed ten times nor by 600 direct
  `Shell` start/stop cycles (immediately, and after 50 ms; all 143). A load of 3.6 doesn't fit
  the theory below, so it is unconfirmed: the cause is open.
- **Frequent under CPU load** (geex-verifier, 2026-11-23, 8 CPU burners, load ~14–15): both full
  runs failed it, and `shell_test.exs` alone failed it once in five runs on main 5e3f8b9 and
  once in five on the clickable-output branch. So it is a loaded-machine failure as well as the
  rarer light-load one.
- **Cause (verified 2026-12-11):** the TERM went to a process group that didn't exist yet. The
  VM learns the shell's pid as `erl_child_setup` forks it; the child resets SIGTERM (ignored until
  then), reads its command, `chdir`s and `dup2`s, and calls `setsid()` only just before its `exec`
  (OTP 28.1's `erl_child_setup.c`). A stop right after the start (the tests stop at once) sent
  `kill -s TERM -- -PID` before that: "No such process", hidden by `2>/dev/null`, and the KILL two
  seconds later ended the command. Instrumented, in a full run under 8 CPU burners: 3 of 34 TERMs
  failed "No such process" while `ps` a moment later showed the group (pgid = sid = pid), and each
  was followed by the KILL; a probe of 20 immediate start/stop cycles in that run got 137 once,
  after 2,100 ms, on such a TERM. Under 24 burners with nothing else running, 300 cycles all gave
  143: CPU load alone rarely opens the window. The suspected cause, the TERM's `sh` starting
  later than the grace, is real but smaller: up to 1.4 s against 2 s in that run.
- **Fix:** the stop runs in a process of its own (`Geex.Shell.stopper/4`). While the shell is
  there and its group isn't, the TERM is tried again every 10 ms, 200 times at most; a group that
  exists means the shell takes TERM again (it resets SIGTERM before `setsid()`). The KILL comes
  the grace after the TERM went, unless the runner has ended, and goes to the shell too, which may
  never make its group (stuck before its `exec`).
- **Ruled out:** the clickable-output branch's resolver (it never signals, and the failing test
  never opens a link).

---

## BUG-26 — One `Alt+N` over a project search's results can stat every result line in the key loop  ✅ FIXED (2026-11-23)

- **Status:** **FIXED** 2026-11-23 on the branch `clickable-output` (ADR-0042's amendment of that
  date): a project search's result lines are resolved off the loop as they arrive, and `Alt+N`
  steps by those answers alone. Was open. Found 2026-11-23 by geex-mod, reviewing ADR-0042's proposed amendment of that
  date (clickable output), which would have copied the pattern to `!` output. Not reproduced
  live: read from the code. In **0.7.0** and every build since ADR-0053's project search.
- **Symptom (expected):** with a project search's results in the output pane, one `Alt+N` stats a
  file for each line it passes, in the key loop; on a disk that stalls (a network mount), one stat
  that never returns leaves no key working, against ADR-0035.
- **Verified cause (code reading):** `next_result/1` (`lib/geex/loop.ex`, "Alt+N: the next result
  line") tries up to every line of the pane, calling `result_target/1` on each, and
  `result_target/1` calls `Geex.Disk.regular?/1` for each reading of the line until one is a file.
  `Geex.Disk` keeps a hung call off OTP's file server, but a `:raw` call that hangs still holds the
  process that made it (its moduledoc), here the loop. So one keypress costs up to (lines × readings)
  stats in the loop, unbounded on a stalled mount.
- **Recommended fix:** resolve each output line's location off the loop as the lines arrive, the
  tree's reader the model (ADR-0035), so `Alt+N`, Enter and a click are lookups. ADR-0042's
  2026-11-23 amendment (proposed) decides that for `!` output and project search alike; the
  clickable-output build fixes this with it.
- **Ruled out:** Enter's `open_location/2` and opening a result also stat in the loop, but once per
  keypress for the one file opened, as opening any file does; not this bug's growth with the
  output's length.

---

## BUG-25 — Dot folders are missing from the tree outside a git work tree  ✅ FIXED (2026-11-22)

- **Status:** **FIXED** 2026-11-22 on the branch `tree-links` (ADR-0034's amendment of that date):
  dot folders listed and watched, never `.git`, `.hg` or `.svn`. Reported by the maintainer
  2026-11-22; by design since ADR-0034 §5 (the tree's first build), then unwanted. In **0.7.0** and
  every build before the fix.
- **Symptom:** a folder whose name starts with a dot (`.github/`, `.config/`, `.aws/`) isn't in
  the tree when geex's root isn't inside a git work tree. Dotfiles (`.gitignore`) show. Inside a
  git work tree they show, unless git ignores them.
- **Verified cause:** `Geex.Tree.entries/2` (the walk used when `git ls-files` fails) drops every
  directory whose name starts with `.` ("skipping dot-directories" in the module doc), and
  `Geex.Tree.Watcher.new_dirs/2` doesn't watch them either. Reproduced 2026-11-22: a scratch
  directory listed `.gitignore`, `a.txt`, `real_dir/r.txt`, without `.github/ci.yml` or
  `.hidden_untracked/h.txt`; with `.git` present, both were listed.
- **Recommended fix:** show dot folders in the walk, except a version control directory (`.git`,
  `.hg`, `.svn`), and watch them too; ADR-0034 §5 amended. A dot folder can be large (`~/.cache`,
  `~/.npm` under a home-like root), so whether its contents are listed up front or when opened is
  the maintainer's call, with BUG-24's symlinked folders.
- **Ruled out:** git mode: tracked and untracked-but-not-ignored dot folders are listed; an
  ignored one (`.ignored/` in `.gitignore`) isn't, which is git's rule, not this bug.

---

## BUG-24 — Symlinked folders never show in the tree; outside git, no symlink does  ✅ FIXED (2026-11-22)

- **Status:** **FIXED** 2026-11-22 on the branch `tree-links` (ADR-0034's amendment of that date):
  a link to a file is a file; a link to a folder is a folder marked `↗`, listed when opened (the
  maintainer's choice), a link inside it a link again. Reported by the maintainer 2026-11-22. In
  **0.7.0** and every build before the fix, since the tree's first (ADR-0034 §5).
- **Symptom:** a symlink to a folder (`link_to_dir -> real_dir`, `~/.aws -> /mnt/c/…`) is missing
  from the tree, inside a git work tree or not. Outside a git work tree a symlink to a *file* is
  missing too (inside one it shows).
- **Verified cause:** inside a work tree, `git ls-files` lists a symlink as one entry (git stores
  the link, not what it points to), and `Geex.Tree.git_files/1` keeps only entries that are
  regular files (`Geex.Disk.regular?/1`, which follows the link): a link to a file passes, a link
  to a folder doesn't, and nothing ever lists what's inside it. Outside one, `Geex.Tree.entries/2`
  reads each entry with `lstat` and keeps only `:regular` and `:directory`, so every link
  (`:symlink`) is dropped: "skips … symlinks (no loops)" in the module doc. Reproduced 2026-11-22:
  git mode kept `link_to_file.txt` and `link_outside_file.txt` but not `link_to_dir`,
  `link_outside_dir` or an untracked `untracked_link_dir`; the walk kept none of the four.
- **Fix, as built:** a link to a file is a file; a link to a folder is a folder marked `↗`, listed
  when it is opened and one level at a time (the maintainer's choices, the second after
  geex-verifier's review found a whole-subtree listing walked `/usr`'s 104k files and would walk
  `/mnt/c` over WSL): a folder inside it is listed when opened, a link inside it is a link again,
  so nothing is followed on its own and no loop can run away. A reload keeps the open levels on
  screen and lists them again. ADR-0034 §5 amended.
- **Ruled out:** `Geex.Disk.regular?/1` itself: it follows links, so a linked file is kept in git
  mode as before BUG-22's change.

---

## BUG-23 — `search-project` crashed the loop through a link to a name past Latin-1  ✅ FIXED (2026-11-18)

- **Status:** **FIXED** 2026-11-18 on the branch `raw-files`, found by mod-verify's review of
  BUG-22. In **0.7.0** and before (since `search-project`'s link following, 2026-11-13).
- **Symptom:** `search-project hello` from a project reached through a link to a directory named
  with a character above U+00FF (`link -> projł`, `日本`), outside a git work tree (git's top level
  resolves links) or with a link in the home directory's path: "GenServer Geex.Loop terminating
  ** (ArgumentError) … :erlang.list_to_binary([112, 114, 111, 106, 322])" in the log. The loop was
  restarted and keys worked after, but the search never ran and nothing said so. A link to `café`
  came back as the Latin-1 byte 233, not UTF-8.
- **Verified cause:** `Geex.Search.Project.real_path/1` turned a link's target into bytes with
  `:erlang.list_to_binary/1`. `read_link_all/1` answers with a charlist of characters for any
  target it can decode in the file name encoding, and a binary only for one it can't, so the
  comment's "the target's raw bytes as a binary" held only for that case.
- **Fix:** the characters go back to the file name encoding's bytes
  (`:unicode.characters_to_binary(chars, :unicode, :file.native_name_encoding())`, mod-verify's).
  A test follows links to `projł`, `日本` and `café`; the old line fails it with the
  `ArgumentError`.

---

## BUG-22 — One file that hung stalled every file call in geex, and could leave no key working  ✅ FIXED (2026-11-18)

- **Status:** **FIXED** 2026-11-18 on the branch `raw-files`. Found 2026-11-17 by mod-verify's
  review of BUG-21's fix, which left it as "not done"; in **0.7.0** and before.
- **Symptom:** a clean open file replaced by a FIFO, the stand-in for a network disk that stalls.
  The watcher reads it, and the next `open b.txt` waits: no key works, Ctrl-X included, and only a
  signal ends geex (45.1 s after a SIGTERM from the `bug-21` build: the backstop's 35 s, then the
  watchdog's 10). With an edit first, Ctrl-O shows "saving a.txt…" for good, and the second quit
  leaves through the watchdog, 10 s later.
- **Verified cause:** BUG-21's. Elixir's `File` calls that aren't `:raw` go through OTP's one file
  server, `file_server_2`, which makes each call itself; the watcher's read of the FIFO
  (`Reconcile.on_disk_change/1`) held it, and the loop's `open` asks `File.exists?/1` through it.
  A probe in a plain VM with the server held by a read of a FIFO: `File.read`, `File.exists?`,
  `File.rm`, `File.ls`, `File.rename`, `File.mkdir_p`, `File.rmdir`, `File.cp`, `File.cwd`,
  `Path.expand/1` of a relative path, `System.find_executable/1`, `:filelib` and `Path.wildcard`
  wait, and so does `File.regular?(path, raw: true)` (the option is `[:raw]`, not a keyword);
  `:file.read_file(path, [:raw])`, `File.write(path, data, [:raw])`, `:file.read_file_info/2` and
  `:file.read_link_info/2` with `:raw`, `File.regular?/exists?/dir?(path, [:raw])`,
  `:file.delete(path, [:raw])`, `File.open(path, [:read, :raw])`, `File.stream!/1`, `:prim_file`'s
  `list_dir`, `rename`, `make_dir`, `del_dir` and `read_link_all`, and `System.cmd/3` of a full path
  answer at once.
- **Fix:** `Geex.Disk`. Geex's calls on the user's files (a buffer's load and save, reconcile's
  reads, the session's create, rename, delete and directories, the loop's and file ops' checks, the
  tree and its watcher, the preview's read, search's link following, `geex FILE`'s checks) run in
  the caller, `:raw`, or through `:prim_file` where `:file` has no raw form: a call that hangs
  holds only the process that made it. A FIFO, a device or a socket is never opened: `read/1` and
  `write/2` say `{:error, :not_regular}` at once (opening a buffer already left one empty). The
  watcher skips it; Ctrl-O says "not saved: the file is now a FIFO, a device or a socket",
  `fast-forward` "not read: …", the preview "not a regular file …". Geex's own files (the ledger,
  settings, the log, the last session) stay on `File`. A test fails if a module that touches the
  user's files calls `File`, `:file`, `:filelib` or `Path.wildcard`.
  [ADR-0035](adr/0035-the-loop-never-waits.md)'s 2026-11-18 amendment. Checked live: the `open`
  works and the quit takes 1.2 s under `mix run`, 0.06 s from a release; Ctrl-O says so at once.
- **Left as is:** a call on a disk that hangs still holds its own process. On a stalled network
  mount the loop's own checks (an `open`'s, and Alt+D's read, which runs in the loop) still wedge
  it, and the watcher's read holds the watcher, so no other file's change is seen until the disk
  answers. And only until ten calls hang: each keeps one of the VM's dirty I/O schedulers (10)
  until it returns, and with all ten held every other file call waits, the terminal's writes among
  them (mod-verify's probe: nine hung reads of FIFOs left the rest answering, ten stopped a raw
  stat, a raw write, `File.exists?/1` and `IO.puts/1` until released). The tree's read checks its
  files `System.schedulers_online/0` at a time (8 here), so one tree read on a stalled project
  disk takes most of them; a lower limit there is an option, not taken. Geex's own files on a
  stalled disk still go through the file server.

---

## BUG-21 — A disk that hung held geex's stop: 22 s from the installed binary, forever under `mix run`  ✅ FIXED (2026-11-17)

- **Status:** **FIXED** 2026-11-17 on the branch `bug-21`: the stop is bounded at 10 s. Found
  2026-11-16 on the branch `save-followups`, checking live a write that hangs (the maintainer's
  "if they exit again it forces the exit"). Any stop while a file read hangs, in **0.7.0** and
  before; `save-followups` didn't cause it (the earlier build of the branch in the scratch install
  behaves the same).
- **Symptom:** a file whose read never returns, a FIFO put in place of the open file standing in
  for a stalled network disk; an edit, Ctrl-O, then two quits. The save, stuck in its first read,
  is cancelled and the loop leaves at once, as designed, but the VM doesn't stop. From a release
  installed in a scratch directory: the last session's keep times out at 2 s, the tree's stop runs
  until 17 s (the terminal restored there), the VM halts at 22 s, and the ledger lock and the
  discovery file are left (both swept at the next start). Under `mix run`: the terminal restored
  at 17 s, and the VM still running a minute later (SIGUSR1 ended it).
- **Verified cause:** Elixir's `File.read/1`, `File.write/2`, `File.ls/1` and the like (not
  `:raw`) go through OTP's one file server, `file_server_2` (`file:read_file/1` →
  `check_and_call/2`), which does the read itself, in a dirty I/O NIF. One read that never returns
  (here `Reconcile.fast_forward/1`'s, the first thing a save does, and the watcher's after the
  file changed) holds that process, and every other such call in the VM queues behind it, with no
  time limit: the last session's write, the ledger's close and lock, the discovery file's removal,
  so each child of geex's tree that makes one is killed at its 5 s shutdown timeout. The crash dump
  shows the geex application gone and `file_server_2` `DIRTY_RUNNING` in `prim_file:read_file/1`,
  called from `file_server:handle_call/3`. Under `mix run`, `System.stop/0` (`init:stop/0`) then
  stops Mix's application, whose stop callback queues behind the read too (`Mix.stop/1` →
  `Mix.Local.remove_archives/0` → `File.ls/1`); neither its application master nor the
  application controller has a time limit (kernel's `shutdown_timeout` defaults to infinity), so
  init never gets as far as kernel (mod-verify's re-review, with a probe and no geex at all). In a
  plain `elixir` VM the same stuck read lets `System.stop/0` finish in 3.9 s: kernel's supervisor
  gives `file_server_2` its 2 s shutdown, then kills it. The binary's `Geex.CLI` stops geex's
  tree and then calls `System.halt/0`, so it does get out, after its children's timeouts.
- **Fix:** `Geex.StopWatchdog`. The loop arms it as it leaves, and so do `Geex.stop/0`, `Geex.CLI`
  on its quit and the signals' backstop; off under `mix test` (`stop_watchdog`). If the VM is still
  up 10 s after the quit, it asks `Geex.TerminalIO` to put the terminal back (`restore/1`), logs a
  warning and syncs the log (given 1 s), and halts with status 0. Its group leader is the VM's
  `user` process, not geex's application master, which kills every process it leads as the
  application stops; it makes no `File` call. `Geex.TerminalIO` finds `sh` once at start, since
  `System.cmd("sh", …)` looks it up through the file server and its `stty` waited behind the stuck
  read; once restored it draws nothing more. [ADR-0036](adr/0036-installed-binary.md)'s 2026-11-17
  amendment. Checked live, a FIFO in place of the open file, an edit, Ctrl-O and two quits: gone
  10.1 s after the second quit under `mix run` and from a release installed in a scratch directory,
  the terminal back; the loop itself wedged, SIGTERM: gone at 45 s (the backstop's 35, then 10). The
  ledger lock and the discovery file are still left (swept at the next start). Not done: the save's
  own read and write `:raw`, so one file that hangs wouldn't stall every other `File` call in geex
  until the stop. That stall can wedge the loop itself: a clean buffer whose file becomes a FIFO is
  read by the watcher, and the loop's next `File` call (an `open`) hangs, so no key works and only a
  signal ends geex, at 45 s (mod-verify's review; **fixed 2026-11-18 as BUG-22**, above). And
  `-shutdown_time` for `mix run`, which the watchdog makes needless.
- **Ruled out:** the save's write: the read before it hung first, the gate never reached, so the
  second quit cancelled the save and left at once. The loop: it painted and took keys throughout.
  A process that can't be killed (my first reading): `file_server_2` killed mid-read goes down at
  once, only its native call running on (mod-verify's probe; not a fix: kernel's supervisor is
  one_for_all with no restarts, so it would take kernel down).

---

## BUG-20 — Closing the terminal ended geex at once, and could cut a save's write  ✅ FIXED (2026-11-16)

- **Status:** **FIXED** 2026-11-16 on the branch `save-followups`, found answering the
  maintainer's question about shutdown during a save. The SIGHUP part is in **0.7.0** and every
  release before it; the tree coming down mid-wait was in `save-off-loop` (c397a70, local main,
  unreleased) once SIGHUP was handled.
- **Symptom:** closing the terminal window running geex (SIGHUP) ended the VM on the spot: the
  ledger lock and the attestation discovery file stayed (both swept at the next start), the last
  session was as the loop last kept it (at most 2 s old), and a write under way could be cut,
  leaving the file part-written. Checked with the installed 0.7.0 in tmux: `kill-server` left
  both files and no stop lines in the log.
- **Verified causes:** (1) SIGHUP's OS default terminates the process, and nothing asked for it
  (`elixir -e` with a `kill -HUP` of itself exits 129). (2) With SIGHUP handled, `Geex.TerminalIO`
  stopped `:normal` at the end of input; a permanent child, it was restarted into the same end of
  input until its supervisor gave up ("Application geex exited: shutdown"), taking the loop and the
  save it was waiting for with it. Under `mix run` five of five closes during a 10 MB save left the
  VM running with no application: `init` was never asked to stop (checked over distribution).
- **Fix:** `Geex.CLI.Signals.install/0` handles SIGHUP (`:os.set_signal/2`, once its handler is
  in) and `Geex.run/1` installs it too; SIGTERM and SIGHUP go to `Geex.Loop.shutdown/0`, the same
  leaving as the end of input: a save under way finishes, for up to 30 s, then the orderly stop.
  `Geex.TerminalIO` says `:eof` and stays (a later subscriber is told too). ADR-0035's and
  ADR-0036's 2026-11-16 amendments. Checked live: the terminal closed 0–0.6 s into a first
  trimming save of a 9.5 MB file left it whole every time, geex gone within 1.5 s, no lock or
  discovery file, under `mix run` and from a release installed in a scratch directory.

---

## BUG-19 — A rename into a directory that isn't there reported success and left the file  ✅ FIXED (2026-11-16)

- **Status:** **FIXED** 2026-11-16 on the branch `save-followups`. Found 2026-11-15 writing a test
  for `save-off-loop` (mod-verify's review of it). In **0.7.0** and before.
- **Symptom:** with `a.txt` open, `Session.rename_file("a.txt", "no/such/b.txt")` (the `rename`
  command, the tree's `r`, MCP's `rename_file`) answered `{:ok, …}`: the buffer was re-keyed to
  `no/such/b.txt` in memory while the file stayed at `a.txt`. The next save tried to write into the
  missing directory and failed.
- **Verified cause:** `File.rename/2` answers `:enoent` for a missing destination directory as it
  does for a missing source, and `Session.rename_file/2` read every `:enoent` as "a never-saved
  buffer has no file yet" (ADR-0019), re-keying an open buffer.
- **Fix:** `Session.rename_file/2` refuses a destination whose directory isn't there, before
  touching anything: `{:error, :no_directory}` (a rename makes no directory; `new` still offers to
  make its parents). The TUI says "not renamed: src/ doesn't exist" (or "lib/a.ex/ isn't a
  directory"); MCP's `rename_file` answers the error as it answers any other. The never-saved
  branch now also checks that the source really is missing (`File.lstat/1`), so a directory that
  vanishes between the check and the rename is an error too. Tests: `session_test.exs` (an open
  file, a never-saved buffer, a file as the directory), `file_ops_test.exs` (the words).
- **Ruled out:** nothing else re-keys on a failed rename.

---

## BUG-18 — A first save that trims every line's trailing whitespace stalled for seconds  ✅ FIXED (2026-11-15)

- **Status:** **FIXED** 2026-11-15 on the branch `bug-18`. Found 2026-11-13 measuring roadmap
  item 9 (saving off the key loop) for the maintainer. In **0.6.0** and **0.7.0** (the trim on
  save, ADR-0054).
- **Symptom:** a 10 MB file of 100,000 lines, each ending in a space, saved with "Trim trailing
  whitespace" on (the default, ADR-0054): `Buffer.save` took 3,561 ms, against 78 ms for the
  same save without the trim and about 200 ms for a later one with nothing left to trim. It runs
  inside the buffer process, so the key loop and every frame wait for it (ADR-0035). A 2 MB file of
  20,000 such lines took 1.8 s under eprof (not timed without it).
- **Verified cause:** `Geex.Buffer`'s `trim_line/1`. For each line whose body ends in a space or
  a tab it split the whole line into graphemes (`Geex.Text.graphemes/1`), reversed, dropped the
  trailing ones and joined. eprof on the 2 MB file: 2,000,000 `String.do_graphemes` and
  `unicode_util:gc` calls take about half the save's time, `Enum.map`, `reverse` and
  `entry_to_string` most of the rest; the `Replace` itself and the blame are small beside it.
  The cost was the line's length, paid on every line that has trailing whitespace, not on the
  whitespace.
- **Fix:** `Geex.Text.trim_trailing_blanks/1` (the per-line trim, moved from `Geex.Buffer`, same
  results) finds the trailing run of space and tab *bytes* and cuts it. Only the run's edge can be a
  grapheme that isn't whitespace: a space a Prepend character just before it joins (a tab is a
  control and never joined), so when the byte before the run isn't ASCII the segmenter is asked
  about the last 4 bytes and the first space alone. At 10 MB the trimming save now takes 300 ms
  against 112 ms without the trim (3,248 ms before; the same machine and script, a buffer with a
  ledger as a real one has); the trim itself is 16 ms for the 100,000 lines. The rest is the one
  replace, its history entry and ledger line, and the write, all inside the buffer; item 9 would
  move the write out. Guards: a property against the old grapheme walk (with a 4-byte Prepend,
  which fills the whole tail: mod-verify's review), and 10,000 lines of 1,000 bytes trimmed
  within three times 10,000 short lines with the same end, plus 20 ms, the fastest of three (the
  old walk: 583 ms against a 25 ms bound).
- **Ruled out:** the write (78 ms) and the conflict-block scan (71 ms, in the caller).

---

## BUG-17 — A long line holding an emoji or © before an invalid byte froze every key on it  ✅ FIXED (2026-11-13)

- **Status:** **FIXED** 2026-11-13 on the branch `search` (slice A), found by mod-verify's review
  of that slice. In **0.6.0**; fixed in **0.7.0** (the maintainer chose a 0.7.0 from main over a
  0.6.1 patch).
- **Symptom:** on a Latin-1 line of 256 KB with one `©` + invalid byte at its start, each Right
  arrow took 19–21 s (55–65 ms without the pair); `Text.length` alone took 3.8 s. Search on that
  line took 4 s, and on a 1.5 MB line of such pairs ran for minutes.
- **Verified cause:** `Geex.Text.chunked/1`, the fallback for where `String` raises, was
  body-recursive with a list append per invalid byte: quadratic in the number of invalid bytes.
  It runs on any line holding an Extended_Pictographic right before an invalid byte, and
  `Keymap.line_len` and Session's cursor clamp call `Text.length` on the cursor's line every key.
- **Fix:** a tail-recursive `chunked` (accumulate, reverse once) with identical output, and
  `Text.length` counting without building the list. A guard: that 256 KB line's `Text.length` and
  `Text.graphemes` within three times the clean line's.

---

## BUG-16 — The markdown preview couldn't render a file holding a byte that isn't UTF-8  ✅ FIXED (2026-11-16)

- **Status:** **FIXED** 2026-11-16 on the branch `save-followups`. Found 2026-11-12 by mod-verify's
  review of `crash-fixes` (216e97b). In **0.6.0** and **0.7.0** (the preview, ADR-0043).
- **Symptom:** opening the preview (`Alt+P`) of a Markdown file with a Latin-1 byte or any other
  byte that isn't UTF-8 showed "render failed (see the log)" instead of the rendered file. The
  editor itself draws and edits the file (BUG-15); only the preview gave up, gracefully.
- **Verified cause:** `Geex.Markdown.Parse` hands the file's text to `TreeSitterWasm.highlight/2`
  (`lib/geex/markdown/parse.ex`), which raises (`ArgumentError`) on text that isn't UTF-8 before
  any of geex's own layout runs; the preview process catches it and reports the render failed.
- **Fix:** `Geex.Markdown.parse/2` turns each invalid byte into U+FFFD
  (`String.replace_invalid/1`) where it already turns `\r\n` into `\n`, so the tree and the layout
  both index the same text. No newline moves, so each row still names its source line (`Place`).
  Test: `layout_test.exs`, a heading, bold text, a list item and a code block each holding the
  byte render as the same file with `?` in its place, U+FFFD shown, the same source lines.

---

## BUG-15 — An invalid UTF-8 byte on screen could crash a paint  ✅ FIXED (2026-11-12)

- **Status:** **FIXED** 2026-11-12 on the branch `crash-fixes`, at the maintainer's word; found the
  same day by mod-verify's review of `long-lines` (9c718bd). Older than that branch. Verification
  is in the [testing.md](testing.md) 2026-11-12 entry "BUG-14, BUG-15 and the compaction counts".
- **Fix:** `Geex.Text` gives `String`'s grapheme functions (graphemes, next_grapheme, length,
  split_at, slice, at, last) that return exactly what `String`'s do, and only where OTP's
  segmentation raises (an emoji right before an invalid byte) segment the valid stretches as
  `String` does with each invalid byte a grapheme of its own, the rule Elixir already follows
  elsewhere (`String.graphemes("caf\xE9")` is four graphemes). Width, Paint, Screen, Doc, Coord,
  Keymap and the loop's cursor helpers use it. `Width.cells/1` counts an invalid byte as one
  column, `Screen.put_grapheme/4` draws it as `�`, so no bad byte reaches the terminal, and
  Keymap's `word?/1` no longer runs a Unicode regex on one (it raised on any invalid byte, so
  typing next to a Latin-1 `é` crashed). `Width.seek/3` checks a column target before measuring
  the grapheme there (mod-verify's note). ADR-0027's 2026-11-12 amendment.
- **Symptom:** a line holding a byte that isn't UTF-8 (a binary file opened by mistake, a file in
  Latin-1), drawn on screen, can raise inside the paint instead of drawing.
- **Verified cause:** `Geex.Width.advance/3` → `Width.cells/1` → `String.to_charlist/1` raises
  `UnicodeConversionError` on an invalid byte (`Width.advance(<<0xFF>>, 0, 2)`); and OTP's
  grapheme walk raises `ArgumentError` on an emoji followed by invalid bytes
  (`String.next_grapheme("👍" <> <<0xFF, 0xFE>>)`, `String.graphemes/1` the same). The paint, the
  cursor's display column and the widest line all walk graphemes and measure them.
- **Recommended fix:** make the width total: `Width.cells/1` counts a grapheme that isn't valid
  UTF-8 as one column (a replacement glyph's width), and the walkers step past a byte that won't
  segment one byte at a time (a `rescue ArgumentError` around `String.next_grapheme/1`, or checking
  `String.valid?/1` on the slice first), drawing `�` for it, as the input path already replaces
  invalid bytes (BUG-11). A property over `Geex.Gen` text with random invalid bytes would pin it.

---

## BUG-14 — Alt+Z after an MCP `edit` command crashed the loop  ✅ FIXED (2026-11-12)

- **Status:** **FIXED** 2026-11-12 on the branch `crash-fixes`, at the maintainer's word; found the
  same day by mod-verify's review of `long-lines` (9c718bd). Verification is in the
  [testing.md](testing.md) 2026-11-12 entry "BUG-14, BUG-15 and the compaction counts".
- **Fix:** the buffer's undo and redo reply carries where the text changed (`changed`: the start
  and end of the splice between the texts before and after, from `Footprint.between/2`, in the
  text left), and the loop places the cursor by it for any command with no coordinates of its own:
  the start for an undo, the end for a redo. The buffer's choice of a step's topmost command puts
  such a command after any with coordinates. The MCP surface is untouched (ADR-0032).
- **Symptom:** undoing (or redoing) a command recorded by the MCP `edit` tool
  (`Geex.Commands.Edit`, search/replace blocks) raises `FunctionClauseError` in the loop. Reachable
  by reopening in the TUI a file whose ledger holds an edit made under `mix geex.serve`.
- **Verified cause:** `Geex.Loop.do_undo/1` and `do_redo/1` place the cursor with
  `edit_start/1` and `edit_landing/1` (`lib/geex/loop.ex`), which have clauses for `Insert`,
  `Delete` and `Replace` only. `Buffer.undo/1` returns the command it undid, and an `Edit` carries
  no coordinates of its own (it resolves its blocks against the text when it runs).
- **Recommended fix:** a clause for any other command that places the cursor where the text
  changed: the first position at which the text before and after the undo differ (a common-prefix
  scan of the two texts, which `Buffer.undo/1` already has), falling back to the cursor's own
  position clamped to the text. A test: dispatch an `Edit`, then `Alt+Z` and `Alt+Shift+Z` through
  `Loop.handle_info/2`.

---

## BUG-13 — Every frame painted the whole of a long line  ✅ FIXED (2026-11-12)

- **Status:** **FIXED** 2026-11-12 on the branch `long-lines`, at the maintainer's word; found the
  same day measuring BUG-12. Older than that branch: main painted the same way. Verification is
  in the [testing.md](testing.md) 2026-11-12 entry "BUG-12 and BUG-13: a long line costs its
  screen".
- **Symptom:** a file with one 2 MB line (minified JS or JSON, a log line): every repaint took
  about 2.3 s, whatever the key, so on that line every key felt that slow.
- **Verified cause:** an `:eprof` profile of one repaint: `Geex.Highlight.Paint.to_screen/10`
  placed every one of the line's 2.1 million graphemes and `Geex.Width.cells/1` ran 6.3 M times
  (the line split into graphemes and measured three times over: the paint, the cursor's display
  column in `Loop.cursor_xy/4`, the widest line in `Loop.max_line_width/2`), though 100 columns
  of it showed.
- **Fix:** `Geex.Width.seek/3` finds a grapheme column or a display column on a line measuring
  its ASCII up to its first other character by its bytes (only its tabs and control characters
  one by one) and walking the rest a grapheme at a time, as before, with its byte patterns
  compiled once (`Geex.Ascii`); `Width.line/2` and `Width.col_at_display/3`
  (the mouse's cast) use it, and so does `Loop.cursor_xy/4`. The paint takes, of each row, the
  graphemes from the first that draws into the horizontal scroll's column to the last that
  starts before the right edge, resolves the spans over those bytes only, and asks the reactor
  for the spans over them only (`Paint.visible_ranges/6`, `frame/11` taking a function of the
  ranges). A repaint of the 2 MB line takes 11 ms.

---

## BUG-12 — Far into a very long line, a word motion or an editing key stalled the key loop  ✅ FIXED (2026-11-12)

- **Status:** **FIXED** 2026-11-12 on the branch `long-lines`, at the maintainer's word. Found
  2026-11-12 by mod-verify's review of ADR-0052 (`editing-keys`); older than that branch (`Alt+O`
  on main took as long). Verification is in the [testing.md](testing.md) 2026-11-12 entries
  "BUG-12: a long line read near the cursor" and "BUG-12 and BUG-13: a long line costs its
  screen".
- **Symptom:** on one 2 MB line, with the cursor near its end, `Alt+O`/`Alt+U` took about 0.4 s,
  `Alt+8` and the sideways moves about as long, `` Alt+\ `` 0.7–0.9 s, and a typed character,
  Enter or Backspace 0.5–1.4 s. Every key waits behind it (ADR-0035).
- **Verified cause:** the line was split into graphemes from its start: `Keymap`'s line helpers
  (`line_tuple/2`, `String.at/2` and `String.slice/3` in `matching_bracket/2`), the typing
  assists (`autoclose/5`'s `String.slice/3` and `String.last/1`, `newline/4`'s, `dedent/3`'s,
  `unpair/3`'s `String.at/2`, `leading_whitespace/1`), and `Geex.Buffer.Doc`'s insert, delete,
  replace, slice and byte offset, which split the edited line into a grapheme list.
- **Fix:** `Keymap` reads a line over 4 KB through a window of 1,024 graphemes each side of the
  columns a key needs (`on_window/4`), running again on the whole line when a read reaches a
  side of the window that isn't the line's, so no answer depends on the window; an ASCII line is
  cut by bytes, another walked with `String.split_at/2`. `` Alt+\ `` reads from the cursor and a
  long line above it from its end. The typing assists read the characters either side of the
  cursor (`around/2`), a line's leading whitespace by its bytes, and the line before the cursor
  only for a quote (ASCII by its quotes and backslashes). `Doc` cuts a line at a column by its
  bytes when it is ASCII up to there, else with `String.split_at/2`, with the same results (its
  property holds it to the grapheme lists).
- **What remains:** a non-ASCII long line still costs a walk up to the cursor in `Keymap` and
  `Doc` (`String.split_at/2`: 40–80 ms at 2 MB, was 0.3–1 s), and up to the horizontal scroll in
  the paint (a grapheme at a time past its ASCII runs). The comment toggle (`Alt+/`) and Tab's
  indent still read the whole line, which they rewrite anyway.

---

## BUG-11 — A byte that isn't UTF-8 makes the input go deaf, Ctrl-Q included  ✅ FIXED (2026-11-09)

- **Status:** **FIXED** 2026-11-09 on the branch `editor-assist` (roadmap item 19), at the
  maintainer's word; found the same day by session geex-d3's review of item 19, live in tmux.
  Older than that branch (main at c3f6f58 has it). Verification is in the
  [testing.md](testing.md) 2026-11-09 entry "typing assists: geex-d3's review answered".
- **Symptom:** type `x` (it shows), send one byte `0xff` (`tmux send-keys -H ff`, or paste
  binary), then `y`: the `y` never shows, and no key, Ctrl-Q included, is read again.
- **Verified cause:** OTP's `:prim_tty` reader (28.1, `prim_tty.erl` `reader_read/2`), meeting
  bytes that don't decode as UTF-8, sends its parent `{reader_pid, set_unicode_state, false}`
  and blocks until it gets `{set_unicode_state, false}` and then `{parent, set_unicode_state, _}`.
  `Geex.TerminalIO`, the parent, dropped the request in its catch-all `handle_info/2`.
- **Fix:** answer it as OTP's `user_drv` does: `:prim_tty.unicode(tty, false)` (which tells the
  reader), `{self(), :set_unicode_state, true}` to the reader, then `:prim_tty.unicode(tty, true)`
  to read UTF-8 again (`TerminalIO.answer_unicode/3`). The stray byte arrives as its Latin-1
  character.
- **Ruled out:** the parser. The bytes never reached it; the reader was blocked before sending.

---

## BUG-10 — A tab character draws zero columns wide, so tab-indented files lose their indentation  ✅ FIXED (2026-11-09)

- **Status:** **FIXED** 2026-11-09 by roadmap item 18.7 (ADR-0027's 2026-11-09 amendment), on the
  `editor-comfort` branch. Verification is in the [testing.md](testing.md) 2026-11-09 entry
  "editor comfort". Found the same day while looking at the maintainer's tab-size ask.
- **Symptom:** a Go file (or a Makefile) indented with tabs shows every line flush left: `\tfmt.Println`
  draws as `fmt.Println`. Seen live in tmux.
- **Verified cause:** `Geex.Width.cells/1` gives a control character, `\t` included, zero columns,
  so `Width.string("a\tb") == 2` and the painter lays the line out without the tab.
- **Fix:** a tab's width depends on where it starts: the columns to the next tab stop of the
  tab-size setting. The width walks (the painter, `cursor_xy`, `col_at_display`, the mouse) learn
  it; addressing stays by grapheme (ADR-0027), so a wrong width mis-renders, never mis-addresses.
- **Ruled out:** loading. `EditorState.new/1` keeps the tab (the text round-trips byte for byte).

---

## BUG-9 — An attestation didn't relabel the blame a compacted ledger's checkpoint carries  ✅ FIXED (2026-11-09)

- **Status:** **FIXED** 2026-11-09, at the maintainer's word (relayed by session geex-d3): the
  recommended fix below. Verification is in the [testing.md](testing.md) 2026-11-09 entry
  "BUG-9: an attestation credits a checkpoint's lines". Found the same day by a verify pass over
  ADR-0044 (session geex-d3). Very rare: it needs a compaction that splits a reconcile group
  (some of its commands folded into the checkpoint, some still recorded), a restart (compaction
  refuses while a running geex has the ledger open, so a history only starts from a checkpoint
  after a reopen), then a late attestation for that group.
- **Symptom:** `History.from_checkpoint("a\nb", [{:external, 7}, {:external, 7}], "a\nb", 8)`,
  a command of group 7 on line 1, `attest(h, 7, agent)`: both lines show the agent. Then any
  edit and its undo: line 0 showed `{:external, 7}` again, and `unattested?(h, 7)` was false, so
  a repeat attestation was ignored and the line stayed an outside change.
- **Verified cause:** `History.attest/3` relabelled `blame` and the commands but not `base_blame`;
  `undo/1` rebuilds the blame from `base_blame` plus the remaining commands
  (`Blame.replay(h.base, …, h.base_blame)`), so the checkpoint's lines of the group came back as
  they were.
- **Fix:** `base_blame: Blame.relabel(h.base_blame, group, actor)` in `History.attest/3`. The
  ledger replays `{:attest, …}` through the same function, so restore stays equal to live. The
  example above is a test (`history_test.exs`), and a property compacts a split group through the
  real `Ledger.Compact` rewrite and checks that attesting commutes with undo and redo. The fix
  also keeps a later compaction honest: `Compact.entries` replays the folded commands from
  `base_blame`, so without it a second compaction after such an attestation would have written
  the lines `:external` and `Compact.check` would have refused it ("blame differs"). Ledgers
  written before the fix restore such a checkpoint line as credited where the live session had
  shown `:external`: a correction.
- **Known limit, not this bug:** a compaction that folds **every** command of a group into the
  checkpoint drops the group's stamp, so a late attestation finds no group and is lost, even for
  the newest write. Older than this fix and very rare (close, compact, reopen, then the late
  attestation).
- **Ruled out:** compaction itself (`Ledger.Compact` writes the blame it replayed, correctly).

---

## BUG-8 — A late attestation missed the undone hunks of its group  ✅ FIXED (2026-11-09)

- **Status:** **FIXED** 2026-11-09, in two steps. Found by the history property's new law, "a
  reconcile group's commands carry one actor" (ADR-0044 §8.2), on the first of five runs (the
  law alone catches it on about 3 seeds in 10 at 100 runs). Fixed for a **partly** undone group
  in the same commit (`ff1e66b`); a verify pass (session geex-d3) then found the **fully**
  undone case still open, fixed the same day; its recheck found the first version of that fix
  let an attested undone group shadow an applied one, also fixed. Verification is in the [testing.md](testing.md)
  2026-11-09 entries "property tests, slice 2" and "the verify pass".
- **Symptom (partly undone):** a reconcile group of two hunks; undo one; the attestation arrives
  and matches (the group's stamp is on the hunk still applied); redo. The redone hunk's line
  shows as an outside change while the rest of the group shows the agent, and a repeat
  attestation is ignored, because `History.unattested?/2` finds the group partly credited.
- **Symptom (fully undone):** undo both hunks before the attestation arrives: it is `:held` (no
  applied group matches), never links at the next fast-forward (the held entry starts from the
  text before the group, the chain from the disk after it), and is dropped; the redo brings both
  hunks back `:external`. ADR-0032 step (e)'s "an undone hunk loses its mark, and redo restores
  it" didn't hold after a late attestation in either case.
- **Verified cause:** `History.attest/3` mapped over `h.commands` only, so an undone hunk waited
  on `h.redo` with its old actor; and `Buffer.attest/2` matched only `History.newest_group/1`,
  which scans the applied commands, so a fully undone group wasn't attestable at all. The shrunk
  counterexample (partly undone): base `""`, the disk becomes `"a"` (group 1), then `"\na\n"`
  (group 2, two hunks), undo, attest group 2, redo: group 2's actors were `[:external, agent]`.
- **Fix:** `History.attest/3` relabels `h.redo` too; `History.attestable_groups/1` gives the
  stamps an attestation may match, the newest undone group first, then the newest applied one;
  `Buffer.attest/2` credits the first that matches and is still unattested, so an attested
  undone group with the same hashes doesn't shadow the applied one (the recheck's
  counterexample, now an example test) and nothing that matched before stops matching;
  `unattested?/2` counts undone commands. As before, only the newest write's group is tried
  among the undone ones: undo two groups in full, and a late attestation for the older is still
  held and lost, under ADR-0032's "only the newest group". The ledger replays `{:attest, group, actor}`
  through `History.attest/3`, so a restored history matches the live one. Ledgers written
  before the fix restore an attest-then-redo with the redone hunk credited, where the live
  session had left it `:external`: a correction. Examples in `history_test.exs` and
  `attest_test.exs`; a targeted property (below) catches either half of the fix removed on 10
  seeds in 10.
- **Ruled out:** the hashes. The attestation matched the stamp correctly.

---

## BUG-7 — After a terminal resize, stale text stays in the cells the new frame leaves blank  ✅ FIXED (2026-11-06)

- **Status:** **FIXED** 2026-11-06 on the branch `markdown-preview`, at the maintainer's word
  ("yeah fix bug 7 too"): `Renderer.handle_cast({:resize, …})` now resets the model to
  `Screen.new(0, 0)`. Verification is in the [testing.md](testing.md) 2026-11-06 entry "BUG-7:
  a resize redraws the whole screen". Found 2026-11-06 while dogfooding the markdown preview
  (ADR-0043 slice 5); not the preview's: main (`464bd3b`) did the same.
- **Symptom:** in tmux, `resize-window` from 120 to 96 columns leaves the old text in every cell
  the new frame draws blank, so rows read like `1 Agent intro line. line.` and
  `3 # Previewrtestw##est ##`. It stays until something draws over those cells; Esc or another
  repaint doesn't clear it. The log is clean.
- **Verified cause:** `Geex.Renderer.handle_cast({:resize, w, h}, …)` sets the model of the
  terminal to `Screen.new(w, h)`, a blank screen **of the new size**. The next flush's `diff/2`
  then sees equal dimensions, so it takes the incremental path: no `\e[2J`, and every cell blank
  in the new frame matches the blank model and isn't written. But the terminal isn't blank
  after a resize (tmux reflows what was there), so the old text stays in those cells. The
  moduledoc's own contract ("Dimension changes (initial flush, terminal resize) emit `\e[2J`") is
  what breaks.
- **Recommended fix:** reset the model to `Screen.new(0, 0)` on resize, as `init/1` does, so the
  next flush sees new dimensions and clears and redraws everything. Tried in a throwaway
  worktree of main: the same resize then draws a clean frame. A renderer test should assert that
  the flush after `resize/2` starts with `\e[2J`.
- **Ruled out:** tmux's window and pane really are 96 wide after the resize (`#{pane_width}`),
  and geex lays out at 96 (its tab bar's `×` is at the new right edge), so it isn't a missed
  SIGWINCH.

---

## BUG-6 — The installed binary carried every earlier geex release, the bundled grammars included  ✅ FIXED (2026-10-18)

- **Status:** **FIXED** 2026-10-18. `mix geex.deploy` removes `_build/prod/rel/geex` before
  building, and Burrito's working copy after. Verification is in the
  [testing.md](testing.md) 2026-10-18 entry "BUG-6: one release in the binary". Found by the
  coordinator session in the unpack of `0.1.0+1cbe3f34.89a87236`, the first "bare" binary.
- **Symptom:**
  - The unpack's `lib/` held 23 `geex-0.1.0+<sha>` application directories, one per deploy since
    the first (`.dirty` builds too). That is 46 MB of a ~114 MB unpack and a 22.3 MB binary,
    growing with each deploy.
  - Several still carried `priv/grammars/{elixir,json}` and `priv/themes/birds-of-paradise.json`.
    So the bare binary redistributed them, and without the NOTICE entries, which now name only
    the catalog and the test fixtures.
- **Verified cause:** `mix release` keeps the releases already in `_build/prod/rel/geex/{lib,
  releases}` beside a new one, and every build's version differs (it names the commits). Burrito
  packs the whole release directory. The boot script names one release, so the old ones were
  never loaded: a cost and a licence problem, not a correctness one.
- **Also found:** Burrito's working copy of each build, `/tmp/burrito_build_*` (~120 MB), was
  never removed: 15 from this one day's deploys. The deploy now removes the ones its build made,
  found by listing before and after, so another project's build isn't touched.

---

## BUG-5 — Flaky: the reconcile quiet-period test finds the buffer behind an *empty* file  ✅ FIXED (2026-10-18)

- **Status:** **FIXED** 2026-10-18: a test timing assumption, not a product bug. The cause and
  the verification are in the [testing.md](testing.md) 2026-10-18 entry "BUG-5: the
  quiet-period test assumed a deadline". `reconcile_test.exs:299` once found the buffer behind
  `""` inside its reconciler's 150 ms quiet period (seed 125550).
- **Verified cause:** the test's own reconciler, its quiet period running out as designed while
  the test process was descheduled past 150 ms. Reproduced under CPU load with the test alone.
  - A stall mid-`File.write!`, after the truncate and before the bytes, reads `""`: the first
    sighting.
  - A stall after both writes reads the final bytes: the reproduction (sha of "v2 done\n").
  - A probe in `Buffer.disk_changed/2` ruled out any other caller.
  - The suspect noted here before, `session_test`'s reconciler with a real inotify backend, is
    a hazard but not this cause. It is stubbed now too.

---

## BUG-4 — A deploy deletes the unpack a running geex runs from, and that geex crashes  ✅ FIXED (2026-10-18)

- **Status:** **FIXED** 2026-10-18. `mix geex.deploy` keeps any unpack a running process uses,
  and `geex.prev`'s. Verification is in the [testing.md](testing.md) 2026-10-18 entry "A deploy
  keeps the unpack a running geex uses (BUG-4)". Found by the coordinator session: the deploy
  of `dcce38b` crashed the maintainer's open `geex .`.
- **Symptom:** the maintainer's geex (`0.1.0+839c64cb`, started from the installed binary)
  died during a deploy. The terminal filled with "DEFAULT FORMATTER CRASHED" and the UI stopped
  answering. The VM was still alive and quit on SIGTERM, cleanly (discovery file removed, no
  ledger locks left).
- **Verified cause:** the deploy's prune (`prune_unpacks/1`) removed every `geex_erts-*` but the
  new build's, `geex_erts-16.1_0.1.0+839c64cb` included, which that geex ran from. A running
  VM loads modules from its unpack as it first needs them (interactive mode), so the next ones
  were missing: `{undef, [{sys, get_log, …}]}` in ThousandIsland's shutdown, and
  `io_lib_pretty` `nofile` in the logger's formatter, whose crash report went to the
  terminal. The earlier note "restart running editors after a deploy" assumed only an unloaded
  grammar would fail.
- **Fix:** the prune skips an unpack named by a process's `/proc/<pid>/exe` (Burrito's
  `beam.smp` lives in the unpack) or by a path in its `cmdline` (`-root <unpack>`), and
  `geex.prev`'s. The removal of the new build's own unpack, before its first run, is skipped
  the same way for a committed build (the same code); a dirty one stops the deploy.

---

## BUG-3 — Ctrl-C kills geex outright: the terminal, the ledger lock and the discovery file are left behind  ✅ FIXED (2026-10-16)

- **Status:** **FIXED** 2026-10-16. `Geex.TerminalIO` runs `stty -isig -ixon` on the tty after
  `:prim_tty` takes it, and puts the earlier settings back on exit. Verification is in the
  [testing.md](testing.md) 2026-10-16 entry "Ctrl-C and the other tty keys reach
  geex (BUG-3)". Found by the coordinator session while checking the installed binary (ADR-0036). It
  happened the same under `mix run`, so the binary didn't cause it.
- **Symptom:** Ctrl-C in geex didn't quit through the keymap. The VM died at once, and the shell
  that ran it died of SIGINT too (`tmux` reported the pane dead by signal 2). Nothing's
  `terminate/2` ran, so:
  - the terminal stayed on the alternate screen;
  - `$XDG_RUNTIME_DIR/geex/<pid>.json` was left behind;
  - an open buffer's `<key>.lock` stayed in the ledger directory;
  - unsaved edits were lost.

  Ctrl-Z (SIGTSTP) suspended geex with the frame and raw mode left on screen, and `kill %1`
  couldn't end it: the coordinator saw it under the binary, and a `mix run` geex of the
  maintainer's sat suspended for hours holding `ansi.ex`'s ledger lock. Ctrl-\\ (SIGQUIT) ended
  the VM with no restore. Ctrl-S (XOFF) froze the screen, and Ctrl-Q (XON), a quit key, never
  reached geex.
- **Verified cause:** `:prim_tty`'s raw input mode turns off `icanon` and `echo` but leaves `isig`
  and `ixon` on. Checked with `stty -F <pane tty> -a` while geex ran: `ixon isig -icanon
  -echo`. So the terminal turned Ctrl-C into SIGINT for the foreground process group, and the
  keymap never saw the byte. With `+Bd` the break handler is off, so SIGINT ended the VM with no
  cleanup.
- **Fix notes:**
  - `stty` runs on the VM's own stdin device (`/proc/<pid>/fd/0`), because a port's child has no
    controlling terminal and can't open `/dev/tty`.
  - After SIGCONT, `:prim_tty` sets its raw mode again, so `TerminalIO` turns the keys off again.
  - Bytes 0 and 28–31 (Ctrl-@, Ctrl-\\, Ctrl-], Ctrl-^, Ctrl-_) now parse as Ctrl keys. They
    used to come through as text, so Ctrl-\\ would have typed a control byte into the buffer.
  - The minibuffer quits on Ctrl-Q and Ctrl-C as well as Ctrl-X, like the editor and the panes.
- **Ruled out:** the binary. `mix run` with `--erl "-noshell -noinput +Bd"` behaved the same.

---

## BUG-2 — Flicker at the line tail while typing (the highlighter's two-pass)  ✅ FIXED (2026-06-09)

- **Status:** **FIXED** — the optimistic highlight-overlay shift. Verified: 503 tests + 9
  doctests green, adversarially reviewed (5 findings fixed), live-smoked. See the
  [testing.md](testing.md) 2026-06-09 entry.
- **Symptom (user-reported, after BUG-1):** "when I type a character, the end characters or
  close to the end characters per line flicker a little bit." Confirmed by the user: typing in
  a **no-grammar scratch buffer does not flicker** — so it's the highlighter, not the renderer.

**Verified cause.** Every keystroke triggers two repaints. The **immediate** one (so the typed
char appears with no latency) painted with the highlight spans computed for the *previous* text
— but spans are **byte offsets** ([`Span`](../lib/geex/highlight/span.ex)), and the edit shifted
every byte after the cursor. So the colours past the edit point were misaligned by the edit's
byte delta for one frame, until the **async re-highlight** ([`Reactor`](../lib/geex/highlight/reactor.ex))
landed and corrected them. Misalignment clusters at token boundaries → "the end characters
flicker." The loop even had the overlay's version available but discarded it.

**Fix (carry the edit, shift the overlay optimistically).** The buffer now emits the edit's
**byte footprint** `%{at, removed, added}` on its change event ([`Geex.Edit.Footprint`](../lib/geex/edit/footprint.ex)
+ [`Doc.byte_offset/2`](../lib/geex/buffer/doc.ex)) — on the *event*, so it covers human, agent,
and reconcile edits alike. The reactor shifts its overlay across the footprint
([`Span.shift_all/2`](../lib/geex/highlight/span.ex)) into an **optimistic** overlay served by a
new `render/1`, which the loop paints — so the immediate frame is already colour-aligned. The
exact re-highlight then supersedes it. `highlights/1`/`await/3` stay exact (tests unperturbed).

**Adversarial review fixed 5 issues** (4 dimensions, 14 agents): the span-shift boundary was
asymmetric-wrong (a char typed at a token's *start* stretched the token over it — fixed with
`shift_start` strict-`<` / `shift_end` inclusive-`<=`); an `:unknown` footprint (the multi-block
`edit` tool) regressed the overlay buffer-wide (now retains the prior overlay); plus two low items
(the loop's two-read version-skew window — documented; a stale `subscribe/2` docstring — fixed).

**Lays the groundwork for incremental reparse:** the same `{at, removed, added}` is what
tree-sitter's `Tree.edit` needs — a deferred ADR-0022 optimization.

**Deferred (low):** version-reconcile the loop's two reads (text@Session vs spans@Reactor) so a
concurrent MCP/reconcile edit can't briefly pair mismatched versions — documented at the read
site, one-frame self-correcting, not worth a guard yet.

---

## BUG-1 — Flicker while typing  ✅ FIXED (2026-06-09)

- **Status:** **FIXED** — `Geex.Renderer.frame/3` (atomic frames via DEC 2026 + conditional
  show/position cursor). Verified: 466 tests + 9 doctests green, live-smoked in tmux. See the
  [testing.md](testing.md) 2026-06-09 entry. *Visual "flicker gone" confirmation is the user's
  to make — `capture-pane` can't show intermediate frames.* The diagnosis + fix below are kept
  as the record.
- **Symptom (user-reported):** visible flicker/jitter on each keystroke.

**What it is NOT** (ruled out by reading the render path):
- **Not a full-frame repaint.** `Geex.Renderer` is a true damage/diff renderer — `diff/2`
  compares the prev/next `Screen` cell-by-cell and emits only changed cells, grouped into
  runs ([renderer.ex:77-86](../lib/geex/renderer.ex#L77-L86), `diff_row`/`group_runs`).
- **Not clear-then-redraw.** `\e[2J` is emitted **only** on a dimension change (initial
  flush + resize), never on a keystroke ([renderer.ex:84](../lib/geex/renderer.ex#L84)).
- **Not many small writes.** Each frame is a single `:prim_tty.write` of one iolist
  ([renderer.ex:175](../lib/geex/renderer.ex#L175) → [terminal_io.ex:133](../lib/geex/terminal_io.ex#L133)).
- **Not the wide-glyph continuation cell.** Emitting `""` for the right half of a wide
  glyph is intentional and correct ([cell.ex:17-21](../lib/geex/cell.ex#L17-L21)); the
  terminal advances two columns for the lead glyph, so position stays correct. Checked —
  not the cause.

**Verified root cause (the honest, post-adversarial picture).** The frame is a *single
atomic* `:prim_tty.write` with the cursor emitted **last by deliberate design**
([renderer.ex:48-52](../lib/geex/renderer.ex#L48-L52)), so the early "visible cursor
teleports across each changed run" theory does **not** hold — intermediate CUP moves inside
one write are not independently presented. Two genuine, code-grounded causes remain:

1. **No synchronized output.** There is no `\e[?2026h … \e[?2026l` (Begin/End Synchronized
   Update) anywhere in `lib/` (grep: zero hits). A keystroke frame can touch several
   non-adjacent runs (edited text + the status col counter, and on a line-change the
   active-line background + possibly the gutter). A large enough frame can be **presented
   torn** across the terminal's refresh boundary → flicker. *This is the primary cause.*
2. **Unconditional show-cursor every frame.** `cursor_seq({x,y})` re-emits `\e[?25h` on
   **every** frame ([renderer.ex:94-95](../lib/geex/renderer.ex#L94-L95)) even when the
   cursor was already visible and didn't move — which can **reset the cursor blink state**
   each keystroke and read as cursor flicker on some terminals.

**Recommended fix (in order):**
1. **Wrap each frame in synchronized output** — prepend `\e[?2026h` and append `\e[?2026l`
   around the `[diff, cursor_seq]` iolist in `flush/1` and `flush/2`
   ([renderer.ex:164-177](../lib/geex/renderer.ex#L164-L177)). Terminals that support DEC
   2026 (kitty, foot, recent iTerm2, WezTerm, Ghostty, Windows Terminal) present the frame
   atomically; others ignore the unknown private mode, so it is always safe to emit. Keep
   the existing "skip the write when `diff == []` and the cursor is unchanged" fast path so
   idle frames still cost nothing, and don't emit the wrapper around an empty payload.
2. **Emit show/position only on a transition** — send `\e[?25h` + CUP when the cursor's
   visibility or position actually changed, not on every frame, to stop the blink-state
   reset.
3. *(belt-and-suspenders, optional)* hide the cursor for the paint (`\e[?25l` before the
   diff). Mostly cosmetic given the single atomic write + cursor-last ordering above; do it
   only if 1–2 don't fully resolve it on a non-2026 terminal.

**Layered perf note (not the fix):** `highlight_line/4`
([loop.ex:380](../lib/geex/loop.ex#L380)) re-tints the active line's whole-width background
every frame; trimming the per-keystroke damage to only the rows whose active-line state
changed shrinks each frame (fewer runs), compounding the benefit on terminals that ignore
synchronized output. Medium effort, layered on top of fixes 1–2 — not a substitute.

**Verification when fixed:** drive a keystroke burst in the tmux dogfood and confirm no
visible tearing; on a DEC-2026 terminal confirm the frame is atomic; check the cursor no
longer blinks-resets on same-position frames.
