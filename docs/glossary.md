# Glossary

The words this repo uses, with the meaning the design gives them. Add a term the first time it could be read two
ways. Detail is in docs/design/platform-v3.md.

| Term | Meaning | Not to be confused with |
|---|---|---|
| Claim | One stored fact or input: a number at a combination of members, written once, never edited | a calculated value (never stored) |
| Calculated on read | Every number other than claims, links, definitions, frozen records and snapshots is computed when it is read | a cache, which may exist but is never the record |
| Link | One row in the one link table joining two things (a cost centre to its entity, an owner to an entity), typed by one of 10 semantics | a foreign key |
| Semantic | The kind of a link (hierarchy, ownership, mapping, assignment, allocation, ...) with fixed rules every engine obeys | a link type, which a pack declares on top of a semantic |
| Pack | Declarations that set up a company or industry on the default (link types, trees, accounts, checks); extension only | platform code |
| Change set | Staged link changes with an impact preview, approved by someone other than the author, then applied | editing links directly |
| TB totals | Running sums of claims kept for trial-balance reads, fed by a write log | a stored consolidation |
| Frozen record | An approved consolidation record (acquisition, step acquisition, equity transaction, loss of control, impairment): written once, hashed | an elimination, which is calculated |
| Snapshot | What an approved or locked version stores: numbers plus the hashes of the rules, structure and rates used | a backup |
| Contract | A versioned rule that carries an amount from one planning model to another (for example Workforce salaries into Opex), calculated on read | an API contract |
| Model | One of the five planning areas (Workforce, Revenue, Opex, Capex, Cash flow) over the one claim store | a separate database |
| Decision | A numbered row in platform-v3.md section 3: what was settled, where it lives, the test that proves it, its status | an ADR (engineering choices only) |
| Gateway | The service between screens and the database; calls `ledger.*` only (to be built in M1) | the engine |
| `ledger.*` | The narrow SQL API every login but the platform service uses | the `ul.*` tables |
| As-of / sealed tx | The commit a read is taken at; anything but Live is read-only on screen | the structure date, which picks which links apply |
| NCI | Non-controlling interest: the share of a subsidiary the group does not own | |
| CTA | Currency translation adjustment from translating balances at different rates | |
| Thread | A parallel line of development with its own branch (`.context/threads/THREADS.md`) | a chat conversation |
