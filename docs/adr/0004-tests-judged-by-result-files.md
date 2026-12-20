# 0004. A test passes only when its exit code and its result files agree

- Status: Accepted (carried over from v3, platform-v3.md section 12 item 65)
- Date: 2026-12-19
- Rests on platform decisions: none

## Context

On 2026-12-19 a run judged by exit codes alone reported t07, t12 and t17 as passing while their own result files said
they failed.

## Decision

Every test writes result files with `"pass"` (or `"ok"`) at the top. `engine/tests/run_all.py` passes a test only when
it exits 0 and every result file it wrote in that run says true. Each test runs on its own fresh database.

## Consequences

A test that forgets to write its verdict fails, which is the safe direction. CI keeps the result files and logs as
artifacts so a failure can be read without rerunning.
