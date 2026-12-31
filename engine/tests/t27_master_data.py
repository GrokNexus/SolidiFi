"""Master data step MD0 (section 12 item 93), first part: decisions 213 and 214.

213, one property definition: a percent with a range refuses 1.2; a code format, a value unique within its dimension
and a value set only at creation are each refused when broken; a platform attribute may be narrowed (fewer allowed
values, required) and never widened or loosened, and no definition's code, type or source ever changes.

214, values resolve at apply: a cost centre's region inherits along the cost-centre tree from the nearest ancestor that
has one typed, and a member with no such ancestor takes the default; a reorg's preview lists every member whose value
changes, and applying it changes their values from its date and not before; a typed value set by a change set flows to
the members below from its date. Built on the default pack and the day-one company. Synthetic data only."""
import sys, json
sys.path.insert(0, __import__('os').environ.get('UL_ROOT', '.'))
from tests.common import *
from tests.t01_dayone import OUT
from ulp.pack import Loader
from datetime import timedelta

RESULTS = 'results'


def refused(s, sql, args, needle):
    s.commit()
    try:
        s.q(sql, args); s.rollback()
        return dict(ok=False, got='accepted')
    except Exception as x:
        s.rollback()
        m = str(x).splitlines()[0]
        return dict(ok=needle.lower() in m.lower(), got=m[:240])


def main():
    s, e, g, same, L = build('t27md', OUT)
    R = {'core_catalog_unchanged': same}
    pr = dict(s.q("select display_name, principal_id from ul.principal where tenant_id = ul.t()"))
    A, B = pr['Admin'], pr['Approver']
    mid = lambda dim, code: s.one("""select m.member_id from ul.member m join ul.dim d on d.tenant_id = m.tenant_id and d.dim_id = m.dim_id
                                     where m.tenant_id = ul.t() and d.code = %s and m.code = %s""", (dim, code))
    aid = lambda code: s.one("select attr_id from ul.attr_definition where tenant_id = ul.t() and code = %s", (code,))
    s.commit()
    La = Loader(s, actor=A); La.app = 1
    La.apply({'attrs': [
        {'dim': 'Entity', 'code': 'working_interest', 'type': 'percent', 'checks': {'min': 0, 'max': 1}},
        {'dim': 'Entity', 'code': 'tax_code', 'type': 'text', 'checks': {'format': '^[A-Z]{2}[0-9]{4}$'}},
        {'dim': 'Entity', 'code': 'founded_in', 'type': 'list', 'allowed': ['US', 'GB', 'DE'], 'checks': {'set_once': True}},
        {'dim': 'Entity', 'code': 'reporting_class', 'type': 'list', 'allowed': ['A', 'B', 'C'], 'platform': True},
        {'dim': 'CostCentre', 'code': 'legacy_code', 'type': 'text', 'checks': {'unique': True}},
        {'dim': 'CostCentre', 'code': 'region_note', 'type': 'text'},
        {'dim': 'CostCentre', 'code': 'cc_name', 'type': 'text', 'role': 'label'},
        {'dim': 'CostCentre', 'code': 'region', 'type': 'list', 'allowed': ['AMER', 'EMEA', 'APAC', 'NONE'], 'inherit': 'cc_rollup', 'default': 'NONE'}]},
        'master data definitions')
    s.commit()
    ents = [c for (c,) in s.q("""select m.code from ul.member m join ul.dim d on d.tenant_id = m.tenant_id and d.dim_id = m.dim_id
                                  where m.tenant_id = ul.t() and d.code = 'Entity' order by m.member_id""")]
    ccs = [c for (c,) in s.q("""select m.code from ul.member m join ul.dim d on d.tenant_id = m.tenant_id and d.dim_id = m.dim_id
                                 where m.tenant_id = ul.t() and d.code = 'CostCentre' and m.code like 'CC\\_%%' order by m.member_id""")]
    put = lambda m, a, v, frm=None: ("""insert into ul.member_attr (tenant_id, member_id, attr_id, value, valid, tx_from)
        values (ul.t(), %s, %s, %s, daterange(%s, null), (select max(tx) from ul.commit_log where tenant_id = ul.t()))""",
                                    (m, aid(a), json.dumps(v), frm))

    # ---------------------------------------------------------------- 213: checks on every typed value
    D = R['definitions'] = {}
    e0, e1 = mid('Entity', ents[0]), mid('Entity', ents[1])
    D['a_percent_above_its_range_refused'] = refused(s, *put(e0, 'working_interest', 1.2), 'takes 0 to 1')
    D['a_percent_takes_a_number'] = refused(s, *put(e0, 'working_interest', 'sixty'), 'takes a number')
    s.q(*put(e0, 'working_interest', 0.6)); s.commit()
    D['a_percent_in_range_accepted'] = s.one("select value from ul.member_attr where tenant_id = ul.t() and member_id = %s and attr_id = %s and tx_to is null",
                                             (e0, aid('working_interest'))) == 0.6
    D['a_code_format_refused'] = refused(s, *put(e0, 'tax_code', 'gb12'), 'does not match the format')
    s.q(*put(e0, 'tax_code', 'GB1234')); s.commit()
    c0, c1 = mid('CostCentre', ccs[0]), mid('CostCentre', ccs[1])
    s.q(*put(c0, 'legacy_code', 'L-100')); s.commit()
    D['a_unique_value_held_by_another_refused'] = refused(s, *put(c1, 'legacy_code', 'L-100'), 'unique within CostCentre')
    s.q("""insert into ul.member_attr (tenant_id, member_id, attr_id, value, valid, tx_from)
           values (ul.t(), %s, %s, '"US"', daterange('2020-01-01', '2024-01-01'), (select max(tx) from ul.commit_log where tenant_id = ul.t()))""",
        (e1, aid('founded_in'))); s.commit()
    D['a_value_set_only_at_creation_refused'] = refused(s, *put(e1, 'founded_in', 'GB', '2024-01-01'), 'set only at creation')
    upd = "update ul.attr_definition set {} where tenant_id = ul.t() and code = 'reporting_class'"
    s.q(upd.format("allowed = '[\"A\", \"B\"]'")); s.commit()
    D['a_platform_list_narrowed'] = s.one("select allowed from ul.attr_definition where tenant_id = ul.t() and code = 'reporting_class'") == ['A', 'B']
    D['a_platform_list_widened_refused'] = refused(s, upd.format("allowed = '[\"A\", \"B\", \"Z\"]'"), (), 'may be narrowed, never widened')
    s.q(upd.format("required = true")); s.commit()
    D['a_platform_attribute_made_required'] = s.one("select required from ul.attr_definition where tenant_id = ul.t() and code = 'reporting_class'") is True
    D['a_required_platform_attribute_loosened_refused'] = refused(s, upd.format("required = false"), (), 'may not be loosened')
    D['a_definition_type_never_changes'] = refused(s, "update ul.attr_definition set data_type = 'text' where tenant_id = ul.t() and code = 'working_interest'",
                                                   (), 'never change')
    D['a_definition_never_deleted'] = refused(s, "delete from ul.attr_definition where tenant_id = ul.t() and code = 'tax_code'", (), 'never deleted')

    # ---------------------------------------------------------------- 214: inherited along a tree, resolved at apply
    H = R['inherit'] = {}
    tree = {m: p for m, p, d in s.q("select member, parent, depth from ul.structure_export(1, 'cc_rollup', '2026-01-15')")}
    groups = sorted({p for m, p in tree.items() if p and m.startswith('CC_')})
    g1, g2 = groups[0], groups[1]
    leaf = sorted(m for m, p in tree.items() if p == g1)[0]
    others_g1 = sorted(m for m, p in tree.items() if p == g1 and m != leaf)
    t1 = s.begin(A)
    for gcode, v in ((g1, 'AMER'), (g2, 'EMEA')):
        # typed over the default the definitions' load resolved (ul.dated_set closes what it replaces)
        s.q("select ul.dated_set('ul.member_attr', %s, %s, '2026-01-01', %s)",
            (json.dumps({'member_id': mid('CostCentre', gcode), 'attr_id': aid('region')}), json.dumps({'value': v}), t1))
    res = s.one("select ul.attr_resolve_all(1, null, %s)", (t1,)); s.commit()
    val = lambda code, d: s.one("""select jsonb_build_array(value, origin, ul.member_code(origin_member_id)) from ul.member_attr
        where tenant_id = ul.t() and member_id = %s and attr_id = %s and tx_to is null and valid @> %s::date""", (mid('CostCentre', code), aid('region'), d))
    H['a_leaf_inherits_from_its_group'] = dict(resolved=res, got=val(leaf, '2026-02-01'), ok=val(leaf, '2026-02-01') == ['AMER', 'inherited', g1])
    roots = sorted(m for m, p in tree.items() if p is None)
    lone_root_default = [r_ for r_ in roots if val(r_, '2026-02-01') and val(r_, '2026-02-01')[1] == 'default']
    H['a_member_with_no_typed_ancestor_takes_the_default'] = dict(roots=roots, got=[val(r_, '2026-02-01') for r_ in roots],
                                                                 ok=bool(lone_root_default) and val(lone_root_default[0], '2026-02-01')[0] == 'NONE')
    H['the_group_keeps_its_typed_value'] = dict(got=val(g1, '2026-02-01'), before=val(g1, '2025-12-31'), ok=val(g1, '2026-02-01') == ['AMER', 'typed', None] and val(g1, '2025-12-31') == ['NONE', 'default', None])

    cs = s.one("select ul.cs_open(1, 'reorg', 'Move one cost centre to the second group', '2026-04-01', %s)", (A,))
    s.q("select ul.cs_move(%s, 'cc_rollup', %s, %s)", (cs, mid('CostCentre', leaf), mid('CostCentre', g2))); s.commit()
    fo = [list(x) for x in s.q("select attribute, member, before, after, from_member from ul.cs_follow_ons(%s)", (cs,))]
    H['the_preview_lists_the_members_whose_value_changes'] = dict(follow_ons=fo, ok=fo == [['region', leaf, 'AMER', 'EMEA', g2]])
    s.commit(); s.q("set transaction read only")   # the preview reads inside a stable function: it writes nothing
    ro = s.one("select jsonb_agg(to_jsonb(f)) from ul.cs_follow_ons(%s) f", (cs,)); s.rollback()
    H['the_preview_writes_nothing'] = dict(got=ro, ok=bool(ro) and ro[0]['member'] == leaf)
    s.q("select ul.cs_submit(%s)", (cs,)); s.q("select ul.cs_approve(%s, %s, ul.cs_fingerprint(%s))", (cs, B, cs)); s.commit()
    s.q("select ul.cs_apply(%s, %s)", (cs, A)); s.commit()
    H['the_move_changes_the_value_from_its_date_and_not_before'] = dict(
        before=val(leaf, '2026-03-31'), after=val(leaf, '2026-04-30'),
        ok=val(leaf, '2026-03-31') == ['AMER', 'inherited', g1] and val(leaf, '2026-04-30') == ['EMEA', 'inherited', g2])
    H['members_it_did_not_move_keep_their_value'] = all(val(m, '2026-04-30') == ['AMER', 'inherited', g1] for m in others_g1)

    c2 = s.one("select ul.cs_open(1, 'catalogue', 'First group moves to APAC', '2026-06-01', %s)", (A,))
    s.q("select ul.ci_stage(%s, 'attribute', 'set', %s, %s)", (c2, json.dumps({'dim': 'CostCentre', 'code': g1, 'attr': 'region'}), json.dumps({'value': 'APAC'})))
    s.q("select ul.cs_submit(%s)", (c2,)); s.q("select ul.cs_approve(%s, %s, ul.cs_fingerprint(%s))", (c2, B, c2)); s.commit()
    s.q("select ul.cs_apply(%s, %s)", (c2, A)); s.commit()
    H['a_typed_value_flows_to_the_members_below_from_its_date'] = dict(
        may=[val(m, '2026-05-31') for m in others_g1[:2]], june=[val(m, '2026-06-30') for m in others_g1[:2]], moved=val(leaf, '2026-06-30'),
        ok=bool(others_g1) and all(val(m, '2026-05-31') == ['AMER', 'inherited', g1] and val(m, '2026-06-30') == ['APAC', 'inherited', g1] for m in others_g1)
           and val(leaf, '2026-06-30') == ['EMEA', 'inherited', g2])
    H['history_as_of_an_earlier_commit_is_kept'] = s.one("""select value from ul.member_attr where tenant_id = ul.t() and member_id = %s and attr_id = %s
        and tx @> %s::bigint and valid @> date '2026-06-30'""", (mid('CostCentre', others_g1[0]), aid('region'), t1)) == 'AMER' if others_g1 else False
    H['an_inherited_value_is_never_typed_over_a_typed_one'] = s.one("""select count(*) from ul.member_attr a join ul.member_attr b on b.tenant_id = a.tenant_id
        and b.member_id = a.member_id and b.attr_id = a.attr_id and b.tx_to is null and b.valid && a.valid and b.origin <> a.origin
        where a.tenant_id = ul.t() and a.attr_id = %s and a.tx_to is null""", (aid('region'),)) == 0
    # ---------------------------------------------------------------- 225: one expression language for selecting members
    X = R['selector'] = {}
    sel = lambda ex, d='2026-06-30': [m for (m,) in s.q("select member from ul.member_select(1, 'CostCentre', %s, %s)", (ex, d))]
    tree6 = {m: p for m, p, d_ in s.q("select member, parent, depth from ul.structure_export(1, 'cc_rollup', '2026-06-30')")}
    under_g1 = sorted(m for m, p in tree6.items() if p == g1)
    X['leaves_under_a_group'] = dict(got=sel(f'leaf and ancestor = {g1}'), ok=sel(f'leaf and ancestor = {g1}') == under_g1)
    X['the_set_functions_are_selectors'] = sel(f'children({g1})') == under_g1 and sel(f'idescendants({g1})') == sorted([g1] + under_g1)
    X['an_inherited_property_on_a_date'] = dict(june=sel('region = "APAC"'), may=sel('region = "APAC"', '2026-05-31'),
                                               ok=sel('region = "APAC"') == sorted([g1] + others_g1) and sel('region = "APAC"', '2026-05-31') == [])
    X['the_origin_of_a_value'] = sel('region = "APAC" and origin(region) = "typed"') == [g1]
    X['code_patterns_brackets_and_not'] = dict(got=sel('code like "CC_*" and not (ancestor = ALL_CC)'),
                                               ok=sel('code like "CC_*"') == sorted(m for m in tree6 if m.startswith('CC_'))
                                                  and sel('code like "CC_*" and not (ancestor = ALL_CC)') == [])
    X['level'] = dict(got=sel('level = 1'), ok=sel('level = 1') == sorted(m for m, p in tree6.items() if p and tree6.get(p) is None))
    t_since = s.one("select current_date")
    X['changed_since_a_date'] = dict(got=sel(f'changed since "{t_since}" and region = "AMER"', '2026-02-01'),
        ok=set(sel(f'changed since "{t_since}" and region = "AMER"', '2026-02-01')) >= {g1} and sel(f'changed since "{t_since + timedelta(days=2)}"', '2026-02-01') == [])
    X['changed_since_takes_a_date'] = refused(s, "select * from ul.member_select(1, 'CostCentre', 'changed since \"soon\"', '2026-06-30')", (), 'takes a date')
    X['in_a_list'] = dict(got=sel('region in ("EMEA", "APAC") and leaf'),
                          ok=sel('region in ("EMEA", "APAC") and leaf') == sorted(m for m, p in tree6.items() if p in (g1, g2) and m.startswith('CC_')))
    X['a_broken_selector_names_its_fault'] = refused(s, "select * from ul.member_select(1, 'CostCentre', %s, '2026-06-30')", ('leaf and',), 'missing at its end')
    X['an_unknown_attribute_refused'] = refused(s, "select * from ul.member_select(1, 'CostCentre', %s, '2026-06-30')", ('colour = "red"',), 'not an attribute')
    X['text_outside_the_language_refused'] = refused(s, "select * from ul.member_select(1, 'CostCentre', %s, '2026-06-30')", ('code = "x"; drop table ul.member',),
                                                     'not part of the language')
    X['a_quote_in_a_value_stays_a_value'] = sel('code = "x\' or 1=1 or \'y"') == []
    # ---------------------------------------------------------------- 215, 216: select, act, preview, stage
    O = R['operations'] = {}
    g3 = groups[2]
    under = lambda g_, d='2026-07-31': sorted(m for m, p, d_ in s.q("select member, parent, depth from ul.structure_export(1, 'cc_rollup', %s)", (d,)) if p == g_)
    emea = sel('leaf and region = "EMEA"', '2026-08-01')
    cs1 = s.one("select ul.cs_open(1, 'catalogue', 'EMEA leaves to APAC', '2026-08-01', %s)", (A,))
    r1 = s.one("select ul.cs_stage_op(%s, 'CostCentre', 'leaf and region = \"EMEA\"', %s, %s)", (cs1, json.dumps({'set': {'attr': 'region', 'value': 'APAC'}}), A))
    s.commit()
    O['one_operation_stages_an_item_per_member'] = dict(result=r1, ok=r1['matched'] == len(emea) == r1['items'] and len(emea) > 1
        and s.one("select count(*) from ul.change_item where tenant_id = ul.t() and change_set_id = %s and change_op = 1", (cs1,)) == len(emea))
    s.q("select ul.cs_submit(%s)", (cs1,)); s.q("select ul.cs_approve(%s, %s, ul.cs_fingerprint(%s))", (cs1, B, cs1)); s.commit()
    # another member comes to match the selector before the set applies: the apply is refused, naming it
    extra = under(g3)[0]
    t2 = s.begin(A)
    s.q("select ul.dated_set('ul.member_attr', %s, %s, '2026-01-01', %s)",
        (json.dumps({'member_id': mid('CostCentre', extra), 'attr_id': aid('region')}), json.dumps({'value': 'EMEA'}), t2)); s.commit()
    O['a_different_match_at_apply_refused'] = refused(s, "select ul.cs_apply(%s, %s)", (cs1, A), f'added {extra}')
    cs2 = s.one("select ul.cs_open(1, 'catalogue', 'EMEA leaves to APAC again', '2026-08-01', %s)", (A,))
    r2 = s.one("select ul.cs_stage_op(%s, 'CostCentre', 'leaf and region = \"EMEA\"', %s, %s)", (cs2, json.dumps({'set': {'attr': 'region', 'value': 'APAC'}}), A))
    s.commit()
    pv = s.one("select (select jsonb_agg(to_jsonb(o)) from ul.change_op o where o.tenant_id = ul.t() and o.change_set_id = %s)", (cs2,))
    s.q("select ul.cs_submit(%s)", (cs2,)); s.q("select ul.cs_approve(%s, %s, ul.cs_fingerprint(%s))", (cs2, B, cs2)); s.commit()
    s.q("select ul.cs_apply(%s, %s)", (cs2, A)); s.commit()
    O['staged_again_it_applies_from_its_date'] = dict(matched=r2['matched'], july=sel('leaf and region = "APAC"', '2026-07-31'), august=sel('leaf and region = "APAC" and origin(region) = "typed"', '2026-08-31'),
        ok=r2['matched'] == len(emea) + 1 and sel('leaf and region = "APAC" and origin(region) = "typed"', '2026-08-31') == sorted(emea + [extra]) and bool(pv))
    cs3 = s.one("select ul.cs_open(1, 'catalogue', 'Back to inherited', '2026-09-01', %s)", (A,))
    s.q("select ul.cs_stage_op(%s, 'CostCentre', %s, %s, %s)", (cs3, f'leaf and ancestor = {g2} and origin(region) = "typed"', json.dumps({'clear': 'region'}), A))
    s.q("select ul.cs_submit(%s)", (cs3,)); s.q("select ul.cs_approve(%s, %s, ul.cs_fingerprint(%s))", (cs3, B, cs3)); s.commit()
    s.q("select ul.cs_apply(%s, %s)", (cs3, A)); s.commit()
    g2_leaves = sel(f'leaf and ancestor = {g2}', '2026-09-30')
    O['cleared_values_inherit_again'] = dict(leaves=g2_leaves, sept=[val(m, '2026-09-30') for m in g2_leaves[:3]],
        ok=bool(g2_leaves) and all(val(m, '2026-09-30') == ['EMEA', 'inherited', g2] for m in g2_leaves) and all(val(m, '2026-08-31')[0] == 'APAC' for m in g2_leaves))
    # 216: move under, one operation over a selector; the moved members inherit from their new parent
    g3_leaves = under(g3, '2026-09-30')
    cs4 = s.one("select ul.cs_open(1, 'reorg', 'Third group joins the first', '2026-10-01', %s)", (A,))
    r4 = s.one("select ul.cs_stage_op(%s, 'CostCentre', %s, %s, %s)", (cs4, f'children({g3})', json.dumps({'move_under': {'parent': g1, 'tree': 'cc_rollup'}}), A))
    s.q("select ul.cs_submit(%s)", (cs4,)); s.q("select ul.cs_approve(%s, %s, ul.cs_fingerprint(%s))", (cs4, B, cs4)); s.commit()
    s.q("select ul.cs_apply(%s, %s)", (cs4, A)); s.commit()
    O['move_under_reparents_what_the_selector_picks'] = dict(result=r4, october=under(g1, '2026-10-31'), september=under(g3, '2026-09-30'),
        ok=r4['matched'] == len(g3_leaves) and set(g3_leaves) <= set(under(g1, '2026-10-31')) and under(g3, '2026-10-31') == [] and under(g3, '2026-09-30') == g3_leaves)
    O['moved_members_inherit_from_their_new_parent'] = dict(got=[val(m, '2026-10-31') for m in g3_leaves if m != extra][:3],
        ok=all(val(m, '2026-10-31') == ['APAC', 'inherited', g1] for m in g3_leaves if m != extra))
    O['an_action_it_does_not_know_refused'] = refused(s, "select ul.cs_stage_op(ul.cs_open(1, 'catalogue', 'x', '2026-11-01', %s), 'CostCentre', 'leaf', %s, %s)",
                                                      (A, json.dumps({'paint': 'x'}), A), 'an operation sets an attribute')
    # ---------------------------------------------------------------- 215, 216: copy, a lookup table, retire, a level in and out
    go = lambda c_: (s.q("select ul.cs_submit(%s)", (c_,)), s.q("select ul.cs_approve(%s, %s, ul.cs_fingerprint(%s))", (c_, B, c_)), s.commit(),
                     s.q("select ul.cs_apply(%s, %s)", (c_, A)), s.commit())
    note = lambda code, d='2026-11-30': s.one("""select value #>> '{}' from ul.member_attr where tenant_id = ul.t() and member_id = %s and attr_id = %s
        and tx_to is null and valid @> %s::date""", (mid('CostCentre', code), aid('region_note'), d))
    k1 = s.one("select ul.cs_open(1, 'catalogue', 'Copy region to the note', '2026-11-01', %s)", (A,))
    r_copy = s.one("select ul.cs_stage_op(%s, 'CostCentre', %s, %s, %s)", (k1, f'children({g2})', json.dumps({'copy': {'from': 'region', 'to': 'region_note'}}), A))
    go(k1)
    kids2 = sel(f'children({g2})', '2026-11-01')
    O['copy_from_another_attribute'] = dict(result=r_copy, got=[note(c_) for c_ in kids2], ok=bool(kids2) and all(note(c_) == val(c_, '2026-11-30')[0] for c_ in kids2))
    k2 = s.one("select ul.cs_open(1, 'catalogue', 'Notes from a table', '2026-11-01', %s)", (A,))
    table_ = {c_: f'note {i}' for i, c_ in enumerate(kids2)}
    O['a_table_missing_a_member_refused'] = refused(s, "select ul.cs_stage_op(%s, 'CostCentre', %s, %s, %s)",
                                                    (k2, f'children({g2})', json.dumps({'lookup': {'attr': 'region_note', 'table': dict(list(table_.items())[1:])}}), A), 'gives no value')
    s.q("select ul.cs_stage_op(%s, 'CostCentre', %s, %s, %s)", (k2, f'children({g2})', json.dumps({'lookup': {'attr': 'region_note', 'table': table_}}), A))
    go(k2)
    O['set_from_a_lookup_table'] = all(note(c_) == v_ for c_, v_ in table_.items())
    before = sorted(map(tuple, s.q("select member, parent from ul.structure_export(1, 'cc_rollup', '2026-11-30')")))
    k3 = s.one("select ul.cs_open(1, 'reorg', 'A level under the second group', '2026-12-01', %s)", (A,))
    r_ins = s.one("select ul.cs_stage_op(%s, 'CostCentre', %s, %s, %s)", (k3, f'children({g2})', json.dumps({'insert_level': {'tree': 'cc_rollup', 'code': 'CCG_Level', 'parent': g2}}), A))
    go(k3)
    O['insert_a_level'] = dict(result=r_ins, top=sel(f'children({g2})', '2026-12-05'), below=sel('children(CCG_Level)', '2026-12-05'),
                               ok=sel(f'children({g2})', '2026-12-05') == ['CCG_Level'] and sel('children(CCG_Level)', '2026-12-05') == kids2)
    k4 = s.one("select ul.cs_open(1, 'reorg', 'Take the level out again', '2026-12-15', %s)", (A,))
    s.q("select ul.cs_stage_op(%s, 'CostCentre', 'member(CCG_Level)', %s, %s)", (k4, json.dumps({'remove_level': {'tree': 'cc_rollup'}}), A))
    go(k4)
    after = sorted(map(tuple, s.q("select member, parent from ul.structure_export(1, 'cc_rollup', '2026-12-20')")))
    O['removing_the_level_leaves_the_tree_as_it_was'] = dict(diff=sorted(set(before) ^ set(after)), ok=after == before
        and s.one("select ul.state_at(member_id, '2026-12-20') from ul.member where tenant_id = ul.t() and code = 'CCG_Level'") == 'retired')
    k5 = s.one("select ul.cs_open(1, 'catalogue', 'Retire one cost centre', '2026-12-20', %s)", (A,))
    s.q("select ul.cs_stage_op(%s, 'CostCentre', %s, '{\"retire\": true}', %s)", (k5, f'member({kids2[-1]})', A))
    go(k5)
    O['retire_what_the_selector_picks'] = s.one("select ul.state_at(member_id, '2026-12-25') from ul.member where tenant_id = ul.t() and code = %s", (kids2[-1],)) == 'retired' \
        and s.one("select ul.state_at(member_id, '2026-12-19') from ul.member where tenant_id = ul.t() and code = %s", (kids2[-1],)) != 'retired'
    # ---------------------------------------------------------------- 216: reparent by a table, add like, rename by pattern
    picked = sel(f'children({g2})', '2027-01-01')
    k6 = s.one("select ul.cs_open(1, 'reorg', 'Reparent by a table', '2027-01-01', %s)", (A,))
    O['a_reparent_table_missing_a_member_refused'] = refused(s, "select ul.cs_stage_op(%s, 'CostCentre', %s, %s, %s)",
        (k6, f'children({g2})', json.dumps({'reparent': {'tree': 'cc_rollup', 'table': {m_: g1 for m_ in picked[1:]}}}), A), 'gives no parent')
    r6 = s.one("select ul.cs_stage_op(%s, 'CostCentre', %s, %s, %s)", (k6, f'children({g2})', json.dumps({'reparent': {'tree': 'cc_rollup', 'table': {m_: g1 for m_ in picked}}}), A))
    go(k6)
    O['reparent_by_a_table'] = dict(result=r6, picked=picked, under_g1=sel(f'children({g1})', '2027-01-15'),
                                    ok=bool(picked) and set(picked) <= set(sel(f'children({g1})', '2027-01-15')) and not sel(f'children({g2})', '2027-01-15'))
    tmpl = picked[0]
    k7 = s.one("select ul.cs_open(1, 'catalogue', 'A cost centre like another', '2027-02-01', %s)", (A,))
    O['add_like_copies_one_member_only'] = refused(s, "select ul.cs_stage_op(%s, 'CostCentre', %s, %s, %s)",
        (k7, f'children({g1})', json.dumps({'add_like': {'code': 'CC_Like_01'}}), A), 'copies one member')
    s.q("select ul.cs_stage_op(%s, 'CostCentre', %s, %s, %s)", (k7, f'member({tmpl})', json.dumps({'add_like': {'code': 'CC_Like_01'}}), A))
    go(k7)
    par = lambda code, d: s.one("""select ul.member_code(l.to_member_id) from ul.links_at(%s::date) l where l.link_type_id = ul.lt(1, 'cc_rollup')
        and l.from_member_id = %s""", (d, mid('CostCentre', code)))
    O['add_like_copies_place_and_properties'] = dict(parent=par('CC_Like_01', '2027-02-15'), note=note('CC_Like_01', '2027-02-15'),
        ok=par('CC_Like_01', '2027-02-15') == par(tmpl, '2027-02-15') and note('CC_Like_01', '2027-02-15') == note(tmpl, '2027-02-15') is not None
           and s.one("select count(*) from ul.member_attr where tenant_id = ul.t() and member_id = %s and attr_id = %s", (mid('CostCentre', 'CC_Like_01'), aid('legacy_code'))) == 0)
    k8 = s.one("select ul.cs_open(1, 'catalogue', 'Name one', '2027-03-01', %s)", (A,))
    s.q("select ul.cs_stage_op(%s, 'CostCentre', %s, %s, %s)", (k8, f'member({tmpl})', json.dumps({'set': {'attr': 'cc_name', 'value': 'Ops UK 01'}}), A)); go(k8)
    k9 = s.one("select ul.cs_open(1, 'catalogue', 'Rename by a pattern', '2027-04-01', %s)", (A,))
    O['rename_takes_a_label_set'] = refused(s, "select ul.cs_stage_op(%s, 'CostCentre', %s, %s, %s)",
        (k9, f'children({g1})', json.dumps({'rename': {'attr': 'region_note', 'pattern': 'x', 'replace': 'y'}}), A), 'not one')
    r9 = s.one("select ul.cs_stage_op(%s, 'CostCentre', %s, %s, %s)", (k9, f'children({g1})', json.dumps({'rename': {'attr': 'cc_name', 'pattern': '^Ops UK', 'replace': 'Ops Britain'}}), A))
    go(k9)
    lab = lambda d: s.one("select ul.member_label(%s, 'cc_name', %s)", (mid('CostCentre', tmpl), d))
    O['rename_by_a_pattern'] = dict(result=r9, before=lab('2027-03-15'), after=lab('2027-04-15'),
                                    ok=r9['items'] == 1 and lab('2027-03-15') == 'Ops UK 01' and lab('2027-04-15') == 'Ops Britain 01')
    # ---------------------------------------------------------------- 215: a pasted list, set by a formula with case
    k13 = s.one("select ul.cs_open(1, 'catalogue', 'A pasted list', '2027-07-01', %s)", (A,))
    O['a_pasted_list_with_an_unknown_entry_refused'] = refused(s, "select ul.cs_stage_op(%s, 'CostCentre', %s, %s, %s)",
        (k13, f'list:{picked[1]}\nCC_Nope', json.dumps({'set': {'attr': 'region_note', 'value': 'pasted'}}), A), 'CC_Nope')
    r13 = s.one("select ul.cs_stage_op(%s, 'CostCentre', %s, %s, %s)",
                (k13, f'list:{picked[1]}, {picked[2]}\n\tOps Britain 01;', json.dumps({'set': {'attr': 'region_note', 'value': 'pasted'}}), A))
    go(k13)
    O['a_pasted_list_of_codes_and_labels'] = dict(result=r13, ok=r13['matched'] == 3 and all(note(c_, '2027-07-15') == 'pasted' for c_ in (picked[1], picked[2], tmpl))
        and all(f'"{x}"' in s.one("select selector from ul.change_op where tenant_id = ul.t() and change_set_id = %s", (k13,)) for x in (picked[1], picked[2], tmpl)))
    k14 = s.one("select ul.cs_open(1, 'catalogue', 'Notes by a formula', '2027-08-01', %s)", (A,))
    r14 = s.one("select ul.cs_stage_op(%s, 'CostCentre', %s, %s, %s)", (k14, f'children({g1})', json.dumps({'formula': {'attr': 'region_note',
        'case': [{'when': 'code like "CC_OpsEU*"', 'then': 'EU'}, {'when': 'leaf', 'then': 'leaf'}], 'else': 'other'}}), A))
    go(k14)
    under = sel(f'children({g1})', '2027-08-01'); eu = set(sel('code like "CC_OpsEU*"', '2027-08-01')); lf = set(sel('leaf', '2027-08-01'))
    want = {c_: 'EU' if c_ in eu else 'leaf' if c_ in lf else 'other' for c_ in under}
    O['set_by_a_formula_with_case'] = dict(result=r14, got={c_: note(c_, '2027-08-15') for c_ in under}, want=want,
                                           ok=len(set(want.values())) >= 2 and all(note(c_, '2027-08-15') == v_ for c_, v_ in want.items()))
    # ---------------------------------------------------------------- 214: a typed value that disagrees with its tree
    odd = others_g1[1]
    pv_ = s.one("""select pv.value #>> '{}' from ul.links_at('2026-06-30') l join ul.member_attr pv on pv.tenant_id = ul.t() and pv.member_id = l.to_member_id
        and pv.attr_id = %s and pv.tx_to is null and pv.valid @> date '2026-06-30' where l.link_type_id = ul.lt(1, 'cc_rollup') and l.from_member_id = %s""",
                (aid('region'), mid('CostCentre', odd)))
    oddv = [x for x in ('AMER', 'EMEA', 'APAC') if x != pv_][0]
    t2 = s.begin(A)
    s.q("select ul.dated_set('ul.member_attr', %s, %s, '2026-06-15', %s)",
        (json.dumps({'member_id': mid('CostCentre', odd), 'attr_id': aid('region')}), json.dumps({'value': oddv}), t2)); s.commit()
    hl = [r_ for r_ in s.q("select * from ul.health_typed_values(1, '2026-06-30')") if r_[3] == f'CostCentre {odd}']
    H['a_typed_value_that_disagrees_with_its_tree_is_a_health_finding'] = dict(got=[list(r_) for r_ in hl], parent_value=pv_,
        ok=len(hl) == 1 and hl[0][1] == 'typed_value_disagrees_with_tree' and oddv in hl[0][4] and str(pv_) in hl[0][4]
           and all(r_[3] != f'CostCentre {odd}' for r_ in s.q("select * from ul.health_typed_values(1, '2026-06-14')")))
    # ---------------------------------------------------------------- 218: source systems, the crosswalk and owned properties
    M = R['sources'] = {}
    La.apply({'external_systems': [{'code': 'ERP', 'kind': 'erp'}, {'code': 'HR', 'kind': 'api'}]}, 'source systems'); s.commit()
    La.apply({'attrs': [{'dim': 'CostCentre', 'code': 'staff_name', 'type': 'text', 'role': 'label', 'owner_system': 'HR'},
                        {'dim': 'CostCentre', 'code': 'erp_key', 'type': 'text', 'role': 'label', 'source_system': 'ERP'}]}, 'owned properties'); s.commit()
    k15 = s.one("select ul.cs_open(1, 'catalogue', 'Names from the sources', '2027-09-01', %s)", (A,))
    t3 = s.begin(A)
    n_items = lambda: s.one("select count(*) from ul.change_item where tenant_id = ul.t() and change_set_id = %s", (k15,))
    sv = lambda sys_, attr_, v_: s.one("select ul.source_value(%s, 'CostCentre', %s, %s, %s, '2027-09-01', %s, %s, %s)", (sys_, tmpl, attr_, json.dumps(v_), k15, t3, A))
    a1 = sv('HR', 'staff_name', 'Platform Operations'); i1 = n_items()
    a2 = sv('ERP', 'staff_name', 'PLAT-OPS'); i2 = n_items(); s.commit()
    M['the_owner_s_value_is_an_item'] = dict(got=a1, items=i1, ok=a1 == 'item' and i1 == 1)
    M['another_source_s_value_is_its_label_and_a_finding_not_an_item'] = dict(got=a2, items=i2,
        erp_key=s.one("select ul.member_label(%s, 'erp_key', '2027-09-15')", (mid('CostCentre', tmpl),)),
        findings=s.one("select count(*) from ul.source_finding where tenant_id = ul.t() and member_id = %s and kept_as = 'source_label'", (mid('CostCentre', tmpl),)),
        ok=a2 == 'source_label' and i2 == 1 and s.one("select ul.member_label(%s, 'erp_key', '2027-09-15')", (mid('CostCentre', tmpl),)) == 'PLAT-OPS'
           and s.one("select count(*) from ul.source_finding where tenant_id = ul.t() and member_id = %s and kept_as = 'source_label'", (mid('CostCentre', tmpl),)) == 1)
    erp = s.one("select system_id from ul.external_system where tenant_id = ul.t() and code = 'ERP'")
    M['a_load_finds_the_member_by_the_source_key'] = dict(got=s.one("select ul.member_code(ul.map_inbound_member(%s, 'cost_centre', 'CostCentre', 'plat-ops', '2027-09-15'))", (erp,)),
        ok=s.one("select ul.member_code(ul.map_inbound_member(%s, 'cost_centre', 'CostCentre', 'plat-ops', '2027-09-15'))", (erp,)) == tmpl
           and s.one("select ul.map_inbound_member(%s, 'cost_centre', 'CostCentre', 'plat-ops', '2027-08-15')", (erp,)) is None)
    M['a_source_label_set_takes_a_label_only'] = refused(s, "update ul.attr_definition set source_system_id = %s where tenant_id = ul.t() and code = 'region_note'", (erp,), 'source_label')
    s.q("update ul.change_set set status = 'withdrawn' where tenant_id = ul.t() and change_set_id = %s", (k15,)); s.commit()
    # 219: match before add: a normalised name, the code's pattern and the source key find the existing member
    t4 = s.begin(A)
    s.q("select ul.dated_set('ul.member_attr', %s, %s, '2027-01-01', %s)",
        (json.dumps({'member_id': mid('CostCentre', picked[2]), 'attr_id': aid('cc_name')}), json.dumps({'value': 'Freight and haulage'}), t4)); s.commit()
    mc = lambda **k: [list(r_) for r_ in s.q("select * from ul.match_candidates(1, 'CostCentre', %s, %s, %s, %s, '2027-09-15')",
                                               (k.get('code'), k.get('name'), k.get('system'), k.get('key')))]
    M['a_new_name_finds_the_same_name_normalised'] = dict(got=mc(name='Freight & Haulage'), ok=[r_[0] for r_ in mc(name='Freight & Haulage')] == [picked[2]]
                                                         and mc(name='Freight & Haulage')[0][2] == 90)
    M['a_code_finds_its_pattern'] = dict(got=mc(code=picked[2].upper().replace('_', '-').replace('-0', '-')),
        ok=[r_[0] for r_ in mc(code=picked[2].upper().replace('_', '-').replace('-0', '-'))] == [picked[2]])
    M['a_source_key_ranks_first'] = dict(got=mc(name='Freight & Haulage', system='ERP', key='plat-ops'),
        ok=[r_[0] for r_ in mc(name='Freight & Haulage', system='ERP', key='plat-ops')] == [tmpl, picked[2]])
    M['nothing_like_it_finds_nothing'] = mc(name='Snow removal', code='CC_Snow_01') == []
    # ---------------------------------------------------------------- 227: certification by owners
    CF = R['certification'] = {}
    today = s.one("select current_date")
    La.apply({'principals': [{'name': 'Bot', 'kind': 'agent'}], 'links': [{'type': 'cc_owner', 'from': g1, 'to': 'Admin'}]}, 'an owner and an agent'); s.commit()
    bot = s.one("select principal_id from ul.principal where tenant_id = ul.t() and display_name = 'Bot'")
    d1 = s.q("select * from ul.cert_diff(1, 'cc_rollup', %s)", (g1,))
    CF['the_first_diff_lists_structure_properties_and_access_with_approvers'] = dict(n=len(d1), areas=sorted({r_[0] for r_ in d1}),
        approvers=sorted({r_[5] for r_ in d1}), ok={r_[0] for r_ in d1} == {'structure', 'property', 'access'} and 'Approver' in {r_[5] for r_ in d1}
                                                     and 'loaded' in {r_[5] for r_ in d1})
    CF['an_agent_cannot_certify'] = refused(s, "select ul.certify(1, 'cc_rollup', %s, %s, 'attested')", (g1, bot), 'AI agent')
    CF['someone_who_does_not_own_it_cannot'] = refused(s, "select ul.certify(1, 'cc_rollup', %s, %s, 'attested')", (g1, B), 'certified by its owner')
    CF['a_question_needs_a_note'] = refused(s, "select ul.certify(1, 'cc_rollup', %s, %s, 'question')", (g1, A), 'owner_certification_note')
    c1 = s.one("select ul.certify(1, 'cc_rollup', %s, %s, 'attested')", (g1, A)); s.commit()
    got1 = s.q("select changes, answer, length(diff_hash) from ul.owner_certification where tenant_id = ul.t() and cert_id = %s", (c1,))[0]
    CF['the_owner_attests_with_the_diff_s_hash'] = dict(got=list(got1), ok=got1[0] == len(d1) and got1[1] == 'attested' and got1[2] == 32)
    kid = sel(f'children({g1})', str(today))[0]   # the subtree is read on today's tree
    k16 = s.one("select ul.cs_open(1, 'catalogue', 'A note after the certification', '2027-10-01', %s)", (A,))
    s.q("select ul.cs_stage_op(%s, 'CostCentre', %s, %s, %s)", (k16, f'member({kid})', json.dumps({'set': {'attr': 'region_note', 'value': 'after'}}), A)); go(k16)
    d2 = s.q("select area, member, approved_by, request from ul.cert_diff(1, 'cc_rollup', %s)", (g1,))
    CF['the_next_diff_starts_where_the_last_ended'] = dict(got=[list(r_) for r_ in d2],
        ok=[list(r_) for r_ in d2] == [['property', kid, 'Approver', 'A note after the certification']])
    c2 = s.one("select ul.certify(1, 'cc_rollup', %s, %s, 'question', 'why does this note change?')", (g1, A)); s.commit()
    CF['a_question_is_recorded_too'] = s.q("select answer, note, changes from ul.owner_certification where tenant_id = ul.t() and cert_id = %s", (c2,))[0] == ('question', 'why does this note change?', 1)
    # ---------------------------------------------------------------- 228: consumers and their outbound changes
    CN = R['consumers'] = {}
    La.apply({'definitions': [dict(kind='consumer', code='erp_cc_extract', system='ERP', dimension='CostCentre', tree='cc_rollup')]}, 'a consumer'); s.commit()
    kids_g1 = sel(f'children({g1})', str(today))
    k17 = s.one("select ul.cs_open(1, 'reorg', 'A reorg the ERP reads', '2027-11-01', %s)", (A,))
    for c_ in kids_g1[:2]:
        s.q("select ul.cs_move(%s, 'cc_rollup', %s, %s)", (k17, mid('CostCentre', c_), mid('CostCentre', g2)))
    s.q("select ul.ci_stage(%s, 'member', 'add', '{\"dim\": \"CostCentre\", \"code\": \"CC_ERP_NEW\"}', '{\"state\": \"active\"}', 'new', %s)", (k17, A))
    s.q("select ul.ci_stage(%s, 'link', 'add', %s, '{}', 'new', %s)", (k17, json.dumps({'type': 'cc_rollup', 'from': 'CC_ERP_NEW', 'to': g2}), A)); s.commit()
    CN['the_preview_names_the_extract'] = dict(got=s.q("select * from ul.cs_consumers(%s)", (k17,)), ok=s.q("select * from ul.cs_consumers(%s)", (k17,)) == [('erp_cc_extract', 'ERP')])
    go(k17)
    run1 = s.one("select ul.consumer_run(1, 'erp_cc_extract', %s)", (A,)); s.commit()
    acts = sorted((x_['action'], x_['member']) for x_ in run1['sent'])
    CN['the_next_run_sends_two_moves_and_an_add'] = dict(got=acts, ok=acts == sorted([('move', kids_g1[0]), ('move', kids_g1[1]), ('add', 'CC_ERP_NEW')])
                                                         and all(x_['parent'] == g2 for x_ in run1['sent']))
    run2 = s.one("select ul.consumer_run(1, 'erp_cc_extract', %s)", (A,)); s.commit()
    CN['the_watermark_advances_and_a_second_run_sends_nothing'] = dict(first=[run1['from_tx'], run1['to_tx']], second=[run2['from_tx'], run2['rows']],
        ok=run1['to_tx'] > run1['from_tx'] and run2['from_tx'] == run1['to_tx'] and run2['rows'] == 0
           and s.one("select count(*) from ul.consumer_run where tenant_id = ul.t() and consumer = 'erp_cc_extract'") == 2)
    flat = dict(s.q("select member, levels from ul.flat_extract(1, 'cc_rollup', '2027-11-15')"))
    CN['a_flattened_extract_has_a_column_per_level'] = dict(got=flat.get('CC_ERP_NEW'), ok=(flat.get('CC_ERP_NEW') or [])[-2:] == [g2, 'CC_ERP_NEW'])
    # ---------------------------------------------------------------- 226: validation by stage
    V = R['validation'] = {}
    s.q("update ul.attr_definition set required = true where tenant_id = ul.t() and code = 'legacy_code'"); s.commit()
    cs6 = s.one("select ul.cs_open(1, 'catalogue', 'New team', '2026-11-01', %s)", (A,))
    cs7 = s.one("select ul.cs_open(1, 'catalogue', 'Same team elsewhere', '2026-11-01', %s)", (A,))
    for c_ in (cs6, cs7):
        s.q("select ul.ci_stage(%s, 'member', 'add', '{\"dim\": \"CostCentre\", \"code\": \"CC_TEAM\"}', '{\"state\": \"active\"}')", (c_,))
    s.q("select ul.ci_stage(%s, 'attribute', 'set', %s, %s)", (cs6, json.dumps({'dim': 'CostCentre', 'code': ccs[2], 'attr': 'legacy_code'}), json.dumps({'value': 'L-100'})))
    s.commit()
    fnd = lambda c_, st: sorted((r[1], r[2], r[4]) for r in s.q("select * from ul.cs_findings_at(%s, %s)", (c_, st)))
    V['findings_with_their_severity_at_submit'] = dict(got=fnd(cs6, 'submit'), ok=fnd(cs6, 'submit') == sorted([
        ('duplicate_code', 'CC_TEAM', 'warn'), ('required_missing', 'CC_TEAM', 'warn'), ('value_check', ccs[2], 'error')]))
    V['an_error_at_submit_stops_it'] = refused(s, "select ul.cs_submit(%s)", (cs6,), 'held by another member')
    V['an_error_cannot_be_acknowledged'] = refused(s, "select ul.cs_acknowledge(%s, 2, 'value_check', %s)", (cs6, A), 'fixed, not acknowledged')
    s.q("delete from ul.change_item where tenant_id = ul.t() and change_set_id = %s and item_no = 2", (cs6,)); s.commit()   # the author takes the bad value out
    s.q("select ul.cs_acknowledge(%s, 1, 'duplicate_code', %s, 'the other request is withdrawn tomorrow')", (cs6, A)); s.commit()
    V['an_acknowledged_warning_is_recorded'] = s.one("""select jsonb_build_object('by', (select display_name from ul.principal where tenant_id = ul.t() and principal_id = k.ack_by),
        'note', k.note, 'tx', k.ack_tx is not null) from ul.cs_ack k where k.tenant_id = ul.t() and k.change_set_id = %s""", (cs6,)) == {'by': 'Admin', 'note': 'the other request is withdrawn tomorrow', 'tx': True}
    mi = [(r[1], r[4], r[7]) for r in s.q("select * from ul.my_issues(%s)", (A,)) if r[1] in ('New team', 'Same team elsewhere')]
    V['my_issues_lists_what_is_open'] = dict(got=mi, ok=sorted(mi) == sorted([('New team', 'required_missing', 'warn'), ('Same team elsewhere', 'duplicate_code', 'warn'),
                                                                              ('Same team elsewhere', 'required_missing', 'warn')]))
    s.q("select ul.cs_submit(%s)", (cs6,)); s.commit()
    V['warnings_do_not_stop_a_submit'] = s.one("select status from ul.change_set where tenant_id = ul.t() and change_set_id = %s", (cs6,)) == 'submitted'
    s.q("insert into ul.check_severity values (ul.t(), 1, 'duplicate_code', 'warn', 'error')"); s.commit()
    V['an_application_makes_a_duplicate_an_error_at_approve'] = refused(s, "select ul.cs_approve(%s, %s, ul.cs_fingerprint(%s))", (cs6, B, cs6), 'is also added in')
    V['a_missing_required_attribute_stops_an_approval'] = refused(s, "select ul.cs_approve(%s, %s, ul.cs_fingerprint(%s))", (cs6, B, cs6), 'has no legacy_code')
    s.q("update ul.check_severity set at_approve = 'warn' where tenant_id = ul.t() and check_code = 'duplicate_code'")
    s.q("insert into ul.check_severity values (ul.t(), 1, 'required_missing', 'warn', 'warn')"); s.commit()
    s.q("select ul.cs_approve(%s, %s, ul.cs_fingerprint(%s))", (cs6, B, cs6)); s.commit()
    V['an_application_sets_its_own_severity'] = s.one("select status from ul.change_set where tenant_id = ul.t() and change_set_id = %s", (cs6,)) == 'approved'

    # ---------------------------------------------------------------- 229: structure freeze windows
    F = R['freeze'] = {}
    today = s.one("select current_date")
    La.apply({'roles': [{'code': 'structure_emergency', 'name': 'Structure emergency'}],
              'definitions': [dict(kind='freeze_window', code='cc_freeze', dimension='CostCentre', exempt_role='structure_emergency',
                                   **{'from': str(today - timedelta(days=1)), 'to': str(today + timedelta(days=1))})]}, 'a freeze'); s.commit()
    def staged(title, d, action, selector):
        k_ = s.one("select ul.cs_open(1, 'catalogue', %s, %s, %s)", (title, d, A))
        s.q("select ul.cs_stage_op(%s, 'CostCentre', %s, %s, %s)", (k_, selector, json.dumps(action), A))
        s.q("select ul.cs_submit(%s)", (k_,)); s.q("select ul.cs_approve(%s, %s, ul.cs_fingerprint(%s))", (k_, B, k_)); s.commit()
        return k_
    k10 = staged('Note during the freeze', '2027-05-01', {'set': {'attr': 'region_note', 'value': 'frozen?'}}, f'member({tmpl})')
    F['a_set_can_be_drafted_submitted_and_approved_in_a_freeze'] = s.one("select status from ul.change_set where tenant_id = ul.t() and change_set_id = %s", (k10,)) == 'approved'
    F['the_apply_is_refused_while_the_window_is_open'] = refused(s, "select ul.cs_apply(%s, %s)", (k10, A), 'freeze window cc_freeze')
    F['the_preview_names_the_window'] = [list(map(str, x)) for x in s.q("select * from ul.cs_frozen_by(%s, %s)", (k10, A))] == [['cc_freeze', tmpl, str(today + timedelta(days=1))]]
    La.apply({'roles': [{'code': 'structure_emergency', 'principals': ['Admin'], 'from': '2020-01-01'}]}, 'an emergency role'); s.commit()
    try:
        s.q("select ul.cs_apply(%s, %s)", (k10, A)); s.commit()
        F['the_exempt_role_applies_it'] = note(tmpl, '2027-05-15') == 'frozen?'
    except Exception as x:
        s.rollback(); F['the_exempt_role_applies_it'] = dict(ok=False, got=str(x)[:200])
    # a recurring window around every period end, on one tree, with no exemption: read on days of its own (the apply
    # takes today's date, so the test reads the check on fixed days and stays true whatever day it runs)
    La.apply({'definitions': [dict(kind='freeze_window', code='cc_period_end', tree='cc_rollup', recurring='period_end', days_before=3, days_after=5)]},
             'a period-end freeze'); s.commit()
    k11 = staged('A move at period end', '2027-06-01', {'move_under': {'parent': g2, 'tree': 'cc_rollup'}}, f'member({tmpl})')
    held = lambda k_, d: [list(map(str, x)) for x in s.q("select * from ul.cs_frozen_by(%s, %s, %s)", (k_, A, d))]
    F['a_recurring_window_holds_a_tree_change_at_period_end'] = dict(got=held(k11, '2026-06-28'), ok=bool(held(k11, '2026-06-28'))
        and all(h[0] == 'cc_period_end' and h[2] == '2026-07-05' for h in held(k11, '2026-06-28')))
    F['and_not_in_the_middle_of_a_period'] = held(k11, '2026-06-15') == []
    k12 = staged('A note outside the tree', '2027-06-01', {'set': {'attr': 'region_note', 'value': 'not a move'}}, f'member({tmpl})')
    F['a_set_that_does_not_touch_the_tree_is_not_held'] = held(k12, '2026-06-28') == []
    # ---------------------------------------------------------------- 216: copy a subtree to another tree (last: a second tree makes
    # every read of the dimension name its tree)
    La.apply({'link_types': [{'code': 'cc_alt', 'semantic': 'hierarchy', 'from': 'CostCentre', 'to': 'CostCentre'}]}, 'a second tree'); s.commit()
    k18 = s.one("select ul.cs_open(1, 'structure', 'Copy a group to the second tree', '2026-06-01', %s)", (A,))
    r18 = s.one("select ul.cs_stage_op(%s, 'CostCentre', %s, %s, %s)", (k18, f'member({g2})', json.dumps({'tree': 'cc_rollup', 'copy_subtree': {'from_tree': 'cc_rollup', 'to_tree': 'cc_alt'}}), A))
    go(k18)
    src = sorted(map(tuple, s.q("select member, parent from ul.structure_export(1, 'cc_rollup', '2026-06-15') where %s = any(path) and member <> %s", (g2, g2))))
    dst = sorted(map(tuple, s.q("select member, parent from ul.structure_export(1, 'cc_alt', '2026-06-15') where member <> %s", (g2,))))
    O['copy_a_subtree_to_another_tree'] = dict(result=r18, source=src, copy=dst, ok=bool(src) and src == dst
        and s.one("select parent from ul.structure_export(1, 'cc_alt', '2026-06-15') where member = %s", (g2,)) is None)
    return finish(R, f'{RESULTS}/t27_master_data.json')


if __name__ == '__main__':
    sys.exit(main())
