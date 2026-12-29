-- Decision 165 (WP1): spread previews. ul.spread_plan, shared by ledger.spread_preview (books and locks nothing) and
-- ledger.spread_to_children (the booking, for services and agents); held leaves keep their value. From a fresh build's
-- definitions (db/tools/migration_draft.py), checked by scripts/check_migrations.sh.
-- Draft written by db/tools/migration_draft.py. Read it before committing it.
set search_path = ul, public;
set check_function_bodies = off;   -- functions refer to each other; pg_dump loads them the same way
CREATE OR REPLACE FUNCTION ledger.spread_preview(p_cell jsonb, p_total bigint, p_spread_profile text DEFAULT NULL::text, p_holds jsonb DEFAULT NULL::jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'ul', 'pg_temp'
AS $function$
declare b ul.login_binding := ul.bind_login(); m jsonb; v_over text := p_cell->>'over';
begin
  m := ul.spread_plan(b, p_cell, p_total, p_spread_profile, p_holds, false);
  return jsonb_build_object('total', p_total, 'over', v_over, 'period', m->>'period',
    'as_of_tx', (select max(l.tx) from ul.commit_log l where l.tenant_id = b.tenant_id),
    'leaves', (select jsonb_agg(jsonb_build_object('member', s.id, 'now', s.cur::text, 'new', s.new::text,
                 'kept', case when not s.ok then 'not allowed by the links' when s.held then 'held' end) order by s.id) from _sp s));
end $function$;

alter function ledger.spread_preview(p_cell jsonb, p_total bigint, p_spread_profile text, p_holds jsonb) owner to ledger_owner;

revoke all on function ledger.spread_preview(p_cell jsonb, p_total bigint, p_spread_profile text, p_holds jsonb) from public;

grant execute on function ledger.spread_preview(p_cell jsonb, p_total bigint, p_spread_profile text, p_holds jsonb) to ledger_login;

CREATE OR REPLACE FUNCTION ledger.spread_to_children(p_request uuid, p_cell jsonb, p_total bigint, p_spread_profile text DEFAULT NULL::text, p_evidence jsonb DEFAULT NULL::jsonb)
 RETURNS bigint
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'ul', 'pg_temp'
AS $function$
declare b ul.login_binding := ul.bind_login(); v_over text := p_cell->>'over'; v_lines jsonb; v_ask jsonb; prev record; m jsonb;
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
  m := ul.spread_plan(b, p_cell, p_total, p_spread_profile, null, true);
  select jsonb_agg(jsonb_build_object('scenario', p_cell->>'scenario',
                              'period', case when v_over = 'Period' then s.id else m->>'period' end,
                              'entity', case when v_over = m->>'entity_dim' then s.id else p_cell->>'entity' end,
                              'account', case when v_over = m->>'account_dim' then s.id else p_cell->>'account' end,
                              'dims', coalesce(p_cell->'dims', '{}') || case when v_over in ('Period', m->>'entity_dim', m->>'account_dim') then '{}'::jsonb
                                                                             else jsonb_build_object(v_over, s.id) end,
                              'amount', s.new - s.cur, 'kind', 'spread')
           || case when p_cell ? 'model' then jsonb_build_object('model', p_cell->>'model') else '{}' end order by s.id) into v_lines
  from _sp s where s.ok and not s.held and s.new <> s.cur;
  if v_lines is null then raise exception 'the members under the parent already hold this spread: nothing to write'; end if;
  return ledger.submit(p_request, case when is_agent then 'propose_input' else 'input' end, v_lines, coalesce(p_evidence, '{}') || v_ask);
end $function$;

CREATE OR REPLACE FUNCTION ul.spread_plan(b ul.login_binding, p_cell jsonb, p_total bigint, p_spread_profile text, p_holds jsonb, p_lock boolean)
 RETURNS jsonb
 LANGUAGE plpgsql
AS $function$
declare v_over text := p_cell->>'over'; dv ul.dim; v_lt int; v_par int; v_pend date; v_per ul.period;
        prof jsonb; basis text; v_ref text; v_yb int; k text; filt jsonb := '{}'; cellmap jsonb := '{}'; v_rest bigint := 0;
        v_w numeric[]; v_ids text[]; n int; v_entd text; v_accd text;
begin
  if p_total is null or jsonb_typeof(p_cell) is distinct from 'object' or v_over is null then
    raise exception 'a spread needs a cell with "over" (the dimension to spread across) and a total'; end if;
  if p_holds is not null and jsonb_typeof(p_holds) <> 'array' then raise exception 'holds are a list of member codes'; end if;
  select code into v_entd from ul.dim where tenant_id = b.tenant_id and application_id = b.application_id and role = 'entity';
  select code into v_accd from ul.dim where tenant_id = b.tenant_id and application_id = b.application_id and role = 'account';
  select * into v_per from ul.period where tenant_id = b.tenant_id and label = p_cell->>'period' order by (grain = 'period') limit 1;
  if v_per.period_id is null then raise exception 'no period %', p_cell->>'period'; end if;
  v_pend := v_per.ends;
  -- decision 107: lock the cell's edit key before anything is read, so a second spread of the same parent (or any write
  -- to its account) waits and then reads what the first wrote. Spread over Account: the leaf accounts, locked below
  if p_lock and v_over not in (v_accd, v_entd) then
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
  create temp table if not exists _sp (id text, per text, ok bool, cur bigint, w numeric, ref_per text, held bool, new bigint) on commit drop;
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
    if p_lock and v_over in (v_accd, v_entd) then          -- the leaves are accounts or entities: one key each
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
  update _sp set held = id in (select jsonb_array_elements_text(coalesce(p_holds, '[]')));
  if not exists (select 1 from _sp where ok) then raise exception 'the links allow none of the members under the parent with the rest of the cell'; end if;
  if not exists (select 1 from _sp where ok and not held) then raise exception 'every member under the parent is held: nothing takes the total'; end if;
  select coalesce(sum(cur), 0) into v_rest from _sp where not ok or held;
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
  if basis in ('existing', 'reference') and not exists (select 1 from _sp where ok and not held and w > 0) then update _sp set w = -w where ok and not held; end if;
  if exists (select 1 from _sp where ok and not held and w < 0) then
    raise exception 'the weights mix signs (profile basis %): spread with an even or weights profile', basis; end if;
  if (select coalesce(sum(w), 0) from _sp where ok and not held) = 0 then
    if basis in ('weights', 'reference') then raise exception 'the profile''s weights for these members add up to zero'; end if;
    update _sp set w = 1;                     -- nothing there yet: evenly
  end if;
  select array_agg(id order by id), array_agg(w order by id) into v_ids, v_w from _sp where ok and not held;
  update _sp set new = cur;
  update _sp x set new = s.amount from ul.spread(p_total - v_rest, v_w, v_ids) s where x.id = v_ids[s.position_no];
  return jsonb_build_object('period', v_per.label, 'over', v_over, 'entity_dim', v_entd, 'account_dim', v_accd);
end $function$;

revoke all on function ul.spread_plan(b ul.login_binding, p_cell jsonb, p_total bigint, p_spread_profile text, p_holds jsonb, p_lock boolean) from public;

grant execute on function ul.spread_plan(b ul.login_binding, p_cell jsonb, p_total bigint, p_spread_profile text, p_holds jsonb, p_lock boolean) to public;

grant execute on function ul.spread_plan(b ul.login_binding, p_cell jsonb, p_total bigint, p_spread_profile text, p_holds jsonb, p_lock boolean) to app;

grant execute on function ul.spread_plan(b ul.login_binding, p_cell jsonb, p_total bigint, p_spread_profile text, p_holds jsonb, p_lock boolean) to ledger_owner;
