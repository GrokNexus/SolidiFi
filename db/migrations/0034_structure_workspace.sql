-- Dimensions step DH5 (section 19.17): the Structure workspace's reads. ledger.structure_dimensions (each dimension,
-- its label sets and trees with coverage), ledger.member_page (state, labels, dated attributes, placements, open
-- requests), ul/ledger.structure_compare (one tree on two dates); ledger.cs_preview lists a structure request's staged
-- links and ledger.cs_list counts them; ul.structure_export reads derived trees (decision 182). Functions from a
-- fresh build's definitions (db/tools/migration_draft.py), checked by scripts/check_migrations.sh. No table changes.
set search_path = ul, public;
set check_function_bodies = off;   -- functions refer to each other; pg_dump loads them the same way
CREATE OR REPLACE FUNCTION ledger.cs_list()
 RETURNS SETOF jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'ul', 'pg_temp'
AS $function$
declare b ul.login_binding := ul.bind_login();
begin
  return query select jsonb_build_object('change_set', c.change_set_id, 'kind', c.kind, 'title', c.title, 'status', c.status,
      'author', (select p.display_name from ul.principal p where p.tenant_id = c.tenant_id and p.principal_id = c.created_by),
      'mine', c.created_by = b.principal_id,
      'items', (select count(*) from ul.change_item i where i.tenant_id = c.tenant_id and i.change_set_id = c.change_set_id)
             + (select count(*) from ul.link l where l.tenant_id = c.tenant_id and l.change_set_id = c.change_set_id))
    from ul.change_set c where c.tenant_id = b.tenant_id and c.application_id = b.application_id
      and c.status in ('draft', 'submitted', 'approved')
    order by c.created_tx desc limit 50;
end $function$;

CREATE OR REPLACE FUNCTION ledger.cs_preview(p_cs uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'ul', 'pg_temp'
AS $function$
declare c ul.change_set := ul.cs_of_login(p_cs);
begin
  return jsonb_build_object('change_set', c.change_set_id, 'kind', c.kind, 'title', c.title, 'status', c.status,
    'effective', c.effective, 'created_by', c.created_by, 'fingerprint', encode(ul.cs_fingerprint(p_cs), 'hex'),
    'items', coalesce((select jsonb_agg(jsonb_build_object('item', i.item_no, 'kind', i.kind, 'op', i.op, 'key', i.object_key,
        'before', i.before, 'after', i.after, 'reason', i.reason, 'author', i.author_id, 'evidence', i.evidence,
        'validation', i.validation, 'outcome', i.outcome) order by i.item_no)
      from ul.change_item i where i.tenant_id = c.tenant_id and i.change_set_id = p_cs), '[]'::jsonb),
    'first_children', coalesce((select jsonb_agg(to_jsonb(f)) from ul.cs_first_children(p_cs) f), '[]'::jsonb),
    -- a structure request's staged links (DH5's request inbox): each add, and each end with the parent it leaves
    'links', coalesce((select jsonb_agg(jsonb_build_object('op', l.cs_op, 'type', lt.code, 'member', ul.member_code(l.from_member_id),
        'parent', ul.member_code(coalesce(l.to_member_id, e.to_member_id)), 'from', lower(l.valid)) order by l.link_id)
      from ul.link l join ul.link_type lt on lt.tenant_id = l.tenant_id and lt.link_type_id = l.link_type_id
      left join ul.link e on e.tenant_id = l.tenant_id and e.link_id = l.ends_link_id
      where l.tenant_id = c.tenant_id and l.change_set_id = p_cs), '[]'::jsonb));
end $function$;

CREATE OR REPLACE FUNCTION ledger.member_page(p_dim text, p_code text, p_date date DEFAULT NULL::date)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'ul', 'pg_temp'
AS $function$
declare b ul.login_binding := ul.bind_login(); d date := coalesce(p_date, current_date); v_dim int; v_sens text; v_m int;
begin
  select dm.dim_id, dm.sensitivity into v_dim, v_sens from ul.dim dm where dm.tenant_id = b.tenant_id and dm.application_id = b.application_id and dm.code = p_dim;
  if v_dim is null then raise exception 'no dimension %', p_dim using errcode = 'UL404'; end if;
  if not ul.cleared(v_sens) then raise exception 'dimension % is of % data; this caller may not read it', p_dim, v_sens using errcode = 'UL403'; end if;
  select m.member_id into v_m from ul.member m where m.tenant_id = b.tenant_id and m.dim_id = v_dim and m.code = p_code;
  if v_m is null then raise exception '% is not a member of %', p_code, p_dim using errcode = 'UL404'; end if;
  return jsonb_build_object('dimension', p_dim, 'code', p_code, 'date', d, 'state', ul.state_at(v_m, d),
    'labels', coalesce((select jsonb_object_agg(a.code, ma.value #>> '{}') from ul.attr_definition a
                        join ul.member_attr ma on ma.tenant_id = a.tenant_id and ma.attr_id = a.attr_id and ma.member_id = v_m and ma.tx_to is null and ma.valid @> d
                        where a.tenant_id = b.tenant_id and a.dim_id = v_dim and a.role = 'label'), '{}'),
    -- attributes the reader is cleared for, every dated value
    'attributes', coalesce((select jsonb_agg(jsonb_build_object('attribute', a.code, 'value', ma.value, 'from', lower(ma.valid), 'to', upper(ma.valid),
                              'in_force', ma.valid @> d) order by a.code, lower(ma.valid) nulls first)
                            from ul.attr_definition a join ul.member_attr ma on ma.tenant_id = a.tenant_id and ma.attr_id = a.attr_id and ma.member_id = v_m and ma.tx_to is null
                            where a.tenant_id = b.tenant_id and a.dim_id = v_dim and a.role is distinct from 'label' and ul.cleared(a.sensitivity)), '[]'),
    -- its parent in each tree on the date, and every dated placement it has had
    'trees', coalesce((select jsonb_agg(jsonb_build_object('tree', lt.code, 'derived', lt.derived_attrs is not null,
                         'parent', (select e.parent from ul.structure_export(b.application_id, lt.code, d) e where e.member = p_code limit 1),
                         'children', (select count(*) from ul.structure_export(b.application_id, lt.code, d) e where e.parent = p_code),
                         'placements', coalesce((select jsonb_agg(jsonb_build_object('parent', ul.member_code(l.to_member_id), 'from', lower(l.valid), 'to', upper(l.valid))
                                                  order by lower(l.valid) nulls first)
                                                 from ul.link l where l.tenant_id = b.tenant_id and l.link_type_id = lt.link_type_id and l.from_member_id = v_m
                                                   and l.tx_to is null and l.change_set_id is null), '[]'))
                       order by lt.code) from ul.link_type lt
                       where lt.tenant_id = b.tenant_id and lt.application_id = b.application_id and lt.semantic = 'hierarchy'
                         and lt.from_dim_id = v_dim and lt.to_dim_id = v_dim), '[]'),
    -- open change requests that touch it
    'requests', coalesce((select jsonb_agg(jsonb_build_object('change_set', cs.change_set_id, 'title', cs.title, 'status', cs.status) order by cs.title)
                          from ul.change_set cs where cs.tenant_id = b.tenant_id and cs.status in ('draft', 'submitted', 'approved')
                            and (exists (select 1 from ul.change_item ci where ci.tenant_id = cs.tenant_id and ci.change_set_id = cs.change_set_id
                                           and ci.object_key->>'code' = p_code and ci.object_key->>'dim' = p_dim)
                                 or exists (select 1 from ul.link l where l.tenant_id = cs.tenant_id and l.change_set_id = cs.change_set_id
                                              and (l.from_member_id = v_m or l.to_member_id = v_m)))), '[]'));
end $function$;

alter function ledger.member_page(p_dim text, p_code text, p_date date) owner to ledger_owner;

revoke all on function ledger.member_page(p_dim text, p_code text, p_date date) from public;

grant execute on function ledger.member_page(p_dim text, p_code text, p_date date) to ledger_login;

CREATE OR REPLACE FUNCTION ledger.structure_compare(p_tree text, p_from date, p_to date, p_tx bigint DEFAULT NULL::bigint)
 RETURNS TABLE(member text, before text, after text, change text)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'ul', 'pg_temp'
AS $function$
declare b ul.login_binding := ul.bind_login(); v_sens text;
begin
  select d.sensitivity into v_sens from ul.link_type t join ul.dim d on d.tenant_id = t.tenant_id and d.dim_id = t.from_dim_id
  where t.tenant_id = b.tenant_id and t.link_type_id = ul.lt(b.application_id, p_tree) and t.semantic = 'hierarchy';
  if v_sens is null then raise exception 'no tree %', p_tree using errcode = 'UL404'; end if;
  if not ul.cleared(v_sens) then raise exception 'tree % is of % data; this caller may not read it', p_tree, v_sens using errcode = 'UL403'; end if;
  return query select * from ul.structure_compare(b.application_id, p_tree, p_from, p_to, p_tx);
end $function$;

alter function ledger.structure_compare(p_tree text, p_from date, p_to date, p_tx bigint) owner to ledger_owner;

revoke all on function ledger.structure_compare(p_tree text, p_from date, p_to date, p_tx bigint) from public;

grant execute on function ledger.structure_compare(p_tree text, p_from date, p_to date, p_tx bigint) to ledger_login;

CREATE OR REPLACE FUNCTION ledger.structure_dimensions(p_date date DEFAULT NULL::date)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'ul', 'pg_temp'
AS $function$
declare b ul.login_binding := ul.bind_login(); d date := coalesce(p_date, current_date);
begin
  return coalesce((select jsonb_agg(jsonb_build_object('code', dm.code, 'role', dm.role,
      'members', (select count(*) from ul.member m where m.tenant_id = dm.tenant_id and m.dim_id = dm.dim_id),
      'label_sets', coalesce((select jsonb_agg(a.code order by a.code) from ul.attr_definition a
                              where a.tenant_id = dm.tenant_id and a.dim_id = dm.dim_id and a.role = 'label'), '[]'),
      'trees', coalesce((select jsonb_agg(jsonb_build_object('code', lt.code, 'derived', lt.derived_attrs is not null,
                           'coverage', ul.tree_coverage(lt.link_type_id),
                           'members', (select count(*) from ul.structure_export(b.application_id, lt.code, d) e),
                           'outside', (select count(*) from ul.tree_outside(lt.link_type_id, d)))
                         order by lt.code) from ul.link_type lt
                         where lt.tenant_id = dm.tenant_id and lt.application_id = dm.application_id and lt.semantic = 'hierarchy'
                           and lt.from_dim_id = dm.dim_id and lt.to_dim_id = dm.dim_id), '[]'))
    order by dm.code) from ul.dim dm
    where dm.tenant_id = b.tenant_id and dm.application_id = b.application_id and dm.role <> 'derived' and ul.cleared(dm.sensitivity)), '[]');
end $function$;

alter function ledger.structure_dimensions(p_date date) owner to ledger_owner;

revoke all on function ledger.structure_dimensions(p_date date) from public;

grant execute on function ledger.structure_dimensions(p_date date) to ledger_login;

CREATE OR REPLACE FUNCTION ul.structure_compare(p_app integer, p_tree text, p_from date, p_to date, p_tx bigint DEFAULT NULL::bigint)
 RETURNS TABLE(member text, before text, after text, change text)
 LANGUAGE sql
 STABLE
AS $function$
  with a as (select e.member, e.parent from ul.structure_export(p_app, p_tree, p_from, p_tx) e),
       b as (select e.member, e.parent from ul.structure_export(p_app, p_tree, p_to, p_tx) e)
  select coalesce(a.member, b.member), a.parent, b.parent,
         case when a.member is null then 'added' when b.member is null then 'removed' else 'moved' end
  from a full join b on b.member = a.member
  where a.member is null or b.member is null or a.parent is distinct from b.parent
  order by 4, 1 $function$;

revoke all on function ul.structure_compare(p_app integer, p_tree text, p_from date, p_to date, p_tx bigint) from public;

grant execute on function ul.structure_compare(p_app integer, p_tree text, p_from date, p_to date, p_tx bigint) to public;

grant execute on function ul.structure_compare(p_app integer, p_tree text, p_from date, p_to date, p_tx bigint) to app;

grant execute on function ul.structure_compare(p_app integer, p_tree text, p_from date, p_to date, p_tx bigint) to ledger_owner;

CREATE OR REPLACE FUNCTION ul.structure_export(p_app integer, p_tree text, p_date date DEFAULT CURRENT_DATE, p_tx bigint DEFAULT NULL::bigint, p_labels text DEFAULT NULL::text)
 RETURNS TABLE(member text, parent text, depth integer, path text[], sort integer, label text)
 LANGUAGE sql
 STABLE
AS $function$
  with recursive lk as materialized (
    select l.from_member_id c, l.to_member_id p, coalesce(k.sort, 0) srt from ul.links_at(coalesce(p_date, current_date), p_tx) l
    left join ul.link k on k.tenant_id = ul.t() and k.link_id = l.link_id
    where l.link_type_id = ul.lt(p_app, p_tree)
    union all   -- decision 182: a derived tree's edges
    select d.child, d.parent, 0 from ul.derived_edges(ul.lt(p_app, p_tree), coalesce(p_date, current_date), p_tx) d where ul.is_derived_tree(ul.lt(p_app, p_tree))),
  w(id, par, depth, path, srt, ord) as (
    select r.p, null::int, 0, array[ul.member_code(r.p)], 0, array[lpad('0', 6, '0') || ul.member_code(r.p)]
    from (select distinct p from lk where p not in (select c from lk)) r
    union all
    select lk.c, w.id, w.depth + 1, w.path || ul.member_code(lk.c), lk.srt, w.ord || (lpad((lk.srt + 40000)::text, 6, '0') || ul.member_code(lk.c))
    from w join lk on lk.p = w.id where w.depth < 64)
  select ul.member_code(w.id), ul.member_code(w.par), w.depth, w.path, w.srt,
         case when p_labels is not null then ul.member_label(w.id, p_labels, coalesce(p_date, current_date)) end
  from w order by w.ord $function$;
