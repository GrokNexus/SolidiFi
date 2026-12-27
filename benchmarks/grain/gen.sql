-- Decision 150's speed test: the same synthetic facts in three shapes.
--   claim_a  today's shape: entity, flow, origin, counterparty, book and slots d1..d10 as columns
--   claim_b  grain dictionary: entity stays a column; every other qualifier is in ul_grain.quals, one grain_id per fact
--   claim_c  sorted list: every qualifier but entity as a sorted int[] on the fact
-- Throwaway tables in their own database, never the ledger schema. Unlogged only to load faster; reads are the same.
-- Member ids by dimension (member.dim_id says which): entity 1-60, account 1001-1250, cost centre 2001-2400,
-- product 3001-3200, project 4001-4100, flow 5001-5007, origin 6001-6004, counterparty 7001-7060, position 8001-9000.
\set ON_ERROR_STOP on
\set n_per 980000
drop table if exists claim_a, claim_b, claim_c, ul_grain, member cascade;
select setseed(0.150);

create table member (member_id int primary key, dim_id smallint not null);
insert into member select g, 1 from generate_series(1, 60) g;           -- entity
insert into member select g, 2 from generate_series(1001, 1250) g;      -- account
insert into member select g, 3 from generate_series(2001, 2400) g;      -- cost centre
insert into member select g, 4 from generate_series(3001, 3200) g;      -- product
insert into member select g, 5 from generate_series(4001, 4100) g;      -- project
insert into member select g, 6 from generate_series(5001, 5007) g;      -- flow
insert into member select g, 7 from generate_series(6001, 6004) g;      -- origin
insert into member select g, 8 from generate_series(7001, 7060) g;      -- counterparty
insert into member select g, 9 from generate_series(8001, 9000) g;      -- position
analyze member;

create unlogged table claim_a (scenario_id int not null, period_id int not null, account_id int not null, entity_id int,
  flow_id int, origin_id int, counterparty_id int, book_id int,
  d1 int, d2 int, d3 int, d4 int, d5 int, d6 int, d7 int, d8 int, d9 int, d10 int,
  unit_id smallint not null, amount bigint, tx bigint not null, kind smallint not null) partition by list (scenario_id);
create unlogged table claim_a_1 partition of claim_a for values in (1);
create unlogged table claim_a_2 partition of claim_a for values in (2);

-- 48 (scenario, period) blocks of :n_per facts. Rules: balance sheet accounts (1001-1060) carry flows 5001-5003;
-- P&L (1061-1250) flow 5002. IC accounts (1010-1013, 1100-1103) carry a counterparty. Revenue and cost of sales
-- (1061-1099) carry a product; capex (1020-1029) a project; pay (1150-1160) a position. Every fact has a cost centre
-- from its entity's seven. Origin 6001 for 90%.
insert into claim_a
select s, p, a, e,
       case when a <= 1060 then 5001 + (r1 * 3)::int % 3 else 5002 end,
       case when r2 < 0.9 then 6001 else 6002 + (r2 * 100)::int % 3 end,
       case when a between 1010 and 1013 or a between 1100 and 1103 then 7001 + ((e + 1 + (r3 * 58)::int) % 60) end,
       null,
       2001 + ((e - 1) * 7 + (r4 * 7)::int % 7) % 400,
       case when a between 1061 and 1099 then 3001 + (r5 * 200)::int % 200 end,
       case when a between 1020 and 1029 then 4001 + (r5 * 100)::int % 100 end,
       case when a between 1150 and 1160 then 8001 + (r5 * 1000)::int % 1000 end,
       null, null, null, null, null, null,
       1, (r6 * 1e9)::bigint - 2e8::bigint, 1, 0
from (select 1 + (g - 1) / (24 * :n_per) as s, 1 + ((g - 1) / :n_per) % 24 as p,
             1001 + (random() * 250)::int % 250 as a, 1 + (random() * 60)::int % 60 as e,
             random() r1, random() r2, random() r3, random() r4, random() r5, random() r6
      from generate_series(1, 48 * :n_per) g) x;

-- the grain dictionary: one row per distinct combination of every qualifier but entity, members sorted
create table ul_grain (grain_id int generated always as identity primary key, quals int[] not null unique);
insert into ul_grain (quals)
select distinct array(select x from unnest(array[flow_id, origin_id, counterparty_id, d1, d2, d3, d4]) x where x is not null order by x)
from claim_a;
create index ul_grain_quals on ul_grain using gin (quals);
analyze ul_grain;

create unlogged table claim_b (scenario_id int not null, period_id int not null, account_id int not null, entity_id int,
  grain_id int not null, unit_id smallint not null, amount bigint, tx bigint not null, kind smallint not null) partition by list (scenario_id);
create unlogged table claim_b_1 partition of claim_b for values in (1);
create unlogged table claim_b_2 partition of claim_b for values in (2);
insert into claim_b
select a.scenario_id, a.period_id, a.account_id, a.entity_id, g.grain_id, a.unit_id, a.amount, a.tx, a.kind
from claim_a a join ul_grain g
  on g.quals = array(select x from unnest(array[a.flow_id, a.origin_id, a.counterparty_id, a.d1, a.d2, a.d3, a.d4]) x where x is not null order by x);

create unlogged table claim_c (scenario_id int not null, period_id int not null, account_id int not null, entity_id int,
  quals int[] not null, unit_id smallint not null, amount bigint, tx bigint not null, kind smallint not null) partition by list (scenario_id);
create unlogged table claim_c_1 partition of claim_c for values in (1);
create unlogged table claim_c_2 partition of claim_c for values in (2);
insert into claim_c
select scenario_id, period_id, account_id, entity_id,
       array(select x from unnest(array[flow_id, origin_id, counterparty_id, d1, d2, d3, d4]) x where x is not null order by x),
       unit_id, amount, tx, kind
from claim_a;

-- the same index on each shape: period and entity inside each scenario partition
create index on claim_a (period_id, entity_id);
create index on claim_b (period_id, entity_id);
create index on claim_c (period_id, entity_id);
vacuum analyze claim_a; vacuum analyze claim_b; vacuum analyze claim_c;
