#!/bin/sh
# Repo rules that CI enforces. Each rule says why it exists.
set -e
cd "$(dirname "$0")/.."
fail=0
bad() { echo "check-repo: $*"; fail=1; }
files=$(git ls-files --cached --others --exclude-standard 2>/dev/null || find . -type f -not -path './.git/*')

# Diagrams are text (tables, box drawings in fenced blocks). Images can't be zoomed or diffed.
img=$(echo "$files" | grep -E '^docs/.*\.(png|jpe?g|gif|svg|webp)$' || true)
[ -z "$img" ] || bad "images in docs/ (use text diagrams): $img"

# One design, updated in place. A second numbered copy of the design, schema or engine is never added.
dup=$(echo "$files" | grep -E '(^docs/design/.*-v[0-9]+.*\.md$|^db/parts/.*-v[0-9]+\.sql$|_v[0-9]{2}\.(html|py)$|(^|/)edits_v[0-9]+\.py$|(^|/)engine[0-9]+\.py$)' \
      | grep -vE '^docs/design/platform-v3\.md$|^db/parts/25-v3\.sql$|^engine/tests/regression_ref/' || true)
[ -z "$dup" ] || bad "a second versioned copy of the design (update the one file in place): $dup"

# Docs are not copied to be changed: no X_v2.md, X-new.md, X_old.md, X-final.md, "copy" files.
cpy=$(echo "$files" | grep -iE '\.md$' | grep -iE '(_v[0-9]+|-new|_new|_old|-old|-final|copy)\.md$' || true)
[ -z "$cpy" ] || bad "a copied doc (edit the original in place): $cpy"

# Secrets never go in the repo.
sec=$(echo "$files" | grep -E '(^|/)\.env$|\.pem$|id_rsa|\.key$' || true)
[ -z "$sec" ] || bad "secret-looking files: $sec"

# Code is not tied to a folder on one machine.
fixed=$(grep -rnE "/home/user/v2|/mnt/project-files|/mnt/user-data" engine db tools web --include='*.py' --include='*.sh' --include='*.js' 2>/dev/null || true)
[ -z "$fixed" ] || bad "fixed machine paths in code: $fixed"

# Relative links in Markdown point at files that exist.
links=$(echo "$files" | grep -E '\.md$' | python3 -c '
import re, sys, os
bad = []
for f in sys.stdin.read().split():
    if not os.path.isfile(f):
        continue
    text = open(f, encoding="utf-8", errors="ignore").read()
    text = re.sub(r"```.*?```", "", text, flags=re.S)          # links inside code blocks are examples
    for m in re.finditer(r"\]\(([^)#\s]+)(#[^)]*)?\)", text):
        t = m.group(1)
        if re.match(r"^[a-z]+://|^mailto:", t):
            continue
        if not os.path.exists(os.path.join(os.path.dirname(f), t)):
            bad.append(f + " -> " + t)
print("\n".join(bad))')
[ -z "$links" ] || bad "broken relative links: $links"

# Decision 104 (P0.12): money is rounded half to even everywhere. A bare round() in the schema rounds half away from
# zero, so it is refused outside the one function that implements half to even, comments, and a line marked
# "-- round-ok" with its reason (a display percentage in a ledger function, which cannot reach ul).
rnd=$(grep -nE '(^|[^_[:alnum:]])round\(' db/parts/*.sql | grep -vE '^[^:]+:[0-9]+:[[:space:]]*--' \
      | grep -v 'select round((n + case when r > 0.5' | grep -v -- '-- round-ok' || true)
[ -z "$rnd" ] || bad "plain round() in db/parts (use ul.round_half_even): $rnd"

# Shell scripts parse; Python compiles.
for s in $(echo "$files" | grep -E '\.sh$'); do sh -n "$s" || bad "shell syntax: $s"; done
python3 -m compileall -q engine db tools web .claude/hooks >/dev/null || bad "python does not compile"

[ $fail = 0 ] && echo "check-repo: ok"
exit $fail
