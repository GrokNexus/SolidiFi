---
name: adr
description: Record an engineering decision that is hard to reverse (framework, dependency, hosting, CI shape, contract break) as an ADR. Product and platform decisions go in platform-v3.md section 3 instead.
---
# ADR

1. Product or platform behaviour? Stop: add or change the decision row in platform-v3.md section 3. ADRs are for
   engineering choices only (ADR 0001).
2. Next number = highest in `docs/adr/` + 1. File `docs/adr/NNNN-<slug>.md` from `0000-template.md`. Include the
   options rejected and why, each rated out of 10.
3. Replacing an earlier ADR: set its status to "Replaced by NNNN" in place; never delete it.
4. Add one line to the index in `docs/adr/README.md`.
