-- Third run: today's shape with the slot count grown on demand. Twenty more nullable slots are added (d11 to d30);
-- in PostgreSQL 16 adding a nullable column with no default changes only the catalogue, so no row is rewritten.
-- Then today's grid page and close-month reads run again on the wider table.
\set ON_ERROR_STOP on
\timing on
alter table claim_a add column d11 int, add column d12 int, add column d13 int, add column d14 int, add column d15 int,
  add column d16 int, add column d17 int, add column d18 int, add column d19 int, add column d20 int,
  add column d21 int, add column d22 int, add column d23 int, add column d24 int, add column d25 int,
  add column d26 int, add column d27 int, add column d28 int, add column d29 int, add column d30 int;
\timing off
create temp table result as select * from bench('x', 'x', 'select 0::numeric v, 0::numeric k') limit 0;
insert into result select * from bench('Q1 grid page', 'a + 20 slots', $q$
  select account_id::numeric * 1e6 + d1 * 100 + period_id k, sum(amount) v from claim_a
  where scenario_id = 2 and period_id between 13 and 24 and entity_id between 1 and 10 and account_id between 1101 and 1200
  group by account_id, d1, period_id $q$);
insert into result select * from bench('Q2 close-month TB', 'a + 20 slots', $q$
  select entity_id::numeric * 1e12 + account_id * 1e8 + flow_id * 1e4 + coalesce(counterparty_id, 0) k, sum(amount) v from claim_a
  where scenario_id = 1 and period_id = 12
  group by entity_id, account_id, flow_id, counterparty_id $q$);
select name, shape, median_ms, min_ms, rows, total, weighted from result order by name, shape;
select pg_size_pretty(pg_total_relation_size('claim_a_1')) a1_size;
