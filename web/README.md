# web

Screens.

- `app/` is the product (ADR 0007, 0008): React, Vite and TypeScript on the gateway, with a client generated from
  `api/openapi.json`. The Opex form reads and submits through it (decision 132). `make web` builds and checks it;
  `make web-e2e` runs the Playwright test; `make gateway-dev` serves it over a demo database.

- `canvas/` is the design canvas: `gen.py` turns `src/` (the grid component `src/grid.js`, grid definitions
  `src/grids/*.json`, screen bodies) into the drawn pages in `canvas/project/`. Every number on it is mock data
  written into the definitions. It is the agreed look and behaviour (platform-v3.md section 19), not the product.
- Milestone M1 makes the grid real: `src/grid.js` reads and writes through the gateway (`api/`) instead of the JSON
  definitions. The component is changed in place, not rewritten beside it, so there is still one grid.

`make canvas` regenerates the pages.
