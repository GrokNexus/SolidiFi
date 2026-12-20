# 0001. How decisions are recorded

- Status: Accepted
- Date: 2026-12-20
- Rests on platform decisions: none

## Context

The design already has a numbered decision log (platform-v3.md section 3, decisions 1 to 94 on 2026-12-20), each with where it lives
in the schema, the test that proves it and its status. A repo also needs to record engineering choices (layout, CI,
frameworks). Two logs that overlap would drift, which breaks the rule of one design updated in place.

## Decision

Product and platform decisions stay in platform-v3.md section 3, numbered on from the last one. Engineering decisions go in
`docs/adr/NNNN-*.md`. An ADR may cite a platform decision number but never restates it.

## Consequences

Anyone looking for "why does the ledger do X" reads one file. Anyone looking for "why is CI shaped like this" reads
the ADRs. The PR template asks which decision a change touches.
