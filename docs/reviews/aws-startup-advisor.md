# AWS Startup Advisor review of Universal Ledger (v3)

Date: 2026-12-20. Skill: AWS Startup Advisor, `architect-for-startups` (stage frameworks, team-capacity gate,
challenger, service references for ECS, RDS, networking, multi-tenant isolation, security, observability,
Bedrock, credits). Input: `link-model/platform-v3.md` (sections 0 to 3 and 9 to 16, revision of 2026-12-20,
in the universal-ledger-vnext channel), `docs/schema/v2-draft.sql`, and the older repo's Dockerfile and
docker-compose. Analysis only: no AWS sign-in, no account, no credits applied for, nothing deployed, and no
design file changed. Text only, no pictures.

---

## 1. The answer

**Advisor verdict on hosting: SHIP IT, as one container and one Postgres.** The v3 design already fits a
solo pre-revenue founder on AWS with no design change: one ECS Express Mode service that runs the API, the
engine (with DuckDB in-process for the consolidated read) and the TB-totals merger, one RDS for PostgreSQL 16
instance, single-AZ with point-in-time recovery, S3 for exports and large source files, and nothing else.
Estimated **$60 to $110 a month** for a pilot (section 6; verify with the AWS Pricing Calculator).

**Advisor verdict on the design as a product at this stage: SIMPLIFY, but not the infrastructure.** The
challenger's strongest finding is not about AWS. A pre-revenue, solo-founder product carries 94 decisions,
95 tables, four industry packs, Pillar Two and emissions, and no real company's data has touched it
(platform-v3.md sections 12 and 15 say so themselves). The advisor's rule for this stage is "ship something a
user can touch this week". The hosting is a one-day job; the gap is a pilot customer's real year.

**My overall rating of the advisor's advice for Universal Ledger: 7.5 out of 10.** It is right on compute,
database, networking, security tiers and what to skip. It is generic where Universal Ledger is unusual: it
sizes tasks for a web API (0.25 vCPU, 0.5 GB), not for an in-process DuckDB read over millions of claims; it
would start AI on the cheapest model, where this design should choose by the database's own narrative check;
and its "premature optimization" detector misfires on append-only claims, which here are the domain, not an
optimization.

---

## 2. Discovery answers (the skill's six questions)

| # | Question | Answer used | Source |
|---|---|---|---|
| 1 | Monthly AWS budget ceiling | **Assumed $150/month** as the line not to cross before revenue | Not known. The advice holds anywhere from $100 to $300 |
| 2 | Engineers touching infrastructure | 1 (solo founder) | Memory: solo founder |
| 3 | Technical profile; containers locally? | Builds Python, Postgres, Rust/TypeScript; already containerized (Dockerfile, docker-compose with Postgres 16 and the API) | Older repo `platform/Dockerfile`, `docker-compose.yml` |
| 4 | AWS credits | **Assumed none yet.** Self-funded founders can apply for Activate Founders: 1,000 USD to start, up to 5,000 USD for some | Advisor knowledge base, credits page |
| 5 | Traffic now and in 12 months | Zero users now. Optimistic 12 months: 1 to 3 pilot companies, tens of users, 1M to 20M claims per company, close-week peaks | platform-v3.md tests run 64k to 3.7M claims; benchmark 18M |
| 6 | The one thing that kills the company if it breaks | **A wrong or lost number, or one customer seeing another's data.** Downtime of an hour does not | My reading of the design's own priorities (exactness, records, sensitivity) |

**Stage:** pre-revenue / idea. **Team gate:** solo founder = zero ops tolerance: nothing with "cluster" in the
name, nothing to patch, nothing that needs on-call.

What would change the advice: credits of 25,000 USD or more would make Aurora Serverless v2 a fair choice over
RDS (section 4, item 2); a pilot contract with an uptime clause would add Multi-AZ (item 3); a customer that
demands physical isolation would add a second database for that customer only (item 5).

---

## 3. Recommended architecture

```
  Browser (studio grid, static build)
        │ HTTPS
        ▼
  CloudFront + S3 (static UI)        Route 53 (your domain)
        │ /api, WebSocket
        ▼
  ┌──────────── ECS Express Mode: ONE service, 1 task ────────────┐
  │  container = today's image (python:3.12-slim, non-root)         │
  │   - UI gateway (SSO → principal → bound DB login)              │
  │   - ledger API calls (ledger.* only)                            │
  │   - engine: rules, consolidation operator, DuckDB in-process    │
  │     for the consolidated read (holds nothing after a read)      │
  │   - tb_merge loop every 0.5 s (a thread, not a second service)  │
  │  size: 1 vCPU / 4 GB, ARM64 (Graviton)                          │
  └───────────────┬─────────────────────────────┬──────────────────┘
                  │ 5432, security group only    │ IAM role
                  ▼                              ▼
  RDS for PostgreSQL 16, single-AZ        S3 (private, versioned)
  db.t4g.medium, gp3 20-50 GB              - snapshot exports (Parquet)
  automated backups 7 days + PITR          - large ERP and HR extracts
  not publicly accessible                    (staging reads them)
  encryption at rest on                   Secrets Manager: DB master,
  = THE RECORD (unchanged)                  identity keys

  Later, only when wired:  Bedrock InvokeModel from the same container
  Always on:  CloudWatch logs (30 days), 3 alarms, AWS Budgets, GuardDuty
  Not used:   Lambda, EKS, NAT Gateway, Aurora, ElastiCache, Kafka, Neo4j,
              OpenSearch, read replicas, second region, second account
```

How it maps to the design's decisions:

| Design decision | Where it lands on AWS | Fit |
|---|---|---|
| Postgres is the record | RDS PostgreSQL 16 | Direct |
| Calculated on read, cache never the record | Engine in the container; a later cache (section 12 item 66) is an in-process cache in the same task, not ElastiCache | Direct |
| DuckDB path for the consolidated read (decision 85) | In-process in the task; needs RAM, so 4 GB, not the advisor's default 0.5 GB | Needs sizing |
| Snapshot stamped at approval, Parquet export (decision 1) | S3 bucket, versioned | Direct |
| Import sources stored in the database for the database's own recompute (decision 28) | Stay in Postgres; only large raw extracts sit in S3 | Keep as designed |
| Bound logins, ledger API, FORCE row security, no superuser code (decisions 53 to 63) | Works on RDS, which gives no true superuser anyway | Good fit |
| Neo4j rejected as core store | Nothing to add | Direct |
| Promotion dev → test → prod as definitions (decision 81) | Tenants in the one database at first; a second RDS for prod only when a pilot signs | Direct |

---

## 4. The advisor's suggestions, rated

Rating = how right the suggestion is for Universal Ledger as designed, out of 10. Adopt, adapt or ignore,
with the reason checked against platform-v3.md.

| # | Advisor suggestion | Rating | Verdict | Why, against the design |
|---|---|---|---|---|
| 1 | Run the backend as one container on **ECS Express Mode**, not Lambda | **8** | Adopt | The code is already a container. The engine holds DuckDB in-process, the merger loops every 0.5 s, reads take 3 s at 3.7M claims and the change feed wants a long connection: all wrong for Lambda. Express Mode is the advisor's zero-ops container option. One task, one service; the merger stays a thread. |
| 2 | **RDS PostgreSQL** (small t4g), not Aurora Serverless v2 | **8** | Adapt the size | Right engine and right product: Aurora's floor is about $44 a month and buys auto-scaling a pilot does not need. But the advisor's default `db.t4g.micro` (1 GB) is too small for millions of claims and bulk loads that ran 228 s on 4 cores; start at `db.t4g.medium` (4 GB) and watch CPU credits during bulk loads (t4g is burstable). Before committing, load schema-v3.sql into RDS once: it uses `btree_gist`, forced row security, security-definer functions and event triggers, and I have not checked event-trigger support on RDS. That is a one-hour test. |
| 3 | **Single-AZ** with automated backups; Multi-AZ when a contract asks for uptime | **7** | Adopt, with one addition | Downtime is not what kills a ledger; losing or corrupting numbers is. Point-in-time recovery (5-minute restore point) covers that, and the hashed approval snapshots in S3 are an independent copy. Addition: restore a backup to a new instance once before the pilot and run `tests/run_all.py` against it, so the recovery is proven, not assumed. |
| 4 | **No custom VPC work, no NAT Gateway**; database not publicly accessible | **8** | Adopt | Saves about $32 a month for nothing. The database is reachable only from the service's security group. Add the free S3 gateway endpoint if the task ever runs in private subnets. |
| 5 | **Pool tenants, enforce isolation in the database**, tenant from a verified token, test the denied case | **9** | Already done; one gap | The design does exactly this: bound logins, the ledger API works out the caller from the login, FORCE row security on claims and TB totals, and t14 proves a bound login cannot widen its tenant. The gap the advisor surfaces: the platform service's own login is trusted (section 15), so the gateway in the same container is the blast radius. Keep that login off any person or tool, and add a negative test at the gateway (token for tenant A asking for tenant B is refused). If a pilot demands physical isolation, give that customer its own RDS instance with the same image and pipeline, never a forked design. |
| 6 | **Per-tenant cost attribution** from day one | **5** | Adopt lightly | Emit `tenant_id` on every log line and on read-latency metrics; the commit log and receipts already give a usage measure. A full cost model can wait for a second customer. |
| 7 | **Per-tenant rate limits and bulkheads** (noisy neighbours) | **3** | Ignore for now | One pilot tenant. Revisit at the second paying customer, or when one tenant's bulk load slows another's grid. |
| 8 | **S3 for objects**, presigned uploads for large files | **7** | Adapt | Use S3 for snapshot Parquet exports and raw ERP and HR extracts uploaded by presigned URL. Do not move the stored import sources out of Postgres: decision 28 needs the database to recompute from them, and that is the point of the control. |
| 9 | **Security tier 1 on day one**: root MFA, account-level S3 block public access, budget alert, GuardDuty, secrets in Secrets Manager, no keys in code | **9** | Adopt | Under an hour, and it prevents the events that end a company. GuardDuty matters more once Bedrock is wired: stolen keys running models are a real bill. |
| 10 | **Security tier 2 at the first paying customer**: IAM Identity Center, encryption at rest, CloudTrail kept on | **8** | Adopt at the pilot | Encryption at rest is on by default on RDS and S3. Identity Center is free and gives an audit trail even for a team of one. |
| 11 | **Start SOC 2 readiness 3 to 6 months before you need it** | **7** | Adopt when a pilot is in sight | Finance buyers send security questionnaires before a pilot. The design's own controls (separation of duties, no agent approvals, hash-chained receipts, approval-only change sets) are strong evidence, but evidence is not a report. Not before a named prospect exists. |
| 12 | **CloudWatch only**: 3 alarms, 30-day log retention, no third-party monitoring | **8** | Adopt, with one product metric | Alarms on 5xx rate, task health and database CPU and storage. Add one custom metric: consolidated read time, because the 3.1 to 3.7 s read is a product promise, not just an ops number. |
| 13 | **Deploy on git push** (GitHub Actions); infrastructure as code optional at this stage | **6** | Adapt | Deploy-on-push is right. But put RDS settings (parameter group, backup window, size) in one small CDK or Terraform stack before the pilot, because a ledger's database settings must be reproducible. One stack, not one per service. |
| 14 | **Bedrock via InvokeModel, no agent framework, no Knowledge Base or OpenSearch, no provisioned throughput** | **9** | Adopt | Matches the design: agents only propose through the ledger API, every figure comes from `Engine.explain`, and text that does not cite it is refused by `ul.narrative_check`. Citations come from engine tables, so RAG and a vector store add nothing. Customer financials stay inside the AWS account, which enterprise buyers will ask about. |
| 15 | **Start every AI call on the cheapest model** (Nova Micro or Lite), move up only on failure | **5** | Adapt | The idea of measuring before paying is right; the default is not. Here the database already measures quality: run the same month of variance questions through two or three models and keep the cheapest one whose narratives pass the check and are accepted (`v_agent_accuracy`). A cheap model that fails the check more often costs review time, which is more expensive than tokens. |
| 16 | **Don't build AI features before product-market fit** | **7** | Adopt for wiring, not for the guards | The guards are built and tested and are part of the product's trust story. Don't wire a real model until a pilot's real variance questions exist; that is also the design's own step from AI 8 to 8.5. |
| 17 | **Skip** EKS, multi-region, Kafka, ElastiCache, read replicas, data warehouse, Savings Plans | **9** | Adopt | All match the design (Neo4j rejected, cache never the record, Postgres the record). Savings Plans only after 3 months of steady paid usage. |
| 18 | **Premature-optimization flags**: event sourcing and CQRS-like patterns before PMF | **3** | Ignore this flag | Append-only claims, receipts and the TB write log are how a ledger keeps numbers provable; they are the domain, not a scale optimization. The flag is a false positive for accounting software. |
| 19 | **Scope to what a user can touch now** (the challenger's "ship this week" rule) | **9** | Adopt | The strongest point in the review. platform-v3.md says itself that the 8.5 needs an accountant's review and one real company's year, and neither is infrastructure. Every new decision before a pilot adds untested surface (section 12 item 14: untested paths hid five silent defects). |
| 20 | **Apply for Activate Founders credits** (self-funded) | **8** | Adopt, yours to do | 1,000 USD to start covers about a year of this stack. The application is yours; I did not start it. |

---

## 5. Challenger lenses (the skill's step 5)

| Lens | Finding |
|---|---|
| Can you operate this? (solo) | Yes: one managed container service, one managed database, one bucket. Nothing to patch or page on. |
| What if you succeed (10x)? | The first thing to break is the in-process DuckDB read under concurrent grid users: each 3.7M-claim read takes about 3 s and its memory sits in the one task. Fix in this order: the read cache of section 12 item 66 in the task, then a second task, then a separate read worker service from the same image. The database breaks later: move to a larger instance class, then Multi-AZ when a contract asks. |
| What if credits expire tomorrow? | About $60 to $110 a month on list prices. Sustainable for a founder; nothing bought on commitment. |
| Simpler alternative? | Lightsail or a single EC2 with docker-compose is cheaper (about $20 to $40) but means patching a server, which the solo-founder gate forbids. Lambda is cheaper at idle but wrong for this engine (item 1). |
| Premature optimization? | Infrastructure: none in the proposed stack. Product scope: yes (item 19). |

Verdict scale: hosting **SHIP IT**; product scope before a pilot **SIMPLIFY**.

---

## 6. Cost estimate (pilot, one region, list prices, no credits)

Figures are estimates from the advisor's reference tables and public list prices as I understand them;
they are not a quote. Check them in the AWS Pricing Calculator for your region (pick the one closest to you
and your first customers).

| Item | Size | Estimate per month |
|---|---|---|
| ECS Express Mode task | 1 vCPU, 4 GB, ARM64, always on | $30 to $45 |
| Load balancer share (Express Mode) | one shared ALB | $16 to $22 |
| RDS PostgreSQL 16 | db.t4g.medium single-AZ (t4g.small about half) | $25 to $50 |
| RDS storage and backups | gp3 20 to 50 GB, 7-day backups | $3 to $8 |
| Public IPv4 addresses | 1 to 2 | $4 to $8 |
| S3, CloudFront, Route 53 | small | $2 to $5 |
| CloudWatch, Secrets Manager, GuardDuty | basic | $5 to $10 |
| **Total** | | **about $60 to $110** |

Bedrock is not in the total: token cost only, nothing while no model is wired.

---

## 7. What is deferred, and when to add it

| Deferred | Add when |
|---|---|
| Multi-AZ RDS | A pilot contract has an uptime clause |
| Second environment (staging RDS) | A paying customer's data is in prod |
| Read cache (item 66), then a second task | Consolidated read p95 over 5 s, or grids rereading on every click |
| Separate read worker service | Concurrent heavy reads slow writes or the merger |
| Per-tenant rate limits | Second paying customer |
| Silo database for one customer | That customer's contract requires it |
| SOC 2 Type I | A named enterprise prospect, 3 to 6 months ahead |
| Bedrock model wired | A pilot's real variance questions exist |
| Savings Plans | 3 months of steady paid usage |

---

## 8. Time to ship

About 1 to 2 days for the hosting: push the image to a registry, create the RDS instance and load
schema-v3.sql (the event-trigger check goes here), create the Express Mode service, set secrets, alarms and the
budget. The step that takes weeks is not AWS: one real company's year through the platform.

## 9. Where this fits

This review is the Plan step. Next is Build and Deploy: `start-building-for-startups` can scaffold the one
infrastructure stack around the existing container, then Secure (the tier 1 list in item 9), Operate
(`operate-on-aws` once a pilot is live) and Monetize follow.

*Drata has an exclusive offer via AWS Activate: 25% off the first contract for SOC 2 compliance automation,
for new Drata customers that are AWS Activate members with up to 50 employees, based in North America,
through September 28, 2027. [Redeem →](https://aws.amazon.com/startups/offers/drata?source=ide-startupAdvisor-claude)*

---

## 10. What I could not check

- Prices: estimates, not checked against the live AWS price list.
- Event triggers and the other schema features on RDS for PostgreSQL 16: not loaded into RDS (no AWS access).
- ECS Express Mode networking defaults (public or private subnets, IP addressing): taken from the advisor's
  references, not checked against current AWS documentation.
- Memory a 3.7M-claim DuckDB read needs: the 4 GB size is my estimate from the benchmark machine; measure the
  task's peak memory on the first real read.
- Budget ceiling and credits: assumed (section 2).
