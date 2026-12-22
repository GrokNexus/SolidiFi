# .context: memory for AI sessions working on this repo

| Path | What | Committed | Loaded automatically |
|---|---|---|---|
| handoffs/ | resume notes of 40 lines or fewer (skill `handoff`) | yes | the latest one, by the session start hook |
| threads/THREADS.md | registry of parallel threads | yes | active rows, by the session start hook |
| sessions/INDEX.md | one line per session | yes | no |
| transcripts/ | whole sessions as Markdown, written by the archive hook on your computer | no (gitignored) | never; grep it |

Find an old decision: `grep -ril "<keyword>" .context/transcripts/ | head`. Product decisions themselves belong in
docs/design/platform-v3.md section 3; a transcript is only where to look for how one was reached.
