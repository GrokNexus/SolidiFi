-- Second run of decision 150's speed test: the first run's grain reads unnested every one of 1.3M grains on every
-- read and filtered with "= any(array)", and the sorted-list reads unnested per fact. Here each shape gets the read
-- a real implementation would use:
--   grain: a grain -> member table, written once when a grain is first made (grains never change), read by index;
--          a filter on a qualifier is a semi-join
--   sorted list: qualifiers are decoded once per distinct list, not once per row
-- Same data, same checksums. Today's reads (shape a) are unchanged from queries.sql.
\set ON_ERROR_STOP on
drop table if exists ul_grain_member;
create table ul_grain_member as select grain_id, dim_id, member_id from grain_dim;
alter table ul_grain_member add primary key (dim_id, grain_id);
create index on ul_grain_member (member_id);
analyze ul_grain_member;

create temp table result as select * from bench('x', 'x', 'select 0::numeric v, 0::numeric k') limit 0;

insert into result select * from bench('Q1 grid page', 'b grain', $q$
  select x.account_id::numeric * 1e6 + gm.member_id * 100 + x.period_id k, sum(x.s) v
  from (select account_id, grain_id, period_id, sum(amount) s from claim_b
        where scenario_id = 2 and period_id between 13 and 24 and entity_id between 1 and 10 and account_id between 1101 and 1200
        group by 1, 2, 3) x
  join ul_grain_member gm on gm.dim_id = 3 and gm.grain_id = x.grain_id
  group by x.account_id, gm.member_id, x.period_id $q$);
insert into result select * from bench('Q1 grid page', 'c sorted list', $q$
  select x.account_id::numeric * 1e6 + d.cc * 100 + x.period_id k, sum(x.s) v
  from (select account_id, quals, period_id, sum(amount) s from claim_c
        where scenario_id = 2 and period_id between 13 and 24 and entity_id between 1 and 10 and account_id between 1101 and 1200
        group by 1, 2, 3) x
  join (select l.quals, (select q from unnest(l.quals) q join member m on m.member_id = q and m.dim_id = 3) cc
        from (select distinct quals from claim_c where scenario_id = 2 and period_id between 13 and 24 and entity_id between 1 and 10
              and account_id between 1101 and 1200) l) d on d.quals = x.quals
  group by x.account_id, d.cc, x.period_id $q$);

insert into result select * from bench('Q2 close-month TB', 'b grain', $q$
  select x.entity_id::numeric * 1e12 + x.account_id * 1e8 + f.member_id * 1e4 + coalesce(cp.member_id, 0) k, sum(x.s) v
  from (select entity_id, account_id, grain_id, sum(amount) s from claim_b where scenario_id = 1 and period_id = 12 group by 1, 2, 3) x
  join ul_grain_member f on f.dim_id = 6 and f.grain_id = x.grain_id
  left join ul_grain_member cp on cp.dim_id = 8 and cp.grain_id = x.grain_id
  group by x.entity_id, x.account_id, f.member_id, cp.member_id $q$);
insert into result select * from bench('Q2 close-month TB', 'c sorted list', $q$
  select x.entity_id::numeric * 1e12 + x.account_id * 1e8 + d.flow * 1e4 + coalesce(d.cp, 0) k, sum(x.s) v
  from (select entity_id, account_id, quals, sum(amount) s from claim_c where scenario_id = 1 and period_id = 12 group by 1, 2, 3) x
  join (select l.quals, g.flow, g.cp from (select distinct quals from claim_c where scenario_id = 1 and period_id = 12) l
        cross join lateral (select max(q) filter (where m.dim_id = 6) flow, max(q) filter (where m.dim_id = 8) cp
                            from unnest(l.quals) q join member m on m.member_id = q) g) d on d.quals = x.quals
  group by x.entity_id, x.account_id, d.flow, d.cp $q$);

insert into result select * from bench('Q4 one product', 'b grain', $q$
  select c.entity_id::numeric * 100 + c.period_id k, sum(c.amount) v from claim_b c
  where c.scenario_id = 1 and c.grain_id in (select grain_id from ul_grain_member where dim_id = 4 and member_id = 3005)
  group by c.entity_id, c.period_id $q$);

select name, shape, median_ms, min_ms, rows, total, weighted from result order by name, shape;
select pg_size_pretty(pg_total_relation_size('ul_grain_member')) grain_member_size, count(*) rows from ul_grain_member;
