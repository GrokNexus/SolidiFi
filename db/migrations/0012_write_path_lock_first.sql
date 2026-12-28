-- Decisions 163 and 164 (Pentatope's "Go with all twelve", 2026-12-27 10:13; "Build the save fix", 10:55), section 12
-- item 89 WP0: ledger.submit_grid locks every cell's edit key before it reads anything, with read_at or without it, so
-- two saves of one cell can no longer both start from one old value; a read conflict refuses the whole save with each
-- cell's value at read_at, its value now and who changed it last (ul.raise_read_conflicts, shared with
-- ledger.submit_form); ul.cells_changed_after also counts the changes, so a change the caller may not read shows as
-- hidden. ul.cells_changed_after returns a new column, so it is dropped and made again. Written from a fresh build's
-- definitions (pg_get_functiondef) and checked by scripts/check_migrations.sh.
set search_path = ul, public;
set check_function_bodies = off;   -- functions refer to each other; pg_dump loads them the same way
DROP FUNCTION ul.cells_changed_after(p_app integer, p_read_at bigint, p_lines jsonb);
CREATE OR REPLACE FUNCTION ul.cells_changed_after(p_app integer, p_read_at bigint, p_lines jsonb)
 RETURNS TABLE(i integer, tx bigint, n integer)
 LANGUAGE plpgsql
 STABLE
AS $function$
declare x jsonb; f ul.claim; k int := 0; v bigint; v_n int;
begin
  for x in select * from jsonb_array_elements(p_lines) loop
    k := k + 1;
    f := ul.api_line(p_app, x || '{"amount": 1}', 'O_LEDGER');
    select max(q.t), count(*) into v, v_n from (
        select c.tx t from ul.claim c
        where c.tenant_id = ul.t() and c.scenario_id = f.scenario_id and c.period_id = f.period_id and c.entity_id = f.entity_id
          and c.account_id = f.account_id and c.workspace_id is null and c.tx > p_read_at
          and (f.counterparty_id is null or c.counterparty_id = f.counterparty_id)
          and (f.d1 is null or c.d1 = f.d1) and (f.d2 is null or c.d2 = f.d2) and (f.d3 is null or c.d3 = f.d3) and (f.d4 is null or c.d4 = f.d4)
          and (f.d5 is null or c.d5 = f.d5) and (f.d6 is null or c.d6 = f.d6) and (f.d7 is null or c.d7 = f.d7) and (f.d8 is null or c.d8 = f.d8)
          and (f.d9 is null or c.d9 = f.d9) and (f.d10 is null or c.d10 = f.d10)
        union all
        select r.tx from ul.claim_retraction r join ul.claim c on c.tenant_id = r.tenant_id and c.scenario_class = r.scenario_class
          and c.fiscal_year = r.fiscal_year and c.claim_id = r.claim_id
        where r.tenant_id = ul.t() and r.tx > p_read_at and c.scenario_id = f.scenario_id and c.period_id = f.period_id
          and c.entity_id = f.entity_id and c.account_id = f.account_id and c.workspace_id is null
          and (f.counterparty_id is null or c.counterparty_id = f.counterparty_id)
          and (f.d1 is null or c.d1 = f.d1) and (f.d2 is null or c.d2 = f.d2) and (f.d3 is null or c.d3 = f.d3) and (f.d4 is null or c.d4 = f.d4)
          and (f.d5 is null or c.d5 = f.d5) and (f.d6 is null or c.d6 = f.d6) and (f.d7 is null or c.d7 = f.d7) and (f.d8 is null or c.d8 = f.d8)
          and (f.d9 is null or c.d9 = f.d9) and (f.d10 is null or c.d10 = f.d10)) q;
    if v is not null then i := k; tx := v; n := v_n; return next; end if;
  end loop;
end $function$

;

CREATE OR REPLACE FUNCTION ul.raise_read_conflicts(p_app integer, p_read_at bigint, p_lines jsonb, p_info jsonb)
 RETURNS void
 LANGUAGE plpgsql
AS $function$
declare v_caller text := current_setting('ul.clearance', true); v_head bigint; v_full jsonb; v_seen jsonb; k int; x jsonb;
        v_tx bigint; v_hidden bool; v_flt jsonb; v_read numeric; v_now numeric; v_by text; out jsonb := '[]'; v_bad text[] := '{}';
        v_newest bigint := 0;
begin
  if p_read_at is null then return; end if;
  v_head := (select coalesce(max(l.tx), 0) from ul.commit_log l where l.tenant_id = ul.t());
  if p_read_at > v_head then raise exception 'read_at %: no such commit', p_read_at; end if;
  perform set_config('ul.clearance', 'restricted', true);
  select jsonb_object_agg(q.i::text, jsonb_build_object('tx', q.tx, 'n', q.n)) into v_full from ul.cells_changed_after(p_app, p_read_at, p_lines) q;
  perform set_config('ul.clearance', v_caller, true);
  if v_full is null then return; end if;
  select coalesce(jsonb_object_agg(q.i::text, jsonb_build_object('tx', q.tx, 'n', q.n)), '{}') into v_seen
    from ul.cells_changed_after(p_app, p_read_at, p_lines) q;
  for k in select e.key::int from jsonb_each(v_full) e order by 1 loop
    x := p_lines->(k - 1);
    v_tx := (v_full->k::text->>'tx')::bigint;
    v_newest := greatest(v_newest, v_tx);
    v_bad := v_bad || format('cell %s (commit %s)', coalesce((p_info->(k - 1)->>'cell')::int, k), v_tx);
    v_hidden := coalesce((v_seen->k::text->>'n')::int, 0) < (v_full->k::text->>'n')::int;
    v_read := null; v_now := null; v_by := null;
    if not v_hidden then
      v_flt := jsonb_build_object('Entity', jsonb_build_array(x->>'entity'), 'Account', jsonb_build_array(x->>'account'))
               || coalesce((select jsonb_object_agg(e.key, jsonb_build_array(e.value)) from jsonb_each(coalesce(x->'dims', '{}')) e), '{}');
      select sum(z.amount) into v_read from ledger.grid(x->>'scenario', x->>'period', x->>'period', v_flt, p_read_at) z;
      select sum(z.amount) into v_now from ledger.grid(x->>'scenario', x->>'period', x->>'period', v_flt, v_head) z;
      select p.display_name into v_by from ul.commit_log l join ul.principal p on p.tenant_id = l.tenant_id and p.principal_id = l.actor_id
       where l.tenant_id = ul.t() and l.tx = (v_seen->k::text->>'tx')::bigint;
    end if;
    out := out || jsonb_build_array(coalesce(p_info->(k - 1), jsonb_build_object('cell', k))
                  || jsonb_build_object('commit', v_tx, 'read', v_read::text, 'now', v_now::text, 'changed_by', v_by)
                  || case when v_hidden then '{"hidden": true}'::jsonb else '{}' end);
  end loop;
  raise exception 'conflict: % changed after commit %, the one this form was read at; nothing was saved: read the form again at commit % or later',
    array_to_string(v_bad, ', '), p_read_at, v_newest
    using errcode = 'UL409', detail = jsonb_build_object('cells', v_bad, 'read_at', p_read_at, 'now_at', v_head, 'newest_tx', v_newest,
                                                         'conflicts', out)::text;
end $function$

;

CREATE OR REPLACE FUNCTION ledger.submit_form(p_request uuid, p_grid text, p_cells jsonb, p_read_at bigint DEFAULT NULL::bigint)
 RETURNS bigint
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'ul', 'pg_temp'
AS $function$
declare b ul.login_binding := ul.bind_login(); g jsonb; x jsonb; lines jsonb := '[]'; i int := 0;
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
    perform ul.raise_read_conflicts(b.application_id, p_read_at, lines,
                                    (select jsonb_agg(jsonb_build_object('cell', q)) from generate_series(1, jsonb_array_length(lines)) q));
  end if;
  return ledger.submit(p_request, 'input', lines);
end $function$

;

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
  select body into g from ul.definition where tenant_id = b.tenant_id and application_id = b.application_id and kind = 'grid' and code = p_grid
     and status = 'active' and tx_to is null;
  if g is null then raise exception 'no grid %', p_grid; end if;
  if not g ? 'writable' then raise exception 'grid % is not a form', p_grid; end if;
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
    v_dims := k - 'Scenario' - 'Period' - 'Entity' - 'Account' - 'Unit' - 'Variance';
    places := places || jsonb_build_array(jsonb_build_object('scenario', v_sc, 'period', v_per, 'entity', v_ent, 'account', v_acc, 'dims', v_dims));
    flts := flts || jsonb_build_array((select jsonb_object_agg(e.key, jsonb_build_array(e.value)) from jsonb_each(k - 'Scenario' - 'Period' - 'Unit' - 'Variance') e));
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
                                                                         and mm.application_id = b.application_id and mm.code = g->'writable'->>'model')),
             count(*) filter (where not (c.kind in ('input', 'spread', 'driver', 'override') and c.journal_id is null
                                         and c.model_id = (select mm.model_id from ul.model mm where mm.tenant_id = b.tenant_id
                                                           and mm.application_id = b.application_id and mm.code = g->'writable'->>'model')))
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
      ids := ids || coalesce((select jsonb_agg(jsonb_build_object('claim_id', y, 'reason', 'cleared in grid ' || p_grid)) from unnest(v_mine) y), '[]');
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
end $function$

;

revoke all on function ul.cells_changed_after(p_app integer, p_read_at bigint, p_lines jsonb) from public;

grant execute on function ul.cells_changed_after(p_app integer, p_read_at bigint, p_lines jsonb) to public;

grant execute on function ul.cells_changed_after(p_app integer, p_read_at bigint, p_lines jsonb) to app;

grant execute on function ul.cells_changed_after(p_app integer, p_read_at bigint, p_lines jsonb) to ledger_owner;

revoke all on function ul.raise_read_conflicts(p_app integer, p_read_at bigint, p_lines jsonb, p_info jsonb) from public;

grant execute on function ul.raise_read_conflicts(p_app integer, p_read_at bigint, p_lines jsonb, p_info jsonb) to public;

grant execute on function ul.raise_read_conflicts(p_app integer, p_read_at bigint, p_lines jsonb, p_info jsonb) to app;

grant execute on function ul.raise_read_conflicts(p_app integer, p_read_at bigint, p_lines jsonb, p_info jsonb) to ledger_owner;

