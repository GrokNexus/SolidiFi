-- Data entry in a new application (decision 238): ledger.create_application gives the first model every account of
-- the application that no account sums up into, as an input, so Explore's cells can be typed into; ledger.explore
-- looks for the model a measure is typed into inside the application it reads, not in another application that
-- binds the same Account dimension; ul.claim_shape_check refuses a claim under a dimension its measure does not carry
-- (decision 188, not allowed, for projected facts). Functions and the trigger from the draft tool.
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
    insert into ul.app_dimension (tenant_id, application_id, dim_id, role, slot)
    values (b.tenant_id, v_app, d.dim_id, d.role, case when d.role = 'custom' then v_slot end);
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

CREATE OR REPLACE FUNCTION ledger.explore(p_view jsonb DEFAULT '{}'::jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'ul', 'pg_temp'
 SET jit TO 'off'
AS $function$
declare b ul.login_binding := ul.bind_login(); t0 timestamptz := clock_timestamp();
  v_caller text := coalesce(nullif(current_setting('ul.clearance', true), ''), 'internal'); v_rank int;
  v_def jsonb; v_rows text[]; v_cols text[]; v_axes text[]; d text; rec record; i int;
  v_cut bigint; v_from text; v_to text; v_date date; v_pov jsonb := coalesce(p_view->'pov', '{}'); v_open jsonb := coalesce(p_view->'expanded', '{}');
  v_scens int[]; v_model int; v_hash bytea; v_view text; v_ctx bigint; v_last bigint; v_calc bool := false; v_hasdefs bool;
  v_days int[]; v_sql text; v_keyr text; v_keyc text; v_join text := ''; v_hide text[] := '{}'; v_n int; v_page int; v_sz int;
  v_sup text := coalesce(p_view->>'suppress', 'missing'); v_scope text := coalesce(current_setting('ul.entity_scope', true), 'all'); out jsonb; v_capped bool := false; v_nrows int; v_ncols int;
begin
  v_rank := ul.sensitivity_rank(v_caller);
  v_def := ul.explore_defaults(b.application_id);
  create temp table if not exists _xd (dim text, dim_id int, role text, col text, ord int, sens text) on commit drop;
  truncate _xd;
  insert into _xd select * from ul.explore_dims(b.application_id);
  insert into _xd values ('Period', null, 'period', 'period_id', 90, 'none'), ('Scenario', null, 'scenario', 'scenario_id', 91, 'none'),
                         ('Model', null, 'model', 'model_id', 92, 'none');
  v_rows := coalesce(array(select jsonb_array_elements_text(p_view->'rows')), array['Account']);
  v_cols := coalesce(array(select jsonb_array_elements_text(p_view->'columns')), array['Period']);
  if p_view->'rows' is null then v_rows := array['Account']; end if;
  if p_view->'columns' is null then v_cols := array['Period']; end if;
  v_axes := v_rows || v_cols;
  if exists (select 1 from unnest(v_axes) x where not exists (select 1 from _xd where _xd.dim = x)) then
    raise exception 'no dimension % in this application (dimensions: %)', (select x from unnest(v_axes) x where not exists (select 1 from _xd where _xd.dim = x) limit 1),
      (select string_agg(dim, ', ' order by ord) from _xd) using errcode = 'UL422'; end if;
  if (select count(distinct x) from unnest(v_axes) x) <> cardinality(v_axes) then
    raise exception 'a dimension is on rows or on columns, once' using errcode = 'UL422'; end if;
  if exists (select 1 from jsonb_object_keys(v_pov) k where not exists (select 1 from _xd where _xd.dim = k)) then
    raise exception 'no dimension % in this application', (select k from jsonb_object_keys(v_pov) k where not exists (select 1 from _xd where _xd.dim = k) limit 1)
      using errcode = 'UL422'; end if;
  v_from := coalesce(p_view->>'from', v_def->>'from'); v_to := coalesce(p_view->>'to', v_def->>'to', v_from);
  select ends into v_date from ul.period where tenant_id = b.tenant_id and grain = 'period' and label = v_to;
  if v_date is null or not exists (select 1 from ul.period where tenant_id = b.tenant_id and grain = 'period' and label = v_from) then
    raise exception 'from and to are months of the calendar (got % to %)', v_from, v_to using errcode = 'UL422'; end if;
  v_cut := coalesce((p_view->>'cut')::bigint, (select max(l.tx) from ul.commit_log l where l.tenant_id = b.tenant_id), 0);
  -- the months of the span, in order, and the quarters and years over them
  create temp table if not exists _xper (period_id int, label text, pos int, days int) on commit drop;
  truncate _xper;
  insert into _xper select p.period_id, p.label, (row_number() over (order by p.starts))::int, (p.ends - p.starts + 1)
  from ul.period p join ul.application a on a.tenant_id = p.tenant_id and a.calendar_id = p.calendar_id
  where a.tenant_id = b.tenant_id and a.application_id = b.application_id and p.grain = 'period'
    and p.starts >= (select starts from ul.period where tenant_id = b.tenant_id and grain = 'period' and label = v_from)
    and p.ends <= v_date;
  if not exists (select 1 from _xper) then raise exception 'from % is after to %', v_from, v_to using errcode = 'UL422'; end if;
  v_days := array(select days from _xper order by pos);
  -- the nodes: for every dimension, the top and the visible members of an axis, or the member the point of view names
  create temp table if not exists _xn (dim text, code text, parent text, depth int, ord int, is_leaf bool, has_children bool, expanded bool,
                                       is_top bool, visible bool, a int, b int) on commit drop;
  create temp table if not exists _xb (dim text, code text, mid int, w numeric) on commit drop;
  truncate _xn; truncate _xb;
  create temp table if not exists _xm (code text, parent text, depth int, ord int, is_leaf bool, has_children bool, expanded bool, is_top bool, visible bool,
                                       under int[], weights numeric[]) on commit drop;
  for rec in select * from _xd where role not in ('period', 'scenario', 'model') order by ord loop
    if rec.dim = any (v_axes) then
      truncate _xm;
      insert into _xm select * from ul.explore_members(b.application_id, rec.dim, coalesce(v_open->rec.dim, case when rec.role = 'account' then '"all"'::jsonb end), v_date, v_cut) m
        where m.visible;
      insert into _xn select rec.dim, m.code, m.parent, m.depth, m.ord, m.is_leaf, m.has_children, m.expanded, m.is_top, m.visible, null, null from _xm m;
      insert into _xb select rec.dim, m.code, u.mid, u.w from _xm m cross join lateral unnest(m.under, m.weights) u(mid, w);
      insert into _xb select rec.dim, n.code, -1, 1 from _xn n where n.dim = rec.dim and n.is_top;
    else
      -- in the point of view: the top (no filter), or the member named and every member under it
      insert into _xn select rec.dim, m.code, m.parent, m.depth, m.ord, m.is_leaf, m.has_children, false,
                             m.is_top or m.code = '*', false, null, null
        from ul.explore_members(b.application_id, rec.dim, '"all"', v_date, v_cut) m
        where m.code = coalesce(v_pov->>rec.dim, (select x.code from ul.explore_members(b.application_id, rec.dim, '[]', v_date, v_cut) x where x.is_top));
      if not exists (select 1 from _xn where dim = rec.dim) then
        raise exception '% is not a member of %', v_pov->>rec.dim, rec.dim using errcode = 'UL422'; end if;
      if not (select is_top from _xn where dim = rec.dim) then
        insert into _xb select rec.dim, m.code, u.mid, u.w
          from ul.explore_members(b.application_id, rec.dim, '"all"', v_date, v_cut) m cross join lateral unnest(m.under, m.weights) u(mid, w)
          where m.code = v_pov->>rec.dim;
      end if;
    end if;
  end loop;
  -- Period: the span on top, its quarters and years over whole months of it, the months
  declare v_top text := case when (select count(distinct p.fiscal_year) from ul.period p join _xper x on x.period_id = p.period_id) = 1
                                  and (select count(*) from _xper) = (select count(*) from ul.period p where p.tenant_id = b.tenant_id and p.grain = 'period'
                                       and p.fiscal_year = (select max(p2.fiscal_year) from ul.period p2 join _xper x on x.period_id = p2.period_id))
                             then (select p.label from ul.period p where p.tenant_id = b.tenant_id and p.grain = 'year'
                                   and p.fiscal_year = (select max(p2.fiscal_year) from ul.period p2 join _xper x on x.period_id = p2.period_id))
                             else v_from || ' to ' || v_to end;
          v_po jsonb := v_open->'Period';
  begin
    create temp table if not exists _xpn (code text, parent text, depth int, ord int, is_leaf bool, a int, b int) on commit drop;
    truncate _xpn;
    if (select count(*) from _xper) = 1 then v_top := v_from; end if;
    insert into _xpn values (v_top, null, 0, 0, (select count(*) from _xper) = 1, 1, (select max(pos) from _xper));
    insert into _xpn select q.label, v_top, 1, (row_number() over (order by q.starts))::int * 100, false, min(x.pos), max(x.pos)
      from ul.period q join ul.period p on p.tenant_id = q.tenant_id and p.calendar_id = q.calendar_id and p.grain = 'period' and p.starts between q.starts and q.ends
      join _xper x on x.period_id = p.period_id
      where q.tenant_id = b.tenant_id and q.grain = 'quarter' group by q.tenant_id, q.label, q.starts, q.ends
      having count(*) = (select count(*) from ul.period p2 where p2.tenant_id = q.tenant_id and p2.grain = 'period' and p2.starts between q.starts and q.ends);
    insert into _xpn select x.label, (select n.code from _xpn n where n.depth = 1 and x.pos between n.a and n.b), 2, 0, true, x.pos, x.pos from _xper x
      where x.label <> v_top;
    update _xpn n set depth = 1, parent = (select code from _xpn where depth = 0) where n.depth = 2 and n.parent is null;
    update _xpn n set ord = coalesce((select p.ord from _xpn p where p.code = n.parent and p.depth = 1), 0) + (select x.pos from _xper x where x.label = n.code) where n.is_leaf;
    if 'Period' = any (v_axes) then
      insert into _xn select 'Period', n.code, n.parent, n.depth, n.ord, n.is_leaf, not n.is_leaf, not n.is_leaf and (v_po is null or v_po #>> '{}' = 'all' or v_po ? n.code),
                             n.depth = 0, true, n.a, n.b
        from _xpn n
        where n.depth = 0 or (n.parent = v_top and (v_po is null or v_po #>> '{}' = 'all' or v_po ? v_top))
           or (n.depth = 2 and (v_po is null or v_po #>> '{}' = 'all' or v_po ? n.parent) and (v_po is null or v_po #>> '{}' = 'all' or v_po ? v_top));
    else
      insert into _xn select 'Period', n.code, n.parent, n.depth, n.ord, n.is_leaf, not n.is_leaf, false, n.depth = 0, false, n.a, n.b
        from _xpn n where n.code = coalesce(v_pov->>'Period', v_top);
      if not exists (select 1 from _xn where dim = 'Period') then
        raise exception 'period % is not a month, quarter or year of the span % to %', v_pov->>'Period', v_from, v_to using errcode = 'UL422'; end if;
    end if;
    insert into _xb select 'Period', n.code, x.period_id, 1 from _xn n join _xper x on x.pos between n.a and n.b where n.dim = 'Period';
  end;
  -- Scenario: one member in the point of view (the default's when none is named), or every planning scenario on an axis
  if 'Scenario' = any (v_axes) then
    insert into _xn select 'Scenario', s.code, null, 0, s.scenario_id, true, false, false, false, true, null, null
      from ul.scenario s where s.tenant_id = b.tenant_id and s.application_id = b.application_id and s.purpose = 'main';
  else
    insert into _xn select 'Scenario', s.code, null, 0, s.scenario_id, true, false, false, false, false, null, null
      from ul.scenario s where s.tenant_id = b.tenant_id and s.application_id = b.application_id and s.purpose = 'main'
        and s.code = coalesce(v_pov->>'Scenario', v_def->>'scenario');
    if not exists (select 1 from _xn where dim = 'Scenario') then
      if coalesce(v_pov->>'Scenario', v_def->>'scenario') is null then   -- decision 238: a new application before its first scenario
        raise exception 'this application has no scenarios yet, so Explore has nothing to open' using errcode = 'UL422'; end if;
      raise exception 'no scenario %', coalesce(v_pov->>'Scenario', v_def->>'scenario') using errcode = 'UL422'; end if;
  end if;
  insert into _xb select 'Scenario', n.code, s.scenario_id, 1 from _xn n join ul.scenario s on s.tenant_id = b.tenant_id and s.application_id = b.application_id and s.code = n.code
    where n.dim = 'Scenario';
  v_scens := array(select mid from _xb where dim = 'Scenario');
  -- Model: "*" reads each measure from its one source; a model reads its own numbers
  if 'Model' = any (v_axes) then
    insert into _xn select 'Model', m.code, null, 0, m.model_id, true, false, false, false, true, null, null
      from ul.model m where m.tenant_id = b.tenant_id and m.application_id = b.application_id
        and exists (select 1 from ul.model_account ma where ma.tenant_id = m.tenant_id and ma.model_id = m.model_id and ma.tx_to is null);
    insert into _xb select 'Model', n.code, m.model_id, 1 from _xn n join ul.model m on m.tenant_id = b.tenant_id and m.application_id = b.application_id and m.code = n.code
      where n.dim = 'Model';
  elsif coalesce(v_pov->>'Model', '*') <> '*' then
    select m.model_id into v_model from ul.model m where m.tenant_id = b.tenant_id and m.application_id = b.application_id and m.code = v_pov->>'Model';
    if v_model is null then raise exception 'no model %', v_pov->>'Model' using errcode = 'UL422'; end if;
    insert into _xn values ('Model', v_pov->>'Model', null, 0, v_model, true, false, false, false, false, null, null);
  else
    insert into _xn values ('Model', '*', null, 0, 0, true, false, false, true, false, null, null);
  end if;
  -- the measures: time balance, how each rolls up, its home model, the models it is typed into
  create temp table if not exists _xacc (account_id int, code text, tb text, skip text, op text, home int, home_role text, unit text) on commit drop;
  truncate _xacc;
  insert into _xacc
  select m.member_id, m.code, coalesce(ac.time_balance, 'flow'), ac.time_skip, coalesce(ul.member_prop(m.member_id, 'default_rollup', v_date), 'sum'),
         h.model_id, h.role, (select u.code from ul.unit u where u.tenant_id = m.tenant_id and u.unit_id = m.default_unit_id)
  from ul.member m join ul.dim d on d.tenant_id = m.tenant_id and d.dim_id = m.dim_id and d.application_id = b.application_id and d.role = 'account'
  left join ul.account_class ac on ac.tenant_id = m.tenant_id and ac.account_id = m.member_id and ac.tx_to is null and ac.valid @> v_date
  left join ul.explore_home(b.application_id, v_cut) h on h.account_id = m.member_id
  where m.tenant_id = b.tenant_id;
  create temp table if not exists _xsh (model_id int, account_id int, dim text) on commit drop;
  truncate _xsh;
  insert into _xsh select * from ul.explore_shape(b.application_id, v_cut);
  -- the slots the caller is not cleared for read blank (their money stays in the totals, marked hidden: decision 64)
  v_hide := array(select col from _xd where role in ('custom', 'counterparty') and ul.sensitivity_rank(sens) > v_rank);
  -- the facts. Every claim at or below the read's commit, read as the platform; a claim more sensitive than the caller
  -- only as at the newest approved snapshot of its scenario (decision 121)
  create temp table if not exists _xf (model_id int, account_id int, scenario_id int, period_id int, unit_id int, entity_id int, counterparty_id int,
    d1 int, d2 int, d3 int, d4 int, d5 int, d6 int, d7 int, d8 int, d9 int, d10 int, v numeric, how text, hid bool, pos int) on commit drop;
  truncate _xf;
  perform set_config('ul.clearance', 'restricted', true);
  v_sql := format($q$insert into _xf
    select c.model_id, c.account_id, c.scenario_id, c.period_id, c.unit_id, c.entity_id, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s,
           c.amount, case when c.kind in ('input', 'spread', 'driver', 'override') then 'input' else 'stored' end,
           ul.sensitivity_rank(c.sensitivity) > $5, x.pos
    from ul.claim c join _xper x on x.period_id = c.period_id
    where c.tenant_id = $1 and c.application_id = $2 and c.scenario_id = any ($3) and c.workspace_id is null and c.tx <= $4
      and (ul.sensitivity_rank(c.sensitivity) <= $5 or c.tx <= coalesce(ul.hidden_cut(c.scenario_id, $4), -1))
      and not exists (select 1 from ul.claim_retraction q where q.tenant_id = c.tenant_id and q.scenario_class = c.scenario_class
                      and q.fiscal_year = c.fiscal_year and q.claim_id = c.claim_id and q.tx <= $4)$q$,
    case when 'counterparty_id' = any (v_hide) then 'null' else 'c.counterparty_id' end,
    case when 'd1' = any (v_hide) then 'null' else 'c.d1' end, case when 'd2' = any (v_hide) then 'null' else 'c.d2' end,
    case when 'd3' = any (v_hide) then 'null' else 'c.d3' end, case when 'd4' = any (v_hide) then 'null' else 'c.d4' end,
    case when 'd5' = any (v_hide) then 'null' else 'c.d5' end, case when 'd6' = any (v_hide) then 'null' else 'c.d6' end,
    case when 'd7' = any (v_hide) then 'null' else 'c.d7' end, case when 'd8' = any (v_hide) then 'null' else 'c.d8' end,
    case when 'd9' = any (v_hide) then 'null' else 'c.d9' end, case when 'd10' = any (v_hide) then 'null' else 'c.d10' end);
  execute v_sql using b.tenant_id, b.application_id, v_scens, v_cut, v_rank;
  -- the calculation: the newest one at or below the read's commit, for the caller's view (decision 122: a caller not
  -- cleared for every dimension reads the calculation made for their clearance)
  v_hash := ul.calc_rules_hash(b.application_id, v_cut);
  v_hasdefs := exists (select 1 from ul.calc_definitions(b.application_id, v_cut));
  v_view := case when cardinality(v_hide) > 0 then v_caller end;
  foreach i in array v_scens loop
    exit when not v_hasdefs;
    select max(c.as_of_tx) into v_ctx from ul_cache.calc_cache c where c.tenant_id = b.tenant_id and c.scenario_id = i and c.rule_set_hash = v_hash
      and c.workspace_id is null and c.view_clearance is not distinct from v_view and c.as_of_tx <= v_cut;
    select greatest((select max(c.tx) from ul.claim c where c.tenant_id = b.tenant_id and c.scenario_id = i and c.tx <= v_cut and c.workspace_id is null),
                    (select max(q.tx) from ul.claim_retraction q join ul.claim c on c.tenant_id = q.tenant_id and c.scenario_class = q.scenario_class
                       and c.fiscal_year = q.fiscal_year and c.claim_id = q.claim_id where q.tenant_id = b.tenant_id and c.scenario_id = i and q.tx <= v_cut))
      into v_last;
    if v_last is not null and (v_ctx is null or v_ctx < v_last) then v_calc := true; end if;
    if v_ctx is null then
      -- nothing for these rules yet: show the newest calculation of any rules while the service works (marked calculating)
      select max(c.as_of_tx) into v_ctx from ul_cache.calc_cache c where c.tenant_id = b.tenant_id and c.scenario_id = i
        and c.workspace_id is null and c.view_clearance is not distinct from v_view and c.as_of_tx <= v_cut;
      if v_ctx is null then continue; end if;
      insert into _xf select c.model_id, c.account_id, c.scenario_id, c.period_id, c.unit_id, c.entity_id, c.counterparty_id,
             c.d1, c.d2, c.d3, c.d4, c.d5, c.d6, c.d7, c.d8, c.d9, c.d10, c.amount, c.how, false, x.pos
        from ul_cache.calc_cache c join _xper x on x.period_id = c.period_id
        where c.tenant_id = b.tenant_id and c.scenario_id = i and c.as_of_tx = v_ctx and c.workspace_id is null and c.view_clearance is not distinct from v_view
          and ul.scope_covers(v_scope, c.entity_id) and c.rule_set_hash = (select c2.rule_set_hash from ul_cache.calc_cache c2 where c2.tenant_id = b.tenant_id and c2.scenario_id = i and c2.as_of_tx = v_ctx
                                 and c2.workspace_id is null and c2.view_clearance is not distinct from v_view limit 1);
    else
      insert into _xf select c.model_id, c.account_id, c.scenario_id, c.period_id, c.unit_id, c.entity_id, c.counterparty_id,
             c.d1, c.d2, c.d3, c.d4, c.d5, c.d6, c.d7, c.d8, c.d9, c.d10, c.amount, c.how, false, x.pos
        from ul_cache.calc_cache c join _xper x on x.period_id = c.period_id
        where c.tenant_id = b.tenant_id and c.scenario_id = i and c.as_of_tx = v_ctx and c.rule_set_hash = v_hash and c.workspace_id is null
          and c.view_clearance is not distinct from v_view and ul.scope_covers(v_scope, c.entity_id);
    end if;
  end loop;
  perform set_config('ul.clearance', v_caller, true);
  -- one source per number: at "*" each measure from its home model; a named model, its own
  if v_model is not null then
    delete from _xf where model_id <> v_model;
  elsif not 'Model' = any (v_axes) then
    delete from _xf f using _xacc a where a.account_id = f.account_id and a.home is not null and f.model_id <> a.home;
  end if;
  -- time: the months under each period node folded by the measure's time balance (decision 134), per leaf cell
  create temp table if not exists _xt (model_id int, account_id int, scenario_id int, unit_id int, entity_id int, counterparty_id int,
    d1 int, d2 int, d3 int, d4 int, d5 int, d6 int, d7 int, d8 int, d9 int, d10 int, pnode text, v numeric, how text, hid bool) on commit drop;
  truncate _xt;
  insert into _xt
  select f.model_id, f.account_id, f.scenario_id, f.unit_id, f.entity_id, f.counterparty_id, f.d1, f.d2, f.d3, f.d4, f.d5, f.d6, f.d7, f.d8, f.d9, f.d10, n.code,
         case when coalesce(a.tb, 'flow') = 'flow' then sum(f.v)
              else ul.time_fold(a.tb, a.skip, array_agg(f.v order by f.pos), array_agg(f.pos order by f.pos), n.a, n.b, v_days) end,
         case when count(distinct f.how) = 1 then min(f.how) else 'mixed' end, bool_or(f.hid)
  from _xf f join _xn n on n.dim = 'Period' and f.pos between n.a and n.b left join _xacc a on a.account_id = f.account_id
  group by f.model_id, f.account_id, f.scenario_id, f.unit_id, f.entity_id, f.counterparty_id, f.d1, f.d2, f.d3, f.d4, f.d5, f.d6, f.d7, f.d8, f.d9, f.d10,
           n.code, n.a, n.b, a.tb, a.skip;
  -- every other dimension: one join to its bridge (axis dimensions and point-of-view members), then one grouping
  v_keyr := 'array[' || coalesce(array_to_string(array(select case x when 'Period' then 't.pnode' else format('b_%s.code', md5(x)) end
                                                       from unnest(v_rows) with ordinality u(x, o) order by o), ', '), '') || ']::text[]';
  v_keyc := 'array[' || coalesce(array_to_string(array(select case x when 'Period' then 't.pnode' else format('b_%s.code', md5(x)) end
                                                       from unnest(v_cols) with ordinality u(x, o) order by o), ', '), '') || ']::text[]';
  for rec in select x.dim, x.col from _xd x where x.dim <> 'Period' and (x.dim = any (v_axes) or exists (select 1 from _xb y where y.dim = x.dim)) loop
    v_join := v_join || format(' join _xb b_%1$s on b_%1$s.dim = %2$L and b_%1$s.mid = coalesce(t.%3$I, -1)', md5(rec.dim), rec.dim, rec.col);
  end loop;
  analyze _xt; analyze _xb;
  create temp table if not exists _xc (rk text[], ck text[], v numeric, n int, nu int, unit_id int, nacc int, acc int, how text, hid bool) on commit drop;
  truncate _xc;
  v_sql := format($q$insert into _xc
    select %1$s, %2$s,
           case when count(distinct t.unit_id) > 1 then null
                when bool_and(coalesce(a.op, 'sum') = 'sum') then ul.round_half_even(sum(t.v * %3$s), 0)
                when count(*) = 1 then max(t.v)
                when count(distinct t.account_id) = 1 and min(a.op) = 'avg' then ul.round_half_even(avg(t.v), 0)
                when count(distinct t.account_id) = 1 and min(a.op) = 'min' then min(t.v)
                when count(distinct t.account_id) = 1 and min(a.op) = 'max' then max(t.v) end,
           count(*), count(distinct t.unit_id), min(t.unit_id), count(distinct t.account_id), min(t.account_id),
           case when count(distinct t.how) = 1 then min(t.how) else 'mixed' end, bool_or(t.hid)
    from _xt t left join _xacc a on a.account_id = t.account_id %4$s
    group by 1, 2$q$, v_keyr, v_keyc,
    case when exists (select 1 from _xb where dim = 'Account') then format('b_%s.w', md5('Account')) else '1' end, v_join);
  execute v_sql;
  -- the axes: every combination of the visible members of the row dimensions (and of the columns), in tree order, each
  -- with the measure and model it names, the dimensions it stands below the top of (nt) and those it stands at a parent of (nl)
  create temp table if not exists _xr (axis text, i int, i0 int, codes text[], o text[], acc text, mdl text, scen text, nt text[], nl text[]) on commit drop;
  truncate _xr;
  insert into _xr values ('r', 0, 0, '{}', '{}', null, null, null, '{}', '{}'), ('c', 0, 0, '{}', '{}', null, null, null, '{}', '{}');
  foreach d in array v_rows || v_cols loop
    insert into _xr select x.axis, 0, 0, x.codes || n.code, x.o || lpad(n.ord::text, 9, '0'),
                           case when d = 'Account' then n.code else x.acc end, case when d = 'Model' then n.code else x.mdl end,
                           case when d = 'Scenario' then n.code else x.scen end,
                           x.nt || case when n.is_top then '{}'::text[] else array[d] end,
                           x.nl || case when n.is_leaf or d in ('Scenario', 'Model') then '{}'::text[] else array[d] end
      from _xr x join _xn n on n.dim = d and n.visible
      where x.axis = case when d = any (v_rows) then 'r' else 'c' end
        and cardinality(x.codes) = coalesce(array_position(v_rows, d), array_position(v_cols, d)) - 1;
    delete from _xr x where x.axis = case when d = any (v_rows) then 'r' else 'c' end
      and cardinality(x.codes) = coalesce(array_position(v_rows, d), array_position(v_cols, d)) - 1;
  end loop;
  update _xr x set i = z.i, i0 = z.i from (select axis, codes, (row_number() over (partition by axis order by o))::int i from _xr) z where z.axis = x.axis and z.codes = x.codes;
  select count(*) filter (where axis = 'r'), count(*) filter (where axis = 'c') into v_nrows, v_ncols from _xr;
  if v_nrows * v_ncols > 200000 then
    raise exception 'this view has % rows and % columns (% cells): open fewer members, or move a dimension to the point of view', v_nrows, v_ncols, v_nrows * v_ncols
      using errcode = 'UL422'; end if;
  -- decision 234: not applicable. For each measure node and model node, the dimensions no measure under it carries in
  -- the model it is read from
  declare v_pacc text := (select code from _xn where dim = 'Account' and not visible);
          v_pmdl text := (select code from _xn where dim = 'Model' and not visible);
          v_pscen text := (select code from _xn where dim = 'Scenario' and not visible);
          v_pnt text[] := array(select dim from _xn where not visible and not is_top);
          v_pnl text[] := array(select dim from _xn where not visible and not is_leaf and dim not in ('Scenario', 'Model'));
  begin
    create temp table if not exists _xna (acc text, mdl text, dims text[], role text, via text, unit text) on commit drop;
    truncate _xna;
    insert into _xna (acc, mdl)
    select distinct coalesce(r.acc, c.acc, v_pacc, '*'), coalesce(r.mdl, c.mdl, v_pmdl, '*')
    from (select distinct acc, mdl from _xr where axis = 'r') r cross join (select distinct acc, mdl from _xr where axis = 'c') c;
    update _xna an set dims = array(
      select xd.dim from _xd xd where xd.role in ('custom', 'counterparty')
        and exists (select 1 from _xacc a where a.home is not null
                    and (a.account_id in (select y.mid from _xb y where y.dim = 'Account' and y.code = an.acc) or not exists (select 1 from _xb y where y.dim = 'Account')))
        and not exists (
          select 1 from _xacc a
          where a.home is not null
            and (a.account_id in (select y.mid from _xb y where y.dim = 'Account' and y.code = an.acc) or not exists (select 1 from _xb y where y.dim = 'Account'))
            and not exists (select 1 from _xsh s where s.account_id = a.account_id and s.dim = xd.dim
                              and (s.model_id is null or s.model_id = case when an.mdl = '*' then a.home
                                                                        else (select m.model_id from ul.model m where m.tenant_id = b.tenant_id and m.application_id = b.application_id and m.code = an.mdl) end)))),
      -- the role the measure has in the model a typed value goes to: the named model, else the one it is typed into
      role = (select coalesce(ma.role, '') from _xacc a left join ul.model_account ma on ma.tenant_id = b.tenant_id and ma.account_id = a.account_id and ma.tx_to is null
                and ma.model_id = case when an.mdl = '*' then coalesce((select ma2.model_id from ul.model_account ma2 join ul.model m2 on m2.tenant_id = ma2.tenant_id
                                                                             and m2.model_id = ma2.model_id and m2.application_id = b.application_id
                                                                           where ma2.tenant_id = b.tenant_id
                                                                           and ma2.account_id = a.account_id and ma2.tx_to is null and ma2.role = 'input' order by ma2.model_id limit 1), a.home)
                                       else (select m.model_id from ul.model m where m.tenant_id = b.tenant_id and m.application_id = b.application_id and m.code = an.mdl) end
              where a.code = an.acc limit 1),
      via = (select cd.code from ul.calc_definitions(b.application_id, v_cut) cd cross join lateral jsonb_array_elements(cd.body->'compiled'->'moves') mv
             where cd.kind = 'model_contract' and mv->>'target' = an.acc
               and cd.body->'compiled'->>'target_model' = coalesce(nullif(an.mdl, '*'), (select m.code from ul.model m join _xacc a on a.home = m.model_id
                                                                                      where m.tenant_id = b.tenant_id and a.code = an.acc))
             order by cd.code limit 1),
      unit = (select a.unit from _xacc a where a.code = an.acc);
    -- each cell: its value and its one state (source, and when it can't be typed into, the first reason why)
    create temp table if not exists _xs (ri int, ci int, v numeric, acc text, st jsonb) on commit drop;
    truncate _xs;
    insert into _xs
    select rr.i0, cc.i0, case when q.na then null else z.v end, q.acc,
      case
        when q.na then '{"source": "n/a", "editable": false, "why": "not_in_shape"}'::jsonb
        else jsonb_strip_nulls(jsonb_build_object(
          'source', case when z.v is null then 'missing' when not q.leaf then 'total'
                         when z.how = 'input' then 'input' when z.how = 'contract' then 'received' when z.how in ('rule', 'override') then 'rule'
                         when z.how = 'stored' then 'stored' else 'total' end,
          'editable', q.leaf and coalesce(z.how, 'input') = 'input' and an.role = 'input' and not q.actual,
          'why', case when not q.leaf then 'not_at_write_grain' when z.how = 'contract' or an.role = 'receives' then 'received_by_contract'
                      when z.how in ('rule', 'override') or an.role = 'calc' then 'calculated' when coalesce(z.how, 'input') <> 'input' then 'not_typed'
                      when an.role is distinct from 'input' then 'not_an_input' when q.actual then 'actual_scenario' end,
          'via', case when z.how = 'contract' then an.via end,
          'unit', coalesce((select u.code from ul.unit u where u.tenant_id = b.tenant_id and u.unit_id = z.unit_id), an.unit),
          'hidden', case when z.hid then true end,
          'mixed_units', case when z.nu > 1 then true end))
      end
    from _xr rr cross join _xr cc
    cross join lateral (select coalesce(rr.acc, cc.acc, v_pacc, '*') acc, coalesce(rr.mdl, cc.mdl, v_pmdl, '*') mdl,
                               coalesce(rr.scen, cc.scen, v_pscen) scen) k
    join _xna an on an.acc = k.acc and an.mdl = k.mdl
    cross join lateral (select k.acc, coalesce(an.dims && (rr.nt || cc.nt || v_pnt), false) na,
                               k.acc <> '*' and (rr.nl || cc.nl || v_pnl) <@ coalesce(an.dims, '{}') leaf,
                               exists (select 1 from ul.scenario s where s.tenant_id = b.tenant_id and s.application_id = b.application_id
                                       and s.code = k.scen and s.scenario_class = 'actual') actual) q
    left join _xc z on z.rk = rr.codes and z.ck = cc.codes
    where rr.axis = 'r' and cc.axis = 'c';
  end;
  -- suppression: a row is shown when a cell in it holds a value, or says not applicable for a measure that has a value
  -- somewhere on the page (so the · beside a total shows where the measure doesn't apply)
  if v_sup <> 'none' then
    delete from _xr xr where xr.axis = 'r' and xr.i0 not in (
      select s.ri from _xs s where s.v is not null
      union
      select s.ri from _xs s where s.st->>'source' = 'n/a' and s.acc in (select s2.acc from _xs s2 where s2.v is not null));
  end if;
  update _xr x set i = z.i from (select axis, codes, (row_number() over (partition by axis order by o))::int i from _xr where axis = 'r') z
    where z.axis = x.axis and z.codes = x.codes and x.axis = 'r';
  v_page := greatest(coalesce((p_view->>'page')::int, 1), 1);
  v_sz := least(greatest(coalesce((p_view->>'page_size')::int, 500), 1), 1000);
  select count(*) into v_n from _xr where axis = 'r';
  create temp table if not exists _xdict (st jsonb, k int) on commit drop;
  truncate _xdict;
  insert into _xdict select q.st, (row_number() over (order by q.st::text))::int - 1 from (select distinct st from _xs) q;
  with pg as (select r.i, r.i0, r.codes from _xr r where r.axis = 'r' and r.i > (v_page - 1) * v_sz and r.i <= v_page * v_sz),
       cols as (select c.i, c.i0, c.codes from _xr c where c.axis = 'c'),
       cell as (select pg.i, cols.i j, s.v, d.k from pg cross join cols join _xs s on s.ri = pg.i0 and s.ci = cols.i0 join _xdict d on d.st = s.st)
  select jsonb_build_object(
    'application', (select a.code from ul.application a where a.tenant_id = b.tenant_id and a.application_id = b.application_id),
    'as_of_tx', v_cut, 'calculating', v_calc, 'from', v_from, 'to', v_to,
    'structure', jsonb_build_object('basis', 'as_of', 'date', v_date),
    'axes', jsonb_build_object('rows', to_jsonb(v_rows), 'columns', to_jsonb(v_cols)),
    'pov', (select jsonb_agg(jsonb_build_object('dim', x.dim, 'member', n.code, 'top', n.is_top) order by x.ord)
            from _xd x join _xn n on n.dim = x.dim and not n.visible where not x.dim = any (v_axes)),
    'rows', coalesce((select jsonb_agg(jsonb_build_object('key', (select jsonb_object_agg(v_rows[k], r.codes[k]) from generate_subscripts(r.codes, 1) k),
                                                          'nodes', (select jsonb_object_agg(v_rows[k], jsonb_build_object('depth', n.depth, 'leaf', n.is_leaf, 'children', n.has_children,
                                                                                            'expanded', n.expanded, 'top', n.is_top))
                                                                    from generate_subscripts(r.codes, 1) k join _xn n on n.dim = v_rows[k] and n.code = r.codes[k] and n.visible))
                                     order by r.i) from pg r), '[]'),
    'columns', coalesce((select jsonb_agg(jsonb_build_object('key', (select jsonb_object_agg(v_cols[k], c.codes[k]) from generate_subscripts(c.codes, 1) k),
                                                             'nodes', (select jsonb_object_agg(v_cols[k], jsonb_build_object('depth', n.depth, 'leaf', n.is_leaf, 'children', n.has_children,
                                                                                               'expanded', n.expanded, 'top', n.is_top))
                                                                       from generate_subscripts(c.codes, 1) k join _xn n on n.dim = v_cols[k] and n.code = c.codes[k] and n.visible))
                                        order by c.i) from cols c), '[]'),
    -- values as text in minor units (no float leaves the database); states as a dictionary and an index per cell
    'values', coalesce((select jsonb_agg(q.rw order by q.i) from (select cell.i, jsonb_agg(case when cell.v is null then 'null'::jsonb else to_jsonb(cell.v::text) end order by cell.j) rw
                                                                  from cell group by cell.i) q), '[]'),
    'cells', coalesce((select jsonb_agg(q.rw order by q.i) from (select cell.i, jsonb_agg(cell.k order by cell.j) rw from cell group by cell.i) q), '[]'),
    'states', coalesce((select jsonb_agg(d.st order by d.k) from _xdict d), '[]'),
    'units', coalesce((select jsonb_object_agg(u.code, jsonb_build_object('scale', u.scale, 'kind', u.kind)) from ul.unit u where u.tenant_id = b.tenant_id
                       and u.code in (select d.st->>'unit' from _xdict d)), '{}'),
    'total_rows', v_n, 'page', v_page, 'page_size', v_sz,
    'read_ms', floor(extract(epoch from clock_timestamp() - t0) * 1000)::int)
  into out;
  return out;
end $function$;
CREATE OR REPLACE FUNCTION ul.claim_shape_check()
 RETURNS trigger
 LANGUAGE plpgsql
AS $function$
declare bad record;
begin
  select a.code acc, d.code dim into bad
  from (select distinct tenant_id, application_id, account_id, d1, d2, d3, d4, d5, d6, d7, d8, d9, d10 from new_rows
        where scenario_class <> 'actual') n
  cross join lateral (values (1, n.d1), (2, n.d2), (3, n.d3), (4, n.d4), (5, n.d5), (6, n.d6), (7, n.d7), (8, n.d8), (9, n.d9), (10, n.d10)) x(slot, mid)
  join ul.dim d on d.tenant_id = n.tenant_id and d.application_id = n.application_id and d.slot = x.slot
  join ul.measure_qualifier q on q.tenant_id = n.tenant_id and q.measure_id = n.account_id and q.dim_id = d.dim_id
   and q.requirement = 'not_allowed' and q.tx_to is null
  join ul.member a on a.tenant_id = n.tenant_id and a.member_id = n.account_id
  where x.mid is not null
  limit 1;
  if found then
    raise exception '% does not carry %: enter it with % at its top (decision 188)', bad.acc, bad.dim, bad.dim
      using errcode = 'UL422', detail = jsonb_build_object('account', bad.acc, 'dimension', bad.dim)::text;
  end if;
  return null;
end $function$;

revoke all on function ul.claim_shape_check() from public;

grant execute on function ul.claim_shape_check() to public;

grant execute on function ul.claim_shape_check() to app;

grant execute on function ul.claim_shape_check() to ledger_owner;

CREATE TRIGGER claim_shape_check AFTER INSERT ON ul.claim REFERENCING NEW TABLE AS new_rows FOR EACH STATEMENT EXECUTE FUNCTION ul.claim_shape_check();
