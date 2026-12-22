#!/bin/sh
# Brings the live v3 design (code, schema parts, tests, design docs) into this repo's layout. Run it ONCE, from the
# session or machine that holds the universal-ledger-vnext folder, then run `make test` and commit the result.
#
#   sh scripts/import-v3.sh /mnt/project-files/universal-ledger-vnext
#
# It copies only the live v3 files (platform-v3.md section 1 lists them). Superseded drafts stay where they are
# (docs/history.md says what was left out and why). After this import the repo is the one home of the design:
# later changes are made here, never in the old folder, so there is never a second copy to keep in step.
#
# What it does, in order:
#   1. copies the files into place (table below)
#   2. checks v2-draft.sql here equals the copy inside the last tested schema-v3.sql; takes the tested one if not
#   3. replaces the one fixed import path the tests use ('/home/user/v2/link-model') with UL_ROOT
#   4. lists any other fixed path left in the code, and anything in link-model/ it did not copy
#   5. builds db/build/schema-v3.sql and checks it equals the last tested schema-v3.sql below its header
#   6. byte-compiles every Python file
# It changes nothing outside this repo and never deletes anything in the source folder.
#
#   source (universal-ledger-vnext/)            -> here
#   link-model/sql/10,20,25,30-*.sql            -> db/parts/
#   docs/schema/snapshot-delta.sql              -> db/parts/
#   link-model/ulp/                             -> engine/ulp/
#   link-model/packs/                           -> engine/packs/
#   link-model/tests/ (not run_all.py, setup_db.sh: this repo has its own)
#                                               -> engine/tests/
#   link-model/gen_schema_md.py                 -> db/tools/
#   link-model/platform-v3.md                   -> docs/design/
#   conversation.md                             -> docs/design/
#   docs/snapshot-design.md                     -> docs/design/reference/
#   docs/ux-review.md, accountant-review-pack.md -> docs/reviews/
#   ui/                                         -> web/canvas/
#   tracker/                                    -> tools/tracker/
set -e
SRC=${1:?usage: sh scripts/import-v3.sh <path to the universal-ledger-vnext folder>}
REPO=$(cd "$(dirname "$0")/.." && pwd)
LM=$SRC/link-model
warn=0
say() { echo "import-v3: $*"; }
need() { [ -e "$1" ] || { say "missing $1"; exit 1; }; }
tree() {   # tree <from dir> <to dir>: copies a folder, leaving out caches, results and logs
  mkdir -p "$2"
  (cd "$1" && tar cf - --exclude=__pycache__ --exclude='*.pyc' --exclude=results --exclude='*.log' --exclude=.pytest_cache .) | (cd "$2" && tar xf -)
}

need "$LM/platform-v3.md"; need "$LM/schema-v3.sql"; need "$LM/ulp/engine.py"; need "$LM/ulp/consolidation.py"

# 1. copy
for f in 10-link-model-delta.sql 20-engine.sql 25-v3.sql 30-roles.sql; do need "$LM/sql/$f"; cp "$LM/sql/$f" "$REPO/db/parts/$f"; done
need "$SRC/docs/schema/snapshot-delta.sql"; cp "$SRC/docs/schema/snapshot-delta.sql" "$REPO/db/parts/snapshot-delta.sql"
tree "$LM/ulp" "$REPO/engine/ulp"
tree "$LM/packs" "$REPO/engine/packs"
T=$(mktemp -d); tree "$LM/tests" "$T"; rm -f "$T/run_all.py" "$T/setup_db.sh"; tree "$T" "$REPO/engine/tests"; rm -rf "$T"
[ -f "$LM/gen_schema_md.py" ] && cp "$LM/gen_schema_md.py" "$REPO/db/tools/gen_schema_md.py"
cp "$LM/platform-v3.md" "$REPO/docs/design/platform-v3.md"
[ -f "$SRC/conversation.md" ] && cp "$SRC/conversation.md" "$REPO/docs/design/conversation.md"
[ -f "$SRC/docs/snapshot-design.md" ] && cp "$SRC/docs/snapshot-design.md" "$REPO/docs/design/reference/snapshot-design.md"
for f in ux-review.md accountant-review-pack.md; do [ -f "$SRC/docs/$f" ] && cp "$SRC/docs/$f" "$REPO/docs/reviews/$f"; done
[ -d "$SRC/ui" ] && tree "$SRC/ui" "$REPO/web/canvas"
[ -d "$SRC/tracker" ] && tree "$SRC/tracker" "$REPO/tools/tracker"
rm -f "$REPO/engine/ulp/.gitkeep" "$REPO/engine/packs/.gitkeep" "$REPO/web/canvas/.gitkeep" "$REPO/tools/tracker/.gitkeep" "$REPO/db/tools/.gitkeep"
say "copied"

# 2. the v2 part: the tested copy is the one inside schema-v3.sql (same extraction the old build script used)
V2=$(mktemp)
awk '/^-- ==== part: v2-draft.sql ====/{on=1; getline; next} /^-- ==== part: snapshot-delta.sql ====/{on=0} on' "$LM/schema-v3.sql" | sed '$d' | sed '$d' > "$V2"
if cmp -s "$V2" "$REPO/db/parts/v2-draft.sql"; then say "v2-draft.sql equals the tested copy"
else cp "$V2" "$REPO/db/parts/v2-draft.sql"; say "v2-draft.sql differed from the tested copy: replaced with the tested one"; fi
rm -f "$V2"

# 3. fixed paths from the old folders
#    - the tests' import line: '/home/user/v2/link-model' becomes UL_ROOT (set by run_all.py; '.' when run from engine/)
#    - result files written under /home/user/v2/link-model/results become results/ (tests run with engine/ as cwd)
#    - the canvas generator's /home/user/ui/src/ becomes src/ (make canvas runs it from web/canvas/)
#    - the tracker's project-folder root becomes the repo root
grep -rl --include='*.py' "/home/user/v2/link-model" "$REPO/engine" "$REPO/db/tools" 2>/dev/null | while read -r f; do
  sed -i -e "s#'/home/user/v2/link-model'#__import__('os').environ.get('UL_ROOT', '.')#g" -e "s#/home/user/v2/link-model/##g" "$f"
done
[ -f "$REPO/web/canvas/ds_build.py" ] && sed -i "s#/home/user/ui/src/#src/#g" "$REPO/web/canvas/ds_build.py"
if [ -f "$REPO/tools/tracker/build.py" ]; then
  sed -i -e "s#^P='/mnt/project-files/universal-ledger-vnext/'#import os; R = os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', '..')#" \
         -e "s#P+'link-model/platform-v3.md'#os.path.join(R, 'docs/design/platform-v3.md')#g" \
         -e "s#P+'link-model/results/run_all.json'#os.path.join(R, 'engine/results/run_all.json')#g" "$REPO/tools/tracker/build.py"
fi
say "fixed paths replaced (UL_ROOT, results/, src/, repo root)"

# 4. anything still tied to the old folders
left=$(grep -rnE "/home/user/|/mnt/project-files|/mnt/user-data" "$REPO/engine" "$REPO/db/tools" "$REPO/web/canvas" "$REPO/tools" \
       --include='*.py' --include='*.sh' --include='*.js' --include='*.json' 2>/dev/null || true)
if [ -n "$left" ]; then warn=1; say "fixed paths still in the code (fix each before calling the import done):"; echo "$left"; fi
for e in "$LM"/*; do
  b=$(basename "$e")
  case "$b" in ulp|packs|tests|sql|schema-v3.sql|schema-v3.md|platform-v3.md|build_schema_v3.sh|gen_schema_md.py|results) ;;
    *) warn=1; say "not copied from link-model/: $b (decide: bring it in, or list it in docs/history.md)";; esac
done

# 5. the built schema must equal the tested one below its 3-line header
sh "$REPO/db/build_schema.sh"
tail -n +4 "$REPO/db/build/schema-v3.sql" > /tmp/built.sql; tail -n +4 "$LM/schema-v3.sql" > /tmp/tested.sql
if cmp -s /tmp/built.sql /tmp/tested.sql; then say "built schema equals the tested schema-v3.sql"
else warn=1; say "built schema DIFFERS from the tested schema-v3.sql (diff /tmp/built.sql /tmp/tested.sql)"; fi

# 6. compile
python3 -m compileall -q "$REPO/engine" "$REPO/db/tools" "$REPO/web/canvas" "$REPO/tools" >/dev/null && say "python compiles"

[ $warn = 0 ] && say "done, no warnings. Next: make db-local (or make db-up), then make test" \
             || say "done WITH WARNINGS above. Fix them, then make test"
