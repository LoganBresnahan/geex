# ADR-0057: Time: count work, not the clock; the monotonic clock for durations; tests wait for events

- **Status:** Accepted 2026-12-11 (the maintainer's word, after BUG-31 and a look at CI's
  history); built the same day
- **Date:** 2026-12-11
- **Relates to:** [ADR-0044](0044-property-tests-with-stream-data.md) §4 (a property failure is a
  bug, never a flake; here a timing failure too), [ADR-0035](0035-the-loop-never-waits.md) and its
  2026-11-12 amendment (the long-line costs the cost checks guard),
  [ADR-0052](0052-editing-keys.md) §4 (`Alt+\`'s budget), captAInHook's invariant 2 (its
  `CLAUDE.md`: the same clock rule, written on the same machine)

## Context

- **CI's history.** Before BUG-31's fix, CI had run 117 times since it began (2026-10-19), and 9
  of those runs failed. Four were tests reading the wall clock (CI's dates, UTC): BUG-31's insert
  twice (2026-11-19 and 2026-12-08, 20 ms against a bound of 20), `long_lines_test.exs` with
  `long_line_loop_test.exs` on 2026-11-12 (`Alt+\` at 112 ms and 62 ms), and
  `invalid_bytes_test.exs` on 2026-11-13 (313 ms against 300). The last two were mended by
  re-fitting their bounds (`8864273` fitted `Alt+\`'s to its character budget, `30bccc8` measured
  the cursor's against the same line without the invalid pair), and BUG-31's first failure went
  unrecorded. The other five had real causes, each fixed.
- **A clock reading counts waiting.** The BEAM runs a process for a turn of about 4,000
  reductions, its count of work, then queues it behind every other process ready to run. A
  wall-clock reading counts the work and the queueing. On one scheduler, BUG-31's insert read
  1 ms alone, 65 ms beside 20 busy processes and 342 ms beside 100, while its reductions stayed
  at about 7,980.
- **The suite crowds the machine on purpose.** 79 of the 134 test modules are async, run 8 at a
  time on CI's 4 cores (16 here), among them 27 of the 31 property modules. The grammar NIF
  compiles and highlights on dirty CPU schedulers, more threads on the same cores, and its
  compiled-grammar cache is off under test. Tests start `sh`, `git` and `inotifywait`.
- **No bound fits both machines.** A clock bound has to sit between the fast path and the slow
  one on the slowest, busiest machine that runs it. For BUG-31 the gap is about 30× here (1 ms
  against ~30 ms for a walk), and CI read the 1 ms insert as 20 ms.
- **The wall clock jumps.** On the maintainer's machine (WSL2, with a dual boot) it steps by
  about 86 s both ways, as captAInHook measured (its `doc/platform.md`, § Wall-clock steps,
  2026-08-11). There, a test harness's readiness deadline taken from the wall clock was the whole
  of a long-standing end-to-end flake, first blamed on something else. captAInHook's invariant 2
  keeps every deadline on a monotonic clock, and its tests on a clock they can replace
  (`FakeClock`).
- **geex keeps the clock rule already, unwritten.** It reads the wall clock in eight places in
  `lib/`, each for a timestamp or a name, so every duration and deadline runs on
  `System.monotonic_time` or a BEAM timer. BEAM timers run on the VM's monotonic clock, which a
  wall-clock step doesn't move in multi-time-warp mode (OTP 28's default, checked on this
  machine; the launcher sets no other).
- **The tests call `Process.sleep` 22 times.** Ten park a stub process for good, four pace a
  polled wait, and two pace or age something on purpose (a sampling loop; a second passing before
  git sees a file change). Six stand in for an event: a killed program gone from `ps` (twice), a
  watcher ready, a reader blocked on a FIFO, a log line captured, a file not written.

## Decision

### 1. A test measures work, not time

A cost check on work done in the test's own process counts the reductions it costs
(`Geex.Cost.reductions/1`, `test/support/cost.ex`). Its bound sits far from both the measured
cost and the regression's, and the comment beside it gives both, measured.

### 2. Work elsewhere is checked by what it did

Reductions don't count what a call hands to another process, a NIF or an outside program. Check
that by what it did (rows painted, calls made, messages sent), or, where a clock reading has to
stay, keep it in a sync module with room many times the work. `frame_cost_test.exs` shows why
the clock is the weaker choice: its 150 ms bound is about three times the frame it guards (about
45 ms, measured 2026-11-23), and it trips when the machine is busy (BUG-32), so it moves first.

### 3. A test waits for an event, never a fixed time

`assert_receive` (1 s, `test_helper.exs`) or a condition polled until a deadline; `refute_receive`
for "nothing came". A `Process.sleep` standing in for an event is a race that a busy machine
loses.

### 4. geex's own timers can be driven by a test

A duration comes from config, so a test can shrink it (reconcile's quiet period is 0 under
test); a deadline lives in state, so a test can set it (a save's `cut_after`); or the test sends
the timer's message itself. This is the BEAM's form of captAInHook's `FakeClock`.

### 5. The monotonic clock for durations and deadlines

`System.monotonic_time` and BEAM timers. The wall clock (`DateTime.utc_now`, `System.os_time`)
is for timestamps, names and display only.

### 6. A timing failure is a bug

In the test or the code, never a flake to re-run, as ADR-0044 §4 says of a property. Loosening a
bound fixes nothing unless the bound was wrong for the work, as `8864273`'s was for `Alt+\`'s
budget.

### 7. Existing checks move when touched

Built with this ADR: BUG-31's insert and its two nearest twins. The other clock checks, and the
six sleeps that stand in for an event, move to §1–§4 when a change touches their test.

## Consequences

- `Geex.Cost` is the one way to count a cost. Three checks use it: `doc_split_test.exs`'s insert
  (BUG-31), `invalid_bytes_test.exs`'s insert, and `long_lines_test.exs`'s window and bracket
  checks. Each fails under a mutation that brings its regression back: a window the size of the
  line (5.6–10.9 million reductions against 500,000), `Alt+\` without its budget (33.0 million
  against 10 million), the invalid-byte fallback segmenting the whole line (22.1 million against
  500,000), the ASCII cut walking the line (7.0 million against 500,000).
- Eleven test files still hold a clock check, and six sleeps still stand in for an event; they
  move under §7.
  `frame_cost_test.exs` failed once in a full run while this ADR was checked (BUG-32), and goes
  first.
- Reductions are OTP's accounting and can shift between releases. Each bound sits several times
  from both sides, so a shift that size doesn't flip a check; a bigger one fails, naming its
  count, and the bound is measured again.
- CLAUDE.md's conventions and testing.md's Strategy carry the rules.
- No new dependency; nothing in `lib/` changes.

## See

- [bugs-fixed.md](../bugs-fixed.md) BUG-31; [testing.md](../testing.md), the 2026-12-11 entries.
- captAInHook's `CLAUDE.md` (invariant 2) and `doc/platform.md` § Wall-clock steps.

## Amendment — 2026-12-11, later the same day: a call's work counted in the process that did it (BUG-32)

`frame_cost_test.exs` moved off the clock, first as §2 said. Measuring how a frame's work splits
between processes, BUG-32's open question, showed that most of what its 150 ms bound guarded can
be counted:

- **The loop's own work** is the test process's: `Geex.Cost.reductions/1`.
- **A call's work in another process is counted in that process.** `Geex.Cost.reductions/2`
  reads each named process's reductions around the call. That is the call's cost only when the
  process does nothing else meanwhile, so the test takes the least of several runs. It doesn't
  reach a NIF's own work or an outside program's: those are still checked by what they did, or on
  the clock with room (§2).
- The frame test counts the loop's work, the highlighter's look-up for a repaint and a Down, and
  what a typed character's frame waits for in the highlighter and the buffer; the test gives each
  number, measured, and the regression each bound catches. Two of those regressions never reached
  the clock bound: every span taken from the highlighter (4.8 million reductions against 1.2
  million, 105 ms against 150) and a look-up widened by a long declaration (90,000 against 1,000,
  13 ms). Under 24 CPU burners (load 32 on 8 cores) the old test failed both its cases in three
  runs of three, and the new one passed every time.
- What a typed character's frame waits for grows with the file (BUG-35). Its bound is a ratchet,
  set at about 2.7 times today's count, until that is fixed.
- Ten test files still hold a clock check (§7).

## Amendment — 2026-12-11, the same day: a BIF's work isn't counted either; a call trace checks what the code did (BUG-36)

`long_line_loop_test.exs`'s non-ASCII check moved under §7, after it failed once under load
(`ja.txt: frame 42 ms (ASCII 6)`). Counting it found a gap:

- **A BIF's work inside one call isn't in the count.** The regression the check was written for
  (52ecdfc: `Geex.Ascii`'s byte sets handed to `:binary.match` as lists, so the BIF compiled one
  on every call, about two a character) costs the same reductions either way: a French frame 1.39
  million, in 28 ms against 7. Unloaded, the clock check no longer caught it either: 28 ms is
  under its 30 ms floor.
- **So the check is two.** The work a frame and a typed key cost, in reductions, the loop's and
  the buffer's, the least of five, under 8 times an ASCII file's (5.4 measured; a grapheme costs
  more than a byte, in proportion to the line). And what the frames did, by a call trace
  (`:erlang.trace/3` on the loop and the buffer, `:erlang.trace_pattern/3` on `:binary`'s
  `match`, `matches` and `split`): every pattern they were given is compiled, a binary, or a list
  of a few. Each fails under the mutation that brings its regression back: the byte sets left
  uncompiled (the trace sees them), and a walk made quadratic (16.8 times ASCII).
- A trace is global: the check turns it off in an `after`, in a sync module, and waits for
  `:erlang.trace_delivered/1` before it reads what was collected.
- Ten test files still hold a clock check, as before: `long_line_loop_test.exs` is still one,
  for three of its tests, untouched.
- (2026-12-12: the trace is `Geex.Cost.calls/4` now, and `size_cost_test.exs` uses it for the same
  reason: one walk of a text by a BIF is a few thousand reductions, which no bound on a frame's work
  can see. [ADR-0058](0058-the-document-in-pieces-undo-from-a-kept-state.md)'s fourth amendment.)

## Amendment — 2026-12-12: no test reads the clock for a cost; silence isn't an event; one deadline (BUG-50)

- **The last cost checks count work (§7),** nine files of them. Each bound is in reductions, some
  against the same work without the case, with what it costs and what the regression costs beside
  it. The captAInHook payload's two, which timed an outside program, are checked by what it did: how
  many connections a geex that never answers gets, and that the payload ends at all.
- **What that found.** A check on the clock keeps the quickest of a few runs, so as not to count
  waiting. Where only the first does the work, it checks the others: a quote typed at the end of a
  2 MB line took 183 ms under a bound of 50 (BUG-50). A count needs one run.
- **A count doesn't show garbage.** A long list costs few reductions to build and much time to
  collect. The code before BUG-17's fix and before BUG-50's costs about three times the reductions
  of the code after, and 145 and 12 times the time. A bound there sits between the two, and says
  why it is so near.
- **Silence isn't an event (§3).** Two helpers took a quiet 200 and 700 ms for the end of what they
  waited for. A search for a million matches takes longer than that, so the test of its frame drew
  none of them, and passed with every match of the line read. They wait now until the loop's state
  says no search runs, and for the render of the text as saved.
- **One deadline for every wait:** 30 s, set in `test_helper.exs`, for `assert_receive` and for
  `Geex.Wait.until/2` (`test/support/wait.ex`), which asks again and again for what no message
  tells. 95 waits had one of their own, most of 5 s or less, and on a machine with no time to spare
  reading the tree's files took longer. A deadline is what a failure costs, never a measure, so no
  test sets one.
