-- Roles for the extension-only test. "app" can read and write rows but cannot create, alter or drop
-- anything: every company is built through it, so any need for a core change fails loudly.
do $$ begin
  if not exists (select 1 from pg_roles where rolname = 'app') then create role app login; end if;
end $$;
revoke create on schema ul, ul_cache, public from app;
grant usage on schema ul, ul_cache to app;
grant select, insert, update, delete on all tables in schema ul, ul_cache to app;
grant usage, select on all sequences in schema ul to app;
grant execute on all functions in schema ul to app;
-- partitions created later by add_claim_year (run by the owner) inherit through the parent
-- the vendor publishes pack releases; a tenant's app role reads them, never writes them (decision 51)
revoke insert, update, delete, truncate on ul.vendor_pack_release from app;

-- Decision 53 (from the schema v6 review). "app" above is the platform service's login: the engine, the loader and
-- the builders. It sets the tenant, clearance and entity scope itself, so it is never given to a person, a BI tool or
-- an integration. Everyone else gets a login of their own, bound to a principal (ul.login_binding), in ledger_login:
-- no rights on ul or ul_cache, only the functions of schema ledger, which resolve the caller from the login.
do $$ begin
  if not exists (select 1 from pg_roles where rolname = 'ledger_owner') then create role ledger_owner nologin; end if;
  if not exists (select 1 from pg_roles where rolname = 'ledger_login') then create role ledger_login nologin; end if;
  -- decision 86: the front end's shared login; bound to no one, it acts only for a verified identity (ledger.assume)
  if not exists (select 1 from pg_roles where rolname = 'ledger_gateway') then create role ledger_gateway nologin in role ledger_login; end if;
end $$;
revoke all on schema ul, ul_cache, ledger from public;
revoke all on all functions in schema ledger from public;
revoke insert, update, delete, truncate on ul.login_binding, ul.receipt, ul.proposal_decision, ul.proposal_evidence from app;
-- Decision 63 (from the schema v7 review): least privilege. ledger_owner reads (under the same row security as
-- everyone: tenant, entity scope, sensitivity) and appends only to the tables a submission writes; it updates and
-- deletes nothing. No ul function is security definer any more, so executing them gives no one more rights.
grant usage on schema ul, ul_cache to ledger_owner;
grant select on all tables in schema ul, ul_cache to ledger_owner;
grant insert on ul.commit_log, ul.receipt, ul.proposal_decision, ul.proposal_evidence, ul.journal, ul.claim, ul.claim_retraction, ul.tb_write_log to ledger_owner;
grant usage, select on all sequences in schema ul to ledger_owner;
grant execute on all functions in schema ul to ledger_owner;
grant usage on schema ledger to ledger_owner, ledger_login;
do $$ declare f record; begin
  for f in select p.oid::regprocedure sig from pg_proc p join pg_namespace n on n.oid = p.pronamespace where n.nspname = 'ledger' loop
    execute format('alter function %s owner to ledger_owner', f.sig);
    execute format('grant execute on function %s to ledger_login', f.sig);
  end loop;
end $$;
-- Decision 86: the gateway keys are read by ledger_owner alone (inside ledger.assume); the platform service neither
-- reads nor writes them, and assertions are appended only by ledger.assume. Only gateways may call it.
revoke all on ul.gateway_key, ul.gateway_assertion from app;
grant insert on ul.gateway_assertion to ledger_owner;
revoke execute on function ledger.assume(text) from ledger_login;
grant execute on function ledger.assume(text) to ledger_gateway;
-- Decision 91: the ledger API closes a cell value when a new one replaces it (tx_to only; the close_only trigger refuses
-- any other change) and appends the new one.
grant insert, update (tx_to) on ul.cell_value to ledger_owner;
