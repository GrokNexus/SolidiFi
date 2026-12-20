#!/usr/bin/env python3
"""Turn a Claude Code JSONL transcript into compact, greppable Markdown: prompts, replies, one line per tool call,
tool output cut to 200 characters, thinking dropped. CLI: python3 transcript_to_md.py <transcript.jsonl> [out.md]"""
import json, sys
from pathlib import Path

TOOL_ARG_MAX = 160
RESULT_MAX = 200


def _items(content):
    if isinstance(content, str):
        return [("text", content)]
    out = []
    for b in content or []:
        if not isinstance(b, dict):
            continue
        t = b.get("type")
        if t == "text":
            out.append(("text", b.get("text", "")))
        elif t == "tool_use":
            args = json.dumps(b.get("input", {}), ensure_ascii=False)
            out.append(("tool", f"-> `{b.get('name')}` " + (args[:TOOL_ARG_MAX] + "..." if len(args) > TOOL_ARG_MAX else args)))
        elif t == "tool_result":
            c = b.get("content")
            s = c if isinstance(c, str) else " ".join(x.get("text", "") for x in (c or []) if isinstance(x, dict))
            s = " ".join(s.split())
            out.append(("result", "   <- " + (s[:RESULT_MAX] + "..." if len(s) > RESULT_MAX else s)))
    return out


def convert(path):
    lines = [f"# Transcript {path.stem}\n"]
    for raw in path.read_text(encoding="utf-8", errors="replace").splitlines():
        try:
            rec = json.loads(raw)
        except Exception:
            continue
        role = rec.get("type") or rec.get("role")
        if role not in ("user", "assistant"):
            continue
        msg = rec.get("message") if isinstance(rec.get("message"), dict) else rec
        items = _items(msg.get("content"))
        if not items:
            continue
        only_results = all(k == "result" for k, _ in items)
        who = "You" if role == "user" and not only_results else ("Claude" if role == "assistant" else "")
        if who:
            lines.append(f"\n### {who}  {(rec.get('timestamp') or '')[:19].replace('T', ' ')}")
        lines.extend(s for _, s in items if s.strip())
    return "\n".join(lines) + "\n"


if __name__ == "__main__":
    md = convert(Path(sys.argv[1]))
    if len(sys.argv) > 2:
        Path(sys.argv[2]).write_text(md, encoding="utf-8")
    else:
        print(md)
