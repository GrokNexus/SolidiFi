-- Decision 205: catalogue step C5's first part, the Build workspace. ledger.cs_list for its change tray. From a fresh
-- build's definitions (db/tools/migration_draft.py), checked by scripts/check_migrations.sh.
-- Draft written by db/tools/migration_draft.py. Read it before committing it.
set search_path = ul, public;
set check_function_bodies = off;   -- functions refer to each other; pg_dump loads them the same way
CREATE OR REPLACE FUNCTION ledger.cs_list()
 RETURNS SETOF jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'ul', 'pg_temp'
AS $function$
declare b ul.login_binding := ul.bind_login();
begin
  return query select jsonb_build_object('change_set', c.change_set_id, 'kind', c.kind, 'title', c.title, 'status', c.status,
      'author', (select p.display_name from ul.principal p where p.tenant_id = c.tenant_id and p.principal_id = c.created_by),
      'mine', c.created_by = b.principal_id,
      'items', (select count(*) from ul.change_item i where i.tenant_id = c.tenant_id and i.change_set_id = c.change_set_id))
    from ul.change_set c where c.tenant_id = b.tenant_id and c.application_id = b.application_id
      and c.status in ('draft', 'submitted', 'approved')
    order by c.created_tx desc limit 50;
end $function$;

alter function ledger.cs_list() owner to ledger_owner;

revoke all on function ledger.cs_list() from public;

grant execute on function ledger.cs_list() to ledger_login;
