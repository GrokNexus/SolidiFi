-- Decision 106: row security on every tenant table, applied here at the end of the build whatever made the table, so
-- isolation never depends on the event trigger (which a non-superuser owner cannot create). Same policy as v2-draft O.
do $$ declare t record; begin
  for t in select n.nspname, c.relname, c.relrowsecurity rls, c.relforcerowsecurity frc,
                  exists (select 1 from pg_policy p where p.polrelid = c.oid and p.polpermissive) pol   -- its own policy (login_binding) counts
           from pg_class c join pg_namespace n on n.oid = c.relnamespace
           where n.nspname in ('ul','ul_cache') and c.relkind in ('r','p')
             and exists (select 1 from pg_attribute a where a.attrelid = c.oid and a.attname = 'tenant_id' and not a.attisdropped)
  loop
    if not t.rls then execute format('alter table %I.%I enable row level security', t.nspname, t.relname); end if;
    if not t.frc and t.relname <> 'tenant' then execute format('alter table %I.%I force row level security', t.nspname, t.relname); end if;
    if not t.pol then
      execute format('create policy tenant_isolation on %I.%I using (tenant_id = current_setting(''ul.tenant'')::uuid) with check (tenant_id = current_setting(''ul.tenant'')::uuid)', t.nspname, t.relname);
    end if;
  end loop; end $$;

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
revoke insert, update, delete, truncate on ul.object_kind from app;          -- decision 197: the kind registry is platform data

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
  -- decision 106: an owner that is not a superuser may hand a function to ledger_owner only as a member of it
  if not (select rolsuper from pg_roles where rolname = current_user) then
    execute format('grant ledger_owner to %I', current_user); end if;
  grant create on schema ledger to ledger_owner;           -- a new owner needs CREATE on the schema; only while handing over
  for f in select p.oid::regprocedure sig from pg_proc p join pg_namespace n on n.oid = p.pronamespace where n.nspname = 'ledger' loop
    execute format('alter function %s owner to ledger_owner', f.sig);
    execute format('grant execute on function %s to ledger_login', f.sig);
  end loop;
  revoke create on schema ledger from ledger_owner;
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
-- Decisions 201 and 203 (catalogue step C4): the change set routes write the catalogue through ul.cs_* and ul.ci_*,
-- which keep every guard (staging only in a draft, the write guard once live, four eyes, the access check). The
-- catalogue tables themselves stay closed to every other path: the guard refuses a direct write once live.
grant insert, update on ul.change_set, ul.change_item, ul.link, ul.member, ul.member_attr, ul.member_state,
  ul.attr_definition, ul.definition, ul.meaning, ul.application, ul.model, ul.model_dimension, ul.model_account, ul.account_class to ledger_owner;
grant delete on ul.change_item to ledger_owner;
grant insert on ul.catalogue_version, ul.catalogue_image to ledger_owner;
grant insert on ul.app_dimension, ul.dim_def to ledger_owner;   -- decisions 237, 238: an administrator adds library dimensions and creates applications with theirs
grant update (application_id) on ul.login_binding to ledger_owner;   -- decision 238: a switch between applications moves the caller's own binding
grant update (primary_link_type_id) on ul.app_dimension to ledger_owner;   -- decision 238: a dimension linked to an application takes its library tree
grant insert on ul.staging_batch, ul.staging_row, ul.staging_line, ul.staging_posting, ul.load_batch to ledger_owner;   -- decision 79: a person loads a plan file (ledger.load_file)
grant insert, update (tx_to) on ul.mapping to ledger_owner;   -- decision 79: an administrator maps a file's codes (ledger.save_file_mappings)
grant insert on ul.scenario to ledger_owner;   -- decision 238: a new application's first scenario
grant insert on ul.change_op to ledger_owner;   -- decision 215: an operation staged through the gateway
grant update (label_set) on ul.principal to ledger_owner;   -- decision 184: the reader sets their own label set
grant insert on ul.cs_ack to ledger_owner;
grant insert on ul.owner_certification to ledger_owner;   -- decision 227: an owner certifies through the gateway
grant insert on ul.consumer_run to ledger_owner;   -- decision 228: a consumer's run through the gateway      -- decision 226: a warning acknowledged through the gateway
-- Decision 176: reads through the ledger API build the closure cache, and link commits close its epochs
grant insert on ul_cache.hierarchy_closure to ledger_owner;
grant insert, update on ul_cache.structure_epoch to ledger_owner;

-- Decision 102: timeouts, so one stuck session cannot hold back the sealer (approvals and certification wait for
-- every older transaction to end) or a lock forever. Per database, so other databases on the cluster are untouched.
-- The platform service runs loads and consolidations, so its statement limit is long; the gateway's is short. A
-- gateway login (a member of ledger_gateway) must carry the gateway's settings itself: role settings do not inherit.
do $$ begin
  execute format('alter role app in database %I set idle_in_transaction_session_timeout = %L', current_database(), '15min');
  execute format('alter role app in database %I set lock_timeout = %L', current_database(), '60s');
  execute format('alter role app in database %I set statement_timeout = %L', current_database(), '30min');
  execute format('alter role ledger_gateway in database %I set idle_in_transaction_session_timeout = %L', current_database(), '60s');
  execute format('alter role ledger_gateway in database %I set lock_timeout = %L', current_database(), '5s');
  execute format('alter role ledger_gateway in database %I set statement_timeout = %L', current_database(), '30s');
end $$;

reset ul.tenant;
