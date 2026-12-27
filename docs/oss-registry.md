# Open-source registry

Every open-source project judged for SolidiFi, adopted or not, so nobody judges it twice. Kept by the `oss-scout`
agent; adopting anything needs the owner's yes and an ADR.

## Licence policy

- Allowed: MIT, Apache-2.0, BSD-2-Clause, BSD-3-Clause, ISC, PostgreSQL licence, MPL-2.0 (as an unmodified dependency)
- Needs the owner's yes: LGPL, EPL, CC-BY (non-code assets)
- Rejected by default: GPL, AGPL, SSPL, BUSL, Elastic, "source available", no licence

## Judged

| Date | Capability | Project | Licence | Score /10 | Verdict | Where recorded |
|---|---|---|---|---|---|---|
| 2026-12-20 | review checklist for agents | garrytan/gstack | MIT | n/a | LEARN (ideas as text in the review skill) | ADR 0005 |
| 2026-12-20 | agent memory over notes | garrytan/gbrain | MIT | n/a | skip for now | ADR 0005 |
| 2026-12-20 | memory library for agents | mem0ai/mem0 | Apache-2.0 | n/a | skip | ADR 0005 |
| 2026-12-20 | notes as agent memory | basicmachines-co/basic-memory | AGPL-3.0 | n/a | skip; never bundle | ADR 0005 |
| 2026-12-26 | grid component | AG Grid (Community MIT, Enterprise commercial) | MIT / commercial | n/a | skip: pivot, tree, clipboard, server rows are paid; pivot runs in the browser | ADR 0007 |
| 2026-12-26 | grid component | Handsontable | commercial (MIT ended at 6.2.2) | n/a | skip: licence | ADR 0007 |
| 2026-12-26 | grid component | RevoGrid | MIT core, paid Pro | n/a | skip: tree and pivot paid | ADR 0007 |
| 2026-12-26 | grid component | Glide Data Grid | MIT | n/a | skip: canvas, accessibility, no tree | ADR 0007 |
| 2026-12-26 | pivot viewer | Perspective | Apache-2.0 | n/a | skip: pivots in the browser | ADR 0007 |
| 2026-12-26 | table model | TanStack Table | MIT | n/a | approved, not used: the server builds headers and totals | ADR 0007 |
| 2026-12-27 | code editor for the rule language | CodeMirror 6 | MIT | n/a | approved by Pentatope ("Go with all seven", 2026-12-27 01:50) for Build › Rules; not installed until the editor build starts (R5), when it gets its ADR and a pinned version | platform-v3 decision 160 |

## In use (pinned in engine/pyproject.toml)

| Package | Why | Since |
|---|---|---|
| psycopg 3 | PostgreSQL driver for the engine and tests | v3 |
| duckdb | in-process consolidated read (decision 85) | v3 |
| numpy | array work in the engine and the consolidation operator | v3 (declared 2026-12-22) |
| FastAPI (MIT), Pydantic (MIT), Starlette (BSD-3) | the gateway, api/ (ADR 0008) | 2026-12-25 |
| uvicorn (BSD-3), httpx (BSD-3) | runs the gateway; FastAPI's test client | 2026-12-25 |
| React (MIT), Vite (MIT), @vitejs/plugin-react (MIT), TypeScript (Apache-2.0) | the screens, web/app/ (ADR 0008), pinned in package-lock.json | 2026-12-25 |
| Playwright (Apache-2.0) | browser tests in CI (ADR 0008) | 2026-12-25 |
| TanStack Virtual (MIT), TanStack Query (MIT) | the grid's virtual rows and columns and its server data, web/app/ (ADR 0007, 0008) | 2026-12-26 |

## Watchlist

| Capability | Current choice | Watching for |
|---|---|---|
| grid rendering (M1) | canvas grid.js, built in house | an MIT canvas grid worth learning from |
| sign-in (M5) | none yet | OIDC library for the gateway's language |
