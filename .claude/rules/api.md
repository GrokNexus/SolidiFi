---
paths:
  - "api/**"
---
# Gateway rules (load when touching api/)

- The gateway calls `ledger.*` functions only. It never reads or writes `ul.*` or `ul_cache.*` and never computes a
  number of record (platform-v3.md section 19.0).
- Identity: a signed identity per request, passed to `ledger.assume` (decision 86). No shared superuser connection
  for user requests.
- Writes carry a `request_id` made once per batch by the client; a retry resends the same id and gets the same commit.
- Refusals keep the database's message and its line number, so the screen can point at the cell.
- The HTTP contract lives in one OpenAPI file in `api/` (created in M1). The web client is generated from it; never
  hand-write a request or response type on either side. A breaking change needs an ADR.
- Amounts travel as integers in minor units with their scale; null stays null in JSON.
- Every endpoint: identity checked, input validated, structured log with the request id.
