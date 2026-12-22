#!/usr/bin/env python3
"""PreCompact and SessionEnd hook: save the whole session (your prompts, Claude's replies, one line per tool call) as
Markdown in .context/transcripts/ (gitignored, never committed, never loaded automatically; grep it).
Usage in settings: archive_transcript.py <pre-compact|session-end>. Writes only inside .context/; no network."""
import json, os, sys, datetime
from pathlib import Path

root = Path(os.environ.get("CLAUDE_PROJECT_DIR", ".")).resolve()
label = sys.argv[1] if len(sys.argv) > 1 else "event"
try:
    data = json.load(sys.stdin)
except Exception:
    sys.exit(0)
src = data.get("transcript_path")
sid = (data.get("session_id") or "unknown")[:8]
if not src or not Path(src).exists():
    sys.exit(0)
sys.path.insert(0, str(Path(__file__).resolve().parent))
try:
    from transcript_to_md import convert
except Exception:
    sys.exit(0)
outdir = root / ".context/transcripts"
outdir.mkdir(parents=True, exist_ok=True)
day = datetime.date.today().isoformat()
out = outdir / f"{day}_{sid}.md"          # one file per session, overwritten with the latest full copy
out.write_text(convert(Path(src)), encoding="utf-8")
if label == "session-end":
    idx = root / ".context/sessions/INDEX.md"
    idx.parent.mkdir(parents=True, exist_ok=True)
    existing = idx.read_text(encoding="utf-8") if idx.exists() else "# Session index (one line per session)\n\n"
    if out.name not in existing:
        idx.write_text(existing + f"{day} | session {sid} | transcript: .context/transcripts/{out.name}\n", encoding="utf-8")
sys.exit(0)
