-- Decision 181, its policy (dimensions step DH2): an approval_policy definition per dimension says who may request a
-- structure change (anyone, or the request_structure capability on the member or above it) and who approves it (any
-- approver, or the owner of the touched subtree), optionally free until the tenant goes live; ul.cs_submit and
-- ul.cs_approve check it through ul.cs_policy_check. Functions from a fresh build's definitions
-- (db/tools/migration_draft.py), checked by scripts/check_migrations.sh. No table changes.
set search_path = ul, public;
set check_function_bodies = off;   -- functions refer to each other; pg_dump loads them the same way
CREATE OR REPLACE FUNCTION ul.cs_approve(p_cs uuid, p_approver uuid, p_preview_hash bytea)
 RETURNS void
 LANGUAGE plpgsql
AS $function$
declare c ul.change_set; t bigint; v_who text; v_n int;
begin
  select * into c from ul.change_set where tenant_id = ul.t() and change_set_id = p_cs;
  if c.status <> 'submitted' then raise exception 'change set % is %, not submitted', c.title, c.status; end if;
  if p_preview_hash is distinct from ul.cs_fingerprint(p_cs) then
    raise exception 'the preview you approved is out of date; preview again'; end if;
  -- decision 118: a structure change is an access change. Nobody approves one that would let its own requester, or the
  -- approver, read members they cannot read today (moving a hidden entity under a node they are responsible for)
  select string_agg(distinct coalesce(p.display_name, g.principal_id::text), ', '), count(distinct (g.principal_id, g.member_id)) into v_who, v_n
  from ul.cs_access_gain(p_cs) g left join ul.principal p on p.tenant_id = ul.t() and p.principal_id = g.principal_id
  where g.principal_id in (c.created_by, p_approver);
  if v_n > 0 then
    raise exception using errcode = 'UL403', message = format('change set %s would give %s access to %s more member(s); someone whose access it does not change must approve it, or it changes',
      c.title, v_who, v_n), detail = jsonb_build_object('change_set', p_cs, 'gains', v_n)::text; end if;
  -- decision 181: the dimension's policy says who approves
  perform ul.cs_policy_check(p_cs, 'approve', p_approver);
  t := ul.begin_commit(p_approver, 'config', p_preview_hash);
  update ul.change_set set status = 'approved', approved_by = p_approver, approved_tx = t, preview_hash = p_preview_hash
  where tenant_id = ul.t() and change_set_id = p_cs;
end $function$;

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
         touched as (select t.member_id from ul.cs_touched(p_cs) t
                     union
                     select m.member_id from ul.change_item i join ul.dim dd on dd.tenant_id = i.tenant_id and dd.application_id = c.application_id
                       and dd.code = i.object_key->>'dim'
                     join ul.member m on m.tenant_id = i.tenant_id and m.dim_id = dd.dim_id and m.code = i.object_key->>'code'
                     where i.tenant_id = ul.t() and i.change_set_id = p_cs),
         tm as (select pol.*, m.member_id, m.code from touched x join ul.member m on m.tenant_id = ul.t() and m.member_id = x.member_id
                join pol on pol.dim_id = m.dim_id
                where not (coalesce((pol.body->>'free_until_live')::bool, false) and not v_live)),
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
            when p_step = 'submit' and coalesce(tm.body->>'request', 'anyone') = 'request_structure' then
              not exists (select 1 from up join held h on h.m = up.anc where up.member_id = tm.member_id and up.pol_code = tm.pol_code
                            and jsonb_typeof(h.caps) = 'array' and h.caps ? 'request_structure')
            when p_step = 'approve' and coalesce(tm.body->>'approve', 'approver') = 'subtree_owner' then
              not exists (select 1 from up join held h on h.m = up.anc where up.member_id = tm.member_id and up.pol_code = tm.pol_code
                            and h.acc in ('write', 'read'))
            else false end
    limit 1
  loop
    if p_step = 'submit' then
      raise exception 'policy %: the author of change set % may not request a change to % (it takes the request_structure capability on it or above it, decision 181)',
        r.pol_code, c.title, r.code using errcode = 'UL403';
    else
      raise exception 'policy %: change set % touches %, which this approver does not own or sit above (the subtree''s owner approves, decision 181)',
        r.pol_code, c.title, r.code using errcode = 'UL403';
    end if;
  end loop;
end $function$;

revoke all on function ul.cs_policy_check(p_cs uuid, p_step text, p_who uuid) from public;

grant execute on function ul.cs_policy_check(p_cs uuid, p_step text, p_who uuid) to public;

grant execute on function ul.cs_policy_check(p_cs uuid, p_step text, p_who uuid) to app;

grant execute on function ul.cs_policy_check(p_cs uuid, p_step text, p_who uuid) to ledger_owner;

CREATE OR REPLACE FUNCTION ul.cs_submit(p_cs uuid)
 RETURNS void
 LANGUAGE plpgsql
AS $function$
begin
  perform ul.cs_draft(p_cs);
  -- decision 181: the dimension's policy says who may request
  perform ul.cs_policy_check(p_cs, 'submit', (select created_by from ul.change_set where tenant_id = ul.t() and change_set_id = p_cs));
  update ul.change_set set status = 'submitted' where tenant_id = ul.t() and change_set_id = p_cs;
end $function$;
