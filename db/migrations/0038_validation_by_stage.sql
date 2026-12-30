-- Master data step MD1, decision 226 (first part): validation by stage. ul.cs_findings (value_check, duplicate_code,
-- required_missing), a severity per check and stage (ul.check_severity: the application's row in check_severity, else
-- the platform default), ul.cs_stage_gate called from ul.cs_submit and ul.cs_approve, acknowledgements in cs_ack
-- (ul.cs_acknowledge, ledger.cs_acknowledge), ul.my_issues and ledger.my_issues, and the findings in ledger.cs_preview.
-- ul.attr_value_problem now holds the value checks that ul.attr_value_check raises. Tables and grants written by hand
-- (row security and its policy come with the tenant table's event trigger); functions from a fresh build's definitions
-- (db/tools/migration_draft.py), checked by scripts/check_migrations.sh.
set search_path = ul, public;
create table check_severity (
  tenant_id uuid not null, application_id int not null, check_code text not null,
  at_submit text not null check (at_submit in ('off', 'warn', 'error')), at_approve text not null check (at_approve in ('off', 'warn', 'error')),
  primary key (tenant_id, application_id, check_code),
  foreign key (tenant_id, application_id) references application);
create table cs_ack (
  tenant_id uuid not null, change_set_id uuid not null, item_no int not null, check_code text not null,
  ack_by uuid not null, ack_tx bigint not null, note text,
  primary key (tenant_id, change_set_id, item_no, check_code),
  foreign key (tenant_id, change_set_id) references change_set, foreign key (tenant_id, ack_by) references principal,
  foreign key (tenant_id, ack_tx) references commit_log);
grant select, insert, update, delete on ul.check_severity, ul.cs_ack to app;
grant select on ul.check_severity to ledger_owner;
grant select, insert on ul.cs_ack to ledger_owner;
set search_path = ul, public;
set check_function_bodies = off;   -- functions refer to each other; pg_dump loads them the same way
CREATE OR REPLACE FUNCTION ledger.cs_acknowledge(p_cs uuid, p_item integer, p_check text, p_note text DEFAULT NULL::text)
 RETURNS bigint
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'ul', 'pg_temp'
AS $function$
declare b ul.login_binding := ul.bind_login();
begin
  perform ul.cs_of_login(p_cs);
  return ul.cs_acknowledge(p_cs, p_item, p_check, b.principal_id, p_note);
end $function$;

alter function ledger.cs_acknowledge(p_cs uuid, p_item integer, p_check text, p_note text) owner to ledger_owner;

revoke all on function ledger.cs_acknowledge(p_cs uuid, p_item integer, p_check text, p_note text) from public;

grant execute on function ledger.cs_acknowledge(p_cs uuid, p_item integer, p_check text, p_note text) to ledger_login;

CREATE OR REPLACE FUNCTION ledger.cs_preview(p_cs uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'ul', 'pg_temp'
AS $function$
declare c ul.change_set := ul.cs_of_login(p_cs);
begin
  return jsonb_build_object('change_set', c.change_set_id, 'kind', c.kind, 'title', c.title, 'status', c.status,
    'effective', c.effective, 'created_by', c.created_by, 'fingerprint', encode(ul.cs_fingerprint(p_cs), 'hex'),
    'items', coalesce((select jsonb_agg(jsonb_build_object('item', i.item_no, 'kind', i.kind, 'op', i.op, 'key', i.object_key,
        'before', i.before, 'after', i.after, 'reason', i.reason, 'author', i.author_id, 'evidence', i.evidence,
        'validation', i.validation, 'outcome', i.outcome) order by i.item_no)
      from ul.change_item i where i.tenant_id = c.tenant_id and i.change_set_id = p_cs), '[]'::jsonb),
    'first_children', coalesce((select jsonb_agg(to_jsonb(f)) from ul.cs_first_children(p_cs) f), '[]'::jsonb),
    -- decision 226: the findings at the set's next stage, each with its severity and any acknowledgement
    'findings', coalesce((select jsonb_agg(to_jsonb(f)) from ul.cs_findings_at(p_cs, case when c.status = 'draft' then 'submit' else 'approve' end) f), '[]'::jsonb),
    -- decision 215: each operation, its selector, action and how many members it matched
    'operations', coalesce((select jsonb_agg(jsonb_build_object('op', o.op_no, 'dimension', (select code from ul.dim where tenant_id = o.tenant_id and dim_id = o.dim_id),
        'selector', o.selector, 'action', o.action, 'matched', o.matched, 'sample', to_jsonb(o.matched_codes[1:5])) order by o.op_no)
      from ul.change_op o where o.tenant_id = c.tenant_id and o.change_set_id = p_cs), '[]'::jsonb),
    -- decision 214: the members whose inherited values the set changes
    'follow_ons', coalesce((select jsonb_agg(to_jsonb(f)) from ul.cs_follow_ons(p_cs) f), '[]'::jsonb),
    -- a structure request's staged links (DH5's request inbox): each add, and each end with the parent it leaves
    'links', coalesce((select jsonb_agg(jsonb_build_object('op', l.cs_op, 'type', lt.code, 'member', ul.member_code(l.from_member_id),
        'parent', ul.member_code(coalesce(l.to_member_id, e.to_member_id)), 'from', lower(l.valid)) order by l.link_id)
      from ul.link l join ul.link_type lt on lt.tenant_id = l.tenant_id and lt.link_type_id = l.link_type_id
      left join ul.link e on e.tenant_id = l.tenant_id and e.link_id = l.ends_link_id
      where l.tenant_id = c.tenant_id and l.change_set_id = p_cs), '[]'::jsonb));
end $function$;

CREATE OR REPLACE FUNCTION ledger.my_issues()
 RETURNS TABLE(change_set uuid, title text, status text, item_no integer, check_code text, member text, message text, severity text)
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'ul', 'pg_temp'
AS $function$
declare b ul.login_binding := ul.bind_login();
begin
  return query select * from ul.my_issues(b.principal_id);
end $function$;

alter function ledger.my_issues() owner to ledger_owner;

revoke all on function ledger.my_issues() from public;

grant execute on function ledger.my_issues() to ledger_login;

CREATE OR REPLACE FUNCTION ul.attr_value_check()
 RETURNS trigger
 LANGUAGE plpgsql
AS $function$
declare why text;
begin
  new.origin := coalesce(new.origin, 'typed');   -- a writer that names every column (ul.dated_set) types its value
  if new.origin = 'typed' then
    why := ul.attr_value_problem(new.attr_id, new.member_id, new.value, new.valid);
  elsif (select data_type from ul.attr_definition where tenant_id = new.tenant_id and attr_id = new.attr_id) in ('number', 'percent', 'decimal') then
    why := ul.attr_value_problem(new.attr_id, null, new.value, 'empty');   -- an inherited number is still a number in range
  end if;
  if why is not null then raise exception '%', why using errcode = 'UL422'; end if;
  return new;
end $function$;

CREATE OR REPLACE FUNCTION ul.attr_value_problem(p_attr integer, p_member integer, p_value jsonb, p_valid daterange)
 RETURNS text
 LANGUAGE plpgsql
 STABLE
AS $function$
declare a ul.attr_definition; ck jsonb; n numeric;
begin
  select * into a from ul.attr_definition where tenant_id = ul.t() and attr_id = p_attr;
  ck := coalesce(a.checks, '{}');
  if a.data_type = 'list' and not (a.allowed @> jsonb_build_array(p_value)) then
    return format('value %s is not allowed for %s', p_value, a.code); end if;
  -- a number is a JSON number or exact decimal text ("111000.00"), so no value need pass through a float
  if a.data_type in ('number', 'percent', 'decimal') and not (jsonb_typeof(p_value) = 'number'
       or (jsonb_typeof(p_value) = 'string' and (p_value #>> '{}') ~ '^-?[0-9]+(\.[0-9]+)?$')) then
    return format('attribute %s takes a number, not %s', a.code, p_value); end if;
  if a.data_type in ('number', 'percent', 'decimal') then
    n := (p_value #>> '{}')::numeric;
    if (ck ? 'min' and n < (ck->>'min')::numeric) or (ck ? 'max' and n > (ck->>'max')::numeric) then
      return format('attribute %s takes %s to %s, not %s', a.code, coalesce(ck->>'min', 'any'), coalesce(ck->>'max', 'any'), n); end if;
  end if;
  if ck ? 'format' and not ((p_value #>> '{}') ~ (ck->>'format')) then
    return format('attribute %s value "%s" does not match the format %s', a.code, p_value #>> '{}', ck->>'format'); end if;
  if coalesce((ck->>'unique')::bool, false) and exists (
       select 1 from ul.member_attr o where o.tenant_id = ul.t() and o.attr_id = p_attr and o.member_id is distinct from p_member
         and o.tx_to is null and o.valid && p_valid and o.value = p_value) then
    return format('attribute %s value %s is held by another member on those dates (unique within %s)', a.code, p_value,
      (select code from ul.dim where tenant_id = ul.t() and dim_id = a.dim_id)); end if;
  -- set only at creation: a member's later rows may carry the same value (a split of its dates), never another
  if coalesce((ck->>'set_once')::bool, false) and exists (
       select 1 from ul.member_attr o where o.tenant_id = ul.t() and o.attr_id = p_attr and o.member_id = p_member
         and o.origin = 'typed' and o.value <> p_value) then
    return format('attribute %s is set only at creation', a.code); end if;
  return null;
end $function$;

revoke all on function ul.attr_value_problem(p_attr integer, p_member integer, p_value jsonb, p_valid daterange) from public;

grant execute on function ul.attr_value_problem(p_attr integer, p_member integer, p_value jsonb, p_valid daterange) to public;

grant execute on function ul.attr_value_problem(p_attr integer, p_member integer, p_value jsonb, p_valid daterange) to app;

grant execute on function ul.attr_value_problem(p_attr integer, p_member integer, p_value jsonb, p_valid daterange) to ledger_owner;

CREATE OR REPLACE FUNCTION ul.check_severity(p_app integer, p_check text, p_stage text)
 RETURNS text
 LANGUAGE sql
 STABLE
AS $function$
  select coalesce(
    (select case when p_stage = 'submit' then s.at_submit else s.at_approve end from ul.check_severity s
     where s.tenant_id = ul.t() and s.application_id = p_app and s.check_code = p_check),
    case p_check when 'value_check' then 'error'
                 when 'duplicate_code' then 'warn'   -- another open request may be withdrawn; an application can make it an error
                 when 'required_missing' then case when p_stage = 'submit' then 'warn' else 'error' end
                 else 'warn' end) $function$;

revoke all on function ul.check_severity(p_app integer, p_check text, p_stage text) from public;

grant execute on function ul.check_severity(p_app integer, p_check text, p_stage text) to public;

grant execute on function ul.check_severity(p_app integer, p_check text, p_stage text) to app;

grant execute on function ul.check_severity(p_app integer, p_check text, p_stage text) to ledger_owner;

CREATE OR REPLACE FUNCTION ul.cs_acknowledge(p_cs uuid, p_item integer, p_check text, p_who uuid, p_note text DEFAULT NULL::text)
 RETURNS bigint
 LANGUAGE plpgsql
AS $function$
declare t bigint; sev text;
begin
  select f.severity into sev from ul.cs_findings_at(p_cs, (select case when status = 'draft' then 'submit' else 'approve' end
                                                          from ul.change_set where tenant_id = ul.t() and change_set_id = p_cs)) f
  where f.item_no = p_item and f.check_code = p_check;
  if sev is null then raise exception 'item % has no % finding to acknowledge', p_item, p_check using errcode = 'UL422'; end if;
  if sev = 'error' then raise exception 'item %''s % finding is an error at this stage: it is fixed, not acknowledged', p_item, p_check using errcode = 'UL422'; end if;
  t := ul.begin_commit(p_who, 'config', sha256(convert_to(p_cs::text || p_item || p_check, 'utf8')));
  insert into ul.cs_ack values (ul.t(), p_cs, p_item, p_check, p_who, t, p_note)
  on conflict (tenant_id, change_set_id, item_no, check_code) do nothing;
  return t;
end $function$;

revoke all on function ul.cs_acknowledge(p_cs uuid, p_item integer, p_check text, p_who uuid, p_note text) from public;

grant execute on function ul.cs_acknowledge(p_cs uuid, p_item integer, p_check text, p_who uuid, p_note text) to public;

grant execute on function ul.cs_acknowledge(p_cs uuid, p_item integer, p_check text, p_who uuid, p_note text) to app;

grant execute on function ul.cs_acknowledge(p_cs uuid, p_item integer, p_check text, p_who uuid, p_note text) to ledger_owner;

CREATE OR REPLACE FUNCTION ul.cs_approve(p_cs uuid, p_approver uuid, p_preview_hash bytea)
 RETURNS void
 LANGUAGE plpgsql
AS $function$
declare c ul.change_set; t bigint; v_who text; v_n int;
begin
  select * into c from ul.change_set where tenant_id = ul.t() and change_set_id = p_cs;
  if c.status <> 'submitted' then raise exception 'change set % is %, not submitted', c.title, c.status; end if;
  if p_preview_hash is distinct from ul.cs_fingerprint(p_cs) then
    raise exception 'the preview you approved is out of date; preview again'; end if;
  -- decision 118: a structure change is an access change. Nobody approves one that would let its own requester, or the
  -- approver, read members they cannot read today (moving a hidden entity under a node they are responsible for)
  select string_agg(distinct coalesce(p.display_name, g.principal_id::text), ', '), count(distinct (g.principal_id, g.member_id)) into v_who, v_n
  from ul.cs_access_gain(p_cs) g left join ul.principal p on p.tenant_id = ul.t() and p.principal_id = g.principal_id
  where g.principal_id in (c.created_by, p_approver);
  if v_n > 0 then
    raise exception using errcode = 'UL403', message = format('change set %s would give %s access to %s more member(s); someone whose access it does not change must approve it, or it changes',
      c.title, v_who, v_n), detail = jsonb_build_object('change_set', p_cs, 'gains', v_n)::text; end if;
  -- decision 181: the dimension's policy says who approves
  perform ul.cs_policy_check(p_cs, 'approve', p_approver);
  -- decision 226: a finding that is an error at approve stops it
  perform ul.cs_stage_gate(p_cs, 'approve');
  t := ul.begin_commit(p_approver, 'config', p_preview_hash);
  update ul.change_set set status = 'approved', approved_by = p_approver, approved_tx = t, preview_hash = p_preview_hash
  where tenant_id = ul.t() and change_set_id = p_cs;
end $function$;

CREATE OR REPLACE FUNCTION ul.cs_findings(p_cs uuid)
 RETURNS TABLE(item_no integer, check_code text, member text, message text)
 LANGUAGE sql
 STABLE
AS $function$
  with c as (select * from ul.change_set where tenant_id = ul.t() and change_set_id = p_cs),
  it as (select i.* from ul.change_item i where i.tenant_id = ul.t() and i.change_set_id = p_cs and i.outcome is distinct from 'rejected')
  -- a typed value the attribute's checks refuse, read against the values as they stand
  select it.item_no, 'value_check', it.object_key->>'code', ul.attr_value_problem(a.attr_id, m.member_id, it.after->'value',
           daterange(coalesce((select effective from c), current_date), null))
  from it join ul.dim d on d.tenant_id = ul.t() and d.application_id = (select application_id from c) and d.code = it.object_key->>'dim'
  join ul.attr_definition a on a.tenant_id = ul.t() and a.dim_id = d.dim_id and a.code = it.object_key->>'attr'
  left join ul.member m on m.tenant_id = ul.t() and m.dim_id = d.dim_id and m.code = it.object_key->>'code'
  where it.kind = 'attribute' and it.op = 'set' and ul.attr_value_problem(a.attr_id, m.member_id, it.after->'value',
           daterange(coalesce((select effective from c), current_date), null)) is not null
  union all
  -- the same member added in another open change set
  select it.item_no, 'duplicate_code', it.object_key->>'code',
         format('%s %s is also added in "%s" (%s)', it.object_key->>'dim', it.object_key->>'code', o.title, o.status)
  from it join ul.change_item oi on oi.tenant_id = ul.t() and oi.change_set_id <> p_cs and oi.kind = 'member' and oi.op = 'add' and oi.object_key = it.object_key
  join ul.change_set o on o.tenant_id = ul.t() and o.change_set_id = oi.change_set_id and o.status in ('draft', 'submitted', 'approved')
  where it.kind = 'member' and it.op = 'add'
  union all
  -- a member added without a required attribute
  select it.item_no, 'required_missing', it.object_key->>'code', format('%s %s has no %s', it.object_key->>'dim', it.object_key->>'code', a.code)
  from it join ul.dim d on d.tenant_id = ul.t() and d.application_id = (select application_id from c) and d.code = it.object_key->>'dim'
  join ul.attr_definition a on a.tenant_id = ul.t() and a.dim_id = d.dim_id and a.required and a.source = 'value'
  where it.kind = 'member' and it.op = 'add'
    and not exists (select 1 from it x where x.kind = 'attribute' and x.op = 'set' and x.object_key->>'dim' = it.object_key->>'dim'
                      and x.object_key->>'code' = it.object_key->>'code' and x.object_key->>'attr' = a.code)
  order by 1, 2 $function$;

revoke all on function ul.cs_findings(p_cs uuid) from public;

grant execute on function ul.cs_findings(p_cs uuid) to public;

grant execute on function ul.cs_findings(p_cs uuid) to app;

grant execute on function ul.cs_findings(p_cs uuid) to ledger_owner;

CREATE OR REPLACE FUNCTION ul.cs_findings_at(p_cs uuid, p_stage text)
 RETURNS TABLE(item_no integer, check_code text, member text, message text, severity text, acknowledged_by text, acknowledged_tx bigint)
 LANGUAGE sql
 STABLE
AS $function$
  select f.item_no, f.check_code, f.member, f.message,
         ul.check_severity((select application_id from ul.change_set where tenant_id = ul.t() and change_set_id = p_cs), f.check_code, p_stage),
         (select p.display_name from ul.principal p where p.tenant_id = ul.t() and p.principal_id = k.ack_by), k.ack_tx
  from ul.cs_findings(p_cs) f
  left join ul.cs_ack k on k.tenant_id = ul.t() and k.change_set_id = p_cs and k.item_no = f.item_no and k.check_code = f.check_code
  where ul.check_severity((select application_id from ul.change_set where tenant_id = ul.t() and change_set_id = p_cs), f.check_code, p_stage) <> 'off' $function$;

revoke all on function ul.cs_findings_at(p_cs uuid, p_stage text) from public;

grant execute on function ul.cs_findings_at(p_cs uuid, p_stage text) to public;

grant execute on function ul.cs_findings_at(p_cs uuid, p_stage text) to app;

grant execute on function ul.cs_findings_at(p_cs uuid, p_stage text) to ledger_owner;

CREATE OR REPLACE FUNCTION ul.cs_stage_gate(p_cs uuid, p_stage text)
 RETURNS void
 LANGUAGE plpgsql
AS $function$
declare n int; msg text;
begin
  select count(*), string_agg(format('item %s: %s', f.item_no, f.message), '; ' order by f.item_no) into n, msg
  from ul.cs_findings_at(p_cs, p_stage) f where f.severity = 'error';
  if n > 0 then
    raise exception 'change set has % finding(s) that stop its %: %', n, case when p_stage = 'submit' then 'submission' else 'approval' end, msg
      using errcode = 'UL422'; end if;
end $function$;

revoke all on function ul.cs_stage_gate(p_cs uuid, p_stage text) from public;

grant execute on function ul.cs_stage_gate(p_cs uuid, p_stage text) to public;

grant execute on function ul.cs_stage_gate(p_cs uuid, p_stage text) to app;

grant execute on function ul.cs_stage_gate(p_cs uuid, p_stage text) to ledger_owner;

CREATE OR REPLACE FUNCTION ul.cs_submit(p_cs uuid)
 RETURNS void
 LANGUAGE plpgsql
AS $function$
begin
  perform ul.cs_draft(p_cs);
  -- decision 181: the dimension's policy says who may request
  perform ul.cs_policy_check(p_cs, 'submit', (select created_by from ul.change_set where tenant_id = ul.t() and change_set_id = p_cs));
  -- decision 226: a finding that is an error at submit stops it
  perform ul.cs_stage_gate(p_cs, 'submit');
  update ul.change_set set status = 'submitted' where tenant_id = ul.t() and change_set_id = p_cs;
end $function$;

CREATE OR REPLACE FUNCTION ul.my_issues(p_who uuid)
 RETURNS TABLE(change_set uuid, title text, status text, item_no integer, check_code text, member text, message text, severity text)
 LANGUAGE sql
 STABLE
AS $function$
  select c.change_set_id, c.title, c.status, f.item_no, f.check_code, f.member, f.message, f.severity
  from ul.change_set c cross join lateral ul.cs_findings_at(c.change_set_id, case when c.status = 'draft' then 'submit' else 'approve' end) f
  where c.tenant_id = ul.t() and c.created_by = p_who and c.status in ('draft', 'submitted', 'approved') and f.acknowledged_by is null
  order by c.title, f.item_no $function$;

revoke all on function ul.my_issues(p_who uuid) from public;

grant execute on function ul.my_issues(p_who uuid) to public;

grant execute on function ul.my_issues(p_who uuid) to app;

grant execute on function ul.my_issues(p_who uuid) to ledger_owner;
