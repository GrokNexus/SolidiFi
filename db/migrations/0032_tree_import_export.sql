-- Decision 185 (dimensions step DH3): any tree exports as of a date and a commit (ul.structure_export,
-- ledger.structure_export) and imports through a diff into one change request (ul.structure_import,
-- ledger.structure_import), its members matched by code or by label (ul.member_by_name). Functions from a fresh
-- build's definitions (db/tools/migration_draft.py), checked by scripts/check_migrations.sh. No table changes.
set search_path = ul, public;
set check_function_bodies = off;   -- functions refer to each other; pg_dump loads them the same way
CREATE OR REPLACE FUNCTION ledger.structure_export(p_tree text, p_date date DEFAULT NULL::date, p_tx bigint DEFAULT NULL::bigint, p_labels text DEFAULT NULL::text)
 RETURNS TABLE(member text, parent text, depth integer, path text[], sort integer, label text)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'ul', 'pg_temp'
AS $function$
declare b ul.login_binding := ul.bind_login(); v_sens text;
begin
  select d.sensitivity into v_sens from ul.link_type t join ul.dim d on d.tenant_id = t.tenant_id and d.dim_id = t.from_dim_id
  where t.tenant_id = b.tenant_id and t.link_type_id = ul.lt(b.application_id, p_tree) and t.semantic = 'hierarchy';
  if v_sens is null then raise exception 'no tree %', p_tree using errcode = 'UL404'; end if;
  if not ul.cleared(v_sens) then raise exception 'tree % is of % data; this caller may not export it', p_tree, v_sens using errcode = 'UL403'; end if;
  return query select * from ul.structure_export(b.application_id, p_tree, p_date, p_tx, p_labels);
end $function$;

alter function ledger.structure_export(p_tree text, p_date date, p_tx bigint, p_labels text) owner to ledger_owner;

revoke all on function ledger.structure_export(p_tree text, p_date date, p_tx bigint, p_labels text) from public;

grant execute on function ledger.structure_export(p_tree text, p_date date, p_tx bigint, p_labels text) to ledger_login;

CREATE OR REPLACE FUNCTION ledger.structure_import(p_tree text, p_date date, p_rows jsonb, p_title text DEFAULT NULL::text, p_absent text DEFAULT 'keep'::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'ul', 'pg_temp'
AS $function$
declare b ul.login_binding := ul.bind_login();
begin
  perform ul.cs_drafter(b);
  if not exists (select 1 from ul.link_type t where t.tenant_id = b.tenant_id and t.link_type_id = ul.lt(b.application_id, p_tree) and t.semantic = 'hierarchy') then
    raise exception 'no tree %', p_tree using errcode = 'UL404'; end if;
  return ul.structure_import(b.application_id, p_tree, coalesce(p_date, current_date), p_rows, p_title, b.principal_id, p_absent);
end $function$;

alter function ledger.structure_import(p_tree text, p_date date, p_rows jsonb, p_title text, p_absent text) owner to ledger_owner;

revoke all on function ledger.structure_import(p_tree text, p_date date, p_rows jsonb, p_title text, p_absent text) from public;

grant execute on function ledger.structure_import(p_tree text, p_date date, p_rows jsonb, p_title text, p_absent text) to ledger_login;

CREATE OR REPLACE FUNCTION ul.member_by_name(p_dim integer, p_name text, p_date date)
 RETURNS integer
 LANGUAGE sql
 STABLE
AS $function$
  select coalesce(
    (select m.member_id from ul.member m where m.tenant_id = ul.t() and m.dim_id = p_dim and m.code = p_name),
    (select min(ma.member_id) from ul.member_attr ma join ul.attr_definition a on a.tenant_id = ma.tenant_id and a.attr_id = ma.attr_id
       and a.role = 'label' and a.dim_id = p_dim
     where ma.tenant_id = ul.t() and ma.tx_to is null and ma.valid @> p_date and lower(ma.value #>> '{}') = lower(p_name)
     having count(distinct ma.member_id) = 1)) $function$;

revoke all on function ul.member_by_name(p_dim integer, p_name text, p_date date) from public;

grant execute on function ul.member_by_name(p_dim integer, p_name text, p_date date) to public;

grant execute on function ul.member_by_name(p_dim integer, p_name text, p_date date) to app;

grant execute on function ul.member_by_name(p_dim integer, p_name text, p_date date) to ledger_owner;

CREATE OR REPLACE FUNCTION ul.structure_export(p_app integer, p_tree text, p_date date DEFAULT CURRENT_DATE, p_tx bigint DEFAULT NULL::bigint, p_labels text DEFAULT NULL::text)
 RETURNS TABLE(member text, parent text, depth integer, path text[], sort integer, label text)
 LANGUAGE sql
 STABLE
AS $function$
  with recursive lk as materialized (
    select l.from_member_id c, l.to_member_id p, coalesce(k.sort, 0) srt from ul.links_at(coalesce(p_date, current_date), p_tx) l
    left join ul.link k on k.tenant_id = ul.t() and k.link_id = l.link_id
    where l.link_type_id = ul.lt(p_app, p_tree)),
  w(id, par, depth, path, srt, ord) as (
    select r.p, null::int, 0, array[ul.member_code(r.p)], 0, array[lpad('0', 6, '0') || ul.member_code(r.p)]
    from (select distinct p from lk where p not in (select c from lk)) r
    union all
    select lk.c, w.id, w.depth + 1, w.path || ul.member_code(lk.c), lk.srt, w.ord || (lpad((lk.srt + 40000)::text, 6, '0') || ul.member_code(lk.c))
    from w join lk on lk.p = w.id where w.depth < 64)
  select ul.member_code(w.id), ul.member_code(w.par), w.depth, w.path, w.srt,
         case when p_labels is not null then ul.member_label(w.id, p_labels, coalesce(p_date, current_date)) end
  from w order by w.ord $function$;

revoke all on function ul.structure_export(p_app integer, p_tree text, p_date date, p_tx bigint, p_labels text) from public;

grant execute on function ul.structure_export(p_app integer, p_tree text, p_date date, p_tx bigint, p_labels text) to public;

grant execute on function ul.structure_export(p_app integer, p_tree text, p_date date, p_tx bigint, p_labels text) to app;

grant execute on function ul.structure_export(p_app integer, p_tree text, p_date date, p_tx bigint, p_labels text) to ledger_owner;

CREATE OR REPLACE FUNCTION ul.structure_import(p_app integer, p_tree text, p_date date, p_rows jsonb, p_title text, p_actor uuid, p_absent text DEFAULT 'keep'::text)
 RETURNS jsonb
 LANGUAGE plpgsql
AS $function$
declare v_lt int := ul.lt(p_app, p_tree); v_dim int; cs uuid; r record; v_child int; v_par int; v_now int; v_link bigint;
        moved text[] := '{}'; added text[] := '{}'; topped text[] := '{}'; ended text[] := '{}'; seen int[] := '{}'; v_new text[] := '{}';
begin
  if v_lt is null then raise exception 'no tree %', p_tree using errcode = 'UL422'; end if;
  if p_absent not in ('keep', 'end') then raise exception 'absent members are kept or ended' using errcode = 'UL422'; end if;
  select from_dim_id into v_dim from ul.link_type where tenant_id = ul.t() and link_type_id = v_lt;
  if jsonb_typeof(p_rows) <> 'array' or jsonb_array_length(p_rows) = 0 then raise exception 'a structure file has rows' using errcode = 'UL422'; end if;
  cs := ul.cs_open(p_app, 'structure', coalesce(nullif(btrim(p_title), ''), 'Import of ' || p_tree), p_date, p_actor);
  -- the names no member answers to are new members of the dimension
  v_new := array(select distinct x->>'member' from jsonb_array_elements(p_rows) x where ul.member_by_name(v_dim, x->>'member', p_date) is null);
  for r in select x->>'member' nm, nullif(x->>'parent', '') pn from jsonb_array_elements(p_rows) x loop
    v_child := ul.member_by_name(v_dim, r.nm, p_date);
    v_par := case when r.pn is null then null else ul.member_by_name(v_dim, r.pn, p_date) end;
    if r.pn is not null and v_par is null and not r.pn = any (v_new) then
      raise exception 'row %: parent % is not a member of the tree''s dimension and no row adds it', r.nm, r.pn using errcode = 'UL422'; end if;
    if v_child is null then
      perform ul.ci_stage(cs, 'member', 'add', jsonb_build_object('dim', (select code from ul.dim where tenant_id = ul.t() and dim_id = v_dim), 'code', r.nm),
                          '{"state": "proposed"}', 'import of ' || p_tree, p_actor);
      if r.pn is not null then
        begin
          perform ul.ci_stage(cs, 'link', 'add', jsonb_build_object('type', p_tree, 'from', r.nm, 'to', r.pn), '{}', 'import of ' || p_tree, p_actor);
        exception when sqlstate 'UL422' then
          raise exception 'row %: % takes a new member only in a change set that adds it first; this tree is under change control', r.nm, p_tree using errcode = 'UL422';
        end;
      end if;
      added := added || r.nm; continue;
    end if;
    seen := seen || v_child;
    select l.to_member_id, l.link_id into v_now, v_link from ul.links_at(p_date) l where l.link_type_id = v_lt and l.from_member_id = v_child limit 1;
    if v_par is null and r.pn is not null then
      raise exception 'row %: % under a member the same file adds is not supported yet; import the new member first', r.nm, r.pn using errcode = 'UL422'; end if;
    if v_par is not distinct from v_now then continue; end if;
    if v_par is null then
      perform ul.cs_end(cs, v_link); topped := topped || r.nm;
    else
      perform ul.cs_move(cs, p_tree, v_child, v_par); moved := moved || r.nm;
    end if;
  end loop;
  if p_absent = 'end' then
    for r in select l.link_id, l.from_member_id from ul.links_at(p_date) l where l.link_type_id = v_lt
             and l.from_member_id <> all (seen) and l.from_member_id <> all (array(select ul.member_by_name(v_dim, x->>'parent', p_date)
                                                                               from jsonb_array_elements(p_rows) x where x->>'parent' is not null)) loop
      perform ul.cs_end(cs, r.link_id); ended := ended || ul.member_code(r.from_member_id);
    end loop;
  end if;
  return jsonb_build_object('change_set', cs, 'changes', cardinality(moved) + cardinality(added) + cardinality(topped) + cardinality(ended),
                            'moved', to_jsonb(moved), 'added', to_jsonb(added), 'to_top', to_jsonb(topped), 'ended', to_jsonb(ended));
end $function$;

revoke all on function ul.structure_import(p_app integer, p_tree text, p_date date, p_rows jsonb, p_title text, p_actor uuid, p_absent text) from public;

grant execute on function ul.structure_import(p_app integer, p_tree text, p_date date, p_rows jsonb, p_title text, p_actor uuid, p_absent text) to public;

grant execute on function ul.structure_import(p_app integer, p_tree text, p_date date, p_rows jsonb, p_title text, p_actor uuid, p_absent text) to app;

grant execute on function ul.structure_import(p_app integer, p_tree text, p_date date, p_rows jsonb, p_title text, p_actor uuid, p_absent text) to ledger_owner;
