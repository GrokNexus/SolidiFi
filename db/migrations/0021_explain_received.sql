-- Milestone M1.6 (decision 75): ledger.explain_received, a received cell explained by its contracts and source cells.
-- From a fresh build's definitions (db/tools/migration_draft.py), checked by scripts/check_migrations.sh.
-- Draft written by db/tools/migration_draft.py. Read it before committing it.
set search_path = ul, public;
set check_function_bodies = off;   -- functions refer to each other; pg_dump loads them the same way
CREATE OR REPLACE FUNCTION ledger.explain_received(p_scenario text, p_period text, p_cell jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'ul', 'pg_temp'
AS $function$
declare b ul.login_binding := ul.bind_login(); v_entd text; v_accd text; v_acc text; v_ent text; per ul.period; d record; mv jsonb; g jsonb;
        pt jsonb; sp ul.period; members jsonb; filt jsonb; out jsonb := '[]'; cells jsonb; src text; n int := 0;
begin
  select code into v_entd from ul.dim where tenant_id = b.tenant_id and application_id = b.application_id and role = 'entity';
  select code into v_accd from ul.dim where tenant_id = b.tenant_id and application_id = b.application_id and role = 'account';
  v_acc := p_cell->>v_accd; v_ent := p_cell->>v_entd;
  if v_acc is null or v_ent is null then raise exception 'a cell names at least its entity and account: {dimension code: member code}'; end if;
  select * into per from ul.period where tenant_id = b.tenant_id and label = p_period and grain = 'period';
  if per.period_id is null then raise exception 'no month %', p_period; end if;
  for d in select x.code, x.version, x.body->'compiled' c, x.body->>'title' title from ul.calc_definitions(b.application_id) x
           where x.kind = 'model_contract' and exists (select 1 from jsonb_array_elements(x.body->'compiled'->'target') t where t->>'account' = v_acc)
           order by x.code loop
    cells := '[]';
    for mv in select * from jsonb_array_elements(d.c->'moves') m where m->>'target' = v_acc loop
      src := mv->>'source';
      for pt in select * from jsonb_array_elements(d.c->'timing'->'parts') loop
        exit when n >= 200;
        select * into sp from ul.period where tenant_id = b.tenant_id and calendar_id = per.calendar_id and grain = 'period'
          and starts = (per.starts - make_interval(months => (pt->>0)::int))::date;
        continue when sp.period_id is null;
        filt := jsonb_build_object(v_entd, jsonb_build_array(v_ent), v_accd, jsonb_build_array(src));
        members := null;
        for g in select * from jsonb_array_elements(coalesce(d.c->'grains', '[]')) loop
          continue when g->>'link_type' is null or p_cell->>(g->>'target_dim') is null;
          select jsonb_object_agg(f.code, l.weight) into members
          from ul.link l join ul.member f on f.tenant_id = l.tenant_id and f.member_id = l.from_member_id
          join ul.member t on t.tenant_id = l.tenant_id and t.member_id = l.to_member_id and t.code = p_cell->>(g->>'target_dim')
          where l.tenant_id = b.tenant_id and l.link_type_id = ul.lt(b.application_id, g->>'link_type') and l.change_set_id is null
            and l.tx_to is null and l.valid @> sp.ends;
          filt := filt || jsonb_build_object(g->>'source_dim', coalesce((select jsonb_agg(k) from jsonb_object_keys(members) k), '[]'));
          if members is null then filt := filt || jsonb_build_object(g->>'source_dim', jsonb_build_array('')); end if;
        end loop;
        -- a source dimension the caller may read only in aggregate (decision 64) names no member: the part is kept as hidden
        begin
        select cells || coalesce(jsonb_agg(jsonb_build_object('period', x.period, 'account', x.account, 'member', x.m, 'amount', x.amt::text,
                 'link_weight', case when members is not null then members->>x.m end, 'timing_share', (pt->>1) || '/' || (pt->>2),
                 'negated', (mv->>'negate')::bool) order by x.m), '[]'), n + count(*)
          into cells, n
        from (select g2.period, g2.account, coalesce((select g2.dims->>(gr->>'source_dim') from jsonb_array_elements(coalesce(d.c->'grains', '[]')) gr
                                                      where gr->>'link_type' is not null limit 1), g2.entity) m, sum(g2.amount) amt
              from ledger.grid(p_scenario, sp.label, sp.label, filt) g2 group by 1, 2, 3) x
        where members is not null or not exists (select 1 from jsonb_array_elements(coalesce(d.c->'grains', '[]')) gr where gr->>'link_type' is not null);
        exception when others then
          if sqlerrm not like '%only in aggregate%' then raise; end if;
          cells := cells || jsonb_build_array(jsonb_build_object('period', sp.label, 'account', src, 'hidden', true,
                     'members', jsonb_array_length(coalesce((select jsonb_agg(k) from jsonb_object_keys(members) k), '[]')),
                     'timing_share', (pt->>1) || '/' || (pt->>2), 'why', sqlerrm));
          n := n + 1;
        end;
      end loop;
    end loop;
    out := out || jsonb_build_array(jsonb_build_object('contract', d.code, 'version', d.version, 'title', d.title,
      'from_model', d.c->>'source_model', 'to_model', d.c->>'target_model', 'timing', d.c->'timing'->>'kind',
      'grain', (select jsonb_agg(jsonb_build_object('from', gr->>'source_dim', 'to', gr->>'target_dim', 'link', gr->>'link_type'))
                from jsonb_array_elements(coalesce(d.c->'grains', '[]')) gr), 'sources', cells));
  end loop;
  return jsonb_build_object('account', v_acc, 'period', p_period, 'received_through', out, 'truncated', n >= 200);
end $function$;

alter function ledger.explain_received(p_scenario text, p_period text, p_cell jsonb) owner to ledger_owner;

revoke all on function ledger.explain_received(p_scenario text, p_period text, p_cell jsonb) from public;

grant execute on function ledger.explain_received(p_scenario text, p_period text, p_cell jsonb) to ledger_login;
