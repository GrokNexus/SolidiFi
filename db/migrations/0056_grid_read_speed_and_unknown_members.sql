-- Milestone M1: a grid filter naming a code that is not a member is refused (it read the whole dimension), and the
-- grid reads run without JIT compilation (M1.7: compiling took 1.2 s of a 1.4 s page read; warm page now about 0.2 s).
set search_path = ul, public;
set check_function_bodies = off;   -- functions refer to each other; pg_dump loads them the same way
CREATE OR REPLACE FUNCTION ledger.grid(p_scenario text, p_from text, p_to text DEFAULT NULL::text, p_filters jsonb DEFAULT '{}'::jsonb, p_cut bigint DEFAULT NULL::bigint)
 RETURNS TABLE(period text, entity text, account text, flow text, origin text, counterparty text, book text, dims jsonb, unit text, amount numeric, source_claims bigint[], hidden_detail boolean, hidden_as_of bigint)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'ul', 'pg_temp'
AS $function$
#variable_conflict use_column
declare b ul.login_binding := ul.bind_login(); sc int; p0 date; p1 date; k text; v_caller text := current_setting('ul.clearance', true); v_hcut bigint;
begin
  if current_setting('ul.entity_scope', true) = '{}' and exists (select 1 from ul.principal where tenant_id = b.tenant_id and principal_id = b.principal_id and kind = 'agent') then
    raise exception 'this agent may not read the ledger (capability explain)'; end if;
  select scenario_id into sc from ul.scenario where tenant_id = b.tenant_id and application_id = b.application_id and code = p_scenario;
  if sc is null then raise exception 'no scenario %', p_scenario; end if;
  -- decision 121: hidden detail only as at the newest approved snapshot at or before the read's commit
  v_hcut := ul.hidden_cut(sc, coalesce(p_cut, (select max(tx) from ul.commit_log where tenant_id = b.tenant_id)));
  select starts into p0 from ul.period where tenant_id = b.tenant_id and label = p_from and grain = 'period';
  select starts into p1 from ul.period where tenant_id = b.tenant_id and label = coalesce(p_to, p_from) and grain = 'period';
  if p0 is null or p1 is null then raise exception 'no period % or %', p_from, p_to; end if;
  for k in select jsonb_object_keys(coalesce(p_filters, '{}')) loop
    if not exists (select 1 from ul.dim where tenant_id = b.tenant_id and application_id = b.application_id and code = k and role <> 'derived') then
      raise exception 'no booked dimension %', k; end if;
    if exists (select 1 from ul.dim where tenant_id = b.tenant_id and application_id = b.application_id and code = k
               and ul.sensitivity_rank(sensitivity) > ul.sensitivity_rank(v_caller)) then
      raise exception 'dimension % is % data; this caller may filter on it only in aggregate', k,
        (select sensitivity from ul.dim where tenant_id = b.tenant_id and application_id = b.application_id and code = k); end if;
    -- a filter naming a code that is not a member is refused, never dropped (dropped, it read the whole dimension)
    if exists (select 1 from jsonb_array_elements_text(case when jsonb_typeof(p_filters->k) = 'array' then p_filters->k else jsonb_build_array(p_filters->k) end) v
               where not exists (select 1 from ul.member m join ul.dim d on d.tenant_id = m.tenant_id and d.dim_id = m.dim_id
                                 where m.tenant_id = b.tenant_id and d.application_id = b.application_id and d.code = k and m.code = v)) then
      raise exception '% is not a member of %', (select v from jsonb_array_elements_text(case when jsonb_typeof(p_filters->k) = 'array' then p_filters->k
                                                   else jsonb_build_array(p_filters->k) end) v
                                                 where not exists (select 1 from ul.member m join ul.dim d on d.tenant_id = m.tenant_id and d.dim_id = m.dim_id
                                                                   where m.tenant_id = b.tenant_id and d.application_id = b.application_id and d.code = k and m.code = v)
                                                 limit 1), k using errcode = 'UL422'; end if;
  end loop;
  -- read every claim in scope (row security still applies tenant and entity scope), then split by the caller's clearance
  perform set_config('ul.clearance', 'restricted', true);
  return query
  with fm as (
    select d.dim_id, d.role, d.slot, m.member_id
    from jsonb_each(coalesce(p_filters, '{}')) e join ul.dim d on d.tenant_id = b.tenant_id and d.application_id = b.application_id and d.code = e.key
    join jsonb_array_elements_text(e.value) v on true
    join ul.member m on m.tenant_id = d.tenant_id and m.dim_id = d.dim_id and m.code = v),
  -- every filtered dimension, from the filter itself: one whose list is empty reads nothing, not everything
  fd as (select distinct d.dim_id, d.role, d.slot from jsonb_each(coalesce(p_filters, '{}')) e
         join ul.dim d on d.tenant_id = b.tenant_id and d.application_id = b.application_id and d.code = e.key),
  c0 as (
    select c.*, ul.sensitivity_rank(c.sensitivity) <= ul.sensitivity_rank(v_caller) seen
    from ul.claim c join ul.period p on p.tenant_id = c.tenant_id and p.period_id = c.period_id
    where c.tenant_id = b.tenant_id and c.scenario_id = sc and c.workspace_id is null and p.grain = 'period' and p.starts between p0 and p1),
  c as (
    -- decision 121: a claim the caller may see is read as at the read's commit; a hidden one as at the approved commit
    select c.* from c0 c
    where case when c.seen then (p_cut is null or c.tx <= p_cut) else c.tx <= v_hcut end
      and not exists (select 1 from ul.claim_retraction r where r.tenant_id = c.tenant_id and r.scenario_class = c.scenario_class
                      and r.fiscal_year = c.fiscal_year and r.claim_id = c.claim_id
                      and case when c.seen then (p_cut is null or r.tx <= p_cut) else r.tx <= v_hcut end)
      and not exists (select 1 from fd where not exists (select 1 from fm where fm.dim_id = fd.dim_id and fm.member_id =
            case fd.role when 'entity' then c.entity_id when 'account' then c.account_id when 'flow' then c.flow_id
                         when 'origin' then c.origin_id when 'counterparty' then c.counterparty_id when 'book' then c.book_id
                         else case fd.slot when 1 then c.d1 when 2 then c.d2 when 3 then c.d3 when 4 then c.d4 when 5 then c.d5
                                           when 6 then c.d6 when 7 then c.d7 when 8 then c.d8 when 9 then c.d9 when 10 then c.d10 end end))),
  g as (
    select period_id, entity_id, account_id, flow_id, origin_id, counterparty_id, book_id, d1, d2, d3, d4, d5, d6, d7, d8, d9, d10, unit_id,
           sum(amount)::numeric s, array_agg(claim_id order by claim_id) ids, false hid
    from c where seen group by 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18
    union all
    select period_id, entity_id, account_id, flow_id, null, counterparty_id, book_id, null, null, null, null, null, null, null, null, null, null,
           unit_id, sum(amount)::numeric, null, true
    from c where not seen group by period_id, entity_id, account_id, flow_id, counterparty_id, book_id, unit_id)
  select (select label from ul.period where tenant_id = b.tenant_id and period_id = g.period_id),
         ul.member_code(g.entity_id), ul.member_code(g.account_id), ul.member_code(g.flow_id), ul.member_code(g.origin_id),
         ul.member_code(g.counterparty_id), ul.member_code(g.book_id),
         (select coalesce(jsonb_object_agg(d.code, ul.member_code(v.m)), '{}') from ul.dim d
            join lateral (values (case d.slot when 1 then g.d1 when 2 then g.d2 when 3 then g.d3 when 4 then g.d4 when 5 then g.d5
                                              when 6 then g.d6 when 7 then g.d7 when 8 then g.d8 when 9 then g.d9 when 10 then g.d10 end)) v(m) on v.m is not null
           where d.tenant_id = b.tenant_id and d.application_id = b.application_id and d.role = 'custom'),
         (select code from ul.unit where tenant_id = b.tenant_id and unit_id = g.unit_id), g.s, g.ids, g.hid,
         case when g.hid then v_hcut end
  from g;
  perform set_config('ul.clearance', v_caller, true);
end $function$;

CREATE OR REPLACE FUNCTION ledger.grid_view(p_grid text, p_view jsonb DEFAULT '{}'::jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'ul', 'pg_temp'
 SET jit TO 'off'
AS $function$
declare b ul.login_binding := ul.bind_login(); g jsonb; v_defv int; v_rows text[]; v_cols text[]; v_ctx text[]; v_all text[];
        spec jsonb := '{}'; ctxsel jsonb := '{}'; d text; e jsonb; v_date date; v_cut bigint; v_ledger bool; v_tree text[] := '{}';
        v_acc_tree bool := false; v_combo jsonb; v_calls jsonb := '[]'; c jsonb; pr jsonb; r record; v_hid jsonb; v_read text;
        v_page int := greatest(coalesce((p_view->>'page')::int, 1), 1); v_sz int; v_total int; v_lt int; v_tx bigint := 0;
        v_flt jsonb; v_rw text[]; v_cl text[]; v_cur text; v_sup text; out jsonb; v_hasvar bool;
        v_keys jsonb; v_vals text[]; v_ok bool; v_capped bool := false; v_pers text[]; ax text; v_dl text[];
        v_struct jsonb; v_sdate date; v_grp jsonb; v_lens uuid[]; v_lens_meta jsonb := '[]'; v_after jsonb;
begin
  -- decision 208 (first part): compare reads the same page through the request (the lens) first, then today's, and
  -- adds the after value and the change of every cell today's page shows
  if p_view ? 'compare' then
    if p_view ? 'lens' then raise exception 'compare reads today against a request: give the request in compare, not in lens' using errcode = 'UL422'; end if;
    v_after := ledger.grid_view(p_grid, (p_view - 'compare') || jsonb_build_object('lens', p_view->'compare'));
  end if;
  -- decision 207: a lens reads the same leaf facts through unapplied change sets' structure, in the order given (where two
  -- move the same member, the later wins), nothing copied, over the structure date. It reads with the reader's access as it is.
  if p_view ? 'lens' then
    if jsonb_typeof(p_view->'lens'->'with') <> 'array' or jsonb_array_length(p_view->'lens'->'with') = 0 then
      raise exception 'a lens names its change sets in order: {"with": [change set, ...]}' using errcode = 'UL422'; end if;
    begin v_lens := array(select x::uuid from jsonb_array_elements_text(p_view->'lens'->'with') with ordinality j(x, o) order by o);
    exception when invalid_text_representation then raise exception 'a lens names a change set by its id' using errcode = 'UL422'; end;
    if cardinality(v_lens) <> (select count(distinct x) from unnest(v_lens) x) then
      raise exception 'a lens names each change set once' using errcode = 'UL422'; end if;
    select jsonb_agg(jsonb_build_object('change_set', c.change_set_id, 'title', c.title, 'status', c.status) order by array_position(v_lens, c.change_set_id))
    into v_lens_meta from ul.change_set c where c.tenant_id = b.tenant_id and c.application_id = b.application_id and c.change_set_id = any (v_lens)
      and c.status in ('draft', 'submitted', 'approved');
    if coalesce(jsonb_array_length(v_lens_meta), 0) <> cardinality(v_lens) then
      raise exception 'change set % is not an open request of this application',
        (select x from unnest(v_lens) x where not exists (select 1 from ul.change_set c where c.tenant_id = b.tenant_id and c.application_id = b.application_id
                                                           and c.change_set_id = x and c.status in ('draft', 'submitted', 'approved')) limit 1)
        using errcode = 'UL422'; end if;
    perform set_config('ul.lens_cs', array_to_string(v_lens, ','), true);
  else
    perform set_config('ul.lens_cs', '', true);
  end if;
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
                              left join ul.closure_lens(v_lt, v_date, v_cut, v_lens) w on w.ancestor_id = pa.member_id and w.descendant_id = pd.member_id)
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
  if v_lens is not null and v_struct #>> '{}' = 'as_was' then
    raise exception 'a lens reads one structure date: ask for as_of or as_is with it' using errcode = 'UL422'; end if;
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
    join ul.closure_lens(v_lt, v_date, v_cut, v_lens) w on w.ancestor_id = pm.member_id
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
                                    'trees', (select count(*) from _gv_grp), 'with', v_lens_meta),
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
  perform set_config('ul.lens_cs', '', true);
  if v_after is not null then
    out := out || jsonb_build_object('compare', (
      with tr as (select x.i, x.e->'key' k from jsonb_array_elements(out->'rows') with ordinality x(e, i)),
           tc as (select y.j, y.e->'key' k from jsonb_array_elements(out->'columns') with ordinality y(e, j)),
           ar as (select x.i, x.e->'key' k from jsonb_array_elements(v_after->'rows') with ordinality x(e, i)),
           ac as (select y.j, y.e->'key' k from jsonb_array_elements(v_after->'columns') with ordinality y(e, j)),
           av as (select ar.k rk, ac.k ck, v_after->'values'->((ar.i - 1)::int)->((ac.j - 1)::int) v from ar cross join ac),
           tv as (select tr.i, tc.j, out->'values'->((tr.i - 1)::int)->((tc.j - 1)::int) today, coalesce(av.v, 'null') after
                  from tr cross join tc left join av on av.rk = tr.k and av.ck = tc.k)
      select jsonb_build_object('with', v_after->'structure'->'with',
        'after', coalesce((select jsonb_agg(q.rw order by q.i) from (select tv.i, jsonb_agg(tv.after order by tv.j) rw from tv group by tv.i) q), '[]'),
        -- the change where both sides have a value; a missing side is never read as zero
        'change', coalesce((select jsonb_agg(q.rw order by q.i) from (select tv.i, jsonb_agg(case when jsonb_typeof(tv.today) = 'string' and jsonb_typeof(tv.after) = 'string'
                    then to_jsonb(((tv.after #>> '{}')::numeric - (tv.today #>> '{}')::numeric)::text) else 'null'::jsonb end order by tv.j) rw from tv group by tv.i) q), '[]'),
        'cells_changed', (select count(*) from tv where tv.today is distinct from tv.after),
        'rows_only_after', coalesce((select jsonb_agg(ar.k) from ar where not exists (select 1 from tr where tr.k = ar.k)), '[]'))));
  end if;
  return out;
end $function$;

CREATE OR REPLACE FUNCTION ledger.pivot(p_grid text, p_params jsonb DEFAULT '{}'::jsonb, p_sort jsonb DEFAULT '[]'::jsonb, p_page integer DEFAULT 1, p_page_size integer DEFAULT NULL::integer)
 RETURNS TABLE(row_no integer, row_key jsonb, cells jsonb, total_rows integer, hidden_detail boolean, as_of_tx bigint, read_from text, cell_states jsonb, next_cursor text, hidden_as_of jsonb)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'ul', 'pg_temp'
 SET jit TO 'off'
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
        v_grain text; v_tfold bool := false; v_tbal jsonb := '{}'; v_ppos jsonb; v_pbk jsonb; v_plab jsonb := '{}'; v_bnds jsonb; v_pdays int[];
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
  -- decision 134: months fold into a quarter, a year or the grid's range by each account's time balance. A grid shows
  -- quarter or year columns with "period_grain"; a grid without Period folds its whole range
  select p.ends into v_date from ul.period p where p.tenant_id = b.tenant_id and p.label = v_to and p.grain = 'period';
  v_grain := coalesce(p_params->>'period_grain', g->>'period_grain');
  if v_grain is not null and v_grain not in ('quarter', 'half', 'year') then raise exception 'period_grain is quarter, half or year'; end if;
  if v_grain is not null and g ? 'writable' then raise exception 'a form shows the periods it writes: period_grain is for reading grids'; end if;
  select jsonb_object_agg(z.label, z.n), array_agg(z.days order by z.n), jsonb_object_agg(z.label, z.bk)
    into v_ppos, v_pdays, v_pbk
  from (select p.label, row_number() over (order by p.starts)::int n, (p.ends - p.starts + 1) days,
               case when v_grain is not null then (select q.label from ul.period q where q.tenant_id = b.tenant_id and q.calendar_id = p.calendar_id
                                                     and q.grain = v_grain and p.starts between q.starts and q.ends)
                    when rw ? 'Period' or 'Period' = any (cols) then p.label else '*' end bk
        from ul.period p where p.tenant_id = b.tenant_id and p.grain = 'period'
          and p.starts between (select starts from ul.period where tenant_id = b.tenant_id and label = v_from and grain = 'period')
                           and (select starts from ul.period where tenant_id = b.tenant_id and label = v_to and grain = 'period')) z;
  if v_grain is not null then
    if exists (select 1 from jsonb_each(v_pbk) e where e.value = 'null'::jsonb) then
      raise exception 'no % holds every period from % to %', v_grain, v_from, v_to; end if;
    v_plab := v_pbk;
  end if;
  select jsonb_object_agg(z.bk, jsonb_build_array(z.a, z.b)) into v_bnds
  from (select e.value #>> '{}' bk, min((v_ppos->>e.key)::int) a, max((v_ppos->>e.key)::int) b from jsonb_each(v_pbk) e group by 1) z;
  select coalesce(jsonb_object_agg(m.code, jsonb_build_object('tb', ac.time_balance, 'skip', ac.time_skip)), '{}') into v_tbal
  from ul.account_class ac join ul.member m on m.tenant_id = ac.tenant_id and m.member_id = ac.account_id
  join ul.dim d on d.tenant_id = m.tenant_id and d.dim_id = m.dim_id and d.application_id = b.application_id and d.role = 'account'
  where ac.tenant_id = b.tenant_id and ac.tx_to is null and ac.valid @> v_date and ac.time_balance <> 'flow';
  v_tfold := v_tbal <> '{}' and exists (select 1 from jsonb_each(v_bnds) e where (e.value->>0)::int < (e.value->>1)::int);
  -- decision 133: the accounts that do not simply add up. A recalculated account is worked from the accounts its rule
  -- reads, so those are read too when the grid names its accounts; they are left out of what the grid shows (v_shown)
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
    -- decision 134: so does a balance or an average whose months fold, because a total over many cells has no months
    -- of its own to take the last of: each ledger cell takes its own last month, then the cells add
    if v_ro <> '{}' or v_tfold then
      v_nsc := array(select k from (select jsonb_object_keys(v_ro) k union select jsonb_object_keys(v_tbal) where v_tfold) z
                     where not v_filters ? 'Account' or v_filters->'Account' ? k);
      v_ns := array(select m.member_id from ul.member m join ul.dim d on d.tenant_id = m.tenant_id and d.dim_id = m.dim_id
        and d.application_id = b.application_id and d.role = 'account' where m.tenant_id = b.tenant_id and m.code = any (v_nsc));
    end if;
  end if;
  sz := coalesce(p_page_size, (g->>'page_size')::int, 50);
  if sz not between 1 and 1000 or coalesce(p_page, 0) < 1 then raise exception 'a page is 1 to 1000 rows, pages count from 1'; end if;
  create temp table if not exists _pv (rk jsonb, ck text, amt numeric, hid bool, acct text, lk jsonb, un text, per text) on commit drop;
  if v_ro <> '{}' or v_tfold then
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
      select jsonb_build_object('Entity', t.ent, 'Account', t.acc, 'Period', coalesce(v_plab->>t.per, t.per), 'Counterparty', t.cp, 'Scenario', sc, 'Unit', t.un)
               - v_drop - case when v_ucol then array['Unit'] else array[]::text[] end,
             concat_ws(' | ', case cols[1] when 'Entity' then t.ent when 'Account' then t.acc when 'Period' then coalesce(v_plab->>t.per, t.per) when 'Counterparty' then coalesce(t.cp, '') when 'Scenario' then sc when 'Unit' then t.un end,
                              case cols[2] when 'Entity' then t.ent when 'Account' then t.acc when 'Period' then coalesce(v_plab->>t.per, t.per) when 'Counterparty' then coalesce(t.cp, '') when 'Scenario' then sc when 'Unit' then t.un end,
                              case cols[3] when 'Entity' then t.ent when 'Account' then t.acc when 'Period' then coalesce(v_plab->>t.per, t.per) when 'Counterparty' then coalesce(t.cp, '') when 'Scenario' then sc when 'Unit' then t.un end,
                              case cols[4] when 'Entity' then t.ent when 'Account' then t.acc when 'Period' then coalesce(v_plab->>t.per, t.per) when 'Counterparty' then coalesce(t.cp, '') when 'Scenario' then sc when 'Unit' then t.un end),
             t.amt, t.hid, t.acc, jsonb_build_object('Entity', t.ent, 'Counterparty', t.cp), t.un, t.per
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
        select coalesce((select jsonb_object_agg(d, case d when 'Entity' then x.entity when 'Account' then x.account when 'Period' then coalesce(v_plab->>x.period, x.period)
                                                   when 'Counterparty' then x.counterparty when 'Scenario' then sc when 'Unit' then x.unit else x.dims->>d end)
                         from jsonb_array_elements_text(rw) d), '{}') || case when v_ucol then '{}'::jsonb else jsonb_build_object('Unit', x.unit) end,
               (select string_agg(coalesce(case c when 'Scenario' then sc when 'Period' then coalesce(v_plab->>x.period, x.period) when 'Entity' then x.entity
                                         when 'Account' then x.account when 'Counterparty' then x.counterparty when 'Unit' then x.unit else x.dims->>c end, ''), ' | ' order by o)
                  from unnest(cols) with ordinality u(c, o)),
               x.amount, x.hidden_detail, x.account,
               jsonb_build_object('Entity', x.entity, 'Counterparty', x.counterparty, 'Scenario', sc) || coalesce(x.dims, '{}'), x.unit, x.period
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
      select coalesce((select jsonb_object_agg(d, case d when 'Entity' then x.entity when 'Account' then x.account when 'Period' then coalesce(v_plab->>x.period, x.period)
                                                 when 'Counterparty' then x.counterparty when 'Scenario' then sc when 'Unit' then x.unit else x.dims->>d end)
                       from jsonb_array_elements_text(rw) d), '{}') || case when v_ucol then '{}'::jsonb else jsonb_build_object('Unit', x.unit) end,
             (select string_agg(coalesce(case c when 'Scenario' then sc when 'Period' then coalesce(v_plab->>x.period, x.period) when 'Entity' then x.entity
                                       when 'Account' then x.account when 'Counterparty' then x.counterparty when 'Unit' then x.unit else x.dims->>c end, ''), ' | ' order by o)
                from unnest(cols) with ordinality u(c, o)),
             x.amount, x.hidden_detail, x.account,
             case when v_ro <> '{}' or v_tfold then jsonb_build_object('Entity', x.entity, 'Counterparty', x.counterparty, 'Scenario', sc) || coalesce(x.dims, '{}') end,
             x.unit, x.period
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
                                                 when 'Period' then coalesce(v_plab->>p.label, p.label) when 'Counterparty' then ul.member_code(c.counterparty_id)
                                                 when 'Unit' then (select code from ul.unit where tenant_id = c.tenant_id and unit_id = c.unit_id)
                                                 else case when ul.sensitivity_rank(c.sensitivity) > ul.sensitivity_rank(v_caller) then null
                                                      else (select ul.member_code(case dm.slot when 1 then c.d1 when 2 then c.d2 when 3 then c.d3 when 4 then c.d4
                                                            when 5 then c.d5 when 6 then c.d6 when 7 then c.d7 when 8 then c.d8 when 9 then c.d9 when 10 then c.d10 end)
                                                            from ul.dim dm where dm.tenant_id = c.tenant_id and dm.application_id = b.application_id and dm.code = d) end end)
              from jsonb_array_elements_text(rw) d), '{}')
             || case when v_ucol then '{}'::jsonb else jsonb_build_object('Unit', (select code from ul.unit where tenant_id = c.tenant_id and unit_id = c.unit_id)) end,
             (select string_agg(coalesce(case cc when 'Scenario' then sc when 'Period' then coalesce(v_plab->>p.label, p.label) when 'Entity' then ul.member_code(c.entity_id)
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
             case when v_ro <> '{}' or v_tfold then jsonb_build_object('Entity', c.entity_id, 'Counterparty', c.counterparty_id, 'Scenario', sc)
                  || coalesce((select jsonb_object_agg(v_slots[i], (array[c.d1, c.d2, c.d3, c.d4, c.d5, c.d6, c.d7, c.d8, c.d9, c.d10])[i])
                               from generate_series(1, 10) i where v_slots[i] is not null), '{}') end,
             (select code from ul.unit where tenant_id = c.tenant_id and unit_id = c.unit_id), p.label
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
        select coalesce((select jsonb_object_agg(d, case d when 'Entity' then x.entity when 'Account' then x.account when 'Period' then coalesce(v_plab->>x.period, x.period)
                                                   when 'Counterparty' then x.counterparty when 'Scenario' then sc when 'Unit' then x.unit else x.dims->>d end)
                         from jsonb_array_elements_text(rw) d), '{}') || case when v_ucol then '{}'::jsonb else jsonb_build_object('Unit', x.unit) end,
               (select string_agg(coalesce(case c when 'Scenario' then sc when 'Period' then coalesce(v_plab->>x.period, x.period) when 'Entity' then x.entity
                                         when 'Account' then x.account when 'Counterparty' then x.counterparty when 'Unit' then x.unit else x.dims->>c end, ''), ' | ' order by o)
                  from unnest(cols) with ordinality u(c, o)),
               x.amount, x.hidden_detail, x.account,
               jsonb_build_object('Entity', x.entity, 'Counterparty', x.counterparty, 'Scenario', sc) || coalesce(x.dims, '{}'), x.unit, x.period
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
  -- decision 134: first the months under each ledger cell, by the account's time balance (a balance takes its last
  -- month, an average averages); flows add, as every account did before
  if v_tfold then
    insert into _lv
    select q.rk, q.ck, q.acct, max(q.un), q.lk,
           case when v_tbal ? q.acct then ul.time_fold(v_tbal->q.acct->>'tb', v_tbal->q.acct->>'skip', array_agg(q.v order by q.pos),
                                                       array_agg(q.pos order by q.pos), (v_bnds->min(q.bk)->>0)::int, (v_bnds->min(q.bk)->>1)::int, v_pdays)
                else sum(q.v) end,
           bool_or(q.h), 1
    from (select rk, ck, acct, max(un) un, lk, (v_ppos->>per)::int pos, coalesce(v_pbk->>per, '*') bk, sum(amt) v, bool_or(hid) h
          from _pv group by rk, ck, acct, lk, per) q
    group by q.rk, q.ck, q.acct, q.lk;
  else
    insert into _lv select rk, ck, acct, max(un), lk, sum(amt), bool_or(hid), 1 from _pv group by rk, ck, acct, lk;
  end if;
  if v_ro = '{}' then
    insert into _pa select rk, ck, acct, max(un), sum(v), bool_or(h), sum(n), null from _lv group by rk, ck, acct;
  else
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
