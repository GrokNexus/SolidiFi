"""Decisions 75 to 84: the capability gaps of the 12-subsystem review, each tested.
  A  cross-model contracts: five models (Workforce, Revenue, Opex, Capex, CashFlow) as one application on the
     default model and the four companies; every cell against figures worked out here; reconciliation; breaks refuse
     approval; a model reads another only through a contract
  B  the rule language: compile errors with line and column, types, dimensions, model scope, the database's own
     check, the rule graph, the cell trace, dependency analysis, the Essbase builder's rules compiled
  C  goal seeking: solve a driver for a target, through the same calculation, as a proposal approved by a person
  D  rolling forecast: the horizon rolls as each month closes; actuals replace the forecast; reads across fiscal years
  E  staging and transformation: file row to claim, every step recorded, control totals per step
  F  promotion: dev to test to prod with a diff, an approval and a reconcile check
  G  certified publication: snapshot, sign-off and export reconciled as one flow
  H  small items: percentage variance, close status, go-live checks
  I  grids: definitions, a pivoted, sorted, filtered and paged query, write-back through a form
Every expected outcome is written here, not read back from what is tested.

Run: PGDATABASE=lm python3 tests/t18_capability_gaps.py [A B C ...]"""
import sys, os, json, uuid, time, hashlib, math
from datetime import date
from fractions import Fraction as Fr
from collections import defaultdict
sys.path.insert(0, __import__('os').environ.get('UL_ROOT', '.'))
from tests.common import *
from tests.t01_dayone import OUT
from tests.companies import COMPANIES
from ulp.db import connect, Session
from ulp.pack import Loader
from packs.default import PACK
from ulp.rules import Calc, Catalog, compile_source, CompileError, trace_text, goal_seek, cache_views

RESULTS = 'results'
PLAN_MONTHS = [f'FY2026 P{m:02d}' for m in range(1, 13)] + [f'FY2027 P{m:02d}' for m in range(1, 4)]


def ok(d):
    if isinstance(d, dict):
        if 'refused' in d and isinstance(d['refused'], bool):
            return d['refused']
        return all(ok(v) for k, v in d.items() if not str(k).startswith('_'))
    if isinstance(d, list):
        return all(ok(v) for v in d)
    return d is not False


def refused(s, fn, needle):
    assert needle and needle.strip(), 'a refusal check names the message it expects (P0.9: an empty one passes on any error)'
    try:
        fn()
        s.rollback()
        return dict(refused=False, expected=needle)
    except Exception as x:
        s.rollback()
        m = str(x).split('\n')[0]
        return dict(refused=needle.lower() in m.lower(), message=m)


def rhe(x):
    """Round half to even, written here on its own (not the engine's)."""
    x = Fr(x)
    f = math.floor(x)
    d = x - f
    return f + (1 if d > Fr(1, 2) or (d == Fr(1, 2) and f % 2 == 1) else 0)


def lr_split(total, weights):
    """Largest remainder, ties to the earlier part, written here on its own."""
    exact = [Fr(total) * Fr(w) for w in weights]
    base = [math.floor(x) for x in exact]
    short = rhe(sum(exact)) - sum(base)
    order = sorted(range(len(exact)), key=lambda i: (-(exact[i] - base[i]), i))
    for i in order[:short]:
        base[i] += 1
    return base


class Writer:
    """The platform service writing plan claims for a model (the loader, a bulk load)."""

    def __init__(self, s, e):
        self.s, self.e = s, e
        self.actor = s.one("select principal_id from ul.principal where tenant_id = ul.t() and display_name = 'Admin'")
        self.cls = dict(s.q("select scenario_id, scenario_class from ul.scenario where tenant_id = ul.t()"))
        self.fy = dict(s.q("select period_id, fiscal_year from ul.period where tenant_id = ul.t()"))
        self.model = dict(s.q("select code, model_id from ul.model where tenant_id = ul.t()"))
        self.slot = dict(s.q("select code, 'd' || slot from ul.dim where tenant_id = ul.t() and slot is not null"))
        self.dimid = dict(s.q("select code, dim_id from ul.dim where tenant_id = ul.t()"))
        self.unit = dict(s.q("select code, unit_id from ul.unit where tenant_id = ul.t()"))
        self.mid = {}
        self.rows = []

    def m(self, dim, code):
        if (dim, code) not in self.mid:
            self.mid[dim, code] = self.s.one("select member_id from ul.member where tenant_id = ul.t() and dim_id = %s and code = %s", (self.dimid[dim], code))
        return self.mid[dim, code]

    def add(self, model, scen, per, ent, acc, amt, unit, dims=None, kind='input', ws=None):
        sc = self.e.scenario[scen]
        pid = self.e.pid[per]
        d = {f'd{i}': None for i in range(1, 11)}
        for k, v in (dims or {}).items():
            d[self.slot[k]] = self.m(k, v)
        self.rows.append(dict(c=self.cls[sc], fy=self.fy[pid], mo=self.model[model], sc=sc, p=pid, e=self.m('Entity', ent), a=self.m('Account', acc),
                              f=self.e.flow['F_MVT'], o=self.e.origin['O_LEDGER'], u=self.unit[unit] if isinstance(unit, str) else unit, amt=amt, k=kind,
                              ws=ws, **d))

    def flush(self, label='plan'):
        if not self.rows:
            return None
        tx = self.s.begin(self.actor, 'load', label + str(uuid.uuid4()))
        self.s.q("""insert into ul.claim (tenant_id, scenario_class, fiscal_year, tx, application_id, model_id, scenario_id, period_id, entity_id,
                    account_id, flow_id, origin_id, d1, d2, d3, d4, d5, d6, d7, d8, d9, d10, unit_id, amount, kind, workspace_id)
                    select ul.t(), r.c, r.fy, %s, 1, r.mo, r.sc, r.p, r.e, r.a, r.f, r.o, r.d1, r.d2, r.d3, r.d4, r.d5, r.d6, r.d7, r.d8, r.d9, r.d10,
                           r.u, r.amt, r.k, r.ws
                    from jsonb_to_recordset(%s) r(c text, fy smallint, mo int, sc int, p int, e int, a int, f int, o int, d1 int, d2 int, d3 int,
                         d4 int, d5 int, d6 int, d7 int, d8 int, d9 int, d10 int, u int, amt bigint, k text, ws uuid)""", (tx, json.dumps(self.rows)))
        self.rows = []
        self.s.commit()
        return tx


# ================================================================================================ A. contracts
def plan_data(s, e, seed=7, months=PLAN_MONTHS, scen='Plan'):
    """Plan inputs for the five models from the company's own master data, and the expected value of every cell
    the calculation should produce, worked out here with its own rounding and split."""
    import random
    r = random.Random(seed)
    W = Writer(s, e)
    cur = {e.code[m]: e.unit_code[u] for m, u in e.entity_currency().items()}
    scale = dict(s.q("select code, scale from ul.unit where tenant_id = ul.t()"))
    date0 = e.pend[e.pid[months[0]]]
    L = e.links(date0)
    tcode = e.ltype_code
    cc_ent = {e.code[f]: e.code[t] for lt, f, q, t, p, w, pr, st in L if tcode[lt] == 'cc_entity'}
    pos_cc = defaultdict(list)
    for lt, f, q, t, p, w, pr, st in L:
        if tcode[lt] == 'position_cc':
            pos_cc[e.code[f]].append((e.code[t], Fr(w)))
    hier = {lt for lt, code, sem, fd, td, w in e.ltypes if sem == 'hierarchy'}
    parents = {t for lt, f, q, t, p, w, pr, st in L if lt in hier}
    prod_dim = e.dim_by_code['Product']
    products = sorted(e.code[m] for m in e.members_of('Product') if m not in parents)
    ents = sorted({en for en in cc_ent.values() if en in cur})
    X = defaultdict(int)     # (model, account, entity, frozenset(dims), period) -> expected amount
    src = dict(sal=defaultdict(int), ben=defaultdict(int), rev=[], ppe=[], sup=[])
    rate = {}
    for en in ents:
        rate[en] = r.choice([180000, 220000, 235000, 300000])          # 18%, 22%, 23.5%, 30% at PCT scale 4
        for per in months:
            W.add('Workforce', scen, per, en, 'Benefit_Rate', rate[en], 'PCT')
    positions = sorted(p for p, ccs in pos_cc.items() if len(ccs) == 1 and ccs[0][1] == 1 and cc_ent.get(ccs[0][0]) in rate)
    for pos in positions[:60]:
        cc = pos_cc[pos][0][0]
        en = cc_ent[cc]
        sc_ = scale[cur[en]]
        hc = r.choice([100, 100, 150, 50])                              # 1, 1.5 or 0.5 heads at EA scale 2
        sal = r.randint(4000, 15000) * 10 ** sc_ + r.randint(0, 99) * (10 ** sc_ // 100 if sc_ >= 2 else 0)
        for per in months:
            W.add('Workforce', scen, per, en, 'Headcount', hc, 'EA', {'CostCentre': cc, 'Position': pos})
            W.add('Workforce', scen, per, en, 'Avg_Salary', sal, cur[en], {'CostCentre': cc, 'Position': pos})
            a = rhe(Fr(hc, 100) * sal)
            b = rhe(Fr(a) * Fr(rate[en], 10 ** 6))
            X[('Workforce', 'Salaries', en, frozenset({('CostCentre', cc), ('Position', pos)}), per)] += a
            X[('Workforce', 'Benefits', en, frozenset({('CostCentre', cc), ('Position', pos)}), per)] += b
            X[('Opex', 'Salaries', en, frozenset({('CostCentre', cc)}), per)] += a
            X[('Opex', 'Benefits', en, frozenset({('CostCentre', cc)}), per)] += b
            src['sal'][(en, per)] += a + b
    for cc, en in cc_ent.items():
        if en not in rate:
            continue
        sc_ = scale[cur[en]]
        for per in months:
            for acc in ('Rent', 'Other_Opex'):
                v = r.randint(500, 9000) * 10 ** sc_
                W.add('Opex', scen, per, en, acc, v, cur[en], {'CostCentre': cc})
                src['sup'].append((en, per, v))
    for en in ents:
        sc_ = scale[cur[en]]
        for prod in products[:3]:
            price = r.randint(20, 900) * 10 ** sc_ + (r.randint(0, 99) * 10 ** (sc_ - 2) if sc_ >= 2 else 0)
            for per in months:
                units = r.randint(10, 5000) * 100 + r.choice([0, 25, 50])
                W.add('Revenue', scen, per, en, 'Units_Sold', units, 'EA', {'Product': prod})
                W.add('Revenue', scen, per, en, 'Price_Per_Unit', price, cur[en], {'Product': prod})
                rev = -rhe(Fr(units, 100) * price)
                X[('Revenue', 'Revenue', en, frozenset({('Product', prod)}), per)] += rev
                src['rev'].append((en, per, rev))
        for j, prj in enumerate(sorted(e.code[m] for m in e.members_of('Project') if e.code[m].startswith('PRJ_' + en + '_'))):
            for per in months[j::5]:
                v = r.randint(10_000, 900_000) * 10 ** sc_ + r.randint(1, 35)
                W.add('Capex', scen, per, en, 'PPE', v, cur[en], {'Project': prj})
                src['ppe'].append((en, per, v))
    W.flush()
    plist = [p[1] for p in e.periods]
    idx = {p: i for i, p in enumerate(plist)}
    after = 0

    def put(key, i, v):
        nonlocal after
        if i >= len(plist):
            after += v
            return
        X[key[:4] + (plist[i],)] += v
    for (en, per), v in src['sal'].items():
        X[('CashFlow', 'CF_Payroll_Paid', en, frozenset(), per)] += -v
    for en, per, v in src['sup']:
        put(('CashFlow', 'CF_Supplier_Paid', en, frozenset()), idx[per] + 1, -v)
    for en, per, v in src['ppe']:
        X[('CashFlow', 'CF_Capex_Paid', en, frozenset(), per)] += -v
        for k, part in enumerate(lr_split(v, [Fr(1, 36)] * 36)):
            put(('Opex', 'Depreciation', en, frozenset()), idx[per] + 1 + k, part)
    for en, per, v in src['rev']:
        for lag, part in zip((1, 2), lr_split(-v, [Fr(3, 5), Fr(2, 5)])):
            put(('CashFlow', 'CF_Receipts', en, frozenset()), idx[per] + lag, part)
    net = defaultdict(int)
    for k, v in list(X.items()):
        if k[0] == 'CashFlow' and k[1] != 'CF_Net':
            net[(k[2], k[4])] += v
    for (en, per), v in net.items():
        X[('CashFlow', 'CF_Net', en, frozenset(), per)] = v
    return X, dict(positions=len(positions[:60]), entities=len(ents), products=len(products[:3]), ppe=len(src['ppe']), after_window=after)


def opex_actuals(s, e, g, months=tuple(f'FY2026 P{m:02d}' for m in range(1, 7)), accounts=('Rent', 'Travel_Expense', 'Other_Opex')):
    """Actuals for the planned opex accounts, booked the way actuals arrive (a load of two-line journals against
    Payables), on one of each entity's own cost centres, so that an actual-against-plan grid has rows with both
    sides. Added 2026-12-22: since decision 92 a missing side is blank, not 0, so the variance checks need real
    overlap; before it every row counted as having both sides. Amounts are made up and differ by month and account."""
    L = e.links(e.pend[e.pid[months[0]]])
    tcode = e.ltype_code
    home = {}
    for lt, f, q, t, p, w, pr, st in L:
        if tcode[lt] == 'cc_entity':
            home.setdefault(e.code[t], set()).add(e.code[f])
    g.e = e
    n = 0
    for en in sorted(home):
        if en not in g.cur:
            continue
        cc = sorted(home[en])[0]
        for i, per in enumerate(months):
            for k, acc in enumerate(accounts):
                g.jrn(en, e.pid[per], (acc, {'dims': {'CostCentre': cc}}), 'Payables', (1000 + 37 * i + 11 * k) * 100)
                n += 1
    g.flush()
    s.commit()
    return n


def compare(c, X):
    """Every expected cell against the calculation, and every calculated cell of the five models against the expected."""
    got = {}
    for m, a, k, pid, amt, how in c.rows():
        if m not in ('Workforce', 'Revenue', 'Opex', 'Capex', 'CashFlow') or how in ('claims',):
            continue
        cell = frozenset((d, v) for d, v in c._cell_text(k).items() if d != "Entity")
        got[(m, a, c.e.code[k[0]], cell, c.e.periods[c.pidx[pid]][1])] = amt
    exp = {k: v for k, v in X.items()}
    diff = [(str(k), exp.get(k), got.get(k)) for k in set(exp) | set(got) if exp.get(k) != got.get(k)]
    return dict(cells=len(exp), calculated=len(got), different=len(diff), first_differences=diff[:5])


def add_projects(s, e):
    """Two projects per entity that books cost centres (test master data, what a company's own projects would be)."""
    ents = sorted({e.code[t] for lt, f, q, t, p, w, pr, st in e.links(date(2026, 1, 31)) if e.ltype_code[lt] == 'cc_entity'})
    L = Loader(s, actor=s.one("select principal_id from ul.principal where tenant_id = ul.t() and display_name = 'Admin'"))
    L.app = 1
    L.apply({'members': {'Project': [f'PRJ_{en}_{i}' for en in ents for i in (1, 2)]}}, 'projects')
    s.commit()


def five_models(name, s, e):
    R = {}
    add_projects(s, e)
    e = Engine(s)
    t0 = time.time()
    X, n = plan_data(s, e)
    R['data'] = n
    t1 = time.time()
    c = Calc(e, 'Plan')
    t2 = time.time()
    R['seconds'] = dict(write=round(t1 - t0, 2), calculate=round(t2 - t1, 2))
    R['cells'] = compare(c, X)
    R['every_cell_exact'] = R['cells']['different'] == 0 and R['cells']['cells'] > 0
    R['contracts'] = {k: {kk: vv for kk, vv in v.items() if kk != 'unplaced_cells'} for k, v in c.recon.items()}
    R['all_contracts_reconcile'] = all(v['ok'] for v in c.recon.values()) and len(c.recon) == 6
    R['depreciation_after_window'] = c.recon['capex_to_opex']['after_window'] == n['after_window'] if n['ppe'] else True
    # one application: each model's totals tie to the next through its contract
    tot = lambda m, a: c.total(m, a)
    R['workforce_equals_opex_pay'] = tot('Workforce', 'Salaries') == tot('Opex', 'Salaries') and tot('Workforce', 'Benefits') == tot('Opex', 'Benefits')
    R['payroll_cash_equals_pay'] = tot('CashFlow', 'CF_Payroll_Paid') == -(tot('Opex', 'Salaries') + tot('Opex', 'Benefits'))
    R['capex_cash_equals_spend'] = tot('CashFlow', 'CF_Capex_Paid') == -tot('Capex', 'PPE')
    # the database orders the same definitions the same way: every edge it has, the calculation respects
    order = {code: i for i, code in enumerate(c.order)}
    db = s.q("select from_code, to_code from ul.rule_graph(1) where source = 'reads cell'")
    R['db_rule_graph_edges'] = len(db)
    R['calculation_follows_db_graph'] = len(db) >= 6 and all(order[a] > order[b] for a, b in db)
    R['no_breaks'] = not s.q("select * from ul.contract_breaks(%s)", (e.scenario['Plan'],))
    R['ok'] = ok(R)
    return R, c, X


def contracts_default():
    R = {}
    s, e, g, same, L = build('five', OUT, clearance='restricted')
    R['core_unchanged'] = same
    r, c, X = five_models('default', s, e)
    R.update(r)
    e = Engine(s)
    W = Writer(s, e)
    P = {n: s.one("select principal_id from ul.principal where tenant_id = ul.t() and display_name = %s", (n,)) for n in ('Admin', 'Approver')}
    # a model holds what it declares: typing into a received or calculated account is refused, an override is not
    cc = s.one("""select m.code from ul.link l join ul.member m on m.tenant_id = l.tenant_id and m.member_id = l.from_member_id
                  where l.tenant_id = ul.t() and l.link_type_id = ul.lt(1, 'cc_entity') and l.to_member_id = (select member_id from ul.member
                  where tenant_id = ul.t() and code = 'OpsUS') order by 1 limit 1""")
    pos = s.one("""select m.code from ul.link l join ul.member m on m.tenant_id = l.tenant_id and m.member_id = l.from_member_id
                   where l.tenant_id = ul.t() and l.link_type_id = ul.lt(1, 'position_cc') and l.to_member_id = (select member_id from ul.member
                   where tenant_id = ul.t() and code = %s) order by 1 limit 1""", (cc,))

    def write(model, acc, kind='input', dims=None, amt=100_00):
        W.add(model, 'Plan', 'FY2026 P05', 'OpsUS', acc, amt, 'USD', dims or {'CostCentre': cc}, kind)
        try:
            W.flush()
        finally:
            W.rows = []
    R['opex_salaries_typed_refused'] = refused(s, lambda: write('Opex', 'Salaries'), 'holds account Salaries as receives')
    R['benefits_typed_refused'] = refused(s, lambda: write('Workforce', 'Benefits', dims={'CostCentre': cc, 'Position': pos}), 'as calc')
    R['revenue_in_opex_refused'] = refused(s, lambda: write('Opex', 'Revenue'), 'holds account Revenue as nothing')
    before = c.value('Workforce', 'Benefits', {'Entity': 'OpsUS', 'CostCentre': cc, 'Position': pos}, 'FY2026 P05')
    write('Workforce', 'Benefits', 'override', {'CostCentre': cc, 'Position': pos}, amt=123_45)
    c2 = Calc(Engine(s), 'Plan')
    R['override_replaces_one_cell'] = dict(before=before, after=c2.value('Workforce', 'Benefits', {'Entity': 'OpsUS', 'CostCentre': cc, 'Position': pos}, 'FY2026 P05'))
    R['override_replaces_one_cell']['ok'] = R['override_replaces_one_cell']['after'] == 123_45 and before is not None and before != 123_45
    opex_b = lambda cx: cx.value('Opex', 'Benefits', {'Entity': 'OpsUS', 'CostCentre': cc}, 'FY2026 P05')
    R['override_flows_through_contract'] = opex_b(c2) - opex_b(c) == 123_45 - before
    # a break: a position's cost centre link ended while it still has plan claims. The calculation reports the amount it
    # could not place; the database lists the break; an approval that pins the contract is refused
    s.q("""update ul.link set tx_to = (select ul.begin_commit(%s, 'structure', '\\x01')) where tenant_id = ul.t() and link_type_id = ul.lt(1, 'position_cc')
           and from_member_id = (select member_id from ul.member where tenant_id = ul.t() and code = %s) and tx_to is null""", (P['Admin'], pos))
    s.commit()
    c3 = Calc(Engine(s), 'Plan')
    rec = c3.recon['wf_to_opex']
    br = s.q("select contract, break, member, period from ul.contract_breaks(%s)", (e.scenario['Plan'],))
    R['break'] = dict(unplaced=rec['unplaced'], reconciles=rec['reconciles'], marked_broken=not rec['ok'], db_breaks=len(br),
                      db_names_position=all(b[2] == pos and b[0] == 'wf_to_opex' and b[1] == 'unmapped' for b in br))
    exp_unplaced = sum(v for k, v in X.items() if k[0] == 'Workforce' and k[1] in ('Salaries', 'Benefits') and ('Position', pos) in k[3]) + (123_45 - before)
    R['break']['ok'] = (rec['unplaced'] == exp_unplaced and rec['reconciles'] and not rec['ok'] and len(br) == len(PLAN_MONTHS)
                        and R['break']['db_names_position'])
    # approval: a plan snapshot must pin every rule and contract in force; its publication is refused while a contract breaks
    R['approval'] = approval_flow(s, e, P, pos)
    R['ok'] = ok(R)
    return R


def seal(s):
    s.commit()                      # the sealer waits for every transaction open at its mark, this session's included
    pg = connect('postgres', autocommit=True)
    c = pg.cursor()
    c.execute("select * from ul.seal_mark()")
    h, x = c.fetchone()
    for _ in range(50):
        c.execute("select ul.seal_advance(%s, %s)", (h, x))
        if c.fetchone()[0] != -1:
            break
        time.sleep(0.2)
    pg.close()


def rule_set(s, actor, code, missing=()):
    """A rule set pinning every active rule and contract except the codes in missing."""
    tx = s.one("select ul.begin_commit(%s, 'config', %s)", (actor, hashlib.sha256(code.encode()).digest()))
    rs = s.one("""insert into ul.definition (tenant_id, definition_id, kind, code, version, status, owner, application_id, schema_version, body, tx_from)
                  values (ul.t(), gen_random_uuid(), 'rule_set', %s, 1, 'draft', 'tenant', 1, 1, '{}', %s) returning definition_id""", (code, tx))
    ids = s.q("""select definition_id from ul.definition where tenant_id = ul.t() and application_id = 1 and status = 'active' and tx_to is null
                 and kind in ('rule', 'model_contract') and body ? 'compiled' and not code = any(%s) order by kind, code""", (list(missing),))
    for i, (d,) in enumerate(ids):
        s.q("insert into ul.definition_ref (tenant_id, definition_id, path, ref_role, to_definition_id) values (ul.t(), %s, %s, 'pins', %s)", (rs, f'$.pins[{i}]', d))
    s.q("update ul.definition set status = 'active', activated_tx = %s where tenant_id = ul.t() and definition_id = %s", (tx, rs))
    s.commit()
    return rs, tx


def snapshot(s, e, actor, rs, scen='Plan', model='Plan'):
    seal(s)
    sealed = s.one("select sealed_tx from ul.tenant where tenant_id = ul.t()")
    tx = s.one("select ul.begin_commit(%s, 'config', '\\x03')", (actor,))
    sid = s.one("""insert into ul.snapshot (tenant_id, snapshot_id, application_id, model_id, scenario_id, purpose, period_from_id, period_to_id, scope,
                     as_of_tx, rule_set_id, rule_set_hash, engine_version, engine_hash, kernel_version, encoding_version, structure_basis, requested_by, created_tx)
                   values (ul.t(), gen_random_uuid(), 1, (select model_id from ul.model where tenant_id = ul.t() and code = %s), %s, 'plan_version', %s, %s, '{}',
                           %s, %s, ul.rule_set_hash(%s), 'ulp', '\\x00', 'k1', 1, 'as_was', %s, %s) returning snapshot_id""",
                (model, e.scenario[scen], e.pid[PLAN_MONTHS[0]], e.pid[PLAN_MONTHS[-1]], sealed, rs, rs, actor, tx))
    s.commit()
    return sid


def approval_flow(s, e, P, pos):
    R = {}
    rs_short, _ = rule_set(s, P['Admin'], 'plan_rules_short', missing=('rev_to_cash',))
    R['snapshot_missing_a_contract_refused'] = refused(s, lambda: snapshot(s, e, P['Admin'], rs_short), 'misses model_contract rev_to_cash')
    rs, _ = rule_set(s, P['Admin'], 'plan_rules')
    sid = snapshot(s, e, P['Admin'], rs)
    R['snapshot_pinning_all_accepted'] = sid is not None
    built = certify_build(s, e, sid)
    R['broken_contract_refuses_approval'] = refused(s, lambda: publish(s, e, sid, rs, P), 'contract wf_to_opex v1 has a break')
    # the fix: the position is linked again (to its cost centre, from the same date); the approval then goes through
    L = Loader(s, actor=P['Admin']); L.app = 1
    cc = s.one("""select m.code from ul.link l join ul.member m on m.tenant_id = l.tenant_id and m.member_id = l.to_member_id
                  where l.tenant_id = ul.t() and l.link_type_id = ul.lt(1, 'position_cc')
                    and l.from_member_id = (select member_id from ul.member where tenant_id = ul.t() and code = %s) order by l.link_id desc limit 1""", (pos,))
    L.apply({'links': [{'type': 'position_cc', 'from': pos, 'to': cc}]}, 'relink'); s.commit()
    R['after_fix_no_breaks'] = not s.q("select * from ul.contract_breaks(%s)", (e.scenario['Plan'],))
    rs2, _ = rule_set(s, P['Admin'], 'plan_rules_2')
    sid2 = snapshot(s, e, P['Admin'], rs2)
    certify_build(s, e, sid2)
    pub = publish(s, e, sid2, rs2, P)
    R['fixed_contract_approved'] = pub is not None
    R['snapshot_rule_set_hash_covers_contracts'] = s.one("select rule_set_hash = ul.rule_set_hash(rule_set_id) from ul.snapshot where tenant_id = ul.t() and snapshot_id = %s", (sid2,))
    return R


def certify_build(s, e, sid):
    """Mark a snapshot built (the engine's job: roots, digest, manifest). Its own figures are tested in section G."""
    s.q("""update ul.snapshot set determinism = 'passed', base_root = '\\x01', statement_root = '\\x01', closure_root = '\\x01', aggregate_digest = '\\x01',
           manifest_hash = '\\x01', row_count = 0 where tenant_id = ul.t() and snapshot_id = %s""", (sid,))
    s.q("update ul.snapshot set status = 'built' where tenant_id = ul.t() and snapshot_id = %s", (sid,))
    s.commit()
    return True


def publish(s, e, sid, rs, P, supersedes=None):
    """The approval: insert the publication (prepared by Admin, approved by Approver); its trigger approves the snapshot."""
    tx = s.one("select ul.begin_commit(%s, 'publication', '\\x04')", (P['Approver'],))
    vno = 1 if supersedes is None else s.one("select version_no + 1 from ul.publication where tenant_id = ul.t() and publication_id = %s", (supersedes,))
    pub = s.one("""insert into ul.publication (tenant_id, publication_id, kind, application_id, model_id, scenario_id, label, as_of_tx, rule_set_id, rule_set_hash,
                     engine_version, engine_hash, prepared_by, approved_by, tx, snapshot_id, version_no, supersedes_publication_id)
                   select ul.t(), gen_random_uuid(), 'plan_version', 1, s.model_id, s.scenario_id, 'v' || substr(md5(random()::text), 1, 6), s.as_of_tx,
                          s.rule_set_id, s.rule_set_hash, s.engine_version, s.engine_hash, %s, %s, %s, s.snapshot_id, %s, %s
                   from ul.snapshot s where s.tenant_id = ul.t() and s.snapshot_id = %s returning publication_id""",
                (P['Admin'], P['Approver'], tx, vno, supersedes, sid))
    s.commit()
    return pub


def contracts_companies():
    R = {}
    for name, c in COMPANIES.items():
        s, e, g, same, L = build(name, c['outline'], extension=c['ext'], ext_master=c['master'](), data=False)
        r, calc, X = five_models(name, s, e)
        r['core_unchanged'] = same
        R[name] = r
        s.close()
    R['ok'] = all(v['ok'] for v in R.values() if isinstance(v, dict))
    return R


# ================================================================================================ B. rule language
def errs(cat, src):
    try:
        compile_source(src, cat)
        return dict(refused=False)
    except CompileError as x:
        return dict(refused=True, errors=[(e['line'], e['col'], e['code'], e['message']) for e in x.errors])


def expect_err(cat, src, line, col, code, needle):
    r = errs(cat, src)
    r['refused'] = r['refused'] and any(l == line and c == col and k == code and needle in m for l, c, k, m in r['errors'])
    r['expected'] = [line, col, code, needle]
    return r


def rule_language():
    R = {}
    s, e, g, same, L = build('rules', OUT, clearance='restricted')
    add_projects(s, e)
    e = Engine(s)
    X, n = plan_data(s, e)
    cat = Catalog(s)
    A = lambda body: f'rule r_test "test"\n  model {body}\nend'
    R['errors'] = dict(
        syntax=expect_err(cat, A('Workforce\n  Salaries = Headcount * * Avg_Salary'), 3, 26, 'syntax', "expected an account, a number or a bracket, found '*'"),
        unknown_account=expect_err(cat, A('Workforce\n  Salaries = Headcount * Avg_Pay'), 3, 26, 'account', 'no account Avg_Pay'),
        add_types=expect_err(cat, A('Workforce\n  Salaries = Headcount + Avg_Salary'), 3, 24, 'type', 'cannot add MONEY per EA to EA'),
        target_type=expect_err(cat, A('Workforce\n  Salaries = Headcount * Benefit_Rate'), 1, 1, 'type', 'Salaries is MONEY but the expression is EA'),
        no_dimension=expect_err(cat, A('Workforce\n  Benefits = Salaries * Benefit_Rate[Department = none]'), 3, 38, 'dimension', 'Department is not a booked dimension'),
        no_member=expect_err(cat, A('Workforce\n  Benefits = Salaries * Benefit_Rate[CostCentre = CC_NOWHERE]'), 3, 51, 'member', 'no member CC_NOWHERE in CostCentre'),
        other_models_account=expect_err(cat, A('Opex\n  Salaries = Headcount * Avg_Salary'), 3, 3, 'model_scope', 'Opex does not declare Salaries as calculated'),
        read_through_contract_only=expect_err(cat, 'rule r_x\n  model CashFlow\n  CF_Net = Headcount * Avg_Salary\nend', 3, 12, 'model_scope',
                                              'CashFlow does not hold Headcount; it is in Workforce: bring it in with a contract'),
        needs_own_grain=expect_err(cat, A('Workforce\n  Benefits = Salaries[Position = none] * Benefit_Rate[Position = none]'), 1, 1, 'grain', 'one reference at its own grain'),
        profile_not_100=expect_err(cat, 'contract c_x\n  from Revenue to CashFlow\n  move Revenue -> CF_Receipts negate\n  timing profile (1: 60%, 2: 30%)\nend',
                                   4, 10, 'timing', 'adds up to 90%'),
        contract_types=expect_err(cat, 'contract c_x\n  from Revenue to CashFlow\n  move Units_Sold -> CF_Receipts\nend', 3, 22, 'type', 'Units_Sold is EA but CF_Receipts is MONEY'),
        contract_target_not_received=expect_err(cat, 'contract c_x\n  from Workforce to Opex\n  move Salaries -> Rent\nend', 3, 20, 'model_scope', 'must declare Rent as received'),
        grain_wrong_link=expect_err(cat, 'contract c_x\n  from Workforce to Opex\n  move Salaries -> Salaries\n  grain Position -> CostCentre via cc_entity\nend',
                                    4, 36, 'link_type', 'cc_entity links CostCentre to Entity, not Position to CostCentre'),
    )
    R['several_errors_at_once'] = len(errs(cat, A('Workforce\n  Salaries = Headcount + Avg_Pay * Benefit_Rate[Region = EU]'))['errors']) >= 2
    # the database checks what the compiler checked: a compiled body that reads another model is refused on activation
    P = s.one("select principal_id from ul.principal where tenant_id = ul.t() and display_name = 'Admin'")
    good = compile_source(A('Workforce\n  Benefits = Salaries * 2'), cat)[0]
    bad = json.loads(json.dumps(good))
    bad['compiled']['reads'] = [dict(account='Revenue', model='Revenue')]

    def insert_def(body, code):
        tx = s.one("select ul.begin_commit(%s, 'config', '\\x05')", (P,))
        s.q("""insert into ul.definition (tenant_id, definition_id, kind, code, version, status, owner, application_id, schema_version, body, tx_from, activated_tx)
               values (ul.t(), gen_random_uuid(), 'rule', %s, 1, 'active', 'tenant', 1, 1, %s, %s, %s)""", (code, json.dumps(bad if body == 'bad' else good), tx, tx))
        s.commit()
    R['db_refuses_cross_model_read'] = refused(s, lambda: insert_def('bad', 'r_bad'), 'another model')
    # a cycle between rules is refused by the database's rule graph when the loader writes the second rule
    Lx = Loader(s, actor=P); Lx.app = 1
    Lx.apply({'members': {'Account': [{'code': 'Bonus', 'class': 'expense'}, {'code': 'Bonus_Pool', 'class': 'expense'}]},
              'links': [{'type': 'account_rollup', 'from': 'Bonus', 'to': 'Operating_Expense'}, {'type': 'account_rollup', 'from': 'Bonus_Pool', 'to': 'Operating_Expense'}],
              'model_accounts': {'Workforce': {'calc': ['Bonus', 'Bonus_Pool']}},
              'definitions': [{'kind': 'rule', 'code': 'wf_bonus', 'lang': 'ulr', 'source': 'rule wf_bonus\n  model Workforce\n  Bonus = Bonus_Pool * 10%\nend'}]}, 'bonus')
    s.commit()
    Ly = Loader(s, actor=P); Ly.app = 1
    R['rule_cycle_refused'] = refused(s, lambda: Ly.apply({'definitions': [{'kind': 'rule', 'code': 'wf_bonus_pool', 'lang': 'ulr',
                                                                            'source': 'rule wf_bonus_pool\n  model Workforce\n  Bonus_Pool = Bonus + Salaries * 5%\nend'}]}, 'cycle'),
                                      'cycle')
    # time in rules: a year-to-date and a growth on the same month a year earlier (across fiscal years), added by extension
    Lz = Loader(s, actor=P); Lz.app = 1
    Lz.apply({'members': {'Account': [{'code': 'Units_YTD', 'class': 'statistical', 'measure': 'quantity', 'unit': 'EA', 'time': 'flow'},
                                      {'code': 'Units_Growth', 'class': 'statistical', 'measure': 'ratio', 'unit': 'PCT', 'agg': 'none'}]},
              'links': [{'type': 'account_rollup', 'from': 'Units_YTD', 'to': 'STAT'}, {'type': 'account_rollup', 'from': 'Units_Growth', 'to': 'STAT'}],
              'model_accounts': {'Revenue': {'calc': ['Units_YTD', 'Units_Growth']}},
              'definitions': [{'kind': 'rule', 'code': 'rev_units_ytd', 'lang': 'ulr', 'source': 'rule rev_units_ytd\n  model Revenue\n  Units_YTD = Units_Sold[period = ytd]\nend'},
                              {'kind': 'rule', 'code': 'rev_units_growth', 'lang': 'ulr',
                               'source': 'rule rev_units_growth\n  model Revenue\n  Units_Growth = round(Units_Sold / Units_Sold[period = prior(12)] - 1, 4)\nend'}]}, 'time rules')
    s.commit()
    e = Engine(s)
    c = Calc(e, 'Plan')
    units = {}
    for m, a, k, pid, amt, how in c.rows('Revenue'):
        if a == 'Units_Sold':
            units[(k, e.periods[c.pidx[pid]][1])] = amt
    ytd_bad, gr_bad, n_ytd, n_gr = 0, 0, 0, 0
    for (k, per), u in units.items():
        fy, mo = per.split(' P')
        exp_ytd = sum(units.get((k, f'{fy} P{i:02d}'), 0) for i in range(1, int(mo) + 1))
        n_ytd += 1
        ytd_bad += c.value('Revenue', 'Units_YTD', k, per) != exp_ytd
        if fy == 'FY2027':
            n_gr += 1
            ly = units[(k, f'FY2026 P{mo}')]
            exp_g = rhe((Fr(u, ly) - 1) * 10 ** 4) * 100       # round(growth, 4) as a fraction, stored in PCT (percent at scale 4)
            gr_bad += c.value('Revenue', 'Units_Growth', k, per) != exp_g
    R['time'] = dict(ytd_cells=n_ytd, ytd_different=ytd_bad, growth_cells=n_gr, growth_different=gr_bad,
                     ok=ytd_bad == 0 and gr_bad == 0 and n_gr > 0 and n_ytd > 0)
    # the cell trace: how one net cash flow cell was made, down to the claims
    en = 'OpsUS'
    per = 'FY2026 P06'
    tr = c.trace('CashFlow', 'CF_Net', {'Entity': en}, per)
    R['trace_text'] = trace_text(tr).split('\n')[:40]
    leaves, sums = [], []

    def walk(nd):
        if nd['how'] in ('claims',):
            leaves.append(nd)
        if nd['how'] == 'contract':
            sums.append(sum(x['lands'] for x in nd['contributions']) == nd['value'])
            for x in nd['contributions']:
                walk(x['from'])
        if nd['how'] == 'rule':
            for st in nd['steps']:
                for f in st.get('from', []):
                    walk(f)
    walk(tr)
    parts = [st['value'] for st in tr['steps']]
    R['trace'] = dict(value=tr['value'], rule=tr.get('definition'), steps=len(tr['steps']),
                      net_is_sum_of_its_reads=tr['value'] == sum(int(Fr(p) * 100) for p in parts if p is not None),
                      contributions_add_up=all(sums) and len(sums) >= 3, claims_reached=len(leaves),
                      claims_exist=all(s.one("select count(*) from ul.claim where tenant_id = ul.t() and claim_id = any(%s)", (l['claims'],)) == len(l['claims']) for l in leaves[:50]))
    R['trace']['ok'] = R['trace']['net_is_sum_of_its_reads'] and R['trace']['contributions_add_up'] and R['trace']['claims_reached'] > 10 and R['trace']['claims_exist']
    # dependency analysis: what net cash flow is calculated from, and what headcount reaches
    up = {(x['model'], x['account']) for x in c.upstream('CashFlow', 'CF_Net')}
    down = {(x['model'], x['account']) for x in c.downstream('Workforce', 'Headcount')}
    R['upstream_of_net_cash'] = sorted(f'{m}.{a}' for m, a in up)
    R['upstream_expected'] = {('Workforce', 'Headcount'), ('Workforce', 'Avg_Salary'), ('Workforce', 'Benefit_Rate'), ('Revenue', 'Units_Sold'),
                              ('Revenue', 'Price_Per_Unit'), ('Capex', 'PPE'), ('Opex', 'Rent'), ('Opex', 'Other_Opex')} <= up
    R['downstream_of_headcount'] = sorted(f'{m}.{a}' for m, a in down)
    R['downstream_expected'] = down == {('Workforce', 'Salaries'), ('Workforce', 'Benefits'), ('Opex', 'Salaries'), ('Opex', 'Benefits'),
                                        ('CashFlow', 'CF_Payroll_Paid'), ('CashFlow', 'CF_Net')}
    # what a reader not cleared for positions sees: totals, never a position's cell
    was_clr = s.clearance
    s.set_reader('internal', s.scope); s.commit()
    c2 = Calc(Engine(s), 'Plan')
    pos_cell = next(k for m, a, k, pid, amt, how in c.rows('Workforce') if a == 'Salaries' and k[5] is not None)
    R['position_cell_hidden'] = refused(s, lambda: c2.value('Workforce', 'Salaries', pos_cell, 'FY2026 P06'), 'not cleared')
    # decision 122: a calculation run as that reader reads position-level inputs as approved (nothing is approved here),
    # the same figures as the service's view for their clearance, and not the full total
    s.set_reader(was_clr, s.scope); s.commit()
    c3 = Calc(Engine(s), 'Plan', view='internal')
    R['d122_reader_run_is_its_view'] = c2.view == 'internal' and c2.total('Opex', 'Salaries') == c3.total('Opex', 'Salaries') != c.total('Opex', 'Salaries')
    R['ok'] = ok(R)
    return R


# ================================================================================================ C. goal seeking
def logins(s, e, who, approvers=('Approver',)):
    """Ledger logins for named principals (decision 53), with entity scope from controller links over the whole group."""
    from tests.t14_ledger_api import su, login
    P = {n: s.one("select principal_id from ul.principal where tenant_id = ul.t() and display_name = %s", (n,)) for n in who}
    L2 = Loader(s, actor=P['Admin']); L2.app = 1
    L2.apply({'links': [{'type': 'entity_controller', 'from': 'TOTAL', 'to': n} for n in who if n != 'Admin']}, 'controllers'); s.commit()
    s.q("select ul.derive_security(1, %s)", (e.pend[e.pid['FY2026 P06']],)); s.commit()
    a = su()
    C = {}
    for n in who:
        if n == 'Admin':
            continue
        ln = f'cg_{n.lower()}_{str(s.tenant)[:6]}'
        a.execute(f'drop role if exists {ln}'); a.execute(f'create role {ln} login in role ledger_login')
        a.execute("insert into ul.login_binding (login_name, tenant_id, principal_id, may_approve) values (%s, %s, %s, %s)", (ln, s.tenant, P[n], n in approvers))
        C[n] = login(ln)
    return P, C


def goal_seeking():
    R = {}
    s, e, g, same, L = build('goal', OUT, clearance='restricted')
    add_projects(s, e)
    e = Engine(s)
    X, n = plan_data(s, e)
    c0 = Calc(e, 'Plan')
    target = dict(model='CashFlow', account='CF_Net', cell={'Entity': 'OpsUS'}, period='FY2026 P06')
    product = sorted(e.code[k[3]] for m, a, k, pid, amt, how in c0.rows('Revenue') if a == 'Price_Per_Unit' and e.code[k[0]] == 'OpsUS')[0]
    driver = dict(model='Revenue', account='Price_Per_Unit', cell={'Entity': 'OpsUS', 'Product': product}, period='FY2026 P05')
    before = c0.value(**target)
    goal = before + 1_000_000_00
    t0 = time.time()
    gs = goal_seek(e, 'Plan', target, driver, goal)
    R['seconds'] = round(time.time() - t0, 2)
    R['result'] = {k: v for k, v in gs.items() if k != 'unit'}
    # independent check: 60% of May's revenue arrives in June, so the price moves by about the extra cash / (0.6 x units)
    units = c0.value('Revenue', 'Units_Sold', {'Entity': 'OpsUS', 'Product': product}, 'FY2026 P05')
    est = gs['driver_before'] + Fr(goal - before) / (Fr(3, 5) * Fr(units, 100))
    R['near_the_estimate'] = abs(gs['driver_amount'] - est) <= 2
    # the answer is the best integer: one unit either side lands no closer
    def reach(x):
        k = c0.cell_key(driver['cell'])
        cx = Calc(e, 'Plan', overlay={('Revenue', 'Price_Per_Unit', k, e.pid['FY2026 P05']): Fr(x, 100)})
        return cx.value(**target)
    R['reaches_as_reported'] = reach(gs['driver_amount']) == gs['reaches']
    R['no_closer_neighbour'] = all(abs(goal - reach(x)) >= abs(gs['residual']) for x in (gs['driver_amount'] - 1, gs['driver_amount'] + 1))
    R['residual_within_rounding'] = abs(gs['residual']) <= Fr(3, 5) * Fr(units, 100) + 1
    # as a proposal: a workspace first (a what-if a planner can look at), then a proposal a person approves
    P, C = logins(s, e, ('Admin', 'Planner', 'Approver'))
    delta = gs['driver_amount'] - gs['driver_before']
    W = Writer(s, e)
    ws = str(uuid.uuid4())
    tx = s.one("select ul.begin_commit(%s, 'input', '\\x06')", (P['Planner'],))
    s.q("""insert into ul.workspace (tenant_id, workspace_id, application_id, model_id, scenario_id, base_tx, owner_id, title, created_tx)
           values (ul.t(), %s, 1, (select model_id from ul.model where tenant_id = ul.t() and code = 'Revenue'), %s, %s, %s, 'goal seek: June cash +1m', %s)""",
        (ws, e.scenario['Plan'], tx - 1 if s.one("select count(*) from ul.commit_log where tenant_id = ul.t() and tx = %s", (tx - 1,)) else
         s.one("select max(tx) from ul.commit_log where tenant_id = ul.t() and tx < %s", (tx,)), P['Planner'], tx))
    s.commit()
    W.actor = P['Planner']
    W.add('Revenue', 'Plan', 'FY2026 P05', 'OpsUS', 'Price_Per_Unit', delta, 'USD', {'Product': product}, ws=ws)
    W.flush('goal seek')
    cw = Calc(Engine(s), 'Plan', workspace=ws)
    R['workspace_reaches_goal_value'] = cw.value(**target) == gs['reaches']
    R['main_line_unchanged'] = Calc(Engine(s), 'Plan').value(**target) == before
    line = dict(scenario='Plan', period='FY2026 P05', entity='OpsUS', account='Price_Per_Unit', model='Revenue', dims={'Product': product}, amount=delta)
    req = str(uuid.uuid4())
    C['Planner'].execute("select ledger.submit(%s, 'propose_input', %s)", (req, json.dumps([line]))); C['Planner'].commit()
    R['planner_cannot_approve'] = refused(C['Planner'], lambda: C['Planner'].execute("select ledger.submit(%s, 'approve', %s)", (str(uuid.uuid4()), json.dumps([req]))), 'allowed to approve')
    C['Approver'].execute("select ledger.submit(%s, 'approve', %s)", (str(uuid.uuid4()), json.dumps([req]))); C['Approver'].commit()
    c1 = Calc(Engine(s), 'Plan')
    R['approved_reaches_goal'] = c1.value(**target) == gs['reaches']
    R['booked_in_revenue_model'] = s.one("""select m.code from ul.claim c join ul.model m on m.tenant_id = c.tenant_id and m.model_id = c.model_id
                                            where c.tenant_id = ul.t() and c.amount = %s and c.workspace_id is null order by c.tx desc limit 1""", (delta,)) == 'Revenue'
    R['wrong_model_line_refused'] = refused(C['Planner'], lambda: C['Planner'].execute("select ledger.submit(%s, 'input', %s)",
                                                                                       (str(uuid.uuid4()), json.dumps([dict(line, model='Opex')]))), 'holds account Price_Per_Unit as nothing')
    # another target: headcount that brings June's opex pay to a budget, solved on a position, crosses the Workforce-Opex contract
    cc_pos = next((e.code[k[2]], e.code[k[5]]) for m, a, k, pid, amt, how in c1.rows('Workforce') if a == 'Headcount' and e.code[k[0]] == 'OpsUS')
    t2 = dict(model='Opex', account='Salaries', cell={'Entity': 'OpsUS', 'CostCentre': cc_pos[0]}, period='FY2026 P06')
    d2 = dict(model='Workforce', account='Headcount', cell={'Entity': 'OpsUS', 'CostCentre': cc_pos[0], 'Position': cc_pos[1]}, period='FY2026 P06')
    b2 = c1.value(**t2)
    gs2 = goal_seek(Engine(s), 'Plan', t2, d2, b2 + 25_000_00)
    R['headcount_through_contract'] = dict(found=gs2['found'], residual=gs2.get('residual'), runs=gs2.get('runs'),
                                           ok=gs2['found'] and abs(gs2['residual']) <= 1_000_00)
    R['ok'] = ok(R)
    return R


# ================================================================================================ D. rolling forecast
def rolling_forecast():
    R = {}
    s, e, g, same, L = build('rolling', OUT, clearance='restricted')
    add_projects(s, e)
    e = Engine(s)
    X, n = plan_data(s, e, scen='Forecast')
    A = s.one("select principal_id from ul.principal where tenant_id = ul.t() and display_name = 'Admin'")
    act = e.scenario['Actual']
    held = defaultdict(set)
    for m, a in s.q("""select mo.code, x.code from ul.model_account ma join ul.model mo on mo.tenant_id = ma.tenant_id and mo.model_id = ma.model_id
                       join ul.member x on x.tenant_id = ma.tenant_id and x.member_id = ma.account_id where ma.tenant_id = ul.t() and ma.tx_to is null"""):
        held[a].add(m)

    def close(per):
        s.q("insert into ul.data_lock (tenant_id, scenario_id, period_id, entity_id, level, reason, tx_from) values (ul.t(), %s, %s, null, 'all', 'closed', ul.begin_commit(%s, 'config', '\\x07'))",
            (act, e.pid[per], A)); s.commit()

    def roll(per):
        r = s.one("select ul.roll_forecast('rolling_forecast', %s, %s)", (per, A)); s.commit()
        return r

    def actual_cells(per):
        """The month's actual movements in the ledger book, summed by cell, written here from the claims."""
        out = defaultdict(int)
        for a, en, cp, d1, d2, d3, d4, d5, d6, d7, d8, d9, d10, amt in s.q("""
              select ul.member_code(c.account_id), c.entity_id, c.counterparty_id, c.d1, c.d2, c.d3, c.d4, c.d5, c.d6, c.d7, c.d8, c.d9, c.d10, sum(c.amount)
              from ul.claim c where c.tenant_id = ul.t() and c.scenario_id = %s and c.period_id = %s and c.workspace_id is null
                and c.flow_id = %s and (c.book_id is null or ul.member_code(c.book_id) = 'LEDGER')
                and not exists (select 1 from ul.claim_retraction r where r.tenant_id = c.tenant_id and r.claim_id = c.claim_id and r.fiscal_year = c.fiscal_year
                                  and r.scenario_class = c.scenario_class)
              group by 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13""", (act, e.pid[per], e.flow['F_MVT'])):
            for m in held.get(a, ()):
                out[(m, a, (en, cp, d1, d2, d3, d4, d5, d6, d7, d8, d9, d10))] += amt
        return out
    close('FY2026 P01')
    R['first_roll'] = roll('FY2026 P01')
    R['first_roll_window'] = R['first_roll']['start'] == 'FY2026 P02' and R['first_roll']['horizon_end'] == 'FY2027 P01' and R['first_roll']['seeded_claims'] == 0
    c = Calc(Engine(s), 'Forecast')
    p01 = e.pid['FY2026 P01']
    got = {(m, a, k): amt for m, a, k, pid, amt, how in c.rows() if pid == p01}
    exp = {k: v for k, v in actual_cells('FY2026 P01').items() if v != 0}
    got = {k: v for k, v in got.items() if v != 0}
    R['closed_month_is_actuals'] = dict(cells=len(exp), different=sum(1 for k in set(exp) | set(got) if exp.get(k) != got.get(k)))
    R['closed_month_is_actuals']['ok'] = R['closed_month_is_actuals']['different'] == 0 and len(exp) > 20
    R['nothing_calculated_in_closed_month'] = all(how == 'actual' for m, a, k, pid, amt, how in c.rows() if pid == p01)
    # receipts in February: 60% of January's actual revenue, cell by cell; March: 40% of January's actual and 60% of February's forecast
    rev_jan = [v for (m, a, k), v in actual_cells('FY2026 P01').items() if m == 'Revenue' and a == 'Revenue' and e.code[k[0]] == 'OpsUS']
    feb = sum(lr_split(-v, [Fr(3, 5), Fr(2, 5)])[0] for v in rev_jan)
    mar = sum(lr_split(-v, [Fr(3, 5), Fr(2, 5)])[1] for v in rev_jan) + sum(lr_split(-v, [Fr(3, 5), Fr(2, 5)])[0] for k, v in X.items()
                                                                           if k[:3] == ('Revenue', 'Revenue', 'OpsUS') and k[4] == 'FY2026 P02')
    R['receipts_from_actuals'] = dict(feb=[c.value('CashFlow', 'CF_Receipts', {'Entity': 'OpsUS'}, 'FY2026 P02'), feb],
                                      mar=[c.value('CashFlow', 'CF_Receipts', {'Entity': 'OpsUS'}, 'FY2026 P03'), mar])
    R['receipts_from_actuals']['ok'] = (R['receipts_from_actuals']['feb'][0] == feb and R['receipts_from_actuals']['mar'][0] == mar and len(rev_jan) > 0)
    W = Writer(s, e)

    def typed(per):
        W.add('Opex', 'Forecast', per, 'OpsUS', 'Rent', 100_00, 'USD', {'CostCentre': sorted(k for (mm, a, en, kk, p_), v in X.items() if False) or None} if False else
              {'CostCentre': [e.code[k[2]] for m, a, k, pid, amt, how in c.rows('Opex') if a == 'Rent' and e.code[k[0]] == 'OpsUS'][0]})
        try:
            W.flush()
        finally:
            W.rows = []
    R['forecast_input_in_closed_month_refused'] = refused(s, lambda: typed('FY2026 P01'), 'locked')
    R['open_month_input_accepted'] = typed('FY2026 P02') is None
    close('FY2026 P03')
    R['out_of_order_refused'] = refused(s, lambda: roll('FY2026 P03'), 'the next month to roll is FY2026 P02')
    R['unclosed_month_refused'] = refused(s, lambda: roll('FY2026 P02'), 'is not closed')
    close('FY2026 P02')
    R['roll_2'] = roll('FY2026 P02')
    R['roll_3'] = roll('FY2026 P03')
    tx_before = s.one("select max(tx) from ul.commit_log where tenant_id = ul.t()")
    close('FY2026 P04')
    R['roll_4'] = roll('FY2026 P04')
    R['horizon_moves_a_month_each_roll'] = [R[k]['horizon_end'] for k in ('roll_2', 'roll_3', 'roll_4')] == ['FY2027 P02', 'FY2027 P03', 'FY2027 P04']
    # the month entering the horizon is seeded from the month before it: its input drivers, cell by cell
    seeded = dict(((m, a, tuple(k)), v) for m, a, k, v in s.q("""select c.model_id, c.account_id, array[c.entity_id, c.d1, c.d2, c.d3, c.d4], sum(c.amount) from ul.claim c
          where c.tenant_id = ul.t() and c.scenario_id = %s and c.period_id = %s group by 1, 2, 3""", (e.scenario['Forecast'], e.pid['FY2027 P04'])))
    src_ = dict(((m, a, tuple(k)), v) for m, a, k, v in s.q("""select c.model_id, c.account_id, array[c.entity_id, c.d1, c.d2, c.d3, c.d4], sum(c.amount) from ul.claim c
          where c.tenant_id = ul.t() and c.scenario_id = %s and c.period_id = %s group by 1, 2, 3""", (e.scenario['Forecast'], e.pid['FY2027 P03'])))
    R['seeded'] = dict(claims=R['roll_4']['seeded_claims'], equal_to_month_before=seeded == src_, ok=R['roll_4']['seeded_claims'] == len(src_) and seeded == src_)
    # the forecast as it stood before the last roll: an as-of read sees actuals through March
    R['as_of_setting'] = s.one("""select p.label from ul.scenario_setting x join ul.period p on p.tenant_id = x.tenant_id and p.period_id = x.actuals_through_period_id
                                  where x.tenant_id = ul.t() and x.scenario_id = %s and x.tx @> %s::bigint""", (e.scenario['Forecast'], tx_before)) == 'FY2026 P03'
    c4 = Calc(Engine(s), 'Forecast')
    c4_old = Calc(Engine(s), 'Forecast', tx=tx_before)
    R['closed_months_fy2026'] = sum(1 for p in c4.plist if c4.closed(p) and c4.pfy[p] == 2026)
    R['four_months_actual'] = R['closed_months_fy2026'] == 4 and all(how == 'actual' for m, a, k, pid, amt, how in c4.rows() if c4.closed(pid))
    R['calculated_after_actuals'] = any(how in ('rule', 'contract') for m, a, k, pid, amt, how in c4.rows() if pid == e.pid['FY2026 P05'])
    R['depreciation_from_actual_capex_months_dropped'] = c4.recon['capex_to_opex']['reconciles']
    R['all_contracts_reconcile'] = all(r['reconciles'] and r['unplaced'] == 0 for r in c4.recon.values())
    R['ok'] = ok(R)
    return R


# ================================================================================================ E. staging
def staging():
    from ulp.pack import Stager
    from decimal import Decimal as D
    R = {}
    s, e, g, same, L = build('staging', OUT, clearance='restricted')
    A = s.one("select principal_id from ul.principal where tenant_id = ul.t() and display_name = 'Admin'")
    L2 = Loader(s, actor=A); L2.app = 1
    L2.apply({'definitions': [{'kind': 'transform', 'code': 'budget_upload', 'steps': ['map entity codes', 'convert amounts and months', 'aggregate', 'filter zero']}]}, 'transform')
    s.commit()
    system = s.one("select system_id from ul.external_system where tenant_id = ul.t() and code = 'FILE'")
    tx = s.begin(A, 'config', 'mappings')
    for src_code, ent in (('US01', 'OpsUS'), ('EU01', 'OpsEU')):
        s.q("""insert into ul.mapping (tenant_id, direction, system_id, target_dim_id, source_field, source_code, target_member_id, valid, tx_from)
               values (ul.t(), 'inbound', %s, (select dim_id from ul.dim where tenant_id = ul.t() and code = 'Entity'), 'entity', %s,
                       (select member_id from ul.member where tenant_id = ul.t() and code = %s), '(,)', %s)""", (system, src_code, ent, tx))
    s.commit()
    rows = [dict(entity='US01', account='Rent', cc='CC_OpsUS_00', month='2026-07', amount='1,234.50'),
            dict(entity='US01', account='Rent', cc='CC_OpsUS_00', month='2026-07', amount='100.25'),      # the same cell twice: aggregated
            dict(entity='US01', account='Rent', cc='CC_OpsUS_01', month='2026-08', amount='0.00'),        # dropped: zero
            dict(entity='EU01', account='Other_Opex', cc='CC_OpsEU_00', month='2026-07', amount='5,000.00'),
            dict(entity='EU01', account='Rent', cc='CC_OpsEU_01', month='2026-09', amount='-250.10')]
    cur = {'OpsUS': 'USD', 'OpsEU': 'EUR'}
    totals = {'USD': 123450 + 10025, 'EUR': 500000 - 25010}

    def run(rows, totals, name='budget_2026.csv'):
        st = Stager(s, A, 'FILE', 'plan_file')
        st.stage(name, rows, dict(rows=len(rows), amount_by_unit=totals))
        st.map_field('budget_upload', 'entity', 'Entity', 'entity')
        st.step('convert', 'budget_upload', lambda v: dict({k: x for k, x in v.items() if k not in ('amount', 'month', 'cc')},
                                                           amount=int(D(v['amount'].replace(',', '')) * 100), unit=cur[v['entity']],
                                                           period=f"FY{v['month'][:4]} P{v['month'][5:]}", scenario='Plan', dims={'CostCentre': v['cc']}),
                dict(amount='text with thousands separators to minor units', month='YYYY-MM to fiscal month'))
        st.aggregate('budget_upload', ['scenario', 'period', 'entity', 'account', 'dims', 'unit'])
        st.step('filter', 'budget_upload', lambda v: 'zero amount' if v['amount'] == 0 else v, dict(drop='zero amounts'))
        st.finish()
        return st
    st = run(rows, totals)
    out = st.post(); s.commit()
    R['posted'] = out
    R['claims_and_drops'] = out['claims'] == 3 and out['dropped'] == 1
    cl = s.q("""select p.claim_id, c.amount, ul.member_code(c.entity_id), c.load_batch_id is not null from ul.staging_posting p
                join ul.claim c on c.tenant_id = p.tenant_id and c.claim_id = p.claim_id where p.tenant_id = ul.t() and p.staging_id = %s order by p.line_no""", (st.id,))
    R['amounts'] = sorted(x[1] for x in cl) == sorted([133475, 500000, -25010])
    agg = [x for x in cl if x[1] == 133475][0]
    lin = s.one("select ul.claim_lineage(%s)", (agg[0],))
    R['lineage_of_aggregated_claim'] = dict(file=lin['file'], source_rows=[r['row'] for r in lin['source_rows']], raw=[r['raw']['amount'] for r in lin['source_rows']],
                                            steps=[(x['kind'], x['transform']) for x in lin['steps']], has_hash=len(lin['file_hash']) == 64)
    R['lineage_ok'] = (lin['file'] == 'budget_2026.csv' and [r['row'] for r in lin['source_rows']] == [1, 2]
                       and [r['raw']['amount'] for r in lin['source_rows']] == ['1,234.50', '100.25']
                       and [x['kind'] for x in lin['steps']] == ['map', 'convert', 'aggregate', 'filter'] and all(x['transform'] == 'budget_upload v1' for x in lin['steps']))
    steps = s.q("select step_no, kind, rows_in, rows_out, totals_in, totals_out from ul.staging_step where tenant_id = ul.t() and staging_id = %s order by 1", (st.id,))
    R['steps_record_rows_and_totals'] = [(k, ri, ro) for n_, k, ri, ro, ti, to in steps] == [('map', 5, 5), ('convert', 5, 5), ('aggregate', 5, 4), ('filter', 4, 3)]
    R['aggregate_keeps_totals'] = steps[2][4] == steps[2][5]
    # what is refused
    R['same_file_twice_refused'] = refused(s, lambda: run(rows, totals).post(), 'duplicate key')
    bad_tot = dict(totals, USD=totals['USD'] + 1)
    R['control_totals_mismatch_refused'] = refused(s, lambda: run(rows, bad_tot, 'budget_b.csv').post(), "control totals")
    R['unmapped_code_names_row'] = refused(s, lambda: run(rows + [dict(entity='XX99', account='Rent', cc='CC_OpsUS_00', month='2026-07', amount='1.00')],
                                                         dict(totals, USD=totals['USD'] + 100), 'budget_c.csv'), 'step 1 (map, budget_upload) on source row [6]: \'entity XX99 has no inbound mapping\'')
    bad_line = rows[:1] + [dict(entity='US01', account='Rent', cc='CC_OpsEU_00', month='2026-07', amount='5.00')]
    R['invalid_combination_names_line'] = refused(s, lambda: run(bad_line, {'USD': 123450 + 500}, 'budget_d.csv').post(), 'line 2 (source rows {2}): plan input on a combination the links do not allow')
    R['nothing_posted_on_refusal'] = s.one("select count(*) from ul.staging_posting where tenant_id = ul.t()") == 3
    R['ok'] = ok(R)
    return R


# ================================================================================================ F. promotion
def promotion():
    from ulp.pack import request_promotion, approve_promotion, apply_promotion
    from tests.org import master
    R = {}
    org = str(uuid.uuid4())
    T = {}
    for env in ('dev', 'test', 'prod'):
        t = uuid.uuid4()
        s = Session(t, clearance='restricted')
        L = Loader(s)
        L.apply(dict(PACK, tenant=f'promo-{env}-{str(t)[:8]}', org=org, env=env,
                     principals=[{'name': 'Admin'}, {'name': 'Approver'}, {'name': 'Planner'}, {'name': 'Bot', 'kind': 'agent'}]), 'default')
        s.commit()
        L.apply(master(OUT), 'master'); s.commit()
        T[env] = s
    who = lambda s, n: s.one("select principal_id from ul.principal where tenant_id = ul.t() and display_name = %s", (n,))
    dev, test, prod = T['dev'], T['test'], T['prod']
    R['one_org_three_envs'] = len({s.one("select org_id from ul.tenant where tenant_id = ul.t()") for s in T.values()}) == 1
    # a change made in dev: a new account, held by Workforce, a new rule, and a changed rule
    Ld = Loader(dev, actor=who(dev, 'Admin')); Ld.app = 1
    Ld.apply({'_replace': True, 'members': {'Account': [{'code': 'Bonus', 'class': 'expense'}]},
              'links': [{'type': 'account_rollup', 'from': 'Bonus', 'to': 'Operating_Expense'}],
              'model_accounts': {'Workforce': {'calc': ['Bonus']}},
              'definitions': [{'kind': 'rule', 'code': 'wf_bonus', 'lang': 'ulr', 'source': 'rule wf_bonus "A bonus accrual"\n  model Workforce\n  Bonus = Salaries * 5%\nend'},
                              {'kind': 'rule', 'code': 'wf_benefits', 'lang': 'ulr',
                               'source': 'rule wf_benefits "Benefits: a rate of pay, set per entity, never below zero"\n  model Workforce\n'
                                         '  Benefits = max(Salaries * Benefit_Rate[CostCentre = none, Position = none], 0)\nend'}]}, 'dev change')
    dev.commit()
    pid, diff = request_promotion(dev, test, who(test, 'Planner'))
    ch = {(d['kind'], d['code']): d['change'] for d in diff}
    R['diff'] = [d for d in diff if d['change'] != 'only in the target (left as it is)']
    R['diff_expected'] = (ch.get(('rule', 'wf_bonus')) == 'added' and ch.get(('rule', 'wf_benefits')) == 'changed' and ch.get(('account', 'Bonus')) == 'added'
                          and ch.get(('model_account', 'Workforce.Bonus')) == 'added as calc' and len(R['diff']) == 4)
    src_diff = next(d for d in diff if d['code'] == 'wf_benefits')['source_diff']
    R['source_diff_shows_lines'] = any(l.startswith('+  Benefits = max(') for l in src_diff) and any(l.startswith('-  Benefits = Salaries') for l in src_diff)
    R['dev_to_prod_refused'] = refused(prod, lambda: request_promotion(dev, prod, who(prod, 'Planner')), 'one step at a time')
    R['requester_cannot_approve'] = refused(test, lambda: approve_promotion(test, pid, who(test, 'Planner')), 'requester of a promotion cannot approve')
    R['agent_cannot_approve'] = refused(test, lambda: approve_promotion(test, pid, who(test, 'Bot')), 'never an agent')
    R['apply_before_approval_refused'] = refused(test, lambda: test.q("update ul.promotion set status = 'applied', reconcile = '{\"ok\": true}' where tenant_id = ul.t() and promotion_id = %s", (pid,)),
                                                 'only once approved')
    approve_promotion(test, pid, who(test, 'Approver'))
    rec = apply_promotion(test, pid, who(test, 'Admin'))
    R['applied_and_reconciled'] = dict(ok=rec.get('ok'), definitions=rec.get('definitions'), different=rec.get('different'))
    got = dict(test.q("""select code, body->>'source_sha256' from ul.definition where tenant_id = ul.t() and code in ('wf_bonus', 'wf_benefits') and status = 'active' and tx_to is null"""))
    want = dict(dev.q("""select code, body->>'source_sha256' from ul.definition where tenant_id = ul.t() and code in ('wf_bonus', 'wf_benefits') and status = 'active' and tx_to is null"""))
    R['test_has_dev_content'] = got == want and len(got) == 2
    R['old_version_kept_closed'] = test.one("select count(*) from ul.definition where tenant_id = ul.t() and code = 'wf_benefits' and tx_to is not null") == 1
    R['applied_twice_refused'] = refused(test, lambda: apply_promotion(test, pid, who(test, 'Admin')) if False else
                                         test.q("update ul.promotion set status = 'approved' where tenant_id = ul.t() and promotion_id = %s", (pid,)), 'already applied')
    # test -> prod: the same content, so the same package; prod sees that test applied it
    pid2, diff2 = request_promotion(test, prod, who(prod, 'Planner'))
    R['same_package_hash_as_test'] = prod.one("select package_sha256 from ul.promotion where tenant_id = ul.t() and promotion_id = %s", (pid2,)) == \
                                     test.one("select package_sha256 from ul.promotion where tenant_id = ul.t() and promotion_id = %s", (pid,))
    approve_promotion(prod, pid2, who(prod, 'Approver'))
    R['prod_applied'] = apply_promotion(prod, pid2, who(prod, 'Admin')).get('ok')
    # a change made straight in test was never through test as a package: prod refuses it
    Lt = Loader(test, actor=who(test, 'Admin')); Lt.app = 1
    Lt.apply({'_replace': True, 'definitions': [{'kind': 'rule', 'code': 'wf_bonus', 'lang': 'ulr',
                                                  'source': 'rule wf_bonus "A bonus accrual"\n  model Workforce\n  Bonus = Salaries * 7%\nend'}]}, 'hotfix in test')
    test.commit()
    R['prod_refuses_untested_package'] = refused(prod, lambda: request_promotion(test, prod, who(prod, 'Planner')), 'applied and reconciled in test')
    R['backwards_refused'] = refused(test, lambda: request_promotion(prod, test, who(test, 'Planner')), 'one step at a time')
    # a package that does not compile in the target: applied in one transaction, so nothing changes and it is marked failed
    Ld.apply({'_replace': True, 'members': {'CostCentre': ['CC_DEV_ONLY']},
              'definitions': [{'kind': 'rule', 'code': 'wf_benefits', 'lang': 'ulr',
                               'source': 'rule wf_benefits\n  model Workforce\n  Benefits = Salaries * Benefit_Rate[CostCentre = CC_DEV_ONLY, Position = none]\nend'}]}, 'dev 2')
    dev.commit()
    before = test.q("select code, version from ul.definition where tenant_id = ul.t() and status = 'active' and tx_to is null order by 1")
    pid3, _ = request_promotion(dev, test, who(test, 'Planner'))
    approve_promotion(test, pid3, who(test, 'Approver'))
    rec3 = apply_promotion(test, pid3, who(test, 'Admin'))
    R['failed_apply'] = dict(ok=not rec3['ok'] and 'no member CC_DEV_ONLY' in rec3.get('error', ''), error=rec3.get('error'),
                             status=test.one("select status from ul.promotion where tenant_id = ul.t() and promotion_id = %s", (pid3,)))
    R['failed_apply']['ok'] = R['failed_apply']['ok'] and R['failed_apply']['status'] == 'failed'
    R['nothing_changed_on_failure'] = test.q("select code, version from ul.definition where tenant_id = ul.t() and status = 'active' and tx_to is null order by 1") == before
    R['ok'] = ok(R)
    for x in T.values():
        x.close()
    return R


# ================================================================================================ G. certified publication
def certified_publication():
    from ulp.rules import build_snapshot, export_snapshot
    R = {}
    s, e, g, same, L = build('certify', OUT, clearance='restricted')
    add_projects(s, e)
    e = Engine(s)
    X, n = plan_data(s, e)
    P = {k: s.one("select principal_id from ul.principal where tenant_id = ul.t() and display_name = %s", (k,)) for k in ('Admin', 'Approver')}
    s.q("insert into ul.principal (tenant_id, principal_id, kind, display_name) values (ul.t(), gen_random_uuid(), 'agent', 'Bot')"); s.commit()
    P['Bot'] = s.one("select principal_id from ul.principal where tenant_id = ul.t() and display_name = 'Bot'")
    rs, _ = rule_set(s, P['Admin'], 'plan_rules')
    sid = snapshot(s, e, P['Admin'], rs)
    t0 = time.time()
    b = build_snapshot(Engine(s), sid)
    s.commit()
    R['build_seconds'] = round(time.time() - t0, 2)
    R['deterministic'] = b['deterministic']
    R['rows'] = len(b['rows'])
    # the snapshot holds every calculated cell: checked against the figures worked out in section A's way
    exp_rows = {k: v for k, v in X.items() if v != 0 and k[4] in PLAN_MONTHS}
    got = {}
    for line in b['rows']:
        m, a, en, dims, per, unit, amt = line.split('|')
        cell = frozenset(tuple(x.split('=')) for x in dims.split(';') if x)
        got[(m, a, en, cell, per)] = int(amt)
    R['calculated_cells_in_snapshot'] = all(got.get(k) == v for k, v in exp_rows.items()) and len(exp_rows) > 1000
    R['not_built_without_approval_flow'] = refused(s, lambda: s.q("select ul.certify(%s, gen_random_uuid(), %s)", (sid, P['Admin'])), 'certify an approved snapshot')
    pub = publish(s, e, sid, rs, P)
    R['signed_off'] = s.one("select status from ul.snapshot where tenant_id = ul.t() and snapshot_id = %s", (sid,)) == 'approved'
    folder = 'results/exports'
    x = export_snapshot(Engine(s), sid, 'plan_version_csv', 'FILE', P['Admin'], folder)
    # the file read back on its own: its rows add up to the snapshot's control totals
    tot = defaultdict(int)
    with open(x['path']) as f:
        next(f)
        for line in f:
            m, a, en, dims, per, unit, amt = line.rstrip('\n').split('|')
            tot[f'{m}|{a}|{unit}'] += int(amt)
    snap_tot = s.one("select control_totals from ul.snapshot where tenant_id = ul.t() and snapshot_id = %s", (sid,))
    R['file_adds_to_control_totals'] = dict(tot) == snap_tot
    R['agent_cannot_certify'] = refused(s, lambda: s.q("select ul.certify(%s, %s, %s)", (sid, x['export_run'], P['Bot'])), 'never an agent')
    cert = s.one("select ul.certify(%s, %s, %s)", (sid, x['export_run'], P['Approver'])); s.commit()
    row = s.q("""select s.snapshot_id, encode(s.manifest_hash, 'hex'), encode(s.base_root, 'hex'), encode(s.rule_set_hash, 'hex'), encode(s.structure_hash, 'hex'),
                        encode(s.rates_hash, 'hex'), p.publication_id, encode(x.file_hash, 'hex'), encode(c.certificate_sha256, 'hex')
                 from ul.certification c join ul.snapshot s on s.tenant_id = c.tenant_id and s.snapshot_id = c.snapshot_id
                 join ul.publication p on p.tenant_id = c.tenant_id and p.publication_id = c.publication_id
                 join ul.export_run x on x.tenant_id = c.tenant_id and x.export_run_id = c.export_run_id
                 where c.tenant_id = ul.t() and c.certificate_id = %s""", (cert,))[0]
    R['certificate_recomputed'] = hashlib.sha256('|'.join(str(v) for v in row[:8]).encode()).hexdigest() == row[8]
    R['manifest_hash_matches'] = hashlib.sha256(b['manifest_text'].encode()).hexdigest() == row[1]
    R['file_hash_matches'] = x['file_sha256'] == row[7]
    R['certified_once'] = refused(s, lambda: s.q("select ul.certify(%s, %s, %s)", (sid, x['export_run'], P['Approver'])), 'duplicate key')
    # point in time: plan input booked later changes the live plan, never the certified version or its export
    W = Writer(s, e)
    W.add('Opex', 'Plan', 'FY2026 P05', 'OpsUS', 'Rent', 777_00, 'USD',
          {'CostCentre': next(e.code[k[2]] for m, a, k, pid, amt, how in Calc(Engine(s), 'Plan').rows('Opex') if a == 'Rent' and e.code[k[0]] == 'OpsUS')})
    W.flush()
    x2 = export_snapshot(Engine(s), sid, 'plan_version_csv', 'FILE', P['Admin'], folder + '/again', reproduces=x['export_run'])
    R['reexport_byte_identical'] = x2['file_sha256'] == x['file_sha256']
    R['parquet'] = parquet_export(s, sid, b, snap_tot, x, P, folder)
    R['live_plan_moved'] = Calc(Engine(s), 'Plan').total('Opex', 'Rent') != sum(int(l.split('|')[6]) for l in b['rows'] if l.split('|')[:2] == ['Opex', 'Rent'])
    # decision 111: a rule changed after the snapshot's commit. A run as at that commit still runs the old rules (its hash is
    # the manifest's and its rows are the snapshot's), while a run now runs the new ones.
    from ulp.rules import plan_lines
    La = Loader(s, actor=P['Admin']); La.app = 1
    La.apply({'_replace': True, 'definitions': [{'kind': 'rule', 'code': 'wf_benefits', 'lang': 'ulr',
              'source': 'rule wf_benefits\n  model Workforce\n  Benefits = Salaries * Benefit_Rate[CostCentre = none, Position = none] * 3\nend'}]}, 'rule change after the snapshot')
    s.commit()
    then, now = Calc(Engine(s), 'Plan', tx=b['manifest']['as_of_tx']), Calc(Engine(s), 'Plan')
    p0, p1 = s.q("select period_from_id, period_to_id from ul.snapshot where tenant_id = ul.t() and snapshot_id = %s", (sid,))[0]
    R['rules_as_at_commit'] = dict(hash_is_manifests=bytes(then.rules_hash).hex() == b['manifest']['rules_run_sha256'], hash_moved=then.rules_hash != now.rules_hash,
                                   rows_are_snapshots=hashlib.sha256('\n'.join(plan_lines(then, p0, p1)[0]).encode()).hexdigest() == b['manifest']['content_sha256'],
                                   live_benefits_moved=now.total('Workforce', 'Benefits') != then.total('Workforce', 'Benefits'))
    R['rules_as_at_commit']['ok'] = all(R['rules_as_at_commit'].values())
    ops = next(i for i, c_ in Engine(s).code.items() if c_ == 'OpsUS')
    R['partial_calc_not_cached'] = refused(s, lambda: Calc(Engine(s), 'Plan', entities=[ops]).cache(), 'some entities only')
    # an export that does not reconcile to its snapshot is refused
    bad = dict(snap_tot); k0 = next(iter(bad)); bad[k0] += 1
    R['export_totals_differ_refused'] = refused(s, lambda: s.q("""insert into ul.export_run (tenant_id, export_run_id, export_definition_id, as_of_tx, rule_set_hash, engine_hash, mode,
          target_system_id, status, row_count, control_totals, file_hash, manifest, manifest_hash, requested_by, tx, snapshot_id, basis, content_hash, writer)
          select tenant_id, gen_random_uuid(), export_definition_id, as_of_tx, rule_set_hash, engine_hash, 'full', target_system_id, 'built', row_count, %s,
                 '\\x00', manifest, manifest_hash, requested_by, tx, snapshot_id, basis, content_hash, writer
          from ul.export_run where tenant_id = ul.t() and export_run_id = %s""", (json.dumps(bad), x['export_run'])), 'control totals differ')
    R['ok'] = ok(R)
    return R


def parquet_export(s, sid, b, snap_tot, x, P, folder):
    """Decision 128: the same certified snapshot as one Parquet file. Skipped, and says so, where pyarrow is not installed;
    CI installs it (make deps-parquet), so there a missing pyarrow fails the check instead of skipping it."""
    try:
        import pyarrow
    except ImportError:
        return False if os.environ.get('CI') else 'skipped: pyarrow is not installed'
    import duckdb
    from ulp.rules import export_snapshot, parquet_rows
    q = export_snapshot(Engine(s), sid, 'plan_version_parquet', 'FILE', P['Admin'], folder + '/parquet')
    rows, meta = parquet_rows(q['path'])
    con = duckdb.connect()
    got = {f'{m}|{a}|{u}': int(v) for m, a, u, v in con.execute(
        "select model, account, unit, sum(amount)::hugeint from read_parquet(?) group by 1, 2, 3", [q['path']]).fetchall()}
    types = dict(con.execute("select column_name, column_type from (describe select * from read_parquet(?))", [q['path']]).fetchall())
    run = s.q("""select encode(content_hash, 'hex'), writer, row_count from ul.export_run where tenant_id = ul.t() and export_run_id = %s""", (q['export_run'],))[0]
    q2 = export_snapshot(Engine(s), sid, 'plan_version_parquet', 'FILE', P['Admin'], folder + '/parquet-again', reproduces=q['export_run'])
    tampered = dict(zip(('content', 'writer', 'rows'), run))
    R = dict(rows=len(rows), writer=q['writer'], bytes=os.path.getsize(q['path']), csv_bytes=os.path.getsize(x['path']),
             rows_are_the_snapshots=rows == b['rows'],
             same_logical_content_as_csv=q['content_sha256'] == b['manifest']['content_sha256'] == tampered['content'],
             metadata_names_snapshot=meta.get('ul.snapshot') == str(sid) and meta.get('ul.content_sha256') == q['content_sha256'],
             duckdb_totals_are_control_totals=got == {k: int(v) for k, v in snap_tot.items()},
             amount_is_exact_integer=types.get('amount') == 'BIGINT',
             reexport_byte_identical=q2['file_sha256'] == q['file_sha256'],
             recorded_writer=tampered['writer'] == q['writer'] and tampered['rows'] == len(rows))
    R['ok'] = all(v for k, v in R.items() if isinstance(v, bool))
    return R


# ================================================================================================ H. small items
def small_items():
    from tests.t14_ledger_api import su
    R = {}
    s, e, g, same, L = build('small', OUT, clearance='restricted')
    P, C = logins(s, e, ('Admin', 'Planner', 'Approver'))
    pl = C['Planner']
    v = lambda sql, *a: [None if x is None else float(x) for x in pl.execute(sql, a).fetchone()]
    R['variance'] = dict(
        expense_up=v("select * from ledger.account_variance('Salaries', 110, 100)") == [10.0, 10.0, -10.0, -10.0],
        revenue_down=v("select * from ledger.account_variance('Revenue', 90, 120)") == [-30.0, -25.0, -30.0, -25.0],
        negative_baseline=v("select * from ledger.variance(-80, -100, 1)") == [20.0, 20.0, 20.0, 20.0],
        zero_baseline_has_no_percent=v("select * from ledger.variance(50, 0, -1)") == [50.0, None, -50.0, None],
        rounded_to_4_places=v("select pct from ledger.variance(1, 3, 1)") == [-66.6667])
    pl.rollback()
    # close status on the default close calendar (9 tasks, 28 hours, critical path T01 T02 T04 T07 T08 T09)
    A = P['Admin']

    def mark(task, status, entity='OpsUS', per='FY2026 P06'):
        s.q("""insert into ul.close_task_event (tenant_id, period_id, entity_id, task_id, status, actor_id, tx)
               values (ul.t(), %s, (select member_id from ul.member where tenant_id = ul.t() and code = %s),
                       (select member_id from ul.member where tenant_id = ul.t() and code = %s), %s, %s, ul.begin_commit(%s, 'config', '\\x08'))""",
            (e.pid[per], entity, task, status, A, A))
        s.commit()
    st = lambda: {r[0]: r[1:] for r in s.q("select * from ul.close_status(1, 'FY2026 P06', 'OpsUS')")}
    R['all_not_started'] = all(x[0] == 'not_started' for x in st().values()) and len(st()) == 9
    R['done_before_its_needs_refused'] = refused(s, lambda: mark('T04_IC_Matching', 'done'), 'T04_IC_Matching cannot be done before T02_Accruals')
    for t in ('T01_Subledger_Cutoff', 'T02_Accruals', 'T03_Bank_Reconciliations'):
        mark(t, 'done')
    mark('T05_FX_Rates', 'started')
    x = st()
    R['status_after_three'] = {k: v[0] for k, v in x.items()}
    R['done_count'] = sum(1 for v in x.values() if v[0] == 'done') == 3
    R['waits_for_named'] = x['T07_Consolidation'][1] == 'T04_IC_Matching, T06_Translation' and x['T06_Translation'][1] == 'T05_FX_Rates'
    crit_left = sum(float(v[2]) for k, v in x.items() if v[3] and v[0] != 'done')
    R['critical_hours_left'] = crit_left == 28 - 8 - 6
    R['reopen_with_done_dependent_refused'] = refused(s, lambda: mark('T01_Subledger_Cutoff', 'reopened'), 'while T02_Accruals, T03_Bank_Reconciliations is done')
    R['other_entity_separate'] = all(v[0] == 'not_started' for v in {r[0]: r[1:] for r in s.q("select * from ul.close_status(1, 'FY2026 P06', 'OpsEU')")}.values())
    mark('T03_Bank_Reconciliations', 'reopened')
    R['reopen_leaf_accepted'] = st()['T03_Bank_Reconciliations'][0] == 'reopened'
    # go-live: the default passes its checks and goes live
    R['go_live_checks_default'] = s.q("select * from ul.go_live_checks(1)")
    R['default_goes_live'] = s.one("select ul.go_live(%s)", (A,)) is not None
    s.commit()
    # the Apple-like company has two stores whose location is not their cost centre's: go-live names them
    c = COMPANIES['apple_like']
    s2, e2, g2, same2, L2 = build('apple_live', c['outline'], extension=c['ext'], ext_master=c['master'](), data=False)
    A2 = s2.one("select principal_id from ul.principal where tenant_id = ul.t() and display_name = 'Admin'")
    chk = s2.q("select * from ul.go_live_checks(1)")
    R['apple_conflicts'] = [list(r) for r in chk]
    R['apple_go_live_refused'] = refused(s2, lambda: s2.q("select ul.go_live(%s)", (A2,)), 'go-live refused: plan_combination_conflict')
    # the two stores' cost centres, and the positions on them, which reach a location both ways
    R['apple_conflicts_named'] = (sorted(r[1].split(' ')[1] for r in chk if r[1].startswith('CostCentre')) == ['CC_Devices_Inc_03', 'CC_Devices_Japan_03']
                                  and all(r[0] == 'plan_combination_conflict' for r in chk))
    R['ok'] = ok(R)
    return R


# ================================================================================================ I. grids
def grids():
    R = {}
    s, e, g, same, L = build('grids', OUT, clearance='restricted')
    add_projects(s, e)
    e = Engine(s)
    X, n = plan_data(s, e)
    opex_actuals(s, e, g)
    e = Engine(s)
    P, C = logins(s, e, ('Admin', 'Planner', 'Approver'))
    s.q("update ul.principal set clearance = 'personal' where tenant_id = ul.t() and display_name = 'Approver'"); s.commit()
    La = Loader(s, actor=P['Admin']); La.app = 1
    La.apply({'definitions': [
        dict(kind='grid', code='opex_by_cc', source='calculated', model='Opex', scenarios=['Plan'], **{'from': 'FY2026 P01', 'to': 'FY2026 P03'},
             rows=['Entity', 'CostCentre', 'Account'], columns='Period', filters={'Account': ['Salaries', 'Benefits']}, page_size=10),
        dict(kind='grid', code='pay_by_position', source='calculated', model='Workforce', scenarios=['Plan'], **{'from': 'FY2026 P01', 'to': 'FY2026 P01'},
             rows=['Entity', 'Position'], columns='Period', filters={'Account': ['Salaries']}),
        dict(kind='grid', code='rent_actual_vs_plan', source='ledger', scenarios=['Actual', 'Plan'], **{'from': 'FY2026 P01', 'to': 'FY2026 P06'},
             rows=['Entity', 'Account'], columns='Scenario', filters={'Account': ['Rent', 'Travel_Expense', 'Other_Opex']},
             variance={'observed': 'Actual', 'baseline': 'Plan'}),
        dict(kind='grid', code='opex_input', source='ledger', scenarios=['Plan'], **{'from': 'FY2026 P07', 'to': 'FY2026 P07'},
             rows=['Entity', 'CostCentre', 'Account'], columns='Period', writable={'model': 'Opex', 'accounts': ['Rent', 'Other_Opex']})]}, 'grids')
    s.commit()
    c = Calc(e, 'Plan')
    pl, ap = C['Planner'], C['Approver']
    R['not_cached_refused'] = refused(pl, lambda: pl.execute("select * from ledger.pivot('opex_by_cc')"), 'not calculated under the rules in force')
    t0 = time.time()
    # decision 122: the full calculation and one view per clearance readers hold (internal, personal)
    views = cache_views(e, 'Plan')
    R['cache'] = views[0]
    s.commit()
    R['cache_seconds'] = round(time.time() - t0, 2)
    piv = lambda c_, *a: c_.execute("select row_no, row_key, cells, total_rows, hidden_detail, as_of_tx from ledger.pivot(%s, %s, %s, %s, %s)", a).fetchall()
    rows = piv(ap, 'opex_by_cc', '{}', '[]', 1, 1000)
    ap.commit()
    exp = defaultdict(int)
    for k, v in X.items():
        if k[0] == 'Opex' and k[1] in ('Salaries', 'Benefits') and k[4] in ('FY2026 P01', 'FY2026 P02', 'FY2026 P03'):
            cc = dict(k[3]).get('CostCentre')
            exp[(k[2], cc, k[1], k[4])] += v
    got = {}
    for rn, rk, cells, tot, hid, tx in rows:
        for per, amt in cells.items():
            got[(rk['Entity'], rk['CostCentre'], rk['Account'], per)] = int(amt)
    R['calculated_grid_equals_cells'] = dict(rows=len(rows), cells=len(got), different=sum(1 for k in set(exp) | set(got) if exp.get(k) != got.get(k)))
    R['calculated_grid_equals_cells']['ok'] = R['calculated_grid_equals_cells']['different'] == 0 and len(got) > 20
    R['as_of_reported'] = rows[0][5] == R['cache']['as_of_tx']
    # sorted by a column, biggest first, and paged
    full = piv(ap, 'opex_by_cc', '{}', json.dumps([{'by': 'col:FY2026 P02', 'dir': 'desc'}]), 1, 1000)
    vals = [float(r[2].get('FY2026 P02') or 0) for r in full]
    R['sorted_desc'] = vals == sorted(vals, reverse=True)
    p2 = piv(ap, 'opex_by_cc', '{}', json.dumps([{'by': 'col:FY2026 P02', 'dir': 'desc'}]), 2, 5)
    R['page_2_is_rows_6_to_10'] = [r[1] for r in p2] == [r[1] for r in full[5:10]] and p2[0][0] == 6 and p2[0][3] == len(full)
    # decision 95: a calculated grid's cursor continues the same calculation (page 2 by cursor = rows 6 to 10, same as_of_tx)
    pc = lambda *a_: ap.execute("select row_key, as_of_tx, next_cursor from ledger.pivot(%s, %s, %s, %s, %s)", a_).fetchall()
    c1 = pc('opex_by_cc', '{}', json.dumps([{'by': 'col:FY2026 P02', 'dir': 'desc'}]), 1, 5)
    c2 = pc('opex_by_cc', json.dumps({'cursor': c1[-1][2]}), '[]', 1, None)
    ap.commit()
    R['calculated_cursor_continues'] = [r[0] for r in c2] == [r[1] for r in full[5:10]] and c2[0][1] == c1[0][1] == full[0][5]
    p_sorted_rows = piv(ap, 'opex_by_cc', '{}', json.dumps([{'by': 'row:CostCentre', 'dir': 'desc'}, {'by': 'row:Account'}]), 1, 1000)
    keys = [(r[1]['CostCentre'], r[1]['Account']) for r in p_sorted_rows]
    R['sorted_by_rows'] = keys == sorted(keys, key=lambda x: (tuple(-ord(ch) for ch in x[0]), x[1]))
    flt = piv(ap, 'opex_by_cc', json.dumps({'filters': {'Entity': ['OpsEU']}}), '[]', 1, 1000)
    R['filter_by_entity'] = len(flt) > 0 and all(r[1]['Entity'] == 'OpsEU' for r in flt)
    pl.commit()
    # decision 122: a reader not cleared for positions (the planner, internal) reads the calculation made for their
    # clearance, whose position-level inputs are read as approved; nothing is approved here, so pay is not in it.
    # The approver (personal) reads the full figures, position by position
    hid_rows = piv(pl, 'pay_by_position', '{}', '[]', 1, 1000)
    clr_rows = piv(ap, 'pay_by_position', '{}', '[]', 1, 1000)
    pl.commit(); ap.commit()
    tot = lambda rows: sum(float(v) for r in rows for v in r[2].values())
    iv = next(v for v in views if v['view'] == 'internal')
    vc = Calc(Engine(s), 'Plan', view='internal')
    vtot = sum(amt for m, a, k, pid, amt, how in vc.rows('Workforce') if a == 'Salaries' and pid == e.pid['FY2026 P01'])
    R['views_cached'] = sorted(v['view'] or 'full' for v in views)
    R['d122_uncleared_reads_its_view'] = (all(r[1]['Position'] is None for r in hid_rows) and tot(hid_rows) == vtot < tot(clr_rows)
                                          and iv['hidden_tx'] is None and all(r[1]['Position'] for r in clr_rows))
    hx = pl.execute("select hidden_as_of from ledger.pivot('pay_by_position')").fetchone(); pl.commit()
    R['d122_hidden_as_of_says_nothing_approved'] = hx is None or hx[0] == {'Plan': None}
    # actual against plan from the ledger with variance: delta, percentage and direction worked out here
    av = piv(pl, 'rent_actual_vs_plan', '{}', json.dumps([{'by': 'variance:pct', 'dir': 'desc'}]), 1, 100)
    pl.commit()
    good = both = 0
    for rn, rk, cells, tot_, hid, tx in av:
        var = cells['variance']
        if cells.get('Actual') is None or cells.get('Plan') is None:
            # decision 92: a missing side is blank, never worked out against zero
            good += all(var[k] is None for k in ('delta', 'pct', 'favourable', 'favourable_pct')); continue
        both += 1
        a_, b_ = float(cells['Actual']), float(cells['Plan'])
        exp_pct = None if b_ == 0 else round(100 * (a_ - b_) / abs(b_), 4)
        good += (float(var['delta']) == a_ - b_ and (var['pct'] is None and exp_pct is None or abs(float(var['pct']) - exp_pct) < 1e-9)
                 and float(var['favourable']) == -(a_ - b_))
    R['variance_rows'] = dict(rows=len(av), both_sides=both, right=good, ok=good == len(av) and both > 3)
    pcts = [float(r[2]['variance']['pct']) for r in av if r[2]['variance']['pct'] is not None]
    R['sorted_by_variance_pct'] = pcts == sorted(pcts, reverse=True)
    # write-back through a form: its accounts only, booked as Opex input with every check of a submission
    cc = [e.code[k[2]] for m, a, k, pid, amt, how in c.rows('Opex') if a == 'Rent' and e.code[k[0]] == 'OpsUS'][0]
    cells = [dict(scenario='Plan', period='FY2026 P07', entity='OpsUS', account=acc, dims={'CostCentre': cc}, amount=amt) for acc, amt in (('Rent', 1234_56), ('Other_Opex', 99_00))]
    pl.execute("select ledger.submit_form(%s, 'opex_input', %s)", (str(uuid.uuid4()), json.dumps(cells))); pl.commit()
    back = piv(pl, 'opex_input', json.dumps({'filters': {'CostCentre': [cc]}}), '[]', 1, 100)
    pl.commit()
    gotf = {r[1]['Account']: float(r[2]['FY2026 P07']) for r in back}
    R['form_written_and_read_back'] = gotf.get('Rent', 0) >= 1234_56 and gotf.get('Other_Opex', 0) >= 99_00
    R['form_booked_in_opex'] = s.one("""select m.code from ul.claim c join ul.model m on m.tenant_id = c.tenant_id and m.model_id = c.model_id
                                        where c.tenant_id = ul.t() and c.amount = 123456 order by c.tx desc limit 1""") == 'Opex'
    R['form_refuses_other_account'] = refused(pl, lambda: pl.execute("select ledger.submit_form(%s, 'opex_input', %s)",
                                                                     (str(uuid.uuid4()), json.dumps([dict(cells[0], account='Salaries')]))), 'not writable in form opex_input')
    # decision 112: the form's save changed the Plan claims after the cached calculation, so a fresh read of the calculated
    # grid is refused (it would show figures without the save) until the engine calculates it again at a later commit
    R['stale_after_input_refused'] = refused(ap, lambda: ap.execute("select * from ledger.pivot('opex_by_cc')"), 'inputs changed at commit')
    R['cursor_still_reads_its_calculation'] = len(pc('opex_by_cc', json.dumps({'cursor': c1[-1][2]}), '[]', 1, None)) == 5
    pl.commit()
    again = cache_views(Engine(s), 'Plan')[0]; s.commit()
    R['fresh_after_recalculation'] = piv(ap, 'opex_by_cc', '{}', '[]', 1, 1000)[0][5] == again['as_of_tx'] > R['cache']['as_of_tx']
    ap.commit()
    R['form_refuses_wrong_combination'] = refused(pl, lambda: pl.execute("select ledger.submit_form(%s, 'opex_input', %s)",
                                                                         (str(uuid.uuid4()), json.dumps([dict(cells[0], entity='OpsEU')]))), 'not a combination the links allow')
    # a rule change makes the cache stale: the grid refuses until the engine calculates again
    La.apply({'_replace': True, 'definitions': [{'kind': 'rule', 'code': 'wf_benefits', 'lang': 'ulr',
              'source': 'rule wf_benefits\n  model Workforce\n  Benefits = Salaries * Benefit_Rate[CostCentre = none, Position = none] * 2\nend'}]}, 'rule change')
    s.commit()
    R['stale_after_rule_change'] = refused(ap, lambda: ap.execute("select * from ledger.pivot('opex_by_cc')"), 'not calculated under the rules in force')
    R['cursor_refused_after_rule_change'] = refused(ap, lambda: ap.execute("select * from ledger.pivot('opex_by_cc', %s)", (json.dumps({'cursor': c1[-1][2]}),)),
                                                    'rules changed since this page was read')
    cache_views(Engine(s), 'Plan')
    s.commit()
    after = piv(ap, 'opex_by_cc', '{}', '[]', 1, 1000)
    ap.commit()
    ben = lambda rows: sum(float(v) for r in rows if r[1]['Account'] == 'Benefits' for v in r[2].values())
    R['recalculated_after_rule_change'] = abs(ben(after) - 2 * ben(rows)) <= len(after) * 3
    R['ok'] = ok(R)
    return R


SECTIONS = {'A': [('contracts_default', contracts_default), ('contracts_companies', contracts_companies)],
            'B': [('rule_language', rule_language)], 'C': [('goal_seeking', goal_seeking)],
            'D': [('rolling_forecast', rolling_forecast)], 'E': [('staging', staging)],
            'F': [('promotion', promotion)], 'G': [('certified_publication', certified_publication)],
            'H': [('small_items', small_items)], 'I': [('grids', grids)]}

if __name__ == '__main__':
    want = sys.argv[1:] or list(SECTIONS)
    out_path = f'{RESULTS}/t18_capability_gaps.json'
    R = json.load(open(out_path)) if os.path.exists(out_path) else {}
    for sec in want:
        sec, _, only = sec.partition(':')
        for name, fn in SECTIONS[sec]:
            if only and name != only:
                continue
            t0 = time.time()
            try:
                R[name] = fn()
            except Exception as x:
                import traceback
                traceback.print_exc()
                R[name] = dict(ok=False, error=str(x).split('\n')[0])
            R[name]['_seconds'] = round(time.time() - t0, 1)
            print(name, 'OK' if R[name].get('ok') else 'FAILED', R[name]['_seconds'], 's', flush=True)
    R['ok'] = all(v.get('ok') for k, v in R.items() if isinstance(v, dict))
    json.dump(R, open(out_path, 'w'), indent=1, default=str)
    print('ALL OK' if R['ok'] else 'FAILURES')
    sys.exit(0 if R['ok'] else 1)
