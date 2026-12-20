"""Shared plumbing: DuckDB load, calc-on-read, comparison with the reference."""
import time
from collections import defaultdict
from fractions import Fraction as F
import numpy as np
import duckdb
import engine3 as engine2
from engine3 import TB_SQL, PRODUCT_SQL, compile_op, SC, round_cents
from gen3 import COLS

MERGE = {304: 300}          # CTA attributable to the parent = CTA + CTA_NCI_Reclass (presentation)


def duck(claims, con=None):
    con = con or duckdb.connect()
    con.register('ca', {c: np.ascontiguousarray(claims[:, i]) for i, c in enumerate(COLS)})   # DuckDB reads numpy columns
    con.execute('CREATE OR REPLACE TABLE claim AS SELECT * FROM ca')
    con.unregister('ca')
    return con


def load_op(con, op):
    cols = ('entity', 'account', 'partner', 'cp', 'rp', 'node', 'out_acct', 'coef')
    con.register('oa', {c: np.ascontiguousarray(op[:, i]) for i, c in enumerate(cols)})
    con.execute('CREATE OR REPLACE TABLE op AS SELECT * FROM oa')
    con.unregister('oa')


def load_closure(con, st):
    con.execute('CREATE OR REPLACE TABLE closure (node INTEGER, anc INTEGER)')
    con.executemany('INSERT INTO closure VALUES (?, ?)', st.closure())


def read(con, st, rps, tx=10**9, compile_new=True):
    t0 = time.perf_counter()
    con.execute('CREATE OR REPLACE TEMP TABLE tb AS ' + TB_SQL.format(claim='claim', scen=0, tx=tx, maxp=max(rps)))
    t1 = time.perf_counter()
    if compile_new:
        keys = [tuple(r) for r in con.execute('SELECT DISTINCT entity, account, partner FROM tb').fetchall()]
        op = compile_op(st, keys, rps)
        load_op(con, op)
    t2 = time.perf_counter()
    load_closure(con, st)
    res = con.execute(PRODUCT_SQL.format(big='HUGEINT', tb='tb', op='op', closure='closure')).fetchall()
    t3 = time.perf_counter()
    out = {(int(n), int(a), int(p)): int(v) for n, a, p, v in res if int(v) != 0}
    return out, {'tb_s': round(t1 - t0, 4), 'compile_s': round(t2 - t1, 4), 'product_s': round(t3 - t2, 4)}


def merged(d, frac=False):
    out = defaultdict(F if frac else int)
    for (n, a, p), v in d.items():
        out[(n, MERGE.get(a, a), p)] += v
    return {k: v for k, v in out.items() if v}


def compare(eng, ref):
    e, r = merged(eng), merged(ref, True)
    keys = set(e) | set(r)
    exact_bad, cent_bad = [], []
    for k in keys:
        ev, rv = e.get(k, 0), r.get(k, F(0))
        if F(ev, SC) != rv:
            exact_bad.append(k)
        if round_cents(ev) != round(rv):
            cent_bad.append(k)
    return len(keys), exact_bad, cent_bad


def tb_balances(eng):
    s = defaultdict(int)
    for (n, a, p), v in eng.items():
        s[(n, p)] += v
    return sum(1 for v in s.values() if v != 0), len(s)


def cents(eng, node, acct, P):
    return round_cents(merged(eng).get((node, MERGE.get(acct, acct), P), 0)) / 100
