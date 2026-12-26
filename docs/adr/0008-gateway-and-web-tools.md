# 0008. Gateway and web tools: FastAPI, React with Vite and TypeScript, Playwright

- Status: Accepted (Pentatope's "Approve the tools", 2026-12-25 22:45 UTC, in the universal-ledger-vnext channel)
- Date: 2026-12-25
- Rests on platform decisions: 86, 89, 95 to 98, 107, 110, 117, 131, 132 (and platform-v3.md section 19)

## Context

Milestone M1 needs a gateway (the only door from the screens into the record, `api/`) and a production grid on it
(`web/app/`, ADR 0007). The repo had neither, and no web framework, because each new dependency waits on the owner.
The owner approved FastAPI, React and Playwright for the gateway and web items (P1.5 to P1.7, P1.9, P1.11, P1.17) and
the G1 and G2 phases of the grid, design mode and formula plan.

## Decision

- **Gateway: FastAPI** (with Pydantic, which it is built on), run by **uvicorn**; **httpx** for FastAPI's test client.
  Python, beside the engine, so the DuckDB consolidated read can be called in process later. The contract is
  `api/openapi.json`, written from the app; a test fails when the file and the app differ.
- **Screens: React with Vite and TypeScript** in `web/app/`. The client is generated from `api/openapi.json` by a
  short script in the repo (`web/app/scripts/gen_client.mjs`), so no client-generator dependency is added.
- **Browser tests: Playwright**, run in CI. Its browser is downloaded in CI; this cloud workspace cannot reach the
  download host, so the browser job is a warning until its first green run, then a failure like any other test.

Licences: FastAPI MIT, Pydantic MIT, Starlette BSD-3-Clause, uvicorn BSD-3-Clause, httpx BSD-3-Clause, React MIT,
Vite MIT, @vitejs/plugin-react MIT, TypeScript Apache-2.0, Playwright Apache-2.0. All on the allowlist. Versions are
pinned exactly in `engine/pyproject.toml` (optional group `gateway`; a newer Pydantic writes a different OpenAPI file, which t23 refuses) and `web/app/package-lock.json`.

Not part of this approval: CodeMirror 6 (the formula editor, G2.2) and pyarrow in CI. Each waits on its own yes.

Added 2026-12-26 (Pentatope's "1 and 2", the configurable grid): **TanStack Virtual** 3.15.4 (MIT, rows and columns
virtualised) and **TanStack Query** 5.108.10 (MIT, server data cached and refreshed), pinned exactly in
`web/app/package.json`. TanStack Table was approved too and is not used (ADR 0007 item 4). The gateway gained
`GET /v1/model`, `GET /v1/members`, `POST /v1/grids/{grid}/view`, `/cells` and `/spread` (decisions 147 to 149); the
earlier calls stay for the form test and any older client.

## Consequences

- One HTTP contract and one generated client; a breaking change to `api/openapi.json` needs an ADR.
- Two toolchains in CI (Python and Node). `make web` builds and checks the app; `make web-e2e` runs the browser test.
- The gateway connects per request for now (no pool); a pool comes with the performance budgets (M1.7).
