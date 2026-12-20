"""Scale: about 100k people and positions, 50k cost centres, 20 entities, half a million links, 200k claims in a month.
Times the link operations every engine and check relies on, in Postgres, and the graph questions an AI projection
would answer. Loads master data with set-based SQL (the triggers that guard links still fire per row)."""
import sys, json, time
from datetime import date
sys.path.insert(0, __import__('os').environ.get('UL_ROOT', '.'))
from tests.common import *

import os
N_ENT, N_CC, N_POS = 20, int(os.environ.get("N_CC", 50_000)), int(os.environ.get("N_POS", 100_000))
T = {}


def timed(name, fn, reps=3):
    best = None
    for _ in range(reps):
        t0 = time.time(); out = fn(); dt = time.time() - t0
        best = dt if best is None or dt < best else best
    T[name] = round(best, 3)
    return out


def bulk(s, e, actor):
    import os
    def q(sql, args=None):
        if os.environ.get('PROFILE') and sql.startswith('insert into ul.link'):
            r = s.q("explain (analyze, costs off) " + sql, args)
            print('\n'.join(x[0] for x in r if 'Trigger' in x[0] or 'Insert on' in x[0] or 'Execution' in x[0]), flush=True)
            return r
        return s.q(sql, args)
    tx = s.begin(actor, 'structure', 'scale master')
    d = e.dim_by_code
    ent = [m for m in e.members_of('Entity') if e.code[m].startswith('E')]
    ent = sorted(ent, key=lambda m: e.code[m])
    nx = s.one("select max(member_id) from ul.member where tenant_id = ul.t()") + 1
    cc0, pos0, per0, grp0 = nx, nx + N_CC, nx + N_CC + N_POS, nx + N_CC + 2 * N_POS
    t0 = time.time()
    q("""insert into ul.member (tenant_id, member_id, dim_id, code, measure_type, agg_op, created_tx)
         select ul.t(), %s + i, %s, 'XCC_' || lpad(i::text, 6, '0'), 'none', 'sum', %s from generate_series(0, %s - 1) i""", (cc0, d['CostCentre'], tx, N_CC))
    q("""insert into ul.member (tenant_id, member_id, dim_id, code, measure_type, agg_op, created_tx)
         select ul.t(), %s + i, %s, 'XPOS_' || lpad(i::text, 6, '0'), 'none', 'sum', %s from generate_series(0, %s - 1) i""", (pos0, d['Position'], tx, N_POS))
    q("""insert into ul.member (tenant_id, member_id, dim_id, code, measure_type, agg_op, created_tx)
         select ul.t(), %s + i, %s, 'XPER_' || lpad(i::text, 6, '0'), 'none', 'sum', %s from generate_series(0, %s - 1) i""", (per0, d['Person'], tx, N_POS))
    q("""insert into ul.member (tenant_id, member_id, dim_id, code, measure_type, agg_op, created_tx)
         select ul.t(), %s + i, %s, 'XCCG_' || i, 'none', 'sum', %s from generate_series(0, %s - 1) i""", (grp0, d['CostCentre'], tx, N_ENT * 10))
    q("analyze ul.member")   # the link triggers look members up per row: with the build's statistics (a few hundred
                             # members) a plan may scan the member table for each of 50k links (t17 scale stalled once)
    T['load_members_s'] = round(time.time() - t0, 1)
    funcs = [m for m in e.members_of('Function')]
    locs = sorted(m for m in e.members_of('Location') if not e.code[m].startswith('LR_') and e.code[m] != 'WORLD')
    root = [m for m in e.members_of('CostCentre') if e.code[m] == 'ALL_CC'][0]
    lt = lambda c: s.one("select ul.lt(1, %s)", (c,))
    t0 = time.time()
    # cost centre tree: 200 groups (10 per entity) under ALL_CC, each CC under a group of its entity
    q("insert into ul.link (tenant_id, link_type_id, from_member_id, to_member_id, valid, tx_from) select ul.t(), %s, %s + g, %s, '(,)', %s from generate_series(0, %s - 1) g",
      (lt('cc_rollup'), grp0, root, tx, N_ENT * 10))
    import os
    pre = ""
    r = q(pre + "insert into ul.link (tenant_id, link_type_id, from_member_id, to_member_id, valid, tx_from) select ul.t(), %s, %s + i, %s + (i %% %s), '(,)', %s from generate_series(0, %s - 1) i",
      (lt('cc_rollup'), cc0, grp0, N_ENT * 10, tx, N_CC))
    if pre: print('\n'.join(x[0] for x in r if 'Trigger' in x[0] or 'Insert on' in x[0] or 'Execution' in x[0]), flush=True)
    T["load_cc_tree_s"] = round(time.time() - t0, 1); t0 = time.time(); print(T, flush=True)
    q("insert into ul.link (tenant_id, link_type_id, from_member_id, to_member_id, valid, tx_from) select ul.t(), %s, %s + i, (%s::int[])[1 + (i %% %s) / 10], '(,)', %s from generate_series(0, %s - 1) i",
      (lt('cc_entity'), cc0, ent, N_ENT * 10, tx, N_CC))
    q("insert into ul.link (tenant_id, link_type_id, from_member_id, to_member_id, valid, tx_from) select ul.t(), %s, %s + i, (%s::int[])[1 + i %% %s], '(,)', %s from generate_series(0, %s - 1) i",
      (lt('cc_function'), cc0, funcs, len(funcs), tx, N_CC))
    q("insert into ul.link (tenant_id, link_type_id, from_member_id, to_member_id, valid, tx_from) select ul.t(), %s, %s + i, (%s::int[])[1 + (i * 7) %% %s], '(,)', %s from generate_series(0, %s - 1) i",
      (lt('cc_location'), cc0, locs, len(locs), tx, N_CC))
    pc = [m for m in e.members_of('ProfitCentre') if e.code[m] != 'ALL_PC']
    q("insert into ul.link (tenant_id, link_type_id, from_member_id, to_member_id, valid, tx_from) select ul.t(), %s, %s + i, (%s::int[])[1 + i %% %s], '(,)', %s from generate_series(0, %s - 1) i",
      (lt('cc_profit_centre'), cc0, pc, len(pc), tx, N_CC))
    q("insert into ul.link (tenant_id, link_type_id, from_member_id, to_member_id, valid, tx_from) select ul.t(), %s, %s + i, %s + (i %% %s), '(,)', %s from generate_series(0, %s - 1) i",
      (lt('position_cc'), pos0, cc0, N_CC, tx, N_POS))
    q("insert into ul.link (tenant_id, link_type_id, from_member_id, to_member_id, valid, tx_from) select ul.t(), %s, %s + i, (%s::int[])[1 + ((i %% %s) * 7) %% %s], '(,)', %s from generate_series(0, %s - 1) i",
      (lt('position_location'), pos0, locs, N_CC, len(locs), tx, N_POS))
    q("insert into ul.link (tenant_id, link_type_id, from_member_id, to_member_id, valid, tx_from) select ul.t(), %s, %s + i, %s + i, '(,)', %s from generate_series(0, %s - 1) i",
      (lt('person_position'), per0, pos0, tx, N_POS))
    tc = time.time(); s.commit(); T['load_links_commit_s'] = round(time.time() - tc, 1)
    T["load_links_s"] = round(time.time() - t0, 1); print(T, flush=True)
    return cc0, pos0, per0, ent


def claims(s, e, actor, cc0, pos0, ent):
    """Salaries and T&E for every position in one month; 0.5% of T&E booked to a CC the position is not in."""
    sc, p = e.scenario['Actual'], e.pid['FY2026 P06']
    tx = s.begin(actor, 'load', 'scale claims')
    model = s.one("select model_id from ul.model where tenant_id = ul.t() and kind = 'close'")
    usd = e.rep_unit
    sal, te, acc = e.acc['Salaries'], e.acc['Travel_Expense'], e.acc['Accrued_Payroll']
    slot = {k: v for k, v in e.slot.items()}
    pos_c, cc_c = 'd%d' % slot['Position'], 'd%d' % slot['CostCentre']
    t0 = time.time()
    for a, amt, bad in ((sal, '(5000 + (i * 37) %% 15000) * 100', False), (te, '(50 + (i * 13) %% 900) * 100', True)):
        ccexpr = f"case when i %% 200 = 0 then %s + ((i + 1) %% %s) else %s + (i %% %s) end" if bad else "%s + (i %% %s)"
        args = (cc0, N_CC, cc0, N_CC) if bad else (cc0, N_CC)
        s.q(f"""insert into ul.claim (tenant_id, scenario_class, fiscal_year, tx, application_id, model_id, scenario_id, period_id, entity_id, account_id,
                 flow_id, origin_id, {cc_c}, {pos_c}, unit_id, amount, kind)
               select ul.t(), 'actual', 2026, %s, 1, %s, %s, %s, (%s::int[])[1 + ((i %% %s) %% %s) / 10], %s, %s, %s, {ccexpr}, %s + i, %s, {amt}, 'fact'
               from generate_series(0, %s - 1) i""",
            (tx, model, sc, p, ent, N_CC, N_ENT * 10, a, e.flow['F_MVT'], e.origin['O_LEDGER'], *args, pos0, usd, N_POS))
    s.commit()
    T['load_claims_s'] = round(time.time() - t0, 1)
    return sc, p


if __name__ == '__main__':
    out = dict(entities=[(f'E{i:02d}', 'USD', 'E00' if i else None, 1, 'full', 'Corporate') for i in range(N_ENT)],
               locations={'NA': ['NYC', 'SFO', 'CHI', 'TOR'], 'EMEA': ['LON', 'BER', 'PAR'], 'APAC': ['TOK', 'SIN', 'SYD']},
               ccs_per_entity=0, positions_per_cc=0)
    s, e, g, same, L = build('scale', out, data=False, clearance='restricted')
    actor = s.one("select principal_id from ul.principal where tenant_id = ul.t() and display_name = 'Admin'")
    cc0, pos0, per0, ent = bulk(s, e, actor)
    e = Engine(s)
    sc, p = claims(s, e, actor, cc0, pos0, ent)
    s.q("analyze ul.link"); s.q("analyze ul.member"); s.commit()
    d = e.pend[p]
    res = dict(core_unchanged=same, sizes=dict(links=s.one("select count(*) from ul.link where tenant_id = ul.t()"),
                                                members=s.one("select count(*) from ul.member where tenant_id = ul.t()"),
                                                claims=s.one("select count(*) from ul.claim where tenant_id = ul.t()")))
    res['links_at_rows'] = timed('links_at_all', lambda: len(s.q("select link_id from ul.links_at(%s)", (d,))))
    res['path_pos_entity'] = timed('path_map_position_cc_entity', lambda: len(s.q("select * from ul.path_map(1, %s, %s)", (['position_cc', 'cc_entity'], d))))
    res['path_pos_pl_line'] = timed('path_map_position_cc_function_line', lambda: len(s.q("select * from ul.path_map(1, %s, %s)", (['position_cc', 'cc_function', 'function_line'], d))))
    lt = s.one("select ul.lt(1, 'cc_rollup')")
    res['closure_rows'] = timed('closure_cc_rollup', lambda: len(s.q("select * from ul.closure(%s, %s)", (lt, d))))
    res['observed_rows'] = timed('observe_month', lambda: s.one("select ul.observe(1, %s, %s)", (sc, p)), reps=1); s.commit()
    f = timed('run_checks', lambda: s.q("select * from ul.run_checks(1, %s, null, %s, %s)", (d, sc, p)), reps=1)
    res['findings'] = len(f); res['findings_by_kind'] = {'%s|%s' % k: v for k, v in Counter((x[0], x[1]) for x in f).items()}
    res['te_misbookings_planted'] = N_POS // 200
    res['segment_view'] = timed('by_derived_function', lambda: len(e.by_derived(sc, p, ['cc_function', 'function_line'], 'd%d' % e.slot['CostCentre'])[0]), reps=1)
    res['workforce_groups'] = timed('workforce_by_location', lambda: len(e.workforce(sc, p, ['position_location'], k=5)), reps=1)
    # a reorg of one CC: stage, preview the derived views and checks, fingerprint
    cs = s.one("select ul.cs_open(1, 'reorg', 'move one CC', %s, %s)", (date(2026, 6, 1), actor))
    s.q("select ul.cs_move(%s, 'cc_entity', %s, %s)", (cs, cc0 + 5, ent[3])); s.commit()
    timed('cs_path_map_with_change_set', lambda: len(s.q("select * from ul.path_map(1, %s, %s, null, %s)", (['position_cc', 'cc_entity'], d, cs))), reps=1)
    timed('cs_checks_with_change_set', lambda: len(s.q("select * from ul.run_checks(1, %s, %s, %s, %s)", (d, cs, sc, p))), reps=1)
    timed('cs_fingerprint', lambda: s.one("select ul.cs_fingerprint(%s)", (cs,)), reps=1)
    # the full impact preview at this size: as declared (what an approver waits for) and with verify (every part)
    top = node(e, 'TOTAL')
    vpaths = [('function', ['cc_function', 'function_line'], 'd%d' % e.slot['CostCentre'])]
    pr = timed('preview_reorg_declared', lambda: e.preview(cs, sc, p, top, vpaths), reps=1)
    res['preview_reorg_declared'] = dict(computed=pr['computed'], checks_raised=len(pr['checks']['raised']), journals=len(pr['journals']))
    pv_ = timed('preview_reorg_verify', lambda: e.preview(cs, sc, p, top, vpaths, verify=True), reps=1)
    res['preview_reorg_verify'] = dict(moved=pv_['moved'], undeclared=pv_['undeclared'])
    s.commit()
    cs2 = s.one("select ul.cs_open(1, 'reorg', 'reclassify one CC', %s, %s)", (date(2026, 6, 1), actor))
    s.q("select ul.cs_move(%s, 'cc_function', %s, %s)", (cs2, cc0 + 5, [m for m in e.members_of('Function') if e.code[m] == 'Operations'][0])); s.commit()
    pr2 = timed('preview_classification_declared', lambda: e.preview(cs2, sc, p, top, vpaths), reps=1)
    res['preview_classification_declared'] = dict(computed=pr2['computed'], function_moves=bool(pr2['derived']))
    s.commit()
    # the cycle guard on a bulk statement: a 301-link ring among new CCs in one insert must be refused
    s.rollback()
    tx2 = s.begin(actor, 'structure', 'ring test')
    nx = s.one("select max(member_id) from ul.member where tenant_id = ul.t()") + 1
    s.q("""insert into ul.member (tenant_id, member_id, dim_id, code, measure_type, agg_op, created_tx)
           select ul.t(), %s + i, %s, 'RING_' || i, 'none', 'sum', %s from generate_series(0, 300) i""", (nx, e.dim_by_code['CostCentre'], tx2))
    t0 = time.time()
    try:
        s.q("""insert into ul.link (tenant_id, link_type_id, from_member_id, to_member_id, valid, tx_from)
               select ul.t(), %s, %s + i, %s + (i + 1) %% 301, '(,)', %s from generate_series(0, 300) i""", (s.one("select ul.lt(1, 'cc_rollup')"), nx, nx, tx2))
        res['bulk_ring_refused'] = False
    except Exception as ex:
        res['bulk_ring_refused'] = 'cycle' in str(ex); res['bulk_ring_message'] = str(ex).splitlines()[0]
    T['bulk_ring_check'] = round(time.time() - t0, 3)
    s.rollback()
    # graph questions an AI assistant would ask, answered in Postgres
    pos = pos0 + 4242
    timed('ai_who_is_connected_2_hops', lambda: s.q("select count(*) from ul.neighbours(%s, 2, %s)", (pos, d)), reps=1)
    timed('ai_who_is_connected_3_hops', lambda: s.q("select count(*) from ul.neighbours(%s, 3, %s)", (pos, d)), reps=1)
    res['ai_neighbours_2_hops'] = s.one("select count(*) from ul.neighbours(%s, 2, %s)", (pos, d))
    res['ai_neighbours_3_hops'] = s.one("select count(*) from ul.neighbours(%s, 3, %s)", (pos, d))
    s.commit()
    timed('ai_impact_of_entity_all_paths', lambda: s.q("""
        select count(*) from ul.path_map(1, %s, %s) pm where pm.end_id = %s""", (['position_cc', 'cc_entity'], d, ent[3])), reps=1)
    res['timings_s'] = T
    res['graph_db'] = 'Apache AGE and Neo4j are not installed here; not benchmarked.'
    print(json.dumps(res, indent=1, default=str))
    sys.exit(finish(res, 'results/t05_scale.json', extra={
        'planted_misbookings_all_found': res['findings_by_kind'].get('declared_vs_observed|position_cc') == res['te_misbookings_planted'] > 0,
        'every_position_reaches_entity_and_line': res['path_pos_entity'] == res['path_pos_pl_line'] == N_POS,
        'preview_nothing_undeclared': res['preview_reorg_verify']['undeclared'] == []}))
