"""Test-data generator: balanced local-currency claims for any company built on the default model.
It reads the company's own links (position -> CC -> entity, counterparty -> entity, ownership) so the data is
consistent with its structure, then plants the errors a test asks for. Not platform code."""
import random
from collections import defaultdict
from fractions import Fraction as F

SCALE = {'JPY': 1}


class Gen:
    def __init__(self, s, eng, seed=7, periods=6, fy=2026):
        self.s, self.e, self.r = s, eng, random.Random(seed)
        self.fy = fy
        self.per = [p for p in eng.periods if p[2] == fy][:periods]
        self.prev_close = [p for p in eng.periods if p[2] == fy - 1][-1]
        self.rows = []
        self.cur = {eng.code[m]: eng.unit_code[u] for m, u in eng.entity_currency().items()}
        self.cur_from = {}      # {entity: (first period start, currency)}: a change of functional currency or a merger
        self.uc = eng.unit_code
        self.m = {v: k for k, v in eng.code.items()}
        self.actor = s.one("select principal_id from ul.principal where tenant_id = ul.t() order by display_name limit 1")
        self.model = s.one("select model_id from ul.model where tenant_id = ul.t() and kind = 'close'")
        self.slot = {d: 'd%d' % sl for d, sl in eng.slot.items()}

    # ------------------------------------------------------------------ rates
    def make_rates(self, base):
        """base: {currency: rate to reporting at the prior year end}. Random walk, average between closings."""
        rs = self.s.one("select scenario_id from ul.scenario where tenant_id = ul.t() and purpose = 'rate_set'")
        rep = self.e.rep_unit
        tx = self.s.begin(self.actor, 'load', 'rates')
        for c, b in base.items():
            u = [k for k, v in self.uc.items() if v == c][0]
            if u == rep:
                continue
            r = F(b)
            close = {self.prev_close[0]: r}
            self.s.q("insert into ul.rate (tenant_id, rate_scenario_id, from_unit_id, to_unit_id, period_id, rate_type, value, tx_from) values (ul.t(), %s, %s, %s, %s, 'closing', %s, %s)",
                     (rs, u, rep, self.prev_close[0], float(r), tx))
            prev = r
            for p in self.per:
                nr = prev * F(1000 + self.r.randint(-30, 30), 1000)
                avg = (prev + nr) / 2
                self.s.q("insert into ul.rate (tenant_id, rate_scenario_id, from_unit_id, to_unit_id, period_id, rate_type, value, tx_from) values (ul.t(), %s, %s, %s, %s, 'closing', %s, %s), (ul.t(), %s, %s, %s, %s, 'average', %s, %s)",
                         (rs, u, rep, p[0], round(float(nr), 9), tx, rs, u, rep, p[0], round(float(avg), 9), tx))
                prev = nr
        self.e.__init__(self.s, self.e.app)

    def rate(self, cur, pid, typ='average'):
        u = [k for k, v in self.uc.items() if v == cur][0]
        return self.e.rate(u, pid, typ)

    # ------------------------------------------------------------------ posting
    def cur_of(self, ent, pid):
        c = self.cur_from.get(ent)
        if c and self.e.pend[pid] >= c[0]:
            return c[1]
        return self.cur[ent]

    def post(self, ent, acc, amt, pid, flow='F_MVT', cp=None, dims=None, scen='Actual', origin='O_LEDGER', book=None):
        if amt == 0:
            return
        # a count or quantity account is posted in its own unit (headcount in EA), money in the entity's currency;
        # found 2026-12-19 by the rule part of the engine: headcount had been posted in the entity's currency
        if not hasattr(self, '_acc_unit'):
            self._acc_unit = dict(self.s.q("select member_id, default_unit_id from ul.member where tenant_id = ul.t() and default_unit_id is not null"))
        u = self._acc_unit.get(self.m[acc])
        if u is None:
            cur = self.cur_of(ent, pid)
            u = [k for k, v in self.uc.items() if v == cur][0]
        d = dict.fromkeys(['d1', 'd2', 'd3', 'd4', 'd5', 'd6'])
        for k, v in (dims or {}).items():
            d[self.slot[k] if k in self.slot else k] = self.m[v] if isinstance(v, str) else v
        self.rows.append((scen, pid, self.m[ent], self.m[acc], self.e.flow[flow], self.e.origin[origin],
                          self.m[cp] if cp else None, d['d1'], d['d2'], d['d3'], d['d4'], d['d5'], d['d6'], u, int(amt),
                          self.m[book] if book else None))

    def jrn(self, ent, pid, dr, cr, amt, **kw):
        """Two-line balanced journal: debit account dr, credit account cr. dr/cr may be (account, extra kwargs)."""
        for side, sign in ((dr, 1), (cr, -1)):
            acc, extra = (side if isinstance(side, tuple) else (side, {}))
            args = dict(kw)
            args.update(extra)
            self.post(ent, acc, sign * amt, pid, **args)

    def flush(self, kind='fact'):
        tx = self.s.begin(self.actor, 'load', 'claims')
        cls = dict(self.s.q("select scenario_id, scenario_class from ul.scenario where tenant_id = ul.t()"))
        sid = dict(self.s.q("select code, scenario_id from ul.scenario where tenant_id = ul.t()"))
        fy = dict(self.s.q("select period_id, fiscal_year from ul.period where tenant_id = ul.t()"))
        # COPY is refused under row-level security, so insert in batches
        rows = []
        for (scen, pid, e, a, f, o, c, d1, d2, d3, d4, d5, d6, u, amt, book) in self.rows:
            s_id = sid[scen]
            rows.append((self.s.tenant, cls[s_id], fy[pid], tx, self.e.app, self.model, s_id, pid, e, a, f, o, c, d1, d2, d3, d4, d5, d6, u, amt,
                         'input' if cls[s_id] in ('plan', 'forecast') else kind, book))
        self.s._ensure()
        self.s.cur.executemany("""insert into ul.claim (tenant_id, scenario_class, fiscal_year, tx, application_id, model_id, scenario_id, period_id, entity_id,
                                account_id, flow_id, origin_id, counterparty_id, d1, d2, d3, d4, d5, d6, unit_id, amount, kind, book_id)
                                values (%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s)""", rows)
        n = len(self.rows)
        self.rows = []
        return n, tx

    # ------------------------------------------------------------------ a company's year
    def run(self, outline, plants=(), te_rate=1.0, plan=True):
        e = self.e
        date0 = self.per[0][4]
        st = e.structure(date0)
        L = e.links(date0)
        lt = {code: lid for lid, code, *_ in e.ltypes}
        pos_cc = defaultdict(list)
        cc_ent, cc_fn = {}, {}
        for ltid, f, q, t, p, w, props, stg in L:
            if ltid == lt['position_cc']:
                pos_cc[f].append((t, F(w)))
            elif ltid == lt['cc_entity']:
                cc_ent[f] = t
            elif ltid == lt['cc_function']:
                cc_fn[f] = t
        code = e.code
        ents = [x[0] for x in outline['entities']]
        open_sc = {}
        r = self.r
        p1 = self.per[0][0]
        for ent, cur, inv, sh, meth, seg in outline['entities']:
            k = SCALE.get(cur, 100)
            sc = r.randint(50, 200) * 100_000 * k
            re = r.randint(20, 120) * 100_000 * k
            open_sc[ent] = (sc, re)
            cash, ar, ppe = r.randint(30, 90) * 100_000 * k, r.randint(10, 60) * 100_000 * k, r.randint(50, 150) * 100_000 * k
            ad = -ppe // 4
            ap = -r.randint(10, 40) * 100_000 * k
            debt = -(cash + ar + ppe + ad + ap - sc - re)
            for a, v in (('Cash', cash), ('Receivables', ar), ('PPE', ppe), ('Accumulated_Depreciation', ad), ('Payables', ap),
                         ('Debt', debt), ('Share_Capital', -sc), ('Retained_Earnings', -re)):
                self.post(ent, a, v, p1, flow='F_OPEN')
        # investments in subsidiaries at the opening rate (goodwill = rate and rounding differences only)
        for ent, cur, inv, sh, meth, seg in outline['entities']:
            if not inv or outline.get('since', {}).get(ent):
                continue
            sc, re = open_sc[ent]
            v = F(sc + re) * F(sh) * self.rate(cur, self.prev_close[0], 'closing') / self.rate(self.cur[inv], self.prev_close[0], 'closing')
            v = int(v) // 100 * 100
            self.post(inv, 'Investment', v, p1, flow='F_OPEN', cp='IC_' + ent)
            self.post(inv, 'Debt', -v, p1, flow='F_OPEN')
        prods = [p for ps in outline.get('products', {}).values() for p in ps]
        for p in self.per:
            pid = p[0]
            for ent, cur, inv, sh, meth, seg in outline['entities']:
                k = SCALE.get(cur, 100)
                if prods and not outline.get('holding', {}).get(ent):
                    for prod in r.sample(prods, min(3, len(prods))):
                        amt = r.randint(100, 900) * 1000 * k
                        self.jrn(ent, pid, 'Receivables', ('Revenue', {'dims': {'Product': prod}}), amt)
                        self.jrn(ent, pid, ('COGS', {'dims': {'Product': prod}}), 'Inventory', amt * r.randint(30, 60) // 100)
                self.jrn(ent, pid, 'Cash', 'Receivables', r.randint(50, 400) * 1000 * k)
                self.jrn(ent, pid, 'Depreciation', 'Accumulated_Depreciation', r.randint(5, 30) * 1000 * k)
            for pos, ccs in pos_cc.items():
                for cc, w in ccs:
                    ent = code[cc_ent[cc]]
                    k = SCALE.get(self.cur[ent], 100)
                    pay = int(r.randint(5000, 20000) * k * w)
                    dims = {'CostCentre': code[cc], 'Position': code[pos]}
                    self.jrn(ent, pid, ('Salaries', {'dims': dims}), 'Accrued_Payroll', pay)
                    self.post(ent, 'Headcount', int(100 * w), pid, dims=dims)
                    if r.random() < te_rate:
                        self.jrn(ent, pid, ('Travel_Expense', {'dims': dims}), 'Payables', r.randint(50, 2000) * k)
            for ent in ents:
                k = SCALE.get(self.cur[ent], 100)
                self.jrn(ent, pid, 'Accrued_Payroll', 'Cash', r.randint(10, 40) * 1000 * k)
            # intercompany trade, both sides agreeing in reporting currency at the month's average rate
            for seller, buyer in outline.get('ic', []):
                amt = r.randint(20, 200) * 1000 * SCALE.get(self.cur_of(seller, pid), 100)
                self.jrn(seller, pid, ('IC_Receivable', {'cp': 'IC_' + buyer}), ('IC_Revenue', {'cp': 'IC_' + buyer}), amt)
                b_amt = int(F(amt) * self.rate(self.cur_of(seller, pid), pid) / self.rate(self.cur_of(buyer, pid), pid))
                self.jrn(buyer, pid, ('IC_Cost', {'cp': 'IC_' + seller}), ('IC_Payable', {'cp': 'IC_' + seller}), b_amt)
        # dividends: payer declares, payee books income at a slightly different spot rate (a real difference)
        for payer, pi, payee, amt in outline.get('dividends', []):
            pid = self.per[pi][0]
            sh = [x for x in outline['entities'] if x[0] == payer][0][3]
            to_parent = int(amt * F(sh))
            self.jrn(payer, pid, ('Dividends_Declared', {'cp': 'IC_' + payee}), 'Cash', to_parent)
            if to_parent != amt:
                self.jrn(payer, pid, 'Dividends_Declared', 'Cash', amt - to_parent)
            spot = self.rate(self.cur_of(payer, pid), pid) * F(1000 + 4, 1000)
            recv = int(F(to_parent) * spot / self.rate(self.cur_of(payee, pid), pid))
            self.jrn(payee, pid, 'Cash', ('Dividend_Income', {'cp': 'IC_' + payer}), recv)
        for pl in plants:
            self.plant(pl)
        if plan:
            for p in [q for q in e.periods if q[2] == self.fy]:
                for pos, ccs in list(pos_cc.items())[:200]:
                    for cc, w in ccs:
                        ent = code[cc_ent[cc]]
                        dims = {'CostCentre': code[cc], 'Position': code[pos]}
                        self.post(ent, 'Salaries', int(10000 * SCALE.get(self.cur[ent], 100) * w), p[0], dims=dims, scen='Plan')
        return self.flush()

    def plant(self, pl):
        k = pl['kind']
        pid = self.per[pl.get('period', len(self.per) - 1)][0]
        if k == 'te_wrong_cc':          # T&E for a position booked to a CC it is not assigned to
            self.jrn(pl['entity'], pid, ('Travel_Expense', {'dims': {'CostCentre': pl['cc'], 'Position': pl['position']}}), 'Payables', 123_45)
        elif k == 'cc_wrong_entity':    # a CC's cost booked in an entity that is not its legal home
            self.jrn(pl['entity'], pid, ('Rent', {'dims': {'CostCentre': pl['cc']}}), 'Payables', 999_00)
        elif k == 'payroll_wrong_cc':   # payroll for a position booked to another CC
            self.jrn(pl['entity'], pid, ('Salaries', {'dims': {'CostCentre': pl['cc'], 'Position': pl['position']}}), 'Accrued_Payroll', 8_000_00)
        elif k == 'payroll_no_staff':   # pay booked on a cost centre that no position is assigned to
            self.jrn(pl['entity'], pid, ('Salaries', {'dims': {'CostCentre': pl['cc']}}), 'Accrued_Payroll', 6_500_00)
        elif k == 'ic_not_group':       # an intercompany account booked against a counterparty that is no group entity
            self.jrn(pl['entity'], pid, ('IC_Receivable', {'cp': pl['cp']}), 'Receivables', 4_200_00)
        elif k == 'ic_mismatch':        # the buyer books less than the seller
            self.jrn(pl['buyer'], pid, ('IC_Payable', {'cp': 'IC_' + pl['seller']}), ('IC_Cost', {'cp': 'IC_' + pl['seller']}), pl['amount'])
        elif k == 'raw':
            args = dict(pl['args'])
            if args.get('pid') is None:
                args['pid'] = pid
            self.post(**args)
