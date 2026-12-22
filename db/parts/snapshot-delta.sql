-- Universal Ledger vNext: approval snapshot and point-in-time export. DRAFT delta against v2-draft.sql.
-- PostgreSQL 16. Status: design draft, 2026-12-18. Not adopted; v2-draft.sql is unchanged.
-- Read with docs/snapshot-design.md.
--
-- Decision this encodes (Pentatope, 2026-12-17): store at approval.
--   Working versions: every derived value (rules, translation, consolidation entries, every rollup)
--   is computed on read; calc_cache is never the record.
--   Approved or locked versions: frozen as a snapshot. The snapshot is the record of those numbers,
--   and it is also the point-in-time export.
--
-- What a snapshot stores (section 3 of the design):
--   base layer       every level-0 value the engine produced, at full grain, exact (claims, rule outputs,
--                    translated views, consolidation entries as rows with source and rule lineage)
--   statement layer  entity tree x account tree x period, custom dimensions at their tops
--   surface layer    the cells of report books and export definitions marked to materialise
--   closure layer    the hierarchy closures and member codes used, so a replay needs nothing live
-- Rows live in content-addressed Parquet chunks in write-once object storage; Postgres holds the
-- manifest, the chunk index and the Merkle roots. Adds 3 tables (45 -> 48).

set search_path = ul, public;

-- -------------------------------------------------------------------------------------------
-- 1. New commit and job kinds
-- -------------------------------------------------------------------------------------------
alter table commit_log drop constraint commit_log_kind_check;
alter table commit_log add constraint commit_log_kind_check
  check (kind in ('load','input','config','proposal','publication','promotion','export','system','snapshot'));

alter table job_run drop constraint job_run_kind_check;
alter table job_run add constraint job_run_kind_check
  check (kind in ('load','check','ai','cache_build','seal','verify_chain','notification','promotion_package',
                  'export_delivery','snapshot_build','snapshot_verify','snapshot_replay'));

-- -------------------------------------------------------------------------------------------
-- 2. snapshot_chunk: one immutable file of snapshot rows, addressed by the hash of its logical content
--    (canonical rows, not Parquet bytes), so the same rows in two snapshots are stored once.
-- -------------------------------------------------------------------------------------------
create table snapshot_chunk (
  tenant_id uuid not null references tenant,
  chunk_hash bytea not null check (length(chunk_hash) = 32),     -- sha256 of the canonical row encoding
  layer text not null check (layer in ('base','statement','surface','closure')),
  encoding_version smallint not null,
  row_count bigint not null check (row_count >= 0),
  byte_size bigint not null check (byte_size >= 0),
  file_sha256 bytea not null check (length(file_sha256) = 32),   -- the stored bytes (object integrity)
  uri text not null,                                             -- key in the write-once bucket
  retain_until date not null,                                    -- may only move later
  created_tx bigint not null,
  primary key (tenant_id, chunk_hash),
  unique (tenant_id, uri),
  foreign key (tenant_id, created_tx) references commit_log);

create function ul.snapshot_chunk_guard() returns trigger language plpgsql as $$
begin
  if tg_op = 'DELETE' then raise exception 'snapshot chunks are deleted only by the retention job, outside the app role'; end if;
  if (to_jsonb(new) - 'retain_until') <> (to_jsonb(old) - 'retain_until') then
    raise exception 'a snapshot chunk never changes, except to keep it longer'; end if;
  if new.retain_until < old.retain_until then raise exception 'retain_until can only move later'; end if;
  return new;
end $$;
create trigger snapshot_chunk_guard before update or delete on snapshot_chunk
  for each row execute function ul.snapshot_chunk_guard();

-- -------------------------------------------------------------------------------------------
-- 3. snapshot: what was frozen, from what, and the proof.
--    Every structural table in v2 is bitemporal on tx, so as_of_tx alone pins hierarchies, edges,
--    member attributes, account classes, aggregation overrides, rates, ownership, unit conversions
--    and scenario settings. Only the rule set and the engine need their own pins.
-- -------------------------------------------------------------------------------------------
create table snapshot (
  tenant_id uuid not null, snapshot_id uuid not null,
  application_id int not null, model_id int not null, scenario_id int not null,
  purpose text not null check (purpose in ('plan_version','close_pack','audit_freeze')),
  period_from_id int not null, period_to_id int not null,
  scope jsonb not null,                                   -- entities, member sets, workspace (never for approval)
  scope_hash bytea generated always as (sha256(jsonb_send(scope))) stored,
  as_of_tx bigint not null,
  rule_set_id uuid not null, rule_set_hash bytea not null,
  engine_version text not null, engine_hash bytea not null,
  kernel_version text not null,                           -- the aggregation kernel a replay of the upper levels uses
  encoding_version smallint not null,                     -- the canonical row encoding the hashes are over
  structure_basis text not null check (structure_basis in ('as_was','as_is')),
  structure_date date,                                    -- as_is: the one date whose hierarchies apply to every period
  inputs_root bytea,                                      -- hash of (claim_id, tx) for every claim the engine read
  base_root bytea, statement_root bytea, surface_root bytea, closure_root bytea,
  aggregate_digest bytea,                                 -- hash of every aggregate cell, which are not stored
  row_count bigint, byte_size bigint, control_totals jsonb,
  manifest_uri text, manifest_hash bytea,
  determinism text not null default 'pending' check (determinism in ('pending','passed','failed')),
  status text not null default 'building'
    check (status in ('building','built','failed','approved','rejected','discarded')),
  job_run_id uuid, requested_by uuid not null, created_tx bigint not null,
  primary key (tenant_id, snapshot_id),
  foreign key (tenant_id, application_id, model_id) references model (tenant_id, application_id, model_id),
  foreign key (tenant_id, scenario_id) references scenario,
  foreign key (tenant_id, period_from_id) references period, foreign key (tenant_id, period_to_id) references period,
  foreign key (tenant_id, rule_set_id) references definition,
  foreign key (tenant_id, job_run_id) references job_run,
  foreign key (tenant_id, requested_by) references principal,
  foreign key (tenant_id, as_of_tx) references commit_log, foreign key (tenant_id, created_tx) references commit_log,
  check (as_of_tx <= created_tx),
  check ((structure_basis = 'as_is') = (structure_date is not null)),
  check (status not in ('built','approved') or (determinism = 'passed' and base_root is not null
         and statement_root is not null and closure_root is not null and aggregate_digest is not null
         and manifest_hash is not null and row_count is not null)));
create index snapshot_by_scenario on snapshot (tenant_id, scenario_id, as_of_tx);

create trigger snapshot_columns before update or delete on snapshot
  for each row execute function ul.only_columns('status', 'determinism', '!inputs_root', '!base_root',
    '!statement_root', '!surface_root', '!closure_root', '!aggregate_digest', '!row_count', '!byte_size',
    '!control_totals', '!manifest_uri', '!manifest_hash');

create function ul.snapshot_check() returns trigger language plpgsql as $$
declare d ul.definition; sealed bigint;
begin
  if tg_op = 'INSERT' then
    if new.status <> 'building' then raise exception 'a snapshot starts as building'; end if;
    select * into d from ul.definition where tenant_id = new.tenant_id and definition_id = new.rule_set_id;
    if d.kind <> 'rule_set' or d.status <> 'active' then raise exception 'a snapshot pins an active rule set'; end if;
    if new.rule_set_hash <> ul.rule_set_hash(new.rule_set_id) then raise exception 'rule_set_hash does not match the rule set'; end if;
    select sealed_tx into sealed from ul.tenant where tenant_id = new.tenant_id;
    if new.as_of_tx > sealed then raise exception 'snapshot only sealed history (as_of_tx % > sealed_tx %)', new.as_of_tx, sealed; end if;
    if new.scope ? 'workspace_id' and new.purpose <> 'audit_freeze' then
      raise exception 'an approval snapshot reads the main line, never a workspace'; end if;
    return new;
  end if;
  -- one-way status and determinism transitions
  if new.status <> old.status and not (
       (old.status = 'building' and new.status in ('built','failed'))
    or (old.status = 'built'    and new.status in ('approved','rejected','discarded'))) then
    raise exception 'snapshot status cannot go from % to %', old.status, new.status; end if;
  if new.determinism <> old.determinism and old.determinism <> 'pending' then
    raise exception 'the determinism check is recorded once'; end if;
  if new.status = 'approved' and current_setting('ul.publishing', true) is distinct from new.snapshot_id::text then
    raise exception 'a snapshot is approved only by inserting its publication'; end if;
  return new;
end $$;
create trigger snapshot_check before insert or update on snapshot for each row execute function ul.snapshot_check();

-- -------------------------------------------------------------------------------------------
-- 4. snapshot_part: which chunk holds which slice. part_no is the Merkle leaf order.
--    Base parts are one per (entity, period), so actual months in a forecast snapshot are the same
--    chunks as in the close pack, and entity security prunes whole files.
-- -------------------------------------------------------------------------------------------
create table snapshot_part (
  tenant_id uuid not null, snapshot_id uuid not null,
  layer text not null check (layer in ('base','statement','surface','closure')),
  part_no int not null check (part_no >= 0),
  entity_id int, period_id int,
  surface_definition_id uuid,                              -- the report, book or export definition version
  chunk_hash bytea not null,
  primary key (tenant_id, snapshot_id, layer, part_no),
  foreign key (tenant_id, snapshot_id) references snapshot,
  foreign key (tenant_id, chunk_hash) references snapshot_chunk,
  foreign key (tenant_id, entity_id) references member, foreign key (tenant_id, period_id) references period,
  foreign key (tenant_id, surface_definition_id) references definition,
  check ((layer = 'base') = (entity_id is not null and period_id is not null)),
  check ((layer = 'surface') = (surface_definition_id is not null)));
create unique index snapshot_part_slice on snapshot_part
  (tenant_id, snapshot_id, layer, coalesce(entity_id, 0), coalesce(period_id, 0),
   coalesce(surface_definition_id, '00000000-0000-0000-0000-000000000000'::uuid));
create index snapshot_part_chunk on snapshot_part (tenant_id, chunk_hash);   -- reference count for retention

create function ul.snapshot_part_guard() returns trigger language plpgsql as $$
declare s text; l text;
begin
  if tg_op <> 'INSERT' then raise exception 'snapshot_part is append-only'; end if;
  select status into s from ul.snapshot where tenant_id = new.tenant_id and snapshot_id = new.snapshot_id;
  if s <> 'building' then raise exception 'parts are added only while the snapshot is building'; end if;
  select layer into l from ul.snapshot_chunk where tenant_id = new.tenant_id and chunk_hash = new.chunk_hash;
  if l <> new.layer then raise exception 'chunk layer % does not match part layer %', l, new.layer; end if;
  return new;
end $$;
create trigger snapshot_part_guard before insert or update or delete on snapshot_part
  for each row execute function ul.snapshot_part_guard();

-- -------------------------------------------------------------------------------------------
-- 5. publication: the approval record now points at the stored snapshot, and versions chain.
-- -------------------------------------------------------------------------------------------
alter table publication
  add column snapshot_id uuid,
  add column version_no int,
  add column supersedes_publication_id uuid,
  add column restates_publication_id uuid,
  add column restatement_reason text;
alter table publication alter column snapshot_id set not null, alter column version_no set not null;
alter table publication
  add constraint publication_snapshot_once unique (tenant_id, snapshot_id),
  add constraint publication_snapshot_fk foreign key (tenant_id, snapshot_id) references snapshot,
  add constraint publication_supersedes_fk foreign key (tenant_id, supersedes_publication_id) references publication,
  add constraint publication_restates_fk foreign key (tenant_id, restates_publication_id) references publication,
  add constraint publication_restatement_check check (
    (restates_publication_id is null) = (restatement_reason is null)
    and (restates_publication_id is null or (kind = 'close_pack' and restates_publication_id = supersedes_publication_id)));
create unique index publication_version_no on publication (tenant_id, kind, scenario_id, coalesce(period_id, 0), version_no);
create unique index publication_superseded_once on publication (tenant_id, supersedes_publication_id)
  where supersedes_publication_id is not null;

create or replace function ul.publication_check() returns trigger language plpgsql as $$
declare s ul.snapshot; prev ul.publication; sealed bigint;
begin
  select * into s from ul.snapshot where tenant_id = new.tenant_id and snapshot_id = new.snapshot_id;
  if s.status <> 'built' then raise exception 'publish a built snapshot (snapshot % is %)', s.snapshot_id, s.status; end if;
  if (s.model_id, s.scenario_id, s.as_of_tx, s.rule_set_id, s.rule_set_hash, s.engine_hash)
     is distinct from (new.model_id, new.scenario_id, new.as_of_tx, new.rule_set_id, new.rule_set_hash, new.engine_hash) then
    raise exception 'the publication must carry the snapshot''s own pins'; end if;
  if (new.kind = 'close_pack') <> (s.purpose = 'close_pack') then raise exception 'publication kind and snapshot purpose differ'; end if;
  select sealed_tx into sealed from ul.tenant where tenant_id = new.tenant_id;
  if new.as_of_tx > sealed then raise exception 'publish only sealed history'; end if;
  if new.supersedes_publication_id is not null then
    select * into prev from ul.publication where tenant_id = new.tenant_id and publication_id = new.supersedes_publication_id;
    if (prev.kind, prev.model_id, prev.scenario_id, coalesce(prev.period_id, 0))
       is distinct from (new.kind, new.model_id, new.scenario_id, coalesce(new.period_id, 0)) then
      raise exception 'a new version supersedes a version of the same thing'; end if;
    if new.version_no <> prev.version_no + 1 then raise exception 'version_no must be %', prev.version_no + 1; end if;
  elsif exists (select 1 from ul.publication p where p.tenant_id = new.tenant_id and p.kind = new.kind
                 and p.scenario_id = new.scenario_id and coalesce(p.period_id, 0) = coalesce(new.period_id, 0)) then
    raise exception 'an earlier version exists; name the version this one supersedes';
  elsif new.version_no <> 1 then raise exception 'the first version is version 1';
  end if;
  return new;
end $$;

create function ul.publication_approve_snapshot() returns trigger language plpgsql as $$
begin
  perform set_config('ul.publishing', new.snapshot_id::text, true);
  update ul.snapshot set status = 'approved' where tenant_id = new.tenant_id and snapshot_id = new.snapshot_id;
  perform set_config('ul.publishing', '', true);
  return null;
end $$;
create trigger publication_approve_snapshot after insert on publication
  for each row execute function ul.publication_approve_snapshot();

-- When each version was the version of record, on the tx clock.
create view v_publication_effective with (security_invoker = true) as
select p.*, int8range(p.tx, n.tx) as effective_tx, n.publication_id as superseded_by
from publication p
left join publication n on n.tenant_id = p.tenant_id and n.supersedes_publication_id = p.publication_id;

-- "Which approved version was the one of record at tx T?" (as_approved_at reads)
create function ul.publication_at(p_kind text, p_scenario int, p_period int, p_tx bigint) returns uuid
language sql stable as $$
  select publication_id from ul.v_publication_effective
  where tenant_id = current_setting('ul.tenant')::uuid and kind = p_kind and scenario_id = p_scenario
    and coalesce(period_id, 0) = coalesce(p_period, 0) and effective_tx @> p_tx $$;

-- -------------------------------------------------------------------------------------------
-- 6. export_run: an export is a projection of a snapshot (or, flagged, a reconstruction of the live line).
--    content_hash is over the logical rows and decides reproducibility; file_hash is the bytes and must
--    match only when the same writer (format library and settings) produced them.
-- -------------------------------------------------------------------------------------------
alter table export_run
  add column snapshot_id uuid,
  add column basis text not null default 'snapshot' check (basis in ('snapshot','reconstructed')),
  add column content_hash bytea,
  add column writer text;
alter table export_run
  add constraint export_run_snapshot_fk foreign key (tenant_id, snapshot_id) references snapshot,
  add constraint export_run_snapshot_basis check ((basis = 'snapshot') = (snapshot_id is not null)),
  add constraint export_run_built_content check (status not in ('built','delivered','acknowledged') or content_hash is not null);
drop index export_run_once;
create unique index export_run_once on export_run (tenant_id, export_definition_id,
  coalesce(snapshot_id, '00000000-0000-0000-0000-000000000000'::uuid), as_of_tx, mode,
  coalesce(delta_base_run_id, '00000000-0000-0000-0000-000000000000'::uuid)) where reproduces_run_id is null;
drop trigger export_run_columns on export_run;
create trigger export_run_columns before update or delete on export_run
  for each row execute function ul.only_columns('status', '!row_count', '!control_totals', '!file_hash', '!manifest',
    '!manifest_hash', '!content_hash', '!writer', '!delivered_at', '!ack_ref', '!ack_at', 'error');

create or replace function ul.export_run_check() returns trigger language plpgsql as $$
declare k text; o ul.export_run; s ul.snapshot;
begin
  select kind into k from ul.definition where tenant_id = new.tenant_id and definition_id = new.export_definition_id;
  if k is distinct from 'export' then raise exception 'export_run needs an export definition'; end if;
  if new.snapshot_id is not null then
    select * into s from ul.snapshot where tenant_id = new.tenant_id and snapshot_id = new.snapshot_id;
    if s.status not in ('built','approved') then raise exception 'export from a built or approved snapshot'; end if;
    if (s.as_of_tx, s.rule_set_hash, s.engine_hash) is distinct from (new.as_of_tx, new.rule_set_hash, new.engine_hash) then
      raise exception 'an export carries its snapshot''s pins'; end if;
  end if;
  if new.reproduces_run_id is not null then
    select * into o from ul.export_run where tenant_id = new.tenant_id and export_run_id = new.reproduces_run_id;
    if (o.export_definition_id, o.snapshot_id, o.as_of_tx, o.rule_set_hash, o.engine_hash, o.mode)
       is distinct from (new.export_definition_id, new.snapshot_id, new.as_of_tx, new.rule_set_hash, new.engine_hash, new.mode) then
      raise exception 'a rebuild must use the same definition, snapshot, as-of tx, rule set, engine and mode as run %', o.export_run_id; end if;
    if new.status = 'built' and o.content_hash is distinct from new.content_hash then
      raise exception 'rebuild content differs from run %', o.export_run_id; end if;
    if new.status = 'built' and o.writer = new.writer and o.file_hash is distinct from new.file_hash then
      raise exception 'same writer, different bytes than run %', o.export_run_id; end if;
  end if;
  return new;
end $$;

-- -------------------------------------------------------------------------------------------
-- 7. Smaller changes
-- -------------------------------------------------------------------------------------------
-- The input lock a submission places, so the numbers under review cannot drift.
alter table data_lock add column held_for_snapshot_id uuid,
  add constraint data_lock_snapshot_fk foreign key (tenant_id, held_for_snapshot_id) references snapshot;

-- A working forecast reads closed months from the close pack of record (default), or from the live line.
alter table scenario_setting add column inherit_basis text not null default 'snapshot'
  check (inherit_basis in ('snapshot','live'));

-- Comments and variance explanations anchored to an approved number never go stale.
alter table work_item add column anchor_snapshot_id uuid,
  add constraint work_item_anchor_snapshot_fk foreign key (tenant_id, anchor_snapshot_id) references snapshot;

-- RLS for the new tables (the event trigger covers tables created later; these are created now).
do $$ declare t text; begin
  foreach t in array array['snapshot','snapshot_chunk','snapshot_part'] loop
    if not exists (select 1 from pg_policy where polrelid = ('ul.' || t)::regclass and polname = 'tenant_isolation') then
      execute format('alter table ul.%I enable row level security', t);
      execute format('alter table ul.%I force row level security', t);
      execute format('create policy tenant_isolation on ul.%I using (tenant_id = current_setting(''ul.tenant'')::uuid) with check (tenant_id = current_setting(''ul.tenant'')::uuid)', t);
    end if;
  end loop; end $$;
