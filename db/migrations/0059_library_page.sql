-- Shared dimensions, the Library page (decision 237): ledger.library, the organisation's library as the signed-in person
-- reads it, for GET /v1/library.
set search_path = ul, public;
set check_function_bodies = off;

-- Decision 237 (shared dimensions, the Library page): the organisation's library as the signed-in person reads it.
-- Every dimension they are cleared for, whose it is (the library or one application), its member count and every
-- application that binds it with its claim slot; the organisation's applications, and the one they are signed in to.
create function ledger.library() returns jsonb
language plpgsql security definer set search_path = pg_catalog, ul, pg_temp as $$
declare b ul.login_binding := ul.bind_login();
begin
  return jsonb_build_object(
    'application', (select a.code from ul.application a where a.tenant_id = b.tenant_id and a.application_id = b.application_id),
    'applications', coalesce((select jsonb_agg(jsonb_build_object('code', a.code, 'name', a.name) order by a.code)
                              from ul.application a where a.tenant_id = b.tenant_id), '[]'),
    'dimensions', coalesce((select jsonb_agg(x order by x->>'code') from jsonb_array_elements(ul.library_dimensions()) x
                            join ul.dim_def d on d.tenant_id = b.tenant_id and d.code = x->>'code'
                            where ul.cleared(d.sensitivity)), '[]'));
end $$;

alter function ledger.library() owner to ledger_owner;
revoke all on function ledger.library() from public;
grant execute on function ledger.library() to ledger_login;
