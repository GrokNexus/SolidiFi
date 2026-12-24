-- Draft written by db/tools/migration_draft.py. Read it before committing it.
set search_path = ul, public;
set check_function_bodies = off;   -- functions refer to each other; pg_dump loads them the same way
drop function ledger.explain_cell(p_scenario text, p_period text, p_cell jsonb, p_cut bigint);

drop function ul.calc_rules_hash(p_app integer);

CREATE OR REPLACE FUNCTION ledger.explain_cell(p_scenario text, p_period text, p_cell jsonb, p_cut bigint DEFAULT NULL::bigint, p_limit integer DEFAULT 1000)
 RETURNS TABLE(claim_id bigint, tx bigint, committed_at timestamp with time zone, posted_by text, request uuid, kind text, origin text, amount numeric, journal uuid, load_batch uuid, source_row bigint, hidden_detail boolean)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'ul', 'pg_temp'
AS $function$
#variable_conflict use_column
declare b ul.login_binding := ul.bind_login(); sc int; cls text; per int; fy smallint; f jsonb;
begin
  if jsonb_typeof(p_cell) is distinct from 'object' or exists (select 1 from jsonb_each(p_cell) e where jsonb_typeof(e.value) <> 'string')
     or not exists (select 1 from ul.dim d where d.tenant_id = b.tenant_id and d.application_id = b.application_id and d.role = 'entity' and p_cell ? d.code)
     or not exists (select 1 from ul.dim d where d.tenant_id = b.tenant_id and d.application_id = b.application_id and d.role = 'account' and p_cell ? d.code) then
    raise exception 'a cell names at least its entity and account: {dimension code: member code}'; end if;
  select scenario_id, scenario_class into sc, cls from ul.scenario where tenant_id = b.tenant_id and application_id = b.application_id and code = p_scenario;
  select period_id, fiscal_year into per, fy from ul.period where tenant_id = b.tenant_id and label = p_period and grain = 'period';
  if sc is null or per is null then raise exception 'no scenario % or period %', p_scenario, p_period; end if;
  if p_limit is null or p_limit < 1 or p_limit > 10000 then raise exception 'p_limit is from 1 to 10000 lines'; end if;
  select jsonb_object_agg(e.key, jsonb_build_array(e.value)) into f from jsonb_each(p_cell) e;
  return query
  with gr as (select * from ledger.grid(p_scenario, p_period, p_period, f, p_cut)),
  cl as (select c.claim_id, c.tx, c.kind, c.origin_id, c.amount, c.journal_id, c.load_batch_id, c.source_row,
                row_number() over (order by c.tx, c.claim_id) rn
         from gr cross join unnest(gr.source_claims) id
         join ul.claim c on c.tenant_id = b.tenant_id and c.scenario_class = cls and c.fiscal_year = fy and c.scenario_id = sc
                        and c.period_id = per and c.claim_id = id
         where not gr.hidden_detail)
  (select c.claim_id, c.tx, l.at, p.display_name, r.request_id, c.kind, ul.member_code(c.origin_id), c.amount::numeric,
          c.journal_id, c.load_batch_id, c.source_row, false
   from cl c
   join ul.commit_log l on l.tenant_id = b.tenant_id and l.tx = c.tx
   left join ul.principal p on p.tenant_id = l.tenant_id and p.principal_id = l.actor_id
   left join ul.receipt r on r.tenant_id = b.tenant_id and r.tx = c.tx
   where c.rn <= p_limit
   order by c.tx, c.claim_id)
  union all
  select null, null, null, null, null, 'more detail', null, sum(cl.amount)::numeric, null, null, count(*), false
  from cl where cl.rn > p_limit having count(*) > 0
  union all
  select null, null, null, null, null, 'hidden detail', null, sum(gr.amount), null, null, null, true
  from gr where gr.hidden_detail having count(*) > 0;
end $function$;

alter function ledger.explain_cell(p_scenario text, p_period text, p_cell jsonb, p_cut bigint, p_limit integer) owner to ledger_owner;

revoke all on function ledger.explain_cell(p_scenario text, p_period text, p_cell jsonb, p_cut bigint, p_limit integer) from public;

grant execute on function ledger.explain_cell(p_scenario text, p_period text, p_cell jsonb, p_cut bigint, p_limit integer) to ledger_login;

CREATE OR REPLACE FUNCTION ledger.pivot(p_grid text, p_params jsonb DEFAULT '{}'::jsonb, p_sort jsonb DEFAULT '[]'::jsonb, p_page integer DEFAULT 1, p_page_size integer DEFAULT NULL::integer)
 RETURNS TABLE(row_no integer, row_key jsonb, cells jsonb, total_rows integer, hidden_detail boolean, as_of_tx bigint, read_from text, cell_states jsonb, next_cursor text)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'ul', 'pg_temp'
AS $function$
#variable_conflict use_column
declare b ul.login_binding := ul.bind_login(); g jsonb; sc text; v_from text; v_to text; v_filters jsonb; rw jsonb; colk text; sz int;
        cols text[]; v_tb bool; v_read text; v_sc int; p0 date; p1 date; v_pids int[]; v_cp bool; v_drop text[]; v_fe int[]; v_fa int[]; tbdims text[] := array['Period', 'Scenario', 'Entity', 'Account', 'Counterparty'];
        v_tx bigint; v_model int; v_hash bytea; srt jsonb; ord text := ''; k text; v_caller text := current_setting('ul.clearance', true);
        v_scope text := current_setting('ul.entity_scope', true); obs text; base text;
        v_cut bigint; v_k bigint; v_k2 bigint; v_chg bigint; v_curs jsonb; v_pin text := 'fresh'; v_try int := 0; v_defv int; v_cx jsonb := '{}';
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
  truncate _pv;
  for sc in select jsonb_array_elements_text(g->'scenarios') loop
    if v_filters ? 'Scenario' and not (v_filters->'Scenario') ? sc then continue; end if;
    if v_tb then
      select scenario_id into v_sc from ul.scenario where tenant_id = b.tenant_id and application_id = b.application_id and code = sc;
      if v_sc is null then raise exception 'no scenario %', sc; end if;
      -- every total in scope whatever its sensitivity: sensitivity hides grain, never money, and the TB grain names no
      -- custom dimension, so a total the caller is not cleared for is counted and its row marked hidden_detail
      perform set_config('ul.clearance', 'restricted', true);
      -- summed by ids at the grain the grid shows, then named by one join (not a lookup per total). A total is kept
      -- while it has live claims (n > 0), so claims that net to zero read as 0 and only a total with none is missing
      -- (decision 92; it was dropped whenever its amount was zero, which made a real zero read as missing)
      insert into _pv
      select jsonb_build_object('Entity', t.ent, 'Account', t.acc, 'Period', t.per, 'Counterparty', t.cp, 'Scenario', sc) - v_drop,
             concat_ws(' | ', case cols[1] when 'Entity' then t.ent when 'Account' then t.acc when 'Period' then t.per when 'Counterparty' then coalesce(t.cp, '') when 'Scenario' then sc end,
                              case cols[2] when 'Entity' then t.ent when 'Account' then t.acc when 'Period' then t.per when 'Counterparty' then coalesce(t.cp, '') when 'Scenario' then sc end,
                              case cols[3] when 'Entity' then t.ent when 'Account' then t.acc when 'Period' then t.per when 'Counterparty' then coalesce(t.cp, '') when 'Scenario' then sc end,
                              case cols[4] when 'Entity' then t.ent when 'Account' then t.acc when 'Period' then t.per when 'Counterparty' then coalesce(t.cp, '') when 'Scenario' then sc end),
             t.amt, t.hid, t.acc
      from (select p.label per, me.code ent, ma.code acc, mc.code cp, a.amt, a.hid
            from (select x.period_id, x.entity_id, x.account_id, case when v_cp then x.counterparty_id else 0 end cp_id,
                         sum(x.amount)::numeric amt, bool_or(ul.sensitivity_rank(x.sensitivity) > ul.sensitivity_rank(v_caller)) hid
                  from (select period_id, entity_id, account_id, counterparty_id, sensitivity, amount, n from ul.tb_total
                        where tenant_id = b.tenant_id and scenario_id = v_sc
                        union all
                        select period_id, entity_id, account_id, counterparty_id, sensitivity, amount, n from ul.tb_write_log
                        where tenant_id = b.tenant_id and scenario_id = v_sc
                        -- decision 95: the totals as at the pinned commit are today's totals less every claim committed after it,
                        -- plus every claim retracted after it (in the same snapshot, so exact; empty when the commit is the newest)
                        union all
                        select c.period_id, c.entity_id, c.account_id, coalesce(c.counterparty_id, 0), c.sensitivity, -c.amount, -1 from ul.claim c
                        where c.tenant_id = b.tenant_id and c.tx > v_cut and c.scenario_id = v_sc and c.workspace_id is null
                        union all
                        select c.period_id, c.entity_id, c.account_id, coalesce(c.counterparty_id, 0), c.sensitivity, c.amount, 1
                        from ul.claim_retraction r join ul.claim c on c.tenant_id = r.tenant_id and c.scenario_class = r.scenario_class
                          and c.fiscal_year = r.fiscal_year and c.claim_id = r.claim_id
                        where r.tenant_id = b.tenant_id and r.tx > v_cut and c.scenario_id = v_sc and c.workspace_id is null) x
                  where x.period_id = any (v_pids) and (v_fe is null or x.entity_id = any (v_fe)) and (v_fa is null or x.account_id = any (v_fa))
                  group by 1, 2, 3, 4 having sum(x.n) > 0) a
            join ul.period p on p.tenant_id = b.tenant_id and p.period_id = a.period_id
            join ul.member me on me.tenant_id = b.tenant_id and me.member_id = a.entity_id
            join ul.member ma on ma.tenant_id = b.tenant_id and ma.member_id = a.account_id
            left join ul.member mc on mc.tenant_id = b.tenant_id and mc.member_id = nullif(a.cp_id, 0)) t
      where not exists (select 1 from jsonb_each(v_filters) f where not (f.value ? (case f.key when 'Entity' then t.ent when 'Account' then t.acc
                          when 'Counterparty' then t.cp when 'Scenario' then sc end)));
      perform set_config('ul.clearance', v_caller, true);
    elsif coalesce(g->>'source', 'ledger') = 'ledger' then
      insert into _pv
      select (select jsonb_object_agg(d, case d when 'Entity' then x.entity when 'Account' then x.account when 'Period' then x.period
                                                 when 'Counterparty' then x.counterparty when 'Scenario' then sc else x.dims->>d end) from jsonb_array_elements_text(rw) d),
             (select string_agg(coalesce(case c when 'Scenario' then sc when 'Period' then x.period when 'Entity' then x.entity
                                       when 'Account' then x.account when 'Counterparty' then x.counterparty else x.dims->>c end, ''), ' | ' order by o)
                from unnest(cols) with ordinality u(c, o)),
             x.amount, x.hidden_detail, x.account
      from ledger.grid(sc, v_from, v_to, v_filters - 'Scenario', v_cut) x;
    else
      select model_id into v_model from ul.model where tenant_id = b.tenant_id and application_id = b.application_id and code = g->>'model';
      v_hash := ul.calc_rules_hash(b.application_id);
      -- decision 95: a cursor reads the calculation its first page read; an explicit cut reads the calculation made at that commit
      v_tx := case when v_pin = 'cursor' then (v_cx->>sc)::bigint when v_pin = 'cut' then v_cut end;
      if v_pin = 'cursor' and (v_curs->>'h') is distinct from encode(v_hash, 'hex') then
        raise exception 'the rules changed since this page was read: open the grid again'; end if;
      select max(c.as_of_tx) into v_tx from ul_cache.calc_cache c join ul.scenario s on s.tenant_id = c.tenant_id and s.scenario_id = c.scenario_id
       where c.tenant_id = b.tenant_id and c.model_id = v_model and s.code = sc and c.rule_set_hash = v_hash and c.workspace_id is null
         and (v_tx is null or c.as_of_tx = v_tx);
      if v_tx is null and v_pin <> 'fresh' then
        raise exception 'model % in % has no calculation at the commit this read is pinned to: open the grid again', g->>'model', sc; end if;
      if v_tx is null then raise exception 'model % in % is not calculated under the rules in force; the engine calculates it first', g->>'model', sc; end if;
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
      select (select jsonb_object_agg(d, case d when 'Entity' then ul.member_code(c.entity_id) when 'Account' then ul.member_code(c.account_id)
                                                 when 'Period' then p.label when 'Counterparty' then ul.member_code(c.counterparty_id)
                                                 else case when ul.sensitivity_rank(c.sensitivity) > ul.sensitivity_rank(v_caller) then null
                                                      else (select ul.member_code(case dm.slot when 1 then c.d1 when 2 then c.d2 when 3 then c.d3 when 4 then c.d4
                                                            when 5 then c.d5 when 6 then c.d6 when 7 then c.d7 when 8 then c.d8 when 9 then c.d9 when 10 then c.d10 end)
                                                            from ul.dim dm where dm.tenant_id = c.tenant_id and dm.application_id = b.application_id and dm.code = d) end end)
              from jsonb_array_elements_text(rw) d),
             (select string_agg(coalesce(case cc when 'Scenario' then sc when 'Period' then p.label when 'Entity' then ul.member_code(c.entity_id)
                                       when 'Account' then ul.member_code(c.account_id) when 'Counterparty' then ul.member_code(c.counterparty_id)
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
        and ul.scope_covers(v_scope, c.entity_id)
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
           case when $2 + $3 < n.c then translate(encode(convert_to(($10 || jsonb_build_object('page', $11 + 1))::text, 'UTF8'), 'base64'), E'\n', '') end
    from pg join n on true left join st on st.rn = pg.rn order by pg.rn $q$, obs, obs, base, ord)
  using as_of_tx, (p_page - 1) * sz, sz, v_read, coalesce(g->'variance'->'better', '{}'), b.application_id, g, cols, v_filters,
        jsonb_build_object('g', p_grid, 'v', v_defv, 'p', p_params - 'cursor' - 'cut', 's', coalesce(nullif(p_sort, 'null'::jsonb), '[]'), 'z', sz,
                           'cut', case when coalesce(g->>'source', 'ledger') = 'ledger' then v_cut end, 'k', v_k,
                           'cx', case when coalesce(g->>'source', 'ledger') <> 'ledger' then v_cx end,
                           'h', case when coalesce(g->>'source', 'ledger') <> 'ledger' then encode(v_hash, 'hex') end),
        p_page;
end $function$;

CREATE OR REPLACE FUNCTION ledger.spread_to_children(p_request uuid, p_cell jsonb, p_total bigint, p_spread_profile text DEFAULT NULL::text, p_evidence jsonb DEFAULT NULL::jsonb)
 RETURNS bigint
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'ul', 'pg_temp'
AS $function$
declare b ul.login_binding := ul.bind_login(); v_over text := p_cell->>'over'; dv ul.dim; v_lt int; v_par int; v_pend date; v_per ul.period;
        prof jsonb; basis text; v_ref text; v_yb int; k text; filt jsonb := '{}'; cellmap jsonb := '{}'; v_rest bigint := 0;
        v_lines jsonb; v_w numeric[]; v_ids text[]; v_cur bigint[]; n int; v_entd text; v_accd text; v_ask jsonb; prev record;
        is_agent bool := exists (select 1 from ul.principal p where p.tenant_id = b.tenant_id and p.principal_id = b.principal_id and p.kind = 'agent');
begin
  if p_request is null or p_total is null or jsonb_typeof(p_cell) is distinct from 'object' or v_over is null then
    raise exception 'a spread needs a request id, a cell with "over" (the dimension to spread across) and a total'; end if;
  -- a retry: the lines depend on what the leaves hold, which the first call changed, so the request is matched on what
  -- was asked (kept in the receipt's evidence), not on the lines
  v_ask := jsonb_build_object('spread', jsonb_build_object('cell', p_cell, 'total', p_total, 'profile', p_spread_profile));
  select r.body, r.tx, l.actor_id into prev from ul.receipt r join ul.commit_log l on l.tenant_id = r.tenant_id and l.tx = r.tx
   where r.tenant_id = b.tenant_id and r.request_id = p_request;
  if found then
    if prev.body->'evidence'->'spread' is distinct from v_ask->'spread' or prev.actor_id <> b.principal_id then
      raise exception 'request % was already used for another submission', p_request using errcode = 'UL422'; end if;
    return prev.tx;
  end if;
  select code into v_entd from ul.dim where tenant_id = b.tenant_id and application_id = b.application_id and role = 'entity';
  select code into v_accd from ul.dim where tenant_id = b.tenant_id and application_id = b.application_id and role = 'account';
  select * into v_per from ul.period where tenant_id = b.tenant_id and label = p_cell->>'period' order by (grain = 'period') limit 1;
  if v_per.period_id is null then raise exception 'no period %', p_cell->>'period'; end if;
  v_pend := v_per.ends;
  -- decision 107: lock the cell's edit key before anything is read, so a second spread of the same parent (or any write
  -- to its account) waits and then reads what the first wrote. Spread over Account: the leaf accounts, locked below
  if v_over not in (v_accd, v_entd) then
    perform ul.lock_edit_keys(array[ul.edit_key(b.tenant_id,
      (select scenario_id from ul.scenario where tenant_id = b.tenant_id and application_id = b.application_id and code = p_cell->>'scenario'),
      ul.role_member(b.application_id, 'entity', p_cell->>'entity'), ul.role_member(b.application_id, 'account', p_cell->>'account'))]);
  end if;
  -- the profile
  if p_spread_profile is null or p_spread_profile in ('existing', 'even') then prof := jsonb_build_object('basis', coalesce(p_spread_profile, 'existing'));
  else
    select body into prof from ul.definition where tenant_id = b.tenant_id and application_id = b.application_id and kind = 'spread_profile'
       and code = p_spread_profile and status = 'active' and tx_to is null;
    if prof is null then raise exception 'no spread profile %', p_spread_profile; end if;
  end if;
  basis := coalesce(prof->>'basis', 'existing');
  if basis not in ('existing', 'even', 'reference', 'weights') then raise exception 'a spread profile''s basis is existing, even, reference or weights'; end if;
  v_ref := coalesce(prof->>'scenario', p_cell->>'scenario'); v_yb := coalesce((prof->>'years_back')::int, 0);
  create temp table if not exists _sp (id text, per text, ok bool, cur bigint, w numeric, ref_per text) on commit drop;
  truncate _sp;
  -- the fixed part of the cell, as filters (for reading) and as a cell (for valid_members)
  filt := jsonb_build_object(v_entd, jsonb_build_array(p_cell->>'entity'), v_accd, jsonb_build_array(p_cell->>'account'));
  cellmap := jsonb_build_object(v_entd, p_cell->>'entity', v_accd, p_cell->>'account');
  for k in select jsonb_object_keys(coalesce(p_cell->'dims', '{}')) loop
    filt := filt || jsonb_build_object(k, jsonb_build_array(p_cell->'dims'->>k));
    cellmap := cellmap || jsonb_build_object(k, p_cell->'dims'->>k);
  end loop;
  if v_over = 'Period' then
    if v_per.grain = 'period' then raise exception 'period % has no months under it', v_per.label; end if;
    insert into _sp select p.label, p.label, true, 0, null,
           (select r.label from ul.period r where r.tenant_id = p.tenant_id and r.calendar_id = p.calendar_id and r.grain = 'period'
              and r.starts = (p.starts - make_interval(years => v_yb))::date)
    from ul.period p where p.tenant_id = b.tenant_id and p.calendar_id = v_per.calendar_id and p.grain = 'period' and p.starts between v_per.starts and v_per.ends;
    update _sp s set cur = coalesce((select sum(x.amount)::bigint from ledger.grid(p_cell->>'scenario', s.per, s.per, filt) x), 0);
  else
    select * into dv from ul.dim where tenant_id = b.tenant_id and application_id = b.application_id and code = v_over;
    if dv.dim_id is null or ul.dim_column(dv.dim_id) is null then raise exception 'no booked dimension %', v_over; end if;
    if v_per.grain <> 'period' then raise exception 'spread over % in one month at a time; a quarter or year spreads over Period', v_over; end if;
    v_par := (select member_id from ul.member where tenant_id = b.tenant_id and dim_id = dv.dim_id
              and code = case dv.role when 'entity' then p_cell->>'entity' when 'account' then p_cell->>'account' else p_cell->'dims'->>v_over end);
    if v_par is null then raise exception 'the cell names no member of % to spread from', v_over; end if;
    select min(t.link_type_id), count(*) into v_lt, n from ul.link_type t where t.tenant_id = b.tenant_id and t.application_id = b.application_id
       and t.from_dim_id = dv.dim_id and t.semantic = 'hierarchy' and (p_cell->>'hierarchy' is null or t.code = p_cell->>'hierarchy');
    if n = 0 then raise exception 'no hierarchy % on %', coalesce(p_cell->>'hierarchy', ''), v_over; end if;
    if n > 1 then raise exception '% has % hierarchies: name one as "hierarchy" (%)', v_over, n,
      (select string_agg(code, ', ' order by code) from ul.link_type where tenant_id = b.tenant_id and application_id = b.application_id and from_dim_id = dv.dim_id and semantic = 'hierarchy'); end if;
    insert into _sp select ul.member_code(c.descendant_id), v_per.label, false, 0, null, v_per.label
    from ul.closure(v_lt, v_pend) c
    where c.ancestor_id = v_par and not exists (select 1 from ul.closure(v_lt, v_pend) d where d.ancestor_id = c.descendant_id);
    if not exists (select 1 from _sp) then raise exception '% has no members under it in %', ul.member_code(v_par), v_over; end if;
    if v_over in (v_accd, v_entd) then          -- the leaves are accounts or entities: one key each
      perform ul.lock_edit_keys(array(select ul.edit_key(b.tenant_id, (select scenario_id from ul.scenario where tenant_id = b.tenant_id
                                        and application_id = b.application_id and code = p_cell->>'scenario'),
                                        case when v_over = v_entd then m.member_id else ul.role_member(b.application_id, 'entity', p_cell->>'entity') end,
                                        case when v_over = v_accd then m.member_id else ul.role_member(b.application_id, 'account', p_cell->>'account') end)
                                      from _sp join ul.member m on m.tenant_id = b.tenant_id and m.dim_id = dv.dim_id and m.code = _sp.id));
    end if;
    update _sp s set ok = true where s.id in (select member from ledger.valid_members(v_per.label, cellmap - v_over, v_over));
    update _sp s set cur = coalesce(g.amt, 0) from (
      select case dv.role when 'entity' then x.entity when 'account' then x.account else x.dims->>v_over end id, sum(x.amount)::bigint amt
      from ledger.grid(p_cell->>'scenario', v_per.label, v_per.label,
                       filt || jsonb_build_object(v_over, (select jsonb_agg(id) from _sp))) x group by 1) g where g.id = s.id;
  end if;
  if not exists (select 1 from _sp where ok) then raise exception 'the links allow none of the members under the parent with the rest of the cell'; end if;
  select coalesce(sum(cur), 0) into v_rest from _sp where not ok;
  -- weights
  if basis = 'even' then update _sp set w = 1;
  elsif basis = 'weights' then update _sp s set w = coalesce((prof->'weights'->>s.id)::numeric, 0);
  elsif basis = 'existing' then update _sp set w = cur;
  else
    if v_over = 'Period' then
      if exists (select 1 from _sp where ref_per is null) then raise exception 'reference periods % years back are not in the calendar', v_yb; end if;
      update _sp s set w = coalesce((select sum(x.amount) from ledger.grid(v_ref, s.ref_per, s.ref_per, filt) x), 0);
    else
      update _sp s set w = coalesce(g.amt, 0) from (
        select case dv.role when 'entity' then x.entity when 'account' then x.account else x.dims->>v_over end id, sum(x.amount) amt
        from ledger.grid(v_ref, (select r.label from ul.period r where r.tenant_id = b.tenant_id and r.calendar_id = v_per.calendar_id and r.grain = 'period'
                                   and r.starts = (v_per.starts - make_interval(years => v_yb))::date),
                         null, filt || jsonb_build_object(v_over, (select jsonb_agg(id) from _sp))) x group by 1) g where g.id = s.id;
      update _sp set w = 0 where w is null;
    end if;
  end if;
  -- a credit account (revenue) holds negative amounts: its proportions are those of the amounts' size
  if basis in ('existing', 'reference') and not exists (select 1 from _sp where ok and w > 0) then update _sp set w = -w where ok; end if;
  if exists (select 1 from _sp where ok and w < 0) then
    raise exception 'the weights mix signs (profile basis %): spread with an even or weights profile', basis; end if;
  if (select coalesce(sum(w), 0) from _sp where ok) = 0 then
    if basis in ('weights', 'reference') then raise exception 'the profile''s weights for these members add up to zero'; end if;
    update _sp set w = 1;                     -- nothing there yet: evenly
  end if;
  select array_agg(id order by id), array_agg(w order by id), array_agg(cur order by id) into v_ids, v_w, v_cur from _sp where ok;
  select jsonb_agg(l order by i) into v_lines from (
    select s.position_no i,
           jsonb_build_object('scenario', p_cell->>'scenario',
                              'period', case when v_over = 'Period' then v_ids[s.position_no] else v_per.label end,
                              'entity', case when v_over = v_entd then v_ids[s.position_no] else p_cell->>'entity' end,
                              'account', case when v_over = v_accd then v_ids[s.position_no] else p_cell->>'account' end,
                              'dims', coalesce(p_cell->'dims', '{}') || case when v_over in ('Period', v_entd, v_accd) then '{}'::jsonb
                                                                             else jsonb_build_object(v_over, v_ids[s.position_no]) end,
                              'amount', s.amount - v_cur[s.position_no], 'kind', 'spread')
           || case when p_cell ? 'model' then jsonb_build_object('model', p_cell->>'model') else '{}' end l
    from ul.spread(p_total - v_rest, v_w, v_ids) s where s.amount - v_cur[s.position_no] <> 0) q;
  if v_lines is null then raise exception 'the members under the parent already hold this spread: nothing to write'; end if;
  return ledger.submit(p_request, case when is_agent then 'propose_input' else 'input' end, v_lines, coalesce(p_evidence, '{}') || v_ask);
end $function$;

CREATE OR REPLACE FUNCTION ledger.submit(p_request uuid, p_operation text, p_lines jsonb, p_evidence jsonb DEFAULT NULL::jsonb)
 RETURNS bigint
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'ul', 'pg_temp'
AS $function$
declare b ul.login_binding := ul.bind_login(); author ul.login_binding; v_kind text; v_body jsonb; prev record;
        n bigint; x jsonb; f ul.claim; first ul.claim; jid uuid; author_scope text; author_clear text; cnstr text;
        rr record; rows ul.claim[] := '{}'; v_prop jsonb; v_prop_op text; v_book jsonb; v_cap text; v_chk jsonb;
        v_outcome text := 'accepted'; v_diff jsonb; v_reason text := p_evidence->>'reason_code'; author_kind text;
        v_i int := 0; v_plan ul.claim[] := '{}'; v_plan_n int[] := '{}'; cv record; v_bad bigint;
begin
  if p_request is null or p_operation is null or p_operation not in ('input', 'propose', 'propose_input', 'approve', 'reject', 'retract')
     or jsonb_typeof(p_lines) is distinct from 'array' or jsonb_array_length(p_lines) = 0
     or (p_evidence is not null and jsonb_typeof(p_evidence) <> 'object') then
    raise exception 'submit needs a request id, an operation (input, propose, propose_input, approve, reject, retract), a non-empty array of lines and, if any, evidence as an object'; end if;
  perform ul.check_cells_cap(p_lines, 'lines');
  select p.kind into v_kind from ul.principal p where p.tenant_id = b.tenant_id and p.principal_id = b.principal_id;
  if v_kind = 'agent' and p_operation not in ('propose', 'propose_input') then raise exception 'an AI agent may only propose' using errcode = 'UL403'; end if;
  v_body := jsonb_build_object('op', p_operation, 'lines', p_lines, 'request', p_request);
  if p_evidence is not null then v_body := v_body || jsonb_build_object('evidence', p_evidence); end if;
  -- a retry: the same request, body and caller get the same commit back
  select r.body, r.tx, l.actor_id into prev from ul.receipt r join ul.commit_log l on l.tenant_id = r.tenant_id and l.tx = r.tx
   where r.tenant_id = b.tenant_id and r.request_id = p_request;
  if found then
    if prev.body - 'approved_lines' is distinct from v_body or prev.actor_id <> b.principal_id then
      raise exception 'request % was already used for another submission', p_request using errcode = 'UL422'; end if;
    return prev.tx;
  end if;
  begin
    if p_operation in ('approve', 'reject') then
      if v_kind <> 'person' or not b.may_approve or jsonb_array_length(p_lines) <> 1 then
        raise exception 'only a person allowed to approve approves or rejects, one proposal at a time'; end if;
      select r.body, l.actor_id into v_prop, jid from ul.receipt r join ul.commit_log l on l.tenant_id = r.tenant_id and l.tx = r.tx
       where r.tenant_id = b.tenant_id and r.request_id = (v_body->'lines'->>0)::uuid and r.body->>'op' in ('propose', 'propose_input');
      if v_prop is null then raise exception 'no proposal %', v_body->'lines'->>0; end if;
      v_prop_op := v_prop->>'op';
      if jid = b.principal_id then raise exception 'the author of a proposal cannot approve or reject it'; end if;
      if exists (select 1 from ul.proposal_decision d where d.tenant_id = b.tenant_id and d.proposal_request = (v_body->'lines'->>0)::uuid) then
        raise exception 'proposal % is already approved or rejected', v_body->'lines'->>0; end if;
      if p_operation = 'reject' and v_reason is null then raise exception 'a rejection needs a reason_code in its evidence'; end if;
      select l.* into author from ul.login_binding l join ul.principal p on p.tenant_id = l.tenant_id and p.principal_id = l.principal_id
       where l.tenant_id = b.tenant_id and l.principal_id = jid and p.active;
      if p_operation = 'approve' and author.login_name is null then raise exception 'the author of the proposal is no longer an active bound principal'; end if;
      select kind, clearance into author_kind, author_clear from ul.principal where tenant_id = b.tenant_id and principal_id = jid;
      -- the author's rights as they are now: an agent's capability for this kind of proposal, a person's write scope
      author_scope := case when author_kind = 'agent'
                           then ul.agent_scope_for(jid, coalesce(author.application_id, b.application_id),
                                                   case when v_prop_op = 'propose' then 'propose_journal' else 'propose_input' end)
                           else ul.entity_write_scope_for(jid, coalesce(author.application_id, b.application_id)) end;
      -- the lines booked: as proposed, or the approver's modification
      v_book := coalesce(p_evidence->'lines', v_prop->'lines');
      if jsonb_typeof(v_book) <> 'array' or jsonb_array_length(v_book) = 0 then raise exception 'modified lines must be a non-empty array'; end if;
      if p_operation = 'approve' and v_book is distinct from v_prop->'lines' then
        v_outcome := 'modified';
        if v_reason is null then raise exception 'a modified approval needs a reason_code in its evidence'; end if;
        v_diff := ul.line_diff(b.application_id, v_prop->'lines', v_book);
      end if;
      if p_operation = 'reject' then v_outcome := 'rejected'; end if;
      p_lines := v_book;
      v_body := v_body || jsonb_build_object('approved_lines', v_book);
    end if;
    if v_kind = 'agent' then
      -- decision 70: the evidence an agent's proposal must carry, checked against the ledger now
      if p_evidence is null or coalesce(p_evidence->>'model_version', '') = ''
         or coalesce(p_evidence->>'prompt_sha256', '') !~ '^[0-9a-f]{64}$' or coalesce(p_evidence->>'context_sha256', '') !~ '^[0-9a-f]{64}$' then
        raise exception 'an agent''s proposal carries its evidence: model_version, prompt_sha256 and context_sha256 (64 hex characters)'; end if;
      perform ul.check_cited_sources(b.application_id, p_evidence->'sources');
    end if;
    n := ul.begin_commit(b.principal_id, case when p_operation in ('propose', 'propose_input') then 'proposal' else 'input' end, sha256(jsonb_send(v_body)));
    perform set_config('ul.tx', n::text, true);
    if p_operation = 'reject' then
      insert into ul.receipt values (b.tenant_id, p_request, n, v_body);
      insert into ul.proposal_decision (tenant_id, proposal_request, decided_tx, outcome, reason_code, note, decided_by)
      values (b.tenant_id, (v_body->'lines'->>0)::uuid, n, 'rejected', v_reason, p_evidence->>'note', b.principal_id);
      return n;
    end if;
    if p_operation = 'retract' then
      perform ul.lock_edit_keys(array(select ul.edit_key(c.tenant_id, c.scenario_id, c.entity_id, c.account_id) from ul.claim c
                                      where c.tenant_id = b.tenant_id and c.claim_id in (select (y->>'claim_id')::bigint from jsonb_array_elements(p_lines) y)));
      insert into ul.receipt values (b.tenant_id, p_request, n, v_body);
      for x in select * from jsonb_array_elements(p_lines) loop
        select c.* into f from ul.claim c where c.tenant_id = b.tenant_id and c.claim_id = (x->>'claim_id')::bigint
          and c.workspace_id is null and c.journal_id is null and c.kind in ('input', 'spread', 'driver', 'override') and c.tx < n;
        if f.claim_id is null then raise exception 'claim % is not an input this caller can see and retract', x->>'claim_id'; end if;
        if nullif(trim(x->>'reason'), '') is null then raise exception 'a retraction needs a reason'; end if;
        if not ul.scope_covers(current_setting('ul.entity_write_scope', true), f.entity_id) then
          raise exception 'entity % is read-only for the caller', f.entity_id using errcode = 'UL403'; end if;
        if exists (select 1 from ul.data_lock l where l.tenant_id = b.tenant_id and l.scenario_id = f.scenario_id and l.period_id = f.period_id
                    and (l.entity_id is null or l.entity_id = f.entity_id) and l.tx_to is null) then
          raise exception 'scenario % period % entity % is locked', f.scenario_id, f.period_id, f.entity_id using errcode = 'UL423'; end if;
        insert into ul.claim_retraction (tenant_id, scenario_class, fiscal_year, claim_id, tx, reason)
        values (b.tenant_id, f.scenario_class, f.fiscal_year, f.claim_id, n, x->>'reason');
      end loop;
      return n;
    end if;
    v_cap := case p_operation when 'propose' then 'propose_journal' when 'propose_input' then 'propose_input' end;
    for x in select * from jsonb_array_elements(p_lines) loop
      v_i := v_i + 1;
      -- decision 90: an input line may say it is a spread (ledger.spread_to_children writes them); nothing else
      if x ? 'kind' and (x->>'kind' not in ('input', 'spread') or p_operation in ('propose', 'approve') and coalesce(v_prop_op, 'propose') = 'propose') then
        raise exception 'line %: kind is input or spread, on an input only', v_i; end if;
      f := ul.api_line(b.application_id, x, case when p_operation in ('input', 'propose_input') or v_prop_op = 'propose_input' then 'O_LEDGER' else 'O_ADJ' end);
      if (p_operation in ('input', 'propose_input') or v_prop_op = 'propose_input') and f.scenario_class = 'actual' then
        raise exception 'an actual is booked by a load or an approved, balanced journal, never as an input'; end if;
      if not ul.cleared(ul.line_sensitivity(f)) then raise exception 'the caller is not cleared for the grain of this line' using errcode = 'UL403'; end if;
      if p_operation in ('propose', 'propose_input') and v_kind = 'agent' then
        if not ul.agent_can(b.principal_id, b.application_id, v_cap, f.entity_id) then
          raise exception 'this agent may not % for entity %', replace(v_cap, '_', ' '), x->>'entity'; end if;
      elsif p_operation <> 'approve' then
        -- writing or proposing needs the write scope: a read-only grant or a deny_write exception refuses it (decision 67)
        if not ul.scope_covers(current_setting('ul.entity_write_scope', true), f.entity_id) then
          if ul.scope_covers(current_setting('ul.entity_scope', true), f.entity_id) then
            raise exception 'entity % is read-only for the caller', x->>'entity' using errcode = 'UL403', detail = jsonb_build_object('line', v_i)::text; end if;
          raise exception 'entity % is outside the caller''s scope', x->>'entity' using errcode = 'UL403', detail = jsonb_build_object('line', v_i)::text; end if;
      else
        -- the approver reviews within their own read scope; the author's rights are checked again now
        if not ul.scope_covers(current_setting('ul.entity_scope', true), f.entity_id) then
          raise exception 'entity % is outside the approver''s scope', x->>'entity'; end if;
        if not ul.scope_covers(author_scope, f.entity_id) or ul.sensitivity_rank(ul.line_sensitivity(f)) > ul.sensitivity_rank(author_clear) then
          raise exception 'the author of the proposal no longer has rights over entity %', x->>'entity'; end if;
      end if;
      if p_operation in ('propose', 'approve') and coalesce(v_prop_op, 'propose') = 'propose' then
        if first.scenario_id is null then first := f; end if;
        if (f.scenario_id, f.period_id) is distinct from (first.scenario_id, first.period_id) then
          raise exception 'a journal is for one scenario and one period'; end if;
      end if;
      if f.scenario_class <> 'actual' then v_plan := v_plan || f; v_plan_n := v_plan_n || v_i; end if;
      if p_operation = 'approve' then
        if v_prop_op = 'propose' then
          if first.journal_id is null then
            insert into ul.journal (tenant_id, journal_id, application_id, scenario_id, period_id, kind, description, preparer_id, created_tx)
            values (b.tenant_id, (v_body->'lines'->>0)::uuid, b.application_id, f.scenario_id, f.period_id, 'topside', 'approved proposal', jid, n);
            first.journal_id := (v_body->'lines'->>0)::uuid;
          end if;
          f.journal_id := first.journal_id; f.kind := 'topside';
        else
          f.kind := coalesce(x->>'kind', 'input');
        end if;
      elsif p_operation = 'input' then
        f.kind := coalesce(x->>'kind', 'input');
      else
        continue;              -- a proposal books nothing; its receipt holds the lines
      end if;
      f.tx := n; f.claim_id := nextval('ul.claim_seq'); f.sensitivity := 'none';
      rows := rows || f;
    end loop;
    -- decision 74: plan, forecast and what-if lines only on combinations the links allow, named by line. An agent's
    -- (or anyone's) proposed input is refused when it is proposed; an approval is refused if the links no longer
    -- allow it (the approver rejects it, or a change set adds the exception first). The claim trigger checks the same.
    if cardinality(v_plan) > 0 then
      perform ul.combo_lines_reset();
      insert into _combo_lines select v_plan_n[k], (v_plan[k]).application_id, (v_plan[k]).period_id, (v_plan[k]).entity_id,
             (v_plan[k]).account_id, (v_plan[k]).counterparty_id, (v_plan[k]).book_id, (v_plan[k]).d1, (v_plan[k]).d2, (v_plan[k]).d3,
             (v_plan[k]).d4, (v_plan[k]).d5, (v_plan[k]).d6, (v_plan[k]).d7, (v_plan[k]).d8, (v_plan[k]).d9, (v_plan[k]).d10
      from generate_subscripts(v_plan, 1) k;
      select count(*) into v_bad from ul.combination_violations();
      if v_bad > 0 then
        select * into cv from _combo_v z order by z.n, z.rule limit 1;
        raise exception '%', format('line %s: ', cv.n) || ul.combination_message(cv.rule, cv.from_member, cv.to_member, cv.period_id, cv.reason, cv.allowed, cv.exception_types)
          || case when p_operation = 'approve' then ' (the links no longer allow this proposal: reject it, or approve it after the exception is approved)' else '' end
          || case when v_bad > 1 then format(' (and %s more)', v_bad - 1) else '' end
          using errcode = 'check_violation';
      end if;
    end if;
    if p_operation = 'propose' or (p_operation = 'approve' and v_prop_op = 'propose') then
      select count(*) filter (where s <> 0) bad, sum(k) lines into rr from (
        select sum((c).amount) s, count(*) k from (select ul.api_line(b.application_id, l, 'O_ADJ') c from jsonb_array_elements(p_lines) l) q
        group by (c).entity_id, (c).book_id, (c).unit_id) z;
      if rr.bad > 0 or rr.lines < 2 then
        raise exception 'a journal must balance in every entity, book and unit it touches, with at least two lines'; end if;
    end if;
    -- decision 73: the platform's own checks, run when it is proposed and again when it is approved
    if p_operation in ('propose', 'propose_input', 'approve') and v_kind <> 'service' then
      v_chk := ul.proposal_checks(b.application_id, coalesce(v_prop_op, p_operation), p_lines);
      if p_operation = 'approve' and not (v_chk->>'passed')::bool and coalesce(v_reason, '') <> 'checks_overridden' then
        raise exception 'the checks fail now (%): approve only with reason_code checks_overridden, or reject it', v_chk->>'summary'; end if;
    end if;
    insert into ul.receipt values (b.tenant_id, p_request, n, v_body);
    if p_operation in ('propose', 'propose_input') then
      insert into ul.proposal_evidence (tenant_id, proposal_request, author_kind, model_version, prompt_sha256, context_sha256, sources, checks, checks_passed)
      values (b.tenant_id, p_request, v_kind, p_evidence->>'model_version', p_evidence->>'prompt_sha256', p_evidence->>'context_sha256',
              p_evidence->'sources', v_chk, (v_chk->>'passed')::bool);
    elsif p_operation = 'approve' then
      insert into ul.proposal_decision (tenant_id, proposal_request, decided_tx, outcome, reason_code, note, diff, decided_by, checks)
      values (b.tenant_id, (v_body->'lines'->>0)::uuid, n, v_outcome, v_reason, p_evidence->>'note', v_diff, b.principal_id, v_chk);
    end if;
    -- decision 107: held until commit, so a spread reading these cells waits for this write
    perform ul.lock_edit_keys(array(select ul.edit_key(r.tenant_id, r.scenario_id, r.entity_id, r.account_id) from unnest(rows) r));
    -- decision 68: one insert for the whole submission, so the statement checks (live commit, period fence) run once
    insert into ul.claim select r.* from unnest(rows) r;
    return n;
  exception when unique_violation then
    get stacked diagnostics cnstr = constraint_name;
    if cnstr <> 'receipt_pkey' then raise; end if;
    -- a concurrent retry of the same request committed first: give its commit back if it is the same submission
    select r.body, r.tx, l.actor_id into prev from ul.receipt r join ul.commit_log l on l.tenant_id = r.tenant_id and l.tx = r.tx
     where r.tenant_id = b.tenant_id and r.request_id = p_request;
    if prev.body - 'approved_lines' is distinct from v_body - 'approved_lines' or prev.actor_id <> b.principal_id then
      raise exception 'request % was already used for another submission', p_request using errcode = 'UL422'; end if;
    return prev.tx;
  end;
end $function$;

CREATE OR REPLACE FUNCTION ledger.submit_cells(p_request uuid, p_cells jsonb)
 RETURNS bigint
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'ul', 'pg_temp'
AS $function$
declare b ul.login_binding := ul.bind_login(); v_kind text; v_body jsonb; prev record; n bigint; x jsonb; f ul.claim; meas text; lst uuid;
        i int := 0; vt text; vd date; vl text; cv record; v_bad bigint; cnstr text;
begin
  if p_request is null or jsonb_typeof(p_cells) is distinct from 'array' or jsonb_array_length(p_cells) = 0 then
    raise exception 'submit_cells needs a request id and a non-empty array of cells'; end if;
  perform ul.check_cells_cap(p_cells, 'cells');
  select p.kind into v_kind from ul.principal p where p.tenant_id = b.tenant_id and p.principal_id = b.principal_id;
  if v_kind = 'agent' then raise exception 'an AI agent may only propose' using errcode = 'UL403'; end if;
  v_body := jsonb_build_object('op', 'cells', 'lines', p_cells, 'request', p_request);
  select r.body, r.tx, l.actor_id into prev from ul.receipt r join ul.commit_log l on l.tenant_id = r.tenant_id and l.tx = r.tx
   where r.tenant_id = b.tenant_id and r.request_id = p_request;
  if found then
    if prev.body is distinct from v_body or prev.actor_id <> b.principal_id then
      raise exception 'request % was already used for another submission', p_request using errcode = 'UL422'; end if;
    return prev.tx;
  end if;
  begin
    n := ul.begin_commit(b.principal_id, 'input', sha256(jsonb_send(v_body)));
    perform set_config('ul.tx', n::text, true);
    insert into ul.receipt values (b.tenant_id, p_request, n, v_body);
    -- decision 107: a second save of the same cell waits, then closes the value the first wrote (it used to fail on the
    -- exclusion constraint)
    perform ul.lock_edit_keys(ul.edit_keys(b.tenant_id, b.application_id, p_cells, true));
    perform ul.combo_lines_reset();
    for x in select * from jsonb_array_elements(p_cells) loop
      i := i + 1;
      if (x ? 'amount') then raise exception 'cell %: a number is booked through ledger.submit, not as a cell value', i; end if;
      f := ul.api_line(b.application_id, x, 'O_LEDGER', true);
      select m.measure_type, m.list_definition_id into meas, lst from ul.member m where m.tenant_id = b.tenant_id and m.member_id = f.account_id;
      if meas not in ('text', 'date', 'list') then raise exception 'cell %: account % holds amounts, not text, dates or list values', i, x->>'account'; end if;
      if f.scenario_class = 'actual' then raise exception 'cell %: an actual is loaded, never typed', i; end if;
      if not ul.scope_covers(current_setting('ul.entity_write_scope', true), f.entity_id) then
        if ul.scope_covers(current_setting('ul.entity_scope', true), f.entity_id) then raise exception 'entity % is read-only for the caller', x->>'entity' using errcode = 'UL403', detail = jsonb_build_object('cell', i)::text; end if;
        raise exception 'entity % is outside the caller''s scope', x->>'entity' using errcode = 'UL403', detail = jsonb_build_object('cell', i)::text; end if;
      if not ul.cleared(ul.line_sensitivity(f)) then raise exception 'the caller is not cleared for the grain of cell %', i using errcode = 'UL403', detail = jsonb_build_object('cell', i)::text; end if;
      if exists (select 1 from ul.data_lock l where l.tenant_id = b.tenant_id and l.scenario_id = f.scenario_id and l.period_id = f.period_id
                  and (l.entity_id is null or l.entity_id = f.entity_id) and l.tx_to is null and l.level in ('all', 'input')) then
        raise exception 'cell %: scenario % period % entity % is locked', i, x->>'scenario', x->>'period', x->>'entity' using errcode = 'UL423', detail = jsonb_build_object('cell', i)::text; end if;
      vt := null; vd := null; vl := null;
      if coalesce((x->>'clear')::bool, false) then
        if num_nonnulls(x->'text', x->'date', x->'list') > 0 then raise exception 'cell %: a cleared cell carries no value', i; end if;
      else
        if num_nonnulls(x->'text', x->'date', x->'list') <> 1 or not x ? meas then
          raise exception 'cell %: account % takes one % value', i, x->>'account', meas; end if;
        if meas = 'text' then vt := x->>'text'; if length(vt) > 4000 then raise exception 'cell %: text is at most 4,000 characters', i; end if;
        elsif meas = 'date' then begin vd := (x->>'date')::date; exception when others then raise exception 'cell %: % is not a date (YYYY-MM-DD)', i, x->>'date'; end;
        else vl := x->>'list';
          if not exists (select 1 from ul.definition d, jsonb_array_elements(coalesce(d.body->'values', '[]')) v
                         where d.tenant_id = b.tenant_id and d.definition_id = lst and coalesce(v->>'code', v #>> '{}') = vl) then
            raise exception 'cell %: % is not a value of the account''s list', i, vl; end if;
        end if;
      end if;
      insert into _combo_lines values (i, b.application_id, f.period_id, f.entity_id, f.account_id, f.counterparty_id, f.book_id,
                                       f.d1, f.d2, f.d3, f.d4, f.d5, f.d6, f.d7, f.d8, f.d9, f.d10);
      update ul.cell_value c set tx_to = n
      where c.tenant_id = b.tenant_id and c.scenario_id = f.scenario_id and c.period_id = f.period_id and c.entity_id = f.entity_id
        and c.account_id = f.account_id and c.workspace_id is null and c.tx_to is null
        and (c.d1, c.d2, c.d3, c.d4, c.d5, c.d6, c.d7, c.d8, c.d9, c.d10) is not distinct from (f.d1, f.d2, f.d3, f.d4, f.d5, f.d6, f.d7, f.d8, f.d9, f.d10);
      if vt is not null or vd is not null or vl is not null then
        insert into ul.cell_value (tenant_id, scenario_id, period_id, entity_id, account_id, d1, d2, d3, d4, d5, d6, d7, d8, d9, d10,
                                   value_text, value_date, value_list, tx_from)
        values (b.tenant_id, f.scenario_id, f.period_id, f.entity_id, f.account_id, f.d1, f.d2, f.d3, f.d4, f.d5, f.d6, f.d7, f.d8, f.d9, f.d10,
                vt, vd, vl, n);
      end if;
    end loop;
    select count(*) into v_bad from ul.combination_violations();
    if v_bad > 0 then
      select * into cv from _combo_v z order by z.n, z.rule limit 1;
      raise exception '%', format('cell %s: ', cv.n) || ul.combination_message(cv.rule, cv.from_member, cv.to_member, cv.period_id, cv.reason, cv.allowed, cv.exception_types)
        using errcode = 'check_violation';
    end if;
    return n;
  exception when unique_violation then
    get stacked diagnostics cnstr = constraint_name;
    if cnstr <> 'receipt_pkey' then raise; end if;
    select r.body, r.tx, l.actor_id into prev from ul.receipt r join ul.commit_log l on l.tenant_id = r.tenant_id and l.tx = r.tx
     where r.tenant_id = b.tenant_id and r.request_id = p_request;
    if prev.body is distinct from v_body or prev.actor_id <> b.principal_id then
      raise exception 'request % was already used for another submission', p_request using errcode = 'UL422'; end if;
    return prev.tx;
  end;
end $function$;

CREATE OR REPLACE FUNCTION ledger.submit_form(p_request uuid, p_grid text, p_cells jsonb, p_read_at bigint DEFAULT NULL::bigint)
 RETURNS bigint
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'ul', 'pg_temp'
AS $function$
declare b ul.login_binding := ul.bind_login(); g jsonb; x jsonb; lines jsonb := '[]'; i int := 0;
        f ul.claim; v_tx bigint; v_bad text[] := '{}'; v_newest bigint; v_caller text := current_setting('ul.clearance', true);
begin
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
    if p_read_at > (select coalesce(max(l.tx), 0) from ul.commit_log l where l.tenant_id = b.tenant_id) then
      raise exception 'read_at %: no such commit', p_read_at; end if;
    -- every claim at the cell counts, whatever its sensitivity: a hidden change still changes the total the person saw
    perform set_config('ul.clearance', 'restricted', true);
    i := 0;
    for x in select * from jsonb_array_elements(lines) loop
      i := i + 1;
      f := ul.api_line(b.application_id, x || '{"amount": 1}', 'O_LEDGER');
      select max(t) into v_tx from (
        select c.tx t from ul.claim c
        where c.tenant_id = b.tenant_id and c.scenario_id = f.scenario_id and c.period_id = f.period_id and c.entity_id = f.entity_id
          and c.account_id = f.account_id and c.workspace_id is null and c.tx > p_read_at
          and (f.counterparty_id is null or c.counterparty_id = f.counterparty_id)
          and (f.d1 is null or c.d1 = f.d1) and (f.d2 is null or c.d2 = f.d2) and (f.d3 is null or c.d3 = f.d3) and (f.d4 is null or c.d4 = f.d4)
          and (f.d5 is null or c.d5 = f.d5) and (f.d6 is null or c.d6 = f.d6) and (f.d7 is null or c.d7 = f.d7) and (f.d8 is null or c.d8 = f.d8)
          and (f.d9 is null or c.d9 = f.d9) and (f.d10 is null or c.d10 = f.d10)
        union all
        select r.tx from ul.claim_retraction r join ul.claim c on c.tenant_id = r.tenant_id and c.scenario_class = r.scenario_class
          and c.fiscal_year = r.fiscal_year and c.claim_id = r.claim_id
        where r.tenant_id = b.tenant_id and r.tx > p_read_at and c.scenario_id = f.scenario_id and c.period_id = f.period_id
          and c.entity_id = f.entity_id and c.account_id = f.account_id and c.workspace_id is null
          and (f.counterparty_id is null or c.counterparty_id = f.counterparty_id)
          and (f.d1 is null or c.d1 = f.d1) and (f.d2 is null or c.d2 = f.d2) and (f.d3 is null or c.d3 = f.d3) and (f.d4 is null or c.d4 = f.d4)
          and (f.d5 is null or c.d5 = f.d5) and (f.d6 is null or c.d6 = f.d6) and (f.d7 is null or c.d7 = f.d7) and (f.d8 is null or c.d8 = f.d8)
          and (f.d9 is null or c.d9 = f.d9) and (f.d10 is null or c.d10 = f.d10)) q;
      if v_tx is not null then v_bad := v_bad || format('cell %s (commit %s)', i, v_tx); v_newest := greatest(v_newest, v_tx); end if;
    end loop;
    perform set_config('ul.clearance', v_caller, true);
    if cardinality(v_bad) > 0 then
      raise exception 'conflict: % changed after commit %, the one this form was read at; nothing was saved: read the form again at commit % or later',
        array_to_string(v_bad, ', '), p_read_at, v_newest
        using errcode = 'UL409', detail = jsonb_build_object('cells', v_bad, 'read_at', p_read_at, 'newest_tx', v_newest)::text; end if;
  end if;
  return ledger.submit(p_request, 'input', lines);
end $function$;

CREATE OR REPLACE FUNCTION ul.analyze_claims(p_class text, p_years smallint[])
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'ul', 'pg_temp'
AS $function$
declare y smallint; n int := 0;
begin
  if p_class is null or p_class not in ('actual', 'plan', 'forecast', 'whatif') then raise exception 'no claim class %', p_class; end if;
  foreach y in array coalesce(p_years, '{}') loop
    if exists (select 1 from pg_class where relname = 'claim_' || p_class || '_' || y and relnamespace = 'ul'::regnamespace) then
      execute format('analyze ul.%I', 'claim_' || p_class || '_' || y);
      n := n + 1;
    end if;
  end loop;
  return n;
end $function$;

revoke all on function ul.analyze_claims(p_class text, p_years smallint[]) from public;

grant execute on function ul.analyze_claims(p_class text, p_years smallint[]) to public;

grant execute on function ul.analyze_claims(p_class text, p_years smallint[]) to app;

grant execute on function ul.analyze_claims(p_class text, p_years smallint[]) to ledger_owner;

CREATE OR REPLACE FUNCTION ul.assume_identity(p_token text)
 RETURNS name
 LANGUAGE plpgsql
 SET search_path TO 'pg_catalog', 'ul'
AS $function$
declare v_payload text; v_sig text; j jsonb; k ul.gateway_key; t uuid; v_iat timestamptz; v_exp timestamptz;
        v_nonce uuid; v_login name; v_rand bytea;
begin
  if not pg_has_role(session_user, 'ledger_gateway', 'member') then
    raise exception 'login % is not a gateway: it acts as itself', session_user; end if;
  if p_token is null or p_token !~ '^[A-Za-z0-9+/=]+\.[0-9a-f]{64}$' then raise exception 'identity token is malformed'; end if;
  v_payload := split_part(p_token, '.', 1); v_sig := split_part(p_token, '.', 2);
  begin j := convert_from(decode(v_payload, 'base64'), 'utf8')::jsonb;
  exception when others then raise exception 'identity token is malformed'; end;
  select * into k from ul.gateway_key where key_id = j->>'key';
  if k.key_id is null or not k.active then raise exception 'identity token is signed with an unknown or retired key'; end if;
  if k.gateway_login <> session_user then raise exception 'identity token key belongs to another gateway'; end if;
  -- the signature first: nothing in the payload is believed before it is checked. Decision 110: compared in constant
  -- time, as HMACs of both under a key made for this call, so the time taken says nothing about the right signature
  v_rand := public.gen_random_bytes(32);
  if public.hmac(public.hmac(convert_to(v_payload, 'utf8'), k.secret, 'sha256'), v_rand, 'sha256')
     <> public.hmac(decode(v_sig, 'hex'), v_rand, 'sha256') then
    raise exception 'identity token signature does not verify' using errcode = 'UL403'; end if;
  begin
    v_iat := to_timestamp((j->>'iat')::numeric); v_exp := to_timestamp((j->>'exp')::numeric);
    v_nonce := (j->>'nonce')::uuid; v_login := j->>'login';
  exception when others then raise exception 'identity token is malformed'; end;
  if v_login is null or v_nonce is null or v_iat is null or v_exp is null then raise exception 'identity token is malformed'; end if;
  if v_exp <= v_iat or v_exp - v_iat > interval '2 minutes' then raise exception 'identity token lifetime must be at most two minutes'; end if;
  if v_iat > clock_timestamp() + interval '30 seconds' then raise exception 'identity token is issued in the future'; end if;
  if v_exp <= clock_timestamp() then raise exception 'identity token has expired'; end if;
  if exists (select 1 from ul.gateway_assertion where xid = pg_current_xact_id() and backend_pid = pg_backend_pid()) then
    raise exception 'this transaction already acts for a verified identity'; end if;
  if exists (select 1 from ul.gateway_assertion where nonce = v_nonce) then raise exception 'identity token has already been used'; end if;
  -- decision 110: a token names the transaction it was made for (pg_current_xact_id() in the payload, as "xid"), so a
  -- token from a transaction that rolled back (its nonce never written) cannot be presented in another one
  if j->>'xid' is null or j->>'xid' <> pg_current_xact_id()::text then
    raise exception 'identity token was made for another transaction' using errcode = 'UL403'; end if;
  -- recorded first, so the binding policy shows this login's own row (and nothing else); any refusal below undoes it
  insert into ul.gateway_assertion (nonce, key_id, login_name, issued_at, expires_at, backend_pid, xid)
  values (v_nonce, k.key_id, v_login, v_iat, v_exp, pg_backend_pid(), pg_current_xact_id());
  -- the login must be bound, and inside the key's tenant when the key has one
  perform set_config('ul.tenant', '00000000-0000-0000-0000-000000000000', true);
  select l.tenant_id into t from ul.login_binding l where l.login_name = v_login;
  if t is null then raise exception 'identity token names a login that is not bound'; end if;
  if k.only_tenant is not null and k.only_tenant <> t then raise exception 'identity token key is not for that tenant'; end if;
  if exists (select 1 from pg_roles r where r.rolname = v_login and pg_has_role(r.oid, 'ledger_gateway', 'member')) then
    raise exception 'a gateway cannot assume a gateway'; end if;
  return v_login;
exception when unique_violation then raise exception 'identity token has already been used';
end $function$;

CREATE OR REPLACE FUNCTION ul.calc_definitions(p_app integer, p_tx bigint DEFAULT NULL::bigint)
 RETURNS TABLE(definition_id uuid, kind text, code text, version integer, body jsonb)
 LANGUAGE sql
 STABLE
AS $function$
  select d.definition_id, d.kind, d.code, d.version, d.body from ul.definition d
  where d.tenant_id = ul.t() and d.application_id = p_app and d.kind in ('rule', 'model_contract') and d.status = 'active' and d.body ? 'compiled'
    and case when p_tx is null then d.tx_to is null
             else d.activated_tx <= p_tx and (d.tx_to is null or d.tx_to > p_tx) end $function$;

revoke all on function ul.calc_definitions(p_app integer, p_tx bigint) from public;

grant execute on function ul.calc_definitions(p_app integer, p_tx bigint) to public;

grant execute on function ul.calc_definitions(p_app integer, p_tx bigint) to app;

grant execute on function ul.calc_definitions(p_app integer, p_tx bigint) to ledger_owner;

CREATE OR REPLACE FUNCTION ul.calc_inputs_changed_after(p_app integer, p_scenario integer, p_tx bigint)
 RETURNS bigint
 LANGUAGE sql
 STABLE
AS $function$
  with sc as (select p_scenario s union select inherits_from_scenario_id from ul.scenario_setting
              where tenant_id = ul.t() and scenario_id = p_scenario and inherits_from_scenario_id is not null)
  select min(x) from (
    (select c.tx from ul.claim c where c.tenant_id = ul.t() and c.tx > p_tx and c.workspace_id is null and c.scenario_id in (select s from sc)
     order by c.tx limit 1)
    union all
    select min(least(case when l.tx_from > p_tx then l.tx_from end, case when l.tx_to > p_tx then l.tx_to end))
      from ul.link l where l.tenant_id = ul.t() and l.change_set_id is null and (l.tx_from > p_tx or l.tx_to > p_tx)
    union all
    select min(least(case when d.activated_tx > p_tx then d.activated_tx end, case when d.tx_to > p_tx then d.tx_to end))
      from ul.definition d where d.tenant_id = ul.t() and d.application_id = p_app and d.kind in ('rule', 'model_contract')
       and (d.activated_tx > p_tx or d.tx_to > p_tx)
    union all
    select min(least(case when x.tx_from > p_tx then x.tx_from end, case when x.tx_to > p_tx then x.tx_to end))
      from ul.scenario_setting x where x.tenant_id = ul.t() and x.scenario_id = p_scenario and (x.tx_from > p_tx or x.tx_to > p_tx)
    union all
    select min(least(case when a.tx_from > p_tx then a.tx_from end, case when a.tx_to > p_tx then a.tx_to end))
      from ul.model_account a join ul.model m on m.tenant_id = a.tenant_id and m.model_id = a.model_id
     where a.tenant_id = ul.t() and m.application_id = p_app and (a.tx_from > p_tx or a.tx_to > p_tx)
    union all
    select min(least(case when ma.tx_from > p_tx then ma.tx_from end, case when ma.tx_to > p_tx then ma.tx_to end))
      from ul.member_attr ma join ul.attr_definition ad on ad.tenant_id = ma.tenant_id and ad.attr_id = ma.attr_id
     where ma.tenant_id = ul.t() and ad.code in ('currency', 'per_unit') and (ma.tx_from > p_tx or ma.tx_to > p_tx)
  ) u(x) $function$;

revoke all on function ul.calc_inputs_changed_after(p_app integer, p_scenario integer, p_tx bigint) from public;

grant execute on function ul.calc_inputs_changed_after(p_app integer, p_scenario integer, p_tx bigint) to public;

grant execute on function ul.calc_inputs_changed_after(p_app integer, p_scenario integer, p_tx bigint) to app;

grant execute on function ul.calc_inputs_changed_after(p_app integer, p_scenario integer, p_tx bigint) to ledger_owner;

CREATE OR REPLACE FUNCTION ul.calc_rules_hash(p_app integer, p_tx bigint DEFAULT NULL::bigint)
 RETURNS bytea
 LANGUAGE sql
 STABLE
AS $function$
  select sha256(convert_to(coalesce(string_agg(kind || ':' || code || ':' || version || ':' || coalesce(body->>'source_sha256', ''), ',' order by kind, code), ''), 'utf8'))
  from ul.calc_definitions(p_app, p_tx) $function$;

revoke all on function ul.calc_rules_hash(p_app integer, p_tx bigint) from public;

grant execute on function ul.calc_rules_hash(p_app integer, p_tx bigint) to public;

grant execute on function ul.calc_rules_hash(p_app integer, p_tx bigint) to app;

grant execute on function ul.calc_rules_hash(p_app integer, p_tx bigint) to ledger_owner;

CREATE OR REPLACE FUNCTION ul.caller_login()
 RETURNS name
 LANGUAGE plpgsql
 STABLE
 SET search_path TO 'pg_catalog', 'ul'
AS $function$
declare v name;
begin
  if not pg_has_role(session_user, 'ledger_gateway', 'member') then return session_user; end if;
  -- decision 110: the assertion must have been written by this very transaction (now() is its start time), so a row
  -- left by another cluster's transaction with the same (xid, pid) after a restore is never taken for this one
  select a.login_name into v from ul.gateway_assertion a
  where a.xid = pg_current_xact_id_if_assigned() and a.backend_pid = pg_backend_pid() and a.accepted_at = now();
  return v;                                       -- null: no verified identity in this transaction
end $function$;

CREATE OR REPLACE FUNCTION ul.cells_cap()
 RETURNS integer
 LANGUAGE sql
 IMMUTABLE
AS $function$ select 5000 $function$;

revoke all on function ul.cells_cap() from public;

grant execute on function ul.cells_cap() to public;

grant execute on function ul.cells_cap() to app;

grant execute on function ul.cells_cap() to ledger_owner;

CREATE OR REPLACE FUNCTION ul.check_cells_cap(p_items jsonb, p_what text)
 RETURNS void
 LANGUAGE plpgsql
 IMMUTABLE
AS $function$
begin
  if jsonb_typeof(p_items) = 'array' and jsonb_array_length(p_items) > ul.cells_cap() then
    raise exception using errcode = 'UL413', message = format('a save holds at most %s %s; this one has %s. Split it into several saves.',
          ul.cells_cap(), p_what, jsonb_array_length(p_items)),
          detail = jsonb_build_object('limit', ul.cells_cap(), 'count', jsonb_array_length(p_items))::text;
  end if;
end $function$;

revoke all on function ul.check_cells_cap(p_items jsonb, p_what text) from public;

grant execute on function ul.check_cells_cap(p_items jsonb, p_what text) to public;

grant execute on function ul.check_cells_cap(p_items jsonb, p_what text) to app;

grant execute on function ul.check_cells_cap(p_items jsonb, p_what text) to ledger_owner;

CREATE OR REPLACE FUNCTION ul.claim_member_check()
 RETURNS trigger
 LANGUAGE plpgsql
AS $function$
declare bad record;
begin
  select x.col, x.mid into bad
  from (select distinct tenant_id, application_id, entity_id, account_id, flow_id, origin_id, counterparty_id, book_id, d1, d2, d3, d4, d5, d6, d7, d8, d9, d10 from new_rows) n
  cross join lateral (values ('entity', n.entity_id), ('account', n.account_id), ('flow', n.flow_id), ('origin', n.origin_id),
                             ('counterparty', n.counterparty_id), ('book', n.book_id), ('1', n.d1), ('2', n.d2), ('3', n.d3), ('4', n.d4), ('5', n.d5), ('6', n.d6), ('7', n.d7), ('8', n.d8), ('9', n.d9), ('10', n.d10)) x(col, mid)
  where x.mid is not null
    and not exists (select 1 from ul.member m join ul.dim d on d.tenant_id = m.tenant_id and d.dim_id = m.dim_id
                    where m.tenant_id = n.tenant_id and m.member_id = x.mid and d.application_id = n.application_id
                      and (d.role = x.col or d.slot::text = x.col))
  limit 1;
  if found then
    raise exception 'a claim names member % as its %, which is not a member of that dimension (decision 109)', bad.mid,
      case when bad.col ~ '^[0-9]+$' then 'd' || bad.col else bad.col end
      using errcode = 'UL422', detail = jsonb_build_object('column', case when bad.col ~ '^[0-9]+$' then 'd' || bad.col else bad.col end, 'member', bad.mid)::text;
  end if;
  return null;
end $function$;

revoke all on function ul.claim_member_check() from public;

grant execute on function ul.claim_member_check() to public;

grant execute on function ul.claim_member_check() to app;

grant execute on function ul.claim_member_check() to ledger_owner;

CREATE OR REPLACE FUNCTION ul.edit_key(p_tenant uuid, p_scenario integer, p_entity integer, p_account integer)
 RETURNS text
 LANGUAGE sql
 IMMUTABLE
AS $function$
  select p_tenant::text || ':' || p_scenario || ':' || p_entity || ':' || p_account $function$;

revoke all on function ul.edit_key(p_tenant uuid, p_scenario integer, p_entity integer, p_account integer) from public;

grant execute on function ul.edit_key(p_tenant uuid, p_scenario integer, p_entity integer, p_account integer) to public;

grant execute on function ul.edit_key(p_tenant uuid, p_scenario integer, p_entity integer, p_account integer) to app;

grant execute on function ul.edit_key(p_tenant uuid, p_scenario integer, p_entity integer, p_account integer) to ledger_owner;

CREATE OR REPLACE FUNCTION ul.edit_keys(p_tenant uuid, p_app integer, p_lines jsonb, p_cell_value boolean DEFAULT false)
 RETURNS text[]
 LANGUAGE plpgsql
AS $function$
declare x jsonb; f ul.claim; out text[] := '{}';
begin
  for x in select * from jsonb_array_elements(p_lines) loop
    if x ? 'claim_id' then continue; end if;
    f := ul.api_line(p_app, x - 'amount' || '{"amount": 1}', 'O_LEDGER', p_cell_value);
    out := out || ul.edit_key(p_tenant, f.scenario_id, f.entity_id, f.account_id);
  end loop;
  return out;
end $function$;

revoke all on function ul.edit_keys(p_tenant uuid, p_app integer, p_lines jsonb, p_cell_value boolean) from public;

grant execute on function ul.edit_keys(p_tenant uuid, p_app integer, p_lines jsonb, p_cell_value boolean) to public;

grant execute on function ul.edit_keys(p_tenant uuid, p_app integer, p_lines jsonb, p_cell_value boolean) to app;

grant execute on function ul.edit_keys(p_tenant uuid, p_app integer, p_lines jsonb, p_cell_value boolean) to ledger_owner;

CREATE OR REPLACE FUNCTION ul.lock_edit_keys(p_keys text[])
 RETURNS void
 LANGUAGE plpgsql
AS $function$
declare k text;
begin
  for k in select distinct x from unnest(p_keys) x where x is not null order by 1 loop
    perform pg_advisory_xact_lock(hashtextextended('ul.edit:' || k, 0));
  end loop;
end $function$;

revoke all on function ul.lock_edit_keys(p_keys text[]) from public;

grant execute on function ul.lock_edit_keys(p_keys text[]) to public;

grant execute on function ul.lock_edit_keys(p_keys text[]) to app;

grant execute on function ul.lock_edit_keys(p_keys text[]) to ledger_owner;

CREATE OR REPLACE FUNCTION ul.role_member(p_app integer, p_role text, p_code text)
 RETURNS integer
 LANGUAGE sql
 STABLE
AS $function$
  select m.member_id from ul.member m join ul.dim d on d.tenant_id = m.tenant_id and d.dim_id = m.dim_id
  where m.tenant_id = ul.t() and d.application_id = p_app and d.role = p_role and m.code = p_code $function$;

revoke all on function ul.role_member(p_app integer, p_role text, p_code text) from public;

grant execute on function ul.role_member(p_app integer, p_role text, p_code text) to public;

grant execute on function ul.role_member(p_app integer, p_role text, p_code text) to app;

grant execute on function ul.role_member(p_app integer, p_role text, p_code text) to ledger_owner;

CREATE TRIGGER claim_member_check AFTER INSERT ON ul.claim REFERENCING NEW TABLE AS new_rows FOR EACH STATEMENT EXECUTE FUNCTION ul.claim_member_check();
