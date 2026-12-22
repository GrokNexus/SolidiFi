#!/usr/bin/env python3
"""Checks the decision log against the tests: every decision in docs/design/platform-v3.md section 3 whose status
starts with "Done" must name at least one test (t01 to t99) in its "Test that proves it" column, and every test it
names must exist in engine/tests. This is the repo's version of "every requirement has a test" (ADR 0006).

Exits 0 with a notice when platform-v3.md is not in the repo yet (before the v3 import).
Usage: python3 scripts/check_decisions.py [path to platform-v3.md]"""
import re, sys
from pathlib import Path

REPO = Path(__file__).resolve().parent.parent
doc = Path(sys.argv[1]) if len(sys.argv) > 1 else REPO / "docs/design/platform-v3.md"
if not doc.exists():
    print("check_decisions: platform-v3.md not in the repo yet; skipped")
    sys.exit(0)

tests = {p.name[:3] for p in (REPO / "engine/tests").glob("t[0-9][0-9]_*.py")}
text = doc.read_text(encoding="utf-8")
m = re.search(r"^## 3\. .*?$(.*?)(?=^## \d)", text, re.M | re.S)
if not m:
    print("check_decisions: section 3 (decision log) not found"); sys.exit(1)

rows, problems = 0, []
for line in m.group(1).splitlines():
    cells = [c.strip() for c in line.strip().strip("|").split("|")]
    if len(cells) < 5 or not re.fullmatch(r"\d+[a-z]?", cells[0]):
        continue
    rows += 1
    num, test_col, status = cells[0], cells[3], cells[4]
    if not status.lower().startswith("done"):
        continue
    named = set(re.findall(r"\bt(\d{2})\b", test_col))
    if not named:
        problems.append(f"decision {num} is Done but names no test")
    for n in sorted(named):
        if tests and f"t{n}" not in tests:
            problems.append(f"decision {num} names t{n}, which is not in engine/tests")

print(f"check_decisions: {rows} decisions read, {len(problems)} problem(s)")
for p in problems:
    print("  - " + p)
sys.exit(1 if problems else 0)
