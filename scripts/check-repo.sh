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

# Secrets never go in the repo.
sec=$(echo "$files" | grep -E '(^|/)\.env$|\.pem$|id_rsa|\.key$' || true)
[ -z "$sec" ] || bad "secret-looking files: $sec"

# Code is not tied to a folder on one machine.
fixed=$(grep -rnE "/home/user/v2|/mnt/project-files|/mnt/user-data" engine db tools web --include='*.py' --include='*.sh' --include='*.js' 2>/dev/null || true)
[ -z "$fixed" ] || bad "fixed machine paths in code: $fixed"

# Shell scripts parse; Python compiles.
for s in $(echo "$files" | grep -E '\.sh$'); do sh -n "$s" || bad "shell syntax: $s"; done
python3 -m compileall -q engine db tools web >/dev/null || bad "python does not compile"

[ $fail = 0 ] && echo "check-repo: ok"
exit $fail
