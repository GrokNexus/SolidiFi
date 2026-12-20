"""The flow-split read at scale: consolidation with every amount split by flow, the CTA split by flow and the cash
flow with its adjustments (CFA), all through the one engine (Engine.consolidate -> ulp.consolidation.evaluate,
Engine.cash_flow), on a group large enough to hurt.

The group: a USD top holding, five regional holdings (EUR, GBP, JPY, CAD, BRL), subsidiaries under each in mixed
currencies with NCI (60% to 100%) and one second-level subsidiary per region (multi-level NCI), intercompany trade,
dividends from subsidiaries with NCI, and one subsidiary acquired on 1 April with a frozen acquisition record
(80%, proportionate NCI). On top of the generator's year, an extension pack adds plain P&L and balance-sheet
accounts and set-based SQL posts balanced claims to them every month, so the number of trial-balance cells (the
grain the read works on, not the claim count) reaches the size of a real group.

Measured for December at each size: the trial-balance read from claims (ul.claim_tb) and from the maintained
totals (ul.tb_read), building the operator's inputs (Engine.group), the flow split (evaluate), the rounded
consolidation (Engine.consolidate), and the cash flow (Engine.cash_flow).

Checked exactly at each size:
  * the flow split sums, per node and account, to the operator's unsplit value (Fractions, every node)
  * the invariants every consolidation meets (common.verify): TB zero, CTA plug = -(opening + F_FX) to rounding,
    cash identity, balance sheet at closing rate recomputed from local balances, statements balance
  * the CTA split: CTA lines by flow sum to the CTA plug of each entity, no CTA on F_OPEN beyond the opening
  * the acquisition CFA: acquisitions_net_of_cash = -(consideration paid - cash acquired), recomputed from claims

python3 tests/t08_flow_scale.py [S|M|L ...]   -> results/t08_flow_scale.json
"""
import sys, os, json, time
sys.path.insert(0, __import__('os').environ.get('UL_ROOT', '.'))
from tests.common import *
from ulp.consolidation import evaluate, rows_for, template_of, ELIM
from tests.gen import Gen

SIZES = {  # subsidiaries per region, plain P&L accounts, plain balance-sheet accounts, claims per cell
    'S': (3, 60, 30, 2),
    'M': (8, 250, 100, 3),
    'L': (16, 600, 200, 3),
}
REG = [('EUR', 'EMEA'), ('GBP', 'UK'), ('JPY', 'APAC'), ('CAD', 'Canada'), ('BRL', 'LatAm')]
SUBCUR = ['USD', 'INR', 'SGD', 'EUR', 'GBP']
SHARES = [1, 0.8, 0.7, 1, 0.6, 0.9]


def outline(nsub):
    ents = [('HOLD', 'USD', None, 1, 'full', 'Corporate')]
    ic, div = [], []
    for r, (cur, seg) in enumerate(REG):
        h = f'R{r}'
        ents.append((h, cur, 'HOLD', 1, 'full', seg))
        subs = []
        for i in range(nsub):
            c = f'R{r}_S{i:02d}'
            ents.append((c, cur if i % 3 == 0 else SUBCUR[(r + i) % len(SUBCUR)], h, SHARES[(r + i) % len(SHARES)], 'full', seg))
            subs.append(c)
        sub2 = f'R{r}_X'                                  # second level: NCI at two levels
        ents.append((sub2, SUBCUR[r], subs[1], 0.75, 'full', seg))
        for i in range(len(subs) - 1):
            ic.append((subs[i], subs[i + 1]))
        ic.append((subs[0], f'R{(r + 1) % len(REG)}_S00'))
        div.append((subs[1], 2 + r, h, 1_000_000_00))
    ents.append(('ACQ', 'EUR', 'R0', 0.8, 'full', 'EMEA'))   # acquired 1 April
    return dict(entities=ents, locations={'W': ['L1', 'L2']}, ccs_per_entity=1, positions_per_cc=1, ic=ic, dividends=div,
                holding={'HOLD': True, **{f'R{r}': True for r in range(len(REG))}}, since={'ACQ': date(2026, 4, 1)})


def ext(npl, nbs):
    accs = [{'code': f'XPL_{i:04d}', 'class': 'revenue' if i % 3 == 0 else 'expense', 'cf': 'operating'} for i in range(npl)]
    cfs = ['operating', 'operating', 'investing', 'financing', 'non_cash']
    accs += [{'code': f'XBS_{i:04d}', 'class': 'asset' if i % 2 == 0 else 'liability', 'cf': cfs[i % len(cfs)]} for i in range(nbs)]
    return {'members': {'Account': accs}}


def bulk_claims(s, e, g, npl, nbs, rows):
    """Balanced claims, set-based: every entity, month and plain P&L account gets `rows` claims against a plain
    balance-sheet account; every plain balance-sheet pair gets an opening balance."""
    ents = [m for m in sorted(e.members_of('Entity'), key=e.code.get) if e.code[m] != 'HOLD' and not e.code[m].startswith('S_') and e.code[m] != 'TOTAL'
            and e.code[m] in g.cur and not (len(e.code[m]) == 2 and e.code[m][0] == 'R')]
    units = [[k for k, v in e.unit_code.items() if v == g.cur[e.code[m]]][0] for m in ents]
    pl = [e.acc[f'XPL_{i:04d}'] for i in range(npl)]
    bs = [e.acc[f'XBS_{i:04d}'] for i in range(nbs)]
    pids = [p[0] for p in g.per]
    sc = e.scenario['Actual']
    scls = s.one("select scenario_class from ul.scenario where tenant_id = ul.t() and scenario_id = %s", (sc,))
    tx = s.begin(g.actor, 'load', 'bulk plain claims')
    args = dict(sc=sc, scls=scls, fy=g.fy, tx=tx, model=g.model, mvt=e.flow['F_MVT'], opn=e.flow['F_OPEN'], org=e.origin['O_LEDGER'],
                ents=ents, units=units, pl=pl, bs=bs, pids=pids, rows=rows, nbs=nbs)
    t0 = time.time()
    s.q("""insert into ul.claim (tenant_id, scenario_class, fiscal_year, tx, application_id, model_id, scenario_id, period_id, entity_id,
                                account_id, flow_id, origin_id, unit_id, amount, kind)
           select ul.t(), %(scls)s, %(fy)s, %(tx)s, 1, %(model)s, %(sc)s, (%(pids)s::int[])[m], (%(ents)s::int[])[i],
                  case when side = 1 then (%(pl)s::int[])[k] else (%(bs)s::int[])[1 + (k - 1) %% %(nbs)s] end,
                  %(mvt)s, %(org)s, (%(units)s::int[])[i],
                  side * (case when k %% 3 = 1 then -1 else 1 end) * (abs(hashint4(i * 1000003 + m * 7919 + k * 31 + r)) %% 900000 + 10000),
                  'fact'
           from generate_series(1, array_length(%(ents)s::int[], 1)) i, generate_series(1, array_length(%(pids)s::int[], 1)) m,
                generate_series(1, array_length(%(pl)s::int[], 1)) k, generate_series(1, %(rows)s) r, (values (1), (-1)) v(side)""", args)
    s.q("""insert into ul.claim (tenant_id, scenario_class, fiscal_year, tx, application_id, model_id, scenario_id, period_id, entity_id,
                                account_id, flow_id, origin_id, unit_id, amount, kind)
           select ul.t(), %(scls)s, %(fy)s, %(tx)s, 1, %(model)s, %(sc)s, (%(pids)s::int[])[1], (%(ents)s::int[])[i],
                  (%(bs)s::int[])[2 * k - 1 + side_i], %(opn)s, %(org)s, (%(units)s::int[])[i],
                  (1 - 2 * side_i) * (abs(hashint4(i * 7 + k * 131)) %% 9000000 + 100000), 'fact'
           from generate_series(1, array_length(%(ents)s::int[], 1)) i, generate_series(1, %(nbs)s / 2) k, (values (0), (1)) v(side_i)""", args)
    s.commit()
    return round(time.time() - t0, 1), len(ents)


def run(size):
    nsub, npl, nbs, rows = SIZES[size]
    out = dict(size=size, subsidiaries_per_region=nsub, plain_pl_accounts=npl, plain_bs_accounts=nbs, claims_per_cell=rows)
    OUT = outline(nsub)
    t0 = time.time()
    s, e, _, core_same, L = build(f'flowscale{size}', OUT, extension=ext(npl, nbs), data=False)
    g = Gen(s, e, periods=12)
    g.make_rates({'USD': 1, 'EUR': '1.08', 'GBP': '1.27', 'JPY': '0.0067', 'CAD': '0.74', 'BRL': '0.19', 'INR': '0.012', 'SGD': '0.74'})
    s.commit()
    e = Engine(s); g.e = e
    g.run(OUT, plan=False); s.commit()
    e = Engine(s); g.e = e
    # the acquisition: consideration paid in April, then the record drafted from the claims and frozen
    sc = e.scenario['Actual']
    p3, p4, p12 = e.pid['FY2026 P03'], e.pid['FY2026 P04'], e.pid['FY2026 P12']
    acq, inv = node(e, 'ACQ'), node(e, 'R0')
    net = sum(v for en, a, f, cp, u, pid, v in e.local_tb(sc, p3) if en == acq and e.acls[a]['cls'] in ('asset', 'liability'))
    acq_cash = sum(v for en, a, f, cp, u, pid, v in e.local_tb(sc, p3) if en == acq and e.acls[a]['cf'] == 'cash')
    paid = int(F(net) * F(8, 10) * F(14, 10)) // 100 * 100   # R0 is EUR too: 40% over its share of net assets
    g.jrn('R0', p4, ('Investment', {'cp': 'IC_ACQ'}), 'Debt', paid)
    g.flush(); s.commit()
    e = Engine(s)
    b, l = e.draft_record('acquisition', sc, acq, inv, date(2026, 4, 1))
    adm = s.one("select principal_id from ul.principal where tenant_id = ul.t() and display_name = 'Admin'")
    apr = s.one("select principal_id from ul.principal where tenant_id = ul.t() and display_name = 'Approver'")
    s.one("select ul.record_create('acquisition', 1, %s, %s, %s, %s, %s, %s, %s, %s)", (sc, acq, inv, date(2026, 4, 1), json.dumps(b), json.dumps(l), adm, apr))
    s.commit()
    out['bulk_load_s'], out['entities_with_plain_claims'] = bulk_claims(s, e, g, npl, nbs, rows)
    s.q("select ul.tb_merge()"); s.commit()
    out['build_s'] = round(time.time() - t0, 1)
    out['claims'] = s.one("select count(*) from ul.claim where tenant_id = ul.t()")
    out['entities'] = len(OUT['entities'])
    e = Engine(s)
    top = node(e, 'TOTAL')
    T = {}
    # 1. trial balance: from claims (what the engine reads) and from the maintained totals
    t1 = time.time(); rows_tb = e.local_tb(sc, p12); T['tb_from_claims_before_analyze_s'] = round(time.time() - t1, 3)
    from ulp.db import connect
    with connect('postgres', autocommit=True) as c_:       # what a load job does after a bulk load: refresh planner statistics
        c_.execute('analyze ul.claim'); c_.execute('analyze ul.tb_total')
    t1 = time.time(); rows_tb = e.local_tb(sc, p12); T['tb_from_claims_s'] = round(time.time() - t1, 3)
    t1 = time.time(); n_tot = 0
    for p in g.per:
        n_tot += len(s.q("select * from ul.tb_read(%s, %s)", (sc, p[0])))
    T['tb_from_totals_12_months_s'] = round(time.time() - t1, 3)
    out['tb_rows_through_december'] = len(rows_tb)
    # the engine's trial balance (ul.claim_tb, from the maintained totals) against a scan of the claims themselves
    t1 = time.time()
    s.q("select set_config('ul.clearance', 'restricted', false)")
    scan = s.q("""select c.entity_id, c.account_id, c.flow_id, coalesce(c.counterparty_id, 0), c.unit_id::int, c.period_id, sum(c.amount)
        from ul.claim c join ul.period p on p.tenant_id = c.tenant_id and p.period_id = c.period_id
        join ul.account_class a on a.tenant_id = c.tenant_id and a.account_id = c.account_id and a.tx_to is null
        where c.tenant_id = ul.t() and c.scenario_id = %s and c.workspace_id is null and p.starts <= %s
          and (a.statement_class not in ('revenue','expense') or p.fiscal_year = %s) and a.statement_class <> 'statistical'
          and not exists (select 1 from ul.claim_retraction r where r.tenant_id = c.tenant_id and r.scenario_class = c.scenario_class
                          and r.fiscal_year = c.fiscal_year and r.claim_id = c.claim_id)
        group by 1, 2, 3, 4, 5, 6 having sum(c.amount) <> 0""", (sc, e.pend[p12].replace(day=1), g.fy))
    s.q("select set_config('ul.clearance', 'internal', false)"); s.commit()
    T['tb_scan_of_claims_s'] = round(time.time() - t1, 3)
    a_ = sorted((r[0], r[1], r[2], r[3], r[4], r[5], int(r[6])) for r in scan)
    b_ = sorted((r[0], r[1], r[2], r[3] or 0, r[4], r[5], int(r[6])) for r in rows_tb)
    out['tb_totals_equal_claim_scan'] = dict(rows=len(a_), equal=a_ == b_)
    # 2. the operator's inputs, the flow split, the rounded read, the cash flow
    t1 = time.time(); G, cells, ctx = e.group(sc, p12); T['group_s'] = round(time.time() - t1, 3)
    out['tb_cells'] = len(cells)
    P = ctx['P']
    fopen, facq = e.flow['F_OPEN'], e.flow['F_ACQ']

    def flow_rate(x, cp, f):
        if f == fopen or cp == 0:
            return G.rc(x, 0)
        return G.rc(x, cp - 1) if f == facq else G.ra(x, cp)
    t1 = time.time(); X, kinds = evaluate(G, cells, P, lambda tag: e.flow[tag], flow_rate); T['flow_split_s'] = round(time.time() - t1, 3)
    out['flow_split_cells_out'] = len(X)
    # decision 85: the product is one DuckDB join; the same product with the amounts split into 17-bit limbs (the path
    # taken when a 128-bit sum could overflow) and from a plain dict of cells (how tests and the variance walk call it)
    # must give the same Fractions, exactly
    norm = lambda K: {k: sorted(v, key=str) for k, v in K.items()}
    Xl, kl = evaluate(G, cells, P, lambda tag: e.flow[tag], flow_rate, limb_bits=17)
    t1 = time.time(); Xd, kd = evaluate(G, dict(cells.items()), P, lambda tag: e.flow[tag], flow_rate); T['flow_split_from_dict_s'] = round(time.time() - t1, 3)
    nz = lambda D: {k: v for k, v in D.items() if v}
    out['product_paths_equal'] = dict(limbs=nz(Xl) == nz(X) and norm(kl) == norm(kinds), dict_input=nz(Xd) == nz(X) and norm(kd) == norm(kinds))
    t1 = time.time(); con = e.consolidate(sc, p12, top); T['consolidate_total_s'] = round(time.time() - t1, 3)
    t1 = time.time(); cf = e.cash_flow(con); T['cash_flow_s'] = round(time.time() - t1, 3)
    T['read_with_cash_flow_s'] = round(T['consolidate_total_s'] + T['cash_flow_s'], 3)
    out['timings'] = T
    # ---- exact checks
    # (a) the flow split sums to the operator's unsplit value, per node (rolled up) and account
    split = defaultdict(F)
    for (n, a, f, k), v in X.items():
        for anc in G.ancestors(n):
            split[(anc, a)] += v
    unsplit = defaultdict(F)
    cache = {}
    for (x, a, q, cp, f, key), amt in cells.items():
        if not amt:
            continue
        ta = template_of(G, a)
        ck = (x, ta, q, cp)
        rr = cache.get(ck)
        if rr is None:
            tmp = []
            rows_for(G, x, ta, q, cp, P, tmp)
            acc = defaultdict(F)
            for nn, o, c, kind, fl in tmp:
                acc[(nn, o)] += c
            rr = cache[ck] = [(nn, o, c) for (nn, o), c in acc.items() if c]
        for nn, o, c in rr:
            oo = a if o == -999 else o
            for anc in G.ancestors(nn):
                unsplit[(anc, oo)] += c * amt
    keys = {k for k, v in split.items() if v} | {k for k, v in unsplit.items() if v}
    bad = [k for k in keys if split.get(k, F(0)) != unsplit.get(k, F(0))]
    out['split_vs_unsplit'] = dict(node_accounts=len(keys), exact_mismatches=len(bad))
    # (b) invariants
    out['invariants'] = verify(e, con, cf)
    # (c) the CTA split: lines on the CTA account by flow sum to each entity's plug; CTA by flow is reported
    cta = G.out['cta']
    by_flow = defaultdict(int)
    per_ent = defaultdict(int)
    for (n, a, f), v in con['lines'].items():
        if a == cta and n != 'elim':
            by_flow[e.flow_code[f]] += v
            per_ent[n] += v
    out['cta_by_flow'] = dict(by_flow)
    out['cta_split_equals_plug'] = all(per_ent[n] == v[0] + sum(vv for (nn, aa, ff), vv in con['lines'].items()
                                                              if nn == n and aa == cta and e.flow_code[ff] == 'F_DISP')
                                       for n, v in con['cta_check'].items() if n != 'elim')
    # (d) the acquisition CFA, recomputed from the claims: consideration paid less the cash the subsidiary brought
    want = -(int(rnd(F(paid) * G.ra(inv, 4))) - int(rnd(F(acq_cash) * G.rc(acq, 3))))
    # each translated line is rounded on its own, so the CFA (a sum of rounded F_ACQ lines) may differ from the
    # rounded total by at most half a unit per line
    n_acq = sum(1 for (n, a, f), v in con['lines'].items() if e.flow_code.get(f) == 'F_ACQ' and v)
    out['acquisition_cfa'] = dict(engine=cf.get('acquisitions_net_of_cash'), expected_from_claims=want,
                                  difference=cf.get('acquisitions_net_of_cash', 0) - want,
                                  f_acq_lines=n_acq, rounding_bound=(n_acq + 1) // 2)
    out['cash_flow'] = {k: v for k, v in cf.items() if not k.startswith('_')}
    out['core_unchanged'] = core_same
    out['pass'] = (out['tb_totals_equal_claim_scan']['equal'] and all(out['product_paths_equal'].values()) and not bad and all(out['invariants'].values()) and out['cta_split_equals_plug']
                   and abs(out['acquisition_cfa']['difference']) <= out['acquisition_cfa']['rounding_bound'] and core_same)
    s.close()
    return out


if __name__ == '__main__':
    res = {}
    for size in (sys.argv[1:] or ['S']):
        res[size] = run(size)
        print(json.dumps(res[size], indent=1, default=str), flush=True)
    os.makedirs(os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), 'results'), exist_ok=True)
    path = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), 'results', 't08_flow_scale.json')
    old = json.load(open(path)) if os.path.exists(path) else {}
    old.update(res)
    # the file keeps every size's last run; its verdict is this run's sizes
    old['last_run'], old['pass'] = list(res), all(r['pass'] for r in res.values())
    json.dump(old, open(path, 'w'), indent=1, default=str)
    print('PASS' if old['pass'] else 'FAIL ' + ', '.join(z for z, r in res.items() if not r['pass']), flush=True)
    sys.exit(0 if old['pass'] else 1)
