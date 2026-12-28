"""v3: every mechanism added to carry the decisions, tested on a company built by extension only (the oil and gas
company with its acquisition from t03). Each section records what it expected, what it got, and ok."""
import sys, json, time, threading, traceback
from datetime import date
from fractions import Fraction as F
sys.path.insert(0, __import__('os').environ.get('UL_ROOT', '.'))
from tests.common import *
from tests import t03_scenarios as T3
from ulp.db import Session, connect

R = {}
refused, who = T3.refused, T3.who


def section(name):
    def deco(fn):
        def run(*a):
            t0 = time.time()
            try:
                R[name] = fn(*a)
            except Exception as x:
                R[name] = dict(ok=False, error=str(x).split('\n')[0], trace=traceback.format_exc()[-1500:])
                try:
                    S.rollback()
                except Exception:
                    pass
            R[name]['seconds'] = round(time.time() - t0, 2)
            print(name, R[name].get('ok'), R[name].get('error', ''), flush=True)
        return run
    return deco


t0 = time.time()
r3, S, E = T3.acquisition(record=False)     # the records section below writes the record
FP0 = catalog_fingerprint()
R['setup'] = dict(acquisition_cfa_ok=r3['check']['cfa_ok'], core_unchanged=r3['core_unchanged'], seconds=round(time.time() - t0, 1))
s, e = S, E
ADMIN, APPR = who(s, 'Admin'), who(s, 'Approver')
s.q("insert into ul.principal (tenant_id, principal_id, kind, display_name) values (ul.t(), gen_random_uuid(), 'agent', 'Assistant')"); s.commit()
AGENT = who(s, 'Assistant')
SC, PLAN = e.scenario['Actual'], e.scenario['Plan']
P = lambda n: e.pid['FY2026 P%02d' % n]
N = lambda c: node(e, c)
GULF, UP, NSEA, USON, CAN = N('Gulf_Offshore'), N('Upstream_Holdings'), N('North_Sea_AS'), N('US_Onshore'), N('Canada_Oilsands')
USD = e.rep_unit
ACQ = date(2026, 4, 1)


def bal(ent, pred, period):
    return sum(v for en, a, f, cp, u, pid, v in e.local_tb(SC, period) if en == ent and pred(a, cp))


def net_assets():
    return int(bal(GULF, lambda a, cp: e.acls[a]['cls'] in ('asset', 'liability'), P(3)))


def consideration():
    inv = lambda a, cp: e.acls[a]['role'] == 'investment' and cp and e.code[cp] == 'IC_Gulf_Offshore'
    return int(bal(UP, inv, P(4)) - bal(UP, inv, P(3)))


def lines(net, cons):
    """The engine drafts the lines from the claims as they stand; net and consideration must agree with that draft."""
    b, ln = e.draft_record('acquisition', SC, GULF, UP, ACQ)
    assert b['net_assets_local'] == net and b['consideration_local'] == cons, (b, net, cons)
    return ln


def goodwill_read():
    con = e.consolidate(SC, P(6), N('TOTAL'))
    return sum(v for (x, a, f), v in con['lines'].items() if a == e.by_role['goodwill'][0])


def basis(net, cons):
    return {'net_assets_local': net, 'consideration_local': cons, 'unit_id': USD, 'nci_measurement': 'proportionate'}


def breaks(rid):
    return {c: dict(broken=b, expected=None if x is None else float(x), actual=None if y is None else float(y))
            for c, b, x, y, d in s.q("select * from ul.record_breaks(%s)", (rid,))}


def requirements(d):
    return {e.code[en]: dict(method=m, share=float(sh), translation=tr, cta=cta, nci=nci, equity_pickup=eq, record_needed=rn)
            for en, inv, m, sh, tr, cta, nci, eq, rn in s.q("select * from ul.consolidation_requirements(1, %s)", (d,))}


def post(rows, origin='O_LEDGER'):
    g = Gen(s, e)
    for ent, acc, amt, per, kw in rows:
        g.post(ent, acc, amt, per, origin=origin, **kw)
    g.flush(); s.commit()


REC = {}


# ------------------------------------------------------------------------------------------- C. consolidation records
@section('records')
def records():
    r, ok = {}, []
    req0 = requirements(date(2026, 6, 30))
    r['requirement_before'] = req0['Gulf_Offshore']
    ok.append(req0['Gulf_Offshore']['record_needed'] == 'acquisition')
    net, cons = net_assets(), consideration()
    args = lambda prep, app, ln=None: ('acquisition', 1, SC, GULF, UP, ACQ, json.dumps(basis(net, cons)), json.dumps(ln or lines(net, cons)), prep, app)
    q = "select ul.record_create(%s, %s, %s, %s, %s, %s, %s, %s, %s, %s)"
    r['same_person_refused'] = refused(s, q, args(ADMIN, ADMIN), 'cannot approve')
    r['agent_approver_refused'] = refused(s, q, args(ADMIN, AGENT), 'AI agent cannot approve')
    bad = lines(net, cons); bad[0]['amount'] += 1
    r['unbalanced_refused'] = refused(s, q, args(ADMIN, APPR, bad), 'do not sum to zero')
    neg = [{'account_id': e.by_role['goodwill'][0], 'unit_id': USD, 'amount': -100},
           {'account_id': e.by_role['share_capital'][0], 'unit_id': USD, 'amount': 100}]
    r['negative_goodwill_refused'] = refused(s, q, args(ADMIN, APPR, neg), 'cannot be negative')
    rid = s.one(q, args(ADMIN, APPR)); s.commit()
    REC['id'] = rid
    b = breaks(rid)
    gw_read = goodwill_read()
    r['v1'] = dict(goodwill=cons - net, goodwill_engine=gw_read, breaks=b)
    ok += [cons - net == gw_read, not any(v['broken'] for v in b.values())]
    r['requirement_after'] = requirements(date(2026, 6, 30))['Gulf_Offshore']['record_needed']
    ok.append(r['requirement_after'] is None)
    r['second_record_refused'] = refused(s, q, args(ADMIN, APPR), 'already exists')
    r['edit_refused'] = refused(s, "update ul.consolidation_record set basis = '{}' where tenant_id = ul.t() and record_id = %s", (rid,), 'frozen')
    r['delete_refused'] = refused(s, "delete from ul.consolidation_record where tenant_id = ul.t() and record_id = %s", (rid,), 'never deleted')
    r['line_added_later_refused'] = refused(s, "insert into ul.consolidation_record_line (tenant_id, record_id, version, line_no, account_id, unit_id, amount) values (ul.t(), %s, 1, 9, %s, %s, 0)",
                                            (rid, e.by_role['goodwill'][0], USD), 'only with their record')
    r['fix_without_break_refused'] = refused(s, "select ul.record_fix(%s, 'recompute', %s, %s, %s, %s)", (rid, ADMIN, APPR, json.dumps(basis(net, cons)), json.dumps(lines(net, cons))), 'no break')
    r['other_fix_refused'] = refused(s, "select ul.record_fix(%s, 'edit', %s, %s)", (rid, ADMIN, APPR), 'recompute or redate')
    # 1 basis: a late correction to the acquired entity's pre-acquisition months
    post([('Gulf_Offshore', 'Cash', 5_000_00, P(2), {}), ('Gulf_Offshore', 'Retained_Earnings', -5_000_00, P(2), {})])
    b = breaks(rid)
    r['late_correction'] = dict(basis=b['basis'], others_clear=not any(v['broken'] for k, v in b.items() if k != 'basis'))
    ok += [b['basis']['broken'], b['basis']['actual'] - b['basis']['expected'] == 5_000_00, r['late_correction']['others_clear']]
    net2 = net_assets()
    v2 = s.one("select ul.record_fix(%s, 'recompute', %s, %s, %s, %s)", (rid, ADMIN, APPR, json.dumps(basis(net2, cons)), json.dumps(lines(net2, cons)))); s.commit()
    b = breaks(rid)
    r['after_recompute'] = dict(version=v2, clear=not any(v['broken'] for v in b.values()))
    ok.append(v2 == 2 and r['after_recompute']['clear'])
    # 2 price: the consideration moves after the record
    post([('Upstream_Holdings', 'Investment', 1_000_00, P(4), {'cp': 'IC_Gulf_Offshore'}), ('Upstream_Holdings', 'Cash', -1_000_00, P(4), {})])
    b = breaks(rid)
    r['price_change'] = b['price']
    ok.append(b['price']['broken'] and b['price']['actual'] - b['price']['expected'] == 1_000_00)
    cons2 = consideration()
    s.q("select ul.record_fix(%s, 'recompute', %s, %s, %s, %s)", (rid, ADMIN, APPR, json.dumps(basis(net2, cons2)), json.dumps(lines(net2, cons2)))); s.commit()
    # redate: the only other fix
    v4 = s.one("select ul.record_fix(%s, 'redate', %s, %s, null, null, %s)", (rid, ADMIN, APPR, date(2026, 4, 2))); s.commit()
    b = breaks(rid)
    eff = s.one("select effective from ul.consolidation_record where tenant_id = ul.t() and record_id = %s and status = 'frozen'", (rid,))
    r['after_redate'] = dict(version=v4, effective=str(eff), clear=not any(v['broken'] for v in b.values()))
    ok.append(v4 == 4 and eff == date(2026, 4, 2) and r['after_redate']['clear'])
    r['history'] = s.q("select version, status, fix from ul.consolidation_record where tenant_id = ul.t() and record_id = %s order by version", (rid,))
    ok.append([h[1] for h in r['history']] == ['superseded'] * 3 + ['frozen'])
    # 3 integrity: a line changed under the platform (as the owner, with triggers off), then put back
    pg = connect('postgres', autocommit=True); c = pg.cursor()
    c.execute("set session_replication_role = replica")
    c.execute("update ul.consolidation_record_line set amount = amount + 1 where record_id = %s and version = 4 and line_no = 1", (rid,))
    b = breaks(rid); s.commit()
    r['tampered_line'] = b['integrity']
    c.execute("update ul.consolidation_record_line set amount = amount - 1 where record_id = %s and version = 4 and line_no = 1", (rid,))
    pg.close()
    ok.append(b['integrity']['broken'] and not breaks(rid)['integrity']['broken'])
    s.commit()
    r['ok'] = all(ok) and all(v['refused'] for k, v in r.items() if isinstance(v, dict) and 'refused' in v)
    return r


# ------------------------------------------------------------------------------------------- fifth check: dividends
@section('dividends')
def dividends():
    r = {}
    rows = lambda per: [dict(payer=e.code[a], payee=e.code[b], owner_share=float(c), income=float(d), gap=float(g), broken=k)
                        for a, b, c, d, g, k in s.q("select * from ul.dividend_breaks(1, %s, %s)", (SC, per))]
    r['as_loaded_p04'] = rows(P(4)); s.commit()
    r['no_dividends_p05'] = rows(P(5)); s.commit()
    post([('Upstream_Holdings', 'Dividend_Income', -1_000_000_00, P(4), {'cp': 'IC_North_Sea_AS'}), ('Upstream_Holdings', 'Cash', 1_000_000_00, P(4), {})])
    r['income_overstated_p04'] = rows(P(4)); s.commit()
    post([('Upstream_Holdings', 'Dividend_Income', -1_000_00, P(5), {'cp': 'IC_North_Sea_AS'}), ('Upstream_Holdings', 'Cash', 1_000_00, P(5), {})])
    r['income_without_declaration_p05'] = rows(P(5)); s.commit()
    a, b, c = r['as_loaded_p04'], r['income_overstated_p04'], r['income_without_declaration_p05']
    r['ok'] = (len(a) == 1 and a[0]['payer'] == 'North_Sea_AS' and not a[0]['broken'] and r['no_dividends_p05'] == []
               and len(b) == 1 and b[0]['broken'] and len(c) == 1 and c[0]['broken'])
    return r


# ------------------------------------------------------------------------------------------- AI: where eliminations happen
@section('ic_elimination_points')
def ic_points():
    r, bad, n = {}, [], 0
    for per in (P(3), P(6)):
        st = e.structure(e.pend[per])
        for en, pa, kind, amt, at in s.q("select * from ul.ic_elimination_points(1, %s, %s)", (SC, per)):
            n += 1
            if at != e.lcp(st, en, pa):
                bad.append((e.code[en], e.code[pa], kind, at))
        s.commit()
    r['sample'] = [(e.code[a], e.code[b], k, float(v), e.code[x]) for a, b, k, v, x in s.q("select * from ul.ic_elimination_points(1, %s, %s)", (SC, P(3)))][:6]
    s.commit()
    r.update(pairs_checked=n, disagree_with_engine=bad, ok=n > 0 and not bad)
    return r


# ------------------------------------------------------------------------------------------- E. operator diff
@section('operator_diff')
def operator_diff():
    r = {}
    d = date(2026, 6, 30)
    et = s.one("select link_type_id from ul.link_type where tenant_id = ul.t() and code = 'entity_rollup'")
    nodes = sorted({m for row in s.q("select from_member_id, to_member_id from ul.links_at(%s) where link_type_id = %s", (d, et)) for m in row})
    s.commit()
    before = {n: e.consolidate(SC, P(6), n)['tb'] for n in nodes}
    tx_a = s.one("select max(tx) from ul.commit_log where tenant_id = ul.t()")
    REC['tx_a'] = tx_a
    REC['hash_a'] = s.one("select ul.structure_hash(1, %s)", (tx_a,))
    s.q("""insert into ul_cache.calc_cache (tenant_id, model_id, scenario_id, as_of_tx, rule_set_hash, cell_hash, period_id, entity_id, account_id, unit_id, amount)
           select ul.t(), 1, %s, %s, '\\x00', sha256(int4send(n)), %s, n, %s, %s, 0 from unnest(%s::int[]) n""",
        (SC, tx_a, P(6), e.by_role['goodwill'][0], USD, nodes)); s.commit()
    cs = s.one("select ul.cs_open(1, 'ownership', 'Sell 20%% of Gulf_Offshore, move US_Onshore', %s, %s)", (date(2026, 6, 1), ADMIN))
    s.q("select ul.cs_move(%s, 'ownership', %s, %s, 0.8, %s)", (cs, GULF, UP, json.dumps({'method': 'full', 'voting': 0.8, 'nci_measurement': 'proportionate'})))
    s.q("select ul.cs_move(%s, 'entity_rollup', %s, %s)", (cs, USON, N('S_International')))
    fp = s.one("select ul.cs_fingerprint(%s)", (cs,)); s.commit()
    tx_b = T3.lifecycle(s, e, cs, {'fingerprint': fp})
    e2 = Engine(s)
    after = {n: e2.consolidate(SC, P(6), n)['tb'] for n in nodes}
    changed = {n for n in nodes if before[n] != after[n]}
    affected = {m for (m,) in s.q("select member_id from ul.operator_affected(1, %s, %s, %s)", (tx_a, tx_b, d))}
    dropped = s.one("select ul.cache_invalidate(1, %s, %s, %s)", (tx_a, tx_b, d))
    left = {m for (m,) in s.q("select entity_id from ul_cache.calc_cache where tenant_id = ul.t() and as_of_tx = %s", (tx_a,))}
    s.commit()
    r.update(nodes=len(nodes), changed=sorted(e.code[n] for n in changed), affected=sorted(e.code[n] for n in affected if n in nodes),
             missed=sorted(e.code[n] for n in changed - affected), over_invalidated=sorted(e.code[n] for n in (affected & set(nodes)) - changed),
             cache_rows_dropped=dropped, stale_cells_served=sorted(e.code[n] for n in changed & left))
    b = breaks(REC['id'])
    r['record_structure_break'] = b['structure']
    req = requirements(date(2026, 6, 30))['Gulf_Offshore']
    r['requirement_after_partial_sale'] = req
    REC['tx_b'] = tx_b
    r['ok'] = (not r['missed'] and not r['stale_cells_served'] and len(changed) > 0 and b['structure']['broken']
               and req['record_needed'] == 'equity_transaction' and req['nci'])
    return r


# ------------------------------------------------------------------------------------------- G. as-was and as-is
@section('as_was')
def as_was():
    r = {}
    per = [P(i) for i in range(1, 7)]
    tot = {}
    for k, a, x, u, v in s.q("select * from ul.claim_by_slot(%s, %s, 'd1')", (SC, P(1))):
        if k is not None:
            tot[k] = tot.get(k, 0) + abs(v)
    s.commit()
    cc = max(tot, key=tot.get)
    lt = s.one("select link_type_id from ul.link_type where tenant_id = ul.t() and code = 'cc_function'")
    old = s.one("select to_member_id from ul.links_at(%s) where link_type_id = %s and from_member_id = %s", (date(2026, 1, 31), lt, cc))
    new = [m for m in e.members_of('Function') if m != old][0]
    eff = date(2026, 4, 1)
    cs = s.one("select ul.cs_open(1, 'reorg', 'Move a cost centre to another function', %s, %s)", (eff, ADMIN))
    s.q("select ul.cs_move(%s, 'cc_function', %s, %s)", (cs, cc, new))
    fp = s.one("select ul.cs_fingerprint(%s)", (cs,)); s.commit()
    T3.lifecycle(s, e, cs, {'fingerprint': fp})
    e2 = Engine(s)
    was, _ = e2.by_derived_range(SC, per, ['cc_function'], 'd1', 'as_was')
    is_, _ = e2.by_derived_range(SC, per, ['cc_function'], 'd1', 'as_is', date(2026, 6, 30))
    s.commit()
    oc, nc = e.code[old], e.code[new]
    label = {q[0]: q[1] for q in e2.periods}   # period ids are not member ids: e.code would name an account
    checks = []
    for p in per:
        # the cost centre's money only: the functional view adds money accounts, never heads (engine money_accounts)
        amt = sum(e2.to_rep(v, u, p) for k, a, x, u, v in s.q("select * from ul.claim_by_slot(%s, %s, 'd1', %s)", (SC, p, e2.money_accounts)) if k == cc)
        before_move = e2.pend[p] < eff
        dn = is_[p].get(nc, 0) - was[p].get(nc, 0)
        do = was[p].get(oc, 0) - is_[p].get(oc, 0)
        exp = amt if before_move else 0
        checks.append(dict(period=label[p], before_move=before_move, cc_amount=amt, new_fn_shift=dn, old_fn_shift=do,
                           totals_equal=sum(was[p].values()) == sum(is_[p].values()), ok=dn == exp and do == exp))
        s.commit()
    r.update(cost_centre=e.code[cc], from_function=oc, to_function=nc, effective=str(eff), periods=checks,
             ok=all(c['ok'] and c['totals_equal'] for c in checks) and any(c['cc_amount'] for c in checks if c['before_move']))
    return r


# ------------------------------------------------------------------------------------------- A. go-live and change control
@section('change_control')
def change_control():
    r = {}
    r['agent_cannot_go_live'] = refused(s, "select ul.go_live(%s)", (AGENT,), 'AI agent cannot')
    r['live_tx'] = s.one("select ul.go_live(%s)", (ADMIN,)); s.commit()
    r['second_go_live_refused'] = refused(s, "select ul.go_live(%s)", (ADMIN,), 'already live')
    own = s.one("select link_type_id from ul.link_type where tenant_id = ul.t() and code = 'ownership'")
    lk = s.one("select link_id from ul.links_at(%s) where link_type_id = %s and from_member_id = %s", (date(2026, 6, 30), own, NSEA))
    t = lambda: s.one("select ul.begin_commit(%s, 'structure', '\\x01')", (ADMIN,))
    try:
        tx = t()
        s.q("insert into ul.link (tenant_id, link_type_id, from_member_id, to_member_id, weight, props, valid, tx_from) values (ul.t(), %s, %s, %s, 0.5, %s, '[2027-01-01,)', %s)",
            (own, NSEA, UP, json.dumps({'method': 'full', 'voting': 0.5}), tx))
        r['direct_insert_refused'] = dict(refused=False); s.rollback()
    except Exception as x:
        s.rollback(); r['direct_insert_refused'] = dict(refused='approved change set' in str(x), message=str(x).split('\n')[0])
    try:
        tx = t()
        s.q("update ul.link set tx_to = %s where tenant_id = ul.t() and link_id = %s", (tx, lk))
        r['direct_close_refused'] = dict(refused=False); s.rollback()
    except Exception as x:
        s.rollback(); r['direct_close_refused'] = dict(refused='approved change set' in str(x), message=str(x).split('\n')[0])
    applied = s.one("select change_set_id from ul.change_set where tenant_id = ul.t() and status = 'applied' limit 1")
    try:
        tx = t()
        s.q("select set_config('ul.cs_applying', %s, true)", (str(applied),))
        s.q("update ul.link set tx_to = %s where tenant_id = ul.t() and link_id = %s", (tx, lk))
        r['spoofed_apply_refused'] = dict(refused=False); s.rollback()
    except Exception as x:
        s.rollback(); r['spoofed_apply_refused'] = dict(refused='not approved' in str(x), message=str(x).split('\n')[0])
    r['stage_into_applied_refused'] = refused(s, """insert into ul.link (tenant_id, link_type_id, from_member_id, to_member_id, weight, props, valid, tx_from, change_set_id, cs_op)
        select ul.t(), %s, %s, %s, 0.5, %s, '[2027-01-01,)', created_tx, change_set_id, 'add' from ul.change_set where tenant_id = ul.t() and change_set_id = %s""",
        (own, NSEA, UP, json.dumps({'method': 'full', 'voting': 0.5}), applied), 'draft change set')
    r['loosen_refused'] = refused(s, "update ul.link_type set change_control = 'free' where tenant_id = ul.t() and link_type_id = %s", (own,), 'cannot be loosened')
    # a free type keeps working as before
    loc = s.one("select link_type_id from ul.link_type where tenant_id = ul.t() and code = 'cc_location'")
    ll = s.one("select link_id from ul.links_at(%s) where link_type_id = %s limit 1", (date(2026, 6, 30), loc))
    tx = t(); s.q("update ul.link set tx_to = %s where tenant_id = ul.t() and link_id = %s", (tx, ll)); s.commit()
    r['free_type_direct_close_ok'] = True
    # numbers do not go on links
    cs0 = s.one("select ul.cs_open(1, 'ownership', 'price on a link', %s, %s)", (date(2026, 7, 1), ADMIN))
    s.commit()
    r['numeric_prop_refused'] = refused(s, "select ul.cs_add(%s, 'ownership', %s, %s, 0.65, %s)", (cs0, NSEA, UP, json.dumps({'method': 'full', 'voting': 0.65, 'price': 12345})), 'not figures')
    # the approved path works while live, with day-level dates
    cs = s.one("select ul.cs_open(1, 'ownership', 'Buy 5 more points of North_Sea_AS', %s, %s)", (date(2026, 7, 15), ADMIN))
    s.q("select ul.cs_move(%s, 'ownership', %s, %s, 0.65, %s)", (cs, NSEA, UP, json.dumps({'method': 'full', 'voting': 0.65})))
    fp = s.one("select ul.cs_fingerprint(%s)", (cs,)); s.commit()
    T3.lifecycle(s, e, cs, {'fingerprint': fp})
    sh = lambda d: float(s.one("select share from ul.ownership_at(%s) where entity_id = %s", (d, NSEA)))
    r['through_change_set'] = dict(jul_14=sh(date(2026, 7, 14)), jul_15=sh(date(2026, 7, 15)))
    s.commit()
    r['ok'] = (all(v['refused'] for k, v in r.items() if isinstance(v, dict) and 'refused' in v)
               and r['through_change_set'] == dict(jul_14=0.6, jul_15=0.65))
    return r


# ------------------------------------------------------------------------------------------- H. structure stamp
@section('structure_stamp')
def stamp():
    r = {}
    tx_a = REC['tx_a']
    now = s.one("select max(tx) from ul.commit_log where tenant_id = ul.t()")
    r['hash_at_tx_a_stable'] = s.one("select ul.structure_hash(1, %s)", (tx_a,)) == REC['hash_a']
    r['hash_now_differs'] = s.one("select ul.structure_hash(1, %s)", (now,)) != REC['hash_a']
    s.commit()
    # a snapshot row gets the stamp when it is written (seal history first: snapshots read sealed history only)
    pg = connect('postgres', autocommit=True); c = pg.cursor()
    c.execute("select * from ul.seal_mark()"); h, x = c.fetchone()
    # the sealer waits for every transaction in the cluster that was running at the mark, other databases' too: give
    # it up to a minute (4 s was too short when other tests ran beside this one; the snapshot then had as_of_tx 0)
    advanced = False
    for _ in range(300):
        c.execute("select ul.seal_advance(%s, %s)", (h, x))
        if c.fetchone()[0] != -1:
            advanced = True
            break
        time.sleep(0.2)
    pg.close()
    r['history_sealed'] = advanced
    tx = s.one("select ul.begin_commit(%s, 'config', '\\x02')", (ADMIN,))
    rule = s.one("""insert into ul.definition (tenant_id, definition_id, kind, code, version, status, owner, schema_version, body, tx_from, activated_tx)
                    values (ul.t(), gen_random_uuid(), 'rule', 'v3_test_rule', 1, 'draft', 'tenant', 1, '{}', %s, null) returning definition_id""", (tx,))
    rs = s.one("""insert into ul.definition (tenant_id, definition_id, kind, code, version, status, owner, schema_version, body, tx_from, activated_tx)
                  values (ul.t(), gen_random_uuid(), 'rule_set', 'v3_test_rules', 1, 'draft', 'tenant', 1, '{}', %s, null) returning definition_id""", (tx,))
    s.q("insert into ul.definition_ref (tenant_id, definition_id, path, ref_role, to_definition_id) values (ul.t(), %s, '$.pins[0]', 'pins', %s)", (rs, rule))
    # decision 75: a plan snapshot pins every rule and contract in force (the default's enterprise plan)
    s.q("""insert into ul.definition_ref (tenant_id, definition_id, path, ref_role, to_definition_id)
           select ul.t(), %s, '$.pins[' || row_number() over (order by kind, code) || ']', 'pins', definition_id from ul.definition
           where tenant_id = ul.t() and status = 'active' and tx_to is null and kind in ('rule', 'model_contract') and body ? 'compiled'""", (rs,))
    # decision 198: the tenant is live, so both are activated as items of a change set a second person approved
    cs = s.one("select ul.cs_open(1, 'catalogue', 'Activate the test rules', current_date, %s)", (ADMIN,))
    for kind, code in (('rule', 'v3_test_rule'), ('rule_set', 'v3_test_rules')):
        s.q("select ul.ci_stage(%s, 'definition', 'activate', %s, '{\"version\": 1}')", (cs, json.dumps({'kind': kind, 'code': code})))
    s.q("select ul.cs_submit(%s)", (cs,))
    s.q("select ul.cs_approve(%s, %s, ul.cs_fingerprint(%s))", (cs, APPR, cs))
    tx = s.one("select ul.cs_apply(%s, %s)", (cs, ADMIN))
    sealed = s.one("select sealed_tx from ul.tenant where tenant_id = ul.t()")
    snap = s.one("""insert into ul.snapshot (tenant_id, snapshot_id, application_id, model_id, scenario_id, purpose, period_from_id, period_to_id, scope,
                      as_of_tx, rule_set_id, rule_set_hash, engine_version, engine_hash, kernel_version, encoding_version, structure_basis,
                      requested_by, created_tx)
                    values (ul.t(), gen_random_uuid(), 1, 1, %s, 'plan_version', %s, %s, '{}', %s, %s, ul.rule_set_hash(%s), 'ulp', '\\x00', 'k1', 1, 'as_was', %s, %s)
                    returning snapshot_id""", (SC, P(1), P(6), min(sealed, tx_a), rs, rs, ADMIN, tx))
    s.commit()
    row = s.q("select structure_hash, as_of_tx from ul.snapshot where tenant_id = ul.t() and snapshot_id = %s", (snap,))[0]
    r['snapshot_stamped'] = row[0] is not None and row[0] == s.one("select ul.structure_hash(1, %s)", (row[1],))
    r['snapshot_stamp_ok'] = s.one("select ul.snapshot_stamp_ok(%s)", (snap,))
    s.commit()
    r['ok'] = all(r.values())
    return r


# ------------------------------------------------------------------------------------------- D. TB totals
def direct(sess, per):
    return {k[:-1]: k[-1] for k in sess.q("""
        select entity_id, account_id, flow_id, coalesce(counterparty_id, 0), coalesce(book_id, 0), unit_id::int, sum(amount)::numeric from ul.claim c
        where tenant_id = ul.t() and scenario_id = %s and period_id = %s and workspace_id is null
          and not exists (select 1 from ul.claim_retraction x where x.tenant_id = c.tenant_id and x.scenario_class = c.scenario_class
                          and x.fiscal_year = c.fiscal_year and x.claim_id = c.claim_id)
        group by 1, 2, 3, 4, 5, 6 having sum(amount) <> 0""", (SC, per))}


def via_tb(sess, per):
    return {k[:-1]: k[-1] for k in sess.q("select * from ul.tb_read(%s, %s)", (SC, per))}


@section('tb_totals')
def tb_totals():
    r = {}
    r['rebuilt_rows'] = s.one("select ul.tb_rebuild()"); s.commit()
    r['all_periods_exact'] = all(direct(s, P(i)) == via_tb(s, P(i)) for i in range(1, 7)); s.commit()
    # the totals follow the claim sensitivity rule: an uncleared reader sees fewer rows, a cleared one sees all, both exact
    hi = Session(s.tenant, clearance='restricted')
    r['sensitivity'] = dict(cleared_exact=all(direct(hi, P(i)) == via_tb(hi, P(i)) for i in range(1, 7)),
                            rows_default=sum(len(via_tb(s, P(i))) for i in range(1, 7)), rows_cleared=sum(len(via_tb(hi, P(i))) for i in range(1, 7)))
    hi.commit(); s.commit()
    r['sensitivity']['ok'] = r['sensitivity']['cleared_exact'] and r['sensitivity']['rows_cleared'] > r['sensitivity']['rows_default']
    cols = [c for (c,) in s.q("""select column_name from information_schema.columns where table_schema = 'ul' and table_name = 'claim'
                                 and column_name not in ('claim_id', 'tx', 'amount') and is_generated = 'NEVER' order by ordinal_position""")]
    tmpl = [i for (i,) in s.q("select claim_id from ul.claim where tenant_id = ul.t() and scenario_id = %s and period_id = %s and workspace_id is null and kind = 'fact' limit 40", (SC, P(6)))]
    s.commit()
    W, COMMITS, stop, errs, reads = 8, 100, threading.Event(), [], []
    ins = f"insert into ul.claim ({', '.join(cols)}, tx, amount) select {', '.join(cols)}, %s, (claim_id %% 997) + 1 from ul.claim where tenant_id = ul.t() and claim_id = any (%s)"

    def writer(i):
        ws = Session(s.tenant)
        try:
            for _ in range(COMMITS):
                tx = ws.one("select ul.begin_commit(%s, 'load', '\\x03')", (ADMIN,))
                ws.q(ins, (tx, tmpl)); ws.commit()
        except Exception as x:
            errs.append(str(x).split('\n')[0])

    def merger():
        ms = Session(s.tenant)
        while not stop.is_set():
            ms.q("select ul.tb_merge()"); ms.commit()
            time.sleep(0.5)

    def reader():
        import psycopg
        rs = Session(s.tenant)
        rs.conn.isolation_level = psycopg.IsolationLevel.REPEATABLE_READ
        while not stop.is_set():
            a, b = direct(rs, P(6)), via_tb(rs, P(6))
            rs.commit()
            reads.append(a == b)
            time.sleep(0.2)
    th = [threading.Thread(target=writer, args=(i,)) for i in range(W)]
    bg = [threading.Thread(target=merger), threading.Thread(target=reader)]
    t0 = time.time()
    for x in bg + th:
        x.start()
    for x in th:
        x.join()
    stop.set()
    for x in bg:
        x.join()
    r['concurrent'] = dict(writers=W, commits_each=COMMITS, rows=W * COMMITS * len(tmpl), seconds=round(time.time() - t0, 1),
                           writer_errors=errs, reads_during_load=len(reads), reads_exact=sum(reads))
    r['exact_after_load_before_merge'] = direct(s, P(6)) == via_tb(s, P(6)); s.commit()
    s.q("select ul.tb_merge()"); s.commit()
    tot = {k[:-1]: k[-1] for k in s.q("""select entity_id, account_id, flow_id, counterparty_id, book_id, unit_id::int, amount::numeric from ul.tb_total
                                          where tenant_id = ul.t() and scenario_id = %s and period_id = %s and amount <> 0""", (SC, P(6)))}
    r['merged_totals_alone_exact'] = tot == direct(s, P(6)); s.commit()
    # retractions come off the totals too
    ids = s.q("select scenario_class, fiscal_year, claim_id from ul.claim where tenant_id = ul.t() and scenario_id = %s and period_id = %s and workspace_id is null limit 10", (SC, P(6)))
    tx = s.one("select ul.begin_commit(%s, 'input', '\\x04')", (ADMIN,))
    for c_, fy, cid in ids:
        s.q("insert into ul.claim_retraction (tenant_id, scenario_class, fiscal_year, claim_id, tx, reason) values (ul.t(), %s, %s, %s, %s, 'test')", (c_, fy, cid, tx))
    s.commit()
    r['exact_after_retractions'] = direct(s, P(6)) == via_tb(s, P(6)); s.commit()
    # entity scope applies to the totals as it does to claims
    sc_ = Session(s.tenant); sc_.set_reader(sc_.clearance, '{%d}' % USON); sc_.commit()
    ents = {k[0] for k in via_tb(sc_, P(6))}
    r['entity_scope_applies'] = ents == {USON}
    t1 = time.time(); [direct(s, P(6)) for _ in range(5)]; td = (time.time() - t1) / 5
    t1 = time.time(); [via_tb(s, P(6)) for _ in range(5)]; tt = (time.time() - t1) / 5
    s.commit()
    r['read_ms'] = dict(from_claims=round(td * 1000, 1), from_totals=round(tt * 1000, 1),
                        claims_in_period=s.one("select count(*) from ul.claim where tenant_id = ul.t() and scenario_id = %s and period_id = %s", (SC, P(6))))
    s.commit()
    c = r['concurrent']
    r['ok'] = (r['all_periods_exact'] and r['sensitivity']['ok'] and not c['writer_errors'] and c['reads_during_load'] > 0 and c['reads_exact'] == c['reads_during_load']
               and r['exact_after_load_before_merge'] and r['merged_totals_alone_exact'] and r['exact_after_retractions'] and r['entity_scope_applies'])
    return r


# ------------------------------------------------------------------------------------------- I. engine-only origins
@section('engine_origin')
def engine_origin():
    r = {}
    try:
        post([('US_Onshore', 'Cash', 100, P(6), {}), ('US_Onshore', 'Payables', -100, P(6), {})], origin='O_ELIM')
        r['posting_elimination_refused'] = dict(refused=False)
    except Exception as x:
        s.rollback(); r['posting_elimination_refused'] = dict(refused='written only by the engine' in str(x), message=str(x).split('\n')[0])
    r['declaration_cannot_be_removed'] = refused(s, "delete from ul.engine_origin where tenant_id = ul.t()", None, 'append')
    r['ok'] = r['posting_elimination_refused']['refused'] and r['declaration_cannot_be_removed']['refused']
    return r


# ------------------------------------------------------------------------------------------- AI: actuals grain and plan
@section('actuals_grain')
def actuals_grain():
    r = {}
    ccs = sorted({k for k, a, x, u, v in s.q("select * from ul.claim_by_slot(%s, %s, 'd1')", (SC, P(6))) if k is not None})
    s.commit()
    FC = e.scenario['Forecast']
    planned = ccs[::2]
    g = Gen(s, e)
    for cc in planned:
        ent = s.one("select to_member_id from ul.links_at(%s) l join ul.link_type t on t.tenant_id = ul.t() and t.link_type_id = l.link_type_id where t.code = 'cc_entity' and l.from_member_id = %s", (date(2026, 6, 30), cc))
        g.post(e.code[ent], 'Other_Opex', 1_000_00, P(6), dims={'d1': cc}, scen='Forecast')
        g.post(e.code[ent], 'Payables', -1_000_00, P(6), scen='Forecast')
    g.flush(); s.commit()
    def grain(target):
        rows = s.q("select * from ul.actuals_grain(1, 'cc_rollup', 'd1', %s, %s, %s)", (SC, target, P(6))); s.commit()
        return rows, [dict(level=l, nodes_with_actuals=n, material=m, actual_share=float(sh), nodes_with_plan=np, suggested=sg)
                      for l, n, m, sh, np, gap, sg in rows]
    pr, r['against_plan'] = grain(PLAN)
    fr, r['against_forecast'] = grain(FC)
    planned_set = {k for k, a, x, u, v in s.q("select * from ul.claim_by_slot(%s, %s, 'd1')", (PLAN, P(6))) if k is not None}; s.commit()
    r['plan_gap'], r['plan_gap_expected'] = pr[0][5], len(set(ccs) - planned_set)
    r['forecast_gap'], r['forecast_gap_expected'] = fr[0][5], len(ccs) - len(planned)
    r['ok'] = (r['plan_gap'] == r['plan_gap_expected'] and r['forecast_gap'] == r['forecast_gap_expected']
               and sum(1 for x in pr if x[6]) == 1)
    return r


for fn in (records, dividends, ic_points, operator_diff, as_was, change_control, stamp, tb_totals, engine_origin, actuals_grain):
    fn()
R['core_unchanged'] = r3['core_unchanged'] and catalog_fingerprint() == FP0
R['pass'] = all(v.get('ok') for k, v in R.items() if isinstance(v, dict) and k != 'setup') and R['setup']['acquisition_cfa_ok'] and R['core_unchanged']
json.dump(R, open('results/t07_v3.json', 'w'), indent=1, default=str)
print(json.dumps({k: (v.get('ok') if isinstance(v, dict) else v) for k, v in R.items()}))
sys.exit(0 if R['pass'] else 1)
