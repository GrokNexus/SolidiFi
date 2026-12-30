-- Decision 184 (dimensions step DH2): members have labels. attr_definition.role 'label' marks a label set (name,
-- short name, a language, a source system); its dated values are unique within the set and dimension on any date
-- (ul.member_label_unique); ul.member_label reads one; ledger.members returns each member's label in the set asked
-- for, on a date, and searches every set. The column written by hand; the rest from a fresh build's definitions
-- (db/tools/migration_draft.py), checked by scripts/check_migrations.sh.
set search_path = ul, public;
alter table attr_definition add column role text check (role in ('label'));
set check_function_bodies = off;   -- functions refer to each other; pg_dump loads them the same way
drop function ledger.members(p_dim text, p_parent text, p_search text, p_hierarchy text);

CREATE OR REPLACE FUNCTION ledger.members(p_dim text, p_parent text DEFAULT NULL::text, p_search text DEFAULT NULL::text, p_hierarchy text DEFAULT NULL::text, p_labels text DEFAULT NULL::text, p_date date DEFAULT NULL::date)
 RETURNS TABLE(code text, parent text, has_children boolean, ord integer, label text)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'ul', 'pg_temp'
AS $function$
#variable_conflict use_column
declare b ul.login_binding := ul.bind_login(); v_dim int; v_sens text; v_lt int; v_date date := coalesce(p_date, current_date);
begin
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

alter function ledger.members(p_dim text, p_parent text, p_search text, p_hierarchy text, p_labels text, p_date date) owner to ledger_owner;

revoke all on function ledger.members(p_dim text, p_parent text, p_search text, p_hierarchy text, p_labels text, p_date date) from public;

grant execute on function ledger.members(p_dim text, p_parent text, p_search text, p_hierarchy text, p_labels text, p_date date) to ledger_login;

CREATE OR REPLACE FUNCTION ul.member_label(p_member integer, p_set text, p_date date DEFAULT CURRENT_DATE)
 RETURNS text
 LANGUAGE sql
 STABLE
AS $function$
  select ma.value #>> '{}' from ul.member_attr ma
  join ul.attr_definition a on a.tenant_id = ma.tenant_id and a.attr_id = ma.attr_id and a.role = 'label' and a.code = p_set
  where ma.tenant_id = ul.t() and ma.member_id = p_member and ma.tx_to is null and ma.valid @> p_date limit 1 $function$;

revoke all on function ul.member_label(p_member integer, p_set text, p_date date) from public;

grant execute on function ul.member_label(p_member integer, p_set text, p_date date) to public;

grant execute on function ul.member_label(p_member integer, p_set text, p_date date) to app;

grant execute on function ul.member_label(p_member integer, p_set text, p_date date) to ledger_owner;

CREATE OR REPLACE FUNCTION ul.member_label_unique()
 RETURNS trigger
 LANGUAGE plpgsql
AS $function$
declare bad record;
begin
  select n.member_id, o.member_id other, a.code set_code, n.value #>> '{}' lbl, lower(n.valid * o.valid) d into bad
  from new_rows n
  join ul.attr_definition a on a.tenant_id = n.tenant_id and a.attr_id = n.attr_id and a.role = 'label'
  join ul.member_attr o on o.tenant_id = n.tenant_id and o.attr_id = n.attr_id and o.member_id <> n.member_id and o.tx_to is null
    and lower(o.value #>> '{}') = lower(n.value #>> '{}') and o.valid && n.valid
  where n.tx_to is null
  limit 1;
  if bad.member_id is not null then
    raise exception 'the label "%" in set % is %''s already on % (decision 184): a label names one member of its dimension on a date',
      bad.lbl, bad.set_code, ul.member_code(bad.other), coalesce(bad.d::text, 'every date') using errcode = 'UL422'; end if;
  return null;
end $function$;

revoke all on function ul.member_label_unique() from public;

grant execute on function ul.member_label_unique() to public;

grant execute on function ul.member_label_unique() to app;

grant execute on function ul.member_label_unique() to ledger_owner;

CREATE TRIGGER member_label_unique AFTER INSERT ON ul.member_attr REFERENCING NEW TABLE AS new_rows FOR EACH STATEMENT EXECUTE FUNCTION ul.member_label_unique();

CREATE INDEX member_attr_label ON ul.member_attr USING btree (tenant_id, attr_id, lower((value #>> '{}'::text[]))) WHERE (tx_to IS NULL);
