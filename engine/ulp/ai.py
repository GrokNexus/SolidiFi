"""The AI layer's deterministic parts (platform-v3.md section 16). A model may word things; every number it shows
and every configuration it proposes comes from here and passes a check before a person sees it.

  Variance narrative    draft_narrative(table): a narrative citing every figure to a line of the attribution table
                        that Engine.explain computes. It stands where a language model's text would: anything a
                        model writes goes through the same check (ul.narrative_check) and the explained-event guard.
  Essbase builder       parse_outline, parse_calc, build_pack: an extension change set from an Essbase outline and
                        calc script (never an edit of the default); reconcile: the pack loaded in a sandbox tenant
                        with the level-0 data reproduces the Essbase export to the cent, the dynamic ratio to its
                        retrieve, and the calc script's assignment to its stored values. That is the builder's own
                        check; the one that decides is the database's (load_source stores the source files,
                        ul.essbase_reconcile recomputes every cell from them and the proposed pack).
  Proposals             propose (agent: a draft definition and a proposal work item), approve and apply (a person).
                        The database refuses an agent that approves, activates, changes the main line or loads a
                        source, and an imported pack that does not reconcile when the database recomputes it, records
                        figures the database does not find, or changed after a person approved it.

Platform code: names no company, dimension other than the conformed roles, or Essbase application.
"""
import csv, hashlib, json, re, time, uuid
from collections import defaultdict
from decimal import Decimal, ROUND_HALF_EVEN
from fractions import Fraction as F

from .db import Session
from .pack import Loader

# ------------------------------------------------------------------------------------------------ narrative
STEP_WORDS = {'volume': 'Claim volume', 'booking': 'Bookings against the declared links', 'structure': 'Ownership and structure',
              'rate_closing': 'The closing rate', 'rate_average': 'Average and historical rates', 'rate': 'Exchange rates'}


def money(minor, scale=2, symbol='$'):
    """An exact amount from minor units at the currency's scale, no sign (the sentence carries the direction).
    Decision 99: a narrative in a scale-0 currency (yen) has no decimals; one at scale 3 has three."""
    c, scale = abs(int(minor)), int(scale)
    if scale == 0:
        return f'{symbol}{c:,}'
    return f'{symbol}{c // 10 ** scale:,}.{c % 10 ** scale:0{scale}d}'


def path_text(p):
    """A link path as a narrative writes it, and as ul.narrative_graph_check reads it back: {A -> B -> C}."""
    return '{' + ' -> '.join(p['members']) + '}'


def _safe_title(title, kind):
    """A change's title in quotes, unless it holds something the narrative check would read as a money figure."""
    t = title or ''
    nums = [int(x) for x in re.findall(r'(?<![A-Za-z_0-9])\d+', t)]
    if re.search(r'[%$€£]', t) or any(n >= 100 and not 1900 <= n <= 2100 for n in nums):
        return f'a {kind} change'
    return f'"{t}"'


def draft_narrative(t, lines_per_step=2):
    """A narrative of one attribution table (Engine.explain, explain_derived) in which every figure is cited to the
    table: the total [T], each step that moved [step], and its largest lines [Ln]. A structure step names its change
    (the change set's title); a structure or booking line writes the link path it stands on, in the same clause as its
    citation, so the database can check the path against the link table (decision 31). Deterministic: the stand-in
    for a model's text."""
    name = t['account'].replace('_', ' ')
    tot = t['total']
    if tot:
        out = [f"{name} at {t['node']} {'rose' if tot > 0 else 'fell'} by {money(tot)} [T]."]
    else:
        out = [f"{name} at {t['node']} was unchanged [T]."]
    for st in t['steps']:
        if not st['amount']:
            continue
        verb = 'added' if st['amount'] > 0 else 'cut'
        if st['id'].startswith('structure_'):
            label = f"The change {_safe_title(st.get('change'), st.get('kind', 'structure'))}"
        else:
            label = STEP_WORDS.get(st['id'], st['id'])
        s = f"{label} {verb} {money(st['amount'])} [{st['id']}]"
        ls = [l for l in t['lines'] if l['step'] == st['id']][:lines_per_step]
        parts = []
        for l in ls:
            v = 'added' if l['amount'] > 0 else 'cut'
            if l['step'] == 'booking' and l.get('issue') and l['issue'] != 'other':
                decl = path_text(l['path']) if l.get('path') else 'no link'
                parts.append(f"{l['member']} booked to {l['booked_to']} where the links declare {decl} {v} {money(l['amount'])} [{l['id']}]")
            elif l.get('path'):
                parts.append(f"{l['entity']} through {path_text(l['path'])} {v} {money(l['amount'])} [{l['id']}]")
            else:
                where = 'its own books' if l['place'] == 'own' else 'eliminations'
                parts.append(f"{l['entity']} on {where} {v} {money(l['amount'])} [{l['id']}]")
        out.append(s + ('; ' + '; '.join(parts) if parts else '') + '.')
    return ' '.join(out)


# ------------------------------------------------------------------------------------------------ Essbase parsing
UDA_CLASS = {'revenue': 'revenue', 'expense': 'expense', 'asset': 'asset', 'liability': 'liability', 'equity': 'equity',
             'statistical': 'statistical'}
NS = {'asset': 1, 'expense': 1, 'statistical': 1, 'liability': -1, 'equity': -1, 'revenue': -1}
DEFAULT_PARENT = {'revenue': 'Net_Revenue', 'expense': 'Operating_Expense', 'asset': 'Assets', 'liability': 'Liabilities',
                  'equity': 'Equity', 'statistical': 'STAT'}
MONTHS = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec']


def parse_outline(path):
    with open(path, newline='') as f:
        return [dict(r) for r in csv.DictReader(f)]


_TOK = re.compile(r'\s*(?:"([^"]+)"|(@[A-Za-z_]+)|([A-Za-z_][A-Za-z_0-9]*)|(\d+(?:\.\d+)?)|(\S))')


def parse_expr(text):
    """An Essbase member formula or assignment right-hand side: member references, numbers, + - * / and brackets.
    Returns a tree; raises ValueError on anything else (functions, cross-dimension references)."""
    toks = []
    for q, fn, name, num, ch in _TOK.findall(text.strip().rstrip(';')):
        if fn:
            raise ValueError(f'function {fn} is not converted')
        toks.append(('ref', q or name) if (q or name) else ('num', F(Decimal(num))) if num else ('op', ch))
    pos = [0]

    def peek():
        return toks[pos[0]] if pos[0] < len(toks) else ('end', None)

    def take():
        pos[0] += 1
        return toks[pos[0] - 1]

    def atom():
        k, v = take()
        if k in ('ref', 'num'):
            return (k, v)
        if (k, v) == ('op', '-'):
            return ('neg', atom())
        if (k, v) == ('op', '('):
            e = expr()
            if take() != ('op', ')'):
                raise ValueError('unbalanced brackets')
            return e
        raise ValueError(f'unexpected {v!r}')

    def term():
        e = atom()
        while peek() in (('op', '*'), ('op', '/')):
            e = (take()[1], e, atom())
        return e

    def expr():
        e = term()
        while peek() in (('op', '+'), ('op', '-')):
            e = (take()[1], e, term())
        return e
    e = expr()
    if peek()[0] != 'end':
        raise ValueError(f'unexpected {peek()[1]!r}')
    return e


def eval_expr(e, get):
    k = e[0]
    if k == 'num':
        return e[1]
    if k == 'ref':
        return F(get(e[1]))
    if k == 'neg':
        return -eval_expr(e[1], get)
    a, b = eval_expr(e[1], get), eval_expr(e[2], get)
    if a is None or b is None:
        return None
    if k == '/':
        return None if b == 0 else a / b
    return {'+': a + b, '-': a - b, '*': a * b}[k]


def expr_refs(e):
    if e[0] == 'ref':
        return {e[1]}
    if e[0] == 'num':
        return set()
    return set().union(*(expr_refs(x) for x in e[1:] if isinstance(x, tuple)))


def expr_map(e, f):
    """The same expression with each member reference renamed by f (Essbase name -> vNext code)."""
    if e[0] == 'ref':
        return ('ref', f(e[1]))
    if e[0] == 'num':
        return e
    return (e[0],) + tuple(expr_map(x, f) if isinstance(x, tuple) else x for x in e[1:])


def expr_text(e):
    if e[0] == 'num':
        return str(e[1].numerator) if e[1].denominator == 1 else str(float(e[1]))
    if e[0] == 'ref':
        return e[1]
    if e[0] == 'neg':
        return f'-({expr_text(e[1])})'
    return f'({expr_text(e[1])} {e[0]} {expr_text(e[2])})'


def parse_calc(text):
    """Statements of a calc script, each classified:
      ignored    SET commands (settings of the Essbase calculator, nothing to carry over)
      native     CALC DIM, AGG, CALC ALL: aggregation, which every hierarchy does on read
      rule       a member assignment inside its FIX scope: drafted as a rule
      flagged    anything the builder does not convert (currency conversion, DATACOPY, functions, unknown)."""
    text = re.sub(r'/\*.*?\*/', ' ', text, flags=re.S)
    out, scope, buf = [], [], ''
    for raw in text.splitlines():
        line = raw.strip()
        if not line:
            continue
        up = line.upper()
        if not buf and up.startswith('FIX'):
            scope.append(line[3:].strip())
            continue
        if not buf and up.startswith('ENDFIX'):
            scope.pop()
            continue
        buf = (buf + ' ' + line).strip()
        if not buf.endswith(';'):
            continue
        st, buf = buf, ''
        u = st.upper()
        if u.startswith('SET '):
            out.append(dict(kind='ignored', text=st, why='calculator setting'))
        elif u.startswith(('CALC DIM', 'AGG', 'CALC ALL')):
            out.append(dict(kind='native', text=st, scope=list(scope), why='aggregation: every hierarchy aggregates on read'))
        elif u.startswith('CCONV'):
            out.append(dict(kind='flagged', text=st, why='currency conversion: vNext translates by account rate type and '
                                                         'rate tables; a person maps the rate tables'))
        elif u.startswith('DATACOPY'):
            out.append(dict(kind='flagged', text=st, why='copy between scenarios: no automatic equivalent; a person decides '
                                                         'whether it is a seeding job or a driver'))
        elif re.match(r'^\s*"?[A-Za-z_][\w]*"?\s*=', st):
            target, rhs = st.split('=', 1)
            try:
                e = parse_expr(rhs)
                out.append(dict(kind='rule', text=st, scope=list(scope), target=target.strip().strip('"'), expr=e))
            except ValueError as x:
                out.append(dict(kind='flagged', text=st, why=f'assignment not converted: {x}'))
        else:
            out.append(dict(kind='flagged', text=st, why='statement not recognised'))
    return out


# ------------------------------------------------------------------------------------------------ the builder
def _udas(r):
    return [u.strip() for u in (r.get('UDA') or '').split(';') if u.strip()]


def build_pack(outline, calc_text, target, fiscal_year, prefix='ESB_', previous=None):
    """Propose an extension pack from an Essbase outline and calc script. Never edits the default: it only adds
    members, links, link types, derived dimensions and definitions; a default account is reused (not changed) when
    its name and statement class match.

    outline   rows from parse_outline; target: what the tenant has, dict(accounts={code: class or None},
              entities={codes}, reporting_currency=code, fy_start={fiscal year: first day})
    previous  last year's outline (rows from parse_outline), optional: renames and moves between the two become
              dated links (below)
    The master data graph. Essbase keeps several kinds of structure that vNext holds as typed links:
      shared members         an alternate hierarchy (essbase_account_alt, essbase_entity_alt), not a copy of the member
      attribute dimensions   a derived dimension ESB_<name> with a mapping link type from the base dimension
                             (essbase_entity_market_size: each entity to its Market_Size value)
      UDAs                   the account type UDA sets the class; every other UDA is a member of the derived dimension
                             ESB_UDA, reached by membership links (essbase_account_uda, essbase_entity_uda), many per member
      a rename               (a member last year's outline has and this year's lacks, with the same alias and parent as
                             one this year's gains) the old member is kept, retired from the fiscal year's first day, its
                             links end that day, and a lineage link new -> old (kind rename) starts that day
      a move                 (same member, another parent) the old parent link ends on the first day and the new one
                             starts there; a move is not lineage, the member is the same thing
    Anything else that differs between the two outlines is flagged for a person, not converted.
    Signs. vNext holds amounts in natural sign (debits positive); Essbase holds what users see and subtracts with
    operators. Each Essbase member m gets a display sign f(m) with vNext value = f(m) x Essbase value:
      a member with a class (UDA on it or its nearest ancestor) and children takes the class's natural sign;
      a parent with no class takes the sign its children vote for (sum of operator x child sign);
      a leaf under parent p with operator op takes f = sign(p) x op (Returns under revenue: +1, a contra).
    A link child -> parent then carries weight sign(p) x op x f(child), so vNext's sum is f(p) x the Essbase value.
    """
    flags = []
    acc = [r for r in outline if r['Dimension'] == 'Account']
    prim = [r for r in acc if r['DataStorage'] != 'Shared Member']
    shared = [r for r in acc if r['DataStorage'] == 'Shared Member']
    parent = {r['Member']: r['Parent'] for r in prim}
    op = {(r['Parent'], r['Member']): r['Consolidation'] for r in acc}
    kids = defaultdict(list)
    for r in prim:
        if r['Parent']:
            kids[r['Parent']].append(r['Member'])
    row = {r['Member']: r for r in prim}

    def own_class(m):
        return next((UDA_CLASS[u.lower()] for u in _udas(row[m]) if u.lower() in UDA_CLASS), None)

    def cls(m):
        while m:
            c = own_class(m)
            if c:
                return c
            m = parent.get(m)
        return None
    sign = {}

    def ns(m):
        """The sign of a member with children."""
        if m in sign:
            return sign[m]
        c = own_class(m)
        if c:
            sign[m] = NS[c]
            return sign[m]
        v = 0
        for k in kids[m]:
            o = op[(m, k)]
            if o == '~':
                continue
            v += (1 if o == '+' else -1) * (ns(k) if kids[k] else NS.get(cls(k), 1))
        if v == 0:
            sign[m] = NS.get(cls(m), 1)
            if any(op[(m, k)] != '~' for k in kids[m]):
                flags.append(dict(member=m, flag='sign_tie', note='children vote both ways; sign taken from the class, check it'))
        else:
            sign[m] = 1 if v > 0 else -1
        return sign[m]
    f = {}

    def walk(m, fm):
        f[m] = fm
        for k in kids[m]:
            o = op[(m, k)]
            if o == '~':
                walk(k, ns(k) if kids[k] else NS.get(cls(k), 1))
            elif kids[k]:
                walk(k, ns(k))
            else:
                f[k] = fm * (1 if o == '+' else -1)
    for r in prim:
        if not r['Parent']:
            walk(r['Member'], ns(r['Member']) if kids[r['Member']] else NS.get(cls(r['Member']), 1))
    # which members carry over: label-only members with no linked child are presentation only
    linked = lambda m: any(op[(m, k)] != '~' for k in kids[m])
    keep = [r['Member'] for r in prim if not (r['DataStorage'] == 'Label Only' and not linked(r['Member']))]
    for r in prim:
        if r['Member'] not in keep:
            flags.append(dict(member=r['Member'], flag='label_only_dropped', note='label-only member with no rolled-up child; presentation only'))
    code, members, links = {}, [], []
    for m in keep:
        c = cls(m)
        have = target['accounts']
        if kids[m]:
            code[m] = m if m not in have else prefix + m
            if m in have:
                flags.append(dict(member=m, flag='renamed', note=f'{m} already exists in the tenant; proposed as {prefix + m}'))
            members.append({'code': code[m]})
            continue
        if m in have and have[m] == c:
            code[m] = m
            flags.append(dict(member=m, flag='reused_default', note=f'reuses the existing {c} account {m} unchanged'))
        else:
            code[m] = m if m not in have else prefix + m
            if m in have:
                flags.append(dict(member=m, flag='renamed', note=f'{m} exists with class {have[m]}, Essbase says {c}; proposed as {code[m]}'))
            mem = {'code': code[m], 'class': c or 'statistical'}
            r = row[m]
            if c is None:
                flags.append(dict(member=m, flag='unclassified', note='no account type UDA on it or above it; proposed as statistical'))
            if r['DataStorage'] == 'Dynamic Calc':
                mem.update(measure='ratio' if '/' in r['Formula'] else 'money', agg='recalc')
                if '/' in r['Formula']:
                    mem['unit'] = 'PCT'
            elif c == 'statistical':
                mem.update(measure='count', unit='EA', time='last' if r['TimeBalance'] == 'Last' else 'flow')
            elif c in ('revenue', 'expense'):
                mem['cf'] = 'operating'
                flags.append(dict(member=m, flag='cash_flow_assumed', note='cash flow category assumed operating; check it'))
            else:
                flags.append(dict(member=m, flag='cash_flow_missing', note='balance sheet account with no cash flow category; a person chooses one'))
            members.append(mem)
            links.append({'type': 'account_rollup', 'from': code[m], 'to': DEFAULT_PARENT[mem['class']]})
        if f.get(m, NS.get(c, 1)) != NS.get(c, 1):
            flags.append(dict(member=m, flag='contra', note=f'held with the opposite sign to a {c} account (Essbase operator under its parent)'))
        r = row[m]
        if c in ('asset', 'liability', 'equity') and r['TimeBalance'] != 'Last' and r['DataStorage'] != 'Label Only':
            flags.append(dict(member=m, flag='time_balance', note='balance sheet account without TB Last in Essbase'))
        if c in ('revenue', 'expense') and r['TimeBalance'] == 'Last':
            flags.append(dict(member=m, flag='time_balance', note='income statement account with TB Last in Essbase'))
        if (r['Expense'] == 'E') != (c == 'expense') and r['DataStorage'] != 'Dynamic Calc':
            flags.append(dict(member=m, flag='expense_flag', note=f'Essbase expense reporting flag disagrees with class {c}'))
    for r in prim:
        m, p = r['Member'], r['Parent']
        if p and m in code and p in code and op[(p, m)] != '~':
            w = f[p] * (1 if op[(p, m)] == '+' else -1) * f[m]
            links.append({'type': 'essbase_account', 'from': code[m], 'to': code[p], 'weight': w})
    for r in shared:
        m, p = r['Member'], r['Parent']
        if op[(p, m)] != '~':
            w = f[p] * (1 if op[(p, m)] == '+' else -1) * f[m]
            links.append({'type': 'essbase_account_alt', 'from': code[m], 'to': code[p], 'weight': w})
    # entities: shared members are an alternate hierarchy, never a second member
    ent_all = [r for r in outline if r['Dimension'] == 'Entity']
    ents = [r for r in ent_all if r['DataStorage'] != 'Shared Member']
    ecode = {}
    for r in ents:
        m = r['Member']
        ecode[m] = m if m not in target['entities'] else prefix + m
        if m in target['entities']:
            flags.append(dict(member=m, flag='renamed', note=f'entity {m} exists; proposed as {ecode[m]}'))
    emembers = [{'code': ecode[r['Member']], 'attrs': {'currency': target['reporting_currency']}} for r in ents]
    for r in ents:
        if r['Parent']:
            if r['Consolidation'] != '+':
                flags.append(dict(member=r['Member'], flag='entity_operator', note=f"entity operator {r['Consolidation']} not converted"))
            else:
                links.append({'type': 'entity_rollup', 'from': ecode[r['Member']], 'to': ecode[r['Parent']]})
    eroots = [r['Member'] for r in ents if not r['Parent']]
    for r in ent_all:
        if r['DataStorage'] == 'Shared Member':
            if r['Consolidation'] == '+':
                links.append({'type': 'essbase_entity_alt', 'from': ecode[r['Member']], 'to': ecode[r['Parent']]})
            else:
                flags.append(dict(member=r['Member'], flag='entity_operator', note=f"shared entity operator {r['Consolidation']} not converted"))
    for m in eroots[1:]:
        flags.append(dict(member=m, flag='entity_alternate_root', note='an alternate entity rollup of shared members: proposed as an entity '
                          'reached only through essbase_entity_alt; a person decides whether it is a reporting group instead'))
    flags.append(dict(member='Entity', flag='currency_assumed', note=f"every entity proposed in {target['reporting_currency']}: the outline "
                      'carries no currency; a person sets each local currency'))
    flags.append(dict(member='Entity', flag='ownership_missing', note='the Essbase entity rollup is a plain sum; consolidation in vNext '
                      'needs ownership links, which a person supplies'))
    # attribute dimensions and UDAs: derived dimensions and cross-dimension link types
    base_dim = {'Account': ('Account', code), 'Entity': ('Entity', ecode)}
    attr_dims = {}
    for r in outline:
        if r['DataStorage'] == 'Attribute' and r['Parent']:
            attr_dims.setdefault(r['Dimension'], []).append(r['Member'])
    dims, xtypes, xmembers = [], [], defaultdict(list)
    for a, vals in attr_dims.items():
        dims.append({'code': prefix + a, 'role': 'derived'})
        xmembers[prefix + a] = list(vals)
    used_attr, uda_seen, uda_types = set(), [], set()
    for r in outline:
        if r['DataStorage'] in ('Shared Member', 'Attribute') or r['Dimension'] not in base_dim:
            continue
        bd, cmap = base_dim[r['Dimension']]
        if r['Member'] not in cmap:
            continue
        for assoc in [x.strip() for x in (r.get('Attribute') or '').split(';') if x.strip()]:
            a, _, v = assoc.partition(':')
            if a not in attr_dims or v not in attr_dims[a]:
                flags.append(dict(member=r['Member'], flag='attribute_unknown', note=f'association {assoc} names no attribute member'))
                continue
            typ = f'essbase_{bd.lower()}_{a.lower()}'
            used_attr.add((typ, bd, prefix + a))
            links.append({'type': typ, 'from': cmap[r['Member']], 'to': v})
        for u in _udas(r):
            if r['Dimension'] == 'Account' and u.lower() in UDA_CLASS:
                continue
            if u not in uda_seen:
                uda_seen.append(u)
            typ = f'essbase_{bd.lower()}_uda'
            uda_types.add((typ, bd))
            links.append({'type': typ, 'from': cmap[r['Member']], 'to': u})
    for typ, bd, ad in sorted(used_attr):
        xtypes.append({'code': typ, 'semantic': 'mapping', 'from': bd, 'to': ad, 'purpose': 'alternate', 'effects': ['definitions']})
    if uda_seen:
        dims.append({'code': prefix + 'UDA', 'role': 'derived'})
        xmembers[prefix + 'UDA'] = uda_seen
        for typ, bd in sorted(uda_types):
            xtypes.append({'code': typ, 'semantic': 'membership', 'from': bd, 'to': prefix + 'UDA', 'effects': ['definitions']})
    # last year's outline: renames and moves become dated links from the fiscal year's first day
    fy0 = (target.get('fy_start') or {}).get(fiscal_year)
    lineage, states, prev_names = [], [], {}
    if previous is not None:
        if fy0 is None:
            flags.append(dict(member='outline', flag='previous_outline_not_used', note=f'no first day known for FY{fiscal_year}; renames and moves not converted'))
        else:
            fy0 = str(fy0)
            pp = [r for r in previous if r['Dimension'] == 'Account' and r['DataStorage'] != 'Shared Member']
            pps = [r for r in previous if r['Dimension'] == 'Account' and r['DataStorage'] == 'Shared Member']
            ppar = {r['Member']: r['Parent'] for r in pp}
            pal = {r['Member']: r['Alias'] for r in pp}
            cal = {r['Member']: r['Alias'] for r in prim}
            removed = [m for m in ppar if m not in parent]
            added = [m for m in parent if m not in ppar]
            ren = {}
            for old in removed:
                cand = [n for n in added if pal[old] and cal.get(n) == pal[old] and parent[n] == ppar[old]]
                if len(cand) == 1 and cand[0] in code and cand[0] not in ren.values():
                    ren[old] = cand[0]
                else:
                    flags.append(dict(member=old, flag='member_removed', note='in last year\'s outline, not in this one; history needs a person '
                                      'to map it (no single member with its alias and parent)'))
            for n in added:
                if n not in ren.values():
                    flags.append(dict(member=n, flag='member_added', note='new this year'))
            back = {v: k for k, v in ren.items()}
            byname = lambda x: back.get(x, x)        # last year's name of a member this year
            fwd = lambda x: ren.get(x, x)            # this year's name of a member last year
            for old, new in ren.items():
                oc = old if old not in target['accounts'] else prefix + old
                prev_names[old] = oc
                nm = next(m for m in members if m['code'] == code[new])
                members.append(dict(nm, code=oc))
                c = cls(new)
                if c and c in DEFAULT_PARENT and not kids[new]:
                    links.append({'type': 'account_rollup', 'from': oc, 'to': DEFAULT_PARENT[c], 'to_date': fy0})
                for pr, typ in [(r, 'essbase_account') for r in pp if r['Member'] == old] + [(r, 'essbase_account_alt') for r in pps if r['Member'] == old]:
                    p_ = fwd(pr['Parent'])
                    if p_ in code and pr['Consolidation'] != '~':
                        links.append({'type': typ, 'from': oc, 'to': code[p_], 'weight': f[p_] * (1 if pr['Consolidation'] == '+' else -1) * f[new],
                                      'to_date': fy0})
                lineage.append({'type': 'essbase_account_lineage', 'from': code[new], 'to': oc, 'weight': 1, 'props': {'kind': 'rename'}, 'from_date': fy0})
                states.append({'dim': 'Account', 'code': oc, 'state': 'retired', 'from': fy0})
                flags.append(dict(member=new, flag='renamed_since_previous', note=f'{old} last year; kept as {oc}, retired from {fy0}, with a lineage link'))
            pop = {(r['Parent'], r['Member']): r['Consolidation'] for r in pp}
            for m in parent:
                if m in ppar and m in code and fwd(ppar[m]) != parent[m]:
                    op_ = pop[(ppar[m], m)]
                    p_ = fwd(ppar[m])
                    for l in links:
                        if l['type'] == 'essbase_account' and l['from'] == code[m] and l['to'] == code.get(parent[m]):
                            l['from_date'] = fy0
                    if p_ in code and op_ != '~':
                        links.append({'type': 'essbase_account', 'from': code[m], 'to': code[p_], 'to_date': fy0,
                                      'weight': f[p_] * (1 if op_ == '+' else -1) * f[m]})
                    flags.append(dict(member=m, flag='moved_since_previous', note=f'under {byname(p_)} last year, under {parent[m]} from {fy0}'))
    # periods: months of one fiscal year; quarters and the year are read from the calendar
    pmap = {m: f'FY{fiscal_year} P{i + 1:02d}' for i, m in enumerate(MONTHS)}
    # rules: member formulas and calc script assignments
    rules, calc = [], parse_calc(calc_text)
    for r in prim:
        if r['Formula']:
            try:
                e = parse_expr(r['Formula'])
                rules.append({'kind': 'rule', 'code': f"essbase_{code[r['Member']].lower()}", 'target': code[r['Member']],
                              'expr': expr_text(expr_map(e, lambda x: code.get(x, x))), 'refs': sorted(code.get(x, x) for x in expr_refs(e)), 'basis': 'essbase_view',
                              'agg': 'recalc', 'stored': False, 'source': r['Formula']})
            except ValueError as x:
                flags.append(dict(member=r['Member'], flag='formula', note=f'member formula not converted: {x}'))
    for st in calc:
        if st['kind'] == 'rule':
            t = st['target']
            rules.append({'kind': 'rule', 'code': f"essbase_calc_{code.get(t, t).lower()}", 'target': code.get(t, t),
                          'expr': expr_text(expr_map(st['expr'], lambda x: code.get(x, x))), 'refs': sorted(code.get(x, x) for x in expr_refs(st['expr'])),
                          'basis': 'essbase_view', 'scope': st['scope'], 'stored': True, 'source': st['text']})
            flags.append(dict(member=t, flag='stored_rule', note='a stored calc script result; the export holds it as data. The rule '
                              'is drafted for plan versions (calculated on read); for actuals the ledger value is loaded'))
        elif st['kind'] == 'flagged':
            flags.append(dict(member='calc', flag='calc_not_converted', note=f"{st['text']}: {st['why']}"))
    display = {code[m]: f[m] for m in keep if m in f}
    view = {'kind': 'report', 'code': 'essbase_view', 'hierarchy': 'essbase_account', 'alt_hierarchy': 'essbase_account_alt',
            'display_sign': display, 'periods': pmap,
            'source_names': dict({'Account': {m: code[m] for m in keep}, 'Entity': dict(ecode)},
                                 **({'Account_previous': prev_names} if prev_names else {})), 'entity_root': ecode[eroots[0]],
            'scenario_map': {r['Member']: r['Member'] for r in outline if r['Dimension'] == 'Scenario'}}
    pack = {
        'link_types': [
            {'code': 'essbase_account', 'semantic': 'hierarchy', 'from': 'Account', 'to': 'Account', 'purpose': 'alternate',
             'weights': 'sign_share', 'effects': ['definitions']},
            {'code': 'essbase_account_alt', 'semantic': 'hierarchy', 'from': 'Account', 'to': 'Account', 'purpose': 'alternate',
             'weights': 'sign_share', 'effects': ['definitions']},
            {'code': 'essbase_entity_alt', 'semantic': 'hierarchy', 'from': 'Entity', 'to': 'Entity', 'purpose': 'alternate',
             'effects': ['definitions']}]
        + ([{'code': 'essbase_account_lineage', 'semantic': 'lineage', 'from': 'Account', 'to': 'Account', 'props_required': ['kind']}]
           if lineage else []) + xtypes,
        'members': dict({'Account': members, 'Entity': emembers}, **xmembers),
        'links': links + lineage,
        'definitions': [view] + rules,
    }
    if dims:
        pack['dims'] = dims
    if states:
        pack['states'] = states
    return dict(pack=pack, flags=flags, display_sign=display, account_code=code, entity_code=ecode, periods=pmap,
                rules=rules, calc=[{k: v for k, v in st.items() if k != 'expr'} for st in calc])


def target_of(s, app=1):
    """What a tenant has, for the builder: account codes with their class, entity codes, reporting currency."""
    acc = dict(s.q("""select m.code, c.statement_class from ul.member m join ul.dim d on d.tenant_id = m.tenant_id and d.dim_id = m.dim_id
                      left join ul.account_class c on c.tenant_id = m.tenant_id and c.account_id = m.member_id and c.tx_to is null
                      where m.tenant_id = ul.t() and d.application_id = %s and d.role = 'account'""", (app,)))
    ents = {r[0] for r in s.q("""select m.code from ul.member m join ul.dim d on d.tenant_id = m.tenant_id and d.dim_id = m.dim_id
                                 where m.tenant_id = ul.t() and d.application_id = %s and d.role = 'entity'""", (app,))}
    rep = s.one("""select u.code from ul.application a join ul.unit u on u.tenant_id = a.tenant_id and u.unit_id = a.reporting_unit_id
                   where a.tenant_id = ul.t() and a.application_id = %s""", (app,))
    fy0 = dict(s.q("""select p.fiscal_year, p.starts from ul.period p join ul.application a on a.tenant_id = p.tenant_id and a.calendar_id = p.calendar_id
                     where p.tenant_id = ul.t() and a.application_id = %s and p.grain = 'year'""", (app,)))
    return dict(accounts=acc, entities=ents, reporting_currency=rep, fy_start=fy0)


# ------------------------------------------------------------------------------------------------ reconciliation
def parse_export(path, scale=2):
    """Essbase column export: "Period" "Scenario" "Entity" "Account" value -> {(period, entity, account): minor units}
    at the export currency's scale, half to even (decision 99; this used to truncate at two decimals)."""
    out = {}
    with open(path) as fh:
        for line in fh:
            parts = re.findall(r'"([^"]*)"|(\S+)', line)
            vals = [a or b for a, b in parts]
            if len(vals) != 5:
                continue
            per, scn, ent, acc, v = vals
            out[(per, ent, acc)] = int(Decimal(v).scaleb(scale).to_integral_value(rounding=ROUND_HALF_EVEN))
    return out


def parse_retrieve(path):
    out = {}
    with open(path) as fh:
        rd = csv.DictReader(fh, delimiter='\t')
        for r in rd:
            out[(r['Period'], r['Entity'], r['Account'])] = r['Value']
    return out


def half_even(x, places=2):
    q = x * 10 ** places
    n, r = divmod(q.numerator, q.denominator)
    if 2 * r > q.denominator or (2 * r == q.denominator and n % 2):
        n += 1
    s = '-' if n < 0 else ''
    n = abs(n)
    return f'{s}{n // 10 ** places}.{n % 10 ** places:0{places}d}'


def reconcile(built, outline, export, retrieve, default_pack, base_tenant_pack=None):
    """Load the proposed pack and the level-0 data into a new sandbox tenant (default pack + proposal, as the
    platform would hold it) and read every exported cell back through the proposal's hierarchies, time balances
    and display signs. Compares: every cell of the export to the cent (and every cell vNext computes that the
    export lacks), the dynamic ratio to the retrieve (half to even, 2 decimals), and each stored calc rule to the
    values the export holds. Returns the reconciliation record stored with the proposal."""
    t0 = time.time()
    s = Session(uuid.uuid4())
    L = Loader(s)
    L.apply(dict(default_pack, tenant='essbase-sandbox-' + str(s.tenant)[:8], principals=[{'name': 'Migration service', 'kind': 'service'}]), 'default')
    s.commit()
    L.apply(built['pack'], 'proposal'); s.commit()
    acc_rows = [r for r in outline if r['Dimension'] == 'Account']
    prim = [r for r in acc_rows if r['DataStorage'] != 'Shared Member']
    has_kids = {r['Parent'] for r in prim if r['Parent']}
    ent_all = [r for r in outline if r['Dimension'] == 'Entity']
    ent_rows = [r for r in ent_all if r['DataStorage'] != 'Shared Member']     # a shared member is not a second entity
    ent_kids = defaultdict(list)
    for r in ent_all:
        if r['Parent']:
            ent_kids[r['Parent']].append(r['Member'])
    ac, ec, pmap, disp = built['account_code'], built['entity_code'], built['periods'], built['display_sign']
    # member codes are unique per dimension only (Cost_of_Sales is also a Function member): look up by role
    by_role = lambda role: dict(s.q("""select m.code, m.member_id from ul.member m join ul.dim d on d.tenant_id = m.tenant_id and d.dim_id = m.dim_id
                                      where m.tenant_id = ul.t() and d.application_id = 1 and d.role = %s""", (role,)))
    amid, emid = by_role('account'), by_role('entity')
    fl = dict(s.q("""select m.code, m.member_id from ul.member m join ul.dim d on d.tenant_id = m.tenant_id and d.dim_id = m.dim_id
                    where m.tenant_id = ul.t() and d.role in ('flow', 'origin')"""))
    pid = dict(s.q("select label, period_id from ul.period where tenant_id = ul.t() and grain = 'period'"))
    fy = dict(s.q("select period_id, fiscal_year from ul.period where tenant_id = ul.t()"))
    cls = dict(s.q("select account_id, statement_class from ul.account_class where tenant_id = ul.t() and tx_to is null"))
    unit = {k: v for k, v in s.q("select m.member_id, (select u.unit_id from ul.unit u where u.tenant_id = ul.t() and u.code = ul.member_prop(m.member_id, 'default_unit')) from ul.member m where m.tenant_id = ul.t()") if v is not None}
    usd = s.one("select reporting_unit_id from ul.application where tenant_id = ul.t()")
    scn = s.one("select scenario_id from ul.scenario where tenant_id = ul.t() and code = 'Actual'")
    model = s.one("select model_id from ul.model where tenant_id = ul.t() and kind = 'close'")
    actor = L.actor
    # level 0: leaf entities x stored leaf accounts x months; balance-sheet balances go in as movements
    lev0 = [r['Member'] for r in prim if r['Member'] not in has_kids and r['DataStorage'] == 'Store']
    lent = [r['Member'] for r in ent_rows if r['Member'] not in ent_kids]
    tx = s.begin(actor, 'load', 'essbase level 0')
    rows = []
    for e in lent:
        for a in lev0:
            aid = amid[ac[a]]
            c = cls.get(aid)
            prev = 0
            for i, m in enumerate(MONTHS):
                v = disp[ac[a]] * export.get((m, e, a), 0)
                amt, flow = v, 'F_MVT'
                if c in ('asset', 'liability', 'equity'):
                    amt, flow, prev = v - prev, ('F_OPEN' if i == 0 else 'F_MVT'), v
                if amt:
                    p = pid[pmap[m]]
                    rows.append((s.tenant, 'actual', fy[p], tx, 1, model, scn, p, emid[ec[e]], aid, fl[flow], fl['O_LEDGER'],
                                 unit.get(aid, usd), amt, 'fact'))
    s._ensure()
    from ulp.log import op
    with op('load', source='erp_export', tx=tx, rows=len(rows)):
        s.cur.executemany("""insert into ul.claim (tenant_id, scenario_class, fiscal_year, tx, application_id, model_id, scenario_id, period_id,
                             entity_id, account_id, flow_id, origin_id, unit_id, amount, kind) values (%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s)""", rows)
        s.commit()
        s.analyze_claims('actual', {r[2] for r in rows})       # decision 116: the read that follows plans with real statistics
    # read back: claims by leaf, then the proposal's hierarchies (closure weights) and each leaf's time balance
    tb = dict(s.q("select account_id, time_balance from ul.account_class where tenant_id = ul.t() and tx_to is null"))
    base = defaultdict(int)
    for e, a, p, v in s.q("""select entity_id, account_id, period_id, sum(amount) from ul.claim where tenant_id = ul.t() and scenario_id = %s
                             group by 1, 2, 3""", (scn,)):
        base[(e, a, p)] += int(v)
    date = s.one("select max(ends) from ul.period where tenant_id = ul.t() and label = %s", (pmap['Dec'],))
    lt = dict(s.q("select code, link_type_id from ul.link_type where tenant_id = ul.t()"))
    adesc = defaultdict(dict)          # a member is a parent in the primary or the alternate (shared) rollup
    for typ in ('essbase_account', 'essbase_account_alt'):
        for d, a, n, w in s.q("select * from ul.closure(%s, %s)", (lt[typ], date)):
            adesc[a][d] = F(w)
    edesc = defaultdict(set)           # an entity is a parent in the entity rollup or in the alternate (shared) one
    for typ in ('entity_rollup', 'essbase_entity_alt'):
        for d, a, n, w in (s.q("select * from ul.closure(%s, %s)", (lt[typ], date)) if typ in lt else []):
            edesc[a].add(d)
    month_p = [pid[pmap[m]] for m in MONTHS]
    span = {m: [i] for i, m in enumerate(MONTHS)}
    for q in range(4):
        span[f'Qtr{q + 1}'] = list(range(3 * q, 3 * q + 3))
    span['YearTotal'] = list(range(12))
    lv = {}

    def leaf_val(e, a, idx):
        """vNext value of one leaf account at one leaf entity over months idx, by the leaf's time balance."""
        c, t = cls.get(a), tb.get(a)
        if c in ('asset', 'liability', 'equity'):
            return sum(base.get((e, a, month_p[i]), 0) for i in range(idx[-1] + 1))
        if t == 'last':
            return base.get((e, a, month_p[idx[-1]]), 0)
        return sum(base.get((e, a, month_p[i]), 0) for i in idx)

    def value(per, ecode, acode):
        e, a = emid[ecode], amid[acode]
        ents = [x for x in edesc.get(e, ())] + [e]
        accs = list(adesc.get(a, {}).items()) + [(a, F(1))]
        tot = F(0)
        for x in ents:
            if x in edesc:
                continue
            for y, w in accs:
                if y in adesc:
                    continue
                tot += w * leaf_val(x, y, span[per])
        return disp[acode] * tot
    keep_acc = [r['Member'] for r in prim if r['Member'] in ac and r['DataStorage'] in ('Store',)]
    diffs, cells = [], 0
    for e in [r['Member'] for r in ent_rows]:
        for a in keep_acc:
            for per in span:
                v = value(per, ec[e], ac[a])
                x = export.get((per, e, a), 0)
                cells += 1
                if v != x:
                    diffs.append(dict(period=per, entity=e, account=a, essbase=x, vnext=str(v)))
    # dynamic ratio rules against the retrieve
    rdiffs, rcells, ruled = [], 0, []
    for rule in built['rules']:
        e_ = parse_expr(rule['source'].split('=', 1)[1] if rule.get('stored') else rule['source'])
        inv = {v: k for k, v in ac.items()}
        if not rule.get('stored'):
            for (per, ent, acct), want in retrieve.items():
                if acct != inv.get(rule['target'], rule['target']):
                    continue
                got = eval_expr(e_, lambda ref: value(per, ec[ent], ac[ref]))
                rcells += 1
                if got is None or half_even(got) != want:
                    rdiffs.append(dict(period=per, entity=ent, rule=rule['code'], retrieve=want, vnext=None if got is None else half_even(got)))
        else:
            tgt = inv.get(rule['target'], rule['target'])
            for e in lent:
                for m in MONTHS:
                    got = eval_expr(e_, lambda ref: value(m, ec[e], ac[ref]))
                    rcells += 1
                    if got is None or got != export.get((m, e, tgt), 0):
                        rdiffs.append(dict(period=m, entity=e, rule=rule['code'], essbase=export.get((m, e, tgt), 0), vnext=str(got)))
        ruled.append(rule['code'])
    # export cells vNext would not produce (members the proposal dropped)
    known = {(per, e, a) for e in [r['Member'] for r in ent_rows] for a in keep_acc for per in span}
    extra = [k for k in export if k not in known]
    chk = s.q("select * from ul.run_checks(1, %s)", (date,))
    s.close()
    return dict(cells=cells, differences=len(diffs) + len(rdiffs) + len(extra), cell_differences=len(diffs),
                rule_cells=rcells, rule_differences=len(rdiffs), export_cells_not_mapped=len(extra), rules=ruled,
                sample=(diffs + rdiffs)[:10] + [dict(unmapped=list(k)) for k in extra[:5]],
                sandbox_checks=sorted({f'{c[0]}:{c[1]}' for c in chk}), sandbox_check_findings=len(chk),
                seconds=round(time.time() - t0, 1))


def source_hash(*paths):
    h = hashlib.sha256()
    for p in paths:
        with open(p, 'rb') as fh:
            h.update(fh.read())
    return h.hexdigest()


SOURCE_FILES = ('outline', 'calc', 'export', 'retrieve', 'outline_previous',     # Essbase (the last is optional)
                'companies', 'coa', 'cost_centres', 'tb', 'rates', 'roster', 'payroll')   # ERP and HR (decision 52)


def load_source(s, actor, label, files, kind='essbase'):
    """Store an imported source in the database (ul.import_source, ul.import_file): the evidence a builder pack is
    reconciled against. files: {outline, calc, export, retrieve[, outline_previous]: path}. A person or a service loads it; the database
    refuses an agent, and the files can never change afterwards. Returns (source_id, fingerprint)."""
    tx = s.begin(actor, 'load', f'import source {label}')
    sid = str(uuid.uuid4())
    s.q("insert into ul.import_source (tenant_id, source_id, kind, label, loaded_by, tx) values (ul.t(), %s, %s, %s, %s, %s)",
        (sid, kind, label, actor, tx))
    for name in [n for n in SOURCE_FILES if n in files]:
        with open(files[name], encoding='utf-8', newline='') as fh:
            s.q("insert into ul.import_file (tenant_id, source_id, name, content) values (ul.t(), %s, %s, %s)", (sid, name, fh.read()))
    s.commit()
    return sid, s.one("select ul.import_source_hash(%s)", (sid,))


def db_reconcile(s, source_id, pack):
    """The database's own reconciliation of a pack to a stored source (ul.essbase_reconcile or ul.erp_hr_reconcile,
    by the source's kind): what the guards use."""
    kind = s.one("select kind from ul.import_source where tenant_id = ul.t() and source_id = %s", (source_id,))
    fn = 'ul.erp_hr_reconcile' if kind == 'erp_hr' else 'ul.essbase_reconcile'
    return s.one(f"select {fn}(%s, %s)", (source_id, json.dumps(pack)))


# ------------------------------------------------------------------------------------------------ proposals
def principal(s, name):
    return s.one("select principal_id from ul.principal where tenant_id = ul.t() and display_name = %s", (name,))


def propose(s, agent, kind, code, body, title, app=1, submit=True):
    """An agent's proposal: a draft definition and a proposal work item it prepares (and submits). Nothing else
    changes; the database refuses an agent that activates, approves or writes the main line."""
    tx = s.begin(agent, 'config', json.dumps(body, sort_keys=True, default=str)[:100000])
    did = str(uuid.uuid4())
    body = dict(body, as_of_tx=tx) if kind == 'consolidation_journal' else body
    s.q("""insert into ul.definition (tenant_id, definition_id, kind, code, version, status, owner, application_id, schema_version, body, tx_from)
           values (ul.t(), %s, %s, %s, 1, 'draft', 'tenant', %s, 1, %s, %s)""", (did, kind, code, app, json.dumps(body, default=str), tx))
    wid = str(uuid.uuid4())
    s.q("""insert into ul.work_item (tenant_id, work_item_id, kind, natural_key, application_id, definition_id, title, status, preparer_id,
                                     owner_id, created_tx, last_tx)
           values (ul.t(), %s, 'proposal', %s, %s, %s, %s, 'draft', %s, %s, %s, %s)""",
        (wid, hashlib.sha256(f'{kind}:{code}:{tx}'.encode()).digest(), app, did, title, agent, agent, tx, tx))
    s.q("insert into ul.event (tenant_id, work_item_id, seq, tx, event, actor_id, body) values (ul.t(), %s, 0, %s, 'proposed', %s, %s)",
        (wid, tx, agent, title))
    if submit:
        event(s, wid, agent, 'submitted', 'submitted', 'submitted for review')
    return did, wid


def event(s, wid, actor, ev, to_status=None, body=None, payload=None):
    """One review event on a proposal, in a commit that names the proposal."""
    tx = s.begin(actor, 'proposal', f'{wid}:{ev}', wid)
    s.q("insert into ul.event (tenant_id, work_item_id, seq, tx, event, to_status, actor_id, body, payload) values (ul.t(), %s, 0, %s, %s, %s, %s, %s, %s)",
        (wid, tx, ev, to_status, actor, body, json.dumps(payload) if payload is not None else None))
    return tx


def activate(s, actor, definition_id):
    tx = s.begin(actor, 'config', f'activate {definition_id}')
    s.q("update ul.definition set status = 'active', activated_tx = %s where tenant_id = ul.t() and definition_id = %s", (tx, definition_id))
    return tx


def apply_pack(s, person, definition_id, wid):
    """A person applies an approved, activated extension pack: one commit that names the proposal, then 'applied'."""
    body = s.one("select body from ul.definition where tenant_id = ul.t() and definition_id = %s", (definition_id,))
    L = Loader(s, actor=person)
    L.apply(body['pack'], 'essbase extension', proposal=wid)
    s.q("insert into ul.event (tenant_id, work_item_id, seq, tx, event, to_status, actor_id, body) values (ul.t(), %s, 0, %s, 'applied', 'applied', %s, 'pack applied')",
        (wid, L.tx, person))
    return L.counts


def journals_current(e, body):
    """Whether drafted consolidation journals still match what the engine computes now (same trial balance)."""
    con = e.consolidate(body['scenario'], body['period'], [m for m in e.members_of('Entity') if e.code[m] == body['node']][0])
    now = hashlib.sha256(json.dumps(sorted((e.code[a], v) for a, v in con['tb'].items())).encode()).hexdigest()
    return now == body['tb_hash']


# ------------------------------------------------------------------------------------------------ ERP and HR onboarding
# Decision 52. A company arrives with its ERP (chart of accounts, companies, cost centres, trial balance, rates) and
# its HR system (roster, payroll register). The builder reads those files and proposes an extension pack on the
# default: members, links into the default's own link types (each ERP account placed under the default account whose
# meaning it has, so it carries that account's class, cash flow category, consolidation role and attributes), and the
# few link types the default has no place for (the ERP's own summary rollup, who reports to whom). It is a proposal
# like the Essbase builder's: an agent prepares it, the database reconciles it to the stored files
# (ul.erp_hr_reconcile), and only a person approves and applies it. What it cannot place it flags for a person.
ERP_TYPE = {'A': 'asset', 'L': 'liability', 'O': 'equity', 'R': 'revenue', 'E': 'expense'}
# by ERP account type, in order: a description that matches places the account (first match wins); IC accounts first
ERP_PLACES = {
    'A': [('ic', r'receivable|debtor', 'IC_Receivable'), ('ic', r'investment', 'Investment'),
          ('', r'accumulated depreciation|accumulated amortisation', 'Accumulated_Depreciation'), ('', r'cash|bank', 'Cash'),
          ('', r'debtor|receivable', 'Receivables'), ('', r'stock|inventor', 'Inventory'),
          ('', r'plant|machinery|equipment|property|vehicle', 'PPE'), ('', r'investment', 'Investment')],
    'L': [('ic', r'payable|creditor', 'IC_Payable'), ('', r'wage|salar|payroll', 'Accrued_Payroll'), ('', r'creditor|payable', 'Payables'),
          ('', r'loan|borrow|debt|overdraft', 'Debt')],
    'O': [('', r'share capital|capital stock|common stock', 'Share_Capital'), ('', r'retained|reserves', 'Retained_Earnings')],
    'R': [('ic', r'.', 'IC_Revenue'), ('', r'dividend', 'Dividend_Income'), ('', r'sales|fee|revenue|income', 'Revenue')],
    'E': [('ic', r'.', 'IC_Cost'), ('', r'cost of goods|cost of sales', 'COGS'), ('', r'employer|benefit|pension|social', 'Benefits'),
          ('', r'wage|salar', 'Salaries'), ('', r'rent', 'Rent'), ('', r'travel', 'Travel_Expense'), ('', r'depreciation|amortisation', 'Depreciation'),
          ('', r'interest', 'Interest'), ('', r'tax', 'Tax')]}
ERP_FALLBACK = {'E': 'Other_Opex'}          # placed by type alone: low confidence, a person decides
ERP_DEPT_FUNCTION = {'admin': 'General_Admin', 'finance': 'General_Admin', 'manufacturing': 'Cost_of_Sales', 'production': 'Cost_of_Sales',
                     'sales': 'Sales_Marketing', 'marketing': 'Sales_Marketing', 'r&d': 'Research_Development', 'engineering': 'Research_Development',
                     'operations': 'Operations', 'support': 'Operations'}


def read_csv(path):
    """A CSV export with a header row; lines starting with # are notes (the fixtures say they are synthetic)."""
    with open(path, newline='') as fh:
        return list(csv.DictReader(l for l in fh if not l.startswith('#')))


def read_erp_hr(folder):
    return {n: read_csv(f'{folder}/{f}') for n, f in (('companies', 'companies.csv'), ('coa', 'coa.csv'), ('cost_centres', 'cost_centres.csv'),
                                                      ('tb', 'tb.csv'), ('rates', 'rates.csv'), ('roster', 'roster.csv'), ('payroll', 'payroll.csv'))}


def erp_period(per, fy_start_month=1):
    """'2026-03' -> 'FY2026 P03' (a calendar fiscal year when fy_start_month is 1); OPEN is the first month."""
    if per == 'OPEN':
        return None
    y, m = int(per[:4]), int(per[5:])
    fy = y + (1 if m >= fy_start_month and fy_start_month > 1 else 0)
    return f'FY{fy} P{(m - fy_start_month) % 12 + 1:02d}'


def _day_after(d):
    from datetime import date
    return date.fromordinal(date.fromisoformat(d).toordinal() + 1).isoformat()


def build_erp_hr_pack(src, default_pack, fy_start_month=1, history=None):
    """src: read_erp_hr(folder). Returns {pack, flags, source_names, account_map}. The pack declares; nothing loads.
    history (decision 120): the customer's reported statement lines for closed months, {'lines': {default account:
    {'<company>|<period>': amount in minor units}}, 'learn': [periods], 'hold': [periods]}, one figure per company so
    two currencies never add. With it, the placement of each posting account is proved
    against those months (prove_mapping), repaired where history shows the account belongs on another line, and every
    account history cannot place, and every line that does not tie on the held-back months, is flagged for a person."""
    spec = {m['code']: m for m in default_pack['members']['Account'] if isinstance(m, dict)}
    flags, amap = [], {}
    members = defaultdict(list)
    links, trees = [], []
    co_code = {c['company']: 'C' + c['company'] for c in src['companies']}
    cur = {c['company']: c['currency'] for c in src['companies']}
    # ---- companies: entities with their currency, an IC counterparty each, the ERP's parent tree, ownership
    for c in src['companies']:
        members['Entity'].append({'code': co_code[c['company']], 'attrs': {'currency': c['currency']}})
        members['Counterparty'].append({'code': 'IC_' + co_code[c['company']], 'attrs': {'kind': 'intercompany'}})
        links.append({'type': 'counterparty_entity', 'from': 'IC_' + co_code[c['company']], 'to': co_code[c['company']]})
    kids = defaultdict(list)
    for c in src['companies']:
        kids[c['parent']].append(c['company'])
    # a company with subsidiaries is a group node holding itself and its subsidiaries' nodes (the ERP's own tree)

    def ent_tree(co):
        if not kids.get(co):
            return co_code[co]
        return {'G_' + co_code[co]: [co_code[co]] + [ent_tree(k) for k in kids[co]]}
    for top in kids['']:
        t = ent_tree(top)
        # a tree node with leaves only is a list; one with group nodes a dict of {node: children}
        def norm(x):
            (k, ch), = x.items()
            if all(isinstance(y, str) for y in ch):
                return {k: ch}
            return {k: {**{y: [] for y in ch if isinstance(y, str)}, **{kk: vv for y in ch if isinstance(y, dict) for kk, vv in norm(y).items()}}}
        trees.append({'type': 'entity_rollup', 'tree': norm(t) if isinstance(t, dict) else {t: []}})
    for c in src['companies']:
        if c['parent']:
            sh = c['owner_share'] or '1'
            links.append({'type': 'ownership', 'from': co_code[c['company']], 'to': co_code[c['parent']], 'weight': sh,
                          'props': {'method': 'full' if F(sh) > F(1, 2) else 'equity', 'voting': sh}})
    flags.append(dict(flag='needs_person', what='segment', detail='the ERP files name no segment: each entity needs entity_segment before segment reporting'))
    # ---- accounts: each posting account under the default account whose meaning it has; summary accounts as an alternate tree
    acode = {}
    for a in src['coa']:
        acode[a['account']] = ('GLS_' if a['summary'] == 'Y' else 'GL_') + a['account']
    for a in src['coa']:
        if a['summary'] == 'Y':
            members['Account'].append({'code': acode[a['account']]})
            continue
        t, ic, d = a['type'], a['intercompany'] == 'Y', a['description'].lower()
        place, conf = None, None
        for need, rx, target in ERP_PLACES.get(t, []):
            if need == 'ic' and not ic:
                continue
            if re.search(rx, d):
                place, conf = target, 'high'
                break
        if place is None and t in ERP_FALLBACK:
            place, conf = ERP_FALLBACK[t], 'low'
            flags.append(dict(flag='placed_by_type', account=a['account'], description=a['description'], placed_under=place,
                              detail='no description match: placed under the default catch-all for its type; a person confirms or moves it'))
        if place is None:
            flags.append(dict(flag='not_placed', account=a['account'], description=a['description'], detail='no default account fits; a person places it'))
            continue
        sp = {k: v for k, v in spec[place].items() if k != 'code'}
        members['Account'].append(dict(sp, code=acode[a['account']]))
        links.append({'type': 'account_rollup', 'from': acode[a['account']], 'to': place})
        amap[a['account']] = dict(code=acode[a['account']], description=a['description'], erp_type=t, default=place, confidence=conf,
                                  statement_class=sp.get('class'), role=sp.get('role', 'none'))
    for a in src['coa']:
        if a['parent']:
            links.append({'type': 'erp_account', 'from': acode[a['account']], 'to': acode[a['parent']]})
    # ---- cost centres: the ERP's tree, the company, the function its department does, the location
    ccode = {c['cost_centre']: ('CC_' if c['company'] else 'CCS_') + c['cost_centre'] for c in src['cost_centres']}
    locs = {}
    for c in src['cost_centres']:
        members['CostCentre'].append({'code': ccode[c['cost_centre']]})
        if c['parent']:
            links.append({'type': 'cc_rollup', 'from': ccode[c['cost_centre']], 'to': ccode[c['parent']]})
        if not c['company']:
            continue
        links.append({'type': 'cc_entity', 'from': ccode[c['cost_centre']], 'to': co_code[c['company']]})
        fn = ERP_DEPT_FUNCTION.get(c['department'].lower())
        if fn:
            links.append({'type': 'cc_function', 'from': ccode[c['cost_centre']], 'to': fn})
        else:
            flags.append(dict(flag='needs_person', what='function', cost_centre=c['cost_centre'], detail=f"department {c['department']} has no default function"))
        if c['location']:
            locs[c['location']] = 'LOC_' + re.sub(r'[^A-Za-z0-9]+', '_', c['location']).upper()
            links.append({'type': 'cc_location', 'from': ccode[c['cost_centre']], 'to': locs[c['location']]})
    flags.append(dict(flag='needs_person', what='profit centre and region', detail='the ERP files name no profit centre or region: cc_profit_centre and location_region stay open'))
    # ---- HR: a position per roster row (dated to the cost centre), a person in it, who reports to whom; no names are imported
    pcode, ecode = {}, {}
    for p in src['roster']:
        pcode[p['position_id']], ecode[p['employee_id']] = 'POS_' + p['position_id'], 'EMP_' + p['employee_id']
        if p['location'] and p['location'] not in locs:
            locs[p['location']] = 'LOC_' + re.sub(r'[^A-Za-z0-9]+', '_', p['location']).upper()
        members['Position'].append({'code': pcode[p['position_id']], 'attrs': {'grade': p['grade'], 'erp_fte': float(F(p['fte']))}})
        members['Person'].append({'code': ecode[p['employee_id']], 'attrs': {'annual_pay': str(Decimal(p['annual_salary']))}})
        dated = {'from_date': p['start_date']}
        if p['end_date']:
            dated['to_date'] = _day_after(p['end_date'])
        links.append(dict({'type': 'position_cc', 'from': pcode[p['position_id']], 'to': ccode[p['cost_centre']], 'weight': 1}, **dated))
        links.append(dict({'type': 'person_position', 'from': ecode[p['employee_id']], 'to': pcode[p['position_id']]}, **dated))
        if p['location']:
            links.append({'type': 'position_location', 'from': pcode[p['position_id']], 'to': locs[p['location']]})
    for p in src['roster']:
        if p['manager_id']:
            links.append({'type': 'erp_reports_to', 'from': ecode[p['employee_id']], 'to': ecode[p['manager_id']]})
    members['Location'] = [{'code': c} for c in sorted(set(locs.values()))]
    # ---- rates as the ERP holds them (to the reporting currency)
    rates = [(r['from_currency'], (erp_period(r['period'], fy_start_month) if r['period'] != '2025-12' else 'FY2025 P12'), r['closing'], r['average'])
             for r in src['rates'] if r['to_currency'] == 'USD']
    pers = sorted({t['period'] for t in src['tb']})
    names = dict(company=co_code, account=acode, cost_centre=ccode, position=pcode, employee=ecode,
                 period={p: (erp_period(p, fy_start_month) or erp_period(min(x for x in pers if x != 'OPEN'), fy_start_month)) for p in pers})
    pack = {
        'attrs': [{'dim': 'Position', 'code': 'erp_fte', 'type': 'number'}],
        'members': {k: v for k, v in members.items() if v},
        'link_types': [
            {'code': 'erp_account', 'semantic': 'hierarchy', 'from': 'Account', 'to': 'Account', 'purpose': 'alternate',
             'effects': ['mappings', 'checks', 'definitions']},
            {'code': 'erp_reports_to', 'semantic': 'hierarchy', 'from': 'Person', 'to': 'Person', 'purpose': 'management', 'sensitivity': 'personal',
             'effects': ['mappings', 'security', 'checks']}],
        'trees': trees, 'links': links, 'rates': rates,
        'definitions': [{'kind': 'report', 'code': 'erp_hr_view', 'hierarchy': 'erp_account', 'source_names': names,
                         'payroll_attr': {'attr': 'pillar_two', 'value': 'payroll'}}]}
    proof = None
    if history:
        # one figure per company and month, in the company's own currency, so two currencies never meet in a gap
        bal = defaultdict(lambda: defaultdict(int))
        cos = sorted({t['company'] for t in src['tb']})
        for t in src['tb']:
            if t['period'] != 'OPEN' and t['account'] in amap:
                bal[t['account']][f"{t['company']}|{t['period']}"] += int((Decimal(t['debit'] or 0) - Decimal(t['credit'] or 0)) * 100)
        proof = prove_mapping(bal, history['lines'], {a: m['default'] for a, m in amap.items()},
                              [f'{c}|{p}' for p in history['learn'] for c in cos], [f'{c}|{p}' for p in history['hold'] for c in cos])
        for a, frm, to in proof['moved']:
            amap[a].update(default=to, confidence='history', moved_from=frm)
            for ln in links:
                if ln['type'] == 'account_rollup' and ln['from'] == amap[a]['code']:
                    ln['to'] = to
            sp = {k: v for k, v in spec[to].items() if k != 'code'}
            for mem in members['Account']:
                if mem['code'] == amap[a]['code']:
                    mem.clear(); mem.update(dict(sp, code=amap[a]['code']))
            flags.append(dict(flag='moved_by_history', account=a, moved_from=frm, placed_under=to,
                              detail='its description placed it on one line; the reported statements of the learning months put it on this one'))
        for a in proof['not_provable']:
            if a in amap:
                flags.append(dict(flag='not_provable_from_history', account=a, placed_under=amap[a]['default'],
                                  detail='no activity, or the same amounts as another account: history cannot confirm where it belongs; a person does'))
        for ln, gap in proof['not_proved'].items():
            flags.append(dict(flag='line_not_proved', line=ln, gap=gap, detail='mapped accounts do not reproduce the reported line; an open break for a person'))
    return dict(pack=pack, flags=flags, source_names=names, account_map=amap, proof=proof)


def prove_mapping(accounts, lines, mapping, learn, hold):
    """Decision 120: an account mapping has to reproduce the past. The partition law (each account on exactly one line)
    stops a mapping losing money; it cannot tell that travel went to marketing. History can: the customer's own reported
    statement lines for closed months.

    accounts: {account: {month: amount}}, amounts in minor units. lines: {line: {month: amount}}, the reported figures.
    mapping: {account: line or None}. learn: months the proof may look at; hold: months it must not look at, used only
    to check. Steps: on the learn months, each line's gap is reported less mapped. An account is moved from its line to
    another when its history is exactly what that line lacks in every learn month (or two accounts are, together);
    failing that, the one move that shrinks the two lines' gaps most. An account whose history another account shares
    is never moved (history cannot say which of them belongs there). Repeat until the lines tie or no move helps. Then
    every line is checked on the held-back months, which the repair never saw.

    Returns mapping (repaired), moved [(account, from, to)], proved (lines that tie on learn and hold months),
    not_proved {line: {month: gap}} (left as breaks for a person), not_provable (accounts history can never place:
    no activity in any month, or exactly the same amounts as another account), ambiguous (moves refused for that reason).
    Integer arithmetic only. Nothing is written: the result is a proposal, as every builder's is."""
    months = list(learn) + list(hold)
    acc = {a: {m: int(v.get(m, 0)) for m in months} for a, v in accounts.items()}
    mp = dict(mapping)

    def gaps(ms):
        g = {ln: {m: int(lines[ln].get(m, 0)) for m in ms} for ln in lines}
        for a, ln in mp.items():
            if ln is not None and ln in g:
                for m in ms:
                    g[ln][m] -= acc.get(a, {}).get(m, 0)
        return g
    series = {a: tuple(acc[a][m] for m in learn) for a in acc}
    by_series = defaultdict(list)
    for a, sr in series.items():
        by_series[sr].append(a)
    idle = sorted(a for a in acc if all(v == 0 for v in acc[a].values()))
    twins = sorted({a for sr, xs in by_series.items() if len(xs) > 1 and any(sr) for a in xs})
    moved, ambiguous = [], set()

    def move(a, to):
        if len(by_series[series[a]]) > 1:           # history cannot say which of these accounts belongs there
            ambiguous.update(by_series[series[a]])
            for x in by_series[series[a]]:
                series[x] = None
            return False
        moved.append((a, mp[a], to))
        mp[a] = to
        return True
    for _ in range(2 * len(acc) + 1):
        g = gaps(learn)
        need = {ln: tuple(g[ln][m] for m in learn) for ln in lines if any(g[ln][m] for m in learn)}
        if not need:
            break
        acted = False
        # 1. an account whose history is exactly what a line lacks, in every learn month, belongs on that line
        for ln, gv in need.items():
            hits = [a for a, ln0 in mp.items() if ln0 != ln and series.get(a) == gv]
            if hits:
                acted = move(hits[0], ln) or True
                break
        if acted:
            continue
        # 2. two accounts that together are exactly what a line lacks
        for ln, gv in need.items():
            pool = {}
            for a, ln0 in mp.items():
                if ln0 != ln and series.get(a) and any(series[a]):
                    pool.setdefault(series[a], a)
            for sr, a in pool.items():
                rest = tuple(x - y for x, y in zip(gv, sr))
                b = pool.get(rest)
                if b is not None and b != a:
                    move(a, ln)
                    if series.get(b) is not None:
                        move(b, ln)
                    acted = True
                    break
            if acted:
                break
        if acted:
            continue
        # 3. otherwise the single move that shrinks the two lines' gaps most, summed over the learn months
        best = None
        for a, frm in mp.items():
            sr = series.get(a)
            if not sr or not any(sr):
                continue
            for to in need:
                if to == frm:
                    continue
                gain = sum(abs(g[to][m]) + (abs(g[frm][m]) if frm in g else 0) - abs(g[to][m] - sr[i])
                           - (abs(g[frm][m] + sr[i]) if frm in g else 0) for i, m in enumerate(learn))
                if gain > 0 and (best is None or gain > best[0]):
                    best = (gain, a, to)
        if best is None:
            break
        move(best[1], best[2])
    g_all = gaps(months)
    proved = sorted(ln for ln in lines if all(v == 0 for v in g_all[ln].values()))
    not_proved = {ln: {m: v for m, v in g_all[ln].items() if v} for ln in lines if ln not in proved}
    return dict(mapping=mp, moved=moved, proved=proved, not_proved=not_proved,
                not_provable=sorted(set(idle) | set(twins)), ambiguous=sorted(ambiguous))


def load_erp_tb(s, actor, src, names, scenario='Actual'):
    """Load the ERP trial balance as ledger claims after the pack is applied, through staging (decision 79): the rows are
    staged as they arrived, then derived (amount and currency), converted (period and flow: OPEN as opening balances in
    the first month), mapped through the one mapping table (company, account, cost centre, partner as IC counterparty)
    and filtered (zero balances), each a recorded step; the lines must add up to the file's own totals per currency."""
    from .engine import Engine, to_minor
    from .pack import Stager
    e = Engine(s)
    cur = {c['company']: c['currency'] for c in src['companies']}
    tx = s.begin(actor, 'config', 'ERP inbound mappings')
    dims = dict(s.q("select code, dim_id from ul.dim where tenant_id = ul.t() and application_id = %s", (e.app,)))
    system = s.one("select system_id from ul.external_system where tenant_id = ul.t() and code = 'ERP'")
    code_m = {v: k for k, v in e.code.items()}
    for field, dim, pairs in (('company', 'Entity', names['company'].items()), ('account', 'Account', names['account'].items()),
                              ('cost_centre', 'CostCentre', names['cost_centre'].items()),
                              ('partner', 'Counterparty', [(k, 'IC_' + v) for k, v in names['company'].items()])):
        for src_code, member in pairs:
            if member not in code_m or s.one("select ul.map_inbound(%s, %s, %s, '2026-12-31')", (system, field, src_code)):
                continue
            s.q("""insert into ul.mapping (tenant_id, direction, system_id, target_dim_id, source_field, source_code, target_member_id, valid, tx_from)
                   values (ul.t(), 'inbound', %s, %s, %s, %s, %s, '(,)', %s)""", (system, dims[dim], field, src_code, code_m[member], tx))
    s.commit()
    st = Stager(s, actor, 'ERP', 'trial_balance', e.app)
    # decision 99: each line in its currency's minor units (yen at scale 0, cents at 2); a line with more decimals
    # than its currency carries is refused, never truncated
    scl = {e.unit_code[u]: e.unit_scale[u] for u in e.unit_code}
    totals = {}
    for t in src['tb']:
        amt = to_minor(Decimal(t['debit']) - Decimal(t['credit']), scl[cur[t['company']]])
        totals[cur[t['company']]] = totals.get(cur[t['company']], 0) + amt
    st.stage('tb.csv', src['tb'], dict(rows=len(src['tb']), amount_by_unit=totals))
    st.step('derive', 'erp_trial_balance', lambda v: dict({k: x for k, x in v.items() if k not in ('debit', 'credit')},
                                                          amount=to_minor(Decimal(v['debit']) - Decimal(v['credit']), scl[cur[v['company']]]),
                                                          unit=cur[v['company']], scenario=scenario),
            dict(amount='(debit - credit) in minor units at the currency scale', unit='currency of the company'))
    st.step('convert', 'erp_trial_balance', lambda v: dict({k: x for k, x in v.items() if k != 'period'}, period=names['period'][v['period']],
                                                           flow='F_OPEN' if v['period'] == 'OPEN' else 'F_MVT'),
            dict(period='ERP period to month; OPEN to the first month as opening balances', periods=names['period']))
    for field, dim, target in (('company', 'Entity', 'entity'), ('account', 'Account', 'account'),
                               ('cost_centre', 'CostCentre', 'dims.CostCentre'), ('partner', 'Counterparty', 'counterparty')):
        st.map_field('erp_trial_balance', field, dim, target)
    st.step('filter', 'erp_trial_balance', lambda v: 'zero balance' if v['amount'] == 0 else v, dict(drop='zero balances'))
    st.finish()
    r = st.post()
    s.commit()
    return r['claims']
