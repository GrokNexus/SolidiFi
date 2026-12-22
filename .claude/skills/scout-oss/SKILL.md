---
name: scout-oss
description: Gated search for open-source projects that could speed up a capability, with licence, maintenance and security vetting. Use before building any generic capability, and for the watchlist check.
---
# Scout open source

1. Check `docs/oss-registry.md`; if this capability was judged in the last 90 days, reuse the verdict.
2. Hand it to the `oss-scout` agent: capability, decision or milestone, stack constraints, must-haves.
3. Show the owner the top pick, its score out of 10, the verdict and the risks.
4. ADOPT or VENDOR needs the owner's yes, then skill `adr`, then the dependency is added pinned. Nothing is installed
   before that yes.
5. Watchlist mode: check only the capabilities under "Watchlist" in the registry for new major releases, security
   advisories or better alternatives; report changes only.
