#!/usr/bin/env python3
"""SessionStart hook: print a bounded briefing (ROADMAP "Now", last handoff, active threads, git).
Claude Code adds what this prints to the session's context. Reads files only; writes nothing; no network.
Adapted from the harness kit in the owner's "Claude Code project setup docs" chat (2026-12-20)."""
import json, os, re, subprocess, sys
from pathlib import Path

CAP = 6000  # characters, about 1.5k tokens
root = Path(os.environ.get("CLAUDE_PROJECT_DIR", ".")).resolve()

try:
    json.load(sys.stdin)
except Exception:
    pass


def section(path, heading, max_lines):
    if not path.exists():
        return ""
    out, on = [], False
    for ln in path.read_text(encoding="utf-8", errors="replace").splitlines():
        if ln.startswith("## "):
            if on:
                break
            on = ln[3:].strip().lower().startswith(heading.lower())
        if on:
            out.append(ln)
    return "\n".join(out[:max_lines])


def head(path, n):
    return "\n".join(path.read_text(encoding="utf-8", errors="replace").splitlines()[:n]) if path.exists() else ""


def git(*args):
    try:
        return subprocess.run(["git", *args], cwd=root, capture_output=True, text=True, timeout=5).stdout.strip()
    except Exception:
        return ""


parts = ["# Session briefing (from .claude/hooks/session_start.py; read before acting)"]
now = section(root / "ROADMAP.md", "Now", 40)
if now:
    parts.append(now)
hdir = root / ".context/handoffs"
handoffs = sorted((p for p in hdir.glob("*.md") if p.name != "README.md"), key=lambda p: p.stat().st_mtime) if hdir.exists() else []
if handoffs:
    parts.append(f"## Last handoff ({handoffs[-1].name})\n" + head(handoffs[-1], 40))
threads = root / ".context/threads/THREADS.md"
if threads.exists():
    rows = [l for l in threads.read_text(encoding="utf-8").splitlines()
            if l.startswith("|") and re.search(r"\|\s*(active|blocked|review)\s*\|", l, re.I)]
    if rows:
        parts.append("## Active threads\n" + "\n".join(rows[:12]))
branch = git("rev-parse", "--abbrev-ref", "HEAD")
if branch:
    status = git("status", "--short")
    parts.append(f"## Git\nbranch: {branch}\n" + git("log", "--oneline", "-5") + ("\nuncommitted:\n" + status[:600] if status else ""))
parts.append("Design: grep docs/design/platform-v3.md by decision number; never load it whole. "
             "Old sessions: grep .context/transcripts/; never load it whole.")
text = "\n\n".join(parts)
if len(text) > CAP:
    text = text[:CAP] + "\n...[briefing cut; read ROADMAP.md for more]"
print(text)
