-- Fourth run: today's shape against the grain dictionary's better reads (queries2.sql), interleaved a, b, a, b, a, b
-- so drift in the machine's cache affects both alike (the third run showed about 1.2 to 1.5 times drift over an hour).
\set ON_ERROR_STOP on
create temp table result as select * from bench('x', 'x', 'select 0::numeric v, 0::numeric k') limit 0;
\set qa1 'select account_id::numeric * 1e6 + d1 * 100 + period_id k, sum(amount) v from claim_a where scenario_id = 2 and period_id between 13 and 24 and entity_id between 1 and 10 and account_id between 1101 and 1200 group by account_id, d1, period_id'
\set qb1 'select x.account_id::numeric * 1e6 + gm.member_id * 100 + x.period_id k, sum(x.s) v from (select account_id, grain_id, period_id, sum(amount) s from claim_b where scenario_id = 2 and period_id between 13 and 24 and entity_id between 1 and 10 and account_id between 1101 and 1200 group by 1, 2, 3) x join ul_grain_member gm on gm.dim_id = 3 and gm.grain_id = x.grain_id group by x.account_id, gm.member_id, x.period_id'
\set qa2 'select entity_id::numeric * 1e12 + account_id * 1e8 + flow_id * 1e4 + coalesce(counterparty_id, 0) k, sum(amount) v from claim_a where scenario_id = 1 and period_id = 12 group by entity_id, account_id, flow_id, counterparty_id'
\set qb2 'select x.entity_id::numeric * 1e12 + x.account_id * 1e8 + f.member_id * 1e4 + coalesce(cp.member_id, 0) k, sum(x.s) v from (select entity_id, account_id, grain_id, sum(amount) s from claim_b where scenario_id = 1 and period_id = 12 group by 1, 2, 3) x join ul_grain_member f on f.dim_id = 6 and f.grain_id = x.grain_id left join ul_grain_member cp on cp.dim_id = 8 and cp.grain_id = x.grain_id group by x.entity_id, x.account_id, f.member_id, cp.member_id'
\set qa4 'select entity_id::numeric * 100 + period_id k, sum(amount) v from claim_a where scenario_id = 1 and d2 = 3005 group by entity_id, period_id'
\set qb4 'select c.entity_id::numeric * 100 + c.period_id k, sum(c.amount) v from claim_b c where c.scenario_id = 1 and c.grain_id in (select grain_id from ul_grain_member where dim_id = 4 and member_id = 3005) group by c.entity_id, c.period_id'
insert into result select * from bench('Q1', 'a', :'qa1', 3); insert into result select * from bench('Q1', 'b', :'qb1', 3);
insert into result select * from bench('Q1', 'a', :'qa1', 3); insert into result select * from bench('Q1', 'b', :'qb1', 3);
insert into result select * from bench('Q2', 'a', :'qa2', 3); insert into result select * from bench('Q2', 'b', :'qb2', 3);
insert into result select * from bench('Q2', 'a', :'qa2', 3); insert into result select * from bench('Q2', 'b', :'qb2', 3);
insert into result select * from bench('Q4', 'a', :'qa4', 3); insert into result select * from bench('Q4', 'b', :'qb4', 3);
insert into result select * from bench('Q4', 'a', :'qa4', 3); insert into result select * from bench('Q4', 'b', :'qb4', 3);
select name, shape, round(avg(median_ms), 0) avg_median_ms, min(min_ms) best_ms, count(*) rounds, min(total) = max(total) same_total
from result group by 1, 2 order by 1, 2;
