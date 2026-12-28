"""Platform engines on top of the link model: statements, translation with CTA by flow, default consolidation
(full / proportional / equity / none from ownership links, IC eliminations at the lowest common parent with
difference lines including dividends, NCI), cash flow with acquisition and disposal adjustments, allocations
(reciprocal), workforce rollups with small-group suppression, and change-set preview.

Every engine reads semantics, roles and declarations. Nothing here names a company, an industry, a dimension
other than the conformed roles, or a link type code: link types are found by semantic and endpoint dims.
"""
from collections import defaultdict
from contextlib import contextmanager
from datetime import timedelta
from decimal import Decimal, ROUND_HALF_EVEN
from fractions import Fraction as F
import math
import hashlib, json
import numpy as np
from ulp import catalogue


def rnd(x):
    """Round a Fraction to an integer, half to even: the one rounding rule of the design, the same as the
    consolidation operator's (decision 58; this used to round half away from zero)."""
    return round(F(x))


def split_exact(parts, keys=None):
    """Integers, one per exact part, that add up to rnd(sum(parts)) exactly: each part's floor, then one unit more
    for the largest remainders. Decision 58: an allocation's lines add to its total. Decision 98: a tie goes to the
    smaller key (text order, as ul.spread), then the earlier part, so the same split in another order lands the cent on
    the same line. All parts negative: split the absolute values and put the sign back, as ul.spread does."""
    parts = [F(p) for p in parts]
    if keys is not None and len(keys) != len(parts):
        raise ValueError('split_exact needs one key for each part')
    if parts and all(p <= 0 for p in parts) and any(p < 0 for p in parts):
        return [-v for v in split_exact([-p for p in parts], keys)]
    target = rnd(sum(parts, F(0)))
    base = [math.floor(p) for p in parts]
    short = target - sum(base)
    order = sorted(range(len(parts)), key=lambda i: (-(parts[i] - base[i]), str(keys[i]) if keys is not None else '', i))
    for i in order[:short]:
        base[i] += 1
    return base


def to_minor(amount, scale):
    """A source amount in major units (text, Decimal or int) as an integer in the unit's minor units (decision 99).
    Refuses an amount with more decimals than the unit carries, so a file never loses a fraction silently."""
    d = Decimal(str(amount))
    q = d.scaleb(int(scale))
    n = q.to_integral_value(rounding=ROUND_HALF_EVEN)
    if n != q:
        raise ValueError(f'{amount} has more decimals than its unit carries ({scale})')
    return int(n)


class Engine:
    def __init__(self, s, app=1, tx=None):
        # decision 200: the catalogue (account classes here) and the rates are read as known at commit tx (now when
        # None), from the catalogue image, the same image a calculation at that commit reads
        self.s, self.app, self.tx = s, app, tx
        q = s.q
        self.catalogue = catalogue.image(s, app, tx)
        self.code = dict(q("select member_id, code from ul.member where tenant_id = ul.t()"))
        self.mdim = dict(q("select member_id, dim_id from ul.member where tenant_id = ul.t()"))
        self.dim_by_code = dict(q("select code, dim_id from ul.dim where tenant_id = ul.t() and application_id = %s", (app,)))
        self.dim_role = dict(q("select dim_id, role from ul.dim where tenant_id = ul.t() and application_id = %s", (app,)))
        self.slot = {c: sl for c, sl in q("select code, slot from ul.dim where tenant_id = ul.t() and application_id = %s and slot is not null", (app,))}
        self.role_dim = {r: d for d, r in self.dim_role.items() if r not in ('custom', 'derived')}
        self.acls = {a: dict(cls=c['cls'], rate=c['rate'], cf=c['cf'], role=c['role']) for a, c in self.catalogue.account_classes().items()}
        self.by_role = defaultdict(list)
        for a, v in self.acls.items():
            self.by_role[v['role']].append(a)
        self.flow = {self.code[m]: m for m in self.members_of('Flow')}
        self.flow_code = {v: k for k, v in self.flow.items()}
        self.origin = {self.code[m]: m for m in self.members_of('Origin')}
        self.rep_unit = s.one("select reporting_unit_id from ul.application where tenant_id = ul.t() and application_id = %s", (app,))
        self.unit_code = dict(q("select unit_id, code from ul.unit where tenant_id = ul.t()"))
        self.unit_kind = dict(q("select unit_id, kind from ul.unit where tenant_id = ul.t()"))
        self.unit_scale = dict(q("select unit_id, scale from ul.unit where tenant_id = ul.t()"))
        # money accounts: what a view that adds accounts together adds when no accounts are named (found 2026-12-19:
        # headcount posted in a currency had been added into profit-centre and functional P&L totals)
        self.money_accounts = [m for m, in q("""select m.member_id from ul.member m join ul.dim d on d.tenant_id = m.tenant_id and d.dim_id = m.dim_id
                                                  and d.role = 'account' where m.tenant_id = ul.t() and ul.member_prop(m.member_id, 'measure_type') = 'money'""")]
        self.periods = q("select period_id, label, fiscal_year, position, starts, ends from ul.period where tenant_id = ul.t() and grain = 'period' order by starts")
        self.pid = {p[1]: p[0] for p in self.periods}
        self.pend = {p[0]: p[5] for p in self.periods}
        self.pprev = {self.periods[i][0]: self.periods[i - 1][0] for i in range(1, len(self.periods))}
        self.ltypes = q("select link_type_id, code, semantic, from_dim_id, to_dim_id, weights from ul.link_type where tenant_id = ul.t() and application_id = %s", (app,))
        self.ltype_code = {r[0]: r[1] for r in self.ltypes}
        # Rates by rate set (decision 100): a scenario reads the set its settings name (scenario_setting.rate_scenario_id); with no set
        # named in scenario_setting, the tenant's only set. With two or more sets and none named, a read refuses instead of mixing them.
        self.rate_sets = defaultdict(lambda: defaultdict(dict))
        for rs, u, p, typ, v in q("""select rate_scenario_id, from_unit_id, period_id, rate_type, value from ul.rate
                                     where tenant_id = ul.t() and (case when %s::bigint is null then tx_to is null else tx @> %s::bigint end)
                                       and to_unit_id = %s""", (tx, tx, self.rep_unit)):
            self.rate_sets[rs][(u, p)][typ] = F(v)
        self.rate_of_scenario = dict(q("""select scenario_id, rate_scenario_id from ul.scenario_setting
                                          where tenant_id = ul.t() and tx_to is null and rate_scenario_id is not null"""))
        self.rates = (next(iter(self.rate_sets.values())) if len(self.rate_sets) == 1 else
                      defaultdict(dict) if not self.rate_sets else None)
        self.scenario = dict(q("select code, scenario_id from ul.scenario where tenant_id = ul.t() and application_id = %s", (app,)))
        self.acc = {self.code[a]: a for a in self.acls}
        self.rate_fallbacks = set()

    # ------------------------------------------------------------------ lookups
    def members_of(self, dim_code):
        d = self.dim_by_code[dim_code]
        return [m for m, dd in self.mdim.items() if dd == d]

    def types(self, semantic, from_role=None, to_role=None, from_dim=None, to_dim=None):
        out = []
        for lt, code, sem, fd, td, w in self.ltypes:
            if sem != semantic:
                continue
            if from_role and self.dim_role.get(fd) != from_role:
                continue
            if to_role and self.dim_role.get(td) != to_role:
                continue
            if from_dim and fd != self.dim_by_code[from_dim]:
                continue
            if to_dim and td != self.dim_by_code[to_dim]:
                continue
            out.append(lt)
        return out

    def links(self, date, cs=None, tx=None):
        return self.s.q("select link_type_id, from_member_id, qualifier_member_id, to_member_id, to_principal_id, weight, props, staged from ul.links_at(%s, %s, %s)", (date, tx, cs))

    def scale_factor(self, unit):
        """Minor units of the reporting currency per minor unit of unit at a rate of 1: a stored rate is quoted per
        major unit (1 JPY = 0.0067 USD), while claims hold minor units (yen at scale 0, cents at scale 2). Decision 99."""
        return F(10) ** (self.unit_scale[self.rep_unit] - self.unit_scale[unit])

    def rates_for(self, scenario):
        """The rate set a read of scenario uses (decision 100)."""
        rs = self.rate_of_scenario.get(scenario)
        if rs is not None:
            return self.rate_sets.get(rs, {})
        if self.rates is None:
            raise ValueError(f'scenario {scenario} names no rate set and {len(self.rate_sets)} rate sets exist: '
                             'set its scenario_setting.rate_scenario_id (decision 100)')
        return self.rates

    def rate(self, unit, period, typ, rates=None):
        """The rate that turns an amount of unit, in its minor units, into reporting-currency minor units, from
        rates (a rate set from rates_for) or the tenant's only rate set."""
        if unit == self.rep_unit:
            return F(1)
        rates = self.rates if rates is None else rates
        if rates is None:
            raise ValueError(f'{len(self.rate_sets)} rate sets exist and this read names none (decision 100)')
        r = rates.get((unit, period), {})
        if typ == 'historical' and 'historical' not in r:
            typ = 'closing'                   # decision 101: reported, so a missing historical rate is never silent
            if hasattr(self, 'rate_fallbacks'):
                self.rate_fallbacks.add((unit, period))
        return r[typ] * self.scale_factor(unit)

    # ------------------------------------------------------------------ structure as at a date
    def entity_tree(self, tree=None):
        """The entity hierarchy a read uses: the link type named by tree, else every entity hierarchy that is not
        declared for statutory purpose (the management tree). Two trees give two consolidations of one ledger."""
        eh = self.types('hierarchy', 'entity', 'entity')
        if tree:
            return {t for t in eh if self.ltype_code[t] == tree}
        purpose = dict(self.s.q("select link_type_id, purpose from ul.link_type where tenant_id = ul.t() and application_id = %s", (self.app,)))
        mg = {t for t in eh if purpose.get(t) != 'statutory'}
        return mg or set(eh)

    def structure(self, date, cs=None, tree=None):
        L = self.links(date, cs)
        own_types = set(self.types('ownership'))
        eh_types = self.entity_tree(tree)
        cp_types = set(self.types('equivalence', 'counterparty', 'entity'))
        owner, share, method = {}, {}, {}
        parent = {}
        cp_entity = {}
        for lt, f, q, t, p, w, props, staged in L:
            if lt in own_types:
                owner[f] = t
                share[f] = F(w)
                method[f] = props.get('method', 'full')
            elif lt in eh_types:
                parent[f] = t
            elif lt in cp_types:
                cp_entity[f] = t
        return dict(owner=owner, share=share, method=method, parent=parent, cp_entity=cp_entity)

    def ancestors(self, st, node):
        out = [node]
        seen = {node}
        while node in st['parent']:
            node = st['parent'][node]
            if node in seen:                  # decision 101: a cycle is an error, never a silently shorter path
                raise ValueError(f'the entity hierarchy has a cycle through {self.code.get(node, node)}')
            seen.add(node)
            out.append(node)
        return out

    def lcp(self, st, a, b):
        A = self.ancestors(st, a)
        for x in self.ancestors(st, b):
            if x in A:
                return x
        return None

    def group_share(self, st, e):
        """Effective share of the top parent in entity e (product along the ownership chain)."""
        sh, x, n = F(1), e, 0
        while x in st['owner']:
            if n >= 64:                       # decision 101: refuse an ownership cycle instead of cutting it off
                raise ValueError(f'ownership deeper than 64 levels or a cycle above {self.code.get(e, e)}')
            sh *= st['share'][x]
            x = st['owner'][x]
            n += 1
        return sh

    def under(self, st, node):
        ents = [m for m in self.members_of('Entity')]
        return [e for e in ents if node in self.ancestors(st, e) and not self.has_children(st, e)]

    def has_children(self, st, e):
        return any(p == e for p in st['parent'].values())

    # ------------------------------------------------------------------ claims
    def local_tb(self, scenario, period, book_view=None, entities=None, through=True, all_years=False):
        """Local-currency balances by entity, account, flow, counterparty, unit, as at the end of period
        (balance-sheet accounts cumulative from the first loaded period; P&L year to date, earlier years' P&L
        in retained earnings). all_years: P&L of every year as booked (the consolidation reads it month by month)."""
        p = self.s.q("select fiscal_year, starts from ul.period where tenant_id = ul.t() and period_id = %s", (period,))[0]
        books = None
        if book_view:
            bt = self.types('hierarchy', 'book', 'book')
            books = [self.acc_book(book_view, bt)]
        rows = self.s.q("select * from ul.claim_tb(%s, %s, %s, %s)", (scenario, p[1], None if all_years else p[0], books[0] if books else None))
        rows = [(e, a, f, cp, u, pid, int(v)) for e, a, f, cp, u, pid, v in rows]
        return rows

    def acc_book(self, view_code, bt):
        """Books in a book view: the view's descendants in the book tree, and the books that are members of it (a GAAP
        view, decision 43: the ledger and that GAAP's adjustment book); the primary ledger (null book) is -1."""
        vid = [m for m in self.members_of('Book') if self.code[m] == view_code][0]
        ids = [r[0] for r in self.s.q("select descendant_id from ul.closure(%s, current_date) where ancestor_id = %s", (bt[0], vid))]
        mt = self.types('membership', 'book', 'book')
        ids += [f for lt, f, q, t, p, w, props, stg in self.links(self.periods[-1][5]) if lt in mt and t == vid and f not in ids]
        ledger = [m for m in self.members_of('Book') if self.code[m] == 'LEDGER']
        return [-1 if b in ledger else b for b in ids + ([vid] if vid not in ids else [])]

    # ------------------------------------------------------------------ translation
    def to_rep(self, v, unit, period, exact=False):
        """Local amount to reporting currency at the period's average rate (management views mix entities)."""
        if self.unit_kind.get(unit, 'currency') != 'currency':
            x = F(int(v))                 # a quantity (heads, tokens, litres) is not translated
        else:
            x = F(int(v)) if unit == self.rep_unit else F(int(v)) * self.rate(unit, period, 'average')
        return x if exact else rnd(x)

    def entity_currency(self, tx=None):
        """Each entity's currency, current or as at commit tx (decision 111)."""
        at = 'ma.tx_to is null' if tx is None else '(ma.tx_from <= %s and (ma.tx_to is null or ma.tx_to > %s))'
        r = self.s.q("""select ma.member_id, ma.value #>> '{}' from ul.member_attr ma join ul.attr_definition ad
                        on ad.tenant_id = ma.tenant_id and ad.attr_id = ma.attr_id and ad.code = 'currency'
                        where ma.tenant_id = ul.t() and """ + at, () if tx is None else (tx, tx))
        uc = {v: k for k, v in self.unit_code.items()}
        return {m: uc[c] for m, c in r}

    def translate(self, rows, period):
        """Translate local rows. Returns {(entity, account, flow, cp): Fraction} in reporting currency, plus the
        CTA by entity two ways: as the balancing plug and as -(opening CTA + sum of F_FX flows)."""
        first = self.periods[0][0]
        out = defaultdict(F)
        bal = defaultdict(F)          # local closing balance per (e, a, cp, unit) for closing-rate accounts
        flows_tr = defaultdict(F)     # translated flows per (e, a, cp)
        open_cta = defaultdict(F)
        units = {}
        for e, a, f, cp, u, pid, amt in rows:
            c = self.acls[a]
            units[e] = u
            amt = F(amt)
            fc = self.flow_code.get(f)
            if fc in ('F_OPEN', 'F_ACQ'):
                r = self.rate(u, self.pprev.get(pid, pid), 'historical' if c['rate'] == 'historical' else 'closing')
            else:
                r = self.rate(u, pid, 'average')
            v = amt * r
            out[(e, a, f, cp)] += v
            if c['rate'] == 'closing':
                bal[(e, a, cp, u)] += amt
                flows_tr[(e, a, cp)] += v
            if fc in ('F_OPEN', 'F_ACQ'):
                open_cta[e] -= v
        # round every non-FX line; then each closing-rate account gets the F_FX that makes its translated balance
        # exactly round(local balance x closing rate); CTA is the plug that balances each entity
        fx = self.flow['F_FX']
        cta_acc = self.by_role['cta'][0]
        res = {}
        plug = defaultdict(int)
        rflows = defaultdict(int)
        nrows = defaultdict(int)
        for k, v in out.items():
            r = rnd(v)
            if r:
                res[k] = res.get(k, 0) + r
            plug[k[0]] -= r
            nrows[k[0]] += 1
            if self.acls[k[1]]['rate'] == 'closing':
                rflows[(k[0], k[1], k[3])] += r
        fx_by_e = defaultdict(F)
        for (e, a, cp, u), b in bal.items():
            d = rnd(b * self.rate(u, period, 'closing')) - rflows[(e, a, cp)]
            if d:
                res[(e, a, fx, cp)] = res.get((e, a, fx, cp), 0) + d
                plug[e] -= d
            fx_by_e[e] += b * self.rate(u, period, 'closing') - flows_tr[(e, a, cp)]
        for e, p in plug.items():
            if p:
                res[(e, cta_acc, fx, 0)] = res.get((e, cta_acc, fx, 0), 0) + p
        # check: the plug equals -(opening translated + exact FX) to within the rounding of the lines it balances
        cta_check = {e: (plug[e], rnd(open_cta[e] - fx_by_e[e]), abs(plug[e] - rnd(open_cta[e] - fx_by_e[e])) <= (nrows[e] + 1) // 2)
                     for e in plug}
        return res, cta_check

    # ------------------------------------------------------------------ consolidation
    def ownership_runs(self, cs=None):
        """Every ownership link as it stands, with a change set's staged edits applied: {entity: [(lo, hi, owner, share, method)]}."""
        rows = self.s.q("""select l.link_id, l.from_member_id, l.to_member_id, l.weight, l.props->>'method', lower(l.valid), upper(l.valid),
                                  l.change_set_id, l.cs_op, l.ends_link_id
                           from ul.link l join ul.link_type t on t.tenant_id = l.tenant_id and t.link_type_id = l.link_type_id and t.semantic = 'ownership'
                           where l.tenant_id = ul.t() and l.tx_to is null and (l.change_set_id is null or l.change_set_id = %s)""", (cs,))
        ends = {r[9]: r[5] for r in rows if r[7] is not None and r[8] == 'end'}
        runs = defaultdict(list)
        for lid, f, t, w, m, lo, hi, csid, op, ends_id in rows:
            if csid is not None and op == 'end':
                continue
            if lid in ends:
                hi = ends[lid] if hi is None or ends[lid] < hi else hi
                if lo is not None and hi <= lo:
                    continue
            runs[f].append((lo, hi, t, F(w), m or 'full'))
        for f in runs:
            runs[f].sort(key=lambda r: (r[0] is not None, r[0]))
        return runs

    def entity_events(self, date):
        """Frozen entity events in force at date: [(kind, entity, effective, basis)] (decisions 40 and 45)."""
        return self.s.q("""select kind, entity_id, effective, basis from ul.entity_event where tenant_id = ul.t()
                           and application_id = %s and effective <= %s order by effective""", (self.app, date))

    def currency_findings(self, period, used=None):
        """used: [(entity, period, unit)] the read books in (decision 85); None reads them from the TB totals."""
        if used is None:
            return self.s.q("select * from ul.currency_close_check(%s, %s)", (self.app, period))
        return self.s.q("select * from ul.currency_close_check(%s, %s, %s, %s, %s)",
                        (self.app, period, [u[0] for u in used], [u[1] for u in used], [u[2] for u in used]))

    def _tb_table(self, scenario, period, book_view=None):
        """The read's trial balance in an in-process DuckDB database (decision 85): ul.tb_cells copied out in binary
        (the totals and the write log, every claim whatever its sensitivity, at the caller's entity scope; nothing is
        written to disk), summed here to the grain ul.claim_tb returns with p_fy null. Tables: raw (as copied) and
        tb (entity e, account a, flow f, counterparty cpm, unit u, period pid, amount amt; no zero sums).
        Postgres stays the record: the copy lives as long as the read."""
        import numpy as np
        starts = self.s.one("select starts from ul.period where tenant_id = ul.t() and period_id = %s", (period,))
        books = self.acc_book(book_view, self.types('hierarchy', 'book', 'book')) if book_view else None
        buf = bytearray()
        with self.s.cur.copy("copy (select * from ul.tb_cells(%s, %s)) to stdout (format binary)" % (int(scenario), "'%s'::date" % starts)) as cp:
            while True:
                d = cp.read()
                if not d:
                    break
                buf += d
        # PostgreSQL's binary copy: a 19-byte header, then per row a field count and (length, value) per field, big-endian;
        # every column is not null and fixed width, so the rows are one numpy record array; a 2-byte trailer
        names = ['pid', 'e', 'a', 'f', 'cpm', 'b', 'u']
        dt = np.dtype([('nf', '>i2')] + [x for i, c in enumerate(names) for x in ((f'l{i}', '>i4'), (c, '>i4'))]
                      + [('l7', '>i4'), ('amt', '>i8'), ('l8', '>i4'), ('n', '>i8')])
        body = memoryview(buf)[19:len(buf) - 2] if len(buf) > 21 else memoryview(b'')
        if len(body) % dt.itemsize:
            raise ValueError('ul.tb_cells: unexpected binary row layout')
        arr = np.frombuffer(body, dtype=dt)
        if len(arr) and not ((arr['nf'] == 9).all() and (arr['l7'] == 8).all() and (arr['l8'] == 8).all()):
            raise ValueError('ul.tb_cells: unexpected binary row layout')
        from ulp import duck
        con = duck.connect()                  # decision 113: a memory limit and a thread count, no spilling
        con.register('raw_in', {c: arr[c].astype(np.int64) for c in names + ['amt', 'n']})
        con.execute("create table raw as select * from raw_in")
        con.unregister('raw_in')
        bf = '' if books is None else 'where (case when b = 0 then -1 else b end) in (%s)' % ','.join(str(int(b)) for b in books)
        con.execute(f"""create table tb as select e, a, f, cpm, u, pid, sum(amt)::hugeint amt from raw {bf}
                        group by e, a, f, cpm, u, pid having sum(amt) <> 0""")
        return con

    def group(self, scenario, period, cs=None, book_view=None, date=None, tree=None, currency_check=True):
        from ulp.duck import read_slot
        with read_slot(), self.s.read_snapshot():   # decision 113: only a few consolidated reads at once          # decision 102: the TB copy, links, records and rates from one snapshot
            return self._group(scenario, period, cs, book_view, date, tree, currency_check)

    def _group(self, scenario, period, cs=None, book_view=None, date=None, tree=None, currency_check=True):
        """Everything the consolidation operator reads, from the store as it stands at the read: ownership links
        (with a change set's staged edits when cs is given) month by month through the fiscal year, the entity
        hierarchy, counterparty-to-entity links, account roles and rate types, rates, and the frozen consolidation
        records. Returns (Group, cells, context). Nothing here computes a consolidated figure."""
        from ulp.consolidation import Group, record_class, OUT_ROLES, ELIM_ROLES
        date = date or self.pend[period]
        pinfo = {p[0]: p for p in self.periods}
        fyr = pinfo[period][2]
        # The operator reads from the first fiscal year that holds claims, month by month: a record, an ownership
        # change or a rate of an earlier year is read in the month it happened, and that year's P&L is closed into
        # retained earnings at its year end. Nothing is carried forward by hand. (platform-v3.md decision 21)
        # The trial balance goes into DuckDB and stays there: the cells are built and the operator applied set-based
        # (decision 85); only record lines and restated entities' cells are built in Python.
        TB = self._tb_table(scenario, period, book_view)
        # the window opens at the first month that holds claims (a company that starts mid-year has no months,
        # and no rates, before it), and never after the read month
        first = [pinfo[p][4] for p, in TB.execute("select distinct pid from tb").fetchall() if p in pinfo]
        start = min(min(first) if first else min(p[4] for p in self.periods if p[2] == fyr), pinfo[period][4])
        months = sorted((p for p in self.periods if start <= p[4] and p[2] <= fyr), key=lambda p: p[4])
        pos = {p[0]: i + 1 for i, p in enumerate(months)}
        P = pos[period]
        y0 = next(i + 1 for i, p in enumerate(months) if p[2] == fyr)
        ystart = {}
        for i, p in enumerate(months):
            ystart[i + 1] = next(j + 1 for j, q in enumerate(months) if q[2] == p[2])
        mp = {0: self.pprev.get(months[0][0], months[0][0])}    # the first period ever loaded opens at its own rates
        mp.update({i + 1: p[0] for i, p in enumerate(months)})
        # ownership month by month: a month is consolidated if control was held on any day of it
        runs = self.ownership_runs(cs)
        own, disp_day = {}, {}
        for f, rr in runs.items():
            for m in range(0, P + 1):
                s0, s1 = pinfo[mp[m]][4], pinfo[mp[m]][5]
                ov = [r for r in rr if (r[0] is None or r[0] <= s1) and (r[1] is None or r[1] > s0)]
                full = [r for r in ov if r[4] == 'full']
                if not ov:
                    continue
                lo, hi, t, w, meth = (full or ov)[-1]
                meth = {'equity': 'assoc'}.get(meth, meth)
                if meth != 'none':
                    own[(f, m)] = (t, w, meth)
                if full and full[-1][1] is not None:
                    disp_day[f] = full[-1][1] - timedelta(days=1)
        st = self.structure(date, cs, tree)
        eunit = self.entity_currency()
        rep = self.rep_unit
        # entity events in force (decisions 40 and 45): a merger, a change of functional currency, hyperinflation
        if currency_check:
            ents_ = {x for x, in TB.execute("select distinct e from tb").fetchall()}
            used = TB.execute("select distinct e, pid, u from raw where n <> 0").fetchall()
            bad = [x for x in self.currency_findings(period, used) if x[0] in ents_]
            if bad:
                raise ValueError('the currency rule before close fails: ' + '; '.join(f'{self.code[e]} {f}: {d}' for e, f, d in bad))
        month_of = lambda d: next((i for i in range(1, P + 1) if pinfo[mp[i]][4] <= d <= pinfo[mp[i]][5]), None)
        fcc, merged, hyper = {}, {}, {}
        for kind, e, eff, basis in self.entity_events(date):
            m = month_of(eff)
            if m is None:
                continue                                  # after the read month: not in force for this read
            if kind in ('merger', 'functional_currency_change'):
                if eff != pinfo[mp[m]][4]:
                    raise ValueError(f'{kind} of {self.code[e]} on {eff}: it takes effect on the first day of a period')
                num, _, den = str(basis['cross_rate']).partition('/')
                fcc[e] = (m, int(basis['from_unit_id']), int(basis['to_unit_id']), F(num) / F(den or 1))
                eunit[e] = int(basis['from_unit_id'])
                if kind == 'merger':
                    merged[e] = (int(basis['survivor_id']), m)
            else:
                hyper[e] = (m, int(basis['unit_id']))
        for e, (m, ou, nu, x) in fcc.items():
            for k in range(0, P + 1):
                if e in merged and k >= m:                # the merged entity is a branch of its survivor from the merger
                    own[(e, k)] = (merged[e][0], F(1), 'full')
        rates = {}
        rset = self.rates_for(scenario)

        def base_rate(e, m, typ):
            if e in fcc:                                  # IAS 21.37: the old currency's amounts become the new one's at the
                mc, ou, nu, x = fcc[e]                    # rate on the date of change; from then on they move with it
                if P >= mc:
                    return self.rate(nu, mp[m], typ, rset) if m >= mc else self.rate(ou, mp[m], typ, rset) / x
                return self.rate(ou, mp[m], typ, rset)
            return self.rate(eunit.get(e, rep), mp[m], typ, rset)

        def rate(e, m, typ):
            k = (e, m, typ)
            r = rates.get(k)
            if r is None:
                if e in hyper and P >= hyper[e][0] and typ != 'closing':
                    r = base_rate(e, P, 'closing')        # IAS 21.42: every amount of a hyperinflationary entity at the closing rate
                else:
                    r = base_rate(e, m, typ)
                rates[k] = r
            return r
        RT = {'average': 'avg', 'closing': 'close', 'historical': 'hist'}
        acct = {}
        for a, v in self.acls.items():
            cls = RT.get(v['rate'])
            if cls:
                acct[a] = dict(cls=cls, role=v['role'], out=a,
                               elim=cls == 'hist' and v['cls'] == 'equity' and v['role'] in ELIM_ROLES)
        out = {r: self.by_role[r][0] for r in OUT_ROLES + ['disposal_gain', 'cost_of_investment_sold'] if self.by_role.get(r)}
        # frozen consolidation records: their lines are cells of the entity, read with the record's own rules
        recs = self.s.q("""select record_id, version, kind, entity_id, effective, basis from ul.consolidation_record
                           where tenant_id = ul.t() and status = 'frozen' and scenario_id = %s and application_id = %s
                             and effective <= %s""", (scenario, self.app, date))
        gw_method, life, rec_month, prior = {}, {}, {}, []
        rec_meta = {}
        for rid, ver, kind, e, eff, basis in recs:
            m = next((i for i in range(1, P + 1) if pinfo[mp[i]][4] <= eff <= pinfo[mp[i]][5]), None)
            if m is None:
                prior.append(str(rid))      # dated before the first claim: nothing it could have read
                continue
            rec_month[rid] = (kind, e, m)
            rec_meta[str(rid)] = dict(kind=kind, entity=e, month=m, effective=eff, version=ver)
            if kind in ('acquisition', 'step_acquisition'):
                gw_method[e] = basis.get('nci_measurement', 'proportionate')
                if 'uplift_life_months' in basis:
                    life[e] = int(basis['uplift_life_months'])
        lines_ = self.s.q("""select l.record_id, l.account_id, l.unit_id, l.amount from ul.consolidation_record_line l
                             join ul.consolidation_record r using (tenant_id, record_id, version)
                             where l.tenant_id = ul.t() and r.status = 'frozen' and r.record_id = any(%s)""",
                          ([str(r) for r in rec_month] or ['00000000-0000-0000-0000-000000000000'],))
        acq = {}
        for f in runs:
            for m in range(1, P + 1):
                if own.get((f, m), (0, 0, ''))[2] == 'full' and own.get((f, m - 1), (0, 0, ''))[2] != 'full':
                    acq[f] = m
                    break
        re_acc = (self.by_role.get('retained_earnings') or [None])[0]
        # every P&L line closes into retained earnings, NCI income too: the NCI's equity is its share of net assets
        # (a stock the operator computes at the read), so the NCI income line only moves profit between the two
        close_to = {a: re_acc for a, v in self.acls.items() if v['cls'] in ('revenue', 'expense')} if re_acc else {}
        # the sellers' margins on sales to group companies (statistics claimed by the seller, counterparty = buyer)
        margin, before = defaultdict(dict), {}
        scale = dict(self.s.q("select unit_id, scale from ul.unit where tenant_id = ul.t()"))
        for s_, a_, cpm_, u_, pid_, v_ in self.s.q("select * from ul.claim_driver(%s, %s, 'ic_margin')", (scenario, pinfo[period][4])):
            b_ = st['cp_entity'].get(cpm_)
            if b_ is None:
                continue
            mu = F(int(v_), 100 * 10 ** scale.get(u_, 0))
            if pid_ in pos:
                margin[(s_, b_)][pos[pid_]] = mu
            elif (s_, b_) not in before or before[(s_, b_)][0] < pinfo[pid_][4]:
                before[(s_, b_)] = (pinfo[pid_][4], mu)      # before the window: the latest month is month 0's
        for k, (_, mu) in before.items():
            margin[k].setdefault(0, mu)
        G = Group(P, own, st['parent'], acct, out,
                  rc=lambda e, m: rate(e, m, 'closing'), ra=lambda e, m: rate(e, m, 'average'),
                  rh0=lambda e: rate(e, 0, 'historical'), acq=acq, gw_method=gw_method, life=life, held=set(runs),
                  y0=y0, close_pl=re_acc, close_to=close_to, ystart=ystart,
                  margin={k: list(v.items()) for k, v in margin.items()}, merged=merged)
        from ulp.consolidation import CellTable, _Codes, NONE
        fopen = self.flow['F_OPEN']
        # the claims' cells, set-based: earlier fiscal years are this year's opening (month 0), the partner is the
        # entity the counterparty member stands for. Entities whose amounts are restated (a change of functional
        # currency, hyperinflation) keep the Python loop below, in the cells' extra part.
        special = sorted(set(fcc) | set(hyper))
        codes = _Codes()
        TB.register('pos_in', dict(pid=np.array(list(pos) or [-1], dtype=np.int64), cp=np.array(list(pos.values()) or [-1], dtype=np.int64)))
        cpe = list(st['cp_entity'].items())
        TB.register('cpe_in', dict(cpm=np.array([k for k, v in cpe] or [-1], dtype=np.int64), q=np.array([v for k, v in cpe] or [-1], dtype=np.int64)))
        ina = [a for a in acct if type(a) is int]
        TB.execute(f"""create table cells as
            select t.e::bigint e, t.a::bigint a, coalesce(q.q, {NONE})::bigint q,
                   (case when p.cp is null or t.f = {fopen} then 0 else p.cp end)::bigint cp,
                   (case when p.cp is null then {fopen} else t.f end)::bigint f, t.cpm::bigint cpm, t.amt::hugeint an, 1::hugeint ad
            from tb t left join pos_in p on p.pid = t.pid left join cpe_in q on q.cpm = t.cpm
            where t.a in ({','.join(map(str, ina)) or 'null'}) {('and t.e not in (' + ','.join(map(str, special)) + ')') if special else ''}""")
        TB.unregister('pos_in'); TB.unregister('cpe_in')
        cells = CellTable(TB, codes)
        cx = cells.extra
        rows = TB.execute(f"select e, a, f, cpm, u, pid, amt from tb where e in ({','.join(map(str, special)) or 'null'})").fetchall() if special else []
        for e, a, f, cpm, u, pid, amt in rows:
            amt = int(amt)
            if a not in acct or not amt:
                continue
            if pid not in pos:          # earlier fiscal years are this year's opening balance
                f = fopen
            cp = 0 if f == fopen else pos[pid]
            q = st['cp_entity'].get(cpm)
            if e in fcc and P >= fcc[e][0] and u == fcc[e][1]:
                amt = F(amt) * fcc[e][3]                # the old currency's amount in the new one, exactly
            cx[(e, a, q, cp, f, cpm)] += amt
        nmp = self._restate(G, cx, hyper, P, mp) if hyper else {}
        mvt = self.flow['F_MVT']
        rec_cells = defaultdict(lambda: defaultdict(F))     # each record's own cells (the explanation splits structure by record)
        for rid, a, u, amt in lines_:
            kind, e, m = rec_month[rid]
            role = self.acls[a]['role']
            if e in hyper:
                raise ValueError(f'record {rid}: consolidation records of a hyperinflationary entity are not supported yet')
            if e in fcc and u == fcc[e][1]:
                amt = F(amt) * fcc[e][3] if P >= fcc[e][0] else amt
            elif eunit.get(e, rep) != u and not (e in fcc and u == fcc[e][2]):
                raise ValueError(f'record {rid}: lines are in the entity\'s own currency')
            if role in ('fv_retained_interest', 'retained_fv_gain') and kind == 'loss_of_control':
                cls = 'memo'                # the fair value of the interest kept; the gain is the operator's
                m = G.loc.get(e, m)
            else:
                cls = record_class(role)
            if role == 'fv_uplift' and e not in life:
                raise ValueError(f'record {rid}: a fair-value uplift needs uplift_life_months in its basis')
            G.acct[('rec', a)] = dict(cls=cls, role=role, elim=False,
                                    out=out['acq_investment_diff'] if role == 'investment' else a)
            cx[(e, ('rec', a), None, m, mvt, None)] += amt
            rec_cells[str(rid)][(e, ('rec', a), None, m, mvt, None)] += amt
        # stock held from a group company with no margin claimed: no unrealised profit can be held back for it
        inv = set(self.by_role.get('ic_inventory') or ())
        no_margin = sorted({(self.code[q], self.code[e]) for (e, a, q, cp, f, cpm), v in cells.select(inv)
                            if q is not None and v and G.margin(q, e, P) is None})
        ctx = dict(P=P, y0=y0, mp=mp, pos=pos, months=months, disp_day=disp_day, prior_records=prior,
                   urp_no_margin=no_margin, rec_cells={k: dict(v) for k, v in rec_cells.items()}, rec_meta=rec_meta,
                   cp_entity=st['cp_entity'], date=date, cs=cs, scenario=scenario, book_view=book_view, fopen=fopen,
                   fcc={self.code[e]: (mp[m], ou, nu, x) for e, (m, ou, nu, x) in fcc.items() if P >= m},
                   merged={self.code[e]: (self.code[b], mp[m]) for e, (b, m) in merged.items()},
                   hyper={self.code[e]: (mp[m], u) for e, (m, u) in hyper.items() if P >= m}, nmp=nmp, tree=tree)
        return G, cells, ctx

    def _restate(self, G, cells, hyper, P, mp):
        """IAS 29 on read for each hyperinflationary entity (decision 45): every non-monetary amount (an account not
        flagged monetary, P&L included) is restated by the currency's general price index from the month it arose to
        the read month (amounts before the event from the event's start); monetary amounts are not. The entity's own
        books then do not balance by exactly the gain or loss on its net monetary position, which is added as one
        cell in the read month. Everything is then translated at the closing rate (Engine.group's rates).
        Returns {entity: NMP amount}."""
        mon = {m for m, in self.s.q("""select ma.member_id from ul.member_attr ma join ul.attr_definition ad on ad.tenant_id = ma.tenant_id
                                       and ad.attr_id = ma.attr_id and ad.code = 'monetary' where ma.tenant_id = ul.t()
                                       and ma.tx_to is null and ma.value = 'true'::jsonb""")}
        nmp_acc = (self.by_role.get('hyperinflation_nmp') or [None])[0]
        out = {}
        for e, (mh, u) in hyper.items():
            if P < mh:
                continue
            idx = {}
            for k in range(0, P + 1):
                v = self.s.one("select value from ul.price_index where tenant_id = ul.t() and unit_id = %s and period_id = %s", (u, mp[k]))
                if v is not None:
                    idx[k] = F(v)
            start = max(mh - 1, 0)
            if P not in idx or start not in idx:
                raise ValueError(f'hyperinflation of {self.code[e]}: no price index for month {P} or {start}')
            tot = F(0)
            mvt = self.flow['F_MVT']
            for k in [k for k in cells if k[0] == e]:
                a, cp = k[1], k[3]
                if isinstance(a, tuple) or a in mon or self.acls[a]['cls'] == 'statistical':
                    continue
                base = idx.get(max(cp, start), idx[start])
                inc = cells[k] * idx[P] / base - cells[k]
                tot += inc
                # the restatement is this year's movement (the cash flow sees it as one, and the opening still balances);
                # a P&L amount of an earlier fiscal year keeps its month, so its restatement closes into retained earnings
                m = cp if (0 < cp < G.y0) else P
                cells[(e, a, k[2], m, mvt, k[5])] += inc
            if tot:
                cells[(e, nmp_acc, None, P, mvt, None)] += -tot
            out[self.code[e]] = -tot
        return out

    def consolidate(self, scenario, period, node, cs=None, book_view=None, date=None, tree=None, currency_check=True,
                    allow_breaks=False):
        """Consolidated lines by entity (and 'elim') and flow for one node at the end of one period, computed on
        read by the one consolidation operator (ulp.consolidation) from what the store holds. tree: the entity
        hierarchy (default: the management tree); book_view: a book view (a GAAP, decision 43).
        Decision 101: a CTA that differs from its exact value by more than the rounding of the lines it balances, or an
        elimination residue larger than the rounding of the elimination lines, refuses the read (allow_breaks=True
        returns it for diagnosis). Rates that fell back from historical to closing are returned in rate_fallbacks."""
        from ulp.duck import read_slot
        from ulp.log import op
        with read_slot(), op('consolidate', scenario=scenario, period=period, node=node, change_set=cs):
            # decision 113: the read holds its place until its figures are made
            return self._consolidate(scenario, period, node, cs, book_view, date, tree, currency_check, allow_breaks)

    def _consolidate(self, scenario, period, node, cs, book_view, date, tree, currency_check, allow_breaks):
        from ulp.consolidation import evaluate, ELIM
        self.rate_fallbacks = set()
        G, cells, ctx = self.group(scenario, period, cs, book_view, date, tree, currency_check)
        P, mp = ctx['P'], ctx['mp']
        fx, fdisp, facq, fopen = self.flow['F_FX'], self.flow['F_DISP'], self.flow['F_ACQ'], self.flow['F_OPEN']

        def flow_rate(e, cp, f):
            if f == fopen or cp < G.y0:              # this year's opening: the rate at the prior year end
                return G.rc(e, G.y0 - 1)
            if f == facq:
                return G.rc(e, cp - 1)
            return G.ra(e, cp)
        # exact integers over the product's common denominator D: the same half-even rounding as rnd() on Fractions
        from ulp.consolidation import half_even
        X, D, kinds = evaluate(G, cells, P, lambda tag: self.flow[tag], flow_rate, ints=True)
        ins = {}

        def inscope(n):
            r = ins.get(n)
            if r is None:
                r = ins[n] = node in G.ancestors(n)
            return r
        rd = lambda v: half_even(v, D)
        cta = G.out['cta']
        leaf, elim, exact = defaultdict(lambda: defaultdict(int)), defaultdict(int), defaultdict(int)
        cta_exact, nlines = defaultdict(int), defaultdict(int)
        for (n, a, f, k), v in X.items():
            if not v or not inscope(n):
                continue
            exact[a] += v
            if k == ELIM:
                elim[(a, f)] += v
            elif a == cta:
                cta_exact[n] += v
            else:
                leaf[(n, a, k)][f] += v
        lines, tr = defaultdict(int), {}
        plug = defaultdict(int)
        for (n, a, k), byf in leaf.items():
            nd = sum(v for f, v in byf.items() if f != fdisp)
            target = rd(nd)
            got = 0
            for f, v in byf.items():
                if f in (fx, fdisp):
                    continue
                r = rd(v)
                if r:
                    tr[(n, a, f, k)] = r
                    lines[(n, a, f)] += r
                    plug[(n, f)] -= r
                got += r
            if target - got:
                tr[(n, a, fx, k)] = target - got
                lines[(n, a, fx)] += target - got
                plug[(n, fx)] -= target - got
            d = rd(nd + byf.get(fdisp, 0)) - target
            if d:
                lines[(n, a, fdisp)] += d
                plug[(n, fdisp)] -= d
            nlines[n] += 1
        cta_check = {}
        for (n, f), v in plug.items():
            if v:
                lines[(n, cta, f)] += v
                if f != fdisp:
                    tr[(n, cta, f, 0)] = tr.get((n, cta, f, 0), 0) + v
        for n in set(cta_exact) | {n for n, f in plug}:
            tot = sum(v for (x, f), v in plug.items() if x == n)
            cta_check[n] = (tot, rd(cta_exact[n]), abs(tot - rd(cta_exact[n])) <= (nlines[n] + 1) // 2)
        eadj = G.out['consol_equity_adj']
        res = defaultdict(int)
        nelim = defaultdict(int)
        for (a, f), v in elim.items():
            r = rd(v)
            if r:
                lines[('elim', a, f)] += r
                nelim[f] += 1
            res[f] -= r
        for f, v in res.items():
            if v:
                lines[('elim', eadj, f)] += v
        breaks = [f'CTA of {self.code.get(n, n)}: {c[0]} against exact {c[1]}' for n, c in cta_check.items() if not c[2]]
        breaks += [f'elimination residue {v} on flow {self.flow_code.get(f, f)} exceeds the rounding of {nelim[f]} lines'
                   for f, v in res.items() if abs(v) > (nelim[f] + 1) // 2]
        if breaks and not allow_breaks:
            raise ValueError('consolidation refused (decision 101): ' + '; '.join(breaks))
        elims, elims_exact = [], []
        for (kind, n, e), ls in kinds.items():
            if inscope(n):
                elims.append((kind, G.owner.get(e, n), e, [(n, a, f, rnd(v)) for a, f, v in ls], n))
                elims_exact.append((kind, G.owner.get(e, n), e, n, list(ls)))
        tb = defaultdict(int)
        for (e, a, f), v in lines.items():
            tb[a] += v
        ents = {k[0] for k in tr}
        acq = {e: d for e, d in G.acq.items() if G.y0 <= d <= P}
        consideration = 0
        inv_role = {a for a, v in self.acls.items() if v['role'] == 'investment'}
        from ulp.consolidation import select_cells
        for (e, a, q, cp, f, cpm), amt in select_cells(cells, inv_role):
            if q in acq and cp == acq[q] and inscope(e):
                consideration += amt * G.ra(e, cp)
        return dict(scenario=scenario, period=period, book_view=book_view, tree=tree, tr=tr, lines={k: v for k, v in lines.items() if v},
                    tb={a: v for a, v in tb.items() if v}, exact={a: F(v, D) for a, v in exact.items() if v}, elims=elims,
                    elims_exact=elims_exact,
                    cta_check=cta_check, breaks=breaks,
                    rate_fallbacks=sorted((self.unit_code.get(u, u), p) for u, p in self.rate_fallbacks),
                    ents=ents, acquired={self.code[e]: mp[d] for e, d in acq.items()},
                    consideration=rnd(consideration),
                    disposed={self.code[e]: str(ctx['disp_day'][e]) for e, L in G.loc.items() if G.y0 <= L <= P and inscope(e) and e in ctx['disp_day']},
                    disposed_earlier_year={self.code[e]: str(ctx['disp_day'][e]) for e, L in G.loc.items() if L < G.y0 and inscope(e) and e in ctx['disp_day']},
                    prior_year_records=ctx['prior_records'], urp_no_margin=ctx['urp_no_margin'],
                    fcc=ctx['fcc'], merged=ctx['merged'], hyper=ctx['hyper'], nmp=ctx['nmp'],
                    proportional={self.code[x]: G.dshare(x, P) for x in G.held if G.method(x, P) == 'proportional'})

    # ------------------------------------------------------------------ variance attribution (AI layer, exact part)
    def _flow_rate(self, G):
        fopen, facq = self.flow['F_OPEN'], self.flow['F_ACQ']

        def flow_rate(e, cp, f):
            if f == fopen or cp < G.y0:
                return G.rc(e, G.y0 - 1)
            if f == facq:
                return G.rc(e, cp - 1)
            return G.ra(e, cp)
        return flow_rate

    def _by_source(self, G, cells, P, node, accounts):
        from ulp.consolidation import evaluate
        X, _ = evaluate(G, cells, P, lambda t: self.flow[t], self._flow_rate(G), by_source=True)
        out = defaultdict(F)
        for (n, a, f, (e, own)), v in X.items():
            if v and (accounts is None or a in accounts) and node in G.ancestors(n):
                out[(e, a, own)] += v
        return out

    # ------------------------------------------------------------------ reading as a person
    @contextmanager
    def as_reader(self, reader, entities=()):
        """Run a read as a person: their clearance (principal.clearance) and their entity scope (derived from their
        responsibility links, ul.entity_scope_for), under the same row security every read of theirs gets. Refuses
        when the scope does not cover every entity the read needs: a consolidation of a node with an entity hidden
        from the reader would be a different number, not a smaller explanation."""
        if reader is None:
            yield None
            return
        row = self.s.q("select clearance, ul.entity_scope_for(principal_id, %s) from ul.principal where tenant_id = ul.t() and principal_id = %s",
                       (self.app, reader))
        if not row:
            raise PermissionError(f'no principal {reader}')
        clr, scope = row[0]
        ids = {int(x) for x in scope.strip('{}').split(',') if x}
        missing = sorted(self.code.get(e, str(e)) for e in entities if e not in ids)
        if missing:
            raise PermissionError(f"this reader's entity scope does not cover {', '.join(missing)}; the explanation would read a different number")
        was = (self.s.clearance, self.s.scope)
        self.s.set_reader(clr, scope)          # decision 102: per transaction, kept by the session, never on the connection
        try:
            yield dict(principal=str(reader), clearance=clr, scope=sorted(ids))
        except BaseException:
            self.s.rollback()       # a refused read aborts the transaction
            self.s.clearance, self.s.scope = was
            raise
        self.s.set_reader(*was)

    def node_entities(self, node, dates, cs=None):
        """The entities a consolidation of node reads at any of the dates: node itself and everything under it."""
        out = {node}
        for d in dates:
            st = self.structure(d, cs)
            out |= {e for e in self.members_of('Entity') if node in self.ancestors(st, e)}
        return out

    # ------------------------------------------------------------------ changes behind a structure difference
    def _books(self, book_view):
        if not book_view:
            return None
        return self.acc_book(book_view, self.types('hierarchy', 'book', 'book'))

    def _link_events(self, type_ids, members, csids):
        """Main-line links (with their applied change set) and links staged in the given change sets."""
        if not type_ids or not members:
            return []
        rows = self.s.q("""select l.link_id, l.link_type_id, t.code, l.from_member_id, l.to_member_id, lower(l.valid), upper(l.valid),
                                  l.change_set_id, l.cs_op, c.change_set_id, c.title, c.kind, c.effective
                           from ul.link l join ul.link_type t on t.tenant_id = l.tenant_id and t.link_type_id = l.link_type_id
                           left join ul.change_set c on c.tenant_id = l.tenant_id
                                 and ((l.change_set_id is null and c.applied_tx = l.tx_from) or c.change_set_id = l.change_set_id)
                           where l.tenant_id = ul.t() and l.link_type_id = any(%s) and l.from_member_id = any(%s)
                             and ((l.change_set_id is null and l.tx_to is null) or l.change_set_id = any(%s::uuid[]))""",
                        (list(type_ids), list(members), [str(c) for c in csids if c]))
        return [dict(link=r[0], lt=r[1], type=r[2], f=r[3], to=r[4], lo=r[5], hi=r[6], staged=r[7] is not None, op=r[8],
                     cs=str(r[9]) if r[9] else None, title=r[10], cs_kind=r[11], cs_eff=r[12]) for r in rows]

    @staticmethod
    def _pick_event(evs, lo, hi, cs):
        """The link change behind a difference between two dates: staged in the change set first, then a link that
        starts in [lo, hi] or stops (its first day without) in [lo, hi], the latest first."""
        st = [v for v in evs if v['staged'] and cs and v['cs'] == str(cs)]
        if st:
            v = max(st, key=lambda v: v['lo'] or lo)
            return v, ('ends' if v['op'] == 'end' else 'starts'), (v['lo'] or lo)
        best = None
        for v in evs:
            if v['staged']:
                continue
            for kind, d in (('starts', v['lo']), ('ends', v['hi'])):
                # the latest change; on one date the link that starts (the new state) over the one that stops
                if d is not None and lo <= d <= hi and (best is None or (d, kind == 'starts') > (best[2], best[1] == 'starts')):
                    best = (v, kind, d)
        return best

    def _structure_items(self, FA, FB, ctxA, ctxB):
        """The structure step as changes: each atom of the difference between FA and FB (one entity's ownership from
        one month, one entity's place in the hierarchy, one consolidation record, an account rule) is traced to the
        change behind it (the approved change set whose apply wrote the link, a dated link with no change set, the
        record) and atoms of one change form one item. Items come in effective-date order (ownership, hierarchy,
        records, rules on one date)."""
        pinfo = {p[0]: p for p in self.periods}
        mp, dA, dB = ctxB['mp'], ctxA['date'], ctxB['date']
        css = [ctxA['cs'], ctxB['cs']]
        mstart = lambda m: pinfo[mp[m]][4]
        mend = lambda m: pinfo[mp[m]][5]
        own_types = set(self.types('ownership'))
        eh_types = set(self.types('hierarchy', 'entity', 'entity'))
        atoms = []
        # ownership: the months where FB's chain differs from FA's held one, one atom per change
        own_ch = {}
        for x in sorted({x for (x, m) in FA.own} | {x for (x, m) in FB.own}):
            ms = []
            for m in range(0, FB.T + 1):
                if not ms:
                    if FA.own.get((x, m)) != FB.own.get((x, m)):
                        ms.append(m)
                elif FB.own.get((x, m)) != FB.own.get((x, m - 1)):
                    ms.append(m)
            if ms:
                own_ch[x] = ms
        parents = sorted(x for x in set(FA.parent) | set(FB.parent) if FA.parent.get(x) != FB.parent.get(x))
        evs = self._link_events(own_types | eh_types, set(own_ch) | set(parents), css)
        by = defaultdict(list)
        for v in evs:
            by[(v['lt'] in own_types, v['f'])].append(v)
        for x, ms in own_ch.items():
            for j, m in enumerate(ms):
                lo = (mend(m - 1) + timedelta(days=1)) if m >= 1 else mstart(m)
                ev = self._pick_event(by[(True, x)], mstart(m) if m == 0 else lo, mend(m), ctxB['cs'] or ctxA['cs'])
                atoms.append(dict(kind='ownership', key=('own', x, j), entity=x, month=m, ev=ev,
                                  effective=ev[2] if ev else mstart(m)))
        for x in parents:
            ev = self._pick_event(by[(False, x)], min(dA, dB) + timedelta(days=1) if dA != dB else dA, max(dA, dB), ctxB['cs'] or ctxA['cs'])
            atoms.append(dict(kind='hierarchy', key=('parent', x), entity=x, ev=ev, effective=ev[2] if ev else dB))
        rcA, rcB = ctxA['rec_cells'], ctxB['rec_cells']
        meta = {**ctxA['rec_meta'], **ctxB['rec_meta']}
        recs = sorted(r for r in set(rcA) | set(rcB) if rcA.get(r) != rcB.get(r))
        for r in recs:
            atoms.append(dict(kind='record', key=('rec', r), entity=meta[r]['entity'], ev=None, effective=meta[r]['effective'],
                              record=meta[r]))
        gw = sorted(x for x in set(FA.gw_method) | set(FB.gw_method) | set(FA.life) | set(FB.life)
                    if FA.gw_method.get(x) != FB.gw_method.get(x) or FA.life.get(x) != FB.life.get(x))
        akeys = sorted((k for k in set(FA.acct) | set(FB.acct) if FA.acct.get(k) != FB.acct.get(k)), key=str)
        # items: one per change set, per dated link without one, per record
        items = {}
        for a in atoms:
            ev = a['ev'][0] if a['ev'] else None
            if ev and ev['cs']:
                ik = ('cs', ev['cs'])
            elif ev:
                ik = ('link', ev['link'], a['ev'][1], a['ev'][2])
            else:
                ik = a['key']
            it = items.setdefault(ik, dict(atoms=[], cs=ev['cs'] if ev else None, title=ev['title'] if ev else None,
                                           cs_kind=ev['cs_kind'] if ev else None,
                                           effective=ev['cs_eff'] if ev and ev['cs'] else a['effective']))
            it['atoms'].append(a)
        # the goodwill method, uplift life and record account rules go with the record that brings them
        rec_item = {a['key'][1]: k for k, it in items.items() for a in it['atoms'] if a['kind'] == 'record'}
        cfg = []
        for x in gw:
            r = next((r for r in recs if meta[r]['entity'] == x and meta[r]['kind'] in ('acquisition', 'step_acquisition') and r in rcB), None)
            if r is None:
                r = next((r for r in recs if meta[r]['entity'] == x), None)
            if r is not None:
                items[rec_item[r]].setdefault('gw', []).append(x)
            else:
                cfg.append(('gw', x))
        for k in akeys:
            r = next((r for r in recs if any(key[1] == k for key in rcB.get(r, {})) or any(key[1] == k for key in rcA.get(r, {}))), None)
            if r is not None:
                items[rec_item[r]].setdefault('acct', []).append(k)
            else:
                cfg.append(('acct', k))
        if cfg:
            items[('config',)] = dict(atoms=[], cs=None, title='account rules and goodwill settings', cs_kind=None, effective=dB,
                                      gw=[x for t, x in cfg if t == 'gw'], acct=[x for t, x in cfg if t == 'acct'])
        order = {'ownership': 0, 'hierarchy': 1, 'record': 2}
        out = sorted(items.values(), key=lambda it: (it['effective'], min((order[a['kind']] for a in it['atoms']), default=3),
                                                      it['title'] or ''))
        for i, it in enumerate(out):
            it['id'] = f'structure_{i + 1}'
            it['kind'] = it['cs_kind'] or (it['atoms'][0]['kind'] if it['atoms'] else 'configuration')
            it['paths'] = []
            for a in it['atoms']:
                p = self._atom_path(a, FB, ctxB, own_types)
                if p and p not in it['paths']:
                    it['paths'].append(p)
            if not it['title']:
                it['title'] = self._atom_title(it['atoms'][0]) if it['atoms'] else 'account rules'
        return out, own_ch

    def _atom_path(self, a, FB, ctxB, own_types):
        """The link a structure atom stands on, as a path a narrative can cite and the database can check: link type
        codes, member codes, and the date the link is valid on."""
        ev = a['ev']
        if ev:
            v, kind, d = ev
            day = d - timedelta(days=1) if kind == 'ends' else d
            return dict(types=[v['type']], members=[self.code[v['f']], self.code[v['to']]], date=day.isoformat())
        if a['kind'] == 'record':
            e, d = a['entity'], a['effective']
            for lt, f, q, t, p, w, props, stg in self.links(d, ctxB['cs']):
                if lt in own_types and f == e:
                    code = next(c for (l, c, *_) in self.ltypes if l == lt)
                    return dict(types=[code], members=[self.code[f], self.code[t]], date=d.isoformat())
        return None

    def _atom_title(self, a):
        x = self.code.get(a['entity'], str(a['entity']))
        if a['kind'] == 'record':
            r = a['record']
            return f"{r['kind'].replace('_', ' ')} record of {x} (version {r['version']}, {r['effective'].isoformat()})"
        if a['kind'] == 'ownership':
            return f'ownership of {x} from {a["effective"].isoformat()} (link loaded without a change set)' if a['ev'] else f'ownership of {x}'
        return f'place of {x} in the entity hierarchy' + (' (link loaded without a change set)' if a['ev'] else '')

    def _booking_cells(self, R, ctxB, acct, books):
        """Booking issues of a read (ul.claim_booking, at the caller's clearance), as cells of read B's window:
        {(link type, member, booked to, declared to): cells}."""
        fopen, pos, cpe = ctxB['fopen'], ctxB['pos'], ctxB['cp_entity']
        out = defaultdict(lambda: defaultdict(F))
        date = self.pend[R['period']]
        for lt, f, b, decl, sm, e, a, fl, cpm, u, pid, amt in self.s.q(
                "select * from ul.claim_booking(%s, %s, %s, %s)", (self.app, R['scenario'], date, books)):
            if a not in acct or not amt:
                continue
            if pid not in pos:
                fl = fopen
            cp = 0 if fl == fopen else pos[pid]
            out[(lt, f, b, tuple(decl or ()))][(e, a, cpe.get(cpm), cp, fl, cpm)] += int(amt)
        return out

    # ------------------------------------------------------------------ variance attribution
    def explain(self, A, B, node, accounts=None, reader=None):
        """Why a consolidated cell moved between two reads, as a table that sums to the reported change to the cent.

        A, B      reads: dict(scenario, period, cs=None, book_view=None, date=None, engine=None). B is a later
                  period or another version of the same one (another scenario, a change set staged on top, the
                  same read after a rate restatement: pass the Engine built after it as B's engine).
        node      the consolidation node; accounts: the accounts to explain (None: every account that moved)
        reader    a principal: the whole explanation runs at their clearance and entity scope (as_reader), and is
                  refused when their scope does not cover the node
        The change is walked through the operator one factor at a time (ulp.consolidation, decision 29): volume,
        booking (claims that book a pair the links do not declare), structure one change at a time in effective-date
        order (an approved change set, a dated link, a consolidation record), closing rate, average and historical
        rate. Each step is split by the cell entity whose claims or records produce it, on its own node or as an
        elimination above it; a booking line names the issue and the declared link, a structure line its change and
        the link it stands on (path). Steps telescope: their exact sum is the engine's exact change. Lines are
        rounded to the cent; one rounding line per account makes the table add up to the change the engine reports.
        Amounts are in reporting-currency cents, in the account's natural sign."""
        eA, eB = A.get('engine') or self, B.get('engine') or self
        rd = lambda E, R: (R['scenario'], R['period'], R.get('cs'), R.get('book_view'), R.get('date'))
        need = self.node_entities(node, {A.get('date') or self.pend[A['period']], B.get('date') or self.pend[B['period']]},
                                  B.get('cs')) if reader else ()
        with self.as_reader(reader, need) as who:
            return self._explain(A, B, node, accounts, eA, eB, rd, who)

    def _explain(self, A, B, node, accounts, eA, eB, rd, who):
        from ulp.consolidation import attribution_states, split_cells, mixed_group
        GA, cA, xA = eA.group(*rd(eA, A))
        GB, cB, xB = eB.group(*rd(eB, B))
        if xA['months'][0] != xB['months'][0] or xA['months'] != xB['months'][:len(xA['months'])]:
            raise ValueError('the two reads have different month windows; explain reads within one window')
        conA, conB = eA.consolidate(*rd(eA, A)[:2], node, *rd(eA, A)[2:]), eB.consolidate(*rd(eB, B)[:2], node, *rd(eB, B)[2:])
        if accounts is None:
            accounts = sorted(a for a in set(conA['tb']) | set(conB['tb']) | set(conA['exact']) | set(conB['exact'])
                              if conA['tb'].get(a, 0) != conB['tb'].get(a, 0) or conA['exact'].get(a, 0) != conB['exact'].get(a, 0))
        acc = set(accounts)
        S = attribution_states(GA, cA, xA['P'], GB, cB, xB['P'])
        (G0, c0, P0), (FA, c1, PB), (FB, c2, _), S3, S4 = S
        claimsB, _ = split_cells(cB)
        # booking: B's issues out, A's back in, at A's structure (Sv); claims B as booked (S1)
        bkA = self._booking_cells(A, xB, GB.acct, self._books(A.get('book_view')))
        bkB = self._booking_cells(B, xB, GB.acct, self._books(B.get('book_view')))
        cv = defaultdict(F, c1)
        groups, notes = {}, []
        # a booking issue moves a consolidated number only when the member it books wrongly is one the consolidation
        # reads (an entity, a counterparty): a CC booked in the wrong entity. A position booked to the wrong cost
        # centre of the right entity changes no consolidated figure: it is listed as a note, not a step.
        reads = {d for d, r in self.dim_role.items() if r in ('entity', 'counterparty')}
        to_dim = {c: td for l, c, sem, fd, td, w in self.ltypes}
        for g in set(bkA) | set(bkB):
            if to_dim.get(g[0]) not in reads:
                amt = sum(v for (k, v) in bkB.get(g, {}).items() if k[1] in acc) - sum(v for (k, v) in bkA.get(g, {}).items() if k[1] in acc)
                if amt:
                    notes.append(dict(issue=g[0], member=self.code[g[1]], booked_to=self.code[g[2]],
                                      declared=[self.code[x] for x in g[3]], amount_local_net=int(amt)))
                continue
            net = defaultdict(F)
            for k, v in bkB.get(g, {}).items():
                cv[k] -= v
                net[k] += v
            for k, v in bkA.get(g, {}).items():
                cv[k] += v
                net[k] -= v
            net = {k: v for k, v in net.items() if v}
            if net:
                groups[g] = net
        # structure: one change at a time
        items, own_ch = self._structure_items(FA, FB, xA, xB)
        rcA, rcB = xA['rec_cells'], xB['rec_cells']
        rids = set(rcA) | set(rcB)
        states, upto, pars, gws, aks, rec_on = [], {}, set(), set(), set(), set()
        for it in items[:-1]:
            for a in it['atoms']:
                if a['kind'] == 'ownership':
                    x, j = a['key'][1], a['key'][2]
                    upto[x] = (max(upto.get(x, (0,))[0], j + 1), own_ch[x])
                elif a['kind'] == 'hierarchy':
                    pars.add(a['entity'])
                elif a['kind'] == 'record':
                    rec_on.add(a['key'][1])
            gws |= set(it.get('gw', ()))
            aks |= set(it.get('acct', ()))
            G = mixed_group(FA, FB, dict(upto), pars, gws, aks)
            cells = defaultdict(F, claimsB)
            for r in rids:
                for k, v in (rcB if r in rec_on else rcA).get(r, {}).items():
                    cells[k] += v
            states.append((G, cells))
        # the walk: S0, Sv, S1, structure states, S2, S3, S4
        walk = [(G0, c0, P0), (FA, cv, PB), (FA, c1, PB)] + [(G, c, PB) for G, c in states] + [(FB, c2, PB), S3, S4]
        step_ids = ['volume', 'booking'] + [it['id'] for it in items] + ['rate_closing', 'rate_average']
        if not items:       # no structure change: S1 -> S2 is still walked (it is zero) and labelled structure
            step_ids = ['volume', 'booking', 'structure', 'rate_closing', 'rate_average']
        vals = [eB._by_source(G, c, P, node, acc) for G, c, P in walk]
        # the last structure state built from the parts is FB: every structure difference was traced to a change
        if items:
            upto_all = {x: (len(ms), ms) for x, ms in own_ch.items()}
            Gall = mixed_group(FA, FB, upto_all, {a['entity'] for it in items for a in it['atoms'] if a['kind'] == 'hierarchy'},
                               {x for it in items for x in it.get('gw', ())}, {k for it in items for k in it.get('acct', ())})
            split_complete = eB._by_source(Gall, c2, PB, node, acc) == vals[len(walk) - 3]
        else:
            split_complete = vals[2] == vals[3]
        bvals = {g: eB._by_source(FA, cells, PB, node, acc) for g, cells in groups.items()}
        sign = dict(self.s.q("select account_id, normal_sign from ul.account_class where tenant_id = ul.t() and tx_to is null"))
        info = {it['id']: it for it in items}
        asof = (B.get('date') or self.pend[B['period']])
        tables, checks = {}, {}
        for a in accounts:
            ns = sign.get(a, 1)
            lines, steps, exact_sum = [], [], F(0)

            def add(step, e, own, v, **extra):
                r = rnd(v * ns)
                if r:
                    lines.append(dict(id=f'L{len(lines) + 1}', step=step, entity=self.code.get(e, str(e)),
                                      place='own' if own else 'elimination', amount=r, exact=str(v * ns), **extra))
                return r
            for i, step in enumerate(step_ids):
                d = defaultdict(F)
                for (e, aa, own), v in vals[i + 1].items():
                    if aa == a:
                        d[(e, own)] += v
                for (e, aa, own), v in vals[i].items():
                    if aa == a:
                        d[(e, own)] -= v
                d = {k: v for k, v in d.items() if v}
                exact_sum += sum(d.values(), F(0))
                if step.startswith('structure_') and not d:
                    continue
                tot = 0
                if step == 'booking':
                    rest = defaultdict(F, d)
                    for g in sorted(groups, key=lambda g: (g[0], self.code.get(g[1], ''), self.code.get(g[2], ''))):
                        lt, f, b, decl = g
                        # ties by a stable key (decision 98), never by the order the database returned rows: a booking
                        # moves the same amount out of one entity and into another, so equal sizes are the rule here
                        for (e, aa, own), v in sorted(bvals[g].items(), key=lambda kv: (-abs(kv[1]), self.code.get(kv[0][0], ''),
                                                                                        self.code.get(kv[0][1], ''), not kv[0][2])):
                            if aa != a or not v:
                                continue
                            rest[(e, own)] -= v
                            path = dict(types=[lt], members=[self.code[f], self.code[decl[0]]], date=asof.isoformat()) if decl else None
                            tot += add('booking', e, own, v, issue=lt, member=self.code[f], booked_to=self.code[b],
                                       declared=[self.code[x] for x in decl], path=path)
                    for (e, own), v in sorted(rest.items(), key=lambda kv: (-abs(kv[1]), self.code.get(kv[0][0], ''), not kv[0][1])):
                        if v:
                            tot += add('booking', e, own, v, issue='other')
                else:
                    it = info.get(step)
                    for (e, own), v in sorted(d.items(), key=lambda kv: (-abs(kv[1]), self.code.get(kv[0][0], ''), not kv[0][1])):
                        extra = {}
                        if it:
                            p = next((p for p in it['paths'] if p['members'][0] == self.code.get(e)), it['paths'][0] if it['paths'] else None)
                            extra = dict(change=it['title'], path=p)
                        tot += add(step, e, own, v, **extra)
                sd = dict(id=step, amount=int(tot))
                if step in info:
                    it = info[step]
                    sd.update(kind=it['kind'], change=it['title'], change_set=it['cs'], effective=it['effective'].isoformat(),
                              paths=it['paths'])
                steps.append(sd)
            dA, dB = conA['tb'].get(a, 0), conB['tb'].get(a, 0)
            reported = (dB - dA) * ns
            rounding = reported - sum(x['amount'] for x in lines)
            ex = (conB['exact'].get(a, F(0)) - conA['exact'].get(a, F(0)))
            # decision 60: whether the change is good news: more revenue and less expense are favourable; a balance
            # sheet or statistical account has no such direction (None)
            better = {'revenue': 1, 'expense': -1}.get(self.acls.get(a, {}).get('cls'))
            tables[a] = dict(kind='consolidation', account=self.code.get(a, str(a)), node=self.code.get(node, str(node)), scale=2,
                             from_value=dA * ns, to_value=dB * ns, total=reported, steps=steps, lines=lines, rounding=rounding,
                             better_direction=better, favourable=(None if better is None else reported * better > 0) if reported else None,
                             as_of=asof.isoformat(), from_as_of=(A.get('date') or self.pend[A['period']]).isoformat(),
                             cs=str(B['cs']) if B.get('cs') else None, reader=who)
            checks[a] = dict(exact_steps_equal_engine=exact_sum == ex,
                             table_sums_to_reported=sum(x['amount'] for x in lines) + rounding == reported,
                             structure_split_complete=split_complete, rounding=rounding, lines=len(lines))
        return dict(tables=tables, checks=checks, A=conA, B=conB,
                    items=[dict(id=it['id'], kind=it['kind'], change=it['title'], change_set=it['cs'],
                                effective=it['effective'].isoformat(), paths=it['paths']) for it in items],
                    booking=[dict(issue=g[0], member=self.code[g[1]], booked_to=self.code[g[2]],
                                  declared=[self.code[x] for x in g[3]]) for g in sorted(groups, key=str)],
                    booking_notes=notes)

    def explain_derived(self, A, B, path, slot_col, accounts, groups=None, reader=None, top=8):
        """Why a total re-keyed through a path of links moved between two periods: pay by function through
        position -> cost centre -> function, cost by function through cost centre -> function.

        A, B      reads: dict(scenario, period, cs=None); path: link type codes; slot_col: the booked slot the
                  path starts from (d1 .. d6); accounts: account ids summed; groups: the path's end members to
                  explain (None: every one that moved); reader: runs at that person's clearance (as_reader), so a
                  path that starts at a position needs personal clearance (the database refuses the slot otherwise)
        States, each in exact reporting currency: claims A through A's links (the engine's read A); claims B with
        B's booking issues taken out and A's put back, at A's rates, through A's links (volume); claims B (booking:
        ul.claim_booking on the same slot); A's links with one change at a time switched to B's, in effective-date
        order (structure, one step per change set: an assignment, a mapping move, a lineage split or merge; a
        member A's links do not know, such as a cost centre made by a split, is read through its lineage link to
        the member it came from until its own change applies); B's links; B's rates (the engine's read B). Steps
        telescope to the engine's change exactly; lines name the start member and, for a structure line, the
        route through the links that the change made (path, checked by the database against the link table)."""
        with self.as_reader(reader, ()) as who:
            return self._explain_derived(A, B, path, slot_col, accounts, groups, who, top)

    def _derived_rows(self, R, slot_col, accounts):
        return [(k, a, u, int(v)) for k, a, x, u, v in
                self.s.q("select * from ul.claim_by_slot(%s, %s, %s, %s)", (R['scenario'], R['period'], slot_col, accounts or self.money_accounts)) if k is not None]

    def _explain_derived(self, A, B, path, slot_col, accounts, groups, who, top):
        pA, pB = A['period'], B['period']
        dA, dB = A.get('date') or self.pend[pA], B.get('date') or self.pend[pB]
        ltc = {c: l for l, c, *_ in self.ltypes}
        types = [ltc[c] for c in path]

        def adj(d, cs):
            out = {t: defaultdict(list) for t in types}
            for lt, f, q, t, p, w, props, stg in self.links(d, cs):
                if lt in out and t is not None:
                    out[lt][f].append((t, F(w)))
            return {t: {f: sorted(v) for f, v in m.items()} for t, m in out.items()}
        adjA, adjB = adj(dA, A.get('cs')), adj(dB, B.get('cs'))
        # lineage: the members a path's members came from (lineage links new -> old, weight = share)
        lin_types = {l for l, c, sem, *_ in self.ltypes if sem == 'lineage'}
        linA, linB = defaultdict(list), defaultdict(list)
        for d, cs, out in ((dA, A.get('cs'), linA), (dB, B.get('cs'), linB)):
            for lt, f, q, t, p, w, props, stg in self.links(d, cs):
                if lt in lin_types and t is not None:
                    out[f].append((t, F(w)))
        new_lin = {f for f in linB if sorted(linB[f]) != sorted(linA.get(f, []))}
        atoms = [('hop', t, f) for t in types for f in set(adjA[t]) | set(adjB[t]) if adjA[t].get(f) != adjB[t].get(f)]
        atoms += [('lin', None, f) for f in new_lin]

        def route(k, applied, i=0):
            """{end member: weight} for start member k with the applied atoms switched to B's links."""
            if i == len(types):
                return {k: F(1)}
            t = types[i]
            nx = (adjB if ('hop', t, k) in applied else adjA)[t].get(k)
            if nx is None and k in new_lin and ('lin', None, k) not in applied:
                out = defaultdict(F)
                for pred, wl in linB[k]:
                    for b, w in route(pred, applied, i).items():
                        out[b] += w * wl
                return out
            out = defaultdict(F)
            for nxt, w in nx or ():
                for b, w2 in route(nxt, applied, i + 1).items():
                    out[b] += w * w2
            return out
        # which change each atom comes from
        evs = self._link_events(set(types) | lin_types, {f for _, _, f in atoms}, [A.get('cs'), B.get('cs')])
        by = defaultdict(list)
        for v in evs:
            by[(v['lt'], v['f'])].append(v)
        lo, hi = (min(dA, dB) + timedelta(days=1) if dA != dB else dA), max(dA, dB)
        items = {}
        for at in atoms:
            kind, t, f = at
            cand = by[(t, f)] if kind == 'hop' else [v for v in evs if v['f'] == f and v['lt'] in lin_types]
            ev = self._pick_event(cand, lo, hi, B.get('cs') or A.get('cs'))
            if ev and ev[0]['cs']:
                ik = ('cs', ev[0]['cs'])
            elif ev:
                ik = ('link', ev[0]['link'], ev[1], ev[2])
            else:
                ik = at
            it = items.setdefault(ik, dict(atoms=[], cs=ev[0]['cs'] if ev else None, title=ev[0]['title'] if ev else None,
                                           cs_kind=ev[0]['cs_kind'] if ev else None,
                                           effective=(ev[0]['cs_eff'] if ev and ev[0]['cs'] else ev[2]) if ev else dB, sem=set()))
            it['atoms'].append(at)
            if kind == 'lin':
                it['sem'].add('lineage')
            else:
                it['sem'].add(next(sem for l, c, sem, *_ in self.ltypes if l == t))
        items = sorted(items.values(), key=lambda it: (it['effective'], it['title'] or '', str(it['atoms'][0])))
        for i, it in enumerate(items):
            it['id'] = f'structure_{i + 1}'
            it['kind'] = ' and '.join(sorted(it['sem']))
            if not it['title']:
                kind, t, f = it['atoms'][0]
                it['title'] = (f"lineage of {self.code[f]}" if kind == 'lin' else
                               f"{next(c for l, c, *_ in self.ltypes if l == t)} of {self.code[f]}") + ' (link loaded without a change set)'
        # amounts: A's rows rounded at A's rates (the engine's read A), B's rows exact at A's rates until the rate step
        rowsA, rowsB = self._derived_rows(A, slot_col, accounts), self._derived_rows(B, slot_col, accounts)

        # a booking issue moves this view only when the view reads the member it books wrongly: a view that starts at
        # the booked cost centre (d1) shows T&E or pay booked to the wrong cost centre where it was booked; a view that
        # starts at the position follows the position's links, so the same issue changes none of its figures and is
        # listed as a note
        slot_dim = self.s.one("select dim_id from ul.dim where tenant_id = ul.t() and application_id = %s and slot = %s", (self.app, int(slot_col[1:])))
        to_dim = {c: td for l, c, sem, fd, td, w in self.ltypes}
        notes = defaultdict(int)

        def bk(R, sg=1):
            out = defaultdict(lambda: defaultdict(int))
            for lt, f, b, decl, sm, e, a, fl, cpm, u, pid, amt in self.s.q(
                    "select * from ul.claim_booking(%s, %s, %s, null, %s, %s, %s)", (self.app, R['scenario'], self.pend[R['period']], slot_col,
                                                                                      self.pend[R['period']], accounts)):
                if sm is not None and pid == R['period']:
                    if to_dim.get(lt) != slot_dim:
                        notes[(lt, f, b, tuple(decl or ()))] += sg * int(amt)
                        continue
                    out[(lt, f, b, tuple(decl or ()))][(sm, u)] += int(amt)
            return out
        bkA, bkB = bk(A, -1), bk(B)
        engA = defaultdict(F)
        for k, a, u, v in rowsA:
            engA[k] += self.to_rep(v, u, pA)
        b_exact = defaultdict(F)
        for k, a, u, v in rowsB:
            b_exact[k] += self.to_rep(v, u, pA, exact=True)
        gnet = {}
        vol_amt = defaultdict(F, b_exact)
        for g in set(bkA) | set(bkB):
            net = defaultdict(F)
            for (k, u), v in bkB.get(g, {}).items():
                net[k] += self.to_rep(v, u, pA, exact=True)
            for (k, u), v in bkA.get(g, {}).items():
                net[k] -= self.to_rep(v, u, pA, exact=True)
            net = {k: v for k, v in net.items() if v}
            if net:
                gnet[g] = net
                for k, v in net.items():
                    vol_amt[k] -= v
        engB = defaultdict(F)
        for k, a, u, v in rowsB:
            engB[k] += self.to_rep(v, u, pB)

        def value(amts, applied):
            out = defaultdict(lambda: defaultdict(F))      # end member -> start member -> amount
            for k, v in amts.items():
                if v:
                    for b, w in route(k, applied).items():
                        out[b][k] += v * w
            return out
        applied, maps = set(), []
        for it in items:
            applied = applied | set(it['atoms'])
            maps.append(frozenset(applied))
        none = frozenset()
        S = [value(engA, none), value(vol_amt, none), value(b_exact, none)]
        S += [value(b_exact, m) for m in maps]
        S += [value(engB, maps[-1] if maps else none)]
        step_ids = ['volume', 'booking'] + [it['id'] for it in items] + ['rate']
        # the engine's own reads, through path_map, for the exact check and the reported figures
        def engine(R, eng):
            m = defaultdict(list)
            for a_, b_, w in self.s.q("select start_id, end_id, weight from ul.path_map(%s, %s, %s, null, %s)",
                                       (self.app, path, R.get('date') or self.pend[R['period']], R.get('cs'))):
                m[a_].append((b_, F(w)))
            out = defaultdict(F)
            for k, v in eng.items():
                for b_, w in m.get(k, ()):
                    out[b_] += v * w
            return out
        exA, exB = engine(A, engA), engine(B, engB)
        repA = {b_: rnd(v) for b_, v in exA.items()}
        repB = {b_: rnd(v) for b_, v in exB.items()}
        sign = dict(self.s.q("select account_id, normal_sign from ul.account_class where tenant_id = ul.t() and tx_to is null"))
        ns = sign.get(accounts[0], 1) if accounts else 1
        if groups is None:
            groups = sorted({b_ for b_ in set(repA) | set(repB) if repA.get(b_, 0) != repB.get(b_, 0)}, key=lambda b_: self.code[b_])
        info = {it['id']: it for it in items}
        acc_name = '+'.join(self.code[a] for a in accounts)
        tables, checks = {}, {}
        for b_ in groups:
            lines, steps, exact_sum = [], [], F(0)

            def add(step, label, v, **extra):
                r = rnd(v * ns)
                if r:
                    lines.append(dict(id=f'L{len(lines) + 1}', step=step, entity=label, place='own', amount=r, exact=str(v * ns), **extra))
                return r
            for i, step in enumerate(step_ids):
                d = defaultdict(F)
                for k, v in S[i + 1].get(b_, {}).items():
                    d[k] += v
                for k, v in S[i].get(b_, {}).items():
                    d[k] -= v
                d = {k: v for k, v in d.items() if v}
                exact_sum += sum(d.values(), F(0))
                if step.startswith('structure_') and not d:
                    continue
                tot = 0
                if step == 'booking':
                    rest = defaultdict(F, d)
                    for g in sorted(gnet, key=str):
                        lt, f, bb, decl = g
                        part = defaultdict(F)
                        for k, v in gnet[g].items():
                            for e2, w in route(k, none).items():
                                if e2 == b_:
                                    part[k] += v * w
                        for k, v in part.items():
                            rest[k] -= v
                        v = sum(part.values(), F(0))
                        if v:
                            pth = dict(types=[lt], members=[self.code[f], self.code[decl[0]]], date=dB.isoformat()) if decl else None
                            tot += add('booking', self.code[f], v, issue=lt, member=self.code[f], booked_to=self.code[bb],
                                       declared=[self.code[x] for x in decl], path=pth)
                    v = sum(rest.values(), F(0))
                    if v:
                        tot += add('booking', 'other', v, issue='other')
                else:
                    ranked = sorted(d.items(), key=lambda kv: (-abs(kv[1]), self.code[kv[0]]))
                    for k, v in ranked[:top]:
                        extra = {}
                        if step in info:
                            j = int(step.split('_')[1]) - 1
                            # the route the change made; for a member the change took away from this group, the route
                            # it had before the change, on the earlier date
                            pth = self._route_path(k, path, maps[j], adjA, adjB, types, b_, dB) or \
                                self._route_path(k, path, maps[j - 1] if j else none, adjA, adjB, types, b_, dA)
                            extra = dict(change=info[step]['title'], path=pth)
                        tot += add(step, self.code[k], v, **extra)
                    v = sum((x for _, x in ranked[top:]), F(0))
                    if v:
                        tot += add(step, f'{len(ranked) - top} other members', v)
                sd = dict(id=step, amount=int(tot))
                if step in info:
                    it = info[step]
                    sd.update(kind=it['kind'], change=it['title'], change_set=it['cs'], effective=it['effective'].isoformat())
                steps.append(sd)
            fv, tv = repA.get(b_, 0) * ns, repB.get(b_, 0) * ns
            rounding = tv - fv - sum(x['amount'] for x in lines)
            tables[b_] = dict(kind='derived', account=acc_name, node=self.code[b_], scale=2, from_value=fv, to_value=tv,
                              total=tv - fv, steps=steps, lines=lines, rounding=rounding, as_of=dB.isoformat(),
                              from_as_of=dA.isoformat(), cs=str(B['cs']) if B.get('cs') else None, reader=who,
                              view=dict(path=list(path), slot=slot_col))
            checks[b_] = dict(exact_steps_equal_engine=exact_sum * ns == (exB.get(b_, F(0)) - exA.get(b_, F(0))) * ns,
                              table_sums_to_reported=sum(x['amount'] for x in lines) + rounding == tv - fv,
                              rounding=rounding, lines=len(lines))
        unmapped = {R: sum((v for k, v in eng.items() if not route(k, m)), F(0)) for R, eng, m in
                    (('A', engA, none), ('B', engB, maps[-1] if maps else none))}
        return dict(tables={self.code[b_]: t for b_, t in tables.items()}, checks={self.code[b_]: c for b_, c in checks.items()},
                    items=[dict(id=it['id'], kind=it['kind'], change=it['title'], change_set=it['cs'], effective=it['effective'].isoformat())
                           for it in items],
                    booking=[dict(issue=g[0], member=self.code[g[1]], booked_to=self.code[g[2]], declared=[self.code[x] for x in g[3]])
                             for g in sorted(gnet, key=str)],
                    booking_notes=[dict(issue=g[0], member=self.code[g[1]], booked_to=self.code[g[2]], declared=[self.code[x] for x in g[3]],
                                        amount_local_net=v) for g, v in sorted(notes.items(), key=str) if v],
                    unmapped={k: str(v) for k, v in unmapped.items()})

    def _route_path(self, k, path, applied, adjA, adjB, types, end, d):
        """The route from start member k to end member through the links in force once the change applied: the path a
        structure line cites (employee position -> cost centre -> function)."""
        def walk(m, i, acc):
            if i == len(types):
                return acc if m == end else None
            t = types[i]
            for nxt, w in (adjB if ('hop', t, m) in applied else adjA)[t].get(m, ()):
                r = walk(nxt, i + 1, acc + [nxt])
                if r:
                    return r
            return None
        r = walk(k, 0, [k])
        if not r:
            return None
        return dict(types=list(path), members=[self.code[x] for x in r], date=d.isoformat())

    def consolidation_journals(self, scenario, period, node, con=None):
        """The consolidation as journals a person can review: what the engine computes on read, drafted, never posted
        (decision 2, option B: consolidation entries are engine output, stored only in the approval snapshot).
          elimination   one journal per (kind, entity, node where it is eliminated): intercompany, investment and
                        equity, NCI, records, associates, disposals, ownership changes. Lines rounded to the cent so
                        that every (account, flow) totals exactly what the engine reports; each journal balances, its
                        rounding on the consolidation equity adjustment line (as the engine's).
          translation   one journal per entity: each account's translation difference (flow F_FX) against CTA.
          cash_flow     the cash flow adjustments: acquisitions and disposals net of cash, FX on cash, non-cash
                        add-backs, translation rounding, as the cash flow statement shows them.
        Blockers: an ownership change in the year whose frozen record is missing (ul.consolidation_requirements):
        its eliminations cannot be drafted until a person approves the record.
        Checks: every journal balances; eliminations equal the engine's elimination lines per account and flow;
        entity lines plus all journals equal the consolidated trial balance per account; the cash flow
        adjustments equal Engine.cash_flow and the cash flow identity holds."""
        con = con or self.consolidate(scenario, period, node)
        fx, cta = self.flow['F_FX'], set(self.by_role['cta'])
        eadj = self.by_role['consol_equity_adj'][0]
        req = self.s.q("select entity_id, investor_id, record_needed from ul.consolidation_requirements(%s, %s)",
                       (self.app, self.pend[period]))
        blockers = [dict(entity=self.code[e], investor=self.code.get(i), record_needed=r) for e, i, r in req if r]
        # elimination journals: exact lines, rounded so that each (account, flow) total is the engine's
        items = []
        for kind, inv, e, n, ls in con['elims_exact']:
            items.append(dict(kind=kind, entity=e, investor=inv, node=n, exact=defaultdict(F)))
            for a, f, v in ls:
                items[-1]['exact'][(a, f)] += v
        tot_exact, owner = defaultdict(F), {}
        for j, it in enumerate(items):
            it['lines'] = {}
            for k, v in it['exact'].items():
                tot_exact[k] += v
                it['lines'][k] = rnd(v)
                if k not in owner or abs(v) > abs(items[owner[k]]['exact'][k]):
                    owner[k] = j
        for k, v in tot_exact.items():
            got = sum(it['lines'].get(k, 0) for it in items)
            if rnd(v) != got:
                items[owner[k]]['lines'][k] += rnd(v) - got
        journals = []
        for it in items:
            lines = defaultdict(int)
            for (a, f), v in it['lines'].items():
                lines[(a, f)] += v
            byf = defaultdict(int)
            for (a, f), v in lines.items():
                byf[f] += v
            for f, v in byf.items():
                if v:
                    lines[(eadj, f)] -= v          # the journal's rounding, where the engine puts it
            journals.append(dict(type='elimination', kind=it['kind'], entity=self.code[it['entity']],
                                 investor=self.code.get(it['investor']), node=self.code.get(it['node']),
                                 lines=[dict(account=self.code[a], flow=self.flow_code[f], amount=v)
                                        for (a, f), v in sorted(lines.items(), key=lambda kv: (self.code[kv[0][0]], kv[0][1])) if v]))
        # translation journals: each entity's F_FX lines against its CTA
        by_ent = defaultdict(list)
        for (n, a, f), v in con['lines'].items():
            if n != 'elim' and f == fx and v:
                by_ent[n].append(dict(account=self.code[a], flow='F_FX', amount=v))
        for n, ls in sorted(by_ent.items(), key=lambda kv: self.code[kv[0]]):
            journals.append(dict(type='translation', kind='cta', entity=self.code[n], node=self.code[n], lines=ls))
        cf = self.cash_flow(con)
        cfa_keys = ('acquisitions_net_of_cash', 'disposals_net_of_cash', 'fx_on_cash', 'non_cash_addbacks', 'translation_rounding')
        cfa = [dict(line=k, amount=cf.get(k, 0)) for k in cfa_keys]
        # checks
        bal = all(sum(l['amount'] for l in j['lines']) == 0 for j in journals)
        el = defaultdict(int)
        for j in journals:
            if j['type'] == 'elimination':
                for l in j['lines']:
                    el[(l['account'], l['flow'])] += l['amount']
        eng = defaultdict(int)
        for (n, a, f), v in con['lines'].items():
            if n == 'elim':
                eng[(self.code[a], self.flow_code[f])] += v
        el_ok = {k: v for k, v in el.items() if v} == {k: v for k, v in eng.items() if v}
        rebuilt = defaultdict(int)
        for (n, a, f), v in con['lines'].items():
            if n != 'elim' and f != fx and a not in cta:
                rebuilt[self.code[a]] += v
        for (n, a, f), v in con['lines'].items():      # CTA on flows other than F_FX: the engine's per-flow rounding
            if n != 'elim' and f != fx and a in cta:
                rebuilt[self.code[a]] += v
        for j in journals:
            for l in j['lines']:
                rebuilt[l['account']] += l['amount']
        tb_ok = {k: v for k, v in rebuilt.items() if v} == {self.code[a]: v for a, v in con['tb'].items() if v}
        checks = dict(journals_balance=bal, eliminations_equal_engine=el_ok, journals_rebuild_tb=tb_ok,
                      cash_flow_identity=cf['identity_ok'],
                      cfa_equal_engine=all(c['amount'] == cf.get(c['line'], 0) for c in cfa))
        tb_hash = hashlib.sha256(json.dumps(sorted((self.code[a], v) for a, v in con['tb'].items())).encode()).hexdigest()
        return dict(scenario=scenario, period=period, node=self.code.get(node), journals=journals, cash_flow_adjustments=cfa,
                    blockers=blockers, checks=checks, tb_hash=tb_hash)

    def draft_record(self, kind, scenario, entity, investor, effective, uplift=0, tax_bp=0, nci_measurement='proportionate',
                     nci_fv=None, prev_fv=0, impairment=0, retained_fv=0, uplift_life_months=None):
        """The basis and lines of a consolidation record, drafted from the claims as they stand, for a person to check
        and approve (ul.record_create freezes them). Amounts in the entity's own currency (cents). Valuation
        judgments are arguments: uplift and tax rate, the NCI's fair value under full goodwill, the fair value of an
        interest held before control, an impairment, the fair value of an interest kept after control is lost.
          acquisition, step_acquisition  lines by role: share_capital, retained_earnings and preacq_earnings eliminate the
                                         entity's equity at the acquisition date; fv_uplift, dtl, goodwill, nci_equity at
                                         acquisition, investment (the consideration, at the acquisition rate) and prevheld_fv
          impairment                     goodwill down, goodwill_impairment up
          loss_of_control                fv_retained_interest (read by the operator) against retained_fv_gain (not read:
                                         the gain is computed), so the lines sum to zero like any record
          equity_transaction             no lines: the operator computes the transfer with the NCI from the ownership
                                         change and the investor's claims; the record freezes the price it rests on
        Returns (basis, lines) ready for ul.record_create."""
        pinfo = {p[0]: p for p in self.periods}
        pp = next(p[0] for p in self.periods if p[4] <= effective <= p[5])
        prior = self.pprev[pp]
        u = self.entity_currency().get(entity, self.rep_unit)
        before = [x for x in self.local_tb(scenario, prior) if x[0] == entity and x[4] == u]
        na0 = sum(v for e, a, f, cp, uu, pid, v in before if self.acls[a]['cls'] in ('asset', 'liability'))
        st = self.structure(effective)
        cps = {m for m, x in st['cp_entity'].items() if x == entity}
        fopen = self.flow['F_OPEN']
        inv_rows = [x for x in self.local_tb(scenario, pp) if x[0] == investor and x[5] == pp and x[2] != fopen
                    and self.acls[x[1]]['role'] == 'investment' and x[3] in cps]
        px = sum(x[6] for x in inv_rows)
        acc = lambda role: self.by_role[role][0]
        basis = {'net_assets_local': int(na0), 'consideration_local': int(px), 'unit_id': u, 'kind': kind}
        lines = []
        if kind in ('acquisition', 'step_acquisition'):
            same_year = pinfo[prior][2] == pinfo[pp][2]
            sc0 = re0 = pre0 = 0
            for e, a, f, cp, uu, pid, v in before:
                c = self.acls[a]
                if c['role'] == 'share_capital':
                    sc0 -= v
                elif c['cls'] in ('revenue', 'expense') or c['role'] == 'ic_dividend_paid':
                    if same_year:
                        pre0 -= v
                    else:
                        re0 -= v           # last year's results are this year's opening retained earnings
                elif c['cls'] == 'equity':
                    re0 -= v
            DT = int(rnd(F(uplift * tax_bp, 10000)))
            fvna = sc0 + re0 + pre0 + uplift - DT
            share = None
            for f, rr in self.ownership_runs().items():
                if f == entity:
                    for lo, hi, t, w, m in rr:
                        if t == investor and (lo is None or lo <= effective) and (hi is None or hi > effective):
                            share = w
            full = nci_measurement in ('full', 'fair_value')
            NCI0 = int(nci_fv) if full else int(rnd(fvna * (1 - share)))
            ir = self.entity_currency().get(investor, self.rep_unit)
            cons_rep = px * self.rate(ir, pp, 'average')
            CONS = int(rnd(cons_rep / self.rate(u, prior, 'closing')))
            GW = CONS + prev_fv + NCI0 - fvna
            for role, v in (('share_capital', sc0), ('retained_earnings', re0), ('preacq_earnings', pre0), ('fv_uplift', uplift),
                            ('dtl', -DT), ('goodwill', GW), ('nci_equity', -NCI0), ('investment', -CONS), ('prevheld_fv', -prev_fv)):
                if v:
                    lines.append({'account_id': acc(role), 'unit_id': u, 'amount': int(v)})
            basis.update(share=str(share), uplift_local=uplift, dtl_local=DT, nci_at_acquisition_local=NCI0,
                         fv_previously_held_local=prev_fv, consideration_entity_ccy=CONS, goodwill_local=GW,
                         nci_measurement='full' if full else 'proportionate')
            if uplift:
                basis['uplift_life_months'] = int(uplift_life_months or 36)
        elif kind == 'impairment':
            lines = [{'account_id': acc('goodwill'), 'unit_id': u, 'amount': -int(impairment)},
                     {'account_id': acc('goodwill_impairment'), 'unit_id': u, 'amount': int(impairment)}]
            basis['impairment_local'] = int(impairment)
        elif kind == 'loss_of_control':
            lines = [{'account_id': acc('fv_retained_interest'), 'unit_id': u, 'amount': int(retained_fv)},
                     {'account_id': acc('retained_fv_gain'), 'unit_id': u, 'amount': -int(retained_fv)}]
            basis['fv_retained_interest_local'] = int(retained_fv)
        elif kind != 'equity_transaction':
            raise ValueError(f'no draft for a {kind} record')
        return basis, lines

    def cash_flow(self, con):
        """Indirect cash flow from translated, consolidated lines by flow. The cash flow adjustments: acquisitions
        come from F_ACQ flows plus the consideration paid for subsidiaries acquired in the year (moved out of
        investing), disposals from F_DISP flows plus the gain on disposal, FX on cash from F_FX, non-cash
        reclasses (F_RECLASS) drop out."""
        cf = defaultdict(int)
        cash_acc = {a for a, v in self.acls.items() if v['cf'] == 'cash'}
        cta = set(self.by_role['cta'])
        disp_roles = {'disposal_gain', 'disposal_net_assets', 'cta_recycled', 'nci_derecognised', 'retained_fv_gain'}
        for (e, a, f), v in con['lines'].items():
            c, fc = self.acls[a], self.flow_code.get(f)
            if a in cash_acc:
                if fc != 'F_OPEN':
                    cf['_cash_change'] += v
                if fc == 'F_FX':
                    cf['fx_on_cash'] += v
                continue
            if a in cta:
                if fc == 'F_DISP':
                    cf['disposals_net_of_cash'] -= v      # the sold entity's translation reserve leaves with it
                elif fc not in ('F_OPEN', 'F_RECLASS'):
                    cf['_cta'] += v
                continue
            if fc == 'F_OPEN':
                continue
            if fc == 'F_FX':
                cf['_fx_noncash'] += v
                continue
            if c['cls'] in ('revenue', 'expense'):
                cf['net_income'] -= v
                if c['role'] in disp_roles or fc == 'F_DISP':   # the gain, and what leaves with the sold entity
                    cf['non_cash_addbacks'] += v
                    cf['disposals_net_of_cash'] -= v
                elif fc == 'F_ACQ':                       # e.g. the remeasurement of an interest held before control
                    cf['non_cash_addbacks'] += v
                    cf['acquisitions_net_of_cash'] -= v
                elif fc == 'F_RECLASS':
                    cf['non_cash_addbacks'] += v
                continue
            if fc == 'F_RECLASS':
                continue
            if fc == 'F_ACQ':
                cf['acquisitions_net_of_cash'] -= v
            elif fc == 'F_DISP':
                cf['disposals_net_of_cash'] -= v
            else:
                cat = c['cf'] or 'none'
                key = {'operating': 'working_capital', 'non_cash': 'non_cash_addbacks', 'none': 'non_cash_addbacks',
                       'investing': 'investing', 'financing': 'financing'}[cat]
                cf[key] -= v
        cf['investing'] += con.get('consideration', 0)
        cf['acquisitions_net_of_cash'] -= con.get('consideration', 0)
        # translation leaves a few units of rounding between FX on non-cash lines and CTA; show it, never hide it
        cf['translation_rounding'] = -(cf['fx_on_cash'] + cf['_fx_noncash'] + cf['_cta'])
        cf['operating'] = cf['net_income'] + cf['non_cash_addbacks'] + cf['working_capital'] + cf['translation_rounding']
        cf['rounding_small'] = abs(cf['translation_rounding']) <= len(con.get('ents', ())) * 2
        total = cf['operating'] + cf['investing'] + cf['financing'] + cf['acquisitions_net_of_cash'] + cf['disposals_net_of_cash'] + cf['fx_on_cash']
        cf['total'] = total
        cf['identity_ok'] = cf['_cash_change'] == total
        return dict(cf)

    # ------------------------------------------------------------------ change-set impact preview
    def access(self, date, cs=None):
        """Who can read what through responsibility links (and the hierarchy below the member they own)."""
        resp = set(self.types('responsibility'))
        hier = {lt: fd for lt, code, sem, fd, td, w in self.ltypes if sem == 'hierarchy'}
        out, deny = set(), set()
        L = self.links(date, cs)
        for lt, f, q, t, pr, w, props, stg in L:
            acc = (props or {}).get('access', 'write')
            if lt in resp and pr is not None and acc not in ('none', 'deny_write'):
                # decision 67: write and read grant reading, deny removes the subtree (deny_write only limits writing)
                tgt = deny if acc == 'deny' else out
                tgt.add((str(pr), f))
                for h, fd in hier.items():
                    if fd == self.mdim.get(f):
                        for (d,) in self.s.q("select descendant_id from ul.closure(%s, %s, null, %s) where ancestor_id = %s", (h, date, cs, f)):
                            tgt.add((str(pr), d))
        return out - deny

    def preview(self, cs, scenario, period, node, paths=(), statement_tree=None, verify=False, reader=None):
        """The preview a person sees (decision 118). With reader set, it runs as that person (their clearance and
        entity scope, under row security) with the access they have before the change: a change that would bring an
        entity they cannot read today into what the preview consolidates shows no consolidated figures (balances,
        eliminations, CTA, NCI, cash flow, statement lines), only that they are withheld and how many entities cause it.
        Otherwise it is the platform service's full preview, for the approver's screen and the tests. Moving a hidden
        entity under your own node and reading it in the dry run is the leak this closes; ul.cs_approve refuses the
        approval that would widen the requester's access."""
        if reader is None:
            return self._preview(cs, scenario, period, node, paths, statement_tree, verify)
        eff = self.s.one("select effective from ul.change_set where tenant_id = ul.t() and change_set_id = %s", (cs,))
        scope = self.s.one("select ul.entity_scope_for(%s, %s)", (reader, self.app))
        ids = {int(x) for x in scope.strip('{}').split(',') if x}
        dates = [self.pend[period], eff]
        hidden = (self.node_entities(node, dates) | self.node_entities(node, dates, cs)) - ids
        cons_parts = {'consolidation', 'cta_by_entity', 'nci', 'cash_flow', 'statement'}
        with self.as_reader(reader) as who:
            out = self._preview(cs, scenario, period, node, paths, statement_tree, verify, skip=cons_parts if hidden else frozenset())
        out['reader'] = who
        if hidden:
            out['withheld'] = dict(parts=sorted(cons_parts & set(out['computed'] + out.get('withheld_parts', []))),
                                   entities=len(hidden),
                                   reason='the change reads entities you cannot read today, so its consolidated figures are not shown to you')
        out.pop('withheld_parts', None)
        return out

    def _preview(self, cs, scenario, period, node, paths=(), statement_tree=None, verify=False, skip=frozenset()):
        """What a structure change set would change, before anyone approves it. Each link type declares the effects
        its changes can have (its semantic's set, or a narrower one); the preview computes only the parts those
        words name (ul.link_effect maps each word to a part): consolidated balances and eliminations, CTA, NCI,
        cash flow, derived views, statement lines, claims and plans on the touched members, reclass journals,
        allocations, access, checks, definitions, and the workflow (critical path, dependents).
        verify=True computes every part and lists under 'undeclared' any part that moved although no touched type
        declared it: a declaration that is too narrow is a finding, never a silent gap. Returns the fingerprint to approve."""
        s, c = self.s, self.code
        date = self.pend[period]
        eff = s.one("select effective from ul.change_set where tenant_id = ul.t() and change_set_id = %s", (cs,))
        words = {w for (w,) in s.q("""select distinct unnest(t.effects) from ul.link l join ul.link_type t on t.tenant_id = l.tenant_id
                                      and t.link_type_id = l.link_type_id where l.tenant_id = ul.t() and l.change_set_id = %s""", (cs,))}
        part_of = dict(s.q("select code, preview_part from ul.link_effect"))
        want = {part_of[w] for w in words}
        run = set(part_of.values()) if verify else want
        withheld_parts = sorted(run & set(skip))
        run -= set(skip)
        cs_types = {r[0] for r in s.q("select distinct link_type_id from ul.link where tenant_id = ul.t() and change_set_id = %s", (cs,))}
        out = dict(effective=str(eff), effects=sorted(words), computed=sorted(run), skipped=sorted(set(part_of.values()) - run))
        if withheld_parts:
            out['withheld_parts'] = withheld_parts
        moved = set()
        cons_parts = {'consolidation', 'cta_by_entity', 'nci', 'cash_flow', 'statement'}
        if run & cons_parts:
            B, A = self.consolidate(scenario, period, node), self.consolidate(scenario, period, node, cs=cs)
        if 'consolidation' in run:
            keys = set(B['tb']) | set(A['tb'])
            out['balances'] = {c[k]: (B['tb'].get(k, 0), A['tb'].get(k, 0)) for k in sorted(keys, key=c.get) if B['tb'].get(k, 0) != A['tb'].get(k, 0)}
            def ek(con):
                r = defaultdict(lambda: [0, 0])
                for el in con['elims']:
                    r[el[0]][0] += 1
                    r[el[0]][1] += sum(abs(l[3]) for l in el[3]) // 2
                return dict(r)
            eb, ea = ek(B), ek(A)
            out['eliminations'] = {k: (eb.get(k), ea.get(k)) for k in sorted(set(eb) | set(ea)) if eb.get(k) != ea.get(k)}
            out['consolidated_entities'] = (sorted(c[e] for e in B['ents']), sorted(c[e] for e in A['ents']))
            out['acquired'], out['disposed'] = A['acquired'], A['disposed']
            out['invariants'] = dict(tb_zero=sum(A['tb'].values()) == 0, cta_check=all(v[2] for v in A['cta_check'].values()))
            if out['balances'] or out['eliminations'] or out['consolidated_entities'][0] != out['consolidated_entities'][1] \
                    or A['acquired'] != B['acquired'] or A['disposed'] != B['disposed']:
                moved.add('consolidation')
        if 'cta_by_entity' in run:
            cta = self.by_role['cta'][0]
            def by_ent(con, acc):
                r = defaultdict(int)
                for (e, a, f), v in con['lines'].items():
                    if a == acc and e != 'elim':
                        r[c[e]] += v
                return r
            cb, ca = by_ent(B, cta), by_ent(A, cta)
            out['cta_by_entity'] = {k: (cb.get(k, 0), ca.get(k, 0)) for k in sorted(set(cb) | set(ca)) if cb.get(k, 0) != ca.get(k, 0)}
            if out['cta_by_entity'] or B['tb'].get(cta, 0) != A['tb'].get(cta, 0):
                moved.add('cta_by_entity')
        if 'nci' in run:
            nci = self.by_role['nci_equity'] + self.by_role['nci_income']
            out['nci'] = (sum(B['tb'].get(a, 0) for a in nci), sum(A['tb'].get(a, 0) for a in nci))
            if out['nci'][0] != out['nci'][1]:
                moved.add('nci')
        if 'cash_flow' in run:
            fb, fa = self.cash_flow(B), self.cash_flow(A)
            out['cash_flow'] = {k: (fb.get(k, 0), fa.get(k, 0)) for k in sorted(set(fb) | set(fa))
                                if not k.startswith('_') and isinstance(fb.get(k, 0), int) and not isinstance(fb.get(k, 0), bool) and fb.get(k, 0) != fa.get(k, 0)}
            out.setdefault('invariants', {})['cash_identity'] = fa['identity_ok']
            if out['cash_flow']:
                moved.add('cash_flow')
        if 'derived' in run:
            # derived views (segments, functions, locations ...) through the structure as it would stand
            dv = {}
            for name, path, slot in paths:
                b, ub = self.by_derived(scenario, period, path, slot)
                a, ua = self.by_derived(scenario, period, path, slot, cs=cs)
                d = {k: (b.get(k, 0), a.get(k, 0)) for k in sorted(set(b) | set(a)) if b.get(k, 0) != a.get(k, 0)}
                if d or ub != ua:
                    dv[name] = dict(changes=d, unmapped=(ub, ua))
            out['derived'] = dv
            if dv:
                moved.add('derived')
        if 'statement' in run and statement_tree:
            out['statement'] = self.statement_diff(A, B, statement_tree, date, cs, level=2)
            if out['statement']:
                moved.add('statement')
        if 'checks' in run:
            # checks the structure would raise or clear
            # only the checks that read a type the change set touches can change (verify runs them all)
            s.q("select ul.observe(%s, %s, %s)", (self.app, scenario, period))
            only = None if verify else sorted(cs_types)
            kb = {tuple(r[:3]) for r in s.q("select * from ul.run_checks(%s, %s, null, %s, %s, %s)", (self.app, date, scenario, period, only))}
            ka = {tuple(r[:3]) for r in s.q("select * from ul.run_checks(%s, %s, %s, %s, %s, %s)", (self.app, date, cs, scenario, period, only))}
            out['checks'] = dict(raised=sorted(map(list, ka - kb)), cleared=sorted(map(list, kb - ka)))
            if ka != kb:
                moved.add('checks')
        if 'access' in run:
            sb, sa = self.access(date), self.access(date, cs)
            names = dict(s.q("select principal_id::text, display_name from ul.principal where tenant_id = ul.t()"))
            out['access'] = dict(granted=sorted([names[p], c[m]] for p, m in sa - sb), removed=sorted([names[p], c[m]] for p, m in sb - sa))
            if sa != sb:
                moved.add('access')
        if 'definitions' in run:
            out['definitions'] = [list(r) for r in s.q("select * from ul.cs_definitions(%s)", (cs,))]
            if out['definitions']:
                moved.add('definitions')
        if 'claims_touching' in run:
            # shown, never moved: claims stay where they were booked; journals and derived views say what changes
            touched = [r[0] for r in s.q("select distinct member_id from ul.cs_touched(%s)", (cs,))]
            scn = {v: k for k, v in self.scenario.items()}
            cls = dict(s.q("select scenario_id, scenario_class from ul.scenario where tenant_id = ul.t()"))
            keep = ({'actual'} if verify or 'claims' in words else set()) | ({'plan', 'forecast'} if verify or 'plans' in words else set())
            out['claims_touching'] = [dict(scenario=scn.get(sc, sc), unit=self.unit_code[u], claims=n, amount=int(v))
                                      for sc, u, n, v in s.q("select * from ul.claim_impact(%s, %s)", (touched, eff)) if cls.get(sc) in keep]
        if 'journals' in run:
            out['journals'] = self.reclass_journals(cs, scenario, eff)
            if out['journals']:
                moved.add('journals')
        if 'allocations' in run:
            out['allocations'] = self._alloc_diff(cs, scenario, period, None if verify else cs_types)
            if out['allocations']:
                moved.add('allocations')
        if 'workflow' in run:
            out['workflow'] = self._workflow_diff(cs, date, None if verify else cs_types)
            if out['workflow'].get('critical_path') or out['workflow'].get('dependents'):
                moved.add('workflow')
        if verify:
            out['moved'] = sorted(moved)
            out['undeclared'] = sorted(moved - want)
        out['fingerprint'] = s.one("select ul.cs_fingerprint(%s)", (cs,))
        return out

    def _alloc_diff(self, cs, scenario, period, types=None):
        """Allocation rules over the changed link types (all rules when types is None), and the rules that read
        them through the rule graph: what each would land on each receiver, before and after."""
        s = self.s
        defs = s.q("""select d.code, t.link_type_id from ul.definition d join ul.link_type t on t.tenant_id = d.tenant_id
                      and t.application_id = d.application_id and t.code = d.body->>'link_type'
                      where d.tenant_id = ul.t() and d.application_id = %s and d.kind = 'allocation' and d.status = 'active' and d.tx_to is null""", (self.app,))
        pick = {code for code, lt in defs if types is None or lt in types}
        if types is not None and pick:
            graph = s.q("select from_code, to_code from ul.rule_graph(%s) where from_kind = 'allocation' and to_kind = 'allocation'", (self.app,))
            grew = True
            while grew:
                grew = False
                for f, x in graph:
                    if x in pick and f not in pick:
                        pick.add(f); grew = True
        out = {}
        for code in sorted(pick):
            r = {}
            for k, c_ in (('before', None), ('after', cs)):
                try:
                    a = self.allocate(scenario, period, code, c_)
                    tot = defaultdict(int)
                    for f, t, v in a['lines']:
                        tot[t] += v
                    r[k] = dict(tot)
                except ValueError as x:         # a driver that would be zero after the change is itself an effect to show
                    r[k] = {'error': str(x)}
            d = {k: (r['before'].get(k, 0), r['after'].get(k, 0)) for k in sorted(set(r['before']) | set(r['after'])) if r['before'].get(k, 0) != r['after'].get(k, 0)}
            if d:
                out[code] = d
        return out

    def _workflow_diff(self, cs, date, types=None):
        """Critical path of every workflow definition over a changed dependency type (all when types is None),
        before and after, and the members that depend on what the change touches."""
        s, c = self.s, self.code
        out = {}
        cp = {}
        for code, body, lt in s.q("""select d.code, d.body, t.link_type_id from ul.definition d join ul.link_type t on t.tenant_id = d.tenant_id
                                     and t.application_id = d.application_id and t.code = d.body->>'link_type'
                                     where d.tenant_id = ul.t() and d.application_id = %s and d.kind = 'workflow' and d.status = 'active'
                                       and d.tx_to is null""", (self.app,)):
            if types is not None and lt not in types:
                continue
            q = "select task, early_finish, critical from ul.critical_path(%s, %s, %s, %s, %s)"
            b = s.q(q, (self.app, body['link_type'], body['duration_attr'], date, None))
            a = s.q(q, (self.app, body['link_type'], body['duration_attr'], date, cs))
            fb, fa = max([r[1] for r in b] or [0]), max([r[1] for r in a] or [0])
            crit_b, crit_a = [r[0] for r in b if r[2]], [r[0] for r in a if r[2]]
            if fb != fa or crit_b != crit_a:
                cp[code] = dict(finish=(float(fb), float(fa)), critical_before=crit_b, critical_after=crit_a)
        if cp:
            out['critical_path'] = cp
        dep = {}
        for (m,) in s.q("""select distinct x.member_id from ul.cs_touched(%s) x join ul.link l on l.tenant_id = ul.t() and l.change_set_id = %s
                          join ul.link_type t on t.tenant_id = ul.t() and t.link_type_id = l.link_type_id
                          where (%s::int[] is null or t.link_type_id = any (%s::int[]))""", (cs, cs, list(types) if types is not None else None,
                                                                                         list(types) if types is not None else None)):
            b = {r[0] for r in s.q("select member_id from ul.dependents(%s, %s, null)", (m, date))}
            a = {r[0] for r in s.q("select member_id from ul.dependents(%s, %s, %s)", (m, date, cs))}
            if a != b:
                dep[c[m]] = dict(added=sorted(c[x] for x in a - b), removed=sorted(c[x] for x in b - a))
        if dep:
            out['dependents'] = dep
        return out

    def statement_diff(self, A, B, tree, date, cs, level=1):
        """Statement lines (children of the tree's top nodes) before and after: a presentation change moves totals
        between lines and changes no balance."""
        lt = [r[0] for r in self.ltypes if r[1] == tree][0]
        def lines(con, cs_):
            anc = defaultdict(list)
            for d, a, n, w in self.s.q("select * from ul.closure(%s, %s, null, %s)", (lt, date, cs_)):
                anc[d].append((n, a))
            depth = {}
            for d, al in anc.items():
                top = max(n for n, a in al)
                for n, a in al:
                    depth[(d, a)] = top - n      # 0 = root
            r = defaultdict(int)
            for acc, v in con['tb'].items():
                for n, a in anc.get(acc, []):
                    if depth[(acc, a)] == level:
                        r[self.code[a]] += v
            return r
        b, a = lines(B, None), lines(A, cs)
        return {k: (b.get(k, 0), a.get(k, 0)) for k in sorted(set(b) | set(a)) if b.get(k, 0) != a.get(k, 0)}

    def reclass_journals(self, cs, scenario, eff):
        """When a booked member moves to another home entity (a cost centre to a new legal entity), the claims booked
        on it in the old entity from the effective date are now in the wrong entity. Propose the journals that move
        them, settled intercompany; nothing is posted here."""
        rows = self.s.q("""select l.cs_op, l.link_type_id, l.from_member_id, l.to_member_id, coalesce(o.to_member_id, 0)
                           from ul.link l left join ul.link o on o.tenant_id = l.tenant_id and o.link_id = l.ends_link_id
                           where l.tenant_id = ul.t() and l.change_set_id = %s""", (cs,))
        ent_dim = self.role_dim.get('entity')
        homes = {lt: fd for lt, code, sem, fd, td, w in self.ltypes if sem == 'mapping' and td == ent_dim}
        slot_of = {self.dim_by_code[k]: 'd%d' % v for k, v in self.slot.items()}
        ends = {(lt, f): o for op, lt, f, t, o in rows if op == 'end' and lt in homes}
        js = []
        cp_entity = None
        for op, lt, f, t, o in rows:
            if op != 'add' or (lt, f) not in ends or homes[lt] not in slot_of:
                continue
            old, new = ends[(lt, f)], t
            if cp_entity is None:       # the counterparty -> entity equivalences, read once (not once per moved member)
                eq = set(self.types('equivalence', to_role='entity'))
                cp_entity = {f_: t_ for lt_, f_, q_, t_, p_, w_, pr_, st_ in self.links(eff) if lt_ in eq}
            cpn = [k for k, v in cp_entity.items() if v == new]
            cpo = [k for k, v in cp_entity.items() if v == old]
            ic_r, ic_p = self.by_role['ic_receivable'][0], self.by_role['ic_payable'][0]
            cur = self.entity_currency()
            for e, a, pid, u, v in self.s.q("select * from ul.claims_on_member(%s, %s, %s, %s)", (scenario, slot_of[homes[lt]], f, eff)):
                if e != old or self.acls[a]['cls'] not in ('revenue', 'expense', 'statistical') or not v:
                    continue
                v = int(v)
                if self.acls[a]['cls'] == 'statistical':     # headcount and other statistics move with no settlement
                    js.append(dict(member=self.code[f], period=self.pend[pid].isoformat(), account=self.code[a], lines=[
                        dict(entity=self.code[old], account=self.code[a], amount=-v, unit=self.unit_code[u]),
                        dict(entity=self.code[new], account=self.code[a], amount=v, unit=self.unit_code[u])]))
                    continue
                un = cur.get(new, u)
                vn = v if un == u else rnd(F(v) * self.rate(u, pid, 'average') / self.rate(un, pid, 'average'))
                js.append(dict(member=self.code[f], period=self.pend[pid].isoformat(), account=self.code[a], lines=[
                    dict(entity=self.code[old], account=self.code[a], amount=-v, unit=self.unit_code[u]),
                    dict(entity=self.code[old], account=self.code[ic_r], cp=self.code[cpn[0]] if cpn else None, amount=v, unit=self.unit_code[u]),
                    dict(entity=self.code[new], account=self.code[a], amount=vn, unit=self.unit_code[un]),
                    dict(entity=self.code[new], account=self.code[ic_p], cp=self.code[cpo[0]] if cpo else None, amount=-vn, unit=self.unit_code[un])]))
        return js

    # ------------------------------------------------------------------ derived reporting
    def by_derived(self, scenario, period, path, slot_col, accounts=None, cs=None):
        """Totals of claims re-keyed through a path of link types (CC -> function, position -> CC -> location).
        Works for any path the declarations allow."""
        date = self.pend[period]
        pm = self.s.q("select start_id, end_id, weight from ul.path_map(%s, %s, %s, null, %s)", (self.app, path, date, cs))
        m = defaultdict(list)
        for a, b, w in pm:
            m[a].append((b, F(w)))
        rows = defaultdict(int)
        for k, a, x, u, v in self.s.q("select * from ul.claim_by_slot(%s, %s, %s, %s)", (scenario, period, slot_col, accounts or self.money_accounts)):
            if k is not None:
                rows[k] += self.to_rep(v, u, period)
        rows = rows.items()
        out, unmapped = defaultdict(F), 0
        for k, v in rows:
            if k not in m:
                unmapped += v
                continue
            for b, w in m[k]:
                out[b] += F(v) * w
        return {self.code[b]: rnd(v) for b, v in out.items()}, unmapped

    def by_derived_range(self, scenario, periods, path, slot_col, basis='as_was', as_is_date=None, accounts=None, tx=None):
        """Totals over several periods re-keyed through a path of link types, with the structure basis named:
        as_was maps each period through the structure in force at that period's end (history as it was booked);
        as_is maps every period through the one structure on as_is_date (history restated to today's shape); a
        member renamed, merged or split by then hands its history to its successors by their lineage shares first.
        tx pins the transaction view, so an approved snapshot replays the same answer later."""
        if basis not in ('as_was', 'as_is'):
            raise ValueError('basis is as_was or as_is')
        if basis == 'as_is' and as_is_date is None:
            raise ValueError('as_is needs the one structure date')
        succ = defaultdict(list)
        if basis == 'as_is':
            for a, b, w in self.s.q("select member_id, successor_id, weight from ul.successors(%s, %s)", (as_is_date, tx)):
                succ[a].append((b, F(w)))
        maps = {}
        out, unmapped = defaultdict(lambda: defaultdict(F)), defaultdict(int)
        for period in periods:
            d = self.pend[period] if basis == 'as_was' else as_is_date
            if d not in maps:
                m = defaultdict(list)
                for a, b, w in self.s.q("select start_id, end_id, weight from ul.path_map(%s, %s, %s, %s)", (self.app, path, d, tx)):
                    m[a].append((b, F(w)))
                maps[d] = m
            m = maps[d]
            for k, a, x, u, v in self.s.q("select * from ul.claim_by_slot(%s, %s, %s, %s)", (scenario, period, slot_col, accounts or self.money_accounts)):
                if k is None:
                    continue
                rv = self.to_rep(v, u, period)
                for k2, w2 in (succ.get(k) or [(k, F(1))]):
                    if k2 not in m:
                        unmapped[period] += F(rv) * w2
                        continue
                    for b, w in m[k2]:
                        out[period][b] += F(rv) * w2 * w
        return {p: {self.code[b]: rnd(v) for b, v in row.items()} for p, row in out.items()}, {p: rnd(v) for p, v in unmapped.items()}

    def workforce(self, scenario, period, group_path, k=3, measure='Salaries', hc='Headcount'):
        """Workforce rollup from position grain to any derived group. Done in the database so the caller's own
        clearance never reaches position grain: a group's pay comes back only when it has at least k positions."""
        out = {}
        for g, h, n, pay, sup in self.s.q("select * from ul.workforce(%s, %s, %s, %s, %s, %s, %s)", (self.app, scenario, period, group_path, k, measure, hc)):
            out[self.code[g]] = dict(headcount=float(h), positions=n, pay=None if pay is None else int(pay), suppressed=sup)
        return out

    # ------------------------------------------------------------------ allocation
    def allocate(self, scenario, period, rule_code, cs=None):
        """Run an allocation definition. Fixed shares or driver shares; reciprocal cycles solved exactly as a
        linear system (x = direct + S^T x). Returns proposed lines (claims the engine would add, never stored here)."""
        d = self.s.q("select body from ul.definition where tenant_id = ul.t() and application_id = %s and kind = 'allocation' and code = %s and status = 'active' and tx_to is null", (self.app, rule_code))[0][0]
        lt = self.s.one("select link_type_id from ul.link_type where tenant_id = ul.t() and application_id = %s and code = %s", (self.app, d['link_type']))
        weights = self.s.one("select weights from ul.link_type where tenant_id = ul.t() and link_type_id = %s", (lt,))
        date = self.pend[period]
        L = [(f, t, F(w), p) for (ltid, f, q, t, pr, w, p, stg) in self.links(date, cs) if ltid == lt]
        sc, rc = d['sender_col'], d['receiver_col']
        excl = [self.acc[a] for a in d.get('exclude_accounts', [])]
        cls = d.get('statement_class', ['expense'])
        senders = sorted({f for f, t, w, p in L})
        accs = [a for a, c in self.acls.items() if c['cls'] in cls and a not in excl]
        direct = defaultdict(F)
        for k, a, x, u, v in self.s.q("select * from ul.claim_by_slot(%s, %s, %s, %s)", (scenario, period, sc, accs)):
            if k in senders:
                direct[k] += self.to_rep(v, u, period, exact=True)
        # chained rules: what earlier stages landed on this rule's senders is part of what it distributes
        for inp in d.get('inputs', []):
            for f, t, amt in self.allocate(scenario, period, inp, cs)['_exact']:
                if t in senders:
                    direct[t] += amt
        shares = defaultdict(dict)
        if weights == 'driver':
            # the driver is declared once, on the link type (a rule may still name another)
            drv = self.acc[d['driver_account']] if d.get('driver_account') else \
                self.s.one("select driver_account_id from ul.link_type where tenant_id = ul.t() and link_type_id = %s", (lt,))
            dv = defaultdict(F)
            pair = d.get('driver_by') == 'pair'      # driver claims carry sender and receiver (hours of a model on a cluster)
            for k, a, x, u, v in self.s.q("select * from ul.claim_by_slot(%s, %s, %s, %s, %s)", (scenario, period, rc, [drv], sc if pair else None)):
                if k is not None:
                    dv[(k, x) if pair else k] += F(int(v))
            for f, t, w, p in L:
                shares[f][t] = dv.get((t, f) if pair else t, F(0))
            for f in shares:
                tot = sum(shares[f].values())
                if tot == 0:
                    raise ValueError(f'driver is zero for sender {self.code[f]}')
                shares[f] = {t: v / tot for t, v in shares[f].items()}
        else:
            for f, t, w, p in L:
                shares[f][t] = w
        nodes = sorted(set(senders) | {t for f in shares for t in shares[f]})
        ix = {n: i for i, n in enumerate(nodes)}
        n = len(nodes)
        # exact solve in fractions (small systems) — total cost to distribute from each sender incl. what it receives
        A = [[F(0)] * n for _ in range(n)]
        b = [F(direct.get(x, 0)) for x in nodes]
        for i in range(n):
            A[i][i] = F(1)
        for f in shares:
            for t, w in shares[f].items():
                if t in shares:            # receiver is itself a sender: reciprocal
                    A[ix[t]][ix[f]] -= w
        x = solve_exact(A, b)
        out_lines = []
        total_out = defaultdict(F)
        for f in shares:
            for t, w in shares[f].items():
                amt = x[ix[f]] * w
                total_out[f] += amt
                out_lines.append((f, t, amt))
        # each sender's lines are split by largest remainder, so they add up to what the sender gives exactly
        rounded = {}
        for f in shares:
            idx = [i for i, l in enumerate(out_lines) if l[0] == f]
            for i, v in zip(idx, split_exact([out_lines[i][2] for i in idx], [self.code[out_lines[i][1]] for i in idx])):
                rounded[i] = v
        res = dict(rule=rule_code, _exact=out_lines, senders={self.code[f]: rnd(total_out[f]) for f in shares},
                   lines=[(self.code[f], self.code[t], rounded[i]) for i, (f, t, a) in enumerate(out_lines)],
                   cycles=any(t in shares for f in shares for t in shares[f]))
        # after allocation every sender is empty and the total landed outside the senders equals the direct total
        landed = sum(a for f, t, a in out_lines if t not in shares)
        res['direct_total'] = rnd(sum(F(direct.get(f, 0)) for f in shares))
        res['landed_total'] = rnd(landed)
        res['conserved'] = rnd(landed) == res['direct_total']
        res['lines_add_up'] = all(sum(v for (fc, t, v) in res['lines'] if fc == self.code[f]) == res['senders'][self.code[f]] for f in shares)
        return res


    # ------------------------------------------------------------------ scenarios built on the same graph (decisions 46-50)
    def definition(self, kind, code):
        r = self.s.q("""select body from ul.definition where tenant_id = ul.t() and application_id = %s and kind = %s and code = %s
                        and status = 'active' and tx_to is null order by version desc limit 1""", (self.app, kind, code))
        return r[0][0] if r else None

    def attr_values(self, code):
        """{member: value} of one attribute (any dimension), as it stands."""
        return dict(self.s.q("""select ma.member_id, ma.value #>> '{}' from ul.member_attr ma join ul.attr_definition ad
                                on ad.tenant_id = ma.tenant_id and ad.attr_id = ma.attr_id and ad.code = %s
                                where ma.tenant_id = ul.t() and ma.tx_to is null""", (code,)))

    def mapped_at(self, type_code, date):
        """{from member: to member} of one mapping link type at a date."""
        lt = [t for t, c, *_ in self.ltypes if c == type_code]
        return {f: t for x, f, q, t, p, w, props, stg in self.links(date) if x in lt}

    def pillar_two(self, scenario, period, settings='pillar_two'):
        """A simplified GloBE computation (decision 46) for the fiscal year to the read period, by jurisdiction and GloBE
        sub-group (entity -> jurisdiction mapping, entity -> tax group membership), in the reporting currency.
          GloBE income   an entity's P&L before covered taxes, less excluded income (accounts flagged pillar_two), each
                         month at its average rate, before any consolidation entry (constituent entities' own accounts)
          covered taxes  accounts flagged covered_tax (current and deferred as booked; no deferred tax recast)
          ETR            covered taxes / GloBE income of the jurisdiction; no top-up where the income is not positive
          SBIE           payroll rate x eligible payroll + tangible rate x average carrying amount of tangible assets
                         (opening and read month, at their closing rates) x months / 12
          top-up         max(0, minimum rate - ETR) x max(0, income - SBIE); nil under de minimis (this year's revenue and
                         income only, no three-year average); a jurisdiction with a QDMTT collects it there, else the
                         parent's IIR takes each entity's share (by positive GloBE income) x the parent's inclusion ratio
        Returns {(jurisdiction, tax group): row} and the entity allocation. Exact Fractions; cents rounded per line."""
        P = self.definition('consolidation_settings', settings)
        rate_min, r_pay, r_tan = F(P['minimum_rate']), F(P['sbie_payroll']), F(P['sbie_tangible'])
        dm_rev, dm_inc = F(P['de_minimis_revenue']), F(P['de_minimis_income'])
        p2 = self.attr_values('pillar_two')
        qd = {m for m, v in self.attr_values('qdmtt').items() if v == 'true'}
        d = self.pend[period]
        jur = self.mapped_at('entity_jurisdiction', d)
        tg_t = [t for t, c, *_ in self.ltypes if c == 'entity_tax_group']
        tg = {f: t for x, f, q, t, p, w, props, stg in self.links(d) if x in tg_t}
        pinfo = {p[0]: p for p in self.periods}
        fy = pinfo[period][2]
        months = [p for p in self.periods if p[2] == fy and p[4] <= pinfo[period][4]]
        open_p = self.pprev[months[0][0]]
        unit = self.entity_currency()
        per = defaultdict(lambda: defaultdict(F))
        for e, a, f, cp, u, pid, amt in self.local_tb(scenario, period):
            c, role = self.acls[a]['cls'], p2.get(a)
            x = per[e]
            if c in ('revenue', 'expense'):
                v = F(amt) * self.rate(u, pid, 'average')
                if role == 'covered_tax':
                    x['covered_tax'] += v
                elif role == 'excluded_income':
                    x['excluded'] += -v
                else:
                    x['income'] += -v
                if c == 'revenue':
                    x['revenue'] += -v
                if role == 'payroll':
                    x['payroll'] += v
            elif role == 'tangible_asset':
                x['tangible_close'] += F(amt) * self.rate(u, period, 'closing')
                if self.flow_code.get(f) == 'F_OPEN':
                    x['tangible_open'] += F(amt) * self.rate(u, open_p, 'closing')
        st = self.structure(d)
        out, alloc = {}, []
        keys = defaultdict(list)
        for e in per:
            if e in jur:
                keys[(jur[e], tg.get(e))].append(e)
        n = F(len(months), 12)
        for k, ents in sorted(keys.items(), key=lambda kv: (self.code[kv[0][0]], kv[0][1] or 0)):
            S = defaultdict(F)
            for e in ents:
                for f_, v in per[e].items():
                    S[f_] += v
            income = S['income']                           # excluded income is kept out of it above
            etr = S['covered_tax'] / income if income > 0 else None
            pct = max(F(0), rate_min - etr) if etr is not None else F(0)
            sbie = r_pay * S['payroll'] + r_tan * (S['tangible_open'] + S['tangible_close']) / 2 * n
            excess = max(F(0), income - sbie)
            de_min = S['revenue'] < dm_rev and income < dm_inc
            top = F(0) if de_min else pct * excess
            row = dict(jurisdiction=self.code[k[0]], tax_group=self.code.get(k[1]) if k[1] else None, entities=sorted(self.code[e] for e in ents),
                       income=income, covered_tax=S['covered_tax'], etr=etr, top_up_pct=pct, sbie=sbie, excess=excess, de_minimis=de_min,
                       top_up=top, qdmtt=k[0] in qd, top_up_cents=rnd(top))
            pos = {e: per[e]['income'] for e in ents if per[e]['income'] > 0}
            tot = sum(pos.values(), F(0))
            iir = F(0)
            for e in sorted(pos, key=lambda m: self.code[m]):
                share = top * pos[e] / tot if tot else F(0)
                incl = self.group_share(st, e)
                due = F(0) if k[0] in qd else share * incl
                iir += due
                alloc.append(dict(entity=self.code[e], jurisdiction=row['jurisdiction'], top_up=share, inclusion_ratio=incl, iir=due))
            row['iir'], row['iir_cents'] = iir, rnd(iir)
            row['qdmtt_cents'] = rnd(top) if k[0] in qd else 0
            out[(row['jurisdiction'], row['tax_group'])] = row
        return out, alloc

    def transfer_pricing(self, scenario, period, check='transfer_pricing'):
        """Service charges along intercompany links against the margin policy (decision 48). For each service link
        (a cost centre -> an entity it serves, with a share and a markup), the provider's cost on that cost centre in the
        period (the check's cost classes, less its excluded accounts) x share x (1 + markup) is the charge expected; the
        charge booked is the provider's claims on the charge role, on that cost centre, against the recipient's
        counterparty. A gap beyond the tolerance is a finding. Amounts in the provider's currency."""
        body = self.definition('check', check)
        d = self.pend[period]
        lt = [t for t, c, *_ in self.ltypes if c == body['link_type']]
        cc_ent = self.mapped_at('cc_entity', d)
        cp_of = {v: k for k, v in self.structure(d)['cp_entity'].items()}
        excl = {self.acc[a] for a in body.get('exclude_accounts', ()) if a in self.acc}
        roles = {a for a, v in self.acls.items() if v['role'] == body['charge_role']}
        cost, charge = defaultdict(F), defaultdict(F)
        for cc, a, ent, u, v in self.s.q("select * from ul.claim_by_slot(%s, %s, 'd1', null, 'entity_id')", (scenario, period)):
            if cc is None:
                continue
            if self.acls[a]['cls'] in body['cost_class'] and a not in excl and a not in roles:
                cost[cc] += F(v)
        for cc, a, cpm, u, v in self.s.q("select * from ul.claim_by_slot(%s, %s, 'd1', %s, 'counterparty_id')", (scenario, period, list(roles))):
            if cc is not None and cpm is not None:
                charge[(cc, cpm)] += -F(v)
        tol = F(body.get('tolerance_bp', 0), 10000)
        out = []
        for x, f, q, t, p, w, props, stg in self.links(d):
            if x not in lt or cc_ent.get(f) == t:
                continue
            exp = cost[f] * F(w) * (1 + F(str(props['markup'])))
            got = charge.get((f, cp_of.get(t)), F(0))
            gap = got - exp
            out.append(dict(cost_centre=self.code[f], provider=self.code[cc_ent[f]], recipient=self.code[t], share=F(w),
                            markup=F(str(props['markup'])), cost=cost[f], expected=rnd(exp), charged=rnd(got), gap=rnd(gap),
                            broken=abs(gap) > tol * abs(exp)))
        return out

    def pvm(self, A, B, slots=('d2',), revenue=('Revenue',), quantity='Units_Sold', group_path=None):
        """Price, volume, mix and FX between two reads A and B ((scenario, period) each), by item (the booked members of
        the given slots, e.g. product and channel; decision 49), in the reporting currency. Price, volume and mix are at
        B's average rates (constant currency); FX is A at A's rates less A at B's rates. With group_path (mapping link
        types from the first slot, e.g. product -> segment) volume and mix are measured within each group. Items sold in
        only one of the reads are new or lost; revenue booked with no quantity is shown, not explained. The components
        add up exactly to the change in revenue (Fractions), and once more after rounding with one rounding line."""
        rev = {self.acc[a] for a in revenue}
        qacc = self.acc[quantity]
        scale = dict(self.s.q("select unit_id, scale from ul.unit where tenant_id = ul.t()"))
        unit = self.entity_currency()
        slot_sql = ', '.join(list(slots))
        def read(sc, p):
            R, Q, Rx = defaultdict(F), defaultdict(F), defaultdict(F)
            rows = self.s.q(f"""select entity_id, account_id, unit_id, {slot_sql}, sum(amount) from ul.claim
                                where tenant_id = ul.t() and scenario_id = %s and period_id = %s and workspace_id is null
                                  and account_id = any(%s) group by 1, 2, 3, {', '.join(str(i + 4) for i in range(len(slots)))}""",
                            (sc, p, list(rev | {qacc})))
            return rows
        out = {}
        reads = {k: read(*v) for k, v in (('A', A), ('B', B))}
        pa, pb = A[1], B[1]
        def item_values(rows, rate_period):
            R, Q = defaultdict(F), defaultdict(F)
            for e, a, u, *rest in rows:
                key, v = tuple(rest[:-1]), F(rest[-1])
                if a == qacc:
                    Q[key] += v / 10 ** scale.get(u, 0)
                else:
                    R[key] += -v * self.rate(u, rate_period, 'average')
            return R, Q
        RA, QA = item_values(reads['A'], pa)
        RAb, _ = item_values(reads['A'], pb)
        RB, QB = item_values(reads['B'], pb)
        grp = (lambda k: k[0])
        if group_path:
            maps = [self.mapped_at(t, self.pend[pa]) for t in group_path]
            def grp(k):
                m = k[0]
                for mp in maps:
                    m = mp.get(m, m)
                return m
        res = defaultdict(F)
        items = set(RA) | set(RB) | set(QA) | set(QB)
        groups = defaultdict(list)
        for k in items:
            groups[grp(k) if group_path else None].append(k)
        for g, ks in groups.items():
            common = [k for k in ks if QA.get(k) and QB.get(k)]
            for k in ks:
                if k in common:
                    continue
                if QA.get(k) and not QB.get(k):
                    res['new'] += RAb.get(k, F(0))
                    res['lost'] += -RB.get(k, F(0))
                elif QB.get(k) and not QA.get(k):
                    res['lost'] += -RB.get(k, F(0))
                    res['new'] += RAb.get(k, F(0))
                else:
                    res['no_quantity'] += RAb.get(k, F(0)) - RB.get(k, F(0))
            if not common:
                continue
            qa, qb = sum(QA[k] for k in common), sum(QB[k] for k in common)
            rb = sum(RB.get(k, F(0)) for k in common)
            pbar = rb / qb
            pB = {k: RB.get(k, F(0)) / QB[k] for k in common}
            pA = {k: RAb.get(k, F(0)) / QA[k] for k in common}
            res['price'] += sum(QA[k] * (pA[k] - pB[k]) for k in common)
            res['mix'] += sum(QA[k] * pB[k] for k in common) - qa * pbar
            res['volume'] += (qa - qb) * pbar
        res['fx'] = sum(RA.values(), F(0)) - sum(RAb.values(), F(0))
        change = sum(RA.values(), F(0)) - sum(RB.values(), F(0))
        parts = {k: res[k] for k in ('price', 'volume', 'mix', 'new', 'lost', 'no_quantity', 'fx')}
        cents = {k: rnd(v) for k, v in parts.items()}
        cents['rounding'] = rnd(change) - sum(cents.values())
        return dict(exact=parts, change=change, cents=cents, change_cents=rnd(change), exact_ok=sum(parts.values(), F(0)) == change)

    def emissions(self, scenario, periods, factors='emission_factors', approach='operational_control'):
        """Emissions by entity and scope (decision 50) from activity statistics and spend, on the same graph: an activity
        account is mapped to its scope (activity_scope); a factor applies everywhere ('*') or by the region of the claim's
        cost centre location (cc_location -> location_region); spend-based scope 3 is the spend at the average rate x its
        factor. An entity counts in full under operational control when the group consolidates it in full (a joint
        operation at its share; an associate not at all), and at the group's share under the equity-share approach.
        Returns {(entity, scope): kg as Fraction}."""
        body = self.definition('rule', factors)
        d = self.pend[periods[-1]]
        scope = self.mapped_at('activity_scope', d)
        cc_loc, loc_reg = self.mapped_at('cc_location', d), self.mapped_at('location_region', d)
        scale = dict(self.s.q("select unit_id, scale from ul.unit where tenant_id = ul.t()"))
        st = self.structure(d)
        fac = {self.acc[a]: {k: F(v) for k, v in by.items()} for a, by in body.get('factors', {}).items() if a in self.acc}
        spend = {self.acc[a]: F(v) for a, v in body.get('spend', {}).items() if a in self.acc}
        out = defaultdict(F)
        for p in periods:
            for cc, a, ent, u, v in self.s.q("select * from ul.claim_by_slot(%s, %s, 'd1', %s, 'entity_id')",
                                              (scenario, p, list(set(fac) | set(spend)))):
                if a in fac:
                    reg = self.code.get(loc_reg.get(cc_loc.get(cc)), '*') if cc is not None else '*'
                    f_ = fac[a].get(reg, fac[a].get('*'))
                    if f_ is None:
                        continue
                    kg = F(v) / 10 ** scale.get(u, 0) * f_
                else:
                    kg = F(v) * self.rate(u, p, 'average') / 10 ** self.unit_scale[self.rep_unit] * spend[a]
                out[(ent, scope.get(a))] += kg
        w = {}
        for e in {k[0] for k in out}:
            if approach == 'equity_share':
                w[e] = self.group_share(st, e)
            else:
                m, x, wgt = e, F(1), None
                while m in st['owner']:
                    meth = st['method'][m]
                    if meth in ('equity', 'none'):
                        wgt = F(0); break
                    if meth == 'proportional':
                        x *= st['share'][m]
                    m = st['owner'][m]
                w[e] = x if wgt is None else wgt
        return {(self.code[e], self.code.get(s_) if s_ else None): v * w[e] for (e, s_), v in out.items() if v * w[e]}

def solve_exact(A, b):
    n = len(b)
    M = [row[:] + [b[i]] for i, row in enumerate(A)]
    for c in range(n):
        p = next(r for r in range(c, n) if M[r][c] != 0)
        M[c], M[p] = M[p], M[c]
        pv = M[c][c]
        M[c] = [v / pv for v in M[c]]
        for r in range(n):
            if r != c and M[r][c] != 0:
                k = M[r][c]
                M[r] = [a - k * bb for a, bb in zip(M[r], M[c])]
    return [M[i][n] for i in range(n)]
