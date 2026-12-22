---
name: mneme-engine
description: The Mneme self-improving cache protocol — how to read the cache, when to save a learning (the relevance gate), the note schema, the lean-index and dedupe rules, and how skills read/write the cache. Use when capturing a learning to Mneme, writing a cache note by hand, pruning the cache, or building a skill that reads or writes Mneme.
---

# Mneme engine — the loop protocol

Mneme makes Claude Code compound: a persistent cache loads into every chat, and each chat can write durable learnings back so the next chat starts ahead. This skill is the manual for doing that well.

## Where the cache lives

- **Global** (loads in every chat on this machine): `~/.claude/mneme/cache/`
- **Project overlay** (loads on top, when present): `<project>/.mneme/cache/`
- Each cache dir has an `INDEX.md` (the lean, always-loaded summary) plus one file per note.
- This is separate from Claude Code's built-in auto-memory. Do not conflate them.

## Conversation is the interface (recognize intent, do the work yourself)

The user should never have to learn a command. Recognize natural-language intent and perform the operation yourself — the slash commands are optional equivalents, not a requirement.

- **Save** — "remember that…", "keep in mind…", "for future reference…", "don't forget…", or any stated durable preference or fact → write the note yourself per this skill (same as `/mneme:remember`), applying the relevance gate. Confirm in one short sentence.
- **Recall** — "what do you know about…", or any question the cache would answer → search the cache and answer on your own (same as `/mneme:recall`), before answering from scratch.
- **Forget** — "forget what I said about X" → find that note and remove it, updating `INDEX.md`.
- **Tidy** — "clean up your memory", "tidy up" → prune duplicates and stale notes (same as `/mneme:status prune`); always confirm before deleting.
- **Review captured notes** — see the distiller section: offer to fold pending auto-captures into memory conversationally, then promote the approved ones yourself (same as `/mneme:review`).

## The loop

1. **Load** — the SessionStart hook injects both INDEX.md files + this protocol at the start of every chat. The index is what you always see; note bodies are read on demand.
2. **Use** — treat the loaded notes as known context. Read a full note file when its index line is relevant to the task.
3. **Capture** — when you learn something worth keeping, write it back (see the gate below).
4. **Grow** — the next chat loads the bigger, better cache.

## The relevance gate (the single most important rule)

Before writing ANYTHING, ask: **would this help a different future chat?**
A learning qualifies only if it is both:
- **Durable** — still true tomorrow and next month, not a transient detail of this chat.
- **Reusable** — useful beyond this one conversation (a fact, a preference, a repeatable pattern, a reference), not a one-off result.

If it fails either test, do not save it. A cache full of junk is worse than a small one: the index gets long, and a long index stops loading.

Good saves: a stable preference ("Jerry wants bullets, not prose"), a hard-won fact about a system, a reusable procedure, a pointer to a resource.
Bad saves: "the build passed just now", "the file is currently open", anything tied to this chat only.

## Note schema

One fact per file. Filename: `<type>-<kebab-slug>.md`.

```
---
name: <kebab-slug>
description: <one line — this is exactly what shows in INDEX.md>
type: fact | preference | pattern | reference | project
source: auto | (omit for hand-saved)
---
<the durable, reusable content. Keep it tight. Link related notes with [[other-slug]].>
```

`source` is optional provenance: `auto` marks a note the background distiller captured; omit the line entirely for notes saved by hand via `/mneme:remember`.

Types:
- **fact** — something true about the world, a system, a person.
- **preference** — how the user wants things done.
- **pattern** — a reusable procedure or playbook ("how to do X").
- **reference** — a pointer to a resource (path, URL, tool, doc).
- **project** — ongoing work, goals, or constraints not derivable from the code.

## INDEX.md — keep it lean

`INDEX.md` is injected into every chat, so it is the budget that matters. Rules:
- One bullet per note: `- [<Title>](<file>.md) — <description>`.
- Put detail in the note body, never in the index line.
- If the index grows past ~180 lines or ~20 KB, prune (run `/mneme:status prune`). Claude Code cuts any one hook's text at about 10,000 characters, so the loader sends a big index in two parts, without the file names. Past two parts, the last notes are left out.

## Cross-ref on write — keep the cache a graph

A note is worth more when it is connected. When `/mneme:remember` writes a note, it then links it to at most **3** existing notes it is genuinely related to (shared terms or the same `type`), adding the `[[slug]]` both directions via the tested `lib/links.sh` helper. The cap protects the lean index. Links live on a `Related:` line in the body; bodies are never injected, only the index is.

## The timeline log (`log.md`)

Each cache dir has an append-only `log.md` — one line per mutating action (`remember`, `promote`, `prune`, `recall-filed`, `lint-fix`). It is written by the commands via `lib/log.sh` (`mneme_log_append`) and read by `/mneme:status` (`mneme_log_tail`). Like note bodies, **`log.md` is never injected into a chat** — only `INDEX.md` loads. It is created lazily on the first write, so a fresh cache has none.

## Dedupe on write

Before creating a note, glob the cache dir and grep for the same topic. If a note already covers it, UPDATE that file (and its index line) instead of adding a near-duplicate. Merge, do not multiply.

## Pruning and linting

`/mneme:status prune` is the light pass: remove near-duplicates, notes no longer true, and low-value notes that never get used (always confirm before deleting). `/mneme:lint` is the heavy audit: it reports dead `[[links]]`, orphan notes, INDEX-vs-files drift (mechanical, via the lib) plus contradictions and stale claims (semantic, by reading), and applies fixes only on confirmation. Both keep the index honest.

`/mneme:recall` can also grow the cache: when it answers by synthesizing across two or more notes, it offers (opt-in) to file that synthesis back as a new, cross-referenced note. Recall is read-only unless you accept.

## How a skill reads or writes the cache

Any skill in the bay can join the loop:
- **Read:** glob `~/.claude/mneme/cache/*.md` (and the project overlay) and read the notes relevant to its job. The index lines are already in context.
- **Write:** follow the schema above, or just call `/mneme:remember "<learning>"`, which applies the gate, dedupes, writes the note, and updates the index for you.

## Automatic capture — the distiller (ON by default)

A background distiller catches learnings on chats where nobody saved anything. It is **on by default**, and it never writes straight into the trusted cache — captured notes wait in an inbox until you pull them.

- **Trigger:** `SessionEnd`. When a session closes, the distiller reads the transcript.
- **Model:** Sonnet 5 (`claude-sonnet-5`), run headless — the relevance gate needs judgment, and smaller tiers under-capture (Haiku scored 0/3 on planted durable facts in testing). Set `MNEME_DISTILL_MODEL` to override. It applies the same relevance gate and is shown the current index so it dedupes instead of piling on.
- **Capture to the inbox, pull on demand:** distilled notes land as markdown in `~/.claude/mneme/inbox/` (a sibling of `cache/`) with `source: auto` in their frontmatter. The loader does NOT read the inbox, so auto-captured material never enters a chat until you promote it. Pull anytime with `/mneme:review` (keep/discard, dedupe + promote), or just open the folder and read the markdown yourself.
- **Promote conversationally — don't make review a chore.** A non-technical user will never run `/mneme:review`, so the inbox would rot. Instead: when the loaded context reports pending auto-captured notes (the loader can surface a count), offer once, at a natural moment, in plain words — "I've jotted down a few things from our recent chats; want me to fold the useful ones into memory?" Then read the inbox, walk the user through the useful ones, and promote the approved notes yourself (apply the gate + dedupe, move into the cache, update `INDEX.md`, log the promotion — exactly what `/mneme:review` does). Never make the user learn the word "inbox" or the command.
- **Min-session gate:** trivially short sessions (under ~1500 chars of real conversation; override `MNEME_DISTILL_MIN_CHARS`) are skipped — no model call.
- **Recursion guard:** the headless call sets `MNEME_DISTILL=1`; the distiller exits immediately if it sees that var, so the child session can never re-trigger it.
- **Disable:** `echo 'distill=off' >> ~/.claude/mneme/config` (or `MNEME_DISTILL_ENABLED=0`). Re-enable by removing that line.

## Two tiers: cache and wiki

Mneme has two tiers on one engine. **Tier 1 — the cache** (everything above): lean, gate-kept, injected into every chat. **Tier 2 — a wiki**: a per-corpus knowledge base built from documents, read on demand and **never injected** (the loader only names the corpora). A wiki can be large; the cache must stay lean. Build one with `/mneme:ingest <source> --wiki <name>`, query it with `/mneme:recall "<q>" --wiki <name>`, audit it with `/mneme:lint --wiki <name>`. Governed by the `mneme-wiki` skill.

## The loop engine

`/mneme:loop` drives a single goal to completion: it primes from the cache, then runs plan -> act -> verify -> repeat against a success criterion YOU state, capturing learnings each pass. It is the active counterpart to the cache. The cache is memory across chats (the outer loop); the loop engine is iterate-to-done within a task (the inner loop). Because each pass reads and writes the cache, the same goal run twice gets faster and future tasks inherit what it learned. It always stops honestly: success (verified), stuck (no progress, it asks for help), or incomplete (hit the iteration cap).

## Commands

- `/mneme:remember "<learning>" [--project]` — save a learning (applies the gate + dedupe).
- `/mneme:recall "<query>"` — search the cache.
- `/mneme:status [prune] [--project]` — status, health, auto-capture state, and pruning.
- `/mneme:lint [--project]` — read-only audit (dead links, orphans, INDEX drift, contradictions); fixes on confirmation.
- `/mneme:ingest <source> [--wiki <name>] [--project]` — ingest a document into a wiki (Tier 2 knowledge, never injected).
- `/mneme:review` — review pending auto-distilled notes; promote or discard each.
- `/mneme:loop "<goal>" --done "<criterion>" [--max N]` — drive a goal to completion, verifying each pass.
