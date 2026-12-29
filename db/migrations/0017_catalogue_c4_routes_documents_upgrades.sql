-- Decisions 196, 201, 203 and 206: the rest of the metadata catalogue's step C4 (section 12 item 91).
-- 201/203: the change set routes (ledger.cs_open, cs_stage, cs_preview, cs_submit, cs_decide, cs_approve, cs_apply) and
-- ledger_owner's writes on the catalogue tables they need. 196: the model document (ul.model_doc, ul.model_doc_stage,
-- ledger.model_get, ledger.model_stage) and a measure's role in a model as a change item (model_account). 206: vendor
-- upgrades as three-way change sets (ul.vendor_upgrade, change_set.source). Columns, the constraint, the trigger and
-- the grants written by hand; functions from a fresh build's definitions (db/tools/migration_draft.py), checked by
-- scripts/check_migrations.sh.
set search_path = ul, public;
alter table change_set add column source jsonb;
alter table change_item drop constraint change_item_kind_check;
alter table change_item add constraint change_item_kind_check check (kind in ('application','model','model_dimension','member','member_prop',
  'attribute','attr_definition','member_state','definition','link','meaning','model_account'));
-- Draft written by db/tools/migration_draft.py. Read it before committing it.
-- WRITE BY HAND: column added: ul.change_set.source jsonb
set check_function_bodies = off;   -- functions refer to each other; pg_dump loads them the same way
CREATE OR REPLACE FUNCTION ledger.cs_apply(p_cs uuid)
 RETURNS bigint
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'ul', 'pg_temp'
AS $function$
declare b ul.login_binding := ul.bind_login();
begin
  perform ul.cs_decider(b, 'apply'); perform ul.cs_of_login(p_cs);
  return ul.cs_apply(p_cs, b.principal_id);
end $function$;

alter function ledger.cs_apply(p_cs uuid) owner to ledger_owner;

revoke all on function ledger.cs_apply(p_cs uuid) from public;

grant execute on function ledger.cs_apply(p_cs uuid) to ledger_login;

CREATE OR REPLACE FUNCTION ledger.cs_approve(p_cs uuid, p_fingerprint text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'ul', 'pg_temp'
AS $function$
declare b ul.login_binding := ul.bind_login();
begin
  perform ul.cs_decider(b, 'approve'); perform ul.cs_of_login(p_cs);
  if p_fingerprint !~ '^[0-9a-f]{64}$' then raise exception 'the fingerprint is the preview''s, in hex' using errcode = 'UL422'; end if;
  perform ul.cs_approve(p_cs, b.principal_id, decode(p_fingerprint, 'hex'));
end $function$;

alter function ledger.cs_approve(p_cs uuid, p_fingerprint text) owner to ledger_owner;

revoke all on function ledger.cs_approve(p_cs uuid, p_fingerprint text) from public;

grant execute on function ledger.cs_approve(p_cs uuid, p_fingerprint text) to ledger_login;

CREATE OR REPLACE FUNCTION ledger.cs_decide(p_cs uuid, p_item integer, p_outcome text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'ul', 'pg_temp'
AS $function$
declare b ul.login_binding := ul.bind_login();
begin
  perform ul.cs_decider(b, 'decide'); perform ul.cs_of_login(p_cs);
  if p_outcome not in ('accepted', 'rejected') then raise exception 'an item is accepted or rejected' using errcode = 'UL422'; end if;
  perform ul.ci_decide(p_cs, p_item, p_outcome, b.principal_id);
end $function$;

alter function ledger.cs_decide(p_cs uuid, p_item integer, p_outcome text) owner to ledger_owner;

revoke all on function ledger.cs_decide(p_cs uuid, p_item integer, p_outcome text) from public;

grant execute on function ledger.cs_decide(p_cs uuid, p_item integer, p_outcome text) to ledger_login;

CREATE OR REPLACE FUNCTION ledger.cs_open(p_kind text, p_title text, p_effective date DEFAULT CURRENT_DATE)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'ul', 'pg_temp'
AS $function$
declare b ul.login_binding := ul.bind_login();
begin
  perform ul.cs_drafter(b);
  if p_kind not in ('catalogue', 'model', 'structure') then
    raise exception 'a change set through the API is catalogue, model or structure, not %', p_kind using errcode = 'UL422'; end if;
  if coalesce(btrim(p_title), '') = '' then raise exception 'a change set needs a title' using errcode = 'UL422'; end if;
  return ul.cs_open(b.application_id, p_kind, p_title, coalesce(p_effective, current_date), b.principal_id);
end $function$;

alter function ledger.cs_open(p_kind text, p_title text, p_effective date) owner to ledger_owner;

revoke all on function ledger.cs_open(p_kind text, p_title text, p_effective date) from public;

grant execute on function ledger.cs_open(p_kind text, p_title text, p_effective date) to ledger_login;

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
      from ul.change_item i where i.tenant_id = c.tenant_id and i.change_set_id = p_cs), '[]'::jsonb));
end $function$;

alter function ledger.cs_preview(p_cs uuid) owner to ledger_owner;

revoke all on function ledger.cs_preview(p_cs uuid) from public;

grant execute on function ledger.cs_preview(p_cs uuid) to ledger_login;

CREATE OR REPLACE FUNCTION ledger.cs_stage(p_cs uuid, p_kind text, p_op text, p_key jsonb, p_after jsonb DEFAULT NULL::jsonb, p_reason text DEFAULT NULL::text, p_evidence jsonb DEFAULT NULL::jsonb)
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'ul', 'pg_temp'
AS $function$
declare b ul.login_binding := ul.bind_login();
begin
  perform ul.cs_drafter(b); perform ul.cs_of_login(p_cs);
  return ul.ci_stage(p_cs, p_kind, p_op, p_key, p_after, p_reason, b.principal_id, p_evidence);
end $function$;

alter function ledger.cs_stage(p_cs uuid, p_kind text, p_op text, p_key jsonb, p_after jsonb, p_reason text, p_evidence jsonb) owner to ledger_owner;

revoke all on function ledger.cs_stage(p_cs uuid, p_kind text, p_op text, p_key jsonb, p_after jsonb, p_reason text, p_evidence jsonb) from public;

grant execute on function ledger.cs_stage(p_cs uuid, p_kind text, p_op text, p_key jsonb, p_after jsonb, p_reason text, p_evidence jsonb) to ledger_login;

CREATE OR REPLACE FUNCTION ledger.cs_submit(p_cs uuid)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'ul', 'pg_temp'
AS $function$
declare b ul.login_binding := ul.bind_login(); c ul.change_set := ul.cs_of_login(p_cs);
begin
  perform ul.cs_drafter(b);
  if c.created_by <> b.principal_id then raise exception 'only the author submits a change set' using errcode = 'UL403'; end if;
  perform ul.cs_submit(p_cs);
end $function$;

alter function ledger.cs_submit(p_cs uuid) owner to ledger_owner;

revoke all on function ledger.cs_submit(p_cs uuid) from public;

grant execute on function ledger.cs_submit(p_cs uuid) to ledger_login;

CREATE OR REPLACE FUNCTION ledger.model_get(p_model text)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'ul', 'pg_temp'
AS $function$
declare b ul.login_binding := ul.bind_login(); d jsonb;
begin
  d := ul.model_doc(b.application_id, p_model);
  return jsonb_build_object('document', d, 'hash', encode(sha256(convert_to(d::text, 'utf8')), 'hex'));
end $function$;

alter function ledger.model_get(p_model text) owner to ledger_owner;

revoke all on function ledger.model_get(p_model text) from public;

grant execute on function ledger.model_get(p_model text) to ledger_login;

CREATE OR REPLACE FUNCTION ledger.model_stage(p_cs uuid, p_doc jsonb, p_read_hash text)
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'ul', 'pg_temp'
AS $function$
declare b ul.login_binding := ul.bind_login(); d jsonb;
begin
  perform ul.cs_drafter(b); perform ul.cs_of_login(p_cs);
  d := ul.model_doc(b.application_id, p_doc->>'model');
  if p_read_hash is distinct from encode(sha256(convert_to(d::text, 'utf8')), 'hex') then
    raise exception 'model % changed since it was read; read it again', p_doc->>'model' using errcode = 'UL409'; end if;
  return ul.model_doc_stage(p_cs, p_doc, b.principal_id);
end $function$;

alter function ledger.model_stage(p_cs uuid, p_doc jsonb, p_read_hash text) owner to ledger_owner;

revoke all on function ledger.model_stage(p_cs uuid, p_doc jsonb, p_read_hash text) from public;

grant execute on function ledger.model_stage(p_cs uuid, p_doc jsonb, p_read_hash text) to ledger_login;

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
  if p_kind in ('member', 'member_prop', 'attribute', 'member_state', 'meaning', 'model_account') then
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
  elsif p_kind = 'model_account' then
    -- a measure's role in a model (decision 196's model document): input, calc or receives
    select max(greatest(x.tx_from, coalesce(x.tx_to, 0))), (jsonb_agg(jsonb_build_object('role', x.role)) filter (where x.tx_to is null))->0
      into version, value
    from ul.model_account x join ul.model mm on mm.tenant_id = x.tenant_id and mm.model_id = x.model_id
    where x.tenant_id = ul.t() and mm.application_id = p_app and mm.code = p_key->>'model' and x.account_id = mid;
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
  elsif p_kind = 'link' and not p_key ? 'staged_link' then
    -- a link named by codes: it exists when a current link of its type joins the two members
    select l.tx_from, to_jsonb(l) - 'tenant_id' - 'tx' into version, value
    from ul.link l join ul.link_type t on t.tenant_id = l.tenant_id and t.link_type_id = l.link_type_id
      and t.application_id = p_app and t.code = p_key->>'type'
    join ul.member f on f.tenant_id = l.tenant_id and f.member_id = l.from_member_id and f.code = p_key->>'from'
    join ul.member tm on tm.tenant_id = l.tenant_id and tm.member_id = l.to_member_id and tm.code = p_key->>'to'
    where l.tenant_id = ul.t() and l.tx_to is null and l.change_set_id is null limit 1;
  elsif p_kind = 'link' then
    -- an ended link's version is its newest commit; a staged addition has none to go stale
    select greatest(o.tx_from, coalesce(o.tx_to, 0)), to_jsonb(o) - 'tenant_id' - 'tx' into version, value
    from ul.link s join ul.link o on o.tenant_id = s.tenant_id and o.link_id = s.ends_link_id
    where s.tenant_id = ul.t() and s.link_id = (p_key->>'staged_link')::bigint;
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
      ('member_prop','set'),('attribute','set'),('attribute','end'),('attr_definition','add'),('member_state','set'),('definition','activate'),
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
  -- decision 200: the catalogue image of this commit, compiled in the same transaction (an error rolls the set back)
  perform ul.catalogue_publish(c.application_id, t);
  update ul.change_set set status = 'applied', applied_tx = t where tenant_id = ul.t() and change_set_id = p_cs;
  perform set_config('ul.cs_applying', '', true);
  return t;
end $function$;

CREATE OR REPLACE FUNCTION ul.cs_decider(b ul.login_binding, p_what text)
 RETURNS void
 LANGUAGE plpgsql
 STABLE
 SET search_path TO 'pg_catalog', 'ul', 'pg_temp'
AS $function$
begin
  if (select kind from ul.principal where tenant_id = b.tenant_id and principal_id = b.principal_id) = 'agent' then
    raise exception 'an AI agent cannot % a structure change', p_what using errcode = 'UL403'; end if;
  if p_what <> 'apply' and not b.may_approve then
    raise exception 'only a login allowed to approve may % a change set', p_what using errcode = 'UL403'; end if;
end $function$;

revoke all on function ul.cs_decider(b ul.login_binding, p_what text) from public;

grant execute on function ul.cs_decider(b ul.login_binding, p_what text) to public;

grant execute on function ul.cs_decider(b ul.login_binding, p_what text) to app;

grant execute on function ul.cs_decider(b ul.login_binding, p_what text) to ledger_owner;

CREATE OR REPLACE FUNCTION ul.cs_drafter(b ul.login_binding)
 RETURNS void
 LANGUAGE plpgsql
 STABLE
 SET search_path TO 'pg_catalog', 'ul', 'pg_temp'
AS $function$
declare k text;
begin
  select kind into k from ul.principal where tenant_id = b.tenant_id and principal_id = b.principal_id;
  if k = 'agent' and not exists (select 1 from ul_cache.agent_capability a where a.tenant_id = b.tenant_id
       and a.application_id = b.application_id and a.principal_id = b.principal_id and a.capability = 'propose_structure') then
    raise exception 'this agent has no propose_structure capability in the application' using errcode = 'UL403'; end if;
end $function$;

revoke all on function ul.cs_drafter(b ul.login_binding) from public;

grant execute on function ul.cs_drafter(b ul.login_binding) to public;

grant execute on function ul.cs_drafter(b ul.login_binding) to app;

grant execute on function ul.cs_drafter(b ul.login_binding) to ledger_owner;

CREATE OR REPLACE FUNCTION ul.cs_of_login(p_cs uuid)
 RETURNS ul.change_set
 LANGUAGE plpgsql
 STABLE
 SET search_path TO 'pg_catalog', 'ul', 'pg_temp'
AS $function$
declare b ul.login_binding := ul.bind_login(); c ul.change_set;
begin
  select * into c from ul.change_set where tenant_id = b.tenant_id and change_set_id = p_cs and application_id = b.application_id;
  if c.change_set_id is null then raise exception 'no change set % in this application', p_cs using errcode = 'UL404'; end if;
  return c;
end $function$;

revoke all on function ul.cs_of_login(p_cs uuid) from public;

grant execute on function ul.cs_of_login(p_cs uuid) to public;

grant execute on function ul.cs_of_login(p_cs uuid) to app;

grant execute on function ul.cs_of_login(p_cs uuid) to ledger_owner;

CREATE OR REPLACE FUNCTION ul.model_doc(p_app integer, p_model text)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE
AS $function$
declare m ul.model;
begin
  select * into m from ul.model where tenant_id = ul.t() and application_id = p_app and code = p_model;
  if m.model_id is null then raise exception 'no model %', p_model using errcode = 'UL422'; end if;
  return jsonb_build_object('model', m.code, 'kind', m.kind,
    'dimensions', coalesce((select jsonb_agg(jsonb_build_object('dim', d.code,
        'link_type', (select t.code from ul.link_type t where t.tenant_id = x.tenant_id and t.link_type_id = x.link_type_id),
        'default_member', (select dm.code from ul.member dm where dm.tenant_id = x.tenant_id and dm.member_id = x.default_member_id))
        order by d.code)
      from ul.model_dimension x join ul.dim d on d.tenant_id = x.tenant_id and d.dim_id = x.dim_id
      where x.tenant_id = ul.t() and x.model_id = m.model_id and x.tx_to is null and x.valid @> current_date), '[]'),
    'measures', coalesce((select jsonb_agg(jsonb_strip_nulls(jsonb_build_object('dim', d.code, 'code', a.code, 'role', ma.role,
        'type', ul.member_prop(a.member_id, 'measure_type'), 'unit', ul.member_prop(a.member_id, 'default_unit'),
        'rollup', ul.member_prop(a.member_id, 'default_rollup'),
        'class', (select jsonb_strip_nulls(jsonb_build_object('statement_class', k.statement_class, 'time_balance', k.time_balance,
                    'rate_type', k.rate_type, 'cf_category', k.cf_category, 'consol_role', k.consol_role, 'normal_sign', k.normal_sign))
                  from ul.account_class k where k.tenant_id = a.tenant_id and k.account_id = a.member_id and k.tx_to is null
                    and k.valid @> current_date limit 1),
        'meaning', (select jsonb_strip_nulls(jsonb_build_object('description', g.description, 'synonyms', to_jsonb(g.synonyms),
                      'owner', g.owner, 'example', g.example))
                    from ul.meaning g where g.tenant_id = a.tenant_id and g.kind = 'member' and g.object_id = a.member_id and g.tx_to is null)))
        order by d.code, a.code)
      from ul.model_account ma join ul.member a on a.tenant_id = ma.tenant_id and a.member_id = ma.account_id
      join ul.dim d on d.tenant_id = a.tenant_id and d.dim_id = a.dim_id
      where ma.tenant_id = ul.t() and ma.model_id = m.model_id and ma.tx_to is null), '[]'));
end $function$;

revoke all on function ul.model_doc(p_app integer, p_model text) from public;

grant execute on function ul.model_doc(p_app integer, p_model text) to public;

grant execute on function ul.model_doc(p_app integer, p_model text) to app;

grant execute on function ul.model_doc(p_app integer, p_model text) to ledger_owner;

CREATE OR REPLACE FUNCTION ul.model_doc_stage(p_cs uuid, p_doc jsonb, p_author uuid DEFAULT NULL::uuid, p_evidence jsonb DEFAULT NULL::jsonb)
 RETURNS integer
 LANGUAGE plpgsql
AS $function$
declare c ul.change_set := ul.cs_draft(p_cs); cur jsonb; n int := 0; x jsonb; o jsonb; k jsonb; p text; v text;
begin
  cur := ul.model_doc(c.application_id, p_doc->>'model');
  if p_doc ? 'kind' and p_doc->>'kind' is distinct from cur->>'kind' then
    perform ul.ci_stage(p_cs, 'model', 'set', jsonb_build_object('code', cur->>'model'), jsonb_build_object('kind', p_doc->>'kind'), null, p_author, p_evidence);
    n := n + 1; end if;
  -- dimensions: added or changed, then ended
  for x in select * from jsonb_array_elements(coalesce(p_doc->'dimensions', '[]')) loop
    select e into o from jsonb_array_elements(cur->'dimensions') e where e->>'dim' = x->>'dim';
    if o is distinct from x then
      perform ul.ci_stage(p_cs, 'model_dimension', 'set', jsonb_build_object('model', cur->>'model', 'dim', x->>'dim'), x - 'dim', null, p_author, p_evidence);
      n := n + 1; end if;
  end loop;
  for o in select * from jsonb_array_elements(cur->'dimensions') loop
    if not exists (select 1 from jsonb_array_elements(coalesce(p_doc->'dimensions', '[]')) e where e->>'dim' = o->>'dim') then
      perform ul.ci_stage(p_cs, 'model_dimension', 'end', jsonb_build_object('model', cur->>'model', 'dim', o->>'dim'), null, null, p_author, p_evidence);
      n := n + 1; end if;
  end loop;
  -- measures
  for x in select * from jsonb_array_elements(coalesce(p_doc->'measures', '[]')) loop
    k := jsonb_build_object('dim', coalesce(x->>'dim', 'Account'), 'code', x->>'code');
    select e into o from jsonb_array_elements(cur->'measures') e where e->>'dim' = k->>'dim' and e->>'code' = k->>'code';
    if o is null and not exists (select 1 from ul.member m join ul.dim d on d.tenant_id = m.tenant_id and d.dim_id = m.dim_id
                                 where m.tenant_id = ul.t() and d.application_id = c.application_id and d.code = k->>'dim' and m.code = k->>'code') then
      perform ul.ci_stage(p_cs, 'member', 'add', k, jsonb_strip_nulls(jsonb_build_object('measure_type', x->>'type', 'default_unit', x->>'unit',
        'default_rollup', x->>'rollup')) || coalesce(x->'class', '{}'), null, p_author, p_evidence);
      n := n + 1;
    else
      if o is null then
        o := jsonb_strip_nulls(jsonb_build_object('class', (select jsonb_strip_nulls(jsonb_build_object('statement_class', ac.statement_class,
               'time_balance', ac.time_balance, 'rate_type', ac.rate_type, 'cf_category', ac.cf_category, 'consol_role', ac.consol_role,
               'normal_sign', ac.normal_sign)) from ul.account_class ac join ul.member m on m.tenant_id = ac.tenant_id and m.member_id = ac.account_id
               join ul.dim d on d.tenant_id = m.tenant_id and d.dim_id = m.dim_id where ac.tenant_id = ul.t() and d.application_id = c.application_id
               and d.code = k->>'dim' and m.code = k->>'code' and ac.tx_to is null and ac.valid @> current_date limit 1)));
        select o || jsonb_strip_nulls(jsonb_build_object('type', ul.member_prop(m.member_id, 'measure_type'), 'unit', ul.member_prop(m.member_id, 'default_unit'),
                 'rollup', ul.member_prop(m.member_id, 'default_rollup'))) into o
        from ul.member m join ul.dim d on d.tenant_id = m.tenant_id and d.dim_id = m.dim_id
        where m.tenant_id = ul.t() and d.application_id = c.application_id and d.code = k->>'dim' and m.code = k->>'code';
      end if;
      if x ? 'class' and (x->'class') is distinct from (o->'class') then
        raise exception 'measure %: changing the class of a measure that exists is decision 151''s reshape, not built yet', k->>'code'
          using errcode = 'UL422'; end if;
      foreach p in array array['type', 'unit', 'rollup'] loop
        v := x->>p;
        if v is not null and v is distinct from o->>p then
          perform ul.ci_stage(p_cs, 'member_prop', 'set', k || jsonb_build_object('prop', case p when 'type' then 'measure_type'
            when 'unit' then 'default_unit' else 'default_rollup' end), jsonb_build_object('value', v), null, p_author, p_evidence);
          n := n + 1; end if;
      end loop;
    end if;
    if x->>'role' is distinct from o->>'role' then
      perform ul.ci_stage(p_cs, 'model_account', 'set', k || jsonb_build_object('model', cur->>'model'),
        jsonb_build_object('role', coalesce(x->>'role', 'input')), null, p_author, p_evidence);
      n := n + 1; end if;
    if x ? 'meaning' and (x->'meaning') is distinct from (o->'meaning') then
      perform ul.ci_stage(p_cs, 'meaning', 'set', k, x->'meaning', null, p_author, p_evidence);
      n := n + 1; end if;
  end loop;
  for o in select * from jsonb_array_elements(cur->'measures') loop
    if not exists (select 1 from jsonb_array_elements(coalesce(p_doc->'measures', '[]')) e
                   where coalesce(e->>'dim', 'Account') = o->>'dim' and e->>'code' = o->>'code') then
      perform ul.ci_stage(p_cs, 'model_account', 'end', jsonb_build_object('model', cur->>'model', 'dim', o->>'dim', 'code', o->>'code'), null, null, p_author, p_evidence);
      n := n + 1; end if;
  end loop;
  return n;
end $function$;

revoke all on function ul.model_doc_stage(p_cs uuid, p_doc jsonb, p_author uuid, p_evidence jsonb) from public;

grant execute on function ul.model_doc_stage(p_cs uuid, p_doc jsonb, p_author uuid, p_evidence jsonb) to public;

grant execute on function ul.model_doc_stage(p_cs uuid, p_doc jsonb, p_author uuid, p_evidence jsonb) to app;

grant execute on function ul.model_doc_stage(p_cs uuid, p_doc jsonb, p_author uuid, p_evidence jsonb) to ledger_owner;

CREATE OR REPLACE FUNCTION ul.vendor_upgrade(p_app integer, p_pack text, p_from integer, p_from_manifest jsonb, p_to integer, p_to_manifest jsonb, p_actor uuid)
 RETURNS uuid
 LANGUAGE plpgsql
AS $function$
declare cs uuid := gen_random_uuid(); t bigint; nd jsonb; od jsonb; cd jsonb; td jsonb; n jsonb; o jsonb; c jsonb; f text;
  cur int; tm jsonb; ev jsonb; mk jsonb; nn int := 0;
begin
  if (select kind from ul.principal where tenant_id = ul.t() and principal_id = p_actor) is distinct from 'person' then
    raise exception 'only a person upgrades a vendor pack'; end if;
  if not exists (select 1 from ul.vendor_pack_release where pack_code = p_pack and version = p_from
                 and manifest_sha256 = sha256(convert_to(p_from_manifest::text, 'utf8')))
     or not exists (select 1 from ul.vendor_pack_release where pack_code = p_pack and version = p_to
                 and manifest_sha256 = sha256(convert_to(p_to_manifest::text, 'utf8'))) then
    raise exception 'vendor pack %: versions % and % must both be published releases with these manifests', p_pack, p_from, p_to; end if;
  select max(version) into cur from ul.vendor_pack_install where tenant_id = ul.t() and pack_code = p_pack;
  if cur is distinct from p_from then raise exception 'vendor pack %: version % is installed, not %', p_pack, cur, p_from; end if;
  if p_to <= p_from then raise exception 'vendor pack %: an upgrade goes to a later version', p_pack; end if;
  t := ul.begin_commit(p_actor, 'config', sha256(convert_to(p_to_manifest::text, 'utf8')));
  insert into ul.change_set (tenant_id, change_set_id, application_id, kind, title, effective, base_tx, created_by, created_tx, source)
  values (ul.t(), cs, p_app, 'vendor_upgrade', format('%s %s to %s', p_pack, p_from, p_to), current_date, t, p_actor, t,
          jsonb_build_object('pack', p_pack, 'version', p_to, 'sha256', encode(sha256(convert_to(p_to_manifest::text, 'utf8')), 'hex')));
  ev := jsonb_build_object('source', 'vendor upgrade', 'pack', p_pack, 'from', p_from, 'to', p_to);
  for nd in select * from jsonb_array_elements(coalesce(p_to_manifest->'model_docs', '[]')) loop
    select e into od from jsonb_array_elements(coalesce(p_from_manifest->'model_docs', '[]')) e where e->>'model' = nd->>'model';
    cd := ul.model_doc(p_app, nd->>'model');
    td := cd;                       -- the target: yours, with the vendor's changes you did not make yourself
    tm := '[]';
    for c in select * from jsonb_array_elements(cd->'measures') loop
      select e into n from jsonb_array_elements(nd->'measures') e where coalesce(e->>'dim', 'Account') = c->>'dim' and e->>'code' = c->>'code';
      select e into o from jsonb_array_elements(coalesce(od->'measures', '[]')) e where coalesce(e->>'dim', 'Account') = c->>'dim' and e->>'code' = c->>'code';
      if n is null and o is not null and (c->>'role') is not distinct from (o->>'role') then
        continue;                   -- the vendor retired it and you left its role alone: it leaves the model
      end if;
      if n is not null then
        foreach f in array array['role', 'type', 'unit', 'rollup', 'meaning'] loop
          if (n->f) is distinct from (o->f) and (c->f) is distinct from (n->f) then
            if (c->f) is not distinct from (o->f) then
              c := case when n ? f then jsonb_set(c, array[f], n->f) else c - f end;
            else
              -- a conflict: the vendor and you both changed it. Staged with the vendor's value; applies only if accepted
              mk := jsonb_build_object('dim', c->>'dim', 'code', c->>'code');
              perform ul.ci_stage(cs, case f when 'role' then 'model_account' when 'meaning' then 'meaning' else 'member_prop' end, 'set',
                case f when 'role' then mk || jsonb_build_object('model', nd->>'model') when 'meaning' then mk
                       else mk || jsonb_build_object('prop', case f when 'type' then 'measure_type' when 'unit' then 'default_unit' else 'default_rollup' end) end,
                case f when 'role' then jsonb_build_object('role', n->>f) when 'meaning' then n->f else jsonb_build_object('value', n->>f) end,
                format('vendor and customer both changed %s', f), p_actor,
                ev || jsonb_build_object('conflict', jsonb_build_object('field', f, 'base', o->f, 'vendor', n->f, 'yours', c->f)));
              nn := nn + 1;
            end if;
          end if;
        end loop;
      end if;
      tm := tm || jsonb_build_array(c);
    end loop;
    -- measures the vendor adds that you do not have
    for n in select * from jsonb_array_elements(nd->'measures') loop
      if not exists (select 1 from jsonb_array_elements(cd->'measures') e where e->>'dim' = coalesce(n->>'dim', 'Account') and e->>'code' = n->>'code')
         and not exists (select 1 from jsonb_array_elements(coalesce(od->'measures', '[]')) e where coalesce(e->>'dim', 'Account') = coalesce(n->>'dim', 'Account')
                         and e->>'code' = n->>'code') then
        tm := tm || jsonb_build_array(n);
      end if;
    end loop;
    td := jsonb_set(td, '{measures}', tm);
    nn := nn + ul.model_doc_stage(cs, td, p_actor, ev);
  end loop;
  return cs;
end $function$;

revoke all on function ul.vendor_upgrade(p_app integer, p_pack text, p_from integer, p_from_manifest jsonb, p_to integer, p_to_manifest jsonb, p_actor uuid) from public;

grant execute on function ul.vendor_upgrade(p_app integer, p_pack text, p_from integer, p_from_manifest jsonb, p_to integer, p_to_manifest jsonb, p_actor uuid) to public;

grant execute on function ul.vendor_upgrade(p_app integer, p_pack text, p_from integer, p_from_manifest jsonb, p_to integer, p_to_manifest jsonb, p_actor uuid) to app;

grant execute on function ul.vendor_upgrade(p_app integer, p_pack text, p_from integer, p_from_manifest jsonb, p_to integer, p_to_manifest jsonb, p_actor uuid) to ledger_owner;

CREATE TRIGGER catalogue_guard BEFORE INSERT OR DELETE OR UPDATE ON ul.model_account FOR EACH ROW EXECUTE FUNCTION ul.catalogue_guard();

-- written by hand: ledger_owner's writes for the change set routes (as in db/parts/30-roles.sql)
grant insert, update on ul.change_set, ul.change_item, ul.link, ul.member, ul.member_attr, ul.member_state,
  ul.attr_definition, ul.definition, ul.meaning, ul.application, ul.model, ul.model_dimension, ul.model_account, ul.account_class to ledger_owner;
grant delete on ul.change_item to ledger_owner;
grant insert on ul.catalogue_version, ul.catalogue_image to ledger_owner;
