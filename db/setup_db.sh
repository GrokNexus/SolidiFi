#!/bin/sh
# A fresh database loaded from the one built schema file.
#   sh db/setup_db.sh <name>            drops and recreates <name>, loads db/build/schema-v3.sql
# Connection comes from the usual libpq variables. Defaults match the local server that `make db-local` starts
# (socket in /tmp, port 5544, user postgres); CI and `make db-up` set PGHOST/PGPORT themselves.
# SKIP_BUILD=1 skips the build (tests/run_all.py builds once, then runs many databases in parallel).
set -e
export PGHOST=${PGHOST:-/tmp} PGPORT=${PGPORT:-5544} PGUSER=${PGUSER:-postgres}
D=${1:-lm}
H=$(cd "$(dirname "$0")" && pwd)
SCHEMA=${SCHEMA:-$H/build/schema-v3.sql}
[ -n "$SKIP_BUILD" ] || sh "$H/build_schema.sh" >/dev/null
psql -qX -d postgres -c "select pg_terminate_backend(pid) from pg_stat_activity where datname = '$D' and pid <> pg_backend_pid()" >/dev/null 2>&1 || true
psql -qX -d postgres -c "drop database if exists $D" -c "create database $D" >/dev/null
psql -qX -d "$D" -v ON_ERROR_STOP=1 -f "$SCHEMA" >/dev/null
echo "db $D ready"
