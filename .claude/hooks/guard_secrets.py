#!/usr/bin/env python3
"""PreToolUse hook (Write|Edit): refuse to write text that looks like a secret into a file.
Reads the tool input only; writes nothing; no network."""
import json, re, sys

try:
    data = json.load(sys.stdin)
except Exception:
    sys.exit(0)
ti = data.get("tool_input", {}) or {}
text = "\n".join(str(ti.get(k, "")) for k in ("content", "new_string"))
path = str(ti.get("file_path", ""))
if path.endswith((".env", ".env.local")) or "/.env" in path:
    sys.exit(0)  # .env files are gitignored
PATTERNS = [
    r"AKIA[0-9A-Z]{16}",                                  # AWS access key id
    r"-----BEGIN (RSA |EC |OPENSSH )?PRIVATE KEY-----",
    r"sk-[A-Za-z0-9_\-]{32,}",                            # common API key shape
    r"gh[pousr]_[A-Za-z0-9]{36}",                         # GitHub tokens
    r"xox[baprs]-[A-Za-z0-9\-]{10,}",                     # Slack tokens
    r"postgres(ql)?://[^:\s/]+:[^@\s]+@",                 # connection string with a password
]
for p in PATTERNS:
    if re.search(p, text):
        sys.stderr.write(f"Blocked: content looks like a secret (pattern {p}). Put it in .env and refer to it by name.\n")
        sys.exit(2)
sys.exit(0)
