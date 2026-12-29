-- Decisions 198 (its loader and builders) and 203 (evidence and per-item outcomes): the first part of the metadata
-- catalogue's step C4 (section 12 item 91). change_item gains evidence, outcome and decided_by; ul.ci_decide; a link
-- between members named by codes is an item; a member item carries its account class; v_change_item_acceptance.
-- Columns and the view written by hand; functions from a fresh build's definitions (db/tools/migration_draft.py),
-- checked by scripts/check_migrations.sh.
set search_path = ul, public;
alter table change_item add column evidence jsonb, add column outcome text check (outcome in ('accepted', 'rejected')), add column decided_by uuid;
set check_function_bodies = off;   -- functions refer to each other; pg_dump loads them the same way
drop function ul.ci_stage(p_cs uuid, p_kind text, p_op text, p_key jsonb, p_after jsonb, p_reason text, p_author uuid);

CREATE OR REPLACE FUNCTION ul.change_item_draft()
 RETURNS trigger
 LANGUAGE plpgsql
AS $function$
declare st text; r ul.change_item;
begin
  r := case when tg_op = 'DELETE' then old else new end;
  select status into st from ul.change_set where tenant_id = r.tenant_id and change_set_id = r.change_set_id;
  if tg_op = 'UPDATE' then
    -- decision 203: a reviewer decides an item while the set is submitted (ul.ci_decide)
    if coalesce(current_setting('ul.ci_deciding', true), '') = r.change_set_id::text and st = 'submitted'
       and (to_jsonb(new) - 'outcome' - 'decided_by') = (to_jsonb(old) - 'outcome' - 'decided_by') then
      return new; end if;
    -- a rebase re-reads the object's version and value; nothing else about an item changes once staged
    if coalesce(current_setting('ul.cs_rebasing', true), '') <> r.change_set_id::text
       or (to_jsonb(new) - 'base_tx' - 'before' - 'validation') <> (to_jsonb(old) - 'base_tx' - 'before' - 'validation') then
      raise exception 'a change item changes only by a rebase of its base version'; end if;
    return new;
  end if;
  if st is distinct from 'draft' then
    raise exception 'change items are added or removed only while the change set is a draft (it is %)', st; end if;
  return r;
end $function$;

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

CREATE OR REPLACE FUNCTION ul.ci_check(p_item ul.change_item)
 RETURNS void
 LANGUAGE plpgsql
AS $function$
declare app int; o record; who text;
begin
  if p_item.kind = 'link' and p_item.op = 'add' and p_item.object_key ? 'staged_link' then return; end if;
  select application_id into app from ul.change_set where tenant_id = ul.t() and change_set_id = p_item.change_set_id;
  o := ul.ci_object(app, p_item.kind, p_item.object_key);
  if (p_item.op = 'add' and o.version is not null) or (p_item.op <> 'add' and o.version is distinct from p_item.base_tx) then
    select coalesce(p.display_name, p.principal_id::text) into who from ul.commit_log l
      join ul.principal p on p.tenant_id = l.tenant_id and p.principal_id = l.actor_id
    where l.tenant_id = ul.t() and l.tx = o.version;
    raise exception 'change item % (% % %) is stale: % changed it at commit % after it was staged; rebase the change set onto current',
      p_item.item_no, p_item.op, p_item.kind, p_item.object_key, coalesce(who, 'someone'), o.version
      using errcode = 'UL409', detail = jsonb_build_object('change_set', p_item.change_set_id, 'item', p_item.item_no,
        'kind', p_item.kind, 'object', p_item.object_key, 'then', p_item.before, 'now', o.value, 'changed_by', who,
        'changed_tx', o.version, 'base_tx', p_item.base_tx)::text;
  end if;
end $function$;

CREATE OR REPLACE FUNCTION ul.ci_decide(p_cs uuid, p_item integer, p_outcome text, p_reviewer uuid)
 RETURNS void
 LANGUAGE plpgsql
AS $function$
declare i ul.change_item; st text; ak text;
begin
  select status into st from ul.change_set where tenant_id = ul.t() and change_set_id = p_cs;
  if st is distinct from 'submitted' then raise exception 'items are accepted or rejected while the change set is submitted (it is %)', st; end if;
  select * into i from ul.change_item where tenant_id = ul.t() and change_set_id = p_cs and item_no = p_item;
  if i.item_no is null then raise exception 'no item % in the change set', p_item; end if;
  if i.kind = 'link' and i.object_key ? 'staged_link' then raise exception 'a staged link is decided with its change set, not alone'; end if;
  select kind into ak from ul.principal where tenant_id = ul.t() and principal_id = p_reviewer;
  if ak is distinct from 'person' then raise exception 'only a person decides a change item'; end if;
  if p_reviewer = i.author_id then raise exception 'the author of an item does not decide it'; end if;
  perform set_config('ul.ci_deciding', p_cs::text, true);
  update ul.change_item set outcome = p_outcome, decided_by = p_reviewer where tenant_id = ul.t() and change_set_id = p_cs and item_no = p_item;
  perform set_config('ul.ci_deciding', '', true);
end $function$;

revoke all on function ul.ci_decide(p_cs uuid, p_item integer, p_outcome text, p_reviewer uuid) from public;

grant execute on function ul.ci_decide(p_cs uuid, p_item integer, p_outcome text, p_reviewer uuid) to public;

grant execute on function ul.ci_decide(p_cs uuid, p_item integer, p_outcome text, p_reviewer uuid) to app;

grant execute on function ul.ci_decide(p_cs uuid, p_item integer, p_outcome text, p_reviewer uuid) to ledger_owner;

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
      ('meaning','set'),('link','add')) then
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
  insert into ul.change_item (tenant_id, change_set_id, item_no, kind, op, object_key, after, before, base_tx, reason, author_id, staged_tx, evidence)
  values (ul.t(), p_cs, n, p_kind, p_op, p_key, p_after, o.value, o.version, p_reason, coalesce(p_author, c.created_by),
          coalesce(nullif(current_setting('ul.tx', true), '')::bigint, c.created_tx), p_evidence);
  return n;
end $function$;

revoke all on function ul.ci_stage(p_cs uuid, p_kind text, p_op text, p_key jsonb, p_after jsonb, p_reason text, p_author uuid, p_evidence jsonb) from public;

grant execute on function ul.ci_stage(p_cs uuid, p_kind text, p_op text, p_key jsonb, p_after jsonb, p_reason text, p_author uuid, p_evidence jsonb) to public;

grant execute on function ul.ci_stage(p_cs uuid, p_kind text, p_op text, p_key jsonb, p_after jsonb, p_reason text, p_author uuid, p_evidence jsonb) to app;

grant execute on function ul.ci_stage(p_cs uuid, p_kind text, p_op text, p_key jsonb, p_after jsonb, p_reason text, p_author uuid, p_evidence jsonb) to ledger_owner;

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
  for ci in select * from ul.change_item i where i.tenant_id = ul.t() and i.change_set_id = p_cs and i.outcome is distinct from 'rejected'
            order by i.item_no loop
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
              and (i.kind <> 'link' or not i.object_key ? 'staged_link') and i.outcome is distinct from 'rejected' order by i.item_no loop
    perform ul.ci_apply(ci, t); end loop;
  -- decision 200: the catalogue image of this commit, compiled in the same transaction (an error rolls the set back)
  perform ul.catalogue_publish(c.application_id, t);
  update ul.change_set set status = 'applied', applied_tx = t where tenant_id = ul.t() and change_set_id = p_cs;
  perform set_config('ul.cs_applying', '', true);
  return t;
end $function$;

CREATE OR REPLACE FUNCTION ul.cs_rebase(p_cs uuid)
 RETURNS integer
 LANGUAGE plpgsql
AS $function$
declare c ul.change_set; i ul.change_item; o record; n int := 0;
begin
  select * into c from ul.change_set where tenant_id = ul.t() and change_set_id = p_cs for update;
  if c.status not in ('draft', 'submitted', 'approved') then raise exception 'change set % is %; nothing to rebase', c.title, c.status; end if;
  perform set_config('ul.cs_rebasing', p_cs::text, true);
  for i in select * from ul.change_item where tenant_id = ul.t() and change_set_id = p_cs order by item_no loop
    if i.kind = 'link' and i.op = 'add' and i.object_key ? 'staged_link' then continue; end if;
    o := ul.ci_object(c.application_id, i.kind, i.object_key);
    if i.op = 'add' and o.version is not null then
      perform set_config('ul.cs_rebasing', '', true);
      raise exception 'change item % adds % %, which now exists; remove it from the change set', i.item_no, i.kind, i.object_key
        using errcode = 'UL409'; end if;
    if i.op <> 'add' and o.version is distinct from i.base_tx then
      update ul.change_item set base_tx = o.version, before = o.value
      where tenant_id = ul.t() and change_set_id = p_cs and item_no = i.item_no;
      n := n + 1;
    end if;
  end loop;
  if c.status = 'approved' and n > 0 then
    update ul.change_set set status = 'submitted', approved_by = null, approved_tx = null, preview_hash = null
    where tenant_id = ul.t() and change_set_id = p_cs;
  end if;
  perform set_config('ul.cs_rebasing', '', true);
  return n;
end $function$;

create view v_change_item_acceptance with (security_invoker = true) as
select i.tenant_id, i.author_id, p.display_name author, p.kind author_kind, i.kind item_kind,
       count(*) filter (where i.outcome is distinct from 'rejected') accepted,
       count(*) filter (where i.outcome = 'rejected') rejected,
       ul.round_half_even(count(*) filter (where i.outcome is distinct from 'rejected')::numeric / count(*), 4) acceptance
from ul.change_item i join ul.change_set c on c.tenant_id = i.tenant_id and c.change_set_id = i.change_set_id and c.status = 'applied'
join ul.principal p on p.tenant_id = i.tenant_id and p.principal_id = i.author_id
group by 1, 2, 3, 4, 5;
grant select, insert, update, delete on ul.v_change_item_acceptance to app;
grant select on ul.v_change_item_acceptance to ledger_owner;
