-- Decisions 197, 201, 202 and 204: the metadata catalogue's step C3 (section 12 item 91; Pentatope's "Every measure",
-- 2026-12-28 22:54 UTC). The kind registry (object_kind, platform data), meaning cards (meaning, a change item kind),
-- ul.catalogue_search, ul.catalogue_health and its errors in ul.go_live_checks, and the ledger.catalogue_* functions the
-- gateway's /v1/catalogue routes call. Tables, the registry's rows, the constraint and grants written by hand (row
-- security and its policy come with the tenant table); functions, triggers and the index from a fresh build's
-- definitions (db/tools/migration_draft.py), checked by scripts/check_migrations.sh. A tenant upgraded with this
-- migration has no meaning cards until its pack is applied again: health then lists them and go-live waits for them.
set search_path = ul, public;
alter table change_item drop constraint change_item_kind_check;
alter table change_item add constraint change_item_kind_check check (kind in ('application','model','model_dimension','member','member_prop','attribute',
                                     'attr_definition','member_state','definition','link','meaning'));
create table object_kind (
  kind text primary key, label text not null, identity text not null,
  fields jsonb not null,            -- [{"name", "stored_in", "type", "required"}]
  versioning text not null check (versioning in ('dated', 'versions', 'append_only', 'two_clocks')),
  effects text[] not null default '{}', approver text not null default 'model_owner',
  editors text[] not null default '{}', actions text[] not null default '{}', lint text[] not null default '{}');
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

create table meaning (
  tenant_id uuid not null, kind text not null check (kind in ('member', 'dim')), object_id int not null,
  description text not null check (length(description) >= 10), synonyms text[] not null default '{}', owner text, example text,
  tx_from bigint not null, tx_to bigint,
  tx int8range generated always as (int8range(tx_from, tx_to)) stored,
  foreign key (tenant_id, tx_from) references commit_log,
  exclude using gist (tenant_id with =, kind with =, object_id with =, tx with &&));
grant select on ul.object_kind to app, ledger_owner;
grant select, insert, update, delete on ul.meaning to app;
grant select on ul.meaning to ledger_owner;
set check_function_bodies = off;   -- functions refer to each other; pg_dump loads them the same way
CREATE OR REPLACE FUNCTION ledger.catalogue_health()
 RETURNS SETOF jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'ul', 'pg_temp'
AS $function$
declare b ul.login_binding := ul.bind_login();
begin
  return query select to_jsonb(x) from ul.catalogue_health(b.application_id) x;
end $function$;

alter function ledger.catalogue_health() owner to ledger_owner;

revoke all on function ledger.catalogue_health() from public;

grant execute on function ledger.catalogue_health() to ledger_login;

CREATE OR REPLACE FUNCTION ledger.catalogue_kinds()
 RETURNS SETOF jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'ul', 'pg_temp'
AS $function$
  select to_jsonb(k) from ul.object_kind k, ul.bind_login() b order by k.kind $function$;

alter function ledger.catalogue_kinds() owner to ledger_owner;

revoke all on function ledger.catalogue_kinds() from public;

grant execute on function ledger.catalogue_kinds() to ledger_login;

CREATE OR REPLACE FUNCTION ledger.catalogue_search(p_text text, p_limit integer DEFAULT 20)
 RETURNS SETOF jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'ul', 'pg_temp'
AS $function$
declare b ul.login_binding := ul.bind_login();
begin
  return query select to_jsonb(x) from ul.catalogue_search(b.application_id, p_text, p_limit) x;
end $function$;

alter function ledger.catalogue_search(p_text text, p_limit integer) owner to ledger_owner;

revoke all on function ledger.catalogue_search(p_text text, p_limit integer) from public;

grant execute on function ledger.catalogue_search(p_text text, p_limit integer) to ledger_login;

CREATE OR REPLACE FUNCTION ul.catalogue_health(p_app integer)
 RETURNS TABLE(severity text, finding text, kind text, object text, detail text, fix text)
 LANGUAGE sql
 STABLE
AS $function$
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
  order by 1, 2, 4 $function$;

revoke all on function ul.catalogue_health(p_app integer) from public;

grant execute on function ul.catalogue_health(p_app integer) to public;

grant execute on function ul.catalogue_health(p_app integer) to app;

grant execute on function ul.catalogue_health(p_app integer) to ledger_owner;

CREATE OR REPLACE FUNCTION ul.catalogue_search(p_app integer, p_text text, p_limit integer DEFAULT 20)
 RETURNS TABLE(kind text, dimension text, code text, description text, match text, rank real)
 LANGUAGE sql
 STABLE
AS $function$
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
  order by rank desc, kind, code limit greatest(least(coalesce(p_limit, 20), 200), 1) $function$;

revoke all on function ul.catalogue_search(p_app integer, p_text text, p_limit integer) from public;

grant execute on function ul.catalogue_search(p_app integer, p_text text, p_limit integer) to public;

grant execute on function ul.catalogue_search(p_app integer, p_text text, p_limit integer) to app;

grant execute on function ul.catalogue_search(p_app integer, p_text text, p_limit integer) to ledger_owner;

CREATE OR REPLACE FUNCTION ul.ci_apply(p_item ul.change_item, p_t bigint)
 RETURNS void
 LANGUAGE plpgsql
AS $function$
declare c ul.change_set; a jsonb := coalesce(p_item.after, '{}'); k jsonb := p_item.object_key; mid int; did int; mdl int;
  aid int; f date; ad ul.attr_definition;
begin
  select * into c from ul.change_set where tenant_id = ul.t() and change_set_id = p_item.change_set_id;
  f := coalesce((a->>'from')::date, c.effective);
  if p_item.kind in ('member_prop', 'attribute', 'member_state') then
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
  elsif p_item.kind = 'attr_definition' then
    select dim_id into did from ul.dim where tenant_id = ul.t() and application_id = c.application_id and code = k->>'dim';
    select coalesce(max(attr_id), 0) + 1 into aid from ul.attr_definition where tenant_id = ul.t();
    insert into ul.attr_definition (tenant_id, attr_id, dim_id, code, data_type, allowed, ref_dim_id, per_model, required)
    values (ul.t(), aid, did, k->>'code', a->>'data_type', a->'allowed',
            (select dim_id from ul.dim where tenant_id = ul.t() and application_id = c.application_id and code = a->>'ref_dim'),
            coalesce((a->>'per_model')::bool, false), coalesce((a->>'required')::bool, false));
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

CREATE OR REPLACE FUNCTION ul.ci_object(p_app integer, p_kind text, p_key jsonb, OUT version bigint, OUT value jsonb)
 RETURNS record
 LANGUAGE plpgsql
 STABLE
AS $function$
declare mid int; did int; mdl int;
begin
  if p_kind in ('member', 'member_prop', 'attribute', 'member_state', 'meaning') then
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
  elsif p_kind = 'link' then
    -- an ended link's version is its newest commit; a staged addition has none to go stale
    select greatest(o.tx_from, coalesce(o.tx_to, 0)), to_jsonb(o) - 'tenant_id' - 'tx' into version, value
    from ul.link s join ul.link o on o.tenant_id = s.tenant_id and o.link_id = s.ends_link_id
    where s.tenant_id = ul.t() and s.link_id = (p_key->>'staged_link')::bigint;
  end if;
end $function$;

CREATE OR REPLACE FUNCTION ul.ci_stage(p_cs uuid, p_kind text, p_op text, p_key jsonb, p_after jsonb DEFAULT NULL::jsonb, p_reason text DEFAULT NULL::text, p_author uuid DEFAULT NULL::uuid)
 RETURNS integer
 LANGUAGE plpgsql
AS $function$
declare c ul.change_set; o record; n int;
begin
  c := ul.cs_draft(p_cs);
  if p_kind = 'link' then raise exception 'links are staged with ul.cs_add, ul.cs_end and ul.cs_move'; end if;
  if (p_kind, p_op) not in (('application','set'),('model','set'),('model_dimension','set'),('model_dimension','end'),('member','add'),
      ('member_prop','set'),('attribute','set'),('attribute','end'),('attr_definition','add'),('member_state','set'),('definition','activate'),
      ('meaning','set')) then
    raise exception 'a % item cannot %', p_kind, p_op using errcode = 'UL422'; end if;
  o := ul.ci_object(c.application_id, p_kind, p_key);
  if p_op = 'add' and o.version is not null then
    raise exception '% % already exists', p_kind, p_key using errcode = 'UL422'; end if;
  -- a member's property, attribute or state names a member that exists, or one an earlier item of this set adds
  if (p_kind in ('member_prop', 'attribute', 'member_state') or (p_kind = 'meaning' and not p_key ? 'dimension')) and not exists (select 1 from ul.member m join ul.dim d
       on d.tenant_id = m.tenant_id and d.dim_id = m.dim_id where m.tenant_id = ul.t() and d.application_id = c.application_id
       and d.code = p_key->>'dim' and m.code = p_key->>'code')
     and not exists (select 1 from ul.change_item i where i.tenant_id = ul.t() and i.change_set_id = p_cs and i.kind = 'member'
       and i.op = 'add' and i.object_key = jsonb_build_object('dim', p_key->>'dim', 'code', p_key->>'code')) then
    raise exception 'no member % in %', p_key->>'code', p_key->>'dim' using errcode = 'UL422'; end if;
  if p_op <> 'add' and o.version is null and p_kind in ('application', 'model') then
    raise exception 'no % %', p_kind, p_key->>'code' using errcode = 'UL422'; end if;
  if p_kind = 'definition' and not exists (select 1 from ul.definition where tenant_id = ul.t() and kind = p_key->>'kind'
       and code = p_key->>'code' and owner = coalesce(p_key->>'owner', 'tenant') and version = (p_after->>'version')::int and status = 'draft') then
    raise exception 'no draft % % version %', p_key->>'kind', p_key->>'code', p_after->>'version' using errcode = 'UL422'; end if;
  select coalesce(max(item_no), 0) + 1 into n from ul.change_item where tenant_id = ul.t() and change_set_id = p_cs;
  insert into ul.change_item (tenant_id, change_set_id, item_no, kind, op, object_key, after, before, base_tx, reason, author_id, staged_tx)
  values (ul.t(), p_cs, n, p_kind, p_op, p_key, p_after, o.value, o.version, p_reason, coalesce(p_author, c.created_by),
          coalesce(nullif(current_setting('ul.tx', true), '')::bigint, c.created_tx));
  return n;
end $function$;

CREATE OR REPLACE FUNCTION ul.go_live_checks(p_app integer)
 RETURNS TABLE(check_name text, detail text)
 LANGUAGE plpgsql
AS $function$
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
end $function$;

CREATE OR REPLACE FUNCTION ul.meaning_set(p_kind text, p_object integer, p_description text, p_synonyms text[], p_owner text, p_example text, p_t bigint)
 RETURNS void
 LANGUAGE plpgsql
AS $function$
begin
  if p_object is null then raise exception 'no % to give a meaning', p_kind using errcode = 'UL422'; end if;
  update ul.meaning set tx_to = p_t where tenant_id = ul.t() and kind = p_kind and object_id = p_object and tx_to is null;
  insert into ul.meaning (tenant_id, kind, object_id, description, synonyms, owner, example, tx_from)
  values (ul.t(), p_kind, p_object, p_description, coalesce(p_synonyms, '{}'), p_owner, p_example, p_t);
end $function$;

revoke all on function ul.meaning_set(p_kind text, p_object integer, p_description text, p_synonyms text[], p_owner text, p_example text, p_t bigint) from public;

grant execute on function ul.meaning_set(p_kind text, p_object integer, p_description text, p_synonyms text[], p_owner text, p_example text, p_t bigint) to public;

grant execute on function ul.meaning_set(p_kind text, p_object integer, p_description text, p_synonyms text[], p_owner text, p_example text, p_t bigint) to app;

grant execute on function ul.meaning_set(p_kind text, p_object integer, p_description text, p_synonyms text[], p_owner text, p_example text, p_t bigint) to ledger_owner;

CREATE TRIGGER catalogue_guard BEFORE INSERT OR DELETE OR UPDATE ON ul.meaning FOR EACH ROW EXECUTE FUNCTION ul.catalogue_guard();

CREATE TRIGGER meaning_close BEFORE DELETE OR UPDATE ON ul.meaning FOR EACH ROW EXECUTE FUNCTION ul.close_only();

CREATE TRIGGER object_kind_append_only BEFORE DELETE OR UPDATE ON ul.object_kind FOR EACH ROW EXECUTE FUNCTION ul.append_only();

CREATE INDEX meaning_search ON ul.meaning USING gin (to_tsvector('simple'::regconfig, ((((description || ' '::text) || COALESCE(owner, ''::text)) || ' '::text) || COALESCE(example, ''::text)))) WHERE (tx_to IS NULL);

do $$ declare f text; begin
  foreach f in array array['ledger.catalogue_kinds()', 'ledger.catalogue_search(text, integer)', 'ledger.catalogue_health()'] loop
    execute format('alter function %s owner to ledger_owner', f);
    execute format('revoke all on function %s from public', f);
    execute format('grant execute on function %s to ledger_login', f);
  end loop; end $$;
