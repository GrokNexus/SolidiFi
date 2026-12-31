-- Master data step MD6, decision 224 (first part): master data reconciled with the numbers. ul.md_reconcile and
-- ledger.md_reconcile: members with no data for 18 months, data on a retired member and data on a member in no tree,
-- each with its fix as an operation.
set search_path = ul, public;
set check_function_bodies = off;   -- functions refer to each other; pg_dump loads them the same way
CREATE OR REPLACE FUNCTION ledger.md_reconcile(p_date date DEFAULT NULL::date)
 RETURNS TABLE(finding text, dimension text, member text, detail text, fix jsonb)
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'ul', 'pg_temp'
AS $function$
declare b ul.login_binding := ul.bind_login();
begin
  return query select * from ul.md_reconcile(b.application_id, coalesce(p_date, current_date)) r
               where ul.cleared((select sensitivity from ul.dim where tenant_id = b.tenant_id and application_id = b.application_id and code = r.dimension));
end $function$;

alter function ledger.md_reconcile(p_date date) owner to ledger_owner;

revoke all on function ledger.md_reconcile(p_date date) from public;

grant execute on function ledger.md_reconcile(p_date date) to ledger_login;

CREATE OR REPLACE FUNCTION ul.md_reconcile(p_app integer, p_date date DEFAULT CURRENT_DATE)
 RETURNS TABLE(finding text, dimension text, member text, detail text, fix jsonb)
 LANGUAGE plpgsql
 STABLE
AS $function$
declare d record; v_lo date := (p_date - interval '18 months')::date;
begin
  for d in select dm.dim_id, dm.code, dm.slot from ul.dim dm where dm.tenant_id = ul.t() and dm.application_id = p_app and dm.slot is not null order by dm.code loop
    return query execute format($q$
      with used as (select c.d%1$s mid, max(p.ends) last_end
                    from ul.claim c join ul.period p on p.tenant_id = c.tenant_id and p.period_id = c.period_id
                    where c.tenant_id = ul.t() and c.application_id = $1 and c.d%1$s is not null and c.workspace_id is null and p.ends <= $3
                    group by c.d%1$s),
      leafs as (select m.member_id, m.code from ul.member m where m.tenant_id = ul.t() and m.dim_id = $2
                  and not exists (select 1 from ul.links_at($3) l join ul.link_type lt on lt.tenant_id = ul.t() and lt.link_type_id = l.link_type_id
                                  and lt.semantic = 'hierarchy' and lt.from_dim_id = $2 where l.to_member_id = m.member_id)
                  and coalesce(ul.state_at(m.member_id, $3), 'active') = 'active')
      select 'no_data_18_months', $5, l.code,
             coalesce('last data in a period ending ' || u.last_end, 'no data ever'),
             jsonb_build_object('selector', 'member(' || l.code || ')', 'action', jsonb_build_object('retire', true))
      from leafs l left join used u on u.mid = l.member_id where u.last_end is null or u.last_end < $4
      union all
      select 'data_on_a_retired_member', $5, ul.member_code(c.d%1$s), 'claims in ' || min(p.label) || ' while retired',
             jsonb_build_object('selector', 'member(' || ul.member_code(c.d%1$s) || ')', 'action', 'reactivate it or move its data')
      from ul.claim c join ul.period p on p.tenant_id = c.tenant_id and p.period_id = c.period_id
      where c.tenant_id = ul.t() and c.application_id = $1 and c.d%1$s is not null and c.workspace_id is null and p.ends <= $3
        and ul.state_at(c.d%1$s, p.ends) = 'retired'
      group by c.d%1$s
      union all
      select 'data_under_unassigned', $5, m.code, 'claims on a member in no tree of its dimension',
             jsonb_build_object('selector', 'member(' || m.code || ')', 'action', jsonb_build_object('move_under', jsonb_build_object('parent', null, 'tree', null)))
      from ul.member m
      where m.tenant_id = ul.t() and m.dim_id = $2
        and exists (select 1 from ul.claim c where c.tenant_id = ul.t() and c.application_id = $1 and c.d%1$s = m.member_id and c.workspace_id is null)
        and exists (select 1 from ul.link_type lt where lt.tenant_id = ul.t() and lt.application_id = $1 and lt.semantic = 'hierarchy' and lt.from_dim_id = $2)
        and not exists (select 1 from ul.links_at($3) l join ul.link_type lt on lt.tenant_id = ul.t() and lt.link_type_id = l.link_type_id
                        and lt.semantic = 'hierarchy' and lt.from_dim_id = $2 where l.from_member_id = m.member_id or l.to_member_id = m.member_id)
      $q$, d.slot) using p_app, d.dim_id, p_date, v_lo, d.code;
  end loop;
end $function$;

revoke all on function ul.md_reconcile(p_app integer, p_date date) from public;

grant execute on function ul.md_reconcile(p_app integer, p_date date) to public;

grant execute on function ul.md_reconcile(p_app integer, p_date date) to app;

grant execute on function ul.md_reconcile(p_app integer, p_date date) to ledger_owner;
