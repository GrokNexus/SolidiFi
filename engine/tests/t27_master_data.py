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
    return finish(R, f'{RESULTS}/t27_master_data.json')


if __name__ == '__main__':
    sys.exit(main())
