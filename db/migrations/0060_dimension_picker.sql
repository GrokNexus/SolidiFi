-- Shared dimensions, the dimension picker (decision 238): ledger.create_application, an administrator creates an
-- application and picks its dimensions from the organisation's library, for POST /v1/applications.
set search_path = ul, public;
set check_function_bodies = off;

-- Decision 238 (shared dimensions, the dimension picker): an administrator creates an application and picks its
-- dimensions from the organisation's library in one call. The entity, account, flow and origin dimensions every claim
-- needs are bound whatever is picked; each picked custom dimension takes the next claim column (d1, d2, ...). The new
-- application takes the signed-in application's calendar and reporting currency. Before go-live only: once the tenant
-- is live, an application comes through an approved change set (decision 198), which the catalogue guard enforces.
create function ledger.create_application(p_code text, p_name text, p_dimensions text[]) returns jsonb
language plpgsql security definer set search_path = pg_catalog, ul, pg_temp as $$
declare b ul.login_binding := ul.bind_login(); a ul.application; v_app int; v_slot smallint := 0; d record;
begin
  if not b.may_approve then raise exception 'only an administrator creates an application'; end if;
  if p_code is null or p_code !~ '^[a-z][a-z0-9_]{1,30}$' then
    raise exception 'an application code is 2 to 31 lower-case letters, digits or _ and starts with a letter'; end if;
  if coalesce(btrim(p_name), '') = '' then raise exception 'an application needs a name'; end if;
  if exists (select 1 from ul.application where tenant_id = b.tenant_id and code = p_code) then
    raise exception 'the organisation already has an application coded %', p_code; end if;
  if exists (select 1 from unnest(p_dimensions) c where not exists (select 1 from ul.dim_def where tenant_id = b.tenant_id and code = c)) then
    raise exception 'the library has no dimension coded %',
      (select c from unnest(p_dimensions) c where not exists (select 1 from ul.dim_def where tenant_id = b.tenant_id and code = c) limit 1); end if;
  select * into a from ul.application where tenant_id = b.tenant_id and application_id = b.application_id;
  v_app := (select max(application_id) + 1 from ul.application where tenant_id = b.tenant_id);
  insert into ul.application (tenant_id, application_id, code, name, calendar_id, reporting_unit_id)
  values (b.tenant_id, v_app, p_code, btrim(p_name), a.calendar_id, a.reporting_unit_id);
  for d in select dd.dim_id, dd.code, dd.role from ul.dim_def dd
           where dd.tenant_id = b.tenant_id and dd.owner_application_id is null and ul.cleared(dd.sensitivity)
             and (dd.code = any (p_dimensions)
                  or (dd.role in ('entity','account','flow','origin')
                      and dd.dim_id = (select min(x.dim_id) from ul.dim_def x where x.tenant_id = b.tenant_id and x.role = dd.role and x.owner_application_id is null)))
           order by array_position(p_dimensions, dd.code) nulls first, dd.dim_id loop
    if d.role = 'custom' then v_slot := v_slot + 1; end if;
    insert into ul.app_dimension (tenant_id, application_id, dim_id, role, slot)
    values (b.tenant_id, v_app, d.dim_id, d.role, case when d.role = 'custom' then v_slot end);
  end loop;
  return ledger.library();
end $$;

alter function ledger.create_application(p_code text, p_name text, p_dimensions text[]) owner to ledger_owner;
revoke all on function ledger.create_application(p_code text, p_name text, p_dimensions text[]) from public;
grant execute on function ledger.create_application(p_code text, p_name text, p_dimensions text[]) to ledger_login;
grant insert on ul.app_dimension to ledger_owner;
