"""Shared test helpers: build a company on its own tenant as the DML-only app role, verify statements.
Not platform code."""
import sys, uuid, json
from collections import defaultdict, Counter
sys.path.insert(0, __import__('os').environ.get('UL_ROOT', '.'))
from ulp.db import Session, catalog_fingerprint
from ulp.pack import Loader
from ulp.engine import Engine, rnd
from packs.default import PACK
from tests.org import master
from tests.gen import Gen
from fractions import Fraction as F
from datetime import date


def publish(pack):
    """The vendor publishes a pack release (decision 51): as the platform owner, never through the tenant's app role."""
    import os, psycopg
    from ulp.db import PG
    vp = pack['vendor_pack']
    with psycopg.connect(user=os.environ.get('PGUSER', 'postgres'), autocommit=True, **PG) as c:
        c.execute("""insert into ul.vendor_pack_release (pack_code, version, manifest_sha256, industry)
                     values (%s, %s, sha256(convert_to(%s::jsonb::text, 'utf8')), %s) on conflict do nothing""",
                  (vp['code'], vp['version'], json.dumps(pack, sort_keys=True), vp.get('industry', vp['code'])))


def build(name, outline, extension=None, plants=(), base_rates=None, clearance=None, data=True, ext_master=None, hook=None, pre=None):
    """Default pack, then the company's master data, then its extension pack (declarations only), then data.
    Returns session, engine, and whether the core catalog is unchanged."""
    fp0 = catalog_fingerprint()
    t = uuid.uuid4()
    s = Session(t, clearance=clearance)
    L = Loader(s)
    L.apply(dict(PACK, tenant=f'{name}-{str(t)[:8]}', principals=[{'name': 'Admin'}, {'name': 'Approver'}, {'name': 'Planner'}]), 'default')
    s.commit()
    if extension:
        for part in (extension if isinstance(extension, list) else [extension]):
            if 'vendor_pack' in part:
                publish(part)
            if part.get('_before_master'):
                L.apply(part, 'extension'); s.commit()
    L.apply(master(outline), 'master'); s.commit()
    if extension:
        for part in (extension if isinstance(extension, list) else [extension]):
            if not part.get('_before_master'):
                L.apply(part, 'extension'); s.commit()
    if ext_master:
        L.apply(ext_master, 'extension master data'); s.commit()
    e = Engine(s)
    g = None
    if data:
        g = Gen(s, e)
        g.make_rates(base_rates or {'USD': 1, 'EUR': '1.08', 'GBP': '1.27', 'JPY': '0.0067', 'CAD': '0.74', 'BRL': '0.19', 'INR': '0.012', 'SGD': '0.74'})
        s.commit()
        e = Engine(s); g.e = e
        if pre:
            pre(g, e)
        g.run(outline, plants=plants); s.commit()
        if hook:
            hook(g, e); g.flush(); s.commit()
        e = Engine(s)
    return s, e, g, fp0 == catalog_fingerprint(), L


def node(e, code):
    return [m for m in e.members_of('Entity') if e.code[m] == code][0]


def verify(e, con, cf):
    """The invariants every consolidation must meet. Returns a dict of named booleans."""
    out = {}
    out['tb_zero'] = sum(con['tb'].values()) == 0
    out['cta_check'] = all(v[2] for v in con['cta_check'].values())
    out['cash_identity'] = cf['identity_ok']
    out['rounding_small'] = cf['rounding_small']
    # translated closing-rate balances equal round(local balance x closing rate), recomputed independently
    tr = defaultdict(int)
    for (en, a, f, cp), v in con['tr'].items():
        if e.acls[a]['rate'] == 'closing':
            tr[(en, a, cp)] += v
    loc = defaultdict(int)
    unit = {}
    # a sold entity is checked at the rates of its disposal month, through that month
    dp = {e.m_by_code(c) if hasattr(e, 'm_by_code') else [m for m in e.code if e.code[m] == c][0]:
          [p[0] for p in e.periods if p[4] <= date.fromisoformat(d) <= p[5]][0] for c, d in con.get('disposed', {}).items()}
    fcc = {[m for m in e.code if e.code[m] == c][0]: v for c, v in con.get('fcc', {}).items()}
    hyper = {[m for m in e.code if e.code[m] == c][0] for c in con.get('hyper', {})}
    for per in {con['period']} | set(dp.values()):
        for en, a, f, cp, u, pid, amt in e.local_tb(con['scenario'], per, con.get('book_view')):
            # an entity that left the group in an earlier fiscal year carries nothing into this year's statements
            if e.code[en] in con.get('disposed_earlier_year', {}):
                continue
            if e.acls[a]['rate'] == 'closing' and en in con['ents'] and dp.get(en, con['period']) == per and en not in hyper:
                if en in fcc and u == fcc[en][1]:        # a change of currency: the old amount at the frozen cross rate
                    amt, u = F(amt) * fcc[en][3], fcc[en][2]
                loc[(en, a, cp)] += amt
                unit[en] = u
    prop = {[m for m in e.code if e.code[m] == c][0]: F(v) for c, v in con.get('proportional', {}).items()}   # joint operations at their share
    bad = [k for k, v in loc.items() if rnd(F(v) * prop.get(k[0], 1) * e.rate(unit[k[0]], dp.get(k[0], con['period']), 'closing')) != tr.get(k, 0)]
    out['bs_at_closing'] = not bad
    # statements from the tb by statement class
    st = defaultdict(int)
    for a, v in con['tb'].items():
        st[e.acls[a]['cls']] += v
    out['bs_balances'] = st['asset'] + st['liability'] + st['equity'] + st['revenue'] + st['expense'] == 0
    return out


def statements(e, con):
    st = defaultdict(int)
    for a, v in con['tb'].items():
        st[e.acls[a]['cls']] += v
    ni = -(st['revenue'] + st['expense'])
    return dict(assets=st['asset'], liabilities=-st['liability'], equity=-st['equity'], net_income=ni,
                check=st['asset'] + st['liability'] + st['equity'] - ni)


def checks(s, e, date, scenario=None, period=None, cs=None):
    if scenario:
        s.q("select ul.observe(%s, %s, %s)", (e.app, scenario, period))
    return s.q("select * from ul.run_checks(%s, %s, %s, %s, %s)", (e.app, date, cs, scenario, period))


# ---------------------------------------------------------------------------------------------- a test's verdict
# Every test writes "pass" (or "ok") at the top of each result file it writes; tests/run_all.py fails a test whose
# file says false or has neither, whatever its exit code. These two helpers give the tests that recorded only their
# figures (t01 to t05, t08) the same verdict.
def verdict(res, expect_false=(), info=(), extra=None):
    """Pass when every boolean the test recorded is true, except the paths in expect_false (which must be false) and
    keys named in info (figures, not checks), and every extra condition holds. Returns (pass, failed paths)."""
    failed = []
    seen = [0]

    def walk(x, p):
        if isinstance(x, dict):
            for k, v in x.items():
                if k in info or k in ('pass', 'failed_checks'):
                    continue
                walk(v, f'{p}/{k}')
        elif isinstance(x, list):
            for i, v in enumerate(x):
                walk(v, f'{p}[{i}]')
        elif isinstance(x, bool):
            seen[0] += 1
            want = not any(p.endswith(s) for s in expect_false)
            if x != want:
                failed.append(p)
    walk(res, '')
    for name, ok in (extra or {}).items():
        seen[0] += 1
        if not ok:
            failed.append(name)
    if not seen[0]:                       # P0.9: a result that checked nothing does not pass
        failed.append('no checks recorded')
    return not failed, failed


def finish(res, path, **kw):
    """Write the result file with its verdict; return the exit code (0 pass, 1 fail)."""
    res['pass'], res['failed_checks'] = verdict(res, **kw)
    with open(path, 'w') as f:
        f.write(json.dumps(res, indent=1, default=str))
    print('PASS' if res['pass'] else 'FAIL ' + ', '.join(res['failed_checks']), flush=True)
    return 0 if res['pass'] else 1
