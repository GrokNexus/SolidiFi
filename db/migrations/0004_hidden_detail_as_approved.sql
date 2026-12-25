-- Decision 121 (section 12 item 78, Pentatope's "Snapshots only", 2026-12-24 23:58): detail a reader is not cleared for is
-- totalled only as at the newest approved snapshot. ledger.grid and ledger.pivot gain a hidden_as_of column, so they are
-- dropped and made again (a return type cannot be replaced), with the same owner and grants. Drafted by
-- db/tools/migration_draft.py from a database at migration 0003 and a fresh build, then read.
set search_path = ul, public;
set check_function_bodies = off;   -- functions refer to each other; pg_dump loads them the same way
drop function ledger.grid(text, text, text, jsonb, bigint);
drop function ledger.pivot(text, jsonb, jsonb, integer, integer);
CREATE OR REPLACE FUNCTION ledger.grid(p_scenario text, p_from text, p_to text DEFAULT NULL::text, p_filters jsonb DEFAULT '{}'::jsonb, p_cut bigint DEFAULT NULL::bigint)
 RETURNS TABLE(period text, entity text, account text, flow text, origin text, counterparty text, book text, dims jsonb, unit text, amount numeric, source_claims bigint[], hidden_detail boolean, hidden_as_of bigint)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'ul', 'pg_temp'
AS $function$
#variable_conflict use_column
declare b ul.login_binding := ul.bind_login(); sc int; p0 date; p1 date; k text; v_caller text := current_setting('ul.clearance', true); v_hcut bigint;
begin
  if current_setting('ul.entity_scope', true) = '{}' and exists (select 1 from ul.principal where tenant_id = b.tenant_id and principal_id = b.principal_id and kind = 'agent') then
    raise exception 'this agent may not read the ledger (capability explain)'; end if;
  select scenario_id into sc from ul.scenario where tenant_id = b.tenant_id and application_id = b.application_id and code = p_scenario;
  if sc is null then raise exception 'no scenario %', p_scenario; end if;
  -- decision 121: hidden detail only as at the newest approved snapshot at or before the read's commit
  v_hcut := ul.hidden_cut(sc, coalesce(p_cut, (select max(tx) from ul.commit_log where tenant_id = b.tenant_id)));
  select starts into p0 from ul.period where tenant_id = b.tenant_id and label = p_from and grain = 'period';
  select starts into p1 from ul.period where tenant_id = b.tenant_id and label = coalesce(p_to, p_from) and grain = 'period';
  if p0 is null or p1 is null then raise exception 'no period % or %', p_from, p_to; end if;
  for k in select jsonb_object_keys(coalesce(p_filters, '{}')) loop
    if not exists (select 1 from ul.dim where tenant_id = b.tenant_id and application_id = b.application_id and code = k and role <> 'derived') then
      raise exception 'no booked dimension %', k; end if;
    if exists (select 1 from ul.dim where tenant_id = b.tenant_id and application_id = b.application_id and code = k
               and ul.sensitivity_rank(sensitivity) > ul.sensitivity_rank(v_caller)) then
      raise exception 'dimension % is % data; this caller may filter on it only in aggregate', k,
        (select sensitivity from ul.dim where tenant_id = b.tenant_id and application_id = b.application_id and code = k); end if;
  end loop;
  -- read every claim in scope (row security still applies tenant and entity scope), then split by the caller's clearance
  perform set_config('ul.clearance', 'restricted', true);
  return query
  with fm as (
    select d.dim_id, d.role, d.slot, m.member_id
    from jsonb_each(coalesce(p_filters, '{}')) e join ul.dim d on d.tenant_id = b.tenant_id and d.application_id = b.application_id and d.code = e.key
    join jsonb_array_elements_text(e.value) v on true
    join ul.member m on m.tenant_id = d.tenant_id and m.dim_id = d.dim_id and m.code = v),
  fd as (select distinct dim_id, role, slot from fm),
  c0 as (
    select c.*, ul.sensitivity_rank(c.sensitivity) <= ul.sensitivity_rank(v_caller) seen
    from ul.claim c join ul.period p on p.tenant_id = c.tenant_id and p.period_id = c.period_id
    where c.tenant_id = b.tenant_id and c.scenario_id = sc and c.workspace_id is null and p.grain = 'period' and p.starts between p0 and p1),
  c as (
    -- decision 121: a claim the caller may see is read as at the read's commit; a hidden one as at the approved commit
    select c.* from c0 c
    where case when c.seen then (p_cut is null or c.tx <= p_cut) else c.tx <= v_hcut end
      and not exists (select 1 from ul.claim_retraction r where r.tenant_id = c.tenant_id and r.scenario_class = c.scenario_class
                      and r.fiscal_year = c.fiscal_year and r.claim_id = c.claim_id
                      and case when c.seen then (p_cut is null or r.tx <= p_cut) else r.tx <= v_hcut end)
      and not exists (select 1 from fd where not exists (select 1 from fm where fm.dim_id = fd.dim_id and fm.member_id =
            case fd.role when 'entity' then c.entity_id when 'account' then c.account_id when 'flow' then c.flow_id
                         when 'origin' then c.origin_id when 'counterparty' then c.counterparty_id when 'book' then c.book_id
                         else case fd.slot when 1 then c.d1 when 2 then c.d2 when 3 then c.d3 when 4 then c.d4 when 5 then c.d5
                                           when 6 then c.d6 when 7 then c.d7 when 8 then c.d8 when 9 then c.d9 when 10 then c.d10 end end))),
  g as (
    select period_id, entity_id, account_id, flow_id, origin_id, counterparty_id, book_id, d1, d2, d3, d4, d5, d6, d7, d8, d9, d10, unit_id,
           sum(amount)::numeric s, array_agg(claim_id order by claim_id) ids, false hid
    from c where seen group by 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18
    union all
    select period_id, entity_id, account_id, flow_id, null, counterparty_id, book_id, null, null, null, null, null, null, null, null, null, null,
           unit_id, sum(amount)::numeric, null, true
    from c where not seen group by period_id, entity_id, account_id, flow_id, counterparty_id, book_id, unit_id)
  select (select label from ul.period where tenant_id = b.tenant_id and period_id = g.period_id),
         ul.member_code(g.entity_id), ul.member_code(g.account_id), ul.member_code(g.flow_id), ul.member_code(g.origin_id),
         ul.member_code(g.counterparty_id), ul.member_code(g.book_id),
         (select coalesce(jsonb_object_agg(d.code, ul.member_code(v.m)), '{}') from ul.dim d
            join lateral (values (case d.slot when 1 then g.d1 when 2 then g.d2 when 3 then g.d3 when 4 then g.d4 when 5 then g.d5
                                              when 6 then g.d6 when 7 then g.d7 when 8 then g.d8 when 9 then g.d9 when 10 then g.d10 end)) v(m) on v.m is not null
           where d.tenant_id = b.tenant_id and d.application_id = b.application_id and d.role = 'custom'),
         (select code from ul.unit where tenant_id = b.tenant_id and unit_id = g.unit_id), g.s, g.ids, g.hid,
         case when g.hid then v_hcut end
  from g;
  perform set_config('ul.clearance', v_caller, true);
end $function$;

CREATE OR REPLACE FUNCTION ledger.hidden_as_of(p_scenario text, p_cut bigint DEFAULT NULL::bigint)
 RETURNS bigint
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'ul', 'pg_temp'
AS $function$
declare b ul.login_binding := ul.bind_login(); sc int;
begin
  select scenario_id into sc from ul.scenario where tenant_id = b.tenant_id and application_id = b.application_id and code = p_scenario;
  if sc is null then raise exception 'no scenario %', p_scenario; end if;
  if coalesce(ul.sensitivity_rank(current_setting('ul.clearance', true)), 0) >= ul.sensitivity_rank('restricted') then return null; end if;
  return ul.hidden_cut(sc, coalesce(p_cut, (select max(tx) from ul.commit_log where tenant_id = b.tenant_id)));
end $function$;

alter function ledger.hidden_as_of(p_scenario text, p_cut bigint) owner to ledger_owner;

revoke all on function ledger.hidden_as_of(p_scenario text, p_cut bigint) from public;

grant execute on function ledger.hidden_as_of(p_scenario text, p_cut bigint) to ledger_login;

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
           case when $2 + $3 < n.c then translate(encode(convert_to(($10 || jsonb_build_object('page', $11 + 1))::text, 'UTF8'), 'base64'), E'\n', '') end,
           $12
    from pg join n on true left join st on st.rn = pg.rn order by pg.rn $q$, obs, obs, base, ord)
  using as_of_tx, (p_page - 1) * sz, sz, v_read, coalesce(g->'variance'->'better', '{}'), b.application_id, g, cols, v_filters,
        jsonb_build_object('g', p_grid, 'v', v_defv, 'p', p_params - 'cursor' - 'cut', 's', coalesce(nullif(p_sort, 'null'::jsonb), '[]'), 'z', sz,
                           'cut', case when coalesce(g->>'source', 'ledger') = 'ledger' then v_cut end, 'k', v_k,
                           'cx', case when coalesce(g->>'source', 'ledger') <> 'ledger' then v_cx end,
                           'h', case when coalesce(g->>'source', 'ledger') <> 'ledger' then encode(v_hash, 'hex') end),
        p_page, case when v_lim and coalesce(g->>'source', 'ledger') = 'ledger' then v_hx end;
end $function$;

CREATE OR REPLACE FUNCTION ul.hidden_cut(p_scenario integer, p_tx bigint)
 RETURNS bigint
 LANGUAGE sql
 STABLE
 SET search_path TO 'pg_catalog', 'ul', 'pg_temp'
AS $function$
  -- the newest approved snapshot (a publication: plan version or close pack) of the scenario approved at or before p_tx
  select max(p.as_of_tx) from ul.publication p where p.tenant_id = ul.t() and p.scenario_id = p_scenario and p.tx <= p_tx $function$;

revoke all on function ul.hidden_cut(p_scenario integer, p_tx bigint) from public;

grant execute on function ul.hidden_cut(p_scenario integer, p_tx bigint) to public;

grant execute on function ul.hidden_cut(p_scenario integer, p_tx bigint) to app;

grant execute on function ul.hidden_cut(p_scenario integer, p_tx bigint) to ledger_owner;

alter function ledger.grid(text, text, text, jsonb, bigint) owner to ledger_owner;
revoke all on function ledger.grid(text, text, text, jsonb, bigint) from public;
grant execute on function ledger.grid(text, text, text, jsonb, bigint) to ledger_login;
alter function ledger.pivot(text, jsonb, jsonb, integer, integer) owner to ledger_owner;
revoke all on function ledger.pivot(text, jsonb, jsonb, integer, integer) from public;
grant execute on function ledger.pivot(text, jsonb, jsonb, integer, integer) to ledger_login;
