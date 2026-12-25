"""Connections and small helpers. Platform code: never names a company, dimension or link type."""
import hashlib, os, uuid
from contextlib import contextmanager
import psycopg

PG = dict(host=os.environ.get('PGHOST', '/tmp'), port=int(os.environ.get('PGPORT', 5544)), dbname=os.environ.get('PGDATABASE', 'lm'))


def connect(role='app', autocommit=False):
    return psycopg.connect(user=role, autocommit=autocommit, **PG)


class Session:
    """One tenant, one connection. Every statement runs with ul.tenant set.

    Decision 102: tenant, entity scope and clearance are set per transaction (set_config(..., true)) at the start of
    every transaction, never for the whole connection, so a pooled connection handed to the next caller carries no
    tenant at all (ul.t() then refuses). The session keeps the values and puts them back after each commit."""

    def __init__(self, tenant_id, role='app', clearance=None):
        self.tenant = str(tenant_id)
        self.conn = connect(role)
        self.cur = self.conn.cursor()
        self.clearance = clearance
        self.scope = 'all'

    def _set(self):
        # decision 122: a session given a clearance reads as a person (ul.as_person); without one it is the platform
        # service. Kept apart from ul.clearance, which functions that raise it for one read put back as 'internal'
        self.cur.execute("select set_config('ul.tenant', %s, true), set_config('ul.entity_scope', %s, true), "
                         "set_config('ul.clearance', %s, true), set_config('ul.as_person', %s, true)",
                         (self.tenant, self.scope or 'all', self.clearance or '', 'on' if self.clearance else ''))

    def _ensure(self):
        if self.conn.info.transaction_status == psycopg.pq.TransactionStatus.IDLE:
            self._set()

    def set_reader(self, clearance, scope):
        """Change clearance and entity scope for this session (as_reader), in this transaction and every later one."""
        self.clearance, self.scope = clearance or None, scope or 'all'
        self._ensure()
        self.cur.execute("select set_config('ul.clearance', %s, true), set_config('ul.entity_scope', %s, true), set_config('ul.as_person', %s, true)",
                         (self.clearance or '', self.scope, 'on' if self.clearance else ''))

    @contextmanager
    def read_snapshot(self):
        """Decision 102: a read that issues many statements sees one snapshot. When this transaction has written
        nothing, it is ended and the read runs in its own REPEATABLE READ transaction, which ends with the read, so
        the caller's next writes run at READ COMMITTED as before. When it has written, the read stays in it (and sees
        its own writes); yields False then."""
        mine = False
        st = self.conn.info.transaction_status
        if st == psycopg.pq.TransactionStatus.INTRANS:
            if self.one("select pg_current_xact_id_if_assigned()") is None and \
                    self.one("select current_setting('transaction_isolation')") != 'repeatable read':
                self.conn.commit()
                st = psycopg.pq.TransactionStatus.IDLE
        if st == psycopg.pq.TransactionStatus.IDLE:
            self.cur.execute("set transaction isolation level repeatable read")
            self._set()
            mine = True
        try:
            yield mine or self.one("select current_setting('transaction_isolation')") == 'repeatable read'
        finally:
            if mine and self.conn.info.transaction_status == psycopg.pq.TransactionStatus.INTRANS \
                    and self.one("select pg_current_xact_id_if_assigned()") is None:
                self.conn.commit()

    def q(self, sql, args=None):
        self._ensure()
        self.cur.execute(sql, args)
        return self.cur.fetchall() if self.cur.description else []

    def one(self, sql, args=None):
        r = self.q(sql, args)
        return r[0][0] if r else None

    def commit(self):
        self.conn.commit()

    def analyze_claims(self, scenario_class, fiscal_years):
        """Decision 116: refresh the statistics of the claim year tables a bulk load wrote, in a transaction of its own.
        Returns how many tables were analyzed."""
        n = self.one("select ul.analyze_claims(%s, %s::smallint[])", (scenario_class, sorted(int(y) for y in fiscal_years)))
        self.commit()
        return n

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
            and conrelid::regclass::text not like 'ul.claim\\_%%\\_%%'
            and (confrelid = 0 or confrelid::regclass::text not like 'ul.claim\\_%%\\_%%')   -- keys into a year partition
          union all select 'idx', indexrelid::regclass::text || ':' || pg_get_indexdef(indexrelid) from pg_index i
            join pg_class c on c.oid = i.indrelid join pg_namespace n on n.oid = c.relnamespace where n.nspname in ('ul','ul_cache')
            and c.relname not like 'claim\\_%%\\_%%'
          union all select 'trg', tgrelid::regclass::text || ':' || tgname || ':' || pg_get_triggerdef(oid) from pg_trigger
            where not tgisinternal and tgrelid in (select c.oid from pg_class c join pg_namespace n on n.oid = c.relnamespace where n.nspname in ('ul','ul_cache')
                                                   and c.relname not like 'claim\\_%%\\_%%')
          union all select 'pol', polrelid::regclass::text || ':' || polname || ':' || coalesce(pg_get_expr(polqual, polrelid), '') || ':' || coalesce(pg_get_expr(polwithcheck, polrelid), '') from pg_policy
            where polrelid::regclass::text not like 'ul.claim\\_%%\\_%%'   -- a fiscal year's claim partitions (decision 103) are not core
          union all select 'fn', p.oid::regprocedure::text || ':' || md5(pg_get_functiondef(p.oid)) from pg_proc p
            join pg_namespace n on n.oid = p.pronamespace where n.nspname = 'ul'
          order by 1, 2""").fetchall()
    h = hashlib.sha256('\n'.join(a + b for a, b in rows).encode()).hexdigest()
    return h, len(rows)
