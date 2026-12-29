-- Decision 165 (WP1): ledger.adjust_preview, an adjustment of chosen cells as a preview. From a fresh build's
-- definitions (db/tools/migration_draft.py), checked by scripts/check_migrations.sh.
-- Draft written by db/tools/migration_draft.py. Read it before committing it.
set search_path = ul, public;
set check_function_bodies = off;   -- functions refer to each other; pg_dump loads them the same way
CREATE OR REPLACE FUNCTION ledger.adjust_preview(p_cells jsonb, p_by jsonb, p_holds jsonb DEFAULT NULL::jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'ul', 'pg_temp'
AS $function$
declare b ul.login_binding := ul.bind_login(); x jsonb; i int := 0; cur bigint; v numeric; op text := p_by->>'op'; out jsonb := '[]';
        v_entd text; v_accd text; filt jsonb; k text; nw bigint; kept text;
begin
  if jsonb_typeof(p_cells) is distinct from 'array' or jsonb_array_length(p_cells) = 0 then raise exception 'an adjustment needs cells'; end if;
  perform ul.check_cells_cap(p_cells, 'cells');
  if op not in ('percent', 'amount', 'set') or (p_by->>'value') !~ '^-?[0-9]+(\.[0-9]+)?$' then
    raise exception 'an adjustment is a percent, an amount or a set value, with a number' using errcode = 'UL422'; end if;
  v := (p_by->>'value')::numeric;
  if op <> 'percent' and v <> trunc(v) then raise exception 'an amount is a whole number in minor units' using errcode = 'UL422'; end if;
  select code into v_entd from ul.dim where tenant_id = b.tenant_id and application_id = b.application_id and role = 'entity';
  select code into v_accd from ul.dim where tenant_id = b.tenant_id and application_id = b.application_id and role = 'account';
  for x in select * from jsonb_array_elements(p_cells) loop
    i := i + 1;
    filt := jsonb_build_object(v_entd, jsonb_build_array(x->>'entity'), v_accd, jsonb_build_array(x->>'account'));
    for k in select jsonb_object_keys(coalesce(x->'dims', '{}')) loop
      filt := filt || jsonb_build_object(k, jsonb_build_array(x->'dims'->>k)); end loop;
    -- every member the cell names exists: a filter on an unknown code would read the whole dimension
    for k in select jsonb_object_keys(filt) loop
      if not exists (select 1 from ul.member m join ul.dim d on d.tenant_id = m.tenant_id and d.dim_id = m.dim_id
                     where m.tenant_id = b.tenant_id and d.application_id = b.application_id and d.code = k and m.code = filt->k->>0) then
        raise exception 'cell %: no member % in %', i + 1, filt->k->>0, k using errcode = 'UL422'; end if;
    end loop;
    select sum(g.amount)::bigint into cur from ledger.grid(x->>'scenario', x->>'period', x->>'period', filt) g;
    kept := case when (i - 1)::text in (select jsonb_array_elements_text(coalesce(p_holds, '[]'))) then 'held'
                 when cur is null and op <> 'set' then 'holds nothing' end;
    nw := case when kept is not null then cur when op = 'set' then v::bigint when op = 'amount' then cur + v::bigint
               else cur + ul.round_half_even(cur * v / 100, 0)::bigint end;
    out := out || jsonb_build_array(jsonb_build_object('cell', i - 1, 'now', cur::text, 'new', nw::text, 'kept', kept));
  end loop;
  return jsonb_build_object('by', p_by, 'as_of_tx', (select max(l.tx) from ul.commit_log l where l.tenant_id = b.tenant_id), 'cells', out);
end $function$;

alter function ledger.adjust_preview(p_cells jsonb, p_by jsonb, p_holds jsonb) owner to ledger_owner;

revoke all on function ledger.adjust_preview(p_cells jsonb, p_by jsonb, p_holds jsonb) from public;

grant execute on function ledger.adjust_preview(p_cells jsonb, p_by jsonb, p_holds jsonb) to ledger_login;
