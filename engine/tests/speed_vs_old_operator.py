"""Read speed of the one consolidation operator (ulp/consolidation.py) against the operator it replaced
(benchmark-gaps-3/engine3.py, kept as historical evidence), on round 3's data at scale.

Both operators read the same claims (round 3's generator, with its acquisition and impairment records) through
the same DuckDB trial balance and the same product query; only the compile step differs. Results must be equal
cell for cell, and equal to round 3's independent reference to the cent.

python3 speed_vs_old_operator.py [rows_per_entity_period]     -> results/speed_vs_old_operator_<N>.json
"""
import sys, os, time, json, importlib.util
HERE = os.path.dirname(os.path.abspath(__file__))
sys.path[:0] = [os.path.join(HERE, 'regression_ref'), os.path.dirname(HERE)]
import numpy as np
import engine3 as merged                     # the shim: round 3 on ulp/consolidation.py
import reference3
from model3 import make_struct, EID
from gen3 import gen, tb_from_claims
from common3 import duck, load_op, load_closure, compare, tb_balances
spec = importlib.util.spec_from_file_location('engine3_old', os.path.join(HERE, '..', '..', 'benchmark-gaps-3', 'engine3.py'))
old = importlib.util.module_from_spec(spec); spec.loader.exec_module(old)

N = int(sys.argv[1]) if len(sys.argv) > 1 else 154000
RPS = list(range(1, 13))
st = make_struct()
t0 = time.perf_counter()
base, meta = gen(st, N, 7)
A, B = EID['A'], EID['B']
REC_TX = {x: 1 + st.acq_period(x) for x in (A, B)}
parts = [base]
for x in (B, A):
    tbx = tb_from_claims(base, max_tx=REC_TX[x])
    lines, bs = merged.acquisition_record(st, tbx, x)
    parts.append(merged.record_claims(lines, st, x, st.acq_period(x), REC_TX[x]))
    imp = bs['goodwill_local'] * {A: 30, B: 25}[x] // 100
    parts.append(merged.record_claims(merged.impairment_record(st, x, imp), st, x, st.imp, 1 + st.imp))
claims = np.concatenate(parts)
print('claims', len(claims), 'generated in', round(time.perf_counter() - t0, 1), 's', flush=True)
con = duck(claims)


def read(compile_op, rps):
    t0 = time.perf_counter()
    con.execute('CREATE OR REPLACE TEMP TABLE tb AS ' + merged.TB_SQL.format(claim='claim', scen=0, tx=10**9, maxp=max(rps)))
    t1 = time.perf_counter()
    keys = [tuple(r) for r in con.execute('SELECT DISTINCT entity, account, partner FROM tb').fetchall()]
    op = compile_op(st, keys, rps)
    load_op(con, op)
    t2 = time.perf_counter()
    load_closure(con, st)
    res = con.execute(merged.PRODUCT_SQL.format(big='HUGEINT', tb='tb', op='op', closure='closure')).fetchall()
    t3 = time.perf_counter()
    out = {(int(n), int(a), int(p)): int(v) for n, a, p, v in res if int(v) != 0}
    return out, {'tb_s': round(t1 - t0, 4), 'compile_s': round(t2 - t1, 4), 'product_s': round(t3 - t2, 4),
                 'op_rows': len(op), 'total_s': round(t3 - t0, 4)}


out = {'rows_per_entity_period': N, 'claims': int(len(claims))}
ops = {'old_operator': old.compile_op, 'merged_operator': merged.compile_op}
res = {}
for name, fn in ops.items():
    read(fn, [12])                                        # warm
    runs = sorted((read(fn, [12]) for _ in range(5)), key=lambda r: r[1]['total_s'])
    t0 = time.perf_counter()
    e12, tm12 = read(fn, RPS)
    res[name] = e12
    out[name] = {'december_read_median': runs[2][1], 'all_12_months_read_s': round(time.perf_counter() - t0, 4),
                 'all_12_months_breakdown': tm12}
    print(name, out[name], flush=True)
ref = reference3.run_reference(st, tb_from_claims(claims), RPS)
for name in ops:
    n, ex, cb = compare(res[name], ref)
    imb, nodes = tb_balances(res[name])
    out[name]['vs_reference'] = {'cells': n, 'exact_mismatches': len(ex), 'cent_mismatches': len(cb),
                                 'node_months_out_of_balance': imb}
keys = set(res['old_operator']) | set(res['merged_operator'])
out['merged_vs_old_cells'] = len(keys)
out['merged_vs_old_differing_cells'] = sum(res['old_operator'].get(k, 0) != res['merged_operator'].get(k, 0) for k in keys)
out['pass'] = all(out[n]['vs_reference']['cent_mismatches'] == 0 and out[n]['vs_reference']['exact_mismatches'] == 0
                  for n in ops) and out['merged_vs_old_differing_cells'] == 0
print(json.dumps({k: v for k, v in out.items() if k not in ops}), out['old_operator']['vs_reference'], out['merged_operator']['vs_reference'])
json.dump(out, open(os.path.join(HERE, '..', 'results', f'speed_vs_old_operator_{N}.json'), 'w'), indent=1)
