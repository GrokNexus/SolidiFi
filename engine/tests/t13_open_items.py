"""The open items of platform-v3.md section 17 and section 12 (decisions 40 onward), each checked against figures
worked out here from the claims and rates, not by the engine:
  merger      a legal entity merges into another on 1 April (decision 40): intercompany between them is extinguished
              into the merger reserve, the merged entity's amounts move into the survivor's currency at the frozen
              cross rate, its NCI holders take shares in the survivor, history as was and as is
  (later sections of this file add the remaining items; see the run list at the bottom)
"""
import sys, json, copy, time
from datetime import date
sys.path.insert(0, __import__('os').environ.get('UL_ROOT', '.'))
from tests.common import *
from tests.companies import COMPANIES
from tests import companies as C
from tests.t03_scenarios import who, mid, refused, build_company, lifecycle, write_record
from collections import defaultdict
from fractions import Fraction as F

R = {}
DBG = {}


def code_of(e, c, dim='Entity'):
    return mid(e, dim, c)


def leaf(con, n):
    """An entity's own consolidated lines, summed over flows: {(account, counterparty member): amount}."""
    out = defaultdict(int)
    for (x, a, f, k), v in con['tr'].items():
        if x == n:
            out[(a, k)] += v
    return {k: v for k, v in out.items() if v}


def unit_id(e, c):
    return [u for u, x in e.unit_code.items() if x == c][0]


def link_of(s, typ, frm):
    return s.one("""select l.link_id from ul.link l join ul.link_type t on t.tenant_id = l.tenant_id and t.link_type_id = l.link_type_id
                    where l.tenant_id = ul.t() and t.code = %s and l.from_member_id = %s and l.tx_to is null and l.change_set_id is null""", (typ, frm))


# ------------------------------------------------------------------------------------------------ 1. merger
def merger():
    """Consumer internet: Platforms_India (INR, held 90% by Platforms_Singapore) merges into Platforms_Singapore (SGD, held
    100% by Platforms_Inc) on 1 April 2026. India's 10% holders take 3% of Singapore. From April India is a branch of
    Singapore: it books in SGD, sits under Singapore in the entity tree, and is held 100% by it."""
    out = copy.deepcopy(C.META)
    out['dividends'] = [('Platforms_India', 1, 'Platforms_Singapore', 30_000_000_00)]     # paid in February, before the merger
    D = date(2026, 4, 1)
    plants = list(C.META_PLANTS) + [dict(kind='ic_mismatch', buyer='Platforms_Singapore', seller='Platforms_India', amount=1_234_56, period=1)]
    c = COMPANIES['meta_like']
    pre = lambda g, e: g.cur_from.update({'Platforms_India': (D, 'SGD')})
    s, e, g, same, L = build('merger', out, extension=c['ext'], ext_master=c['master'](), hook=c['hook'], plants=plants, pre=pre)
    sc = e.scenario['Actual']
    P = lambda n: e.pid[f'FY2026 P{n:02d}']
    top = node(e, 'TOTAL')
    IN, SG, INC = node(e, 'Platforms_India'), node(e, 'Platforms_Singapore'), node(e, 'Platforms_Inc')
    inr, sgd = unit_id(e, 'INR'), unit_id(e, 'SGD')
    r = {'core_unchanged': same}
    admin, appr = who(s, 'Admin'), who(s, 'Approver')
    x = e.rate(inr, P(3), 'closing') / e.rate(sgd, P(3), 'closing')          # INR -> SGD at 31 March, through USD
    na = sum(v for en, a, f, cp, u, pid, v in e.local_tb(sc, P(3)) if en == IN and u == inr and e.acls[a]['cls'] in ('asset', 'liability'))
    basis = {'survivor_id': SG, 'from_unit_id': inr, 'to_unit_id': sgd, 'cross_rate': f'{x.numerator}/{x.denominator}', 'net_assets_local': int(na)}
    # an event with no lineage link in force is refused: the structure change comes first, through a change set
    r['event_before_change_set'] = refused(s, "select ul.entity_event_create('merger', 1, %s, %s, %s, %s, %s)",
                                           (IN, D, json.dumps(basis), admin, appr), 'needs the lineage link')
    as_was = {p: e.consolidate(sc, P(p), top) for p in (3,)}
    sg_was, in_was = e.consolidate(sc, P(3), SG), e.consolidate(sc, P(3), IN)
    from ulp.pack import Loader
    Lm = Loader(s, actor=admin); Lm.app = 1
    Lm.apply({'members': {'Entity': [{'code': 'Singapore_Direct', 'attrs': {'currency': 'SGD'}}]},
              'links': [{'type': 'entity_segment', 'from': 'Singapore_Direct', 'to': 'Family_of_Apps'}]}, 'direct child'); s.commit()
    SGD_ = s.one("""select m.member_id from ul.member m join ul.dim d on d.tenant_id = m.tenant_id and d.dim_id = m.dim_id
                    where m.tenant_id = ul.t() and d.code = 'Entity' and m.code = 'Singapore_Direct'""")
    cs = s.one("select ul.cs_open(1, 'merger', 'Merge Platforms_India into Platforms_Singapore', %s, %s)", (D, admin))
    s.q("select ul.cs_end(%s, %s)", (cs, link_of(s, 'ownership', IN)))
    s.q("select ul.cs_end(%s, %s)", (cs, link_of(s, 'ownership', SG)))
    s.q("select ul.cs_add(%s, 'ownership', %s, %s, 0.97, %s)", (cs, SG, INC, json.dumps({'method': 'full', 'voting': 0.97})))
    s.q("select ul.cs_add(%s, 'entity_lineage', %s, %s, 1, %s)", (cs, IN, SG, json.dumps({'kind': 'merge'})))
    s.q("select ul.cs_move(%s, 'entity_rollup', %s, %s)", (cs, IN, SG))
    # decision 180 (Pentatope's "Option 1", 2026-12-30): Singapore has facts and gets its first child, so the merger
    # adds a direct child that takes Singapore's own books from that day; Singapore becomes the total of both
    s.q("select ul.cs_add(%s, 'entity_rollup', %s, %s)", (cs, SGD_, SG))
    s.q("select ul.cs_add(%s, 'ownership', %s, %s, 1, %s)", (cs, SGD_, SG, json.dumps({'method': 'full', 'voting': 1})))
    s.q("select ul.cs_add(%s, 'entity_lineage', %s, %s, 1, %s)", (cs, SG, SGD_, json.dumps({'kind': 'direct'})))
    s.commit()
    r['first_child_named_in_the_preview'] = [list(x) for x in s.q("select member, direct from ul.cs_first_children(%s)", (cs,))] == [['Platforms_Singapore', 'Singapore_Direct']]
    s.commit()
    prev = e.preview(cs, sc, P(3), top, [])          # March: the merger moves nothing before it takes effect
    s.commit()
    r['preview_march_moves_nothing'] = not prev['balances']
    lifecycle(s, e, cs, prev)
    # an agent cannot prepare the event; the preparer cannot approve it
    s.q("insert into ul.principal (tenant_id, principal_id, kind, display_name) values (ul.t(), gen_random_uuid(), 'agent', 'Assistant')"); s.commit()
    r['agent_refused'] = refused(s, "select ul.entity_event_create('merger', 1, %s, %s, %s, %s, %s)",
                                 (IN, D, json.dumps(basis), who(s, 'Assistant'), appr), 'agent')
    r['self_approval_refused'] = refused(s, "select ul.entity_event_create('merger', 1, %s, %s, %s, %s, %s)",
                                         (IN, D, json.dumps(basis), admin, admin), 'cannot approve')
    ev = s.one("select ul.entity_event_create('merger', 1, %s, %s, %s, %s, %s)", (IN, D, json.dumps(basis), admin, appr)); s.commit()
    r['event_edit_refused'] = refused(s, "update ul.entity_event set effective = effective + 1 where tenant_id = ul.t() and event_id = %s", (ev,), 'append-only')
    r['breaks_clean'] = [list(b) for b in s.q("select check_name, broken from ul.entity_event_breaks(%s)", (ev,))]
    e = Engine(s)
    # ---- history as was: March read with the March structure is what it was before the merger, line for line
    now3 = e.consolidate(sc, P(3), top)
    r['as_was_march_unchanged'] = now3['tb'] == as_was[3]['tb'] and now3['lines'] == as_was[3]['lines']
    # ---- history as is: March read with the June structure; the group is the same, Singapore's node now holds India
    is3 = e.consolidate(sc, P(3), top, date=date(2026, 6, 30))
    sg_is = e.consolidate(sc, P(3), SG, date=date(2026, 6, 30))
    r['as_is_march'] = dict(group_tb_same=is3['tb'] == as_was[3]['tb'],
                            singapore_node_holds_india=leaf(sg_is, IN) == leaf(in_was, IN) and bool(leaf(in_was, IN)),
                            singapore_own_lines_same=leaf(sg_is, SG) == leaf(sg_was, SG),
                            singapore_ic_with_india_eliminated_at_singapore=any(el[0].startswith('ic') and el[4] == SG for el in sg_is['elims'])
                            and not any(el[0].startswith('ic') and el[4] == SG for el in sg_was['elims']))
    # ---- June, after the merger
    con = e.consolidate(sc, P(6), top); cf = e.cash_flow(con)
    rc6 = e.rate(sgd, P(6), 'closing')
    DBG.update(e=e, con=con, sg_was=sg_was, sg_is=sg_is, s=s, SG=SG, IN=IN, x=x)
    loc = defaultdict(F)
    ic_exact, nci_exact = F(0), F(0)
    roles = {a: e.acls[a]['role'] for a in e.acls}
    cpe = e.structure(date(2026, 6, 30))['cp_entity']
    for en, a, f, cp, u, pid, v in e.local_tb(sc, P(6)):
        if en not in (IN, SG) or e.acls[a]['rate'] != 'closing':
            continue
        amt = F(v) * x if (en == IN and u == inr) else F(v)          # INR amounts in SGD at the frozen cross rate
        loc[(en, a, cp)] += amt
        tr_ = amt * rc6
        nci_exact += -F(3, 100) * tr_
        if roles[a] in ('ic_receivable', 'ic_payable') and cp is not None:
            qe = cpe.get(cp)
            if (en, qe) in ((IN, SG), (SG, IN)):
                ic_exact += tr_
    want_in = {(a, cp): rnd(v * rc6) for (en, a, cp), v in loc.items() if en == IN and rnd(v * rc6)}
    got_in = {k: v for k, v in leaf(con, IN).items() if e.acls[k[0]]['rate'] == 'closing'}
    mr, icd, nci = e.by_role['merger_reserve'][0], e.by_role['ic_diff_bs'][0], e.by_role['nci_equity'][0]
    pair_elims = [el for el in con['elims'] if el[0] == 'ic_bs' and el[2] in (IN, SG)]
    r['june'] = dict(invariants=verify(e, con, cf),
                     india_in_sgd_at_cross_rate=want_in == got_in, india_lines=len(want_in),
                     merger_reserve_exact=con['exact'].get(mr, F(0)) == ic_exact, merger_reserve=con['tb'].get(mr, 0),
                     merger_reserve_expected=rnd(ic_exact), merger_reserve_nonzero=ic_exact != 0,
                     no_ic_diff_between_merged=all(a != icd for el in pair_elims for (n_, a, f, v) in el[3]),
                     nci_equity_exact=con['exact'].get(nci, F(0)) == nci_exact, nci_equity=con['tb'].get(nci, 0), nci_expected=rnd(nci_exact),
                     cross_rate=f'{float(x):.6f}', fcc=con['fcc'] != {}, merged=con['merged'])
    # ---- a late correction to India before April breaks the event's basis
    g.jrn('Platforms_India', P(2), 'Other_Opex', 'Payables', 55_000_00); g.flush(); s.commit()
    r['late_correction_breaks_basis'] = [list(b) for b in s.q("select check_name, broken from ul.entity_event_breaks(%s)", (ev,))]
    # ---- the currency rule before close: India books in INR after the merger; the close check stops the read
    g.cur_from.pop('Platforms_India')
    g.post('Platforms_India', 'Other_Opex', 1_000_00, P(5)); g.post('Platforms_India', 'Payables', -1_000_00, P(5)); g.flush(); s.commit()
    finding = [list(f) for f in e.currency_findings(P(6))]
    try:
        e.consolidate(sc, P(6), top)
        stopped = False
    except ValueError as ex:
        stopped = 'currency rule' in str(ex)
    r['currency_rule'] = dict(findings=[[e.code[f[0]], f[1]] for f in finding], read_refused=stopped)
    j = r['june']
    r['ok'] = (same and r['preview_march_moves_nothing'] and r['first_child_named_in_the_preview'] and r['event_before_change_set']['refused'] and r['agent_refused']['refused'] and r['self_approval_refused']['refused']
               and r['event_edit_refused']['refused'] and not any(b[1] for b in r['breaks_clean']) and r['as_was_march_unchanged']
               and all(r['as_is_march'].values()) and all(j['invariants'].values()) and j['india_in_sgd_at_cross_rate']
               and j['merger_reserve_exact'] and j['merger_reserve_nonzero'] and j['no_ic_diff_between_merged'] and j['nci_equity_exact']
               and dict((b[0], b[1]) for b in r['late_correction_breaks_basis'])['basis']
               and r['currency_rule']['read_refused'] and any(f[1] == 'unit_not_functional' for f in r['currency_rule']['findings']))
    s.close()
    return r


# ------------------------------------------------------------------------------------------------ 2. records on all four
FOREIGN = {'oil_gas': 'CAD', 'meta_like': 'EUR', 'apple_like': 'EUR', 'anthropic_like': 'GBP'}


def record_kinds(name):
    """Every consolidation record kind on one company, with four entities added in its second currency, held by its top
    parent: an acquisition of 80% on 1 April (fair-value uplift, deferred tax, proportionate NCI) and an impairment of a
    quarter of its goodwill on 1 June; a 30% associate stepped up to 80% on 1 May; a 10% sale of a 100% subsidiary on
    1 May that keeps control (equity transaction); a 70% sale of a 100% subsidiary on 1 June that loses control and keeps
    30% (loss of control). Each is checked against the IFRS formula worked out here from the claims and rates."""
    c = COMPANIES[name]
    out = copy.deepcopy(c['outline'])
    top, cur, seg = out['entities'][0][0], FOREIGN[name], out['entities'][0][5]
    T, A, M, S = (f'{name}_{k}' for k in ('Target', 'Assoc', 'Minor', 'Sale'))
    out['entities'] += [(T, cur, top, 0.8, 'full', seg), (A, cur, top, 0.3, 'equity', seg), (M, cur, top, 1, 'full', seg), (S, cur, top, 1, 'full', seg)]
    out['pending'] = list(out.get('pending', [])) + [T]
    out['since'] = dict(out.get('since', {}), **{T: date(2026, 4, 1)})
    info = {}

    def hook(g, e):
        c['hook'](g, e); g.flush(); g.s.commit()
        sc = e.scenario['Actual']
        P = lambda n: e.pid[f'FY2026 P{n:02d}']
        uc = unit_id(e, cur)
        na = lambda ent, p: sum(v for en, a, f, cp, u, pid, v in e.local_tb(sc, P(p)) if e.code[en] == ent and e.acls[a]['rate'] == 'closing')
        cost = lambda ent: sum(v for en, a, f, cp, u, pid, v in e.local_tb(sc, P(1)) if e.code[en] == top and e.acls[a]['role'] == 'investment' and cp and e.code[cp] == 'IC_' + ent)
        to_usd = lambda v, p, typ='closing': F(v) * e.rate(uc, P(p), typ)
        info['px_t'] = int(to_usd(na(T, 3), 3) * F(8, 10) * F(13, 10)) // 100 * 100
        g.jrn(top, P(4), ('Investment', {'cp': 'IC_' + T}), 'Cash', info['px_t'])
        info['px_a'] = int(to_usd(na(A, 4), 4) * F(5, 10) * F(12, 10)) // 100 * 100
        g.jrn(top, P(5), ('Investment', {'cp': 'IC_' + A}), 'Cash', info['px_a'])
        info['cost_m'] = cost(M)
        info['proceeds_m'] = int(to_usd(na(M, 4), 4) * F(1, 10) * F(11, 10)) // 100 * 100
        info['sold_m'] = info['cost_m'] // 10
        g.post(top, 'Cash', info['proceeds_m'], P(5))
        g.post(top, 'Disposal_Proceeds', -info['proceeds_m'], P(5), cp='IC_' + M)
        g.post(top, 'Gain_on_Disposal', info['sold_m'], P(5), cp='IC_' + M)
        g.post(top, 'Investment_Sold', -info['sold_m'], P(5), cp='IC_' + M)
        info['cost_s'] = cost(S)
        info['proceeds_s'] = int(to_usd(na(S, 5), 5) * F(7, 10) * F(115, 100)) // 100 * 100
        info['sold_s'] = info['cost_s'] * 7 // 10
        g.post(top, 'Cash', info['proceeds_s'], P(6))
        g.post(top, 'Disposal_Proceeds', -info['proceeds_s'], P(6))
        g.post(top, 'Gain_on_Disposal', info['sold_s'], P(6))
        g.post(top, 'Investment', -info['sold_s'], P(6), cp='IC_' + S)
    s, e, g, same, L = build(f'records-{name}', out, extension=c['ext'], ext_master=c['master'](), hook=hook, plants=c['plants'], base_rates=c.get('rates'))
    sc = e.scenario['Actual']
    P = lambda n: e.pid[f'FY2026 P{n:02d}']
    root, inv = node(e, 'TOTAL'), node(e, top)
    t_, a_, m_, s_ = node(e, T), node(e, A), node(e, M), node(e, S)
    uc = unit_id(e, cur)
    rate = lambda p, typ='closing': e.rate(uc, P(p), typ)
    usd_avg = lambda p: e.rate(e.entity_currency().get(inv, e.rep_unit), P(p), 'average')
    admin = who(s, 'Admin')

    def change(kind, title, eff, ops):
        cs = s.one("select ul.cs_open(1, %s, %s, %s, %s)", (kind, title, eff, admin))
        for op in ops:
            if op[0] == 'end':
                s.q("select ul.cs_end(%s, %s)", (cs, link_of(s, 'ownership', op[1])))
            elif op[0] == 'own':
                s.q("select ul.cs_add(%s, 'ownership', %s, %s, %s::numeric, %s)", (cs, op[1], inv, str(op[2]), json.dumps({'method': op[3], 'voting': op[2]})))
            else:
                s.q("select ul.cs_add(%s, 'entity_rollup', %s, %s)", (cs, op[1], op[2]))
        s.commit()
        lifecycle(s, e, cs, e.preview(cs, sc, P(6), root, []))
        return Engine(s)

    seg_node = node(e, 'S_' + seg)
    loc_na = lambda ent, p: sum(F(v) for en, a, f, cp, u, pid, v in e.local_tb(sc, P(p)) if en == ent and e.acls[a]['rate'] == 'closing')
    r = {'core_unchanged': same, 'currency': cur}
    # ---- acquisition, 1 April
    e = change('acquisition', 'Acquire ' + T, date(2026, 4, 1), [('own', t_, 0.8, 'full'), ('roll', t_, seg_node)])
    uplift, tax_bp = 2_000_000_00, 2500
    rid, b, l = write_record(s, e, 'acquisition', sc, t_, inv, date(2026, 4, 1), uplift=uplift, tax_bp=tax_bp, uplift_life_months=24)
    na_t = loc_na(t_, 3)
    DT = rnd(F(uplift * tax_bp, 10000))
    fvna = na_t + uplift - DT
    CONS = rnd(info['px_t'] * usd_avg(4) / rate(3))
    NCI0 = rnd(fvna * F(2, 10))
    GW = CONS + NCI0 - fvna
    r['acquisition'] = dict(goodwill_local=b['goodwill_local'], goodwill_expected=int(GW), ok=b['goodwill_local'] == GW and b['nci_at_acquisition_local'] == NCI0)
    # ---- step acquisition of the associate, 1 May (30% -> 80%)
    e = change('acquisition', 'Step up ' + A, date(2026, 5, 1), [('end', a_), ('own', a_, 0.8, 'full')])
    na_a = loc_na(a_, 4)
    prev_fv = int(rnd(na_a * F(3, 10) * F(11, 10)))
    rid, b, l = write_record(s, e, 'step_acquisition', sc, a_, inv, date(2026, 5, 1), prev_fv=prev_fv)
    CONS_a = rnd(info['px_a'] * usd_avg(5) / rate(4))
    NCI_a = rnd(na_a * F(2, 10))
    GW_a = CONS_a + prev_fv + NCI_a - na_a
    r['step_acquisition'] = dict(goodwill_local=b['goodwill_local'], goodwill_expected=int(GW_a), ok=b['goodwill_local'] == GW_a)
    # ---- equity transaction: 10% of the minor subsidiary sold, control kept, 1 May
    e = change('ownership', 'Sell 10% of ' + M, date(2026, 5, 1), [('end', m_), ('own', m_, 0.9, 'full')])
    write_record(s, e, 'equity_transaction', sc, m_, inv, date(2026, 5, 1))
    # ---- impairment of a quarter of the acquisition's goodwill, 1 June
    IMP = int(GW) // 4
    e = Engine(s)
    write_record(s, e, 'impairment', sc, t_, inv, date(2026, 6, 1), impairment=IMP)
    # ---- loss of control: 70% of the sale subsidiary sold, 30% kept, 1 June
    e = change('disposal', 'Sell 70% of ' + S, date(2026, 6, 1), [('end', s_), ('own', s_, 0.3, 'equity')])
    na_s = loc_na(s_, 5)
    fv_ret = int(rnd(na_s * F(3, 10) * F(112, 100)))
    write_record(s, e, 'loss_of_control', sc, s_, inv, date(2026, 6, 1), retained_fv=fv_ret)
    e = Engine(s)
    con = e.consolidate(sc, P(6), root); cf = e.cash_flow(con)
    X = con['exact']
    acc = lambda role: e.by_role[role][0]
    # goodwill at June: both acquisitions less the impairment, at the closing rate; the impairment at June's average rate
    r['goodwill'] = dict(exact=X.get(acc('goodwill'), F(0)) == (GW - IMP + GW_a) * rate(6), line=con['tb'].get(acc('goodwill')),
                         expected=rnd((GW - IMP + GW_a) * rate(6)))
    r['impairment'] = dict(exact=X.get(acc('goodwill_impairment'), F(0)) == IMP * rate(6, 'average'), line=con['tb'].get(acc('goodwill_impairment')))
    r['uplift'] = dict(exact=X.get(acc('fv_uplift'), F(0)) == uplift * rate(6))
    # step acquisition: the interest held before at fair value against its carrying amount (30% of net assets at April's rate)
    r['step_gain'] = dict(prevheld_fv_exact=X.get(acc('prevheld_fv'), F(0)) == -prev_fv * rate(4),
                          prevheld_carrying_exact=X.get(acc('prevheld_carrying'), F(0)) == F(3, 10) * na_a * rate(4),
                          gain=-(con['tb'].get(acc('prevheld_fv'), 0) + con['tb'].get(acc('prevheld_carrying'), 0)))
    # equity transaction: nothing reaches P&L; the NCI takes 10% of the subsidiary's net assets at June's rate
    nci_m = sum((v for (kind, own_, en, n_, ls) in con['elims_exact'] if kind == 'nci' and en == m_ for (a, f, v) in ls if a == acc('nci_equity')), F(0))
    r['equity_transaction'] = dict(sale_not_in_pl=con['tb'].get(acc('disposal_proceeds'), 0) == -info['proceeds_s'] and not con['tb'].get(acc('investment_sold')),
                                   nci_exact=nci_m == -F(1, 10) * loc_na(m_, 6) * rate(6))
    # loss of control: IFRS 10 B98 from the subsidiary translated alone at May (the month before)
    rows = [x for x in e.local_tb(sc, P(5)) if x[0] == s_]
    tr, _ = e.translate(rows, P(5))
    na_rep = sum(v for (x, a, f, cp), v in tr.items() if e.acls[a]['cls'] in ('asset', 'liability'))
    cta = sum(v for (x, a, f, cp), v in tr.items() if a == acc('cta'))
    expected = info['proceeds_s'] + rnd(fv_ret * rate(5)) - na_rep - cta
    roles = ('disposal_gain', 'disposal_net_assets', 'cta_recycled', 'nci_derecognised', 'retained_fv_gain', 'disposal_proceeds')
    gain = -sum(con['tb'].get(a, 0) for ro in roles for a in e.by_role.get(ro, ()))
    pick = sum((v for (kind, own_, en, n_, ls) in con['elims_exact'] if kind == 'associate' and en == s_ for (a, f, v) in ls if a == acc('equity_pickup')), F(0))
    june_pl = sum(F(v) for en, a, f, cp, u, pid, v in e.local_tb(sc, P(6)) if en == s_ and pid == P(6) and e.acls[a]['cls'] in ('revenue', 'expense'))
    r['loss_of_control'] = dict(gain_engine=gain, gain_ifrs10=int(expected), diff=gain - expected, disposed=con['disposed'],
                                within_rounding=abs(gain - expected) <= 3, pickup_exact=pick == F(3, 10) * june_pl * rate(6, 'average'))
    r['invariants'] = verify(e, con, cf)
    r['ok'] = (same and all(r[k]['ok'] for k in ('acquisition', 'step_acquisition')) and r['goodwill']['exact'] and r['impairment']['exact']
               and r['uplift']['exact'] and r['step_gain']['prevheld_fv_exact'] and r['step_gain']['prevheld_carrying_exact']
               and all(r['equity_transaction'].values()) and r['loss_of_control']['within_rounding'] and r['loss_of_control']['pickup_exact']
               and all(r['invariants'].values()))
    s.close()
    return r


def records_all():
    out = {n: record_kinds(n) for n in COMPANIES}
    out['ok'] = all(v['ok'] for v in out.values())
    return out


# ------------------------------------------------------------------------------------------------ 3. proportionate
def proportionate():
    """Oil and gas: a joint operation (Johan_JO, NOK) held 40% by Upstream_Holdings, trading with US_Onshore and paying a
    dividend in March, read line by line at its share (proportional). The same claims and the same Group are then read
    by the one operator with the ownership link's method set to equity and to full, so the three differ only in method.
    Checked: the joint operation's own lines are 40% of its translated balances, line by line; profit is exactly the same
    under proportional and equity; the intercompany revenue left in the group is exactly the 60% that is with the other
    partners; no NCI arises from a joint operation."""
    from ulp.consolidation import Group, evaluate
    out = copy.deepcopy(C.OIL)
    out['entities'].append(('Johan_JO', 'NOK', 'Upstream_Holdings', 0.4, 'proportional', 'International'))
    out['ic'] = list(out['ic']) + [('US_Onshore', 'Johan_JO')]
    out['dividends'] = list(out['dividends']) + [('Johan_JO', 2, 'Upstream_Holdings', 5_000_000_00)]
    c = COMPANIES['oil_gas']
    s, e, g, same, L = build('jo', out, extension=c['ext'], ext_master=c['master'](), hook=c['hook'], plants=c['plants'], base_rates=c.get('rates'))
    sc, p6 = e.scenario['Actual'], e.pid['FY2026 P06']
    top = node(e, 'TOTAL')
    con = e.consolidate(sc, p6, top); cf = e.cash_flow(con)
    jo, us = node(e, 'Johan_JO'), node(e, 'US_Onshore')
    res = {'core_unchanged': same, 'invariants': verify(e, con, cf), 'proportional': con['proportional'], 'net_income': {}}
    G, cells, ctx = e.group(sc, p6)
    pl = lambda X: sum((v for (n, a, f, k), v in X.items() if top in G.ancestors(n) and e.acls[a]['cls'] in ('revenue', 'expense')), F(0))
    variants = {}
    for meth in ('proportional', 'equity', 'full'):
        own = {k: ((v[0], v[1], {'equity': 'assoc'}.get(meth, meth)) if k[0] == jo else v) for k, v in G.own.items()}
        Gm = Group(G.T, own, G.parent, G.acct, G.out, rc=G._rc, ra=G._ra, rh0=G._rh0, acq=G.acq, gw_method=G.gw_method, life=G.life,
                   held=G.held, y0=G.y0, close_pl=G.close_pl, close_to=G.close_to, ystart=G.ystart,
                   margin={k: list(v) for k, v in G._margin.items()}, merged=G.merged)
        X, kinds = evaluate(Gm, cells, ctx['P'], lambda t: e.flow[t], e._flow_rate(Gm))
        variants[meth] = (X, kinds)
        res['net_income'][meth] = -rnd(pl(X))
    nok = unit_id(e, 'NOK')
    prior = e.pprev[e.pid['FY2026 P01']]
    fopen = e.flow['F_OPEN']
    want = defaultdict(F)
    ic_rev = F(0)
    for en, a, f, cp, u, pid, v in e.local_tb(sc, p6):
        rt = e.acls[a]['rate']
        if en == jo:
            if rt == 'closing':
                rr = e.rate(nok, p6, 'closing')
            elif rt == 'average':
                rr = e.rate(nok, pid, 'average')
            elif rt == 'historical':
                rr = e.rate(nok, prior, 'historical') if f == fopen else e.rate(nok, pid, 'average')
            else:
                continue
            want[(a, cp)] += F(4, 10) * v * rr
        elif en == us and e.acls[a]['role'] == 'ic_revenue' and cp and e.code[cp] == 'IC_Johan_JO':
            ic_rev += F(6, 10) * v      # USD
    # the joint operation's dividend: its share of the declaration (at March's average rate) against the income booked
    # by Upstream_Holdings at a spot rate. Under equity the gap goes to the investment; line by line it is IC_Diff_Dividend.
    up = node(e, 'Upstream_Holdings')
    div_gap = F(0)
    for en, a, f, cp, u, pid, v in e.local_tb(sc, p6):
        if en == jo and e.acls[a]['role'] == 'ic_dividend_paid':
            div_gap += F(4, 10) * v * e.rate(nok, pid, 'average')
        elif en == up and e.acls[a]['role'] == 'ic_dividend_income' and cp and e.code[cp] == 'IC_Johan_JO':
            div_gap += v
    cta = e.by_role['cta'][0]
    got = leaf(con, jo)
    want_r = {k: rnd(v) for k, v in want.items() if rnd(v)}
    got_nc = {k: v for k, v in got.items() if k[0] != cta}
    ic_left = sum((v for (n, a, f, k), v in variants['proportional'][0].items() if a == e.by_role['ic_revenue'][0] and top in G.ancestors(n)), F(0))
    jo_lines = lambda X: any(v for (n, a, f, k), v in X.items() if n == jo and k != 'elim')
    nci_rows = lambda kinds: any(v for (kind, n, x), ls in kinds.items() if kind == 'nci' and x == jo for (a, f, v) in ls)
    res['checks'] = dict(jo_lines_are_40pct=got_nc == want_r, jo_lines=len(want_r), jo_own_tb_balances=sum(got.values()) == 0,
                         engine_equals_operator_variant=-rnd(sum((v for a, v in con['exact'].items() if e.acls[a]['cls'] in ('revenue', 'expense')), F(0))) == res['net_income']['proportional'],
                         profit_proportional_equals_full=pl(variants['proportional'][0]) == pl(variants['full'][0]),
                         profit_vs_equity_is_dividend_difference=pl(variants['proportional'][0]) - pl(variants['equity'][0]) == div_gap and div_gap != 0,
                         ic_revenue_left_is_partners_60pct=ic_left == ic_rev, ic_revenue_left=rnd(ic_left),
                         no_nci_from_joint_operation=not nci_rows(variants['proportional'][1]),
                         full_method_has_nci=nci_rows(variants['full'][1]),
                         equity_method_has_no_jo_lines=not jo_lines(variants['equity'][0]))
    res['ok'] = same and all(res['invariants'].values()) and all(v for k, v in res['checks'].items() if k not in ('jo_lines', 'ic_revenue_left'))
    s.close()
    return res


# ------------------------------------------------------------------------------------------------ 4. multi-GAAP and statutory tree
def multi_gaap():
    """Consumer internet with GAAP adjustment books on the ledger (decision 43): IFRS 16 on Platforms_Ireland's office lease
    (a right of use and a lease liability, depreciation and interest in place of rent) in IFRS_ADJ, and development cost
    that local GAAP capitalised and US GAAP expenses in Platforms_India (90% held) in USGAAP_ADJ. Each GAAP view is the
    ledger plus its own book. Checked against the adjustments translated here: the IFRS and US GAAP reads differ from the
    local read by exactly the adjustments, with the NCI's 10% of India's in NCI; the ledger read does not move. Then the
    statutory tree (legal sub-groups) beside the management tree: the group top is exactly the same; the Singapore legal
    sub-group eliminates its intercompany and carries India's NCI."""
    c = COMPANIES['meta_like']
    s, e, g, same, L = build_company('meta_like')
    sc, p6 = e.scenario['Actual'], e.pid['FY2026 P06']
    P = lambda n: e.pid[f'FY2026 P{n:02d}']
    top = node(e, 'TOTAL')
    local0 = e.consolidate(sc, p6, top, book_view='GAAP_LOCAL')
    adj = []          # (entity, account, amount local, period, book)
    adj.append(('Platforms_Ireland', 'PPE', 1_200_000_00, 1, 'IFRS_ADJ')); adj.append(('Platforms_Ireland', 'Debt', -1_200_000_00, 1, 'IFRS_ADJ'))
    for n in range(1, 7):
        adj += [('Platforms_Ireland', 'Depreciation', 20_000_00, n, 'IFRS_ADJ'), ('Platforms_Ireland', 'Accumulated_Depreciation', -20_000_00, n, 'IFRS_ADJ'),
                ('Platforms_Ireland', 'Interest', 4_000_00, n, 'IFRS_ADJ'), ('Platforms_Ireland', 'Debt', -4_000_00, n, 'IFRS_ADJ'),
                ('Platforms_Ireland', 'Debt', 25_000_00, n, 'IFRS_ADJ'), ('Platforms_Ireland', 'Rent', -25_000_00, n, 'IFRS_ADJ')]
    adj += [('Platforms_India', 'Other_Opex', 50_000_000_00, 2, 'USGAAP_ADJ'), ('Platforms_India', 'PPE', -50_000_000_00, 2, 'USGAAP_ADJ')]
    for en, a, v, n, bk in adj:
        g.post(en, a, v, P(n), book=bk)
    g.flush(); s.commit()
    e = Engine(s)
    reads = {v: e.consolidate(sc, p6, top, book_view=v) for v in ('GAAP_LOCAL', 'GAAP_IFRS', 'GAAP_USGAAP')}
    r = {'core_unchanged': same, 'local_unchanged_by_adjustments': reads['GAAP_LOCAL']['exact'] == local0['exact'] and reads['GAAP_LOCAL']['tb'] == local0['tb']}
    acc = lambda role: e.by_role[role][0]
    for view, book in (('GAAP_IFRS', 'IFRS_ADJ'), ('GAAP_USGAAP', 'USGAAP_ADJ')):
        want = defaultdict(F)
        for en, a, v, n, bk in adj:
            if bk != book:
                continue
            u = unit_id(e, g.cur[en])
            rr = e.rate(u, p6, 'closing') if e.acls[e.acc[a]]['rate'] == 'closing' else e.rate(u, P(n), 'average')
            x = F(v) * rr
            want[e.acc[a]] += x
            want[acc('cta')] -= x
            if en == 'Platforms_India':          # the NCI's 10%: income on the P&L part, equity on the balance sheet part
                cl = e.acls[e.acc[a]]['cls']
                if cl in ('revenue', 'expense'):
                    want[acc('nci_income')] -= x / 10
                else:
                    want[acc('nci_equity')] -= x / 10
                want[acc('cta_nci_reclass')] += x / 10
        X1, X0 = reads[view]['exact'], reads['GAAP_LOCAL']['exact']
        got = {a: X1.get(a, F(0)) - X0.get(a, F(0)) for a in set(X1) | set(X0)}
        got = {a: v for a, v in got.items() if v}
        want = {a: v for a, v in want.items() if v}
        con = reads[view]; cf = e.cash_flow(con)
        r[view] = dict(differs_by_exactly_the_adjustments=got == want, accounts=sorted(e.code[a] for a in want),
                       invariants=verify(e, con, cf),
                       net_income_change=-rnd(sum((v for a, v in got.items() if e.acls[a]['cls'] in ('revenue', 'expense')), F(0))))
    # ---- the statutory tree: legal sub-groups over the same ledger
    L.apply({'trees': [{'type': 'entity_legal_rollup', 'tree': {'L_GROUP': {'L_US': ['Platforms_Inc', 'Reality_Devices'], 'L_EMEA': ['Platforms_Ireland'],
                                                                            'L_APAC': ['Platforms_Singapore', 'Platforms_India']}}}]}, 'legal tree'); s.commit()
    e = Engine(s)
    stat = e.consolidate(sc, p6, node(e, 'L_GROUP'), book_view='GAAP_IFRS', tree='entity_legal_rollup')
    mgmt = e.consolidate(sc, p6, top, book_view='GAAP_IFRS')
    sub = e.consolidate(sc, p6, node(e, 'L_APAC'), book_view='GAAP_IFRS', tree='entity_legal_rollup')
    inr = unit_id(e, 'INR')
    IN = node(e, 'Platforms_India')
    nci_in = -F(1, 10) * sum(F(v) for en, a, f, cp, u, pid, v in e.local_tb(sc, p6, 'GAAP_IFRS') if en == IN and e.acls[a]['rate'] == 'closing') * e.rate(inr, p6, 'closing')
    # what stays in the legal sub-group: intercompany booked against anyone but the other member (a planted self-booking)
    SGN = node(e, 'Platforms_Singapore')
    cpe = e.structure(e.pend[p6])['cp_entity']
    ic_left = sum(F(v) * e.rate(u, p6, 'closing') for en, a, f, cp, u, pid, v in e.local_tb(sc, p6, 'GAAP_IFRS')
                  if en in (IN, SGN) and e.acls[a]['role'] in ('ic_receivable', 'ic_payable') and cpe.get(cp) not in ({IN, SGN} - {en}))
    r['statutory_tree'] = dict(group_top_identical=stat['exact'] == mgmt['exact'] and stat['tb'] == mgmt['tb'],
                               apac_subgroup_ic_eliminated=sub['exact'].get(acc('ic_receivable'), F(0)) + sub['exact'].get(acc('ic_payable'), F(0)) == ic_left,
                               apac_subgroup_nci_is_india_10pct=sub['exact'].get(acc('nci_equity'), F(0)) == nci_in,
                               apac_subgroup_lines=len(sub['tb']),
                               management_tree_has_no_apac_node='L_APAC' not in {e.code[n] for (n, a, f, k) in mgmt['tr']})
    r['ok'] = (same and r['local_unchanged_by_adjustments'] and all(r[v]['differs_by_exactly_the_adjustments'] and all(r[v]['invariants'].values())
               for v in ('GAAP_IFRS', 'GAAP_USGAAP')) and all(v for k, v in r['statutory_tree'].items() if k != 'apac_subgroup_lines'))
    s.close()
    return r


# ------------------------------------------------------------------------------------------------ 5. plan grain for any pair
PAIRS = [({'column': 'd1', 'tree': 'cc_rollup'}, {'column': 'account_id', 'tree': 'account_rollup'}),
         ({'column': 'entity_id', 'tree': 'entity_rollup'}, {'column': 'd2', 'tree': 'product_rollup'}),
         ({'column': 'd1', 'path': ['cc_function']}, {'column': 'account_id', 'tree': 'account_rollup'})]


def grain_reference(s, e, specs, actual, plan, period, material=F(1, 100)):
    """The same read worked out here from claims and links (decision 44), for comparison with ul.plan_grain."""
    d = e.pend[period]
    links = e.links(d)
    code_lt = {v: k for k, v in e.ltype_code.items()}
    maps = []
    for sp in specs:
        mp = defaultdict(list)          # member -> [(level, grain, node)]
        if 'tree' in sp:
            lt = code_lt[sp['tree']]
            par = {f: t for x, f, q, t, p_, w, pr, stg in links if x == lt}
            kids = set(par)
            roots = {p_ for p_ in par.values() if p_ not in kids}
            depth = {r_: 0 for r_ in roots}
            ch = defaultdict(list)
            for c_, p_ in par.items():
                ch[p_].append(c_)
            stack = list(roots)
            while stack:
                x = stack.pop()
                for c_ in ch[x]:
                    depth[c_] = depth[x] + 1
                    stack.append(c_)
            for m in depth:
                x = m
                while True:
                    mp[m].append((depth[x], depth[x], x))
                    if x not in par:
                        break
                    x = par[x]
        maps.append((sp, mp))
    col = lambda sp: sp['column']
    rows = s.q(f"""select {col(specs[0])}, {col(specs[1]) if len(specs) > 1 else 'null::int'}, scenario_id, sum(abs(amount)) from ul.claim
                   where tenant_id = ul.t() and scenario_id in (%s, %s) and period_id = %s and workspace_id is null
                     and {col(specs[0])} is not null {'and ' + col(specs[1]) + ' is not null' if len(specs) > 1 else ''} group by 1, 2, 3""",
               (actual, plan, period))
    for i, (sp, mp) in enumerate(maps):
        if 'path' in sp:
            members = {r_[i] for r_ in rows}
            n = len(sp['path'])
            for m in members:
                mp[m].append((0, n, m))
                cur = m
                for k, hop in enumerate(sp['path'], 1):
                    lt = code_lt[hop]
                    nxt = [t for x, f, q, t, p_, w, pr, stg in links if x == lt and f == cur]
                    if not nxt:
                        break
                    cur = nxt[0]
                    mp[m].append((k, n - k, cur))
    if len(maps) == 1:
        maps.append(({}, {0: [(0, 0, 0)]}))
    act = {(a, b or 0): F(v) for a, b, sc_, v in rows if sc_ == actual}
    pln = {(a, b or 0) for a, b, sc_, v in rows if sc_ == plan}
    tot = sum(act.values())
    levels = {(la, ga, lb, gb) for xs in maps[0][1].values() for (la, ga, _) in xs for ys in maps[1][1].values() for (lb, gb, _) in ys}
    pa, pp = defaultdict(F), defaultdict(set)
    for (a, b), v in act.items():
        for la, ga, na in maps[0][1].get(a, []):
            for lb, gb, nb in maps[1][1].get(b, []):
                pa[(la, lb, na, nb)] += v
    for (a, b) in pln:
        for la, ga, na in maps[0][1].get(a, []):
            for lb, gb, nb in maps[1][1].get(b, []):
                pp[(la, lb)].add((na, nb))
    gap = sum(1 for (a, b) in act if not any((na, nb) in pln for la, ga, na in maps[0][1].get(a, []) for lb, gb, nb in maps[1][1].get(b, [])))
    out = []
    for la, ga, lb, gb in levels:
        cells = {(na, nb): v for (x, y, na, nb), v in pa.items() if (x, y) == (la, lb)}
        n = sum(1 for v in cells.values() if v > 0)
        mat = sum(1 for v in cells.values() if v >= material * tot)
        sh = round(sum(cells.values(), F(0)) / tot, 4) if tot else None
        np_ = len(pp[(la, lb)])
        both = len(set(cells) & pp[(la, lb)])
        out.append([la, lb, ga, gb, n, mat, float(sh), np_, both, gap])
    best = max(((x[2], x[3]) for x in out if x[4] > 0 and x[5] >= F(8, 10) * x[4]), key=lambda t: (t[0] + t[1], t[0]), default=None)
    out = sorted([x + [(x[2], x[3]) == best] for x in out], key=lambda x: (x[2], x[3]))
    return out


def plan_grain_one(name):
    """Plans booked at three grains on one company: Plan salaries by cost centre and position (the generator's), Plan
    revenue by entity at the product-group level, and a Plan for one cost-centre group's Other_Opex at the group node."""
    s, e, g, same, L = build_company(name)
    sc, p6 = e.scenario['Actual'], e.pid['FY2026 P06']
    plan = e.scenario['Plan']
    pg = sorted(m for m in e.members_of('Product') if e.code[m].startswith('PG_'))
    ents = [x[0] for x in COMPANIES[name]['outline']['entities']]
    # decisions 180 and 194 (Pentatope's "Allow plan grain"): revenue is planned at product group and Other_Opex at a
    # cost-centre group, so those measures declare an input level above the leaves for those qualifiers
    from ulp.pack import Loader
    adm = s.one("select principal_id from ul.principal where tenant_id = ul.t() and kind = 'person' order by display_name limit 1")
    Lq = Loader(s, actor=adm); Lq.app = 1
    Lq.apply({'measure_qualifiers': [{'measure': 'Revenue', 'dim': 'Product', 'input_level': 3},
                                     {'measure': 'Other_Opex', 'dim': 'CostCentre', 'input_level': 3}]}, 'plan grain'); s.commit()
    for i, en in enumerate(ents):
        if pg:
            g.post(en, 'Revenue', -(1 + i) * 1_000_000_00, p6, dims={'Product': e.code[pg[i % len(pg)]]}, scen='Plan')
    ccg = sorted(m for m in e.members_of('CostCentre') if e.code[m].startswith('CCG_'))
    if ccg:
        # in the entity the group's cost centres book to (CCG_<entity>): until decision 74 this was the first entity of the
        # outline, a combination the links do not allow, which the plan input check now refuses
        g.post(e.code[ccg[0]][len('CCG_'):], 'Other_Opex', 500_000_00, p6, dims={'CostCentre': e.code[ccg[0]]}, scen='Plan')
    g.flush(); s.commit()
    s.set_reader('restricted', s.scope); s.commit()
    out = {'core_unchanged': same, 'pairs': {}}
    for A, B in PAIRS + [(PAIRS[0][0], None)]:
        got = [list(x) for x in s.q("select * from ul.plan_grain(1, %s, %s, %s, %s, %s)", (json.dumps(A), json.dumps(B) if B else None, sc, plan, p6))]
        s.commit()
        got = [[x[0], x[1], x[2], x[3], x[4], x[5], float(x[6]) if x[6] is not None else None, x[7], x[8], x[9], x[10]] for x in got]
        ref = grain_reference(s, e, [A] + ([B] if B else []), sc, plan, p6)
        key = f"{A.get('tree') or '>'.join(A['path'])} x {(B.get('tree') or '>'.join(B['path'])) if B else '-'}"
        sug = [x for x in got if x[10]]
        out['pairs'][key] = dict(rows=len(got), equal_to_reference=got == ref, gap=got[0][9] if got else None,
                                 suggested=dict(level_a=sug[0][0], level_b=sug[0][1], pairs=sug[0][4], with_plan=sug[0][7]) if sug else None)
    out['ok'] = same and all(v['equal_to_reference'] and v['rows'] > 0 for v in out['pairs'].values())
    s.close()
    return out


def plan_grain():
    out = {n: plan_grain_one(n) for n in COMPANIES}
    out['ok'] = all(v['ok'] for v in out.values())
    return out


# ------------------------------------------------------------------------------------------------ 6b. currency events
def dec(v):
    from decimal import Decimal, getcontext
    getcontext().prec = 40
    return str(Decimal(v.numerator) / Decimal(v.denominator))


def own_exact(e, sc, p, ent, acc):
    """An entity's own exact amount on one account at a read (the operator, by source)."""
    G, cells, ctx = e.group(sc, p)
    return e._by_source(G, cells, ctx['P'], node(e, 'TOTAL'), [acc]).get((ent, acc, True), F(0))


def currency_change():
    """Consumer hardware: Devices_Canada changes its functional currency from CAD to USD on 1 April 2026 (decision 45,
    IAS 21.35-37): from April it books in USD; its CAD amounts become USD at the rate of 31 March and are historical
    from then on. Checked: the read refuses while USD claims have no event; March is unchanged; in June every balance
    is its CAD amount at the frozen rate plus its USD amounts; Canada's CTA stops at March's, exactly."""
    c = COMPANIES['apple_like']
    D = date(2026, 4, 1)
    s, e, g, same, L = build('fcc', c['outline'], extension=c['ext'], ext_master=c['master'](), hook=c['hook'], plants=c['plants'],
                             base_rates=c.get('rates'), pre=lambda g, e: g.cur_from.update({'Devices_Canada': (D, 'USD')}))
    sc = e.scenario['Actual']
    P = lambda n: e.pid[f'FY2026 P{n:02d}']
    ca = node(e, 'Devices_Canada')
    cad, usd = unit_id(e, 'CAD'), unit_id(e, 'USD')
    r = {'core_unchanged': same}
    try:
        e.consolidate(sc, P(6), node(e, 'TOTAL')); r['refused_without_event'] = False
    except ValueError as ex:
        r['refused_without_event'] = 'unit_not_functional' in str(ex)
    m3 = e.consolidate(sc, P(3), node(e, 'TOTAL'))
    x = e.rate(cad, P(3), 'closing') / e.rate(usd, P(3), 'closing')
    ev = s.one("select ul.entity_event_create('functional_currency_change', 1, %s, %s, %s, %s, %s)",
               (ca, D, json.dumps({'from_unit_id': cad, 'to_unit_id': usd, 'cross_rate': f'{x.numerator}/{x.denominator}'}), who(s, 'Admin'), who(s, 'Approver')))
    s.commit()
    e = Engine(s)
    r['findings_after_event'] = [list(f) for f in e.currency_findings(P(6))]
    r['breaks'] = [list(b) for b in s.q("select check_name, broken from ul.entity_event_breaks(%s)", (ev,))]
    r['march_unchanged'] = e.consolidate(sc, P(3), node(e, 'TOTAL'))['exact'] == m3['exact']
    con = e.consolidate(sc, P(6), node(e, 'TOTAL')); cf = e.cash_flow(con)
    want = defaultdict(F)
    for en, a, f, cp, u, pid, v in e.local_tb(sc, P(6)):
        if en == ca and e.acls[a]['rate'] == 'closing':
            want[(a, cp)] += (F(v) * x if u == cad else F(v)) * e.rate(usd, P(6), 'closing')
    want = {k: rnd(v) for k, v in want.items() if rnd(v)}
    got = {k: v for k, v in leaf(con, ca).items() if e.acls[k[0]]['rate'] == 'closing'}
    cta = e.by_role['cta'][0]
    c3, c6 = own_exact(e, sc, P(3), ca, cta), own_exact(e, sc, P(6), ca, cta)
    r['june'] = dict(balances_at_frozen_rate=got == want, lines=len(want), cta_march=rnd(c3), cta_june=rnd(c6), cta_stops_at_march=c3 == c6,
                     invariants=verify(e, con, cf), fcc=con['fcc'] != {})
    r['ok'] = (same and r['refused_without_event'] and not r['findings_after_event'] and not any(b[1] for b in r['breaks']) and r['march_unchanged']
               and r['june']['balances_at_frozen_rate'] and r['june']['cta_stops_at_march'] and all(r['june']['invariants'].values()))
    s.close()
    return r


def hyperinflation():
    """Consumer hardware adds Retail_Argentina (ARS, 100%), whose currency is listed hyperinflationary from 1 January 2026
    with a price index rising 5% a month (decision 45, IAS 29 and IAS 21.42). Checked: the read refuses until the
    hyperinflation event exists and until every month has an index; then every non-monetary amount is restated by the
    index from its month to June, monetary amounts are not, the gain or loss on the net monetary position balances the
    entity, everything is at June's closing rate and Argentina has no CTA."""
    c = COMPANIES['apple_like']
    out = copy.deepcopy(c['outline'])
    out['entities'].append(('Retail_Argentina', 'ARS', 'Devices_Inc', 1, 'full', 'Americas'))
    ext = copy.deepcopy(c['ext'])
    ext['units'] = list(ext.get('units', [])) + [{'code': 'ARS', 'kind': 'currency', 'scale': 2}]
    ext['_before_master'] = True
    ext.pop('vendor_pack')          # this copy adds a currency: it is the tenant's own extension, not the vendor's release
    rates = dict(c.get('rates') or {'USD': 1, 'EUR': '1.08', 'GBP': '1.27', 'JPY': '0.0067', 'CAD': '0.74', 'BRL': '0.19', 'INR': '0.012', 'SGD': '0.74'})
    rates['ARS'] = '0.0011'
    s, e, g, same, L = build('hyper', out, extension=ext, ext_master=c['master'](), hook=c['hook'], plants=c['plants'], base_rates=rates)
    sc = e.scenario['Actual']
    P = lambda n: e.pid[f'FY2026 P{n:02d}']
    ar = node(e, 'Retail_Argentina')
    ars = unit_id(e, 'ARS')
    adm, apr = who(s, 'Admin'), who(s, 'Approver')
    tx = s.begin(adm, 'config', 'hyperinflation')
    s.q("insert into ul.hyperinflationary_currency (tenant_id, unit_id, from_date, tx_from) values (ul.t(), %s, %s, %s)", (ars, date(2026, 1, 1), tx))
    s.commit()
    r = {'core_unchanged': same}

    def refused_read():
        try:
            Engine(s).consolidate(sc, P(6), node(e, 'TOTAL')); return None
        except ValueError as ex:
            return str(ex).split(': ', 1)[1][:120]
    r['refused_without_event'] = refused_read()
    s.one("select ul.entity_event_create('hyperinflation', 1, %s, %s, %s, %s, %s)", (ar, date(2026, 1, 1), json.dumps({'unit_id': ars}), adm, apr))
    s.commit()
    r['refused_without_index'] = refused_read()
    idx = {e.pprev[P(1)]: F(100)}
    for n in range(1, 7):
        idx[P(n)] = F(100) * F(105, 100) ** n
    tx = s.begin(adm, 'load', 'price index')
    for pid, v in idx.items():
        s.q("insert into ul.price_index (tenant_id, unit_id, period_id, value, tx_from) values (ul.t(), %s, %s, %s, %s)", (ars, pid, dec(v), tx))
    s.commit()
    e = Engine(s)
    con = e.consolidate(sc, P(6), node(e, 'TOTAL')); cf = e.cash_flow(con)
    # independent IAS 29: the index as stored, each amount from its month (the opening from December) to June
    iv = {pid: F(dec(v)) for pid, v in idx.items()}
    mon = {e.acc[a] for a in ('Cash', 'Receivables', 'IC_Receivable', 'Payables', 'IC_Payable', 'Accrued_Payroll', 'Debt')}
    fopen = e.flow['F_OPEN']
    rc = e.rate(ars, P(6), 'closing')
    want, nmp = defaultdict(F), F(0)
    for en, a, f, cp, u, pid, v in e.local_tb(sc, P(6)):
        if en != ar or e.acls[a]['cls'] == 'statistical':
            continue
        if a in mon:
            amt = F(v)
        else:
            amt = F(v) * iv[P(6)] / iv[e.pprev[P(1)] if f == fopen else pid]
            nmp -= amt - v
        want[(a, cp)] += amt * rc
    nmp_acc = e.by_role['hyperinflation_nmp'][0]
    want[(nmp_acc, None)] += nmp * rc
    want = {k: rnd(v) for k, v in want.items() if rnd(v)}
    got = leaf(con, ar)
    cta = e.by_role['cta'][0]
    r['june'] = dict(lines_equal_ias29=({k: v for k, v in got.items() if k[0] != cta} == want), lines=len(want),
                     nmp_line=got.get((nmp_acc, None)), nmp_local=rnd(nmp), no_cta=not got.get((cta, None)),
                     invariants=verify(e, con, cf), hyper=con['hyper'],
                     cash_flow={k: v for k, v in cf.items() if k in ('translation_rounding', 'fx_on_cash', '_fx_noncash', '_cta', 'identity_ok')})
    # the NMP from the balance sheet alone: net monetary position restated month by month
    r['ok'] = (same and r['refused_without_event'] and 'hyperinflation_not_declared' in r['refused_without_event']
               and r['refused_without_index'] and 'price_index_missing' in r['refused_without_index']
               and r['june']['lines_equal_ias29'] and r['june']['no_cta'] and all(r['june']['invariants'].values()))
    s.close()
    return r


# ------------------------------------------------------------------------------------------------ 6a. Pillar Two
def pillar_two():
    """Consumer internet: entities mapped to jurisdictions (US, IE, SG, IN); Ireland has a qualified domestic minimum
    top-up tax. Each entity books current tax in June at a set share of its pre-tax income (US 21%, IE 10%, SG 5%, IN
    25%). The GloBE computation (decision 46) is checked against the same simplified rules worked out here from the
    trial balance: income, covered taxes, ETR, SBIE, excess profit, top-up by jurisdiction, where it is collected
    (QDMTT in Ireland, the parent's IIR for Singapore at its inclusion ratio), and nothing for the high-tax ones."""
    c = COMPANIES['meta_like']
    RATES = {'Platforms_Inc': F(21, 100), 'Reality_Devices': F(21, 100), 'Platforms_Ireland': F(10, 100), 'Platforms_Singapore': F(5, 100), 'Platforms_India': F(25, 100)}
    JUR = {'Platforms_Inc': 'JUR_US', 'Reality_Devices': 'JUR_US', 'Platforms_Ireland': 'JUR_IE', 'Platforms_Singapore': 'JUR_SG', 'Platforms_India': 'JUR_IN'}

    def hook(g, e):
        c['hook'](g, e); g.flush(); g.s.commit()
        sc, p6 = e.scenario['Actual'], e.pid['FY2026 P06']
        inc = defaultdict(F)
        for en, a, f, cp, u, pid, v in e.local_tb(sc, p6):
            if e.acls[a]['cls'] in ('revenue', 'expense') and e.code[en] in RATES and e.acls[a]['role'] != 'ic_dividend_income':
                inc[e.code[en]] += -v
        for en, r_ in RATES.items():
            if inc[en] > 0:
                g.jrn(en, p6, 'Tax', 'Payables', int(inc[en] * r_))
    s, e, g, same, L = build('p2', c['outline'], extension=c['ext'], ext_master=c['master'](), hook=hook, plants=c['plants'])
    L.apply({'members': {'Jurisdiction': [{'code': j, 'attrs': {'qdmtt': j == 'JUR_IE'}} for j in sorted(set(JUR.values()))]},
             'links': [{'type': 'entity_jurisdiction', 'from': en, 'to': j} for en, j in JUR.items()]}, 'jurisdictions'); s.commit()
    e = Engine(s)
    sc, p6 = e.scenario['Actual'], e.pid['FY2026 P06']
    rows, alloc = e.pillar_two(sc, p6)
    # ---- independent: the same rules from the trial balance
    prm = e.definition('consolidation_settings', 'pillar_two')
    PAYROLL, TANG, TAX, EXCL = {e.acc['Salaries'], e.acc['Benefits']}, {e.acc['PPE'], e.acc['Accumulated_Depreciation']}, {e.acc['Tax'], e.acc['Deferred_Tax_Credit']}, {e.acc['Dividend_Income']}
    J = defaultdict(lambda: defaultdict(F))
    open_p = e.pprev[e.pid['FY2026 P01']]
    ent_inc = defaultdict(F)
    for en, a, f, cp, u, pid, v in e.local_tb(sc, p6):
        j = JUR.get(e.code[en])
        if not j:
            continue
        cl = e.acls[a]['cls']
        if cl in ('revenue', 'expense'):
            x = F(v) * e.rate(u, pid, 'average')
            if a in TAX:
                J[j]['tax'] += x
            elif a not in EXCL:
                J[j]['inc'] -= x
                ent_inc[en] -= x
            if cl == 'revenue':
                J[j]['rev'] -= x
            if a in PAYROLL:
                J[j]['pay'] += x
        elif a in TANG:
            J[j]['tc'] += F(v) * e.rate(u, p6, 'closing')
            if e.flow_code[f] == 'F_OPEN':
                J[j]['to'] += F(v) * e.rate(u, open_p, 'closing')
    st = e.structure(e.pend[p6])
    want = {}
    for j, x in J.items():
        etr = x['tax'] / x['inc'] if x['inc'] > 0 else None
        pct = max(F(0), F(prm['minimum_rate']) - etr) if etr is not None else F(0)
        sbie = F(prm['sbie_payroll']) * x['pay'] + F(prm['sbie_tangible']) * (x['to'] + x['tc']) / 2 * F(6, 12)
        exc = max(F(0), x['inc'] - sbie)
        dm = x['rev'] < F(prm['de_minimis_revenue']) and x['inc'] < F(prm['de_minimis_income'])
        top = F(0) if dm else pct * exc
        ents = [m for m in ent_inc if JUR[e.code[m]] == j and ent_inc[m] > 0]
        tot = sum(ent_inc[m] for m in ents)
        iir = F(0) if j == 'JUR_IE' else sum((top * ent_inc[m] / tot * e.group_share(st, m) for m in ents), F(0))
        want[j] = dict(etr=etr, top=top, iir=iir)
    got = {k[0]: v for k, v in rows.items()}
    r = {'core_unchanged': same,
         'by_jurisdiction': {j: dict(etr=f'{float(v["etr"]):.4f}' if v['etr'] is not None else None, top_up_pct=f'{float(v["top_up_pct"]):.4f}',
                                     income=rnd(v['income']), sbie=rnd(v['sbie']), top_up=v['top_up_cents'], qdmtt=v['qdmtt_cents'], iir=v['iir_cents'])
                             for j, v in got.items()},
         'equal_to_reference': {j: got[j]['etr'] == want[j]['etr'] and got[j]['top_up'] == want[j]['top']
                                and got[j]['iir'] == want[j]['iir'] for j in want}}
    r['shape'] = dict(ireland_collects_locally=got['JUR_IE']['top_up'] > 0 and got['JUR_IE']['iir'] == 0,
                      singapore_under_iir=got['JUR_SG']['iir'] > 0, us_and_india_nil=got['JUR_US']['top_up'] == 0 and got['JUR_IN']['top_up'] == 0)
    r['ok'] = same and all(r['equal_to_reference'].values()) and all(r['shape'].values()) and set(want) == set(got)
    s.close()
    return r


# ------------------------------------------------------------------------------------------------ 6c. transfer pricing
def transfer_pricing():
    """Consumer internet: Platforms_Ireland's shared-service cost centre CC_Platforms_Ireland_01 serves Platforms_Inc 60%,
    Platforms_Singapore 30% and Ireland itself 10%, at cost plus 5% (decision 48). June's charges are booked on that cost
    centre against each recipient: Inc's at the policy, Singapore's at cost with no markup. Expected and charged amounts
    are worked out here from the cost centre's own claims."""
    c = COMPANIES['meta_like']
    CCX = 'CC_Platforms_Ireland_01'
    info = {}

    def hook(g, e):
        c['hook'](g, e); g.flush(); g.s.commit()
        sc, p6 = e.scenario['Actual'], e.pid['FY2026 P06']
        cc = mid(e, 'CostCentre', CCX)
        excl = {e.acc[a] for a in ('Allocated_In', 'Allocated_Out', 'IC_Cost')}
        cost = sum(F(v) for k, a, x, u, v in g.s.q("select * from ul.claim_by_slot(%s, %s, 'd1', null, 'entity_id')", (sc, p6))
                   if k == cc and e.acls[a]['cls'] == 'expense' and a not in excl)
        info['cost'] = cost
        inc_ch = int(cost * F(6, 10) * F(105, 100))
        sg_ch = int(cost * F(3, 10))
        info.update(inc=inc_ch, sg=sg_ch)
        g.jrn('Platforms_Ireland', p6, ('IC_Receivable', {'cp': 'IC_Platforms_Inc'}), ('IC_Revenue', {'cp': 'IC_Platforms_Inc', 'dims': {'CostCentre': CCX}}), inc_ch)
        g.jrn('Platforms_Ireland', p6, ('IC_Receivable', {'cp': 'IC_Platforms_Singapore'}), ('IC_Revenue', {'cp': 'IC_Platforms_Singapore', 'dims': {'CostCentre': CCX}}), sg_ch)
    s, e, g, same, L = build('tp', c['outline'], extension=c['ext'], ext_master=c['master'](), hook=hook, plants=c['plants'])
    L.apply({'links': [{'type': 'tp_service', 'from': CCX, 'to': t, 'weight': w, 'props': {'markup': '0.05'}}
                       for t, w in (('Platforms_Inc', 0.6), ('Platforms_Singapore', 0.3), ('Platforms_Ireland', 0.1))]}, 'tp'); s.commit()
    e = Engine(s)
    sc, p6 = e.scenario['Actual'], e.pid['FY2026 P06']
    rows = e.transfer_pricing(sc, p6)
    by = {x['recipient']: x for x in rows}
    exp_inc, exp_sg = rnd(info['cost'] * F(6, 10) * F(105, 100)), rnd(info['cost'] * F(3, 10) * F(105, 100))
    r = {'core_unchanged': same, 'rows': [{k: (str(v) if isinstance(v, F) else v) for k, v in x.items()} for x in rows],
         'checks': dict(two_recipients_charged=set(by) == {'Platforms_Inc', 'Platforms_Singapore'},
                        inc_expected=by['Platforms_Inc']['expected'] == exp_inc, inc_within_policy=not by['Platforms_Inc']['broken'],
                        singapore_expected=by['Platforms_Singapore']['expected'] == exp_sg, singapore_found=by['Platforms_Singapore']['broken'],
                        singapore_gap=by['Platforms_Singapore']['gap'] == info['sg'] - exp_sg)}
    r['ok'] = same and all(r['checks'].values())
    s.close()
    return r


# ------------------------------------------------------------------------------------------------ 6d. price, volume, mix
def price_volume_mix():
    """Consumer hardware: units and revenue by product and channel (the Channel slot) in May and June, set here so every
    effect is known: a price rise on one item, a volume rise on another, a shift of mix between two, a new item in June,
    one item sold only in May, and Devices_Europe's EUR sales so June's rate moves FX (decision 49). Checked against the
    textbook formulas worked out here, exact, and the components add up to the change in revenue."""
    c = COMPANIES['apple_like']
    SALES = {   # (entity, product, channel): ((units May, price May), (units June, price June)) in local currency
        ('Devices_Inc', 'PHONE_A_128', 'DIRECT_ONLINE'): ((1000, 800), (1000, 840)),
        ('Devices_Inc', 'PHONE_A_128', 'RETAIL'): ((2000, 780), (2600, 780)),
        ('Devices_Inc', 'LAPTOP_14', 'DIRECT_ONLINE'): ((500, 1500), (300, 1500)),
        ('Devices_Inc', 'LAPTOP_14', 'RETAIL'): ((400, 1450), (600, 1450)),
        ('Devices_Europe', 'PHONE_A_128', 'RETAIL'): ((1200, 700), (1100, 720)),
        ('Devices_Inc', 'WATCH_45', 'DIRECT_ONLINE'): ((0, 0), (900, 300)),
        ('Devices_Inc', 'TABLET_11', 'RETAIL'): ((300, 600), (0, 0)),
    }
    def hook(g, e):
        c['hook'](g, e); g.flush(); g.s.commit()
        for (en, prod, ch), sales in SALES.items():
            for n, (q, pr) in zip((5, 6), sales):
                if q:
                    p_ = e.pid[f'FY2026 P{n:02d}']
                    dims = {'Product': prod, 'Channel': ch}
                    g.jrn(en, p_, 'Receivables', ('Revenue', {'dims': dims}), q * pr * 100)
                    g.post(en, 'Units_Sold', q * 100, p_, dims=dims)
    out = copy.deepcopy(c['outline'])
    s, e, g, same, L = build('pvm', out, extension=c['ext'], ext_master=c['master'](), hook=hook, plants=c['plants'])
    sc = e.scenario['Actual']
    p5, p6 = e.pid['FY2026 P05'], e.pid['FY2026 P06']
    res = e.pvm((sc, p6), (sc, p5), slots=('d2', 'd5'))
    # independent: the generator's own revenue (no channel, no units) is booked without quantity
    eur, usd = unit_id(e, 'EUR'), unit_id(e, 'USD')
    rt = lambda en, p_: e.rate(eur if en == 'Devices_Europe' else usd, p_, 'average')
    items = defaultdict(lambda: [F(0), F(0), F(0), F(0), F(0)])     # qA, rA at B rates, qB, rB, rA at A rates
    for (en, prod, ch), ((q5, p5_), (q6, p6_)) in SALES.items():
        k = (prod, ch)
        items[k][0] += q6; items[k][1] += q6 * p6_ * 100 * rt(en, p5); items[k][2] += q5; items[k][3] += q5 * p5_ * 100 * rt(en, p5)
        items[k][4] += q6 * p6_ * 100 * rt(en, p6)
    com = [k for k, v in items.items() if v[0] and v[2]]
    qa, qb, rb = sum(items[k][0] for k in com), sum(items[k][2] for k in com), sum(items[k][3] for k in com)
    pbar = rb / qb
    want = dict(price=sum(items[k][0] * (items[k][1] / items[k][0] - items[k][3] / items[k][2]) for k in com),
                volume=(qa - qb) * pbar, mix=sum(items[k][0] * items[k][3] / items[k][2] for k in com) - qa * pbar,
                new=sum(v[1] for k, v in items.items() if v[0] and not v[2]), lost=-sum(v[3] for k, v in items.items() if v[2] and not v[0]),
                fx=sum((-F(v) * (e.rate(u, p6, 'average') - e.rate(u, p5, 'average')) for en, a, f, cp, u, pid, v in e.local_tb(sc, p6)
                        if a == e.acc['Revenue'] and pid == p6), F(0)))     # every June revenue line, quantity or not
    r = {'core_unchanged': same, 'cents': res['cents'], 'change_cents': res['change_cents'],
         'checks': {k: res['exact'][k] == v for k, v in want.items()}}
    r['checks']['components_add_up_exactly'] = res['exact_ok']
    r['checks']['cents_add_up'] = sum(res['cents'].values()) == res['change_cents']
    r['checks']['generator_revenue_is_no_quantity'] = res['exact']['no_quantity'] != 0
    r['ok'] = same and all(r['checks'].values())
    s.close()
    return r


# ------------------------------------------------------------------------------------------------ 6e. emissions
def emissions():
    """Oil and gas: diesel burnt on each well's field cost centre and electricity on every cost centre, by month; COGS as
    spend-based scope 3 (decision 50). A company rule sets electricity by region (North America 0.38 kg/kWh, Europe 0.02)
    with the platform's factors elsewhere. Checked against the activity claims worked out here: totals by scope,
    operational control (every subsidiary in full) and equity share (North_Sea_AS at the group's 60%)."""
    c = COMPANIES['oil_gas']
    def hook(g, e):
        c['hook'](g, e); g.flush(); g.s.commit()
        r_ = g.r
        for p_ in g.per:
            for cc in sorted(e.code[m] for m in e.members_of('CostCentre') if e.code[m].startswith('CC_') and not e.code[m].startswith('CCG'))[:40]:
                ent = cc[3:].rsplit('_', 1)[0]
                if ent not in g.cur:
                    continue
                g.post(ent, 'Electricity_kWh', r_.randint(1000, 9000) * 100, p_[0], dims={'CostCentre': cc})
                if cc.endswith('_00'):
                    g.post(ent, 'Fuel_Litres', r_.randint(500, 5000) * 100, p_[0], dims={'CostCentre': cc})
    s, e, g, same, L = build('esg', c['outline'], extension=c['ext'], ext_master=c['master'](), hook=hook, plants=c['plants'], base_rates=c.get('rates'))
    L.apply({'definitions': [{'kind': 'rule', 'code': 'emission_factors_company', 'factors': {'Fuel_Litres': {'*': '2.68'},
             'Electricity_kWh': {'*': '0.40', 'NA': '0.38', 'EU': '0.02'}}, 'spend': {'COGS': '0.25'}}]}, 'factors'); s.commit()
    e = Engine(s)
    sc = e.scenario['Actual']
    per = [e.pid[f'FY2026 P{n:02d}'] for n in range(1, 7)]
    ctl = e.emissions(sc, per, 'emission_factors_company')
    eq = e.emissions(sc, per, 'emission_factors_company', approach='equity_share')
    # independent
    d = e.pend[per[-1]]
    cc_loc, loc_reg = e.mapped_at('cc_location', d), e.mapped_at('location_region', d)
    want = defaultdict(F)
    fuel, elec, cogs = e.acc['Fuel_Litres'], e.acc['Electricity_kWh'], e.acc['COGS']
    for p_ in per:
        for cc, a, ent, u, v in s.q("select * from ul.claim_by_slot(%s, %s, 'd1', %s, 'entity_id')", (sc, p_, [fuel, elec, cogs])):
            if a == fuel:
                want[(e.code[ent], 'SCOPE_1')] += F(v) / 100 * F('2.68')
            elif a == elec:
                reg = e.code.get(loc_reg.get(cc_loc.get(cc)), '*')
                want[(e.code[ent], 'SCOPE_2')] += F(v) / 100 * F({'NA': '0.38', 'EU': '0.02'}.get(reg, '0.40'))
            else:
                want[(e.code[ent], 'SCOPE_3')] += F(v) / 100 * e.rate(u, p_, 'average') * F('0.25')
    want = {k: v for k, v in want.items() if v}
    want_eq = {k: v * (F(6, 10) if k[0] == 'North_Sea_AS' else 1) for k, v in want.items()}
    tons = lambda m: {s_: round(float(sum(v for k, v in m.items() if k[1] == s_)) / 1000, 1) for s_ in ('SCOPE_1', 'SCOPE_2', 'SCOPE_3')}
    r = {'core_unchanged': same, 'tonnes_operational_control': tons(ctl), 'tonnes_equity_share': tons(eq),
         'checks': dict(control_equal=ctl == want, equity_share_equal=eq == want_eq,
                        north_sea_at_60pct=sum(v for k, v in eq.items() if k[0] == 'North_Sea_AS') == F(6, 10) * sum(v for k, v in ctl.items() if k[0] == 'North_Sea_AS'),
                        region_factor_used=any(k[1] == 'SCOPE_2' for k in want))}
    r['ok'] = same and all(r['checks'].values())
    s.close()
    return r


# ------------------------------------------------------------------------------------------------ 6f. IC disputes
def ic_disputes():
    """Consumer internet: Platforms_Inc books 1,234.56 less payable to Reality_Devices in June than Reality books as
    receivable (both USD, decision 47). A dispute is raised for every pair whose difference is over 100.00, measured by
    the database at closing rates: the planted pair, and two pairs whose foreign-currency balances were never revalued
    (a real reconciling item in these generated books). The planted one goes to Inc's controller, ages, cannot be
    resolved while the difference stands or by an agent, cannot be written off by its owner, and resolves once Inc
    books the missing payable; a pair with no controller needs an owner named."""
    c = COMPANIES['meta_like']
    plants = list(c['plants']) + [dict(kind='raw', args=dict(ent='Platforms_Inc', acc='IC_Payable', amt=1_234_56, pid=None, cp='IC_Reality_Devices')),
                                  dict(kind='raw', args=dict(ent='Platforms_Inc', acc='Payables', amt=-1_234_56, pid=None))]
    s, e, g, same, L = build('icd', c['outline'], extension=c['ext'], ext_master=c['master'](), hook=c['hook'], plants=plants)
    L.apply({'principals': [{'name': 'Controller_Ireland'}, {'name': 'Controller_Inc'}],
             'links': [{'type': 'entity_controller', 'from': 'Platforms_Ireland', 'to': 'Controller_Ireland'},
                       {'type': 'entity_controller', 'from': 'Platforms_Inc', 'to': 'Controller_Inc'}]}, 'controllers'); s.commit()
    s.q("insert into ul.principal (tenant_id, principal_id, kind, display_name) values (ul.t(), gen_random_uuid(), 'agent', 'Assistant')"); s.commit()
    e = Engine(s)
    sc, p6 = e.scenario['Actual'], e.pid['FY2026 P06']
    agent, admin, ctl = who(s, 'Assistant'), who(s, 'Admin'), who(s, 'Controller_Inc')
    r = {'core_unchanged': same, 'differences': {}}
    raised = {}
    for a_, b_ in COMPANIES['meta_like']['outline']['ic']:
        a, b = node(e, a_), node(e, b_)
        d = s.one("select ul.ic_pair_difference(1, %s, %s, %s, %s)", (sc, p6, a, b))
        r['differences'][f'{a_}/{b_}'] = round(float(d) / 100, 2)
        if abs(d) > 100_00:
            try:
                raised[a_ + '/' + b_] = s.one("select ul.ic_dispute_open(1, %s, %s, %s, %s, 10000, %s, %s)", (sc, p6, a, b, agent, date(2026, 7, 3)))
                s.commit()
            except Exception as x:
                s.rollback()
                r['no_owner_refused'] = 'no owner' in str(x)
                raised[a_ + '/' + b_] = s.one("select ul.ic_dispute_open(1, %s, %s, %s, %s, 10000, %s, %s, %s)", (sc, p6, a, b, agent, date(2026, 7, 3), admin))
                s.commit()
    dsp = raised.get('Platforms_Inc/Reality_Devices')
    row = s.q("select entity_id, partner_id, owner_id, difference from ul.ic_dispute where tenant_id = ul.t() and dispute_id = %s", (dsp,))[0]
    r['dispute'] = dict(raised=sorted(raised), owner_is_inc_controller=row[2] == ctl, difference=round(float(row[3]) / 100, 2))
    r['ageing_45_days'] = sorted([e.code[x[1]], e.code[x[2]], x[4], x[6], x[7]] for x in s.q("select * from ul.ic_dispute_ageing(1, %s)", (date(2026, 8, 17),)))
    r['refusals'] = dict(
        resolve_while_difference=refused(s, "select ul.ic_dispute_move(%s, 'resolved', %s, %s)", (dsp, ctl, date(2026, 7, 10)), 'still'),
        agent_resolve=refused(s, "select ul.ic_dispute_move(%s, 'resolved', %s, %s)", (dsp, agent, date(2026, 7, 10)), 'agent'),
        owner_write_off=refused(s, "select ul.ic_dispute_move(%s, 'written_off', %s, %s, 'small')", (dsp, ctl, date(2026, 7, 10)), 'owner'),
        second_dispute_same_pair=refused(s, "select ul.ic_dispute_open(1, %s, %s, %s, %s, 10000, %s, %s)", (sc, p6, row[0], row[1], agent, date(2026, 7, 4)), 'already'),
        edit_event=refused(s, "update ul.ic_dispute_event set note = 'x' where tenant_id = ul.t() and dispute_id = %s", (dsp,), 'append-only'))
    s.q("select ul.ic_dispute_move(%s, 'investigating', %s, %s, 'Inc missed part of the June invoice')", (dsp, ctl, date(2026, 7, 6))); s.commit()
    g.post('Platforms_Inc', 'IC_Payable', -1_234_56, p6, cp='IC_Reality_Devices'); g.post('Platforms_Inc', 'Payables', 1_234_56, p6); g.flush(); s.commit()
    r['resolved_after_correction'] = s.one("select ul.ic_dispute_move(%s, 'resolved', %s, %s, 'Inc booked the rest')", (dsp, ctl, date(2026, 7, 9))) == 3
    s.commit()
    r['open_after'] = sorted(f"{e.code[x[1]]}/{e.code[x[2]]}" for x in s.q("select * from ul.ic_dispute_ageing(1, %s)", (date(2026, 8, 17),)))
    r['history'] = [[x[0], x[1], str(x[2])] for x in s.q("select seq, status, on_date from ul.ic_dispute_event where tenant_id = ul.t() and dispute_id = %s order by seq", (dsp,))]
    r['ok'] = (same and r['dispute']['owner_is_inc_controller'] and abs(r['dispute']['difference']) == 1234.56 and r.get('no_owner_refused')
               and any(a[2] == 'open' and a[4] == '31-60' for a in r['ageing_45_days']) and all(v['refused'] for v in r['refusals'].values())
               and r['resolved_after_correction'] and 'Platforms_Inc/Reality_Devices' not in r['open_after'] and len(r['open_after']) == len(raised) - 1)
    s.close()
    return r


# ------------------------------------------------------------------------------------------------ 7. vendor packs
def vendor_pack(name):
    """One industry pack shipped by the vendor (decision 51): installed as release 1 on the default by the company build,
    extended by the tenant, protected from the tenant, then upgraded to release 2 without touching the tenant's additions."""
    from ulp.pack import Loader
    from tests.common import publish
    c = COMPANIES[name]
    ext = c['ext']
    code = ext['vendor_pack']['code']
    s, e, g, same, L = build_company(name)
    adm = who(s, 'Admin')
    q1 = lambda sql, *a: s.q(sql, a)
    r = {'core_unchanged_after_install': same, 'pack': code}
    owned = q1("select count(*) filter (where owner = 'vendor'), count(*) from ul.link_type where tenant_id = ul.t() and vendor_pack = %s", code)[0]
    defs = q1("select count(*) from ul.definition where tenant_id = ul.t() and vendor_pack = %s and tx_to is null", code)[0][0]
    r['installed'] = dict(link_types=owned[1], all_vendor_owned=owned[0] == owned[1] == len(ext['link_types']),
                          definitions=defs, release=list(q1("select pack_code, version from ul.vendor_pack_install where tenant_id = ul.t()")[0]))
    # ---- the tenant extends the pack with its own declarations
    first_type = ext['link_types'][0]
    L.apply({'principals': [{'name': 'Reviewer'}],
             'link_types': [{'code': f'{code}_tenant_reviewer', 'semantic': 'responsibility', 'from': 'Account', 'to_kind': 'principal'}],
             'definitions': [{'kind': 'check', 'code': f'{code}_tenant_rule', 'template': 'segregation_of_duties',
                              'roles': ['recon_preparer', f'{code}_tenant_reviewer']}]}, 'tenant extension'); s.commit()
    tenant_fp = lambda: [list(x) for x in q1("""select 'lt', code, semantic, effects::text, coalesce(observed::text, ''), owner from ul.link_type
                                                where tenant_id = ul.t() and vendor_pack is null
                                                union all select 'def', code || ':' || version, kind, body::text, coalesce(tx_to::text, ''), owner
                                                from ul.definition where tenant_id = ul.t() and vendor_pack is null order by 1, 2""")]
    fp0 = tenant_fp()
    links0 = q1("select count(*) from ul.link where tenant_id = ul.t() and tx_to is null")[0][0]
    vdef = ext['definitions'][0]
    # ---- the tenant cannot change or take over what the vendor declared
    r['refusals'] = dict(
        edit_vendor_type=refused(s, "update ul.link_type set effects = '{checks}' where tenant_id = ul.t() and code = %s", (first_type['code'],), 'belongs to vendor pack'),
        take_vendor_definition_code=refused(s, """insert into ul.definition (tenant_id, definition_id, kind, code, version, status, owner, application_id, schema_version, body, tx_from)
                                                select ul.t(), gen_random_uuid(), %s, %s, 9, 'draft', 'tenant', 1, 1, '{}', max(tx) from ul.commit_log where tenant_id = ul.t()""",
                                            (vdef['kind'], vdef['code']), 'belongs to a vendor pack'))

    def try_apply(pack, expect):
        try:
            Loader(s).apply(pack, 'vendor'); s.commit()
            return dict(refused=False, expected=expect)
        except Exception as x:
            s.rollback()
            m = str(x).split('\n')[0]
            return dict(refused=expect in m, message=m)
    LL = Loader(s); LL.actor = adm; LL.app = 1
    try:
        LL.apply(ext, 'reinstall'); s.commit(); r['refusals']['reinstall_release_1'] = dict(refused=False)
    except Exception as x:
        s.rollback(); r['refusals']['reinstall_release_1'] = dict(refused='only a later version' in str(x), message=str(x).split('\n')[0])
    # ---- release 2: a new link type, a changed definition, a narrower vendor type
    v2 = copy.deepcopy(ext)
    v2['vendor_pack']['version'] = 2
    v2['link_types'] = list(v2['link_types']) + [{'code': f'{code}_v2_site', 'semantic': 'mapping', 'from': 'Entity', 'to': 'Location'}]
    v2['definitions'] = [dict(vdef, release_note='tightened in release 2')] + list(v2['definitions'][1:])
    narrow = next((lt for lt in v2['link_types'] if lt.get('effects') and len(lt['effects']) > 1), None)
    if narrow:
        narrow['effects'] = narrow['effects'][:-1]
    LL2 = Loader(s); LL2.actor = adm; LL2.app = 1
    try:
        LL2.apply(v2, 'unpublished'); s.commit(); r['refusals']['unpublished_release_2'] = dict(refused=False)
    except Exception as x:
        s.rollback(); r['refusals']['unpublished_release_2'] = dict(refused='not a published release' in str(x), message=str(x).split('\n')[0])
    publish(v2)
    tampered = copy.deepcopy(v2)
    tampered['definitions'][0]['release_note'] = 'changed after publication'
    LL3 = Loader(s); LL3.actor = adm; LL3.app = 1
    try:
        LL3.apply(tampered, 'tampered'); s.commit(); r['refusals']['tampered_release_2'] = dict(refused=False)
    except Exception as x:
        s.rollback(); r['refusals']['tampered_release_2'] = dict(refused='not the published one' in str(x), message=str(x).split('\n')[0])
    s.q("insert into ul.principal (tenant_id, principal_id, kind, display_name) values (ul.t(), gen_random_uuid(), 'agent', 'Assistant')"); s.commit()
    LL4 = Loader(s); LL4.actor = who(s, 'Assistant'); LL4.app = 1
    try:
        LL4.apply(v2, 'agent'); s.commit(); r['refusals']['agent_install'] = dict(refused=False)
    except Exception as x:
        s.rollback(); r['refusals']['agent_install'] = dict(refused='only a person' in str(x), message=str(x).split('\n')[0])
    fpc = catalog_fingerprint()
    LL5 = Loader(s); LL5.actor = adm; LL5.app = 1
    counts = LL5.apply(v2, 'upgrade to release 2'); s.commit()
    vers = q1("select version, tx_to is null from ul.definition where tenant_id = ul.t() and kind = %s and code = %s order by version", vdef['kind'], vdef['code'])
    r['upgrade'] = dict(counts={k: v for k, v in counts.items() if k in ('link_types', 'link_type_upgrades', 'definition_upgrades', 'links')},
                        new_type_vendor_owned=q1("select owner, vendor_pack from ul.link_type where tenant_id = ul.t() and code = %s", f'{code}_v2_site')[0] == ('vendor', code),
                        definition_versions=[list(v) for v in vers], definition_upgraded=[list(v) for v in vers] == [[1, False], [2, True]],
                        narrowed=(narrow['code'] if narrow else None),
                        narrowed_ok=(not narrow) or sorted(q1("select effects from ul.link_type where tenant_id = ul.t() and code = %s", narrow['code'])[0][0]) == sorted(narrow['effects']),
                        tenant_additions_untouched=tenant_fp() == fp0, tenant_links_untouched=q1("select count(*) from ul.link where tenant_id = ul.t() and tx_to is null")[0][0] == links0,
                        core_unchanged=catalog_fingerprint() == fpc,
                        releases=[list(x) for x in q1("select pack_code, version from ul.vendor_pack_install where tenant_id = ul.t() order by version")])
    e = Engine(s)
    sc, p6 = e.scenario['Actual'], e.pid['FY2026 P06']
    con = e.consolidate(sc, p6, node(e, 'TOTAL')); cf = e.cash_flow(con)
    r['after_upgrade_invariants'] = verify(e, con, cf)
    u = r['upgrade']
    r['ok'] = (same and r['installed']['all_vendor_owned'] and all(v['refused'] for v in r['refusals'].values())
               and u['new_type_vendor_owned'] and u['definition_upgraded'] and u['narrowed_ok'] and u['tenant_additions_untouched']
               and u['tenant_links_untouched'] and u['core_unchanged'] and all(r['after_upgrade_invariants'].values()))
    s.close()
    return r


def vendor_packs():
    out = {n: vendor_pack(n) for n in COMPANIES}
    out['ok'] = all(v['ok'] for v in out.values())
    return out


# ------------------------------------------------------------------------------------------------ 8. ERP and HR import
def erp_hr_import():
    """Onboarding a company from its ERP and HR files (decision 52): synthetic files (tests/erp_hr_fixture.py), the
    builder's proposal, the database's reconciliation, the person's approval, the load, and the company read back
    to the cent and consolidated. Figures expected are worked out here from the files, not by the engine."""
    import uuid as _u
    from ulp import ai
    from tests import erp_hr_fixture as FX
    from decimal import Decimal as D
    out = {}
    folder = FX.write()
    src = ai.read_erp_hr(folder)
    s = Session(_u.uuid4())
    L = Loader(s)
    L.apply(dict(PACK, tenant='erp-onboard-' + str(s.tenant)[:8], principals=[{'name': 'Admin'}, {'name': 'Approver'},
                                                                          {'name': 'Assistant', 'kind': 'agent'}]), 'default'); s.commit()
    ADM, APR, AGENT = (s.one("select principal_id from ul.principal where tenant_id = ul.t() and display_name = %s", (n,)) for n in ('Admin', 'Approver', 'Assistant'))
    fp0 = catalog_fingerprint()
    t0 = time.time()
    built = ai.build_erp_hr_pack(src, PACK)
    pk = built['pack']
    out['builder'] = dict(seconds=round(time.time() - t0, 2), members={k: len(v) for k, v in pk['members'].items()}, links=len(pk['links']),
                          proposed_link_types=[x['code'] for x in pk['link_types']], flags=built['flags'],
                          accounts_placed={a: (m['default'], m['confidence']) for a, m in built['account_map'].items()},
                          names_imported=any('name' in (m.get('attrs') or {}) for m in pk['members'].get('Person', [])))
    # ---- the files are evidence: a person loads them, an agent cannot
    FILES = {n: f'{folder}/{f}' for n, f in (('companies', 'companies.csv'), ('coa', 'coa.csv'), ('cost_centres', 'cost_centres.csv'), ('tb', 'tb.csv'),
                                             ('rates', 'rates.csv'), ('roster', 'roster.csv'), ('payroll', 'payroll.csv'))}
    try:
        ai.load_source(s, AGENT, 'agent-made', FILES, kind='erp_hr'); s.commit(); agent_load = False
    except Exception as x:
        s.rollback(); agent_load = 'AI agent cannot load' in str(x)
    SRC, HASH = ai.load_source(s, ADM, 'ERP and HR extract (synthetic fixture)', FILES, kind='erp_hr')
    out['source'] = dict(agent_load_refused=agent_load,
                         fingerprint_matches_files=HASH == ai.source_hash(*[FILES[n] for n in ('companies', 'coa', 'cost_centres', 'tb', 'rates', 'roster', 'payroll')]))
    # ---- what the reconciliation must find, worked out here from the files
    cents = lambda x: int(D(x) * 100)
    led, pay = defaultdict(int), defaultdict(int)
    for t in src['tb']:
        if t['period'] != 'OPEN' and t['account'] in ('6000', '6010'):
            led[(t['period'], t['company'], t['cost_centre'])] += cents(t['debit']) - cents(t['credit'])
    for p in src['payroll']:
        pay[(p['period'], p['company'], p['cost_centre'])] += cents(p['gross_pay']) + cents(p['employer_costs'])
    want = sorted((k, led[k] - pay[k]) for k in set(led) | set(pay) if led[k] != pay[k])
    planted = sorted([((FX.BONUS[0], '200', FX.BONUS[1]), FX.BONUS[2])] + [((m, '400', '4200'), 1_850_000 + 222_000) for m in FX.MONTHS])
    t1 = time.time()
    rec = ai.db_reconcile(s, SRC, pk)
    got = sorted(((f['period'], f['company'], f['cost_centre']), f['difference']) for f in rec['findings'])
    n_summ = sum(1 for a in src['coa'] if a['summary'] == 'Y')
    n_keys = len({(t['period'], t['company']) for t in src['tb']})
    out['reconciliation'] = dict({k: v for k, v in rec.items() if k not in ('findings', 'sample')}, seconds=round(time.time() - t1, 2),
                                 payroll_findings=got, payroll_findings_are_the_planted_ones=got == want == planted,
                                 cells_expected=n_keys * (n_summ + 5), hr_cells_expected=4 * len(src['roster']))
    out['reconciliation']['ok'] = (rec['differences'] == 0 and rec['cells'] == n_keys * (n_summ + 5) and rec['hr_cells'] == 4 * len(src['roster'])
                                   and got == want == planted)
    # ---- wrong packs: the database must find each
    def wrong(fn):
        b = copy.deepcopy(pk); fn(b); r_ = ai.db_reconcile(s, SRC, b)
        return dict(differences=r_['differences'], cell_differences=r_['cell_differences'], mapping_errors=r_['mapping_errors'],
                    hr_differences=r_['hr_differences'], not_mapped=r_['export_cells_not_mapped'], sample=r_['sample'][:2])
    def sundry_as_revenue(b):
        for m in b['members']['Account']:
            if m['code'] == 'GL_6990':
                m.update(class_='x'); m['class'] = 'revenue'
        for l in b['links']:
            if l['type'] == 'account_rollup' and l['from'] == 'GL_6990':
                l['to'] = 'Revenue'
    W = out['wrong_packs'] = {
        'sundry placed under revenue': wrong(sundry_as_revenue),
        'personnel costs summary dropped': wrong(lambda b: b.update(links=[l for l in b['links'] if not (l['type'] == 'erp_account' and l['from'] == 'GLS_9510')])),
        'leaver kept in the position': wrong(lambda b: [l.pop('to_date') for l in b['links'] if l['type'] == 'person_position' and 'to_date' in l]),
        'Support UK left out': wrong(lambda b: b['members'].update(CostCentre=[m for m in b['members']['CostCentre'] if m['code'] != 'CC_4200'])),
        'UK owned 100% not 80%': wrong(lambda b: [l.update(weight='1') for l in b['links'] if l['type'] == 'ownership' and l['from'] == 'C400'])}
    W['all_detected'] = all(v['differences'] > 0 for k, v in W.items() if isinstance(v, dict))
    # ---- the proposal: the database recomputes at submission and approval; an agent cannot approve or apply
    GOOD = {k: v for k, v in rec.items() if k not in ('sample',)}
    body = dict(origin='erp_hr', source_id=SRC, source=HASH, pack=pk, flags=built['flags'], account_map=built['account_map'], reconciliation=GOOD)
    pr = out['proposal'] = {}
    bad = copy.deepcopy(pk); sundry_as_revenue(bad)
    bd, bw = ai.propose(s, AGENT, 'extension_pack', 'erp_import_wrong', dict(body, pack=bad), 'ERP import (wrong placement)', submit=False); s.commit()
    try:
        ai.event(s, bw, AGENT, 'submitted', 'submitted'); s.commit(); pr['wrong_forged_zero_submit_refused'] = False
    except Exception as x:
        s.rollback(); pr['wrong_forged_zero_submit_refused'] = 'does not reconcile' in str(x)
    gd, gw = ai.propose(s, AGENT, 'extension_pack', 'erp_import', body, 'ERP and HR import: companies, accounts, cost centres, workforce'); s.commit()
    pr['good_submitted'] = s.one("select status from ul.work_item where tenant_id = ul.t() and work_item_id = %s", (gw,)) == 'submitted'
    for who_, key, needle in ((AGENT, 'agent_approval_refused', 'AI agent cannot record approved'),):
        try:
            ai.event(s, gw, who_, 'approved', 'approved'); s.commit(); pr[key] = False
        except Exception as x:
            s.rollback(); pr[key] = needle in str(x)
    try:
        Loader(s, actor=AGENT).apply(pk, 'agent'); s.commit(); pr['agent_cannot_write_pack'] = False
    except Exception as x:
        s.rollback(); pr['agent_cannot_write_pack'] = 'AI agent cannot change' in str(x)
    ai.event(s, gw, APR, 'approved', 'approved'); s.commit()
    ai.activate(s, ADM, gd); s.commit()
    counts = ai.apply_pack(s, ADM, gd, gw); s.commit()
    pr['applied'] = {k: v for k, v in counts.items()}
    pr['core_unchanged'] = catalog_fingerprint() == fp0
    pr['ok'] = all(v for k, v in pr.items() if k not in ('applied',))
    # ---- the ledger loads and reads back to the cent
    n = ai.load_erp_tb(s, ADM, src, built['source_names'])
    e = Engine(s)
    sc = e.scenario['Actual']
    typ = {a['account']: a['type'] for a in src['coa']}
    bad_cells, cells = [], 0
    for k, m in enumerate(FX.MONTHS):
        p = e.pid[ai.erp_period(m)]
        tbv = defaultdict(int)
        for (en, a, f, cp, u, pid_, v) in e.local_tb(sc, p):
            tbv[(e.code[en], e.code[a])] += v
        exp = defaultdict(int)
        for t in src['tb']:
            if (t['period'] == 'OPEN' and typ[t['account']] in 'ALO') or (t['period'] != 'OPEN' and t['period'] <= m):
                exp[('C' + t['company'], 'GL_' + t['account'])] += cents(t['debit']) - cents(t['credit'])
        for key in set(exp) | {k_ for k_ in tbv if k_[1].startswith('GL_')}:
            cells += 1
            if exp.get(key, 0) != tbv.get(key, 0):
                bad_cells.append((m, key, exp.get(key, 0), tbv.get(key, 0)))
    out['load'] = dict(claims=n, cells=cells, differences=len(bad_cells), sample=bad_cells[:3])
    # ---- the company consolidates: the group node, NCI for the 80% UK subsidiary, invariants
    top = [x for x in e.members_of('Entity') if e.code[x] == 'G_C100'][0]
    p6 = e.pid['FY2026 P06']
    con = e.consolidate(sc, p6, top); cf = e.cash_flow(con)
    inv = verify(e, con, cf)
    nci = con['tb'].get(e.by_role['nci_equity'][0], 0)
    chk = [list(c) for c in s.q("select * from ul.run_checks(1, %s, null, %s, %s)", (e.pend[p6], sc, p6))]
    out['consolidation'] = dict(invariants=inv, nci_equity=nci, checks=sorted({f'{c[0]}:{c[1]}' for c in chk}),
                                payroll_check_finds_support_uk=any('payroll_has_positions' in ' '.join(map(str, c)) and 'CC_4200' in ' '.join(map(str, c)) for c in chk))
    out['ok'] = (out['source']['agent_load_refused'] and out['source']['fingerprint_matches_files'] and out['reconciliation']['ok']
                 and W['all_detected'] and pr['ok'] and not out['builder']['names_imported'] and out['load']['differences'] == 0
                 and all(inv.values()) and nci != 0 and out['consolidation']['payroll_check_finds_support_uk'])
    s.close()
    return out


RUN = {'erp_hr_import': erp_hr_import, 'vendor_packs': vendor_packs, 'ic_disputes': ic_disputes, 'merger': merger, 'records': records_all, 'proportionate': proportionate, 'multi_gaap': multi_gaap, 'plan_grain': plan_grain,
       'currency_change': currency_change, 'hyperinflation': hyperinflation, 'pillar_two': pillar_two, 'transfer_pricing': transfer_pricing,
       'price_volume_mix': price_volume_mix, 'emissions': emissions}

if __name__ == '__main__':
    which = sys.argv[1:] or list(RUN)
    for k in which:
        t0 = time.time()
        R[k] = RUN[k]()
        R[k]['seconds'] = round(time.time() - t0, 1)
        print(k, json.dumps(R[k], default=str))
    import os
    os.makedirs('results', exist_ok=True)
    for k in which:
        json.dump(R[k], open(f'results/t13_{k}.json', 'w'), indent=1, default=str)
    print('ALL OK' if all(R[k].get('ok') for k in which) else 'FAILED: ' + ', '.join(k for k in which if not R[k].get('ok')))
    sys.exit(0 if all(R[k].get('ok') for k in which) else 1)
