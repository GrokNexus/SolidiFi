# 0003. Build and test on one machine; choose hosting at the pilot

- Status: Proposed
- Date: 2026-12-20
- Rests on platform decisions: 85 (consolidated read in in-process DuckDB)

## Context

There is no product to host yet: no gateway, and the grid runs on mock data. The hosting review
(docs/reviews/aws-startup-advisor.md) found the design fits one container plus one PostgreSQL instance, and that
nothing in the design needs a cloud service to be proven.

## Decision

Everything through milestone M4 runs on one machine: a laptop or one VM, PostgreSQL 16, the engine and gateway in one
process, the browser. CI uses a PostgreSQL service container. Hosting is chosen at M5, before the first pilot's data.

## Consequences

No cloud cost or setup before there is something to show. The gateway must not assume cloud-only services. At M5 an
ADR records the hosting choice, backups, and how tenants are provisioned.
