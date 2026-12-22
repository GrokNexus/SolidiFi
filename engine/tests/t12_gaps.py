"""Coverage gaps of platform-v3.md section 17, the parts t01 to t03 do not already prove:
  G17  every change kind on every company: a reorg, a reclass and a disposal staged on each of the four company
       builds, previewed as declared and with verify; nothing may move outside the declared effects, and the
       consolidation invariants hold after the change
  G8   neighbours carry the link type and its semantic on every hop, so a graph nobody wrote code for (a company
       pack) reads as platform meaning
  G2   the rule graph: a dependency between definitions that closes a cycle with what a rule reads is refused
  G7   intercompany partners checked by the generic anomaly engine before any consolidation runs
  G13  lineage: a rename, a merge and a split of cost centres on 1 April; an as-is read hands each old cost
       centre's history to its successors by share, against figures worked out here from the claims
"""
import sys, json, time
from datetime import date
sys.path.insert(0, __import__('os').environ.get('UL_ROOT', '.'))
from tests.common import *
from tests.companies import COMPANIES
from tests.t03_scenarios import pv, who, mid, refused, PATHS, build_company
from collections import defaultdict
from fractions import Fraction as F

R = {}


def ops(e, name):
    """The operating entities in outline order (those that own cost centres)."""
    out = [x[0] for x in COMPANIES[name]['outline']['entities'] if not COMPANIES[name]['outline'].get('holding', {}).get(x[0])]
    return out


def every_change_kind(name):
    s, e, g, same, L = build_company(name)
    sc, p = e.scenario['Actual'], e.pid['FY2026 P06']
    top, admin = node(e, 'TOTAL'), who(s, 'Admin')
    out = {'core_unchanged': same}
    o = ops(e, name)
    # reorg: the first operating entity's CC_..._01 moves to the second operating entity (legal home and CC group)
    cc = mid(e, 'CostCentre', f'CC_{o[0]}_01')
    cs = s.one("select ul.cs_open(1, 'reorg', 'generic reorg', %s, %s)", (date(2026, 4, 1), admin))
    s.q("select ul.cs_move(%s, 'cc_entity', %s, %s)", (cs, cc, node(e, o[1])))
    s.q("select ul.cs_move(%s, 'cc_rollup', %s, %s)", (cs, cc, mid(e, 'CostCentre', f'CCG_{o[1]}'))); s.commit()
    v = pv(e, cs, sc, p, top, PATHS)
    out['reorg'] = dict(v['_effects'], balances_unchanged=not v['balances'], journals=len(v['journals']),
                        ok=v['_effects']['undeclared'] == [] and v['_effects']['declared_equals_verify'] and not v['balances'] and len(v['journals']) > 0)
    s.q("update ul.change_set set status = 'withdrawn' where tenant_id = ul.t() and change_set_id = %s", (cs,)); s.commit()
    # reclass: a new statement line takes the extension's first expense account (or COGS)
    L.apply({'members': {'Account': [{'code': 'New_Line'}]}}, 'new line'); s.commit()
    e = Engine(s)
    ext_exp = [a['code'] for a in COMPANIES[name]['ext']['members'].get('Account', []) if a.get('class') == 'expense'] or ['COGS']
    cs = s.one("select ul.cs_open(1, 'reclass', 'generic reclass', %s, %s)", (date(2026, 1, 1), admin))
    s.q("select ul.cs_add(%s, 'account_rollup', %s, %s)", (cs, mid(e, 'Account', 'New_Line'), mid(e, 'Account', 'PL')))
    s.q("select ul.cs_move(%s, 'account_rollup', %s, %s)", (cs, e.acc[ext_exp[0]], mid(e, 'Account', 'New_Line'))); s.commit()
    v = pv(e, cs, sc, p, top, PATHS, 'account_rollup')
    st = v.get('statement', {})
    out['reclass'] = dict(v['_effects'], account=ext_exp[0], balances_unchanged=not v['balances'], lines_net_to_zero=sum(a - b for b, a in st.values()) == 0,
                          ok=v['_effects']['undeclared'] == [] and v['_effects']['declared_equals_verify'] and not v['balances'] and bool(st))
    s.q("update ul.change_set set status = 'withdrawn' where tenant_id = ul.t() and change_set_id = %s", (cs,)); s.commit()
    # disposal: the last subsidiary's ownership ends on 1 June (no proceeds booked: the group gives it away)
    sub = [x[0] for x in COMPANIES[name]['outline']['entities'] if x[2]][-1]
    link = s.one("""select l.link_id from ul.link l join ul.link_type t on t.tenant_id = l.tenant_id and t.link_type_id = l.link_type_id
                    where l.tenant_id = ul.t() and t.code = 'ownership' and l.from_member_id = %s and l.tx_to is null and l.change_set_id is null""", (node(e, sub),))
    cs = s.one("select ul.cs_open(1, 'disposal', 'generic disposal', %s, %s)", (date(2026, 6, 1), admin))
    s.q("select ul.cs_end(%s, %s)", (cs, link)); s.commit()
    v = pv(e, cs, sc, p, top, PATHS)
    out['disposal'] = dict(v['_effects'], entity=sub, disposed=v.get('disposed'), invariants=v.get('invariants'),
                           ok=v['_effects']['undeclared'] == [] and v['_effects']['declared_equals_verify'] and bool(v.get('disposed'))
                           and all(v.get('invariants', {}).values()))
    out['ok'] = all(out[k]['ok'] for k in ('reorg', 'reclass', 'disposal')) and same
    s.close()
    return out


def semantics_on_hops():
    """Two hops round a well in the oil and gas pack: every hop names its link type and that type's semantic."""
    s, e, g, same, L = build_company('oil_gas')
    d = e.pend[e.pid['FY2026 P06']]
    w = mid(e, 'Asset', 'WELL_PB_001')
    rows = s.q("""select m.code, n.hops, v.code, n.link_type, n.semantic, n.direction from ul.neighbours(%s, 2, %s) n
                  join ul.member m on m.tenant_id = ul.t() and m.member_id = n.member_id
                  left join ul.member v on v.tenant_id = ul.t() and v.member_id = n.via_member_id order by n.hops, m.code""", (w, d))
    # the sentence a reader (or the AI layer) builds from semantics alone, for a pack it has never seen
    words = {'mapping': 'is classified as', 'allocation': 'shares cost with', 'dependency': 'depends on', 'hierarchy': 'rolls up with',
             'assignment': 'is assigned with', 'ownership': 'is owned with', 'equivalence': 'is the same as', 'membership': 'is grouped with'}
    said = [f"{via} {words.get(sem, sem)} {m} ({lt})" if dr == 'out' else f"{m} {words.get(sem, sem)} {via} ({lt})"
            for m, h, via, lt, sem, dr in rows if h == 1]
    sems = {r[4] for r in rows if r[1] > 0}
    r = dict(rows=len(rows), first_hop=said, semantics=sorted(sems),
             ok=all(x[3] and x[4] for x in rows if x[1] > 0) and {'mapping', 'allocation', 'dependency'} <= sems)
    s.close()
    return r


def rule_graph_cycle():
    """clusters_to_models reads compute_to_clusters (its body's inputs). Saying compute_to_clusters must run after
    clusters_to_models closes a cycle: refused."""
    s, e, g, same, L = build_company('anthropic_like', hook=lambda g, e: None)
    order = [list(x) for x in s.q("select * from ul.rule_order(1)")]
    try:
        L.apply({'links': [{'type': 'rule_after', 'from': 'compute_to_clusters', 'to': 'clusters_to_models'}]}, 'cycle'); s.commit()
        res = dict(refused=False)
    except Exception as x:
        s.rollback()
        res = dict(refused='cycle' in str(x), message=str(x).split('\n')[0])
    s.close()
    # since decision 75 the default pack's rules and contracts are in the order too: the two allocations keep theirs
    return dict(order_before=order, cycle=res, ok=res['refused'] and [o[1] for o in order if o[0] == 'allocation'] == ['compute_to_clusters', 'clusters_to_models'])


def ic_before_consolidation():
    """The intercompany partner checks run from claims and links alone: no consolidation is computed first."""
    s, e, g, same, L = build_company('meta_like')
    sc, p = e.scenario['Actual'], e.pid['FY2026 P06']
    t0 = time.time()
    f = s.q("select * from ul.run_checks(1, %s, null, %s, %s) where check_code = 'observed_needs_link' and link_type = 'ic_partner_is_group_entity'",
            (e.pend[p], sc, p))
    r = dict(findings=[list(x) for x in f], seconds=round(time.time() - t0, 2),
             ok={x[2] for x in f} == {'CUST_ADVERTISER_A', 'IC_Platforms_Singapore in Platforms_Singapore'})
    s.close()
    return r


def lineage():
    """On 1 April: CC_OpsUS_00 is renamed CC_OpsUS_00R; CC_OpsUS_01 and CC_OpsUS_02 merge into CC_OpsUS_M;
    CC_OpsEU_00 splits 70/30 into CC_OpsEU_A and CC_OpsEU_B. Each successor has its own function. Read the six
    months by function as was (history where it was booked) and as is at 30 June (history follows lineage)."""
    from tests.t01_dayone import OUT
    s, e, g, same, L = build('lineage', OUT)
    sc = e.scenario['Actual']
    per = [e.pid[f'FY2026 P0{i}'] for i in range(1, 7)]
    new = {'CC_OpsUS_00R': ('OpsUS', 'Research_Development'), 'CC_OpsUS_M': ('OpsUS', 'General_Admin'),
           'CC_OpsEU_A': ('OpsEU', 'Sales_Marketing'), 'CC_OpsEU_B': ('OpsEU', 'Operations')}
    lin = [('CC_OpsUS_00', 'CC_OpsUS_00R', 1, 'rename'), ('CC_OpsUS_01', 'CC_OpsUS_M', 1, 'merge'), ('CC_OpsUS_02', 'CC_OpsUS_M', 1, 'merge'),
           ('CC_OpsEU_00', 'CC_OpsEU_A', 0.7, 'split'), ('CC_OpsEU_00', 'CC_OpsEU_B', 0.3, 'split')]
    links = []
    for cc, (ent, fn_) in new.items():
        links += [{'type': 'cc_entity', 'from': cc, 'to': ent}, {'type': 'cc_function', 'from': cc, 'to': fn_},
                  {'type': 'cc_location', 'from': cc, 'to': 'NYC'}, {'type': 'cc_profit_centre', 'from': cc, 'to': 'PC_Americas' if ent == 'OpsUS' else 'PC_Europe'},
                  {'type': 'cc_rollup', 'from': cc, 'to': 'CCG_' + ent}]
    links += [{'type': 'cc_lineage', 'from': a, 'to': b, 'weight': w, 'props': {'kind': k}, 'from_date': '2026-04-01'} for a, b, w, k in lin]
    L.apply({'members': {'CostCentre': list(new)}, 'links': links}, 'lineage'); s.commit()
    e = Engine(s)
    was, uw = e.by_derived_range(sc, per, ['cc_function'], 'd1', 'as_was')
    is_, ui = e.by_derived_range(sc, per, ['cc_function'], 'd1', 'as_is', date(2026, 6, 30))
    # independent: each cost centre's claims by month, its function on 30 June, and the lineage shares written above
    fn_of = {e.code[a]: e.code[b] for a, b, w in s.q("select * from ul.path_map(1, '{cc_function}', '2026-06-30')")}
    share = {}
    for a, b, w, k in lin:
        share.setdefault(a, []).append((b, F(str(w))))
    exp = defaultdict(lambda: defaultdict(F))
    for pid in per:
        # money accounts, as the functional view adds them (heads are not money)
        for k, a, x, u, v in s.q("select * from ul.claim_by_slot(%s, %s, 'd1', %s)", (sc, pid, e.money_accounts)):
            if k is None:
                continue
            rv = e.to_rep(v, u, pid)
            for c2, w in share.get(e.code[k], [(e.code[k], F(1))]):
                exp[pid][fn_of[c2]] += F(rv) * w
    exp = {p: {f: rnd(v) for f, v in r.items()} for p, r in exp.items()}
    diff = {p: {f: (is_.get(p, {}).get(f, 0), exp[p].get(f, 0)) for f in set(exp[p]) | set(is_.get(p, {})) if abs(is_.get(p, {}).get(f, 0) - exp[p].get(f, 0)) > 1}
            for p in per}
    succ = sorted([e.code[a], e.code[b], float(w)] for a, b, w in s.q("select * from ul.successors('2026-06-30')"))
    tot = lambda r: sum(sum(x.values()) for x in r.values())
    r = dict(successors=succ, as_was_P01=was.get(per[0]), as_is_P01=is_.get(per[0]), differences=diff,
             totals_equal=abs(tot(was) - tot(is_)) <= 6, unmapped=(uw, ui),
             before_april=s.q("select count(*) from ul.successors('2026-03-31')")[0][0])
    r['ok'] = (not any(diff.values()) and r['totals_equal'] and r['before_april'] == 0 and len(succ) == 5
               and was.get(per[0]) != is_.get(per[0]))
    s.close()
    return r


if __name__ == '__main__':
    t0 = time.time()
    for n in COMPANIES:
        R[n] = every_change_kind(n)
        print(n, {k: (v['ok'] if isinstance(v, dict) else v) for k, v in R[n].items()}, flush=True)
    R['semantics_on_hops'] = semantics_on_hops(); print('semantics_on_hops', R['semantics_on_hops']['ok'], R['semantics_on_hops']['first_hop'][:6])
    R['rule_graph_cycle'] = rule_graph_cycle(); print('rule_graph_cycle', R['rule_graph_cycle'])
    R['ic_before_consolidation'] = ic_before_consolidation(); print('ic_before_consolidation', R['ic_before_consolidation'])
    R['lineage'] = lineage(); print('lineage', {k: v for k, v in R['lineage'].items() if k not in ('as_was_P01', 'as_is_P01')})
    R['seconds'] = round(time.time() - t0, 1)
    R['ok'] = all(R[k]['ok'] for k in R if isinstance(R[k], dict))
    open('results/t12_gaps.json', 'w').write(json.dumps(R, indent=1, default=str))
    print('ALL OK' if R['ok'] else 'FAILED', R['seconds'])
    sys.exit(0 if R['ok'] else 1)
