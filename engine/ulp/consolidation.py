"""The platform's one consolidation operator.

    consolidated(node, account, read period) = CLOSURE x OP x TB

OP is compiled from what the store holds and nothing else: ownership links (investor, share, method, dates),
the entity hierarchy, account roles and rate classes, counterparty-to-entity links, rates, and frozen
consolidation records. Nothing here names a company, an entity or an account number. Every account the
operator reads or writes is found by its role (Group.out), so the same code runs the platform engine
(ulp.engine.Engine.consolidate), the benchmark rounds and the regression tests.

What the operator does, per trial-balance cell (entity, account, partner, claim month) and read month P:
  * translation by rate class: P&L at the month's average rate, balance sheet at P's closing rate, equity and
    investments at the historical rate of the month they happened; CTA is the plug of each cell
  * intercompany trade, balances and dividends eliminated at the lowest common parent, P&L by the month the
    flow happened, with difference lines (IC_Diff_PL, IC_Diff_BS, IC_Diff_Dividend)
  * equity elimination and NCI by ownership level: stock share at P for the balance sheet, flow share at the
    claim's month for profit; the gap goes to Ownership_Change_Equity, NCI's part of CTA is reclassified
  * frozen records: acquisition and step acquisition (equity eliminated, goodwill, fair-value uplift and its
    depreciation, deferred tax and its unwind, NCI at acquisition, consideration, fair value of the interest
    held before), impairment (goodwill against P&L, NCI's share under full goodwill), loss of control (fair
    value of the interest kept)
  * associates (equity method, calculated on read), step acquisition from an associate (rows frozen at the
    month before control, carrying amount derecognised, OCI recycled)
  * unrealised profit on stock bought from a group company: the seller's latest margin (a statistic it claims
    per buyer) held back on the buyer's stock at the lowest common parent while both are subsidiaries, each
    change charged in its month; the seller's NCI bears its share where the profit is held back
  * ownership change without loss of control: the investor's sale or purchase entries go to equity
  * loss of control: net assets, NCI and the investor's share of CTA leave through P&L lines; the interest kept
    is re-measured at fair value and equity-accounted from then on
Every row set is balanced per node for any set of rates, which is what lets the platform split each
amount by flow (the flow's own rate) and put the rest on F_FX: the totals are the operator's, exactly.
"""
from collections import defaultdict
from fractions import Fraction as F
import numpy as np

SC = 36 * 10**14          # coefficients are Fraction x SC, exact integers for the SQL product
SELF = -999               # "the cell's own account" in a template row
ELIM = 'elim'             # evaluate(): the key of every row that is not the cell entity's own
T_AVG, T_CLOSE = -1, -2   # template accounts: plain P&L and plain balance-sheet accounts share their rows

# record lines: rate class and output account by the role of the line's account
REC_CLASS = {'goodwill': 'rec_close', 'fv_uplift': 'rec_close', 'dtl': 'rec_close', 'nci_equity': 'rec_close',
             'goodwill_impairment': 'rec_avg'}
REC_OUT = {'investment': 'acq_investment_diff'}
DEP = {'fv_uplift': ('uplift_depreciation', 'uplift_acc_dep'), 'dtl': ('deferred_tax_credit', 'dtl_unwind')}
# the investor's own entries for selling or buying shares in a subsidiary it keeps control of: equity, not P&L
SALE_ROLES = {'disposal_proceeds', 'cost_of_investment_sold', 'investment_sold', 'investment_bought_nci', 'disposal_gain'}
# accounts of a subsidiary that its investor's investment is eliminated against (when historical-rate equity)
ELIM_ROLES = {'none', None, 'share_capital', 'retained_earnings', 'ic_dividend_paid', 'preacq_earnings'}
OUT_ROLES = ['cta', 'ic_diff_pl', 'ic_diff_bs', 'ic_diff_dividend', 'nci_equity', 'nci_income', 'cta_nci_reclass',
             'consol_equity_adj', 'ownership_change_equity', 'preacq_earnings', 'acq_investment_diff', 'investment',
             'equity_pickup', 'assoc_oci', 'assoc_oci_recycled', 'prevheld_carrying', 'disposed_ops_transfer',
             'disposal_net_assets', 'cta_recycled', 'retained_fv_gain', 'nci_derecognised', 'uplift_depreciation',
             'uplift_acc_dep', 'deferred_tax_credit', 'dtl_unwind', 'urp', 'merger_reserve']


INLINE = ('full', 'proportional')   # consolidated line by line: a subsidiary, or a joint operation at its share


def record_class(role):
    return REC_CLASS.get(role, 'rec_hist')


class Group:
    """Everything the operator reads, as the store says it at the read (adapters build it: Engine.group_spec for
    the platform, tests for benchmark models).

    months      0 (opening) .. T
    own         {(entity, month): (investor, share Fraction, method)}; method full | assoc | proportional.
                An entity with no row in a month is not held then; an entity with no rows at all is a top parent.
    parent      {node: parent node} - the entity hierarchy (entities are nodes)
    acct        {account: {'cls': avg|close|hist|memo|rec_close|rec_hist|rec_avg, 'role': str, 'elim': bool, 'out': account}}
    out         {role: account} output accounts
    rc, ra, rh0 rates to the reporting currency: closing (entity, month), average (entity, month), opening historical (entity)
    acq         {entity: month of its acquisition record (acquisition or step acquisition)}
    gw_method   {entity: 'full' | 'proportionate'} NCI measurement at acquisition (full goodwill or not)
    life        {entity: months} useful life of a fair-value uplift
    y0          the first month of the read's fiscal year. Months 1 .. y0-1 are earlier fiscal years: the operator reads
                them like any month (records, ownership, rates of the month they happened), and closes their P&L at
                the year end into retained earnings (close_pl for template P&L rows, close_to for named accounts)
    ystart      {month: first month of its fiscal year}; pre-acquisition earnings of an earlier year than the
                acquisition are retained earnings, not PreAcq_Earnings (the record drafts them the same way)
    merged      {entity: (survivor, month)}: a legal merger (decision 40). From the month on, intercompany balances
                between the two are extinguished: a difference between them goes to the merger reserve, not to IC_Diff_BS.
                (The adapter makes the merged entity a branch of its survivor: owned 100% by it, under it in the
                hierarchy, its amounts in the survivor's currency.)
    """

    def __init__(self, T, own, parent, acct, out, rc, ra, rh0, acq=None, gw_method=None, life=None, default_life=36,
                 disposal_cost_role=None, held=None, y0=1, close_pl=None, close_to=None, ystart=None, margin=None,
                 merged=None):
        self.T, self.own, self.parent, self.out = T, own, parent, out
        self.merged = dict(merged or {})
        # the seller's margin on sales to a group company: {(seller, buyer): [(month, share of price)]}, by month
        self._margin = {k: sorted(v) for k, v in (margin or {}).items()}
        self.y0, self.close_pl, self.close_to, self.ystart = y0, close_pl, dict(close_to or {}), dict(ystart or {})
        self.acct = dict(acct)
        self.acct.setdefault(T_AVG, {'cls': 'avg', 'role': 'none'})
        self.acct.setdefault(T_CLOSE, {'cls': 'close', 'role': 'none'})
        self._rc, self._ra, self._rh0 = rc, ra, rh0
        self.acq = dict(acq or {})
        self.gw_method = dict(gw_method or {})
        self.life, self.default_life = dict(life or {}), default_life
        # the line that takes the cost of an investment derecognised at a loss of control
        self.disposal_cost_role = disposal_cost_role or ('cost_of_investment_sold' if 'cost_of_investment_sold' in out else 'disposal_gain')
        self.held = {x for (x, m) in own} | set(held or ())
        self.owner = {}
        for (x, m) in sorted(own, key=lambda k: k[1]):
            self.owner[x] = own[(x, m)][0]
        self._anc, self._lcp, self._sh = {}, {}, {}
        # events are not configured: they are where the dated links change
        self.loc, self.retained = {}, {}
        for x in self.held:
            prev = None
            for m in range(0, T + 1):
                cur = self.method(x, m)
                if prev == 'full' and cur != 'full' and x not in self.loc:
                    self.loc[x] = m
                    r = own.get((x, m))
                    self.retained[x] = r[1] if r and r[2] == 'assoc' else F(0)
                prev = cur
        self.step = {x for x, d in self.acq.items() if self.method(x, d - 1) == 'assoc'}

    def margin(self, s, b, m):
        """The margin the seller s makes on what it sells to b, as at month m: the latest month at or before m."""
        mu = None
        for k, v in self._margin.get((s, b), ()):
            if k > m:
                break
            mu = v
        return mu

    # ---- rates ----
    def rc(self, e, m):
        return self._rc(e, m)

    def ra(self, e, m):
        return self._ra(e, m)

    def rmove(self, e, P, m):
        return self._rc(e, P)        # in the read, a balance is at the closing rate whatever month it moved in

    def rh0(self, e):
        return self._rh0(e)

    def racq(self, e):
        return self.rc(e, self.acq[e] - 1)

    # ---- fiscal years ----
    def same_year(self, a, b):
        return self.ystart.get(a, 1) == self.ystart.get(b, 1)

    def closed(self, o, m, own_cls=None):
        """The output account of a row dated month m: a P&L row of an earlier fiscal year, or of month 0 (the
        balance carried in before the window), is closed at that year's end into retained earnings."""
        if not (m == 0 or m < self.y0):
            return o
        if o == SELF:
            return self.close_pl if own_cls == 'avg' and self.close_pl is not None else o
        return self.close_to.get(o, o)

    # ---- ownership ----
    def method(self, x, m):
        if x not in self.held:
            return 'full'
        r = self.own.get((x, m))
        return r[2] if r else 'none'

    def is_merged(self, a, b, m):
        """a and b are one legal entity at month m: one was merged into the other on or before it."""
        for x, y in ((a, b), (b, a)):
            r = self.merged.get(x)
            if r and r[0] == y and m >= r[1]:
                return True
        return False

    def is_top(self, x):
        return x not in self.held

    def dshare(self, x, m):
        """The consolidation share: the share held under control. After a loss of control, the last controlling
        share (it derecognises the NCI); before an acquisition, the first controlling share; an associate never
        controlled, its own share."""
        k = (x, m)
        if k in self._sh:
            return self._sh[k]
        r = self.own.get(k)
        if x not in self.held:
            v = F(1)
        elif r and r[2] == 'full':
            v = r[1]
        else:
            before = [self.own[(x, j)] for j in range(m, -1, -1) if (x, j) in self.own and self.own[(x, j)][2] == 'full']
            if before:
                v = before[0][1]
            elif r:
                v = r[1]
            else:
                after = [self.own[(x, j)] for j in range(m, self.T + 2) if (x, j) in self.own and self.own[(x, j)][2] == 'full']
                v = after[0][1] if after else F(0)
        self._sh[k] = v
        return v

    def nci(self, x, m):
        return 1 - self.dshare(x, m)

    def assoc_share(self, x, m):
        r = self.own.get((x, m))
        return r[1] if r else F(0)

    def levels(self, e, P, cp):
        """NCI levels of a subsidiary: [(stock share at read month P, flow share at month cp, node)]."""
        out, mP, mF, x, n = [], F(1), F(1), e, 0
        while x in self.owner and n < 64:
            o = self.owner[x]
            dP, dF = self.dshare(x, P), self.dshare(x, cp)
            if dP != 1 or dF != 1:
                out.append((mP * (1 - dP), mF * (1 - dF), self.lcp(o, x)))
            mP *= dP
            mF *= dF
            x, n = o, n + 1
        return out

    # ---- hierarchy ----
    def ancestors(self, node):
        a = self._anc.get(node)
        if a is None:
            a, x, seen = [node], node, {node}
            while x in self.parent and self.parent[x] not in seen:
                x = self.parent[x]
                seen.add(x)
                a.append(x)
            self._anc[node] = a
        return a

    def lcp(self, a, b):
        k = (a, b)
        if k not in self._lcp:
            A = set(self.ancestors(a))
            self._lcp[k] = next((x for x in self.ancestors(b) if x in A), self.ancestors(a)[-1])
        return self._lcp[k]

    def closure(self, nodes):
        return [(n, a) for n in nodes for a in self.ancestors(n)]


class FlowRates:
    """Rates as the operator reads them, except the cell entity's closing rate at the read month, which is the
    rate of the cell's own flow. Rows built with it are the flow's part; the rest is F_FX."""

    def __init__(self, G, e, P, rate, month_rate=None):
        self.G, self.e, self.P, self.rate, self.month_rate = G, e, P, rate, month_rate

    def rc(self, x, m):
        return self.rate if (x == self.e and m == self.P) else self.G.rc(x, m)

    def rmove(self, x, P, m):
        """A balance built up month by month (uplift depreciation): each month's part moves at that month's
        movement rate, so the flow carries it at the rate its P&L side used and only the rest is F_FX."""
        if x == self.e and P == self.P and self.month_rate is not None:
            return self.month_rate(m)
        return self.rc(x, P)

    def ra(self, x, m):
        return self.G.ra(x, m)

    def rh0(self, x):
        return self.G.rh0(x)

    def racq(self, x):
        return self.G.racq(x)


def leaf_rate(G, R, e, cls, role, cp, P):
    """(output account override, rate) for a cell shown on its own entity at read month P, else None."""
    if cls not in ('avg', 'close', 'hist'):
        return None
    L = G.loc.get(e)
    if L is not None and P >= L:                 # control lost: its profit up to the loss stays in group P&L
        if cls == 'avg' and cp < L:
            return (None, R.ra(e, cp))
        return None
    m = G.method(e, P)
    if m not in ('full', 'proportional'):
        return None
    k = G.dshare(e, P) if m == 'proportional' else 1
    d = G.acq.get(e)
    if d is not None:
        pre = G.out['preacq_earnings'] if G.same_year(cp, d) else None   # else: closed into retained earnings
        if cls == 'avg':
            return (pre, k * R.racq(e)) if cp < d else (None, k * R.ra(e, cp))
        if cls == 'hist':
            if cp < d:
                if role == 'ic_dividend_paid':
                    return (pre if pre is not None else G.close_pl, k * R.racq(e))
                return (None, k * R.racq(e))
            return (None, k * R.ra(e, cp))
        return (None, k * R.rc(e, P))
    if cls == 'avg':
        return (None, k * R.ra(e, cp))
    if cls == 'close':
        return (None, k * R.rc(e, P))
    return (None, k * (R.rh0(e) if cp == 0 else R.ra(e, cp)))


def _nci(gadd, O, kind, lv, r, m=None):
    """NCI rows for one translated amount r. kind: stock (balance sheet), flow (P&L), equity (an equity movement).
    m: the month the flow happened, when it is not the cell's own (the year-end close of NCI income)."""
    for sP, sF, gj in lv:
        if kind == 'stock':
            gadd(gj, O['nci_equity'], -sP * r)
        elif kind == 'flow':
            gadd(gj, O['nci_income'], -sF * r, m)
            gadd(gj, O['ownership_change_equity'], -(sP - sF) * r)
        else:
            gadd(gj, O['ownership_change_equity'], -(sP - sF) * r)
        gadd(gj, O['cta_nci_reclass'], sP * r)


def _urp(G, R, b, s, cp, P, add, gadder, selfa):
    """Unrealised profit on stock that buyer b holds from seller s (one inventory movement of month cp).
    The stock carries the seller's margin; at read month P the group holds back margin(P) of it. Each month k
    from cp the profit held back moves by the change in margin (all of it in month cp), in b's currency at that
    month's rate, closed into retained earnings if k is an earlier year; the stock is cut at the closing rate,
    CTA takes the difference. The seller's NCI bears its share (upstream). Counted only while both are
    subsidiaries: stock bought before they were in the group was a sale to an outsider."""
    full = lambda m: G.method(b, m) == 'full' and G.method(s, m) == 'full'
    if not (full(cp) and full(P)):
        return
    g, O = G.lcp(b, s), G.out
    # the seller's NCI bears its share where the profit is held back: a level of its chain that sits below g (a
    # sub-group that holds the seller but not the buyer) sees no elimination, so its share is counted at g
    lift = lambda lv: [(sP, sF, g if gj != g and g in G.ancestors(gj) else gj) for sP, sF, gj in lv]
    mu, steps = F(0), []
    for k in range(cp, P + 1):
        m_k = G.margin(s, b, k) or F(0)
        if m_k != mu:
            steps.append((k, m_k - mu))
            mu = m_k
    if not steps:
        return
    mvt = 'F_MVT' if cp < G.y0 else None
    for part, tag in (([x for x in steps if x[0] < G.y0 or x[0] == cp], None),
                      ([x for x in steps if x[0] >= G.y0 and x[0] != cp], mvt)):
        if not part:
            continue
        s_pl = s_inv = F(0)
        gadd = gadder('urp', tag)
        for k, c in part:
            r = c * (R.ra(b, k) if k else R.rc(b, 0))
            s_pl += r
            s_inv += c * R.rmove(b, P, k)
            add(g, O['urp'], r, 'urp', tag, k)
            _nci(gadd, O, 'flow', lift(G.levels(s, P, k)), r, k)
        add(g, selfa, -s_inv, 'urp', tag)
        add(g, O['cta'], -(s_pl - s_inv), 'urp', tag)
        _nci(gadd, O, 'stock', lift(G.levels(s, P, P)), -s_inv)


def rows_for(G, e, a, q, cp, P, out, R=None):
    """Append (node, output account, Fraction coefficient, kind, flow tag) for one TB cell. q is the partner
    entity or None. flow tag None means the cell's own flow."""
    R = R or G
    A = G.acct[a]
    cls, role, O = A['cls'], A.get('role'), G.out
    selfa = SELF if a in (T_AVG, T_CLOSE) else a
    if cls == 'avg' and cp == 0:
        return
    if cls == 'memo' and role != 'fv_retained_interest':
        return
    Gd = defaultdict(F)

    # every row is dated: the cell's month unless said otherwise. A P&L row of an earlier fiscal year is closed.
    def add(node, o, c, kind='leaf', fl=None, m=None):
        if c:
            out.append((node, G.closed(o, cp if m is None else m, cls), c, kind, fl))

    def gadder(kind, fl=None):
        def gadd(node, o, c, m=None):
            Gd[(node, G.closed(o, cp if m is None else m, cls), kind, fl)] += c
        return gadd

    def flush():
        plug = defaultdict(F)
        for (g, o, kind, fl), c in Gd.items():
            if c:
                out.append((g, o, c, kind, fl))
                plug[(g, kind, fl)] += c
        for (g, kind, fl), c in plug.items():
            if c:
                out.append((g, O['consol_equity_adj'], -c, kind, fl))

    # ---------- frozen record lines (acquisition, step acquisition, impairment) ----------
    if cls.startswith('rec_'):
        d = G.acq.get(e)
        if d is None or P < cp or cp < d:
            return
        g = G.lcp(G.owner[e], e)
        racq = R.racq(e)
        r = R.rc(e, P) if cls == 'rec_close' else (R.ra(e, cp) if cls == 'rec_avg' else racq)
        fl = 'F_ACQ' if cp == d else None
        add(g, A['out'], r, 'record', fl)
        add(g, O['cta'], -r, 'record', fl)
        if role == 'nci_equity':                     # NCI at acquisition follows later ownership changes
            x = G.nci(e, P) / G.nci(e, d) - 1 if G.nci(e, d) else 0
            x0 = (G.nci(e, G.y0 - 1) / G.nci(e, d) - 1 if G.nci(e, d) else 0) if d < G.y0 else 0
            for xx, tag in ((x0, None), (x - x0, 'F_MVT' if d < G.y0 else None)):
                if xx:
                    add(g, O['nci_equity'], xx * R.rc(e, P), 'ownership_change', tag)
                    add(g, O['cta_nci_reclass'], -xx * (R.rc(e, P) - racq), 'ownership_change', tag)
                    add(g, O['ownership_change_equity'], -xx * racq, 'ownership_change', tag)
        if role in DEP and cp == d:                  # depreciation of the uplift / unwinding of the deferred tax
            life = G.life.get(e, G.default_life)
            ms = [m for m in range(d, P + 1) if m - d < life]
            pl, bs = O[DEP[role][0]], O[DEP[role][1]]
            # months of earlier fiscal years are this year's opening (closed P&L); the rest moves this year
            mvt = 'F_MVT' if d < G.y0 else None
            for part, tag in (([m for m in ms if m < G.y0], None), ([m for m in ms if m >= G.y0], mvt)):
                if not part:
                    continue
                s_avg = sum((R.ra(e, m) for m in part), F(0)) / life
                s_close = sum((R.rmove(e, P, m) for m in part), F(0)) / life   # = n/life x rc(e,P) in the read
                add(g, pl, s_avg, 'record', tag, part[0])
                add(g, bs, -s_close, 'record', tag)
                add(g, O['cta'], -(s_avg - s_close), 'record', tag)
                for m in part:
                    _nci(gadder('nci', tag), O, 'flow', G.levels(e, P, m), R.ra(e, m) / life, m)
                _nci(gadder('nci', tag), O, 'stock', G.levels(e, P, P), -s_close)
        if cp > d and role in ('goodwill', 'goodwill_impairment') and G.gw_method.get(e) == 'full':
            _nci(gadder('nci'), O, 'stock' if role == 'goodwill' else 'flow', G.levels(e, P, cp), r)
        flush()
        return

    L = G.loc.get(e)
    disposed = L is not None and P >= L
    lr = leaf_rate(G, R, e, cls, role, cp, P)

    # ---------- own leaf ----------
    if lr is not None:
        o, r = lr
        add(e, o if o is not None else selfa, r)
        add(e, O['disposed_ops_transfer'] if disposed else O['cta'], -r)
        if q is not None and q != e:
            # with a joint operation consolidated line by line (proportional, decision 41) only the group's share of
            # the trade and balances is eliminated: the joint operation's side is already its share; the other side's
            # amount is cut to the joint operation's share
            kq = lambda m: G.dshare(q, m) if G.method(q, m) == 'proportional' else 1
            if role in ('ic_revenue', 'ic_cost'):            # by the month it happened
                if G.method(e, cp) in INLINE and G.method(q, cp) in INLINE:
                    g, rq = G.lcp(e, q), kq(cp) * r
                    add(g, selfa, -rq, 'ic_pl')
                    add(g, O['ic_diff_pl'], rq, 'ic_pl')
            elif role in ('ic_receivable', 'ic_payable'):
                if G.method(e, P) in INLINE and G.method(q, P) in INLINE:
                    g, rq = G.lcp(e, q), kq(P) * r
                    add(g, selfa, -rq, 'ic_bs')
                    add(g, O['merger_reserve'] if 'merger_reserve' in O and G.is_merged(e, q, P) else O['ic_diff_bs'], rq, 'ic_bs')
            elif role == 'ic_dividend_income':               # from a group entity, by its month
                g, mq = G.lcp(e, q), G.method(q, cp)
                if mq in INLINE:
                    add(g, selfa, -r, 'ic_div')
                    add(g, O['ic_diff_dividend'], r, 'ic_div')
                elif mq == 'assoc':
                    frozen = q in G.step and P >= G.acq[q]
                    add(g, selfa, -r, 'associate')
                    add(g, O['assoc_oci_recycled' if frozen else 'assoc_oci'], r, 'associate', None,
                        G.acq[q] if frozen else None)    # recycled with the rest in the month of the step acquisition
            elif role == 'ic_inventory' and 'urp' in O:
                _urp(G, R, e, q, cp, P, add, gadder, selfa)
            elif role in SALE_ROLES and G.method(q, cp) == 'full' and q in G.held:
                g = G.lcp(e, q)                              # ownership change without loss of control: equity
                add(g, selfa, -r, 'ownership_change')
                add(g, O['ownership_change_equity'], r, 'ownership_change')

    # ---------- subsidiaries: equity elimination and NCI by level; joint operations: equity elimination only ----------
    if lr is not None and e in G.owner and G.method(e, P) in INLINE:
        prop = G.method(e, P) == 'proportional'
        o = lr[0] if lr[0] is not None else (a if selfa != SELF else None)
        g_e = G.lcp(G.owner[e], e)
        r = lr[1]
        acquired = e in G.acq
        d = G.acq.get(e, 0)
        if cls == 'hist' and o is not None and G.acct.get(o, {}).get('elim') and (not acquired or cp >= d):
            gadd = gadder('investment')
            gadd(g_e, o, -r)
            if G.acct[o].get('role') == 'ic_dividend_paid':     # the owner's share, matched against its income (a joint
                gadd(g_e, O['ic_diff_dividend'], (1 if prop else G.dshare(e, cp)) * r)   # operation's is already its share)
        if not prop and (not acquired or cp >= d):
            icdiv = role == 'ic_dividend_income' and q is not None and G.method(q, cp) == 'full'
            kind = 'stock' if cls == 'close' else ('flow' if cls == 'avg' and not icdiv else 'equity')
            _nci(gadder('nci'), O, kind, G.levels(e, P, cp), r)

    # ---------- investments held by a group entity ----------
    if role == 'investment' and q is not None and q != e and lr is not None:
        g, r = G.lcp(e, q), lr[1]
        Lq = G.loc.get(q)
        if q in G.acq and cp == G.acq[q]:                    # against the record's consideration line
            gadd = gadder('investment', 'F_ACQ')
            gadd(g, a, -r)
            gadd(g, O['acq_investment_diff'], r)
        elif Lq is not None and cp == Lq and P >= Lq:        # cost derecognised at the loss of control
            add(g, a, -r, 'disposal')
            add(g, O[G.disposal_cost_role], r, 'disposal')
        else:                                                # formed subsidiaries, associates' cost
            gadder('investment')(g, a, -r)

    # ---------- associates: equity method on read; a step acquisition freezes them at the month before ----------
    if cls in ('close', 'avg', 'hist') and e in G.owner and L is None and \
            ((e in G.step and cp < G.acq[e]) or (e not in G.acq and G.method(e, P) == 'assoc')):
        frozen = e in G.step and P >= G.acq[e]
        Pr = G.acq[e] - 1 if frozen else P
        x = G.assoc_share(e, Pr)
        g = G.lcp(G.owner[e], e)
        inv_o, oci_o = (O['prevheld_carrying'], O['assoc_oci_recycled']) if frozen else (O['investment'], O['assoc_oci'])
        mo = G.acq[e] if frozen else None        # derecognised and recycled in the month of the step acquisition
        if cls == 'close':
            add(g, inv_o, x * R.rc(e, Pr), 'associate', None, mo)
            add(g, oci_o, -x * R.rc(e, Pr), 'associate', None, mo)
        elif cls == 'avg':
            add(g, O['equity_pickup'], x * R.ra(e, cp), 'associate')
            add(g, oci_o, -x * R.ra(e, cp), 'associate', None, mo)
        elif role in ('share_capital', 'retained_earnings'):
            rr = R.rh0(e) if cp == 0 else R.ra(e, cp)
            add(g, oci_o, -x * rr, 'associate', None, mo)
            add(g, O['consol_equity_adj'], x * rr, 'associate')
        # a dividend declared by an associate: no rows, the investor's income carries it

    # ---------- loss of control ----------
    if role == 'fv_retained_interest' and disposed and cp == L:
        g = G.lcp(G.owner[e], e)
        add(g, O['investment'], R.rc(e, P), 'disposal')
        add(g, O['retained_fv_gain'], -R.rc(e, L - 1), 'disposal', None, L)
        add(g, O['assoc_oci'], -(R.rc(e, P) - R.rc(e, L - 1)), 'disposal')
    if disposed and cls in ('avg', 'close', 'hist'):
        g = G.lcp(G.owner[e], e)
        p = G.dshare(e, L - 1)
        n = 1 - p
        if cp < L:
            gadd0 = gadder('disposal', 'F_DISP')
            gadd = lambda node, o, c: gadd0(node, o, c, L)      # recognised in the month control is lost
            if cls == 'avg':
                r = R.ra(e, cp)
                gadd(g, O['disposed_ops_transfer'], r)
                gadd0(g, O['nci_income'], -n * r)               # the NCI's share of that month's profit
            elif cls == 'close':
                r = R.rc(e, L - 1)
                gadd(g, O['disposal_net_assets'], r)
                gadd(g, O['nci_derecognised'], -n * r)
            else:
                r = R.rh0(e) if cp == 0 else R.ra(e, cp)
            gadd(g, O['cta_recycled'], -p * r)
        else:                                        # the interest kept, equity-accounted from the loss of control
            Aret = G.retained.get(e, F(0))
            if cls == 'close':
                tn = R.rc(e, P)
                add(g, O['investment'], Aret * tn, 'associate')
                add(g, O['assoc_oci'], -Aret * tn, 'associate')
            elif cls == 'avg':
                tn = R.ra(e, cp)
                add(g, O['equity_pickup'], Aret * tn, 'associate')
                add(g, O['assoc_oci'], -Aret * tn, 'associate')
    flush()


def template_of(G, a):
    A = G.acct[a]
    if A.get('role') in (None, 'none') and not A.get('elim'):
        if A['cls'] == 'avg':
            return T_AVG
        if A['cls'] == 'close':
            return T_CLOSE
    return a


def compile_op(G, keys, rps, months=None):
    """keys: (entity, account, partner) with partner -1 for none. Returns an int64 array
    (entity, account, partner, cp, rp, node, out, coef) with coef = Fraction x SC, exact."""
    templ, rows = {}, []
    months = months if months is not None else range(0, G.T + 1)
    for (e, a, q) in keys:
        A = G.acct[a]
        if A['cls'] == 'memo' and A.get('role') != 'fv_retained_interest':
            continue
        ta = template_of(G, a)
        qe = None if q is None or q < 0 else q
        for cp in months:
            for P in rps:
                if cp > P:
                    continue
                k = (e, ta, qe, cp, P)
                tr = templ.get(k)
                if tr is None:
                    tmp = []
                    rows_for(G, e, ta, qe, cp, P, tmp)
                    acc = defaultdict(F)
                    for node, o, c, kind, fl in tmp:
                        acc[(node, o)] += c
                    tr = []
                    for (node, o), c in acc.items():
                        if c:
                            x = c * SC
                            assert x.denominator == 1, (e, a, q, cp, P, node, o, c)
                            tr.append((node, o, int(x)))
                    templ[k] = tr
                for (node, o, c) in tr:
                    rows.append((e, a, q, cp, P, node, a if o == SELF else o, c))
    return np.array(rows, dtype=np.int64).reshape(-1, 8)


# ---- applying the operator: compiled per operator key in Python, applied to every cell set-based (decision 85) ----
# The operator is linear in the trial balance: each cell (entity, account, partner, month, flow, key) contributes
# amount x coefficient to a fixed list of rows that depends only on its operator key (entity, account template,
# partner, month, the flow it moves at). There are a few thousand keys and up to a million cells. The rows of
# each key are compiled exactly (Fractions, compile_key: the same code evaluate always ran per key), scaled to one
# common denominator, and applied to all cells in one DuckDB join and group-by with exact 128-bit integers. The
# per-cell Python loop is gone; the result is the same Fractions, exactly (t08 compares every node and account).
NONE = -(2 ** 62)              # None (no partner, no counterparty) in a DuckDB column
_CB = -(2 ** 61)               # values that are not ints (record accounts ('rec', a), 'elim', kinds) get ids from here


class _Codes:
    def __init__(self):
        self.to, self.back = {}, {}

    def enc(self, v):
        if v is None:
            return NONE
        if type(v) is int and abs(v) < 2 ** 60:
            return v
        i = self.to.get(v)
        if i is None:
            i = self.to[v] = _CB - len(self.to)
            self.back[i] = v
        return i

    def dec(self, i):
        i = int(i)
        if i == NONE:
            return None
        return self.back.get(i, i)


class CellTable:
    """The trial-balance cells of one read: the claims' cells in a DuckDB table (built by Engine.group from the TB
    totals, never in Python), plus `extra`, a dict of the cells Python builds (consolidation-record lines and the
    entities whose amounts are restated: a change of functional currency, hyperinflation). It reads like the dict
    of cells group() always returned; the first dict access copies the table into Python (only the variance
    explanation and some tests need that). evaluate() reads the table directly."""

    def __init__(self, con, codes, extra=None):
        self.con, self.codes, self.extra = con, codes, extra if extra is not None else defaultdict(F)
        self._d = None

    def _dict(self):
        if self._d is None:
            d = defaultdict(F)
            dec = self.codes.dec
            for e, a, q, cp, f, cpm, an, ad in self.con.execute("select e, a, q, cp, f, cpm, an, ad from cells").fetchall():
                d[(dec(e), dec(a), dec(q), int(cp), dec(f), dec(cpm))] += F(int(an), int(ad))
            for k, v in self.extra.items():
                d[k] += v
            self._d = d
        return self._d

    def materialized(self):
        return self._d is not None

    def select(self, accounts):
        """((entity, account, partner, cp, flow, key), amount) for the cells of some accounts, without copying the rest."""
        accounts = set(accounts)
        if self._d is not None:
            return [(k, v) for k, v in self._d.items() if k[1] in accounts]
        dec = self.codes.dec
        ids = [a for a in accounts if type(a) is int]
        out = []
        if ids:
            for e, a, q, cp, f, cpm, an, ad in self.con.execute(
                    f"select e, a, q, cp, f, cpm, an, ad from cells where a in ({','.join(map(str, ids))})").fetchall():
                out.append(((dec(e), dec(a), dec(q), int(cp), dec(f), dec(cpm)), F(int(an), int(ad))))
        out += [(k, v) for k, v in self.extra.items() if k[1] in accounts]
        return out

    def __getitem__(self, k):
        return self._dict()[k]

    def __setitem__(self, k, v):
        self._dict()[k] = v

    def __contains__(self, k):
        return k in self._dict()

    def __iter__(self):
        return iter(self._dict())

    def __len__(self):
        return len(self._dict())

    def keys(self):
        return self._dict().keys()

    def values(self):
        return self._dict().values()

    def items(self):
        return self._dict().items()

    def get(self, k, default=None):
        return self._dict().get(k, default)


def select_cells(cells, accounts):
    accounts = set(accounts)
    if isinstance(cells, CellTable):
        return cells.select(accounts)
    return [(k, v) for k, v in cells.items() if k[1] in accounts]


def compile_key(G, ck, P, flow_of, flow_rate):
    """The rows of one operator key (entity, account template, partner, cp, flow it moves at): a list of
    (node, output account, kind, flow id, numerator, denominator). The same code evaluate ran per key before
    decision 85: the operator's rows at the read's rates and at the flow's own rate, the difference on F_FX; a sold
    entity's rows up to its loss of control on its own node, leaving on F_DISP."""
    FX, ACQ, DISP, MVT = flow_of('F_FX'), flow_of('F_ACQ'), flow_of('F_DISP'), flow_of('F_MVT')
    e, ta, q, cp, cf = ck
    d = G.acq.get(e)
    opening = G.y0 > 1 and cp < G.y0
    rec = G.acct[ta]['cls'].startswith('rec_')
    pre = not opening and d is not None and cp < d and not rec

    def rows(e, ta, q, cp, Pq, R):
        tmp = []
        rows_for(G, e, ta, q, cp, Pq, tmp, R)
        acc = defaultdict(F)
        for node, o, c, kind, fl in tmp:
            acc[(node, o, kind, fl)] += c
        return acc
    parts = []
    L = G.loc.get(e)
    if L is not None and P >= L and cp < L and L >= G.y0:
        act = rows(e, ta, q, cp, P, G)
        for (node, o, kind, tag), c in act.items():
            parts.append((node, o, kind, DISP, c))
        rt = G.racq(e) if pre else (G.rc(e, 0) if cp == 0 and not opening else flow_rate(e, cp, cf))
        pa = rows(e, ta, q, cp, L - 1, G)
        pf = rows(e, ta, q, cp, L - 1, FlowRates(G, e, L - 1, rt, lambda m: flow_rate(e, m, MVT)))
        for k in set(pa) | set(pf):
            node, o, kind, tag = k
            if node != e:
                continue
            ca, cfv = pa.get(k, F(0)), pf.get(k, F(0))
            parts.append((node, o, kind, cf, cfv))
            parts.append((node, o, kind, FX, ca - cfv))
            parts.append((node, o, kind, DISP, -ca))
    else:
        if rec:
            rt = G.racq(e) if (d is not None and cp == d and not opening) else flow_rate(e, cp, cf)
        elif pre:
            rt = G.racq(e)
        else:
            rt = flow_rate(e, cp, cf)
        pa = rows(e, ta, q, cp, P, G)
        pf = rows(e, ta, q, cp, P, FlowRates(G, e, P, rt, lambda m: flow_rate(e, m, MVT)))
        for k in set(pa) | set(pf):
            node, o, kind, tag = k
            f = flow_of(tag) if tag and (not opening or tag == 'F_MVT') else cf
            ca, cfv = pa.get(k, F(0)), pf.get(k, F(0))
            parts.append((node, o, kind, f, cfv))
            parts.append((node, o, kind, FX, ca - cfv))
    return [(node, o, kind, f, c.numerator, c.denominator) for node, o, kind, f, c in parts if c]


def _np(vals, big=False):
    import numpy as np
    if big:
        return np.array([str(int(v)) for v in vals], dtype=object)
    return np.array(vals, dtype=np.int64)


def _upload_cells(con, codes, items, table='cells'):
    """A dict of cells into a DuckDB cell table (amounts as exact numerator and denominator)."""
    rows = [(k, F(v)) for k, v in items if v]
    enc = codes.enc
    cols = dict(e=_np([enc(k[0]) for k, v in rows]), a=_np([enc(k[1]) for k, v in rows]), q=_np([enc(k[2]) for k, v in rows]),
                cp=_np([k[3] for k, v in rows]), f=_np([enc(k[4]) for k, v in rows]), cpm=_np([enc(k[5]) for k, v in rows]),
                an=_np([v.numerator for k, v in rows], True), ad=_np([v.denominator for k, v in rows], True))
    con.register('cells_in', cols)
    con.execute(f"""insert into {table} select e, a, q, cp, f, cpm, an::hugeint, ad::hugeint from cells_in""")
    con.unregister('cells_in')


def evaluate(G, cells, P, flow_of, flow_rate, by_source=False, limb_bits=None, ints=False):
    """Apply the operator to cells, exactly, with every amount split by flow.

    cells       a CellTable (Engine.group), or {(entity, account, partner entity or None, cp, flow, key): amount}; key
                is passed through on the entity's own rows (the platform passes the counterparty member)
    flow_of     flow tag ('F_ACQ', 'F_DISP', 'F_FX', 'F_MVT', 'F_OPEN') -> the caller's flow id
    flow_rate   (entity, cp, flow) -> the rate of that flow for a closing-rate amount
    by_source   key every value by the cell's entity instead: (entity, True) on its own node, (entity, False)
                elsewhere (variance attribution reads the operator's value cell entity by cell entity)
    limb_bits   tests only: force the product to split amounts into limbs of this many bits (the overflow path)
    ints        return (X with integer values, their common denominator, elims) instead: the consolidated read
                rounds in integers (exactly the same rounding, without building a Fraction per value)
    Returns {(node, account, flow, key or ELIM): Fraction}, and {(kind, node, entity): [(account, flow, Fraction)]}.
    The sum over flows is exactly the operator's value; F_FX holds the difference of each row set from its
    flow's rate. A sold entity's rows up to its loss of control are shown on its own node at the rates of
    the month before, and leave on F_DISP."""
    from math import lcm
    if isinstance(cells, CellTable) and not cells.materialized():
        con, codes = cells.con, cells.codes
        con.execute("create or replace temp table ev_extra as select * from cells limit 0")
        if cells.extra:
            _upload_cells(con, codes, cells.extra.items(), 'ev_extra')
        con.execute("create or replace temp view ev_cells as select * from cells union all select * from ev_extra")
    else:
        from ulp import duck
        con, codes = duck.connect(), _Codes()
        con.execute("create table cells (e bigint, a bigint, q bigint, cp bigint, f bigint, cpm bigint, an hugeint, ad hugeint)")
        _upload_cells(con, codes, cells.items())
        con.execute("create or replace temp view ev_cells as select * from cells")
    enc, dec = codes.enc, codes.dec
    FX, ACQ = flow_of('F_FX'), flow_of('F_ACQ')
    OPEN = flow_of('F_OPEN') if G.y0 > 1 else None
    # the operator key of every cell: its account's template, and the flow it moves at (this year's opening, the
    # months before an acquisition record, or its own)
    accts = list(G.acct)
    con.register('acct_in', dict(a=_np([enc(a) for a in accts]), ta=_np([enc(template_of(G, a)) for a in accts]),
                                 isrec=_np([int(G.acct[a]['cls'].startswith('rec_')) for a in accts])))
    acq = list(G.acq.items())
    con.register('acq_in', dict(e=_np([enc(x) for x, m in acq] or [NONE + 1]), d=_np([m for x, m in acq] or [0])))
    con.execute(f"""create or replace temp table ev_keyed as
        select c.e, c.a, a.ta, c.q, c.cp, c.cpm, c.an, c.ad,
               case when {G.y0} > 1 and c.cp < {G.y0} then {enc(OPEN)}
                    when x.d is not null and c.cp < x.d and a.isrec = 0 then {ACQ} else c.f end cf
        from ev_cells c join acct_in a on a.a = c.a left join acq_in x on x.e = c.e where c.an <> 0""")
    con.unregister('acct_in'); con.unregister('acq_in')
    keys = con.execute("select distinct e, ta, q, cp, cf from ev_keyed").fetchall()
    parts, D, maxp = {}, 1, 0
    for k in keys:
        ck = (dec(k[0]), dec(k[1]), dec(k[2]), int(k[3]), dec(k[4]))
        ps = compile_key(G, ck, P, flow_of, flow_rate)
        parts[tuple(int(x) for x in k)] = ps
        maxp = max(maxp, len(ps))
        for p in ps:
            D = lcm(D, p[5])
    cols = [[] for _ in range(11)]
    mx = 0
    for k, ps in parts.items():
        for node, o, kind, f, num, den in ps:
            n = num * (D // den)
            mx = max(mx, abs(n))
            own = node == k[0] and kind == 'leaf'
            for i, v in enumerate((*k, enc(node), enc(o), enc(kind), int(own), f)):
                cols[i].append(v)
            cols[10].append(n)
    pcols = {nm: _np(cols[i]) for i, nm in enumerate(('e', 'ta', 'q', 'cp', 'cf', 'node', 'o', 'kind', 'own', 'f'))}
    pcols['num'] = _np(cols[10], True)
    con.register('parts_in', pcols)
    con.execute("create or replace temp table ev_parts as select * exclude (num), num::hugeint num from parts_in")
    con.unregister('parts_in')
    # exact in 128-bit integers: every sum is at most max|coefficient| x sum|amount| x rows per key; if that could
    # overflow, the amounts are split into limbs that cannot, and the limbs' sums are added in Python
    sabs, mxa, nrows = con.execute("select coalesce(sum(abs(an)), 0), coalesce(max(abs(an)), 0), count(*) from ev_keyed").fetchone()
    sabs, mxa = int(sabs), int(mxa)
    LIM = 2 ** 126
    if limb_bits is None and mx * sabs * max(maxp, 1) < LIM:
        limbs = [(None, 0)]
    else:
        lb = limb_bits or (125 - mx.bit_length() - max(maxp, 1).bit_length() - max(int(nrows), 1).bit_length())
        if lb < 1:
            raise OverflowError('a coefficient is too large for an exact 128-bit product')
        limbs = [(lb, j) for j in range(max(1, -(-mxa.bit_length() // lb)))]
    J = """from ev_keyed c join ev_parts p on p.e = c.e and p.ta = c.ta and p.q = c.q and p.cp = c.cp and p.cf = c.cf"""
    kx = "c.e, p.own" if by_source else f"case when p.own = 1 then c.cpm else {NONE + 1} end, 0"
    XI, KI = defaultdict(int), defaultdict(int)
    one_ad = con.execute("select count(distinct ad) from ev_keyed").fetchone()[0] <= 1
    back = codes.back
    dc = lambda i: None if i == NONE else back.get(i, i)
    X = defaultdict(int if ints else F)
    Dall = D
    if len(limbs) == 1 and one_ad:
        # the common case: one product, every amount whole; the values come out summed and ordered, read once
        ad = int(con.execute("select coalesce(max(ad), 1) from ev_keyed").fetchone()[0])
        Dall = D * ad
        for n, o, f, k1, k2, v in con.execute(f"""select p.node, case when p.o = {SELF} then c.a else p.o end oo, p.f, {kx},
                                                  sum(c.an * p.num) v {J} group by all having sum(c.an * p.num) <> 0 order by all""").fetchall():
            key = (dc(k1), bool(k2)) if by_source else (ELIM if k1 == NONE + 1 else dc(k1))
            X[(dc(n), dc(o), f, key)] = int(v) if ints else F(int(v), Dall)
        for kd, n, x, o, f, v in con.execute(f"""select p.kind, p.node, c.e, case when p.o = {SELF} then c.a else p.o end oo, p.f,
                                                 sum(c.an * p.num) v {J} where p.own = 0 group by all order by all""").fetchall():
            KI[(kd, n, x, o, f, ad)] += int(v)
    else:
        for lb, j in limbs:
            amt = "c.an" if lb is None else f"sign(c.an) * ((abs(c.an) >> {lb * j}) & {(1 << lb) - 1})"
            sh = 0 if lb is None else lb * j
            for n, o, f, k1, k2, ad, v in con.execute(f"""select p.node, case when p.o = {SELF} then c.a else p.o end, p.f, {kx}, c.ad,
                                                        sum({amt} * p.num) {J} group by all""").fetchall():
                XI[(n, o, f, k1, k2, ad)] += int(v) << sh
            for kd, n, x, o, f, ad, v in con.execute(f"""select p.kind, p.node, c.e, case when p.o = {SELF} then c.a else p.o end, p.f, c.ad,
                                                        sum({amt} * p.num) {J} where p.own = 0 group by all""").fetchall():
                KI[(kd, n, x, o, f, ad)] += int(v) << sh
        for ad in {int(k[5]) for k in XI}:
            Dall = lcm(Dall, D * ad)
        for (n, o, f, k1, k2, ad), v in sorted(XI.items()):
            if v:
                key = (dc(k1), bool(k2)) if by_source else (ELIM if k1 == NONE + 1 else dc(k1))
                if ints:
                    X[(dc(n), dc(o), f, key)] += v * (Dall // (D * int(ad)))
                else:
                    X[(dc(n), dc(o), f, key)] += F(v, D * int(ad))
    kinds = defaultdict(F)
    for (kd, n, x, o, f, ad), v in sorted(KI.items()):
        if v:
            kinds[(dc(kd), dc(n), dc(x), dc(o), f)] += F(v, D * int(ad))
    elims = defaultdict(list)
    for (kind, node, e, o, f), v in kinds.items():
        if v:
            elims[(kind, node, e)].append((o, f, v))
    con.execute("drop view if exists ev_cells")
    for t in ('ev_extra', 'ev_keyed', 'ev_parts'):
        con.execute(f"drop table if exists {t}")
    if ints:
        return {k: v for k, v in X.items() if v}, Dall, elims
    return X, elims


# ---- variance attribution: the change between two reads split along the operator -----------------------------
# consolidated = CLOSURE x OP(structure, rates) x TB(claims). Between two reads every factor may differ. The change
# is walked one factor at a time through states the same operator evaluates, so the steps telescope: their sum is
# the change exactly, whatever the order (the order decides only how a cross effect is labelled).
#   S0  claims A, structure A, rates A, read month A          (the engine's read A)
#   S1  claims B, structure A, rates A                        volume:    claims and margins, at A's structure and rates
#   S2  claims B, structure B, rates A                        structure: ownership, hierarchy, consolidation records
#   S3  claims B, structure B, closing rates B, other rates A  rate: closing
#   S4  claims B, structure B, rates B, read month B          rate: average and historical  (the engine's read B)
# A month the read A does not reach is read at A's last month: its ownership, and its rates at A's closing rate
# (constant currency at the prior closing rate).
#   Between S0 and S1 a booking step and inside S1 -> S2 one step per change (platform-v3.md decision 29):
#   S0 -> Sv  volume:    claims B with B's booking issues taken out and A's put back (ul.claim_booking)
#   Sv -> S1  booking:   claims that book a pair the links do not declare (a misbooked T&E line)
#   S1 -> S2  structure_1 .. structure_n: one change set (or one dated link, or one record) at a time, in
#             effective-date order (mixed_group), so each change names its own effect
ATTRIBUTION_STEPS = ('volume', 'structure', 'rate_closing', 'rate_average')


def frozen_group(GA, GB, PA, structure, closing, average):
    """A Group over read B's window (GB.T months) whose structure is A's or B's and whose closing and average rates
    (historical rates go with the average ones) are A's or B's. A's ownership and rates past month PA are held at
    PA. Hierarchy, account roles and the entities held are merged (B's where A has none), so an entity A never
    held is simply not consolidated under A's structure."""
    S = GA if structure == 'A' else GB
    if structure == 'A':
        own = {}
        for x in GA.held:
            for m in range(0, GB.T + 1):
                r = GA.own.get((x, min(m, PA)))
                if r is not None:
                    own[(x, m)] = r
    else:
        own = dict(GB.own)
    parent = dict(GB.parent) if structure == 'A' else dict(GA.parent)
    parent.update(S.parent)
    acct = dict(GA.acct) if structure == 'B' else dict(GB.acct)
    acct.update(S.acct)
    rcA = lambda e, m: GA._rc(e, min(m, PA))
    raA = lambda e, m: GA._ra(e, m) if m <= PA else GA._rc(e, PA)
    G = Group(GB.T, own, parent, acct, GB.out,
              rc=rcA if closing == 'A' else GB._rc, ra=raA if average == 'A' else GB._ra,
              rh0=GA._rh0 if average == 'A' else GB._rh0, acq=S.acq, gw_method=S.gw_method, life=S.life,
              default_life=S.default_life, disposal_cost_role=GB.disposal_cost_role, held=GA.held | GB.held,
              y0=GB.y0, close_pl=GB.close_pl, close_to=GB.close_to, ystart={**GA.ystart, **GB.ystart},
              margin={k: list(v) for k, v in GB._margin.items()}, merged=S.merged)
    return G


def mixed_group(FA, FB, own_upto=None, parents=(), gw=(), acct_keys=()):
    """A state between two frozen groups over one window with the same rates (FA = A's structure, FB = B's): FA with
    some of FB's structure changes applied, so the structure step splits by change (one change set, one record).
      own_upto  {entity: (k, change months)}: the entity's ownership follows FB through its k-th change and is
                held at that change after it (k = 0: FA's; k = all: FB's)
      parents   entities placed in the hierarchy as in FB;  gw: entities with FB's goodwill method and uplift life
      acct_keys account rules taken from FB (a record's own lines)
    With everything taken it is FB (Engine.explain checks it); with nothing it is FA."""
    own_upto = own_upto or {}
    own = {}
    for x in {x for (x, m) in FA.own} | {x for (x, m) in FB.own}:
        k, ms = own_upto.get(x, (0, ()))
        for m in range(0, FB.T + 1):
            if k == 0 or m < ms[0]:
                r = FA.own.get((x, m))
            else:
                r = FB.own.get((x, min(m, ms[k] - 1) if k < len(ms) else m))
            if r is not None:
                own[(x, m)] = r
    acq = dict(FA.acq)
    for x, (k, ms) in own_upto.items():
        if k == 0:
            continue
        if k == len(ms):
            if x in FB.acq:
                acq[x] = FB.acq[x]
            else:
                acq.pop(x, None)
            continue
        acq.pop(x, None)
        for m in range(1, FB.T + 1):
            if own.get((x, m), (0, 0, ''))[2] == 'full' and own.get((x, m - 1), (0, 0, ''))[2] != 'full':
                acq[x] = m
                break
    parent = dict(FA.parent)
    for x in parents:
        if x in FB.parent:
            parent[x] = FB.parent[x]
        else:
            parent.pop(x, None)
    gwm, life = dict(FA.gw_method), dict(FA.life)
    for x in gw:
        for d, src in ((gwm, FB.gw_method), (life, FB.life)):
            if x in src:
                d[x] = src[x]
            else:
                d.pop(x, None)
    acct = dict(FA.acct)
    for k in acct_keys:
        if k in FB.acct:
            acct[k] = FB.acct[k]
        else:
            acct.pop(k, None)
    return Group(FB.T, own, parent, acct, FB.out, rc=FA._rc, ra=FA._ra, rh0=FA._rh0, acq=acq, gw_method=gwm, life=life,
                 default_life=FB.default_life, disposal_cost_role=FB.disposal_cost_role, held=FA.held | FB.held,
                 y0=FB.y0, close_pl=FB.close_pl, close_to=FB.close_to, ystart=dict(FB.ystart),
                 margin={k: list(v) for k, v in FB._margin.items()}, merged=FB.merged)


def split_cells(cells):
    """(claim cells, consolidation-record cells): records are structure, claims are volume."""
    claims, recs = {}, {}
    for k, v in cells.items():
        (recs if isinstance(k[1], tuple) else claims)[k] = v
    return claims, recs


def attribution_states(GA, cellsA, PA, GB, cellsB, PB):
    """The five states (Group, cells, read month) of the walk above, S0 .. S4."""
    if PB < PA or GA.y0 != GB.y0:
        raise ValueError('attribution reads B at or after A, in the same fiscal year and window')
    cA, rA = split_cells(cellsA)
    cB, rB = split_cells(cellsB)
    return [(GA, cellsA, PA),
            (frozen_group(GA, GB, PA, 'A', 'A', 'A'), {**cB, **rA}, PB),
            (frozen_group(GA, GB, PA, 'B', 'A', 'A'), cellsB, PB),
            (frozen_group(GA, GB, PA, 'B', 'B', 'A'), cellsB, PB),
            (GB, cellsB, PB)]


def half_even(num, den):
    qt, rem = divmod(num, den)
    if 2 * rem > den or (2 * rem == den and qt % 2 == 1):
        qt += 1
    return qt


def round_cents(v):
    return half_even(int(v), SC)


# ---- SQL (portable DuckDB / Postgres): the same operator as a join ----------------------------------------
TB_SQL = """
SELECT entity, account, partner, period AS cp, SUM(amount) AS amt
FROM {claim}
WHERE scenario = {scen} AND tx <= {tx} AND period <= {maxp}
GROUP BY entity, account, partner, period
"""

PRODUCT_SQL = """
SELECT c.anc AS node, o.out_acct, o.rp, SUM(CAST(t.amt AS {big}) * o.coef) AS v
FROM {tb} t
JOIN {op} o ON o.entity = t.entity AND o.account = t.account AND o.partner = t.partner AND o.cp = t.cp
JOIN {closure} c ON c.node = o.node
GROUP BY c.anc, o.out_acct, o.rp
"""
