-- Decision 133 (phase G0.6, Pentatope's "Roll up first and then finish the grid", 2026-12-26 09:52): ledger.pivot folds each
-- account's ledger cells into a grid cell by its rollup (sum, avg, min, max, none, recalculate; agg_override first), and a
-- recalculated account is its rule worked again from the folded values it reads. Drafted by db/tools/migration_draft.py
-- from a database at migration 0006 and a fresh build, then read.
set search_path = ul, public;
set check_function_bodies = off;   -- functions refer to each other; pg_dump loads them the same way
CREATE OR REPLACE FUNCTION ledger.pivot(p_grid text, p_params jsonb DEFAULT '{}'::jsonb, p_sort jsonb DEFAULT '[]'::jsonb, p_page integer DEFAULT 1, p_page_size integer DEFAULT NULL::integer)
 RETURNS TABLE(row_no integer, row_key jsonb, cells jsonb, total_rows integer, hidden_detail boolean, as_of_tx bigint, read_from text, cell_states jsonb, next_cursor text, hidden_as_of jsonb)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'ul', 'pg_temp'
AS $function$
#variable_conflict use_column
declare b ul.login_binding := ul.bind_login(); g jsonb; sc text; v_from text; v_to text; v_filters jsonb; rw jsonb; colk text; sz int;
        cols text[]; v_tb bool; v_read text; v_sc int; p0 date; p1 date; v_pids int[]; v_cp bool; v_drop text[]; v_fe int[]; v_fa int[]; tbdims text[] := array['Period', 'Scenario', 'Entity', 'Account', 'Counterparty', 'Unit']; v_ucol bool;
        v_tx bigint; v_model int; v_hash bytea; srt jsonb; ord text := ''; k text; v_caller text := current_setting('ul.clearance', true);
        v_scope text := current_setting('ul.entity_scope', true); obs text; base text;
        v_cut bigint; v_k bigint; v_k2 bigint; v_chg bigint; v_curs jsonb; v_pin text := 'fresh'; v_try int := 0; v_defv int; v_cx jsonb := '{}';
        v_hcut bigint; v_lim bool := coalesce(ul.sensitivity_rank(current_setting('ul.clearance', true)), 0) < ul.sensitivity_rank('restricted'); v_hx jsonb := '{}';
        v_view text := case when coalesce(ul.sensitivity_rank(current_setting('ul.clearance', true)), 0) < ul.sensitivity_rank('restricted')
                            then coalesce(nullif(current_setting('ul.clearance', true), ''), 'none') end;
        v_ro jsonb := '{}'; v_shown jsonb; v_ext text[]; v_ns int[] := '{}'; v_nsc text[]; v_slots text[]; v_date date; o record;
        v_did text[] := '{}'; v_todo text[]; k2 text; e2 jsonb; v_inops text[] := '{}'; v_hideops text[] := '{}';
begin
  -- decision 95: a cursor carries the read it continues
  if p_params ? 'cursor' then
    begin
      v_curs := convert_from(decode(p_params->>'cursor', 'base64'), 'UTF8')::jsonb;
    exception when others then raise exception 'not a cursor of ledger.pivot'; end;
    if v_curs->>'g' is distinct from p_grid then raise exception 'this cursor is for grid %, not %', v_curs->>'g', p_grid; end if;
    p_params := coalesce(v_curs->'p', '{}'); p_sort := coalesce(v_curs->'s', '[]'); p_page := (v_curs->>'page')::int;
    p_page_size := (v_curs->>'z')::int; v_cut := (v_curs->>'cut')::bigint; v_k := (v_curs->>'k')::bigint;
    v_cx := coalesce(v_curs->'cx', '{}'); v_pin := 'cursor';
  elsif p_params ? 'cut' then
    v_cut := (p_params->>'cut')::bigint; v_pin := 'cut';
    if v_cut is null then raise exception 'cut is a commit number'; end if;
  end if;
  select body, version into g, v_defv from ul.definition where tenant_id = b.tenant_id and application_id = b.application_id and kind = 'grid' and code = p_grid
     and status = 'active' and tx_to is null;
  if g is null then raise exception 'no grid %', p_grid; end if;
  if v_pin = 'cursor' and (v_curs->>'v')::int is distinct from v_defv then
    raise exception 'grid % changed since this page was read (version % now %): open it again', p_grid, v_curs->>'v', v_defv; end if;
  v_from := coalesce(p_params->>'from', g->>'from'); v_to := coalesce(p_params->>'to', g->>'to', v_from);
  v_filters := coalesce(g->'filters', '{}') || coalesce(p_params->'filters', '{}');
  rw := g->'rows';
  -- decision 87: columns are one dimension or several; the column key joins their members with " | "
  cols := case when jsonb_typeof(g->'columns') = 'array' then array(select jsonb_array_elements_text(g->'columns'))
               else array[coalesce(g->>'columns', 'Period')] end;
  if cardinality(cols) = 0 or cardinality(cols) > 4 then raise exception 'a grid has one to four column dimensions'; end if;
  if exists (select 1 from jsonb_array_elements_text(rw) r where r = any (cols)) then
    raise exception 'a dimension is either a row or a column of grid %, not both', p_grid; end if;
  if g ? 'variance' and cols <> array['Scenario'] then raise exception 'a variance grid has Scenario as its only column dimension'; end if;
  -- decision 93: a variance grid may say which way is better for accounts that have no direction of their own
  if g->'variance' ? 'better' and (jsonb_typeof(g->'variance'->'better') <> 'object'
     or exists (select 1 from jsonb_each(g->'variance'->'better') e where e.value not in ('"higher"', '"lower"'))) then
    raise exception 'variance better is {account code: "higher" or "lower"}'; end if;
  colk := array_to_string(cols, ' | ');
  -- decision 133: the accounts that do not simply add up. A recalculated account is worked from the accounts its rule
  -- reads, so those are read too when the grid names its accounts; they are left out of what the grid shows (v_shown)
  select p.ends into v_date from ul.period p where p.tenant_id = b.tenant_id and p.label = v_to and p.grain = 'period';
  select coalesce(jsonb_object_agg(r.code, jsonb_build_object('op', case when r.op = 'recalc' or r.by_dim @? '$.* ? (@ == "recalc")' then 'recalc'
                                                                        else r.op end, 'expr', r.expr, 'over', r.by_dim)), '{}')
    into v_ro from ul.rollup_ops(b.application_id, g->>'model', v_date) r;
  v_shown := v_filters->'Account';
  if v_ro <> '{}' and v_filters ? 'Account' then
    loop
      v_ext := array(select distinct x from jsonb_array_elements_text(v_filters->'Account') a(c)
                     cross join lateral unnest(case when v_ro->a.c->>'op' = 'recalc' then ul.rollup_refs(v_ro->a.c->'expr') else '{}' end) x
                     where not (v_filters->'Account') ? x);
      exit when cardinality(v_ext) = 0;
      v_filters := jsonb_set(v_filters, '{Account}', (v_filters->'Account') || to_jsonb(v_ext));
    end loop;
    -- only the accounts this grid reads matter: a grid of accounts that all add up takes the plain path
    v_ro := coalesce((select jsonb_object_agg(e.key, e.value) from jsonb_each(v_ro) e where v_filters->'Account' ? e.key), '{}');
  end if;
  -- decision 117: amounts in different units never add. Every row carries its unit (the row key gets Unit unless Unit is
  -- a column), so a grid without Entity shows EUR, GBP and USD as three rows, never one sum. Translation is the
  -- consolidated read's job (decisions 13, 99, 100), not the grid's
  v_ucol := 'Unit' = any (cols);
  -- decision 88: a ledger grid whose rows, columns and filters are all at the trial-balance grain reads the maintained
  -- TB totals (merged totals plus the unmerged log, one snapshot) instead of adding up claims; "read": "claims" opts out
  v_tb := coalesce(g->>'source', 'ledger') = 'ledger' and coalesce(p_params->>'read', g->>'read', 'auto') = 'auto'
          and not exists (select 1 from jsonb_array_elements_text(rw) r where r <> all (tbdims))
          and not exists (select 1 from unnest(cols) c where c <> all (tbdims))
          and not exists (select 1 from jsonb_object_keys(v_filters) f where f <> all (tbdims) or f = 'Period');
  v_read := case when coalesce(g->>'source', 'ledger') <> 'ledger' then 'calc_cache' when v_tb then 'tb_total' else 'claims' end;
  if v_tb then
    if current_setting('ul.entity_scope', true) = '{}' and exists (select 1 from ul.principal where tenant_id = b.tenant_id and principal_id = b.principal_id and kind = 'agent') then
      raise exception 'this agent may not read the ledger (capability explain)'; end if;
    select starts into p0 from ul.period where tenant_id = b.tenant_id and label = v_from and grain = 'period';
    select starts into p1 from ul.period where tenant_id = b.tenant_id and label = v_to and grain = 'period';
    if p0 is null or p1 is null then raise exception 'no period % or %', v_from, v_to; end if;
    v_pids := array(select period_id from ul.period where tenant_id = b.tenant_id and grain = 'period' and starts between p0 and p1);
    v_cp := 'Counterparty' = any (cols) or rw ? 'Counterparty' or v_filters ? 'Counterparty';
    v_drop := array(select k from unnest(array['Entity', 'Account', 'Period', 'Counterparty', 'Scenario']) k where not rw ? k);
    -- entity and account filters as ids, applied while summing
    if v_filters ? 'Entity' then v_fe := array(select m.member_id from ul.member m join ul.dim d on d.tenant_id = m.tenant_id and d.dim_id = m.dim_id
        and d.application_id = b.application_id and d.role = 'entity' where m.tenant_id = b.tenant_id and v_filters->'Entity' ? m.code); end if;
    if v_filters ? 'Account' then v_fa := array(select m.member_id from ul.member m join ul.dim d on d.tenant_id = m.tenant_id and d.dim_id = m.dim_id
        and d.application_id = b.application_id and d.role = 'account' where m.tenant_id = b.tenant_id and v_filters->'Account' ? m.code); end if;
    -- decision 133: totals add up; an account that folds another way is read from its claims instead (below)
    if v_ro <> '{}' then
      v_nsc := array(select k from jsonb_object_keys(v_ro) k where not v_filters ? 'Account' or v_filters->'Account' ? k);
      v_ns := array(select m.member_id from ul.member m join ul.dim d on d.tenant_id = m.tenant_id and d.dim_id = m.dim_id
        and d.application_id = b.application_id and d.role = 'account' where m.tenant_id = b.tenant_id and v_ro ? m.code);
    end if;
  end if;
  sz := coalesce(p_page_size, (g->>'page_size')::int, 50);
  if sz not between 1 and 1000 or coalesce(p_page, 0) < 1 then raise exception 'a page is 1 to 1000 rows, pages count from 1'; end if;
  create temp table if not exists _pv (rk jsonb, ck text, amt numeric, hid bool, acct text, lk jsonb, un text) on commit drop;
  if v_ro <> '{}' then
    v_slots := array(select (select dm.code from ul.dim dm where dm.tenant_id = b.tenant_id and dm.application_id = b.application_id
                             and dm.role = 'custom' and dm.slot = i) from generate_series(1, 10) i);
  end if;
  -- decision 95: pin the commit a ledger read is as at, and count the commits at or below it (one statement, one snapshot)
  if coalesce(g->>'source', 'ledger') = 'ledger' then
    if v_cut is null then
      select max(l.tx), count(*) into v_cut, v_k from ul.commit_log l where l.tenant_id = b.tenant_id;
    else
      if v_cut > (select coalesce(max(l.tx), 0) from ul.commit_log l where l.tenant_id = b.tenant_id) then
        raise exception 'commit % is not in the ledger yet', v_cut; end if;
      select count(*) into v_k2 from ul.commit_log l where l.tenant_id = b.tenant_id and l.tx <= v_cut;
      if v_k is not null and v_k2 <> v_k then
        raise exception 'the ledger changed at or below commit % since this page was read: open the grid again', v_cut; end if;
      v_k := v_k2;
    end if;
    v_cut := coalesce(v_cut, 0); as_of_tx := v_cut;
  end if;
  loop
  truncate _pv; v_hx := '{}';
  for sc in select jsonb_array_elements_text(g->'scenarios') loop
    if v_filters ? 'Scenario' and not (v_filters->'Scenario') ? sc then continue; end if;
    if v_tb then
      select scenario_id into v_sc from ul.scenario where tenant_id = b.tenant_id and application_id = b.application_id and code = sc;
      if v_sc is null then raise exception 'no scenario %', sc; end if;
      -- decision 121: totals the caller is not cleared for are read as at the newest approved snapshot, the rest as at
      -- the read's commit. A caller cleared for everything has nothing hidden: its hidden cut is the read's commit
      v_hcut := case when v_lim then ul.hidden_cut(v_sc, v_cut) else v_cut end;
      if v_lim then v_hx := v_hx || jsonb_build_object(sc, v_hcut); end if;
      -- every total in scope whatever its sensitivity: sensitivity hides grain, never money, and the TB grain names no
      -- custom dimension, so a total the caller is not cleared for is counted and its row marked hidden_detail
      perform set_config('ul.clearance', 'restricted', true);
      -- summed by ids at the grain the grid shows, then named by one join (not a lookup per total). A total is kept
      -- while it has live claims (n > 0), so claims that net to zero read as 0 and only a total with none is missing
      -- (decision 92; it was dropped whenever its amount was zero, which made a real zero read as missing)
      insert into _pv
      select jsonb_build_object('Entity', t.ent, 'Account', t.acc, 'Period', t.per, 'Counterparty', t.cp, 'Scenario', sc, 'Unit', t.un)
               - v_drop - case when v_ucol then array['Unit'] else array[]::text[] end,
             concat_ws(' | ', case cols[1] when 'Entity' then t.ent when 'Account' then t.acc when 'Period' then t.per when 'Counterparty' then coalesce(t.cp, '') when 'Scenario' then sc when 'Unit' then t.un end,
                              case cols[2] when 'Entity' then t.ent when 'Account' then t.acc when 'Period' then t.per when 'Counterparty' then coalesce(t.cp, '') when 'Scenario' then sc when 'Unit' then t.un end,
                              case cols[3] when 'Entity' then t.ent when 'Account' then t.acc when 'Period' then t.per when 'Counterparty' then coalesce(t.cp, '') when 'Scenario' then sc when 'Unit' then t.un end,
                              case cols[4] when 'Entity' then t.ent when 'Account' then t.acc when 'Period' then t.per when 'Counterparty' then coalesce(t.cp, '') when 'Scenario' then sc when 'Unit' then t.un end),
             t.amt, t.hid, t.acc, null::jsonb, t.un
      from (select p.label per, me.code ent, ma.code acc, mc.code cp, un.code un, a.amt, a.hid
            from (select x.period_id, x.entity_id, x.account_id, case when v_cp then x.counterparty_id else 0 end cp_id, x.unit_id,
                         sum(x.amount)::numeric amt, bool_or(ul.sensitivity_rank(x.sensitivity) > ul.sensitivity_rank(v_caller)) hid
                  from (select period_id, entity_id, account_id, counterparty_id, unit_id, sensitivity, amount, n from ul.tb_total
                        where tenant_id = b.tenant_id and scenario_id = v_sc
                          and (v_hcut is not null or ul.sensitivity_rank(sensitivity) <= ul.sensitivity_rank(v_caller))
                        union all
                        select period_id, entity_id, account_id, counterparty_id, unit_id, sensitivity, amount, n from ul.tb_write_log
                        where tenant_id = b.tenant_id and scenario_id = v_sc
                          and (v_hcut is not null or ul.sensitivity_rank(sensitivity) <= ul.sensitivity_rank(v_caller))
                        -- decision 95: the totals as at the pinned commit are today's totals less every claim committed after it,
                        -- plus every claim retracted after it (in the same snapshot, so exact; empty when the commit is the newest).
                        -- Decision 121: for totals the caller is not cleared for, "the pinned commit" is the approved one (v_hcut);
                        -- with nothing approved they are left out above and here
                        union all
                        select c.period_id, c.entity_id, c.account_id, coalesce(c.counterparty_id, 0), c.unit_id, c.sensitivity, -c.amount, -1 from ul.claim c
                        where c.tenant_id = b.tenant_id and c.tx > v_cut and c.scenario_id = v_sc and c.workspace_id is null
                          and ul.sensitivity_rank(c.sensitivity) <= ul.sensitivity_rank(v_caller)
                        union all
                        select c.period_id, c.entity_id, c.account_id, coalesce(c.counterparty_id, 0), c.unit_id, c.sensitivity, -c.amount, -1 from ul.claim c
                        where c.tenant_id = b.tenant_id and c.tx > v_hcut and c.scenario_id = v_sc and c.workspace_id is null
                          and ul.sensitivity_rank(c.sensitivity) > ul.sensitivity_rank(v_caller)
                        union all
                        select c.period_id, c.entity_id, c.account_id, coalesce(c.counterparty_id, 0), c.unit_id, c.sensitivity, c.amount, 1
                        from ul.claim_retraction r join ul.claim c on c.tenant_id = r.tenant_id and c.scenario_class = r.scenario_class
                          and c.fiscal_year = r.fiscal_year and c.claim_id = r.claim_id
                        where r.tenant_id = b.tenant_id and r.tx > v_cut and c.scenario_id = v_sc and c.workspace_id is null
                          and ul.sensitivity_rank(c.sensitivity) <= ul.sensitivity_rank(v_caller)
                        union all
                        select c.period_id, c.entity_id, c.account_id, coalesce(c.counterparty_id, 0), c.unit_id, c.sensitivity, c.amount, 1
                        from ul.claim_retraction r join ul.claim c on c.tenant_id = r.tenant_id and c.scenario_class = r.scenario_class
                          and c.fiscal_year = r.fiscal_year and c.claim_id = r.claim_id
                        where r.tenant_id = b.tenant_id and r.tx > v_hcut and c.scenario_id = v_sc and c.workspace_id is null
                          and ul.sensitivity_rank(c.sensitivity) > ul.sensitivity_rank(v_caller)) x
                  where x.period_id = any (v_pids) and (v_fe is null or x.entity_id = any (v_fe)) and (v_fa is null or x.account_id = any (v_fa))
                    and x.account_id <> all (v_ns)
                  group by 1, 2, 3, 4, 5 having sum(x.n) > 0) a
            join ul.period p on p.tenant_id = b.tenant_id and p.period_id = a.period_id
            join ul.unit un on un.tenant_id = b.tenant_id and un.unit_id = a.unit_id
            join ul.member me on me.tenant_id = b.tenant_id and me.member_id = a.entity_id
            join ul.member ma on ma.tenant_id = b.tenant_id and ma.member_id = a.account_id
            left join ul.member mc on mc.tenant_id = b.tenant_id and mc.member_id = nullif(a.cp_id, 0)) t
      where not exists (select 1 from jsonb_each(v_filters) f where not (f.value ? (case f.key when 'Entity' then t.ent when 'Account' then t.acc
                          when 'Counterparty' then t.cp when 'Scenario' then sc when 'Unit' then t.un end)));
      perform set_config('ul.clearance', v_caller, true);
      -- decision 133: accounts that do not simply add up are read cell by cell from their claims, which the totals sum away
      if cardinality(v_nsc) > 0 and (exists (select 1 from ul.tb_total x where x.tenant_id = b.tenant_id and x.scenario_id = v_sc
              and x.account_id = any (v_ns) and x.period_id = any (v_pids))
           or exists (select 1 from ul.tb_write_log x where x.tenant_id = b.tenant_id and x.scenario_id = v_sc
              and x.account_id = any (v_ns) and x.period_id = any (v_pids))) then
        insert into _pv
        select coalesce((select jsonb_object_agg(d, case d when 'Entity' then x.entity when 'Account' then x.account when 'Period' then x.period
                                                   when 'Counterparty' then x.counterparty when 'Scenario' then sc when 'Unit' then x.unit else x.dims->>d end)
                         from jsonb_array_elements_text(rw) d), '{}') || case when v_ucol then '{}'::jsonb else jsonb_build_object('Unit', x.unit) end,
               (select string_agg(coalesce(case c when 'Scenario' then sc when 'Period' then x.period when 'Entity' then x.entity
                                         when 'Account' then x.account when 'Counterparty' then x.counterparty when 'Unit' then x.unit else x.dims->>c end, ''), ' | ' order by o)
                  from unnest(cols) with ordinality u(c, o)),
               x.amount, x.hidden_detail, x.account,
               jsonb_build_object('Entity', x.entity, 'Counterparty', x.counterparty, 'Scenario', sc) || coalesce(x.dims, '{}'), x.unit
        from ledger.grid(sc, v_from, v_to, (v_filters - 'Scenario' - 'Unit') || jsonb_build_object('Account', to_jsonb(v_nsc)), v_cut) x
        where not v_filters ? 'Unit' or (v_filters->'Unit') ? x.unit or not coalesce(v_shown ? x.account, true);
      end if;
    elsif coalesce(g->>'source', 'ledger') = 'ledger' then
      -- decision 121: ledger.grid reads the hidden part as at the approved commit; say which, per scenario
      if v_lim then
        v_hx := v_hx || jsonb_build_object(sc, ul.hidden_cut((select scenario_id from ul.scenario where tenant_id = b.tenant_id
                  and application_id = b.application_id and code = sc), v_cut));
      end if;
      insert into _pv
      select coalesce((select jsonb_object_agg(d, case d when 'Entity' then x.entity when 'Account' then x.account when 'Period' then x.period
                                                 when 'Counterparty' then x.counterparty when 'Scenario' then sc when 'Unit' then x.unit else x.dims->>d end)
                       from jsonb_array_elements_text(rw) d), '{}') || case when v_ucol then '{}'::jsonb else jsonb_build_object('Unit', x.unit) end,
             (select string_agg(coalesce(case c when 'Scenario' then sc when 'Period' then x.period when 'Entity' then x.entity
                                       when 'Account' then x.account when 'Counterparty' then x.counterparty when 'Unit' then x.unit else x.dims->>c end, ''), ' | ' order by o)
                from unnest(cols) with ordinality u(c, o)),
             x.amount, x.hidden_detail, x.account,
             case when v_ro <> '{}' then jsonb_build_object('Entity', x.entity, 'Counterparty', x.counterparty, 'Scenario', sc) || coalesce(x.dims, '{}') end,
             x.unit
      from ledger.grid(sc, v_from, v_to, v_filters - 'Scenario' - 'Unit', v_cut) x
      where not v_filters ? 'Unit' or (v_filters->'Unit') ? x.unit or not coalesce(v_shown ? x.account, true);
    else
      select model_id into v_model from ul.model where tenant_id = b.tenant_id and application_id = b.application_id and code = g->>'model';
      v_hash := ul.calc_rules_hash(b.application_id);
      -- decision 95: a cursor reads the calculation its first page read; an explicit cut reads the calculation made at that commit
      v_tx := case when v_pin = 'cursor' then (v_cx->>sc)::bigint when v_pin = 'cut' then v_cut end;
      if v_pin = 'cursor' and (v_curs->>'h') is distinct from encode(v_hash, 'hex') then
        raise exception 'the rules changed since this page was read: open the grid again'; end if;
      -- decision 122: a reader not cleared for everything reads the calculation made for their clearance, whose hidden
      -- inputs were read as approved; a cleared reader reads the full one
      -- a calculation is cached whole (every model of the scenario at once), so it exists when any of its rows does: a
      -- model with no cells in a reader's view (all its inputs hidden and nothing approved) reads as empty, not missing
      select max(c.as_of_tx) into v_tx from ul_cache.calc_cache c join ul.scenario s on s.tenant_id = c.tenant_id and s.scenario_id = c.scenario_id
       where c.tenant_id = b.tenant_id and s.code = sc and c.rule_set_hash = v_hash and c.workspace_id is null
         and c.view_clearance is not distinct from v_view and (v_tx is null or c.as_of_tx = v_tx);
      if v_tx is null and v_pin <> 'fresh' then
        raise exception 'model % in % has no calculation at the commit this read is pinned to: open the grid again', g->>'model', sc; end if;
      if v_tx is null then raise exception 'model % in % is not calculated under the rules in force%; the engine calculates it first', g->>'model', sc,
        case when v_view is not null then format(' for readers cleared to %s', v_view) else '' end; end if;
      if v_lim then
        v_hx := v_hx || jsonb_build_object(sc, (select max(c.hidden_tx) from ul_cache.calc_cache c join ul.scenario s on s.tenant_id = c.tenant_id
                  and s.scenario_id = c.scenario_id and s.code = sc where c.tenant_id = b.tenant_id and c.as_of_tx = v_tx and c.rule_set_hash = v_hash and c.workspace_id is null and c.view_clearance is not distinct from v_view));
      end if;
      -- decision 112: a fresh read serves a calculation only while nothing it read has changed since; a pinned read (cursor
      -- or cut) reads the calculation at its pin on purpose and is not checked
      if v_pin = 'fresh' then
        v_chg := ul.calc_inputs_changed_after(b.application_id, (select scenario_id from ul.scenario where tenant_id = b.tenant_id and code = sc), v_tx);
        if v_chg is not null then
          raise exception using errcode = 'UL409', message = format('model %s in %s was calculated at commit %s and its inputs changed at commit %s; the engine calculates it again',
                g->>'model', sc, v_tx, v_chg), detail = jsonb_build_object('model', g->>'model', 'scenario', sc, 'as_of_tx', v_tx, 'changed_tx', v_chg)::text;
        end if;
      end if;
      v_cx := v_cx || jsonb_build_object(sc, v_tx);
      as_of_tx := greatest(as_of_tx, v_tx);
      insert into _pv
      select coalesce((select jsonb_object_agg(d, case d when 'Entity' then ul.member_code(c.entity_id) when 'Account' then ul.member_code(c.account_id)
                                                 when 'Period' then p.label when 'Counterparty' then ul.member_code(c.counterparty_id)
                                                 when 'Unit' then (select code from ul.unit where tenant_id = c.tenant_id and unit_id = c.unit_id)
                                                 else case when ul.sensitivity_rank(c.sensitivity) > ul.sensitivity_rank(v_caller) then null
                                                      else (select ul.member_code(case dm.slot when 1 then c.d1 when 2 then c.d2 when 3 then c.d3 when 4 then c.d4
                                                            when 5 then c.d5 when 6 then c.d6 when 7 then c.d7 when 8 then c.d8 when 9 then c.d9 when 10 then c.d10 end)
                                                            from ul.dim dm where dm.tenant_id = c.tenant_id and dm.application_id = b.application_id and dm.code = d) end end)
              from jsonb_array_elements_text(rw) d), '{}')
             || case when v_ucol then '{}'::jsonb else jsonb_build_object('Unit', (select code from ul.unit where tenant_id = c.tenant_id and unit_id = c.unit_id)) end,
             (select string_agg(coalesce(case cc when 'Scenario' then sc when 'Period' then p.label when 'Entity' then ul.member_code(c.entity_id)
                                       when 'Account' then ul.member_code(c.account_id) when 'Counterparty' then ul.member_code(c.counterparty_id)
                                       when 'Unit' then (select code from ul.unit where tenant_id = c.tenant_id and unit_id = c.unit_id)
                                       else case when ul.sensitivity_rank(c.sensitivity) > ul.sensitivity_rank(v_caller) then null
                                            else (select ul.member_code(case dm.slot when 1 then c.d1 when 2 then c.d2 when 3 then c.d3 when 4 then c.d4
                                                  when 5 then c.d5 when 6 then c.d6 when 7 then c.d7 when 8 then c.d8 when 9 then c.d9 when 10 then c.d10 end)
                                                  from ul.dim dm where dm.tenant_id = c.tenant_id and dm.application_id = b.application_id and dm.code = cc) end end, ''),
                               ' | ' order by o) from unnest(cols) with ordinality u(cc, o)),
             c.amount::numeric, ul.sensitivity_rank(c.sensitivity) > ul.sensitivity_rank(v_caller),
             ul.member_code(c.account_id),
             -- decision 133: the cell of the ledger this row is, without its period (time is not folded here)
             case when v_ro <> '{}' then jsonb_build_object('Entity', c.entity_id, 'Counterparty', c.counterparty_id, 'Scenario', sc)
                  || coalesce((select jsonb_object_agg(v_slots[i], (array[c.d1, c.d2, c.d3, c.d4, c.d5, c.d6, c.d7, c.d8, c.d9, c.d10])[i])
                               from generate_series(1, 10) i where v_slots[i] is not null), '{}') end,
             (select code from ul.unit where tenant_id = c.tenant_id and unit_id = c.unit_id)
      from ul_cache.calc_cache c join ul.period p on p.tenant_id = c.tenant_id and p.period_id = c.period_id
      join ul.scenario s on s.tenant_id = c.tenant_id and s.scenario_id = c.scenario_id and s.code = sc
      where c.tenant_id = b.tenant_id and c.model_id = v_model and c.as_of_tx = v_tx and c.rule_set_hash = v_hash and c.workspace_id is null
        and c.view_clearance is not distinct from v_view and ul.scope_covers(v_scope, c.entity_id)
        and p.starts between (select starts from ul.period where tenant_id = b.tenant_id and label = v_from and grain = 'period')
                         and (select starts from ul.period where tenant_id = b.tenant_id and label = v_to and grain = 'period')
        and not exists (select 1 from jsonb_each(v_filters) f where not (f.value ? (case f.key when 'Entity' then ul.member_code(c.entity_id)
                         when 'Account' then ul.member_code(c.account_id) when 'Counterparty' then ul.member_code(c.counterparty_id)
                         else (select ul.member_code(case dm.slot when 1 then c.d1 when 2 then c.d2 when 3 then c.d3 when 4 then c.d4 when 5 then c.d5
                               when 6 then c.d6 when 7 then c.d7 when 8 then c.d8 when 9 then c.d9 when 10 then c.d10 end)
                               from ul.dim dm where dm.tenant_id = c.tenant_id and dm.application_id = b.application_id and dm.code = f.key) end)));
      -- decision 133: a recalculated account reads the model's inputs too; they are not in the cache (only calculated
      -- cells are), so they are read from the ledger at the commit the calculation was made at, to work the rule, and shown
      -- by no calculated grid
      v_inops := array(select ma.code from (select m.code from ul.model_account x join ul.member m on m.tenant_id = x.tenant_id and m.member_id = x.account_id
                                            where x.tenant_id = b.tenant_id and x.model_id = v_model and x.role = 'input' and x.tx_to is null) ma
                       where (not v_filters ? 'Account' or v_filters->'Account' ? ma.code)
                         and exists (select 1 from jsonb_each(v_ro) e where e.value->>'op' = 'recalc' and ma.code = any (ul.rollup_refs(e.value->'expr'))));
      v_hideops := v_hideops || v_inops;
      if cardinality(v_inops) > 0 then
        insert into _pv
        select coalesce((select jsonb_object_agg(d, case d when 'Entity' then x.entity when 'Account' then x.account when 'Period' then x.period
                                                   when 'Counterparty' then x.counterparty when 'Scenario' then sc when 'Unit' then x.unit else x.dims->>d end)
                         from jsonb_array_elements_text(rw) d), '{}') || case when v_ucol then '{}'::jsonb else jsonb_build_object('Unit', x.unit) end,
               (select string_agg(coalesce(case c when 'Scenario' then sc when 'Period' then x.period when 'Entity' then x.entity
                                         when 'Account' then x.account when 'Counterparty' then x.counterparty when 'Unit' then x.unit else x.dims->>c end, ''), ' | ' order by o)
                  from unnest(cols) with ordinality u(c, o)),
               x.amount, x.hidden_detail, x.account,
               jsonb_build_object('Entity', x.entity, 'Counterparty', x.counterparty, 'Scenario', sc) || coalesce(x.dims, '{}'), x.unit
        from ledger.grid(sc, v_from, v_to, (v_filters - 'Scenario' - 'Unit') || jsonb_build_object('Account', to_jsonb(v_inops)), v_tx) x
        where ul.scope_covers(v_scope, (select m.member_id from ul.member m join ul.dim dm on dm.tenant_id = m.tenant_id and dm.dim_id = m.dim_id
                                         and dm.application_id = b.application_id and dm.role = 'entity' where m.tenant_id = b.tenant_id and m.code = x.entity));
      end if;
    end if;
  end loop;
  -- decision 95: the read holds only if the commits at or below the pinned one are the ones counted when it began
  exit when coalesce(g->>'source', 'ledger') <> 'ledger';
  select count(*) into v_k2 from ul.commit_log l where l.tenant_id = b.tenant_id and l.tx <= v_cut;
  exit when v_k2 = v_k;
  if v_pin <> 'fresh' then raise exception 'the ledger changed at or below commit % during this read: open the grid again', v_cut; end if;
  v_try := v_try + 1;
  if v_try >= 3 then raise exception 'the ledger kept changing below the newest commit during this read: try again'; end if;
  select max(l.tx), count(*) into v_cut, v_k from ul.commit_log l where l.tenant_id = b.tenant_id;
  v_cut := coalesce(v_cut, 0); as_of_tx := v_cut;
  end loop;
  -- decision 133: fold the ledger cells under each grid cell, account by account. The parts of one ledger cell (flows,
  -- origins, books, periods) add; then the dimensions an account folds differently (agg_override), one at a time in
  -- dimension order; then the rest by the account's own way: sum; avg, min or max of the cells that have a value (an
  -- average rounded half-even to the unit); none: the value when one cell is under it, otherwise missing; first and last
  -- as none until hierarchy rows give members an order. A fold other than sum over detail the caller is not cleared for
  -- is missing (marked hidden): a single hidden total cannot be averaged or compared. A recalculated account is its
  -- rule worked again from the folded values of what the rule reads, in the same grid cell (decision 133's ratio rule)
  create temp table if not exists _lv (rk jsonb, ck text, acct text, un text, lk jsonb, v numeric, h bool, n int) on commit drop;
  create temp table if not exists _pa (rk jsonb, ck text, acct text, un text, s numeric, h bool, n int, pk jsonb) on commit drop;
  truncate _lv; truncate _pa;
  if v_ro = '{}' then
    insert into _pa select rk, ck, acct, max(un), sum(amt), bool_or(hid), 1, null from _pv group by rk, ck, acct;
  else
    insert into _lv select rk, ck, acct, max(un), lk, sum(amt), bool_or(hid), 1 from _pv group by rk, ck, acct, lk;
    for o in select e.key acct, d.key dim, d.value #>> '{}' op from jsonb_each(v_ro) e cross join lateral jsonb_each(e.value->'over') d
             where e.value->>'op' <> 'recalc' order by 1, 2 loop
      with x as (delete from _lv where acct = o.acct returning *)
      insert into _lv select x.rk, x.ck, x.acct, max(x.un), x.lk - o.dim,
             case when o.op <> 'sum' and bool_or(x.h) then null when o.op = 'sum' then sum(x.v) when o.op = 'avg' then ul.round_half_even(avg(x.v), 0)
                  when o.op = 'min' then min(x.v) when o.op = 'max' then max(x.v) when count(*) = 1 then max(x.v) end,
             bool_or(x.h), sum(x.n)
      from x group by x.rk, x.ck, x.acct, x.lk - o.dim;
    end loop;
    insert into _pa
    select l.rk, l.ck, l.acct, max(l.un),
           case coalesce(v_ro->l.acct->>'op', 'sum') when 'sum' then sum(l.v) when 'recalc' then null
                else case when bool_or(l.h) then null when v_ro->l.acct->>'op' = 'avg' then ul.round_half_even(avg(l.v), 0)
                          when v_ro->l.acct->>'op' = 'min' then min(l.v) when v_ro->l.acct->>'op' = 'max' then max(l.v)
                          when count(*) = 1 then max(l.v) end end,
           bool_or(l.h), sum(l.n), null
    from _lv l group by l.rk, l.ck, l.acct;
    -- recalculated accounts, each after the recalculated accounts it reads (a cycle between them reads as missing)
    if exists (select 1 from jsonb_each(v_ro) e where e.value->>'op' = 'recalc') then
      update _pa set pk = (rk - 'Account' - 'Unit') || jsonb_build_object('_c', (select string_agg(case when cols[i] in ('Account', 'Unit') then '' else c end,
                            ' | ' order by i) from unnest(string_to_array(ck, ' | ')) with ordinality u(c, i)));
      for i in 1..20 loop
        v_todo := array(select e.key from jsonb_each(v_ro) e where e.value->>'op' = 'recalc' and e.key <> all (v_did)
                          and not exists (select 1 from unnest(ul.rollup_refs(e.value->'expr')) r
                                          where v_ro->r->>'op' = 'recalc' and r <> all (v_did) and r <> e.key));
        exit when cardinality(v_todo) = 0;
        foreach k2 in array v_todo loop
          e2 := v_ro->k2->'expr';
          if e2 is not null and jsonb_typeof(e2) = 'array' and ul.rollup_evaluable(e2) then
            -- each value the rule reads: the folded value of that account in the same grid cell, in one unit (amounts in
            -- two currencies under one cell do not make a ratio until they are translated: missing)
            update _pa p set s = ul.unit_amount(ul.rollup_num(e2, coalesce(q.vals, '{}')), p.un), h = p.h or coalesce(q.h, false)
            from _pa p0 left join (select z.pk, jsonb_object_agg(z.acct, ul.unit_value(z.s, z.un)) vals, bool_or(z.h) h
                                   from (select pk, acct, case when count(distinct un) = 1 then sum(s) end s, max(un) un, bool_or(h) h
                                         from _pa where acct = any (ul.rollup_refs(e2)) group by pk, acct) z group by z.pk) q on q.pk = p0.pk
            where p.ctid = p0.ctid and p.acct = k2;
          end if;
        end loop;
        v_did := v_did || v_todo;
      end loop;
    end if;
  end if;
  -- sort:[{"by": "row:<dimension>" | "col:<column key>" | "variance:<delta|pct|favourable|favourable_pct>", "dir": "asc" | "desc"}]
  for srt in select * from jsonb_array_elements(coalesce(nullif(p_sort, 'null'::jsonb), '[]')) loop
    k := srt->>'by';
    if coalesce(srt->>'dir', 'asc') not in ('asc', 'desc') then raise exception 'sort direction is asc or desc'; end if;
    ord := ord || case when k like 'row:%' then format('t.row_key->>%L', substr(k, 5))
                       when k like 'col:%' then format('(t.cells->>%L)::numeric', substr(k, 5))
                       when k like 'variance:%' then format('(t.cells->''variance''->>%L)::numeric', substr(k, 10))
                       else null end || ' ' || coalesce(srt->>'dir', 'asc') || ' nulls last, ';
    if ord is null then raise exception 'sort by row:<dimension>, col:<column> or variance:<measure>'; end if;
  end loop;
  obs := g->'variance'->>'observed'; base := g->'variance'->>'baseline';
  return query execute format($q$
    with a as (select rk, ck, sum(s) s, bool_or(h) h, max(acct) acct from _pa where ($13::jsonb is null or $13::jsonb ? acct) and acct <> all ($14)
               group by rk, ck),
    r as (select rk, coalesce(jsonb_object_agg(ck, s) filter (where s is not null), '{}') cl, bool_or(h) h, max(acct) acct from a group by rk),
    t as (select r.rk row_key, case when %L is null then r.cl
                 else r.cl || jsonb_build_object('variance', (select to_jsonb(v) from ledger.variance((r.cl->>%L)::numeric,
                        (r.cl->>%L)::numeric, ul.grid_direction($6, r.rk->>'Account', $5)) v)) end cells, r.h
          from r),
    n as (select count(*)::int c from t),
    o as (select (row_number() over (order by %s t.row_key::text))::int rn, t.row_key, t.cells, t.h from t),
    pg as (select * from o where o.rn > $2 and o.rn <= $2 + $3),
    ks as (select distinct ck from a),
    st as (select pg.rn, jsonb_object_agg(ks.ck, ul.grid_cell_state($6, $7, $8, $9, pg.row_key, ks.ck, a.s, a.h, a.s is not null)) s
           from pg cross join ks left join a on a.rk = pg.row_key and a.ck = ks.ck group by pg.rn)
    select pg.rn, pg.row_key, pg.cells, n.c, pg.h, $1, $4, coalesce(st.s, '{}'),
           case when $2 + $3 < n.c then translate(encode(convert_to(($10 || jsonb_build_object('page', $11 + 1))::text, 'UTF8'), 'base64'), E'\n', '') end,
           $12
    from pg join n on true left join st on st.rn = pg.rn order by pg.rn $q$, obs, obs, base, ord)
  using as_of_tx, (p_page - 1) * sz, sz, v_read, coalesce(g->'variance'->'better', '{}'), b.application_id, g, cols,
        case when v_shown is null then v_filters else jsonb_set(v_filters, '{Account}', v_shown) end,
        jsonb_build_object('g', p_grid, 'v', v_defv, 'p', p_params - 'cursor' - 'cut', 's', coalesce(nullif(p_sort, 'null'::jsonb), '[]'), 'z', sz,
                           'cut', case when coalesce(g->>'source', 'ledger') = 'ledger' then v_cut end, 'k', v_k,
                           'cx', case when coalesce(g->>'source', 'ledger') <> 'ledger' then v_cx end,
                           'h', case when coalesce(g->>'source', 'ledger') <> 'ledger' then encode(v_hash, 'hex') end),
        p_page, case when v_lim then v_hx end, v_shown, v_hideops;
end $function$;

CREATE OR REPLACE FUNCTION ul.rollup_cond(e jsonb, v jsonb)
 RETURNS boolean
 LANGUAGE plpgsql
 IMMUTABLE
AS $function$
declare t text := e->>0; a numeric; b numeric; p bool; q bool;
begin
  case
  when t = 'not' then return not ul.rollup_cond(e->1, v);
  when t = 'and' then
    p := ul.rollup_cond(e->1, v);
    if p is false then return false; end if;
    q := ul.rollup_cond(e->2, v);
    return case when q is false then false when p is null or q is null then null else true end;
  when t = 'or' then
    p := ul.rollup_cond(e->1, v);
    if p is true then return true; end if;
    q := ul.rollup_cond(e->2, v);
    return case when q is true then true when p is null or q is null then null else false end;
  when t = 'ismissing' then return (ul.rollup_num(e->1, v) is null) <> coalesce((e->>2)::bool, false);
  when t = 'if' then
    p := ul.rollup_cond(e->1, v);
    return case when p is null then null when p then ul.rollup_cond(e->2, v) else ul.rollup_cond(e->3, v) end;
  when t = 'cmp' then
    a := ul.rollup_num(e->2, v); b := ul.rollup_num(e->3, v);
    if a is null or b is null then return null; end if;
    return case e->>1 when '=' then a = b when '<>' then a <> b when '<' then a < b when '<=' then a <= b when '>' then a > b else a >= b end;
  else
    a := ul.rollup_num(e, v);
    return case when a is null then null else a <> 0 end;
  end case;
end $function$;

revoke all on function ul.rollup_cond(e jsonb, v jsonb) from public;

grant execute on function ul.rollup_cond(e jsonb, v jsonb) to public;

grant execute on function ul.rollup_cond(e jsonb, v jsonb) to app;

grant execute on function ul.rollup_cond(e jsonb, v jsonb) to ledger_owner;

CREATE OR REPLACE FUNCTION ul.rollup_evaluable(e jsonb)
 RETURNS boolean
 LANGUAGE plpgsql
 IMMUTABLE
AS $function$
declare t text := e->>0;
begin
  if jsonb_typeof(e) <> 'array' then return false; end if;
  return case
    when t in ('num', 'missing') then true
    when t = 'ref' then jsonb_array_length(e) = 5 and e->2 = '{}'::jsonb and (e->>3)::int = 0 and not (e->>4)::bool
    when t in ('neg', 'not', 'round', 'ismissing') then ul.rollup_evaluable(e->1)
    when t in ('+', '-', '*', '/', 'and', 'or') then ul.rollup_evaluable(e->1) and ul.rollup_evaluable(e->2)
    when t = 'if' then ul.rollup_evaluable(e->1) and ul.rollup_evaluable(e->2) and ul.rollup_evaluable(e->3)
    when t = 'cmp' then ul.rollup_evaluable(e->2) and ul.rollup_evaluable(e->3)
    when t in ('min', 'max') then not exists (select 1 from jsonb_array_elements(e->1) a where not ul.rollup_evaluable(a))
    when t = 'call' then e->>1 in ('abs', 'sign', 'divide', 'ifmissing')
                         and not exists (select 1 from jsonb_array_elements(e->2) a where not ul.rollup_evaluable(a))
    else false end;
end $function$;

revoke all on function ul.rollup_evaluable(e jsonb) from public;

grant execute on function ul.rollup_evaluable(e jsonb) to public;

grant execute on function ul.rollup_evaluable(e jsonb) to app;

grant execute on function ul.rollup_evaluable(e jsonb) to ledger_owner;

CREATE OR REPLACE FUNCTION ul.rollup_num(e jsonb, v jsonb)
 RETURNS numeric
 LANGUAGE plpgsql
 IMMUTABLE
AS $function$
declare t text := e->>0; a numeric; b numeric; c bool;
begin
  case
  when t = 'num' then return ul.round_half_even((e->1->>0)::numeric, 40) / (e->1->>1)::numeric;
  when t = 'missing' then return null;
  when t = 'ref' then return (v->>(e->>1))::numeric;
  when t = 'neg' then return - ul.rollup_num(e->1, v);
  when t = 'round' then return ul.round_half_even(ul.round_half_even(ul.rollup_num(e->1, v), (e->>2)::int), 40);
  when t in ('min', 'max') then
    select case when t = 'min' then min(x) else max(x) end into a
    from (select ul.rollup_num(y, v) x from jsonb_array_elements(e->1) y) s;
    return a;
  when t = 'if' then
    c := ul.rollup_cond(e->1, v);
    return case when c is null then null when c then ul.rollup_num(e->2, v) else ul.rollup_num(e->3, v) end;
  when t in ('and', 'or', 'not', 'ismissing', 'cmp') then
    c := ul.rollup_cond(e, v);
    return case when c is null then null when c then 1 else 0 end;
  when t = 'call' then
    if e->>1 = 'ifmissing' then return coalesce(ul.rollup_num(e->2->0, v), ul.rollup_num(e->2->1, v)); end if;
    a := ul.rollup_num(e->2->0, v);
    if a is null then return null; end if;
    if e->>1 = 'abs' then return abs(a); end if;
    if e->>1 = 'sign' then return sign(a); end if;
    b := ul.rollup_num(e->2->1, v);                   -- divide
    return case when b is null or b = 0 then null else ul.round_half_even(a / b, 40) end;
  else
    a := ul.rollup_num(e->1, v); b := ul.rollup_num(e->2, v);
    if t in ('+', '-') then
      if a is null and b is null then return null; end if;
      return case t when '+' then coalesce(a, 0) + coalesce(b, 0) else coalesce(a, 0) - coalesce(b, 0) end;
    end if;
    if a is null or b is null then return null; end if;
    if t = '*' then return ul.round_half_even(a * b, 40); end if;
    return case when b = 0 then null else ul.round_half_even(a / b, 40) end;
  end case;
end $function$;

revoke all on function ul.rollup_num(e jsonb, v jsonb) from public;

grant execute on function ul.rollup_num(e jsonb, v jsonb) to public;

grant execute on function ul.rollup_num(e jsonb, v jsonb) to app;

grant execute on function ul.rollup_num(e jsonb, v jsonb) to ledger_owner;

CREATE OR REPLACE FUNCTION ul.rollup_ops(p_app integer, p_model text, p_date date)
 RETURNS TABLE(code text, op text, expr jsonb, by_dim jsonb)
 LANGUAGE sql
 STABLE
AS $function$
  with rl as (select d.code rule, d.body->'compiled'->'target'->>'account' acc, d.body->'compiled'->'target'->>'model' mdl,
                     d.body->'compiled'->>'rollup' ro, d.body->'compiled'->'expr' ex
              from ul.calc_definitions(p_app) d where d.kind = 'rule'),
  m as (select m.member_id, m.code, m.agg_op from ul.member m join ul.dim d on d.tenant_id = m.tenant_id and d.dim_id = m.dim_id
        where m.tenant_id = ul.t() and d.application_id = p_app and d.role = 'account'),
  o as (select a.member_id, jsonb_object_agg(case d.role when 'entity' then 'Entity' when 'counterparty' then 'Counterparty' else d.code end, a.op) by_dim
        from ul.agg_override a join ul.dim d on d.tenant_id = a.tenant_id and d.dim_id = a.dim_id
        where a.tenant_id = ul.t() and a.tx_to is null and a.valid @> p_date group by a.member_id),
  x as (select m.code, coalesce((select r.ro from rl r where r.acc = m.code and r.ro is not null
                                 order by (r.mdl is not distinct from p_model) desc, r.rule limit 1), m.agg_op) op,
               (select r.ex from rl r where r.acc = m.code order by (r.mdl is not distinct from p_model) desc, (r.ro is not null) desc, r.rule limit 1) expr,
               coalesce(o.by_dim, '{}') by_dim
        from m left join o on o.member_id = m.member_id)
  select code, op, expr, by_dim from x where op <> 'sum' or by_dim <> '{}' $function$;

revoke all on function ul.rollup_ops(p_app integer, p_model text, p_date date) from public;

grant execute on function ul.rollup_ops(p_app integer, p_model text, p_date date) to public;

grant execute on function ul.rollup_ops(p_app integer, p_model text, p_date date) to app;

grant execute on function ul.rollup_ops(p_app integer, p_model text, p_date date) to ledger_owner;

CREATE OR REPLACE FUNCTION ul.rollup_refs(e jsonb)
 RETURNS text[]
 LANGUAGE sql
 IMMUTABLE
AS $function$
  with recursive w(x) as (select e union all
    select c from w cross join lateral jsonb_array_elements(case when jsonb_typeof(w.x) = 'array' then w.x else '[]' end) c)
  select coalesce(array_agg(distinct x->>1), '{}') from w where jsonb_typeof(x) = 'array' and x->>0 = 'ref' $function$;

revoke all on function ul.rollup_refs(e jsonb) from public;

grant execute on function ul.rollup_refs(e jsonb) to public;

grant execute on function ul.rollup_refs(e jsonb) to app;

grant execute on function ul.rollup_refs(e jsonb) to ledger_owner;

CREATE OR REPLACE FUNCTION ul.unit_amount(p_value numeric, p_unit text)
 RETURNS numeric
 LANGUAGE sql
 STABLE
AS $function$
  select ul.round_half_even(p_value * power(10::numeric, u.scale) * case when u.kind = 'ratio' then 100 else 1 end, 0)
  from ul.unit u where u.tenant_id = ul.t() and u.code = p_unit $function$;

revoke all on function ul.unit_amount(p_value numeric, p_unit text) from public;

grant execute on function ul.unit_amount(p_value numeric, p_unit text) to public;

grant execute on function ul.unit_amount(p_value numeric, p_unit text) to app;

grant execute on function ul.unit_amount(p_value numeric, p_unit text) to ledger_owner;

CREATE OR REPLACE FUNCTION ul.unit_value(p_amount numeric, p_unit text)
 RETURNS numeric
 LANGUAGE sql
 STABLE
AS $function$
  select ul.round_half_even(p_amount, 40) / power(10::numeric, u.scale) / case when u.kind = 'ratio' then 100 else 1 end
  from ul.unit u where u.tenant_id = ul.t() and u.code = p_unit $function$;

revoke all on function ul.unit_value(p_amount numeric, p_unit text) from public;

grant execute on function ul.unit_value(p_amount numeric, p_unit text) to public;

grant execute on function ul.unit_value(p_amount numeric, p_unit text) to app;

grant execute on function ul.unit_value(p_amount numeric, p_unit text) to ledger_owner;
