"""Connections and small helpers. Platform code: never names a company, dimension or link type."""
import hashlib, os, uuid
import psycopg

PG = dict(host=os.environ.get('PGHOST', '/tmp'), port=int(os.environ.get('PGPORT', 5544)), dbname=os.environ.get('PGDATABASE', 'lm'))


def connect(role='app', autocommit=False):
    return psycopg.connect(user=role, autocommit=autocommit, **PG)


class Session:
    """One tenant, one connection. Every statement runs with ul.tenant set."""

    def __init__(self, tenant_id, role='app', clearance=None):
        self.tenant = str(tenant_id)
        self.conn = connect(role)
        self.cur = self.conn.cursor()
        self.clearance = clearance
        self._set()

    def _set(self):
        self.cur.execute("select set_config('ul.tenant', %s, false), set_config('ul.entity_scope', 'all', false)", (self.tenant,))
        if self.clearance:
            self.cur.execute("select set_config('ul.clearance', %s, false)", (self.clearance,))
        self.conn.commit()      # a session setting made inside a transaction is undone by that transaction's rollback

    def q(self, sql, args=None):
        self.cur.execute(sql, args)
        return self.cur.fetchall() if self.cur.description else []

    def one(self, sql, args=None):
        r = self.q(sql, args)
        return r[0][0] if r else None

    def commit(self):
        self.conn.commit()

    def rollback(self):
        self.conn.rollback()

    def close(self):
        self.conn.close()

    # --- writes always go through the commit clock ---
    def begin(self, actor, kind='config', payload='', proposal=None):
        """proposal: the work item (a proposal) this commit applies; the commit's kind is then 'proposal'."""
        return self.one("select ul.begin_commit(%s, %s, %s, %s)", (actor, 'proposal' if proposal else kind,
                                                                  hashlib.sha256(payload.encode()).digest(), proposal))


def new_id():
    return str(uuid.uuid4())


def catalog_fingerprint(role='postgres'):
    """Hash of everything that is core: tables, columns, constraints, indexes, triggers, policies and
    function bodies in the ul and ul_cache schemas. Equal before and after a company build = no core change."""
    with connect(role, autocommit=True) as c:
        rows = c.execute("""
          select 'col', c.relname || '.' || a.attname || ':' || format_type(a.atttypid, a.atttypmod) || a.attnotnull
          from pg_attribute a join pg_class c on c.oid = a.attrelid join pg_namespace n on n.oid = c.relnamespace
          where n.nspname in ('ul','ul_cache') and a.attnum > 0 and not a.attisdropped and c.relkind in ('r','p','v')
            and c.relname not like 'claim\\_%%\\_%%'
          union all select 'con', conrelid::regclass::text || ':' || conname || ':' || pg_get_constraintdef(oid)
          from pg_constraint where connamespace in (select oid from pg_namespace where nspname in ('ul','ul_cache'))
          union all select 'idx', indexrelid::regclass::text || ':' || pg_get_indexdef(indexrelid) from pg_index i
            join pg_class c on c.oid = i.indrelid join pg_namespace n on n.oid = c.relnamespace where n.nspname in ('ul','ul_cache')
          union all select 'trg', tgrelid::regclass::text || ':' || tgname || ':' || pg_get_triggerdef(oid) from pg_trigger
            where not tgisinternal and tgrelid in (select c.oid from pg_class c join pg_namespace n on n.oid = c.relnamespace where n.nspname in ('ul','ul_cache'))
          union all select 'pol', polrelid::regclass::text || ':' || polname || ':' || coalesce(pg_get_expr(polqual, polrelid), '') || ':' || coalesce(pg_get_expr(polwithcheck, polrelid), '') from pg_policy
          union all select 'fn', p.oid::regprocedure::text || ':' || md5(pg_get_functiondef(p.oid)) from pg_proc p
            join pg_namespace n on n.oid = p.pronamespace where n.nspname = 'ul'
          order by 1, 2""").fetchall()
    h = hashlib.sha256('\n'.join(a + b for a, b in rows).encode()).hexdigest()
    return h, len(rows)
