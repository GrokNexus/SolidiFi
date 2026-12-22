---
paths:
  - "engine/ulp/**"
  - "engine/packs/**"
---
# Engine rules (load when touching engine/ulp or engine/packs)

- Platform code (`ulp/`) never names a company, dimension or link type. Company specifics go in a pack, as
  declarations only.
- One consolidation operator (`ulp/consolidation.py`, decision 19). Never add a second engine or a shortcut path that
  computes the same numbers another way.
- Calculated on read: the engine reads claims, links, ownership, rates and frozen records and returns numbers. It
  writes only claims and records through the commit functions, never derived values.
- Exact arithmetic: integers and `Fraction`, one rounding rule (half-even, largest remainder for splits) applied at
  the end. No floats for amounts.
- A missing value stays `None`; never treat it as 0.
- `ulp/engine.py` is large. When you touch a part of it, split that part out by responsibility, in place (move, never
  copy), with the tests unchanged and green.
- Every behaviour change names its decision number and updates platform-v3.md in place.
