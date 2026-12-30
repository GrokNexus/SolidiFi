-- Master data step MD4, decision 218 (first part): source systems and the crosswalk. attr_definition gains the source
-- system whose keys a label set holds and the system that owns a property; source_finding records a value from a
-- system that does not own the property. ul.member_by_source, ul.map_inbound_member (the load's map step) and
-- ul.source_value. Tables, columns and grants written by hand (row security and its policy come with the tenant
-- table's event trigger); functions from a fresh build's definitions.
set search_path = ul, public;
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
grant select, insert, update, delete on ul.source_finding to app;
grant select on ul.source_finding to ledger_owner;
grant select, usage on sequence ul.source_finding_finding_id_seq to app, ledger_owner;
set check_function_bodies = off;   -- functions refer to each other; pg_dump loads them the same way
CREATE OR REPLACE FUNCTION ul.map_inbound_member(p_system integer, p_field text, p_dim text, p_code text, p_date date)
 RETURNS integer
 LANGUAGE sql
 STABLE
AS $function$
  select coalesce(ul.map_inbound(p_system, p_field, p_code, p_date),
                  ul.member_by_source(p_system, (select dim_id from ul.dim where tenant_id = ul.t() and code = p_dim order by application_id limit 1),
                                      p_code, p_date)) $function$;

revoke all on function ul.map_inbound_member(p_system integer, p_field text, p_dim text, p_code text, p_date date) from public;

grant execute on function ul.map_inbound_member(p_system integer, p_field text, p_dim text, p_code text, p_date date) to public;

grant execute on function ul.map_inbound_member(p_system integer, p_field text, p_dim text, p_code text, p_date date) to app;

grant execute on function ul.map_inbound_member(p_system integer, p_field text, p_dim text, p_code text, p_date date) to ledger_owner;

CREATE OR REPLACE FUNCTION ul.member_by_source(p_system integer, p_dim integer, p_key text, p_date date)
 RETURNS integer
 LANGUAGE sql
 STABLE
AS $function$
  select ma.member_id from ul.member_attr ma
  join ul.attr_definition a on a.tenant_id = ma.tenant_id and a.attr_id = ma.attr_id and a.role = 'label' and a.source_system_id = p_system and a.dim_id = p_dim
  where ma.tenant_id = ul.t() and ma.tx_to is null and ma.model_id is null and ma.valid @> p_date and lower(ma.value #>> '{}') = lower(p_key)
  limit 1 $function$;

revoke all on function ul.member_by_source(p_system integer, p_dim integer, p_key text, p_date date) from public;

grant execute on function ul.member_by_source(p_system integer, p_dim integer, p_key text, p_date date) to public;

grant execute on function ul.member_by_source(p_system integer, p_dim integer, p_key text, p_date date) to app;

grant execute on function ul.member_by_source(p_system integer, p_dim integer, p_key text, p_date date) to ledger_owner;

CREATE OR REPLACE FUNCTION ul.source_value(p_system text, p_dim text, p_code text, p_attr text, p_value jsonb, p_date date, p_cs uuid, p_tx bigint, p_author uuid)
 RETURNS text
 LANGUAGE plpgsql
AS $function$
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
end $function$;

revoke all on function ul.source_value(p_system text, p_dim text, p_code text, p_attr text, p_value jsonb, p_date date, p_cs uuid, p_tx bigint, p_author uuid) from public;

grant execute on function ul.source_value(p_system text, p_dim text, p_code text, p_attr text, p_value jsonb, p_date date, p_cs uuid, p_tx bigint, p_author uuid) to public;

grant execute on function ul.source_value(p_system text, p_dim text, p_code text, p_attr text, p_value jsonb, p_date date, p_cs uuid, p_tx bigint, p_author uuid) to app;

grant execute on function ul.source_value(p_system text, p_dim text, p_code text, p_attr text, p_value jsonb, p_date date, p_cs uuid, p_tx bigint, p_author uuid) to ledger_owner;

CREATE TRIGGER source_finding_append_only BEFORE DELETE OR UPDATE ON ul.source_finding FOR EACH ROW EXECUTE FUNCTION ul.append_only();
