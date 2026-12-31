-- Phase G1 (decisions 232 to 236): Explore reads the whole application on one grid (ledger.explore, ledger.explore_catalogue
-- and the ul.explore_* helpers), ledger.application names the signed-in application, and a save with no grid (Explore)
-- names the model each cell is typed into (ledger.submit_grid, ledger.submit_form).
set search_path = ul, public;
set check_function_bodies = off;   -- functions refer to each other; pg_dump loads them the same way
CREATE OR REPLACE FUNCTION ledger.application()
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'ul', 'pg_temp'
AS $function$
declare b ul.login_binding := ul.bind_login();
begin
  return (select jsonb_build_object('code', a.code, 'name', a.name) from ul.application a where a.tenant_id = b.tenant_id and a.application_id = b.application_id);
end $function$;

alter function ledger.application() owner to ledger_owner;

revoke all on function ledger.application() from public;

grant execute on function ledger.application() to ledger_login;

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
                and ma.model_id = case when an.mdl = '*' then coalesce((select ma2.model_id from ul.model_account ma2 where ma2.tenant_id = b.tenant_id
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

alter function ledger.explore(p_view jsonb) owner to ledger_owner;

revoke all on function ledger.explore(p_view jsonb) from public;

grant execute on function ledger.explore(p_view jsonb) to ledger_login;

CREATE OR REPLACE FUNCTION ledger.explore_catalogue()
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'ul', 'pg_temp'
 SET jit TO 'off'
AS $function$
declare b ul.login_binding := ul.bind_login(); v_def jsonb := ul.explore_defaults(b.application_id); v_dims jsonb := '[]'; r record; v_m jsonb;
begin
  for r in select * from ul.explore_dims(b.application_id) loop
    select jsonb_agg(jsonb_build_object('code', x.code, 'parent', x.parent, 'depth', x.depth, 'leaf', x.is_leaf) order by x.ord) into v_m
    from (select * from ul.explore_members(b.application_id, r.dim, '"all"', current_date, null) limit 2000) x;
    v_dims := v_dims || jsonb_build_array(jsonb_build_object('dim', r.dim, 'role', r.role, 'kind', 'members', 'sensitivity', r.sensitivity,
      'top', v_m->0->>'code', 'members', coalesce(v_m, '[]')));
  end loop;
  v_dims := v_dims || jsonb_build_array(
    jsonb_build_object('dim', 'Period', 'role', 'period', 'kind', 'period',
      'members', (select jsonb_agg(jsonb_build_object('code', p.label, 'grain', p.grain, 'year', p.fiscal_year) order by p.fiscal_year, p.starts, p.ends desc)
                  from ul.period p join ul.application a on a.tenant_id = p.tenant_id and a.calendar_id = p.calendar_id
                  where a.tenant_id = b.tenant_id and a.application_id = b.application_id and p.grain in ('period', 'quarter', 'year'))),
    jsonb_build_object('dim', 'Scenario', 'role', 'scenario', 'kind', 'scenario',
      'members', (select jsonb_agg(jsonb_build_object('code', s.code, 'class', s.scenario_class) order by s.scenario_id) from ul.scenario s
                  where s.tenant_id = b.tenant_id and s.application_id = b.application_id and s.purpose = 'main')),
    jsonb_build_object('dim', 'Model', 'role', 'model', 'kind', 'model', 'top', '*',
      'members', jsonb_build_array(jsonb_build_object('code', '*', 'depth', 0)) || coalesce((select jsonb_agg(jsonb_build_object('code', m.code, 'parent', '*', 'depth', 1, 'kind', m.kind) order by m.model_id)
                  from ul.model m where m.tenant_id = b.tenant_id and m.application_id = b.application_id
                    and exists (select 1 from ul.model_account ma where ma.tenant_id = m.tenant_id and ma.model_id = m.model_id and ma.tx_to is null)), '[]')));
  return jsonb_build_object('application', (select jsonb_build_object('code', a.code, 'name', a.name) from ul.application a
                                            where a.tenant_id = b.tenant_id and a.application_id = b.application_id),
    'dims', v_dims, 'defaults', v_def,
    'view', jsonb_build_object('rows', jsonb_build_array('Account'), 'columns', jsonb_build_array('Period'),
                               'pov', jsonb_build_object('Scenario', v_def->>'scenario'), 'from', v_def->>'from', 'to', v_def->>'to',
                               'expanded', jsonb_build_object('Account', 'all', 'Period', 'all')));
end $function$;

alter function ledger.explore_catalogue() owner to ledger_owner;

revoke all on function ledger.explore_catalogue() from public;

grant execute on function ledger.explore_catalogue() to ledger_login;

CREATE OR REPLACE FUNCTION ledger.submit_form(p_request uuid, p_grid text, p_cells jsonb, p_read_at bigint DEFAULT NULL::bigint)
 RETURNS bigint
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'ul', 'pg_temp'
AS $function$
declare b ul.login_binding := ul.bind_login(); g jsonb; x jsonb; lines jsonb := '[]'; i int := 0;
begin
  -- decision 236: with no grid (Explore), each line names its model, and its measure must be typed into that model in a
  -- scenario that is not actuals
  if p_grid is null then
    perform ul.check_cells_cap(p_cells, 'cells');
    for x in select * from jsonb_array_elements(p_cells) loop
      i := i + 1;
      if x->>'model' is null then raise exception 'cell %: % is typed into no model', i, x->>'account'; end if;
      if not exists (select 1 from ul.model_account ma join ul.model m on m.tenant_id = ma.tenant_id and m.model_id = ma.model_id
                     join ul.member a on a.tenant_id = ma.tenant_id and a.member_id = ma.account_id
                     join ul.dim ad on ad.tenant_id = a.tenant_id and ad.dim_id = a.dim_id and ad.application_id = b.application_id and ad.role = 'account'
                     where ma.tenant_id = b.tenant_id and m.application_id = b.application_id and m.code = x->>'model' and a.code = x->>'account'
                       and ma.role = 'input' and ma.tx_to is null) then
        raise exception 'cell %: % is not typed into model % (it is calculated or received there)', i, x->>'account', x->>'model'; end if;
      if exists (select 1 from ul.scenario s where s.tenant_id = b.tenant_id and s.application_id = b.application_id and s.code = x->>'scenario'
                 and s.scenario_class = 'actual') then
        raise exception 'cell %: scenario % holds actuals, which come from the ledger, not from typing', i, x->>'scenario'; end if;
    end loop;
    return ledger.submit(p_request, 'input', p_cells);
  end if;
  select body into g from ul.definition where tenant_id = b.tenant_id and application_id = b.application_id and kind = 'grid' and code = p_grid
     and status = 'active' and tx_to is null;
  if g is null or g->'writable' is null then raise exception 'no form %', p_grid; end if;
  perform ul.check_cells_cap(p_cells, 'cells');
  for x in select * from jsonb_array_elements(p_cells) loop
    i := i + 1;
    if not (g->'writable'->'accounts') ? (x->>'account') then
      raise exception 'cell %: account % is not writable in form % (writable: %)', i, x->>'account', p_grid, g->'writable'->'accounts'; end if;
    if not (g->'scenarios') ? (x->>'scenario') then raise exception 'cell %: scenario % is not in form %', i, x->>'scenario', p_grid; end if;
    lines := lines || jsonb_build_array(x || jsonb_build_object('model', g->'writable'->>'model'));
  end loop;
  if p_read_at is not null and not exists (select 1 from ul.receipt r where r.tenant_id = b.tenant_id and r.request_id = p_request) then
    -- decision 107: the cells are locked before they are checked, so nothing can land between the check and the write
    perform ul.lock_edit_keys(ul.edit_keys(b.tenant_id, b.application_id, lines));
    perform ul.raise_read_conflicts(b.application_id, p_read_at, lines,
                                    (select jsonb_agg(jsonb_build_object('cell', q)) from generate_series(1, jsonb_array_length(lines)) q));
  end if;
  return ledger.submit(p_request, 'input', lines);
end $function$;

CREATE OR REPLACE FUNCTION ledger.submit_grid(p_request uuid, p_grid text, p_cells jsonb, p_read_at bigint DEFAULT NULL::bigint, p_context jsonb DEFAULT '{}'::jsonb)
 RETURNS bigint
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'ul', 'pg_temp'
AS $function$
declare b ul.login_binding := ul.bind_login(); g jsonb; x jsonb; i int := 0; k jsonb; lines jsonb := '[]'; map int[] := '{}';
        clears jsonb := '[]'; cmap int[] := '{}'; ids jsonb := '[]'; v_req2 uuid := md5(p_request::text || ':clear')::uuid;
        places jsonb := '[]'; flts jsonb := '[]'; info jsonb := '[]';
        v_sc text; v_per text; v_ent text; v_acc text; v_dims jsonb; v_new numeric; v_old numeric; v_tx bigint; v_tx2 bigint;
        msg text; st text; dt text; m text[]; f ul.claim; v_mine bigint[]; v_all int; v_seen int; v_other int; v_caller text := current_setting('ul.clearance', true);
begin
  -- decision 236: with no grid, a save from Explore: each cell names its model (Model in its key), or goes to the model
  -- its measure is typed into; ledger.submit_form checks the measure is an input there
  if p_grid is null then
    g := jsonb_build_object('explore', true, 'writable', '{}'::jsonb);
  else
    select body into g from ul.definition where tenant_id = b.tenant_id and application_id = b.application_id and kind = 'grid' and code = p_grid
       and status = 'active' and tx_to is null;
    if g is null then raise exception 'no grid %', p_grid; end if;
    if not g ? 'writable' then raise exception 'grid % is not a form', p_grid; end if;
  end if;
  -- a retry of a save already made returns its commit (decision 54)
  select max(r.tx) into v_tx from ul.receipt r where r.tenant_id = b.tenant_id and r.request_id in (p_request, v_req2);
  if v_tx is not null then return v_tx; end if;
  perform ul.check_cells_cap(p_cells, 'cells');
  -- each cell's place, checked, before anything is read
  for x in select * from jsonb_array_elements(p_cells) loop
    i := i + 1;
    k := coalesce(p_context, '{}') || coalesce(x->'row', '{}') || coalesce(x->'column', '{}');
    v_sc := coalesce(k->>'Scenario', case when jsonb_array_length(g->'scenarios') = 1 then g->'scenarios'->>0 end);
    v_per := k->>'Period'; v_ent := k->>'Entity'; v_acc := k->>'Account';
    if v_sc is null or v_per is null or v_ent is null or v_acc is null then
      raise exception 'cell %: a value is typed at a scenario, period, entity and account (spread a total to its children instead)', i; end if;
    if x->'value' is null or jsonb_typeof(x->'value') not in ('string', 'null') or (jsonb_typeof(x->'value') = 'string' and x->>'value' !~ '^-?\d+$') then
      raise exception 'cell %: the value is text of a whole number in minor units, or null', i; end if;
    v_dims := k - 'Scenario' - 'Period' - 'Entity' - 'Account' - 'Unit' - 'Variance' - 'Model';
    places := places || jsonb_build_array(jsonb_build_object('scenario', v_sc, 'period', v_per, 'entity', v_ent, 'account', v_acc, 'dims', v_dims)
      || case when p_grid is null then jsonb_build_object('model', coalesce(nullif(k->>'Model', '*'), (
           select m.code from ul.model_account ma join ul.model m on m.tenant_id = ma.tenant_id and m.model_id = ma.model_id and m.application_id = b.application_id
           join ul.member a on a.tenant_id = ma.tenant_id and a.member_id = ma.account_id
           join ul.dim ad on ad.tenant_id = a.tenant_id and ad.dim_id = a.dim_id and ad.application_id = b.application_id and ad.role = 'account'
           where ma.tenant_id = b.tenant_id and ma.tx_to is null and ma.role = 'input' and a.code = v_acc order by m.model_id limit 1))) else '{}' end);
    if p_grid is null and places->-1->>'model' is null then
      raise exception 'cell %: % is not typed into any model (it is calculated or received)', i, v_acc; end if;
    flts := flts || jsonb_build_array((select jsonb_object_agg(e.key, jsonb_build_array(e.value)) from jsonb_each(k - 'Scenario' - 'Period' - 'Unit' - 'Variance' - 'Model') e));
    info := info || jsonb_build_array(jsonb_build_object('cell', i, 'row', coalesce(x->'row', '{}'), 'column', coalesce(x->'column', '{}'), 'yours', x->'value'));
  end loop;
  -- decision 163: lock first, every cell of the save, then read
  perform ul.lock_edit_keys(ul.edit_keys(b.tenant_id, b.application_id, places));
  -- decision 164: anything changed after read_at, in any cell, refuses the whole save with both numbers per cell
  perform ul.raise_read_conflicts(b.application_id, p_read_at, places, info);
  i := 0;
  for x in select * from jsonb_array_elements(places) loop
    i := i + 1;
    select sum(z.amount) into v_old from ledger.grid(x->>'scenario', x->>'period', x->>'period', flts->(i - 1), p_read_at) z;
    if jsonb_typeof(p_cells->(i - 1)->'value') = 'null' then
      -- decision 154: empty. Nothing at the cell: already empty
      if v_old is null then continue; end if;
      clears := clears || jsonb_build_array(x);
      cmap := cmap || i;
      continue;
    end if;
    v_new := (p_cells->(i - 1)->>'value')::numeric;
    -- unchanged; a 0 typed into an empty cell books nothing either (a claim is never 0)
    if v_new = coalesce(v_old, 0) then continue; end if;
    lines := lines || jsonb_build_array(x || jsonb_build_object('amount', v_new - coalesce(v_old, 0)));
    map := map || i;
  end loop;
  if jsonb_array_length(lines) = 0 and jsonb_array_length(clears) = 0 then raise exception 'nothing changed: every cell already holds the value sent'; end if;
  -- decision 154: the claims each cleared cell retracts, checked before anything is written
  if jsonb_array_length(clears) > 0 then
    i := 0;
    for x in select * from jsonb_array_elements(clears) loop
      i := i + 1;
      f := ul.api_line(b.application_id, x || '{"amount": 1}', 'O_LEDGER');
      -- every live claim at the cell, whatever the caller may read; then those this form's input may retract
      perform set_config('ul.clearance', 'restricted', true);
      select count(*), array_agg(c.claim_id) filter (where c.kind in ('input', 'spread', 'driver', 'override') and c.journal_id is null
                                                       and c.model_id = (select mm.model_id from ul.model mm where mm.tenant_id = b.tenant_id
                                                                         and mm.application_id = b.application_id and mm.code = coalesce(x->>'model', g->'writable'->>'model'))),
             count(*) filter (where not (c.kind in ('input', 'spread', 'driver', 'override') and c.journal_id is null
                                         and c.model_id = (select mm.model_id from ul.model mm where mm.tenant_id = b.tenant_id
                                                           and mm.application_id = b.application_id and mm.code = coalesce(x->>'model', g->'writable'->>'model'))))
        into v_all, v_mine, v_other
        from ul.claim c
       where c.tenant_id = b.tenant_id and c.scenario_id = f.scenario_id and c.period_id = f.period_id and c.entity_id = f.entity_id
         and c.account_id = f.account_id and c.workspace_id is null
         and (f.counterparty_id is null or c.counterparty_id = f.counterparty_id)
         and (f.d1 is null or c.d1 = f.d1) and (f.d2 is null or c.d2 = f.d2) and (f.d3 is null or c.d3 = f.d3) and (f.d4 is null or c.d4 = f.d4)
         and (f.d5 is null or c.d5 = f.d5) and (f.d6 is null or c.d6 = f.d6) and (f.d7 is null or c.d7 = f.d7) and (f.d8 is null or c.d8 = f.d8)
         and (f.d9 is null or c.d9 = f.d9) and (f.d10 is null or c.d10 = f.d10)
         and not exists (select 1 from ul.claim_retraction r where r.tenant_id = c.tenant_id and r.scenario_class = c.scenario_class
                         and r.fiscal_year = c.fiscal_year and r.claim_id = c.claim_id);
      perform set_config('ul.clearance', v_caller, true);
      select count(*) into v_seen from ul.claim c where c.tenant_id = b.tenant_id and c.claim_id = any (coalesce(v_mine, '{}'));
      if v_other > 0 then
        raise exception 'cell %: it also holds numbers not typed into this form (a load, a journal, a rule or another model''s input), so it cannot be made empty; type 0 to offset them instead', cmap[i]; end if;
      if v_seen < cardinality(coalesce(v_mine, '{}')) then
        raise exception 'cell %: it holds detail you are not cleared for, so it cannot be made empty', cmap[i]; end if;
      ids := ids || coalesce((select jsonb_agg(jsonb_build_object('claim_id', y, 'reason', 'cleared in ' || coalesce('grid ' || p_grid, 'Explore'))) from unnest(v_mine) y), '[]');
    end loop;
  end if;
  begin
    -- read_at was checked above, under the locks this transaction still holds
    if jsonb_array_length(lines) > 0 then v_tx := ledger.submit_form(p_request, p_grid, lines, null); end if;
  exception when others then
    get stacked diagnostics msg = message_text, st = returned_sqlstate, dt = pg_exception_detail;
    -- the refusal names a line of the booking; name the cell of this request instead
    m := regexp_match(msg, '\m(cell|line) (\d+)\M');
    if m is not null and m[2]::int <= cardinality(map) then
      msg := regexp_replace(msg, '\m(cell|line) ' || m[2] || '\M', 'cell ' || map[m[2]::int]);
    end if;
    if coalesce(dt, '') = '' then raise exception using errcode = st, message = msg; end if;
    raise exception using errcode = st, message = msg, detail = dt;
  end;
  if jsonb_array_length(ids) > 0 then v_tx2 := ledger.submit(v_req2, 'retract', ids); end if;
  return greatest(v_tx, v_tx2);
end $function$;

CREATE OR REPLACE FUNCTION ul.explore_defaults(p_app integer)
 RETURNS jsonb
 LANGUAGE sql
 STABLE
AS $function$
  with sc as (select s.scenario_id, s.code, s.scenario_class from ul.scenario s
              where s.tenant_id = ul.t() and s.application_id = p_app and s.purpose = 'main'),
  last as (select c.scenario_id, max(c.tx) tx, max(c.period_id) filter (where true) pid from ul.claim c
           where c.tenant_id = ul.t() and c.application_id = p_app group by 1),
  pick as (select sc.* from sc left join last l on l.scenario_id = sc.scenario_id
           order by (l.tx is null), (sc.scenario_class = 'actual'), l.tx desc, sc.scenario_id limit 1),
  fy as (select coalesce((select p.fiscal_year from ul.period p join last l on l.pid = p.period_id and p.tenant_id = ul.t()
                          where l.scenario_id = (select scenario_id from pick)),
                         (select min(p.fiscal_year) from ul.period p where p.tenant_id = ul.t())) y)
  select jsonb_build_object('scenario', (select code from pick),
    'from', (select p.label from ul.period p where p.tenant_id = ul.t() and p.grain = 'period' and p.fiscal_year = (select y from fy) order by p.starts limit 1),
    'to', (select p.label from ul.period p where p.tenant_id = ul.t() and p.grain = 'period' and p.fiscal_year = (select y from fy) order by p.starts desc limit 1)) $function$;

revoke all on function ul.explore_defaults(p_app integer) from public;

grant execute on function ul.explore_defaults(p_app integer) to public;

grant execute on function ul.explore_defaults(p_app integer) to app;

grant execute on function ul.explore_defaults(p_app integer) to ledger_owner;

CREATE OR REPLACE FUNCTION ul.explore_dims(p_app integer)
 RETURNS TABLE(dim text, dim_id integer, role text, col text, ord integer, sensitivity text)
 LANGUAGE sql
 STABLE
AS $function$
  select d.code, d.dim_id, d.role,
         case d.role when 'entity' then 'entity_id' when 'account' then 'account_id' when 'counterparty' then 'counterparty_id' else 'd' || d.slot end,
         case d.role when 'account' then 1 when 'entity' then 2 when 'counterparty' then 40 else 10 + d.slot end, d.sensitivity
  from ul.dim d where d.tenant_id = ul.t() and d.application_id = p_app
    and (d.role in ('entity', 'account') or (d.role = 'custom' and d.slot is not null)
         or (d.role = 'counterparty' and exists (select 1 from ul.member m where m.tenant_id = d.tenant_id and m.dim_id = d.dim_id)))
  order by 5 $function$;

revoke all on function ul.explore_dims(p_app integer) from public;

grant execute on function ul.explore_dims(p_app integer) to public;

grant execute on function ul.explore_dims(p_app integer) to app;

grant execute on function ul.explore_dims(p_app integer) to ledger_owner;

CREATE OR REPLACE FUNCTION ul.explore_home(p_app integer, p_tx bigint)
 RETURNS TABLE(account_id integer, model_id integer, role text)
 LANGUAGE sql
 STABLE
AS $function$
  select distinct on (ma.account_id) ma.account_id, ma.model_id, ma.role
  from ul.model_account ma join ul.model m on m.tenant_id = ma.tenant_id and m.model_id = ma.model_id and m.application_id = p_app
  where ma.tenant_id = ul.t() and ma.tx_from <= coalesce(p_tx, ma.tx_from) and (ma.tx_to is null or ma.tx_to > coalesce(p_tx, ma.tx_to - 1))
  order by ma.account_id, case ma.role when 'receives' then 0 when 'calc' then 1 when 'input' then 2 else 3 end, ma.model_id $function$;

revoke all on function ul.explore_home(p_app integer, p_tx bigint) from public;

grant execute on function ul.explore_home(p_app integer, p_tx bigint) to public;

grant execute on function ul.explore_home(p_app integer, p_tx bigint) to app;

grant execute on function ul.explore_home(p_app integer, p_tx bigint) to ledger_owner;

CREATE OR REPLACE FUNCTION ul.explore_members(p_app integer, p_dim text, p_open jsonb, p_date date, p_tx bigint)
 RETURNS TABLE(code text, parent text, depth integer, ord integer, is_leaf boolean, has_children boolean, expanded boolean, is_top boolean, visible boolean, under integer[], weights numeric[])
 LANGUAGE plpgsql
 STABLE
AS $function$
declare v_dim int; v_lt int; v_all bool := jsonb_typeof(p_open) = 'string' and p_open #>> '{}' = 'all';
begin
  select d.dim_id into v_dim from ul.dim d where d.tenant_id = ul.t() and d.application_id = p_app and d.code = p_dim;
  if v_dim is null then raise exception 'no dimension % in this application', p_dim using errcode = 'UL422'; end if;
  v_lt := ul.explore_tree(p_app, v_dim);
  return query
  with recursive e as (select l.from_member_id child, l.to_member_id par, l.weight w, coalesce(k.sort, 0) sort
                       from ul.links_at_sets(p_date, p_tx, '{}') l left join ul.link k on k.tenant_id = ul.t() and k.link_id = l.link_id
                       where v_lt is not null and l.link_type_id = v_lt),
  mem as (select m.member_id, m.code from ul.member m where m.tenant_id = ul.t() and m.dim_id = v_dim),
  roots as (select mem.member_id, mem.code from mem where not exists (select 1 from e where e.child = mem.member_id)),
  top as (select case when (select count(*) from roots) = 1 then (select r.member_id from roots r) else -1 end id),
  w(id, par, depth, path, vis) as (
    select top.id, null::int, 0, array[]::text[], true from top
    union all
    select x.child, w.id, w.depth + 1, w.path || (lpad((x.sort + 40000)::text, 6, '0') || coalesce(ul.member_code(x.child), '')),
           w.vis and (v_all or w.depth = 0 and p_open is null or coalesce(p_open, '[]') ? coalesce(ul.member_code(w.id), '*'))
    from w join (select e.child, e.par, e.sort from e union all select r.member_id, -1, 0 from roots r) x on x.par = w.id
    where w.depth < 64 and (w.id <> -1 or (select count(*) from roots) <> 1)),
  cl(anc, des, wt) as (
    select w.id, w.id, 1::numeric from w where w.vis
    union all
    select cl.anc, x.child, cl.wt * x.w from cl join (select e.child, e.par, e.w from e union all select r.member_id, -1, 1::numeric from roots r) x
      on x.par = cl.des where cl.anc <> x.child)
  select coalesce(ul.member_code(w.id), '*'), case when w.par is null then null else coalesce(ul.member_code(w.par), '*') end, w.depth,
         (row_number() over (order by w.path))::int,
         not exists (select 1 from w c where c.par = w.id), exists (select 1 from w c where c.par = w.id),
         exists (select 1 from w c where c.par = w.id) and (v_all or (w.depth = 0 and p_open is null) or coalesce(p_open, '[]') ? coalesce(ul.member_code(w.id), '*')),
         w.par is null, w.vis,
         (select array_agg(cl.des order by cl.des) from cl where cl.anc = w.id and cl.des <> -1),
         (select array_agg(cl.wt order by cl.des) from cl where cl.anc = w.id and cl.des <> -1)
  from w;
end $function$;

revoke all on function ul.explore_members(p_app integer, p_dim text, p_open jsonb, p_date date, p_tx bigint) from public;

grant execute on function ul.explore_members(p_app integer, p_dim text, p_open jsonb, p_date date, p_tx bigint) to public;

grant execute on function ul.explore_members(p_app integer, p_dim text, p_open jsonb, p_date date, p_tx bigint) to app;

grant execute on function ul.explore_members(p_app integer, p_dim text, p_open jsonb, p_date date, p_tx bigint) to ledger_owner;

CREATE OR REPLACE FUNCTION ul.explore_shape(p_app integer, p_tx bigint)
 RETURNS TABLE(model_id integer, account_id integer, dim text)
 LANGUAGE sql
 STABLE
AS $function$
  select null::int, q.measure_id, d.code from ul.measure_qualifier q join ul.dim d on d.tenant_id = q.tenant_id and d.dim_id = q.dim_id
  where q.tenant_id = ul.t() and d.application_id = p_app and q.requirement = 'not_allowed'
    and q.tx_from <= coalesce(p_tx, q.tx_from) and (q.tx_to is null or q.tx_to > coalesce(p_tx, q.tx_to - 1))
  union
  select tm.model_id, a.member_id, x.dim
  from ul.calc_definitions(p_app, p_tx) cd
  cross join lateral jsonb_array_elements(cd.body->'compiled'->'moves') mv
  join ul.model tm on tm.tenant_id = ul.t() and tm.application_id = p_app and tm.code = cd.body->'compiled'->>'target_model'
  join ul.member a on a.tenant_id = ul.t() and a.code = mv->>'target'
  join ul.dim ad on ad.tenant_id = a.tenant_id and ad.dim_id = a.dim_id and ad.application_id = p_app and ad.role = 'account'
  cross join lateral (
    select e.dim from jsonb_array_elements(cd.body->'compiled'->'grains') g
    cross join lateral (select xd.dim from ul.explore_dims(p_app) xd
                        where xd.role in ('custom', 'counterparty')
                          and (g->>'source_dim' = 'all' or g->>'source_dim' = xd.dim)) e) x
  where cd.kind = 'model_contract' $function$;

revoke all on function ul.explore_shape(p_app integer, p_tx bigint) from public;

grant execute on function ul.explore_shape(p_app integer, p_tx bigint) to public;

grant execute on function ul.explore_shape(p_app integer, p_tx bigint) to app;

grant execute on function ul.explore_shape(p_app integer, p_tx bigint) to ledger_owner;

CREATE OR REPLACE FUNCTION ul.explore_tree(p_app integer, p_dim integer)
 RETURNS integer
 LANGUAGE sql
 STABLE
AS $function$
  select coalesce(
    (select md.link_type_id from ul.model_dimension md join ul.model m on m.tenant_id = md.tenant_id and m.model_id = md.model_id
     where md.tenant_id = ul.t() and m.application_id = p_app and md.dim_id = p_dim and md.tx_to is null and md.link_type_id is not null
     group by md.link_type_id order by count(*) desc, md.link_type_id limit 1),
    (select lt.link_type_id from ul.link_type lt where lt.tenant_id = ul.t() and lt.semantic = 'hierarchy' and lt.from_dim_id = p_dim
       and lt.to_dim_id = p_dim and (lt.application_id is null or lt.application_id = p_app)
     order by coalesce(lt.purpose, '') = 'statutory', lt.link_type_id limit 1)) $function$;

revoke all on function ul.explore_tree(p_app integer, p_dim integer) from public;

grant execute on function ul.explore_tree(p_app integer, p_dim integer) to public;

grant execute on function ul.explore_tree(p_app integer, p_dim integer) to app;

grant execute on function ul.explore_tree(p_app integer, p_dim integer) to ledger_owner;
