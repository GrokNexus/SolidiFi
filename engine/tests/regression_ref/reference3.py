"""Independent reference for the third run: a procedural close, month by month, in exact rationals.
It shares no code with engine3.py.

Where the engine uses closed forms per read period (NCI = stock share x net assets at P, profit at the
flow share of its month, the gap to equity; the associate = share x net assets), this rolls balances
forward month by month and books explicit journals:
  * NCI roll-forward per subsidiary: profit share, dividends paid to the minority, retranslation, and
    at an ownership change a transfer of (new/old - 1) x the NCI balance, split into its part at
    historical rates (against Ownership_Change_Equity) and its accumulated CTA (re-attributed)
  * the associate B rolled with the equity method (profit share, dividends received reduce the carrying
    amount, retranslation to OCI), then derecognised at control with its OCI recycled
  * goodwill, uplift and DTL balances retranslated monthly, impairment booked at the month's average rate
  * dividends: payer's declaration and payee's income eliminated by the month they happened; inside a
    sub-group the upper NCI does not take the dividend income as profit
The acquisition records are recomputed from the acquiree's assets and liabilities (the engine builds
them from the equity side).
"""
from collections import defaultdict
from fractions import Fraction as F
from model3 import (NE, PE, EID, ACC, REC, REC_OUT, acc_class, Struct)

A_, B_, D_, H_, S_ = EID['A'], EID['B'], EID['D'], EID['H'], EID['S']
ACQ = (A_, B_)


def expected_record(st: Struct, tb, x):
    d = st.acq_period(x)
    na0 = sum(v for (e, a, q, cp), v in tb.items() if e == x and cp < d and a in ACC and acc_class(a) == 'close')
    U = st.uplift if x == A_ else 0
    DT = round(F(U * st.tax_bp, 10000))
    fv = na0 + U - DT
    NCI0 = round(F(fv * (10000 - st.share_bp(x, d)), 10000)) if st.gw_method[x] == 'proportionate' else st.nci_fv_B
    prev = st.fv_prev_B if x == B_ else 0
    cons = sum(v for (e, a, q, cp), v in tb.items() if e == PE and a == 202 and q == x and cp == d)
    CONS = round(F(cons) / st.racq(x))
    return {'net_assets_acquired_local': na0, 'dtl': DT, 'nci_at_acq': NCI0, 'consideration_local': CONS,
            'goodwill_local': CONS + prev + NCI0 - fv}


def run_reference(st: Struct, tb, periods=None):
    T = st.T
    by = defaultdict(list)
    for (e, a, q, cp), v in tb.items():
        by[e].append((a, q, cp, v))

    def cls(a):
        return acc_class(a) if a in ACC else None

    def rh(e, cp):
        return st.rh0(e) if cp == 0 else st.ra(e, cp)

    def leaf(e, P):
        out = defaultdict(F)
        m = st.method(e, P)
        if m != 'full' and e != D_:
            return out
        if e == D_ and m == 'assoc':
            for (a, q, cp, v) in by[e]:
                if cls(a) == 'avg' and 1 <= cp < st.L:
                    out[a] += v * st.ra(e, cp)
            out[308] -= sum(out.values(), F(0))
            return out
        d = st.acq_period(e) if e in ACQ else 0
        for (a, q, cp, v) in by[e]:
            c = cls(a)
            if cp > P or c is None or c == 'memo' or c.startswith('rec_'):
                continue
            if c == 'close':
                out[a] += v * st.rc(e, P)
            elif cp < d:                                    # acquiree before acquisition: at the acquisition rate
                out[204 if (c == 'avg' or a == 203) else a] += v * st.racq(e)
            elif c == 'avg':
                out[a] += v * st.ra(e, cp)
            else:
                out[a] += v * (st.racq(e) if False else rh(e, cp))
        out[300] -= sum(out.values(), F(0))
        return out

    cache = {}

    def CTA(e, m):
        if (e, m) not in cache:
            cache[(e, m)] = leaf(e, m)[300] if st.method(e, m) == 'full' else F(0)
        return cache[(e, m)]

    def na_close(e, m):
        return sum((v for (a, q, cp, v) in by[e] if cls(a) == 'close' and cp <= m), 0) * st.rc(e, m)

    def pl_loc(e, m, ex_icdiv=False):
        return -sum((v for (a, q, cp, v) in by[e] if cls(a) == 'avg' and cp == m and
                     not (ex_icdiv and a == 13 and q >= 0 and st.method(q, m) == 'full')), 0)

    def icdiv_loc(e, m):
        return -sum((v for (a, q, cp, v) in by[e] if a == 13 and cp == m and q >= 0 and st.method(q, m) == 'full'), 0)

    def div_loc(e, m):
        return sum((v for (a, q, cp, v) in by[e] if a == 203 and cp == m), 0)

    def claims(e, a, q=None, cps=None):
        return sum((v for (aa, qq, cp, v) in by[e] if aa == a and (q is None or qq == q)
                    and (cps is None or cp in cps)), 0)

    ATT = {D_: [(D_, F(1))], H_: [(H_, F(1)), (S_, st.dshare(S_))], S_: [(S_, F(1))]}

    def nci_roll(y, P, book):
        n = 1 - st.dshare(y)
        g = st.lcp(st.owner[y], y)
        att = ATT[y]
        bal = n * sum((f * na_close(z, 0) for z, f in att), F(0))
        book(g, 303, -bal)
        c0 = -n * sum((f * CTA(z, 0) for z, f in att), F(0))
        book(g, 304, c0)
        book(g, 305, bal - c0)
        for m in range(1, P + 1):
            dni = n * sum((f * pl_loc(z, m, True) * st.ra(z, m) for z, f in att), F(0))
            dinc = n * sum((f * icdiv_loc(z, m) * st.ra(z, m) for z, f in att), F(0))
            ddiv = n * sum((f * div_loc(z, m) * st.ra(z, m) for z, f in att), F(0))
            dcta = n * sum((f * (CTA(z, m) - CTA(z, m - 1)) for z, f in att), F(0))
            book(g, 9, dni)
            book(g, 303, -(dni + dinc - ddiv - dcta))
            book(g, 304, -dcta)
            book(g, 305, dinc - ddiv)
            bal += dni + dinc - ddiv - dcta
        return bal

    def acquired(x, P, book):
        """Acquisition record, consideration, goodwill/uplift/DTL roll, impairment, NCI roll for x."""
        d = st.acq_period(x)
        if P < d:
            return
        g = st.lcp(PE, x)
        racq = st.racq(x)
        rec = {a: v for (a, q, cp, v) in by[x] if a in REC and cp == d}
        for a, v in rec.items():
            book(g, REC_OUT[a], v * racq)
        cons = claims(PE, 202, x, {d})
        book(g, 202, -cons)
        book(g, 310, cons)
        bal = {a: F(rec.get(a, 0)) for a in (106, 107, 108)}
        usd = {a: bal[a] * racq for a in bal}
        U, DT = rec.get(107, 0), -rec.get(108, 0)
        ad_loc = du_loc = F(0); ad_usd = du_usd = F(0)
        full_gw = st.gw_method[x] == 'full'
        nci_loc = F(-rec.get(210, 0)); nci_usd = nci_loc * racq; cta = F(0)
        for m in range(d, P + 1):
            ra, rc = st.ra(x, m), st.rc(x, m)
            imp = F(0)
            if m > d:
                for (a, q, cp, v) in by[x]:
                    if cp == m and a in (106, 8):
                        book(g, REC_OUT[a], v * ra)
                        if a == 106:
                            bal[106] += v; usd[106] += v * ra
                        else:
                            imp += v
            # uplift depreciation and DTL unwind
            if m - d < st.life:
                dep, unw = F(U, st.life), F(DT, st.life)
            else:
                dep = unw = F(0)
            book(g, 11, dep * ra); book(g, 131, -dep * ra)
            ad_loc -= dep; ad_usd -= dep * ra
            book(g, 12, -unw * ra); book(g, 132, unw * ra)
            du_loc += unw; du_usd += unw * ra
            for acct, bl, bu in ((131, ad_loc, ad_usd), (132, du_loc, du_usd)):
                adj = bl * rc - bu
                book(g, acct, adj); book(g, 300, -adj)
            ad_usd = ad_loc * rc; du_usd = du_loc * rc
            for a in (106, 107, 108):
                adj = bal[a] * rc - usd[a]
                book(g, a, adj); book(g, 300, -adj)
                usd[a] = bal[a] * rc
            # the acquiree's dividend: eliminated in full, the minority's part leaves NCI
            X = div_loc(x, m)
            if X:
                s = st.dshare(x, m)
                book(g, 203, -X * ra); book(g, 314, s * X * ra); book(g, 305, (1 - s) * X * ra)
            # NCI: ownership change at the start of the month, then profit, dividend, retranslation
            n, n0 = st.nci(x, m), st.nci(x, m - 1)
            if m > d and n != n0:
                r1 = n / n0 - 1
                book(g, 303, -r1 * nci_usd)
                book(g, 311, r1 * (nci_usd - cta))
                book(g, 304, r1 * cta)
                nci_loc *= n / n0; nci_usd *= n / n0; cta *= n / n0
            base = pl_loc(x, m) - dep + unw - (imp if full_gw else 0)
            inc_loc, inc_usd = n * base, n * base * ra
            book(g, 9, inc_usd); book(g, 303, -inc_usd)
            dv = n * X
            book(g, 303, dv * ra); book(g, 305, -dv * ra)
            nci_loc += inc_loc - dv; nci_usd += inc_usd - dv * ra
            adj = nci_loc * rc - nci_usd
            book(g, 303, -adj); book(g, 304, adj)
            cta += adj; nci_usd = nci_loc * rc

    def associate_B(P, book):
        g = st.lcp(PE, B_)
        x = F(3, 10)
        cost = claims(PE, 202, B_, {0})
        book(g, 202, -cost); book(g, 305, cost)
        E0 = -sum((v for (a, q, cp, v) in by[B_] if a in (200, 201) and cp == 0), 0)
        car_loc = x * E0; car_usd = car_loc * st.rh0(B_)
        book(g, 202, car_usd); book(g, 305, -car_usd)
        oci = F(0)
        for m in range(1, min(P, st.d2 - 1) + 1):
            sh = x * pl_loc(B_, m) * st.ra(B_, m)
            book(g, 202, sh); book(g, 7, -sh)
            car_loc += x * pl_loc(B_, m); car_usd += sh
            Y = -claims(PE, 13, B_, {m})
            if Y:
                book(g, 13, Y); book(g, 202, -Y)
                car_loc -= x * div_loc(B_, m); car_usd -= Y
            adj = car_loc * st.rc(B_, m) - car_usd
            book(g, 202, adj); book(g, 306, -adj)
            oci -= adj
            car_usd = car_loc * st.rc(B_, m)
        if P >= st.d2:                                   # control: derecognise the carrying amount, recycle OCI
            book(g, 202, -car_usd); book(g, 321, car_usd)
            book(g, 306, -oci); book(g, 322, oci)

    def result_for(P):
        post = defaultdict(F)

        def book(node, a, v):
            if v:
                post[(node, a)] += v

        for e in range(NE):
            for a, v in leaf(e, P).items():
                book(e, a, v)

        # intercompany trade (by the month it happened) and balances (at the read period)
        for e in range(NE):
            for (a, q, cp, v) in by[e]:
                if a in (2, 4) and q >= 0 and 1 <= cp <= P and st.method(e, cp) == 'full' and st.method(q, cp) == 'full':
                    x = v * st.ra(e, cp)
                    book(st.lcp(e, q), a, -x); book(st.lcp(e, q), 301, x)
        for e in range(NE):
            if st.method(e, P) != 'full':
                continue
            for q in range(NE):
                if q == e or st.method(q, P) != 'full':
                    continue
                for a in (101, 102):
                    b = claims(e, a, q, set(range(P + 1)))
                    if b:
                        x = b * st.rc(e, P)
                        book(st.lcp(e, q), a, -x); book(st.lcp(e, q), 302, x)

        # dividend income from a consolidated payer, eliminated by the month of the dividend
        for e in range(NE):
            if st.method(e, P) != 'full':
                continue
            for (a, q, cp, v) in by[e]:
                if a == 13 and q >= 0 and cp <= P and st.method(q, cp) == 'full':
                    x = v * st.ra(e, cp)
                    book(st.lcp(e, q), 13, -x); book(st.lcp(e, q), 314, x)

        # the parent's dealings in the shares of a subsidiary it keeps control of: equity, not profit
        for (a, q, cp, v) in by[PE]:
            if a in (14, 15, 213, 215) and q in ACQ and cp <= P:
                book(st.lcp(PE, q), a, -v); book(st.lcp(PE, q), 311, v)

        # subsidiaries formed by the group
        formed = [EID['O1'], EID['O2'], EID['O3'], H_, S_] + ([D_] if P < st.L else [])
        for x in formed:
            o = st.owner[x]
            g = st.lcp(o, x)
            elim = F(0)
            for (a, q, cp, v) in by[x]:
                if a in (200, 201, 203) and cp <= P:
                    amt = v * rh(x, cp)
                    book(g, a, -amt); elim -= amt
                    if a == 203:                        # the owner's share is matched against its income
                        book(g, 314, st.dshare(x, cp) * amt); elim += st.dshare(x, cp) * amt
            inv = sum((v * rh(o, cp) for (aa, q, cp, v) in by[o] if aa == 202 and q == x and cp <= P), F(0))
            book(g, 202, -inv); elim -= inv
            book(g, 305, -elim)
            if st.dshare(x) != 1:
                nci_roll(x, P, book)

        acquired(A_, P, book)
        acquired(B_, P, book)
        associate_B(P, book)

        # loss of control of D: deconsolidation from balances carried to L-1, then equity method
        if P >= st.L:
            g = st.lcp(PE, D_)
            blk = defaultdict(F)

            def bk(a, v):
                blk[a] += v

            pre = defaultdict(F)
            nci_at = nci_roll(D_, st.L - 1, lambda node, a, v: pre.__setitem__(a, pre[a] + v))
            bk(9, pre[9])
            bk(308, -leaf(D_, P)[308])
            bk(16, na_close(D_, st.L - 1))
            bk(19, -nci_at)
            par_cta = st.dshare(D_) * CTA(D_, 0)
            for m in range(1, st.L):
                par_cta += st.dshare(D_) * (CTA(D_, m) - CTA(D_, m - 1))
            bk(17, par_cta)
            bk(202, -claims(PE, 202, D_, set(range(P + 1))))
            bk(15, -sum((v for (a, q, cp, v) in by[PE] if a == 15 and q < 0 and cp <= P), 0))
            fv_loc = claims(D_, 900, PE)
            Aret = F(st.retained_bp, 10000)
            car_loc = F(fv_loc); car_usd = fv_loc * st.rc(D_, st.L - 1)
            bk(202, car_usd); bk(18, -car_usd)
            for m in range(st.L, P + 1):
                sh = Aret * pl_loc(D_, m) * st.ra(D_, m)
                bk(202, sh); bk(7, -sh)
                car_loc += Aret * pl_loc(D_, m); car_usd += sh
                Y = -claims(PE, 13, D_, {m})
                if Y:
                    bk(13, Y); bk(202, -Y)
                    car_loc -= Aret * div_loc(D_, m); car_usd -= Y
                adj = car_loc * st.rc(D_, m) - car_usd
                bk(202, adj); bk(306, -adj)
                car_usd = car_loc * st.rc(D_, m)
            bk(305, -sum(blk.values(), F(0)))
            for a, v in blk.items():
                book(g, a, v)
        return post

    result = {}
    for P in (periods or range(1, T + 1)):
        cells = defaultdict(F)
        for (node, a), v in result_for(P).items():
            for anc in st.ancestors(node):
                cells[(anc, a)] += v
        for (node, a), v in cells.items():
            if v != 0:
                result[(node, a, P)] = v
    return result
