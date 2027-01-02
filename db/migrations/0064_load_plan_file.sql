-- Loading a plan file on screen (decision 79): ledger.load_file stages a file's rows, makes one line per row in the
-- account's minor units and posts it through ul.stage_post, which now takes the application to post into (the caller's),
-- so every claim keeps its lineage to its row; with preview it runs the same checks, keeps nothing and returns the lines
-- that would post. Functions from the draft tool; the grant by hand.
set search_path = ul, public;
set check_function_bodies = off;   -- functions refer to each other; pg_dump loads them the same way
drop function ul.stage_post(p_staging uuid, p_actor uuid);

CREATE OR REPLACE FUNCTION ledger.load_file(p_file_name text, p_rows jsonb, p_preview boolean DEFAULT false)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'ul', 'pg_temp'
AS $function$
declare b ul.login_binding := ul.bind_login(); v_sys int; v_con uuid; v_id uuid := gen_random_uuid(); v_tx bigint; r jsonb; i int := 0;
        v_sc text; v_ent int; v_acc int; v_unit text; v_scale int; v_txt text; v_amt numeric; v_dims jsonb; k text;
        lines jsonb := '[]'; totals jsonb := '{}'; v_drop text; v_line jsonb; out jsonb;
begin
  if coalesce(btrim(p_file_name), '') = '' then raise exception 'a file needs a name' using errcode = 'UL422'; end if;
  if jsonb_typeof(p_rows) <> 'array' or jsonb_array_length(p_rows) = 0 then raise exception 'the file has no rows' using errcode = 'UL422'; end if;
  if jsonb_array_length(p_rows) > 10000 then raise exception 'a file loads at most 10,000 rows' using errcode = 'UL422'; end if;
  select system_id into v_sys from ul.external_system where tenant_id = b.tenant_id and code = 'FILE';
  select definition_id into v_con from ul.definition where tenant_id = b.tenant_id and kind = 'data_contract' and code = 'plan_lines'
     and status = 'active' and tx_to is null order by application_id = b.application_id desc limit 1;
  if v_sys is null or v_con is null then raise exception 'this organisation has no file drop for plan files' using errcode = 'UL422'; end if;
  for r in select * from jsonb_array_elements(p_rows) loop
    i := i + 1; v_drop := null; v_line := null; v_amt := null;
    v_sc := coalesce(nullif(btrim(r->>'scenario'), ''),
                     (select s.code from ul.scenario s where s.tenant_id = b.tenant_id and s.application_id = b.application_id and s.purpose = 'main'
                       and (select count(*) from ul.scenario x where x.tenant_id = b.tenant_id and x.application_id = b.application_id and x.purpose = 'main') = 1));
    if v_sc is null then raise exception 'row %: name the scenario (this application has more than one)', i using errcode = 'UL422'; end if;
    select m.member_id into v_ent from ul.member m join ul.dim d on d.tenant_id = m.tenant_id and d.dim_id = m.dim_id
     where m.tenant_id = b.tenant_id and d.application_id = b.application_id and d.role = 'entity' and m.code = btrim(r->>'entity');
    if v_ent is null then raise exception 'row %: no entity % in this application', i, coalesce(r->>'entity', '(empty)') using errcode = 'UL422'; end if;
    select m.member_id into v_acc from ul.member m join ul.dim d on d.tenant_id = m.tenant_id and d.dim_id = m.dim_id
     where m.tenant_id = b.tenant_id and d.application_id = b.application_id and d.role = 'account' and m.code = btrim(r->>'account');
    if v_acc is null then raise exception 'row %: no account % in this application', i, coalesce(r->>'account', '(empty)') using errcode = 'UL422'; end if;
    if exists (select 1 from ul.link l join ul.member m on m.tenant_id = l.tenant_id and m.member_id = v_acc
               where l.tenant_id = b.tenant_id and l.to_member_id = v_acc and l.tx_to is null and l.change_set_id is null
                 and l.link_type_id = ul.explore_tree(b.application_id, m.dim_id)) then
      raise exception 'row %: % is a total; load the accounts under it', i, r->>'account' using errcode = 'UL422'; end if;
    v_unit := ul.line_unit(v_ent, v_acc);
    v_scale := (select u.scale from ul.unit u where u.tenant_id = b.tenant_id and u.code = v_unit);
    if v_scale is null then raise exception 'row %: account % holds no amounts', i, r->>'account' using errcode = 'UL422'; end if;
    v_txt := replace(replace(btrim(coalesce(r->>'amount', '')), ',', ''), ' ', '');
    if v_txt = '' then v_drop := 'no amount';
    elsif v_txt !~ '^-?\d+(\.\d+)?$' then raise exception 'row %: % is not a number', i, r->>'amount' using errcode = 'UL422';
    else
      v_amt := v_txt::numeric * 10 ^ v_scale;
      if v_amt <> trunc(v_amt) then raise exception 'row %: % has more decimals than % keeps (%)', i, r->>'amount', v_unit, v_scale using errcode = 'UL422'; end if;
      if v_amt = 0 then v_drop := 'zero'; end if;
    end if;
    v_dims := '{}';
    for k in select jsonb_object_keys(r) loop
      if lower(k) not in ('account', 'entity', 'period', 'amount', 'scenario') and nullif(btrim(r->>k), '') is not null then
        v_dims := v_dims || jsonb_build_object(k, btrim(r->>k)); end if;
    end loop;
    v_line := jsonb_build_object('scenario', v_sc, 'period', btrim(r->>'period'), 'entity', btrim(r->>'entity'), 'account', btrim(r->>'account'),
                                 'unit', v_unit, 'amount', case when v_drop is null then v_amt::bigint else coalesce(v_amt, 0)::bigint end)
              || case when v_dims <> '{}' then jsonb_build_object('dims', v_dims) else '{}' end;
    if v_drop is null then
      totals := jsonb_set(totals, array[v_unit], to_jsonb(coalesce((totals->>v_unit)::bigint, 0) + v_amt::bigint)); end if;
    lines := lines || jsonb_build_array(jsonb_build_object('n', i, 'line', case when v_drop is null then v_line end, 'd', v_drop, 'scale', v_scale));
  end loop;
  if p_preview then
    begin
      out := ledger.load_file(p_file_name, p_rows, false);   -- every check the post makes, then undone below
      raise exception using errcode = 'UL0PV', message = 'preview only';
    exception when sqlstate 'UL0PV' then null;
    end;
    return jsonb_build_object('preview', true, 'file', btrim(p_file_name), 'rows', i, 'claims', out->'claims', 'dropped', out->'dropped',
      'lines', coalesce((select jsonb_agg(x->'line' || jsonb_build_object('row', (x->>'n')::int, 'scale', (x->>'scale')::int, 'amount', x->'line'->>'amount')
                                          order by (x->>'n')::int)
                         from jsonb_array_elements(lines) x where jsonb_typeof(x->'line') = 'object'), '[]'),
      'left_out', coalesce((select jsonb_agg(jsonb_build_object('row', (x->>'n')::int, 'reason', x->>'d') order by (x->>'n')::int)
                            from jsonb_array_elements(lines) x where x->>'d' is not null), '[]'),
      'totals', totals);
  end if;
  v_tx := ul.begin_commit(b.principal_id, 'load', sha256(convert_to(p_rows::text, 'UTF8')));
  insert into ul.staging_batch (tenant_id, staging_id, system_id, contract_id, file_name, file_hash, row_count, control_totals, staged_by, tx)
  values (b.tenant_id, v_id, v_sys, v_con, btrim(p_file_name), sha256(convert_to(p_rows::text, 'UTF8')), i,
          jsonb_build_object('rows', i, 'amount_by_unit', totals), b.principal_id, v_tx);
  insert into ul.staging_row (tenant_id, staging_id, row_no, raw) select b.tenant_id, v_id, x.n, x.v from jsonb_array_elements(p_rows) with ordinality x(v, n);
  insert into ul.staging_line (tenant_id, staging_id, line_no, source_rows, steps, line, dropped)
  select b.tenant_id, v_id, (x->>'n')::int, array[(x->>'n')::int], '{}', nullif(x->'line', 'null'::jsonb),
         case when x->'line' is null or jsonb_typeof(x->'line') = 'null' then x->>'d' end
  from jsonb_array_elements(lines) x;
  out := ul.stage_post(v_id, b.principal_id, b.application_id);
  return out || jsonb_build_object('file', btrim(p_file_name), 'rows', i);
end $function$;

alter function ledger.load_file(p_file_name text, p_rows jsonb, p_preview boolean) owner to ledger_owner;

revoke all on function ledger.load_file(p_file_name text, p_rows jsonb, p_preview boolean) from public;

grant execute on function ledger.load_file(p_file_name text, p_rows jsonb, p_preview boolean) to ledger_login;

CREATE OR REPLACE FUNCTION ul.stage_post(p_staging uuid, p_actor uuid, p_app integer DEFAULT NULL::integer)
 RETURNS jsonb
 LANGUAGE plpgsql
AS $function$
declare b ul.staging_batch; n bigint; lb uuid := gen_random_uuid(); missing int[]; bad record; got jsonb; posted bigint; v_line record;
        f ul.claim; cid bigint;
begin
  select * into b from ul.staging_batch where tenant_id = ul.t() and staging_id = p_staging;
  if b.staging_id is null then raise exception 'no staging batch %', p_staging; end if;
  if exists (select 1 from ul.staging_posting where tenant_id = ul.t() and staging_id = p_staging) then
    raise exception 'staging batch % is already posted', p_staging; end if;
  if (select count(*) from ul.staging_row where tenant_id = ul.t() and staging_id = p_staging) <> b.row_count then
    raise exception 'the file has % rows but % are staged', b.row_count, (select count(*) from ul.staging_row where tenant_id = ul.t() and staging_id = p_staging); end if;
  -- every source row ends up in a line, posted or dropped with a reason
  select array_agg(r.row_no order by r.row_no) into missing from ul.staging_row r
   where r.tenant_id = ul.t() and r.staging_id = p_staging
     and not exists (select 1 from ul.staging_line l where l.tenant_id = r.tenant_id and l.staging_id = r.staging_id and r.row_no = any(l.source_rows));
  if missing is not null then raise exception 'source rows % reach no line', missing[1:10]; end if;
  -- the lines add up to the file's control totals in every currency (dropped lines count as what the file held)
  select coalesce(jsonb_object_agg(u, s), '{}') into got from (
    select coalesce(l.line->>'unit', l.line->>'source_unit') u, sum((l.line->>'amount')::numeric) s
    from ul.staging_line l where l.tenant_id = ul.t() and l.staging_id = p_staging and l.line is not null group by 1) x;
  if got is distinct from (b.control_totals->'amount_by_unit') then
    raise exception 'the lines add up to % but the file''s control totals are %', got, b.control_totals->'amount_by_unit'; end if;
  n := ul.begin_commit(p_actor, 'load', b.file_hash);
  insert into ul.load_batch (tenant_id, load_batch_id, system_id, contract_id, file_hash, row_count, control_totals, tx)
  values (ul.t(), lb, b.system_id, b.contract_id, b.file_hash, b.row_count, b.control_totals, n);
  for v_line in select * from ul.staging_line where tenant_id = ul.t() and staging_id = p_staging and dropped is null order by line_no loop
    begin
      -- the application the file is loaded into: the caller's (ledger.load_file), else the contract's
      f := ul.api_line(coalesce(p_app, (select application_id from ul.definition where tenant_id = ul.t() and definition_id = b.contract_id)), v_line.line,
                       coalesce(v_line.line->>'origin', 'O_LEDGER'));
    insert into ul.claim (tenant_id, scenario_class, fiscal_year, tx, application_id, model_id, scenario_id, period_id, entity_id, account_id, flow_id,
                          origin_id, counterparty_id, book_id, d1, d2, d3, d4, d5, d6, d7, d8, d9, d10, unit_id, amount, kind, load_batch_id, source_row)
    values (ul.t(), f.scenario_class, f.fiscal_year, n, f.application_id,
            case when f.scenario_class = 'actual' then (select model_id from ul.model where tenant_id = ul.t() and application_id = f.application_id and kind = 'close' order by model_id limit 1)
                 else f.model_id end,
            f.scenario_id, f.period_id, f.entity_id, f.account_id, f.flow_id, f.origin_id, f.counterparty_id, f.book_id,
            f.d1, f.d2, f.d3, f.d4, f.d5, f.d6, f.d7, f.d8, f.d9, f.d10, f.unit_id, f.amount,
            case when f.scenario_class = 'actual' then 'fact' else 'input' end, lb, v_line.line_no)
    returning claim_id into cid;
    exception when others then      -- every check the claim passes (combinations, model scope, locks) names the line and its rows
      raise exception 'line % (source rows %): %', v_line.line_no, v_line.source_rows, sqlerrm;
    end;
    insert into ul.staging_posting values (ul.t(), p_staging, v_line.line_no, f.scenario_class, f.fiscal_year, cid, lb);
  end loop;
  get diagnostics posted = row_count;
  return jsonb_build_object('tx', n, 'load_batch', lb, 'claims', (select count(*) from ul.staging_posting where tenant_id = ul.t() and staging_id = p_staging),
                            'dropped', (select count(*) from ul.staging_line where tenant_id = ul.t() and staging_id = p_staging and dropped is not null));
end $function$;

revoke all on function ul.stage_post(p_staging uuid, p_actor uuid, p_app integer) from public;

grant execute on function ul.stage_post(p_staging uuid, p_actor uuid, p_app integer) to public;

grant execute on function ul.stage_post(p_staging uuid, p_actor uuid, p_app integer) to app;

grant execute on function ul.stage_post(p_staging uuid, p_actor uuid, p_app integer) to ledger_owner;
grant insert on ul.staging_batch, ul.staging_row, ul.staging_line, ul.staging_posting, ul.load_batch to ledger_owner;
