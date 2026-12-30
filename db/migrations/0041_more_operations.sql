-- Master data step MD1, decisions 215 and 216: more operations. ul.cs_stage_op copies an attribute from another, sets one
-- from a lookup table keyed by member code (refusing a table that leaves out a selected member), retires members, and
-- inserts or removes a level of a tree.
set search_path = ul, public;
set check_function_bodies = off;   -- functions refer to each other; pg_dump loads them the same way
CREATE OR REPLACE FUNCTION ul.cs_stage_op(p_cs uuid, p_dim text, p_selector text, p_action jsonb, p_author uuid, p_evidence jsonb DEFAULT NULL::jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
AS $function$
declare c ul.change_set := ul.cs_draft(p_cs); d date; codes text[]; n int; k int; m text; v_dim int; items int := 0; tree text; par int;
        v_lt int; mid int; lk record; ch record; v jsonb; dcode text; miss text[];
begin
  d := coalesce(c.effective, current_date);
  select dim_id into v_dim from ul.dim where tenant_id = ul.t() and application_id = c.application_id and code = p_dim;
  if v_dim is null then raise exception 'no dimension %', p_dim using errcode = 'UL422'; end if;
  tree := coalesce(p_action->'move_under'->>'tree', p_action->>'tree');
  codes := array(select s.member from ul.member_select(c.application_id, p_dim, p_selector, d, tree) s order by 1);
  if cardinality(codes) = 0 then raise exception 'selector "%" picks no member of % on %', p_selector, p_dim, d using errcode = 'UL422'; end if;
  if not (p_action ? 'set' or p_action ? 'clear' or p_action ? 'move_under' or p_action ? 'copy' or p_action ? 'lookup' or p_action ? 'retire'
          or p_action ? 'insert_level' or p_action ? 'remove_level') then
    raise exception 'an operation sets an attribute, clears one to inherited, copies one, sets one from a table, retires members, moves members under a parent, or inserts or removes a level' using errcode = 'UL422'; end if;
  tree := coalesce(tree, p_action->'insert_level'->>'tree', p_action->'remove_level'->>'tree');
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
