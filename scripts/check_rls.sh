#!/bin/sh
# Decision 106: tenant isolation holds whoever builds the schema. Loads db/build/schema-v3.sql into a fresh database
# twice, once as the superuser and once as an owner that is neither a superuser nor allowed to bypass row security
# (what a hosted database such as RDS gives you), and fails if any table with tenant_id lacks row security, forced row
# security (all but ul.tenant) or a policy in either build.
# Usage: sh scripts/check_rls.sh        (libpq variables as for db/setup_db.sh; needs a superuser to make the owner)
set -e
export PGHOST=${PGHOST:-/tmp} PGPORT=${PGPORT:-5544} PGUSER=${PGUSER:-postgres}
H=$(cd "$(dirname "$0")/.." && pwd)
SCHEMA=${SCHEMA:-$H/db/build/schema-v3.sql}
[ -f "$SCHEMA" ] || sh "$H/db/build_schema.sh" >/dev/null
export PGOPTIONS="${PGOPTIONS:-} -c client_min_messages=warning"
P="psql -qX -v ON_ERROR_STOP=1"
fail=0

gaps() {   # $1 database: one line per tenant table that is not isolated
  $P -At -d "$1" -c "
    select n.nspname || '.' || c.relname || ':' ||
           concat_ws(',', case when not c.relrowsecurity then 'no row security' end,
                          case when not c.relforcerowsecurity and c.relname <> 'tenant' then 'not forced' end,
                          case when not exists (select 1 from pg_policy p where p.polrelid = c.oid and p.polpermissive) then 'no policy' end)
    from pg_class c join pg_namespace n on n.oid = c.relnamespace
    where n.nspname in ('ul', 'ul_cache') and c.relkind in ('r', 'p')
      and exists (select 1 from pg_attribute a where a.attrelid = c.oid and a.attname = 'tenant_id' and not a.attisdropped)
      and (not c.relrowsecurity or (not c.relforcerowsecurity and c.relname <> 'tenant')
           or not exists (select 1 from pg_policy p where p.polrelid = c.oid and p.polpermissive))"
}

check() {  # $1 database, $2 label
  n=$($P -At -d "$1" -c "select count(*) from pg_class c join pg_namespace n on n.oid = c.relnamespace
        where n.nspname in ('ul', 'ul_cache') and c.relkind in ('r', 'p')
          and exists (select 1 from pg_attribute a where a.attrelid = c.oid and a.attname = 'tenant_id' and not a.attisdropped)")
  g=$(gaps "$1")
  if [ -n "$g" ]; then echo "check_rls: $2: tables without isolation:"; echo "$g"; fail=1
  else echo "check_rls: $2: all $n tenant tables have forced row security and a policy"; fi
}

# 1. as the superuser
$P -d postgres -c "drop database if exists rls_super" -c "create database rls_super" >/dev/null
$P -d rls_super -f "$SCHEMA" >/dev/null 2>&1 || { echo "check_rls: the schema did not load as the superuser"; exit 1; }
check rls_super "built by the superuser"

# 2. as an owner without superuser or bypassrls (as on RDS: it creates the roles it needs, so it administers them)
$P -d postgres -c "drop database if exists rls_owner" >/dev/null
$P -d postgres -c "do \$\$ begin
    if not exists (select 1 from pg_roles where rolname = 'ul_schema_owner') then
      create role ul_schema_owner login createrole nosuperuser nobypassrls; end if;
    if exists (select 1 from pg_roles where rolname = 'app') then
      grant app, ledger_owner, ledger_login, ledger_gateway to ul_schema_owner with admin option; end if;
  end \$\$" -c "create database rls_owner owner ul_schema_owner" >/dev/null
$P -d rls_owner -c "create extension if not exists btree_gist" >/dev/null     # an extension stays the platform's to install
if ! $P -U ul_schema_owner -d rls_owner -f "$SCHEMA" >/tmp/check_rls_owner.log 2>&1; then
  echo "check_rls: the schema did not load as an owner without superuser:"; grep -i error /tmp/check_rls_owner.log | head -5; exit 1
fi
check rls_owner "built by an owner without superuser or bypassrls"

$P -d postgres -c "drop database if exists rls_super" -c "drop database if exists rls_owner" >/dev/null
exit $fail
