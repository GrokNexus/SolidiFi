"""Decision 236: the calculation service. Platform code: names no company, dimension or measure.

Numbers that rules and contracts make are calculated on read (decision 1) and cached per commit, never stored as the
record (ul_cache.calc_cache, rules.Calc.cache). This service keeps that cache caught up: it listens for commits (channel
ul_commit, decision 89, an empty notice) and, for every scenario whose inputs changed after its newest calculation (or
whose rules changed), calculates every model of the application at the newest commit and caches it, for the platform
and for each clearance a reader of the organisation has that is not cleared for every dimension (decision 122). A grid
read meanwhile says it is calculating (ledger.explore) and shows the newer numbers on the next read.

Usage: catch_up(session) once; or run(tenant ids) in a thread, which also looks every `poll` seconds in case a notice
was missed."""
import select, threading
import psycopg
from ulp.db import Session, PG
from ulp.engine import Engine
from ulp.rules import Calc

RANK = {'none': 0, 'internal': 1, 'personal': 2, 'restricted': 3}


def behind(s, app=1):
    """The scenarios whose newest cached calculation (for the current rules) is older than their newest input."""
    return [r[0] for r in s.q("""
        with h as (select ul.calc_rules_hash(%s) h),
        last as (select c.scenario_id, max(c.tx) tx from ul.claim c where c.tenant_id = ul.t() and c.application_id = %s and c.workspace_id is null group by 1
                 union all
                 select c.scenario_id, max(q.tx) from ul.claim_retraction q join ul.claim c on c.tenant_id = q.tenant_id and c.scenario_class = q.scenario_class
                   and c.fiscal_year = q.fiscal_year and c.claim_id = q.claim_id where q.tenant_id = ul.t() group by 1)
        select s.code from ul.scenario s join (select scenario_id, max(tx) tx from last group by 1) l on l.scenario_id = s.scenario_id
        where s.tenant_id = ul.t() and s.application_id = %s and s.purpose = 'main'
          and exists (select 1 from ul.calc_definitions(%s))
          and coalesce((select max(c.as_of_tx) from ul_cache.calc_cache c, h where c.tenant_id = ul.t() and c.scenario_id = s.scenario_id
                        and c.rule_set_hash = h.h and c.workspace_id is null and c.view_clearance is null), -1) < l.tx
        order by s.scenario_id""", (app, app, app, app))]


def views(s, app=1):
    """The clearances a calculation is also cached for: each that a person of the organisation has and that is not
    cleared for every booked dimension (decision 122)."""
    top = max([RANK.get(r[0], 0) for r in s.q("select sensitivity from ul.dim where tenant_id = ul.t() and application_id = %s and slot is not null", (app,))] or [0])
    have = {r[0] for r in s.q("select distinct clearance from ul.principal where tenant_id = ul.t() and active")}
    return sorted(c for c in have if c in ('none', 'internal', 'personal') and RANK[c] < top)


def catch_up(s, app=1):
    """Calculate and cache every scenario that is behind. Returns {scenario: cells cached}."""
    out = {}
    todo = behind(s, app)
    if not todo:
        s.commit()
        return out
    e = Engine(s)
    for sc in todo:
        out[sc] = Calc(e, sc).cache()['cells']
        for v in views(s, app):
            Calc(e, sc, view=v).cache()
        s.commit()
    return out


def run(tenants, stop=None, poll=5.0, log=None):
    """Keep the cache of these organisations caught up until stop is set."""
    stop = stop or threading.Event()
    sessions = [Session(t, clearance='restricted') for t in tenants]    # the platform service reads every sensitivity
    lc = psycopg.connect(user='app', autocommit=True, **PG)
    lc.execute('listen ul_commit')
    while not stop.is_set():
        for s in sessions:
            try:
                done = catch_up(s)
                if done and log:
                    log(f'calculated {done} for tenant {s.tenant[:8]}')
            except Exception as x:          # a failed run is retried at the next commit; the grid keeps saying calculating
                s.rollback()
                if log:
                    log(f'calculation failed for tenant {s.tenant[:8]}: {x}')
        if select.select([lc], [], [], poll)[0]:
            for _ in lc.notifies(timeout=0.05):
                pass
    lc.close()
    for s in sessions:
        s.close()


def start(tenants, poll=5.0, log=None):
    """run() in a daemon thread; returns the stop event."""
    stop = threading.Event()
    threading.Thread(target=run, args=(tenants, stop, poll, log), daemon=True, name='calcd').start()
    return stop
