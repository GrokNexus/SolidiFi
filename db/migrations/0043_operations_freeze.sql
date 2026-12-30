-- Master data steps MD1 and MD6, decisions 216 and 229. ul.cs_stage_op reparents by a table, adds a member like another
-- and renames a label set by a pattern; a freeze_window definition (one-off or around every period end, on a dimension
-- or a tree, with a role's exemption) stops ul.cs_apply while it is open (ul.cs_frozen_by, ul.cs_freeze_check).
set search_path = ul, public;
alter table definition drop constraint definition_kind_check;
alter table definition add constraint definition_kind_check check (kind in (
    'rule','rule_set','check','member_set','form','report','book','variance','data_contract','export',
    'approval_policy','ai_policy','ai_prompt','journal_template','materiality','allocation','spread_profile',
    'workflow','close_task_template','notification_rule','smart_list','consolidation_settings','test',
    'promotion_package','json_schema','control','extension_pack','consolidation_journal',
    'model_contract','rolling_forecast','transform','grid','freeze_window'));
set search_path = ul, public;
set check_function_bodies = off;   -- functions refer to each other; pg_dump loads them the same way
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
  -- decision 229: a freeze window open today stops the apply (UL423), unless the person applying holds its exempt role
  perform ul.cs_freeze_check(p_cs, p_actor);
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

CREATE OR REPLACE FUNCTION ul.cs_freeze_check(p_cs uuid, p_actor uuid)
 RETURNS void
 LANGUAGE plpgsql
AS $function$
declare f record;
begin
  select * into f from ul.cs_frozen_by(p_cs, p_actor) limit 1;
  if f.window_code is not null then
    raise exception 'change set % touches %, which freeze window % holds %; it applies once the window closes',
      (select title from ul.change_set where tenant_id = ul.t() and change_set_id = p_cs), f.member, f.window_code,
      coalesce('until ' || f.until, 'until it is ended') using errcode = 'UL423'; end if;
end $function$;

revoke all on function ul.cs_freeze_check(p_cs uuid, p_actor uuid) from public;

grant execute on function ul.cs_freeze_check(p_cs uuid, p_actor uuid) to public;

grant execute on function ul.cs_freeze_check(p_cs uuid, p_actor uuid) to app;

grant execute on function ul.cs_freeze_check(p_cs uuid, p_actor uuid) to ledger_owner;

CREATE OR REPLACE FUNCTION ul.cs_frozen_by(p_cs uuid, p_actor uuid, p_day date DEFAULT CURRENT_DATE)
 RETURNS TABLE(window_code text, member text, until date)
 LANGUAGE sql
 STABLE
AS $function$
  with c as (select * from ul.change_set where tenant_id = ul.t() and change_set_id = p_cs),
       fw as (select d.code, d.body from ul.definition d, c
              where d.tenant_id = ul.t() and d.application_id = c.application_id and d.kind = 'freeze_window' and d.status = 'active' and d.tx_to is null),
       touched as (select t.member_id from ul.cs_touched(p_cs) t
                   union
                   select m.member_id from ul.change_item i join c on true
                   join ul.dim dd on dd.tenant_id = i.tenant_id and dd.application_id = c.application_id and dd.code = i.object_key->>'dim'
                   join ul.member m on m.tenant_id = i.tenant_id and m.dim_id = dd.dim_id and m.code = i.object_key->>'code'
                   where i.tenant_id = ul.t() and i.change_set_id = p_cs),
       open_now as (
         select fw.code, fw.body, (fw.body->>'to')::date until from fw
         where not fw.body ? 'recurring' and (fw.body->>'from')::date <= p_day and (fw.body->>'to' is null or p_day <= (fw.body->>'to')::date)
         union all
         select fw.code, fw.body, max(p.ends + coalesce((fw.body->>'days_after')::int, 0)) from fw, c
         join ul.application a on a.tenant_id = ul.t() and a.application_id = c.application_id
         join ul.period p on p.tenant_id = ul.t() and p.calendar_id = a.calendar_id and p.grain = 'period'
         where fw.body->>'recurring' = 'period_end'
           and p_day between p.ends - coalesce((fw.body->>'days_before')::int, 0) and p.ends + coalesce((fw.body->>'days_after')::int, 0)
         group by fw.code, fw.body),
       exempt as (select ro.code from ul.principal_role pr join ul.role ro on ro.tenant_id = pr.tenant_id and ro.role_id = pr.role_id, c
                  where pr.tenant_id = ul.t() and pr.principal_id = p_actor and pr.tx_to is null and pr.valid @> p_day and ro.application_id = c.application_id)
  select o.code, m.code, o.until from open_now o, c
  join touched x on true join ul.member m on m.tenant_id = ul.t() and m.member_id = x.member_id
  where not exists (select 1 from exempt e where e.code = o.body->>'exempt_role')
    and ((o.body ? 'dimension' and m.dim_id = (select dim_id from ul.dim where tenant_id = ul.t() and application_id = c.application_id and code = o.body->>'dimension'))
      or (o.body ? 'tree' and exists (select 1 from ul.link l where l.tenant_id = ul.t() and l.change_set_id = p_cs
                                       and l.link_type_id = ul.lt(c.application_id, o.body->>'tree')
                                       and m.member_id in (l.from_member_id, l.to_member_id))))
  order by 1, 2 $function$;

revoke all on function ul.cs_frozen_by(p_cs uuid, p_actor uuid, p_day date) from public;

grant execute on function ul.cs_frozen_by(p_cs uuid, p_actor uuid, p_day date) to public;

grant execute on function ul.cs_frozen_by(p_cs uuid, p_actor uuid, p_day date) to app;

grant execute on function ul.cs_frozen_by(p_cs uuid, p_actor uuid, p_day date) to ledger_owner;

CREATE OR REPLACE FUNCTION ul.cs_stage_op(p_cs uuid, p_dim text, p_selector text, p_action jsonb, p_author uuid, p_evidence jsonb DEFAULT NULL::jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
AS $function$
declare c ul.change_set := ul.cs_draft(p_cs); d date; codes text[]; n int; k int; m text; v_dim int; items int := 0; tree text; par int;
        v_lt int; mid int; lk record; ch record; v jsonb; dcode text; miss text[]; tl record; cur text; nv text;
begin
  d := coalesce(c.effective, current_date);
  select dim_id into v_dim from ul.dim where tenant_id = ul.t() and application_id = c.application_id and code = p_dim;
  if v_dim is null then raise exception 'no dimension %', p_dim using errcode = 'UL422'; end if;
  tree := coalesce(p_action->'move_under'->>'tree', p_action->>'tree');
  codes := array(select s.member from ul.member_select(c.application_id, p_dim, p_selector, d, tree) s order by 1);
  if cardinality(codes) = 0 then raise exception 'selector "%" picks no member of % on %', p_selector, p_dim, d using errcode = 'UL422'; end if;
  if not (p_action ? 'set' or p_action ? 'clear' or p_action ? 'move_under' or p_action ? 'copy' or p_action ? 'lookup' or p_action ? 'retire'
          or p_action ? 'insert_level' or p_action ? 'remove_level' or p_action ? 'reparent' or p_action ? 'add_like' or p_action ? 'rename') then
    raise exception 'an operation sets an attribute, clears one to inherited, copies one, sets one from a table, renames by a pattern, retires members, adds one like another, moves or reparents members, or inserts or removes a level' using errcode = 'UL422'; end if;
  tree := coalesce(tree, p_action->'insert_level'->>'tree', p_action->'remove_level'->>'tree', p_action->'reparent'->>'tree');
  if p_action ? 'reparent' then
    miss := array(select x from unnest(codes) x where not (p_action->'reparent'->'table') ? x);
    if cardinality(miss) > 0 then
      raise exception 'the table gives no parent for % member(s) the selector picks: %', cardinality(miss), array_to_string(miss[1:5], ', ') using errcode = 'UL422'; end if;
  end if;
  dcode := p_dim;
  if p_action ? 'lookup' then
    miss := array(select x from unnest(codes) x where not (p_action->'lookup'->'table') ? x);
    if cardinality(miss) > 0 then
      raise exception 'the table gives no value for % member(s) the selector picks: %', cardinality(miss), array_to_string(miss[1:5], ', ') using errcode = 'UL422'; end if;
  end if;
  select coalesce(max(op_no), 0) + 1 into n from ul.change_op where tenant_id = ul.t() and change_set_id = p_cs;
  insert into ul.change_op values (ul.t(), p_cs, n, v_dim, p_selector, p_action, cardinality(codes),
    sha256(convert_to(array_to_string(codes, chr(31)), 'utf8')), codes, coalesce(p_author, c.created_by),
    coalesce((select kind from ul.principal where tenant_id = ul.t() and principal_id = coalesce(p_author, c.created_by)), 'person'), p_evidence,
    coalesce(nullif(current_setting('ul.tx', true), '')::bigint, c.created_tx));
  if p_action ? 'insert_level' or p_action ? 'remove_level' then
    -- decision 216: a level inserted (a new member under a parent, the selected members moved under it) or removed
    -- (each selected member's children moved to its parent, and the member itself out of the tree and retired)
    v_lt := ul.lt(c.application_id, tree);
    if v_lt is null then raise exception 'no tree %', tree using errcode = 'UL422'; end if;
    if p_action ? 'insert_level' then
      if exists (select 1 from ul.member where tenant_id = ul.t() and dim_id = v_dim and code = p_action->'insert_level'->>'code') then
        raise exception '% is already a member of %', p_action->'insert_level'->>'code', p_dim using errcode = 'UL422'; end if;
      perform ul.ci_stage(p_cs, 'member', 'add', jsonb_build_object('dim', p_dim, 'code', p_action->'insert_level'->>'code'), '{"state": "active"}', 'insert a level', p_author, p_evidence);
      perform ul.ci_stage(p_cs, 'link', 'add', jsonb_build_object('type', tree, 'from', p_action->'insert_level'->>'code', 'to', p_action->'insert_level'->>'parent'),
                          '{}', 'insert a level', p_author, p_evidence);
      items := 2;
      foreach m in array codes loop
        select l.link_id into lk from ul.links_at(d) l where l.link_type_id = v_lt and l.from_member_id = (select member_id from ul.member where tenant_id = ul.t() and dim_id = v_dim and code = m) limit 1;
        if lk.link_id is not null then perform ul.cs_end(p_cs, lk.link_id); end if;
        perform ul.ci_stage(p_cs, 'link', 'add', jsonb_build_object('type', tree, 'from', m, 'to', p_action->'insert_level'->>'code'), '{}', 'insert a level', p_author, p_evidence);
        items := items + 1;
      end loop;
    else
      if exists (select 1 from unnest(codes) a join unnest(codes) b on a <> b
                 join ul.member ma on ma.tenant_id = ul.t() and ma.dim_id = v_dim and ma.code = a join ul.member mb on mb.tenant_id = ul.t() and mb.dim_id = v_dim and mb.code = b
                 join ul.links_at(d) l on l.link_type_id = v_lt and l.from_member_id = ma.member_id and l.to_member_id = mb.member_id) then
        raise exception 'a level is removed one at a time: the selector picks a member and its parent' using errcode = 'UL422'; end if;
      foreach m in array codes loop
        mid := (select member_id from ul.member where tenant_id = ul.t() and dim_id = v_dim and code = m);
        select l.link_id, l.to_member_id into lk from ul.links_at(d) l where l.link_type_id = v_lt and l.from_member_id = mid limit 1;
        if lk.link_id is null then raise exception '% is at the top of %: there is no level above it to take its children', m, tree using errcode = 'UL422'; end if;
        for ch in select l.from_member_id from ul.links_at(d) l where l.link_type_id = v_lt and l.to_member_id = mid loop
          perform ul.cs_move(p_cs, tree, ch.from_member_id, lk.to_member_id); items := items + 1;
        end loop;
        perform ul.cs_end(p_cs, lk.link_id);
        perform ul.ci_stage(p_cs, 'member_state', 'set', jsonb_build_object('dim', p_dim, 'code', m), '{"state": "retired"}', 'remove a level', p_author, p_evidence);
        items := items + 1;
      end loop;
    end if;
  elsif p_action ? 'reparent' then
    -- decision 216: reparent by a table of member code to parent code; a member already under its parent is left alone
    v_lt := ul.lt(c.application_id, tree);
    if v_lt is null then raise exception 'a reparent names its tree' using errcode = 'UL422'; end if;
    foreach m in array codes loop
      mid := (select member_id from ul.member where tenant_id = ul.t() and dim_id = v_dim and code = m);
      par := (select member_id from ul.member where tenant_id = ul.t() and dim_id = v_dim and code = p_action->'reparent'->'table'->>m);
      if par is null then raise exception 'no parent % in % for %', p_action->'reparent'->'table'->>m, p_dim, m using errcode = 'UL422'; end if;
      continue when exists (select 1 from ul.links_at(d) l where l.link_type_id = v_lt and l.from_member_id = mid and l.to_member_id = par);
      perform ul.cs_move(p_cs, tree, mid, par); items := items + 1;
    end loop;
  elsif p_action ? 'add_like' then
    -- decision 216: add like: a new member copied from the one member the selector picks, with its typed properties (not
    -- labels or unique ones, which are its own) and its place in every tree of the dimension on the set's date
    if cardinality(codes) <> 1 then
      raise exception 'add like copies one member: the selector picks %', cardinality(codes) using errcode = 'UL422'; end if;
    if exists (select 1 from ul.member where tenant_id = ul.t() and dim_id = v_dim and code = p_action->'add_like'->>'code') then
      raise exception '% is already a member of %', p_action->'add_like'->>'code', p_dim using errcode = 'UL422'; end if;
    mid := (select member_id from ul.member where tenant_id = ul.t() and dim_id = v_dim and code = codes[1]);
    perform ul.ci_stage(p_cs, 'member', 'add', jsonb_build_object('dim', p_dim, 'code', p_action->'add_like'->>'code'), '{"state": "active"}',
                        'add like ' || codes[1], p_author, p_evidence);
    items := 1;
    for tl in select t.code tcode, ul.member_code(l.to_member_id) par_code from ul.links_at(d) l
              join ul.link_type t on t.tenant_id = ul.t() and t.link_type_id = l.link_type_id
              where l.from_member_id = mid and t.semantic = 'hierarchy' and t.from_dim_id = v_dim order by t.code loop
      perform ul.ci_stage(p_cs, 'link', 'add', jsonb_build_object('type', tl.tcode, 'from', p_action->'add_like'->>'code', 'to', tl.par_code), '{}',
                          'add like ' || codes[1], p_author, p_evidence);
      items := items + 1;
    end loop;
    perform set_config('ul.change_op', n::text, true);
    for tl in select a.code acode, ma.value from ul.member_attr ma join ul.attr_definition a on a.tenant_id = ma.tenant_id and a.attr_id = ma.attr_id
              where ma.tenant_id = ul.t() and ma.member_id = mid and ma.tx_to is null and ma.model_id is null and ma.valid @> d and ma.origin = 'typed'
                and a.role is distinct from 'label' and not coalesce((a.checks->>'unique')::bool, false) order by a.code loop
      perform ul.ci_stage(p_cs, 'attribute', 'set', jsonb_build_object('dim', p_dim, 'code', p_action->'add_like'->>'code', 'attr', tl.acode),
                          jsonb_build_object('value', tl.value), null, p_author, p_evidence);
      items := items + 1;
    end loop;
    perform set_config('ul.change_op', '', true);
  elsif p_action ? 'rename' then
    -- decision 216: rename by pattern: a label set's value rewritten by a regular expression (the code never changes, 184)
    if (select role from ul.attr_definition where tenant_id = ul.t() and dim_id = v_dim and code = p_action->'rename'->>'attr') is distinct from 'label' then
      raise exception 'a rename rewrites a label set; % is not one (a code never changes, decision 184)', p_action->'rename'->>'attr' using errcode = 'UL422'; end if;
    perform set_config('ul.change_op', n::text, true);
    foreach m in array codes loop
      cur := ul.member_label((select member_id from ul.member where tenant_id = ul.t() and dim_id = v_dim and code = m), p_action->'rename'->>'attr', d);
      nv := regexp_replace(cur, p_action->'rename'->>'pattern', coalesce(p_action->'rename'->>'replace', ''), coalesce(p_action->'rename'->>'flags', ''));
      continue when cur is null or nv = cur;
      perform ul.ci_stage(p_cs, 'attribute', 'set', jsonb_build_object('dim', p_dim, 'code', m, 'attr', p_action->'rename'->>'attr'),
                          jsonb_build_object('value', nv), null, p_author, p_evidence);
      items := items + 1;
    end loop;
    perform set_config('ul.change_op', '', true);
  elsif p_action ? 'retire' then
    foreach m in array codes loop
      perform ul.ci_stage(p_cs, 'member_state', 'set', jsonb_build_object('dim', p_dim, 'code', m), '{"state": "retired"}', null, p_author, p_evidence);
      items := items + 1;
    end loop;
  elsif p_action ? 'copy' or p_action ? 'lookup' then
    perform set_config('ul.change_op', n::text, true);
    foreach m in array codes loop
      if p_action ? 'copy' then
        select ma.value into v from ul.member_attr ma join ul.attr_definition a on a.tenant_id = ma.tenant_id and a.attr_id = ma.attr_id
        where ma.tenant_id = ul.t() and a.dim_id = v_dim and a.code = p_action->'copy'->>'from'
          and ma.member_id = (select member_id from ul.member where tenant_id = ul.t() and dim_id = v_dim and code = m)
          and ma.tx_to is null and ma.model_id is null and ma.valid @> d;
        continue when v is null;                     -- nothing to copy: the target is left as it is
      else
        v := p_action->'lookup'->'table'->m;
      end if;
      perform ul.ci_stage(p_cs, 'attribute', 'set', jsonb_build_object('dim', p_dim, 'code', m, 'attr', coalesce(p_action->'copy'->>'to', p_action->'lookup'->>'attr')),
                          jsonb_build_object('value', v), null, p_author, p_evidence);
      items := items + 1;
    end loop;
    perform set_config('ul.change_op', '', true);
  elsif p_action ? 'move_under' then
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
