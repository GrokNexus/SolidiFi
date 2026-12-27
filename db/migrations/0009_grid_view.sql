-- Decisions 147 to 149 (Pentatope's "1 and 2", 2026-12-26 16:59: build the configurable grid, server first): ledger.pivot
-- takes rows and columns from the read (a pivot at run time, the grid's own dimensions only) and axis entries written
-- as objects; ul.grid_dims, ul.grid_tree, ledger.grid_view (any grid: context, member sets, hierarchy rows that open
-- and close, totals read through ledger.pivot), ledger.grid_model, ledger.members and ledger.submit_grid (a save by
-- the values typed) are new. Drafted by db/tools/migration_draft.py from a database built at bde83f2 and a fresh
-- build, then read. Numbered 0009: 0008 is decision 134's (time totals), committed in the main channel and not
-- pushed yet; when it lands, this file is drafted again on top of it, because both replace ledger.pivot.
set search_path = ul, public;
set check_function_bodies = off;   -- functions refer to each other; pg_dump loads them the same way
CREATE OR REPLACE FUNCTION ledger.grid_model()
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'ul', 'pg_temp'
AS $function$
declare b ul.login_binding := ul.bind_login();
begin
  return jsonb_build_object(
    'application', (select code from ul.application where tenant_id = b.tenant_id and application_id = b.application_id),
    'dimensions', coalesce((select jsonb_agg(jsonb_build_object('code', d.code, 'role', d.role, 'sensitivity', d.sensitivity,
                    'hierarchies', coalesce((select jsonb_agg(lt.code order by lt.code) from ul.link_type lt where lt.tenant_id = d.tenant_id
                                              and lt.semantic = 'hierarchy' and lt.from_dim_id = d.dim_id and lt.to_dim_id = d.dim_id), '[]'))
                    order by d.code) from ul.dim d where d.tenant_id = b.tenant_id and d.application_id = b.application_id and ul.cleared(d.sensitivity)), '[]'),
    'scenarios', coalesce((select jsonb_agg(jsonb_build_object('code', s.code, 'class', s.scenario_class) order by s.scenario_id) from ul.scenario s
                           where s.tenant_id = b.tenant_id and s.application_id = b.application_id), '[]'),
    'periods', coalesce((select jsonb_agg(jsonb_build_object('label', p.label, 'grain', p.grain, 'starts', p.starts, 'ends', p.ends) order by p.ends, p.grain)
                         from ul.period p where p.tenant_id = b.tenant_id), '[]'),
    'units', coalesce((select jsonb_object_agg(u.code, jsonb_build_object('scale', u.scale, 'kind', u.kind)) from ul.unit u where u.tenant_id = b.tenant_id), '{}'),
    'grids', coalesce((select jsonb_agg(jsonb_build_object('code', x.code, 'title', coalesce(x.body->>'title', x.code), 'source', coalesce(x.body->>'source', 'ledger'),
                         'model', x.body->>'model', 'form', x.body ? 'writable', 'version', x.version) order by x.code)
                       from ul.definition x where x.tenant_id = b.tenant_id and x.application_id = b.application_id and x.kind = 'grid' and x.status = 'active' and x.tx_to is null), '[]'));
end $function$;

alter function ledger.grid_model() owner to ledger_owner;

revoke all on function ledger.grid_model() from public;

grant execute on function ledger.grid_model() to ledger_login;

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
        select t.leaves into v_lv from ul.grid_tree(b.application_id, d, jsonb_build_object('set', v_sel) || coalesce((spec->d) - 'set' - 'expand', '{}'), null, v_date, v_cut) t limit 1;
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
    insert into _gv_node select d, t.* from ul.grid_tree(b.application_id, d, spec->d, p_view->'expanded'->d, v_date, v_cut) t;
    v_tree := v_tree || d;
  end loop;
  v_acc_tree := 'Account' = any (v_tree) and exists (select 1 from _gv_node n where n.dim = 'Account' and not n.is_leaf);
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
    select lt.link_type_id into v_lt from ul.link_type lt join ul.dim dd on dd.tenant_id = lt.tenant_id and dd.dim_id = lt.from_dim_id
     where lt.tenant_id = b.tenant_id and lt.semantic = 'hierarchy' and lt.to_dim_id = lt.from_dim_id and dd.application_id = b.application_id and dd.code = 'Account'
       and (spec->'Account'->>'hierarchy' is null or lt.code = spec->'Account'->>'hierarchy')
     order by (select count(*) from ul.link l where l.tenant_id = lt.tenant_id and l.link_type_id = lt.link_type_id and l.tx_to is null) desc, lt.code limit 1;
    insert into _gv_cell
    select case when 'Account' = any (v_rows) then x.rk || jsonb_build_object('Account', n.code) else x.rk end,
           case when 'Account' = any (v_cols) then x.ck || jsonb_build_object('Account', n.code) else x.ck end,
           case when bool_and(coalesce(m.agg_op, 'sum') = 'sum') then ul.round_half_even(sum(x.v * w.weight), 0) end,
           jsonb_build_object('state', case when bool_and(coalesce(m.agg_op, 'sum') = 'sum') and count(x.v) > 0 then 'value' else 'missing' end,
                              'via', 'rollup', 'hidden', bool_or(x.h))
             || case when g ? 'writable' then jsonb_build_object('editable', false, 'why', 'not_at_write_grain') else '{}' end
             || case when not bool_and(coalesce(m.agg_op, 'sum') = 'sum') then jsonb_build_object('why', 'accounts_do_not_add') else '{}' end,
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
  v_sup := coalesce(p_view->>'suppress', g->>'suppress', 'empty');
  with keys as (select distinct rk from _gv_cell),
  ordd as (
    select k.rk, array(select coalesce((select lpad(n.ord::text, 8, '0') from _gv_node n where n.dim = dd and n.code = k.rk->>dd),
                                       case dd when 'Period' then (select to_char(p.ends, 'YYYYMMDD') || p.grain from ul.period p where p.tenant_id = b.tenant_id and p.label = k.rk->>dd limit 1)
                                               when 'Scenario' then lpad(coalesce((select o::text from jsonb_array_elements_text(g->'scenarios') with ordinality s(x, o) where x = k.rk->>dd), '99'), 8, '0') end,
                                       '~' || coalesce(k.rk->>dd, '')) from unnest(v_rows || array['Unit']) dd) o
    from keys k where v_sup <> 'empty' or exists (select 1 from _gv_cell z where z.rk = k.rk and z.v is not null)),
  cks as (select distinct ck from _gv_cell),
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
  with keys as (select distinct rk from _gv_cell),
  ordd as (
    select k.rk, array(select coalesce((select lpad(n.ord::text, 8, '0') from _gv_node n where n.dim = dd and n.code = k.rk->>dd),
                                       case dd when 'Period' then (select to_char(p.ends, 'YYYYMMDD') || p.grain from ul.period p where p.tenant_id = b.tenant_id and p.label = k.rk->>dd limit 1)
                                               when 'Scenario' then lpad(coalesce((select o::text from jsonb_array_elements_text(g->'scenarios') with ordinality s(x, o) where x = k.rk->>dd), '99'), 8, '0') end,
                                       '~' || coalesce(k.rk->>dd, '')) from unnest(v_rows || array['Unit']) dd) o
    from keys k where v_sup <> 'empty' or exists (select 1 from _gv_cell z where z.rk = k.rk and z.v is not null)),
  cks as (select distinct ck from _gv_cell),
  ordc as (
    select k.ck, array(select coalesce((select lpad(n.ord::text, 8, '0') from _gv_node n where n.dim = dd and n.code = k.ck->>dd),
                                       case dd when 'Period' then (select to_char(p.ends, 'YYYYMMDD') || p.grain from ul.period p where p.tenant_id = b.tenant_id and p.label = k.ck->>dd limit 1)
                                               when 'Scenario' then lpad(coalesce((select o::text from jsonb_array_elements_text(g->'scenarios') with ordinality s(x, o) where x = k.ck->>dd), '99'), 8, '0') end,
                                       '~' || coalesce(k.ck->>dd, '')) from unnest(v_cols || array['Variance', 'Unit']) dd) o
    from cks k),
  rr as (select row_number() over (order by o, rk::text) i, rk from ordd),
  pg as (select * from rr where i > (v_page - 1) * v_sz and i <= v_page * v_sz),
  cc as (select row_number() over (order by o, ck::text) j, ck from ordc),
  cell as (select pg.i, cc.j, z.v, z.st from pg cross join cc left join lateral (select sum(z0.v) v, (array_agg(z0.st))[1] st from _gv_cell z0 where z0.rk = pg.rk and z0.ck = cc.ck) z on true)
  select jsonb_build_object(
    'grid', p_grid, 'version', v_defv, 'title', g->>'title', 'model', g->>'model', 'source', coalesce(g->>'source', 'ledger'),
    'as_of_tx', case when v_ledger then v_cut else nullif(v_tx, 0) end, 'hidden_as_of', v_hid, 'read_from', v_read,
    'writable', g ? 'writable', 'scenarios', coalesce(g->'scenarios', '[]'),
    'context', coalesce((select jsonb_agg(jsonb_build_object('dim', x, 'member', ctxsel->>x, 'set', spec->x->'set')) from unnest(v_ctx) x), '[]'),
    'axes', jsonb_build_object('rows', to_jsonb(v_rows), 'columns', to_jsonb(v_cols),
                               'movable', to_jsonb(array(select x from unnest(ul.grid_dims(g)) x where spec ? x or x = any (v_rows || v_cols)))),
    'page', v_page, 'page_size', v_sz, 'total_rows', v_total,
    'rows', coalesce((select jsonb_agg(jsonb_build_object('key', pg.rk,
               'nodes', coalesce((select jsonb_object_agg(n.dim, jsonb_build_object('depth', n.depth, 'leaf', n.is_leaf, 'children', n.has_children, 'expanded', n.expanded))
                                  from _gv_node n where n.dim = any (v_rows) and n.code = pg.rk->>n.dim), '{}')) order by pg.i) from pg), '[]'),
    'columns', coalesce((select jsonb_agg(jsonb_build_object('key', cc.ck,
               'nodes', coalesce((select jsonb_object_agg(n.dim, jsonb_build_object('depth', n.depth, 'leaf', n.is_leaf, 'children', n.has_children, 'expanded', n.expanded))
                                  from _gv_node n where n.dim = any (v_cols) and n.code = cc.ck->>n.dim), '{}')) order by cc.j) from cc), '[]'),
    'values', coalesce((select jsonb_agg(rw order by i) from (select i, jsonb_agg(case when v is not null then to_jsonb(v::text) else 'null'::jsonb end order by j) rw from cell group by i) q), '[]'),
    'states', coalesce((select jsonb_agg(rw order by i) from (select i, jsonb_agg(coalesce(st, jsonb_build_object('state', 'missing')) order by j) rw from cell group by i) q), '[]'),
    'units', coalesce((select jsonb_object_agg(u.code, jsonb_build_object('scale', u.scale, 'kind', u.kind)) from ul.unit u where u.tenant_id = b.tenant_id
                       and u.code in (select z.rk->>'Unit' from _gv_cell z union select z.ck->>'Unit' from _gv_cell z)), '{}'))
  into out
  from (select 1) one;
  return out;
end $function$;

alter function ledger.grid_view(p_grid text, p_view jsonb) owner to ledger_owner;

revoke all on function ledger.grid_view(p_grid text, p_view jsonb) from public;

grant execute on function ledger.grid_view(p_grid text, p_view jsonb) to ledger_login;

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
  select lt.link_type_id into v_lt from ul.link_type lt where lt.tenant_id = b.tenant_id and lt.semantic = 'hierarchy' and lt.from_dim_id = v_dim and lt.to_dim_id = v_dim
     and (p_hierarchy is null or lt.code = p_hierarchy)
   order by (select count(*) from ul.link l where l.tenant_id = lt.tenant_id and l.link_type_id = lt.link_type_id and l.tx_to is null) desc, lt.code limit 1;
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

alter function ledger.members(p_dim text, p_parent text, p_search text, p_hierarchy text) owner to ledger_owner;

revoke all on function ledger.members(p_dim text, p_parent text, p_search text, p_hierarchy text) from public;

grant execute on function ledger.members(p_dim text, p_parent text, p_search text, p_hierarchy text) to ledger_login;

CREATE OR REPLACE FUNCTION ledger.pivot(p_grid text, p_params jsonb DEFAULT '{}'::jsonb, p_sort jsonb DEFAULT '[]'::jsonb, p_page integer DEFAULT 1, p_page_size integer DEFAULT NULL::integer)
 RETURNS TABLE(row_no integer, row_key jsonb, cells jsonb, total_rows integer, hidden_detail boolean, as_of_tx bigint, read_from text, cell_states jsonb, next_cursor text, hidden_as_of jsonb)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'ul', 'pg_temp'
AS $function$
#variable_conflict use_column
declare b ul.login_binding := ul.bind_login(); g jsonb; sc text; v_from text; v_to text; v_filters jsonb; rw jsonb; colk text; sz int;
        cols text[]; v_tb bool; v_read text; v_sc int; p0 date; p1 date; v_pids int[]; v_cp bool; v_drop text[]; v_fe int[]; v_fa int[]; tbdims text[] := array['Period', 'Scenario', 'Entity', 'Account', 'Counterparty', 'Unit']; v_ucol bool;
        v_tx bigint; v_model int; v_hash bytea; srt jsonb; ord text := ''; k text; v_caller text := current_setting('ul.clearance', true);
        v_scope text := current_setting('ul.entity_scope', true); obs text; base text;
        v_cut bigint; v_k bigint; v_k2 bigint; v_chg bigint; v_curs jsonb; v_pin text := 'fresh'; v_try int := 0; v_defv int; v_cx jsonb := '{}';
        v_hcut bigint; v_lim bool := coalesce(ul.sensitivity_rank(current_setting('ul.clearance', true)), 0) < ul.sensitivity_rank('restricted'); v_hx jsonb := '{}';
        v_view text := case when coalesce(ul.sensitivity_rank(current_setting('ul.clearance', true)), 0) < ul.sensitivity_rank('restricted')
                            then coalesce(nullif(current_setting('ul.clearance', true), ''), 'none') end;
        v_ro jsonb := '{}'; v_shown jsonb; v_ext text[]; v_ns int[] := '{}'; v_nsc text[]; v_slots text[]; v_date date; o record;
        v_did text[] := '{}'; v_todo text[]; k2 text; e2 jsonb; v_inops text[] := '{}'; v_hideops text[] := '{}';
begin
  -- decision 95: a cursor carries the read it continues
  if p_params ? 'cursor' then
    begin
      v_curs := convert_from(decode(p_params->>'cursor', 'base64'), 'UTF8')::jsonb;
    exception when others then raise exception 'not a cursor of ledger.pivot'; end;
    if v_curs->>'g' is distinct from p_grid then raise exception 'this cursor is for grid %, not %', v_curs->>'g', p_grid; end if;
    p_params := coalesce(v_curs->'p', '{}'); p_sort := coalesce(v_curs->'s', '[]'); p_page := (v_curs->>'page')::int;
    p_page_size := (v_curs->>'z')::int; v_cut := (v_curs->>'cut')::bigint; v_k := (v_curs->>'k')::bigint;
    v_cx := coalesce(v_curs->'cx', '{}'); v_pin := 'cursor';
  elsif p_params ? 'cut' then
    v_cut := (p_params->>'cut')::bigint; v_pin := 'cut';
    if v_cut is null then raise exception 'cut is a commit number'; end if;
  end if;
  select body, version into g, v_defv from ul.definition where tenant_id = b.tenant_id and application_id = b.application_id and kind = 'grid' and code = p_grid
     and status = 'active' and tx_to is null;
  if g is null then raise exception 'no grid %', p_grid; end if;
  if v_pin = 'cursor' and (v_curs->>'v')::int is distinct from v_defv then
    raise exception 'grid % changed since this page was read (version % now %): open it again', p_grid, v_curs->>'v', v_defv; end if;
  v_from := coalesce(p_params->>'from', g->>'from'); v_to := coalesce(p_params->>'to', g->>'to', v_from);
  v_filters := coalesce(g->'filters', '{}') || coalesce(p_params->'filters', '{}');
  -- decision 147: an axis entry is a dimension code or an object {"dim": code, "set": ..., "expand": ...} (ledger.grid_view
  -- reads the set and expand state; this read takes only the code). A read may name its own rows and columns from the
  -- grid's dimensions (a pivot at run time): those in rows, columns, filters or context of the definition
  rw := coalesce((select jsonb_agg(case when jsonb_typeof(x) = 'object' then x->'dim' else x end order by o)
                  from jsonb_array_elements(coalesce(p_params->'rows', g->'rows', '[]')) with ordinality r(x, o)), '[]');
  -- decision 87: columns are one dimension or several; the column key joins their members with " | "
  cols := case when jsonb_typeof(coalesce(p_params->'columns', g->'columns')) = 'array'
               then array(select case when jsonb_typeof(x) = 'object' then x->>'dim' else x #>> '{}' end
                          from jsonb_array_elements(coalesce(p_params->'columns', g->'columns')) with ordinality c(x, o) order by o)
               else array[coalesce(g->>'columns', 'Period')] end;
  if (p_params ? 'rows' or p_params ? 'columns') and exists (
       select 1 from (select jsonb_array_elements_text(rw) d union all select unnest(cols)) a
       where a.d not in ('Period', 'Scenario', 'Unit') and a.d <> all (ul.grid_dims(g))) then
    raise exception 'grid % may be pivoted only by its own dimensions (%)', p_grid, array_to_string(ul.grid_dims(g), ', '); end if;
  if cardinality(cols) = 0 or cardinality(cols) > 4 then raise exception 'a grid has one to four column dimensions'; end if;
  if exists (select 1 from jsonb_array_elements_text(rw) r where r = any (cols)) then
    raise exception 'a dimension is either a row or a column of grid %, not both', p_grid; end if;
  if g ? 'variance' and cols <> array['Scenario'] then raise exception 'a variance grid has Scenario as its only column dimension'; end if;
  -- decision 93: a variance grid may say which way is better for accounts that have no direction of their own
  if g->'variance' ? 'better' and (jsonb_typeof(g->'variance'->'better') <> 'object'
     or exists (select 1 from jsonb_each(g->'variance'->'better') e where e.value not in ('"higher"', '"lower"'))) then
    raise exception 'variance better is {account code: "higher" or "lower"}'; end if;
  colk := array_to_string(cols, ' | ');
  -- decision 133: the accounts that do not simply add up. A recalculated account is worked from the accounts its rule
  -- reads, so those are read too when the grid names its accounts; they are left out of what the grid shows (v_shown)
  select p.ends into v_date from ul.period p where p.tenant_id = b.tenant_id and p.label = v_to and p.grain = 'period';
  select coalesce(jsonb_object_agg(r.code, jsonb_build_object('op', case when r.op = 'recalc' or r.by_dim @? '$.* ? (@ == "recalc")' then 'recalc'
                                                                        else r.op end, 'expr', r.expr, 'over', r.by_dim)), '{}')
    into v_ro from ul.rollup_ops(b.application_id, g->>'model', v_date) r;
  v_shown := v_filters->'Account';
  if v_ro <> '{}' and v_filters ? 'Account' then
    loop
      v_ext := array(select distinct x from jsonb_array_elements_text(v_filters->'Account') a(c)
                     cross join lateral unnest(case when v_ro->a.c->>'op' = 'recalc' then ul.rollup_refs(v_ro->a.c->'expr') else '{}' end) x
                     where not (v_filters->'Account') ? x);
      exit when cardinality(v_ext) = 0;
      v_filters := jsonb_set(v_filters, '{Account}', (v_filters->'Account') || to_jsonb(v_ext));
    end loop;
    -- only the accounts this grid reads matter: a grid of accounts that all add up takes the plain path
    v_ro := coalesce((select jsonb_object_agg(e.key, e.value) from jsonb_each(v_ro) e where v_filters->'Account' ? e.key), '{}');
  end if;
  -- decision 117: amounts in different units never add. Every row carries its unit (the row key gets Unit unless Unit is
  -- a column), so a grid without Entity shows EUR, GBP and USD as three rows, never one sum. Translation is the
  -- consolidated read's job (decisions 13, 99, 100), not the grid's
  v_ucol := 'Unit' = any (cols);
  -- decision 88: a ledger grid whose rows, columns and filters are all at the trial-balance grain reads the maintained
  -- TB totals (merged totals plus the unmerged log, one snapshot) instead of adding up claims; "read": "claims" opts out
  v_tb := coalesce(g->>'source', 'ledger') = 'ledger' and coalesce(p_params->>'read', g->>'read', 'auto') = 'auto'
          and not exists (select 1 from jsonb_array_elements_text(rw) r where r <> all (tbdims))
          and not exists (select 1 from unnest(cols) c where c <> all (tbdims))
          and not exists (select 1 from jsonb_object_keys(v_filters) f where f <> all (tbdims) or f = 'Period');
  v_read := case when coalesce(g->>'source', 'ledger') <> 'ledger' then 'calc_cache' when v_tb then 'tb_total' else 'claims' end;
  if v_tb then
    if current_setting('ul.entity_scope', true) = '{}' and exists (select 1 from ul.principal where tenant_id = b.tenant_id and principal_id = b.principal_id and kind = 'agent') then
      raise exception 'this agent may not read the ledger (capability explain)'; end if;
    select starts into p0 from ul.period where tenant_id = b.tenant_id and label = v_from and grain = 'period';
    select starts into p1 from ul.period where tenant_id = b.tenant_id and label = v_to and grain = 'period';
    if p0 is null or p1 is null then raise exception 'no period % or %', v_from, v_to; end if;
    v_pids := array(select period_id from ul.period where tenant_id = b.tenant_id and grain = 'period' and starts between p0 and p1);
    v_cp := 'Counterparty' = any (cols) or rw ? 'Counterparty' or v_filters ? 'Counterparty';
    v_drop := array(select k from unnest(array['Entity', 'Account', 'Period', 'Counterparty', 'Scenario']) k where not rw ? k);
    -- entity and account filters as ids, applied while summing
    if v_filters ? 'Entity' then v_fe := array(select m.member_id from ul.member m join ul.dim d on d.tenant_id = m.tenant_id and d.dim_id = m.dim_id
        and d.application_id = b.application_id and d.role = 'entity' where m.tenant_id = b.tenant_id and v_filters->'Entity' ? m.code); end if;
    if v_filters ? 'Account' then v_fa := array(select m.member_id from ul.member m join ul.dim d on d.tenant_id = m.tenant_id and d.dim_id = m.dim_id
        and d.application_id = b.application_id and d.role = 'account' where m.tenant_id = b.tenant_id and v_filters->'Account' ? m.code); end if;
    -- decision 133: totals add up; an account that folds another way is read from its claims instead (below)
    if v_ro <> '{}' then
      v_nsc := array(select k from jsonb_object_keys(v_ro) k where not v_filters ? 'Account' or v_filters->'Account' ? k);
      v_ns := array(select m.member_id from ul.member m join ul.dim d on d.tenant_id = m.tenant_id and d.dim_id = m.dim_id
        and d.application_id = b.application_id and d.role = 'account' where m.tenant_id = b.tenant_id and v_ro ? m.code);
    end if;
  end if;
  sz := coalesce(p_page_size, (g->>'page_size')::int, 50);
  if sz not between 1 and 1000 or coalesce(p_page, 0) < 1 then raise exception 'a page is 1 to 1000 rows, pages count from 1'; end if;
  create temp table if not exists _pv (rk jsonb, ck text, amt numeric, hid bool, acct text, lk jsonb, un text) on commit drop;
  if v_ro <> '{}' then
    v_slots := array(select (select dm.code from ul.dim dm where dm.tenant_id = b.tenant_id and dm.application_id = b.application_id
                             and dm.role = 'custom' and dm.slot = i) from generate_series(1, 10) i);
  end if;
  -- decision 95: pin the commit a ledger read is as at, and count the commits at or below it (one statement, one snapshot)
  if coalesce(g->>'source', 'ledger') = 'ledger' then
    if v_cut is null then
      select max(l.tx), count(*) into v_cut, v_k from ul.commit_log l where l.tenant_id = b.tenant_id;
    else
      if v_cut > (select coalesce(max(l.tx), 0) from ul.commit_log l where l.tenant_id = b.tenant_id) then
        raise exception 'commit % is not in the ledger yet', v_cut; end if;
      select count(*) into v_k2 from ul.commit_log l where l.tenant_id = b.tenant_id and l.tx <= v_cut;
      if v_k is not null and v_k2 <> v_k then
        raise exception 'the ledger changed at or below commit % since this page was read: open the grid again', v_cut; end if;
      v_k := v_k2;
    end if;
    v_cut := coalesce(v_cut, 0); as_of_tx := v_cut;
  end if;
  loop
  truncate _pv; v_hx := '{}';
  for sc in select jsonb_array_elements_text(g->'scenarios') loop
    if v_filters ? 'Scenario' and not (v_filters->'Scenario') ? sc then continue; end if;
    if v_tb then
      select scenario_id into v_sc from ul.scenario where tenant_id = b.tenant_id and application_id = b.application_id and code = sc;
      if v_sc is null then raise exception 'no scenario %', sc; end if;
      -- decision 121: totals the caller is not cleared for are read as at the newest approved snapshot, the rest as at
      -- the read's commit. A caller cleared for everything has nothing hidden: its hidden cut is the read's commit
      v_hcut := case when v_lim then ul.hidden_cut(v_sc, v_cut) else v_cut end;
      if v_lim then v_hx := v_hx || jsonb_build_object(sc, v_hcut); end if;
      -- every total in scope whatever its sensitivity: sensitivity hides grain, never money, and the TB grain names no
      -- custom dimension, so a total the caller is not cleared for is counted and its row marked hidden_detail
      perform set_config('ul.clearance', 'restricted', true);
      -- summed by ids at the grain the grid shows, then named by one join (not a lookup per total). A total is kept
      -- while it has live claims (n > 0), so claims that net to zero read as 0 and only a total with none is missing
      -- (decision 92; it was dropped whenever its amount was zero, which made a real zero read as missing)
      insert into _pv
      select jsonb_build_object('Entity', t.ent, 'Account', t.acc, 'Period', t.per, 'Counterparty', t.cp, 'Scenario', sc, 'Unit', t.un)
               - v_drop - case when v_ucol then array['Unit'] else array[]::text[] end,
             concat_ws(' | ', case cols[1] when 'Entity' then t.ent when 'Account' then t.acc when 'Period' then t.per when 'Counterparty' then coalesce(t.cp, '') when 'Scenario' then sc when 'Unit' then t.un end,
                              case cols[2] when 'Entity' then t.ent when 'Account' then t.acc when 'Period' then t.per when 'Counterparty' then coalesce(t.cp, '') when 'Scenario' then sc when 'Unit' then t.un end,
                              case cols[3] when 'Entity' then t.ent when 'Account' then t.acc when 'Period' then t.per when 'Counterparty' then coalesce(t.cp, '') when 'Scenario' then sc when 'Unit' then t.un end,
                              case cols[4] when 'Entity' then t.ent when 'Account' then t.acc when 'Period' then t.per when 'Counterparty' then coalesce(t.cp, '') when 'Scenario' then sc when 'Unit' then t.un end),
             t.amt, t.hid, t.acc, null::jsonb, t.un
      from (select p.label per, me.code ent, ma.code acc, mc.code cp, un.code un, a.amt, a.hid
            from (select x.period_id, x.entity_id, x.account_id, case when v_cp then x.counterparty_id else 0 end cp_id, x.unit_id,
                         sum(x.amount)::numeric amt, bool_or(ul.sensitivity_rank(x.sensitivity) > ul.sensitivity_rank(v_caller)) hid
                  from (select period_id, entity_id, account_id, counterparty_id, unit_id, sensitivity, amount, n from ul.tb_total
                        where tenant_id = b.tenant_id and scenario_id = v_sc
                          and (v_hcut is not null or ul.sensitivity_rank(sensitivity) <= ul.sensitivity_rank(v_caller))
                        union all
                        select period_id, entity_id, account_id, counterparty_id, unit_id, sensitivity, amount, n from ul.tb_write_log
                        where tenant_id = b.tenant_id and scenario_id = v_sc
                          and (v_hcut is not null or ul.sensitivity_rank(sensitivity) <= ul.sensitivity_rank(v_caller))
                        -- decision 95: the totals as at the pinned commit are today's totals less every claim committed after it,
                        -- plus every claim retracted after it (in the same snapshot, so exact; empty when the commit is the newest).
                        -- Decision 121: for totals the caller is not cleared for, "the pinned commit" is the approved one (v_hcut);
                        -- with nothing approved they are left out above and here
                        union all
                        select c.period_id, c.entity_id, c.account_id, coalesce(c.counterparty_id, 0), c.unit_id, c.sensitivity, -c.amount, -1 from ul.claim c
                        where c.tenant_id = b.tenant_id and c.tx > v_cut and c.scenario_id = v_sc and c.workspace_id is null
                          and ul.sensitivity_rank(c.sensitivity) <= ul.sensitivity_rank(v_caller)
                        union all
                        select c.period_id, c.entity_id, c.account_id, coalesce(c.counterparty_id, 0), c.unit_id, c.sensitivity, -c.amount, -1 from ul.claim c
                        where c.tenant_id = b.tenant_id and c.tx > v_hcut and c.scenario_id = v_sc and c.workspace_id is null
                          and ul.sensitivity_rank(c.sensitivity) > ul.sensitivity_rank(v_caller)
                        union all
                        select c.period_id, c.entity_id, c.account_id, coalesce(c.counterparty_id, 0), c.unit_id, c.sensitivity, c.amount, 1
                        from ul.claim_retraction r join ul.claim c on c.tenant_id = r.tenant_id and c.scenario_class = r.scenario_class
                          and c.fiscal_year = r.fiscal_year and c.claim_id = r.claim_id
                        where r.tenant_id = b.tenant_id and r.tx > v_cut and c.scenario_id = v_sc and c.workspace_id is null
                          and ul.sensitivity_rank(c.sensitivity) <= ul.sensitivity_rank(v_caller)
                        union all
                        select c.period_id, c.entity_id, c.account_id, coalesce(c.counterparty_id, 0), c.unit_id, c.sensitivity, c.amount, 1
                        from ul.claim_retraction r join ul.claim c on c.tenant_id = r.tenant_id and c.scenario_class = r.scenario_class
                          and c.fiscal_year = r.fiscal_year and c.claim_id = r.claim_id
                        where r.tenant_id = b.tenant_id and r.tx > v_hcut and c.scenario_id = v_sc and c.workspace_id is null
                          and ul.sensitivity_rank(c.sensitivity) > ul.sensitivity_rank(v_caller)) x
                  where x.period_id = any (v_pids) and (v_fe is null or x.entity_id = any (v_fe)) and (v_fa is null or x.account_id = any (v_fa))
                    and x.account_id <> all (v_ns)
                  group by 1, 2, 3, 4, 5 having sum(x.n) > 0) a
            join ul.period p on p.tenant_id = b.tenant_id and p.period_id = a.period_id
            join ul.unit un on un.tenant_id = b.tenant_id and un.unit_id = a.unit_id
            join ul.member me on me.tenant_id = b.tenant_id and me.member_id = a.entity_id
            join ul.member ma on ma.tenant_id = b.tenant_id and ma.member_id = a.account_id
            left join ul.member mc on mc.tenant_id = b.tenant_id and mc.member_id = nullif(a.cp_id, 0)) t
      where not exists (select 1 from jsonb_each(v_filters) f where not (f.value ? (case f.key when 'Entity' then t.ent when 'Account' then t.acc
                          when 'Counterparty' then t.cp when 'Scenario' then sc when 'Unit' then t.un end)));
      perform set_config('ul.clearance', v_caller, true);
      -- decision 133: accounts that do not simply add up are read cell by cell from their claims, which the totals sum away
      if cardinality(v_nsc) > 0 and (exists (select 1 from ul.tb_total x where x.tenant_id = b.tenant_id and x.scenario_id = v_sc
              and x.account_id = any (v_ns) and x.period_id = any (v_pids))
           or exists (select 1 from ul.tb_write_log x where x.tenant_id = b.tenant_id and x.scenario_id = v_sc
              and x.account_id = any (v_ns) and x.period_id = any (v_pids))) then
        insert into _pv
        select coalesce((select jsonb_object_agg(d, case d when 'Entity' then x.entity when 'Account' then x.account when 'Period' then x.period
                                                   when 'Counterparty' then x.counterparty when 'Scenario' then sc when 'Unit' then x.unit else x.dims->>d end)
                         from jsonb_array_elements_text(rw) d), '{}') || case when v_ucol then '{}'::jsonb else jsonb_build_object('Unit', x.unit) end,
               (select string_agg(coalesce(case c when 'Scenario' then sc when 'Period' then x.period when 'Entity' then x.entity
                                         when 'Account' then x.account when 'Counterparty' then x.counterparty when 'Unit' then x.unit else x.dims->>c end, ''), ' | ' order by o)
                  from unnest(cols) with ordinality u(c, o)),
               x.amount, x.hidden_detail, x.account,
               jsonb_build_object('Entity', x.entity, 'Counterparty', x.counterparty, 'Scenario', sc) || coalesce(x.dims, '{}'), x.unit
        from ledger.grid(sc, v_from, v_to, (v_filters - 'Scenario' - 'Unit') || jsonb_build_object('Account', to_jsonb(v_nsc)), v_cut) x
        where not v_filters ? 'Unit' or (v_filters->'Unit') ? x.unit or not coalesce(v_shown ? x.account, true);
      end if;
    elsif coalesce(g->>'source', 'ledger') = 'ledger' then
      -- decision 121: ledger.grid reads the hidden part as at the approved commit; say which, per scenario
      if v_lim then
        v_hx := v_hx || jsonb_build_object(sc, ul.hidden_cut((select scenario_id from ul.scenario where tenant_id = b.tenant_id
                  and application_id = b.application_id and code = sc), v_cut));
      end if;
      insert into _pv
      select coalesce((select jsonb_object_agg(d, case d when 'Entity' then x.entity when 'Account' then x.account when 'Period' then x.period
                                                 when 'Counterparty' then x.counterparty when 'Scenario' then sc when 'Unit' then x.unit else x.dims->>d end)
                       from jsonb_array_elements_text(rw) d), '{}') || case when v_ucol then '{}'::jsonb else jsonb_build_object('Unit', x.unit) end,
             (select string_agg(coalesce(case c when 'Scenario' then sc when 'Period' then x.period when 'Entity' then x.entity
                                       when 'Account' then x.account when 'Counterparty' then x.counterparty when 'Unit' then x.unit else x.dims->>c end, ''), ' | ' order by o)
                from unnest(cols) with ordinality u(c, o)),
             x.amount, x.hidden_detail, x.account,
             case when v_ro <> '{}' then jsonb_build_object('Entity', x.entity, 'Counterparty', x.counterparty, 'Scenario', sc) || coalesce(x.dims, '{}') end,
             x.unit
      from ledger.grid(sc, v_from, v_to, v_filters - 'Scenario' - 'Unit', v_cut) x
      where not v_filters ? 'Unit' or (v_filters->'Unit') ? x.unit or not coalesce(v_shown ? x.account, true);
    else
      select model_id into v_model from ul.model where tenant_id = b.tenant_id and application_id = b.application_id and code = g->>'model';
      v_hash := ul.calc_rules_hash(b.application_id);
      -- decision 95: a cursor reads the calculation its first page read; an explicit cut reads the calculation made at that commit
      v_tx := case when v_pin = 'cursor' then (v_cx->>sc)::bigint when v_pin = 'cut' then v_cut end;
      if v_pin = 'cursor' and (v_curs->>'h') is distinct from encode(v_hash, 'hex') then
        raise exception 'the rules changed since this page was read: open the grid again'; end if;
      -- decision 122: a reader not cleared for everything reads the calculation made for their clearance, whose hidden
      -- inputs were read as approved; a cleared reader reads the full one
      -- a calculation is cached whole (every model of the scenario at once), so it exists when any of its rows does: a
      -- model with no cells in a reader's view (all its inputs hidden and nothing approved) reads as empty, not missing
      select max(c.as_of_tx) into v_tx from ul_cache.calc_cache c join ul.scenario s on s.tenant_id = c.tenant_id and s.scenario_id = c.scenario_id
       where c.tenant_id = b.tenant_id and s.code = sc and c.rule_set_hash = v_hash and c.workspace_id is null
         and c.view_clearance is not distinct from v_view and (v_tx is null or c.as_of_tx = v_tx);
      if v_tx is null and v_pin <> 'fresh' then
        raise exception 'model % in % has no calculation at the commit this read is pinned to: open the grid again', g->>'model', sc; end if;
      if v_tx is null then raise exception 'model % in % is not calculated under the rules in force%; the engine calculates it first', g->>'model', sc,
        case when v_view is not null then format(' for readers cleared to %s', v_view) else '' end; end if;
      if v_lim then
        v_hx := v_hx || jsonb_build_object(sc, (select max(c.hidden_tx) from ul_cache.calc_cache c join ul.scenario s on s.tenant_id = c.tenant_id
                  and s.scenario_id = c.scenario_id and s.code = sc where c.tenant_id = b.tenant_id and c.as_of_tx = v_tx and c.rule_set_hash = v_hash and c.workspace_id is null and c.view_clearance is not distinct from v_view));
      end if;
      -- decision 112: a fresh read serves a calculation only while nothing it read has changed since; a pinned read (cursor
      -- or cut) reads the calculation at its pin on purpose and is not checked
      if v_pin = 'fresh' then
        v_chg := ul.calc_inputs_changed_after(b.application_id, (select scenario_id from ul.scenario where tenant_id = b.tenant_id and code = sc), v_tx);
        if v_chg is not null then
          raise exception using errcode = 'UL409', message = format('model %s in %s was calculated at commit %s and its inputs changed at commit %s; the engine calculates it again',
                g->>'model', sc, v_tx, v_chg), detail = jsonb_build_object('model', g->>'model', 'scenario', sc, 'as_of_tx', v_tx, 'changed_tx', v_chg)::text;
        end if;
      end if;
      v_cx := v_cx || jsonb_build_object(sc, v_tx);
      as_of_tx := greatest(as_of_tx, v_tx);
      insert into _pv
      select coalesce((select jsonb_object_agg(d, case d when 'Entity' then ul.member_code(c.entity_id) when 'Account' then ul.member_code(c.account_id)
                                                 when 'Period' then p.label when 'Counterparty' then ul.member_code(c.counterparty_id)
                                                 when 'Unit' then (select code from ul.unit where tenant_id = c.tenant_id and unit_id = c.unit_id)
                                                 else case when ul.sensitivity_rank(c.sensitivity) > ul.sensitivity_rank(v_caller) then null
                                                      else (select ul.member_code(case dm.slot when 1 then c.d1 when 2 then c.d2 when 3 then c.d3 when 4 then c.d4
                                                            when 5 then c.d5 when 6 then c.d6 when 7 then c.d7 when 8 then c.d8 when 9 then c.d9 when 10 then c.d10 end)
                                                            from ul.dim dm where dm.tenant_id = c.tenant_id and dm.application_id = b.application_id and dm.code = d) end end)
              from jsonb_array_elements_text(rw) d), '{}')
             || case when v_ucol then '{}'::jsonb else jsonb_build_object('Unit', (select code from ul.unit where tenant_id = c.tenant_id and unit_id = c.unit_id)) end,
             (select string_agg(coalesce(case cc when 'Scenario' then sc when 'Period' then p.label when 'Entity' then ul.member_code(c.entity_id)
                                       when 'Account' then ul.member_code(c.account_id) when 'Counterparty' then ul.member_code(c.counterparty_id)
                                       when 'Unit' then (select code from ul.unit where tenant_id = c.tenant_id and unit_id = c.unit_id)
                                       else case when ul.sensitivity_rank(c.sensitivity) > ul.sensitivity_rank(v_caller) then null
                                            else (select ul.member_code(case dm.slot when 1 then c.d1 when 2 then c.d2 when 3 then c.d3 when 4 then c.d4
                                                  when 5 then c.d5 when 6 then c.d6 when 7 then c.d7 when 8 then c.d8 when 9 then c.d9 when 10 then c.d10 end)
                                                  from ul.dim dm where dm.tenant_id = c.tenant_id and dm.application_id = b.application_id and dm.code = cc) end end, ''),
                               ' | ' order by o) from unnest(cols) with ordinality u(cc, o)),
             c.amount::numeric, ul.sensitivity_rank(c.sensitivity) > ul.sensitivity_rank(v_caller),
             ul.member_code(c.account_id),
             -- decision 133: the cell of the ledger this row is, without its period (time is not folded here)
             case when v_ro <> '{}' then jsonb_build_object('Entity', c.entity_id, 'Counterparty', c.counterparty_id, 'Scenario', sc)
                  || coalesce((select jsonb_object_agg(v_slots[i], (array[c.d1, c.d2, c.d3, c.d4, c.d5, c.d6, c.d7, c.d8, c.d9, c.d10])[i])
                               from generate_series(1, 10) i where v_slots[i] is not null), '{}') end,
             (select code from ul.unit where tenant_id = c.tenant_id and unit_id = c.unit_id)
      from ul_cache.calc_cache c join ul.period p on p.tenant_id = c.tenant_id and p.period_id = c.period_id
      join ul.scenario s on s.tenant_id = c.tenant_id and s.scenario_id = c.scenario_id and s.code = sc
      where c.tenant_id = b.tenant_id and c.model_id = v_model and c.as_of_tx = v_tx and c.rule_set_hash = v_hash and c.workspace_id is null
        and c.view_clearance is not distinct from v_view and ul.scope_covers(v_scope, c.entity_id)
        and p.starts between (select starts from ul.period where tenant_id = b.tenant_id and label = v_from and grain = 'period')
                         and (select starts from ul.period where tenant_id = b.tenant_id and label = v_to and grain = 'period')
        and not exists (select 1 from jsonb_each(v_filters) f where not (f.value ? (case f.key when 'Entity' then ul.member_code(c.entity_id)
                         when 'Account' then ul.member_code(c.account_id) when 'Counterparty' then ul.member_code(c.counterparty_id)
                         else (select ul.member_code(case dm.slot when 1 then c.d1 when 2 then c.d2 when 3 then c.d3 when 4 then c.d4 when 5 then c.d5
                               when 6 then c.d6 when 7 then c.d7 when 8 then c.d8 when 9 then c.d9 when 10 then c.d10 end)
                               from ul.dim dm where dm.tenant_id = c.tenant_id and dm.application_id = b.application_id and dm.code = f.key) end)));
      -- decision 133: a recalculated account reads the model's inputs too; they are not in the cache (only calculated
      -- cells are), so they are read from the ledger at the commit the calculation was made at, to work the rule, and shown
      -- by no calculated grid
      v_inops := array(select ma.code from (select m.code from ul.model_account x join ul.member m on m.tenant_id = x.tenant_id and m.member_id = x.account_id
                                            where x.tenant_id = b.tenant_id and x.model_id = v_model and x.role = 'input' and x.tx_to is null) ma
                       where (not v_filters ? 'Account' or v_filters->'Account' ? ma.code)
                         and exists (select 1 from jsonb_each(v_ro) e where e.value->>'op' = 'recalc' and ma.code = any (ul.rollup_refs(e.value->'expr'))));
      v_hideops := v_hideops || v_inops;
      if cardinality(v_inops) > 0 then
        insert into _pv
        select coalesce((select jsonb_object_agg(d, case d when 'Entity' then x.entity when 'Account' then x.account when 'Period' then x.period
                                                   when 'Counterparty' then x.counterparty when 'Scenario' then sc when 'Unit' then x.unit else x.dims->>d end)
                         from jsonb_array_elements_text(rw) d), '{}') || case when v_ucol then '{}'::jsonb else jsonb_build_object('Unit', x.unit) end,
               (select string_agg(coalesce(case c when 'Scenario' then sc when 'Period' then x.period when 'Entity' then x.entity
                                         when 'Account' then x.account when 'Counterparty' then x.counterparty when 'Unit' then x.unit else x.dims->>c end, ''), ' | ' order by o)
                  from unnest(cols) with ordinality u(c, o)),
               x.amount, x.hidden_detail, x.account,
               jsonb_build_object('Entity', x.entity, 'Counterparty', x.counterparty, 'Scenario', sc) || coalesce(x.dims, '{}'), x.unit
        from ledger.grid(sc, v_from, v_to, (v_filters - 'Scenario' - 'Unit') || jsonb_build_object('Account', to_jsonb(v_inops)), v_tx) x
        where ul.scope_covers(v_scope, (select m.member_id from ul.member m join ul.dim dm on dm.tenant_id = m.tenant_id and dm.dim_id = m.dim_id
                                         and dm.application_id = b.application_id and dm.role = 'entity' where m.tenant_id = b.tenant_id and m.code = x.entity));
      end if;
    end if;
  end loop;
  -- decision 95: the read holds only if the commits at or below the pinned one are the ones counted when it began
  exit when coalesce(g->>'source', 'ledger') <> 'ledger';
  select count(*) into v_k2 from ul.commit_log l where l.tenant_id = b.tenant_id and l.tx <= v_cut;
  exit when v_k2 = v_k;
  if v_pin <> 'fresh' then raise exception 'the ledger changed at or below commit % during this read: open the grid again', v_cut; end if;
  v_try := v_try + 1;
  if v_try >= 3 then raise exception 'the ledger kept changing below the newest commit during this read: try again'; end if;
  select max(l.tx), count(*) into v_cut, v_k from ul.commit_log l where l.tenant_id = b.tenant_id;
  v_cut := coalesce(v_cut, 0); as_of_tx := v_cut;
  end loop;
  -- decision 133: fold the ledger cells under each grid cell, account by account. The parts of one ledger cell (flows,
  -- origins, books, periods) add; then the dimensions an account folds differently (agg_override), one at a time in
  -- dimension order; then the rest by the account's own way: sum; avg, min or max of the cells that have a value (an
  -- average rounded half-even to the unit); none: the value when one cell is under it, otherwise missing; first and last
  -- as none until hierarchy rows give members an order. A fold other than sum over detail the caller is not cleared for
  -- is missing (marked hidden): a single hidden total cannot be averaged or compared. A recalculated account is its
  -- rule worked again from the folded values of what the rule reads, in the same grid cell (decision 133's ratio rule)
  create temp table if not exists _lv (rk jsonb, ck text, acct text, un text, lk jsonb, v numeric, h bool, n int) on commit drop;
  create temp table if not exists _pa (rk jsonb, ck text, acct text, un text, s numeric, h bool, n int, pk jsonb) on commit drop;
  truncate _lv; truncate _pa;
  if v_ro = '{}' then
    insert into _pa select rk, ck, acct, max(un), sum(amt), bool_or(hid), 1, null from _pv group by rk, ck, acct;
  else
    insert into _lv select rk, ck, acct, max(un), lk, sum(amt), bool_or(hid), 1 from _pv group by rk, ck, acct, lk;
    for o in select e.key acct, d.key dim, d.value #>> '{}' op from jsonb_each(v_ro) e cross join lateral jsonb_each(e.value->'over') d
             where e.value->>'op' <> 'recalc' order by 1, 2 loop
      with x as (delete from _lv where acct = o.acct returning *)
      insert into _lv select x.rk, x.ck, x.acct, max(x.un), x.lk - o.dim,
             case when o.op <> 'sum' and bool_or(x.h) then null when o.op = 'sum' then sum(x.v) when o.op = 'avg' then ul.round_half_even(avg(x.v), 0)
                  when o.op = 'min' then min(x.v) when o.op = 'max' then max(x.v) when count(*) = 1 then max(x.v) end,
             bool_or(x.h), sum(x.n)
      from x group by x.rk, x.ck, x.acct, x.lk - o.dim;
    end loop;
    insert into _pa
    select l.rk, l.ck, l.acct, max(l.un),
           case coalesce(v_ro->l.acct->>'op', 'sum') when 'sum' then sum(l.v) when 'recalc' then null
                else case when bool_or(l.h) then null when v_ro->l.acct->>'op' = 'avg' then ul.round_half_even(avg(l.v), 0)
                          when v_ro->l.acct->>'op' = 'min' then min(l.v) when v_ro->l.acct->>'op' = 'max' then max(l.v)
                          when count(*) = 1 then max(l.v) end end,
           bool_or(l.h), sum(l.n), null
    from _lv l group by l.rk, l.ck, l.acct;
    -- recalculated accounts, each after the recalculated accounts it reads (a cycle between them reads as missing)
    if exists (select 1 from jsonb_each(v_ro) e where e.value->>'op' = 'recalc') then
      update _pa set pk = (rk - 'Account' - 'Unit') || jsonb_build_object('_c', (select string_agg(case when cols[i] in ('Account', 'Unit') then '' else c end,
                            ' | ' order by i) from unnest(string_to_array(ck, ' | ')) with ordinality u(c, i)));
      for i in 1..20 loop
        v_todo := array(select e.key from jsonb_each(v_ro) e where e.value->>'op' = 'recalc' and e.key <> all (v_did)
                          and not exists (select 1 from unnest(ul.rollup_refs(e.value->'expr')) r
                                          where v_ro->r->>'op' = 'recalc' and r <> all (v_did) and r <> e.key));
        exit when cardinality(v_todo) = 0;
        foreach k2 in array v_todo loop
          e2 := v_ro->k2->'expr';
          if e2 is not null and jsonb_typeof(e2) = 'array' and ul.rollup_evaluable(e2) then
            -- each value the rule reads: the folded value of that account in the same grid cell, in one unit (amounts in
            -- two currencies under one cell do not make a ratio until they are translated: missing)
            update _pa p set s = ul.unit_amount(ul.rollup_num(e2, coalesce(q.vals, '{}')), p.un), h = p.h or coalesce(q.h, false)
            from _pa p0 left join (select z.pk, jsonb_object_agg(z.acct, ul.unit_value(z.s, z.un)) vals, bool_or(z.h) h
                                   from (select pk, acct, case when count(distinct un) = 1 then sum(s) end s, max(un) un, bool_or(h) h
                                         from _pa where acct = any (ul.rollup_refs(e2)) group by pk, acct) z group by z.pk) q on q.pk = p0.pk
            where p.ctid = p0.ctid and p.acct = k2;
          end if;
        end loop;
        v_did := v_did || v_todo;
      end loop;
    end if;
  end if;
  -- sort:[{"by": "row:<dimension>" | "col:<column key>" | "variance:<delta|pct|favourable|favourable_pct>", "dir": "asc" | "desc"}]
  for srt in select * from jsonb_array_elements(coalesce(nullif(p_sort, 'null'::jsonb), '[]')) loop
    k := srt->>'by';
    if coalesce(srt->>'dir', 'asc') not in ('asc', 'desc') then raise exception 'sort direction is asc or desc'; end if;
    ord := ord || case when k like 'row:%' then format('t.row_key->>%L', substr(k, 5))
                       when k like 'col:%' then format('(t.cells->>%L)::numeric', substr(k, 5))
                       when k like 'variance:%' then format('(t.cells->''variance''->>%L)::numeric', substr(k, 10))
                       else null end || ' ' || coalesce(srt->>'dir', 'asc') || ' nulls last, ';
    if ord is null then raise exception 'sort by row:<dimension>, col:<column> or variance:<measure>'; end if;
  end loop;
  obs := g->'variance'->>'observed'; base := g->'variance'->>'baseline';
  return query execute format($q$
    with a as (select rk, ck, sum(s) s, bool_or(h) h, max(acct) acct from _pa where ($13::jsonb is null or $13::jsonb ? acct) and acct <> all ($14)
               group by rk, ck),
    r as (select rk, coalesce(jsonb_object_agg(ck, s) filter (where s is not null), '{}') cl, bool_or(h) h, max(acct) acct from a group by rk),
    t as (select r.rk row_key, case when %L is null then r.cl
                 else r.cl || jsonb_build_object('variance', (select to_jsonb(v) from ledger.variance((r.cl->>%L)::numeric,
                        (r.cl->>%L)::numeric, ul.grid_direction($6, r.rk->>'Account', $5)) v)) end cells, r.h
          from r),
    n as (select count(*)::int c from t),
    o as (select (row_number() over (order by %s t.row_key::text))::int rn, t.row_key, t.cells, t.h from t),
    pg as (select * from o where o.rn > $2 and o.rn <= $2 + $3),
    ks as (select distinct ck from a),
    st as (select pg.rn, jsonb_object_agg(ks.ck, ul.grid_cell_state($6, $7, $8, $9, pg.row_key, ks.ck, a.s, a.h, a.s is not null)) s
           from pg cross join ks left join a on a.rk = pg.row_key and a.ck = ks.ck group by pg.rn)
    select pg.rn, pg.row_key, pg.cells, n.c, pg.h, $1, $4, coalesce(st.s, '{}'),
           case when $2 + $3 < n.c then translate(encode(convert_to(($10 || jsonb_build_object('page', $11 + 1))::text, 'UTF8'), 'base64'), E'\n', '') end,
           $12
    from pg join n on true left join st on st.rn = pg.rn order by pg.rn $q$, obs, obs, base, ord)
  using as_of_tx, (p_page - 1) * sz, sz, v_read, coalesce(g->'variance'->'better', '{}'), b.application_id, g, cols,
        case when v_shown is null then v_filters else jsonb_set(v_filters, '{Account}', v_shown) end,
        jsonb_build_object('g', p_grid, 'v', v_defv, 'p', p_params - 'cursor' - 'cut', 's', coalesce(nullif(p_sort, 'null'::jsonb), '[]'), 'z', sz,
                           'cut', case when coalesce(g->>'source', 'ledger') = 'ledger' then v_cut end, 'k', v_k,
                           'cx', case when coalesce(g->>'source', 'ledger') <> 'ledger' then v_cx end,
                           'h', case when coalesce(g->>'source', 'ledger') <> 'ledger' then encode(v_hash, 'hex') end),
        p_page, case when v_lim then v_hx end, v_shown, v_hideops;
end $function$;

CREATE OR REPLACE FUNCTION ledger.submit_grid(p_request uuid, p_grid text, p_cells jsonb, p_read_at bigint DEFAULT NULL::bigint, p_context jsonb DEFAULT '{}'::jsonb)
 RETURNS bigint
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'ul', 'pg_temp'
AS $function$
declare b ul.login_binding := ul.bind_login(); g jsonb; x jsonb; i int := 0; k jsonb; lines jsonb := '[]'; map int[] := '{}';
        v_sc text; v_per text; v_ent text; v_acc text; v_dims jsonb; v_new numeric; v_old numeric; v_tx bigint; msg text; st text; m text[];
begin
  select body into g from ul.definition where tenant_id = b.tenant_id and application_id = b.application_id and kind = 'grid' and code = p_grid
     and status = 'active' and tx_to is null;
  if g is null then raise exception 'no grid %', p_grid; end if;
  if not g ? 'writable' then raise exception 'grid % is not a form', p_grid; end if;
  perform ul.check_cells_cap(p_cells, 'cells');
  for x in select * from jsonb_array_elements(p_cells) loop
    i := i + 1;
    k := coalesce(p_context, '{}') || coalesce(x->'row', '{}') || coalesce(x->'column', '{}');
    v_sc := coalesce(k->>'Scenario', case when jsonb_array_length(g->'scenarios') = 1 then g->'scenarios'->>0 end);
    v_per := k->>'Period'; v_ent := k->>'Entity'; v_acc := k->>'Account';
    if v_sc is null or v_per is null or v_ent is null or v_acc is null then
      raise exception 'cell %: a value is typed at a scenario, period, entity and account (spread a total to its children instead)', i; end if;
    if x->'value' is null or jsonb_typeof(x->'value') not in ('string', 'null') or (jsonb_typeof(x->'value') = 'string' and x->>'value' !~ '^-?\d+$') then
      raise exception 'cell %: the value is text of a whole number in minor units, or null', i; end if;
    v_new := coalesce((x->>'value')::numeric, 0);
    v_dims := k - 'Scenario' - 'Period' - 'Entity' - 'Account' - 'Unit' - 'Variance';
    select sum(z.amount) into v_old from ledger.grid(v_sc, v_per, v_per,
       (select jsonb_object_agg(e.key, jsonb_build_array(e.value)) from jsonb_each(k - 'Scenario' - 'Period' - 'Unit' - 'Variance') e), p_read_at) z;
    if v_new = coalesce(v_old, 0) then continue; end if;
    lines := lines || jsonb_build_array(jsonb_build_object('scenario', v_sc, 'period', v_per, 'entity', v_ent, 'account', v_acc, 'dims', v_dims,
                                                           'amount', v_new - coalesce(v_old, 0)));
    map := map || i;
  end loop;
  if jsonb_array_length(lines) = 0 then raise exception 'nothing changed: every cell already holds the value sent'; end if;
  begin
    v_tx := ledger.submit_form(p_request, p_grid, lines, p_read_at);
  exception when others then
    get stacked diagnostics msg = message_text, st = returned_sqlstate;
    -- the refusal names a line of the booking; name the cell of this request instead
    m := regexp_match(msg, '\m(cell|line) (\d+)\M');
    if m is not null and m[2]::int <= cardinality(map) then
      msg := regexp_replace(msg, '\m(cell|line) ' || m[2] || '\M', 'cell ' || map[m[2]::int]);
    end if;
    raise exception using errcode = st, message = msg;
  end;
  return v_tx;
end $function$;

alter function ledger.submit_grid(p_request uuid, p_grid text, p_cells jsonb, p_read_at bigint, p_context jsonb) owner to ledger_owner;

revoke all on function ledger.submit_grid(p_request uuid, p_grid text, p_cells jsonb, p_read_at bigint, p_context jsonb) from public;

grant execute on function ledger.submit_grid(p_request uuid, p_grid text, p_cells jsonb, p_read_at bigint, p_context jsonb) to ledger_login;

CREATE OR REPLACE FUNCTION ul.grid_dims(p_g jsonb)
 RETURNS text[]
 LANGUAGE sql
 IMMUTABLE
AS $function$
  select coalesce(array_agg(distinct d) filter (where d is not null), '{}') from (
    select case when jsonb_typeof(x) = 'object' then x->>'dim' else x #>> '{}' end d
      from jsonb_array_elements(case when jsonb_typeof(p_g->'rows') = 'array' then p_g->'rows' else '[]' end) x
    union all
    select case when jsonb_typeof(x) = 'object' then x->>'dim' else x #>> '{}' end
      from jsonb_array_elements(case jsonb_typeof(p_g->'columns') when 'array' then p_g->'columns' when 'string' then jsonb_build_array(p_g->'columns') else '[]' end) x
    union all
    select k from jsonb_object_keys(case when jsonb_typeof(p_g->'filters') = 'object' then p_g->'filters' else '{}' end) k
    union all
    select x->>'dim' from jsonb_array_elements(case when jsonb_typeof(p_g->'context') = 'array' then p_g->'context' else '[]' end) x) a $function$;

revoke all on function ul.grid_dims(p_g jsonb) from public;

grant execute on function ul.grid_dims(p_g jsonb) to public;

grant execute on function ul.grid_dims(p_g jsonb) to app;

grant execute on function ul.grid_dims(p_g jsonb) to ledger_owner;

CREATE OR REPLACE FUNCTION ul.grid_tree(p_app integer, p_dim text, p_spec jsonb, p_expanded jsonb, p_date date, p_tx bigint)
 RETURNS TABLE(code text, ord integer, depth integer, is_leaf boolean, has_children boolean, expanded boolean, parent text, leaves text[])
 LANGUAGE plpgsql
AS $function$
declare v_dim int; v_lt int; s text; fn text; arg text; v_top text[]; v_exp text; v_lv int := 0; m text[];
begin
  select d.dim_id into v_dim from ul.dim d where d.tenant_id = ul.t() and d.application_id = p_app and d.code = p_dim;
  if v_dim is null then raise exception 'no dimension %', p_dim; end if;
  select lt.link_type_id into v_lt from ul.link_type lt
   where lt.tenant_id = ul.t() and lt.semantic = 'hierarchy' and lt.from_dim_id = v_dim and lt.to_dim_id = v_dim
     and (lt.application_id is null or lt.application_id = p_app) and (p_spec->>'hierarchy' is null or lt.code = p_spec->>'hierarchy')
   -- with several hierarchies on one dimension and none named: the one with the most links in force, then by code
   order by (select count(*) from ul.link l where l.tenant_id = lt.tenant_id and l.link_type_id = lt.link_type_id and l.tx_to is null) desc, lt.code limit 1;
  if p_spec->>'hierarchy' is not null and v_lt is null then raise exception 'dimension % has no hierarchy %', p_dim, p_spec->>'hierarchy'; end if;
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

revoke all on function ul.grid_tree(p_app integer, p_dim text, p_spec jsonb, p_expanded jsonb, p_date date, p_tx bigint) from public;

grant execute on function ul.grid_tree(p_app integer, p_dim text, p_spec jsonb, p_expanded jsonb, p_date date, p_tx bigint) to public;

grant execute on function ul.grid_tree(p_app integer, p_dim text, p_spec jsonb, p_expanded jsonb, p_date date, p_tx bigint) to app;

grant execute on function ul.grid_tree(p_app integer, p_dim text, p_spec jsonb, p_expanded jsonb, p_date date, p_tx bigint) to ledger_owner;
