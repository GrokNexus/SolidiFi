"""Structure for the third gap run. Round 2's group plus the cases it left out:

  P   USD  Corporate        parent
  O1  USD  Seg_Americas     100%
  O2  BRL  Seg_Americas     100%                       pays a dividend to P in March
  D   BRL  Seg_Americas     80%, loss of control at L  pays a dividend as an associate in November
  O3  EUR  Seg_Europe       100%
  H   EUR  Seg_Europe       80%                         receives S's dividend
  S   GBP  Seg_Europe       70% of H                    pays a dividend in June (30% leaves the group)
  A   CAD  Seg_Canada       75% acquired at d (proportionate NCI, uplift, DTL)
                            pays a dividend in July; P sells 15 points at k (control kept, 60%);
                            goodwill impaired 30% at imp
  B   GBP  Seg_Europe       NEW. 30% associate from the start (equity method); P buys 30 more at d2
                            (control, 60%, step acquisition: previously held 30% remeasured at fair value,
                            associate OCI recycled, NCI at fair value = full goodwill); P buys 20 more at
                            e2 (80%, equity transaction); goodwill impaired 25% at imp (NCI bears its share)

Rates are integer micro-units (USD per unit), shares basis points: every coefficient is an exact rational.
"""
from dataclasses import dataclass, field
from fractions import Fraction as F
import random

ENT = ['P', 'O1', 'O2', 'D', 'O3', 'H', 'S', 'A', 'B']
EID = {n: i for i, n in enumerate(ENT)}
NE = len(ENT)
PE = EID['P']
CURS = ['USD', 'BRL', 'EUR', 'GBP', 'CAD']
ENT_CUR = {EID['P']: 0, EID['O1']: 0, EID['O2']: 1, EID['D']: 1, EID['O3']: 2, EID['H']: 2,
           EID['S']: 3, EID['A']: 4, EID['B']: 3}

SEGS = ['Corporate', 'Seg_Americas', 'Seg_Europe', 'Seg_Canada', 'Total_Group']
NODE_NAMES = ENT + SEGS
NID = {n: i for i, n in enumerate(NODE_NAMES)}
TOP = NID['Total_Group']
PARENT_NODE = {NID['P']: NID['Corporate'], NID['O1']: NID['Seg_Americas'], NID['O2']: NID['Seg_Americas'],
               NID['D']: NID['Seg_Americas'], NID['O3']: NID['Seg_Europe'], NID['H']: NID['Seg_Europe'],
               NID['S']: NID['Seg_Europe'], NID['A']: NID['Seg_Canada'], NID['B']: NID['Seg_Europe']}
for s in SEGS[:-1]:
    PARENT_NODE[NID[s]] = TOP

# avg = P&L (average rate of its month), close = balance sheet (closing rate), hist = equity and
# investments (rate of the month it happened), memo = parameter claims (never in a trial balance),
# rec_* = lines of a frozen record (acquisition or impairment), posted once at the acquiree
ACC = {
    1: ('Rev_Ext', 'avg'), 2: ('Rev_IC', 'avg'), 3: ('COGS_Ext', 'avg'), 4: ('COGS_IC', 'avg'),
    5: ('Opex', 'avg'), 13: ('Dividend_Income', 'avg'),
    14: ('Disposal_Proceeds', 'avg'), 15: ('Cost_Of_Investment_Sold', 'avg'),
    100: ('Cash', 'close'), 101: ('AR_IC', 'close'), 102: ('AP_IC', 'close'), 103: ('PPE', 'close'),
    104: ('Other_Assets', 'close'), 105: ('Liabilities', 'close'),
    200: ('Share_Capital', 'hist'), 201: ('RE_Open', 'hist'), 202: ('Investment', 'hist'),
    203: ('Dividends_Declared', 'hist'), 213: ('Investment_Sold', 'hist'), 215: ('Investment_Bought_From_NCI', 'hist'),
    900: ('FV_Retained_Interest', 'memo'),
    106: ('Goodwill', 'rec_close'), 107: ('FV_Uplift', 'rec_close'), 108: ('DTL_Acq', 'rec_close'),
    210: ('NCI_At_Acq', 'rec_close'),
    205: ('Elim_PreAcq_Earnings', 'rec_hist'), 206: ('Elim_Share_Capital', 'rec_hist'),
    207: ('Elim_RE_Open', 'rec_hist'), 209: ('Elim_Consideration', 'rec_hist'),
    212: ('Elim_PrevHeld_FV', 'rec_hist'),
    8: ('Goodwill_Impairment', 'rec_avg'),
}
for a in range(20, 50):
    ACC[a] = (f'PL_{a}', 'avg')
for a in range(110, 130):
    ACC[a] = (f'BS_{a}', 'close')
REC = {a for a, (n, c) in ACC.items() if c.startswith('rec_')}
REC_OUT = {106: 106, 107: 107, 108: 108, 210: 303, 205: 204, 206: 200, 207: 201, 209: 310, 212: 323, 8: 8}

OUT_ONLY = {7: 'Share_Assoc_Profit', 9: 'NCI_PnL', 11: 'FV_Uplift_Depreciation', 12: 'Deferred_Tax_Credit',
            16: 'Disposal_Net_Assets_Derecognised', 17: 'CTA_Recycled', 18: 'Retained_Interest_FV_Gain',
            19: 'NCI_Derecognised', 131: 'FV_Uplift_Acc_Dep', 132: 'DTL_Unwind', 204: 'PreAcq_Earnings',
            300: 'CTA', 301: 'IC_Diff_PL', 302: 'IC_Diff_BS', 303: 'NCI_Equity', 304: 'CTA_NCI_Reclass',
            305: 'Consol_Equity_Adj', 306: 'Assoc_OCI', 308: 'Disposed_Ops_Transfer', 310: 'Acq_Investment_Diff',
            311: 'Ownership_Change_Equity', 321: 'PrevHeld_Carrying_Derecognised', 322: 'Assoc_OCI_Recycled',
            323: 'PrevHeld_FV_Remeasured', 314: 'IC_Diff_Dividend'}


def acc_name(a):
    return ACC[a][0] if a in ACC else OUT_ONLY[a]


def acc_class(a):
    return ACC[a][1]


IC_PAIRS = [('O1', 'O2'), ('P', 'O3'), ('S', 'O3'), ('H', 'O1'), ('O1', 'D'), ('A', 'O1')]   # (seller, buyer)
# (payer, period, payee) - payee receives payer's dividend times payee's share, at a spot rate a little
# off the payer's average rate, so a real exchange difference arises between the two sides
DIVIDENDS = [('B', 2, 'P'), ('O2', 3, 'P'), ('S', 6, 'H'), ('A', 7, 'P'), ('D', 11, 'P'), ('P', 12, None)]


@dataclass
class Struct:
    T: int
    closing: dict
    avg: dict
    hist0: dict
    owner: dict
    share0: dict           # entity -> bp held by its investor (constant ones)
    d: int = 5             # A acquired at the start of d
    L: int = 9             # loss of control of D at the start of L
    k: int = 10            # P sells 15 points of A at the start of k (75% -> 60%), control kept
    d2: int = 4            # B: 30% associate -> 60% subsidiary at the start of d2
    e2: int = 8            # B: 60% -> 80% at the start of e2
    imp: int = 11          # goodwill impairments of A and B, in month imp
    retained_bp: int = 3000
    life: int = 36
    tax_bp: int = 2500
    uplift: int = 0        # A's fair-value uplift (local cents), set by the generator
    fv_prev_B: int = 0     # fair value of the 30% of B already held, at d2 (local cents), a valuation judgment
    nci_fv_B: int = 0      # fair value of B's 40% NCI at d2 (local cents), a valuation judgment
    gw_method: dict = field(default_factory=dict)   # acquired entity -> 'proportionate' | 'full'

    # ---- rates ----
    def rc(self, e, P):
        c = ENT_CUR[e]
        return F(1) if c == 0 else F(self.closing[(c, P)], 10**6)

    def ra(self, e, m):
        c = ENT_CUR[e]
        return F(1) if c == 0 else F(self.avg[(c, m)], 10**6)

    def rh0(self, e):
        return F(1) if ENT_CUR[e] == 0 else F(self.hist0[e], 10**6)

    # ---- acquisitions ----
    def acq_period(self, e):
        return {EID['A']: self.d, EID['B']: self.d2}.get(e)

    def racq(self, e=None):
        e = EID['A'] if e is None else e
        return self.rc(e, self.acq_period(e) - 1)

    # ---- method and ownership at a period ----
    def method(self, e, m):
        if e == EID['A']:
            return 'full' if m >= self.d else 'none'
        if e == EID['B']:
            return 'full' if m >= self.d2 else 'assoc'
        if e == EID['D']:
            return 'full' if m < self.L else 'assoc'
        return 'full'

    def share_bp(self, e, m):
        if e == EID['A']:
            return 7500 if m < self.k else 6000
        if e == EID['B']:
            return 3000 if m < self.d2 else (6000 if m < self.e2 else 8000)
        return self.share0[e]

    def dshare(self, e, m=None):
        return F(self.share_bp(e, self.T if m is None else m), 10000)

    def nci(self, e, m):
        return 1 - self.dshare(e, m)

    def levels(self, e, P, cp):
        """NCI levels of a subsidiary: [(stock share at read period P, flow share at period cp, node)]."""
        out, mP, mF, x = [], F(1), F(1), e
        while x != PE:
            o = self.owner[x]
            dP, dF = self.dshare(x, P), self.dshare(x, cp)
            if dP != 1 or dF != 1:
                out.append((mP * (1 - dP), mF * (1 - dF), self.lcp(o, x)))
            mP *= dP
            mF *= dF
            x = o
        return out

    # ---- hierarchy ----
    def ancestors(self, node):
        out = [node]
        while node in PARENT_NODE:
            node = PARENT_NODE[node]
            out.append(node)
        return out

    def lcp(self, a, b):
        A = self.ancestors(a)
        for x in self.ancestors(b):
            if x in A:
                return x
        raise ValueError

    def closure(self):
        return [(n, a) for n in range(len(NODE_NAMES)) for a in self.ancestors(n)]


def make_struct(T=12, seed=21):
    rnd = random.Random(seed)
    closing, avg = {}, {}
    base = {1: 190_000, 2: 1_090_000, 3: 1_270_000, 4: 740_000}
    for c, b in base.items():
        r = b
        for m in range(0, T + 1):
            if m > 0:
                r = int(round(r * (1 + rnd.uniform(-0.03, 0.03))))
            closing[(c, m)] = r
        for m in range(1, T + 1):
            avg[(c, m)] = (closing[(c, m - 1)] + closing[(c, m)]) // 2 + rnd.randint(-500, 500)
    hist0 = {e: (base[ENT_CUR[e]] * 93) // 100 + 777 for e in range(NE) if ENT_CUR[e] != 0}
    owner = {EID[x]: PE for x in ['O1', 'O2', 'D', 'O3', 'H', 'A', 'B']}
    owner[EID['S']] = EID['H']
    share0 = {EID['O1']: 10000, EID['O2']: 10000, EID['O3']: 10000, EID['D']: 8000, EID['H']: 8000,
              EID['S']: 7000}
    return Struct(T=T, closing=closing, avg=avg, hist0=hist0, owner=owner, share0=share0,
                  gw_method={EID['A']: 'proportionate', EID['B']: 'full'})
