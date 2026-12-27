-- Decisions 154 to 156 (Pentatope's "Fix the three gaps", 2026-12-27 01:50): a cell saved empty is retracted, so it
-- reads missing again, never 0 (ledger.submit_grid; the read-conflict check moves into ul.cells_changed_after, shared
-- with ledger.submit_form); a form lists the rows and columns a person could fill (ledger.grid_view, with ul.line_unit
-- taken out of ul.api_line for the unit of an empty row); and every visible member names the totals it adds into, with
-- its weight, so the screen can preview a total before a save. Drafted by db/tools/migration_draft.py from a database
-- built from the baseline and 0002 to 0009 and a fresh build, then read. Like 0009, drafted again on top of decision
-- 134's 0008 when that lands.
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
  if 'Account' = any (v_tree) then
    select lt.link_type_id into v_lt from ul.link_type lt join ul.dim dd on dd.tenant_id = lt.tenant_id and dd.dim_id = lt.from_dim_id
     where lt.tenant_id = b.tenant_id and lt.semantic = 'hierarchy' and lt.to_dim_id = lt.from_dim_id and dd.application_id = b.application_id and dd.code = 'Account'
       and (spec->'Account'->>'hierarchy' is null or lt.code = spec->'Account'->>'hierarchy')
     order by (select count(*) from ul.link l where l.tenant_id = lt.tenant_id and l.link_type_id = lt.link_type_id and l.tx_to is null) desc, lt.code limit 1;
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

CREATE OR REPLACE FUNCTION ledger.submit_form(p_request uuid, p_grid text, p_cells jsonb, p_read_at bigint DEFAULT NULL::bigint)
 RETURNS bigint
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'ul', 'pg_temp'
AS $function$
declare b ul.login_binding := ul.bind_login(); g jsonb; x jsonb; lines jsonb := '[]'; i int := 0;
        f ul.claim; v_tx bigint; v_bad text[] := '{}'; v_newest bigint; v_caller text := current_setting('ul.clearance', true);
begin
  select body into g from ul.definition where tenant_id = b.tenant_id and application_id = b.application_id and kind = 'grid' and code = p_grid
     and status = 'active' and tx_to is null;
  if g is null or g->'writable' is null then raise exception 'no form %', p_grid; end if;
  perform ul.check_cells_cap(p_cells, 'cells');
  for x in select * from jsonb_array_elements(p_cells) loop
    i := i + 1;
    if not (g->'writable'->'accounts') ? (x->>'account') then
      raise exception 'cell %: account % is not writable in form % (writable: %)', i, x->>'account', p_grid, g->'writable'->'accounts'; end if;
    if not (g->'scenarios') ? (x->>'scenario') then raise exception 'cell %: scenario % is not in form %', i, x->>'scenario', p_grid; end if;
    lines := lines || jsonb_build_array(x || jsonb_build_object('model', g->'writable'->>'model'));
  end loop;
  if p_read_at is not null and not exists (select 1 from ul.receipt r where r.tenant_id = b.tenant_id and r.request_id = p_request) then
    -- decision 107: the cells are locked before they are checked, so nothing can land between the check and the write
    perform ul.lock_edit_keys(ul.edit_keys(b.tenant_id, b.application_id, lines));
    if p_read_at > (select coalesce(max(l.tx), 0) from ul.commit_log l where l.tenant_id = b.tenant_id) then
      raise exception 'read_at %: no such commit', p_read_at; end if;
    -- every claim at the cell counts, whatever its sensitivity: a hidden change still changes the total the person saw
    perform set_config('ul.clearance', 'restricted', true);
    select array_agg(format('cell %s (commit %s)', q.i, q.tx) order by q.i), max(q.tx) into v_bad, v_newest
      from ul.cells_changed_after(b.application_id, p_read_at, lines) q;
    v_bad := coalesce(v_bad, '{}');
    perform set_config('ul.clearance', v_caller, true);
    if cardinality(v_bad) > 0 then
      raise exception 'conflict: % changed after commit %, the one this form was read at; nothing was saved: read the form again at commit % or later',
        array_to_string(v_bad, ', '), p_read_at, v_newest
        using errcode = 'UL409', detail = jsonb_build_object('cells', v_bad, 'read_at', p_read_at, 'newest_tx', v_newest)::text; end if;
  end if;
  return ledger.submit(p_request, 'input', lines);
end $function$;

CREATE OR REPLACE FUNCTION ledger.submit_grid(p_request uuid, p_grid text, p_cells jsonb, p_read_at bigint DEFAULT NULL::bigint, p_context jsonb DEFAULT '{}'::jsonb)
 RETURNS bigint
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'ul', 'pg_temp'
AS $function$
declare b ul.login_binding := ul.bind_login(); g jsonb; x jsonb; i int := 0; k jsonb; lines jsonb := '[]'; map int[] := '{}';
        clears jsonb := '[]'; cmap int[] := '{}'; ids jsonb := '[]'; v_req2 uuid := md5(p_request::text || ':clear')::uuid;
        v_sc text; v_per text; v_ent text; v_acc text; v_dims jsonb; v_new numeric; v_old numeric; v_tx bigint; v_tx2 bigint;
        msg text; st text; m text[]; f ul.claim; v_mine bigint[]; v_all int; v_seen int; v_other int; v_caller text := current_setting('ul.clearance', true);
        v_bad text[]; v_newest bigint;
begin
  select body into g from ul.definition where tenant_id = b.tenant_id and application_id = b.application_id and kind = 'grid' and code = p_grid
     and status = 'active' and tx_to is null;
  if g is null then raise exception 'no grid %', p_grid; end if;
  if not g ? 'writable' then raise exception 'grid % is not a form', p_grid; end if;
  -- a retry of a save already made returns its commit (decision 54)
  select max(r.tx) into v_tx from ul.receipt r where r.tenant_id = b.tenant_id and r.request_id in (p_request, v_req2);
  if v_tx is not null then return v_tx; end if;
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
    v_dims := k - 'Scenario' - 'Period' - 'Entity' - 'Account' - 'Unit' - 'Variance';
    select sum(z.amount) into v_old from ledger.grid(v_sc, v_per, v_per,
       (select jsonb_object_agg(e.key, jsonb_build_array(e.value)) from jsonb_each(k - 'Scenario' - 'Period' - 'Unit' - 'Variance') e), p_read_at) z;
    if jsonb_typeof(x->'value') = 'null' then
      -- decision 154: empty. Nothing at the cell: already empty
      if v_old is null then continue; end if;
      clears := clears || jsonb_build_array(jsonb_build_object('scenario', v_sc, 'period', v_per, 'entity', v_ent, 'account', v_acc, 'dims', v_dims));
      cmap := cmap || i;
      continue;
    end if;
    v_new := (x->>'value')::numeric;
    -- unchanged; a 0 typed into an empty cell books nothing either (a claim is never 0)
    if v_new = coalesce(v_old, 0) then continue; end if;
    lines := lines || jsonb_build_array(jsonb_build_object('scenario', v_sc, 'period', v_per, 'entity', v_ent, 'account', v_acc, 'dims', v_dims,
                                                           'amount', v_new - coalesce(v_old, 0)));
    map := map || i;
  end loop;
  if jsonb_array_length(lines) = 0 and jsonb_array_length(clears) = 0 then raise exception 'nothing changed: every cell already holds the value sent'; end if;
  -- decision 154: the claims each cleared cell retracts, checked before anything is written
  if jsonb_array_length(clears) > 0 then
    perform ul.lock_edit_keys(ul.edit_keys(b.tenant_id, b.application_id, clears || '[]'));
    if p_read_at is not null then
      perform set_config('ul.clearance', 'restricted', true);
      select array_agg(format('cell %s (commit %s)', cmap[q.i], q.tx) order by q.i), max(q.tx) into v_bad, v_newest
        from ul.cells_changed_after(b.application_id, p_read_at, clears) q;
      perform set_config('ul.clearance', v_caller, true);
      if cardinality(v_bad) > 0 then
        raise exception 'conflict: % changed after commit %, the one this form was read at; nothing was saved: read the form again at commit % or later',
          array_to_string(v_bad, ', '), p_read_at, v_newest
          using errcode = 'UL409', detail = jsonb_build_object('cells', v_bad, 'read_at', p_read_at, 'newest_tx', v_newest)::text; end if;
    end if;
    i := 0;
    for x in select * from jsonb_array_elements(clears) loop
      i := i + 1;
      f := ul.api_line(b.application_id, x || '{"amount": 1}', 'O_LEDGER');
      -- every live claim at the cell, whatever the caller may read; then those this form's input may retract
      perform set_config('ul.clearance', 'restricted', true);
      select count(*), array_agg(c.claim_id) filter (where c.kind in ('input', 'spread', 'driver', 'override') and c.journal_id is null
                                                       and c.model_id = (select mm.model_id from ul.model mm where mm.tenant_id = b.tenant_id
                                                                         and mm.application_id = b.application_id and mm.code = g->'writable'->>'model')),
             count(*) filter (where not (c.kind in ('input', 'spread', 'driver', 'override') and c.journal_id is null
                                         and c.model_id = (select mm.model_id from ul.model mm where mm.tenant_id = b.tenant_id
                                                           and mm.application_id = b.application_id and mm.code = g->'writable'->>'model')))
        into v_all, v_mine, v_other
        from ul.claim c
       where c.tenant_id = b.tenant_id and c.scenario_id = f.scenario_id and c.period_id = f.period_id and c.entity_id = f.entity_id
         and c.account_id = f.account_id and c.workspace_id is null
         and (f.counterparty_id is null or c.counterparty_id = f.counterparty_id)
         and (f.d1 is null or c.d1 = f.d1) and (f.d2 is null or c.d2 = f.d2) and (f.d3 is null or c.d3 = f.d3) and (f.d4 is null or c.d4 = f.d4)
         and (f.d5 is null or c.d5 = f.d5) and (f.d6 is null or c.d6 = f.d6) and (f.d7 is null or c.d7 = f.d7) and (f.d8 is null or c.d8 = f.d8)
         and (f.d9 is null or c.d9 = f.d9) and (f.d10 is null or c.d10 = f.d10)
         and not exists (select 1 from ul.claim_retraction r where r.tenant_id = c.tenant_id and r.scenario_class = c.scenario_class
                         and r.fiscal_year = c.fiscal_year and r.claim_id = c.claim_id);
      perform set_config('ul.clearance', v_caller, true);
      select count(*) into v_seen from ul.claim c where c.tenant_id = b.tenant_id and c.claim_id = any (coalesce(v_mine, '{}'));
      if v_other > 0 then
        raise exception 'cell %: it also holds numbers not typed into this form (a load, a journal, a rule or another model''s input), so it cannot be made empty; type 0 to offset them instead', cmap[i]; end if;
      if v_seen < cardinality(coalesce(v_mine, '{}')) then
        raise exception 'cell %: it holds detail you are not cleared for, so it cannot be made empty', cmap[i]; end if;
      ids := ids || coalesce((select jsonb_agg(jsonb_build_object('claim_id', y, 'reason', 'cleared in grid ' || p_grid)) from unnest(v_mine) y), '[]');
    end loop;
  end if;
  begin
    if jsonb_array_length(lines) > 0 then v_tx := ledger.submit_form(p_request, p_grid, lines, p_read_at); end if;
  exception when others then
    get stacked diagnostics msg = message_text, st = returned_sqlstate;
    -- the refusal names a line of the booking; name the cell of this request instead
    m := regexp_match(msg, '\m(cell|line) (\d+)\M');
    if m is not null and m[2]::int <= cardinality(map) then
      msg := regexp_replace(msg, '\m(cell|line) ' || m[2] || '\M', 'cell ' || map[m[2]::int]);
    end if;
    raise exception using errcode = st, message = msg;
  end;
  if jsonb_array_length(ids) > 0 then v_tx2 := ledger.submit(v_req2, 'retract', ids); end if;
  return greatest(v_tx, v_tx2);
end $function$;

CREATE OR REPLACE FUNCTION ul.api_line(p_app integer, p_line jsonb, p_default_origin text, p_cell_value boolean DEFAULT false)
 RETURNS ul.claim
 LANGUAGE plpgsql
 STABLE
AS $function$
declare f ul.claim; d record; k text; v text; mem int; meas text; cur text;
begin
  if jsonb_typeof(p_line) <> 'object' then raise exception 'a line is an object'; end if;
  if p_cell_value then p_line := p_line || '{"amount": 1}'; end if;
  if jsonb_typeof(p_line->'amount') <> 'number' or (p_line->>'amount')::numeric <> trunc((p_line->>'amount')::numeric)
     or (p_line->>'amount')::numeric = 0 then
    raise exception 'a line needs a non-zero integer amount in minor units'; end if;
  f.tenant_id := ul.t(); f.application_id := p_app; f.amount := (p_line->>'amount')::bigint;
  select s.scenario_id, s.scenario_class into f.scenario_id, f.scenario_class from ul.scenario s
   where s.tenant_id = ul.t() and s.application_id = p_app and s.code = p_line->>'scenario';
  if f.scenario_id is null then raise exception 'no scenario %', p_line->>'scenario'; end if;
  select p.period_id, p.fiscal_year into f.period_id, f.fiscal_year from ul.period p join ul.application a on a.tenant_id = p.tenant_id and a.calendar_id = p.calendar_id
   where p.tenant_id = ul.t() and a.application_id = p_app and p.label = p_line->>'period' and p.grain = 'period';
  if f.period_id is null then raise exception 'no period %', p_line->>'period'; end if;
  if p_line ? 'model' then
    -- decision 75: a line may name the component model it is typed into (Workforce, Revenue ...); the claim trigger then
    -- checks that the model holds the account as input
    select m.model_id into f.model_id from ul.model m where m.tenant_id = ul.t() and m.application_id = p_app and m.code = p_line->>'model';
    if f.model_id is null then raise exception 'no model %', p_line->>'model'; end if;
  else
    select m.model_id into f.model_id from ul.model m where m.tenant_id = ul.t() and m.application_id = p_app
     order by (m.kind = case when f.scenario_class = 'actual' then 'close' else 'plan' end) desc, m.model_id limit 1;
  end if;
  for d in select dd.dim_id, dd.code, dd.role, dd.slot from ul.dim dd where dd.tenant_id = ul.t() and dd.application_id = p_app and dd.role <> 'derived' loop
    v := case d.role when 'entity' then p_line->>'entity' when 'account' then p_line->>'account'
                     when 'flow' then coalesce(p_line->>'flow', 'F_MVT') when 'origin' then coalesce(p_line->>'origin', p_default_origin)
                     when 'counterparty' then p_line->>'counterparty' when 'book' then p_line->>'book'
                     else p_line->'dims'->>d.code end;
    if v is null then continue; end if;
    select member_id into mem from ul.member where tenant_id = ul.t() and dim_id = d.dim_id and code = v;
    if mem is null then raise exception 'no member % in %', v, d.code; end if;
    case d.role
      when 'entity' then f.entity_id := mem; when 'account' then f.account_id := mem; when 'flow' then f.flow_id := mem;
      when 'origin' then f.origin_id := mem; when 'counterparty' then f.counterparty_id := mem; when 'book' then f.book_id := mem;
      else case d.slot when 1 then f.d1 := mem; when 2 then f.d2 := mem; when 3 then f.d3 := mem;
                       when 4 then f.d4 := mem; when 5 then f.d5 := mem; when 6 then f.d6 := mem;
                       when 7 then f.d7 := mem; when 8 then f.d8 := mem; when 9 then f.d9 := mem; when 10 then f.d10 := mem; end case;
    end case;
  end loop;
  for k in select jsonb_object_keys(coalesce(p_line->'dims', '{}')) loop
    if not exists (select 1 from ul.dim where tenant_id = ul.t() and application_id = p_app and code = k and role = 'custom') then
      raise exception 'no booked dimension %', k; end if;
  end loop;
  if num_nonnulls(f.entity_id, f.account_id, f.flow_id, f.origin_id) < 4 then raise exception 'a line needs entity, account, flow and origin'; end if;
  if p_cell_value then f.amount := null; return f; end if;
  select m.measure_type into meas from ul.member m where m.tenant_id = ul.t() and m.member_id = f.account_id;
  if meas in ('none', 'text', 'date', 'list') then raise exception 'account % holds no amounts', p_line->>'account'; end if;
  cur := ul.line_unit(f.entity_id, f.account_id);   -- a price (money per unit, decision 76) is in the entity's currency too
  if p_line ? 'unit' and p_line->>'unit' is distinct from cur then raise exception 'unit % is not the account''s unit %', p_line->>'unit', cur; end if;
  select unit_id into f.unit_id from ul.unit where tenant_id = ul.t() and code = cur;
  if f.unit_id is null then raise exception 'no unit for this line'; end if;
  return f;
end $function$;

CREATE OR REPLACE FUNCTION ul.cells_changed_after(p_app integer, p_read_at bigint, p_lines jsonb)
 RETURNS TABLE(i integer, tx bigint)
 LANGUAGE plpgsql
 STABLE
AS $function$
declare x jsonb; f ul.claim; n int := 0; v bigint;
begin
  for x in select * from jsonb_array_elements(p_lines) loop
    n := n + 1;
    f := ul.api_line(p_app, x || '{"amount": 1}', 'O_LEDGER');
    select max(t) into v from (
        select c.tx t from ul.claim c
        where c.tenant_id = ul.t() and c.scenario_id = f.scenario_id and c.period_id = f.period_id and c.entity_id = f.entity_id
          and c.account_id = f.account_id and c.workspace_id is null and c.tx > p_read_at
          and (f.counterparty_id is null or c.counterparty_id = f.counterparty_id)
          and (f.d1 is null or c.d1 = f.d1) and (f.d2 is null or c.d2 = f.d2) and (f.d3 is null or c.d3 = f.d3) and (f.d4 is null or c.d4 = f.d4)
          and (f.d5 is null or c.d5 = f.d5) and (f.d6 is null or c.d6 = f.d6) and (f.d7 is null or c.d7 = f.d7) and (f.d8 is null or c.d8 = f.d8)
          and (f.d9 is null or c.d9 = f.d9) and (f.d10 is null or c.d10 = f.d10)
        union all
        select r.tx from ul.claim_retraction r join ul.claim c on c.tenant_id = r.tenant_id and c.scenario_class = r.scenario_class
          and c.fiscal_year = r.fiscal_year and c.claim_id = r.claim_id
        where r.tenant_id = ul.t() and r.tx > p_read_at and c.scenario_id = f.scenario_id and c.period_id = f.period_id
          and c.entity_id = f.entity_id and c.account_id = f.account_id and c.workspace_id is null
          and (f.counterparty_id is null or c.counterparty_id = f.counterparty_id)
          and (f.d1 is null or c.d1 = f.d1) and (f.d2 is null or c.d2 = f.d2) and (f.d3 is null or c.d3 = f.d3) and (f.d4 is null or c.d4 = f.d4)
          and (f.d5 is null or c.d5 = f.d5) and (f.d6 is null or c.d6 = f.d6) and (f.d7 is null or c.d7 = f.d7) and (f.d8 is null or c.d8 = f.d8)
          and (f.d9 is null or c.d9 = f.d9) and (f.d10 is null or c.d10 = f.d10)) q;
    if v is not null then i := n; tx := v; return next; end if;
  end loop;
end $function$;

revoke all on function ul.cells_changed_after(p_app integer, p_read_at bigint, p_lines jsonb) from public;

grant execute on function ul.cells_changed_after(p_app integer, p_read_at bigint, p_lines jsonb) to public;

grant execute on function ul.cells_changed_after(p_app integer, p_read_at bigint, p_lines jsonb) to app;

grant execute on function ul.cells_changed_after(p_app integer, p_read_at bigint, p_lines jsonb) to ledger_owner;

CREATE OR REPLACE FUNCTION ul.line_unit(p_entity integer, p_account integer)
 RETURNS text
 LANGUAGE sql
 STABLE
AS $function$
  select case when m.measure_type in ('money', 'price') then
                (select v2.value #>> '{}' from ul.member_attr v2 join ul.attr_definition ad on ad.tenant_id = v2.tenant_id and ad.attr_id = v2.attr_id and ad.code = 'currency'
                  where v2.tenant_id = ul.t() and v2.member_id = p_entity and v2.tx_to is null)
              when m.measure_type in ('none', 'text', 'date', 'list') then null
              else (select u.code from ul.unit u where u.tenant_id = m.tenant_id and u.unit_id = m.default_unit_id) end
  from ul.member m where m.tenant_id = ul.t() and m.member_id = p_account $function$;

revoke all on function ul.line_unit(p_entity integer, p_account integer) from public;

grant execute on function ul.line_unit(p_entity integer, p_account integer) to public;

grant execute on function ul.line_unit(p_entity integer, p_account integer) to app;

grant execute on function ul.line_unit(p_entity integer, p_account integer) to ledger_owner;
