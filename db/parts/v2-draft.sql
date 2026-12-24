-- Universal Ledger vNext: schema v2 DRAFT, PostgreSQL 16
-- Status: draft for review, 2026-12-17. Not adopted. v1.sql stays the reference until this is agreed.
-- Read with v2-draft-notes.md (table list by domain, what changed from v1 and why, open questions).
--
-- 45 tables in schema ul (the record) and 4 rebuildable tables in schema ul_cache (never the record).
--
-- Decisions this file encodes
--  D1  Calculated values are computed on read and never stored. Claims hold only what a source, a person
--      or a journal said: facts, inputs, drivers, overrides, topsides. (User decision 2026-12-17.)
--  D2  Approved plan versions and close packs are publications that pin an as-of tx and a rule set
--      (exact definition versions). Same tx + same rule set + same engine = same numbers.
--  D3  tx comes from a sequence. Commits land concurrently. A sealer builds the hash chain behind them
--      and advances tenant.sealed_tx. (Fixes v1's one-writer-per-tenant lock.)
--  D4  period_id is a surrogate key on a real calendar: fiscal_year, grain, fiscal_period, dates.
--      (Fixes v1's yyyymm ids: 4-4-5, 13-period, July fiscal years, adjustment periods all fit.)
--  D5  Custom dimensions sit in fixed claim columns d1..d6; dim.slot says which. (Fixes v1's local_dims[].)
--  D6  Everything people author is a row in definition (versioned, immutable once active); every
--      reference it makes is a row in definition_ref with a real foreign key.
--  D7  Everything with a status and an owner is a work_item; every change to one is an event.
--  D8  An AI agent can write only into workspaces and work items. Approval is a commit by a person.
--  D9  Money, volumes, prices and percents are all claims: unit_id + amount scaled at unit.scale.

create extension if not exists btree_gist;
create schema ul;
create schema ul_cache;
set search_path = ul;

-- ===========================================================================================
-- 0. Guards shared by many tables
-- ===========================================================================================

-- Rows that are facts: never updated, never deleted
create function ul.append_only() returns trigger language plpgsql as $$
begin raise exception '% is append-only', tg_table_name; end $$;

-- Drop generated columns before comparing rows (in a BEFORE trigger NEW has them uncomputed)
create function ul.strip_generated(p_rel oid, p_row jsonb) returns jsonb language plpgsql stable as $$
declare c name;
begin
  for c in select attname from pg_attribute where attrelid = p_rel and attgenerated <> '' and not attisdropped loop
    p_row := p_row - c::text; end loop;
  return p_row;
end $$;

-- Dated rows may only be closed (tx_to from null to a value), never edited
create function ul.close_only() returns trigger language plpgsql as $$
begin
  if tg_op = 'DELETE' then raise exception '% rows cannot be deleted', tg_table_name; end if;
  if old.tx_to is not null or new.tx_to is null
     or ul.strip_generated(tg_relid, to_jsonb(new) - 'tx_to') <> ul.strip_generated(tg_relid, to_jsonb(old) - 'tx_to') then
    raise exception '% rows can only be closed by setting tx_to', tg_table_name; end if;
  if new.tx_to <= new.tx_from then raise exception 'tx_to must be after tx_from on %', tg_table_name; end if;
  return new;
end $$;

-- Only the columns named in the trigger arguments may change.
-- A name starting with ! may only go from null to a value, once.
create function ul.only_columns() returns trigger language plpgsql as $$
declare a text; col text; o jsonb; n jsonb;
begin
  if tg_op = 'DELETE' then raise exception '% rows cannot be deleted', tg_table_name; end if;
  o := ul.strip_generated(tg_relid, to_jsonb(old)); n := ul.strip_generated(tg_relid, to_jsonb(new));
  foreach a in array tg_argv loop
    col := ltrim(a, '!');
    if left(a, 1) = '!' and o->col <> 'null'::jsonb and o->col is distinct from n->col then
      raise exception '%.% can be set only once', tg_table_name, col; end if;
    o := o - col; n := n - col;
  end loop;
  if o <> n then raise exception 'on % only these columns may change: %', tg_table_name, array_to_string(tg_argv, ', '); end if;
  return new;
end $$;

-- ===========================================================================================
-- A. Platform: tenant, people, the commit clock (3 tables; roles are in section L)
-- ===========================================================================================

-- A tenant is one environment of one organisation (prod, test, dev). Configuration moves between
-- them as definitions identified by code, never by tenant-local ids.
create table tenant (
  tenant_id uuid primary key,
  org_id uuid not null,
  env text not null check (env in ('prod','test','dev','sandbox')),
  code text not null unique,
  sealed_tx bigint not null default 0,              -- official as-of reads use tx <= sealed_tx
  chain_head bytea,                                 -- hash of the last sealed commit
  created_at timestamptz not null default now(),
  unique (org_id, env));
create trigger tenant_guard before update or delete on tenant
  for each row execute function ul.only_columns('sealed_tx', 'chain_head');

-- People, service accounts and AI agents. Every actor column points here, so separation of duties
-- compares ids, not spellings. No passwords: sign-in is SSO (external_subject).
create table principal (
  tenant_id uuid not null references tenant, principal_id uuid not null,
  kind text not null check (kind in ('person','service','agent')),
  display_name text not null, external_subject text,
  active bool not null default true,
  primary key (tenant_id, principal_id), unique (tenant_id, external_subject));
create trigger principal_guard before update or delete on principal
  for each row execute function ul.only_columns('display_name', 'active');

-- The commit clock. tx comes from a global sequence: gaps are allowed, writers do not wait for
-- each other. chain_hash is written later by the sealer, once, in tx order per tenant.
create sequence ul.tx_seq;
create table commit_log (
  tenant_id uuid not null references tenant, tx bigint not null,
  xid xid8 not null default pg_current_xact_id(),
  at timestamptz not null default now(),            -- wall clock, for people; never a calc input
  actor_id uuid not null,
  kind text not null check (kind in ('load','input','config','proposal','publication','promotion','export','system')),
  proposal_id uuid,                                 -- the proposal (work_item) this commit applies
  payload_hash bytea not null,
  chain_hash bytea,
  primary key (tenant_id, tx),
  foreign key (tenant_id, actor_id) references principal);
create trigger commit_guard before update or delete on commit_log
  for each row execute function ul.only_columns('!chain_hash');

-- Every write starts here. The xid is taken before the tx number so the sealer's horizon is safe.
create function ul.begin_commit(p_actor uuid, p_kind text, p_payload_hash bytea, p_proposal uuid default null)
returns bigint language plpgsql as $$
declare t bigint;
begin
  perform pg_current_xact_id();
  t := nextval('ul.tx_seq');
  insert into ul.commit_log (tenant_id, tx, actor_id, kind, payload_hash, proposal_id)
  values (current_setting('ul.tenant')::uuid, t, p_actor, p_kind, p_payload_hash, p_proposal);
  perform set_config('ul.tx', t::text, true);
  return t;
end $$;

-- Sealer, step 1: note the newest tx handed out and the current snapshot's xmax.
create function ul.seal_mark(out horizon bigint, out xmax xid8) language sql as $$
  select (select last_value from ul.tx_seq), pg_snapshot_xmax(pg_current_snapshot()) $$;

-- Sealer, step 2 (a later transaction): once every writer that was running at the mark has
-- finished, every tx <= horizon is either committed or never will be. Chain them, advance sealed_tx.
-- Returns -1 if writers from before the mark are still running (try again shortly).
create function ul.seal_advance(p_horizon bigint, p_xmax xid8) returns int language plpgsql as $$
declare t record; r record; h bytea; n int := 0;
begin
  if pg_snapshot_xmin(pg_current_snapshot()) < p_xmax then return -1; end if;
  for t in select tenant_id, sealed_tx, chain_head from ul.tenant where sealed_tx < p_horizon order by tenant_id for update loop
    perform set_config('ul.tenant', t.tenant_id::text, true);
    h := t.chain_head;
    for r in select tx, actor_id, kind, payload_hash from ul.commit_log
             where tenant_id = t.tenant_id and tx > t.sealed_tx and tx <= p_horizon order by tx loop
      h := sha256(coalesce(h, '\x'::bytea) || int8send(r.tx) || uuid_send(r.actor_id)
                  || textsend(r.kind) || r.payload_hash);
      update ul.commit_log set chain_hash = h where tenant_id = t.tenant_id and tx = r.tx;
      n := n + 1;
    end loop;
    update ul.tenant set sealed_tx = p_horizon, chain_head = h where tenant_id = t.tenant_id;
  end loop;
  return n;
end $$;

-- Verifier: recompute the chain; returns the first tx whose hash does not match, or null.
create function ul.verify_chain() returns bigint language plpgsql stable as $$
declare r record; h bytea;
begin
  for r in select tx, actor_id, kind, payload_hash, chain_hash from ul.commit_log
           where tenant_id = current_setting('ul.tenant')::uuid and chain_hash is not null order by tx loop
    h := sha256(coalesce(h, '\x'::bytea) || int8send(r.tx) || uuid_send(r.actor_id)
                || textsend(r.kind) || r.payload_hash);
    if h <> r.chain_hash then return r.tx; end if;
  end loop;
  return null;
end $$;

-- ===========================================================================================
-- B. Units and time (4 tables)
-- ===========================================================================================

-- Currencies and units of measure together. amount on a claim is an integer at this scale.
-- Prices are compound units (USD/bbl) so FX can convert the numerator.
create table unit (
  tenant_id uuid not null references tenant, unit_id smallint not null, code text not null,
  kind text not null check (kind in ('currency','volume','energy','mass','time','count','ratio','price')),
  scale smallint not null check (scale between 0 and 9),
  numerator_unit_id smallint, denominator_unit_id smallint,
  primary key (tenant_id, unit_id), unique (tenant_id, code),
  foreign key (tenant_id, numerator_unit_id) references unit,
  foreign key (tenant_id, denominator_unit_id) references unit,
  check ((kind = 'price') = (numerator_unit_id is not null and denominator_unit_id is not null)));
create trigger unit_append_only before update or delete on unit for each row execute function ul.append_only();

-- Non-money conversions, dated (6 mcf = 1 boe is 1 mcf = 0.166667 boe). Money uses rate.
create table unit_conversion (
  tenant_id uuid not null, from_unit_id smallint not null, to_unit_id smallint not null,
  factor numeric(28,12) not null check (factor > 0),
  basis text not null check (basis in ('physical','energy_equivalent','contract')),
  valid daterange not null, tx_from bigint not null, tx_to bigint,
  tx int8range generated always as (int8range(tx_from, tx_to)) stored,
  foreign key (tenant_id, from_unit_id) references unit, foreign key (tenant_id, to_unit_id) references unit,
  foreign key (tenant_id, tx_from) references commit_log,
  check (from_unit_id <> to_unit_id),
  exclude using gist (tenant_id with =, from_unit_id with =, to_unit_id with =, valid with &&, tx with &&));
create trigger unit_conversion_close before update or delete on unit_conversion for each row execute function ul.close_only();

create table calendar (
  tenant_id uuid not null references tenant, calendar_id int not null, code text not null,
  pattern text not null check (pattern in ('month_12','445','454','544','period_13')),
  fy_start_month smallint not null check (fy_start_month between 1 and 12),
  fy_label text not null check (fy_label in ('start_year','end_year')),   -- Jul 2026 to Jun 2027 is FY2027 with end_year
  week_start_dow smallint check (week_start_dow between 1 and 7),          -- ISO day; week patterns only
  adjustment_periods smallint not null default 1 check (adjustment_periods between 0 and 4),
  primary key (tenant_id, calendar_id), unique (tenant_id, code),
  check ((pattern = 'month_12') = (week_start_dow is null)));
create trigger calendar_append_only before update or delete on calendar for each row execute function ul.append_only();

-- period_id is a plain surrogate. Nothing reads meaning from its digits.
-- grain 'period' is the calendar's base period (a month, a 4-4-5 period or one of 13).
-- position orders the leaf periods of a year: P1..P12 = 1..12, ADJ1 = 13 (P13 = 13, ADJ1 = 14).
create table period (
  tenant_id uuid not null, period_id int generated by default as identity, calendar_id int not null,
  fiscal_year smallint not null, grain text not null check (grain in ('week','period','quarter','half','year','adjustment')),
  fiscal_period smallint not null check (fiscal_period between 1 and 53),
  position smallint not null,
  starts date not null, ends date not null, label text not null,
  primary key (tenant_id, period_id),
  unique (tenant_id, calendar_id, fiscal_year, grain, fiscal_period),
  foreign key (tenant_id, calendar_id) references calendar,
  check (ends >= starts),
  exclude using gist (tenant_id with =, calendar_id with =, grain with =, daterange(starts, ends, '[]') with &&)
    where (grain <> 'adjustment'));
create unique index period_leaf_position on period (tenant_id, calendar_id, fiscal_year, position)
  where grain in ('period','adjustment');
create trigger period_append_only before update or delete on period for each row execute function ul.append_only();

-- Generate one fiscal year of periods, quarters (12-period patterns), the year and adjustment periods.
-- 53-week years for week patterns are not handled in this draft (open question Q6).
create function ul.add_fiscal_year(p_calendar int, p_fy smallint) returns int language plpgsql as $$
declare c ul.calendar; y int; st date; d date; e date; lens int[]; i int; k int; n int := 0;
        firsts date[] := '{}'; lasts date[] := '{}';
begin
  select * into c from ul.calendar where tenant_id = current_setting('ul.tenant')::uuid and calendar_id = p_calendar;
  if not found then raise exception 'calendar % not found', p_calendar; end if;
  y := case when c.fy_label = 'end_year' and c.fy_start_month <> 1 then p_fy - 1 else p_fy end;
  st := make_date(y, c.fy_start_month, 1);
  if c.pattern = 'month_12' then
    lens := array_fill(0, array[12]);
  else
    st := st + ((c.week_start_dow - extract(isodow from st)::int + 7) % 7);
    lens := case c.pattern when '445' then '{4,4,5,4,4,5,4,4,5,4,4,5}'::int[] when '454' then '{4,5,4,4,5,4,4,5,4,4,5,4}'::int[]
                           when '544' then '{5,4,4,5,4,4,5,4,4,5,4,4}'::int[] else '{4,4,4,4,4,4,4,4,4,4,4,4,4}'::int[] end;
  end if;
  d := st;
  for i in 1 .. array_length(lens, 1) loop
    e := case when c.pattern = 'month_12' then (d + interval '1 month' - interval '1 day')::date else d + lens[i] * 7 - 1 end;
    insert into ul.period (tenant_id, calendar_id, fiscal_year, grain, fiscal_period, position, starts, ends, label)
    values (c.tenant_id, p_calendar, p_fy, 'period', i, i, d, e, format('FY%s P%s', p_fy, lpad(i::text, 2, '0')));
    firsts := firsts || d; lasts := lasts || e; n := n + 1;
    d := e + 1;
  end loop;
  if array_length(lens, 1) = 12 then
    for k in 1 .. 4 loop
      insert into ul.period (tenant_id, calendar_id, fiscal_year, grain, fiscal_period, position, starts, ends, label)
      values (c.tenant_id, p_calendar, p_fy, 'quarter', k, k, firsts[k*3-2], lasts[k*3], format('FY%s Q%s', p_fy, k));
      n := n + 1;
    end loop;
  end if;
  insert into ul.period (tenant_id, calendar_id, fiscal_year, grain, fiscal_period, position, starts, ends, label)
  values (c.tenant_id, p_calendar, p_fy, 'year', 1, 1, firsts[1], lasts[array_length(lasts, 1)], format('FY%s', p_fy));
  n := n + 1;
  for k in 1 .. c.adjustment_periods loop
    insert into ul.period (tenant_id, calendar_id, fiscal_year, grain, fiscal_period, position, starts, ends, label)
    values (c.tenant_id, p_calendar, p_fy, 'adjustment', k, array_length(lens, 1) + k, e, e, format('FY%s ADJ%s', p_fy, k));
    n := n + 1;
  end loop;
  return n;
end $$;

-- ===========================================================================================
-- C. Application, models, scenarios and the definition store (5 tables)
-- ===========================================================================================

-- An application holds what its models share: dimensions, calendar, reporting currency, roles.
-- It holds no data of its own. Every model in it reads the one claim store.
create table application (
  tenant_id uuid not null references tenant, application_id int not null, code text not null, name text not null,
  calendar_id int not null, reporting_unit_id smallint not null,
  primary key (tenant_id, application_id), unique (tenant_id, code),
  foreign key (tenant_id, calendar_id) references calendar,
  foreign key (tenant_id, reporting_unit_id) references unit);

create table model (
  tenant_id uuid not null, model_id int not null, application_id int not null, code text not null,
  kind text not null check (kind in ('close','plan','report','custom')),
  primary key (tenant_id, model_id), unique (tenant_id, application_id, code), unique (tenant_id, application_id, model_id),
  foreign key (tenant_id, application_id) references application);

-- Authored configuration. One table, many kinds. Bodies name members and other definitions by code
-- (portable between environments); definition_ref resolves each reference to a real id with a real FK.
-- A draft is editable. Once active a version never changes; a change is a new version.
create table definition (
  tenant_id uuid not null, definition_id uuid not null,
  kind text not null check (kind in (
    'rule','rule_set','check','member_set','form','report','book','variance','data_contract','export',
    'approval_policy','ai_policy','ai_prompt','journal_template','materiality','allocation','spread_profile',
    'workflow','close_task_template','notification_rule','smart_list','consolidation_settings','test',
    'promotion_package','json_schema')),
  code text not null, version int not null check (version > 0),
  status text not null check (status in ('draft','active')),
  owner text not null check (owner in ('vendor','tenant')),
  override_of uuid,                                   -- tenant version that replaces a vendor definition
  application_id int, model_id int,
  schema_version int not null,                        -- body validated against the json_schema definition for this kind
  body jsonb not null,
  body_hash bytea generated always as (sha256(jsonb_send(body))) stored,
  valid daterange not null default '(,)',             -- effective dates (a 2027 rule change)
  tx_from bigint not null,                            -- created (draft)
  activated_tx bigint,                                -- became active, set once
  tx_to bigint,                                       -- retired
  tx int8range generated always as (int8range(activated_tx, tx_to)) stored,
  primary key (tenant_id, definition_id),
  unique (tenant_id, kind, code, owner, version),
  foreign key (tenant_id, tx_from) references commit_log,
  foreign key (tenant_id, activated_tx) references commit_log,
  foreign key (tenant_id, override_of) references definition,
  foreign key (tenant_id, application_id) references application,
  foreign key (tenant_id, model_id) references model,
  check ((status = 'active') = (activated_tx is not null)),
  exclude using gist (tenant_id with =, kind with =, code with =, owner with =, (coalesce(model_id, 0)) with =,
                      valid with &&, tx with &&) where (status = 'active'));

-- Scenario identity. scenario_class is the claim partition key, so it never changes.
create table scenario (
  tenant_id uuid not null, scenario_id int not null, application_id int not null, code text not null,
  scenario_class text not null check (scenario_class in ('actual','plan','forecast','whatif')),
  purpose text not null default 'main' check (purpose in ('main','price_case','rate_set','target','reported')),
  primary key (tenant_id, scenario_id), unique (tenant_id, application_id, code),
  foreign key (tenant_id, application_id) references application);
create trigger scenario_append_only before update or delete on scenario for each row execute function ul.append_only();

-- Scenario settings that move (actuals_through moves every month). Bitemporal on tx, so an approved
-- version can tell what the settings were at its as-of tx.
create table scenario_setting (
  tenant_id uuid not null, scenario_id int not null,
  start_period_id int, actuals_through_period_id int,
  horizon_periods smallint, rolling bool not null default false,
  leaf_grain text not null default 'period' check (leaf_grain in ('week','period','quarter','year')),
  annual_after_period_id int,                          -- long-range plans: year grain after this period
  inherits_from_scenario_id int,                       -- read actuals (or another scenario) before start
  rate_scenario_id int,                                -- which rate set translation uses
  price_case_scenario_id int,                          -- which price deck drivers come from
  tx_from bigint not null, tx_to bigint,
  tx int8range generated always as (int8range(tx_from, tx_to)) stored,
  foreign key (tenant_id, scenario_id) references scenario,
  foreign key (tenant_id, start_period_id) references period,
  foreign key (tenant_id, actuals_through_period_id) references period,
  foreign key (tenant_id, annual_after_period_id) references period,
  foreign key (tenant_id, inherits_from_scenario_id) references scenario,
  foreign key (tenant_id, rate_scenario_id) references scenario,
  foreign key (tenant_id, price_case_scenario_id) references scenario,
  foreign key (tenant_id, tx_from) references commit_log,
  exclude using gist (tenant_id with =, scenario_id with =, tx with &&));
create trigger scenario_setting_close before update or delete on scenario_setting for each row execute function ul.close_only();

-- ===========================================================================================
-- D. Metadata registry, model dimensions and definition references (11 tables)
-- ===========================================================================================

-- Conformed dimensions have fixed claim columns (entity, account, flow, origin, counterparty).
-- Custom dimensions (product, asset, cost centre ...) take a slot d1..d6, fixed per application,
-- so a slot means the same thing in every model and every old row.
create table dim (
  tenant_id uuid not null, dim_id int not null, application_id int not null, code text not null,
  role text not null check (role in ('entity','account','flow','origin','counterparty','custom')),
  slot smallint check (slot between 1 and 6),
  primary key (tenant_id, dim_id), unique (tenant_id, application_id, code), unique (tenant_id, application_id, dim_id),
  unique (tenant_id, application_id, slot),
  foreign key (tenant_id, application_id) references application,
  check ((role = 'custom') = (slot is not null)));
create unique index dim_one_conformed_role on dim (tenant_id, application_id, role) where role <> 'custom';
create trigger dim_append_only before update or delete on dim for each row execute function ul.append_only();

-- Members never change and are never deleted. Names and properties that change live in member_attr.
-- measure_type and default unit say what kind of number an account holds.
-- agg_op is how the member rolls up across every dimension except time (time: account_class.time_balance;
-- one dimension differently: agg_override). 'recalc' means evaluate the member's rule at the parent
-- (a price = revenue / volume), so a recalc member must be the target of an active rule.
create table member (
  tenant_id uuid not null, member_id int not null, dim_id int not null, code text not null,
  measure_type text not null default 'none'
    check (measure_type in ('none','money','quantity','price','ratio','count','text','date','list')),
  default_unit_id smallint,
  agg_op text not null default 'sum' check (agg_op in ('sum','avg','min','max','first','last','none','recalc')),
  list_definition_id uuid,                              -- smart list for list cells
  created_tx bigint not null,
  primary key (tenant_id, member_id), unique (tenant_id, dim_id, code),
  foreign key (tenant_id, dim_id) references dim,
  foreign key (tenant_id, default_unit_id) references unit,
  foreign key (tenant_id, list_definition_id) references definition,
  foreign key (tenant_id, created_tx) references commit_log,
  check ((measure_type = 'list') = (list_definition_id is not null)));
create trigger member_append_only before update or delete on member for each row execute function ul.append_only();

-- Which properties a dimension's members may carry, their type and allowed values.
-- per_model: the value may differ by model (a plan-only owner, a close-only flag).
create table attr_definition (
  tenant_id uuid not null, attr_id int not null, dim_id int not null, code text not null,
  data_type text not null check (data_type in ('text','number','date','bool','member','list')),
  allowed jsonb,                                        -- allowed values when data_type = 'list'
  ref_dim_id int,                                       -- when data_type = 'member' (an asset's operator entity)
  per_model bool not null default false, required bool not null default false,
  primary key (tenant_id, attr_id), unique (tenant_id, dim_id, code),
  foreign key (tenant_id, dim_id) references dim, foreign key (tenant_id, ref_dim_id) references dim,
  check ((data_type = 'list') = (allowed is not null)), check ((data_type = 'member') = (ref_dim_id is not null)));
create trigger attr_definition_append_only before update or delete on attr_definition for each row execute function ul.append_only();

create table member_attr (
  tenant_id uuid not null, member_id int not null, attr_id int not null, model_id int,
  value jsonb not null,
  value_member_id int,                                   -- typed copy when the attribute points at a member
  valid daterange not null, tx_from bigint not null, tx_to bigint,
  tx int8range generated always as (int8range(tx_from, tx_to)) stored,
  foreign key (tenant_id, member_id) references member, foreign key (tenant_id, attr_id) references attr_definition,
  foreign key (tenant_id, model_id) references model, foreign key (tenant_id, value_member_id) references member,
  foreign key (tenant_id, tx_from) references commit_log,
  exclude using gist (tenant_id with =, member_id with =, attr_id with =, (coalesce(model_id, 0)) with =, valid with &&, tx with &&));
create trigger member_attr_close before update or delete on member_attr for each row execute function ul.close_only();

create function ul.member_attr_check() returns trigger language plpgsql as $$
declare a ul.attr_definition;
begin
  select * into a from ul.attr_definition where tenant_id = new.tenant_id and attr_id = new.attr_id;
  if new.model_id is not null and not a.per_model then
    raise exception 'attribute % is not per model', a.code; end if;
  if a.data_type = 'list' and not (a.allowed @> jsonb_build_array(new.value)) then
    raise exception 'value % is not allowed for %', new.value, a.code; end if;
  if a.data_type = 'member' and new.value_member_id is null then
    raise exception 'attribute % needs value_member_id', a.code; end if;
  return new;
end $$;
create trigger member_attr_check before insert on member_attr for each row execute function ul.member_attr_check();

create table hierarchy (
  tenant_id uuid not null, hierarchy_id int not null, dim_id int not null, code text not null,
  kind text not null check (kind in ('legal','management','segment','statement','alternate')),
  primary key (tenant_id, hierarchy_id), unique (tenant_id, dim_id, code),
  foreign key (tenant_id, dim_id) references dim);

-- weight carries sign and share (-1 for a contra, 0.5 for a half). How a measure aggregates is on member.
create table edge (
  tenant_id uuid not null, hierarchy_id int not null, child_id int not null, parent_id int not null,
  weight numeric(9,6) not null default 1, sort smallint not null default 0,
  valid daterange not null, tx_from bigint not null, tx_to bigint,
  tx int8range generated always as (int8range(tx_from, tx_to)) stored,
  foreign key (tenant_id, hierarchy_id) references hierarchy,
  foreign key (tenant_id, child_id) references member, foreign key (tenant_id, parent_id) references member,
  foreign key (tenant_id, tx_from) references commit_log,
  check (child_id <> parent_id),
  exclude using gist (tenant_id with =, hierarchy_id with =, child_id with =, valid with &&, tx with &&));
create trigger edge_close before update or delete on edge for each row execute function ul.close_only();

create table member_lineage (
  tenant_id uuid not null, from_member_id int not null, to_member_id int not null,
  kind text not null check (kind in ('rename','merge','split','move')), weight numeric(9,6) not null default 1,
  valid_from date not null, tx bigint not null,
  primary key (tenant_id, from_member_id, to_member_id, valid_from),
  foreign key (tenant_id, from_member_id) references member, foreign key (tenant_id, to_member_id) references member,
  foreign key (tenant_id, tx) references commit_log);
create trigger member_lineage_append_only before update or delete on member_lineage for each row execute function ul.append_only();

-- What the consolidation and statement engines need to know about an account.
-- time_balance replaces v1's flow_or_balance: flow sums over time, last is a balance, average is a rate.
-- consol_role names the accounts the four fixed operators post to or read (investment, RE, CTA, NCI ...).
create table account_class (
  tenant_id uuid not null, account_id int not null,
  statement_class text not null check (statement_class in ('asset','liability','equity','revenue','expense','statistical')),
  time_balance text not null check (time_balance in ('flow','first','last','average','average_days','none')),
  time_skip text not null default 'none' check (time_skip in ('none','missing','zeros','missing_and_zeros')),
  rate_type text check (rate_type in ('closing','average','historical','none')),
  cf_category text check (cf_category in ('operating','investing','financing','non_cash','cash','none')),
  consol_role text not null default 'none' check (consol_role in ('none','investment','retained_earnings','cta',
    'nci_equity','nci_income','equity_pickup','ic_receivable','ic_payable','ic_revenue','ic_cost','ic_inventory','urp')),
  ic_flag bool not null default false, normal_sign smallint not null check (normal_sign in (1,-1)),
  valid daterange not null, tx_from bigint not null, tx_to bigint,
  tx int8range generated always as (int8range(tx_from, tx_to)) stored,
  foreign key (tenant_id, account_id) references member, foreign key (tenant_id, tx_from) references commit_log,
  check (statement_class = 'statistical' or rate_type is not null),
  exclude using gist (tenant_id with =, account_id with =, valid with &&, tx with &&));
create trigger account_class_close before update or delete on account_class for each row execute function ul.close_only();

-- A measure that rolls up differently along one dimension (headcount sums by entity but averages by product).
-- Not for time: that is account_class.time_balance.
create table agg_override (
  tenant_id uuid not null, member_id int not null, dim_id int not null,
  op text not null check (op in ('sum','avg','min','max','first','last','none','recalc')),
  valid daterange not null, tx_from bigint not null, tx_to bigint,
  tx int8range generated always as (int8range(tx_from, tx_to)) stored,
  foreign key (tenant_id, member_id) references member, foreign key (tenant_id, dim_id) references dim,
  foreign key (tenant_id, tx_from) references commit_log,
  exclude using gist (tenant_id with =, member_id with =, dim_id with =, valid with &&, tx with &&));
create trigger agg_override_close before update or delete on agg_override for each row execute function ul.close_only();

-- Which dimensions a model uses, which members (a member_set definition), which hierarchy by default,
-- and the member it writes for a dimension it does not show (Plan writes Origin = 'Input').
create table model_dimension (
  tenant_id uuid not null, model_id int not null, application_id int not null, dim_id int not null,
  member_set_id uuid, hierarchy_id int, default_member_id int,
  primary key (tenant_id, model_id, dim_id),
  foreign key (tenant_id, application_id, model_id) references model (tenant_id, application_id, model_id),
  foreign key (tenant_id, application_id, dim_id) references dim (tenant_id, application_id, dim_id),
  foreign key (tenant_id, member_set_id) references definition,
  foreign key (tenant_id, hierarchy_id) references hierarchy,
  foreign key (tenant_id, default_member_id) references member);

-- References made by a definition, extracted on save, each with a real foreign key.
-- This is also impact analysis ("what breaks if I retire account 4100") and the rule graph.
create table definition_ref (
  tenant_id uuid not null, definition_id uuid not null,
  path text not null,                                   -- where in the body: '$.target', '$.reads[2]'
  ref_role text not null check (ref_role in ('target','reads','pins','scope','filter','layout','maps','writes_to','uses','schema')),
  to_definition_id uuid, to_member_id int, to_dim_id int, to_hierarchy_id int,
  to_scenario_id int, to_unit_id smallint, to_system_id int, to_model_id int, to_period_id int,
  primary key (tenant_id, definition_id, path),
  foreign key (tenant_id, definition_id) references definition,
  foreign key (tenant_id, to_definition_id) references definition,
  foreign key (tenant_id, to_member_id) references member,
  foreign key (tenant_id, to_dim_id) references dim,
  foreign key (tenant_id, to_hierarchy_id) references hierarchy,
  foreign key (tenant_id, to_scenario_id) references scenario,
  foreign key (tenant_id, to_unit_id) references unit,
  foreign key (tenant_id, to_model_id) references model,
  foreign key (tenant_id, to_period_id) references period,
  check (num_nonnulls(to_definition_id, to_member_id, to_dim_id, to_hierarchy_id, to_scenario_id,
                      to_unit_id, to_system_id, to_model_id, to_period_id) = 1));
create index definition_ref_member on definition_ref (tenant_id, to_member_id) where to_member_id is not null;
create index definition_ref_definition on definition_ref (tenant_id, to_definition_id) where to_definition_id is not null;

-- References are frozen with the version: they may only be written while the definition is a draft.
create function ul.definition_ref_guard() returns trigger language plpgsql as $$
declare s text;
begin
  select status into s from ul.definition
  where tenant_id = coalesce(new.tenant_id, old.tenant_id) and definition_id = coalesce(new.definition_id, old.definition_id);
  if s <> 'draft' then raise exception 'references of an active definition cannot change; make a new version'; end if;
  return coalesce(new, old);
end $$;
create trigger definition_ref_guard before insert or update or delete on definition_ref
  for each row execute function ul.definition_ref_guard();

-- Drafts are editable. Activation checks the references; after that only retiring (tx_to) is allowed.
create function ul.definition_guard() returns trigger language plpgsql as $$
declare bad int;
begin
  if tg_op = 'DELETE' then
    if old.status = 'draft' then return old; end if;
    raise exception 'active definitions cannot be deleted';
  end if;
  if old.status = 'draft' then
    if (new.kind, new.code, new.owner, new.version) is distinct from (old.kind, old.code, old.owner, old.version) then
      raise exception 'kind, code, owner and version of a definition do not change'; end if;
    if new.status = 'active' then
      -- a rule set pins exact versions: every pin must point at an active definition
      if new.kind = 'rule_set' then
        select count(*) into bad from ul.definition_ref r
        left join ul.definition d on d.tenant_id = r.tenant_id and d.definition_id = r.to_definition_id
        where r.tenant_id = new.tenant_id and r.definition_id = new.definition_id and r.ref_role = 'pins'
          and (d.status is distinct from 'active');
        if bad > 0 then raise exception 'rule set % pins % definitions that are not active', new.code, bad; end if;
        if not exists (select 1 from ul.definition_ref r where r.tenant_id = new.tenant_id
                       and r.definition_id = new.definition_id and r.ref_role = 'pins') then
          raise exception 'rule set % pins nothing', new.code; end if;
      end if;
    end if;
    return new;
  end if;
  if old.tx_to is not null or new.tx_to is null
     or ul.strip_generated(tg_relid, to_jsonb(new) - 'tx_to') <> ul.strip_generated(tg_relid, to_jsonb(old) - 'tx_to') then
    raise exception 'active definitions are immutable; make a new version'; end if;
  return new;
end $$;
create trigger definition_guard before update or delete on definition for each row execute function ul.definition_guard();

-- Hash of a rule set: the pinned definitions' body hashes in a fixed order.
create function ul.rule_set_hash(p_rule_set uuid) returns bytea language sql stable as $$
  select sha256(textsend(string_agg(encode(d.body_hash, 'hex') || ':' || d.kind || ':' || d.code || ':' || d.version, ','
                                    order by d.kind, d.code, d.version)))
  from ul.definition_ref r join ul.definition d on d.tenant_id = r.tenant_id and d.definition_id = r.to_definition_id
  where r.tenant_id = current_setting('ul.tenant')::uuid and r.definition_id = p_rule_set and r.ref_role = 'pins' $$;

-- ===========================================================================================
-- E. Time locks (1 table)
-- ===========================================================================================

-- A locked slice. 'input' blocks planners (input, spread, driver, override); 'all' blocks everything but bridges.
-- Unlock = close the row.
create table data_lock (
  tenant_id uuid not null, lock_id bigint generated always as identity,
  scenario_id int not null, period_id int not null, entity_id int,       -- null entity = every entity
  level text not null check (level in ('input','all')),
  reason text not null,
  tx_from bigint not null, tx_to bigint,
  tx int8range generated always as (int8range(tx_from, tx_to)) stored,
  primary key (tenant_id, lock_id),
  foreign key (tenant_id, scenario_id) references scenario, foreign key (tenant_id, period_id) references period,
  foreign key (tenant_id, entity_id) references member, foreign key (tenant_id, tx_from) references commit_log,
  exclude using gist (tenant_id with =, scenario_id with =, period_id with =, (coalesce(entity_id, 0)) with =, tx with &&));
create trigger data_lock_close before update or delete on data_lock for each row execute function ul.close_only();

-- ===========================================================================================
-- F. Facts (5 tables)
-- ===========================================================================================

-- A what-if: a base tx plus draft claims. Nothing is copied. Closed once, when merged or dropped.
create table workspace (
  tenant_id uuid not null, workspace_id uuid not null, application_id int not null, model_id int not null,
  scenario_id int not null, base_tx bigint not null, owner_id uuid not null, title text not null,
  created_tx bigint not null, closed_tx bigint,
  primary key (tenant_id, workspace_id),
  foreign key (tenant_id, application_id, model_id) references model (tenant_id, application_id, model_id),
  foreign key (tenant_id, scenario_id) references scenario,
  foreign key (tenant_id, base_tx) references commit_log, foreign key (tenant_id, created_tx) references commit_log,
  foreign key (tenant_id, closed_tx) references commit_log, foreign key (tenant_id, owner_id) references principal);
create trigger workspace_guard before update or delete on workspace for each row execute function ul.only_columns('!closed_tx');

-- Journal header (topside, recurring, reversing, reclass). Its lines are claims with journal_id.
-- Approval is a proposal work item; ul.journal_balanced() is checked when it is applied.
create table journal (
  tenant_id uuid not null, journal_id uuid not null, application_id int not null,
  scenario_id int not null, period_id int not null,
  kind text not null check (kind in ('topside','recurring','reversing','reclass','correction')),
  template_id uuid, reverses_journal_id uuid, reverse_in_period_id int,
  description text not null, preparer_id uuid not null, created_tx bigint not null,
  primary key (tenant_id, journal_id),
  foreign key (tenant_id, application_id) references application,
  foreign key (tenant_id, scenario_id) references scenario, foreign key (tenant_id, period_id) references period,
  foreign key (tenant_id, template_id) references definition,
  foreign key (tenant_id, reverses_journal_id) references journal,
  foreign key (tenant_id, reverse_in_period_id) references period,
  foreign key (tenant_id, preparer_id) references principal, foreign key (tenant_id, created_tx) references commit_log,
  check ((kind = 'reversing') = (reverse_in_period_id is not null)));
create trigger journal_append_only before update or delete on journal for each row execute function ul.append_only();

-- Claims: the only stored numbers. Calculated values are never stored (D1).
-- kinds: fact (loaded), reported (a subsidiary's own numbers), reconciling, topside (journal line),
-- input (typed by a planner), spread (entered at a summary, spread to leaves), driver (price deck, WI,
-- volumes), override (replaces a calculated value at one cell), bridge (prior-period restatement).
-- amount is an integer at unit.scale: USD scale 2, bbl scale 3, USD/bbl and percents scale 6.
create sequence ul.claim_seq;
create table claim (
  tenant_id uuid not null,
  scenario_class text not null,                    -- partition key 1, must match scenario
  fiscal_year smallint not null,                   -- partition key 2, must match period
  claim_id bigint not null default nextval('ul.claim_seq'),
  tx bigint not null,
  application_id int not null, model_id int not null,          -- the model that wrote it; every model may read it
  scenario_id int not null, period_id int not null,
  entity_id int not null, account_id int not null, flow_id int not null, origin_id int not null,
  counterparty_id int,                                         -- null = no counterparty
  d1 int, d2 int, d3 int, d4 int, d5 int, d6 int,             -- custom dims; meaning from dim.slot
  unit_id smallint not null, amount bigint not null,
  kind text not null check (kind in ('fact','reported','reconciling','topside','input','spread','driver','override','bridge')),
  workspace_id uuid,                                           -- null = main line
  journal_id uuid, load_batch_id uuid, source_row bigint, proposal_id uuid,
  primary key (tenant_id, scenario_class, fiscal_year, claim_id),
  foreign key (tenant_id, tx) references commit_log,
  foreign key (tenant_id, scenario_id) references scenario,
  foreign key (tenant_id, period_id) references period,
  foreign key (tenant_id, unit_id) references unit,
  check (kind <> 'topside' or journal_id is not null)
) partition by list (scenario_class);
create index claim_read on claim (tenant_id, scenario_id, period_id, entity_id, account_id, tx)
  include (amount, unit_id, flow_id, origin_id, claim_id) where workspace_id is null;
create index claim_ws on claim (tenant_id, workspace_id, tx) where workspace_id is not null;
create index claim_tx on claim (tenant_id, tx);
create index claim_journal on claim (tenant_id, journal_id) where journal_id is not null;
-- decision 104: a retraction (and every lookup by claim id) uses an index, not a scan of every partition
create index claim_by_id on claim (tenant_id, claim_id);
create trigger claim_append_only before update or delete on claim for each row execute function ul.append_only();

-- Partitions: one list partition per scenario class, each split by fiscal year.
-- Old forecast years can be detached and archived without deleting a row.
create function ul.add_claim_year(p_class text, p_year smallint) returns void language plpgsql as $$
begin
  execute format('create table if not exists ul.%I partition of ul.%I for values from (%s) to (%s)',
                 'claim_' || p_class || '_' || p_year, 'claim_' || p_class, p_year, p_year + 1);
end $$;
create table claim_actual   partition of claim for values in ('actual')   partition by range (fiscal_year);
create table claim_plan     partition of claim for values in ('plan')     partition by range (fiscal_year);
create table claim_forecast partition of claim for values in ('forecast') partition by range (fiscal_year);
create table claim_whatif   partition of claim for values in ('whatif')   partition by range (fiscal_year);
create table claim_actual_default   partition of claim_actual   default;
create table claim_plan_default     partition of claim_plan     default;
create table claim_forecast_default partition of claim_forecast default;
create table claim_whatif_default   partition of claim_whatif   default;

-- Decision 103: a fiscal year's claim partitions exist before its first claim. Creating a period creates its year's
-- partitions (all four classes); the default partitions refuse rows, so a claim can never land in one (adding the
-- year's partition later would then fail on the rows already there). Runs as the schema owner: the platform service
-- creates no tables itself.
alter table claim_actual_default   add constraint claim_default_empty check (false) not valid;
alter table claim_plan_default     add constraint claim_default_empty check (false) not valid;
alter table claim_forecast_default add constraint claim_default_empty check (false) not valid;
alter table claim_whatif_default   add constraint claim_default_empty check (false) not valid;
create function ul.period_claim_years() returns trigger language plpgsql security definer
set search_path = pg_catalog, ul, pg_temp as $$
declare y smallint; c text;
begin
  for y in select distinct fiscal_year from new_periods loop
    if not exists (select 1 from pg_class where relname = 'claim_actual_' || y and relnamespace = 'ul'::regnamespace) then
      perform pg_advisory_xact_lock(hashtext('ul.add_claim_year'));
      foreach c in array array['actual', 'plan', 'forecast', 'whatif'] loop
        perform ul.add_claim_year(c, y);
      end loop;
    end if;
  end loop;
  return null;
end $$;
create trigger period_claim_years after insert on period referencing new table as new_periods
  for each statement execute function ul.period_claim_years();

-- Checks on every claim insert: partition keys agree with period and scenario; AI agents may write
-- only into a workspace (D8); the main line respects data locks.
create function ul.claim_guard() returns trigger language plpgsql as $$
declare fy smallint; cls text; actor_kind text;
begin
  select fiscal_year into fy from ul.period where tenant_id = new.tenant_id and period_id = new.period_id;
  if fy is distinct from new.fiscal_year then
    raise exception 'claim fiscal_year % does not match period % (fiscal year %)', new.fiscal_year, new.period_id, fy; end if;
  select scenario_class into cls from ul.scenario where tenant_id = new.tenant_id and scenario_id = new.scenario_id;
  if cls is distinct from new.scenario_class then
    raise exception 'claim scenario_class % does not match scenario % (%)', new.scenario_class, new.scenario_id, cls; end if;
  select p.kind into actor_kind from ul.commit_log c join ul.principal p on p.tenant_id = c.tenant_id and p.principal_id = c.actor_id
  where c.tenant_id = new.tenant_id and c.tx = new.tx;
  if actor_kind = 'agent' and new.workspace_id is null then
    raise exception 'an AI agent cannot write to the main line; it can only propose (workspace + proposal)'; end if;
  if new.workspace_id is null and exists (
      select 1 from ul.data_lock l
      where l.tenant_id = new.tenant_id and l.scenario_id = new.scenario_id and l.period_id = new.period_id
        and (l.entity_id is null or l.entity_id = new.entity_id) and l.tx_to is null
        and ((l.level = 'all' and new.kind <> 'bridge')
             or (l.level = 'input' and new.kind in ('input','spread','driver','override')))) then
    raise exception 'scenario % period % entity % is locked', new.scenario_id, new.period_id, new.entity_id; end if;
  return new;
end $$;
create trigger claim_guard before insert on claim for each row execute function ul.claim_guard();

-- Retraction is a new row, never an update. FK to the claim it retracts; indexed on tx for as-of reads.
create table claim_retraction (
  tenant_id uuid not null, scenario_class text not null, fiscal_year smallint not null, claim_id bigint not null,
  tx bigint not null, reason text not null, proposal_id uuid,
  primary key (tenant_id, scenario_class, fiscal_year, claim_id),
  foreign key (tenant_id, scenario_class, fiscal_year, claim_id) references claim,
  foreign key (tenant_id, tx) references commit_log);
create index claim_retraction_tx on claim_retraction (tenant_id, tx);
create trigger claim_retraction_append_only before update or delete on claim_retraction for each row execute function ul.append_only();

-- Stored claims visible at a tx. With a workspace: the main line at the workspace's base tx,
-- plus the workspace's own claims up to p_tx. Calculated values are layered on top by the engine.
create function ul.claims_at(p_tx bigint, p_workspace uuid default null) returns setof ul.claim
language sql stable as $$
  with w as (select base_tx from ul.workspace
             where tenant_id = current_setting('ul.tenant')::uuid and workspace_id = p_workspace),
       cut as (select coalesce((select base_tx from w), p_tx) as main_tx)
  select c.* from ul.claim c, cut
  where c.tenant_id = current_setting('ul.tenant')::uuid
    and ((c.workspace_id is null and c.tx <= cut.main_tx)
         or (p_workspace is not null and c.workspace_id = p_workspace and c.tx <= p_tx))
    and not exists (
      select 1 from ul.claim_retraction r
      where r.tenant_id = c.tenant_id and r.scenario_class = c.scenario_class and r.fiscal_year = c.fiscal_year
        and r.claim_id = c.claim_id
        and r.tx <= case when c.workspace_id is null then cut.main_tx else p_tx end) $$;

create function ul.journal_balanced(p_journal uuid) returns bool language sql stable as $$
  select coalesce(bool_and(s = 0), true) from (
    select sum(amount) s from ul.claim
    where tenant_id = current_setting('ul.tenant')::uuid and journal_id = p_journal group by unit_id) t $$;

-- Text, date and list cells. Not additive, so the latest value wins: bitemporal rows, closed on change.
create table cell_value (
  tenant_id uuid not null, cell_id bigint generated always as identity,
  scenario_id int not null, period_id int not null, entity_id int not null, account_id int not null,
  d1 int, d2 int, d3 int, d4 int, d5 int, d6 int, workspace_id uuid,
  value_text text, value_date date, value_list text,
  tx_from bigint not null, tx_to bigint,
  tx int8range generated always as (int8range(tx_from, tx_to)) stored,
  primary key (tenant_id, cell_id),
  foreign key (tenant_id, scenario_id) references scenario, foreign key (tenant_id, period_id) references period,
  foreign key (tenant_id, entity_id) references member, foreign key (tenant_id, account_id) references member,
  foreign key (tenant_id, workspace_id) references workspace, foreign key (tenant_id, tx_from) references commit_log,
  check (num_nonnulls(value_text, value_date, value_list) = 1),
  exclude using gist (tenant_id with =, scenario_id with =, period_id with =, entity_id with =, account_id with =,
    (coalesce(d1,0)) with =, (coalesce(d2,0)) with =, (coalesce(d3,0)) with =, (coalesce(d4,0)) with =,
    (coalesce(d5,0)) with =, (coalesce(d6,0)) with =,
    (coalesce(workspace_id, '00000000-0000-0000-0000-000000000000'::uuid)) with =, tx with &&));
create trigger cell_value_close before update or delete on cell_value for each row execute function ul.close_only();

-- ===========================================================================================
-- G. FX and ownership (2 tables)
-- ===========================================================================================

-- Rates belong to a rate set, which is a scenario (purpose 'rate_set'): Actual rates, Plan 2027 rates.
create table rate (
  tenant_id uuid not null, rate_scenario_id int not null,
  from_unit_id smallint not null, to_unit_id smallint not null, period_id int not null,
  rate_type text not null check (rate_type in ('closing','average','historical')),
  value numeric(28,12) not null check (value > 0),
  tx_from bigint not null, tx_to bigint,
  tx int8range generated always as (int8range(tx_from, tx_to)) stored,
  foreign key (tenant_id, rate_scenario_id) references scenario,
  foreign key (tenant_id, from_unit_id) references unit, foreign key (tenant_id, to_unit_id) references unit,
  foreign key (tenant_id, period_id) references period, foreign key (tenant_id, tx_from) references commit_log,
  check (from_unit_id <> to_unit_id),
  exclude using gist (tenant_id with =, rate_scenario_id with =, from_unit_id with =, to_unit_id with =,
                      period_id with =, rate_type with =, tx with &&));
create trigger rate_close before update or delete on rate for each row execute function ul.close_only();

create table ownership (
  tenant_id uuid not null, parent_entity_id int not null, child_entity_id int not null,
  economic_pct numeric(9,6) not null check (economic_pct between 0 and 1),
  voting_pct numeric(9,6) not null check (voting_pct between 0 and 1),
  method text not null check (method in ('full','equity','proportional','none')),
  valid daterange not null, tx_from bigint not null, tx_to bigint,
  tx int8range generated always as (int8range(tx_from, tx_to)) stored,
  foreign key (tenant_id, parent_entity_id) references member, foreign key (tenant_id, child_entity_id) references member,
  foreign key (tenant_id, tx_from) references commit_log,
  check (parent_entity_id <> child_entity_id),
  exclude using gist (tenant_id with =, parent_entity_id with =, child_entity_id with =, valid with &&, tx with &&));
create trigger ownership_close before update or delete on ownership for each row execute function ul.close_only();

-- ===========================================================================================
-- H. Integration (3 tables). Data contracts are definitions (kind data_contract).
-- ===========================================================================================

-- Inbound sources and outbound targets. secret_ref points at a secrets manager; no secret is stored here.
create table external_system (
  tenant_id uuid not null references tenant, system_id int not null, code text not null,
  kind text not null check (kind in ('erp','gl','subledger','warehouse','file_drop','api','bank','market_data')),
  direction text not null check (direction in ('in','out','both')),
  secret_ref text,
  primary key (tenant_id, system_id), unique (tenant_id, code));
alter table definition_ref add foreign key (tenant_id, to_system_id) references external_system;

create table load_batch (
  tenant_id uuid not null, load_batch_id uuid not null, system_id int not null,
  contract_id uuid not null,                         -- exact version of the data_contract definition
  file_hash bytea not null, row_count bigint not null, control_totals jsonb not null,
  job_run_id uuid, tx bigint not null,
  primary key (tenant_id, load_batch_id),
  unique (tenant_id, system_id, file_hash),          -- the same file twice is a no-op, not a double count
  foreign key (tenant_id, system_id) references external_system,
  foreign key (tenant_id, contract_id) references definition,
  foreign key (tenant_id, tx) references commit_log);
create trigger load_batch_append_only before update or delete on load_batch for each row execute function ul.append_only();

-- One mapping table, three directions:
--   inbound: source field + code (optionally conditioned on a second field) -> member
--   model:   member -> member, when a model reads a coarser or different tree (replaces model_map)
--   outbound: member -> external code, for exports and ERP write-back
create table mapping (
  tenant_id uuid not null, mapping_id bigint generated always as identity,
  direction text not null check (direction in ('inbound','model','outbound')),
  system_id int, model_id int, target_dim_id int not null,
  match text not null default 'exact' check (match in ('exact','prefix','range')),
  source_field text, source_code text, source_code_to text, cond_field text, cond_code text,
  source_member_id int, target_member_id int, target_code text,
  weight numeric(9,6) not null default 1 check (weight > 0 and weight <= 1),
  priority smallint not null default 100,
  valid daterange not null, tx_from bigint not null, tx_to bigint,
  tx int8range generated always as (int8range(tx_from, tx_to)) stored,
  primary key (tenant_id, mapping_id),
  foreign key (tenant_id, system_id) references external_system, foreign key (tenant_id, model_id) references model,
  foreign key (tenant_id, target_dim_id) references dim,
  foreign key (tenant_id, source_member_id) references member, foreign key (tenant_id, target_member_id) references member,
  foreign key (tenant_id, tx_from) references commit_log,
  check (direction <> 'inbound'  or (system_id is not null and source_field is not null and source_code is not null and target_member_id is not null)),
  check (direction <> 'model'    or (model_id is not null and source_member_id is not null and target_member_id is not null)),
  check (direction <> 'outbound' or (system_id is not null and source_member_id is not null and target_code is not null)),
  check ((match = 'range') = (source_code_to is not null)),
  check ((cond_field is null) = (cond_code is null)),
  exclude using gist (tenant_id with =, direction with =, (coalesce(system_id, 0)) with =, (coalesce(model_id, 0)) with =,
    target_dim_id with =, (coalesce(source_field, '')) with =, (coalesce(source_code, '')) with =,
    (coalesce(cond_field, '')) with =, (coalesce(cond_code, '')) with =, (coalesce(source_member_id, 0)) with =,
    (coalesce(target_member_id, 0)) with =, (coalesce(target_code, '')) with =, valid with &&, tx with &&));
create trigger mapping_close before update or delete on mapping for each row execute function ul.close_only();

-- ===========================================================================================
-- I. Work and history (3 tables)
-- ===========================================================================================

-- Anything with a status and an owner: breaks, planning units, close tasks, comments, proposals,
-- AI findings, variance items. Identity and anchor are fixed at creation. status/owner/last_tx are a
-- projection of the event table, written only by the event trigger.
-- A comment or variance item is anchored to the exact number it was written about
-- (anchor_value at anchor_tx under anchor_rule_hash); the engine marks it stale when the number moves.
create table work_item (
  tenant_id uuid not null, work_item_id uuid not null,
  kind text not null check (kind in ('break','planning_unit','close_task','comment','proposal','ai_finding','variance_item')),
  natural_key bytea not null,                       -- a break's comparison key, a planning unit's scenario+entity
  application_id int not null, model_id int,
  definition_id uuid,                               -- the check, variance definition, task template or prompt
  parent_id uuid,                                   -- comment on a break, proposal raised from a finding
  scenario_id int, period_id int, entity_id int, account_id int, flow_id int, counterparty_id int,
  d1 int, d2 int, d3 int, d4 int, d5 int, d6 int,
  anchor_tx bigint, anchor_value bigint, anchor_unit_id smallint, anchor_rule_hash bytea,
  workspace_id uuid, journal_id uuid, job_run_id uuid, publication_id uuid,
  title text not null,
  class text check (class in ('mapping','rate','ownership','timing','topside','structural','unexplained',
                              'volume','price','fx','working_interest','mix','other')),
  status text not null, owner_id uuid, preparer_id uuid not null,
  created_tx bigint not null, last_tx bigint not null,
  primary key (tenant_id, work_item_id), unique (tenant_id, kind, natural_key),
  foreign key (tenant_id, application_id) references application, foreign key (tenant_id, model_id) references model,
  foreign key (tenant_id, definition_id) references definition, foreign key (tenant_id, parent_id) references work_item,
  foreign key (tenant_id, scenario_id) references scenario, foreign key (tenant_id, period_id) references period,
  foreign key (tenant_id, entity_id) references member, foreign key (tenant_id, account_id) references member,
  foreign key (tenant_id, workspace_id) references workspace, foreign key (tenant_id, journal_id) references journal,
  foreign key (tenant_id, owner_id) references principal, foreign key (tenant_id, preparer_id) references principal,
  foreign key (tenant_id, created_tx) references commit_log,
  check (kind <> 'break'         or (definition_id is not null and scenario_id is not null and period_id is not null and entity_id is not null)),
  check (kind <> 'planning_unit' or (scenario_id is not null and entity_id is not null)),
  check (kind <> 'comment'       or parent_id is not null or (anchor_tx is not null and anchor_value is not null and account_id is not null)),
  check (kind <> 'proposal'      or num_nonnulls(workspace_id, journal_id, definition_id) >= 1),
  check (kind <> 'ai_finding'    or job_run_id is not null),
  check (kind <> 'variance_item' or (definition_id is not null and anchor_tx is not null and account_id is not null)),
  check (status = any (case kind
    when 'break'         then '{opened,proposed,explained,accepted,reopened}'::text[]
    when 'planning_unit' then '{not_started,in_progress,submitted,approved,rejected}'::text[]
    when 'close_task'    then '{todo,doing,blocked,done}'::text[]
    when 'comment'       then '{open,resolved}'::text[]
    when 'proposal'      then '{draft,submitted,approved,rejected,applied,withdrawn}'::text[]
    when 'ai_finding'    then '{new,accepted,dismissed}'::text[]
    when 'variance_item' then '{open,explained,approved}'::text[] end)));
create index work_item_open on work_item (tenant_id, kind, status, owner_id);
create index work_item_anchor on work_item (tenant_id, scenario_id, period_id, entity_id, account_id) where anchor_tx is not null;

create function ul.work_item_guard() returns trigger language plpgsql as $$
begin
  if tg_op = 'DELETE' then raise exception 'work items are never deleted'; end if;
  if current_setting('ul.projection', true) is distinct from 'on' then
    raise exception 'work_item status changes only through an event'; end if;
  return new;
end $$;
create trigger work_item_guard before update or delete on work_item for each row execute function ul.work_item_guard();
create trigger work_item_columns before update on work_item
  for each row execute function ul.only_columns('status', 'owner_id', 'class', 'last_tx');

-- One append-only history for every work item. Comment text, AI feedback and the driver split a person
-- saw when they explained a variance travel in body and payload.
create table event (
  tenant_id uuid not null, work_item_id uuid not null, seq int not null, tx bigint not null,
  event text not null check (event in ('opened','assigned','commented','classified','proposed','explained','submitted',
    'approved','rejected','accepted','reopened','resolved','dismissed','applied','withdrawn','started','blocked','done')),
  to_status text, actor_id uuid not null, owner_id uuid, class text, body text, payload jsonb,
  primary key (tenant_id, work_item_id, seq),
  foreign key (tenant_id, work_item_id) references work_item, foreign key (tenant_id, tx) references commit_log,
  foreign key (tenant_id, actor_id) references principal, foreign key (tenant_id, owner_id) references principal);
create trigger event_append_only before update or delete on event for each row execute function ul.append_only();

-- Numbering, separation of duties, AI limits, and the projection onto work_item.
create function ul.event_apply() returns trigger language plpgsql as $$
declare w ul.work_item; ak text; ck text; cp uuid;
begin
  select * into w from ul.work_item where tenant_id = new.tenant_id and work_item_id = new.work_item_id for update;
  select coalesce(max(seq), 0) + 1 into new.seq from ul.event where tenant_id = new.tenant_id and work_item_id = new.work_item_id;
  select kind into ak from ul.principal where tenant_id = new.tenant_id and principal_id = new.actor_id;
  if new.event in ('approved','accepted','applied') then
    if ak = 'agent' then raise exception 'an AI agent cannot record %', new.event; end if;
    if new.actor_id = w.preparer_id then raise exception 'preparer and approver must be different people'; end if;
  end if;
  if new.event = 'applied' then
    select kind, proposal_id into ck, cp from ul.commit_log where tenant_id = new.tenant_id and tx = new.tx;
    if w.kind <> 'proposal' or ck <> 'proposal' or cp is distinct from w.work_item_id then
      raise exception 'applied needs a proposal commit that names this proposal'; end if;
  end if;
  perform set_config('ul.projection', 'on', true);
  update ul.work_item set status = coalesce(new.to_status, status), owner_id = coalesce(new.owner_id, owner_id),
         class = coalesce(new.class, class), last_tx = new.tx
  where tenant_id = new.tenant_id and work_item_id = new.work_item_id;
  perform set_config('ul.projection', 'off', true);
  return new;
end $$;
create trigger event_apply before insert on event for each row execute function ul.event_apply();

create table attachment (
  tenant_id uuid not null, attachment_id uuid not null, work_item_id uuid, journal_id uuid,
  object_ref text not null, sha256 bytea not null, bytes bigint not null, media_type text not null,
  uploaded_by uuid not null, tx bigint not null,
  primary key (tenant_id, attachment_id),
  foreign key (tenant_id, work_item_id) references work_item, foreign key (tenant_id, journal_id) references journal,
  foreign key (tenant_id, uploaded_by) references principal, foreign key (tenant_id, tx) references commit_log,
  check (num_nonnulls(work_item_id, journal_id) = 1));
create trigger attachment_append_only before update or delete on attachment for each row execute function ul.append_only();

alter table commit_log add foreign key (tenant_id, proposal_id) references work_item;

-- ===========================================================================================
-- J. Publications, promotion, exports (3 tables)
-- ===========================================================================================

-- A publication freezes numbers by reference, not by copy: an as-of tx, a pinned rule set and the engine.
-- close_pack: a close period's official pack. plan_version: an approved plan or forecast version (D2).
create table publication (
  tenant_id uuid not null, publication_id uuid not null,
  kind text not null check (kind in ('close_pack','plan_version')),
  application_id int not null, model_id int not null, scenario_id int not null, period_id int,
  label text not null,
  as_of_tx bigint not null, rule_set_id uuid not null, rule_set_hash bytea not null,
  engine_version text not null, engine_hash bytea not null,
  pack_ref text, pack_hash bytea,
  prepared_by uuid not null, approved_by uuid not null, proposal_id uuid, tx bigint not null,
  primary key (tenant_id, publication_id), unique (tenant_id, scenario_id, label),
  foreign key (tenant_id, application_id, model_id) references model (tenant_id, application_id, model_id),
  foreign key (tenant_id, scenario_id) references scenario, foreign key (tenant_id, period_id) references period,
  foreign key (tenant_id, rule_set_id) references definition,
  foreign key (tenant_id, prepared_by) references principal, foreign key (tenant_id, approved_by) references principal,
  foreign key (tenant_id, proposal_id) references work_item,
  foreign key (tenant_id, as_of_tx) references commit_log, foreign key (tenant_id, tx) references commit_log,
  check (approved_by <> prepared_by), check (as_of_tx < tx),
  check (kind <> 'close_pack' or (period_id is not null and pack_ref is not null and pack_hash is not null)));
create trigger publication_append_only before update or delete on publication for each row execute function ul.append_only();

create function ul.publication_check() returns trigger language plpgsql as $$
declare d ul.definition; sealed bigint;
begin
  select * into d from ul.definition where tenant_id = new.tenant_id and definition_id = new.rule_set_id;
  if d.kind <> 'rule_set' or d.status <> 'active' then raise exception 'a publication pins an active rule set'; end if;
  if new.rule_set_hash <> ul.rule_set_hash(new.rule_set_id) then raise exception 'rule_set_hash does not match the rule set'; end if;
  select sealed_tx into sealed from ul.tenant where tenant_id = new.tenant_id;
  if new.as_of_tx > sealed then raise exception 'publish only sealed history (as_of_tx % > sealed_tx %)', new.as_of_tx, sealed; end if;
  return new;
end $$;
create trigger publication_check before insert on publication for each row execute function ul.publication_check();

-- Shadow period promoted to official (or demoted with a bridge), per entity, with separation of duties.
create table period_promotion (
  tenant_id uuid not null, promotion_id uuid not null, entity_id int not null, period_id int not null,
  action text not null check (action in ('promote','demote')),
  publication_id uuid, materiality_id uuid not null, bridge_ref text,
  preparer_id uuid not null, approver_id uuid not null, tx bigint not null,
  primary key (tenant_id, promotion_id, entity_id),
  foreign key (tenant_id, entity_id) references member, foreign key (tenant_id, period_id) references period,
  foreign key (tenant_id, publication_id) references publication, foreign key (tenant_id, materiality_id) references definition,
  foreign key (tenant_id, preparer_id) references principal, foreign key (tenant_id, approver_id) references principal,
  foreign key (tenant_id, tx) references commit_log,
  check (approver_id <> preparer_id),
  check ((action = 'promote' and publication_id is not null) or (action = 'demote' and bridge_ref is not null)));
create trigger period_promotion_append_only before update or delete on period_promotion for each row execute function ul.append_only();

-- One run of an export definition (kind 'export': scope, pin, format, target, outbound mapping, trigger).
-- Point in time: as_of_tx + rule_set_hash + engine_hash + definition version decide the bytes.
-- A rebuild of the same inputs must give the same file_hash (reproduces_run_id).
-- The run id is the idempotency key the target sees, so a resent file is not posted twice.
create table export_run (
  tenant_id uuid not null, export_run_id uuid not null,
  export_definition_id uuid not null, publication_id uuid,
  as_of_tx bigint not null, rule_set_hash bytea not null, engine_hash bytea not null,
  mode text not null check (mode in ('full','delta')), delta_base_run_id uuid,
  target_system_id int not null, reproduces_run_id uuid,
  status text not null check (status in ('building','built','delivered','acknowledged','failed','rejected')),
  row_count bigint, control_totals jsonb, file_hash bytea, manifest jsonb, manifest_hash bytea,
  delivered_at timestamptz, ack_ref text, ack_at timestamptz, error text,
  requested_by uuid not null, tx bigint not null,
  primary key (tenant_id, export_run_id),
  foreign key (tenant_id, export_definition_id) references definition,
  foreign key (tenant_id, publication_id) references publication,
  foreign key (tenant_id, delta_base_run_id) references export_run,
  foreign key (tenant_id, reproduces_run_id) references export_run,
  foreign key (tenant_id, target_system_id) references external_system,
  foreign key (tenant_id, requested_by) references principal,
  foreign key (tenant_id, as_of_tx) references commit_log, foreign key (tenant_id, tx) references commit_log,
  check ((mode = 'delta') = (delta_base_run_id is not null)),
  check (status not in ('built','delivered','acknowledged') or (file_hash is not null and manifest_hash is not null and row_count is not null)));
-- the same request twice returns the existing run instead of a second file
create unique index export_run_once on export_run (tenant_id, export_definition_id, as_of_tx, mode,
  (coalesce(delta_base_run_id, '00000000-0000-0000-0000-000000000000'::uuid))) where reproduces_run_id is null;
create trigger export_run_columns before update or delete on export_run
  for each row execute function ul.only_columns('status', '!row_count', '!control_totals', '!file_hash', '!manifest',
    '!manifest_hash', '!delivered_at', '!ack_ref', '!ack_at', 'error');

create function ul.export_run_check() returns trigger language plpgsql as $$
declare k text; o ul.export_run;
begin
  select kind into k from ul.definition where tenant_id = new.tenant_id and definition_id = new.export_definition_id;
  if k is distinct from 'export' then raise exception 'export_run needs an export definition'; end if;
  if new.reproduces_run_id is not null then
    select * into o from ul.export_run where tenant_id = new.tenant_id and export_run_id = new.reproduces_run_id;
    if (o.export_definition_id, o.as_of_tx, o.rule_set_hash, o.engine_hash, o.mode)
       is distinct from (new.export_definition_id, new.as_of_tx, new.rule_set_hash, new.engine_hash, new.mode) then
      raise exception 'a rebuild must use the same definition, as-of tx, rule set, engine and mode as run %', o.export_run_id; end if;
    if new.status = 'built' and o.file_hash is distinct from new.file_hash then
      raise exception 'rebuild is not byte-identical to run %', new.reproduces_run_id; end if;
  end if;
  return new;
end $$;
create trigger export_run_check before insert or update on export_run for each row execute function ul.export_run_check();

-- ===========================================================================================
-- K. Operations (2 tables)
-- ===========================================================================================

-- Every background job: loads, checks, AI runs (model + exact prompt definition version), cache builds,
-- sealing, chain verification, notifications, promotion packages. Workers take jobs with
-- select ... for update skip locked and hold a lease.
create table job_run (
  tenant_id uuid not null, job_run_id uuid not null,
  kind text not null check (kind in ('load','check','ai','cache_build','seal','verify_chain','notification','promotion_package','export_delivery')),
  definition_id uuid,                               -- the contract, check, ai_prompt or package version
  ai_policy_id uuid, ai_model text,
  input_tx bigint, rule_set_hash bytea,
  status text not null check (status in ('queued','running','succeeded','failed','cancelled')),
  lease_owner text, lease_until timestamptz, attempts smallint not null default 0,
  requested_by uuid not null, queued_at timestamptz not null default now(), started_at timestamptz, finished_at timestamptz,
  outputs jsonb, error text,
  primary key (tenant_id, job_run_id),
  foreign key (tenant_id, definition_id) references definition, foreign key (tenant_id, ai_policy_id) references definition,
  foreign key (tenant_id, requested_by) references principal,
  check ((kind = 'ai') = (ai_model is not null and definition_id is not null and ai_policy_id is not null)));
create index job_run_queue on job_run (tenant_id, kind, queued_at) where status = 'queued';
create trigger job_run_columns before update or delete on job_run
  for each row execute function ul.only_columns('status', 'lease_owner', 'lease_until', 'attempts', '!started_at',
    '!finished_at', '!outputs', 'error');
alter table load_batch add foreign key (tenant_id, job_run_id) references job_run;
alter table work_item add foreign key (tenant_id, job_run_id) references job_run;
alter table work_item add foreign key (tenant_id, publication_id) references publication;

-- Who read or exported what (reads are not commits). Partition by month in production.
create table access_log (
  tenant_id uuid not null, access_id bigint generated always as identity,
  at timestamptz not null default now(), principal_id uuid not null,
  action text not null check (action in ('read','export','download','api_pull')),
  object_kind text not null, object_id text not null, scope jsonb, rows bigint,
  primary key (tenant_id, access_id),
  foreign key (tenant_id, principal_id) references principal);
create trigger access_log_append_only before update or delete on access_log for each row execute function ul.append_only();

-- ===========================================================================================
-- L. Security (3 tables)
-- ===========================================================================================

create table role (
  tenant_id uuid not null, role_id int not null, application_id int not null, code text not null, name text not null,
  primary key (tenant_id, role_id), unique (tenant_id, application_id, code),
  foreign key (tenant_id, application_id) references application);

create table principal_role (
  tenant_id uuid not null, principal_id uuid not null, role_id int not null,
  valid daterange not null, tx_from bigint not null, tx_to bigint,
  tx int8range generated always as (int8range(tx_from, tx_to)) stored,
  foreign key (tenant_id, principal_id) references principal, foreign key (tenant_id, role_id) references role,
  foreign key (tenant_id, tx_from) references commit_log,
  exclude using gist (tenant_id with =, principal_id with =, role_id with =, valid with &&, tx with &&));
create trigger principal_role_close before update or delete on principal_role for each row execute function ul.close_only();

-- role -> model (null = every model) -> dimension -> member set (null = all) -> access
create table role_grant (
  tenant_id uuid not null, grant_id bigint generated always as identity, role_id int not null,
  model_id int, dim_id int not null, member_set_id uuid,
  access text not null check (access in ('read','write','submit','approve','admin')),
  valid daterange not null, tx_from bigint not null, tx_to bigint,
  tx int8range generated always as (int8range(tx_from, tx_to)) stored,
  primary key (tenant_id, grant_id),
  foreign key (tenant_id, role_id) references role, foreign key (tenant_id, model_id) references model,
  foreign key (tenant_id, dim_id) references dim, foreign key (tenant_id, member_set_id) references definition,
  foreign key (tenant_id, tx_from) references commit_log);
create trigger role_grant_close before update or delete on role_grant for each row execute function ul.close_only();

-- ===========================================================================================
-- M. Rebuildable caches (schema ul_cache). Never the record: truncate and rebuild at any time.
-- ===========================================================================================

-- Calculated values (D1). Keyed by what decides the number: model, scenario, as-of tx, rule set hash,
-- workspace and the cell. A hit is only a shortcut; a miss recomputes the same value.
create unlogged table ul_cache.calc_cache (
  tenant_id uuid not null, model_id int not null, scenario_id int not null, as_of_tx bigint not null,
  rule_set_hash bytea not null, workspace_id uuid, cell_hash bytea not null,
  period_id int not null, entity_id int not null, account_id int not null,
  unit_id smallint not null, amount bigint not null, built_at timestamptz not null default now(),
  primary key (tenant_id, model_id, scenario_id, as_of_tx, rule_set_hash, cell_hash));

create unlogged table ul_cache.hierarchy_closure (
  tenant_id uuid not null, hierarchy_id int not null, ancestor_id int not null, descendant_id int not null,
  depth smallint not null, weight numeric(18,9) not null, valid daterange not null, tx int8range not null);
create index on ul_cache.hierarchy_closure (tenant_id, hierarchy_id, ancestor_id);

create unlogged table ul_cache.member_set_resolved (
  tenant_id uuid not null, member_set_id uuid not null, member_id int not null, built_tx bigint not null,
  primary key (tenant_id, member_set_id, member_id));

-- Per-person allow lists, rebuilt when grants, roles, member sets or hierarchies change.
create unlogged table ul_cache.security_allow (
  tenant_id uuid not null, principal_id uuid not null, model_id int not null, dim_id int not null,
  member_id int not null, access text not null, built_tx bigint not null,
  primary key (tenant_id, principal_id, model_id, dim_id, member_id, access));

-- ===========================================================================================
-- N. Typed views over definitions and work items (security_invoker, so RLS applies as the caller)
-- ===========================================================================================

create view v_rule with (security_invoker = true) as
select d.tenant_id, d.definition_id, d.code, d.version, d.owner, d.valid, d.activated_tx, d.tx_to,
       d.body->>'template' as template, d.body->>'target' as target_code,
       d.body->'rounding'->>'mode' as rounding_mode, d.body->'rounding'->>'plug' as rounding_plug_code
from definition d where d.kind = 'rule';

create view v_export_definition with (security_invoker = true) as
select d.tenant_id, d.definition_id, d.code, d.version, d.activated_tx,
       d.body->>'format' as format, d.body->>'mode' as default_mode, d.body->>'trigger' as trigger,
       d.body->'pin'->>'kind' as pin_kind, d.body->>'target' as target_code
from definition d where d.kind = 'export';

-- Impact analysis: which active definitions read or write a member
create view v_member_impact with (security_invoker = true) as
select r.tenant_id, r.to_member_id as member_id, d.kind, d.code, d.version, r.ref_role, r.path
from definition_ref r join definition d on d.tenant_id = r.tenant_id and d.definition_id = r.definition_id
where r.to_member_id is not null and d.status = 'active' and d.tx_to is null;

-- Rule dependency graph: rule -> rule it reads
create view v_rule_graph with (security_invoker = true) as
select r.tenant_id, d.code as rule_code, d.version, t.code as reads_rule_code, t.version as reads_version
from definition_ref r
join definition d on d.tenant_id = r.tenant_id and d.definition_id = r.definition_id and d.kind = 'rule'
join definition t on t.tenant_id = r.tenant_id and t.definition_id = r.to_definition_id and t.kind = 'rule';

create view v_break with (security_invoker = true) as
select * from work_item where kind = 'break';
create view v_planning_unit with (security_invoker = true) as
select * from work_item where kind = 'planning_unit';

-- ===========================================================================================
-- O. Row-level security
-- ===========================================================================================

-- Decision 106: the build runs as the schema owner, who is not a superuser on a hosted database (RDS) and so does not
-- bypass row security. Every later ALTER that validates rows (a CHECK or foreign key added to a table) reads under the
-- forced policies, which need ul.tenant: the build sets a tenant no row has. The tables are empty while it builds.
do $$ begin perform set_config('ul.tenant', '00000000-0000-0000-0000-000000000000', false); end $$;

-- Tenant isolation on every table with tenant_id, partitions included. Fail closed if ul.tenant is unset.
-- With a transaction-pooling connection pooler, set ul.tenant with SET LOCAL inside each transaction.
do $$ declare t record; begin
  for t in select n.nspname, c.relname from pg_class c join pg_namespace n on n.oid = c.relnamespace
           where n.nspname in ('ul','ul_cache') and c.relkind in ('r','p')
             and exists (select 1 from pg_attribute a where a.attrelid = c.oid and a.attname = 'tenant_id' and not a.attisdropped)
  loop
    execute format('alter table %I.%I enable row level security', t.nspname, t.relname);
    if t.relname <> 'tenant' then  -- the sealer reads tenant as owner; everything else is forced
      execute format('alter table %I.%I force row level security', t.nspname, t.relname); end if;
    execute format('create policy tenant_isolation on %I.%I using (tenant_id = current_setting(''ul.tenant'')::uuid) with check (tenant_id = current_setting(''ul.tenant'')::uuid)', t.nspname, t.relname);
  end loop; end $$;

-- Member security, coarse grain, in the database: the entities a session may see. The app sets
-- ul.entity_scope per transaction from ul_cache.security_allow ('all', or '{12,14,15}'). Unset = nothing.
-- Finer member security (accounts, products, assets) is applied by the engine from the same cache.
create policy claim_entity_scope on claim as restrictive using (
  case when current_setting('ul.entity_scope', true) = 'all' then true
       else entity_id = any (coalesce(nullif(current_setting('ul.entity_scope', true), '')::int[], '{}'::int[])) end);
create policy cell_value_entity_scope on cell_value as restrictive using (
  case when current_setting('ul.entity_scope', true) = 'all' then true
       else entity_id = any (coalesce(nullif(current_setting('ul.entity_scope', true), '')::int[], '{}'::int[])) end);

-- Tables and partitions created later (a new fiscal year) get the same policies automatically.
create function ul.rls_on_new_tables() returns event_trigger language plpgsql as $$
declare r record;
begin
  for r in select * from pg_event_trigger_ddl_commands()
           where command_tag = 'CREATE TABLE' and schema_name in ('ul','ul_cache') loop
    if exists (select 1 from pg_attribute where attrelid = r.objid and attname = 'tenant_id' and not attisdropped)
       and not exists (select 1 from pg_policy where polrelid = r.objid and polname = 'tenant_isolation') then
      execute format('alter table %s enable row level security', r.object_identity);
      execute format('alter table %s force row level security', r.object_identity);
      execute format('create policy tenant_isolation on %s using (tenant_id = current_setting(''ul.tenant'')::uuid) with check (tenant_id = current_setting(''ul.tenant'')::uuid)', r.object_identity);
    end if;
  end loop;
end $$;
-- Decision 106: creating an event trigger needs a superuser (on RDS, rds_superuser). Isolation never depends on it:
-- 30-roles.sql puts the policy on every tenant table the build made, and new year partitions are read through their
-- parent's policies. Without the right the build goes on and says so.
do $$ begin
  create event trigger ul_rls_on_new_tables on ddl_command_end when tag in ('CREATE TABLE')
    execute function ul.rls_on_new_tables();
exception when insufficient_privilege then
  raise notice 'event trigger ul_rls_on_new_tables not created (needs a superuser); 30-roles.sql applies row security to every table';
end $$;

-- The application role reads and writes through the parent tables only; direct partition access is
-- revoked when partitions are created (grant script, not in this draft).
