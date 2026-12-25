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

import psycopg
from .engine import rnd, split_exact

KEYWORDS = {'rule', 'contract', 'model', 'end', 'from', 'to', 'move', 'grain', 'timing', 'via', 'none', 'negate',
            'same_month', 'lag', 'profile', 'straight_line', 'after', 'period', 'prior', 'ytd', 'loop', 'solved'}
FUNCS = {'min', 'max', 'round'}
_TOK = re.compile(r'(?P<ws>[ \t\r]+)|(?P<nl>\n)|(?P<cm>#[^\n]*)|(?P<str>"[^"\n]*")|(?P<num>\d+(?:\.\d+)?%?)|'
                  r'(?P<arrow>->)|(?P<id>[A-Za-z_][A-Za-z_0-9]*)|(?P<op>[-+*/()\[\]=,:])|(?P<bad>.)')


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
        for mid, code, mt, du in q("select member_id, code, measure_type, default_unit_id from ul.member where tenant_id = ul.t() and dim_id = %s", (acc_dim,)):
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
        self.want('end')
        return dict(kind='rule', code=code[1], title=title, model=model, target=target, expr=e, at=start, loop=loop)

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
    def expr(self):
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
        if tok[0] == 'id' and tok[1] in FUNCS:
            self.take()
            self.want('(')
            args = [self.expr()]
            while self.peek()[1] == ',':
                self.take()
                args.append(self.expr())
            self.want(')')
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
                    if w[1] == 'prior':
                        self.want('(')
                        n, nt = self.num()
                        self.want(')')
                        if n.denominator != 1 or n < 1:
                            self.err(nt, 'prior takes a whole number of months, 1 or more')
                        quals.append(('period', ('prior', int(n)), pt))
                    elif w[1] == 'ytd':
                        quals.append(('period', ('ytd', 0), pt))
                    else:
                        self.err(w, 'period = prior(n) or ytd')
                else:
                    d = self.ident('a dimension')
                    self.want('=')
                    m = self.take()
                    if m[0] != 'id':
                        self.err(m, 'a member code or none')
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

    def walk(e):
        k = e[0]
        if k == 'num':
            return ('num', [e[1].numerator, e[1].denominator]), {}
        if k == 'neg':
            c, t = walk(e[1])
            return ('neg', c), t
        if k == 'fn':
            args = [walk(a) for a in e[2]]
            if e[1] in ('min', 'max'):          # a bare number takes the type of what it is compared with: max(x, 0)
                ty = next((t for (c, t), a in zip(args, e[2]) if a[0] != 'num'), {})
                args = [(c, ty if a[0] == 'num' else t) for (c, t), a in zip(args, e[2])]
            if e[1] == 'round':
                if len(args) != 2 or args[1][0][0] != 'num' or args[1][1]:
                    errs.append(_e(e[3], 'round(x, places) takes a value and a whole number of places', 'type'))
                    return ('num', [0, 1]), {}
                return ('round', args[0][0], args[1][0][1][0]), args[0][1]
            if len(args) < 2:
                errs.append(_e(e[3], f'{e[1]} takes two or more values', 'type'))
            for c, t in args[1:]:
                if t != args[0][1]:
                    errs.append(_e(e[3], f'{e[1]} of {tname(args[0][1])} and {tname(t)}', 'type'))
            return (e[1], [c for c, _ in args]), args[0][1]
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
            q, shift, ytd = {}, 0, False
            for kind, v, tok in e[2]:
                if kind == 'period':
                    shift, ytd = (v[1], False) if v[0] == 'prior' else (0, True)
                    continue
                d, m = v
                if d[1] not in cat.dims:
                    errs.append(_e(d, f'{d[1]} is not a booked dimension', 'dimension'))
                    continue
                idx, did = cat.dims[d[1]]
                if m[1] == 'none':
                    q[str(idx)] = None
                elif m[1] not in cat.members[did]:
                    errs.append(_e(m, f'no member {m[1]} in {d[1]}', 'member'))
                else:
                    q[str(idx)] = cat.members[did][m[1]]
            if not q:
                unqualified[0] = True
            reads.append(dict(account=acc, model=model, shift=shift, ytd=ytd))
            return ('ref', acc, q, shift, ytd), dict(cat.atype.get(acc) or {})
        a, ta = walk(e[1])
        b, tb = walk(e[2])
        if k in '+-':
            if e[1][0] == 'num':                 # a bare number added takes the other side's type: Rent + 100
                ta = tb
            if e[2][0] == 'num':
                tb = ta
            if ta != tb:
                errs.append(_e(e[3], f'cannot {"add" if k == "+" else "subtract"} {tname(tb)} {"to" if k == "+" else "from"} {tname(ta)}', 'type'))
            return (k, a, b), ta
        return (k, a, b), tmul(ta, tb, 1 if k == '*' else -1)

    code, typ = walk(u['expr'])
    want = cat.atype.get(tgt)
    if want is not None and typ != want:
        errs.append(_e(u['at'], f'{tgt} is {tname(want)} but the expression is {tname(typ)}', 'type'))
    if not unqualified[0]:
        errs.append(_e(u['at'], 'a rule needs one reference at its own grain (with no dimension qualifier) to say which cells it calculates', 'grain'))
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
        for d in self._order():
            if isinstance(d, list):
                self.order += [x['code'] for x in d]
                self._solve(d)
            elif d['kind'] == 'rule':
                self.order.append(d['code'])
                self._rule(d)
            else:
                self.order.append(d['code'])
                self._contract(d)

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
        dep = {d['code']: {writer[r[1]] for r in self._refs(d['compiled']['expr']) if not r[3] and not r[4]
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
        """The cells a rule calculates: wherever an unqualified account it reads has a value, in the months it reaches."""
        drive = defaultdict(set)
        for ref in self._refs(x):
            if ref[2]:
                continue
            for pid, keys in self.cells.get((m, ref[1]), {}).items():
                i = self.pidx[pid] + ref[3]
                if ref[4]:
                    fy = self.pfy[pid]
                    targets = [p for p in self.plist[self.pidx[pid]:] if self.pfy[p] == fy]
                elif i < len(self.plist):
                    targets = [self.plist[i]]
                else:
                    targets = []
                for p2 in targets:
                    drive[p2] |= set(keys)
        return drive

    # ---- one rule over every cell it drives
    def get(self, m, a, k, pid, ref=None):
        q, shift, ytd = (ref[2], ref[3], ref[4]) if ref else ({}, 0, False)
        if q:
            k = tuple((q[str(i)] if str(i) in q else k[i]) for i in range(len(k)))
        i = self.pidx[pid] - shift
        if i < 0:
            return None, k, []
        pid2 = self.plist[i]
        c = self.cells.get((m, a))
        if not c:
            return None, k, []
        if ytd:
            fy = self.pfy[pid2]
            ps = [p for p in self.plist[:i + 1] if self.pfy[p] == fy]
            vals = [(p, c[p][k]) for p in ps if k in c.get(p, {})]
            return (sum(v for _, v in vals) if vals else None), k, [p for p, _ in vals]
        v = c.get(pid2, {}).get(k)
        return v, k, [pid2]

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

    def _refs(self, x):
        if x[0] == 'ref':
            return [x]
        if x[0] in ('neg', 'round'):
            return self._refs(x[1])
        if x[0] in ('min', 'max'):
            return [r for a in x[1] for r in self._refs(a)]
        if x[0] == 'num':
            return []
        return self._refs(x[1]) + self._refs(x[2])

    def _rule(self, d):
        c = d['compiled']
        m, tgt, x = c['target']['model'], c['target']['account'], c['expr']
        drive = defaultdict(set)              # pid -> keys
        for ref in self._refs(x):
            if ref[2]:
                continue
            for pid, keys in self.cells.get((m, ref[1]), {}).items():
                i = self.pidx[pid] + ref[3]
                if ref[4]:
                    fy = self.pfy[pid]
                    targets = [p for p in self.plist[self.pidx[pid]:] if self.pfy[p] == fy]
                elif i < len(self.plist):
                    targets = [self.plist[i]]
                else:
                    targets = []
                for p2 in targets:
                    drive[p2] |= set(keys)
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
            q = [f"{names[i]} = {'none' if m is None else calc.e.code[m]}" for i, m in x[2].items()]
        if x[3]:
            q.append(f'period = prior({x[3]})')
        if x[4]:
            q.append('period = ytd')
        return x[1] + (f"[{', '.join(q)}]" if q else '')
    if t == 'neg':
        return f'-{expr_text(x[1], calc)}'
    if t == 'round':
        return f'round({expr_text(x[1], calc)}, {x[2]})'
    if t in ('min', 'max'):
        return f"{t}({', '.join(expr_text(a, calc) for a in x[1])})"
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

    def f(amount):
        runs[0] += 1
        ov = {(driver['model'], driver['account'], dk, dpid): base.value_of(amount, dunit)}
        c = Calc(e, scenario, tx=tx, workspace=workspace, entities=ents, overlay=ov)
        return c.value(target['model'], target['account'], target['cell'], target['period']) or 0

    x0 = base.value(driver['model'], driver['account'], driver['cell'], driver['period']) or 0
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
                        driver_before=base.value(driver['model'], driver['account'], driver['cell'], driver['period']),
                        target_before=base.value(target['model'], target['account'], target['cell'], target['period']), unit=dunit)
        x0, y0, x1, y1 = x1, y1, xi, yi
    return dict(found=False, reason='did not converge', runs=runs[0])


# ------------------------------------------------------------------------------------------- certified publication
ENCODING = 'csv-v1'     # one canonical row per cell; Parquet (the snapshot prototype's format) needs pyarrow, not installed here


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
                    calculation_order=c.order, parquet='not written: pyarrow is not installed')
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


def export_snapshot(e, snapshot, export_code, system_code, actor, folder, reproduces=None):
    """Write the snapshot's rows as a file and record the export run, which the database reconciles to the snapshot."""
    import os
    s = e.s
    sc, as_of, rsh, eh, p0, p1 = s.q("""select scenario_id, as_of_tx, rule_set_hash, engine_hash, period_from_id, period_to_id
                                        from ul.snapshot where tenant_id = ul.t() and snapshot_id = %s""", (snapshot,))[0]
    rows, totals = plan_lines(Calc(e, sc, tx=as_of), p0, p1)
    body = ('model|account|entity|dims|period|unit|amount\n' + '\n'.join(rows) + '\n').encode()
    os.makedirs(folder, exist_ok=True)
    path = os.path.join(folder, f'{snapshot}.csv')
    with open(path, 'wb') as f:
        f.write(body)
    content = hashlib.sha256('\n'.join(rows).encode()).digest()
    manifest = dict(file=os.path.basename(path), bytes=len(body), rows=len(rows), control_totals=totals, encoding=ENCODING)
    tx = s.begin(actor, 'export', f'export {snapshot}')
    rid = s.one("""insert into ul.export_run (tenant_id, export_run_id, export_definition_id, as_of_tx, rule_set_hash, engine_hash, mode, target_system_id,
                     status, row_count, control_totals, file_hash, manifest, manifest_hash, requested_by, tx, snapshot_id, basis, content_hash, writer, reproduces_run_id)
                   values (ul.t(), gen_random_uuid(), (select definition_id from ul.definition where tenant_id = ul.t() and kind = 'export' and code = %s
                           and status = 'active' and tx_to is null), %s, %s, %s, 'full', (select system_id from ul.external_system where tenant_id = ul.t() and code = %s),
                           'built', %s, %s, %s, %s, %s, %s, %s, %s, 'snapshot', %s, %s, %s) returning export_run_id""",
                (export_code, as_of, rsh, eh, system_code, len(rows), json.dumps(totals), hashlib.sha256(body).digest(), json.dumps(manifest),
                 hashlib.sha256(json.dumps(manifest, sort_keys=True).encode()).digest(), actor, tx, snapshot, content, ENCODING, reproduces))
    s.commit()
    return dict(export_run=rid, path=path, file_sha256=hashlib.sha256(body).hexdigest(), rows=len(rows))
