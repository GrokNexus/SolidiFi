"""Day one: a blank company loads master data, a trial balance and ownership, and gets statements,
consolidation, CTA, cash flow with CFA and eliminations with no configuration. Planted misbookings must surface."""
import sys, json; sys.path.insert(0, __import__('os').environ.get('UL_ROOT', '.'))
from tests.common import *

OUT = dict(entities=[('HoldCo', 'USD', None, 1, 'full', 'Corporate'), ('OpsUS', 'USD', 'HoldCo', 1, 'full', 'Americas'),
                     ('OpsEU', 'EUR', 'HoldCo', 0.8, 'full', 'Europe'), ('OpsUK', 'GBP', 'OpsEU', 0.75, 'full', 'Europe')],
           locations={'NA': ['NYC', 'SFO'], 'EMEA': ['LON', 'BER']}, ccs_per_entity=4, positions_per_cc=3,
           products={'Americas': ['P1', 'P2'], 'Europe': ['P3']}, ic=[('OpsUS', 'OpsEU'), ('OpsUK', 'OpsUS')],
           dividends=[('OpsUK', 2, 'OpsEU', 500000_00)], holding={'HoldCo': True})
PLANTS = [dict(kind='te_wrong_cc', entity='OpsUS', cc='CC_OpsUS_01', position='POS_000001'),
          dict(kind='cc_wrong_entity', entity='OpsEU', cc='CC_OpsUS_02'),
          dict(kind='ic_mismatch', buyer='OpsEU', seller='OpsUS', amount=5000_00)]

if __name__ == '__main__':
    s, e, g, core_same, L = build('dayone', OUT, plants=PLANTS)
    res = {'core_unchanged': core_same, 'loader_counts': L.counts}
    sc, p = e.scenario['Actual'], e.pid['FY2026 P06']
    con = e.consolidate(sc, p, node(e, 'TOTAL'))
    cf = e.cash_flow(con)
    res['invariants'] = verify(e, con, cf)
    res['statements'] = statements(e, con)
    res['ic_diff'] = {e.code[a]: v for a, v in con['tb'].items() if e.code[a].startswith('IC_Diff')}
    res['cash_flow'] = {k: v for k, v in cf.items() if not k.startswith('_')}
    found = checks(s, e, e.pend[p], sc, p)
    res['findings'] = [list(f) for f in found]
    want = {('declared_vs_observed', 'position_cc', 'POS_000001 -> CC_OpsUS_01'), ('declared_vs_observed', 'cc_entity', 'CC_OpsUS_02 -> OpsEU')}
    got = {(f[0], f[1], f[2]) for f in found}
    res['planted_found'] = sorted(map(list, want & got)); res['planted_missed'] = sorted(map(list, want - got))
    res['false_positives'] = sorted(map(list, got - want))
    # day one also gives: profit-centre P&L, a close calendar with its critical path, counterparty kinds, controls
    pc, pc_unmapped = e.by_derived(sc, p, ['cc_profit_centre'], 'd1')
    cc_total = sum(v for k, v in e.by_derived(sc, p, ['cc_entity'], 'd1')[0].items())
    cp = s.q("select task, early_finish, critical from ul.critical_path(1, 'task_after', 'duration_hours', %s)", (e.pend[p],))
    res['day_one_more'] = dict(profit_centre_pl=pc, profit_centre_unmapped=pc_unmapped, pc_equals_cc_total=sum(pc.values()) == cc_total,
                               close_finish_hours=float(max(r[1] for r in cp)), critical_tasks=[r[0] for r in cp if r[2]],
                               controls=s.one("select count(*) from ul.link where tenant_id = ul.t() and link_type_id = ul.lt(1, 'control_covers')"),
                               ic_counterparties=s.one("""select count(*) from ul.member_attr v join ul.attr_definition ad on ad.tenant_id = v.tenant_id
                                                        and ad.attr_id = v.attr_id and ad.code = 'kind' where v.tenant_id = ul.t() and v.value = '"intercompany"'"""))
    res['day_one_more']['ok'] = (res['day_one_more']['pc_equals_cc_total'] and pc_unmapped == 0 and res['day_one_more']['close_finish_hours'] == 28.0
                                 and res['day_one_more']['controls'] == 16 and res['day_one_more']['ic_counterparties'] == 4)
    print(json.dumps(res["invariants"]), res["planted_missed"], res["false_positives"], res["core_unchanged"], 'day_one_more', res['day_one_more'])
    sys.exit(finish(res, "results/t01_dayone.json",
                    extra={'planted_all_found': not res['planted_missed'], 'no_false_positives': not res['false_positives']}))
