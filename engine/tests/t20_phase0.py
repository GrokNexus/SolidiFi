"""Phase 0 safety fixes (decisions 99 to 106), each against an expected value worked out by hand or read from the
store independently, never from the engine function it checks.

  99  unit scale: a rate is quoted per major unit, a claim holds minor units. Y1,000,000 at 0.0067 is 670,000 US
      cents ($6,700.00), not 6,700; 1.000 BHD (1,000 fils) at 2.65 is 265 cents. A JPY subsidiary's translated cash
      equals round(local yen x closing rate x 100), from the rate row as stored.
  100 rate sets: with two sets and none named a read refuses; a scenario that names a set reads that set, whatever
      order the rows went in.
  101 silence made loud: rate fallbacks reported, x/0 recorded, a cycle raises, unsupported aggregation and a
      conflicting redeclaration refused, a missing dividend rate is an error and never zero.
  98  one split rule: Python split_exact equals SQL ul.spread, whatever the order of the parts, negatives included.
  102 tenant per transaction: a pooled connection carries no tenant into the next transaction; a multi-statement
      read sees one snapshot; role timeouts are set.
  103 year partitions: every fiscal year with periods has its partitions; the default partitions hold nothing.
  104 claim id index and half-even rounding in SQL.
  105 the agent guard fails closed: an agent's row is refused when no commit is open; a pack may move only a link
      type's operational settings.
  106 row security on every tenant table (scripts/check_rls.sh checks the non-superuser build).
  109 (Phase 1) a claim naming a member outside its column's dimension is refused (UL422).

Runs on its own database (PGDATABASE, default lm20).
"""
import os, sys, json, time
HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.dirname(HERE))
os.environ.setdefault('PGDATABASE', 'lm20')
from decimal import Decimal, ROUND_HALF_EVEN
from fractions import Fraction as F
import psycopg
from tests.common import build, node, finish, verify
from ulp.pack import Loader
from ulp.db import Session, connect, PG
from ulp.engine import Engine, split_exact, to_minor, rnd
from ulp.rules import Calc
from ulp.ai import money

T0 = time.time()
R = {}
OUT = dict(entities=[('HoldCo', 'USD', None, 1, 'full', 'Corporate'), ('OpsJP', 'JPY', 'HoldCo', 1, 'full', 'Japan'),
                     ('OpsUS', 'USD', 'HoldCo', 1, 'full', 'Americas')],
           locations={'APAC': ['TYO'], 'NA': ['NYC']}, ccs_per_entity=2, positions_per_cc=2,
           products={'Japan': ['P1'], 'Americas': ['P2']}, ic=[('OpsUS', 'OpsJP')], dividends=[], holding={'HoldCo': True})


def raised(fn, needle):
    assert needle and needle.strip()
    try:
        fn()
        return dict(refused=False)
    except Exception as x:
        m = str(x).split('\n')[0]
        return dict(refused=needle.lower() in m.lower(), message=m)


def sql_refused(s, sql, args, needle):
    def go():
        try:
            s.q(sql, args)
        finally:
            s.rollback()
    return raised(go, needle)


s, e, g, core_same, L = build('phase0', OUT, extension={'units': [{'code': 'BHD', 'kind': 'currency', 'scale': 3}]})
R['core_unchanged'] = core_same
u = {v: k for k, v in e.unit_code.items()}
usd, jpy, bhd = u['USD'], u['JPY'], u['BHD']
sc, p = e.scenario['Actual'], e.pid['FY2026 P06']
rs = s.one("select scenario_id from ul.scenario where tenant_id = ul.t() and purpose = 'rate_set'")
actor = s.one("select principal_id from ul.principal where tenant_id = ul.t() and kind = 'person' order by display_name limit 1")

# ---------------------------------------------------------------------------------------- 99 unit scale
a = {}
tx = s.begin(actor, 'load', 'fixed rates for the unit-scale check')
s.q("""update ul.rate set tx_to = %s where tenant_id = ul.t() and tx_to is null and period_id = %s and from_unit_id in (%s, %s)""", (tx, p, jpy, bhd))
for unit, typ, v in ((jpy, 'closing', '0.0067'), (jpy, 'average', '0.0067'), (bhd, 'closing', '2.65'), (bhd, 'average', '2.65')):
    s.q("""insert into ul.rate (tenant_id, rate_scenario_id, from_unit_id, to_unit_id, period_id, rate_type, value, tx_from)
           values (ul.t(), %s, %s, %s, %s, %s, %s, %s)""", (rs, unit, usd, p, typ, v, tx))
s.commit()
e = Engine(s)
a['yen_million_is_6700_dollars'] = e.to_rep(1_000_000, jpy, p) == 670_000
a['one_dinar_is_265_cents'] = e.to_rep(1_000, bhd, p) == 265
a['usd_unchanged'] = e.to_rep(12_345, usd, p) == 12_345
a['sql_unit_factor'] = [s.one("select ul.unit_factor(%s, %s)", (jpy, usd)), s.one("select ul.unit_factor(%s, %s)", (bhd, usd))] == [Decimal(100), Decimal('0.1')]
a['to_minor'] = (to_minor('12.34', 2), to_minor('1000', 0), to_minor(Decimal('-0.125'), 3)) == (1234, 1000, -125)
a['to_minor_refuses_a_lost_fraction'] = raised(lambda: to_minor('1.5', 0), 'more decimals')['refused']
a['money_by_scale'] = (money(1234567, 0, '¥'), money(1234, 3, 'BD'), money(-123456)) == ('¥1,234,567', 'BD1.234', '$1,234.56')
con = e.consolidate(sc, p, node(e, 'TOTAL'))
jp = node(e, 'OpsJP')
cash = e.acc['Cash']
local = sum(amt for en, ac, f, cp, unit, pid, amt in e.local_tb(sc, p) if en == jp and ac == cash)
raw = F(s.one("select value from ul.rate where tenant_id = ul.t() and tx_to is null and rate_scenario_id = %s and from_unit_id = %s and period_id = %s and rate_type = 'closing'", (rs, jpy, p)))
want = int((Decimal(local) * Decimal(str(float(raw))) * 100).to_integral_value(rounding=ROUND_HALF_EVEN))
got = sum(v for (en, ac, f, cp), v in con['tr'].items() if en == jp and ac == cash)
a['jpy_cash_translated'] = dict(local_yen=local, closing=str(raw), want_cents=want, got_cents=got, ok=got == want)
a['jpy_cash_not_100x_small'] = local != 0 and abs(got) > abs(local * raw) * 50
a['invariants'] = verify(e, con, e.cash_flow(con))
R['unit_scale'] = a

# ---------------------------------------------------------------------------------------- 100 rate sets
b = {}
tb_one_set = dict(con['tb'])
tx = s.begin(actor, 'config', 'a second rate set')
alt = s.one("select coalesce(max(scenario_id), 0) + 1 from ul.scenario where tenant_id = ul.t()")
s.q("insert into ul.scenario (tenant_id, scenario_id, application_id, code, scenario_class, purpose) values (ul.t(), %s, %s, 'Rates_Alt', 'actual', 'rate_set')", (alt, e.app))
s.q("""insert into ul.rate (tenant_id, rate_scenario_id, from_unit_id, to_unit_id, period_id, rate_type, value, tx_from)
       select tenant_id, %s, from_unit_id, to_unit_id, period_id, rate_type, value * 2, %s from ul.rate
       where tenant_id = ul.t() and tx_to is null and rate_scenario_id = %s""", (alt, tx, rs))
s.commit()
e2 = Engine(s)
b['two_sets_none_named_refused'] = raised(lambda: e2.rate(jpy, p, 'closing'), 'decision 100')['refused']
b['consolidation_refused_without_a_set'] = raised(lambda: e2.consolidate(sc, p, node(e2, 'TOTAL')), 'names no rate set')['refused']
s.rollback()
b['sql_refused_without_a_set'] = sql_refused(s, "select ul.closing_rate(%s, %s, %s, %s)", (e.app, jpy, p, sc), 'names no rate set')['refused']


def name_set(which):
    tx = s.begin(actor, 'config', f'Actual reads rate set {which}')
    if s.one("select 1 from ul.scenario_setting where tenant_id = ul.t() and scenario_id = %s and tx_to is null", (sc,)):
        s.q("update ul.scenario_setting set tx_to = %s where tenant_id = ul.t() and scenario_id = %s and tx_to is null", (tx, sc))
        s.q("""insert into ul.scenario_setting (tenant_id, scenario_id, start_period_id, actuals_through_period_id, horizon_periods, rolling,
                 leaf_grain, annual_after_period_id, inherits_from_scenario_id, rate_scenario_id, price_case_scenario_id, tx_from)
               select tenant_id, scenario_id, start_period_id, actuals_through_period_id, horizon_periods, rolling, leaf_grain, annual_after_period_id,
                      inherits_from_scenario_id, %s, price_case_scenario_id, %s
               from ul.scenario_setting where tenant_id = ul.t() and scenario_id = %s and tx_to = %s""", (which, tx, sc, tx))
    else:
        s.q("insert into ul.scenario_setting (tenant_id, scenario_id, rate_scenario_id, tx_from) values (ul.t(), %s, %s, %s)", (sc, which, tx))
    s.commit()


name_set(rs)
e3 = Engine(s)
b['named_set_gives_the_one_set_result'] = e3.consolidate(sc, p, node(e3, 'TOTAL'))['tb'] == tb_one_set
b['sql_reads_the_named_set'] = s.one("select ul.closing_rate(%s, %s, %s, %s)", (e.app, jpy, p, sc)) == Decimal('0.0067')
name_set(alt)
e4 = Engine(s)
b['other_set_gives_another_result'] = e4.consolidate(sc, p, node(e4, 'TOTAL'))['tb'] != tb_one_set
b['sql_reads_the_other_set'] = s.one("select ul.closing_rate(%s, %s, %s, %s)", (e.app, jpy, p, sc)) == Decimal('0.0134')
name_set(rs)
e = Engine(s)
R['rate_sets'] = b

# ---------------------------------------------------------------------------------------- 101 silence made loud
c = {}
con = e.consolidate(sc, p, node(e, 'TOTAL'))
c['no_breaks_on_good_data'] = con['breaks'] == []
c['rate_fallbacks_reported'] = isinstance(con['rate_fallbacks'], list)
calc = Calc(e, sc)
v = calc.ev(('/', ('num', (1, 1)), ('num', (0, 1))), 1, (None,) * 12, p)
c['division_by_zero_recorded'] = v is None and len(calc.findings) == 1 and calc.findings[0]['kind'] == 'division_by_zero'
c['cycle_in_python_raises'] = raised(lambda: e.ancestors({'parent': {1: 2, 2: 1}}, 1), 'cycle')['refused']
c['sql_fail_numeric_raises'] = sql_refused(s, "select ul.fail_numeric('stop here')", None, 'stop here')['refused']
# decision 133 made avg, min and max honoured by ledger.pivot; first and last still have no reader (members have no order yet)
c['unsupported_aggregation_refused'] = raised(lambda: L.apply({'members': {'Account': [{'code': 'First_Thing', 'class': 'statistical', 'agg': 'first'}]}}, 'test'), 'not supported yet')['refused']
s.rollback()
c['conflicting_redeclaration_refused'] = raised(lambda: L.apply({'members': {'Account': [{'code': 'Revenue', 'class': 'revenue', 'agg': 'none'}]}}, 'test'), 'already declared')['refused']
s.rollback()
c['same_redeclaration_accepted'] = not raised(lambda: L.apply({'members': {'Account': [{'code': 'Revenue', 'class': 'revenue'}]}}, 'test'), 'already declared')['refused']
s.rollback()
c['need_rate_refuses_a_missing_rate'] = sql_refused(s, "select ul.need_rate(null, 1)", None, 'no rate')['refused']
R['loud'] = c

# ---------------------------------------------------------------------------------------- 98 one split rule
d = {}


def sql_spread(total, weights, keys):
    return [a for i, a in s.q("select position_no, amount from ul.spread(%s, %s::numeric[], %s::text[]) order by position_no", (total, weights, keys))]


def py_spread(total, weights, keys):
    return split_exact([F(total) * F(w) / sum(F(x) for x in weights) for w in weights], keys)


cases = [(100, [1, 1, 1], ['x', 'y', 'z']), (100, [1, 1, 1], ['z', 'y', 'x']), (-1001, [1, 1, 1], ['a', 'b', 'c']),
         (-5, [1, 1], ['a', 'b']), (7, [2, 1, 1], ['k1', 'k2', 'k3']), (1, [1, 1, 1, 1], ['d', 'c', 'b', 'a'])]
d['python_equals_sql'] = [dict(total=t, weights=w, keys=k, py=py_spread(t, w, k), sql=sql_spread(t, w, k)) for t, w, k in cases]
d['all_equal'] = all(x['py'] == x['sql'] for x in d['python_equals_sql'])
d['cent_follows_the_key_not_the_order'] = (dict(zip(['x', 'y', 'z'], py_spread(100, [1, 1, 1], ['x', 'y', 'z'])))
                                            == dict(zip(['z', 'y', 'x'], py_spread(100, [1, 1, 1], ['z', 'y', 'x']))))
d['negative_by_absolute_value'] = split_exact([F(-1001, 3)] * 3, ['a', 'b', 'c']) == [-334, -334, -333]
s.rollback()
R['split'] = d

# ---------------------------------------------------------------------------------------- 102 tenant per transaction
t = {}
with connect('app') as cx:
    cx.execute("select set_config('ul.tenant', %s, true)", (s.tenant,))
    t['set_in_a_transaction'] = cx.execute("select count(*) from ul.period").fetchone()[0] > 0
    cx.commit()
    try:
        cx.execute("select count(*) from ul.period").fetchone()
        t['next_transaction_has_no_tenant'] = False
    except psycopg.Error as x:            # refused: unset, or left empty by the last transaction (not a uuid)
        t['next_transaction_has_no_tenant'] = dict(message=str(x).split('\n')[0], ok=True)
        cx.rollback()
s.commit()
t['session_connection_holds_no_tenant'] = s.conn.execute("select coalesce(current_setting('ul.tenant', true), '')").fetchone()[0] == ''
s.conn.rollback()
t['session_sets_it_per_transaction'] = s.one("select current_setting('ul.tenant')") == s.tenant
s.commit()
with s.read_snapshot() as rr:
    t['snapshot_is_repeatable_read'] = rr and s.one("select current_setting('transaction_isolation')") == 'repeatable read'
t['after_the_read_writes_are_read_committed'] = s.one("select current_setting('transaction_isolation')") == 'read committed'
s.commit()
s.begin(actor, 'load', 'a write before a read')
with s.read_snapshot() as rr:
    t['snapshot_stays_in_a_writing_transaction'] = rr is False
s.rollback()
settings = s.one("""select string_agg(array_to_string(setconfig, ','), ';') from pg_db_role_setting rs join pg_roles r on r.oid = rs.setrole
                    join pg_database d on d.oid = rs.setdatabase where r.rolname = 'app' and d.datname = current_database()""") or ''
t['app_timeouts'] = all(x in settings for x in ('idle_in_transaction_session_timeout=15min', 'lock_timeout=60s', 'statement_timeout=30min'))
s.commit()
R['tenant_per_transaction'] = t

# ---------------------------------------------------------------------------------------- 103, 104, 105 schema
k = {}
with psycopg.connect(user=os.environ.get('PGUSER', 'postgres'), autocommit=True, **PG) as su:
    years = [y for y, in su.execute("select distinct fiscal_year from ul.period order by 1").fetchall()]
    have = {r for r, in su.execute("select relname from pg_class where relnamespace = 'ul'::regnamespace and relname like 'claim\\_%%\\_____' escape '\\'").fetchall()}
    k['every_year_has_partitions'] = dict(years=years, ok=all(f'claim_{c}_{y}' in have for y in years for c in ('actual', 'plan', 'forecast', 'whatif')))
    k['default_partitions_empty'] = sum(su.execute(f"select count(*) from ul.claim_{c}_default").fetchone()[0]
                                        for c in ('actual', 'plan', 'forecast', 'whatif')) == 0
    k['claim_id_index'] = su.execute("select 1 from pg_indexes where schemaname = 'ul' and indexname = 'claim_by_id'").fetchone() is not None
    su.execute("set enable_seqscan = off")
    plan = '\n'.join(r for r, in su.execute("explain select * from ul.claim where tenant_id = %s and claim_id = 1", (s.tenant,)).fetchall())
    k['lookup_uses_an_index'] = 'Index' in plan and 'Seq Scan' not in plan
    k['round_half_even'] = [su.execute("select ul.round_half_even(%s, 0)", (x,)).fetchone()[0] for x in ('-2.5', '-3.5', '2.5', '0.125')] == [-2, -4, 2, 0]
# 105: an agent's commit, then a row written with no commit open: refused by its own commit's actor
agent = s.one("insert into ul.principal (tenant_id, principal_id, kind, display_name) values (ul.t(), gen_random_uuid(), 'agent', 'Agent P0') returning principal_id")
s.commit()
atx = s.begin(agent, 'proposal', 'an agent commit')
s.commit()
k['agent_row_without_open_commit_refused'] = sql_refused(
    s, """insert into ul.rate (tenant_id, rate_scenario_id, from_unit_id, to_unit_id, period_id, rate_type, value, tx_from)
          values (ul.t(), %s, %s, %s, %s, 'closing', 1, %s)""", (rs, bhd, usd, e.pid['FY2026 P01'], atx), 'AI agent cannot change')['refused']
k['pack_cannot_move_a_link_type_meaning'] = raised(lambda: L.apply({'link_type_updates': [{'code': 'cc_entity', 'semantic': 'mapping'}]}, 'test'),
                                                   'cannot be changed by a pack')['refused']
s.rollback()
R['schema'] = k

# ---------------------------------------------------------------------------------------- 109 (Phase 1) claim members
m = {}
orphan = """insert into ul.claim (tenant_id, scenario_class, fiscal_year, tx, application_id, model_id, scenario_id, period_id, entity_id,
              account_id, flow_id, origin_id, unit_id, amount, kind)
            select tenant_id, scenario_class, fiscal_year, ul.begin_commit(%s, 'load', '\\x01'), application_id, model_id, scenario_id, period_id,
                   {ent}, {acc}, flow_id, origin_id, unit_id, 1, kind
            from ul.claim where tenant_id = ul.t() and scenario_class = 'actual' and kind = 'fact' limit 1"""


def code_of(sql):
    try:
        s.q(sql, (actor,))
        return None
    except psycopg.Error as x:
        return x.sqlstate, str(x).split('\n')[0]
    finally:
        s.rollback()


m['unknown_entity_refused'] = code_of(orphan.format(ent='999999', acc='account_id'))
m['account_used_as_entity_refused'] = code_of(orphan.format(ent='account_id', acc='account_id'))
m['negative_account_refused'] = code_of(orphan.format(ent='entity_id', acc='-5'))
m['ok'] = all(v is not None and v[0] == 'UL422' and 'not a member of that dimension' in v[1] for v in
              (m['unknown_entity_refused'], m['account_used_as_entity_refused'], m['negative_account_refused']))
m['a_good_claim_still_posts'] = code_of(orphan.format(ent='entity_id', acc='account_id')) is None
R['claim_members'] = m

# ---------------------------------------------------------------------------------------- 113 (Phase 1) DuckDB bounds
import threading
from ulp import duck
dk = {}
dk['settings'] = duck.connect().execute("select current_setting('memory_limit'), current_setting('threads'), current_setting('temp_directory')").fetchone()
dk['limited'] = dk['settings'][1] == duck.THREADS and dk['settings'][2] == '' and ('GiB' in dk['settings'][0] or 'MiB' in dk['settings'][0])
# twenty reads at once: never more than READS inside, every one finishes, and a nested read in one thread holds one place
inside, most, lock, done = [0], [0], threading.Lock(), []


def one_read():
    with duck.read_slot():
        with duck.read_slot():
            with lock:
                inside[0] += 1
                most[0] = max(most[0], inside[0])
            time.sleep(0.05)
            with lock:
                inside[0] -= 1
    done.append(1)


ths = [threading.Thread(target=one_read) for _ in range(20)]
[x.start() for x in ths]
[x.join() for x in ths]
dk['most_at_once'], dk['finished'] = most[0], len(done)
dk['gate_holds'] = most[0] == duck.READS and len(done) == 20


def waits_too_long():
    held = [duck._gate.acquire() for _ in range(duck.READS)]
    try:
        with duck.read_slot(wait_s=0.1):
            pass
    finally:
        for _ in held:
            duck._gate.release()


dk['gives_up_when_full'] = raised(waits_too_long, 'consolidated reads are already running')
R['duckdb_bounds'] = dk

# ---------------------------------------------------------------------------------------- 116 (Phase 1) statistics, logs
import logging, io
from ulp.log import op, request_id
st = {}
yrs = [y for (y,) in s.q("select distinct fiscal_year from ul.claim where tenant_id = ul.t() and scenario_class = 'actual'")]
s.rollback()
st['analyzed_tables'] = s.analyze_claims('actual', yrs)
st['analyzed_each_year'] = st['analyzed_tables'] == len(yrs) and len(yrs) > 0
st['last_analyze_set'] = s.one("select count(*) from pg_stat_all_tables where schemaname = 'ul' and relname = any(%s) and last_analyze is not null",
                               (['claim_actual_' + str(y) for y in yrs],)) == len(yrs); s.rollback()
st['bad_class_refused'] = sql_refused(s, "select ul.analyze_claims(%s, %s::smallint[])", ('claim; drop table x', [2026]), 'no claim class')
buf = io.StringIO(); hd = logging.StreamHandler(buf); lg = logging.getLogger('ulp'); lg.addHandler(hd); lg.setLevel(logging.INFO)
tok = request_id.set('req-t20')
try:
    with op('probe', rows=3):
        pass
    try:
        with op('probe_fail'):
            s.q("select 1/0")
    except Exception:
        s.rollback()
finally:
    request_id.reset(tok); lg.removeHandler(hd)
lines = [json.loads(x) for x in buf.getvalue().splitlines()]
st['logs_are_json_with_request'] = (len(lines) == 2 and lines[0]['event'] == 'probe' and lines[0]['rows'] == 3 and lines[0]['ok'] is True
                                    and lines[0]['request'] == 'req-t20' and lines[1]['ok'] is False and lines[1]['sqlstate'] == '22012')
R['statistics_and_logs'] = st

# ---------------------------------------------------------------------------------------- 180 (DH0) leaf-only booking
lf = {}
mclose = s.one("select model_id from ul.model where tenant_id = ul.t() and code = 'Close'")
def book(entity_code, account='Travel_Expense'):
    tx_ = s.begin(actor, 'load', 'leaf check')
    s.q("""insert into ul.claim (tenant_id, scenario_class, fiscal_year, tx, application_id, model_id, scenario_id, period_id, entity_id,
             account_id, flow_id, origin_id, unit_id, amount, kind)
             values (ul.t(), 'actual', 2026, %s, 1, %s, %s, %s, %s, %s, %s, %s, %s, 100, 'fact')""",
        (tx_, mclose, sc, p, node(e, entity_code), s.one("""select m.member_id from ul.member m join ul.dim d on d.tenant_id = m.tenant_id
             and d.dim_id = m.dim_id where m.tenant_id = ul.t() and d.code = 'Account' and m.code = %s""", (account,)),
         e.flow['F_MVT'], e.origin['O_LEDGER'], usd))
lf['fact_on_a_parent_entity_refused'] = raised(lambda: book('S_Americas'), 'parent in its primary tree')
s.rollback()
lf['fact_on_a_parent_account_refused'] = raised(lambda: book('OpsUS', 'Operating_Expense'), 'parent in its primary tree')
s.rollback()
try:
    book('OpsUS'); s.rollback(); lf['fact_on_a_leaf_booked'] = True
except Exception as x:
    s.rollback(); lf['fact_on_a_leaf_booked'] = dict(ok=False, got=str(x)[:200])
# a required attribute: a proposed member cannot become ready without its value
cc_dim = s.one("select dim_id from ul.dim where tenant_id = ul.t() and code = 'CostCentre'")
tx_ = s.begin(actor, 'structure', 'required attribute')
aid = s.one("select coalesce(max(attr_id), 0) + 1 from ul.attr_definition where tenant_id = ul.t()")
s.q("insert into ul.attr_definition (tenant_id, attr_id, dim_id, code, data_type, required) values (ul.t(), %s, %s, 'budget_owner', 'text', true)", (aid, cc_dim))
mid = s.one("select coalesce(max(member_id), 0) + 1 from ul.member where tenant_id = ul.t()")
s.q("insert into ul.member (tenant_id, member_id, dim_id, code, created_tx) values (ul.t(), %s, %s, 'CC_REQ', %s)", (mid, cc_dim, tx_))
s.q("insert into ul.member_state (tenant_id, member_id, state, valid, tx_from) values (ul.t(), %s, 'proposed', daterange(current_date, null), %s)", (mid, tx_))
s.commit()
tx_ = s.begin(actor, 'structure', 'ready without the attribute')
lf['ready_without_a_required_attribute_refused'] = raised(lambda: s.q(
    "insert into ul.member_state (tenant_id, member_id, state, valid, tx_from) values (ul.t(), %s, 'ready', daterange(current_date + 1, null), %s)", (mid, tx_)),
    'required attribute budget_owner')
s.rollback()
# Pentatope's "Allow plan grain" (decisions 180 and 194): a plan may stand on a parent up to the measure's input level
mopex, plan_sc = s.one("select model_id from ul.model where tenant_id = ul.t() and code = 'Opex'"), e.scenario['Plan']
def plan_on(entity_code):
    tx_ = s.begin(actor, 'input', 'plan grain')
    s.q("""insert into ul.claim (tenant_id, scenario_class, fiscal_year, tx, application_id, model_id, scenario_id, period_id, entity_id,
             account_id, flow_id, origin_id, unit_id, amount, kind)
             values (ul.t(), 'plan', 2026, %s, 1, %s, %s, %s, %s, %s, %s, %s, %s, 100, 'input')""",
        (tx_, mopex, plan_sc, p, node(e, entity_code), e.acc['Rent'], e.flow['F_MVT'], e.origin['O_LEDGER'], usd))
lf['plan_on_a_parent_without_an_input_level_refused'] = raised(lambda: plan_on('S_Americas'), 'parent in its primary tree')
s.rollback()
Lq = Loader(s, actor=actor); Lq.app = 1
Lq.apply({'measure_qualifiers': [{'measure': 'Rent', 'dim': 'Entity', 'input_level': 1}]}, 'rent plans by segment'); s.commit()
try:
    plan_on('S_Americas'); s.rollback(); lf['plan_at_its_input_level_booked'] = True
except Exception as x:
    s.rollback(); lf['plan_at_its_input_level_booked'] = dict(ok=False, got=str(x)[:200])
lf['plan_above_its_input_level_refused'] = raised(lambda: plan_on('TOTAL'), 'parent in its primary tree')
s.rollback()
lf['actuals_on_a_parent_still_refused'] = raised(lambda: book('S_Americas', 'Rent'), 'parent in its primary tree')
s.rollback()
# a booked entity's first child (decision 180): the change set says where its history goes, or it is refused
people = [x[0] for x in s.q("select principal_id from ul.principal where tenant_id = ul.t() and kind = 'person' order by display_name")]
s.commit()
booked_cc = 'OpsUS'   # a leaf entity with facts (the generator's)
Lc = Loader(s, actor=actor); Lc.app = 1
Lc.apply({'members': {'Entity': [{'code': booked_cc + '_DIRECT', 'state': 'proposed'}]}}, 'direct child'); s.commit()
cc_id = lambda c: s.one("""select m.member_id from ul.member m join ul.dim d on d.tenant_id = m.tenant_id and d.dim_id = m.dim_id
                            where m.tenant_id = ul.t() and d.code = 'Entity' and m.code = %s""", (c,))
def first_child(with_lineage):
    cs = s.one("select ul.cs_open(1, 'structure', 'first child', %s, %s)", ('2026-07-01', people[0]))
    s.q("select ul.cs_add(%s, 'entity_rollup', %s, %s)", (cs, cc_id(booked_cc + '_DIRECT'), cc_id(booked_cc)))
    if with_lineage:
        s.q("select ul.cs_add(%s, 'entity_lineage', %s, %s, 1, %s)", (cs, cc_id(booked_cc), cc_id(booked_cc + '_DIRECT'), json.dumps({'kind': 'split'})))
    pv = [list(x) for x in s.q("select tree, member, children, direct from ul.cs_first_children(%s)", (cs,))]
    s.q("select ul.cs_submit(%s)", (cs,)); s.q("select ul.cs_approve(%s, %s, ul.cs_fingerprint(%s))", (cs, people[1], cs))
    s.q("select ul.cs_apply(%s, %s)", (cs, people[0]))
    return pv
lf['first_child_of_a_booked_member_without_lineage_refused'] = raised(lambda: first_child(False), 'add a direct child and a lineage link')
s.rollback()
try:
    pv = first_child(True)
    lf['first_child_with_a_direct_child_applied'] = dict(preview=pv, ok=pv == [['entity_rollup', booked_cc, [booked_cc + '_DIRECT'], booked_cc + '_DIRECT']])
except Exception as x:
    lf['first_child_with_a_direct_child_applied'] = dict(ok=False, got=str(x)[:200])
s.rollback()
R['leaf_only_booking'] = lf

# ---------------------------------------------------------------------------------------- 115 (Phase 1) migrations
import subprocess
root = os.path.dirname(os.path.dirname(HERE))
mg = subprocess.run(['sh', os.path.join(root, 'scripts', 'check_migrations.sh')], capture_output=True, text=True, cwd=root,
                    env=dict(os.environ, MIG_DB='t20mig'), timeout=600)
R['migrations'] = dict(exit_code=mg.returncode, said=(mg.stdout + mg.stderr).strip().split('\n')[-1][:300],
                       baseline_plus_migrations_equals_fresh=mg.returncode == 0 and 'equals a fresh build' in mg.stdout)

R['seconds'] = round(time.time() - T0, 1)
sys.exit(finish(R, os.path.join(os.environ.get('UL_ROOT', os.path.dirname(HERE)), 'results', 't20_phase0.json')))
