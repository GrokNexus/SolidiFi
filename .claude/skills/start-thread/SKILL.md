---
name: start-thread
description: Open a parallel development thread (one goal, its own branch, registered file ownership) so several Claude sessions can build at once without colliding.
---
# Start a thread

1. Id: `T<NN>-<slug>`, next number in `.context/threads/THREADS.md`.
2. Write down: goal, decision numbers or milestone item, layers, files and folders it owns, branch.
3. Check the registry for overlap. Overlap: split differently, or queue it after the other thread. The large shared
   files (`db/parts/25-v3.sql`, `engine/ulp/engine.py`, platform-v3.md) get one owner at a time.
4. Create the branch (`claude/<slug>` in cloud sessions, `thread/T<NN>-<slug>` locally; a worktree if running side by
   side).
5. Add the row to THREADS.md and to ROADMAP "Now".
6. If the thread changes the `ledger.*` API or the gateway contract, land that change first in a small PR so others
   build against it.
7. Close: `reviewer` agent, merge, mark the row merged with the date, write a handoff.
