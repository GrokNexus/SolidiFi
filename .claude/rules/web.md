---
paths:
  - "web/**"
---
# Screen rules (load when touching web/)

Section 19 of platform-v3.md is the build instruction; these are the parts most often broken.

- Screens call the gateway only (one generated client), never the database.
- The screen never computes a number of record. Display rounding only; splits go through `ledger.spread`.
- Missing is not zero: null renders blank, 0 renders "0".
- Every member picker for an input cell comes from `ledger.valid_members`; never offer what the write will refuse.
- Every cell has one source and any number of flags, shown by glyph or pattern, never by colour alone.
- Every screen handles: loading, calculating, empty, partial, stale, refused, read-only, no access, network retry.
- Keyboard parity with Excel on grids; WCAG 2.2 AA.
- `web/canvas/` is the design canvas with mock data. Its grid is the behaviour spec, not the product (ADR 0007,
  proposed): M1 writes its keys, parsing, paste and `why()` wording as tests, builds the one production grid in
  `web/app/` on the gateway, and deletes the canvas grid (or renders the product grid there) in the same milestone.
  Never leave two grids that both claim to be the grid.
