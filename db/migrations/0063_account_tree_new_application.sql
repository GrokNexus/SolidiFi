-- A new application's account tree (decision 238): a binding names the library's tree for its dimension
-- (ul.library_tree), set by ledger.create_application and ledger.link_dimension; ul.named_tree and ul.explore_tree read
-- it (ul.bound_tree) after a model's own tree, so a new application's totals add up and its parents are not typed.
-- Functions from the draft tool; the grant by hand.
set search_path = ul, public;
set check_function_bodies = off;   -- functions refer to each other; pg_dump loads them the same way
CREATE OR REPLACE FUNCTION ledger.create_application(p_code text, p_name text, p_dimensions text[], p_calendar text, p_currency text, p_model text, p_model_kind text DEFAULT 'plan'::text, p_scenario text DEFAULT 'Plan'::text, p_scenario_class text DEFAULT 'plan'::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'ul', 'pg_temp'
AS $function$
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
  if coalesce(btrim(p_scenario), '') = '' or p_scenario !~ '^[A-Za-z][A-Za-z0-9_]{0,40}$' then
    raise exception 'a new application starts with a scenario: give it a code of letters, digits or _ that starts with a letter'; end if;
  if p_scenario_class not in ('plan', 'forecast', 'actual') then raise exception 'a first scenario is a plan, forecast or actual scenario'; end if;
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
    -- with its tree: the library's hierarchy for the dimension, so totals add up in the new application
    insert into ul.app_dimension (tenant_id, application_id, dim_id, role, slot, primary_link_type_id)
    values (b.tenant_id, v_app, d.dim_id, d.role, case when d.role = 'custom' then v_slot end, ul.library_tree(d.dim_id));
  end loop;
  v_tx := (select max(tx) from ul.commit_log where tenant_id = b.tenant_id);
  v_model := (select coalesce(max(model_id), 0) + 1 from ul.model where tenant_id = b.tenant_id);
  insert into ul.model (tenant_id, model_id, application_id, code, kind, tx_from) values (b.tenant_id, v_model, v_app, p_model, p_model_kind, v_tx);
  insert into ul.model_dimension (tenant_id, model_id, application_id, dim_id, valid, tx_from)
  select b.tenant_id, v_model, v_app, ad.dim_id, '(,)', v_tx from ul.app_dimension ad where ad.tenant_id = b.tenant_id and ad.application_id = v_app;
  -- the first model takes typed values: every account of the application that no account sums up into in the tree it
  -- reads is an input there (nothing calculates in a new application yet), so Explore's cells can be typed into
  insert into ul.model_account (tenant_id, model_id, account_id, role, tx_from)
  select b.tenant_id, v_model, m.member_id, 'input', v_tx
  from ul.app_dimension ad join ul.member m on m.tenant_id = ad.tenant_id and m.dim_id = ad.dim_id
  where ad.tenant_id = b.tenant_id and ad.application_id = v_app and ad.role = 'account'
    and not exists (select 1 from ul.links_at_sets(current_date, null, '{}') l
                    where l.link_type_id = ul.explore_tree(v_app, ad.dim_id) and l.to_member_id = m.member_id);
  -- the first scenario, so Explore opens the new application (empty until data is loaded or typed)
  insert into ul.scenario (tenant_id, scenario_id, application_id, code, scenario_class, purpose)
  values (b.tenant_id, (select coalesce(max(scenario_id), 0) + 1 from ul.scenario where tenant_id = b.tenant_id), v_app, p_scenario, p_scenario_class, 'main');
  return ledger.library();
end $function$;

CREATE OR REPLACE FUNCTION ledger.link_dimension(p_application text, p_dimension text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'ul', 'pg_temp'
AS $function$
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
  update ul.app_dimension set primary_link_type_id = ul.library_tree(d.dim_id)   -- with its tree, as create_application binds
   where tenant_id = b.tenant_id and application_id = v_app and dim_id = d.dim_id;
  return ledger.library();
end $function$;

CREATE OR REPLACE FUNCTION ul.bound_tree(p_app integer, p_dim integer)
 RETURNS integer
 LANGUAGE plpgsql
 STABLE
AS $function$
begin
  return (select ad.primary_link_type_id from ul.app_dimension ad where ad.tenant_id = ul.t() and ad.application_id = p_app and ad.dim_id = p_dim);
end $function$;

revoke all on function ul.bound_tree(p_app integer, p_dim integer) from public;

grant execute on function ul.bound_tree(p_app integer, p_dim integer) to public;

grant execute on function ul.bound_tree(p_app integer, p_dim integer) to app;

grant execute on function ul.bound_tree(p_app integer, p_dim integer) to ledger_owner;

CREATE OR REPLACE FUNCTION ul.explore_tree(p_app integer, p_dim integer)
 RETURNS integer
 LANGUAGE sql
 STABLE
AS $function$
  select coalesce(
    (select md.link_type_id from ul.model_dimension md join ul.model m on m.tenant_id = md.tenant_id and m.model_id = md.model_id
     where md.tenant_id = ul.t() and m.application_id = p_app and md.dim_id = p_dim and md.tx_to is null and md.link_type_id is not null
     group by md.link_type_id order by count(*) desc, md.link_type_id limit 1),
    ul.bound_tree(p_app, p_dim),
    (select lt.link_type_id from ul.link_type lt where lt.tenant_id = ul.t() and lt.semantic = 'hierarchy' and lt.from_dim_id = p_dim
       and lt.to_dim_id = p_dim and (lt.application_id is null or lt.application_id = p_app)
     order by coalesce(lt.purpose, '') = 'statutory', lt.link_type_id limit 1)) $function$;

CREATE OR REPLACE FUNCTION ul.library_tree(p_dim integer)
 RETURNS integer
 LANGUAGE plpgsql
 STABLE
AS $function$
begin
  return (select lt.link_type_id from ul.link_type lt where lt.tenant_id = ul.t() and lt.semantic = 'hierarchy'
            and lt.from_dim_id = p_dim and lt.to_dim_id = p_dim
          order by lt.application_id is not null, coalesce(lt.purpose, '') = 'statutory', lt.link_type_id limit 1);
end $function$;

revoke all on function ul.library_tree(p_dim integer) from public;

grant execute on function ul.library_tree(p_dim integer) to public;

grant execute on function ul.library_tree(p_dim integer) to app;

grant execute on function ul.library_tree(p_dim integer) to ledger_owner;

CREATE OR REPLACE FUNCTION ul.named_tree(p_app integer, p_dim integer, p_model text, p_name text)
 RETURNS integer
 LANGUAGE plpgsql
 STABLE
AS $function$
declare v int; n int; names text;
begin
  if p_name is not null then
    select lt.link_type_id into v from ul.link_type lt where lt.tenant_id = ul.t() and lt.semantic = 'hierarchy' and lt.from_dim_id = p_dim
      and lt.to_dim_id = p_dim and (lt.application_id is null or lt.application_id = p_app or lt.link_type_id = ul.bound_tree(p_app, p_dim))
      and lt.code = p_name;
    if v is null then raise exception 'dimension % has no hierarchy %', (select code from ul.dim where tenant_id = ul.t() and dim_id = p_dim), p_name
      using errcode = 'UL422'; end if;
    return v;
  end if;
  if p_model is not null then
    select x.link_type_id into v from ul.model_dimension x join ul.model m on m.tenant_id = x.tenant_id and m.model_id = x.model_id
    where x.tenant_id = ul.t() and m.application_id = p_app and m.code = p_model and x.dim_id = p_dim and x.tx_to is null
      and x.valid @> current_date and x.link_type_id is not null;
    if v is not null then return v; end if;
  end if;
  v := ul.bound_tree(p_app, p_dim);   -- decision 238: the tree the application's binding names
  if v is not null then return v; end if;
  select min(lt.link_type_id), count(*), string_agg(lt.code, ', ' order by lt.code) into v, n, names from ul.link_type lt
  where lt.tenant_id = ul.t() and lt.semantic = 'hierarchy' and lt.from_dim_id = p_dim and lt.to_dim_id = p_dim
    and (lt.application_id is null or lt.application_id = p_app);
  if n > 1 then
    raise exception 'dimension % has % trees (%): name one in the grid, or on the model''s dimension',
      (select code from ul.dim where tenant_id = ul.t() and dim_id = p_dim), n, names using errcode = 'UL422'; end if;
  return v;
end $function$;
grant update (primary_link_type_id) on ul.app_dimension to ledger_owner;
