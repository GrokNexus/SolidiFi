-- Master data step MD4, decision 219 (first part): match before add. ul.norm_name, ul.norm_code, ul.match_candidates and
-- ledger.match_candidates: candidates by a source key, a normalised name and the code's pattern.
set search_path = ul, public;
set check_function_bodies = off;   -- functions refer to each other; pg_dump loads them the same way
CREATE OR REPLACE FUNCTION ledger.match_candidates(p_dim text, p_code text DEFAULT NULL::text, p_name text DEFAULT NULL::text, p_system text DEFAULT NULL::text, p_key text DEFAULT NULL::text, p_date date DEFAULT NULL::date)
 RETURNS TABLE(member text, label text, score integer, reasons text[])
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'ul', 'pg_temp'
AS $function$
declare b ul.login_binding := ul.bind_login(); v_sens text;
begin
  select d.sensitivity into v_sens from ul.dim d where d.tenant_id = b.tenant_id and d.application_id = b.application_id and d.code = p_dim;
  if v_sens is null then raise exception 'no dimension %', p_dim using errcode = 'UL404'; end if;
  if not ul.cleared(v_sens) then raise exception 'dimension % is of % data; this caller may not read it', p_dim, v_sens using errcode = 'UL403'; end if;
  return query select * from ul.match_candidates(b.application_id, p_dim, p_code, p_name, p_system, p_key, coalesce(p_date, current_date));
end $function$;

alter function ledger.match_candidates(p_dim text, p_code text, p_name text, p_system text, p_key text, p_date date) owner to ledger_owner;

revoke all on function ledger.match_candidates(p_dim text, p_code text, p_name text, p_system text, p_key text, p_date date) from public;

grant execute on function ledger.match_candidates(p_dim text, p_code text, p_name text, p_system text, p_key text, p_date date) to ledger_login;

CREATE OR REPLACE FUNCTION ul.match_candidates(p_app integer, p_dim text, p_code text, p_name text, p_system text DEFAULT NULL::text, p_key text DEFAULT NULL::text, p_date date DEFAULT CURRENT_DATE)
 RETURNS TABLE(member text, label text, score integer, reasons text[])
 LANGUAGE sql
 STABLE
AS $function$
  with d as (select dim_id from ul.dim where tenant_id = ul.t() and application_id = p_app and code = p_dim),
  hit as (
    select ul.member_by_source((select system_id from ul.external_system where tenant_id = ul.t() and code = p_system), (select dim_id from d), p_key, p_date) mid,
           100 sc, 'source key' why
    where p_system is not null and p_key is not null
    union all
    select ma.member_id, 90, 'same name, normalised' from ul.member_attr ma
    join ul.attr_definition a on a.tenant_id = ma.tenant_id and a.attr_id = ma.attr_id and a.role = 'label' and a.dim_id = (select dim_id from d)
    where ma.tenant_id = ul.t() and ma.tx_to is null and ma.model_id is null and ma.valid @> p_date and p_name is not null
      and ul.norm_name(ma.value #>> '{}') = ul.norm_name(p_name)
    union all
    select m.member_id, 70, 'code pattern' from ul.member m
    where m.tenant_id = ul.t() and m.dim_id = (select dim_id from d) and p_code is not null and ul.norm_code(m.code) = ul.norm_code(p_code)
      and m.code <> p_code)
  select ul.member_code(h.mid), (select ma.value #>> '{}' from ul.member_attr ma join ul.attr_definition a on a.tenant_id = ma.tenant_id and a.attr_id = ma.attr_id
                                 and a.role = 'label' and a.source_system_id is null
                                 where ma.tenant_id = ul.t() and ma.member_id = h.mid and ma.tx_to is null and ma.valid @> p_date order by a.code limit 1),
         max(h.sc), array_agg(distinct h.why order by h.why)
  from hit h where h.mid is not null group by h.mid order by 3 desc, 1 $function$;

revoke all on function ul.match_candidates(p_app integer, p_dim text, p_code text, p_name text, p_system text, p_key text, p_date date) from public;

grant execute on function ul.match_candidates(p_app integer, p_dim text, p_code text, p_name text, p_system text, p_key text, p_date date) to public;

grant execute on function ul.match_candidates(p_app integer, p_dim text, p_code text, p_name text, p_system text, p_key text, p_date date) to app;

grant execute on function ul.match_candidates(p_app integer, p_dim text, p_code text, p_name text, p_system text, p_key text, p_date date) to ledger_owner;

CREATE OR REPLACE FUNCTION ul.norm_code(p_code text)
 RETURNS text
 LANGUAGE sql
 IMMUTABLE
AS $function$
  select regexp_replace(regexp_replace(lower(coalesce(p_code, '')), '[^[:alnum:]]+', '', 'g'), '(^|[^0-9])0+([0-9])', '\1\2', 'g') $function$;

revoke all on function ul.norm_code(p_code text) from public;

grant execute on function ul.norm_code(p_code text) to public;

grant execute on function ul.norm_code(p_code text) to app;

grant execute on function ul.norm_code(p_code text) to ledger_owner;

CREATE OR REPLACE FUNCTION ul.norm_name(p_text text)
 RETURNS text
 LANGUAGE sql
 IMMUTABLE
AS $function$
  select btrim(regexp_replace(regexp_replace(lower(replace(coalesce(p_text, ''), '&', ' and ')), '[^[:alnum:]]+', ' ', 'g'), '\s+', ' ', 'g')) $function$;

revoke all on function ul.norm_name(p_text text) from public;

grant execute on function ul.norm_name(p_text text) to public;

grant execute on function ul.norm_name(p_text text) to app;

grant execute on function ul.norm_name(p_text text) to ledger_owner;
