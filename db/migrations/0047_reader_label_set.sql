-- Dimensions step DH2, decision 184: the reader's own label set (principal.label_set, ledger.set_label_set, read by
-- ledger.members and ledger.structure_export when no set is asked).
set search_path = ul, public;
alter table principal add column label_set text;
drop trigger principal_guard on principal;
create trigger principal_guard before update or delete on principal
  for each row execute function ul.only_columns('display_name', 'active', 'clearance', 'label_set');
grant update (label_set) on ul.principal to ledger_owner;
set search_path = ul, public;
set check_function_bodies = off;   -- functions refer to each other; pg_dump loads them the same way
CREATE OR REPLACE FUNCTION ledger.members(p_dim text, p_parent text DEFAULT NULL::text, p_search text DEFAULT NULL::text, p_hierarchy text DEFAULT NULL::text, p_labels text DEFAULT NULL::text, p_date date DEFAULT NULL::date)
 RETURNS TABLE(code text, parent text, has_children boolean, ord integer, label text)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'ul', 'pg_temp'
AS $function$
#variable_conflict use_column
declare b ul.login_binding := ul.bind_login(); v_dim int; v_sens text; v_lt int; v_date date := coalesce(p_date, current_date);
begin
  p_labels := coalesce(p_labels, ul.reader_label_set(b.principal_id));   -- decision 184: the reader's own set when none is asked
  select d.dim_id, d.sensitivity into v_dim, v_sens from ul.dim d where d.tenant_id = b.tenant_id and d.application_id = b.application_id and d.code = p_dim;
  if v_dim is null then raise exception 'no dimension %', p_dim; end if;
  if not ul.cleared(v_sens) then raise exception 'dimension % is % data; this caller may not list its members', p_dim, v_sens; end if;
  v_lt := ul.named_tree(b.application_id, v_dim, null, p_hierarchy);   -- decision 177
  return query
  with e as (select l.from_member_id child, l.to_member_id par, l.sort from ul.link l
             where l.tenant_id = b.tenant_id and l.link_type_id = v_lt and l.tx_to is null and l.change_set_id is null and l.valid @> v_date),
  m as (select mm.member_id, mm.code, (select ul.member_code(e.par) from e where e.child = mm.member_id limit 1) par,
               coalesce((select e.sort from e where e.child = mm.member_id limit 1), 0) srt,
               exists (select 1 from e where e.par = mm.member_id) kids
        from ul.member mm where mm.tenant_id = b.tenant_id and mm.dim_id = v_dim)
  select m.code, m.par, m.kids, (row_number() over (order by m.srt, m.code))::int,
         case when p_labels is not null then ul.member_label(m.member_id, p_labels, v_date) end
  from m
  where case when p_search is not null then position(lower(p_search) in lower(m.code)) > 0
                or exists (select 1 from ul.member_attr ma join ul.attr_definition a on a.tenant_id = ma.tenant_id and a.attr_id = ma.attr_id and a.role = 'label'
                           where ma.tenant_id = b.tenant_id and ma.member_id = m.member_id and ma.tx_to is null and ma.valid @> v_date
                             and position(lower(p_search) in lower(ma.value #>> '{}')) > 0)
             when p_parent is not null then m.par = p_parent else m.par is null end
  order by m.srt, m.code limit 500;
end $function$;

CREATE OR REPLACE FUNCTION ledger.set_label_set(p_set text)
 RETURNS text
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'ul', 'pg_temp'
AS $function$
declare b ul.login_binding := ul.bind_login();
begin
  if p_set is not null and not exists (select 1 from ul.attr_definition a join ul.dim d on d.tenant_id = a.tenant_id and d.dim_id = a.dim_id
                                       where a.tenant_id = b.tenant_id and d.application_id = b.application_id and a.code = p_set and a.role = 'label') then
    raise exception 'no label set % in this application', p_set using errcode = 'UL422'; end if;
  update ul.principal set label_set = p_set where tenant_id = b.tenant_id and principal_id = b.principal_id;
  return p_set;
end $function$;

alter function ledger.set_label_set(p_set text) owner to ledger_owner;

revoke all on function ledger.set_label_set(p_set text) from public;

grant execute on function ledger.set_label_set(p_set text) to ledger_login;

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
  return query select * from ul.structure_export(b.application_id, p_tree, p_date, p_tx, coalesce(p_labels, ul.reader_label_set(b.principal_id)));
end $function$;

CREATE OR REPLACE FUNCTION ul.reader_label_set(p_principal uuid)
 RETURNS text
 LANGUAGE sql
 STABLE
AS $function$
  select label_set from ul.principal where tenant_id = ul.t() and principal_id = p_principal $function$;

revoke all on function ul.reader_label_set(p_principal uuid) from public;

grant execute on function ul.reader_label_set(p_principal uuid) to public;

grant execute on function ul.reader_label_set(p_principal uuid) to app;

grant execute on function ul.reader_label_set(p_principal uuid) to ledger_owner;

drop trigger principal_guard on ul.principal;

CREATE TRIGGER principal_guard BEFORE DELETE OR UPDATE ON ul.principal FOR EACH ROW EXECUTE FUNCTION ul.only_columns('display_name', 'active', 'clearance', 'label_set');
