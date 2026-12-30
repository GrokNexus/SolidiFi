-- Decision 180, its last part (dimensions step DH0): a change set that gives a booked member its first child in a
-- tree must stage a lineage link from the member to one of its new children (the direct child), which takes the
-- member's history in as-is reads; ul.cs_first_children lists each such member, ledger.cs_preview shows them and
-- ul.cs_apply refuses the set while one has no direct child. Functions from a fresh build's definitions
-- (db/tools/migration_draft.py), checked by scripts/check_migrations.sh. No table changes.
set search_path = ul, public;
set check_function_bodies = off;   -- functions refer to each other; pg_dump loads them the same way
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
    'first_children', coalesce((select jsonb_agg(to_jsonb(f)) from ul.cs_first_children(p_cs) f), '[]'::jsonb));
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
  -- decision 206: a vendor upgrade's conflict item (the vendor and the customer both changed it) applies only if accepted
  for ci in select * from ul.change_item i where i.tenant_id = ul.t() and i.change_set_id = p_cs and i.outcome is distinct from 'rejected'
              and (not coalesce(i.evidence ? 'conflict', false) or i.outcome = 'accepted') order by i.item_no loop
    perform ul.ci_check(ci); end loop;
  if ul.cs_fingerprint(p_cs) is distinct from c.preview_hash then
    raise exception 'structure or data changed since change set % was approved; preview and approve again', c.title; end if;
  -- decision 180: a booked member's first child needs a direct child that takes its history by lineage
  select * into e from ul.cs_first_children(p_cs) f where f.direct is null limit 1;
  if e.member is not null then
    raise exception '% has facts and gets its first child in % on % (decision 180): add a direct child and a lineage link from % to it in this change set',
      e.member, e.tree, coalesce(e.on_date::text, 'every date'), e.member using errcode = 'UL422'; end if;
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
  -- decision 203: an item a reviewer rejected is left out; a link staged by codes (a pack's) is written here too
  for ci in select * from ul.change_item i where i.tenant_id = ul.t() and i.change_set_id = p_cs
              and (i.kind <> 'link' or not i.object_key ? 'staged_link') and i.outcome is distinct from 'rejected'
              and (not coalesce(i.evidence ? 'conflict', false) or i.outcome = 'accepted') order by i.item_no loop
    perform ul.ci_apply(ci, t); end loop;
  -- decision 206: an applied vendor upgrade records the release it installs
  if c.kind = 'vendor_upgrade' then
    insert into ul.vendor_pack_install (tenant_id, pack_code, version, manifest_sha256, installed_by, tx)
    values (ul.t(), c.source->>'pack', (c.source->>'version')::int, decode(c.source->>'sha256', 'hex'), p_actor, t);
  end if;
  -- decision 200: the catalogue image of this commit, compiled in the same transaction (an error rolls the set back)
  perform ul.catalogue_publish(c.application_id, t);
  update ul.change_set set status = 'applied', applied_tx = t where tenant_id = ul.t() and change_set_id = p_cs;
  perform set_config('ul.cs_applying', '', true);
  return t;
end $function$;

CREATE OR REPLACE FUNCTION ul.cs_first_children(p_cs uuid)
 RETURNS TABLE(tree text, member text, on_date date, children text[], direct text)
 LANGUAGE plpgsql
 STABLE
AS $function$
declare r record; v_col text; v_booked bool;
begin
  for r in
    select l.link_type_id, lt.code lt_code, l.to_member_id m, lower(l.valid) d, lt.from_dim_id dim,
           array_agg(l.from_member_id order by l.from_member_id) kids
    from ul.link l join ul.link_type lt on lt.tenant_id = l.tenant_id and lt.link_type_id = l.link_type_id and lt.semantic = 'hierarchy'
    where l.tenant_id = ul.t() and l.change_set_id = p_cs and l.cs_op = 'add' and l.to_member_id is not null
      and not exists (select 1 from ul.link o where o.tenant_id = l.tenant_id and o.link_type_id = l.link_type_id and o.to_member_id = l.to_member_id
                        and o.change_set_id is null and o.tx_to is null and o.valid @> coalesce(lower(l.valid), '-infinity'::date)
                        and not exists (select 1 from ul.link e where e.tenant_id = o.tenant_id and e.change_set_id = p_cs and e.cs_op = 'end'
                                          and e.ends_link_id = o.link_id))
    group by l.link_type_id, lt.code, l.to_member_id, lower(l.valid), lt.from_dim_id
  loop
    v_col := ul.dim_column(r.dim);
    if v_col is null then continue; end if;
    execute format('select exists (select 1 from ul.claim c where c.tenant_id = ul.t() and c.%I = $1
                      and not exists (select 1 from ul.engine_origin eo where eo.tenant_id = c.tenant_id and eo.origin_id = c.origin_id))', v_col)
      into v_booked using r.m;
    if not v_booked then continue; end if;
    tree := r.lt_code; member := ul.member_code(r.m); on_date := r.d;
    children := array(select ul.member_code(k) from unnest(r.kids) k order by 1);
    direct := (select ul.member_code(x.to_member_id) from ul.link x join ul.link_type xt on xt.tenant_id = x.tenant_id and xt.link_type_id = x.link_type_id
               where x.tenant_id = ul.t() and xt.semantic = 'lineage' and x.from_member_id = r.m and x.to_member_id = any (r.kids) and x.tx_to is null
                 and ((x.change_set_id = p_cs and x.cs_op = 'add') or x.change_set_id is null)
                 and x.valid @> coalesce(r.d, '-infinity'::date)
               order by x.to_member_id limit 1);
    return next;
  end loop;
end $function$;

revoke all on function ul.cs_first_children(p_cs uuid) from public;

grant execute on function ul.cs_first_children(p_cs uuid) to public;

grant execute on function ul.cs_first_children(p_cs uuid) to app;

grant execute on function ul.cs_first_children(p_cs uuid) to ledger_owner;
