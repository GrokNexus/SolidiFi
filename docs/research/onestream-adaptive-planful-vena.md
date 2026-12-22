# OneStream, Workday Adaptive Planning, Planful, Vena: competitive research for vNext

Research date: 2026-12-16. Every source was opened in this session. Tags: **VERIFIED** (a source I read says it), **REPORTED** (a review or practitioner anecdote), **INFERRED** (my reasoning).

Caveats: OneStream's HTML docs are behind a login, so I used its public PDF guide, community and analyst pages. Reddit was unreachable through search; the only Reddit signal is a competitor's (Datarails) summary, so practitioner evidence leans on G2, Capterra, PeerSpot, TrustRadius and BARC. Gartner placements and Critical Capabilities scores are paywalled; I could only confirm who was evaluated (FP&A MQ, Dec 2025: [abstract](https://www.gartner.com/en/documents/7231730); Close MQ, Mar 2026: [abstract](https://www.gartner.com/en/documents/7561521); all four vendors appear in both, except Workday is absent from the Close MQ).

---

## 1. OneStream

### Company facts
- **IPO to take-private.** Hg agreed on 2026-01-06 to buy OneStream for $24/share, about $6.4B equity value, a 31% premium. Close was expected in H1 2026. **VERIFIED** ([Hg release](https://hgcapital.com/insights/onestream-to-be-acquired-by-hg/)). A Latham note titled as a "completed acquisition" (Apr 2026) appeared in search; not opened, so completion is unverified.
- **At IPO (Q1 2024).** ARR was $480M, net retention 118%, and the average new-customer ACV $300K. Professional services were 8% of revenue because most implementation runs through 250+ partners (Accenture, KPMG, PwC and others). **VERIFIED** ([Meritech S-1 breakdown](https://meritech.substack.com/p/onestream-s-1-breakdown)).
- **Customers.** About 1,800 and 18% of the Fortune 500 (May 2026). **VERIFIED** (OneStream agents release, linked below).

### Architecture and model
- **Data unit.** Cube × Entity × Parent × Consolidation × Scenario × Time; Account, Flow and UD1–8 sit inside it (18 dimensions in all). Results are calculated and stored per data unit, Dynamic (on demand) or Stored (calc sequence). Size guidance: ~250k records (standard), 750k+ (large sparse), ~1M at top entity (hybrid). **VERIFIED** ([Design & Reference Guide PDF](https://documentation.onestream.com/8.4.0/Content/PDFs/Design_and_Reference_Guide.pdf)). Translating to every currency is discouraged for performance. **VERIFIED** ([community: Consolidation dimension](https://community.onestreamsoftware.com/blog/blog/the-consolidation-dimension/12991)).
- **Rules.** Member formulas and business rules compile to VB.NET against the API (PDF). C# works in business rules but not directly in member formulas; VB.NET stays the default because finance staff can read it. **VERIFIED** ([community thread, Sep 2025](https://community.onestream.com/rules-8/c-is-it-now-widely-used-for-brs-2175)).
- **Extensible Dimensionality and mixed grain.** *Horizontal:* scenario types share parents but differ in base members (e.g. budget at Net Revenue, actuals in detail). *Vertical:* business-unit detail cubes roll into a summary cube via a shared entity hierarchy. **VERIFIED** ([community extensibility series](https://community.onestreamsoftware.com/tag/Extensible%20Dimensionality)). So grain is fixed per scenario type and cube at design time, not per value. Pitfalls: extending from a parent member breaks the rollup, and you "cannot add a summary cube above" once workflows run and data is loaded (same source). No native "unexplained residual" for top-down targets found. **INFERRED**.
- **Consolidation.** Local → Translated → OwnerPreAdj → Share (× % consolidation) → Elimination → OwnerPostAdj. Eliminations are stored **per node** (parent + entity), so one entity eliminates differently under different parents. **VERIFIED** (community, above). Matrix consolidation exists (doc title in search results; page behind login, unverified). FX overrides and CTA are modelled with paired non-translating Flow members, and one practitioner advises building the calc in Excel first to check UAT. **REPORTED** ([community thread](https://community.onestreamsoftware.com/discussions/AppBuild/currency-overrides-on-movements/14842)).
- **Lineage.** The Origin dimension (Import, Forms, AdjInput, AdjConsolidated, Elimination with Direct/Indirect) separates values by how they arrived: source-class lineage, not per-cell causal lineage. **VERIFIED** ([community: Origin](https://community.onestreamsoftware.com/blog/blog/the-origin-dimension/13109)).
- **Scale.** BI Blend is a separate *read-only* relational column store that skips cube audit controls, a second engine for transactional data. **VERIFIED** ([BI Blend overview](https://documentation.onestream.com/docs/Content/BI%20Blend/BI%20Blend%20Overview.html)). Analytic Blend dates from Fall 2019. **VERIFIED** ([ISG/Ventana](https://isg-one.com/analyst-perspective/onestream-wins-our-innovation-award-in-office-of-finance-with-analytic-blend)).
- **Solution Exchange.** Marketplace plus PartnerPlace, where partner apps are priced and revenue-shared (Apr 2023). **VERIFIED** ([CFO Dive](https://www.cfodive.com/news/onestream-expands-platform-eyeing-cfo-app-store/647897/)). Most solutions are free to customers. **VERIFIED** ([BARC](https://barc.com/?p=103697)).

### AI (SensibleAI)
- **What exists.** SensibleAI Studio is a library of ML and GenAI routines: anomaly detection, time series, NL query and narrative. SensibleAI Forecast uses AutoML with external drivers and says it has "no black boxes". **VERIFIED** ([OneStream blog, Apr 2026](https://www.onestream.com/blog/what-is-sensibleai-studio-agents-and-forecast/)).
- **Agents GA (2026-05-19).** The agents are Forecast, Finance Analyst, Search Analyst and Deep Analysis. A "Finance Agentic Layer" gives Copilot, ChatGPT, Claude and Gemini governed access over MCP. **VERIFIED** ([OneStream news](https://www.onestream.com/news/onestream-unlocks-agentic-ai-for-the-office-of-the-cfo-with-finance-agentic-layer-announces-general-availability-of-sensible-ai-agents/)).
  - The release describes only query, report and workflow access. It mentions no human-approval gate on agent outputs. **VERIFIED** (absence in that release).
- **Analyst caveats (ISG, June 2025).** Uneven availability; Studio aimed at "partners and trained specialists"; benefits "potential rather than demonstrated". **VERIFIED** ([ISG](https://research.isg-one.com/analyst-perspectives/onestream-roadmap-for-ai-and-agents)).

### Where it falls short
- **Cost and time.** Vendor-commissioned TEI composite: about a 9-month first phase, $500K partner fees, and a 3-year cost of about $3.7M including $1.57M ongoing management (200 partner hours per quarter at $250/hr). **VERIFIED** but commissioned ([Forrester TEI](https://tei.forrester.com/go/onestream/finance)). Independent estimates: SI services of $500K–$2M+ (2–4× license), year 1 of $600K–$1.9M, and 6–18 months to deploy. **VERIFIED** as estimates, sample not disclosed ([CFO Shortlist](https://www.cfoshortlist.com/reports/onestream-pricing)).
- **Skills and partners.** Reviewers report "requires scripting skills", "not a do-it-yourself job" and a year to implement. **REPORTED** ([PeerSpot](https://www.peerspot.com/products/onestream-reviews), 5 reviews). BARC users cite VB.NET rule writing, a steep learning curve and an "engineer-focused" product. **REPORTED** ([BARC](https://barc.com/?p=103697)).
- **Usability and performance.**
  - Slow with large data volumes, weak documentation, complex dashboards, and admins still need a native Windows client. **REPORTED / VERIFIED** (BARC).
  - Lag at close, hard-to-train Excel add-in. **REPORTED** ([Capterra](https://www.capterra.com/p/153745/OneStream-XF/reviews/?page=2)).
  - G2: 4.6/5 from 171 reviews; "6–12 months" to implement; wants to "simplify customization and metadata management". **REPORTED** ([G2](https://www.g2.com/products/onestream-xf/reviews)).

### What it does better than vNext (honest)
- Consolidation depth proven at Fortune-500 scale (node-level eliminations, ownership, Origin lineage, matrix consolidation); vNext has none yet.
- Partitioned calculation (data units) answers scale; vNext's full per-tenant recompute is unproven there (**INFERRED** risk).
- 250+ partners, prebuilt solutions, and an MCP layer that already ships.

---

## 2. Workday Adaptive Planning

### Architecture and model
- **Engine.** Elastic Hypercube Technology (EHT) is in-memory and adds memory and compute on demand. "Embedded AI" skips empty cells and anticipates calculations. GA July 2023. No benchmarks are published. **VERIFIED** ([Workday newsroom 2023](https://newsroom.workday.com/2023-07-11-Workday-Introduces-the-Next-Generation-Elastic-Hypercube-Technology-for-Workday-Adaptive-Planning?asPDF=1); [Workday blog](https://blog.workday.com/en-us/the-need-greater-planning-performance-scalability.html)). Its claim of "virtually unlimited dimensions" is marketing; the limits page says otherwise (see below).
- **Sheets.** Standard (accounts or levels by time), Modeled (record lists) and Cube (pivotable). Users enter values, formulas, splits and **break back** (top-down spreading across account, level, dimension and time rollups). **Cell Explorer** shows the formula and drills to contributing detail and source. **VERIFIED** ([Concept: Sheets](https://doc.workday.com/adaptive-planning/en-us/workday-adaptive-planning-documentation/sheets/uxd1623709648331.html)).
- **Hard limits** ([Adaptive Planning Limits](https://doc.workday.com/adaptive-planning/en-us/workday-adaptive-planning-documentation/product-support/reference--adaptive-planning-limits.html)), **VERIFIED**: cube sheets 10 custom dimensions, 250M facts, 120B intersections; 100,000 levels; 1M values per custom dimension; 15 scenarios per user, 5,000 per instance; matrix reports 3M cells; only 3 secured custom dimensions; **audit trail kept 12 months, user activity 30 days.**
- **Versions and mixed grain.** Plan versions take an **actuals overlay** up to "Start of plan" (actuals for closed periods, plan after: masking, per version), with "lock leading months". New versions start as **copies** (data, formulas, notes, audit history). **Global changes (adding or deleting accounts or levels) still affect locked versions**, so a budget of record can shift; archiving (leaf plus calculated values) is the workaround. **VERIFIED** ([Plan versions](https://doc.workday.com/adaptive-planning/en-us/workday-adaptive-planning-documentation/modeling/managing-the-model/versions/plan-versions/yaa1658781166174.html)).
- **Consolidation.** IC elimination rules, a consolidation-percentage sheet for minority interest, and journal-entry versions for multi-ERP; setup is referred to Workday services or a partner; CTA not described on the overview. **VERIFIED** ([Consolidation](https://doc.workday.com/adaptive-planning/en-us/workday-adaptive-planning-documentation/modeling/managing-the-model/consolidation/mky1623709148369.html)). CTA, eliminations and minority interest are "system accounts" unsupported in optimized matrix reports. **VERIFIED** ([report optimization](https://doc.workday.com/adaptive-planning/en-us/workday-adaptive-planning-documentation/product-support/thb1676496861029.html)). The marketing page makes no concrete close claims ([product page](https://workday.com/en-us/products/adaptive-planning/epm-close-and-consolidation-software.html)). Deeper consolidation (NCI, equity pickup) is documented in Workday Financials' "AP&C" guide. **VERIFIED** ([AP&C guide](https://doc.workday.com/admin-guide/en-us/adaptive-planning-and-consolidation/financial-accounting-in-ap%26c/consolidations-and-eliminations-in-ap%26c/cgu1542413441587_1.html)).
- **Integration.** Custom connectors are JavaScript on V8 (800 MB heap, 10 min CPU). **VERIFIED** ([CCDS](https://doc.workday.com/adaptive-planning/en-us/workday-adaptive-planning-documentation/integration/managing-data-integration/design-integrations/custom-cloud-data-source-ccds-/introduction-to-ccds/brf1623710220534.html)).

### AI claims (2024–2026)
- **Agents.** The Planning Agent was early access or GA in Sept 2025, claiming 30% less exploration time for early customers. Financial Close, Cost & Profitability and Financial Test agents were announced for 2026. **VERIFIED** ([Workday newsroom Sept 2025](https://newsroom.workday.com/2025-09-16-Workday-Illuminate-TM-Expands-with-New-AI-Agents-for-HR,-Finance,-and-Industry)).
- **Adaptive Decision Intelligence (2026-05-27).** NL questions, driver explanations, Monte Carlo, and "commit decisions to the governed plan" with an audit trail of who approved. Early adopters only, broader availability later in 2026. **VERIFIED** ([Nasdaq/Workday PR](https://www.nasdaq.com/press-release/workday-introduces-adaptive-decision-intelligence-bringing-planning-questions)).
- **Architect Agent.** Builds and updates models from plain language. The image shows a deployment plan "ready to approve". Also an MCP server for external LLMs. No availability stated. **VERIFIED** as marketing ([AI for FP&A](https://www.workday.com/en-us/products/adaptive-planning/ai-for-fpa.html)). *This is the closest competitor to vNext's "AI proposes, people approve" pattern.*
- **User reception.** G2 summary: AI reception "mixed", value and access unclear. **REPORTED** ([G2](https://www.g2.com/products/workday-adaptive-planning/reviews)).

### Where it falls short
- **Performance and models.** G2: 4.3/5 from 466 reviews; slow load and refresh on large models; formulas and troubleshooting hard to follow; 3–6 months to implement. **REPORTED** (G2).
- **Setup, cost, support.** "Setup took aaaaaaages", "cost is usually high", support delays. **REPORTED** ([Capterra](https://www.capterra.com/p/130072/Adaptive-Insights/reviews/)).
- **Planning depth.** Multi-year planning and data-integrity pain. **REPORTED** ([TrustRadius](https://trustradius.com/reviews/workday-adaptive-planning-2024-09-18-13-41-46)).
- **Structural.** **INFERRED** from the limits: versions as copies, metadata changes that affect locked versions, 12-month audit retention, and a 10-dimension cube sheet.

### What it does better than vNext
- Ease of use; break back and actuals overlay shipped; Cell Explorer drill-to-source today; elastic scaling; native Workday HCM and Financials; about 7,000 customers ([Workday blog](https://blog.workday.com/en-us/workday-leader-gartner-mq-financial-planning-fourth-year.html)).

---

## 3. Planful

### Architecture and model
- **Structured Planning.** Financial segments (Legal Entity, Account, Interco, custom) define the chart of accounts ([Define Financial Segments](https://help.planful.com/v4/docs/define-financial-segments)). **Budget entities** use a *subset* of segments (example: Company and Department of six), and data enters only through templates attached to an entity. That is Planful's mixed grain: plan at a coarser intersection than actuals, fixed by configuration. **VERIFIED** ([Budget entities](https://help.planful.com/v2/docs/everything-you-need-to-know-about-budget-entities)).
- **Dynamic Planning.** A separate multidimensional engine with web and Excel front ends that reads the Financial Cube and supports sub-models. **VERIFIED** ([About Dynamic Planning](https://help.planful.com/v2/docs/about-dynamic-planning)). Two engines mean two modeling paradigms. **INFERRED**.
- **Consolidation.** A fixed sequence: local → common → interim → reporting currency, with dynamic journals, NCI, elimination sets, retained earnings, hyperinflation and CTA, then a reporting-cube process. **VERIFIED** ([Intro to Consolidation](https://help.planful.com/v4/docs/intro-to-consolidation)). Stated limits (same page, **VERIFIED**): **if any elimination posting fails, the entire consolidation fails**; cash-flow currency calcs skip pre-loaded budget scenarios; reporting currency covers only Actual, Budget and Forecast; inactive dynamic journals and NCI are not cleared.
- **Ownership.** Vector Capital-backed; CEO John Herr (ex-Adaptive Insights) since Oct 2025; 1,500+ customers. **VERIFIED** ([Planful PR](https://planful.com/pressrelease/planful-announces-john-herr-as-chief-executive-officer/)).

### AI
- **Products.** Predict, Predict Signals (anomalies), Analyst Assistant (Oct 2025), Planner Assistant (GA 2026-04-29). Claims explainable forecasts and no training on customer data; no human-approval gate described. **VERIFIED** ([Planful PR](https://planful.com/pressrelease/planful-launches-planner-assistant/)).
- **Number checking.** The CTO says the LLM generates "domain specific instructions", an external calculation engine computes the numbers, and results are verified against actuals. This is close to vNext's LLM-plus-number-checker idea. Analyst disclosure: Planful paid for the travel. **VERIFIED** ([diginomica](https://diginomica.com/planful-perform-2025-if-fpa-ticket-burnout-can-ai-change-finance-narrative)).

### Where it falls short
- **Ratings and timelines.** G2: 4.3/5 from 514 reviews; slow refresh and calculation on large models; templates hard to build; about 5 months to implement. **REPORTED** ([G2](https://www.g2.com/products/planful/reviews)).
- **Reviewer complaints.** "Tall learning curve", "DLR rules are touchy", integrators "oversold", features "only available at a price". **REPORTED** ([Capterra](https://www.capterra.com/p/72818/Host-Analytics-EPM-Platform/reviews/)).
- **One manager's account.** Structured Planning is "very clunky" for mass changes; some reports need MDX; the sandbox became a paid add-on; consolidation rated 6/10. **REPORTED** ([TrustRadius](https://www.trustradius.com/reviews/planful-2023-11-20-10-20-51)).

### What it does better than vNext
- Plan, close and consolidation packaged for the mid-market; full journal lifecycle (recurring, dynamic, auto-reversing); hyperinflation; AI that already separates LLM text from engine numbers.

---

## 4. Vena Solutions

### Architecture and model
- **Engine.** Excel is the UI. CubeFLEX is "a secure OLAP database" behind it. No published scale figures. **VERIFIED** ([Vena LP](https://www.venasolutions.com/lp/vena-top-rated-enterprise-fpa-software)).
- **Modeler.** Dimensions, members, attributes, bulk member moves; versions are named copies of a base; a revisions table logs model changes. **VERIFIED**, 2021 post ([Vena blog](https://venasolutions.com/blog/vena-new-modeler)). No public docs found on rule language or dimension limits: **evidence thin.**
- **Consolidation.** Vena Financial Consolidation went **GA 2026-08-26**: FX translation, IC matching and eliminations, ownership structures, top-sides, period locks, and "data provenance". It is marketing only, with no methodology, and CTA is not mentioned. **VERIFIED** ([Vena PR](https://www.venasolutions.com/newsroom/vena-launches-advanced-financial-consolidation-solution)).
- **Pricing.** Vendr: median ~$34K/yr (34 deals); mid-market year 1 $100–180K with implementation; contributor seats $3–6K/yr; the page's figures conflict. **VERIFIED** ([Vendr](https://www.vendr.com/marketplace/vena-solutions)).

### AI
- **Vena Copilot.** Announced April 2024 (date read from the release URL) as a beta on Azure OpenAI (GPT-4) plus CubeFLEX. **VERIFIED** ([BusinessWire](https://www.businesswire.com/news/home/20240403738370/en/Vena-Introduces-Vena-Copilot-a-Complete-Planning-AI-Assistant-Purpose-Built-for-FPA-Teams)).
- **Copilot for Teams.** GA May 2025, with Reporting and Analytics agents. The Planning agent was "Roadmap 2025". **Write-back is not stated.** **VERIFIED** ([Vena PR](https://www.venasolutions.com/newsroom/vena-sets-new-standard-in-agentic-ai-for-fpa-with-microsoft-teams-integration)).

### Where it falls short
- **Speed and stability.** "Complex model generally slow down when dozens of tabs pull fresh cube data at once". Excel add-in instability from plugin conflicts. Imported Excel models "formula differences". **REPORTED** ([Capterra](https://capterra.com/p/131246/Vena/reviews/)).
- **Reconciliation.** Integration latency "causing reports to differ" and Vena "does not tally" with the ERP. **REPORTED** (same page).
- **Ratings, rollout, cost.** G2: 4.5/5 from 490 reviews; 3–6 months typical rollout, some 6–12; perceived cost at the top tier; slow escalations. **REPORTED** ([G2](https://www.g2.com/products/vena/reviews)).
- **Reddit (second-hand).** A competitor's count of Reddit comments: 31 negative to 17 positive, citing implementation trouble, support turnover, and slowness at volume. **REPORTED**, second-hand and biased ([Datarails blog](https://www.datarails.com/blog/fpa-software-reddit-reviews/)).

### What it does better than vNext
- Zero retraining for Excel users (the strongest adoption lever here); Microsoft-native (Excel, Teams, Power BI, Fabric); consolidation with ownership structures now shipping.

---

## 5. Cross-check against vNext's design

| vNext idea | Closest existing equivalent | Verdict |
|---|---|---|
| Forecast = actuals on closed months + plan elsewhere (masking) | Adaptive actuals overlay plus "Start of plan" (VERIFIED) | **Not novel** as a user feature. Novel only if masks compose freely across any dimension, not just time per version. |
| Enter at any grain; residual is "unallocated" | OneStream horizontal extensibility, Planful budget entities, Adaptive break back (all fixed or spreading) | **Genuinely different.** All three either fix grain at design time or *copy and spread*. None keeps an explicit residual (INFERRED from docs read). |
| Bitemporal log; metadata as-of | Adaptive: metadata changes hit locked versions, 12-month audit retention (VERIFIED). OneStream: summary cube can't be added after loads (VERIFIED). | **Real gap**: the limits are documented; the absence of an as-of alternative is INFERRED. |
| explain(cell) / why_moved | Adaptive Cell Explorer (drill to contributors); OneStream Origin dimension (source class) | **Partial competitors exist.** vNext must beat drill-down with *causal* deltas across translation and eliminations. |
| Golden-tested consolidation operators | Practitioners rebuild FX and CTA in Excel to check UAT (REPORTED) | **Real pain.** None of these four ships tested operators as a feature (INFERRED). |
| AI proposes, deterministic checks, human approves | Workday Architect Agent "ready to approve", Decision Intelligence approver audit (marketing); Planful engine-verified numbers | **Closing fast.** vNext's edge must be *deterministic invariants and tie-outs*, not approval UI. |
| AI Mapper (CoA mapping plus TB tie-out) | No direct equivalent found in these four | **Open lane**, but low barrier to copy (INFERRED). |
| Full in-memory recompute per tenant | OneStream partitions by data unit (250k–1M records); EHT scales elastically | **Biggest technical risk** in vNext. Expect to need incremental or partitioned recalc for large consolidations (INFERRED). |

---

## (a) Five most important shortfalls of these products

1. **Implementation is long, partner-led and expensive.** OneStream: 9-month first phase, $500K partner fees and $1.57M of 3-year ongoing management in a vendor-commissioned TEI; independent estimates of $600K–$1.9M in year 1. Adaptive, Planful and Vena: about 3–6 months typical on G2, Vena up to 12. VB.NET and scripting skills are cited for OneStream. *Evidence: strong* (multiple VERIFIED estimates plus many REPORTED).
2. **Metadata is rigid and restatement is fragile.** OneStream can't add a summary cube after loads and must extend from base members only. Adaptive global changes affect locked versions. Vena reviewers say new dimensions need "careful admin planning". G2 asks OneStream to "simplify… metadata management". *Evidence: medium-strong* (VERIFIED docs plus REPORTED).
3. **Scale is handled by splitting engines or partitioning.** OneStream data-unit ceilings plus a separate read-only BI Blend; Adaptive at 10 dimensions and 250M facts per cube sheet and 3M report cells; slow large-model complaints for all four. *Evidence: medium* (VERIFIED limits, REPORTED speed).
4. **Short or coarse audit history and lineage.** Adaptive keeps 12 months of audit trail. OneStream lineage is by origin class, not per-cell cause. Vena users report numbers that don't tie to the ERP after sync lag. *Evidence: medium for Adaptive (VERIFIED), thin to inferred for the others.*
5. **AI mostly reads and narrates; governed write paths are immature.** OneStream agents GA'd in May 2026 with no approval gate described, and Studio is aimed at specialists. Workday's write-capable Decision Intelligence and Architect Agent were early-adopter or unstated in availability. Vena's write-back is unconfirmed. G2 calls Adaptive AI reception "mixed". *Evidence: medium on what ships (VERIFIED), thin on real-world value.*

## (b) Things vNext must match or beat

1. **Consolidation completeness on day one of the close module.**
   - OneStream-grade member flow (Local → Translated → Share → Elim → PostAdj).
   - **Node-level** eliminations (the same entity eliminates differently under different parents), ownership and NCI, CTA via flow or roll-forward.
   - Planful's hyperinflation and full journal lifecycle.
   - vNext's "declared operators" must cover these, not a subset.
2. **An Excel front end.** Vena's whole moat, OneStream's add-in and Adaptive's Excel interface show buyers expect it. A web grid alone loses deals (INFERRED from the products' positioning).
3. **Actuals overlay, break back and splits as first-class gestures.** Users already have them in Adaptive. Grain-free entry must still offer explicit "allocate this residual now" spreading.
4. **Connectors, prebuilt content and an MCP endpoint.**
   - Adaptive: JavaScript connectors and native Workday HCM.
   - OneStream: Solution Exchange plus the MCP layer.
   - Workday: an MCP server too.
   - MCP access is now table stakes.
5. **Proven scale.** Answer OneStream's partitioned data units and Workday's elastic EHT with published benchmarks. "Full recompute" needs a documented ceiling and an incremental path.

## (c) Gaps none of these EPM products fills well (INFERRED from what I read)

- **As-known-at reporting.** "Show me Q2 as we reported it, under the hierarchy we had then, and what changed since." Today this needs archived version copies (Adaptive) or frozen cubes.
- **Consolidation rules as testable artifacts.** Golden test suites shipped with the rules, so UAT stops being "rebuild it in Excel and compare".
- **Top-down targets that stay honest.** A coarse target plus visible, shrinking "unallocated" detail, rather than spread numbers that look like real detail.
- **Agent changes gated by accounting invariants.** Balance, tie-to-TB, IC match and FX sanity checks on every AI-proposed change, not only role permissions and an approval click. Workday and OneStream describe permissions and audit, not deterministic accounting checks.
