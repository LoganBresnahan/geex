# geex — Documentation

geex is an **LLM-native text editor built on the BEAM**: one shared command path for
humans and LLMs, so undo, replay, collaboration, and provenance come almost for free.

If you read one thing, read **[vision.md](vision.md)**.

## Map

| Document | What it's for | Read when |
|---|---|---|
| **[vision.md](vision.md)** | The north star — what geex is & is not, the one shared path, the world-vs-brain boundary | First. Always. |
| **[roadmap.md](roadmap.md)** | What is built, what is open and what is parked, then the staged plan and the numbered items behind it. Its opening until 2026-12-12 is in [roadmap-history.md](roadmap-history.md) | You want to know what's next |
| **[../CHANGELOG.md](../CHANGELOG.md)** | What each release changed, for someone using geex: added and fixed, with the ADR or BUG behind each ([adr/0041](adr/0041-release-without-burrito.md)'s 2026-11-23 amendment) | You're upgrading, or want to know which release has a feature or a fix |
| **[install.md](install.md)** | Installing a release, where its files go, `geex self` (update, rollback, prune, uninstall), and registering the captAInHook payload | You're installing geex, or setting up attribution |
| **[bugs.md](bugs.md)** | Bugs found and not yet fixed, each with its verified cause | You hit something odd, or want to know what's open |
| **[bugs-fixed.md](bugs-fixed.md)** | Every bug fixed, with its cause and its fix | You meet a BUG number, or something looks like an old one |
| **[mcp-ai-integration.md](mcp-ai-integration.md)** | The AI layer as first designed: the two directions, transport layers, the MCP server, security, the extension/capability model, testing. Its Status says what is built, what is frozen and what isn't built | A `§N` sends you there, or you want the reasons behind the MCP server |
| **[stack.md](stack.md)** | How geex, pharos and captAInHook work together: each one's role, the rules between them, the connections, the cross-repo work in order | You're changing anything that crosses into pharos or captAInHook |
| **[stack-trial-hooks.md](stack-trial-hooks.md)** | The pharos trial's contract: the setup every run shares, and the one behaviour the compiler hook and pharos's hook both follow | You're building or running either hook, or the trial |
| **[testing.md](testing.md)** | Test strategy (the pyramid) + the append-only **verification log** of what's been hand-checked and called "good", and when | You want the test approach, or the history of what's verified |
| **[adr/](adr/)** | The decision ledger — every load-bearing decision, why, and its consequences | You're asking "why is it this way?" |
| **[notes.md](notes.md)** | The original design-space exploration: why BEAM, extension substrates, frontend options, the command system, the AI loop, TTY fundamentals | You want the background reasoning / the road not taken |
| **[research/](research/)** | Recovered background research (pharos-mcp study; AI-integration survey of Jido / balance_beam / instructor_ex / distributed Erlang) | You want the raw inputs behind a decision |
| **[evidence/](evidence/)** | Reproducible empirical evidence behind a decision (e.g. the Rung-2 OS-sandbox smoke test for [adr/0016](adr/0016-external-harness-integration.md)) | A decision cites a test/measurement |

## The one idea

Everything hangs off a single bet: **the command is the universal unit.** Human
keystrokes, LLM tool-calls, extensions, and remote collaborators all become the same
`%Command{}` value, run through one dispatcher into one undo history, each tagged with
provenance. The TUI, the MCP server, the AI features, collaboration, and the test
harness are all *consumers and projections* of that one object.

- **geex owns the *world*** (buffers, the shared path, undo/replay/collab/provenance).
- **The *brain* is bring-your-own** (agent orchestration, planning, context, cost).

See [adr/0002](adr/0002-commands-as-values.md), [adr/0003](adr/0003-one-shared-path.md),
[adr/0007](adr/0007-world-not-brain.md).

## Status

geex is released: [../CHANGELOG.md](../CHANGELOG.md) names the latest release and what each
one changed. Since [adr/0032](adr/0032-listener-first-agent-integration.md)
(2026-10-14), agents edit natively and geex records what they write, attributed through
captAInHook; the MCP door is frozen. The roadmap's [Where we are](roadmap.md#where-we-are) says
what's built and what's next, [testing.md](testing.md)'s verification log what was checked by
hand and when, and [bugs.md](bugs.md) what's open.

## Conventions

- **Decisions** live in `adr/` (numbered, dated, short). A decision that changes one
  supersedes it (link both ways), rather than editing history silently.
- **`§N`** references in the docs point to sections of `mcp-ai-integration.md` unless
  another file is named.
- Design docs cross-link by relative path so they're navigable from any entry point.
