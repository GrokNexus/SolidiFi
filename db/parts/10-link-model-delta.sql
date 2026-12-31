-- Universal Ledger vNext: platform link model. DRAFT delta against v2-draft.sql. PostgreSQL 16.
-- Status: design draft, 2026-12-18. Not adopted; v2-draft.sql, snapshot-design.md and snapshot-delta.sql
-- are unchanged. Read with link-model/DESIGN.md.
--
-- What this delta does
--   1. A fixed set of 10 platform link semantics (ul.link_semantic). Engines understand these and nothing else.
--   2. hierarchy becomes link_type: every relationship type (a rollup tree, CC -> function, position -> CC,
--      entity -> entity ownership, account -> reconciler) declares one semantic plus cardinality, weights,
--      cycles, endpoints, qualifier, sensitivity, how claims witness it (observed) and what a change touches.
--   3. One typed, weighted, bitemporal link table replaces edge, ownership, member_lineage and member-typed
--      attributes. Old names survive as views (v_edge, v_ownership, v_member_lineage) for the engines.
--   4. change_set: structure changes (reorg, acquisition, disposal, reclass, ownership) are staged as links,
--      previewed, approved by someone else against the preview they saw, then applied in one commit.
--   5. member_state: proposed -> ready -> active -> retired, with readiness checked from the link types.
--   6. dims can be 'derived' (no claim slot; members reached through links) and promoted to a slot later.
--   7. claim.book_id for multi-GAAP books (adjustment books roll up through an ordinary hierarchy).
--   8. Sensitivity on dims, attributes and link types; restrictive RLS on claim, link and member_attr.
--   9. Consolidation roles for the round-3 dividend difference line and the other difference lines.
-- Table count: 45 - edge - ownership - member_lineage + link + change_set + member_state = 45
-- (plus the global, read-only link_semantic registry, which is platform code, not tenant data).

set search_path = ul, public;

-- ===========================================================================================
-- 1. The platform semantics. Fixed, global, shipped with the engine. A tenant never adds one.
-- ===========================================================================================
-- The vocabulary of effects: each word names one part of the change-set impact preview. Global and fixed, like
-- the semantics. A link type declares which of these its changes can move; the preview computes only those parts.
create table ul.link_effect (
  code text primary key,
  preview_part text not null,          -- the part of Engine.preview this word gates
  meaning text not null);
create trigger link_effect_append_only before update or delete on ul.link_effect
  for each row execute function ul.append_only();
insert into ul.link_effect values
 ('eliminations', 'consolidation',  'consolidated balances, the consolidated entity set and elimination entries'),
 ('cta',          'cta_by_entity',  'currency translation adjustment by entity'),
 ('nci',          'nci',            'non-controlling interest in equity and income'),
 ('cfa',          'cash_flow',      'cash flow statement lines, including acquisitions and disposals net of cash'),
 ('mappings',     'derived',        'totals re-keyed through a path of links (segment, function, region views)'),
 ('statements',   'statement',      'statement lines of a presentation tree'),
 ('claims',       'claims_touching','actual claims booked on the members the change touches (shown, never moved)'),
 ('plans',        'claims_touching','plan and forecast claims booked on the members the change touches (shown, never moved)'),
 ('journals',     'journals',       'journals that move claims booked under the old structure'),
 ('allocations',  'allocations',    'what each allocation rule over the changed links would land, by receiver'),
 ('security',     'access',         'access granted or removed through responsibility links and hierarchies'),
 ('checks',       'checks',         'findings the change would raise or clear'),
 ('definitions',  'definitions',    'definitions that reference the members the change touches'),
 ('workflow',     'workflow',       'critical path of dependency graphs and what depends on the members touched');

create table ul.link_semantic (
  code text primary key,
  from_kinds text[] not null,          -- member | definition
  to_kinds text[] not null,            -- member | principal | definition
  same_dim bool not null,              -- both ends in one dimension (hierarchy, lineage)
  max_per_from smallint,               -- what the semantic forces (1) or allows (null = many)
  weights text[] not null,             -- weight policies a type of this semantic may choose
  cycles text not null check (cycles in ('forbidden','allowed')),
  engines text[] not null,             -- which engines act on links of this semantic
  meaning text not null,
  -- what a change of a link of this semantic can move, in the words of ul.link_effect. A link type inherits this
  -- set or narrows it; it can never widen it. The impact preview computes only the parts these words name.
  effects text[] not null);
create trigger link_semantic_append_only before update or delete on ul.link_semantic
  for each row execute function ul.append_only();

insert into ul.link_semantic values
 ('hierarchy',     '{member}', '{member}', true,  1,    '{sign_share}',            'forbidden',
  '{aggregation,security_inheritance,elimination_lcp,statements}',
  'child rolls up into parent; weight is sign and share', '{eliminations,cta,nci,cfa,mappings,statements,claims,plans,security,checks,definitions}'),
 ('ownership',     '{member}', '{member}', false, null, '{fraction}',              'forbidden',
  '{consolidation,nci,elimination_lcp,impact}',
  'investee (from) is held by investor (to); weight = economic share; props voting, method', '{eliminations,cta,nci,cfa,journals,claims,checks,definitions}'),
 ('mapping',       '{member}', '{member}', false, 1,    '{none}',                  'forbidden',
  '{derived_dimension,plan_grain,statements,checks}',
  'each from member classifies into exactly one to member at a date (CC -> function, entity -> segment)', '{mappings,claims,plans,journals,eliminations,security,checks,definitions,allocations}'),
 ('assignment',    '{member}', '{member,principal}', false, null, '{sum_to_one}',  'forbidden',
  '{derived_dimension,workforce,checks}',
  'a resource is spread over homes with shares that sum to 1 at every date (position -> CC 60/40)', '{mappings,claims,plans,checks,security,definitions,allocations}'),
 ('allocation',    '{member}', '{member}', false, null, '{sum_to_one,driver}',     'allowed',
  '{allocation,impact}',
  'cost flows from sender to receivers by fixed shares or by a driver read from claims; cycles solved reciprocally', '{allocations,plans,journals,checks,definitions}'),
 ('membership',    '{member}', '{member}', false, null, '{none}',                  'allowed',
  '{checks,security,scope}',
  'member belongs to a group, many to many (entity in a tax group, account in a review scope)', '{mappings,security,checks,definitions}'),
 ('equivalence',   '{member}', '{member,principal}', false, 1, '{none}',           'forbidden',
  '{elimination_pairing,identity}',
  'the same real thing seen from two dimensions (counterparty IC_X is entity X; person member is principal)', '{eliminations,cta,nci,security,checks,definitions,mappings}'),
 ('responsibility','{member}', '{principal}', false, null, '{none}',               'forbidden',
  '{security,workflow,segregation_of_duties}',
  'a person answers for a member, optionally qualified by a second member (account x entity -> preparer)', '{security,checks,definitions,workflow}'),
 ('dependency',    '{member,definition}', '{member,definition}', false, null, '{none}', 'forbidden',
  '{impact,critical_path}',
  'from needs to (a close task needs another; a control covers an account)', '{workflow,checks,definitions}'),
 ('lineage',       '{member}', '{member}', true,  null, '{sum_to_one}',            'forbidden',
  '{restatement,history,impact}',
  'from was succeeded by to from a date (rename, merge, split); shares say how history moves', '{mappings,claims,plans,journals,eliminations,checks,definitions}');

-- ===========================================================================================
-- 2. hierarchy becomes link_type
-- ===========================================================================================
alter table hierarchy rename to link_type;
alter table link_type rename column hierarchy_id to link_type_id;
alter table link_type rename column dim_id to from_dim_id;
alter table link_type rename column kind to purpose;          -- free label: legal, management, statutory ...
alter table link_type drop constraint hierarchy_kind_check;
alter table link_type alter column purpose drop not null;
alter table link_type alter column from_dim_id drop not null;  -- null when links start at definitions
alter table model_dimension rename column hierarchy_id to link_type_id;
alter table definition_ref rename column to_hierarchy_id to to_link_type_id;
alter table ul_cache.hierarchy_closure rename column hierarchy_id to link_type_id;

alter table link_type
  add column application_id int,
  add column semantic text references ul.link_semantic,
  add column from_kind text not null default 'member' check (from_kind in ('member','definition')),
  add column to_kind text not null default 'member' check (to_kind in ('member','principal','definition')),
  add column to_dim_id int,
  add column qualifier_dim_id int,                     -- a second subject (account x ENTITY -> preparer)
  add column max_per_from smallint check (max_per_from > 0),   -- 1 = at most one per from (per qualifier) per date
  add column min_per_from smallint not null default 0 check (min_per_from in (0,1)),  -- 1 = coverage required
  add column max_per_to smallint check (max_per_to > 0),
  add column weights text,
  add column cycles text,
  add column sensitivity text not null default 'none' check (sensitivity in ('none','internal','personal','restricted')),
  add column owner text not null default 'tenant' check (owner in ('vendor','tenant')),
  add column props_required text[] not null default '{}',
  add column observed jsonb,                           -- how claims witness this link (declared vs observed)
  add column effects text[] not null default '{}',     -- what a change of this type can move in the preview: empty on
                                                       -- declaration = the semantic's set; otherwise a subset of it
  -- v3: who may change links of this type once the tenant is live. 'change_set' = only an approved change set
  -- (ownership in the default pack); 'free' = master-data maintenance.
  add column change_control text not null default 'free' check (change_control in ('free','change_set')),
  -- v3: the driver of a 'driver' link type is declared once, here (it used to be repeated on every link)
  add column driver_account_id int,
  -- v3: the structure graph holds meaning, never figures. A prop whose value is a number is refused unless its
  -- key is declared here (ownership's voting share is structure; an amount on a link is not).
  add column numeric_props text[] not null default '{}',
  -- v3 (decision 74): whether links of this type decide which plan combinations are valid. 'auto': yes when the
  -- semantic says where a member belongs (mapping, assignment, membership) and both ends are booked dimensions;
  -- 'on': also an allocation (a member is planned only where it is allocated); 'off': never (a pack narrows a rule
  -- that says something else, such as an operator that is not where the cost is booked); 'allow': the type holds
  -- exceptions to the rules between its two dimensions (a membership, changed only through an approved change set,
  -- every link dated with an end).
  add column input_check text not null default 'auto' check (input_check in ('auto','on','off','allow')),
  add column created_tx bigint;
alter table link_type
  add constraint link_type_app_fk foreign key (tenant_id, application_id) references application,
  add constraint link_type_to_dim_fk foreign key (tenant_id, to_dim_id) references dim,
  add constraint link_type_qual_dim_fk foreign key (tenant_id, qualifier_dim_id) references dim,
  add constraint link_type_created_fk foreign key (tenant_id, created_tx) references commit_log,
  add constraint link_type_driver_fk foreign key (tenant_id, driver_account_id) references member,
  add constraint link_type_weights check (weights in ('none','sign_share','fraction','sum_to_one','driver')),
  add constraint link_type_cycles check (cycles in ('forbidden','allowed')),
  add constraint link_type_ends check ((from_kind = 'member') = (from_dim_id is not null)
                                   and (to_kind = 'member') = (to_dim_id is not null));
alter table link_type drop constraint hierarchy_tenant_id_dim_id_code_key;
create unique index link_type_code on link_type (tenant_id, application_id, code);

-- A link type must honour its semantic. Checked once, when the type is declared.
create function ul.link_type_check() returns trigger language plpgsql as $$
declare s ul.link_semantic; fd ul.dim; td ul.dim;
begin
  select * into s from ul.link_semantic where code = new.semantic;
  if not found then raise exception 'link type % needs one of the platform semantics', new.code; end if;
  if new.application_id is null then raise exception 'link type % needs an application', new.code; end if;
  if not (new.from_kind = any (s.from_kinds)) or not (new.to_kind = any (s.to_kinds)) then
    raise exception '% links run % -> %, not % -> %', s.code, s.from_kinds, s.to_kinds, new.from_kind, new.to_kind; end if;
  if s.same_dim and new.to_dim_id is distinct from new.from_dim_id then
    raise exception '% links stay inside one dimension', s.code; end if;
  if s.max_per_from = 1 and new.max_per_from is distinct from 1 then
    raise exception '% links allow at most one per from member per date', s.code; end if;
  new.weights := coalesce(new.weights, s.weights[1]);
  if not (new.weights = any (s.weights)) then
    raise exception '% links take weights %, not %', s.code, s.weights, new.weights; end if;
  -- effects: inherit the semantic's set, or narrow it; never widen (a mapping change can never move CTA)
  if new.effects is null or cardinality(new.effects) = 0 then new.effects := s.effects;
  elsif not (new.effects <@ s.effects) then
    raise exception 'link type % may narrow its % effects %, not add %', new.code, s.code, s.effects,
      array(select unnest(new.effects) except select unnest(s.effects));
  end if;
  new.cycles := coalesce(new.cycles, s.cycles);
  if s.cycles = 'forbidden' and new.cycles <> 'forbidden' then
    raise exception '% links cannot form cycles', s.code; end if;
  if new.semantic = 'ownership' then new.props_required := array(select distinct unnest(new.props_required || '{method,voting}'::text[])); end if;
  if new.semantic = 'ownership' then new.numeric_props := array(select distinct unnest(new.numeric_props || '{voting}'::text[])); end if;
  if new.weights = 'driver' and new.driver_account_id is null then
    raise exception 'driver link type % needs its driver account, declared once on the type', new.code; end if;
  if new.semantic = 'equivalence' then new.max_per_to := 1; end if;
  if new.from_dim_id is not null then
    select * into fd from ul.dim where tenant_id = new.tenant_id and dim_id = new.from_dim_id and application_id = new.application_id;
    if not found then raise exception 'from dimension is not bound in this application'; end if;   -- decision 238
  end if;
  if new.to_dim_id is not null then
    select * into td from ul.dim where tenant_id = new.tenant_id and dim_id = new.to_dim_id and application_id = new.application_id;
    if not found then raise exception 'to dimension is not bound in this application'; end if;
  end if;
  if new.semantic = 'ownership' and (fd.role <> 'entity' or td.role <> 'entity') then
    raise exception 'ownership links run entity -> entity'; end if;
  -- a link that names a person (an identity dimension at either end, or a principal) is personal data;
  -- a dim whose claims are sensitive (pay by position) does not make its structure links sensitive
  if (coalesce(fd.identity,false) or coalesce(td.identity,false)) and new.sensitivity in ('none','internal') then
    new.sensitivity := 'personal'; end if;
  return new;
end $$;
create trigger link_type_check before insert or update of effects on link_type for each row execute function ul.link_type_check();
-- after declaration only the operational settings may move; the semantic and the ends never do
create trigger link_type_columns before update or delete on link_type
  for each row execute function ul.only_columns('min_per_from', 'sensitivity', 'observed', 'effects', 'purpose', 'change_control', 'input_check');

-- Decision 74: what input_check may say for a semantic. Only a type that says where a member belongs can constrain
-- plan input; an exception type is a dated membership changed only through a change set, and stays one.
create function ul.link_type_input_check() returns trigger language plpgsql as $$
begin
  if new.input_check = 'on' and new.semantic not in ('mapping', 'assignment', 'membership', 'allocation') then
    raise exception 'link type %: a % link says nothing about where a member is booked, so it cannot constrain plan input', new.code, new.semantic; end if;
  if new.input_check = 'allow' and (new.semantic <> 'membership' or new.change_control <> 'change_set' or new.from_kind <> 'member' or new.to_kind <> 'member') then
    raise exception 'link type %: an exception type is a membership between members, changed only through a change set', new.code; end if;
  if tg_op = 'UPDATE' and (old.input_check = 'allow') <> (new.input_check = 'allow') then
    raise exception 'link type %: a type cannot become or stop being an exception type', new.code; end if;
  return new;
end $$;
create trigger link_type_input_check before insert or update of input_check, change_control on link_type
  for each row execute function ul.link_type_input_check();

-- ===========================================================================================
-- 3. dims: derived dimensions, the book role, sensitivity; promotion of a derived dim to a slot
-- ===========================================================================================
alter table dim drop constraint dim_role_check;
alter table dim add constraint dim_role_check
  check (role in ('entity','account','flow','origin','counterparty','book','custom','derived'));
drop index dim_one_conformed_role;
create unique index dim_one_conformed_role on dim (tenant_id, application_id, role) where role not in ('custom','derived');
alter table dim add column sensitivity text not null default 'none'
  check (sensitivity in ('none','internal','personal','restricted'));   -- of the claims booked on this dim
alter table dim add column identity boolean not null default false;     -- members are natural persons
drop trigger dim_append_only on dim;
create function ul.dim_guard() returns trigger language plpgsql as $$
begin
  if tg_op = 'DELETE' then raise exception 'dims are never deleted'; end if;
  if (to_jsonb(new) - 'role' - 'slot' - 'sensitivity') <> (to_jsonb(old) - 'role' - 'slot' - 'sensitivity') then
    raise exception 'only role, slot and sensitivity of a dim may change'; end if;
  if new.role <> old.role and not (old.role = 'derived' and new.role = 'custom') then
    raise exception 'a dim can only be promoted from derived to custom (booked)'; end if;
  if old.slot is not null and new.slot is distinct from old.slot then raise exception 'a slot never moves'; end if;
  if new.sensitivity <> old.sensitivity and old.sensitivity in ('personal','restricted') then
    raise exception 'sensitivity can be raised, never lowered'; end if;
  return new;
end $$;
create trigger dim_guard before update or delete on dim for each row execute function ul.dim_guard();

-- ===========================================================================================
-- 4. The link table (replaces edge, ownership, member_lineage and member-typed attributes)
-- ===========================================================================================
create table link (
  tenant_id uuid not null, link_id bigint generated always as identity,
  link_type_id int not null,
  from_member_id int, from_definition_id uuid,
  qualifier_member_id int,
  to_member_id int, to_principal_id uuid, to_definition_id uuid,
  weight numeric(18,9) not null default 1,
  props jsonb not null default '{}',
  sort smallint not null default 0,
  valid daterange not null,                       -- day-level business dates
  tx_from bigint not null, tx_to bigint,
  tx int8range generated always as (int8range(tx_from, tx_to)) stored,
  change_set_id uuid,                             -- not null = staged in a change set, invisible to main reads
  cs_op text check (cs_op in ('add','end')),
  ends_link_id bigint,
  -- copied from the link type on insert so constraints and RLS need no join
  one_per_from bool not null default false, one_per_to bool not null default false,
  shares_sum_to_one bool not null default false,   -- copied from the link type, so only split links queue the share check
  sensitivity text not null default 'none',
  primary key (tenant_id, link_id),
  foreign key (tenant_id, link_type_id) references link_type,
  foreign key (tenant_id, from_member_id) references member, foreign key (tenant_id, from_definition_id) references definition,
  foreign key (tenant_id, qualifier_member_id) references member,
  foreign key (tenant_id, to_member_id) references member, foreign key (tenant_id, to_principal_id) references principal,
  foreign key (tenant_id, to_definition_id) references definition,
  foreign key (tenant_id, tx_from) references commit_log,
  foreign key (tenant_id, ends_link_id) references link,
  check (num_nonnulls(from_member_id, from_definition_id) = 1),
  check (num_nonnulls(to_member_id, to_principal_id, to_definition_id) = 1),
  check ((change_set_id is null) = (cs_op is null)),
  check ((cs_op = 'end') = (ends_link_id is not null)),
  check (not isempty(valid)),
  -- the same pair is never linked twice at once
  exclude using gist (tenant_id with =, link_type_id with =, (coalesce(from_member_id, 0)) with =,
    (coalesce(from_definition_id, '00000000-0000-0000-0000-000000000000'::uuid)) with =,
    (coalesce(qualifier_member_id, 0)) with =, (coalesce(to_member_id, 0)) with =,
    (coalesce(to_principal_id, '00000000-0000-0000-0000-000000000000'::uuid)) with =,
    (coalesce(to_definition_id, '00000000-0000-0000-0000-000000000000'::uuid)) with =,
    valid with &&, tx with &&) where (change_set_id is null),
  -- cardinality: one parent, one function, one operator ... per from member (and qualifier) per date
  exclude using gist (tenant_id with =, link_type_id with =, from_member_id with =, (coalesce(qualifier_member_id, 0)) with =,
    valid with &&, tx with &&) where (one_per_from and change_set_id is null),
  exclude using gist (tenant_id with =, link_type_id with =, to_member_id with =, valid with &&, tx with &&)
    where (one_per_to and change_set_id is null and to_member_id is not null),
  exclude using gist (tenant_id with =, link_type_id with =, to_principal_id with =, valid with &&, tx with &&)
    where (one_per_to and change_set_id is null and to_principal_id is not null));
create index link_from on link (tenant_id, link_type_id, from_member_id) where change_set_id is null;
create index link_to on link (tenant_id, link_type_id, to_member_id) where change_set_id is null;
-- Any-type traversal (graph questions: what is connected to this member, what does a change touch)
create index link_any_from on link (tenant_id, from_member_id) where change_set_id is null and tx_to is null;
create index link_any_to on link (tenant_id, to_member_id) where change_set_id is null and tx_to is null;
create index link_principal on link (tenant_id, to_principal_id) where to_principal_id is not null;
create index link_cs on link (tenant_id, change_set_id) where change_set_id is not null;
create index link_tx on link (tenant_id, tx_from);

-- Endpoints, weights, props and cycles, against the type's declaration.
create function ul.link_prepare() returns trigger language plpgsql as $$
declare t ul.link_type; fdim int; tdim int; qdim int; k text; cyc bool;
begin
  select * into t from ul.link_type where tenant_id = new.tenant_id and link_type_id = new.link_type_id;
  new.one_per_from := coalesce(t.max_per_from = 1, false);
  new.one_per_to := coalesce(t.max_per_to = 1, false);
  new.shares_sum_to_one := (t.weights = 'sum_to_one');
  new.sensitivity := t.sensitivity;
  if t.from_kind = 'member' then
    if new.from_member_id is null then raise exception '% links start at a member', t.code; end if;
    select dim_id into fdim from ul.member where tenant_id = new.tenant_id and member_id = new.from_member_id;
    if fdim <> t.from_dim_id then raise exception '% links start in dim %, member % is in dim %', t.code, t.from_dim_id, new.from_member_id, fdim; end if;
  elsif new.from_definition_id is null then raise exception '% links start at a definition', t.code; end if;
  if t.to_kind = 'member' then
    if new.to_member_id is null then raise exception '% links end at a member', t.code; end if;
    select dim_id into tdim from ul.member where tenant_id = new.tenant_id and member_id = new.to_member_id;
    if tdim <> t.to_dim_id then raise exception '% links end in dim %, member % is in dim %', t.code, t.to_dim_id, new.to_member_id, tdim; end if;
  elsif t.to_kind = 'principal' and new.to_principal_id is null then raise exception '% links end at a principal', t.code;
  elsif t.to_kind = 'definition' and new.to_definition_id is null then raise exception '% links end at a definition', t.code; end if;
  if t.qualifier_dim_id is null and new.qualifier_member_id is not null then
    raise exception '% links take no qualifier', t.code; end if;
  if t.qualifier_dim_id is not null then
    select dim_id into qdim from ul.member where tenant_id = new.tenant_id and member_id = new.qualifier_member_id;
    if qdim is distinct from t.qualifier_dim_id then raise exception '% links need a qualifier in dim %', t.code, t.qualifier_dim_id; end if;
  end if;
  if new.from_member_id = new.to_member_id then raise exception 'a member cannot link to itself'; end if;
  case t.weights
    when 'none'       then if new.weight <> 1 then raise exception '% links carry no weight', t.code; end if;
    when 'sign_share' then if new.weight = 0 or abs(new.weight) > 1 then raise exception '% weight must be a sign and share in [-1,1]', t.code; end if;
    when 'fraction'   then if new.weight <= 0 or new.weight > 1 then raise exception '% weight must be in (0,1]', t.code; end if;
    when 'sum_to_one' then if new.weight <= 0 or new.weight > 1 then raise exception '% weight must be a share in (0,1]', t.code; end if;
    when 'driver'     then if new.weight <> 1 then raise exception '% weights come from the driver, not the link', t.code; end if;
  end case;
  foreach k in array t.props_required loop
    if not new.props ? k then raise exception '% links need property %', t.code, k; end if;
  end loop;
  -- decision 74: an exception to the plan combination rules lapses; it never stands open-ended
  if t.input_check = 'allow' and upper_inf(new.valid) then
    raise exception '% links are exceptions to the plan combination rules and need an end date', t.code; end if;
  -- meaning, never figures: a number on a link is structure only where the type declares it (a voting share)
  select key into k from jsonb_each(new.props) where jsonb_typeof(value) = 'number' and not key = any (t.numeric_props) limit 1;
  if k is not null then
    raise exception '% links hold structure, not figures: property % is a number the type does not declare', t.code, k; end if;
  if new.props ? 'nci_measurement' and not (new.props->>'nci_measurement' in ('proportionate','full')) then
    raise exception 'nci_measurement is proportionate or full'; end if;
  if t.semantic = 'ownership' then
    if not (new.props->>'method' in ('full','equity','proportional','none')) then raise exception 'ownership method must be full, equity, proportional or none'; end if;
    if (new.props->>'voting')::numeric not between 0 and 1 then raise exception 'voting share must be in [0,1]'; end if;
  end if;
  -- cycles are checked once per statement (link_cycles below), so a bulk load walks each tree once
  return new;
end $$;
create trigger link_prepare before insert on link for each row execute function ul.link_prepare();

-- Cycles where a link type forbids them, checked once per statement for every row it inserted.
-- Only main-line links; staged links are checked when their change set applies (they insert as main-line rows then).
-- A row-level walk was re-planned per row and, with stale statistics, read the whole link type each time:
-- a 50k-CC load took longer than 11 minutes. The walk intersects validity ranges, so two links that never
-- overlap in time cannot form a cycle. It reads every link whatever the caller's clearance: a cycle through a
-- link the caller cannot see is still a cycle.
create function ul.link_cycle_check() returns trigger language plpgsql as $$
-- v3 (2026-12-18, coverage gap G12): the walk goes one level at a time over a frontier table that is analysed
-- before each step, so every step is planned for its real size: a few index lookups when the frontier is small,
-- a hash join when it is large. The single recursive query it replaces had to pick one plan for every depth;
-- with nested loops off for a bulk statement it hash-joined the whole link table at each of 301 levels of a
-- 301-link ring (82 to 110 s at 50k cost centres).
declare bad record; n int; depth int := 0; v_caller text := coalesce(nullif(current_setting('ul.clearance', true), ''), 'internal');
begin
  if not exists (select 1 from new_links n join ul.link_type lt on lt.tenant_id = n.tenant_id and lt.link_type_id = n.link_type_id
                 where lt.cycles = 'forbidden' and lt.from_dim_id = lt.to_dim_id and n.change_set_id is null) then return null; end if;
  perform set_config('ul.clearance', 'restricted', true);
  create temp table if not exists _cyc_front (tenant_id uuid, link_type_id int, start int, m int, valid daterange) on commit drop;
  create temp table if not exists _cyc_next (tenant_id uuid, link_type_id int, start int, m int, valid daterange) on commit drop;
  truncate _cyc_front;
  insert into _cyc_front
  select distinct n.tenant_id, n.link_type_id, n.from_member_id, n.to_member_id, n.valid
  from new_links n join ul.link_type lt on lt.tenant_id = n.tenant_id and lt.link_type_id = n.link_type_id
  where lt.cycles = 'forbidden' and lt.from_kind = 'member' and lt.to_kind = 'member' and lt.from_dim_id = lt.to_dim_id
    and n.change_set_id is null and n.tx_to is null and n.to_member_id is not null;
  loop
    select (select code from ul.link_type where tenant_id = f.tenant_id and link_type_id = f.link_type_id) code, f.start
      into bad from _cyc_front f where f.m = f.start limit 1;
    exit when bad.start is not null or depth >= 1000;
    analyze _cyc_front;
    truncate _cyc_next;
    execute $w$ insert into _cyc_next
      select distinct f.tenant_id, f.link_type_id, f.start, l.to_member_id, f.valid * l.valid
      from _cyc_front f join ul.link l on l.tenant_id = f.tenant_id and l.link_type_id = f.link_type_id and l.from_member_id = f.m
      where l.tx_to is null and l.change_set_id is null and l.to_member_id is not null and l.valid && f.valid $w$;
    get diagnostics n = row_count;
    exit when n = 0;
    truncate _cyc_front;
    insert into _cyc_front select * from _cyc_next;
    depth := depth + 1;
  end loop;
  perform set_config('ul.clearance', v_caller, true);
  if bad.start is not null then raise exception '% would form a cycle through member %', bad.code, bad.start; end if;
  return null;
end $$;
create trigger link_cycles after insert on link referencing new table as new_links
  for each statement execute function ul.link_cycle_check();

-- Shares that must sum to one are checked at commit, so a split can be written row by row.
-- Two parts. After each statement, the (type, from member, qualifier) keys it wrote are noted in a temp table.
-- At commit the first queued check reads every noted key in one set-based query and empties the table, so every
-- later check finds nothing to do. (A per-row check at commit was quadratic: its plan, made while the table was
-- small, walked every link of the type through the exclusion index for each row, and a 40,000-position load sat
-- in COMMIT for minutes.)
create function ul.link_weights_note() returns trigger language plpgsql as $$
begin
  create temp table if not exists _weights_pending (tenant_id uuid, link_type_id int, from_member_id int, qualifier int)
    on commit delete rows;
  insert into _weights_pending
  select distinct n.tenant_id, n.link_type_id, n.from_member_id, coalesce(n.qualifier_member_id, 0)
  from new_links n where n.shares_sum_to_one and n.change_set_id is null;
  return null;
end $$;
create trigger link_weights_note after insert on link referencing new table as new_links
  for each statement execute function ul.link_weights_note();
create trigger link_weights_note_upd after update on link referencing new table as new_links
  for each statement execute function ul.link_weights_note();

create function ul.link_weights_check() returns trigger language plpgsql as $$
declare bad record; n int; v_caller text := coalesce(nullif(current_setting('ul.clearance', true), ''), 'internal');
begin
  if to_regclass('pg_temp._weights_pending') is null then return null; end if;
  select count(*) into n from _weights_pending;
  if n = 0 then return null; end if;
  perform set_config('ul.clearance', 'restricted', true);
  analyze _weights_pending;
  if n > 200 then perform set_config('enable_nestloop', 'off', true); end if;
  execute $q$
    with k as (select distinct * from _weights_pending),
    peers as (
      select l.link_type_id, l.from_member_id, coalesce(l.qualifier_member_id, 0) q, l.weight, l.valid
      from ul.link l join k on k.tenant_id = l.tenant_id and k.link_type_id = l.link_type_id
        and k.from_member_id = l.from_member_id and k.qualifier = coalesce(l.qualifier_member_id, 0)
      where l.tx_to is null and l.change_set_id is null),
    pts as (select distinct link_type_id, from_member_id, q, coalesce(lower(valid), '-infinity'::date) d from peers)
    select pts.link_type_id, pts.from_member_id, pts.d, sum(p.weight) s
    from pts join peers p on p.link_type_id = pts.link_type_id and p.from_member_id = pts.from_member_id and p.q = pts.q
      and p.valid @> pts.d
    group by 1, 2, 3 having sum(p.weight) <> 1 limit 1 $q$ into bad;
  truncate _weights_pending;
  perform set_config('ul.clearance', v_caller, true);
  if n > 200 then perform set_config('enable_nestloop', 'on', true); end if;
  if bad.from_member_id is not null then
    raise exception 'shares of member % on % sum to % at %, not 1', bad.from_member_id,
      (select code from ul.link_type where tenant_id = ul.t() and link_type_id = bad.link_type_id), bad.s, bad.d;
  end if;
  return null;
end $$;
-- Queued only for links whose type splits by shares: queuing it for every link cost about 1 ms a link at commit
-- (90 of the 97 seconds of an 88k-link load).
create constraint trigger link_weights after insert or update on link deferrable initially deferred
  for each row when (new.shares_sum_to_one and new.change_set_id is null) execute function ul.link_weights_check();

-- Main-line links are closed, never edited. Staged links are dropped while their change set is a draft.
create function ul.link_guard() returns trigger language plpgsql as $$
declare st text;
begin
  if old.change_set_id is not null then
    select status into st from ul.change_set where tenant_id = old.tenant_id and change_set_id = old.change_set_id;
    if tg_op = 'DELETE' and st = 'draft' then return old; end if;
    raise exception 'staged links change only while their change set is a draft (delete and stage again)';
  end if;
  if tg_op = 'DELETE' then raise exception 'links are never deleted; close them'; end if;
  if old.tx_to is not null or new.tx_to is null
     or ul.strip_generated(tg_relid, to_jsonb(new) - 'tx_to') <> ul.strip_generated(tg_relid, to_jsonb(old) - 'tx_to') then
    raise exception 'links can only be closed by setting tx_to'; end if;
  if new.tx_to <= new.tx_from then raise exception 'tx_to must be after tx_from on link'; end if;
  return new;
end $$;
create trigger link_guard before update or delete on link for each row execute function ul.link_guard();

-- ===========================================================================================
-- 5. Old tables become views over link
-- ===========================================================================================
drop table edge;
drop table ownership;
drop table member_lineage;

create view v_edge with (security_invoker = true) as
select l.tenant_id, l.link_type_id as hierarchy_id, l.from_member_id as child_id, l.to_member_id as parent_id,
       l.weight, l.sort, l.valid, l.tx_from, l.tx_to, l.tx
from link l join link_type t on t.tenant_id = l.tenant_id and t.link_type_id = l.link_type_id
where t.semantic = 'hierarchy' and l.change_set_id is null;

create view v_ownership with (security_invoker = true) as
select l.tenant_id, l.to_member_id as parent_entity_id, l.from_member_id as child_entity_id,
       l.weight as economic_pct, (l.props->>'voting')::numeric as voting_pct, l.props->>'method' as method,
       l.valid, l.tx_from, l.tx_to, l.tx, t.code as link_type
from link l join link_type t on t.tenant_id = l.tenant_id and t.link_type_id = l.link_type_id
where t.semantic = 'ownership' and l.change_set_id is null;

create view v_member_lineage with (security_invoker = true) as
select l.tenant_id, l.from_member_id, l.to_member_id, l.props->>'kind' as kind, l.weight,
       lower(l.valid) as valid_from, l.tx_from as tx
from link l join link_type t on t.tenant_id = l.tenant_id and t.link_type_id = l.link_type_id
where t.semantic = 'lineage' and l.change_set_id is null and l.tx_to is null;

-- Member-typed attributes become mapping links. Existing attribute definitions keep working for
-- text, number, date, bool and list values.
alter table attr_definition add constraint attr_definition_no_member check (data_type <> 'member') not valid;
alter table attr_definition add column sensitivity text not null default 'none'
  check (sensitivity in ('none','internal','personal','restricted'));
alter table member_attr add column sensitivity text not null default 'none';
create or replace function ul.member_attr_check() returns trigger language plpgsql as $$
declare a ul.attr_definition;
begin
  select * into a from ul.attr_definition where tenant_id = new.tenant_id and attr_id = new.attr_id;
  if a.data_type = 'member' then raise exception 'member-valued attributes are mapping links now (attribute %)', a.code; end if;
  if new.model_id is not null and not a.per_model then
    raise exception 'attribute % is not per model', a.code; end if;
  if a.data_type = 'list' and not (a.allowed @> jsonb_build_array(new.value)) then
    raise exception 'value % is not allowed for %', new.value, a.code; end if;
  new.sensitivity := ul.greatest_sensitivity(a.sensitivity,
    (select case when d.identity then 'personal' else 'none' end from ul.member m join ul.dim d on d.tenant_id = m.tenant_id and d.dim_id = m.dim_id
     where m.tenant_id = new.tenant_id and m.member_id = new.member_id));
  return new;
end $$;

-- ===========================================================================================
-- 6. Sensitivity: one ordered scale, one session clearance, restrictive policies
-- ===========================================================================================
create function ul.sensitivity_rank(s text) returns int language sql immutable parallel safe as $$
  select case s when 'none' then 0 when 'internal' then 1 when 'personal' then 2 when 'restricted' then 3 end $$;
create function ul.greatest_sensitivity(a text, b text) returns text language sql immutable as $$
  select case when ul.sensitivity_rank(coalesce(a,'none')) >= ul.sensitivity_rank(coalesce(b,'none')) then coalesce(a,'none') else b end $$;
-- the app sets ul.clearance per transaction from the person's roles; unset = internal
-- parallel safe (decision 85), as ul.t(): it reads a setting only
create function ul.cleared(s text) returns bool language sql stable parallel safe as $$
  select ul.sensitivity_rank(s) <= ul.sensitivity_rank(coalesce(nullif(current_setting('ul.clearance', true), ''), 'internal')) $$;

create policy link_sensitivity on link as restrictive using (ul.cleared(sensitivity)) with check (true);
create policy member_attr_sensitivity on member_attr as restrictive using (ul.cleared(sensitivity)) with check (true);

-- ===========================================================================================
-- 7. Claims: book, sensitivity
-- ===========================================================================================
alter table claim add column book_id int;                        -- null = the primary ledger
alter table claim add column sensitivity text not null default 'none';
create policy claim_sensitivity on claim as restrictive using (ul.cleared(sensitivity)) with check (true);
-- Decision 69: ten custom slots, d1..d10, so an application with more than six booked custom dimensions (a pack
-- that uses all six, plus a customer's own) keeps every one in a column that totals, checks, consolidation reads
-- and drill-through see. Slots stay fixed per application. A plan-only tag that nothing totals stays an attribute.
alter table claim add column d7 int, add column d8 int, add column d9 int, add column d10 int;
alter table cell_value add column d7 int, add column d8 int, add column d9 int, add column d10 int;
alter table work_item add column d7 int, add column d8 int, add column d9 int, add column d10 int;
alter table dim drop constraint dim_slot_check, add constraint dim_slot_check check (slot between 1 and 10);
alter table cell_value drop constraint cell_value_tenant_id_scenario_id_period_id_entity_id_accou_excl,
  add constraint cell_value_one_live exclude using gist (tenant_id with =, scenario_id with =, period_id with =, entity_id with =, account_id with =,
    (coalesce(d1,0)) with =, (coalesce(d2,0)) with =, (coalesce(d3,0)) with =, (coalesce(d4,0)) with =,
    (coalesce(d5,0)) with =, (coalesce(d6,0)) with =, (coalesce(d7,0)) with =, (coalesce(d8,0)) with =,
    (coalesce(d9,0)) with =, (coalesce(d10,0)) with =,
    (coalesce(workspace_id, '00000000-0000-0000-0000-000000000000'::uuid)) with =, tx with &&);

create or replace function ul.claim_guard() returns trigger language plpgsql as $$
declare fy smallint; cls text; actor_kind text; sens text;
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
  -- decision 61: an actual on the main line is a load (fact, reported, reconciling, bridge) or a line of a journal,
  -- never a manual input, spread or override
  if new.workspace_id is null and new.scenario_class = 'actual' and new.kind in ('input', 'spread', 'override') then
    raise exception 'an actual is booked by a load or an approved, balanced journal, never as a manual %', new.kind; end if;
  -- a claim is as sensitive as the most sensitive dimension it is booked to (a person-grain payroll line)
  if num_nonnulls(new.d1, new.d2, new.d3, new.d4, new.d5, new.d6, new.d7, new.d8, new.d9, new.d10) > 0 then
    select coalesce(max(d.sensitivity) filter (where d.sensitivity = 'restricted'),
                    max(d.sensitivity) filter (where d.sensitivity = 'personal'),
                    max(d.sensitivity) filter (where d.sensitivity = 'internal'), 'none') into sens
    from ul.dim d where d.tenant_id = new.tenant_id and d.application_id = new.application_id
      and ((d.slot = 1 and new.d1 is not null) or (d.slot = 2 and new.d2 is not null) or (d.slot = 3 and new.d3 is not null)
        or (d.slot = 4 and new.d4 is not null) or (d.slot = 5 and new.d5 is not null) or (d.slot = 6 and new.d6 is not null)
        or (d.slot = 7 and new.d7 is not null) or (d.slot = 8 and new.d8 is not null) or (d.slot = 9 and new.d9 is not null)
        or (d.slot = 10 and new.d10 is not null));
    -- the higher of what the claim was given and what its grain carries: a writer can raise it, never lower it
    -- (decision 57, from the schema v6 review)
    new.sensitivity := ul.greatest_sensitivity(new.sensitivity, sens);
  end if;
  return new;
end $$;

-- ===========================================================================================
-- 8. Member lifecycle
-- ===========================================================================================
create table member_state (
  tenant_id uuid not null, member_id int not null,
  state text not null check (state in ('proposed','ready','active','retired')),
  valid daterange not null, tx_from bigint not null, tx_to bigint,
  tx int8range generated always as (int8range(tx_from, tx_to)) stored,
  foreign key (tenant_id, member_id) references member, foreign key (tenant_id, tx_from) references commit_log,
  exclude using gist (tenant_id with =, member_id with =, valid with &&, tx with &&));
create trigger member_state_close before update or delete on member_state for each row execute function ul.close_only();

-- ===========================================================================================
-- 9. Change sets
-- ===========================================================================================
create table change_set (
  tenant_id uuid not null, change_set_id uuid not null, application_id int not null,
  kind text not null check (kind in ('reorg','acquisition','disposal','reclass','ownership','structure')),
  title text not null, effective date not null,
  status text not null default 'draft' check (status in ('draft','submitted','approved','applied','withdrawn')),
  base_tx bigint not null,
  created_by uuid not null, created_tx bigint not null,
  approved_by uuid, approved_tx bigint, preview_hash bytea, applied_tx bigint,
  primary key (tenant_id, change_set_id),
  foreign key (tenant_id, application_id) references application,
  foreign key (tenant_id, base_tx) references commit_log, foreign key (tenant_id, created_tx) references commit_log,
  foreign key (tenant_id, created_by) references principal, foreign key (tenant_id, approved_by) references principal,
  foreign key (tenant_id, approved_tx) references commit_log, foreign key (tenant_id, applied_tx) references commit_log,
  check (approved_by is null or approved_by <> created_by),
  check (status not in ('approved','applied') or (approved_by is not null and preview_hash is not null)),
  check ((status = 'applied') = (applied_tx is not null)));
-- approved_by, approved_tx and preview_hash are set once at approval and cleared only by a rebase (decision 199), which
-- sends an approved change set back to submitted; the earlier approval stays in commit_log (its actor and fingerprint)
create trigger change_set_columns before update or delete on change_set
  for each row execute function ul.only_columns('status', 'approved_by', 'approved_tx', 'preview_hash', '!applied_tx');
create function ul.change_set_status() returns trigger language plpgsql as $$
declare ak text;
begin
  if (old.status, new.status) not in (('draft','submitted'),('submitted','draft'),('submitted','approved'),
      ('approved','applied'),('draft','withdrawn'),('submitted','withdrawn'),('approved','withdrawn'),('approved','submitted'))
     and old.status <> new.status then
    raise exception 'change set cannot go from % to %', old.status, new.status; end if;
  -- decision 199: only a rebase takes an approved change set back to submitted, and it clears the approval
  if (old.status, new.status) = ('approved','submitted') then
    if coalesce(current_setting('ul.cs_rebasing', true), '') <> new.change_set_id::text then
      raise exception 'an approved change set goes back to submitted only by a rebase'; end if;
    if num_nonnulls(new.approved_by, new.approved_tx, new.preview_hash) > 0 then
      raise exception 'a rebase clears the approval'; end if;
  elsif (old.approved_by, old.approved_tx, old.preview_hash) is distinct from (new.approved_by, new.approved_tx, new.preview_hash)
        and not (old.status = 'submitted' and new.status = 'approved' and old.approved_by is null) then
    raise exception 'the approval of a change set is set once, at approval';
  end if;
  if new.status = 'approved' and old.status <> 'approved' then
    select kind into ak from ul.principal where tenant_id = new.tenant_id and principal_id = new.approved_by;
    if ak = 'agent' then raise exception 'an AI agent cannot approve a structure change'; end if;
    if new.approved_by = old.created_by then raise exception 'the person who made a change set cannot approve it'; end if;
  end if;
  return new;
end $$;
create trigger change_set_status before update on change_set for each row execute function ul.change_set_status();
alter table link add constraint link_cs_fk foreign key (tenant_id, change_set_id) references change_set;

-- Decisions 198 and 199: one change pipeline. A change set holds one item per catalogue object it touches, of any kind;
-- ul.cs_apply writes them in item order, and the catalogue tables take writes only from it once the tenant is live
-- (ul.catalogue_guard, section "Metadata catalogue" of 25-v3.sql). object_key names the object by codes (portable);
-- after is the new value; base_tx and before are the object's version and value when the item was staged (null base_tx
-- with op add: the object must not exist). A stale item is refused at apply with UL409 and can be rebased.
create table change_item (
  tenant_id uuid not null, change_set_id uuid not null, item_no int not null,
  kind text not null check (kind in ('application','model','model_dimension','member','member_prop','attribute',
                                     'attr_definition','member_state','definition','link','meaning','model_account')),
  op text not null check (op in ('add','set','end','activate')),
  object_key jsonb not null, after jsonb, before jsonb, base_tx bigint,
  validation jsonb not null default '{"ok": true}',
  reason text, author_id uuid not null, staged_tx bigint not null,
  -- decision 203: what the item rests on (an agent's or a builder's evidence) and a reviewer's decision on it
  evidence jsonb, outcome text check (outcome in ('accepted', 'rejected')), decided_by uuid,
  primary key (tenant_id, change_set_id, item_no),
  foreign key (tenant_id, change_set_id) references change_set,
  foreign key (tenant_id, author_id) references principal,
  foreign key (tenant_id, staged_tx) references commit_log);
create unique index change_item_one_per_object on change_item (tenant_id, change_set_id, kind, object_key)
  where kind <> 'link';
create function ul.change_item_draft() returns trigger language plpgsql as $$
declare st text; r ul.change_item;
begin
  r := case when tg_op = 'DELETE' then old else new end;
  select status into st from ul.change_set where tenant_id = r.tenant_id and change_set_id = r.change_set_id;
  if tg_op = 'UPDATE' then
    -- decision 203: a reviewer decides an item while the set is submitted (ul.ci_decide)
    if coalesce(current_setting('ul.ci_deciding', true), '') = r.change_set_id::text and st = 'submitted'
       and (to_jsonb(new) - 'outcome' - 'decided_by') = (to_jsonb(old) - 'outcome' - 'decided_by') then
      return new; end if;
    -- a rebase re-reads the object's version and value; nothing else about an item changes once staged
    if coalesce(current_setting('ul.cs_rebasing', true), '') <> r.change_set_id::text
       or (to_jsonb(new) - 'base_tx' - 'before' - 'validation') <> (to_jsonb(old) - 'base_tx' - 'before' - 'validation') then
      raise exception 'a change item changes only by a rebase of its base version'; end if;
    return new;
  end if;
  if st is distinct from 'draft' then
    raise exception 'change items are added or removed only while the change set is a draft (it is %)', st; end if;
  return r;
end $$;
create trigger change_item_draft before insert or update or delete on change_item
  for each row execute function ul.change_item_draft();

-- ===========================================================================================
-- 10. Kinds the rest of v2 needs to know about
-- ===========================================================================================
alter table commit_log drop constraint commit_log_kind_check;
alter table commit_log add constraint commit_log_kind_check
  check (kind in ('load','input','config','proposal','publication','promotion','export','system','structure'));

alter table definition drop constraint definition_kind_check;
alter table definition add constraint definition_kind_check check (kind in (
    'rule','rule_set','check','member_set','form','report','book','variance','data_contract','export',
    'approval_policy','ai_policy','ai_prompt','journal_template','materiality','allocation','spread_profile',
    'workflow','close_task_template','notification_rule','smart_list','consolidation_settings','test',
    'promotion_package','json_schema','control','extension_pack','consolidation_journal',
    -- decisions 75 to 84: contracts between models, the rolling forecast process, staging transformations, grids
    'model_contract','rolling_forecast','transform','grid'));

alter table account_class drop constraint account_class_consol_role_check;
alter table account_class add constraint account_class_consol_role_check check (consol_role in ('none','investment',
  'retained_earnings','cta','nci_equity','nci_income','equity_pickup','ic_receivable','ic_payable','ic_revenue','ic_cost',
  'ic_inventory','urp','ic_margin','ic_dividend_income','ic_dividend_paid','ic_diff_pl','ic_diff_bs','ic_diff_dividend',
  'consol_equity_adj','share_capital','goodwill','disposal_gain',
  -- the consolidation operator's own lines and the lines of frozen consolidation records (one engine, see platform-v3.md D19)
  'preacq_earnings','acq_investment_diff','ownership_change_equity','cta_nci_reclass','assoc_oci','assoc_oci_recycled',
  'disposed_ops_transfer','disposal_proceeds','disposal_net_assets','cta_recycled','retained_fv_gain','nci_derecognised',
  'prevheld_carrying','prevheld_fv','fv_uplift','uplift_acc_dep','uplift_depreciation','dtl','dtl_unwind',
  'deferred_tax_credit','goodwill_impairment','fv_retained_interest','investment_sold','investment_bought_nci',
  -- decisions 40 and 45: a merger's reserve (intercompany between merged entities, their equity); the gain or loss on a
  -- hyperinflationary entity's net monetary position
  'merger_reserve','hyperinflation_nmp'));

alter table definition_ref drop constraint definition_ref_check;
alter table definition_ref add column to_principal_id uuid;
alter table definition_ref add foreign key (tenant_id, to_principal_id) references principal;
alter table definition_ref add constraint definition_ref_one_target check (num_nonnulls(to_definition_id, to_member_id,
  to_dim_id, to_link_type_id, to_scenario_id, to_unit_id, to_system_id, to_model_id, to_period_id, to_principal_id) = 1);
