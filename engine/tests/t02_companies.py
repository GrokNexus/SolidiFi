"""Four companies built by extending the universal default only. For each: core catalog unchanged, every
consolidation invariant holds, planted misbookings found with no false positives, and the extension's own
analytics (allocations, segment views) work on the platform engines unchanged."""
import sys, json, time; sys.path.insert(0, __import__('os').environ.get('UL_ROOT', '.'))
from tests.common import *
from tests.companies import COMPANIES

def probes(name, s, e, sc, p):
    """The four-company examples of the 13:39 table, read through the platform engines: shares by assignment, totals
    by mapping, what depends on what, the rule graph. Each returns figures and an ok flag."""
    d = e.pend[p]
    share = lambda path: {k: float(v) for k, v in s.q("""select m.code, sum(pm.weight) from ul.path_map(1, %s, %s) pm
                                                          join ul.member m on m.tenant_id = ul.t() and m.member_id = pm.end_id group by 1 order by 1""", (path, d))}
    dep = lambda code: sorted(r[0] for r in s.q("""select m.code from ul.dependents((select member_id from ul.member where tenant_id = ul.t() and code = %s), %s) x
                                                   join ul.member m on m.tenant_id = ul.t() and m.member_id = x.member_id""", (code, d)))
    r = {}
    if name == 'oil_gas':
        r['crew_by_field'] = share(['crew_field'])
        r['afe_by_asset'] = sorted(map(list, s.q("""select a.code, w.code from ul.path_map(1, '{afe_asset}', %s) pm join ul.member a on a.tenant_id = ul.t()
                                                    and a.member_id = pm.start_id join ul.member w on w.tenant_id = ul.t() and w.member_id = pm.end_id""", (d,))))
        r['tied_into_WELL_PB_001'] = dep('WELL_PB_001')
        r['operator_of_record_access'] = sorted({m for pr, m in [(x[0], e.code[x[1]]) for x in e.access(d)] if m.startswith(('WELL', 'PAD'))})
        r['ok'] = r['crew_by_field'] == {'ATHABASCA': 1.0, 'EAGLE_FORD': 0.4, 'PERMIAN_A': 1.6} and r['tied_into_WELL_PB_001'] == ['WELL_PB_002'] \
            and len(r['afe_by_asset']) == 4 and len(r['operator_of_record_access']) == 4
    elif name == 'meta_like':
        ad = e.by_derived(sc, p, ['admarket_region'], 'd6', [e.acc['Ad_Revenue']])
        total = sum(v for (k, a, x, u, v) in s.q("select * from ul.claim_by_slot(%s, %s, 'd6', %s)", (sc, p, [e.acc['Ad_Revenue']])))
        r['ad_revenue_by_region'], r['ad_revenue_unmapped'] = ad
        r['team_fte'] = share(['position_team'])
        r['apps_needing_PRJ_FEED_RANKING'] = dep('PRJ_FEED_RANKING')
        r['ok'] = ad[1] == 0 and len(ad[0]) >= 2 and set(ad[0]) <= {'US', 'EMEA', 'APAC'} and r['team_fte'] == {'TEAM_ADS': 1.5, 'TEAM_FEED': 1.5, 'TEAM_VR': 1.0} \
            and r['apps_needing_PRJ_FEED_RANKING'] == ['FEED_APP', 'PHOTO_APP'] and total != 0
    elif name == 'apple_like':
        order = {c: lv for k, c, lv in s.q("select * from ul.rule_order(1)")}
        r['rule_order'] = order
        kinds = dict(s.q("""select m.code, v.value #>> '{}' from ul.member m join ul.member_attr v on v.tenant_id = m.tenant_id and v.member_id = m.member_id
                            join ul.attr_definition ad on ad.tenant_id = v.tenant_id and ad.attr_id = v.attr_id and ad.code = 'kind' where m.tenant_id = ul.t()"""))
        r['counterparty_kinds'] = dict(sorted(__import__('collections').Counter(kinds.values()).items()))
        r['ok'] = order.get('supply_plan', -1) > order.get('demand_plan', 99) and r['counterparty_kinds'].get('customer') == 2 \
            and r['counterparty_kinds'].get('vendor') == 2 and r['counterparty_kinds'].get('intercompany') == 5
    elif name == 'anthropic_like':
        tok, un = e.by_derived(sc, p, ['customer_tier'], 'counterparty_id', [e.acc['API_Tokens']])
        r['api_tokens_by_tier'], r['api_tokens_no_tier'] = tok, un
        r['researcher_fte_by_run'] = share(['researcher_run'])
        r['runs_needing_CL_IOWA'] = dep('CL_IOWA')
        r['rule_order'] = [list(x) for x in s.q("select * from ul.rule_order(1)")]
        r['ok'] = set(tok) == {'TIER_ENTERPRISE', 'TIER_SCALE', 'TIER_BUILD'} and un > 0 and r['runs_needing_CL_IOWA'] == ['RUN_L_PRETRAIN'] \
            and r['researcher_fte_by_run'] == {'RUN_L_PRETRAIN': 1.7, 'RUN_M_POSTTRAIN': 1.3} \
            and [x[1] for x in r['rule_order']].index('clusters_to_models') > [x[1] for x in r['rule_order']].index('compute_to_clusters')
    return r


def run(name):
    c = COMPANIES[name]
    t0 = time.time()
    s, e, g, core_same, L = build(name, c['outline'], extension=c['ext'], ext_master=c['master'](), hook=c['hook'],
                                  plants=c['plants'], base_rates=c.get('rates'))
    res = {'company': name, 'core_unchanged': core_same, 'declared': L.counts, 'build_seconds': round(time.time() - t0, 1)}
    sc, p = e.scenario['Actual'], e.pid['FY2026 P06']
    con = e.consolidate(sc, p, node(e, c['total']))
    cf = e.cash_flow(con)
    res['invariants'] = verify(e, con, cf)
    res['statements'] = statements(e, con)
    res['ic_diff'] = {e.code[a]: v for a, v in con['tb'].items() if e.code[a].startswith('IC_Diff')}
    res['cash_flow'] = {k: v for k, v in cf.items() if not k.startswith('_')}
    found = checks(s, e, e.pend[p], sc, p)
    got = {(f[0], f[1], f[2]) for f in found}
    want = set(c['expect'])
    res['findings'] = [list(f) for f in found]
    res['planted_found'] = sorted(map(list, want & got)); res['planted_missed'] = sorted(map(list, want - got))
    res['info'] = sorted(map(list, {x for x in got - want if x[0] == 'reciprocal'}))
    res['false_positives'] = sorted(map(list, {x for x in got - want if x[0] != 'reciprocal'}))
    # the extension's own analytics, through the platform engines
    ex = {}
    for d in [x[0] for x in s.q("select code from ul.definition where tenant_id = ul.t() and kind = 'allocation' and status = 'active' and tx_to is null order by code")]:
        try:
            a = e.allocate(sc, p, d)
            ex['alloc_' + d] = dict(conserved=a['conserved'], lines_add_up=a['lines_add_up'], direct=a['direct_total'], landed=a['landed_total'], cycles=a['cycles'], lines=len(a['lines']),
                                    sample=a['lines'][:4])
        except Exception as x:
            ex['alloc_' + d] = 'error: ' + str(x)[:200]
            s.rollback()
    res['extension'] = ex
    res['segment_by_entity'] = e.by_derived(sc, p, ['cc_entity', 'entity_segment'], 'd1')[0]
    res['profit_centre_pl'] = e.by_derived(sc, p, ['cc_profit_centre'], 'd1')[0]
    res['extension_links'] = probes(name, s, e, sc, p)
    res['functional_pl'] = e.by_derived(sc, p, ['cc_function', 'function_line'], 'd1')[0]
    # decision 196: every model with measures, the default's and this company pack's, read as a document and staged
    # back gives no change item (tables -> document -> items -> tables)
    actor = s.one("select principal_id from ul.principal where tenant_id = ul.t() and kind = 'person' order by display_name limit 1")
    cs = s.one("select ul.cs_open(1, 'model', 'round trip', current_date, %s)", (actor,))
    items = {m: s.one("select ul.model_doc_stage(%s, ul.model_doc(1, %s))", (cs, m)) for (m,) in s.q(
        "select distinct m.code from ul.model m join ul.model_account a on a.tenant_id = m.tenant_id and a.model_id = m.model_id where m.tenant_id = ul.t() and a.tx_to is null order by 1")}
    s.rollback()
    res['model_document_round_trip'] = dict(items=items, ok=len(items) >= 5 and all(v == 0 for v in items.values()))
    return res, s, e

if __name__ == '__main__':
    names = sys.argv[1:] or list(COMPANIES)
    allres, rc = {}, 0
    for n in names:
        r, s, e = run(n)
        allres[n] = r
        print(n, r['core_unchanged'], r['invariants'], 'missed', r['planted_missed'], 'fp', r['false_positives'], 'examples_ok', r['extension_links'].get('ok'))
        print('   examples', json.dumps({k: v for k, v in r['extension_links'].items()}, default=str)[:900])
        print('   ', {k: (v if isinstance(v, str) else {kk: vv for kk, vv in v.items() if kk != 'sample'}) for k, v in r['extension'].items()})
        # "cycles" says whether an allocation was reciprocal (solved exactly): a figure, not a check
        rc |= finish(r, f'results/t02_{n}.json', info=('cycles',),
                     extra={'planted_all_found': not r['planted_missed'], 'no_false_positives': not r['false_positives']})
    sys.exit(rc)
