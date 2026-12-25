-- Decision 122 (section 12 item 82, Pentatope's "Approved only", 2026-12-25 10:46): calculated grids, a calculation run as a
-- person and the consolidated reads take decision 121's rule. The calculation cache keeps a view per clearance
-- (view_clearance, hidden_tx; written by hand) and its identity index adds the view; a login reads as a person
-- (ul.as_person). Functions drafted by db/tools/migration_draft.py from a database at migration 0004 and a fresh build,
-- then read.
set search_path = ul, public;
set check_function_bodies = off;   -- functions refer to each other; pg_dump loads them the same way
alter table ul_cache.calc_cache add column view_clearance text, add column hidden_tx bigint;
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
  end if;
  sz := coalesce(p_page_size, (g->>'page_size')::int, 50);
  if sz not between 1 and 1000 or coalesce(p_page, 0) < 1 then raise exception 'a page is 1 to 1000 rows, pages count from 1'; end if;
  create temp table if not exists _pv (rk jsonb, ck text, amt numeric, hid bool, acct text) on commit drop;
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
             t.amt, t.hid, t.acc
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
                  group by 1, 2, 3, 4, 5 having sum(x.n) > 0) a
            join ul.period p on p.tenant_id = b.tenant_id and p.period_id = a.period_id
            join ul.unit un on un.tenant_id = b.tenant_id and un.unit_id = a.unit_id
            join ul.member me on me.tenant_id = b.tenant_id and me.member_id = a.entity_id
            join ul.member ma on ma.tenant_id = b.tenant_id and ma.member_id = a.account_id
            left join ul.member mc on mc.tenant_id = b.tenant_id and mc.member_id = nullif(a.cp_id, 0)) t
      where not exists (select 1 from jsonb_each(v_filters) f where not (f.value ? (case f.key when 'Entity' then t.ent when 'Account' then t.acc
                          when 'Counterparty' then t.cp when 'Scenario' then sc when 'Unit' then t.un end)));
      perform set_config('ul.clearance', v_caller, true);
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
             x.amount, x.hidden_detail, x.account
      from ledger.grid(sc, v_from, v_to, v_filters - 'Scenario' - 'Unit', v_cut) x
      where not v_filters ? 'Unit' or (v_filters->'Unit') ? x.unit;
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
             ul.member_code(c.account_id)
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
  -- sort: [{"by": "row:<dimension>" | "col:<column key>" | "variance:<delta|pct|favourable|favourable_pct>", "dir": "asc" | "desc"}]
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
    with a as (select rk, ck, sum(amt) s, bool_or(hid) h, max(acct) acct from _pv group by rk, ck),
    r as (select rk, jsonb_object_agg(ck, s) cl, bool_or(h) h, max(acct) acct from a group by rk),
    t as (select r.rk row_key, case when %L is null then r.cl
                 else r.cl || jsonb_build_object('variance', (select to_jsonb(v) from ledger.variance((r.cl->>%L)::numeric,
                        (r.cl->>%L)::numeric, ul.grid_direction($6, r.rk->>'Account', $5)) v)) end cells, r.h
          from r),
    n as (select count(*)::int c from t),
    o as (select (row_number() over (order by %s t.row_key::text))::int rn, t.row_key, t.cells, t.h from t),
    pg as (select * from o where o.rn > $2 and o.rn <= $2 + $3),
    ks as (select distinct ck from a),
    st as (select pg.rn, jsonb_object_agg(ks.ck, ul.grid_cell_state($6, $7, $8, $9, pg.row_key, ks.ck, a.s, a.h, a.rk is not null)) s
           from pg cross join ks left join a on a.rk = pg.row_key and a.ck = ks.ck group by pg.rn)
    select pg.rn, pg.row_key, pg.cells, n.c, pg.h, $1, $4, coalesce(st.s, '{}'),
           case when $2 + $3 < n.c then translate(encode(convert_to(($10 || jsonb_build_object('page', $11 + 1))::text, 'UTF8'), 'base64'), E'\n', '') end,
           $12
    from pg join n on true left join st on st.rn = pg.rn order by pg.rn $q$, obs, obs, base, ord)
  using as_of_tx, (p_page - 1) * sz, sz, v_read, coalesce(g->'variance'->'better', '{}'), b.application_id, g, cols, v_filters,
        jsonb_build_object('g', p_grid, 'v', v_defv, 'p', p_params - 'cursor' - 'cut', 's', coalesce(nullif(p_sort, 'null'::jsonb), '[]'), 'z', sz,
                           'cut', case when coalesce(g->>'source', 'ledger') = 'ledger' then v_cut end, 'k', v_k,
                           'cx', case when coalesce(g->>'source', 'ledger') <> 'ledger' then v_cx end,
                           'h', case when coalesce(g->>'source', 'ledger') <> 'ledger' then encode(v_hash, 'hex') end),
        p_page, case when v_lim then v_hx end;
end $function$;

CREATE OR REPLACE FUNCTION ul.bind_login()
 RETURNS ul.login_binding
 LANGUAGE plpgsql
 SET search_path TO 'pg_catalog', 'ul'
AS $function$
declare b ul.login_binding; c text; me name := ul.caller_login();
begin
  if me is null then raise exception 'gateway login % has no verified identity in this transaction (call ledger.assume first)', session_user; end if;
  perform set_config('ul.tenant', '00000000-0000-0000-0000-000000000000', true);
  select l.* into b from ul.login_binding l where l.login_name = me;
  if b.login_name is null then raise exception 'login % is not bound to an active principal', me; end if;
  perform set_config('ul.tenant', b.tenant_id::text, true);
  select clearance into c from ul.principal where tenant_id = b.tenant_id and principal_id = b.principal_id and active;
  if c is null then raise exception 'login % is not bound to an active principal', me; end if;
  perform set_config('ul.clearance', c, true);
  perform set_config('ul.as_person', 'on', true);     -- decision 122: a login always reads as a person
  if exists (select 1 from ul.principal where tenant_id = b.tenant_id and principal_id = b.principal_id and kind = 'agent') then
    -- decision 72: an agent reads only where it may explain, and writes nowhere (it proposes)
    perform set_config('ul.entity_scope', ul.scope_and(ul.entity_scope_for(b.principal_id, b.application_id),
                                                       ul.agent_scope_for(b.principal_id, b.application_id, 'explain')), true);
    perform set_config('ul.entity_write_scope', '{}', true);
  else
    perform set_config('ul.entity_scope', ul.entity_scope_for(b.principal_id, b.application_id), true);
    perform set_config('ul.entity_write_scope', ul.entity_write_scope_for(b.principal_id, b.application_id), true);
  end if;
  perform set_config('ul.tx', '', true);
  return b;
end $function$;

CREATE OR REPLACE FUNCTION ul.claim_by_slot(p_scenario integer, p_period integer, p_slot text, p_accounts integer[] DEFAULT NULL::integer[], p_extra text DEFAULT NULL::text)
 RETURNS TABLE(slot_member integer, account_id integer, extra_member integer, unit_id integer, amount numeric)
 LANGUAGE plpgsql
AS $function$
declare v_caller text := coalesce(nullif(current_setting('ul.clearance', true), ''), 'internal');
        v_sens text; v_view text := ul.reader_view(); v_h bigint;
begin
  -- a booked column: a slot d1..d10, or the conformed entity and counterparty columns (API usage by customer tier)
  if p_slot !~ '^(d([1-9]|10)|entity_id|counterparty_id)$' or (p_extra is not null and p_extra !~ '^(d([1-9]|10)|entity_id|counterparty_id)$') then
    raise exception 'slot must be d1..d10, entity_id or counterparty_id'; end if;
  select max(d.sensitivity) filter (where true) into v_sens from ul.dim d
   where d.tenant_id = ul.t() and d.slot in (case when p_slot ~ '^d' then substr(p_slot, 2)::int end,
                                             case when coalesce(p_extra, p_slot) ~ '^d' then substr(coalesce(p_extra, p_slot), 2)::int end)
     and ul.sensitivity_rank(d.sensitivity) > ul.sensitivity_rank(v_caller);
  if v_sens is not null then raise exception 'slot % is % data; this caller may read it only in aggregate', p_slot, v_sens; end if;
  -- decision 122: a person's totals take the claims more sensitive than them as at the newest approved snapshot only
  if v_view is not null then
    v_h := ul.hidden_cut(p_scenario, (select max(l.tx) from ul.commit_log l where l.tenant_id = ul.t())); end if;
  perform set_config('ul.clearance', 'restricted', true);
  return query execute format(
    'select c.%I, c.account_id, %s, c.unit_id::int, sum(c.amount)::numeric from ul.claim c
      where c.tenant_id = ul.t() and c.scenario_id = $1 and c.period_id = $2 and c.workspace_id is null
        and ($3::int[] is null or c.account_id = any($3))
        and ($4::text is null or ul.sensitivity_rank(c.sensitivity) <= ul.sensitivity_rank($4) or c.tx <= $5) group by 1, 2, 3, 4',
    p_slot, coalesce(quote_ident(p_extra), 'null::int')) using p_scenario, p_period, p_accounts, v_view, v_h;
  perform set_config('ul.clearance', v_caller, true);
end $function$;

CREATE OR REPLACE FUNCTION ul.claim_driver(p_scenario integer, p_through date, p_role text)
 RETURNS TABLE(entity_id integer, account_id integer, counterparty_id integer, unit_id integer, period_id integer, amount numeric)
 LANGUAGE plpgsql
AS $function$
declare v_caller text := coalesce(nullif(current_setting('ul.clearance', true), ''), 'internal'); v_view text := ul.reader_view();
begin
  perform set_config('ul.clearance', 'restricted', true);
  return query
    select t.entity_id, t.account_id, nullif(t.counterparty_id, 0), t.unit_id::int, t.period_id, sum(t.amount)::numeric
    from ul.tb_rows(p_scenario, v_view) t     -- decision 122: a reader's hidden detail as approved
    join ul.period p on p.tenant_id = ul.t() and p.period_id = t.period_id
    join ul.account_class a on a.tenant_id = ul.t() and a.account_id = t.account_id and a.tx_to is null
    where p.starts <= p_through and a.statement_class = 'statistical' and a.consol_role = p_role
    group by 1, 2, 3, 4, 5
    having sum(t.amount) <> 0;
  perform set_config('ul.clearance', v_caller, true);
end $function$;

CREATE OR REPLACE FUNCTION ul.claim_tb(p_scenario integer, p_through date, p_fy integer, p_books integer[] DEFAULT NULL::integer[])
 RETURNS TABLE(entity_id integer, account_id integer, flow_id integer, counterparty_id integer, unit_id integer, period_id integer, amount numeric)
 LANGUAGE plpgsql
AS $function$
-- Reads the maintained totals (ul.tb_total, part 25) plus the unmerged write log in one snapshot, not the claims:
-- the same numbers (the totals are kept by the claim and retraction triggers in the same statement; t08 compares
-- them with a scan of the claims at 3.7M claims), at the cost of the TB grain instead of the claim count.
-- P&L of fiscal year p_fy is read as booked; P&L of earlier years is read as retained earnings (the year-end
-- close is derived on read, never booked), so the trial balance balances in any year. p_fy null: every year's
-- P&L as booked (the consolidation reads it month by month and closes each year itself).
declare v_caller text := coalesce(nullif(current_setting('ul.clearance', true), ''), 'internal');
        v_re int; v_view text := ul.reader_view();
begin
  perform set_config('ul.clearance', 'restricted', true);
  select min(c.account_id) into v_re from ul.account_class c
   where c.tenant_id = ul.t() and c.consol_role = 'retained_earnings' and c.tx_to is null;
  return query
    select t.entity_id,
           case when p_fy is not null and a.statement_class in ('revenue','expense') and p.fiscal_year < p_fy
                then v_re else t.account_id end,
           t.flow_id, t.counterparty_id, t.unit_id::int, t.period_id, sum(t.amount)::numeric
    from ul.tb_rows(p_scenario, v_view) t      -- decision 122: a reader's hidden detail as approved
    join ul.period p on p.tenant_id = ul.t() and p.period_id = t.period_id
    join ul.account_class a on a.tenant_id = ul.t() and a.account_id = t.account_id and a.tx_to is null
    where p.starts <= p_through
      and a.statement_class <> 'statistical'
      and (p_fy is null or a.statement_class not in ('revenue','expense') or p.fiscal_year = p_fy or v_re is not null)
      and (p_books is null or (case when t.book_id = 0 then -1 else t.book_id end) = any (p_books))
    group by 1, 2, 3, 4, 5, 6
    having sum(t.amount) <> 0;
  perform set_config('ul.clearance', v_caller, true);
end $function$;

CREATE OR REPLACE FUNCTION ul.reader_view()
 RETURNS text
 LANGUAGE sql
 STABLE PARALLEL SAFE
AS $function$
  select v from (select coalesce(nullif(current_setting('ul.clearance', true), ''), 'internal') v) x
  where current_setting('ul.as_person', true) = 'on' and ul.sensitivity_rank(v) < ul.sensitivity_rank('restricted') $function$;

revoke all on function ul.reader_view() from public;

grant execute on function ul.reader_view() to public;

grant execute on function ul.reader_view() to app;

grant execute on function ul.reader_view() to ledger_owner;

CREATE OR REPLACE FUNCTION ul.tb_cells(p_scenario integer, p_through date)
 RETURNS TABLE(period_id integer, entity_id integer, account_id integer, flow_id integer, counterparty_id integer, book_id integer, unit_id integer, amount bigint, n bigint)
 LANGUAGE plpgsql
AS $function$
declare v_caller text := coalesce(nullif(current_setting('ul.clearance', true), ''), 'internal'); v_view text := ul.reader_view();
begin
  perform set_config('ul.clearance', 'restricted', true);
  return query
    select t.period_id, t.entity_id, t.account_id, t.flow_id, t.counterparty_id, t.book_id, t.unit_id::int, t.amount, t.n
    from ul.tb_rows(p_scenario, v_view) t     -- decision 122: a reader's hidden detail as approved
    join ul.period p on p.tenant_id = ul.t() and p.period_id = t.period_id
    join ul.account_class a on a.tenant_id = ul.t() and a.account_id = t.account_id and a.tx_to is null
    where p.starts <= p_through and a.statement_class <> 'statistical';
  perform set_config('ul.clearance', v_caller, true);
end $function$;

CREATE OR REPLACE FUNCTION ul.tb_rows(p_scenario integer, p_view text)
 RETURNS TABLE(period_id integer, entity_id integer, account_id integer, flow_id integer, counterparty_id integer, book_id integer, unit_id smallint, amount bigint, n bigint)
 LANGUAGE plpgsql
AS $function$
declare v_h bigint;
begin
  if p_view is not null then
    v_h := ul.hidden_cut(p_scenario, (select max(l.tx) from ul.commit_log l where l.tenant_id = ul.t()));
  end if;
  return query
    select x.period_id, x.entity_id, x.account_id, x.flow_id, x.counterparty_id, x.book_id, x.unit_id, x.amount, x.n
    from ul.tb_total x where x.tenant_id = ul.t() and x.scenario_id = p_scenario
      and (p_view is null or v_h is not null or ul.sensitivity_rank(x.sensitivity) <= ul.sensitivity_rank(p_view))
    union all
    select x.period_id, x.entity_id, x.account_id, x.flow_id, x.counterparty_id, x.book_id, x.unit_id, x.amount, 1::bigint
    from ul.tb_write_log x where x.tenant_id = ul.t() and x.scenario_id = p_scenario
      and (p_view is null or v_h is not null or ul.sensitivity_rank(x.sensitivity) <= ul.sensitivity_rank(p_view))
    union all
    select c.period_id, c.entity_id, c.account_id, c.flow_id, coalesce(c.counterparty_id, 0), coalesce(c.book_id, 0), c.unit_id, -c.amount, -1::bigint
    from ul.claim c where p_view is not null and v_h is not null and c.tenant_id = ul.t() and c.tx > v_h and c.scenario_id = p_scenario
      and c.workspace_id is null and ul.sensitivity_rank(c.sensitivity) > ul.sensitivity_rank(p_view)
    union all
    select c.period_id, c.entity_id, c.account_id, c.flow_id, coalesce(c.counterparty_id, 0), coalesce(c.book_id, 0), c.unit_id, c.amount, 1::bigint
    from ul.claim_retraction r join ul.claim c on c.tenant_id = r.tenant_id and c.scenario_class = r.scenario_class
      and c.fiscal_year = r.fiscal_year and c.claim_id = r.claim_id
    where p_view is not null and v_h is not null and r.tenant_id = ul.t() and r.tx > v_h and c.scenario_id = p_scenario
      and c.workspace_id is null and ul.sensitivity_rank(c.sensitivity) > ul.sensitivity_rank(p_view);
end $function$;

revoke all on function ul.tb_rows(p_scenario integer, p_view text) from public;

grant execute on function ul.tb_rows(p_scenario integer, p_view text) to public;

grant execute on function ul.tb_rows(p_scenario integer, p_view text) to app;

grant execute on function ul.tb_rows(p_scenario integer, p_view text) to ledger_owner;

drop index ul_cache.calc_cache_identity;

CREATE UNIQUE INDEX calc_cache_identity ON ul_cache.calc_cache USING btree (tenant_id, model_id, scenario_id, as_of_tx, rule_set_hash, workspace_id, view_clearance, cell_hash) NULLS NOT DISTINCT;
