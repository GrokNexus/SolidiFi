# 0005. Which outside AI coding tools SolidiFi uses

- Status: Proposed
- Date: 2026-12-20
- Rests on platform decisions: none

## Context

SolidiFi is built by one person, mostly through Claude Code sessions. Five open-source tools were proposed for the
workflow on 2026-12-20. Each was read at its own GitHub page that day (README and, for gstack, its review and
careful skills, privacy and cut-list docs). None was installed or run.

| Tool | Repo, licence, state on 2026-12-20 | What it is |
|---|---|---|
| gstack | garrytan/gstack, MIT, about 145k stars, pushed daily | Claude Code skills (review, QA, ship, plan reviews) plus compiled helper tools and hooks |
| gbrain | garrytan/gbrain, MIT, about 35k stars, 0.x with frequent releases | Markdown notes indexed into PGLite or Postgres, served to agents over MCP |
| mem0 | mem0ai/mem0, Apache-2.0, about 71k stars | A memory library and hosted service for building agents that remember users |
| basic-memory | basicmachines-co/basic-memory, AGPL-3.0, about 5k stars | Markdown notes as agent memory over MCP, with a paid cloud |
| Minimal, Hider | kepano/obsidian-minimal and kepano/obsidian-hider, MIT | An Obsidian theme and a plugin that hides parts of Obsidian's interface |

What this repo already has: one design file with a numbered decision log, ADRs, CONTRIBUTING rules, CI that enforces
them, and project memory that carries across the Claude sessions that build it.

## Decision

1. **Adopt gstack's review ideas as text, not the install.** The `review` skill (`.claude/skills/review/SKILL.md`, pointed to from `CLAUDE.md`) carries a checklist adapted from gstack's
   checklist: gates first, evidence for every blocker, the four easy misses, plus this repo's ledger rules. Reasons not
   to install it into the repo or the cloud sessions:
   - Its skills call compiled tools under `~/.claude/skills/gstack/bin/` (built with Bun) and its setup adds hooks to
     the user's global `settings.json`, so the skill files do nothing useful copied on their own.
   - Its own published evals show the passive default install made no difference (82 of 120 vs 83 of 120 plain, 2
     December 2026) and the plan reviews have no measured gain yet. The measured gain is `/review --army` on gstack's
     own pull requests, at about 2.5 times the cost.
   - It uses `gh pr` commands and an update check against GitHub, and its second-model review sends code to another
     vendor's CLI under the user's login unless turned off.
   Trying the real `/review` on the founder's own computer remains open and needs the founder's yes (Bun, its setup
   script, hooks in global settings).
2. **Skip gbrain for now.** Its own README says to skip it when the notes fit cheaply in one prompt window. The
   design log and ADRs are a few files in git that search and grep already cover. Revisit if the design corpus grows
   past what a session can search, or as a reference when the product's knowledge graph (derived from the ledger,
   never edited directly) is built.
3. **Skip mem0.** It is a component for building agents with memory, not a tool for building SolidiFi. Its headline
   benchmarks are for the hosted platform, and its extraction sends text to a language model. If the product's AI
   later needs per-user preferences, judge it then against plain tables in the record; an answer about the ledger
   must cite claims, never a memory store.
4. **Skip basic-memory.** It duplicates the project memory and the in-repo docs. AGPL-3.0 means it must never be
   bundled into SolidiFi itself.
5. **Minimal and Hider are personal.** They change how Obsidian looks and nothing in the repo. If the founder reads
   this repo's docs in Obsidian, they can install both from Obsidian's own community stores.

## Consequences

Agents reviewing a diff here follow one written checklist that knows the ledger's rules, at no install cost and with
no code from these projects in the repo. Nothing new runs on any machine. If gstack is installed later on the
founder's computer, this ADR moves to Accepted or is replaced, and the review skill stays as the
repo-specific layer on top.
