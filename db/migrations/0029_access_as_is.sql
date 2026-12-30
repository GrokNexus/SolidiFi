-- Decision 186, its access part (dimensions step DH1): ul.derive_security reads the structure as it is when given no
-- date, so whoever owns a member now reads its whole history. Planning units fixed when a cycle opens wait on
-- decision 166. Functions from a fresh build's definitions (db/tools/migration_draft.py), checked by
-- scripts/check_migrations.sh.
set search_path = ul, public;
set check_function_bodies = off;   -- functions refer to each other; pg_dump loads them the same way
CREATE OR REPLACE FUNCTION ul.derive_security(p_app integer, p_date date DEFAULT NULL::date)
 RETURNS integer
 LANGUAGE plpgsql
AS $function$
declare n int; tx bigint := (select max(tx) from ul.commit_log where tenant_id = ul.t());
begin
  p_date := coalesce(p_date, current_date);
  delete from ul_cache.security_allow where tenant_id = ul.t()
    and model_id in (select model_id from ul.model where tenant_id = ul.t() and application_id = p_app);
  insert into ul_cache.security_allow (tenant_id, principal_id, model_id, dim_id, member_id, access, built_tx)
  select distinct ul.t(), l.to_principal_id, mo.model_id, m.dim_id, x.member_id, coalesce(l.props->>'access', 'write'), tx
  from ul.links_at(p_date) l
  join ul.link_type t on t.tenant_id = ul.t() and t.link_type_id = l.link_type_id and t.semantic = 'responsibility' and t.application_id = p_app
  join ul.member m on m.tenant_id = ul.t() and m.member_id = l.from_member_id
  join ul.model mo on mo.tenant_id = ul.t() and mo.application_id = p_app
  cross join lateral (
    select l.from_member_id as member_id
    union
    select c.descendant_id from ul.link_type h cross join lateral ul.closure(h.link_type_id, p_date) c
    where h.tenant_id = ul.t() and h.semantic = 'hierarchy' and h.from_dim_id = m.dim_id and c.ancestor_id = l.from_member_id) x
  where l.to_principal_id is not null and coalesce(l.props->>'access', 'write') <> 'none';
  get diagnostics n = row_count;
  if exists (select 1 from ul_cache.security_allow where tenant_id = ul.t() and access not in ('write', 'read', 'deny_write', 'deny')) then
    raise exception 'a responsibility link''s access is write, read, deny_write, deny or none'; end if;
  delete from ul_cache.agent_capability where tenant_id = ul.t() and application_id = p_app;
  insert into ul_cache.agent_capability (tenant_id, application_id, principal_id, member_id, capability, built_tx)
  select distinct ul.t(), p_app, l.to_principal_id, x.member_id, cap.c, tx
  from ul.links_at(p_date) l
  join ul.link_type t on t.tenant_id = ul.t() and t.link_type_id = l.link_type_id and t.semantic = 'responsibility' and t.application_id = p_app
  join ul.member m on m.tenant_id = ul.t() and m.member_id = l.from_member_id
  join ul.principal pr on pr.tenant_id = ul.t() and pr.principal_id = l.to_principal_id and pr.kind = 'agent'
  cross join lateral jsonb_array_elements_text(case when jsonb_typeof(l.props->'capabilities') = 'array' then l.props->'capabilities' else '[]' end) cap(c)
  cross join lateral (
    select l.from_member_id as member_id
    union
    select c.descendant_id from ul.link_type h cross join lateral ul.closure(h.link_type_id, p_date) c
    where h.tenant_id = ul.t() and h.semantic = 'hierarchy' and h.from_dim_id = m.dim_id and c.ancestor_id = l.from_member_id) x
  where coalesce(l.props->>'access', 'write') not in ('none', 'deny');
  return n;
end $function$;
