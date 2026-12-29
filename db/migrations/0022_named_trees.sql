-- Decision 177 (DH0): a dimension's tree is named (by the grid, or by the model's dimension), never picked by how
-- many links it has; two or more trees and none named is refused (UL422): ul.named_tree, used by ul.grid_tree,
-- ledger.grid_view and ledger.members. A tenant built before this names its models' trees with the default pack's
-- model_trees (no data is written here). From a fresh build's definitions (db/tools/migration_draft.py), checked by
-- scripts/check_migrations.sh.
-- Draft written by db/tools/migration_draft.py. Read it before committing it.
set search_path = ul, public;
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
                || case when p_view ? 'from' then jsonb_build_object('from', p_view->'from') else '{}' end
                || case when p_view ? 'to' then jsonb_build_object('to', p_view->'to') else '{}' end;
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

CREATE OR REPLACE FUNCTION ledger.members(p_dim text, p_parent text DEFAULT NULL::text, p_search text DEFAULT NULL::text, p_hierarchy text DEFAULT NULL::text)
 RETURNS TABLE(code text, parent text, has_children boolean, ord integer)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'ul', 'pg_temp'
AS $function$
#variable_conflict use_column
declare b ul.login_binding := ul.bind_login(); v_dim int; v_sens text; v_lt int;
begin
  select d.dim_id, d.sensitivity into v_dim, v_sens from ul.dim d where d.tenant_id = b.tenant_id and d.application_id = b.application_id and d.code = p_dim;
  if v_dim is null then raise exception 'no dimension %', p_dim; end if;
  if not ul.cleared(v_sens) then raise exception 'dimension % is % data; this caller may not list its members', p_dim, v_sens; end if;
  v_lt := ul.named_tree(b.application_id, v_dim, null, p_hierarchy);   -- decision 177
  return query
  with e as (select l.from_member_id child, l.to_member_id par, l.sort from ul.link l
             where l.tenant_id = b.tenant_id and l.link_type_id = v_lt and l.tx_to is null and l.change_set_id is null and l.valid @> current_date),
  m as (select mm.member_id, mm.code, (select ul.member_code(e.par) from e where e.child = mm.member_id limit 1) par,
               coalesce((select e.sort from e where e.child = mm.member_id limit 1), 0) srt,
               exists (select 1 from e where e.par = mm.member_id) kids
        from ul.member mm where mm.tenant_id = b.tenant_id and mm.dim_id = v_dim)
  select m.code, m.par, m.kids, (row_number() over (order by m.srt, m.code))::int from m
  where case when p_search is not null then position(lower(p_search) in lower(m.code)) > 0
             when p_parent is not null then m.par = p_parent else m.par is null end
  order by m.srt, m.code limit 500;
end $function$;

CREATE OR REPLACE FUNCTION ul.grid_tree(p_app integer, p_dim text, p_spec jsonb, p_expanded jsonb, p_date date, p_tx bigint)
 RETURNS TABLE(code text, ord integer, depth integer, is_leaf boolean, has_children boolean, expanded boolean, parent text, leaves text[])
 LANGUAGE plpgsql
AS $function$
declare v_dim int; v_lt int; s text; fn text; arg text; v_top text[]; v_exp text; v_lv int := 0; m text[];
begin
  select d.dim_id into v_dim from ul.dim d where d.tenant_id = ul.t() and d.application_id = p_app and d.code = p_dim;
  if v_dim is null then raise exception 'no dimension %', p_dim; end if;
  -- decision 177: the named tree. Members read one by one that are leaves in every tree need none, so a dimension with
  -- two trees and none named is refused only when the read goes through a tree (a set below a member, or a parent)
  begin
    v_lt := ul.named_tree(p_app, v_dim, p_spec->>'model', p_spec->>'hierarchy');
  exception when sqlstate 'UL422' then
    if p_spec->>'hierarchy' is not null then raise; end if;
    if not (jsonb_typeof(p_spec->'set') = 'array' or coalesce(p_spec->>'set', '') ~ '^\s*(member\s*\(\s*[^)]+?\s*\)|[^()\s]+)\s*$')
       or exists (select 1 from ul.member mm join ul.link l on l.tenant_id = mm.tenant_id and l.to_member_id = mm.member_id
                  join ul.link_type lt on lt.tenant_id = l.tenant_id and lt.link_type_id = l.link_type_id and lt.semantic = 'hierarchy'
                  where mm.tenant_id = ul.t() and mm.dim_id = v_dim and l.tx_to is null and l.change_set_id is null
                    and mm.code in (select jsonb_array_elements_text(case when jsonb_typeof(p_spec->'set') = 'array' then p_spec->'set'
                                    else jsonb_build_array(regexp_replace(p_spec->>'set', '^\s*(member\s*\(\s*)?([^()\s]+?)\s*\)?\s*$', '\2')) end))) then
      raise; end if;
    v_lt := null;
  end;
  create temp table if not exists _gt_edge (child int, parent int, sort int) on commit drop;
  truncate _gt_edge;
  if v_lt is not null then
    insert into _gt_edge select l.from_member_id, l.to_member_id, coalesce(k.sort, 0) from ul.links_at(p_date, p_tx) l
      left join ul.link k on k.tenant_id = ul.t() and k.link_id = l.link_id where l.link_type_id = v_lt;
  end if;
  if jsonb_typeof(p_spec->'set') = 'array' then
    v_top := array(select jsonb_array_elements_text(p_spec->'set')); fn := 'list';
  else
    s := coalesce(p_spec->>'set', '');
    m := regexp_match(s, '^\s*(member|children|descendants|idescendants|leaves)\s*\(\s*([^)]+?)\s*\)\s*$', 'i');
    if m is not null then fn := lower(m[1]); arg := m[2];
    elsif s ~ '^\s*[^()\s]+\s*$' then fn := 'member'; arg := trim(s);
    else raise exception 'member set "%" of dimension %: write a code, member(X), children(X), descendants(X), idescendants(X) or leaves(X)', s, p_dim; end if;
    if not exists (select 1 from ul.member mm where mm.tenant_id = ul.t() and mm.dim_id = v_dim and mm.code = arg) then
      raise exception 'member set "%": % is not a member of %', s, arg, p_dim; end if;
    v_top := case fn when 'member' then array[arg] when 'idescendants' then array[arg]
      when 'children' then array(select mc.code from _gt_edge e join ul.member mc on mc.tenant_id = ul.t() and mc.member_id = e.child
                                 join ul.member mp on mp.tenant_id = ul.t() and mp.member_id = e.parent where mp.code = arg and mp.dim_id = v_dim order by e.sort, mc.code)
      when 'descendants' then array(select mc.code from _gt_edge e join ul.member mc on mc.tenant_id = ul.t() and mc.member_id = e.child
                                 join ul.member mp on mp.tenant_id = ul.t() and mp.member_id = e.parent where mp.code = arg and mp.dim_id = v_dim order by e.sort, mc.code)
      else null end;
  end if;
  if fn = 'list' and exists (select 1 from unnest(v_top) t where not exists (select 1 from ul.member mm where mm.tenant_id = ul.t() and mm.dim_id = v_dim and mm.code = t)) then
    raise exception 'member set of %: % is not a member', p_dim, (select t from unnest(v_top) t where not exists (select 1 from ul.member mm where mm.tenant_id = ul.t() and mm.dim_id = v_dim and mm.code = t) limit 1); end if;
  v_exp := coalesce(p_spec->>'expand', case when fn in ('descendants', 'idescendants') then 'all' else 'collapsed' end);
  if v_exp ~ '^\d+$' then v_lv := v_exp::int; v_exp := 'levels'; end if;
  if v_exp not in ('all', 'collapsed', 'levels') then raise exception 'expand is "all", "collapsed" or a number of levels'; end if;
  if fn = 'leaves' then
    return query
    with recursive dn(id, path) as (
      select mm.member_id, array[]::text[] from ul.member mm where mm.tenant_id = ul.t() and mm.dim_id = v_dim and mm.code = arg
      union all
      select e.child, dn.path || (lpad((e.sort + 40000)::text, 6, '0') || ul.member_code(e.child)) from dn join _gt_edge e on e.parent = dn.id)
    select ul.member_code(dn.id), (row_number() over (order by dn.path))::int, 0, true, false, false, null::text, array[ul.member_code(dn.id)]
    from dn where not exists (select 1 from _gt_edge e where e.parent = dn.id) and cardinality(dn.path) > 0;
    return;
  end if;
  return query
  with recursive top as (select t.c, t.o from unnest(v_top) with ordinality t(c, o)),
  w(id, path, depth, par) as (
    select mm.member_id, array[lpad(top.o::text, 6, '0')], 0, null::text from top join ul.member mm on mm.tenant_id = ul.t() and mm.dim_id = v_dim and mm.code = top.c
    union all
    select e.child, w.path || (lpad((e.sort + 40000)::text, 6, '0') || ul.member_code(e.child)), w.depth + 1, ul.member_code(w.id)
    from w join _gt_edge e on e.parent = w.id
    where w.depth < 64 and (v_exp = 'all' or (v_exp = 'levels' and w.depth < v_lv) or coalesce(p_expanded, '[]') ? ul.member_code(w.id))),
  lf as (select c.ancestor_id, array_agg(ul.member_code(c.descendant_id) order by ul.member_code(c.descendant_id)) l
         from ul.closure(coalesce(v_lt, -1), p_date, p_tx) c where not exists (select 1 from _gt_edge e where e.parent = c.descendant_id)
         group by c.ancestor_id)
  select ul.member_code(w.id), (row_number() over (order by w.path))::int, w.depth,
         not exists (select 1 from _gt_edge e where e.parent = w.id),
         exists (select 1 from _gt_edge e where e.parent = w.id),
         exists (select 1 from _gt_edge e where e.parent = w.id) and (v_exp = 'all' or (v_exp = 'levels' and w.depth < v_lv) or coalesce(p_expanded, '[]') ? ul.member_code(w.id)),
         w.par,
         coalesce((select lf.l from lf where lf.ancestor_id = w.id), array[ul.member_code(w.id)])
  from w;
end $function$;

CREATE OR REPLACE FUNCTION ul.named_tree(p_app integer, p_dim integer, p_model text, p_name text)
 RETURNS integer
 LANGUAGE plpgsql
 STABLE
AS $function$
declare v int; n int; names text;
begin
  if p_name is not null then
    select lt.link_type_id into v from ul.link_type lt where lt.tenant_id = ul.t() and lt.semantic = 'hierarchy' and lt.from_dim_id = p_dim
      and lt.to_dim_id = p_dim and (lt.application_id is null or lt.application_id = p_app) and lt.code = p_name;
    if v is null then raise exception 'dimension % has no hierarchy %', (select code from ul.dim where tenant_id = ul.t() and dim_id = p_dim), p_name
      using errcode = 'UL422'; end if;
    return v;
  end if;
  if p_model is not null then
    select x.link_type_id into v from ul.model_dimension x join ul.model m on m.tenant_id = x.tenant_id and m.model_id = x.model_id
    where x.tenant_id = ul.t() and m.application_id = p_app and m.code = p_model and x.dim_id = p_dim and x.tx_to is null
      and x.valid @> current_date and x.link_type_id is not null;
    if v is not null then return v; end if;
  end if;
  select min(lt.link_type_id), count(*), string_agg(lt.code, ', ' order by lt.code) into v, n, names from ul.link_type lt
  where lt.tenant_id = ul.t() and lt.semantic = 'hierarchy' and lt.from_dim_id = p_dim and lt.to_dim_id = p_dim
    and (lt.application_id is null or lt.application_id = p_app);
  if n > 1 then
    raise exception 'dimension % has % trees (%): name one in the grid, or on the model''s dimension',
      (select code from ul.dim where tenant_id = ul.t() and dim_id = p_dim), n, names using errcode = 'UL422'; end if;
  return v;
end $function$;

revoke all on function ul.named_tree(p_app integer, p_dim integer, p_model text, p_name text) from public;

grant execute on function ul.named_tree(p_app integer, p_dim integer, p_model text, p_name text) to public;

grant execute on function ul.named_tree(p_app integer, p_dim integer, p_model text, p_name text) to app;

grant execute on function ul.named_tree(p_app integer, p_dim integer, p_model text, p_name text) to ledger_owner;
