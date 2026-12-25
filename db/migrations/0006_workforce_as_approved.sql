-- Decision 123 (section 12 item 82, Pentatope's "Close the workforce leak", 2026-12-25 13:25): ul.workforce reads, for a
-- person who may not see a position's pay, the pay and the grouping as at the newest approved snapshot, and leaves
-- retracted claims out. Drafted by db/tools/migration_draft.py from a database at migration 0005 and a fresh build, then read.
set search_path = ul, public;
set check_function_bodies = off;   -- functions refer to each other; pg_dump loads them the same way
CREATE OR REPLACE FUNCTION ul.workforce(p_app integer, p_scenario integer, p_period integer, p_path text[], p_k integer DEFAULT 3, p_measure text DEFAULT 'Salaries'::text, p_hc text DEFAULT 'Headcount'::text)
 RETURNS TABLE(group_member integer, headcount numeric, positions integer, pay numeric, suppressed boolean)
 LANGUAGE plpgsql
AS $function$
declare v_caller text := coalesce(nullif(current_setting('ul.clearance', true), ''), 'internal');
        v_slot int; v_date date; v_m int; v_h int; v_view text := ul.reader_view(); v_cut bigint; v_ltx bigint;
begin
  -- Decision 123 (section 12 item 82, Pentatope's "Close the workforce leak", 2026-12-25 13:25): k stops a person reading
  -- one position's pay, not the difference between two reads. For a person's read (ul.reader_view), the claims more
  -- sensitive than them are read as at the newest approved snapshot (ul.hidden_cut), and, when they may not see a
  -- position's pay, so is the grouping (the links the path walks): moving a position between groups after an approval
  -- moves nothing they read. Before anything is approved such a reader gets no groups. The service reads as now.
  if v_view is not null then
    v_cut := ul.hidden_cut(p_scenario, (select max(l.tx) from ul.commit_log l where l.tenant_id = ul.t()));
    if ul.sensitivity_rank(v_view) < ul.sensitivity_rank('personal') then
      if v_cut is null then return; end if;
      v_ltx := v_cut;
    end if;
  end if;
  select d.slot into v_slot from ul.dim d where d.tenant_id = ul.t() and d.application_id = p_app and d.code = 'Position';
  select p.ends into v_date from ul.period p where p.tenant_id = ul.t() and p.period_id = p_period;
  select m.member_id into v_m from ul.member m join ul.dim d on d.tenant_id = m.tenant_id and d.dim_id = m.dim_id and d.role = 'account'
   where m.tenant_id = ul.t() and d.application_id = p_app and m.code = p_measure;
  select m.member_id into v_h from ul.member m join ul.dim d on d.tenant_id = m.tenant_id and d.dim_id = m.dim_id and d.role = 'account'
   where m.tenant_id = ul.t() and d.application_id = p_app and m.code = p_hc;
  perform set_config('ul.clearance', 'restricted', true);
  return query execute format($q$
    with pm as (select start_id, end_id, weight from ul.path_map($1, $2, $3, $9)),
    c as (select c.d%s as pos, c.account_id, sum(c.amount) amt from ul.claim c
          where c.tenant_id = ul.t() and c.scenario_id = $4 and c.period_id = $5 and c.workspace_id is null
            and c.d%s is not null and c.account_id in ($6, $7)
            -- a claim counts as at the read's cut: now, or the approved commit for what the reader may not see
            and ($10::text is null or ul.sensitivity_rank(c.sensitivity) <= ul.sensitivity_rank($10) or c.tx <= $11)
            and not exists (select 1 from ul.claim_retraction r where r.tenant_id = c.tenant_id and r.scenario_class = c.scenario_class
                            and r.fiscal_year = c.fiscal_year and r.claim_id = c.claim_id
                            and ($10::text is null or ul.sensitivity_rank(c.sensitivity) <= ul.sensitivity_rank($10) or r.tx <= $11))
          group by 1, 2),
    g as (select pm.end_id, sum(case when c.account_id = $6 then c.amt * pm.weight end) pay,
                 sum(case when c.account_id = $7 then c.amt * pm.weight / 100 end) hc,
                 count(distinct c.pos) filter (where c.account_id = $7)::int n
          from c join pm on pm.start_id = c.pos group by 1)
    select end_id, coalesce(hc, 0), n, case when n >= $8 then ul.round_half_even(pay, 0) end, n < $8 from g$q$, v_slot, v_slot)
    using p_app, p_path, v_date, p_scenario, p_period, v_m, v_h, p_k, v_ltx, v_view, v_cut;
  perform set_config('ul.clearance', v_caller, true);
end $function$;
