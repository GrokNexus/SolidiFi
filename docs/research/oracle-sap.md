# Oracle EPM Cloud and SAP (BPC / SAC): competitive teardown vs vNext

Researched 2026-12-16. Tags: **VERIFIED** = I opened a page that states it; **REPORTED** = review, survey or practitioner anecdote; **INFERRED** = my reading. Vendor pages are vendor claims even when VERIFIED as "the vendor says so".

Evidence limits up front:
- Gartner MQ/Critical Capabilities full text is paywalled; only the abstract was read.
- Oracle Customer Connect threads (e.g. "poor consolidation performance") need sign-in and were not read. The Reddit r/FPandA thread on Oracle FCC+EPBCS implementation was behind a bot check and was not read.
- The Gartner Peer Insights page for Oracle Planning showed 9 ratings and placeholder review text, so I treat it as unusable.
- Ventana/ISG and Nucleus were not reached.
- The strongest independent evidence is BARC's Planning Survey 26 product pages and G2 aggregates.

---

## 1. Oracle EPM Cloud

### 1.1 Engine: Essbase (BSO / ASO / Hybrid)
- **Three storage modes with different calc languages.** Oracle's [comparison page](https://docs.oracle.com/en/database/other-databases/essbase/21/ugess/comparison-hybrid-mode-block-storage-and-aggregate-storage.html) says:
  - ASO member formulas are written in MDX. BSO and Hybrid use Essbase calc functions.
  - ASO loads only "level 0 cells without formula dependencies". Hybrid loads stored levels but not dynamic ones.
  - Hybrid "may produce different results" from BSO for the same calc script.
  - **VERIFIED.** One logical model can therefore give two answers depending on storage mode.
- **Hard limits.** Per [BSO limits](https://docs.oracle.com/en/database/other-databases/essbase/21/essdm/block-storage-database-limits.html): about 1,000,000 members per outline, 254 dimensions, 268,435,455 cells per block, and a 2^104 cap on the sparse-block product. A workaround for block-limit errors is to reorder sparse dimensions. **VERIFIED.**
- **Dense/sparse design is still the core skill.**
  - Oracle's [Hybrid BSO design guide](https://docs.oracle.com/en/cloud/saas/enterprise-performance-management-common/ebest/designing_hybrid_bso_overview.html) warns against these practices:
    - making all sparse parents dynamic in large apps
    - making leaf sparse members dynamic
    - using asymmetric forms, which the hybrid engine splits into serial grids
  - It publishes a 10-level default solve order and still recommends pairing Hybrid with ASO plus Smart Push for large reporting.
  - Oracle's own example app: 90 GB under BSO vs 11 GB under Hybrid, and rollup 1.2 h vs 11 s.
  - **VERIFIED.** That a 1.2-hour rollup was "normal" BSO is itself evidence of the pain. **INFERRED.**
- **Calc/rule languages:** Essbase calc script, MDX (ASO), member formulas, Groovy (EPM Enterprise only, per [subscription page](https://docs.oracle.com/en/cloud/saas/enterprise-performance-management-common/cgsad/1_about_epm_cloud_new_sku_changes.html)), plus configurable consolidation rules in FCCS. That makes at least four rule surfaces. **VERIFIED** (count INFERRED).

### 1.2 Planning (Modules / Custom / FreeForm)
- **Dimensions.**
  - Standard Planning fixes Account/Entity/Scenario/Version/Period/Year.
  - [FreeForm](https://docs.oracle.com/en/cloud/saas/freeform/freef/understanding_freeform_apps.html) removes the prerequisites (up to 12 cubes, 26 custom dimensions plus Account/Period/Entity types). It can import on-prem Essbase outlines.
  - FreeForm has **no Sandboxes, no Approvals, no Rolling forecasts**, and members must be unique across cubes. **VERIFIED.**
- **Versions/scenarios.**
  - Scenario and Version are dimensions.
  - [Sandboxes](https://docs.oracle.com/en/cloud/saas/planning-budgeting-cloud/pfusa/what_happens_when_a_sandbox_is_published.html) are private drafts. On publish, "the most recent publish overwrites earlier published data", only visible intersections are written, and the sandbox is deleted.
  - **VERIFIED.** There is no merge, conflict detection or rebase. This is last-writer-wins.
- **Mixed grain.** Data lives at stored levels. Top-down targets are done with spreading, allocations or business rules that write to leaves. Hybrid dynamic parents cannot be loaded. **VERIFIED** (load rule), **INFERRED** (practice).
- **Audit.**
  - The [Planning audit](https://docs.oracle.com/en/cloud/saas/planning-budgeting-cloud/pfusa/audit_overview.html) captures data changes "only ... if the data change occurs within a data form". Changes made by "a business rule calculation, a data map, or a direct data load to Oracle Essbase" are **not** captured.
  - **VERIFIED.** Rule-derived numbers have no cell-level lineage in the audit log.
- **AI** (catalogue on the [EPM AI features page](https://docs.oracle.com/en/cloud/saas/fusion-ai/aiafl/epm-features-with-ai.html), **VERIFIED**).
  - Auto Predict (2020) and Predictive Planning (2016).
  - IPM Insights (2021): [four insight types](https://docs.oracle.com/en/cloud/saas/planning-budgeting-cloud/pfusa/insights_about.html) — forecast variance/bias, prediction-vs-planner, anomaly, and period-movement variance (historical only). Includes an "Insights Analysis" that attributes movement.
  - [Advanced Predictions](https://docs.oracle.com/en/cloud/saas/readiness/epm/2025/epm-aug25/25aug-epm-wn-f40245.htm) (25.08): multivariate driver models (LightGBM, XGBoost, Prophet, SARIMAX or AutoMLx) on OCI Data Science. EPM Enterprise only. Explain Prediction is web-only.
  - The Oracle AI World press release ([Oct 2025](https://www.oracle.com/news/announcement/ai-world-oracle-ai-agents-help-finance-leaders-accelerate-business-insights-and-boost-efficiency-2025-10-15/)) announced a "Planning Agent" with no date, "at no additional cost".
  - By [26.08](https://docs.oracle.com/en/cloud/saas/readiness/epm/2026/epm-aug26/26aug-epm-wn-f50395.htm) the shipped agents are "EPM Assistants" in AI Agent Studio, an FCC Diagnosis Agent (for retrieval performance) and a redesigned PCM Agent.
  - Takeaway: the AI is mostly **predictive forecasting plus admin helpers**. No shipped agent proposes model or ledger changes under a check-and-approve regime. **INFERRED** from the feature list.

### 1.3 Financial Consolidation and Close (FCCS)
- **Model.** Fixed system dimensions include Consolidation, Currency, Movement, Data Source, Intercompany and Multi-GAAP. Per the [data flow](https://docs.oracle.com/en/cloud/saas/financial-consolidation-cloud/agfcc/consolidation_data_flow.html), the pipeline is:
  Entity Input → Translation → Entity Total → Proportion (× Consolidation %) → Elimination (standard plus configurable rules) → Contribution → parent.
  - Opening balances are never entered, translated or proportionalised. They carry forward.
  - An "Opening Balance Ownership Change" rule adjusts for % changes.
  - **VERIFIED.**
- **FX/CTA.** System movement members include FX_Opening, FX_Movement, FX_to_CTA and FX_to_CICTA ([data model](https://docs.oracle.com/en/cloud/saas/financial-consolidation-cloud/agfcc/data_model_overview.html)). **VERIFIED.**
- **Correctness depends on hierarchy placement.** Oracle's [known consolidation issues](https://docs.oracle.com/en/cloud/saas/enterprise-performance-management-common/tsepm/8_troubleshoot_data_deviation_consolidation_common_issues_step3-1.html) page lists these, several marked "known issue that Oracle is working on":
  - CTA is only computed for historical accounts under the Balance Sheet top member.
  - Opening balance and FX are skipped for revenue/expense accounts outside Net Income/OCI.
  - Opening balance and FX are wrongly computed for balance-sheet accounts placed under Net Income.
  - Shared members in an alternate Period hierarchy break retrievals. The only fix is to **recreate the application**.
  - **VERIFIED.** This is the strongest evidence that semantics live in hierarchy position rather than typed account properties. vNext's typed core (aggregation class, debit/credit, rate type) attacks this directly.
- **Performance.** Oracle's [troubleshooting guide](https://docs.oracle.com/en/cloud/saas/enterprise-performance-management-common/tsepm/8_troubleshoot_fccs_performance_issues_3_extns.html) tells admins to strip custom-dimension member formulas, comment out custom scripts and undeploy configurable rule sets one at a time to find slow ones. **VERIFIED.** Slow consolidation threads exist but were not readable. **REPORTED** (titles only).
- **Restatement / org changes.** [Enhanced Organization by Period](https://docs.oracle.com/en/cloud/saas/readiness/epm/2024/epm-oct24/24oct-epm-wn-f35356.htm) (Oct 2024) allows structures to differ by period and adds shared-entity instances without unlocking. Limits:
  - It is opt-in, DSO applications only, and needs Ownership Management first.
  - It splits calc status into Calc/Node status.
  - It does not describe restatement as such.
  - **VERIFIED.** Time-varying structure arrived late and is bolted on.
- **NCI.** NCI is implied by Consolidation % and handled by rules. The data-flow page never names it. **VERIFIED** (absence), mechanism **INFERRED**.

### 1.4 Other Oracle modules
- **EDMCS.**
  - [Subscriptions plus governance workflow](https://docs.oracle.com/en/cloud/saas/enterprise-data-management-cloud/dmcaa/subscription_overview.html): a change to a source viewpoint generates **requests** for each target app. Each request is validated and approved per target, and a failed target blocks only itself.
  - **VERIFIED.** This is the closest existing analogue to vNext's "every change is a proposal" for metadata. It covers metadata only, not data, and it is sold as a separate product (EPM Enterprise).
- **Narrative Reporting / Reports GenAI** ([architecture](https://docs.oracle.com/en/cloud/saas/enterprise-performance-management-common/dmepr/genAI_high_level_architecture.html)).
  - Grid data plus a prompt from an ML property file go to the Fusion AI service, and the output is inserted into the report.
  - The page does not mention any check of the generated numbers against source. It warns about slower runs and multiplied cost in books and bursting.
  - **VERIFIED** (absence of a number checker on that page; one may exist elsewhere).
- **EPCM.** Point-and-click allocation waterfalls of hundreds of rules. Rule-by-rule result tracking and calc history at any point in time ([overview](https://docs.oracle.com/en/cloud/saas/enterprise-performance-management-common/cgsad/1_epm_cloud_overview_epcm.html)). **VERIFIED.** This is good allocation traceability, but it is confined to EPCM.
- **ARCS.** Reconciliation Compliance plus [Transaction Matching](https://docs.oracle.com/en/cloud/saas/account-reconcile-cloud/adarc/transaction_matching_about.html): match types, rules, auto-match and suggested matches. Transaction Matching is EPM Enterprise only. **VERIFIED.**

### 1.5 Pricing and licensing
- Oracle's [global price list](https://www.oracle.com/latam/a/ocom/docs/corporate/pricing/oracle-fusion-cloud-global-price-list.pdf) shows EPM rows at:
  - $250 per hosted named user per month (minimum 10)
  - $500 per hosted named user per month (minimum 25)
  - $40 and $12 per hosted employee per month (minimum 5,000)
  - $2,500 per extra test environment
  - **VERIFIED.** The PDF text did not cleanly map Standard vs Enterprise to each row.
- A licensing consultancy ([Redress](https://redresscompliance.com/oracle-epm-cloud-licensing-modules-pricing.html)) maps them as Standard $250 and Enterprise $500. It cites a 3-year minimum, no concurrent users, 5–10% renewal escalators, and $200k–$500k migration services. **REPORTED** (vendor-of-advice).
- AI, Groovy, FreeForm, EDM, EPCM and multiple cubes are Enterprise-only ([subscriptions](https://docs.oracle.com/en/cloud/saas/enterprise-performance-management-common/cgsad/1_about_epm_cloud_new_sku_changes.html)). **VERIFIED.**

### 1.6 What customers and analysts say (Oracle)
- **BARC** ([Oracle Cloud EPM Planning](https://barc.com/?p=103698), 21 reviews), **REPORTED** survey data:
  - Scores: satisfaction 8.2, UX 7.6, functionality 7.3, business value 6.7.
  - Complaints: license cost and unclear licensing (29% cite rising costs), clunky web UI, slow support, metadata management, performance as volumes grow, long implementations.
  - BARC notes "declining" recent feedback.
- **G2, Hyperion Planning** ([page](https://www.g2.com/products/oracle-hyperion-planning/reviews)): 3.9/5 from 51 reviews, cost at the top "$$$$$" tier, about 8-month implementations, slow forms/calcs. **REPORTED.**
- Oracle Planning is in Gartner's 2025 MQ for Financial Planning Software ([abstract](https://www.gartner.com/en/documents/7231730), 14 vendors). Placement was not read. **VERIFIED** (inclusion only).

---

## 2. SAP

### 2.1 BPC (Standard and Embedded)
- **Model.**
  - Standard model: BPC-owned dimensions, Script Logic, and parameter-driven [business rules](https://help.sap.com/doc/57a6237cee974e158cb5ccb84c8b1c4e/11.1.3/en-us/549a4ae0e2ed431f86d31a9d60585242.html) — currency translation, intercompany booking, carry-forward, US eliminations, eliminations and adjustments (including minority), and equity pick-up.
  - Rules run on data send (default.lgf), from Data Manager packages, or on journal post. SAP warns that rules on data send slow saves.
  - **VERIFIED.**
  - Embedded model: BW/4HANA InfoProviders. BARC calls its back end "IT-centric ... Eclipse-based" ([BARC BPC](https://barc.com/review/sap-business-planning-and-consolidation-bpc/)). **REPORTED/analyst.**
- **Lifecycle** ([SAP blog](https://blogs.sap.com/2023/01/23/maintenance-timelines-for-sap-business-planning-and-consolidation-sap-bpc/)):
  - BPC 10.1 NetWeaver: mainstream to 31 Dec 2027, optional extended to 2030.
  - BPC 10.1 Microsoft: to 30 Jun 2026.
  - BPC 2021 for BW/4HANA: to 2027, with the product line "until 2040".
  - BPC embedded in S/4HANA: to 2040.
  - **VERIFIED** (Jan 2023 post; later changes not checked).
- **Sentiment.** BARC (51 reviews): satisfaction 3.4, UX 3.1, functionality 3.8, value 3.5 out of 10. Used "born out of necessity". Reduced SAP investment. **REPORTED.** This is the weakest score set in this file.
- **Where SAP is steering BPC customers.** A competitor ([OneStream blog](https://www.onestream.com/blog/5-things-to-know-about-sap-bpc-as-it-enters-end-of-life-and-maintenance-mode/)) describes the path as FP&A → SAC, consolidation → S/4HANA Group Reporting, profitability → PaPM, and supply chain → IBP, glued by Datasphere/BDC, and calls it "not a straightforward lift-and-shift". **REPORTED** (competitor-biased, but consistent with SAP's own pages).

### 2.2 SAP Analytics Cloud (planning)
- **Model.** Measures-based or classic account models, versions (public/private) as a dimension, and data actions with advanced formulas. Per the [general rules](https://help.sap.com/doc/00f68c2e08b941f081002fd3691d86a7/2023.9/en-US/766b9da1890d431ca29927daee4811b4.html), advanced formulas:
  - compute **only on leaf members**
  - run steps sequentially, with each line seeing earlier overwrites
  - write only where source records exist unless GENERATE_UNBOOKED_DATA is set
  - do not sum RESULTLOOKUP across undeclared dimensions (you must AGGREGATE_WRITETO the unassigned member)
  - use absolute values by default, with sign flipping by account type as an opt-in config
  - **VERIFIED.** Sign and aggregation semantics are config flags inside scripts, not a typed core.
- **Mixed grain** ([disaggregation](https://help.sap.com/doc/00f68c2e08b941f081002fd3691d86a7/2022.11/en-US/fac0e8d372634024b7f2fb275ee98bc7.html)):
  - A value typed on a parent is **physically spread to leaves**: proportionally if booked, otherwise to the Unassigned (#) member or split equally / first / last by aggregation type.
  - Children with opposite account behaviour receive nothing.
  - Caps: 650,000 records per cell and 6.5M per mass-entry session.
  - **VERIFIED.** The "#" member is SAP's version of vNext's "unallocated residual". It is stored data, not a derived view, so it goes stale when leaves change. **INFERRED.**
- **Versions/workspaces** ([public versions](https://help.sap.com/doc/00f68c2e08b941f081002fd3691d86a7/2023.20/en-US/b6e3d093988e4c3eba7eb6c1c110e954.html)):
  - Editing creates a private copy, and publishing writes back.
  - Without the admin-enabled conflict option, "the most recent update will overwrite previous states". With it, the choice is to publish non-conflicting changes only or overwrite (measure models only).
  - **VERIFIED.** This is better than Oracle (it has conflict detection) but still has no merge or rebase.
- **Scale.** Each version defaults to a 5M-fact limit, adjustable ([data & performance](https://help.sap.com/doc/00f68c2e08b941f081002fd3691d86a7/2023.9/en-US/ac714f6f6f86495b972fbe6fe06aa800.html)). **VERIFIED.**
- **Seamless planning** ([SAP blog](https://community.sap.com/t5/technology-blog-posts-by-sap/seamless-planning-between-sap-analytics-cloud-and-sap-datasphere-is-coming/ba-p/13877664)):
  - Model facts are stored in a Datasphere space (HANA Cloud tenants only).
  - Hierarchies are not exposed (they must be rebuilt in Datasphere).
  - Cross-model copy requires the same space.
  - No migration of existing content.
  - Live Datasphere data in seamless models arrived Q4 2025 ([release highlights](https://www.sap.com/products/data-cloud/cloud-analytics/features/release-highlights.html)).
  - **VERIFIED.**
- **Consolidation.** SAC has none. BARC lists "no financial consolidation outside SAP S/4HANA Group Reporting" ([BARC SAC](https://barc.com/review/sap-analytics-cloud/)).
  - Plan consolidation means exporting SAC plans into S/4 tables (ACDOCP → ACDOCU) or pulling them via a Group Reporting task ([SAP Learning](https://learning.sap.com/courses/outlining-consolidation-with-group-reporting/evaluating-the-planning-features-available-for-group-reporting_f217e393-db7a-4ae8-8a62-6ba360eb5d6f)).
  - **VERIFIED.** Planning and consolidation are two engines and two data stores.
- **Sentiment.**
  - BARC (100 reviews): satisfaction 7.5, UX 7.3, functionality 6.9, value 6.5. Complaints: performance at volume, learning curve, cost and licensing changes, immature AI, weak non-SAP connectivity. **REPORTED.**
  - G2: 4.2/5 from 937 reviews, most commonly 1–3 month go-live (for SAC overall, mostly BI) ([G2](https://g2.com/products/sap-analytics-cloud/reviews)). **REPORTED.**
  - Partner story: a BPC→SAC move took about 12 months, with 500+ reports rebuilt and early performance issues from undersized systems ([Protiviti](https://tcblog.protiviti.com/2025/05/06/a-clients-fpa-transformation-the-shift-from-bpc-to-sap-analytics-cloud-planning/)). **REPORTED.**

### 2.3 SAP direction 2025–2026 (BDC, Joule)
- **Gartner MQ.** SAP is named a Leader in the Dec 2025 MQ for Financial Planning Software ([SAP news](https://news.sap.com/2025/12/sap-a-leader-gartner-magic-quadrant-financial-planning-software/)). That article claims BDC as "one data foundation" and an "agentic AI vision". **VERIFIED** (vendor claim).
- **SAP Enterprise Planning.** Announced at Sapphire, May 2026, built on BDC data products plus SAC, with Joule Agents to simulate and "update plans". "General availability is planned for Q3 2026" ([SAP news](https://news.sap.com/2026/05/static-planning-to-continuous-enterprise-planning/)). **VERIFIED** (plan).
- **What actually shipped by Q3 2026.** SAP's [Q3 2026 AI highlights](https://news.sap.com/2026/10/ai-release-highlights-q3-2026/) list:
  - Financial Closing Assistant (seven agents) and Financial Consolidation Assistant (data-submission and orchestration agents), both in "phased" GA
  - SAC prompt insights and story code generation
  - **no Enterprise Planning item**
  - **VERIFIED.** Whether Enterprise Planning went GA is **unclear**.
- **Q1 2026.** SAP's [Q1 2026 highlights](https://news.sap.com/2026/04/sap-business-ai-release-highlights-q1-2026/) contain no SAC or close AI features. **VERIFIED.**

---

## 3. What Oracle and SAP do better than vNext today (honest)
1. **Regulatory and statutory depth.**
   - FCCS ships multi-GAAP, equity pickup, complex ownership, configurable consolidation rules, supplemental data, and Tax Reporting with Pillar Two and CbCR ([subscriptions](https://docs.oracle.com/en/cloud/saas/enterprise-performance-management-common/cgsad/1_about_epm_cloud_new_sku_changes.html)).
   - BPC ships US eliminations, minority calcs and equity pick-up as parameterised rules.
   - vNext has golden tests planned, but no proven statutory content. **VERIFIED/INFERRED.**
2. **Close-adjacent modules.** Reconciliation compliance, transaction matching, task management, narrative/book reporting with Word/PDF output, and EDM governance — each a product vNext would need to build or integrate. **VERIFIED.**
3. **ERP gravity and data access.** SAC live write-back on SAP sources and S/4 Group Reporting on the universal journal. Oracle has native Fusion ERP integration and drill-back. BARC lists both as top praised features. **REPORTED.**
4. **Scale track record.** One SAC case cites 400 plants, 37 countries and 1,000+ users (vendor); Oracle has Fortune-500 Hyperion estates. vNext's full-recompute-per-tenant in memory is unproven at 10^9-cell scale. **INFERRED** risk for vNext.
5. **Ecosystem and Excel.** Smart View and Analysis for Office, thousands of certified consultants, and partner accelerators. vNext's buyers will ask "who implements it?". **INFERRED.**
6. **Allocation traceability (EPCM)** and **metadata change governance (EDM)** already embody parts of explain() and proposals, in narrow modules. **VERIFIED.**

---

## (a) Five most important shortfalls

| # | Shortfall | Evidence strength |
|---|---|---|
| 1 | **Semantics live in hierarchy position and storage mode, not typed properties.** FCCS opening balance, FX and CTA are wrong when accounts sit in the "wrong" parent (open known issues; one fix is recreating the app). Essbase Hybrid can give different results from BSO for the same script. SAC sign handling is a script config flag. | **Strong, VERIFIED** (vendor's own troubleshooting docs) |
| 2 | **No lineage for derived numbers.** Oracle Planning's audit skips rule, data-map and load changes. GenAI narratives have no documented number check. Explainability exists only in silos (EPCM rule tracking, IPM Insights Analysis). | **Strong, VERIFIED** (docs); narrative gap VERIFIED only as "not documented" |
| 3 | **Drafts are last-writer-wins.** Oracle sandboxes overwrite with no merge or rebase, and FreeForm has no sandboxes or approvals at all. SAC publish overwrites unless an admin enables conflict options (measure models only). | **Strong, VERIFIED** |
| 4 | **Mixed-grain planning copies data down.** SAC disaggregation physically writes to leaves or "#", with record caps. Hybrid dynamic parents are not loadable. Targets and detail cannot coexist as live, reconcilable facts. | **Strong, VERIFIED** (mechanics); user pain **REPORTED/INFERRED** |
| 5 | **Cost, complexity and consultant dependence; planning and consolidation split.** Named-user licensing at $250/$500 per month with a 3-year minimum, AI and Groovy Enterprise-only. About 8-month implementations (G2), about 12-month BPC→SAC moves. BARC BPC scores ~3.5/10. SAP runs planning (SAC) and consolidation (S/4 GR) as separate engines connected by exports. | Pricing **VERIFIED**; timelines and satisfaction **REPORTED** |

## (b) Things vNext must match or beat
1. **A consolidation pipeline at FCCS parity**, with golden tests published per operator: translation with an FX movement breakout (opening / movement / CTA / CICTA), proportionalisation, standard and configurable eliminations, ownership change on opening balances, equity pickup, NCI, multi-GAAP, and org-by-period with restatement. Typed account classes must make correctness independent of hierarchy placement.
2. **Governed metadata change.** Match EDMCS's per-target request, validation and approval (a failed target blocks only itself), then extend the same proposal mechanism to data and AI-agent edits.
3. **Predictive baseline at no extra cost.** Oracle's Auto Predict, IPM Insights (bias, anomaly, movement) and multivariate Advanced Predictions set the floor. vNext's why_moved must at least equal "Insights Analysis" and be exact, not statistical.
4. **Excel-native round-trip and board-book output.** Smart View / Analysis for Office parity, plus narrative and book reporting.
5. **Allocation traceability at EPCM level** (rule-by-rule results, calc history at any point in time). vNext's bitemporal log should give this for free across all modules.

## (c) Gaps no EPM product fills well (from this research)
- **One engine for plan and actual consolidation with mixed grain.** Plan at segment level, actuals at entity × account, then consolidate both with FX and eliminations in one model, with the unexplained gap shown as a live residual instead of a spread. Oracle uses separate Planning and FCCS apps. SAP uses separate SAC and S/4 GR. **INFERRED.**
- **Git-grade collaboration on financial models.** No vendor I read offers branch, rebase and three-way merge with conflict reasons for data and metadata together. **VERIFIED** for Oracle and SAP.
- **Verifiable AI.** Shipped "agents" are assistants (diagnosis, modelling help, closing tasks). None documents agent output as a proposal gated by deterministic invariants (balance, tie-out, CTA closure), or LLM narratives checked number-by-number against the engine. **VERIFIED** for Oracle's documented GenAI architecture; SAP agents are too new to judge.
- **As-of / as-known bitemporal restatement.** "What did we report for March, as we knew it on April 10, versus now, and why did it move?" Org-by-period and audit logs approximate this, but no product exposes it as a first-class query. **INFERRED.**
- **Day-one CoA mapping with trial-balance tie-out.** Every source here assumes partner-built mappings (Data Integration, Data Manager). An AI Mapper that proves tie-out is unoccupied ground in Oracle/SAP. **INFERRED.** Check Pigment, OneStream and Planful before claiming it is unique.
