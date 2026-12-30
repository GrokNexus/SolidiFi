-- Master data step MD1 (section 12 item 93), first part: decision 215 (select, act, preview, stage) and decision 216's
-- move under. ul.change_op keeps each operation's selector, action and matched members; ul.cs_stage_op stages one item
-- (or one move) per member with the operation's number on the item (change_item.change_op); ul.cs_ops_check, called
-- from ul.cs_apply, refuses with UL409 an operation whose selector picks other members at apply; ledger.cs_preview
-- lists the operations. The table and grants written by hand (row security and its policy come with the tenant
-- table's event trigger); functions from a fresh build's definitions (db/tools/migration_draft.py), checked by
-- scripts/check_migrations.sh.
set search_path = ul, public;
create table change_op (
  tenant_id uuid not null, change_set_id uuid not null, op_no int not null, dim_id int not null,
  selector text not null, action jsonb not null, matched int not null, matched_hash bytea not null, matched_codes text[] not null,
  author_id uuid not null, actor_kind text not null, evidence jsonb, staged_tx bigint not null,
  primary key (tenant_id, change_set_id, op_no),
  foreign key (tenant_id, change_set_id) references change_set, foreign key (tenant_id, dim_id) references dim,
  foreign key (tenant_id, author_id) references principal, foreign key (tenant_id, staged_tx) references commit_log);
alter table change_item add column change_op int;
grant select, insert, update, delete on ul.change_op to app;
grant select, insert on ul.change_op to ledger_owner;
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
    -- decision 215: each operation, its selector, action and how many members it matched
    'operations', coalesce((select jsonb_agg(jsonb_build_object('op', o.op_no, 'dimension', (select code from ul.dim where tenant_id = o.tenant_id and dim_id = o.dim_id),
        'selector', o.selector, 'action', o.action, 'matched', o.matched, 'sample', to_jsonb(o.matched_codes[1:5])) order by o.op_no)
      from ul.change_op o where o.tenant_id = c.tenant_id and o.change_set_id = p_cs), '[]'::jsonb),
    -- decision 214: the members whose inherited values the set changes
    'follow_ons', coalesce((select jsonb_agg(to_jsonb(f)) from ul.cs_follow_ons(p_cs) f), '[]'::jsonb),
    -- a structure request's staged links (DH5's request inbox): each add, and each end with the parent it leaves
    'links', coalesce((select jsonb_agg(jsonb_build_object('op', l.cs_op, 'type', lt.code, 'member', ul.member_code(l.from_member_id),
        'parent', ul.member_code(coalesce(l.to_member_id, e.to_member_id)), 'from', lower(l.valid)) order by l.link_id)
      from ul.link l join ul.link_type lt on lt.tenant_id = l.tenant_id and lt.link_type_id = l.link_type_id
      left join ul.link e on e.tenant_id = l.tenant_id and e.link_id = l.ends_link_id
      where l.tenant_id = c.tenant_id and l.change_set_id = p_cs), '[]'::jsonb));
end $function$;

CREATE OR REPLACE FUNCTION ledger.cs_stage_op(p_cs uuid, p_dim text, p_selector text, p_action jsonb, p_evidence jsonb DEFAULT NULL::jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'ul', 'pg_temp'
AS $function$
declare b ul.login_binding := ul.bind_login();
begin
  perform ul.cs_drafter(b); perform ul.cs_of_login(p_cs);
  return ul.cs_stage_op(p_cs, p_dim, p_selector, p_action, b.principal_id, p_evidence);
end $function$;

alter function ledger.cs_stage_op(p_cs uuid, p_dim text, p_selector text, p_action jsonb, p_evidence jsonb) owner to ledger_owner;

revoke all on function ledger.cs_stage_op(p_cs uuid, p_dim text, p_selector text, p_action jsonb, p_evidence jsonb) from public;

grant execute on function ledger.cs_stage_op(p_cs uuid, p_dim text, p_selector text, p_action jsonb, p_evidence jsonb) to ledger_login;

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
  insert into ul.change_item (tenant_id, change_set_id, item_no, kind, op, object_key, after, before, base_tx, reason, author_id, staged_tx, evidence, change_op)
  values (ul.t(), p_cs, n, p_kind, p_op, p_key, p_after, o.value, o.version, p_reason, coalesce(p_author, c.created_by),
          coalesce(nullif(current_setting('ul.tx', true), '')::bigint, c.created_tx), p_evidence,
          nullif(current_setting('ul.change_op', true), '')::int);   -- decision 215: the operation that staged it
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
end $function$;

CREATE OR REPLACE FUNCTION ul.cs_ops_check(p_cs uuid)
 RETURNS void
 LANGUAGE plpgsql
AS $function$
declare c ul.change_set; o ul.change_op; now_codes text[]; added text[]; gone text[];
begin
  select * into c from ul.change_set where tenant_id = ul.t() and change_set_id = p_cs;
  for o in select * from ul.change_op where tenant_id = ul.t() and change_set_id = p_cs order by op_no loop
    now_codes := array(select s.member from ul.member_select(c.application_id, (select code from ul.dim where tenant_id = ul.t() and dim_id = o.dim_id),
                         o.selector, coalesce(c.effective, current_date), coalesce(o.action->'move_under'->>'tree', o.action->>'tree')) s order by 1);
    if sha256(convert_to(array_to_string(now_codes, chr(31)), 'utf8')) <> o.matched_hash then
      added := array(select x from unnest(now_codes) x except select y from unnest(o.matched_codes) y order by 1);
      gone := array(select y from unnest(o.matched_codes) y except select x from unnest(now_codes) x order by 1);
      raise exception 'operation % (%) picked % member(s) when staged and picks % now: added %, gone %; stage it again',
        o.op_no, o.selector, o.matched, cardinality(now_codes), coalesce(nullif(array_to_string(added[1:10], ', '), ''), 'none'),
        coalesce(nullif(array_to_string(gone[1:10], ', '), ''), 'none') using errcode = 'UL409';
    end if;
  end loop;
end $function$;

revoke all on function ul.cs_ops_check(p_cs uuid) from public;

grant execute on function ul.cs_ops_check(p_cs uuid) to public;

grant execute on function ul.cs_ops_check(p_cs uuid) to app;

grant execute on function ul.cs_ops_check(p_cs uuid) to ledger_owner;

CREATE OR REPLACE FUNCTION ul.cs_stage_op(p_cs uuid, p_dim text, p_selector text, p_action jsonb, p_author uuid, p_evidence jsonb DEFAULT NULL::jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
AS $function$
declare c ul.change_set := ul.cs_draft(p_cs); d date; codes text[]; n int; k int; m text; v_dim int; items int := 0; tree text; par int;
begin
  d := coalesce(c.effective, current_date);
  select dim_id into v_dim from ul.dim where tenant_id = ul.t() and application_id = c.application_id and code = p_dim;
  if v_dim is null then raise exception 'no dimension %', p_dim using errcode = 'UL422'; end if;
  tree := coalesce(p_action->'move_under'->>'tree', p_action->>'tree');
  codes := array(select s.member from ul.member_select(c.application_id, p_dim, p_selector, d, tree) s order by 1);
  if cardinality(codes) = 0 then raise exception 'selector "%" picks no member of % on %', p_selector, p_dim, d using errcode = 'UL422'; end if;
  if not (p_action ? 'set' or p_action ? 'clear' or p_action ? 'move_under') then
    raise exception 'an operation sets an attribute, clears one to inherited or moves members under a parent' using errcode = 'UL422'; end if;
  select coalesce(max(op_no), 0) + 1 into n from ul.change_op where tenant_id = ul.t() and change_set_id = p_cs;
  insert into ul.change_op values (ul.t(), p_cs, n, v_dim, p_selector, p_action, cardinality(codes),
    sha256(convert_to(array_to_string(codes, chr(31)), 'utf8')), codes, coalesce(p_author, c.created_by),
    coalesce((select kind from ul.principal where tenant_id = ul.t() and principal_id = coalesce(p_author, c.created_by)), 'person'), p_evidence,
    coalesce(nullif(current_setting('ul.tx', true), '')::bigint, c.created_tx));
  if p_action ? 'move_under' then
    select mm.member_id into par from ul.member mm where mm.tenant_id = ul.t() and mm.dim_id = v_dim and mm.code = p_action->'move_under'->>'parent';
    if par is null then raise exception 'no parent % in %', p_action->'move_under'->>'parent', p_dim using errcode = 'UL422'; end if;
    if tree is null then raise exception 'a move names its tree' using errcode = 'UL422'; end if;
    foreach m in array codes loop
      perform ul.cs_move(p_cs, tree, (select mm.member_id from ul.member mm where mm.tenant_id = ul.t() and mm.dim_id = v_dim and mm.code = m), par);
      items := items + 1;
    end loop;
  else
    perform set_config('ul.change_op', n::text, true);
    foreach m in array codes loop
      k := ul.ci_stage(p_cs, 'attribute', case when p_action ? 'clear' then 'end' else 'set' end,
             jsonb_build_object('dim', p_dim, 'code', m, 'attr', coalesce(p_action->'set'->>'attr', p_action->>'clear')),
             case when p_action ? 'set' then jsonb_build_object('value', p_action->'set'->'value') end,
             null, p_author, p_evidence);
      items := items + 1;
    end loop;
    perform set_config('ul.change_op', '', true);
  end if;
  return jsonb_build_object('op', n, 'matched', cardinality(codes), 'items', items, 'sample', to_jsonb(codes[1:5]));
end $function$;

revoke all on function ul.cs_stage_op(p_cs uuid, p_dim text, p_selector text, p_action jsonb, p_author uuid, p_evidence jsonb) from public;

grant execute on function ul.cs_stage_op(p_cs uuid, p_dim text, p_selector text, p_action jsonb, p_author uuid, p_evidence jsonb) to public;

grant execute on function ul.cs_stage_op(p_cs uuid, p_dim text, p_selector text, p_action jsonb, p_author uuid, p_evidence jsonb) to app;

grant execute on function ul.cs_stage_op(p_cs uuid, p_dim text, p_selector text, p_action jsonb, p_author uuid, p_evidence jsonb) to ledger_owner;
