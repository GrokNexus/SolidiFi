-- Master data step MD1, decision 216: copy a subtree to another tree (ul.cs_stage_op's copy_subtree).
set search_path = ul, public;
set check_function_bodies = off;   -- functions refer to each other; pg_dump loads them the same way
CREATE OR REPLACE FUNCTION ul.cs_stage_op(p_cs uuid, p_dim text, p_selector text, p_action jsonb, p_author uuid, p_evidence jsonb DEFAULT NULL::jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
AS $function$
declare c ul.change_set := ul.cs_draft(p_cs); d date; codes text[]; n int; k int; m text; v_dim int; items int := 0; tree text; par int;
        v_lt int; mid int; lk record; ch record; v jsonb; dcode text; miss text[]; tl record; cur text; nv text; pasted text[]; w jsonb;
        done_ text[] := '{}'; picked text[];
begin
  d := coalesce(c.effective, current_date);
  select dim_id into v_dim from ul.dim where tenant_id = ul.t() and application_id = c.application_id and code = p_dim;
  if v_dim is null then raise exception 'no dimension %', p_dim using errcode = 'UL422'; end if;
  tree := coalesce(p_action->'move_under'->>'tree', p_action->>'tree');
  -- a pasted list (or the clipboard): "list:" and codes or labels separated by new lines, commas, semicolons or tabs.
  -- Every entry must name a member on the set's date (the ones that do not are refused, named); it is kept as the
  -- selector code in (...), so the apply's second run of the selector checks it the same way.
  if p_selector ~* '^\s*list\s*:' then
    pasted := array(select distinct btrim(x) from regexp_split_to_table(regexp_replace(p_selector, '^\s*list\s*:', '', 'i'), '[\n\r\t,;]+') x
                    where btrim(x) <> '');
    miss := array(select x from unnest(pasted) x where ul.member_by_name(v_dim, x, d) is null order by 1);
    if cardinality(miss) > 0 then
      raise exception 'the pasted list names % entr(ies) that are not members of % on %: %', cardinality(miss), p_dim, d, array_to_string(miss[1:10], ', ')
        using errcode = 'UL422'; end if;
    p_selector := 'code in (' || (select string_agg('"' || ul.member_code(ul.member_by_name(v_dim, x, d)) || '"', ', ' order by x) from unnest(pasted) x) || ')';
  end if;
  codes := array(select s.member from ul.member_select(c.application_id, p_dim, p_selector, d, tree) s order by 1);
  if cardinality(codes) = 0 then raise exception 'selector "%" picks no member of % on %', p_selector, p_dim, d using errcode = 'UL422'; end if;
  if not (p_action ? 'set' or p_action ? 'clear' or p_action ? 'move_under' or p_action ? 'copy' or p_action ? 'lookup' or p_action ? 'retire'
          or p_action ? 'insert_level' or p_action ? 'remove_level' or p_action ? 'reparent' or p_action ? 'add_like' or p_action ? 'rename'
          or p_action ? 'formula' or p_action ? 'copy_subtree') then
    raise exception 'an operation sets an attribute, sets one by a formula, clears one to inherited, copies one, sets one from a table, renames by a pattern, retires members, adds one like another, moves or reparents members, or inserts or removes a level' using errcode = 'UL422'; end if;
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
  elsif p_action ? 'copy_subtree' then
    -- decision 216: copy a subtree to another tree of the dimension: each selected member is placed under the parent the
    -- action names (or at the top), and every member below it in the source tree under the same parent as there
    v_lt := ul.lt(c.application_id, p_action->'copy_subtree'->>'from_tree');
    if v_lt is null or ul.lt(c.application_id, p_action->'copy_subtree'->>'to_tree') is null then
      raise exception 'a copy names the tree it reads (from_tree) and the tree it writes (to_tree)' using errcode = 'UL422'; end if;
    foreach m in array codes loop
      mid := (select member_id from ul.member where tenant_id = ul.t() and dim_id = v_dim and code = m);
      if p_action->'copy_subtree'->>'parent' is not null then
        perform ul.ci_stage(p_cs, 'link', 'add', jsonb_build_object('type', p_action->'copy_subtree'->>'to_tree', 'from', m, 'to', p_action->'copy_subtree'->>'parent'),
                            '{}', 'copy of ' || m, p_author, p_evidence);
        items := items + 1;
      end if;
      for tl in select ul.member_code(l.from_member_id) ch_code, ul.member_code(l.to_member_id) par_code
                from ul.closure(v_lt, d) cl join ul.links_at(d) l on l.link_type_id = v_lt and l.from_member_id = cl.descendant_id
                where cl.ancestor_id = mid order by cl.depth, 1 loop
        perform ul.ci_stage(p_cs, 'link', 'add', jsonb_build_object('type', p_action->'copy_subtree'->>'to_tree', 'from', tl.ch_code, 'to', tl.par_code),
                            '{}', 'copy of ' || m, p_author, p_evidence);
        items := items + 1;
      end loop;
    end loop;
  elsif p_action ? 'formula' then
    -- decision 215: set by formula: {"attr", "case": [{"when": condition, "then": value}, ...], "else": value}. Each member
    -- takes the value of the first condition (a selector, 225) it meets; with no else, a member that meets none is left as it is
    perform set_config('ul.change_op', n::text, true);
    for w in select x from jsonb_array_elements(coalesce(p_action->'formula'->'case', '[]')) x loop
      picked := array(select s.member from ul.member_select(c.application_id, p_dim, w->>'when', d, tree) s
                      where s.member = any (codes) and s.member <> all (done_));
      foreach m in array picked loop
        perform ul.ci_stage(p_cs, 'attribute', 'set', jsonb_build_object('dim', p_dim, 'code', m, 'attr', p_action->'formula'->>'attr'),
                            jsonb_build_object('value', w->'then'), null, p_author, p_evidence);
        items := items + 1;
      end loop;
      done_ := done_ || picked;
    end loop;
    if p_action->'formula' ? 'else' then
      foreach m in array codes loop
        continue when m = any (done_);
        perform ul.ci_stage(p_cs, 'attribute', 'set', jsonb_build_object('dim', p_dim, 'code', m, 'attr', p_action->'formula'->>'attr'),
                            jsonb_build_object('value', p_action->'formula'->'else'), null, p_author, p_evidence);
        items := items + 1;
      end loop;
    end if;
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
