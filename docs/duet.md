# Running SolidiFi from Claude Duet

Claude Duet is where you talk and decide; Claude Code sessions are where the repo changes. When Duet starts work on
this repo, the task runs in a cloud Claude Code session that clones the repo, works on a branch and follows CLAUDE.md.

```
 You ──► Claude Duet (main channel: briefs, questions, approvals)
             │ starts a task per goal
     ┌───────┼────────┐
     ▼       ▼        ▼
  task T01  task T02  task T03     one branch each, registered in .context/threads/THREADS.md
     └──── meet only through ledger.*, the gateway contract and make test ────┘
                     ▼
   ROADMAP.md "Now" · THREADS.md · .context/handoffs/   (shared memory, in git)
```

## Standing rules you could give Duet

These are suggestions; Duet keeps a rule only when you set it yourself.

1. For SolidiFi, status comes from ROADMAP.md "Now" and `.context/threads/THREADS.md` in GrokNexus/SolidiFi, not from
   memory of the chat.
2. Every coding task names its decision number(s) or ROADMAP item and follows CLAUDE.md.
3. One task per goal; never two tasks on the same files at once.
4. Ask me before: merging to main, adding a dependency, changing the `ledger.*` API or the gateway contract in a
   breaking way, anything that costs money or touches a hosted environment.
5. When a task finishes, run the `reviewer` agent and report SHIP or FIX in five lines or fewer.

## Routines worth considering

| Routine | When | What it would do |
|---|---|---|
| Morning brief | weekdays | ROADMAP "Now", blocked threads, failing CI, the next three steps, in 8 lines |
| Docs drift | weekly | run `make check` on main; if it fails, start a task with skill `sync-docs` |
| Open-source watch | weekly | skill `scout-oss` in watchlist mode; report changes only |
| Thread health | while threads are active | per active thread: last commit, CI, blocker; flag anything idle over a day |

A routine that runs with nobody there can't approve anything, so rule 4 and the `ask` and `deny` lists in
`.claude/settings.json` stay the hard stops.
