"""Draft the next migration from two databases: the schema as the last migration leaves it (OLD) and a fresh build
from db/parts (NEW). Decision 115.

    python3 db/tools/migration_draft.py OLD_DB NEW_DB > db/migrations/NNNN_<what>.sql

It writes what it can derive exactly: functions (new, changed, removed, or with a new signature), their owners and
grants, triggers and indexes. It does not write table or column changes, policies, or data moves: it lists those as
"write by hand" at the top, because only a person knows whether a column was renamed or dropped and added. A draft is
read before it is committed; scripts/check_migrations.sh then proves baseline + migrations equals a fresh build."""
import sys
import psycopg

FN = """select p.oid, n.nspname, p.proname, pg_get_function_identity_arguments(p.oid) args, pg_get_functiondef(p.oid) def,
              pg_get_userbyid(p.proowner) owner, p.proacl::text acl, p.prokind
       from pg_proc p join pg_namespace n on n.oid = p.pronamespace
       where n.nspname in ('ul', 'ledger', 'ul_cache') and p.prokind in ('f', 'p')"""
ACL = """select a.grantee, a.privilege_type from pg_proc p cross join lateral aclexplode(coalesce(p.proacl, acldefault('f', p.proowner))) a
         where p.oid = %s"""
TRG = """select n.nspname, c.relname, t.tgname, pg_get_triggerdef(t.oid) from pg_trigger t join pg_class c on c.oid = t.tgrelid
         join pg_namespace n on n.oid = c.relnamespace where not t.tgisinternal and n.nspname in ('ul', 'ledger', 'ul_cache')
           and not c.relispartition"""
IDX = """select n.nspname, i.relname, pg_get_indexdef(x.indexrelid) from pg_index x join pg_class i on i.oid = x.indexrelid
         join pg_class c on c.oid = x.indrelid join pg_namespace n on n.oid = c.relnamespace
         where n.nspname in ('ul', 'ledger', 'ul_cache') and not c.relispartition and not x.indisprimary and not exists
           (select 1 from pg_constraint k where k.conindid = x.indexrelid)"""
COLS = """select n.nspname || '.' || c.relname || '.' || a.attname || ' ' || format_type(a.atttypid, a.atttypmod) || case when a.attnotnull then ' not null' else '' end
          from pg_attribute a join pg_class c on c.oid = a.attrelid join pg_namespace n on n.oid = c.relnamespace
          where a.attnum > 0 and not a.attisdropped and c.relkind in ('r', 'p', 'v') and not c.relispartition and n.nspname in ('ul', 'ledger', 'ul_cache')"""
POL = """select schemaname || '.' || tablename || ' ' || policyname || ' ' || coalesce(qual, '') || ' ' || coalesce(with_check, '')
         from pg_policies where schemaname in ('ul', 'ledger', 'ul_cache')"""


def read(db):
    with psycopg.connect(dbname=db, autocommit=True) as c:
        fns = {}
        for oid, ns, name, args, d, owner, acl, kind in c.execute(FN).fetchall():
            grants = sorted(c.execute(ACL, (oid,)).fetchall())
            fns[(ns, name, args)] = (d, owner, grants, kind)
        trg = {(a, b, t): d for a, b, t, d in c.execute(TRG).fetchall()}
        idx = {(a, b): d for a, b, d in c.execute(IDX).fetchall()}
        cols = {r[0] for r in c.execute(COLS).fetchall()}
        pol = {r[0] for r in c.execute(POL).fetchall()}
        roles = {oid: name for oid, name in c.execute("select oid, rolname from pg_roles").fetchall()}
        builder = c.execute("select pg_get_userbyid(nspowner) from pg_namespace where nspname = 'ul'").fetchone()[0]
    return fns, trg, idx, cols, pol, roles, builder


def main(old_db, new_db):
    fo, to, io, co, po, _, _ = read(old_db)
    fn, tn, inn, cn, pn, roles, builder = read(new_db)
    out, by_hand = [], []
    for c in sorted(cn - co):
        by_hand.append(f'column added: {c}')
    for c in sorted(co - cn):
        by_hand.append(f'column gone: {c}')
    for p in sorted(pn ^ po):
        by_hand.append(f'policy changed: {p[:120]}')
    # functions whose signature is gone: dropped first (a changed signature is a drop and a create)
    for k in sorted(set(fo) - set(fn)):
        ns, name, args = k
        word = 'procedure' if fo[k][3] == 'p' else 'function'
        out.append(f'drop {word} {ns}.{name}({args});')
    for k in sorted(fn):
        d, owner, grants, kind = fn[k]
        if k in fo and fo[k][0] == d and fo[k][1] == owner and fo[k][2] == grants:
            continue
        ns, name, args = k
        word = 'procedure' if kind == 'p' else 'function'
        if k not in fo or fo[k][0] != d:
            out.append(d.rstrip() + ';')
        # an object the builder owns is owned by whoever runs the migration (postgres here, another role on a managed
        # server), so its owner is not written; an owner the schema sets on purpose (ledger_owner) is
        if (k not in fo and owner != builder) or (k in fo and fo[k][1] != owner):
            out.append(f'alter {word} {ns}.{name}({args}) owner to {owner};')
        if k not in fo or fo[k][2] != grants:
            out.append(f'revoke all on {word} {ns}.{name}({args}) from public;')
            for grantee, priv in grants:
                who = 'public' if grantee == 0 else roles[grantee]
                if who not in (owner, builder):
                    out.append(f'grant {priv.lower()} on {word} {ns}.{name}({args}) to {who};')
    for k in sorted(set(to) - set(tn)):
        out.append(f'drop trigger {k[2]} on {k[0]}.{k[1]};')
    for k in sorted(tn):
        if to.get(k) != tn[k]:
            if k in to:
                out.append(f'drop trigger {k[2]} on {k[0]}.{k[1]};')
            out.append(tn[k] + ';')
    for k in sorted(set(io) - set(inn)):
        out.append(f'drop index {k[0]}.{k[1]};')
    for k in sorted(inn):
        if io.get(k) != inn[k]:
            if k in io:
                out.append(f'drop index {k[0]}.{k[1]};')
            out.append(inn[k] + ';')
    print('-- Draft written by db/tools/migration_draft.py. Read it before committing it.')
    for h in by_hand:
        print(f'-- WRITE BY HAND: {h}')
    print('set search_path = ul, public;')
    print('set check_function_bodies = off;   -- functions refer to each other; pg_dump loads them the same way')
    print('\n\n'.join(out))
    return 1 if by_hand else 0


if __name__ == '__main__':
    sys.exit(main(sys.argv[1], sys.argv[2]))
