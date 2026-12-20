---
paths:
  - "docs/**"
  - "ROADMAP.md"
  - ".context/**"
---
# Documentation rules (load when touching docs/, ROADMAP.md or .context/)

- One document per concern, updated in place. Never `X_v2.md`, `X-new.md` or a parallel design. A change of
  direction edits the doc; the reason goes in the decision row (product) or an ADR (engineering).
- platform-v3.md section 3 is the only decision log for the product. ADRs never restate a platform decision.
- Text diagrams and tables only; no images.
- ROADMAP "Now" is a live board, not a diary: overwrite rows; finished items move to the milestone tables.
- Handoffs in `.context/handoffs/` are 40 lines or fewer, written for a cold reader.
- Never paste secrets, customer data or full logs into docs or handoffs.
