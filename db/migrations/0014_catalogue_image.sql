-- Decision 200: the metadata catalogue's step C2 (section 12 item 91). catalogue_image keeps one compiled image per
-- application and metadata commit; ul.cs_apply compiles it in the same transaction (an error rolls the change set back);
-- ul.catalogue_image_at gives a reader the image at its commit; a snapshot pins the catalogue hash; ledger.changes names
-- metadata commits (kind structure). Table and column written by hand (row security and its policy come with the
-- table, as for every tenant table); functions, triggers and the index from a fresh build's definitions
-- (db/tools/migration_draft.py), checked by scripts/check_migrations.sh.
set search_path = ul, public;
create table catalogue_image (
  tenant_id uuid not null, application_id int not null, meta_tx bigint not null,
  hash bytea not null, body jsonb not null, bytes int not null, compile_ms numeric not null,
  primary key (tenant_id, application_id, meta_tx),
  foreign key (tenant_id, application_id) references application,
  foreign key (tenant_id, meta_tx) references commit_log);
grant select, insert, update, delete on ul.catalogue_image to app;
grant select on ul.catalogue_image to ledger_owner;
alter table snapshot add column catalogue_hash bytea;
set check_function_bodies = off;   -- functions refer to each other; pg_dump loads them the same way
CREATE OR REPLACE FUNCTION ledger.changes(p_after_tx bigint, p_limit integer DEFAULT 100)
 RETURNS TABLE(tx bigint, kind text, at timestamp with time zone, sealed boolean, scenarios text[], periods text[], entities text[], claims bigint)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'ul', 'pg_temp'
AS $function$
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
end $function$;

CREATE OR REPLACE FUNCTION ul.catalogue_compile(p_app integer, p_tx bigint)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE
AS $function$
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
end $function$;

revoke all on function ul.catalogue_compile(p_app integer, p_tx bigint) from public;

grant execute on function ul.catalogue_compile(p_app integer, p_tx bigint) to public;

grant execute on function ul.catalogue_compile(p_app integer, p_tx bigint) to app;

grant execute on function ul.catalogue_compile(p_app integer, p_tx bigint) to ledger_owner;

CREATE OR REPLACE FUNCTION ul.catalogue_image_at(p_app integer, p_tx bigint DEFAULT NULL::bigint, OUT meta_tx bigint, OUT hash bytea, OUT body jsonb)
 RETURNS record
 LANGUAGE plpgsql
AS $function$
begin
  meta_tx := ul.catalogue_last_change(p_app, p_tx);
  if meta_tx is null then raise exception 'application % has no catalogue at commit %', p_app, p_tx; end if;
  perform ul.catalogue_publish(p_app, meta_tx);
  select i.hash, i.body into hash, body from ul.catalogue_image i where i.tenant_id = ul.t() and i.application_id = p_app and i.meta_tx = catalogue_image_at.meta_tx;
end $function$;

revoke all on function ul.catalogue_image_at(p_app integer, p_tx bigint, OUT meta_tx bigint, OUT hash bytea, OUT body jsonb) from public;

grant execute on function ul.catalogue_image_at(p_app integer, p_tx bigint, OUT meta_tx bigint, OUT hash bytea, OUT body jsonb) to public;

grant execute on function ul.catalogue_image_at(p_app integer, p_tx bigint, OUT meta_tx bigint, OUT hash bytea, OUT body jsonb) to app;

grant execute on function ul.catalogue_image_at(p_app integer, p_tx bigint, OUT meta_tx bigint, OUT hash bytea, OUT body jsonb) to ledger_owner;

CREATE OR REPLACE FUNCTION ul.catalogue_last_change(p_app integer, p_tx bigint DEFAULT NULL::bigint)
 RETURNS bigint
 LANGUAGE sql
 STABLE
AS $function$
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
      where c <= t.x) y $function$;

revoke all on function ul.catalogue_last_change(p_app integer, p_tx bigint) from public;

grant execute on function ul.catalogue_last_change(p_app integer, p_tx bigint) to public;

grant execute on function ul.catalogue_last_change(p_app integer, p_tx bigint) to app;

grant execute on function ul.catalogue_last_change(p_app integer, p_tx bigint) to ledger_owner;

CREATE OR REPLACE FUNCTION ul.catalogue_publish(p_app integer, p_tx bigint)
 RETURNS bytea
 LANGUAGE plpgsql
AS $function$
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
end $function$;

revoke all on function ul.catalogue_publish(p_app integer, p_tx bigint) from public;

grant execute on function ul.catalogue_publish(p_app integer, p_tx bigint) to public;

grant execute on function ul.catalogue_publish(p_app integer, p_tx bigint) to app;

grant execute on function ul.catalogue_publish(p_app integer, p_tx bigint) to ledger_owner;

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
  for ci in select * from ul.change_item i where i.tenant_id = ul.t() and i.change_set_id = p_cs order by i.item_no loop
    perform ul.ci_check(ci); end loop;
  if ul.cs_fingerprint(p_cs) is distinct from c.preview_hash then
    raise exception 'structure or data changed since change set % was approved; preview and approve again', c.title; end if;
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
  for ci in select * from ul.change_item i where i.tenant_id = ul.t() and i.change_set_id = p_cs and i.kind <> 'link' order by i.item_no loop
    perform ul.ci_apply(ci, t); end loop;
  -- decision 200: the catalogue image of this commit, compiled in the same transaction (an error rolls the set back)
  perform ul.catalogue_publish(c.application_id, t);
  update ul.change_set set status = 'applied', applied_tx = t where tenant_id = ul.t() and change_set_id = p_cs;
  perform set_config('ul.cs_applying', '', true);
  return t;
end $function$;

CREATE OR REPLACE FUNCTION ul.snapshot_catalogue()
 RETURNS trigger
 LANGUAGE plpgsql
AS $function$
begin
  new.catalogue_hash := (select x.hash from ul.catalogue_image_at(new.application_id, new.as_of_tx) x);
  return new;
end $function$;

revoke all on function ul.snapshot_catalogue() from public;

grant execute on function ul.snapshot_catalogue() to public;

grant execute on function ul.snapshot_catalogue() to app;

grant execute on function ul.snapshot_catalogue() to ledger_owner;

CREATE TRIGGER catalogue_image_append_only BEFORE DELETE OR UPDATE ON ul.catalogue_image FOR EACH ROW EXECUTE FUNCTION ul.append_only();

CREATE TRIGGER snapshot_catalogue BEFORE INSERT ON ul.snapshot FOR EACH ROW EXECUTE FUNCTION ul.snapshot_catalogue();

CREATE INDEX member_created_tx ON ul.member USING btree (tenant_id, created_tx);
