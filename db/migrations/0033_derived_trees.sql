-- Decision 182 (dimensions step DH4): a derived tree is declared on a hierarchy link type as a path of list
-- attributes (link_type.derived_attrs, the top first). It stores no links (trigger link_not_derived); its edges are
-- computed on read from the attribute values in force on the structure date (ul.derived_edges), and ul.grid_tree,
-- ul.closure and ul.tree_outside read them; a value is a node named attribute:value (ul.member_code, ul.tree_node).
-- Functions from a fresh build's definitions (db/tools/migration_draft.py), checked by scripts/check_migrations.sh.
alter table ul.link_type add column derived_attrs text[];
set search_path = ul, public;
set check_function_bodies = off;   -- functions refer to each other; pg_dump loads them the same way
CREATE OR REPLACE FUNCTION ul.closure(p_type integer, p_date date, p_tx bigint DEFAULT NULL::bigint, p_cs uuid DEFAULT NULL::uuid)
 RETURNS TABLE(descendant_id integer, ancestor_id integer, depth integer, weight numeric)
 LANGUAGE plpgsql
AS $function$
declare v_hash bytea;
begin
  if p_cs is not null or p_date is null then
    return query select * from ul.closure_walk(p_type, p_date, p_tx, p_cs); return;
  end if;
  -- decision 182: a derived tree's closure is walked over the edges its attributes give, never cached
  if ul.is_derived_tree(p_type) then
    return query with recursive lk as materialized (select d.child f, d.parent t from ul.derived_edges(p_type, p_date, p_tx) d),
      up as (select f d, t a, 1 n from lk union all select up.d, lk.t, up.n + 1 from up join lk on lk.f = up.a where up.n < 65)
      select up.d, up.a, up.n, 1::numeric from up;
    return;
  end if;
  v_hash := ul.closure_epoch(p_type, p_date, p_tx);
  if v_hash is null then
    return query select * from ul.closure_walk(p_type, p_date, p_tx); return;
  end if;
  return query select h.descendant_id, h.ancestor_id, h.depth::int, h.weight from ul_cache.hierarchy_closure h
    where h.tenant_id = ul.t() and h.link_type_id = p_type and h.edge_hash = v_hash;
end $function$;

CREATE OR REPLACE FUNCTION ul.derived_edges(p_lt integer, p_date date, p_tx bigint DEFAULT NULL::bigint)
 RETURNS TABLE(child integer, parent integer)
 LANGUAGE sql
 STABLE
AS $function$
  with lt as (select from_dim_id, derived_attrs from ul.link_type where tenant_id = ul.t() and link_type_id = p_lt),
  at as (select a.attr_id, a.allowed, u.ord from lt cross join unnest(lt.derived_attrs) with ordinality u(code, ord)
         join ul.attr_definition a on a.tenant_id = ul.t() and a.dim_id = lt.from_dim_id and a.code = u.code and a.data_type = 'list'),
  v as (select ma.member_id, at.ord,
               -(at.attr_id * 10000 + (select (e.i - 1)::int from jsonb_array_elements_text(at.allowed) with ordinality e(x, i) where e.x = ma.value #>> '{}') + 1) node
        from at join ul.member_attr ma on ma.tenant_id = ul.t() and ma.attr_id = at.attr_id and ma.valid @> p_date
          and ((p_tx is null and ma.tx_to is null) or (p_tx is not null and ma.tx @> p_tx))),
  chain as (select member_id, ord, node, lag(node) over (partition by member_id order by ord) up from v where node is not null),
  leaf as (select distinct on (member_id) member_id, node from chain order by member_id, ord desc)
  select member_id, node from leaf
  union all
  select x.node, x.up from (select distinct on (c.node) c.node, c.up from chain c join ul.member m on m.tenant_id = ul.t() and m.member_id = c.member_id
                            where c.up is not null order by c.node, m.code) x $function$;

revoke all on function ul.derived_edges(p_lt integer, p_date date, p_tx bigint) from public;

grant execute on function ul.derived_edges(p_lt integer, p_date date, p_tx bigint) to public;

grant execute on function ul.derived_edges(p_lt integer, p_date date, p_tx bigint) to app;

grant execute on function ul.derived_edges(p_lt integer, p_date date, p_tx bigint) to ledger_owner;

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
  if v_lt is not null and ul.is_derived_tree(v_lt) then
    -- decision 182: a derived tree's edges come from its members' list attributes on the date
    insert into _gt_edge select d.child, d.parent, 0 from ul.derived_edges(v_lt, p_date, p_tx) d;
  elsif v_lt is not null then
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
    if not exists (select 1 from ul.member mm where mm.tenant_id = ul.t() and mm.dim_id = v_dim and mm.code = arg)
       and not exists (select 1 from _gt_edge e where e.parent < 0 and ul.member_code(e.parent) = arg) then
      raise exception 'member set "%": % is not a member of %', s, arg, p_dim; end if;
    v_top := case fn when 'member' then array[arg] when 'idescendants' then array[arg]
      when 'children' then array(select ul.member_code(e.child) from _gt_edge e where ul.member_code(e.parent) = arg order by e.sort, ul.member_code(e.child))
      when 'descendants' then array(select ul.member_code(e.child) from _gt_edge e where ul.member_code(e.parent) = arg order by e.sort, ul.member_code(e.child))
      else null end;
  end if;
  if fn = 'list' and exists (select 1 from unnest(v_top) t where not exists (select 1 from ul.member mm where mm.tenant_id = ul.t() and mm.dim_id = v_dim and mm.code = t)
                                                          and not exists (select 1 from _gt_edge e where e.parent < 0 and ul.member_code(e.parent) = t)) then
    raise exception 'member set of %: % is not a member', p_dim, (select t from unnest(v_top) t where not exists (select 1 from ul.member mm where mm.tenant_id = ul.t() and mm.dim_id = v_dim and mm.code = t)
                                                                  and not exists (select 1 from _gt_edge e where e.parent < 0 and ul.member_code(e.parent) = t) limit 1); end if;
  v_exp := coalesce(p_spec->>'expand', case when fn in ('descendants', 'idescendants') then 'all' else 'collapsed' end);
  if v_exp ~ '^\d+$' then v_lv := v_exp::int; v_exp := 'levels'; end if;
  if v_exp not in ('all', 'collapsed', 'levels') then raise exception 'expand is "all", "collapsed" or a number of levels'; end if;
  if fn = 'leaves' then
    return query
    with recursive dn(id, path) as (
      select x.id, array[]::text[] from (select ul.tree_node(v_dim, arg) id) x where x.id is not null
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
    select mm.id, array[lpad(top.o::text, 6, '0')], 0, null::text from top cross join lateral (select ul.tree_node(v_dim, top.c) id) mm where mm.id is not null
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

CREATE OR REPLACE FUNCTION ul.is_derived_tree(p_lt integer)
 RETURNS boolean
 LANGUAGE sql
 STABLE
AS $function$
  select coalesce((select derived_attrs is not null from ul.link_type where tenant_id = ul.t() and link_type_id = p_lt), false) $function$;

revoke all on function ul.is_derived_tree(p_lt integer) from public;

grant execute on function ul.is_derived_tree(p_lt integer) to public;

grant execute on function ul.is_derived_tree(p_lt integer) to app;

grant execute on function ul.is_derived_tree(p_lt integer) to ledger_owner;

CREATE OR REPLACE FUNCTION ul.link_not_derived()
 RETURNS trigger
 LANGUAGE plpgsql
AS $function$
begin
  if ul.is_derived_tree(new.link_type_id) then
    raise exception 'link type % is computed from attributes: it holds no links (decision 182)',
      (select code from ul.link_type where tenant_id = new.tenant_id and link_type_id = new.link_type_id) using errcode = 'UL422';
  end if;
  return new;
end $function$;

revoke all on function ul.link_not_derived() from public;

grant execute on function ul.link_not_derived() to public;

grant execute on function ul.link_not_derived() to app;

grant execute on function ul.link_not_derived() to ledger_owner;

CREATE OR REPLACE FUNCTION ul.member_code(p_member integer)
 RETURNS text
 LANGUAGE sql
 STABLE
AS $function$
  select case when p_member >= 0 then (select code from ul.member where tenant_id = ul.t() and member_id = p_member)
              -- decision 182: a derived tree's node, attribute:value
              else (select a.code || ':' || (a.allowed->>((-p_member - 1) % 10000)) from ul.attr_definition a
                    where a.tenant_id = ul.t() and a.attr_id = (-p_member - 1) / 10000) end $function$;

CREATE OR REPLACE FUNCTION ul.tree_node(p_dim integer, p_code text)
 RETURNS integer
 LANGUAGE sql
 STABLE
AS $function$
  select coalesce((select member_id from ul.member where tenant_id = ul.t() and dim_id = p_dim and code = p_code),
    (select -(a.attr_id * 10000 + (e.i - 1)::int + 1) from ul.attr_definition a cross join lateral jsonb_array_elements_text(a.allowed) with ordinality e(x, i)
     where a.tenant_id = ul.t() and a.dim_id = p_dim and a.data_type = 'list' and a.code || ':' || e.x = p_code limit 1)) $function$;

revoke all on function ul.tree_node(p_dim integer, p_code text) from public;

grant execute on function ul.tree_node(p_dim integer, p_code text) to public;

grant execute on function ul.tree_node(p_dim integer, p_code text) to app;

grant execute on function ul.tree_node(p_dim integer, p_code text) to ledger_owner;

CREATE OR REPLACE FUNCTION ul.tree_outside(p_lt integer, p_date date, p_tx bigint DEFAULT NULL::bigint)
 RETURNS SETOF integer
 LANGUAGE sql
 STABLE
AS $function$
  -- decision 182: in a derived tree, the members whose attributes place them nowhere
  select m.member_id from ul.member m join ul.link_type t on t.tenant_id = m.tenant_id and t.link_type_id = p_lt and t.from_dim_id = m.dim_id
  where m.tenant_id = ul.t() and ul.is_derived_tree(p_lt) and ul.state_at(m.member_id, p_date) = 'active'
    and not exists (select 1 from ul.derived_edges(p_lt, p_date, p_tx) d where d.child = m.member_id)
  union all
  select * from (
  with lt as (select * from ul.link_type where tenant_id = ul.t() and link_type_id = p_lt),
       l as (select x.* from ul.links_at(p_date, p_tx) x join ul.link_type h on h.tenant_id = ul.t() and h.link_type_id = x.link_type_id
             join lt on h.semantic = 'hierarchy' and h.from_dim_id = lt.from_dim_id)
  select m.member_id from ul.member m join lt on m.dim_id = lt.from_dim_id
  where m.tenant_id = ul.t() and ul.state_at(m.member_id, p_date) = 'active'
    and not exists (select 1 from l where l.link_type_id = p_lt and l.from_member_id = m.member_id)
    and not exists (select 1 from l where l.to_member_id = m.member_id)
    -- a member that has handed its history on by lineage (decision 175) is read through its successors
    and not exists (select 1 from ul.links_at(p_date, p_tx) s join ul.link_type st on st.tenant_id = ul.t() and st.link_type_id = s.link_type_id
                    and st.semantic = 'lineage' where s.from_member_id = m.member_id)
    and not ul.is_derived_tree(p_lt)) z $function$;

CREATE TRIGGER link_not_derived BEFORE INSERT ON ul.link FOR EACH ROW EXECUTE FUNCTION ul.link_not_derived();
