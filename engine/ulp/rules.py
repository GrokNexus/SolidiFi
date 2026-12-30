"""The engine's rule part (decisions 75 to 78): the typed rule language, its compiler, the calculation on read of every
model of an application with the contracts between them, the cell trace, dependency analysis and goal seeking.
Platform code: it names no company, account, dimension or link type. Everything comes from the catalog.

One language, ULR, for both kinds of definition:

  rule wf_salaries "Pay from headcount and average salary"
    model Workforce
    Salaries = Headcount * Avg_Salary
  end

  contract wf_to_opex "Workforce cost into operating expenses"
    from Workforce to Opex
    move Salaries -> Salaries, Benefits -> Benefits
    grain Position -> CostCentre via position_cc
    timing same_month
  end

Expressions: numbers, percents (22%), + - * /, brackets, min(a, b), max(a, b), round(x, places), and account
references with qualifiers: Benefit_Rate[CostCentre = none, Position = none], Rent[period = prior(1)],
Revenue[period = ytd], Headcount[Entity = E_US]. A reference reads the same cell as the one being calculated except
for what its qualifiers change. Missing is not zero: a missing value added is skipped, multiplied gives missing.

Logic and maths (decision 124): if c then a else b; and, or, not; = <> < <= > >=; x is missing, x is not missing;
the literal missing; ifmissing(x, y); divide(a, b) (missing when b is 0, on purpose, so not a finding); abs, sign,
floor, ceiling, roundup, rounddown (each with optional places), mod, power(x, whole number), sqrt, exp, ln (ratios only).
A condition is true, false or missing: a comparison with a missing side is missing, and so is an if whose condition is
missing (and and or follow three-valued logic: false and missing is false, true or missing is true). sqrt, exp and ln
are worked in decimal at 40 digits and kept as exact fractions of that decimal, so no float ever enters a calculation.

Time (decision 125): period = prior(n), next(n), ytd, qtd, htd, ttm, opening, first, last, year(n), range(a, b);
cumulate, decumulate, movingsum(x, n), movingavg(x, n), days(), days_in_year(), period_index(), is_actual(). Quarters
come from the calendar's quarter periods; a read outside the calendar is missing. A balance is never added over periods.

Lookups and totals (decision 126): Dim = via link_type reads the member a link of that type points to (two found:
missing and a finding). sum, avg, wavg, count, min, max take over Dim, or over Dim to link_type (each member's parent).

Allocation and finance (decision 127): allocate(total, driver, over Dim [to link_type]) splits the total read at the
parent cell over the members with a driver, by largest remainder in the target's minor units; pmt, ipmt, ppmt, fv, pv,
npv(rate, x, n), irr(x, n) in exact fractions with the spreadsheet's sign.

Types: money, a quantity in its unit (EA, HR, L, KWH), a ratio (no unit; a PCT account reads 35.5 as 0.355), a price
(money per unit, from the account's per_unit attribute). + and - need equal types, * and / combine them, and the
target must have exactly the type of its expression. A rule reads only accounts its own model declares; an account of
another model reaches it only through a contract (the compiler refuses otherwise, and so does the database).

Contracts: move = source account -> target account (same type; negate flips the sign); grain = a source dimension
moved to a target dimension through a link type (mapping, assignment with weights, hierarchy) or dropped (none);
timing = same_month, lag n, profile (lag: weight%, ...) adding to 100%, or straight_line n [after m].
Every amount is split with the one rounding rule (decision 58): the parts add up to the whole, so a contract
reconciles exactly: source total = placed in the window + placed after it + unplaced (unplaced is a break)."""
import re, json, hashlib
from collections import defaultdict
from fractions import Fraction as F
from decimal import Decimal
from math import gcd

import psycopg
from .engine import rnd, split_exact
from . import catalogue

KEYWORDS = {'rule', 'contract', 'model', 'end', 'from', 'to', 'move', 'grain', 'timing', 'via', 'none', 'negate',
            'same_month', 'lag', 'profile', 'straight_line', 'after', 'period', 'prior', 'ytd', 'loop', 'solved',
            'if', 'then', 'else', 'and', 'or', 'not', 'is', 'missing', 'over', 'rollup'}
# Decision 124: logic and maths. NUM1 take one value (and optional places for the rounding ones); the rest are listed by arity
FUNCS = {'min', 'max', 'round', 'abs', 'sign', 'floor', 'ceiling', 'roundup', 'rounddown', 'mod', 'power', 'sqrt', 'exp', 'ln',
         'divide', 'ifmissing',
         # decision 125: time
         'cumulate', 'decumulate', 'movingsum', 'movingavg', 'days', 'days_in_year', 'period_index', 'is_actual',
         # decision 126: aggregation over a dimension (min and max also take over)
         'sum', 'avg', 'wavg', 'count',
         # Decision 127: allocation with the one rounding rule, and the planning finance functions
         'allocate', 'pmt', 'ipmt', 'ppmt', 'fv', 'pv', 'npv', 'irr'}
AGGS = ('sum', 'avg', 'wavg', 'count', 'min', 'max', 'allocate')
FIN = {'pmt': (3, 4), 'ipmt': (4, 4), 'ppmt': (4, 4), 'fv': (4, 4), 'pv': (3, 4)}
BOOL, ANY = 'bool', 'any'              # the type of a condition, and of the literal missing (takes the other side's type)
_TOK = re.compile(r'(?P<ws>[ \t\r]+)|(?P<nl>\n)|(?P<cm>#[^\n]*)|(?P<str>"[^"\n]*")|(?P<num>\d+(?:\.\d+)?%?)|'
                  r'(?P<arrow>->)|(?P<cmp><>|<=|>=|<|>)|(?P<id>[A-Za-z_][A-Za-z_0-9]*)|(?P<op>[-+*/()\[\]=,:])|(?P<bad>.)')


class CompileError(Exception):
    def __init__(self, errors):
        self.errors = errors
        super().__init__('; '.join(f"line {e['line']}, col {e['col']}: {e['message']}" for e in errors))


def tokens(src):
    out, line, col0 = [], 1, 0
    for m in _TOK.finditer(src):
        k, v = m.lastgroup, m.group()
        col = m.start() - col0 + 1
        if k == 'nl':
            line, col0 = line + 1, m.end()
            continue
        if k in ('ws', 'cm'):
            continue
        if k == 'bad':
            raise CompileError([dict(line=line, col=col, code='syntax', message=f'unexpected character {v!r}')])
        out.append((k, v, line, col))
    out.append(('end_of_text', '', line, 1))
    return out


# ------------------------------------------------------------------------------------------- types
def tname(t):
    if isinstance(t, str):
        return {BOOL: 'true or false', ANY: 'missing'}[t]
    if not t:
        return 'ratio'
    up = [k if v == 1 else f'{k}^{v}' for k, v in sorted(t.items()) if v > 0]
    dn = [k if v == -1 else f'{k}^{-v}' for k, v in sorted(t.items()) if v < 0]
    return (' x '.join(up) or '1') + (' per ' + ' x '.join(dn) if dn else '')


def tmul(a, b, sign=1):
    t = dict(a)
    for k, v in b.items():
        t[k] = t.get(k, 0) + sign * v
        if t[k] == 0:
            del t[k]
    return t


def at_tx(alias, tx):
    """SQL that keeps the row of a tx_from/tx_to table that was in force at commit tx, or the current row when tx is
    None (decision 111: a calculation as at a commit reads its definitions, settings and structure as at that commit)."""
    a = alias + '.' if alias else ''
    return f'{a}tx_to is null' if tx is None else f'({a}tx_from <= %s and ({a}tx_to is null or {a}tx_to > %s))'


def at_tx_args(tx):
    return () if tx is None else (tx, tx)


class Catalog:
    """What the compiler checks against, read from the database: accounts and their types, booked dimensions and
    their members, models and what each declares, link types, and the contracts that make an account available."""

    def __init__(self, s, app=1, tx=None):
        q = s.q
        self.app, self.tx = app, tx
        unit = {u: (c, k, sc) for u, c, k, sc in q("select unit_id, code, kind, scale from ul.unit where tenant_id = ul.t()")}
        self.unit = unit
        self.unit_by_code = {c: u for u, (c, k, sc) in unit.items()}
        acc_dim = s.one("select dim_id from ul.dim where tenant_id = ul.t() and application_id = %s and role = 'account'", (app,))
        per = dict(q("""select ma.member_id, ma.value #>> '{}' from ul.member_attr ma join ul.attr_definition ad on ad.tenant_id = ma.tenant_id
                        and ad.attr_id = ma.attr_id and ad.code = 'per_unit' where ma.tenant_id = ul.t() and """ + at_tx('ma', tx), at_tx_args(tx)))
        self.account, self.atype, self.aunit = {}, {}, {}
        # decision 200: accounts, their types and time balances come from the catalogue image at this commit, the
        # same one Engine reads
        img = self.image = catalogue.image(s, app, tx)
        accs = [(mid, m['code'], img.member_prop(mid, 'measure_type'), img.unit_by_code.get(img.member_prop(mid, 'default_unit')))
                for mid, m in img.members.items() if m['dim'] == acc_dim]
        for mid, code, mt, du in accs:
            self.account[code] = mid
            uc = unit[du][0] if du else None
            if mt == 'money':
                t = {'MONEY': 1}
            elif mt == 'price':
                t = {'MONEY': 1, per.get(mid, 'EA'): -1}
            elif mt in ('count', 'quantity'):
                t = {uc or 'EA': 1}
            elif mt == 'ratio':
                t = {}
            else:
                t = None
            self.atype[code] = t
            self.aunit[code] = du
        self.dims = {}      # booked dimension code -> (key index, dim_id)
        for d, code, role, slot in q("select dim_id, code, role, slot from ul.dim where tenant_id = ul.t() and application_id = %s", (app,)):
            if role == 'entity':
                self.dims[code] = (0, d)
            elif role == 'counterparty':
                self.dims[code] = (1, d)
            elif role == 'custom' and slot:
                self.dims[code] = (1 + slot, d)
        self.members = defaultdict(dict)
        for d, code, mid in q("select dim_id, code, member_id from ul.member where tenant_id = ul.t()"):
            self.members[d][code] = mid
        self.models = dict(q("select code, model_id from ul.model where tenant_id = ul.t() and application_id = %s", (app,)))
        self.roles = defaultdict(dict)     # model code -> account code -> role
        for mc, ac, role in q("""select mo.code, m.code, a.role from ul.model_account a join ul.model mo on mo.tenant_id = a.tenant_id and mo.model_id = a.model_id
                                 join ul.member m on m.tenant_id = a.tenant_id and m.member_id = a.account_id
                                 where a.tenant_id = ul.t() and mo.application_id = %s and """ + at_tx('a', tx), (app, *at_tx_args(tx))):
            self.roles[mc][ac] = role
        # decision 126: how each account behaves over time (a balance is never added over periods)
        self.tbal = {img.members[a]['code']: c['time_balance'] for a, c in img.account_classes().items() if a in img.members}
        self.ltypes = {c: (sem, fd, td) for c, sem, fd, td in q(
            "select code, semantic, from_dim_id, to_dim_id from ul.link_type where tenant_id = ul.t() and application_id = %s", (app,))}
        self.dim_code = {d: c for c, (i, d) in self.dims.items()}


# ------------------------------------------------------------------------------------------- parser
class Parser:
    def __init__(self, src):
        self.t = tokens(src)
        self.i = 0

    def peek(self, k=0):
        return self.t[self.i + k]

    def take(self):
        self.i += 1
        return self.t[self.i - 1]

    def err(self, tok, msg, code='syntax'):
        raise CompileError([dict(line=tok[2], col=tok[3], code=code, message=msg)])

    def want(self, value=None, kind=None):
        tok = self.take()
        if (value is not None and tok[1] != value) or (kind is not None and tok[0] != kind):
            self.err(tok, f"expected {value or kind}, found {tok[1] or 'the end'!r}")
        return tok

    def ident(self, what='a name'):
        tok = self.take()
        if tok[0] != 'id' or tok[1] in KEYWORDS:
            self.err(tok, f"expected {what}, found {tok[1] or 'the end'!r}")
        return tok

    def units(self):
        out = []
        while self.peek()[0] != 'end_of_text':
            tok = self.peek()
            if tok[1] == 'rule':
                out.append(self.rule())
            elif tok[1] == 'contract':
                out.append(self.contract())
            else:
                self.err(tok, f"expected rule or contract, found {tok[1]!r}")
        return out

    def title(self):
        return self.take()[1].strip('"') if self.peek()[0] == 'str' else ''

    def rule(self):
        start = self.want('rule')
        code = self.ident('the rule code')
        title = self.title()
        self.want('model')
        model = self.ident('a model')
        loop = None
        if self.peek()[1] == 'loop':          # decision 119: a rule that belongs to a declared loop
            lt = self.take()
            name = self.ident('the loop name')
            solved = False
            if self.peek()[1] == 'solved':
                self.take()
                solved = True
            loop = dict(name=name[1], solved=solved, at=lt)
        target = self.ident('the target account')
        self.want('=')
        e = self.expr()
        rollup = None
        if self.peek()[1] == 'rollup':        # decision 133: how the target's cells fold into a total
            rt = self.take()
            rollup = (self.take(), rt)
        self.want('end')
        return dict(kind='rule', code=code[1], title=title, model=model, target=target, expr=e, at=start, loop=loop, rollup=rollup)

    def contract(self):
        start = self.want('contract')
        code = self.ident('the contract code')
        title = self.title()
        self.want('from')
        src = self.ident('the source model')
        self.want('to')
        dst = self.ident('the target model')
        moves, grains, timing = [], [], None
        while self.peek()[1] in ('move', 'grain', 'timing'):
            k = self.take()
            if k[1] == 'move':
                while True:
                    a = self.ident('a source account')
                    self.want(kind='arrow')
                    b = self.ident('a target account')
                    neg = False
                    if self.peek()[1] == 'negate':
                        self.take()
                        neg = True
                    moves.append((a, b, neg))
                    if self.peek()[1] != ',':
                        break
                    self.take()
            elif k[1] == 'grain':
                if self.peek()[1] == 'all':          # grain all -> none: every dimension but the entity is dropped
                    a = self.take()
                    self.want(kind='arrow')
                    self.want('none')
                    grains.append((a, None, None))
                    continue
                a = self.ident('a source dimension')
                self.want(kind='arrow')
                if self.peek()[1] == 'none':
                    self.take()
                    grains.append((a, None, None))
                else:
                    b = self.ident('a target dimension')
                    self.want('via')
                    grains.append((a, b, self.ident('a link type')))
            else:
                if timing:
                    self.err(k, 'a contract has one timing')
                timing = self.timing(k)
        if not moves:
            self.err(self.peek(), 'a contract moves at least one account')
        self.want('end')
        return dict(kind='contract', code=code[1], title=title, source=src, target=dst, moves=moves, grains=grains,
                    timing=timing or ('same_month', [(0, F(1))], start), at=start)

    def num(self):
        tok = self.want(kind='num')
        v = tok[1]
        return (F(Decimal(v[:-1])) / 100 if v.endswith('%') else F(Decimal(v))), tok

    def signed(self):
        neg = self.peek()[1] == '-'
        if neg:
            self.take()
        v, tok = self.num()
        return (-v if neg else v), tok

    def timing(self, k):
        tok = self.take()
        if tok[1] == 'same_month':
            return ('same_month', [(0, F(1))], tok)
        if tok[1] == 'lag':
            n, nt = self.num()
            if n.denominator != 1 or n < 0:
                self.err(nt, 'a lag is a whole number of months')
            return ('lag', [(int(n), F(1))], tok)
        if tok[1] == 'profile':
            self.want('(')
            parts = []
            while True:
                n, nt = self.num()
                self.want(':')
                w, wt = self.num()
                if n.denominator != 1 or n < 0:
                    self.err(nt, 'a lag is a whole number of months')
                parts.append((int(n), w))
                if self.peek()[1] != ',':
                    break
                self.take()
            self.want(')')
            if sum(w for _, w in parts) != 1:
                self.err(tok, f'the profile adds up to {float(sum(w for _, w in parts)) * 100:g}%, not 100%', 'timing')
            return ('profile', parts, tok)
        if tok[1] == 'straight_line':
            n, nt = self.num()
            if n.denominator != 1 or n < 1:
                self.err(nt, 'straight_line takes a whole number of months')
            after = 0
            if self.peek()[1] == 'after':
                self.take()
                a, at = self.num()
                after = int(a)
            return ('straight_line', [(after + i, F(1, int(n))) for i in range(int(n))], tok)
        self.err(tok, f'unknown timing {tok[1]!r} (same_month, lag n, profile, straight_line n)')

    # expressions: ('num', F, tok) ('ref', acc_tok, quals, tok) ('neg', e) (op, a, b, tok) ('fn', name, [args], tok)
    # Decision 124: if, or, and, not and comparisons sit above arithmetic, lowest first
    def expr(self):
        if self.peek()[1] == 'if':
            t = self.take()
            c = self.expr()
            self.want('then')
            a = self.expr()
            self.want('else')
            return ('if', c, a, self.expr(), t)
        return self.disj()

    def disj(self):
        e = self.conj()
        while self.peek()[1] == 'or':
            op = self.take()
            e = ('or', e, self.conj(), op)
        return e

    def conj(self):
        e = self.negation()
        while self.peek()[1] == 'and':
            op = self.take()
            e = ('and', e, self.negation(), op)
        return e

    def negation(self):
        if self.peek()[1] == 'not':
            t = self.take()
            return ('not', self.negation(), t)
        return self.compare()

    def compare(self):
        e = self.arith()
        tok = self.peek()
        if tok[1] == 'is':
            self.take()
            neg = False
            if self.peek()[1] == 'not':
                self.take()
                neg = True
            self.want('missing')
            return ('ismissing', e, neg, tok)
        if tok[0] == 'cmp' or tok[1] == '=':
            op = self.take()
            return ('cmp', op[1], e, self.arith(), op)
        return e

    def arith(self):
        e = self.term()
        while self.peek()[1] in ('+', '-'):
            op = self.take()
            e = (op[1], e, self.term(), op)
        return e

    def term(self):
        e = self.factor()
        while self.peek()[1] in ('*', '/'):
            op = self.take()
            e = (op[1], e, self.factor(), op)
        return e

    def factor(self):
        tok = self.peek()
        if tok[1] == '-':
            self.take()
            return ('neg', self.factor(), tok)
        if tok[1] == '(':
            self.take()
            e = self.expr()
            self.want(')')
            return e
        if tok[0] == 'num':
            v, _ = self.num()
            return ('num', v, tok)
        if tok[1] == 'missing':
            self.take()
            return ('missing', tok)
        if tok[0] == 'id' and tok[1] in FUNCS:
            self.take()
            self.want('(')
            if self.peek()[1] == ')':          # days(), is_actual(): about the period being calculated
                self.take()
                return ('fn', tok[1], [], tok)
            args, over = [self.expr()], None
            while self.peek()[1] == ',':
                self.take()
                if self.peek()[1] == 'over':     # decision 126: sum(x, over Dim) or sum(x, over Dim to link_type)
                    ot = self.take()
                    dim = self.ident('a dimension')
                    lt = None
                    if self.peek()[1] == 'to':
                        self.take()
                        lt = self.ident('a link type')
                    over = (dim, lt, ot)
                    break
                args.append(self.expr())
            self.want(')')
            if over:
                return ('agg', tok[1], args, over, tok)
            return ('fn', tok[1], args, tok)
        acc = self.ident('an account, a number or a bracket')
        quals = []
        if self.peek()[1] == '[':
            self.take()
            while True:
                if self.peek()[1] == 'period':
                    pt = self.take()
                    self.want('=')
                    w = self.take()
                    if w[1] in ('prior', 'next'):
                        self.want('(')
                        n, nt = self.num()
                        self.want(')')
                        if n.denominator != 1 or n < 1:
                            self.err(nt, f'{w[1]} takes a whole number of periods, 1 or more')
                        quals.append(('period', (w[1], int(n)), pt))
                    elif w[1] in ('ytd', 'qtd', 'htd', 'ttm', 'opening', 'first', 'last'):
                        quals.append(('period', (w[1], 0), pt))
                    elif w[1] == 'year':          # decision 125: the same period n fiscal years away, year(-1) last year
                        self.want('(')
                        n, nt = self.signed()
                        self.want(')')
                        if n.denominator != 1 or n == 0:
                            self.err(nt, 'year takes a whole number of years other than 0, such as year(-1)')
                        quals.append(('period', ('year', int(n)), pt))
                    elif w[1] == 'range':         # decision 125: periods a to b from this one, summed: range(-2, 0)
                        self.want('(')
                        a, at = self.signed()
                        self.want(',')
                        b, bt = self.signed()
                        self.want(')')
                        if a.denominator != 1 or b.denominator != 1 or a > b:
                            self.err(at, 'range(a, b) takes two whole numbers with a no larger than b')
                        quals.append(('period', ('range', (int(a), int(b))), pt))
                    else:
                        self.err(w, 'period = prior(n), next(n), ytd, qtd, htd, ttm, opening, first, last, year(n) or range(a, b)')
                else:
                    d = self.ident('a dimension')
                    self.want('=')
                    m = self.take()
                    if m[1] == 'via':           # decision 126: the member a link of this type points to
                        lt = self.ident('a link type')
                        quals.append(('via', (d, lt), d))
                    elif m[1] == 'attr':        # a member-typed attribute is a link here (10-link-model-delta), so say so
                        self.err(m, 'a link type: a member one member points to is a link, read with Dim = via link_type')
                    elif m[0] != 'id':
                        self.err(m, 'a member code, none, or via a link type')
                    else:
                        quals.append(('dim', (d, m), d))
                if self.peek()[1] != ',':
                    break
                self.take()
            self.want(']')
        return ('ref', acc, quals, acc)


# ------------------------------------------------------------------------------------------- checker
def compile_source(src, cat: Catalog):
    """Compile ULR text. Returns a list of definitions in the engine's form; raises CompileError with every
    problem found (line, column, code, message), which is what the debugger shows for a rule that does not compile."""
    units = Parser(src).units()
    out, errors = [], []
    for u in units:
        try:
            out.append(_check_rule(u, cat, src) if u['kind'] == 'rule' else _check_contract(u, cat, src))
        except CompileError as x:
            errors += x.errors
    if errors:
        raise CompileError(errors)
    return out


def _e(tok, msg, code):
    return dict(line=tok[2], col=tok[3], code=code, message=msg)


def _src_of(u, src):
    lines = src.split('\n')
    a = u['at'][2] - 1
    b = a
    while b < len(lines) and lines[b].strip() != 'end':
        b += 1
    return '\n'.join(lines[a:b + 1])


# Decision 133: how a rule's target folds into a total (ledger.pivot). recalculate works the rule again from the folded
# values of what it reads (a margin is total margin over total revenue at every level), so its expression must be one the
# database can work at a total: ul.rollup_evaluable says the same as this
ROLLUPS = {'sum': 'sum', 'avg': 'avg', 'min': 'min', 'max': 'max', 'none': 'none', 'recalculate': 'recalc'}
_RECALC_FNS = {'abs', 'sign', 'divide', 'ifmissing'}


def _not_recalculable(x):
    """What in a compiled expression cannot be worked at a total, or None."""
    t = x[0]
    if t in ('num', 'missing'):
        return None
    if t == 'ref':
        return None if not x[2] and not x[3] and not x[4] and len(x) == 5 else f'{x[1]} at another cell or period'
    if t in ('neg', 'not', 'round', 'ismissing'):
        return _not_recalculable(x[1])
    if t in ('+', '-', '*', '/', 'and', 'or'):
        return _not_recalculable(x[1]) or _not_recalculable(x[2])
    if t == 'if':
        return _not_recalculable(x[1]) or _not_recalculable(x[2]) or _not_recalculable(x[3])
    if t == 'cmp':
        return _not_recalculable(x[2]) or _not_recalculable(x[3])
    if t in ('min', 'max'):
        return next((w for w in map(_not_recalculable, x[1]) if w), None)
    if t == 'call' and x[1] in _RECALC_FNS:
        return next((w for w in map(_not_recalculable, x[2]) if w), None)
    return f'{x[1] if t in ("call", "agg") else t}()'


def _check_rule(u, cat, src):
    errs, reads = [], []
    model = u['model'][1]
    if model not in cat.models:
        raise CompileError([_e(u['model'], f'no model {model}', 'model')])
    roles = cat.roles.get(model, {})
    tgt = u['target'][1]
    if tgt not in cat.account:
        raise CompileError([_e(u['target'], f'no account {tgt}', 'account')])
    if roles.get(tgt) != 'calc':
        errs.append(_e(u['target'], f'{model} does not declare {tgt} as calculated (it is {roles.get(tgt) or "not in the model"})', 'model_scope'))
    unqualified = [False]

    def bare(e):                              # a number written as is: it takes the type of what it meets (Rent + 100)
        return e[0] == 'num' or (e[0] == 'neg' and e[1][0] == 'num')

    def unify(what, tok, pairs):
        """One type for values that must agree (+, -, a comparison, min, max, if branches, ifmissing): a bare number or
        the literal missing takes the others' type."""
        fixed = [t for (c, t), x in pairs if not bare(x) and t != ANY]
        ty = fixed[0] if fixed else ({} if any(bare(x) for _, x in pairs) else ANY)
        for t in fixed[1:]:
            if t != ty:
                errs.append(_e(tok, f'{what} {tname(ty)} and {tname(t)}', 'type'))
                break
        return ty

    def number(t, tok, what):
        if t == BOOL:
            errs.append(_e(tok, f'{what} needs a number, not true or false', 'type'))

    def places(arg, tok, fn):
        if arg[0] != 'num' or arg[1].denominator != 1:
            errs.append(_e(tok, f'{fn} takes a whole number of places', 'type'))
            return 0
        return int(arg[1])

    tsum = [0]                                 # inside cumulate or movingsum: the value is added over periods

    def walk(e):
        k = e[0]
        if k == 'num':
            return ('num', [e[1].numerator, e[1].denominator]), {}
        if k == 'agg':                             # decision 126: sum(x, over Dim [to link_type]) and the other aggregators
            fn, (dim, lt, ot), tok = e[1], e[3], e[4]
            if fn not in AGGS:
                errs.append(_e(tok, f'{fn} does not take over; aggregators are {", ".join(AGGS)}', 'type'))
                return ('num', [0, 1]), {}
            args = [walk(a) for a in e[2]]
            if len(args) != (2 if fn in ('wavg', 'allocate') else 1):
                errs.append(_e(tok, f'{fn} takes ' + ('a total, a driver and over' if fn == 'allocate' else 'a value, a weight and over'
                                                     if fn == 'wavg' else 'one value and over'), 'type'))
                return ('num', [0, 1]), {}
            for c, t in args:
                number(t, tok, fn)
            if dim[1] not in cat.dims:
                errs.append(_e(dim, f'{dim[1]} is not a booked dimension', 'dimension'))
                return ('num', [0, 1]), {}
            idx, did = cat.dims[dim[1]]
            ltc = None
            if lt:
                if lt[1] not in cat.ltypes:
                    errs.append(_e(lt, f'no link type {lt[1]}', 'link_type'))
                else:
                    sem, fd, td = cat.ltypes[lt[1]]
                    if fd != did or td != did:
                        errs.append(_e(lt, f'{lt[1]} must link {dim[1]} to {dim[1]} (a hierarchy or a rollup) to aggregate over it', 'link_type'))
                    ltc = lt[1]
            ty = {} if fn == 'count' else args[0][1]
            if fn == 'allocate' and lt is not None and ltc is None:
                return ('num', [0, 1]), ty
            return ('agg', fn, [c for c, _ in args], idx, ltc), ty
        if k == 'missing':
            return ('missing',), ANY
        if k == 'neg':
            c, t = walk(e[1])
            number(t, e[2], 'a minus sign')
            return ('neg', c), t
        if k == 'if':
            (c, tc), (a, ta), (b, tb) = walk(e[1]), walk(e[2]), walk(e[3])
            if tc != BOOL:
                errs.append(_e(e[4], f'if needs a condition (true or false), not {tname(tc)}', 'type'))
            return ('if', c, a, b), unify('the two branches of if are', e[4], [((a, ta), e[2]), ((b, tb), e[3])])
        if k in ('and', 'or'):
            (a, ta), (b, tb) = walk(e[1]), walk(e[2])
            if ta != BOOL or tb != BOOL:
                errs.append(_e(e[3], f'{k} joins two conditions (true or false)', 'type'))
            return (k, a, b), BOOL
        if k == 'not':
            c, t = walk(e[1])
            if t != BOOL:
                errs.append(_e(e[2], 'not needs a condition (true or false)', 'type'))
            return ('not', c), BOOL
        if k == 'ismissing':
            c, t = walk(e[1])
            return ('ismissing', c, e[2]), BOOL
        if k == 'cmp':
            (a, ta), (b, tb) = walk(e[2]), walk(e[3])
            ty = unify(f'cannot compare', e[4], [((a, ta), e[2]), ((b, tb), e[3])])
            if ty == BOOL and e[1] not in ('=', '<>'):
                errs.append(_e(e[4], 'true or false values compare only with = and <>', 'type'))
            return ('cmp', e[1], a, b), BOOL
        if k == 'fn':
            fn, tok = e[1], e[3]
            adds = fn in ('cumulate', 'movingsum')
            tsum[0] += adds
            args = [walk(a) for a in e[2]]
            tsum[0] -= adds
            n = len(args)
            if fn in ('min', 'max'):
                if n < 2:
                    errs.append(_e(tok, f'{fn} takes two or more values', 'type'))
                ty = unify(f'{fn} of', tok, list(zip(args, e[2])))
                for (c, t) in args:
                    number(t, tok, fn)
                return (fn, [c for c, _ in args]), ty
            if fn == 'round':
                if n != 2 or args[1][0][0] != 'num' or args[1][1]:
                    errs.append(_e(tok, 'round(x, places) takes a value and a whole number of places', 'type'))
                    return ('num', [0, 1]), {}
                number(args[0][1], tok, fn)
                return ('round', args[0][0], args[1][0][1][0]), args[0][1]
            if fn in ('days', 'days_in_year', 'period_index', 'is_actual'):
                if n:
                    errs.append(_e(tok, f'{fn}() takes no value: it is about the period being calculated', 'type'))
                return ('call', fn, [], None), (BOOL if fn == 'is_actual' else {})
            if fn in AGGS and fn not in ('min', 'max'):
                errs.append(_e(tok, f'{fn} needs over: {fn}(x, over Dimension)', 'type'))
                return ('num', [0, 1]), {}
            if fn in FIN:                              # Decision 127: rate per period, whole number of periods, amounts
                lo, hi = FIN[fn]
                if not lo <= n <= hi:
                    errs.append(_e(tok, f'{fn} takes {lo}' + (f' or {hi}' if hi != lo else '') + ' values', 'type'))
                    return ('num', [0, 1]), {}
                for c, t in args:
                    number(t, tok, fn)
                nint = 2 if fn in ('ipmt', 'ppmt') else 1          # rate, (per,) nper are plain numbers
                for (c, t), a in list(zip(args, e[2]))[:nint + 1]:
                    if not bare(a) and t not in ({}, ANY):
                        errs.append(_e(tok, f'{fn}: the rate and the numbers of periods are plain numbers, not {tname(t)}', 'type'))
                amts = list(zip(args, e[2]))[nint + 1:]
                return ('call', fn, [c for c, _ in args], None), unify(f'{fn} of', tok, amts)
            if fn in ('npv', 'irr'):                     # Decision 127: npv(rate, x, n), irr(x, n) over this period and the next n - 1
                want = 3 if fn == 'npv' else 2
                if n != want:
                    errs.append(_e(tok, 'npv(rate, value, periods)' if fn == 'npv' else 'irr(value, periods)', 'type'))
                    return ('num', [0, 1]), {}
                w = places(e[2][-1], tok, f'{fn} (its number of periods)')
                if w < 1:
                    errs.append(_e(tok, f'{fn} needs 1 period or more', 'type'))
                for c, t in args[:-1]:
                    number(t, tok, fn)
                if fn == 'npv' and not bare(e[2][0]) and args[0][1] not in ({}, ANY):
                    errs.append(_e(tok, 'npv: the rate is a plain number', 'type'))
                return ('call', fn, [c for c, _ in args[:-1]], w), (args[1][1] if fn == 'npv' else {})
            if fn in ('cumulate', 'decumulate', 'movingsum', 'movingavg'):
                want_n = fn in ('movingsum', 'movingavg')
                if n != (2 if want_n else 1):
                    errs.append(_e(tok, f'{fn} takes ' + ('a value and a whole number of periods' if want_n else 'one value'), 'type'))
                    return ('num', [0, 1]), {}
                number(args[0][1], tok, fn)
                w = places(e[2][1], tok, f'{fn} (its number of periods)') if want_n else None
                if want_n and w < 1:
                    errs.append(_e(tok, f'{fn} needs 1 period or more', 'type'))
                return ('call', fn, [args[0][0]], w), args[0][1]
            arity = {'abs': (1, 1), 'sign': (1, 1), 'floor': (1, 2), 'ceiling': (1, 2), 'roundup': (1, 2), 'rounddown': (1, 2),
                     'mod': (2, 2), 'power': (2, 2), 'sqrt': (1, 1), 'exp': (1, 1), 'ln': (1, 1), 'divide': (2, 2), 'ifmissing': (2, 2)}[fn]
            if not arity[0] <= n <= arity[1]:
                errs.append(_e(tok, f'{fn} takes {arity[0]}' + (f' or {arity[1]}' if arity[1] != arity[0] else '') + f' value{"s" if arity[1] > 1 else ""}', 'type'))
                return ('num', [0, 1]), {}
            cs = [c for c, _ in args]
            ts = [t for _, t in args]
            if fn == 'ifmissing':
                return ('call', fn, cs, None), unify('ifmissing of', tok, list(zip(args, e[2])))
            for t in ts:
                number(t, tok, fn)
            if fn in ('floor', 'ceiling', 'roundup', 'rounddown'):
                pl = places(e[2][1], tok, fn) if n == 2 else 0
                return ('call', fn, cs[:1], pl), ts[0]
            if fn == 'abs':
                return ('call', fn, cs, None), ts[0]
            if fn == 'sign':
                return ('call', fn, cs, None), {}
            if fn == 'mod':
                return ('call', fn, cs, None), unify('mod of', tok, list(zip(args, e[2])))
            if fn == 'divide':
                ta = {} if bare(e[2][0]) else ts[0]
                tb = {} if bare(e[2][1]) else ts[1]
                return ('call', fn, cs, None), tmul(ta, tb, -1) if ANY not in (ta, tb) and BOOL not in (ta, tb) else ANY
            if fn == 'power':
                ex = places(e[2][1], tok, 'power (its exponent)') if not (e[2][1][0] == 'neg' and e[2][1][1][0] == 'num') \
                    else -places(e[2][1][1], tok, 'power (its exponent)')
                t0 = {} if bare(e[2][0]) or ts[0] in (ANY, BOOL) else ts[0]
                ty = {}
                for _ in range(abs(ex)):
                    ty = tmul(ty, t0, 1 if ex > 0 else -1)
                return ('call', fn, cs[:1], ex), ty
            # sqrt, exp, ln: of a ratio only (a unit cannot be raised to a fraction)
            if not bare(e[2][0]) and ts[0] not in ({}, ANY):
                errs.append(_e(tok, f'{fn} takes a ratio (no unit), not {tname(ts[0])}', 'type'))
            return ('call', fn, cs, None), {}
        if k == 'ref':
            acc = e[1][1]
            if acc not in cat.account:
                errs.append(_e(e[1], f'no account {acc}', 'account'))
                return ('num', [0, 1]), {}
            if acc not in roles:
                owners = sorted(m for m, r in cat.roles.items() if acc in r)
                errs.append(_e(e[1], f'{model} does not hold {acc}' + (f'; it is in {", ".join(owners)}: bring it in with a contract' if owners else ''),
                               'model_scope'))
            if cat.atype.get(acc) is None:
                errs.append(_e(e[1], f'{acc} is not a number', 'type'))
            q, shift, ytd, spec = {}, 0, False, None
            for kind, v, tok in e[2]:
                if kind == 'period':
                    # decision 125: prior, next and opening are shifts; ytd keeps its old form; the rest carry a spec
                    if v[0] in ('prior', 'opening'):
                        shift = v[1] or 1
                    elif v[0] == 'next':
                        shift = -v[1]
                        if acc == tgt:
                            errs.append(_e(tok, f'a rule cannot read its own later periods ({acc}[period = next({v[1]})])', 'time'))
                    elif v[0] == 'ytd':
                        ytd = True
                    elif v[0] == 'range':
                        spec = dict(p='range', a=v[1][0], b=v[1][1])
                        if acc == tgt and v[1][1] >= 0:
                            errs.append(_e(tok, f'a rule reading its own {acc} over a range must end before this period (b below 0)', 'time'))
                    elif v[0] == 'year':
                        spec = dict(p='year', n=v[1])
                        if acc == tgt and v[1] > 0:
                            errs.append(_e(tok, f'a rule cannot read its own later years', 'time'))
                    else:
                        spec = dict(p=v[0])
                        if acc == tgt and v[0] == 'last':
                            errs.append(_e(tok, f'a rule cannot read its own last period of the year', 'time'))
                    continue
                d, m = v
                if d[1] not in cat.dims:
                    errs.append(_e(d, f'{d[1]} is not a booked dimension', 'dimension'))
                    continue
                idx, did = cat.dims[d[1]]
                if kind == 'via':                     # decision 126: Grade = via grade_of reads the Grade a Position links to
                    lt = m[1]
                    if lt not in cat.ltypes:
                        errs.append(_e(m, f'no link type {lt}', 'link_type'))
                        continue
                    sem, fd, td = cat.ltypes[lt]
                    if td != did:
                        errs.append(_e(m, f'{lt} points into {cat.dim_code.get(td, "?")}, not {d[1]}', 'link_type'))
                        continue
                    if fd not in cat.dim_code:
                        errs.append(_e(m, f'{lt} starts from a dimension a cell does not carry', 'link_type'))
                        continue
                    q[str(idx)] = dict(via=lt, frm=cat.dims[cat.dim_code[fd]][0])
                    continue
                if m[1] == 'none':
                    q[str(idx)] = None
                elif m[1] not in cat.members[did]:
                    errs.append(_e(m, f'no member {m[1]} in {d[1]}', 'member'))
                else:
                    q[str(idx)] = cat.members[did][m[1]]
            sums_time = ytd or (spec and spec['p'] in ('range', 'ttm', 'qtd', 'htd')) or tsum[0]
            if sums_time and cat.tbal.get(acc) in ('first', 'last', 'average', 'average_days'):
                errs.append(_e(e[1], f'{acc} is a balance ({cat.tbal[acc]} over time): adding it over periods counts it more than once; '
                                     'read period = last, opening or one period instead', 'time_balance'))
            if not q:
                unqualified[0] = True
            reads.append(dict(account=acc, model=model, shift=shift, ytd=ytd or bool(spec)))
            return (('ref', acc, q, shift, ytd) + ((spec,) if spec else ())), dict(cat.atype.get(acc) or {})
        (a, ta), (b, tb) = walk(e[1]), walk(e[2])
        number(ta, e[3], k)
        number(tb, e[3], k)
        if k in '+-':
            if bare(e[1]) or ta == ANY:          # a bare number added takes the other side's type: Rent + 100
                ta = tb
            if bare(e[2]) or tb == ANY:
                tb = ta
            if ta != tb:
                errs.append(_e(e[3], f'cannot {"add" if k == "+" else "subtract"} {tname(tb)} {"to" if k == "+" else "from"} {tname(ta)}', 'type'))
            return (k, a, b), ta
        ta = {} if bare(e[1]) or ta in (ANY, BOOL) else ta
        tb = {} if bare(e[2]) or tb in (ANY, BOOL) else tb
        return (k, a, b), tmul(ta, tb, 1 if k == '*' else -1)

    code, typ = walk(u['expr'])
    want = cat.atype.get(tgt)
    if want is not None and typ != want:
        errs.append(_e(u['at'], f'{tgt} is {tname(want)} but the expression is {tname(typ)}', 'type'))
    if not unqualified[0]:
        errs.append(_e(u['at'], 'a rule needs one reference at its own grain (with no dimension qualifier) to say which cells it calculates', 'grain'))
    if u.get('rollup'):                       # decision 133
        tok, rt = u['rollup']
        if tok[1] not in ROLLUPS:
            errs.append(_e(tok, f'rollup is one of {", ".join(sorted(ROLLUPS))}, not {tok[1]!r}'
                                + ('; first and last wait for hierarchy rows, which give members an order' if tok[1] in ('first', 'last') else ''), 'rollup'))
        elif ROLLUPS[tok[1]] == 'recalc':
            why = _not_recalculable(code)
            if why:
                errs.append(_e(rt, f'rollup recalculate works the rule again at every total, so it reads accounts at the cell itself '
                                   f'with arithmetic, logic, min, max, round, abs, sign, divide and ifmissing; this rule uses {why}', 'rollup'))
    if errs:
        raise CompileError(errs)
    text = _src_of(u, src)
    seen = []
    for r in reads:
        k = (r['account'], r['model'])
        if k not in [(x['account'], x['model']) for x in seen] and not (r['account'] == tgt and (r['shift'] or r['ytd'])):
            seen.append(r)
    lagged = sorted({r['account'] for r in reads if r['account'] == tgt and (r['shift'] or r['ytd'])})
    compiled = dict(target=dict(account=tgt, model=model, type=tname(want)), expr=code,
                    reads=[dict(account=r['account'], model=r['model']) for r in seen], own_history=lagged)
    if u.get('loop'):                         # decision 119: only a rule in a loop carries it, so other rules' bodies are unchanged
        compiled['loop'] = dict(name=u['loop']['name'], solved=u['loop']['solved'])
    if u.get('rollup'):                       # decision 133: likewise only a rule that says how its totals fold
        compiled['rollup'] = ROLLUPS[u['rollup'][0][1]]
    return dict(kind='rule', code=u['code'], title=u['title'], lang='ulr', source=text,
                source_sha256=hashlib.sha256(text.encode()).hexdigest(), model=model, compiled=compiled)


def _check_contract(u, cat, src):
    errs = []
    sm, tm = u['source'][1], u['target'][1]
    for tok in (u['source'], u['target']):
        if tok[1] not in cat.models:
            errs.append(_e(tok, f'no model {tok[1]}', 'model'))
    if sm == tm:
        errs.append(_e(u['target'], 'a contract joins two different models', 'model'))
    if errs:
        raise CompileError(errs)
    moves = []
    for a, b, neg in u['moves']:
        for tok, mdl, need in ((a, sm, None), (b, tm, 'receives')):
            if tok[1] not in cat.account:
                errs.append(_e(tok, f'no account {tok[1]}', 'account'))
            elif tok[1] not in cat.roles.get(mdl, {}):
                errs.append(_e(tok, f'{mdl} does not hold {tok[1]}', 'model_scope'))
            elif need and cat.roles[mdl][tok[1]] != need:
                errs.append(_e(tok, f'{mdl} must declare {tok[1]} as received to take it from a contract (it is {cat.roles[mdl][tok[1]]})', 'model_scope'))
        if a[1] in cat.atype and b[1] in cat.atype and cat.atype[a[1]] != cat.atype[b[1]]:
            errs.append(_e(b, f'{a[1]} is {tname(cat.atype[a[1]] or {})} but {b[1]} is {tname(cat.atype[b[1]] or {})}', 'type'))
        moves.append(dict(source=a[1], target=b[1], negate=neg))
    grains = []
    for a, b, lt in u['grains']:
        if a[1] == 'all':
            grains.append(dict(source_dim='all', target_dim=None, link_type=None))
            continue
        if a[1] not in cat.dims:
            errs.append(_e(a, f'{a[1]} is not a booked dimension', 'dimension'))
            continue
        if b is None:
            grains.append(dict(source_dim=a[1], target_dim=None, link_type=None))
            continue
        if b[1] not in cat.dims:
            errs.append(_e(b, f'{b[1]} is not a booked dimension', 'dimension'))
            continue
        if lt[1] not in cat.ltypes:
            errs.append(_e(lt, f'no link type {lt[1]}', 'link_type'))
            continue
        sem, fd, td = cat.ltypes[lt[1]]
        if sem not in ('mapping', 'assignment', 'hierarchy', 'allocation'):
            errs.append(_e(lt, f'{lt[1]} is a {sem} link; a grain moves through a mapping, assignment, allocation or hierarchy', 'link_type'))
        if fd != cat.dims[a[1]][1] or td != cat.dims[b[1]][1]:
            errs.append(_e(lt, f'{lt[1]} links {cat.dim_code.get(fd, "?")} to {cat.dim_code.get(td, "?")}, not {a[1]} to {b[1]}', 'link_type'))
        grains.append(dict(source_dim=a[1], target_dim=b[1], link_type=lt[1]))
    if errs:
        raise CompileError(errs)
    kind, parts, _ = u['timing']
    text = _src_of(u, src)
    return dict(kind='model_contract', code=u['code'], title=u['title'], lang='ulr', source=text,
                source_sha256=hashlib.sha256(text.encode()).hexdigest(), model=tm,
                compiled=dict(source_model=sm, target_model=tm, moves=moves, grains=grains,
                              timing=dict(kind=kind, parts=[[l, w.numerator, w.denominator] for l, w in parts]),
                              target=[dict(account=m['target'], model=tm) for m in moves],
                              reads=[dict(account=m['source'], model=sm) for m in moves]))


# ------------------------------------------------------------------------------------------- calculation on read
def _linear(x):
    """Decision 130: true for an expression the set-based path works (see Calc._rule_columns)."""
    t = x[0]
    if t == 'num':
        return True
    if t == 'ref':
        return not x[2] and not x[4] and not (len(x) > 5 and x[5])
    if t == 'neg':
        return _linear(x[1])
    if t == '/':
        return _linear(x[1]) and x[2][0] == 'num' and x[2][1][0] != 0
    if t in ('+', '-', '*'):
        return _linear(x[1]) and _linear(x[2])
    return False


class Calc:
    """Every model of the application calculated on read, as at a commit, optionally with a workspace on top.
    Stored claims are the only inputs; rules and contracts run in dependency order; each calculated cell is rounded
    half-even to its unit once, where it is made, and later steps read that rounded value (what a reader sees).
    A rolling scenario reads actuals up to its actuals-through month and calculates only after it."""

    def __init__(self, e, scenario, tx=None, workspace=None, entities=None, overlay=None, view=None):
        """view (decision 122): calculate as a reader cleared to that level sees it: claims more sensitive than the view
        are read as at the newest approved snapshot of their scenario (ul.hidden_cut), the rest as at tx. A run as a
        person (a session given a clearance below restricted: ul.as_person) takes their clearance as its view, so a
        calculation run as a person never totals unapproved detail they may not see. The platform service reads
        everything, and runs a view to cache it for readers at that clearance."""
        self.e, self.s = e, e.s
        # decision 111: the run is pinned to one commit, read once. Claims, definitions, scenario settings, model accounts
        # and entity currencies are all read as at that commit, so a run "as at tx" never mixes in later rules.
        if tx is None:
            tx = e.s.one("select coalesce(max(tx), 0) from ul.commit_log where tenant_id = ul.t()")
        self.cat = Catalog(e.s, e.app, tx)
        self.sc = e.scenario[scenario] if isinstance(scenario, str) else scenario
        self.tx, self.ws, self.overlay = tx, workspace, overlay or {}
        self.entities = set(entities) if entities else None
        self.clearance = e.s.one("select nullif(current_setting('ul.clearance', true), '')")
        self.hidden_dims = {i for i, sens in e.s.q("""select case role when 'entity' then 0 when 'counterparty' then 1 else 1 + slot end, sensitivity
                                                     from ul.dim where tenant_id = ul.t() and application_id = %s and (role in ('entity', 'counterparty')
                                                     or (role = 'custom' and slot is not null))""", (e.app,))
                            if not e.s.one("select ul.cleared(%s)", (sens,))}
        if view is None and self.hidden_dims and e.s.one("select current_setting('ul.as_person', true) = 'on'"):
            view = self.clearance or 'internal'      # a read as a person; the platform service reads everything (ul.reader_view)
        if view not in (None, 'none', 'internal', 'personal'):
            if view != 'restricted':
                raise ValueError('a view is a clearance: none, internal or personal')
            view = None
        self.view, self.hidden_tx = view, {}
        self.pidx = {p[0]: i for i, p in enumerate(e.periods)}
        self.plist = [p[0] for p in e.periods]
        self.pfy = {p[0]: p[2] for p in e.periods}
        self.cur = e.entity_currency(tx)
        self.defs = self._defs()
        self.rules_hash = e.s.one("select ul.calc_rules_hash(%s, %s)", (e.app, tx))
        self.model_of = {v: k for k, v in self.cat.models.items()}
        self.setting = self._setting()
        self.cells = defaultdict(lambda: defaultdict(dict))    # (model, account) -> pid -> key -> Fraction
        self.unitof = {}                                      # (model, account, key) -> unit
        self.src = {}                                         # (model, account, key, pid) -> how it was made
        self.recon = {}
        self.order = []
        self.findings = []                                    # decision 101: what the run met that leaves a cell empty
        from ulp.log import op
        with op('calc', scenario=self.sc, as_of_tx=tx, workspace=workspace, rules=len(self.defs)) as f:
            self._load()
            self._run()
            f['findings'] = len(self.findings)

    # ---- catalog of rules and contracts in force
    def _defs(self):
        rows = self.s.q("""select definition_id, kind, code, version, body from ul.calc_definitions(%s, %s)""", (self.e.app, self.tx))
        return [dict(id=str(i), kind=k, code=c, version=v, **b) for i, k, c, v, b in rows]

    def _setting(self):
        r = self.s.q("""select actuals_through_period_id, inherits_from_scenario_id, rolling, horizon_periods, start_period_id
                        from ul.scenario_setting where tenant_id = ul.t() and scenario_id = %s and """ + at_tx('', self.tx), (self.sc, *at_tx_args(self.tx)))
        if not r or not r[0][2]:
            return None
        return dict(through=r[0][0], actual=r[0][1], horizon=r[0][3], start=r[0][4])

    def closed(self, pid):
        return bool(self.setting and self.setting['through'] and self.pidx[pid] <= self.pidx[self.setting['through']])

    def key_of(self, r):
        return (r['entity'], r['cp'], r['d1'], r['d2'], r['d3'], r['d4'], r['d5'], r['d6'], r['d7'], r['d8'], r['d9'], r['d10'])

    def value_of(self, amount, unit):
        code, kind, scale = self.cat.unit[unit]
        v = F(amount, 10 ** scale)
        return v / 100 if kind == 'ratio' else v

    def amount_of(self, v, unit):
        code, kind, scale = self.cat.unit[unit]
        return rnd(v * 100 * 10 ** scale) if kind == 'ratio' else rnd(v * 10 ** scale)

    # ---- inputs: claims of the models' own declared accounts
    def _claims(self, scenario, pids, actual):
        """The claims a calculation reads. Like ledger.grid (decision 64), it reads every claim in the caller's tenant and
        entity scope whatever its sensitivity, so a total over position-level pay is complete for any reader; the cells
        at a grain the caller is not cleared for are hidden when read (value and trace), never dropped from the totals."""
        if not pids:
            return []
        # decision 102: raised for this one statement's transaction only, never for the connection
        self.s.q("select set_config('ul.clearance', 'restricted', true)")
        try:
            rows = self._read(scenario, pids, actual)
        finally:
            if self.s.conn.info.transaction_status == psycopg.pq.TransactionStatus.INTRANS:
                self.s.q("select set_config('ul.clearance', %s, true)", (self.clearance or '',))
        return rows

    def _read(self, scenario, pids, actual=False):
        # actuals that replace a forecast are the month's movements in the ledger book: an opening balance, an acquired
        # balance or a GAAP adjustment book is not a month's activity of a plan model
        # decision 122: with a view, claims more sensitive than it are read as at the approved commit (none before one)
        h = None
        if self.view is not None:
            h = self.hidden_tx.setdefault(scenario, self.s.one("select ul.hidden_cut(%s, %s)", (scenario, self.tx)))
        cols_sql = """c.claim_id, c.model_id, c.account_id, c.entity_id, c.counterparty_id, c.d1, c.d2, c.d3, c.d4, c.d5, c.d6, c.d7, c.d8,
                      c.d9, c.d10, c.period_id, c.unit_id, c.amount, c.kind"""
        flt = """c.scenario_id = %s and c.period_id = any(%s)
                 and (not %s or (c.flow_id = %s and (c.book_id is null or ul.member_code(c.book_id) = 'LEDGER')))"""
        args = (scenario, list(pids), actual, self.e.flow.get('F_MVT'))
        rows = self.s.q(f"""select {cols_sql}
                           from ul.claims_at(coalesce(%s, (select max(tx) from ul.commit_log where tenant_id = ul.t())), %s) c
                           where {flt} and (%s::text is null or ul.sensitivity_rank(c.sensitivity) <= ul.sensitivity_rank(%s::text))""",
                        (self.tx, self.ws) + args + (self.view, self.view))
        if h is not None:
            rows += self.s.q(f"""select {cols_sql} from ul.claims_at(%s, null) c
                               where {flt} and ul.sensitivity_rank(c.sensitivity) > ul.sensitivity_rank(%s::text)""", (h,) + args + (self.view,))
        cols = ('id', 'model', 'account', 'entity', 'cp', 'd1', 'd2', 'd3', 'd4', 'd5', 'd6', 'd7', 'd8', 'd9', 'd10', 'pid', 'unit', 'amount', 'kind')
        return [dict(zip(cols, r)) for r in rows]

    def _load(self):
        code = {v: k for k, v in self.cat.account.items()}
        roles = self.cat.roles
        held = defaultdict(set)              # account code -> models that hold it
        for m, accs in roles.items():
            for a in accs:
                held[a].add(m)
        open_p = [p for p in self.plist if not self.closed(p)]
        closed_p = [p for p in self.plist if self.closed(p)]
        self.overrides = {}
        for r in self._claims(self.sc, open_p, False):
            m = self.model_of.get(r['model'])
            a = code.get(r['account'])
            if m not in roles or a not in roles[m] or (self.entities and r['entity'] not in self.entities):
                continue
            k = self.key_of(r)
            if roles[m][a] == 'calc' and r['kind'] == 'override':
                self.overrides[(m, a, k, r['pid'])] = (self.value_of(r['amount'], r['unit']), r['unit'], r['id'])
                continue
            if roles[m][a] != 'input':
                continue                   # a calculated or received account is never typed (the claim trigger refuses it)
            self._add(m, a, k, r['pid'], self.value_of(r['amount'], r['unit']), r['unit'], ('claims', [r['id']]))
        if self.setting and closed_p:
            # actuals replace the forecast: every model reads the actual of each account it holds, whoever wrote it
            for r in self._claims(self.setting['actual'], closed_p, True):
                a = code.get(r['account'])
                if self.entities and r['entity'] not in self.entities:
                    continue
                for m in held.get(a, ()):
                    self._add(m, a, self.key_of(r), r['pid'], self.value_of(r['amount'], r['unit']), r['unit'], ('actual', [r['id']]))
        for (m, a, k, pid), v in self.overlay.items():     # goal seeking: one driver cell set to a trial value
            unit = self.unitof.get((m, a, k)) or self._unit_for(a, k)
            self.cells[(m, a)][pid][k] = v
            self.unitof[(m, a, k)] = unit
            self.src[(m, a, k, pid)] = ('trial', [])

    def _add(self, m, a, k, pid, v, unit, how):
        c = self.cells[(m, a)][pid]
        c[k] = c.get(k, 0) + v
        u0 = self.unitof.setdefault((m, a, k), unit)
        if u0 != unit:
            raise ValueError(f'{a} in {m} has two units at one cell')
        old = self.src.get((m, a, k, pid))
        self.src[(m, a, k, pid)] = (how[0], (old[1] if old and old[0] == how[0] else []) + how[1])

    def _unit_for(self, a, k):
        t = self.cat.atype.get(a) or {}
        if 'MONEY' in t:
            return self.cur.get(k[0], self.e.rep_unit)
        return self.cat.aunit.get(a) or self.cat.unit_by_code.get('EA')

    # ---- order: rules and contracts by what they read and write (model and account), lagged own reads excluded
    def _order(self):
        """Definitions in the order they can run. Decision 120: the rules of one declared loop are one step, so the cycle
        between them is allowed; any other cycle, or one that passes outside the loop, is still refused."""
        writes = {}
        for d in self.defs:
            for t in ([d['compiled']['target']] if d['kind'] == 'rule' else d['compiled']['target']):
                writes.setdefault((t['model'], t['account']), []).append(d['code'])
        node = {d['code']: ('loop:' + d['compiled']['loop']['name'] if d['kind'] == 'rule' and d['compiled'].get('loop') else d['code'])
                for d in self.defs}
        deps = defaultdict(set)
        for d in self.defs:
            deps[node[d['code']]] |= {node[w] for r in d['compiled']['reads'] for w in writes.get((r['model'], r['account']), [])
                                      if w != d['code'] and node[w] != node[d['code']]}
        order, done = [], set()
        while len(done) < len(deps):
            ready = sorted(c for c, ds in deps.items() if c not in done and ds <= done)
            if not ready:
                raise ValueError('rule cycle through ' + ', '.join(sorted(c for c in deps if c not in done)))
            order += ready
            done |= set(ready)
        by = {d['code']: d for d in self.defs}
        groups = defaultdict(list)
        for d in self.defs:
            groups[node[d['code']]].append(d)
        return [groups[c] if c.startswith('loop:') else by[c] for c in order]

    def _run(self):
        self.set_based = []                   # decision 130: the rules worked a column at a time
        self.kernel_rules = []                # decision 157: the rules the one kernel worked
        self.steps = self._order()
        self.step_findings = []
        for d in self.steps:
            self.order += [x['code'] for x in d] if isinstance(d, list) else [d['code']]
            self.step_findings.append(self._step(d))

    def _step(self, d):
        """Run one step (a rule, a contract or a declared loop) and return the findings it met."""
        n0 = len(self.findings)
        if isinstance(d, list):
            self._solve(d)
        elif d['kind'] == 'rule':
            self._rule(d)
        else:
            self._contract(d)
        return self.findings[n0:]

    # ---- decision 129: a change recalculates only what reads it
    DERIVED = ('rule', 'override', 'contract')

    @staticmethod
    def _step_io(d):
        ds = d if isinstance(d, list) else [d]
        reads, writes = set(), set()
        for x in ds:
            c = x['compiled']
            reads |= {(r['model'], r['account']) for r in c['reads']}
            writes |= {(t['model'], t['account']) for t in ([c['target']] if x['kind'] == 'rule' else c['target'])}
        return reads, writes

    def recalc(self, changes):
        """Apply changes to input cells and recalculate in place only the steps downstream of them, in the run's order.
        changes: {(model, account, key, period_id): value (a Fraction in the account's unit) or None to remove}; only
        input accounts can change. A step is rerun when it reads an account a change or an earlier rerun step wrote, and
        so is every other step writing an account a rerun step writes (a received account can have several contracts).
        Each rerun step starts from its targets' state before the run (claims and actuals kept, everything a rule,
        override or contract made cleared), so the result is the full calculation's, cell for cell; the steps no change
        reaches are not run. Returns the steps rerun and kept."""
        roles = self.cat.roles
        dirty = set()
        for (m, a, k, pid), v in changes.items():
            if roles.get(m, {}).get(a) != 'input':
                raise ValueError(f'{a} in {m} is not an input account; only inputs change')
            if self.closed(pid):
                raise ValueError(f'{a} in {m}: period {pid} is closed, its actuals stand')
            cell = self.cells[(m, a)][pid]
            if v is None:
                cell.pop(k, None)
                self.src.pop((m, a, k, pid), None)
            else:
                cell[k] = v
                self.unitof.setdefault((m, a, k), self._unit_for(a, k))
                self.src[(m, a, k, pid)] = ('change', [])
            dirty.add((m, a))
        io = [self._step_io(d) for d in self.steps]
        rerun = set()
        grew = True
        while grew:
            grew = False
            hot = set(dirty)
            for i, (r, w) in enumerate(io):
                if i in rerun or r & hot:
                    if i not in rerun:
                        rerun.add(i)
                        grew = True
                    hot |= w
            for i, (r, w) in enumerate(io):
                if i not in rerun and any(w & io[j][1] for j in rerun):
                    rerun.add(i)
                    grew = True
            dirty = hot
        for i in sorted(rerun):
            for ma in io[i][1]:
                for pid, keys in self.cells.get(ma, {}).items():
                    for k in [k for k in keys if (self.src.get((ma[0], ma[1], k, pid)) or ('',))[0] in self.DERIVED]:
                        del keys[k]
                        del self.src[(ma[0], ma[1], k, pid)]
        for i in sorted(rerun):
            self.findings = []
            self.step_findings[i] = self._step(self.steps[i])
        self.findings = [f for fs in self.step_findings for f in fs]
        code = lambda d: [x['code'] for x in d] if isinstance(d, list) else [d['code']]
        return dict(rerun=[c for i in sorted(rerun) for c in code(self.steps[i])],
                    kept=[c for i in range(len(self.steps)) if i not in rerun for c in code(self.steps[i])])

    # ---- decision 119: a declared loop, solved to the cent
    MAX_LOOP = 200

    def _solve(self, group):
        """Rules that read each other in the same month (interest on average debt, a draw that keeps minimum cash, the
        debt the draw makes) are declared as one loop, and one of them is marked solved. For each month in time order and
        each cell: start the solved account at 0, run the other rules of the loop in their order, run the solved rule,
        and repeat until its value, rounded to its unit, comes back unchanged. A loop that does not settle within 200
        rounds, or runs away, is refused. Each rule's value is rounded once where it is made, as everywhere else."""
        name = group[0]['compiled']['loop']['name']
        solved = [d for d in group if d['compiled']['loop']['solved']]
        if len(solved) != 1:
            raise ValueError(f'loop {name}: exactly one of its rules is marked solved, found {len(solved)}')
        models = {d['compiled']['target']['model'] for d in group}
        if len(models) != 1:
            raise ValueError(f'loop {name}: its rules calculate accounts of one model, found {", ".join(sorted(models))}')
        sd = solved[0]
        m = sd['compiled']['target']['model']
        others = [d for d in group if d is not sd]
        tgt = {d['code']: d['compiled']['target']['account'] for d in group}
        writer = {tgt[d['code']]: d['code'] for d in others}
        # within the month: a read of an earlier month (prior, ytd) is already final, so it orders nothing
        def same_month(r):                    # decision 125: a spec reading only earlier periods orders nothing either
            if r[3] > 0 or r[4]:
                return False
            sp = r[5] if len(r) > 5 else None
            return not (sp and ((sp['p'] == 'range' and sp['b'] < 0) or (sp['p'] == 'year' and sp['n'] < 0)))
        dep = {d['code']: {writer[r[1]] for r in self._refs(d['compiled']['expr']) if same_month(r)
                           and r[1] in writer and writer[r[1]] != d['code']} for d in others}
        seq, done = [], set()
        while len(done) < len(dep):
            ready = sorted(c for c, ds in dep.items() if c not in done and ds <= done)
            if not ready:
                raise ValueError(f'loop {name}: {", ".join(sorted(set(dep) - done))} form a cycle that does not pass through '
                                 f'the solved rule {sd["code"]}')
            seq += ready
            done |= set(ready)
        by = {d['code']: d for d in group}
        steps = [by[c] for c in seq] + [sd]
        drive = defaultdict(set)
        for d in group:
            for pid, keys in self._drive(d['compiled']['expr'], m).items():
                drive[pid] |= keys
        for d in group:
            self.cells[(m, tgt[d['code']])]          # every account of the loop has its table, even one with no cell yet
        s_acc = tgt[sd['code']]

        def put(d, k, pid, v, unit):
            a = tgt[d['code']]
            if v is None:
                self.cells[(m, a)][pid].pop(k, None)
                return None
            v = self.value_of(self.amount_of(v, unit), unit)
            self.cells[(m, a)][pid][k] = v
            self.unitof[(m, a, k)] = unit
            self.src[(m, a, k, pid)] = ('rule', [d['code'], d['version']])
            return v

        for pid in sorted(drive, key=self.pidx.get):
            if self.closed(pid):
                continue
            for k in sorted(drive[pid], key=repr):
                ov = {d['code']: self.overrides.get((m, tgt[d['code']], k, pid)) for d in group}
                units = {d['code']: self._unit_for(tgt[d['code']], k) for d in group}

                def run(d):
                    self._alloc = {}              # Decision 127: a split inside a loop is worked again each round
                    self._target = (m, tgt[d['code']])
                    o = ov[d['code']]
                    if o:
                        self.cells[(m, tgt[d['code']])][pid][k] = o[0]
                        self.unitof[(m, tgt[d['code']], k)] = o[1]
                        self.src[(m, tgt[d['code']], k, pid)] = ('override', [o[2]])
                        return o[0]
                    return put(d, k, pid, self.ev(d['compiled']['expr'], m, k, pid), units[d['code']])

                x = run(sd) if ov[sd['code']] else put(sd, k, pid, F(0), units[sd['code']])
                for n in range(self.MAX_LOOP):
                    for d in steps[:-1]:
                        run(d)
                    if ov[sd['code']]:
                        break
                    y = self.ev(sd['compiled']['expr'], m, k, pid)
                    if y is None:
                        put(sd, k, pid, None, units[sd['code']])
                        break
                    y = self.value_of(self.amount_of(y, units[sd['code']]), units[sd['code']])
                    if y == x:
                        break
                    if abs(y) > 10 ** 24:
                        raise ValueError(f'loop {name} runs away at {s_acc}, {self._cell_text(k)}, period {pid}')
                    x = put(sd, k, pid, y, units[sd['code']])
                else:
                    raise ValueError(f'loop {name} does not settle at {s_acc}, {self._cell_text(k)}, period {pid}, '
                                     f'after {self.MAX_LOOP} rounds')

    def _drive(self, x, m):
        """The cells a rule calculates: wherever an unqualified account it reads has a value, in the periods that read it
        (decision 125: a period qualifier or a time function around the reference decides which periods those are) and
        at the cell an aggregation around it lands in (decision 126: over a dimension drops it, to a link type names the
        parent)."""
        drive = defaultdict(set)
        for ref, pchain, kchain in self._refs_ctx(x, (), ()):
            if ref[2]:
                continue
            cells = self.cells.get((m, ref[1]), {})
            if not cells:
                continue
            spec = ref[5] if len(ref) > 5 else None
            for p in self.plist:
                ps = [p]
                for f in pchain:
                    ps = {q for pp in ps for q in f(pp)}
                for pp in ps:
                    for q in self._ref_periods(ref[3], ref[4], spec, pp):
                        if q not in cells:
                            continue
                        keys = set(cells[q])
                        for g in reversed(kchain):
                            keys = {t for kk in keys for t in g(kk, p)}
                        drive[p] |= keys
        return drive

    def _refs_ctx(self, x, pchain, kchain):
        """Each reference with the period transforms of the time functions around it (outermost first) and the key
        transforms of the aggregations around it."""
        if x[0] == 'ref':
            yield x, pchain, kchain
            return
        if x[0] == 'call' and x[1] in self.TIME_FNS:
            pchain = pchain + (self._time_window(x[1], x[3]),)
        if x[0] == 'agg' and x[1] == 'allocate':
            # the parts land where the driver is, so only the driver drives, at its own cells; the total is read at
            # the parent cell and drives nothing
            yield from self._refs_ctx(x[2][1], pchain, kchain)
            return
        if x[0] == 'agg':
            kchain = kchain + (self._agg_key(x[3], x[4]),)
        for y in x[1:]:
            if isinstance(y, (list, tuple)) and y and isinstance(y[0], str):
                yield from self._refs_ctx(y, pchain, kchain)
            elif isinstance(y, (list, tuple)):
                for z in y:
                    if isinstance(z, (list, tuple)) and z and isinstance(z[0], str):
                        yield from self._refs_ctx(z, pchain, kchain)

    def _agg_key(self, idx, lt):
        def g(kk, p):
            if kk[idx] is None:
                return []
            if lt is None:
                return [tuple(None if j == idx else kk[j] for j in range(len(kk)))]
            return [tuple(t if j == idx else kk[j] for j in range(len(kk))) for t, _ in self.links_at(p)[lt].get(kk[idx], [])]
        return g

    # ---- decision 126: lookups through links, aggregation over a dimension
    def _key_for(self, ref_q, k, pid, m):
        """The cell a qualified reference reads: members set, dropped (none), or looked up through a link
        from the cell being calculated. None when a lookup finds nothing (the read is then missing)."""
        nk = list(k)
        for i in range(len(k)):
            qi = ref_q.get(str(i), k)
            if qi is k:
                continue
            if isinstance(qi, dict):
                src = k[qi['frm']]
                if src is None:
                    return None
                tos = self.links_at(pid)[qi['via']].get(src, [])
                if len(tos) != 1:
                    if tos:
                        self.findings.append(dict(kind='ambiguous_lookup', link_type=qi['via'], member=src, model=m, period=pid))
                    return None
                nk[i] = tos[0][0]
            else:
                nk[i] = qi
        return tuple(nk)

    def _agg(self, x, m, k, pid, trace):
        fn, args, idx, lt = x[1], x[2], x[3], x[4]
        members = set()
        for r in self._refs(args[0]):
            if str(idx) in r[2]:
                continue
            cells = self.cells.get((m, r[1]), {})
            spec = r[5] if len(r) > 5 else None
            for q in self._ref_periods(r[3], r[4], spec, pid):
                for kk in cells.get(q, {}):
                    if kk[idx] is not None and all(kk[j] == k[j] for j in range(len(k)) if j != idx and str(j) not in r[2]):
                        members.add(kk[idx])
        if lt is not None:
            if k[idx] is None:
                return None
            members = {c for c in members if any(t == k[idx] for t, _ in self.links_at(pid)[lt].get(c, []))}
        vals = []
        for c in sorted(members, key=lambda v: (self.e.code.get(v, ''), v) if hasattr(self.e, 'code') else v):
            kc = tuple(c if j == idx else k[j] for j in range(len(k)))
            v = self.ev(args[0], m, kc, pid, trace)
            w = self.ev(args[1], m, kc, pid, trace) if fn == 'wavg' else None
            if v is not None and (fn != 'wavg' or w is not None):
                vals.append((v, w))
        if not vals:
            return None
        xs = [v for v, _ in vals]
        if fn == 'sum':
            return sum(xs)
        if fn == 'avg':
            return sum(xs) / len(xs)
        if fn == 'count':
            return F(len(xs))
        if fn == 'min':
            return min(xs)
        if fn == 'max':
            return max(xs)
        sw = sum(w for _, w in vals)
        return None if sw == 0 else sum(v * w for v, w in vals) / sw

    # ---- decision 125: the calendar as the rules see it
    TIME_FNS = ('cumulate', 'decumulate', 'movingsum', 'movingavg', 'npv', 'irr')

    def _cal(self):
        if getattr(self, 'fyp', None) is not None:
            return
        self.fyp = defaultdict(list)                      # fiscal year -> its periods in order
        self.pdays = {}
        for p in self.e.periods:
            self.fyp[p[2]].append(p[0])
            self.pdays[p[0]] = (p[5] - p[4]).days + 1
        self.ppos = {pid: i for fy, ps in self.fyp.items() for i, pid in enumerate(ps)}
        # quarters by date (a 13-period calendar has none: qtd and htd are then missing, with a finding)
        qs = self.s.q("select fiscal_year, starts, ends from ul.period where tenant_id = ul.t() and grain = 'quarter' order by starts")
        qn = defaultdict(int)
        self.pq = {}
        for fy, st, en in qs:
            for p in self.e.periods:
                if p[2] == fy and st <= p[4] <= en:
                    self.pq[p[0]] = qn[fy]
            qn[fy] += 1

    def _time_window(self, fn, n):
        def f(p):
            i = self.pidx[p]
            if fn == 'cumulate':
                return self.plist[:i + 1]
            if fn == 'decumulate':
                return self.plist[max(i - 1, 0):i + 1]
            if fn in ('npv', 'irr'):                    # this period and the next n - 1
                return self.plist[i:i + n]
            return self.plist[max(i - n + 1, 0):i + 1]
        return f

    def _ref_periods(self, shift, ytd, spec, pid):
        """The periods one reference reads for the cell at period pid. Empty when a period it needs is outside the
        calendar (so a trailing twelve months at the calendar's start is missing, not a part-year sum)."""
        i = self.pidx[pid] - shift
        if i < 0 or i >= len(self.plist):
            return []
        p2 = self.plist[i]
        if ytd:
            fy = self.pfy[p2]
            return [p for p in self.plist[:i + 1] if self.pfy[p] == fy]
        if not spec:
            return [p2]
        self._cal()
        k, fy = spec['p'], self.pfy[p2]
        if k == 'range':
            lo, hi = i + spec['a'], i + spec['b']
            return [] if lo < 0 or hi >= len(self.plist) else self.plist[lo:hi + 1]
        if k == 'ttm':
            n = len(self.fyp[fy])
            return [] if i - n + 1 < 0 else self.plist[i - n + 1:i + 1]
        if k in ('qtd', 'htd'):
            if p2 not in self.pq:
                self.findings.append(dict(kind='no_quarters', spec=k, period=p2))
                return []
            same = (lambda p: self.pq.get(p) == self.pq[p2]) if k == 'qtd' else (lambda p: self.pq.get(p, -9) // 2 == self.pq[p2] // 2)
            return [p for p in self.fyp[fy] if same(p) and self.pidx[p] <= i]
        if k == 'first':
            return [self.fyp[fy][0]]
        if k == 'last':
            return [self.fyp[fy][-1]]
        if k == 'year':
            ps = self.fyp.get(fy + spec['n'])
            pos = self.ppos[p2]
            return [ps[pos]] if ps and pos < len(ps) else []
        raise ValueError(f'unknown period qualifier {k}')

    # ---- one rule over every cell it drives
    def get(self, m, a, k, pid, ref=None):
        q, shift, ytd = (ref[2], ref[3], ref[4]) if ref else ({}, 0, False)
        spec = ref[5] if ref and len(ref) > 5 else None
        if q:
            k2 = self._key_for(q, k, pid, m)
            if k2 is None:
                return None, k, []
            k = k2
        ps = self._ref_periods(shift, ytd, spec, pid)
        c = self.cells.get((m, a))
        if not c or not ps:
            return None, k, []
        if ytd or (spec and spec['p'] in ('range', 'ttm', 'qtd', 'htd')):     # several periods: their sum, missing if none
            vals = [(p, c[p][k]) for p in ps if k in c.get(p, {})]
            return (sum(v for _, v in vals) if vals else None), k, [p for p, _ in vals]
        v = c.get(ps[0], {}).get(k)
        return v, k, ps[:1]

    def ev(self, x, m, k, pid, trace=None):
        t = x[0]
        if t == 'num':
            return F(x[1][0], x[1][1])
        if t == 'ref':
            v, k2, ps = self.get(m, x[1], k, pid, x)
            if trace is not None:
                trace.append(dict(account=x[1], model=m, cell=k2, periods=ps, value=v))
            return v
        if t == 'neg':
            v = self.ev(x[1], m, k, pid, trace)
            return None if v is None else -v
        if t == 'round':
            v = self.ev(x[1], m, k, pid, trace)
            return None if v is None else F(rnd(v * 10 ** x[2]), 10 ** x[2])
        if t in ('min', 'max'):
            vs = [self.ev(a, m, k, pid, trace) for a in x[1]]
            vs = [v for v in vs if v is not None]
            return (min if t == 'min' else max)(vs) if vs else None
        # Decision 124: logic (three-valued: true, false, missing) and the maths functions
        if t == 'missing':
            return None
        if t == 'if':
            c = self.ev(x[1], m, k, pid, trace)
            if c is None:
                return None
            return self.ev(x[2] if c else x[3], m, k, pid, trace)
        if t == 'not':
            c = self.ev(x[1], m, k, pid, trace)
            return None if c is None else not c
        if t == 'and':
            a = self.ev(x[1], m, k, pid, trace)
            if a is False:
                return False
            b = self.ev(x[2], m, k, pid, trace)
            return False if b is False else (None if a is None or b is None else True)
        if t == 'or':
            a = self.ev(x[1], m, k, pid, trace)
            if a is True:
                return True
            b = self.ev(x[2], m, k, pid, trace)
            return True if b is True else (None if a is None or b is None else False)
        if t == 'ismissing':
            return (self.ev(x[1], m, k, pid, trace) is None) != bool(x[2])
        if t == 'cmp':
            a, b = self.ev(x[2], m, k, pid, trace), self.ev(x[3], m, k, pid, trace)
            if a is None or b is None:
                return None
            return {'=': a == b, '<>': a != b, '<': a < b, '<=': a <= b, '>': a > b, '>=': a >= b}[x[1]]
        if t == 'call':
            return self._call(x, m, k, pid, trace)
        if t == 'agg':
            return self._allocate(x, m, k, pid, trace) if x[1] == 'allocate' else self._agg(x, m, k, pid, trace)
        a, b = self.ev(x[1], m, k, pid, trace), self.ev(x[2], m, k, pid, trace)
        if t in '+-':
            if a is None and b is None:
                return None
            a, b = a or 0, b or 0
            return a + b if t == '+' else a - b
        if a is None or b is None:
            return None
        if t == '*':
            return a * b
        if b == 0:                            # decision 101: still an empty cell, but recorded, never silent
            self.findings.append(dict(kind='division_by_zero', model=m, cell=k, period=pid))
            return None
        return a / b

    def _call(self, x, m, k, pid, trace):
        """Decision 124: the maths functions. Every result is an exact fraction; sqrt, exp and ln are worked in decimal at
        40 digits and kept as the exact fraction of that decimal, so the same inputs always give the same cell."""
        fn, args, extra = x[1], x[2], x[3]
        if fn in ('days', 'days_in_year', 'period_index', 'is_actual'):      # decision 125: about the period itself
            self._cal()
            if fn == 'is_actual':
                return self.closed(pid)
            if fn == 'days':
                return F(self.pdays[pid])
            if fn == 'days_in_year':
                return F(sum(self.pdays[p] for p in self.fyp[self.pfy[pid]]))
            return F(self.ppos[pid] + 1)
        if fn in ('npv', 'irr'):
            i = self.pidx[pid]
            if i + extra > len(self.plist):
                return None                       # the window runs past the calendar
            ps = self.plist[i:i + extra]
            flows = [self.ev(args[-1], m, k, p, trace) for p in ps]
            if all(v is None for v in flows):
                return None
            flows = [v or 0 for v in flows]       # a period with no flow contributes nothing
            if fn == 'npv':
                r = self.ev(args[0], m, k, pid, trace)
                if r is None or r == -1:
                    return None
                return sum(v / (1 + r) ** (j + 1) for j, v in enumerate(flows))
            return self._irr(flows, m, k, pid)
        if fn in FIN:
            return self._fin(fn, [self.ev(a, m, k, pid, trace) for a in args], m, k, pid)
        if fn in self.TIME_FNS:
            i = self.pidx[pid]
            if fn == 'decumulate':
                a = self.ev(args[0], m, k, pid, trace)
                b = self.ev(args[0], m, k, self.plist[i - 1], trace) if i > 0 else None
                return None if a is None and b is None else (a or 0) - (b or 0)
            if fn in ('movingsum', 'movingavg') and i - extra + 1 < 0:
                return None                       # the window starts before the calendar: missing, not a part sum
            ps = self._time_window(fn, extra)(pid)
            vs = [v for v in (self.ev(args[0], m, k, p, trace) for p in ps) if v is not None]
            if not vs:
                return None
            return sum(vs) / len(vs) if fn == 'movingavg' else sum(vs)
        if fn == 'ifmissing':
            v = self.ev(args[0], m, k, pid, trace)
            return v if v is not None else self.ev(args[1], m, k, pid, trace)
        vs = [self.ev(a, m, k, pid, trace) for a in args]
        if any(v is None for v in vs):
            return None
        v = vs[0]
        if fn == 'abs':
            return abs(v)
        if fn == 'sign':
            return F((v > 0) - (v < 0))
        if fn in ('floor', 'ceiling', 'roundup', 'rounddown'):
            q = v * 10 ** extra
            n, d = q.numerator, q.denominator
            lo = n // d                       # floor
            if fn == 'floor' or q == lo:
                r = lo
            elif fn == 'ceiling':
                r = lo + 1
            elif fn == 'roundup':             # away from zero
                r = lo + 1 if q > 0 else lo
            else:                             # rounddown: towards zero
                r = lo if q > 0 else lo + 1
            return F(r, 10 ** extra)
        if fn == 'divide':
            return None if vs[1] == 0 else v / vs[1]
        if fn == 'mod':
            if vs[1] == 0:
                self.findings.append(dict(kind='division_by_zero', model=m, cell=k, period=pid))
                return None
            return v % vs[1]                  # the sign of the divisor, as in a spreadsheet
        if fn == 'power':
            if v == 0 and extra < 0:
                self.findings.append(dict(kind='division_by_zero', model=m, cell=k, period=pid))
                return None
            return v ** extra
        from decimal import localcontext
        with localcontext() as ctx:
            ctx.prec = 40
            dv = Decimal(v.numerator) / Decimal(v.denominator)
            if fn == 'sqrt':
                if v < 0:
                    self.findings.append(dict(kind='out_of_domain', function=fn, model=m, cell=k, period=pid))
                    return None
                return F(dv.sqrt())
            if fn == 'ln':
                if v <= 0:
                    self.findings.append(dict(kind='out_of_domain', function=fn, model=m, cell=k, period=pid))
                    return None
                return F(dv.ln())
            if fn == 'exp':
                if v > 700:
                    self.findings.append(dict(kind='out_of_domain', function=fn, model=m, cell=k, period=pid))
                    return None
                return F(dv.exp())
        raise ValueError(f'unknown function {fn}')

    def _fin(self, fn, v, m, k, pid):
        """Decision 127: the spreadsheet's annuity functions with its sign convention (money paid out is negative), in
        exact fractions. The number of periods must come out whole; a payment due at the period's end (type 0)."""
        if any(x is None for x in v[:3 if fn in ('pmt', 'pv') else 4]):
            return None
        r = v[0]
        def whole(x):
            return x.denominator == 1 and x >= 0
        if fn in ('pmt', 'pv'):
            n, a, fvv = v[1], v[2], (v[3] if len(v) > 3 and v[3] is not None else F(0))
        elif fn == 'fv':
            n, a, pvv = v[1], v[2], v[3]
        else:
            per, n, pvv = v[1], v[2], v[3]
            if not whole(per) or not 1 <= per <= n:
                self.findings.append(dict(kind='out_of_domain', function=fn, model=m, cell=k, period=pid))
                return None
        if not whole(n) or n == 0:
            self.findings.append(dict(kind='out_of_domain', function=fn, model=m, cell=k, period=pid))
            return None
        n = int(n)
        g = (1 + r) ** n
        def pmt_(r, n, pvv, fvv=F(0)):
            if r == 0:
                return -(pvv + fvv) / n
            gg = (1 + r) ** n
            return -(r * (pvv * gg + fvv)) / (gg - 1)
        def fv_(r, n, p, pvv):
            if r == 0:
                return -(pvv + p * n)
            gg = (1 + r) ** n
            return -(pvv * gg + p * (gg - 1) / r)
        if fn == 'pmt':
            return pmt_(r, n, a, fvv)
        if fn == 'pv':
            return -(fvv + a * n) if r == 0 else -(fvv + a * (g - 1) / r) / g
        if fn == 'fv':
            return fv_(r, n, a, pvv)
        p = pmt_(r, n, pvv)
        ip = fv_(r, int(per) - 1, p, pvv) * r
        return ip if fn == 'ipmt' else p - ip

    def _irr(self, flows, m, k, pid):
        """Decision 127: the rate at which the flows' present value is zero, by bisection in exact fractions to 1e-12, then
        kept as that exact fraction. Missing (with a finding) when the flows do not change sign or no root is in -99% to
        1000% a period."""
        def npv0(r):
            return sum(v / (1 + r) ** j for j, v in enumerate(flows))
        lo, hi = F(-99, 100), F(10)
        flo, fhi = npv0(lo), npv0(hi)
        if flo == 0:
            return lo
        if fhi == 0:
            return hi
        if (flo > 0) == (fhi > 0):
            self.findings.append(dict(kind='no_irr', model=m, cell=k, period=pid))
            return None
        while hi - lo > F(1, 10 ** 12):
            mid = (lo + hi) / 2
            mid = F(round(mid * 10 ** 14), 10 ** 14)          # keep the fractions short; the step stays far finer than 1e-12
            fm = npv0(mid)
            if fm == 0:
                return mid
            if (fm > 0) == (flo > 0):
                lo, flo = mid, fm
            else:
                hi = mid
        return F(round((lo + hi) / 2 * 10 ** 12), 10 ** 12)

    def _allocate(self, x, m, k, pid, trace):
        """Decision 127: allocate(total, driver, over Dim [to link_type]). The total is read at the cell with the dimension
        dropped (or at the parent the link names) and split over the members that have a driver, in the target account's
        minor units with the one rounding rule, so the parts always add up to the total."""
        args, idx, lt = x[2], x[3], x[4]
        c0 = k[idx]
        if c0 is None:
            return None
        if lt is None:
            kp = tuple(None if j == idx else k[j] for j in range(len(k)))
        else:
            ups = self.links_at(pid)[lt].get(c0, [])
            if len(ups) != 1:
                return None
            kp = tuple(ups[0][0] if j == idx else k[j] for j in range(len(k)))
        key = (id(x), m, kp, pid)
        if not hasattr(self, '_alloc'):
            self._alloc = {}
        if key not in self._alloc:
            total = self.ev(args[0], m, kp, pid, trace)
            share = {}
            if total is not None:
                members = set()
                for r in self._refs(args[1]):
                    if str(idx) in r[2]:
                        continue
                    spec = r[5] if len(r) > 5 else None
                    for q in self._ref_periods(r[3], r[4], spec, pid):
                        for kk in self.cells.get((m, r[1]), {}).get(q, {}):
                            if kk[idx] is not None and all(kk[j] == k[j] for j in range(len(k)) if j != idx and str(j) not in r[2]):
                                members.add(kk[idx])
                if lt is not None:
                    members = {c for c in members if any(t == kp[idx] for t, _ in self.links_at(pid)[lt].get(c, []))}
                code = getattr(self.e, 'code', {})
                drv = []
                for c in sorted(members, key=lambda v: (str(code.get(v, '')), v)):
                    w = self.ev(args[1], m, tuple(c if j == idx else k[j] for j in range(len(k))), pid, trace)
                    if w is not None and w != 0:
                        drv.append((c, w))
                sw = sum(w for _, w in drv)
                if drv and sw != 0:
                    tgt = getattr(self, '_target', (m, None))[1]
                    unit = self._unit_for(tgt, k) if tgt else None
                    if unit is not None:
                        ucode, kind, scale = self.cat.unit[unit]
                        mult = F(100 * 10 ** scale) if kind == 'ratio' else F(10 ** scale)
                    else:
                        mult = F(1)
                    parts = split_exact([total * mult * w / sw for _, w in drv], [str(code.get(c, c)) for c, _ in drv])
                    share = {c: F(p) / mult for (c, _), p in zip(drv, parts)}
                else:
                    self.findings.append(dict(kind='allocation_no_driver', model=m, cell=kp, period=pid))
            self._alloc[key] = share
        return self._alloc[key].get(c0)

    def _refs(self, x):
        """Every account reference in a compiled expression, whatever its nodes (they may come back from the database
        as lists): a node is a sequence whose first item is its kind."""
        if x[0] == 'ref':
            return [x]
        out = []
        for y in x[1:]:
            if isinstance(y, (list, tuple)) and y and isinstance(y[0], str):
                out += self._refs(y)
            elif isinstance(y, (list, tuple)):
                for z in y:
                    if isinstance(z, (list, tuple)) and z and isinstance(z[0], str):
                        out += self._refs(z)
        return out

    def _rule(self, d):
        c = d['compiled']
        m, tgt, x = c['target']['model'], c['target']['account'], c['expr']
        drive = self._drive(x, m)             # pid -> keys
        self._target = (m, tgt)               # Decision 127: allocate splits in the target account's minor units
        self._alloc = {}
        if self.SET_BASED and _linear(x) and self._rule_columns(d, m, tgt, x, drive):
            self.set_based.append(d['code'])
            return
        if self.SET_BASED:
            # decision 157 (R0, first part): every other rule is worked by the one kernel, a period at a time over all
            # the cells it drives; Calc.ev stays as the oracle the tests compare it with (SET_BASED off)
            self._rule_kernel(d, m, tgt, x, drive)
            self.kernel_rules.append(d['code'])
            return
        out = self.cells[(m, tgt)]
        for pid in sorted(drive, key=self.pidx.get):          # in time order: a rule may read its own earlier months
            if self.closed(pid):
                continue
            for k in drive[pid]:
                ov = self.overrides.get((m, tgt, k, pid))
                unit = self._unit_for(tgt, k)
                if ov:
                    out[pid][k] = ov[0]
                    self.unitof[(m, tgt, k)] = ov[1]
                    self.src[(m, tgt, k, pid)] = ('override', [ov[2]])
                    continue
                v = self.ev(x, m, k, pid)
                if v is None:
                    continue
                out[pid][k] = self.value_of(self.amount_of(v, unit), unit)    # rounded once, where it is made
                self.unitof[(m, tgt, k)] = unit
                self.src[(m, tgt, k, pid)] = ('rule', [d['code'], d['version']])

    # ---- decision 157 (R0, first part): the one kernel
    def _rule_kernel(self, d, m, tgt, x, drive):
        """Work a rule a period at a time over every cell it drives: each node is a column of exact rationals (Python
        integers over a positive denominator) with a missing mask, or a column of conditions (true, false, missing).
        The language's meaning of missing, three-valued logic and short-circuits are kept by an active mask, so a
        branch or a right-hand side a cell does not evaluate is not read for it (and records no finding). Plain
        references read their column at once; a reference through a qualifier, a function call and an aggregation are
        read cell by cell through Calc.ev, the same reads the oracle makes. The target rounds half-even once."""
        out = self.cells[(m, tgt)]
        for pid in sorted(drive, key=self.pidx.get):          # in time order: a rule may read its own earlier months
            if self.closed(pid):
                continue
            keys = list(drive[pid])
            act = []
            for k in keys:
                ov = self.overrides.get((m, tgt, k, pid))
                if ov:
                    out[pid][k] = ov[0]
                    self.unitof[(m, tgt, k)] = ov[1]
                    self.src[(m, tgt, k, pid)] = ('override', [ov[2]])
                act.append(not ov)
            if not any(act):
                continue
            r = self._kn(x, m, pid, keys, act)
            vals = self._kn_values(r, len(keys))
            for i, k in enumerate(keys):
                if not act[i] or vals[i] is None:
                    continue
                v = vals[i]
                unit = self._unit_for(tgt, k)
                out[pid][k] = self.value_of(self.amount_of(v, unit), unit)    # rounded once, where it is made
                self.unitof[(m, tgt, k)] = unit
                self.src[(m, tgt, k, pid)] = ('rule', [d['code'], d['version']])

    @staticmethod
    def _kn_values(r, n):
        """A node's column as Python values (Fraction, bool or None), as Calc.ev would give them."""
        if r[0] == 'n':
            _, num, den, mask = r
            return [F(num[i], den[i]) if mask[i] else None for i in range(n)]
        _, val, mask = r
        return [bool(val[i]) if mask[i] else None for i in range(n)]

    @staticmethod
    def _kn_from(vals):
        """A column from Python values: numbers, or conditions when every value present is true or false."""
        import numpy as np
        n = len(vals)
        mask = np.array([v is not None for v in vals], bool)
        if any(isinstance(v, bool) for v in vals if v is not None) and all(isinstance(v, bool) for v in vals if v is not None):
            return ('b', np.array([bool(v) if v is not None else False for v in vals], bool), mask)
        num = np.empty(n, object); den = np.empty(n, object)
        for i, v in enumerate(vals):
            if v is None:
                num[i], den[i] = 0, 1
            else:
                fv = F(v)
                num[i], den[i] = fv.numerator, fv.denominator
        return ('n', num, den, mask)

    def _kn_cells(self, x, m, pid, keys, act):
        """A node read cell by cell through the oracle's evaluator, for the active cells only."""
        return self._kn_from([self.ev(x, m, k, pid) if a else None for k, a in zip(keys, act)])

    def _kn(self, x, m, pid, keys, act):
        import numpy as np
        n, t = len(keys), x[0]
        act = np.asarray(act, bool)
        if t == 'num':
            return ('n', np.full(n, x[1][0], object), np.full(n, x[1][1], object), np.ones(n, bool))
        if t == 'missing':
            return ('n', np.zeros(n, object), np.ones(n, object), np.zeros(n, bool))
        if t == 'ref':
            spec = x[5] if len(x) > 5 else None
            if x[2] or (spec and spec['p'] in ('qtd', 'htd')):
                return self._kn_cells(x, m, pid, keys, act)      # a qualifier moves the cell, and a quarter read may record a finding
            ps = self._ref_periods(x[3], x[4], spec, pid)
            c = self.cells.get((m, x[1]))
            if not c or not ps:
                return ('n', np.zeros(n, object), np.ones(n, object), np.zeros(n, bool))
            several = x[4] or (spec and spec['p'] in ('range', 'ttm'))
            vals = []
            for k, a in zip(keys, act):
                if not a:
                    vals.append(None)
                elif several:
                    got = [c[p][k] for p in ps if k in c.get(p, {})]
                    vals.append(sum(got) if got else None)
                else:
                    vals.append(c.get(ps[0], {}).get(k))
            return self._kn_from(vals)
        if t in ('call', 'agg'):
            return self._kn_cells(x, m, pid, keys, act)
        if t == 'neg':
            a = self._kn(x[1], m, pid, keys, act)
            if a[0] != 'n':
                return self._kn_cells(x, m, pid, keys, act)
            return ('n', -a[1], a[2], a[3])
        if t == 'round':
            a = self._kn(x[1], m, pid, keys, act)
            if a[0] != 'n':
                return self._kn_cells(x, m, pid, keys, act)
            sc = 10 ** x[2]
            num = np.array([rnd(F(a[1][i] * sc, a[2][i])) if a[3][i] else 0 for i in range(n)], object)
            return ('n', num, np.full(n, sc, object), a[3])
        if t in ('min', 'max'):
            cols = [self._kn(y, m, pid, keys, act) for y in x[1]]
            if any(c_[0] != 'n' for c_ in cols):
                return self._kn_cells(x, m, pid, keys, act)
            vals = []
            for i in range(n):
                vs = [F(c_[1][i], c_[2][i]) for c_ in cols if c_[3][i]]
                vals.append((min if t == 'min' else max)(vs) if vs else None)
            return self._kn_from(vals)
        if t == 'if':
            c = self._kn(x[1], m, pid, keys, act)
            if c[0] != 'b':
                return self._kn_cells(x, m, pid, keys, act)
            on = act & c[2]
            a = self._kn(x[2], m, pid, keys, on & c[1])
            b = self._kn(x[3], m, pid, keys, on & ~c[1])
            if a[0] != b[0]:
                return self._kn_cells(x, m, pid, keys, act)
            pick = c[1]
            if a[0] == 'n':
                return ('n', np.where(pick, a[1], b[1]), np.where(pick, a[2], b[2]), c[2] & np.where(pick, a[3], b[3]))
            return ('b', np.where(pick, a[1], b[1]), c[2] & np.where(pick, a[2], b[2]))
        if t == 'not':
            a = self._kn(x[1], m, pid, keys, act)
            if a[0] != 'b':
                return self._kn_cells(x, m, pid, keys, act)
            return ('b', ~a[1], a[2])
        if t in ('and', 'or'):
            a = self._kn(x[1], m, pid, keys, act)
            if a[0] != 'b':
                return self._kn_cells(x, m, pid, keys, act)
            decided = a[2] & (~a[1] if t == 'and' else a[1])          # false and ..., true or ...: the right side is not read
            b = self._kn(x[2], m, pid, keys, act & ~decided)
            if b[0] != 'b':
                return self._kn_cells(x, m, pid, keys, act)
            if t == 'and':
                bfalse = b[2] & ~b[1]
                val = ~(decided | bfalse)
                mask = decided | bfalse | (a[2] & b[2])
            else:
                btrue = b[2] & b[1]
                val = decided | btrue
                mask = decided | btrue | (a[2] & b[2])
            return ('b', val, mask)
        if t == 'ismissing':
            a = self._kn(x[1], m, pid, keys, act)
            miss = ~(a[3] if a[0] == 'n' else a[2])
            return ('b', miss != bool(x[2]), np.ones(n, bool))
        if t == 'cmp':
            a, b = self._kn(x[2], m, pid, keys, act), self._kn(x[3], m, pid, keys, act)
            if a[0] != 'n' or b[0] != 'n':
                return self._kn_cells(x, m, pid, keys, act)
            mask = a[3] & b[3]
            lhs, rhs = a[1] * b[2], b[1] * a[2]                    # both denominators are positive
            op = x[1]
            val = {'=': lhs == rhs, '<>': lhs != rhs, '<': lhs < rhs, '<=': lhs <= rhs, '>': lhs > rhs, '>=': lhs >= rhs}[op]
            return ('b', np.asarray(val, bool) & mask, mask)
        if t in ('+', '-', '*', '/'):
            a, b = self._kn(x[1], m, pid, keys, act), self._kn(x[2], m, pid, keys, act)
            if a[0] != 'n' or b[0] != 'n':
                return self._kn_cells(x, m, pid, keys, act)
            if t in '+-':
                an = np.where(a[3], a[1], 0); bn = np.where(b[3], b[1], 0)
                ad = np.where(a[3], a[2], 1); bd = np.where(b[3], b[2], 1)
                num = an * bd + bn * ad if t == '+' else an * bd - bn * ad
                return self._kn_norm(num, ad * bd, a[3] | b[3])
            mask = a[3] & b[3]
            if t == '*':
                return self._kn_norm(a[1] * b[1], a[2] * b[2], mask)
            zero = mask & (b[1] == 0)
            for i in np.nonzero(zero & act)[0]:                      # decision 101: still an empty cell, but recorded
                self.findings.append(dict(kind='division_by_zero', model=m, cell=keys[i], period=pid))
            mask = mask & ~zero
            num = np.where(mask, a[1] * b[2], 0)
            den = np.where(mask, a[2] * b[1], 1)
            neg = den < 0
            return self._kn_norm(np.where(neg, -num, num), np.where(neg, -den, den), mask)
        return self._kn_cells(x, m, pid, keys, act)

    @staticmethod
    def _kn_norm(num, den, mask):
        """Reduce each rational by its greatest common divisor, so integers stay as small as the values allow."""
        import numpy as np
        g = np.frompyfunc(gcd, 2, 1)(num, den)
        g = np.where(g == 0, 1, g)
        return ('n', num // g, den // g, np.asarray(mask, bool))

    # ---- decision 130: a linear rule is worked a column at a time
    SET_BASED = True
    INT_LIMIT = 1 << 62

    def _rule_columns(self, d, m, tgt, x, drive):
        """A rule of sums, differences, products, negation, numbers and division by a number, over references with no
        qualifier but a period shift, is worked one period at a time over every cell it drives at once: each column is
        exact integers over one shared denominator, missing kept as a mask (added: skipped; multiplied: missing), and the
        result rounded half-even to each cell's unit with integer arithmetic. Any column that could pass 2**62 sends the
        whole rule back to the cell-by-cell path, which gives the same cells. Returns False to fall back."""
        import numpy as np
        L = self.INT_LIMIT
        unit_of = {}
        plan = []
        for pid in sorted(drive, key=self.pidx.get):
            if self.closed(pid):
                continue
            keys = [k for k in drive[pid] if not self.overrides.get((m, tgt, k, pid))]
            plan.append((pid, keys))
            for k in keys:
                if k not in unit_of:
                    unit_of[k] = self._unit_for(tgt, k)
        out = self.cells[(m, tgt)]
        staged = []

        def col(node, pid, keys, n):
            t = node[0]
            if t == 'num':
                a, b = node[1]
                if abs(a) >= L or b >= L:
                    raise OverflowError
                return np.full(n, a, dtype=np.int64), b, np.ones(n, bool), abs(a)
            if t == 'ref':
                ps = self._ref_periods(node[3], False, None, pid)
                cells = self.cells.get((m, node[1]), {}).get(ps[0], {}) if ps else {}
                vals = [cells.get(k) for k in keys]
                den = 1
                for v in vals:
                    if v is not None and v.denominator != 1:
                        den = den * v.denominator // gcd(den, v.denominator)
                if den >= L:
                    raise OverflowError
                nums = [0 if v is None else v.numerator * (den // v.denominator) for v in vals]
                bound = max((abs(v) for v in nums), default=0)
                if bound >= L:
                    raise OverflowError
                return np.array(nums, dtype=np.int64), den, np.array([v is not None for v in vals], bool), bound
            if t == 'neg':
                a, da, ma, ba = col(node[1], pid, keys, n)
                return -a, da, ma, ba
            if t == '/':
                a, da, ma, ba = col(node[1], pid, keys, n)
                p, q = node[2][1]
                if p < 0:
                    a, p = -a, -p
                if ba * q >= L or da * p >= L:
                    raise OverflowError
                return a * q, da * p, ma, ba * q
            a, da, ma, ba = col(node[1], pid, keys, n)
            b, db, mb, bb = col(node[2], pid, keys, n)
            if t == '*':
                if ba * bb >= L or da * db >= L:
                    raise OverflowError
                return a * b, da * db, ma & mb, ba * bb
            lcm = da * db // gcd(da, db)
            fa, fb = lcm // da, lcm // db
            if lcm >= L or ba * fa + bb * fb >= L:
                raise OverflowError
            return (a * fa + b * fb) if t == '+' else (a * fa - b * fb), lcm, ma | mb, ba * fa + bb * fb

        try:
            for pid, keys in plan:
                if keys:
                    num, den, mask, bound = col(x, pid, keys, len(keys))
                    groups = defaultdict(list)
                    for i, k in enumerate(keys):
                        groups[unit_of[k]].append(i)
                    for unit, idx in groups.items():
                        code_, kind, scale = self.cat.unit[unit]
                        mult = 100 * 10 ** scale if kind == 'ratio' else 10 ** scale
                        if bound * mult >= L:
                            raise OverflowError
                        ix = np.array(idx)
                        tt = num[ix] * mult
                        q, r = np.divmod(tt, den)
                        up = (2 * r > den) | ((2 * r == den) & (q % 2 != 0))
                        amt = q + up
                        mk = mask[ix]
                        for j, i in enumerate(idx):
                            if mk[j]:
                                staged.append((pid, keys[i], int(amt[j]), unit))
                    # a rule may read its own earlier months: this period's cells are written before the next is worked
                    for pid_, k, a_, unit in staged:
                        out[pid_][k] = self.value_of(a_, unit)
                        self.unitof[(m, tgt, k)] = unit
                        self.src[(m, tgt, k, pid_)] = ('rule', [d['code'], d['version']])
                    staged = []
                for k in drive[pid]:
                    ov = self.overrides.get((m, tgt, k, pid))
                    if ov:
                        out[pid][k] = ov[0]
                        self.unitof[(m, tgt, k)] = ov[1]
                        self.src[(m, tgt, k, pid)] = ('override', [ov[2]])
        except OverflowError:
            for pid in list(out):           # nothing half done: clear what this rule wrote and work it cell by cell
                for k in [k for k in out[pid] if (self.src.get((m, tgt, k, pid)) or ('',))[0] in ('rule', 'override')]:
                    del out[pid][k]
                    del self.src[(m, tgt, k, pid)]
            return False
        return True

    # ---- one contract
    def links_at(self, pid):
        if not hasattr(self, '_lk'):
            self._lk = {}
        if pid not in self._lk:
            by = defaultdict(lambda: defaultdict(list))
            tcode = self.e.ltype_code
            for lt, f, q, t, p, w, props, staged in self.e.links(self.e.pend[pid], tx=self.tx):
                if t is not None:
                    by[tcode[lt]][f].append((t, F(w)))
            self._lk[pid] = by
        return self._lk[pid]

    def _contract(self, d):
        c = d['compiled']
        sm, tm = c['source_model'], c['target_model']
        parts = [(l, F(n, dd)) for l, n, dd in c['timing']['parts']]
        g = []
        for x in c['grains']:
            if x['source_dim'] == 'all':
                keep = {self.cat.dims[y['target_dim']][0] for y in c['grains'] if y['target_dim']}
                g += [(i, None, None) for i in range(1, 12) if i not in keep]
            else:
                g.append((self.cat.dims[x['source_dim']][0], self.cat.dims[x['target_dim']][0] if x['target_dim'] else None, x['link_type']))
        rec = dict(source=0, placed=0, after_window=0, before_actuals=0, unplaced=0, unplaced_cells=[], by_move={})
        for mv in c['moves']:
            sign = -1 if mv['negate'] else 1
            mrec = dict(source=0, placed=0)
            for pid, keys in sorted(self.cells.get((sm, mv['source']), {}).items(), key=lambda kv: self.pidx[kv[0]]):
                for k, v in keys.items():
                    unit = self.unitof[(sm, mv['source'], k)]
                    amt = self.amount_of(v, unit) * sign
                    rec['source'] += amt
                    mrec['source'] += amt
                    # grain: each step moves one dimension through its links, with weights split exactly
                    pieces = [(k, amt)]
                    for si, ti, lt in g:
                        nxt = []
                        for kk, a in pieces:
                            if kk[si] is None:
                                nxt.append((kk, a))
                                continue
                            if ti is None:
                                nxt.append((tuple(None if j == si else kk[j] for j in range(len(kk))), a))
                                continue
                            tos = self.links_at(pid)[lt].get(kk[si], [])
                            if not tos:
                                rec['unplaced'] += a
                                rec['unplaced_cells'].append(dict(account=mv['source'], member=self.e.code[kk[si]],
                                                                  period=self.e.periods[self.pidx[pid]][1], amount=a))
                                continue
                            ws = [w for _, w in tos]
                            for (t, w), part in zip(tos, split_exact([a * w / sum(ws) for w in ws], [self.e.code.get(t, t) for t, _ in tos])):
                                nxt.append((tuple(t if j == ti else (None if j == si else kk[j]) for j in range(len(kk))), part))
                        pieces = nxt
                    for kk, a in pieces:
                        for (lag, w), part in zip(parts, split_exact([a * w for _, w in parts])):
                            i = self.pidx[pid] + lag
                            if i >= len(self.plist):
                                rec['after_window'] += part
                                continue
                            p2 = self.plist[i]
                            if self.closed(p2):
                                rec['before_actuals'] += part      # lands in a month the actuals have replaced
                                continue
                            self._add(tm, mv['target'], kk, p2, self.value_of(part, unit), unit, ('contract', [d['code'], d['version']]))
                            rec['placed'] += part
                            mrec['placed'] += part
            rec['by_move'][f"{mv['source']}->{mv['target']}"] = mrec
        rec['reconciles'] = rec['source'] == rec['placed'] + rec['after_window'] + rec['before_actuals'] + rec['unplaced']
        rec['ok'] = rec['reconciles'] and rec['unplaced'] == 0
        self.recon[d['code']] = rec

    # ---- reads
    def value(self, model, account, cell, period):
        """One cell as a reader sees it: an integer at its unit's scale, or None when missing."""
        pid = self.e.pid[period] if isinstance(period, str) else period
        k = self.cell_key(cell) if isinstance(cell, dict) else cell
        self.cleared_for(k)
        v = self.cells.get((model, account), {}).get(pid, {}).get(k)
        return None if v is None else self.amount_of(v, self.unitof[(model, account, k)])

    def cleared_for(self, k):
        if any(k[i] is not None for i in self.hidden_dims):
            raise PermissionError('the caller is not cleared for a cell at this grain; read it in aggregate')

    def cell_key(self, cell):
        """A cell given as {dimension code: member code} (or member id), unspecified dimensions blank."""
        k = [None] * 12
        for dc, m in cell.items():
            i, did = self.cat.dims[dc]
            k[i] = m if isinstance(m, int) else self.cat.members[did][m]
        return tuple(k)

    def total(self, model, account, period=None, entity=None):
        out = 0
        for pid, keys in self.cells.get((model, account), {}).items():
            if period is not None and pid != (self.e.pid[period] if isinstance(period, str) else period):
                continue
            for k, v in keys.items():
                if entity is None or k[0] == entity:
                    out += self.amount_of(v, self.unitof[(model, account, k)])
        return out

    def rows(self, model=None):
        for (m, a), by in self.cells.items():
            if model and m != model:
                continue
            for pid, keys in by.items():
                for k, v in keys.items():
                    yield m, a, k, pid, self.amount_of(v, self.unitof[(m, a, k)]), self.src.get((m, a, k, pid), ('?', []))[0]

    # ---- the cell trace: how one cell was calculated, step by step
    def trace(self, model, account, cell, period, depth=0, max_depth=8):
        pid = self.e.pid[period] if isinstance(period, str) else period
        k = self.cell_key(cell) if isinstance(cell, dict) else cell
        self.cleared_for(k)
        how = self.src.get((model, account, k, pid))
        node = dict(model=model, account=account, cell=self._cell_text(k), period=self.e.periods[self.pidx[pid]][1],
                    value=self._val(model, account, k, pid))
        if how is None:
            node['how'] = 'missing'
            return node
        node['how'] = how[0]
        if how[0] in ('claims', 'actual', 'override'):
            node['claims'] = how[1]
            return node
        if how[0] == 'trial':
            return node
        d = next(x for x in self.defs if x['code'] == how[1][0])
        node.update(definition=d['code'], version=d['version'], kind=d['kind'], source=d['source'])
        if how[0] == 'rule':
            refs = []
            exact = self.ev(d['compiled']['expr'], model, k, pid, refs)
            node['exact'] = str(exact)
            node['steps'] = []
            for r in refs:
                step = dict(read=r['account'], cell=self._cell_text(r['cell']), value=None if r['value'] is None else str(r['value']))
                if depth < max_depth and r['value'] is not None:
                    step['from'] = [self.trace(model, r['account'], r['cell'], p, depth + 1, max_depth) for p in r['periods']]
                node['steps'].append(step)
            node['expression'] = expr_text(d['compiled']['expr'], self)
        else:
            node['contributions'] = self._contributions(d, model, account, k, pid, depth, max_depth)
        return node

    def _val(self, m, a, k, pid):
        v = self.cells.get((m, a), {}).get(pid, {}).get(k)
        return None if v is None else self.amount_of(v, self.unitof[(m, a, k)])

    def _cell_text(self, k):
        names = {i: c for c, (i, d) in self.cat.dims.items()}
        return {names[i]: self.e.code[m] for i, m in enumerate(k) if m is not None}

    def _contributions(self, d, model, account, k, pid, depth, max_depth):
        """Recompute which source cells of the contract land in this cell (the contract's own arithmetic, read back)."""
        c = d['compiled']
        out = []
        for mv in c['moves']:
            if mv['target'] != account:
                continue
            for spid, keys in self.cells.get((c['source_model'], mv['source']), {}).items():
                for sk, v in keys.items():
                    probe = Calc.__new__(Calc)
                    probe.__dict__.update(self.__dict__)
                    probe.cells = defaultdict(lambda: defaultdict(dict))
                    probe.cells[(c['source_model'], mv['source'])][spid][sk] = v
                    probe.src, probe.recon = {}, {}
                    one = dict(d, compiled=dict(c, moves=[mv]))
                    probe._contract(one)
                    got = probe.cells.get((model, account), {}).get(pid, {}).get(k)
                    if got:
                        item = dict(source=mv['source'], source_model=c['source_model'], cell=self._cell_text(sk),
                                    period=self.e.periods[self.pidx[spid]][1], source_value=self._val(c['source_model'], mv['source'], sk, spid),
                                    lands=self.amount_of(got, self.unitof[(model, account, k)]), negate=mv['negate'])
                        if depth < max_depth:
                            item['from'] = self.trace(c['source_model'], mv['source'], sk, spid, depth + 1, max_depth)
                        out.append(item)
        return out

    # ---- the calculation cache: what SQL readers (ledger.pivot) see of calculated models, never the record
    def cache(self):
        """Write every calculated cell (rules and contracts, not stored inputs) to ul_cache.calc_cache, keyed by the commit it
        was calculated at and the hash of the rules it ran. Returns the number of cells and the key. The write is left in
        the caller's transaction: the caller commits it (decision 111).
        Only a whole, saved calculation is a cache row: an overlay of unsaved cells, a run for some entities only, or a run
        by a reader who cannot see every dimension would be stored under a key that says none of that, so they are refused."""
        s = self.s
        if self.overlay:
            raise ValueError('a calculation with unsaved cells on top is not cached')
        if self.entities is not None:
            raise ValueError('a calculation for some entities only is not cached')
        if self.hidden_dims:
            raise ValueError('a calculation by a reader who cannot see every dimension is not cached')
        tx, h = self.tx, self.rules_hash
        sens = {i: x for i, x in s.q("""select 1 + slot, sensitivity from ul.dim where tenant_id = ul.t() and application_id = %s and role = 'custom'
                                         and slot is not null""", (self.e.app,))}
        rank = {'none': 0, 'internal': 1, 'personal': 2, 'restricted': 3}
        rows = []
        for m, a, k, pid, amt, how in self.rows():
            if how not in ('rule', 'contract', 'override'):
                continue
            sv = max([sens.get(i, 'none') for i in range(2, 12) if k[i] is not None] or ['none'], key=rank.get)
            cell = hashlib.sha256(json.dumps([m, a, list(k), pid]).encode()).hexdigest()
            rows.append(dict(m=self.cat.models[m], a=self.cat.account[a], p=pid, e=k[0], cp=k[1], d=list(k[2:]), u=self.unitof[(m, a, k)],
                             amt=amt, h=cell, sv=sv, how=how))
        # decision 122: a view is cached under its clearance and the approved commit its hidden inputs were read at
        htx = self.hidden_tx.get(self.sc) if self.view is not None else None
        s.q("""delete from ul_cache.calc_cache where tenant_id = ul.t() and scenario_id = %s and as_of_tx = %s and rule_set_hash = %s
               and workspace_id is not distinct from %s and view_clearance is not distinct from %s""", (self.sc, tx, h, self.ws, self.view))
        s.q("""insert into ul_cache.calc_cache (tenant_id, model_id, scenario_id, as_of_tx, rule_set_hash, workspace_id, cell_hash, period_id, entity_id,
                 account_id, unit_id, amount, counterparty_id, d1, d2, d3, d4, d5, d6, d7, d8, d9, d10, sensitivity, how, view_clearance, hidden_tx)
               select ul.t(), r.m, %s, %s, %s, %s, decode(r.h, 'hex'), r.p, r.e, r.a, r.u, r.amt, r.cp, r.d[1], r.d[2], r.d[3], r.d[4], r.d[5], r.d[6],
                      r.d[7], r.d[8], r.d[9], r.d[10], r.sv, r.how, %s, %s
               from jsonb_to_recordset(%s) r(m int, a int, p int, e int, cp int, d int[], u smallint, amt bigint, h text, sv text, how text)""",
            (self.sc, tx, h, self.ws, self.view, htx, json.dumps(rows)))
        return dict(cells=len(rows), as_of_tx=tx, rules_hash=bytes(h).hex(), findings=len(self.findings), view=self.view, hidden_tx=htx)

    # ---- dependency analysis
    def upstream(self, model, account):
        """Every (model, account) this one is calculated from, through rules and contracts, nearest first."""
        writes = defaultdict(list)
        for d in self.defs:
            for t in ([d['compiled']['target']] if d['kind'] == 'rule' else d['compiled']['target']):
                writes[(t['model'], t['account'])].append(d)
        out, todo, seen = [], [(model, account)], set()
        while todo:
            x = todo.pop(0)
            for d in writes.get(x, []):
                reads = d['compiled']['reads'] if d['kind'] == 'rule' else [r for r, mv in zip(d['compiled']['reads'], d['compiled']['moves']) if mv['target'] == x[1]]
                for r in reads:
                    y = (r['model'], r['account'])
                    if y not in seen and y != x:
                        seen.add(y)
                        out.append(dict(model=y[0], account=y[1], via=d['code']))
                        todo.append(y)
        return out

    def downstream(self, model, account):
        out, todo, seen = [], [(model, account)], set()
        while todo:
            x = todo.pop(0)
            for d in self.defs:
                reads = [(r['model'], r['account']) for r in d['compiled']['reads']]
                if x not in reads:
                    continue
                ts = [d['compiled']['target']] if d['kind'] == 'rule' else [t for t, mv in zip(d['compiled']['target'], d['compiled']['moves'])
                                                                               if (sm := d['compiled']['source_model']) == x[0] and mv['source'] == x[1]]
                for t in ts:
                    y = (t['model'], t['account'])
                    if y not in seen and y != x:
                        seen.add(y)
                        out.append(dict(model=y[0], account=y[1], via=d['code']))
                        todo.append(y)
        return out


def expr_text(x, calc=None):
    t = x[0]
    if t == 'num':
        f = F(x[1][0], x[1][1])
        return str(f.numerator) if f.denominator == 1 else str(Decimal(f.numerator) / Decimal(f.denominator))
    if t == 'ref':
        q = []
        if calc:
            names = {str(i): c for c, (i, d) in calc.cat.dims.items()}
            q = [f"{names[i]} = " + ('none' if m is None else f"via {m['via']}" if isinstance(m, dict) else calc.e.code[m]) for i, m in x[2].items()]
        if x[3]:
            q.append(f'period = prior({x[3]})' if x[3] > 0 else f'period = next({-x[3]})')
        if x[4]:
            q.append('period = ytd')
        sp = x[5] if len(x) > 5 else None
        if sp:
            q.append('period = ' + (f"range({sp['a']}, {sp['b']})" if sp['p'] == 'range' else f"year({sp['n']})" if sp['p'] == 'year' else sp['p']))
        return x[1] + (f"[{', '.join(q)}]" if q else '')
    if t == 'neg':
        return f'-{expr_text(x[1], calc)}'
    if t == 'round':
        return f'round({expr_text(x[1], calc)}, {x[2]})'
    if t in ('min', 'max'):
        return f"{t}({', '.join(expr_text(a, calc) for a in x[1])})"
    if t == 'missing':
        return 'missing'
    if t == 'agg':
        names = {i: c for c, (i, d) in calc.cat.dims.items()} if calc else {}
        return f"{x[1]}({', '.join(expr_text(a, calc) for a in x[2])}, over {names.get(x[3], x[3])}" + (f' to {x[4]}' if x[4] else '') + ')'
    if t == 'if':
        return f'(if {expr_text(x[1], calc)} then {expr_text(x[2], calc)} else {expr_text(x[3], calc)})'
    if t == 'not':
        return f'not {expr_text(x[1], calc)}'
    if t == 'ismissing':
        return f"{expr_text(x[1], calc)} is {'not ' if x[2] else ''}missing"
    if t == 'cmp':
        return f'({expr_text(x[2], calc)} {x[1]} {expr_text(x[3], calc)})'
    if t == 'call':
        args = [expr_text(a, calc) for a in x[2]]
        if x[1] in ('floor', 'ceiling', 'roundup', 'rounddown') and x[3]:
            args.append(str(x[3]))
        if x[1] in ('power', 'movingsum', 'movingavg'):
            args.append(str(x[3]))
        return f"{x[1]}({', '.join(args)})"
    return f'({expr_text(x[1], calc)} {t} {expr_text(x[2], calc)})'


def trace_text(node, indent=0):
    """The trace as indented text: what the debugger prints for one cell."""
    pad = '  ' * indent
    cell = ', '.join(f'{k}={v}' for k, v in node['cell'].items())
    head = f"{pad}{node['model']}.{node['account']} [{cell}] {node['period']} = {node['value']}"
    lines = []
    if node['how'] == 'rule':
        lines.append(f"{head}   rule {node['definition']} v{node['version']}: {node['expression']} (exact {node['exact']})")
        for st in node['steps']:
            for sub in st.get('from', []):
                lines.append(trace_text(sub, indent + 1))
            if not st.get('from'):
                lines.append(f"{pad}  {st['read']} = missing")
    elif node['how'] == 'contract':
        lines.append(f"{head}   contract {node['definition']} v{node['version']}")
        for c in node['contributions']:
            lines.append(f"{pad}  from {c['source_model']}.{c['source']} {c['period']} {c['source_value']} -> {c['lands']}")
            if 'from' in c:
                lines.append(trace_text(c['from'], indent + 2))
    elif node['how'] in ('claims', 'actual', 'override'):
        lines.append(f"{head}   {node['how']} {node['claims']}")
    else:
        lines.append(f"{head}   {node['how']}")
    return '\n'.join(lines)


# ------------------------------------------------------------------------------------------- goal seeking
def goal_seek(e, scenario, target, driver, goal, tx=None, workspace=None, lo=None, hi=None, max_iter=60):
    """Solve for one driver cell so that one target cell reaches the goal, through the same calculation on read.
    target, driver: dict(model, account, cell {dim: member}, period). goal: integer at the target's unit scale.
    Returns the driver amount (integer at the driver's unit scale), the value the target then reaches, the residual
    left by rounding the driver, and the number of calculations. Nothing is written: the caller books the answer as a
    proposal (a workspace claim, then propose_input through the ledger API)."""
    base = Calc(e, scenario, tx=tx, workspace=workspace)
    dk = base.cell_key(driver['cell'])
    dpid = e.pid[driver['period']]
    dunit = base.unitof.get((driver['model'], driver['account'], dk)) or base._unit_for(driver['account'], dk)
    ents = {dk[0], base.cell_key(target['cell'])[0]}
    runs = [0]
    before = (base.value(driver['model'], driver['account'], driver['cell'], driver['period']),
              base.value(target['model'], target['account'], target['cell'], target['period']))
    # decision 129: an input driver is changed in place and only what reads it is recalculated
    incremental = base.cat.roles.get(driver['model'], {}).get(driver['account']) == 'input' and not base.closed(dpid)

    def f(amount):
        runs[0] += 1
        if incremental:
            base.recalc({(driver['model'], driver['account'], dk, dpid): base.value_of(amount, dunit)})
            return base.value(target['model'], target['account'], target['cell'], target['period']) or 0
        ov = {(driver['model'], driver['account'], dk, dpid): base.value_of(amount, dunit)}
        c = Calc(e, scenario, tx=tx, workspace=workspace, entities=ents, overlay=ov)
        return c.value(target['model'], target['account'], target['cell'], target['period']) or 0

    x0 = before[0] or 0
    y0 = f(x0)
    x1 = x0 * 2 if x0 else 10 ** base.cat.unit[dunit][2]
    y1 = f(x1)
    if y1 == y0:
        return dict(found=False, reason='the target does not move with the driver', runs=runs[0])
    # the calculation is linear in one driver for sums and products; the secant finds it, bisection guards the rest
    for _ in range(max_iter):
        x2 = x1 + F(goal - y1) * (x1 - x0) / (y1 - y0) if y1 != y0 else x1
        xi = rnd(x2)
        yi = f(xi)
        if yi == goal or xi in (x0, x1):
            best = min(((abs(goal - y), x, y) for x, y in ((xi, yi), (x1, y1), (x0, y0))))
            for nb in (best[1] - 1, best[1] + 1):     # rounding: the integer next door may land closer
                y = f(nb)
                if abs(goal - y) < best[0]:
                    best = (abs(goal - y), nb, y)
            return dict(found=True, driver_amount=best[1], reaches=best[2], residual=goal - best[2], runs=runs[0],
                        driver_before=before[0], target_before=before[1], unit=dunit, incremental=incremental)
        x0, y0, x1, y1 = x1, y1, xi, yi
    return dict(found=False, reason='did not converge', runs=runs[0])


# ------------------------------------------------------------------------------------------- certified publication
ENCODING = 'csv-v1'     # one canonical row per cell: the snapshot's content and every export's logical rows, whatever the file format
PARQUET_COLUMNS = ('model', 'account', 'entity', 'dims', 'period', 'unit', 'amount')


def plan_lines(c, pid_from, pid_to):
    """Every cell of every model in the window, as canonical text rows sorted, and the control totals per
    model, account and unit. The same rows are the snapshot's content and the export's file body."""
    lo, hi = c.pidx[pid_from], c.pidx[pid_to]
    names = {i: code for code, (i, d) in c.cat.dims.items()}
    rows, totals = [], defaultdict(int)
    for m, a, k, pid, amt, how in c.rows():
        if not lo <= c.pidx[pid] <= hi or amt == 0:
            continue
        dims = ';'.join(f'{names[i]}={c.e.code[v]}' for i, v in enumerate(k) if v is not None and i != 0)
        unit = c.cat.unit[c.unitof[(m, a, k)]][0]
        rows.append('|'.join((m, a, c.e.code[k[0]], dims, c.e.periods[c.pidx[pid]][1], unit, str(amt))))
        totals[f'{m}|{a}|{unit}'] += amt
    rows.sort()
    return rows, dict(sorted(totals.items()))


def cache_views(e, scenario, tx=None):
    """Decision 122: cache a scenario's calculation for every reader. The full calculation (for readers cleared for
    everything), then one view per clearance below restricted that an active principal of the tenant holds, each reading
    the inputs more sensitive than it as at the newest approved snapshot. A calculated grid serves each reader the one
    made for their clearance. Run by the service (cleared for everything)."""
    out = [Calc(e, scenario, tx=tx).cache()]
    for (v,) in e.s.q("""select distinct clearance from ul.principal where tenant_id = ul.t() and active
                         and ul.sensitivity_rank(clearance) < ul.sensitivity_rank('restricted') order by 1"""):
        out.append(Calc(e, scenario, tx=out[0]['as_of_tx'], view=v).cache())
    return out


def build_snapshot(e, snapshot):
    """Build a plan snapshot: calculate every model on read at the snapshot's as-of commit, twice (determinism), and
    write its content hash, control totals and manifest. The rows are returned for the export.
    Decision 111: the run reads rules as at the as-of commit, and it must run exactly the rules the snapshot's rule set
    pins; the manifest carries the hash of the rules that ran. The writes are left in the caller's transaction."""
    s = e.s
    sc, p0, p1, as_of, rsh, st_h, rt_h, rs = s.q("""select scenario_id, period_from_id, period_to_id, as_of_tx, rule_set_hash, structure_hash, rates_hash,
                                                    rule_set_id from ul.snapshot where tenant_id = ul.t() and snapshot_id = %s""", (snapshot,))[0]
    pinned = {str(d) for (d,) in s.q("""select r.to_definition_id from ul.definition_ref r join ul.definition d on d.tenant_id = r.tenant_id
                                            and d.definition_id = r.to_definition_id
                                     where r.tenant_id = ul.t() and r.definition_id = %s and r.ref_role = 'pins' and d.kind in ('rule', 'model_contract')""", (rs,))}
    runs = []
    for _ in range(2):
        c = Calc(e, sc, tx=as_of)
        rows, totals = plan_lines(c, p0, p1)
        runs.append((hashlib.sha256('\n'.join(rows).encode()).hexdigest(), rows, totals, c))
    same = runs[0][0] == runs[1][0]
    content, rows, totals, c = runs[0]
    ran = {d['id'] for d in c.defs}
    if ran != pinned:
        name = {d['id']: f"{d['kind']} {d['code']} v{d['version']}" for d in c.defs}
        raise ValueError("the rules in force at the snapshot's commit are not the rules its rule set pins: "
                         + '; '.join(filter(None, ['ran but not pinned: ' + ', '.join(sorted(name[i] for i in ran - pinned)) if ran - pinned else '',
                                                   f'pinned but not in force: {len(pinned - ran)}' if pinned - ran else ''])))
    recon = {k: {kk: vv for kk, vv in v.items() if kk not in ('unplaced_cells', 'by_move')} for k, v in sorted(c.recon.items())}
    order = [f"{d['kind']} {d['code']} v{d['version']}" for d in c.defs]
    manifest = dict(snapshot=str(snapshot), encoding=ENCODING, rows=len(rows), content_sha256=content, control_totals=totals,
                    as_of_tx=as_of, rule_set_sha256=bytes(rsh).hex(), rules_run_sha256=bytes(c.rules_hash).hex(), structure_sha256=bytes(st_h).hex() if st_h else None,
                    rates_sha256=bytes(rt_h).hex() if rt_h else None, contracts=recon, definitions=sorted(order),
                    calculation_order=c.order)
    mtext = json.dumps(manifest, sort_keys=True, default=str)
    mh = hashlib.sha256(mtext.encode()).digest()
    if not all(r['ok'] for r in c.recon.values()):
        raise ValueError('a contract does not reconcile; the snapshot is not built: ' + ', '.join(k for k, r in c.recon.items() if not r['ok']))
    s.q("""update ul.snapshot set determinism = %s, inputs_root = %s, base_root = %s, statement_root = %s, closure_root = %s, aggregate_digest = %s,
           manifest_hash = %s, manifest_uri = %s, row_count = %s, control_totals = %s where tenant_id = ul.t() and snapshot_id = %s""",
        ('passed' if same else 'failed', hashlib.sha256(json.dumps(sorted(x for v in c.src.values() if v[0] in ('claims', 'actual', 'override') for x in v[1])).encode()).digest(),
         bytes.fromhex(content), hashlib.sha256(json.dumps(recon, sort_keys=True).encode()).digest(),
         hashlib.sha256(json.dumps(order).encode()).digest(), hashlib.sha256(json.dumps(totals, sort_keys=True).encode()).digest(),
         mh, f'manifest:{snapshot}', len(rows), json.dumps(totals), snapshot))
    s.q("update ul.snapshot set status = %s where tenant_id = ul.t() and snapshot_id = %s", ('built' if same else 'failed', snapshot))
    return dict(deterministic=same, rows=rows, manifest=manifest, manifest_text=mtext)


def parquet_body(rows, snapshot, content_hex):
    """Decision 128: the snapshot's canonical rows as one Parquet file. Typed columns (amount an exact int64 in minor
    units, never a float), the rows in their canonical order, zstd, and the snapshot and its logical content hash in the
    file's own metadata. The same rows through the same writer give the same bytes; another pyarrow version may not,
    which is why reproducibility is judged on the logical rows (content_hash) and bytes only within one writer."""
    import io
    import pyarrow as pa
    import pyarrow.parquet as pq
    cols = [[] for _ in PARQUET_COLUMNS]
    for line in rows:
        for i, v in enumerate(line.split('|')):
            cols[i].append(v)
    amounts = [int(v) for v in cols[6]]
    if any(not -2**63 <= a < 2**63 for a in amounts):
        raise ValueError('an amount does not fit a 64-bit integer; the Parquet export is not written')
    schema = pa.schema([pa.field(n, pa.string(), nullable=False) for n in PARQUET_COLUMNS[:6]] + [pa.field('amount', pa.int64(), nullable=False)],
                       metadata={'ul.snapshot': str(snapshot), 'ul.encoding': ENCODING, 'ul.content_sha256': content_hex})
    table = pa.Table.from_arrays([pa.array(c, pa.string()) for c in cols[:6]] + [pa.array(amounts, pa.int64())], schema=schema)
    buf = io.BytesIO()
    pq.write_table(table, buf, compression='zstd', row_group_size=1 << 20, write_statistics=True, use_dictionary=True)
    return buf.getvalue(), f'pyarrow {pa.__version__} parquet zstd'


def parquet_rows(path):
    """Read a Parquet export back into canonical rows (the reader's check that the file holds exactly the snapshot)."""
    import pyarrow.parquet as pq
    t = pq.read_table(path)
    cols = [t.column(n).to_pylist() for n in PARQUET_COLUMNS]
    return ['|'.join(str(v) for v in r) for r in zip(*cols)], {k.decode(): v.decode() for k, v in (t.schema.metadata or {}).items()}


def export_snapshot(e, snapshot, export_code, system_code, actor, folder, reproduces=None):
    """Write the snapshot's rows as a file and record the export run, which the database reconciles to the snapshot.
    The export definition's format picks the file: csv (canonical text rows) or parquet (decision 128). Either way the
    run's content_hash is the hash of the same logical rows, so a Parquet and a CSV export of one snapshot agree."""
    import os
    s = e.s
    sc, as_of, rsh, eh, p0, p1 = s.q("""select scenario_id, as_of_tx, rule_set_hash, engine_hash, period_from_id, period_to_id
                                        from ul.snapshot where tenant_id = ul.t() and snapshot_id = %s""", (snapshot,))[0]
    fmt = s.one("""select coalesce(body->>'format', 'csv') from ul.definition where tenant_id = ul.t() and kind = 'export' and code = %s
                   and status = 'active' and tx_to is null""", (export_code,))
    if fmt not in ('csv', 'parquet'):
        raise ValueError(f'export {export_code}: format {fmt!r} is not written by this engine (csv or parquet)')
    rows, totals = plan_lines(Calc(e, sc, tx=as_of), p0, p1)
    content = hashlib.sha256('\n'.join(rows).encode()).digest()
    if fmt == 'parquet':
        body, writer = parquet_body(rows, snapshot, content.hex())
    else:
        body, writer = ('model|account|entity|dims|period|unit|amount\n' + '\n'.join(rows) + '\n').encode(), ENCODING
    os.makedirs(folder, exist_ok=True)
    path = os.path.join(folder, f'{snapshot}.{fmt}')
    with open(path, 'wb') as f:
        f.write(body)
    manifest = dict(file=os.path.basename(path), bytes=len(body), rows=len(rows), control_totals=totals, encoding=ENCODING, format=fmt, writer=writer)
    tx = s.begin(actor, 'export', f'export {snapshot}')
    rid = s.one("""insert into ul.export_run (tenant_id, export_run_id, export_definition_id, as_of_tx, rule_set_hash, engine_hash, mode, target_system_id,
                     status, row_count, control_totals, file_hash, manifest, manifest_hash, requested_by, tx, snapshot_id, basis, content_hash, writer, reproduces_run_id)
                   values (ul.t(), gen_random_uuid(), (select definition_id from ul.definition where tenant_id = ul.t() and kind = 'export' and code = %s
                           and status = 'active' and tx_to is null), %s, %s, %s, 'full', (select system_id from ul.external_system where tenant_id = ul.t() and code = %s),
                           'built', %s, %s, %s, %s, %s, %s, %s, %s, 'snapshot', %s, %s, %s) returning export_run_id""",
                (export_code, as_of, rsh, eh, system_code, len(rows), json.dumps(totals), hashlib.sha256(body).digest(), json.dumps(manifest),
                 hashlib.sha256(json.dumps(manifest, sort_keys=True).encode()).digest(), actor, tx, snapshot, content, writer, reproduces))
    s.commit()
    return dict(export_run=rid, path=path, file_sha256=hashlib.sha256(body).hexdigest(), rows=len(rows), content_sha256=content.hex(), writer=writer)
