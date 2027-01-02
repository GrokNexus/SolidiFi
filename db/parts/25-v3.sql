set search_path = ul, public;

-- ===========================================================================================
-- Universal Ledger platform v3 additions. Loaded after 10 (link model) and 20 (engine functions),
-- before 30 (roles), on top of v2-draft and snapshot-delta. Each section names the decision it carries;
-- platform-v3.md maps every decision to these objects and to the test that proves it.
-- Nothing here names a company, an industry or an application.
-- ===========================================================================================

-- -------------------------------------------------------------------------------------------
-- A. Go-live and change control (decision 7: ownership is a dated, versioned, approved link)
-- Before go-live a tenant loads its structure freely (day one). After go-live, link types declared
-- change_control = 'change_set' change on the main line only while an approved change set is being
-- applied, and only to rows that match what that change set staged.
-- -------------------------------------------------------------------------------------------
alter table tenant add column live_from_tx bigint;
drop trigger tenant_guard on tenant;
create trigger tenant_guard before update or delete on tenant
  for each row execute function ul.only_columns('sealed_tx', 'chain_head', '!live_from_tx');

create function ul.go_live(p_actor uuid) returns bigint language plpgsql as $$
declare t bigint; ak text;
begin
  if (select live_from_tx from ul.tenant where tenant_id = ul.t()) is not null then
    raise exception 'tenant is already live'; end if;
  select kind into ak from ul.principal where tenant_id = ul.t() and principal_id = p_actor;
  if ak = 'agent' then raise exception 'an AI agent cannot take a tenant live'; end if;
  -- decision 83: the checks that must pass before go-live (ul.go_live_checks, defined with the capability gaps)
  select string_agg(c.check_name || ': ' || c.detail, '; ') into ak from (select * from ul.go_live_checks(1) limit 10) c;
  if ak is not null then raise exception 'go-live refused: %', ak; end if;
  t := ul.begin_commit(p_actor, 'config', sha256(convert_to('go_live', 'utf8')));
  update ul.tenant set live_from_tx = t where tenant_id = ul.t();
  return t;
end $$;

create function ul.link_change_control() returns trigger language plpgsql as $$
declare tc ul.link_type; live bigint; cs uuid; st text; ok bool;
begin
  select * into tc from ul.link_type where tenant_id = new.tenant_id and link_type_id = new.link_type_id;
  if tc.change_control is distinct from 'change_set' then return new; end if;
  if new.change_set_id is not null then
    if tg_op = 'INSERT' then
      select status into st from ul.change_set where tenant_id = new.tenant_id and change_set_id = new.change_set_id;
      if st is distinct from 'draft' then raise exception 'links are staged only in a draft change set'; end if;
    end if;
    return new;
  end if;
  select live_from_tx into live from ul.tenant where tenant_id = new.tenant_id;
  if live is null then return new; end if;
  cs := nullif(current_setting('ul.cs_applying', true), '')::uuid;
  if cs is null then
    raise exception '% links change only through an approved change set once the tenant is live', tc.code; end if;
  select status into st from ul.change_set where tenant_id = new.tenant_id and change_set_id = cs;
  if st is distinct from 'approved' then raise exception 'change set being applied is not approved'; end if;
  if tg_op = 'INSERT' then
    ok := exists (select 1 from ul.link s
                  where s.tenant_id = new.tenant_id and s.change_set_id = cs and s.cs_op = 'add'
                    and s.link_type_id = new.link_type_id
                    and s.from_member_id is not distinct from new.from_member_id
                    and s.from_definition_id is not distinct from new.from_definition_id
                    and s.qualifier_member_id is not distinct from new.qualifier_member_id
                    and s.to_member_id is not distinct from new.to_member_id
                    and s.to_principal_id is not distinct from new.to_principal_id
                    and s.to_definition_id is not distinct from new.to_definition_id
                    and s.weight = new.weight and s.props = new.props and s.valid = new.valid)
       or exists (select 1 from ul.link s join ul.link o on o.tenant_id = s.tenant_id and o.link_id = s.ends_link_id
                  where s.tenant_id = new.tenant_id and s.change_set_id = cs and s.cs_op = 'end'
                    and o.link_type_id = new.link_type_id
                    and o.from_member_id is not distinct from new.from_member_id
                    and o.from_definition_id is not distinct from new.from_definition_id
                    and o.qualifier_member_id is not distinct from new.qualifier_member_id
                    and o.to_member_id is not distinct from new.to_member_id
                    and o.to_principal_id is not distinct from new.to_principal_id
                    and o.to_definition_id is not distinct from new.to_definition_id
                    and o.weight = new.weight and o.props = new.props
                    and new.valid = daterange(lower(o.valid), lower(s.valid)));
    if not ok then raise exception '% link does not match what the approved change set staged', tc.code; end if;
  else
    ok := exists (select 1 from ul.link s where s.tenant_id = new.tenant_id and s.change_set_id = cs
                    and s.cs_op = 'end' and s.ends_link_id = old.link_id);
    if not ok then raise exception '% link % is not ended by the change set being applied', tc.code, old.link_id; end if;
  end if;
  return new;
end $$;
create trigger link_change_control before insert or update on link
  for each row execute function ul.link_change_control();

-- A live tenant can tighten change control on a link type, never loosen it.
create function ul.link_type_control_guard() returns trigger language plpgsql as $$
begin
  if old.change_control = 'change_set' and new.change_control = 'free'
     and (select live_from_tx from ul.tenant where tenant_id = new.tenant_id) is not null then
    raise exception 'change control on % cannot be loosened once the tenant is live', new.code; end if;
  return new;
end $$;
create trigger link_type_control_guard before update on link_type
  for each row execute function ul.link_type_control_guard();

-- -------------------------------------------------------------------------------------------
-- B. Ownership at a date (decisions 3 and 7). One row per investor-entity pair that has ever had an
-- ownership link in this transaction view. share and method are what is in force on the day;
-- control_share is the share the consolidation uses: the current share under control, else the last
-- controlling share (after loss of control), else an associate's own share, else the first later
-- controlling share (before an acquisition: the share acquired).
-- -------------------------------------------------------------------------------------------
create function ul.ownership_at(p_date date, p_tx bigint default null)
returns table (entity_id int, investor_id int, share numeric, voting numeric, method text, nci_measurement text,
               control_share numeric, link_id bigint, valid_from date, valid_to date)
language sql stable as $$
  with o as materialized (
    select l.link_id, l.from_member_id e, l.to_member_id i, l.weight w, l.props p, l.valid v,
           coalesce(l.props->>'method', 'full') m
    from ul.link l join ul.link_type t on t.tenant_id = l.tenant_id and t.link_type_id = l.link_type_id
    where l.tenant_id = ul.t() and t.semantic = 'ownership' and l.change_set_id is null
      and ((p_tx is null and l.tx_to is null) or (p_tx is not null and l.tx @> p_tx))),
  pairs as (select distinct e, i from o)
  select pr.e, pr.i, coalesce(c.w, 0), (c.p->>'voting')::numeric, coalesce(c.m, 'none'), c.p->>'nci_measurement',
         coalesce(case when c.m = 'full' then c.w end,
                  (select b.w from o b where b.e = pr.e and b.i = pr.i and b.m = 'full' and upper(b.v) <= p_date
                   order by lower(b.v) desc nulls last limit 1),
                  c.w,
                  (select a.w from o a where a.e = pr.e and a.i = pr.i and a.m = 'full' and lower(a.v) > p_date
                   order by lower(a.v) limit 1)),
         c.link_id, lower(c.v), upper(c.v)
  from pairs pr left join o c on c.e = pr.e and c.i = pr.i and c.v @> p_date $$;

-- -------------------------------------------------------------------------------------------
-- C. Consolidation records (decision 3): acquisition accounting is its own frozen record type.
-- A record is written once with its lines. Its only fixes are recompute (new basis and lines, from
-- the engine, when a break shows) and redate (a new effective date). Each fix is a new version;
-- the old one is superseded, never edited. Prepared and approved by two different people.
-- -------------------------------------------------------------------------------------------
create table consolidation_record (
  tenant_id uuid not null, record_id uuid not null, version int not null,
  kind text not null check (kind in ('acquisition','step_acquisition','equity_transaction','loss_of_control','impairment')),
  application_id int not null, scenario_id int not null,
  entity_id int not null, investor_id int not null, effective date not null,
  ownership_link_id bigint not null,
  basis jsonb not null,                -- net_assets_local, consideration_local, unit_id, fv_prior_stake_local, nci_measurement ...
  lines_hash bytea not null,
  status text not null default 'frozen' check (status in ('frozen','superseded')),
  supersedes_version int, fix text check (fix in ('recompute','redate')),
  prepared_by uuid not null, approved_by uuid not null, created_tx bigint not null,
  primary key (tenant_id, record_id, version),
  foreign key (tenant_id, application_id) references application,
  foreign key (tenant_id, scenario_id) references scenario,
  foreign key (tenant_id, entity_id) references member, foreign key (tenant_id, investor_id) references member,
  foreign key (tenant_id, ownership_link_id) references link,
  foreign key (tenant_id, prepared_by) references principal, foreign key (tenant_id, approved_by) references principal,
  foreign key (tenant_id, created_tx) references commit_log,
  check (prepared_by <> approved_by),
  check ((version = 1) = (supersedes_version is null and fix is null)),
  check (supersedes_version is null or supersedes_version = version - 1),
  check (basis ? 'net_assets_local' and basis ? 'consideration_local' and basis ? 'unit_id'));
create unique index consolidation_record_live on consolidation_record (tenant_id, record_id) where status = 'frozen';
create index consolidation_record_entity on consolidation_record (tenant_id, entity_id, effective);
create function ul.consolidation_record_guard() returns trigger language plpgsql as $$
begin
  if tg_op = 'DELETE' then raise exception 'consolidation records are never deleted'; end if;
  if old.status <> 'frozen' or new.status <> 'superseded'
     or ul.strip_generated(tg_relid, to_jsonb(new) - 'status') <> ul.strip_generated(tg_relid, to_jsonb(old) - 'status') then
    raise exception 'a consolidation record is frozen: fix it with record_fix (recompute or redate)'; end if;
  if current_setting('ul.record_fixing', true) is distinct from old.record_id::text then
    raise exception 'a consolidation record is superseded only by record_fix'; end if;
  return new;
end $$;
create trigger consolidation_record_guard before update or delete on consolidation_record
  for each row execute function ul.consolidation_record_guard();

create table consolidation_record_line (
  tenant_id uuid not null, record_id uuid not null, version int not null, line_no smallint not null,
  account_id int not null, unit_id smallint not null, amount bigint not null, memo text,
  primary key (tenant_id, record_id, version, line_no),
  foreign key (tenant_id, record_id, version) references consolidation_record,
  foreign key (tenant_id, account_id) references member, foreign key (tenant_id, unit_id) references unit);
create trigger consolidation_record_line_append_only before update or delete on consolidation_record_line
  for each row execute function ul.append_only();
create function ul.consolidation_record_line_once() returns trigger language plpgsql as $$
begin
  if (select created_tx from ul.consolidation_record r where r.tenant_id = new.tenant_id and r.record_id = new.record_id
        and r.version = new.version) is distinct from nullif(current_setting('ul.tx', true), '')::bigint then
    raise exception 'record lines are written only with their record'; end if;
  return new;
end $$;
create trigger consolidation_record_line_once before insert on consolidation_record_line
  for each row execute function ul.consolidation_record_line_once();

create function ul.record_lines_hash(p_lines jsonb) returns bytea language sql immutable as $$
  select sha256(convert_to(coalesce(string_agg(concat_ws(',', x.o, x.v->>'account_id', x.v->>'unit_id', x.v->>'amount'), ';' order by x.o), ''), 'utf8'))
  from jsonb_array_elements(p_lines) with ordinality x(v, o) $$;

create function ul.stored_lines(p_record uuid, p_version int) returns jsonb language sql stable as $$
  select coalesce(jsonb_agg(jsonb_build_object('account_id', account_id, 'unit_id', unit_id, 'amount', amount) order by line_no), '[]')
  from ul.consolidation_record_line where tenant_id = ul.t() and record_id = p_record and version = p_version $$;

-- internal: writes one version with its lines
create function ul.record_write(p_record uuid, p_version int, p_kind text, p_app int, p_scenario int, p_entity int, p_investor int,
                                p_effective date, p_basis jsonb, p_lines jsonb, p_preparer uuid, p_approver uuid,
                                p_fix text default null) returns bigint language plpgsql as $$
declare t bigint; ak text; lk bigint; bad record; gw numeric;
begin
  if p_preparer = p_approver then raise exception 'the person who prepared a consolidation record cannot approve it'; end if;
  select kind into ak from ul.principal where tenant_id = ul.t() and principal_id = p_approver;
  if ak = 'agent' then raise exception 'an AI agent cannot approve a consolidation record'; end if;
  select x.link_id into lk from ul.ownership_at(p_effective) x where x.entity_id = p_entity and x.investor_id = p_investor;
  if lk is null then raise exception 'no ownership link of % in % is in force on %', p_entity, p_investor, p_effective; end if;
  for bad in select (v->>'unit_id')::int u, sum((v->>'amount')::bigint) s from jsonb_array_elements(p_lines) v group by 1 having sum((v->>'amount')::bigint) <> 0 loop
    raise exception 'record lines do not sum to zero in unit % (%)', bad.u, bad.s; end loop;
  select coalesce(sum((v->>'amount')::bigint), 0) into gw from jsonb_array_elements(p_lines) v
    join ul.account_class a on a.tenant_id = ul.t() and a.account_id = (v->>'account_id')::int and a.tx_to is null
  where a.consol_role = 'goodwill';
  -- net goodwill of the entity across its frozen records (an impairment record only reduces it)
  gw := gw + coalesce((select sum(l.amount) from ul.consolidation_record r2
                       join ul.consolidation_record_line l on l.tenant_id = r2.tenant_id and l.record_id = r2.record_id and l.version = r2.version
                       join ul.account_class a on a.tenant_id = l.tenant_id and a.account_id = l.account_id and a.tx_to is null
                       where r2.tenant_id = ul.t() and r2.status = 'frozen' and r2.entity_id = p_entity and r2.investor_id = p_investor
                         and r2.scenario_id = p_scenario and r2.record_id <> p_record and a.consol_role = 'goodwill'), 0);
  if gw < 0 then raise exception 'goodwill on a record cannot be negative (%): a bargain purchase is a gain', gw; end if;
  t := ul.begin_commit(p_approver, 'input', ul.record_lines_hash(p_lines));
  insert into ul.consolidation_record (tenant_id, record_id, version, kind, application_id, scenario_id, entity_id, investor_id,
       effective, ownership_link_id, basis, lines_hash, supersedes_version, fix, prepared_by, approved_by, created_tx)
  values (ul.t(), p_record, p_version, p_kind, p_app, p_scenario, p_entity, p_investor, p_effective, lk, p_basis,
          ul.record_lines_hash(p_lines), case when p_version > 1 then p_version - 1 end, p_fix, p_preparer, p_approver, t);
  insert into ul.consolidation_record_line (tenant_id, record_id, version, line_no, account_id, unit_id, amount, memo)
  select ul.t(), p_record, p_version, x.o, (x.v->>'account_id')::int, (x.v->>'unit_id')::smallint, (x.v->>'amount')::bigint, x.v->>'memo'
  from jsonb_array_elements(p_lines) with ordinality x(v, o);
  return t;
end $$;

create function ul.record_create(p_kind text, p_app int, p_scenario int, p_entity int, p_investor int, p_effective date,
                                 p_basis jsonb, p_lines jsonb, p_preparer uuid, p_approver uuid) returns uuid language plpgsql as $$
declare id uuid := gen_random_uuid();
begin
  if exists (select 1 from ul.consolidation_record where tenant_id = ul.t() and entity_id = p_entity and investor_id = p_investor
             and kind = p_kind and effective = p_effective and status = 'frozen') then
    raise exception 'a % record for this entity on % already exists: fix it, do not add another', p_kind, p_effective; end if;
  perform ul.record_write(id, 1, p_kind, p_app, p_scenario, p_entity, p_investor, p_effective, p_basis, p_lines, p_preparer, p_approver);
  return id;
end $$;

-- The only two fixes. recompute takes the engine's new basis and lines and needs a break to fix;
-- redate keeps basis and lines and moves the effective date.
create function ul.record_fix(p_record uuid, p_fix text, p_preparer uuid, p_approver uuid,
                              p_basis jsonb default null, p_lines jsonb default null, p_effective date default null)
returns int language plpgsql as $$
declare r ul.consolidation_record; n int;
begin
  select * into r from ul.consolidation_record where tenant_id = ul.t() and record_id = p_record and status = 'frozen' for update;
  if not found then raise exception 'no frozen record %', p_record; end if;
  if p_fix = 'recompute' then
    if p_basis is null or p_lines is null or p_effective is not null then
      raise exception 'recompute takes a new basis and new lines, and keeps the date'; end if;
    if not exists (select 1 from ul.record_breaks(p_record) b where b.broken) then
      raise exception 'record % has no break: nothing to recompute', p_record; end if;
  elsif p_fix = 'redate' then
    if p_effective is null or p_basis is not null or p_lines is not null then
      raise exception 'redate takes a new date only'; end if;
  else raise exception 'a record is fixed only by recompute or redate, not %', p_fix; end if;
  perform set_config('ul.record_fixing', p_record::text, true);
  update ul.consolidation_record set status = 'superseded' where tenant_id = ul.t() and record_id = p_record and version = r.version;
  perform set_config('ul.record_fixing', '', true);
  n := r.version + 1;
  perform ul.record_write(p_record, n, r.kind, r.application_id, r.scenario_id, r.entity_id, r.investor_id,
                          coalesce(p_effective, r.effective), coalesce(p_basis, r.basis),
                          coalesce(p_lines, ul.stored_lines(p_record, r.version)), p_preparer, p_approver, p_fix);
  return n;
end $$;

-- The checks run with every consolidation read. Reads are elevated: they total, they never show a claim.
--   basis      net assets of the entity before the effective date, as the claims say now
--   price      the investor's investment movement with the entity in the effective period
--   integrity  stored lines still hash to what was frozen, and sum to zero
--   goodwill   goodwill lines not negative
--   structure  the ownership link the record rests on is still the current one
create function ul.record_breaks(p_record uuid)
returns table (check_name text, broken bool, expected numeric, actual numeric, detail text)
language plpgsql volatile as $$
declare r ul.consolidation_record; v_caller text := coalesce(nullif(current_setting('ul.clearance', true), ''), 'internal');
        v_scope text := current_setting('ul.entity_scope', true); na numeric; px numeric; lines jsonb; s numeric; gw numeric;
        lk ul.link; cps int[];
begin
  select * into r from ul.consolidation_record where tenant_id = ul.t() and record_id = p_record and status = 'frozen';
  if not found then raise exception 'no frozen record %', p_record; end if;
  perform set_config('ul.clearance', 'restricted', true);
  perform set_config('ul.entity_scope', 'all', true);
  select coalesce(sum(c.amount), 0) into na
  from ul.claim c join ul.period p on p.tenant_id = c.tenant_id and p.period_id = c.period_id
  join ul.account_class a on a.tenant_id = c.tenant_id and a.account_id = c.account_id and a.tx_to is null
  where c.tenant_id = ul.t() and c.scenario_id = r.scenario_id and c.entity_id = r.entity_id and c.workspace_id is null
    and p.ends < r.effective and a.statement_class in ('asset','liability') and c.unit_id = (r.basis->>'unit_id')::int
    and not exists (select 1 from ul.claim_retraction x where x.tenant_id = c.tenant_id and x.scenario_class = c.scenario_class
                    and x.fiscal_year = c.fiscal_year and x.claim_id = c.claim_id);
  -- the counterparty members that stand for the entity
  select array_agg(l.from_member_id) into cps from ul.links_at(r.effective) l
    join ul.link_type t on t.tenant_id = ul.t() and t.link_type_id = l.link_type_id
  where t.semantic = 'equivalence' and l.to_member_id = r.entity_id;
  select coalesce(sum(c.amount), 0) into px
  from ul.claim c join ul.period p on p.tenant_id = c.tenant_id and p.period_id = c.period_id
  join ul.account_class a on a.tenant_id = c.tenant_id and a.account_id = c.account_id and a.tx_to is null
  where c.tenant_id = ul.t() and c.scenario_id = r.scenario_id and c.entity_id = r.investor_id and c.workspace_id is null
    and r.effective between p.starts and p.ends and a.consol_role = 'investment' and c.counterparty_id = any (coalesce(cps, '{}'))
    and not exists (select 1 from ul.claim_retraction x where x.tenant_id = c.tenant_id and x.scenario_class = c.scenario_class
                    and x.fiscal_year = c.fiscal_year and x.claim_id = c.claim_id);
  perform set_config('ul.clearance', v_caller, true);
  perform set_config('ul.entity_scope', coalesce(v_scope, ''), true);
  lines := ul.stored_lines(p_record, r.version);
  select coalesce(sum((v->>'amount')::numeric), 0) into s from jsonb_array_elements(lines) v;
  -- net goodwill of the entity across all its frozen records (acquisition less impairments)
  select coalesce(sum(l.amount), 0) into gw from ul.consolidation_record r2
    join ul.consolidation_record_line l on l.tenant_id = r2.tenant_id and l.record_id = r2.record_id and l.version = r2.version
    join ul.account_class a on a.tenant_id = l.tenant_id and a.account_id = l.account_id and a.tx_to is null
  where r2.tenant_id = ul.t() and r2.status = 'frozen' and r2.entity_id = r.entity_id and r2.investor_id = r.investor_id
    and r2.scenario_id = r.scenario_id and a.consol_role = 'goodwill';
  select * into lk from ul.link where tenant_id = ul.t() and link_id = r.ownership_link_id;
  return query values
    ('basis', na <> (r.basis->>'net_assets_local')::numeric, (r.basis->>'net_assets_local')::numeric, na,
     'net assets before the effective date, as the claims say now'),
    ('price', px <> (r.basis->>'consideration_local')::numeric, (r.basis->>'consideration_local')::numeric, px,
     'the investor''s investment movement with the entity in the effective period'),
    ('integrity', ul.record_lines_hash(lines) <> r.lines_hash or s <> 0, 0::numeric, s, 'stored lines hash and sum'),
    ('goodwill', gw < 0, 0::numeric, gw, 'net goodwill of the entity across its records'),
    ('structure', lk.tx_to is not null, null::numeric, null::numeric,
     case when lk.tx_to is null then 'ownership link unchanged' else 'the ownership link this record rests on was changed' end);
end $$;

-- A rate a calculation needs: missing is an error, never zero (decision 101).
create function ul.need_rate(p_value numeric, p_unit int) returns numeric language plpgsql immutable as $$
begin
  if p_value is null then raise exception 'no rate for unit % in this period (decision 101)', p_unit; end if;
  return p_value;
end $$;

-- The fifth check (decision 4): every dividend paid by a controlled entity, the payer's declaration x the
-- direct owner's share at the payer's average rate, against the owner's dividend income from that payer at
-- its own average rate. Indirect owners are not covered yet (open gap, platform-v3.md).
create function ul.dividend_breaks(p_app int, p_scenario int, p_period int, p_tol_bp int default 50)
returns table (payer_id int, payee_id int, owner_share_rep numeric, income_rep numeric, gap_rep numeric, broken bool)
language plpgsql volatile as $$
declare v_caller text := coalesce(nullif(current_setting('ul.clearance', true), ''), 'internal');
        v_scope text := current_setting('ul.entity_scope', true); pend date; rep int;
begin
  select ends into pend from ul.period where tenant_id = ul.t() and period_id = p_period;
  select reporting_unit_id into rep from ul.application where tenant_id = ul.t() and application_id = p_app;
  perform set_config('ul.clearance', 'restricted', true);
  perform set_config('ul.entity_scope', 'all', true);
  return query
  with own as (select * from ul.ownership_at(pend) where method = 'full'),
  cpe as (select l.from_member_id cp, l.to_member_id ent from ul.links_at(pend) l
          join ul.link_type t on t.tenant_id = ul.t() and t.link_type_id = l.link_type_id where t.semantic = 'equivalence'),
  rt as (select from_unit_id u, value * ul.unit_factor(from_unit_id, rep) value from ul.rate
         where tenant_id = ul.t() and tx_to is null and to_unit_id = rep and rate_scenario_id = ul.rate_set_of(p_scenario)
           and period_id = p_period and rate_type = 'average'),
  cl as (select c.entity_id, c.counterparty_id, c.unit_id, a.consol_role, sum(c.amount) amt
         from ul.claim c join ul.account_class a on a.tenant_id = c.tenant_id and a.account_id = c.account_id and a.tx_to is null
         where c.tenant_id = ul.t() and c.scenario_id = p_scenario and c.period_id = p_period and c.workspace_id is null
           and a.consol_role in ('ic_dividend_paid','ic_dividend_income')
           and not exists (select 1 from ul.claim_retraction x where x.tenant_id = c.tenant_id and x.scenario_class = c.scenario_class
                           and x.fiscal_year = c.fiscal_year and x.claim_id = c.claim_id)
         group by 1, 2, 3, 4),
  paid as (select o.entity_id payer, o.investor_id payee,
                  sum(c.amt * o.share * case when c.unit_id = rep then 1 else ul.need_rate(r.value, c.unit_id) end) v
           from cl c join own o on o.entity_id = c.entity_id left join rt r on r.u = c.unit_id
           where c.consol_role = 'ic_dividend_paid' group by 1, 2),
  recv as (select c.entity_id payee, e.ent payer,
                  -sum(c.amt * case when c.unit_id = rep then 1 else ul.need_rate(r.value, c.unit_id) end) v
           from cl c join cpe e on e.cp = c.counterparty_id
           join own o on o.entity_id = e.ent and o.investor_id = c.entity_id
           left join rt r on r.u = c.unit_id
           where c.consol_role = 'ic_dividend_income' group by 1, 2)
  -- income with no declaration, or a declaration with no income, is a break too
  select coalesce(p.payer, r.payer), coalesce(p.payee, r.payee), ul.round_half_even(coalesce(p.v, 0), 2), ul.round_half_even(coalesce(r.v, 0), 2),
         ul.round_half_even(coalesce(p.v, 0) - coalesce(r.v, 0), 2),
         abs(coalesce(p.v, 0) - coalesce(r.v, 0)) * 10000 > p_tol_bp * abs(coalesce(p.v, 0))
  from paid p full join recv r on r.payer = p.payer and r.payee = p.payee
  where coalesce(p.v, 0) <> 0 or coalesce(r.v, 0) <> 0;
  perform set_config('ul.clearance', v_caller, true);
  perform set_config('ul.entity_scope', coalesce(v_scope, ''), true);
end $$;

-- -------------------------------------------------------------------------------------------
-- D. TB totals (decision 6). Every main-line claim and retraction appends its delta to a write log in
-- the same statement; a merge job folds the log into tb_total every 0.5 s. tb_read adds the unmerged
-- log to the totals in one snapshot, so a read is exact between merges. The totals are a cache of a
-- sum, rebuilt from claims at any time; they are never the record.
-- -------------------------------------------------------------------------------------------
create table tb_total (
  tenant_id uuid not null, scenario_id int not null, period_id int not null, entity_id int not null, account_id int not null,
  flow_id int not null, counterparty_id int not null, book_id int not null, unit_id smallint not null,
  sensitivity text not null default 'none',
  amount bigint not null, n bigint not null,
  primary key (tenant_id, scenario_id, period_id, entity_id, account_id, flow_id, counterparty_id, book_id, unit_id, sensitivity));
create table tb_write_log (
  tenant_id uuid not null, log_id bigint generated always as identity, tx bigint not null,
  scenario_id int not null, period_id int not null, entity_id int not null, account_id int not null,
  flow_id int not null, counterparty_id int not null, book_id int not null, unit_id smallint not null,
  sensitivity text not null default 'none',
  amount bigint not null, n bigint not null,
  primary key (tenant_id, log_id));
create index tb_write_log_key on tb_write_log (tenant_id, scenario_id, period_id);

-- Origins only the engine may write (decision 2: consolidation entries are engine output while working).
create table engine_origin (
  tenant_id uuid not null, origin_id int not null, created_tx bigint not null,
  primary key (tenant_id, origin_id),
  foreign key (tenant_id, origin_id) references member, foreign key (tenant_id, created_tx) references commit_log);
create trigger engine_origin_append_only before update or delete on engine_origin
  for each row execute function ul.append_only();

-- Decision 109: every member a claim names belongs to the dimension of its column (entity, account, flow, origin,
-- counterparty, book, and each custom slot d1 to d10), in the claim's application. One set-based check per insert
-- statement over the distinct combinations, so a bulk load pays once per combination, not per row. A claim naming
-- entity 999999 or account -5 used to pass every trigger.
create function ul.claim_member_check() returns trigger language plpgsql as $$
declare bad record;
begin
  select x.col, x.mid into bad
  from (select distinct tenant_id, application_id, entity_id, account_id, flow_id, origin_id, counterparty_id, book_id, d1, d2, d3, d4, d5, d6, d7, d8, d9, d10 from new_rows) n
  cross join lateral (values ('entity', n.entity_id), ('account', n.account_id), ('flow', n.flow_id), ('origin', n.origin_id),
                             ('counterparty', n.counterparty_id), ('book', n.book_id), ('1', n.d1), ('2', n.d2), ('3', n.d3), ('4', n.d4), ('5', n.d5), ('6', n.d6), ('7', n.d7), ('8', n.d8), ('9', n.d9), ('10', n.d10)) x(col, mid)
  where x.mid is not null
    and not exists (select 1 from ul.member m join ul.dim d on d.tenant_id = m.tenant_id and d.dim_id = m.dim_id
                    where m.tenant_id = n.tenant_id and m.member_id = x.mid and d.application_id = n.application_id
                      and (d.role = x.col or d.slot::text = x.col))
  limit 1;
  if found then
    raise exception 'a claim names member % as its %, which is not a member of that dimension (decision 109)', bad.mid,
      case when bad.col ~ '^[0-9]+$' then 'd' || bad.col else bad.col end
      using errcode = 'UL422', detail = jsonb_build_object('column', case when bad.col ~ '^[0-9]+$' then 'd' || bad.col else bad.col end, 'member', bad.mid)::text;
  end if;
  return null;
end $$;
create trigger claim_member_check after insert on claim referencing new table as new_rows
  for each statement execute function ul.claim_member_check();

-- Decisions 188 and 194 (the input level part): per measure and qualifier, the level a projected fact may be entered at,
-- 0 (a leaf) unless a pack or the customer sets a higher one: how many levels above the leaves of the qualifier's
-- primary tree. Requirement (required, optional, not allowed) is kept here for decision 188's check: not allowed is
-- checked on every claim (ul.claim_shape_check); required is not built yet.
create table measure_qualifier (
  tenant_id uuid not null, measure_id int not null, dim_id int not null,
  requirement text not null default 'optional' check (requirement in ('required', 'optional', 'not_allowed')),
  input_level smallint not null default 0 check (input_level between 0 and 20),
  source text not null default 'customer' check (source in ('profile', 'customer')),
  tx_from bigint not null, tx_to bigint,
  tx int8range generated always as (int8range(tx_from, tx_to)) stored,
  foreign key (tenant_id, measure_id) references member, foreign key (tenant_id, dim_id) references dim,
  foreign key (tenant_id, tx_from) references commit_log,
  exclude using gist (tenant_id with =, measure_id with =, dim_id with =, tx with &&));
create trigger measure_qualifier_close before update or delete on measure_qualifier for each row execute function ul.close_only();

-- how many levels a member stands above the leaves under it in a tree at a date (0 for a leaf)
create function ul.member_height(p_lt int, p_member int, p_date date) returns int language sql stable as $$
  with recursive d(id, h) as (
    select p_member, 0
    union all
    select l.from_member_id, d.h + 1 from d join ul.link l on l.tenant_id = ul.t() and l.to_member_id = d.id and l.link_type_id = p_lt
      and l.tx_to is null and l.change_set_id is null and l.valid @> p_date
    where d.h < 64)
  select max(h) from d $$;

-- Decision 180 (DH0): a fact is booked only on a leaf of its dimension's primary tree at the fact's month (the model's
-- named tree, decision 177, or the only tree; see ul.claim_primary_trees); a dimension with no tree has only leaves.
-- Pentatope's "Allow plan grain" (2026-12-29): a projected fact (any scenario but actuals) may stand on a parent up to
-- the input level its measure sets for that qualifier (194). Consolidation entries the engine writes at a parent (its
-- engine origins, decision 2) are not facts typed or loaded, and are not checked here. A number on a parent is a spread (165). Set-based per insert statement over the distinct combinations.
create function ul.claim_leaf_check() returns trigger language plpgsql as $$
declare bad record;
begin
  with c as (select distinct n.tenant_id, n.application_id, n.model_id, n.period_id, n.scenario_class, n.account_id, x.col, x.mid
             from new_rows n cross join lateral (values ('entity', n.entity_id), ('account', n.account_id), ('flow', n.flow_id),
               ('origin', n.origin_id), ('counterparty', n.counterparty_id), ('book', n.book_id), ('1', n.d1), ('2', n.d2), ('3', n.d3),
               ('4', n.d4), ('5', n.d5), ('6', n.d6), ('7', n.d7), ('8', n.d8), ('9', n.d9), ('10', n.d10)) x(col, mid)
             where x.mid is not null
               and not exists (select 1 from ul.engine_origin eo where eo.tenant_id = n.tenant_id and eo.origin_id = n.origin_id)),
  k as (select c.*, m.dim_id, p.ends, (select mo.code from ul.model mo where mo.tenant_id = c.tenant_id and mo.model_id = c.model_id) model
        from c join ul.member m on m.tenant_id = c.tenant_id and m.member_id = c.mid
        join ul.period p on p.tenant_id = c.tenant_id and p.period_id = c.period_id
        where exists (select 1 from ul.link l join ul.link_type lt on lt.tenant_id = l.tenant_id and lt.link_type_id = l.link_type_id
                      where l.tenant_id = c.tenant_id and l.to_member_id = c.mid and lt.semantic = 'hierarchy' and lt.from_dim_id = m.dim_id
                        and l.tx_to is null and l.change_set_id is null and l.valid @> p.ends))
  select k.mid, k.col, k.dim_id, k.model, k.application_id, k.ends into bad from k
  cross join lateral (select pt from ul.claim_primary_trees(k.application_id, k.dim_id, k.model) pt) t
  where exists (select 1 from ul.link l where l.tenant_id = k.tenant_id and l.to_member_id = k.mid and l.tx_to is null and l.change_set_id is null
                  and l.valid @> k.ends and l.link_type_id = t.pt)
    and not (k.scenario_class <> 'actual' and k.col <> 'account' and ul.member_height(t.pt, k.mid, k.ends) <= coalesce(
             (select q.input_level from ul.measure_qualifier q where q.tenant_id = k.tenant_id and q.measure_id = k.account_id
                and q.dim_id = k.dim_id and q.tx_to is null), 0))
  limit 1;
  if found then
    raise exception 'a fact names % as its %, which is a parent in its primary tree on % (decision 180): book on a leaf, or spread the total',
      ul.member_code(bad.mid), case when bad.col ~ '^[0-9]+$' then 'd' || bad.col else bad.col end, bad.ends
      using errcode = 'UL422', detail = jsonb_build_object('member', ul.member_code(bad.mid))::text,
            hint = 'a plan may stand on a parent only up to the input level its measure sets for that dimension (decision 194)';
  end if;
  return null;
end $$;
-- Decision 180 (DH0): a member becomes ready or active only with every attribute its dimension requires
-- (attr_definition.required) holding a value on the day it does, whichever path sets the state (ul.set_state, a
-- change item, a pack).
create function ul.member_state_required() returns trigger language plpgsql as $$
declare miss text;
begin
  if new.state not in ('ready', 'active') or new.tx_to is not null then return new; end if;
  select string_agg(a.code, ', ' order by a.code) into miss
  from ul.member m join ul.attr_definition a on a.tenant_id = m.tenant_id and a.dim_id = m.dim_id and a.required
  where m.tenant_id = new.tenant_id and m.member_id = new.member_id
    and not exists (select 1 from ul.member_attr v where v.tenant_id = m.tenant_id and v.member_id = m.member_id and v.attr_id = a.attr_id
                      and v.tx_to is null and v.valid @> coalesce(lower(new.valid), '-infinity'::date)
                      and (v.value is not null or v.value_member_id is not null));
  if miss is not null then
    raise exception 'member % cannot be %: required attribute % has no value (decision 180)', ul.member_code(new.member_id), new.state, miss
      using errcode = 'UL422'; end if;
  return new;
end $$;
create trigger member_state_required before insert on member_state for each row execute function ul.member_state_required();

-- the primary tree of a dimension for a model's facts: the model's named tree, or the only tree; with several trees and
-- none named for this model, the trees other models of the application name for the dimension; none named anywhere:
-- no primary tree, so nothing to check (alternate and presentation trees never decide where a fact may go)
create function ul.claim_primary_trees(p_app int, p_dim int, p_model text) returns setof int language plpgsql stable as $$
begin
  begin
    return next ul.named_tree(p_app, p_dim, p_model, null);
  exception when sqlstate 'UL422' then
    return query select distinct x.link_type_id from ul.model_dimension x join ul.model m on m.tenant_id = x.tenant_id and m.model_id = x.model_id
      where x.tenant_id = ul.t() and m.application_id = p_app and x.dim_id = p_dim and x.tx_to is null and x.valid @> current_date
        and x.link_type_id is not null;
  end;
end $$;
create trigger claim_leaf_check after insert on claim referencing new table as new_rows
  for each statement execute function ul.claim_leaf_check();

-- Decision 188, the not-allowed part: a projected fact (any scenario but actuals) never names a member of a dimension
-- its measure does not carry (the measure's qualifier says not allowed; decision 234 reads those cells as n/a).
-- Salaries does not carry Product, so a plan number for Salaries under a product is refused, whatever path wrote it
-- (Explore, a grid, a load). Actuals keep what the ledger books (T&E by position, for the controls that check it).
-- Custom slots d1 to d10, the ones qualifiers name. One set-based check per insert statement over the distinct
-- combinations.
create function ul.claim_shape_check() returns trigger language plpgsql as $$
declare bad record;
begin
  select a.code acc, d.code dim into bad
  from (select distinct tenant_id, application_id, account_id, d1, d2, d3, d4, d5, d6, d7, d8, d9, d10 from new_rows
        where scenario_class <> 'actual') n
  cross join lateral (values (1, n.d1), (2, n.d2), (3, n.d3), (4, n.d4), (5, n.d5), (6, n.d6), (7, n.d7), (8, n.d8), (9, n.d9), (10, n.d10)) x(slot, mid)
  join ul.dim d on d.tenant_id = n.tenant_id and d.application_id = n.application_id and d.slot = x.slot
  join ul.measure_qualifier q on q.tenant_id = n.tenant_id and q.measure_id = n.account_id and q.dim_id = d.dim_id
   and q.requirement = 'not_allowed' and q.tx_to is null
  join ul.member a on a.tenant_id = n.tenant_id and a.member_id = n.account_id
  where x.mid is not null
  limit 1;
  if found then
    raise exception '% does not carry %: enter it with % at its top (decision 188)', bad.acc, bad.dim, bad.dim
      using errcode = 'UL422', detail = jsonb_build_object('account', bad.acc, 'dimension', bad.dim)::text;
  end if;
  return null;
end $$;
create trigger claim_shape_check after insert on claim referencing new table as new_rows
  for each statement execute function ul.claim_shape_check();


create function ul.claim_after_insert() returns trigger language plpgsql as $$
declare bad int;
begin
  select n.origin_id into bad from new_claims n join ul.engine_origin e on e.tenant_id = n.tenant_id and e.origin_id = n.origin_id limit 1;
  if bad is not null then
    raise exception 'origin % is written only by the engine: consolidation entries are computed, and stored only in an approved snapshot', bad; end if;
  insert into ul.tb_write_log (tenant_id, tx, scenario_id, period_id, entity_id, account_id, flow_id, counterparty_id, book_id, unit_id, sensitivity, amount, n)
  select tenant_id, max(tx), scenario_id, period_id, entity_id, account_id, flow_id, coalesce(counterparty_id, 0), coalesce(book_id, 0),
         unit_id, sensitivity, sum(amount), count(*)
  from new_claims where workspace_id is null
  group by tenant_id, scenario_id, period_id, entity_id, account_id, flow_id, coalesce(counterparty_id, 0), coalesce(book_id, 0), unit_id, sensitivity;
  return null;
end $$;
create trigger claim_after_insert after insert on claim referencing new table as new_claims
  for each statement execute function ul.claim_after_insert();

create function ul.retraction_after_insert() returns trigger language plpgsql as $$
declare v_caller text := coalesce(nullif(current_setting('ul.clearance', true), ''), 'internal');
        v_scope text := current_setting('ul.entity_scope', true);
begin
  perform set_config('ul.clearance', 'restricted', true);
  perform set_config('ul.entity_scope', 'all', true);
  insert into ul.tb_write_log (tenant_id, tx, scenario_id, period_id, entity_id, account_id, flow_id, counterparty_id, book_id, unit_id, sensitivity, amount, n)
  select c.tenant_id, max(r.tx), c.scenario_id, c.period_id, c.entity_id, c.account_id, c.flow_id, coalesce(c.counterparty_id, 0),
         coalesce(c.book_id, 0), c.unit_id, c.sensitivity, -sum(c.amount), -count(*)
  from new_retractions r join ul.claim c on c.tenant_id = r.tenant_id and c.scenario_class = r.scenario_class
    and c.fiscal_year = r.fiscal_year and c.claim_id = r.claim_id
  where c.workspace_id is null
  group by c.tenant_id, c.scenario_id, c.period_id, c.entity_id, c.account_id, c.flow_id, coalesce(c.counterparty_id, 0),
           coalesce(c.book_id, 0), c.unit_id, c.sensitivity;
  perform set_config('ul.clearance', v_caller, true);
  perform set_config('ul.entity_scope', coalesce(v_scope, ''), true);
  return null;
end $$;
create trigger retraction_after_insert after insert on claim_retraction referencing new table as new_retractions
  for each statement execute function ul.retraction_after_insert();

-- Fold the log into the totals. One merger per tenant at a time; returns the log rows folded.
create function ul.tb_merge() returns int language plpgsql as $$
declare v_rows int; v_caller text := coalesce(nullif(current_setting('ul.clearance', true), ''), 'internal');
        v_scope text := current_setting('ul.entity_scope', true);
begin
  if not pg_try_advisory_xact_lock(hashtext('ul.tb_merge'), hashtext(ul.t()::text)) then return 0; end if;
  -- the merger folds every row, whatever the caller may read
  perform set_config('ul.clearance', 'restricted', true);
  perform set_config('ul.entity_scope', 'all', true);
  with d as (delete from ul.tb_write_log where tenant_id = ul.t() returning *),
  a as (select tenant_id, scenario_id, period_id, entity_id, account_id, flow_id, counterparty_id, book_id, unit_id, sensitivity,
               sum(amount) amount, sum(n) n, count(*) rows from d group by 1, 2, 3, 4, 5, 6, 7, 8, 9, 10),
  u as (insert into ul.tb_total as t (tenant_id, scenario_id, period_id, entity_id, account_id, flow_id, counterparty_id, book_id, unit_id, sensitivity, amount, n)
        select tenant_id, scenario_id, period_id, entity_id, account_id, flow_id, counterparty_id, book_id, unit_id, sensitivity, amount, n from a
        on conflict (tenant_id, scenario_id, period_id, entity_id, account_id, flow_id, counterparty_id, book_id, unit_id, sensitivity)
        do update set amount = t.amount + excluded.amount, n = t.n + excluded.n returning 1)
  select coalesce(sum(rows), 0) into v_rows from a;
  perform set_config('ul.clearance', v_caller, true);
  perform set_config('ul.entity_scope', coalesce(v_scope, ''), true);
  return v_rows;
end $$;

-- Exact TB for a scenario and period: merged totals plus the unmerged log, read in one snapshot.
create function ul.tb_read(p_scenario int, p_period int)
returns table (entity_id int, account_id int, flow_id int, counterparty_id int, book_id int, unit_id int, amount numeric)
language sql stable as $$
  select entity_id, account_id, flow_id, counterparty_id, book_id, unit_id::int, sum(amount)::numeric from (
    select entity_id, account_id, flow_id, counterparty_id, book_id, unit_id, amount from ul.tb_total
    where tenant_id = ul.t() and scenario_id = p_scenario and period_id = p_period
    union all
    select entity_id, account_id, flow_id, counterparty_id, book_id, unit_id, amount from ul.tb_write_log
    where tenant_id = ul.t() and scenario_id = p_scenario and period_id = p_period) x
  group by 1, 2, 3, 4, 5, 6 having sum(amount) <> 0 $$;

-- Rebuild the totals from the claims (the record). Used after a restore and by the test.
create function ul.tb_rebuild() returns bigint language plpgsql as $$
declare n bigint; v_caller text := coalesce(nullif(current_setting('ul.clearance', true), ''), 'internal');
        v_scope text := current_setting('ul.entity_scope', true);
begin
  perform pg_advisory_xact_lock(hashtext('ul.tb_merge'), hashtext(ul.t()::text));
  perform set_config('ul.clearance', 'restricted', true);
  perform set_config('ul.entity_scope', 'all', true);
  delete from ul.tb_write_log where tenant_id = ul.t();
  delete from ul.tb_total where tenant_id = ul.t();
  insert into ul.tb_total (tenant_id, scenario_id, period_id, entity_id, account_id, flow_id, counterparty_id, book_id, unit_id, sensitivity, amount, n)
  select c.tenant_id, c.scenario_id, c.period_id, c.entity_id, c.account_id, c.flow_id, coalesce(c.counterparty_id, 0), coalesce(c.book_id, 0),
         c.unit_id, c.sensitivity, sum(c.amount), count(*)
  from ul.claim c where c.tenant_id = ul.t() and c.workspace_id is null
    and not exists (select 1 from ul.claim_retraction x where x.tenant_id = c.tenant_id and x.scenario_class = c.scenario_class
                    and x.fiscal_year = c.fiscal_year and x.claim_id = c.claim_id)
  group by 1, 2, 3, 4, 5, 6, 7, 8, 9, 10;
  get diagnostics n = row_count;
  perform set_config('ul.clearance', v_caller, true);
  perform set_config('ul.entity_scope', coalesce(v_scope, ''), true);
  return n;
end $$;

-- -------------------------------------------------------------------------------------------
-- E. Operator diff (decision 5). Cache invalidation follows what changed in the structure the operator
-- reads, not which entity or period a posting touched.
-- -------------------------------------------------------------------------------------------
create function ul.structure_diff(p_tx_a bigint, p_tx_b bigint, p_date date)
returns table (side text, link_id bigint, semantic text, link_type_id int, from_member_id int, qualifier_member_id int,
               to_member_id int, weight numeric, props jsonb)
language sql stable as $$
  with a as (select * from ul.links_at(p_date, p_tx_a)), b as (select * from ul.links_at(p_date, p_tx_b)),
  ka as (select link_type_id, from_member_id, qualifier_member_id, to_member_id, weight, props from a),
  kb as (select link_type_id, from_member_id, qualifier_member_id, to_member_id, weight, props from b),
  gone as (select * from ka except select * from kb), came as (select * from kb except select * from ka)
  select 'removed', (select min(a.link_id) from a where a.link_type_id = g.link_type_id and a.from_member_id is not distinct from g.from_member_id
                     and a.to_member_id is not distinct from g.to_member_id), t.semantic, g.*
  from gone g join ul.link_type t on t.tenant_id = ul.t() and t.link_type_id = g.link_type_id
  union all
  select 'added', (select min(b.link_id) from b where b.link_type_id = g.link_type_id and b.from_member_id is not distinct from g.from_member_id
                   and b.to_member_id is not distinct from g.to_member_id), t.semantic, g.*
  from came g join ul.link_type t on t.tenant_id = ul.t() and t.link_type_id = g.link_type_id $$;

-- Consolidation nodes whose figures can change between two transaction views: entities on a changed
-- ownership, entity-hierarchy or counterparty-equivalence link, and every ancestor of them in either view.
create function ul.operator_affected(p_app int, p_tx_a bigint, p_tx_b bigint, p_date date)
returns table (member_id int) language sql stable as $$
  with recursive d as (select * from ul.structure_diff(p_tx_a, p_tx_b, p_date)),
  et as (select link_type_id from ul.link_type t join ul.dim fd on fd.tenant_id = t.tenant_id and fd.dim_id = t.from_dim_id
         where t.tenant_id = ul.t() and t.application_id = p_app and t.semantic = 'hierarchy' and fd.role = 'entity'),
  seed as (select from_member_id m from d where semantic = 'ownership'
           union select to_member_id from d where semantic = 'ownership'
           union select from_member_id from d where link_type_id in (select link_type_id from et)
           union select to_member_id from d where link_type_id in (select link_type_id from et)
           union select to_member_id from d d2 join ul.member m on m.tenant_id = ul.t() and m.member_id = d2.to_member_id
                 join ul.dim dm on dm.tenant_id = m.tenant_id and dm.dim_id = m.dim_id
           where d2.semantic = 'equivalence' and dm.role = 'entity'),
  par as (select from_member_id c, to_member_id p from ul.links_at(p_date, p_tx_a) where link_type_id in (select link_type_id from et)
          union select from_member_id, to_member_id from ul.links_at(p_date, p_tx_b) where link_type_id in (select link_type_id from et)),
  up as (select m from seed where m is not null union select par.p from up join par on par.c = up.m)
  select m from up $$;

-- Drop the cached cells the change can reach. Returns the rows dropped. This only saves space: since decision 112 a
-- calculated read is kept fresh by ul.calc_inputs_changed_after, not by dropping rows here.
create function ul.cache_invalidate(p_app int, p_tx_a bigint, p_tx_b bigint, p_date date) returns bigint language plpgsql as $$
declare n bigint;
begin
  delete from ul_cache.calc_cache c
  where c.tenant_id = ul.t() and c.as_of_tx < p_tx_b
    and c.entity_id in (select member_id from ul.operator_affected(p_app, p_tx_a, p_tx_b, p_date));
  get diagnostics n = row_count;
  return n;
end $$;

-- -------------------------------------------------------------------------------------------
-- F. Scoped preview fingerprint (fixes the tenant-wide staleness). A preview goes out of date only when
-- something it read changes: the staged links, current links on the members it touches, claims that
-- carry a touched member in any member column, retractions of those, and the touched members' lifecycle.
-- -------------------------------------------------------------------------------------------
create or replace function ul.cs_fingerprint(p_cs uuid) returns bytea language plpgsql stable as $$
declare tm int[]; staged text; lk bigint; cl bigint; rt bigint; ms bigint;
begin
  select array_agg(distinct member_id) into tm from ul.cs_touched(p_cs);
  tm := coalesce(tm, '{}');
  select string_agg(concat_ws(',', l.cs_op, l.link_type_id, l.from_member_id, l.qualifier_member_id, l.to_member_id,
                              l.to_principal_id, l.weight, l.props::text, l.valid::text, l.ends_link_id), ';' order by l.link_id)
    into staged from ul.link l where l.tenant_id = ul.t() and l.change_set_id = p_cs;
  select max(greatest(l.tx_from, coalesce(l.tx_to, 0))) into lk from ul.link l
  where l.tenant_id = ul.t() and l.change_set_id is null
    and (l.from_member_id = any (tm) or l.to_member_id = any (tm) or l.qualifier_member_id = any (tm));
  select max(c.tx) into cl from ul.claim c
  where c.tenant_id = ul.t() and (c.entity_id = any (tm) or c.account_id = any (tm) or c.counterparty_id = any (tm)
        or c.flow_id = any (tm) or c.d1 = any (tm) or c.d2 = any (tm) or c.d3 = any (tm) or c.d4 = any (tm)
        or c.d5 = any (tm) or c.d6 = any (tm) or c.d7 = any (tm) or c.d8 = any (tm) or c.d9 = any (tm) or c.d10 = any (tm));
  select max(r.tx) into rt from ul.claim_retraction r join ul.claim c on c.tenant_id = r.tenant_id
    and c.scenario_class = r.scenario_class and c.fiscal_year = r.fiscal_year and c.claim_id = r.claim_id
  where r.tenant_id = ul.t() and (c.entity_id = any (tm) or c.account_id = any (tm) or c.counterparty_id = any (tm)
        or c.d1 = any (tm) or c.d2 = any (tm) or c.d3 = any (tm) or c.d4 = any (tm) or c.d5 = any (tm) or c.d6 = any (tm)
        or c.d7 = any (tm) or c.d8 = any (tm) or c.d9 = any (tm) or c.d10 = any (tm));
  select max(tx_from) into ms from ul.member_state where tenant_id = ul.t() and member_id = any (tm);
  return sha256(convert_to(concat_ws('|', staged, lk, cl, rt, ms), 'utf8'));
end $$;

-- -------------------------------------------------------------------------------------------
-- H. Structure stamp (decision 1). A snapshot is stamped with hashes of the structure and the rates it was
-- built on, computed from as_of_tx when the snapshot row is written, so a replay can prove it used them.
-- -------------------------------------------------------------------------------------------
create function ul.structure_hash(p_app int, p_tx bigint) returns bytea language sql stable as $$
  select sha256(convert_to(coalesce(string_agg(concat_ws(',', l.link_id, l.link_type_id, l.from_member_id, l.from_definition_id,
           l.qualifier_member_id, l.to_member_id, l.to_principal_id, l.to_definition_id, l.weight, l.props::text, l.valid::text),
           ';' order by l.link_id), ''), 'utf8'))
  from ul.link l join ul.link_type t on t.tenant_id = l.tenant_id and t.link_type_id = l.link_type_id
  where l.tenant_id = ul.t() and t.application_id = p_app and l.change_set_id is null and l.tx @> p_tx $$;
create function ul.rates_hash(p_tx bigint) returns bytea language sql stable as $$
  select sha256(convert_to(coalesce(string_agg(concat_ws(',', rate_scenario_id, from_unit_id, to_unit_id, period_id, rate_type, value),
           ';' order by rate_scenario_id, from_unit_id, to_unit_id, period_id, rate_type), ''), 'utf8'))
  from ul.rate where tenant_id = ul.t() and tx @> p_tx $$;

alter table snapshot add column structure_hash bytea, add column rates_hash bytea;
create function ul.snapshot_stamp() returns trigger language plpgsql as $$
begin
  new.structure_hash := ul.structure_hash(new.application_id, new.as_of_tx);
  new.rates_hash := ul.rates_hash(new.as_of_tx);
  return new;
end $$;
create trigger snapshot_stamp before insert on snapshot for each row execute function ul.snapshot_stamp();
create function ul.snapshot_stamp_ok(p_snapshot uuid) returns bool language sql stable as $$
  select s.structure_hash = ul.structure_hash(s.application_id, s.as_of_tx) and s.rates_hash = ul.rates_hash(s.as_of_tx)
  from ul.snapshot s where s.tenant_id = ul.t() and s.snapshot_id = p_snapshot $$;

-- -------------------------------------------------------------------------------------------
-- J. What the AI layer reads (decision 8: the graph holds meaning, never numbers). All in Postgres.
-- -------------------------------------------------------------------------------------------
create view v_graph_node with (security_invoker = true) as
select m.tenant_id, 'member' as node_kind, m.member_id::text as node_id, d.code as dim, m.code, d.application_id
from member m join dim d on d.tenant_id = m.tenant_id and d.dim_id = m.dim_id
union all
select tenant_id, 'principal', principal_id::text, kind, display_name, null from principal
union all
select tenant_id, 'definition', definition_id::text, kind, code, null from definition;

create view v_graph_edge with (security_invoker = true) as
select l.tenant_id, l.link_id, t.semantic, t.code as link_type, t.application_id,
       coalesce(l.from_member_id::text, l.from_definition_id::text) as from_node,
       case when l.from_member_id is not null then 'member' else 'definition' end as from_kind,
       coalesce(l.to_member_id::text, l.to_principal_id::text, l.to_definition_id::text) as to_node,
       case when l.to_member_id is not null then 'member' when l.to_principal_id is not null then 'principal' else 'definition' end as to_kind,
       l.qualifier_member_id, l.weight, l.valid
from link l join link_type t on t.tenant_id = l.tenant_id and t.link_type_id = l.link_type_id
where l.change_set_id is null and l.tx_to is null;

-- Where the close needs work, read from structure alone: per entity, whether its figures are translated
-- (and so carry CTA), how it is consolidated, whether NCI arises, whether an equity pickup is needed, and
-- whether an ownership change in the year still lacks its frozen record.
create function ul.consolidation_requirements(p_app int, p_date date)
returns table (entity_id int, investor_id int, method text, share numeric, translation_needed bool, cta_at_entity bool,
               nci bool, equity_pickup bool, record_needed text)
language sql stable as $$
  with own as (select * from ul.ownership_at(p_date) where method <> 'none'),
  rep as (select u.code from ul.application a join ul.unit u on u.tenant_id = a.tenant_id and u.unit_id = a.reporting_unit_id
          where a.tenant_id = ul.t() and a.application_id = p_app),
  cur as (select ma.member_id, ma.value #>> '{}' code from ul.member_attr ma
          join ul.attr_definition ad on ad.tenant_id = ma.tenant_id and ad.attr_id = ma.attr_id and ad.code = 'currency'
          where ma.tenant_id = ul.t() and ma.tx_to is null),
  yr as (select p.starts from ul.period p where p.tenant_id = ul.t() and p.grain = 'period' and p_date between p.starts and p.ends),
  fy as (select min(p.starts) s from ul.period p, yr where p.tenant_id = ul.t() and p.grain = 'period'
           and p.fiscal_year = (select fiscal_year from ul.period q where q.tenant_id = ul.t() and q.grain = 'period' and p_date between q.starts and q.ends)),
  chg as (select o.entity_id, o.investor_id, lower(l.valid) d,
                 case when coalesce(l.props->>'method','full') = 'full' and coalesce(pv.props->>'method','none') <> 'full' then 'acquisition'
                      when coalesce(l.props->>'method','full') = 'full' and pv.weight <> l.weight then 'equity_transaction'
                      when coalesce(l.props->>'method','full') <> 'full' and coalesce(pv.props->>'method','none') = 'full' then 'loss_of_control'
                 end kind
          from own o join ul.link l on l.tenant_id = ul.t() and l.link_id = o.link_id
          left join lateral (select x.props, x.weight from ul.link x where x.tenant_id = l.tenant_id and x.link_type_id = l.link_type_id
                             and x.from_member_id = l.from_member_id and x.to_member_id = l.to_member_id and x.change_set_id is null
                             and x.tx_to is null and upper(x.valid) = lower(l.valid) limit 1) pv on true
          where lower(l.valid) >= (select s from fy))
  select o.entity_id, o.investor_id, o.method, o.share,
         c.code is distinct from (select code from rep), c.code is distinct from (select code from rep),
         o.method = 'full' and o.share < 1, o.method = 'equity',
         (select ch.kind from chg ch where ch.entity_id = o.entity_id and ch.investor_id = o.investor_id and ch.kind is not null
            and not exists (select 1 from ul.consolidation_record r where r.tenant_id = ul.t() and r.entity_id = ch.entity_id
                            and r.investor_id = ch.investor_id and r.effective = ch.d and r.status = 'frozen'))
  from own o left join cur c on c.member_id = o.entity_id $$;

-- Where each intercompany pair is eliminated: the lowest common parent of the two entities in the entity
-- hierarchy, for every pair that trades in the period.
create function ul.ic_elimination_points(p_app int, p_scenario int, p_period int)
returns table (entity_id int, partner_id int, kind text, amount numeric, eliminated_at int)
language plpgsql volatile as $$
declare v_caller text := coalesce(nullif(current_setting('ul.clearance', true), ''), 'internal');
        v_scope text := current_setting('ul.entity_scope', true); pend date;
begin
  select ends into pend from ul.period where tenant_id = ul.t() and period_id = p_period;
  perform set_config('ul.clearance', 'restricted', true);
  perform set_config('ul.entity_scope', 'all', true);
  return query
  with recursive et as (select t.link_type_id from ul.link_type t join ul.dim fd on fd.tenant_id = t.tenant_id and fd.dim_id = t.from_dim_id
                        where t.tenant_id = ul.t() and t.application_id = p_app and t.semantic = 'hierarchy' and fd.role = 'entity'),
  par as materialized (select from_member_id c, to_member_id p from ul.links_at(pend) where link_type_id in (select link_type_id from et)),
  cpe as (select l.from_member_id cp, l.to_member_id ent from ul.links_at(pend) l
          join ul.link_type t on t.tenant_id = ul.t() and t.link_type_id = l.link_type_id where t.semantic = 'equivalence'),
  pairs as (select c.entity_id e, x.ent q,
                   case when a.consol_role like 'ic_dividend%' then 'dividend'
                        when a.statement_class in ('revenue','expense') then 'pl' else 'bs' end k, sum(c.amount) v
            from ul.claim c join ul.account_class a on a.tenant_id = c.tenant_id and a.account_id = c.account_id and a.tx_to is null
            join cpe x on x.cp = c.counterparty_id
            where c.tenant_id = ul.t() and c.scenario_id = p_scenario and c.period_id = p_period and c.workspace_id is null
              and a.consol_role like 'ic_%' and a.consol_role not like 'ic_diff%'
            group by 1, 2, 3),
  anc as (select e as base, e as node, 0 as depth from (select e from pairs union select q from pairs) b
          union all select anc.base, par.p, anc.depth + 1 from anc join par on par.c = anc.node where anc.depth < 64)
  select p.e, p.q, p.k, p.v,
         (select a1.node from anc a1 join anc a2 on a2.base = p.q and a2.node = a1.node where a1.base = p.e order by a1.depth limit 1)
  from pairs p;
  perform set_config('ul.clearance', v_caller, true);
  perform set_config('ul.entity_scope', coalesce(v_scope, ''), true);
end $$;

-- Where actuals land against the plan, for any pair of dimensions (decision 44; one dimension is the same read with
-- p_b null). A dimension is a booked column of the claim (entity_id, account_id, counterparty_id, d1..d10) read through
-- either a hierarchy ({"column": "d1", "tree": "cc_rollup"}: its levels are depths from the root) or a chain of mapping
-- links ({"column": "d1", "path": ["cc_function"]}: level 0 is the booked member, level i is i hops along the path).
-- Each level gets a grain: larger is finer (a tree's depth; a path's hops left). For every pair of levels: how many
-- (node, node) pairs carry actuals, how many are material (1% or more of the actuals by default), the share of the
-- actuals they hold, how many hold plan (plan booked at or below them, mapped the same way) and how many hold both.
-- actuals_without_plan_above counts booked actual pairs with no plan booked on the pair itself or on any pair above it
-- (a process gap; the same number on every row). The suggested pair is a heuristic: the finest pair where at least 80%
-- of the pairs that carry actuals are material (planning below it is mostly noise).
create function ul.plan_grain(p_app int, p_a jsonb, p_b jsonb, p_actual int, p_plan int, p_period int, p_material numeric default 0.01)
returns table (level_a int, level_b int, grain_a int, grain_b int, pairs_with_actuals int, material_pairs int, actual_share numeric,
               pairs_with_plan int, pairs_with_both int, actuals_without_plan_above int, suggested bool)
language plpgsql volatile as $$
declare v_caller text := coalesce(nullif(current_setting('ul.clearance', true), ''), 'internal');
        v_scope text := current_setting('ul.entity_scope', true); pend date; spec jsonb; col text; n int := 0; hop text; i int;
        cols text[] := '{}';
begin
  select ends into pend from ul.period where tenant_id = ul.t() and period_id = p_period;
  drop table if exists pg_temp.plan_grain_map;
  create temp table plan_grain_map (d int, m int, lvl int, g int, node int) on commit drop;
  perform set_config('ul.clearance', 'restricted', true);
  perform set_config('ul.entity_scope', 'all', true);
  foreach spec in array array_remove(array[p_a, p_b], null) loop
    n := n + 1;
    col := spec->>'column';
    if col is null or col !~ '^(d([1-9]|10)|entity_id|account_id|counterparty_id)$' then
      raise exception 'a dimension is a claim column (entity_id, account_id, counterparty_id, d1..d10), not %', coalesce(col, 'none'); end if;
    cols := cols || col;
    if spec ? 'tree' then
      -- every member of the tree at its depth, mapped to each ancestor (level = the ancestor's depth)
      insert into plan_grain_map
      with recursive par as materialized (select from_member_id c, to_member_id p from ul.links_at(pend) where link_type_id = ul.lt(p_app, spec->>'tree')),
        roots as (select distinct p from par where p not in (select c from par)),
        lvl as (select p m, 0 l from roots union all select par.c, lvl.l + 1 from lvl join par on par.p = lvl.m where lvl.l < 64),
        up as (select m base, m node, l from lvl union all select up.base, par.p, up.l from up join par on par.c = up.node)
      select n, up.base, d.l, d.l, up.node from up join lvl d on d.m = up.node;
    elsif spec ? 'path' then
      -- level 0 the booked member; level i its image after i mapping hops (members with no link at a hop drop out)
      insert into plan_grain_map select n, m, 0, jsonb_array_length(spec->'path'), m
        from (select distinct nullif(to_jsonb(c)->>col, '')::int m from ul.claim c where c.tenant_id = ul.t()
              and c.scenario_id in (p_actual, p_plan) and c.period_id = p_period and c.workspace_id is null) x where m is not null;
      i := 0;
      for hop in select jsonb_array_elements_text(spec->'path') loop
        i := i + 1;
        insert into plan_grain_map select n, g.m, i, jsonb_array_length(spec->'path') - i, l.to_member_id
          from plan_grain_map g join ul.links_at(pend) l on l.link_type_id = ul.lt(p_app, hop) and l.from_member_id = g.node
          where g.d = n and g.lvl = i - 1;
      end loop;
    else
      raise exception 'a dimension reads a tree or a path';
    end if;
  end loop;
  if n = 1 then       -- one dimension: the second is a single node at level 0
    insert into plan_grain_map select 2, 0, 0, 0, 0;
    cols := cols || 'null'::text;
  end if;
  return query execute format($q$
  with cl as (select %1$s::int a, coalesce(%2$s::int, 0) b, scenario_id s, sum(abs(amount)) v from ul.claim
              where tenant_id = ul.t() and scenario_id in ($1, $2) and period_id = $3 and workspace_id is null
                and %1$s is not null and (%2$s is not null or %2$L = 'null') group by 1, 2, 3),
       act as (select a, b, v from cl where s = $1), pln as (select distinct a, b from cl where s = $2),
       tot as (select sum(v) t from act),
       ma as (select * from plan_grain_map where d = 1), mb as (select * from plan_grain_map where d = 2),
       lv as (select distinct x.lvl la, x.g ga, y.lvl lb, y.g gb from ma x cross join mb y),
       pa as (select x.lvl la, y.lvl lb, x.node na, y.node nb, sum(a.v) v from act a join ma x on x.m = a.a join mb y on y.m = a.b group by 1, 2, 3, 4),
       pp as (select distinct x.lvl la, y.lvl lb, x.node na, y.node nb from pln p join ma x on x.m = p.a join mb y on y.m = p.b),
       per as (select lv.la, lv.lb, lv.ga, lv.gb,
                      (select count(*) from pa where pa.la = lv.la and pa.lb = lv.lb and pa.v > 0) n,
                      (select count(*) from pa where pa.la = lv.la and pa.lb = lv.lb and pa.v >= $4 * (select t from tot)) mat,
                      (select coalesce(sum(pa.v), 0) from pa where pa.la = lv.la and pa.lb = lv.lb) / nullif((select t from tot), 0) sh,
                      (select count(*) from pp where pp.la = lv.la and pp.lb = lv.lb) np,
                      (select count(*) from pa join pp using (la, lb, na, nb) where pa.la = lv.la and pa.lb = lv.lb) nboth
               from lv),
       -- a booked actual pair is covered when a plan is booked on a pair (p, q) with p at or above it in the first
       -- dimension and q at or above it in the second
       gap as (select count(*) g from act a where not exists (
                 select 1 from pln p join ma x on x.m = a.a and x.node = p.a join mb y on y.m = a.b and y.node = p.b)),
       best as (select ga, gb from per where n > 0 and mat >= 0.8 * n order by ga + gb desc, ga desc limit 1)
  select per.la, per.lb, per.ga, per.gb, per.n::int, per.mat::int, ul.round_half_even(per.sh, 4), per.np::int, per.nboth::int, (select g from gap)::int,
         coalesce((per.ga, per.gb) = (select ga, gb from best), false)
  from per order by per.ga, per.gb $q$, cols[1], cols[2]) using p_actual, p_plan, p_period, p_material;
  perform set_config('ul.clearance', v_caller, true);
  perform set_config('ul.entity_scope', coalesce(v_scope, ''), true);
end $$;

-- The one-dimension read (decision 44 kept its columns): plan_grain with a single dimension.
create function ul.actuals_grain(p_app int, p_hier_type text, p_slot text, p_actual int, p_plan int, p_period int)
returns table (level int, nodes_with_actuals int, material_nodes int, actual_share numeric, nodes_with_plan int,
               actuals_without_plan_above int, suggested bool)
language sql volatile as $$
  select level_a, pairs_with_actuals, material_pairs, actual_share, pairs_with_plan, actuals_without_plan_above, suggested
  from ul.plan_grain(p_app, jsonb_build_object('column', p_slot, 'tree', p_hier_type), null, p_actual, p_plan, p_period) $$;

-- -------------------------------------------------------------------------------------------
-- K. Security on the new tables. Tenant isolation comes from the event trigger in v2 (every new table
-- with tenant_id). Totals and records carry an entity, so they get the same entity scope as claims.
-- -------------------------------------------------------------------------------------------
create policy tb_total_entity_scope on tb_total as restrictive using (
  case when current_setting('ul.entity_scope', true) = 'all' then true
       else entity_id = any (coalesce(nullif(current_setting('ul.entity_scope', true), '')::int[], '{}'::int[])) end);
create policy tb_write_log_entity_scope on tb_write_log as restrictive using (
  case when current_setting('ul.entity_scope', true) = 'all' then true
       else entity_id = any (coalesce(nullif(current_setting('ul.entity_scope', true), '')::int[], '{}'::int[])) end)
  with check (true);
-- a reader sees a total only for the claims they are cleared to read (same rule as claim_sensitivity)
create policy tb_total_sensitivity on tb_total as restrictive using (ul.cleared(sensitivity)) with check (true);
create policy tb_write_log_sensitivity on tb_write_log as restrictive using (ul.cleared(sensitivity)) with check (true);
create policy consolidation_record_entity_scope on consolidation_record as restrictive using (
  case when current_setting('ul.entity_scope', true) = 'all' then true
       else entity_id = any (coalesce(nullif(current_setting('ul.entity_scope', true), '')::int[], '{}'::int[])) end)
  with check (true);

-- -------------------------------------------------------------------------------------------
-- L. AI layer guards (platform-v3.md decisions 23-26 and 28). The exact parts are computed by the engine
-- (ulp.engine.Engine.explain, consolidation_journals; ulp.ai for the Essbase builder); model-written text
-- and agent proposals reach the record only through these checks.
-- -------------------------------------------------------------------------------------------

-- A person's clearance (platform-v3.md decision 30): the highest sensitivity they may read. The app sets the
-- session's ul.clearance from it; an explanation written for a person is checked against it (narrative_graph_check).
alter table principal add column clearance text not null default 'internal'
  check (clearance in ('none','internal','personal','restricted'));
drop trigger principal_guard on principal;
create trigger principal_guard before update or delete on principal
  for each row execute function ul.only_columns('display_name', 'active', 'clearance');

-- Booking issues at claim grain (platform-v3.md decision 29). A claim that books a pair no link declares (the
-- declared-vs-observed check of every link type with an observed spec: T&E or pay of a position on a CC it is not
-- assigned to, a CC's cost in an entity that is not its home) is a booking issue, judged against the links in
-- force at the end of the claim's own period. The explanation of a movement reads them as its booking step.
-- Each claim goes to one issue, the least sensitive failed check the caller is cleared for (then by link type
-- code): an uncleared caller never sees a position pair, and no claim is counted twice. Like the other claim
-- aggregates it reads every claim and returns totals only at grains the caller is cleared for. p_slot adds one
-- booked slot to the grain (refused when its dimension is more sensitive than the caller); p_from limits the
-- periods to those ending on or after it.
create function ul.claim_booking(p_app int, p_scenario int, p_through date, p_books int[] default null,
                                 p_slot text default null, p_from date default null, p_accounts int[] default null)
returns table (link_type text, from_member int, booked_to int, declared_to int[], slot_member int,
               entity_id int, account_id int, flow_id int, counterparty_id int, unit_id int, period_id int, amount numeric)
language plpgsql volatile as $$
declare v_caller text := coalesce(nullif(current_setting('ul.clearance', true), ''), 'internal');
        t ul.link_type; sens text; v_sens text; pe record;
begin
  if p_slot is not null and p_slot !~ '^d([1-9]|10)$' then raise exception 'slot must be d1..d10'; end if;
  if p_slot is not null then
    select max(d.sensitivity) into v_sens from ul.dim d
     where d.tenant_id = ul.t() and d.application_id = p_app and d.slot = substr(p_slot, 2)::int
       and ul.sensitivity_rank(d.sensitivity) > ul.sensitivity_rank(v_caller);
    if v_sens is not null then raise exception 'slot % is % data; this caller may read it only in aggregate', p_slot, v_sens; end if;
  end if;
  perform set_config('ul.clearance', 'restricted', true);
  create temp table if not exists _bk (claim_id bigint, scenario_class text, fiscal_year smallint, rnk int, code text,
                                       lt int, f int, b int, period_id int) on commit drop;
  truncate _bk;
  for t in select * from ul.link_type x where x.tenant_id = ul.t() and x.application_id = p_app and x.observed is not null order by x.code loop
    select coalesce(max(d.sensitivity) filter (where d.sensitivity = 'restricted'), max(d.sensitivity) filter (where d.sensitivity = 'personal'), 'none')
      into sens from ul.dim d where d.tenant_id = ul.t() and d.application_id = p_app
       and d.slot in (case when t.observed->>'from' ~ '^d\d$' then substr(t.observed->>'from', 2)::int end,
                      case when t.observed->>'to' ~ '^d\d$' then substr(t.observed->>'to', 2)::int end);
    sens := ul.greatest_sensitivity(sens, t.sensitivity);
    continue when ul.sensitivity_rank(sens) > ul.sensitivity_rank(v_caller);
    execute format($q$
      insert into _bk
      select c.claim_id, c.scenario_class, c.fiscal_year, ul.sensitivity_rank($8), $9, $2, c.%I, c.%I, c.period_id
      from ul.claim c join ul.period p on p.tenant_id = c.tenant_id and p.period_id = c.period_id
      join ul.account_class a on a.tenant_id = c.tenant_id and a.account_id = c.account_id and a.tx_to is null
      where c.tenant_id = $1 and c.application_id = $3 and c.scenario_id = $4 and c.workspace_id is null
        and p.starts <= $5 and ($10::date is null or p.ends >= $10) and a.statement_class <> 'statistical'
        and ($11::int[] is null or c.account_id = any ($11))
        and ($7::int[] is null or coalesce(c.book_id, -1) = any ($7))
        and c.%I is not null and c.%I is not null
        and ($6::text[] is null or a.statement_class = any ($6::text[]))
        and not exists (select 1 from ul.claim_retraction r where r.tenant_id = c.tenant_id and r.scenario_class = c.scenario_class
                        and r.fiscal_year = c.fiscal_year and r.claim_id = c.claim_id)
        and not exists (select 1 from ul.link l where l.tenant_id = $1 and l.link_type_id = $2 and l.from_member_id = c.%I
                        and l.to_member_id = c.%I and l.change_set_id is null and l.tx_to is null and l.valid @> p.ends)$q$,
      t.observed->>'from', t.observed->>'to', t.observed->>'from', t.observed->>'to', t.observed->>'from', t.observed->>'to')
    using ul.t(), t.link_type_id, p_app, p_scenario, p_through,
          case when t.observed ? 'statement_class' then array(select jsonb_array_elements_text(t.observed->'statement_class')) end,
          p_books, sens, t.code, p_from, p_accounts;
    if t.observed ? 'via' then          -- a pair the declared route reaches is declared
      for pe in select distinct k.period_id, p.ends from _bk k join ul.period p on p.tenant_id = ul.t() and p.period_id = k.period_id
                where k.lt = t.link_type_id loop
        delete from _bk k using ul.path_map(p_app, array(select jsonb_array_elements_text(t.observed->'via')), pe.ends) pm
         where k.lt = t.link_type_id and k.period_id = pe.period_id and pm.start_id = k.f and pm.end_id = k.b;
      end loop;
    end if;
  end loop;
  return query
    with one as (select distinct on (k.claim_id, k.scenario_class, k.fiscal_year) k.*
                 from _bk k order by k.claim_id, k.scenario_class, k.fiscal_year, k.rnk, k.code)
    select o.code, o.f, o.b,
           (select array_agg(l.to_member_id order by l.to_member_id) from ul.link l join ul.period p2
              on p2.tenant_id = ul.t() and p2.period_id = o.period_id
            where l.tenant_id = ul.t() and l.link_type_id = o.lt and l.from_member_id = o.f and l.change_set_id is null
              and l.tx_to is null and l.valid @> p2.ends),
           case p_slot when 'd1' then c.d1 when 'd2' then c.d2 when 'd3' then c.d3 when 'd4' then c.d4 when 'd5' then c.d5
                       when 'd6' then c.d6 when 'd7' then c.d7 when 'd8' then c.d8 when 'd9' then c.d9 when 'd10' then c.d10 end,
           c.entity_id, c.account_id, c.flow_id, coalesce(c.counterparty_id, 0), c.unit_id::int, c.period_id, sum(c.amount)::numeric
    from one o join ul.claim c on c.tenant_id = ul.t() and c.claim_id = o.claim_id and c.scenario_class = o.scenario_class
                               and c.fiscal_year = o.fiscal_year
    group by 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11
    having sum(c.amount) <> 0;
  perform set_config('ul.clearance', v_caller, true);
end $$;
grant execute on function ul.claim_booking(int, int, date, int[], text, date, int[]) to app;

-- A variance narrative may state a number only by citing a line of its attribution table, and must agree with it.
-- table: {total, from_value, to_value, scale, rounding, steps: [{id, amount}], lines: [{id, step, amount}]},
-- amounts in minor units in the account's natural sign. Citations: [L3] a line, [volume] a step, [T] the total.
-- A figure is followed by its citation. Money figures (a currency sign, a k/m/bn suffix, decimals, separators or
-- 100 and over; plain years 1900-2100, small counts and digits inside a code such as POS_000123 excepted) must be
-- within half a unit of their last digit of the cited amount; a % figure is the cited amount as a share of the
-- total. A sign, or a direction word in the same clause (rose, fell, up, down ...), must match the cited amount's
-- sign. A step carrying a quarter or more of the movement must be cited. The table itself must add up: lines +
-- rounding = total = to - from, each step = its lines.
create function ul.narrative_check(p_table jsonb, p_text text)
returns table (code text, detail text) language plpgsql immutable as $$
declare
  tok text[]; t text; v_total numeric; v_scale int; amt jsonb; dir int := 0; pend text; pend_dir int;
  num numeric; mult numeric; dec int; neg bool; pct bool; money bool; cited numeric; tol numeric; shown numeric;
  cites text[] := '{}'; ids text[]; s jsonb; v_abs numeric;
begin
  v_total := (p_table->>'total')::numeric; v_scale := coalesce((p_table->>'scale')::int, 2);
  -- 1. the table adds up
  if v_total is distinct from (p_table->>'to_value')::numeric - (p_table->>'from_value')::numeric then
    code := 'table_total'; detail := 'total is not to_value - from_value'; return next; end if;
  if v_total is distinct from coalesce((select sum((l->>'amount')::numeric) from jsonb_array_elements(p_table->'lines') l), 0)
                              + coalesce((p_table->>'rounding')::numeric, 0) then
    code := 'table_lines'; detail := 'lines and rounding do not add up to the total'; return next; end if;
  for s in select * from jsonb_array_elements(p_table->'steps') loop
    if (s->>'amount')::numeric is distinct from coalesce((select sum((l->>'amount')::numeric) from jsonb_array_elements(p_table->'lines') l
                                                          where l->>'step' = s->>'id'), 0) then
      code := 'table_step'; detail := 'step ' || (s->>'id') || ' is not the sum of its lines'; return next; end if;
  end loop;
  if abs(coalesce((p_table->>'rounding')::numeric, 0)) > jsonb_array_length(p_table->'lines') + 1 then
    code := 'table_rounding'; detail := 'rounding line larger than the lines can explain'; return next; end if;
  select array_agg(x) into ids from (select l->>'id' x from jsonb_array_elements(p_table->'lines') l
                                     union all select s2->>'id' from jsonb_array_elements(p_table->'steps') s2
                                     union all select 'T') q;
  -- 2. the text, token by token: citations, figures, direction words, clause breaks
  for tok in select regexp_matches(p_text,
      '(\[[A-Za-z_0-9]+\])|((?<![A-Za-z_0-9])[-+−(]?\s*[$€£]?\s*\d(?:[\d,]*\d)?(?:\.\d+)?\s*(?:%|bn\M|billion\M|million\M|thousand\M|[kKmMbB]\M)?\)?)'
      || '|\m(increased|increases|increase|rose|rises|rise|risen|up|higher|grew|grows|grow|added|adds|gained|gain|improved|'
      || 'decreased|decreases|decrease|fell|falls|fall|down|lower|reduced|reduces|reduce|declined|declines|decline|dropped|drops|cut|cost)\M'
      || '|([.;:]\s|[.;:]$|\m(but|while|and|whereas|offset|partly)\M)', 'gi') loop
    if tok[1] is not null then                                   -- a citation
      t := substr(tok[1], 2, length(tok[1]) - 2);
      if not t = any (ids) then code := 'unknown_citation'; detail := tok[1] || ' is not a line of the table'; return next; end if;
      cites := cites || t;
      if pend is not null and t = any (ids) then
        cited := case when t = 'T' then v_total
                      when exists (select 1 from jsonb_array_elements(p_table->'lines') l where l->>'id' = t)
                        then (select (l->>'amount')::numeric from jsonb_array_elements(p_table->'lines') l where l->>'id' = t)
                      else (select (s2->>'amount')::numeric from jsonb_array_elements(p_table->'steps') s2 where s2->>'id' = t) end;
        if pct then
          if v_total = 0 then code := 'percent_of_zero'; detail := pend || ' ' || tok[1]; return next;
          else shown := cited * 100 / v_total;
            if abs(abs(shown) - num) > 0.5 * power(10, -dec) then
              code := 'figure_mismatch'; detail := pend || ' ' || tok[1] || ' is ' || ul.round_half_even(shown, 2) || '% of the total'; return next; end if; end if;
        else
          tol := 0.5 * power(10, -dec) * mult * power(10, v_scale);
          if abs(abs(cited) - num * mult * power(10, v_scale)) > greatest(tol, 0.5) then
            code := 'figure_mismatch'; detail := pend || ' ' || tok[1] || ' is ' || cited || ' minor units'; return next; end if;
        end if;
        if (neg and cited > 0) or (pend_dir = 1 and cited < 0) or (pend_dir = -1 and cited > 0) then
          code := 'sign_mismatch'; detail := pend || ' ' || tok[1] || ' has the other sign'; return next; end if;
      end if;
      pend := null; dir := 0;
    elsif tok[2] is not null then                                -- a figure
      if pend is not null and money then code := 'uncited_figure'; detail := pend; return next; end if;
      t := btrim(tok[2]);
      neg := t ~ '^[-−]' or t ~ '^\(.*\)$';
      pct := t ~ '%';
      dec := coalesce(length(substring(t from '\.(\d+)')), 0);
      mult := case when t ~* '(bn|billion|b)\)?$' then 1e9 when t ~* '(million|m)\)?$' then 1e6
                   when t ~* '(thousand|k)\)?$' then 1e3 else 1 end;
      num := regexp_replace(substring(t from '\d(?:[\d,]*\d)?(?:\.\d+)?'), ',', '', 'g')::numeric;
      money := t ~ '[$€£,%]' or mult > 1 or dec > 0 or (num >= 100 and not (num between 1900 and 2100 and t ~ '^\(?\d{4}\)?$'));
      pend := case when money then t end; pend_dir := dir;
      if not money then pend := null; end if;
    elsif tok[3] is not null then                                -- a direction word
      dir := case when lower(tok[3]) ~ '^(decrease|fell|fall|down|lower|reduc|declin|drop|cut|cost)' then -1 else 1 end;
    else                                                         -- a clause break
      if pend is not null then code := 'uncited_figure'; detail := pend; return next; pend := null; end if;
      dir := 0;
    end if;
  end loop;
  if pend is not null then code := 'uncited_figure'; detail := pend; return next; end if;
  -- 3. every step carrying a quarter of the movement is cited, by itself or by one of its lines
  select sum(abs((s2->>'amount')::numeric)) into v_abs from jsonb_array_elements(p_table->'steps') s2;
  for s in select * from jsonb_array_elements(p_table->'steps') loop
    if v_abs > 0 and abs((s->>'amount')::numeric) >= 0.25 * v_abs
       and not (s->>'id' = any (cites))
       and not exists (select 1 from jsonb_array_elements(p_table->'lines') l where l->>'step' = s->>'id' and l->>'id' = any (cites)) then
      code := 'material_step_not_cited'; detail := (s->>'id') || ' carries ' || ul.round_half_even(100 * abs((s->>'amount')::numeric) / v_abs, 0) || '% of the movement';
      return next; end if;
  end loop;
end $$;

create function ul.narrative_ok(p_table jsonb, p_text text) returns bool language sql immutable as $$
  select not exists (select 1 from ul.narrative_check(p_table, p_text)) $$;

-- The graph side of a narrative (platform-v3.md decisions 30-31). An explanation is written for one reader (the
-- item's owner) and must show them only what they may read: a figure, member code or attribute name they are not
-- cleared for refuses it, and so does an entity outside their scope. A path a table or the text cites
-- ({POS_000002 -> CC_OpsUS_02 -> Sales_Marketing}) must be links of the link table: each hop a main-line link (or
-- one staged in the table's change set) of the named type valid on the path's date, which is never after the
-- table's as-of date; a path written in the text must be links of some type in force on a day between the two
-- dates the table compares (from_as_of .. as_of): the route a change took a member away from is as citable as the
-- route it made. A sentence that cites a structure or booking line (or step) carrying a path must write that path. Reads every link at
-- restricted clearance internally and judges sensitivity against the reader's clearance itself, so an uncleared
-- caller cannot make a forged path pass by not seeing the link that would refute it.
-- Codes: entity_out_of_scope, not_cleared (a slot, a member, a link type or an attribute above the reader),
-- path_after_as_of, path_not_in_links, path_not_written, unknown_member.
create function ul.narrative_graph_check(p_app int, p_table jsonb, p_text text, p_reader uuid)
returns table (code text, detail text) language plpgsql stable as $$
declare
  v_caller text := coalesce(nullif(current_setting('ul.clearance', true), ''), 'internal');
  v_clr text; v_rank int; v_scope int[]; v_asof date := (p_table->>'as_of')::date;
  v_cs uuid := nullif(p_table->>'cs', '')::uuid; v_from_asof date := (p_table->>'from_as_of')::date;
  l jsonb; p jsonb; s jsonb; m text; t text; i int; n int; ty text; sent text; br text[]; ok bool; r record;
  v_from int; v_to int; v_lt int; v_d date;
begin
  select coalesce(clearance, 'internal') into v_clr from ul.principal where tenant_id = ul.t() and principal_id = p_reader;
  v_clr := coalesce(v_clr, 'internal'); v_rank := ul.sensitivity_rank(v_clr);
  if p_reader is not null then v_scope := ul.entity_scope_for(p_reader, p_app)::int[]; end if;
  perform set_config('ul.clearance', 'restricted', true);
  -- 1. entities: the node and every line's entity in the reader's scope (consolidation tables)
  if p_reader is not null and p_table->>'kind' = 'consolidation' then
    for m in select p_table->>'node' union select x->>'entity' from jsonb_array_elements(p_table->'lines') x loop
      if exists (select 1 from ul.member mm join ul.dim d on d.tenant_id = mm.tenant_id and d.dim_id = mm.dim_id
                 where mm.tenant_id = ul.t() and d.application_id = p_app and d.role = 'entity' and mm.code = m
                   and not mm.member_id = any (v_scope)) then
        code := 'entity_out_of_scope'; detail := m; return next; end if;
    end loop;
  end if;
  -- 2. the view's slot, and every member code the table or the text names, against the reader's clearance
  if p_table->'view'->>'slot' is not null and exists (select 1 from ul.dim d where d.tenant_id = ul.t() and d.application_id = p_app
       and d.slot = substr(p_table->'view'->>'slot', 2)::int and ul.sensitivity_rank(d.sensitivity) > v_rank) then
    code := 'not_cleared'; detail := 'the view starts at slot ' || (p_table->'view'->>'slot'); return next; end if;
  for r in
    with toks as (
      select x->>'entity' w from jsonb_array_elements(p_table->'lines') x
      union select x->>'member' from jsonb_array_elements(p_table->'lines') x
      union select x->>'booked_to' from jsonb_array_elements(p_table->'lines') x
      union select y from jsonb_array_elements(p_table->'lines') x, jsonb_array_elements_text(coalesce(x->'declared', '[]')) y
      union select y from jsonb_array_elements(p_table->'lines') x, jsonb_array_elements_text(coalesce(x->'path'->'members', '[]')) y
      union select y from jsonb_array_elements(p_table->'steps') x, jsonb_array_elements(coalesce(x->'paths', '[]')) q,
                          jsonb_array_elements_text(coalesce(q->'members', '[]')) y
      union select (regexp_matches(coalesce(p_text, ''), '[A-Za-z_][A-Za-z_0-9]*', 'g'))[1])
    select distinct w, 'member' k from toks join ul.member mm on mm.tenant_id = ul.t() and mm.code = w
      join ul.dim d on d.tenant_id = mm.tenant_id and d.dim_id = mm.dim_id
    where d.application_id = p_app and ul.sensitivity_rank(d.sensitivity) > v_rank
    union
    select distinct w, 'attribute' from toks join ul.attr_definition a on a.tenant_id = ul.t() and a.code = w
      join ul.dim d on d.tenant_id = a.tenant_id and d.dim_id = a.dim_id
    where d.application_id = p_app and ul.sensitivity_rank(ul.greatest_sensitivity(a.sensitivity, d.sensitivity)) > v_rank
  loop
    code := 'not_cleared'; detail := r.k || ' ' || r.w; return next;
  end loop;
  -- 3. the table's paths: each hop a link of the named type valid on the path's date, not after the as-of date
  for p in select x->'path' from jsonb_array_elements(p_table->'lines') x where jsonb_typeof(x->'path') = 'object'
           union all select q from jsonb_array_elements(p_table->'steps') x, jsonb_array_elements(coalesce(x->'paths', '[]')) q
           where jsonb_typeof(q) = 'object' loop
    v_d := (p->>'date')::date; n := jsonb_array_length(p->'members');
    if v_asof is not null and v_d > v_asof then
      code := 'path_after_as_of'; detail := p::text; return next; end if;
    for i in 0 .. n - 2 loop
      ty := case when jsonb_array_length(p->'types') = 1 then p->'types'->>0 else p->'types'->>i end;
      select lt.link_type_id into v_lt from ul.link_type lt where lt.tenant_id = ul.t() and lt.code = ty
        and (lt.application_id = p_app or lt.application_id is null) order by lt.application_id nulls last limit 1;
      if v_lt is null or not exists (
          select 1 from ul.link k join ul.link_type lt on lt.tenant_id = k.tenant_id and lt.link_type_id = k.link_type_id
            join ul.member a on a.tenant_id = k.tenant_id and a.member_id = k.from_member_id and a.code = p->'members'->>i
            join ul.member b on b.tenant_id = k.tenant_id and b.member_id = k.to_member_id and b.code = p->'members'->>(i + 1)
          where k.tenant_id = ul.t() and k.link_type_id = v_lt and k.valid @> v_d
            and ((k.tx_to is null and k.change_set_id is null) or (v_cs is not null and k.change_set_id = v_cs))) then
        code := 'path_not_in_links'; detail := coalesce(ty, '?') || ' ' || (p->'members'->>i) || ' -> ' || (p->'members'->>(i + 1))
                                               || ' on ' || v_d; return next;
      elsif exists (select 1 from ul.link_type lt where lt.tenant_id = ul.t() and lt.link_type_id = v_lt
                    and ul.sensitivity_rank(lt.sensitivity) > v_rank) then
        code := 'not_cleared'; detail := 'link type ' || ty; return next;
      end if;
    end loop;
  end loop;
  -- 4. paths written in the text, {A -> B -> C}: each hop a link of some type in force between the two dates
  for br in select regexp_split_to_array(btrim(x[1]), '\s*(->|→)\s*') from regexp_matches(coalesce(p_text, ''), '\{([^{}]+)\}', 'g') x loop
    for i in 1 .. coalesce(array_length(br, 1), 0) - 1 loop
      select bool_or(true) into ok
      from ul.link k join ul.link_type lt on lt.tenant_id = k.tenant_id and lt.link_type_id = k.link_type_id
        join ul.member a on a.tenant_id = k.tenant_id and a.member_id = k.from_member_id and a.code = br[i]
        join ul.member b on b.tenant_id = k.tenant_id and b.member_id = k.to_member_id and b.code = br[i + 1]
      where k.tenant_id = ul.t() and (lt.application_id = p_app or lt.application_id is null)
        and k.valid && daterange(coalesce(v_from_asof, v_asof, current_date), coalesce(v_asof, current_date), '[]')
        and ((k.tx_to is null and k.change_set_id is null) or (v_cs is not null and k.change_set_id = v_cs))
        and ul.sensitivity_rank(lt.sensitivity) <= v_rank;
      if ok is null then
        code := 'path_not_in_links'; detail := '{' || array_to_string(br, ' -> ') || '} hop ' || br[i] || ' -> ' || br[i + 1]
                                               || ' between ' || coalesce(v_from_asof, v_asof, current_date) || ' and ' || coalesce(v_asof, current_date);
        return next; end if;
    end loop;
  end loop;
  -- 5. a sentence citing a structure or booking line (or step) that carries a path writes that path
  for sent in select regexp_split_to_table(coalesce(p_text, ''), '[.]\s+|[.]$|\n') loop
    for l in select x from jsonb_array_elements(p_table->'lines') x
             where (x->>'step' like 'structure%' or x->>'step' = 'booking') and jsonb_typeof(x->'path') = 'object'
               and position('[' || (x->>'id') || ']' in sent) > 0 loop
      if not exists (select 1 from regexp_matches(sent, '\{([^{}]+)\}', 'g') q
                     where regexp_split_to_array(btrim(q[1]), '\s*(->|→)\s*')
                           = array(select jsonb_array_elements_text(l->'path'->'members'))) then
        code := 'path_not_written'; detail := (l->>'id') || ' stands on {' || array_to_string(array(select jsonb_array_elements_text(l->'path'->'members')), ' -> ') || '}';
        return next; end if;
    end loop;
    for s in select x from jsonb_array_elements(p_table->'steps') x
             where jsonb_array_length(coalesce(x->'paths', '[]')) > 0 and position('[' || (x->>'id') || ']' in sent) > 0 loop
      if not exists (select 1 from regexp_matches(sent, '\{([^{}]+)\}', 'g') q, jsonb_array_elements(s->'paths') pp
                     where regexp_split_to_array(btrim(q[1]), '\s*(->|→)\s*') = array(select jsonb_array_elements_text(pp->'members'))) then
        code := 'path_not_written'; detail := (s->>'id') || ' stands on a link the sentence does not write'; return next; end if;
    end loop;
  end loop;
  perform set_config('ul.clearance', v_caller, true);
end $$;

-- An imported source is evidence, held in the database: the files of the application a builder pack was made
-- from (for Essbase: outline, calc script, level-0 export, retrieve of the dynamic members), as their text.
-- Loaded by a person or a service, never by an AI agent (an agent cannot supply the evidence its own proposal is
-- checked against), and written once: no file is changed, removed or added after the commit that loaded it.
create table import_source (
  tenant_id uuid not null, source_id uuid not null,
  kind text not null check (kind in ('essbase', 'erp_hr')),
  label text not null, loaded_by uuid not null, tx bigint not null,
  primary key (tenant_id, source_id),
  foreign key (tenant_id, loaded_by) references principal, foreign key (tenant_id, tx) references commit_log);
create table import_file (
  tenant_id uuid not null, source_id uuid not null,
  name text not null check (name in ('outline','calc','export','retrieve','outline_previous',   -- Essbase (the last optional)
                                     'companies','coa','cost_centres','tb','rates','roster','payroll')),   -- ERP and HR (decision 52)
  content text not null,
  primary key (tenant_id, source_id, name),
  foreign key (tenant_id, source_id) references import_source);
create trigger import_source_append_only before update or delete on import_source for each row execute function ul.append_only();
create trigger import_file_append_only before update or delete on import_file for each row execute function ul.append_only();
create function ul.import_source_guard() returns trigger language plpgsql as $$
declare c record;
begin
  select cl.actor_id, p.kind into c from ul.commit_log cl join ul.principal p on p.tenant_id = cl.tenant_id and p.principal_id = cl.actor_id
   where cl.tenant_id = new.tenant_id and cl.tx = nullif(current_setting('ul.tx', true), '')::bigint;
  if c.actor_id is null or new.tx is distinct from nullif(current_setting('ul.tx', true), '')::bigint then
    raise exception 'an import source is loaded in its own commit'; end if;
  if c.kind = 'agent' then raise exception 'an AI agent cannot load an import source: the evidence a proposal is checked against comes from a person or a service'; end if;
  if new.loaded_by is distinct from c.actor_id then raise exception 'an import source is loaded by the commit''s actor'; end if;
  return new;
end $$;
create trigger import_source_guard before insert on import_source for each row execute function ul.import_source_guard();
create function ul.import_file_once() returns trigger language plpgsql as $$
begin
  if (select tx from ul.import_source s where s.tenant_id = new.tenant_id and s.source_id = new.source_id)
       is distinct from nullif(current_setting('ul.tx', true), '')::bigint then
    raise exception 'the files of an import source are written only in the commit that loads it'; end if;
  return new;
end $$;
create trigger import_file_once before insert on import_file for each row execute function ul.import_file_once();

-- The source's fingerprint: SHA-256 of its files in a fixed order (Essbase: outline, calc, export, retrieve, last
-- year's outline; ERP and HR: companies, coa, cost_centres, tb, rates, roster, payroll), what the builder records.
create function ul.import_source_hash(p_source uuid) returns text language sql stable as $$
  select encode(sha256(convert_to(string_agg(content, '' order by array_position(array['outline','calc','export','retrieve','outline_previous',
         'companies','coa','cost_centres','tb','rates','roster','payroll'], name)), 'UTF8')), 'hex')
  from ul.import_file where tenant_id = ul.t() and source_id = p_source $$;

-- Half to even at p decimals (how the retrieve shows a dynamic member).
create function ul.round_half_even(x numeric, p int) returns numeric language sql immutable as $$
  select round((n + case when r > 0.5 or (r = 0.5 and mod(n, 2) <> 0) then 1 else 0 end) / power(10::numeric, p), p)
  from (select floor(x * power(10::numeric, p)) n, x * power(10::numeric, p) - floor(x * power(10::numeric, p)) r) q $$;

-- A rule expression of a pack (member codes, numbers, + - * / and brackets, nothing else) evaluated exactly with
-- the values given ({code: value}). Every number is taken at 30 decimals, so a division is not cut short. Null on a
-- division by zero or a code with no value.
create function ul.rule_expr_eval(p_expr text, p_vals jsonb) returns numeric language plpgsql immutable as $$
declare t text[]; s text := ''; back text := ''; v numeric;
begin
  if p_expr !~ '^[A-Za-z0-9_ .()+*/-]+$' then raise exception 'rule expression % holds a character a rule cannot', p_expr; end if;
  for t in select regexp_matches(p_expr, '([A-Za-z_][A-Za-z0-9_]*)|([0-9]+(?:\.[0-9]+)?)|([-+*/() ])', 'g') loop
    back := back || coalesce(t[1], t[2], t[3]);
    if t[1] is not null then
      v := (p_vals->>t[1])::numeric;
      if v is null then return null; end if;
      s := s || '(' || (v::numeric(1000, 30))::text || ')';
    elsif t[2] is not null then s := s || (t[2]::numeric(1000, 30))::text;
    else s := s || t[3]; end if;
  end loop;
  if back <> p_expr or s !~ '^[0-9 .()+*/-]+$' then raise exception 'rule expression % is not a plain arithmetic expression', p_expr; end if;
  execute 'select (' || s || ')::numeric' into v;
  return v;
exception when division_by_zero then return null;
end $$;

-- The database's own reconciliation of an imported Essbase pack to its stored source. Nothing the builder records
-- is used: the outline, export and retrieve are parsed here and every exported cell is recomputed through the
-- proposed pack (its hierarchies with their weights, its display signs, the time balance of each account's class,
-- its period map), the way the platform reads it:
--   level 0       leaf entities x stored leaf accounts x months; value in vNext = display sign x Essbase value
--   a leaf over a span   balance sheet: the balance at the span's last month; time balance last: the last month;
--                        otherwise the sum of the span's months
--   a member      display sign x sum over its leaf entities and leaf accounts (closure weights of the pack's
--                 essbase_account and essbase_account_alt links; the alternate wins where both reach)
-- Compared: every stored account at every entity over the months, quarters and year, to the cent (a cell missing
-- from the export is 0); each dynamic rule (rule expression in vNext codes) against the retrieve, half to even at 2
-- decimals; each stored rule at leaf entities and months against the values the export holds. Export cells the
-- pack does not map, and mapped codes that are neither in the pack nor in the tenant, count as differences.
-- The graph. A shared entity is an alternate parent (essbase_entity_alt), never a second entity. The pack's links
-- are read as they stand at the year's last day (a link that ended on the first day is history). History is checked
-- against last year's stored outline: each rename (an essbase_account_lineage link) must take a member that only
-- last year's outline has to one that only this year's has, with the same alias (lineage_errors); each ended
-- hierarchy link must be a parent of that member, under last year's names, in last year's outline (history_errors).
create function ul.essbase_reconcile(p_source uuid, p_pack jsonb) returns jsonb language plpgsql stable
set jit = off   -- one query of many small steps: compiling it costs ten times running it
as $$
declare v_out text; v_exp text; v_ret text; v_prev text; v_view jsonb; res jsonb; rul jsonb; v_date date;
begin
  select max(content) filter (where name = 'outline'), max(content) filter (where name = 'export'), max(content) filter (where name = 'retrieve'),
         max(content) filter (where name = 'outline_previous')
    into v_out, v_exp, v_ret, v_prev from ul.import_file where tenant_id = ul.t() and source_id = p_source;
  if v_out is null or v_exp is null or v_ret is null then raise exception 'import source % is not stored in the database', p_source; end if;
  select d into v_view from jsonb_array_elements(p_pack->'definitions') d where d->>'kind' = 'report' and d->>'code' = 'essbase_view';
  if v_view is null or not v_view ? 'source_names' then raise exception 'the pack has no essbase_view with its source_names'; end if;
  select max(p.ends) into v_date from ul.period p where p.tenant_id = ul.t() and p.grain = 'period'
    and p.label in (select value from jsonb_each_text(v_view->'periods'));
  with recursive
  src as (select 'cur' w, v_out c union all select 'prev', v_prev where v_prev is not null),
  ln as (select w, n, rtrim(l, E'\r') l from src, regexp_split_to_table(c, '\n') with ordinality t(l, n) where btrim(l, E'\r ') <> ''),
  fld as (select ln.w, ln.n, x.i, case when x.m[1] like '"%' then replace(substr(x.m[1], 2, length(x.m[1]) - 2), '""', '"') else x.m[1] end v
          from ln, regexp_matches(ln.l, '(?:^|,)("(?:[^"]|"")*"|[^,]*)', 'g') with ordinality x(m, i)),
  hd0 as (select w, min(n) n from ln group by w),
  hdr as (select fld.w, i, v from fld join hd0 using (w, n)),
  orow as (select fld.w, fld.n, jsonb_object_agg(hdr.v, fld.v) r from fld join hdr using (w, i) join hd0 f on f.w = fld.w
           where fld.n > f.n group by fld.w, fld.n),
  oall as (select w, r->>'Dimension' dim, coalesce(r->>'Parent', '') parent, r->>'Member' member, r->>'DataStorage' storage,
                  coalesce(r->>'Alias', '') alias from orow),
  o as (select dim, parent, member, storage from oall where w = 'cur'),
  prim as (select * from o where dim = 'Account' and storage <> 'Shared Member'),
  ento as (select * from o where dim = 'Entity'),
  ent as (select * from ento where storage <> 'Shared Member'),
  lent as (select member from ent where member not in (select parent from ento)),
  lev0 as (select member from prim where member not in (select parent from prim) and storage = 'Store'),
  an as (select key nm, value code from jsonb_each_text(v_view->'source_names'->'Account')),
  en as (select key nm, value code from jsonb_each_text(v_view->'source_names'->'Entity')),
  disp as (select key code, value::numeric s from jsonb_each_text(v_view->'display_sign')),
  mon as (select key m, row_number() over (order by value) - 1 i from jsonb_each_text(v_view->'periods')),
  span as (select m per, i from mon
           union all select 'Qtr' || (i / 3 + 1), i from mon
           union all select 'YearTotal', i from mon),
  lastm as (select per, max(i) li from span group by per),
  etok as (select n, x.i, coalesce(x.m[1], x.m[2]) v from regexp_split_to_table(v_exp, '\n') with ordinality t(l, n),
                regexp_matches(t.l, '"([^"]*)"|(\S+)', 'g') with ordinality x(m, i)),
  eline as (select n, array_agg(v order by i) a from etok group by n having count(*) = 5),
  exp as (select distinct on (a[1], a[3], a[4]) a[1] per, a[3] ent, a[4] acc, trunc(a[5]::numeric * 100) cents from eline order by a[1], a[3], a[4], n desc),
  -- the class of each mapped account: the pack's member, else the tenant's account
  pmem as (select m->>'code' code, m->>'class' cls, coalesce(m->>'time', 'last') tm from jsonb_array_elements(p_pack->'members'->'Account') m),
  tacc as (select m.code, c.statement_class cls, c.time_balance tb from ul.member m join ul.dim d on d.tenant_id = m.tenant_id and d.dim_id = m.dim_id
           left join ul.account_class c on c.tenant_id = m.tenant_id and c.account_id = m.member_id and c.tx_to is null
           where m.tenant_id = ul.t() and d.role = 'account' and d.application_id = 1),
  acls as (select an.code, coalesce(p.cls, t.cls) cls,
                  case when p.code is not null then case when p.cls in ('revenue', 'expense') then 'flow' when p.cls = 'statistical' then p.tm else 'last' end
                       else t.tb end tb,
                  p.code is null and t.code is null unknown
           from an left join pmem p on p.code = an.code left join tacc t on t.code = an.code),
  -- level 0 and each leaf over each span
  lv as (select ec.code e, ac.code a, mon.i, d.s * x.cents v
         from lent join en ec on ec.nm = lent.member cross join lev0 join an ac on ac.nm = lev0.member
         cross join mon join disp d on d.code = ac.code join exp x on x.per = mon.m and x.ent = lent.member and x.acc = lev0.member),
  lspan as (select lv.e, lv.a, sp.per,
                   case when c.cls in ('asset', 'liability', 'equity') or c.tb = 'last' then sum(lv.v) filter (where lv.i = l.li) else sum(lv.v) end val
            from lv join span sp on sp.i = lv.i join lastm l on l.per = sp.per join acls c on c.code = lv.a group by lv.e, lv.a, sp.per, c.cls, c.tb),
  -- the pack's hierarchies
  lkall as (select l->>'type' typ, l->>'from' f, l->>'to' t, coalesce((l->>'weight')::numeric, 1) w, l->'props'->>'kind' kind,
                   (l->>'from_date')::date fd, (l->>'to_date')::date td from jsonb_array_elements(p_pack->'links') l),
  lk as (select typ, f, t, w from lkall where (fd is null or fd <= v_date) and (td is null or td > v_date)),
  up as (select typ, f d, t a, w, 1 n from lk where typ in ('essbase_account', 'essbase_account_alt', 'entity_rollup', 'essbase_entity_alt')
         union all select up.typ, up.d, lk.t, up.w * lk.w, up.n + 1 from up join lk on lk.typ = up.typ and lk.f = up.a where up.n < 64),
  adesc as (select distinct on (a, d) a, d, w from up where typ in ('essbase_account', 'essbase_account_alt')
            order by a, d, (typ = 'essbase_account_alt') desc, n),
  apar as (select distinct a from adesc),
  accs as (select a acc, d y, w from adesc where d not in (select a from apar)
           union all select code, code, 1 from an where code not in (select a from apar)),
  epar as (select distinct a from up where typ in ('entity_rollup', 'essbase_entity_alt')),
  ents as (select distinct a ent, d x from up where typ in ('entity_rollup', 'essbase_entity_alt') and d not in (select a from epar)
           union select code, code from en where code not in (select a from epar)),
  a2 as (select l.e x, ac.acc, l.per, sum(ac.w * l.val) v from accs ac join lspan l on l.a = ac.y group by 1, 2, 3),
  e2 as (select es.ent, a2.acc, a2.per, sum(a2.v) v from ents es join a2 on a2.x = es.x group by 1, 2, 3),
  vals as (select sp.per, en.code ent, an.code acc, d.s * coalesce(e2.v, 0) val
           from (select distinct per from span) sp cross join en cross join an left join disp d on d.code = an.code
           left join e2 on e2.ent = en.code and e2.acc = an.code and e2.per = sp.per),
  -- the cells: every entity x every stored, mapped account x every span
  keep as (select prim.member, an.code from prim join an on an.nm = prim.member where prim.storage = 'Store'),
  cells as (select sp.per, ent.member e, keep.member a, coalesce(x.cents, 0) essbase, v.val vnext
            from (select distinct per from span) sp cross join ent cross join keep
            left join en on en.nm = ent.member
            left join exp x on x.per = sp.per and x.ent = ent.member and x.acc = keep.member
            left join vals v on v.per = sp.per and v.ent = en.code and v.acc = keep.code),
  extra as (select * from exp where (per, ent, acc) not in (select per, e, a from cells)),
  -- the rules
  rdef as (select d->>'code' code, d->>'target' target, d->>'expr' expr, coalesce((d->>'stored')::bool, false) stored
           from jsonb_array_elements(p_pack->'definitions') d where d->>'kind' = 'rule' and d->>'basis' = 'essbase_view'),
  rln as (select n, string_to_array(rtrim(l, E'\r'), E'\t') a from regexp_split_to_table(v_ret, '\n') with ordinality t(l, n) where btrim(l, E'\r ') <> ''),
  rh as (select a from rln where n = (select min(n) from rln)),
  ret as (select rln.a[array_position(rh.a, 'Period')] per, rln.a[array_position(rh.a, 'Entity')] ent,
                 rln.a[array_position(rh.a, 'Account')] acc, rln.a[array_position(rh.a, 'Value')] want
          from rln, rh where rln.n > (select min(n) from rln)),
  vj as (select per, ent, jsonb_object_agg(acc, val) j from vals group by per, ent),
  rcell as (select r.code, x.per, x.ent, x.want, null::numeric essbase, ul.rule_expr_eval(r.expr, vj.j) got
            from rdef r join an t on t.code = r.target join ret x on x.acc = t.nm left join en on en.nm = x.ent
            left join vj on vj.per = x.per and vj.ent = en.code where not r.stored
            union all
            select r.code, mon.m, lent.member, null, coalesce(x.cents, 0), ul.rule_expr_eval(r.expr, vj.j)
            from rdef r join an t on t.code = r.target cross join lent cross join mon left join en on en.nm = lent.member
            left join vj on vj.per = mon.m and vj.ent = en.code
            left join exp x on x.per = mon.m and x.ent = lent.member and x.acc = t.nm where r.stored),
  rdiff as (select * from rcell where got is null or (want is not null and ul.round_half_even(got, 2)::text is distinct from want)
                                    or (want is null and got is distinct from essbase)),
  cdiff as (select * from cells where vnext is distinct from essbase),
  -- history against last year's outline: renames (lineage) and ended parent links (moves, a renamed member's old parent)
  apv as (select key nm, value code from jsonb_each_text(coalesce(v_view->'source_names'->'Account_previous', '{}'))),
  pacc as (select * from oall where w = 'prev' and dim = 'Account'),
  cacc as (select * from oall where w = 'cur' and dim = 'Account'),
  lin as (select f, t from lkall where typ = 'essbase_account_lineage'),
  linerr as (select lin.* from lin left join an n on n.code = lin.f left join apv o on o.code = lin.t
             where v_prev is null or n.nm is null or o.nm is null
                or not exists (select 1 from pacc where member = o.nm and storage <> 'Shared Member')
                or exists (select 1 from cacc where member = o.nm)
                or exists (select 1 from pacc where member = n.nm)
                or (select alias from pacc where member = o.nm and storage <> 'Shared Member' limit 1)
                   is distinct from (select alias from cacc where member = n.nm and storage <> 'Shared Member' limit 1)),
  pname as (select o.code, o.nm from apv o
            union all select lin.f, o.nm from lin join apv o on o.code = lin.t
            union all select n.code, n.nm from an n where n.code not in (select code from apv) and n.code not in (select f from lin)),
  ended as (select * from lkall where typ in ('essbase_account', 'essbase_account_alt') and td is not null and td <= v_date),
  hierr as (select e.* from ended e left join pname a on a.code = e.f left join pname b on b.code = e.t
            where v_prev is null or not exists (select 1 from pacc where member = a.nm and parent = b.nm
                                                  and (storage = 'Shared Member') = (e.typ = 'essbase_account_alt'))),
  merr as (select code from acls where unknown union all select code from en where code not in (select code from ul.member where tenant_id = ul.t())
           and code not in (select e->>'code' from jsonb_array_elements(p_pack->'members'->'Entity') e))
  select jsonb_build_object(
      'cells', (select count(*) from cells), 'cell_differences', (select count(*) from cdiff),
      'rule_cells', (select count(*) from rcell), 'rule_differences', (select count(*) from rdiff),
      'export_cells_not_mapped', (select count(*) from extra), 'mapping_errors', (select count(*) from merr),
      'lineage_errors', (select count(*) from linerr), 'history_errors', (select count(*) from hierr),
      'renames', (select count(*) from lin), 'ended_links', (select count(*) from ended),
      'rules', (select coalesce(jsonb_agg(code order by code), '[]') from rdef),
      'sample', (select coalesce(jsonb_agg(s), '[]') from (
          (select jsonb_build_object('period', per, 'entity', e, 'account', a, 'essbase', essbase, 'vnext', vnext) s from cdiff order by per, e, a limit 10)
          union all (select jsonb_build_object('period', per, 'entity', ent, 'rule', code, 'want', coalesce(want, essbase::text), 'got', got) from rdiff limit 5)
          union all (select jsonb_build_object('unmapped', jsonb_build_array(per, ent, acc)) from extra limit 5)) q))
    into res;
  return res || jsonb_build_object('differences', (res->>'cell_differences')::int + (res->>'rule_differences')::int
                                                  + (res->>'export_cells_not_mapped')::int + (res->>'mapping_errors')::int
                                                  + (res->>'lineage_errors')::int + (res->>'history_errors')::int,
                                   'source', ul.import_source_hash(p_source));
end $$;

-- ERP and HR onboarding (decision 52). A stored file read as rows: one jsonb object per line, keyed by the header.
-- Lines starting with # are notes. Plain comma-separated fields only: a quoted field is refused, not guessed at.
create function ul.import_csv(p_source uuid, p_name text) returns setof jsonb language plpgsql stable as $$
declare hdr text[]; ln text; f text[]; o jsonb; i int;
begin
  for ln in select u.l from unnest(string_to_array((select content from ul.import_file where tenant_id = ul.t() and source_id = p_source and name = p_name), E'\n'))
              with ordinality u(l, n) order by u.n loop
    ln := rtrim(ln, E'\r');
    if ln = '' or left(ln, 1) = '#' then continue; end if;
    if position('"' in ln) > 0 then raise exception 'import file %: a quoted field; this reader takes plain comma-separated fields only', p_name; end if;
    f := string_to_array(ln, ',');
    if hdr is null then hdr := f; continue; end if;
    if array_length(f, 1) is distinct from array_length(hdr, 1) then
      raise exception 'import file %: a line has % fields, the header %', p_name, array_length(f, 1), array_length(hdr, 1); end if;
    o := '{}';
    for i in 1 .. array_length(hdr, 1) loop o := o || jsonb_build_object(hdr[i], f[i]); end loop;
    return next o;
  end loop;
end $$;

-- The database's own reconciliation of an ERP and HR onboarding pack to its stored source. Nothing the builder
-- records is used: the files are parsed here and the pack is read as it would stand on the tenant.
--   summary cells   every ERP summary account at every company and period (OPEN, then each month's activity):
--                   the trial balance summed through the ERP's own parent column, against the same lines summed
--                   through the pack's erp_account links from the codes the pack maps them to
--   class cells     every company, period and ERP account type (A L O R E): the lines of that type, against the
--                   lines whose pack account sits under a default account of the matching statement class
--   mapping         each posting account mapped to a pack account of its type's class, placed (account_rollup)
--                   under an account the tenant or the pack has, of the same class; each summary account, company,
--                   cost centre, partner a member of the pack; each company's currency; each subsidiary's ownership
--                   link to its parent at the owner's share; each cost centre's company
--   HR              each roster row: the person's annual pay, the position's grade, the person in the position and
--                   the position in its cost centre, both from the start date to the day after the end date
--   not mapped      trial balance lines whose company, account, cost centre or partner the pack does not map
--   unbalanced      company and period whose trial balance lines do not sum to zero
-- And one comparison of the two sources, reported and never counted as the pack's difference: payroll (gross pay
-- and employer costs) against the ledger's payroll accounts (those the pack places under a default account whose
-- pillar_two attribute is payroll) by period, company and cost centre. A person explains those.
create function ul.erp_hr_reconcile(p_source uuid, p_pack jsonb) returns jsonb language plpgsql stable as $$
declare v_view jsonb; n jsonb; r jsonb;
begin
  select d into v_view from jsonb_array_elements(p_pack->'definitions') d where d->>'kind' = 'report' and d->>'code' = 'erp_hr_view';
  if v_view is null or not v_view ? 'source_names' then raise exception 'the pack has no erp_hr_view with its source_names'; end if;
  n := v_view->'source_names';
  with
  tb as (select x->>'period' per, x->>'company' co, x->>'account' acc, x->>'cost_centre' cc, x->>'partner' pt,
                ul.round_half_even(((x->>'debit')::numeric - (x->>'credit')::numeric) * 100, 0)::bigint v from ul.import_csv(p_source, 'tb') x),
  coa as (select x->>'account' acc, x->>'type' typ, x->>'summary' = 'Y' summ, nullif(x->>'parent', '') par from ul.import_csv(p_source, 'coa') x),
  cos as (select x->>'company' co, x->>'currency' cur, nullif(x->>'parent', '') par, nullif(x->>'owner_share', '') sh from ul.import_csv(p_source, 'companies') x),
  ccs as (select x->>'cost_centre' cc, nullif(x->>'company', '') co from ul.import_csv(p_source, 'cost_centres') x),
  ros as (select x from ul.import_csv(p_source, 'roster') x),
  pay as (select x->>'period' per, x->>'company' co, x->>'cost_centre' cc,
                 ul.round_half_even(((x->>'gross_pay')::numeric + (x->>'employer_costs')::numeric) * 100, 0)::bigint v from ul.import_csv(p_source, 'payroll') x),
  -- the pack
  pm as (select d.key dim, m->>'code' code, m->>'class' cls, m->'attrs' attrs from jsonb_each(p_pack->'members') d, jsonb_array_elements(d.value) m),
  pl as (select l->>'type' typ, l->>'from' f, l->>'to' t, l->>'weight' w, l->>'from_date' fd, l->>'to_date' td from jsonb_array_elements(p_pack->'links') l),
  -- what the tenant has (the default and anything applied before)
  tacc as (select m.code, c.statement_class cls, m.member_id from ul.member m join ul.dim d on d.tenant_id = m.tenant_id and d.dim_id = m.dim_id
           left join ul.account_class c on c.tenant_id = m.tenant_id and c.account_id = m.member_id and c.tx_to is null
           where m.tenant_id = ul.t() and d.role = 'account'),
  acls as (select code, cls from pm where dim = 'Account' union select code, cls from tacc where code not in (select code from pm where dim = 'Account')),
  payacc as (select t.code from tacc t join ul.member_attr v on v.tenant_id = ul.t() and v.member_id = t.member_id and v.tx_to is null
             join ul.attr_definition ad on ad.tenant_id = v.tenant_id and ad.attr_id = v.attr_id and ad.code = (v_view->'payroll_attr'->>'attr')
             where v.value #>> '{}' = v_view->'payroll_attr'->>'value'),
  amap as (select acc, n->'account'->>acc code from coa),
  place as (select f code, t parent from pl where typ = 'account_rollup'),
  -- the ERP's own summary tree, and the pack's
  coa_up as (with recursive u(acc, anc) as (select acc, acc from coa union select u.acc, c.par from u join coa c on c.acc = u.anc where c.par is not null)
             select * from u),
  pk_up as (with recursive u(code, anc) as (select code, code from amap union select u.code, l.t from u join pl l on l.typ = 'erp_account' and l.f = u.anc)
            select * from u),
  summ as (select acc, n->'account'->>acc code from coa where summ),
  keys as (select distinct per, co from tb),
  scell as (select k.per, k.co, s.acc,
                   (select coalesce(sum(t.v), 0) from tb t join coa_up u on u.acc = t.acc and u.anc = s.acc where t.per = k.per and t.co = k.co) erp,
                   (select coalesce(sum(t.v), 0) from tb t join amap a on a.acc = t.acc join pk_up u on u.code = a.code and u.anc = s.code
                     where t.per = k.per and t.co = k.co) vnext
            from keys k cross join summ s),
  typ as (select * from (values ('A', 'asset'), ('L', 'liability'), ('O', 'equity'), ('R', 'revenue'), ('E', 'expense')) v(t, cls)),
  ccell as (select k.per, k.co, y.t,
                   (select coalesce(sum(t.v), 0) from tb t join coa c on c.acc = t.acc where t.per = k.per and t.co = k.co and c.typ = y.t) erp,
                   (select coalesce(sum(t.v), 0) from tb t join amap a on a.acc = t.acc join place p on p.code = a.code join acls x on x.code = p.parent
                     where t.per = k.per and t.co = k.co and x.cls = y.cls) vnext
            from keys k cross join typ y),
  merr as (
    select jsonb_build_object('account', c.acc, 'error', case when a.code is null then 'not mapped'
             when not exists (select 1 from pm where dim = 'Account' and code = a.code) then 'mapped to ' || a.code || ', which the pack does not declare'
             when (select cls from pm where dim = 'Account' and code = a.code) is distinct from y.cls then 'class is not ' || y.cls
             when not exists (select 1 from place p where p.code = a.code) then 'not placed under a default account'
             when (select x.cls from place p join acls x on x.code = p.parent where p.code = a.code limit 1) is distinct from y.cls
               then 'placed under an account that is not ' || y.cls end) e
    from coa c join typ y on y.t = c.typ left join amap a on a.acc = c.acc where not c.summ
    union all
    select jsonb_build_object('summary_account', s.acc, 'error', 'not a member of the pack') from summ s
     where s.code is null or not exists (select 1 from pm where dim = 'Account' and code = s.code)
    union all
    select jsonb_build_object('company', c.co, 'error', case when n->'company'->>c.co is null or not exists (select 1 from pm where dim = 'Entity' and code = n->'company'->>c.co)
             then 'not an entity of the pack'
             when (select attrs->>'currency' from pm where dim = 'Entity' and code = n->'company'->>c.co) is distinct from c.cur then 'currency is not ' || c.cur
             when c.par is not null and not exists (select 1 from pl where typ = 'ownership' and f = n->'company'->>c.co and t = n->'company'->>c.par
                                                    and w::numeric = coalesce(c.sh, '1')::numeric) then 'no ownership link to its parent at the owner''s share' end) e
    from cos c
    union all
    select jsonb_build_object('cost_centre', c.cc, 'error', case when n->'cost_centre'->>c.cc is null or not exists (select 1 from pm where dim = 'CostCentre' and code = n->'cost_centre'->>c.cc)
             then 'not a cost centre of the pack'
             when c.co is not null and not exists (select 1 from pl where typ = 'cc_entity' and f = n->'cost_centre'->>c.cc and t = n->'company'->>c.co)
             then 'not mapped to its company' end) e
    from ccs c),
  merr2 as (select e from merr where e->>'error' is not null),
  unm as (select t.* from tb t where n->'company'->>t.co is null or n->'account'->>t.acc is null
            or (t.cc <> '' and (n->'cost_centre'->>t.cc is null or not exists (select 1 from pm where dim = 'CostCentre' and code = n->'cost_centre'->>t.cc)))
            or (t.pt <> '' and (n->'company'->>t.pt is null or not exists (select 1 from pm where dim = 'Counterparty' and code = 'IC_' || (n->'company'->>t.pt))))),
  unb as (select per, co from tb group by per, co having sum(v) <> 0),
  hr as (select r.x->>'employee_id' emp, f.fact, f.ok from ros r cross join lateral (values
           ('annual_pay', exists (select 1 from pm where dim = 'Person' and code = n->'employee'->>(r.x->>'employee_id')
                                  and (attrs->>'annual_pay')::numeric = (r.x->>'annual_salary')::numeric)),
           ('grade', exists (select 1 from pm where dim = 'Position' and code = n->'position'->>(r.x->>'position_id') and attrs->>'grade' = r.x->>'grade')),
           ('in_position', exists (select 1 from pl where typ = 'person_position' and f = n->'employee'->>(r.x->>'employee_id') and t = n->'position'->>(r.x->>'position_id')
                                   and fd is not distinct from nullif(r.x->>'start_date', '')
                                   and td is not distinct from (nullif(r.x->>'end_date', '')::date + 1)::text)),
           ('position_cost_centre', exists (select 1 from pl where typ = 'position_cc' and f = n->'position'->>(r.x->>'position_id') and t = n->'cost_centre'->>(r.x->>'cost_centre')
                                   and fd is not distinct from nullif(r.x->>'start_date', '')
                                   and td is not distinct from (nullif(r.x->>'end_date', '')::date + 1)::text))) f(fact, ok)),
  led as (select t.per, t.co, t.cc, sum(t.v) v from tb t join amap a on a.acc = t.acc join place p on p.code = a.code
          where p.parent in (select code from payacc) and t.per <> 'OPEN' group by 1, 2, 3),
  pr as (select per, co, cc, sum(v) v from pay group by 1, 2, 3),
  pcmp as (select coalesce(l.per, p.per) per, coalesce(l.co, p.co) co, coalesce(l.cc, p.cc) cc, coalesce(l.v, 0) ledger, coalesce(p.v, 0) payroll
           from led l full join pr p on p.per = l.per and p.co = l.co and p.cc = l.cc)
  select jsonb_build_object(
    'summary_cells', (select count(*) from scell), 'class_cells', (select count(*) from ccell),
    'cells', (select count(*) from scell) + (select count(*) from ccell),
    'cell_differences', (select count(*) from scell where erp <> vnext) + (select count(*) from ccell where erp <> vnext),
    'rule_cells', 0, 'rule_differences', 0,
    'mapping_errors', (select count(*) from merr2),
    'export_cells_not_mapped', (select count(*) from unm),
    'unbalanced', (select count(*) from unb),
    'hr_cells', (select count(*) from hr), 'hr_differences', (select count(*) from hr where not ok),
    'differences', (select count(*) from scell where erp <> vnext) + (select count(*) from ccell where erp <> vnext) + (select count(*) from merr2)
                   + (select count(*) from unm) + (select count(*) from unb) + (select count(*) from hr where not ok),
    'payroll_cells', (select count(*) from pcmp), 'payroll_differences', (select count(*) from pcmp where ledger <> payroll),
    'findings', coalesce((select jsonb_agg(jsonb_build_object('period', per, 'company', co, 'cost_centre', cc, 'ledger', ledger, 'payroll', payroll,
                                                              'difference', ledger - payroll) order by per, co, cc) from pcmp where ledger <> payroll), '[]'),
    'sample', coalesce((select jsonb_agg(s) from (
        (select jsonb_build_object('period', per, 'company', co, 'summary_account', acc, 'erp', erp, 'vnext', vnext) s from scell where erp <> vnext order by per, co, acc limit 5)
        union all (select jsonb_build_object('period', per, 'company', co, 'type', t, 'erp', erp, 'vnext', vnext) from ccell where erp <> vnext order by per, co, t limit 5)
        union all (select e from merr2 limit 5)
        union all (select jsonb_build_object('employee', emp, 'fact', fact) from hr where not ok limit 5)) q), '[]'),
    'source', ul.import_source_hash(p_source)) into r;
  return r;
end $$;

-- Whether an imported extension pack may be submitted, approved or activated: {refusal: null when it may, else why;
-- reconciliation: what the database recomputed}. It must name a stored source (body.source_id) of its origin's kind,
-- record that source's fingerprint (body.source), reconcile with no difference when the database recomputes it, and
-- record the figures the database finds. A figure the builder records is never enough by itself.
create function ul.import_pack_check(p_body jsonb) returns jsonb language plpgsql stable as $$
declare src ul.import_source; r jsonb; k text; rec jsonb := coalesce(p_body->'reconciliation', '{}');
begin
  if not p_body ? 'source_id' then
    return jsonb_build_object('refusal', 'it names no stored source (body.source_id), so the database cannot reconcile it'); end if;
  select * into src from ul.import_source where tenant_id = ul.t() and source_id::text = p_body->>'source_id';
  if src.source_id is null then return jsonb_build_object('refusal', 'its source ' || (p_body->>'source_id') || ' is not stored in the database'); end if;
  if src.kind is distinct from p_body->>'origin' then
    return jsonb_build_object('refusal', 'its source is a ' || src.kind || ' source, not ' || coalesce(p_body->>'origin', 'none')); end if;
  if p_body->>'source' is distinct from ul.import_source_hash(src.source_id) then
    return jsonb_build_object('refusal', 'the source it records is not the stored source'); end if;
  r := (case src.kind when 'erp_hr' then ul.erp_hr_reconcile(src.source_id, p_body->'pack') else ul.essbase_reconcile(src.source_id, p_body->'pack') end) - 'sample';
  if (r->>'cells')::int = 0 or (r->>'differences')::int <> 0 then
    return jsonb_build_object('reconciliation', r, 'refusal', format('it does not reconcile to its source: the database recomputed %s differences '
           'in %s cells and %s rule cells (%s unmapped export cells, %s mapping errors)',
           r->>'differences', r->>'cells', r->>'rule_cells', r->>'export_cells_not_mapped', r->>'mapping_errors')); end if;
  foreach k in array array['cells', 'differences', 'rule_cells', 'rule_differences', 'export_cells_not_mapped'] loop
    if rec->k is distinct from r->k then
      return jsonb_build_object('reconciliation', r, 'refusal', format('the reconciliation it records (%s %s) is not what the database recomputes (%s)',
                                k, coalesce(rec->>k, 'missing'), r->>k)); end if;
  end loop;
  return jsonb_build_object('refusal', null, 'reconciliation', r);
end $$;

-- What the AI layer proposes is held to its checks where a person acts on it:
--   explained   on a variance item: only with its attribution table, only if the narrative passes and the table ends
--               at the number the item is anchored to (anchor_value, in the account's natural sign)
--   submitted / approved   on a proposal of an imported extension pack (definition body.origin): only if the
--               database, recomputing it from the stored source (ul.import_pack_check), finds no difference; an
--               approval records the SHA-256 of the body approved and the database's figures in its payload
--   approved    on a proposal of drafted consolidation journals: only if every check in the draft passed and no commit
--               since it was drafted (body.as_of_tx) changed anything but this proposal's own review; otherwise it
--               must be drafted again (conservative: any load or configuration change makes it stale)
create function ul.event_ai_guard() returns trigger language plpgsql as $$
declare w ul.work_item; d ul.definition; ns int; bad text; chk jsonb;
begin
  select * into w from ul.work_item where tenant_id = new.tenant_id and work_item_id = new.work_item_id;
  -- decision 72: an agent explains only where its links give it the explain capability
  if new.event = 'explained' and exists (select 1 from ul.principal where tenant_id = new.tenant_id and principal_id = new.actor_id and kind = 'agent')
     and not ul.agent_can(new.actor_id, w.application_id, 'explain', w.entity_id) then
    raise exception 'this agent may not explain here (capability explain)'; end if;
  if new.event = 'explained' and w.kind = 'variance_item' then
    if new.payload is null or new.payload->'table' is null or new.body is null then
      raise exception 'an explanation needs its attribution table (payload.table) and its narrative (body)'; end if;
    select string_agg(c.code || ': ' || c.detail, '; ') into bad from ul.narrative_check(new.payload->'table', new.body) c;
    if bad is not null then raise exception 'narrative refused: %', bad; end if;
    -- written for the item's owner: what they may not read, and paths not in the link table, refuse it
    select string_agg(c.code || ': ' || c.detail, '; ') into bad
    from ul.narrative_graph_check(w.application_id, new.payload->'table', new.body, w.owner_id) c;
    if bad is not null then raise exception 'narrative refused for its reader: %', bad; end if;
    select normal_sign into ns from ul.account_class where tenant_id = new.tenant_id and account_id = w.account_id and tx_to is null;
    if w.anchor_value is not null and (new.payload->'table'->>'to_value')::numeric is distinct from w.anchor_value * coalesce(ns, 1) then
      raise exception 'the table explains %, the item is anchored to %', new.payload->'table'->>'to_value', w.anchor_value * coalesce(ns, 1); end if;
  end if;
  if new.event in ('submitted', 'approved') and w.kind = 'proposal' and w.definition_id is not null then
    select * into d from ul.definition where tenant_id = new.tenant_id and definition_id = w.definition_id;
    if d.kind = 'extension_pack' and d.body ? 'origin' then
      chk := ul.import_pack_check(d.body);
      if chk->>'refusal' is not null then raise exception 'imported extension pack % cannot be %: %', d.code, new.event, chk->>'refusal'; end if;
      if new.event = 'approved' then
        new.payload := coalesce(new.payload, '{}'::jsonb) || jsonb_build_object('approved_body_sha256', encode(sha256(jsonb_send(d.body)), 'hex'),
                                                                                'database_reconciliation', chk->'reconciliation'); end if;
    end if;
    if d.kind = 'consolidation_journal' and new.event = 'approved' then
      if exists (select 1 from jsonb_each(coalesce(d.body->'checks', '{}')) c where c.value <> 'true'::jsonb) or not (d.body ? 'checks') then
        raise exception 'drafted journals % failed a check; they cannot be approved', d.code; end if;
      if exists (select 1 from ul.commit_log c where c.tenant_id = new.tenant_id and c.tx > (d.body->>'as_of_tx')::bigint
                 and c.kind not in ('publication', 'export') and c.tx <> new.tx
                 and not (c.kind = 'proposal' and c.proposal_id = w.work_item_id)) then
        raise exception 'drafted journals % are stale: data or configuration changed after tx %; draft them again', d.code, d.body->>'as_of_tx'; end if;
    end if;
  end if;
  return new;
end $$;
create trigger event_ai_guard before insert on event for each row execute function ul.event_ai_guard();

-- An AI agent proposes definitions (an extension pack from an Essbase outline, drafted consolidation journals)
-- as drafts; only a person activates one. An imported extension pack (body.origin names its source) is activated
-- only if the database, recomputing it from the stored source, finds no difference (ul.import_pack_check), and only
-- as the body a person approved: a change after the approval (a draft stays editable) needs a new approval.
create function ul.definition_activation_guard() returns trigger language plpgsql as $$
declare ak text; chk jsonb;
begin
  if new.status = 'active' and (tg_op = 'INSERT' or old.status <> 'active') then
    select p.kind into ak from ul.commit_log c join ul.principal p on p.tenant_id = c.tenant_id and p.principal_id = c.actor_id
     where c.tenant_id = new.tenant_id and c.tx = new.activated_tx;
    if ak = 'agent' then raise exception 'an AI agent cannot activate a definition; it can only propose a draft'; end if;
    if new.kind = 'extension_pack' and new.body ? 'origin' then
      chk := ul.import_pack_check(new.body);
      if chk->>'refusal' is not null then raise exception 'imported extension pack % cannot be activated: %', new.code, chk->>'refusal'; end if;
      if not exists (select 1 from ul.work_item w join ul.event e on e.tenant_id = w.tenant_id and e.work_item_id = w.work_item_id
                     where w.tenant_id = new.tenant_id and w.definition_id = new.definition_id and w.kind = 'proposal' and w.status = 'approved'
                       and e.event = 'approved' and e.payload->>'approved_body_sha256' = encode(sha256(jsonb_send(new.body)), 'hex')) then
        raise exception 'imported extension pack % cannot be activated: it is not the body a person approved (any change after approval needs a new approval)', new.code; end if;
    end if;
  end if;
  return new;
end $$;
create trigger definition_activation_guard before insert or update on definition for each row execute function ul.definition_activation_guard();

-- An AI agent changes nothing on the main line: no member, link (ownership is a link), link type, account class, attribute,
-- state or rate row in a commit it makes. It stages a link in a change set, writes claims only in a workspace (claim
-- guard) and proposes definitions as drafts; a person applies them.
create function ul.agent_main_line_guard() returns trigger language plpgsql as $$
declare ak text; v_tx bigint;
begin
  -- decision 105 (fail closed): the commit is the open one, else the row's own; a change that belongs to no commit is
  -- refused, instead of passing with no actor to check (it used to pass when ul.tx was unset)
  v_tx := coalesce(nullif(current_setting('ul.tx', true), '')::bigint, (to_jsonb(new)->>'tx_from')::bigint, (to_jsonb(new)->>'created_tx')::bigint);
  if v_tx is null then
    raise exception 'a change to % on the main line belongs to a commit, and none is open (decision 105)', tg_table_name; end if;
  select p.kind into ak from ul.commit_log c join ul.principal p on p.tenant_id = c.tenant_id and p.principal_id = c.actor_id
   where c.tenant_id = new.tenant_id and c.tx = v_tx;
  if ak = 'agent' and not (tg_table_name = 'link' and to_jsonb(new)->>'change_set_id' is not null)
                  and not (tg_table_name = 'definition' and to_jsonb(new)->>'status' = 'draft') then
    raise exception 'an AI agent cannot change % on the main line; it can only propose (change set, workspace or draft definition)', tg_table_name; end if;
  -- decision 72: staging a link needs the propose_structure capability, over the entity when the link starts at one
  if ak = 'agent' and tg_table_name = 'link' and not ul.agent_can(
       (select actor_id from ul.commit_log where tenant_id = new.tenant_id and tx = v_tx),
       (select application_id from ul.link_type where tenant_id = new.tenant_id and link_type_id = (to_jsonb(new)->>'link_type_id')::int),
       'propose_structure',
       (select m.member_id from ul.member m join ul.dim d on d.tenant_id = m.tenant_id and d.dim_id = m.dim_id and d.role = 'entity'
         where m.tenant_id = new.tenant_id and m.member_id = (to_jsonb(new)->>'from_member_id')::int)) then
    raise exception 'this agent may not propose structure changes here (capability propose_structure)'; end if;
  return new;
end $$;
create trigger agent_main_line_guard before insert or update on member for each row execute function ul.agent_main_line_guard();
create trigger agent_main_line_guard before insert or update on link for each row execute function ul.agent_main_line_guard();
create trigger agent_main_line_guard before insert or update on link_type for each row execute function ul.agent_main_line_guard();
create trigger agent_main_line_guard before insert or update on account_class for each row execute function ul.agent_main_line_guard();
create trigger agent_main_line_guard before insert or update on member_attr for each row execute function ul.agent_main_line_guard();
create trigger agent_main_line_guard before insert or update on member_state for each row execute function ul.agent_main_line_guard();
create trigger agent_main_line_guard before insert or update on rate for each row execute function ul.agent_main_line_guard();
create trigger agent_main_line_guard before insert or update on definition for each row execute function ul.agent_main_line_guard();

-- -------------------------------------------------------------------------------------------
-- D. Entity events (decisions 40 and 45): a merger of one legal entity into another, a dated change of
-- functional currency, and the start of hyperinflation. Like a consolidation record, an event is written
-- once, by a preparer and a different approver (never an agent), and never edited or deleted; its basis
-- freezes what the read rests on (the cross rate on the date, the net assets merged), and ul.entity_event_breaks
-- says when the claims or rates it rests on have changed since. The consolidation read applies them
-- (ulp/engine.py Engine.group); nothing is booked by them.
--   merger                     basis: survivor_id, from_unit_id, to_unit_id, cross_rate ('num/den', old unit -> new),
--                              net_assets_local (the merged entity's net assets before the date, its own currency)
--   functional_currency_change basis: from_unit_id, to_unit_id, cross_rate
--   hyperinflation             basis: unit_id (the currency's general price index is ul.price_index)
-- -------------------------------------------------------------------------------------------
alter table change_set drop constraint change_set_kind_check;
alter table change_set add constraint change_set_kind_check
  check (kind in ('reorg','acquisition','disposal','reclass','ownership','structure','merger','plan_exception',   -- plan_exception: decision 74
                  -- decision 198: the kind is a label; every kind of catalogue change goes through the one pipeline
                  'catalogue','model','onboarding','vendor_upgrade','promotion'));
-- decision 206: what a vendor upgrade installs when it applies ({"pack", "version", "sha256"}); set when it is opened
alter table change_set add column source jsonb;

create table entity_event (
  tenant_id uuid not null, event_id uuid not null default gen_random_uuid(),
  kind text not null check (kind in ('merger','functional_currency_change','hyperinflation')),
  application_id int not null, entity_id int not null, effective date not null,
  basis jsonb not null,
  prepared_by uuid not null, approved_by uuid not null, created_tx bigint not null,
  primary key (tenant_id, event_id),
  foreign key (tenant_id, application_id) references application, foreign key (tenant_id, entity_id) references member,
  foreign key (tenant_id, prepared_by) references principal, foreign key (tenant_id, approved_by) references principal,
  foreign key (tenant_id, created_tx) references commit_log,
  check (prepared_by <> approved_by),
  check (kind = 'hyperinflation' and basis ? 'unit_id'
         or kind <> 'hyperinflation' and basis ? 'from_unit_id' and basis ? 'to_unit_id' and basis ? 'cross_rate'
            and (kind <> 'merger' or basis ? 'survivor_id' and basis ? 'net_assets_local')));
create unique index entity_event_one on entity_event (tenant_id, entity_id, kind, effective);
create trigger entity_event_append_only before update or delete on entity_event for each row execute function ul.append_only();

-- A currency's general price index by period (IAS 29), and the currencies an authority lists as hyperinflationary.
create table price_index (
  tenant_id uuid not null, unit_id smallint not null, period_id int not null, value numeric(28,12) not null check (value > 0),
  tx_from bigint not null,
  primary key (tenant_id, unit_id, period_id),
  foreign key (tenant_id, unit_id) references unit, foreign key (tenant_id, period_id) references period,
  foreign key (tenant_id, tx_from) references commit_log);
create trigger price_index_append_only before update or delete on price_index for each row execute function ul.append_only();
create table hyperinflationary_currency (
  tenant_id uuid not null, unit_id smallint not null, from_date date not null, tx_from bigint not null,
  primary key (tenant_id, unit_id), foreign key (tenant_id, unit_id) references unit,
  foreign key (tenant_id, tx_from) references commit_log);
create trigger hyperinflationary_currency_append_only before update or delete on hyperinflationary_currency
  for each row execute function ul.append_only();

create function ul.entity_event_create(p_kind text, p_app int, p_entity int, p_effective date, p_basis jsonb,
                                       p_preparer uuid, p_approver uuid) returns uuid language plpgsql as $$
declare id uuid := gen_random_uuid(); ak text; t bigint;
begin
  if p_preparer = p_approver then raise exception 'the person who prepared an entity event cannot approve it'; end if;
  select kind into ak from ul.principal where tenant_id = ul.t() and principal_id in (p_approver, p_preparer) and kind = 'agent' limit 1;
  if ak = 'agent' then raise exception 'an AI agent cannot prepare or approve an entity event; it can only propose a draft'; end if;
  if p_kind = 'merger' and not exists (
       select 1 from ul.links_at(p_effective) l join ul.link_type lt on lt.tenant_id = ul.t() and lt.link_type_id = l.link_type_id
       where lt.semantic = 'lineage' and l.from_member_id = p_entity and l.to_member_id = (p_basis->>'survivor_id')::int) then
    raise exception 'a merger needs the lineage link from the merged entity to its survivor in force on % (an applied merger change set)', p_effective; end if;
  t := ul.begin_commit(p_approver, 'input', sha256(jsonb_send(p_basis)));
  insert into ul.entity_event (tenant_id, event_id, kind, application_id, entity_id, effective, basis, prepared_by, approved_by, created_tx)
  values (ul.t(), id, p_kind, p_app, p_entity, p_effective, p_basis, p_preparer, p_approver, t);
  return id;
end $$;

-- The rate set a scenario's translation uses (decision 100): the set it names, else the tenant's only rate set.
-- With two or more sets and none named it refuses, instead of picking whichever row comes first.
create function ul.rate_set_of(p_scenario int) returns int language plpgsql stable as $$
declare rs int; n int;
begin
  select rate_scenario_id into rs from ul.scenario_setting where tenant_id = ul.t() and scenario_id = p_scenario and tx_to is null;
  if rs is not null then return rs; end if;
  select count(*), min(scenario_id) into n, rs from ul.scenario where tenant_id = ul.t() and purpose = 'rate_set';
  if n > 1 then
    raise exception 'scenario % names no rate set and % rate sets exist: set its scenario_setting.rate_scenario_id (decision 100)', p_scenario, n;
  end if;
  return rs;
end $$;

-- Reporting minor units per minor unit of p_unit at a rate of 1 (decision 99): a rate is quoted per major unit
-- (1 JPY = 0.0067 USD) and a claim holds minor units (yen at scale 0, cents at scale 2).
create function ul.unit_factor(p_unit int, p_to int) returns numeric language sql stable as $$
  select power(10::numeric, t.scale - f.scale) from ul.unit f, ul.unit t
  where f.tenant_id = ul.t() and f.unit_id = p_unit and t.tenant_id = ul.t() and t.unit_id = p_to $$;

-- the closing rate of a unit to the reporting unit in a period (1 for the reporting unit itself), per major unit,
-- from the scenario's rate set (decision 100); multiply by ul.unit_factor to apply it to a claim's minor units
create function ul.closing_rate(p_app int, p_unit int, p_period int, p_scenario int default null) returns numeric language sql stable as $$
  select case when p_unit = a.reporting_unit_id then 1::numeric else
         (select r.value from ul.rate r
          where r.tenant_id = ul.t() and r.rate_scenario_id = ul.rate_set_of(p_scenario) and r.from_unit_id = p_unit
            and r.to_unit_id = a.reporting_unit_id and r.period_id = p_period and r.rate_type = 'closing' and r.tx_to is null) end
  from ul.application a where a.tenant_id = ul.t() and a.application_id = p_app $$;

-- What an event rests on, checked against the store now:
--   basis   merger: the merged entity's net assets before the date, as the claims say now
--   rate    the frozen cross rate against the closing rates of the month before the date, as the rate table says now
--   index   hyperinflation: a price index for every period from the date's period to the latest period holding the entity's claims
create function ul.entity_event_breaks(p_event uuid)
returns table (check_name text, broken bool, expected numeric, actual numeric, detail text) language plpgsql volatile as $$
declare v ul.entity_event; v_caller text := coalesce(nullif(current_setting('ul.clearance', true), ''), 'internal');
        v_scope text := current_setting('ul.entity_scope', true); na numeric; prior int; x numeric; xn numeric; missing int;
begin
  select * into v from ul.entity_event where tenant_id = ul.t() and event_id = p_event;
  if not found then raise exception 'no entity event %', p_event; end if;
  select period_id into prior from ul.period where tenant_id = ul.t() and grain = 'period' and ends < v.effective order by ends desc limit 1;
  perform set_config('ul.clearance', 'restricted', true);
  perform set_config('ul.entity_scope', 'all', true);
  if v.kind = 'merger' then
    select coalesce(sum(c.amount), 0) into na
    from ul.claim c join ul.period p on p.tenant_id = c.tenant_id and p.period_id = c.period_id
    join ul.account_class a on a.tenant_id = c.tenant_id and a.account_id = c.account_id and a.tx_to is null
    where c.tenant_id = ul.t() and c.entity_id = v.entity_id and c.workspace_id is null and p.ends < v.effective
      and a.statement_class in ('asset','liability') and c.unit_id = (v.basis->>'from_unit_id')::int
      and c.scenario_id = (select scenario_id from ul.scenario where tenant_id = ul.t() and code = 'Actual' and application_id = v.application_id)
      and not exists (select 1 from ul.claim_retraction r where r.tenant_id = c.tenant_id and r.scenario_class = c.scenario_class
                      and r.fiscal_year = c.fiscal_year and r.claim_id = c.claim_id);
  end if;
  if v.kind = 'hyperinflation' then
    select count(*) into missing from ul.period p
    where p.tenant_id = ul.t() and p.grain = 'period' and p.ends >= v.effective
      and p.starts <= (select max(p2.ends) from ul.claim c join ul.period p2 on p2.tenant_id = c.tenant_id and p2.period_id = c.period_id
                       where c.tenant_id = ul.t() and c.entity_id = v.entity_id)
      and not exists (select 1 from ul.price_index i where i.tenant_id = ul.t() and i.unit_id = (v.basis->>'unit_id')::int and i.period_id = p.period_id);
  else
    xn := ul.closing_rate(v.application_id, (v.basis->>'from_unit_id')::int, prior) / ul.closing_rate(v.application_id, (v.basis->>'to_unit_id')::int, prior);
    x := split_part(v.basis->>'cross_rate', '/', 1)::numeric / nullif(split_part(v.basis->>'cross_rate', '/', 2), '')::numeric;
    x := coalesce(x, (v.basis->>'cross_rate')::numeric);
  end if;
  perform set_config('ul.clearance', v_caller, true);
  perform set_config('ul.entity_scope', coalesce(v_scope, ''), true);
  return query
    select 'basis', na <> (v.basis->>'net_assets_local')::numeric, (v.basis->>'net_assets_local')::numeric, na,
           'net assets of the merged entity before the date, as the claims say now' where v.kind = 'merger'
    union all
    select 'rate', ul.round_half_even(x, 12) <> ul.round_half_even(xn, 12), ul.round_half_even(x, 12), ul.round_half_even(xn, 12),
           'the frozen cross rate against the closing rates of the month before the date' where v.kind <> 'hyperinflation'
    union all
    select 'index', missing > 0, 0::numeric, missing::numeric, 'periods with no price index from the date to the latest claim'
    where v.kind = 'hyperinflation';
end $$;

-- The currency rule that must hold before a close (decision 45). Findings that block the period's consolidation:
--   unit_not_functional          claims of an entity in a unit that is not its functional currency at that period
--                                (the functional currency is the entity's currency attribute, changed from a date only
--                                by a functional_currency_change or merger event)
--   hyperinflation_not_declared  the entity's functional currency is listed as hyperinflationary and it has no
--                                hyperinflation event in force
--   price_index_missing          a hyperinflation event in force and no price index for the period
create function ul.currency_close_check(p_app int, p_period int, p_used_e int[] default null, p_used_p int[] default null,
                                        p_used_u int[] default null)
returns table (entity_id int, finding text, detail text) language plpgsql volatile as $$
declare v_caller text := coalesce(nullif(current_setting('ul.clearance', true), ''), 'internal');
        v_scope text := current_setting('ul.entity_scope', true); pe date;
begin
  select ends into pe from ul.period where tenant_id = ul.t() and period_id = p_period;
  perform set_config('ul.clearance', 'restricted', true);
  perform set_config('ul.entity_scope', 'all', true);
  return query
  with fc0 as (
    select ma.member_id e, u.unit_id u from ul.member_attr ma
    join ul.attr_definition ad on ad.tenant_id = ma.tenant_id and ad.attr_id = ma.attr_id and ad.code = 'currency'
    join ul.unit u on u.tenant_id = ma.tenant_id and u.code = ma.value #>> '{}'
    where ma.tenant_id = ul.t() and ma.tx_to is null),
  -- functional currency by entity and period: the attribute, then the latest event in force at the period's end
  fcp as (
    select p.period_id, f.e,
           coalesce((select (v.basis->>'to_unit_id')::int from ul.entity_event v where v.tenant_id = ul.t() and v.entity_id = f.e
                     and v.kind in ('merger','functional_currency_change') and v.effective <= p.ends order by v.effective desc limit 1), f.u) u
    from fc0 f cross join ul.period p where p.tenant_id = ul.t() and p.grain = 'period' and p.ends <= pe),
  -- the units each entity books in, read from the maintained TB totals and their unmerged log, not the claims
  -- (a scan of 3.7M claims cost 3 s on every consolidated read). A consolidated read passes the units of its own
  -- scenario, which it has just read with ul.tb_cells (decision 85: the second scan of the totals cost 1.1 s);
  -- called without them (close checks), every scenario's units are read here.
  used as (
    select distinct x.e, x.period_id, x.u from unnest(p_used_e, p_used_p, p_used_u) as x(e, period_id, u)
    join ul.period p on p.tenant_id = ul.t() and p.period_id = x.period_id
    where p_used_e is not null and p.ends <= pe
    union
    select distinct c.entity_id e, c.period_id, c.unit_id::int u from (
      select x.entity_id, x.period_id, x.account_id, x.unit_id from ul.tb_total x where x.tenant_id = ul.t() and x.n <> 0
      union all
      select w.entity_id, w.period_id, w.account_id, w.unit_id from ul.tb_write_log w where w.tenant_id = ul.t()) c
    join ul.account_class a on a.tenant_id = ul.t() and a.account_id = c.account_id and a.tx_to is null
    join ul.period p on p.tenant_id = ul.t() and p.period_id = c.period_id
    where p_used_e is null and p.ends <= pe and a.statement_class <> 'statistical')
  select x.e, 'unit_not_functional'::text, format('claims in unit %s in period %s; functional currency is unit %s', x.u, x.period_id, f.u)
  from used x join fcp f on f.e = x.e and f.period_id = x.period_id where x.u <> f.u
  union all
  select f.e, 'hyperinflation_not_declared', format('currency %s is hyperinflationary from %s; no hyperinflation event', f.u, h.from_date)
  from fcp f join ul.hyperinflationary_currency h on h.tenant_id = ul.t() and h.unit_id = f.u and h.from_date <= pe
  where f.period_id = p_period and exists (select 1 from used x where x.e = f.e)
    and not exists (select 1 from ul.entity_event v where v.tenant_id = ul.t() and v.entity_id = f.e and v.kind = 'hyperinflation'
                    and v.effective <= pe and (v.basis->>'unit_id')::int = f.u)
  union all
  select v.entity_id, 'price_index_missing', format('no price index for unit %s in period %s', v.basis->>'unit_id', p.period_id)
  from ul.entity_event v join ul.period p on p.tenant_id = ul.t() and p.grain = 'period' and p.ends >= v.effective and p.ends <= pe
  where v.tenant_id = ul.t() and v.kind = 'hyperinflation'
    and not exists (select 1 from ul.price_index i where i.tenant_id = ul.t() and i.unit_id = (v.basis->>'unit_id')::int and i.period_id = p.period_id);
  perform set_config('ul.clearance', v_caller, true);
  perform set_config('ul.entity_scope', coalesce(v_scope, ''), true);
end $$;

-- -------------------------------------------------------------------------------------------
-- E. Intercompany disputes (decision 47): a pair whose intercompany balances differ by more than a threshold gets a
-- dispute with an owner (the entity's controller by default, a responsibility link), a status and its age. The
-- difference is the database's own (ul.ic_pair_difference), never a figure someone records. A dispute is resolved only
-- when the difference is back under its threshold, or written off by a person other than its owner; an agent may
-- raise and comment, never resolve or write off. Every move is an append-only event.
-- -------------------------------------------------------------------------------------------
create table ic_dispute (
  tenant_id uuid not null, dispute_id uuid not null default gen_random_uuid(), application_id int not null,
  scenario_id int not null, entity_id int not null, partner_id int not null, period_id int not null,
  difference numeric not null, threshold numeric not null check (threshold >= 0), owner_id uuid not null,
  opened_on date not null, created_tx bigint not null,
  primary key (tenant_id, dispute_id),
  foreign key (tenant_id, entity_id) references member, foreign key (tenant_id, partner_id) references member,
  foreign key (tenant_id, owner_id) references principal, foreign key (tenant_id, created_tx) references commit_log,
  check (entity_id <> partner_id));
create trigger ic_dispute_append_only before update or delete on ic_dispute for each row execute function ul.append_only();
create table ic_dispute_event (
  tenant_id uuid not null, dispute_id uuid not null, seq int not null,
  status text not null check (status in ('open','investigating','agreed','resolved','written_off','comment')),
  actor_id uuid not null, on_date date not null, note text, difference numeric, tx bigint not null,
  primary key (tenant_id, dispute_id, seq),
  foreign key (tenant_id, dispute_id) references ic_dispute, foreign key (tenant_id, actor_id) references principal,
  foreign key (tenant_id, tx) references commit_log);
create trigger ic_dispute_event_append_only before update or delete on ic_dispute_event for each row execute function ul.append_only();

-- The difference between two entities' intercompany balances with each other at a period end, in the reporting
-- currency at each entity's closing rate (a receivable and the matching payable sum to zero when they agree).
create function ul.ic_pair_difference(p_app int, p_scenario int, p_period int, p_a int, p_b int) returns numeric
language plpgsql volatile as $$
declare v_caller text := coalesce(nullif(current_setting('ul.clearance', true), ''), 'internal');
        v_scope text := current_setting('ul.entity_scope', true); d numeric; pe date;
begin
  select ends into pe from ul.period where tenant_id = ul.t() and period_id = p_period;
  perform set_config('ul.clearance', 'restricted', true);
  perform set_config('ul.entity_scope', 'all', true);
  with cp as (select l.from_member_id cp, l.to_member_id e from ul.links_at(pe) l
              join ul.link_type t on t.tenant_id = ul.t() and t.link_type_id = l.link_type_id and t.semantic = 'equivalence')
  select coalesce(sum(c.amount * ul.closing_rate(p_app, c.unit_id, p_period, p_scenario)
                      * ul.unit_factor(c.unit_id, (select reporting_unit_id from ul.application
                                                   where tenant_id = ul.t() and application_id = p_app))), 0) into d
  from ul.claim c join ul.account_class a on a.tenant_id = c.tenant_id and a.account_id = c.account_id and a.tx_to is null
  join ul.period p on p.tenant_id = c.tenant_id and p.period_id = c.period_id
  join cp on cp.cp = c.counterparty_id
  where c.tenant_id = ul.t() and c.scenario_id = p_scenario and c.workspace_id is null and p.ends <= pe
    and a.consol_role in ('ic_receivable','ic_payable')
    and ((c.entity_id = p_a and cp.e = p_b) or (c.entity_id = p_b and cp.e = p_a))
    and not exists (select 1 from ul.claim_retraction x where x.tenant_id = c.tenant_id and x.scenario_class = c.scenario_class
                    and x.fiscal_year = c.fiscal_year and x.claim_id = c.claim_id);
  perform set_config('ul.clearance', v_caller, true);
  perform set_config('ul.entity_scope', coalesce(v_scope, ''), true);
  return d;
end $$;

create function ul.ic_dispute_open(p_app int, p_scenario int, p_period int, p_a int, p_b int, p_threshold numeric,
                                   p_actor uuid, p_on date, p_owner uuid default null) returns uuid language plpgsql as $$
declare id uuid := gen_random_uuid(); d numeric; o uuid; t bigint; pe date;
begin
  select ends into pe from ul.period where tenant_id = ul.t() and period_id = p_period;
  d := ul.ic_pair_difference(p_app, p_scenario, p_period, p_a, p_b);
  if abs(d) <= p_threshold then raise exception 'the intercompany difference (%) is within the threshold: nothing to dispute', ul.round_half_even(d, 2); end if;
  if exists (select 1 from ul.ic_dispute x where x.tenant_id = ul.t() and x.application_id = p_app and x.scenario_id = p_scenario
             and least(x.entity_id, x.partner_id) = least(p_a, p_b) and greatest(x.entity_id, x.partner_id) = greatest(p_a, p_b)
             and not exists (select 1 from ul.ic_dispute_event v where v.tenant_id = x.tenant_id and v.dispute_id = x.dispute_id
                             and v.status in ('resolved','written_off'))) then
    raise exception 'this pair already has an open dispute'; end if;
  -- the owner: as given, else the entity's controller (a responsibility link), else the partner's
  o := coalesce(p_owner, (select l.to_principal_id from ul.links_at(pe) l join ul.link_type lt on lt.tenant_id = ul.t()
                          and lt.link_type_id = l.link_type_id and lt.code = 'entity_controller' where l.from_member_id in (p_a, p_b)
                          order by l.from_member_id = p_a desc limit 1));
  if o is null then raise exception 'no owner: give one, or link a controller to the entity'; end if;
  t := ul.begin_commit(p_actor, 'input', sha256(convert_to(concat_ws(',', p_a, p_b, p_period, d), 'utf8')));
  insert into ul.ic_dispute (tenant_id, dispute_id, application_id, scenario_id, entity_id, partner_id, period_id, difference, threshold,
                             owner_id, opened_on, created_tx)
  values (ul.t(), id, p_app, p_scenario, p_a, p_b, p_period, d, p_threshold, o, p_on, t);
  insert into ul.ic_dispute_event values (ul.t(), id, 1, 'open', p_actor, p_on, null, d, t);
  return id;
end $$;

create function ul.ic_dispute_move(p_dispute uuid, p_status text, p_actor uuid, p_on date, p_note text default null,
                                   p_period int default null) returns int language plpgsql as $$
declare x ul.ic_dispute; last text; n int; d numeric; ak text; t bigint;
begin
  select * into x from ul.ic_dispute where tenant_id = ul.t() and dispute_id = p_dispute;
  if not found then raise exception 'no dispute %', p_dispute; end if;
  select status into last from ul.ic_dispute_event where tenant_id = ul.t() and dispute_id = p_dispute and status <> 'comment' order by seq desc limit 1;
  if last in ('resolved','written_off') then raise exception 'the dispute is closed (%)', last; end if;
  select kind into ak from ul.principal where tenant_id = ul.t() and principal_id = p_actor;
  if p_status in ('resolved','written_off','agreed') and ak = 'agent' then
    raise exception 'an AI agent cannot % an intercompany dispute',
      case p_status when 'resolved' then 'resolve' when 'written_off' then 'write off' else 'agree' end; end if;
  d := ul.ic_pair_difference(x.application_id, x.scenario_id, coalesce(p_period, x.period_id), x.entity_id, x.partner_id);
  if p_status = 'resolved' and abs(d) > x.threshold then
    raise exception 'the difference is still % minor units of the reporting currency (threshold %): correct the bookings, or write it off',
      ul.round_half_even(d, 2), x.threshold; end if;
  if p_status = 'written_off' and p_actor = x.owner_id then raise exception 'the owner of a dispute cannot write it off'; end if;
  if p_status = 'written_off' and coalesce(p_note, '') = '' then raise exception 'a write-off needs a reason'; end if;
  select coalesce(max(seq), 0) + 1 into n from ul.ic_dispute_event where tenant_id = ul.t() and dispute_id = p_dispute;
  t := ul.begin_commit(p_actor, 'input', sha256(convert_to(concat_ws(',', p_dispute, p_status, n), 'utf8')));
  insert into ul.ic_dispute_event values (ul.t(), p_dispute, n, p_status, p_actor, p_on, p_note, d, t);
  return n;
end $$;

-- Open disputes with their age at a date: status, owner, days open and the ageing bucket.
create function ul.ic_dispute_ageing(p_app int, p_as_of date)
returns table (dispute_id uuid, entity_id int, partner_id int, owner_id uuid, status text, opened_on date, days_open int,
               bucket text, difference numeric)
language sql stable as $$
  select x.dispute_id, x.entity_id, x.partner_id, x.owner_id, v.status, x.opened_on, (p_as_of - x.opened_on)::int,
         case when p_as_of - x.opened_on <= 30 then '0-30' when p_as_of - x.opened_on <= 60 then '31-60'
              when p_as_of - x.opened_on <= 90 then '61-90' else 'over 90' end, x.difference
  from ul.ic_dispute x
  cross join lateral (select status from ul.ic_dispute_event e where e.tenant_id = x.tenant_id and e.dispute_id = x.dispute_id
                      and e.status <> 'comment' and e.on_date <= p_as_of order by seq desc limit 1) v
  where x.tenant_id = ul.t() and x.application_id = p_app and x.opened_on <= p_as_of and v.status not in ('resolved','written_off') $$;

-- -------------------------------------------------------------------------------------------
-- F. Vendor industry packs (decision 51). An industry pack is shipped by the vendor as a release: a manifest (the pack's
-- declarations) whose sha256 the platform owner publishes in ul.vendor_pack_release, which no tenant role can write.
-- A tenant installs a published release on the universal default, then upgrades to a later one. Everything the pack
-- declares (link types, definitions) is owned by the vendor and names its pack: a tenant cannot change or replace it
-- outside an install of a published release of that pack, and an upgrade never touches what the tenant added.
-- -------------------------------------------------------------------------------------------
create table vendor_pack_release (
  pack_code text not null, version int not null check (version > 0), manifest_sha256 bytea not null,
  industry text not null, published_at timestamptz not null default now(),
  primary key (pack_code, version));
create table vendor_pack_install (
  tenant_id uuid not null, pack_code text not null, version int not null, manifest_sha256 bytea not null,
  installed_by uuid not null, tx bigint not null,
  primary key (tenant_id, pack_code, version),
  foreign key (pack_code, version) references vendor_pack_release,
  foreign key (tenant_id, installed_by) references principal, foreign key (tenant_id, tx) references commit_log);
create trigger vendor_pack_install_append_only before update or delete on vendor_pack_install
  for each row execute function ul.append_only();
alter table link_type add column vendor_pack text;
alter table definition add column vendor_pack text;

-- Starts the install of a published release in the current commit: the manifest must hash to the published one, the
-- version must be later than the one installed, and the installer must be a person.
create function ul.vendor_pack_begin(p_pack text, p_version int, p_manifest jsonb, p_actor uuid) returns void language plpgsql as $$
declare rel ul.vendor_pack_release; cur int; ak text; t bigint := nullif(current_setting('ul.tx', true), '')::bigint;
begin
  select kind into ak from ul.principal where tenant_id = ul.t() and principal_id = p_actor;
  if ak is distinct from 'person' then raise exception 'only a person installs a vendor pack'; end if;
  select * into rel from ul.vendor_pack_release where pack_code = p_pack and version = p_version;
  if not found then raise exception 'vendor pack % version % is not a published release', p_pack, p_version; end if;
  if rel.manifest_sha256 <> sha256(convert_to(p_manifest::text, 'utf8')) then
    raise exception 'vendor pack % version %: the manifest is not the published one', p_pack, p_version; end if;
  select max(version) into cur from ul.vendor_pack_install where tenant_id = ul.t() and pack_code = p_pack;
  if cur is not null and p_version <= cur then
    raise exception 'vendor pack % version % is installed; only a later version can be installed', p_pack, cur; end if;
  if t is null then raise exception 'a vendor pack is installed inside a commit'; end if;
  insert into ul.vendor_pack_install values (ul.t(), p_pack, p_version, rel.manifest_sha256, p_actor, t);
  perform set_config('ul.vendor_pack', p_pack, true);
end $$;

-- Vendor content changes only inside an install of its own pack (in this commit); a tenant definition may not take a
-- vendor pack definition's code.
create function ul.vendor_guard() returns trigger language plpgsql as $$
declare vp text := coalesce(new.vendor_pack, case when tg_op = 'UPDATE' then old.vendor_pack end); t bigint := nullif(current_setting('ul.tx', true), '')::bigint;
begin
  if vp is not null then
    if current_setting('ul.vendor_pack', true) is distinct from vp
       or not exists (select 1 from ul.vendor_pack_install i where i.tenant_id = new.tenant_id and i.pack_code = vp and i.tx = t) then
      raise exception '% % belongs to vendor pack %: it changes only with an install of a published release of that pack',
        tg_table_name, new.code, vp; end if;
    if new.owner <> 'vendor' then raise exception 'what a vendor pack declares is owned by the vendor'; end if;
  elsif tg_table_name = 'definition' then
    if exists (select 1 from ul.definition d where d.tenant_id = new.tenant_id and d.code = new.code
               and d.kind = (to_jsonb(new)->>'kind') and d.vendor_pack is not null and d.tx_to is null)
       and to_jsonb(new)->>'override_of' is null then
      raise exception 'definition % belongs to a vendor pack: extend it under another code, or override it explicitly', new.code; end if;
  end if;
  return new;
end $$;
create trigger vendor_guard before insert or update on link_type for each row execute function ul.vendor_guard();
create trigger vendor_guard before insert or update on definition for each row execute function ul.vendor_guard();
revoke insert, update, delete on vendor_pack_release from public;

-- =====================================================================================================
-- G. Runtime identity and the ledger API (decisions 53 to 61, taken from the review of schema v6).
-- =====================================================================================================
-- Two kinds of login reach the database:
--   the platform service ("app" role, decision 53): the engine, the loader and the builders. It is trusted: it sets
--       ul.tenant, ul.clearance and ul.entity_scope per request from its own authentication, so it is never
--       handed to a person, a BI tool or an integration.
--   every other login (members of "ledger_login"): a person, a service account or an agent with its own database
--       login, bound to one principal in ul.login_binding. It has no rights on ul or ul_cache at all, only EXECUTE
--       on the functions of schema ledger. Each of them starts by resolving the caller from session_user
--       (ul.bind_login): tenant, clearance from the principal, entity scope from the principal's responsibility
--       links (ul.entity_scope_for, the same derived security as everywhere else). Whatever the client set
--       before the call is overwritten. The functions run as ledger_owner, which is neither superuser nor table
--       owner, so the same row security as the service's (tenant, entity scope, sensitivity) applies inside them.
create table login_binding (
  login_name name primary key,
  tenant_id uuid not null, principal_id uuid not null, application_id int not null default 1,
  may_approve bool not null default false,
  unique (tenant_id, principal_id),
  foreign key (tenant_id, principal_id) references principal,
  foreign key (tenant_id, application_id) references application);

-- Decision 86 (supersedes the identity source of decision 53; 2026-12-19, Pentatope chose "Signed identity"): a
-- person also reaches the ledger through the platform's own front end, which holds one database login for everyone.
-- That login is a gateway (member of ledger_gateway). It is bound to no principal and can do nothing until it hands
-- the database a signed identity for the current transaction: ledger.assume(token). The token is
--   base64(payload) "." hex(hmac_sha256(base64 payload, key secret))
--   payload = {"key": key id, "login": a login_binding name, "iat": issued (epoch s), "exp": expires, "nonce": uuid}
-- The database verifies it with the gateway's key (ul.gateway_key; no one but ledger_owner reads it): the signature,
-- the key's gateway and tenant, an expiry no more than two minutes after issue and not passed, and a nonce never
-- seen before (ul.gateway_assertion, append-only: a replayed token is refused by its primary key). The verified
-- login is kept against this backend and this transaction id, never in a setting the client could write, so it
-- ends with the transaction. Everything after that is decision 53 unchanged: bind_login resolves the binding,
-- tenant, clearance, read and write scope from the principal, and the client's own settings are overwritten.
-- Logins of their own (ledger_login members that are not gateways) still resolve from session_user.
-- The nonce is written by the transaction that uses it, so a transaction rolled back leaves no trace: the gateway
-- commits every transaction it opens, reads included, so that every token it presents is spent (section 12).
create extension if not exists pgcrypto with schema public;   -- hmac(), for decision 86
create table gateway_key (
  key_id text primary key,
  gateway_login name not null,                    -- the one gateway login that may use this key
  only_tenant uuid,                               -- null: any tenant; set: logins of this tenant only (not tenant_id:
                                                  -- the key is the gateway's, across tenants, so no tenant policy)
  secret bytea not null check (length(secret) >= 32),
  active bool not null default true,
  created_at timestamptz not null default now());
create table gateway_assertion (
  nonce uuid primary key,                         -- a token is accepted once, ever
  key_id text not null references gateway_key,
  login_name name not null, issued_at timestamptz not null, expires_at timestamptz not null,
  backend_pid int not null, xid xid8 not null, accepted_at timestamptz not null default now());
create index gateway_assertion_live on gateway_assertion (xid, backend_pid);
create trigger gateway_assertion_append_only before update or delete on gateway_assertion for each row execute function ul.append_only();

-- The login this call acts as: the verified identity for a gateway, session_user for everyone else.
create function ul.caller_login() returns name language plpgsql stable
set search_path = pg_catalog, ul as $$
declare v name;
begin
  if not pg_has_role(session_user, 'ledger_gateway', 'member') then return session_user; end if;
  -- decision 110: the assertion must have been written by this very transaction (now() is its start time), so a row
  -- left by another cluster's transaction with the same (xid, pid) after a restore is never taken for this one
  select a.login_name into v from ul.gateway_assertion a
  where a.xid = pg_current_xact_id_if_assigned() and a.backend_pid = pg_backend_pid() and a.accepted_at = now();
  return v;                                       -- null: no verified identity in this transaction
end $$;

-- Verifies a gateway's token and records the identity for this transaction. Raises on anything wrong.
create function ul.assume_identity(p_token text) returns name language plpgsql
set search_path = pg_catalog, ul as $$
declare v_payload text; v_sig text; j jsonb; k ul.gateway_key; t uuid; v_iat timestamptz; v_exp timestamptz;
        v_nonce uuid; v_login name; v_rand bytea;
begin
  if not pg_has_role(session_user, 'ledger_gateway', 'member') then
    raise exception 'login % is not a gateway: it acts as itself', session_user; end if;
  if p_token is null or p_token !~ '^[A-Za-z0-9+/=]+\.[0-9a-f]{64}$' then raise exception 'identity token is malformed'; end if;
  v_payload := split_part(p_token, '.', 1); v_sig := split_part(p_token, '.', 2);
  begin j := convert_from(decode(v_payload, 'base64'), 'utf8')::jsonb;
  exception when others then raise exception 'identity token is malformed'; end;
  select * into k from ul.gateway_key where key_id = j->>'key';
  if k.key_id is null or not k.active then raise exception 'identity token is signed with an unknown or retired key'; end if;
  if k.gateway_login <> session_user then raise exception 'identity token key belongs to another gateway'; end if;
  -- the signature first: nothing in the payload is believed before it is checked. Decision 110: compared in constant
  -- time, as HMACs of both under a key made for this call, so the time taken says nothing about the right signature
  v_rand := public.gen_random_bytes(32);
  if public.hmac(public.hmac(convert_to(v_payload, 'utf8'), k.secret, 'sha256'), v_rand, 'sha256')
     <> public.hmac(decode(v_sig, 'hex'), v_rand, 'sha256') then
    raise exception 'identity token signature does not verify' using errcode = 'UL403'; end if;
  begin
    v_iat := to_timestamp((j->>'iat')::numeric); v_exp := to_timestamp((j->>'exp')::numeric);
    v_nonce := (j->>'nonce')::uuid; v_login := j->>'login';
  exception when others then raise exception 'identity token is malformed'; end;
  if v_login is null or v_nonce is null or v_iat is null or v_exp is null then raise exception 'identity token is malformed'; end if;
  if v_exp <= v_iat or v_exp - v_iat > interval '2 minutes' then raise exception 'identity token lifetime must be at most two minutes'; end if;
  if v_iat > clock_timestamp() + interval '30 seconds' then raise exception 'identity token is issued in the future'; end if;
  if v_exp <= clock_timestamp() then raise exception 'identity token has expired'; end if;
  if exists (select 1 from ul.gateway_assertion where xid = pg_current_xact_id() and backend_pid = pg_backend_pid()) then
    raise exception 'this transaction already acts for a verified identity'; end if;
  if exists (select 1 from ul.gateway_assertion where nonce = v_nonce) then raise exception 'identity token has already been used'; end if;
  -- decision 110: a token names the transaction it was made for (pg_current_xact_id() in the payload, as "xid"), so a
  -- token from a transaction that rolled back (its nonce never written) cannot be presented in another one
  if j->>'xid' is null or j->>'xid' <> pg_current_xact_id()::text then
    raise exception 'identity token was made for another transaction' using errcode = 'UL403'; end if;
  -- recorded first, so the binding policy shows this login's own row (and nothing else); any refusal below undoes it
  insert into ul.gateway_assertion (nonce, key_id, login_name, issued_at, expires_at, backend_pid, xid)
  values (v_nonce, k.key_id, v_login, v_iat, v_exp, pg_backend_pid(), pg_current_xact_id());
  -- the login must be bound, and inside the key's tenant when the key has one
  perform set_config('ul.tenant', '00000000-0000-0000-0000-000000000000', true);
  select l.tenant_id into t from ul.login_binding l where l.login_name = v_login;
  if t is null then raise exception 'identity token names a login that is not bound'; end if;
  if k.only_tenant is not null and k.only_tenant <> t then raise exception 'identity token key is not for that tenant'; end if;
  if exists (select 1 from pg_roles r where r.rolname = v_login and pg_has_role(r.oid, 'ledger_gateway', 'member')) then
    raise exception 'a gateway cannot assume a gateway'; end if;
  return v_login;
exception when unique_violation then raise exception 'identity token has already been used';
end $$;

-- Decision 63 (from the schema v7 review): no superuser code on the way in. bind_login runs as the caller of the
-- ledger function, that is as ledger_owner, and finds the binding through a policy that shows a login its own row
-- before any tenant is set (login_binding_access, section H). Clearance comes from the principal; the read scope and
-- the write scope come from the principal's responsibility links and their access exceptions (decision 67).
-- Decision 86: the login is ul.caller_login(), the verified identity when the caller is a gateway.
create function ul.bind_login() returns ul.login_binding language plpgsql
set search_path = pg_catalog, ul as $$
declare b ul.login_binding; c text; me name := ul.caller_login();
begin
  if me is null then raise exception 'gateway login % has no verified identity in this transaction (call ledger.assume first)', session_user; end if;
  perform set_config('ul.tenant', '00000000-0000-0000-0000-000000000000', true);
  select l.* into b from ul.login_binding l where l.login_name = me;
  if b.login_name is null then raise exception 'login % is not bound to an active principal', me; end if;
  perform set_config('ul.tenant', b.tenant_id::text, true);
  select clearance into c from ul.principal where tenant_id = b.tenant_id and principal_id = b.principal_id and active;
  if c is null then raise exception 'login % is not bound to an active principal', me; end if;
  perform set_config('ul.clearance', c, true);
  perform set_config('ul.as_person', 'on', true);     -- decision 122: a login always reads as a person
  if exists (select 1 from ul.principal where tenant_id = b.tenant_id and principal_id = b.principal_id and kind = 'agent') then
    -- decision 72: an agent reads only where it may explain, and writes nowhere (it proposes)
    perform set_config('ul.entity_scope', ul.scope_and(ul.entity_scope_for(b.principal_id, b.application_id),
                                                       ul.agent_scope_for(b.principal_id, b.application_id, 'explain')), true);
    perform set_config('ul.entity_write_scope', '{}', true);
  else
    perform set_config('ul.entity_scope', ul.entity_scope_for(b.principal_id, b.application_id), true);
    perform set_config('ul.entity_write_scope', ul.entity_write_scope_for(b.principal_id, b.application_id), true);
  end if;
  perform set_config('ul.tx', '', true);
  return b;
end $$;

-- Decision 54: every write through the API carries the caller's request id. A retry with the same id and the
-- same body gets the same commit back; the same id with another body, or from another principal, is refused.
-- The receipt holds the body the commit's payload hash was taken from, so an audit can check both.
create table receipt (
  tenant_id uuid not null, request_id uuid not null, tx bigint not null, body jsonb not null,
  primary key (tenant_id, request_id), unique (tenant_id, tx),
  foreign key (tenant_id, tx) references commit_log);
create trigger receipt_append_only before update or delete on receipt for each row execute function ul.append_only();
-- One decision per proposal (decision 61), and what it was (decision 71): accepted as proposed, modified (the
-- approver booked other lines; diff holds each changed line before and after), or rejected, with a reason code.
-- Over time these give a measured acceptance rate per agent and model version (ul.v_agent_accuracy).
create table proposal_decision (
  tenant_id uuid not null, proposal_request uuid not null, decided_tx bigint not null,
  outcome text not null default 'accepted' check (outcome in ('accepted', 'modified', 'rejected')),
  reason_code text check (reason_code in ('correct', 'wrong_amount', 'wrong_account', 'wrong_entity', 'wrong_period',
                                          'wrong_dimension', 'duplicate', 'not_needed', 'policy', 'checks_overridden', 'other')),
  note text, diff jsonb, decided_by uuid not null,
  checks jsonb,                                   -- the checks as they were when it was approved (decision 73)
  primary key (tenant_id, proposal_request),
  foreign key (tenant_id, proposal_request) references receipt,
  foreign key (tenant_id, decided_tx) references receipt (tenant_id, tx),
  foreign key (tenant_id, decided_by) references principal,
  check (outcome = 'accepted' or reason_code is not null),
  check ((outcome = 'modified') = (diff is not null)));
create trigger proposal_decision_append_only before update or delete on proposal_decision for each row execute function ul.append_only();

-- Decision 55: a claim, a retraction or a receipt is written only under a commit opened in the same database
-- transaction and not yet sealed. Checked once per statement over the rows it wrote (cheap for bulk loads).
create function ul.live_tx_rows() returns trigger language plpgsql as $$
declare bad bigint;
begin
  select n.tx into bad from (select distinct tenant_id, tx from new_rows) n
  where not exists (select 1 from ul.commit_log l join ul.tenant t on t.tenant_id = l.tenant_id
                    where l.tenant_id = n.tenant_id and l.tx = n.tx and l.xid = pg_current_xact_id()
                      and l.chain_hash is null and l.tx > t.sealed_tx)
  limit 1;
  if bad is not null then
    raise exception 'commit % is not open in this transaction: rows are written only under a commit begun in the same transaction and not yet sealed', bad; end if;
  return null;
end $$;
create trigger claim_live_tx after insert on claim referencing new table as new_rows for each statement execute function ul.live_tx_rows();
create trigger claim_retraction_live_tx after insert on claim_retraction referencing new table as new_rows for each statement execute function ul.live_tx_rows();
create trigger receipt_live_tx after insert on receipt referencing new table as new_rows for each statement execute function ul.live_tx_rows();

-- Decision 56: keys the v2 draft left out. A claim's model belongs to its application, and its journal and
-- workspace exist. The calculation cache keeps one row per workspace (the main line's null counts as one value).
alter table claim add constraint claim_model_fk foreign key (tenant_id, application_id, model_id) references model (tenant_id, application_id, model_id);
alter table claim add constraint claim_journal_fk foreign key (tenant_id, journal_id) references journal;
alter table claim add constraint claim_workspace_fk foreign key (tenant_id, workspace_id) references workspace;
alter table ul_cache.calc_cache drop constraint calc_cache_pkey;   -- its identity index is made with decision 122's columns (decision 84)

-- Decision 61: a journal balances when, in every entity, book and unit it touches, its live lines (retractions
-- taken out) sum to zero, and it has at least two lines. An empty journal does not balance (v2 said it did).
create or replace function ul.journal_balanced(p_journal uuid) returns bool language sql stable as $$
  select coalesce(bool_and(s = 0), false) and coalesce(sum(n), 0) >= 2 from (
    select sum(c.amount) s, count(*) n from ul.claim c
    where c.tenant_id = ul.t() and c.journal_id = p_journal and c.workspace_id is null
      and not exists (select 1 from ul.claim_retraction r where r.tenant_id = c.tenant_id and r.scenario_class = c.scenario_class
                      and r.fiscal_year = c.fiscal_year and r.claim_id = c.claim_id)
    group by c.scenario_id, c.period_id, c.entity_id, c.book_id, c.unit_id) q $$;

-- Decision 60: which way is better for an account: +1 when more is better (revenue, in its natural sign),
-- -1 when less is better (expense), null where better or worse is not a property of the account (balance sheet,
-- statistics: a person says which way they want it).
create function ul.benefit_sign(p_account int) returns int language sql stable as $$
  select case c.statement_class when 'revenue' then 1 when 'expense' then -1 end
  from ul.account_class c where c.tenant_id = ul.t() and c.account_id = p_account and c.tx_to is null $$;

-- Decision 58: split a signed integer total by weights so the parts are integers that add up to it exactly
-- (largest remainder; ties go to the earlier position).
-- Decision 98: when two parts have the same remainder, the extra unit goes by the part's stable key (p_keys: a member
-- code, a period label, a target's coordinates), never by where it sits in the list, so the same split asked in another
-- order gives every part the same amount. With no keys (or equal keys) the position decides, as before.
create function ul.spread(p_total bigint, p_weights numeric[], p_keys text[] default null) returns table (position_no int, amount bigint)
language plpgsql immutable as $$
begin
  if p_keys is not null and cardinality(p_keys) <> cardinality(p_weights) then raise exception 'spread needs one key for each weight'; end if;
  if p_total is null or coalesce(cardinality(p_weights), 0) = 0 or exists (select 1 from unnest(p_weights) w where w is null or w < 0)
     or (select sum(w) from unnest(p_weights) w) = 0 then
    raise exception 'spread needs non-negative weights that do not all equal zero'; end if;
  return query
  with a as (select i::int i, abs(p_total::numeric) * w prod, sum(w) over () den from unnest(p_weights) with ordinality t(w, i)),
  q as (select i, floor(prod / den) base, prod / den - floor(prod / den) rem from a),
  r as (select i, base, row_number() over (order by rem desc, p_keys[i], i) k, abs(p_total) - sum(base) over () short from q)
  select i, (sign(p_total) * (base + case when k <= short then 1 else 0 end))::bigint from r order by i;
end $$;

-- Decision 195 (metadata catalogue C0): a member's measure type, default unit and default rollup are platform
-- attributes (no dimension: every member may carry them); their dated rows override what the member was created with.
alter table attr_definition alter column dim_id drop not null;
create unique index attr_definition_platform on attr_definition (tenant_id, code) where dim_id is null;

-- The value of a member's platform property valid on p_date, as known now: its dated row, else what it was created with.
create function ul.member_prop(p_member int, p_prop text, p_date date default current_date) returns text language sql stable as $$
  select coalesce(
    (select a.value #>> '{}' from ul.member_attr a join ul.attr_definition d on d.tenant_id = a.tenant_id and d.attr_id = a.attr_id
     where a.tenant_id = ul.t() and a.member_id = p_member and d.dim_id is null and d.code = p_prop and a.model_id is null
       and a.tx_to is null and a.valid @> p_date),
    (select case p_prop when 'measure_type' then m.measure_type when 'default_rollup' then m.agg_op
                        when 'default_unit' then (select u.code from ul.unit u where u.tenant_id = m.tenant_id and u.unit_id = m.default_unit_id) end
     from ul.member m where m.tenant_id = ul.t() and m.member_id = p_member)) $$;

-- A line of the API, in codes: {"scenario", "period", "entity", "account", "amount" (integer, minor units)} and
-- optionally "flow" (F_MVT), "origin", "counterparty", "book", "unit" and "dims" ({dimension code: member code}).
-- Resolved to the claim it would write. The unit is the entity's currency for a money account, else the account's
-- default unit; a unit given in the line must be that one. Unknown codes are refused, never guessed.
-- p_cell_value (decision 91): the cell of a text, date or list value, which carries no amount and no unit
-- The unit a line at this entity and account is booked in: the account's own unit, or for money and prices the
-- entity's currency (decision 76). Null when the account holds no amounts. ul.api_line books by it; ledger.grid_view
-- (decision 155) gives an empty row of a form the unit its first value will have.
create function ul.line_unit(p_entity int, p_account int) returns text language sql stable as $$
  -- decision 195: an account's measure type and default unit are read as they are valid today (ul.member_prop)
  select case when ul.member_prop(m.member_id, 'measure_type') in ('money', 'price') then
                (select v2.value #>> '{}' from ul.member_attr v2 join ul.attr_definition ad on ad.tenant_id = v2.tenant_id and ad.attr_id = v2.attr_id and ad.code = 'currency'
                  where v2.tenant_id = ul.t() and v2.member_id = p_entity and v2.tx_to is null)
              when ul.member_prop(m.member_id, 'measure_type') in ('none', 'text', 'date', 'list') then null
              else ul.member_prop(m.member_id, 'default_unit') end
  from ul.member m where m.tenant_id = ul.t() and m.member_id = p_account $$;

create function ul.api_line(p_app int, p_line jsonb, p_default_origin text, p_cell_value bool default false) returns ul.claim language plpgsql stable as $$
declare f ul.claim; d record; k text; v text; mem int; meas text; cur text;
begin
  if jsonb_typeof(p_line) <> 'object' then raise exception 'a line is an object'; end if;
  if p_cell_value then p_line := p_line || '{"amount": 1}'; end if;
  if jsonb_typeof(p_line->'amount') <> 'number' or (p_line->>'amount')::numeric <> trunc((p_line->>'amount')::numeric)
     or (p_line->>'amount')::numeric = 0 then
    raise exception 'a line needs a non-zero integer amount in minor units'; end if;
  f.tenant_id := ul.t(); f.application_id := p_app; f.amount := (p_line->>'amount')::bigint;
  select s.scenario_id, s.scenario_class into f.scenario_id, f.scenario_class from ul.scenario s
   where s.tenant_id = ul.t() and s.application_id = p_app and s.code = p_line->>'scenario';
  if f.scenario_id is null then raise exception 'no scenario %', p_line->>'scenario'; end if;
  select p.period_id, p.fiscal_year into f.period_id, f.fiscal_year from ul.period p join ul.application a on a.tenant_id = p.tenant_id and a.calendar_id = p.calendar_id
   where p.tenant_id = ul.t() and a.application_id = p_app and p.label = p_line->>'period' and p.grain = 'period';
  if f.period_id is null then raise exception 'no period %', p_line->>'period'; end if;
  if p_line ? 'model' then
    -- decision 75: a line may name the component model it is typed into (Workforce, Revenue ...); the claim trigger then
    -- checks that the model holds the account as input
    select m.model_id into f.model_id from ul.model m where m.tenant_id = ul.t() and m.application_id = p_app and m.code = p_line->>'model';
    if f.model_id is null then raise exception 'no model %', p_line->>'model'; end if;
  else
    select m.model_id into f.model_id from ul.model m where m.tenant_id = ul.t() and m.application_id = p_app
     order by (m.kind = case when f.scenario_class = 'actual' then 'close' else 'plan' end) desc, m.model_id limit 1;
  end if;
  for d in select dd.dim_id, dd.code, dd.role, dd.slot from ul.dim dd where dd.tenant_id = ul.t() and dd.application_id = p_app and dd.role <> 'derived' loop
    v := case d.role when 'entity' then p_line->>'entity' when 'account' then p_line->>'account'
                     when 'flow' then coalesce(p_line->>'flow', 'F_MVT') when 'origin' then coalesce(p_line->>'origin', p_default_origin)
                     when 'counterparty' then p_line->>'counterparty' when 'book' then p_line->>'book'
                     else p_line->'dims'->>d.code end;
    if v is null then continue; end if;
    select member_id into mem from ul.member where tenant_id = ul.t() and dim_id = d.dim_id and code = v;
    if mem is null then raise exception 'no member % in %', v, d.code; end if;
    case d.role
      when 'entity' then f.entity_id := mem; when 'account' then f.account_id := mem; when 'flow' then f.flow_id := mem;
      when 'origin' then f.origin_id := mem; when 'counterparty' then f.counterparty_id := mem; when 'book' then f.book_id := mem;
      else case d.slot when 1 then f.d1 := mem; when 2 then f.d2 := mem; when 3 then f.d3 := mem;
                       when 4 then f.d4 := mem; when 5 then f.d5 := mem; when 6 then f.d6 := mem;
                       when 7 then f.d7 := mem; when 8 then f.d8 := mem; when 9 then f.d9 := mem; when 10 then f.d10 := mem; end case;
    end case;
  end loop;
  for k in select jsonb_object_keys(coalesce(p_line->'dims', '{}')) loop
    if not exists (select 1 from ul.dim where tenant_id = ul.t() and application_id = p_app and code = k and role = 'custom') then
      raise exception 'no booked dimension %', k; end if;
  end loop;
  if num_nonnulls(f.entity_id, f.account_id, f.flow_id, f.origin_id) < 4 then raise exception 'a line needs entity, account, flow and origin'; end if;
  if p_cell_value then f.amount := null; return f; end if;
  meas := ul.member_prop(f.account_id, 'measure_type');
  if meas in ('none', 'text', 'date', 'list') then raise exception 'account % holds no amounts', p_line->>'account'; end if;
  cur := ul.line_unit(f.entity_id, f.account_id);   -- a price (money per unit, decision 76) is in the entity's currency too
  if p_line ? 'unit' and p_line->>'unit' is distinct from cur then raise exception 'unit % is not the account''s unit %', p_line->>'unit', cur; end if;
  select unit_id into f.unit_id from ul.unit where tenant_id = ul.t() and code = cur;
  if f.unit_id is null then raise exception 'no unit for this line'; end if;
  return f;
end $$;

-- The sensitivity a line's grain carries (the claim trigger sets the same on insert): the most sensitive booked
-- dimension it names.
create function ul.line_sensitivity(f ul.claim) returns text language sql stable as $$
  select coalesce((select d.sensitivity from ul.dim d where d.tenant_id = ul.t() and d.application_id = f.application_id and d.role = 'custom'
                    and ((d.slot = 1 and f.d1 is not null) or (d.slot = 2 and f.d2 is not null) or (d.slot = 3 and f.d3 is not null)
                      or (d.slot = 4 and f.d4 is not null) or (d.slot = 5 and f.d5 is not null) or (d.slot = 6 and f.d6 is not null)
                      or (d.slot = 7 and f.d7 is not null) or (d.slot = 8 and f.d8 is not null) or (d.slot = 9 and f.d9 is not null)
                      or (d.slot = 10 and f.d10 is not null))
                   order by ul.sensitivity_rank(d.sensitivity) desc limit 1), 'none') $$;

create function ul.member_code(p_member int) returns text language sql stable as $$
  select case when p_member >= 0 then (select code from ul.member where tenant_id = ul.t() and member_id = p_member)
              -- decision 182: a derived tree's node, attribute:value
              else (select a.code || ':' || (a.allowed->>((-p_member - 1) % 10000)) from ul.attr_definition a
                    where a.tenant_id = ul.t() and a.attr_id = (-p_member - 1) / 10000) end $$;
-- a member of a dimension, or a derived tree's node, by its code
create function ul.tree_node(p_dim int, p_code text) returns int language sql stable as $$
  select coalesce((select member_id from ul.member where tenant_id = ul.t() and dim_id = p_dim and code = p_code),
    (select -(a.attr_id * 10000 + (e.i - 1)::int + 1) from ul.attr_definition a cross join lateral jsonb_array_elements_text(a.allowed) with ordinality e(x, i)
     where a.tenant_id = ul.t() and a.dim_id = p_dim and a.data_type = 'list' and a.code || ':' || e.x = p_code limit 1)) $$;

create function ul.scope_covers(p_scope text, p_entity int) returns bool language sql immutable as $$
  select p_scope = 'all' or p_entity = any (coalesce(nullif(p_scope, '')::int[], '{}'::int[])) $$;

-- Trusted verification for an operator: the hash chain holds, nothing at or below the seal lacks a hash, and
-- every receipt's body is what its commit's payload hash was taken from.
create function ul.audit_ok() returns bool language sql stable as $$
  select ul.verify_chain() is null and not exists (
    select 1 from ul.commit_log c join ul.tenant t on t.tenant_id = c.tenant_id left join ul.receipt r on r.tenant_id = c.tenant_id and r.tx = c.tx
    where c.tenant_id = ul.t() and ((c.tx <= t.sealed_tx and c.chain_hash is null) or (r.tx is not null and sha256(jsonb_send(r.body)) <> c.payload_hash))) $$;

create schema ledger;

-- Decision 86: the gateway's one call before any other in a transaction. Returns the login it now acts as.
create function ledger.assume(p_token text) returns name language plpgsql security definer
set search_path = pg_catalog, ul, pg_temp as $$ begin return ul.assume_identity(p_token); end $$;

-- Write. operation:
--   input          plan, forecast or what-if numbers, booked now (never an actual: decision 61)
--   propose        a journal: balanced lines, nothing booked yet
--   propose_input  plan, forecast or what-if numbers proposed for a person to approve (decision 72: how an agent
--                  plans or allocates)
--   approve        lines = [proposal request id]: a person allowed to approve, not its author, books it (a journal as a
--                  topside journal, proposed input as input). evidence may hold other lines ("lines"): the outcome is
--                  then modified, with the difference, and a reason_code is needed. If the checks fail now, the
--                  approver must give reason_code checks_overridden (decision 73)
--   reject         lines = [proposal request id]: evidence holds reason_code and an optional note (decision 71)
--   retract        lines = [{claim_id, reason}]: the caller's own kind of input, never a journal line
-- evidence (decision 70): for an agent's proposal it is required: model_version, prompt_sha256 and context_sha256
-- (64 hex characters each) and the sources it relied on: {"claims": [claim ids], "cells": [{"scenario", "period",
-- "cell": {dimension: member}, "amount"}]}. Every claim cited must be one the agent can read, and every cell cited
-- must show that amount in the ledger now; otherwise the proposal is refused (a wrong figure or a made-up source).
-- The evidence is part of the receipt's body, so it is in the commit's hash. An agent may only propose, within its
-- capabilities (decision 72). Returns the commit.
-- Decision 107: every read-modify-write edit of the ledger API holds an exclusive transaction lock per edit key (tenant,
-- scenario, entity, account) from before it reads until it commits, taken in one sorted set so two editors never deadlock. A
-- second spread of the same parent waits for the first, then reads what the first wrote: the parent ends at a value one
-- of them typed, never at both added (100 spread to 150 and to 200 used to end at 250). Coarse on purpose: planning edits
-- are interactive and few; a load that inserts claims directly takes none.
create function ul.lock_edit_keys(p_keys text[]) returns void language plpgsql as $$
declare k text;
begin
  for k in select distinct x from unnest(p_keys) x where x is not null order by 1 loop
    perform pg_advisory_xact_lock(hashtextextended('ul.edit:' || k, 0));
  end loop;
end $$;
create function ul.edit_key(p_tenant uuid, p_scenario int, p_entity int, p_account int) returns text language sql immutable as $$
  select p_tenant::text || ':' || p_scenario || ':' || p_entity || ':' || p_account $$;
create function ul.role_member(p_app int, p_role text, p_code text) returns int language sql stable as $$
  select m.member_id from ul.member m join ul.dim d on d.tenant_id = m.tenant_id and d.dim_id = m.dim_id
  where m.tenant_id = ul.t() and d.application_id = p_app and d.role = p_role and m.code = p_code $$;
-- the edit keys of API lines or cells (amount or not), resolved as the write would resolve them
create function ul.edit_keys(p_tenant uuid, p_app int, p_lines jsonb, p_cell_value bool default false) returns text[] language plpgsql as $$
declare x jsonb; f ul.claim; out text[] := '{}';
begin
  for x in select * from jsonb_array_elements(p_lines) loop
    if x ? 'claim_id' then continue; end if;
    f := ul.api_line(p_app, x - 'amount' || '{"amount": 1}', 'O_LEDGER', p_cell_value);
    out := out || ul.edit_key(p_tenant, f.scenario_id, f.entity_id, f.account_id);
  end loop;
  return out;
end $$;
-- Decision 108: refusals of the ledger API carry a SQLSTATE of their own, so a caller (the gateway) maps them without
-- reading the message: UL403 forbidden, UL409 conflict, UL422 a request id reused with another body, UL423 locked.
-- DETAIL carries JSON with the cell or line and, for a conflict, the newest commit.

-- Decision 116: fresh statistics after a bulk load. A load of thousands of claims into a year's table is read at once
-- (a calculation, a consolidation), and the planner would read it with the statistics of the empty table until the
-- autovacuum gets to it. Only the table owner may ANALYZE, and the service owns no tables, so this one function runs
-- as the owner. It is the second definer function in ul, and as narrow as the first: it takes a claim class and years,
-- builds the names itself, analyzes only claim year tables that exist, and returns how many it analyzed.
create function ul.analyze_claims(p_class text, p_years smallint[]) returns int language plpgsql security definer
set search_path = pg_catalog, ul, pg_temp as $$
declare y smallint; n int := 0;
begin
  if p_class is null or p_class not in ('actual', 'plan', 'forecast', 'whatif') then raise exception 'no claim class %', p_class; end if;
  foreach y in array coalesce(p_years, '{}') loop
    if exists (select 1 from pg_class where relname = 'claim_' || p_class || '_' || y and relnamespace = 'ul'::regnamespace) then
      execute format('analyze ul.%I', 'claim_' || p_class || '_' || y);
      n := n + 1;
    end if;
  end loop;
  return n;
end $$;

-- Decision 114: one save holds at most 5,000 cells (lines). A paste of 10,000 cells is two saves, not one transaction
-- that holds its locks and the gateway's request for minutes. The cap lives here, in the record, so every caller meets it.
create function ul.cells_cap() returns int language sql immutable as $$ select 5000 $$;
create function ul.check_cells_cap(p_items jsonb, p_what text) returns void language plpgsql immutable as $$
begin
  if jsonb_typeof(p_items) = 'array' and jsonb_array_length(p_items) > ul.cells_cap() then
    raise exception using errcode = 'UL413', message = format('a save holds at most %s %s; this one has %s. Split it into several saves.',
          ul.cells_cap(), p_what, jsonb_array_length(p_items)),
          detail = jsonb_build_object('limit', ul.cells_cap(), 'count', jsonb_array_length(p_items))::text;
  end if;
end $$;

create function ledger.submit(p_request uuid, p_operation text, p_lines jsonb, p_evidence jsonb default null) returns bigint
language plpgsql security definer set search_path = pg_catalog, ul, pg_temp as $$
declare b ul.login_binding := ul.bind_login(); author ul.login_binding; v_kind text; v_body jsonb; prev record;
        n bigint; x jsonb; f ul.claim; first ul.claim; jid uuid; author_scope text; author_clear text; cnstr text;
        rr record; rows ul.claim[] := '{}'; v_prop jsonb; v_prop_op text; v_book jsonb; v_cap text; v_chk jsonb;
        v_outcome text := 'accepted'; v_diff jsonb; v_reason text := p_evidence->>'reason_code'; author_kind text;
        v_i int := 0; v_plan ul.claim[] := '{}'; v_plan_n int[] := '{}'; cv record; v_bad bigint;
begin
  if p_request is null or p_operation is null or p_operation not in ('input', 'propose', 'propose_input', 'approve', 'reject', 'retract')
     or jsonb_typeof(p_lines) is distinct from 'array' or jsonb_array_length(p_lines) = 0
     or (p_evidence is not null and jsonb_typeof(p_evidence) <> 'object') then
    raise exception 'submit needs a request id, an operation (input, propose, propose_input, approve, reject, retract), a non-empty array of lines and, if any, evidence as an object'; end if;
  perform ul.check_cells_cap(p_lines, 'lines');
  select p.kind into v_kind from ul.principal p where p.tenant_id = b.tenant_id and p.principal_id = b.principal_id;
  if v_kind = 'agent' and p_operation not in ('propose', 'propose_input') then raise exception 'an AI agent may only propose' using errcode = 'UL403'; end if;
  v_body := jsonb_build_object('op', p_operation, 'lines', p_lines, 'request', p_request);
  if p_evidence is not null then v_body := v_body || jsonb_build_object('evidence', p_evidence); end if;
  -- a retry: the same request, body and caller get the same commit back
  select r.body, r.tx, l.actor_id into prev from ul.receipt r join ul.commit_log l on l.tenant_id = r.tenant_id and l.tx = r.tx
   where r.tenant_id = b.tenant_id and r.request_id = p_request;
  if found then
    if prev.body - 'approved_lines' is distinct from v_body or prev.actor_id <> b.principal_id then
      raise exception 'request % was already used for another submission', p_request using errcode = 'UL422'; end if;
    return prev.tx;
  end if;
  begin
    if p_operation in ('approve', 'reject') then
      if v_kind <> 'person' or not b.may_approve or jsonb_array_length(p_lines) <> 1 then
        raise exception 'only a person allowed to approve approves or rejects, one proposal at a time'; end if;
      select r.body, l.actor_id into v_prop, jid from ul.receipt r join ul.commit_log l on l.tenant_id = r.tenant_id and l.tx = r.tx
       where r.tenant_id = b.tenant_id and r.request_id = (v_body->'lines'->>0)::uuid and r.body->>'op' in ('propose', 'propose_input');
      if v_prop is null then raise exception 'no proposal %', v_body->'lines'->>0; end if;
      v_prop_op := v_prop->>'op';
      if jid = b.principal_id then raise exception 'the author of a proposal cannot approve or reject it'; end if;
      if exists (select 1 from ul.proposal_decision d where d.tenant_id = b.tenant_id and d.proposal_request = (v_body->'lines'->>0)::uuid) then
        raise exception 'proposal % is already approved or rejected', v_body->'lines'->>0; end if;
      if p_operation = 'reject' and v_reason is null then raise exception 'a rejection needs a reason_code in its evidence'; end if;
      select l.* into author from ul.login_binding l join ul.principal p on p.tenant_id = l.tenant_id and p.principal_id = l.principal_id
       where l.tenant_id = b.tenant_id and l.principal_id = jid and p.active;
      if p_operation = 'approve' and author.login_name is null then raise exception 'the author of the proposal is no longer an active bound principal'; end if;
      select kind, clearance into author_kind, author_clear from ul.principal where tenant_id = b.tenant_id and principal_id = jid;
      -- the author's rights as they are now: an agent's capability for this kind of proposal, a person's write scope
      author_scope := case when author_kind = 'agent'
                           then ul.agent_scope_for(jid, coalesce(author.application_id, b.application_id),
                                                   case when v_prop_op = 'propose' then 'propose_journal' else 'propose_input' end)
                           else ul.entity_write_scope_for(jid, coalesce(author.application_id, b.application_id)) end;
      -- the lines booked: as proposed, or the approver's modification
      v_book := coalesce(p_evidence->'lines', v_prop->'lines');
      if jsonb_typeof(v_book) <> 'array' or jsonb_array_length(v_book) = 0 then raise exception 'modified lines must be a non-empty array'; end if;
      if p_operation = 'approve' and v_book is distinct from v_prop->'lines' then
        v_outcome := 'modified';
        if v_reason is null then raise exception 'a modified approval needs a reason_code in its evidence'; end if;
        v_diff := ul.line_diff(b.application_id, v_prop->'lines', v_book);
      end if;
      if p_operation = 'reject' then v_outcome := 'rejected'; end if;
      p_lines := v_book;
      v_body := v_body || jsonb_build_object('approved_lines', v_book);
    end if;
    if v_kind = 'agent' then
      -- decision 70: the evidence an agent's proposal must carry, checked against the ledger now
      if p_evidence is null or coalesce(p_evidence->>'model_version', '') = ''
         or coalesce(p_evidence->>'prompt_sha256', '') !~ '^[0-9a-f]{64}$' or coalesce(p_evidence->>'context_sha256', '') !~ '^[0-9a-f]{64}$' then
        raise exception 'an agent''s proposal carries its evidence: model_version, prompt_sha256 and context_sha256 (64 hex characters)'; end if;
      perform ul.check_cited_sources(b.application_id, p_evidence->'sources');
    end if;
    n := ul.begin_commit(b.principal_id, case when p_operation in ('propose', 'propose_input') then 'proposal' else 'input' end, sha256(jsonb_send(v_body)));
    perform set_config('ul.tx', n::text, true);
    if p_operation = 'reject' then
      insert into ul.receipt values (b.tenant_id, p_request, n, v_body);
      insert into ul.proposal_decision (tenant_id, proposal_request, decided_tx, outcome, reason_code, note, decided_by)
      values (b.tenant_id, (v_body->'lines'->>0)::uuid, n, 'rejected', v_reason, p_evidence->>'note', b.principal_id);
      return n;
    end if;
    if p_operation = 'retract' then
      perform ul.lock_edit_keys(array(select ul.edit_key(c.tenant_id, c.scenario_id, c.entity_id, c.account_id) from ul.claim c
                                      where c.tenant_id = b.tenant_id and c.claim_id in (select (y->>'claim_id')::bigint from jsonb_array_elements(p_lines) y)));
      insert into ul.receipt values (b.tenant_id, p_request, n, v_body);
      for x in select * from jsonb_array_elements(p_lines) loop
        select c.* into f from ul.claim c where c.tenant_id = b.tenant_id and c.claim_id = (x->>'claim_id')::bigint
          and c.workspace_id is null and c.journal_id is null and c.kind in ('input', 'spread', 'driver', 'override') and c.tx < n;
        if f.claim_id is null then raise exception 'claim % is not an input this caller can see and retract', x->>'claim_id'; end if;
        if nullif(trim(x->>'reason'), '') is null then raise exception 'a retraction needs a reason'; end if;
        if not ul.scope_covers(current_setting('ul.entity_write_scope', true), f.entity_id) then
          raise exception 'entity % is read-only for the caller', f.entity_id using errcode = 'UL403'; end if;
        if exists (select 1 from ul.data_lock l where l.tenant_id = b.tenant_id and l.scenario_id = f.scenario_id and l.period_id = f.period_id
                    and (l.entity_id is null or l.entity_id = f.entity_id) and l.tx_to is null) then
          raise exception 'scenario % period % entity % is locked', f.scenario_id, f.period_id, f.entity_id using errcode = 'UL423'; end if;
        insert into ul.claim_retraction (tenant_id, scenario_class, fiscal_year, claim_id, tx, reason)
        values (b.tenant_id, f.scenario_class, f.fiscal_year, f.claim_id, n, x->>'reason');
      end loop;
      return n;
    end if;
    v_cap := case p_operation when 'propose' then 'propose_journal' when 'propose_input' then 'propose_input' end;
    for x in select * from jsonb_array_elements(p_lines) loop
      v_i := v_i + 1;
      -- decision 90: an input line may say it is a spread (ledger.spread_to_children writes them); nothing else
      if x ? 'kind' and (x->>'kind' not in ('input', 'spread') or p_operation in ('propose', 'approve') and coalesce(v_prop_op, 'propose') = 'propose') then
        raise exception 'line %: kind is input or spread, on an input only', v_i; end if;
      f := ul.api_line(b.application_id, x, case when p_operation in ('input', 'propose_input') or v_prop_op = 'propose_input' then 'O_LEDGER' else 'O_ADJ' end);
      if (p_operation in ('input', 'propose_input') or v_prop_op = 'propose_input') and f.scenario_class = 'actual' then
        raise exception 'an actual is booked by a load or an approved, balanced journal, never as an input'; end if;
      if not ul.cleared(ul.line_sensitivity(f)) then raise exception 'the caller is not cleared for the grain of this line' using errcode = 'UL403'; end if;
      if p_operation in ('propose', 'propose_input') and v_kind = 'agent' then
        if not ul.agent_can(b.principal_id, b.application_id, v_cap, f.entity_id) then
          raise exception 'this agent may not % for entity %', replace(v_cap, '_', ' '), x->>'entity'; end if;
      elsif p_operation <> 'approve' then
        -- writing or proposing needs the write scope: a read-only grant or a deny_write exception refuses it (decision 67)
        if not ul.scope_covers(current_setting('ul.entity_write_scope', true), f.entity_id) then
          if ul.scope_covers(current_setting('ul.entity_scope', true), f.entity_id) then
            raise exception 'entity % is read-only for the caller', x->>'entity' using errcode = 'UL403', detail = jsonb_build_object('line', v_i)::text; end if;
          raise exception 'entity % is outside the caller''s scope', x->>'entity' using errcode = 'UL403', detail = jsonb_build_object('line', v_i)::text; end if;
      else
        -- the approver reviews within their own read scope; the author's rights are checked again now
        if not ul.scope_covers(current_setting('ul.entity_scope', true), f.entity_id) then
          raise exception 'entity % is outside the approver''s scope', x->>'entity'; end if;
        if not ul.scope_covers(author_scope, f.entity_id) or ul.sensitivity_rank(ul.line_sensitivity(f)) > ul.sensitivity_rank(author_clear) then
          raise exception 'the author of the proposal no longer has rights over entity %', x->>'entity'; end if;
      end if;
      if p_operation in ('propose', 'approve') and coalesce(v_prop_op, 'propose') = 'propose' then
        if first.scenario_id is null then first := f; end if;
        if (f.scenario_id, f.period_id) is distinct from (first.scenario_id, first.period_id) then
          raise exception 'a journal is for one scenario and one period'; end if;
      end if;
      if f.scenario_class <> 'actual' then v_plan := v_plan || f; v_plan_n := v_plan_n || v_i; end if;
      if p_operation = 'approve' then
        if v_prop_op = 'propose' then
          if first.journal_id is null then
            insert into ul.journal (tenant_id, journal_id, application_id, scenario_id, period_id, kind, description, preparer_id, created_tx)
            values (b.tenant_id, (v_body->'lines'->>0)::uuid, b.application_id, f.scenario_id, f.period_id, 'topside', 'approved proposal', jid, n);
            first.journal_id := (v_body->'lines'->>0)::uuid;
          end if;
          f.journal_id := first.journal_id; f.kind := 'topside';
        else
          f.kind := coalesce(x->>'kind', 'input');
        end if;
      elsif p_operation = 'input' then
        f.kind := coalesce(x->>'kind', 'input');
      else
        continue;              -- a proposal books nothing; its receipt holds the lines
      end if;
      f.tx := n; f.claim_id := nextval('ul.claim_seq'); f.sensitivity := 'none';
      rows := rows || f;
    end loop;
    -- decision 74: plan, forecast and what-if lines only on combinations the links allow, named by line. An agent's
    -- (or anyone's) proposed input is refused when it is proposed; an approval is refused if the links no longer
    -- allow it (the approver rejects it, or a change set adds the exception first). The claim trigger checks the same.
    if cardinality(v_plan) > 0 then
      perform ul.combo_lines_reset();
      insert into _combo_lines select v_plan_n[k], (v_plan[k]).application_id, (v_plan[k]).period_id, (v_plan[k]).entity_id,
             (v_plan[k]).account_id, (v_plan[k]).counterparty_id, (v_plan[k]).book_id, (v_plan[k]).d1, (v_plan[k]).d2, (v_plan[k]).d3,
             (v_plan[k]).d4, (v_plan[k]).d5, (v_plan[k]).d6, (v_plan[k]).d7, (v_plan[k]).d8, (v_plan[k]).d9, (v_plan[k]).d10
      from generate_subscripts(v_plan, 1) k;
      select count(*) into v_bad from ul.combination_violations();
      if v_bad > 0 then
        select * into cv from _combo_v z order by z.n, z.rule limit 1;
        raise exception '%', format('line %s: ', cv.n) || ul.combination_message(cv.rule, cv.from_member, cv.to_member, cv.period_id, cv.reason, cv.allowed, cv.exception_types)
          || case when p_operation = 'approve' then ' (the links no longer allow this proposal: reject it, or approve it after the exception is approved)' else '' end
          || case when v_bad > 1 then format(' (and %s more)', v_bad - 1) else '' end
          using errcode = 'check_violation';
      end if;
    end if;
    if p_operation = 'propose' or (p_operation = 'approve' and v_prop_op = 'propose') then
      select count(*) filter (where s <> 0) bad, sum(k) lines into rr from (
        select sum((c).amount) s, count(*) k from (select ul.api_line(b.application_id, l, 'O_ADJ') c from jsonb_array_elements(p_lines) l) q
        group by (c).entity_id, (c).book_id, (c).unit_id) z;
      if rr.bad > 0 or rr.lines < 2 then
        raise exception 'a journal must balance in every entity, book and unit it touches, with at least two lines'; end if;
    end if;
    -- decision 73: the platform's own checks, run when it is proposed and again when it is approved
    if p_operation in ('propose', 'propose_input', 'approve') and v_kind <> 'service' then
      v_chk := ul.proposal_checks(b.application_id, coalesce(v_prop_op, p_operation), p_lines);
      if p_operation = 'approve' and not (v_chk->>'passed')::bool and coalesce(v_reason, '') <> 'checks_overridden' then
        raise exception 'the checks fail now (%): approve only with reason_code checks_overridden, or reject it', v_chk->>'summary'; end if;
    end if;
    insert into ul.receipt values (b.tenant_id, p_request, n, v_body);
    if p_operation in ('propose', 'propose_input') then
      insert into ul.proposal_evidence (tenant_id, proposal_request, author_kind, model_version, prompt_sha256, context_sha256, sources, checks, checks_passed)
      values (b.tenant_id, p_request, v_kind, p_evidence->>'model_version', p_evidence->>'prompt_sha256', p_evidence->>'context_sha256',
              p_evidence->'sources', v_chk, (v_chk->>'passed')::bool);
    elsif p_operation = 'approve' then
      insert into ul.proposal_decision (tenant_id, proposal_request, decided_tx, outcome, reason_code, note, diff, decided_by, checks)
      values (b.tenant_id, (v_body->'lines'->>0)::uuid, n, v_outcome, v_reason, p_evidence->>'note', v_diff, b.principal_id, v_chk);
    end if;
    -- decision 107: held until commit, so a spread reading these cells waits for this write
    perform ul.lock_edit_keys(array(select ul.edit_key(r.tenant_id, r.scenario_id, r.entity_id, r.account_id) from unnest(rows) r));
    -- decision 68: one insert for the whole submission, so the statement checks (live commit, period fence) run once
    insert into ul.claim select r.* from unnest(rows) r;
    return n;
  exception when unique_violation then
    get stacked diagnostics cnstr = constraint_name;
    if cnstr <> 'receipt_pkey' then raise; end if;
    -- a concurrent retry of the same request committed first: give its commit back if it is the same submission
    select r.body, r.tx, l.actor_id into prev from ul.receipt r join ul.commit_log l on l.tenant_id = r.tenant_id and l.tx = r.tx
     where r.tenant_id = b.tenant_id and r.request_id = p_request;
    if prev.body - 'approved_lines' is distinct from v_body - 'approved_lines' or prev.actor_id <> b.principal_id then
      raise exception 'request % was already used for another submission', p_request using errcode = 'UL422'; end if;
    return prev.tx;
  end;
end $$;

-- What an approver reviews: the proposal's lines exactly as stored, its author, the evidence it came with, the checks
-- as they were when it was proposed and as they are now, and the decision if there is one.
create function ledger.review(p_proposal uuid) returns jsonb language plpgsql security definer
set search_path = pg_catalog, ul, pg_temp as $$
declare b ul.login_binding := ul.bind_login(); r record; x jsonb; f ul.claim; ev record; d ul.proposal_decision;
begin
  if not b.may_approve then raise exception 'only a principal allowed to approve reviews proposals'; end if;
  select rc.body, l.actor_id, p.display_name into r from ul.receipt rc join ul.commit_log l on l.tenant_id = rc.tenant_id and l.tx = rc.tx
    join ul.principal p on p.tenant_id = l.tenant_id and p.principal_id = l.actor_id
   where rc.tenant_id = b.tenant_id and rc.request_id = p_proposal and rc.body->>'op' in ('propose', 'propose_input');
  if r.body is null then raise exception 'no proposal %', p_proposal; end if;
  for x in select * from jsonb_array_elements(r.body->'lines') loop
    f := ul.api_line(b.application_id, x, 'O_ADJ');
    if not ul.cleared(ul.line_sensitivity(f)) or not ul.scope_covers(current_setting('ul.entity_scope', true), f.entity_id) then
      raise exception 'the reviewer has no rights over a line of this proposal'; end if;
  end loop;
  select * into ev from ul.proposal_evidence where tenant_id = b.tenant_id and proposal_request = p_proposal;
  select * into d from ul.proposal_decision where tenant_id = b.tenant_id and proposal_request = p_proposal;
  return jsonb_build_object('lines', r.body->'lines', 'kind', r.body->>'op', 'author', r.display_name,
                            'evidence', r.body->'evidence', 'checks_when_proposed', ev.checks,
                            'checks_now', ul.proposal_checks(b.application_id, r.body->>'op', r.body->'lines'),
                            'decided', d.proposal_request is not null, 'outcome', d.outcome, 'reason_code', d.reason_code);
end $$;

-- Read (decisions 59 and 64): balances at their booked grain with the claims behind each one, as at a commit (null:
-- now), under the caller's tenant and entity scope. filters: {dimension code: [member codes]} on any booked dimension.
-- Sensitivity hides the grain, never the money (decision 64, from the schema v7 review): claims the caller is not
-- cleared for are not dropped. They come back summed at the trial balance grain (period, entity, account, flow,
-- counterparty, book, unit; no origin, no custom dimensions, no claim ids) in rows marked hidden_detail, so every
-- total the caller adds up is complete. A filter on a dimension more sensitive than the caller is refused, since it
-- would narrow a hidden row down to the grain it hides.
-- Decision 121 (Pentatope's "Snapshots only", 2026-12-24 23:58): the hidden rows are read as at the newest approved
-- snapshot of the scenario (ul.hidden_cut), never at the read's own commit, so two reads one commit apart cannot be
-- subtracted to give one hidden claim. The rows the caller is cleared for stay live. hidden_as_of on a hidden row is the
-- approved commit it is read at; before anything is approved there are no hidden rows (ledger.hidden_as_of says so).
create function ul.hidden_cut(p_scenario int, p_tx bigint) returns bigint
language sql stable set search_path = pg_catalog, ul, pg_temp as $$
  -- the newest approved snapshot (a publication: plan version or close pack) of the scenario approved at or before p_tx
  select max(p.as_of_tx) from ul.publication p where p.tenant_id = ul.t() and p.scenario_id = p_scenario and p.tx <= p_tx $$;

-- Decision 121: the approved commit a caller's hidden detail is read at, for a scenario, as at a commit (null: now).
-- Null when the caller is cleared for everything, or when nothing is approved yet (then any detail above the caller's
-- clearance is not included in what they read).
create function ledger.hidden_as_of(p_scenario text, p_cut bigint default null) returns bigint
language plpgsql stable security definer set search_path = pg_catalog, ul, pg_temp as $$
declare b ul.login_binding := ul.bind_login(); sc int;
begin
  select scenario_id into sc from ul.scenario where tenant_id = b.tenant_id and application_id = b.application_id and code = p_scenario;
  if sc is null then raise exception 'no scenario %', p_scenario; end if;
  if coalesce(ul.sensitivity_rank(current_setting('ul.clearance', true)), 0) >= ul.sensitivity_rank('restricted') then return null; end if;
  return ul.hidden_cut(sc, coalesce(p_cut, (select max(tx) from ul.commit_log where tenant_id = b.tenant_id)));
end $$;

create function ledger.grid(p_scenario text, p_from text, p_to text default null, p_filters jsonb default '{}', p_cut bigint default null)
returns table (period text, entity text, account text, flow text, origin text, counterparty text, book text, dims jsonb,
               unit text, amount numeric, source_claims bigint[], hidden_detail bool, hidden_as_of bigint)
language plpgsql security definer set search_path = pg_catalog, ul, pg_temp as $$
#variable_conflict use_column
declare b ul.login_binding := ul.bind_login(); sc int; p0 date; p1 date; k text; v_caller text := current_setting('ul.clearance', true); v_hcut bigint;
begin
  if current_setting('ul.entity_scope', true) = '{}' and exists (select 1 from ul.principal where tenant_id = b.tenant_id and principal_id = b.principal_id and kind = 'agent') then
    raise exception 'this agent may not read the ledger (capability explain)'; end if;
  select scenario_id into sc from ul.scenario where tenant_id = b.tenant_id and application_id = b.application_id and code = p_scenario;
  if sc is null then raise exception 'no scenario %', p_scenario; end if;
  -- decision 121: hidden detail only as at the newest approved snapshot at or before the read's commit
  v_hcut := ul.hidden_cut(sc, coalesce(p_cut, (select max(tx) from ul.commit_log where tenant_id = b.tenant_id)));
  select starts into p0 from ul.period where tenant_id = b.tenant_id and label = p_from and grain = 'period';
  select starts into p1 from ul.period where tenant_id = b.tenant_id and label = coalesce(p_to, p_from) and grain = 'period';
  if p0 is null or p1 is null then raise exception 'no period % or %', p_from, p_to; end if;
  for k in select jsonb_object_keys(coalesce(p_filters, '{}')) loop
    if not exists (select 1 from ul.dim where tenant_id = b.tenant_id and application_id = b.application_id and code = k and role <> 'derived') then
      raise exception 'no booked dimension %', k; end if;
    if exists (select 1 from ul.dim where tenant_id = b.tenant_id and application_id = b.application_id and code = k
               and ul.sensitivity_rank(sensitivity) > ul.sensitivity_rank(v_caller)) then
      raise exception 'dimension % is % data; this caller may filter on it only in aggregate', k,
        (select sensitivity from ul.dim where tenant_id = b.tenant_id and application_id = b.application_id and code = k); end if;
    -- a filter naming a code that is not a member is refused, never dropped (dropped, it read the whole dimension)
    if exists (select 1 from jsonb_array_elements_text(case when jsonb_typeof(p_filters->k) = 'array' then p_filters->k else jsonb_build_array(p_filters->k) end) v
               where not exists (select 1 from ul.member m join ul.dim d on d.tenant_id = m.tenant_id and d.dim_id = m.dim_id
                                 where m.tenant_id = b.tenant_id and d.application_id = b.application_id and d.code = k and m.code = v)) then
      raise exception '% is not a member of %', (select v from jsonb_array_elements_text(case when jsonb_typeof(p_filters->k) = 'array' then p_filters->k
                                                   else jsonb_build_array(p_filters->k) end) v
                                                 where not exists (select 1 from ul.member m join ul.dim d on d.tenant_id = m.tenant_id and d.dim_id = m.dim_id
                                                                   where m.tenant_id = b.tenant_id and d.application_id = b.application_id and d.code = k and m.code = v)
                                                 limit 1), k using errcode = 'UL422'; end if;
  end loop;
  -- read every claim in scope (row security still applies tenant and entity scope), then split by the caller's clearance
  perform set_config('ul.clearance', 'restricted', true);
  return query
  with fm as (
    select d.dim_id, d.role, d.slot, m.member_id
    from jsonb_each(coalesce(p_filters, '{}')) e join ul.dim d on d.tenant_id = b.tenant_id and d.application_id = b.application_id and d.code = e.key
    join jsonb_array_elements_text(e.value) v on true
    join ul.member m on m.tenant_id = d.tenant_id and m.dim_id = d.dim_id and m.code = v),
  -- every filtered dimension, from the filter itself: one whose list is empty reads nothing, not everything
  fd as (select distinct d.dim_id, d.role, d.slot from jsonb_each(coalesce(p_filters, '{}')) e
         join ul.dim d on d.tenant_id = b.tenant_id and d.application_id = b.application_id and d.code = e.key),
  c0 as (
    select c.*, ul.sensitivity_rank(c.sensitivity) <= ul.sensitivity_rank(v_caller) seen
    from ul.claim c join ul.period p on p.tenant_id = c.tenant_id and p.period_id = c.period_id
    where c.tenant_id = b.tenant_id and c.scenario_id = sc and c.workspace_id is null and p.grain = 'period' and p.starts between p0 and p1),
  c as (
    -- decision 121: a claim the caller may see is read as at the read's commit; a hidden one as at the approved commit
    select c.* from c0 c
    where case when c.seen then (p_cut is null or c.tx <= p_cut) else c.tx <= v_hcut end
      and not exists (select 1 from ul.claim_retraction r where r.tenant_id = c.tenant_id and r.scenario_class = c.scenario_class
                      and r.fiscal_year = c.fiscal_year and r.claim_id = c.claim_id
                      and case when c.seen then (p_cut is null or r.tx <= p_cut) else r.tx <= v_hcut end)
      and not exists (select 1 from fd where not exists (select 1 from fm where fm.dim_id = fd.dim_id and fm.member_id =
            case fd.role when 'entity' then c.entity_id when 'account' then c.account_id when 'flow' then c.flow_id
                         when 'origin' then c.origin_id when 'counterparty' then c.counterparty_id when 'book' then c.book_id
                         else case fd.slot when 1 then c.d1 when 2 then c.d2 when 3 then c.d3 when 4 then c.d4 when 5 then c.d5
                                           when 6 then c.d6 when 7 then c.d7 when 8 then c.d8 when 9 then c.d9 when 10 then c.d10 end end))),
  g as (
    select period_id, entity_id, account_id, flow_id, origin_id, counterparty_id, book_id, d1, d2, d3, d4, d5, d6, d7, d8, d9, d10, unit_id,
           sum(amount)::numeric s, array_agg(claim_id order by claim_id) ids, false hid
    from c where seen group by 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18
    union all
    select period_id, entity_id, account_id, flow_id, null, counterparty_id, book_id, null, null, null, null, null, null, null, null, null, null,
           unit_id, sum(amount)::numeric, null, true
    from c where not seen group by period_id, entity_id, account_id, flow_id, counterparty_id, book_id, unit_id)
  select (select label from ul.period where tenant_id = b.tenant_id and period_id = g.period_id),
         ul.member_code(g.entity_id), ul.member_code(g.account_id), ul.member_code(g.flow_id), ul.member_code(g.origin_id),
         ul.member_code(g.counterparty_id), ul.member_code(g.book_id),
         (select coalesce(jsonb_object_agg(d.code, ul.member_code(v.m)), '{}') from ul.dim d
            join lateral (values (case d.slot when 1 then g.d1 when 2 then g.d2 when 3 then g.d3 when 4 then g.d4 when 5 then g.d5
                                              when 6 then g.d6 when 7 then g.d7 when 8 then g.d8 when 9 then g.d9 when 10 then g.d10 end)) v(m) on v.m is not null
           where d.tenant_id = b.tenant_id and d.application_id = b.application_id and d.role = 'custom'),
         (select code from ul.unit where tenant_id = b.tenant_id and unit_id = g.unit_id), g.s, g.ids, g.hid,
         case when g.hid then v_hcut end
  from g;
  perform set_config('ul.clearance', v_caller, true);
end $$;

-- A window of n months from a start month, across fiscal years. A month with nothing booked stays null: missing
-- is not zero (decision 59). The total of each month is complete (decision 64): it carries the claims behind the
-- part the caller may see, and hidden_detail says whether part of it is summed from detail the caller is not cleared for.
create function ledger.rolling(p_scenario text, p_start text, p_periods int, p_filters jsonb default '{}', p_cut bigint default null)
returns table (period text, amount numeric, source_claims bigint[], hidden_detail bool)
language plpgsql security definer set search_path = pg_catalog, ul, pg_temp as $$
#variable_conflict use_column
declare b ul.login_binding := ul.bind_login(); p0 date; last text;
begin
  if p_periods is null or p_periods not between 1 and 600 then raise exception 'a window is 1 to 600 months'; end if;
  select p.starts into p0 from ul.period p join ul.application a on a.tenant_id = p.tenant_id and a.calendar_id = p.calendar_id
   where p.tenant_id = b.tenant_id and a.application_id = b.application_id and p.label = p_start and p.grain = 'period';
  if p0 is null then raise exception 'no period %', p_start; end if;
  select x.label into last from (select p.label, p.starts from ul.period p join ul.application a on a.tenant_id = p.tenant_id and a.calendar_id = p.calendar_id
    where p.tenant_id = b.tenant_id and a.application_id = b.application_id and p.grain = 'period' and p.starts >= p0 order by p.starts limit p_periods) x
    order by x.starts desc limit 1;
  return query
  with slots as (select p.label, p.starts from ul.period p join ul.application a on a.tenant_id = p.tenant_id and a.calendar_id = p.calendar_id
                 where p.tenant_id = b.tenant_id and a.application_id = b.application_id and p.grain = 'period' and p.starts >= p0
                 order by p.starts limit p_periods),
  gr as (select * from ledger.grid(p_scenario, p_start, last, p_filters, p_cut)),
  v as (select g.period, sum(g.amount) s, bool_or(g.hidden_detail) h,
               (select array_agg(u order by u) from gr g2, unnest(g2.source_claims) u where g2.period = g.period) ids
        from gr g group by g.period)
  select s.label, v.s, v.ids, v.h from slots s left join v on v.period = s.label order by s.starts;
end $$;

-- Exact integer split (decision 58) and the variance with its direction (decision 60), for any caller.
create function ledger.spread(p_total bigint, p_weights numeric[], p_keys text[] default null) returns table (position_no int, amount bigint)
language sql immutable security definer set search_path = pg_catalog, ul, pg_temp as $$ select * from ul.spread(p_total, p_weights, p_keys) $$;
-- Decision 82: the percentage is of the baseline's size, so it reads the same way for a credit (revenue stored negative)
-- as for a debit; favourable_pct is the favourable amount as a percentage of the baseline's size. A zero baseline gives
-- no percentage (null), never an infinite one.
-- Decision 92: missing is not zero here either. A missing observed or baseline value gives a variance whose four
-- measures are all null (blank), never one worked out against a zero. Decision 93: a null direction (an account with no
-- better direction of its own, such as a balance sheet line) still gives the difference and its percentage; only
-- favourable and favourable_pct stay null. Any direction other than -1, 1 or null gives no row.
create function ledger.variance(p_observed numeric, p_baseline numeric, p_benefit_sign int)
returns table (delta numeric, pct numeric, favourable numeric, favourable_pct numeric) language sql immutable as $$
  -- round-ok: display percentages at 4 decimals, not money; a ledger function cannot reach ul.round_half_even (decision 63)
  select p_observed - p_baseline, round(100 * (p_observed - p_baseline) / nullif(abs(p_baseline), 0), 4), (p_observed - p_baseline) * p_benefit_sign, -- round-ok
         round(100 * (p_observed - p_baseline) * p_benefit_sign / nullif(abs(p_baseline), 0), 4) -- round-ok
  where p_benefit_sign is null or p_benefit_sign in (-1, 1) $$;
create function ledger.account_variance(p_account text, p_observed numeric, p_baseline numeric)
returns table (delta numeric, pct numeric, favourable numeric, favourable_pct numeric) language plpgsql security definer set search_path = pg_catalog, ul, pg_temp as $$
#variable_conflict use_column
declare b ul.login_binding := ul.bind_login(); s int;
begin
  select ul.benefit_sign(m.member_id) into s from ul.member m join ul.dim d on d.tenant_id = m.tenant_id and d.dim_id = m.dim_id and d.role = 'account'
   where m.tenant_id = b.tenant_id and d.application_id = b.application_id and m.code = p_account;
  if s is null then raise exception 'account % has no better direction: give one with ledger.variance', p_account; end if;
  return query select * from ledger.variance(p_observed, p_baseline, s);
end $$;

-- =====================================================================================================
-- H. From the review of schema v7 (decisions 62 to 69). Decision 63's role grants are in 30-roles.sql, decision 64's
-- complete totals in ledger.grid and ledger.rolling (section G), decision 67's access in ul.derive_security (part 20)
-- and decision 69's slots d7..d10 in part 10.
-- =====================================================================================================

-- Decision 62: a fence between closing a period and posting into it. The claim trigger checks the lock when a row is
-- written, but a posting that is already open when a close commits would still commit into the closed period. So every
-- main-line write takes a shared advisory lock per tenant, scenario and period (sorted, once per statement), and a close
-- or reopen (a data_lock row inserted or ended) takes the exclusive one. A close waits for the postings in flight; a
-- posting that reaches the fence during a close waits for it, then reads the locks again (read committed takes a fresh
-- snapshot per statement) and is refused if the period is now locked. That is why a main-line write must run at read
-- committed. A transaction that closes two periods while another posts into both can deadlock; Postgres ends one of them.
create function ul.period_key(p_tenant uuid, p_scenario int, p_period int) returns bigint language sql immutable as $$
  select hashtextextended(p_tenant::text || '/' || p_scenario || '/' || p_period, 62) $$;

create function ul.close_fence() returns trigger language plpgsql as $$
begin
  perform pg_advisory_xact_lock(ul.period_key(new.tenant_id, new.scenario_id, new.period_id));
  return new;
end $$;
create trigger data_lock_fence before insert or update on data_lock for each row execute function ul.close_fence();

create function ul.fence_and_recheck(p_rows jsonb) returns void language plpgsql as $$
-- p_rows: [{s: scenario, p: period, e: entity, k: kind}], the main-line rows of one statement
declare r record; bad record;
begin
  if current_setting('transaction_isolation') <> 'read committed' then
    raise exception 'main-line claims and retractions are written at read committed isolation (the period fence reads the locks again after waiting)'; end if;
  for r in select distinct ul.period_key(ul.t(), (x->>'s')::int, (x->>'p')::int) k from jsonb_array_elements(p_rows) x order by 1 loop
    perform pg_advisory_xact_lock_shared(r.k);
  end loop;
  select (x->>'s')::int s, (x->>'p')::int p, (x->>'e')::int e into bad from jsonb_array_elements(p_rows) x
  where exists (select 1 from ul.data_lock l where l.tenant_id = ul.t() and l.scenario_id = (x->>'s')::int and l.period_id = (x->>'p')::int
                  and (l.entity_id is null or l.entity_id = (x->>'e')::int) and l.tx_to is null
                  and ((l.level = 'all' and x->>'k' <> 'bridge') or (l.level = 'input' and x->>'k' in ('input','spread','driver','override'))))
  limit 1;
  if bad.s is not null then
    raise exception 'scenario % period % entity % is locked (it was closed while this posting was open)', bad.s, bad.p, bad.e; end if;
end $$;

create function ul.claim_fence() returns trigger language plpgsql as $$
declare v jsonb;
begin
  -- one row per period, entity and kind: a load of a million claims fences a handful of periods
  select jsonb_agg(jsonb_build_object('s', scenario_id, 'p', period_id, 'e', entity_id, 'k', kind)) into v
  from (select distinct scenario_id, period_id, entity_id, kind from new_rows where workspace_id is null) q;
  if v is not null then perform ul.fence_and_recheck(v); end if;
  return null;
end $$;
create trigger claim_period_fence after insert on claim referencing new table as new_rows for each statement execute function ul.claim_fence();

create function ul.retraction_fence() returns trigger language plpgsql as $$
declare v jsonb; v_caller text := current_setting('ul.clearance', true); v_scope text := current_setting('ul.entity_scope', true);
begin
  -- the retracted claims, whatever the caller may read, so the fence covers every period touched
  perform set_config('ul.clearance', 'restricted', true);
  perform set_config('ul.entity_scope', 'all', true);
  select jsonb_agg(jsonb_build_object('s', scenario_id, 'p', period_id, 'e', entity_id, 'k', kind)) into v
  from (select distinct c.scenario_id, c.period_id, c.entity_id, c.kind from new_rows n join ul.claim c on c.tenant_id = n.tenant_id
          and c.scenario_class = n.scenario_class and c.fiscal_year = n.fiscal_year and c.claim_id = n.claim_id
        where c.workspace_id is null) q;
  perform set_config('ul.clearance', coalesce(v_caller, ''), true);
  perform set_config('ul.entity_scope', coalesce(v_scope, ''), true);
  if v is not null then perform ul.fence_and_recheck(v); end if;
  return null;
end $$;
create trigger claim_retraction_period_fence after insert on claim_retraction referencing new table as new_rows for each statement execute function ul.retraction_fence();

-- Decision 63: a login finds its own binding before any tenant is set (bind_login, section G), and nothing else.
drop policy if exists tenant_isolation on login_binding;   -- decision 106: absent when no event trigger made it
create policy login_binding_access on login_binding using (
  login_name = ul.caller_login() or tenant_id = nullif(current_setting('ul.tenant', true), '')::uuid);

-- Decision 67: the ledger API holds every insert to the caller's write scope. Unset (the platform service, which
-- answers for its own writes): no limit beyond the read scope.
create policy claim_write_scope on claim as restrictive for insert with check (
  coalesce(nullif(current_setting('ul.entity_write_scope', true), ''), 'all') = 'all'
  or ul.scope_covers(current_setting('ul.entity_write_scope', true), entity_id));

-- Decision 65: drill-through. Every claim behind one cell (or one slice: the dimensions given, the rest open) as the
-- grid shows it at that commit: who posted it, when, under which request, journal or load batch. The part the caller
-- is not cleared for is one line marked hidden_detail, with its amount and nothing else, so the lines add up to the cell.
-- Decision 114: a cell at a parent level can stand on millions of claims, so the explanation lists at most p_limit of
-- them (oldest first) and puts the rest on one 'more detail' line with their sum and count in source_row: the lines
-- still add up to the cell.
create function ledger.explain_cell(p_scenario text, p_period text, p_cell jsonb, p_cut bigint default null, p_limit int default 1000)
returns table (claim_id bigint, tx bigint, committed_at timestamptz, posted_by text, request uuid, kind text, origin text,
               amount numeric, journal uuid, load_batch uuid, source_row bigint, hidden_detail bool)
language plpgsql security definer set search_path = pg_catalog, ul, pg_temp as $$
#variable_conflict use_column
declare b ul.login_binding := ul.bind_login(); sc int; cls text; per int; fy smallint; f jsonb;
begin
  if jsonb_typeof(p_cell) is distinct from 'object' or exists (select 1 from jsonb_each(p_cell) e where jsonb_typeof(e.value) <> 'string')
     or not exists (select 1 from ul.dim d where d.tenant_id = b.tenant_id and d.application_id = b.application_id and d.role = 'entity' and p_cell ? d.code)
     or not exists (select 1 from ul.dim d where d.tenant_id = b.tenant_id and d.application_id = b.application_id and d.role = 'account' and p_cell ? d.code) then
    raise exception 'a cell names at least its entity and account: {dimension code: member code}'; end if;
  select scenario_id, scenario_class into sc, cls from ul.scenario where tenant_id = b.tenant_id and application_id = b.application_id and code = p_scenario;
  select period_id, fiscal_year into per, fy from ul.period where tenant_id = b.tenant_id and label = p_period and grain = 'period';
  if sc is null or per is null then raise exception 'no scenario % or period %', p_scenario, p_period; end if;
  if p_limit is null or p_limit < 1 or p_limit > 10000 then raise exception 'p_limit is from 1 to 10000 lines'; end if;
  select jsonb_object_agg(e.key, jsonb_build_array(e.value)) into f from jsonb_each(p_cell) e;
  return query
  with gr as (select * from ledger.grid(p_scenario, p_period, p_period, f, p_cut)),
  cl as (select c.claim_id, c.tx, c.kind, c.origin_id, c.amount, c.journal_id, c.load_batch_id, c.source_row,
                row_number() over (order by c.tx, c.claim_id) rn
         from gr cross join unnest(gr.source_claims) id
         join ul.claim c on c.tenant_id = b.tenant_id and c.scenario_class = cls and c.fiscal_year = fy and c.scenario_id = sc
                        and c.period_id = per and c.claim_id = id
         where not gr.hidden_detail)
  (select c.claim_id, c.tx, l.at, p.display_name, r.request_id, c.kind, ul.member_code(c.origin_id), c.amount::numeric,
          c.journal_id, c.load_batch_id, c.source_row, false
   from cl c
   join ul.commit_log l on l.tenant_id = b.tenant_id and l.tx = c.tx
   left join ul.principal p on p.tenant_id = l.tenant_id and p.principal_id = l.actor_id
   left join ul.receipt r on r.tenant_id = b.tenant_id and r.tx = c.tx
   where c.rn <= p_limit
   order by c.tx, c.claim_id)
  union all
  select null, null, null, null, null, 'more detail', null, sum(cl.amount)::numeric, null, null, count(*), false
  from cl where cl.rn > p_limit having count(*) > 0
  union all
  select null, null, null, null, null, 'hidden detail', null, sum(gr.amount), null, null, null, true
  from gr where gr.hidden_detail having count(*) > 0;
end $$;

-- Decision 66: allocate and post in one call. The targets are lines without amounts (one scenario, period and unit);
-- the total is split by the weights with the one rounding rule (largest remainder, ul.spread), parts that come to zero
-- are left out, and the lines go through ledger.submit as one input under the request id, so a retry returns the same
-- commit and the rights, locks and fence are those of any input.
-- An AI agent allocates only where it has the allocate capability, and its allocation is a proposal (propose_input)
-- for a person to approve, with its evidence (decision 72).
create function ledger.allocate(p_request uuid, p_total bigint, p_targets jsonb, p_weights numeric[], p_evidence jsonb default null) returns bigint
language plpgsql security definer set search_path = pg_catalog, ul, pg_temp as $$
declare b ul.login_binding := ul.bind_login(); x jsonb; f ul.claim; first ul.claim; v_lines jsonb;
        is_agent bool := exists (select 1 from ul.principal p where p.tenant_id = b.tenant_id and p.principal_id = b.principal_id and p.kind = 'agent');
begin
  if p_total is null or p_total = 0 or jsonb_typeof(p_targets) is distinct from 'array' or jsonb_array_length(p_targets) = 0
     or jsonb_array_length(p_targets) <> coalesce(cardinality(p_weights), -1) then
    raise exception 'an allocation needs a non-zero total and one weight for each target'; end if;
  for x in select * from jsonb_array_elements(p_targets) loop
    if x ? 'amount' then raise exception 'a target carries no amount: the allocation computes it'; end if;
    f := ul.api_line(b.application_id, x || '{"amount": 1}', 'O_LEDGER');
    if is_agent and not ul.agent_can(b.principal_id, b.application_id, 'allocate', f.entity_id) then
      raise exception 'this agent may not allocate for entity % (capability allocate)', x->>'entity'; end if;
    if first.scenario_id is null then first := f;
    elsif (f.scenario_id, f.period_id, f.unit_id) is distinct from (first.scenario_id, first.period_id, first.unit_id) then
      raise exception 'an allocation is for one scenario, one period and one unit'; end if;
  end loop;
  select jsonb_agg(t.x || jsonb_build_object('amount', s.amount) order by s.position_no) into v_lines
  from ul.spread(p_total, p_weights, array(select q.y::text from jsonb_array_elements(p_targets) with ordinality q(y, j) order by q.j)) s
  join jsonb_array_elements(p_targets) with ordinality t(x, i) on t.i = s.position_no
  where s.amount <> 0;
  return ledger.submit(p_request, case when is_agent then 'propose_input' else 'input' end, v_lines, p_evidence);
end $$;

-- =====================================================================================================
-- I. AI proposals: evidence, outcomes, capabilities and checks (decisions 70 to 73, from the review of a schema v7
-- with AI features). Capabilities are derived in part 20 (ul.agent_capability, ul.agent_scope_for, ul.agent_can);
-- ledger.submit, ledger.review and ledger.allocate (sections G and H) use all four.
-- =====================================================================================================

-- Decision 70: what a proposal came with. For an agent: the model version, the SHA-256 of the prompt and of the
-- context it was given, and the sources it cites (checked when it is submitted). Decision 73: the platform's checks
-- as they were when it was proposed. The same evidence is in the receipt's body and so in the commit's hash.
create table proposal_evidence (
  tenant_id uuid not null, proposal_request uuid not null,
  author_kind text not null check (author_kind in ('person', 'service', 'agent')),
  model_version text, prompt_sha256 text, context_sha256 text, sources jsonb,
  checks jsonb, checks_passed bool,
  primary key (tenant_id, proposal_request),
  foreign key (tenant_id, proposal_request) references receipt,
  check (author_kind <> 'agent' or (model_version is not null and prompt_sha256 ~ '^[0-9a-f]{64}$' and context_sha256 ~ '^[0-9a-f]{64}$')));
create trigger proposal_evidence_append_only before update or delete on proposal_evidence for each row execute function ul.append_only();

create function ul.scope_and(p_a text, p_b text) returns text language sql immutable as $$
  select case when p_a = 'all' then p_b when p_b = 'all' then p_a
              else coalesce('{' || (select string_agg(x::text, ',') from unnest(coalesce(nullif(p_a, '')::int[], '{}')) x
                                    where x = any (coalesce(nullif(p_b, '')::int[], '{}'))) || '}', '{}') end $$;

-- A line's coordinates without its amount, for comparing two sets of lines
create function ul.line_key(p_line jsonb) returns jsonb language sql immutable as $$ select p_line - 'amount' $$;

-- The difference between the lines proposed and the lines approved: every coordinate whose amount changed
create function ul.line_diff(p_app int, p_before jsonb, p_after jsonb) returns jsonb language sql immutable as $$
  with b as (select ul.line_key(x) k, sum((x->>'amount')::numeric) a from jsonb_array_elements(p_before) x group by 1),
       a as (select ul.line_key(x) k, sum((x->>'amount')::numeric) a from jsonb_array_elements(p_after) x group by 1)
  select coalesce(jsonb_agg(jsonb_build_object('line', coalesce(b.k, a.k), 'proposed', b.a, 'approved', a.a)
                            order by coalesce(b.k, a.k)::text), '[]')
  from b full join a on a.k = b.k where b.a is distinct from a.a $$;

-- Decision 70: the sources an agent cites must be real. Claims are cited as {"claim_id", "tx"} (as explain_cell gives
-- them) and must be ones the agent can read; a cited cell must show the cited amount in the ledger now (the complete
-- total, hidden detail included). A wrong figure or a made-up source refuses the proposal.
create function ul.check_cited_sources(p_app int, p_sources jsonb) returns void language plpgsql as $$
declare x jsonb; v numeric; f jsonb; n int;
begin
  if p_sources is null then return; end if;
  if jsonb_typeof(p_sources) <> 'object' then raise exception 'sources are {"claims": [...], "cells": [...]}'; end if;
  for x in select * from jsonb_array_elements(coalesce(p_sources->'claims', '[]')) loop
    select count(*) into n from ul.claim c where c.tenant_id = ul.t() and c.tx = (x->>'tx')::bigint and c.claim_id = (x->>'claim_id')::bigint;
    if n = 0 then raise exception 'the proposal cites claim % in commit %, which does not exist or which this agent may not read', x->>'claim_id', x->>'tx'; end if;
  end loop;
  for x in select * from jsonb_array_elements(coalesce(p_sources->'cells', '[]')) loop
    select jsonb_object_agg(e.key, jsonb_build_array(e.value)) into f from jsonb_each(x->'cell') e;
    select sum(g.amount) into v from ledger.grid(x->>'scenario', x->>'period', x->>'period', coalesce(f, '{}'), null) g;
    if coalesce(v, 0) <> (x->>'amount')::numeric then
      raise exception 'the proposal cites % for % % %, but the ledger shows %', x->>'amount', x->>'scenario', x->>'period', x->'cell', coalesce(v, 0); end if;
  end loop;
end $$;

-- Decision 73: the platform's own checks on a proposal's lines, run when it is proposed and again when it is approved,
-- and stored so the approver sees them before deciding. Failing checks: a period or entity locked for this kind of
-- line, a member retired (or not yet active, for an actual) at the period's end, and a line on a combination the
-- links do not allow (decision 74: every rule the links make, such as a cost centre of OpsUS booked in OpsEU or a
-- position outside its cost centres; a journal of actuals is flagged, plan input was already refused). Not a failure: a
-- material entity (its gross amount at or above the application's materiality definition, body.amount in minor
-- units), which tells the approver to look harder. Codes the proposal names must exist (api_line refuses others).
create function ul.proposal_checks(p_app int, p_op text, p_lines jsonb) returns jsonb language plpgsql as $$
declare x jsonb; f ul.claim; pend date; v_kind text := case when p_op = 'propose' then 'topside' else 'input' end;
        locked jsonb := '[]'; states jsonb := '[]'; maps jsonb := '[]'; material jsonb := '[]'; m int; st text;
        v_mat numeric; gross jsonb := '[]'; v_i int := 0;
begin
  perform ul.combo_lines_reset();
  select (d.body->>'amount')::numeric into v_mat from ul.definition d
   where d.tenant_id = ul.t() and d.application_id = p_app and d.kind = 'materiality' and d.status = 'active' and d.tx_to is null
   order by d.version desc limit 1;
  for x in select * from jsonb_array_elements(p_lines) loop
    f := ul.api_line(p_app, x, 'O_ADJ');
    gross := gross || jsonb_build_object('e', f.entity_id, 'u', f.unit_id, 'a', abs(f.amount));
    select ends into pend from ul.period where tenant_id = ul.t() and period_id = f.period_id;
    if exists (select 1 from ul.data_lock l where l.tenant_id = ul.t() and l.scenario_id = f.scenario_id and l.period_id = f.period_id
                 and (l.entity_id is null or l.entity_id = f.entity_id) and l.tx_to is null
                 and (l.level = 'all' or (l.level = 'input' and v_kind = 'input'))) then
      locked := locked || jsonb_build_object('scenario', x->>'scenario', 'period', x->>'period', 'entity', x->>'entity'); end if;
    foreach m in array array_remove(array[f.entity_id, f.account_id, f.counterparty_id, f.d1, f.d2, f.d3, f.d4, f.d5, f.d6, f.d7, f.d8, f.d9, f.d10], null) loop
      st := ul.state_at(m, pend);
      if st = 'retired' or (st in ('proposed', 'ready') and f.scenario_class = 'actual') then
        states := states || jsonb_build_object('member', ul.member_code(m), 'state', st, 'on', pend); end if;
    end loop;
    -- decision 74: the line goes to the combination check (every rule the links make, not only a cost centre's entity)
    v_i := v_i + 1;
    insert into _combo_lines values (v_i, f.application_id, f.period_id, f.entity_id, f.account_id, f.counterparty_id, f.book_id,
                                     f.d1, f.d2, f.d3, f.d4, f.d5, f.d6, f.d7, f.d8, f.d9, f.d10);
  end loop;
  select coalesce(jsonb_agg(jsonb_build_object('line', v.n, 'rule', v.rule, 'link_type', v.rule, 'reason', v.reason,
           'member', ul.member_code(v.from_member), 'line_member', ul.member_code(v.to_member),
           'line_entity', case when v.to_col = 'entity_id' then ul.member_code(v.to_member) end,
           'declared', (select jsonb_agg(ul.member_code(z) order by z) from unnest(v.allowed) z),
           'message', ul.combination_message(v.rule, v.from_member, v.to_member, v.period_id, v.reason, v.allowed, v.exception_types))
         order by v.n, v.rule), '[]') into maps
  from ul.combination_violations() v;
  if v_mat is not null then
    select coalesce(jsonb_agg(jsonb_build_object('entity', ul.member_code(entity_id), 'gross', g)), '[]') into material
    from (select (y->>'e')::int entity_id, sum((y->>'a')::numeric) g from jsonb_array_elements(gross) y
          group by y->>'e', y->>'u') q where g >= v_mat;
  end if;
  return jsonb_build_object('passed', jsonb_array_length(locked) + jsonb_array_length(states) + jsonb_array_length(maps) = 0,
                            'summary', format('%s locked, %s member state, %s combination', jsonb_array_length(locked), jsonb_array_length(states), jsonb_array_length(maps)),
                            'locked', locked, 'member_state', states, 'mapping', maps, 'material', material,
                            'materiality', v_mat);
end $$;

-- Decision 71: how often each author's proposals are accepted, modified or rejected, by model version and kind.
-- The AI test harness reads it; row security keeps it to the reader's tenant.
create view v_agent_accuracy with (security_invoker = true) as
select r.tenant_id, l.actor_id as author_id, p.display_name as author, p.kind as author_kind, e.model_version,
       r.body->>'op' as kind, count(*) as proposals, count(d.proposal_request) as decided,
       count(*) filter (where d.outcome = 'accepted') as accepted, count(*) filter (where d.outcome = 'modified') as modified,
       count(*) filter (where d.outcome = 'rejected') as rejected,
       ul.round_half_even(count(*) filter (where d.outcome = 'accepted')::numeric / nullif(count(d.proposal_request), 0), 4) as acceptance_rate,
       count(*) filter (where e.checks_passed) as checks_passed_when_proposed
from receipt r join commit_log l on l.tenant_id = r.tenant_id and l.tx = r.tx
join principal p on p.tenant_id = l.tenant_id and p.principal_id = l.actor_id
left join proposal_evidence e on e.tenant_id = r.tenant_id and e.proposal_request = r.request_id
left join proposal_decision d on d.tenant_id = r.tenant_id and d.proposal_request = r.request_id
where r.body->>'op' in ('propose', 'propose_input')
group by 1, 2, 3, 4, 5, 6;

create view v_agent_rejections with (security_invoker = true) as
select r.tenant_id, l.actor_id as author_id, e.model_version, d.outcome, d.reason_code, count(*) as n
from proposal_decision d join receipt r on r.tenant_id = d.tenant_id and r.request_id = d.proposal_request
join commit_log l on l.tenant_id = r.tenant_id and l.tx = r.tx
left join proposal_evidence e on e.tenant_id = d.tenant_id and e.proposal_request = d.proposal_request
where d.outcome <> 'accepted'
group by 1, 2, 3, 4, 5;

-- =====================================================================================================
-- J. Valid combinations for plan input (decision 74). The rules and their check are in part 20 (section 11); the
-- claim trigger, ledger.submit and ul.proposal_checks use them. This is the read side: before a planner types a
-- number, or an agent proposes one, it can ask which members the links allow with the rest of the cell.
-- =====================================================================================================

-- The members of one dimension that the links allow with the given cell in a period: p_cell names other booked
-- dimensions ({dimension code: member code}); p_dimension is the one asked about. Members retired at the period's end
-- are left out; for the entity dimension only entities the caller may read; a dimension more sensitive than the
-- caller is refused. The same rules and the same check as the write path, so what it offers is what a write accepts.
create function ledger.valid_members(p_period text, p_cell jsonb, p_dimension text)
returns table (member text) language plpgsql security definer set search_path = pg_catalog, ul, pg_temp as $$
#variable_conflict use_column
declare b ul.login_binding := ul.bind_login(); d record; v_pid int; v_pend date; k text; mem int; q ul.claim; tgt ul.dim; c text;
begin
  select p.period_id, p.ends into v_pid, v_pend from ul.period p join ul.application a on a.tenant_id = p.tenant_id and a.calendar_id = p.calendar_id
   where p.tenant_id = b.tenant_id and a.application_id = b.application_id and p.label = p_period and p.grain = 'period';
  if v_pid is null then raise exception 'no period %', p_period; end if;
  select * into tgt from ul.dim where tenant_id = b.tenant_id and application_id = b.application_id and code = p_dimension;
  if tgt.dim_id is null or ul.dim_column(tgt.dim_id) is null then raise exception 'no booked dimension %', p_dimension; end if;
  if not ul.cleared(tgt.sensitivity) then raise exception 'the caller is not cleared for dimension %', p_dimension; end if;
  q.application_id := b.application_id; q.period_id := v_pid;
  for k in select jsonb_object_keys(coalesce(p_cell, '{}')) loop
    select * into d from ul.dim where tenant_id = b.tenant_id and application_id = b.application_id and code = k;
    if d.dim_id is null or ul.dim_column(d.dim_id) is null then raise exception 'no booked dimension %', k; end if;
    if d.dim_id = tgt.dim_id then raise exception 'the cell names the dimension asked about'; end if;
    if not ul.cleared(d.sensitivity) then raise exception 'the caller is not cleared for dimension %', k; end if;
    select member_id into mem from ul.member where tenant_id = b.tenant_id and dim_id = d.dim_id and code = p_cell->>k;
    if mem is null then raise exception 'no member % in %', p_cell->>k, k; end if;
    q := jsonb_populate_record(q, jsonb_build_object(ul.dim_column(d.dim_id), mem));
  end loop;
  c := ul.dim_column(tgt.dim_id);      -- once, not per member
  perform ul.combo_lines_reset();
  insert into _combo_lines
  select m.member_id, q.application_id, q.period_id,
         case when c = 'entity_id' then m.member_id else q.entity_id end, case when c = 'account_id' then m.member_id else q.account_id end,
         case when c = 'counterparty_id' then m.member_id else q.counterparty_id end, case when c = 'book_id' then m.member_id else q.book_id end,
         case when c = 'd1' then m.member_id else q.d1 end, case when c = 'd2' then m.member_id else q.d2 end,
         case when c = 'd3' then m.member_id else q.d3 end, case when c = 'd4' then m.member_id else q.d4 end,
         case when c = 'd5' then m.member_id else q.d5 end, case when c = 'd6' then m.member_id else q.d6 end,
         case when c = 'd7' then m.member_id else q.d7 end, case when c = 'd8' then m.member_id else q.d8 end,
         case when c = 'd9' then m.member_id else q.d9 end, case when c = 'd10' then m.member_id else q.d10 end
  from ul.member m
  where m.tenant_id = b.tenant_id and m.dim_id = tgt.dim_id
    and not exists (select 1 from ul.member_state ms where ms.tenant_id = m.tenant_id and ms.member_id = m.member_id
                      and ms.state = 'retired' and ms.valid @> v_pend and ms.tx_to is null)
    and (tgt.role <> 'entity' or ul.scope_covers(current_setting('ul.entity_scope', true), m.member_id));
  analyze _combo_lines;
  perform count(*) from ul.combination_violations();          -- fills _combo_v once
  return query
  select m.code
  from _combo_lines l join ul.member m on m.tenant_id = b.tenant_id and m.member_id = l.n
  where not exists (select 1 from _combo_v v where v.n = l.n)
  order by m.code;
end $$;

-- =====================================================================================================
-- I. The capability gaps of the 12-subsystem review (decisions 75 to 84). Contracts between the models of one
-- application, the typed rule language (compiled in ulp/rules.py, checked here), rolling forecasts, staging with
-- lineage, promotion between environments, certified publication, close status, go-live checks and grids.
-- =====================================================================================================

-- Decision 75: what each model of an application holds. input: planners type it (the model's own claims);
-- calc: a rule of the model calculates it on read (a claim may only override one cell); receives: a contract brings it
-- from another model on read, never copied. A model reads only what it holds, so the only way between models is a
-- contract. Models with no rows here (Close, the generic Plan) are not component models and keep today's behaviour.
create table model_account (
  tenant_id uuid not null, model_id int not null, account_id int not null,
  role text not null check (role in ('input','calc','receives')),
  tx_from bigint not null, tx_to bigint,
  tx int8range generated always as (int8range(tx_from, tx_to)) stored,
  foreign key (tenant_id, model_id) references model, foreign key (tenant_id, account_id) references member,
  foreign key (tenant_id, tx_from) references commit_log,
  exclude using gist (tenant_id with =, model_id with =, account_id with =, tx with &&));
create trigger model_account_close before update or delete on model_account for each row execute function ul.close_only();

-- A component model's claim is on an account the model declares as input; a calculated account takes only an override
-- of one cell; a received account takes nothing (the contract brings it). Actuals are not checked: they belong to the
-- close and replace every model's forecast once a month is closed (decision 77).
create function ul.claim_model_scope() returns trigger language plpgsql as $$
declare bad record;
begin
  select n.model_id, n.account_id, n.kind into bad from new_rows n
  where n.scenario_class <> 'actual'
    and exists (select 1 from ul.model_account a where a.tenant_id = n.tenant_id and a.model_id = n.model_id and a.tx_to is null)
    and not exists (select 1 from ul.model_account a where a.tenant_id = n.tenant_id and a.model_id = n.model_id and a.account_id = n.account_id
                      and a.tx_to is null and (a.role = 'input' or (a.role = 'calc' and n.kind = 'override')))
  limit 1;
  if found then
    raise exception 'model % holds account % as %: % claims are refused', (select code from ul.model where tenant_id = ul.t() and model_id = bad.model_id),
      ul.member_code(bad.account_id),
      coalesce((select role from ul.model_account where tenant_id = ul.t() and model_id = bad.model_id and account_id = bad.account_id and tx_to is null), 'nothing'),
      bad.kind;
  end if;
  return null;
end $$;
create trigger claim_model_scope after insert on claim referencing new table as new_rows
  for each statement execute function ul.claim_model_scope();

-- Decision 76: a compiled rule or contract is checked against what the models hold when it is activated, by the database
-- and not only by the compiler: a rule reads only accounts its own model holds and writes one it calculates; a contract
-- reads its source model's accounts and writes accounts the target model declares as received; its timing adds to one.
-- A timing's parts are fractions (numerator, denominator); they must add to exactly one.
create function ul.parts_sum_to_one(p_parts jsonb) returns bool language plpgsql immutable as $$
declare n numeric := 0; d numeric := 1; p jsonb; g numeric;
begin
  for p in select * from jsonb_array_elements(p_parts) loop
    n := n * (p->>2)::numeric + (p->>1)::numeric * d; d := d * (p->>2)::numeric;
    g := gcd(n, d); if g > 1 then n := n / g; d := d / g; end if;
  end loop;
  return n = d;
end $$;

create function ul.compiled_check() returns trigger language plpgsql as $$
declare c jsonb := new.body->'compiled'; r jsonb; m int; bad text; s numeric := 0;
begin
  if new.status <> 'active' or c is null or new.kind not in ('rule', 'model_contract') then return new; end if;
  if tg_op = 'UPDATE' and old.status = 'active' then return new; end if;
  for r in select * from jsonb_array_elements(c->'reads') loop
    select model_id into m from ul.model where tenant_id = new.tenant_id and application_id = new.application_id and code = r->>'model';
    if not exists (select 1 from ul.model_account a join ul.member x on x.tenant_id = a.tenant_id and x.member_id = a.account_id
                   where a.tenant_id = new.tenant_id and a.model_id = m and x.code = r->>'account' and a.tx_to is null) then
      raise exception '% %: model % does not hold %', new.kind, new.code, r->>'model', r->>'account'; end if;
    if new.kind = 'rule' and r->>'model' <> c->'target'->>'model' then
      raise exception 'rule %: reads % from model %; another model''s account comes only through a contract', new.code, r->>'account', r->>'model'; end if;
  end loop;
  for r in select * from jsonb_array_elements(case when new.kind = 'rule' then jsonb_build_array(c->'target') else c->'target' end) loop
    select model_id into m from ul.model where tenant_id = new.tenant_id and application_id = new.application_id and code = r->>'model';
    if not exists (select 1 from ul.model_account a join ul.member x on x.tenant_id = a.tenant_id and x.member_id = a.account_id
                   where a.tenant_id = new.tenant_id and a.model_id = m and x.code = r->>'account' and a.tx_to is null
                     and a.role = case when new.kind = 'rule' then 'calc' else 'receives' end) then
      raise exception '% %: model % does not declare % as %', new.kind, new.code, r->>'model', r->>'account',
        case when new.kind = 'rule' then 'calculated' else 'received' end; end if;
  end loop;
  if new.kind = 'model_contract' and not ul.parts_sum_to_one(c->'timing'->'parts') then
    raise exception 'contract %: its timing does not add up to one', new.code; end if;
  return new;
end $$;
create trigger definition_compiled_check before insert or update on definition for each row execute function ul.compiled_check();

-- Decision 75: what stops a contract from placing everything it reads, as at the plan's months: a source member with no
-- link of the grain's type at the month (the amount would be dropped), assignment shares that do not add to one, an
-- account a model no longer holds, a timing that does not add to one. The calculation on read (ulp/rules.Calc) counts the
-- same unplaced amounts and reconciles every contract: source = placed + after the window + replaced by actuals + unplaced.
create function ul.contract_breaks(p_scenario int, p_from date default null, p_to date default null)
returns table (contract text, version int, break text, member text, period text, claims bigint) language plpgsql stable as $$
#variable_conflict use_column
declare d record; g jsonb; col text; lt int; sm int; s numeric;
begin
  for d in select x.code, x.version, x.body->'compiled' c, x.application_id app from ul.definition x
           where x.tenant_id = ul.t() and x.kind = 'model_contract' and x.status = 'active' and x.tx_to is null loop
    select model_id into sm from ul.model where tenant_id = ul.t() and application_id = d.app and code = d.c->>'source_model';
    if not ul.parts_sum_to_one(d.c->'timing'->'parts') then
      contract := d.code; version := d.version; break := 'timing'; member := null; period := null; claims := null; return next; end if;
    return query
      select d.code, d.version, 'model_scope', mv.a, null::text, null::bigint
      from (select r->>'account' a, r->>'model' m, 'any' need from jsonb_array_elements(d.c->'reads') r
            union all select r->>'account', r->>'model', 'receives' from jsonb_array_elements(d.c->'target') r) mv
      where not exists (select 1 from ul.model_account a join ul.model mo on mo.tenant_id = a.tenant_id and mo.model_id = a.model_id
                          join ul.member x on x.tenant_id = a.tenant_id and x.member_id = a.account_id
                        where a.tenant_id = ul.t() and mo.application_id = d.app and mo.code = mv.m and x.code = mv.a and a.tx_to is null
                          and (mv.need = 'any' or a.role = mv.need));
    for g in select * from jsonb_array_elements(d.c->'grains') loop
      continue when g->>'link_type' is null;
      select ul.dim_column(dim_id) into col from ul.dim where tenant_id = ul.t() and application_id = d.app and code = g->>'source_dim';
      lt := ul.lt(d.app, g->>'link_type');
      return query execute format($q$
        select %L::text, %s, 'unmapped', m.code, p.label, count(*)
        from ul.claim c join ul.period p on p.tenant_id = c.tenant_id and p.period_id = c.period_id
        join ul.member m on m.tenant_id = c.tenant_id and m.member_id = c.%I
        where c.tenant_id = ul.t() and c.scenario_id = $1 and c.model_id = $2 and c.workspace_id is null and c.%I is not null
          and ($3::date is null or p.ends >= $3) and ($4::date is null or p.starts <= $4)
          and not exists (select 1 from ul.claim_retraction r where r.tenant_id = c.tenant_id and r.scenario_class = c.scenario_class
                            and r.fiscal_year = c.fiscal_year and r.claim_id = c.claim_id)
          and not exists (select 1 from ul.link l where l.tenant_id = c.tenant_id and l.link_type_id = $5 and l.from_member_id = c.%I
                            and l.change_set_id is null and l.tx_to is null and l.valid @> p.ends)
        group by m.code, p.label, p.starts order by p.starts, m.code $q$, d.code, d.version, col, col, col)
      using p_scenario, sm, p_from, p_to, lt;
      return query execute format($q$
        select %L::text, %s, 'weights', m.code, p.label, null::bigint
        from (select distinct c.%I mem, c.period_id from ul.claim c where c.tenant_id = ul.t() and c.scenario_id = $1 and c.model_id = $2
                and c.workspace_id is null and c.%I is not null) c
        join ul.period p on p.tenant_id = ul.t() and p.period_id = c.period_id
        join ul.member m on m.tenant_id = ul.t() and m.member_id = c.mem
        where ($3::date is null or p.ends >= $3) and ($4::date is null or p.starts <= $4)
          and (select sum(l.weight) from ul.link l where l.tenant_id = ul.t() and l.link_type_id = $5 and l.from_member_id = c.mem
                 and l.change_set_id is null and l.tx_to is null and l.valid @> p.ends) <> 1
        order by p.starts, m.code $q$, d.code, d.version, col, col)
      using p_scenario, sm, p_from, p_to, lt;
    end loop;
  end loop;
end $$;
grant execute on function ul.contract_breaks(int, date, date) to app;

-- Decision 75: a plan snapshot pins the exact version of every rule and contract in force (through its rule set, so the
-- rule_set_hash covers them), and an approval (its publication) is refused while a contract it pins has a break.
create function ul.snapshot_pins_models() returns trigger language plpgsql as $$
declare missing text;
begin
  if new.purpose <> 'plan_version' then return new; end if;
  select string_agg(d.kind || ' ' || d.code || ' v' || d.version, ', ' order by d.kind, d.code) into missing
  from ul.definition d
  where d.tenant_id = new.tenant_id and d.application_id = new.application_id and d.status = 'active' and d.tx_to is null
    and d.kind in ('rule', 'model_contract') and d.body ? 'compiled'
    and not exists (select 1 from ul.definition_ref r where r.tenant_id = d.tenant_id and r.definition_id = new.rule_set_id
                      and r.ref_role = 'pins' and r.to_definition_id = d.definition_id);
  if missing is not null then raise exception 'a plan snapshot pins every rule and contract in force; its rule set misses %', missing; end if;
  return new;
end $$;
create trigger snapshot_pins_models before insert on snapshot for each row execute function ul.snapshot_pins_models();

create function ul.publication_contracts() returns trigger language plpgsql as $$
declare b record; p0 date; p1 date;
begin
  if new.kind <> 'plan_version' then return new; end if;
  select min(p.starts), max(p.ends) into p0, p1 from ul.snapshot s join ul.period p on p.tenant_id = s.tenant_id
    and p.period_id in (s.period_from_id, s.period_to_id)
  where s.tenant_id = new.tenant_id and s.snapshot_id = new.snapshot_id;
  select * into b from ul.contract_breaks(new.scenario_id, p0, p1) x
  where exists (select 1 from ul.definition_ref r join ul.definition d on d.tenant_id = r.tenant_id and d.definition_id = r.to_definition_id
                where r.tenant_id = new.tenant_id and r.definition_id = new.rule_set_id and r.ref_role = 'pins' and d.code = x.contract) limit 1;
  if found then
    raise exception 'approval refused: contract % v% has a break (% %, %)', b.contract, b.version, b.break, coalesce(b.member, ''), coalesce(b.period, ''); end if;
  return new;
end $$;
create trigger publication_contracts before insert on publication for each row execute function ul.publication_contracts();

-- Decision 77: the rolling forecast as a process. When an actual month closes (an 'all' lock on the actual scenario for
-- every entity), the forecast rolls: its setting moves actuals-through to that month and the horizon one month on (a new
-- setting row; the old one is closed, so an as-of read still sees the forecast as it was); the forecast is locked for
-- input in the closed month; and the month that enters the horizon is seeded with the input drivers of the month before it
-- (carry forward), unless a planner has already planned it. A month rolls only once, in order, and only when closed. Reads
-- (ulp/rules.Calc) then take actuals up to actuals-through and calculate the forecast after it.
create function ul.roll_forecast(p_code text, p_closed text, p_actor uuid) returns jsonb language plpgsql as $$
declare d jsonb; app int; fsc int; asc_ int; pid int; prev ul.scenario_setting; n bigint; nxt int; enter int; before_enter int;
        h int; seeded bigint := 0; ak text;
begin
  select x.body, x.application_id into d, app from ul.definition x where x.tenant_id = ul.t() and x.kind = 'rolling_forecast' and x.code = p_code
     and x.status = 'active' and x.tx_to is null;
  if d is null then raise exception 'no rolling forecast %', p_code; end if;
  select kind into ak from ul.principal where tenant_id = ul.t() and principal_id = p_actor;
  if ak = 'agent' then raise exception 'an AI agent cannot roll the forecast'; end if;
  select scenario_id into fsc from ul.scenario where tenant_id = ul.t() and application_id = app and code = d->>'scenario';
  select scenario_id into asc_ from ul.scenario where tenant_id = ul.t() and application_id = app and code = d->>'actual';
  h := (d->>'horizon')::int;
  select p.period_id into pid from ul.period p where p.tenant_id = ul.t() and p.label = p_closed and p.grain = 'period';
  if pid is null then raise exception 'no period %', p_closed; end if;
  if not exists (select 1 from ul.data_lock l where l.tenant_id = ul.t() and l.scenario_id = asc_ and l.period_id = pid and l.entity_id is null
                   and l.level = 'all' and l.tx_to is null) then
    raise exception 'the forecast rolls only past a closed month: % is not closed in %', p_closed, d->>'actual'; end if;
  select * into prev from ul.scenario_setting where tenant_id = ul.t() and scenario_id = fsc and tx_to is null;
  if prev.actuals_through_period_id is not null then
    select p2.period_id into nxt from ul.period p1 join ul.period p2 on p2.tenant_id = p1.tenant_id and p2.grain = 'period' and p2.starts > p1.starts
     where p1.tenant_id = ul.t() and p1.period_id = prev.actuals_through_period_id order by p2.starts limit 1;
    if nxt <> pid then raise exception 'the forecast rolls one month at a time: the next month to roll is %',
      (select label from ul.period where tenant_id = ul.t() and period_id = nxt); end if;
  end if;
  n := ul.begin_commit(p_actor, 'config', sha256(convert_to('roll ' || p_code || ' ' || p_closed, 'utf8')));
  if prev.tx_from is not null then
    update ul.scenario_setting set tx_to = n where tenant_id = ul.t() and scenario_id = fsc and tx_to is null; end if;
  select x.period_id into nxt from ul.period x where x.tenant_id = ul.t() and x.grain = 'period'
    and x.starts > (select starts from ul.period where tenant_id = ul.t() and period_id = pid) order by x.starts limit 1;
  insert into ul.scenario_setting (tenant_id, scenario_id, start_period_id, actuals_through_period_id, horizon_periods, rolling,
                                   inherits_from_scenario_id, rate_scenario_id, price_case_scenario_id, leaf_grain, annual_after_period_id, tx_from)
  values (ul.t(), fsc, nxt, pid, h, true, asc_, prev.rate_scenario_id, prev.price_case_scenario_id, coalesce(prev.leaf_grain, 'period'),
          prev.annual_after_period_id, n);
  insert into ul.data_lock (tenant_id, scenario_id, period_id, entity_id, level, reason, tx_from)
  values (ul.t(), fsc, pid, null, 'input', 'actuals replace the forecast up to ' || p_closed, n);
  -- the month entering the horizon, and the month before it
  select x.period_id into enter from (select y.period_id, y.starts from ul.period y where y.tenant_id = ul.t() and y.grain = 'period'
     and y.starts >= (select starts from ul.period where tenant_id = ul.t() and period_id = nxt) order by y.starts limit h) x order by x.starts desc limit 1;
  select x.period_id into before_enter from ul.period x where x.tenant_id = ul.t() and x.grain = 'period'
    and x.starts < (select starts from ul.period where tenant_id = ul.t() and period_id = enter) order by x.starts desc limit 1;
  if d->>'seed' = 'carry_forward' and not exists (select 1 from ul.claim c where c.tenant_id = ul.t() and c.scenario_id = fsc and c.period_id = enter
                                                    and c.workspace_id is null) then
    insert into ul.claim (tenant_id, scenario_class, fiscal_year, tx, application_id, model_id, scenario_id, period_id, entity_id, account_id,
                          flow_id, origin_id, counterparty_id, book_id, d1, d2, d3, d4, d5, d6, d7, d8, d9, d10, unit_id, amount, kind)
    select c.tenant_id, c.scenario_class, (select fiscal_year from ul.period where tenant_id = ul.t() and period_id = enter), n, c.application_id,
           c.model_id, c.scenario_id, enter, c.entity_id, c.account_id, c.flow_id, c.origin_id, c.counterparty_id, c.book_id,
           c.d1, c.d2, c.d3, c.d4, c.d5, c.d6, c.d7, c.d8, c.d9, c.d10, c.unit_id, sum(c.amount), 'driver'
    from ul.claim c
    where c.tenant_id = ul.t() and c.scenario_id = fsc and c.period_id = before_enter and c.workspace_id is null
      and exists (select 1 from ul.model_account a where a.tenant_id = c.tenant_id and a.model_id = c.model_id and a.account_id = c.account_id
                    and a.role = 'input' and a.tx_to is null)
      and not exists (select 1 from ul.claim_retraction r where r.tenant_id = c.tenant_id and r.scenario_class = c.scenario_class
                        and r.fiscal_year = c.fiscal_year and r.claim_id = c.claim_id)
    group by c.tenant_id, c.scenario_class, c.application_id, c.model_id, c.scenario_id, c.entity_id, c.account_id, c.flow_id, c.origin_id,
             c.counterparty_id, c.book_id, c.d1, c.d2, c.d3, c.d4, c.d5, c.d6, c.d7, c.d8, c.d9, c.d10, c.unit_id
    having sum(c.amount) <> 0;
    get diagnostics seeded = row_count;
  end if;
  return jsonb_build_object('tx', n, 'actuals_through', p_closed, 'start', (select label from ul.period where tenant_id = ul.t() and period_id = nxt),
                            'horizon_end', (select label from ul.period where tenant_id = ul.t() and period_id = enter), 'seeded_claims', seeded);
end $$;

-- Decision 79: staging and transformation between a file and the claims. A file is staged as it arrived (one row per
-- source row, the raw fields kept with their hash), each transformation is a recorded step (map through the one mapping
-- table, derive, convert, filter with a reason, aggregate) naming the transform definition version that ran it, with
-- rows and totals in and out, and the lines it produces name the source rows and steps behind them. Posting creates the
-- load batch (the file's hash, so the same file twice is refused) and the claims, and every claim's line is kept, so
-- lineage runs claim -> line -> steps -> source rows -> file. Nothing is posted unless every row is accounted for (posted
-- or dropped with a reason) and the lines add up to the file's control totals in every currency.
create table staging_batch (
  tenant_id uuid not null, staging_id uuid not null, system_id int not null, contract_id uuid not null,
  file_name text not null, file_hash bytea not null, row_count int not null, control_totals jsonb not null,
  staged_by uuid not null, tx bigint not null,
  primary key (tenant_id, staging_id),
  foreign key (tenant_id, system_id) references external_system, foreign key (tenant_id, contract_id) references definition,
  foreign key (tenant_id, staged_by) references principal, foreign key (tenant_id, tx) references commit_log);
create trigger staging_batch_append_only before update or delete on staging_batch for each row execute function ul.append_only();
create table staging_row (
  tenant_id uuid not null, staging_id uuid not null, row_no int not null, raw jsonb not null,
  raw_hash bytea generated always as (sha256(jsonb_send(raw))) stored,
  primary key (tenant_id, staging_id, row_no), foreign key (tenant_id, staging_id) references staging_batch);
create trigger staging_row_append_only before update or delete on staging_row for each row execute function ul.append_only();
create table staging_step (
  tenant_id uuid not null, staging_id uuid not null, step_no int not null,
  kind text not null check (kind in ('map','derive','convert','filter','aggregate','split')),
  transform_id uuid not null, detail jsonb not null, rows_in int not null, rows_out int not null,
  totals_in jsonb, totals_out jsonb,
  primary key (tenant_id, staging_id, step_no), foreign key (tenant_id, staging_id) references staging_batch,
  foreign key (tenant_id, transform_id) references definition);
create trigger staging_step_append_only before update or delete on staging_step for each row execute function ul.append_only();
create table staging_line (
  tenant_id uuid not null, staging_id uuid not null, line_no int not null,
  source_rows int[] not null check (cardinality(source_rows) > 0), steps int[] not null,
  line jsonb,                                   -- the claim it becomes, in codes (scenario, period, entity, account, flow, dims, amount, unit)
  dropped text,                                 -- why it is not posted (filter); null = posted
  primary key (tenant_id, staging_id, line_no), foreign key (tenant_id, staging_id) references staging_batch,
  check (dropped is not null or line is not null));
create trigger staging_line_append_only before update or delete on staging_line for each row execute function ul.append_only();
create table staging_posting (
  tenant_id uuid not null, staging_id uuid not null, line_no int not null, scenario_class text not null, fiscal_year smallint not null,
  claim_id bigint not null, load_batch_id uuid not null,
  primary key (tenant_id, staging_id, line_no),
  foreign key (tenant_id, staging_id, line_no) references staging_line,
  foreign key (tenant_id, scenario_class, fiscal_year, claim_id) references claim,
  foreign key (tenant_id, load_batch_id) references load_batch);
create unique index staging_posting_claim on staging_posting (tenant_id, claim_id);
create trigger staging_posting_append_only before update or delete on staging_posting for each row execute function ul.append_only();

create function ul.stage_post(p_staging uuid, p_actor uuid, p_app int default null) returns jsonb language plpgsql as $$
declare b ul.staging_batch; n bigint; lb uuid := gen_random_uuid(); missing int[]; bad record; got jsonb; posted bigint; v_line record;
        f ul.claim; cid bigint;
begin
  select * into b from ul.staging_batch where tenant_id = ul.t() and staging_id = p_staging;
  if b.staging_id is null then raise exception 'no staging batch %', p_staging; end if;
  if exists (select 1 from ul.staging_posting where tenant_id = ul.t() and staging_id = p_staging) then
    raise exception 'staging batch % is already posted', p_staging; end if;
  if (select count(*) from ul.staging_row where tenant_id = ul.t() and staging_id = p_staging) <> b.row_count then
    raise exception 'the file has % rows but % are staged', b.row_count, (select count(*) from ul.staging_row where tenant_id = ul.t() and staging_id = p_staging); end if;
  -- every source row ends up in a line, posted or dropped with a reason
  select array_agg(r.row_no order by r.row_no) into missing from ul.staging_row r
   where r.tenant_id = ul.t() and r.staging_id = p_staging
     and not exists (select 1 from ul.staging_line l where l.tenant_id = r.tenant_id and l.staging_id = r.staging_id and r.row_no = any(l.source_rows));
  if missing is not null then raise exception 'source rows % reach no line', missing[1:10]; end if;
  -- the lines add up to the file's control totals in every currency (dropped lines count as what the file held)
  select coalesce(jsonb_object_agg(u, s), '{}') into got from (
    select coalesce(l.line->>'unit', l.line->>'source_unit') u, sum((l.line->>'amount')::numeric) s
    from ul.staging_line l where l.tenant_id = ul.t() and l.staging_id = p_staging and l.line is not null group by 1) x;
  if got is distinct from (b.control_totals->'amount_by_unit') then
    raise exception 'the lines add up to % but the file''s control totals are %', got, b.control_totals->'amount_by_unit'; end if;
  n := ul.begin_commit(p_actor, 'load', b.file_hash);
  insert into ul.load_batch (tenant_id, load_batch_id, system_id, contract_id, file_hash, row_count, control_totals, tx)
  values (ul.t(), lb, b.system_id, b.contract_id, b.file_hash, b.row_count, b.control_totals, n);
  for v_line in select * from ul.staging_line where tenant_id = ul.t() and staging_id = p_staging and dropped is null order by line_no loop
    begin
      -- the application the file is loaded into: the caller's (ledger.load_file), else the contract's
      f := ul.api_line(coalesce(p_app, (select application_id from ul.definition where tenant_id = ul.t() and definition_id = b.contract_id)), v_line.line,
                       coalesce(v_line.line->>'origin', 'O_LEDGER'));
    insert into ul.claim (tenant_id, scenario_class, fiscal_year, tx, application_id, model_id, scenario_id, period_id, entity_id, account_id, flow_id,
                          origin_id, counterparty_id, book_id, d1, d2, d3, d4, d5, d6, d7, d8, d9, d10, unit_id, amount, kind, load_batch_id, source_row)
    values (ul.t(), f.scenario_class, f.fiscal_year, n, f.application_id,
            case when f.scenario_class = 'actual' then (select model_id from ul.model where tenant_id = ul.t() and application_id = f.application_id and kind = 'close' order by model_id limit 1)
                 else f.model_id end,
            f.scenario_id, f.period_id, f.entity_id, f.account_id, f.flow_id, f.origin_id, f.counterparty_id, f.book_id,
            f.d1, f.d2, f.d3, f.d4, f.d5, f.d6, f.d7, f.d8, f.d9, f.d10, f.unit_id, f.amount,
            case when f.scenario_class = 'actual' then 'fact' else 'input' end, lb, v_line.line_no)
    returning claim_id into cid;
    exception when others then      -- every check the claim passes (combinations, model scope, locks) names the line and its rows
      raise exception 'line % (source rows %): %', v_line.line_no, v_line.source_rows, sqlerrm;
    end;
    insert into ul.staging_posting values (ul.t(), p_staging, v_line.line_no, f.scenario_class, f.fiscal_year, cid, lb);
  end loop;
  get diagnostics posted = row_count;
  return jsonb_build_object('tx', n, 'load_batch', lb, 'claims', (select count(*) from ul.staging_posting where tenant_id = ul.t() and staging_id = p_staging),
                            'dropped', (select count(*) from ul.staging_line where tenant_id = ul.t() and staging_id = p_staging and dropped is not null));
end $$;

-- Lineage of one claim, back to the file: the line it was posted from, the steps that made the line, the source rows
create function ul.claim_lineage(p_claim bigint) returns jsonb language sql stable as $$
  select jsonb_build_object(
    'claim', p.claim_id, 'file', b.file_name, 'file_hash', encode(b.file_hash, 'hex'), 'system', (select code from ul.external_system where tenant_id = b.tenant_id and system_id = b.system_id),
    'contract', (select code || ' v' || version from ul.definition where tenant_id = b.tenant_id and definition_id = b.contract_id),
    'line', l.line_no, 'line_values', l.line,
    'steps', (select jsonb_agg(jsonb_build_object('step', s.step_no, 'kind', s.kind, 'transform', d.code || ' v' || d.version, 'detail', s.detail) order by s.step_no)
              from ul.staging_step s join ul.definition d on d.tenant_id = s.tenant_id and d.definition_id = s.transform_id
              where s.tenant_id = l.tenant_id and s.staging_id = l.staging_id and s.step_no = any(l.steps)),
    'source_rows', (select jsonb_agg(jsonb_build_object('row', r.row_no, 'raw', r.raw, 'raw_sha256', encode(r.raw_hash, 'hex')) order by r.row_no)
                    from ul.staging_row r where r.tenant_id = l.tenant_id and r.staging_id = l.staging_id and r.row_no = any(l.source_rows)))
  from ul.staging_posting p
  join ul.staging_line l on l.tenant_id = p.tenant_id and l.staging_id = p.staging_id and l.line_no = p.line_no
  join ul.staging_batch b on b.tenant_id = p.tenant_id and b.staging_id = p.staging_id
  where p.tenant_id = ul.t() and p.claim_id = p_claim $$;

-- the one mapping table, inbound: a source code of a field to a member, as at a date (decision 79 reads it in its map step)
create function ul.map_inbound(p_system int, p_field text, p_code text, p_date date) returns int language sql stable as $$
  select target_member_id from ul.mapping where tenant_id = ul.t() and direction = 'inbound' and system_id = p_system and source_field = p_field
    and match = 'exact' and source_code = p_code and valid @> p_date and tx_to is null order by priority limit 1 $$;

-- Decision 80: promotion between environments. A tenant is one environment of an organisation (dev, test, prod, sandbox).
-- What moves is a package in the pack format, built by code from the source (definitions, rules and contracts as their
-- source text, what the models hold, the accounts they need), with its diff against the target and its content hash.
-- The target records the request; a person other than the requester approves it (never an agent); it is applied by the
-- loader like any extension and reconciled (every definition in the target now has the source's content, every rule and
-- contract compiles there, the rule graph has no cycle) before it counts as applied. Promotion runs dev -> test -> prod:
-- prod takes only a package whose exact content was applied and reconciled in test of the same organisation.
create table promotion (
  tenant_id uuid not null, promotion_id uuid not null, package_sha256 text not null check (package_sha256 ~ '^[0-9a-f]{64}$'),
  source_tenant_id uuid not null, source_env text not null, target_env text not null,
  package jsonb not null, diff jsonb not null,
  status text not null default 'requested' check (status in ('requested','approved','applied','failed','rejected')),
  requested_by uuid not null, approved_by uuid, reconcile jsonb, error text, requested_tx bigint not null, decided_tx bigint,
  primary key (tenant_id, promotion_id),
  foreign key (tenant_id, requested_by) references principal, foreign key (tenant_id, approved_by) references principal,
  foreign key (tenant_id, requested_tx) references commit_log, foreign key (tenant_id, decided_tx) references commit_log);
create trigger promotion_columns before update or delete on promotion
  for each row execute function ul.only_columns('status', '!approved_by', '!reconcile', '!error', '!decided_tx');

-- which packages each environment of an organisation has applied (not one tenant's data: read across the organisation's
-- environments, so prod can see that test applied the package; row security keeps every organisation to itself)
create table promotion_log (
  org_id uuid not null, package_sha256 text not null, env text not null, tenant_id uuid not null, promotion_id uuid not null,
  applied_at timestamptz not null default now(),
  primary key (org_id, package_sha256, env));
alter table promotion_log enable row level security;
alter table promotion_log force row level security;
create policy promotion_log_org on promotion_log using (org_id = (select org_id from ul.tenant where tenant_id = ul.t()))
  with check (org_id = (select org_id from ul.tenant where tenant_id = ul.t()) and tenant_id = ul.t());
create trigger promotion_log_append_only before update or delete on promotion_log for each row execute function ul.append_only();

create function ul.env_rank(p_env text) returns int language sql immutable as $$
  select case p_env when 'sandbox' then 0 when 'dev' then 1 when 'test' then 2 when 'prod' then 3 end $$;

create function ul.promotion_guard() returns trigger language plpgsql as $$
declare t ul.tenant; k text; src_org uuid;
begin
  select * into t from ul.tenant where tenant_id = new.tenant_id;
  if tg_op = 'INSERT' then
    if new.status <> 'requested' then raise exception 'a promotion starts as requested'; end if;
    if new.target_env <> t.env then raise exception 'this tenant is % , not %', t.env, new.target_env; end if;
    if new.source_tenant_id = new.tenant_id then raise exception 'a promotion comes from another environment'; end if;
    if ul.env_rank(new.target_env) <> ul.env_rank(new.source_env) + 1 then
      raise exception 'promotion runs dev -> test -> prod one step at a time, not % -> %', new.source_env, new.target_env; end if;
    if encode(sha256(convert_to(new.package::text, 'utf8')), 'hex') <> new.package_sha256 then
      raise exception 'the package does not match its hash'; end if;
    if new.target_env = 'prod' and not exists (select 1 from ul.promotion_log l where l.package_sha256 = new.package_sha256 and l.env = 'test') then
      raise exception 'prod takes only a package that was applied and reconciled in test'; end if;
    return new;
  end if;
  if old.status in ('applied', 'failed', 'rejected') then raise exception 'promotion % is already %', old.promotion_id, old.status; end if;
  if new.status = 'approved' then
    if old.status <> 'requested' then raise exception 'only a requested promotion is approved'; end if;
    select kind into k from ul.principal where tenant_id = new.tenant_id and principal_id = new.approved_by;
    if k is distinct from 'person' then raise exception 'a person approves a promotion, never an agent or a service'; end if;
    if new.approved_by = old.requested_by then raise exception 'the requester of a promotion cannot approve it'; end if;
  elsif new.status = 'applied' then
    if old.status <> 'approved' then raise exception 'a promotion is applied only once approved'; end if;
    if coalesce((new.reconcile->>'ok')::bool, false) is not true then raise exception 'a promotion counts as applied only when it reconciles'; end if;
    insert into ul.promotion_log (org_id, package_sha256, env, tenant_id, promotion_id) values (t.org_id, new.package_sha256, t.env, t.tenant_id, new.promotion_id);
  elsif new.status = 'rejected' and new.approved_by is null then raise exception 'a rejection names who rejected';
  end if;
  return new;
end $$;
create trigger promotion_guard before insert or update on promotion for each row execute function ul.promotion_guard();

-- Decision 81: certified publication as one flow. A plan version is a snapshot of every model's cells as calculated on
-- read at its as-of commit (rules and contracts pinned through its rule set), built twice to prove it deterministic, with
-- its content hash, control totals and manifest; it is signed off by its publication (a person other than the preparer,
-- every contract it pins free of breaks); its export must carry exactly the snapshot's content hash, row count and
-- control totals; and a certificate ties the four together in one hash anyone can recompute. A certificate is refused
-- unless every step before it is done.
create function ul.export_reconcile() returns trigger language plpgsql as $$
declare s ul.snapshot;
begin
  if new.snapshot_id is null or new.status not in ('built', 'delivered', 'acknowledged') then return new; end if;
  select * into s from ul.snapshot where tenant_id = new.tenant_id and snapshot_id = new.snapshot_id;
  if s.status not in ('built', 'approved') then raise exception 'an export reads a built or approved snapshot'; end if;
  if new.content_hash is distinct from s.base_root then raise exception 'the export''s content is not the snapshot''s'; end if;
  if new.row_count is distinct from s.row_count then raise exception 'the export has % rows, the snapshot %', new.row_count, s.row_count; end if;
  if new.control_totals is distinct from s.control_totals then raise exception 'the export''s control totals differ from the snapshot''s'; end if;
  if new.as_of_tx <> s.as_of_tx or new.rule_set_hash <> s.rule_set_hash then raise exception 'the export carries the snapshot''s own pins'; end if;
  return new;
end $$;
create trigger export_reconcile before insert or update on export_run for each row execute function ul.export_reconcile();

create table certification (
  tenant_id uuid not null, certificate_id uuid not null, snapshot_id uuid not null, publication_id uuid not null, export_run_id uuid not null,
  certificate_sha256 bytea not null, certified_by uuid not null, tx bigint not null,
  primary key (tenant_id, certificate_id), unique (tenant_id, snapshot_id),
  foreign key (tenant_id, snapshot_id) references snapshot, foreign key (tenant_id, publication_id) references publication,
  foreign key (tenant_id, export_run_id) references export_run, foreign key (tenant_id, certified_by) references principal,
  foreign key (tenant_id, tx) references commit_log);
create trigger certification_append_only before update or delete on certification for each row execute function ul.append_only();

-- what a certificate's hash is over, in this order, hex, joined by '|': snapshot id, manifest hash, content hash, rule set
-- hash, structure hash, rates hash, publication id, export file hash
create function ul.certificate_hash(p_snapshot uuid, p_export uuid) returns bytea language sql stable as $$
  select sha256(convert_to(concat_ws('|', s.snapshot_id::text, encode(s.manifest_hash, 'hex'), encode(s.base_root, 'hex'), encode(s.rule_set_hash, 'hex'),
                                     encode(s.structure_hash, 'hex'), encode(s.rates_hash, 'hex'), p.publication_id::text, encode(x.file_hash, 'hex')), 'utf8'))
  from ul.snapshot s join ul.publication p on p.tenant_id = s.tenant_id and p.snapshot_id = s.snapshot_id
  join ul.export_run x on x.tenant_id = s.tenant_id and x.snapshot_id = s.snapshot_id and x.export_run_id = p_export
  where s.tenant_id = ul.t() and s.snapshot_id = p_snapshot $$;

create function ul.certify(p_snapshot uuid, p_export uuid, p_actor uuid) returns uuid language plpgsql as $$
declare s ul.snapshot; p ul.publication; x ul.export_run; k text; n bigint; c uuid := gen_random_uuid();
begin
  select * into s from ul.snapshot where tenant_id = ul.t() and snapshot_id = p_snapshot;
  if s.status is distinct from 'approved' then raise exception 'certify an approved snapshot (this one is %)', coalesce(s.status, 'missing'); end if;
  if not ul.snapshot_stamp_ok(p_snapshot) then raise exception 'the snapshot''s structure or rates stamp no longer verifies'; end if;
  select * into p from ul.publication where tenant_id = ul.t() and snapshot_id = p_snapshot;
  select * into x from ul.export_run where tenant_id = ul.t() and export_run_id = p_export and snapshot_id = p_snapshot;
  if x.export_run_id is null or x.status not in ('built', 'delivered', 'acknowledged') then raise exception 'certify with a built export of this snapshot'; end if;
  select kind into k from ul.principal where tenant_id = ul.t() and principal_id = p_actor;
  if k is distinct from 'person' then raise exception 'a person certifies, never an agent or a service'; end if;
  n := ul.begin_commit(p_actor, 'publication', ul.certificate_hash(p_snapshot, p_export));
  insert into ul.certification values (ul.t(), c, p_snapshot, p.publication_id, p_export, ul.certificate_hash(p_snapshot, p_export), p_actor, n);
  return c;
end $$;

-- Decision 83: what must hold before a tenant goes live. The plan-combination rules may not contradict each other for any
-- member (ul.input_rule_conflicts, decision 74), every contract's definition places what it reads (timing, what the models
-- hold), and the rule graph has no cycle. Each failing item is named; go-live is refused until all are resolved (an
-- exception link, a corrected link, a corrected definition).
create function ul.go_live_checks(p_app int)
returns table (check_name text, detail text) language plpgsql as $$
begin
  return query select 'plan_combination_conflict'::text, c.from_dim || ' ' || c.member || ' -> ' || c.to_dim || ' (' || array_to_string(c.rules, ', ') || ')'
    from ul.input_rule_conflicts(p_app, current_date) c;
  return query select 'contract'::text, b.contract || ' ' || b.break || coalesce(' ' || b.member, '')
    from ul.contract_breaks(null) b where b.break in ('timing', 'model_scope');
  begin
    perform count(*) from ul.rule_order(p_app);
  exception when others then
    return query select 'rule_graph'::text, sqlerrm;
  end;
  -- decision 119: a declared loop has exactly one solved rule, and all its rules calculate accounts of one model
  return query select 'rule_loop'::text, x.loop || ': ' || x.problem from (
    select d.body->'compiled'->'loop'->>'name' loop,
           case when count(*) filter (where (d.body->'compiled'->'loop'->>'solved')::bool) <> 1
                then format('%s rules marked solved, one is needed', count(*) filter (where (d.body->'compiled'->'loop'->>'solved')::bool))
                when count(distinct d.body->'compiled'->'target'->>'model') > 1 then 'its rules calculate accounts of more than one model' end problem
    from ul.definition d
    where d.tenant_id = ul.t() and d.application_id = p_app and d.tx_to is null and d.status = 'active' and d.body->'compiled' ? 'loop'
    group by 1) x where x.problem is not null;
  -- decision 204: model health errors (a measure or qualifier with no meaning, a required attribute missing) block go-live
  return query select h.finding, h.object || ': ' || h.detail from ul.catalogue_health(p_app) h where h.severity = 'error';
end $$;

-- Decision 82: close status on the close calendar. Each task's state per period and entity (null = the group) is an
-- append-only event; a task is done only when every task it needs is done, and reopened only when nothing that needs it
-- is done. ul.close_status gives each task's state, what still blocks it, and the hours left on the critical path.
create table close_task_event (
  tenant_id uuid not null, event_id bigint generated always as identity, period_id int not null, entity_id int, task_id int not null,
  status text not null check (status in ('started','done','reopened')), actor_id uuid not null, note text, tx bigint not null,
  primary key (tenant_id, event_id),
  foreign key (tenant_id, period_id) references period, foreign key (tenant_id, entity_id) references member,
  foreign key (tenant_id, task_id) references member, foreign key (tenant_id, actor_id) references principal,
  foreign key (tenant_id, tx) references commit_log);
create trigger close_task_event_append_only before update or delete on close_task_event for each row execute function ul.append_only();

create function ul.close_task_state(p_period int, p_entity int, p_task int) returns text language sql stable as $$
  select coalesce((select status from ul.close_task_event where tenant_id = ul.t() and period_id = p_period and entity_id is not distinct from p_entity
                   and task_id = p_task order by event_id desc limit 1), 'not_started') $$;

create function ul.close_task_guard() returns trigger language plpgsql as $$
declare lt int := ul.lt(1, 'task_after'); open_ text; d date;
begin
  select ends into d from ul.period where tenant_id = new.tenant_id and period_id = new.period_id;
  if new.status = 'done' then
    select string_agg(m.code, ', ' order by m.code) into open_ from ul.link l join ul.member m on m.tenant_id = l.tenant_id and m.member_id = l.to_member_id
    where l.tenant_id = new.tenant_id and l.link_type_id = lt and l.from_member_id = new.task_id and l.change_set_id is null and l.tx_to is null
      and l.valid @> d and ul.close_task_state(new.period_id, new.entity_id, l.to_member_id) <> 'done';
    if open_ is not null then raise exception '% cannot be done before %', ul.member_code(new.task_id), open_; end if;
  elsif new.status = 'reopened' then
    select string_agg(m.code, ', ' order by m.code) into open_ from ul.link l join ul.member m on m.tenant_id = l.tenant_id and m.member_id = l.from_member_id
    where l.tenant_id = new.tenant_id and l.link_type_id = lt and l.to_member_id = new.task_id and l.change_set_id is null and l.tx_to is null
      and l.valid @> d and ul.close_task_state(new.period_id, new.entity_id, l.from_member_id) = 'done';
    if open_ is not null then raise exception '% cannot be reopened while % is done', ul.member_code(new.task_id), open_; end if;
  end if;
  return new;
end $$;
create trigger close_task_guard before insert on close_task_event for each row execute function ul.close_task_guard();

create function ul.close_status(p_app int, p_period text, p_entity text default null)
returns table (task text, status text, waits_for text, hours numeric, critical bool, early_finish numeric) language plpgsql as $$
#variable_conflict use_column
declare pid int; d date; ent int; lt int := ul.lt(p_app, 'task_after');
begin
  select period_id, ends into pid, d from ul.period where tenant_id = ul.t() and label = p_period and grain = 'period';
  if p_entity is not null then select member_id into ent from ul.member m join ul.dim x on x.tenant_id = m.tenant_id and x.dim_id = m.dim_id and x.role = 'entity'
                               where m.tenant_id = ul.t() and m.code = p_entity; end if;
  return query
  select cp.task, ul.close_task_state(pid, ent, m.member_id),
         (select string_agg(n.code, ', ' order by n.code) from ul.link l join ul.member n on n.tenant_id = l.tenant_id and n.member_id = l.to_member_id
          where l.tenant_id = ul.t() and l.link_type_id = lt and l.from_member_id = m.member_id and l.change_set_id is null and l.tx_to is null
            and l.valid @> d and ul.close_task_state(pid, ent, l.to_member_id) <> 'done'),
         cp.duration, cp.critical, cp.early_finish
  from ul.critical_path(p_app, 'task_after', 'duration_hours', d) cp
  join ul.member m on m.tenant_id = ul.t() and m.code = cp.task and m.dim_id = (select dim_id from ul.dim where tenant_id = ul.t() and application_id = p_app and code = 'CloseTask')
  order by cp.early_start, cp.task;
end $$;

-- Decision 84: grids, server side. Calculated cells reach SQL readers through the calculation cache (never the record):
-- the engine writes the cells of a scenario as calculated at a commit under the rules in force, keyed by that commit and
-- the hash of the rules; a reader gets them only while that hash is still the one in force.
alter table ul_cache.calc_cache add column counterparty_id int, add column d1 int, add column d2 int, add column d3 int, add column d4 int,
  add column d5 int, add column d6 int, add column d7 int, add column d8 int, add column d9 int, add column d10 int,
  add column sensitivity text not null default 'none', add column how text;
-- Decision 122: a calculation can be cached for readers at a clearance below restricted (view_clearance): it read the
-- inputs more sensitive than that clearance as at the newest approved snapshot (hidden_tx, of the calculation's own
-- scenario), the rest as at its commit. Null view_clearance: a calculation that read everything (the full view).
alter table ul_cache.calc_cache add column view_clearance text, add column hidden_tx bigint;
-- one row per workspace (decision 56: the main line's null counts as one value) and per view
create unique index calc_cache_identity on ul_cache.calc_cache
  (tenant_id, model_id, scenario_id, as_of_tx, rule_set_hash, workspace_id, view_clearance, cell_hash) nulls not distinct;

-- the hash of the rules and contracts in force (kind, code, version and source), the cache's rule key for calculated models
-- Decision 111: the rules and contracts a calculation runs, current (p_tx null) or as at commit p_tx: activated at or
-- before it and not retired by it. The engine reads its definitions through this function and the hash below reads the
-- same rows, so a snapshot's manifest names exactly the rules that made its numbers.
create function ul.calc_definitions(p_app int, p_tx bigint default null)
returns table (definition_id uuid, kind text, code text, version int, body jsonb) language sql stable as $$
  select d.definition_id, d.kind, d.code, d.version, d.body from ul.definition d
  where d.tenant_id = ul.t() and d.application_id = p_app and d.kind in ('rule', 'model_contract') and d.status = 'active' and d.body ? 'compiled'
    and case when p_tx is null then d.tx_to is null
             else d.activated_tx <= p_tx and (d.tx_to is null or d.tx_to > p_tx) end $$;

create function ul.calc_rules_hash(p_app int, p_tx bigint default null) returns bytea language sql stable as $$
  select sha256(convert_to(coalesce(string_agg(kind || ':' || code || ':' || version || ':' || coalesce(body->>'source_sha256', ''), ',' order by kind, code), ''), 'utf8'))
  from ul.calc_definitions(p_app, p_tx) $$;

-- Decision 112: a calculation cached at commit p_tx is still the calculation now unless a later commit changed
-- something the engine reads for it: the scenario's claims (or those of the scenario it reads actuals from), a link,
-- a rule or contract, the scenario's settings, a model's accounts, or an entity's currency or a price's unit. Returns
-- the first such commit after p_tx, or null when nothing changed. This is a version comparison, not dependency
-- tracking: it can say "changed" for a change that moves no figure (safe), never "unchanged" for one that does.
create function ul.calc_inputs_changed_after(p_app int, p_scenario int, p_tx bigint) returns bigint language sql stable as $$
  with sc as (select p_scenario s union select inherits_from_scenario_id from ul.scenario_setting
              where tenant_id = ul.t() and scenario_id = p_scenario and inherits_from_scenario_id is not null)
  select min(x) from (
    (select c.tx from ul.claim c where c.tenant_id = ul.t() and c.tx > p_tx and c.workspace_id is null and c.scenario_id in (select s from sc)
     order by c.tx limit 1)
    union all
    select min(least(case when l.tx_from > p_tx then l.tx_from end, case when l.tx_to > p_tx then l.tx_to end))
      from ul.link l where l.tenant_id = ul.t() and l.change_set_id is null and (l.tx_from > p_tx or l.tx_to > p_tx)
    union all
    select min(least(case when d.activated_tx > p_tx then d.activated_tx end, case when d.tx_to > p_tx then d.tx_to end))
      from ul.definition d where d.tenant_id = ul.t() and d.application_id = p_app and d.kind in ('rule', 'model_contract')
       and (d.activated_tx > p_tx or d.tx_to > p_tx)
    union all
    select min(least(case when x.tx_from > p_tx then x.tx_from end, case when x.tx_to > p_tx then x.tx_to end))
      from ul.scenario_setting x where x.tenant_id = ul.t() and x.scenario_id = p_scenario and (x.tx_from > p_tx or x.tx_to > p_tx)
    union all
    select min(least(case when a.tx_from > p_tx then a.tx_from end, case when a.tx_to > p_tx then a.tx_to end))
      from ul.model_account a join ul.model m on m.tenant_id = a.tenant_id and m.model_id = a.model_id
     where a.tenant_id = ul.t() and m.application_id = p_app and (a.tx_from > p_tx or a.tx_to > p_tx)
    union all
    select min(least(case when ma.tx_from > p_tx then ma.tx_from end, case when ma.tx_to > p_tx then ma.tx_to end))
      from ul.member_attr ma join ul.attr_definition ad on ad.tenant_id = ma.tenant_id and ad.attr_id = ma.attr_id
     where ma.tenant_id = ul.t() and ad.code in ('currency', 'per_unit') and (ma.tx_from > p_tx or ma.tx_to > p_tx)
  ) u(x) $$;

-- Decision 93: the better direction of a grid's variance row. The account's own direction comes first (revenue +1,
-- expense -1, ul.benefit_sign). An account with none (balance sheet, statistics) takes the one the grid definition
-- states in variance.better ("higher" or "lower"); with neither it has no direction (null), so the row shows the
-- difference and its percentage but not whether it is good news. A grid may not reverse an account's own direction.
-- A row without an Account key (the grid does not show accounts) has no direction.
create function ul.grid_direction(p_app int, p_account text, p_better jsonb) returns int language plpgsql stable as $$
declare own int; said int;
begin
  if p_account is null then return null; end if;
  select ul.benefit_sign(m.member_id) into own from ul.member m join ul.dim d on d.tenant_id = m.tenant_id and d.dim_id = m.dim_id
   where m.tenant_id = ul.t() and d.application_id = p_app and d.role = 'account' and m.code = p_account;
  said := case p_better->>p_account when 'higher' then 1 when 'lower' then -1 end;
  if own is not null and said is not null and own <> said then
    raise exception 'account % has its own direction (% is better); a grid may not reverse it', p_account,
      case own when 1 then 'higher' else 'lower' end; end if;
  return coalesce(own, said);
end $$;

-- Decision 97: the state of one grid cell, for the page ledger.pivot returns. A cell is "value" when the read found
-- anything at it (claims that net to zero included: a real 0) and "missing" when it found nothing (decision 92: missing
-- is never 0). "hidden" is true when part of it is summed from detail the caller is not cleared for (decision 64). A
-- calculated grid says how its model holds the cell's account: "via" input, rule or contract (received from another
-- model, read-only here). A form (a grid with "writable") says whether the caller can type into the cell: its
-- coordinates (scenario, period, entity, account) must each come from the row, the column or a filter naming one
-- member; the account must be writable in the form and held by the model as input; the scenario must be one of the
-- form's; no lock may cover the period and entity; and no part of it may be hidden. "why" names the first rule that
-- fails. Whether the links allow the combination is checked when the cell is saved (decision 74), not here.
create function ul.grid_cell_state(p_app int, p_g jsonb, p_cols text[], p_filters jsonb, p_row jsonb, p_ck text,
                                   p_amount numeric, p_hidden bool, p_present bool)
returns jsonb language plpgsql stable as $$
declare parts text[] := string_to_array(p_ck, ' | '); i int; r jsonb := jsonb_build_object('state', case when p_present then 'value' else 'missing' end,
        'hidden', coalesce(p_hidden, false));
        v_acc text; v_sc text; v_per text; v_ent text; v_model int; v_role text; v_why text; k text;
        v_sc_id int; v_per_id int; v_ent_id int; v_acc_id int;
begin
  -- a coordinate from the row, else the column, else a filter that names exactly one member
  for k in select unnest(array['Account', 'Scenario', 'Period', 'Entity']) loop
    declare v text := p_row->>k;
    begin
      if v is null then
        i := array_position(p_cols, k);
        if i is not null then v := nullif(parts[i], ''); end if;
      end if;
      if v is null and jsonb_typeof(p_filters->k) = 'array' and jsonb_array_length(p_filters->k) = 1 then v := p_filters->k->>0; end if;
      case k when 'Account' then v_acc := v; when 'Scenario' then v_sc := v; when 'Period' then v_per := v; else v_ent := v; end case;
    end;
  end loop;
  if v_sc is null and jsonb_typeof(p_g->'scenarios') = 'array' and jsonb_array_length(p_g->'scenarios') = 1 then v_sc := p_g->'scenarios'->>0; end if;
  -- how the model holds the account (calculated grids and forms)
  if p_g ? 'model' or p_g ? 'writable' then
    select model_id into v_model from ul.model where tenant_id = ul.t() and application_id = p_app
       and code = coalesce(p_g->'writable'->>'model', p_g->>'model');
    if v_acc is not null and v_model is not null then
      select ma.role into v_role from ul.model_account ma join ul.member m on m.tenant_id = ma.tenant_id and m.member_id = ma.account_id
        join ul.dim d on d.tenant_id = m.tenant_id and d.dim_id = m.dim_id and d.application_id = p_app and d.role = 'account'
       where ma.tenant_id = ul.t() and ma.model_id = v_model and m.code = v_acc and ma.tx_to is null;
      if v_role is not null then r := r || jsonb_build_object('via', case v_role when 'receives' then 'contract' when 'calc' then 'rule' else 'input' end); end if;
    end if;
  end if;
  if not p_g ? 'writable' then return r; end if;
  if v_acc is null or v_sc is null or v_per is null or v_ent is null then v_why := 'not_at_write_grain';
  elsif not (p_g->'writable'->'accounts') ? v_acc then v_why := 'account_not_writable';
  elsif v_role is distinct from 'input' then v_why := case v_role when 'receives' then 'received_by_contract' when 'calc' then 'calculated' else 'not_held_by_model' end;
  elsif not (p_g->'scenarios') ? v_sc then v_why := 'scenario_not_in_form';
  elsif coalesce(p_hidden, false) then v_why := 'hidden_detail';
  else
    select scenario_id into v_sc_id from ul.scenario where tenant_id = ul.t() and application_id = p_app and code = v_sc;
    select period_id into v_per_id from ul.period where tenant_id = ul.t() and label = v_per and grain = 'period';
    select m.member_id into v_ent_id from ul.member m join ul.dim d on d.tenant_id = m.tenant_id and d.dim_id = m.dim_id
     where m.tenant_id = ul.t() and d.application_id = p_app and d.role = 'entity' and m.code = v_ent;
    if exists (select 1 from ul.data_lock l where l.tenant_id = ul.t() and l.tx_to is null and l.scenario_id = v_sc_id
               and l.period_id = v_per_id and (l.entity_id is null or l.entity_id = v_ent_id)) then v_why := 'locked'; end if;
  end if;
  return r || jsonb_build_object('editable', v_why is null) || case when v_why is null then '{}'::jsonb else jsonb_build_object('why', v_why) end;
end $$;

-- Decision 133: rollups. A cell of a grid often stands for many cells of the ledger (a cost centre group, several
-- entities, every product); each account says how its cells fold into one: member.agg_op (sum, avg, min, max, none,
-- recalc), a rule's "rollup" clause in place of it, and agg_override for one dimension folded first. Time is not
-- folded here (account_class.time_balance). The helpers below turn an amount into the value a rule reads and back, and
-- evaluate a rule's compiled expression over folded values, so a ratio is worked from its rolled-up parts.

-- An amount at its unit's scale as the value a rule reads (PCT 355000 is 0.355), at 40 decimal places, and back
create function ul.unit_value(p_amount numeric, p_unit text) returns numeric language sql stable as $$
  select ul.round_half_even(p_amount, 40) / power(10::numeric, u.scale) / case when u.kind = 'ratio' then 100 else 1 end
  from ul.unit u where u.tenant_id = ul.t() and u.code = p_unit $$;

create function ul.unit_amount(p_value numeric, p_unit text) returns numeric language sql stable as $$
  select ul.round_half_even(p_value * power(10::numeric, u.scale) * case when u.kind = 'ratio' then 100 else 1 end, 0)
  from ul.unit u where u.tenant_id = ul.t() and u.code = p_unit $$;

-- The accounts a compiled expression reads
create function ul.rollup_refs(e jsonb) returns text[] language sql immutable as $$
  with recursive w(x) as (select e union all
    select c from w cross join lateral jsonb_array_elements(case when jsonb_typeof(w.x) = 'array' then w.x else '[]' end) c)
  select coalesce(array_agg(distinct x->>1), '{}') from w where jsonb_typeof(x) = 'array' and x->>0 = 'ref' $$;

-- Whether a compiled expression can be worked at a folded cell: it reads accounts at the cell itself (no dimension
-- qualifier, no other period) and uses only arithmetic, logic, min, max, round, abs, sign, divide and ifmissing
create function ul.rollup_evaluable(e jsonb) returns bool language plpgsql immutable as $$
declare t text := e->>0;
begin
  if jsonb_typeof(e) <> 'array' then return false; end if;
  return case
    when t in ('num', 'missing') then true
    when t = 'ref' then jsonb_array_length(e) = 5 and e->2 = '{}'::jsonb and (e->>3)::int = 0 and not (e->>4)::bool
    when t in ('neg', 'not', 'round', 'ismissing') then ul.rollup_evaluable(e->1)
    when t in ('+', '-', '*', '/', 'and', 'or') then ul.rollup_evaluable(e->1) and ul.rollup_evaluable(e->2)
    when t = 'if' then ul.rollup_evaluable(e->1) and ul.rollup_evaluable(e->2) and ul.rollup_evaluable(e->3)
    when t = 'cmp' then ul.rollup_evaluable(e->2) and ul.rollup_evaluable(e->3)
    when t in ('min', 'max') then not exists (select 1 from jsonb_array_elements(e->1) a where not ul.rollup_evaluable(a))
    when t = 'call' then e->>1 in ('abs', 'sign', 'divide', 'ifmissing')
                         and not exists (select 1 from jsonb_array_elements(e->2) a where not ul.rollup_evaluable(a))
    else false end;
end $$;

-- A compiled expression's value from {account: value} (null: missing), as the engine works it: missing added to a
-- value is that value, any other operation on missing is missing, division by zero is missing
create function ul.rollup_num(e jsonb, v jsonb) returns numeric language plpgsql immutable as $$
declare t text := e->>0; a numeric; b numeric; c bool;
begin
  case
  when t = 'num' then return ul.round_half_even((e->1->>0)::numeric, 40) / (e->1->>1)::numeric;
  when t = 'missing' then return null;
  when t = 'ref' then return (v->>(e->>1))::numeric;
  when t = 'neg' then return - ul.rollup_num(e->1, v);
  when t = 'round' then return ul.round_half_even(ul.round_half_even(ul.rollup_num(e->1, v), (e->>2)::int), 40);
  when t in ('min', 'max') then
    select case when t = 'min' then min(x) else max(x) end into a
    from (select ul.rollup_num(y, v) x from jsonb_array_elements(e->1) y) s;
    return a;
  when t = 'if' then
    c := ul.rollup_cond(e->1, v);
    return case when c is null then null when c then ul.rollup_num(e->2, v) else ul.rollup_num(e->3, v) end;
  when t in ('and', 'or', 'not', 'ismissing', 'cmp') then
    c := ul.rollup_cond(e, v);
    return case when c is null then null when c then 1 else 0 end;
  when t = 'call' then
    if e->>1 = 'ifmissing' then return coalesce(ul.rollup_num(e->2->0, v), ul.rollup_num(e->2->1, v)); end if;
    a := ul.rollup_num(e->2->0, v);
    if a is null then return null; end if;
    if e->>1 = 'abs' then return abs(a); end if;
    if e->>1 = 'sign' then return sign(a); end if;
    b := ul.rollup_num(e->2->1, v);                   -- divide
    return case when b is null or b = 0 then null else ul.round_half_even(a / b, 40) end;
  else
    a := ul.rollup_num(e->1, v); b := ul.rollup_num(e->2, v);
    if t in ('+', '-') then
      if a is null and b is null then return null; end if;
      return case t when '+' then coalesce(a, 0) + coalesce(b, 0) else coalesce(a, 0) - coalesce(b, 0) end;
    end if;
    if a is null or b is null then return null; end if;
    if t = '*' then return ul.round_half_even(a * b, 40); end if;
    return case when b = 0 then null else ul.round_half_even(a / b, 40) end;
  end case;
end $$;

create function ul.rollup_cond(e jsonb, v jsonb) returns bool language plpgsql immutable as $$
declare t text := e->>0; a numeric; b numeric; p bool; q bool;
begin
  case
  when t = 'not' then return not ul.rollup_cond(e->1, v);
  when t = 'and' then
    p := ul.rollup_cond(e->1, v);
    if p is false then return false; end if;
    q := ul.rollup_cond(e->2, v);
    return case when q is false then false when p is null or q is null then null else true end;
  when t = 'or' then
    p := ul.rollup_cond(e->1, v);
    if p is true then return true; end if;
    q := ul.rollup_cond(e->2, v);
    return case when q is true then true when p is null or q is null then null else false end;
  when t = 'ismissing' then return (ul.rollup_num(e->1, v) is null) <> coalesce((e->>2)::bool, false);
  when t = 'if' then
    p := ul.rollup_cond(e->1, v);
    return case when p is null then null when p then ul.rollup_cond(e->2, v) else ul.rollup_cond(e->3, v) end;
  when t = 'cmp' then
    a := ul.rollup_num(e->2, v); b := ul.rollup_num(e->3, v);
    if a is null or b is null then return null; end if;
    return case e->>1 when '=' then a = b when '<>' then a <> b when '<' then a < b when '<=' then a <= b when '>' then a > b else a >= b end;
  else
    a := ul.rollup_num(e, v);
    return case when a is null then null else a <> 0 end;
  end case;
end $$;

-- Decision 134: one cell's months folded into a total by the account's time balance (account_class.time_balance and
-- time_skip). p_vals and p_pos are the months that have a value, in order (positions in the grid's range); p_a and p_b
-- are the first and last month of the bucket (a quarter, a year, or the whole range); p_days the days of each month by
-- position. flow adds; first and last take the bucket's first or last month, passing over a missing month when time_skip
-- says missing and a zero when it says zeros (otherwise that month's missing is the answer); average and average_days
-- average the months that have a value (a missing month is never read as 0; zeros left out when time_skip says so),
-- by month or by day, rounded half-even to the unit; none is the value only when the bucket is one month.
create function ul.time_fold(p_tb text, p_skip text, p_vals numeric[], p_pos int[], p_a int, p_b int, p_days int[])
returns numeric language plpgsql immutable as $$
declare m numeric[] := array_fill(null::numeric, array[greatest(p_b, 1)]); i int; v numeric; sm numeric := 0; w numeric := 0; n int := 0;
        skip_m bool := p_skip in ('missing', 'missing_and_zeros'); skip_z bool := p_skip in ('zeros', 'missing_and_zeros');
begin
  if p_vals is null or cardinality(p_vals) = 0 then return null; end if;
  for i in 1 .. cardinality(p_vals) loop m[p_pos[i]] := coalesce(m[p_pos[i]], 0) + p_vals[i]; end loop;
  if p_tb = 'flow' then
    for i in p_a .. p_b loop if m[i] is not null then sm := sm + m[i]; n := n + 1; end if; end loop;
    return case when n > 0 then sm end;
  elsif p_tb in ('first', 'last') then
    i := case when p_tb = 'first' then p_a else p_b end;
    loop
      exit when i < p_a or i > p_b;
      v := m[i];
      if v is null then
        if not skip_m then return null; end if;
      elsif not (v = 0 and skip_z) then
        return v;
      end if;
      i := i + case when p_tb = 'first' then 1 else -1 end;
    end loop;
    return null;
  elsif p_tb in ('average', 'average_days') then
    for i in p_a .. p_b loop
      if m[i] is not null and not (m[i] = 0 and skip_z) then
        n := n + 1;
        if p_tb = 'average' then sm := sm + m[i]; w := w + 1;
        else sm := sm + m[i] * p_days[i]; w := w + p_days[i]; end if;
      end if;
    end loop;
    return case when n > 0 and w > 0 then ul.round_half_even(sm / w, 0) end;
  else
    return case when p_a = p_b then m[p_a] end;
  end if;
end $$;

-- The accounts of an application that do not simply add up, as at a date: how each folds (a rule's rollup clause wins
-- over member.agg_op; a rule of p_model is preferred, then any), the expression it is recalculated from, and the
-- dimensions it folds differently ({dimension code: op}, from agg_override). Accounts that only add up are left out.
create function ul.rollup_ops(p_app int, p_model text, p_date date)
returns table (code text, op text, expr jsonb, by_dim jsonb) language sql stable as $$
  with rl as (select d.code rule, d.body->'compiled'->'target'->>'account' acc, d.body->'compiled'->'target'->>'model' mdl,
                     d.body->'compiled'->>'rollup' ro, d.body->'compiled'->'expr' ex
              from ul.calc_definitions(p_app) d where d.kind = 'rule'),
  m as (select m.member_id, m.code, ul.member_prop(m.member_id, 'default_rollup', p_date) agg_op from ul.member m join ul.dim d on d.tenant_id = m.tenant_id and d.dim_id = m.dim_id
        where m.tenant_id = ul.t() and d.application_id = p_app and d.role = 'account'),
  o as (select a.member_id, jsonb_object_agg(case d.role when 'entity' then 'Entity' when 'counterparty' then 'Counterparty' else d.code end, a.op) by_dim
        from ul.agg_override a join ul.dim d on d.tenant_id = a.tenant_id and d.dim_id = a.dim_id
        where a.tenant_id = ul.t() and a.tx_to is null and a.valid @> p_date group by a.member_id),
  x as (select m.code, coalesce((select r.ro from rl r where r.acc = m.code and r.ro is not null
                                 order by (r.mdl is not distinct from p_model) desc, r.rule limit 1), m.agg_op) op,
               (select r.ex from rl r where r.acc = m.code order by (r.mdl is not distinct from p_model) desc, (r.ro is not null) desc, r.rule limit 1) expr,
               coalesce(o.by_dim, '{}') by_dim
        from m left join o on o.member_id = m.member_id)
  select code, op, expr, by_dim from x where op <> 'sum' or by_dim <> '{}' $$;

-- A grid definition (kind grid): {"source": "ledger" or "calculated", "model" (calculated), "scenarios": [...], "from", "to",
-- "rows": [dimension codes, Period allowed], "columns": one dimension code or an array of them (decision 87: Period,
-- Scenario, Entity, Account, Counterparty or a custom dimension; a cell's column key is their members joined by " | "),
-- "filters": {dimension: [members]}, "read": "auto" (default) or "claims" (decision 88),
-- "variance": {"observed", "baseline", optional "better": {account: "higher" or "lower"} for accounts with no direction
-- of their own (decision 93)} (columns Scenario, rows with Account), "page_size", and for a form "writable":
-- {"model", "accounts": [...]}. ledger.pivot returns one row per row key with its cells by column, sorted by row keys or
-- by a column's value, paged, with the total row count. Sensitivity hides the grain, never the money: a cell the caller is
-- not cleared for is summed into its row with the custom dimensions blank and marked hidden_detail (decision 64).
-- Decision 95: every read is pinned to one commit. A ledger read takes the newest commit when it starts (or p_params "cut",
-- or the commit its cursor names), reads every scenario as at that commit, and returns it as as_of_tx; a calculated grid
-- is pinned to the calculation it read. next_cursor (null on the last page) continues the same read: same grid version,
-- parameters, sort, page size and commit, so a page never repeats or skips a row because someone saved in between. The
-- read also counts the commits at or below its commit; if that count changes (a commit numbered below it became
-- visible late), a fresh read starts again at a newer commit, and a cursor or an explicit cut is refused: open the grid
-- again. Pass the cursor alone as p_params {"cursor": ...}.
-- Decision 97: cell_states gives every cell of the page, present or missing, its state: {"state": "value" | "missing",
-- "hidden": part of it is summed from detail the caller is not cleared for, "via": input | rule | contract (calculated
-- grids: how the model holds the account), and, for a form, "editable" and, when not, "why"}.
-- Decision 121: on a ledger grid, totals the caller is not cleared for are read as at the newest approved snapshot of
-- each scenario, never at the read's commit (the subtraction leak). hidden_as_of gives that commit per scenario for a
-- caller not cleared for everything (null for a scenario with nothing approved: its hidden part is not included);
-- null for a cleared caller. Decision 122: a calculated grid read by such a caller is the calculation cached for their
-- clearance (inputs more sensitive than it read as approved), and hidden_as_of is the approved commit it read them at.
-- Decision 147: the dimensions a grid definition names, wherever it names them (rows, columns, filters, context); a read
-- may pivot by these and no others
create function ul.grid_dims(p_g jsonb) returns text[] language sql immutable as $$
  select coalesce(array_agg(distinct d) filter (where d is not null), '{}') from (
    select case when jsonb_typeof(x) = 'object' then x->>'dim' else x #>> '{}' end d
      from jsonb_array_elements(case when jsonb_typeof(p_g->'rows') = 'array' then p_g->'rows' else '[]' end) x
    union all
    select case when jsonb_typeof(x) = 'object' then x->>'dim' else x #>> '{}' end
      from jsonb_array_elements(case jsonb_typeof(p_g->'columns') when 'array' then p_g->'columns' when 'string' then jsonb_build_array(p_g->'columns') else '[]' end) x
    union all
    select k from jsonb_object_keys(case when jsonb_typeof(p_g->'filters') = 'object' then p_g->'filters' else '{}' end) k
    union all
    select x->>'dim' from jsonb_array_elements(case when jsonb_typeof(p_g->'context') = 'array' then p_g->'context' else '[]' end) x) a $$;

create function ledger.pivot(p_grid text, p_params jsonb default '{}', p_sort jsonb default '[]', p_page int default 1, p_page_size int default null)
returns table (row_no int, row_key jsonb, cells jsonb, total_rows int, hidden_detail bool, as_of_tx bigint, read_from text,
               cell_states jsonb, next_cursor text, hidden_as_of jsonb)
language plpgsql security definer set search_path = pg_catalog, ul, pg_temp
set jit = off   -- as ledger.grid_view: many small steps
as $$
#variable_conflict use_column
declare b ul.login_binding := ul.bind_login(); g jsonb; sc text; v_from text; v_to text; v_filters jsonb; rw jsonb; colk text; sz int;
        cols text[]; v_tb bool; v_read text; v_sc int; p0 date; p1 date; v_pids int[]; v_cp bool; v_drop text[]; v_fe int[]; v_fa int[]; tbdims text[] := array['Period', 'Scenario', 'Entity', 'Account', 'Counterparty', 'Unit']; v_ucol bool;
        v_tx bigint; v_model int; v_hash bytea; srt jsonb; ord text := ''; k text; v_caller text := current_setting('ul.clearance', true);
        v_scope text := current_setting('ul.entity_scope', true); obs text; base text;
        v_cut bigint; v_k bigint; v_k2 bigint; v_chg bigint; v_curs jsonb; v_pin text := 'fresh'; v_try int := 0; v_defv int; v_cx jsonb := '{}';
        v_hcut bigint; v_lim bool := coalesce(ul.sensitivity_rank(current_setting('ul.clearance', true)), 0) < ul.sensitivity_rank('restricted'); v_hx jsonb := '{}';
        v_view text := case when coalesce(ul.sensitivity_rank(current_setting('ul.clearance', true)), 0) < ul.sensitivity_rank('restricted')
                            then coalesce(nullif(current_setting('ul.clearance', true), ''), 'none') end;
        v_ro jsonb := '{}'; v_shown jsonb; v_ext text[]; v_ns int[] := '{}'; v_nsc text[]; v_slots text[]; v_date date; o record;
        v_did text[] := '{}'; v_todo text[]; k2 text; e2 jsonb; v_inops text[] := '{}'; v_hideops text[] := '{}';
        v_grain text; v_tfold bool := false; v_tbal jsonb := '{}'; v_ppos jsonb; v_pbk jsonb; v_plab jsonb := '{}'; v_bnds jsonb; v_pdays int[];
begin
  -- decision 95: a cursor carries the read it continues
  if p_params ? 'cursor' then
    begin
      v_curs := convert_from(decode(p_params->>'cursor', 'base64'), 'UTF8')::jsonb;
    exception when others then raise exception 'not a cursor of ledger.pivot'; end;
    if v_curs->>'g' is distinct from p_grid then raise exception 'this cursor is for grid %, not %', v_curs->>'g', p_grid; end if;
    p_params := coalesce(v_curs->'p', '{}'); p_sort := coalesce(v_curs->'s', '[]'); p_page := (v_curs->>'page')::int;
    p_page_size := (v_curs->>'z')::int; v_cut := (v_curs->>'cut')::bigint; v_k := (v_curs->>'k')::bigint;
    v_cx := coalesce(v_curs->'cx', '{}'); v_pin := 'cursor';
  elsif p_params ? 'cut' then
    v_cut := (p_params->>'cut')::bigint; v_pin := 'cut';
    if v_cut is null then raise exception 'cut is a commit number'; end if;
  end if;
  select body, version into g, v_defv from ul.definition where tenant_id = b.tenant_id and application_id = b.application_id and kind = 'grid' and code = p_grid
     and status = 'active' and tx_to is null;
  if g is null then raise exception 'no grid %', p_grid; end if;
  if v_pin = 'cursor' and (v_curs->>'v')::int is distinct from v_defv then
    raise exception 'grid % changed since this page was read (version % now %): open it again', p_grid, v_curs->>'v', v_defv; end if;
  v_from := coalesce(p_params->>'from', g->>'from'); v_to := coalesce(p_params->>'to', g->>'to', v_from);
  v_filters := coalesce(g->'filters', '{}') || coalesce(p_params->'filters', '{}');
  -- decision 147: an axis entry is a dimension code or an object {"dim": code, "set": ..., "expand": ...} (ledger.grid_view
  -- reads the set and expand state; this read takes only the code). A read may name its own rows and columns from the
  -- grid's dimensions (a pivot at run time): those in rows, columns, filters or context of the definition
  rw := coalesce((select jsonb_agg(case when jsonb_typeof(x) = 'object' then x->'dim' else x end order by o)
                  from jsonb_array_elements(coalesce(p_params->'rows', g->'rows', '[]')) with ordinality r(x, o)), '[]');
  -- decision 87: columns are one dimension or several; the column key joins their members with " | "
  cols := case when jsonb_typeof(coalesce(p_params->'columns', g->'columns')) = 'array'
               then array(select case when jsonb_typeof(x) = 'object' then x->>'dim' else x #>> '{}' end
                          from jsonb_array_elements(coalesce(p_params->'columns', g->'columns')) with ordinality c(x, o) order by o)
               else array[coalesce(g->>'columns', 'Period')] end;
  if (p_params ? 'rows' or p_params ? 'columns') and exists (
       select 1 from (select jsonb_array_elements_text(rw) d union all select unnest(cols)) a
       where a.d not in ('Period', 'Scenario', 'Unit') and a.d <> all (ul.grid_dims(g))) then
    raise exception 'grid % may be pivoted only by its own dimensions (%)', p_grid, array_to_string(ul.grid_dims(g), ', '); end if;
  if cardinality(cols) = 0 or cardinality(cols) > 4 then raise exception 'a grid has one to four column dimensions'; end if;
  if exists (select 1 from jsonb_array_elements_text(rw) r where r = any (cols)) then
    raise exception 'a dimension is either a row or a column of grid %, not both', p_grid; end if;
  if g ? 'variance' and cols <> array['Scenario'] then raise exception 'a variance grid has Scenario as its only column dimension'; end if;
  -- decision 93: a variance grid may say which way is better for accounts that have no direction of their own
  if g->'variance' ? 'better' and (jsonb_typeof(g->'variance'->'better') <> 'object'
     or exists (select 1 from jsonb_each(g->'variance'->'better') e where e.value not in ('"higher"', '"lower"'))) then
    raise exception 'variance better is {account code: "higher" or "lower"}'; end if;
  colk := array_to_string(cols, ' | ');
  -- decision 134: months fold into a quarter, a year or the grid's range by each account's time balance. A grid shows
  -- quarter or year columns with "period_grain"; a grid without Period folds its whole range
  select p.ends into v_date from ul.period p where p.tenant_id = b.tenant_id and p.label = v_to and p.grain = 'period';
  v_grain := coalesce(p_params->>'period_grain', g->>'period_grain');
  if v_grain is not null and v_grain not in ('quarter', 'half', 'year') then raise exception 'period_grain is quarter, half or year'; end if;
  if v_grain is not null and g ? 'writable' then raise exception 'a form shows the periods it writes: period_grain is for reading grids'; end if;
  select jsonb_object_agg(z.label, z.n), array_agg(z.days order by z.n), jsonb_object_agg(z.label, z.bk)
    into v_ppos, v_pdays, v_pbk
  from (select p.label, row_number() over (order by p.starts)::int n, (p.ends - p.starts + 1) days,
               case when v_grain is not null then (select q.label from ul.period q where q.tenant_id = b.tenant_id and q.calendar_id = p.calendar_id
                                                     and q.grain = v_grain and p.starts between q.starts and q.ends)
                    when rw ? 'Period' or 'Period' = any (cols) then p.label else '*' end bk
        from ul.period p where p.tenant_id = b.tenant_id and p.grain = 'period'
          and p.starts between (select starts from ul.period where tenant_id = b.tenant_id and label = v_from and grain = 'period')
                           and (select starts from ul.period where tenant_id = b.tenant_id and label = v_to and grain = 'period')) z;
  if v_grain is not null then
    if exists (select 1 from jsonb_each(v_pbk) e where e.value = 'null'::jsonb) then
      raise exception 'no % holds every period from % to %', v_grain, v_from, v_to; end if;
    v_plab := v_pbk;
  end if;
  select jsonb_object_agg(z.bk, jsonb_build_array(z.a, z.b)) into v_bnds
  from (select e.value #>> '{}' bk, min((v_ppos->>e.key)::int) a, max((v_ppos->>e.key)::int) b from jsonb_each(v_pbk) e group by 1) z;
  select coalesce(jsonb_object_agg(m.code, jsonb_build_object('tb', ac.time_balance, 'skip', ac.time_skip)), '{}') into v_tbal
  from ul.account_class ac join ul.member m on m.tenant_id = ac.tenant_id and m.member_id = ac.account_id
  join ul.dim d on d.tenant_id = m.tenant_id and d.dim_id = m.dim_id and d.application_id = b.application_id and d.role = 'account'
  where ac.tenant_id = b.tenant_id and ac.tx_to is null and ac.valid @> v_date and ac.time_balance <> 'flow';
  v_tfold := v_tbal <> '{}' and exists (select 1 from jsonb_each(v_bnds) e where (e.value->>0)::int < (e.value->>1)::int);
  -- decision 133: the accounts that do not simply add up. A recalculated account is worked from the accounts its rule
  -- reads, so those are read too when the grid names its accounts; they are left out of what the grid shows (v_shown)
  select coalesce(jsonb_object_agg(r.code, jsonb_build_object('op', case when r.op = 'recalc' or r.by_dim @? '$.* ? (@ == "recalc")' then 'recalc'
                                                                        else r.op end, 'expr', r.expr, 'over', r.by_dim)), '{}')
    into v_ro from ul.rollup_ops(b.application_id, g->>'model', v_date) r;
  v_shown := v_filters->'Account';
  if v_ro <> '{}' and v_filters ? 'Account' then
    loop
      v_ext := array(select distinct x from jsonb_array_elements_text(v_filters->'Account') a(c)
                     cross join lateral unnest(case when v_ro->a.c->>'op' = 'recalc' then ul.rollup_refs(v_ro->a.c->'expr') else '{}' end) x
                     where not (v_filters->'Account') ? x);
      exit when cardinality(v_ext) = 0;
      v_filters := jsonb_set(v_filters, '{Account}', (v_filters->'Account') || to_jsonb(v_ext));
    end loop;
    -- only the accounts this grid reads matter: a grid of accounts that all add up takes the plain path
    v_ro := coalesce((select jsonb_object_agg(e.key, e.value) from jsonb_each(v_ro) e where v_filters->'Account' ? e.key), '{}');
  end if;
  -- decision 117: amounts in different units never add. Every row carries its unit (the row key gets Unit unless Unit is
  -- a column), so a grid without Entity shows EUR, GBP and USD as three rows, never one sum. Translation is the
  -- consolidated read's job (decisions 13, 99, 100), not the grid's
  v_ucol := 'Unit' = any (cols);
  -- decision 88: a ledger grid whose rows, columns and filters are all at the trial-balance grain reads the maintained
  -- TB totals (merged totals plus the unmerged log, one snapshot) instead of adding up claims; "read": "claims" opts out
  v_tb := coalesce(g->>'source', 'ledger') = 'ledger' and coalesce(p_params->>'read', g->>'read', 'auto') = 'auto'
          and not exists (select 1 from jsonb_array_elements_text(rw) r where r <> all (tbdims))
          and not exists (select 1 from unnest(cols) c where c <> all (tbdims))
          and not exists (select 1 from jsonb_object_keys(v_filters) f where f <> all (tbdims) or f = 'Period');
  v_read := case when coalesce(g->>'source', 'ledger') <> 'ledger' then 'calc_cache' when v_tb then 'tb_total' else 'claims' end;
  if v_tb then
    if current_setting('ul.entity_scope', true) = '{}' and exists (select 1 from ul.principal where tenant_id = b.tenant_id and principal_id = b.principal_id and kind = 'agent') then
      raise exception 'this agent may not read the ledger (capability explain)'; end if;
    select starts into p0 from ul.period where tenant_id = b.tenant_id and label = v_from and grain = 'period';
    select starts into p1 from ul.period where tenant_id = b.tenant_id and label = v_to and grain = 'period';
    if p0 is null or p1 is null then raise exception 'no period % or %', v_from, v_to; end if;
    v_pids := array(select period_id from ul.period where tenant_id = b.tenant_id and grain = 'period' and starts between p0 and p1);
    v_cp := 'Counterparty' = any (cols) or rw ? 'Counterparty' or v_filters ? 'Counterparty';
    v_drop := array(select k from unnest(array['Entity', 'Account', 'Period', 'Counterparty', 'Scenario']) k where not rw ? k);
    -- entity and account filters as ids, applied while summing
    if v_filters ? 'Entity' then v_fe := array(select m.member_id from ul.member m join ul.dim d on d.tenant_id = m.tenant_id and d.dim_id = m.dim_id
        and d.application_id = b.application_id and d.role = 'entity' where m.tenant_id = b.tenant_id and v_filters->'Entity' ? m.code); end if;
    if v_filters ? 'Account' then v_fa := array(select m.member_id from ul.member m join ul.dim d on d.tenant_id = m.tenant_id and d.dim_id = m.dim_id
        and d.application_id = b.application_id and d.role = 'account' where m.tenant_id = b.tenant_id and v_filters->'Account' ? m.code); end if;
    -- decision 133: totals add up; an account that folds another way is read from its claims instead (below)
    -- decision 134: so does a balance or an average whose months fold, because a total over many cells has no months
    -- of its own to take the last of: each ledger cell takes its own last month, then the cells add
    if v_ro <> '{}' or v_tfold then
      v_nsc := array(select k from (select jsonb_object_keys(v_ro) k union select jsonb_object_keys(v_tbal) where v_tfold) z
                     where not v_filters ? 'Account' or v_filters->'Account' ? k);
      v_ns := array(select m.member_id from ul.member m join ul.dim d on d.tenant_id = m.tenant_id and d.dim_id = m.dim_id
        and d.application_id = b.application_id and d.role = 'account' where m.tenant_id = b.tenant_id and m.code = any (v_nsc));
    end if;
  end if;
  sz := coalesce(p_page_size, (g->>'page_size')::int, 50);
  if sz not between 1 and 1000 or coalesce(p_page, 0) < 1 then raise exception 'a page is 1 to 1000 rows, pages count from 1'; end if;
  create temp table if not exists _pv (rk jsonb, ck text, amt numeric, hid bool, acct text, lk jsonb, un text, per text) on commit drop;
  if v_ro <> '{}' or v_tfold then
    v_slots := array(select (select dm.code from ul.dim dm where dm.tenant_id = b.tenant_id and dm.application_id = b.application_id
                             and dm.role = 'custom' and dm.slot = i) from generate_series(1, 10) i);
  end if;
  -- decision 95: pin the commit a ledger read is as at, and count the commits at or below it (one statement, one snapshot)
  if coalesce(g->>'source', 'ledger') = 'ledger' then
    if v_cut is null then
      select max(l.tx), count(*) into v_cut, v_k from ul.commit_log l where l.tenant_id = b.tenant_id;
    else
      if v_cut > (select coalesce(max(l.tx), 0) from ul.commit_log l where l.tenant_id = b.tenant_id) then
        raise exception 'commit % is not in the ledger yet', v_cut; end if;
      select count(*) into v_k2 from ul.commit_log l where l.tenant_id = b.tenant_id and l.tx <= v_cut;
      if v_k is not null and v_k2 <> v_k then
        raise exception 'the ledger changed at or below commit % since this page was read: open the grid again', v_cut; end if;
      v_k := v_k2;
    end if;
    v_cut := coalesce(v_cut, 0); as_of_tx := v_cut;
  end if;
  loop
  truncate _pv; v_hx := '{}';
  for sc in select jsonb_array_elements_text(g->'scenarios') loop
    if v_filters ? 'Scenario' and not (v_filters->'Scenario') ? sc then continue; end if;
    if v_tb then
      select scenario_id into v_sc from ul.scenario where tenant_id = b.tenant_id and application_id = b.application_id and code = sc;
      if v_sc is null then raise exception 'no scenario %', sc; end if;
      -- decision 121: totals the caller is not cleared for are read as at the newest approved snapshot, the rest as at
      -- the read's commit. A caller cleared for everything has nothing hidden: its hidden cut is the read's commit
      v_hcut := case when v_lim then ul.hidden_cut(v_sc, v_cut) else v_cut end;
      if v_lim then v_hx := v_hx || jsonb_build_object(sc, v_hcut); end if;
      -- every total in scope whatever its sensitivity: sensitivity hides grain, never money, and the TB grain names no
      -- custom dimension, so a total the caller is not cleared for is counted and its row marked hidden_detail
      perform set_config('ul.clearance', 'restricted', true);
      -- summed by ids at the grain the grid shows, then named by one join (not a lookup per total). A total is kept
      -- while it has live claims (n > 0), so claims that net to zero read as 0 and only a total with none is missing
      -- (decision 92; it was dropped whenever its amount was zero, which made a real zero read as missing)
      insert into _pv
      select jsonb_build_object('Entity', t.ent, 'Account', t.acc, 'Period', coalesce(v_plab->>t.per, t.per), 'Counterparty', t.cp, 'Scenario', sc, 'Unit', t.un)
               - v_drop - case when v_ucol then array['Unit'] else array[]::text[] end,
             concat_ws(' | ', case cols[1] when 'Entity' then t.ent when 'Account' then t.acc when 'Period' then coalesce(v_plab->>t.per, t.per) when 'Counterparty' then coalesce(t.cp, '') when 'Scenario' then sc when 'Unit' then t.un end,
                              case cols[2] when 'Entity' then t.ent when 'Account' then t.acc when 'Period' then coalesce(v_plab->>t.per, t.per) when 'Counterparty' then coalesce(t.cp, '') when 'Scenario' then sc when 'Unit' then t.un end,
                              case cols[3] when 'Entity' then t.ent when 'Account' then t.acc when 'Period' then coalesce(v_plab->>t.per, t.per) when 'Counterparty' then coalesce(t.cp, '') when 'Scenario' then sc when 'Unit' then t.un end,
                              case cols[4] when 'Entity' then t.ent when 'Account' then t.acc when 'Period' then coalesce(v_plab->>t.per, t.per) when 'Counterparty' then coalesce(t.cp, '') when 'Scenario' then sc when 'Unit' then t.un end),
             t.amt, t.hid, t.acc, jsonb_build_object('Entity', t.ent, 'Counterparty', t.cp), t.un, t.per
      from (select p.label per, me.code ent, ma.code acc, mc.code cp, un.code un, a.amt, a.hid
            from (select x.period_id, x.entity_id, x.account_id, case when v_cp then x.counterparty_id else 0 end cp_id, x.unit_id,
                         sum(x.amount)::numeric amt, bool_or(ul.sensitivity_rank(x.sensitivity) > ul.sensitivity_rank(v_caller)) hid
                  from (select period_id, entity_id, account_id, counterparty_id, unit_id, sensitivity, amount, n from ul.tb_total
                        where tenant_id = b.tenant_id and scenario_id = v_sc
                          and (v_hcut is not null or ul.sensitivity_rank(sensitivity) <= ul.sensitivity_rank(v_caller))
                        union all
                        select period_id, entity_id, account_id, counterparty_id, unit_id, sensitivity, amount, n from ul.tb_write_log
                        where tenant_id = b.tenant_id and scenario_id = v_sc
                          and (v_hcut is not null or ul.sensitivity_rank(sensitivity) <= ul.sensitivity_rank(v_caller))
                        -- decision 95: the totals as at the pinned commit are today's totals less every claim committed after it,
                        -- plus every claim retracted after it (in the same snapshot, so exact; empty when the commit is the newest).
                        -- Decision 121: for totals the caller is not cleared for, "the pinned commit" is the approved one (v_hcut);
                        -- with nothing approved they are left out above and here
                        union all
                        select c.period_id, c.entity_id, c.account_id, coalesce(c.counterparty_id, 0), c.unit_id, c.sensitivity, -c.amount, -1 from ul.claim c
                        where c.tenant_id = b.tenant_id and c.tx > v_cut and c.scenario_id = v_sc and c.workspace_id is null
                          and ul.sensitivity_rank(c.sensitivity) <= ul.sensitivity_rank(v_caller)
                        union all
                        select c.period_id, c.entity_id, c.account_id, coalesce(c.counterparty_id, 0), c.unit_id, c.sensitivity, -c.amount, -1 from ul.claim c
                        where c.tenant_id = b.tenant_id and c.tx > v_hcut and c.scenario_id = v_sc and c.workspace_id is null
                          and ul.sensitivity_rank(c.sensitivity) > ul.sensitivity_rank(v_caller)
                        union all
                        select c.period_id, c.entity_id, c.account_id, coalesce(c.counterparty_id, 0), c.unit_id, c.sensitivity, c.amount, 1
                        from ul.claim_retraction r join ul.claim c on c.tenant_id = r.tenant_id and c.scenario_class = r.scenario_class
                          and c.fiscal_year = r.fiscal_year and c.claim_id = r.claim_id
                        where r.tenant_id = b.tenant_id and r.tx > v_cut and c.scenario_id = v_sc and c.workspace_id is null
                          and ul.sensitivity_rank(c.sensitivity) <= ul.sensitivity_rank(v_caller)
                        union all
                        select c.period_id, c.entity_id, c.account_id, coalesce(c.counterparty_id, 0), c.unit_id, c.sensitivity, c.amount, 1
                        from ul.claim_retraction r join ul.claim c on c.tenant_id = r.tenant_id and c.scenario_class = r.scenario_class
                          and c.fiscal_year = r.fiscal_year and c.claim_id = r.claim_id
                        where r.tenant_id = b.tenant_id and r.tx > v_hcut and c.scenario_id = v_sc and c.workspace_id is null
                          and ul.sensitivity_rank(c.sensitivity) > ul.sensitivity_rank(v_caller)) x
                  where x.period_id = any (v_pids) and (v_fe is null or x.entity_id = any (v_fe)) and (v_fa is null or x.account_id = any (v_fa))
                    and x.account_id <> all (v_ns)
                  group by 1, 2, 3, 4, 5 having sum(x.n) > 0) a
            join ul.period p on p.tenant_id = b.tenant_id and p.period_id = a.period_id
            join ul.unit un on un.tenant_id = b.tenant_id and un.unit_id = a.unit_id
            join ul.member me on me.tenant_id = b.tenant_id and me.member_id = a.entity_id
            join ul.member ma on ma.tenant_id = b.tenant_id and ma.member_id = a.account_id
            left join ul.member mc on mc.tenant_id = b.tenant_id and mc.member_id = nullif(a.cp_id, 0)) t
      where not exists (select 1 from jsonb_each(v_filters) f where not (f.value ? (case f.key when 'Entity' then t.ent when 'Account' then t.acc
                          when 'Counterparty' then t.cp when 'Scenario' then sc when 'Unit' then t.un end)));
      perform set_config('ul.clearance', v_caller, true);
      -- decision 133: accounts that do not simply add up are read cell by cell from their claims, which the totals sum away
      if cardinality(v_nsc) > 0 and (exists (select 1 from ul.tb_total x where x.tenant_id = b.tenant_id and x.scenario_id = v_sc
              and x.account_id = any (v_ns) and x.period_id = any (v_pids))
           or exists (select 1 from ul.tb_write_log x where x.tenant_id = b.tenant_id and x.scenario_id = v_sc
              and x.account_id = any (v_ns) and x.period_id = any (v_pids))) then
        insert into _pv
        select coalesce((select jsonb_object_agg(d, case d when 'Entity' then x.entity when 'Account' then x.account when 'Period' then coalesce(v_plab->>x.period, x.period)
                                                   when 'Counterparty' then x.counterparty when 'Scenario' then sc when 'Unit' then x.unit else x.dims->>d end)
                         from jsonb_array_elements_text(rw) d), '{}') || case when v_ucol then '{}'::jsonb else jsonb_build_object('Unit', x.unit) end,
               (select string_agg(coalesce(case c when 'Scenario' then sc when 'Period' then coalesce(v_plab->>x.period, x.period) when 'Entity' then x.entity
                                         when 'Account' then x.account when 'Counterparty' then x.counterparty when 'Unit' then x.unit else x.dims->>c end, ''), ' | ' order by o)
                  from unnest(cols) with ordinality u(c, o)),
               x.amount, x.hidden_detail, x.account,
               jsonb_build_object('Entity', x.entity, 'Counterparty', x.counterparty, 'Scenario', sc) || coalesce(x.dims, '{}'), x.unit, x.period
        from ledger.grid(sc, v_from, v_to, (v_filters - 'Scenario' - 'Unit') || jsonb_build_object('Account', to_jsonb(v_nsc)), v_cut) x
        where not v_filters ? 'Unit' or (v_filters->'Unit') ? x.unit or not coalesce(v_shown ? x.account, true);
      end if;
    elsif coalesce(g->>'source', 'ledger') = 'ledger' then
      -- decision 121: ledger.grid reads the hidden part as at the approved commit; say which, per scenario
      if v_lim then
        v_hx := v_hx || jsonb_build_object(sc, ul.hidden_cut((select scenario_id from ul.scenario where tenant_id = b.tenant_id
                  and application_id = b.application_id and code = sc), v_cut));
      end if;
      insert into _pv
      select coalesce((select jsonb_object_agg(d, case d when 'Entity' then x.entity when 'Account' then x.account when 'Period' then coalesce(v_plab->>x.period, x.period)
                                                 when 'Counterparty' then x.counterparty when 'Scenario' then sc when 'Unit' then x.unit else x.dims->>d end)
                       from jsonb_array_elements_text(rw) d), '{}') || case when v_ucol then '{}'::jsonb else jsonb_build_object('Unit', x.unit) end,
             (select string_agg(coalesce(case c when 'Scenario' then sc when 'Period' then coalesce(v_plab->>x.period, x.period) when 'Entity' then x.entity
                                       when 'Account' then x.account when 'Counterparty' then x.counterparty when 'Unit' then x.unit else x.dims->>c end, ''), ' | ' order by o)
                from unnest(cols) with ordinality u(c, o)),
             x.amount, x.hidden_detail, x.account,
             case when v_ro <> '{}' or v_tfold then jsonb_build_object('Entity', x.entity, 'Counterparty', x.counterparty, 'Scenario', sc) || coalesce(x.dims, '{}') end,
             x.unit, x.period
      from ledger.grid(sc, v_from, v_to, v_filters - 'Scenario' - 'Unit', v_cut) x
      where not v_filters ? 'Unit' or (v_filters->'Unit') ? x.unit or not coalesce(v_shown ? x.account, true);
    else
      select model_id into v_model from ul.model where tenant_id = b.tenant_id and application_id = b.application_id and code = g->>'model';
      v_hash := ul.calc_rules_hash(b.application_id);
      -- decision 95: a cursor reads the calculation its first page read; an explicit cut reads the calculation made at that commit
      v_tx := case when v_pin = 'cursor' then (v_cx->>sc)::bigint when v_pin = 'cut' then v_cut end;
      if v_pin = 'cursor' and (v_curs->>'h') is distinct from encode(v_hash, 'hex') then
        raise exception 'the rules changed since this page was read: open the grid again'; end if;
      -- decision 122: a reader not cleared for everything reads the calculation made for their clearance, whose hidden
      -- inputs were read as approved; a cleared reader reads the full one
      -- a calculation is cached whole (every model of the scenario at once), so it exists when any of its rows does: a
      -- model with no cells in a reader's view (all its inputs hidden and nothing approved) reads as empty, not missing
      select max(c.as_of_tx) into v_tx from ul_cache.calc_cache c join ul.scenario s on s.tenant_id = c.tenant_id and s.scenario_id = c.scenario_id
       where c.tenant_id = b.tenant_id and s.code = sc and c.rule_set_hash = v_hash and c.workspace_id is null
         and c.view_clearance is not distinct from v_view and (v_tx is null or c.as_of_tx = v_tx);
      if v_tx is null and v_pin <> 'fresh' then
        raise exception 'model % in % has no calculation at the commit this read is pinned to: open the grid again', g->>'model', sc; end if;
      if v_tx is null then raise exception 'model % in % is not calculated under the rules in force%; the engine calculates it first', g->>'model', sc,
        case when v_view is not null then format(' for readers cleared to %s', v_view) else '' end; end if;
      if v_lim then
        v_hx := v_hx || jsonb_build_object(sc, (select max(c.hidden_tx) from ul_cache.calc_cache c join ul.scenario s on s.tenant_id = c.tenant_id
                  and s.scenario_id = c.scenario_id and s.code = sc where c.tenant_id = b.tenant_id and c.as_of_tx = v_tx and c.rule_set_hash = v_hash and c.workspace_id is null and c.view_clearance is not distinct from v_view));
      end if;
      -- decision 112: a fresh read serves a calculation only while nothing it read has changed since; a pinned read (cursor
      -- or cut) reads the calculation at its pin on purpose and is not checked
      if v_pin = 'fresh' then
        v_chg := ul.calc_inputs_changed_after(b.application_id, (select scenario_id from ul.scenario where tenant_id = b.tenant_id and code = sc), v_tx);
        if v_chg is not null then
          raise exception using errcode = 'UL409', message = format('model %s in %s was calculated at commit %s and its inputs changed at commit %s; the engine calculates it again',
                g->>'model', sc, v_tx, v_chg), detail = jsonb_build_object('model', g->>'model', 'scenario', sc, 'as_of_tx', v_tx, 'changed_tx', v_chg)::text;
        end if;
      end if;
      v_cx := v_cx || jsonb_build_object(sc, v_tx);
      as_of_tx := greatest(as_of_tx, v_tx);
      insert into _pv
      select coalesce((select jsonb_object_agg(d, case d when 'Entity' then ul.member_code(c.entity_id) when 'Account' then ul.member_code(c.account_id)
                                                 when 'Period' then coalesce(v_plab->>p.label, p.label) when 'Counterparty' then ul.member_code(c.counterparty_id)
                                                 when 'Unit' then (select code from ul.unit where tenant_id = c.tenant_id and unit_id = c.unit_id)
                                                 else case when ul.sensitivity_rank(c.sensitivity) > ul.sensitivity_rank(v_caller) then null
                                                      else (select ul.member_code(case dm.slot when 1 then c.d1 when 2 then c.d2 when 3 then c.d3 when 4 then c.d4
                                                            when 5 then c.d5 when 6 then c.d6 when 7 then c.d7 when 8 then c.d8 when 9 then c.d9 when 10 then c.d10 end)
                                                            from ul.dim dm where dm.tenant_id = c.tenant_id and dm.application_id = b.application_id and dm.code = d) end end)
              from jsonb_array_elements_text(rw) d), '{}')
             || case when v_ucol then '{}'::jsonb else jsonb_build_object('Unit', (select code from ul.unit where tenant_id = c.tenant_id and unit_id = c.unit_id)) end,
             (select string_agg(coalesce(case cc when 'Scenario' then sc when 'Period' then coalesce(v_plab->>p.label, p.label) when 'Entity' then ul.member_code(c.entity_id)
                                       when 'Account' then ul.member_code(c.account_id) when 'Counterparty' then ul.member_code(c.counterparty_id)
                                       when 'Unit' then (select code from ul.unit where tenant_id = c.tenant_id and unit_id = c.unit_id)
                                       else case when ul.sensitivity_rank(c.sensitivity) > ul.sensitivity_rank(v_caller) then null
                                            else (select ul.member_code(case dm.slot when 1 then c.d1 when 2 then c.d2 when 3 then c.d3 when 4 then c.d4
                                                  when 5 then c.d5 when 6 then c.d6 when 7 then c.d7 when 8 then c.d8 when 9 then c.d9 when 10 then c.d10 end)
                                                  from ul.dim dm where dm.tenant_id = c.tenant_id and dm.application_id = b.application_id and dm.code = cc) end end, ''),
                               ' | ' order by o) from unnest(cols) with ordinality u(cc, o)),
             c.amount::numeric, ul.sensitivity_rank(c.sensitivity) > ul.sensitivity_rank(v_caller),
             ul.member_code(c.account_id),
             -- decision 133: the cell of the ledger this row is, without its period (time is not folded here)
             case when v_ro <> '{}' or v_tfold then jsonb_build_object('Entity', c.entity_id, 'Counterparty', c.counterparty_id, 'Scenario', sc)
                  || coalesce((select jsonb_object_agg(v_slots[i], (array[c.d1, c.d2, c.d3, c.d4, c.d5, c.d6, c.d7, c.d8, c.d9, c.d10])[i])
                               from generate_series(1, 10) i where v_slots[i] is not null), '{}') end,
             (select code from ul.unit where tenant_id = c.tenant_id and unit_id = c.unit_id), p.label
      from ul_cache.calc_cache c join ul.period p on p.tenant_id = c.tenant_id and p.period_id = c.period_id
      join ul.scenario s on s.tenant_id = c.tenant_id and s.scenario_id = c.scenario_id and s.code = sc
      where c.tenant_id = b.tenant_id and c.model_id = v_model and c.as_of_tx = v_tx and c.rule_set_hash = v_hash and c.workspace_id is null
        and c.view_clearance is not distinct from v_view and ul.scope_covers(v_scope, c.entity_id)
        and p.starts between (select starts from ul.period where tenant_id = b.tenant_id and label = v_from and grain = 'period')
                         and (select starts from ul.period where tenant_id = b.tenant_id and label = v_to and grain = 'period')
        and not exists (select 1 from jsonb_each(v_filters) f where not (f.value ? (case f.key when 'Entity' then ul.member_code(c.entity_id)
                         when 'Account' then ul.member_code(c.account_id) when 'Counterparty' then ul.member_code(c.counterparty_id)
                         else (select ul.member_code(case dm.slot when 1 then c.d1 when 2 then c.d2 when 3 then c.d3 when 4 then c.d4 when 5 then c.d5
                               when 6 then c.d6 when 7 then c.d7 when 8 then c.d8 when 9 then c.d9 when 10 then c.d10 end)
                               from ul.dim dm where dm.tenant_id = c.tenant_id and dm.application_id = b.application_id and dm.code = f.key) end)));
      -- decision 133: a recalculated account reads the model's inputs too; they are not in the cache (only calculated
      -- cells are), so they are read from the ledger at the commit the calculation was made at, to work the rule, and shown
      -- by no calculated grid
      v_inops := array(select ma.code from (select m.code from ul.model_account x join ul.member m on m.tenant_id = x.tenant_id and m.member_id = x.account_id
                                            where x.tenant_id = b.tenant_id and x.model_id = v_model and x.role = 'input' and x.tx_to is null) ma
                       where (not v_filters ? 'Account' or v_filters->'Account' ? ma.code)
                         and exists (select 1 from jsonb_each(v_ro) e where e.value->>'op' = 'recalc' and ma.code = any (ul.rollup_refs(e.value->'expr'))));
      v_hideops := v_hideops || v_inops;
      if cardinality(v_inops) > 0 then
        insert into _pv
        select coalesce((select jsonb_object_agg(d, case d when 'Entity' then x.entity when 'Account' then x.account when 'Period' then coalesce(v_plab->>x.period, x.period)
                                                   when 'Counterparty' then x.counterparty when 'Scenario' then sc when 'Unit' then x.unit else x.dims->>d end)
                         from jsonb_array_elements_text(rw) d), '{}') || case when v_ucol then '{}'::jsonb else jsonb_build_object('Unit', x.unit) end,
               (select string_agg(coalesce(case c when 'Scenario' then sc when 'Period' then coalesce(v_plab->>x.period, x.period) when 'Entity' then x.entity
                                         when 'Account' then x.account when 'Counterparty' then x.counterparty when 'Unit' then x.unit else x.dims->>c end, ''), ' | ' order by o)
                  from unnest(cols) with ordinality u(c, o)),
               x.amount, x.hidden_detail, x.account,
               jsonb_build_object('Entity', x.entity, 'Counterparty', x.counterparty, 'Scenario', sc) || coalesce(x.dims, '{}'), x.unit, x.period
        from ledger.grid(sc, v_from, v_to, (v_filters - 'Scenario' - 'Unit') || jsonb_build_object('Account', to_jsonb(v_inops)), v_tx) x
        where ul.scope_covers(v_scope, (select m.member_id from ul.member m join ul.dim dm on dm.tenant_id = m.tenant_id and dm.dim_id = m.dim_id
                                         and dm.application_id = b.application_id and dm.role = 'entity' where m.tenant_id = b.tenant_id and m.code = x.entity));
      end if;
    end if;
  end loop;
  -- decision 95: the read holds only if the commits at or below the pinned one are the ones counted when it began
  exit when coalesce(g->>'source', 'ledger') <> 'ledger';
  select count(*) into v_k2 from ul.commit_log l where l.tenant_id = b.tenant_id and l.tx <= v_cut;
  exit when v_k2 = v_k;
  if v_pin <> 'fresh' then raise exception 'the ledger changed at or below commit % during this read: open the grid again', v_cut; end if;
  v_try := v_try + 1;
  if v_try >= 3 then raise exception 'the ledger kept changing below the newest commit during this read: try again'; end if;
  select max(l.tx), count(*) into v_cut, v_k from ul.commit_log l where l.tenant_id = b.tenant_id;
  v_cut := coalesce(v_cut, 0); as_of_tx := v_cut;
  end loop;
  -- decision 133: fold the ledger cells under each grid cell, account by account. The parts of one ledger cell (flows,
  -- origins, books, periods) add; then the dimensions an account folds differently (agg_override), one at a time in
  -- dimension order; then the rest by the account's own way: sum; avg, min or max of the cells that have a value (an
  -- average rounded half-even to the unit); none: the value when one cell is under it, otherwise missing; first and last
  -- as none until hierarchy rows give members an order. A fold other than sum over detail the caller is not cleared for
  -- is missing (marked hidden): a single hidden total cannot be averaged or compared. A recalculated account is its
  -- rule worked again from the folded values of what the rule reads, in the same grid cell (decision 133's ratio rule)
  create temp table if not exists _lv (rk jsonb, ck text, acct text, un text, lk jsonb, v numeric, h bool, n int) on commit drop;
  create temp table if not exists _pa (rk jsonb, ck text, acct text, un text, s numeric, h bool, n int, pk jsonb) on commit drop;
  truncate _lv; truncate _pa;
  -- decision 134: first the months under each ledger cell, by the account's time balance (a balance takes its last
  -- month, an average averages); flows add, as every account did before
  if v_tfold then
    insert into _lv
    select q.rk, q.ck, q.acct, max(q.un), q.lk,
           case when v_tbal ? q.acct then ul.time_fold(v_tbal->q.acct->>'tb', v_tbal->q.acct->>'skip', array_agg(q.v order by q.pos),
                                                       array_agg(q.pos order by q.pos), (v_bnds->min(q.bk)->>0)::int, (v_bnds->min(q.bk)->>1)::int, v_pdays)
                else sum(q.v) end,
           bool_or(q.h), 1
    from (select rk, ck, acct, max(un) un, lk, (v_ppos->>per)::int pos, coalesce(v_pbk->>per, '*') bk, sum(amt) v, bool_or(hid) h
          from _pv group by rk, ck, acct, lk, per) q
    group by q.rk, q.ck, q.acct, q.lk;
  else
    insert into _lv select rk, ck, acct, max(un), lk, sum(amt), bool_or(hid), 1 from _pv group by rk, ck, acct, lk;
  end if;
  if v_ro = '{}' then
    insert into _pa select rk, ck, acct, max(un), sum(v), bool_or(h), sum(n), null from _lv group by rk, ck, acct;
  else
    for o in select e.key acct, d.key dim, d.value #>> '{}' op from jsonb_each(v_ro) e cross join lateral jsonb_each(e.value->'over') d
             where e.value->>'op' <> 'recalc' order by 1, 2 loop
      with x as (delete from _lv where acct = o.acct returning *)
      insert into _lv select x.rk, x.ck, x.acct, max(x.un), x.lk - o.dim,
             case when o.op <> 'sum' and bool_or(x.h) then null when o.op = 'sum' then sum(x.v) when o.op = 'avg' then ul.round_half_even(avg(x.v), 0)
                  when o.op = 'min' then min(x.v) when o.op = 'max' then max(x.v) when count(*) = 1 then max(x.v) end,
             bool_or(x.h), sum(x.n)
      from x group by x.rk, x.ck, x.acct, x.lk - o.dim;
    end loop;
    insert into _pa
    select l.rk, l.ck, l.acct, max(l.un),
           case coalesce(v_ro->l.acct->>'op', 'sum') when 'sum' then sum(l.v) when 'recalc' then null
                else case when bool_or(l.h) then null when v_ro->l.acct->>'op' = 'avg' then ul.round_half_even(avg(l.v), 0)
                          when v_ro->l.acct->>'op' = 'min' then min(l.v) when v_ro->l.acct->>'op' = 'max' then max(l.v)
                          when count(*) = 1 then max(l.v) end end,
           bool_or(l.h), sum(l.n), null
    from _lv l group by l.rk, l.ck, l.acct;
    -- recalculated accounts, each after the recalculated accounts it reads (a cycle between them reads as missing)
    if exists (select 1 from jsonb_each(v_ro) e where e.value->>'op' = 'recalc') then
      update _pa set pk = (rk - 'Account' - 'Unit') || jsonb_build_object('_c', (select string_agg(case when cols[i] in ('Account', 'Unit') then '' else c end,
                            ' | ' order by i) from unnest(string_to_array(ck, ' | ')) with ordinality u(c, i)));
      for i in 1..20 loop
        v_todo := array(select e.key from jsonb_each(v_ro) e where e.value->>'op' = 'recalc' and e.key <> all (v_did)
                          and not exists (select 1 from unnest(ul.rollup_refs(e.value->'expr')) r
                                          where v_ro->r->>'op' = 'recalc' and r <> all (v_did) and r <> e.key));
        exit when cardinality(v_todo) = 0;
        foreach k2 in array v_todo loop
          e2 := v_ro->k2->'expr';
          if e2 is not null and jsonb_typeof(e2) = 'array' and ul.rollup_evaluable(e2) then
            -- each value the rule reads: the folded value of that account in the same grid cell, in one unit (amounts in
            -- two currencies under one cell do not make a ratio until they are translated: missing)
            update _pa p set s = ul.unit_amount(ul.rollup_num(e2, coalesce(q.vals, '{}')), p.un), h = p.h or coalesce(q.h, false)
            from _pa p0 left join (select z.pk, jsonb_object_agg(z.acct, ul.unit_value(z.s, z.un)) vals, bool_or(z.h) h
                                   from (select pk, acct, case when count(distinct un) = 1 then sum(s) end s, max(un) un, bool_or(h) h
                                         from _pa where acct = any (ul.rollup_refs(e2)) group by pk, acct) z group by z.pk) q on q.pk = p0.pk
            where p.ctid = p0.ctid and p.acct = k2;
          end if;
        end loop;
        v_did := v_did || v_todo;
      end loop;
    end if;
  end if;
  -- sort:[{"by": "row:<dimension>" | "col:<column key>" | "variance:<delta|pct|favourable|favourable_pct>", "dir": "asc" | "desc"}]
  for srt in select * from jsonb_array_elements(coalesce(nullif(p_sort, 'null'::jsonb), '[]')) loop
    k := srt->>'by';
    if coalesce(srt->>'dir', 'asc') not in ('asc', 'desc') then raise exception 'sort direction is asc or desc'; end if;
    ord := ord || case when k like 'row:%' then format('t.row_key->>%L', substr(k, 5))
                       when k like 'col:%' then format('(t.cells->>%L)::numeric', substr(k, 5))
                       when k like 'variance:%' then format('(t.cells->''variance''->>%L)::numeric', substr(k, 10))
                       else null end || ' ' || coalesce(srt->>'dir', 'asc') || ' nulls last, ';
    if ord is null then raise exception 'sort by row:<dimension>, col:<column> or variance:<measure>'; end if;
  end loop;
  obs := g->'variance'->>'observed'; base := g->'variance'->>'baseline';
  return query execute format($q$
    with a as (select rk, ck, sum(s) s, bool_or(h) h, max(acct) acct from _pa where ($13::jsonb is null or $13::jsonb ? acct) and acct <> all ($14)
               group by rk, ck),
    r as (select rk, coalesce(jsonb_object_agg(ck, s) filter (where s is not null), '{}') cl, bool_or(h) h, max(acct) acct from a group by rk),
    t as (select r.rk row_key, case when %L is null then r.cl
                 else r.cl || jsonb_build_object('variance', (select to_jsonb(v) from ledger.variance((r.cl->>%L)::numeric,
                        (r.cl->>%L)::numeric, ul.grid_direction($6, r.rk->>'Account', $5)) v)) end cells, r.h
          from r),
    n as (select count(*)::int c from t),
    o as (select (row_number() over (order by %s t.row_key::text))::int rn, t.row_key, t.cells, t.h from t),
    pg as (select * from o where o.rn > $2 and o.rn <= $2 + $3),
    ks as (select distinct ck from a),
    st as (select pg.rn, jsonb_object_agg(ks.ck, ul.grid_cell_state($6, $7, $8, $9, pg.row_key, ks.ck, a.s, a.h, a.s is not null)) s
           from pg cross join ks left join a on a.rk = pg.row_key and a.ck = ks.ck group by pg.rn)
    select pg.rn, pg.row_key, pg.cells, n.c, pg.h, $1, $4, coalesce(st.s, '{}'),
           case when $2 + $3 < n.c then translate(encode(convert_to(($10 || jsonb_build_object('page', $11 + 1))::text, 'UTF8'), 'base64'), E'\n', '') end,
           $12
    from pg join n on true left join st on st.rn = pg.rn order by pg.rn $q$, obs, obs, base, ord)
  using as_of_tx, (p_page - 1) * sz, sz, v_read, coalesce(g->'variance'->'better', '{}'), b.application_id, g, cols,
        case when v_shown is null then v_filters else jsonb_set(v_filters, '{Account}', v_shown) end,
        jsonb_build_object('g', p_grid, 'v', v_defv, 'p', p_params - 'cursor' - 'cut', 's', coalesce(nullif(p_sort, 'null'::jsonb), '[]'), 'z', sz,
                           'cut', case when coalesce(g->>'source', 'ledger') = 'ledger' then v_cut end, 'k', v_k,
                           'cx', case when coalesce(g->>'source', 'ledger') <> 'ledger' then v_cx end,
                           'h', case when coalesce(g->>'source', 'ledger') <> 'ledger' then encode(v_hash, 'hex') end),
        p_page, case when v_lim then v_hx end, v_shown, v_hideops;
end $$;

-- Decision 147: a grid's member sets and hierarchy rows. One axis dimension's visible members, in display order: the
-- members its set names, and below each one that is expanded, its children (by the hierarchy link's sort, then code),
-- with each member's depth, whether it has children and the leaves beneath it (itself when it is a leaf). Read from the
-- dimension's hierarchy link type (semantic hierarchy, the same dimension at both ends; "hierarchy" in the axis entry
-- names one when there are several) as it stood at the date and commit given, so a read pinned to a commit shows the
-- tree of that commit. A set is a member code, an array of codes, or member(X), children(X), descendants(X) (the tree
-- under X), idescendants(X) (X and the tree under it) or leaves(X) (the leaves under X, flat). Expanded: "all", a number
-- of levels, or the codes in p_expanded; descendants and idescendants open fully unless the entry says otherwise
-- Decision 177 (DH0): which tree a read of a dimension goes through. The one named (by the grid or the caller); else the
-- tree the model names for the dimension (model_dimension.link_type_id, as in force today); else the dimension's only
-- tree. A dimension with two or more trees and none named is refused (UL422, naming the trees): no read picks one by
-- how many links it has. Null when the dimension has no tree.
-- Decision 238: the primary tree an application's binding names for a dimension (a library tree, whichever
-- application first defined it), or null. ul.named_tree and ul.explore_tree read it after a model's own tree.
create function ul.bound_tree(p_app int, p_dim int) returns int language plpgsql stable as $$
begin
  return (select ad.primary_link_type_id from ul.app_dimension ad where ad.tenant_id = ul.t() and ad.application_id = p_app and ad.dim_id = p_dim);
end $$;
-- the tree a new binding takes: the library's hierarchy for the dimension (one no application owns first, a statutory
-- one last), or null when the dimension has none
create function ul.library_tree(p_dim int) returns int language plpgsql stable as $$
begin
  return (select lt.link_type_id from ul.link_type lt where lt.tenant_id = ul.t() and lt.semantic = 'hierarchy'
            and lt.from_dim_id = p_dim and lt.to_dim_id = p_dim
          order by lt.application_id is not null, coalesce(lt.purpose, '') = 'statutory', lt.link_type_id limit 1);
end $$;

create function ul.named_tree(p_app int, p_dim int, p_model text, p_name text) returns int language plpgsql stable as $$
declare v int; n int; names text;
begin
  if p_name is not null then
    select lt.link_type_id into v from ul.link_type lt where lt.tenant_id = ul.t() and lt.semantic = 'hierarchy' and lt.from_dim_id = p_dim
      and lt.to_dim_id = p_dim and (lt.application_id is null or lt.application_id = p_app or lt.link_type_id = ul.bound_tree(p_app, p_dim))
      and lt.code = p_name;
    if v is null then raise exception 'dimension % has no hierarchy %', (select code from ul.dim where tenant_id = ul.t() and dim_id = p_dim), p_name
      using errcode = 'UL422'; end if;
    return v;
  end if;
  if p_model is not null then
    select x.link_type_id into v from ul.model_dimension x join ul.model m on m.tenant_id = x.tenant_id and m.model_id = x.model_id
    where x.tenant_id = ul.t() and m.application_id = p_app and m.code = p_model and x.dim_id = p_dim and x.tx_to is null
      and x.valid @> current_date and x.link_type_id is not null;
    if v is not null then return v; end if;
  end if;
  v := ul.bound_tree(p_app, p_dim);   -- decision 238: the tree the application's binding names
  if v is not null then return v; end if;
  select min(lt.link_type_id), count(*), string_agg(lt.code, ', ' order by lt.code) into v, n, names from ul.link_type lt
  where lt.tenant_id = ul.t() and lt.semantic = 'hierarchy' and lt.from_dim_id = p_dim and lt.to_dim_id = p_dim
    and (lt.application_id is null or lt.application_id = p_app);
  if n > 1 then
    raise exception 'dimension % has % trees (%): name one in the grid, or on the model''s dimension',
      (select code from ul.dim where tenant_id = ul.t() and dim_id = p_dim), n, names using errcode = 'UL422'; end if;
  return v;
end $$;

-- Decision 176: the closure cache by structure epoch (see ul.closure). hierarchy_closure holds one closure per edge set;
-- structure_epoch says which edge set a link type has on which dates, as at which commits.
alter table ul_cache.hierarchy_closure drop column valid, drop column tx, add column edge_hash bytea not null,
  alter column weight type numeric;
drop index if exists ul_cache.hierarchy_closure_tenant_id_hierarchy_id_ancestor_id_idx;
create index hierarchy_closure_by_hash on ul_cache.hierarchy_closure (tenant_id, link_type_id, edge_hash);
create unlogged table ul_cache.structure_epoch (
  tenant_id uuid not null, link_type_id int not null, valid daterange not null, tx int8range not null, edge_hash bytea not null);
create index structure_epoch_lookup on ul_cache.structure_epoch (tenant_id, link_type_id);
-- a commit on a link type closes its current epochs that reach past the earliest date it changes: reads as at earlier
-- commits keep them, later reads build new ones. A link ended by a change set changes only from the date the change set
-- ends it (its earlier part is written again, the same edge, while the change set applies, and is no change)
create function ul.structure_epoch_close() returns trigger language plpgsql as $$
declare v_cs uuid := nullif(current_setting('ul.cs_applying', true), '')::uuid;
begin
  update ul_cache.structure_epoch e set tx = int8range(lower(e.tx), greatest(lower(e.tx), x.t))
  from (select n.link_type_id,
               min(coalesce(case when tg_op = 'UPDATE' and v_cs is not null then
                              (select lower(s.valid) from ul.link s where s.tenant_id = n.tenant_id and s.change_set_id = v_cs
                                 and s.cs_op = 'end' and s.ends_link_id = n.link_id order by s.link_id desc limit 1) end,
                            lower(n.valid), '-infinity'::date)) lo,
               max(coalesce(n.tx_to, n.tx_from)) t
        from new_rows n where n.change_set_id is null
          and not (tg_op = 'INSERT' and v_cs is not null
                   and exists (select 1 from ul.link e join ul.link o on o.tenant_id = e.tenant_id and o.link_id = e.ends_link_id
                     where e.tenant_id = n.tenant_id and e.change_set_id = v_cs and e.cs_op = 'end'
                     and o.link_type_id = n.link_type_id and o.from_member_id is not distinct from n.from_member_id
                     and o.to_member_id is not distinct from n.to_member_id and o.qualifier_member_id is not distinct from n.qualifier_member_id
                     and o.weight = n.weight and o.valid @> n.valid))
        group by n.link_type_id) x
  where e.tenant_id = ul.t() and e.link_type_id = x.link_type_id and upper_inf(e.tx)
    and (upper(e.valid) is null or upper(e.valid) > x.lo);
  return null;
end $$;
create trigger link_epoch_close_ins after insert on link referencing new table as new_rows
  for each statement execute function ul.structure_epoch_close();
create trigger link_epoch_close_upd after update on link referencing new table as new_rows
  for each statement execute function ul.structure_epoch_close();

-- Decision 182: derived trees, declared and computed on read. A hierarchy link type with derived_attrs (list
-- attributes of its dimension, the top first) stores no links: each member rolls up through the values its attributes
-- hold on the structure date, and each value through the member's value one level up. A value is a node of the tree,
-- named attribute:value (country:FR), with a negative id that names the attribute and the value's place in its list
-- (ul.member_code reads it back); a value given two parents by different members takes the first by code.
alter table link_type add column derived_attrs text[];
create function ul.is_derived_tree(p_lt int) returns bool language sql stable as $$
  select coalesce((select derived_attrs is not null from ul.link_type where tenant_id = ul.t() and link_type_id = p_lt), false) $$;
create function ul.link_not_derived() returns trigger language plpgsql as $$
begin
  if ul.is_derived_tree(new.link_type_id) then
    raise exception 'link type % is computed from attributes: it holds no links (decision 182)',
      (select code from ul.link_type where tenant_id = new.tenant_id and link_type_id = new.link_type_id) using errcode = 'UL422';
  end if;
  return new;
end $$;
create trigger link_not_derived before insert on link for each row execute function ul.link_not_derived();
create function ul.derived_edges(p_lt int, p_date date, p_tx bigint default null)
returns table (child int, parent int) language sql stable as $$
  with lt as (select from_dim_id, derived_attrs from ul.link_type where tenant_id = ul.t() and link_type_id = p_lt),
  at as (select a.attr_id, a.allowed, u.ord from lt cross join unnest(lt.derived_attrs) with ordinality u(code, ord)
         join ul.attr_definition a on a.tenant_id = ul.t() and a.dim_id = lt.from_dim_id and a.code = u.code and a.data_type = 'list'),
  v as (select ma.member_id, at.ord,
               -(at.attr_id * 10000 + (select (e.i - 1)::int from jsonb_array_elements_text(at.allowed) with ordinality e(x, i) where e.x = ma.value #>> '{}') + 1) node
        from at join ul.member_attr ma on ma.tenant_id = ul.t() and ma.attr_id = at.attr_id and ma.valid @> p_date
          and ((p_tx is null and ma.tx_to is null) or (p_tx is not null and ma.tx @> p_tx))),
  chain as (select member_id, ord, node, lag(node) over (partition by member_id order by ord) up from v where node is not null),
  leaf as (select distinct on (member_id) member_id, node from chain order by member_id, ord desc)
  select member_id, node from leaf
  union all
  select x.node, x.up from (select distinct on (c.node) c.node, c.up from chain c join ul.member m on m.tenant_id = ul.t() and m.member_id = c.member_id
                            where c.up is not null order by c.node, m.code) x $$;

-- Decision 179: each tree's coverage. Complete when its link type requires a parent for every active member
-- (min_per_from 1, the declaration ul.run_checks already reads) or when a model names it (decision 177); partial
-- otherwise (a presentation tree, as the default's book tree is).
create function ul.tree_coverage(p_lt int) returns text language plpgsql stable as $$
begin
  return (select case when lt.min_per_from = 1
                or exists (select 1 from ul.model_dimension x where x.tenant_id = lt.tenant_id and x.link_type_id = lt.link_type_id and x.tx_to is null)
              then 'complete' else 'partial' end
  from ul.link_type lt where lt.tenant_id = ul.t() and lt.link_type_id = p_lt);
end $$;

-- Decision 179: the active members of a tree's dimension that are not in the tree at a date: no parent in it, and no
-- children in any tree of the dimension (a rollup node elsewhere is not a bookable member). In a complete tree these
-- are the unassigned members; in a partial tree, the members outside it.
create function ul.tree_outside(p_lt int, p_date date, p_tx bigint default null) returns setof int language sql stable as $$
  -- decision 182: in a derived tree, the members whose attributes place them nowhere
  select m.member_id from ul.member m join ul.link_type t on t.tenant_id = m.tenant_id and t.link_type_id = p_lt and t.from_dim_id = m.dim_id
  where m.tenant_id = ul.t() and ul.is_derived_tree(p_lt) and ul.state_at(m.member_id, p_date) = 'active'
    and not exists (select 1 from ul.derived_edges(p_lt, p_date, p_tx) d where d.child = m.member_id)
  union all
  select * from (
  with lt as (select * from ul.link_type where tenant_id = ul.t() and link_type_id = p_lt),
       l as (select x.* from ul.links_at(p_date, p_tx) x join ul.link_type h on h.tenant_id = ul.t() and h.link_type_id = x.link_type_id
             join lt on h.semantic = 'hierarchy' and h.from_dim_id = lt.from_dim_id)
  select m.member_id from ul.member m join lt on m.dim_id = lt.from_dim_id
  where m.tenant_id = ul.t() and ul.state_at(m.member_id, p_date) = 'active'
    and not exists (select 1 from l where l.link_type_id = p_lt and l.from_member_id = m.member_id)
    and not exists (select 1 from l where l.to_member_id = m.member_id)
    -- a member that has handed its history on by lineage (decision 175) is read through its successors
    and not exists (select 1 from ul.links_at(p_date, p_tx) s join ul.link_type st on st.tenant_id = ul.t() and st.link_type_id = s.link_type_id
                    and st.semantic = 'lineage' where s.from_member_id = m.member_id)
    and not ul.is_derived_tree(p_lt)) z $$;

-- Decision 207: a lens reads through several unapplied change sets, in order. The main line less every link any of them
-- ends, plus every link they add; where two sets give a member a parent in the same tree, the later set's wins.
create function ul.links_at_sets(p_date date, p_tx bigint, p_sets uuid[])
returns table (link_id bigint, link_type_id int, from_member_id int, to_member_id int, weight numeric, props jsonb, staged bool)
language sql stable as $$
  select l.link_id, l.link_type_id, l.from_member_id, l.to_member_id, l.weight, l.props, false
  from ul.link l
  where l.tenant_id = ul.t() and l.change_set_id is null and l.valid @> p_date
    and ((p_tx is null and l.tx_to is null) or (p_tx is not null and l.tx @> p_tx))
    and not exists (select 1 from ul.link e where e.tenant_id = l.tenant_id and e.change_set_id = any (p_sets)
                      and e.cs_op = 'end' and e.ends_link_id = l.link_id and e.valid @> p_date)
  union all
  select a.link_id, a.link_type_id, a.from_member_id, a.to_member_id, a.weight, a.props, true
  from (select a.*, row_number() over (partition by a.link_type_id, a.from_member_id, case when t.semantic = 'hierarchy' then 0 else a.link_id end
                                       order by array_position(p_sets, a.change_set_id) desc) rn
        from ul.link a join ul.link_type t on t.tenant_id = a.tenant_id and t.link_type_id = a.link_type_id
        where a.tenant_id = ul.t() and a.change_set_id = any (p_sets) and a.cs_op = 'add' and a.valid @> p_date) a
  where a.rn = 1 $$;

-- the closure a lens reads: today's (cached) with no set, the one set's walk, or the walk over several sets
create function ul.closure_lens(p_type int, p_date date, p_tx bigint, p_sets uuid[])
returns table (descendant_id int, ancestor_id int, depth int, weight numeric) language plpgsql as $$
begin
  if coalesce(cardinality(p_sets), 0) <= 1 then
    return query select * from ul.closure(p_type, p_date, p_tx, p_sets[1]); return;
  end if;
  return query with recursive lk as materialized (select x.from_member_id lf, x.to_member_id lt_, x.weight lw from ul.links_at_sets(p_date, p_tx, p_sets) x
                                                 where x.link_type_id = p_type),
    up as (select lk.lf ud, lk.lt_ ua, 1 as un, lk.lw uw from lk
           union all
           select up.ud, lk.lt_, up.un + 1, up.uw * lk.lw from up join lk on lk.lf = up.ua where up.un < 65)
    select up.ud, up.ua, up.un, case when up.un > 64 then ul.fail_numeric(format('link type %s: a hierarchy deeper than 64 levels or a cycle above member %s (decision 101)', p_type, up.ud)) else up.uw end
    from up;
end $$;

create function ul.grid_tree(p_app int, p_dim text, p_spec jsonb, p_expanded jsonb, p_date date, p_tx bigint)
returns table (code text, ord int, depth int, is_leaf bool, has_children bool, expanded bool, parent text, leaves text[])
language plpgsql as $$
declare v_dim int; v_lt int; s text; fn text; arg text; v_top text[]; v_exp text; v_lv int := 0; m text[];
        v_sets uuid[] := string_to_array(nullif(current_setting('ul.lens_cs', true), ''), ',')::uuid[];   -- decision 207: a lens's change sets
begin
  select d.dim_id into v_dim from ul.dim d where d.tenant_id = ul.t() and d.application_id = p_app and d.code = p_dim;
  if v_dim is null then raise exception 'no dimension %', p_dim; end if;
  -- decision 177: the named tree. Members read one by one that are leaves in every tree need none, so a dimension with
  -- two trees and none named is refused only when the read goes through a tree (a set below a member, or a parent)
  begin
    v_lt := ul.named_tree(p_app, v_dim, p_spec->>'model', p_spec->>'hierarchy');
  exception when sqlstate 'UL422' then
    if p_spec->>'hierarchy' is not null then raise; end if;
    if not (jsonb_typeof(p_spec->'set') = 'array' or coalesce(p_spec->>'set', '') ~ '^\s*(member\s*\(\s*[^)]+?\s*\)|[^()\s]+)\s*$')
       or exists (select 1 from ul.member mm join ul.link l on l.tenant_id = mm.tenant_id and l.to_member_id = mm.member_id
                  join ul.link_type lt on lt.tenant_id = l.tenant_id and lt.link_type_id = l.link_type_id and lt.semantic = 'hierarchy'
                  where mm.tenant_id = ul.t() and mm.dim_id = v_dim and l.tx_to is null and l.change_set_id is null
                    and mm.code in (select jsonb_array_elements_text(case when jsonb_typeof(p_spec->'set') = 'array' then p_spec->'set'
                                    else jsonb_build_array(regexp_replace(p_spec->>'set', '^\s*(member\s*\(\s*)?([^()\s]+?)\s*\)?\s*$', '\2')) end))) then
      raise; end if;
    v_lt := null;
  end;
  create temp table if not exists _gt_edge (child int, parent int, sort int) on commit drop;
  truncate _gt_edge;
  if v_lt is not null and ul.is_derived_tree(v_lt) then
    -- decision 182: a derived tree's edges come from its members' list attributes on the date
    insert into _gt_edge select d.child, d.parent, 0 from ul.derived_edges(v_lt, p_date, p_tx) d;
  elsif v_lt is not null then
    insert into _gt_edge select l.from_member_id, l.to_member_id, coalesce(k.sort, 0) from ul.links_at_sets(p_date, p_tx, coalesce(v_sets, '{}')) l
      left join ul.link k on k.tenant_id = ul.t() and k.link_id = l.link_id where l.link_type_id = v_lt;
  end if;
  if jsonb_typeof(p_spec->'set') = 'array' then
    v_top := array(select jsonb_array_elements_text(p_spec->'set')); fn := 'list';
  else
    s := coalesce(p_spec->>'set', '');
    m := regexp_match(s, '^\s*(member|children|descendants|idescendants|leaves)\s*\(\s*([^)]+?)\s*\)\s*$', 'i');
    if m is not null then fn := lower(m[1]); arg := m[2];
    elsif s ~ '^\s*[^()\s]+\s*$' then fn := 'member'; arg := trim(s);
    else raise exception 'member set "%" of dimension %: write a code, member(X), children(X), descendants(X), idescendants(X) or leaves(X)', s, p_dim; end if;
    if not exists (select 1 from ul.member mm where mm.tenant_id = ul.t() and mm.dim_id = v_dim and mm.code = arg)
       and not exists (select 1 from _gt_edge e where e.parent < 0 and ul.member_code(e.parent) = arg) then
      raise exception 'member set "%": % is not a member of %', s, arg, p_dim; end if;
    v_top := case fn when 'member' then array[arg] when 'idescendants' then array[arg]
      when 'children' then array(select ul.member_code(e.child) from _gt_edge e where ul.member_code(e.parent) = arg order by e.sort, ul.member_code(e.child))
      when 'descendants' then array(select ul.member_code(e.child) from _gt_edge e where ul.member_code(e.parent) = arg order by e.sort, ul.member_code(e.child))
      else null end;
  end if;
  if fn = 'list' and exists (select 1 from unnest(v_top) t where not exists (select 1 from ul.member mm where mm.tenant_id = ul.t() and mm.dim_id = v_dim and mm.code = t)
                                                          and not exists (select 1 from _gt_edge e where e.parent < 0 and ul.member_code(e.parent) = t)) then
    raise exception 'member set of %: % is not a member', p_dim, (select t from unnest(v_top) t where not exists (select 1 from ul.member mm where mm.tenant_id = ul.t() and mm.dim_id = v_dim and mm.code = t)
                                                                  and not exists (select 1 from _gt_edge e where e.parent < 0 and ul.member_code(e.parent) = t) limit 1); end if;
  v_exp := coalesce(p_spec->>'expand', case when fn in ('descendants', 'idescendants') then 'all' else 'collapsed' end);
  if v_exp ~ '^\d+$' then v_lv := v_exp::int; v_exp := 'levels'; end if;
  if v_exp not in ('all', 'collapsed', 'levels') then raise exception 'expand is "all", "collapsed" or a number of levels'; end if;
  if fn = 'leaves' then
    return query
    with recursive dn(id, path) as (
      select x.id, array[]::text[] from (select ul.tree_node(v_dim, arg) id) x where x.id is not null
      union all
      select e.child, dn.path || (lpad((e.sort + 40000)::text, 6, '0') || ul.member_code(e.child)) from dn join _gt_edge e on e.parent = dn.id)
    select ul.member_code(dn.id), (row_number() over (order by dn.path))::int, 0, true, false, false, null::text, array[ul.member_code(dn.id)]
    from dn where not exists (select 1 from _gt_edge e where e.parent = dn.id) and cardinality(dn.path) > 0;
    return;
  end if;
  create temp table if not exists _gt_out (code text, path text[], depth int, is_leaf bool, has_children bool, expanded bool, parent text, leaves text[])
    on commit drop;
  truncate _gt_out;
  insert into _gt_out
  with recursive top as (select t.c, t.o from unnest(v_top) with ordinality t(c, o)),
  w(id, path, depth, par) as (
    select mm.id, array[lpad(top.o::text, 6, '0')], 0, null::text from top cross join lateral (select ul.tree_node(v_dim, top.c) id) mm where mm.id is not null
    union all
    select e.child, w.path || (lpad((e.sort + 40000)::text, 6, '0') || ul.member_code(e.child)), w.depth + 1, ul.member_code(w.id)
    from w join _gt_edge e on e.parent = w.id
    where w.depth < 64 and (v_exp = 'all' or (v_exp = 'levels' and w.depth < v_lv) or coalesce(p_expanded, '[]') ? ul.member_code(w.id))),
  lf as (select c.ancestor_id, array_agg(ul.member_code(c.descendant_id) order by ul.member_code(c.descendant_id)) l
         from ul.closure_lens(coalesce(v_lt, -1), p_date, p_tx, v_sets) c where not exists (select 1 from _gt_edge e where e.parent = c.descendant_id)
         group by c.ancestor_id)
  select ul.member_code(w.id), w.path, w.depth,
         not exists (select 1 from _gt_edge e where e.parent = w.id),
         exists (select 1 from _gt_edge e where e.parent = w.id),
         exists (select 1 from _gt_edge e where e.parent = w.id) and (v_exp = 'all' or (v_exp = 'levels' and w.depth < v_lv) or coalesce(p_expanded, '[]') ? ul.member_code(w.id)),
         w.par,
         coalesce((select lf.l from lf where lf.ancestor_id = w.id), array[ul.member_code(w.id)])
  from w;
  -- decision 179: totals never drop data. A complete tree reads its unassigned members under a generated
  -- "Unassigned (tree)" node below its first root, which also counts them; a partial tree reads the members outside it
  -- as one "Outside (tree)" line after the rows. Only where the read starts at a root of the tree. Accounts keep their
  -- weighted rollup and ul.run_checks' coverage finding.
  if v_lt is not null and (select d.role from ul.dim d where d.tenant_id = ul.t() and d.dim_id = v_dim) <> 'account' then
    perform ul.grid_tree_coverage(v_lt, v_dim, fn, arg, v_exp, v_lv, p_expanded, p_date, p_tx);
  end if;
  return query select o.code, (row_number() over (order by o.path))::int, o.depth, o.is_leaf, o.has_children, o.expanded, o.parent, o.leaves
    from _gt_out o order by o.path;
end $$;

create function ul.grid_tree_coverage(v_lt int, v_dim int, fn text, arg text, v_exp text, v_lv int, p_expanded jsonb, p_date date, p_tx bigint)
returns void language plpgsql as $$
declare v_out text[]; v_name text; r record; v_node text; v_dep int; v_open bool; v_path text[];
begin
  v_out := array(select ul.member_code(x) from ul.tree_outside(v_lt, p_date, p_tx) x order by 1);
  if cardinality(v_out) = 0 then return; end if;
  v_name := (select code from ul.link_type where tenant_id = ul.t() and link_type_id = v_lt);
  -- the tree's first root among the rows read, or the member a children(X) or descendants(X) read starts at
  select o.code, o.path, o.depth, o.expanded into r from _gt_out o
  where not exists (select 1 from _gt_edge e join ul.member mm on mm.tenant_id = ul.t() and mm.member_id = e.child and mm.dim_id = v_dim where mm.code = o.code)
    and exists (select 1 from _gt_edge e join ul.member mm on mm.tenant_id = ul.t() and mm.member_id = e.parent and mm.dim_id = v_dim where mm.code = o.code)
  order by o.path limit 1;
  if r.code is null and fn in ('children', 'descendants')
     and not exists (select 1 from _gt_edge e join ul.member mm on mm.tenant_id = ul.t() and mm.member_id = e.child and mm.dim_id = v_dim where mm.code = arg) then
    select arg as code, array[]::text[] as path, -1 as depth, true as expanded into r;
  end if;
  if r.code is null then return; end if;
  if ul.tree_coverage(v_lt) = 'complete' then
    v_node := 'Unassigned (' || v_name || ')'; v_dep := r.depth + 1;
    update _gt_out set leaves = leaves || v_out where code = r.code;
    if not r.expanded then return; end if;
    v_open := v_exp = 'all' or (v_exp = 'levels' and v_dep < v_lv) or coalesce(p_expanded, '[]') ? v_node;
    v_path := r.path::text[] || '999999~'::text;
    insert into _gt_out values (v_node, v_path, v_dep, false, true, v_open, case when r.depth >= 0 then r.code end, v_out);
  else
    if r.depth > 0 then return; end if;
    v_node := 'Outside (' || v_name || ')'; v_dep := 0;
    v_open := coalesce(p_expanded, '[]') ? v_node;
    v_path := array['999999~'];
    insert into _gt_out values (v_node, v_path, 0, false, true, v_open, null, v_out);
  end if;
  if v_open then
    insert into _gt_out select c, v_path || c, v_dep + 1, true, false, false, v_node, array[c] from unnest(v_out) c;
  end if;
end $$;

-- Decision 147: one grid page for any application, from its definition and the person's view of it. The definition
-- names a context (each {"dim", "select", "set"}: a member the whole grid reads at, a parent meaning its leaves), rows and
-- columns as dimension codes or {"dim", "set", "expand", "hierarchy"} entries, filters, scenarios, the span, a model
-- and what a form may write, as before. The view (from the screen) may choose another member for each context
-- dimension, move dimensions between rows, columns and context (the definition's own dimensions only), open or close
-- members ({"expanded": {dim: [codes]}}), and page. Every number comes from ledger.pivot, the one read: leaves are read
-- with their dimension in the rows or columns, and each visible parent is read with its dimension folded over its
-- leaves (so each account folds by its own rollup, decision 133, and time by decision 134 once it lands), all pinned to
-- one commit (decision 95). Accounts are the exception: a parent account is the sum of its leaf accounts by the
-- hierarchy's weights (a contra account counts negative), and is missing when a leaf under it does not simply add.
-- Amounts leave as text in minor units with each unit's scale beside them; missing stays null, never 0 (decision 92).
-- Decision 175: the lineage hand-over of ledger.grid_view (as_of and as_is), on its temp tables _gv_node and _gv_cell.
create function ul.grid_view_lineage(p_grid text, v_rows text[], v_cols text[], v_tree text[], v_calls jsonb, v_flt jsonb,
                                     v_sdate date, v_cut bigint, v_ledger bool, v_grp jsonb, p_view jsonb)
returns void language plpgsql as $$
declare dl text; c jsonb; c2 jsonb; f jsonb; params jsonb; k text; v_rw text[]; v_cl text[]; v_cur text; r record; cc record;
        brk jsonb; bck jsonb; x text; v numeric; p text; scen_col bool;
begin
  create temp table if not exists _gv_succ (dim text, pred text, succ text, w numeric) on commit drop;
  truncate _gv_succ;
  insert into _gv_succ
  select dd.code, mp.code, ms.code, s.weight
  from ul.successors(v_sdate, v_cut) s
  join ul.member mp on mp.tenant_id = ul.t() and mp.member_id = s.member_id
  join ul.member ms on ms.tenant_id = ul.t() and ms.member_id = s.successor_id
  join ul.dim dd on dd.tenant_id = mp.tenant_id and dd.dim_id = mp.dim_id and dd.code = any (v_tree) and dd.code <> 'Account'
  where not exists (select 1 from _gv_node n where n.dim = dd.code and mp.code = any (n.leaves))
    and exists (select 1 from _gv_node n where n.dim = dd.code and ms.code = any (n.leaves));
  create temp table if not exists _gv_piece (pred text, cell text, succ text, piece numeric) on commit drop;
  for dl in select distinct s.dim from _gv_succ s loop
    for c in select z from jsonb_array_elements(coalesce(v_calls, '[]')) z loop
      c2 := c || jsonb_build_object(dl, jsonb_build_object('leaves', (select to_jsonb(array_agg(distinct s.pred)) from _gv_succ s where s.dim = dl)));
      v_rw := array(select y from unnest(v_rows) y where not (c2 ? y and c2->y ? 'parent'));
      v_cl := array(select y from unnest(v_cols) y where not (c2 ? y and c2->y ? 'parent'));
      f := v_flt;
      for k in select jsonb_object_keys(c2) loop f := f || jsonb_build_object(k, c2->k->'leaves'); end loop;
      if 'Account' = any (v_tree) then
        f := f || jsonb_build_object('Account', (select to_jsonb(array_agg(distinct l)) from _gv_node n cross join unnest(n.leaves) l where n.dim = 'Account'));
      end if;
      -- the predecessors' dimension goes on an axis for this read, so each cell names its predecessor
      if dl <> all (v_rw || v_cl) then v_rw := v_rw || dl; end if;
      scen_col := cardinality(v_cl) = 0;
      if scen_col then v_cl := array['Scenario']; end if;
      params := jsonb_build_object('rows', to_jsonb(v_rw), 'columns', to_jsonb(v_cl), 'filters', f)
                || case when v_ledger then jsonb_build_object('cut', v_cut) else '{}' end
                || case when v_grp->>'from' is not null then jsonb_build_object('from', v_grp->'from', 'to', v_grp->'to')
                        else case when p_view ? 'from' then jsonb_build_object('from', p_view->'from') else '{}' end
                          || case when p_view ? 'to' then jsonb_build_object('to', p_view->'to') else '{}' end end;
      v_cur := null;
      loop
        for r in select * from ledger.pivot(p_grid, case when v_cur is null then params else jsonb_build_object('cursor', v_cur) end, '[]', 1, 1000) loop
          v_cur := r.next_cursor;
          for cc in select * from jsonb_each(r.cells) e where e.key <> 'variance' and jsonb_typeof(e.value) = 'number' loop
            v := (cc.value #>> '{}')::numeric;
            brk := r.row_key || coalesce((select jsonb_object_agg(k2, c->k2->>'parent') from jsonb_object_keys(c) k2 where c->k2 ? 'parent' and k2 = any (v_rows) and k2 <> dl), '{}');
            bck := (coalesce((select jsonb_object_agg(v_cl[i], nullif(q, '')) from unnest(string_to_array(cc.key, ' | ')) with ordinality u(q, i)), '{}')
                    - case when scen_col then 'Scenario' else '' end)
                   || coalesce((select jsonb_object_agg(k2, c->k2->>'parent') from jsonb_object_keys(c) k2 where c->k2 ? 'parent' and k2 = any (v_cols) and k2 <> dl), '{}');
            x := coalesce(brk->>dl, bck->>dl);
            continue when x is null;
            -- the cell split over every successor of the predecessor, by largest remainder (decision 6's rule for splits)
            truncate _gv_piece;
            insert into _gv_piece
            with s as (select s.succ, s.w, v * s.w ex, floor(v * s.w) fl from _gv_succ s where s.dim = dl and s.pred = x),
                 t as (select ul.round_half_even(v * sum(s.w), 0) - sum(s.fl) n from s)
            select x, cc.key, s.succ, s.fl + case when row_number() over (order by s.ex - s.fl desc, s.succ) <= (select n from t) then 1 else 0 end from s;
            if c ? dl and c->dl ? 'parent' then
              -- the dimension is folded to a visible parent in this read: the pieces of the successors under it
              p := c->dl->>'parent';
              insert into _gv_cell
              select case when dl = any (v_rows) then (brk - dl) || jsonb_build_object(dl, p) else brk - dl end,
                     case when dl = any (v_cols) then (bck - dl) || jsonb_build_object(dl, p) else bck - dl end,
                     sum(pc.piece), jsonb_build_object('state', 'value', 'via', 'lineage'), r.hidden_detail
              from _gv_piece pc where pc.succ in (select jsonb_array_elements_text(c->dl->'leaves'))
              having count(*) > 0;
            else
              insert into _gv_cell
              select case when brk ? dl then brk || jsonb_build_object(dl, pc.succ) else brk end,
                     case when bck ? dl then bck || jsonb_build_object(dl, pc.succ) else bck end,
                     pc.piece, jsonb_build_object('state', 'value', 'via', 'lineage'), r.hidden_detail
              from _gv_piece pc where pc.succ in (select jsonb_array_elements_text(c->dl->'leaves'))
                and (brk ? dl or bck ? dl);
            end if;
          end loop;
        end loop;
        exit when v_cur is null;
      end loop;
    end loop;
  end loop;
end $$;

create function ledger.grid_view(p_grid text, p_view jsonb default '{}')
returns jsonb language plpgsql security definer set search_path = pg_catalog, ul, pg_temp
set jit = off   -- milestone M1.7: compiling the page's small queries took 1.2 s of a 1.4 s read
as $$
declare b ul.login_binding := ul.bind_login(); g jsonb; v_defv int; v_rows text[]; v_cols text[]; v_ctx text[]; v_all text[];
        spec jsonb := '{}'; ctxsel jsonb := '{}'; d text; e jsonb; v_date date; v_cut bigint; v_ledger bool; v_tree text[] := '{}';
        v_acc_tree bool := false; v_combo jsonb; v_calls jsonb := '[]'; c jsonb; pr jsonb; r record; v_hid jsonb; v_read text;
        v_page int := greatest(coalesce((p_view->>'page')::int, 1), 1); v_sz int; v_total int; v_lt int; v_tx bigint := 0;
        v_flt jsonb; v_rw text[]; v_cl text[]; v_cur text; v_sup text; out jsonb; v_hasvar bool;
        v_keys jsonb; v_vals text[]; v_ok bool; v_capped bool := false; v_pers text[]; ax text; v_dl text[];
        v_struct jsonb; v_sdate date; v_grp jsonb; v_lens uuid[]; v_lens_meta jsonb := '[]'; v_after jsonb;
begin
  -- decision 208 (first part): compare reads the same page through the request (the lens) first, then today's, and
  -- adds the after value and the change of every cell today's page shows
  if p_view ? 'compare' then
    if p_view ? 'lens' then raise exception 'compare reads today against a request: give the request in compare, not in lens' using errcode = 'UL422'; end if;
    v_after := ledger.grid_view(p_grid, (p_view - 'compare') || jsonb_build_object('lens', p_view->'compare'));
  end if;
  -- decision 207: a lens reads the same leaf facts through unapplied change sets' structure, in the order given (where two
  -- move the same member, the later wins), nothing copied, over the structure date. It reads with the reader's access as it is.
  if p_view ? 'lens' then
    if jsonb_typeof(p_view->'lens'->'with') <> 'array' or jsonb_array_length(p_view->'lens'->'with') = 0 then
      raise exception 'a lens names its change sets in order: {"with": [change set, ...]}' using errcode = 'UL422'; end if;
    begin v_lens := array(select x::uuid from jsonb_array_elements_text(p_view->'lens'->'with') with ordinality j(x, o) order by o);
    exception when invalid_text_representation then raise exception 'a lens names a change set by its id' using errcode = 'UL422'; end;
    if cardinality(v_lens) <> (select count(distinct x) from unnest(v_lens) x) then
      raise exception 'a lens names each change set once' using errcode = 'UL422'; end if;
    select jsonb_agg(jsonb_build_object('change_set', c.change_set_id, 'title', c.title, 'status', c.status) order by array_position(v_lens, c.change_set_id))
    into v_lens_meta from ul.change_set c where c.tenant_id = b.tenant_id and c.application_id = b.application_id and c.change_set_id = any (v_lens)
      and c.status in ('draft', 'submitted', 'approved');
    if coalesce(jsonb_array_length(v_lens_meta), 0) <> cardinality(v_lens) then
      raise exception 'change set % is not an open request of this application',
        (select x from unnest(v_lens) x where not exists (select 1 from ul.change_set c where c.tenant_id = b.tenant_id and c.application_id = b.application_id
                                                           and c.change_set_id = x and c.status in ('draft', 'submitted', 'approved')) limit 1)
        using errcode = 'UL422'; end if;
    perform set_config('ul.lens_cs', array_to_string(v_lens, ','), true);
  else
    perform set_config('ul.lens_cs', '', true);
  end if;
  select body, version into g, v_defv from ul.definition where tenant_id = b.tenant_id and application_id = b.application_id and kind = 'grid' and code = p_grid
     and status = 'active' and tx_to is null;
  if g is null then raise exception 'no grid %', p_grid; end if;
  v_ledger := coalesce(g->>'source', 'ledger') = 'ledger';
  v_hasvar := g ? 'variance';
  -- the axes: the definition's, unless the view pivots them
  for e in select x from jsonb_array_elements(coalesce(g->'rows', '[]')) x union all
           select x from jsonb_array_elements(case jsonb_typeof(g->'columns') when 'array' then g->'columns' when 'string' then jsonb_build_array(g->'columns') else jsonb_build_array('Period') end) x
           union all select x from jsonb_array_elements(coalesce(g->'context', '[]')) x loop
    if jsonb_typeof(e) = 'object' then spec := spec || jsonb_build_object(e->>'dim', e); end if;
  end loop;
  v_rows := array(select case when jsonb_typeof(x) = 'object' then x->>'dim' else x #>> '{}' end from jsonb_array_elements(coalesce(p_view->'rows', g->'rows', '[]')) with ordinality t(x, o) order by o);
  v_cols := array(select case when jsonb_typeof(x) = 'object' then x->>'dim' else x #>> '{}' end
                  from jsonb_array_elements(case jsonb_typeof(coalesce(p_view->'columns', g->'columns')) when 'array' then coalesce(p_view->'columns', g->'columns')
                                            when 'string' then jsonb_build_array(g->'columns') else jsonb_build_array('Period') end) with ordinality t(x, o) order by o);
  v_all := ul.grid_dims(g) || array['Period', 'Scenario', 'Unit'];
  if exists (select 1 from unnest(v_rows || v_cols) x where x <> all (v_all)) then
    raise exception 'grid % may be pivoted only by its own dimensions (%)', p_grid, array_to_string(ul.grid_dims(g), ', '); end if;
  if exists (select 1 from unnest(v_rows) x where x = any (v_cols)) then raise exception 'a dimension is either a row or a column, not both'; end if;
  -- context: the definition's context dimensions not on an axis; the view picks the member
  v_ctx := array(select x->>'dim' from jsonb_array_elements(coalesce(g->'context', '[]')) x where x->>'dim' <> all (v_rows || v_cols));
  -- a dimension the view moved off the axes reads at the member it names, or at its set's first member
  v_ctx := v_ctx || array(select x from unnest(ul.grid_dims(g)) x where x <> all (v_rows || v_cols || v_ctx) and spec ? x and p_view->'context' ? x);
  select p.ends into v_date from ul.period p where p.tenant_id = b.tenant_id and p.grain = 'period' and p.label = coalesce(p_view->>'to', g->>'to', g->>'from');
  v_date := coalesce(v_date, current_date);
  if v_ledger then
    v_cut := coalesce((p_view->>'cut')::bigint, (select max(l.tx) from ul.commit_log l where l.tenant_id = b.tenant_id), 0);
  end if;
  v_flt := '{}';
  foreach d in array v_ctx loop
    declare v_sel text := coalesce(p_view->'context'->>d, spec->d->>'select'); v_lv text[];
    begin
      if v_sel is null then continue; end if;
      if d = 'Scenario' then
        if not (g->'scenarios') ? v_sel then raise exception 'scenario % is not in grid %', v_sel, p_grid; end if;
        v_flt := v_flt || jsonb_build_object('Scenario', jsonb_build_array(v_sel));
      else
        select t.leaves into v_lv from ul.grid_tree(b.application_id, d, jsonb_build_object('set', v_sel) || coalesce((spec->d) - 'set' - 'expand', '{}')
          || coalesce(jsonb_build_object('model', coalesce(g->>'model', g->'writable'->>'model')), '{}'), null, v_date, v_cut) t limit 1;
        v_flt := v_flt || jsonb_build_object(d, to_jsonb(v_lv));
      end if;
      ctxsel := ctxsel || jsonb_build_object(d, v_sel);
    end;
  end loop;
  -- the visible members of each axis dimension that has a set
  create temp table if not exists _gv_node (dim text, code text, ord int, depth int, is_leaf bool, has_children bool, expanded bool, parent text, leaves text[]) on commit drop;
  create temp table if not exists _gv_cell (rk jsonb, ck jsonb, v numeric, st jsonb, h bool) on commit drop;
  truncate _gv_node; truncate _gv_cell;
  foreach d in array v_rows || v_cols loop
    if d in ('Period', 'Scenario', 'Unit') or not spec ? d or not spec->d ? 'set' then continue; end if;
    insert into _gv_node select d, t.* from ul.grid_tree(b.application_id, d, spec->d || coalesce(jsonb_build_object('model', coalesce(g->>'model', g->'writable'->>'model')), '{}'),
                                                         p_view->'expanded'->d, v_date, v_cut) t;
    v_tree := v_tree || d;
  end loop;
  v_acc_tree := 'Account' = any (v_tree) and exists (select 1 from _gv_node n where n.dim = 'Account' and not n.is_leaf);
  if 'Account' = any (v_tree) then
    v_lt := ul.named_tree(b.application_id, (select dim_id from ul.dim where tenant_id = b.tenant_id and application_id = b.application_id and code = 'Account'),
                          coalesce(g->>'model', g->'writable'->>'model'), spec->'Account'->>'hierarchy');   -- decision 177
  end if;
  -- decision 156: every visible member's visible ancestors, each with the weight it adds into it (an account's sign in
  -- its parent; 1 for every other dimension), so the screen can show what a total will be before a save
  create temp table if not exists _gv_up (dim text, code text, up jsonb) on commit drop;
  truncate _gv_up;
  insert into _gv_up
  with recursive a(dim, code, anc) as (
    select n.dim, n.code, n.parent from _gv_node n where n.parent is not null
    union all
    select a.dim, a.code, n.parent from a join _gv_node n on n.dim = a.dim and n.code = a.anc where n.parent is not null)
  select a.dim, a.code, jsonb_object_agg(a.anc, 1)
  from a where exists (select 1 from _gv_node n where n.dim = a.dim and n.code = a.anc)
  group by a.dim, a.code;
  if v_lt is not null then
    -- a whole weight goes out as a whole number, any other as text: the page carries no float (decision 117)
    update _gv_up u set up = (select jsonb_object_agg(e.key, case when coalesce(w.weight, 1) = trunc(coalesce(w.weight, 1)) then to_jsonb(trunc(coalesce(w.weight, 1))::bigint)
                                                             else to_jsonb(w.weight::text) end) from jsonb_each(u.up) e
                              left join ul.member pa on pa.tenant_id = b.tenant_id and pa.code = e.key
                                and pa.dim_id = (select dd.dim_id from ul.dim dd where dd.tenant_id = b.tenant_id and dd.application_id = b.application_id and dd.role = 'account')
                              left join ul.member pd on pd.tenant_id = b.tenant_id and pd.code = u.code and pd.dim_id = pa.dim_id
                              left join ul.closure_lens(v_lt, v_date, v_cut, v_lens) w on w.ancestor_id = pa.member_id and w.descendant_id = pd.member_id)
     where u.dim = 'Account';
  end if;
  -- decision 175: one structure argument. "as_of" rolls every period up through
  -- the tree on one date (the span's end, or {"as_of": date}); "as_is" through today's; "as_was" through the tree in
  -- force at each period's end: the periods are read in groups that share a tree, each group's parents folded over the
  -- leaves they had then, and the groups summed. The rows shown are the tree on the display date either way. Not yet:
  -- a context parent and parent accounts still read the display date's tree, and as_of and as_is hand no history on
  -- by lineage.
  -- the default: as of the span's end, declared on the page. Decision 176's gate (as_was at most 1.3x a one-date read)
  -- measured 1.35x to 1.63x warm and 24x cold (benchmarks/structure, 2026-12-30), so a grid reads as booked only when
  -- asked; consolidation reads as booked
  v_struct := coalesce(p_view->'structure', g->'structure', '"as_of"'::jsonb);
  v_sdate := case when jsonb_typeof(v_struct) = 'object' then (v_struct->>'as_of')::date when v_struct #>> '{}' = 'as_is' then current_date else v_date end;
  if jsonb_typeof(v_struct) = 'object' and v_sdate is null or jsonb_typeof(v_struct) = 'string' and v_struct #>> '{}' not in ('as_was', 'as_of', 'as_is') then
    raise exception 'structure is "as_was", "as_of", "as_is" or {"as_of": date}' using errcode = 'UL422'; end if;
  if v_lens is not null and v_struct #>> '{}' = 'as_was' then
    raise exception 'a lens reads one structure date: ask for as_of or as_is with it' using errcode = 'UL422'; end if;
  create temp table if not exists _gv_lv (ends date, dim text, code text, leaves text[]) on commit drop;
  truncate _gv_lv;
  create temp table if not exists _gv_grp (i int, "from" text, "to" text, ends date) on commit drop;
  truncate _gv_grp;
  create temp table if not exists _gv_leaves0 (dim text, code text, leaves text[]) on commit drop;
  truncate _gv_leaves0;
  insert into _gv_leaves0 select n.dim, n.code, n.leaves from _gv_node n where not n.is_leaf;
  if v_struct #>> '{}' = 'as_was' and exists (select 1 from _gv_node n where not n.is_leaf and n.dim <> 'Account') then
    -- the periods are grouped by the edge set each tree has at their end (decision 176's epochs, one lookup each) and by
    -- the dates the dimension's members change state; each group's tree is then read once
    declare v_lts jsonb := '{}'; v_l int;
    begin
      foreach d in array v_tree loop
        continue when d = 'Account';
        begin
          v_l := ul.named_tree(b.application_id, (select dim_id from ul.dim where tenant_id = b.tenant_id and application_id = b.application_id and code = d),
                               coalesce(spec->d->>'model', g->>'model', g->'writable'->>'model'), spec->d->>'hierarchy');
        exception when sqlstate 'UL422' then v_l := null; end;
        if v_l is not null then v_lts := v_lts || jsonb_build_object(d, v_l); end if;
      end loop;
      insert into _gv_grp
      with per as (select p.label, p.ends from ul.period p join ul.application a on a.tenant_id = p.tenant_id and a.calendar_id = p.calendar_id
                   where a.tenant_id = b.tenant_id and a.application_id = b.application_id and p.grain = 'period'
                     and p.starts >= (select min(p0.starts) from ul.period p0 where p0.tenant_id = b.tenant_id and p0.grain = 'period' and p0.label = coalesce(p_view->>'from', g->>'from'))
                     and p.ends <= (select max(p1.ends) from ul.period p1 where p1.tenant_id = b.tenant_id and p1.grain = 'period' and p1.label = coalesce(p_view->>'to', g->>'to', p_view->>'from', g->>'from'))),
           sig as (select per.label, per.ends,
                          (select string_agg(x.key || ':' || coalesce(encode(ul.closure_epoch(x.value::int, per.ends, v_cut), 'hex'), per.ends::text), '|' order by x.key)
                           from jsonb_each_text(v_lts) x)
                          || ':' || (select count(*) from ul.member_state ms join ul.member mm on mm.tenant_id = ms.tenant_id and mm.member_id = ms.member_id
                                     join ul.dim dd on dd.tenant_id = mm.tenant_id and dd.dim_id = mm.dim_id and dd.application_id = b.application_id and dd.code = any (v_tree)
                                     where ms.tenant_id = b.tenant_id and ms.tx_to is null and lower(ms.valid) <= per.ends) s
                   from per),
           chg as (select sig.*, case when sig.s is distinct from lag(sig.s) over (order by sig.ends) then 1 else 0 end is_new from sig),
           run as (select chg.*, sum(chg.is_new) over (order by chg.ends) grp_no from chg)
      select run.grp_no, (array_agg(run.label order by run.ends))[1], (array_agg(run.label order by run.ends desc))[1], max(run.ends)
      from run group by run.grp_no;
    end;
    -- one tree read per group, at the group's last period's end
    if (select count(*) from _gv_grp) > 1 then
      for r in select x.ends from _gv_grp x loop
        foreach d in array v_tree loop
          continue when d = 'Account';
          insert into _gv_lv select r.ends, d, t.code, t.leaves
            from ul.grid_tree(b.application_id, d, spec->d || coalesce(jsonb_build_object('model', coalesce(g->>'model', g->'writable'->>'model')), '{}'),
                              p_view->'expanded'->d, r.ends, v_cut) t
            where exists (select 1 from _gv_node n where n.dim = d and n.code = t.code and not n.is_leaf);
        end loop;
      end loop;
    else
      truncate _gv_grp;   -- one tree over the whole span: read as the display date's
    end if;
  end if;
  if not exists (select 1 from _gv_grp) then
    insert into _gv_grp values (1, null, null, v_sdate);
    if v_sdate is distinct from v_date then
      foreach d in array v_tree loop
        continue when d = 'Account';
        insert into _gv_lv select v_sdate, d, t.code, t.leaves
          from ul.grid_tree(b.application_id, d, spec->d || coalesce(jsonb_build_object('model', coalesce(g->>'model', g->'writable'->>'model')), '{}'),
                            p_view->'expanded'->d, v_sdate, v_cut) t
          where exists (select 1 from _gv_node n where n.dim = d and n.code = t.code and not n.is_leaf);
      end loop;
    end if;
  end if;
  for v_grp in select to_jsonb(x) from _gv_grp x order by x.i loop
    if exists (select 1 from _gv_lv l where l.ends = (v_grp->>'ends')::date) then
      -- the parents as they stood on that date: a parent with no member under it then reads nothing
      update _gv_node n set leaves = coalesce((select l.leaves from _gv_lv l where l.ends = (v_grp->>'ends')::date and l.dim = n.dim and l.code = n.code), '{}')
        where not n.is_leaf and n.dim <> 'Account';
    end if;
    -- the reads: for every tree dimension (accounts aside) either its visible leaves, or one visible parent folded over its
    -- leaves; one ledger.pivot read per combination, every one at the same commit
    v_calls := '[{}]';
    foreach d in array v_tree loop
      continue when d = 'Account';
      select jsonb_agg(c0 || x) into v_calls from jsonb_array_elements(v_calls) c0 cross join lateral (
        select jsonb_build_object(d, jsonb_build_object('leaves', coalesce(to_jsonb(array_agg(n.code order by n.ord) filter (where n.is_leaf)), '[]'))) x from _gv_node n where n.dim = d
        union all
        select jsonb_build_object(d, jsonb_build_object('parent', n.code, 'leaves', to_jsonb(n.leaves))) from _gv_node n where n.dim = d and not n.is_leaf) z
        where jsonb_array_length(coalesce(z.x->d->'leaves', '[]')) > 0;
    end loop;
    for c in select x from jsonb_array_elements(coalesce(v_calls, '[]')) x loop
      declare f jsonb := v_flt; params jsonb; k text;
      begin
        v_rw := array(select x from unnest(v_rows) x where not (c ? x and c->x ? 'parent'));
        v_cl := array(select x from unnest(v_cols) x where not (c ? x and c->x ? 'parent'));
        for k in select jsonb_object_keys(c) loop f := f || jsonb_build_object(k, c->k->'leaves'); end loop;
        if 'Account' = any (v_tree) then
          f := f || jsonb_build_object('Account', (select to_jsonb(array_agg(distinct l)) from _gv_node n cross join unnest(n.leaves) l where n.dim = 'Account'));
        end if;
        if cardinality(v_cl) = 0 then v_cl := array['Scenario']; end if;
        params := jsonb_build_object('rows', to_jsonb(v_rw), 'columns', to_jsonb(v_cl), 'filters', f)
                  || case when v_ledger then jsonb_build_object('cut', v_cut) else '{}' end
                  || case when v_grp->>'from' is not null then jsonb_build_object('from', v_grp->'from', 'to', v_grp->'to')
                        else case when p_view ? 'from' then jsonb_build_object('from', p_view->'from') else '{}' end
                          || case when p_view ? 'to' then jsonb_build_object('to', p_view->'to') else '{}' end end;
        v_cur := null;
        loop
          for r in select * from ledger.pivot(p_grid, case when v_cur is null then params else jsonb_build_object('cursor', v_cur) end, '[]', 1, 1000) loop
            v_tx := greatest(v_tx, r.as_of_tx); v_hid := coalesce(v_hid, r.hidden_as_of); v_read := r.read_from; v_cur := r.next_cursor;
            insert into _gv_cell
            select r.row_key || coalesce((select jsonb_object_agg(k2, c->k2->>'parent') from jsonb_object_keys(c) k2 where c->k2 ? 'parent' and k2 = any (v_rows)), '{}'),
                   (coalesce((select jsonb_object_agg(v_cl[i], nullif(p, '')) from unnest(string_to_array(cc.key, ' | ')) with ordinality u(p, i) where cc.key <> 'variance'), '{}')
                      -- every column dimension folded to a parent: the read had Scenario as its column, which is not the grid's
                      - case when cardinality(array(select x from unnest(v_cols) x where not (c ? x and c->x ? 'parent'))) = 0 then 'Scenario' else '' end)
                     || coalesce((select jsonb_object_agg(k2, c->k2->>'parent') from jsonb_object_keys(c) k2 where c->k2 ? 'parent' and k2 = any (v_cols)), '{}'),
                   case when jsonb_typeof(cc.value) = 'number' then (cc.value #>> '{}')::numeric end,
                   -- a parent's cell is a total: it is entered by spreading to its children, never typed into
                   coalesce(r.cell_states->cc.key, '{}') || case when c <> '{}' and exists (select 1 from jsonb_object_keys(c) k2 where c->k2 ? 'parent') then
                     jsonb_build_object('via', 'rollup') || case when g ? 'writable' then jsonb_build_object('editable', false, 'why', 'not_at_write_grain') else '{}' end
                     else '{}' end,
                   r.hidden_detail
            from jsonb_each(r.cells) cc where cc.key <> 'variance';
            -- a variance grid: its four measures become columns of their own
            if v_hasvar and r.cells ? 'variance' then
              insert into _gv_cell select r.row_key, jsonb_build_object('Variance', vv.key), case when jsonb_typeof(vv.value) = 'number' then (vv.value #>> '{}')::numeric end,
                     jsonb_build_object('state', case when jsonb_typeof(vv.value) = 'number' then 'value' else 'missing' end, 'via', 'variance'), r.hidden_detail
              from jsonb_each(r.cells->'variance') vv;
            end if;
          end loop;
          exit when v_cur is null;
        end loop;
      end;
    end loop;
    -- decision 175: as_of and as_is hand a leaf that has left the tree its history's successors by lineage shares
    -- (ul.successors, followed to the end of the chain): each of its cells is split over all its successors by largest
    -- remainder, and each piece lands where its successor stands (its leaf row, or the visible parent over it). One
    -- dimension's lineage at a time; a predecessor still in the tree reads as itself.
    if v_struct #>> '{}' <> 'as_was' then
      perform ul.grid_view_lineage(p_grid, v_rows, v_cols, v_tree, v_calls, v_flt, v_sdate, v_cut, v_ledger, v_grp, p_view);
    end if;
  end loop;
  update _gv_node n set leaves = z.leaves from _gv_leaves0 z where z.dim = n.dim and z.code = n.code;
  -- as_was over more than one tree: the same cell read in several groups (periods folded) is their sum
  if (select count(*) from _gv_grp) > 1 then
    create temp table if not exists _gv_sum (rk jsonb, ck jsonb, v numeric, st jsonb, h bool) on commit drop;
    truncate _gv_sum;
    insert into _gv_sum select rk, ck, sum(v), (array_agg(st order by (v is null), st::text))[1]
                                 || case when count(v) > 0 then jsonb_build_object('state', 'value') else '{}' end, bool_or(h)
      from _gv_cell group by rk, ck;
    truncate _gv_cell; insert into _gv_cell select * from _gv_sum;
  end if;
  -- parent accounts: the weighted sum of their leaf accounts, per unit, in the same cell
  if v_acc_tree then
    insert into _gv_cell
    select case when 'Account' = any (v_rows) then x.rk || jsonb_build_object('Account', n.code) else x.rk end,
           case when 'Account' = any (v_cols) then x.ck || jsonb_build_object('Account', n.code) else x.ck end,
           case when bool_and(coalesce(ul.member_prop(m.member_id, 'default_rollup', v_date), 'sum') = 'sum') then ul.round_half_even(sum(x.v * w.weight), 0) end,
           jsonb_build_object('state', case when bool_and(coalesce(ul.member_prop(m.member_id, 'default_rollup', v_date), 'sum') = 'sum') and count(x.v) > 0 then 'value' else 'missing' end,
                              'via', 'rollup', 'hidden', bool_or(x.h))
             || case when g ? 'writable' then jsonb_build_object('editable', false, 'why', 'not_at_write_grain') else '{}' end
             || case when not bool_and(coalesce(ul.member_prop(m.member_id, 'default_rollup', v_date), 'sum') = 'sum') then jsonb_build_object('why', 'accounts_do_not_add') else '{}' end,
           bool_or(x.h)
    from _gv_node n
    join ul.member pm on pm.tenant_id = b.tenant_id and pm.code = n.code
    join ul.dim pd on pd.tenant_id = pm.tenant_id and pd.dim_id = pm.dim_id and pd.application_id = b.application_id and pd.role = 'account'
    join ul.closure_lens(v_lt, v_date, v_cut, v_lens) w on w.ancestor_id = pm.member_id
    join ul.member m on m.tenant_id = b.tenant_id and m.member_id = w.descendant_id
    join (select (case when 'Account' = any (v_rows) then c0.rk - 'Account' else c0.rk end) rk,
                 (case when 'Account' = any (v_cols) then c0.ck - 'Account' else c0.ck end) ck,
                 coalesce(c0.rk->>'Account', c0.ck->>'Account') acc, c0.v, c0.h
          from _gv_cell c0 where coalesce(c0.st->>'via', '') <> 'variance') x on x.acc = m.code
    where n.dim = 'Account' and not n.is_leaf and m.code = any (n.leaves)
    group by 1, 2;
  end if;
  -- rows and columns: tree members in tree order; others in code order (periods by date, scenarios as defined)
  v_sup := coalesce(p_view->>'suppress', g->>'suppress', case when g ? 'writable' then 'none' else 'empty' end);
  -- decision 155: a form shows the rows and columns a person could fill, not only those that hold numbers: every
  -- combination of the visible members of each axis dimension (tree members, the grid's periods, its scenarios) whose
  -- account is one the form takes (or a total over one), each row with the unit its first value will be booked in. Only when every axis dimension has such a list and the
  -- combinations stay within 5000 rows and 400 columns; past that the page says so (empty_rows "capped")
  create temp table if not exists _gv_extra (axis text, k jsonb) on commit drop;
  truncate _gv_extra;
  create temp table if not exists _gv_ok (dim text, code text) on commit drop;
  truncate _gv_ok;
  -- only where the cells' entity is one member (named in the context, or on an axis): elsewhere nobody can type
  if g ? 'writable' and v_sup = 'none'
     and ('Entity' = any (v_rows || v_cols) or jsonb_array_length(coalesce(v_flt->'Entity', '[]')) = 1) then
    select array_agg(p.label order by p.ends) into v_pers from ul.period p join ul.application a on a.tenant_id = p.tenant_id and a.calendar_id = p.calendar_id
     where a.tenant_id = b.tenant_id and a.application_id = b.application_id and p.grain = 'period'
       and p.starts >= (select min(p0.starts) from ul.period p0 where p0.tenant_id = b.tenant_id and p0.label = coalesce(p_view->>'from', g->>'from'))
       and p.ends <= (select max(p1.ends) from ul.period p1 where p1.tenant_id = b.tenant_id and p1.label = coalesce(p_view->>'to', g->>'to', p_view->>'from', g->>'from'));
    -- the members the links allow with the context's entity (decision 74, the same check as a save), per booked tree
    -- dimension: a cost centre of another entity is not a row this entity could fill
    if not 'Entity' = any (v_rows || v_cols) and cardinality(v_pers) > 0 then
      foreach d in array v_tree loop
        continue when d in ('Account', 'Entity');
        insert into _gv_ok select d, vm.member from ledger.valid_members(v_pers[1], jsonb_build_object('Entity', v_flt->'Entity'->>0), d) vm;
        insert into _gv_ok select d, '*' where not exists (select 1 from _gv_ok o where o.dim = d);   -- nothing allowed: no row
      end loop;
    end if;
    foreach ax in array array['r', 'c'] loop
      v_dl := case ax when 'r' then v_rows else v_cols end;
      continue when ax = 'c' and 'Unit' = any (v_cols);
      v_keys := '[{}]'; v_ok := not (ax = 'r' and 'Unit' = any (v_rows));
      foreach d in array v_dl loop
        exit when not v_ok;
        v_vals := case when d = any (v_tree) then array(select n.code from _gv_node n where n.dim = d order by n.ord)
                       when d = 'Period' then v_pers
                       when d = 'Scenario' then array(select jsonb_array_elements_text(coalesce(g->'scenarios', '[]'))) end;
        if coalesce(cardinality(v_vals), 0) = 0 then v_ok := false; exit; end if;
        select jsonb_agg(k0 || jsonb_build_object(d, x)) into v_keys from jsonb_array_elements(v_keys) k0 cross join unnest(v_vals) x;
        if jsonb_array_length(v_keys) > (case ax when 'r' then 5000 else 400 end) then v_ok := false; v_capped := true; end if;
      end loop;
      continue when not v_ok;
      insert into _gv_extra
      select ax, case when ax = 'r' then k0 || coalesce((select jsonb_build_object('Unit', u) from
                   ul.line_unit(ul.role_member(b.application_id, 'entity', coalesce(k0->>'Entity', ctxsel->>'Entity')),
                                -- a total over accounts is shown in the unit of the first account under it that the form takes
                                ul.role_member(b.application_id, 'account', coalesce(
                                  (select l from _gv_node n cross join unnest(n.leaves) with ordinality t(l, o) where n.dim = 'Account' and n.code = k0->>'Account'
                                     and (g->'writable'->'accounts') ? l order by o limit 1), k0->>'Account', ctxsel->>'Account'))) u where u is not null), '{}')
                  else k0 end
      from jsonb_array_elements(v_keys) k0
      where not exists (select 1 from _gv_cell z where (case when ax = 'r' then z.rk else z.ck end) - 'Unit' = k0 - 'Unit')
        -- an account the form takes, or a total over one: a row nobody can fill is not shown empty (it may hold detail
        -- the reader is not cleared for, decision 122)
        and (k0->>'Account' is null or exists (select 1 from _gv_node n where n.dim = 'Account' and n.code = k0->>'Account'
                                                 and n.leaves && array(select jsonb_array_elements_text(g->'writable'->'accounts'))))
        and not exists (select 1 from (select distinct o.dim from _gv_ok o) od where k0 ? od.dim and not exists (
              select 1 from _gv_node n where n.dim = od.dim and n.code = k0->>od.dim and n.leaves && array(select o.code from _gv_ok o where o.dim = od.dim)));
    end loop;
  end if;
  with keys as (select distinct rk from _gv_cell union select k from _gv_extra where axis = 'r'),
  ordd as (
    select k.rk, array(select coalesce((select lpad(n.ord::text, 8, '0') from _gv_node n where n.dim = dd and n.code = k.rk->>dd),
                                       case dd when 'Period' then (select to_char(p.ends, 'YYYYMMDD') || p.grain from ul.period p where p.tenant_id = b.tenant_id and p.label = k.rk->>dd limit 1)
                                               when 'Scenario' then lpad(coalesce((select o::text from jsonb_array_elements_text(g->'scenarios') with ordinality s(x, o) where x = k.rk->>dd), '99'), 8, '0') end,
                                       '~' || coalesce(k.rk->>dd, '')) from unnest(v_rows || array['Unit']) dd) o
    from keys k where v_sup <> 'empty' or exists (select 1 from _gv_cell z where z.rk = k.rk and z.v is not null)),
  cks as (select distinct ck from _gv_cell union select k from _gv_extra where axis = 'c'),
  ordc as (
    select k.ck, array(select coalesce((select lpad(n.ord::text, 8, '0') from _gv_node n where n.dim = dd and n.code = k.ck->>dd),
                                       case dd when 'Period' then (select to_char(p.ends, 'YYYYMMDD') || p.grain from ul.period p where p.tenant_id = b.tenant_id and p.label = k.ck->>dd limit 1)
                                               when 'Scenario' then lpad(coalesce((select o::text from jsonb_array_elements_text(g->'scenarios') with ordinality s(x, o) where x = k.ck->>dd), '99'), 8, '0') end,
                                       '~' || coalesce(k.ck->>dd, '')) from unnest(v_cols || array['Variance', 'Unit']) dd) o
    from cks k),
  rr as (select row_number() over (order by o, rk::text) i, rk from ordd),
  cc as (select row_number() over (order by o, ck::text) j, ck from ordc)
  select count(*)::int into v_total from rr;
  v_sz := least(greatest(coalesce((p_view->>'page_size')::int, (g->>'page_size')::int, 200), 1), 1000);
  with keys as (select distinct rk from _gv_cell union select k from _gv_extra where axis = 'r'),
  ordd as (
    select k.rk, array(select coalesce((select lpad(n.ord::text, 8, '0') from _gv_node n where n.dim = dd and n.code = k.rk->>dd),
                                       case dd when 'Period' then (select to_char(p.ends, 'YYYYMMDD') || p.grain from ul.period p where p.tenant_id = b.tenant_id and p.label = k.rk->>dd limit 1)
                                               when 'Scenario' then lpad(coalesce((select o::text from jsonb_array_elements_text(g->'scenarios') with ordinality s(x, o) where x = k.rk->>dd), '99'), 8, '0') end,
                                       '~' || coalesce(k.rk->>dd, '')) from unnest(v_rows || array['Unit']) dd) o
    from keys k where v_sup <> 'empty' or exists (select 1 from _gv_cell z where z.rk = k.rk and z.v is not null)),
  cks as (select distinct ck from _gv_cell union select k from _gv_extra where axis = 'c'),
  ordc as (
    select k.ck, array(select coalesce((select lpad(n.ord::text, 8, '0') from _gv_node n where n.dim = dd and n.code = k.ck->>dd),
                                       case dd when 'Period' then (select to_char(p.ends, 'YYYYMMDD') || p.grain from ul.period p where p.tenant_id = b.tenant_id and p.label = k.ck->>dd limit 1)
                                               when 'Scenario' then lpad(coalesce((select o::text from jsonb_array_elements_text(g->'scenarios') with ordinality s(x, o) where x = k.ck->>dd), '99'), 8, '0') end,
                                       '~' || coalesce(k.ck->>dd, '')) from unnest(v_cols || array['Variance', 'Unit']) dd) o
    from cks k),
  rr as (select row_number() over (order by o, rk::text) i, rk from ordd),
  pg as (select * from rr where i > (v_page - 1) * v_sz and i <= v_page * v_sz),
  cc as (select row_number() over (order by o, ck::text) j, ck from ordc),
  cell as (select pg.i, cc.j, z.v,
                  coalesce(z.st, case when not g ? 'writable' then null
                    -- decision 155: an empty cell of a form says whether it is open for input, as a cell that holds a number does
                    when exists (select 1 from _gv_node n where not n.is_leaf and ((n.dim = any (v_rows) and n.code = pg.rk->>n.dim) or (n.dim = any (v_cols) and n.code = cc.ck->>n.dim)))
                      then '{"state": "missing", "via": "rollup", "editable": false, "why": "not_at_write_grain"}'::jsonb
                    else ul.grid_cell_state(b.application_id, g, v_cols, v_flt, pg.rk, array_to_string(array(select coalesce(cc.ck->>dd, '') from unnest(v_cols) dd), ' | '),
                                            null, false, false) end) st
             from pg cross join cc left join lateral (select sum(z0.v) v, (array_agg(z0.st))[1] st from _gv_cell z0 where z0.rk = pg.rk and z0.ck = cc.ck) z on true)
  select jsonb_build_object(
    'grid', p_grid, 'version', v_defv, 'title', g->>'title', 'model', g->>'model', 'source', coalesce(g->>'source', 'ledger'),
    'as_of_tx', case when v_ledger then v_cut else nullif(v_tx, 0) end, 'hidden_as_of', v_hid, 'read_from', v_read,
    -- decision 175: the structure the totals were rolled up through, for the context bar's Structure date
    'structure', jsonb_build_object('basis', case when jsonb_typeof(v_struct) = 'object' then 'as_of' else v_struct #>> '{}' end,
                                    'date', case when v_struct #>> '{}' = 'as_was' then null else v_sdate end,
                                    'trees', (select count(*) from _gv_grp), 'with', v_lens_meta),
    'writable', g ? 'writable', 'scenarios', coalesce(g->'scenarios', '[]'),
    'context', coalesce((select jsonb_agg(jsonb_build_object('dim', x, 'member', ctxsel->>x, 'set', spec->x->'set')) from unnest(v_ctx) x), '[]'),
    'axes', jsonb_build_object('rows', to_jsonb(v_rows), 'columns', to_jsonb(v_cols),
                               'movable', to_jsonb(array(select x from unnest(ul.grid_dims(g)) x where spec ? x or x = any (v_rows || v_cols)))),
    'page', v_page, 'page_size', v_sz, 'total_rows', v_total,
    'rows', coalesce((select jsonb_agg(jsonb_build_object('key', pg.rk,
               'nodes', coalesce((select jsonb_object_agg(n.dim, jsonb_build_object('depth', n.depth, 'leaf', n.is_leaf, 'children', n.has_children, 'expanded', n.expanded)
                                                         || coalesce((select jsonb_build_object('up', u.up) from _gv_up u where u.dim = n.dim and u.code = n.code), '{}'))
                                  from _gv_node n where n.dim = any (v_rows) and n.code = pg.rk->>n.dim), '{}')) order by pg.i) from pg), '[]'),
    'columns', coalesce((select jsonb_agg(jsonb_build_object('key', cc.ck,
               'nodes', coalesce((select jsonb_object_agg(n.dim, jsonb_build_object('depth', n.depth, 'leaf', n.is_leaf, 'children', n.has_children, 'expanded', n.expanded)
                                                         || coalesce((select jsonb_build_object('up', u.up) from _gv_up u where u.dim = n.dim and u.code = n.code), '{}'))
                                  from _gv_node n where n.dim = any (v_cols) and n.code = cc.ck->>n.dim), '{}')) order by cc.j) from cc), '[]'),
    'values', coalesce((select jsonb_agg(rw order by i) from (select i, jsonb_agg(case when v is not null then to_jsonb(v::text) else 'null'::jsonb end order by j) rw from cell group by i) q), '[]'),
    'states', coalesce((select jsonb_agg(rw order by i) from (select i, jsonb_agg(coalesce(st, jsonb_build_object('state', 'missing')) order by j) rw from cell group by i) q), '[]'),
    'units', coalesce((select jsonb_object_agg(u.code, jsonb_build_object('scale', u.scale, 'kind', u.kind)) from ul.unit u where u.tenant_id = b.tenant_id
                       and u.code in (select z.rk->>'Unit' from _gv_cell z union select z.ck->>'Unit' from _gv_cell z union select e.k->>'Unit' from _gv_extra e)), '{}'),
    'empty_rows', case when not g ? 'writable' or v_sup <> 'none' then 'not_shown' when v_capped then 'capped' else 'shown' end)
  into out
  from (select 1) one;
  perform set_config('ul.lens_cs', '', true);
  if v_after is not null then
    out := out || jsonb_build_object('compare', (
      with tr as (select x.i, x.e->'key' k from jsonb_array_elements(out->'rows') with ordinality x(e, i)),
           tc as (select y.j, y.e->'key' k from jsonb_array_elements(out->'columns') with ordinality y(e, j)),
           ar as (select x.i, x.e->'key' k from jsonb_array_elements(v_after->'rows') with ordinality x(e, i)),
           ac as (select y.j, y.e->'key' k from jsonb_array_elements(v_after->'columns') with ordinality y(e, j)),
           av as (select ar.k rk, ac.k ck, v_after->'values'->((ar.i - 1)::int)->((ac.j - 1)::int) v from ar cross join ac),
           tv as (select tr.i, tc.j, out->'values'->((tr.i - 1)::int)->((tc.j - 1)::int) today, coalesce(av.v, 'null') after
                  from tr cross join tc left join av on av.rk = tr.k and av.ck = tc.k)
      select jsonb_build_object('with', v_after->'structure'->'with',
        'after', coalesce((select jsonb_agg(q.rw order by q.i) from (select tv.i, jsonb_agg(tv.after order by tv.j) rw from tv group by tv.i) q), '[]'),
        -- the change where both sides have a value; a missing side is never read as zero
        'change', coalesce((select jsonb_agg(q.rw order by q.i) from (select tv.i, jsonb_agg(case when jsonb_typeof(tv.today) = 'string' and jsonb_typeof(tv.after) = 'string'
                    then to_jsonb(((tv.after #>> '{}')::numeric - (tv.today #>> '{}')::numeric)::text) else 'null'::jsonb end order by tv.j) rw from tv group by tv.i) q), '[]'),
        'cells_changed', (select count(*) from tv where tv.today is distinct from tv.after),
        'rows_only_after', coalesce((select jsonb_agg(ar.k) from ar where not exists (select 1 from tr where tr.k = ar.k)), '[]'))));
  end if;
  return out;
end $$;

-- Decision 148: what a screen needs to build a grid for any application, read from the application itself: its
-- dimensions (role, sensitivity, hierarchies), scenarios in order, periods, units with their scale, and the grids
-- (definition kind grid) the caller may open. Nothing here is a number of record
create function ledger.grid_model() returns jsonb language plpgsql security definer set search_path = pg_catalog, ul, pg_temp as $$
declare b ul.login_binding := ul.bind_login();
begin
  return jsonb_build_object(
    'application', (select code from ul.application where tenant_id = b.tenant_id and application_id = b.application_id),
    'dimensions', coalesce((select jsonb_agg(jsonb_build_object('code', d.code, 'role', d.role, 'sensitivity', d.sensitivity,
                    'hierarchies', coalesce((select jsonb_agg(lt.code order by lt.code) from ul.link_type lt where lt.tenant_id = d.tenant_id
                                              and lt.semantic = 'hierarchy' and lt.from_dim_id = d.dim_id and lt.to_dim_id = d.dim_id), '[]'))
                    order by d.code) from ul.dim d where d.tenant_id = b.tenant_id and d.application_id = b.application_id and ul.cleared(d.sensitivity)), '[]'),
    'scenarios', coalesce((select jsonb_agg(jsonb_build_object('code', s.code, 'class', s.scenario_class) order by s.scenario_id) from ul.scenario s
                           where s.tenant_id = b.tenant_id and s.application_id = b.application_id), '[]'),
    'periods', coalesce((select jsonb_agg(jsonb_build_object('label', p.label, 'grain', p.grain, 'starts', p.starts, 'ends', p.ends) order by p.ends, p.grain)
                         from ul.period p where p.tenant_id = b.tenant_id), '[]'),
    'units', coalesce((select jsonb_object_agg(u.code, jsonb_build_object('scale', u.scale, 'kind', u.kind)) from ul.unit u where u.tenant_id = b.tenant_id), '{}'),
    'grids', coalesce((select jsonb_agg(jsonb_build_object('code', x.code, 'title', coalesce(x.body->>'title', x.code), 'source', coalesce(x.body->>'source', 'ledger'),
                         'model', x.body->>'model', 'form', x.body ? 'writable', 'version', x.version) order by x.code)
                       from ul.definition x where x.tenant_id = b.tenant_id and x.application_id = b.application_id and x.kind = 'grid' and x.status = 'active' and x.tx_to is null), '[]'));
end $$;

-- Decision 184: members have labels. A code never changes; a label set (name, short name, one per language, one per
-- source system) is a dated attribute whose definition has the role label, unique within its set and dimension on any
-- date (case ignored) among live values: ul.member_label_unique refuses a second member with the same label.
alter table attr_definition add column role text check (role in ('label'));
create index member_attr_label on member_attr (tenant_id, attr_id, (lower(value #>> '{}'))) where tx_to is null;
create function ul.member_label_unique() returns trigger language plpgsql as $$
declare bad record;
begin
  select n.member_id, o.member_id other, a.code set_code, n.value #>> '{}' lbl, lower(n.valid * o.valid) d into bad
  from new_rows n
  join ul.attr_definition a on a.tenant_id = n.tenant_id and a.attr_id = n.attr_id and a.role = 'label'
  join ul.member_attr o on o.tenant_id = n.tenant_id and o.attr_id = n.attr_id and o.member_id <> n.member_id and o.tx_to is null
    and lower(o.value #>> '{}') = lower(n.value #>> '{}') and o.valid && n.valid
  where n.tx_to is null
  limit 1;
  if bad.member_id is not null then
    raise exception 'the label "%" in set % is %''s already on % (decision 184): a label names one member of its dimension on a date',
      bad.lbl, bad.set_code, ul.member_code(bad.other), coalesce(bad.d::text, 'every date') using errcode = 'UL422'; end if;
  return null;
end $$;
create trigger member_label_unique after insert on member_attr referencing new table as new_rows
  for each statement execute function ul.member_label_unique();

-- a member's label in one set on a date (null when it has none)
create function ul.member_label(p_member int, p_set text, p_date date default current_date) returns text language sql stable as $$
  select ma.value #>> '{}' from ul.member_attr ma
  join ul.attr_definition a on a.tenant_id = ma.tenant_id and a.attr_id = ma.attr_id and a.role = 'label' and a.code = p_set
  where ma.tenant_id = ul.t() and ma.member_id = p_member and ma.tx_to is null and ma.valid @> p_date limit 1 $$;

-- Decision 185: any tree exports and imports through a diff.
-- A member named in a file: its code, or else its label in any label set on the date (decision 184); null when no
-- member, or more than one, answers to it
create function ul.member_by_name(p_dim int, p_name text, p_date date) returns int language sql stable as $$
  select coalesce(
    (select m.member_id from ul.member m where m.tenant_id = ul.t() and m.dim_id = p_dim and m.code = p_name),
    (select min(ma.member_id) from ul.member_attr ma join ul.attr_definition a on a.tenant_id = ma.tenant_id and a.attr_id = ma.attr_id
       and a.role = 'label' and a.dim_id = p_dim
     where ma.tenant_id = ul.t() and ma.tx_to is null and ma.valid @> p_date and lower(ma.value #>> '{}') = lower(p_name)
     having count(distinct ma.member_id) = 1)) $$;

-- The tree as of a date and a commit, parent-child with each member's depth, path from its root, place and label
create function ul.structure_export(p_app int, p_tree text, p_date date default current_date, p_tx bigint default null, p_labels text default null)
returns table (member text, parent text, depth int, path text[], sort int, label text) language sql stable as $$
  with recursive lk as materialized (
    select l.from_member_id c, l.to_member_id p, coalesce(k.sort, 0) srt from ul.links_at(coalesce(p_date, current_date), p_tx) l
    left join ul.link k on k.tenant_id = ul.t() and k.link_id = l.link_id
    where l.link_type_id = ul.lt(p_app, p_tree)
    union all   -- decision 182: a derived tree's edges
    select d.child, d.parent, 0 from ul.derived_edges(ul.lt(p_app, p_tree), coalesce(p_date, current_date), p_tx) d where ul.is_derived_tree(ul.lt(p_app, p_tree))),
  w(id, par, depth, path, srt, ord) as (
    select r.p, null::int, 0, array[ul.member_code(r.p)], 0, array[lpad('0', 6, '0') || ul.member_code(r.p)]
    from (select distinct p from lk where p not in (select c from lk)) r
    union all
    select lk.c, w.id, w.depth + 1, w.path || ul.member_code(lk.c), lk.srt, w.ord || (lpad((lk.srt + 40000)::text, 6, '0') || ul.member_code(lk.c))
    from w join lk on lk.p = w.id where w.depth < 64)
  select ul.member_code(w.id), ul.member_code(w.par), w.depth, w.path, w.srt,
         case when p_labels is not null then ul.member_label(w.id, p_labels, coalesce(p_date, current_date)) end
  from w order by w.ord $$;

-- A file's tree (parent-child rows {"member", "parent"}, names matched by code or label) diffed against the tree on the
-- file's date into one change request: a member whose parent differs moves, a new member is added as proposed with its
-- link, a member the file puts at the top loses its parent, and with p_absent 'end' a member the file leaves out leaves
-- the tree. Unchanged rows stage nothing. Returns the change set and what it holds.
create function ul.structure_import(p_app int, p_tree text, p_date date, p_rows jsonb, p_title text, p_actor uuid, p_absent text default 'keep')
returns jsonb language plpgsql as $$
declare v_lt int := ul.lt(p_app, p_tree); v_dim int; cs uuid; r record; v_child int; v_par int; v_now int; v_link bigint;
        moved text[] := '{}'; added text[] := '{}'; topped text[] := '{}'; ended text[] := '{}'; seen int[] := '{}'; v_new text[] := '{}';
begin
  if v_lt is null then raise exception 'no tree %', p_tree using errcode = 'UL422'; end if;
  if p_absent not in ('keep', 'end') then raise exception 'absent members are kept or ended' using errcode = 'UL422'; end if;
  select from_dim_id into v_dim from ul.link_type where tenant_id = ul.t() and link_type_id = v_lt;
  if jsonb_typeof(p_rows) <> 'array' or jsonb_array_length(p_rows) = 0 then raise exception 'a structure file has rows' using errcode = 'UL422'; end if;
  cs := ul.cs_open(p_app, 'structure', coalesce(nullif(btrim(p_title), ''), 'Import of ' || p_tree), p_date, p_actor);
  -- the names no member answers to are new members of the dimension
  v_new := array(select distinct x->>'member' from jsonb_array_elements(p_rows) x where ul.member_by_name(v_dim, x->>'member', p_date) is null);
  for r in select x->>'member' nm, nullif(x->>'parent', '') pn from jsonb_array_elements(p_rows) x loop
    v_child := ul.member_by_name(v_dim, r.nm, p_date);
    v_par := case when r.pn is null then null else ul.member_by_name(v_dim, r.pn, p_date) end;
    if r.pn is not null and v_par is null and not r.pn = any (v_new) then
      raise exception 'row %: parent % is not a member of the tree''s dimension and no row adds it', r.nm, r.pn using errcode = 'UL422'; end if;
    if v_child is null then
      perform ul.ci_stage(cs, 'member', 'add', jsonb_build_object('dim', (select code from ul.dim where tenant_id = ul.t() and dim_id = v_dim), 'code', r.nm),
                          '{"state": "proposed"}', 'import of ' || p_tree, p_actor);
      if r.pn is not null then
        begin
          perform ul.ci_stage(cs, 'link', 'add', jsonb_build_object('type', p_tree, 'from', r.nm, 'to', r.pn), '{}', 'import of ' || p_tree, p_actor);
        exception when sqlstate 'UL422' then
          raise exception 'row %: % takes a new member only in a change set that adds it first; this tree is under change control', r.nm, p_tree using errcode = 'UL422';
        end;
      end if;
      added := added || r.nm; continue;
    end if;
    seen := seen || v_child;
    select l.to_member_id, l.link_id into v_now, v_link from ul.links_at(p_date) l where l.link_type_id = v_lt and l.from_member_id = v_child limit 1;
    if v_par is null and r.pn is not null then
      raise exception 'row %: % under a member the same file adds is not supported yet; import the new member first', r.nm, r.pn using errcode = 'UL422'; end if;
    if v_par is not distinct from v_now then continue; end if;
    if v_par is null then
      perform ul.cs_end(cs, v_link); topped := topped || r.nm;
    else
      perform ul.cs_move(cs, p_tree, v_child, v_par); moved := moved || r.nm;
    end if;
  end loop;
  if p_absent = 'end' then
    for r in select l.link_id, l.from_member_id from ul.links_at(p_date) l where l.link_type_id = v_lt
             and l.from_member_id <> all (seen) and l.from_member_id <> all (array(select ul.member_by_name(v_dim, x->>'parent', p_date)
                                                                               from jsonb_array_elements(p_rows) x where x->>'parent' is not null)) loop
      perform ul.cs_end(cs, r.link_id); ended := ended || ul.member_code(r.from_member_id);
    end loop;
  end if;
  return jsonb_build_object('change_set', cs, 'changes', cardinality(moved) + cardinality(added) + cardinality(topped) + cardinality(ended),
                            'moved', to_jsonb(moved), 'added', to_jsonb(added), 'to_top', to_jsonb(topped), 'ended', to_jsonb(ended));
end $$;

create function ledger.structure_export(p_tree text, p_date date default null, p_tx bigint default null, p_labels text default null)
returns table (member text, parent text, depth int, path text[], sort int, label text)
language plpgsql security definer set search_path = pg_catalog, ul, pg_temp as $$
declare b ul.login_binding := ul.bind_login(); v_sens text;
begin
  select d.sensitivity into v_sens from ul.link_type t join ul.dim d on d.tenant_id = t.tenant_id and d.dim_id = t.from_dim_id
  where t.tenant_id = b.tenant_id and t.link_type_id = ul.lt(b.application_id, p_tree) and t.semantic = 'hierarchy';
  if v_sens is null then raise exception 'no tree %', p_tree using errcode = 'UL404'; end if;
  if not ul.cleared(v_sens) then raise exception 'tree % is of % data; this caller may not export it', p_tree, v_sens using errcode = 'UL403'; end if;
  return query select * from ul.structure_export(b.application_id, p_tree, p_date, p_tx, coalesce(p_labels, ul.reader_label_set(b.principal_id)));
end $$;

create function ledger.structure_import(p_tree text, p_date date, p_rows jsonb, p_title text default null, p_absent text default 'keep')
returns jsonb language plpgsql security definer set search_path = pg_catalog, ul, pg_temp as $$
declare b ul.login_binding := ul.bind_login();
begin
  perform ul.cs_drafter(b);
  if not exists (select 1 from ul.link_type t where t.tenant_id = b.tenant_id and t.link_type_id = ul.lt(b.application_id, p_tree) and t.semantic = 'hierarchy') then
    raise exception 'no tree %', p_tree using errcode = 'UL404'; end if;
  return ul.structure_import(b.application_id, p_tree, coalesce(p_date, current_date), p_rows, p_title, b.principal_id, p_absent);
end $$;

-- Decision 186's screens (dimensions step DH5, section 19.17): the Structure workspace reads three things. The
-- dimension list: each dimension, its members, label sets and trees with their coverage. A member's page: its state,
-- labels and attributes with their dates, and its parent in each tree with every dated placement. And a compare of one
-- tree on two dates: each member whose parent differs, or that is in one and not the other.
create function ul.structure_compare(p_app int, p_tree text, p_from date, p_to date, p_tx bigint default null)
returns table (member text, before text, after text, change text) language sql stable as $$
  with a as (select e.member, e.parent from ul.structure_export(p_app, p_tree, p_from, p_tx) e),
       b as (select e.member, e.parent from ul.structure_export(p_app, p_tree, p_to, p_tx) e)
  select coalesce(a.member, b.member), a.parent, b.parent,
         case when a.member is null then 'added' when b.member is null then 'removed' else 'moved' end
  from a full join b on b.member = a.member
  where a.member is null or b.member is null or a.parent is distinct from b.parent
  order by 4, 1 $$;

create function ledger.structure_compare(p_tree text, p_from date, p_to date, p_tx bigint default null)
returns table (member text, before text, after text, change text)
language plpgsql security definer set search_path = pg_catalog, ul, pg_temp as $$
declare b ul.login_binding := ul.bind_login(); v_sens text;
begin
  select d.sensitivity into v_sens from ul.link_type t join ul.dim d on d.tenant_id = t.tenant_id and d.dim_id = t.from_dim_id
  where t.tenant_id = b.tenant_id and t.link_type_id = ul.lt(b.application_id, p_tree) and t.semantic = 'hierarchy';
  if v_sens is null then raise exception 'no tree %', p_tree using errcode = 'UL404'; end if;
  if not ul.cleared(v_sens) then raise exception 'tree % is of % data; this caller may not read it', p_tree, v_sens using errcode = 'UL403'; end if;
  return query select * from ul.structure_compare(b.application_id, p_tree, p_from, p_to, p_tx);
end $$;

create function ledger.structure_dimensions(p_date date default null) returns jsonb
language plpgsql security definer set search_path = pg_catalog, ul, pg_temp as $$
declare b ul.login_binding := ul.bind_login(); d date := coalesce(p_date, current_date);
begin
  return coalesce((select jsonb_agg(jsonb_build_object('code', dm.code, 'role', dm.role,
      'members', (select count(*) from ul.member m where m.tenant_id = dm.tenant_id and m.dim_id = dm.dim_id),
      'label_sets', coalesce((select jsonb_agg(a.code order by a.code) from ul.attr_definition a
                              where a.tenant_id = dm.tenant_id and a.dim_id = dm.dim_id and a.role = 'label'), '[]'),
      'trees', coalesce((select jsonb_agg(jsonb_build_object('code', lt.code, 'derived', lt.derived_attrs is not null,
                           'coverage', ul.tree_coverage(lt.link_type_id),
                           'members', (select count(*) from ul.structure_export(b.application_id, lt.code, d) e),
                           'outside', (select count(*) from ul.tree_outside(lt.link_type_id, d)))
                         order by lt.code) from ul.link_type lt
                         where lt.tenant_id = dm.tenant_id and lt.application_id = dm.application_id and lt.semantic = 'hierarchy'
                           and lt.from_dim_id = dm.dim_id and lt.to_dim_id = dm.dim_id), '[]'))
    order by dm.code) from ul.dim dm
    where dm.tenant_id = b.tenant_id and dm.application_id = b.application_id and dm.role <> 'derived' and ul.cleared(dm.sensitivity)), '[]');
end $$;

create function ledger.member_page(p_dim text, p_code text, p_date date default null) returns jsonb
language plpgsql security definer set search_path = pg_catalog, ul, pg_temp as $$
declare b ul.login_binding := ul.bind_login(); d date := coalesce(p_date, current_date); v_dim int; v_sens text; v_m int;
begin
  select dm.dim_id, dm.sensitivity into v_dim, v_sens from ul.dim dm where dm.tenant_id = b.tenant_id and dm.application_id = b.application_id and dm.code = p_dim;
  if v_dim is null then raise exception 'no dimension %', p_dim using errcode = 'UL404'; end if;
  if not ul.cleared(v_sens) then raise exception 'dimension % is of % data; this caller may not read it', p_dim, v_sens using errcode = 'UL403'; end if;
  select m.member_id into v_m from ul.member m where m.tenant_id = b.tenant_id and m.dim_id = v_dim and m.code = p_code;
  if v_m is null then raise exception '% is not a member of %', p_code, p_dim using errcode = 'UL404'; end if;
  return jsonb_build_object('dimension', p_dim, 'code', p_code, 'date', d, 'state', ul.state_at(v_m, d),
    'labels', coalesce((select jsonb_object_agg(a.code, ma.value #>> '{}') from ul.attr_definition a
                        join ul.member_attr ma on ma.tenant_id = a.tenant_id and ma.attr_id = a.attr_id and ma.member_id = v_m and ma.tx_to is null and ma.valid @> d
                        where a.tenant_id = b.tenant_id and a.dim_id = v_dim and a.role = 'label'), '{}'),
    -- attributes the reader is cleared for, every dated value
    'attributes', coalesce((select jsonb_agg(jsonb_build_object('attribute', a.code, 'value', ma.value, 'from', lower(ma.valid), 'to', upper(ma.valid),
                              'in_force', ma.valid @> d) order by a.code, lower(ma.valid) nulls first)
                            from ul.attr_definition a join ul.member_attr ma on ma.tenant_id = a.tenant_id and ma.attr_id = a.attr_id and ma.member_id = v_m and ma.tx_to is null
                            where a.tenant_id = b.tenant_id and a.dim_id = v_dim and a.role is distinct from 'label' and ul.cleared(a.sensitivity)), '[]'),
    -- its parent in each tree on the date, and every dated placement it has had
    'trees', coalesce((select jsonb_agg(jsonb_build_object('tree', lt.code, 'derived', lt.derived_attrs is not null,
                         'parent', (select e.parent from ul.structure_export(b.application_id, lt.code, d) e where e.member = p_code limit 1),
                         'children', (select count(*) from ul.structure_export(b.application_id, lt.code, d) e where e.parent = p_code),
                         'placements', coalesce((select jsonb_agg(jsonb_build_object('parent', ul.member_code(l.to_member_id), 'from', lower(l.valid), 'to', upper(l.valid))
                                                  order by lower(l.valid) nulls first)
                                                 from ul.link l where l.tenant_id = b.tenant_id and l.link_type_id = lt.link_type_id and l.from_member_id = v_m
                                                   and l.tx_to is null and l.change_set_id is null), '[]'))
                       order by lt.code) from ul.link_type lt
                       where lt.tenant_id = b.tenant_id and lt.application_id = b.application_id and lt.semantic = 'hierarchy'
                         and lt.from_dim_id = v_dim and lt.to_dim_id = v_dim), '[]'),
    -- open change requests that touch it
    'requests', coalesce((select jsonb_agg(jsonb_build_object('change_set', cs.change_set_id, 'title', cs.title, 'status', cs.status) order by cs.title)
                          from ul.change_set cs where cs.tenant_id = b.tenant_id and cs.status in ('draft', 'submitted', 'approved')
                            and (exists (select 1 from ul.change_item ci where ci.tenant_id = cs.tenant_id and ci.change_set_id = cs.change_set_id
                                           and ci.object_key->>'code' = p_code and ci.object_key->>'dim' = p_dim)
                                 or exists (select 1 from ul.link l where l.tenant_id = cs.tenant_id and l.change_set_id = cs.change_set_id
                                              and (l.from_member_id = v_m or l.to_member_id = v_m)))), '[]'));
end $$;

-- Decision 184: the reader's own label set, kept on their principal and used wherever a read asks for no set
alter table principal add column label_set text;
drop trigger principal_guard on principal;
create trigger principal_guard before update or delete on principal
  for each row execute function ul.only_columns('display_name', 'active', 'clearance', 'label_set');

create function ledger.set_label_set(p_set text) returns text language plpgsql security definer
set search_path = pg_catalog, ul, pg_temp as $$
declare b ul.login_binding := ul.bind_login();
begin
  if p_set is not null and not exists (select 1 from ul.attr_definition a join ul.dim d on d.tenant_id = a.tenant_id and d.dim_id = a.dim_id
                                       where a.tenant_id = b.tenant_id and d.application_id = b.application_id and a.code = p_set and a.role = 'label') then
    raise exception 'no label set % in this application', p_set using errcode = 'UL422'; end if;
  update ul.principal set label_set = p_set where tenant_id = b.tenant_id and principal_id = b.principal_id;
  return p_set;
end $$;
create function ul.reader_label_set(p_principal uuid) returns text language sql stable as $$
  select label_set from ul.principal where tenant_id = ul.t() and principal_id = p_principal $$;

-- Decision 148: members of one dimension for a picker: the children of a parent (the top of the hierarchy without
-- one), or the members whose code contains the text searched, each with its parent, whether it has children and its
-- place (the hierarchy link's sort, then code). A dimension above the caller's clearance is refused.
-- Decision 184: each with its label in the reader's set (p_labels) on the date (today by default); a search matches
-- the code or a label of any set on that date
create function ledger.members(p_dim text, p_parent text default null, p_search text default null, p_hierarchy text default null,
                               p_labels text default null, p_date date default null)
returns table (code text, parent text, has_children bool, ord int, label text)
language plpgsql security definer set search_path = pg_catalog, ul, pg_temp as $$
#variable_conflict use_column
declare b ul.login_binding := ul.bind_login(); v_dim int; v_sens text; v_lt int; v_date date := coalesce(p_date, current_date);
begin
  p_labels := coalesce(p_labels, ul.reader_label_set(b.principal_id));   -- decision 184: the reader's own set when none is asked
  select d.dim_id, d.sensitivity into v_dim, v_sens from ul.dim d where d.tenant_id = b.tenant_id and d.application_id = b.application_id and d.code = p_dim;
  if v_dim is null then raise exception 'no dimension %', p_dim; end if;
  if not ul.cleared(v_sens) then raise exception 'dimension % is % data; this caller may not list its members', p_dim, v_sens; end if;
  v_lt := ul.named_tree(b.application_id, v_dim, null, p_hierarchy);   -- decision 177
  return query
  with e as (select l.from_member_id child, l.to_member_id par, l.sort from ul.link l
             where l.tenant_id = b.tenant_id and l.link_type_id = v_lt and l.tx_to is null and l.change_set_id is null and l.valid @> v_date),
  m as (select mm.member_id, mm.code, (select ul.member_code(e.par) from e where e.child = mm.member_id limit 1) par,
               coalesce((select e.sort from e where e.child = mm.member_id limit 1), 0) srt,
               exists (select 1 from e where e.par = mm.member_id) kids
        from ul.member mm where mm.tenant_id = b.tenant_id and mm.dim_id = v_dim)
  select m.code, m.par, m.kids, (row_number() over (order by m.srt, m.code))::int,
         case when p_labels is not null then ul.member_label(m.member_id, p_labels, v_date) end
  from m
  where case when p_search is not null then position(lower(p_search) in lower(m.code)) > 0
                or exists (select 1 from ul.member_attr ma join ul.attr_definition a on a.tenant_id = ma.tenant_id and a.attr_id = ma.attr_id and a.role = 'label'
                           where ma.tenant_id = b.tenant_id and ma.member_id = m.member_id and ma.tx_to is null and ma.valid @> v_date
                             and position(lower(p_search) in lower(ma.value #>> '{}')) > 0)
             when p_parent is not null then m.par = p_parent else m.par is null end
  order by m.srt, m.code limit 500;
end $$;

-- Decision 149: a grid save by new values. Each cell names its row and column keys (a member per dimension; Period and
-- Scenario among them or in the context) and the value the person typed, as text in minor units, or null for empty.
-- The database works the change: the value the cell held at the commit the screen read (read_at) is subtracted, and
-- the difference is booked through ledger.submit_form, so every check of a form applies (writable account, scenario,
-- scope, locks, combinations). A cell whose value is unchanged books nothing. A refusal names the cell of this request.
-- Decision 154: empty means empty, never 0. A cell sent as null is cleared: the live input of the form's model at the
-- cell (kind input, spread, driver or override; every claim whose keys match what the cell names) is retracted through
-- ledger.submit's retract, so the cell reads missing again, as it did before anyone typed into it. A cell that also
-- holds numbers that were not typed into this form (a load, a journal, a rule, another model's input) cannot be made
-- empty and is refused (type 0 to offset them instead), as is a cell holding detail the caller is not cleared for. A
-- save that both types and clears writes two commits in one transaction (the input, then the retraction, request id
-- derived from the save's), and returns the later; a retry of the same request returns it without checking again.
-- Decision 163: the one door. Every cell's edit key (scenario, entity, account) is locked, all at once and sorted,
-- before anything is read, with read_at or without it, so two saves of one cell run one after the other and the second
-- works its change from what the first left: two saves without read_at end at the value one of them typed, never their
-- sum. Without read_at the change is worked from what the cell holds now, under the lock (a service's save, never a
-- blind change); the gateway always sends read_at.
-- Decision 164: with read_at, a cell that anything changed after it is a conflict (decision 96), checked for every cell,
-- typed or cleared, under the same locks, before the change is worked: nothing is saved, and the refusal's DETAIL lists
-- each conflicting cell with what it held at read_at, what it holds now and who changed it last (ul.raise_read_conflicts).
create function ledger.submit_grid(p_request uuid, p_grid text, p_cells jsonb, p_read_at bigint default null, p_context jsonb default '{}')
returns bigint language plpgsql security definer set search_path = pg_catalog, ul, pg_temp as $$
declare b ul.login_binding := ul.bind_login(); g jsonb; x jsonb; i int := 0; k jsonb; lines jsonb := '[]'; map int[] := '{}';
        clears jsonb := '[]'; cmap int[] := '{}'; ids jsonb := '[]'; v_req2 uuid := md5(p_request::text || ':clear')::uuid;
        places jsonb := '[]'; flts jsonb := '[]'; info jsonb := '[]';
        v_sc text; v_per text; v_ent text; v_acc text; v_dims jsonb; v_new numeric; v_old numeric; v_tx bigint; v_tx2 bigint;
        msg text; st text; dt text; m text[]; f ul.claim; v_mine bigint[]; v_all int; v_seen int; v_other int; v_caller text := current_setting('ul.clearance', true);
begin
  -- decision 236: with no grid, a save from Explore: each cell names its model (Model in its key), or goes to the model
  -- its measure is typed into; ledger.submit_form checks the measure is an input there
  if p_grid is null then
    g := jsonb_build_object('explore', true, 'writable', '{}'::jsonb);
  else
    select body into g from ul.definition where tenant_id = b.tenant_id and application_id = b.application_id and kind = 'grid' and code = p_grid
       and status = 'active' and tx_to is null;
    if g is null then raise exception 'no grid %', p_grid; end if;
    if not g ? 'writable' then raise exception 'grid % is not a form', p_grid; end if;
  end if;
  -- a retry of a save already made returns its commit (decision 54)
  select max(r.tx) into v_tx from ul.receipt r where r.tenant_id = b.tenant_id and r.request_id in (p_request, v_req2);
  if v_tx is not null then return v_tx; end if;
  perform ul.check_cells_cap(p_cells, 'cells');
  -- each cell's place, checked, before anything is read
  for x in select * from jsonb_array_elements(p_cells) loop
    i := i + 1;
    k := coalesce(p_context, '{}') || coalesce(x->'row', '{}') || coalesce(x->'column', '{}');
    v_sc := coalesce(k->>'Scenario', case when jsonb_array_length(g->'scenarios') = 1 then g->'scenarios'->>0 end);
    v_per := k->>'Period'; v_ent := k->>'Entity'; v_acc := k->>'Account';
    if v_sc is null or v_per is null or v_ent is null or v_acc is null then
      raise exception 'cell %: a value is typed at a scenario, period, entity and account (spread a total to its children instead)', i; end if;
    if x->'value' is null or jsonb_typeof(x->'value') not in ('string', 'null') or (jsonb_typeof(x->'value') = 'string' and x->>'value' !~ '^-?\d+$') then
      raise exception 'cell %: the value is text of a whole number in minor units, or null', i; end if;
    v_dims := k - 'Scenario' - 'Period' - 'Entity' - 'Account' - 'Unit' - 'Variance' - 'Model';
    places := places || jsonb_build_array(jsonb_build_object('scenario', v_sc, 'period', v_per, 'entity', v_ent, 'account', v_acc, 'dims', v_dims)
      || case when p_grid is null then jsonb_build_object('model', coalesce(nullif(k->>'Model', '*'), (
           select m.code from ul.model_account ma join ul.model m on m.tenant_id = ma.tenant_id and m.model_id = ma.model_id and m.application_id = b.application_id
           join ul.member a on a.tenant_id = ma.tenant_id and a.member_id = ma.account_id
           join ul.dim ad on ad.tenant_id = a.tenant_id and ad.dim_id = a.dim_id and ad.application_id = b.application_id and ad.role = 'account'
           where ma.tenant_id = b.tenant_id and ma.tx_to is null and ma.role = 'input' and a.code = v_acc order by m.model_id limit 1))) else '{}' end);
    if p_grid is null and places->-1->>'model' is null then
      raise exception 'cell %: % is not typed into any model (it is calculated or received)', i, v_acc; end if;
    flts := flts || jsonb_build_array((select jsonb_object_agg(e.key, jsonb_build_array(e.value)) from jsonb_each(k - 'Scenario' - 'Period' - 'Unit' - 'Variance' - 'Model') e));
    info := info || jsonb_build_array(jsonb_build_object('cell', i, 'row', coalesce(x->'row', '{}'), 'column', coalesce(x->'column', '{}'), 'yours', x->'value'));
  end loop;
  -- decision 163: lock first, every cell of the save, then read
  perform ul.lock_edit_keys(ul.edit_keys(b.tenant_id, b.application_id, places));
  -- decision 164: anything changed after read_at, in any cell, refuses the whole save with both numbers per cell
  perform ul.raise_read_conflicts(b.application_id, p_read_at, places, info);
  i := 0;
  for x in select * from jsonb_array_elements(places) loop
    i := i + 1;
    select sum(z.amount) into v_old from ledger.grid(x->>'scenario', x->>'period', x->>'period', flts->(i - 1), p_read_at) z;
    if jsonb_typeof(p_cells->(i - 1)->'value') = 'null' then
      -- decision 154: empty. Nothing at the cell: already empty
      if v_old is null then continue; end if;
      clears := clears || jsonb_build_array(x);
      cmap := cmap || i;
      continue;
    end if;
    v_new := (p_cells->(i - 1)->>'value')::numeric;
    -- unchanged; a 0 typed into an empty cell books nothing either (a claim is never 0)
    if v_new = coalesce(v_old, 0) then continue; end if;
    lines := lines || jsonb_build_array(x || jsonb_build_object('amount', v_new - coalesce(v_old, 0)));
    map := map || i;
  end loop;
  if jsonb_array_length(lines) = 0 and jsonb_array_length(clears) = 0 then raise exception 'nothing changed: every cell already holds the value sent'; end if;
  -- decision 154: the claims each cleared cell retracts, checked before anything is written
  if jsonb_array_length(clears) > 0 then
    i := 0;
    for x in select * from jsonb_array_elements(clears) loop
      i := i + 1;
      f := ul.api_line(b.application_id, x || '{"amount": 1}', 'O_LEDGER');
      -- every live claim at the cell, whatever the caller may read; then those this form's input may retract
      perform set_config('ul.clearance', 'restricted', true);
      select count(*), array_agg(c.claim_id) filter (where c.kind in ('input', 'spread', 'driver', 'override') and c.journal_id is null
                                                       and c.model_id = (select mm.model_id from ul.model mm where mm.tenant_id = b.tenant_id
                                                                         and mm.application_id = b.application_id and mm.code = coalesce(x->>'model', g->'writable'->>'model'))),
             count(*) filter (where not (c.kind in ('input', 'spread', 'driver', 'override') and c.journal_id is null
                                         and c.model_id = (select mm.model_id from ul.model mm where mm.tenant_id = b.tenant_id
                                                           and mm.application_id = b.application_id and mm.code = coalesce(x->>'model', g->'writable'->>'model'))))
        into v_all, v_mine, v_other
        from ul.claim c
       where c.tenant_id = b.tenant_id and c.scenario_id = f.scenario_id and c.period_id = f.period_id and c.entity_id = f.entity_id
         and c.account_id = f.account_id and c.workspace_id is null
         and (f.counterparty_id is null or c.counterparty_id = f.counterparty_id)
         and (f.d1 is null or c.d1 = f.d1) and (f.d2 is null or c.d2 = f.d2) and (f.d3 is null or c.d3 = f.d3) and (f.d4 is null or c.d4 = f.d4)
         and (f.d5 is null or c.d5 = f.d5) and (f.d6 is null or c.d6 = f.d6) and (f.d7 is null or c.d7 = f.d7) and (f.d8 is null or c.d8 = f.d8)
         and (f.d9 is null or c.d9 = f.d9) and (f.d10 is null or c.d10 = f.d10)
         and not exists (select 1 from ul.claim_retraction r where r.tenant_id = c.tenant_id and r.scenario_class = c.scenario_class
                         and r.fiscal_year = c.fiscal_year and r.claim_id = c.claim_id);
      perform set_config('ul.clearance', v_caller, true);
      select count(*) into v_seen from ul.claim c where c.tenant_id = b.tenant_id and c.claim_id = any (coalesce(v_mine, '{}'));
      if v_other > 0 then
        raise exception 'cell %: it also holds numbers not typed into this form (a load, a journal, a rule or another model''s input), so it cannot be made empty; type 0 to offset them instead', cmap[i]; end if;
      if v_seen < cardinality(coalesce(v_mine, '{}')) then
        raise exception 'cell %: it holds detail you are not cleared for, so it cannot be made empty', cmap[i]; end if;
      ids := ids || coalesce((select jsonb_agg(jsonb_build_object('claim_id', y, 'reason', 'cleared in ' || coalesce('grid ' || p_grid, 'Explore'))) from unnest(v_mine) y), '[]');
    end loop;
  end if;
  begin
    -- read_at was checked above, under the locks this transaction still holds
    if jsonb_array_length(lines) > 0 then v_tx := ledger.submit_form(p_request, p_grid, lines, null); end if;
  exception when others then
    get stacked diagnostics msg = message_text, st = returned_sqlstate, dt = pg_exception_detail;
    -- the refusal names a line of the booking; name the cell of this request instead
    m := regexp_match(msg, '\m(cell|line) (\d+)\M');
    if m is not null and m[2]::int <= cardinality(map) then
      msg := regexp_replace(msg, '\m(cell|line) ' || m[2] || '\M', 'cell ' || map[m[2]::int]);
    end if;
    if coalesce(dt, '') = '' then raise exception using errcode = st, message = msg; end if;
    raise exception using errcode = st, message = msg, detail = dt;
  end;
  if jsonb_array_length(ids) > 0 then v_tx2 := ledger.submit(v_req2, 'retract', ids); end if;
  return greatest(v_tx, v_tx2);
end $$;

-- Decision 96 (and 154, 164): the cells of a save that anything changed after the commit the screen read (a claim posted
-- or retracted at the cell's scenario, period, entity and account and at every dimension it names), with the newest such
-- commit and how many changes there were. Each line is a form line (scenario, period, entity, account, dims). Run at
-- full clearance it sees every change; run at the caller's, only those the caller may read, so a difference in the count
-- says some change is hidden from the caller.
create function ul.cells_changed_after(p_app int, p_read_at bigint, p_lines jsonb) returns table (i int, tx bigint, n int)
language plpgsql stable as $$
declare x jsonb; f ul.claim; k int := 0; v bigint; v_n int;
begin
  for x in select * from jsonb_array_elements(p_lines) loop
    k := k + 1;
    f := ul.api_line(p_app, x || '{"amount": 1}', 'O_LEDGER');
    select max(q.t), count(*) into v, v_n from (
        select c.tx t from ul.claim c
        where c.tenant_id = ul.t() and c.scenario_id = f.scenario_id and c.period_id = f.period_id and c.entity_id = f.entity_id
          and c.account_id = f.account_id and c.workspace_id is null and c.tx > p_read_at
          and (f.counterparty_id is null or c.counterparty_id = f.counterparty_id)
          and (f.d1 is null or c.d1 = f.d1) and (f.d2 is null or c.d2 = f.d2) and (f.d3 is null or c.d3 = f.d3) and (f.d4 is null or c.d4 = f.d4)
          and (f.d5 is null or c.d5 = f.d5) and (f.d6 is null or c.d6 = f.d6) and (f.d7 is null or c.d7 = f.d7) and (f.d8 is null or c.d8 = f.d8)
          and (f.d9 is null or c.d9 = f.d9) and (f.d10 is null or c.d10 = f.d10)
        union all
        select r.tx from ul.claim_retraction r join ul.claim c on c.tenant_id = r.tenant_id and c.scenario_class = r.scenario_class
          and c.fiscal_year = r.fiscal_year and c.claim_id = r.claim_id
        where r.tenant_id = ul.t() and r.tx > p_read_at and c.scenario_id = f.scenario_id and c.period_id = f.period_id
          and c.entity_id = f.entity_id and c.account_id = f.account_id and c.workspace_id is null
          and (f.counterparty_id is null or c.counterparty_id = f.counterparty_id)
          and (f.d1 is null or c.d1 = f.d1) and (f.d2 is null or c.d2 = f.d2) and (f.d3 is null or c.d3 = f.d3) and (f.d4 is null or c.d4 = f.d4)
          and (f.d5 is null or c.d5 = f.d5) and (f.d6 is null or c.d6 = f.d6) and (f.d7 is null or c.d7 = f.d7) and (f.d8 is null or c.d8 = f.d8)
          and (f.d9 is null or c.d9 = f.d9) and (f.d10 is null or c.d10 = f.d10)) q;
    if v is not null then i := k; tx := v; n := v_n; return next; end if;
  end loop;
end $$;

-- Decision 164: a conflict shows both numbers. With p_read_at (the commit the screen read), every line that anything
-- changed after it (ul.cells_changed_after at full clearance: a hidden change still changes the total the person saw)
-- refuses the whole save with UL409. The message names each cell and the newest commit, as decision 96 did; DETAIL is
-- JSON: read_at; now_at, the newest commit, at which "now" was read (the screen's Keep mine sends again with read_at =
-- now_at); newest_tx; cells, the names in the message; and conflicts, one object per conflicting cell: what p_info gives
-- for it (cell, and for a grid row, column and yours, the value sent), commit (the newest change), read (its value at
-- read_at), now (at now_at), changed_by (who made the newest change the caller may read) and, only when true, hidden.
-- Read, now and who are read at the caller's clearance; when a change at the cell is one the caller may not read,
-- hidden is true and read, now and changed_by are null ("changed, detail you're not cleared for"). Called with the cells' edit keys locked.
-- Without p_read_at it does nothing (decision 163: the save is worked from what the cell holds under the lock).
create function ul.raise_read_conflicts(p_app int, p_read_at bigint, p_lines jsonb, p_info jsonb) returns void
language plpgsql as $$
declare v_caller text := current_setting('ul.clearance', true); v_head bigint; v_full jsonb; v_seen jsonb; k int; x jsonb;
        v_tx bigint; v_hidden bool; v_flt jsonb; v_read numeric; v_now numeric; v_by text; out jsonb := '[]'; v_bad text[] := '{}';
        v_newest bigint := 0;
begin
  if p_read_at is null then return; end if;
  v_head := (select coalesce(max(l.tx), 0) from ul.commit_log l where l.tenant_id = ul.t());
  if p_read_at > v_head then raise exception 'read_at %: no such commit', p_read_at; end if;
  perform set_config('ul.clearance', 'restricted', true);
  select jsonb_object_agg(q.i::text, jsonb_build_object('tx', q.tx, 'n', q.n)) into v_full from ul.cells_changed_after(p_app, p_read_at, p_lines) q;
  perform set_config('ul.clearance', v_caller, true);
  if v_full is null then return; end if;
  select coalesce(jsonb_object_agg(q.i::text, jsonb_build_object('tx', q.tx, 'n', q.n)), '{}') into v_seen
    from ul.cells_changed_after(p_app, p_read_at, p_lines) q;
  for k in select e.key::int from jsonb_each(v_full) e order by 1 loop
    x := p_lines->(k - 1);
    v_tx := (v_full->k::text->>'tx')::bigint;
    v_newest := greatest(v_newest, v_tx);
    v_bad := v_bad || format('cell %s (commit %s)', coalesce((p_info->(k - 1)->>'cell')::int, k), v_tx);
    v_hidden := coalesce((v_seen->k::text->>'n')::int, 0) < (v_full->k::text->>'n')::int;
    v_read := null; v_now := null; v_by := null;
    if not v_hidden then
      v_flt := jsonb_build_object('Entity', jsonb_build_array(x->>'entity'), 'Account', jsonb_build_array(x->>'account'))
               || coalesce((select jsonb_object_agg(e.key, jsonb_build_array(e.value)) from jsonb_each(coalesce(x->'dims', '{}')) e), '{}');
      select sum(z.amount) into v_read from ledger.grid(x->>'scenario', x->>'period', x->>'period', v_flt, p_read_at) z;
      select sum(z.amount) into v_now from ledger.grid(x->>'scenario', x->>'period', x->>'period', v_flt, v_head) z;
      select p.display_name into v_by from ul.commit_log l join ul.principal p on p.tenant_id = l.tenant_id and p.principal_id = l.actor_id
       where l.tenant_id = ul.t() and l.tx = (v_seen->k::text->>'tx')::bigint;
    end if;
    out := out || jsonb_build_array(coalesce(p_info->(k - 1), jsonb_build_object('cell', k))
                  || jsonb_build_object('commit', v_tx, 'read', v_read::text, 'now', v_now::text, 'changed_by', v_by)
                  || case when v_hidden then '{"hidden": true}'::jsonb else '{}' end);
  end loop;
  raise exception 'conflict: % changed after commit %, the one this form was read at; nothing was saved: read the form again at commit % or later',
    array_to_string(v_bad, ', '), p_read_at, v_newest
    using errcode = 'UL409', detail = jsonb_build_object('cells', v_bad, 'read_at', p_read_at, 'now_at', v_head, 'newest_tx', v_newest,
                                                         'conflicts', out)::text;
end $$;

-- A form is a grid with writable accounts of one model: its cells are booked through ledger.submit as that model's input,
-- so every check of a submission applies (scope, locks, combinations, what the model holds).
-- Decision 96: p_read_at is the commit the screen read the form at (ledger.pivot's as_of_tx). When it is given, a cell
-- that anything changed after that commit (a claim posted or retracted at the cell's scenario, period, entity and account,
-- and at every dimension the cell names; dimensions it does not name count as any member, since the cell shows their
-- total) is a conflict: nothing is saved, and the refusal names every conflicting cell by its number and the newest commit
-- that changed it, with what each held at read_at and holds now (decision 164, ul.raise_read_conflicts), so the screen
-- keeps the person's edits and asks them to choose. A retry of a request already saved returns its commit, as for every
-- submission (decision 54), whatever happened since. A form's lines are changes, not values, so it reads nothing before
-- it writes; the gateway still requires read_at on it (decision 163).
create function ledger.submit_form(p_request uuid, p_grid text, p_cells jsonb, p_read_at bigint default null) returns bigint
language plpgsql security definer set search_path = pg_catalog, ul, pg_temp as $$
declare b ul.login_binding := ul.bind_login(); g jsonb; x jsonb; lines jsonb := '[]'; i int := 0;
begin
  -- decision 236: with no grid (Explore), each line names its model, and its measure must be typed into that model in a
  -- scenario that is not actuals
  if p_grid is null then
    perform ul.check_cells_cap(p_cells, 'cells');
    for x in select * from jsonb_array_elements(p_cells) loop
      i := i + 1;
      if x->>'model' is null then raise exception 'cell %: % is typed into no model', i, x->>'account'; end if;
      if not exists (select 1 from ul.model_account ma join ul.model m on m.tenant_id = ma.tenant_id and m.model_id = ma.model_id
                     join ul.member a on a.tenant_id = ma.tenant_id and a.member_id = ma.account_id
                     join ul.dim ad on ad.tenant_id = a.tenant_id and ad.dim_id = a.dim_id and ad.application_id = b.application_id and ad.role = 'account'
                     where ma.tenant_id = b.tenant_id and m.application_id = b.application_id and m.code = x->>'model' and a.code = x->>'account'
                       and ma.role = 'input' and ma.tx_to is null) then
        raise exception 'cell %: % is not typed into model % (it is calculated or received there)', i, x->>'account', x->>'model'; end if;
      if exists (select 1 from ul.scenario s where s.tenant_id = b.tenant_id and s.application_id = b.application_id and s.code = x->>'scenario'
                 and s.scenario_class = 'actual') then
        raise exception 'cell %: scenario % holds actuals, which come from the ledger, not from typing', i, x->>'scenario'; end if;
    end loop;
    return ledger.submit(p_request, 'input', p_cells);
  end if;
  select body into g from ul.definition where tenant_id = b.tenant_id and application_id = b.application_id and kind = 'grid' and code = p_grid
     and status = 'active' and tx_to is null;
  if g is null or g->'writable' is null then raise exception 'no form %', p_grid; end if;
  perform ul.check_cells_cap(p_cells, 'cells');
  for x in select * from jsonb_array_elements(p_cells) loop
    i := i + 1;
    if not (g->'writable'->'accounts') ? (x->>'account') then
      raise exception 'cell %: account % is not writable in form % (writable: %)', i, x->>'account', p_grid, g->'writable'->'accounts'; end if;
    if not (g->'scenarios') ? (x->>'scenario') then raise exception 'cell %: scenario % is not in form %', i, x->>'scenario', p_grid; end if;
    lines := lines || jsonb_build_array(x || jsonb_build_object('model', g->'writable'->>'model'));
  end loop;
  if p_read_at is not null and not exists (select 1 from ul.receipt r where r.tenant_id = b.tenant_id and r.request_id = p_request) then
    -- decision 107: the cells are locked before they are checked, so nothing can land between the check and the write
    perform ul.lock_edit_keys(ul.edit_keys(b.tenant_id, b.application_id, lines));
    perform ul.raise_read_conflicts(b.application_id, p_read_at, lines,
                                    (select jsonb_agg(jsonb_build_object('cell', q)) from generate_series(1, jsonb_array_length(lines)) q));
  end if;
  return ledger.submit(p_request, 'input', lines);
end $$;

-- =====================================================================================================
-- Decisions 89 to 91 (2026-12-19, Pentatope: "Build all five" of the interface instruction's schema gaps, section 19.12).
-- =====================================================================================================

-- Decision 89: a change feed. Every commit (and every advance of the seal) wakes listeners on channel ul_commit with an
-- empty payload, delivered only when the transaction commits, so a rolled-back commit wakes no one and no listener
-- learns another tenant's data from the notice. The screen then asks ledger.changes for what changed since the commit
-- it last showed: tenant, row security and clearance as for every read.
create function ul.notify_commit() returns trigger language plpgsql as $$
begin
  perform pg_notify('ul_commit', '');
  return null;
end $$;
create trigger commit_log_notify after insert on commit_log for each statement execute function ul.notify_commit();
create trigger tenant_seal_notify after update of sealed_tx on tenant for each statement execute function ul.notify_commit();

-- The commits after p_after_tx that the caller can see something of: what changed (scenarios, periods, entities with
-- claims or retractions the caller may read), or a change to structure, definitions, publications or promotions,
-- which every reader of the tenant is told about. sealed: at or below the tenant's seal.
create function ledger.changes(p_after_tx bigint, p_limit int default 100)
returns table (tx bigint, kind text, at timestamptz, sealed bool, scenarios text[], periods text[], entities text[], claims bigint)
language plpgsql security definer set search_path = pg_catalog, ul, pg_temp as $$
#variable_conflict use_column
declare b ul.login_binding := ul.bind_login(); v_seal bigint;
begin
  if p_after_tx is null or coalesce(p_limit, 0) not between 1 and 1000 then raise exception 'changes after a commit, 1 to 1000 at a time'; end if;
  select t.sealed_tx into v_seal from ul.tenant t where t.tenant_id = b.tenant_id;
  return query
  with c as (select l.tx, l.kind, l.at from ul.commit_log l where l.tenant_id = b.tenant_id and l.tx > p_after_tx order by l.tx limit p_limit),
  w as (select c.tx, x.scenario_id, x.period_id, x.entity_id, 1 n from c join ul.claim x on x.tenant_id = b.tenant_id and x.tx = c.tx and x.workspace_id is null
        union all
        select c.tx, x.scenario_id, x.period_id, x.entity_id, 1 from c join ul.claim_retraction r on r.tenant_id = b.tenant_id and r.tx = c.tx
        join ul.claim x on x.tenant_id = r.tenant_id and x.scenario_class = r.scenario_class and x.fiscal_year = r.fiscal_year and x.claim_id = r.claim_id)
  select c.tx, c.kind, c.at, c.tx <= coalesce(v_seal, 0),
         (select array_agg(distinct s.code order by s.code) from w join ul.scenario s on s.tenant_id = b.tenant_id and s.scenario_id = w.scenario_id where w.tx = c.tx),
         (select array_agg(distinct p.label order by p.label) from w join ul.period p on p.tenant_id = b.tenant_id and p.period_id = w.period_id where w.tx = c.tx),
         (select array_agg(distinct ul.member_code(w.entity_id) order by ul.member_code(w.entity_id)) from w where w.tx = c.tx),
         (select count(*) from w where w.tx = c.tx)
  from c
  -- decision 200: a metadata commit (a change set applied, kind structure) is named to every reader too
  where c.kind in ('config', 'publication', 'promotion', 'system', 'structure') or exists (select 1 from w where w.tx = c.tx)
  order by c.tx;
end $$;

-- Decision 90: spread a parent cell's new value down to its leaves on the server, with the one rounding rule.
-- p_cell names the cell: scenario, period, entity, account, dims, and "over": the dimension spread across ("Period" for a
-- quarter or year to its months), plus "hierarchy" when that dimension has more than one hierarchy link type. The
-- leaves are the members under the parent at the period's end with no child of their own; leaves the links do not
-- allow with the rest of the cell (ledger.valid_members, the same check as a write) keep what they hold and are left out.
-- The parent ends at p_total: each written leaf gets its share of p_total less what the left-out leaves hold, by largest
-- remainder (ul.spread), and the lines carry the difference from what the leaf holds now, as kind spread, through
-- ledger.submit (rights, locks, combinations, retry by request id). p_spread_profile: null or "existing" (in proportion
-- to what the leaves hold now; evenly when that is zero), "even", or the code of a spread_profile definition:
-- {"basis": "existing" | "even" | "reference" | "weights", "scenario", "years_back" (reference), "weights": {member: w}}.
-- An AI agent's spread is a proposal (propose_input), as its allocations are.
-- Decision 165 (WP1): the plan of a spread, shared by the preview and the booking. It fills the temporary table _sp with
-- the leaves under the cell's parent over one dimension: what each holds now (cur), whether the links allow it (ok),
-- whether the request holds it (held), its weight and its new value. Kept leaves (held, or not allowed) keep what
-- they hold; the rest share the total less what the kept leaves hold, by ul.spread. With p_lock it locks the edit keys
-- before anything is read (decision 107), as the booking needs; the preview books nothing and locks nothing.
create function ul.spread_plan(b ul.login_binding, p_cell jsonb, p_total bigint, p_spread_profile text, p_holds jsonb, p_lock bool)
returns jsonb language plpgsql as $$
declare v_over text := p_cell->>'over'; dv ul.dim; v_lt int; v_par int; v_pend date; v_per ul.period;
        prof jsonb; basis text; v_ref text; v_yb int; k text; filt jsonb := '{}'; cellmap jsonb := '{}'; v_rest bigint := 0;
        v_w numeric[]; v_ids text[]; n int; v_entd text; v_accd text;
begin
  if p_total is null or jsonb_typeof(p_cell) is distinct from 'object' or v_over is null then
    raise exception 'a spread needs a cell with "over" (the dimension to spread across) and a total'; end if;
  if p_holds is not null and jsonb_typeof(p_holds) <> 'array' then raise exception 'holds are a list of member codes'; end if;
  select code into v_entd from ul.dim where tenant_id = b.tenant_id and application_id = b.application_id and role = 'entity';
  select code into v_accd from ul.dim where tenant_id = b.tenant_id and application_id = b.application_id and role = 'account';
  select * into v_per from ul.period where tenant_id = b.tenant_id and label = p_cell->>'period' order by (grain = 'period') limit 1;
  if v_per.period_id is null then raise exception 'no period %', p_cell->>'period'; end if;
  v_pend := v_per.ends;
  -- decision 107: lock the cell's edit key before anything is read, so a second spread of the same parent (or any write
  -- to its account) waits and then reads what the first wrote. Spread over Account: the leaf accounts, locked below
  if p_lock and v_over not in (v_accd, v_entd) then
    perform ul.lock_edit_keys(array[ul.edit_key(b.tenant_id,
      (select scenario_id from ul.scenario where tenant_id = b.tenant_id and application_id = b.application_id and code = p_cell->>'scenario'),
      ul.role_member(b.application_id, 'entity', p_cell->>'entity'), ul.role_member(b.application_id, 'account', p_cell->>'account'))]);
  end if;
  -- the profile
  if p_spread_profile is null or p_spread_profile in ('existing', 'even') then prof := jsonb_build_object('basis', coalesce(p_spread_profile, 'existing'));
  else
    select body into prof from ul.definition where tenant_id = b.tenant_id and application_id = b.application_id and kind = 'spread_profile'
       and code = p_spread_profile and status = 'active' and tx_to is null;
    if prof is null then raise exception 'no spread profile %', p_spread_profile; end if;
  end if;
  basis := coalesce(prof->>'basis', 'existing');
  if basis not in ('existing', 'even', 'reference', 'weights') then raise exception 'a spread profile''s basis is existing, even, reference or weights'; end if;
  v_ref := coalesce(prof->>'scenario', p_cell->>'scenario'); v_yb := coalesce((prof->>'years_back')::int, 0);
  create temp table if not exists _sp (id text, per text, ok bool, cur bigint, w numeric, ref_per text, held bool, new bigint) on commit drop;
  truncate _sp;
  -- the fixed part of the cell, as filters (for reading) and as a cell (for valid_members)
  filt := jsonb_build_object(v_entd, jsonb_build_array(p_cell->>'entity'), v_accd, jsonb_build_array(p_cell->>'account'));
  cellmap := jsonb_build_object(v_entd, p_cell->>'entity', v_accd, p_cell->>'account');
  for k in select jsonb_object_keys(coalesce(p_cell->'dims', '{}')) loop
    filt := filt || jsonb_build_object(k, jsonb_build_array(p_cell->'dims'->>k));
    cellmap := cellmap || jsonb_build_object(k, p_cell->'dims'->>k);
  end loop;
  if v_over = 'Period' then
    if v_per.grain = 'period' then raise exception 'period % has no months under it', v_per.label; end if;
    insert into _sp select p.label, p.label, true, 0, null,
           (select r.label from ul.period r where r.tenant_id = p.tenant_id and r.calendar_id = p.calendar_id and r.grain = 'period'
              and r.starts = (p.starts - make_interval(years => v_yb))::date)
    from ul.period p where p.tenant_id = b.tenant_id and p.calendar_id = v_per.calendar_id and p.grain = 'period' and p.starts between v_per.starts and v_per.ends;
    update _sp s set cur = coalesce((select sum(x.amount)::bigint from ledger.grid(p_cell->>'scenario', s.per, s.per, filt) x), 0);
  else
    select * into dv from ul.dim where tenant_id = b.tenant_id and application_id = b.application_id and code = v_over;
    if dv.dim_id is null or ul.dim_column(dv.dim_id) is null then raise exception 'no booked dimension %', v_over; end if;
    if v_per.grain <> 'period' then raise exception 'spread over % in one month at a time; a quarter or year spreads over Period', v_over; end if;
    v_par := (select member_id from ul.member where tenant_id = b.tenant_id and dim_id = dv.dim_id
              and code = case dv.role when 'entity' then p_cell->>'entity' when 'account' then p_cell->>'account' else p_cell->'dims'->>v_over end);
    if v_par is null then raise exception 'the cell names no member of % to spread from', v_over; end if;
    select min(t.link_type_id), count(*) into v_lt, n from ul.link_type t where t.tenant_id = b.tenant_id and t.application_id = b.application_id
       and t.from_dim_id = dv.dim_id and t.semantic = 'hierarchy' and (p_cell->>'hierarchy' is null or t.code = p_cell->>'hierarchy');
    if n = 0 then raise exception 'no hierarchy % on %', coalesce(p_cell->>'hierarchy', ''), v_over; end if;
    if n > 1 then raise exception '% has % hierarchies: name one as "hierarchy" (%)', v_over, n,
      (select string_agg(code, ', ' order by code) from ul.link_type where tenant_id = b.tenant_id and application_id = b.application_id and from_dim_id = dv.dim_id and semantic = 'hierarchy'); end if;
    insert into _sp select ul.member_code(c.descendant_id), v_per.label, false, 0, null, v_per.label
    from ul.closure(v_lt, v_pend) c
    where c.ancestor_id = v_par and not exists (select 1 from ul.closure(v_lt, v_pend) d where d.ancestor_id = c.descendant_id);
    if not exists (select 1 from _sp) then raise exception '% has no members under it in %', ul.member_code(v_par), v_over; end if;
    if p_lock and v_over in (v_accd, v_entd) then          -- the leaves are accounts or entities: one key each
      perform ul.lock_edit_keys(array(select ul.edit_key(b.tenant_id, (select scenario_id from ul.scenario where tenant_id = b.tenant_id
                                        and application_id = b.application_id and code = p_cell->>'scenario'),
                                        case when v_over = v_entd then m.member_id else ul.role_member(b.application_id, 'entity', p_cell->>'entity') end,
                                        case when v_over = v_accd then m.member_id else ul.role_member(b.application_id, 'account', p_cell->>'account') end)
                                      from _sp join ul.member m on m.tenant_id = b.tenant_id and m.dim_id = dv.dim_id and m.code = _sp.id));
    end if;
    update _sp s set ok = true where s.id in (select member from ledger.valid_members(v_per.label, cellmap - v_over, v_over));
    update _sp s set cur = coalesce(g.amt, 0) from (
      select case dv.role when 'entity' then x.entity when 'account' then x.account else x.dims->>v_over end id, sum(x.amount)::bigint amt
      from ledger.grid(p_cell->>'scenario', v_per.label, v_per.label,
                       filt || jsonb_build_object(v_over, (select jsonb_agg(id) from _sp))) x group by 1) g where g.id = s.id;
  end if;
  update _sp set held = id in (select jsonb_array_elements_text(coalesce(p_holds, '[]')));
  if not exists (select 1 from _sp where ok) then raise exception 'the links allow none of the members under the parent with the rest of the cell'; end if;
  if not exists (select 1 from _sp where ok and not held) then raise exception 'every member under the parent is held: nothing takes the total'; end if;
  select coalesce(sum(cur), 0) into v_rest from _sp where not ok or held;
  -- weights
  if basis = 'even' then update _sp set w = 1;
  elsif basis = 'weights' then update _sp s set w = coalesce((prof->'weights'->>s.id)::numeric, 0);
  elsif basis = 'existing' then update _sp set w = cur;
  else
    if v_over = 'Period' then
      if exists (select 1 from _sp where ref_per is null) then raise exception 'reference periods % years back are not in the calendar', v_yb; end if;
      update _sp s set w = coalesce((select sum(x.amount) from ledger.grid(v_ref, s.ref_per, s.ref_per, filt) x), 0);
    else
      update _sp s set w = coalesce(g.amt, 0) from (
        select case dv.role when 'entity' then x.entity when 'account' then x.account else x.dims->>v_over end id, sum(x.amount) amt
        from ledger.grid(v_ref, (select r.label from ul.period r where r.tenant_id = b.tenant_id and r.calendar_id = v_per.calendar_id and r.grain = 'period'
                                   and r.starts = (v_per.starts - make_interval(years => v_yb))::date),
                         null, filt || jsonb_build_object(v_over, (select jsonb_agg(id) from _sp))) x group by 1) g where g.id = s.id;
      update _sp set w = 0 where w is null;
    end if;
  end if;
  -- a credit account (revenue) holds negative amounts: its proportions are those of the amounts' size
  if basis in ('existing', 'reference') and not exists (select 1 from _sp where ok and not held and w > 0) then update _sp set w = -w where ok and not held; end if;
  if exists (select 1 from _sp where ok and not held and w < 0) then
    raise exception 'the weights mix signs (profile basis %): spread with an even or weights profile', basis; end if;
  if (select coalesce(sum(w), 0) from _sp where ok and not held) = 0 then
    if basis in ('weights', 'reference') then raise exception 'the profile''s weights for these members add up to zero'; end if;
    update _sp set w = 1;                     -- nothing there yet: evenly
  end if;
  select array_agg(id order by id), array_agg(w order by id) into v_ids, v_w from _sp where ok and not held;
  update _sp set new = cur;
  update _sp x set new = s.amount from ul.spread(p_total - v_rest, v_w, v_ids) s where x.id = v_ids[s.position_no];
  return jsonb_build_object('period', v_per.label, 'over', v_over, 'entity_dim', v_entd, 'account_dim', v_accd);
end $$;

create function ledger.spread_to_children(p_request uuid, p_cell jsonb, p_total bigint, p_spread_profile text default null, p_evidence jsonb default null)
returns bigint language plpgsql security definer set search_path = pg_catalog, ul, pg_temp as $$
declare b ul.login_binding := ul.bind_login(); v_over text := p_cell->>'over'; v_lines jsonb; v_ask jsonb; prev record; m jsonb;
        is_agent bool := exists (select 1 from ul.principal p where p.tenant_id = b.tenant_id and p.principal_id = b.principal_id and p.kind = 'agent');
begin
  if p_request is null or p_total is null or jsonb_typeof(p_cell) is distinct from 'object' or v_over is null then
    raise exception 'a spread needs a request id, a cell with "over" (the dimension to spread across) and a total'; end if;
  -- a retry: the lines depend on what the leaves hold, which the first call changed, so the request is matched on what
  -- was asked (kept in the receipt's evidence), not on the lines
  v_ask := jsonb_build_object('spread', jsonb_build_object('cell', p_cell, 'total', p_total, 'profile', p_spread_profile));
  select r.body, r.tx, l.actor_id into prev from ul.receipt r join ul.commit_log l on l.tenant_id = r.tenant_id and l.tx = r.tx
   where r.tenant_id = b.tenant_id and r.request_id = p_request;
  if found then
    if prev.body->'evidence'->'spread' is distinct from v_ask->'spread' or prev.actor_id <> b.principal_id then
      raise exception 'request % was already used for another submission', p_request using errcode = 'UL422'; end if;
    return prev.tx;
  end if;
  m := ul.spread_plan(b, p_cell, p_total, p_spread_profile, null, true);
  select jsonb_agg(jsonb_build_object('scenario', p_cell->>'scenario',
                              'period', case when v_over = 'Period' then s.id else m->>'period' end,
                              'entity', case when v_over = m->>'entity_dim' then s.id else p_cell->>'entity' end,
                              'account', case when v_over = m->>'account_dim' then s.id else p_cell->>'account' end,
                              'dims', coalesce(p_cell->'dims', '{}') || case when v_over in ('Period', m->>'entity_dim', m->>'account_dim') then '{}'::jsonb
                                                                             else jsonb_build_object(v_over, s.id) end,
                              'amount', s.new - s.cur, 'kind', 'spread')
           || case when p_cell ? 'model' then jsonb_build_object('model', p_cell->>'model') else '{}' end order by s.id) into v_lines
  from _sp s where s.ok and not s.held and s.new <> s.cur;
  if v_lines is null then raise exception 'the members under the parent already hold this spread: nothing to write'; end if;
  return ledger.submit(p_request, case when is_agent then 'propose_input' else 'input' end, v_lines, coalesce(p_evidence, '{}') || v_ask);
end $$;

-- Decision 165 (WP1): a spread is a preview. It books and locks nothing and returns each leaf's new value, and each kept
-- leaf with its reason (held in the request, or not allowed by the links); the screen puts the values in its buffer and
-- saves them through the one door (decision 163) with the page's read commit, so a leaf changed since is a conflict.
create function ledger.spread_preview(p_cell jsonb, p_total bigint, p_spread_profile text default null, p_holds jsonb default null)
returns jsonb language plpgsql security definer set search_path = pg_catalog, ul, pg_temp as $$
declare b ul.login_binding := ul.bind_login(); m jsonb; v_over text := p_cell->>'over';
begin
  m := ul.spread_plan(b, p_cell, p_total, p_spread_profile, p_holds, false);
  return jsonb_build_object('total', p_total, 'over', v_over, 'period', m->>'period',
    'as_of_tx', (select max(l.tx) from ul.commit_log l where l.tenant_id = b.tenant_id),
    'leaves', (select jsonb_agg(jsonb_build_object('member', s.id, 'now', s.cur::text, 'new', s.new::text,
                 'kept', case when not s.ok then 'not allowed by the links' when s.held then 'held' end) order by s.id) from _sp s));
end $$;

-- Decision 91: text, date and list cells (cell_value) through the ledger API. One call writes a set of cells under a
-- request id (a retry with the same body gets the same commit back). A cell names scenario, period, entity, account and
-- dims, and exactly one of text, date or list, as the account's measure type says (a list value must be one of its
-- smart list's values), or "clear": true. A new value ends the live one (tx_to) and starts its own at the commit; the
-- history stays. The caller's write scope, the locks and the combinations the links allow are checked as for a number.
create function ledger.submit_cells(p_request uuid, p_cells jsonb) returns bigint
language plpgsql security definer set search_path = pg_catalog, ul, pg_temp as $$
declare b ul.login_binding := ul.bind_login(); v_kind text; v_body jsonb; prev record; n bigint; x jsonb; f ul.claim; meas text; lst uuid;
        i int := 0; vt text; vd date; vl text; cv record; v_bad bigint; cnstr text;
begin
  if p_request is null or jsonb_typeof(p_cells) is distinct from 'array' or jsonb_array_length(p_cells) = 0 then
    raise exception 'submit_cells needs a request id and a non-empty array of cells'; end if;
  perform ul.check_cells_cap(p_cells, 'cells');
  select p.kind into v_kind from ul.principal p where p.tenant_id = b.tenant_id and p.principal_id = b.principal_id;
  if v_kind = 'agent' then raise exception 'an AI agent may only propose' using errcode = 'UL403'; end if;
  v_body := jsonb_build_object('op', 'cells', 'lines', p_cells, 'request', p_request);
  select r.body, r.tx, l.actor_id into prev from ul.receipt r join ul.commit_log l on l.tenant_id = r.tenant_id and l.tx = r.tx
   where r.tenant_id = b.tenant_id and r.request_id = p_request;
  if found then
    if prev.body is distinct from v_body or prev.actor_id <> b.principal_id then
      raise exception 'request % was already used for another submission', p_request using errcode = 'UL422'; end if;
    return prev.tx;
  end if;
  begin
    n := ul.begin_commit(b.principal_id, 'input', sha256(jsonb_send(v_body)));
    perform set_config('ul.tx', n::text, true);
    insert into ul.receipt values (b.tenant_id, p_request, n, v_body);
    -- decision 107: a second save of the same cell waits, then closes the value the first wrote (it used to fail on the
    -- exclusion constraint)
    perform ul.lock_edit_keys(ul.edit_keys(b.tenant_id, b.application_id, p_cells, true));
    perform ul.combo_lines_reset();
    for x in select * from jsonb_array_elements(p_cells) loop
      i := i + 1;
      if (x ? 'amount') then raise exception 'cell %: a number is booked through ledger.submit, not as a cell value', i; end if;
      f := ul.api_line(b.application_id, x, 'O_LEDGER', true);
      select ul.member_prop(m.member_id, 'measure_type'), m.list_definition_id into meas, lst from ul.member m where m.tenant_id = b.tenant_id and m.member_id = f.account_id;
      if meas not in ('text', 'date', 'list') then raise exception 'cell %: account % holds amounts, not text, dates or list values', i, x->>'account'; end if;
      if f.scenario_class = 'actual' then raise exception 'cell %: an actual is loaded, never typed', i; end if;
      if not ul.scope_covers(current_setting('ul.entity_write_scope', true), f.entity_id) then
        if ul.scope_covers(current_setting('ul.entity_scope', true), f.entity_id) then raise exception 'entity % is read-only for the caller', x->>'entity' using errcode = 'UL403', detail = jsonb_build_object('cell', i)::text; end if;
        raise exception 'entity % is outside the caller''s scope', x->>'entity' using errcode = 'UL403', detail = jsonb_build_object('cell', i)::text; end if;
      if not ul.cleared(ul.line_sensitivity(f)) then raise exception 'the caller is not cleared for the grain of cell %', i using errcode = 'UL403', detail = jsonb_build_object('cell', i)::text; end if;
      if exists (select 1 from ul.data_lock l where l.tenant_id = b.tenant_id and l.scenario_id = f.scenario_id and l.period_id = f.period_id
                  and (l.entity_id is null or l.entity_id = f.entity_id) and l.tx_to is null and l.level in ('all', 'input')) then
        raise exception 'cell %: scenario % period % entity % is locked', i, x->>'scenario', x->>'period', x->>'entity' using errcode = 'UL423', detail = jsonb_build_object('cell', i)::text; end if;
      vt := null; vd := null; vl := null;
      if coalesce((x->>'clear')::bool, false) then
        if num_nonnulls(x->'text', x->'date', x->'list') > 0 then raise exception 'cell %: a cleared cell carries no value', i; end if;
      else
        if num_nonnulls(x->'text', x->'date', x->'list') <> 1 or not x ? meas then
          raise exception 'cell %: account % takes one % value', i, x->>'account', meas; end if;
        if meas = 'text' then vt := x->>'text'; if length(vt) > 4000 then raise exception 'cell %: text is at most 4,000 characters', i; end if;
        elsif meas = 'date' then begin vd := (x->>'date')::date; exception when others then raise exception 'cell %: % is not a date (YYYY-MM-DD)', i, x->>'date'; end;
        else vl := x->>'list';
          if not exists (select 1 from ul.definition d, jsonb_array_elements(coalesce(d.body->'values', '[]')) v
                         where d.tenant_id = b.tenant_id and d.definition_id = lst and coalesce(v->>'code', v #>> '{}') = vl) then
            raise exception 'cell %: % is not a value of the account''s list', i, vl; end if;
        end if;
      end if;
      insert into _combo_lines values (i, b.application_id, f.period_id, f.entity_id, f.account_id, f.counterparty_id, f.book_id,
                                       f.d1, f.d2, f.d3, f.d4, f.d5, f.d6, f.d7, f.d8, f.d9, f.d10);
      update ul.cell_value c set tx_to = n
      where c.tenant_id = b.tenant_id and c.scenario_id = f.scenario_id and c.period_id = f.period_id and c.entity_id = f.entity_id
        and c.account_id = f.account_id and c.workspace_id is null and c.tx_to is null
        and (c.d1, c.d2, c.d3, c.d4, c.d5, c.d6, c.d7, c.d8, c.d9, c.d10) is not distinct from (f.d1, f.d2, f.d3, f.d4, f.d5, f.d6, f.d7, f.d8, f.d9, f.d10);
      if vt is not null or vd is not null or vl is not null then
        insert into ul.cell_value (tenant_id, scenario_id, period_id, entity_id, account_id, d1, d2, d3, d4, d5, d6, d7, d8, d9, d10,
                                   value_text, value_date, value_list, tx_from)
        values (b.tenant_id, f.scenario_id, f.period_id, f.entity_id, f.account_id, f.d1, f.d2, f.d3, f.d4, f.d5, f.d6, f.d7, f.d8, f.d9, f.d10,
                vt, vd, vl, n);
      end if;
    end loop;
    select count(*) into v_bad from ul.combination_violations();
    if v_bad > 0 then
      select * into cv from _combo_v z order by z.n, z.rule limit 1;
      raise exception '%', format('cell %s: ', cv.n) || ul.combination_message(cv.rule, cv.from_member, cv.to_member, cv.period_id, cv.reason, cv.allowed, cv.exception_types)
        using errcode = 'check_violation';
    end if;
    return n;
  exception when unique_violation then
    get stacked diagnostics cnstr = constraint_name;
    if cnstr <> 'receipt_pkey' then raise; end if;
    select r.body, r.tx, l.actor_id into prev from ul.receipt r join ul.commit_log l on l.tenant_id = r.tenant_id and l.tx = r.tx
     where r.tenant_id = b.tenant_id and r.request_id = p_request;
    if prev.body is distinct from v_body or prev.actor_id <> b.principal_id then
      raise exception 'request % was already used for another submission', p_request using errcode = 'UL422'; end if;
    return prev.tx;
  end;
end $$;

-- The live text, date and list values of the cells in a window, as of now or as of a commit (decision 91).
create function ledger.cell_values(p_scenario text, p_from text, p_to text default null, p_filters jsonb default '{}', p_cut bigint default null)
returns table (period text, entity text, account text, dims jsonb, value_text text, value_date date, value_list text, tx_from bigint)
language plpgsql security definer set search_path = pg_catalog, ul, pg_temp as $$
#variable_conflict use_column
declare b ul.login_binding := ul.bind_login(); sc int; p0 date; p1 date;
begin
  select scenario_id into sc from ul.scenario where tenant_id = b.tenant_id and application_id = b.application_id and code = p_scenario;
  if sc is null then raise exception 'no scenario %', p_scenario; end if;
  select starts into p0 from ul.period where tenant_id = b.tenant_id and label = p_from and grain = 'period';
  select starts into p1 from ul.period where tenant_id = b.tenant_id and label = coalesce(p_to, p_from) and grain = 'period';
  if p0 is null or p1 is null then raise exception 'no period % or %', p_from, p_to; end if;
  return query
  select p.label, ul.member_code(c.entity_id), ul.member_code(c.account_id),
         (select coalesce(jsonb_object_agg(d.code, ul.member_code(v.m)), '{}') from ul.dim d
            join lateral (values (case d.slot when 1 then c.d1 when 2 then c.d2 when 3 then c.d3 when 4 then c.d4 when 5 then c.d5
                                              when 6 then c.d6 when 7 then c.d7 when 8 then c.d8 when 9 then c.d9 when 10 then c.d10 end)) v(m) on v.m is not null
           where d.tenant_id = b.tenant_id and d.application_id = b.application_id and d.role = 'custom' and ul.cleared(d.sensitivity)),
         c.value_text, c.value_date, c.value_list, c.tx_from
  from ul.cell_value c join ul.period p on p.tenant_id = c.tenant_id and p.period_id = c.period_id
  where c.tenant_id = b.tenant_id and c.scenario_id = sc and c.workspace_id is null and p.grain = 'period' and p.starts between p0 and p1
    and (case when p_cut is null then c.tx_to is null else c.tx @> p_cut end)
    and not exists (select 1 from jsonb_each(coalesce(p_filters, '{}')) e where not (e.value ? (
          select ul.member_code(case d.role when 'entity' then c.entity_id when 'account' then c.account_id
                 else case d.slot when 1 then c.d1 when 2 then c.d2 when 3 then c.d3 when 4 then c.d4 when 5 then c.d5
                                  when 6 then c.d6 when 7 then c.d7 when 8 then c.d8 when 9 then c.d9 when 10 then c.d10 end end)
          from ul.dim d where d.tenant_id = b.tenant_id and d.application_id = b.application_id and d.code = e.key)))
  order by 1, 2, 3, 4::text;
end $$;

-- =====================================================================================================
-- Decisions 92 to 94 (2026-12-20, Pentatope: "Fix the 3 schema defects" found by the independent UX review).
-- Decision 92 (missing stays missing in a variance) and 93 (no default direction) are in ledger.variance,
-- ul.grid_direction and ledger.pivot (section G); decision 94 is here.
-- =====================================================================================================

-- Decision 94: a work item can carry a due date, so Home and the Inbox can sort and filter by it. due_at is optional
-- (a comment or an AI finding usually has none). It is set when the item is created, or later by an event: 'opened',
-- 'assigned' or 'rescheduled' may carry due_at, and 'rescheduled' with no due_at clears it. Like status and owner it
-- is a projection of the event history, so every change of date keeps who changed it and when. Overdue is worked out
-- when read (due_at before now and status not final), never stored.
alter table work_item add column due_at timestamptz;
alter table event add column due_at timestamptz;
alter table event drop constraint event_event_check;
alter table event add constraint event_event_check check (event in ('opened','assigned','commented','classified','proposed','explained',
  'submitted','approved','rejected','accepted','reopened','resolved','dismissed','applied','withdrawn','started','blocked','done',
  'rescheduled'));
alter table event add constraint event_due_at_check check (due_at is null or event in ('opened','assigned','rescheduled'));
drop trigger work_item_columns on work_item;
create trigger work_item_columns before update on work_item
  for each row execute function ul.only_columns('status', 'owner_id', 'class', 'last_tx', 'due_at');
create index work_item_due on work_item (tenant_id, due_at, kind) where due_at is not null;
create index work_item_owner_due on work_item (tenant_id, owner_id, due_at) where due_at is not null;

-- Runs after event_apply (triggers fire in name order), which has already moved status, owner and class.
create function ul.event_due() returns trigger language plpgsql as $$
begin
  if new.due_at is null and new.event <> 'rescheduled' then return new; end if;
  perform set_config('ul.projection', 'on', true);
  update ul.work_item set due_at = new.due_at where tenant_id = new.tenant_id and work_item_id = new.work_item_id;
  perform set_config('ul.projection', 'off', true);
  return new;
end $$;
create trigger event_due before insert on event for each row execute function ul.event_due();

-- =====================================================================================================
-- Metadata catalogue, steps C0 and C1 (decisions 195, 197 in part, 198, 199; platform-v3.md section 2 "The metadata
-- catalogue", section 12 item 91). C0: every property of a catalogue object keeps its history; a member's measure
-- type, default unit and default rollup change from an effective date; definition bodies are checked against their
-- kind's json_schema. C1: one change pipeline (change_item on change_set, part 10); once the tenant is live the
-- catalogue tables take writes only from ul.cs_apply; a stale item is refused with UL409 and can be rebased.
-- definition_ref already keeps its history: it is frozen with its definition's version (ul.definition_ref_guard), so
-- the references of every version stay as they were; C2 compiles it into the catalogue image.
-- =====================================================================================================

-- C0 (decision 195). application and model: identity (id, code, application) never changes; their properties change
-- only as a new version written at a commit, and the version it replaces is kept in catalogue_version, so the object
-- reads back as it was at any commit (ul.catalogue_row_at). tx_from is the commit of the current version (null: as
-- created). The two kept their in-place property columns because every reader of an application's calendar and
-- reporting unit reads them there; a change of either from a valid date (the second clock) waits for the readers to
-- read the catalogue image (C2), section 12 item 91 (e).
alter table application add column tx_from bigint default nullif(current_setting('ul.tx', true), '')::bigint;
alter table model add column tx_from bigint default nullif(current_setting('ul.tx', true), '')::bigint;
create table catalogue_version (
  tenant_id uuid not null, kind text not null check (kind in ('application','model')), object_id int not null,
  row jsonb not null, tx_from bigint, tx_to bigint not null,
  primary key (tenant_id, kind, object_id, tx_to),
  foreign key (tenant_id, tx_to) references commit_log);
create trigger catalogue_version_append_only before update or delete on catalogue_version
  for each row execute function ul.append_only();

create function ul.catalogue_versioned() returns trigger language plpgsql as $$
declare t bigint := nullif(current_setting('ul.tx', true), '')::bigint; k text := tg_table_name; o jsonb; n jsonb;
begin
  if tg_op = 'DELETE' then raise exception '% rows are never deleted; retire the object instead', k; end if;
  o := to_jsonb(old) - 'tx_from'; n := to_jsonb(new) - 'tx_from';
  if k = 'application' then
    if (o - 'name' - 'calendar_id' - 'reporting_unit_id') <> (n - 'name' - 'calendar_id' - 'reporting_unit_id') then
      raise exception 'an application''s id and code never change'; end if;
  elsif (o - 'kind') <> (n - 'kind') then
    raise exception 'a model''s id, application and code never change';
  end if;
  if o = n and new.tx_from is not distinct from old.tx_from then return new; end if;
  if t is null then raise exception 'a change to % belongs to a commit, and none is open', k; end if;
  if new.tx_from is distinct from t or t <= coalesce(old.tx_from, 0) then
    raise exception 'a new version of % is written at the open commit (tx_from = %)', k, t; end if;
  insert into ul.catalogue_version (tenant_id, kind, object_id, row, tx_from, tx_to)
  values (old.tenant_id, k, case k when 'application' then (o->>'application_id')::int else (o->>'model_id')::int end, o, old.tx_from, t);
  return new;
end $$;
create trigger catalogue_versioned before update or delete on application for each row execute function ul.catalogue_versioned();
create trigger catalogue_versioned before update or delete on model for each row execute function ul.catalogue_versioned();

-- The application or model as it was at commit p_tx (null: now). Null when it did not exist yet.
create function ul.catalogue_row_at(p_kind text, p_id int, p_tx bigint default null) returns jsonb language plpgsql stable as $$
declare cur jsonb; v jsonb;
begin
  if p_kind = 'application' then
    select to_jsonb(a) into cur from ul.application a where a.tenant_id = ul.t() and a.application_id = p_id;
  else
    select to_jsonb(m) into cur from ul.model m where m.tenant_id = ul.t() and m.model_id = p_id;
  end if;
  if cur is null or p_tx is null or coalesce((cur->>'tx_from')::bigint, 0) <= p_tx then return cur; end if;
  select v2.row || jsonb_build_object('tx_from', v2.tx_from) into v from ul.catalogue_version v2
  where v2.tenant_id = ul.t() and v2.kind = p_kind and v2.object_id = p_id and v2.tx_to > p_tx
    and coalesce(v2.tx_from, 0) <= p_tx
  order by v2.tx_to limit 1;
  return v;
end $$;

-- C0 (decision 195). model_dimension: which dimensions a model shows, through which tree and default member, with both
-- clocks: valid (from when it holds) and tx (when it was known). Rows are closed, never edited (ul.close_only).
alter table model_dimension drop constraint model_dimension_pkey;
alter table model_dimension
  add column valid daterange not null default '(,)',
  add column tx_from bigint not null default nullif(current_setting('ul.tx', true), '')::bigint,
  add column tx_to bigint,
  add column tx int8range generated always as (int8range(tx_from, tx_to)) stored,
  add foreign key (tenant_id, tx_from) references commit_log,
  add exclude using gist (tenant_id with =, model_id with =, dim_id with =, valid with &&, tx with &&);
create trigger model_dimension_close before update or delete on model_dimension for each row execute function ul.close_only();

-- A model's dimensions as true on p_date and as known at commit p_tx (null: now).
create function ul.model_dimensions_at(p_model int, p_date date, p_tx bigint default null)
returns table (dim text, link_type text, default_member text, member_set_id uuid) language sql stable as $$
  select d.code, lt.code, m.code, md.member_set_id
  from ul.model_dimension md join ul.dim d on d.tenant_id = md.tenant_id and d.dim_id = md.dim_id
  left join ul.link_type lt on lt.tenant_id = md.tenant_id and lt.link_type_id = md.link_type_id
  left join ul.member m on m.tenant_id = md.tenant_id and m.member_id = md.default_member_id
  where md.tenant_id = ul.t() and md.model_id = p_model and md.valid @> p_date
    and (case when p_tx is null then md.tx_to is null else md.tx @> p_tx end)
  order by d.code $$;

-- Write a value of a two-clock table from p_from onward at commit p_t: the rows of the object (p_key, matched on the
-- row's own columns) that hold on or after p_from are closed; the part of each before p_from is written again as it
-- was; then the new row (p_new; null ends the object from p_from instead). Used by the change items below.
create function ul.dated_set(p_table regclass, p_key jsonb, p_new jsonb, p_from date, p_t bigint) returns int language plpgsql as $$
declare r jsonb; cols text; n int := 0; v daterange;
begin
  select string_agg(quote_ident(attname), ', ' order by attnum) into cols from pg_attribute
  where attrelid = p_table and attnum > 0 and not attisdropped and attgenerated = '';
  for r in execute format('select to_jsonb(x) from %s x where x.tenant_id = ul.t() and x.tx_to is null and x.valid && daterange($1, null)
                           and to_jsonb(x) @> $2', p_table) using p_from, p_key loop
    execute format('update %s x set tx_to = $1 where x.tenant_id = ul.t() and x.tx_to is null and to_jsonb(x) @> $2', p_table)
      using p_t, p_key || jsonb_build_object('tx_from', (r->>'tx_from')::bigint, 'valid', r->'valid');
    v := (r->>'valid')::daterange;
    if lower(v) is null or lower(v) < p_from then
      execute format('insert into %s (%s) select %s from jsonb_populate_record(null::%s, $1)', p_table, cols, cols, p_table)
        using r || jsonb_build_object('valid', daterange(lower(v), p_from)::text, 'tx_from', p_t, 'tx_to', null);
    end if;
    n := n + 1;
  end loop;
  if p_new is not null then
    execute format('insert into %s (%s) select %s from jsonb_populate_record(null::%s, $1)', p_table, cols, cols, p_table)
      using p_key || p_new || jsonb_build_object('tenant_id', ul.t(), 'valid', daterange(p_from, null)::text, 'tx_from', p_t, 'tx_to', null);
  end if;
  return n;
end $$;

-- C0 (decision 195). A member's measure type, default unit and default rollup were fixed at creation (member is append
-- only), so decision 151's "set type" had nowhere to write. They are now platform attributes (attr_definition with no
-- dimension: they apply to every member) whose dated rows in member_attr override what the member was created with.
-- ul.member_prop is the one way to read them; the readers below use it.
-- (the platform attributes and ul.member_prop are defined before ul.line_unit, which reads them)
create function ul.platform_attr(p_code text) returns int language plpgsql as $$
declare id int;
begin
  if p_code not in ('measure_type', 'default_unit', 'default_rollup') then raise exception 'no platform attribute %', p_code; end if;
  select attr_id into id from ul.attr_definition where tenant_id = ul.t() and dim_id is null and code = p_code;
  if id is not null then return id; end if;
  select coalesce(max(attr_id), 0) + 1 into id from ul.attr_definition where tenant_id = ul.t();
  insert into ul.attr_definition (tenant_id, attr_id, dim_id, code, data_type, allowed)
  values (ul.t(), id, null, p_code, case p_code when 'default_unit' then 'text' else 'list' end,
          case p_code when 'measure_type' then '["none","money","quantity","price","ratio","count","text","date"]'::jsonb
                      when 'default_rollup' then '["sum","avg","min","max","first","last","none","recalc"]'::jsonb end);
  return id;
end $$;

create function ul.member_set_prop(p_member int, p_prop text, p_value text, p_from date, p_t bigint) returns void language plpgsql as $$
declare cur text := ul.member_prop(p_member, p_prop, p_from); lst uuid;
begin
  if p_value is null then raise exception 'a member''s % needs a value', p_prop using errcode = 'UL422'; end if;
  if p_prop = 'default_unit' and not exists (select 1 from ul.unit where tenant_id = ul.t() and code = p_value) then
    raise exception 'no unit %', p_value using errcode = 'UL422'; end if;
  select list_definition_id into lst from ul.member where tenant_id = ul.t() and member_id = p_member;
  if p_prop = 'measure_type' and (p_value = 'list') <> (lst is not null) then
    raise exception 'a list measure is created with its smart list; its type does not change to or from list' using errcode = 'UL422'; end if;
  -- decision 151: what a measure holds changes only while it holds no facts, unless a conversion is given (not built yet)
  if p_prop in ('measure_type', 'default_unit') and p_value is distinct from cur
     and exists (select 1 from ul.claim c where c.tenant_id = ul.t() and c.account_id = p_member) then
    raise exception 'member % holds facts, so its % changes only with a conversion of them (decision 151)', 
      (select code from ul.member where tenant_id = ul.t() and member_id = p_member), p_prop using errcode = 'UL422'; end if;
  perform ul.dated_set('ul.member_attr', jsonb_build_object('member_id', p_member, 'attr_id', ul.platform_attr(p_prop), 'model_id', null),
                       jsonb_build_object('value', to_jsonb(p_value)), p_from, p_t);
end $$;

-- C0 (decision 197, its first part). A definition body is checked, when it is written, against the active json_schema
-- definition whose code is the definition's kind (when there is one): required fields, types, enums, nested objects
-- and arrays. schema_version was stored and never checked before.
create function ul.json_check(p_schema jsonb, p_v jsonb, p_path text default '$') returns text language plpgsql immutable as $$
declare k text; e text; t text; ts text[]; i int;
begin
  if p_schema ? 'type' then
    t := case jsonb_typeof(p_v) when 'number' then case when p_v::text ~ '^-?\d+$' then 'integer' else 'number' end else jsonb_typeof(p_v) end;
    ts := array(select jsonb_array_elements_text(case jsonb_typeof(p_schema->'type') when 'array' then p_schema->'type'
                                                    else jsonb_build_array(p_schema->'type') end));
    if not (t = any (ts) or (t = 'integer' and 'number' = any (ts))) then
      return format('%s is %s, not %s', p_path, t, p_schema->'type'); end if;
  end if;
  if p_schema ? 'enum' and not (p_schema->'enum' @> jsonb_build_array(p_v)) then
    return format('%s is %s, not one of %s', p_path, p_v, p_schema->'enum'); end if;
  if jsonb_typeof(p_v) = 'object' then
    for k in select jsonb_array_elements_text(coalesce(p_schema->'required', '[]')) loop
      if not p_v ? k then return format('%s has no %s', p_path, k); end if;
    end loop;
    for k in select jsonb_object_keys(coalesce(p_schema->'properties', '{}')) loop
      if p_v ? k then
        e := ul.json_check(p_schema->'properties'->k, p_v->k, p_path || '.' || k);
        if e is not null then return e; end if;
      end if;
    end loop;
  elsif jsonb_typeof(p_v) = 'array' and p_schema ? 'items' then
    for i in 0 .. jsonb_array_length(p_v) - 1 loop
      e := ul.json_check(p_schema->'items', p_v->i, p_path || '[' || i || ']');
      if e is not null then return e; end if;
    end loop;
  end if;
  return null;
end $$;

create function ul.definition_body_check() returns trigger language plpgsql as $$
declare sc jsonb; e text;
begin
  if new.kind = 'json_schema' or (tg_op = 'UPDATE' and new.body = old.body) then return new; end if;
  select s.body into sc from ul.definition s
  where s.tenant_id = new.tenant_id and s.kind = 'json_schema' and s.code = new.kind and s.status = 'active' and s.tx_to is null
  order by (s.version = new.schema_version) desc, (s.owner = 'tenant') desc, s.version desc limit 1;
  if sc is null then return new; end if;
  e := ul.json_check(coalesce(sc->'schema', sc), new.body);
  if e is not null then
    raise exception 'definition % % does not match the % schema: %', new.kind, new.code, new.kind, e using errcode = 'UL422'; end if;
  return new;
end $$;
create trigger definition_body_check before insert or update on definition for each row execute function ul.definition_body_check();

-- C1 (decisions 198, 199). The object a change item names, by codes, read now: its version (the newest commit that
-- changed it; null when it does not exist) and its value (shown as "then" and "now" when an item is stale).
create function ul.ci_object(p_app int, p_kind text, p_key jsonb, out version bigint, out value jsonb) language plpgsql stable as $$
declare mid int; did int; mdl int;
begin
  if p_kind in ('member', 'member_prop', 'attribute', 'member_state', 'meaning', 'model_account') then
    select m.member_id into mid from ul.member m join ul.dim d on d.tenant_id = m.tenant_id and d.dim_id = m.dim_id
    where m.tenant_id = ul.t() and d.application_id = p_app and d.code = p_key->>'dim' and m.code = p_key->>'code';
  end if;
  if p_kind = 'meaning' then
    -- a card on a measure or member ({"dim", "code"}) or on a qualifier ({"dimension"})
    if p_key ? 'dimension' then
      select d.dim_id into did from ul.dim d where d.tenant_id = ul.t() and d.application_id = p_app and d.code = p_key->>'dimension';
    end if;
    select max(greatest(x.tx_from, coalesce(x.tx_to, 0))),
           (jsonb_agg(jsonb_build_object('description', x.description, 'synonyms', x.synonyms, 'owner', x.owner, 'example', x.example))
              filter (where x.tx_to is null))->0
      into version, value
    from ul.meaning x where x.tenant_id = ul.t() and x.kind = case when p_key ? 'dimension' then 'dim' else 'member' end
      and x.object_id = coalesce(did, mid);
  elsif p_kind = 'application' then
    select coalesce(a.tx_from, 0), to_jsonb(a) - 'tenant_id' into version, value from ul.application a
    where a.tenant_id = ul.t() and a.code = p_key->>'code';
  elsif p_kind = 'model' then
    select coalesce(m.tx_from, 0), to_jsonb(m) - 'tenant_id' into version, value from ul.model m
    where m.tenant_id = ul.t() and m.application_id = p_app and m.code = p_key->>'code';
  elsif p_kind = 'model_dimension' then
    select m.model_id into mdl from ul.model m where m.tenant_id = ul.t() and m.application_id = p_app and m.code = p_key->>'model';
    select d.dim_id into did from ul.dim d where d.tenant_id = ul.t() and d.application_id = p_app and d.code = p_key->>'dim';
    select max(greatest(x.tx_from, coalesce(x.tx_to, 0))),
           jsonb_agg(jsonb_build_object('valid', x.valid, 'link_type_id', x.link_type_id, 'default_member_id', x.default_member_id,
                                        'member_set_id', x.member_set_id) order by lower(x.valid) nulls first) filter (where x.tx_to is null)
      into version, value
    from ul.model_dimension x where x.tenant_id = ul.t() and x.model_id = mdl and x.dim_id = did;
  elsif p_kind = 'member' then
    select m.created_tx, to_jsonb(m) - 'tenant_id' into version, value from ul.member m where m.tenant_id = ul.t() and m.member_id = mid;
  elsif p_kind = 'model_account' then
    -- a measure's role in a model (decision 196's model document): input, calc or receives
    select max(greatest(x.tx_from, coalesce(x.tx_to, 0))), (jsonb_agg(jsonb_build_object('role', x.role)) filter (where x.tx_to is null))->0
      into version, value
    from ul.model_account x join ul.model mm on mm.tenant_id = x.tenant_id and mm.model_id = x.model_id
    where x.tenant_id = ul.t() and mm.application_id = p_app and mm.code = p_key->>'model' and x.account_id = mid;
  elsif p_kind in ('member_prop', 'attribute') then
    select max(greatest(x.tx_from, coalesce(x.tx_to, 0))),
           jsonb_agg(jsonb_build_object('valid', x.valid, 'value', x.value) order by lower(x.valid) nulls first) filter (where x.tx_to is null)
      into version, value
    from ul.member_attr x join ul.attr_definition d on d.tenant_id = x.tenant_id and d.attr_id = x.attr_id
    where x.tenant_id = ul.t() and x.member_id = mid
      and case when p_kind = 'member_prop' then d.dim_id is null and d.code = p_key->>'prop'
               else d.dim_id is not null and d.code = p_key->>'attr' end
      and x.model_id is not distinct from (select mm.model_id from ul.model mm where mm.tenant_id = ul.t()
                                           and mm.application_id = p_app and mm.code = p_key->>'model');
    if p_kind = 'member_prop' and mid is not null then
      version := coalesce(version, (select created_tx from ul.member where tenant_id = ul.t() and member_id = mid));
      value := jsonb_build_object('created', ul.member_prop(mid, p_key->>'prop', '-infinity'), 'dated', value);
    end if;
  elsif p_kind = 'member_state' then
    select max(greatest(x.tx_from, coalesce(x.tx_to, 0))),
           jsonb_agg(jsonb_build_object('valid', x.valid, 'state', x.state) order by lower(x.valid) nulls first) filter (where x.tx_to is null)
      into version, value
    from ul.member_state x where x.tenant_id = ul.t() and x.member_id = mid;
    if mid is not null then version := coalesce(version, (select created_tx from ul.member where tenant_id = ul.t() and member_id = mid)); end if;
  elsif p_kind = 'attr_definition' then
    select 0, to_jsonb(a) - 'tenant_id' into version, value from ul.attr_definition a join ul.dim d on d.tenant_id = a.tenant_id and d.dim_id = a.dim_id
    where a.tenant_id = ul.t() and d.application_id = p_app and d.code = p_key->>'dim' and a.code = p_key->>'code';
  elsif p_kind = 'definition' then
    select max(greatest(x.activated_tx, coalesce(x.tx_to, 0))),
           jsonb_agg(jsonb_build_object('version', x.version, 'owner', x.owner)) filter (where x.status = 'active' and x.tx_to is null)
      into version, value
    from ul.definition x where x.tenant_id = ul.t() and x.kind = p_key->>'kind' and x.code = p_key->>'code'
      and x.owner = coalesce(p_key->>'owner', 'tenant') and (x.application_id is null or x.application_id = p_app) and x.status = 'active';
  elsif p_kind = 'link' and not p_key ? 'staged_link' then
    -- a link named by codes: it exists when a current link of its type joins the two members
    select l.tx_from, to_jsonb(l) - 'tenant_id' - 'tx' into version, value
    from ul.link l join ul.link_type t on t.tenant_id = l.tenant_id and t.link_type_id = l.link_type_id
      and t.application_id = p_app and t.code = p_key->>'type'
    join ul.member f on f.tenant_id = l.tenant_id and f.member_id = l.from_member_id and f.code = p_key->>'from'
    join ul.member tm on tm.tenant_id = l.tenant_id and tm.member_id = l.to_member_id and tm.code = p_key->>'to'
    where l.tenant_id = ul.t() and l.tx_to is null and l.change_set_id is null limit 1;
  elsif p_kind = 'link' then
    -- an ended link's version is its newest commit; a staged addition has none to go stale
    select greatest(o.tx_from, coalesce(o.tx_to, 0)), to_jsonb(o) - 'tenant_id' - 'tx' into version, value
    from ul.link s join ul.link o on o.tenant_id = s.tenant_id and o.link_id = s.ends_link_id
    where s.tenant_id = ul.t() and s.link_id = (p_key->>'staged_link')::bigint;
  end if;
end $$;

-- Stage one item in a draft change set. Refused (UL422) when it names what does not exist, or adds what does.
create function ul.ci_stage(p_cs uuid, p_kind text, p_op text, p_key jsonb, p_after jsonb default null,
                            p_reason text default null, p_author uuid default null, p_evidence jsonb default null) returns int language plpgsql as $$
declare c ul.change_set; o record; n int;
begin
  c := ul.cs_draft(p_cs);
  -- a link between members named by codes (a pack's, whose members may be added by this set) is an item of a link
  -- type with free change control; a link under change control is staged with ul.cs_add, ul.cs_end and ul.cs_move
  if p_kind = 'link' then
    if p_op <> 'add' or not exists (select 1 from ul.link_type t where t.tenant_id = ul.t() and t.application_id = c.application_id
                                    and t.code = p_key->>'type' and t.change_control is distinct from 'change_set') then
      raise exception 'link % is staged with ul.cs_add, ul.cs_end and ul.cs_move', p_key->>'type' using errcode = 'UL422'; end if;
  end if;
  if (p_kind, p_op) not in (('application','set'),('model','set'),('model_dimension','set'),('model_dimension','end'),('member','add'),
      ('member_prop','set'),('attribute','set'),('attribute','end'),('attr_definition','add'),('attr_definition','set'),('member_state','set'),('definition','activate'),
      ('meaning','set'),('link','add'),('model_account','set'),('model_account','end')) then
    raise exception 'a % item cannot %', p_kind, p_op using errcode = 'UL422'; end if;
  o := ul.ci_object(c.application_id, p_kind, p_key);
  if p_op = 'add' and o.version is not null then
    raise exception '% % already exists', p_kind, p_key using errcode = 'UL422'; end if;
  -- a member's property, attribute or state names a member that exists, or one an earlier item of this set adds
  if (p_kind in ('member_prop', 'attribute', 'member_state', 'model_account') or (p_kind = 'meaning' and not p_key ? 'dimension')) and not exists (select 1 from ul.member m join ul.dim d
       on d.tenant_id = m.tenant_id and d.dim_id = m.dim_id where m.tenant_id = ul.t() and d.application_id = c.application_id
       and d.code = p_key->>'dim' and m.code = p_key->>'code')
     and not exists (select 1 from ul.change_item i where i.tenant_id = ul.t() and i.change_set_id = p_cs and i.kind = 'member'
       and i.op = 'add' and i.object_key = jsonb_build_object('dim', p_key->>'dim', 'code', p_key->>'code')) then
    raise exception 'no member % in %', p_key->>'code', p_key->>'dim' using errcode = 'UL422'; end if;
  if p_op <> 'add' and o.version is null and p_kind in ('application', 'model') then
    raise exception 'no % %', p_kind, p_key->>'code' using errcode = 'UL422'; end if;
  if p_kind = 'model_account' then
    if not exists (select 1 from ul.model where tenant_id = ul.t() and application_id = c.application_id and code = p_key->>'model') then
      raise exception 'no model %', p_key->>'model' using errcode = 'UL422'; end if;
    if p_op = 'set' and coalesce(p_after->>'role', '') not in ('input', 'calc', 'receives') then
      raise exception 'a measure''s role in a model is input, calc or receives' using errcode = 'UL422'; end if;
    if p_op = 'end' and o.value is null then
      raise exception '% is not in model %', p_key->>'code', p_key->>'model' using errcode = 'UL422'; end if;
  end if;
  if p_kind = 'definition' and not exists (select 1 from ul.definition where tenant_id = ul.t() and kind = p_key->>'kind'
       and code = p_key->>'code' and owner = coalesce(p_key->>'owner', 'tenant') and version = (p_after->>'version')::int and status = 'draft') then
    raise exception 'no draft % % version %', p_key->>'kind', p_key->>'code', p_after->>'version' using errcode = 'UL422'; end if;
  select coalesce(max(item_no), 0) + 1 into n from ul.change_item where tenant_id = ul.t() and change_set_id = p_cs;
  insert into ul.change_item (tenant_id, change_set_id, item_no, kind, op, object_key, after, before, base_tx, reason, author_id, staged_tx, evidence, change_op)
  values (ul.t(), p_cs, n, p_kind, p_op, p_key, p_after, o.value, o.version, p_reason, coalesce(p_author, c.created_by),
          coalesce(nullif(current_setting('ul.tx', true), '')::bigint, c.created_tx), p_evidence,
          nullif(current_setting('ul.change_op', true), '')::int);   -- decision 215: the operation that staged it
  return n;
end $$;

create function ul.ci_stage_link(p_cs uuid, p_link bigint) returns int language plpgsql as $$
declare c ul.change_set; l ul.link; o record; n int;
begin
  c := ul.cs_draft(p_cs);
  select * into l from ul.link where tenant_id = ul.t() and link_id = p_link;
  o := ul.ci_object(c.application_id, 'link', jsonb_build_object('staged_link', p_link));
  select coalesce(max(item_no), 0) + 1 into n from ul.change_item where tenant_id = ul.t() and change_set_id = p_cs;
  insert into ul.change_item (tenant_id, change_set_id, item_no, kind, op, object_key, after, before, base_tx, author_id, staged_tx)
  values (ul.t(), p_cs, n, 'link', l.cs_op, jsonb_build_object('staged_link', p_link),
          to_jsonb(l) - 'tenant_id' - 'tx' - 'change_set_id', o.value, o.version, c.created_by,
          coalesce(nullif(current_setting('ul.tx', true), '')::bigint, c.created_tx));
  return n;
end $$;

-- Decision 199: refuse an item whose object changed after it was staged (or an addition of what now exists), naming the
-- item, its value then and now, and who changed it (the shape of decision 164 for cells).
create function ul.ci_check(p_item ul.change_item) returns void language plpgsql as $$
declare app int; o record; who text;
begin
  if p_item.kind = 'link' and p_item.op = 'add' and p_item.object_key ? 'staged_link' then return; end if;
  select application_id into app from ul.change_set where tenant_id = ul.t() and change_set_id = p_item.change_set_id;
  o := ul.ci_object(app, p_item.kind, p_item.object_key);
  if (p_item.op = 'add' and o.version is not null) or (p_item.op <> 'add' and o.version is distinct from p_item.base_tx) then
    select coalesce(p.display_name, p.principal_id::text) into who from ul.commit_log l
      join ul.principal p on p.tenant_id = l.tenant_id and p.principal_id = l.actor_id
    where l.tenant_id = ul.t() and l.tx = o.version;
    raise exception 'change item % (% % %) is stale: % changed it at commit % after it was staged; rebase the change set onto current',
      p_item.item_no, p_item.op, p_item.kind, p_item.object_key, coalesce(who, 'someone'), o.version
      using errcode = 'UL409', detail = jsonb_build_object('change_set', p_item.change_set_id, 'item', p_item.item_no,
        'kind', p_item.kind, 'object', p_item.object_key, 'then', p_item.before, 'now', o.value, 'changed_by', who,
        'changed_tx', o.version, 'base_tx', p_item.base_tx)::text;
  end if;
end $$;

-- Decision 199: re-read every item's object and take its current version and value as the base; an approved change set
-- goes back to submitted, because the approver signed the old preview. Returns the number of items whose base moved.
create function ul.cs_rebase(p_cs uuid) returns int language plpgsql as $$
declare c ul.change_set; i ul.change_item; o record; n int := 0;
begin
  select * into c from ul.change_set where tenant_id = ul.t() and change_set_id = p_cs for update;
  if c.status not in ('draft', 'submitted', 'approved') then raise exception 'change set % is %; nothing to rebase', c.title, c.status; end if;
  perform set_config('ul.cs_rebasing', p_cs::text, true);
  for i in select * from ul.change_item where tenant_id = ul.t() and change_set_id = p_cs order by item_no loop
    if i.kind = 'link' and i.op = 'add' and i.object_key ? 'staged_link' then continue; end if;
    o := ul.ci_object(c.application_id, i.kind, i.object_key);
    if i.op = 'add' and o.version is not null then
      perform set_config('ul.cs_rebasing', '', true);
      raise exception 'change item % adds % %, which now exists; remove it from the change set', i.item_no, i.kind, i.object_key
        using errcode = 'UL409'; end if;
    if i.op <> 'add' and o.version is distinct from i.base_tx then
      update ul.change_item set base_tx = o.version, before = o.value
      where tenant_id = ul.t() and change_set_id = p_cs and item_no = i.item_no;
      n := n + 1;
    end if;
  end loop;
  if c.status = 'approved' and n > 0 then
    update ul.change_set set status = 'submitted', approved_by = null, approved_tx = null, preview_hash = null
    where tenant_id = ul.t() and change_set_id = p_cs;
  end if;
  perform set_config('ul.cs_rebasing', '', true);
  return n;
end $$;

-- Decision 198: write one item at commit p_t (called by ul.cs_apply, in item order, with the change set applying).
create function ul.ci_apply(p_item ul.change_item, p_t bigint) returns void language plpgsql as $$
declare c ul.change_set; a jsonb := coalesce(p_item.after, '{}'); k jsonb := p_item.object_key; mid int; did int; mdl int;
  aid int; f date; ad ul.attr_definition;
begin
  select * into c from ul.change_set where tenant_id = ul.t() and change_set_id = p_item.change_set_id;
  f := coalesce((a->>'from')::date, c.effective);
  if p_item.kind in ('member_prop', 'attribute', 'member_state', 'model_account') then
    select m.member_id into mid from ul.member m join ul.dim d on d.tenant_id = m.tenant_id and d.dim_id = m.dim_id
    where m.tenant_id = ul.t() and d.application_id = c.application_id and d.code = k->>'dim' and m.code = k->>'code';
  end if;
  if p_item.kind = 'application' then
    update ul.application set name = coalesce(a->>'name', name),
      calendar_id = coalesce((a->>'calendar_id')::int, calendar_id),
      reporting_unit_id = coalesce((select unit_id from ul.unit where tenant_id = ul.t() and code = a->>'reporting_unit'), reporting_unit_id),
      tx_from = p_t
    where tenant_id = ul.t() and code = k->>'code';
  elsif p_item.kind = 'model' then
    update ul.model set kind = coalesce(a->>'kind', kind), tx_from = p_t
    where tenant_id = ul.t() and application_id = c.application_id and code = k->>'code';
  elsif p_item.kind = 'model_dimension' then
    select model_id into mdl from ul.model where tenant_id = ul.t() and application_id = c.application_id and code = k->>'model';
    select dim_id into did from ul.dim where tenant_id = ul.t() and application_id = c.application_id and code = k->>'dim';
    perform ul.dated_set('ul.model_dimension', jsonb_build_object('model_id', mdl, 'dim_id', did, 'application_id', c.application_id),
      case when p_item.op = 'end' then null else jsonb_build_object(
        'link_type_id', ul.lt(c.application_id, a->>'link_type'),
        'default_member_id', (select member_id from ul.member where tenant_id = ul.t() and dim_id = did and code = a->>'default_member'),
        'member_set_id', a->>'member_set_id') end, f, p_t);
  elsif p_item.kind = 'member' then
    select dim_id into did from ul.dim where tenant_id = ul.t() and application_id = c.application_id and code = k->>'dim';
    select coalesce(max(member_id), 0) + 1 into mid from ul.member where tenant_id = ul.t();
    insert into ul.member (tenant_id, member_id, dim_id, code, measure_type, default_unit_id, agg_op, created_tx)
    values (ul.t(), mid, did, k->>'code', coalesce(a->>'measure_type', 'none'),
            (select unit_id from ul.unit where tenant_id = ul.t() and code = a->>'default_unit'), coalesce(a->>'default_rollup', 'sum'), p_t);
    if a ? 'state' then
      insert into ul.member_state (tenant_id, member_id, state, valid, tx_from) values (ul.t(), mid, a->>'state', daterange(f, null), p_t);
    end if;
    -- an account's class (a pack's member, decision 203's builders): as the loader writes it
    if a ? 'statement_class' then
      insert into ul.account_class (tenant_id, account_id, statement_class, time_balance, rate_type, cf_category, consol_role, ic_flag, normal_sign, valid, tx_from)
      values (ul.t(), mid, a->>'statement_class', a->>'time_balance', a->>'rate_type', a->>'cf_category', coalesce(a->>'consol_role', 'none'),
              coalesce(a->>'consol_role', 'none') like 'ic\_%', (a->>'normal_sign')::smallint, '(,)', p_t);
    end if;
  elsif p_item.kind = 'link' then
    insert into ul.link (tenant_id, link_type_id, from_member_id, to_member_id, weight, props, valid, tx_from)
    select ul.t(), t.link_type_id, fm.member_id, tm.member_id, coalesce((a->>'weight')::numeric, 1), coalesce(a->'props', '{}'),
           daterange(coalesce((a->>'from')::date, c.effective), (a->>'to')::date), p_t
    from ul.link_type t
    join ul.member fm on fm.tenant_id = t.tenant_id and fm.dim_id = t.from_dim_id and fm.code = k->>'from'
    join ul.member tm on tm.tenant_id = t.tenant_id and tm.dim_id = t.to_dim_id and tm.code = k->>'to'
    where t.tenant_id = ul.t() and t.application_id = c.application_id and t.code = k->>'type';
    if not found then raise exception 'link % from % to %: a member is missing', k->>'type', k->>'from', k->>'to' using errcode = 'UL422'; end if;
  elsif p_item.kind = 'model_account' then
    select model_id into mdl from ul.model where tenant_id = ul.t() and application_id = c.application_id and code = k->>'model';
    update ul.model_account set tx_to = p_t where tenant_id = ul.t() and model_id = mdl and account_id = mid and tx_to is null;
    if p_item.op = 'set' then
      insert into ul.model_account (tenant_id, model_id, account_id, role, tx_from) values (ul.t(), mdl, mid, a->>'role', p_t);
    end if;
  elsif p_item.kind = 'member_prop' then
    perform ul.member_set_prop(mid, k->>'prop', a->>'value', f, p_t);
  elsif p_item.kind = 'attribute' then
    select x.* into ad from ul.attr_definition x join ul.dim d on d.tenant_id = x.tenant_id and d.dim_id = x.dim_id
    where x.tenant_id = ul.t() and d.application_id = c.application_id and d.code = k->>'dim' and x.code = k->>'attr';
    if ad.attr_id is null then raise exception 'no attribute % on %', k->>'attr', k->>'dim' using errcode = 'UL422'; end if;
    perform ul.dated_set('ul.member_attr', jsonb_build_object('member_id', mid, 'attr_id', ad.attr_id,
        'model_id', (select model_id from ul.model where tenant_id = ul.t() and application_id = c.application_id and code = k->>'model')),
      case when p_item.op = 'end' then null else jsonb_build_object('value', a->'value',
        'value_member_id', case when ad.data_type = 'member' then (select member_id from ul.member where tenant_id = ul.t()
                                and dim_id = ad.ref_dim_id and code = a->>'value') end) end, f, p_t);
  elsif p_item.kind = 'attr_definition' and p_item.op = 'set' then
    -- decision 213: a definition is tightened in place (ul.attr_definition_guard refuses widening a platform one)
    update ul.attr_definition x set allowed = coalesce(a->'allowed', x.allowed), checks = coalesce(a->'checks', x.checks),
           required = coalesce((a->>'required')::bool, x.required), default_value = coalesce(a->'default', x.default_value)
    from ul.dim d where d.tenant_id = x.tenant_id and d.dim_id = x.dim_id and x.tenant_id = ul.t() and d.application_id = c.application_id
      and d.code = k->>'dim' and x.code = k->>'code';
  elsif p_item.kind = 'attr_definition' then
    select dim_id into did from ul.dim where tenant_id = ul.t() and application_id = c.application_id and code = k->>'dim';
    select coalesce(max(attr_id), 0) + 1 into aid from ul.attr_definition where tenant_id = ul.t();
    insert into ul.attr_definition (tenant_id, attr_id, dim_id, code, data_type, allowed, ref_dim_id, per_model, required,
                                    checks, source, inherit_tree, default_value, platform)
    values (ul.t(), aid, did, k->>'code', a->>'data_type', a->'allowed',
            (select dim_id from ul.dim where tenant_id = ul.t() and application_id = c.application_id and code = a->>'ref_dim'),
            coalesce((a->>'per_model')::bool, false), coalesce((a->>'required')::bool, false),
            a->'checks', coalesce(a->>'source', 'value'), a->>'tree', a->'default', false);
  elsif p_item.kind = 'member_state' then
    perform ul.dated_set('ul.member_state', jsonb_build_object('member_id', mid), jsonb_build_object('state', a->>'state'), f, p_t);
  elsif p_item.kind = 'meaning' then
    perform ul.meaning_set(case when k ? 'dimension' then 'dim' else 'member' end,
      coalesce((select dim_id from ul.dim where tenant_id = ul.t() and application_id = c.application_id and code = k->>'dimension'),
               (select m.member_id from ul.member m join ul.dim d on d.tenant_id = m.tenant_id and d.dim_id = m.dim_id
                where m.tenant_id = ul.t() and d.application_id = c.application_id and d.code = k->>'dim' and m.code = k->>'code')),
      a->>'description', array(select jsonb_array_elements_text(coalesce(a->'synonyms', '[]'))), a->>'owner', a->>'example', p_t);
  elsif p_item.kind = 'definition' then
    -- activation is an item: the version it replaces is retired at the same commit
    update ul.definition set tx_to = p_t where tenant_id = ul.t() and kind = k->>'kind' and code = k->>'code'
      and owner = coalesce(k->>'owner', 'tenant') and status = 'active' and tx_to is null
      and coalesce(model_id, 0) = coalesce((select model_id from ul.definition where tenant_id = ul.t() and kind = k->>'kind' and code = k->>'code'
                                            and owner = coalesce(k->>'owner', 'tenant') and version = (a->>'version')::int), 0);
    update ul.definition set status = 'active', activated_tx = p_t where tenant_id = ul.t() and kind = k->>'kind' and code = k->>'code'
      and owner = coalesce(k->>'owner', 'tenant') and version = (a->>'version')::int and status = 'draft';
    if not found then raise exception 'no draft % % version % to activate', k->>'kind', k->>'code', a->>'version' using errcode = 'UL422'; end if;
  end if;
end $$;

-- Decision 198: once the tenant is live, the catalogue tables take writes only from ul.cs_apply (a change set that a
-- second person approved). Before go-live they are free: the pack loader, onboarding and tests write them directly.
-- Drafting a definition stays free; activating one is an item. Schema migrations run as the schema owner, whose
-- writes are not tenant writes and do not reach these rows.
create function ul.catalogue_guard() returns trigger language plpgsql as $$
declare live bigint; cs uuid; st text; r jsonb := to_jsonb(coalesce(new, old));
begin
  if tg_table_name = 'definition' then
    if not ((r->>'status') = 'active' and (tg_op = 'INSERT' or (to_jsonb(old)->>'status') <> 'active')) then return new; end if;
  end if;
  select live_from_tx into live from ul.tenant where tenant_id = (r->>'tenant_id')::uuid;
  if live is null then return coalesce(new, old); end if;
  cs := nullif(current_setting('ul.cs_applying', true), '')::uuid;
  if cs is not null then
    select status into st from ul.change_set where tenant_id = (r->>'tenant_id')::uuid and change_set_id = cs;
    if st = 'approved' then return coalesce(new, old); end if;
  end if;
  raise exception '% changes only through an approved change set once the tenant is live (decision 198): stage it with ul.ci_stage', tg_table_name
    using errcode = 'UL403';
end $$;
create trigger catalogue_guard before insert or update or delete on application for each row execute function ul.catalogue_guard();
create trigger catalogue_guard before insert or update or delete on model for each row execute function ul.catalogue_guard();
create trigger catalogue_guard before insert or update or delete on model_dimension for each row execute function ul.catalogue_guard();
create trigger catalogue_guard before insert or update or delete on member for each row execute function ul.catalogue_guard();
create trigger catalogue_guard before insert or update or delete on member_attr for each row execute function ul.catalogue_guard();
create trigger catalogue_guard before insert or update or delete on member_state for each row execute function ul.catalogue_guard();
create trigger catalogue_guard before insert or update or delete on attr_definition for each row execute function ul.catalogue_guard();
create trigger catalogue_guard before insert or update on definition for each row execute function ul.catalogue_guard();
create trigger catalogue_guard before insert or update or delete on model_account for each row execute function ul.catalogue_guard();

-- =====================================================================================================
-- Metadata catalogue, step C2 (decision 200; section 12 item 91). One compiled catalogue image per application and
-- metadata commit: what every Python reader needs to know about the catalogue as known at that commit (dimensions,
-- members and their dated properties, account classes, units, link types, the application, its models and their
-- dimensions, the definitions in force), hashed and stored. ul.cs_apply compiles it in the same transaction, so a
-- compile error rolls the change set back; a reader asks for the image at its commit (ul.catalogue_image_at), which
-- compiles and keeps one when the catalogue changed outside a change set (before go-live). The tables stay the record
-- and the SQL functions keep reading them; the image is a compiled copy, rebuilt from them at any time.
-- Not in the image yet: links and trees (closures by structure epoch) and the rule graph, so a snapshot keeps its
-- structure and rates hashes beside the catalogue hash (section 12 item 91 (i)).
-- =====================================================================================================
create table catalogue_image (
  tenant_id uuid not null, application_id int not null, meta_tx bigint not null,
  hash bytea not null, body jsonb not null, bytes int not null, compile_ms numeric not null,
  primary key (tenant_id, application_id, meta_tx),
  foreign key (tenant_id, application_id) references application,
  foreign key (tenant_id, meta_tx) references commit_log);
create index member_created_tx on member (tenant_id, created_tx);
create trigger catalogue_image_append_only before update or delete on catalogue_image
  for each row execute function ul.append_only();

-- The newest commit at or before p_tx (null: now) that changed the application's catalogue.
create function ul.catalogue_last_change(p_app int, p_tx bigint default null) returns bigint language sql stable as $$
  with t as (select coalesce(p_tx, (select max(tx) from ul.commit_log where tenant_id = ul.t())) x)
  select max(v) from (
    -- a member of any application counts (one index lookup instead of a scan of every member; an image compiled once
    -- more for another application's new member is equal to the one before)
    select max(m.created_tx) v from ul.member m, t where m.tenant_id = ul.t() and m.created_tx <= t.x
    union all select max(c) from (select a.tx_from c from ul.member_attr a where a.tenant_id = ul.t()
      union all select a.tx_to from ul.member_attr a where a.tenant_id = ul.t()
      union all select a.tx_from from ul.member_state a where a.tenant_id = ul.t()
      union all select a.tx_to from ul.member_state a where a.tenant_id = ul.t()
      union all select a.tx_from from ul.account_class a where a.tenant_id = ul.t()
      union all select a.tx_to from ul.account_class a where a.tenant_id = ul.t()
      union all select a.tx_from from ul.model_dimension a where a.tenant_id = ul.t() and a.application_id = p_app
      union all select a.tx_to from ul.model_dimension a where a.tenant_id = ul.t() and a.application_id = p_app
      union all select a.tx_from from ul.application a where a.tenant_id = ul.t() and a.application_id = p_app
      union all select a.tx_from from ul.model a where a.tenant_id = ul.t() and a.application_id = p_app
      union all select a.activated_tx from ul.definition a where a.tenant_id = ul.t() and (a.application_id is null or a.application_id = p_app)
      union all select a.tx_to from ul.definition a where a.tenant_id = ul.t() and a.status = 'active' and (a.application_id is null or a.application_id = p_app)) x, t
      where c <= t.x) y $$;

-- The image of the application's catalogue as known at commit p_tx. Raises (UL422) when the catalogue does not hold
-- together, so ul.cs_apply rolls back a change set that would leave it so.
create function ul.catalogue_compile(p_app int, p_tx bigint) returns jsonb language plpgsql stable as $$
declare img jsonb; bad text;
begin
  select string_agg(format('model %s: default member %s is not a member of %s', mo.code, m.code, d.code), '; ') into bad
  from ul.model_dimension md join ul.model mo on mo.tenant_id = md.tenant_id and mo.model_id = md.model_id
  join ul.dim d on d.tenant_id = md.tenant_id and d.dim_id = md.dim_id
  join ul.member m on m.tenant_id = md.tenant_id and m.member_id = md.default_member_id
  where md.tenant_id = ul.t() and md.application_id = p_app and md.tx @> p_tx and m.dim_id <> md.dim_id;
  select concat_ws('; ', bad, string_agg(format('model %s: link type %s does not arrange %s', mo.code, lt.code, d.code), '; ')) into bad
  from ul.model_dimension md join ul.model mo on mo.tenant_id = md.tenant_id and mo.model_id = md.model_id
  join ul.dim d on d.tenant_id = md.tenant_id and d.dim_id = md.dim_id
  join ul.link_type lt on lt.tenant_id = md.tenant_id and lt.link_type_id = md.link_type_id
  where md.tenant_id = ul.t() and md.application_id = p_app and md.tx @> p_tx and md.dim_id not in (lt.from_dim_id, lt.to_dim_id);
  if bad <> '' then raise exception 'the catalogue does not hold together: %', bad using errcode = 'UL422'; end if;
  select jsonb_build_object(
    'application', ul.catalogue_row_at('application', p_app, p_tx) - 'tenant_id',
    'models', (select coalesce(jsonb_agg(ul.catalogue_row_at('model', mo.model_id, p_tx) - 'tenant_id' order by mo.model_id), '[]')
               from ul.model mo where mo.tenant_id = ul.t() and mo.application_id = p_app),
    'model_dimensions', (select coalesce(jsonb_agg(jsonb_build_array(md.model_id, md.dim_id, md.link_type_id, md.default_member_id,
                            md.member_set_id, md.valid::text) order by md.model_id, md.dim_id, lower(md.valid) nulls first), '[]')
                         from ul.model_dimension md where md.tenant_id = ul.t() and md.application_id = p_app and md.tx @> p_tx),
    'units', (select coalesce(jsonb_agg(jsonb_build_array(u.unit_id, u.code, u.kind, u.scale) order by u.unit_id), '[]')
              from ul.unit u where u.tenant_id = ul.t()),
    'dims', (select coalesce(jsonb_agg(jsonb_build_array(d.dim_id, d.code, d.role, d.slot) order by d.dim_id), '[]')
             from ul.dim d where d.tenant_id = ul.t() and d.application_id = p_app),
    -- [id, dim, code, measure type, default unit, default rollup] as created; dated changes in member_props
    'members', (select coalesce(jsonb_agg(jsonb_build_array(m.member_id, m.dim_id, m.code, m.measure_type, m.default_unit_id, m.agg_op)
                                          order by m.member_id), '[]')
                from ul.member m join ul.dim d on d.tenant_id = m.tenant_id and d.dim_id = m.dim_id
                where m.tenant_id = ul.t() and d.application_id = p_app and m.created_tx <= p_tx),
    'member_props', (select coalesce(jsonb_agg(jsonb_build_array(a.member_id, ad.code, a.valid::text, a.value #>> '{}')
                                               order by a.member_id, ad.code, lower(a.valid) nulls first), '[]')
                     from ul.member_attr a join ul.attr_definition ad on ad.tenant_id = a.tenant_id and ad.attr_id = a.attr_id and ad.dim_id is null
                     where a.tenant_id = ul.t() and a.model_id is null and a.tx @> p_tx),
    -- [account, valid, statement class, time balance, rate type, cash flow category, consolidation role, normal sign]
    'account_classes', (select coalesce(jsonb_agg(jsonb_build_array(c.account_id, c.valid::text, c.statement_class, c.time_balance, c.rate_type,
                                                  c.cf_category, c.consol_role, c.normal_sign) order by c.account_id, lower(c.valid) nulls first), '[]')
                        from ul.account_class c where c.tenant_id = ul.t() and c.tx @> p_tx),
    'link_types', (select coalesce(jsonb_agg(jsonb_build_array(t.link_type_id, t.code, t.semantic, t.from_dim_id, t.to_dim_id, t.change_control)
                                             order by t.link_type_id), '[]')
                   from ul.link_type t where t.tenant_id = ul.t() and t.application_id = p_app),
    'definitions', (select coalesce(jsonb_agg(jsonb_build_array(x.kind, x.code, x.owner, x.version, x.model_id, encode(x.body_hash, 'hex'), x.valid::text)
                                              order by x.kind, x.code, x.owner, x.version), '[]')
                    from ul.definition x where x.tenant_id = ul.t() and x.status = 'active' and x.tx @> p_tx
                      and (x.application_id is null or x.application_id = p_app)))
  into img;
  return img;
end $$;

-- Compile and keep the image at p_tx (a metadata commit); returns its hash. Called by ul.cs_apply.
create function ul.catalogue_publish(p_app int, p_tx bigint) returns bytea language plpgsql as $$
declare img jsonb; t0 timestamptz := clock_timestamp(); h bytea;
begin
  if exists (select 1 from ul.catalogue_image where tenant_id = ul.t() and application_id = p_app and meta_tx = p_tx) then
    return (select hash from ul.catalogue_image where tenant_id = ul.t() and application_id = p_app and meta_tx = p_tx); end if;
  img := ul.catalogue_compile(p_app, p_tx);
  h := sha256(convert_to(img::text, 'utf8'));
  insert into ul.catalogue_image (tenant_id, application_id, meta_tx, hash, body, bytes, compile_ms)
  values (ul.t(), p_app, p_tx, h, img, octet_length(img::text), extract(epoch from clock_timestamp() - t0) * 1000)
  on conflict do nothing;          -- two readers compiling one commit at once keep one image (they are equal)
  return h;
end $$;

-- The image a reader at commit p_tx (null: now) reads: the one of the newest metadata commit at or before it,
-- compiled and kept first when the catalogue changed outside a change set (the loader before go-live).
create function ul.catalogue_image_at(p_app int, p_tx bigint default null, out meta_tx bigint, out hash bytea, out body jsonb)
language plpgsql as $$
begin
  meta_tx := ul.catalogue_last_change(p_app, p_tx);
  if meta_tx is null then raise exception 'application % has no catalogue at commit %', p_app, p_tx; end if;
  perform ul.catalogue_publish(p_app, meta_tx);
  select i.hash, i.body into hash, body from ul.catalogue_image i where i.tenant_id = ul.t() and i.application_id = p_app and i.meta_tx = catalogue_image_at.meta_tx;
end $$;

-- An approved snapshot pins the catalogue hash it was read with, beside its structure and rates hashes.
alter table snapshot add column catalogue_hash bytea;
create function ul.snapshot_catalogue() returns trigger language plpgsql as $$
begin
  new.catalogue_hash := (select x.hash from ul.catalogue_image_at(new.application_id, new.as_of_tx) x);
  return new;
end $$;
create trigger snapshot_catalogue before insert on snapshot for each row execute function ul.snapshot_catalogue();

-- =====================================================================================================
-- Metadata catalogue, step C3 (decisions 197, 202, 204; section 12 item 91). The kind registry, meaning cards,
-- search and model health. The catalogue API on the gateway (decision 201) reads these through ledger.* functions.
-- =====================================================================================================

-- Decision 197: the kinds of catalogue object, as platform data (the same for every tenant; no tenant_id): identity,
-- fields and where each is stored, versioning, effects (the words of ul.link_effect), who approves, editors, actions
-- and the health checks that apply. A screen builds its inspector from a kind's fields, so a new field shows with no
-- front-end change.
create table object_kind (
  kind text primary key, label text not null, identity text not null,
  fields jsonb not null,            -- [{"name", "stored_in", "type", "required"}]
  versioning text not null check (versioning in ('dated', 'versions', 'append_only', 'two_clocks')),
  effects text[] not null default '{}', approver text not null default 'model_owner',
  editors text[] not null default '{}', actions text[] not null default '{}', lint text[] not null default '{}');
create trigger object_kind_append_only before update or delete on object_kind for each row execute function ul.append_only();
insert into object_kind (kind, label, identity, fields, versioning, effects, editors, actions, lint) values
 ('application', 'Application', 'code', '[{"name":"name","stored_in":"application.name","type":"text","required":true},{"name":"calendar","stored_in":"application.calendar_id","type":"calendar","required":true},{"name":"reporting_unit","stored_in":"application.reporting_unit_id","type":"unit","required":true}]', 'versions', '{claims,statements}', '{inspector}', '{set}', '{}'),
 ('model', 'Model', 'application, code', '[{"name":"kind","stored_in":"model.kind","type":"list","required":true}]', 'versions', '{plans,definitions}', '{model_table,inspector}', '{set}', '{}'),
 ('qualifier', 'Dimension (qualifier)', 'application, code', '[{"name":"role","stored_in":"dim.role","type":"list","required":true},{"name":"slot","stored_in":"dim.slot","type":"number","required":false},{"name":"meaning","stored_in":"meaning","type":"meaning","required":true}]', 'append_only', '{claims,plans,checks}', '{model_table,inspector}', '{add,set_meaning}', '{no_meaning}'),
 ('member', 'Member', 'dimension, code', '[{"name":"state","stored_in":"member_state.state","type":"list","required":false},{"name":"meaning","stored_in":"meaning","type":"meaning","required":false}]', 'two_clocks', '{claims,plans,statements}', '{grid,tree,inspector}', '{add,set_state,move,retire,hide,set_meaning}', '{member_in_no_tree,required_attribute_missing}'),
 ('measure', 'Measure (account)', 'dimension Account, code', '[{"name":"measure_type","stored_in":"member_attr measure_type","type":"list","required":true},{"name":"default_unit","stored_in":"member_attr default_unit","type":"unit","required":false},{"name":"default_rollup","stored_in":"member_attr default_rollup","type":"list","required":true},{"name":"statement_class","stored_in":"account_class.statement_class","type":"list","required":true},{"name":"time_balance","stored_in":"account_class.time_balance","type":"list","required":true},{"name":"meaning","stored_in":"meaning","type":"meaning","required":true}]', 'two_clocks', '{claims,plans,definitions,checks,statements}', '{model_table,inspector}', '{add,set_type,set_meaning,retire,hide}', '{no_meaning,measure_unused}'),
 ('attribute_definition', 'Attribute definition', 'dimension, code', '[{"name":"data_type","stored_in":"attr_definition.data_type","type":"list","required":true},{"name":"required","stored_in":"attr_definition.required","type":"bool","required":true}]', 'append_only', '{checks}', '{inspector}', '{add}', '{}'),
 ('attribute', 'Attribute value', 'member, attribute, model', '[{"name":"value","stored_in":"member_attr.value","type":"by_definition","required":true}]', 'two_clocks', '{plans,checks}', '{grid,inspector}', '{set,end}', '{}'),
 ('link_type', 'Link type', 'application, code', '[{"name":"semantic","stored_in":"link_type.semantic","type":"list","required":true},{"name":"change_control","stored_in":"link_type.change_control","type":"list","required":true}]', 'append_only', '{claims,plans,checks,statements}', '{inspector}', '{add}', '{}'),
 ('link', 'Link', 'type, from, to', '[{"name":"weight","stored_in":"link.weight","type":"number","required":true},{"name":"valid","stored_in":"link.valid","type":"daterange","required":true}]', 'two_clocks', '{claims,plans,checks,statements}', '{tree,grid}', '{add,end,move}', '{}'),
 ('profile', 'Profile', 'code', '[{"name":"required_qualifiers","stored_in":"definition.body","type":"json","required":true}]', 'versions', '{claims,checks}', '{inspector}', '{draft,activate}', '{}'),
 ('basis_member', 'Basis member', 'dimension Basis, code', '[{"name":"root","stored_in":"link basis","type":"list","required":true}]', 'two_clocks', '{claims,plans}', '{tree}', '{add,retire}', '{}'),
 ('rule', 'Rule', 'code, version', '[{"name":"source","stored_in":"definition.body.source","type":"rule","required":true}]', 'versions', '{plans,definitions}', '{rule_editor}', '{draft,activate,retire}', '{}'),
 ('contract', 'Model contract', 'code, version', '[{"name":"timing","stored_in":"definition.body.timing","type":"json","required":true}]', 'versions', '{plans}', '{inspector}', '{draft,activate,retire}', '{}'),
 ('check', 'Check', 'code, version', '[{"name":"body","stored_in":"definition.body","type":"json","required":true}]', 'versions', '{checks}', '{inspector}', '{draft,activate,retire}', '{}'),
 ('grid', 'Grid', 'code, version', '[{"name":"rows","stored_in":"definition.body.rows","type":"json","required":true},{"name":"columns","stored_in":"definition.body.columns","type":"json","required":false}]', 'versions', '{}', '{grid_designer}', '{draft,activate,retire}', '{}'),
 ('form', 'Form', 'code, version', '[{"name":"body","stored_in":"definition.body","type":"json","required":true}]', 'versions', '{}', '{grid_designer}', '{draft,activate,retire}', '{}'),
 ('report', 'Report', 'code, version', '[{"name":"body","stored_in":"definition.body","type":"json","required":true}]', 'versions', '{statements}', '{grid_designer}', '{draft,activate,retire}', '{}'),
 ('workflow', 'Workflow', 'code, version', '[{"name":"body","stored_in":"definition.body","type":"json","required":true}]', 'versions', '{}', '{inspector}', '{draft,activate,retire}', '{}'),
 ('policy', 'Approval policy', 'code, version', '[{"name":"body","stored_in":"definition.body","type":"json","required":true}]', 'versions', '{}', '{inspector}', '{draft,activate,retire}', '{}');

-- Decision 202: a meaning card per catalogue object: what it is, the words people use for it, who owns it and an
-- example. One current card per object; a change closes the card it replaces (tx clock). kind member covers measures
-- (members of the account dimension); kind dim covers qualifiers.
create table meaning (
  tenant_id uuid not null, kind text not null check (kind in ('member', 'dim')), object_id int not null,
  description text not null check (length(description) >= 10), synonyms text[] not null default '{}', owner text, example text,
  tx_from bigint not null, tx_to bigint,
  tx int8range generated always as (int8range(tx_from, tx_to)) stored,
  foreign key (tenant_id, tx_from) references commit_log,
  exclude using gist (tenant_id with =, kind with =, object_id with =, tx with &&));
create trigger meaning_close before update or delete on meaning for each row execute function ul.close_only();
create trigger catalogue_guard before insert or update or delete on meaning for each row execute function ul.catalogue_guard();
create index meaning_search on meaning using gin (to_tsvector('simple', description || ' ' || coalesce(owner, '') || ' ' || coalesce(example, '')))
  where tx_to is null;

create function ul.meaning_set(p_kind text, p_object int, p_description text, p_synonyms text[], p_owner text, p_example text, p_t bigint)
returns void language plpgsql as $$
begin
  if p_object is null then raise exception 'no % to give a meaning', p_kind using errcode = 'UL422'; end if;
  update ul.meaning set tx_to = p_t where tenant_id = ul.t() and kind = p_kind and object_id = p_object and tx_to is null;
  insert into ul.meaning (tenant_id, kind, object_id, description, synonyms, owner, example, tx_from)
  values (ul.t(), p_kind, p_object, p_description, coalesce(p_synonyms, '{}'), p_owner, p_example, p_t);
end $$;

-- Search the catalogue by code, synonym or the words of a card (PostgreSQL full-text search, simple dictionary).
-- Best first: an exact code, then a synonym, then a code containing the words, then the card's text.
create function ul.catalogue_search(p_app int, p_text text, p_limit int default 20)
returns table (kind text, dimension text, code text, description text, match text, rank real) language sql stable as $$
  with q as (select lower(trim(p_text)) t, plainto_tsquery('simple', p_text) ts),
  o as (select 'measure'::text k, d.code dimension, m.code, mn.description, mn.synonyms, mn.owner, mn.example, d.role
        from ul.member m join ul.dim d on d.tenant_id = m.tenant_id and d.dim_id = m.dim_id
        left join ul.meaning mn on mn.tenant_id = m.tenant_id and mn.kind = 'member' and mn.object_id = m.member_id and mn.tx_to is null
        where m.tenant_id = ul.t() and d.application_id = p_app
        union all
        select 'qualifier', d.code, d.code, mn.description, mn.synonyms, mn.owner, mn.example, d.role
        from ul.dim d left join ul.meaning mn on mn.tenant_id = d.tenant_id and mn.kind = 'dim' and mn.object_id = d.dim_id and mn.tx_to is null
        where d.tenant_id = ul.t() and d.application_id = p_app),
  r as (select case when o.k = 'measure' and o.role <> 'account' then 'member' else o.k end kind, o.dimension, o.code, o.description,
               case when lower(o.code) = q.t then 'code'
                    when exists (select 1 from unnest(o.synonyms) y where lower(y) = q.t) then 'synonym'
                    when lower(o.code) like '%' || replace(q.t, ' ', '_') || '%' then 'code'
                    when exists (select 1 from unnest(o.synonyms) y where lower(y) like '%' || q.t || '%') then 'synonym'
                    when o.description is not null and to_tsvector('simple', o.description || ' ' || coalesce(o.owner, '') || ' ' || coalesce(o.example, '')) @@ q.ts then 'meaning'
               end match,
               case when lower(o.code) = q.t then 4 when exists (select 1 from unnest(o.synonyms) y where lower(y) = q.t) then 3
                    when lower(o.code) like '%' || replace(q.t, ' ', '_') || '%' then 2
                    else coalesce(ts_rank(to_tsvector('simple', coalesce(o.description, '') || ' ' || array_to_string(o.synonyms, ' ')), q.ts), 0) + 1 end::real rank
        from o, q)
  select kind, dimension, code, description, match, rank from r where match is not null
  order by rank desc, kind, code limit greatest(least(coalesce(p_limit, 20), 200), 1) $$;

-- Decision 204: model health, worked out from the tables now. error: blocks go-live (ul.go_live_checks); warning:
-- shown in Build with its fix. Findings: no_meaning (a measure or a qualifier with no card), required_attribute_missing,
-- measure_unused (a leaf account no claim, model, definition or link uses), member_in_no_tree (a member of a dimension
-- arranged by a hierarchy link type that is in none of its trees).
create function ul.catalogue_health(p_app int)
returns table (severity text, finding text, kind text, object text, detail text, fix text) language sql stable as $$
  select 'error', 'no_meaning', 'measure', m.code, 'the measure has no meaning card', 'write its meaning (description, synonyms, owner, example)'
  from ul.member m join ul.dim d on d.tenant_id = m.tenant_id and d.dim_id = m.dim_id and d.role = 'account'
  where m.tenant_id = ul.t() and d.application_id = p_app
    and not exists (select 1 from ul.meaning x where x.tenant_id = m.tenant_id and x.kind = 'member' and x.object_id = m.member_id and x.tx_to is null)
  union all
  select 'error', 'no_meaning', 'qualifier', d.code, 'the dimension has no meaning card', 'write its meaning (description, synonyms, owner, example)'
  from ul.dim d where d.tenant_id = ul.t() and d.application_id = p_app and d.role <> 'derived'
    and not exists (select 1 from ul.meaning x where x.tenant_id = d.tenant_id and x.kind = 'dim' and x.object_id = d.dim_id and x.tx_to is null)
  union all
  select 'error', 'required_attribute_missing', 'member', d.code || ' ' || m.code, format('attribute %s is required and has no value', a.code),
         'set the attribute'
  from ul.attr_definition a join ul.dim d on d.tenant_id = a.tenant_id and d.dim_id = a.dim_id
  join ul.member m on m.tenant_id = a.tenant_id and m.dim_id = a.dim_id
  where a.tenant_id = ul.t() and d.application_id = p_app and a.required
    and not exists (select 1 from ul.member_attr v where v.tenant_id = a.tenant_id and v.member_id = m.member_id and v.attr_id = a.attr_id and v.tx_to is null)
  union all
  select 'warning', 'measure_unused', 'measure', m.code, 'no claim, model, definition or link uses this account', 'use it in a model or retire it'
  from ul.member m join ul.dim d on d.tenant_id = m.tenant_id and d.dim_id = m.dim_id and d.role = 'account'
  where m.tenant_id = ul.t() and d.application_id = p_app
    and not exists (select 1 from ul.claim c where c.tenant_id = m.tenant_id and c.account_id = m.member_id)
    and not exists (select 1 from ul.model_account x where x.tenant_id = m.tenant_id and x.account_id = m.member_id and x.tx_to is null)
    and not exists (select 1 from ul.definition_ref r where r.tenant_id = m.tenant_id and r.to_member_id = m.member_id)
    and not exists (select 1 from ul.link l where l.tenant_id = m.tenant_id and l.tx_to is null and l.change_set_id is null
                    and (l.from_member_id = m.member_id or l.to_member_id = m.member_id)
                    and l.link_type_id <> ul.lt(p_app, 'account_rollup'))
    and exists (select 1 from ul.link l where l.tenant_id = m.tenant_id and l.tx_to is null and l.from_member_id = m.member_id
                and l.link_type_id = ul.lt(p_app, 'account_rollup'))
    and not exists (select 1 from ul.link l where l.tenant_id = m.tenant_id and l.tx_to is null and l.to_member_id = m.member_id
                    and l.link_type_id = ul.lt(p_app, 'account_rollup'))
  union all
  select 'warning', 'member_in_no_tree', 'member', d.code || ' ' || m.code, format('in no %s tree', d.code), 'place it in a tree or retire it'
  from ul.member m join ul.dim d on d.tenant_id = m.tenant_id and d.dim_id = m.dim_id
  where m.tenant_id = ul.t() and d.application_id = p_app
    and exists (select 1 from ul.link_type t where t.tenant_id = d.tenant_id and t.application_id = p_app and t.semantic = 'hierarchy'
                and t.from_dim_id = d.dim_id and t.to_dim_id = d.dim_id)
    and not exists (select 1 from ul.link l join ul.link_type t on t.tenant_id = l.tenant_id and t.link_type_id = l.link_type_id
                    and t.semantic = 'hierarchy' and t.from_dim_id = d.dim_id
                    where l.tenant_id = m.tenant_id and l.tx_to is null and l.change_set_id is null
                      and (l.from_member_id = m.member_id or l.to_member_id = m.member_id))
  order by 1, 2, 4 $$;

-- What a screen or an agent reads (decision 201's catalogue API, through the gateway): the kinds, search, health.
create function ledger.catalogue_kinds() returns setof jsonb language sql stable security definer
set search_path = pg_catalog, ul, pg_temp as $$
  select to_jsonb(k) from ul.object_kind k, ul.bind_login() b order by k.kind $$;
create function ledger.catalogue_search(p_text text, p_limit int default 20) returns setof jsonb language plpgsql stable security definer
set search_path = pg_catalog, ul, pg_temp as $$
declare b ul.login_binding := ul.bind_login();
begin
  return query select to_jsonb(x) from ul.catalogue_search(b.application_id, p_text, p_limit) x;
end $$;
create function ledger.catalogue_health() returns setof jsonb language plpgsql stable security definer
set search_path = pg_catalog, ul, pg_temp as $$
declare b ul.login_binding := ul.bind_login();
begin
  return query select to_jsonb(x) from ul.catalogue_health(b.application_id) x
               union all select to_jsonb(y) from ul.health_typed_values(b.application_id, current_date) y;   -- decision 214
end $$;

-- =====================================================================================================
-- Metadata catalogue, step C4 (decisions 203 and 198's builders; section 12 item 91). A pack applied to a live tenant
-- (the loader, the Essbase and ERP/HR builders, which produce packs) becomes a submitted change set of items, each with
-- its evidence; a reviewer accepts or rejects each item before a second person approves; a rejected item is left out
-- at apply. Acceptance is counted per author (an agent or a person) and per kind of item.
-- =====================================================================================================
create function ul.ci_decide(p_cs uuid, p_item int, p_outcome text, p_reviewer uuid) returns void language plpgsql as $$
declare i ul.change_item; st text; ak text;
begin
  select status into st from ul.change_set where tenant_id = ul.t() and change_set_id = p_cs;
  if st is distinct from 'submitted' then raise exception 'items are accepted or rejected while the change set is submitted (it is %)', st; end if;
  select * into i from ul.change_item where tenant_id = ul.t() and change_set_id = p_cs and item_no = p_item;
  if i.item_no is null then raise exception 'no item % in the change set', p_item; end if;
  if i.kind = 'link' and i.object_key ? 'staged_link' then raise exception 'a staged link is decided with its change set, not alone'; end if;
  select kind into ak from ul.principal where tenant_id = ul.t() and principal_id = p_reviewer;
  if ak is distinct from 'person' then raise exception 'only a person decides a change item'; end if;
  if p_reviewer = i.author_id then raise exception 'the author of an item does not decide it'; end if;
  perform set_config('ul.ci_deciding', p_cs::text, true);
  update ul.change_item set outcome = p_outcome, decided_by = p_reviewer where tenant_id = ul.t() and change_set_id = p_cs and item_no = p_item;
  perform set_config('ul.ci_deciding', '', true);
end $$;

-- Acceptance of applied change sets' items by author and kind (decision 203; beside decision 71's accuracy view).
-- An item applied with no decision counts as accepted with its change set.
create view v_change_item_acceptance with (security_invoker = true) as
select i.tenant_id, i.author_id, p.display_name author, p.kind author_kind, i.kind item_kind,
       count(*) filter (where i.outcome is distinct from 'rejected') accepted,
       count(*) filter (where i.outcome = 'rejected') rejected,
       ul.round_half_even(count(*) filter (where i.outcome is distinct from 'rejected')::numeric / count(*), 4) acceptance
from ul.change_item i join ul.change_set c on c.tenant_id = i.tenant_id and c.change_set_id = i.change_set_id and c.status = 'applied'
join ul.principal p on p.tenant_id = i.tenant_id and p.principal_id = i.author_id
group by 1, 2, 3, 4, 5;

-- =====================================================================================================
-- Metadata catalogue, step C4: change sets through the API (decisions 201 and 203; section 12 item 91 (l)). One door
-- for people and agents: open, stage, preview, submit, decide, approve, apply. An agent drafts only: it needs the
-- capability propose_structure somewhere in the application, and it never decides, approves or applies (decision 27).
-- Who may request and who approves per dimension is decision 181's policy (item 92, not built): until then any person
-- bound to the application may request, a login allowed to approve decides items and approves, and four eyes and
-- the access check (118) hold as in ul.cs_approve.
-- =====================================================================================================
-- Decision 181: who may request and who approves a structure change, per dimension. An approval_policy definition
-- with {"applies_to": "structure", "dimension": code, "request": "anyone" | "request_structure", "approve": "approver"
-- | "subtree_owner", "free_until_live": bool} governs every member of that dimension a change set touches (a link's
-- ends, a member item's member). request_structure: the author holds a responsibility link carrying that capability on
-- the member or a member above it. subtree_owner: the approver holds a responsibility link (read or write) on the
-- member or a member above it, in any tree of the dimension on the change set's effective date. free_until_live: no
-- check until the tenant goes live. Four eyes and agent-drafts-only hold as before (ul.change_set_status).
-- A policy may also apply to one link type ({"applies_to": "links", "link_type": code, ...}): it governs the member at
-- the from end of every link of that type the change set adds or ends, in whatever dimension, as a dimension's policy
-- governs its members (the 181 row's policy per link type). Either policy may name a role for a step: "request" or
-- "approve" "role:<code>" takes the author or the approver to hold that role (principal_role) on the effective date.
create function ul.cs_policy_check(p_cs uuid, p_step text, p_who uuid) returns void language plpgsql as $$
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
end $$;

-- Decision 229: structure freeze windows. A freeze_window definition {"dimension": code | "tree": code, and either
-- "from"/"to" dates, or "recurring": "period_end" with "days_before"/"days_after" around every period end of the
-- application's calendar, and optionally "exempt_role": code} stops ul.cs_apply, on the day it applies, for a change set
-- that touches a member of the dimension or a link of the tree while a window is open, unless the person applying holds
-- the exempt role. The set can still be drafted, submitted and approved; it is checked again in full when applied after.
alter table definition drop constraint definition_kind_check;
alter table definition add constraint definition_kind_check check (kind in (
    'rule','rule_set','check','member_set','form','report','book','variance','data_contract','export',
    'approval_policy','ai_policy','ai_prompt','journal_template','materiality','allocation','spread_profile',
    'workflow','close_task_template','notification_rule','smart_list','consolidation_settings','test',
    'promotion_package','json_schema','control','extension_pack','consolidation_journal',
    'model_contract','rolling_forecast','transform','grid','freeze_window'));

create function ul.cs_frozen_by(p_cs uuid, p_actor uuid, p_day date default current_date)
returns table (window_code text, member text, until date) language sql stable as $$
  with c as (select * from ul.change_set where tenant_id = ul.t() and change_set_id = p_cs),
       fw as (select d.code, d.body from ul.definition d, c
              where d.tenant_id = ul.t() and d.application_id = c.application_id and d.kind = 'freeze_window' and d.status = 'active' and d.tx_to is null),
       touched as (select t.member_id from ul.cs_touched(p_cs) t
                   union
                   select m.member_id from ul.change_item i join c on true
                   join ul.dim dd on dd.tenant_id = i.tenant_id and dd.application_id = c.application_id and dd.code = i.object_key->>'dim'
                   join ul.member m on m.tenant_id = i.tenant_id and m.dim_id = dd.dim_id and m.code = i.object_key->>'code'
                   where i.tenant_id = ul.t() and i.change_set_id = p_cs),
       open_now as (
         select fw.code, fw.body, (fw.body->>'to')::date until from fw
         where not fw.body ? 'recurring' and (fw.body->>'from')::date <= p_day and (fw.body->>'to' is null or p_day <= (fw.body->>'to')::date)
         union all
         select fw.code, fw.body, max(p.ends + coalesce((fw.body->>'days_after')::int, 0)) from fw, c
         join ul.application a on a.tenant_id = ul.t() and a.application_id = c.application_id
         join ul.period p on p.tenant_id = ul.t() and p.calendar_id = a.calendar_id and p.grain = 'period'
         where fw.body->>'recurring' = 'period_end'
           and p_day between p.ends - coalesce((fw.body->>'days_before')::int, 0) and p.ends + coalesce((fw.body->>'days_after')::int, 0)
         group by fw.code, fw.body),
       exempt as (select ro.code from ul.principal_role pr join ul.role ro on ro.tenant_id = pr.tenant_id and ro.role_id = pr.role_id, c
                  where pr.tenant_id = ul.t() and pr.principal_id = p_actor and pr.tx_to is null and pr.valid @> p_day and ro.application_id = c.application_id)
  select o.code, m.code, o.until from open_now o, c
  join touched x on true join ul.member m on m.tenant_id = ul.t() and m.member_id = x.member_id
  where not exists (select 1 from exempt e where e.code = o.body->>'exempt_role')
    and ((o.body ? 'dimension' and m.dim_id = (select dim_id from ul.dim where tenant_id = ul.t() and application_id = c.application_id and code = o.body->>'dimension'))
      or (o.body ? 'tree' and exists (select 1 from ul.link l where l.tenant_id = ul.t() and l.change_set_id = p_cs
                                       and l.link_type_id = ul.lt(c.application_id, o.body->>'tree')
                                       and m.member_id in (l.from_member_id, l.to_member_id))))
  order by 1, 2 $$;

create function ul.cs_freeze_check(p_cs uuid, p_actor uuid) returns void language plpgsql as $$
declare f record;
begin
  select * into f from ul.cs_frozen_by(p_cs, p_actor) limit 1;
  if f.window_code is not null then
    raise exception 'change set % touches %, which freeze window % holds %; it applies once the window closes',
      (select title from ul.change_set where tenant_id = ul.t() and change_set_id = p_cs), f.member, f.window_code,
      coalesce('until ' || f.until, 'until it is ended') using errcode = 'UL423'; end if;
end $$;

create function ul.cs_of_login(p_cs uuid) returns ul.change_set language plpgsql stable
set search_path = pg_catalog, ul, pg_temp as $$
declare b ul.login_binding := ul.bind_login(); c ul.change_set;
begin
  select * into c from ul.change_set where tenant_id = b.tenant_id and change_set_id = p_cs and application_id = b.application_id;
  if c.change_set_id is null then raise exception 'no change set % in this application', p_cs using errcode = 'UL404'; end if;
  return c;
end $$;

create function ul.cs_drafter(b ul.login_binding) returns void language plpgsql stable
set search_path = pg_catalog, ul, pg_temp as $$
declare k text;
begin
  select kind into k from ul.principal where tenant_id = b.tenant_id and principal_id = b.principal_id;
  if k = 'agent' and not exists (select 1 from ul_cache.agent_capability a where a.tenant_id = b.tenant_id
       and a.application_id = b.application_id and a.principal_id = b.principal_id and a.capability = 'propose_structure') then
    raise exception 'this agent has no propose_structure capability in the application' using errcode = 'UL403'; end if;
end $$;

create function ul.cs_decider(b ul.login_binding, p_what text) returns void language plpgsql stable
set search_path = pg_catalog, ul, pg_temp as $$
begin
  if (select kind from ul.principal where tenant_id = b.tenant_id and principal_id = b.principal_id) = 'agent' then
    raise exception 'an AI agent cannot % a structure change', p_what using errcode = 'UL403'; end if;
  if p_what <> 'apply' and not b.may_approve then
    raise exception 'only a login allowed to approve may % a change set', p_what using errcode = 'UL403'; end if;
end $$;

create function ledger.cs_open(p_kind text, p_title text, p_effective date default current_date) returns uuid
language plpgsql security definer set search_path = pg_catalog, ul, pg_temp as $$
declare b ul.login_binding := ul.bind_login();
begin
  perform ul.cs_drafter(b);
  if p_kind not in ('catalogue', 'model', 'structure') then
    raise exception 'a change set through the API is catalogue, model or structure, not %', p_kind using errcode = 'UL422'; end if;
  if coalesce(btrim(p_title), '') = '' then raise exception 'a change set needs a title' using errcode = 'UL422'; end if;
  return ul.cs_open(b.application_id, p_kind, p_title, coalesce(p_effective, current_date), b.principal_id);
end $$;

create function ledger.cs_stage(p_cs uuid, p_kind text, p_op text, p_key jsonb, p_after jsonb default null,
                                p_reason text default null, p_evidence jsonb default null) returns int
language plpgsql security definer set search_path = pg_catalog, ul, pg_temp as $$
declare b ul.login_binding := ul.bind_login();
begin
  perform ul.cs_drafter(b); perform ul.cs_of_login(p_cs);
  return ul.ci_stage(p_cs, p_kind, p_op, p_key, p_after, p_reason, b.principal_id, p_evidence);
end $$;

-- The preview a person approves: the change set, its items with what each was staged against, and the fingerprint
-- they sign (hex). Health is the catalogue's as it stands; the items say what they change.
-- Decision 180: a change set that gives a booked member its first child in a tree (a member facts stand on, with no
-- child in that tree on the link's first day) must say where the member's history goes: a lineage link from the
-- member to one of its new children (the "direct" child), staged in the same change set or already in force on that
-- day. Claims are never moved; as-is reads re-key the history through the lineage (ul.successors). The preview lists
-- each such member; ul.cs_apply refuses the set while one has no direct child.
create function ul.cs_first_children(p_cs uuid)
returns table (tree text, member text, on_date date, children text[], direct text) language plpgsql stable as $$
declare r record; v_col text; v_booked bool;
begin
  for r in
    select l.link_type_id, lt.code lt_code, l.to_member_id m, lower(l.valid) d, lt.from_dim_id dim,
           array_agg(l.from_member_id order by l.from_member_id) kids
    from ul.link l join ul.link_type lt on lt.tenant_id = l.tenant_id and lt.link_type_id = l.link_type_id and lt.semantic = 'hierarchy'
    where l.tenant_id = ul.t() and l.change_set_id = p_cs and l.cs_op = 'add' and l.to_member_id is not null
      and not exists (select 1 from ul.link o where o.tenant_id = l.tenant_id and o.link_type_id = l.link_type_id and o.to_member_id = l.to_member_id
                        and o.change_set_id is null and o.tx_to is null and o.valid @> coalesce(lower(l.valid), '-infinity'::date)
                        and not exists (select 1 from ul.link e where e.tenant_id = o.tenant_id and e.change_set_id = p_cs and e.cs_op = 'end'
                                          and e.ends_link_id = o.link_id))
    group by l.link_type_id, lt.code, l.to_member_id, lower(l.valid), lt.from_dim_id
  loop
    v_col := ul.dim_column(r.dim);
    if v_col is null then continue; end if;
    execute format('select exists (select 1 from ul.claim c where c.tenant_id = ul.t() and c.%I = $1
                      and not exists (select 1 from ul.engine_origin eo where eo.tenant_id = c.tenant_id and eo.origin_id = c.origin_id))', v_col)
      into v_booked using r.m;
    if not v_booked then continue; end if;
    tree := r.lt_code; member := ul.member_code(r.m); on_date := r.d;
    children := array(select ul.member_code(k) from unnest(r.kids) k order by 1);
    direct := (select ul.member_code(x.to_member_id) from ul.link x join ul.link_type xt on xt.tenant_id = x.tenant_id and xt.link_type_id = x.link_type_id
               where x.tenant_id = ul.t() and xt.semantic = 'lineage' and x.from_member_id = r.m and x.to_member_id = any (r.kids) and x.tx_to is null
                 and ((x.change_set_id = p_cs and x.cs_op = 'add') or x.change_set_id is null)
                 and x.valid @> coalesce(r.d, '-infinity'::date)
               order by x.to_member_id limit 1);
    return next;
  end loop;
end $$;

create function ledger.cs_preview(p_cs uuid) returns jsonb
language plpgsql stable security definer set search_path = pg_catalog, ul, pg_temp as $$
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
end $$;

create function ledger.cs_submit(p_cs uuid) returns void
language plpgsql security definer set search_path = pg_catalog, ul, pg_temp as $$
declare b ul.login_binding := ul.bind_login(); c ul.change_set := ul.cs_of_login(p_cs);
begin
  perform ul.cs_drafter(b);
  if c.created_by <> b.principal_id then raise exception 'only the author submits a change set' using errcode = 'UL403'; end if;
  perform ul.cs_submit(p_cs);
end $$;

create function ledger.cs_decide(p_cs uuid, p_item int, p_outcome text) returns void
language plpgsql security definer set search_path = pg_catalog, ul, pg_temp as $$
declare b ul.login_binding := ul.bind_login();
begin
  perform ul.cs_decider(b, 'decide'); perform ul.cs_of_login(p_cs);
  if p_outcome not in ('accepted', 'rejected') then raise exception 'an item is accepted or rejected' using errcode = 'UL422'; end if;
  perform ul.ci_decide(p_cs, p_item, p_outcome, b.principal_id);
end $$;

create function ledger.cs_approve(p_cs uuid, p_fingerprint text) returns void
language plpgsql security definer set search_path = pg_catalog, ul, pg_temp as $$
declare b ul.login_binding := ul.bind_login();
begin
  perform ul.cs_decider(b, 'approve'); perform ul.cs_of_login(p_cs);
  if p_fingerprint !~ '^[0-9a-f]{64}$' then raise exception 'the fingerprint is the preview''s, in hex' using errcode = 'UL422'; end if;
  perform ul.cs_approve(p_cs, b.principal_id, decode(p_fingerprint, 'hex'));
end $$;

create function ledger.cs_apply(p_cs uuid) returns bigint
language plpgsql security definer set search_path = pg_catalog, ul, pg_temp as $$
declare b ul.login_binding := ul.bind_login();
begin
  perform ul.cs_decider(b, 'apply'); perform ul.cs_of_login(p_cs);
  return ul.cs_apply(p_cs, b.principal_id);
end $$;

-- =====================================================================================================
-- Metadata catalogue, step C4: the model document (decision 196, the authoring form of decision 151). It is produced
-- from the catalogue tables and read back as change items, never stored: ul.model_doc builds it as known now;
-- ul.model_doc_stage stages the items that make the tables say what a changed document says, and nothing for a
-- document that matches them. Fields: the model's kind, its dimensions (tree link type and default member), and per
-- measure its role, type, unit, default rollup, class and meaning card. A measure's class is set when the measure is
-- added; changing the class of one that exists is decision 151's reshape (not built) and is refused.
-- =====================================================================================================
create function ul.model_doc(p_app int, p_model text) returns jsonb language plpgsql stable as $$
declare m ul.model;
begin
  select * into m from ul.model where tenant_id = ul.t() and application_id = p_app and code = p_model;
  if m.model_id is null then raise exception 'no model %', p_model using errcode = 'UL422'; end if;
  return jsonb_build_object('model', m.code, 'kind', m.kind,
    'dimensions', coalesce((select jsonb_agg(jsonb_build_object('dim', d.code,
        'link_type', (select t.code from ul.link_type t where t.tenant_id = x.tenant_id and t.link_type_id = x.link_type_id),
        'default_member', (select dm.code from ul.member dm where dm.tenant_id = x.tenant_id and dm.member_id = x.default_member_id))
        order by d.code)
      from ul.model_dimension x join ul.dim d on d.tenant_id = x.tenant_id and d.dim_id = x.dim_id
      where x.tenant_id = ul.t() and x.model_id = m.model_id and x.tx_to is null and x.valid @> current_date), '[]'),
    'measures', coalesce((select jsonb_agg(jsonb_strip_nulls(jsonb_build_object('dim', d.code, 'code', a.code, 'role', ma.role,
        'type', ul.member_prop(a.member_id, 'measure_type'), 'unit', ul.member_prop(a.member_id, 'default_unit'),
        'rollup', ul.member_prop(a.member_id, 'default_rollup'),
        'class', (select jsonb_strip_nulls(jsonb_build_object('statement_class', k.statement_class, 'time_balance', k.time_balance,
                    'rate_type', k.rate_type, 'cf_category', k.cf_category, 'consol_role', k.consol_role, 'normal_sign', k.normal_sign))
                  from ul.account_class k where k.tenant_id = a.tenant_id and k.account_id = a.member_id and k.tx_to is null
                    and k.valid @> current_date limit 1),
        'meaning', (select jsonb_strip_nulls(jsonb_build_object('description', g.description, 'synonyms', to_jsonb(g.synonyms),
                      'owner', g.owner, 'example', g.example))
                    from ul.meaning g where g.tenant_id = a.tenant_id and g.kind = 'member' and g.object_id = a.member_id and g.tx_to is null)))
        order by d.code, a.code)
      from ul.model_account ma join ul.member a on a.tenant_id = ma.tenant_id and a.member_id = ma.account_id
      join ul.dim d on d.tenant_id = a.tenant_id and d.dim_id = a.dim_id
      where ma.tenant_id = ul.t() and ma.model_id = m.model_id and ma.tx_to is null), '[]'));
end $$;

create function ul.model_doc_stage(p_cs uuid, p_doc jsonb, p_author uuid default null, p_evidence jsonb default null) returns int language plpgsql as $$
declare c ul.change_set := ul.cs_draft(p_cs); cur jsonb; n int := 0; x jsonb; o jsonb; k jsonb; p text; v text;
begin
  cur := ul.model_doc(c.application_id, p_doc->>'model');
  if p_doc ? 'kind' and p_doc->>'kind' is distinct from cur->>'kind' then
    perform ul.ci_stage(p_cs, 'model', 'set', jsonb_build_object('code', cur->>'model'), jsonb_build_object('kind', p_doc->>'kind'), null, p_author, p_evidence);
    n := n + 1; end if;
  -- dimensions: added or changed, then ended
  for x in select * from jsonb_array_elements(coalesce(p_doc->'dimensions', '[]')) loop
    select e into o from jsonb_array_elements(cur->'dimensions') e where e->>'dim' = x->>'dim';
    if o is distinct from x then
      perform ul.ci_stage(p_cs, 'model_dimension', 'set', jsonb_build_object('model', cur->>'model', 'dim', x->>'dim'), x - 'dim', null, p_author, p_evidence);
      n := n + 1; end if;
  end loop;
  for o in select * from jsonb_array_elements(cur->'dimensions') loop
    if not exists (select 1 from jsonb_array_elements(coalesce(p_doc->'dimensions', '[]')) e where e->>'dim' = o->>'dim') then
      perform ul.ci_stage(p_cs, 'model_dimension', 'end', jsonb_build_object('model', cur->>'model', 'dim', o->>'dim'), null, null, p_author, p_evidence);
      n := n + 1; end if;
  end loop;
  -- measures
  for x in select * from jsonb_array_elements(coalesce(p_doc->'measures', '[]')) loop
    k := jsonb_build_object('dim', coalesce(x->>'dim', 'Account'), 'code', x->>'code');
    select e into o from jsonb_array_elements(cur->'measures') e where e->>'dim' = k->>'dim' and e->>'code' = k->>'code';
    if o is null and not exists (select 1 from ul.member m join ul.dim d on d.tenant_id = m.tenant_id and d.dim_id = m.dim_id
                                 where m.tenant_id = ul.t() and d.application_id = c.application_id and d.code = k->>'dim' and m.code = k->>'code') then
      perform ul.ci_stage(p_cs, 'member', 'add', k, jsonb_strip_nulls(jsonb_build_object('measure_type', x->>'type', 'default_unit', x->>'unit',
        'default_rollup', x->>'rollup')) || coalesce(x->'class', '{}'), null, p_author, p_evidence);
      n := n + 1;
    else
      if o is null then
        o := jsonb_strip_nulls(jsonb_build_object('class', (select jsonb_strip_nulls(jsonb_build_object('statement_class', ac.statement_class,
               'time_balance', ac.time_balance, 'rate_type', ac.rate_type, 'cf_category', ac.cf_category, 'consol_role', ac.consol_role,
               'normal_sign', ac.normal_sign)) from ul.account_class ac join ul.member m on m.tenant_id = ac.tenant_id and m.member_id = ac.account_id
               join ul.dim d on d.tenant_id = m.tenant_id and d.dim_id = m.dim_id where ac.tenant_id = ul.t() and d.application_id = c.application_id
               and d.code = k->>'dim' and m.code = k->>'code' and ac.tx_to is null and ac.valid @> current_date limit 1)));
        select o || jsonb_strip_nulls(jsonb_build_object('type', ul.member_prop(m.member_id, 'measure_type'), 'unit', ul.member_prop(m.member_id, 'default_unit'),
                 'rollup', ul.member_prop(m.member_id, 'default_rollup'))) into o
        from ul.member m join ul.dim d on d.tenant_id = m.tenant_id and d.dim_id = m.dim_id
        where m.tenant_id = ul.t() and d.application_id = c.application_id and d.code = k->>'dim' and m.code = k->>'code';
      end if;
      if x ? 'class' and (x->'class') is distinct from (o->'class') then
        raise exception 'measure %: changing the class of a measure that exists is decision 151''s reshape, not built yet', k->>'code'
          using errcode = 'UL422'; end if;
      foreach p in array array['type', 'unit', 'rollup'] loop
        v := x->>p;
        if v is not null and v is distinct from o->>p then
          perform ul.ci_stage(p_cs, 'member_prop', 'set', k || jsonb_build_object('prop', case p when 'type' then 'measure_type'
            when 'unit' then 'default_unit' else 'default_rollup' end), jsonb_build_object('value', v), null, p_author, p_evidence);
          n := n + 1; end if;
      end loop;
    end if;
    if x->>'role' is distinct from o->>'role' then
      perform ul.ci_stage(p_cs, 'model_account', 'set', k || jsonb_build_object('model', cur->>'model'),
        jsonb_build_object('role', coalesce(x->>'role', 'input')), null, p_author, p_evidence);
      n := n + 1; end if;
    if x ? 'meaning' and (x->'meaning') is distinct from (o->'meaning') then
      perform ul.ci_stage(p_cs, 'meaning', 'set', k, x->'meaning', null, p_author, p_evidence);
      n := n + 1; end if;
  end loop;
  for o in select * from jsonb_array_elements(cur->'measures') loop
    if not exists (select 1 from jsonb_array_elements(coalesce(p_doc->'measures', '[]')) e
                   where coalesce(e->>'dim', 'Account') = o->>'dim' and e->>'code' = o->>'code') then
      perform ul.ci_stage(p_cs, 'model_account', 'end', jsonb_build_object('model', cur->>'model', 'dim', o->>'dim', 'code', o->>'code'), null, null, p_author, p_evidence);
      n := n + 1; end if;
  end loop;
  return n;
end $$;

-- The document over the API (decision 196): read it with its hash; stage a changed document against the hash it was
-- read at, so an edit made on a stale read is refused (as decision 149 for cells)
create function ledger.model_get(p_model text) returns jsonb
language plpgsql stable security definer set search_path = pg_catalog, ul, pg_temp as $$
declare b ul.login_binding := ul.bind_login(); d jsonb;
begin
  d := ul.model_doc(b.application_id, p_model);
  return jsonb_build_object('document', d, 'hash', encode(sha256(convert_to(d::text, 'utf8')), 'hex'));
end $$;

create function ledger.model_stage(p_cs uuid, p_doc jsonb, p_read_hash text) returns int
language plpgsql security definer set search_path = pg_catalog, ul, pg_temp as $$
declare b ul.login_binding := ul.bind_login(); d jsonb;
begin
  perform ul.cs_drafter(b); perform ul.cs_of_login(p_cs);
  d := ul.model_doc(b.application_id, p_doc->>'model');
  if p_read_hash is distinct from encode(sha256(convert_to(d::text, 'utf8')), 'hex') then
    raise exception 'model % changed since it was read; read it again', p_doc->>'model' using errcode = 'UL409'; end if;
  return ul.model_doc_stage(p_cs, p_doc, b.principal_id);
end $$;

-- =====================================================================================================
-- Metadata catalogue, step C4: vendor upgrades (decision 206). A vendor upgrade of a pack's models is a three-way
-- change set over model documents: the installed release's (base), the new release's (vendor) and the tenant's as it
-- stands (yours). Per measure and field: unchanged by the vendor, yours is kept; changed by the vendor and not by you,
-- the vendor's is staged; changed by both differently, a conflict item carries the vendor's value and applies only if
-- a person accepts it, so a default extended and never edited survives, and an edited one is kept unless taken.
-- Measures you added are never touched. A release's models are its manifest's "model_docs". Both manifests must hash
-- to published releases and the base must be the installed one. Applying records the install of the new release.
-- =====================================================================================================
create function ul.vendor_upgrade(p_app int, p_pack text, p_from int, p_from_manifest jsonb, p_to int, p_to_manifest jsonb,
                                  p_actor uuid) returns uuid language plpgsql as $$
declare cs uuid := gen_random_uuid(); t bigint; nd jsonb; od jsonb; cd jsonb; td jsonb; n jsonb; o jsonb; c jsonb; f text;
  cur int; tm jsonb; ev jsonb; mk jsonb; nn int := 0;
begin
  if (select kind from ul.principal where tenant_id = ul.t() and principal_id = p_actor) is distinct from 'person' then
    raise exception 'only a person upgrades a vendor pack'; end if;
  if not exists (select 1 from ul.vendor_pack_release where pack_code = p_pack and version = p_from
                 and manifest_sha256 = sha256(convert_to(p_from_manifest::text, 'utf8')))
     or not exists (select 1 from ul.vendor_pack_release where pack_code = p_pack and version = p_to
                 and manifest_sha256 = sha256(convert_to(p_to_manifest::text, 'utf8'))) then
    raise exception 'vendor pack %: versions % and % must both be published releases with these manifests', p_pack, p_from, p_to; end if;
  select max(version) into cur from ul.vendor_pack_install where tenant_id = ul.t() and pack_code = p_pack;
  if cur is distinct from p_from then raise exception 'vendor pack %: version % is installed, not %', p_pack, cur, p_from; end if;
  if p_to <= p_from then raise exception 'vendor pack %: an upgrade goes to a later version', p_pack; end if;
  t := ul.begin_commit(p_actor, 'config', sha256(convert_to(p_to_manifest::text, 'utf8')));
  insert into ul.change_set (tenant_id, change_set_id, application_id, kind, title, effective, base_tx, created_by, created_tx, source)
  values (ul.t(), cs, p_app, 'vendor_upgrade', format('%s %s to %s', p_pack, p_from, p_to), current_date, t, p_actor, t,
          jsonb_build_object('pack', p_pack, 'version', p_to, 'sha256', encode(sha256(convert_to(p_to_manifest::text, 'utf8')), 'hex')));
  ev := jsonb_build_object('source', 'vendor upgrade', 'pack', p_pack, 'from', p_from, 'to', p_to);
  for nd in select * from jsonb_array_elements(coalesce(p_to_manifest->'model_docs', '[]')) loop
    select e into od from jsonb_array_elements(coalesce(p_from_manifest->'model_docs', '[]')) e where e->>'model' = nd->>'model';
    cd := ul.model_doc(p_app, nd->>'model');
    td := cd;                       -- the target: yours, with the vendor's changes you did not make yourself
    tm := '[]';
    for c in select * from jsonb_array_elements(cd->'measures') loop
      select e into n from jsonb_array_elements(nd->'measures') e where coalesce(e->>'dim', 'Account') = c->>'dim' and e->>'code' = c->>'code';
      select e into o from jsonb_array_elements(coalesce(od->'measures', '[]')) e where coalesce(e->>'dim', 'Account') = c->>'dim' and e->>'code' = c->>'code';
      if n is null and o is not null and (c->>'role') is not distinct from (o->>'role') then
        continue;                   -- the vendor retired it and you left its role alone: it leaves the model
      end if;
      if n is not null then
        foreach f in array array['role', 'type', 'unit', 'rollup', 'meaning'] loop
          if (n->f) is distinct from (o->f) and (c->f) is distinct from (n->f) then
            if (c->f) is not distinct from (o->f) then
              c := case when n ? f then jsonb_set(c, array[f], n->f) else c - f end;
            else
              -- a conflict: the vendor and you both changed it. Staged with the vendor's value; applies only if accepted
              mk := jsonb_build_object('dim', c->>'dim', 'code', c->>'code');
              perform ul.ci_stage(cs, case f when 'role' then 'model_account' when 'meaning' then 'meaning' else 'member_prop' end, 'set',
                case f when 'role' then mk || jsonb_build_object('model', nd->>'model') when 'meaning' then mk
                       else mk || jsonb_build_object('prop', case f when 'type' then 'measure_type' when 'unit' then 'default_unit' else 'default_rollup' end) end,
                case f when 'role' then jsonb_build_object('role', n->>f) when 'meaning' then n->f else jsonb_build_object('value', n->>f) end,
                format('vendor and customer both changed %s', f), p_actor,
                ev || jsonb_build_object('conflict', jsonb_build_object('field', f, 'base', o->f, 'vendor', n->f, 'yours', c->f)));
              nn := nn + 1;
            end if;
          end if;
        end loop;
      end if;
      tm := tm || jsonb_build_array(c);
    end loop;
    -- measures the vendor adds that you do not have
    for n in select * from jsonb_array_elements(nd->'measures') loop
      if not exists (select 1 from jsonb_array_elements(cd->'measures') e where e->>'dim' = coalesce(n->>'dim', 'Account') and e->>'code' = n->>'code')
         and not exists (select 1 from jsonb_array_elements(coalesce(od->'measures', '[]')) e where coalesce(e->>'dim', 'Account') = coalesce(n->>'dim', 'Account')
                         and e->>'code' = n->>'code') then
        tm := tm || jsonb_build_array(n);
      end if;
    end loop;
    td := jsonb_set(td, '{measures}', tm);
    nn := nn + ul.model_doc_stage(cs, td, p_actor, ev);
  end loop;
  return cs;
end $$;

-- =====================================================================================================
-- Metadata catalogue, step C5 (decision 205): the Build workspace's change tray lists the application's open change
-- sets (draft, submitted or approved), newest first, with their item counts; a person reaches each set's preview from it.
-- =====================================================================================================
create function ledger.cs_list() returns setof jsonb
language plpgsql stable security definer set search_path = pg_catalog, ul, pg_temp as $$
declare b ul.login_binding := ul.bind_login();
begin
  return query select jsonb_build_object('change_set', c.change_set_id, 'kind', c.kind, 'title', c.title, 'status', c.status,
      'author', (select p.display_name from ul.principal p where p.tenant_id = c.tenant_id and p.principal_id = c.created_by),
      'mine', c.created_by = b.principal_id,
      'items', (select count(*) from ul.change_item i where i.tenant_id = c.tenant_id and i.change_set_id = c.change_set_id)
             + (select count(*) from ul.link l where l.tenant_id = c.tenant_id and l.change_set_id = c.change_set_id))
    from ul.change_set c where c.tenant_id = b.tenant_id and c.application_id = b.application_id
      and c.status in ('draft', 'submitted', 'approved')
    order by c.created_tx desc limit 50;
end $$;

-- Decision 165 (WP1): an adjustment is a preview too, the same shape as a spread's. Each cell ({scenario, period,
-- entity, account, dims}) gets its new value from what it holds now and "by" ({"op": "percent" | "amount" | "set",
-- "value": text}): a percent of what it holds (half-even to the minor unit), an amount added, or a value set. A cell
-- held by the request, or holding nothing (missing is never taken as zero) for a percent or an amount, is kept and named.
create function ledger.adjust_preview(p_cells jsonb, p_by jsonb, p_holds jsonb default null) returns jsonb
language plpgsql stable security definer set search_path = pg_catalog, ul, pg_temp as $$
declare b ul.login_binding := ul.bind_login(); x jsonb; i int := 0; cur bigint; v numeric; op text := p_by->>'op'; out jsonb := '[]';
        v_entd text; v_accd text; filt jsonb; k text; nw bigint; kept text;
begin
  if jsonb_typeof(p_cells) is distinct from 'array' or jsonb_array_length(p_cells) = 0 then raise exception 'an adjustment needs cells'; end if;
  perform ul.check_cells_cap(p_cells, 'cells');
  if op not in ('percent', 'amount', 'set') or (p_by->>'value') !~ '^-?[0-9]+(\.[0-9]+)?$' then
    raise exception 'an adjustment is a percent, an amount or a set value, with a number' using errcode = 'UL422'; end if;
  v := (p_by->>'value')::numeric;
  if op <> 'percent' and v <> trunc(v) then raise exception 'an amount is a whole number in minor units' using errcode = 'UL422'; end if;
  select code into v_entd from ul.dim where tenant_id = b.tenant_id and application_id = b.application_id and role = 'entity';
  select code into v_accd from ul.dim where tenant_id = b.tenant_id and application_id = b.application_id and role = 'account';
  for x in select * from jsonb_array_elements(p_cells) loop
    i := i + 1;
    filt := jsonb_build_object(v_entd, jsonb_build_array(x->>'entity'), v_accd, jsonb_build_array(x->>'account'));
    for k in select jsonb_object_keys(coalesce(x->'dims', '{}')) loop
      filt := filt || jsonb_build_object(k, jsonb_build_array(x->'dims'->>k)); end loop;
    -- every member the cell names exists: a filter on an unknown code would read the whole dimension
    for k in select jsonb_object_keys(filt) loop
      if not exists (select 1 from ul.member m join ul.dim d on d.tenant_id = m.tenant_id and d.dim_id = m.dim_id
                     where m.tenant_id = b.tenant_id and d.application_id = b.application_id and d.code = k and m.code = filt->k->>0) then
        raise exception 'cell %: no member % in %', i + 1, filt->k->>0, k using errcode = 'UL422'; end if;
    end loop;
    select sum(g.amount)::bigint into cur from ledger.grid(x->>'scenario', x->>'period', x->>'period', filt) g;
    kept := case when (i - 1)::text in (select jsonb_array_elements_text(coalesce(p_holds, '[]'))) then 'held'
                 when cur is null and op <> 'set' then 'holds nothing' end;
    nw := case when kept is not null then cur when op = 'set' then v::bigint when op = 'amount' then cur + v::bigint
               else cur + ul.round_half_even(cur * v / 100, 0)::bigint end;
    out := out || jsonb_build_array(jsonb_build_object('cell', i - 1, 'now', cur::text, 'new', nw::text, 'kept', kept));
  end loop;
  return jsonb_build_object('by', p_by, 'as_of_tx', (select max(l.tx) from ul.commit_log l where l.tenant_id = b.tenant_id), 'cells', out);
end $$;

-- =====================================================================================================
-- Milestone M1.6: received rows explained by their contracts. A cell a model receives (its account is "receives" in
-- the model) has no claims of its own: the calculation on read places other models' cells into it (decision 75). This
-- names, for a received cell, each contract that moves into its account and the source cells behind it: the source
-- account in the source model, the members the contract's grain links to the cell's member at the month (with the
-- link's weight), and per part of the timing the source month and its share. Amounts are the source cells as booked;
-- what lands in the cell is the calculation's (largest remainder per contract), so the shares here explain it and are
-- not added up again.
-- =====================================================================================================
create function ledger.explain_received(p_scenario text, p_period text, p_cell jsonb) returns jsonb
language plpgsql stable security definer set search_path = pg_catalog, ul, pg_temp as $$
declare b ul.login_binding := ul.bind_login(); v_entd text; v_accd text; v_acc text; v_ent text; per ul.period; d record; mv jsonb; g jsonb;
        pt jsonb; sp ul.period; members jsonb; filt jsonb; out jsonb := '[]'; cells jsonb; src text; n int := 0;
begin
  select code into v_entd from ul.dim where tenant_id = b.tenant_id and application_id = b.application_id and role = 'entity';
  select code into v_accd from ul.dim where tenant_id = b.tenant_id and application_id = b.application_id and role = 'account';
  v_acc := p_cell->>v_accd; v_ent := p_cell->>v_entd;
  if v_acc is null or v_ent is null then raise exception 'a cell names at least its entity and account: {dimension code: member code}'; end if;
  select * into per from ul.period where tenant_id = b.tenant_id and label = p_period and grain = 'period';
  if per.period_id is null then raise exception 'no month %', p_period; end if;
  for d in select x.code, x.version, x.body->'compiled' c, x.body->>'title' title from ul.calc_definitions(b.application_id) x
           where x.kind = 'model_contract' and exists (select 1 from jsonb_array_elements(x.body->'compiled'->'target') t where t->>'account' = v_acc)
           order by x.code loop
    cells := '[]';
    for mv in select * from jsonb_array_elements(d.c->'moves') m where m->>'target' = v_acc loop
      src := mv->>'source';
      for pt in select * from jsonb_array_elements(d.c->'timing'->'parts') loop
        exit when n >= 200;
        select * into sp from ul.period where tenant_id = b.tenant_id and calendar_id = per.calendar_id and grain = 'period'
          and starts = (per.starts - make_interval(months => (pt->>0)::int))::date;
        continue when sp.period_id is null;
        filt := jsonb_build_object(v_entd, jsonb_build_array(v_ent), v_accd, jsonb_build_array(src));
        members := null;
        for g in select * from jsonb_array_elements(coalesce(d.c->'grains', '[]')) loop
          continue when g->>'link_type' is null or p_cell->>(g->>'target_dim') is null;
          select jsonb_object_agg(f.code, l.weight) into members
          from ul.link l join ul.member f on f.tenant_id = l.tenant_id and f.member_id = l.from_member_id
          join ul.member t on t.tenant_id = l.tenant_id and t.member_id = l.to_member_id and t.code = p_cell->>(g->>'target_dim')
          where l.tenant_id = b.tenant_id and l.link_type_id = ul.lt(b.application_id, g->>'link_type') and l.change_set_id is null
            and l.tx_to is null and l.valid @> sp.ends;
          filt := filt || jsonb_build_object(g->>'source_dim', coalesce((select jsonb_agg(k) from jsonb_object_keys(members) k), '[]'));
          if members is null then filt := filt || jsonb_build_object(g->>'source_dim', jsonb_build_array('')); end if;
        end loop;
        -- a source dimension the caller may read only in aggregate (decision 64) names no member: the part is kept as hidden
        begin
        select cells || coalesce(jsonb_agg(jsonb_build_object('period', x.period, 'account', x.account, 'member', x.m, 'amount', x.amt::text,
                 'link_weight', case when members is not null then members->>x.m end, 'timing_share', (pt->>1) || '/' || (pt->>2),
                 'negated', (mv->>'negate')::bool) order by x.m), '[]'), n + count(*)
          into cells, n
        from (select g2.period, g2.account, coalesce((select g2.dims->>(gr->>'source_dim') from jsonb_array_elements(coalesce(d.c->'grains', '[]')) gr
                                                      where gr->>'link_type' is not null limit 1), g2.entity) m, sum(g2.amount) amt
              from ledger.grid(p_scenario, sp.label, sp.label, filt) g2 group by 1, 2, 3) x
        where members is not null or not exists (select 1 from jsonb_array_elements(coalesce(d.c->'grains', '[]')) gr where gr->>'link_type' is not null);
        exception when others then
          if sqlerrm not like '%only in aggregate%' then raise; end if;
          cells := cells || jsonb_build_array(jsonb_build_object('period', sp.label, 'account', src, 'hidden', true,
                     'members', jsonb_array_length(coalesce((select jsonb_agg(k) from jsonb_object_keys(members) k), '[]')),
                     'timing_share', (pt->>1) || '/' || (pt->>2), 'why', sqlerrm));
          n := n + 1;
        end;
      end loop;
    end loop;
    out := out || jsonb_build_array(jsonb_build_object('contract', d.code, 'version', d.version, 'title', d.title,
      'from_model', d.c->>'source_model', 'to_model', d.c->>'target_model', 'timing', d.c->'timing'->>'kind',
      'grain', (select jsonb_agg(jsonb_build_object('from', gr->>'source_dim', 'to', gr->>'target_dim', 'link', gr->>'link_type'))
                from jsonb_array_elements(coalesce(d.c->'grains', '[]')) gr), 'sources', cells));
  end loop;
  return jsonb_build_object('account', v_acc, 'period', p_period, 'received_through', out, 'truncated', n >= 200);
end $$;

-- Master data step MD0 (section 12 item 93), first part: decisions 213 and 214.
-- Decision 213: one property definition. attr_definition gains its checks (min, max, format, unique, set_once), its
-- source (a typed value, or inherited along one named tree), a default and the platform flag; types gain percent and
-- decimal (a number, never a float in money). A definition changes only by tightening: its code, dimension and type
-- never change, and a platform one may be narrowed (fewer allowed values, required, a narrower range) and never
-- widened, loosened or removed (ul.attr_definition_guard). Every typed value is checked as it is written
-- (ul.attr_value_check).
alter table attr_definition drop constraint attr_definition_data_type_check;
alter table attr_definition add constraint attr_definition_data_type_check
  check (data_type in ('text','number','date','bool','member','list','percent','decimal'));
alter table attr_definition add column checks jsonb, add column source text not null default 'value' check (source in ('value', 'inherit')),
  add column inherit_tree text, add column default_value jsonb, add column platform bool not null default false;
alter table attr_definition add constraint attr_definition_inherit_tree check ((source = 'inherit') = (inherit_tree is not null));
-- Decision 214: a value's origin: typed, inherited from an ancestor (origin_member_id) or the definition's default
alter table member_attr add column origin text not null default 'typed' check (origin in ('typed', 'inherited', 'default')),
  add column origin_member_id int;

drop trigger attr_definition_append_only on attr_definition;
create function ul.attr_definition_guard() returns trigger language plpgsql as $$
begin
  if tg_op = 'DELETE' then raise exception 'attribute % is never deleted (decision 213)', old.code using errcode = 'UL403'; end if;
  if (new.tenant_id, new.attr_id, new.dim_id, new.code, new.data_type, new.ref_dim_id, new.per_model, new.role, new.platform)
     is distinct from (old.tenant_id, old.attr_id, old.dim_id, old.code, old.data_type, old.ref_dim_id, old.per_model, old.role, old.platform)
     or (new.source, new.inherit_tree) is distinct from (old.source, old.inherit_tree) then
    raise exception 'attribute %: its code, dimension, type and source never change; only its checks, allowed values, required and default do (decision 213)', old.code
      using errcode = 'UL403'; end if;
  if old.platform then
    if old.allowed is not null and not (old.allowed @> new.allowed) then
      raise exception 'platform attribute % may be narrowed, never widened: % is not among its values', old.code,
        (select string_agg(x, ', ') from jsonb_array_elements_text(new.allowed) x where not old.allowed ? x) using errcode = 'UL403'; end if;
    if old.required and not new.required then
      raise exception 'platform attribute % is required; it may not be loosened', old.code using errcode = 'UL403'; end if;
    if (old.checks ? 'min' and (not coalesce(new.checks ? 'min', false) or (new.checks->>'min')::numeric < (old.checks->>'min')::numeric))
       or (old.checks ? 'max' and (not coalesce(new.checks ? 'max', false) or (new.checks->>'max')::numeric > (old.checks->>'max')::numeric))
       or (old.checks ? 'format' and new.checks->>'format' is distinct from old.checks->>'format')
       or (coalesce((old.checks->>'unique')::bool, false) and not coalesce((new.checks->>'unique')::bool, false))
       or (coalesce((old.checks->>'set_once')::bool, false) and not coalesce((new.checks->>'set_once')::bool, false)) then
      raise exception 'platform attribute %''s checks may be tightened, never loosened', old.code using errcode = 'UL403'; end if;
  end if;
  return new;
end $$;
create trigger attr_definition_guard before update or delete on attr_definition for each row execute function ul.attr_definition_guard();

-- what is wrong with a typed value of an attribute for a member on some dates, or null (decision 226 reads it too)
create function ul.attr_value_problem(p_attr int, p_member int, p_value jsonb, p_valid daterange) returns text language plpgsql stable as $$
declare a ul.attr_definition; ck jsonb; n numeric;
begin
  select * into a from ul.attr_definition where tenant_id = ul.t() and attr_id = p_attr;
  ck := coalesce(a.checks, '{}');
  if a.data_type = 'list' and not (a.allowed @> jsonb_build_array(p_value)) then
    return format('value %s is not allowed for %s', p_value, a.code); end if;
  -- a number is a JSON number or exact decimal text ("111000.00"), so no value need pass through a float
  if a.data_type in ('number', 'percent', 'decimal') and not (jsonb_typeof(p_value) = 'number'
       or (jsonb_typeof(p_value) = 'string' and (p_value #>> '{}') ~ '^-?[0-9]+(\.[0-9]+)?$')) then
    return format('attribute %s takes a number, not %s', a.code, p_value); end if;
  if a.data_type in ('number', 'percent', 'decimal') then
    n := (p_value #>> '{}')::numeric;
    if (ck ? 'min' and n < (ck->>'min')::numeric) or (ck ? 'max' and n > (ck->>'max')::numeric) then
      return format('attribute %s takes %s to %s, not %s', a.code, coalesce(ck->>'min', 'any'), coalesce(ck->>'max', 'any'), n); end if;
  end if;
  if ck ? 'format' and not ((p_value #>> '{}') ~ (ck->>'format')) then
    return format('attribute %s value "%s" does not match the format %s', a.code, p_value #>> '{}', ck->>'format'); end if;
  if coalesce((ck->>'unique')::bool, false) and exists (
       select 1 from ul.member_attr o where o.tenant_id = ul.t() and o.attr_id = p_attr and o.member_id is distinct from p_member
         and o.tx_to is null and o.valid && p_valid and o.value = p_value) then
    return format('attribute %s value %s is held by another member on those dates (unique within %s)', a.code, p_value,
      (select code from ul.dim where tenant_id = ul.t() and dim_id = a.dim_id)); end if;
  -- set only at creation: a member's later rows may carry the same value (a split of its dates), never another
  if coalesce((ck->>'set_once')::bool, false) and exists (
       select 1 from ul.member_attr o where o.tenant_id = ul.t() and o.attr_id = p_attr and o.member_id = p_member
         and o.origin = 'typed' and o.value <> p_value) then
    return format('attribute %s is set only at creation', a.code); end if;
  return null;
end $$;

create function ul.attr_value_check() returns trigger language plpgsql as $$
declare why text;
begin
  new.origin := coalesce(new.origin, 'typed');   -- a writer that names every column (ul.dated_set) types its value
  if new.origin = 'typed' then
    why := ul.attr_value_problem(new.attr_id, new.member_id, new.value, new.valid);
  elsif (select data_type from ul.attr_definition where tenant_id = new.tenant_id and attr_id = new.attr_id) in ('number', 'percent', 'decimal') then
    why := ul.attr_value_problem(new.attr_id, null, new.value, 'empty');   -- an inherited number is still a number in range
  end if;
  if why is not null then raise exception '%', why using errcode = 'UL422'; end if;
  return new;
end $$;
create trigger member_attr_value_check before insert on member_attr for each row execute function ul.attr_value_check();

-- Decision 214: an inherited attribute resolves at apply, never on read. ul.attr_resolve computes, from a date on, each
-- member's value where it has no typed one: its nearest ancestor's typed value in the named tree on each date, else
-- the default, piecewise between the dates where the tree or a typed value changes; with a change set it reads the
-- tree through the set (a preview). ul.attr_reresolve writes the result as dated rows with their origin, replacing
-- the inherited rows from that date, and returns the members whose value changed.
create function ul.attr_resolve(p_attr int, p_from date, p_cs uuid default null)
returns table (member_id int, valid daterange, value jsonb, origin text, origin_member_id int) language plpgsql as $$
declare a ul.attr_definition; v_lt int; bps date[]; f date := coalesce(p_from, '-infinity'::date);
begin
  select * into a from ul.attr_definition x where x.tenant_id = ul.t() and x.attr_id = p_attr;
  if a.source <> 'inherit' then raise exception 'attribute % is not inherited', a.code using errcode = 'UL422'; end if;
  v_lt := ul.lt((select dm.application_id from ul.dim dm where dm.tenant_id = ul.t() and dm.dim_id = a.dim_id), a.inherit_tree);
  if v_lt is null then raise exception 'attribute % inherits along %, which is not a tree', a.code, a.inherit_tree using errcode = 'UL422'; end if;
  bps := array(select distinct z.x from (
      select f x
      union select b from ul.link l cross join lateral (values (lower(l.valid)), (upper(l.valid))) v(b)
        where l.tenant_id = ul.t() and l.link_type_id = v_lt and l.tx_to is null and (l.change_set_id is null or l.change_set_id = p_cs)
      union select b from ul.member_attr t cross join lateral (values (lower(t.valid)), (upper(t.valid))) v(b)
        where t.tenant_id = ul.t() and t.attr_id = p_attr and t.tx_to is null and t.origin = 'typed') z
    where z.x is not null and z.x >= f order by 1);
  -- (no temp table and the closure walked, not cached: a preview reads this inside a stable function)
  return query
  with bp as (select b.d, lead(b.d) over (order by b.d) nx from unnest(bps) b(d)),
  r as (
    select m.member_id, bp.d, bp.nx, coalesce(anc.value, a.default_value) value,
           case when anc.value is null then 'default' else 'inherited' end origin, anc.ancestor_id origin_member_id
    from bp cross join ul.member m
    left join lateral (select ty.value, c.ancestor_id from ul.closure_walk(v_lt, bp.d, null, p_cs) c
                       join ul.member_attr ty on ty.tenant_id = ul.t() and ty.member_id = c.ancestor_id and ty.attr_id = p_attr
                         and ty.tx_to is null and ty.origin = 'typed' and ty.valid @> bp.d
                       where c.descendant_id = m.member_id order by c.depth limit 1) anc on true
    where m.tenant_id = ul.t() and m.dim_id = a.dim_id
      and not exists (select 1 from ul.member_attr ty where ty.tenant_id = ul.t() and ty.member_id = m.member_id and ty.attr_id = p_attr
                        and ty.tx_to is null and ty.origin = 'typed' and ty.valid @> bp.d)
      and (anc.value is not null or a.default_value is not null)),
  -- merge runs of the same value from the same source into one dated row
  o as (select r.*, case when lag(r.nx) over w is distinct from r.d or lag(r.value) over w is distinct from r.value
                              or lag(r.origin_member_id) over w is distinct from r.origin_member_id then 1 else 0 end brk
        from r window w as (partition by r.member_id order by r.d)),
  g as (select o.*, sum(o.brk) over (partition by o.member_id order by o.d) grp from o)
  select g.member_id, daterange(case when min(g.d) = '-infinity'::date then null else min(g.d) end,
                                (array_agg(g.nx order by g.d desc))[1]), (array_agg(g.value))[1], (array_agg(g.origin))[1], (array_agg(g.origin_member_id))[1]
  from g group by g.member_id, g.grp;
end $$;

-- Decision 214: a typed value that disagrees with its tree is a health finding (204): the member's value of an inherited
-- attribute is typed and differs from its parent's in the attribute's tree, where the parent's own value is typed or
-- inherited (not the default). An exception may be meant; the finding says so and offers to clear it to inherited.
create function ul.health_typed_values(p_app int, p_date date default current_date)
returns table (severity text, finding text, kind text, object text, detail text, fix text) language sql stable as $$
  select 'warning', 'typed_value_disagrees_with_tree', 'member', d.code || ' ' || m.code,
         format('%s is typed %s here; its parent %s in %s has %s', a.code, v.value #>> '{}', ul.member_code(l.to_member_id), a.inherit_tree, pv.value #>> '{}'),
         'clear it to inherited, or keep it as a known exception'
  from ul.attr_definition a join ul.dim d on d.tenant_id = a.tenant_id and d.dim_id = a.dim_id and d.application_id = p_app
  join ul.member_attr v on v.tenant_id = a.tenant_id and v.attr_id = a.attr_id and v.tx_to is null and v.model_id is null and v.valid @> p_date
   and v.origin = 'typed'
  join ul.member m on m.tenant_id = v.tenant_id and m.member_id = v.member_id
  join ul.links_at(p_date) l on l.link_type_id = ul.lt(p_app, a.inherit_tree) and l.from_member_id = v.member_id
  join ul.member_attr pv on pv.tenant_id = a.tenant_id and pv.attr_id = a.attr_id and pv.member_id = l.to_member_id and pv.tx_to is null
   and pv.model_id is null and pv.valid @> p_date and pv.origin in ('typed', 'inherited')
  where a.tenant_id = ul.t() and a.source = 'inherit' and pv.value is distinct from v.value
  order by 4 $$;

create function ul.attr_reresolve(p_attr int, p_from date, p_t bigint) returns int language plpgsql as $$
declare f date := coalesce(p_from, '-infinity'::date); n int; r record;
begin
  create temp table if not exists _arn (member_id int, valid daterange, value jsonb, origin text, origin_member_id int) on commit drop;
  truncate _arn;
  insert into _arn select * from ul.attr_resolve(p_attr, p_from);
  -- the members whose resolved value from the date differs from the rows they hold
  create temp table if not exists _arc (member_id int) on commit drop;
  truncate _arc;
  insert into _arc
  select coalesce(o.member_id, x.member_id) from
    (select ma.member_id, array_agg(jsonb_build_array(ma.valid * daterange(p_from, null), ma.value, ma.origin_member_id) order by lower(ma.valid) nulls first) s
       from ul.member_attr ma where ma.tenant_id = ul.t() and ma.attr_id = p_attr and ma.tx_to is null and ma.origin <> 'typed'
        and ma.valid && daterange(p_from, null) group by ma.member_id) o
    full join
    (select r_.member_id, array_agg(jsonb_build_array(r_.valid * daterange(p_from, null), r_.value, r_.origin_member_id) order by lower(r_.valid) nulls first) s
       from _arn r_ group by r_.member_id) x on x.member_id = o.member_id
  where o.s is distinct from x.s;
  get diagnostics n = row_count;
  for r in select ma.* from ul.member_attr ma join _arc ch on ch.member_id = ma.member_id
           where ma.tenant_id = ul.t() and ma.attr_id = p_attr and ma.tx_to is null and ma.origin <> 'typed' and ma.valid && daterange(p_from, null) loop
    update ul.member_attr x set tx_to = p_t where x.tenant_id = ul.t() and x.member_id = r.member_id and x.attr_id = p_attr
      and x.tx_from = r.tx_from and x.valid = r.valid and x.tx_to is null;
    if p_from is not null and (lower(r.valid) is null or lower(r.valid) < p_from) then
      insert into ul.member_attr (tenant_id, member_id, attr_id, model_id, value, value_member_id, valid, tx_from, origin, origin_member_id)
      values (ul.t(), r.member_id, p_attr, r.model_id, r.value, r.value_member_id, daterange(lower(r.valid), p_from), p_t, r.origin, r.origin_member_id);
    end if;
  end loop;
  insert into ul.member_attr (tenant_id, member_id, attr_id, value, valid, tx_from, origin, origin_member_id)
  select ul.t(), x.member_id, p_attr, x.value, x.valid * daterange(p_from, null), p_t, x.origin, x.origin_member_id
  from _arn x join _arc ch on ch.member_id = x.member_id where not isempty(x.valid * daterange(p_from, null));
  return n;
end $$;

-- At apply (ul.cs_apply): every inherited attribute whose tree the set changes, or whose typed values it sets,
-- resolves again from the set's date in the same commit. Returns {attribute: members changed}.
create function ul.cs_resolve(p_cs uuid, p_t bigint) returns jsonb language plpgsql as $$
declare c ul.change_set; a record; n int; out jsonb := '{}';
begin
  select * into c from ul.change_set where tenant_id = ul.t() and change_set_id = p_cs;
  for a in select x.attr_id, x.code, dm.code dim from ul.attr_definition x join ul.dim dm on dm.tenant_id = x.tenant_id and dm.dim_id = x.dim_id
           where x.tenant_id = ul.t() and dm.application_id = c.application_id and x.source = 'inherit'
             and (exists (select 1 from ul.link l where l.tenant_id = ul.t() and l.change_set_id = p_cs and l.link_type_id = ul.lt(c.application_id, x.inherit_tree))
                  or exists (select 1 from ul.change_item i where i.tenant_id = ul.t() and i.change_set_id = p_cs and i.kind in ('attribute', 'member')
                             and i.object_key->>'dim' = dm.code and (i.kind = 'member' or i.object_key->>'attr' = x.code))) loop
    n := ul.attr_reresolve(a.attr_id, coalesce(c.effective, current_date), p_t);
    out := out || jsonb_build_object(a.code, n);
  end loop;
  return out;
end $$;

-- A loader or a direct write before go-live resolves every inherited attribute of an application from a date
create function ul.attr_resolve_all(p_app int, p_from date, p_t bigint) returns jsonb language plpgsql as $$
declare a record; out jsonb := '{}';
begin
  for a in select x.attr_id, x.code from ul.attr_definition x join ul.dim dm on dm.tenant_id = x.tenant_id and dm.dim_id = x.dim_id
           where x.tenant_id = ul.t() and dm.application_id = p_app and x.source = 'inherit' loop
    out := out || jsonb_build_object(a.code, ul.attr_reresolve(a.attr_id, p_from, p_t));
  end loop;
  return out;
end $$;

-- The preview's follow-ons: every member whose inherited value on the set's date changes because the set moves its
-- ancestors, with the value before and after
create function ul.cs_follow_ons(p_cs uuid) returns table (attribute text, member text, before jsonb, after jsonb, from_member text) language plpgsql as $$
declare c ul.change_set; a record; d date;
begin
  select * into c from ul.change_set where tenant_id = ul.t() and change_set_id = p_cs;
  d := coalesce(c.effective, current_date);
  for a in select x.attr_id, x.code from ul.attr_definition x join ul.dim dm on dm.tenant_id = x.tenant_id and dm.dim_id = x.dim_id
           where x.tenant_id = ul.t() and dm.application_id = c.application_id and x.source = 'inherit'
             and exists (select 1 from ul.link l where l.tenant_id = ul.t() and l.change_set_id = p_cs and l.link_type_id = ul.lt(c.application_id, x.inherit_tree)) loop
    return query
    with b as (select r.member_id, r.value from ul.attr_resolve(a.attr_id, d) r where r.valid @> d),
         af as (select r.member_id, r.value, r.origin_member_id from ul.attr_resolve(a.attr_id, d, p_cs) r where r.valid @> d)
    select a.code, ul.member_code(coalesce(af.member_id, b.member_id)), b.value, af.value, ul.member_code(af.origin_member_id)
    from b full join af on af.member_id = b.member_id where b.value is distinct from af.value order by 2;
  end loop;
end $$;

-- Master data step MD0, decision 225 (first part): one expression language for selecting members. A selector reads
-- member fields and properties on a date: code, name, label(set), level, leaf, parent, ancestor, state, any attribute
-- by its code and origin(attribute), compared with = <> < <= > >=, like (with * for any run of characters), in (...)
-- and is [not] missing, joined by and, or, not and brackets; the set functions of the rule language and the grid
-- (member, children, descendants, idescendants, leaves) are selectors too. It is parsed into a tree here
-- (ul.sel_parse) and evaluated by one function (ul.member_select), which writes its SQL only from that tree with every
-- name looked up and every literal quoted, so a selector cannot reach anything but the members it reads.
create function ul.sel_tokens(p_src text) returns text[] language plpgsql immutable as $$
declare t text[]; bad text;
begin
  t := array(select m[1] from regexp_matches(coalesce(p_src, ''),
    '\s*("[^"]*"|-?[0-9]+(?:\.[0-9]+)?(?![A-Za-z_])|<>|<=|>=|[=<>(),]|[A-Za-z_][A-Za-z_0-9.:*-]*|\S)', 'g') m);
  select x into bad from unnest(t) x where x !~ '^("[^"]*"|-?[0-9]+(\.[0-9]+)?|<>|<=|>=|[=<>(),]|[A-Za-z_][A-Za-z_0-9.:*-]*)$' limit 1;
  if bad is not null then raise exception 'selector: "%" is not part of the language', bad using errcode = 'UL422'; end if;
  if cardinality(t) = 0 then raise exception 'a selector is not empty' using errcode = 'UL422'; end if;
  return t;
end $$;

create function ul.sel_lit(p_tok text) returns jsonb language sql immutable as $$
  select case when p_tok ~ '^"' then to_jsonb(substr(p_tok, 2, length(p_tok) - 2))
              when p_tok ~ '^-?[0-9]+(\.[0-9]+)?$' then to_jsonb(p_tok::numeric)
              when lower(p_tok) in ('true', 'false') then to_jsonb(lower(p_tok)::bool)
              else to_jsonb(p_tok) end $$;

-- recursive descent: or_expr := and_expr {or and_expr}; and_expr := not_expr {and not_expr};
-- not_expr := not not_expr | ( or_expr ) | set function | field [op value | in (values) | is [not] missing]
create function ul.sel_parse_at(p_t text[], inout pos int, p_level int, out ast jsonb) language plpgsql immutable as $$
declare a jsonb; b jsonb; tok text; f jsonb; op text; vals jsonb;
begin
  if p_level = 0 then                                  -- or
    select x.pos, x.ast into pos, a from ul.sel_parse_at(p_t, pos, 1) x;
    while lower(coalesce(p_t[pos], '')) = 'or' loop
      select x.pos, x.ast into pos, b from ul.sel_parse_at(p_t, pos + 1, 1) x;
      a := jsonb_build_object('op', 'or', 'args', jsonb_build_array(a, b));
    end loop;
    ast := a; return;
  elsif p_level = 1 then                               -- and
    select x.pos, x.ast into pos, a from ul.sel_parse_at(p_t, pos, 2) x;
    while lower(coalesce(p_t[pos], '')) = 'and' loop
      select x.pos, x.ast into pos, b from ul.sel_parse_at(p_t, pos + 1, 2) x;
      a := jsonb_build_object('op', 'and', 'args', jsonb_build_array(a, b));
    end loop;
    ast := a; return;
  end if;
  tok := p_t[pos];
  if tok is null then raise exception 'selector: something is missing at its end' using errcode = 'UL422'; end if;
  if lower(tok) = 'not' then
    select x.pos, x.ast into pos, a from ul.sel_parse_at(p_t, pos + 1, 2) x;
    ast := jsonb_build_object('op', 'not', 'arg', a); return;
  end if;
  if tok = '(' then
    select x.pos, x.ast into pos, a from ul.sel_parse_at(p_t, pos + 1, 0) x;
    if coalesce(p_t[pos], '') <> ')' then raise exception 'selector: a bracket is not closed' using errcode = 'UL422'; end if;
    pos := pos + 1; ast := a; return;
  end if;
  -- decision 225: changed since a date: the member's properties, state or place in a tree written by a commit on or after it
  if lower(tok) = 'changed' and lower(coalesce(p_t[pos + 1], '')) = 'since' then
    if p_t[pos + 2] is null or (ul.sel_lit(p_t[pos + 2]) #>> '{}') !~ '^\d{4}-\d{2}-\d{2}$' then
      raise exception 'selector: changed since takes a date, such as "2026-10-01"' using errcode = 'UL422'; end if;
    ast := jsonb_build_object('changed_since', ul.sel_lit(p_t[pos + 2]) #>> '{}'); pos := pos + 3; return;
  end if;
  if lower(tok) in ('member', 'children', 'descendants', 'idescendants', 'leaves') and p_t[pos + 1] = '(' then
    if p_t[pos + 3] is distinct from ')' or p_t[pos + 2] is null then
      raise exception 'selector: %(X) names one member', lower(tok) using errcode = 'UL422'; end if;
    ast := jsonb_build_object('set', lower(tok), 'of', ul.sel_lit(p_t[pos + 2]) #>> '{}'); pos := pos + 4; return;
  end if;
  if tok !~ '^[A-Za-z_]' then raise exception 'selector: expected a field or a set, found "%"', tok using errcode = 'UL422'; end if;
  if lower(tok) in ('label', 'origin') then
    if p_t[pos + 1] is distinct from '(' or p_t[pos + 3] is distinct from ')' then
      raise exception 'selector: %(...) names one %', lower(tok), case when lower(tok) = 'label' then 'label set' else 'attribute' end using errcode = 'UL422'; end if;
    f := jsonb_build_object('f', lower(tok), 'of', p_t[pos + 2]); pos := pos + 4;
  elsif lower(tok) in ('code', 'name', 'level', 'leaf', 'parent', 'ancestor', 'state') then
    f := jsonb_build_object('f', lower(tok)); pos := pos + 1;
  else
    f := jsonb_build_object('f', 'attr', 'of', tok); pos := pos + 1;
  end if;
  op := lower(coalesce(p_t[pos], ''));
  if op in ('=', '<>', '<', '<=', '>', '>=', 'like') then
    if p_t[pos + 1] is null or p_t[pos + 1] in ('(', ')', ',') then raise exception 'selector: % needs a value', op using errcode = 'UL422'; end if;
    ast := jsonb_build_object('field', f, 'cmp', op, 'value', ul.sel_lit(p_t[pos + 1])); pos := pos + 2;
  elsif op = 'in' then
    if p_t[pos + 1] is distinct from '(' then raise exception 'selector: in takes a list in brackets' using errcode = 'UL422'; end if;
    pos := pos + 2; vals := '[]';
    loop
      if p_t[pos] is null then raise exception 'selector: a bracket is not closed' using errcode = 'UL422'; end if;
      vals := vals || jsonb_build_array(ul.sel_lit(p_t[pos]));
      pos := pos + 1;
      exit when p_t[pos] = ')';
      if p_t[pos] is distinct from ',' then raise exception 'selector: values in a list are separated by commas' using errcode = 'UL422'; end if;
      pos := pos + 1;
    end loop;
    pos := pos + 1; ast := jsonb_build_object('field', f, 'in', vals);
  elsif op = 'is' then
    if lower(coalesce(p_t[pos + 1], '')) = 'missing' then ast := jsonb_build_object('field', f, 'missing', true); pos := pos + 2;
    elsif lower(coalesce(p_t[pos + 1], '')) = 'not' and lower(coalesce(p_t[pos + 2], '')) = 'missing' then
      ast := jsonb_build_object('field', f, 'missing', false); pos := pos + 3;
    else raise exception 'selector: is is followed by missing or not missing' using errcode = 'UL422'; end if;
  elsif f->>'f' = 'leaf' then
    ast := jsonb_build_object('field', f, 'cmp', '=', 'value', true);
  else
    raise exception 'selector: % needs a comparison (= <> < <= > >= like in, or is missing)', coalesce(f->>'of', f->>'f') using errcode = 'UL422';
  end if;
end $$;

create function ul.sel_parse(p_src text) returns jsonb language plpgsql immutable as $$
declare t text[] := ul.sel_tokens(p_src); r record;
begin
  select * into r from ul.sel_parse_at(t, 1, 0);
  if r.pos <= cardinality(t) then raise exception 'selector: unexpected "%" after a complete selector', t[r.pos] using errcode = 'UL422'; end if;
  return r.ast;
end $$;

-- the SQL of a parsed selector over the row "b" of ul.member_select (member_id, code, level, parent, ancestors, leaf,
-- state), with the date as $1; names are looked up, literals quoted
create function ul.sel_sql(p_ast jsonb, p_dim int) returns text language plpgsql stable as $$
declare f jsonb := p_ast->'field'; col text; aid int; v jsonb; num bool; s text;
begin
  if p_ast ? 'op' then
    if p_ast->>'op' = 'not' then return '(not coalesce(' || ul.sel_sql(p_ast->'arg', p_dim) || ', false))'; end if;
    return '(' || ul.sel_sql(p_ast->'args'->0, p_dim) || ' ' || (p_ast->>'op') || ' ' || ul.sel_sql(p_ast->'args'->1, p_dim) || ')';
  end if;
  if p_ast ? 'changed_since' then
    s := quote_literal(p_ast->>'changed_since') || '::date';
    return format('exists (select 1 from ul.commit_log k where k.tenant_id = ul.t() and k.at >= %1$s and ('
      || 'exists (select 1 from ul.member_attr x where x.tenant_id = ul.t() and x.member_id = b.member_id and k.tx in (x.tx_from, x.tx_to)) '
      || 'or exists (select 1 from ul.member_state x where x.tenant_id = ul.t() and x.member_id = b.member_id and k.tx in (x.tx_from, x.tx_to)) '
      || 'or exists (select 1 from ul.link x where x.tenant_id = ul.t() and x.change_set_id is null and x.from_member_id = b.member_id and k.tx in (x.tx_from, x.tx_to))))', s);
  end if;
  if p_ast ? 'set' then
    s := quote_literal(p_ast->>'of');
    return case p_ast->>'set' when 'member' then 'b.code = ' || s when 'children' then 'b.parent = ' || s
      when 'descendants' then s || ' = any(b.ancestors)' when 'idescendants' then '(b.code = ' || s || ' or ' || s || ' = any(b.ancestors))'
      else '(b.leaf and (b.code = ' || s || ' or ' || s || ' = any(b.ancestors)))' end;
  end if;
  if f->>'f' in ('attr', 'origin') then
    select a.attr_id into aid from ul.attr_definition a where a.tenant_id = ul.t() and a.dim_id = p_dim and a.code = f->>'of';
    if aid is null then raise exception 'selector: % is not an attribute of this dimension', f->>'of' using errcode = 'UL422'; end if;
    if not ul.cleared((select sensitivity from ul.attr_definition where tenant_id = ul.t() and attr_id = aid)) then
      raise exception 'selector: attribute % is not readable by this caller', f->>'of' using errcode = 'UL403'; end if;
    col := format('(select ma.%s from ul.member_attr ma where ma.tenant_id = ul.t() and ma.member_id = b.member_id and ma.attr_id = %s and ma.tx_to is null and ma.model_id is null and ma.valid @> $1 limit 1)',
                  case when f->>'f' = 'attr' then 'value #>> ''{}''' else 'origin' end, aid);
  elsif f->>'f' = 'label' then
    if not exists (select 1 from ul.attr_definition a where a.tenant_id = ul.t() and a.dim_id = p_dim and a.code = f->>'of' and a.role = 'label') then
      raise exception 'selector: % is not a label set of this dimension', f->>'of' using errcode = 'UL422'; end if;
    col := format('ul.member_label(b.member_id, %L, $1)', f->>'of');
  elsif f->>'f' = 'name' then
    col := format('ul.member_label(b.member_id, %L, $1)', coalesce((select a.code from ul.attr_definition a where a.tenant_id = ul.t() and a.dim_id = p_dim
                                                                    and a.role = 'label' order by a.code = 'name' desc, a.code limit 1), 'name'));
  elsif f->>'f' = 'ancestor' then
    if p_ast ? 'missing' then return case when (p_ast->>'missing')::bool then 'cardinality(b.ancestors) = 0' else 'cardinality(b.ancestors) > 0' end; end if;
    if p_ast->>'cmp' = '=' then return quote_literal(p_ast->'value' #>> '{}') || ' = any(b.ancestors)'; end if;
    if p_ast->>'cmp' = '<>' then return 'not (' || quote_literal(p_ast->'value' #>> '{}') || ' = any(b.ancestors))'; end if;
    if p_ast ? 'in' then return 'b.ancestors && ' || quote_literal(array(select jsonb_array_elements_text(p_ast->'in'))::text) || '::text[]'; end if;
    raise exception 'selector: ancestor is compared with = or <>, or in' using errcode = 'UL422';
  else
    col := 'b.' || (f->>'f');                         -- code, level, leaf, parent, state: whitelisted by the parser
  end if;
  if p_ast ? 'missing' then return col || case when (p_ast->>'missing')::bool then ' is null' else ' is not null' end; end if;
  if p_ast ? 'in' then
    return '(' || col || ')::text = any(' || quote_literal(array(select jsonb_array_elements_text(p_ast->'in'))::text) || '::text[])';
  end if;
  v := p_ast->'value';
  if p_ast->>'cmp' = 'like' then
    return '(' || col || ')::text like ' || quote_literal(replace(replace(replace(replace(v #>> '{}', '\', '\\'), '%', '\%'), '_', '\_'), '*', '%'));
  end if;
  num := jsonb_typeof(v) = 'number';
  if f->>'f' = 'leaf' then return 'b.leaf ' || (p_ast->>'cmp') || ' ' || quote_literal(v #>> '{}') || '::bool'; end if;
  if num then
    return format('(case when (%s)::text ~ ''^-?[0-9]+(\.[0-9]+)?$'' then (%s)::text::numeric end) %s %s', col, col, p_ast->>'cmp', v #>> '{}');
  end if;
  return '(' || col || ')::text ' || (p_ast->>'cmp') || ' ' || quote_literal(v #>> '{}');
end $$;

create function ul.member_select(p_app int, p_dim text, p_expr text, p_date date default current_date, p_tree text default null)
returns table (member text) language plpgsql stable as $$
declare v_dim int; v_lt int; ast jsonb := ul.sel_parse(p_expr); pred text;
begin
  select dim_id into v_dim from ul.dim where tenant_id = ul.t() and application_id = p_app and code = p_dim;
  if v_dim is null then raise exception 'no dimension %', p_dim using errcode = 'UL404'; end if;
  begin
    v_lt := ul.named_tree(p_app, v_dim, null, p_tree);
  exception when sqlstate 'UL422' then
    if p_tree is not null or ast::text ~ '"(set|f)": "(level|leaf|parent|ancestor|member|children|descendants|idescendants|leaves)"' then raise; end if;
  end;
  pred := ul.sel_sql(ast, v_dim);
  return query execute format($q$
    with recursive lk as materialized (select l.from_member_id c, l.to_member_id p from ul.links_at($1) l where l.link_type_id = %s),
    w(id, depth, ancestors, parent) as (
      select r.p, 0, array[]::text[], null::text from (select distinct p from lk where p not in (select c from lk)) r
      union all
      select lk.c, w.depth + 1, w.ancestors || ul.member_code(w.id), ul.member_code(w.id) from w join lk on lk.p = w.id where w.depth < 64),
    b as (select m.member_id, m.code, w.depth level, w.parent, coalesce(w.ancestors, '{}') ancestors,
                 not exists (select 1 from lk where lk.p = m.member_id) leaf, ul.state_at(m.member_id, $1) state
          from ul.member m left join w on w.id = m.member_id where m.tenant_id = ul.t() and m.dim_id = %s)
    select b.code from b where coalesce(%s, false) order by b.code$q$, coalesce(v_lt, -1), v_dim, pred) using coalesce(p_date, current_date);
end $$;

create function ledger.member_select(p_dim text, p_expr text, p_date date default null, p_tree text default null)
returns table (member text) language plpgsql stable security definer set search_path = pg_catalog, ul, pg_temp as $$
declare b ul.login_binding := ul.bind_login(); v_sens text;
begin
  select d.sensitivity into v_sens from ul.dim d where d.tenant_id = b.tenant_id and d.application_id = b.application_id and d.code = p_dim;
  if v_sens is null then raise exception 'no dimension %', p_dim using errcode = 'UL404'; end if;
  if not ul.cleared(v_sens) then raise exception 'dimension % is of % data; this caller may not read it', p_dim, v_sens using errcode = 'UL403'; end if;
  return query select * from ul.member_select(b.application_id, p_dim, p_expr, coalesce(p_date, current_date), p_tree);
end $$;

-- Master data step MD1 (section 12 item 93), first part: decision 215 (select, act, preview, stage) and decision 216's
-- first tree operation (move under). An operation is a selector (225), an action and the members it matched when
-- staged; it stages one change item per member (an attribute set or cleared to inherited) or one move per member in a
-- tree, all in one change set, and keeps the matched set's hash. At apply the selector runs again on the set's date,
-- and a different match is refused with UL409 naming the members added and gone. The preview lists each operation.
create table change_op (
  tenant_id uuid not null, change_set_id uuid not null, op_no int not null, dim_id int not null,
  selector text not null, action jsonb not null, matched int not null, matched_hash bytea not null, matched_codes text[] not null,
  author_id uuid not null, actor_kind text not null, evidence jsonb, staged_tx bigint not null,
  primary key (tenant_id, change_set_id, op_no),
  foreign key (tenant_id, change_set_id) references change_set, foreign key (tenant_id, dim_id) references dim,
  foreign key (tenant_id, author_id) references principal, foreign key (tenant_id, staged_tx) references commit_log);
alter table change_item add column change_op int;

create function ul.cs_stage_op(p_cs uuid, p_dim text, p_selector text, p_action jsonb, p_author uuid, p_evidence jsonb default null)
returns jsonb language plpgsql as $$
declare c ul.change_set := ul.cs_draft(p_cs); d date; codes text[]; n int; k int; m text; v_dim int; items int := 0; tree text; par int;
        v_lt int; mid int; lk record; ch record; v jsonb; dcode text; miss text[]; tl record; cur text; nv text; pasted text[]; w jsonb;
        done_ text[] := '{}'; picked text[];
begin
  d := coalesce(c.effective, current_date);
  select dim_id into v_dim from ul.dim where tenant_id = ul.t() and application_id = c.application_id and code = p_dim;
  if v_dim is null then raise exception 'no dimension %', p_dim using errcode = 'UL422'; end if;
  tree := coalesce(p_action->'move_under'->>'tree', p_action->>'tree');
  -- a pasted list (or the clipboard): "list:" and codes or labels separated by new lines, commas, semicolons or tabs.
  -- Every entry must name a member on the set's date (the ones that do not are refused, named); it is kept as the
  -- selector code in (...), so the apply's second run of the selector checks it the same way.
  if p_selector ~* '^\s*list\s*:' then
    pasted := array(select distinct btrim(x) from regexp_split_to_table(regexp_replace(p_selector, '^\s*list\s*:', '', 'i'), '[\n\r\t,;]+') x
                    where btrim(x) <> '');
    miss := array(select x from unnest(pasted) x where ul.member_by_name(v_dim, x, d) is null order by 1);
    if cardinality(miss) > 0 then
      raise exception 'the pasted list names % entr(ies) that are not members of % on %: %', cardinality(miss), p_dim, d, array_to_string(miss[1:10], ', ')
        using errcode = 'UL422'; end if;
    p_selector := 'code in (' || (select string_agg('"' || ul.member_code(ul.member_by_name(v_dim, x, d)) || '"', ', ' order by x) from unnest(pasted) x) || ')';
  end if;
  codes := array(select s.member from ul.member_select(c.application_id, p_dim, p_selector, d, tree) s order by 1);
  if cardinality(codes) = 0 then raise exception 'selector "%" picks no member of % on %', p_selector, p_dim, d using errcode = 'UL422'; end if;
  if not (p_action ? 'set' or p_action ? 'clear' or p_action ? 'move_under' or p_action ? 'copy' or p_action ? 'lookup' or p_action ? 'retire'
          or p_action ? 'insert_level' or p_action ? 'remove_level' or p_action ? 'reparent' or p_action ? 'add_like' or p_action ? 'rename'
          or p_action ? 'formula' or p_action ? 'copy_subtree') then
    raise exception 'an operation sets an attribute, sets one by a formula, clears one to inherited, copies one, sets one from a table, renames by a pattern, retires members, adds one like another, moves or reparents members, or inserts or removes a level' using errcode = 'UL422'; end if;
  tree := coalesce(tree, p_action->'insert_level'->>'tree', p_action->'remove_level'->>'tree', p_action->'reparent'->>'tree');
  if p_action ? 'reparent' then
    miss := array(select x from unnest(codes) x where not (p_action->'reparent'->'table') ? x);
    if cardinality(miss) > 0 then
      raise exception 'the table gives no parent for % member(s) the selector picks: %', cardinality(miss), array_to_string(miss[1:5], ', ') using errcode = 'UL422'; end if;
  end if;
  dcode := p_dim;
  if p_action ? 'lookup' then
    miss := array(select x from unnest(codes) x where not (p_action->'lookup'->'table') ? x);
    if cardinality(miss) > 0 then
      raise exception 'the table gives no value for % member(s) the selector picks: %', cardinality(miss), array_to_string(miss[1:5], ', ') using errcode = 'UL422'; end if;
  end if;
  select coalesce(max(op_no), 0) + 1 into n from ul.change_op where tenant_id = ul.t() and change_set_id = p_cs;
  insert into ul.change_op values (ul.t(), p_cs, n, v_dim, p_selector, p_action, cardinality(codes),
    sha256(convert_to(array_to_string(codes, chr(31)), 'utf8')), codes, coalesce(p_author, c.created_by),
    coalesce((select kind from ul.principal where tenant_id = ul.t() and principal_id = coalesce(p_author, c.created_by)), 'person'), p_evidence,
    coalesce(nullif(current_setting('ul.tx', true), '')::bigint, c.created_tx));
  if p_action ? 'insert_level' or p_action ? 'remove_level' then
    -- decision 216: a level inserted (a new member under a parent, the selected members moved under it) or removed
    -- (each selected member's children moved to its parent, and the member itself out of the tree and retired)
    v_lt := ul.lt(c.application_id, tree);
    if v_lt is null then raise exception 'no tree %', tree using errcode = 'UL422'; end if;
    if p_action ? 'insert_level' then
      if exists (select 1 from ul.member where tenant_id = ul.t() and dim_id = v_dim and code = p_action->'insert_level'->>'code') then
        raise exception '% is already a member of %', p_action->'insert_level'->>'code', p_dim using errcode = 'UL422'; end if;
      perform ul.ci_stage(p_cs, 'member', 'add', jsonb_build_object('dim', p_dim, 'code', p_action->'insert_level'->>'code'), '{"state": "active"}', 'insert a level', p_author, p_evidence);
      perform ul.ci_stage(p_cs, 'link', 'add', jsonb_build_object('type', tree, 'from', p_action->'insert_level'->>'code', 'to', p_action->'insert_level'->>'parent'),
                          '{}', 'insert a level', p_author, p_evidence);
      items := 2;
      foreach m in array codes loop
        select l.link_id into lk from ul.links_at(d) l where l.link_type_id = v_lt and l.from_member_id = (select member_id from ul.member where tenant_id = ul.t() and dim_id = v_dim and code = m) limit 1;
        if lk.link_id is not null then perform ul.cs_end(p_cs, lk.link_id); end if;
        perform ul.ci_stage(p_cs, 'link', 'add', jsonb_build_object('type', tree, 'from', m, 'to', p_action->'insert_level'->>'code'), '{}', 'insert a level', p_author, p_evidence);
        items := items + 1;
      end loop;
    else
      if exists (select 1 from unnest(codes) a join unnest(codes) b on a <> b
                 join ul.member ma on ma.tenant_id = ul.t() and ma.dim_id = v_dim and ma.code = a join ul.member mb on mb.tenant_id = ul.t() and mb.dim_id = v_dim and mb.code = b
                 join ul.links_at(d) l on l.link_type_id = v_lt and l.from_member_id = ma.member_id and l.to_member_id = mb.member_id) then
        raise exception 'a level is removed one at a time: the selector picks a member and its parent' using errcode = 'UL422'; end if;
      foreach m in array codes loop
        mid := (select member_id from ul.member where tenant_id = ul.t() and dim_id = v_dim and code = m);
        select l.link_id, l.to_member_id into lk from ul.links_at(d) l where l.link_type_id = v_lt and l.from_member_id = mid limit 1;
        if lk.link_id is null then raise exception '% is at the top of %: there is no level above it to take its children', m, tree using errcode = 'UL422'; end if;
        for ch in select l.from_member_id from ul.links_at(d) l where l.link_type_id = v_lt and l.to_member_id = mid loop
          perform ul.cs_move(p_cs, tree, ch.from_member_id, lk.to_member_id); items := items + 1;
        end loop;
        perform ul.cs_end(p_cs, lk.link_id);
        perform ul.ci_stage(p_cs, 'member_state', 'set', jsonb_build_object('dim', p_dim, 'code', m), '{"state": "retired"}', 'remove a level', p_author, p_evidence);
        items := items + 1;
      end loop;
    end if;
  elsif p_action ? 'reparent' then
    -- decision 216: reparent by a table of member code to parent code; a member already under its parent is left alone
    v_lt := ul.lt(c.application_id, tree);
    if v_lt is null then raise exception 'a reparent names its tree' using errcode = 'UL422'; end if;
    foreach m in array codes loop
      mid := (select member_id from ul.member where tenant_id = ul.t() and dim_id = v_dim and code = m);
      par := (select member_id from ul.member where tenant_id = ul.t() and dim_id = v_dim and code = p_action->'reparent'->'table'->>m);
      if par is null then raise exception 'no parent % in % for %', p_action->'reparent'->'table'->>m, p_dim, m using errcode = 'UL422'; end if;
      continue when exists (select 1 from ul.links_at(d) l where l.link_type_id = v_lt and l.from_member_id = mid and l.to_member_id = par);
      perform ul.cs_move(p_cs, tree, mid, par); items := items + 1;
    end loop;
  elsif p_action ? 'add_like' then
    -- decision 216: add like: a new member copied from the one member the selector picks, with its typed properties (not
    -- labels or unique ones, which are its own) and its place in every tree of the dimension on the set's date
    if cardinality(codes) <> 1 then
      raise exception 'add like copies one member: the selector picks %', cardinality(codes) using errcode = 'UL422'; end if;
    if exists (select 1 from ul.member where tenant_id = ul.t() and dim_id = v_dim and code = p_action->'add_like'->>'code') then
      raise exception '% is already a member of %', p_action->'add_like'->>'code', p_dim using errcode = 'UL422'; end if;
    mid := (select member_id from ul.member where tenant_id = ul.t() and dim_id = v_dim and code = codes[1]);
    perform ul.ci_stage(p_cs, 'member', 'add', jsonb_build_object('dim', p_dim, 'code', p_action->'add_like'->>'code'), '{"state": "active"}',
                        'add like ' || codes[1], p_author, p_evidence);
    items := 1;
    for tl in select t.code tcode, ul.member_code(l.to_member_id) par_code from ul.links_at(d) l
              join ul.link_type t on t.tenant_id = ul.t() and t.link_type_id = l.link_type_id
              where l.from_member_id = mid and t.semantic = 'hierarchy' and t.from_dim_id = v_dim order by t.code loop
      perform ul.ci_stage(p_cs, 'link', 'add', jsonb_build_object('type', tl.tcode, 'from', p_action->'add_like'->>'code', 'to', tl.par_code), '{}',
                          'add like ' || codes[1], p_author, p_evidence);
      items := items + 1;
    end loop;
    perform set_config('ul.change_op', n::text, true);
    for tl in select a.code acode, ma.value from ul.member_attr ma join ul.attr_definition a on a.tenant_id = ma.tenant_id and a.attr_id = ma.attr_id
              where ma.tenant_id = ul.t() and ma.member_id = mid and ma.tx_to is null and ma.model_id is null and ma.valid @> d and ma.origin = 'typed'
                and a.role is distinct from 'label' and not coalesce((a.checks->>'unique')::bool, false) order by a.code loop
      perform ul.ci_stage(p_cs, 'attribute', 'set', jsonb_build_object('dim', p_dim, 'code', p_action->'add_like'->>'code', 'attr', tl.acode),
                          jsonb_build_object('value', tl.value), null, p_author, p_evidence);
      items := items + 1;
    end loop;
    perform set_config('ul.change_op', '', true);
  elsif p_action ? 'rename' then
    -- decision 216: rename by pattern: a label set's value rewritten by a regular expression (the code never changes, 184)
    if (select role from ul.attr_definition where tenant_id = ul.t() and dim_id = v_dim and code = p_action->'rename'->>'attr') is distinct from 'label' then
      raise exception 'a rename rewrites a label set; % is not one (a code never changes, decision 184)', p_action->'rename'->>'attr' using errcode = 'UL422'; end if;
    perform set_config('ul.change_op', n::text, true);
    foreach m in array codes loop
      cur := ul.member_label((select member_id from ul.member where tenant_id = ul.t() and dim_id = v_dim and code = m), p_action->'rename'->>'attr', d);
      nv := regexp_replace(cur, p_action->'rename'->>'pattern', coalesce(p_action->'rename'->>'replace', ''), coalesce(p_action->'rename'->>'flags', ''));
      continue when cur is null or nv = cur;
      perform ul.ci_stage(p_cs, 'attribute', 'set', jsonb_build_object('dim', p_dim, 'code', m, 'attr', p_action->'rename'->>'attr'),
                          jsonb_build_object('value', nv), null, p_author, p_evidence);
      items := items + 1;
    end loop;
    perform set_config('ul.change_op', '', true);
  elsif p_action ? 'copy_subtree' then
    -- decision 216: copy a subtree to another tree of the dimension: each selected member is placed under the parent the
    -- action names (or at the top), and every member below it in the source tree under the same parent as there
    v_lt := ul.lt(c.application_id, p_action->'copy_subtree'->>'from_tree');
    if v_lt is null or ul.lt(c.application_id, p_action->'copy_subtree'->>'to_tree') is null then
      raise exception 'a copy names the tree it reads (from_tree) and the tree it writes (to_tree)' using errcode = 'UL422'; end if;
    foreach m in array codes loop
      mid := (select member_id from ul.member where tenant_id = ul.t() and dim_id = v_dim and code = m);
      if p_action->'copy_subtree'->>'parent' is not null then
        perform ul.ci_stage(p_cs, 'link', 'add', jsonb_build_object('type', p_action->'copy_subtree'->>'to_tree', 'from', m, 'to', p_action->'copy_subtree'->>'parent'),
                            '{}', 'copy of ' || m, p_author, p_evidence);
        items := items + 1;
      end if;
      for tl in select ul.member_code(l.from_member_id) ch_code, ul.member_code(l.to_member_id) par_code
                from ul.closure(v_lt, d) cl join ul.links_at(d) l on l.link_type_id = v_lt and l.from_member_id = cl.descendant_id
                where cl.ancestor_id = mid order by cl.depth, 1 loop
        perform ul.ci_stage(p_cs, 'link', 'add', jsonb_build_object('type', p_action->'copy_subtree'->>'to_tree', 'from', tl.ch_code, 'to', tl.par_code),
                            '{}', 'copy of ' || m, p_author, p_evidence);
        items := items + 1;
      end loop;
    end loop;
  elsif p_action ? 'formula' then
    -- decision 215: set by formula: {"attr", "case": [{"when": condition, "then": value}, ...], "else": value}. Each member
    -- takes the value of the first condition (a selector, 225) it meets; with no else, a member that meets none is left as it is
    perform set_config('ul.change_op', n::text, true);
    for w in select x from jsonb_array_elements(coalesce(p_action->'formula'->'case', '[]')) x loop
      picked := array(select s.member from ul.member_select(c.application_id, p_dim, w->>'when', d, tree) s
                      where s.member = any (codes) and s.member <> all (done_));
      foreach m in array picked loop
        perform ul.ci_stage(p_cs, 'attribute', 'set', jsonb_build_object('dim', p_dim, 'code', m, 'attr', p_action->'formula'->>'attr'),
                            jsonb_build_object('value', w->'then'), null, p_author, p_evidence);
        items := items + 1;
      end loop;
      done_ := done_ || picked;
    end loop;
    if p_action->'formula' ? 'else' then
      foreach m in array codes loop
        continue when m = any (done_);
        perform ul.ci_stage(p_cs, 'attribute', 'set', jsonb_build_object('dim', p_dim, 'code', m, 'attr', p_action->'formula'->>'attr'),
                            jsonb_build_object('value', p_action->'formula'->'else'), null, p_author, p_evidence);
        items := items + 1;
      end loop;
    end if;
    perform set_config('ul.change_op', '', true);
  elsif p_action ? 'retire' then
    foreach m in array codes loop
      perform ul.ci_stage(p_cs, 'member_state', 'set', jsonb_build_object('dim', p_dim, 'code', m), '{"state": "retired"}', null, p_author, p_evidence);
      items := items + 1;
    end loop;
  elsif p_action ? 'copy' or p_action ? 'lookup' then
    perform set_config('ul.change_op', n::text, true);
    foreach m in array codes loop
      if p_action ? 'copy' then
        select ma.value into v from ul.member_attr ma join ul.attr_definition a on a.tenant_id = ma.tenant_id and a.attr_id = ma.attr_id
        where ma.tenant_id = ul.t() and a.dim_id = v_dim and a.code = p_action->'copy'->>'from'
          and ma.member_id = (select member_id from ul.member where tenant_id = ul.t() and dim_id = v_dim and code = m)
          and ma.tx_to is null and ma.model_id is null and ma.valid @> d;
        continue when v is null;                     -- nothing to copy: the target is left as it is
      else
        v := p_action->'lookup'->'table'->m;
      end if;
      perform ul.ci_stage(p_cs, 'attribute', 'set', jsonb_build_object('dim', p_dim, 'code', m, 'attr', coalesce(p_action->'copy'->>'to', p_action->'lookup'->>'attr')),
                          jsonb_build_object('value', v), null, p_author, p_evidence);
      items := items + 1;
    end loop;
    perform set_config('ul.change_op', '', true);
  elsif p_action ? 'move_under' then
    select mm.member_id into par from ul.member mm where mm.tenant_id = ul.t() and mm.dim_id = v_dim and mm.code = p_action->'move_under'->>'parent';
    if par is null then raise exception 'no parent % in %', p_action->'move_under'->>'parent', p_dim using errcode = 'UL422'; end if;
    if tree is null then raise exception 'a move names its tree' using errcode = 'UL422'; end if;
    foreach m in array codes loop
      perform ul.cs_move(p_cs, tree, (select mm.member_id from ul.member mm where mm.tenant_id = ul.t() and mm.dim_id = v_dim and mm.code = m), par);
      items := items + 1;
    end loop;
  else
    perform set_config('ul.change_op', n::text, true);
    foreach m in array codes loop
      k := ul.ci_stage(p_cs, 'attribute', case when p_action ? 'clear' then 'end' else 'set' end,
             jsonb_build_object('dim', p_dim, 'code', m, 'attr', coalesce(p_action->'set'->>'attr', p_action->>'clear')),
             case when p_action ? 'set' then jsonb_build_object('value', p_action->'set'->'value') end,
             null, p_author, p_evidence);
      items := items + 1;
    end loop;
    perform set_config('ul.change_op', '', true);
  end if;
  return jsonb_build_object('op', n, 'matched', cardinality(codes), 'items', items, 'sample', to_jsonb(codes[1:5]));
end $$;

-- At apply: each operation's selector, run again on the set's date, must pick the members it picked when staged
create function ul.cs_ops_check(p_cs uuid) returns void language plpgsql as $$
declare c ul.change_set; o ul.change_op; now_codes text[]; added text[]; gone text[];
begin
  select * into c from ul.change_set where tenant_id = ul.t() and change_set_id = p_cs;
  for o in select * from ul.change_op where tenant_id = ul.t() and change_set_id = p_cs order by op_no loop
    now_codes := array(select s.member from ul.member_select(c.application_id, (select code from ul.dim where tenant_id = ul.t() and dim_id = o.dim_id),
                         o.selector, coalesce(c.effective, current_date), coalesce(o.action->'move_under'->>'tree', o.action->>'tree')) s order by 1);
    if sha256(convert_to(array_to_string(now_codes, chr(31)), 'utf8')) <> o.matched_hash then
      added := array(select x from unnest(now_codes) x except select y from unnest(o.matched_codes) y order by 1);
      gone := array(select y from unnest(o.matched_codes) y except select x from unnest(now_codes) x order by 1);
      raise exception 'operation % (%) picked % member(s) when staged and picks % now: added %, gone %; stage it again',
        o.op_no, o.selector, o.matched, cardinality(now_codes), coalesce(nullif(array_to_string(added[1:10], ', '), ''), 'none'),
        coalesce(nullif(array_to_string(gone[1:10], ', '), ''), 'none') using errcode = 'UL409';
    end if;
  end loop;
end $$;

create function ledger.cs_stage_op(p_cs uuid, p_dim text, p_selector text, p_action jsonb, p_evidence jsonb default null) returns jsonb
language plpgsql security definer set search_path = pg_catalog, ul, pg_temp as $$
declare b ul.login_binding := ul.bind_login();
begin
  perform ul.cs_drafter(b); perform ul.cs_of_login(p_cs);
  return ul.cs_stage_op(p_cs, p_dim, p_selector, p_action, b.principal_id, p_evidence);
end $$;

-- Master data step MD1, decision 226 (first part): validation by stage. A change set's findings come from one function
-- (ul.cs_findings): a typed value its attribute's checks refuse (value_check), a member added in this set and in
-- another open one (duplicate_code), and a member added without a required attribute (required_missing). Each check has
-- a severity per stage, off, warn or error (ul.check_severity: the application's own row, else the platform's default);
-- an error at submit stops the submit and an error at approve stops the approval, naming each finding; a warning is
-- shown and may be acknowledged, which is recorded with who and when. "My issues" lists a person's open findings.
create table check_severity (
  tenant_id uuid not null, application_id int not null, check_code text not null,
  at_submit text not null check (at_submit in ('off', 'warn', 'error')), at_approve text not null check (at_approve in ('off', 'warn', 'error')),
  primary key (tenant_id, application_id, check_code),
  foreign key (tenant_id, application_id) references application);
create table cs_ack (
  tenant_id uuid not null, change_set_id uuid not null, item_no int not null, check_code text not null,
  ack_by uuid not null, ack_tx bigint not null, note text,
  primary key (tenant_id, change_set_id, item_no, check_code),
  foreign key (tenant_id, change_set_id) references change_set, foreign key (tenant_id, ack_by) references principal,
  foreign key (tenant_id, ack_tx) references commit_log);

create function ul.check_severity(p_app int, p_check text, p_stage text) returns text language sql stable as $$
  select coalesce(
    (select case when p_stage = 'submit' then s.at_submit else s.at_approve end from ul.check_severity s
     where s.tenant_id = ul.t() and s.application_id = p_app and s.check_code = p_check),
    case p_check when 'value_check' then 'error'
                 when 'duplicate_code' then 'warn'   -- another open request may be withdrawn; an application can make it an error
                 when 'required_missing' then case when p_stage = 'submit' then 'warn' else 'error' end
                 else 'warn' end) $$;

create function ul.cs_findings(p_cs uuid) returns table (item_no int, check_code text, member text, message text) language sql stable as $$
  with c as (select * from ul.change_set where tenant_id = ul.t() and change_set_id = p_cs),
  it as (select i.* from ul.change_item i where i.tenant_id = ul.t() and i.change_set_id = p_cs and i.outcome is distinct from 'rejected')
  -- a typed value the attribute's checks refuse, read against the values as they stand
  select it.item_no, 'value_check', it.object_key->>'code', ul.attr_value_problem(a.attr_id, m.member_id, it.after->'value',
           daterange(coalesce((select effective from c), current_date), null))
  from it join ul.dim d on d.tenant_id = ul.t() and d.application_id = (select application_id from c) and d.code = it.object_key->>'dim'
  join ul.attr_definition a on a.tenant_id = ul.t() and a.dim_id = d.dim_id and a.code = it.object_key->>'attr'
  left join ul.member m on m.tenant_id = ul.t() and m.dim_id = d.dim_id and m.code = it.object_key->>'code'
  where it.kind = 'attribute' and it.op = 'set' and ul.attr_value_problem(a.attr_id, m.member_id, it.after->'value',
           daterange(coalesce((select effective from c), current_date), null)) is not null
  union all
  -- the same member added in another open change set
  select it.item_no, 'duplicate_code', it.object_key->>'code',
         format('%s %s is also added in "%s" (%s)', it.object_key->>'dim', it.object_key->>'code', o.title, o.status)
  from it join ul.change_item oi on oi.tenant_id = ul.t() and oi.change_set_id <> p_cs and oi.kind = 'member' and oi.op = 'add' and oi.object_key = it.object_key
  join ul.change_set o on o.tenant_id = ul.t() and o.change_set_id = oi.change_set_id and o.status in ('draft', 'submitted', 'approved')
  where it.kind = 'member' and it.op = 'add'
  union all
  -- a member added without a required attribute
  select it.item_no, 'required_missing', it.object_key->>'code', format('%s %s has no %s', it.object_key->>'dim', it.object_key->>'code', a.code)
  from it join ul.dim d on d.tenant_id = ul.t() and d.application_id = (select application_id from c) and d.code = it.object_key->>'dim'
  join ul.attr_definition a on a.tenant_id = ul.t() and a.dim_id = d.dim_id and a.required and a.source = 'value'
  where it.kind = 'member' and it.op = 'add'
    and not exists (select 1 from it x where x.kind = 'attribute' and x.op = 'set' and x.object_key->>'dim' = it.object_key->>'dim'
                      and x.object_key->>'code' = it.object_key->>'code' and x.object_key->>'attr' = a.code)
  order by 1, 2 $$;

-- the findings with their severity at a stage and any acknowledgement
create function ul.cs_findings_at(p_cs uuid, p_stage text)
returns table (item_no int, check_code text, member text, message text, severity text, acknowledged_by text, acknowledged_tx bigint)
language sql stable as $$
  select f.item_no, f.check_code, f.member, f.message,
         ul.check_severity((select application_id from ul.change_set where tenant_id = ul.t() and change_set_id = p_cs), f.check_code, p_stage),
         (select p.display_name from ul.principal p where p.tenant_id = ul.t() and p.principal_id = k.ack_by), k.ack_tx
  from ul.cs_findings(p_cs) f
  left join ul.cs_ack k on k.tenant_id = ul.t() and k.change_set_id = p_cs and k.item_no = f.item_no and k.check_code = f.check_code
  where ul.check_severity((select application_id from ul.change_set where tenant_id = ul.t() and change_set_id = p_cs), f.check_code, p_stage) <> 'off' $$;

create function ul.cs_stage_gate(p_cs uuid, p_stage text) returns void language plpgsql as $$
declare n int; msg text;
begin
  select count(*), string_agg(format('item %s: %s', f.item_no, f.message), '; ' order by f.item_no) into n, msg
  from ul.cs_findings_at(p_cs, p_stage) f where f.severity = 'error';
  if n > 0 then
    raise exception 'change set has % finding(s) that stop its %: %', n, case when p_stage = 'submit' then 'submission' else 'approval' end, msg
      using errcode = 'UL422'; end if;
end $$;

create function ul.cs_acknowledge(p_cs uuid, p_item int, p_check text, p_who uuid, p_note text default null) returns bigint language plpgsql as $$
declare t bigint; sev text;
begin
  select f.severity into sev from ul.cs_findings_at(p_cs, (select case when status = 'draft' then 'submit' else 'approve' end
                                                          from ul.change_set where tenant_id = ul.t() and change_set_id = p_cs)) f
  where f.item_no = p_item and f.check_code = p_check;
  if sev is null then raise exception 'item % has no % finding to acknowledge', p_item, p_check using errcode = 'UL422'; end if;
  if sev = 'error' then raise exception 'item %''s % finding is an error at this stage: it is fixed, not acknowledged', p_item, p_check using errcode = 'UL422'; end if;
  t := ul.begin_commit(p_who, 'config', sha256(convert_to(p_cs::text || p_item || p_check, 'utf8')));
  insert into ul.cs_ack values (ul.t(), p_cs, p_item, p_check, p_who, t, p_note)
  on conflict (tenant_id, change_set_id, item_no, check_code) do nothing;
  return t;
end $$;

-- a person's open findings: the warnings and errors in the open change sets they wrote, not yet acknowledged
create function ul.my_issues(p_who uuid) returns table (change_set uuid, title text, status text, item_no int, check_code text, member text, message text, severity text)
language sql stable as $$
  select c.change_set_id, c.title, c.status, f.item_no, f.check_code, f.member, f.message, f.severity
  from ul.change_set c cross join lateral ul.cs_findings_at(c.change_set_id, case when c.status = 'draft' then 'submit' else 'approve' end) f
  where c.tenant_id = ul.t() and c.created_by = p_who and c.status in ('draft', 'submitted', 'approved') and f.acknowledged_by is null
  order by c.title, f.item_no $$;

create function ledger.cs_acknowledge(p_cs uuid, p_item int, p_check text, p_note text default null) returns bigint
language plpgsql security definer set search_path = pg_catalog, ul, pg_temp as $$
declare b ul.login_binding := ul.bind_login();
begin
  perform ul.cs_of_login(p_cs);
  return ul.cs_acknowledge(p_cs, p_item, p_check, b.principal_id, p_note);
end $$;

create function ledger.my_issues() returns table (change_set uuid, title text, status text, item_no int, check_code text, member text, message text, severity text)
language plpgsql stable security definer set search_path = pg_catalog, ul, pg_temp as $$
declare b ul.login_binding := ul.bind_login();
begin
  return query select * from ul.my_issues(b.principal_id);
end $$;

-- =====================================================================================================
-- Master data step MD4, decision 218 (first part): source systems and the crosswalk. A label set may belong to a
-- source system (`attr_definition.source_system_id`): its values are that system's keys for the members, the 1:1
-- crosswalk a load reads (decision 184). A property may name the system that owns it (`owner_system_id`): a value from
-- the owner, or for a property no system owns, is staged as an item; a value from another system is never an item:
-- it is recorded as a `source_finding` and, for a label, kept in that system's own label set of the dimension.
-- =====================================================================================================
alter table attr_definition add column source_system_id int, add column owner_system_id int;
alter table attr_definition add constraint attr_definition_source_system foreign key (tenant_id, source_system_id) references external_system;
alter table attr_definition add constraint attr_definition_owner_system foreign key (tenant_id, owner_system_id) references external_system;
alter table attr_definition add constraint attr_definition_source_label check (source_system_id is null or coalesce(role, '') = 'label');

create table source_finding (
  tenant_id uuid not null, finding_id bigint generated always as identity, system_id int not null, member_id int not null,
  attr_id int not null, value jsonb, owner_system_id int, kept_as text check (kept_as in ('source_label', 'finding')),
  tx bigint not null,
  primary key (tenant_id, finding_id),
  foreign key (tenant_id, system_id) references external_system, foreign key (tenant_id, member_id) references member,
  foreign key (tenant_id, attr_id) references attr_definition, foreign key (tenant_id, tx) references commit_log);
create trigger source_finding_append_only before update or delete on source_finding for each row execute function ul.append_only();

-- a member by a source system's key in that system's label set of the dimension, on a date (case ignored, as labels are unique)
create function ul.member_by_source(p_system int, p_dim int, p_key text, p_date date) returns int language sql stable as $$
  select ma.member_id from ul.member_attr ma
  join ul.attr_definition a on a.tenant_id = ma.tenant_id and a.attr_id = ma.attr_id and a.role = 'label' and a.source_system_id = p_system and a.dim_id = p_dim
  where ma.tenant_id = ul.t() and ma.tx_to is null and ma.model_id is null and ma.valid @> p_date and lower(ma.value #>> '{}') = lower(p_key)
  limit 1 $$;

-- a load's map step: the one mapping table first (decision 79), then the source's own keys (the crosswalk)
create function ul.map_inbound_member(p_system int, p_field text, p_dim text, p_code text, p_date date) returns int language sql stable as $$
  select coalesce(ul.map_inbound(p_system, p_field, p_code, p_date),
                  ul.member_by_source(p_system, (select dim_id from ul.dim where tenant_id = ul.t() and code = p_dim order by application_id limit 1),
                                      p_code, p_date)) $$;

-- a property value a source sends: 'item' (staged in p_cs), 'source_label' (kept in the system's label set, with a
-- finding) or 'finding' (recorded only)
create function ul.source_value(p_system text, p_dim text, p_code text, p_attr text, p_value jsonb, p_date date,
                                p_cs uuid, p_tx bigint, p_author uuid) returns text language plpgsql as $$
declare c ul.change_set; v_sys int; v_dim int; a ul.attr_definition; v_mid int; v_set int; v_kept text;
begin
  select * into c from ul.change_set where tenant_id = ul.t() and change_set_id = p_cs;
  select system_id into v_sys from ul.external_system where tenant_id = ul.t() and code = p_system;
  if v_sys is null then raise exception 'no source system %', p_system using errcode = 'UL422'; end if;
  select dim_id into v_dim from ul.dim where tenant_id = ul.t() and application_id = c.application_id and code = p_dim;
  select * into a from ul.attr_definition where tenant_id = ul.t() and dim_id = v_dim and code = p_attr;
  if a.attr_id is null then raise exception 'no attribute % on %', p_attr, p_dim using errcode = 'UL422'; end if;
  v_mid := (select member_id from ul.member where tenant_id = ul.t() and dim_id = v_dim and code = p_code);
  if v_mid is null then raise exception '% is not a member of %', p_code, p_dim using errcode = 'UL422'; end if;
  if a.owner_system_id is null or a.owner_system_id = v_sys then
    perform ul.ci_stage(p_cs, 'attribute', 'set', jsonb_build_object('dim', p_dim, 'code', p_code, 'attr', p_attr), jsonb_build_object('value', p_value),
                        'from ' || p_system, p_author, jsonb_build_object('source', p_system));
    return 'item';
  end if;
  v_kept := 'finding';
  if a.role = 'label' then
    select attr_id into v_set from ul.attr_definition where tenant_id = ul.t() and dim_id = v_dim and role = 'label' and source_system_id = v_sys;
    if v_set is not null then
      if (select value from ul.member_attr where tenant_id = ul.t() and member_id = v_mid and attr_id = v_set and tx_to is null and model_id is null
            and valid @> p_date) is distinct from p_value then
        perform ul.dated_set('ul.member_attr', jsonb_build_object('member_id', v_mid, 'attr_id', v_set), jsonb_build_object('value', p_value), p_date, p_tx);
      end if;
      v_kept := 'source_label';
    end if;
  end if;
  insert into ul.source_finding (tenant_id, system_id, member_id, attr_id, value, owner_system_id, kept_as, tx)
  values (ul.t(), v_sys, v_mid, a.attr_id, p_value, a.owner_system_id, v_kept, p_tx);
  return v_kept;
end $$;

-- Decision 219 (first part): match before add and before import. Candidates for a new member among the dimension's
-- members on a date: by a source system's key (score 100), by a label equal once normalised (case, & and "and",
-- punctuation and spacing ignored: 90), by the code's pattern (letters and numbers alike, leading zeros, separators and
-- case ignored: 70). Ranking with AI, accept, reject and skip, and the merge by a lineage link are not built yet.
create function ul.norm_name(p_text text) returns text language sql immutable as $$
  select btrim(regexp_replace(regexp_replace(lower(replace(coalesce(p_text, ''), '&', ' and ')), '[^[:alnum:]]+', ' ', 'g'), '\s+', ' ', 'g')) $$;
create function ul.norm_code(p_code text) returns text language sql immutable as $$
  select regexp_replace(regexp_replace(lower(coalesce(p_code, '')), '[^[:alnum:]]+', '', 'g'), '(^|[^0-9])0+([0-9])', '\1\2', 'g') $$;

create function ul.match_candidates(p_app int, p_dim text, p_code text, p_name text, p_system text default null, p_key text default null,
                                    p_date date default current_date)
returns table (member text, label text, score int, reasons text[]) language sql stable as $$
  with d as (select dim_id from ul.dim where tenant_id = ul.t() and application_id = p_app and code = p_dim),
  hit as (
    select ul.member_by_source((select system_id from ul.external_system where tenant_id = ul.t() and code = p_system), (select dim_id from d), p_key, p_date) mid,
           100 sc, 'source key' why
    where p_system is not null and p_key is not null
    union all
    select ma.member_id, 90, 'same name, normalised' from ul.member_attr ma
    join ul.attr_definition a on a.tenant_id = ma.tenant_id and a.attr_id = ma.attr_id and a.role = 'label' and a.dim_id = (select dim_id from d)
    where ma.tenant_id = ul.t() and ma.tx_to is null and ma.model_id is null and ma.valid @> p_date and p_name is not null
      and ul.norm_name(ma.value #>> '{}') = ul.norm_name(p_name)
    union all
    select m.member_id, 70, 'code pattern' from ul.member m
    where m.tenant_id = ul.t() and m.dim_id = (select dim_id from d) and p_code is not null and ul.norm_code(m.code) = ul.norm_code(p_code)
      and m.code <> p_code)
  select ul.member_code(h.mid), (select ma.value #>> '{}' from ul.member_attr ma join ul.attr_definition a on a.tenant_id = ma.tenant_id and a.attr_id = ma.attr_id
                                 and a.role = 'label' and a.source_system_id is null
                                 where ma.tenant_id = ul.t() and ma.member_id = h.mid and ma.tx_to is null and ma.valid @> p_date order by a.code limit 1),
         max(h.sc), array_agg(distinct h.why order by h.why)
  from hit h where h.mid is not null group by h.mid order by 3 desc, 1 $$;

create function ledger.match_candidates(p_dim text, p_code text default null, p_name text default null, p_system text default null,
                                        p_key text default null, p_date date default null)
returns table (member text, label text, score int, reasons text[]) language plpgsql stable security definer
set search_path = pg_catalog, ul, pg_temp as $$
declare b ul.login_binding := ul.bind_login(); v_sens text;
begin
  select d.sensitivity into v_sens from ul.dim d where d.tenant_id = b.tenant_id and d.application_id = b.application_id and d.code = p_dim;
  if v_sens is null then raise exception 'no dimension %', p_dim using errcode = 'UL404'; end if;
  if not ul.cleared(v_sens) then raise exception 'dimension % is of % data; this caller may not read it', p_dim, v_sens using errcode = 'UL403'; end if;
  return query select * from ul.match_candidates(b.application_id, p_dim, p_code, p_name, p_system, p_key, coalesce(p_date, current_date));
end $$;

-- =====================================================================================================
-- Master data step MD6, decision 227 (first part): certification by owners. The owner of a subtree of a tree gets
-- every change since their last certification of it, from the commit clock: structure (the tree's links added or ended
-- below the subtree's top), properties (attribute values written for its members) and access (responsibility links on
-- them), each with the request that applied it and who approved it ("loaded" where no request did). They attest it or
-- raise a question; either answer is their own act, never an agent's (decision 27), recorded with the diff's hash and
-- the commit it runs to. The period a policy names and reminders are not built yet.
-- =====================================================================================================
create table owner_certification (
  tenant_id uuid not null, cert_id bigint generated always as identity, application_id int not null,
  link_type_id int not null, root_member_id int not null, since_tx bigint not null, to_tx bigint not null,
  diff_hash bytea not null, changes int not null,
  answer text not null check (answer in ('attested', 'question')), note text,
  by_principal uuid not null, tx bigint not null,
  primary key (tenant_id, cert_id),
  foreign key (tenant_id, application_id) references application, foreign key (tenant_id, link_type_id) references link_type,
  foreign key (tenant_id, root_member_id) references member, foreign key (tenant_id, by_principal) references principal,
  foreign key (tenant_id, tx) references commit_log,
  constraint owner_certification_note check (answer = 'attested' or note is not null));
create trigger owner_certification_append_only before update or delete on owner_certification for each row execute function ul.append_only();

create function ul.cert_since(p_lt int, p_root int) returns bigint language sql stable as $$
  select coalesce(max(to_tx), 0) from ul.owner_certification where tenant_id = ul.t() and link_type_id = p_lt and root_member_id = p_root $$;

create function ul.cert_diff(p_app int, p_tree text, p_root text, p_since bigint default null, p_to bigint default null)
returns table (area text, member text, change text, tx bigint, request text, approved_by text) language sql stable as $$
  with lt as (select ul.lt(p_app, p_tree) id),
  root as (select m.member_id from ul.member m join ul.link_type t on t.tenant_id = m.tenant_id and t.link_type_id = (select id from lt)
           and m.dim_id = t.from_dim_id where m.tenant_id = ul.t() and m.code = p_root),
  win as (select coalesce(p_since, ul.cert_since((select id from lt), (select member_id from root))) lo,
                 coalesce(p_to, (select max(tx) from ul.commit_log where tenant_id = ul.t())) hi),
  sub as (select member_id from root
          union select c.descendant_id from ul.closure((select id from lt), current_date) c where c.ancestor_id = (select member_id from root)),
  ch as (
    select 'structure' area, l.from_member_id mid, 'placed under ' || ul.member_code(l.to_member_id) || ' from ' || lower(l.valid) chg, l.tx_from ctx
    from ul.link l, win where l.tenant_id = ul.t() and l.link_type_id = (select id from lt) and l.change_set_id is null
      and l.tx_from > win.lo and l.tx_from <= win.hi and (l.from_member_id in (select member_id from sub) or l.to_member_id in (select member_id from sub))
    union all
    select 'structure', l.from_member_id, 'taken from under ' || ul.member_code(l.to_member_id), l.tx_to
    from ul.link l, win where l.tenant_id = ul.t() and l.link_type_id = (select id from lt) and l.change_set_id is null
      and l.tx_to > win.lo and l.tx_to <= win.hi and (l.from_member_id in (select member_id from sub) or l.to_member_id in (select member_id from sub))
      and not exists (select 1 from ul.link n where n.tenant_id = l.tenant_id and n.link_type_id = l.link_type_id and n.from_member_id = l.from_member_id
                      and n.to_member_id = l.to_member_id and n.tx_from = l.tx_to and n.change_set_id is null)
    union all
    select 'property', ma.member_id, a.code || ' set to ' || coalesce(ma.value #>> '{}', 'nothing') || ' from ' || coalesce(lower(ma.valid)::text, 'the start'), ma.tx_from
    from ul.member_attr ma join ul.attr_definition a on a.tenant_id = ma.tenant_id and a.attr_id = ma.attr_id, win
    where ma.tenant_id = ul.t() and ma.model_id is null and ma.origin = 'typed' and ma.tx_from > win.lo and ma.tx_from <= win.hi
      and ma.member_id in (select member_id from sub)
      -- a value re-written only to end its dates where a new one starts is not a change of its own
      and not exists (select 1 from ul.member_attr o where o.tenant_id = ma.tenant_id and o.member_id = ma.member_id and o.attr_id = ma.attr_id
                       and o.model_id is null and o.tx_to = ma.tx_from and o.value is not distinct from ma.value)
    union all
    select 'access', l.from_member_id, t.code || ' given to ' || coalesce((select display_name from ul.principal p where p.tenant_id = l.tenant_id and p.principal_id = l.to_principal_id), '?'),
           l.tx_from
    from ul.link l join ul.link_type t on t.tenant_id = l.tenant_id and t.link_type_id = l.link_type_id and t.semantic = 'responsibility', win
    where l.tenant_id = ul.t() and l.change_set_id is null and l.tx_from > win.lo and l.tx_from <= win.hi and l.from_member_id in (select member_id from sub))
  select ch.area, ul.member_code(ch.mid), ch.chg, ch.ctx,
         (select c.title from ul.change_set c where c.tenant_id = ul.t() and c.applied_tx = ch.ctx limit 1),
         coalesce((select p.display_name from ul.change_set c join ul.principal p on p.tenant_id = c.tenant_id and p.principal_id = c.approved_by
                   where c.tenant_id = ul.t() and c.applied_tx = ch.ctx limit 1), 'loaded')
  from ch order by ch.ctx, 1, 2, 3 $$;

create function ul.certify(p_app int, p_tree text, p_root text, p_who uuid, p_answer text, p_note text default null) returns bigint language plpgsql as $$
declare v_lt int := ul.lt(p_app, p_tree); v_root int; v_since bigint; v_to bigint; v_hash bytea; v_n int; t bigint; v_id bigint;
begin
  if (select kind from ul.principal where tenant_id = ul.t() and principal_id = p_who) = 'agent' then
    raise exception 'an AI agent cannot certify: the attestation is the owner''s own act (decision 27)' using errcode = 'UL403'; end if;
  select m.member_id into v_root from ul.member m join ul.link_type lt on lt.tenant_id = m.tenant_id and lt.link_type_id = v_lt and m.dim_id = lt.from_dim_id
  where m.tenant_id = ul.t() and m.code = p_root;
  if v_root is null then raise exception 'no member % in tree %', p_root, p_tree using errcode = 'UL422'; end if;
  if not exists (select 1 from ul.links_at(current_date) l join ul.link_type rt on rt.tenant_id = ul.t() and rt.link_type_id = l.link_type_id
                 and rt.semantic = 'responsibility'
                 where l.to_principal_id = p_who
                   and (l.from_member_id = v_root or l.from_member_id in (select c.ancestor_id from ul.closure(v_lt, current_date) c where c.descendant_id = v_root))) then
    raise exception '% is certified by its owner: this person owns neither it nor a member above it', p_root using errcode = 'UL403'; end if;
  v_since := ul.cert_since(v_lt, v_root);
  v_to := (select max(tx) from ul.commit_log where tenant_id = ul.t());
  select sha256(convert_to(coalesce(jsonb_agg(to_jsonb(d) order by d.tx, d.area, d.member, d.change)::text, '[]'), 'utf8')), count(*)
    into v_hash, v_n from ul.cert_diff(p_app, p_tree, p_root, v_since, v_to) d;
  t := ul.begin_commit(p_who, 'config', sha256(convert_to('certify ' || p_tree || ' ' || p_root || ' ' || v_to, 'utf8')));
  insert into ul.owner_certification (tenant_id, application_id, link_type_id, root_member_id, since_tx, to_tx, diff_hash, changes, answer, note, by_principal, tx)
  values (ul.t(), p_app, v_lt, v_root, v_since, v_to, v_hash, v_n, p_answer, p_note, p_who, t) returning cert_id into v_id;
  return v_id;
end $$;

create function ledger.cert_diff(p_tree text, p_root text)
returns table (area text, member text, change text, tx bigint, request text, approved_by text) language plpgsql stable security definer
set search_path = pg_catalog, ul, pg_temp as $$
declare b ul.login_binding := ul.bind_login();
begin
  return query select * from ul.cert_diff(b.application_id, p_tree, p_root);
end $$;
create function ledger.certify(p_tree text, p_root text, p_answer text, p_note text default null) returns bigint language plpgsql security definer
set search_path = pg_catalog, ul, pg_temp as $$
declare b ul.login_binding := ul.bind_login();
begin
  return ul.certify(b.application_id, p_tree, p_root, b.principal_id, p_answer, p_note);
end $$;

-- =====================================================================================================
-- Master data step MD6, decision 228 (first part): a consumer registry and outbound changes. A `consumer` definition
-- {"system": code, "dimension": code, "tree": code} says which system reads a dimension through a tree; a change set's
-- consumers are those whose dimension or tree it touches (ul.cs_consumers, for the preview). Each consumer gets the
-- changes since its own watermark (the commit its last run reached, or its registration) with an action code: add (a
-- member placed in the tree with no place before), move (placed under another parent), retire, change (a typed
-- property); every run is recorded with what it sent and advances the watermark. A flattened extract gives one column
-- per level (ul.flat_extract). Extract files and delivery to the system are not built yet.
-- =====================================================================================================
alter table definition drop constraint definition_kind_check;
alter table definition add constraint definition_kind_check check (kind in (
    'rule','rule_set','check','member_set','form','report','book','variance','data_contract','export',
    'approval_policy','ai_policy','ai_prompt','journal_template','materiality','allocation','spread_profile',
    'workflow','close_task_template','notification_rule','smart_list','consolidation_settings','test',
    'promotion_package','json_schema','control','extension_pack','consolidation_journal',
    'model_contract','rolling_forecast','transform','grid','freeze_window','consumer'));

create table consumer_run (
  tenant_id uuid not null, run_id bigint generated always as identity, application_id int not null, consumer text not null,
  from_tx bigint not null, to_tx bigint not null, sent jsonb not null, rows int not null, by_principal uuid not null, tx bigint not null,
  primary key (tenant_id, run_id),
  foreign key (tenant_id, application_id) references application, foreign key (tenant_id, by_principal) references principal,
  foreign key (tenant_id, tx) references commit_log);
create trigger consumer_run_append_only before update or delete on consumer_run for each row execute function ul.append_only();

create function ul.consumer_def(p_app int, p_consumer text) returns ul.definition language sql stable as $$
  select * from ul.definition where tenant_id = ul.t() and application_id = p_app and kind = 'consumer' and code = p_consumer
    and status = 'active' and tx_to is null $$;

create function ul.consumer_watermark(p_app int, p_consumer text) returns bigint language sql stable as $$
  select coalesce((select max(to_tx) from ul.consumer_run where tenant_id = ul.t() and application_id = p_app and consumer = p_consumer),
                  (select (ul.consumer_def(p_app, p_consumer)).tx_from)) $$;

create function ul.consumer_changes(p_app int, p_consumer text, p_since bigint default null, p_to bigint default null)
returns table (action text, member text, parent text, detail text, tx bigint) language sql stable as $$
  with d as (select (ul.consumer_def(p_app, p_consumer)).body b),
  ids as (select (select dim_id from ul.dim where tenant_id = ul.t() and application_id = p_app and code = (select b->>'dimension' from d)) dim,
                 ul.lt(p_app, (select b->>'tree' from d)) lt),
  win as (select coalesce(p_since, ul.consumer_watermark(p_app, p_consumer)) lo,
                 coalesce(p_to, (select max(tx) from ul.commit_log where tenant_id = ul.t())) hi),
  placed as (select n.from_member_id mid, n.to_member_id par, n.tx_from ntx,
                    exists (select 1 from ul.link o where o.tenant_id = n.tenant_id and o.link_type_id = n.link_type_id and o.from_member_id = n.from_member_id
                            and o.change_set_id is null and o.tx_from < n.tx_from) had_place,
                    exists (select 1 from ul.link o where o.tenant_id = n.tenant_id and o.link_type_id = n.link_type_id and o.from_member_id = n.from_member_id
                            and o.change_set_id is null and o.tx_to = n.tx_from and o.to_member_id = n.to_member_id) same_parent
             from ul.link n, win where n.tenant_id = ul.t() and n.link_type_id = (select lt from ids) and n.change_set_id is null
               and n.tx_from > win.lo and n.tx_from <= win.hi)
  select x.action, ul.member_code(x.mid), ul.member_code(x.par), x.detail, x.ctx from (
    select case when had_place then 'move' else 'add' end action, mid, par, null::text detail, ntx ctx from placed where not same_parent
    union all
    select 'retire', s.member_id, null, 'from ' || lower(s.valid), s.tx_from from ul.member_state s, win
    where s.tenant_id = ul.t() and s.state = 'retired' and s.tx_from > win.lo and s.tx_from <= win.hi
      and s.member_id in (select member_id from ul.member where tenant_id = ul.t() and dim_id = (select dim from ids))
      and not exists (select 1 from ul.member_state o where o.tenant_id = s.tenant_id and o.member_id = s.member_id and o.tx_to = s.tx_from and o.state = 'retired')
    union all
    select 'change', ma.member_id, null, a.code || ' = ' || coalesce(ma.value #>> '{}', 'nothing'), ma.tx_from
    from ul.member_attr ma join ul.attr_definition a on a.tenant_id = ma.tenant_id and a.attr_id = ma.attr_id and a.dim_id = (select dim from ids), win
    where ma.tenant_id = ul.t() and ma.model_id is null and ma.origin = 'typed' and ma.tx_from > win.lo and ma.tx_from <= win.hi
      and not exists (select 1 from ul.member_attr o where o.tenant_id = ma.tenant_id and o.member_id = ma.member_id and o.attr_id = ma.attr_id
                      and o.model_id is null and o.tx_to = ma.tx_from and o.value is not distinct from ma.value)) x
  order by x.ctx, 1, 2 $$;

create function ul.consumer_run(p_app int, p_consumer text, p_who uuid) returns jsonb language plpgsql as $$
declare v_lo bigint; v_hi bigint; v_sent jsonb; n int; t bigint;
begin
  if (ul.consumer_def(p_app, p_consumer)).code is null then raise exception 'no consumer %', p_consumer using errcode = 'UL422'; end if;
  v_lo := ul.consumer_watermark(p_app, p_consumer);
  v_hi := (select max(tx) from ul.commit_log where tenant_id = ul.t());
  select coalesce(jsonb_agg(to_jsonb(c) order by c.tx, c.action, c.member), '[]'), count(*) into v_sent, n from ul.consumer_changes(p_app, p_consumer, v_lo, v_hi) c;
  t := ul.begin_commit(p_who, 'export', sha256(convert_to('consumer ' || p_consumer || ' ' || v_hi, 'utf8')));
  insert into ul.consumer_run (tenant_id, application_id, consumer, from_tx, to_tx, sent, rows, by_principal, tx)
  values (ul.t(), p_app, p_consumer, v_lo, t, v_sent, n, p_who, t);
  return jsonb_build_object('consumer', p_consumer, 'from_tx', v_lo, 'to_tx', t, 'rows', n, 'sent', v_sent);
end $$;

-- the consumers a change set reaches: those reading a dimension it touches or the tree it changes
create function ul.cs_consumers(p_cs uuid) returns table (consumer text, system text) language sql stable as $$
  with c as (select * from ul.change_set where tenant_id = ul.t() and change_set_id = p_cs),
  dims as (select m.dim_id from ul.cs_touched(p_cs) x join ul.member m on m.tenant_id = ul.t() and m.member_id = x.member_id
           union select dd.dim_id from ul.change_item i join c on true join ul.dim dd on dd.tenant_id = i.tenant_id and dd.application_id = c.application_id
             and dd.code = i.object_key->>'dim' where i.tenant_id = ul.t() and i.change_set_id = p_cs),
  lts as (select distinct l.link_type_id from ul.link l where l.tenant_id = ul.t() and l.change_set_id = p_cs)
  select d.code, d.body->>'system' from ul.definition d, c
  where d.tenant_id = ul.t() and d.application_id = c.application_id and d.kind = 'consumer' and d.status = 'active' and d.tx_to is null
    and ((select dim_id from ul.dim where tenant_id = ul.t() and application_id = c.application_id and code = d.body->>'dimension') in (select dim_id from dims)
         or ul.lt(c.application_id, d.body->>'tree') in (select link_type_id from lts))
  order by 1 $$;

-- a flattened extract: each member of a tree with its ancestors from the top, one column per level
create function ul.flat_extract(p_app int, p_tree text, p_date date default current_date)
returns table (member text, levels text[]) language sql stable as $$
  select e.member, e.path from ul.structure_export(p_app, p_tree, p_date) e order by e.path $$;

create function ledger.cs_consumers(p_cs uuid) returns table (consumer text, system text) language plpgsql stable security definer
set search_path = pg_catalog, ul, pg_temp as $$
begin
  perform ul.cs_of_login(p_cs);
  return query select * from ul.cs_consumers(p_cs);
end $$;
create function ledger.consumer_run(p_consumer text) returns jsonb language plpgsql security definer
set search_path = pg_catalog, ul, pg_temp as $$
declare b ul.login_binding := ul.bind_login();
begin
  return ul.consumer_run(b.application_id, p_consumer, b.principal_id);
end $$;

-- =====================================================================================================
-- Master data step MD6, decision 224 (first part): master data reconciled with the numbers. For the qualifier
-- dimensions a claim names in a slot, on a date: members with no claim in the 18 months of periods before it (fix:
-- retire), members with claims in a period that ends while they are retired (fix: reactivate or move the data), and
-- members with claims that sit in no tree of their dimension, which totals read under Unassigned (decision 179; fix:
-- place them). Each finding carries its fix as an operation (215) a person can stage. Unknown codes a load met, feed
-- drift, governance measures and the nightly job are not built yet.
-- =====================================================================================================
create function ul.md_reconcile(p_app int, p_date date default current_date)
returns table (finding text, dimension text, member text, detail text, fix jsonb) language plpgsql stable as $$
declare d record; v_lo date := (p_date - interval '18 months')::date;
begin
  for d in select dm.dim_id, dm.code, dm.slot from ul.dim dm where dm.tenant_id = ul.t() and dm.application_id = p_app and dm.slot is not null order by dm.code loop
    return query execute format($q$
      with used as (select c.d%1$s mid, max(p.ends) last_end
                    from ul.claim c join ul.period p on p.tenant_id = c.tenant_id and p.period_id = c.period_id
                    where c.tenant_id = ul.t() and c.application_id = $1 and c.d%1$s is not null and c.workspace_id is null and p.ends <= $3
                    group by c.d%1$s),
      leafs as (select m.member_id, m.code from ul.member m where m.tenant_id = ul.t() and m.dim_id = $2
                  and not exists (select 1 from ul.links_at($3) l join ul.link_type lt on lt.tenant_id = ul.t() and lt.link_type_id = l.link_type_id
                                  and lt.semantic = 'hierarchy' and lt.from_dim_id = $2 where l.to_member_id = m.member_id)
                  and coalesce(ul.state_at(m.member_id, $3), 'active') = 'active')
      select 'no_data_18_months', $5, l.code,
             coalesce('last data in a period ending ' || u.last_end, 'no data ever'),
             jsonb_build_object('selector', 'member(' || l.code || ')', 'action', jsonb_build_object('retire', true))
      from leafs l left join used u on u.mid = l.member_id where u.last_end is null or u.last_end < $4
      union all
      select 'data_on_a_retired_member', $5, ul.member_code(c.d%1$s), 'claims in ' || min(p.label) || ' while retired',
             jsonb_build_object('selector', 'member(' || ul.member_code(c.d%1$s) || ')', 'action', 'reactivate it or move its data')
      from ul.claim c join ul.period p on p.tenant_id = c.tenant_id and p.period_id = c.period_id
      where c.tenant_id = ul.t() and c.application_id = $1 and c.d%1$s is not null and c.workspace_id is null and p.ends <= $3
        and ul.state_at(c.d%1$s, p.ends) = 'retired'
      group by c.d%1$s
      union all
      select 'data_under_unassigned', $5, m.code, 'claims on a member in no tree of its dimension',
             jsonb_build_object('selector', 'member(' || m.code || ')', 'action', jsonb_build_object('move_under', jsonb_build_object('parent', null, 'tree', null)))
      from ul.member m
      where m.tenant_id = ul.t() and m.dim_id = $2
        and exists (select 1 from ul.claim c where c.tenant_id = ul.t() and c.application_id = $1 and c.d%1$s = m.member_id and c.workspace_id is null)
        and exists (select 1 from ul.link_type lt where lt.tenant_id = ul.t() and lt.application_id = $1 and lt.semantic = 'hierarchy' and lt.from_dim_id = $2)
        and not exists (select 1 from ul.links_at($3) l join ul.link_type lt on lt.tenant_id = ul.t() and lt.link_type_id = l.link_type_id
                        and lt.semantic = 'hierarchy' and lt.from_dim_id = $2 where l.from_member_id = m.member_id or l.to_member_id = m.member_id)
      $q$, d.slot) using p_app, d.dim_id, p_date, v_lo, d.code;
  end loop;
end $$;

create function ledger.md_reconcile(p_date date default null)
returns table (finding text, dimension text, member text, detail text, fix jsonb) language plpgsql stable security definer
set search_path = pg_catalog, ul, pg_temp as $$
declare b ul.login_binding := ul.bind_login();
begin
  return query select * from ul.md_reconcile(b.application_id, coalesce(p_date, current_date)) r
               where ul.cleared((select sensitivity from ul.dim where tenant_id = b.tenant_id and application_id = b.application_id and code = r.dimension));
end $$;

-- =====================================================================================================
-- Decision 208 (the preview's part): before and after by basis. For each tree a change set moves whose dimension a claim
-- names in a slot, at the top two levels of the tree on the set's date: the net result (revenue and expense claims, per
-- unit, never across units) of each basis, read through today's structure (before) and through the set (after), with the
-- change. The bases: actuals of the last fiscal year that ended before the set's date (restated through the set), and the
-- plan and the forecast of the fiscal year of its date (main scenarios; the latest forecast). A node with no claims has no
-- value, not zero, and then no change.
-- =====================================================================================================
create function ul.cs_basis(p_cs uuid)
returns table (tree text, node text, depth int, basis text, scenario text, fiscal_year int, unit text, before bigint, after bigint, change bigint)
language plpgsql stable as $$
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
end $$;

-- =====================================================================================================
-- Phase G1 of the grid specification (Pentatope's "Yes, start G1", 2026-12-31): open the application, not a grid.
-- Decisions 233 to 236. Explore reads any dimension of the application on one grid: every dimension starts in the
-- point of view at its top, any of them can be put on rows or columns, every model's measures read together, each from
-- one source, and a measure shows "not applicable" at the members of a dimension it doesn't carry.
-- =====================================================================================================

-- Decision 233: the tree Explore reads a dimension through: the one the application's models name for it (most
-- named first), else its management or statement tree, else its only one; null for a flat dimension.
create function ul.explore_tree(p_app int, p_dim int) returns int language sql stable as $$
  select coalesce(
    (select md.link_type_id from ul.model_dimension md join ul.model m on m.tenant_id = md.tenant_id and m.model_id = md.model_id
     where md.tenant_id = ul.t() and m.application_id = p_app and md.dim_id = p_dim and md.tx_to is null and md.link_type_id is not null
     group by md.link_type_id order by count(*) desc, md.link_type_id limit 1),
    ul.bound_tree(p_app, p_dim),
    (select lt.link_type_id from ul.link_type lt where lt.tenant_id = ul.t() and lt.semantic = 'hierarchy' and lt.from_dim_id = p_dim
       and lt.to_dim_id = p_dim and (lt.application_id is null or lt.application_id = p_app)
     order by coalesce(lt.purpose, '') = 'statutory', lt.link_type_id limit 1)) $$;

-- Decision 233: the dimensions a number is booked by (the owner, the measure, the counterparty when it has members, and
-- every custom dimension with a slot), in the application's fixed order, with the claim column each is read from.
-- Period, Scenario and Model are added by the readers.
create function ul.explore_dims(p_app int)
returns table (dim text, dim_id int, role text, col text, ord int, sensitivity text) language sql stable as $$
  select d.code, d.dim_id, d.role,
         case d.role when 'entity' then 'entity_id' when 'account' then 'account_id' when 'counterparty' then 'counterparty_id' else 'd' || d.slot end,
         case d.role when 'account' then 1 when 'entity' then 2 when 'counterparty' then 40 else 10 + d.slot end, d.sensitivity
  from ul.dim d where d.tenant_id = ul.t() and d.application_id = p_app
    and (d.role in ('entity', 'account') or (d.role = 'custom' and d.slot is not null)
         or (d.role = 'counterparty' and exists (select 1 from ul.member m where m.tenant_id = d.tenant_id and m.dim_id = d.dim_id)))
  order by 5 $$;

-- Decision 234: a measure's shape. The (model, measure, dimension) triples where the measure does not carry the
-- dimension: declared as not allowed (decision 188's requirement, any model), or dropped by the contract a model
-- receives the measure through (grain all -> none drops every dimension but the owner; D -> none and D -> E via a link
-- drop D). model_id null: in every model.
create function ul.explore_shape(p_app int, p_tx bigint)
returns table (model_id int, account_id int, dim text) language sql stable as $$
  select null::int, q.measure_id, d.code from ul.measure_qualifier q join ul.dim d on d.tenant_id = q.tenant_id and d.dim_id = q.dim_id
  where q.tenant_id = ul.t() and d.application_id = p_app and q.requirement = 'not_allowed'
    and q.tx_from <= coalesce(p_tx, q.tx_from) and (q.tx_to is null or q.tx_to > coalesce(p_tx, q.tx_to - 1))
  union
  select tm.model_id, a.member_id, x.dim
  from ul.calc_definitions(p_app, p_tx) cd
  cross join lateral jsonb_array_elements(cd.body->'compiled'->'moves') mv
  join ul.model tm on tm.tenant_id = ul.t() and tm.application_id = p_app and tm.code = cd.body->'compiled'->>'target_model'
  join ul.member a on a.tenant_id = ul.t() and a.code = mv->>'target'
  join ul.dim ad on ad.tenant_id = a.tenant_id and ad.dim_id = a.dim_id and ad.application_id = p_app and ad.role = 'account'
  cross join lateral (
    select e.dim from jsonb_array_elements(cd.body->'compiled'->'grains') g
    cross join lateral (select xd.dim from ul.explore_dims(p_app) xd
                        where xd.role in ('custom', 'counterparty')
                          and (g->>'source_dim' = 'all' or g->>'source_dim' = xd.dim)) e) x
  where cd.kind = 'model_contract' $$;

-- Decision 233: the model a measure is read from when the point of view names no model (one source per number): the
-- model that receives it through a contract, else the one whose rule calculates it, else the one it is typed into.
create function ul.explore_home(p_app int, p_tx bigint)
returns table (account_id int, model_id int, role text) language sql stable as $$
  select distinct on (ma.account_id) ma.account_id, ma.model_id, ma.role
  from ul.model_account ma join ul.model m on m.tenant_id = ma.tenant_id and m.model_id = ma.model_id and m.application_id = p_app
  where ma.tenant_id = ul.t() and ma.tx_from <= coalesce(p_tx, ma.tx_from) and (ma.tx_to is null or ma.tx_to > coalesce(p_tx, ma.tx_to - 1))
  order by ma.account_id, case ma.role when 'receives' then 0 when 'calc' then 1 when 'input' then 2 else 3 end, ma.model_id $$;

-- Decision 233: the members of one Explore dimension as a tree, in tree order, with the visible ones flagged: the top
-- (the tree's only root, or "*" over several roots or a flat list), and the children of every member that is open
-- (p_open: an array of codes, or "all"). Each node carries every member under it, itself included, and the weight each
-- adds into it (an account's sign in its parent; 1 elsewhere), which is the bridge a read joins its facts to.
create function ul.explore_members(p_app int, p_dim text, p_open jsonb, p_date date, p_tx bigint)
returns table (code text, parent text, depth int, ord int, is_leaf bool, has_children bool, expanded bool, is_top bool, visible bool,
               under int[], weights numeric[]) language plpgsql stable as $$
declare v_dim int; v_lt int; v_all bool := jsonb_typeof(p_open) = 'string' and p_open #>> '{}' = 'all';
begin
  select d.dim_id into v_dim from ul.dim d where d.tenant_id = ul.t() and d.application_id = p_app and d.code = p_dim;
  if v_dim is null then raise exception 'no dimension % in this application', p_dim using errcode = 'UL422'; end if;
  v_lt := ul.explore_tree(p_app, v_dim);
  return query
  with recursive e as (select l.from_member_id child, l.to_member_id par, l.weight w, coalesce(k.sort, 0) sort
                       from ul.links_at_sets(p_date, p_tx, '{}') l left join ul.link k on k.tenant_id = ul.t() and k.link_id = l.link_id
                       where v_lt is not null and l.link_type_id = v_lt),
  mem as (select m.member_id, m.code from ul.member m where m.tenant_id = ul.t() and m.dim_id = v_dim),
  roots as (select mem.member_id, mem.code from mem where not exists (select 1 from e where e.child = mem.member_id)),
  top as (select case when (select count(*) from roots) = 1 then (select r.member_id from roots r) else -1 end id),
  w(id, par, depth, path, vis) as (
    select top.id, null::int, 0, array[]::text[], true from top
    union all
    select x.child, w.id, w.depth + 1, w.path || (lpad((x.sort + 40000)::text, 6, '0') || coalesce(ul.member_code(x.child), '')),
           w.vis and (v_all or w.depth = 0 and p_open is null or coalesce(p_open, '[]') ? coalesce(ul.member_code(w.id), '*'))
    from w join (select e.child, e.par, e.sort from e union all select r.member_id, -1, 0 from roots r) x on x.par = w.id
    where w.depth < 64 and (w.id <> -1 or (select count(*) from roots) <> 1)),
  cl(anc, des, wt) as (
    select w.id, w.id, 1::numeric from w where w.vis
    union all
    select cl.anc, x.child, cl.wt * x.w from cl join (select e.child, e.par, e.w from e union all select r.member_id, -1, 1::numeric from roots r) x
      on x.par = cl.des where cl.anc <> x.child)
  select coalesce(ul.member_code(w.id), '*'), case when w.par is null then null else coalesce(ul.member_code(w.par), '*') end, w.depth,
         (row_number() over (order by w.path))::int,
         not exists (select 1 from w c where c.par = w.id), exists (select 1 from w c where c.par = w.id),
         exists (select 1 from w c where c.par = w.id) and (v_all or (w.depth = 0 and p_open is null) or coalesce(p_open, '[]') ? coalesce(ul.member_code(w.id), '*')),
         w.par is null, w.vis,
         (select array_agg(cl.des order by cl.des) from cl where cl.anc = w.id and cl.des <> -1),
         (select array_agg(cl.wt order by cl.des) from cl where cl.anc = w.id and cl.des <> -1)
  from w;
end $$;

-- Decision 233: what Explore opens on when the view names nothing: the scenario with the newest plan claims (else the
-- first planning scenario), and the fiscal year that holds that scenario's latest claim (else the calendar's first).
create function ul.explore_defaults(p_app int) returns jsonb language sql stable as $$
  with sc as (select s.scenario_id, s.code, s.scenario_class from ul.scenario s
              where s.tenant_id = ul.t() and s.application_id = p_app and s.purpose = 'main'),
  last as (select c.scenario_id, max(c.tx) tx, max(c.period_id) filter (where true) pid from ul.claim c
           where c.tenant_id = ul.t() and c.application_id = p_app group by 1),
  pick as (select sc.* from sc left join last l on l.scenario_id = sc.scenario_id
           order by (l.tx is null), (sc.scenario_class = 'actual'), l.tx desc, sc.scenario_id limit 1),
  fy as (select coalesce((select p.fiscal_year from ul.period p join last l on l.pid = p.period_id and p.tenant_id = ul.t()
                          where l.scenario_id = (select scenario_id from pick)),
                         (select min(p.fiscal_year) from ul.period p where p.tenant_id = ul.t())) y)
  select jsonb_build_object('scenario', (select code from pick),
    'from', (select p.label from ul.period p where p.tenant_id = ul.t() and p.grain = 'period' and p.fiscal_year = (select y from fy) order by p.starts limit 1),
    'to', (select p.label from ul.period p where p.tenant_id = ul.t() and p.grain = 'period' and p.fiscal_year = (select y from fy) order by p.starts desc limit 1)) $$;

-- Decision 233: what a screen needs to open the application with no grid chosen: every dimension (its role, how it reads,
-- its top and its members in tree order, up to 2000), the scenarios, models and fiscal years, and the view it opens on.
create function ledger.explore_catalogue() returns jsonb language plpgsql security definer
set search_path = pg_catalog, ul, pg_temp set jit = off as $$
declare b ul.login_binding := ul.bind_login(); v_def jsonb := ul.explore_defaults(b.application_id); v_dims jsonb := '[]'; r record; v_m jsonb;
begin
  for r in select * from ul.explore_dims(b.application_id) loop
    select jsonb_agg(jsonb_build_object('code', x.code, 'parent', x.parent, 'depth', x.depth, 'leaf', x.is_leaf) order by x.ord) into v_m
    from (select * from ul.explore_members(b.application_id, r.dim, '"all"', current_date, null) limit 2000) x;
    v_dims := v_dims || jsonb_build_array(jsonb_build_object('dim', r.dim, 'role', r.role, 'kind', 'members', 'sensitivity', r.sensitivity,
      'top', v_m->0->>'code', 'members', coalesce(v_m, '[]')));
  end loop;
  v_dims := v_dims || jsonb_build_array(
    jsonb_build_object('dim', 'Period', 'role', 'period', 'kind', 'period',
      'members', (select jsonb_agg(jsonb_build_object('code', p.label, 'grain', p.grain, 'year', p.fiscal_year) order by p.fiscal_year, p.starts, p.ends desc)
                  from ul.period p join ul.application a on a.tenant_id = p.tenant_id and a.calendar_id = p.calendar_id
                  where a.tenant_id = b.tenant_id and a.application_id = b.application_id and p.grain in ('period', 'quarter', 'year'))),
    jsonb_build_object('dim', 'Scenario', 'role', 'scenario', 'kind', 'scenario',
      'members', (select jsonb_agg(jsonb_build_object('code', s.code, 'class', s.scenario_class) order by s.scenario_id) from ul.scenario s
                  where s.tenant_id = b.tenant_id and s.application_id = b.application_id and s.purpose = 'main')),
    jsonb_build_object('dim', 'Model', 'role', 'model', 'kind', 'model', 'top', '*',
      'members', jsonb_build_array(jsonb_build_object('code', '*', 'depth', 0)) || coalesce((select jsonb_agg(jsonb_build_object('code', m.code, 'parent', '*', 'depth', 1, 'kind', m.kind) order by m.model_id)
                  from ul.model m where m.tenant_id = b.tenant_id and m.application_id = b.application_id
                    and exists (select 1 from ul.model_account ma where ma.tenant_id = m.tenant_id and ma.model_id = m.model_id and ma.tx_to is null)), '[]')));
  return jsonb_build_object('application', (select jsonb_build_object('code', a.code, 'name', a.name) from ul.application a
                                            where a.tenant_id = b.tenant_id and a.application_id = b.application_id),
    'dims', v_dims, 'defaults', v_def,
    'view', jsonb_build_object('rows', jsonb_build_array('Account'), 'columns', jsonb_build_array('Period'),
                               'pov', jsonb_build_object('Scenario', v_def->>'scenario'), 'from', v_def->>'from', 'to', v_def->>'to',
                               'expanded', jsonb_build_object('Account', 'all', 'Period', 'all')));
end $$;

-- Decisions 233 to 236: one read of the whole application. p_view: {"rows": [dims], "columns": [dims], "pov": {dim:
-- member}, "expanded": {dim: [codes] or "all"}, "from", "to" (months), "cut" (a commit), "page", "page_size",
-- "suppress": "missing" (default) or "none"}. Every dimension not on rows or columns is in the point of view, at its
-- top unless pov names a member (Scenario always names one: the default's). Model in the point of view at "*" reads
-- each measure from its one source (ul.explore_home); naming a model reads that model's own numbers.
-- Decision 235, one pass: the facts of the slice are read once (claims at the read's commit, and the calculation cached
-- at the newest calculation at or below it), folded over time by each measure's time balance (decision 134) into the
-- visible period nodes, then joined once to a bridge per dimension (each visible member to every member under it, with
-- its weight) and grouped, so the cost follows the facts and the depth of the open trees, not how many parents are open.
-- Decision 234: a cell whose measure doesn't carry a dimension at which the cell stands below that dimension's top is
-- "n/a" (shown ·), never 0 and never a repeat of the total, and left out of nothing (the total sits at the top).
-- Decision 236: numbers calculated by rules and contracts are read from the calculation of the newest commit; when
-- commits after it changed the scenario's inputs (or the rules changed), the page says calculating, the calculation
-- service catches up (engine/ulp/calcd.py), and the next read shows it.
create function ledger.explore(p_view jsonb default '{}') returns jsonb language plpgsql security definer
set search_path = pg_catalog, ul, pg_temp set jit = off as $$
declare b ul.login_binding := ul.bind_login(); t0 timestamptz := clock_timestamp();
  v_caller text := coalesce(nullif(current_setting('ul.clearance', true), ''), 'internal'); v_rank int;
  v_def jsonb; v_rows text[]; v_cols text[]; v_axes text[]; d text; rec record; i int;
  v_cut bigint; v_from text; v_to text; v_date date; v_pov jsonb := coalesce(p_view->'pov', '{}'); v_open jsonb := coalesce(p_view->'expanded', '{}');
  v_scens int[]; v_model int; v_hash bytea; v_view text; v_ctx bigint; v_last bigint; v_calc bool := false; v_hasdefs bool;
  v_days int[]; v_sql text; v_keyr text; v_keyc text; v_join text := ''; v_hide text[] := '{}'; v_n int; v_page int; v_sz int;
  v_sup text := coalesce(p_view->>'suppress', 'missing'); v_scope text := coalesce(current_setting('ul.entity_scope', true), 'all'); out jsonb; v_capped bool := false; v_nrows int; v_ncols int;
begin
  v_rank := ul.sensitivity_rank(v_caller);
  v_def := ul.explore_defaults(b.application_id);
  create temp table if not exists _xd (dim text, dim_id int, role text, col text, ord int, sens text) on commit drop;
  truncate _xd;
  insert into _xd select * from ul.explore_dims(b.application_id);
  insert into _xd values ('Period', null, 'period', 'period_id', 90, 'none'), ('Scenario', null, 'scenario', 'scenario_id', 91, 'none'),
                         ('Model', null, 'model', 'model_id', 92, 'none');
  v_rows := coalesce(array(select jsonb_array_elements_text(p_view->'rows')), array['Account']);
  v_cols := coalesce(array(select jsonb_array_elements_text(p_view->'columns')), array['Period']);
  if p_view->'rows' is null then v_rows := array['Account']; end if;
  if p_view->'columns' is null then v_cols := array['Period']; end if;
  v_axes := v_rows || v_cols;
  if exists (select 1 from unnest(v_axes) x where not exists (select 1 from _xd where _xd.dim = x)) then
    raise exception 'no dimension % in this application (dimensions: %)', (select x from unnest(v_axes) x where not exists (select 1 from _xd where _xd.dim = x) limit 1),
      (select string_agg(dim, ', ' order by ord) from _xd) using errcode = 'UL422'; end if;
  if (select count(distinct x) from unnest(v_axes) x) <> cardinality(v_axes) then
    raise exception 'a dimension is on rows or on columns, once' using errcode = 'UL422'; end if;
  if exists (select 1 from jsonb_object_keys(v_pov) k where not exists (select 1 from _xd where _xd.dim = k)) then
    raise exception 'no dimension % in this application', (select k from jsonb_object_keys(v_pov) k where not exists (select 1 from _xd where _xd.dim = k) limit 1)
      using errcode = 'UL422'; end if;
  v_from := coalesce(p_view->>'from', v_def->>'from'); v_to := coalesce(p_view->>'to', v_def->>'to', v_from);
  select ends into v_date from ul.period where tenant_id = b.tenant_id and grain = 'period' and label = v_to;
  if v_date is null or not exists (select 1 from ul.period where tenant_id = b.tenant_id and grain = 'period' and label = v_from) then
    raise exception 'from and to are months of the calendar (got % to %)', v_from, v_to using errcode = 'UL422'; end if;
  v_cut := coalesce((p_view->>'cut')::bigint, (select max(l.tx) from ul.commit_log l where l.tenant_id = b.tenant_id), 0);
  -- the months of the span, in order, and the quarters and years over them
  create temp table if not exists _xper (period_id int, label text, pos int, days int) on commit drop;
  truncate _xper;
  insert into _xper select p.period_id, p.label, (row_number() over (order by p.starts))::int, (p.ends - p.starts + 1)
  from ul.period p join ul.application a on a.tenant_id = p.tenant_id and a.calendar_id = p.calendar_id
  where a.tenant_id = b.tenant_id and a.application_id = b.application_id and p.grain = 'period'
    and p.starts >= (select starts from ul.period where tenant_id = b.tenant_id and grain = 'period' and label = v_from)
    and p.ends <= v_date;
  if not exists (select 1 from _xper) then raise exception 'from % is after to %', v_from, v_to using errcode = 'UL422'; end if;
  v_days := array(select days from _xper order by pos);
  -- the nodes: for every dimension, the top and the visible members of an axis, or the member the point of view names
  create temp table if not exists _xn (dim text, code text, parent text, depth int, ord int, is_leaf bool, has_children bool, expanded bool,
                                       is_top bool, visible bool, a int, b int) on commit drop;
  create temp table if not exists _xb (dim text, code text, mid int, w numeric) on commit drop;
  truncate _xn; truncate _xb;
  create temp table if not exists _xm (code text, parent text, depth int, ord int, is_leaf bool, has_children bool, expanded bool, is_top bool, visible bool,
                                       under int[], weights numeric[]) on commit drop;
  for rec in select * from _xd where role not in ('period', 'scenario', 'model') order by ord loop
    if rec.dim = any (v_axes) then
      truncate _xm;
      insert into _xm select * from ul.explore_members(b.application_id, rec.dim, coalesce(v_open->rec.dim, case when rec.role = 'account' then '"all"'::jsonb end), v_date, v_cut) m
        where m.visible;
      insert into _xn select rec.dim, m.code, m.parent, m.depth, m.ord, m.is_leaf, m.has_children, m.expanded, m.is_top, m.visible, null, null from _xm m;
      insert into _xb select rec.dim, m.code, u.mid, u.w from _xm m cross join lateral unnest(m.under, m.weights) u(mid, w);
      insert into _xb select rec.dim, n.code, -1, 1 from _xn n where n.dim = rec.dim and n.is_top;
    else
      -- in the point of view: the top (no filter), or the member named and every member under it
      insert into _xn select rec.dim, m.code, m.parent, m.depth, m.ord, m.is_leaf, m.has_children, false,
                             m.is_top or m.code = '*', false, null, null
        from ul.explore_members(b.application_id, rec.dim, '"all"', v_date, v_cut) m
        where m.code = coalesce(v_pov->>rec.dim, (select x.code from ul.explore_members(b.application_id, rec.dim, '[]', v_date, v_cut) x where x.is_top));
      if not exists (select 1 from _xn where dim = rec.dim) then
        raise exception '% is not a member of %', v_pov->>rec.dim, rec.dim using errcode = 'UL422'; end if;
      if not (select is_top from _xn where dim = rec.dim) then
        insert into _xb select rec.dim, m.code, u.mid, u.w
          from ul.explore_members(b.application_id, rec.dim, '"all"', v_date, v_cut) m cross join lateral unnest(m.under, m.weights) u(mid, w)
          where m.code = v_pov->>rec.dim;
      end if;
    end if;
  end loop;
  -- Period: the span on top, its quarters and years over whole months of it, the months
  declare v_top text := case when (select count(distinct p.fiscal_year) from ul.period p join _xper x on x.period_id = p.period_id) = 1
                                  and (select count(*) from _xper) = (select count(*) from ul.period p where p.tenant_id = b.tenant_id and p.grain = 'period'
                                       and p.fiscal_year = (select max(p2.fiscal_year) from ul.period p2 join _xper x on x.period_id = p2.period_id))
                             then (select p.label from ul.period p where p.tenant_id = b.tenant_id and p.grain = 'year'
                                   and p.fiscal_year = (select max(p2.fiscal_year) from ul.period p2 join _xper x on x.period_id = p2.period_id))
                             else v_from || ' to ' || v_to end;
          v_po jsonb := v_open->'Period';
  begin
    create temp table if not exists _xpn (code text, parent text, depth int, ord int, is_leaf bool, a int, b int) on commit drop;
    truncate _xpn;
    if (select count(*) from _xper) = 1 then v_top := v_from; end if;
    insert into _xpn values (v_top, null, 0, 0, (select count(*) from _xper) = 1, 1, (select max(pos) from _xper));
    insert into _xpn select q.label, v_top, 1, (row_number() over (order by q.starts))::int * 100, false, min(x.pos), max(x.pos)
      from ul.period q join ul.period p on p.tenant_id = q.tenant_id and p.calendar_id = q.calendar_id and p.grain = 'period' and p.starts between q.starts and q.ends
      join _xper x on x.period_id = p.period_id
      where q.tenant_id = b.tenant_id and q.grain = 'quarter' group by q.tenant_id, q.label, q.starts, q.ends
      having count(*) = (select count(*) from ul.period p2 where p2.tenant_id = q.tenant_id and p2.grain = 'period' and p2.starts between q.starts and q.ends);
    insert into _xpn select x.label, (select n.code from _xpn n where n.depth = 1 and x.pos between n.a and n.b), 2, 0, true, x.pos, x.pos from _xper x
      where x.label <> v_top;
    update _xpn n set depth = 1, parent = (select code from _xpn where depth = 0) where n.depth = 2 and n.parent is null;
    update _xpn n set ord = coalesce((select p.ord from _xpn p where p.code = n.parent and p.depth = 1), 0) + (select x.pos from _xper x where x.label = n.code) where n.is_leaf;
    if 'Period' = any (v_axes) then
      insert into _xn select 'Period', n.code, n.parent, n.depth, n.ord, n.is_leaf, not n.is_leaf, not n.is_leaf and (v_po is null or v_po #>> '{}' = 'all' or v_po ? n.code),
                             n.depth = 0, true, n.a, n.b
        from _xpn n
        where n.depth = 0 or (n.parent = v_top and (v_po is null or v_po #>> '{}' = 'all' or v_po ? v_top))
           or (n.depth = 2 and (v_po is null or v_po #>> '{}' = 'all' or v_po ? n.parent) and (v_po is null or v_po #>> '{}' = 'all' or v_po ? v_top));
    else
      insert into _xn select 'Period', n.code, n.parent, n.depth, n.ord, n.is_leaf, not n.is_leaf, false, n.depth = 0, false, n.a, n.b
        from _xpn n where n.code = coalesce(v_pov->>'Period', v_top);
      if not exists (select 1 from _xn where dim = 'Period') then
        raise exception 'period % is not a month, quarter or year of the span % to %', v_pov->>'Period', v_from, v_to using errcode = 'UL422'; end if;
    end if;
    insert into _xb select 'Period', n.code, x.period_id, 1 from _xn n join _xper x on x.pos between n.a and n.b where n.dim = 'Period';
  end;
  -- Scenario: one member in the point of view (the default's when none is named), or every planning scenario on an axis
  if 'Scenario' = any (v_axes) then
    insert into _xn select 'Scenario', s.code, null, 0, s.scenario_id, true, false, false, false, true, null, null
      from ul.scenario s where s.tenant_id = b.tenant_id and s.application_id = b.application_id and s.purpose = 'main';
  else
    insert into _xn select 'Scenario', s.code, null, 0, s.scenario_id, true, false, false, false, false, null, null
      from ul.scenario s where s.tenant_id = b.tenant_id and s.application_id = b.application_id and s.purpose = 'main'
        and s.code = coalesce(v_pov->>'Scenario', v_def->>'scenario');
    if not exists (select 1 from _xn where dim = 'Scenario') then
      if coalesce(v_pov->>'Scenario', v_def->>'scenario') is null then   -- decision 238: a new application before its first scenario
        raise exception 'this application has no scenarios yet, so Explore has nothing to open' using errcode = 'UL422'; end if;
      raise exception 'no scenario %', coalesce(v_pov->>'Scenario', v_def->>'scenario') using errcode = 'UL422'; end if;
  end if;
  insert into _xb select 'Scenario', n.code, s.scenario_id, 1 from _xn n join ul.scenario s on s.tenant_id = b.tenant_id and s.application_id = b.application_id and s.code = n.code
    where n.dim = 'Scenario';
  v_scens := array(select mid from _xb where dim = 'Scenario');
  -- Model: "*" reads each measure from its one source; a model reads its own numbers
  if 'Model' = any (v_axes) then
    insert into _xn select 'Model', m.code, null, 0, m.model_id, true, false, false, false, true, null, null
      from ul.model m where m.tenant_id = b.tenant_id and m.application_id = b.application_id
        and exists (select 1 from ul.model_account ma where ma.tenant_id = m.tenant_id and ma.model_id = m.model_id and ma.tx_to is null);
    insert into _xb select 'Model', n.code, m.model_id, 1 from _xn n join ul.model m on m.tenant_id = b.tenant_id and m.application_id = b.application_id and m.code = n.code
      where n.dim = 'Model';
  elsif coalesce(v_pov->>'Model', '*') <> '*' then
    select m.model_id into v_model from ul.model m where m.tenant_id = b.tenant_id and m.application_id = b.application_id and m.code = v_pov->>'Model';
    if v_model is null then raise exception 'no model %', v_pov->>'Model' using errcode = 'UL422'; end if;
    insert into _xn values ('Model', v_pov->>'Model', null, 0, v_model, true, false, false, false, false, null, null);
  else
    insert into _xn values ('Model', '*', null, 0, 0, true, false, false, true, false, null, null);
  end if;
  -- the measures: time balance, how each rolls up, its home model, the models it is typed into
  create temp table if not exists _xacc (account_id int, code text, tb text, skip text, op text, home int, home_role text, unit text) on commit drop;
  truncate _xacc;
  insert into _xacc
  select m.member_id, m.code, coalesce(ac.time_balance, 'flow'), ac.time_skip, coalesce(ul.member_prop(m.member_id, 'default_rollup', v_date), 'sum'),
         h.model_id, h.role, (select u.code from ul.unit u where u.tenant_id = m.tenant_id and u.unit_id = m.default_unit_id)
  from ul.member m join ul.dim d on d.tenant_id = m.tenant_id and d.dim_id = m.dim_id and d.application_id = b.application_id and d.role = 'account'
  left join ul.account_class ac on ac.tenant_id = m.tenant_id and ac.account_id = m.member_id and ac.tx_to is null and ac.valid @> v_date
  left join ul.explore_home(b.application_id, v_cut) h on h.account_id = m.member_id
  where m.tenant_id = b.tenant_id;
  create temp table if not exists _xsh (model_id int, account_id int, dim text) on commit drop;
  truncate _xsh;
  insert into _xsh select * from ul.explore_shape(b.application_id, v_cut);
  -- the slots the caller is not cleared for read blank (their money stays in the totals, marked hidden: decision 64)
  v_hide := array(select col from _xd where role in ('custom', 'counterparty') and ul.sensitivity_rank(sens) > v_rank);
  -- the facts. Every claim at or below the read's commit, read as the platform; a claim more sensitive than the caller
  -- only as at the newest approved snapshot of its scenario (decision 121)
  create temp table if not exists _xf (model_id int, account_id int, scenario_id int, period_id int, unit_id int, entity_id int, counterparty_id int,
    d1 int, d2 int, d3 int, d4 int, d5 int, d6 int, d7 int, d8 int, d9 int, d10 int, v numeric, how text, hid bool, pos int) on commit drop;
  truncate _xf;
  perform set_config('ul.clearance', 'restricted', true);
  v_sql := format($q$insert into _xf
    select c.model_id, c.account_id, c.scenario_id, c.period_id, c.unit_id, c.entity_id, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s,
           c.amount, case when c.kind in ('input', 'spread', 'driver', 'override') then 'input' else 'stored' end,
           ul.sensitivity_rank(c.sensitivity) > $5, x.pos
    from ul.claim c join _xper x on x.period_id = c.period_id
    where c.tenant_id = $1 and c.application_id = $2 and c.scenario_id = any ($3) and c.workspace_id is null and c.tx <= $4
      and (ul.sensitivity_rank(c.sensitivity) <= $5 or c.tx <= coalesce(ul.hidden_cut(c.scenario_id, $4), -1))
      and not exists (select 1 from ul.claim_retraction q where q.tenant_id = c.tenant_id and q.scenario_class = c.scenario_class
                      and q.fiscal_year = c.fiscal_year and q.claim_id = c.claim_id and q.tx <= $4)$q$,
    case when 'counterparty_id' = any (v_hide) then 'null' else 'c.counterparty_id' end,
    case when 'd1' = any (v_hide) then 'null' else 'c.d1' end, case when 'd2' = any (v_hide) then 'null' else 'c.d2' end,
    case when 'd3' = any (v_hide) then 'null' else 'c.d3' end, case when 'd4' = any (v_hide) then 'null' else 'c.d4' end,
    case when 'd5' = any (v_hide) then 'null' else 'c.d5' end, case when 'd6' = any (v_hide) then 'null' else 'c.d6' end,
    case when 'd7' = any (v_hide) then 'null' else 'c.d7' end, case when 'd8' = any (v_hide) then 'null' else 'c.d8' end,
    case when 'd9' = any (v_hide) then 'null' else 'c.d9' end, case when 'd10' = any (v_hide) then 'null' else 'c.d10' end);
  execute v_sql using b.tenant_id, b.application_id, v_scens, v_cut, v_rank;
  -- the calculation: the newest one at or below the read's commit, for the caller's view (decision 122: a caller not
  -- cleared for every dimension reads the calculation made for their clearance)
  v_hash := ul.calc_rules_hash(b.application_id, v_cut);
  v_hasdefs := exists (select 1 from ul.calc_definitions(b.application_id, v_cut));
  v_view := case when cardinality(v_hide) > 0 then v_caller end;
  foreach i in array v_scens loop
    exit when not v_hasdefs;
    select max(c.as_of_tx) into v_ctx from ul_cache.calc_cache c where c.tenant_id = b.tenant_id and c.scenario_id = i and c.rule_set_hash = v_hash
      and c.workspace_id is null and c.view_clearance is not distinct from v_view and c.as_of_tx <= v_cut;
    select greatest((select max(c.tx) from ul.claim c where c.tenant_id = b.tenant_id and c.scenario_id = i and c.tx <= v_cut and c.workspace_id is null),
                    (select max(q.tx) from ul.claim_retraction q join ul.claim c on c.tenant_id = q.tenant_id and c.scenario_class = q.scenario_class
                       and c.fiscal_year = q.fiscal_year and c.claim_id = q.claim_id where q.tenant_id = b.tenant_id and c.scenario_id = i and q.tx <= v_cut))
      into v_last;
    if v_last is not null and (v_ctx is null or v_ctx < v_last) then v_calc := true; end if;
    if v_ctx is null then
      -- nothing for these rules yet: show the newest calculation of any rules while the service works (marked calculating)
      select max(c.as_of_tx) into v_ctx from ul_cache.calc_cache c where c.tenant_id = b.tenant_id and c.scenario_id = i
        and c.workspace_id is null and c.view_clearance is not distinct from v_view and c.as_of_tx <= v_cut;
      if v_ctx is null then continue; end if;
      insert into _xf select c.model_id, c.account_id, c.scenario_id, c.period_id, c.unit_id, c.entity_id, c.counterparty_id,
             c.d1, c.d2, c.d3, c.d4, c.d5, c.d6, c.d7, c.d8, c.d9, c.d10, c.amount, c.how, false, x.pos
        from ul_cache.calc_cache c join _xper x on x.period_id = c.period_id
        where c.tenant_id = b.tenant_id and c.scenario_id = i and c.as_of_tx = v_ctx and c.workspace_id is null and c.view_clearance is not distinct from v_view
          and ul.scope_covers(v_scope, c.entity_id) and c.rule_set_hash = (select c2.rule_set_hash from ul_cache.calc_cache c2 where c2.tenant_id = b.tenant_id and c2.scenario_id = i and c2.as_of_tx = v_ctx
                                 and c2.workspace_id is null and c2.view_clearance is not distinct from v_view limit 1);
    else
      insert into _xf select c.model_id, c.account_id, c.scenario_id, c.period_id, c.unit_id, c.entity_id, c.counterparty_id,
             c.d1, c.d2, c.d3, c.d4, c.d5, c.d6, c.d7, c.d8, c.d9, c.d10, c.amount, c.how, false, x.pos
        from ul_cache.calc_cache c join _xper x on x.period_id = c.period_id
        where c.tenant_id = b.tenant_id and c.scenario_id = i and c.as_of_tx = v_ctx and c.rule_set_hash = v_hash and c.workspace_id is null
          and c.view_clearance is not distinct from v_view and ul.scope_covers(v_scope, c.entity_id);
    end if;
  end loop;
  perform set_config('ul.clearance', v_caller, true);
  -- one source per number: at "*" each measure from its home model; a named model, its own
  if v_model is not null then
    delete from _xf where model_id <> v_model;
  elsif not 'Model' = any (v_axes) then
    delete from _xf f using _xacc a where a.account_id = f.account_id and a.home is not null and f.model_id <> a.home;
  end if;
  -- time: the months under each period node folded by the measure's time balance (decision 134), per leaf cell
  create temp table if not exists _xt (model_id int, account_id int, scenario_id int, unit_id int, entity_id int, counterparty_id int,
    d1 int, d2 int, d3 int, d4 int, d5 int, d6 int, d7 int, d8 int, d9 int, d10 int, pnode text, v numeric, how text, hid bool) on commit drop;
  truncate _xt;
  insert into _xt
  select f.model_id, f.account_id, f.scenario_id, f.unit_id, f.entity_id, f.counterparty_id, f.d1, f.d2, f.d3, f.d4, f.d5, f.d6, f.d7, f.d8, f.d9, f.d10, n.code,
         case when coalesce(a.tb, 'flow') = 'flow' then sum(f.v)
              else ul.time_fold(a.tb, a.skip, array_agg(f.v order by f.pos), array_agg(f.pos order by f.pos), n.a, n.b, v_days) end,
         case when count(distinct f.how) = 1 then min(f.how) else 'mixed' end, bool_or(f.hid)
  from _xf f join _xn n on n.dim = 'Period' and f.pos between n.a and n.b left join _xacc a on a.account_id = f.account_id
  group by f.model_id, f.account_id, f.scenario_id, f.unit_id, f.entity_id, f.counterparty_id, f.d1, f.d2, f.d3, f.d4, f.d5, f.d6, f.d7, f.d8, f.d9, f.d10,
           n.code, n.a, n.b, a.tb, a.skip;
  -- every other dimension: one join to its bridge (axis dimensions and point-of-view members), then one grouping
  v_keyr := 'array[' || coalesce(array_to_string(array(select case x when 'Period' then 't.pnode' else format('b_%s.code', md5(x)) end
                                                       from unnest(v_rows) with ordinality u(x, o) order by o), ', '), '') || ']::text[]';
  v_keyc := 'array[' || coalesce(array_to_string(array(select case x when 'Period' then 't.pnode' else format('b_%s.code', md5(x)) end
                                                       from unnest(v_cols) with ordinality u(x, o) order by o), ', '), '') || ']::text[]';
  for rec in select x.dim, x.col from _xd x where x.dim <> 'Period' and (x.dim = any (v_axes) or exists (select 1 from _xb y where y.dim = x.dim)) loop
    v_join := v_join || format(' join _xb b_%1$s on b_%1$s.dim = %2$L and b_%1$s.mid = coalesce(t.%3$I, -1)', md5(rec.dim), rec.dim, rec.col);
  end loop;
  analyze _xt; analyze _xb;
  create temp table if not exists _xc (rk text[], ck text[], v numeric, n int, nu int, unit_id int, nacc int, acc int, how text, hid bool) on commit drop;
  truncate _xc;
  v_sql := format($q$insert into _xc
    select %1$s, %2$s,
           case when count(distinct t.unit_id) > 1 then null
                when bool_and(coalesce(a.op, 'sum') = 'sum') then ul.round_half_even(sum(t.v * %3$s), 0)
                when count(*) = 1 then max(t.v)
                when count(distinct t.account_id) = 1 and min(a.op) = 'avg' then ul.round_half_even(avg(t.v), 0)
                when count(distinct t.account_id) = 1 and min(a.op) = 'min' then min(t.v)
                when count(distinct t.account_id) = 1 and min(a.op) = 'max' then max(t.v) end,
           count(*), count(distinct t.unit_id), min(t.unit_id), count(distinct t.account_id), min(t.account_id),
           case when count(distinct t.how) = 1 then min(t.how) else 'mixed' end, bool_or(t.hid)
    from _xt t left join _xacc a on a.account_id = t.account_id %4$s
    group by 1, 2$q$, v_keyr, v_keyc,
    case when exists (select 1 from _xb where dim = 'Account') then format('b_%s.w', md5('Account')) else '1' end, v_join);
  execute v_sql;
  -- the axes: every combination of the visible members of the row dimensions (and of the columns), in tree order, each
  -- with the measure and model it names, the dimensions it stands below the top of (nt) and those it stands at a parent of (nl)
  create temp table if not exists _xr (axis text, i int, i0 int, codes text[], o text[], acc text, mdl text, scen text, nt text[], nl text[]) on commit drop;
  truncate _xr;
  insert into _xr values ('r', 0, 0, '{}', '{}', null, null, null, '{}', '{}'), ('c', 0, 0, '{}', '{}', null, null, null, '{}', '{}');
  foreach d in array v_rows || v_cols loop
    insert into _xr select x.axis, 0, 0, x.codes || n.code, x.o || lpad(n.ord::text, 9, '0'),
                           case when d = 'Account' then n.code else x.acc end, case when d = 'Model' then n.code else x.mdl end,
                           case when d = 'Scenario' then n.code else x.scen end,
                           x.nt || case when n.is_top then '{}'::text[] else array[d] end,
                           x.nl || case when n.is_leaf or d in ('Scenario', 'Model') then '{}'::text[] else array[d] end
      from _xr x join _xn n on n.dim = d and n.visible
      where x.axis = case when d = any (v_rows) then 'r' else 'c' end
        and cardinality(x.codes) = coalesce(array_position(v_rows, d), array_position(v_cols, d)) - 1;
    delete from _xr x where x.axis = case when d = any (v_rows) then 'r' else 'c' end
      and cardinality(x.codes) = coalesce(array_position(v_rows, d), array_position(v_cols, d)) - 1;
  end loop;
  update _xr x set i = z.i, i0 = z.i from (select axis, codes, (row_number() over (partition by axis order by o))::int i from _xr) z where z.axis = x.axis and z.codes = x.codes;
  select count(*) filter (where axis = 'r'), count(*) filter (where axis = 'c') into v_nrows, v_ncols from _xr;
  if v_nrows * v_ncols > 200000 then
    raise exception 'this view has % rows and % columns (% cells): open fewer members, or move a dimension to the point of view', v_nrows, v_ncols, v_nrows * v_ncols
      using errcode = 'UL422'; end if;
  -- decision 234: not applicable. For each measure node and model node, the dimensions no measure under it carries in
  -- the model it is read from
  declare v_pacc text := (select code from _xn where dim = 'Account' and not visible);
          v_pmdl text := (select code from _xn where dim = 'Model' and not visible);
          v_pscen text := (select code from _xn where dim = 'Scenario' and not visible);
          v_pnt text[] := array(select dim from _xn where not visible and not is_top);
          v_pnl text[] := array(select dim from _xn where not visible and not is_leaf and dim not in ('Scenario', 'Model'));
  begin
    create temp table if not exists _xna (acc text, mdl text, dims text[], role text, via text, unit text) on commit drop;
    truncate _xna;
    insert into _xna (acc, mdl)
    select distinct coalesce(r.acc, c.acc, v_pacc, '*'), coalesce(r.mdl, c.mdl, v_pmdl, '*')
    from (select distinct acc, mdl from _xr where axis = 'r') r cross join (select distinct acc, mdl from _xr where axis = 'c') c;
    update _xna an set dims = array(
      select xd.dim from _xd xd where xd.role in ('custom', 'counterparty')
        and exists (select 1 from _xacc a where a.home is not null
                    and (a.account_id in (select y.mid from _xb y where y.dim = 'Account' and y.code = an.acc) or not exists (select 1 from _xb y where y.dim = 'Account')))
        and not exists (
          select 1 from _xacc a
          where a.home is not null
            and (a.account_id in (select y.mid from _xb y where y.dim = 'Account' and y.code = an.acc) or not exists (select 1 from _xb y where y.dim = 'Account'))
            and not exists (select 1 from _xsh s where s.account_id = a.account_id and s.dim = xd.dim
                              and (s.model_id is null or s.model_id = case when an.mdl = '*' then a.home
                                                                        else (select m.model_id from ul.model m where m.tenant_id = b.tenant_id and m.application_id = b.application_id and m.code = an.mdl) end)))),
      -- the role the measure has in the model a typed value goes to: the named model, else the one it is typed into
      role = (select coalesce(ma.role, '') from _xacc a left join ul.model_account ma on ma.tenant_id = b.tenant_id and ma.account_id = a.account_id and ma.tx_to is null
                and ma.model_id = case when an.mdl = '*' then coalesce((select ma2.model_id from ul.model_account ma2 join ul.model m2 on m2.tenant_id = ma2.tenant_id
                                                                             and m2.model_id = ma2.model_id and m2.application_id = b.application_id
                                                                           where ma2.tenant_id = b.tenant_id
                                                                           and ma2.account_id = a.account_id and ma2.tx_to is null and ma2.role = 'input' order by ma2.model_id limit 1), a.home)
                                       else (select m.model_id from ul.model m where m.tenant_id = b.tenant_id and m.application_id = b.application_id and m.code = an.mdl) end
              where a.code = an.acc limit 1),
      via = (select cd.code from ul.calc_definitions(b.application_id, v_cut) cd cross join lateral jsonb_array_elements(cd.body->'compiled'->'moves') mv
             where cd.kind = 'model_contract' and mv->>'target' = an.acc
               and cd.body->'compiled'->>'target_model' = coalesce(nullif(an.mdl, '*'), (select m.code from ul.model m join _xacc a on a.home = m.model_id
                                                                                      where m.tenant_id = b.tenant_id and a.code = an.acc))
             order by cd.code limit 1),
      unit = (select a.unit from _xacc a where a.code = an.acc);
    -- each cell: its value and its one state (source, and when it can't be typed into, the first reason why)
    create temp table if not exists _xs (ri int, ci int, v numeric, acc text, st jsonb) on commit drop;
    truncate _xs;
    insert into _xs
    select rr.i0, cc.i0, case when q.na then null else z.v end, q.acc,
      case
        when q.na then '{"source": "n/a", "editable": false, "why": "not_in_shape"}'::jsonb
        else jsonb_strip_nulls(jsonb_build_object(
          'source', case when z.v is null then 'missing' when not q.leaf then 'total'
                         when z.how = 'input' then 'input' when z.how = 'contract' then 'received' when z.how in ('rule', 'override') then 'rule'
                         when z.how = 'stored' then 'stored' else 'total' end,
          'editable', q.leaf and coalesce(z.how, 'input') = 'input' and an.role = 'input' and not q.actual,
          'why', case when not q.leaf then 'not_at_write_grain' when z.how = 'contract' or an.role = 'receives' then 'received_by_contract'
                      when z.how in ('rule', 'override') or an.role = 'calc' then 'calculated' when coalesce(z.how, 'input') <> 'input' then 'not_typed'
                      when an.role is distinct from 'input' then 'not_an_input' when q.actual then 'actual_scenario' end,
          'via', case when z.how = 'contract' then an.via end,
          'unit', coalesce((select u.code from ul.unit u where u.tenant_id = b.tenant_id and u.unit_id = z.unit_id), an.unit),
          'hidden', case when z.hid then true end,
          'mixed_units', case when z.nu > 1 then true end))
      end
    from _xr rr cross join _xr cc
    cross join lateral (select coalesce(rr.acc, cc.acc, v_pacc, '*') acc, coalesce(rr.mdl, cc.mdl, v_pmdl, '*') mdl,
                               coalesce(rr.scen, cc.scen, v_pscen) scen) k
    join _xna an on an.acc = k.acc and an.mdl = k.mdl
    cross join lateral (select k.acc, coalesce(an.dims && (rr.nt || cc.nt || v_pnt), false) na,
                               k.acc <> '*' and (rr.nl || cc.nl || v_pnl) <@ coalesce(an.dims, '{}') leaf,
                               exists (select 1 from ul.scenario s where s.tenant_id = b.tenant_id and s.application_id = b.application_id
                                       and s.code = k.scen and s.scenario_class = 'actual') actual) q
    left join _xc z on z.rk = rr.codes and z.ck = cc.codes
    where rr.axis = 'r' and cc.axis = 'c';
  end;
  -- suppression: a row is shown when a cell in it holds a value, or says not applicable for a measure that has a value
  -- somewhere on the page (so the · beside a total shows where the measure doesn't apply)
  if v_sup <> 'none' then
    delete from _xr xr where xr.axis = 'r' and xr.i0 not in (
      select s.ri from _xs s where s.v is not null
      union
      select s.ri from _xs s where s.st->>'source' = 'n/a' and s.acc in (select s2.acc from _xs s2 where s2.v is not null));
  end if;
  update _xr x set i = z.i from (select axis, codes, (row_number() over (partition by axis order by o))::int i from _xr where axis = 'r') z
    where z.axis = x.axis and z.codes = x.codes and x.axis = 'r';
  v_page := greatest(coalesce((p_view->>'page')::int, 1), 1);
  v_sz := least(greatest(coalesce((p_view->>'page_size')::int, 500), 1), 1000);
  select count(*) into v_n from _xr where axis = 'r';
  create temp table if not exists _xdict (st jsonb, k int) on commit drop;
  truncate _xdict;
  insert into _xdict select q.st, (row_number() over (order by q.st::text))::int - 1 from (select distinct st from _xs) q;
  with pg as (select r.i, r.i0, r.codes from _xr r where r.axis = 'r' and r.i > (v_page - 1) * v_sz and r.i <= v_page * v_sz),
       cols as (select c.i, c.i0, c.codes from _xr c where c.axis = 'c'),
       cell as (select pg.i, cols.i j, s.v, d.k from pg cross join cols join _xs s on s.ri = pg.i0 and s.ci = cols.i0 join _xdict d on d.st = s.st)
  select jsonb_build_object(
    'application', (select a.code from ul.application a where a.tenant_id = b.tenant_id and a.application_id = b.application_id),
    'as_of_tx', v_cut, 'calculating', v_calc, 'from', v_from, 'to', v_to,
    'structure', jsonb_build_object('basis', 'as_of', 'date', v_date),
    'axes', jsonb_build_object('rows', to_jsonb(v_rows), 'columns', to_jsonb(v_cols)),
    'pov', (select jsonb_agg(jsonb_build_object('dim', x.dim, 'member', n.code, 'top', n.is_top) order by x.ord)
            from _xd x join _xn n on n.dim = x.dim and not n.visible where not x.dim = any (v_axes)),
    'rows', coalesce((select jsonb_agg(jsonb_build_object('key', (select jsonb_object_agg(v_rows[k], r.codes[k]) from generate_subscripts(r.codes, 1) k),
                                                          'nodes', (select jsonb_object_agg(v_rows[k], jsonb_build_object('depth', n.depth, 'leaf', n.is_leaf, 'children', n.has_children,
                                                                                            'expanded', n.expanded, 'top', n.is_top))
                                                                    from generate_subscripts(r.codes, 1) k join _xn n on n.dim = v_rows[k] and n.code = r.codes[k] and n.visible))
                                     order by r.i) from pg r), '[]'),
    'columns', coalesce((select jsonb_agg(jsonb_build_object('key', (select jsonb_object_agg(v_cols[k], c.codes[k]) from generate_subscripts(c.codes, 1) k),
                                                             'nodes', (select jsonb_object_agg(v_cols[k], jsonb_build_object('depth', n.depth, 'leaf', n.is_leaf, 'children', n.has_children,
                                                                                               'expanded', n.expanded, 'top', n.is_top))
                                                                       from generate_subscripts(c.codes, 1) k join _xn n on n.dim = v_cols[k] and n.code = c.codes[k] and n.visible))
                                        order by c.i) from cols c), '[]'),
    -- values as text in minor units (no float leaves the database); states as a dictionary and an index per cell
    'values', coalesce((select jsonb_agg(q.rw order by q.i) from (select cell.i, jsonb_agg(case when cell.v is null then 'null'::jsonb else to_jsonb(cell.v::text) end order by cell.j) rw
                                                                  from cell group by cell.i) q), '[]'),
    'cells', coalesce((select jsonb_agg(q.rw order by q.i) from (select cell.i, jsonb_agg(cell.k order by cell.j) rw from cell group by cell.i) q), '[]'),
    'states', coalesce((select jsonb_agg(d.st order by d.k) from _xdict d), '[]'),
    'units', coalesce((select jsonb_object_agg(u.code, jsonb_build_object('scale', u.scale, 'kind', u.kind)) from ul.unit u where u.tenant_id = b.tenant_id
                       and u.code in (select d.st->>'unit' from _xdict d)), '{}'),
    'total_rows', v_n, 'page', v_page, 'page_size', v_sz,
    'read_ms', floor(extract(epoch from clock_timestamp() - t0) * 1000)::int)
  into out;
  return out;
end $$;

-- Decision 233: the application the caller's login is bound to (its code and name), for a door that names it.
create function ledger.application() returns jsonb language plpgsql security definer set search_path = pg_catalog, ul, pg_temp as $$
declare b ul.login_binding := ul.bind_login();
begin
  return (select jsonb_build_object('code', a.code, 'name', a.name) from ul.application a where a.tenant_id = b.tenant_id and a.application_id = b.application_id);
end $$;

-- ===========================================================================================
-- Decisions 237 to 239 (shared dimensions, step SD0): a dimension belongs to the organisation's library, and an
-- application binds it. `dim_def` is the dimension itself (one row per organisation and code; owner_application_id
-- null for a library dimension, set for a dimension one application keeps for itself). `app_dimension` is the binding:
-- which application uses which dimension, and in which claim slot. `ul.dim` stays as the name every reader uses: a view
-- with one row per binding, so a slot still means one thing per application and readers that filter by application
-- are unchanged. Members, trees and properties stay on the dimension (tenant_id, dim_id), so two applications that bind
-- one library dimension read the same members and the same claims.
-- ===========================================================================================
alter table dim rename to dim_def;
alter table dim_def drop constraint dim_check, drop constraint dim_slot_check,
  drop constraint dim_tenant_id_application_id_slot_key, drop constraint dim_tenant_id_application_id_code_key;
alter table model_dimension drop constraint model_dimension_tenant_id_application_id_dim_id_fkey;
alter table dim_def drop constraint dim_tenant_id_application_id_dim_id_key;
drop index dim_one_conformed_role;
alter table dim_def rename column application_id to owner_application_id;
alter table dim_def alter column owner_application_id drop not null;
alter table dim_def rename constraint dim_tenant_id_application_id_fkey to dim_def_owner_application_fkey;
alter table dim_def drop column slot;
alter table dim_def add constraint dim_def_code_key unique (tenant_id, code);   -- one code per organisation (237)

create table app_dimension (
  tenant_id uuid not null, application_id int not null, dim_id int not null,
  role text not null,                    -- the dimension's role, kept here so one conformed role per application holds
  slot smallint constraint dim_slot_check check (slot between 1 and 10),   -- the claim column d1..d10 in this application
  primary_link_type_id int,              -- the application's primary tree, when it names one (SD1 fills the rest)
  adoption text not null default 'follow' check (adoption in ('follow','review')),   -- used from SD2 (decision 244)
  bound_tx bigint,
  primary key (tenant_id, application_id, dim_id),
  unique (tenant_id, application_id, slot),
  foreign key (tenant_id, application_id) references application,
  foreign key (tenant_id, dim_id) references dim_def,
  foreign key (tenant_id, primary_link_type_id) references link_type,
  constraint app_dimension_custom_has_slot check ((role = 'custom') = (slot is not null)));
create unique index dim_one_conformed_role on app_dimension (tenant_id, application_id, role) where role not in ('custom','derived');
alter table model_dimension add constraint model_dimension_bound_fkey
  foreign key (tenant_id, application_id, dim_id) references app_dimension (tenant_id, application_id, dim_id);   -- 239

create view dim with (security_invoker = true) as
select d.tenant_id, d.dim_id, b.application_id, d.code, d.role, b.slot, d.sensitivity, d.identity, d.owner_application_id
from dim_def d join app_dimension b on b.tenant_id = d.tenant_id and b.dim_id = d.dim_id;

create or replace view v_graph_node with (security_invoker = true) as
select m.tenant_id, 'member' as node_kind, m.member_id::text as node_id, d.code as dim, m.code, d.application_id
from member m join dim d on d.tenant_id = m.tenant_id and d.dim_id = m.dim_id
union all
select tenant_id, 'principal', principal_id::text, kind, display_name, null from principal
union all
select tenant_id, 'definition', definition_id::text, kind, code, null from definition;

-- The dimension itself: never deleted; its code never changes; role only from derived to custom; sensitivity only up;
-- an application's own dimension may be promoted to the library (owner to null), never the other way (237).
create or replace function ul.dim_guard() returns trigger language plpgsql as $$
begin
  if tg_op = 'DELETE' then raise exception 'dims are never deleted'; end if;
  if (to_jsonb(new) - 'role' - 'sensitivity' - 'owner_application_id') <> (to_jsonb(old) - 'role' - 'sensitivity' - 'owner_application_id') then
    raise exception 'only role, sensitivity and the owner of a dim may change'; end if;
  if new.role <> old.role and not (old.role = 'derived' and new.role = 'custom') then
    raise exception 'a dim can only be promoted from derived to custom (booked)'; end if;
  if new.sensitivity <> old.sensitivity and old.sensitivity in ('personal','restricted') then
    raise exception 'sensitivity can be raised, never lowered'; end if;
  if new.owner_application_id is distinct from old.owner_application_id and new.owner_application_id is not null then
    raise exception 'a library dimension never moves into one application; an application''s own dimension can only be promoted to the library'; end if;
  return new;
end $$;

-- The binding: never removed (an application that booked to a dimension keeps reading it); a slot is given once and
-- never moves; the role follows the dimension's.
create function ul.app_dimension_guard() returns trigger language plpgsql as $$
declare d ul.dim_def;
begin
  if tg_op = 'DELETE' then raise exception 'a dimension binding is never removed'; end if;
  select * into d from ul.dim_def where tenant_id = new.tenant_id and dim_id = new.dim_id;
  if tg_op = 'INSERT' then
    if d.owner_application_id is not null and d.owner_application_id <> new.application_id then
      raise exception 'dimension % belongs to application %; promote it to the organisation library before another application binds it',
        d.code, (select code from ul.application where tenant_id = new.tenant_id and application_id = d.owner_application_id); end if;
    new.role := d.role;
    new.bound_tx := coalesce(new.bound_tx, (select max(tx) from ul.commit_log where tenant_id = new.tenant_id));
    return new;
  end if;
  if new.application_id <> old.application_id or new.dim_id <> old.dim_id then raise exception 'a binding names one application and one dimension for good'; end if;
  if old.slot is not null and new.slot is distinct from old.slot then raise exception 'a slot never moves'; end if;
  if new.role <> d.role then raise exception 'a binding takes its dimension''s role'; end if;
  return new;
end $$;
create trigger app_dimension_guard before insert or update or delete on app_dimension for each row execute function ul.app_dimension_guard();

-- Writes through ul.dim: an insert creates a library dimension and binds it to the application (or, for a dim_id the
-- library already has with the same code, binds it); an update changes the dimension's role or sensitivity and this
-- application's slot. A second dimension with a code the library already has is refused: bind the one there.
create function ul.dim_write() returns trigger language plpgsql as $$
declare d ul.dim_def;
begin
  if tg_op = 'DELETE' then raise exception 'dims are never deleted'; end if;
  if tg_op = 'INSERT' then
    select * into d from ul.dim_def where tenant_id = new.tenant_id and code = new.code;
    if found and d.dim_id <> new.dim_id then
      raise exception 'the organisation library already has a dimension coded % (dim %); bind it to this application instead of making a second one',
        new.code, d.dim_id; end if;
    if not found then
      insert into ul.dim_def (tenant_id, dim_id, owner_application_id, code, role, sensitivity, identity)
      values (new.tenant_id, new.dim_id, new.owner_application_id, new.code, new.role, coalesce(new.sensitivity, 'none'), coalesce(new.identity, false));
    end if;
    insert into ul.app_dimension (tenant_id, application_id, dim_id, role, slot) values (new.tenant_id, new.application_id, new.dim_id, new.role, new.slot);
    return new;
  end if;
  if new.role <> old.role and (select count(*) from ul.app_dimension where tenant_id = old.tenant_id and dim_id = old.dim_id) > 1 then
    raise exception 'dimension % is bound in more than one application; promote it in the library, not from one application', old.code; end if;
  if new.role <> old.role or new.sensitivity <> old.sensitivity then
    update ul.dim_def set role = new.role, sensitivity = new.sensitivity where tenant_id = old.tenant_id and dim_id = old.dim_id; end if;
  update ul.app_dimension set role = new.role, slot = new.slot
   where tenant_id = old.tenant_id and application_id = old.application_id and dim_id = old.dim_id
     and (role <> new.role or slot is distinct from new.slot);
  return new;
end $$;
create trigger dim_write instead of insert or update or delete on dim for each row execute function ul.dim_write();

-- Decision 237: a dimension in the library before any application uses it, and an application binding one (238).
create function ul.library_dimension(p_code text, p_role text, p_sensitivity text default 'none') returns int language plpgsql as $$
declare v int;
begin
  if exists (select 1 from ul.dim_def where tenant_id = ul.t() and code = p_code) then
    raise exception 'the organisation library already has a dimension coded %', p_code; end if;
  v := coalesce((select max(dim_id) from ul.dim_def where tenant_id = ul.t()), 0) + 1;
  insert into ul.dim_def (tenant_id, dim_id, owner_application_id, code, role, sensitivity) values (ul.t(), v, null, p_code, p_role, p_sensitivity);
  return v;
end $$;

create function ul.bind_dimension(p_app int, p_code text, p_slot smallint default null) returns int language plpgsql as $$
declare d ul.dim_def;
begin
  select * into d from ul.dim_def where tenant_id = ul.t() and code = p_code;
  if not found then raise exception 'the organisation library has no dimension coded %', p_code; end if;
  if exists (select 1 from ul.app_dimension where tenant_id = ul.t() and application_id = p_app and dim_id = d.dim_id) then
    raise exception 'dimension % is already bound in this application', p_code; end if;
  insert into ul.app_dimension (tenant_id, application_id, dim_id, role, slot) values (ul.t(), p_app, d.dim_id, d.role, p_slot);
  return d.dim_id;
end $$;

-- The library as one list: each dimension, whose it is, and every application that binds it with its slot.
create function ul.library_dimensions() returns jsonb language sql stable as $$
  select coalesce(jsonb_agg(jsonb_build_object(
           'code', d.code, 'role', d.role, 'owner', coalesce(oa.code, 'library'),
           'members', (select count(*) from ul.member m where m.tenant_id = d.tenant_id and m.dim_id = d.dim_id),
           'bound_in', coalesce((select jsonb_agg(jsonb_build_object('application', a.code, 'slot', b.slot) order by a.code)
                                 from ul.app_dimension b join ul.application a on a.tenant_id = b.tenant_id and a.application_id = b.application_id
                                 where b.tenant_id = d.tenant_id and b.dim_id = d.dim_id), '[]'))
         order by d.code), '[]')
  from ul.dim_def d left join ul.application oa on oa.tenant_id = d.tenant_id and oa.application_id = d.owner_application_id
  where d.tenant_id = ul.t() $$;

-- Decision 237 (shared dimensions, the Library page): the organisation's library as the signed-in person reads it.
-- Every dimension they are cleared for, whose it is (the library or one application), its member count and every
-- application that binds it with its claim slot; the organisation's applications with their calendar, currency and
-- models, the one they are signed in to, and the calendars and currencies a new application can pick (decision 238).
create function ledger.library() returns jsonb
language plpgsql security definer set search_path = pg_catalog, ul, pg_temp as $$
declare b ul.login_binding := ul.bind_login();
begin
  return jsonb_build_object(
    'application', (select a.code from ul.application a where a.tenant_id = b.tenant_id and a.application_id = b.application_id),
    'applications', coalesce((select jsonb_agg(jsonb_build_object('code', a.code, 'name', a.name, 'calendar', c.code, 'currency', u.code,
                                'models', coalesce((select jsonb_agg(jsonb_build_object('code', m.code, 'kind', m.kind) order by m.code)
                                                    from ul.model m where m.tenant_id = a.tenant_id and m.application_id = a.application_id), '[]'))
                                order by a.code)
                              from ul.application a join ul.calendar c on c.tenant_id = a.tenant_id and c.calendar_id = a.calendar_id
                              join ul.unit u on u.tenant_id = a.tenant_id and u.unit_id = a.reporting_unit_id
                              where a.tenant_id = b.tenant_id), '[]'),
    'calendars', coalesce((select jsonb_agg(jsonb_build_object('code', c.code, 'pattern', c.pattern, 'fy_start_month', c.fy_start_month) order by c.code)
                           from ul.calendar c where c.tenant_id = b.tenant_id), '[]'),
    'currencies', coalesce((select jsonb_agg(u.code order by u.code) from ul.unit u where u.tenant_id = b.tenant_id and u.kind = 'currency'), '[]'),
    'dimensions', coalesce((select jsonb_agg(x order by x->>'code') from jsonb_array_elements(ul.library_dimensions()) x
                            join ul.dim_def d on d.tenant_id = b.tenant_id and d.code = x->>'code'
                            where ul.cleared(d.sensitivity)), '[]'));
end $$;

-- Decision 238 (shared dimensions, creating an application from the Library): an administrator creates an application
-- with its calendar, reporting currency, first model, first scenario and dimensions picked from the organisation's
-- library, in one call.
-- The entity, account, flow and origin dimensions every claim needs are bound whatever is picked; each picked custom
-- dimension takes the next claim column (d1, d2, ...); the first model carries every bound dimension. An administrator
-- also adds a dimension to the library and links a library dimension to an application. Before go-live only: once the
-- tenant is live, these come through an approved change set (decision 198), which the catalogue guard enforces.
create function ledger.create_application(p_code text, p_name text, p_dimensions text[], p_calendar text, p_currency text,
                                          p_model text, p_model_kind text default 'plan',
                                          p_scenario text default 'Plan', p_scenario_class text default 'plan') returns jsonb
language plpgsql security definer set search_path = pg_catalog, ul, pg_temp as $$
declare b ul.login_binding := ul.bind_login(); v_app int; v_cal int; v_cur smallint; v_model int; v_slot smallint := 0;
        v_tx bigint; d record;
begin
  if not b.may_approve then raise exception 'only an administrator creates an application'; end if;
  if p_code is null or p_code !~ '^[a-z][a-z0-9_]{1,30}$' then
    raise exception 'an application code is 2 to 31 lower-case letters, digits or _ and starts with a letter'; end if;
  if coalesce(btrim(p_name), '') = '' then raise exception 'an application needs a name'; end if;
  if exists (select 1 from ul.application where tenant_id = b.tenant_id and code = p_code) then
    raise exception 'the organisation already has an application coded %', p_code; end if;
  if exists (select 1 from unnest(p_dimensions) c where not exists (select 1 from ul.dim_def where tenant_id = b.tenant_id and code = c)) then
    raise exception 'the library has no dimension coded %',
      (select c from unnest(p_dimensions) c where not exists (select 1 from ul.dim_def where tenant_id = b.tenant_id and code = c) limit 1); end if;
  select calendar_id into v_cal from ul.calendar where tenant_id = b.tenant_id and code = p_calendar;
  if v_cal is null then raise exception 'the organisation has no calendar coded %', p_calendar; end if;
  select unit_id into v_cur from ul.unit where tenant_id = b.tenant_id and code = p_currency and kind = 'currency';
  if v_cur is null then raise exception 'the organisation has no currency coded %', p_currency; end if;
  if coalesce(btrim(p_model), '') = '' or p_model !~ '^[A-Za-z][A-Za-z0-9_]{0,40}$' then
    raise exception 'a new application starts with a model: give it a code of letters, digits or _ that starts with a letter'; end if;
  if p_model_kind not in ('plan', 'close', 'report') then raise exception 'a model is a plan, close or report model'; end if;
  if coalesce(btrim(p_scenario), '') = '' or p_scenario !~ '^[A-Za-z][A-Za-z0-9_]{0,40}$' then
    raise exception 'a new application starts with a scenario: give it a code of letters, digits or _ that starts with a letter'; end if;
  if p_scenario_class not in ('plan', 'forecast', 'actual') then raise exception 'a first scenario is a plan, forecast or actual scenario'; end if;
  v_app := (select max(application_id) + 1 from ul.application where tenant_id = b.tenant_id);
  insert into ul.application (tenant_id, application_id, code, name, calendar_id, reporting_unit_id)
  values (b.tenant_id, v_app, p_code, btrim(p_name), v_cal, v_cur);
  for d in select dd.dim_id, dd.code, dd.role from ul.dim_def dd
           where dd.tenant_id = b.tenant_id and dd.owner_application_id is null and ul.cleared(dd.sensitivity)
             and (dd.code = any (p_dimensions)
                  or (dd.role in ('entity','account','flow','origin')
                      and dd.dim_id = (select min(x.dim_id) from ul.dim_def x where x.tenant_id = b.tenant_id and x.role = dd.role and x.owner_application_id is null)))
           order by array_position(p_dimensions, dd.code) nulls first, dd.dim_id loop
    if d.role = 'custom' then v_slot := v_slot + 1; end if;
    -- with its tree: the library's hierarchy for the dimension, so totals add up in the new application
    insert into ul.app_dimension (tenant_id, application_id, dim_id, role, slot, primary_link_type_id)
    values (b.tenant_id, v_app, d.dim_id, d.role, case when d.role = 'custom' then v_slot end, ul.library_tree(d.dim_id));
  end loop;
  v_tx := (select max(tx) from ul.commit_log where tenant_id = b.tenant_id);
  v_model := (select coalesce(max(model_id), 0) + 1 from ul.model where tenant_id = b.tenant_id);
  insert into ul.model (tenant_id, model_id, application_id, code, kind, tx_from) values (b.tenant_id, v_model, v_app, p_model, p_model_kind, v_tx);
  insert into ul.model_dimension (tenant_id, model_id, application_id, dim_id, valid, tx_from)
  select b.tenant_id, v_model, v_app, ad.dim_id, '(,)', v_tx from ul.app_dimension ad where ad.tenant_id = b.tenant_id and ad.application_id = v_app;
  -- the first model takes typed values: every account of the application that no account sums up into in the tree it
  -- reads is an input there (nothing calculates in a new application yet), so Explore's cells can be typed into
  insert into ul.model_account (tenant_id, model_id, account_id, role, tx_from)
  select b.tenant_id, v_model, m.member_id, 'input', v_tx
  from ul.app_dimension ad join ul.member m on m.tenant_id = ad.tenant_id and m.dim_id = ad.dim_id
  where ad.tenant_id = b.tenant_id and ad.application_id = v_app and ad.role = 'account'
    and not exists (select 1 from ul.links_at_sets(current_date, null, '{}') l
                    where l.link_type_id = ul.explore_tree(v_app, ad.dim_id) and l.to_member_id = m.member_id);
  -- the first scenario, so Explore opens the new application (empty until data is loaded or typed)
  insert into ul.scenario (tenant_id, scenario_id, application_id, code, scenario_class, purpose)
  values (b.tenant_id, (select coalesce(max(scenario_id), 0) + 1 from ul.scenario where tenant_id = b.tenant_id), v_app, p_scenario, p_scenario_class, 'main');
  return ledger.library();
end $$;

-- A file's code for a member of one of the application's dimensions: the member with that code, else the member the
-- FILE drop's inbound mapping (ul.mapping, source field = the dimension's code) sends it to, if it is in that dimension.
-- Pentatope's "Fill the load gaps": after an exact mapping, a range (6100 to 6199: compared as numbers when the code and
-- both ends are whole numbers, else as text) and then the longest prefix (61) map the code.
create function ul.file_member(p_sys int, p_dim int, p_dim_code text, p_code text) returns int language plpgsql stable as $$
declare num bool := p_code ~ '^\d+$';
begin
  return coalesce((select m.member_id from ul.member m where m.tenant_id = ul.t() and m.dim_id = p_dim and m.code = p_code),
                  (select m.member_id from ul.member m where m.tenant_id = ul.t() and m.dim_id = p_dim
                      and m.member_id = ul.map_inbound(p_sys, p_dim_code, p_code, current_date)),
                  (select x.target_member_id from ul.mapping x join ul.member m on m.tenant_id = x.tenant_id and m.member_id = x.target_member_id and m.dim_id = p_dim
                   where x.tenant_id = ul.t() and x.direction = 'inbound' and x.system_id = p_sys and x.source_field = p_dim_code and x.match = 'range'
                     and x.tx_to is null and x.valid @> current_date
                     and case when num and x.source_code ~ '^\d+$' and x.source_code_to ~ '^\d+$'
                              then p_code::numeric between x.source_code::numeric and x.source_code_to::numeric
                              else p_code between x.source_code and x.source_code_to end
                   order by x.priority, x.source_code desc limit 1),
                  (select x.target_member_id from ul.mapping x join ul.member m on m.tenant_id = x.tenant_id and m.member_id = x.target_member_id and m.dim_id = p_dim
                   where x.tenant_id = ul.t() and x.direction = 'inbound' and x.system_id = p_sys and x.source_field = p_dim_code and x.match = 'prefix'
                     and x.tx_to is null and x.valid @> current_date and left(p_code, length(x.source_code)) = x.source_code
                   order by length(x.source_code) desc, x.priority limit 1));
end $$;

-- Decision 79, on screen: a person loads a plan file into the application they are in. The gateway reads the CSV into
-- rows of text (Account, Entity, Period, Amount, optional Scenario, and one column per other dimension); here each row
-- is staged as it arrived, becomes one line in minor units of its account's unit (more decimals than the unit keeps is
-- refused, never rounded; an empty amount is a dropped line with its reason), and the file posts through ul.stage_post
-- into the caller's application, so every claim keeps its lineage to its row. One bad row refuses the whole file,
-- naming the row. The FILE drop and the plan_lines contract come with every organisation (decision 232).
-- Pentatope's "Start mapping": a code the application doesn't have (another system's account 6100, entity US01) is
-- looked up in the FILE drop's inbound mapping (ledger.save_file_mappings keeps it); the line posts the mapped member's
-- code and the staged row keeps the file's own. A preview lists every code with no member and no mapping, with its rows,
-- so the screen can ask for the mapping; a post with such a code is refused naming its row.
-- p_preview (Pentatope's "Add preview first"): the same staging and posting run, every check included, and are then
-- undone; what comes back is each line that would post (row, codes, amount and its unit's scale), the rows left out
-- with their reason and the totals by unit, so the screen shows the file before anything is kept.
create function ledger.load_file(p_file_name text, p_rows jsonb, p_preview bool default false) returns jsonb
language plpgsql security definer set search_path = pg_catalog, ul, pg_temp as $$
declare b ul.login_binding := ul.bind_login(); v_sys int; v_con uuid; v_id uuid := gen_random_uuid(); v_tx bigint; r jsonb; i int := 0;
        v_sc text; v_ent int; v_acc int; v_unit text; v_scale int; v_txt text; v_amt numeric; v_dims jsonb; k text;
        lines jsonb := '[]'; totals jsonb := '{}'; v_drop text; v_line jsonb; out jsonb;
        v_edim ul.dim; v_adim ul.dim; v_cd ul.dim; v_mid int; unmapped jsonb := '{}'; v_miss bool;
        v_months text[]; v_cells jsonb; c jsonb; v_ln int := 0; v_hash bytea; v_prev record;
begin
  if coalesce(btrim(p_file_name), '') = '' then raise exception 'a file needs a name' using errcode = 'UL422'; end if;
  if jsonb_typeof(p_rows) <> 'array' or jsonb_array_length(p_rows) = 0 then raise exception 'the file has no rows' using errcode = 'UL422'; end if;
  if jsonb_array_length(p_rows) > 10000 then raise exception 'a file loads at most 10,000 rows' using errcode = 'UL422'; end if;
  select system_id into v_sys from ul.external_system where tenant_id = b.tenant_id and code = 'FILE';
  select definition_id into v_con from ul.definition where tenant_id = b.tenant_id and kind = 'data_contract' and code = 'plan_lines'
     and status = 'active' and tx_to is null order by application_id = b.application_id desc limit 1;
  if v_sys is null or v_con is null then raise exception 'this organisation has no file drop for plan files' using errcode = 'UL422'; end if;
  select * into v_edim from ul.dim d where d.tenant_id = b.tenant_id and d.application_id = b.application_id and d.role = 'entity';
  select * into v_adim from ul.dim d where d.tenant_id = b.tenant_id and d.application_id = b.application_id and d.role = 'account';
  -- months across (Pentatope's "Fill the load gaps"): a column named for a month of the application's calendar holds that
  -- month's amount, so one row can carry twelve
  v_months := array(select p.label from ul.period p join ul.application a on a.tenant_id = p.tenant_id and a.calendar_id = p.calendar_id
                    where p.tenant_id = b.tenant_id and a.application_id = b.application_id and p.grain = 'period');
  for r in select * from jsonb_array_elements(p_rows) loop
    i := i + 1; v_drop := null; v_line := null; v_amt := null;
    v_sc := coalesce(nullif(btrim(r->>'scenario'), ''),
                     (select s.code from ul.scenario s where s.tenant_id = b.tenant_id and s.application_id = b.application_id and s.purpose = 'main'
                       and (select count(*) from ul.scenario x where x.tenant_id = b.tenant_id and x.application_id = b.application_id and x.purpose = 'main') = 1));
    if v_sc is null then raise exception 'row %: name the scenario (this application has more than one)', i using errcode = 'UL422'; end if;
    v_ent := ul.file_member(v_sys, v_edim.dim_id, v_edim.code, btrim(r->>'entity'));
    v_acc := ul.file_member(v_sys, v_adim.dim_id, v_adim.code, btrim(r->>'account'));
    -- every other column names a dimension of the application; its code is the member's or mapped to one
    v_dims := '{}'; v_miss := false;
    for k in select jsonb_object_keys(r) loop
      if lower(k) not in ('account', 'entity', 'period', 'amount', 'scenario') and not (k = any (v_months)) and nullif(btrim(r->>k), '') is not null then
        select * into v_cd from ul.dim d where d.tenant_id = b.tenant_id and d.application_id = b.application_id and d.code = k and d.role = 'custom';
        if v_cd.dim_id is null then raise exception 'row %: the file''s column % is not a dimension of this application', i, k using errcode = 'UL422'; end if;
        v_mid := ul.file_member(v_sys, v_cd.dim_id, v_cd.code, btrim(r->>k));
        if v_mid is null then
          unmapped := jsonb_set(unmapped, array[k || '|' || btrim(r->>k)], coalesce(unmapped->(k || '|' || btrim(r->>k)), '[]') || to_jsonb(i)); v_miss := true;
        else v_dims := v_dims || jsonb_build_object(k, (select code from ul.member where tenant_id = b.tenant_id and member_id = v_mid)); end if;
      end if;
    end loop;
    if v_ent is null then
      unmapped := jsonb_set(unmapped, array[v_edim.code || '|' || coalesce(btrim(r->>'entity'), '')],
                            coalesce(unmapped->(v_edim.code || '|' || coalesce(btrim(r->>'entity'), '')), '[]') || to_jsonb(i)); v_miss := true; end if;
    if v_acc is null then
      unmapped := jsonb_set(unmapped, array[v_adim.code || '|' || coalesce(btrim(r->>'account'), '')],
                            coalesce(unmapped->(v_adim.code || '|' || coalesce(btrim(r->>'account'), '')), '[]') || to_jsonb(i)); v_miss := true; end if;
    if v_miss and not p_preview then
      raise exception 'row %: no % in this application and no mapping for it', i,
        case when v_acc is null then 'account ' || coalesce(r->>'account', '(empty)') when v_ent is null then 'entity ' || coalesce(r->>'entity', '(empty)')
             else 'member ' || (select string_agg(x.key, ', ') from jsonb_each(unmapped) x) end using errcode = 'UL422'; end if;
    continue when v_miss;
    if exists (select 1 from ul.link l join ul.member m on m.tenant_id = l.tenant_id and m.member_id = v_acc
               where l.tenant_id = b.tenant_id and l.to_member_id = v_acc and l.tx_to is null and l.change_set_id is null
                 and l.link_type_id = ul.explore_tree(b.application_id, m.dim_id)) then
      raise exception 'row %: % is a total; load the accounts under it', i, r->>'account' using errcode = 'UL422'; end if;
    v_unit := ul.line_unit(v_ent, v_acc);
    v_scale := (select u.scale from ul.unit u where u.tenant_id = b.tenant_id and u.code = v_unit);
    if v_scale is null then raise exception 'row %: account % holds no amounts', i, r->>'account' using errcode = 'UL422'; end if;
    -- the row's cells: its Period and Amount, or one per month column
    if r ? 'period' or r ? 'amount' then v_cells := jsonb_build_array(jsonb_build_object('p', btrim(r->>'period'), 'a', coalesce(r->>'amount', '')));
    else
      v_cells := coalesce((select jsonb_agg(jsonb_build_object('p', k2, 'a', r->>k2) order by array_position(v_months, k2))
                           from jsonb_object_keys(r) k2 where k2 = any (v_months) and nullif(btrim(r->>k2), '') is not null), '[]');
      if not exists (select 1 from jsonb_object_keys(r) k2 where k2 = any (v_months)) then
        raise exception 'row %: the file needs Period and Amount columns, or one column per month such as %', i, v_months[1] using errcode = 'UL422'; end if;
      if jsonb_array_length(v_cells) = 0 then v_cells := jsonb_build_array(jsonb_build_object('p', '', 'a', '')); end if;
    end if;
    for c in select * from jsonb_array_elements(v_cells) loop
      v_ln := v_ln + 1; v_drop := null; v_amt := null;
      v_txt := replace(replace(btrim(coalesce(c->>'a', '')), ',', ''), ' ', '');
      if v_txt = '' then v_drop := 'no amount';
      elsif v_txt !~ '^-?\d+(\.\d+)?$' then raise exception 'row %: % is not a number', i, c->>'a' using errcode = 'UL422';
      else
        v_amt := v_txt::numeric * 10 ^ v_scale;
        if v_amt <> trunc(v_amt) then raise exception 'row %: % has more decimals than % keeps (%)', i, c->>'a', v_unit, v_scale using errcode = 'UL422'; end if;
        if v_amt = 0 then v_drop := 'zero'; end if;
      end if;
      v_line := jsonb_build_object('scenario', v_sc, 'period', c->>'p',
                                   'entity', (select code from ul.member where tenant_id = b.tenant_id and member_id = v_ent),
                                   'account', (select code from ul.member where tenant_id = b.tenant_id and member_id = v_acc),
                                   'unit', v_unit, 'amount', case when v_drop is null then v_amt::bigint else coalesce(v_amt, 0)::bigint end)
                || case when v_dims <> '{}' then jsonb_build_object('dims', v_dims) else '{}' end;
      if v_drop is null then
        totals := jsonb_set(totals, array[v_unit], to_jsonb(coalesce((totals->>v_unit)::bigint, 0) + v_amt::bigint)); end if;
      lines := lines || jsonb_build_array(jsonb_build_object('n', v_ln, 'r', i, 'p', c->>'p', 'line', case when v_drop is null then v_line end, 'd', v_drop, 'scale', v_scale));
    end loop;
  end loop;
  if p_preview and unmapped <> '{}' then
    return jsonb_build_object('preview', true, 'file', btrim(p_file_name), 'rows', i, 'claims', 0, 'dropped', 0, 'lines', '[]'::jsonb,
      'left_out', '[]'::jsonb, 'totals', '{}'::jsonb,
      'unmapped', (select jsonb_agg(jsonb_build_object('dimension', split_part(x.key, '|', 1), 'code', substr(x.key, length(split_part(x.key, '|', 1)) + 2),
                                                       'rows', x.value) order by split_part(x.key, '|', 1), x.key) from jsonb_each(unmapped) x));
  end if;
  if p_preview then
    begin
      out := ledger.load_file(p_file_name, p_rows, false);   -- every check the post makes, then undone below
      raise exception using errcode = 'UL0PV', message = 'preview only';
    exception when sqlstate 'UL0PV' then null;
    end;
    return jsonb_build_object('preview', true, 'file', btrim(p_file_name), 'rows', i, 'claims', out->'claims', 'dropped', out->'dropped',
      'lines', coalesce((select jsonb_agg(x->'line' || jsonb_build_object('row', (x->>'r')::int, 'scale', (x->>'scale')::int, 'amount', x->'line'->>'amount')
                                          order by (x->>'n')::int)
                         from jsonb_array_elements(lines) x where jsonb_typeof(x->'line') = 'object'), '[]'),
      'left_out', coalesce((select jsonb_agg(jsonb_build_object('row', (x->>'r')::int, 'period', nullif(x->>'p', ''), 'reason', x->>'d') order by (x->>'n')::int)
                            from jsonb_array_elements(lines) x where x->>'d' is not null), '[]'),
      'totals', totals);
  end if;
  -- the same file twice is refused (decision 79), unless the load it was part of has been undone
  v_hash := sha256(convert_to(p_rows::text, 'UTF8'));
  loop
    select lb.load_batch_id, lb.tx, exists (select 1 from ul.staging_posting sp where sp.tenant_id = lb.tenant_id and sp.load_batch_id = lb.load_batch_id
                                              and not exists (select 1 from ul.claim_retraction q where q.tenant_id = sp.tenant_id and q.claim_id = sp.claim_id
                                                                and q.scenario_class = sp.scenario_class and q.fiscal_year = sp.fiscal_year)) live
      into v_prev from ul.load_batch lb where lb.tenant_id = b.tenant_id and lb.system_id = v_sys and lb.file_hash = v_hash;
    exit when v_prev.load_batch_id is null;
    if v_prev.live then raise exception 'this file was loaded at commit %; undo that load first to load it again', v_prev.tx using errcode = 'UL422'; end if;
    v_hash := sha256(v_hash || convert_to(v_prev.load_batch_id::text, 'UTF8'));   -- loaded again after an undo
  end loop;
  v_tx := ul.begin_commit(b.principal_id, 'load', v_hash);
  insert into ul.staging_batch (tenant_id, staging_id, system_id, contract_id, file_name, file_hash, row_count, control_totals, staged_by, tx)
  values (b.tenant_id, v_id, v_sys, v_con, btrim(p_file_name), v_hash, i,
          jsonb_build_object('rows', i, 'amount_by_unit', totals), b.principal_id, v_tx);
  insert into ul.staging_row (tenant_id, staging_id, row_no, raw) select b.tenant_id, v_id, x.n, x.v from jsonb_array_elements(p_rows) with ordinality x(v, n);
  insert into ul.staging_line (tenant_id, staging_id, line_no, source_rows, steps, line, dropped)
  select b.tenant_id, v_id, (x->>'n')::int, array[(x->>'r')::int], '{}', nullif(x->'line', 'null'::jsonb),
         case when x->'line' is null or jsonb_typeof(x->'line') = 'null' then x->>'d' end
  from jsonb_array_elements(lines) x;
  out := ul.stage_post(v_id, b.principal_id, b.application_id);
  return out || jsonb_build_object('file', btrim(p_file_name), 'rows', i);
end $$;

-- Pentatope's "Start mapping": an administrator maps codes from a file to members of the application's dimensions, kept in
-- the one mapping table (inbound, the FILE drop, source field = the dimension's code); a code mapped again replaces its
-- mapping from this commit on, and the old one stays in the record. p_mappings: [{dimension, code, member}], and for a
-- range "to" (6100 to 6199) or for a prefix "match": "prefix" (61).
create function ledger.save_file_mappings(p_mappings jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, ul, pg_temp as $$
declare b ul.login_binding := ul.bind_login(); v_sys int; v_tx bigint; x jsonb; d ul.dim_def; v_mid int; n int := 0; v_match text;
begin
  if not b.may_approve then raise exception 'only an administrator maps codes' using errcode = 'UL422'; end if;
  if jsonb_typeof(p_mappings) <> 'array' or jsonb_array_length(p_mappings) = 0 then raise exception 'no mappings to save' using errcode = 'UL422'; end if;
  select system_id into v_sys from ul.external_system where tenant_id = b.tenant_id and code = 'FILE';
  if v_sys is null then raise exception 'this organisation has no file drop for plan files' using errcode = 'UL422'; end if;
  v_tx := ul.begin_commit(b.principal_id, 'config', sha256(convert_to(p_mappings::text, 'UTF8')));
  for x in select * from jsonb_array_elements(p_mappings) loop
    -- a mapping belongs to the organisation's dimension, so every application that binds it reads the same one
    select * into d from ul.dim_def where tenant_id = b.tenant_id and code = x->>'dimension';
    if d.dim_id is null then raise exception 'no dimension % in the library', x->>'dimension' using errcode = 'UL422'; end if;
    if coalesce(btrim(x->>'code'), '') = '' then raise exception 'a mapping needs the file''s code' using errcode = 'UL422'; end if;
    select member_id into v_mid from ul.member where tenant_id = b.tenant_id and dim_id = d.dim_id and code = x->>'member';
    if v_mid is null then raise exception 'no member % in %', x->>'member', d.code using errcode = 'UL422'; end if;
    v_match := coalesce(nullif(x->>'match', ''), case when nullif(btrim(x->>'to'), '') is not null then 'range' else 'exact' end);
    if v_match not in ('exact', 'prefix', 'range') then raise exception 'a mapping matches a code exactly, by prefix or by range' using errcode = 'UL422'; end if;
    if v_match = 'range' and coalesce(btrim(x->>'to'), '') = '' then raise exception 'a range mapping needs where it ends' using errcode = 'UL422'; end if;
    if v_match = 'range' and (case when btrim(x->>'code') ~ '^\d+$' and btrim(x->>'to') ~ '^\d+$' then btrim(x->>'code')::numeric > btrim(x->>'to')::numeric
                                   else btrim(x->>'code') > btrim(x->>'to') end) then
      raise exception 'a range runs from % up, not down to %', btrim(x->>'code'), btrim(x->>'to') using errcode = 'UL422'; end if;
    update ul.mapping set tx_to = v_tx
     where tenant_id = b.tenant_id and direction = 'inbound' and system_id = v_sys and source_field = d.code and source_code = btrim(x->>'code')
       and match = v_match and coalesce(source_code_to, '') = case when v_match = 'range' then btrim(x->>'to') else '' end and tx_to is null;
    insert into ul.mapping (tenant_id, direction, system_id, target_dim_id, match, source_field, source_code, source_code_to, target_member_id, valid, tx_from)
    values (b.tenant_id, 'inbound', v_sys, d.dim_id, v_match, d.code, btrim(x->>'code'), case when v_match = 'range' then btrim(x->>'to') end, v_mid, '(,)', v_tx);
    n := n + 1;
  end loop;
  return jsonb_build_object('commit', v_tx, 'mappings', n);
end $$;

-- Pentatope's "Add mapping list first": the FILE drop's mappings as they stand, one row per file code (its dimension,
-- the member it maps to, when and by whom it was saved), and the members of every entity, account and other dimension
-- of the library, so the screen can change one or add a range. Anyone signed in reads it; only an administrator changes or ends a mapping.
create function ledger.file_mappings() returns jsonb
language plpgsql security definer set search_path = pg_catalog, ul, pg_temp as $$
declare b ul.login_binding := ul.bind_login(); v_sys int;
begin
  select system_id into v_sys from ul.external_system where tenant_id = b.tenant_id and code = 'FILE';
  return jsonb_build_object(
    'mappings', coalesce((select jsonb_agg(jsonb_build_object('dimension', d.code, 'code', m.source_code, 'match', m.match, 'to', m.source_code_to, 'member', t.code,
                                                            'since', m.tx_from, 'at', cl.at, 'by', p.display_name) order by d.code, m.source_code, m.match)
                          from ul.mapping m join ul.dim_def d on d.tenant_id = m.tenant_id and d.dim_id = m.target_dim_id
                          join ul.member t on t.tenant_id = m.tenant_id and t.member_id = m.target_member_id
                          join ul.commit_log cl on cl.tenant_id = m.tenant_id and cl.tx = m.tx_from
                          left join ul.principal p on p.tenant_id = cl.tenant_id and p.principal_id = cl.actor_id
                          where m.tenant_id = b.tenant_id and m.direction = 'inbound' and m.system_id = v_sys and m.tx_to is null), '[]'),
    'members', coalesce((select jsonb_object_agg(d.code, (select jsonb_agg(x.code order by x.code) from ul.member x
                                                          where x.tenant_id = d.tenant_id and x.dim_id = d.dim_id))
                         from ul.dim_def d where d.tenant_id = b.tenant_id and d.role in ('entity', 'account', 'custom') and ul.cleared(d.sensitivity)), '{}'),
    'may_change', b.may_approve);
end $$;

-- An administrator ends a file mapping: from this commit on the code has no match again, and the old mapping stays in
-- the record.
create function ledger.end_file_mapping(p_dimension text, p_code text, p_match text default 'exact', p_to text default null) returns jsonb
language plpgsql security definer set search_path = pg_catalog, ul, pg_temp as $$
declare b ul.login_binding := ul.bind_login(); v_sys int; v_tx bigint; n int;
begin
  if not b.may_approve then raise exception 'only an administrator maps codes' using errcode = 'UL422'; end if;
  select system_id into v_sys from ul.external_system where tenant_id = b.tenant_id and code = 'FILE';
  v_tx := ul.begin_commit(b.principal_id, 'config', sha256(convert_to(p_dimension || '|' || p_code, 'UTF8')));
  update ul.mapping m set tx_to = v_tx from ul.dim_def d
   where m.tenant_id = b.tenant_id and m.direction = 'inbound' and m.system_id = v_sys and m.tx_to is null
     and d.tenant_id = m.tenant_id and d.dim_id = m.target_dim_id and d.code = p_dimension and m.source_code = p_code
     and m.match = coalesce(p_match, 'exact') and coalesce(m.source_code_to, '') = coalesce(p_to, '');
  get diagnostics n = row_count;
  if n = 0 then raise exception 'no mapping for % %', p_dimension, p_code using errcode = 'UL422'; end if;
  return ledger.file_mappings();
end $$;

-- Pentatope's "Fill the load gaps": the plan files loaded into the caller's application, newest first (who, when, how
-- many numbers, and whether they were undone), and undoing one: every number the file posted is retracted with the
-- file's name as the reason, so each cell goes back by exactly what the file added; the load and its lineage stay in the
-- record, and the same file may then be loaded again.
create function ledger.recent_loads(p_limit int default 20) returns jsonb
language plpgsql security definer set search_path = pg_catalog, ul, pg_temp as $$
declare b ul.login_binding := ul.bind_login();
begin
  return coalesce((select jsonb_agg(x order by (x->>'tx')::bigint desc) from (
    select jsonb_build_object('load', lb.load_batch_id, 'file', sb.file_name, 'tx', lb.tx, 'at', cl.at, 'by', p.display_name,
             'numbers', (select count(*) from ul.staging_posting sp where sp.tenant_id = lb.tenant_id and sp.load_batch_id = lb.load_batch_id),
             'undone', not exists (select 1 from ul.staging_posting sp where sp.tenant_id = lb.tenant_id and sp.load_batch_id = lb.load_batch_id
                                     and not exists (select 1 from ul.claim_retraction q where q.tenant_id = sp.tenant_id and q.claim_id = sp.claim_id
                                                       and q.scenario_class = sp.scenario_class and q.fiscal_year = sp.fiscal_year))) x
    from ul.load_batch lb
    join ul.staging_batch sb on sb.tenant_id = lb.tenant_id and sb.file_hash = lb.file_hash and sb.system_id = lb.system_id
    join ul.commit_log cl on cl.tenant_id = lb.tenant_id and cl.tx = lb.tx
    left join ul.principal p on p.tenant_id = cl.tenant_id and p.principal_id = cl.actor_id
    where lb.tenant_id = b.tenant_id
      and exists (select 1 from ul.staging_posting sp join ul.claim c on c.tenant_id = sp.tenant_id and c.claim_id = sp.claim_id
                    and c.scenario_class = sp.scenario_class and c.fiscal_year = sp.fiscal_year
                  where sp.tenant_id = lb.tenant_id and sp.load_batch_id = lb.load_batch_id and c.application_id = b.application_id)
    order by lb.tx desc limit greatest(1, least(coalesce(p_limit, 20), 200))) y(x)), '[]');
end $$;

create function ledger.undo_load(p_load uuid) returns jsonb
language plpgsql security definer set search_path = pg_catalog, ul, pg_temp as $$
declare b ul.login_binding := ul.bind_login(); v_file text; v_ids jsonb; v_tx bigint; n int := 0; k int := 0;
begin
  select sb.file_name into v_file from ul.load_batch lb join ul.staging_batch sb on sb.tenant_id = lb.tenant_id and sb.file_hash = lb.file_hash
   and sb.system_id = lb.system_id where lb.tenant_id = b.tenant_id and lb.load_batch_id = p_load;
  if v_file is null then raise exception 'no load %', p_load using errcode = 'UL422'; end if;
  loop   -- in saves of at most the cells cap each (decision 114)
    select jsonb_agg(jsonb_build_object('claim_id', z.claim_id, 'reason', 'undo of the load of ' || v_file)), count(*) into v_ids, k from (
      select sp.claim_id from ul.staging_posting sp join ul.claim c on c.tenant_id = sp.tenant_id and c.claim_id = sp.claim_id
        and c.scenario_class = sp.scenario_class and c.fiscal_year = sp.fiscal_year
      where sp.tenant_id = b.tenant_id and sp.load_batch_id = p_load and c.application_id = b.application_id
        and not exists (select 1 from ul.claim_retraction q where q.tenant_id = sp.tenant_id and q.claim_id = sp.claim_id
                          and q.scenario_class = sp.scenario_class and q.fiscal_year = sp.fiscal_year)
      order by sp.claim_id limit ul.cells_cap()) z;
    exit when coalesce(k, 0) = 0;
    v_tx := ledger.submit(gen_random_uuid(), 'retract', v_ids);
    n := n + k;
  end loop;
  if n = 0 then raise exception 'the load of % is already undone, or is in another application', v_file using errcode = 'UL422'; end if;
  return jsonb_build_object('file', v_file, 'undone', n, 'commit', v_tx);
end $$;

create function ledger.create_dimension(p_code text) returns jsonb
language plpgsql security definer set search_path = pg_catalog, ul, pg_temp as $$
declare b ul.login_binding := ul.bind_login();
begin
  if not b.may_approve then raise exception 'only an administrator adds a dimension to the library'; end if;
  if p_code is null or p_code !~ '^[A-Za-z][A-Za-z0-9_]{0,40}$' then
    raise exception 'a dimension code is letters, digits or _ and starts with a letter'; end if;
  perform ul.library_dimension(p_code, 'custom');
  return ledger.library();
end $$;

create function ledger.link_dimension(p_application text, p_dimension text) returns jsonb
language plpgsql security definer set search_path = pg_catalog, ul, pg_temp as $$
declare b ul.login_binding := ul.bind_login(); v_app int; d ul.dim_def; v_slot smallint;
begin
  if not b.may_approve then raise exception 'only an administrator links a dimension to an application'; end if;
  select application_id into v_app from ul.application where tenant_id = b.tenant_id and code = p_application;
  if v_app is null then raise exception 'the organisation has no application coded %', p_application; end if;
  select * into d from ul.dim_def where tenant_id = b.tenant_id and code = p_dimension;
  if not found then raise exception 'the library has no dimension coded %', p_dimension; end if;
  if d.role = 'custom' then
    v_slot := (select min(s) from generate_series(1, 10) s
               where not exists (select 1 from ul.app_dimension x where x.tenant_id = b.tenant_id and x.application_id = v_app and x.slot = s));
    if v_slot is null then raise exception 'application % has no free claim column left (10 in use)', p_application; end if;
  end if;
  perform ul.bind_dimension(v_app, p_dimension, v_slot);
  update ul.app_dimension set primary_link_type_id = ul.library_tree(d.dim_id)   -- with its tree, as create_application binds
   where tenant_id = b.tenant_id and application_id = v_app and dim_id = d.dim_id;
  return ledger.library();
end $$;

-- Decision 238 (switching between applications): the applications a signed-in person may use and a switch between
-- them. An administrator (a login that may approve) may use every application of the organisation; anyone else only
-- the one their login is bound to, until the access model (stage 6) says otherwise. A switch moves the login's binding,
-- so every screen reads the new application from the next call, and the choice stays after a reload or sign-in.
create function ledger.my_applications() returns jsonb
language plpgsql security definer set search_path = pg_catalog, ul, pg_temp as $$
declare b ul.login_binding := ul.bind_login();
begin
  return jsonb_build_object(
    'current', (select a.code from ul.application a where a.tenant_id = b.tenant_id and a.application_id = b.application_id),
    'applications', coalesce((select jsonb_agg(jsonb_build_object('code', a.code, 'name', a.name) order by a.name)
                              from ul.application a where a.tenant_id = b.tenant_id and (b.may_approve or a.application_id = b.application_id)), '[]'));
end $$;

create function ledger.switch_application(p_code text) returns jsonb
language plpgsql security definer set search_path = pg_catalog, ul, pg_temp as $$
declare b ul.login_binding := ul.bind_login(); v_app int;
begin
  select application_id into v_app from ul.application where tenant_id = b.tenant_id and code = p_code;
  if v_app is null then raise exception 'the organisation has no application coded %', p_code; end if;
  if v_app <> b.application_id and not b.may_approve then
    raise exception 'you may use only the application your sign-in is bound to'; end if;
  update ul.login_binding set application_id = v_app where login_name = b.login_name;
  return ledger.my_applications();
end $$;
