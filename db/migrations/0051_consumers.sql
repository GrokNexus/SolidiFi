-- Master data step MD6, decision 228 (first part): a consumer registry and outbound changes. The definition kind
-- consumer; consumer_run records each run with what it sent and the watermark it reached; ul.consumer_changes,
-- ul.consumer_run, ul.cs_consumers, ul.flat_extract and their ledger wrappers. Table, constraint and grants written by
-- hand (row security and its policy come with the tenant table's event trigger); functions from a fresh build.
set search_path = ul, public;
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
grant select, insert, update, delete on ul.consumer_run to app;
grant select, insert on ul.consumer_run to ledger_owner;
grant select, usage on sequence ul.consumer_run_run_id_seq to app, ledger_owner;
set check_function_bodies = off;   -- functions refer to each other; pg_dump loads them the same way
CREATE OR REPLACE FUNCTION ledger.consumer_run(p_consumer text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'ul', 'pg_temp'
AS $function$
declare b ul.login_binding := ul.bind_login();
begin
  return ul.consumer_run(b.application_id, p_consumer, b.principal_id);
end $function$;

alter function ledger.consumer_run(p_consumer text) owner to ledger_owner;

revoke all on function ledger.consumer_run(p_consumer text) from public;

grant execute on function ledger.consumer_run(p_consumer text) to ledger_login;

CREATE OR REPLACE FUNCTION ledger.cs_consumers(p_cs uuid)
 RETURNS TABLE(consumer text, system text)
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'ul', 'pg_temp'
AS $function$
begin
  perform ul.cs_of_login(p_cs);
  return query select * from ul.cs_consumers(p_cs);
end $function$;

alter function ledger.cs_consumers(p_cs uuid) owner to ledger_owner;

revoke all on function ledger.cs_consumers(p_cs uuid) from public;

grant execute on function ledger.cs_consumers(p_cs uuid) to ledger_login;

CREATE OR REPLACE FUNCTION ul.consumer_changes(p_app integer, p_consumer text, p_since bigint DEFAULT NULL::bigint, p_to bigint DEFAULT NULL::bigint)
 RETURNS TABLE(action text, member text, parent text, detail text, tx bigint)
 LANGUAGE sql
 STABLE
AS $function$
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
  order by x.ctx, 1, 2 $function$;

revoke all on function ul.consumer_changes(p_app integer, p_consumer text, p_since bigint, p_to bigint) from public;

grant execute on function ul.consumer_changes(p_app integer, p_consumer text, p_since bigint, p_to bigint) to public;

grant execute on function ul.consumer_changes(p_app integer, p_consumer text, p_since bigint, p_to bigint) to app;

grant execute on function ul.consumer_changes(p_app integer, p_consumer text, p_since bigint, p_to bigint) to ledger_owner;

CREATE OR REPLACE FUNCTION ul.consumer_def(p_app integer, p_consumer text)
 RETURNS ul.definition
 LANGUAGE sql
 STABLE
AS $function$
  select * from ul.definition where tenant_id = ul.t() and application_id = p_app and kind = 'consumer' and code = p_consumer
    and status = 'active' and tx_to is null $function$;

revoke all on function ul.consumer_def(p_app integer, p_consumer text) from public;

grant execute on function ul.consumer_def(p_app integer, p_consumer text) to public;

grant execute on function ul.consumer_def(p_app integer, p_consumer text) to app;

grant execute on function ul.consumer_def(p_app integer, p_consumer text) to ledger_owner;

CREATE OR REPLACE FUNCTION ul.consumer_run(p_app integer, p_consumer text, p_who uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
AS $function$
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
end $function$;

revoke all on function ul.consumer_run(p_app integer, p_consumer text, p_who uuid) from public;

grant execute on function ul.consumer_run(p_app integer, p_consumer text, p_who uuid) to public;

grant execute on function ul.consumer_run(p_app integer, p_consumer text, p_who uuid) to app;

grant execute on function ul.consumer_run(p_app integer, p_consumer text, p_who uuid) to ledger_owner;

CREATE OR REPLACE FUNCTION ul.consumer_watermark(p_app integer, p_consumer text)
 RETURNS bigint
 LANGUAGE sql
 STABLE
AS $function$
  select coalesce((select max(to_tx) from ul.consumer_run where tenant_id = ul.t() and application_id = p_app and consumer = p_consumer),
                  (select (ul.consumer_def(p_app, p_consumer)).tx_from)) $function$;

revoke all on function ul.consumer_watermark(p_app integer, p_consumer text) from public;

grant execute on function ul.consumer_watermark(p_app integer, p_consumer text) to public;

grant execute on function ul.consumer_watermark(p_app integer, p_consumer text) to app;

grant execute on function ul.consumer_watermark(p_app integer, p_consumer text) to ledger_owner;

CREATE OR REPLACE FUNCTION ul.cs_consumers(p_cs uuid)
 RETURNS TABLE(consumer text, system text)
 LANGUAGE sql
 STABLE
AS $function$
  with c as (select * from ul.change_set where tenant_id = ul.t() and change_set_id = p_cs),
  dims as (select m.dim_id from ul.cs_touched(p_cs) x join ul.member m on m.tenant_id = ul.t() and m.member_id = x.member_id
           union select dd.dim_id from ul.change_item i join c on true join ul.dim dd on dd.tenant_id = i.tenant_id and dd.application_id = c.application_id
             and dd.code = i.object_key->>'dim' where i.tenant_id = ul.t() and i.change_set_id = p_cs),
  lts as (select distinct l.link_type_id from ul.link l where l.tenant_id = ul.t() and l.change_set_id = p_cs)
  select d.code, d.body->>'system' from ul.definition d, c
  where d.tenant_id = ul.t() and d.application_id = c.application_id and d.kind = 'consumer' and d.status = 'active' and d.tx_to is null
    and ((select dim_id from ul.dim where tenant_id = ul.t() and application_id = c.application_id and code = d.body->>'dimension') in (select dim_id from dims)
         or ul.lt(c.application_id, d.body->>'tree') in (select link_type_id from lts))
  order by 1 $function$;

revoke all on function ul.cs_consumers(p_cs uuid) from public;

grant execute on function ul.cs_consumers(p_cs uuid) to public;

grant execute on function ul.cs_consumers(p_cs uuid) to app;

grant execute on function ul.cs_consumers(p_cs uuid) to ledger_owner;

CREATE OR REPLACE FUNCTION ul.flat_extract(p_app integer, p_tree text, p_date date DEFAULT CURRENT_DATE)
 RETURNS TABLE(member text, levels text[])
 LANGUAGE sql
 STABLE
AS $function$
  select e.member, e.path from ul.structure_export(p_app, p_tree, p_date) e order by e.path $function$;

revoke all on function ul.flat_extract(p_app integer, p_tree text, p_date date) from public;

grant execute on function ul.flat_extract(p_app integer, p_tree text, p_date date) to public;

grant execute on function ul.flat_extract(p_app integer, p_tree text, p_date date) to app;

grant execute on function ul.flat_extract(p_app integer, p_tree text, p_date date) to ledger_owner;

CREATE TRIGGER consumer_run_append_only BEFORE DELETE OR UPDATE ON ul.consumer_run FOR EACH ROW EXECUTE FUNCTION ul.append_only();
