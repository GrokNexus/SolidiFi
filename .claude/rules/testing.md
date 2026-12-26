---
paths:
  - "engine/tests/**"
---
# Test rules (load when touching engine/tests)

- Each test writes result files with `"pass"` at the top (use `tests/common.finish`). `run_all.py` fails a test whose
  file says false or is missing, whatever its exit code (ADR 0004).
- Each test runs on its own fresh database built from the one schema. Tests never depend on each other's data.
- Name the decision a check proves in the check's key or a comment (for example `d74_refuses_cc_outside_entity`), and
  put the test in that decision's row in platform-v3.md section 3.
- Data is synthetic. Never commit a real company's data without the owner's written yes.
- Never weaken a check, widen a tolerance, skip or delete a test to make it pass. If a test is wrong, say why in the
  commit and in platform-v3.md.
- Deterministic: fixed dates, seeded randomness, no network.
- A new test file joins a lane in `run_all.py` (a file in no lane still runs, but alone and last). A test that seals
  history (`ul.seal_mark`, `ul.seal_advance`) goes in `SOLO`: the sealer waits for every open transaction in the cluster.
