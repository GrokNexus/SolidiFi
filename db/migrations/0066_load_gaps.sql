-- The load gaps (decision 79, Pentatope's "Fill the load gaps"): file mappings by prefix and range (ul.file_member,
-- ledger.save_file_mappings, ledger.end_file_mapping by its match), twelve months across in one row and the same file
-- twice refused unless its load was undone (ledger.load_file), the recent loads and undoing one (ledger.recent_loads,
-- ledger.undo_load), and ledger.file_mappings with every dimension's members. Functions from the draft tool.
set search_path = ul, public;
set check_function_bodies = off;   -- functions refer to each other; pg_dump loads them the same way
drop function ledger.end_file_mapping(p_dimension text, p_code text);

CREATE OR REPLACE FUNCTION ledger.end_file_mapping(p_dimension text, p_code text, p_match text DEFAULT 'exact'::text, p_to text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'ul', 'pg_temp'
AS $function$
declare b ul.login_binding := ul.bind_login(); v_sys int; v_tx bigint; n int;
begin
  if not b.may_approve then raise exception 'only an administrator maps codes' using errcode = 'UL422'; end if;
  select system_id into v_sys from ul.external_system where tenant_id = b.tenant_id and code = 'FILE';
  v_tx := ul.begin_commit(b.principal_id, 'config', sha256(convert_to(p_dimension || '|' || p_code, 'UTF8')));
  update ul.mapping m set tx_to = v_tx from ul.dim_def d
   where m.tenant_id = b.tenant_id and m.direction = 'inbound' and m.system_id = v_sys and m.tx_to is null
     and d.tenant_id = m.tenant_id and d.dim_id = m.target_dim_id and d.code = p_dimension and m.source_code = p_code
     and m.match = coalesce(p_match, 'exact') and coalesce(m.source_code_to, '') = coalesce(p_to, '');
  get diagnostics n = row_count;
  if n = 0 then raise exception 'no mapping for % %', p_dimension, p_code using errcode = 'UL422'; end if;
  return ledger.file_mappings();
end $function$;

alter function ledger.end_file_mapping(p_dimension text, p_code text, p_match text, p_to text) owner to ledger_owner;

revoke all on function ledger.end_file_mapping(p_dimension text, p_code text, p_match text, p_to text) from public;

grant execute on function ledger.end_file_mapping(p_dimension text, p_code text, p_match text, p_to text) to ledger_login;

CREATE OR REPLACE FUNCTION ledger.file_mappings()
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'ul', 'pg_temp'
AS $function$
declare b ul.login_binding := ul.bind_login(); v_sys int;
begin
  select system_id into v_sys from ul.external_system where tenant_id = b.tenant_id and code = 'FILE';
  return jsonb_build_object(
    'mappings', coalesce((select jsonb_agg(jsonb_build_object('dimension', d.code, 'code', m.source_code, 'match', m.match, 'to', m.source_code_to, 'member', t.code,
                                                            'since', m.tx_from, 'at', cl.at, 'by', p.display_name) order by d.code, m.source_code, m.match)
                          from ul.mapping m join ul.dim_def d on d.tenant_id = m.tenant_id and d.dim_id = m.target_dim_id
                          join ul.member t on t.tenant_id = m.tenant_id and t.member_id = m.target_member_id
                          join ul.commit_log cl on cl.tenant_id = m.tenant_id and cl.tx = m.tx_from
                          left join ul.principal p on p.tenant_id = cl.tenant_id and p.principal_id = cl.actor_id
                          where m.tenant_id = b.tenant_id and m.direction = 'inbound' and m.system_id = v_sys and m.tx_to is null), '[]'),
    'members', coalesce((select jsonb_object_agg(d.code, (select jsonb_agg(x.code order by x.code) from ul.member x
                                                          where x.tenant_id = d.tenant_id and x.dim_id = d.dim_id))
                         from ul.dim_def d where d.tenant_id = b.tenant_id and d.role in ('entity', 'account', 'custom') and ul.cleared(d.sensitivity)), '{}'),
    'may_change', b.may_approve);
end $function$;

CREATE OR REPLACE FUNCTION ledger.load_file(p_file_name text, p_rows jsonb, p_preview boolean DEFAULT false)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'ul', 'pg_temp'
AS $function$
declare b ul.login_binding := ul.bind_login(); v_sys int; v_con uuid; v_id uuid := gen_random_uuid(); v_tx bigint; r jsonb; i int := 0;
        v_sc text; v_ent int; v_acc int; v_unit text; v_scale int; v_txt text; v_amt numeric; v_dims jsonb; k text;
        lines jsonb := '[]'; totals jsonb := '{}'; v_drop text; v_line jsonb; out jsonb;
        v_edim ul.dim; v_adim ul.dim; v_cd ul.dim; v_mid int; unmapped jsonb := '{}'; v_miss bool;
        v_months text[]; v_cells jsonb; c jsonb; v_ln int := 0; v_hash bytea; v_prev record;
begin
  if coalesce(btrim(p_file_name), '') = '' then raise exception 'a file needs a name' using errcode = 'UL422'; end if;
  if jsonb_typeof(p_rows) <> 'array' or jsonb_array_length(p_rows) = 0 then raise exception 'the file has no rows' using errcode = 'UL422'; end if;
  if jsonb_array_length(p_rows) > 10000 then raise exception 'a file loads at most 10,000 rows' using errcode = 'UL422'; end if;
  select system_id into v_sys from ul.external_system where tenant_id = b.tenant_id and code = 'FILE';
  select definition_id into v_con from ul.definition where tenant_id = b.tenant_id and kind = 'data_contract' and code = 'plan_lines'
     and status = 'active' and tx_to is null order by application_id = b.application_id desc limit 1;
  if v_sys is null or v_con is null then raise exception 'this organisation has no file drop for plan files' using errcode = 'UL422'; end if;
  select * into v_edim from ul.dim d where d.tenant_id = b.tenant_id and d.application_id = b.application_id and d.role = 'entity';
  select * into v_adim from ul.dim d where d.tenant_id = b.tenant_id and d.application_id = b.application_id and d.role = 'account';
  -- months across (Pentatope's "Fill the load gaps"): a column named for a month of the application's calendar holds that
  -- month's amount, so one row can carry twelve
  v_months := array(select p.label from ul.period p join ul.application a on a.tenant_id = p.tenant_id and a.calendar_id = p.calendar_id
                    where p.tenant_id = b.tenant_id and a.application_id = b.application_id and p.grain = 'period');
  for r in select * from jsonb_array_elements(p_rows) loop
    i := i + 1; v_drop := null; v_line := null; v_amt := null;
    v_sc := coalesce(nullif(btrim(r->>'scenario'), ''),
                     (select s.code from ul.scenario s where s.tenant_id = b.tenant_id and s.application_id = b.application_id and s.purpose = 'main'
                       and (select count(*) from ul.scenario x where x.tenant_id = b.tenant_id and x.application_id = b.application_id and x.purpose = 'main') = 1));
    if v_sc is null then raise exception 'row %: name the scenario (this application has more than one)', i using errcode = 'UL422'; end if;
    v_ent := ul.file_member(v_sys, v_edim.dim_id, v_edim.code, btrim(r->>'entity'));
    v_acc := ul.file_member(v_sys, v_adim.dim_id, v_adim.code, btrim(r->>'account'));
    -- every other column names a dimension of the application; its code is the member's or mapped to one
    v_dims := '{}'; v_miss := false;
    for k in select jsonb_object_keys(r) loop
      if lower(k) not in ('account', 'entity', 'period', 'amount', 'scenario') and not (k = any (v_months)) and nullif(btrim(r->>k), '') is not null then
        select * into v_cd from ul.dim d where d.tenant_id = b.tenant_id and d.application_id = b.application_id and d.code = k and d.role = 'custom';
        if v_cd.dim_id is null then raise exception 'row %: the file''s column % is not a dimension of this application', i, k using errcode = 'UL422'; end if;
        v_mid := ul.file_member(v_sys, v_cd.dim_id, v_cd.code, btrim(r->>k));
        if v_mid is null then
          unmapped := jsonb_set(unmapped, array[k || '|' || btrim(r->>k)], coalesce(unmapped->(k || '|' || btrim(r->>k)), '[]') || to_jsonb(i)); v_miss := true;
        else v_dims := v_dims || jsonb_build_object(k, (select code from ul.member where tenant_id = b.tenant_id and member_id = v_mid)); end if;
      end if;
    end loop;
    if v_ent is null then
      unmapped := jsonb_set(unmapped, array[v_edim.code || '|' || coalesce(btrim(r->>'entity'), '')],
                            coalesce(unmapped->(v_edim.code || '|' || coalesce(btrim(r->>'entity'), '')), '[]') || to_jsonb(i)); v_miss := true; end if;
    if v_acc is null then
      unmapped := jsonb_set(unmapped, array[v_adim.code || '|' || coalesce(btrim(r->>'account'), '')],
                            coalesce(unmapped->(v_adim.code || '|' || coalesce(btrim(r->>'account'), '')), '[]') || to_jsonb(i)); v_miss := true; end if;
    if v_miss and not p_preview then
      raise exception 'row %: no % in this application and no mapping for it', i,
        case when v_acc is null then 'account ' || coalesce(r->>'account', '(empty)') when v_ent is null then 'entity ' || coalesce(r->>'entity', '(empty)')
             else 'member ' || (select string_agg(x.key, ', ') from jsonb_each(unmapped) x) end using errcode = 'UL422'; end if;
    continue when v_miss;
    if exists (select 1 from ul.link l join ul.member m on m.tenant_id = l.tenant_id and m.member_id = v_acc
               where l.tenant_id = b.tenant_id and l.to_member_id = v_acc and l.tx_to is null and l.change_set_id is null
                 and l.link_type_id = ul.explore_tree(b.application_id, m.dim_id)) then
      raise exception 'row %: % is a total; load the accounts under it', i, r->>'account' using errcode = 'UL422'; end if;
    v_unit := ul.line_unit(v_ent, v_acc);
    v_scale := (select u.scale from ul.unit u where u.tenant_id = b.tenant_id and u.code = v_unit);
    if v_scale is null then raise exception 'row %: account % holds no amounts', i, r->>'account' using errcode = 'UL422'; end if;
    -- the row's cells: its Period and Amount, or one per month column
    if r ? 'period' or r ? 'amount' then v_cells := jsonb_build_array(jsonb_build_object('p', btrim(r->>'period'), 'a', coalesce(r->>'amount', '')));
    else
      v_cells := coalesce((select jsonb_agg(jsonb_build_object('p', k2, 'a', r->>k2) order by array_position(v_months, k2))
                           from jsonb_object_keys(r) k2 where k2 = any (v_months) and nullif(btrim(r->>k2), '') is not null), '[]');
      if not exists (select 1 from jsonb_object_keys(r) k2 where k2 = any (v_months)) then
        raise exception 'row %: the file needs Period and Amount columns, or one column per month such as %', i, v_months[1] using errcode = 'UL422'; end if;
      if jsonb_array_length(v_cells) = 0 then v_cells := jsonb_build_array(jsonb_build_object('p', '', 'a', '')); end if;
    end if;
    for c in select * from jsonb_array_elements(v_cells) loop
      v_ln := v_ln + 1; v_drop := null; v_amt := null;
      v_txt := replace(replace(btrim(coalesce(c->>'a', '')), ',', ''), ' ', '');
      if v_txt = '' then v_drop := 'no amount';
      elsif v_txt !~ '^-?\d+(\.\d+)?$' then raise exception 'row %: % is not a number', i, c->>'a' using errcode = 'UL422';
      else
        v_amt := v_txt::numeric * 10 ^ v_scale;
        if v_amt <> trunc(v_amt) then raise exception 'row %: % has more decimals than % keeps (%)', i, c->>'a', v_unit, v_scale using errcode = 'UL422'; end if;
        if v_amt = 0 then v_drop := 'zero'; end if;
      end if;
      v_line := jsonb_build_object('scenario', v_sc, 'period', c->>'p',
                                   'entity', (select code from ul.member where tenant_id = b.tenant_id and member_id = v_ent),
                                   'account', (select code from ul.member where tenant_id = b.tenant_id and member_id = v_acc),
                                   'unit', v_unit, 'amount', case when v_drop is null then v_amt::bigint else coalesce(v_amt, 0)::bigint end)
                || case when v_dims <> '{}' then jsonb_build_object('dims', v_dims) else '{}' end;
      if v_drop is null then
        totals := jsonb_set(totals, array[v_unit], to_jsonb(coalesce((totals->>v_unit)::bigint, 0) + v_amt::bigint)); end if;
      lines := lines || jsonb_build_array(jsonb_build_object('n', v_ln, 'r', i, 'p', c->>'p', 'line', case when v_drop is null then v_line end, 'd', v_drop, 'scale', v_scale));
    end loop;
  end loop;
  if p_preview and unmapped <> '{}' then
    return jsonb_build_object('preview', true, 'file', btrim(p_file_name), 'rows', i, 'claims', 0, 'dropped', 0, 'lines', '[]'::jsonb,
      'left_out', '[]'::jsonb, 'totals', '{}'::jsonb,
      'unmapped', (select jsonb_agg(jsonb_build_object('dimension', split_part(x.key, '|', 1), 'code', substr(x.key, length(split_part(x.key, '|', 1)) + 2),
                                                       'rows', x.value) order by split_part(x.key, '|', 1), x.key) from jsonb_each(unmapped) x));
  end if;
  if p_preview then
    begin
      out := ledger.load_file(p_file_name, p_rows, false);   -- every check the post makes, then undone below
      raise exception using errcode = 'UL0PV', message = 'preview only';
    exception when sqlstate 'UL0PV' then null;
    end;
    return jsonb_build_object('preview', true, 'file', btrim(p_file_name), 'rows', i, 'claims', out->'claims', 'dropped', out->'dropped',
      'lines', coalesce((select jsonb_agg(x->'line' || jsonb_build_object('row', (x->>'r')::int, 'scale', (x->>'scale')::int, 'amount', x->'line'->>'amount')
                                          order by (x->>'n')::int)
                         from jsonb_array_elements(lines) x where jsonb_typeof(x->'line') = 'object'), '[]'),
      'left_out', coalesce((select jsonb_agg(jsonb_build_object('row', (x->>'r')::int, 'period', nullif(x->>'p', ''), 'reason', x->>'d') order by (x->>'n')::int)
                            from jsonb_array_elements(lines) x where x->>'d' is not null), '[]'),
      'totals', totals);
  end if;
  -- the same file twice is refused (decision 79), unless the load it was part of has been undone
  v_hash := sha256(convert_to(p_rows::text, 'UTF8'));
  loop
    select lb.load_batch_id, lb.tx, exists (select 1 from ul.staging_posting sp where sp.tenant_id = lb.tenant_id and sp.load_batch_id = lb.load_batch_id
                                              and not exists (select 1 from ul.claim_retraction q where q.tenant_id = sp.tenant_id and q.claim_id = sp.claim_id
                                                                and q.scenario_class = sp.scenario_class and q.fiscal_year = sp.fiscal_year)) live
      into v_prev from ul.load_batch lb where lb.tenant_id = b.tenant_id and lb.system_id = v_sys and lb.file_hash = v_hash;
    exit when v_prev.load_batch_id is null;
    if v_prev.live then raise exception 'this file was loaded at commit %; undo that load first to load it again', v_prev.tx using errcode = 'UL422'; end if;
    v_hash := sha256(v_hash || convert_to(v_prev.load_batch_id::text, 'UTF8'));   -- loaded again after an undo
  end loop;
  v_tx := ul.begin_commit(b.principal_id, 'load', v_hash);
  insert into ul.staging_batch (tenant_id, staging_id, system_id, contract_id, file_name, file_hash, row_count, control_totals, staged_by, tx)
  values (b.tenant_id, v_id, v_sys, v_con, btrim(p_file_name), v_hash, i,
          jsonb_build_object('rows', i, 'amount_by_unit', totals), b.principal_id, v_tx);
  insert into ul.staging_row (tenant_id, staging_id, row_no, raw) select b.tenant_id, v_id, x.n, x.v from jsonb_array_elements(p_rows) with ordinality x(v, n);
  insert into ul.staging_line (tenant_id, staging_id, line_no, source_rows, steps, line, dropped)
  select b.tenant_id, v_id, (x->>'n')::int, array[(x->>'r')::int], '{}', nullif(x->'line', 'null'::jsonb),
         case when x->'line' is null or jsonb_typeof(x->'line') = 'null' then x->>'d' end
  from jsonb_array_elements(lines) x;
  out := ul.stage_post(v_id, b.principal_id, b.application_id);
  return out || jsonb_build_object('file', btrim(p_file_name), 'rows', i);
end $function$;

CREATE OR REPLACE FUNCTION ledger.recent_loads(p_limit integer DEFAULT 20)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'ul', 'pg_temp'
AS $function$
declare b ul.login_binding := ul.bind_login();
begin
  return coalesce((select jsonb_agg(x order by (x->>'tx')::bigint desc) from (
    select jsonb_build_object('load', lb.load_batch_id, 'file', sb.file_name, 'tx', lb.tx, 'at', cl.at, 'by', p.display_name,
             'numbers', (select count(*) from ul.staging_posting sp where sp.tenant_id = lb.tenant_id and sp.load_batch_id = lb.load_batch_id),
             'undone', not exists (select 1 from ul.staging_posting sp where sp.tenant_id = lb.tenant_id and sp.load_batch_id = lb.load_batch_id
                                     and not exists (select 1 from ul.claim_retraction q where q.tenant_id = sp.tenant_id and q.claim_id = sp.claim_id
                                                       and q.scenario_class = sp.scenario_class and q.fiscal_year = sp.fiscal_year))) x
    from ul.load_batch lb
    join ul.staging_batch sb on sb.tenant_id = lb.tenant_id and sb.file_hash = lb.file_hash and sb.system_id = lb.system_id
    join ul.commit_log cl on cl.tenant_id = lb.tenant_id and cl.tx = lb.tx
    left join ul.principal p on p.tenant_id = cl.tenant_id and p.principal_id = cl.actor_id
    where lb.tenant_id = b.tenant_id
      and exists (select 1 from ul.staging_posting sp join ul.claim c on c.tenant_id = sp.tenant_id and c.claim_id = sp.claim_id
                    and c.scenario_class = sp.scenario_class and c.fiscal_year = sp.fiscal_year
                  where sp.tenant_id = lb.tenant_id and sp.load_batch_id = lb.load_batch_id and c.application_id = b.application_id)
    order by lb.tx desc limit greatest(1, least(coalesce(p_limit, 20), 200))) y(x)), '[]');
end $function$;

alter function ledger.recent_loads(p_limit integer) owner to ledger_owner;

revoke all on function ledger.recent_loads(p_limit integer) from public;

grant execute on function ledger.recent_loads(p_limit integer) to ledger_login;

CREATE OR REPLACE FUNCTION ledger.save_file_mappings(p_mappings jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'ul', 'pg_temp'
AS $function$
declare b ul.login_binding := ul.bind_login(); v_sys int; v_tx bigint; x jsonb; d ul.dim_def; v_mid int; n int := 0; v_match text;
begin
  if not b.may_approve then raise exception 'only an administrator maps codes' using errcode = 'UL422'; end if;
  if jsonb_typeof(p_mappings) <> 'array' or jsonb_array_length(p_mappings) = 0 then raise exception 'no mappings to save' using errcode = 'UL422'; end if;
  select system_id into v_sys from ul.external_system where tenant_id = b.tenant_id and code = 'FILE';
  if v_sys is null then raise exception 'this organisation has no file drop for plan files' using errcode = 'UL422'; end if;
  v_tx := ul.begin_commit(b.principal_id, 'config', sha256(convert_to(p_mappings::text, 'UTF8')));
  for x in select * from jsonb_array_elements(p_mappings) loop
    -- a mapping belongs to the organisation's dimension, so every application that binds it reads the same one
    select * into d from ul.dim_def where tenant_id = b.tenant_id and code = x->>'dimension';
    if d.dim_id is null then raise exception 'no dimension % in the library', x->>'dimension' using errcode = 'UL422'; end if;
    if coalesce(btrim(x->>'code'), '') = '' then raise exception 'a mapping needs the file''s code' using errcode = 'UL422'; end if;
    select member_id into v_mid from ul.member where tenant_id = b.tenant_id and dim_id = d.dim_id and code = x->>'member';
    if v_mid is null then raise exception 'no member % in %', x->>'member', d.code using errcode = 'UL422'; end if;
    v_match := coalesce(nullif(x->>'match', ''), case when nullif(btrim(x->>'to'), '') is not null then 'range' else 'exact' end);
    if v_match not in ('exact', 'prefix', 'range') then raise exception 'a mapping matches a code exactly, by prefix or by range' using errcode = 'UL422'; end if;
    if v_match = 'range' and coalesce(btrim(x->>'to'), '') = '' then raise exception 'a range mapping needs where it ends' using errcode = 'UL422'; end if;
    if v_match = 'range' and (case when btrim(x->>'code') ~ '^\d+$' and btrim(x->>'to') ~ '^\d+$' then btrim(x->>'code')::numeric > btrim(x->>'to')::numeric
                                   else btrim(x->>'code') > btrim(x->>'to') end) then
      raise exception 'a range runs from % up, not down to %', btrim(x->>'code'), btrim(x->>'to') using errcode = 'UL422'; end if;
    update ul.mapping set tx_to = v_tx
     where tenant_id = b.tenant_id and direction = 'inbound' and system_id = v_sys and source_field = d.code and source_code = btrim(x->>'code')
       and match = v_match and coalesce(source_code_to, '') = case when v_match = 'range' then btrim(x->>'to') else '' end and tx_to is null;
    insert into ul.mapping (tenant_id, direction, system_id, target_dim_id, match, source_field, source_code, source_code_to, target_member_id, valid, tx_from)
    values (b.tenant_id, 'inbound', v_sys, d.dim_id, v_match, d.code, btrim(x->>'code'), case when v_match = 'range' then btrim(x->>'to') end, v_mid, '(,)', v_tx);
    n := n + 1;
  end loop;
  return jsonb_build_object('commit', v_tx, 'mappings', n);
end $function$;

CREATE OR REPLACE FUNCTION ledger.undo_load(p_load uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'ul', 'pg_temp'
AS $function$
declare b ul.login_binding := ul.bind_login(); v_file text; v_ids jsonb; v_tx bigint; n int := 0; k int := 0;
begin
  select sb.file_name into v_file from ul.load_batch lb join ul.staging_batch sb on sb.tenant_id = lb.tenant_id and sb.file_hash = lb.file_hash
   and sb.system_id = lb.system_id where lb.tenant_id = b.tenant_id and lb.load_batch_id = p_load;
  if v_file is null then raise exception 'no load %', p_load using errcode = 'UL422'; end if;
  loop   -- in saves of at most the cells cap each (decision 114)
    select jsonb_agg(jsonb_build_object('claim_id', z.claim_id, 'reason', 'undo of the load of ' || v_file)), count(*) into v_ids, k from (
      select sp.claim_id from ul.staging_posting sp join ul.claim c on c.tenant_id = sp.tenant_id and c.claim_id = sp.claim_id
        and c.scenario_class = sp.scenario_class and c.fiscal_year = sp.fiscal_year
      where sp.tenant_id = b.tenant_id and sp.load_batch_id = p_load and c.application_id = b.application_id
        and not exists (select 1 from ul.claim_retraction q where q.tenant_id = sp.tenant_id and q.claim_id = sp.claim_id
                          and q.scenario_class = sp.scenario_class and q.fiscal_year = sp.fiscal_year)
      order by sp.claim_id limit ul.cells_cap()) z;
    exit when coalesce(k, 0) = 0;
    v_tx := ledger.submit(gen_random_uuid(), 'retract', v_ids);
    n := n + k;
  end loop;
  if n = 0 then raise exception 'the load of % is already undone, or is in another application', v_file using errcode = 'UL422'; end if;
  return jsonb_build_object('file', v_file, 'undone', n, 'commit', v_tx);
end $function$;

alter function ledger.undo_load(p_load uuid) owner to ledger_owner;

revoke all on function ledger.undo_load(p_load uuid) from public;

grant execute on function ledger.undo_load(p_load uuid) to ledger_login;

CREATE OR REPLACE FUNCTION ul.file_member(p_sys integer, p_dim integer, p_dim_code text, p_code text)
 RETURNS integer
 LANGUAGE plpgsql
 STABLE
AS $function$
declare num bool := p_code ~ '^\d+$';
begin
  return coalesce((select m.member_id from ul.member m where m.tenant_id = ul.t() and m.dim_id = p_dim and m.code = p_code),
                  (select m.member_id from ul.member m where m.tenant_id = ul.t() and m.dim_id = p_dim
                      and m.member_id = ul.map_inbound(p_sys, p_dim_code, p_code, current_date)),
                  (select x.target_member_id from ul.mapping x join ul.member m on m.tenant_id = x.tenant_id and m.member_id = x.target_member_id and m.dim_id = p_dim
                   where x.tenant_id = ul.t() and x.direction = 'inbound' and x.system_id = p_sys and x.source_field = p_dim_code and x.match = 'range'
                     and x.tx_to is null and x.valid @> current_date
                     and case when num and x.source_code ~ '^\d+$' and x.source_code_to ~ '^\d+$'
                              then p_code::numeric between x.source_code::numeric and x.source_code_to::numeric
                              else p_code between x.source_code and x.source_code_to end
                   order by x.priority, x.source_code desc limit 1),
                  (select x.target_member_id from ul.mapping x join ul.member m on m.tenant_id = x.tenant_id and m.member_id = x.target_member_id and m.dim_id = p_dim
                   where x.tenant_id = ul.t() and x.direction = 'inbound' and x.system_id = p_sys and x.source_field = p_dim_code and x.match = 'prefix'
                     and x.tx_to is null and x.valid @> current_date and left(p_code, length(x.source_code)) = x.source_code
                   order by length(x.source_code) desc, x.priority limit 1));
end $function$;
