-- Master data step MD6, decision 227 (first part): certification by owners. owner_certification records an owner's
-- attestation or question over a subtree's diff since their last certification (ul.cert_diff, ul.certify and their
-- ledger wrappers). Table and grants written by hand (row security and its policy come with the tenant table's event
-- trigger); functions from a fresh build's definitions.
set search_path = ul, public;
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
grant select, insert, update, delete on ul.owner_certification to app;
grant select, insert on ul.owner_certification to ledger_owner;
grant select, usage on sequence ul.owner_certification_cert_id_seq to app, ledger_owner;
set check_function_bodies = off;   -- functions refer to each other; pg_dump loads them the same way
CREATE OR REPLACE FUNCTION ledger.cert_diff(p_tree text, p_root text)
 RETURNS TABLE(area text, member text, change text, tx bigint, request text, approved_by text)
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'ul', 'pg_temp'
AS $function$
declare b ul.login_binding := ul.bind_login();
begin
  return query select * from ul.cert_diff(b.application_id, p_tree, p_root);
end $function$;

alter function ledger.cert_diff(p_tree text, p_root text) owner to ledger_owner;

revoke all on function ledger.cert_diff(p_tree text, p_root text) from public;

grant execute on function ledger.cert_diff(p_tree text, p_root text) to ledger_login;

CREATE OR REPLACE FUNCTION ledger.certify(p_tree text, p_root text, p_answer text, p_note text DEFAULT NULL::text)
 RETURNS bigint
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'ul', 'pg_temp'
AS $function$
declare b ul.login_binding := ul.bind_login();
begin
  return ul.certify(b.application_id, p_tree, p_root, b.principal_id, p_answer, p_note);
end $function$;

alter function ledger.certify(p_tree text, p_root text, p_answer text, p_note text) owner to ledger_owner;

revoke all on function ledger.certify(p_tree text, p_root text, p_answer text, p_note text) from public;

grant execute on function ledger.certify(p_tree text, p_root text, p_answer text, p_note text) to ledger_login;

CREATE OR REPLACE FUNCTION ul.cert_diff(p_app integer, p_tree text, p_root text, p_since bigint DEFAULT NULL::bigint, p_to bigint DEFAULT NULL::bigint)
 RETURNS TABLE(area text, member text, change text, tx bigint, request text, approved_by text)
 LANGUAGE sql
 STABLE
AS $function$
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
  from ch order by ch.ctx, 1, 2, 3 $function$;

revoke all on function ul.cert_diff(p_app integer, p_tree text, p_root text, p_since bigint, p_to bigint) from public;

grant execute on function ul.cert_diff(p_app integer, p_tree text, p_root text, p_since bigint, p_to bigint) to public;

grant execute on function ul.cert_diff(p_app integer, p_tree text, p_root text, p_since bigint, p_to bigint) to app;

grant execute on function ul.cert_diff(p_app integer, p_tree text, p_root text, p_since bigint, p_to bigint) to ledger_owner;

CREATE OR REPLACE FUNCTION ul.cert_since(p_lt integer, p_root integer)
 RETURNS bigint
 LANGUAGE sql
 STABLE
AS $function$
  select coalesce(max(to_tx), 0) from ul.owner_certification where tenant_id = ul.t() and link_type_id = p_lt and root_member_id = p_root $function$;

revoke all on function ul.cert_since(p_lt integer, p_root integer) from public;

grant execute on function ul.cert_since(p_lt integer, p_root integer) to public;

grant execute on function ul.cert_since(p_lt integer, p_root integer) to app;

grant execute on function ul.cert_since(p_lt integer, p_root integer) to ledger_owner;

CREATE OR REPLACE FUNCTION ul.certify(p_app integer, p_tree text, p_root text, p_who uuid, p_answer text, p_note text DEFAULT NULL::text)
 RETURNS bigint
 LANGUAGE plpgsql
AS $function$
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
end $function$;

revoke all on function ul.certify(p_app integer, p_tree text, p_root text, p_who uuid, p_answer text, p_note text) from public;

grant execute on function ul.certify(p_app integer, p_tree text, p_root text, p_who uuid, p_answer text, p_note text) to public;

grant execute on function ul.certify(p_app integer, p_tree text, p_root text, p_who uuid, p_answer text, p_note text) to app;

grant execute on function ul.certify(p_app integer, p_tree text, p_root text, p_who uuid, p_answer text, p_note text) to ledger_owner;

CREATE TRIGGER owner_certification_append_only BEFORE DELETE OR UPDATE ON ul.owner_certification FOR EACH ROW EXECUTE FUNCTION ul.append_only();
