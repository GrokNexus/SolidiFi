"""Decisions 195, 197 (its first part), 198 and 199: the metadata catalogue's first two build steps, C0 and C1 (section 12
item 91; Pentatope's "Build C0 and C1", 2026-12-28 20:17 UTC).

C0, history: an application and a model keep every earlier version of their properties and read back as they were at
a commit; which dimensions a model shows, through which tree and default member, has both clocks and reads back as at
last month after a change; a member's measure type, default unit and default rollup change from an effective date
(type and unit refused while the member holds facts, decision 151), and every reader that used them reads the dated
value; a definition body is checked against its kind's json_schema when it is written.

C1, one change pipeline: once the tenant is live, a direct write to a catalogue table is refused; one change set carries
a new member, its state, a model's tree, a moved cost centre and a definition activation as items, which the approver
signs; its author and an AI agent cannot approve it; a second change set that read an object a first one then changed
is refused with UL409 naming the item, the value then and now and who changed it, and applies after a rebase and a new
approval. Built on the default pack and the day-one company. Synthetic data only."""
import sys, json, uuid
sys.path.insert(0, __import__('os').environ.get('UL_ROOT', '.'))
from tests.common import *
from tests.t01_dayone import OUT

RESULTS = 'results'


def refused(s, sql, args, needle, code=None):
    """A statement the database must refuse, with the message (and SQLSTATE) it must give."""
    s.commit()
    try:
        s.q(sql, args)
        s.rollback()
        return dict(ok=False, got='accepted')
    except Exception as x:
        s.rollback()
        m = str(x).splitlines()[0]
        return dict(ok=needle.lower() in m.lower() and (code is None or getattr(x, 'sqlstate', None) == code), got=m[:240],
                    sqlstate=getattr(x, 'sqlstate', None))


def approve(s, cs, who):
    s.q("select ul.cs_approve(%s, %s, ul.cs_fingerprint(%s))", (cs, who, cs))


def main():
    s, e, g, same, L = build('t26cat', OUT)
    R = {'core_catalog_unchanged': same}
    pr = dict(s.q("select display_name, principal_id from ul.principal where tenant_id = ul.t()"))
    A, B = pr['Admin'], pr['Approver']
    BOT = uuid.uuid4()
    s.q("insert into ul.principal (tenant_id, principal_id, kind, display_name) values (ul.t(), %s, 'agent', 'Bot')", (BOT,))
    opex = s.one("select model_id from ul.model where tenant_id = ul.t() and code = 'Opex'")
    cc_dim = s.one("select dim_id from ul.dim where tenant_id = ul.t() and code = 'CostCentre'")
    ccs = [c for (c,) in s.q("select code from ul.member where tenant_id = ul.t() and dim_id = %s order by member_id", (cc_dim,))]
    s.commit()

    # ------------------------------------------------------------------ C0: history (before go-live, written directly)
    t1 = s.begin(A)
    s.q("""insert into ul.model_dimension (tenant_id, model_id, application_id, dim_id, link_type_id, default_member_id, valid, tx_from)
           values (ul.t(), %s, 1, %s, ul.lt(1, 'cc_rollup'), (select member_id from ul.member where tenant_id = ul.t() and dim_id = %s and code = %s),
                   daterange('2026-01-01', null), %s)""", (opex, cc_dim, cc_dim, ccs[0], t1))
    s.commit()
    R['model_dimension_never_edited'] = refused(s, "update ul.model_dimension set default_member_id = null where tenant_id = ul.t() and model_id = %s",
                                                (opex,), 'can only be closed')
    name0 = s.one("select name from ul.application where tenant_id = ul.t() and application_id = 1")
    t2 = s.begin(A)
    s.q("update ul.application set name = 'Renamed group', tx_from = %s where tenant_id = ul.t() and application_id = 1", (t2,))
    s.commit()
    R['application_as_at_before_rename'] = s.one("select ul.catalogue_row_at('application', 1, %s)->>'name'", (t1,)) == name0
    R['application_now'] = s.one("select ul.catalogue_row_at('application', 1)->>'name'") == 'Renamed group'
    R['application_history_kept'] = s.one("select count(*) from ul.catalogue_version where tenant_id = ul.t() and kind = 'application'") == 1
    R['application_code_never_changes'] = refused(s, "update ul.application set code = 'other' where tenant_id = ul.t() and application_id = 1",
                                                  (), 'id and code never change')
    R['application_change_is_a_new_version'] = refused(s, "update ul.application set name = 'Quiet rename' where tenant_id = ul.t() and application_id = 1",
                                                       (), 'belongs to a commit')
    R['application_never_deleted'] = refused(s, "delete from ul.application where tenant_id = ul.t() and application_id = 1", (), 'never deleted')
    R['history_append_only'] = refused(s, "delete from ul.catalogue_version where tenant_id = ul.t()", (), 'append-only')

    # decision 197 (first part): a body is checked against its kind's json_schema when written
    t3 = s.begin(A)
    schema = {'type': 'object', 'required': ['threshold', 'basis'],
              'properties': {'threshold': {'type': 'integer'}, 'basis': {'enum': ['revenue', 'assets']}}}
    s.q("""insert into ul.definition (tenant_id, definition_id, kind, code, version, status, owner, schema_version, body, tx_from, activated_tx)
           values (ul.t(), gen_random_uuid(), 'json_schema', 'materiality', 1, 'active', 'tenant', 1, %s, %s, %s)""", (json.dumps(schema), t3, t3))
    s.commit()
    ins = """insert into ul.definition (tenant_id, definition_id, kind, code, version, status, owner, application_id, schema_version, body, tx_from)
             values (ul.t(), gen_random_uuid(), 'materiality', %s, %s, 'draft', 'tenant', 1, 1, %s,
                     (select max(tx) from ul.commit_log where tenant_id = ul.t()))"""
    R['body_missing_field_refused'] = refused(s, ins, ('mat', 1, json.dumps({'threshold': 5})), 'has no basis', 'UL422')
    R['body_wrong_type_refused'] = refused(s, ins, ('mat', 1, json.dumps({'threshold': '5', 'basis': 'revenue'})), 'is string, not', 'UL422')
    R['body_outside_enum_refused'] = refused(s, ins, ('mat', 1, json.dumps({'threshold': 5, 'basis': 'profit'})), 'not one of', 'UL422')
    s.q(ins, ('mat', 1, json.dumps({'threshold': 5, 'basis': 'revenue'})))
    s.commit()
    R['body_matching_schema_accepted'] = s.one("select count(*) from ul.definition where tenant_id = ul.t() and kind = 'materiality'") == 1

    # ------------------------------------------------------------------ C3: meanings, search, health, the kind registry
    R['every_default_measure_and_qualifier_has_meaning'] = s.q("select * from ul.catalogue_health(1) where severity = 'error'") == []
    srch = lambda t: [(k, c, m) for k, _, c, _, m, _ in s.q("select * from ul.catalogue_search(1, %s, 5)", (t,))]
    R['search_by_synonym'] = srch('debtors')[:1] == [('measure', 'Receivables', 'synonym')]
    R['search_by_code'] = srch('cash')[:1] == [('measure', 'Cash', 'code')]
    R['search_by_meaning_words'] = ('measure', 'Cash', 'meaning') in srch('bank accounts')
    R['search_finds_a_qualifier'] = ('qualifier', 'CostCentre', 'synonym') in srch('department')
    R['kind_registry'] = s.one("select count(*) from ul.object_kind") == 19
    R['kind_registry_is_platform_data'] = refused(s, "insert into ul.object_kind (kind, label, identity, fields, versioning) values ('x', 'x', 'x', '[]', 'dated')",
                                                  (), 'permission denied')
    t5 = s.begin(A)
    s.q("insert into ul.member (tenant_id, member_id, dim_id, code, measure_type, created_tx) "
        "select ul.t(), 99998, dim_id, 'No_Meaning_Yet', 'money', %s from ul.dim where tenant_id = ul.t() and code = 'Account'", (t5,))
    s.commit()
    R['go_live_refused_without_meaning'] = refused(s, "select ul.go_live(%s)", (A,), 'no_meaning')
    t6 = s.begin(A)
    s.q("select ul.meaning_set('member', 99998, 'A test measure written to show go-live waits for meanings', '{test measure}', 'Controller', 'none', %s)", (t6,))
    s.commit()

    # ------------------------------------------------------------------ go live: from here the pipeline is the only way
    R['go_live'] = s.one("select ul.go_live(%s)", (A,)) is not None
    s.commit()
    R['direct_member_refused'] = refused(s, """insert into ul.member (tenant_id, member_id, dim_id, code, created_tx)
        values (ul.t(), 99999, %s, 'CC_SNEAK', (select max(tx) from ul.commit_log where tenant_id = ul.t()))""", (cc_dim,),
        'only through an approved change set', 'UL403')
    R['direct_attribute_refused'] = refused(s, """insert into ul.member_attr (tenant_id, member_id, attr_id, value, valid, tx_from)
        select ul.t(), m.member_id, a.attr_id, '"kg"', '(,)', (select max(tx) from ul.commit_log where tenant_id = ul.t())
        from ul.member m join ul.dim d on d.tenant_id = m.tenant_id and d.dim_id = m.dim_id and d.code = 'Account'
        join ul.attr_definition a on a.tenant_id = m.tenant_id and a.dim_id = d.dim_id and a.code = 'per_unit'
        where m.tenant_id = ul.t() limit 1""", (), 'only through an approved change set', 'UL403')
    R['direct_application_change_refused'] = refused(s, "update ul.application set name = 'x', tx_from = ul.begin_commit(%s, 'config', '\\x00') where tenant_id = ul.t()",
                                                     (A,), 'only through an approved change set', 'UL403')
    R['direct_activation_refused'] = refused(s, """update ul.definition set status = 'active', activated_tx = ul.begin_commit(%s, 'config', '\\x00')
        where tenant_id = ul.t() and kind = 'materiality' and code = 'mat'""", (A,), 'only through an approved change set', 'UL403')
    t4 = s.begin(A)
    s.q(ins.replace("(select max(tx) from ul.commit_log where tenant_id = ul.t())", "%s"), ('mat', 2, json.dumps({'threshold': 7, 'basis': 'assets'}), t4))
    s.commit()
    R['drafting_stays_free'] = s.one("select status from ul.definition where tenant_id = ul.t() and code = 'mat' and version = 2") == 'draft'

    # ------------------------------------------------------------------ C1: one change set, items of five kinds
    acc_facts = s.one("""select c.account_id from ul.claim c where c.tenant_id = ul.t() and ul.member_prop(c.account_id, 'measure_type') = 'money'
                         group by 1 order by count(*) desc limit 1""")
    acc_facts_code = s.one("select code from ul.member where tenant_id = ul.t() and member_id = %s", (acc_facts,))
    child, parent, grand = s.q("""select c.code, p.code, gp.code from ul.link l1
        join ul.link l2 on l2.tenant_id = l1.tenant_id and l2.link_type_id = l1.link_type_id and l2.from_member_id = l1.to_member_id and l2.tx_to is null and l2.change_set_id is null
        join ul.member c on c.tenant_id = l1.tenant_id and c.member_id = l1.from_member_id
        join ul.member p on p.tenant_id = l1.tenant_id and p.member_id = l1.to_member_id
        join ul.member gp on gp.tenant_id = l2.tenant_id and gp.member_id = l2.to_member_id
        where l1.tenant_id = ul.t() and l1.link_type_id = ul.lt(1, 'cc_rollup') and l1.tx_to is null and l1.change_set_id is null
          and l1.valid @> date '2027-01-01' and l2.valid @> date '2027-01-01' limit 1""")[0]
    mid = lambda dim, code: s.one("select m.member_id from ul.member m join ul.dim d on d.tenant_id = m.tenant_id and d.dim_id = m.dim_id where m.tenant_id = ul.t() and d.code = %s and m.code = %s", (dim, code))
    cs = s.one("select ul.cs_open(1, 'reorg', 'January reorg', '2027-01-01', %s)", (A,))
    s.q("select ul.ci_stage(%s, 'member', 'add', '{\"dim\": \"CostCentre\", \"code\": \"CC_NEW\"}', '{\"state\": \"active\"}', 'new team')", (cs,))
    s.q("select ul.ci_stage(%s, 'member', 'add', '{\"dim\": \"Account\", \"code\": \"A_NEW\"}', '{\"measure_type\": \"money\"}')", (cs,))
    s.q("""select ul.ci_stage(%s, 'model_dimension', 'set', '{"model": "Opex", "dim": "CostCentre"}',
                              '{"link_type": "cc_rollup", "default_member": "CC_NEW"}')""", (cs,))
    s.q("select ul.ci_stage(%s, 'definition', 'activate', '{\"kind\": \"materiality\", \"code\": \"mat\"}', '{\"version\": 2}')", (cs,))
    s.q("select ul.cs_move(%s, 'cc_rollup', %s, %s)", (cs, mid('CostCentre', child), mid('CostCentre', grand)))
    s.commit()
    R['stage_refuses_unknown_member'] = refused(s, "select ul.ci_stage(%s, 'member_state', 'set', '{\"dim\": \"CostCentre\", \"code\": \"NOPE\"}', '{\"state\": \"retired\"}')",
                                                (cs,), 'no member NOPE', 'UL422')
    R['stage_refuses_adding_what_exists'] = refused(s, "select ul.ci_stage(%s, 'member', 'add', %s, '{}')",
                                                    (cs, json.dumps({'dim': 'CostCentre', 'code': child})), 'already exists', 'UL422')
    items = s.q("select kind, op from ul.change_item where tenant_id = ul.t() and change_set_id = %s order by item_no", (cs,))
    R['one_set_many_kinds'] = sorted({k for k, _ in items}) == ['definition', 'link', 'member', 'model_dimension'] and len(items) == 6
    s.q("select ul.cs_submit(%s)", (cs,)); s.commit()
    R['items_frozen_after_submit'] = refused(s, "select ul.ci_stage(%s, 'member', 'add', '{\"dim\": \"CostCentre\", \"code\": \"CC_LATE\"}')",
                                             (cs,), 'not a draft')
    R['author_cannot_approve'] = refused(s, "select ul.cs_approve(%s, %s, ul.cs_fingerprint(%s))", (cs, A, cs), 'cannot approve')
    R['agent_cannot_approve'] = refused(s, "select ul.cs_approve(%s, %s, ul.cs_fingerprint(%s))", (cs, BOT, cs), 'agent cannot approve')
    approve(s, cs, B); s.commit()
    t_cs = s.one("select ul.cs_apply(%s, %s)", (cs, A)); s.commit()
    R['member_added_at_the_apply'] = s.one("select created_tx from ul.member m join ul.dim d on d.tenant_id = m.tenant_id and d.dim_id = m.dim_id where m.tenant_id = ul.t() and d.code = 'CostCentre' and m.code = 'CC_NEW'") == t_cs
    R['state_added'] = s.one("select state from ul.member_state where tenant_id = ul.t() and member_id = %s and tx_to is null", (mid('CostCentre', 'CC_NEW'),)) == 'active'
    R['definition_activated_old_retired'] = s.q("select version, status, activated_tx = %s from ul.definition where tenant_id = ul.t() and code = 'mat' order by version",
                                                (t_cs,)) == [(1, 'draft', None), (2, 'active', True)]
    R['link_moved'] = s.one("""select p.code from ul.link l join ul.member p on p.tenant_id = l.tenant_id and p.member_id = l.to_member_id
        where l.tenant_id = ul.t() and l.link_type_id = ul.lt(1, 'cc_rollup') and l.from_member_id = %s and l.tx_to is null and l.change_set_id is null
          and l.valid @> date '2027-02-01'""", (mid('CostCentre', child),)) == grand
    # the model's tree, as at last month and as known before the change, reads back unchanged
    R['model_tree_before_change_date'] = s.q("select default_member from ul.model_dimensions_at(%s, '2026-12-15', null) where dim = 'CostCentre'", (opex,)) == [(ccs[0],)]
    R['model_tree_after_change_date'] = s.q("select default_member from ul.model_dimensions_at(%s, '2027-01-15', null) where dim = 'CostCentre'", (opex,)) == [('CC_NEW',)]
    R['model_tree_as_known_before'] = s.q("select default_member from ul.model_dimensions_at(%s, '2027-01-15', %s) where dim = 'CostCentre'", (opex, t_cs - 1)) == [(ccs[0],)]

    # ------------------------------------------------------------------ C2: the catalogue image (decision 200)
    img = s.q("select meta_tx, encode(hash, 'hex'), body from ul.catalogue_image where tenant_id = ul.t() and application_id = 1 and meta_tx = %s", (t_cs,))
    R['image_compiled_at_the_apply'] = len(img) == 1 and any(m[2] == 'CC_NEW' for m in img[0][2]['members'])
    R['image_before_apply_lacks_new_member'] = not any(m[2] == 'CC_NEW' for m in s.one("select body from ul.catalogue_image_at(1, %s)", (t_cs - 1,))['members'])
    R['image_hash_is_its_body'] = s.one("select hash = sha256(convert_to(body::text, 'utf8')) from ul.catalogue_image where tenant_id = ul.t() and application_id = 1 and meta_tx = %s", (t_cs,))
    R['structure_commit_named_in_changes'] = s.one("select count(*) from ul.commit_log where tenant_id = ul.t() and tx = %s and kind = 'structure'", (t_cs,)) == 1
    bad = s.one("select ul.cs_open(1, 'catalogue', 'Wrong tree', '2027-01-01', %s)", (A,))
    s.q("""select ul.ci_stage(%s, 'model_dimension', 'set', '{"model": "Opex", "dim": "CostCentre"}', '{"link_type": "entity_rollup"}')""", (bad,))
    s.q("select ul.cs_submit(%s)", (bad,)); approve(s, bad, B); s.commit()
    R['compile_error_rolls_back'] = refused(s, "select ul.cs_apply(%s, %s)", (bad, A), 'does not hold together', 'UL422')
    R['rolled_back_set_still_approved'] = s.one("select status from ul.change_set where tenant_id = ul.t() and change_set_id = %s", (bad,)) == 'approved'
    s.q("update ul.change_set set status = 'withdrawn' where tenant_id = ul.t() and change_set_id = %s", (bad,)); s.commit()
    # Engine and the rule compiler read the same image at a commit; a class changed after it is seen only from then
    from ulp import catalogue
    from ulp.rules import Catalog
    t_before = s.one("select max(tx) from ul.commit_log where tenant_id = ul.t()")
    s.commit()

    # health after go-live: the new account needs a card (it does not block anything once live), the new cost centre a tree
    health = s.q("select severity, finding, object from ul.catalogue_health(1)")
    R['health_flags_new_measure_without_meaning'] = ('error', 'no_meaning', 'A_NEW') in health
    R['health_flags_member_in_no_tree'] = ('warning', 'member_in_no_tree', 'CostCentre CC_NEW') in health
    cm = s.one("select ul.cs_open(1, 'catalogue', 'Meaning for A_NEW', '2027-01-01', %s)", (A,))
    s.q("select ul.ci_stage(%s, 'meaning', 'set', %s, %s)", (cm, json.dumps({'dim': 'Account', 'code': 'A_NEW'}),
        json.dumps({'description': 'Tonnes of ore milled at the new plant', 'synonyms': ['ore milled', 'throughput'], 'owner': 'Plant controller',
                    'example': '1,200 tonnes in January'})))
    s.q("select ul.cs_submit(%s)", (cm,)); approve(s, cm, B); s.commit()
    s.q("select ul.cs_apply(%s, %s)", (cm, A)); s.commit()
    R['meaning_through_change_set'] = ('error', 'no_meaning', 'A_NEW') not in s.q("select severity, finding, object from ul.catalogue_health(1)")
    R['new_meaning_searchable'] = srch('throughput')[:1] == [('measure', 'A_NEW', 'synonym')]
    R['direct_meaning_refused_once_live'] = refused(s, "select ul.meaning_set('member', 99998, 'Another description here', '{}', null, null, ul.begin_commit(%s, 'config', '\\x00'))",
                                                    (A,), 'only through an approved change set', 'UL403')

    # ------------------------------------------------------------------ C0: member properties from an effective date
    cs2 = s.one("select ul.cs_open(1, 'catalogue', 'Measures', '2027-01-01', %s)", (A,))
    unit_q = s.one("select code from ul.unit where tenant_id = ul.t() and kind <> 'currency' order by unit_id limit 1")
    s.q("select ul.ci_stage(%s, 'member_prop', 'set', '{\"dim\": \"Account\", \"code\": \"A_NEW\", \"prop\": \"measure_type\"}', '{\"value\": \"quantity\"}')", (cs2,))
    s.q("select ul.ci_stage(%s, 'member_prop', 'set', '{\"dim\": \"Account\", \"code\": \"A_NEW\", \"prop\": \"default_unit\"}', %s)",
        (cs2, json.dumps({'value': unit_q})))
    s.q("select ul.ci_stage(%s, 'member_prop', 'set', %s, '{\"value\": \"avg\", \"from\": \"2027-03-01\"}')",
        (cs2, json.dumps({'dim': 'Account', 'code': acc_facts_code, 'prop': 'default_rollup'})))
    s.q("select ul.cs_submit(%s)", (cs2,)); approve(s, cs2, B); s.commit()
    s.q("select ul.cs_apply(%s, %s)", (cs2, A)); s.commit()
    a_new = mid('Account', 'A_NEW')
    R['type_before_its_date'] = s.one("select ul.member_prop(%s, 'measure_type', '2026-12-31')", (a_new,)) == 'money'
    R['type_from_its_date'] = s.one("select ul.member_prop(%s, 'measure_type', '2027-01-02')", (a_new,)) == 'quantity'
    R['unit_from_its_date'] = s.one("select ul.member_prop(%s, 'default_unit', '2027-01-02')", (a_new,)) == unit_q
    R['member_row_unchanged'] = s.one("select measure_type from ul.member where tenant_id = ul.t() and member_id = %s", (a_new,)) == 'money'
    ops = lambda d: dict((c, o) for c, o, _, _ in s.q("select * from ul.rollup_ops(1, null, %s)", (d,)))
    R['rollup_read_before_its_date'] = ops('2027-02-01').get(acc_facts_code) is None
    R['rollup_read_from_its_date'] = ops('2027-03-15').get(acc_facts_code) == 'avg'
    cs3 = s.one("select ul.cs_open(1, 'catalogue', 'Retype a used account', '2027-01-01', %s)", (A,))
    s.q("select ul.ci_stage(%s, 'member_prop', 'set', %s, '{\"value\": \"quantity\"}')",
        (cs3, json.dumps({'dim': 'Account', 'code': acc_facts_code, 'prop': 'measure_type'})))
    s.q("select ul.cs_submit(%s)", (cs3,)); approve(s, cs3, B); s.commit()
    R['type_with_facts_refused'] = refused(s, "select ul.cs_apply(%s, %s)", (cs3, A), 'holds facts', 'UL422')
    e_then, e_now = Engine(s, 1, t_before), Engine(s, 1)
    c_then, c_now = Catalog(s, 1, t_before), Catalog(s, 1)
    R['engine_and_calc_one_image_then'] = e_then.catalogue.hash == c_then.image.hash and e_now.catalogue.hash == c_now.image.hash
    R['image_moves_with_metadata'] = e_then.catalogue.meta_tx < e_now.catalogue.meta_tx
    R['type_read_from_image_at_commit'] = (c_then.atype.get('A_NEW') == {'MONEY': 1} and c_now.image.member_prop(a_new, 'measure_type') in ('money', 'quantity'))
    t0 = __import__('time').perf_counter(); catalogue.image(s, 1); warm = (__import__('time').perf_counter() - t0) * 1000
    R['warm_image_read_ms'] = round(warm, 2)
    R['warm_image_read_under_50ms'] = warm < 50

    # ------------------------------------------------------------------ C1: two change sets on one object (decision 199)
    key = json.dumps({'dim': 'Account', 'code': 'A_NEW', 'attr': 'per_unit'})
    c1 = s.one("select ul.cs_open(1, 'catalogue', 'Per unit kg', '2027-01-01', %s)", (A,))
    c2 = s.one("select ul.cs_open(1, 'catalogue', 'Per unit bbl', '2027-01-01', %s)", (B,))
    s.q("select ul.ci_stage(%s, 'attribute', 'set', %s, '{\"value\": \"kg\"}')", (c1, key))
    s.q("select ul.ci_stage(%s, 'attribute', 'set', %s, '{\"value\": \"bbl\"}')", (c2, key))
    s.q("select ul.cs_submit(%s), ul.cs_submit(%s)", (c1, c2)); approve(s, c1, B); approve(s, c2, A); s.commit()
    s.q("select ul.cs_apply(%s, %s)", (c1, A)); s.commit()
    s.commit()
    try:
        s.q("select ul.cs_apply(%s, %s)", (c2, B)); s.rollback(); R['stale_refused'] = dict(ok=False, got='accepted')
    except Exception as x:
        s.rollback()
        d = json.loads(x.diag.message_detail or '{}')
        R['stale_refused'] = dict(ok=x.sqlstate == 'UL409' and 'is stale' in str(x), got=str(x).splitlines()[0][:240])
        R['stale_names_item_then_now_who'] = dict(ok=d.get('item') == 1 and d.get('then') is None and d.get('changed_by') == 'Admin'
                                                  and [v['value'] for v in d.get('now') or []] == ['kg'], detail=d)
    R['rebase_moves_one_item'] = s.one("select ul.cs_rebase(%s)", (c2,)) == 1
    s.commit()
    R['rebase_clears_the_approval'] = s.q("select status, approved_by from ul.change_set where tenant_id = ul.t() and change_set_id = %s", (c2,)) == [('submitted', None)]
    R['approved_set_back_only_by_rebase'] = refused(s, "update ul.change_set set status = 'submitted', approved_by = null, approved_tx = null, preview_hash = null where tenant_id = ul.t() and change_set_id = %s",
                                                    (cs3,), 'only by a rebase')
    R['approval_set_once'] = refused(s, "update ul.change_set set approved_by = %s where tenant_id = ul.t() and change_set_id = %s",
                                     (A, cs3), 'set once, at approval')
    approve(s, c2, A); s.commit()
    s.q("select ul.cs_apply(%s, %s)", (c2, B)); s.commit()
    R['second_applies_after_rebase'] = s.q("""select a.value #>> '{}' from ul.member_attr a join ul.attr_definition d on d.tenant_id = a.tenant_id and d.attr_id = a.attr_id
        where a.tenant_id = ul.t() and a.member_id = %s and d.code = 'per_unit' and a.tx_to is null""", (a_new,)) == [('bbl',)]
    R['earlier_value_kept'] = s.one("""select count(*) from ul.member_attr a join ul.attr_definition d on d.tenant_id = a.tenant_id and d.attr_id = a.attr_id
        where a.tenant_id = ul.t() and a.member_id = %s and d.code = 'per_unit' and a.value = '"kg"' and a.tx_to is not null""", (a_new,)) == 1
    # ------------------------------------------------------------------ C4: a live tenant's pack is a change set (decisions 198, 203)
    from ulp.pack import Loader
    built = Loader(s, actor=BOT)        # an AI builder's output, applied by an agent
    pk = {'members': {'Account': [{'code': 'Ore_Milled', 'class': 'statistical', 'measure': 'quantity', 'unit': unit_q}],
                      'CostCentre': [{'code': 'CC_BOT1'}, {'code': 'CC_BOT2'}]},
          'trees': [{'type': 'cc_rollup', 'tree': {grand: ['CC_BOT1', 'CC_BOT2']}}],
          'meanings': [dict(dim='Account', code='Ore_Milled', description='Tonnes of ore through the mill', synonyms=['mill throughput'],
                            owner='Plant controller', example='900 tonnes in March')]}
    got = built.apply(pk, 'essbase builder')
    s.commit()
    bcs = got.get('change_set')
    items = s.q("select item_no, kind, op, object_key, evidence->>'source' from ul.change_item where tenant_id = ul.t() and change_set_id = %s order by item_no", (bcs,))
    R['live_pack_becomes_change_set'] = dict(items=len(items), ok=bool(bcs) and s.one("select status from ul.change_set where tenant_id = ul.t() and change_set_id = %s", (bcs,)) == 'submitted'
                                              and {k for _, k, _, _, _ in items} == {'member', 'link', 'meaning'} and all(e == 'essbase builder' for *_, e in items))
    R['nothing_written_before_approval'] = s.one("select count(*) from ul.member where tenant_id = ul.t() and code in ('Ore_Milled', 'CC_BOT1', 'CC_BOT2')") == 0
    bot2 = [n for n, k, _, key, _ in items if k == 'link' and key['from'] == 'CC_BOT2'][0]
    R['agent_cannot_decide'] = refused(s, "select ul.ci_decide(%s, %s, 'accepted', %s)", (bcs, 1, BOT), 'only a person')
    for n, k, *_ in items:
        s.q("select ul.ci_decide(%s, %s, %s, %s)", (bcs, n, 'rejected' if n == bot2 else 'accepted', B))
    approve(s, bcs, B); s.commit()
    s.q("select ul.cs_apply(%s, %s)", (bcs, A)); s.commit()
    R['accepted_items_applied'] = s.one("select count(*) from ul.member where tenant_id = ul.t() and code in ('Ore_Milled', 'CC_BOT1', 'CC_BOT2')") == 3
    R['account_class_from_pack'] = s.one("select statement_class from ul.account_class where tenant_id = ul.t() and account_id = %s and tx_to is null", (mid('Account', 'Ore_Milled'),)) == 'statistical'
    R['rejected_link_left_out'] = s.q("""select f.code from ul.link l join ul.member f on f.tenant_id = l.tenant_id and f.member_id = l.from_member_id
        where l.tenant_id = ul.t() and l.link_type_id = ul.lt(1, 'cc_rollup') and l.tx_to is null and f.code in ('CC_BOT1', 'CC_BOT2')""") == [('CC_BOT1',)]
    R['acceptance_per_agent_and_kind'] = s.q("select item_kind, accepted, rejected from ul.v_change_item_acceptance where tenant_id = ul.t() and author = 'Bot' order by 1") == [
        ('link', 1, 1), ('meaning', 1, 0), ('member', 3, 0)]
    try:
        Loader(s, actor=A).apply({'units': [{'code': 'XX', 'kind': 'count', 'scale': 0}]}, 'late unit'); s.rollback()
        R['live_pack_refuses_what_it_cannot_stage'] = False
    except ValueError as x:
        s.rollback(); R['live_pack_refuses_what_it_cannot_stage'] = 'not units' in str(x)

    # ------------------------------------------------------------------ C4: the model document (decision 196)
    # tables -> document -> items -> tables: each of the default's five models read as a document and staged back
    # gives no item; a changed document stages only its changes, and after apply the tables give the changed document
    doc = lambda m: s.one("select ul.model_doc(1, %s)", (m,))
    models = ('Workforce', 'Revenue', 'Opex', 'Capex', 'CashFlow')
    rt = s.one("select ul.cs_open(1, 'model', 'round trip', current_date, %s)", (A,))
    R['model_document_round_trip_no_items'] = dict(items={m: s.one("select ul.model_doc_stage(%s, %s)", (rt, json.dumps(doc(m)))) for m in models},
                                                   measures={m: len(doc(m)['measures']) for m in models})
    R['model_document_round_trip_no_items']['ok'] = (all(v == 0 for v in R['model_document_round_trip_no_items']['items'].values())
                                                     and all(v > 0 for v in R['model_document_round_trip_no_items']['measures'].values()))
    s.q("update ul.change_set set status = 'withdrawn' where tenant_id = ul.t() and change_set_id = %s", (rt,)); s.commit()
    d0 = doc('Opex'); d1 = json.loads(json.dumps(d0))
    gone, kept = d1['measures'][-1]['code'], d1['measures'][0]
    d1['measures'] = d1['measures'][:-1]
    cls = next((x['class'] for x in d0['measures'] if 'class' in x), None)
    new_m = dict(dim='Account', code='Opex_Software', role='input', type='money', rollup='sum',
                 meaning=dict(description='Software subscriptions the teams pay for each month', synonyms=['SaaS', 'licences'],
                              owner='Controller', example='Design tool seats for twelve people'))
    if cls: new_m['class'] = cls
    unit = next((x['unit'] for x in d0['measures'] if 'unit' in x), None)
    if unit: new_m['unit'] = unit
    d1['measures'].append(new_m)
    d1['measures'][0] = dict(kept, rollup='last' if kept.get('rollup') != 'last' else 'sum')
    d1['measures'].sort(key=lambda x: (x['dim'], x['code']))
    mc = s.one("select ul.cs_open(1, 'model', 'Opex: software, rollup, retire', current_date, %s)", (A,))
    n = s.one("select ul.model_doc_stage(%s, %s)", (mc, json.dumps(d1)))
    kinds = [k for (k,) in s.q("select kind || ':' || op from ul.change_item where tenant_id = ul.t() and change_set_id = %s order by item_no", (mc,))]
    s.q("select ul.cs_submit(%s)", (mc,)); approve(s, mc, B); s.commit()
    s.q("select ul.cs_apply(%s, %s)", (mc, A)); s.commit()
    d2 = doc('Opex')
    R['model_document_changed_and_applied'] = dict(items=kinds, removed=gone, ok=n == 5 and sorted(kinds) == sorted(
        ['member:add', 'model_account:set', 'meaning:set', 'member_prop:set', 'model_account:end']) and d2 == d1)
    if d2 != d1:
        R['model_document_changed_and_applied']['diff'] = [x for x in d2['measures'] if x not in d1['measures']][:3]
    bad = json.loads(json.dumps(d2)); bad['measures'][0] = dict(bad['measures'][0], **{'class': {'statement_class': 'asset'}})
    cx = s.one("select ul.cs_open(1, 'model', 'class change', current_date, %s)", (A,)); s.commit()
    R['class_change_of_existing_measure_refused'] = refused(s, "select ul.model_doc_stage(%s, %s)", (cx, json.dumps(bad)), "decision 151's reshape")

    # ------------------------------------------------------------------ C4: a vendor upgrade, three ways (decision 206)
    # release 1 of a pack holds the Opex document as shipped; the customer then edited one measure's rollup and added
    # Opex_Software. Release 2 changes that edited measure (a conflict), changes another one (taken), and adds Opex_Cloud
    from tests.t14_ledger_api import su
    cur = doc('Opex')
    base = json.loads(json.dumps(cur)); base['measures'] = [x for x in base['measures'] if x['code'] != 'Opex_Software']
    m1, m2 = base['measures'][0]['code'], base['measures'][1]['code']
    base['measures'][0]['rollup'] = d0['measures'][0].get('rollup', 'sum')
    vend = json.loads(json.dumps(base))
    vend['measures'][0]['rollup'] = 'avg'
    vend['measures'][1]['rollup'] = 'min' if base['measures'][1].get('rollup') != 'min' else 'max'
    cloud = dict(new_m, code='Opex_Cloud', meaning=dict(new_m['meaning'], description='Cloud hosting and compute the teams use each month'))
    vend['measures'].append(cloud); vend['measures'].sort(key=lambda x: (x['dim'], x['code']))
    man1, man2 = dict(pack='opex_std', model_docs=[base]), dict(pack='opex_std', model_docs=[vend])
    a = su()
    for v_, m_ in ((1, man1), (2, man2)):
        a.execute("insert into ul.vendor_pack_release (pack_code, version, manifest_sha256, industry) values ('opex_std', %s, sha256(convert_to(%s::jsonb::text, 'utf8')), 'any')",
                  (v_, json.dumps(m_)))
    s.begin(A); s.q("select ul.vendor_pack_begin('opex_std', 1, %s::jsonb, %s)", (json.dumps(man1), A)); s.commit()
    R['vendor_upgrade_needs_installed_base'] = refused(s, "select ul.vendor_upgrade(1, 'opex_std', 2, %s, 3, %s, %s)", (json.dumps(man2), json.dumps(man2), A), 'published releases')
    vu = s.one("select ul.vendor_upgrade(1, 'opex_std', 1, %s, 2, %s, %s)", (json.dumps(man1), json.dumps(man2), A)); s.commit()
    its = s.q("select kind || ':' || op, object_key->>'code', case when evidence ? 'conflict' then 'conflict' else 'clean' end from ul.change_item where tenant_id = ul.t() and change_set_id = %s order by item_no", (vu,))
    s.q("select ul.cs_submit(%s)", (vu,)); approve(s, vu, B); s.commit()
    s.q("select ul.cs_apply(%s, %s)", (vu, A)); s.commit()
    after = {x['code']: x for x in doc('Opex')['measures']}
    R['vendor_upgrade_three_way'] = dict(items=[list(x) for x in its], ok=
        sorted((k, c_, f_) for k, c_, f_ in its) == sorted([('member_prop:set', m1, 'conflict'), ('member_prop:set', m2, 'clean'), ('member:add', 'Opex_Cloud', 'clean'),
                                                          ('model_account:set', 'Opex_Cloud', 'clean'), ('meaning:set', 'Opex_Cloud', 'clean')])
        and after[m1].get('rollup') == cur['measures'][0].get('rollup') and after[m2].get('rollup') == vend['measures'][1].get('rollup')
        and 'Opex_Cloud' in after and 'Opex_Software' in after
        and s.one("select max(version) from ul.vendor_pack_install where tenant_id = ul.t() and pack_code = 'opex_std'") == 2)
    return finish(R, f'{RESULTS}/t26_catalogue.json', info=('warm_image_read_ms',))


if __name__ == '__main__':
    sys.exit(main())
