#!/bin/sh
# Decision 115: baseline + every migration == a fresh build from db/parts.
# The baseline is a commit, named in db/migrations/0001_baseline.sql; its schema is built from that commit's own parts,
# so no second copy of the schema is kept in the repo. Every later file db/migrations/NNNN_<what>.sql is applied in order.
# The two databases are dumped (schema only) and must be identical. A change to db/parts with no migration fails here.
# Not compared: role and database settings (alter role/database ... set), which pg_dump -s does not write.
#   sh scripts/check_migrations.sh            needs PostgreSQL 16 (PGHOST/PGPORT as for make db) and git history
set -e
export PGHOST=${PGHOST:-/tmp} PGPORT=${PGPORT:-5544} PGUSER=${PGUSER:-postgres}
H=$(cd "$(dirname "$0")/.." && pwd)
M=$H/db/migrations
base=$(sed -n 's/^-- baseline commit: *\([0-9a-f]\{7,40\}\).*/\1/p' "$M/0001_baseline.sql")
[ -n "$base" ] || { echo "check_migrations: no '-- baseline commit:' line in db/migrations/0001_baseline.sql" >&2; exit 2; }
W=$(mktemp -d)
trap 'rm -rf "$W"' EXIT
git -C "$H" cat-file -e "$base^{commit}" 2>/dev/null || { echo "check_migrations: baseline commit $base is not in this clone (fetch with full history)" >&2; exit 2; }
git -C "$H" archive "$base" db/parts | tar -x -C "$W"
PARTS=$W/db/parts OUT=$W/base.sql sh "$H/db/build_schema.sh" >/dev/null
SKIP_BUILD=1 SCHEMA=$W/base.sql sh "$H/db/setup_db.sh" ${MIG_DB:-mig}_old >/dev/null 2>&1
n=0
for f in "$M"/[0-9][0-9][0-9][0-9]_*.sql; do
  case "$(basename "$f")" in 0001_baseline.sql) continue ;; esac
  psql -qX -d ${MIG_DB:-mig}_old -v ON_ERROR_STOP=1 -f "$f" >/dev/null
  n=$((n + 1))
done
sh "$H/db/build_schema.sh" >/dev/null
SKIP_BUILD=1 sh "$H/db/setup_db.sh" ${MIG_DB:-mig}_new >/dev/null 2>&1
# \restrict lines carry a random key per dump (PostgreSQL 16.10 and later); they are not schema
pg_dump -s -d ${MIG_DB:-mig}_old | grep -v '^\\\(un\)\{0,1\}restrict ' > "$W/old.sql"
pg_dump -s -d ${MIG_DB:-mig}_new | grep -v '^\\\(un\)\{0,1\}restrict ' > "$W/new.sql"
if diff -u "$W/old.sql" "$W/new.sql" > "$W/diff.txt"; then
  echo "check_migrations: baseline $base + $n migration(s) equals a fresh build"
else
  echo "check_migrations: db/parts changed without a matching migration. Differences (old = baseline + migrations):" >&2
  head -80 "$W/diff.txt" >&2
  echo "Draft one: python3 db/tools/migration_draft.py ${MIG_DB:-mig}_old ${MIG_DB:-mig}_new > db/migrations/NNNN_<what>.sql (then read it)" >&2
  [ -n "$KEEP" ] || psql -qX -d postgres -c "drop database ${MIG_DB:-mig}_old" -c "drop database ${MIG_DB:-mig}_new" >/dev/null
  exit 1
fi
psql -qX -d postgres -c "drop database ${MIG_DB:-mig}_old" -c "drop database ${MIG_DB:-mig}_new" >/dev/null
