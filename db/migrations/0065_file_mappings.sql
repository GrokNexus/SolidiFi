-- Mapping another system's codes for a plan file (decision 79, Pentatope's "Start mapping" and "Add mapping list
-- first"): ul.file_member reads a file's code as a member or through the FILE drop's inbound mapping; ledger.load_file
-- lists codes with no match in a preview and refuses them on a post; ledger.save_file_mappings keeps an administrator's
-- mappings; ledger.file_mappings lists them and ledger.end_file_mapping ends one. Functions from the draft tool; the
-- grant by hand.
set search_path = ul, public;
set check_function_bodies = off;   -- functions refer to each other; pg_dump loads them the same way
CREATE OR REPLACE FUNCTION ledger.end_file_mapping(p_dimension text, p_code text)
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
     and d.tenant_id = m.tenant_id and d.dim_id = m.target_dim_id and d.code = p_dimension and m.source_code = p_code;
  get diagnostics n = row_count;
  if n = 0 then raise exception 'no mapping for % %', p_dimension, p_code using errcode = 'UL422'; end if;
  return ledger.file_mappings();
end $function$;

alter function ledger.end_file_mapping(p_dimension text, p_code text) owner to ledger_owner;

revoke all on function ledger.end_file_mapping(p_dimension text, p_code text) from public;

grant execute on function ledger.end_file_mapping(p_dimension text, p_code text) to ledger_login;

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
    'mappings', coalesce((select jsonb_agg(jsonb_build_object('dimension', d.code, 'code', m.source_code, 'member', t.code,
                                                            'since', m.tx_from, 'at', cl.at, 'by', p.display_name) order by d.code, m.source_code)
                          from ul.mapping m join ul.dim_def d on d.tenant_id = m.tenant_id and d.dim_id = m.target_dim_id
                          join ul.member t on t.tenant_id = m.tenant_id and t.member_id = m.target_member_id
                          join ul.commit_log cl on cl.tenant_id = m.tenant_id and cl.tx = m.tx_from
                          left join ul.principal p on p.tenant_id = cl.tenant_id and p.principal_id = cl.actor_id
                          where m.tenant_id = b.tenant_id and m.direction = 'inbound' and m.system_id = v_sys and m.tx_to is null), '[]'),
    'members', coalesce((select jsonb_object_agg(d.code, (select jsonb_agg(x.code order by x.code) from ul.member x
                                                          where x.tenant_id = d.tenant_id and x.dim_id = d.dim_id))
                         from ul.dim_def d where d.tenant_id = b.tenant_id
                           and exists (select 1 from ul.mapping m where m.tenant_id = d.tenant_id and m.target_dim_id = d.dim_id
                                         and m.direction = 'inbound' and m.system_id = v_sys and m.tx_to is null)), '{}'),
    'may_change', b.may_approve);
end $function$;

alter function ledger.file_mappings() owner to ledger_owner;

revoke all on function ledger.file_mappings() from public;

grant execute on function ledger.file_mappings() to ledger_login;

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
      if lower(k) not in ('account', 'entity', 'period', 'amount', 'scenario') and nullif(btrim(r->>k), '') is not null then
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
    v_txt := replace(replace(btrim(coalesce(r->>'amount', '')), ',', ''), ' ', '');
    if v_txt = '' then v_drop := 'no amount';
    elsif v_txt !~ '^-?\d+(\.\d+)?$' then raise exception 'row %: % is not a number', i, r->>'amount' using errcode = 'UL422';
    else
      v_amt := v_txt::numeric * 10 ^ v_scale;
      if v_amt <> trunc(v_amt) then raise exception 'row %: % has more decimals than % keeps (%)', i, r->>'amount', v_unit, v_scale using errcode = 'UL422'; end if;
      if v_amt = 0 then v_drop := 'zero'; end if;
    end if;
    v_line := jsonb_build_object('scenario', v_sc, 'period', btrim(r->>'period'),
                                 'entity', (select code from ul.member where tenant_id = b.tenant_id and member_id = v_ent),
                                 'account', (select code from ul.member where tenant_id = b.tenant_id and member_id = v_acc),
                                 'unit', v_unit, 'amount', case when v_drop is null then v_amt::bigint else coalesce(v_amt, 0)::bigint end)
              || case when v_dims <> '{}' then jsonb_build_object('dims', v_dims) else '{}' end;
    if v_drop is null then
      totals := jsonb_set(totals, array[v_unit], to_jsonb(coalesce((totals->>v_unit)::bigint, 0) + v_amt::bigint)); end if;
    lines := lines || jsonb_build_array(jsonb_build_object('n', i, 'line', case when v_drop is null then v_line end, 'd', v_drop, 'scale', v_scale));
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

CREATE OR REPLACE FUNCTION ledger.save_file_mappings(p_mappings jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'ul', 'pg_temp'
AS $function$
declare b ul.login_binding := ul.bind_login(); v_sys int; v_tx bigint; x jsonb; d ul.dim_def; v_mid int; n int := 0;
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
    update ul.mapping set tx_to = v_tx
     where tenant_id = b.tenant_id and direction = 'inbound' and system_id = v_sys and source_field = d.code and source_code = btrim(x->>'code')
       and tx_to is null;
    insert into ul.mapping (tenant_id, direction, system_id, target_dim_id, source_field, source_code, target_member_id, valid, tx_from)
    values (b.tenant_id, 'inbound', v_sys, d.dim_id, d.code, btrim(x->>'code'), v_mid, '(,)', v_tx);
    n := n + 1;
  end loop;
  return jsonb_build_object('commit', v_tx, 'mappings', n);
end $function$;

alter function ledger.save_file_mappings(p_mappings jsonb) owner to ledger_owner;

revoke all on function ledger.save_file_mappings(p_mappings jsonb) from public;

grant execute on function ledger.save_file_mappings(p_mappings jsonb) to ledger_login;

CREATE OR REPLACE FUNCTION ul.file_member(p_sys integer, p_dim integer, p_dim_code text, p_code text)
 RETURNS integer
 LANGUAGE plpgsql
 STABLE
AS $function$
begin
  return coalesce((select m.member_id from ul.member m where m.tenant_id = ul.t() and m.dim_id = p_dim and m.code = p_code),
                  (select m.member_id from ul.member m where m.tenant_id = ul.t() and m.dim_id = p_dim
                      and m.member_id = ul.map_inbound(p_sys, p_dim_code, p_code, current_date)));
end $function$;

revoke all on function ul.file_member(p_sys integer, p_dim integer, p_dim_code text, p_code text) from public;

grant execute on function ul.file_member(p_sys integer, p_dim integer, p_dim_code text, p_code text) to public;

grant execute on function ul.file_member(p_sys integer, p_dim integer, p_dim_code text, p_code text) to app;

grant execute on function ul.file_member(p_sys integer, p_dim integer, p_dim_code text, p_code text) to ledger_owner;
grant insert, update (tx_to) on ul.mapping to ledger_owner;
