-- Decisions 180, 188 and 194: leaf-only booking (dimensions step DH0) with Pentatope's "Allow plan grain"
-- (2026-12-29 22:36 UTC): a fact stands on a leaf of its dimension's primary tree at its month; a plan may stand on a
-- parent up to the input level its measure sets for that qualifier (ul.measure_qualifier); engine consolidation entries
-- are not checked. A member becomes ready or active only with each required attribute set. The table, its trigger and
-- grants written by hand (row security and its policy come with the tenant table's event trigger); functions and
-- triggers from a fresh build's definitions (db/tools/migration_draft.py), checked by scripts/check_migrations.sh.
-- A tenant upgraded with this migration that holds facts on parents keeps them; only new writes are checked.
set search_path = ul, public;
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
grant select, insert, update, delete on ul.measure_qualifier to app;
grant select on ul.measure_qualifier to ledger_owner;
set check_function_bodies = off;   -- functions refer to each other; pg_dump loads them the same way
CREATE OR REPLACE FUNCTION ul.claim_leaf_check()
 RETURNS trigger
 LANGUAGE plpgsql
AS $function$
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
end $function$;

revoke all on function ul.claim_leaf_check() from public;

grant execute on function ul.claim_leaf_check() to public;

grant execute on function ul.claim_leaf_check() to app;

grant execute on function ul.claim_leaf_check() to ledger_owner;

CREATE OR REPLACE FUNCTION ul.claim_primary_trees(p_app integer, p_dim integer, p_model text)
 RETURNS SETOF integer
 LANGUAGE plpgsql
 STABLE
AS $function$
begin
  begin
    return next ul.named_tree(p_app, p_dim, p_model, null);
  exception when sqlstate 'UL422' then
    return query select distinct x.link_type_id from ul.model_dimension x join ul.model m on m.tenant_id = x.tenant_id and m.model_id = x.model_id
      where x.tenant_id = ul.t() and m.application_id = p_app and x.dim_id = p_dim and x.tx_to is null and x.valid @> current_date
        and x.link_type_id is not null;
  end;
end $function$;

revoke all on function ul.claim_primary_trees(p_app integer, p_dim integer, p_model text) from public;

grant execute on function ul.claim_primary_trees(p_app integer, p_dim integer, p_model text) to public;

grant execute on function ul.claim_primary_trees(p_app integer, p_dim integer, p_model text) to app;

grant execute on function ul.claim_primary_trees(p_app integer, p_dim integer, p_model text) to ledger_owner;

CREATE OR REPLACE FUNCTION ul.member_height(p_lt integer, p_member integer, p_date date)
 RETURNS integer
 LANGUAGE sql
 STABLE
AS $function$
  with recursive d(id, h) as (
    select p_member, 0
    union all
    select l.from_member_id, d.h + 1 from d join ul.link l on l.tenant_id = ul.t() and l.to_member_id = d.id and l.link_type_id = p_lt
      and l.tx_to is null and l.change_set_id is null and l.valid @> p_date
    where d.h < 64)
  select max(h) from d $function$;

revoke all on function ul.member_height(p_lt integer, p_member integer, p_date date) from public;

grant execute on function ul.member_height(p_lt integer, p_member integer, p_date date) to public;

grant execute on function ul.member_height(p_lt integer, p_member integer, p_date date) to app;

grant execute on function ul.member_height(p_lt integer, p_member integer, p_date date) to ledger_owner;

CREATE OR REPLACE FUNCTION ul.member_state_required()
 RETURNS trigger
 LANGUAGE plpgsql
AS $function$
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
end $function$;

revoke all on function ul.member_state_required() from public;

grant execute on function ul.member_state_required() to public;

grant execute on function ul.member_state_required() to app;

grant execute on function ul.member_state_required() to ledger_owner;

CREATE TRIGGER claim_leaf_check AFTER INSERT ON ul.claim REFERENCING NEW TABLE AS new_rows FOR EACH STATEMENT EXECUTE FUNCTION ul.claim_leaf_check();

CREATE TRIGGER measure_qualifier_close BEFORE DELETE OR UPDATE ON ul.measure_qualifier FOR EACH ROW EXECUTE FUNCTION ul.close_only();

CREATE TRIGGER member_state_required BEFORE INSERT ON ul.member_state FOR EACH ROW EXECUTE FUNCTION ul.member_state_required();
