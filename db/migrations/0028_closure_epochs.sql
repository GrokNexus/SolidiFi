-- Decision 176 (dimensions step DH1): closures cached per structure epoch. ul_cache.hierarchy_closure now holds one
-- closure per edge set (by edge hash, its old valid and tx columns gone); ul_cache.structure_epoch says which edge set
-- a link type has on which dates as at which commits; ul.closure reads through ul.closure_epoch and builds on a miss;
-- link commits close later epochs (ul.structure_epoch_close). Decision 175's grid default is as_of again: the speed
-- gate (as_was at most 1.3x a one-date read) measured 1.35x to 1.63x (benchmarks/structure). Tables, index and grants
-- written by hand (row security and its policy come with the tenant table); functions and triggers from a fresh
-- build's definitions (db/tools/migration_draft.py), checked by scripts/check_migrations.sh. The caches start empty.
set search_path = ul, public;
truncate ul_cache.hierarchy_closure;
alter table ul_cache.hierarchy_closure drop column valid, drop column tx, add column edge_hash bytea not null,
  alter column weight type numeric;
drop index if exists ul_cache.hierarchy_closure_tenant_id_hierarchy_id_ancestor_id_idx;
create index hierarchy_closure_by_hash on ul_cache.hierarchy_closure (tenant_id, link_type_id, edge_hash);
create unlogged table ul_cache.structure_epoch (
  tenant_id uuid not null, link_type_id int not null, valid daterange not null, tx int8range not null, edge_hash bytea not null);
create index structure_epoch_lookup on ul_cache.structure_epoch (tenant_id, link_type_id);
grant select, insert, update, delete on ul_cache.structure_epoch to app;
grant select, insert, update on ul_cache.structure_epoch to ledger_owner;
grant insert on ul_cache.hierarchy_closure to ledger_owner;
set check_function_bodies = off;   -- functions refer to each other; pg_dump loads them the same way
CREATE OR REPLACE FUNCTION ledger.grid_view(p_grid text, p_view jsonb DEFAULT '{}'::jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'ul', 'pg_temp'
AS $function$
declare b ul.login_binding := ul.bind_login(); g jsonb; v_defv int; v_rows text[]; v_cols text[]; v_ctx text[]; v_all text[];
        spec jsonb := '{}'; ctxsel jsonb := '{}'; d text; e jsonb; v_date date; v_cut bigint; v_ledger bool; v_tree text[] := '{}';
        v_acc_tree bool := false; v_combo jsonb; v_calls jsonb := '[]'; c jsonb; pr jsonb; r record; v_hid jsonb; v_read text;
        v_page int := greatest(coalesce((p_view->>'page')::int, 1), 1); v_sz int; v_total int; v_lt int; v_tx bigint := 0;
        v_flt jsonb; v_rw text[]; v_cl text[]; v_cur text; v_sup text; out jsonb; v_hasvar bool;
        v_keys jsonb; v_vals text[]; v_ok bool; v_capped bool := false; v_pers text[]; ax text; v_dl text[];
        v_struct jsonb; v_sdate date; v_grp jsonb;
begin
  select body, version into g, v_defv from ul.definition where tenant_id = b.tenant_id and application_id = b.application_id and kind = 'grid' and code = p_grid
     and status = 'active' and tx_to is null;
  if g is null then raise exception 'no grid %', p_grid; end if;
  v_ledger := coalesce(g->>'source', 'ledger') = 'ledger';
  v_hasvar := g ? 'variance';
  -- the axes: the definition's, unless the view pivots them
  for e in select x from jsonb_array_elements(coalesce(g->'rows', '[]')) x union all
           select x from jsonb_array_elements(case jsonb_typeof(g->'columns') when 'array' then g->'columns' when 'string' then jsonb_build_array(g->'columns') else jsonb_build_array('Period') end) x
           union all select x from jsonb_array_elements(coalesce(g->'context', '[]')) x loop
    if jsonb_typeof(e) = 'object' then spec := spec || jsonb_build_object(e->>'dim', e); end if;
  end loop;
  v_rows := array(select case when jsonb_typeof(x) = 'object' then x->>'dim' else x #>> '{}' end from jsonb_array_elements(coalesce(p_view->'rows', g->'rows', '[]')) with ordinality t(x, o) order by o);
  v_cols := array(select case when jsonb_typeof(x) = 'object' then x->>'dim' else x #>> '{}' end
                  from jsonb_array_elements(case jsonb_typeof(coalesce(p_view->'columns', g->'columns')) when 'array' then coalesce(p_view->'columns', g->'columns')
                                            when 'string' then jsonb_build_array(g->'columns') else jsonb_build_array('Period') end) with ordinality t(x, o) order by o);
  v_all := ul.grid_dims(g) || array['Period', 'Scenario', 'Unit'];
  if exists (select 1 from unnest(v_rows || v_cols) x where x <> all (v_all)) then
    raise exception 'grid % may be pivoted only by its own dimensions (%)', p_grid, array_to_string(ul.grid_dims(g), ', '); end if;
  if exists (select 1 from unnest(v_rows) x where x = any (v_cols)) then raise exception 'a dimension is either a row or a column, not both'; end if;
  -- context: the definition's context dimensions not on an axis; the view picks the member
  v_ctx := array(select x->>'dim' from jsonb_array_elements(coalesce(g->'context', '[]')) x where x->>'dim' <> all (v_rows || v_cols));
  -- a dimension the view moved off the axes reads at the member it names, or at its set's first member
  v_ctx := v_ctx || array(select x from unnest(ul.grid_dims(g)) x where x <> all (v_rows || v_cols || v_ctx) and spec ? x and p_view->'context' ? x);
  select p.ends into v_date from ul.period p where p.tenant_id = b.tenant_id and p.grain = 'period' and p.label = coalesce(p_view->>'to', g->>'to', g->>'from');
  v_date := coalesce(v_date, current_date);
  if v_ledger then
    v_cut := coalesce((p_view->>'cut')::bigint, (select max(l.tx) from ul.commit_log l where l.tenant_id = b.tenant_id), 0);
  end if;
  v_flt := '{}';
  foreach d in array v_ctx loop
    declare v_sel text := coalesce(p_view->'context'->>d, spec->d->>'select'); v_lv text[];
    begin
      if v_sel is null then continue; end if;
      if d = 'Scenario' then
        if not (g->'scenarios') ? v_sel then raise exception 'scenario % is not in grid %', v_sel, p_grid; end if;
        v_flt := v_flt || jsonb_build_object('Scenario', jsonb_build_array(v_sel));
      else
        select t.leaves into v_lv from ul.grid_tree(b.application_id, d, jsonb_build_object('set', v_sel) || coalesce((spec->d) - 'set' - 'expand', '{}')
          || coalesce(jsonb_build_object('model', coalesce(g->>'model', g->'writable'->>'model')), '{}'), null, v_date, v_cut) t limit 1;
        v_flt := v_flt || jsonb_build_object(d, to_jsonb(v_lv));
      end if;
      ctxsel := ctxsel || jsonb_build_object(d, v_sel);
    end;
  end loop;
  -- the visible members of each axis dimension that has a set
  create temp table if not exists _gv_node (dim text, code text, ord int, depth int, is_leaf bool, has_children bool, expanded bool, parent text, leaves text[]) on commit drop;
  create temp table if not exists _gv_cell (rk jsonb, ck jsonb, v numeric, st jsonb, h bool) on commit drop;
  truncate _gv_node; truncate _gv_cell;
  foreach d in array v_rows || v_cols loop
    if d in ('Period', 'Scenario', 'Unit') or not spec ? d or not spec->d ? 'set' then continue; end if;
    insert into _gv_node select d, t.* from ul.grid_tree(b.application_id, d, spec->d || coalesce(jsonb_build_object('model', coalesce(g->>'model', g->'writable'->>'model')), '{}'),
                                                         p_view->'expanded'->d, v_date, v_cut) t;
    v_tree := v_tree || d;
  end loop;
  v_acc_tree := 'Account' = any (v_tree) and exists (select 1 from _gv_node n where n.dim = 'Account' and not n.is_leaf);
  if 'Account' = any (v_tree) then
    v_lt := ul.named_tree(b.application_id, (select dim_id from ul.dim where tenant_id = b.tenant_id and application_id = b.application_id and code = 'Account'),
                          coalesce(g->>'model', g->'writable'->>'model'), spec->'Account'->>'hierarchy');   -- decision 177
  end if;
  -- decision 156: every visible member's visible ancestors, each with the weight it adds into it (an account's sign in
  -- its parent; 1 for every other dimension), so the screen can show what a total will be before a save
  create temp table if not exists _gv_up (dim text, code text, up jsonb) on commit drop;
  truncate _gv_up;
  insert into _gv_up
  with recursive a(dim, code, anc) as (
    select n.dim, n.code, n.parent from _gv_node n where n.parent is not null
    union all
    select a.dim, a.code, n.parent from a join _gv_node n on n.dim = a.dim and n.code = a.anc where n.parent is not null)
  select a.dim, a.code, jsonb_object_agg(a.anc, 1)
  from a where exists (select 1 from _gv_node n where n.dim = a.dim and n.code = a.anc)
  group by a.dim, a.code;
  if v_lt is not null then
    -- a whole weight goes out as a whole number, any other as text: the page carries no float (decision 117)
    update _gv_up u set up = (select jsonb_object_agg(e.key, case when coalesce(w.weight, 1) = trunc(coalesce(w.weight, 1)) then to_jsonb(trunc(coalesce(w.weight, 1))::bigint)
                                                             else to_jsonb(w.weight::text) end) from jsonb_each(u.up) e
                              left join ul.member pa on pa.tenant_id = b.tenant_id and pa.code = e.key
                                and pa.dim_id = (select dd.dim_id from ul.dim dd where dd.tenant_id = b.tenant_id and dd.application_id = b.application_id and dd.role = 'account')
                              left join ul.member pd on pd.tenant_id = b.tenant_id and pd.code = u.code and pd.dim_id = pa.dim_id
                              left join ul.closure(v_lt, v_date, v_cut) w on w.ancestor_id = pa.member_id and w.descendant_id = pd.member_id)
     where u.dim = 'Account';
  end if;
  -- decision 175: one structure argument. "as_of" rolls every period up through
  -- the tree on one date (the span's end, or {"as_of": date}); "as_is" through today's; "as_was" through the tree in
  -- force at each period's end: the periods are read in groups that share a tree, each group's parents folded over the
  -- leaves they had then, and the groups summed. The rows shown are the tree on the display date either way. Not yet:
  -- a context parent and parent accounts still read the display date's tree, and as_of and as_is hand no history on
  -- by lineage.
  -- the default: as of the span's end, declared on the page. Decision 176's gate (as_was at most 1.3x a one-date read)
  -- measured 1.35x to 1.63x warm and 24x cold (benchmarks/structure, 2026-12-30), so a grid reads as booked only when
  -- asked; consolidation reads as booked
  v_struct := coalesce(p_view->'structure', g->'structure', '"as_of"'::jsonb);
  v_sdate := case when jsonb_typeof(v_struct) = 'object' then (v_struct->>'as_of')::date when v_struct #>> '{}' = 'as_is' then current_date else v_date end;
  if jsonb_typeof(v_struct) = 'object' and v_sdate is null or jsonb_typeof(v_struct) = 'string' and v_struct #>> '{}' not in ('as_was', 'as_of', 'as_is') then
    raise exception 'structure is "as_was", "as_of", "as_is" or {"as_of": date}' using errcode = 'UL422'; end if;
  create temp table if not exists _gv_lv (ends date, dim text, code text, leaves text[]) on commit drop;
  truncate _gv_lv;
  create temp table if not exists _gv_grp (i int, "from" text, "to" text, ends date) on commit drop;
  truncate _gv_grp;
  create temp table if not exists _gv_leaves0 (dim text, code text, leaves text[]) on commit drop;
  truncate _gv_leaves0;
  insert into _gv_leaves0 select n.dim, n.code, n.leaves from _gv_node n where not n.is_leaf;
  if v_struct #>> '{}' = 'as_was' and exists (select 1 from _gv_node n where not n.is_leaf and n.dim <> 'Account') then
    -- the periods are grouped by the edge set each tree has at their end (decision 176's epochs, one lookup each) and by
    -- the dates the dimension's members change state; each group's tree is then read once
    declare v_lts jsonb := '{}'; v_l int;
    begin
      foreach d in array v_tree loop
        continue when d = 'Account';
        begin
          v_l := ul.named_tree(b.application_id, (select dim_id from ul.dim where tenant_id = b.tenant_id and application_id = b.application_id and code = d),
                               coalesce(spec->d->>'model', g->>'model', g->'writable'->>'model'), spec->d->>'hierarchy');
        exception when sqlstate 'UL422' then v_l := null; end;
        if v_l is not null then v_lts := v_lts || jsonb_build_object(d, v_l); end if;
      end loop;
      insert into _gv_grp
      with per as (select p.label, p.ends from ul.period p join ul.application a on a.tenant_id = p.tenant_id and a.calendar_id = p.calendar_id
                   where a.tenant_id = b.tenant_id and a.application_id = b.application_id and p.grain = 'period'
                     and p.starts >= (select min(p0.starts) from ul.period p0 where p0.tenant_id = b.tenant_id and p0.grain = 'period' and p0.label = coalesce(p_view->>'from', g->>'from'))
                     and p.ends <= (select max(p1.ends) from ul.period p1 where p1.tenant_id = b.tenant_id and p1.grain = 'period' and p1.label = coalesce(p_view->>'to', g->>'to', p_view->>'from', g->>'from'))),
           sig as (select per.label, per.ends,
                          (select string_agg(x.key || ':' || coalesce(encode(ul.closure_epoch(x.value::int, per.ends, v_cut), 'hex'), per.ends::text), '|' order by x.key)
                           from jsonb_each_text(v_lts) x)
                          || ':' || (select count(*) from ul.member_state ms join ul.member mm on mm.tenant_id = ms.tenant_id and mm.member_id = ms.member_id
                                     join ul.dim dd on dd.tenant_id = mm.tenant_id and dd.dim_id = mm.dim_id and dd.application_id = b.application_id and dd.code = any (v_tree)
                                     where ms.tenant_id = b.tenant_id and ms.tx_to is null and lower(ms.valid) <= per.ends) s
                   from per),
           chg as (select sig.*, case when sig.s is distinct from lag(sig.s) over (order by sig.ends) then 1 else 0 end is_new from sig),
           run as (select chg.*, sum(chg.is_new) over (order by chg.ends) grp_no from chg)
      select run.grp_no, (array_agg(run.label order by run.ends))[1], (array_agg(run.label order by run.ends desc))[1], max(run.ends)
      from run group by run.grp_no;
    end;
    -- one tree read per group, at the group's last period's end
    if (select count(*) from _gv_grp) > 1 then
      for r in select x.ends from _gv_grp x loop
        foreach d in array v_tree loop
          continue when d = 'Account';
          insert into _gv_lv select r.ends, d, t.code, t.leaves
            from ul.grid_tree(b.application_id, d, spec->d || coalesce(jsonb_build_object('model', coalesce(g->>'model', g->'writable'->>'model')), '{}'),
                              p_view->'expanded'->d, r.ends, v_cut) t
            where exists (select 1 from _gv_node n where n.dim = d and n.code = t.code and not n.is_leaf);
        end loop;
      end loop;
    else
      truncate _gv_grp;   -- one tree over the whole span: read as the display date's
    end if;
  end if;
  if not exists (select 1 from _gv_grp) then
    insert into _gv_grp values (1, null, null, v_sdate);
    if v_sdate is distinct from v_date then
      foreach d in array v_tree loop
        continue when d = 'Account';
        insert into _gv_lv select v_sdate, d, t.code, t.leaves
          from ul.grid_tree(b.application_id, d, spec->d || coalesce(jsonb_build_object('model', coalesce(g->>'model', g->'writable'->>'model')), '{}'),
                            p_view->'expanded'->d, v_sdate, v_cut) t
          where exists (select 1 from _gv_node n where n.dim = d and n.code = t.code and not n.is_leaf);
      end loop;
    end if;
  end if;
  for v_grp in select to_jsonb(x) from _gv_grp x order by x.i loop
    if exists (select 1 from _gv_lv l where l.ends = (v_grp->>'ends')::date) then
      -- the parents as they stood on that date: a parent with no member under it then reads nothing
      update _gv_node n set leaves = coalesce((select l.leaves from _gv_lv l where l.ends = (v_grp->>'ends')::date and l.dim = n.dim and l.code = n.code), '{}')
        where not n.is_leaf and n.dim <> 'Account';
    end if;
    -- the reads: for every tree dimension (accounts aside) either its visible leaves, or one visible parent folded over its
    -- leaves; one ledger.pivot read per combination, every one at the same commit
    v_calls := '[{}]';
    foreach d in array v_tree loop
      continue when d = 'Account';
      select jsonb_agg(c0 || x) into v_calls from jsonb_array_elements(v_calls) c0 cross join lateral (
        select jsonb_build_object(d, jsonb_build_object('leaves', coalesce(to_jsonb(array_agg(n.code order by n.ord) filter (where n.is_leaf)), '[]'))) x from _gv_node n where n.dim = d
        union all
        select jsonb_build_object(d, jsonb_build_object('parent', n.code, 'leaves', to_jsonb(n.leaves))) from _gv_node n where n.dim = d and not n.is_leaf) z
        where jsonb_array_length(coalesce(z.x->d->'leaves', '[]')) > 0;
    end loop;
    for c in select x from jsonb_array_elements(coalesce(v_calls, '[]')) x loop
      declare f jsonb := v_flt; params jsonb; k text;
      begin
        v_rw := array(select x from unnest(v_rows) x where not (c ? x and c->x ? 'parent'));
        v_cl := array(select x from unnest(v_cols) x where not (c ? x and c->x ? 'parent'));
        for k in select jsonb_object_keys(c) loop f := f || jsonb_build_object(k, c->k->'leaves'); end loop;
        if 'Account' = any (v_tree) then
          f := f || jsonb_build_object('Account', (select to_jsonb(array_agg(distinct l)) from _gv_node n cross join unnest(n.leaves) l where n.dim = 'Account'));
        end if;
        if cardinality(v_cl) = 0 then v_cl := array['Scenario']; end if;
        params := jsonb_build_object('rows', to_jsonb(v_rw), 'columns', to_jsonb(v_cl), 'filters', f)
                  || case when v_ledger then jsonb_build_object('cut', v_cut) else '{}' end
                  || case when v_grp->>'from' is not null then jsonb_build_object('from', v_grp->'from', 'to', v_grp->'to')
                        else case when p_view ? 'from' then jsonb_build_object('from', p_view->'from') else '{}' end
                          || case when p_view ? 'to' then jsonb_build_object('to', p_view->'to') else '{}' end end;
        v_cur := null;
        loop
          for r in select * from ledger.pivot(p_grid, case when v_cur is null then params else jsonb_build_object('cursor', v_cur) end, '[]', 1, 1000) loop
            v_tx := greatest(v_tx, r.as_of_tx); v_hid := coalesce(v_hid, r.hidden_as_of); v_read := r.read_from; v_cur := r.next_cursor;
            insert into _gv_cell
            select r.row_key || coalesce((select jsonb_object_agg(k2, c->k2->>'parent') from jsonb_object_keys(c) k2 where c->k2 ? 'parent' and k2 = any (v_rows)), '{}'),
                   (coalesce((select jsonb_object_agg(v_cl[i], nullif(p, '')) from unnest(string_to_array(cc.key, ' | ')) with ordinality u(p, i) where cc.key <> 'variance'), '{}')
                      -- every column dimension folded to a parent: the read had Scenario as its column, which is not the grid's
                      - case when cardinality(array(select x from unnest(v_cols) x where not (c ? x and c->x ? 'parent'))) = 0 then 'Scenario' else '' end)
                     || coalesce((select jsonb_object_agg(k2, c->k2->>'parent') from jsonb_object_keys(c) k2 where c->k2 ? 'parent' and k2 = any (v_cols)), '{}'),
                   case when jsonb_typeof(cc.value) = 'number' then (cc.value #>> '{}')::numeric end,
                   -- a parent's cell is a total: it is entered by spreading to its children, never typed into
                   coalesce(r.cell_states->cc.key, '{}') || case when c <> '{}' and exists (select 1 from jsonb_object_keys(c) k2 where c->k2 ? 'parent') then
                     jsonb_build_object('via', 'rollup') || case when g ? 'writable' then jsonb_build_object('editable', false, 'why', 'not_at_write_grain') else '{}' end
                     else '{}' end,
                   r.hidden_detail
            from jsonb_each(r.cells) cc where cc.key <> 'variance';
            -- a variance grid: its four measures become columns of their own
            if v_hasvar and r.cells ? 'variance' then
              insert into _gv_cell select r.row_key, jsonb_build_object('Variance', vv.key), case when jsonb_typeof(vv.value) = 'number' then (vv.value #>> '{}')::numeric end,
                     jsonb_build_object('state', case when jsonb_typeof(vv.value) = 'number' then 'value' else 'missing' end, 'via', 'variance'), r.hidden_detail
              from jsonb_each(r.cells->'variance') vv;
            end if;
          end loop;
          exit when v_cur is null;
        end loop;
      end;
    end loop;
    -- decision 175: as_of and as_is hand a leaf that has left the tree its history's successors by lineage shares
    -- (ul.successors, followed to the end of the chain): each of its cells is split over all its successors by largest
    -- remainder, and each piece lands where its successor stands (its leaf row, or the visible parent over it). One
    -- dimension's lineage at a time; a predecessor still in the tree reads as itself.
    if v_struct #>> '{}' <> 'as_was' then
      perform ul.grid_view_lineage(p_grid, v_rows, v_cols, v_tree, v_calls, v_flt, v_sdate, v_cut, v_ledger, v_grp, p_view);
    end if;
  end loop;
  update _gv_node n set leaves = z.leaves from _gv_leaves0 z where z.dim = n.dim and z.code = n.code;
  -- as_was over more than one tree: the same cell read in several groups (periods folded) is their sum
  if (select count(*) from _gv_grp) > 1 then
    create temp table if not exists _gv_sum (rk jsonb, ck jsonb, v numeric, st jsonb, h bool) on commit drop;
    truncate _gv_sum;
    insert into _gv_sum select rk, ck, sum(v), (array_agg(st order by (v is null), st::text))[1]
                                 || case when count(v) > 0 then jsonb_build_object('state', 'value') else '{}' end, bool_or(h)
      from _gv_cell group by rk, ck;
    truncate _gv_cell; insert into _gv_cell select * from _gv_sum;
  end if;
  -- parent accounts: the weighted sum of their leaf accounts, per unit, in the same cell
  if v_acc_tree then
    insert into _gv_cell
    select case when 'Account' = any (v_rows) then x.rk || jsonb_build_object('Account', n.code) else x.rk end,
           case when 'Account' = any (v_cols) then x.ck || jsonb_build_object('Account', n.code) else x.ck end,
           case when bool_and(coalesce(ul.member_prop(m.member_id, 'default_rollup', v_date), 'sum') = 'sum') then ul.round_half_even(sum(x.v * w.weight), 0) end,
           jsonb_build_object('state', case when bool_and(coalesce(ul.member_prop(m.member_id, 'default_rollup', v_date), 'sum') = 'sum') and count(x.v) > 0 then 'value' else 'missing' end,
                              'via', 'rollup', 'hidden', bool_or(x.h))
             || case when g ? 'writable' then jsonb_build_object('editable', false, 'why', 'not_at_write_grain') else '{}' end
             || case when not bool_and(coalesce(ul.member_prop(m.member_id, 'default_rollup', v_date), 'sum') = 'sum') then jsonb_build_object('why', 'accounts_do_not_add') else '{}' end,
           bool_or(x.h)
    from _gv_node n
    join ul.member pm on pm.tenant_id = b.tenant_id and pm.code = n.code
    join ul.dim pd on pd.tenant_id = pm.tenant_id and pd.dim_id = pm.dim_id and pd.application_id = b.application_id and pd.role = 'account'
    join ul.closure(v_lt, v_date, v_cut) w on w.ancestor_id = pm.member_id
    join ul.member m on m.tenant_id = b.tenant_id and m.member_id = w.descendant_id
    join (select (case when 'Account' = any (v_rows) then c0.rk - 'Account' else c0.rk end) rk,
                 (case when 'Account' = any (v_cols) then c0.ck - 'Account' else c0.ck end) ck,
                 coalesce(c0.rk->>'Account', c0.ck->>'Account') acc, c0.v, c0.h
          from _gv_cell c0 where coalesce(c0.st->>'via', '') <> 'variance') x on x.acc = m.code
    where n.dim = 'Account' and not n.is_leaf and m.code = any (n.leaves)
    group by 1, 2;
  end if;
  -- rows and columns: tree members in tree order; others in code order (periods by date, scenarios as defined)
  v_sup := coalesce(p_view->>'suppress', g->>'suppress', case when g ? 'writable' then 'none' else 'empty' end);
  -- decision 155: a form shows the rows and columns a person could fill, not only those that hold numbers: every
  -- combination of the visible members of each axis dimension (tree members, the grid's periods, its scenarios) whose
  -- account is one the form takes (or a total over one), each row with the unit its first value will be booked in. Only when every axis dimension has such a list and the
  -- combinations stay within 5000 rows and 400 columns; past that the page says so (empty_rows "capped")
  create temp table if not exists _gv_extra (axis text, k jsonb) on commit drop;
  truncate _gv_extra;
  create temp table if not exists _gv_ok (dim text, code text) on commit drop;
  truncate _gv_ok;
  -- only where the cells' entity is one member (named in the context, or on an axis): elsewhere nobody can type
  if g ? 'writable' and v_sup = 'none'
     and ('Entity' = any (v_rows || v_cols) or jsonb_array_length(coalesce(v_flt->'Entity', '[]')) = 1) then
    select array_agg(p.label order by p.ends) into v_pers from ul.period p join ul.application a on a.tenant_id = p.tenant_id and a.calendar_id = p.calendar_id
     where a.tenant_id = b.tenant_id and a.application_id = b.application_id and p.grain = 'period'
       and p.starts >= (select min(p0.starts) from ul.period p0 where p0.tenant_id = b.tenant_id and p0.label = coalesce(p_view->>'from', g->>'from'))
       and p.ends <= (select max(p1.ends) from ul.period p1 where p1.tenant_id = b.tenant_id and p1.label = coalesce(p_view->>'to', g->>'to', p_view->>'from', g->>'from'));
    -- the members the links allow with the context's entity (decision 74, the same check as a save), per booked tree
    -- dimension: a cost centre of another entity is not a row this entity could fill
    if not 'Entity' = any (v_rows || v_cols) and cardinality(v_pers) > 0 then
      foreach d in array v_tree loop
        continue when d in ('Account', 'Entity');
        insert into _gv_ok select d, vm.member from ledger.valid_members(v_pers[1], jsonb_build_object('Entity', v_flt->'Entity'->>0), d) vm;
        insert into _gv_ok select d, '*' where not exists (select 1 from _gv_ok o where o.dim = d);   -- nothing allowed: no row
      end loop;
    end if;
    foreach ax in array array['r', 'c'] loop
      v_dl := case ax when 'r' then v_rows else v_cols end;
      continue when ax = 'c' and 'Unit' = any (v_cols);
      v_keys := '[{}]'; v_ok := not (ax = 'r' and 'Unit' = any (v_rows));
      foreach d in array v_dl loop
        exit when not v_ok;
        v_vals := case when d = any (v_tree) then array(select n.code from _gv_node n where n.dim = d order by n.ord)
                       when d = 'Period' then v_pers
                       when d = 'Scenario' then array(select jsonb_array_elements_text(coalesce(g->'scenarios', '[]'))) end;
        if coalesce(cardinality(v_vals), 0) = 0 then v_ok := false; exit; end if;
        select jsonb_agg(k0 || jsonb_build_object(d, x)) into v_keys from jsonb_array_elements(v_keys) k0 cross join unnest(v_vals) x;
        if jsonb_array_length(v_keys) > (case ax when 'r' then 5000 else 400 end) then v_ok := false; v_capped := true; end if;
      end loop;
      continue when not v_ok;
      insert into _gv_extra
      select ax, case when ax = 'r' then k0 || coalesce((select jsonb_build_object('Unit', u) from
                   ul.line_unit(ul.role_member(b.application_id, 'entity', coalesce(k0->>'Entity', ctxsel->>'Entity')),
                                -- a total over accounts is shown in the unit of the first account under it that the form takes
                                ul.role_member(b.application_id, 'account', coalesce(
                                  (select l from _gv_node n cross join unnest(n.leaves) with ordinality t(l, o) where n.dim = 'Account' and n.code = k0->>'Account'
                                     and (g->'writable'->'accounts') ? l order by o limit 1), k0->>'Account', ctxsel->>'Account'))) u where u is not null), '{}')
                  else k0 end
      from jsonb_array_elements(v_keys) k0
      where not exists (select 1 from _gv_cell z where (case when ax = 'r' then z.rk else z.ck end) - 'Unit' = k0 - 'Unit')
        -- an account the form takes, or a total over one: a row nobody can fill is not shown empty (it may hold detail
        -- the reader is not cleared for, decision 122)
        and (k0->>'Account' is null or exists (select 1 from _gv_node n where n.dim = 'Account' and n.code = k0->>'Account'
                                                 and n.leaves && array(select jsonb_array_elements_text(g->'writable'->'accounts'))))
        and not exists (select 1 from (select distinct o.dim from _gv_ok o) od where k0 ? od.dim and not exists (
              select 1 from _gv_node n where n.dim = od.dim and n.code = k0->>od.dim and n.leaves && array(select o.code from _gv_ok o where o.dim = od.dim)));
    end loop;
  end if;
  with keys as (select distinct rk from _gv_cell union select k from _gv_extra where axis = 'r'),
  ordd as (
    select k.rk, array(select coalesce((select lpad(n.ord::text, 8, '0') from _gv_node n where n.dim = dd and n.code = k.rk->>dd),
                                       case dd when 'Period' then (select to_char(p.ends, 'YYYYMMDD') || p.grain from ul.period p where p.tenant_id = b.tenant_id and p.label = k.rk->>dd limit 1)
                                               when 'Scenario' then lpad(coalesce((select o::text from jsonb_array_elements_text(g->'scenarios') with ordinality s(x, o) where x = k.rk->>dd), '99'), 8, '0') end,
                                       '~' || coalesce(k.rk->>dd, '')) from unnest(v_rows || array['Unit']) dd) o
    from keys k where v_sup <> 'empty' or exists (select 1 from _gv_cell z where z.rk = k.rk and z.v is not null)),
  cks as (select distinct ck from _gv_cell union select k from _gv_extra where axis = 'c'),
  ordc as (
    select k.ck, array(select coalesce((select lpad(n.ord::text, 8, '0') from _gv_node n where n.dim = dd and n.code = k.ck->>dd),
                                       case dd when 'Period' then (select to_char(p.ends, 'YYYYMMDD') || p.grain from ul.period p where p.tenant_id = b.tenant_id and p.label = k.ck->>dd limit 1)
                                               when 'Scenario' then lpad(coalesce((select o::text from jsonb_array_elements_text(g->'scenarios') with ordinality s(x, o) where x = k.ck->>dd), '99'), 8, '0') end,
                                       '~' || coalesce(k.ck->>dd, '')) from unnest(v_cols || array['Variance', 'Unit']) dd) o
    from cks k),
  rr as (select row_number() over (order by o, rk::text) i, rk from ordd),
  cc as (select row_number() over (order by o, ck::text) j, ck from ordc)
  select count(*)::int into v_total from rr;
  v_sz := least(greatest(coalesce((p_view->>'page_size')::int, (g->>'page_size')::int, 200), 1), 1000);
  with keys as (select distinct rk from _gv_cell union select k from _gv_extra where axis = 'r'),
  ordd as (
    select k.rk, array(select coalesce((select lpad(n.ord::text, 8, '0') from _gv_node n where n.dim = dd and n.code = k.rk->>dd),
                                       case dd when 'Period' then (select to_char(p.ends, 'YYYYMMDD') || p.grain from ul.period p where p.tenant_id = b.tenant_id and p.label = k.rk->>dd limit 1)
                                               when 'Scenario' then lpad(coalesce((select o::text from jsonb_array_elements_text(g->'scenarios') with ordinality s(x, o) where x = k.rk->>dd), '99'), 8, '0') end,
                                       '~' || coalesce(k.rk->>dd, '')) from unnest(v_rows || array['Unit']) dd) o
    from keys k where v_sup <> 'empty' or exists (select 1 from _gv_cell z where z.rk = k.rk and z.v is not null)),
  cks as (select distinct ck from _gv_cell union select k from _gv_extra where axis = 'c'),
  ordc as (
    select k.ck, array(select coalesce((select lpad(n.ord::text, 8, '0') from _gv_node n where n.dim = dd and n.code = k.ck->>dd),
                                       case dd when 'Period' then (select to_char(p.ends, 'YYYYMMDD') || p.grain from ul.period p where p.tenant_id = b.tenant_id and p.label = k.ck->>dd limit 1)
                                               when 'Scenario' then lpad(coalesce((select o::text from jsonb_array_elements_text(g->'scenarios') with ordinality s(x, o) where x = k.ck->>dd), '99'), 8, '0') end,
                                       '~' || coalesce(k.ck->>dd, '')) from unnest(v_cols || array['Variance', 'Unit']) dd) o
    from cks k),
  rr as (select row_number() over (order by o, rk::text) i, rk from ordd),
  pg as (select * from rr where i > (v_page - 1) * v_sz and i <= v_page * v_sz),
  cc as (select row_number() over (order by o, ck::text) j, ck from ordc),
  cell as (select pg.i, cc.j, z.v,
                  coalesce(z.st, case when not g ? 'writable' then null
                    -- decision 155: an empty cell of a form says whether it is open for input, as a cell that holds a number does
                    when exists (select 1 from _gv_node n where not n.is_leaf and ((n.dim = any (v_rows) and n.code = pg.rk->>n.dim) or (n.dim = any (v_cols) and n.code = cc.ck->>n.dim)))
                      then '{"state": "missing", "via": "rollup", "editable": false, "why": "not_at_write_grain"}'::jsonb
                    else ul.grid_cell_state(b.application_id, g, v_cols, v_flt, pg.rk, array_to_string(array(select coalesce(cc.ck->>dd, '') from unnest(v_cols) dd), ' | '),
                                            null, false, false) end) st
             from pg cross join cc left join lateral (select sum(z0.v) v, (array_agg(z0.st))[1] st from _gv_cell z0 where z0.rk = pg.rk and z0.ck = cc.ck) z on true)
  select jsonb_build_object(
    'grid', p_grid, 'version', v_defv, 'title', g->>'title', 'model', g->>'model', 'source', coalesce(g->>'source', 'ledger'),
    'as_of_tx', case when v_ledger then v_cut else nullif(v_tx, 0) end, 'hidden_as_of', v_hid, 'read_from', v_read,
    -- decision 175: the structure the totals were rolled up through, for the context bar's Structure date
    'structure', jsonb_build_object('basis', case when jsonb_typeof(v_struct) = 'object' then 'as_of' else v_struct #>> '{}' end,
                                    'date', case when v_struct #>> '{}' = 'as_was' then null else v_sdate end,
                                    'trees', (select count(*) from _gv_grp)),
    'writable', g ? 'writable', 'scenarios', coalesce(g->'scenarios', '[]'),
    'context', coalesce((select jsonb_agg(jsonb_build_object('dim', x, 'member', ctxsel->>x, 'set', spec->x->'set')) from unnest(v_ctx) x), '[]'),
    'axes', jsonb_build_object('rows', to_jsonb(v_rows), 'columns', to_jsonb(v_cols),
                               'movable', to_jsonb(array(select x from unnest(ul.grid_dims(g)) x where spec ? x or x = any (v_rows || v_cols)))),
    'page', v_page, 'page_size', v_sz, 'total_rows', v_total,
    'rows', coalesce((select jsonb_agg(jsonb_build_object('key', pg.rk,
               'nodes', coalesce((select jsonb_object_agg(n.dim, jsonb_build_object('depth', n.depth, 'leaf', n.is_leaf, 'children', n.has_children, 'expanded', n.expanded)
                                                         || coalesce((select jsonb_build_object('up', u.up) from _gv_up u where u.dim = n.dim and u.code = n.code), '{}'))
                                  from _gv_node n where n.dim = any (v_rows) and n.code = pg.rk->>n.dim), '{}')) order by pg.i) from pg), '[]'),
    'columns', coalesce((select jsonb_agg(jsonb_build_object('key', cc.ck,
               'nodes', coalesce((select jsonb_object_agg(n.dim, jsonb_build_object('depth', n.depth, 'leaf', n.is_leaf, 'children', n.has_children, 'expanded', n.expanded)
                                                         || coalesce((select jsonb_build_object('up', u.up) from _gv_up u where u.dim = n.dim and u.code = n.code), '{}'))
                                  from _gv_node n where n.dim = any (v_cols) and n.code = cc.ck->>n.dim), '{}')) order by cc.j) from cc), '[]'),
    'values', coalesce((select jsonb_agg(rw order by i) from (select i, jsonb_agg(case when v is not null then to_jsonb(v::text) else 'null'::jsonb end order by j) rw from cell group by i) q), '[]'),
    'states', coalesce((select jsonb_agg(rw order by i) from (select i, jsonb_agg(coalesce(st, jsonb_build_object('state', 'missing')) order by j) rw from cell group by i) q), '[]'),
    'units', coalesce((select jsonb_object_agg(u.code, jsonb_build_object('scale', u.scale, 'kind', u.kind)) from ul.unit u where u.tenant_id = b.tenant_id
                       and u.code in (select z.rk->>'Unit' from _gv_cell z union select z.ck->>'Unit' from _gv_cell z union select e.k->>'Unit' from _gv_extra e)), '{}'),
    'empty_rows', case when not g ? 'writable' or v_sup <> 'none' then 'not_shown' when v_capped then 'capped' else 'shown' end)
  into out
  from (select 1) one;
  return out;
end $function$;

CREATE OR REPLACE FUNCTION ul.closure(p_type integer, p_date date, p_tx bigint DEFAULT NULL::bigint, p_cs uuid DEFAULT NULL::uuid)
 RETURNS TABLE(descendant_id integer, ancestor_id integer, depth integer, weight numeric)
 LANGUAGE plpgsql
AS $function$
declare v_hash bytea;
begin
  if p_cs is not null or p_date is null then
    return query select * from ul.closure_walk(p_type, p_date, p_tx, p_cs); return;
  end if;
  v_hash := ul.closure_epoch(p_type, p_date, p_tx);
  if v_hash is null then
    return query select * from ul.closure_walk(p_type, p_date, p_tx); return;
  end if;
  return query select h.descendant_id, h.ancestor_id, h.depth::int, h.weight from ul_cache.hierarchy_closure h
    where h.tenant_id = ul.t() and h.link_type_id = p_type and h.edge_hash = v_hash;
end $function$;

CREATE OR REPLACE FUNCTION ul.closure_epoch(p_type integer, p_date date, p_tx bigint DEFAULT NULL::bigint)
 RETURNS bytea
 LANGUAGE plpgsql
AS $function$
declare v_t uuid := ul.t(); v_hash bytea; v_lo date; v_hi date; v_tlo bigint; v_thi bigint;
begin
  select e.edge_hash into v_hash from ul_cache.structure_epoch e
  where e.tenant_id = v_t and e.link_type_id = p_type and e.valid @> p_date
    and (case when p_tx is null then upper_inf(e.tx) else e.tx @> p_tx end)
  limit 1;
  -- a read in its own snapshot (repeatable read, decision 102) or a read-only transaction uses the cache and builds
  -- nothing, so that it writes nothing: the caller walks the tree instead
  if v_hash is null and (current_setting('transaction_isolation') <> 'read committed' or current_setting('transaction_read_only') = 'on') then
    return null;
  end if;
  if v_hash is null then
    select decode(md5(coalesce(string_agg(l.from_member_id || '>' || l.to_member_id || ':' || l.weight, ',' order by l.from_member_id, l.to_member_id, l.weight), '')), 'hex')
      into v_hash from ul.links_at(p_date, p_tx) l where l.link_type_id = p_type;
    -- the epoch: the dates around p_date where this type's links neither start nor end, and the commits around p_tx
    with vis as (select l.valid, l.tx_from, l.tx_to from ul.link l
                 where l.tenant_id = v_t and l.link_type_id = p_type and l.change_set_id is null
                   and ((p_tx is null and l.tx_to is null) or (p_tx is not null and l.tx @> p_tx))),
         b as (select lower(valid) d from vis where lower(valid) is not null union select upper(valid) from vis where upper(valid) is not null)
    select (select max(d) from b where d <= p_date), (select min(d) from b where d > p_date) into v_lo, v_hi;
    with b as (select l.tx_from x from ul.link l where l.tenant_id = v_t and l.link_type_id = p_type and l.change_set_id is null
               union select l.tx_to from ul.link l where l.tenant_id = v_t and l.link_type_id = p_type and l.change_set_id is null and l.tx_to is not null)
    select (select max(x) from b where p_tx is null or x <= p_tx), case when p_tx is not null then (select min(x) from b where x > p_tx) end into v_tlo, v_thi;
    -- one builder per edge set: a closure built twice would count every ancestor twice
    perform pg_advisory_xact_lock(hashtextextended(v_t::text || ':' || p_type || ':' || encode(v_hash, 'hex'), 176));
    if not exists (select 1 from ul_cache.structure_epoch e where e.tenant_id = v_t and e.link_type_id = p_type and e.edge_hash = v_hash) then
      insert into ul_cache.hierarchy_closure (tenant_id, link_type_id, edge_hash, descendant_id, ancestor_id, depth, weight)
      select v_t, p_type, v_hash, w.descendant_id, w.ancestor_id, w.depth, w.weight from ul.closure_walk(p_type, p_date, p_tx) w;
    end if;
    insert into ul_cache.structure_epoch (tenant_id, link_type_id, valid, tx, edge_hash)
    values (v_t, p_type, daterange(v_lo, v_hi), int8range(coalesce(v_tlo, 0), v_thi), v_hash);
  end if;
  return v_hash;
end $function$;

revoke all on function ul.closure_epoch(p_type integer, p_date date, p_tx bigint) from public;

grant execute on function ul.closure_epoch(p_type integer, p_date date, p_tx bigint) to public;

grant execute on function ul.closure_epoch(p_type integer, p_date date, p_tx bigint) to app;

grant execute on function ul.closure_epoch(p_type integer, p_date date, p_tx bigint) to ledger_owner;

CREATE OR REPLACE FUNCTION ul.closure_walk(p_type integer, p_date date, p_tx bigint DEFAULT NULL::bigint, p_cs uuid DEFAULT NULL::uuid)
 RETURNS TABLE(descendant_id integer, ancestor_id integer, depth integer, weight numeric)
 LANGUAGE sql
 STABLE
AS $function$
  with recursive lk as materialized (select from_member_id, to_member_id, weight from ul.links_at(p_date, p_tx, p_cs) where link_type_id = p_type),
  up as (
    select from_member_id d, to_member_id a, 1 as n, weight w from lk
    union all
    select up.d, lk.to_member_id, up.n + 1, up.w * lk.weight from up join lk on lk.from_member_id = up.a where up.n < 65)
  select d, a, n, case when n > 64 then ul.fail_numeric(format('link type %s: a hierarchy deeper than 64 levels or a cycle above member %s (decision 101)', p_type, d)) else w end
  from up $function$;

revoke all on function ul.closure_walk(p_type integer, p_date date, p_tx bigint, p_cs uuid) from public;

grant execute on function ul.closure_walk(p_type integer, p_date date, p_tx bigint, p_cs uuid) to public;

grant execute on function ul.closure_walk(p_type integer, p_date date, p_tx bigint, p_cs uuid) to app;

grant execute on function ul.closure_walk(p_type integer, p_date date, p_tx bigint, p_cs uuid) to ledger_owner;

CREATE OR REPLACE FUNCTION ul.structure_epoch_close()
 RETURNS trigger
 LANGUAGE plpgsql
AS $function$
declare v_cs uuid := nullif(current_setting('ul.cs_applying', true), '')::uuid;
begin
  update ul_cache.structure_epoch e set tx = int8range(lower(e.tx), greatest(lower(e.tx), x.t))
  from (select n.link_type_id,
               min(coalesce(case when tg_op = 'UPDATE' and v_cs is not null then
                              (select lower(s.valid) from ul.link s where s.tenant_id = n.tenant_id and s.change_set_id = v_cs
                                 and s.cs_op = 'end' and s.ends_link_id = n.link_id order by s.link_id desc limit 1) end,
                            lower(n.valid), '-infinity'::date)) lo,
               max(coalesce(n.tx_to, n.tx_from)) t
        from new_rows n where n.change_set_id is null
          and not (tg_op = 'INSERT' and v_cs is not null
                   and exists (select 1 from ul.link e join ul.link o on o.tenant_id = e.tenant_id and o.link_id = e.ends_link_id
                     where e.tenant_id = n.tenant_id and e.change_set_id = v_cs and e.cs_op = 'end'
                     and o.link_type_id = n.link_type_id and o.from_member_id is not distinct from n.from_member_id
                     and o.to_member_id is not distinct from n.to_member_id and o.qualifier_member_id is not distinct from n.qualifier_member_id
                     and o.weight = n.weight and o.valid @> n.valid))
        group by n.link_type_id) x
  where e.tenant_id = ul.t() and e.link_type_id = x.link_type_id and upper_inf(e.tx)
    and (upper(e.valid) is null or upper(e.valid) > x.lo);
  return null;
end $function$;

revoke all on function ul.structure_epoch_close() from public;

grant execute on function ul.structure_epoch_close() to public;

grant execute on function ul.structure_epoch_close() to app;

grant execute on function ul.structure_epoch_close() to ledger_owner;

CREATE TRIGGER link_epoch_close_ins AFTER INSERT ON ul.link REFERENCING NEW TABLE AS new_rows FOR EACH STATEMENT EXECUTE FUNCTION ul.structure_epoch_close();

CREATE TRIGGER link_epoch_close_upd AFTER UPDATE ON ul.link REFERENCING NEW TABLE AS new_rows FOR EACH STATEMENT EXECUTE FUNCTION ul.structure_epoch_close();



