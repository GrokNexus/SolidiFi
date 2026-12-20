#!/usr/bin/env python3
"""Exercises the four Claude Code hooks in .claude/hooks on real input: a throwaway git repo shaped like this one.
Run by CI and by `make test-harness`. Exits 1 if any hook does the wrong thing. Writes only in a temp folder."""
import json, os, shutil, subprocess, sys, tempfile
from pathlib import Path

REPO = Path(__file__).resolve().parent.parent
HOOKS = REPO / ".claude" / "hooks"
fails = []


def run(hook, payload, root, *args):
    env = dict(os.environ, CLAUDE_PROJECT_DIR=str(root))
    r = subprocess.run([sys.executable, str(HOOKS / hook), *args], input=json.dumps(payload), capture_output=True, text=True, env=env, timeout=30)
    return r.returncode, r.stdout, r.stderr


def expect(name, cond):
    print(("ok    " if cond else "FAIL  ") + name)
    if not cond:
        fails.append(name)


with tempfile.TemporaryDirectory() as d:
    root = Path(d)
    git = lambda *a: subprocess.run(["git", *a], cwd=root, capture_output=True, text=True, check=True)
    git("init", "-q")
    shutil.copy(REPO / "ROADMAP.md", root / "ROADMAP.md")
    (root / ".context/threads").mkdir(parents=True)
    shutil.copy(REPO / ".context/threads/THREADS.md", root / ".context/threads/THREADS.md")
    (root / ".context/handoffs").mkdir()
    (root / ".context/handoffs/2026-12-20_T01_demo.md").write_text("# Handoff: T01\nGoal: demo\n")
    (root / "engine/ulp").mkdir(parents=True)
    (root / "engine/ulp/engine.py").write_text("x = 1\n")
    git("add", "-A"); git("-c", "user.email=t@t", "-c", "user.name=t", "commit", "-qm", "init")

    # session start: briefing has the Now board, the handoff, the active thread and git, and stays under the cap
    code, out, _ = run("session_start.py", {}, root)
    expect("session_start exits 0", code == 0)
    expect("session_start shows ROADMAP Now", "## Now" in out and "Repo home" in out)
    expect("session_start shows the last handoff", "2026-12-20_T01_demo.md" in out)
    expect("session_start shows active threads", "T01-repo-home" in out)
    expect("session_start stays under its cap", len(out) <= 6100)

    # stop gate: quiet on a clean tree; blocks once on a code change without docs; never loops; quiet once docs move
    expect("stop gate quiet on a clean tree", run("stop_docs_gate.py", {}, root)[0] == 0)
    (root / "engine/ulp/engine.py").write_text("x = 2\n")
    code, _, err = run("stop_docs_gate.py", {}, root)
    expect("stop gate blocks a code change without docs", code == 2 and "Docs gate" in err)
    expect("stop gate never loops", run("stop_docs_gate.py", {"stop_hook_active": True}, root)[0] == 0)
    (root / "ROADMAP.md").write_text((root / "ROADMAP.md").read_text() + "\n")
    expect("stop gate quiet once ROADMAP changed", run("stop_docs_gate.py", {}, root)[0] == 0)
    git("add", "-A"); git("-c", "user.email=t@t", "-c", "user.name=t", "commit", "-qm", "code and docs")
    (root / ".context/handoffs/2026-12-20_T01_demo.md").write_text("# Handoff: T01\nGoal: changed\n")
    expect("stop gate ignores a docs-only change", run("stop_docs_gate.py", {}, root)[0] == 0)

    # secrets guard: refuses key shapes and passworded connection strings, allows ordinary text and .env
    for label, text in [("AWS key", "k='AKIA" + "ABCDEFGHIJKLMNOP'"), ("GitHub token", "t='ghp_" + "a" * 36 + "'"),
                        ("private key", "-----BEGIN " + "PRIVATE KEY-----"), ("DSN with password", "postgresql://app:" + "pw@db/lm")]:
        expect(f"secrets guard refuses {label}", run("guard_secrets.py", {"tool_input": {"file_path": "a.py", "content": text}}, root)[0] == 2)
    expect("secrets guard allows ordinary code", run("guard_secrets.py", {"tool_input": {"file_path": "a.py", "content": "PG = dict(host='/tmp')"}}, root)[0] == 0)
    expect("secrets guard allows .env", run("guard_secrets.py", {"tool_input": {"file_path": ".env", "content": "K=AKIA" + "ABCDEFGHIJKLMNOP"}}, root)[0] == 0)

    # transcript archive: Markdown in .context/transcripts, one index line, idempotent
    t = root / "t.jsonl"
    t.write_text("\n".join(json.dumps(r) for r in [
        {"type": "user", "timestamp": "2026-12-20T07:00:00Z", "message": {"role": "user", "content": "Build decision 92"}},
        {"type": "assistant", "timestamp": "2026-12-20T07:00:05Z", "message": {"role": "assistant", "content": [
            {"type": "text", "text": "Starting."}, {"type": "tool_use", "name": "Edit", "input": {"file_path": "db/parts/25-v3.sql"}}]}},
        {"type": "user", "message": {"role": "user", "content": [{"type": "tool_result", "content": "ok"}]}}]) + "\n")
    for _ in range(2):
        run("archive_transcript.py", {"transcript_path": str(t), "session_id": "abcdef1234"}, root, "session-end")
    md = list((root / ".context/transcripts").glob("*_abcdef12.md"))
    expect("archive writes one Markdown transcript", len(md) == 1 and "Build decision 92" in md[0].read_text() and "`Edit`" in md[0].read_text())
    idx = (root / ".context/sessions/INDEX.md").read_text()
    expect("archive adds one index line, once", sum("abcdef12" in l for l in idx.splitlines()) == 1)
    expect("archive ignores a missing transcript", run("archive_transcript.py", {"transcript_path": "/nope"}, root, "pre-compact")[0] == 0)

# settings.json points only at hooks that exist
s = json.load(open(REPO / ".claude/settings.json"))
cmds = [h["command"] for ev in s["hooks"].values() for m in ev for h in m["hooks"]]
missing = [c for c in cmds if not (HOOKS / c.split("/.claude/hooks/")[1].split('"')[0]).exists()]
expect("settings.json names only hooks that exist", not missing)

print(f"\n{'all hooks behave' if not fails else str(len(fails)) + ' failed'}")
sys.exit(1 if fails else 0)
