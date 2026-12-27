-- Decision 150's speed test: five reads, each written for the three shapes (a today, b grain dictionary, c sorted list).
-- Each read is wrapped in a checksum (rows, total, a weighted total) so the three shapes must return the same answer.
-- Every read runs once to warm the cache, then five times; the median is recorded.
\set ON_ERROR_STOP on
create or replace function bench(p_name text, p_shape text, p_sql text, p_runs int default 5)
returns table (name text, shape text, median_ms numeric, min_ms numeric, rows bigint, total numeric, weighted numeric)
language plpgsql as $$
declare t0 timestamptz; ms numeric[] := '{}'; r record; i int;
begin
  execute format('select count(*) n, sum(v) t, sum(v * k) w from (%s) q', p_sql) into r;    -- warm
  for i in 1 .. p_runs loop
    t0 := clock_timestamp();
    execute format('select count(*) n, sum(v) t, sum(v * k) w from (%s) q', p_sql) into r;
    ms := ms || round(extract(epoch from clock_timestamp() - t0) * 1000, 1);
  end loop;
  return query select p_name, p_shape, (select percentile_disc(0.5) within group (order by x) from unnest(ms) x),
                      (select min(x) from unnest(ms) x), r.n, r.t, r.w;
end $$;

-- grain id -> one dimension's member (a view a reader joins after aggregating by grain_id)
create or replace view grain_dim as
select g.grain_id, m.dim_id, q.member_id from ul_grain g cross join unnest(g.quals) q(member_id) join member m using (member_id);

create temp table result as select * from bench('x', 'x', 'select 0::numeric v, 0::numeric k') limit 0;

-- Q1 grid page: Opex forecast, 10 entities, 12 months, accounts 1101-1200, by account x cost centre x month
insert into result select * from bench('Q1 grid page', 'a today', $q$
  select account_id::numeric * 1e6 + d1 * 100 + period_id k, sum(amount) v from claim_a
  where scenario_id = 2 and period_id between 13 and 24 and entity_id between 1 and 10 and account_id between 1101 and 1200
  group by account_id, d1, period_id $q$);
insert into result select * from bench('Q1 grid page', 'b grain', $q$
  select x.account_id::numeric * 1e6 + gd.member_id * 100 + x.period_id k, sum(x.s) v
  from (select account_id, grain_id, period_id, sum(amount) s from claim_b
        where scenario_id = 2 and period_id between 13 and 24 and entity_id between 1 and 10 and account_id between 1101 and 1200
        group by 1, 2, 3) x
  join grain_dim gd on gd.grain_id = x.grain_id and gd.dim_id = 3
  group by x.account_id, gd.member_id, x.period_id $q$);
insert into result select * from bench('Q1 grid page', 'c sorted list', $q$
  select x.account_id::numeric * 1e6 + q.member_id * 100 + x.period_id k, sum(x.s) v
  from (select account_id, quals, period_id, sum(amount) s from claim_c
        where scenario_id = 2 and period_id between 13 and 24 and entity_id between 1 and 10 and account_id between 1101 and 1200
        group by 1, 2, 3) x
  cross join unnest(x.quals) q(member_id) join member m on m.member_id = q.member_id and m.dim_id = 3
  group by x.account_id, q.member_id, x.period_id $q$);

-- Q2 close-month trial balance (what consolidation reads): actual, one month, every entity, by entity x account x flow x counterparty
insert into result select * from bench('Q2 close-month TB', 'a today', $q$
  select entity_id::numeric * 1e12 + account_id * 1e8 + flow_id * 1e4 + coalesce(counterparty_id, 0) k, sum(amount) v from claim_a
  where scenario_id = 1 and period_id = 12
  group by entity_id, account_id, flow_id, counterparty_id $q$);
insert into result select * from bench('Q2 close-month TB', 'b grain', $q$
  select x.entity_id::numeric * 1e12 + x.account_id * 1e8 + g.flow * 1e4 + coalesce(g.cp, 0) k, sum(x.s) v
  from (select entity_id, account_id, grain_id, sum(amount) s from claim_b where scenario_id = 1 and period_id = 12 group by 1, 2, 3) x
  join (select grain_id, max(member_id) filter (where dim_id = 6) flow, max(member_id) filter (where dim_id = 8) cp
        from grain_dim where dim_id in (6, 8) group by grain_id) g on g.grain_id = x.grain_id
  group by x.entity_id, x.account_id, g.flow, g.cp $q$);
insert into result select * from bench('Q2 close-month TB', 'c sorted list', $q$
  select x.entity_id::numeric * 1e12 + x.account_id * 1e8 + g.flow * 1e4 + coalesce(g.cp, 0) k, sum(x.s) v
  from (select entity_id, account_id, quals, sum(amount) s from claim_c where scenario_id = 1 and period_id = 12 group by 1, 2, 3) x
  cross join lateral (select max(q) filter (where m.dim_id = 6) flow, max(q) filter (where m.dim_id = 8) cp
                      from unnest(x.quals) q join member m on m.member_id = q) g
  group by x.entity_id, x.account_id, g.flow, g.cp $q$);

-- Q3 two-basis variance (decision 146): forecast minus actual, a year, by entity x account; no qualifier involved
insert into result select * from bench('Q3 two-basis variance', 'a today', $q$
  select entity_id::numeric * 1e6 + account_id k, sum(amount) filter (where scenario_id = 2) - sum(amount) filter (where scenario_id = 1) v
  from claim_a where period_id between 1 and 12 group by entity_id, account_id $q$);
insert into result select * from bench('Q3 two-basis variance', 'b grain', $q$
  select entity_id::numeric * 1e6 + account_id k, sum(amount) filter (where scenario_id = 2) - sum(amount) filter (where scenario_id = 1) v
  from claim_b where period_id between 1 and 12 group by entity_id, account_id $q$);
insert into result select * from bench('Q3 two-basis variance', 'c sorted list', $q$
  select entity_id::numeric * 1e6 + account_id k, sum(amount) filter (where scenario_id = 2) - sum(amount) filter (where scenario_id = 1) v
  from claim_c where period_id between 1 and 12 group by entity_id, account_id $q$);

-- Q4 filter by one qualifier: actual revenue for one product, every month, by entity x month
insert into result select * from bench('Q4 one product', 'a today', $q$
  select entity_id::numeric * 100 + period_id k, sum(amount) v from claim_a where scenario_id = 1 and d2 = 3005
  group by entity_id, period_id $q$);
insert into result select * from bench('Q4 one product', 'b grain', $q$
  select entity_id::numeric * 100 + period_id k, sum(amount) v from claim_b
  where scenario_id = 1 and grain_id = any (array(select grain_id from ul_grain where quals @> array[3005]))
  group by entity_id, period_id $q$);
insert into result select * from bench('Q4 one product', 'c sorted list', $q$
  select entity_id::numeric * 100 + period_id k, sum(amount) v from claim_c where scenario_id = 1 and quals @> array[3005]
  group by entity_id, period_id $q$);

-- Q5 trial-balance totals for a whole year of actuals at full grain (what TB totals and the DuckDB copy are built from)
insert into result select * from bench('Q5 full-grain TB, 12 months', 'a today', $q$
  select entity_id::numeric + account_id + period_id k, sum(amount) v from claim_a where scenario_id = 1 and period_id between 1 and 12
  group by entity_id, account_id, period_id, flow_id, origin_id, counterparty_id, d1, d2, d3, d4 $q$, 3);
insert into result select * from bench('Q5 full-grain TB, 12 months', 'b grain', $q$
  select entity_id::numeric + account_id + period_id k, sum(amount) v from claim_b where scenario_id = 1 and period_id between 1 and 12
  group by entity_id, account_id, period_id, grain_id $q$, 3);
insert into result select * from bench('Q5 full-grain TB, 12 months', 'c sorted list', $q$
  select entity_id::numeric + account_id + period_id k, sum(amount) v from claim_c where scenario_id = 1 and period_id between 1 and 12
  group by entity_id, account_id, period_id, quals $q$, 3);

select name, shape, median_ms, min_ms, rows, total, weighted from result order by name, shape;

select 'size' as what, c.relname, pg_size_pretty(pg_total_relation_size(c.oid)) size, pg_total_relation_size(c.oid) bytes
from pg_class c where c.relname in ('claim_a_1','claim_a_2','claim_b_1','claim_b_2','claim_c_1','claim_c_2','ul_grain') order by 2;
select count(*) facts from claim_a;
select count(*) grains, avg(cardinality(quals))::numeric(4,2) avg_quals from ul_grain;
