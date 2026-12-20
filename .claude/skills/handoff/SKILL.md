---
name: handoff
description: Write a handoff so the next session, thread or agent can resume cold. Use at session end, before compacting, or when switching threads.
---
# Handoff

Write `.context/handoffs/<YYYY-MM-DD>_<thread-id>_<slug>.md`, 40 lines or fewer, for a reader with no context:

```
# Handoff: <thread-id>, <YYYY-MM-DD HH:MM>
Goal: <one line> (decisions: ..., milestone: M..)
State: done | in progress | blocked
Done this session: <outcomes, not activity> (files: ...)
Decisions made and why: <decision> because <reason> (platform-v3 decision N or ADR NNNN if recorded)
Open questions or blockers:
Next 3 steps (exact):
Gotchas:
Verify with: <commands, e.g. make test T=t07>
```

Then update this thread's row in ROADMAP "Now" and in `.context/threads/THREADS.md`, and append one line to
`.context/sessions/INDEX.md`: `YYYY-MM-DD | <thread-id> | <outcome> | handoff: <file>`.
No code, logs or secrets in the handoff: point to files and commands.
