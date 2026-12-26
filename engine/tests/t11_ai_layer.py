"""The AI layer (platform-v3.md section 16): every number exact, every proposal checked, no agent approval.

Round 3's group (t09's load, S = 0: an acquisition, a step acquisition, impairments, a partial sale, a purchase from
the NCI, a loss of control, five currencies) is the data. Sections:
  1 attribution   Engine.explain between consecutive months around every round-3 event and across the year:
                  for every account that moved, the steps' exact sum equals the engine's exact change and the
                  rounded table adds up to the reported change to the cent
  2 isolation     a rate restatement moves only the rate steps; a staged ownership change (change set) moves only
                  structure; a correction posted in an adjustment book moves only volume, by exactly amount x rate
  3 narrative     draft_narrative passes ul.narrative_check for every table; seven kinds of wrong narrative are
                  refused; the explained event on a variance item takes only a checked narrative ending at the
                  anchored number; an agent cannot approve the item
  4 journals      Engine.consolidation_journals at P03, P06, P09, P12: every journal balances, eliminations equal the
                  engine's, entity lines + journals rebuild the consolidated TB, cash flow adjustments equal the cash
                  flow; proposed by an agent; agent approval and activation refused; a person approves; posting an
                  elimination claim is refused; the draft goes stale after a correction and its approval is refused
  5 essbase       the synthetic Essbase fixture (tests/essbase_fixture.py, NOT real Essbase): the proposed pack
                  reconciles to the export to the cent, the ratio to the retrieve, the calc rule to its stored
                  values; two wrong mappings fail and are refused at submission and activation; the agent cannot
                  write the pack itself; a person approves, activates and applies it; core catalog, the reused
                  default accounts and the round-3 consolidated TB are unchanged. The graph: the attribute dimension
                  becomes a mapping link type, UDAs membership links, shared entities an alternate hierarchy that
                  reconciles (dropping it is detected), last year's rename a lineage link and its move two dated
                  parent links, both checked by the database against last year's stored outline (a forged rename or
                  move is refused); after applying, the tenant reads Freight under Opex in 2025 and Cost_of_Sales
                  in 2026 and the old member is retired
  6 graph         a company built for the master data graph (t01's outline, misbookings planted, four change sets on
                  one day): one structure step per change set naming it; a booking step only where the view reads
                  the booked member (position misbookings are notes in the consolidation and position views, lines
                  in the cost centre view); every table exact; explanations run as the reader (the controller is
                  refused the group and the personal position view, and sees Europe exactly as an unscoped read);
                  the narrative cites the link path behind each structure and booking line and the database refuses
                  a forged, late or missing path and a personal member or attribute for an uncleared reader; the
                  explained event is checked for the item's owner (refused for the controller, accepted for HR)
Runs on its own database (PGDATABASE, default lm11).
"""
import os, sys, json, time, copy, uuid
os.environ.setdefault('PGDATABASE', 'lm11')
HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
sys.path.insert(0, os.path.dirname(HERE))
from datetime import timedelta, date as date_type
from fractions import Fraction as F
from collections import Counter
import t09_prior_year as t9
import essbase_fixture
from tests.common import node
from tests.gen import Gen
from ulp import ai
from ulp.db import catalog_fingerprint
from ulp.engine import Engine, rnd
from ulp.pack import Loader
from packs.default import PACK

R = {}
T0 = time.time()


def refused(s, fn, needle):
    """Run fn; True when the database refuses it with a message containing needle."""
    assert needle and needle.strip(), 'a refusal check names the message it expects (P0.9: an empty one passes on any error)'
    s.commit()
    try:
        fn()
        s.commit()
        return False
    except Exception as ex:
        s.rollback()
        return needle.lower() in str(ex).lower()


L = t9.load(0)
s, e, per, SCN, ADM, APR = (L[k] for k in ('sess', 'e', 'per', 'SCN', 'ADM', 'APR'))
st = t9.st
TOT = node(e, 'TOTAL')
s.q("insert into ul.principal (tenant_id, principal_id, kind, display_name) values (ul.t(), gen_random_uuid(), 'agent', 'Assistant')")
s.commit()
AGENT = ai.principal(s, 'Assistant')


def grant_agent(sess, actor, root='TOTAL', on=date_type(2026, 6, 30)):
    # decision 72: an agent acts only where its responsibility links give it capabilities
    from ulp.pack import Loader
    lx = Loader(sess, actor=actor); lx.app = 1
    lx.apply({'links': [{'type': 'entity_controller', 'from': root, 'to': 'Assistant',
                         'props': {'access': 'read', 'capabilities': ['explain', 'propose_journal', 'propose_input', 'propose_structure', 'allocate']}}]},
             'agent capabilities')
    sess.commit()
    sess.one("select ul.derive_security(1, %s)", (on,)); sess.commit()


grant_agent(s, ADM)
R['load_s'] = round(time.time() - T0, 1)

# ---------------------------------------------------------------------------------------------- 1 attribution
events = {'step_acquisition (d2)': st.d2, 'acquisition (d)': st.d, 'nci_purchase_B (e2)': st.e2, 'loss_of_control (L)': st.L,
          'partial_sale_A (k)': st.k, 'impairments (imp)': st.imp}
pairs = sorted({(m - 1, m) for m in events.values() if m > 1} | {(1, 12)})
att, worst, tables_all = {}, 0, []
for a_, b_ in pairs:
    t1 = time.time()
    r = e.explain(dict(scenario=SCN, period=per[a_]), dict(scenario=SCN, period=per[b_]), TOT)
    bad = sorted(e.code[a] for a, c in r['checks'].items() if not (c['exact_steps_equal_engine'] and c['table_sums_to_reported']))
    mx = max((abs(c['rounding']) for c in r['checks'].values()), default=0)
    worst = max(worst, mx)
    att[f'P{a_:02d}->P{b_:02d}'] = dict(accounts=len(r['tables']), failed=bad, max_rounding_cents=mx,
                                         lines=sum(c['lines'] for c in r['checks'].values()), seconds=round(time.time() - t1, 1),
                                         steps_used=sorted({x['step'] for t in r['tables'].values() for x in t['lines']}))
    tables_all += [t for t in r['tables'].values()]
R['attribution'] = dict(pairs=att, events={k: f'P{v:02d}' for k, v in events.items()}, max_rounding_cents=worst)
R['attribution']['pass'] = all(not v['failed'] for v in att.values()) and bool(att)

# ---------------------------------------------------------------------------------------------- 3 narrative
def check(t, text):
    return [list(x) for x in s.q("select * from ul.narrative_check(%s, %s)", (json.dumps(t), text))]


good_fail = []
for t in tables_all:
    txt = ai.draft_narrative(t)
    c = check(t, txt)
    if c:
        good_fail.append(dict(account=t['account'], text=txt, findings=c))
# wrong narratives, built from one table that has two moving steps
t = max(tables_all, key=lambda t: (sum(1 for x in t['steps'] if x['amount']), abs(t['total'])))
txt = ai.draft_narrative(t)
l1 = t['lines'][0]
st_ids = [x for x in t['steps'] if x['amount']]
big = max(st_ids, key=lambda x: abs(x['amount']))
wrong = {
    'figure_mismatch': txt.replace(ai.money(l1['amount']) + f" [{l1['id']}]", ai.money(l1['amount'] + 100_00) + f" [{l1['id']}]", 1),
    'sign_mismatch': txt.replace(('added ' if l1['amount'] > 0 else 'cut ') + ai.money(l1['amount']) + f" [{l1['id']}]",
                                 ('cut ' if l1['amount'] > 0 else 'added ') + ai.money(l1['amount']) + f" [{l1['id']}]", 1),
    'uncited_figure': txt.replace(f" [{l1['id']}]", '', 1),
    'unknown_citation': txt.replace(f"[{l1['id']}]", '[L999]', 1),
    'material_step_not_cited': ' '.join(x for x in txt.split('. ') if f"[{big['id']}]" not in x).rstrip('.') + '.',
    'table_lines': None,
    'invented_total': f"{t['account']} moved by {ai.money(t['total'] * 2)} [T].",
}
wrong_res = {}
for k, v in wrong.items():
    if k == 'table_lines':
        tt = copy.deepcopy(t)
        tt['lines'][0]['amount'] += 500
        c = check(tt, txt)
    else:
        c = check(t, v)
    codes = sorted({x[0] for x in c})
    want = 'figure_mismatch' if k == 'invented_total' else k
    wrong_res[k] = dict(refused=bool(c), codes=codes, expected_code_found=want in codes)
# the explained event on a variance item
acc = e.by_role['nci_equity'][0]
tv = [x for x in tables_all if x['account'] == e.code[acc]][-1]
ns = s.one("select normal_sign from ul.account_class where tenant_id = ul.t() and account_id = %s and tx_to is null", (acc,))
tx = s.begin(ADM, 'config', 'variance definition')
vdef = s.one("""insert into ul.definition (tenant_id, definition_id, kind, code, version, status, owner, application_id, schema_version, body, tx_from, activated_tx)
                values (ul.t(), gen_random_uuid(), 'variance', 'month_on_month', 1, 'active', 'tenant', 1, 1, '{}', %s, %s) returning definition_id""", (tx, tx))
s.commit()
tx = s.begin(AGENT, 'config', 'variance item')
wid = s.one("""insert into ul.work_item (tenant_id, work_item_id, kind, natural_key, application_id, definition_id, scenario_id, period_id,
                                         account_id, anchor_tx, anchor_value, title, status, preparer_id, created_tx, last_tx)
               values (ul.t(), gen_random_uuid(), 'variance_item', 'nci-12', 1, %s, %s, %s, %s, %s, %s, 'NCI equity month on month', 'open', %s, %s, %s)
               returning work_item_id""", (vdef, SCN, per[12], acc, tx, tv['to_value'] * ns, AGENT, tx, tx))
s.commit()
ev_ok = not refused(s, lambda: ai.event(s, wid, AGENT, 'explained', 'explained', ai.draft_narrative(tv), {'table': tv}), 'zzz')
ev_bad = refused(s, lambda: ai.event(s, wid, AGENT, 'explained', 'explained', wrong['uncited_figure'] if tv is t else
                                     ai.draft_narrative(tv).replace(' [T]', '', 1), {'table': tv}), 'narrative refused')
ev_notable = refused(s, lambda: ai.event(s, wid, AGENT, 'explained', 'explained', ai.draft_narrative(tv), None), 'attribution table')
tv2 = dict(tv, to_value=tv['to_value'] + 1, total=tv['total'] + 1, rounding=tv['rounding'] + 1)
ev_anchor = refused(s, lambda: ai.event(s, wid, AGENT, 'explained', 'explained', ai.draft_narrative(tv2), {'table': tv2}), 'anchored')
agent_appr = refused(s, lambda: ai.event(s, wid, AGENT, 'approved', 'approved'), 'AI agent cannot record approved')
person_appr = not refused(s, lambda: ai.event(s, wid, APR, 'approved', 'approved'), 'zzz')
R['narrative'] = dict(tables=len(tables_all), drafted_pass=len(tables_all) - len(good_fail), drafted_fail=good_fail[:3],
                      sample=dict(account=t['account'], text=txt), wrong=wrong_res,
                      explained_event=dict(accepted_checked=ev_ok, refused_bad_narrative=ev_bad, refused_without_table=ev_notable,
                                           refused_wrong_anchor=ev_anchor, agent_approval_refused=agent_appr, person_approval=person_appr))
R['narrative']['pass'] = (not good_fail and all(v['refused'] and v['expected_code_found'] for v in wrong_res.values())
                          and ev_ok and ev_bad and ev_notable and ev_anchor and agent_appr and person_appr)

# ---------------------------------------------------------------------------------------------- 2 isolation
iso = {}
# (a) a rate restatement: December's closing rate of one currency 1% higher, read by a new engine
H = node(e, 'H')
uH = e.entity_currency()[H]
old = e.rate(uH, per[12], 'closing')
rs = s.one("select scenario_id from ul.scenario where tenant_id = ul.t() and purpose = 'rate_set'")
tx = s.begin(ADM, 'load', 'rate restatement')
s.q("update ul.rate set tx_to = %s where tenant_id = ul.t() and from_unit_id = %s and period_id = %s and rate_type = 'closing' and tx_to is null",
    (tx, uH, per[12]))
s.q("insert into ul.rate (tenant_id, rate_scenario_id, from_unit_id, to_unit_id, period_id, rate_type, value, tx_from) values (ul.t(), %s, %s, %s, %s, 'closing', %s, %s)",
    (rs, uH, e.rep_unit, per[12], float(old * F(101, 100)), tx))
s.commit()
e2 = Engine(s)
r = e.explain(dict(scenario=SCN, period=per[12], engine=e), dict(scenario=SCN, period=per[12], engine=e2), TOT)
by = Counter()
for tt in r['tables'].values():
    for x in tt['steps']:
        by[x['id']] += abs(x['amount'])
iso['rate_restatement'] = dict(currency=e.unit_code[uH], accounts=len(r['tables']), abs_by_step=dict(by),
                               checks_pass=all(c['exact_steps_equal_engine'] and c['table_sums_to_reported'] for c in r['checks'].values()))
iso['rate_restatement']['pass'] = iso['rate_restatement']['checks_pass'] and by['volume'] == 0 and sum(v for k, v in by.items() if k.startswith('structure')) == 0 and by['rate_closing'] > 0
e = e2
# (b) a staged ownership change: H's holding moves from its current share to +10 points from P07, previewed
d7 = e.pend[per[6]] + timedelta(days=1)
inv = e.structure(d7)['parent'][H]
lk, w = s.q("""select l.link_id, l.weight from ul.link l join ul.link_type t on t.tenant_id = l.tenant_id and t.link_type_id = l.link_type_id
              where l.tenant_id = ul.t() and t.code = 'ownership' and l.from_member_id = %s and l.tx_to is null and l.change_set_id is null""", (H,))[0]
w2 = round(float(w) + (0.1 if float(w) <= 0.85 else -0.1), 4)
cs = s.one("select ul.cs_open(1, 'ownership', 'H ownership change', %s, %s)", (d7, ADM))
s.q("select ul.cs_move(%s, 'ownership', %s::int, %s::int, %s::numeric, %s::jsonb)", (cs, H, inv, w2, json.dumps({'method': 'full', 'voting': w2})))
s.commit()
r = e.explain(dict(scenario=SCN, period=per[12]), dict(scenario=SCN, period=per[12], cs=cs), TOT)
by = Counter()
for tt in r['tables'].values():
    for x in tt['steps']:
        by[x['id']] += abs(x['amount'])
nci = r['tables'].get(e.by_role['nci_equity'][0])
iso['ownership_preview'] = dict(share=f'{float(w):.2f} -> {w2:.2f}', from_month='P07', accounts=len(r['tables']), abs_by_step=dict(by),
                                nci_equity_change=nci and nci['total'],
                                checks_pass=all(c['exact_steps_equal_engine'] and c['table_sums_to_reported'] for c in r['checks'].values()))
iso['ownership_preview']['pass'] = (iso['ownership_preview']['checks_pass'] and by['volume'] == 0 and by['rate_closing'] == 0
                                    and by['rate_average'] == 0 and sum(v for k, v in by.items() if k.startswith('structure')) > 0
                                    and list(by).count('structure_1') == 1 and r['items'] and str(r['items'][0]['change_set']) == str(cs))

# ---------------------------------------------------------------------------------------------- 4 journals
J = {}
for m in (3, 6, 9, 12):
    t1 = time.time()
    j = e.consolidation_journals(SCN, per[m], TOT)
    J[f'P{m:02d}'] = dict(checks=j['checks'], blockers=j['blockers'], journals=dict(Counter(f"{x['type']}:{x['kind']}" for x in j['journals'])),
                          lines=sum(len(x['lines']) for x in j['journals']), seconds=round(time.time() - t1, 2))
jr = dict(by_month=J, all_checks=all(all(v['checks'].values()) for v in J.values()))
body = dict(j, scenario=SCN, period=per[12], node='TOTAL')
did, jw = ai.propose(s, AGENT, 'consolidation_journal', 'consolidation_journals_p12', body, 'Consolidation journals, December')
s.commit()
jr['agent_approval_refused'] = refused(s, lambda: ai.event(s, jw, AGENT, 'approved', 'approved'), 'AI agent cannot record approved')
jr['agent_activation_refused'] = refused(s, lambda: ai.activate(s, AGENT, did), 'AI agent cannot')
jr['person_approval'] = not refused(s, lambda: ai.event(s, jw, APR, 'approved', 'approved'), 'zzz')
elim_o = e.origin['O_ELIM']


def post_elim(actor):
    tx = s.begin(actor, 'load', 'elimination claim')
    s.q("""insert into ul.claim (tenant_id, scenario_class, fiscal_year, tx, application_id, model_id, scenario_id, period_id, entity_id,
                                 account_id, flow_id, origin_id, unit_id, amount, kind)
           select ul.t(), 'actual', fiscal_year, %s, 1, (select model_id from ul.model where tenant_id = ul.t() and kind = 'close'), %s, period_id,
                  %s, %s, %s, %s, %s, 100, 'fact' from ul.period where tenant_id = ul.t() and period_id = %s""",
        (tx, SCN, H, e.by_role['ic_payable'][0], e.flow['F_MVT'], elim_o, uH, per[12]))
jr['person_posting_elimination_refused'] = refused(s, lambda: post_elim(ADM), 'origin')
jr['agent_posting_claim_refused'] = refused(s, lambda: post_elim(AGENT), 'AI agent cannot write')
# a second draft, then a correction: the draft is stale and its approval is refused
did2, jw2 = ai.propose(s, AGENT, 'consolidation_journal', 'consolidation_journals_p12_b', body, 'Consolidation journals, December (2)')
s.commit()
X = 1_234_567_89
g = Gen(s, e)
before_ledger = e.consolidate(SCN, per[12], TOT, book_view='LEDGER')['tb']
g.post('H', 'Revenue', -X, per[12], flow='F_MVT', book='MGMT_ADJ')
g.post('H', 'Receivables', X, per[12], flow='F_MVT', book='MGMT_ADJ')
g.flush(); s.commit()
jr['stale_detected_by_service'] = not ai.journals_current(e, body)
jr['stale_approval_refused'] = refused(s, lambda: ai.event(s, jw2, APR, 'approved', 'approved'), 'stale')
jr['pass'] = (jr['all_checks'] and all(not v['blockers'] for v in J.values()) and jr['agent_approval_refused'] and jr['agent_activation_refused']
              and jr['person_approval'] and jr['person_posting_elimination_refused'] and jr['agent_posting_claim_refused']
              and jr['stale_detected_by_service'] and jr['stale_approval_refused'])
R['journals'] = jr

# (c) the correction just posted, in an adjustment book: ledger-only read vs management read
r = e.explain(dict(scenario=SCN, period=per[12], book_view='LEDGER'), dict(scenario=SCN, period=per[12], book_view='MGMT'), TOT)
by = Counter()
for tt in r['tables'].values():
    for x in tt['steps']:
        by[x['id']] += abs(x['amount'])
rev = r['tables'][e.acc['Revenue']] if hasattr(e, 'acc') else [v for a, v in r['tables'].items() if e.code[a] == 'Revenue'][0]
want = rnd(F(X) * e.rate(uH, per[12], 'average'))
iso['claim_correction'] = dict(amount_local=X, currency=e.unit_code[uH], revenue_change=rev['total'], expected=want, accounts=len(r['tables']),
                               abs_by_step=dict(by), ledger_read_unchanged=r['A']['tb'] == before_ledger,
                               checks_pass=all(c['exact_steps_equal_engine'] and c['table_sums_to_reported'] for c in r['checks'].values()))
iso['claim_correction']['pass'] = (iso['claim_correction']['checks_pass'] and rev['total'] == want and sum(v for k, v in by.items() if k.startswith('structure')) == 0
                                   and by['rate_closing'] == 0 and by['rate_average'] == 0 and iso['claim_correction']['ledger_read_unchanged'])
iso['pass'] = all(v['pass'] for v in iso.values())
R['isolation'] = iso

# ---------------------------------------------------------------------------------------------- 5 essbase
D = essbase_fixture.write()
F_OUT, F_CALC, F_EXP, F_RET, F_PREV = (os.path.join(D, x) for x in ('outline.csv', 'calc.csc', 'export.txt', 'retrieve.txt', 'outline_previous.csv'))
outline, previous = ai.parse_outline(F_OUT), ai.parse_outline(F_PREV)
calc = open(F_CALC).read()
export, retrieve = ai.parse_export(F_EXP), ai.parse_retrieve(F_RET)
target = ai.target_of(s)
t1 = time.time()
built = ai.build_pack(outline, calc, target, 2026, previous=previous)
rec = ai.reconcile(built, outline, export, retrieve, PACK)
es = dict(fixture='synthetic (tests/essbase_fixture.py), not a real Essbase export', export_cells=len(export), retrieve_cells=len(retrieve),
          flags=dict(Counter(f['flag'] for f in built['flags'])), calc=[(c['kind'], c['text'][:40]) for c in built['calc']],
          pack=dict(members=sum(len(v) for v in built['pack']['members'].values()), links=len(built['pack']['links']),
                    definitions=len(built['pack']['definitions'])),
          reconciliation=rec, build_and_reconcile_s=round(time.time() - t1, 1))
# the source is evidence held in the database: a person (or a service) loads it, an agent cannot, nobody changes it
FILES = dict(outline=F_OUT, calc=F_CALC, export=F_EXP, retrieve=F_RET, outline_previous=F_PREV)
src = es['source'] = {}
src['agent_load_refused'] = refused(s, lambda: ai.load_source(s, AGENT, 'agent-made evidence', FILES), 'AI agent cannot load')
SRC, SRC_HASH = ai.load_source(s, ADM, 'Essbase application (synthetic fixture)', FILES)
src['fingerprint_matches_files'] = SRC_HASH == ai.source_hash(F_OUT, F_CALC, F_EXP, F_RET, F_PREV)
src['edit_refused'] = refused(s, lambda: s.q("update ul.import_file set content = content || '1' where tenant_id = ul.t() and source_id = %s "
                                             "and name = 'export'", (SRC,)), 'append-only')
src['delete_refused'] = refused(s, lambda: s.q("delete from ul.import_file where tenant_id = ul.t() and source_id = %s", (SRC,)), 'append-only')
src['source_delete_refused'] = refused(s, lambda: s.q("delete from ul.import_source where tenant_id = ul.t() and source_id = %s", (SRC,)), 'append-only')
PART = str(uuid.uuid4())
tx_ = s.begin(ADM, 'load', 'partial source')
s.q("insert into ul.import_source (tenant_id, source_id, kind, label, loaded_by, tx) values (ul.t(), %s, 'essbase', 'partial', %s, %s)", (PART, ADM, tx_))
s.q("insert into ul.import_file (tenant_id, source_id, name, content) values (ul.t(), %s, 'outline', %s)", (PART, open(F_OUT).read()))
s.commit()


def add_later():
    s.begin(ADM, 'load', 'late file')
    s.q("insert into ul.import_file (tenant_id, source_id, name, content) values (ul.t(), %s, 'export', 'x')", (PART,))
src['file_added_later_refused'] = refused(s, add_later, 'only in the commit')
src['pass'] = all(src.values())
KEYS = ('cells', 'differences', 'cell_differences', 'rule_cells', 'rule_differences', 'export_cells_not_mapped')
t1 = time.time()
dbrec = ai.db_reconcile(s, SRC, built['pack'])
es['database_reconciliation'] = dict({k: v for k, v in dbrec.items() if k != 'sample'}, seconds=round(time.time() - t1, 2))
es['database_equals_sandbox'] = all(dbrec[k] == rec[k] for k in KEYS) and dbrec['mapping_errors'] == 0
# wrong mappings must fail, in the sandbox and in the database
mut = {}
for name, (member, newop) in {'Returns added instead of subtracted': ('Returns', '+'),
                              'Accumulated depreciation added': ('Accumulated_Depreciation', '+')}.items():
    o2 = [dict(r_) for r_ in outline]
    for r_ in o2:
        if r_['Member'] == member and r_['DataStorage'] != 'Shared Member':
            r_['Consolidation'] = newop
    b2 = ai.build_pack(o2, calc, target, 2026, previous=previous)
    rec2 = ai.reconcile(b2, o2, export, retrieve, PACK)
    db2 = ai.db_reconcile(s, SRC, b2['pack'])
    mut[name] = dict(differences=rec2['differences'], database_differences=db2['differences'], sample=rec2['sample'][:2],
                     database_equals_sandbox=all(db2[k] == rec2[k] for k in KEYS))
    mut[name]['detected'] = rec2['differences'] > 0 and db2['differences'] > 0 and mut[name]['database_equals_sandbox']
es['wrong_mappings'] = mut
# the master data graph: attribute dimensions, UDAs, the alternate entity rollup, last year's rename and move
pk = built['pack']
ltyp = {x['code']: x for x in pk['link_types']}
lnk = lambda typ: [(l['from'], l['to']) for l in pk['links'] if l['type'] == typ]
gm = es['graph_mapping'] = {}
gm['derived_dims'] = [d['code'] for d in pk.get('dims', [])]
gm['attribute_links'] = lnk('essbase_entity_market_size')
gm['attribute_dimension_is_a_mapping'] = (ltyp.get('essbase_entity_market_size', {}).get('semantic') == 'mapping'
                                          and sorted(gm['attribute_links']) == [('E_CA', 'Small'), ('E_DE', 'Small'), ('E_UK', 'Large'), ('E_US', 'Large')])
gm['uda_links'] = lnk('essbase_account_uda') + lnk('essbase_entity_uda')
gm['udas_are_memberships'] = (all(ltyp.get(x, {}).get('semantic') == 'membership' for x in ('essbase_account_uda', 'essbase_entity_uda'))
                              and len(gm['uda_links']) == 6 and ('E_DE', 'Works_Council') in gm['uda_links'])
gm['class_uda_still_sets_the_class'] = next(m for m in pk['members']['Account'] if m['code'] == built['account_code']['Total_Revenue']).get('class') in (None, 'revenue')
gm['shared_entities_are_an_alternate_hierarchy'] = (sorted(lnk('essbase_entity_alt')) == [('E_CA', 'Growth_Markets'), ('E_DE', 'Growth_Markets')]
                                                     and len(pk['members']['Entity']) == len({m['code'] for m in pk['members']['Entity']}))
gm['rename'] = [l for l in pk['links'] if l['type'] == 'essbase_account_lineage']
gm['rename_is_lineage_from_new_to_old'] = [(l['from'], l['to'], l['props'], l['from_date']) for l in gm['rename']] == [('Sales_Services', 'Service_Revenue', {'kind': 'rename'}, '2026-01-01')]
gm['move'] = [l for l in pk['links'] if l['type'] == 'essbase_account' and l['from'] == 'Freight']
gm['move_is_two_dated_parent_links'] = sorted((l['to'], l.get('from_date'), l.get('to_date')) for l in gm['move']) == [('Cost_of_Sales', '2026-01-01', None), ('Opex', None, '2026-01-01')]
gm['database_history'] = {k: dbrec[k] for k in ('renames', 'ended_links', 'lineage_errors', 'history_errors')}
gm['database_history_clean'] = dbrec['renames'] == 1 and dbrec['ended_links'] == 3 and dbrec['lineage_errors'] == 0 and dbrec['history_errors'] == 0


def forged(fn):
    b = copy.deepcopy(built)
    fn(b['pack'])
    return ai.db_reconcile(s, SRC, b['pack'])
f1 = forged(lambda p: [l.update({'from': built['account_code']['Sales_Product']}) for l in p['links'] if l['type'] == 'essbase_account_lineage'])
gm['forged_rename_refused'] = f1['lineage_errors'] > 0 and f1['differences'] > 0
f2 = forged(lambda p: p['links'].append({'type': 'essbase_account', 'from': 'Freight', 'to': 'Total_Revenue', 'weight': 1, 'to_date': '2026-01-01'}))
gm['forged_move_refused'] = f2['history_errors'] > 0 and f2['differences'] > 0
f3 = forged(lambda p: p.update(links=[l for l in p['links'] if l['type'] != 'essbase_entity_alt']))
b3 = copy.deepcopy(built); b3['pack']['links'] = [l for l in b3['pack']['links'] if l['type'] != 'essbase_entity_alt']
r3 = ai.reconcile(b3, outline, export, retrieve, PACK)
gm['alternate_entity_rollup_dropped_detected'] = f3['cell_differences'] > 0 and r3['cell_differences'] == f3['cell_differences']
gm['pass'] = all(v for k, v in gm.items() if k.endswith(('_mapping', '_memberships', '_class', '_hierarchy', '_old', '_links', '_clean', '_refused', '_detected')))
# proposals: the database recomputes the reconciliation at submission, approval and activation; a recorded figure is never enough
GOODREC = {k: v for k, v in rec.items() if k != 'sample'}


def pbody(b, recd, **kw):
    return dict(dict(origin='essbase', source_id=SRC, source=SRC_HASH, pack=b['pack'], flags=b['flags'], rules=b['rules'],
                     display_sign=b['display_sign'], reconciliation=recd), **kw)
fg = es['forged'] = {}
bd, bw = ai.propose(s, AGENT, 'extension_pack', 'essbase_import_wrong', pbody(b2, {k: rec2[k] for k in KEYS}), 'Essbase import (wrong mapping)', submit=False)
s.commit()
es['wrong_submit_refused'] = refused(s, lambda: ai.event(s, bw, AGENT, 'submitted', 'submitted'), 'does not reconcile')
es['wrong_activation_refused'] = refused(s, lambda: ai.activate(s, ADM, bd), 'does not reconcile')
# the same wrong pack with a forged "0 differences" copied from the good one
fd, fw = ai.propose(s, AGENT, 'extension_pack', 'essbase_import_forged', pbody(b2, GOODREC), 'Essbase import (forged reconciliation)', submit=False)
s.commit()
fg['forged_zero_submit_refused'] = refused(s, lambda: ai.event(s, fw, AGENT, 'submitted', 'submitted'), 'does not reconcile')
fg['forged_zero_approval_refused'] = refused(s, lambda: ai.event(s, fw, APR, 'approved', 'approved'), 'does not reconcile')
fg['forged_zero_activation_refused'] = refused(s, lambda: ai.activate(s, ADM, fd), 'does not reconcile')
# the good pack with figures it did not earn, no stored source, a source that is not stored, a fingerprint that is not the source's
for name, body_, needle in [('good_pack_inflated_figures_refused', pbody(built, dict(GOODREC, cells=GOODREC['cells'] + 1)), 'not what the database recomputes'),
                            ('no_source_refused', {k: v for k, v in pbody(built, GOODREC).items() if k != 'source_id'}, 'names no stored source'),
                            ('missing_source_refused', pbody(built, GOODREC, source_id=str(uuid.uuid4())), 'not stored in the database'),
                            ('partial_source_refused', pbody(built, GOODREC, source_id=PART), 'not the stored source'),
                            ('wrong_fingerprint_refused', pbody(built, GOODREC, source='0' * 64), 'not the stored source')]:
    fg[name] = refused(s, lambda: ai.propose(s, AGENT, 'extension_pack', 'essbase_' + name[:20], body_, name), needle)
body = pbody(built, GOODREC)
gd, gw = ai.propose(s, AGENT, 'extension_pack', 'essbase_import', body, 'Essbase import: accounts, entities, rules')
s.commit()
es['agent_cannot_write_pack'] = refused(s, lambda: Loader(s, actor=AGENT).apply(built['pack'], 'agent'), 'AI agent cannot change')
es['agent_approval_refused'] = refused(s, lambda: ai.event(s, gw, AGENT, 'approved', 'approved'), 'AI agent cannot record approved')
es['agent_activation_refused'] = refused(s, lambda: ai.activate(s, AGENT, gd), 'AI agent cannot')


def swap(b):
    s.begin(AGENT, 'config', 'edit draft')
    s.q("update ul.definition set body = %s where tenant_id = ul.t() and definition_id = %s", (json.dumps(b, default=str), gd))
# after submission the agent swaps the draft for the wrong pack with the good figures: the approval recomputes and refuses
s.commit(); swap(pbody(b2, GOODREC)); s.commit()
fg['swap_before_approval_refused'] = refused(s, lambda: ai.event(s, gw, APR, 'approved', 'approved'), 'does not reconcile')
swap(body); s.commit()
FP0 = catalog_fingerprint()
reused = [f['member'] for f in built['flags'] if f['flag'] == 'reused_default']
snap_sql = """select m.code, m.measure_type, m.agg_op, m.default_unit_id, c.statement_class, c.time_balance, c.rate_type, c.cf_category, c.normal_sign,
                     (select array_agg(t.code || '>' || p.code order by t.code, p.code) from ul.link l join ul.link_type t on t.tenant_id = l.tenant_id
                        and t.link_type_id = l.link_type_id join ul.member p on p.tenant_id = l.tenant_id and p.member_id = l.to_member_id
                      where l.tenant_id = ul.t() and l.from_member_id = m.member_id and l.tx_to is null and l.change_set_id is null
                        and t.code not like 'essbase%%')
              from ul.member m left join ul.account_class c on c.tenant_id = m.tenant_id and c.account_id = m.member_id and c.tx_to is null
              where m.tenant_id = ul.t() and m.code = any(%s) order by 1"""
snap0 = s.q(snap_sql, (reused,))
tb0 = e.consolidate(SCN, per[12], TOT)['tb']
chk0 = sorted({f'{c[0]}:{c[1]}' for c in s.q("select * from ul.run_checks(1, %s)", (e.pend[per[12]],))})
appr = not refused(s, lambda: ai.event(s, gw, APR, 'approved', 'approved'), 'zzz')
apay = s.one("select payload from ul.event where tenant_id = ul.t() and work_item_id = %s and event = 'approved'", (gw,))
fg['approval_records_database_figures'] = bool(apay) and all(apay['database_reconciliation'].get(k) == rec[k] for k in KEYS)
# after approval the agent adds an account the source never had (it still reconciles): activation refuses what was not approved
extra = copy.deepcopy(built)
extra['pack']['members']['Account'].append({'code': 'AI_UNAPPROVED', 'class': 'expense', 'cf': 'operating'})
swap(pbody(extra, GOODREC)); s.commit()
fg['changed_after_approval_reconciles'] = ai.db_reconcile(s, SRC, extra['pack'])['differences'] == 0
fg['changed_after_approval_activation_refused'] = refused(s, lambda: ai.activate(s, ADM, gd), 'not the body a person approved')
swap(body); s.commit()
fg['pass'] = all(fg.values())
act = not refused(s, lambda: ai.activate(s, ADM, gd), 'zzz')
counts = {}


def do_apply():
    counts.update(ai.apply_pack(s, ADM, gd, gw))
applied = not refused(s, do_apply, 'zzz')
e3 = Engine(s)
es['person'] = dict(approved=appr, activated=act, applied=applied, applied_counts=counts,
                    status=s.one("select status from ul.work_item where tenant_id = ul.t() and work_item_id = %s", (gw,)))
es['core_unchanged'] = FP0 == catalog_fingerprint()
from datetime import date as _d
_lk = lambda typ, f_, day: [r_[0] for r_ in s.q("""select p.code from ul.links_at(%s) l join ul.link_type t on t.tenant_id = ul.t() and t.link_type_id = l.link_type_id
                                                 join ul.member f on f.tenant_id = ul.t() and f.member_id = l.from_member_id
                                                 join ul.member p on p.tenant_id = ul.t() and p.member_id = l.to_member_id
                                                 where t.code = %s and f.code = %s""", (day, typ, f_))]
_old = built['account_code'].get('Sales_Services')
_oldc = [l['to'] for l in built['pack']['links'] if l['type'] == 'essbase_account_lineage'][0]
es['person']['history_in_the_tenant'] = dict(
    freight_parent_2025=_lk('essbase_account', 'Freight', _d(2025, 6, 30)), freight_parent_2026=_lk('essbase_account', 'Freight', _d(2026, 6, 30)),
    old_member_state_2026=s.one("select ul.state_at(m.member_id, '2026-06-30') from ul.member m join ul.dim d on d.tenant_id = m.tenant_id and d.dim_id = m.dim_id "
                                "where m.tenant_id = ul.t() and d.role = 'account' and m.code = %s", (_oldc,)),
    rename_2026=_lk('essbase_account_lineage', _old, _d(2026, 6, 30)), market_size=_lk('essbase_entity_market_size', built['entity_code']['E_US'], _d(2026, 6, 30)))
_h = es['person']['history_in_the_tenant']
es['person']['history_applied'] = (_h['freight_parent_2025'] == ['Opex'] and _h['freight_parent_2026'] == [built['account_code']['Cost_of_Sales']]
                                   and _h['old_member_state_2026'] == 'retired' and _h['rename_2026'] == [_oldc] and _h['market_size'] == ['Large'])
es['reused_default_accounts_unchanged'] = s.q(snap_sql, (reused,)) == snap0
es['round3_consolidation_unchanged'] = e3.consolidate(SCN, per[12], TOT)['tb'] == tb0
chk1 = sorted({f'{c[0]}:{c[1]}' for c in s.q("select * from ul.run_checks(1, %s)", (e3.pend[per[12]],))})
es['tenant_checks'] = dict(before_apply=chk0, after_apply=chk1, new_after_apply=sorted(set(chk1) - set(chk0)))
es['pass'] = (rec['differences'] == 0 and rec['cells'] > 0 and all(v['detected'] for v in mut.values()) and es['wrong_submit_refused']
              and es['database_equals_sandbox'] and src['pass'] and fg['pass']
              and es['wrong_activation_refused'] and es['agent_cannot_write_pack'] and es['agent_approval_refused'] and es['agent_activation_refused']
              and appr and act and applied and es['person']['status'] == 'applied' and es['core_unchanged']
              and es['reused_default_accounts_unchanged'] and es['round3_consolidation_unchanged']
              and gm['pass'] and es['person']['history_applied'])
R['essbase'] = es

# ---------------------------------------------------------------------------------------------- 6 graph
def graph_section():
    """A company built for the master data graph (t01's outline): misbookings planted, four change sets on one day
    (ownership, a segment move, a position moved to another cost centre, a cost centre split with lineage), a
    controller who sees Europe (internal clearance) and an HR lead who sees everything (personal clearance)."""
    from datetime import date
    from tests.common import build
    from tests.t01_dayone import OUT
    from tests.t03_scenarios import who, mid
    PL = [dict(kind='te_wrong_cc', entity='OpsUS', cc='CC_OpsUS_01', position='POS_000001'),
          dict(kind='payroll_wrong_cc', entity='OpsUS', cc='CC_OpsUS_03', position='POS_000005'),
          dict(kind='cc_wrong_entity', entity='OpsEU', cc='CC_OpsUS_02')]
    gs, ge, gg, _, GL = build('graph', OUT, plants=PL)
    GA, GP = who(gs, 'Admin'), who(gs, 'Approver')
    GL.actor = GA
    GL.apply({'principals': [{'name': 'Controller EU', 'clearance': 'internal'}, {'name': 'HR Lead', 'clearance': 'personal'}],
              'members': {'CostCentre': ['CC_OpsUS_04']}}, 'people'); gs.commit()
    JUN = date(2026, 6, 1)
    N = lambda c: node(ge, c)

    def life(cs):
        gs.q("select ul.cs_submit(%s)", (cs,)); gs.q("select ul.cs_approve(%s, %s, ul.cs_fingerprint(%s))", (cs, GP, cs))
        gs.q("select ul.cs_apply(%s, %s)", (cs, GA)); gs.commit()
    cs = gs.one("select ul.cs_open(1, 'ownership', 'Buy 10 more points of OpsEU', %s, %s)", (JUN, GA))
    gs.q("select ul.cs_move(%s, 'ownership', %s, %s, 0.9, %s)", (cs, N('OpsEU'), N('HoldCo'), json.dumps({'method': 'full', 'voting': 0.9}))); life(cs)
    cs = gs.one("select ul.cs_open(1, 'reorg', 'Report OpsUS in the Europe segment', %s, %s)", (JUN, GA))
    gs.q("select ul.cs_move(%s, 'entity_rollup', %s, %s)", (cs, N('OpsUS'), N('S_Europe'))); life(cs)
    cs = gs.one("select ul.cs_open(1, 'reorg', 'Move POS_000002 to CC_OpsUS_02', %s, %s)", (JUN, GA))
    gs.q("select ul.cs_move(%s, 'position_cc', %s, %s, 1)", (cs, mid(ge, 'Position', 'POS_000002'), mid(ge, 'CostCentre', 'CC_OpsUS_02'))); life(cs)
    ge = Engine(gs)
    c4 = mid(ge, 'CostCentre', 'CC_OpsUS_04')
    cs = gs.one("select ul.cs_open(1, 'structure', 'Split CC_OpsUS_04 out of CC_OpsUS_03', %s, %s)", (JUN, GA))
    for typ, to in (('cc_entity', N('OpsUS')), ('cc_function', mid(ge, 'Function', 'Operations')), ('cc_location', mid(ge, 'Location', 'NYC')),
                    ('cc_rollup', mid(ge, 'CostCentre', 'CCG_OpsUS'))):
        gs.q("select ul.cs_add(%s, %s, %s, %s)", (cs, typ, c4, to))
    gs.q("select ul.cs_add(%s, 'cc_lineage', %s, %s, 1, %s)", (cs, c4, mid(ge, 'CostCentre', 'CC_OpsUS_03'), json.dumps({'kind': 'split'}))); life(cs)
    ge = Engine(gs); gg.e = ge; gg.m = {v: k for k, v in ge.code.items()}
    p5, p6 = ge.pid['FY2026 P05'], ge.pid['FY2026 P06']
    gg.post('OpsUS', 'Rent', 2500_00, p6, dims={'CostCentre': 'CC_OpsUS_04'}); gg.post('OpsUS', 'Payables', -2500_00, p6); gg.flush(); gs.commit()
    GL.apply({'links': [{'type': 'entity_controller', 'from': 'S_Europe', 'to': 'Controller EU'},
                        {'type': 'entity_controller', 'from': 'TOTAL', 'to': 'HR Lead'}]}, 'owners'); gs.commit()
    gs.one("select ul.derive_security(1, %s)", (date(2026, 6, 30),)); gs.commit()
    ge = Engine(gs)
    CE, HR = who(gs, 'Controller EU'), who(gs, 'HR Lead')
    SC = ge.scenario['Actual']
    A, B = dict(scenario=SC, period=p5), dict(scenario=SC, period=p6)
    G = {}
    ok = lambda r: all(all(c.get(k, True) for k in ('exact_steps_equal_engine', 'table_sums_to_reported', 'structure_split_complete'))
                       for c in r['checks'].values())
    # 1 structure per change set, booking as its own step (consolidation view)
    try:
        ge.explain(A, B, N('TOTAL'), reader=CE)
        G['total_refused_for_controller'] = False
    except PermissionError as x:
        G['total_refused_for_controller'] = 'scope does not cover' in str(x)
    t1 = time.time()
    r0 = ge.explain(A, B, N('S_Europe'))
    G['seconds_consolidation_view'] = round(time.time() - t1, 1)
    r1 = ge.explain(A, B, N('S_Europe'), reader=CE)
    strip = lambda r: {a: {k: v for k, v in tb.items() if k != 'reader'} for a, tb in r['tables'].items()}
    # decision 122 (Pentatope's "Approved only"): the controller (internal) reads detail above their clearance only as
    # approved, and nothing is approved here; so their explanation equals the unscoped one on every account that holds
    # no personal claims, and leaves out the unapproved pay on those that do
    gs.q("select set_config('ul.clearance', 'restricted', true)")      # this session's own read of which accounts hold personal claims
    pers = {a for (a,) in gs.q("select distinct account_id from ul.claim where tenant_id = ul.t() and scenario_id = %s and sensitivity in ('personal', 'restricted')", (SC,))}
    booked = {a for (a,) in gs.q("select distinct account_id from ul.claim where tenant_id = ul.t() and scenario_id = %s", (SC,))}
    gs.rollback()
    s0, s1 = strip(r0), strip(r1)
    differ = {a for a in set(s0) | set(s1) if s0.get(a) != s1.get(a)}
    # what differs: the accounts that hold personal claims, and only accounts the consolidation derives from them (CTA,
    # equity and NCI lines, which nobody books); every booked account without personal claims is the same. A derived
    # account can be in either explanation alone: leaving out the pay can move it by a cent where the full read does not
    derived = (set(s0) | set(s1)) - booked
    G['controller_equals_unscoped_without_unapproved_pay'] = bool(differ & pers) and differ <= pers | derived
    G['controller_differs_on'] = sorted(ge.code[a] for a in differ)
    if not G['controller_equals_unscoped_without_unapproved_pay']:
        # what to look at when it fails: the accounts that differ but should not, and the first field that differs on each
        odd = sorted(differ - pers - derived)
        first = lambda a: next((k for k in sorted(set(s0.get(a, {})) | set(s1.get(a, {}))) if s0.get(a, {}).get(k) != s1.get(a, {}).get(k)), None)
        G['_controller_check'] = dict(personal_accounts=sorted(ge.code[a] for a in pers), unexpected=[ge.code[a] for a in odd],
                                      first_field=dict((ge.code[a], first(a)) for a in odd),
                                      unscoped=dict((ge.code[a], s0.get(a)) for a in odd[:2]), controller=dict((ge.code[a], s1.get(a)) for a in odd[:2]))
    G['consolidation_exact'] = ok(r0) and ok(r1)
    G['structure_items'] = [(i['id'], i['kind'], i['change']) for i in r0['items']]
    G['each_structure_item_names_its_change_set'] = len(r0['items']) == 2 and all(i['change_set'] for i in r0['items'])
    G['booking_consolidation'] = r0['booking']
    G['booking_found'] = [(b['issue'], b['member'], b['booked_to']) for b in r0['booking']] == [('cc_entity', 'CC_OpsUS_02', 'OpsEU')]
    rh = ge.explain(A, B, N('TOTAL'), reader=HR)
    G['hr_exact'] = ok(rh)
    G['position_misbookings_are_notes_not_steps'] = (sorted(n['member'] for n in rh['booking_notes']) == ['POS_000001', 'POS_000002', 'POS_000005']
                                                    and not any(b['issue'] == 'position_cc' for b in rh['booking']))
    G['controller_sees_no_position_notes'] = r1['booking_notes'] == []
    rent = [tb for a, tb in r1['tables'].items() if ge.code[a] == 'Rent'][0]
    bl = [l for l in rent['lines'] if l['step'] == 'booking']
    G['rent_booking_line'] = [(l['member'], l['amount'], l['path']['members']) for l in bl]
    G['booking_line_has_path'] = bool(bl) and all(l.get('path') for l in bl)
    # derived views: assignment, lineage, booking lines where the view reads the booked member
    SAL = [ge.acc['Salaries']]
    try:
        ge.explain_derived(A, B, ['position_cc', 'cc_function'], 'd4', SAL, reader=CE)
        G['d4_refused_for_controller'] = False
    except Exception as x:
        gs.rollback()
        G['d4_refused_for_controller'] = 'personal' in str(x)
    t1 = time.time()
    rd = ge.explain_derived(A, B, ['position_cc', 'cc_function'], 'd4', SAL, reader=HR)
    G['seconds_derived_view'] = round(time.time() - t1, 1)
    G['d4_exact'] = ok(rd) and rd['unmapped'] == {'A': '0', 'B': '0'}
    G['d4_items'] = [(i['id'], i['kind'], i['change']) for i in rd['items']]
    sm = rd['tables']['Sales_Marketing']; cos = rd['tables']['Cost_of_Sales']
    s1 = [l for l in sm['lines'] if l['step'] == 'structure_1'] + [l for l in cos['lines'] if l['step'] == 'structure_1']
    G['assignment_lines'] = [(l['entity'], l['amount'], l['path']['members']) for l in s1]
    G['assignment_moves_cost_between_functions'] = (len(s1) == 2 and s1[0]['amount'] == -s1[1]['amount'] != 0
                                                    and s1[0]['path']['members'] == ['POS_000002', 'CC_OpsUS_02', 'Sales_Marketing'])
    G['d4_position_booking_is_a_note'] = rd['booking'] == [] and bool(rd['booking_notes'])
    rb = ge.explain_derived(A, B, ['cc_function'], 'd1', [ge.acc['Salaries'], ge.acc['Travel_Expense']], reader=HR)
    G['d1_exact'] = ok(rb)
    G['d1_booking_lines'] = {k: [(l['entity'], l['amount'], l['path']['members']) for l in tb['lines'] if l['step'] == 'booking']
                             for k, tb in rb['tables'].items()}
    G['d1_booking_lines_found'] = sum(len(v) for v in G['d1_booking_lines'].values()) == 3
    rl = ge.explain_derived(A, B, ['cc_function'], 'd1', [ge.acc['Rent']])
    G['lineage_exact'] = ok(rl)
    ll = [l for l in rl['tables']['Operations']['lines'] if l['step'].startswith('structure')]
    G['lineage_lines'] = [(l['entity'], l['amount'], l.get('path', {}).get('members')) for l in ll]
    G['lineage_split_line'] = any(l['entity'] == 'CC_OpsUS_04' and l['amount'] == 2500_00 for l in ll)
    # 2 and 4: the narrative is checked for its reader and its paths
    def gc(tb, text, reader):
        return sorted({c for c, _ in gs.q("select code, detail from ul.narrative_graph_check(%s, %s::jsonb, %s, %s)", (ge.app, json.dumps(tb), text, reader))})

    def nc(tb, text):
        return [tuple(x) for x in gs.q("select code, detail from ul.narrative_check(%s::jsonb, %s)", (json.dumps(tb), text))]
    txt = ai.draft_narrative(sm)
    G['d4_text'] = txt
    G['d4_passes_for_hr'] = nc(sm, txt) == [] and gc(sm, txt, HR) == []
    G['d4_refused_for_controller'] = G['d4_refused_for_controller'] and gc(sm, txt, CE) == ['not_cleared']
    rtxt = ai.draft_narrative(rent)
    G['rent_text'] = rtxt
    G['rent_passes_for_controller'] = nc(rent, rtxt) == [] and gc(rent, rtxt, CE) == []
    tT = [tb for a, tb in rh['tables'].items() if ge.code[a] == 'Rent'][0]
    G['total_table_refused_for_controller'] = 'entity_out_of_scope' in gc(tT, ai.draft_narrative(tT), CE)
    W = G['refused'] = {}
    W['forged_text_path'] = gc(rent, rtxt + ' The cost centre sits under {CC_OpsUS_02 -> OpsEU}.', CE) == ['path_not_in_links']
    W['booking_cited_without_its_path'] = gc(rent, rtxt.replace(' ' + ai.path_text(bl[0]['path']), ''), CE) == ['path_not_written']
    fake = copy.deepcopy(rent); [l for l in fake['lines'] if l['step'] == 'booking'][0]['path']['members'] = ['CC_OpsUS_02', 'OpsEU']
    W['forged_table_path'] = 'path_not_in_links' in gc(fake, ai.draft_narrative(fake), CE)
    late = copy.deepcopy(rent); [l for l in late['lines'] if l['step'] == 'booking'][0]['path']['date'] = '2026-07-31'
    W['path_after_as_of'] = 'path_after_as_of' in gc(late, ai.draft_narrative(late), CE)
    W['personal_attribute_named'] = gc(rent, rtxt + ' Pay grades follow annual_pay.', CE) == ['not_cleared']
    W['personal_member_named'] = gc(rent, rtxt + ' POS_000002 moved.', CE) == ['not_cleared']
    G['personal_member_named_for_hr_passes'] = gc(rent, rtxt + ' POS_000002 moved.', HR) == []
    tl = rl['tables']['Operations']
    G['lineage_text_passes'] = nc(tl, ai.draft_narrative(tl)) == [] and gc(tl, ai.draft_narrative(tl), CE) == []
    # the database guard: an explained variance item is checked for the item's owner
    gs.q("insert into ul.principal (tenant_id, principal_id, kind, display_name) values (ul.t(), gen_random_uuid(), 'agent', 'Assistant')"); gs.commit()
    AG = ai.principal(gs, 'Assistant')
    grant_agent(gs, GA)
    tx = gs.begin(GA, 'config', 'variance definition')
    vd = gs.one("""insert into ul.definition (tenant_id, definition_id, kind, code, version, status, owner, application_id, schema_version, body, tx_from, activated_tx)
                   values (ul.t(), gen_random_uuid(), 'variance', 'month_on_month', 1, 'active', 'tenant', 1, 1, '{}', %s, %s) returning definition_id""", (tx, tx))
    gs.commit()

    def item(owner, key):
        tx = gs.begin(AG, 'config', 'variance item')
        w = gs.one("""insert into ul.work_item (tenant_id, work_item_id, kind, natural_key, application_id, definition_id, scenario_id, period_id,
                                               account_id, anchor_tx, title, status, preparer_id, owner_id, created_tx, last_tx)
                      values (ul.t(), gen_random_uuid(), 'variance_item', %s, 1, %s, %s, %s, %s, %s, 'Salaries by function', 'open', %s, %s, %s, %s)
                      returning work_item_id""", (key, vd, SC, p6, SAL[0], tx, AG, owner, tx, tx))
        gs.commit()
        return w
    wc, wh = item(CE, 'sal-ce'), item(HR, 'sal-hr')
    G['guard_refuses_for_controller'] = refused(gs, lambda: ai.event(gs, wc, AG, 'explained', 'explained', txt, {'table': sm}), 'narrative refused for its reader')
    G['guard_accepts_for_hr'] = not refused(gs, lambda: ai.event(gs, wh, AG, 'explained', 'explained', txt, {'table': sm}), 'zzz')
    gs.close()
    G['pass'] = (G['total_refused_for_controller'] and G['controller_equals_unscoped_without_unapproved_pay'] and G['consolidation_exact'] and G['hr_exact']
                 and G['each_structure_item_names_its_change_set'] and G['booking_found'] and G['position_misbookings_are_notes_not_steps']
                 and G['controller_sees_no_position_notes'] and G['booking_line_has_path'] and G['d4_refused_for_controller']
                 and G['d4_exact'] and G['assignment_moves_cost_between_functions'] and G['d4_position_booking_is_a_note']
                 and G['d1_exact'] and G['d1_booking_lines_found'] and G['lineage_exact'] and G['lineage_split_line']
                 and G['d4_passes_for_hr'] and G['rent_passes_for_controller'] and G['total_table_refused_for_controller']
                 and all(W.values()) and G['personal_member_named_for_hr_passes'] and G['lineage_text_passes']
                 and G['guard_refuses_for_controller'] and G['guard_accepts_for_hr'])
    return G


R['graph'] = graph_section()

R['pass'] = all(R[k]['pass'] for k in ('attribution', 'narrative', 'isolation', 'journals', 'essbase', 'graph'))
R['seconds'] = round(time.time() - T0, 1)
os.makedirs(os.path.join(os.path.dirname(HERE), 'results'), exist_ok=True)
json.dump(R, open(os.path.join(os.path.dirname(HERE), 'results', 't11_ai_layer.json'), 'w'), indent=1, default=str)
print(json.dumps({k: (v.get('pass') if isinstance(v, dict) else v) for k, v in R.items()}))
sys.exit(0 if R['pass'] else 1)
