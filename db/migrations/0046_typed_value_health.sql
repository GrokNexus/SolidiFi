-- Master data step MD0, decision 214: the health finding for a typed value that disagrees with its tree
-- (ul.health_typed_values, read by ledger.catalogue_health).
set search_path = ul, public;
set check_function_bodies = off;   -- functions refer to each other; pg_dump loads them the same way
CREATE OR REPLACE FUNCTION ledger.catalogue_health()
 RETURNS SETOF jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'ul', 'pg_temp'
AS $function$
declare b ul.login_binding := ul.bind_login();
begin
  return query select to_jsonb(x) from ul.catalogue_health(b.application_id) x
               union all select to_jsonb(y) from ul.health_typed_values(b.application_id, current_date) y;   -- decision 214
end $function$;

CREATE OR REPLACE FUNCTION ul.health_typed_values(p_app integer, p_date date DEFAULT CURRENT_DATE)
 RETURNS TABLE(severity text, finding text, kind text, object text, detail text, fix text)
 LANGUAGE sql
 STABLE
AS $function$
  select 'warning', 'typed_value_disagrees_with_tree', 'member', d.code || ' ' || m.code,
         format('%s is typed %s here; its parent %s in %s has %s', a.code, v.value #>> '{}', ul.member_code(l.to_member_id), a.inherit_tree, pv.value #>> '{}'),
         'clear it to inherited, or keep it as a known exception'
  from ul.attr_definition a join ul.dim d on d.tenant_id = a.tenant_id and d.dim_id = a.dim_id and d.application_id = p_app
  join ul.member_attr v on v.tenant_id = a.tenant_id and v.attr_id = a.attr_id and v.tx_to is null and v.model_id is null and v.valid @> p_date
   and v.origin = 'typed'
  join ul.member m on m.tenant_id = v.tenant_id and m.member_id = v.member_id
  join ul.links_at(p_date) l on l.link_type_id = ul.lt(p_app, a.inherit_tree) and l.from_member_id = v.member_id
  join ul.member_attr pv on pv.tenant_id = a.tenant_id and pv.attr_id = a.attr_id and pv.member_id = l.to_member_id and pv.tx_to is null
   and pv.model_id is null and pv.valid @> p_date and pv.origin in ('typed', 'inherited')
  where a.tenant_id = ul.t() and a.source = 'inherit' and pv.value is distinct from v.value
  order by 4 $function$;

revoke all on function ul.health_typed_values(p_app integer, p_date date) from public;

grant execute on function ul.health_typed_values(p_app integer, p_date date) to public;

grant execute on function ul.health_typed_values(p_app integer, p_date date) to app;

grant execute on function ul.health_typed_values(p_app integer, p_date date) to ledger_owner;
