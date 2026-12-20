#!/usr/bin/env python3
"""Stop hook: if code changed (schema parts, engine, gateway, screens) but neither ROADMAP.md nor
docs/design/platform-v3.md changed, block the stop ONCE (exit 2) and ask Claude to update the docs in place.
Guarded by stop_hook_active so it can never loop. Reads git status only; writes nothing; no network."""
import json, os, subprocess, sys
from pathlib import Path

root = Path(os.environ.get("CLAUDE_PROJECT_DIR", ".")).resolve()
try:
    data = json.load(sys.stdin)
except Exception:
    sys.exit(0)
if data.get("stop_hook_active"):
    sys.exit(0)
try:
    r = subprocess.run(["git", "status", "--porcelain"], cwd=root, capture_output=True, text=True, timeout=5)
except Exception:
    sys.exit(0)
if r.returncode != 0:
    sys.exit(0)
changed = [l[3:].strip().strip('"') for l in r.stdout.splitlines() if l.strip()]
CODE = ("db/parts/", "engine/ulp/", "engine/packs/", "engine/tests/", "api/", "web/")
code = [p for p in changed if p.startswith(CODE) and not p.endswith(".md")]
if not code or any(p in ("ROADMAP.md", "docs/design/platform-v3.md") for p in changed):
    sys.exit(0)
sys.stderr.write(
    "Docs gate: code changed (" + ", ".join(code[:5]) + ("..." if len(code) > 5 else "") + ") but neither ROADMAP.md "
    "nor docs/design/platform-v3.md changed. Before stopping: update the decision row(s) in platform-v3.md section 3 "
    "and the ROADMAP 'Now' row in place (or use the doc-keeper agent). If this change truly needs no doc update, add a "
    "one-line note to the ROADMAP 'Now' row saying so.\n")
sys.exit(2)
