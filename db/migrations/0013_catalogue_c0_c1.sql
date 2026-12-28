-- Decisions 195, 197 (its first part), 198 and 199: the metadata catalogue's steps C0 and C1 (section 12 item 91;
-- Pentatope's "Build C0 and C1", 2026-12-28 20:17 UTC). application and model keep their earlier versions in
-- catalogue_version; model_dimension gets both clocks; a member's measure type, default unit and default rollup become
-- dated platform attributes (attr_definition with no dimension) read through ul.member_prop; definition bodies are
-- checked against their kind's json_schema; change_item on change_set is the one change pipeline, with the catalogue
-- guard, the stale-item check (UL409) and the rebase. Tables, columns and grants written by hand (row security and
-- its policy come with the table, as for every tenant table); functions,
-- triggers and indexes from a fresh build's definitions (db/tools/migration_draft.py), checked by
-- scripts/check_migrations.sh.
set search_path = ul, public;
alter table change_set drop constraint change_set_kind_check;
alter table change_set add constraint change_set_kind_check
  check (kind in ('reorg','acquisition','disposal','reclass','ownership','structure','merger','plan_exception',
                  'catalogue','model','onboarding','vendor_upgrade','promotion'));
create table change_item (
  tenant_id uuid not null, change_set_id uuid not null, item_no int not null,
  kind text not null check (kind in ('application','model','model_dimension','member','member_prop','attribute',
                                     'attr_definition','member_state','definition','link')),
  op text not null check (op in ('add','set','end','activate')),
  object_key jsonb not null, after jsonb, before jsonb, base_tx bigint,
  validation jsonb not null default '{"ok": true}',
  reason text, author_id uuid not null, staged_tx bigint not null,
  primary key (tenant_id, change_set_id, item_no),
  foreign key (tenant_id, change_set_id) references change_set,
  foreign key (tenant_id, author_id) references principal,
  foreign key (tenant_id, staged_tx) references commit_log);
alter table application add column tx_from bigint default nullif(current_setting('ul.tx', true), '')::bigint;
alter table model add column tx_from bigint default nullif(current_setting('ul.tx', true), '')::bigint;
create table catalogue_version (
  tenant_id uuid not null, kind text not null check (kind in ('application','model')), object_id int not null,
  row jsonb not null, tx_from bigint, tx_to bigint not null,
  primary key (tenant_id, kind, object_id, tx_to),
  foreign key (tenant_id, tx_to) references commit_log);
alter table model_dimension drop constraint model_dimension_pkey;
alter table model_dimension
  add column valid daterange not null default '(,)',
  add column tx_from bigint not null default nullif(current_setting('ul.tx', true), '')::bigint,
  add column tx_to bigint,
  add column tx int8range generated always as (int8range(tx_from, tx_to)) stored,
  add foreign key (tenant_id, tx_from) references commit_log,
  add exclude using gist (tenant_id with =, model_id with =, dim_id with =, valid with &&, tx with &&);
alter table attr_definition alter column dim_id drop not null;
do $$ declare t text; begin
  foreach t in array array['change_item', 'catalogue_version'] loop
    execute format('grant select, insert, update, delete on ul.%I to app', t);
    execute format('grant select on ul.%I to ledger_owner', t);
  end loop; end $$;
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

CREATE OR REPLACE FUNCTION ledger.submit_cells(p_request uuid, p_cells jsonb)
 RETURNS bigint
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'ul', 'pg_temp'
AS $function$
declare b ul.login_binding := ul.bind_login(); v_kind text; v_body jsonb; prev record; n bigint; x jsonb; f ul.claim; meas text; lst uuid;
        i int := 0; vt text; vd date; vl text; cv record; v_bad bigint; cnstr text;
begin
  if p_request is null or jsonb_typeof(p_cells) is distinct from 'array' or jsonb_array_length(p_cells) = 0 then
    raise exception 'submit_cells needs a request id and a non-empty array of cells'; end if;
  perform ul.check_cells_cap(p_cells, 'cells');
  select p.kind into v_kind from ul.principal p where p.tenant_id = b.tenant_id and p.principal_id = b.principal_id;
  if v_kind = 'agent' then raise exception 'an AI agent may only propose' using errcode = 'UL403'; end if;
  v_body := jsonb_build_object('op', 'cells', 'lines', p_cells, 'request', p_request);
  select r.body, r.tx, l.actor_id into prev from ul.receipt r join ul.commit_log l on l.tenant_id = r.tenant_id and l.tx = r.tx
   where r.tenant_id = b.tenant_id and r.request_id = p_request;
  if found then
    if prev.body is distinct from v_body or prev.actor_id <> b.principal_id then
      raise exception 'request % was already used for another submission', p_request using errcode = 'UL422'; end if;
    return prev.tx;
  end if;
  begin
    n := ul.begin_commit(b.principal_id, 'input', sha256(jsonb_send(v_body)));
    perform set_config('ul.tx', n::text, true);
    insert into ul.receipt values (b.tenant_id, p_request, n, v_body);
    -- decision 107: a second save of the same cell waits, then closes the value the first wrote (it used to fail on the
    -- exclusion constraint)
    perform ul.lock_edit_keys(ul.edit_keys(b.tenant_id, b.application_id, p_cells, true));
    perform ul.combo_lines_reset();
    for x in select * from jsonb_array_elements(p_cells) loop
      i := i + 1;
      if (x ? 'amount') then raise exception 'cell %: a number is booked through ledger.submit, not as a cell value', i; end if;
      f := ul.api_line(b.application_id, x, 'O_LEDGER', true);
      select ul.member_prop(m.member_id, 'measure_type'), m.list_definition_id into meas, lst from ul.member m where m.tenant_id = b.tenant_id and m.member_id = f.account_id;
      if meas not in ('text', 'date', 'list') then raise exception 'cell %: account % holds amounts, not text, dates or list values', i, x->>'account'; end if;
      if f.scenario_class = 'actual' then raise exception 'cell %: an actual is loaded, never typed', i; end if;
      if not ul.scope_covers(current_setting('ul.entity_write_scope', true), f.entity_id) then
        if ul.scope_covers(current_setting('ul.entity_scope', true), f.entity_id) then raise exception 'entity % is read-only for the caller', x->>'entity' using errcode = 'UL403', detail = jsonb_build_object('cell', i)::text; end if;
        raise exception 'entity % is outside the caller''s scope', x->>'entity' using errcode = 'UL403', detail = jsonb_build_object('cell', i)::text; end if;
      if not ul.cleared(ul.line_sensitivity(f)) then raise exception 'the caller is not cleared for the grain of cell %', i using errcode = 'UL403', detail = jsonb_build_object('cell', i)::text; end if;
      if exists (select 1 from ul.data_lock l where l.tenant_id = b.tenant_id and l.scenario_id = f.scenario_id and l.period_id = f.period_id
                  and (l.entity_id is null or l.entity_id = f.entity_id) and l.tx_to is null and l.level in ('all', 'input')) then
        raise exception 'cell %: scenario % period % entity % is locked', i, x->>'scenario', x->>'period', x->>'entity' using errcode = 'UL423', detail = jsonb_build_object('cell', i)::text; end if;
      vt := null; vd := null; vl := null;
      if coalesce((x->>'clear')::bool, false) then
        if num_nonnulls(x->'text', x->'date', x->'list') > 0 then raise exception 'cell %: a cleared cell carries no value', i; end if;
      else
        if num_nonnulls(x->'text', x->'date', x->'list') <> 1 or not x ? meas then
          raise exception 'cell %: account % takes one % value', i, x->>'account', meas; end if;
        if meas = 'text' then vt := x->>'text'; if length(vt) > 4000 then raise exception 'cell %: text is at most 4,000 characters', i; end if;
        elsif meas = 'date' then begin vd := (x->>'date')::date; exception when others then raise exception 'cell %: % is not a date (YYYY-MM-DD)', i, x->>'date'; end;
        else vl := x->>'list';
          if not exists (select 1 from ul.definition d, jsonb_array_elements(coalesce(d.body->'values', '[]')) v
                         where d.tenant_id = b.tenant_id and d.definition_id = lst and coalesce(v->>'code', v #>> '{}') = vl) then
            raise exception 'cell %: % is not a value of the account''s list', i, vl; end if;
        end if;
      end if;
      insert into _combo_lines values (i, b.application_id, f.period_id, f.entity_id, f.account_id, f.counterparty_id, f.book_id,
                                       f.d1, f.d2, f.d3, f.d4, f.d5, f.d6, f.d7, f.d8, f.d9, f.d10);
      update ul.cell_value c set tx_to = n
      where c.tenant_id = b.tenant_id and c.scenario_id = f.scenario_id and c.period_id = f.period_id and c.entity_id = f.entity_id
        and c.account_id = f.account_id and c.workspace_id is null and c.tx_to is null
        and (c.d1, c.d2, c.d3, c.d4, c.d5, c.d6, c.d7, c.d8, c.d9, c.d10) is not distinct from (f.d1, f.d2, f.d3, f.d4, f.d5, f.d6, f.d7, f.d8, f.d9, f.d10);
      if vt is not null or vd is not null or vl is not null then
        insert into ul.cell_value (tenant_id, scenario_id, period_id, entity_id, account_id, d1, d2, d3, d4, d5, d6, d7, d8, d9, d10,
                                   value_text, value_date, value_list, tx_from)
        values (b.tenant_id, f.scenario_id, f.period_id, f.entity_id, f.account_id, f.d1, f.d2, f.d3, f.d4, f.d5, f.d6, f.d7, f.d8, f.d9, f.d10,
                vt, vd, vl, n);
      end if;
    end loop;
    select count(*) into v_bad from ul.combination_violations();
    if v_bad > 0 then
      select * into cv from _combo_v z order by z.n, z.rule limit 1;
      raise exception '%', format('cell %s: ', cv.n) || ul.combination_message(cv.rule, cv.from_member, cv.to_member, cv.period_id, cv.reason, cv.allowed, cv.exception_types)
        using errcode = 'check_violation';
    end if;
    return n;
  exception when unique_violation then
    get stacked diagnostics cnstr = constraint_name;
    if cnstr <> 'receipt_pkey' then raise; end if;
    select r.body, r.tx, l.actor_id into prev from ul.receipt r join ul.commit_log l on l.tenant_id = r.tenant_id and l.tx = r.tx
     where r.tenant_id = b.tenant_id and r.request_id = p_request;
    if prev.body is distinct from v_body or prev.actor_id <> b.principal_id then
      raise exception 'request % was already used for another submission', p_request using errcode = 'UL422'; end if;
    return prev.tx;
  end;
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
  meas := ul.member_prop(f.account_id, 'measure_type');
  if meas in ('none', 'text', 'date', 'list') then raise exception 'account % holds no amounts', p_line->>'account'; end if;
  cur := ul.line_unit(f.entity_id, f.account_id);   -- a price (money per unit, decision 76) is in the entity's currency too
  if p_line ? 'unit' and p_line->>'unit' is distinct from cur then raise exception 'unit % is not the account''s unit %', p_line->>'unit', cur; end if;
  select unit_id into f.unit_id from ul.unit where tenant_id = ul.t() and code = cur;
  if f.unit_id is null then raise exception 'no unit for this line'; end if;
  return f;
end $function$;

CREATE OR REPLACE FUNCTION ul.catalogue_guard()
 RETURNS trigger
 LANGUAGE plpgsql
AS $function$
declare live bigint; cs uuid; st text; r jsonb := to_jsonb(coalesce(new, old));
begin
  if tg_table_name = 'definition' then
    if not ((r->>'status') = 'active' and (tg_op = 'INSERT' or (to_jsonb(old)->>'status') <> 'active')) then return new; end if;
  end if;
  select live_from_tx into live from ul.tenant where tenant_id = (r->>'tenant_id')::uuid;
  if live is null then return coalesce(new, old); end if;
  cs := nullif(current_setting('ul.cs_applying', true), '')::uuid;
  if cs is not null then
    select status into st from ul.change_set where tenant_id = (r->>'tenant_id')::uuid and change_set_id = cs;
    if st = 'approved' then return coalesce(new, old); end if;
  end if;
  raise exception '% changes only through an approved change set once the tenant is live (decision 198): stage it with ul.ci_stage', tg_table_name
    using errcode = 'UL403';
end $function$;

revoke all on function ul.catalogue_guard() from public;

grant execute on function ul.catalogue_guard() to public;

grant execute on function ul.catalogue_guard() to app;

grant execute on function ul.catalogue_guard() to ledger_owner;

CREATE OR REPLACE FUNCTION ul.catalogue_row_at(p_kind text, p_id integer, p_tx bigint DEFAULT NULL::bigint)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE
AS $function$
declare cur jsonb; v jsonb;
begin
  if p_kind = 'application' then
    select to_jsonb(a) into cur from ul.application a where a.tenant_id = ul.t() and a.application_id = p_id;
  else
    select to_jsonb(m) into cur from ul.model m where m.tenant_id = ul.t() and m.model_id = p_id;
  end if;
  if cur is null or p_tx is null or coalesce((cur->>'tx_from')::bigint, 0) <= p_tx then return cur; end if;
  select v2.row || jsonb_build_object('tx_from', v2.tx_from) into v from ul.catalogue_version v2
  where v2.tenant_id = ul.t() and v2.kind = p_kind and v2.object_id = p_id and v2.tx_to > p_tx
    and coalesce(v2.tx_from, 0) <= p_tx
  order by v2.tx_to limit 1;
  return v;
end $function$;

revoke all on function ul.catalogue_row_at(p_kind text, p_id integer, p_tx bigint) from public;

grant execute on function ul.catalogue_row_at(p_kind text, p_id integer, p_tx bigint) to public;

grant execute on function ul.catalogue_row_at(p_kind text, p_id integer, p_tx bigint) to app;

grant execute on function ul.catalogue_row_at(p_kind text, p_id integer, p_tx bigint) to ledger_owner;

CREATE OR REPLACE FUNCTION ul.catalogue_versioned()
 RETURNS trigger
 LANGUAGE plpgsql
AS $function$
declare t bigint := nullif(current_setting('ul.tx', true), '')::bigint; k text := tg_table_name; o jsonb; n jsonb;
begin
  if tg_op = 'DELETE' then raise exception '% rows are never deleted; retire the object instead', k; end if;
  o := to_jsonb(old) - 'tx_from'; n := to_jsonb(new) - 'tx_from';
  if k = 'application' then
    if (o - 'name' - 'calendar_id' - 'reporting_unit_id') <> (n - 'name' - 'calendar_id' - 'reporting_unit_id') then
      raise exception 'an application''s id and code never change'; end if;
  elsif (o - 'kind') <> (n - 'kind') then
    raise exception 'a model''s id, application and code never change';
  end if;
  if o = n and new.tx_from is not distinct from old.tx_from then return new; end if;
  if t is null then raise exception 'a change to % belongs to a commit, and none is open', k; end if;
  if new.tx_from is distinct from t or t <= coalesce(old.tx_from, 0) then
    raise exception 'a new version of % is written at the open commit (tx_from = %)', k, t; end if;
  insert into ul.catalogue_version (tenant_id, kind, object_id, row, tx_from, tx_to)
  values (old.tenant_id, k, case k when 'application' then (o->>'application_id')::int else (o->>'model_id')::int end, o, old.tx_from, t);
  return new;
end $function$;

revoke all on function ul.catalogue_versioned() from public;

grant execute on function ul.catalogue_versioned() to public;

grant execute on function ul.catalogue_versioned() to app;

grant execute on function ul.catalogue_versioned() to ledger_owner;

CREATE OR REPLACE FUNCTION ul.change_item_draft()
 RETURNS trigger
 LANGUAGE plpgsql
AS $function$
declare st text; r ul.change_item;
begin
  r := case when tg_op = 'DELETE' then old else new end;
  select status into st from ul.change_set where tenant_id = r.tenant_id and change_set_id = r.change_set_id;
  if tg_op = 'UPDATE' then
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

revoke all on function ul.change_item_draft() from public;

grant execute on function ul.change_item_draft() to public;

grant execute on function ul.change_item_draft() to app;

grant execute on function ul.change_item_draft() to ledger_owner;

CREATE OR REPLACE FUNCTION ul.change_set_status()
 RETURNS trigger
 LANGUAGE plpgsql
AS $function$
declare ak text;
begin
  if (old.status, new.status) not in (('draft','submitted'),('submitted','draft'),('submitted','approved'),
      ('approved','applied'),('draft','withdrawn'),('submitted','withdrawn'),('approved','withdrawn'),('approved','submitted'))
     and old.status <> new.status then
    raise exception 'change set cannot go from % to %', old.status, new.status; end if;
  -- decision 199: only a rebase takes an approved change set back to submitted, and it clears the approval
  if (old.status, new.status) = ('approved','submitted') then
    if coalesce(current_setting('ul.cs_rebasing', true), '') <> new.change_set_id::text then
      raise exception 'an approved change set goes back to submitted only by a rebase'; end if;
    if num_nonnulls(new.approved_by, new.approved_tx, new.preview_hash) > 0 then
      raise exception 'a rebase clears the approval'; end if;
  elsif (old.approved_by, old.approved_tx, old.preview_hash) is distinct from (new.approved_by, new.approved_tx, new.preview_hash)
        and not (old.status = 'submitted' and new.status = 'approved' and old.approved_by is null) then
    raise exception 'the approval of a change set is set once, at approval';
  end if;
  if new.status = 'approved' and old.status <> 'approved' then
    select kind into ak from ul.principal where tenant_id = new.tenant_id and principal_id = new.approved_by;
    if ak = 'agent' then raise exception 'an AI agent cannot approve a structure change'; end if;
    if new.approved_by = old.created_by then raise exception 'the person who made a change set cannot approve it'; end if;
  end if;
  return new;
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

revoke all on function ul.ci_apply(p_item ul.change_item, p_t bigint) from public;

grant execute on function ul.ci_apply(p_item ul.change_item, p_t bigint) to public;

grant execute on function ul.ci_apply(p_item ul.change_item, p_t bigint) to app;

grant execute on function ul.ci_apply(p_item ul.change_item, p_t bigint) to ledger_owner;

CREATE OR REPLACE FUNCTION ul.ci_check(p_item ul.change_item)
 RETURNS void
 LANGUAGE plpgsql
AS $function$
declare app int; o record; who text;
begin
  if p_item.kind = 'link' and p_item.op = 'add' then return; end if;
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

revoke all on function ul.ci_check(p_item ul.change_item) from public;

grant execute on function ul.ci_check(p_item ul.change_item) to public;

grant execute on function ul.ci_check(p_item ul.change_item) to app;

grant execute on function ul.ci_check(p_item ul.change_item) to ledger_owner;

CREATE OR REPLACE FUNCTION ul.ci_object(p_app integer, p_kind text, p_key jsonb, OUT version bigint, OUT value jsonb)
 RETURNS record
 LANGUAGE plpgsql
 STABLE
AS $function$
declare mid int; did int; mdl int;
begin
  if p_kind in ('member', 'member_prop', 'attribute', 'member_state') then
    select m.member_id into mid from ul.member m join ul.dim d on d.tenant_id = m.tenant_id and d.dim_id = m.dim_id
    where m.tenant_id = ul.t() and d.application_id = p_app and d.code = p_key->>'dim' and m.code = p_key->>'code';
  end if;
  if p_kind = 'application' then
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
  elsif p_kind = 'link' then
    -- an ended link's version is its newest commit; a staged addition has none to go stale
    select greatest(o.tx_from, coalesce(o.tx_to, 0)), to_jsonb(o) - 'tenant_id' - 'tx' into version, value
    from ul.link s join ul.link o on o.tenant_id = s.tenant_id and o.link_id = s.ends_link_id
    where s.tenant_id = ul.t() and s.link_id = (p_key->>'staged_link')::bigint;
  end if;
end $function$;

revoke all on function ul.ci_object(p_app integer, p_kind text, p_key jsonb, OUT version bigint, OUT value jsonb) from public;

grant execute on function ul.ci_object(p_app integer, p_kind text, p_key jsonb, OUT version bigint, OUT value jsonb) to public;

grant execute on function ul.ci_object(p_app integer, p_kind text, p_key jsonb, OUT version bigint, OUT value jsonb) to app;

grant execute on function ul.ci_object(p_app integer, p_kind text, p_key jsonb, OUT version bigint, OUT value jsonb) to ledger_owner;

CREATE OR REPLACE FUNCTION ul.ci_stage(p_cs uuid, p_kind text, p_op text, p_key jsonb, p_after jsonb DEFAULT NULL::jsonb, p_reason text DEFAULT NULL::text, p_author uuid DEFAULT NULL::uuid)
 RETURNS integer
 LANGUAGE plpgsql
AS $function$
declare c ul.change_set; o record; n int;
begin
  c := ul.cs_draft(p_cs);
  if p_kind = 'link' then raise exception 'links are staged with ul.cs_add, ul.cs_end and ul.cs_move'; end if;
  if (p_kind, p_op) not in (('application','set'),('model','set'),('model_dimension','set'),('model_dimension','end'),('member','add'),
      ('member_prop','set'),('attribute','set'),('attribute','end'),('attr_definition','add'),('member_state','set'),('definition','activate')) then
    raise exception 'a % item cannot %', p_kind, p_op using errcode = 'UL422'; end if;
  o := ul.ci_object(c.application_id, p_kind, p_key);
  if p_op = 'add' and o.version is not null then
    raise exception '% % already exists', p_kind, p_key using errcode = 'UL422'; end if;
  -- a member's property, attribute or state names a member that exists, or one an earlier item of this set adds
  if p_kind in ('member_prop', 'attribute', 'member_state') and not exists (select 1 from ul.member m join ul.dim d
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
  insert into ul.change_item (tenant_id, change_set_id, item_no, kind, op, object_key, after, before, base_tx, reason, author_id, staged_tx)
  values (ul.t(), p_cs, n, p_kind, p_op, p_key, p_after, o.value, o.version, p_reason, coalesce(p_author, c.created_by),
          coalesce(nullif(current_setting('ul.tx', true), '')::bigint, c.created_tx));
  return n;
end $function$;

revoke all on function ul.ci_stage(p_cs uuid, p_kind text, p_op text, p_key jsonb, p_after jsonb, p_reason text, p_author uuid) from public;

grant execute on function ul.ci_stage(p_cs uuid, p_kind text, p_op text, p_key jsonb, p_after jsonb, p_reason text, p_author uuid) to public;

grant execute on function ul.ci_stage(p_cs uuid, p_kind text, p_op text, p_key jsonb, p_after jsonb, p_reason text, p_author uuid) to app;

grant execute on function ul.ci_stage(p_cs uuid, p_kind text, p_op text, p_key jsonb, p_after jsonb, p_reason text, p_author uuid) to ledger_owner;

CREATE OR REPLACE FUNCTION ul.ci_stage_link(p_cs uuid, p_link bigint)
 RETURNS integer
 LANGUAGE plpgsql
AS $function$
declare c ul.change_set; l ul.link; o record; n int;
begin
  c := ul.cs_draft(p_cs);
  select * into l from ul.link where tenant_id = ul.t() and link_id = p_link;
  o := ul.ci_object(c.application_id, 'link', jsonb_build_object('staged_link', p_link));
  select coalesce(max(item_no), 0) + 1 into n from ul.change_item where tenant_id = ul.t() and change_set_id = p_cs;
  insert into ul.change_item (tenant_id, change_set_id, item_no, kind, op, object_key, after, before, base_tx, author_id, staged_tx)
  values (ul.t(), p_cs, n, 'link', l.cs_op, jsonb_build_object('staged_link', p_link),
          to_jsonb(l) - 'tenant_id' - 'tx' - 'change_set_id', o.value, o.version, c.created_by,
          coalesce(nullif(current_setting('ul.tx', true), '')::bigint, c.created_tx));
  return n;
end $function$;

revoke all on function ul.ci_stage_link(p_cs uuid, p_link bigint) from public;

grant execute on function ul.ci_stage_link(p_cs uuid, p_link bigint) to public;

grant execute on function ul.ci_stage_link(p_cs uuid, p_link bigint) to app;

grant execute on function ul.ci_stage_link(p_cs uuid, p_link bigint) to ledger_owner;

CREATE OR REPLACE FUNCTION ul.cs_add(p_cs uuid, p_type text, p_from integer, p_to integer, p_weight numeric DEFAULT 1, p_props jsonb DEFAULT '{}'::jsonb, p_qualifier integer DEFAULT NULL::integer, p_to_principal uuid DEFAULT NULL::uuid, p_from_date date DEFAULT NULL::date, p_to_date date DEFAULT NULL::date)
 RETURNS bigint
 LANGUAGE plpgsql
AS $function$
declare c ul.change_set; id bigint;
begin
  c := ul.cs_draft(p_cs);
  insert into ul.link (tenant_id, link_type_id, from_member_id, qualifier_member_id, to_member_id, to_principal_id, weight, props,
                       valid, tx_from, change_set_id, cs_op)
  values (ul.t(), ul.lt(c.application_id, p_type), p_from, p_qualifier, p_to, p_to_principal, p_weight, p_props,
          daterange(coalesce(p_from_date, c.effective), p_to_date), c.created_tx, p_cs, 'add')
  returning link_id into id;
  perform ul.ci_stage_link(p_cs, id);          -- decision 198: a staged link is an item of the change set too
  return id;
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
  for ci in select * from ul.change_item i where i.tenant_id = ul.t() and i.change_set_id = p_cs order by i.item_no loop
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
  for ci in select * from ul.change_item i where i.tenant_id = ul.t() and i.change_set_id = p_cs and i.kind <> 'link' order by i.item_no loop
    perform ul.ci_apply(ci, t); end loop;
  update ul.change_set set status = 'applied', applied_tx = t where tenant_id = ul.t() and change_set_id = p_cs;
  perform set_config('ul.cs_applying', '', true);
  return t;
end $function$;

CREATE OR REPLACE FUNCTION ul.cs_end(p_cs uuid, p_link bigint)
 RETURNS bigint
 LANGUAGE plpgsql
AS $function$
declare c ul.change_set; l ul.link; id bigint;
begin
  c := ul.cs_draft(p_cs);
  select * into l from ul.link where tenant_id = ul.t() and link_id = p_link and change_set_id is null and tx_to is null;
  if not found then raise exception 'link % is not a current main-line link', p_link; end if;
  if not (l.valid @> c.effective) then raise exception 'link % is not valid on %', p_link, c.effective; end if;
  insert into ul.link (tenant_id, link_type_id, from_member_id, from_definition_id, qualifier_member_id, to_member_id, to_principal_id,
                       to_definition_id, weight, props, valid, tx_from, change_set_id, cs_op, ends_link_id)
  values (l.tenant_id, l.link_type_id, l.from_member_id, l.from_definition_id, l.qualifier_member_id, l.to_member_id, l.to_principal_id,
          l.to_definition_id, l.weight, l.props, daterange(c.effective, upper(l.valid)), c.created_tx, p_cs, 'end', p_link)
  returning link_id into id;
  perform ul.ci_stage_link(p_cs, id);
  return id;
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
    if i.kind = 'link' and i.op = 'add' then continue; end if;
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

revoke all on function ul.cs_rebase(p_cs uuid) from public;

grant execute on function ul.cs_rebase(p_cs uuid) to public;

grant execute on function ul.cs_rebase(p_cs uuid) to app;

grant execute on function ul.cs_rebase(p_cs uuid) to ledger_owner;

CREATE OR REPLACE FUNCTION ul.dated_set(p_table regclass, p_key jsonb, p_new jsonb, p_from date, p_t bigint)
 RETURNS integer
 LANGUAGE plpgsql
AS $function$
declare r jsonb; cols text; n int := 0; v daterange;
begin
  select string_agg(quote_ident(attname), ', ' order by attnum) into cols from pg_attribute
  where attrelid = p_table and attnum > 0 and not attisdropped and attgenerated = '';
  for r in execute format('select to_jsonb(x) from %s x where x.tenant_id = ul.t() and x.tx_to is null and x.valid && daterange($1, null)
                           and to_jsonb(x) @> $2', p_table) using p_from, p_key loop
    execute format('update %s x set tx_to = $1 where x.tenant_id = ul.t() and x.tx_to is null and to_jsonb(x) @> $2', p_table)
      using p_t, p_key || jsonb_build_object('tx_from', (r->>'tx_from')::bigint, 'valid', r->'valid');
    v := (r->>'valid')::daterange;
    if lower(v) is null or lower(v) < p_from then
      execute format('insert into %s (%s) select %s from jsonb_populate_record(null::%s, $1)', p_table, cols, cols, p_table)
        using r || jsonb_build_object('valid', daterange(lower(v), p_from)::text, 'tx_from', p_t, 'tx_to', null);
    end if;
    n := n + 1;
  end loop;
  if p_new is not null then
    execute format('insert into %s (%s) select %s from jsonb_populate_record(null::%s, $1)', p_table, cols, cols, p_table)
      using p_key || p_new || jsonb_build_object('tenant_id', ul.t(), 'valid', daterange(p_from, null)::text, 'tx_from', p_t, 'tx_to', null);
  end if;
  return n;
end $function$;

revoke all on function ul.dated_set(p_table regclass, p_key jsonb, p_new jsonb, p_from date, p_t bigint) from public;

grant execute on function ul.dated_set(p_table regclass, p_key jsonb, p_new jsonb, p_from date, p_t bigint) to public;

grant execute on function ul.dated_set(p_table regclass, p_key jsonb, p_new jsonb, p_from date, p_t bigint) to app;

grant execute on function ul.dated_set(p_table regclass, p_key jsonb, p_new jsonb, p_from date, p_t bigint) to ledger_owner;

CREATE OR REPLACE FUNCTION ul.definition_body_check()
 RETURNS trigger
 LANGUAGE plpgsql
AS $function$
declare sc jsonb; e text;
begin
  if new.kind = 'json_schema' or (tg_op = 'UPDATE' and new.body = old.body) then return new; end if;
  select s.body into sc from ul.definition s
  where s.tenant_id = new.tenant_id and s.kind = 'json_schema' and s.code = new.kind and s.status = 'active' and s.tx_to is null
  order by (s.version = new.schema_version) desc, (s.owner = 'tenant') desc, s.version desc limit 1;
  if sc is null then return new; end if;
  e := ul.json_check(coalesce(sc->'schema', sc), new.body);
  if e is not null then
    raise exception 'definition % % does not match the % schema: %', new.kind, new.code, new.kind, e using errcode = 'UL422'; end if;
  return new;
end $function$;

revoke all on function ul.definition_body_check() from public;

grant execute on function ul.definition_body_check() to public;

grant execute on function ul.definition_body_check() to app;

grant execute on function ul.definition_body_check() to ledger_owner;

CREATE OR REPLACE FUNCTION ul.json_check(p_schema jsonb, p_v jsonb, p_path text DEFAULT '$'::text)
 RETURNS text
 LANGUAGE plpgsql
 IMMUTABLE
AS $function$
declare k text; e text; t text; ts text[]; i int;
begin
  if p_schema ? 'type' then
    t := case jsonb_typeof(p_v) when 'number' then case when p_v::text ~ '^-?\d+$' then 'integer' else 'number' end else jsonb_typeof(p_v) end;
    ts := array(select jsonb_array_elements_text(case jsonb_typeof(p_schema->'type') when 'array' then p_schema->'type'
                                                    else jsonb_build_array(p_schema->'type') end));
    if not (t = any (ts) or (t = 'integer' and 'number' = any (ts))) then
      return format('%s is %s, not %s', p_path, t, p_schema->'type'); end if;
  end if;
  if p_schema ? 'enum' and not (p_schema->'enum' @> jsonb_build_array(p_v)) then
    return format('%s is %s, not one of %s', p_path, p_v, p_schema->'enum'); end if;
  if jsonb_typeof(p_v) = 'object' then
    for k in select jsonb_array_elements_text(coalesce(p_schema->'required', '[]')) loop
      if not p_v ? k then return format('%s has no %s', p_path, k); end if;
    end loop;
    for k in select jsonb_object_keys(coalesce(p_schema->'properties', '{}')) loop
      if p_v ? k then
        e := ul.json_check(p_schema->'properties'->k, p_v->k, p_path || '.' || k);
        if e is not null then return e; end if;
      end if;
    end loop;
  elsif jsonb_typeof(p_v) = 'array' and p_schema ? 'items' then
    for i in 0 .. jsonb_array_length(p_v) - 1 loop
      e := ul.json_check(p_schema->'items', p_v->i, p_path || '[' || i || ']');
      if e is not null then return e; end if;
    end loop;
  end if;
  return null;
end $function$;

revoke all on function ul.json_check(p_schema jsonb, p_v jsonb, p_path text) from public;

grant execute on function ul.json_check(p_schema jsonb, p_v jsonb, p_path text) to public;

grant execute on function ul.json_check(p_schema jsonb, p_v jsonb, p_path text) to app;

grant execute on function ul.json_check(p_schema jsonb, p_v jsonb, p_path text) to ledger_owner;

CREATE OR REPLACE FUNCTION ul.line_unit(p_entity integer, p_account integer)
 RETURNS text
 LANGUAGE sql
 STABLE
AS $function$
  -- decision 195: an account's measure type and default unit are read as they are valid today (ul.member_prop)
  select case when ul.member_prop(m.member_id, 'measure_type') in ('money', 'price') then
                (select v2.value #>> '{}' from ul.member_attr v2 join ul.attr_definition ad on ad.tenant_id = v2.tenant_id and ad.attr_id = v2.attr_id and ad.code = 'currency'
                  where v2.tenant_id = ul.t() and v2.member_id = p_entity and v2.tx_to is null)
              when ul.member_prop(m.member_id, 'measure_type') in ('none', 'text', 'date', 'list') then null
              else ul.member_prop(m.member_id, 'default_unit') end
  from ul.member m where m.tenant_id = ul.t() and m.member_id = p_account $function$;

CREATE OR REPLACE FUNCTION ul.member_prop(p_member integer, p_prop text, p_date date DEFAULT CURRENT_DATE)
 RETURNS text
 LANGUAGE sql
 STABLE
AS $function$
  select coalesce(
    (select a.value #>> '{}' from ul.member_attr a join ul.attr_definition d on d.tenant_id = a.tenant_id and d.attr_id = a.attr_id
     where a.tenant_id = ul.t() and a.member_id = p_member and d.dim_id is null and d.code = p_prop and a.model_id is null
       and a.tx_to is null and a.valid @> p_date),
    (select case p_prop when 'measure_type' then m.measure_type when 'default_rollup' then m.agg_op
                        when 'default_unit' then (select u.code from ul.unit u where u.tenant_id = m.tenant_id and u.unit_id = m.default_unit_id) end
     from ul.member m where m.tenant_id = ul.t() and m.member_id = p_member)) $function$;

revoke all on function ul.member_prop(p_member integer, p_prop text, p_date date) from public;

grant execute on function ul.member_prop(p_member integer, p_prop text, p_date date) to public;

grant execute on function ul.member_prop(p_member integer, p_prop text, p_date date) to app;

grant execute on function ul.member_prop(p_member integer, p_prop text, p_date date) to ledger_owner;

CREATE OR REPLACE FUNCTION ul.member_set_prop(p_member integer, p_prop text, p_value text, p_from date, p_t bigint)
 RETURNS void
 LANGUAGE plpgsql
AS $function$
declare cur text := ul.member_prop(p_member, p_prop, p_from); lst uuid;
begin
  if p_value is null then raise exception 'a member''s % needs a value', p_prop using errcode = 'UL422'; end if;
  if p_prop = 'default_unit' and not exists (select 1 from ul.unit where tenant_id = ul.t() and code = p_value) then
    raise exception 'no unit %', p_value using errcode = 'UL422'; end if;
  select list_definition_id into lst from ul.member where tenant_id = ul.t() and member_id = p_member;
  if p_prop = 'measure_type' and (p_value = 'list') <> (lst is not null) then
    raise exception 'a list measure is created with its smart list; its type does not change to or from list' using errcode = 'UL422'; end if;
  -- decision 151: what a measure holds changes only while it holds no facts, unless a conversion is given (not built yet)
  if p_prop in ('measure_type', 'default_unit') and p_value is distinct from cur
     and exists (select 1 from ul.claim c where c.tenant_id = ul.t() and c.account_id = p_member) then
    raise exception 'member % holds facts, so its % changes only with a conversion of them (decision 151)', 
      (select code from ul.member where tenant_id = ul.t() and member_id = p_member), p_prop using errcode = 'UL422'; end if;
  perform ul.dated_set('ul.member_attr', jsonb_build_object('member_id', p_member, 'attr_id', ul.platform_attr(p_prop), 'model_id', null),
                       jsonb_build_object('value', to_jsonb(p_value)), p_from, p_t);
end $function$;

revoke all on function ul.member_set_prop(p_member integer, p_prop text, p_value text, p_from date, p_t bigint) from public;

grant execute on function ul.member_set_prop(p_member integer, p_prop text, p_value text, p_from date, p_t bigint) to public;

grant execute on function ul.member_set_prop(p_member integer, p_prop text, p_value text, p_from date, p_t bigint) to app;

grant execute on function ul.member_set_prop(p_member integer, p_prop text, p_value text, p_from date, p_t bigint) to ledger_owner;

CREATE OR REPLACE FUNCTION ul.model_dimensions_at(p_model integer, p_date date, p_tx bigint DEFAULT NULL::bigint)
 RETURNS TABLE(dim text, link_type text, default_member text, member_set_id uuid)
 LANGUAGE sql
 STABLE
AS $function$
  select d.code, lt.code, m.code, md.member_set_id
  from ul.model_dimension md join ul.dim d on d.tenant_id = md.tenant_id and d.dim_id = md.dim_id
  left join ul.link_type lt on lt.tenant_id = md.tenant_id and lt.link_type_id = md.link_type_id
  left join ul.member m on m.tenant_id = md.tenant_id and m.member_id = md.default_member_id
  where md.tenant_id = ul.t() and md.model_id = p_model and md.valid @> p_date
    and (case when p_tx is null then md.tx_to is null else md.tx @> p_tx end)
  order by d.code $function$;

revoke all on function ul.model_dimensions_at(p_model integer, p_date date, p_tx bigint) from public;

grant execute on function ul.model_dimensions_at(p_model integer, p_date date, p_tx bigint) to public;

grant execute on function ul.model_dimensions_at(p_model integer, p_date date, p_tx bigint) to app;

grant execute on function ul.model_dimensions_at(p_model integer, p_date date, p_tx bigint) to ledger_owner;

CREATE OR REPLACE FUNCTION ul.platform_attr(p_code text)
 RETURNS integer
 LANGUAGE plpgsql
AS $function$
declare id int;
begin
  if p_code not in ('measure_type', 'default_unit', 'default_rollup') then raise exception 'no platform attribute %', p_code; end if;
  select attr_id into id from ul.attr_definition where tenant_id = ul.t() and dim_id is null and code = p_code;
  if id is not null then return id; end if;
  select coalesce(max(attr_id), 0) + 1 into id from ul.attr_definition where tenant_id = ul.t();
  insert into ul.attr_definition (tenant_id, attr_id, dim_id, code, data_type, allowed)
  values (ul.t(), id, null, p_code, case p_code when 'default_unit' then 'text' else 'list' end,
          case p_code when 'measure_type' then '["none","money","quantity","price","ratio","count","text","date"]'::jsonb
                      when 'default_rollup' then '["sum","avg","min","max","first","last","none","recalc"]'::jsonb end);
  return id;
end $function$;

revoke all on function ul.platform_attr(p_code text) from public;

grant execute on function ul.platform_attr(p_code text) to public;

grant execute on function ul.platform_attr(p_code text) to app;

grant execute on function ul.platform_attr(p_code text) to ledger_owner;

CREATE OR REPLACE FUNCTION ul.rollup_ops(p_app integer, p_model text, p_date date)
 RETURNS TABLE(code text, op text, expr jsonb, by_dim jsonb)
 LANGUAGE sql
 STABLE
AS $function$
  with rl as (select d.code rule, d.body->'compiled'->'target'->>'account' acc, d.body->'compiled'->'target'->>'model' mdl,
                     d.body->'compiled'->>'rollup' ro, d.body->'compiled'->'expr' ex
              from ul.calc_definitions(p_app) d where d.kind = 'rule'),
  m as (select m.member_id, m.code, ul.member_prop(m.member_id, 'default_rollup', p_date) agg_op from ul.member m join ul.dim d on d.tenant_id = m.tenant_id and d.dim_id = m.dim_id
        where m.tenant_id = ul.t() and d.application_id = p_app and d.role = 'account'),
  o as (select a.member_id, jsonb_object_agg(case d.role when 'entity' then 'Entity' when 'counterparty' then 'Counterparty' else d.code end, a.op) by_dim
        from ul.agg_override a join ul.dim d on d.tenant_id = a.tenant_id and d.dim_id = a.dim_id
        where a.tenant_id = ul.t() and a.tx_to is null and a.valid @> p_date group by a.member_id),
  x as (select m.code, coalesce((select r.ro from rl r where r.acc = m.code and r.ro is not null
                                 order by (r.mdl is not distinct from p_model) desc, r.rule limit 1), m.agg_op) op,
               (select r.ex from rl r where r.acc = m.code order by (r.mdl is not distinct from p_model) desc, (r.ro is not null) desc, r.rule limit 1) expr,
               coalesce(o.by_dim, '{}') by_dim
        from m left join o on o.member_id = m.member_id)
  select code, op, expr, by_dim from x where op <> 'sum' or by_dim <> '{}' $function$;

CREATE TRIGGER catalogue_guard BEFORE INSERT OR DELETE OR UPDATE ON ul.application FOR EACH ROW EXECUTE FUNCTION ul.catalogue_guard();

CREATE TRIGGER catalogue_versioned BEFORE DELETE OR UPDATE ON ul.application FOR EACH ROW EXECUTE FUNCTION ul.catalogue_versioned();

CREATE TRIGGER catalogue_guard BEFORE INSERT OR DELETE OR UPDATE ON ul.attr_definition FOR EACH ROW EXECUTE FUNCTION ul.catalogue_guard();

CREATE TRIGGER catalogue_version_append_only BEFORE DELETE OR UPDATE ON ul.catalogue_version FOR EACH ROW EXECUTE FUNCTION ul.append_only();

CREATE TRIGGER change_item_draft BEFORE INSERT OR DELETE OR UPDATE ON ul.change_item FOR EACH ROW EXECUTE FUNCTION ul.change_item_draft();

drop trigger change_set_columns on ul.change_set;

CREATE TRIGGER change_set_columns BEFORE DELETE OR UPDATE ON ul.change_set FOR EACH ROW EXECUTE FUNCTION ul.only_columns('status', 'approved_by', 'approved_tx', 'preview_hash', '!applied_tx');

CREATE TRIGGER catalogue_guard BEFORE INSERT OR UPDATE ON ul.definition FOR EACH ROW EXECUTE FUNCTION ul.catalogue_guard();

CREATE TRIGGER definition_body_check BEFORE INSERT OR UPDATE ON ul.definition FOR EACH ROW EXECUTE FUNCTION ul.definition_body_check();

CREATE TRIGGER catalogue_guard BEFORE INSERT OR DELETE OR UPDATE ON ul.member FOR EACH ROW EXECUTE FUNCTION ul.catalogue_guard();

CREATE TRIGGER catalogue_guard BEFORE INSERT OR DELETE OR UPDATE ON ul.member_attr FOR EACH ROW EXECUTE FUNCTION ul.catalogue_guard();

CREATE TRIGGER catalogue_guard BEFORE INSERT OR DELETE OR UPDATE ON ul.member_state FOR EACH ROW EXECUTE FUNCTION ul.catalogue_guard();

CREATE TRIGGER catalogue_guard BEFORE INSERT OR DELETE OR UPDATE ON ul.model FOR EACH ROW EXECUTE FUNCTION ul.catalogue_guard();

CREATE TRIGGER catalogue_versioned BEFORE DELETE OR UPDATE ON ul.model FOR EACH ROW EXECUTE FUNCTION ul.catalogue_versioned();

CREATE TRIGGER catalogue_guard BEFORE INSERT OR DELETE OR UPDATE ON ul.model_dimension FOR EACH ROW EXECUTE FUNCTION ul.catalogue_guard();

CREATE TRIGGER model_dimension_close BEFORE DELETE OR UPDATE ON ul.model_dimension FOR EACH ROW EXECUTE FUNCTION ul.close_only();

CREATE UNIQUE INDEX attr_definition_platform ON ul.attr_definition USING btree (tenant_id, code) WHERE (dim_id IS NULL);

CREATE UNIQUE INDEX change_item_one_per_object ON ul.change_item USING btree (tenant_id, change_set_id, kind, object_key) WHERE (kind <> 'link'::text);
