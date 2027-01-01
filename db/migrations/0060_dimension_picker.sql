-- Shared dimensions, creating an application from the Library (decision 238): ledger.create_application (calendar,
-- currency, first model and library dimensions, by an administrator), ledger.create_dimension and ledger.link_dimension
-- for POST /v1/applications, /v1/library/dimensions and /v1/library/links; ledger.library now also lists each
-- application's calendar, currency and models, and the calendars and currencies to pick from.
set search_path = ul, public;
set check_function_bodies = off;

create or replace function ledger.library() returns jsonb
language plpgsql security definer set search_path = pg_catalog, ul, pg_temp as $$
declare b ul.login_binding := ul.bind_login();
begin
  return jsonb_build_object(
    'application', (select a.code from ul.application a where a.tenant_id = b.tenant_id and a.application_id = b.application_id),
    'applications', coalesce((select jsonb_agg(jsonb_build_object('code', a.code, 'name', a.name, 'calendar', c.code, 'currency', u.code,
                                'models', coalesce((select jsonb_agg(jsonb_build_object('code', m.code, 'kind', m.kind) order by m.code)
                                                    from ul.model m where m.tenant_id = a.tenant_id and m.application_id = a.application_id), '[]'))
                                order by a.code)
                              from ul.application a join ul.calendar c on c.tenant_id = a.tenant_id and c.calendar_id = a.calendar_id
                              join ul.unit u on u.tenant_id = a.tenant_id and u.unit_id = a.reporting_unit_id
                              where a.tenant_id = b.tenant_id), '[]'),
    'calendars', coalesce((select jsonb_agg(jsonb_build_object('code', c.code, 'pattern', c.pattern, 'fy_start_month', c.fy_start_month) order by c.code)
                           from ul.calendar c where c.tenant_id = b.tenant_id), '[]'),
    'currencies', coalesce((select jsonb_agg(u.code order by u.code) from ul.unit u where u.tenant_id = b.tenant_id and u.kind = 'currency'), '[]'),
    'dimensions', coalesce((select jsonb_agg(x order by x->>'code') from jsonb_array_elements(ul.library_dimensions()) x
                            join ul.dim_def d on d.tenant_id = b.tenant_id and d.code = x->>'code'
                            where ul.cleared(d.sensitivity)), '[]'));
end $$;

-- Decision 238 (shared dimensions, creating an application from the Library): an administrator creates an application
-- with its calendar, reporting currency, first model and dimensions picked from the organisation's library, in one call.
-- The entity, account, flow and origin dimensions every claim needs are bound whatever is picked; each picked custom
-- dimension takes the next claim column (d1, d2, ...); the first model carries every bound dimension. An administrator
-- also adds a dimension to the library and links a library dimension to an application. Before go-live only: once the
-- tenant is live, these come through an approved change set (decision 198), which the catalogue guard enforces.
create function ledger.create_application(p_code text, p_name text, p_dimensions text[], p_calendar text, p_currency text,
                                          p_model text, p_model_kind text default 'plan') returns jsonb
language plpgsql security definer set search_path = pg_catalog, ul, pg_temp as $$
declare b ul.login_binding := ul.bind_login(); v_app int; v_cal int; v_cur smallint; v_model int; v_slot smallint := 0;
        v_tx bigint; d record;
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
  select calendar_id into v_cal from ul.calendar where tenant_id = b.tenant_id and code = p_calendar;
  if v_cal is null then raise exception 'the organisation has no calendar coded %', p_calendar; end if;
  select unit_id into v_cur from ul.unit where tenant_id = b.tenant_id and code = p_currency and kind = 'currency';
  if v_cur is null then raise exception 'the organisation has no currency coded %', p_currency; end if;
  if coalesce(btrim(p_model), '') = '' or p_model !~ '^[A-Za-z][A-Za-z0-9_]{0,40}$' then
    raise exception 'a new application starts with a model: give it a code of letters, digits or _ that starts with a letter'; end if;
  if p_model_kind not in ('plan', 'close', 'report') then raise exception 'a model is a plan, close or report model'; end if;
  v_app := (select max(application_id) + 1 from ul.application where tenant_id = b.tenant_id);
  insert into ul.application (tenant_id, application_id, code, name, calendar_id, reporting_unit_id)
  values (b.tenant_id, v_app, p_code, btrim(p_name), v_cal, v_cur);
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
  v_tx := (select max(tx) from ul.commit_log where tenant_id = b.tenant_id);
  v_model := (select coalesce(max(model_id), 0) + 1 from ul.model where tenant_id = b.tenant_id);
  insert into ul.model (tenant_id, model_id, application_id, code, kind, tx_from) values (b.tenant_id, v_model, v_app, p_model, p_model_kind, v_tx);
  insert into ul.model_dimension (tenant_id, model_id, application_id, dim_id, valid, tx_from)
  select b.tenant_id, v_model, v_app, ad.dim_id, '(,)', v_tx from ul.app_dimension ad where ad.tenant_id = b.tenant_id and ad.application_id = v_app;
  return ledger.library();
end $$;

create function ledger.create_dimension(p_code text) returns jsonb
language plpgsql security definer set search_path = pg_catalog, ul, pg_temp as $$
declare b ul.login_binding := ul.bind_login();
begin
  if not b.may_approve then raise exception 'only an administrator adds a dimension to the library'; end if;
  if p_code is null or p_code !~ '^[A-Za-z][A-Za-z0-9_]{0,40}$' then
    raise exception 'a dimension code is letters, digits or _ and starts with a letter'; end if;
  perform ul.library_dimension(p_code, 'custom');
  return ledger.library();
end $$;

create function ledger.link_dimension(p_application text, p_dimension text) returns jsonb
language plpgsql security definer set search_path = pg_catalog, ul, pg_temp as $$
declare b ul.login_binding := ul.bind_login(); v_app int; d ul.dim_def; v_slot smallint;
begin
  if not b.may_approve then raise exception 'only an administrator links a dimension to an application'; end if;
  select application_id into v_app from ul.application where tenant_id = b.tenant_id and code = p_application;
  if v_app is null then raise exception 'the organisation has no application coded %', p_application; end if;
  select * into d from ul.dim_def where tenant_id = b.tenant_id and code = p_dimension;
  if not found then raise exception 'the library has no dimension coded %', p_dimension; end if;
  if d.role = 'custom' then
    v_slot := (select min(s) from generate_series(1, 10) s
               where not exists (select 1 from ul.app_dimension x where x.tenant_id = b.tenant_id and x.application_id = v_app and x.slot = s));
    if v_slot is null then raise exception 'application % has no free claim column left (10 in use)', p_application; end if;
  end if;
  perform ul.bind_dimension(v_app, p_dimension, v_slot);
  return ledger.library();
end $$;

alter function ledger.create_application(p_code text, p_name text, p_dimensions text[], p_calendar text, p_currency text, p_model text, p_model_kind text) owner to ledger_owner;
revoke all on function ledger.create_application(p_code text, p_name text, p_dimensions text[], p_calendar text, p_currency text, p_model text, p_model_kind text) from public;
grant execute on function ledger.create_application(p_code text, p_name text, p_dimensions text[], p_calendar text, p_currency text, p_model text, p_model_kind text) to ledger_login;
alter function ledger.create_dimension(p_code text) owner to ledger_owner;
revoke all on function ledger.create_dimension(p_code text) from public;
grant execute on function ledger.create_dimension(p_code text) to ledger_login;
alter function ledger.link_dimension(p_application text, p_dimension text) owner to ledger_owner;
revoke all on function ledger.link_dimension(p_application text, p_dimension text) from public;
grant execute on function ledger.link_dimension(p_application text, p_dimension text) to ledger_login;
grant insert on ul.app_dimension, ul.dim_def to ledger_owner;
