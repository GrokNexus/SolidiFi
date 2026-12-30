"""Decision 176's speed gate for the closure cache (dimensions step DH1): an as_was read at 50k cost centres, 3 trees,
24 months and 4 reorgs takes at most 1.3x today's single-date read; if not, grids default to as_of their last period.

Builds the default pack on a fresh tenant, adds 50,000 synthetic cost centres in three trees (cost centres under 500
groups under 10 divisions under one root), and moves 1,000 cost centres to another group on four dates in the first
tree. Today's single-date read is one recursive closure (ul.closure_walk) at the last month's end. The as_was read is
the 24 month-end closures one grid reads through ul.closure, which builds each structure epoch once (cold) and then
reads it (warm); the grid reads each distinct tree once, so 24 months with 4 reorgs read 5 trees. Synthetic data only.
Usage: PGDATABASE=<a fresh database with the schema> python3 benchmarks/structure/bench.py"""
import os, sys, time, uuid, json, datetime
H = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
sys.path.insert(0, os.path.join(H, 'engine'))
from ulp.db import Session
from ulp.pack import Loader
from packs.default import PACK

N, GROUPS, DIVS = 50_000, 500, 10
t = uuid.uuid4()
s = Session(t)
L = Loader(s)
L.apply(dict(PACK, tenant=f'bench-{str(t)[:8]}', principals=[{'name': 'Admin'}]), 'default'); s.commit()
A = s.one("select principal_id from ul.principal where tenant_id = ul.t() limit 1")
L2 = Loader(s, actor=A); L2.app = 1
L2.apply({'link_types': [{'code': f'bench_tree{k}', 'semantic': 'hierarchy', 'from': 'CostCentre', 'to': 'CostCentre'} for k in (1, 2, 3)]}, 'trees')
s.commit()
cc = s.one("select dim_id from ul.dim where tenant_id = ul.t() and code = 'CostCentre'")
tx = s.begin(A)
# members: leaves 1..N, groups N+1..N+GROUPS, divisions after them, the root last
s.q("""insert into ul.member (tenant_id, member_id, dim_id, code, created_tx)
       select ul.t(), 2000000 + g, %s, 'B' || g, %s from generate_series(1, %s) g""", (cc, tx, N + GROUPS + DIVS + 1))
ROOT = 2000000 + N + GROUPS + DIVS + 1
moves = [datetime.date(2026, 4, 1), datetime.date(2026, 9, 1), datetime.date(2027, 2, 1), datetime.date(2027, 7, 1)]
for k in (1, 2, 3):
    lt = s.one("select ul.lt(1, %s)", (f'bench_tree{k}',))
    shift = (k - 1) * 7   # each tree groups the cost centres differently
    # leaves under groups; in tree 1, four blocks of 1,000 leaves move to the next group on the reorg dates
    s.q("""insert into ul.link (tenant_id, link_type_id, from_member_id, to_member_id, weight, valid, tx_from)
           select ul.t(), %s, 2000000 + g, 2000000 + %s + 1 + ((g + %s) %% %s), 1,
                  case when %s = 1 and g <= 4000 then daterange(null, (%s::date[])[(g - 1) / 1000 + 1]) else daterange(null, null) end, %s
           from generate_series(1, %s) g""", (lt, N, shift, GROUPS, k, moves, tx, N))
    if k == 1:
        s.q("""insert into ul.link (tenant_id, link_type_id, from_member_id, to_member_id, weight, valid, tx_from)
               select ul.t(), %s, 2000000 + g, 2000000 + %s + 1 + ((g + 1) %% %s), 1, daterange((%s::date[])[(g - 1) / 1000 + 1], null), %s
               from generate_series(1, 4000) g""", (lt, N, GROUPS, moves, tx))
    s.q("""insert into ul.link (tenant_id, link_type_id, from_member_id, to_member_id, weight, valid, tx_from)
           select ul.t(), %s, 2000000 + %s + g, 2000000 + %s + %s + 1 + ((g + %s) %% %s), 1, daterange(null, null), %s
           from generate_series(1, %s) g""", (lt, N, N, GROUPS, shift, DIVS, tx, GROUPS))
    s.q("""insert into ul.link (tenant_id, link_type_id, from_member_id, to_member_id, weight, valid, tx_from)
           select ul.t(), %s, 2000000 + %s + %s + g, %s, 1, daterange(null, null), %s from generate_series(1, %s) g""",
        (lt, N, GROUPS, ROOT, tx, DIVS))
s.commit()
s.q("analyze ul.link"); s.commit()
lt1 = s.one("select ul.lt(1, 'bench_tree1')")
ends = [datetime.date(2026 + (m // 12), m % 12 + 1, 1) - datetime.timedelta(days=1) for m in range(1, 25)]   # Jan 2026 .. Dec 2027 ends
cut = s.one("select max(tx) from ul.commit_log where tenant_id = ul.t()")

def timed(fn, n=3):
    best = None
    for _ in range(n):
        t0 = time.perf_counter(); fn(); dt = time.perf_counter() - t0
        best = dt if best is None else min(best, dt)
    return best

single = timed(lambda: s.one("select count(*) from ul.closure_walk(%s, %s, %s)", (lt1, ends[-1], cut)))
def as_was():
    # what an as_was grid does: each month's epoch looked up (built on a miss), then each distinct tree read once
    hashes = {s.one("select encode(ul.closure_epoch(%s, %s, %s), 'hex')", (lt1, d, cut)): d for d in ends}
    return [s.one("select count(*) from ul.closure(%s, %s, %s)", (lt1, d, cut)) for d in hashes.values()]
t0 = time.perf_counter()
cold_rows = as_was()
cold = time.perf_counter() - t0
s.commit()
warm = timed(as_was)
per_month = timed(lambda: [s.one("select count(*) from ul.closure(%s, %s, %s)", (lt1, d, cut)) for d in ends], 1)
epochs = s.one("select count(*) from ul_cache.structure_epoch where tenant_id = ul.t() and link_type_id = %s", (lt1,))
builds = s.one("select count(distinct edge_hash) from ul_cache.structure_epoch where tenant_id = ul.t() and link_type_id = %s", (lt1,))
same = all(sorted(map(tuple, s.q("select * from ul.closure(%s, %s, %s)", (lt1, d, cut)))) ==
           sorted(map(tuple, s.q("select * from ul.closure_walk(%s, %s, %s)", (lt1, d, cut)))) for d in (ends[0], ends[5], ends[-1]))
out = dict(cost_centres=N, trees=3, months=24, reorgs=len(moves), closure_rows=cold_rows[-1],
           single_date_walk_s=round(single, 3), as_was_cold_s=round(cold, 3), as_was_warm_s=round(warm, 3),
           epochs=epochs, closures_built=builds, cached_equals_walk=same,
           warm_ratio=round(warm / single, 2), cold_ratio=round(cold / single, 2),
           every_month_read_warm_s=round(per_month, 3))
gate = dict(as_was_warm_at_most_1_3x=out['warm_ratio'] <= 1.3, cached_equals_walk=same)
print(json.dumps(dict(results=out, gate=gate), indent=1))
