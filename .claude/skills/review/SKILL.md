---
name: review
description: Review a diff in this repo (yours before calling it ready, or someone else's when asked). Gates first, evidence for every blocker, then the ledger rules, then ordinary defects.
---
# Review a diff

Claude Code's built-in `/code-review` and `/security-review` can run first; this list is what they do not know about
this repo. (The evidence rule and the gate check are adapted from the review checklist in garrytan/gstack, MIT
licence; see ADR 0005. Moved here from CLAUDE.md so it loads only when reviewing.)

1. **Say the kind of diff first:** docs only, CI or tooling, schema, engine, screens, or mixed.
2. **Gates first.** A gate is anything that would have made this change fail: a test, an assertion, a tolerance, a
   result file's `"pass"`, a CI step, a `check-repo.sh` rule. Flag every hunk that removes, skips, loosens or
   short-circuits one: a deleted or skipped test, a widened tolerance, a test that can no longer fail, a result file
   written before the check runs, an exception swallowed, a CI step made optional. A gate change is the owner's call,
   never fixed silently, even when the commit message says it was measured.
3. **Ledger rules next:** floats for money, coalesced nulls, a new stored derived value, a write that bypasses the
   append-only claims or the gateway, a rounding rule other than half-even, a preparer able to approve, an agent able
   to post rather than propose.
4. **Then ordinary defects:** SQL built by string formatting, read-then-write races without a constraint, a new enum
   or status value not handled by every consumer (read the consumers outside the diff), call order around early
   returns, guards widened beyond the task.
5. **Evidence or it is not a blocker.** Each blocking finding gives `path:line`, the quoted line, and the input or path
   that triggers it. A verified defect is blocking; a guess is not a finding. One root cause is one finding.
6. **Before saying "no issues"** on a non-trivial diff, check the four easy misses: empty and special values (null vs
   zero vs missing), side effects on shared state, call order relative to returns and raises, and guard conditions that
   changed scope.

Output: `Review: N issues (X blocking, Y minor)`, then one line per issue with `path:line`, the problem and the fix.
No praise, no summary of the diff.

