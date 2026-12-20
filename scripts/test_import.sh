#!/bin/sh
# Exercises scripts/import-v3.sh and engine/tests/run_all.py end to end on a stand-in v3 folder, against a real
# PostgreSQL 16 (PGHOST/PGPORT as for `make test`). Proves: files land in the layout; the tested v2 part wins; the
# fixed import path becomes UL_ROOT; stray files are reported; the built schema equals the tested one; run_all builds
# fresh databases and judges by result files (a test whose file says fail fails even though it exits 0).
# Writes only in a temp folder. Run by CI and by `make test-harness`.
set -e
REPO=$(cd "$(dirname "$0")/.." && pwd)
W=$(mktemp -d); trap 'rm -rf "$W"' EXIT
F=$W/src/universal-ledger-vnext; LM=$F/link-model
mkdir -p "$LM/sql" "$LM/ulp" "$LM/packs" "$LM/tests/regression_ref" "$F/docs/schema" "$F/ui/src/grids" "$F/tracker"
echo "create table ul.snap_probe(id int);" > "$F/docs/schema/snapshot-delta.sql"
echo "create table ul.link_probe(id int);" > "$LM/sql/10-link-model-delta.sql"
echo "create function ul.eng_probe() returns int language sql as 'select 2';" > "$LM/sql/20-engine.sql"
printf "create schema ledger;\ncreate function ledger.ping() returns int language sql as 'select 1';\n" > "$LM/sql/25-v3.sql"
echo "select 1;" > "$LM/sql/30-roles.sql"
# the "tested" schema, built the way the old build script did; its v2 part differs from the repo's by one comment,
# so the import must take the tested one
cp "$REPO/db/parts/v2-draft.sql" "$W/v2-tested.sql"; echo "-- tested copy" >> "$W/v2-tested.sql"
{ echo "-- header 1"; echo "-- header 2"; echo "-- header 3"
  for f in "$W/v2-tested.sql:v2-draft.sql" "$F/docs/schema/snapshot-delta.sql:snapshot-delta.sql" \
           "$LM/sql/10-link-model-delta.sql:10-link-model-delta.sql" "$LM/sql/20-engine.sql:20-engine.sql" \
           "$LM/sql/25-v3.sql:25-v3.sql" "$LM/sql/30-roles.sql:30-roles.sql"; do
    echo; echo "-- ==== part: ${f#*:} ===="; echo "set search_path = ul, public;"; cat "${f%%:*}"; echo
  done; } > "$LM/schema-v3.sql"
echo "# platform" > "$LM/platform-v3.md"; echo x > "$LM/build_schema_v3.sh"; echo x > "$LM/stray.txt"
printf "import sys\nsys.path.insert(0, '/home/user/v2/link-model')\nVERSION = 3\n" > "$LM/ulp/engine.py"
: > "$LM/ulp/__init__.py"; echo "X = 1" > "$LM/ulp/consolidation.py"; : > "$LM/packs/__init__.py"; echo "PACK = {}" > "$LM/packs/default.py"
: > "$LM/tests/__init__.py"; echo old > "$LM/tests/run_all.py"; echo old > "$LM/tests/setup_db.sh"
cat > "$LM/tests/t01_probe.py" <<'PY'
import sys, os, json, subprocess
sys.path.insert(0, '/home/user/v2/link-model')
from ulp.engine import VERSION
r = subprocess.run(['psql', '-qXAt', '-c', 'select ledger.ping() + ul.eng_probe()'], capture_output=True, text=True)
ok = r.stdout.strip() == '3' and VERSION == 3
os.makedirs('results', exist_ok=True)
json.dump({'pass': ok, 'got': r.stdout.strip()}, open('/home/user/v2/link-model/results/t01_probe.json', 'w'))
sys.exit(0 if ok else 1)
PY
cat > "$LM/tests/t02_says_fail.py" <<'PY'
import json, os
os.makedirs('results', exist_ok=True)
json.dump({'pass': False, 'failed_checks': ['deliberate']}, open('results/t02_says_fail.json', 'w'))
PY
echo "{}" > "$F/ui/src/grids/opex.json"; echo "print('gen')" > "$F/ui/gen.py"; echo "print('t')" > "$F/tracker/build.py"

# a copy of this repo's tracked and new files, so the real tree is never touched
R=$W/repo; mkdir -p "$R"
(cd "$REPO" && git ls-files --cached --others --exclude-standard | tar cf - -T -) | (cd "$R" && tar xf -)
(cd "$R" && git init -q)
out=$(sh "$R/scripts/import-v3.sh" "$F" 2>&1) || { echo "$out"; echo "test_import: import-v3.sh failed"; exit 1; }
echo "$out"
fail=0; chk() { if eval "$2"; then echo "ok    $1"; else echo "FAIL  $1"; fail=1; fi; }
chk "tested v2 part replaced the repo copy" 'echo "$out" | grep -q "replaced with the tested one" && tail -1 "$R/db/parts/v2-draft.sql" | grep -q "tested copy"'
chk "built schema equals the tested schema" 'echo "$out" | grep -q "built schema equals the tested schema-v3.sql"'
chk "fixed paths rewritten" '! grep -rq "/home/user/v2" "$R/engine" && grep -q UL_ROOT "$R/engine/ulp/engine.py"'
chk "repo run_all.py kept, old one not copied" 'grep -q "Moved into the SolidiFi repo" "$R/engine/tests/run_all.py" && [ ! -f "$R/engine/tests/setup_db.sh" ]'
chk "stray file reported" 'echo "$out" | grep -q "not copied from link-model/: stray.txt"'
chk "canvas, tracker and design doc in place" '[ -f "$R/web/canvas/gen.py" ] && [ -f "$R/tools/tracker/build.py" ] && [ -f "$R/docs/design/platform-v3.md" ]'
chk "placeholders removed" '[ ! -f "$R/engine/ulp/.gitkeep" ]'
set +e
run=$(cd "$R" && python3 engine/tests/run_all.py t01 t02 2>&1); code=$?
set -e
echo "$run"
chk "run_all passes the probe on a fresh database" 'echo "$run" | grep -q "^PASS  t01"'
chk "run_all fails a test whose result file says fail" 'echo "$run" | grep -q "^FAIL  t02.*says fail"'
chk "run_all exits 1 when anything failed" '[ "$code" = 1 ]'
[ $fail = 0 ] && echo "test_import: all checks passed" || { echo "test_import: FAILED"; exit 1; }
