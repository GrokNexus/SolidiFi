-- Dimensions step DH2, decision 181: a policy per link type and approval by a role. ul.cs_policy_check also reads
-- approval_policy definitions that apply to one link type, and a policy step named "role:<code>" takes the author or
-- approver to hold that role on the change set's date.
set search_path = ul, public;
set check_function_bodies = off;   -- functions refer to each other; pg_dump loads them the same way
CREATE OR REPLACE FUNCTION ul.cs_policy_check(p_cs uuid, p_step text, p_who uuid)
 RETURNS void
 LANGUAGE plpgsql
AS $function$
declare c ul.change_set; r record; v_live bool;
begin
  select * into c from ul.change_set where tenant_id = ul.t() and change_set_id = p_cs;
  if p_step = 'approve' and (select kind from ul.principal where tenant_id = ul.t() and principal_id = p_who) = 'agent' then
    raise exception 'an AI agent cannot approve a structure change' using errcode = 'UL403'; end if;
  v_live := (select live_from_tx is not null from ul.tenant where tenant_id = ul.t());
  for r in
    with pol as (select d.code pol_code, d.body, dm.dim_id from ul.definition d
                 join ul.dim dm on dm.tenant_id = d.tenant_id and dm.application_id = c.application_id and dm.code = d.body->>'dimension'
                 where d.tenant_id = ul.t() and d.application_id = c.application_id and d.kind = 'approval_policy' and d.status = 'active'
                   and d.tx_to is null and d.body->>'applies_to' = 'structure'),
         lpol as (select d.code pol_code, d.body, t.link_type_id from ul.definition d
                  join ul.link_type t on t.tenant_id = d.tenant_id and t.link_type_id = ul.lt(c.application_id, d.body->>'link_type')
                  where d.tenant_id = ul.t() and d.application_id = c.application_id and d.kind = 'approval_policy' and d.status = 'active'
                    and d.tx_to is null and d.body->>'applies_to' = 'links'),
         roles as (select ro.code from ul.principal_role pr join ul.role ro on ro.tenant_id = pr.tenant_id and ro.role_id = pr.role_id
                   where pr.tenant_id = ul.t() and pr.principal_id = p_who and pr.tx_to is null and pr.valid @> c.effective
                     and ro.application_id = c.application_id),
         touched as (select t.member_id from ul.cs_touched(p_cs) t
                     union
                     select m.member_id from ul.change_item i join ul.dim dd on dd.tenant_id = i.tenant_id and dd.application_id = c.application_id
                       and dd.code = i.object_key->>'dim'
                     join ul.member m on m.tenant_id = i.tenant_id and m.dim_id = dd.dim_id and m.code = i.object_key->>'code'
                     where i.tenant_id = ul.t() and i.change_set_id = p_cs),
         tm as (select pol.*, m.member_id, m.code from touched x join ul.member m on m.tenant_id = ul.t() and m.member_id = x.member_id
                join pol on pol.dim_id = m.dim_id
                where not (coalesce((pol.body->>'free_until_live')::bool, false) and not v_live)
                union
                select lpol.pol_code, lpol.body, m.dim_id, m.member_id, m.code
                from ul.link l join lpol on lpol.link_type_id = l.link_type_id
                join ul.member m on m.tenant_id = l.tenant_id and m.member_id = l.from_member_id
                where l.tenant_id = ul.t() and l.change_set_id = p_cs
                  and not (coalesce((lpol.body->>'free_until_live')::bool, false) and not v_live)),
         -- the member and every member above it in any tree of its dimension on the effective date
         up as (select tm.*, tm.member_id anc from tm
                union
                select tm.*, cl.ancestor_id from tm cross join lateral (
                  select h.link_type_id from ul.link_type h where h.tenant_id = ul.t() and h.semantic = 'hierarchy' and h.from_dim_id = tm.dim_id) h
                cross join lateral ul.closure(h.link_type_id, c.effective) cl where cl.descendant_id = tm.member_id),
         held as (select l.from_member_id m, coalesce(l.props->>'access', 'write') acc, l.props->'capabilities' caps
                  from ul.links_at(c.effective) l join ul.link_type t on t.tenant_id = ul.t() and t.link_type_id = l.link_type_id
                  where t.semantic = 'responsibility' and l.to_principal_id = p_who)
    select tm.pol_code, tm.code, tm.body from tm
    where case
            when p_step = 'submit' and tm.body->>'request' like 'role:%' then
              not exists (select 1 from roles where roles.code = substr(tm.body->>'request', 6))
            when p_step = 'approve' and tm.body->>'approve' like 'role:%' then
              not exists (select 1 from roles where roles.code = substr(tm.body->>'approve', 6))
            when p_step = 'submit' and coalesce(tm.body->>'request', 'anyone') = 'request_structure' then
              not exists (select 1 from up join held h on h.m = up.anc where up.member_id = tm.member_id and up.pol_code = tm.pol_code
                            and jsonb_typeof(h.caps) = 'array' and h.caps ? 'request_structure')
            when p_step = 'approve' and coalesce(tm.body->>'approve', 'approver') = 'subtree_owner' then
              not exists (select 1 from up join held h on h.m = up.anc where up.member_id = tm.member_id and up.pol_code = tm.pol_code
                            and h.acc in ('write', 'read'))
            else false end
    limit 1
  loop
    if r.body->>(case p_step when 'submit' then 'request' else 'approve' end) like 'role:%' then
      raise exception 'policy %: change set % touches %, and the % must hold the role % on its date (decision 181)', r.pol_code, c.title, r.code,
        case p_step when 'submit' then 'author' else 'approver' end, substr(r.body->>(case p_step when 'submit' then 'request' else 'approve' end), 6)
        using errcode = 'UL403';
    elsif p_step = 'submit' then
      raise exception 'policy %: the author of change set % may not request a change to % (it takes the request_structure capability on it or above it, decision 181)',
        r.pol_code, c.title, r.code using errcode = 'UL403';
    else
      raise exception 'policy %: change set % touches %, which this approver does not own or sit above (the subtree''s owner approves, decision 181)',
        r.pol_code, c.title, r.code using errcode = 'UL403';
    end if;
  end loop;
end $function$;
