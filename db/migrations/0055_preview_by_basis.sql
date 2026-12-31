-- Master data step MD2, decision 208 (the preview's part): before and after by basis (ul.cs_basis, in ledger.cs_preview
-- with the consumers a set reaches, decision 228).
set search_path = ul, public;
set check_function_bodies = off;   -- functions refer to each other; pg_dump loads them the same way
CREATE OR REPLACE FUNCTION ledger.cs_preview(p_cs uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'ul', 'pg_temp'
AS $function$
declare c ul.change_set := ul.cs_of_login(p_cs);
begin
  return jsonb_build_object('change_set', c.change_set_id, 'kind', c.kind, 'title', c.title, 'status', c.status,
    'effective', c.effective, 'created_by', c.created_by, 'fingerprint', encode(ul.cs_fingerprint(p_cs), 'hex'),
    'items', coalesce((select jsonb_agg(jsonb_build_object('item', i.item_no, 'kind', i.kind, 'op', i.op, 'key', i.object_key,
        'before', i.before, 'after', i.after, 'reason', i.reason, 'author', i.author_id, 'evidence', i.evidence,
        'validation', i.validation, 'outcome', i.outcome) order by i.item_no)
      from ul.change_item i where i.tenant_id = c.tenant_id and i.change_set_id = p_cs), '[]'::jsonb),
    'first_children', coalesce((select jsonb_agg(to_jsonb(f)) from ul.cs_first_children(p_cs) f), '[]'::jsonb),
    -- decision 226: the findings at the set's next stage, each with its severity and any acknowledgement
    'findings', coalesce((select jsonb_agg(to_jsonb(f)) from ul.cs_findings_at(p_cs, case when c.status = 'draft' then 'submit' else 'approve' end) f), '[]'::jsonb),
    -- decision 215: each operation, its selector, action and how many members it matched
    'operations', coalesce((select jsonb_agg(jsonb_build_object('op', o.op_no, 'dimension', (select code from ul.dim where tenant_id = o.tenant_id and dim_id = o.dim_id),
        'selector', o.selector, 'action', o.action, 'matched', o.matched, 'sample', to_jsonb(o.matched_codes[1:5])) order by o.op_no)
      from ul.change_op o where o.tenant_id = c.tenant_id and o.change_set_id = p_cs), '[]'::jsonb),
    -- decision 214: the members whose inherited values the set changes
    'follow_ons', coalesce((select jsonb_agg(to_jsonb(f)) from ul.cs_follow_ons(p_cs) f), '[]'::jsonb),
    'by_basis', coalesce((select jsonb_agg(to_jsonb(x)) from ul.cs_basis(p_cs) x), '[]'::jsonb),        -- decision 208
    'consumers', coalesce((select jsonb_agg(to_jsonb(x)) from ul.cs_consumers(p_cs) x), '[]'::jsonb),   -- decision 228
    -- a structure request's staged links (DH5's request inbox): each add, and each end with the parent it leaves
    'links', coalesce((select jsonb_agg(jsonb_build_object('op', l.cs_op, 'type', lt.code, 'member', ul.member_code(l.from_member_id),
        'parent', ul.member_code(coalesce(l.to_member_id, e.to_member_id)), 'from', lower(l.valid)) order by l.link_id)
      from ul.link l join ul.link_type lt on lt.tenant_id = l.tenant_id and lt.link_type_id = l.link_type_id
      left join ul.link e on e.tenant_id = l.tenant_id and e.link_id = l.ends_link_id
      where l.tenant_id = c.tenant_id and l.change_set_id = p_cs), '[]'::jsonb));
end $function$;

CREATE OR REPLACE FUNCTION ul.cs_basis(p_cs uuid)
 RETURNS TABLE(tree text, node text, depth integer, basis text, scenario text, fiscal_year integer, unit text, before bigint, after bigint, change bigint)
 LANGUAGE plpgsql
 STABLE
AS $function$
declare c ul.change_set; r record; b record; v_cal int;
begin
  select * into c from ul.change_set where tenant_id = ul.t() and change_set_id = p_cs;
  select calendar_id into v_cal from ul.application where tenant_id = ul.t() and application_id = c.application_id;
  for r in select distinct lt.link_type_id, lt.code, d.slot from ul.link l join ul.link_type lt on lt.tenant_id = l.tenant_id and lt.link_type_id = l.link_type_id
           and lt.semantic = 'hierarchy' join ul.dim d on d.tenant_id = lt.tenant_id and d.dim_id = lt.from_dim_id and d.slot is not null
           where l.tenant_id = ul.t() and l.change_set_id = p_cs order by lt.code loop
    for b in
      select 'actual' k, s.scenario_id, s.code,
             (select max(x.fiscal_year) from (select p.fiscal_year, max(p.ends) e from ul.period p where p.tenant_id = ul.t() and p.calendar_id = v_cal
                                               and p.grain = 'period' group by 1) x where x.e < c.effective) fy
      from ul.scenario s where s.tenant_id = ul.t() and s.application_id = c.application_id and s.scenario_class = 'actual' and s.purpose = 'main'
      union all
      (select 'plan', s.scenario_id, s.code, (select p.fiscal_year from ul.period p where p.tenant_id = ul.t() and p.calendar_id = v_cal and p.grain = 'period'
                                              and c.effective between p.starts and p.ends limit 1)
       from ul.scenario s where s.tenant_id = ul.t() and s.application_id = c.application_id and s.scenario_class = 'plan' and s.purpose = 'main'
       order by s.scenario_id limit 1)
      union all
      (select 'forecast', s.scenario_id, s.code, (select p.fiscal_year from ul.period p where p.tenant_id = ul.t() and p.calendar_id = v_cal and p.grain = 'period'
                                                  and c.effective between p.starts and p.ends limit 1)
       from ul.scenario s where s.tenant_id = ul.t() and s.application_id = c.application_id and s.scenario_class = 'forecast' and s.purpose = 'main'
       order by s.scenario_id desc limit 1)
    loop
      continue when b.fy is null;
      return query execute format($q$
        with top0 as (select m.member_id from ul.member m where m.tenant_id = ul.t() and m.dim_id = (select from_dim_id from ul.link_type where tenant_id = ul.t() and link_type_id = $1)
                        and exists (select 1 from ul.links_at($2) l where l.link_type_id = $1 and l.to_member_id = m.member_id)
                        and not exists (select 1 from ul.links_at($2) l where l.link_type_id = $1 and l.from_member_id = m.member_id)),
        nodes as (select member_id, 0 dp from top0
                  union select l.from_member_id, 1 from ul.links_at($2) l where l.link_type_id = $1 and l.to_member_id in (select member_id from top0)
                  union select l.from_member_id, 1 from ul.links_at_sets($2, null, array[$3]) l where l.link_type_id = $1 and l.to_member_id in (select member_id from top0)),
        facts as (select c.d%1$s leaf, c.unit_id, sum(c.amount) v
                  from ul.claim c join ul.period p on p.tenant_id = c.tenant_id and p.period_id = c.period_id
                  join ul.account_class a on a.tenant_id = c.tenant_id and a.account_id = c.account_id and a.tx_to is null
                  where c.tenant_id = ul.t() and c.scenario_id = $4 and p.fiscal_year = $5 and c.workspace_id is null and c.d%1$s is not null
                    and a.statement_class in ('revenue', 'expense')
                    and not exists (select 1 from ul.claim_retraction x where x.tenant_id = c.tenant_id and x.scenario_class = c.scenario_class
                                    and x.fiscal_year = c.fiscal_year and x.claim_id = c.claim_id)
                  group by 1, 2),
        bef as (select n.member_id node, f.unit_id, sum(f.v) v from nodes n
                join (select descendant_id d, ancestor_id a from ul.closure($1, $2) union all select member_id, member_id from nodes) w on w.a = n.member_id
                join facts f on f.leaf = w.d group by 1, 2),
        aft as (select n.member_id node, f.unit_id, sum(f.v) v from nodes n
                join (select descendant_id d, ancestor_id a from ul.closure_lens($1, $2, null, array[$3]) union all select member_id, member_id from nodes) w on w.a = n.member_id
                join facts f on f.leaf = w.d group by 1, 2)
        select $6::text, ul.member_code(n.member_id), n.dp::int, $7::text, $8::text, $5::int, (select code::text from ul.unit where tenant_id = ul.t() and unit_id = u.unit_id),
               bef.v::bigint, aft.v::bigint, (aft.v - bef.v)::bigint
        from (select member_id, min(dp) dp from nodes group by 1) n
        cross join (select unit_id from bef union select unit_id from aft) u
        left join bef on bef.node = n.member_id and bef.unit_id = u.unit_id
        left join aft on aft.node = n.member_id and aft.unit_id = u.unit_id
        where bef.v is not null or aft.v is not null
        order by 3, 2, 7$q$, r.slot)
      using r.link_type_id, c.effective, p_cs, b.scenario_id, b.fy, r.code, b.k, b.code;
    end loop;
  end loop;
end $function$;

revoke all on function ul.cs_basis(p_cs uuid) from public;

grant execute on function ul.cs_basis(p_cs uuid) to public;

grant execute on function ul.cs_basis(p_cs uuid) to app;

grant execute on function ul.cs_basis(p_cs uuid) to ledger_owner;
