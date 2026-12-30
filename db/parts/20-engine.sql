-- Universal Ledger vNext: platform link engine. DRAFT, 2026-12-18. Runs after 10-link-model-delta.sql.
-- The "app" role is granted to below; create it first so a fresh database loads in one pass (30-roles.sql sets its rights).
do $$ begin
  if not exists (select 1 from pg_roles where rolname = 'app') then create role app login; end if;
end $$;
-- Everything here is generic: it reads link_type declarations and never names a company, an industry,
-- a dimension code or a link type code. Applications (the universal default and any extension) are data.
set search_path = ul, public;

-- parallel safe (decision 85): it only reads a setting, which PostgreSQL copies to parallel workers; without the flag
-- no query that filters on the tenant (every row-security policy does) may use a parallel scan
create function ul.t() returns uuid language sql stable parallel safe as $$ select current_setting('ul.tenant')::uuid $$;

create function ul.lt(p_app int, p_code text) returns int language sql stable as $$
  select link_type_id from ul.link_type where tenant_id = ul.t() and application_id = p_app and code = p_code $$;

-- ---------------------------------------------------------------------------------------------
-- 1. Reading links: as at a business date and a tx, with a change set's staged edits overlaid
-- ---------------------------------------------------------------------------------------------
create function ul.links_at(p_date date, p_tx bigint default null, p_cs uuid default null)
returns table (link_id bigint, link_type_id int, from_member_id int, from_definition_id uuid, qualifier_member_id int,
               to_member_id int, to_principal_id uuid, to_definition_id uuid, weight numeric, props jsonb, staged bool)
language sql stable as $$
  select l.link_id, l.link_type_id, l.from_member_id, l.from_definition_id, l.qualifier_member_id, l.to_member_id,
         l.to_principal_id, l.to_definition_id, l.weight, l.props, false
  from ul.link l
  where l.tenant_id = ul.t() and l.change_set_id is null and l.valid @> p_date
    and ((p_tx is null and l.tx_to is null) or (p_tx is not null and l.tx @> p_tx))
    and not exists (select 1 from ul.link e where e.tenant_id = l.tenant_id and e.change_set_id = p_cs
                      and e.cs_op = 'end' and e.ends_link_id = l.link_id and e.valid @> p_date)
  union all
  select a.link_id, a.link_type_id, a.from_member_id, a.from_definition_id, a.qualifier_member_id, a.to_member_id,
         a.to_principal_id, a.to_definition_id, a.weight, a.props, true
  from ul.link a
  where p_cs is not null and a.tenant_id = ul.t() and a.change_set_id = p_cs and a.cs_op = 'add' and a.valid @> p_date $$;

-- Follow a path of link types (CC -> function -> PL line, position -> CC -> location).
-- Weights multiply along the path and add up over parallel routes (a position split 60/40 over two CCs).
create function ul.path_map(p_app int, p_path text[], p_date date, p_tx bigint default null, p_cs uuid default null)
returns table (start_id int, end_id int, weight numeric) language sql stable as $$
  with recursive lk as materialized (select * from ul.links_at(p_date, p_tx, p_cs)),
  steps as (select u.o::int as step, ul.lt(p_app, u.code) as lt from unnest(p_path) with ordinality u(code, o)),
  walk as (
    select l.from_member_id as s, l.to_member_id as e, l.weight as w, 1 as n
    from lk l join steps st on st.step = 1 and st.lt = l.link_type_id
    union all
    select w.s, l.to_member_id, w.w * l.weight, w.n + 1
    from walk w join steps st on st.step = w.n + 1 join lk l on l.link_type_id = st.lt and l.from_member_id = w.e)
  select s, e, sum(w) from walk where n = cardinality(p_path) and e is not null group by s, e $$;

-- Raise from inside a SQL expression (a plain SQL function cannot raise): decision 101, silence made loud.
create function ul.fail_numeric(p_message text) returns numeric language plpgsql immutable as $$
begin raise exception '%', p_message; end $$;

-- Transitive closure of one hierarchy-like link type (every ancestor of every member, with depth and product weight).
-- Decision 101: a hierarchy deeper than 64 levels, or a cycle, is refused instead of being cut off silently.
-- Decision 176: closures are cached per structure epoch. A tree is constant between the dates its links start or end
-- and the commits that change them, so a read finds the epoch around its date and commit (ul_cache.structure_epoch)
-- and reads the closure built once for that epoch's edge set (ul_cache.hierarchy_closure, by edge hash): equal trees
-- share one. On a miss it builds both. A read of a change set's staged links is never cached. A commit on a link type
-- closes the current epochs from its earliest changed date (ul.structure_epoch_close).
create function ul.closure_walk(p_type int, p_date date, p_tx bigint default null, p_cs uuid default null)
returns table (descendant_id int, ancestor_id int, depth int, weight numeric) language sql stable as $$
  with recursive lk as materialized (select from_member_id, to_member_id, weight from ul.links_at(p_date, p_tx, p_cs) where link_type_id = p_type),
  up as (
    select from_member_id d, to_member_id a, 1 as n, weight w from lk
    union all
    select up.d, lk.to_member_id, up.n + 1, up.w * lk.weight from up join lk on lk.from_member_id = up.a where up.n < 65)
  select d, a, n, case when n > 64 then ul.fail_numeric(format('link type %s: a hierarchy deeper than 64 levels or a cycle above member %s (decision 101)', p_type, d)) else w end
  from up $$;

-- the edge set a link type has on a date as at a commit (its epoch's), building the epoch and its closure on a miss
create function ul.closure_epoch(p_type int, p_date date, p_tx bigint default null) returns bytea language plpgsql as $$
declare v_t uuid := ul.t(); v_hash bytea; v_lo date; v_hi date; v_tlo bigint; v_thi bigint;
begin
  select e.edge_hash into v_hash from ul_cache.structure_epoch e
  where e.tenant_id = v_t and e.link_type_id = p_type and e.valid @> p_date
    and (case when p_tx is null then upper_inf(e.tx) else e.tx @> p_tx end)
  limit 1;
  -- a read in its own snapshot (repeatable read, decision 102) or a read-only transaction uses the cache and builds
  -- nothing, so that it writes nothing: the caller walks the tree instead
  if v_hash is null and (current_setting('transaction_isolation') <> 'read committed' or current_setting('transaction_read_only') = 'on') then
    return null;
  end if;
  if v_hash is null then
    select decode(md5(coalesce(string_agg(l.from_member_id || '>' || l.to_member_id || ':' || l.weight, ',' order by l.from_member_id, l.to_member_id, l.weight), '')), 'hex')
      into v_hash from ul.links_at(p_date, p_tx) l where l.link_type_id = p_type;
    -- the epoch: the dates around p_date where this type's links neither start nor end, and the commits around p_tx
    with vis as (select l.valid, l.tx_from, l.tx_to from ul.link l
                 where l.tenant_id = v_t and l.link_type_id = p_type and l.change_set_id is null
                   and ((p_tx is null and l.tx_to is null) or (p_tx is not null and l.tx @> p_tx))),
         b as (select lower(valid) d from vis where lower(valid) is not null union select upper(valid) from vis where upper(valid) is not null)
    select (select max(d) from b where d <= p_date), (select min(d) from b where d > p_date) into v_lo, v_hi;
    with b as (select l.tx_from x from ul.link l where l.tenant_id = v_t and l.link_type_id = p_type and l.change_set_id is null
               union select l.tx_to from ul.link l where l.tenant_id = v_t and l.link_type_id = p_type and l.change_set_id is null and l.tx_to is not null)
    select (select max(x) from b where p_tx is null or x <= p_tx), case when p_tx is not null then (select min(x) from b where x > p_tx) end into v_tlo, v_thi;
    -- one builder per edge set: a closure built twice would count every ancestor twice
    perform pg_advisory_xact_lock(hashtextextended(v_t::text || ':' || p_type || ':' || encode(v_hash, 'hex'), 176));
    if not exists (select 1 from ul_cache.structure_epoch e where e.tenant_id = v_t and e.link_type_id = p_type and e.edge_hash = v_hash) then
      insert into ul_cache.hierarchy_closure (tenant_id, link_type_id, edge_hash, descendant_id, ancestor_id, depth, weight)
      select v_t, p_type, v_hash, w.descendant_id, w.ancestor_id, w.depth, w.weight from ul.closure_walk(p_type, p_date, p_tx) w;
    end if;
    insert into ul_cache.structure_epoch (tenant_id, link_type_id, valid, tx, edge_hash)
    values (v_t, p_type, daterange(v_lo, v_hi), int8range(coalesce(v_tlo, 0), v_thi), v_hash);
  end if;
  return v_hash;
end $$;

create function ul.closure(p_type int, p_date date, p_tx bigint default null, p_cs uuid default null)
returns table (descendant_id int, ancestor_id int, depth int, weight numeric) language plpgsql as $$
declare v_hash bytea;
begin
  if p_cs is not null or p_date is null then
    return query select * from ul.closure_walk(p_type, p_date, p_tx, p_cs); return;
  end if;
  -- decision 182: a derived tree's closure is walked over the edges its attributes give, never cached
  if ul.is_derived_tree(p_type) then
    return query with recursive lk as materialized (select d.child f, d.parent t from ul.derived_edges(p_type, p_date, p_tx) d),
      up as (select f d, t a, 1 n from lk union all select up.d, lk.t, up.n + 1 from up join lk on lk.f = up.a where up.n < 65)
      select up.d, up.a, up.n, 1::numeric from up;
    return;
  end if;
  v_hash := ul.closure_epoch(p_type, p_date, p_tx);
  if v_hash is null then
    return query select * from ul.closure_walk(p_type, p_date, p_tx); return;
  end if;
  return query select h.descendant_id, h.ancestor_id, h.depth::int, h.weight from ul_cache.hierarchy_closure h
    where h.tenant_id = ul.t() and h.link_type_id = p_type and h.edge_hash = v_hash;
end $$;

-- The value a member-typed attribute used to give: the one member a mapping link points at
create function ul.mapped(p_app int, p_type_code text, p_member int, p_date date, p_tx bigint default null)
returns int language sql stable as $$
  select to_member_id from ul.links_at(p_date, p_tx) where link_type_id = ul.lt(p_app, p_type_code) and from_member_id = p_member limit 1 $$;

-- ---------------------------------------------------------------------------------------------
-- 2. Member lifecycle: proposed -> ready -> active -> retired. No state row means active (v2 members).
-- ---------------------------------------------------------------------------------------------
create function ul.state_at(p_member int, p_date date) returns text language sql stable as $$
  select coalesce((select state from ul.member_state where tenant_id = ul.t() and member_id = p_member
                   and valid @> p_date and tx_to is null), 'active') $$;

-- Which required links a member lacks at a date (the readiness rule is derived from the link types)
create function ul.missing_links(p_member int, p_date date, p_cs uuid default null)
returns table (link_type text, missing text) language sql stable as $$
  select t.code, 'required ' || t.semantic || ' link from this member'
  from ul.member m join ul.link_type t on t.tenant_id = m.tenant_id and t.from_dim_id = m.dim_id
  where m.tenant_id = ul.t() and m.member_id = p_member and t.min_per_from = 1
    and not exists (select 1 from ul.links_at(p_date) h join ul.link_type ht on ht.tenant_id = ul.t() and ht.link_type_id = h.link_type_id
                    where ht.semantic = 'hierarchy' and ht.from_dim_id = m.dim_id and h.to_member_id = p_member)
    and not exists (select 1 from ul.links_at(p_date, null, p_cs) l where l.link_type_id = t.link_type_id and l.from_member_id = p_member) $$;

create function ul.set_state(p_member int, p_state text, p_from date, p_actor uuid) returns void language plpgsql as $$
declare cur ul.member_state; t bigint; missing text; open_links text; prev text;
begin
  prev := ul.state_at(p_member, p_from);
  if (prev, p_state) not in (('proposed','ready'),('ready','active'),('proposed','active'),('active','retired'),
                             ('proposed','retired'),('ready','retired'),('ready','proposed')) then
    if not (prev = 'active' and p_state = 'proposed' and not exists (select 1 from ul.member_state where tenant_id = ul.t() and member_id = p_member)) then
      raise exception 'member % cannot go from % to %', p_member, prev, p_state; end if;
  end if;
  if p_state in ('ready','active') then
    select string_agg(link_type, ', ') into missing from ul.missing_links(p_member, p_from);
    if missing is not null then raise exception 'member % is not ready: missing %', p_member, missing; end if;
  end if;
  if p_state = 'retired' then
    select string_agg(distinct t.code, ', ') into open_links
    from ul.link l join ul.link_type t on t.tenant_id = l.tenant_id and t.link_type_id = l.link_type_id
    where l.tenant_id = ul.t() and l.change_set_id is null and l.tx_to is null and t.semantic <> 'lineage'
      and p_member in (l.from_member_id, l.to_member_id, l.qualifier_member_id)
      and (upper_inf(l.valid) or upper(l.valid) > p_from);
    if open_links is not null then raise exception 'member % still has open links (%); end them in a change set first', p_member, open_links; end if;
  end if;
  t := ul.begin_commit(p_actor, 'structure', sha256(convert_to(p_member || p_state || p_from, 'utf8')));
  for cur in select * from ul.member_state where tenant_id = ul.t() and member_id = p_member and tx_to is null and valid && daterange(p_from, null) loop
    update ul.member_state set tx_to = t where tenant_id = cur.tenant_id and member_id = cur.member_id and valid = cur.valid and tx_to is null;
    if lower(cur.valid) is null or lower(cur.valid) < p_from then
      insert into ul.member_state values (cur.tenant_id, cur.member_id, cur.state, daterange(lower(cur.valid), p_from), t); end if;
  end loop;
  if not exists (select 1 from ul.member_state where tenant_id = ul.t() and member_id = p_member) and p_state <> 'proposed' then
    insert into ul.member_state values (ul.t(), p_member, 'active', daterange(null, p_from), t); end if;
  insert into ul.member_state values (ul.t(), p_member, p_state, daterange(p_from, null), t);
end $$;

-- Claims may not be booked to a retired member, nor actuals to one that is not active yet.
-- (Plans may target a proposed member: you plan a cost centre before it opens.)
create function ul.claim_lifecycle() returns trigger language plpgsql as $$
declare d date; m int; s text;
begin
  if not exists (select 1 from ul.member_state where tenant_id = new.tenant_id limit 1) then return new; end if;
  select ends into d from ul.period where tenant_id = new.tenant_id and period_id = new.period_id;
  foreach m in array array_remove(array[new.entity_id, new.account_id, new.counterparty_id, new.d1, new.d2, new.d3, new.d4, new.d5, new.d6, new.d7, new.d8, new.d9, new.d10], null) loop
    s := ul.state_at(m, d);
    if s = 'retired' or (s in ('proposed','ready') and new.scenario_class = 'actual') then
      raise exception 'member % is % on %; claims cannot be booked to it', m, s, d; end if;
  end loop;
  return new;
end $$;
create trigger claim_lifecycle before insert on claim for each row execute function ul.claim_lifecycle();

-- ---------------------------------------------------------------------------------------------
-- 3. Change sets: stage, preview, approve against the preview, apply in one structure commit
-- ---------------------------------------------------------------------------------------------
create function ul.cs_open(p_app int, p_kind text, p_title text, p_effective date, p_actor uuid) returns uuid language plpgsql as $$
declare id uuid := gen_random_uuid(); t bigint;
begin
  t := ul.begin_commit(p_actor, 'config', sha256(convert_to(p_title, 'utf8')));
  insert into ul.change_set (tenant_id, change_set_id, application_id, kind, title, effective, base_tx, created_by, created_tx)
  values (ul.t(), id, p_app, p_kind, p_title, p_effective, t, p_actor, t);
  return id;
end $$;

create function ul.cs_draft(p_cs uuid) returns ul.change_set language plpgsql as $$
declare c ul.change_set;
begin
  select * into c from ul.change_set where tenant_id = ul.t() and change_set_id = p_cs;
  if c.status <> 'draft' then raise exception 'change set % is %, not a draft', c.title, c.status; end if;
  return c;
end $$;

-- Stage a new link. Valid from the change set's effective date unless given.
create function ul.cs_add(p_cs uuid, p_type text, p_from int, p_to int, p_weight numeric default 1, p_props jsonb default '{}',
                          p_qualifier int default null, p_to_principal uuid default null, p_from_date date default null,
                          p_to_date date default null) returns bigint language plpgsql as $$
declare c ul.change_set; id bigint;
begin
  c := ul.cs_draft(p_cs);
  insert into ul.link (tenant_id, link_type_id, from_member_id, qualifier_member_id, to_member_id, to_principal_id, weight, props,
                       valid, tx_from, change_set_id, cs_op)
  values (ul.t(), ul.lt(c.application_id, p_type), p_from, p_qualifier, p_to, p_to_principal, p_weight, p_props,
          daterange(coalesce(p_from_date, c.effective), p_to_date), c.created_tx, p_cs, 'add')
  returning link_id into id;
  perform ul.ci_stage_link(p_cs, id);          -- decision 198: a staged link is an item of the change set too
  return id;
end $$;

-- Stage the end of a main-line link from the change set's effective date
create function ul.cs_end(p_cs uuid, p_link bigint) returns bigint language plpgsql as $$
declare c ul.change_set; l ul.link; id bigint;
begin
  c := ul.cs_draft(p_cs);
  select * into l from ul.link where tenant_id = ul.t() and link_id = p_link and change_set_id is null and tx_to is null;
  if not found then raise exception 'link % is not a current main-line link', p_link; end if;
  if not (l.valid @> c.effective) then raise exception 'link % is not valid on %', p_link, c.effective; end if;
  insert into ul.link (tenant_id, link_type_id, from_member_id, from_definition_id, qualifier_member_id, to_member_id, to_principal_id,
                       to_definition_id, weight, props, valid, tx_from, change_set_id, cs_op, ends_link_id)
  values (l.tenant_id, l.link_type_id, l.from_member_id, l.from_definition_id, l.qualifier_member_id, l.to_member_id, l.to_principal_id,
          l.to_definition_id, l.weight, l.props, daterange(c.effective, upper(l.valid)), c.created_tx, p_cs, 'end', p_link)
  returning link_id into id;
  perform ul.ci_stage_link(p_cs, id);
  return id;
end $$;

-- Convenience: move a member to a new target (end what it links to now with this type, add the new link)
create function ul.cs_move(p_cs uuid, p_type text, p_from int, p_to int, p_weight numeric default 1, p_props jsonb default '{}',
                           p_qualifier int default null) returns void language plpgsql as $$
declare c ul.change_set; l record;
begin
  c := ul.cs_draft(p_cs);
  for l in select x.link_id from ul.links_at(c.effective) x
           where x.link_type_id = ul.lt(c.application_id, p_type) and x.from_member_id = p_from
             and coalesce(x.qualifier_member_id, 0) = coalesce(p_qualifier, 0) and not x.staged loop
    perform ul.cs_end(p_cs, l.link_id);
  end loop;
  if p_to is not null then perform ul.cs_add(p_cs, p_type, p_from, p_to, p_weight, p_props, p_qualifier); end if;
end $$;

-- What an approval is about: the staged edits plus the state of everything the preview read
-- (main-line structure of this application and the claim store). Any later change makes the preview stale.
create function ul.cs_fingerprint(p_cs uuid) returns bytea language sql stable as $$
  select sha256(convert_to(concat_ws('|',
    (select string_agg(concat_ws(',', l.cs_op, l.link_type_id, l.from_member_id, l.qualifier_member_id, l.to_member_id,
                                 l.to_principal_id, l.weight, l.props::text, l.valid::text, l.ends_link_id), ';' order by l.link_id)
     from ul.link l where l.tenant_id = ul.t() and l.change_set_id = p_cs),
    (select max(greatest(l.tx_from, coalesce(l.tx_to, 0))) from ul.link l join ul.link_type t
       on t.tenant_id = l.tenant_id and t.link_type_id = l.link_type_id
     where l.tenant_id = ul.t() and l.change_set_id is null and t.application_id = (select application_id from ul.change_set where tenant_id = ul.t() and change_set_id = p_cs)),
    (select max(tx) from ul.claim where tenant_id = ul.t()),
    (select max(tx_from) from ul.member_state where tenant_id = ul.t()),
    -- decision 198: the approver signs every item, of every kind
    (select string_agg(concat_ws(',', i.item_no, i.kind, i.op, i.object_key::text, i.after::text, i.base_tx, i.outcome), ';' order by i.item_no)
     from ul.change_item i where i.tenant_id = ul.t() and i.change_set_id = p_cs)), 'utf8')) $$;

create function ul.cs_submit(p_cs uuid) returns void language plpgsql as $$
begin
  perform ul.cs_draft(p_cs);
  -- decision 181: the dimension's policy says who may request
  perform ul.cs_policy_check(p_cs, 'submit', (select created_by from ul.change_set where tenant_id = ul.t() and change_set_id = p_cs));
  -- decision 226: a finding that is an error at submit stops it
  perform ul.cs_stage_gate(p_cs, 'submit');
  update ul.change_set set status = 'submitted' where tenant_id = ul.t() and change_set_id = p_cs;
end $$;

-- The approver signs the fingerprint of the preview they saw
create function ul.cs_approve(p_cs uuid, p_approver uuid, p_preview_hash bytea) returns void language plpgsql as $$
declare c ul.change_set; t bigint; v_who text; v_n int;
begin
  select * into c from ul.change_set where tenant_id = ul.t() and change_set_id = p_cs;
  if c.status <> 'submitted' then raise exception 'change set % is %, not submitted', c.title, c.status; end if;
  if p_preview_hash is distinct from ul.cs_fingerprint(p_cs) then
    raise exception 'the preview you approved is out of date; preview again'; end if;
  -- decision 118: a structure change is an access change. Nobody approves one that would let its own requester, or the
  -- approver, read members they cannot read today (moving a hidden entity under a node they are responsible for)
  select string_agg(distinct coalesce(p.display_name, g.principal_id::text), ', '), count(distinct (g.principal_id, g.member_id)) into v_who, v_n
  from ul.cs_access_gain(p_cs) g left join ul.principal p on p.tenant_id = ul.t() and p.principal_id = g.principal_id
  where g.principal_id in (c.created_by, p_approver);
  if v_n > 0 then
    raise exception using errcode = 'UL403', message = format('change set %s would give %s access to %s more member(s); someone whose access it does not change must approve it, or it changes',
      c.title, v_who, v_n), detail = jsonb_build_object('change_set', p_cs, 'gains', v_n)::text; end if;
  -- decision 181: the dimension's policy says who approves
  perform ul.cs_policy_check(p_cs, 'approve', p_approver);
  -- decision 226: a finding that is an error at approve stops it
  perform ul.cs_stage_gate(p_cs, 'approve');
  t := ul.begin_commit(p_approver, 'config', p_preview_hash);
  update ul.change_set set status = 'approved', approved_by = p_approver, approved_tx = t, preview_hash = p_preview_hash
  where tenant_id = ul.t() and change_set_id = p_cs;
end $$;

create function ul.cs_apply(p_cs uuid, p_actor uuid) returns bigint language plpgsql as $$
declare c ul.change_set; t bigint; e record; o ul.link; ak text; ci ul.change_item;
begin
  select * into c from ul.change_set where tenant_id = ul.t() and change_set_id = p_cs for update;
  if c.status <> 'approved' then raise exception 'change set % is %, not approved', c.title, c.status; end if;
  select kind into ak from ul.principal where tenant_id = ul.t() and principal_id = p_actor;
  if ak = 'agent' then raise exception 'an AI agent cannot apply a structure change'; end if;
  -- decision 229: a freeze window open today stops the apply (UL423), unless the person applying holds its exempt role
  perform ul.cs_freeze_check(p_cs, p_actor);
  -- decision 215: an operation's selector must pick the members it picked when staged (UL409 names the difference)
  perform ul.cs_ops_check(p_cs);
  -- decision 199: an item whose object changed after it was staged is refused first, naming it (UL409)
  -- decision 206: a vendor upgrade's conflict item (the vendor and the customer both changed it) applies only if accepted
  for ci in select * from ul.change_item i where i.tenant_id = ul.t() and i.change_set_id = p_cs and i.outcome is distinct from 'rejected'
              and (not coalesce(i.evidence ? 'conflict', false) or i.outcome = 'accepted') order by i.item_no loop
    perform ul.ci_check(ci); end loop;
  if ul.cs_fingerprint(p_cs) is distinct from c.preview_hash then
    raise exception 'structure or data changed since change set % was approved; preview and approve again', c.title; end if;
  -- decision 180: a booked member's first child needs a direct child that takes its history by lineage
  select * into e from ul.cs_first_children(p_cs) f where f.direct is null limit 1;
  if e.member is not null then
    raise exception '% has facts and gets its first child in % on % (decision 180): add a direct child and a lineage link from % to it in this change set',
      e.member, e.tree, coalesce(e.on_date::text, 'every date'), e.member using errcode = 'UL422'; end if;
  t := ul.begin_commit(p_actor, 'structure', c.preview_hash);
  -- links under change control accept main-line writes only while their approved change set is being applied,
  -- and only rows that match what the change set staged (ul.link_change_control checks both)
  perform set_config('ul.cs_applying', p_cs::text, true);
  for e in select * from ul.link where tenant_id = ul.t() and change_set_id = p_cs and cs_op = 'end' order by link_id loop
    select * into o from ul.link where tenant_id = ul.t() and link_id = e.ends_link_id;
    if o.tx_to is not null then raise exception 'link % changed since the change set was staged', o.link_id; end if;
    update ul.link set tx_to = t where tenant_id = ul.t() and link_id = o.link_id;
    if lower(o.valid) is null or lower(o.valid) < lower(e.valid) then
      insert into ul.link (tenant_id, link_type_id, from_member_id, from_definition_id, qualifier_member_id, to_member_id, to_principal_id,
                           to_definition_id, weight, props, sort, valid, tx_from)
      values (o.tenant_id, o.link_type_id, o.from_member_id, o.from_definition_id, o.qualifier_member_id, o.to_member_id, o.to_principal_id,
              o.to_definition_id, o.weight, o.props, o.sort, daterange(lower(o.valid), lower(e.valid)), t);
    end if;
  end loop;
  insert into ul.link (tenant_id, link_type_id, from_member_id, from_definition_id, qualifier_member_id, to_member_id, to_principal_id,
                       to_definition_id, weight, props, sort, valid, tx_from)
  select tenant_id, link_type_id, from_member_id, from_definition_id, qualifier_member_id, to_member_id, to_principal_id,
         to_definition_id, weight, props, sort, valid, t
  from ul.link where tenant_id = ul.t() and change_set_id = p_cs and cs_op = 'add' order by link_id;
  -- decision 198: every other item, in item order (links were written above from their staged rows)
  -- decision 203: an item a reviewer rejected is left out; a link staged by codes (a pack's) is written here too
  for ci in select * from ul.change_item i where i.tenant_id = ul.t() and i.change_set_id = p_cs
              and (i.kind <> 'link' or not i.object_key ? 'staged_link') and i.outcome is distinct from 'rejected'
              and (not coalesce(i.evidence ? 'conflict', false) or i.outcome = 'accepted') order by i.item_no loop
    perform ul.ci_apply(ci, t); end loop;
  -- decision 206: an applied vendor upgrade records the release it installs
  if c.kind = 'vendor_upgrade' then
    insert into ul.vendor_pack_install (tenant_id, pack_code, version, manifest_sha256, installed_by, tx)
    values (ul.t(), c.source->>'pack', (c.source->>'version')::int, decode(c.source->>'sha256', 'hex'), p_actor, t);
  end if;
  -- decision 214: inherited attributes whose tree or typed values the set changes resolve again in the same commit
  perform ul.cs_resolve(p_cs, t);
  -- decision 200: the catalogue image of this commit, compiled in the same transaction (an error rolls the set back)
  perform ul.catalogue_publish(c.application_id, t);
  update ul.change_set set status = 'applied', applied_tx = t where tenant_id = ul.t() and change_set_id = p_cs;
  perform set_config('ul.cs_applying', '', true);
  return t;
end $$;

-- ---------------------------------------------------------------------------------------------
-- 4. Observed links: what the claims say, compared with what the links declare
-- link_type.observed = {"from": "<claim column>", "to": "<claim column>", "statement_class": [...], "via": [path]}
--   from/to: entity_id, account_id, counterparty_id, d1..d10. via (optional): declared path to compare with,
--   when the declared route is longer than one link (person -> position -> CC).
-- ---------------------------------------------------------------------------------------------
create unlogged table ul_cache.observed_link (
  tenant_id uuid not null, link_type_id int not null, scenario_id int not null, period_id int not null,
  from_member_id int not null, to_member_id int not null, amount bigint not null, claims int not null, built_tx bigint not null,
  sensitivity text not null default 'none',   -- the claims' grain: an amount per position pair is pay
  primary key (tenant_id, link_type_id, scenario_id, period_id, from_member_id, to_member_id));
create policy observed_sensitivity on ul_cache.observed_link as restrictive using (ul.cleared(sensitivity)) with check (true);

create function ul.observe(p_app int, p_scenario int, p_period int) returns int language plpgsql as $$
declare t ul.link_type; n int := 0; k int; tx bigint; sens text;
        v_caller text := coalesce(nullif(current_setting('ul.clearance', true), ''), 'internal');
begin
  -- a cache refresh sees every claim (a rebuild must not depend on who triggered it); rows carry their grain's sensitivity
  perform set_config('ul.clearance', 'restricted', true);
  select max(c.tx) into tx from ul.claim c where c.tenant_id = ul.t();
  delete from ul_cache.observed_link where tenant_id = ul.t() and scenario_id = p_scenario and period_id = p_period
    and link_type_id in (select link_type_id from ul.link_type where tenant_id = ul.t() and application_id = p_app);
  for t in select * from ul.link_type where tenant_id = ul.t() and application_id = p_app and observed is not null loop
    if not (t.observed->>'from' in ('entity_id','account_id','counterparty_id','d1','d2','d3','d4','d5','d6','d7','d8','d9','d10'))
       or not (t.observed->>'to' in ('entity_id','account_id','counterparty_id','d1','d2','d3','d4','d5','d6','d7','d8','d9','d10')) then
      raise exception 'observed spec of % must name claim columns', t.code; end if;
    select coalesce(max(d.sensitivity) filter (where d.sensitivity = 'restricted'), max(d.sensitivity) filter (where d.sensitivity = 'personal'), 'none')
      into sens from ul.dim d where d.tenant_id = ul.t() and d.application_id = p_app
       and d.slot in (case when t.observed->>'from' ~ '^d\d+$' then substr(t.observed->>'from', 2)::int end,
                      case when t.observed->>'to' ~ '^d\d+$' then substr(t.observed->>'to', 2)::int end);
    execute format($q$
      insert into ul_cache.observed_link
      select $1, $2, c.scenario_id, c.period_id, c.%I, c.%I, sum(c.amount), count(*), $3, $8
      from ul.claim c join ul.account_class a on a.tenant_id = c.tenant_id and a.account_id = c.account_id and a.tx_to is null
      where c.tenant_id = $1 and c.application_id = $4 and c.scenario_id = $5 and c.period_id = $6 and c.workspace_id is null
        and c.%I is not null and c.%I is not null
        and ($7::text[] is null or a.statement_class = any ($7::text[]))
        and not exists (select 1 from ul.claim_retraction r where r.tenant_id = c.tenant_id and r.scenario_class = c.scenario_class
                        and r.fiscal_year = c.fiscal_year and r.claim_id = c.claim_id)
      group by 1, 2, 3, 4, 5, 6 having sum(c.amount) <> 0$q$,
      t.observed->>'from', t.observed->>'to', t.observed->>'from', t.observed->>'to')
    using ul.t(), t.link_type_id, tx, p_app, p_scenario, p_period,
          case when t.observed ? 'statement_class' then array(select jsonb_array_elements_text(t.observed->'statement_class')) end, sens;
    get diagnostics k = row_count; n := n + k;
  end loop;
  perform set_config('ul.clearance', v_caller, true);
  return n;
end $$;

-- ---------------------------------------------------------------------------------------------
-- 5. Checks. Every check is derived from the declarations; a company adds checks by declaring
--    link types (coverage, cardinality, weights, cycles, observed) or check definitions (path agreement,
--    segregation of duties). Result rows are findings; an empty result is a pass.
-- ---------------------------------------------------------------------------------------------
-- p_only: run only the checks that read these link types (the impact preview passes the types a change set
-- touches). A hierarchy in the list brings in every type of its dimension, whose coverage it decides; a check
-- definition runs when its body names one of them (definition_ref). Null runs every check.
create function ul.run_checks(p_app int, p_date date, p_cs uuid default null, p_scenario int default null, p_period int default null,
                              p_only int[] default null)
returns table (check_code text, link_type text, subject text, detail text) language plpgsql as $$
declare t ul.link_type; d record;
        v_caller text := coalesce(nullif(current_setting('ul.clearance', true), ''), 'internal');
        v_only int[] := p_only;
begin
  if v_only is not null then
    v_only := v_only || array(select x.link_type_id from ul.link_type x join ul.link_type h on h.tenant_id = x.tenant_id
                              and h.link_type_id = any (p_only) and h.semantic = 'hierarchy' and x.from_dim_id = h.from_dim_id
                              where x.tenant_id = ul.t() and x.application_id = p_app);
  end if;
  create temp table if not exists _lk on commit drop as select * from ul.links_at(p_date, null, p_cs) limit 0;
  truncate _lk; insert into _lk select * from ul.links_at(p_date, null, p_cs);
  create index if not exists _lk_from on _lk (link_type_id, from_member_id);
  create index if not exists _lk_to on _lk (link_type_id, to_member_id);
  analyze _lk;

  for t in select * from ul.link_type where tenant_id = ul.t() and application_id = p_app
           and (v_only is null or link_type_id = any (v_only)) loop
    -- coverage: every active member of the from-dimension has the required link; a complete tree (decision 179: the
    -- one a model names, or the dimension's only tree) requires it as min_per_from 1 does
    if t.min_per_from = 1 or (t.semantic = 'hierarchy' and ul.tree_coverage(t.link_type_id) = 'complete') then
      return query
      select 'coverage', t.code, m.code, 'no ' || t.semantic || ' link on ' || p_date
      from ul.member m where m.tenant_id = ul.t() and m.dim_id = t.from_dim_id and ul.state_at(m.member_id, p_date) = 'active'
        and not exists (select 1 from _lk l where l.link_type_id = t.link_type_id and l.from_member_id = m.member_id)
        -- a member with children in any hierarchy of its dimension is a rollup node: required links are for leaves
        -- (and in a hierarchy a node with children and no parent is a root, not an orphan)
        and not exists (select 1 from _lk l2 join ul.link_type h on h.tenant_id = ul.t() and h.link_type_id = l2.link_type_id
                        where h.semantic = 'hierarchy' and h.from_dim_id = t.from_dim_id and l2.to_member_id = m.member_id);
    end if;
    -- cardinality (staged edits bypass the database constraint until apply, so check here)
    if t.max_per_from is not null then
      return query
      select 'cardinality', t.code, (select code from ul.member where tenant_id = ul.t() and member_id = l.from_member_id),
             count(*) || ' links, at most ' || t.max_per_from
      from _lk l where l.link_type_id = t.link_type_id group by l.from_member_id, l.qualifier_member_id having count(*) > t.max_per_from;
    end if;
    -- shares that must sum to one
    if t.weights = 'sum_to_one' then
      return query
      select 'weights', t.code, (select code from ul.member where tenant_id = ul.t() and member_id = l.from_member_id),
             'shares sum to ' || ul.round_half_even(sum(l.weight), 6)
      from _lk l where l.link_type_id = t.link_type_id group by l.from_member_id, l.qualifier_member_id having sum(l.weight) <> 1;
    end if;
    -- cycles where forbidden; where allowed (reciprocal allocation) report them so the engine solves them.
    -- A cycle needs both ends in one dimension.
    if t.from_kind = 'member' and t.to_kind = 'member' and t.from_dim_id = t.to_dim_id then
    return query
    with recursive e as (select from_member_id f, to_member_id x from _lk where link_type_id = t.link_type_id and to_member_id is not null),
    walk as (select f as start, x as at, array[f, x] as path, false as cyc from e
             union all
             select w.start, e.x, w.path || e.x, e.x = any (w.path) from walk w join e on e.f = w.at where not w.cyc and cardinality(w.path) < 64)
    select case when t.cycles = 'forbidden' then 'cycle' else 'reciprocal' end, t.code,
           (select code from ul.member where tenant_id = ul.t() and member_id = w.start),
           'cycle through ' || (select string_agg(m.code, ' -> ' order by o) from unnest(w.path) with ordinality p(id, o)
                                join ul.member m on m.tenant_id = ul.t() and m.member_id = p.id)
    from walk w where w.cyc and w.at = w.start
      and w.start = (select min(x) from unnest(w.path) x);  -- one row per cycle
    end if;
    -- declared vs observed
    if t.observed is not null and p_scenario is not null then
      -- a misbooking is found whoever runs the check; the amount is shown only to a caller cleared for its grain
      perform set_config('ul.clearance', 'restricted', true);
      -- the declared route is worked out once per link type, not once per observed pair (quadratic at 8k CCs)
      create temp table if not exists _via (start_id int, end_id int) on commit drop;
      truncate _via;
      if t.observed ? 'via' then
        insert into _via select pm.start_id, pm.end_id
        from ul.path_map(p_app, array(select jsonb_array_elements_text(t.observed->'via')), p_date, null, p_cs) pm;
      end if;
      create index if not exists _via_i on _via (start_id, end_id);
      analyze _via;
      return query
      select 'declared_vs_observed', t.code,
             (select code from ul.member where tenant_id = ul.t() and member_id = o.from_member_id) || ' -> ' ||
             (select code from ul.member where tenant_id = ul.t() and member_id = o.to_member_id),
             'claims book ' || o.claims || ' lines (' ||
             case when ul.sensitivity_rank(o.sensitivity) <= ul.sensitivity_rank(v_caller) then o.amount::text else 'amount hidden' end ||
             ') to a pair no link declares'
      from ul_cache.observed_link o
      where o.tenant_id = ul.t() and o.link_type_id = t.link_type_id and o.scenario_id = p_scenario and o.period_id = p_period
        and not exists (
          select 1 from _lk l where l.link_type_id = t.link_type_id and l.from_member_id = o.from_member_id and l.to_member_id = o.to_member_id)
        and not exists (select 1 from _via pm where pm.start_id = o.from_member_id and pm.end_id = o.to_member_id);
      perform set_config('ul.clearance', v_caller, true);
    end if;
  end loop;

  -- check definitions: path agreement and segregation of duties
  for d in select * from ul.definition where tenant_id = ul.t() and application_id = p_app and kind = 'check' and status = 'active'
           and tx_to is null and body->>'template' in ('path_agreement','segregation_of_duties','observed_needs_link',
                                                       'attr_requires_link','covered')
           and (v_only is null or exists (select 1 from ul.definition_ref r where r.tenant_id = ul.t()
                                          and r.definition_id = definition.definition_id and r.to_link_type_id = any (v_only))) loop
    if d.body->>'template' in ('observed_needs_link', 'covered') then
      -- both read claims: they run only when a scenario and period are given
      if p_scenario is not null then
        return query select * from ul.check_from_claims(p_app, d.code, d.body, p_scenario, p_period);
      end if;
    elsif d.body->>'template' = 'attr_requires_link' then
      -- an attribute value and a link must go together (an intercompany counterparty is an entity; a customer has a tier)
      return query
      with a as (
        select m.member_id, m.code, (select v.value #>> '{}' from ul.member_attr v join ul.attr_definition ad on ad.tenant_id = v.tenant_id
                                     and ad.attr_id = v.attr_id and ad.code = d.body->>'attr'
                                     where v.tenant_id = ul.t() and v.member_id = m.member_id and v.valid @> p_date and v.tx_to is null
                                       and v.model_id is null limit 1) val
        from ul.member m join ul.dim dm on dm.tenant_id = m.tenant_id and dm.dim_id = m.dim_id
        where m.tenant_id = ul.t() and dm.application_id = p_app and dm.code = d.body->>'dim' and ul.state_at(m.member_id, p_date) = 'active'
          and not exists (select 1 from _lk l2 join ul.link_type h on h.tenant_id = ul.t() and h.link_type_id = l2.link_type_id
                          where h.semantic = 'hierarchy' and h.from_dim_id = m.dim_id and l2.to_member_id = m.member_id)),
      k as (select l.from_member_id f, l.to_member_id x from _lk l where l.link_type_id = ul.lt(p_app, d.body->>'link_type'))
      select 'attr_requires_link', d.code, a.code,
             (d.body->>'attr') || ' is ' || coalesce(a.val, 'not set') || case when exists (select 1 from k where (case when coalesce(d.body->>'end','from') = 'from' then k.f else k.x end) = a.member_id)
               then ' but it has a ' || (d.body->>'link_type') || ' link' else ' but it has no ' || (d.body->>'link_type') || ' link' end
      from a
      where (a.val is not distinct from d.body->>'value'
             and not exists (select 1 from k where (case when coalesce(d.body->>'end','from') = 'from' then k.f else k.x end) = a.member_id))
         or (coalesce((d.body->>'exclusive')::bool, false) and a.val is distinct from d.body->>'value'
             and exists (select 1 from k where (case when coalesce(d.body->>'end','from') = 'from' then k.f else k.x end) = a.member_id));
    elsif d.body->>'template' = 'path_agreement' then
      -- two routes between the same dimensions must land on the same member (position -> location vs position -> CC -> location)
      -- both routes are worked out once and indexed: a scan of one route per member of the other was quadratic
      create temp table if not exists _pa (start_id int, end_id int) on commit drop;
      create temp table if not exists _pb (start_id int, end_id int) on commit drop;
      truncate _pa; truncate _pb;
      insert into _pa select start_id, end_id from ul.path_map(p_app, array(select jsonb_array_elements_text(d.body->'left')), p_date, null, p_cs);
      insert into _pb select start_id, end_id from ul.path_map(p_app, array(select jsonb_array_elements_text(d.body->'right')), p_date, null, p_cs);
      create index if not exists _pb_i on _pb (start_id, end_id);
      analyze _pa; analyze _pb;
      return query
      select 'path_agreement', d.code, (select code from ul.member where tenant_id = ul.t() and member_id = a.start_id),
             'left route gives ' || (select code from ul.member where tenant_id = ul.t() and member_id = a.end_id) ||
             ', right route gives ' || coalesce((select string_agg(m.code, '/') from _pb b join ul.member m on m.tenant_id = ul.t() and m.member_id = b.end_id
                                                 where b.start_id = a.start_id), 'nothing')
      from _pa a where not exists (select 1 from _pb b where b.start_id = a.start_id and b.end_id = a.end_id);
    else
      -- the same person may not hold two named roles on the same subject (preparer and reviewer of one reconciliation)
      return query
      select 'segregation_of_duties', d.code,
             (select code from ul.member where tenant_id = ul.t() and member_id = x.from_member_id) ||
             coalesce(' x ' || (select code from ul.member where tenant_id = ul.t() and member_id = x.qualifier_member_id), ''),
             (select display_name from ul.principal where tenant_id = ul.t() and principal_id = x.to_principal_id) || ' is both ' ||
             (d.body->'roles'->>0) || ' and ' || (d.body->'roles'->>1)
      from _lk x join _lk y on y.from_member_id = x.from_member_id and coalesce(y.qualifier_member_id, 0) = coalesce(x.qualifier_member_id, 0)
        and y.to_principal_id = x.to_principal_id
      where x.link_type_id = ul.lt(p_app, d.body->'roles'->>0) and y.link_type_id = ul.lt(p_app, d.body->'roles'->>1);
    end if;
  end loop;
end $$;

-- ---------------------------------------------------------------------------------------------
-- 6. Security derived from responsibility links: a person sees the members they answer for and every
--    descendant of those members in the dimension's hierarchies. Rebuilt into ul_cache.security_allow.
--    Decision 67 (from the schema v7 review): a responsibility link carries its access in props.access:
--      write (the default): read and write the member and everything below it;
--      read: read only (an auditor, a reviewer);
--      deny_write: an exception that keeps reading but removes writing on that subtree;
--      deny: an exception that removes the subtree altogether;
--      none: the link gives no access (a named role on a reconciliation, say).
--    Exceptions win over grants, and like grants they follow the hierarchy as it is on the date, so a
--    reorganisation moves them with the members. There is no second rule store keyed by literal ids.
--    Decision 72: an AI agent's responsibility link also lists what the agent may do there, in
--    props.capabilities: explain (read through the ledger API, record an explanation), propose_journal,
--    propose_input, propose_structure (stage links in a change set) and allocate (propose an allocation).
--    Each covers the link's member and its subtree at the date; a deny exception removes it there too.
--    An agent with no capabilities can do nothing; a person's links need none.
-- ---------------------------------------------------------------------------------------------
create unlogged table ul_cache.agent_capability (
  tenant_id uuid not null, application_id int not null, principal_id uuid not null, member_id int not null,
  capability text not null check (capability in ('explain', 'propose_journal', 'propose_input', 'propose_structure', 'allocate')),
  built_tx bigint not null,
  primary key (tenant_id, application_id, principal_id, capability, member_id));

-- Decision 186: access through a hierarchy reads the structure as it is (as_is): with no date the trees of today, so
-- whoever owns a member now reads its whole history; a date is the structure date (a test or a replay)
create function ul.derive_security(p_app int, p_date date default null) returns int language plpgsql as $$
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
end $$;

-- Decision 118: who could read what at a change set's effective date, without it (p_with false) or with it applied
-- (true). The same rule derive_security and entity_scope_for apply: a responsibility link grants its member and
-- everything under it in every hierarchy of its dimension, read or write, less what a deny link removes. Every
-- dimension, not only entities: moving a cost centre under someone's cost centre group widens their access too.
create function ul.cs_access(p_cs uuid, p_with bool) returns table (principal_id uuid, member_id int) language sql stable as $$
  with c as (select application_id app, effective d, case when p_with then p_cs end cs from ul.change_set
             where tenant_id = ul.t() and change_set_id = p_cs),
  lk as materialized (select l.* from c cross join lateral ul.links_at(c.d, null, c.cs) l),
  resp as (select l.to_principal_id pr, l.from_member_id m, coalesce(l.props->>'access', 'write') acc
           from lk l join ul.link_type t on t.tenant_id = ul.t() and t.link_type_id = l.link_type_id and t.semantic = 'responsibility'
           join c on t.application_id = c.app
           where l.to_principal_id is not null and coalesce(l.props->>'access', 'write') in ('write', 'read', 'deny')),
  reach as (select r.pr, r.acc, x.member_id
            from resp r join ul.member m on m.tenant_id = ul.t() and m.member_id = r.m cross join c
            cross join lateral (select r.m member_id
                                union
                                select cl.descendant_id from ul.link_type h cross join lateral ul.closure(h.link_type_id, c.d, null, c.cs) cl
                                where h.tenant_id = ul.t() and h.semantic = 'hierarchy' and h.from_dim_id = m.dim_id and cl.ancestor_id = r.m) x)
  select pr, member_id from reach where acc in ('write', 'read')
  except
  select pr, member_id from reach where acc = 'deny' $$;

-- What a change set would let someone read that they cannot read without it
create function ul.cs_access_gain(p_cs uuid) returns table (principal_id uuid, member_id int) language sql stable as $$
  select * from ul.cs_access(p_cs, true) except select * from ul.cs_access(p_cs, false) $$;

-- The entity scope string the app puts in ul.entity_scope for a person: what they may read (granted for reading or
-- writing, less what a deny exception removes)
create function ul.entity_scope_for(p_principal uuid, p_app int) returns text language sql stable as $$
  select coalesce('{' || string_agg(distinct s.member_id::text, ',') || '}', '{}')
  from ul_cache.security_allow s join ul.dim d on d.tenant_id = s.tenant_id and d.dim_id = s.dim_id and d.role = 'entity'
  where s.tenant_id = ul.t() and s.principal_id = p_principal and d.application_id = p_app and s.access in ('write', 'read')
    and not exists (select 1 from ul_cache.security_allow x where x.tenant_id = s.tenant_id and x.principal_id = s.principal_id
                    and x.model_id = s.model_id and x.dim_id = s.dim_id and x.member_id = s.member_id and x.access = 'deny') $$;

-- Where an agent may use one capability (decision 72): the entities its links grant it for, less deny exceptions
create function ul.agent_scope_for(p_principal uuid, p_app int, p_capability text) returns text language sql stable as $$
  select coalesce('{' || string_agg(distinct a.member_id::text, ',') || '}', '{}')
  from ul_cache.agent_capability a join ul.member m on m.tenant_id = a.tenant_id and m.member_id = a.member_id
  join ul.dim d on d.tenant_id = m.tenant_id and d.dim_id = m.dim_id and d.role = 'entity'
  where a.tenant_id = ul.t() and a.application_id = p_app and a.principal_id = p_principal and a.capability = p_capability
    and not exists (select 1 from ul_cache.security_allow x where x.tenant_id = a.tenant_id and x.principal_id = a.principal_id
                    and x.member_id = a.member_id and x.access = 'deny') $$;

-- Whether an agent may use a capability on an entity (null: anywhere it has it)
create function ul.agent_can(p_principal uuid, p_app int, p_capability text, p_entity int) returns bool language sql stable as $$
  select exists (select 1 from ul_cache.agent_capability a where a.tenant_id = ul.t() and a.application_id = p_app
                 and a.principal_id = p_principal and a.capability = p_capability and (p_entity is null or a.member_id = p_entity))
     and not exists (select 1 from ul_cache.security_allow x where x.tenant_id = ul.t() and x.principal_id = p_principal
                     and x.member_id = p_entity and x.access = 'deny') $$;

-- What they may write (decision 67): granted for writing, less deny and deny_write exceptions. The ledger API sets it
-- in ul.entity_write_scope and the claim policy claim_write_scope holds every insert to it.
create function ul.entity_write_scope_for(p_principal uuid, p_app int) returns text language sql stable as $$
  select coalesce('{' || string_agg(distinct s.member_id::text, ',') || '}', '{}')
  from ul_cache.security_allow s join ul.dim d on d.tenant_id = s.tenant_id and d.dim_id = s.dim_id and d.role = 'entity'
  where s.tenant_id = ul.t() and s.principal_id = p_principal and d.application_id = p_app and s.access = 'write'
    and not exists (select 1 from ul_cache.security_allow x where x.tenant_id = s.tenant_id and x.principal_id = s.principal_id
                    and x.model_id = s.model_id and x.dim_id = s.dim_id and x.member_id = s.member_id and x.access in ('deny', 'deny_write')) $$;

-- ---------------------------------------------------------------------------------------------
-- 7. What a change touches: members whose links a change set adds or ends, and everything that reads them
-- ---------------------------------------------------------------------------------------------
create function ul.cs_touched(p_cs uuid) returns table (member_id int, role text) language sql stable as $$
  select distinct x.m, x.r from ul.link l, lateral (values (l.from_member_id, 'from'), (l.to_member_id, 'to'), (l.qualifier_member_id, 'qualifier')) x(m, r)
  where l.tenant_id = ul.t() and l.change_set_id = p_cs and x.m is not null $$;

-- Definitions a change set reaches: those that reference a member it touches, and those that read a link type it
-- changes (an allocation over cc_allocation, a check over position_cc, a close calendar over task_after).
create function ul.cs_definitions(p_cs uuid) returns table (kind text, code text, version int, ref_role text) language sql stable as $$
  select distinct i.kind, i.code, i.version, i.ref_role from ul.v_member_impact i join ul.cs_touched(p_cs) t on t.member_id = i.member_id
  where i.tenant_id = ul.t()
  union
  select distinct d.kind, d.code, d.version, r.ref_role
  from ul.definition_ref r join ul.definition d on d.tenant_id = r.tenant_id and d.definition_id = r.definition_id
  where r.tenant_id = ul.t() and d.status = 'active' and d.tx_to is null
    and r.to_link_type_id in (select l.link_type_id from ul.link l where l.tenant_id = ul.t() and l.change_set_id = p_cs) $$;

-- Decision 122 (section 12 item 82, Pentatope's "Approved only", 2026-12-25 10:46): calculated and consolidated figures
-- follow decision 121. ul.reader_view() is the clearance of a read made as a person (ul.as_person: set by ul.bind_login
-- for every ledger login and by an engine session given a clearance), when it is below restricted; null for the platform
-- service and for anyone cleared for everything. ul.clearance alone cannot say it: functions that raise it for one read
-- put back 'internal' when it was unset.
create function ul.reader_view() returns text language sql stable parallel safe as $$
  select v from (select coalesce(nullif(current_setting('ul.clearance', true), ''), 'internal') v) x
  where current_setting('ul.as_person', true) = 'on' and ul.sensitivity_rank(v) < ul.sensitivity_rank('restricted') $$;

-- The maintained totals and the unmerged write log of a scenario (one row per total or log row; n: claims in it, 1 for a
-- log row), as a reader at clearance p_view sees them: totals more sensitive than p_view as at the newest approved
-- snapshot (ul.hidden_cut: today's totals less those claims committed after it, plus those retracted after it), and
-- none of them when nothing is approved. p_view null: every total as it stands (the service, or a cleared reader).
-- The consolidated reads (ul.tb_cells, ul.claim_tb) and the drivers (ul.claim_driver) read through it; ul.claim_by_slot
-- applies the same rule to the claims it sums.
create function ul.tb_rows(p_scenario int, p_view text)
returns table (period_id int, entity_id int, account_id int, flow_id int, counterparty_id int, book_id int, unit_id smallint,
               amount bigint, n bigint)
language plpgsql volatile as $$
declare v_h bigint;
begin
  if p_view is not null then
    v_h := ul.hidden_cut(p_scenario, (select max(l.tx) from ul.commit_log l where l.tenant_id = ul.t()));
  end if;
  return query
    select x.period_id, x.entity_id, x.account_id, x.flow_id, x.counterparty_id, x.book_id, x.unit_id, x.amount, x.n
    from ul.tb_total x where x.tenant_id = ul.t() and x.scenario_id = p_scenario
      and (p_view is null or v_h is not null or ul.sensitivity_rank(x.sensitivity) <= ul.sensitivity_rank(p_view))
    union all
    select x.period_id, x.entity_id, x.account_id, x.flow_id, x.counterparty_id, x.book_id, x.unit_id, x.amount, 1::bigint
    from ul.tb_write_log x where x.tenant_id = ul.t() and x.scenario_id = p_scenario
      and (p_view is null or v_h is not null or ul.sensitivity_rank(x.sensitivity) <= ul.sensitivity_rank(p_view))
    union all
    select c.period_id, c.entity_id, c.account_id, c.flow_id, coalesce(c.counterparty_id, 0), coalesce(c.book_id, 0), c.unit_id, -c.amount, -1::bigint
    from ul.claim c where p_view is not null and v_h is not null and c.tenant_id = ul.t() and c.tx > v_h and c.scenario_id = p_scenario
      and c.workspace_id is null and ul.sensitivity_rank(c.sensitivity) > ul.sensitivity_rank(p_view)
    union all
    select c.period_id, c.entity_id, c.account_id, c.flow_id, coalesce(c.counterparty_id, 0), coalesce(c.book_id, 0), c.unit_id, c.amount, 1::bigint
    from ul.claim_retraction r join ul.claim c on c.tenant_id = r.tenant_id and c.scenario_class = r.scenario_class
      and c.fiscal_year = r.fiscal_year and c.claim_id = r.claim_id
    where p_view is not null and v_h is not null and r.tenant_id = ul.t() and r.tx > v_h and c.scenario_id = p_scenario
      and c.workspace_id is null and ul.sensitivity_rank(c.sensitivity) > ul.sensitivity_rank(p_view);
end $$;

-- ===========================================================================================
-- Sensitivity hides the grain, never the money. Row security on personal claims (pay by position) would make
-- every statement, consolidation and allocation silently wrong for anyone without clearance. So engines read
-- claims through these aggregates: they see every claim, and return only grains the caller is cleared for.
-- ===========================================================================================
create function ul.claim_tb(p_scenario int, p_through date, p_fy int, p_books int[] default null)
returns table (entity_id int, account_id int, flow_id int, counterparty_id int, unit_id int, period_id int, amount numeric)
language plpgsql volatile as $$
-- Reads the maintained totals (ul.tb_total, part 25) plus the unmerged write log in one snapshot, not the claims:
-- the same numbers (the totals are kept by the claim and retraction triggers in the same statement; t08 compares
-- them with a scan of the claims at 3.7M claims), at the cost of the TB grain instead of the claim count.
-- P&L of fiscal year p_fy is read as booked; P&L of earlier years is read as retained earnings (the year-end
-- close is derived on read, never booked), so the trial balance balances in any year. p_fy null: every year's
-- P&L as booked (the consolidation reads it month by month and closes each year itself).
declare v_caller text := coalesce(nullif(current_setting('ul.clearance', true), ''), 'internal');
        v_re int; v_view text := ul.reader_view();
begin
  perform set_config('ul.clearance', 'restricted', true);
  select min(c.account_id) into v_re from ul.account_class c
   where c.tenant_id = ul.t() and c.consol_role = 'retained_earnings' and c.tx_to is null;
  return query
    select t.entity_id,
           case when p_fy is not null and a.statement_class in ('revenue','expense') and p.fiscal_year < p_fy
                then v_re else t.account_id end,
           t.flow_id, t.counterparty_id, t.unit_id::int, t.period_id, sum(t.amount)::numeric
    from ul.tb_rows(p_scenario, v_view) t      -- decision 122: a reader's hidden detail as approved
    join ul.period p on p.tenant_id = ul.t() and p.period_id = t.period_id
    join ul.account_class a on a.tenant_id = ul.t() and a.account_id = t.account_id and a.tx_to is null
    where p.starts <= p_through
      and a.statement_class <> 'statistical'
      and (p_fy is null or a.statement_class not in ('revenue','expense') or p.fiscal_year = p_fy or v_re is not null)
      and (p_books is null or (case when t.book_id = 0 then -1 else t.book_id end) = any (p_books))
    group by 1, 2, 3, 4, 5, 6
    having sum(t.amount) <> 0;
  perform set_config('ul.clearance', v_caller, true);
end $$;

-- The trial balance a consolidated read takes into its DuckDB product (decision 85): the same rows ul.claim_tb reads
-- (the maintained totals and the unmerged write log, every claim whatever its sensitivity, at the caller's entity
-- scope), not summed and not cast to numeric, so the read copies them out in binary at the TB grain and sums them
-- itself. n: how many claims a total holds (1 for a log row), for the currency rule's units in use.
create function ul.tb_cells(p_scenario int, p_through date)
returns table (period_id int, entity_id int, account_id int, flow_id int, counterparty_id int, book_id int, unit_id int,
               amount bigint, n bigint)
language plpgsql volatile as $$
declare v_caller text := coalesce(nullif(current_setting('ul.clearance', true), ''), 'internal'); v_view text := ul.reader_view();
begin
  perform set_config('ul.clearance', 'restricted', true);
  return query
    select t.period_id, t.entity_id, t.account_id, t.flow_id, t.counterparty_id, t.book_id, t.unit_id::int, t.amount, t.n
    from ul.tb_rows(p_scenario, v_view) t     -- decision 122: a reader's hidden detail as approved
    join ul.period p on p.tenant_id = ul.t() and p.period_id = t.period_id
    join ul.account_class a on a.tenant_id = ul.t() and a.account_id = t.account_id and a.tx_to is null
    where p.starts <= p_through and a.statement_class <> 'statistical';
  perform set_config('ul.clearance', v_caller, true);
end $$;

-- The statistics the consolidation reads as drivers (today: the seller's margin on sales to a group company,
-- consol_role 'ic_margin'), by entity, counterparty and month, from the same maintained totals. A driver is a
-- claim like any other number: scenario-specific, versioned, locked with its period, retracted the same way.
create function ul.claim_driver(p_scenario int, p_through date, p_role text)
returns table (entity_id int, account_id int, counterparty_id int, unit_id int, period_id int, amount numeric)
language plpgsql volatile as $$
declare v_caller text := coalesce(nullif(current_setting('ul.clearance', true), ''), 'internal'); v_view text := ul.reader_view();
begin
  perform set_config('ul.clearance', 'restricted', true);
  return query
    select t.entity_id, t.account_id, nullif(t.counterparty_id, 0), t.unit_id::int, t.period_id, sum(t.amount)::numeric
    from ul.tb_rows(p_scenario, v_view) t     -- decision 122: a reader's hidden detail as approved
    join ul.period p on p.tenant_id = ul.t() and p.period_id = t.period_id
    join ul.account_class a on a.tenant_id = ul.t() and a.account_id = t.account_id and a.tx_to is null
    where p.starts <= p_through and a.statement_class = 'statistical' and a.consol_role = p_role
    group by 1, 2, 3, 4, 5
    having sum(t.amount) <> 0;
  perform set_config('ul.clearance', v_caller, true);
end $$;

-- Totals by one booked slot (d1..d10) for a period, optionally for some accounts. Refuses a slot whose dim is
-- more sensitive than the caller's clearance.
create function ul.claim_by_slot(p_scenario int, p_period int, p_slot text, p_accounts int[] default null, p_extra text default null)
returns table (slot_member int, account_id int, extra_member int, unit_id int, amount numeric)
language plpgsql volatile as $$
declare v_caller text := coalesce(nullif(current_setting('ul.clearance', true), ''), 'internal');
        v_sens text; v_view text := ul.reader_view(); v_h bigint;
begin
  -- a booked column: a slot d1..d10, or the conformed entity and counterparty columns (API usage by customer tier)
  if p_slot !~ '^(d([1-9]|10)|entity_id|counterparty_id)$' or (p_extra is not null and p_extra !~ '^(d([1-9]|10)|entity_id|counterparty_id)$') then
    raise exception 'slot must be d1..d10, entity_id or counterparty_id'; end if;
  select max(d.sensitivity) filter (where true) into v_sens from ul.dim d
   where d.tenant_id = ul.t() and d.slot in (case when p_slot ~ '^d' then substr(p_slot, 2)::int end,
                                             case when coalesce(p_extra, p_slot) ~ '^d' then substr(coalesce(p_extra, p_slot), 2)::int end)
     and ul.sensitivity_rank(d.sensitivity) > ul.sensitivity_rank(v_caller);
  if v_sens is not null then raise exception 'slot % is % data; this caller may read it only in aggregate', p_slot, v_sens; end if;
  -- decision 122: a person's totals take the claims more sensitive than them as at the newest approved snapshot only
  if v_view is not null then
    v_h := ul.hidden_cut(p_scenario, (select max(l.tx) from ul.commit_log l where l.tenant_id = ul.t())); end if;
  perform set_config('ul.clearance', 'restricted', true);
  return query execute format(
    'select c.%I, c.account_id, %s, c.unit_id::int, sum(c.amount)::numeric from ul.claim c
      where c.tenant_id = ul.t() and c.scenario_id = $1 and c.period_id = $2 and c.workspace_id is null
        and ($3::int[] is null or c.account_id = any($3))
        and ($4::text is null or ul.sensitivity_rank(c.sensitivity) <= ul.sensitivity_rank($4) or c.tx <= $5) group by 1, 2, 3, 4',
    p_slot, coalesce(quote_ident(p_extra), 'null::int')) using p_scenario, p_period, p_accounts, v_view, v_h;
  perform set_config('ul.clearance', v_caller, true);
end $$;
grant execute on function ul.claim_tb(int, date, int, int[]), ul.tb_cells(int, date), ul.claim_driver(int, date, text), ul.claim_by_slot(int, int, text, int[], text) to app;

-- Workforce totals from position grain to any group a path of links reaches (function, location, region ...).
-- It reads personal-grain claims itself and returns a group's pay only when at least k positions are in it,
-- so a planner sees team totals and never one person's pay.
create function ul.workforce(p_app int, p_scenario int, p_period int, p_path text[], p_k int default 3,
                             p_measure text default 'Salaries', p_hc text default 'Headcount')
returns table (group_member int, headcount numeric, positions int, pay numeric, suppressed boolean)
language plpgsql volatile as $$
declare v_caller text := coalesce(nullif(current_setting('ul.clearance', true), ''), 'internal');
        v_slot int; v_date date; v_m int; v_h int; v_view text := ul.reader_view(); v_cut bigint; v_ltx bigint;
begin
  -- Decision 123 (section 12 item 82, Pentatope's "Close the workforce leak", 2026-12-25 13:25): k stops a person reading
  -- one position's pay, not the difference between two reads. For a person's read (ul.reader_view), the claims more
  -- sensitive than them are read as at the newest approved snapshot (ul.hidden_cut), and, when they may not see a
  -- position's pay, so is the grouping (the links the path walks): moving a position between groups after an approval
  -- moves nothing they read. Before anything is approved such a reader gets no groups. The service reads as now.
  if v_view is not null then
    v_cut := ul.hidden_cut(p_scenario, (select max(l.tx) from ul.commit_log l where l.tenant_id = ul.t()));
    if ul.sensitivity_rank(v_view) < ul.sensitivity_rank('personal') then
      if v_cut is null then return; end if;
      v_ltx := v_cut;
    end if;
  end if;
  select d.slot into v_slot from ul.dim d where d.tenant_id = ul.t() and d.application_id = p_app and d.code = 'Position';
  select p.ends into v_date from ul.period p where p.tenant_id = ul.t() and p.period_id = p_period;
  select m.member_id into v_m from ul.member m join ul.dim d on d.tenant_id = m.tenant_id and d.dim_id = m.dim_id and d.role = 'account'
   where m.tenant_id = ul.t() and d.application_id = p_app and m.code = p_measure;
  select m.member_id into v_h from ul.member m join ul.dim d on d.tenant_id = m.tenant_id and d.dim_id = m.dim_id and d.role = 'account'
   where m.tenant_id = ul.t() and d.application_id = p_app and m.code = p_hc;
  perform set_config('ul.clearance', 'restricted', true);
  return query execute format($q$
    with pm as (select start_id, end_id, weight from ul.path_map($1, $2, $3, $9)),
    c as (select c.d%s as pos, c.account_id, sum(c.amount) amt from ul.claim c
          where c.tenant_id = ul.t() and c.scenario_id = $4 and c.period_id = $5 and c.workspace_id is null
            and c.d%s is not null and c.account_id in ($6, $7)
            -- a claim counts as at the read's cut: now, or the approved commit for what the reader may not see
            and ($10::text is null or ul.sensitivity_rank(c.sensitivity) <= ul.sensitivity_rank($10) or c.tx <= $11)
            and not exists (select 1 from ul.claim_retraction r where r.tenant_id = c.tenant_id and r.scenario_class = c.scenario_class
                            and r.fiscal_year = c.fiscal_year and r.claim_id = c.claim_id
                            and ($10::text is null or ul.sensitivity_rank(c.sensitivity) <= ul.sensitivity_rank($10) or r.tx <= $11))
          group by 1, 2),
    g as (select pm.end_id, sum(case when c.account_id = $6 then c.amt * pm.weight end) pay,
                 sum(case when c.account_id = $7 then c.amt * pm.weight / 100 end) hc,
                 count(distinct c.pos) filter (where c.account_id = $7)::int n
          from c join pm on pm.start_id = c.pos group by 1)
    select end_id, coalesce(hc, 0), n, case when n >= $8 then ul.round_half_even(pay, 0) end, n < $8 from g$q$, v_slot, v_slot)
    using p_app, p_path, v_date, p_scenario, p_period, v_m, v_h, p_k, v_ltx, v_view, v_cut;
  perform set_config('ul.clearance', v_caller, true);
end $$;
grant execute on function ul.workforce(int, int, int, text[], int, text, text) to app;

-- ---------------------------------------------------------------------------------------------
-- Impact readers for a change-set preview (same rule: every claim seen, only safe grains returned)
-- ---------------------------------------------------------------------------------------------
-- Claims booked on one member of a slot from a date on, by entity, account, period: what a reclass journal would move
create function ul.claims_on_member(p_scenario int, p_slot text, p_member int, p_from date)
returns table (entity_id int, account_id int, period_id int, unit_id int, amount numeric)
language plpgsql volatile as $$
declare v_caller text := coalesce(nullif(current_setting('ul.clearance', true), ''), 'internal');
begin
  if p_slot !~ '^d([1-9]|10)$' then raise exception 'slot must be d1..d10'; end if;
  perform set_config('ul.clearance', 'restricted', true);
  return query execute format(
    'select c.entity_id, c.account_id, c.period_id, c.unit_id::int, sum(c.amount)::numeric from ul.claim c
      join ul.period p on p.tenant_id = c.tenant_id and p.period_id = c.period_id
      where c.tenant_id = ul.t() and c.scenario_id = $1 and c.%I = $2 and p.starts >= $3 and c.workspace_id is null
      group by 1, 2, 3, 4', p_slot) using p_scenario, p_member, p_from;
  perform set_config('ul.clearance', v_caller, true);
end $$;

-- Claims of every scenario that touch any of the members (in any slot), from a date on: count and total per scenario and unit
create function ul.claim_impact(p_members int[], p_from date)
returns table (scenario_id int, unit_id int, claims bigint, amount numeric)
language plpgsql volatile as $$
declare v_caller text := coalesce(nullif(current_setting('ul.clearance', true), ''), 'internal');
begin
  perform set_config('ul.clearance', 'restricted', true);
  return query
    select c.scenario_id, c.unit_id::int, count(*), sum(c.amount)::numeric from ul.claim c
    join ul.period p on p.tenant_id = c.tenant_id and p.period_id = c.period_id
    where c.tenant_id = ul.t() and p.starts >= p_from and c.workspace_id is null
      and (c.entity_id = any(p_members) or c.counterparty_id = any(p_members) or c.d1 = any(p_members) or c.d2 = any(p_members)
           or c.d3 = any(p_members) or c.d4 = any(p_members) or c.d5 = any(p_members) or c.d6 = any(p_members)
           or c.d7 = any(p_members) or c.d8 = any(p_members) or c.d9 = any(p_members) or c.d10 = any(p_members))
    group by 1, 2;
  perform set_config('ul.clearance', v_caller, true);
end $$;
grant execute on function ul.claims_on_member(int, text, int, date), ul.claim_impact(int[], date) to app;

-- Graph projection: breadth-first neighbours of a member across every link type the caller may see, as at a date.
-- Each member is reported once, at its shortest distance, with the link it was reached by: its link type, that
-- type's semantic and the member it came from. The semantic is what lets the AI layer explain a graph it has never
-- seen (a company pack it was not written for): it knows what "allocation" or "dependency" means, not what a
-- company called the link. Reads under the caller's own clearance.
create function ul.neighbours(p_member int, p_hops int, p_date date)
returns table (member_id int, hops int, via_member_id int, link_type text, semantic text, direction text) language plpgsql as $$
declare h int := 0; n int;
begin
  create temp table if not exists _nb (member_id int primary key, hops int, via int, lt int, dir text) on commit drop;
  truncate _nb; insert into _nb values (p_member, 0, null, null, null);
  while h < p_hops loop
    h := h + 1;
    insert into _nb
    select distinct on (x) x, h, via, lt, dir from (
      select l.to_member_id x, f.member_id via, l.link_type_id lt, 'out' dir from _nb f join ul.link l on l.tenant_id = ul.t() and l.from_member_id = f.member_id
      where f.hops = h - 1 and l.change_set_id is null and l.tx_to is null and l.valid @> p_date and l.to_member_id is not null
      union all
      select l.from_member_id, f.member_id, l.link_type_id, 'in' from _nb f join ul.link l on l.tenant_id = ul.t() and l.to_member_id = f.member_id
      where f.hops = h - 1 and l.change_set_id is null and l.tx_to is null and l.valid @> p_date and l.from_member_id is not null) s
    order by x, lt, via
    on conflict do nothing;
    get diagnostics n = row_count;
    exit when n = 0;
  end loop;
  return query select nb.member_id, nb.hops, nb.via, t.code, t.semantic, nb.dir
  from _nb nb left join ul.link_type t on t.tenant_id = ul.t() and t.link_type_id = nb.lt;
end $$;
grant execute on function ul.neighbours(int, int, date) to app;


-- ---------------------------------------------------------------------------------------------
-- 8. Checks that read claims (generic anomaly templates). A check definition names columns, accounts and a link
--    type; nothing here knows payroll or intercompany.
--    observed_needs_link: every member seen in a claim column (on the named accounts or account roles) needs a
--      link of the named type at the named end. Payroll: cost on a cost centre with no position assigned to it.
--      Intercompany: an IC account booked against a counterparty that is no group entity, or against the booking
--      entity itself (self_entity).
--    covered: every (subject, qualifier) pair seen in claims, for subjects carrying a flag attribute, needs a link
--      to the subject qualified by that member. Key accounts: a control must cover each key account in each entity
--      that books it.
-- ---------------------------------------------------------------------------------------------
create function ul.check_from_claims(p_app int, p_code text, p_body jsonb, p_scenario int, p_period int)
returns table (check_code text, link_type text, subject text, detail text) language plpgsql as $$
declare cols text[] := '{entity_id,account_id,counterparty_id,d1,d2,d3,d4,d5,d6,d7,d8,d9,d10}';
        v_caller text := coalesce(nullif(current_setting('ul.clearance', true), ''), 'internal');
        tpl text := p_body->>'template'; lt int := ul.lt(p_app, p_body->>'link_type');
        accs text[] := case when p_body ? 'accounts' then array(select jsonb_array_elements_text(p_body->'accounts')) end;
        roles text[] := case when p_body ? 'account_roles' then array(select jsonb_array_elements_text(p_body->'account_roles')) end;
        acc_ids int[];
begin
  if lt is null then raise exception 'check % names link type %, which is not declared', p_code, p_body->>'link_type'; end if;
  -- a named account covers the accounts a company places under it in the statement hierarchy (an ERP's wage
  -- accounts under Salaries): found by onboarding (decision 52), where the named account itself carried no claims
  if accs is not null then
    with recursive d(m) as (
      select m.member_id from ul.member m join ul.dim dd on dd.tenant_id = m.tenant_id and dd.dim_id = m.dim_id
       where m.tenant_id = ul.t() and dd.application_id = p_app and dd.role = 'account' and m.code = any (accs)
      union
      select l.from_member_id from _lk l join d on l.to_member_id = d.m
        join ul.link_type t on t.tenant_id = ul.t() and t.link_type_id = l.link_type_id
       where t.semantic = 'hierarchy' and t.purpose = 'statement')
    select array_agg(m) into acc_ids from d;
  end if;
  -- a misbooking is found whoever runs the check; findings show members and line counts, never amounts
  perform set_config('ul.clearance', 'restricted', true);
  create temp table if not exists _obs (m int, e int, a int, n bigint) on commit drop;
  truncate _obs;
  if tpl = 'observed_needs_link' then
    if not (p_body->>'column' = any (cols)) then raise exception 'check % must name a claim column', p_code; end if;
    execute format($q$
      insert into _obs
      select c.%1$I, c.entity_id, null, count(*)
      from ul.claim c join ul.account_class a on a.tenant_id = c.tenant_id and a.account_id = c.account_id and a.tx_to is null
           join ul.member am on am.tenant_id = c.tenant_id and am.member_id = c.account_id
      where c.tenant_id = ul.t() and c.application_id = $1 and c.scenario_id = $2 and c.period_id = $3 and c.workspace_id is null
        and c.%1$I is not null and ($4::int[] is null or c.account_id = any ($4)) and ($5::text[] is null or a.consol_role = any ($5))
        and not exists (select 1 from ul.claim_retraction r where r.tenant_id = c.tenant_id and r.scenario_class = c.scenario_class
                        and r.fiscal_year = c.fiscal_year and r.claim_id = c.claim_id)
      group by 1, 2 having sum(c.amount) <> 0$q$, p_body->>'column')
    using p_app, p_scenario, p_period, acc_ids, roles;
    return query
    select 'observed_needs_link', p_code, (select code from ul.member where tenant_id = ul.t() and member_id = o.m),
           'claims book ' || sum(o.n) || ' lines on it in ' ||
           string_agg((select code from ul.member where tenant_id = ul.t() and member_id = o.e), ', ' order by o.e) ||
           ', and it has no ' || (p_body->>'link_type') || ' link'
    from _obs o
    where not exists (select 1 from _lk l where l.link_type_id = lt
                        and (case when coalesce(p_body->>'end', 'from') = 'from' then l.from_member_id else l.to_member_id end) = o.m)
    group by o.m;
    if coalesce((p_body->>'self_entity')::bool, false) then
      return query
      select 'observed_needs_link', p_code,
             (select code from ul.member where tenant_id = ul.t() and member_id = o.m) || ' in ' ||
             (select code from ul.member where tenant_id = ul.t() and member_id = o.e),
             'claims book ' || o.n || ' lines against the booking entity itself'
      from _obs o where exists (select 1 from _lk l where l.link_type_id = lt and l.from_member_id = o.m and l.to_member_id = o.e);
    end if;
  else  -- covered
    if not (p_body->>'subject_column' = any (cols)) or not (p_body->>'qualifier_column' = any (cols)) then
      raise exception 'check % must name claim columns', p_code; end if;
    execute format($q$
      insert into _obs
      select c.%1$I, c.%2$I, null, count(*)
      from ul.claim c
      where c.tenant_id = ul.t() and c.application_id = $1 and c.scenario_id = $2 and c.period_id = $3 and c.workspace_id is null
        and exists (select 1 from ul.member_attr v join ul.attr_definition ad on ad.tenant_id = v.tenant_id and ad.attr_id = v.attr_id
                    where v.tenant_id = c.tenant_id and v.member_id = c.%1$I and ad.code = $4 and v.value = 'true'::jsonb and v.tx_to is null)
        and not exists (select 1 from ul.claim_retraction r where r.tenant_id = c.tenant_id and r.scenario_class = c.scenario_class
                        and r.fiscal_year = c.fiscal_year and r.claim_id = c.claim_id)
      group by 1, 2 having sum(c.amount) <> 0$q$, p_body->>'subject_column', p_body->>'qualifier_column')
    using p_app, p_scenario, p_period, p_body->>'subject_attr';
    return query
    select 'covered', p_code, (select code from ul.member where tenant_id = ul.t() and member_id = o.m) || ' x ' ||
           (select code from ul.member where tenant_id = ul.t() and member_id = o.e),
           'booked (' || o.n || ' lines) with no ' || (p_body->>'link_type') || ' link covering it'
    from _obs o
    where not exists (select 1 from _lk l where l.link_type_id = lt and l.to_member_id = o.m and l.qualifier_member_id = o.e);
  end if;
  perform set_config('ul.clearance', v_caller, true);
end $$;

-- ---------------------------------------------------------------------------------------------
-- 9. The dependency semantic: what depends on what, critical path and the rule graph.
--    Dependency links say "from needs to". Every engine below reads the semantic, never a link type's name.
-- ---------------------------------------------------------------------------------------------
-- Everything that needs a member, directly or through others, as at a date (a change set overlaid): the impact of
-- retiring a well's processing platform, a cluster a training run needs, a close task others wait for.
create function ul.dependents(p_member int, p_date date, p_cs uuid default null)
returns table (member_id int, link_type text, depth int) language sql stable as $$
  with recursive dl as materialized (
    select l.from_member_id f, l.to_member_id x, t.code from ul.links_at(p_date, null, p_cs) l
    join ul.link_type t on t.tenant_id = ul.t() and t.link_type_id = l.link_type_id
    where t.semantic = 'dependency' and l.from_member_id is not null and l.to_member_id is not null),
  up as (select f, code, 1 as n from dl where x = p_member
         union
         select dl.f, dl.code, up.n + 1 from up join dl on dl.x = up.f where up.n < 64)
  select f, min(code), min(n) from up group by f $$;
grant execute on function ul.dependents(int, date, uuid) to app;

-- Critical path of one dependency link type whose members carry a duration attribute (a close calendar: a task
-- needs the tasks it links to). Earliest and latest start, slack, and whether the task is on the critical path.
-- Forward and backward passes are relaxed to a fixed point, so the cost is the graph's depth times its size.
create function ul.critical_path(p_app int, p_type text, p_duration_attr text, p_date date, p_cs uuid default null)
returns table (task text, duration numeric, early_start numeric, early_finish numeric, late_start numeric, slack numeric, critical bool)
language plpgsql as $$
declare lt ul.link_type; n int; k int := 0; finish numeric;
begin
  select * into lt from ul.link_type where tenant_id = ul.t() and application_id = p_app and code = p_type;
  if lt.semantic is distinct from 'dependency' then raise exception 'critical path reads a dependency link type, not %', p_type; end if;
  if lt.from_dim_id is distinct from lt.to_dim_id then raise exception 'critical path needs both ends of % in one dimension', p_type; end if;
  create temp table if not exists _cpe (succ int, pred int) on commit drop;
  create temp table if not exists _cpt (t int primary key, d numeric, es numeric, ef numeric, ls numeric, lf numeric) on commit drop;
  truncate _cpe; truncate _cpt;
  insert into _cpe select from_member_id, to_member_id from ul.links_at(p_date, null, p_cs) where link_type_id = lt.link_type_id;
  insert into _cpt
  select m.member_id, coalesce((select (v.value #>> '{}')::numeric from ul.member_attr v join ul.attr_definition ad
                                on ad.tenant_id = v.tenant_id and ad.attr_id = v.attr_id and ad.code = p_duration_attr
                                where v.tenant_id = ul.t() and v.member_id = m.member_id and v.valid @> p_date and v.tx_to is null limit 1), 0), 0, 0, 0, 0
  from ul.member m where m.tenant_id = ul.t() and m.dim_id = lt.from_dim_id and ul.state_at(m.member_id, p_date) = 'active'
    and (exists (select 1 from _cpe where succ = m.member_id) or exists (select 1 from _cpe where pred = m.member_id));
  update _cpt set ef = d;
  loop    -- forward pass: a task starts when every task it needs has finished
    update _cpt c set es = x.es, ef = x.es + c.d
    from (select e.succ, max(p.ef) es from _cpe e join _cpt p on p.t = e.pred group by e.succ) x
    where x.succ = c.t and x.es > c.es;
    get diagnostics n = row_count; k := k + 1;
    exit when n = 0 or k > 10000;
  end loop;
  select max(ef) into finish from _cpt;
  update _cpt set lf = finish, ls = finish - d;
  k := 0;
  loop    -- backward pass: a task must finish before every task that needs it starts
    update _cpt c set lf = x.lf, ls = x.lf - c.d
    from (select e.pred, min(s.ls) lf from _cpe e join _cpt s on s.t = e.succ group by e.pred) x
    where x.pred = c.t and x.lf < c.lf;
    get diagnostics n = row_count; k := k + 1;
    exit when n = 0 or k > 10000;
  end loop;
  return query select m.code, c.d, c.es, c.ef, c.ls, c.ls - c.es, c.ls = c.es
  from _cpt c join ul.member m on m.tenant_id = ul.t() and m.member_id = c.t order by c.es, m.code;
end $$;
grant execute on function ul.critical_path(int, text, text, date, uuid) to app;

-- The rule graph: definition -> definition it reads (definition_ref, written by the loader from the body) and
-- definition -> definition it must follow (dependency links between definitions: a supply plan after the demand
-- plan). Nodes are kind and code, so a new version keeps its place in the graph.
create function ul.rule_graph(p_app int)
returns table (from_kind text, from_code text, to_kind text, to_code text, source text) language sql stable as $$
  select distinct d.kind, d.code, t.kind, t.code, 'reads'
  from ul.definition_ref r join ul.definition d on d.tenant_id = r.tenant_id and d.definition_id = r.definition_id
  join ul.definition t on t.tenant_id = r.tenant_id and t.definition_id = r.to_definition_id
  where r.tenant_id = ul.t() and d.application_id = p_app and d.tx_to is null     -- a draft counts: its cycle is refused before it activates
  union
  select distinct d.kind, d.code, t.kind, t.code, lt.code
  from ul.link l join ul.link_type lt on lt.tenant_id = l.tenant_id and lt.link_type_id = l.link_type_id and lt.semantic = 'dependency'
  join ul.definition d on d.tenant_id = l.tenant_id and d.definition_id = l.from_definition_id
  join ul.definition t on t.tenant_id = l.tenant_id and t.definition_id = l.to_definition_id
  where l.tenant_id = ul.t() and lt.application_id = p_app and l.change_set_id is null and l.tx_to is null
  union
  -- decision 76: a compiled rule or contract reads (model, account) cells another one writes. The loader writes each read
  -- as two references, $.reads[i].account and $.reads[i].model, and each target as $.target[i].account and .model, so
  -- Salaries in Workforce and Salaries in Opex are different nodes. A rule's read of its own earlier months is no edge.
  select distinct d.kind, d.code, t.kind, t.code, 'reads cell'
  from ul.definition_ref ra
  join ul.definition_ref rm on rm.tenant_id = ra.tenant_id and rm.definition_id = ra.definition_id
                           and rm.path = left(ra.path, length(ra.path) - length('account')) || 'model'
  join ul.definition_ref ta on ta.tenant_id = ra.tenant_id and ta.ref_role = 'target' and ta.path like '$.target[%].account'
                           and ta.to_member_id = ra.to_member_id
  join ul.definition_ref tm on tm.tenant_id = ta.tenant_id and tm.definition_id = ta.definition_id
                           and tm.path = left(ta.path, length(ta.path) - length('account')) || 'model' and tm.to_model_id = rm.to_model_id
  join ul.definition d on d.tenant_id = ra.tenant_id and d.definition_id = ra.definition_id
  join ul.definition t on t.tenant_id = ta.tenant_id and t.definition_id = ta.definition_id
  where ra.tenant_id = ul.t() and ra.ref_role = 'reads' and ra.path like '$.reads[%].account'
    and d.application_id = p_app and t.application_id = p_app and d.tx_to is null and t.tx_to is null and d.code <> t.code
    -- decision 119: rules of one declared loop read each other in the same month on purpose; the engine solves the loop
    -- to the cent. Only edges inside the loop are left out, so a cycle that passes through any other rule is still refused
    and (d.body->'compiled'->'loop'->>'name' is null or d.body->'compiled'->'loop'->>'name' is distinct from t.body->'compiled'->'loop'->>'name') $$;

-- Rules in the order they can run: level 0 needs nothing, level n needs only lower levels. A cycle is refused.
create function ul.rule_order(p_app int)
returns table (kind text, code text, level int) language plpgsql as $$
declare n int; v_lvl int := 0; total int;
begin
  create temp table if not exists _rg (fk text, fc text, tk text, tc text) on commit drop;
  create temp table if not exists _ro (k text, c text, lvl int, primary key (k, c)) on commit drop;
  truncate _rg; truncate _ro;
  insert into _rg select g.from_kind, g.from_code, g.to_kind, g.to_code from ul.rule_graph(p_app) g;
  select count(*) into total from (select fk, fc from _rg union select tk, tc from _rg) x;
  loop
    insert into _ro
    select x.k, x.c, v_lvl from (select fk k, fc c from _rg union select tk, tc from _rg) x
    where not exists (select 1 from _ro where _ro.k = x.k and _ro.c = x.c)
      and not exists (select 1 from _rg g where g.fk = x.k and g.fc = x.c
                      and not exists (select 1 from _ro r where r.k = g.tk and r.c = g.tc and r.lvl < v_lvl));
    get diagnostics n = row_count;
    exit when n = 0;
    v_lvl := v_lvl + 1;
  end loop;
  if (select count(*) from _ro) < total then
    raise exception 'the rule graph has a cycle through %', (select string_agg(fk || ' ' || fc, ', ') from _rg g
      where not exists (select 1 from _ro r where r.k = g.fk and r.c = g.fc));
  end if;
  return query select _ro.k, _ro.c, _ro.lvl from _ro order by 3, 1, 2;
end $$;

-- A rule graph never cycles: checked after every statement that adds a definition reference or a dependency link
-- between definitions. Member-to-member dependency cycles are refused by ul.link_cycle_check like any other.
create function ul.rule_graph_check() returns trigger language plpgsql as $$
declare a int;
begin
  if nullif(current_setting('ul.tenant', true), '') is null then return null; end if;
  if tg_table_name = 'link' then
    if not exists (select 1 from new_rows where from_definition_id is not null and to_definition_id is not null) then return null; end if;
  end if;
  for a in select distinct d.application_id from ul.definition d where d.tenant_id = ul.t() and d.application_id is not null loop
    perform count(*) from ul.rule_order(a);
  end loop;
  return null;
end $$;
create trigger definition_ref_acyclic after insert on ul.definition_ref referencing new table as new_rows
  for each statement execute function ul.rule_graph_check();
create trigger link_definition_acyclic after insert on ul.link referencing new table as new_rows
  for each statement execute function ul.rule_graph_check();


-- ---------------------------------------------------------------------------------------------
-- 10. Lineage in reads: where history goes when a member is renamed, merged or split. A lineage link says
--     "from was succeeded by to from this date, with this share" (shares sum to one per member). Successors are
--     followed to the end of the chain (a rename of a merged member), shares multiplied, as at a date. An as-is
--     read re-keys an old member's claims to its successors before it maps them; an as-was read leaves history
--     where it was booked. Claims are never moved: the restatement is a read.
-- ---------------------------------------------------------------------------------------------
create function ul.successors(p_date date, p_tx bigint default null)
returns table (member_id int, successor_id int, weight numeric) language sql stable as $$
  with recursive lk as materialized (
    select l.from_member_id f, l.to_member_id x, l.weight w from ul.links_at(p_date, p_tx) l
    join ul.link_type t on t.tenant_id = ul.t() and t.link_type_id = l.link_type_id and t.semantic = 'lineage'),
  walk as (select f s, x e, w, 1 n from lk
           union all
           select walk.s, lk.x, walk.w * lk.w, walk.n + 1 from walk join lk on lk.f = walk.e where walk.n < 64)
  select s, e, sum(w) from walk where not exists (select 1 from lk where lk.f = walk.e) group by s, e $$;
grant execute on function ul.successors(date, bigint) to app;


-- ---------------------------------------------------------------------------------------------
-- 11. Valid combinations for plan input (decision 74, the open item of the schema v6 review). Which members may be
--     planned together is not a list of cells an administrator keeps: it is read from the links the application
--     already declares, as at the plan's period. A link type says where a member belongs when its semantic is a
--     mapping, an assignment or a membership (or an allocation that opts in) and both of its ends are booked
--     dimensions: a cost centre books to its entity, a position to its cost centres. Rules chain through booked
--     dimensions (position > cost centre > entity, checked when the line leaves the cost centre blank) and through
--     an equivalence into a dimension that is not booked (a cost centre that is a store plans only in its store's
--     channel). The checks:
--       - a line's pair is allowed when the links reach the second member from the first in the period (any day of
--         it, so a mid-month move allows both), from the first member or anything under it in its trees (plan grain:
--         a cost centre group plans where its cost centres book), to the second member or anything above or under it;
--       - a member with no link of an optional type, or that is no store at all, is not constrained by that rule;
--         a member with no link of a required type (min_per_from 1) cannot be planned until it has one;
--       - an exception is a link of an exception type (input_check 'allow') between the same two dimensions: a dated
--         membership added only through an approved change set (preparer and approver differ, never an agent).
--     Every writer of plan, forecast and what-if claims passes the same check (statement trigger below); the ledger
--     API runs it first so it can name the line, and an agent's proposed input is refused when it is proposed.
--     Actuals are never refused for it: they record what happened. A journal proposal gets it as a flag.
-- ---------------------------------------------------------------------------------------------

-- The claim column a booked dimension is written to; null for a dimension that is not booked
create function ul.dim_column(p_dim int) returns text language sql stable as $$
  select case d.role when 'entity' then 'entity_id' when 'account' then 'account_id' when 'counterparty' then 'counterparty_id'
                     when 'book' then 'book_id' when 'custom' then 'd' || d.slot end
  from ul.dim d where d.tenant_id = ul.t() and d.dim_id = p_dim $$;

-- The rules an application's links make, derived from its link types (nothing to maintain). A rule is a path from
-- one booked dimension to another: rule steps (a constraining link type, forward) and lifts (an equivalence, either
-- way, into or out of a dimension that is not booked). middle_cols: booked dimensions the path passes through; the
-- rule applies to a line only when those are blank (otherwise the shorter rules already decide).
create function ul.input_rules(p_app int)
returns table (rule text, from_dim int, to_dim int, from_col text, to_col text, middle_cols text[], step_type int[],
               step_dir int[], step_kind text[], step_req bool[], exception_types int[], open_detail bool)
language sql stable as $$
  with recursive booked as materialized (
    select d.dim_id, ul.dim_column(d.dim_id) col from ul.dim d
    where d.tenant_id = ul.t() and d.application_id = p_app and ul.dim_column(d.dim_id) is not null),
  edges as materialized (
    select t.link_type_id, t.code, t.from_dim_id a, t.to_dim_id b, 1 dir, 'rule' kind, t.min_per_from = 1 req, t.sensitivity
    from ul.link_type t
    where t.tenant_id = ul.t() and t.application_id = p_app and t.from_kind = 'member' and t.to_kind = 'member'
      and t.from_dim_id <> t.to_dim_id
      and ((t.input_check = 'auto' and t.semantic in ('mapping', 'assignment', 'membership')) or t.input_check = 'on')
    union all
    select t.link_type_id, t.code, x.a, x.b, x.dir, 'lift', false, t.sensitivity
    from ul.link_type t cross join lateral (values (t.from_dim_id, t.to_dim_id, 1), (t.to_dim_id, t.from_dim_id, -1)) x(a, b, dir)
    where t.tenant_id = ul.t() and t.application_id = p_app and t.semantic = 'equivalence' and t.from_kind = 'member'
      and t.to_kind = 'member' and t.input_check <> 'off'
      and (exists (select 1 from booked where dim_id = x.a)) <> (exists (select 1 from booked where dim_id = x.b))),
  walk as (
    select bk.dim_id start, e.b cur, array[e.link_type_id] lt, array[e.dir] dir, array[e.kind] kind, array[e.req] req,
           array[e.code] codes, array[bk.dim_id, e.b] dims, (e.kind = 'rule')::int nrule, e.sensitivity in ('none', 'internal') open
    from booked bk join edges e on e.a = bk.dim_id
    union all
    select w.start, e.b, w.lt || e.link_type_id, w.dir || e.dir, w.kind || e.kind, w.req || e.req, w.codes || e.code, w.dims || e.b,
           w.nrule + (e.kind = 'rule')::int, w.open and e.sensitivity in ('none', 'internal')
    from walk w join edges e on e.a = w.cur
    where not e.b = any (w.dims) and w.nrule + (e.kind = 'rule')::int <= 3 and cardinality(w.lt) < 6
      -- a dimension that is not booked is passed only from a lift to a rule step or from a rule step to a lift
      and (exists (select 1 from booked where dim_id = w.cur) or w.kind[cardinality(w.kind)] <> e.kind))
  select array_to_string(w.codes, ' > '), w.start, w.cur, (select col from booked where dim_id = w.start),
         (select col from booked where dim_id = w.cur),
         array(select b.col from unnest(w.dims[2:cardinality(w.dims) - 1]) m join booked b on b.dim_id = m),
         w.lt, w.dir, w.kind, w.req,
         array(select x.link_type_id from ul.link_type x where x.tenant_id = ul.t() and x.application_id = p_app
                 and x.input_check = 'allow' and x.from_dim_id = w.start and x.to_dim_id = w.cur order by 1),
         w.open
  from walk w
  where exists (select 1 from booked where dim_id = w.cur) and w.nrule >= 1 $$;

-- The lines to check: whoever calls ul.combination_violations fills this first (the trigger, the API, the AI checks)
create function ul.combo_lines_reset() returns void language plpgsql as $$
begin
  create temp table if not exists _combo_lines (n int, application_id int, period_id int, entity_id int, account_id int,
    counterparty_id int, book_id int, d1 int, d2 int, d3 int, d4 int, d5 int, d6 int, d7 int, d8 int, d9 int, d10 int) on commit drop;
  truncate _combo_lines;
end $$;

-- One step of a rule over the frontier (_combo_f: start member, period, current member). p_track: record the
-- frontier members with no link of this step (_combo_u: 'open' when that leaves the start member unconstrained,
-- 'gap' when a required link is missing).
create function ul.combo_step(p_type int, p_dir int, p_kind text, p_req bool, p_track bool) returns void language plpgsql as $$
begin
  create temp table if not exists _combo_g (a int, pid int, pend date, prange daterange, m int) on commit drop;
  truncate _combo_g;
  if p_track and p_dir = 1 then
    insert into _combo_u
    select distinct f.a, f.pid, case when p_kind = 'lift' or not p_req then 'open' else 'gap' end from _combo_f f
    where not exists (select 1 from ul.link l where l.tenant_id = ul.t() and l.link_type_id = p_type and l.from_member_id = f.m
                        and l.change_set_id is null and l.tx_to is null
                        and ((p_kind = 'lift' and l.valid @> f.pend) or (p_kind <> 'lift' and l.valid && f.prange)));
  elsif p_track then
    insert into _combo_u
    select distinct f.a, f.pid, case when p_kind = 'lift' or not p_req then 'open' else 'gap' end from _combo_f f
    where not exists (select 1 from ul.link l where l.tenant_id = ul.t() and l.link_type_id = p_type and l.to_member_id = f.m
                        and l.change_set_id is null and l.tx_to is null
                        and ((p_kind = 'lift' and l.valid @> f.pend) or (p_kind <> 'lift' and l.valid && f.prange)));
  end if;
  if p_dir = 1 then
    insert into _combo_g select distinct f.a, f.pid, f.pend, f.prange, l.to_member_id from _combo_f f
      join ul.link l on l.tenant_id = ul.t() and l.link_type_id = p_type and l.from_member_id = f.m and l.change_set_id is null and l.tx_to is null
     where (p_kind = 'lift' and l.valid @> f.pend) or (p_kind <> 'lift' and l.valid && f.prange);
  else
    insert into _combo_g select distinct f.a, f.pid, f.pend, f.prange, l.from_member_id from _combo_f f
      join ul.link l on l.tenant_id = ul.t() and l.link_type_id = p_type and l.to_member_id = f.m and l.change_set_id is null and l.tx_to is null
     where (p_kind = 'lift' and l.valid @> f.pend) or (p_kind <> 'lift' and l.valid && f.prange);
  end if;
  truncate _combo_f;
  insert into _combo_f select * from _combo_g;
  if (select count(*) > 5000 from (select 1 from _combo_f limit 5001) z) then analyze _combo_f; end if;
end $$;

-- Members whose rules into the same dimension leave nothing to plan on: two or more rules constrain the member and
-- no member of the other dimension is allowed by all of them (a store whose location is not its cost centre's
-- location). A master-data check: run it before go-live and after a change set, or a planner meets it as a refusal.
create function ul.input_rule_conflicts(p_app int, p_date date)
returns table (from_dim text, member text, to_dim text, rules text[], allowed jsonb) language plpgsql as $$
#variable_conflict use_column
declare r record; i int; v_clear text := current_setting('ul.clearance', true);
begin
  create temp table if not exists _combo_f (a int, pid int, pend date, prange daterange, m int) on commit drop;
  create temp table if not exists _combo_x (rule text, fd int, td int, a int, m int) on commit drop;
  truncate _combo_x;
  perform set_config('ul.clearance', 'restricted', true);
  for r in select ir.* from ul.input_rules(p_app) ir
           where (ir.from_dim, ir.to_dim) in (select z.from_dim, z.to_dim from ul.input_rules(p_app) z group by 1, 2 having count(*) > 1) loop
    truncate _combo_f;
    insert into _combo_f
    select distinct x.a, 0, p_date, daterange(p_date, p_date, '[]'), x.a
    from (select case when r.step_dir[1] = 1 then l.from_member_id else l.to_member_id end a from ul.link l
          where l.tenant_id = ul.t() and l.link_type_id = r.step_type[1] and l.change_set_id is null and l.tx_to is null and l.valid @> p_date) x;
    for i in 1 .. cardinality(r.step_type) loop
      perform ul.combo_step(r.step_type[i], r.step_dir[i], r.step_kind[i], r.step_req[i], false);
    end loop;
    insert into _combo_x select r.rule, r.from_dim, r.to_dim, f.a, f.m from _combo_f f;
  end loop;
  perform set_config('ul.clearance', coalesce(v_clear, ''), true);
  return query
  with k as (select fd, td, a, count(distinct rule) n from _combo_x group by 1, 2, 3 having count(distinct rule) > 1),
       common as (select x.fd, x.td, x.a, x.m from _combo_x x join k using (fd, td, a) group by 1, 2, 3, 4 having count(distinct x.rule) = max(k.n))
  select fdim.code, mm.code, tdim.code,
         (select array_agg(distinct x.rule order by x.rule) from _combo_x x where x.fd = k.fd and x.td = k.td and x.a = k.a),
         (select jsonb_object_agg(q.rule, q.ms) from (select x.rule, jsonb_agg(m2.code order by m2.code) ms from _combo_x x
            join ul.member m2 on m2.tenant_id = ul.t() and m2.member_id = x.m where x.fd = k.fd and x.td = k.td and x.a = k.a group by x.rule) q)
  from k join ul.dim fdim on fdim.tenant_id = ul.t() and fdim.dim_id = k.fd join ul.dim tdim on tdim.tenant_id = ul.t() and tdim.dim_id = k.td
  join ul.member mm on mm.tenant_id = ul.t() and mm.member_id = k.a
  where not exists (select 1 from common c where c.fd = k.fd and c.td = k.td and c.a = k.a)
  order by 1, 2, 3;
end $$;

-- Every line of _combo_lines on a combination the links do not allow, one row per line and rule. Runs with full
-- visibility of the links (a rule must not fail because the caller may not see a personal link); the members the
-- links allow are named only when every link type in the rule is open to everyone.
create function ul.combination_violations()
returns table (n int, rule text, from_col text, from_member int, to_col text, to_member int, period_id int, reason text,
               allowed int[], exception_types int[])
language plpgsql as $$
#variable_conflict use_column
declare r record; app int; i int; cnt bigint; hier_a int[]; hier_b int[]; mid text;
        v_clear text := current_setting('ul.clearance', true); v_scope text := current_setting('ul.entity_scope', true);
begin
  create temp table if not exists _combo_t (a int, b int, pid int, pend date, prange daterange, ok bool) on commit drop;
  create temp table if not exists _combo_f (a int, pid int, pend date, prange daterange, m int) on commit drop;
  create temp table if not exists _combo_s (a int, pid int, pend date, prange daterange, m int) on commit drop;
  create temp table if not exists _combo_u (a int, pid int, how text) on commit drop;
  create temp table if not exists _combo_al (a int, pid int, m int, via text) on commit drop;
  create temp table if not exists _combo_r (b int, pid int, x int) on commit drop;
  create temp table if not exists _combo_v (n int, rule text, from_col text, from_member int, to_col text, to_member int,
    period_id int, reason text, allowed int[], exception_types int[]) on commit drop;
  truncate _combo_v;
  perform set_config('ul.clearance', 'restricted', true);
  perform set_config('ul.entity_scope', 'all', true);
  for app in select distinct l.application_id from _combo_lines l loop
    for r in select * from ul.input_rules(app) loop
      mid := coalesce((select string_agg(format(' and l.%I is null', c), '') from unnest(r.middle_cols) c), '');
      truncate _combo_t;
      execute format('insert into _combo_t select distinct l.%I, l.%I, l.period_id, p.ends, daterange(p.starts, p.ends, ''[]''), false
                      from _combo_lines l join ul.period p on p.tenant_id = ul.t() and p.period_id = l.period_id
                      where l.application_id = $1 and l.%I is not null and l.%I is not null%s',
                     r.from_col, r.to_col, r.from_col, r.to_col, mid) using app;
      get diagnostics cnt = row_count;
      if cnt = 0 then continue; end if;
      if cnt > 5000 then analyze _combo_t; end if;
      -- 1. the quick test, enough for nearly every line: the booked member's own links reach the other member
      if cardinality(r.step_type) = 1 then
        update _combo_t t set ok = true where exists (
          select 1 from ul.link l where l.tenant_id = ul.t() and l.link_type_id = r.step_type[1] and l.change_set_id is null
            and l.tx_to is null and l.from_member_id = t.a and l.to_member_id = t.b and l.valid && t.prange);
      else
        truncate _combo_f;
        insert into _combo_f select distinct t.a, t.pid, t.pend, t.prange, t.a from _combo_t t;
        for i in 1 .. cardinality(r.step_type) loop
          perform ul.combo_step(r.step_type[i], r.step_dir[i], r.step_kind[i], r.step_req[i], false);
        end loop;
        update _combo_t t set ok = true where exists (select 1 from _combo_f f where f.a = t.a and f.pid = t.pid and f.m = t.b);
      end if;
      if not exists (select 1 from _combo_t where not ok) then continue; end if;
      -- 2. the rest: the start member's subtree in its trees, members with no link, exceptions, the other member's
      --    ancestors and descendants
      select array_agg(link_type_id) into hier_a from ul.link_type where tenant_id = ul.t() and application_id = app and semantic = 'hierarchy' and from_dim_id = r.from_dim;
      select array_agg(link_type_id) into hier_b from ul.link_type where tenant_id = ul.t() and application_id = app and semantic = 'hierarchy' and from_dim_id = r.to_dim;
      truncate _combo_s; truncate _combo_u; truncate _combo_al; truncate _combo_r;
      analyze _combo_t;
      insert into _combo_s
      with recursive s as (
        select distinct t.a, t.pid, t.pend, t.prange, t.a m from _combo_t t where not t.ok
        union
        select s.a, s.pid, s.pend, s.prange, l.from_member_id from s join ul.link l on l.tenant_id = ul.t() and l.to_member_id = s.m
          and l.link_type_id = any (coalesce(hier_a, '{}')) and l.change_set_id is null and l.tx_to is null and l.valid @> s.pend)
      select * from s;
      analyze _combo_s;
      truncate _combo_f;
      insert into _combo_f select * from _combo_s;
      for i in 1 .. cardinality(r.step_type) loop
        perform ul.combo_step(r.step_type[i], r.step_dir[i], r.step_kind[i], r.step_req[i], true);
      end loop;
      insert into _combo_al select distinct f.a, f.pid, f.m, 'rule' from _combo_f f;
      insert into _combo_al select distinct s.a, s.pid, l.to_member_id, 'exception' from _combo_s s
        join ul.link l on l.tenant_id = ul.t() and l.from_member_id = s.m and l.link_type_id = any (r.exception_types)
         and l.change_set_id is null and l.tx_to is null and l.valid && s.prange;
      insert into _combo_r
      with recursive seed as (select distinct t.b, t.pid, t.pend from _combo_t t where not t.ok),
      up as (
        select b, pid, pend, b x from seed
        union
        select up.b, up.pid, up.pend, l.to_member_id from up join ul.link l on l.tenant_id = ul.t() and l.from_member_id = up.x
          and l.link_type_id = any (coalesce(hier_b, '{}')) and l.change_set_id is null and l.tx_to is null and l.valid @> up.pend),
      down as (
        select b, pid, pend, b x from seed
        union
        select down.b, down.pid, down.pend, l.from_member_id from down join ul.link l on l.tenant_id = ul.t() and l.to_member_id = down.x
          and l.link_type_id = any (coalesce(hier_b, '{}')) and l.change_set_id is null and l.tx_to is null and l.valid @> down.pend)
      select b, pid, x from up union select b, pid, x from down;
      analyze _combo_r; analyze _combo_al; analyze _combo_u;
      update _combo_t t set ok = true where not t.ok and (
        exists (select 1 from _combo_u u where u.a = t.a and u.pid = t.pid and u.how = 'open')
        or exists (select 1 from _combo_r x join _combo_al al on al.m = x.x and al.pid = x.pid
                   where al.a = t.a and x.b = t.b and x.pid = t.pid));
      -- what the links allow, once per start member and period (named in the refusal)
      execute format('insert into _combo_v
        with alw as (select al.a, al.pid, bool_or(al.via = ''rule'') has_rule, (array_agg(distinct al.m order by al.m))[1:6] ms
                     from _combo_al al group by al.a, al.pid)
        select l.n, $1, $2, t.a, $3, t.b, t.pid,
               case when coalesce(alw.has_rule, false) then ''not_allowed'' else ''no_link'' end,
               case when $4 then alw.ms end,
               $5
        from _combo_t t left join alw on alw.a = t.a and alw.pid = t.pid
        join _combo_lines l on l.application_id = $6 and l.period_id = t.pid and l.%I = t.a and l.%I = t.b%s
        where not t.ok', r.from_col, r.to_col, mid)
      using r.rule, r.from_col, r.to_col, r.open_detail, r.exception_types, app;
    end loop;
  end loop;
  perform set_config('ul.clearance', coalesce(v_clear, ''), true);
  perform set_config('ul.entity_scope', coalesce(v_scope, ''), true);
  analyze _combo_v;                     -- callers join it back to their lines
  return query select * from _combo_v v order by v.n, v.rule;
end $$;

-- The words for one violation: which members, which period, what the links allow, and how an exception is made
create function ul.combination_message(p_rule text, p_from int, p_to int, p_period int, p_reason text, p_allowed int[], p_exc int[])
returns text language sql stable as $$
  with m as (select mm.member_id, d.code dim, mm.code from ul.member mm join ul.dim d on d.tenant_id = mm.tenant_id and d.dim_id = mm.dim_id
             where mm.tenant_id = ul.t() and mm.member_id in (p_from, p_to))
  select case when p_reason = 'no_link'
              then format('%s %s has no %s link in %s, so it cannot be planned with %s %s',
                          f.dim, f.code, p_rule, (select label from ul.period where tenant_id = ul.t() and period_id = p_period), t.dim, t.code)
              else format('%s %s with %s %s in %s is not a combination the links allow (%s: %s goes to %s)',
                          f.dim, f.code, t.dim, t.code, (select label from ul.period where tenant_id = ul.t() and period_id = p_period), p_rule, f.code,
                          coalesce((select string_agg(z.code, ', ' order by z.member_id) from ul.member z where z.tenant_id = ul.t() and z.member_id = any (p_allowed)), 'members not shown to this caller'))
         end ||
         case when cardinality(p_exc) > 0
              then format('; an exception is a %s link with an end date, approved in a change set',
                          (select string_agg(code, ' or ' order by code) from ul.link_type where tenant_id = ul.t() and link_type_id = any (p_exc)))
              else '; no exception type is declared for this pair' end
  from m f, m t where f.member_id = p_from and t.member_id = p_to $$;

-- Every writer of plan, forecast and what-if claims: the loader, the engine, the API, a bulk load. Once per statement.
create function ul.claim_combinations() returns trigger language plpgsql as $$
declare v record; k bigint;
begin
  if not exists (select 1 from new_rows where scenario_class <> 'actual') then return null; end if;
  perform ul.combo_lines_reset();
  insert into _combo_lines
  select row_number() over (), application_id, period_id, entity_id, account_id, counterparty_id, book_id,
         d1, d2, d3, d4, d5, d6, d7, d8, d9, d10
  from new_rows where scenario_class <> 'actual';
  select count(*) into k from ul.combination_violations();
  if k > 0 then
    select * into v from _combo_v order by n, rule limit 1;
    raise exception '%', 'plan input on a combination the links do not allow: '
      || ul.combination_message(v.rule, v.from_member, v.to_member, v.period_id, v.reason, v.allowed, v.exception_types)
      || case when k > 1 then format(' (and %s more)', k - 1) else '' end
      using errcode = 'check_violation';
  end if;
  return null;
end $$;
create trigger claim_input_combinations after insert on claim referencing new table as new_rows
  for each statement execute function ul.claim_combinations();
