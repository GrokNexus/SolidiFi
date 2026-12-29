-- Decision 179: tree coverage (dimensions step DH0). A tree is complete when its link type requires a parent
-- (min_per_from 1) or a model names it, and partial otherwise (ul.tree_coverage).
-- ul.grid_tree reads a complete tree's unassigned members under a generated "Unassigned (tree)" node below its first
-- root, which counts them, and a partial tree's outside members as one "Outside (tree)" line; ul.run_checks reports a
-- complete tree's unassigned members as coverage findings. Functions from a fresh build's definitions
-- (db/tools/migration_draft.py), checked by scripts/check_migrations.sh. No table changes.
set search_path = ul, public;
set check_function_bodies = off;   -- functions refer to each other; pg_dump loads them the same way
CREATE OR REPLACE FUNCTION ul.grid_tree(p_app integer, p_dim text, p_spec jsonb, p_expanded jsonb, p_date date, p_tx bigint)
 RETURNS TABLE(code text, ord integer, depth integer, is_leaf boolean, has_children boolean, expanded boolean, parent text, leaves text[])
 LANGUAGE plpgsql
AS $function$
declare v_dim int; v_lt int; s text; fn text; arg text; v_top text[]; v_exp text; v_lv int := 0; m text[];
begin
  select d.dim_id into v_dim from ul.dim d where d.tenant_id = ul.t() and d.application_id = p_app and d.code = p_dim;
  if v_dim is null then raise exception 'no dimension %', p_dim; end if;
  -- decision 177: the named tree. Members read one by one that are leaves in every tree need none, so a dimension with
  -- two trees and none named is refused only when the read goes through a tree (a set below a member, or a parent)
  begin
    v_lt := ul.named_tree(p_app, v_dim, p_spec->>'model', p_spec->>'hierarchy');
  exception when sqlstate 'UL422' then
    if p_spec->>'hierarchy' is not null then raise; end if;
    if not (jsonb_typeof(p_spec->'set') = 'array' or coalesce(p_spec->>'set', '') ~ '^\s*(member\s*\(\s*[^)]+?\s*\)|[^()\s]+)\s*$')
       or exists (select 1 from ul.member mm join ul.link l on l.tenant_id = mm.tenant_id and l.to_member_id = mm.member_id
                  join ul.link_type lt on lt.tenant_id = l.tenant_id and lt.link_type_id = l.link_type_id and lt.semantic = 'hierarchy'
                  where mm.tenant_id = ul.t() and mm.dim_id = v_dim and l.tx_to is null and l.change_set_id is null
                    and mm.code in (select jsonb_array_elements_text(case when jsonb_typeof(p_spec->'set') = 'array' then p_spec->'set'
                                    else jsonb_build_array(regexp_replace(p_spec->>'set', '^\s*(member\s*\(\s*)?([^()\s]+?)\s*\)?\s*$', '\2')) end))) then
      raise; end if;
    v_lt := null;
  end;
  create temp table if not exists _gt_edge (child int, parent int, sort int) on commit drop;
  truncate _gt_edge;
  if v_lt is not null then
    insert into _gt_edge select l.from_member_id, l.to_member_id, coalesce(k.sort, 0) from ul.links_at(p_date, p_tx) l
      left join ul.link k on k.tenant_id = ul.t() and k.link_id = l.link_id where l.link_type_id = v_lt;
  end if;
  if jsonb_typeof(p_spec->'set') = 'array' then
    v_top := array(select jsonb_array_elements_text(p_spec->'set')); fn := 'list';
  else
    s := coalesce(p_spec->>'set', '');
    m := regexp_match(s, '^\s*(member|children|descendants|idescendants|leaves)\s*\(\s*([^)]+?)\s*\)\s*$', 'i');
    if m is not null then fn := lower(m[1]); arg := m[2];
    elsif s ~ '^\s*[^()\s]+\s*$' then fn := 'member'; arg := trim(s);
    else raise exception 'member set "%" of dimension %: write a code, member(X), children(X), descendants(X), idescendants(X) or leaves(X)', s, p_dim; end if;
    if not exists (select 1 from ul.member mm where mm.tenant_id = ul.t() and mm.dim_id = v_dim and mm.code = arg) then
      raise exception 'member set "%": % is not a member of %', s, arg, p_dim; end if;
    v_top := case fn when 'member' then array[arg] when 'idescendants' then array[arg]
      when 'children' then array(select mc.code from _gt_edge e join ul.member mc on mc.tenant_id = ul.t() and mc.member_id = e.child
                                 join ul.member mp on mp.tenant_id = ul.t() and mp.member_id = e.parent where mp.code = arg and mp.dim_id = v_dim order by e.sort, mc.code)
      when 'descendants' then array(select mc.code from _gt_edge e join ul.member mc on mc.tenant_id = ul.t() and mc.member_id = e.child
                                 join ul.member mp on mp.tenant_id = ul.t() and mp.member_id = e.parent where mp.code = arg and mp.dim_id = v_dim order by e.sort, mc.code)
      else null end;
  end if;
  if fn = 'list' and exists (select 1 from unnest(v_top) t where not exists (select 1 from ul.member mm where mm.tenant_id = ul.t() and mm.dim_id = v_dim and mm.code = t)) then
    raise exception 'member set of %: % is not a member', p_dim, (select t from unnest(v_top) t where not exists (select 1 from ul.member mm where mm.tenant_id = ul.t() and mm.dim_id = v_dim and mm.code = t) limit 1); end if;
  v_exp := coalesce(p_spec->>'expand', case when fn in ('descendants', 'idescendants') then 'all' else 'collapsed' end);
  if v_exp ~ '^\d+$' then v_lv := v_exp::int; v_exp := 'levels'; end if;
  if v_exp not in ('all', 'collapsed', 'levels') then raise exception 'expand is "all", "collapsed" or a number of levels'; end if;
  if fn = 'leaves' then
    return query
    with recursive dn(id, path) as (
      select mm.member_id, array[]::text[] from ul.member mm where mm.tenant_id = ul.t() and mm.dim_id = v_dim and mm.code = arg
      union all
      select e.child, dn.path || (lpad((e.sort + 40000)::text, 6, '0') || ul.member_code(e.child)) from dn join _gt_edge e on e.parent = dn.id)
    select ul.member_code(dn.id), (row_number() over (order by dn.path))::int, 0, true, false, false, null::text, array[ul.member_code(dn.id)]
    from dn where not exists (select 1 from _gt_edge e where e.parent = dn.id) and cardinality(dn.path) > 0;
    return;
  end if;
  create temp table if not exists _gt_out (code text, path text[], depth int, is_leaf bool, has_children bool, expanded bool, parent text, leaves text[])
    on commit drop;
  truncate _gt_out;
  insert into _gt_out
  with recursive top as (select t.c, t.o from unnest(v_top) with ordinality t(c, o)),
  w(id, path, depth, par) as (
    select mm.member_id, array[lpad(top.o::text, 6, '0')], 0, null::text from top join ul.member mm on mm.tenant_id = ul.t() and mm.dim_id = v_dim and mm.code = top.c
    union all
    select e.child, w.path || (lpad((e.sort + 40000)::text, 6, '0') || ul.member_code(e.child)), w.depth + 1, ul.member_code(w.id)
    from w join _gt_edge e on e.parent = w.id
    where w.depth < 64 and (v_exp = 'all' or (v_exp = 'levels' and w.depth < v_lv) or coalesce(p_expanded, '[]') ? ul.member_code(w.id))),
  lf as (select c.ancestor_id, array_agg(ul.member_code(c.descendant_id) order by ul.member_code(c.descendant_id)) l
         from ul.closure(coalesce(v_lt, -1), p_date, p_tx) c where not exists (select 1 from _gt_edge e where e.parent = c.descendant_id)
         group by c.ancestor_id)
  select ul.member_code(w.id), w.path, w.depth,
         not exists (select 1 from _gt_edge e where e.parent = w.id),
         exists (select 1 from _gt_edge e where e.parent = w.id),
         exists (select 1 from _gt_edge e where e.parent = w.id) and (v_exp = 'all' or (v_exp = 'levels' and w.depth < v_lv) or coalesce(p_expanded, '[]') ? ul.member_code(w.id)),
         w.par,
         coalesce((select lf.l from lf where lf.ancestor_id = w.id), array[ul.member_code(w.id)])
  from w;
  -- decision 179: totals never drop data. A complete tree reads its unassigned members under a generated
  -- "Unassigned (tree)" node below its first root, which also counts them; a partial tree reads the members outside it
  -- as one "Outside (tree)" line after the rows. Only where the read starts at a root of the tree. Accounts keep their
  -- weighted rollup and ul.run_checks' coverage finding.
  if v_lt is not null and (select d.role from ul.dim d where d.tenant_id = ul.t() and d.dim_id = v_dim) <> 'account' then
    perform ul.grid_tree_coverage(v_lt, v_dim, fn, arg, v_exp, v_lv, p_expanded, p_date, p_tx);
  end if;
  return query select o.code, (row_number() over (order by o.path))::int, o.depth, o.is_leaf, o.has_children, o.expanded, o.parent, o.leaves
    from _gt_out o order by o.path;
end $function$;

CREATE OR REPLACE FUNCTION ul.grid_tree_coverage(v_lt integer, v_dim integer, fn text, arg text, v_exp text, v_lv integer, p_expanded jsonb, p_date date, p_tx bigint)
 RETURNS void
 LANGUAGE plpgsql
AS $function$
declare v_out text[]; v_name text; r record; v_node text; v_dep int; v_open bool; v_path text[];
begin
  v_out := array(select ul.member_code(x) from ul.tree_outside(v_lt, p_date, p_tx) x order by 1);
  if cardinality(v_out) = 0 then return; end if;
  v_name := (select code from ul.link_type where tenant_id = ul.t() and link_type_id = v_lt);
  -- the tree's first root among the rows read, or the member a children(X) or descendants(X) read starts at
  select o.code, o.path, o.depth, o.expanded into r from _gt_out o
  where not exists (select 1 from _gt_edge e join ul.member mm on mm.tenant_id = ul.t() and mm.member_id = e.child and mm.dim_id = v_dim where mm.code = o.code)
    and exists (select 1 from _gt_edge e join ul.member mm on mm.tenant_id = ul.t() and mm.member_id = e.parent and mm.dim_id = v_dim where mm.code = o.code)
  order by o.path limit 1;
  if r.code is null and fn in ('children', 'descendants')
     and not exists (select 1 from _gt_edge e join ul.member mm on mm.tenant_id = ul.t() and mm.member_id = e.child and mm.dim_id = v_dim where mm.code = arg) then
    select arg as code, array[]::text[] as path, -1 as depth, true as expanded into r;
  end if;
  if r.code is null then return; end if;
  if ul.tree_coverage(v_lt) = 'complete' then
    v_node := 'Unassigned (' || v_name || ')'; v_dep := r.depth + 1;
    update _gt_out set leaves = leaves || v_out where code = r.code;
    if not r.expanded then return; end if;
    v_open := v_exp = 'all' or (v_exp = 'levels' and v_dep < v_lv) or coalesce(p_expanded, '[]') ? v_node;
    v_path := r.path::text[] || '999999~'::text;
    insert into _gt_out values (v_node, v_path, v_dep, false, true, v_open, case when r.depth >= 0 then r.code end, v_out);
  else
    if r.depth > 0 then return; end if;
    v_node := 'Outside (' || v_name || ')'; v_dep := 0;
    v_open := coalesce(p_expanded, '[]') ? v_node;
    v_path := array['999999~'];
    insert into _gt_out values (v_node, v_path, 0, false, true, v_open, null, v_out);
  end if;
  if v_open then
    insert into _gt_out select c, v_path || c, v_dep + 1, true, false, false, v_node, array[c] from unnest(v_out) c;
  end if;
end $function$;

revoke all on function ul.grid_tree_coverage(v_lt integer, v_dim integer, fn text, arg text, v_exp text, v_lv integer, p_expanded jsonb, p_date date, p_tx bigint) from public;

grant execute on function ul.grid_tree_coverage(v_lt integer, v_dim integer, fn text, arg text, v_exp text, v_lv integer, p_expanded jsonb, p_date date, p_tx bigint) to public;

grant execute on function ul.grid_tree_coverage(v_lt integer, v_dim integer, fn text, arg text, v_exp text, v_lv integer, p_expanded jsonb, p_date date, p_tx bigint) to app;

grant execute on function ul.grid_tree_coverage(v_lt integer, v_dim integer, fn text, arg text, v_exp text, v_lv integer, p_expanded jsonb, p_date date, p_tx bigint) to ledger_owner;

CREATE OR REPLACE FUNCTION ul.run_checks(p_app integer, p_date date, p_cs uuid DEFAULT NULL::uuid, p_scenario integer DEFAULT NULL::integer, p_period integer DEFAULT NULL::integer, p_only integer[] DEFAULT NULL::integer[])
 RETURNS TABLE(check_code text, link_type text, subject text, detail text)
 LANGUAGE plpgsql
AS $function$
declare t ul.link_type; d record;
        v_caller text := coalesce(nullif(current_setting('ul.clearance', true), ''), 'internal');
        v_only int[] := p_only;
begin
  if v_only is not null then
    v_only := v_only || array(select x.link_type_id from ul.link_type x join ul.link_type h on h.tenant_id = x.tenant_id
                              and h.link_type_id = any (p_only) and h.semantic = 'hierarchy' and x.from_dim_id = h.from_dim_id
                              where x.tenant_id = ul.t() and x.application_id = p_app);
  end if;
  create temp table if not exists _lk on commit drop as select * from ul.links_at(p_date, null, p_cs) limit 0;
  truncate _lk; insert into _lk select * from ul.links_at(p_date, null, p_cs);
  create index if not exists _lk_from on _lk (link_type_id, from_member_id);
  create index if not exists _lk_to on _lk (link_type_id, to_member_id);
  analyze _lk;

  for t in select * from ul.link_type where tenant_id = ul.t() and application_id = p_app
           and (v_only is null or link_type_id = any (v_only)) loop
    -- coverage: every active member of the from-dimension has the required link; a complete tree (decision 179: the
    -- one a model names, or the dimension's only tree) requires it as min_per_from 1 does
    if t.min_per_from = 1 or (t.semantic = 'hierarchy' and ul.tree_coverage(t.link_type_id) = 'complete') then
      return query
      select 'coverage', t.code, m.code, 'no ' || t.semantic || ' link on ' || p_date
      from ul.member m where m.tenant_id = ul.t() and m.dim_id = t.from_dim_id and ul.state_at(m.member_id, p_date) = 'active'
        and not exists (select 1 from _lk l where l.link_type_id = t.link_type_id and l.from_member_id = m.member_id)
        -- a member with children in any hierarchy of its dimension is a rollup node: required links are for leaves
        -- (and in a hierarchy a node with children and no parent is a root, not an orphan)
        and not exists (select 1 from _lk l2 join ul.link_type h on h.tenant_id = ul.t() and h.link_type_id = l2.link_type_id
                        where h.semantic = 'hierarchy' and h.from_dim_id = t.from_dim_id and l2.to_member_id = m.member_id);
    end if;
    -- cardinality (staged edits bypass the database constraint until apply, so check here)
    if t.max_per_from is not null then
      return query
      select 'cardinality', t.code, (select code from ul.member where tenant_id = ul.t() and member_id = l.from_member_id),
             count(*) || ' links, at most ' || t.max_per_from
      from _lk l where l.link_type_id = t.link_type_id group by l.from_member_id, l.qualifier_member_id having count(*) > t.max_per_from;
    end if;
    -- shares that must sum to one
    if t.weights = 'sum_to_one' then
      return query
      select 'weights', t.code, (select code from ul.member where tenant_id = ul.t() and member_id = l.from_member_id),
             'shares sum to ' || ul.round_half_even(sum(l.weight), 6)
      from _lk l where l.link_type_id = t.link_type_id group by l.from_member_id, l.qualifier_member_id having sum(l.weight) <> 1;
    end if;
    -- cycles where forbidden; where allowed (reciprocal allocation) report them so the engine solves them.
    -- A cycle needs both ends in one dimension.
    if t.from_kind = 'member' and t.to_kind = 'member' and t.from_dim_id = t.to_dim_id then
    return query
    with recursive e as (select from_member_id f, to_member_id x from _lk where link_type_id = t.link_type_id and to_member_id is not null),
    walk as (select f as start, x as at, array[f, x] as path, false as cyc from e
             union all
             select w.start, e.x, w.path || e.x, e.x = any (w.path) from walk w join e on e.f = w.at where not w.cyc and cardinality(w.path) < 64)
    select case when t.cycles = 'forbidden' then 'cycle' else 'reciprocal' end, t.code,
           (select code from ul.member where tenant_id = ul.t() and member_id = w.start),
           'cycle through ' || (select string_agg(m.code, ' -> ' order by o) from unnest(w.path) with ordinality p(id, o)
                                join ul.member m on m.tenant_id = ul.t() and m.member_id = p.id)
    from walk w where w.cyc and w.at = w.start
      and w.start = (select min(x) from unnest(w.path) x);  -- one row per cycle
    end if;
    -- declared vs observed
    if t.observed is not null and p_scenario is not null then
      -- a misbooking is found whoever runs the check; the amount is shown only to a caller cleared for its grain
      perform set_config('ul.clearance', 'restricted', true);
      -- the declared route is worked out once per link type, not once per observed pair (quadratic at 8k CCs)
      create temp table if not exists _via (start_id int, end_id int) on commit drop;
      truncate _via;
      if t.observed ? 'via' then
        insert into _via select pm.start_id, pm.end_id
        from ul.path_map(p_app, array(select jsonb_array_elements_text(t.observed->'via')), p_date, null, p_cs) pm;
      end if;
      create index if not exists _via_i on _via (start_id, end_id);
      analyze _via;
      return query
      select 'declared_vs_observed', t.code,
             (select code from ul.member where tenant_id = ul.t() and member_id = o.from_member_id) || ' -> ' ||
             (select code from ul.member where tenant_id = ul.t() and member_id = o.to_member_id),
             'claims book ' || o.claims || ' lines (' ||
             case when ul.sensitivity_rank(o.sensitivity) <= ul.sensitivity_rank(v_caller) then o.amount::text else 'amount hidden' end ||
             ') to a pair no link declares'
      from ul_cache.observed_link o
      where o.tenant_id = ul.t() and o.link_type_id = t.link_type_id and o.scenario_id = p_scenario and o.period_id = p_period
        and not exists (
          select 1 from _lk l where l.link_type_id = t.link_type_id and l.from_member_id = o.from_member_id and l.to_member_id = o.to_member_id)
        and not exists (select 1 from _via pm where pm.start_id = o.from_member_id and pm.end_id = o.to_member_id);
      perform set_config('ul.clearance', v_caller, true);
    end if;
  end loop;

  -- check definitions: path agreement and segregation of duties
  for d in select * from ul.definition where tenant_id = ul.t() and application_id = p_app and kind = 'check' and status = 'active'
           and tx_to is null and body->>'template' in ('path_agreement','segregation_of_duties','observed_needs_link',
                                                       'attr_requires_link','covered')
           and (v_only is null or exists (select 1 from ul.definition_ref r where r.tenant_id = ul.t()
                                          and r.definition_id = definition.definition_id and r.to_link_type_id = any (v_only))) loop
    if d.body->>'template' in ('observed_needs_link', 'covered') then
      -- both read claims: they run only when a scenario and period are given
      if p_scenario is not null then
        return query select * from ul.check_from_claims(p_app, d.code, d.body, p_scenario, p_period);
      end if;
    elsif d.body->>'template' = 'attr_requires_link' then
      -- an attribute value and a link must go together (an intercompany counterparty is an entity; a customer has a tier)
      return query
      with a as (
        select m.member_id, m.code, (select v.value #>> '{}' from ul.member_attr v join ul.attr_definition ad on ad.tenant_id = v.tenant_id
                                     and ad.attr_id = v.attr_id and ad.code = d.body->>'attr'
                                     where v.tenant_id = ul.t() and v.member_id = m.member_id and v.valid @> p_date and v.tx_to is null
                                       and v.model_id is null limit 1) val
        from ul.member m join ul.dim dm on dm.tenant_id = m.tenant_id and dm.dim_id = m.dim_id
        where m.tenant_id = ul.t() and dm.application_id = p_app and dm.code = d.body->>'dim' and ul.state_at(m.member_id, p_date) = 'active'
          and not exists (select 1 from _lk l2 join ul.link_type h on h.tenant_id = ul.t() and h.link_type_id = l2.link_type_id
                          where h.semantic = 'hierarchy' and h.from_dim_id = m.dim_id and l2.to_member_id = m.member_id)),
      k as (select l.from_member_id f, l.to_member_id x from _lk l where l.link_type_id = ul.lt(p_app, d.body->>'link_type'))
      select 'attr_requires_link', d.code, a.code,
             (d.body->>'attr') || ' is ' || coalesce(a.val, 'not set') || case when exists (select 1 from k where (case when coalesce(d.body->>'end','from') = 'from' then k.f else k.x end) = a.member_id)
               then ' but it has a ' || (d.body->>'link_type') || ' link' else ' but it has no ' || (d.body->>'link_type') || ' link' end
      from a
      where (a.val is not distinct from d.body->>'value'
             and not exists (select 1 from k where (case when coalesce(d.body->>'end','from') = 'from' then k.f else k.x end) = a.member_id))
         or (coalesce((d.body->>'exclusive')::bool, false) and a.val is distinct from d.body->>'value'
             and exists (select 1 from k where (case when coalesce(d.body->>'end','from') = 'from' then k.f else k.x end) = a.member_id));
    elsif d.body->>'template' = 'path_agreement' then
      -- two routes between the same dimensions must land on the same member (position -> location vs position -> CC -> location)
      -- both routes are worked out once and indexed: a scan of one route per member of the other was quadratic
      create temp table if not exists _pa (start_id int, end_id int) on commit drop;
      create temp table if not exists _pb (start_id int, end_id int) on commit drop;
      truncate _pa; truncate _pb;
      insert into _pa select start_id, end_id from ul.path_map(p_app, array(select jsonb_array_elements_text(d.body->'left')), p_date, null, p_cs);
      insert into _pb select start_id, end_id from ul.path_map(p_app, array(select jsonb_array_elements_text(d.body->'right')), p_date, null, p_cs);
      create index if not exists _pb_i on _pb (start_id, end_id);
      analyze _pa; analyze _pb;
      return query
      select 'path_agreement', d.code, (select code from ul.member where tenant_id = ul.t() and member_id = a.start_id),
             'left route gives ' || (select code from ul.member where tenant_id = ul.t() and member_id = a.end_id) ||
             ', right route gives ' || coalesce((select string_agg(m.code, '/') from _pb b join ul.member m on m.tenant_id = ul.t() and m.member_id = b.end_id
                                                 where b.start_id = a.start_id), 'nothing')
      from _pa a where not exists (select 1 from _pb b where b.start_id = a.start_id and b.end_id = a.end_id);
    else
      -- the same person may not hold two named roles on the same subject (preparer and reviewer of one reconciliation)
      return query
      select 'segregation_of_duties', d.code,
             (select code from ul.member where tenant_id = ul.t() and member_id = x.from_member_id) ||
             coalesce(' x ' || (select code from ul.member where tenant_id = ul.t() and member_id = x.qualifier_member_id), ''),
             (select display_name from ul.principal where tenant_id = ul.t() and principal_id = x.to_principal_id) || ' is both ' ||
             (d.body->'roles'->>0) || ' and ' || (d.body->'roles'->>1)
      from _lk x join _lk y on y.from_member_id = x.from_member_id and coalesce(y.qualifier_member_id, 0) = coalesce(x.qualifier_member_id, 0)
        and y.to_principal_id = x.to_principal_id
      where x.link_type_id = ul.lt(p_app, d.body->'roles'->>0) and y.link_type_id = ul.lt(p_app, d.body->'roles'->>1);
    end if;
  end loop;
end $function$;

CREATE OR REPLACE FUNCTION ul.tree_coverage(p_lt integer)
 RETURNS text
 LANGUAGE plpgsql
 STABLE
AS $function$
begin
  return (select case when lt.min_per_from = 1
                or exists (select 1 from ul.model_dimension x where x.tenant_id = lt.tenant_id and x.link_type_id = lt.link_type_id and x.tx_to is null)
              then 'complete' else 'partial' end
  from ul.link_type lt where lt.tenant_id = ul.t() and lt.link_type_id = p_lt);
end $function$;

revoke all on function ul.tree_coverage(p_lt integer) from public;

grant execute on function ul.tree_coverage(p_lt integer) to public;

grant execute on function ul.tree_coverage(p_lt integer) to app;

grant execute on function ul.tree_coverage(p_lt integer) to ledger_owner;

CREATE OR REPLACE FUNCTION ul.tree_outside(p_lt integer, p_date date, p_tx bigint DEFAULT NULL::bigint)
 RETURNS SETOF integer
 LANGUAGE sql
 STABLE
AS $function$
  with lt as (select * from ul.link_type where tenant_id = ul.t() and link_type_id = p_lt),
       l as (select x.* from ul.links_at(p_date, p_tx) x join ul.link_type h on h.tenant_id = ul.t() and h.link_type_id = x.link_type_id
             join lt on h.semantic = 'hierarchy' and h.from_dim_id = lt.from_dim_id)
  select m.member_id from ul.member m join lt on m.dim_id = lt.from_dim_id
  where m.tenant_id = ul.t() and ul.state_at(m.member_id, p_date) = 'active'
    and not exists (select 1 from l where l.link_type_id = p_lt and l.from_member_id = m.member_id)
    and not exists (select 1 from l where l.to_member_id = m.member_id) $function$;

revoke all on function ul.tree_outside(p_lt integer, p_date date, p_tx bigint) from public;

grant execute on function ul.tree_outside(p_lt integer, p_date date, p_tx bigint) to public;

grant execute on function ul.tree_outside(p_lt integer, p_date date, p_tx bigint) to app;

grant execute on function ul.tree_outside(p_lt integer, p_date date, p_tx bigint) to ledger_owner;
