-- Shared dimensions, step SD0 (decisions 237 to 239): a dimension belongs to the organisation's library and an
-- application binds it. ul.dim becomes a view over ul.dim_def (the dimension) and ul.app_dimension (the binding, with its
-- slot); a link type checks that its dimensions are bound in its application. Tables, the view and grants by hand; the
-- functions as in db/parts.
set search_path = ul, public;
set check_function_bodies = off;

create or replace function ul.link_type_check() returns trigger language plpgsql as $$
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

-- grants as the fresh build's 30-roles gives them (all tables, views and functions of schema ul)
grant select, insert, update, delete on ul.app_dimension, ul.dim to app;
grant select on ul.app_dimension, ul.dim to ledger_owner;
grant execute on function ul.app_dimension_guard(), ul.dim_write(), ul.library_dimension(text, text, text),
  ul.bind_dimension(integer, text, smallint), ul.library_dimensions() to app;
alter table ul.app_dimension enable row level security;
alter table ul.app_dimension force row level security;
grant execute on function ul.app_dimension_guard(), ul.dim_write(), ul.library_dimension(text, text, text),
  ul.bind_dimension(integer, text, smallint), ul.library_dimensions() to ledger_owner;
