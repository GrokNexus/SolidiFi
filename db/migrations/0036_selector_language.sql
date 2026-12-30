-- Master data step MD0, decision 225 (first part): one expression language for selecting members. ul.sel_tokens and
-- ul.sel_parse turn a selector into a tree; ul.sel_sql writes its SQL from that tree only, with names looked up and
-- literals quoted; ul.member_select and ledger.member_select evaluate it over a dimension on a date and a tree.
-- Functions from a fresh build's definitions (db/tools/migration_draft.py), checked by scripts/check_migrations.sh.
set search_path = ul, public;
set check_function_bodies = off;   -- functions refer to each other; pg_dump loads them the same way
CREATE OR REPLACE FUNCTION ledger.member_select(p_dim text, p_expr text, p_date date DEFAULT NULL::date, p_tree text DEFAULT NULL::text)
 RETURNS TABLE(member text)
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'ul', 'pg_temp'
AS $function$
declare b ul.login_binding := ul.bind_login(); v_sens text;
begin
  select d.sensitivity into v_sens from ul.dim d where d.tenant_id = b.tenant_id and d.application_id = b.application_id and d.code = p_dim;
  if v_sens is null then raise exception 'no dimension %', p_dim using errcode = 'UL404'; end if;
  if not ul.cleared(v_sens) then raise exception 'dimension % is of % data; this caller may not read it', p_dim, v_sens using errcode = 'UL403'; end if;
  return query select * from ul.member_select(b.application_id, p_dim, p_expr, coalesce(p_date, current_date), p_tree);
end $function$;

alter function ledger.member_select(p_dim text, p_expr text, p_date date, p_tree text) owner to ledger_owner;

revoke all on function ledger.member_select(p_dim text, p_expr text, p_date date, p_tree text) from public;

grant execute on function ledger.member_select(p_dim text, p_expr text, p_date date, p_tree text) to ledger_login;

CREATE OR REPLACE FUNCTION ul.member_select(p_app integer, p_dim text, p_expr text, p_date date DEFAULT CURRENT_DATE, p_tree text DEFAULT NULL::text)
 RETURNS TABLE(member text)
 LANGUAGE plpgsql
 STABLE
AS $function$
declare v_dim int; v_lt int; ast jsonb := ul.sel_parse(p_expr); pred text;
begin
  select dim_id into v_dim from ul.dim where tenant_id = ul.t() and application_id = p_app and code = p_dim;
  if v_dim is null then raise exception 'no dimension %', p_dim using errcode = 'UL404'; end if;
  begin
    v_lt := ul.named_tree(p_app, v_dim, null, p_tree);
  exception when sqlstate 'UL422' then
    if p_tree is not null or ast::text ~ '"(set|f)": "(level|leaf|parent|ancestor|member|children|descendants|idescendants|leaves)"' then raise; end if;
  end;
  pred := ul.sel_sql(ast, v_dim);
  return query execute format($q$
    with recursive lk as materialized (select l.from_member_id c, l.to_member_id p from ul.links_at($1) l where l.link_type_id = %s),
    w(id, depth, ancestors, parent) as (
      select r.p, 0, array[]::text[], null::text from (select distinct p from lk where p not in (select c from lk)) r
      union all
      select lk.c, w.depth + 1, w.ancestors || ul.member_code(w.id), ul.member_code(w.id) from w join lk on lk.p = w.id where w.depth < 64),
    b as (select m.member_id, m.code, w.depth level, w.parent, coalesce(w.ancestors, '{}') ancestors,
                 not exists (select 1 from lk where lk.p = m.member_id) leaf, ul.state_at(m.member_id, $1) state
          from ul.member m left join w on w.id = m.member_id where m.tenant_id = ul.t() and m.dim_id = %s)
    select b.code from b where coalesce(%s, false) order by b.code$q$, coalesce(v_lt, -1), v_dim, pred) using coalesce(p_date, current_date);
end $function$;

revoke all on function ul.member_select(p_app integer, p_dim text, p_expr text, p_date date, p_tree text) from public;

grant execute on function ul.member_select(p_app integer, p_dim text, p_expr text, p_date date, p_tree text) to public;

grant execute on function ul.member_select(p_app integer, p_dim text, p_expr text, p_date date, p_tree text) to app;

grant execute on function ul.member_select(p_app integer, p_dim text, p_expr text, p_date date, p_tree text) to ledger_owner;

CREATE OR REPLACE FUNCTION ul.sel_lit(p_tok text)
 RETURNS jsonb
 LANGUAGE sql
 IMMUTABLE
AS $function$
  select case when p_tok ~ '^"' then to_jsonb(substr(p_tok, 2, length(p_tok) - 2))
              when p_tok ~ '^-?[0-9]+(\.[0-9]+)?$' then to_jsonb(p_tok::numeric)
              when lower(p_tok) in ('true', 'false') then to_jsonb(lower(p_tok)::bool)
              else to_jsonb(p_tok) end $function$;

revoke all on function ul.sel_lit(p_tok text) from public;

grant execute on function ul.sel_lit(p_tok text) to public;

grant execute on function ul.sel_lit(p_tok text) to app;

grant execute on function ul.sel_lit(p_tok text) to ledger_owner;

CREATE OR REPLACE FUNCTION ul.sel_parse(p_src text)
 RETURNS jsonb
 LANGUAGE plpgsql
 IMMUTABLE
AS $function$
declare t text[] := ul.sel_tokens(p_src); r record;
begin
  select * into r from ul.sel_parse_at(t, 1, 0);
  if r.pos <= cardinality(t) then raise exception 'selector: unexpected "%" after a complete selector', t[r.pos] using errcode = 'UL422'; end if;
  return r.ast;
end $function$;

revoke all on function ul.sel_parse(p_src text) from public;

grant execute on function ul.sel_parse(p_src text) to public;

grant execute on function ul.sel_parse(p_src text) to app;

grant execute on function ul.sel_parse(p_src text) to ledger_owner;

CREATE OR REPLACE FUNCTION ul.sel_parse_at(p_t text[], INOUT pos integer, p_level integer, OUT ast jsonb)
 RETURNS record
 LANGUAGE plpgsql
 IMMUTABLE
AS $function$
declare a jsonb; b jsonb; tok text; f jsonb; op text; vals jsonb;
begin
  if p_level = 0 then                                  -- or
    select x.pos, x.ast into pos, a from ul.sel_parse_at(p_t, pos, 1) x;
    while lower(coalesce(p_t[pos], '')) = 'or' loop
      select x.pos, x.ast into pos, b from ul.sel_parse_at(p_t, pos + 1, 1) x;
      a := jsonb_build_object('op', 'or', 'args', jsonb_build_array(a, b));
    end loop;
    ast := a; return;
  elsif p_level = 1 then                               -- and
    select x.pos, x.ast into pos, a from ul.sel_parse_at(p_t, pos, 2) x;
    while lower(coalesce(p_t[pos], '')) = 'and' loop
      select x.pos, x.ast into pos, b from ul.sel_parse_at(p_t, pos + 1, 2) x;
      a := jsonb_build_object('op', 'and', 'args', jsonb_build_array(a, b));
    end loop;
    ast := a; return;
  end if;
  tok := p_t[pos];
  if tok is null then raise exception 'selector: something is missing at its end' using errcode = 'UL422'; end if;
  if lower(tok) = 'not' then
    select x.pos, x.ast into pos, a from ul.sel_parse_at(p_t, pos + 1, 2) x;
    ast := jsonb_build_object('op', 'not', 'arg', a); return;
  end if;
  if tok = '(' then
    select x.pos, x.ast into pos, a from ul.sel_parse_at(p_t, pos + 1, 0) x;
    if coalesce(p_t[pos], '') <> ')' then raise exception 'selector: a bracket is not closed' using errcode = 'UL422'; end if;
    pos := pos + 1; ast := a; return;
  end if;
  if lower(tok) in ('member', 'children', 'descendants', 'idescendants', 'leaves') and p_t[pos + 1] = '(' then
    if p_t[pos + 3] is distinct from ')' or p_t[pos + 2] is null then
      raise exception 'selector: %(X) names one member', lower(tok) using errcode = 'UL422'; end if;
    ast := jsonb_build_object('set', lower(tok), 'of', ul.sel_lit(p_t[pos + 2]) #>> '{}'); pos := pos + 4; return;
  end if;
  if tok !~ '^[A-Za-z_]' then raise exception 'selector: expected a field or a set, found "%"', tok using errcode = 'UL422'; end if;
  if lower(tok) in ('label', 'origin') then
    if p_t[pos + 1] is distinct from '(' or p_t[pos + 3] is distinct from ')' then
      raise exception 'selector: %(...) names one %', lower(tok), case when lower(tok) = 'label' then 'label set' else 'attribute' end using errcode = 'UL422'; end if;
    f := jsonb_build_object('f', lower(tok), 'of', p_t[pos + 2]); pos := pos + 4;
  elsif lower(tok) in ('code', 'name', 'level', 'leaf', 'parent', 'ancestor', 'state') then
    f := jsonb_build_object('f', lower(tok)); pos := pos + 1;
  else
    f := jsonb_build_object('f', 'attr', 'of', tok); pos := pos + 1;
  end if;
  op := lower(coalesce(p_t[pos], ''));
  if op in ('=', '<>', '<', '<=', '>', '>=', 'like') then
    if p_t[pos + 1] is null or p_t[pos + 1] in ('(', ')', ',') then raise exception 'selector: % needs a value', op using errcode = 'UL422'; end if;
    ast := jsonb_build_object('field', f, 'cmp', op, 'value', ul.sel_lit(p_t[pos + 1])); pos := pos + 2;
  elsif op = 'in' then
    if p_t[pos + 1] is distinct from '(' then raise exception 'selector: in takes a list in brackets' using errcode = 'UL422'; end if;
    pos := pos + 2; vals := '[]';
    loop
      if p_t[pos] is null then raise exception 'selector: a bracket is not closed' using errcode = 'UL422'; end if;
      vals := vals || jsonb_build_array(ul.sel_lit(p_t[pos]));
      pos := pos + 1;
      exit when p_t[pos] = ')';
      if p_t[pos] is distinct from ',' then raise exception 'selector: values in a list are separated by commas' using errcode = 'UL422'; end if;
      pos := pos + 1;
    end loop;
    pos := pos + 1; ast := jsonb_build_object('field', f, 'in', vals);
  elsif op = 'is' then
    if lower(coalesce(p_t[pos + 1], '')) = 'missing' then ast := jsonb_build_object('field', f, 'missing', true); pos := pos + 2;
    elsif lower(coalesce(p_t[pos + 1], '')) = 'not' and lower(coalesce(p_t[pos + 2], '')) = 'missing' then
      ast := jsonb_build_object('field', f, 'missing', false); pos := pos + 3;
    else raise exception 'selector: is is followed by missing or not missing' using errcode = 'UL422'; end if;
  elsif f->>'f' = 'leaf' then
    ast := jsonb_build_object('field', f, 'cmp', '=', 'value', true);
  else
    raise exception 'selector: % needs a comparison (= <> < <= > >= like in, or is missing)', coalesce(f->>'of', f->>'f') using errcode = 'UL422';
  end if;
end $function$;

revoke all on function ul.sel_parse_at(p_t text[], INOUT pos integer, p_level integer, OUT ast jsonb) from public;

grant execute on function ul.sel_parse_at(p_t text[], INOUT pos integer, p_level integer, OUT ast jsonb) to public;

grant execute on function ul.sel_parse_at(p_t text[], INOUT pos integer, p_level integer, OUT ast jsonb) to app;

grant execute on function ul.sel_parse_at(p_t text[], INOUT pos integer, p_level integer, OUT ast jsonb) to ledger_owner;

CREATE OR REPLACE FUNCTION ul.sel_sql(p_ast jsonb, p_dim integer)
 RETURNS text
 LANGUAGE plpgsql
 STABLE
AS $function$
declare f jsonb := p_ast->'field'; col text; aid int; v jsonb; num bool; s text;
begin
  if p_ast ? 'op' then
    if p_ast->>'op' = 'not' then return '(not coalesce(' || ul.sel_sql(p_ast->'arg', p_dim) || ', false))'; end if;
    return '(' || ul.sel_sql(p_ast->'args'->0, p_dim) || ' ' || (p_ast->>'op') || ' ' || ul.sel_sql(p_ast->'args'->1, p_dim) || ')';
  end if;
  if p_ast ? 'set' then
    s := quote_literal(p_ast->>'of');
    return case p_ast->>'set' when 'member' then 'b.code = ' || s when 'children' then 'b.parent = ' || s
      when 'descendants' then s || ' = any(b.ancestors)' when 'idescendants' then '(b.code = ' || s || ' or ' || s || ' = any(b.ancestors))'
      else '(b.leaf and (b.code = ' || s || ' or ' || s || ' = any(b.ancestors)))' end;
  end if;
  if f->>'f' in ('attr', 'origin') then
    select a.attr_id into aid from ul.attr_definition a where a.tenant_id = ul.t() and a.dim_id = p_dim and a.code = f->>'of';
    if aid is null then raise exception 'selector: % is not an attribute of this dimension', f->>'of' using errcode = 'UL422'; end if;
    if not ul.cleared((select sensitivity from ul.attr_definition where tenant_id = ul.t() and attr_id = aid)) then
      raise exception 'selector: attribute % is not readable by this caller', f->>'of' using errcode = 'UL403'; end if;
    col := format('(select ma.%s from ul.member_attr ma where ma.tenant_id = ul.t() and ma.member_id = b.member_id and ma.attr_id = %s and ma.tx_to is null and ma.model_id is null and ma.valid @> $1 limit 1)',
                  case when f->>'f' = 'attr' then 'value #>> ''{}''' else 'origin' end, aid);
  elsif f->>'f' = 'label' then
    if not exists (select 1 from ul.attr_definition a where a.tenant_id = ul.t() and a.dim_id = p_dim and a.code = f->>'of' and a.role = 'label') then
      raise exception 'selector: % is not a label set of this dimension', f->>'of' using errcode = 'UL422'; end if;
    col := format('ul.member_label(b.member_id, %L, $1)', f->>'of');
  elsif f->>'f' = 'name' then
    col := format('ul.member_label(b.member_id, %L, $1)', coalesce((select a.code from ul.attr_definition a where a.tenant_id = ul.t() and a.dim_id = p_dim
                                                                    and a.role = 'label' order by a.code = 'name' desc, a.code limit 1), 'name'));
  elsif f->>'f' = 'ancestor' then
    if p_ast ? 'missing' then return case when (p_ast->>'missing')::bool then 'cardinality(b.ancestors) = 0' else 'cardinality(b.ancestors) > 0' end; end if;
    if p_ast->>'cmp' = '=' then return quote_literal(p_ast->'value' #>> '{}') || ' = any(b.ancestors)'; end if;
    if p_ast->>'cmp' = '<>' then return 'not (' || quote_literal(p_ast->'value' #>> '{}') || ' = any(b.ancestors))'; end if;
    if p_ast ? 'in' then return 'b.ancestors && ' || quote_literal(array(select jsonb_array_elements_text(p_ast->'in'))::text) || '::text[]'; end if;
    raise exception 'selector: ancestor is compared with = or <>, or in' using errcode = 'UL422';
  else
    col := 'b.' || (f->>'f');                         -- code, level, leaf, parent, state: whitelisted by the parser
  end if;
  if p_ast ? 'missing' then return col || case when (p_ast->>'missing')::bool then ' is null' else ' is not null' end; end if;
  if p_ast ? 'in' then
    return '(' || col || ')::text = any(' || quote_literal(array(select jsonb_array_elements_text(p_ast->'in'))::text) || '::text[])';
  end if;
  v := p_ast->'value';
  if p_ast->>'cmp' = 'like' then
    return '(' || col || ')::text like ' || quote_literal(replace(replace(replace(replace(v #>> '{}', '\', '\\'), '%', '\%'), '_', '\_'), '*', '%'));
  end if;
  num := jsonb_typeof(v) = 'number';
  if f->>'f' = 'leaf' then return 'b.leaf ' || (p_ast->>'cmp') || ' ' || quote_literal(v #>> '{}') || '::bool'; end if;
  if num then
    return format('(case when (%s)::text ~ ''^-?[0-9]+(\.[0-9]+)?$'' then (%s)::text::numeric end) %s %s', col, col, p_ast->>'cmp', v #>> '{}');
  end if;
  return '(' || col || ')::text ' || (p_ast->>'cmp') || ' ' || quote_literal(v #>> '{}');
end $function$;

revoke all on function ul.sel_sql(p_ast jsonb, p_dim integer) from public;

grant execute on function ul.sel_sql(p_ast jsonb, p_dim integer) to public;

grant execute on function ul.sel_sql(p_ast jsonb, p_dim integer) to app;

grant execute on function ul.sel_sql(p_ast jsonb, p_dim integer) to ledger_owner;

CREATE OR REPLACE FUNCTION ul.sel_tokens(p_src text)
 RETURNS text[]
 LANGUAGE plpgsql
 IMMUTABLE
AS $function$
declare t text[]; bad text;
begin
  t := array(select m[1] from regexp_matches(coalesce(p_src, ''),
    '\s*("[^"]*"|-?[0-9]+(?:\.[0-9]+)?(?![A-Za-z_])|<>|<=|>=|[=<>(),]|[A-Za-z_][A-Za-z_0-9.:*-]*|\S)', 'g') m);
  select x into bad from unnest(t) x where x !~ '^("[^"]*"|-?[0-9]+(\.[0-9]+)?|<>|<=|>=|[=<>(),]|[A-Za-z_][A-Za-z_0-9.:*-]*)$' limit 1;
  if bad is not null then raise exception 'selector: "%" is not part of the language', bad using errcode = 'UL422'; end if;
  if cardinality(t) = 0 then raise exception 'a selector is not empty' using errcode = 'UL422'; end if;
  return t;
end $function$;

revoke all on function ul.sel_tokens(p_src text) from public;

grant execute on function ul.sel_tokens(p_src text) to public;

grant execute on function ul.sel_tokens(p_src text) to app;

grant execute on function ul.sel_tokens(p_src text) to ledger_owner;
