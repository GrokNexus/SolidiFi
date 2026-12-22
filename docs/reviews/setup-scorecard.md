# Setup scorecard

How ready the repo is as a place to build in (not how ready the product is: ROADMAP.md section 1 has that).
Scored by the Claude session that built the setup, so it is a self-score; each line names its evidence so anyone can
check it. Update this file in place when a line changes.

Last scored: 2026-12-22.

| # | Criterion | Score | Evidence |
|---|---|---|---|
| 1 | The design has one home, byte-checked | 1 / 1 | Archive hash checked; built schema equals the last tested schema-v3.sql below its header; every imported file equals its source except the path fixes (scripts/import-v3.sh, scripts/test_import.sh) |
| 2 | Tests run green in the new layout | 0.5 / 1 | 15 of 17 functional suites pass. t18 and t19 fail, and fail the same way in the old folder (decisions 92 to 94, never run before). Scale runs (t05, t08, t17 scale) not run here |
| 3 | CI covers every check and is green | 0.5 / 1 | Workflows written and validated, every step run by hand here; never run on GitHub because nothing is pushed |
| 4 | A cold start works from the README | 1 / 1 | Fresh clone, normal user: every make target either works or says why it can't yet |
| 5 | The one-design rule is enforced by machine | 1 / 1 | check-repo.sh refuses numbered and copied design files; check_decisions.py: all 96 decisions marked Done name a test that exists |
| 6 | The agent harness fits the repo and is exercised | 0.75 / 1 | Hooks tested on real input in CI (scripts/test_hooks.py); rules, agents and skills written for this stack; not yet used by a real Claude Code session on a real change |
| 7 | The plan is honest and actionable | 1 / 1 | ROADMAP: real against mock, milestones with "done means", M1.3 corrected against decisions 92 and 93 |
| 8 | Docs and ADRs are consistent | 1 / 1 | Links checked by CI; decision counts and paths updated in place |
| 9 | Security hygiene | 0.5 / 1 | Secrets guard, .gitignore, SECURITY.md; the GitHub repo is public and no licence is chosen |
| 10 | Generators reproduce | 1 / 1 | make canvas regenerates the 24 canvas pages byte for byte; make tracker runs |
| | **Total** | **8.25 / 10** | |

## What closes the gap to 9 and above

| Item | Points | Who can close it |
|---|---|---|
| Fix t18 and t19 so all 17 functional suites pass, then run the scale suites | +0.5, part of +0.5 | A coding session, with the owner's yes (they test decisions 92 to 94) |
| Push, open the pull request, and see CI green on GitHub | +0.5 | The owner first: make the repo private (or say public is fine) |
| Choose a licence and repo visibility | +0.5 | The owner |
| Use the harness on a real change (M1.1) and fix what it gets wrong | +0.25 | The next coding session |
