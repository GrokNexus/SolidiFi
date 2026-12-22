import sys, uuid, json; sys.path.insert(0, __import__('os').environ.get('UL_ROOT', '.'))
from ulp.db import Session
from ulp.pack import Loader
from ulp.engine import Engine
from packs.default import PACK
from tests.org import master
from tests.gen import Gen
t = uuid.uuid4(); s = Session(t)
L = Loader(s); L.apply(dict(PACK, tenant='blank-'+str(t)[:8], principals=[{'name': 'Admin'}, {'name': 'Approver'}]), 'default'); s.commit()
outline = dict(entities=[('HoldCo', 'USD', None, 1, 'full', 'Corporate'), ('OpsUS', 'USD', 'HoldCo', 1, 'full', 'Americas'),
                         ('OpsEU', 'EUR', 'HoldCo', 0.8, 'full', 'Europe'), ('OpsUK', 'GBP', 'OpsEU', 0.75, 'full', 'Europe')],
               locations={'NA': ['NYC', 'SFO'], 'EMEA': ['LON', 'BER']}, ccs_per_entity=4, positions_per_cc=3,
               products={'Americas': ['P1', 'P2'], 'Europe': ['P3']}, ic=[('OpsUS', 'OpsEU'), ('OpsUK', 'OpsUS')],
               dividends=[('OpsUK', 2, 'OpsEU', 500000_00)], holding={'HoldCo': True})
L.apply(master(outline), 'org'); s.commit()
e = Engine(s); g = Gen(s, e); g.make_rates({'USD': 1, 'EUR': '1.08', 'GBP': '1.27'}); s.commit()
e = Engine(s); g.e = e
print(g.run(outline)); s.commit()
e = Engine(s)
from collections import Counter
ch = s.q("select * from ul.run_checks(1, '2026-06-30')"); print(len(ch), Counter((c[0], c[1]) for c in ch)); print(ch[:4])
p = e.pid['FY2026 P06']; sc = e.scenario['Actual']
con = e.consolidate(sc, p, [m for m in e.members_of('Entity') if e.code[m] == 'TOTAL'][0])
print('TB zero', sum(con['tb'].values()))
print({e.code[a]: v for a, v in con['tb'].items()})
print('cta', con['cta_check'])
print(json.dumps(e.cash_flow(con), default=str))
from collections import defaultdict
fxs = defaultdict(int)
for (en, a, f), v in con['lines'].items():
    fc = e.flow_code.get(f)
    if a in e.by_role['cta'] and fc != 'F_OPEN': fxs['cta_mvt'] += v
    elif fc == 'F_FX' and e.acls[a]['cf'] != 'cash': fxs['noncash_fx'] += v
    if fc == 'F_OPEN': fxs['open'] += v
print(dict(fxs))
print({k: v for k, v in con.items() if k not in ('tb', 'lines', 'elims')})
