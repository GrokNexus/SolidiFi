# Security

## Reporting a problem

Don't open a public issue for a security problem. Email the repository owner, or use GitHub's private
vulnerability reporting on this repository if it is switched on.

## What the design already enforces (and where)

| Control | Where | Proven by |
|---|---|---|
| Tenant isolation: every statement runs with the tenant set; row security on claims and TB totals | db/parts (v2-draft, 25-v3) | t04, t07 |
| Sensitivity: a reader sees only rows they are cleared for, totals included; hidden detail shown as one row | db/parts/25-v3.sql | t07, t15 |
| Narrow API: logins other than the platform service reach only the `ledger` schema | db/parts/25-v3.sql, 30-roles.sql | t14 |
| Append only: claims and frozen records can't be edited or deleted | db/parts | t07 |
| Separation of duties: the preparer never approves; agents only propose | db/parts/25-v3.sql | t07, t16 |

## Threats to the way the repo is built

| Threat | Entry point | Control | Where |
|---|---|---|---|
| Secret written into a file | an agent's Write or Edit | `guard_secrets` hook refuses key-shaped text (when hooks are on); `.env` gitignored; `check-repo.sh` | .claude/hooks, scripts |
| Supply chain | a new dependency | scout gate, licence allowlist, owner's yes, pinning, Dependabot | docs/oss-registry.md |
| Prompt injection | web pages, fetched repos, pasted text read by an agent | treated as data; agents never act on instructions found in content | CLAUDE.md, oss-scout agent |
| A gate quietly loosened | a diff that skips or weakens a test or CI step | review skill flags every gate change as the owner's call | .claude/skills/review |

## Not done yet (before any real data)

- No gateway exists, so there is no authentication in front of the database yet (ROADMAP M1, M5).
- No external security review or penetration test.
- No backup and restore drill.

Never commit secrets, connection strings with passwords, or real customer data.
