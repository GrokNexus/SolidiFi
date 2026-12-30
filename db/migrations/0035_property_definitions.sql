-- Master data step MD0 (section 12 item 93), first part: decisions 213 and 214. A property definition gains its
-- checks, its source (inherited along a named tree), a default and the platform flag, and types gain percent and
-- decimal; a definition changes only by tightening (ul.attr_definition_guard, replacing the append-only trigger);
-- every typed value is checked as it is written (ul.attr_value_check). An inherited value resolves at apply with its
-- origin (ul.attr_resolve, ul.attr_reresolve, ul.cs_resolve called from ul.cs_apply, ul.attr_resolve_all for direct
-- loads) and the preview lists the follow-ons (ul.cs_follow_ons in ledger.cs_preview). Functions from a fresh build's
-- definitions (db/tools/migration_draft.py), checked by scripts/check_migrations.sh.
alter table ul.attr_definition drop constraint attr_definition_data_type_check;
alter table ul.attr_definition add constraint attr_definition_data_type_check
  check (data_type in ('text','number','date','bool','member','list','percent','decimal'));
alter table ul.attr_definition add column checks jsonb, add column source text not null default 'value' check (source in ('value', 'inherit')),
  add column inherit_tree text, add column default_value jsonb, add column platform bool not null default false;
alter table ul.attr_definition add constraint attr_definition_inherit_tree check ((source = 'inherit') = (inherit_tree is not null));
alter table ul.member_attr add column origin text not null default 'typed' check (origin in ('typed', 'inherited', 'default')),
  add column origin_member_id int;
set search_path = ul, public;
set check_function_bodies = off;   -- functions refer to each other; pg_dump loads them the same way
CREATE OR REPLACE FUNCTION ledger.cs_preview(p_cs uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'ul', 'pg_temp'
AS $function$
declare c ul.change_set := ul.cs_of_login(p_cs);
begin
  return jsonb_build_object('change_set', c.change_set_id, 'kind', c.kind, 'title', c.title, 'status', c.status,
    'effective', c.effective, 'created_by', c.created_by, 'fingerprint', encode(ul.cs_fingerprint(p_cs), 'hex'),
    'items', coalesce((select jsonb_agg(jsonb_build_object('item', i.item_no, 'kind', i.kind, 'op', i.op, 'key', i.object_key,
        'before', i.before, 'after', i.after, 'reason', i.reason, 'author', i.author_id, 'evidence', i.evidence,
        'validation', i.validation, 'outcome', i.outcome) order by i.item_no)
      from ul.change_item i where i.tenant_id = c.tenant_id and i.change_set_id = p_cs), '[]'::jsonb),
    'first_children', coalesce((select jsonb_agg(to_jsonb(f)) from ul.cs_first_children(p_cs) f), '[]'::jsonb),
    -- decision 214: the members whose inherited values the set changes
    'follow_ons', coalesce((select jsonb_agg(to_jsonb(f)) from ul.cs_follow_ons(p_cs) f), '[]'::jsonb),
    -- a structure request's staged links (DH5's request inbox): each add, and each end with the parent it leaves
    'links', coalesce((select jsonb_agg(jsonb_build_object('op', l.cs_op, 'type', lt.code, 'member', ul.member_code(l.from_member_id),
        'parent', ul.member_code(coalesce(l.to_member_id, e.to_member_id)), 'from', lower(l.valid)) order by l.link_id)
      from ul.link l join ul.link_type lt on lt.tenant_id = l.tenant_id and lt.link_type_id = l.link_type_id
      left join ul.link e on e.tenant_id = l.tenant_id and e.link_id = l.ends_link_id
      where l.tenant_id = c.tenant_id and l.change_set_id = p_cs), '[]'::jsonb));
end $function$;

CREATE OR REPLACE FUNCTION ul.attr_definition_guard()
 RETURNS trigger
 LANGUAGE plpgsql
AS $function$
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
end $function$;

revoke all on function ul.attr_definition_guard() from public;

grant execute on function ul.attr_definition_guard() to public;

grant execute on function ul.attr_definition_guard() to app;

grant execute on function ul.attr_definition_guard() to ledger_owner;

CREATE OR REPLACE FUNCTION ul.attr_reresolve(p_attr integer, p_from date, p_t bigint)
 RETURNS integer
 LANGUAGE plpgsql
AS $function$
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
end $function$;

revoke all on function ul.attr_reresolve(p_attr integer, p_from date, p_t bigint) from public;

grant execute on function ul.attr_reresolve(p_attr integer, p_from date, p_t bigint) to public;

grant execute on function ul.attr_reresolve(p_attr integer, p_from date, p_t bigint) to app;

grant execute on function ul.attr_reresolve(p_attr integer, p_from date, p_t bigint) to ledger_owner;

CREATE OR REPLACE FUNCTION ul.attr_resolve(p_attr integer, p_from date, p_cs uuid DEFAULT NULL::uuid)
 RETURNS TABLE(member_id integer, valid daterange, value jsonb, origin text, origin_member_id integer)
 LANGUAGE plpgsql
AS $function$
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
end $function$;

revoke all on function ul.attr_resolve(p_attr integer, p_from date, p_cs uuid) from public;

grant execute on function ul.attr_resolve(p_attr integer, p_from date, p_cs uuid) to public;

grant execute on function ul.attr_resolve(p_attr integer, p_from date, p_cs uuid) to app;

grant execute on function ul.attr_resolve(p_attr integer, p_from date, p_cs uuid) to ledger_owner;

CREATE OR REPLACE FUNCTION ul.attr_resolve_all(p_app integer, p_from date, p_t bigint)
 RETURNS jsonb
 LANGUAGE plpgsql
AS $function$
declare a record; out jsonb := '{}';
begin
  for a in select x.attr_id, x.code from ul.attr_definition x join ul.dim dm on dm.tenant_id = x.tenant_id and dm.dim_id = x.dim_id
           where x.tenant_id = ul.t() and dm.application_id = p_app and x.source = 'inherit' loop
    out := out || jsonb_build_object(a.code, ul.attr_reresolve(a.attr_id, p_from, p_t));
  end loop;
  return out;
end $function$;

revoke all on function ul.attr_resolve_all(p_app integer, p_from date, p_t bigint) from public;

grant execute on function ul.attr_resolve_all(p_app integer, p_from date, p_t bigint) to public;

grant execute on function ul.attr_resolve_all(p_app integer, p_from date, p_t bigint) to app;

grant execute on function ul.attr_resolve_all(p_app integer, p_from date, p_t bigint) to ledger_owner;

CREATE OR REPLACE FUNCTION ul.attr_value_check()
 RETURNS trigger
 LANGUAGE plpgsql
AS $function$
declare a ul.attr_definition; ck jsonb; n numeric;
begin
  new.origin := coalesce(new.origin, 'typed');   -- a writer that names every column (ul.dated_set) types its value
  select * into a from ul.attr_definition where tenant_id = new.tenant_id and attr_id = new.attr_id;
  ck := coalesce(a.checks, '{}');
  -- a number is a JSON number or exact decimal text ("111000.00"), so no value need pass through a float
  if a.data_type in ('number', 'percent', 'decimal') and not (jsonb_typeof(new.value) = 'number'
       or (jsonb_typeof(new.value) = 'string' and (new.value #>> '{}') ~ '^-?[0-9]+(\.[0-9]+)?$')) then
    raise exception 'attribute % takes a number, not %', a.code, new.value using errcode = 'UL422'; end if;
  if a.data_type in ('number', 'percent', 'decimal') then
    n := (new.value #>> '{}')::numeric;
    if (ck ? 'min' and n < (ck->>'min')::numeric) or (ck ? 'max' and n > (ck->>'max')::numeric) then
      raise exception 'attribute % takes % to %, not %', a.code, coalesce(ck->>'min', 'any'), coalesce(ck->>'max', 'any'), n using errcode = 'UL422'; end if;
  end if;
  if ck ? 'format' and not ((new.value #>> '{}') ~ (ck->>'format')) then
    raise exception 'attribute % value "%" does not match the format %', a.code, new.value #>> '{}', ck->>'format' using errcode = 'UL422'; end if;
  if new.origin = 'typed' and coalesce((ck->>'unique')::bool, false) and exists (
       select 1 from ul.member_attr o where o.tenant_id = new.tenant_id and o.attr_id = new.attr_id and o.member_id <> new.member_id
         and o.tx_to is null and o.valid && new.valid and o.value = new.value) then
    raise exception 'attribute % value % is held by another member on those dates (unique within %)', a.code, new.value,
      (select code from ul.dim where tenant_id = new.tenant_id and dim_id = a.dim_id) using errcode = 'UL422'; end if;
  -- set only at creation: a member's later rows may carry the same value (a split of its dates), never another
  if new.origin = 'typed' and coalesce((ck->>'set_once')::bool, false) and exists (
       select 1 from ul.member_attr o where o.tenant_id = new.tenant_id and o.attr_id = new.attr_id and o.member_id = new.member_id
         and o.origin = 'typed' and o.value <> new.value) then
    raise exception 'attribute % is set only at creation', a.code using errcode = 'UL422'; end if;
  return new;
end $function$;

revoke all on function ul.attr_value_check() from public;

grant execute on function ul.attr_value_check() to public;

grant execute on function ul.attr_value_check() to app;

grant execute on function ul.attr_value_check() to ledger_owner;

CREATE OR REPLACE FUNCTION ul.ci_apply(p_item ul.change_item, p_t bigint)
 RETURNS void
 LANGUAGE plpgsql
AS $function$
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
end $function$;

CREATE OR REPLACE FUNCTION ul.ci_stage(p_cs uuid, p_kind text, p_op text, p_key jsonb, p_after jsonb DEFAULT NULL::jsonb, p_reason text DEFAULT NULL::text, p_author uuid DEFAULT NULL::uuid, p_evidence jsonb DEFAULT NULL::jsonb)
 RETURNS integer
 LANGUAGE plpgsql
AS $function$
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
  insert into ul.change_item (tenant_id, change_set_id, item_no, kind, op, object_key, after, before, base_tx, reason, author_id, staged_tx, evidence)
  values (ul.t(), p_cs, n, p_kind, p_op, p_key, p_after, o.value, o.version, p_reason, coalesce(p_author, c.created_by),
          coalesce(nullif(current_setting('ul.tx', true), '')::bigint, c.created_tx), p_evidence);
  return n;
end $function$;

CREATE OR REPLACE FUNCTION ul.cs_apply(p_cs uuid, p_actor uuid)
 RETURNS bigint
 LANGUAGE plpgsql
AS $function$
declare c ul.change_set; t bigint; e record; o ul.link; ak text; ci ul.change_item;
begin
  select * into c from ul.change_set where tenant_id = ul.t() and change_set_id = p_cs for update;
  if c.status <> 'approved' then raise exception 'change set % is %, not approved', c.title, c.status; end if;
  select kind into ak from ul.principal where tenant_id = ul.t() and principal_id = p_actor;
  if ak = 'agent' then raise exception 'an AI agent cannot apply a structure change'; end if;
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
end $function$;

CREATE OR REPLACE FUNCTION ul.cs_follow_ons(p_cs uuid)
 RETURNS TABLE(attribute text, member text, before jsonb, after jsonb, from_member text)
 LANGUAGE plpgsql
AS $function$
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
end $function$;

revoke all on function ul.cs_follow_ons(p_cs uuid) from public;

grant execute on function ul.cs_follow_ons(p_cs uuid) to public;

grant execute on function ul.cs_follow_ons(p_cs uuid) to app;

grant execute on function ul.cs_follow_ons(p_cs uuid) to ledger_owner;

CREATE OR REPLACE FUNCTION ul.cs_resolve(p_cs uuid, p_t bigint)
 RETURNS jsonb
 LANGUAGE plpgsql
AS $function$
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
end $function$;

revoke all on function ul.cs_resolve(p_cs uuid, p_t bigint) from public;

grant execute on function ul.cs_resolve(p_cs uuid, p_t bigint) to public;

grant execute on function ul.cs_resolve(p_cs uuid, p_t bigint) to app;

grant execute on function ul.cs_resolve(p_cs uuid, p_t bigint) to ledger_owner;

drop trigger attr_definition_append_only on ul.attr_definition;

CREATE TRIGGER attr_definition_guard BEFORE DELETE OR UPDATE ON ul.attr_definition FOR EACH ROW EXECUTE FUNCTION ul.attr_definition_guard();

CREATE TRIGGER member_attr_value_check BEFORE INSERT ON ul.member_attr FOR EACH ROW EXECUTE FUNCTION ul.attr_value_check();
