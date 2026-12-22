# Universal Ledger vNext: consolidation review pack

Prepared 19 December 2026 from the one design (`link-model/platform-v3.md` section 13, its decision log,
`ulp/consolidation.py` and the test results in `link-model/results/`). This pack changes nothing in the design.
When the reviewer's answers come back, they go into platform-v3.md and the engine in place.

Contents

```
 Part A  Cover note to the reviewer (ready to send, no recipient filled in)
 Part B  Who should review, and how long it should take (estimate)
 Part C  How to read this pack, and what the tests can and cannot prove
 Part D  Where I think we may be wrong (summary of flags)
 Part E  The 26 items, one by one
 Part F  Not in section 13, but worth the reviewer's time
 Part G  Evidence index (test, result file, what it shows)
 Part H  Answer sheet for the reviewer
```

---

## Part A. Cover note to the reviewer

> Hi [name],
>
> I'm building a consolidation and planning platform and I'd value an experienced group accountant's eye on
> how it consolidates. The engine is tested to the cent, but against references I wrote from my own reading
> of IFRS, so the tests prove the arithmetic and not the accounting. That second part is what I'm asking you
> to check.
>
> The attached pack lists 26 treatments. For each one it gives the treatment we chose, the standard we
> believe it rests on, a small worked example and the test that shows the engine does it. I've marked the
> ones I think are judgement calls or may be wrong. All the data in it is synthetic, so there is nothing
> confidential to handle.
>
> What would help most is a short answer per item: agree, disagree, or depends, with a line on why. The last
> page has a table for that. If a call to walk through it would be easier, I'm glad to set one up.
>
> Thanks for considering it.
>
> Pentatope

---

## Part B. Who should review, and how long (my estimate)

| Role | Why | Items |
|---|---|---|
| Group consolidation or technical accounting specialist (CA, ACCA or CPA), IFRS first, ideally also US GAAP | Most items are IFRS 3, IFRS 10, IFRS 11, IAS 21, IAS 28, IAS 36 judgements. Someone who has run a multinational group close with foreign subsidiaries and NCI, or who worked in an audit firm's IFRS technical team, reads these fastest | 1 to 24, 26 |
| International tax specialist with Pillar Two experience | Item 25 is a tax computation, and its simplifications are tax questions | 25 (half a day) |
| Optional: someone who has configured HFM, OneStream, Tagetik or similar | Recognises the engine's choices (elimination at lowest common parent, flow dimension, CTA by flow) and can say where ours departs from common practice | any |

My estimate of effort, not a quote: about 2 to 3 working days for the consolidation specialist to read the
pack and answer every item (roughly 30 to 45 minutes an item, less for the plain ones), plus a 1 to 2 hour
walkthrough call. The Pillar Two item adds about half a day for a tax specialist. A reviewer who also
wants to read the engine code (`ulp/consolidation.py`, about 900 lines of Python) should add a day.

---

## Part C. How to read this pack

### What the platform is, in one picture

```
  ledger claims (one row per posted amount, by entity, account, period, flow, partner)
        │
        ▼
  trial balance per entity (local currency, exact)
        │  translate: P&L at each month's average rate, balance sheet at closing rate,
        │             equity and investments at historical rate; CTA is the sum of differences
        ▼
  consolidation operator  (compiled from dated ownership links + frozen consolidation records)
        │  eliminate investments, IC trade, IC balances, IC dividends at the lowest common parent
        │  NCI share of profit, equity and CTA; goodwill, uplift, step gains, disposals from records
        ▼
  consolidated statements and cash flow, computed on read (never booked)
        │
        ▼
  at approval: a stamped snapshot = the point-in-time record
```

Two kinds of input drive consolidation:

- **Ownership links**: who owns how much of whom, from which day, approved through a change set.
- **Consolidation records**: frozen, approved entries for events that need judgement or a valuation
  (acquisition, step acquisition, impairment, equity transaction, loss of control). Records are never edited;
  a later correction to their basis raises a break that someone must clear by recompute or redate.

### What the tests prove, and what they don't

- Each test compares the engine with a reference calculation worked out in the test from the same claims.
  A pass means the engine does what this pack says, exactly or within the stated rounding.
- The references were written by me from my reading of IFRS. If that reading is wrong, the engine and the
  test are wrong together. That is the reason for this review.
- All data is generated (four synthetic companies: oil and gas, devices, platforms, a model lab). No real
  company's year has been run yet.
- Amounts in the result files are in minor units (cents) unless a figure is shown with decimals. In this pack
  I convert them to currency units where I quote them.
- Standards references: IFRS paragraph numbers are given where I'm confident. Where I name a US GAAP topic
  without a paragraph, or say "to confirm", I'm not sure of the exact reference.

### The flags used below

| Flag | Meaning |
|---|---|
| Plain | I think the treatment is standard. A quick confirmation is enough |
| Judgement | A policy choice the platform makes for every company today. Please say whether it's acceptable as a default |
| May be wrong | I think the treatment may be wrong or incomplete for a real company. Please look closely |

---

## Part D. Where I think we may be wrong

| # | Item | Flag | My concern in one line |
|---|---|---|---|
| 7 | Acquisition | May be wrong | US GAAP doesn't allow proportionate NCI; a bargain purchase is refused instead of booked as a gain; contingent consideration is one figure |
| 8 | Fair-value uplift | May be wrong | One life per acquisition. Inventory uplift should release as stock is sold, land never depreciates, intangibles have their own lives |
| 9 | Step acquisition | May be wrong | Engine recycles the associate's OCI. Some OCI (equity at FVOCI, revaluation surplus) goes to retained earnings, not P&L |
| 10 | Impairment | Judgement | Platform records an impairment amount; it does not run the CGU test, and goodwill is held by entity, not by CGU |
| 11 | Ownership change, control kept | Judgement | Not confirmed that the CTA is re-attributed between parent and NCI (IAS 21.48C) |
| 13 | Intercompany | May be wrong | Differences caused only by translating each side at its own average rate land on IC_Diff_PL as if they were errors |
| 17 | Unrealised profit, gaps | May be wrong | No deferred tax under IFRS; US GAAP needs a different treatment (no deferred tax, seller's tax deferred) |
| 18 | Cash flow | Judgement | Interest and dividend classification changes under IFRS 18 from 2027 |
| 21 | Entity merge | May be wrong | A merger of two subsidiaries should change nothing in the group accounts, yet the group shows a Merger_Reserve |
| 22 | Proportionate consolidation | Judgement | IFRS 11 recognises contractual rights, which may differ from the ownership share; US GAAP limits the method |
| 23 | Functional currency change | Judgement | IFRS treatment only; US GAAP treats the two directions differently |
| 24 | Hyperinflation | May be wrong for US GAAP | IAS 29 restatement only; US GAAP remeasures into the reporting currency instead |
| 25 | Pillar Two | May be wrong | Core computation only: no deferred tax recast, no other GloBE adjustments, no safe harbours |

Thirteen of 26 items flagged: 8 "may be wrong", 5 "judgement". Items 4, 6, 8, 15, 16 and 21 are also marked
"judgement" in section 13 of the design itself.

---

## Part E. The 26 items

Each item has the same parts: the question for the reviewer, what the platform does, the standard, a small
worked example (illustrative numbers unless it says they come from a test), the evidence, and my view.

### 1. Translation rates — Plain

**Question.** Is translating P&L at each month's average rate, the balance sheet at the read month's closing
rate, and equity and investments at the historical rate of the month they arose acceptable as the default?
Which equity lines should be historical?

**Platform.** Every month's P&L is translated at that month's average rate and summed; the balance sheet at
closing; share capital, pre-acquisition reserves and investments at historical.

**Standard.** IAS 21.39 to 21.40 (average rate allowed when it approximates transaction rates).
US GAAP ASC 830-30 (to confirm the paragraph).

**Example.** EUR subsidiary, USD group.

```
 Revenue Jan  €100 x avg 1.10 = $110
 Revenue Feb  €100 x avg 1.12 = $112      year to date $222 (not €200 x a YTD average)
 Cash         €500 x Feb close 1.15 = $575
 Share capital €300 x historical 1.05 = $315
```

**Evidence.** `t01_dayone.json` invariants: bs_at_closing, cta_check, tb_zero all true.
`t08_flow_scale.json` size L (3.7M claims, 92 entities): every invariant true.

**My view.** Standard. The only open point is which equity lines your group keeps at historical rate.

### 2. Goodwill and uplift as assets of the foreign subsidiary — Judgement

**Question.** Is it right that goodwill, the fair-value uplift and its deferred tax are treated as the
acquiree's assets and liabilities, translated at closing rate, for every acquisition?

**Platform.** They sit in the acquiree's currency; their translation difference goes to CTA.

**Standard.** IAS 21.47. US GAAP ASC 830-30-45-11 (to confirm) reaches the same result.

**Example.** Goodwill €40 on acquisition at 1.10 = $44. At year end, rate 1.20: $48. The $4 goes to CTA.

**Evidence.** `t06_regression.json` platform_engine: 1,545 cells against the round 3 reference,
exact_mismatches 0. `t09_prior_year.json`: all six year-cut runs pass.

**My view.** Right under IAS 21.47. Check that no group wants goodwill held in the parent's currency for an
acquisition made through an intermediate holding company in a third currency.

### 3. CTA and its NCI share — Plain

**Question.** CTA is the sum of every amount's translation difference, not a balancing figure, and the NCI's
share is moved to NCI (`CTA_NCI_Reclass`). Is the NCI share right under indirect ownership?

**Platform.** Each amount's difference is put on flow F_FX; CTA equals the sum. NCI's share is reclassed.

**Standard.** IAS 21.39(c), 21.41 (NCI share of exchange differences attributed to NCI).

**Example.** Subsidiary 80% owned, net assets €1,000 constant, rate moves 1.10 to 1.20: CTA $100. Parent $80,
NCI $20. Indirect: parent owns 80% of A, A owns 75% of B. For B's CTA the parent's effective share is 60%
and NCI's 40% (25% at B plus 20% of 75% through A).

**Evidence.** `t08_flow_scale.json` cta_split_equals_plug true at S, M and L sizes.
`t10_unrealised_profit.json` cta_moved_by_a_non_fx_flow empty.

**My view.** Standard. Please confirm the 40% effective split in the indirect example is what you'd expect.

### 4. Year-end close on read — Judgement

**Question.** Earlier years' P&L, NCI income included, closes into retained earnings on read and is never
booked; NCI equity is always the NCI's share of net assets at the read. Does this give the same equity split
as a booked close?

**Platform.** No closing entries are posted. A read of 2026 shows 2025's profit in opening retained earnings.

**Standard.** Presentation only; no standard requires a booked close. IFRS 10.B94 (NCI shares losses even into
deficit) bears on it.

**Example.** Subsidiary 80%, net assets 1,000 at end 2025 including 2025 profit 500. 2026 read: parent's
opening retained earnings include 400; NCI equity is 20% x 1,000 = 200. Under full goodwill (NCI at fair
value) NCI equity should also include the NCI's goodwill and its share of the uplift.

**Evidence.** `t09_prior_year.json`: the round 3 year cut at 0, 3, 4, 5, 6 and 11 months; 1,545, 1,229,
1,102, 994, 854 and 136 cells, 0 mismatches in every run.

**My view.** Sound as a mechanism. Please confirm that under full goodwill "NCI's share of net assets"
includes NCI goodwill and uplift. The engine adds NCI goodwill when the record uses full goodwill, but the
wording in section 13 doesn't say so.

### 5. Opening balances — Plain

**Question.** This year's opening is last year's close at last year end's closing rate; the change in rate
shows as F_OPEN on CTA. Does opening always equal last year's signed-off close?

**Example.** Net assets €1,000 at 31 Dec 2025 rate 1.10 = $1,100 opening. January close rate 1.12 = $1,120.
The $20 shows on CTA under flow F_OPEN, separate from the month's movements.

**Evidence.** `t09_prior_year.json` run 6: continuity check passes.

**My view.** Standard. The signed-off close is the approved snapshot; the live read and the snapshot agree
unless someone posts to the closed year (item 6).

### 6. Restating a closed year — Judgement

**Question.** A correction posted to a closed, unlocked year changes this year's opening retained earnings on
the next read. Once the year is locked the correction is refused. Should unlocked prior years be allowed at
all, and who should be allowed to lock?

**Standard.** IAS 8.42 (restate the opening balances of the earliest period presented), IAS 8.49 (disclosure).
US GAAP ASC 250-10-45-23 (to confirm).

**Example.** An FY2025 expense of 50 is found in March 2026 and posted to December 2025. The next 2026 read
shows opening retained earnings 50 lower. If FY2025 is locked the posting is refused and must go to 2026.
The approved FY2025 snapshot keeps the figures as reported.

**Evidence.** `t09_prior_year.json` run 6: restatement moves opening retained earnings by the correction;
lock_refuses_correction true.

**My view.** Mechanically right. The accounting question is whether a refused correction to a locked year
pushes users to book a material prior-period error in the current year, which IAS 8 does not allow.

### 7. Acquisition — May be wrong

**Question.** Goodwill = consideration + fair value of interest held before + NCI - share of fair value of net
assets; NCI at proportionate share or at fair value, chosen per record. Is that complete?

**Standard.** IFRS 3.32 (goodwill), IFRS 3.19 (NCI choice per acquisition), IFRS 3.39 to 3.40 and 3.58
(contingent consideration at fair value, later changes to P&L), IFRS 3.45 (measurement period), IFRS 3.34 to
3.36 (bargain purchase gain). US GAAP ASC 805: NCI at fair value only (to confirm the paragraph).

**Example.**

```
 Pay 1,200 for 80%; fair value of net assets 1,000
   proportionate NCI:  NCI 200, goodwill 1,200 + 200 - 1,000 = 400
   fair-value NCI 280: goodwill 1,200 + 280 - 1,000 = 480
```

From the test (oil and gas company, 100% of Gulf_Offshore on 1 April 2026): consideration 18,884,078.00, net
assets 14,526,214.00, goodwill 4,357,864.00, engine equal to expected.

**Evidence.** `t03_acquisition.json` check: goodwill_ok true, cfa_ok true, matches_preview true.
`t07_v3.json` records: negative_goodwill_refused ("a bargain purchase is a gain"), second record, edit and
delete refused, late correction raises a basis break. `t13_records.json`: goodwill exact on all four companies.

**My view.** Three gaps a reviewer will likely raise:
1. US GAAP does not offer proportionate NCI. A US GAAP view must force fair value.
2. A bargain purchase is refused rather than booked as a gain after reassessment.
3. The record takes consideration as one figure. Contingent and deferred parts, their later remeasurement
   and measurement-period adjustments are handled only by recompute or redate of the whole record.

### 8. Fair-value uplift and its deferred tax — May be wrong

**Question.** The uplift is depreciated straight-line over one `uplift_life_months` per acquisition, from the
acquisition month with that month charged in full; deferred tax at the record's rate unwinds with it. Is this
acceptable?

**Standard.** IFRS 3.18 (assets at fair value), IAS 16.55 (depreciation begins when available for use),
IAS 12.19 and 12.66 (deferred tax on fair-value adjustments), IAS 12.15(a) (none on goodwill).

**Example.** PPE uplift 120, life 60 months, acquired 15 March: 2 a month from March, March in full.
Deferred tax at 25% = 30, unwinding 0.50 a month.

**Evidence.** `t06_regression.json` section 5 (platform engine on round 3 data, 1,545 cells exact).
`t08_flow_scale.json` acquisition_cfa within the rounding bound at every size.

**My view.** Likely wrong for a real acquisition. A purchase price allocation splits the uplift across
inventory (released through cost of sales as the stock is sold, usually within months), land (never
depreciated), buildings, plant and identifiable intangibles (each with its own life). One life per record is
a simplification. The first-month convention is a policy choice. The tax rate should be the enacted rate in
the acquiree's jurisdiction; please confirm.

### 9. Step acquisition — May be wrong

**Question.** On gaining control, the interest held before is re-measured at fair value with the gain in P&L,
the associate's OCI is recycled, and the associate's carrying amount is derecognised at the month before
control. Right sign, right amount, right OCI?

**Standard.** IFRS 3.42 (re-measure, gain or loss to P&L; OCI on the same basis as if the interest were
disposed of), IAS 28.22.

**Example.**

```
 30% associate, carrying amount 300 (includes an FX reserve of 20)
 Buy 50% more for 600, now 80%. Fair value of the 30% = 360
   gain on re-measurement  360 - 300 = 60 to P&L
   FX reserve 20 recycled to P&L
   goodwill = 600 + 360 + NCI - fair value of net assets
```

**Evidence.** `t06_regression.json` B_step_acquisition: 7 lines, no breaks. `t13_records.json`: step gain
exact on all four companies. Design section 12 item 14: a recycled OCI
was dated at the read month instead of the step month (a defect found and fixed on 18 Dec).

**My view.** The engine recycles all of the associate's OCI to P&L. Only recyclable OCI (translation
differences, cash flow hedges) should go to P&L; FVOCI equity reserves and revaluation surplus go to retained
earnings. Today the ledger does not separate the two kinds of OCI.

### 10. Goodwill impairment — Judgement

**Question.** Goodwill is written down against P&L, the NCI bears its share under full goodwill, and there is
no reversal. Is that enough?

**Standard.** IAS 36.124 (no reversal of goodwill impairment); IAS 36 Appendix C, C4 (gross-up of goodwill for
the test when NCI is proportionate); IAS 36.80 (goodwill allocated to cash-generating units).
US GAAP ASC 350-20 (no reversal either).

**Example.** Full goodwill 480, ownership 80/20, impairment 100: parent bears 80, NCI 20. Under proportionate
NCI the platform books 100 against the parent alone.

**Evidence.** `t06_regression.json` A_impairment and B_impairment: 2 lines each, no breaks.
`t13_records.json`: impairment exact on all four companies.

**My view.** No reversal is right. The platform records an impairment amount someone has worked out; it does
not run the test, and goodwill is held per acquired entity, not per cash-generating unit. A group whose CGUs
cut across entities would need goodwill reallocated.

### 11. Ownership change with control kept — Judgement

**Question.** No P&L; the engine derives the entry from the dated ownership links and puts the difference to
`Ownership_Change_Equity`. Correct?

**Standard.** IFRS 10.23 and B96; IAS 21.48C (re-attribute cumulative exchange differences to NCI).
US GAAP ASC 810-10-45-23.

**Example.** Own 80%, net assets 1,000 (NCI 200). Sell 10% for 150. NCI becomes 300. Equity difference
150 - 100 = 50 to Ownership_Change_Equity. Nothing to P&L.

**Evidence.** `t07_v3.json` operator_diff: after a 20% sale, requirement says record_needed
equity_transaction with NCI. `t06_regression.json`: equity_transaction records carry 0 lines and the read
matches round 3.

**My view.** Right in principle. I haven't confirmed that the parent's share of CTA moves to NCI with the 10%.
Please check this in the walkthrough.

### 12. Loss of control — Plain

**Question.** Net assets, NCI and the investor's share of CTA leave through P&L; any interest kept is
re-measured at fair value and equity-accounted after. Is the gain formula right, and is it right that only
the investor's share of CTA recycles?

**Standard.** IFRS 10.25, B97 to B99; IAS 21.48 to 21.48B (NCI's share of CTA is derecognised, not recycled).
US GAAP ASC 810-10-40.

**Example.**

```
 80% subsidiary: net assets 1,000, goodwill 200, NCI 200, CTA 50 credit (parent 40, NCI 10)
 Sell 60% for 900, keep 20% worth 300
   gain = 900 + 300 + 200 - 1,000 - 200 + 40 = 240
```

From the test (devices company, Retail_Brazil disposed 31 May 2026): proceeds 3,075,623.00, Brazil net assets
3,528,123.97, CTA debit 90,744.85, NCI share of CTA 27,223.46; gain 542,414.82 by the engine and by the
IFRS 10 formula, difference 0.

**Evidence.** `t03_disposal.json` check: gain_diff 0, disposals_net_of_cash equal to expected.
`t13_records.json`: engine against formula -2, 0, 0 and 1 cent on the four companies in the file on disk
(the design text quotes 0, -1, 1 and 1 from an earlier run; generated data moves between runs; the formula
rounds twice, the engine once per line).

**My view.** Standard.

### 13. Intercompany eliminations and differences — May be wrong

**Question.** Eliminated at the lowest common parent, P&L by the month the flow happened. Mismatches go to
IC_Diff_PL, IC_Diff_BS and IC_Diff_Dividend, not to either side. Who clears a difference, and by when?

**Standard.** IFRS 10.B86(c). IAS 21.45 (exchange differences on intragroup monetary items stay in
consolidated P&L).

**Example.**

```
 Timing:  A sells 100 to B in March; B books it in April.
          March: A's 100 eliminated, IC_Diff_PL 100. April: B's 100 eliminated, IC_Diff_PL -100.
 FX:      invoice $100. A (EUR) books €90.91 at 1.10; B (GBP) books £78.74 at 1.27.
          Each side is translated at its own month's average rate: $100.30 against $99.90.
          IC_Diff_PL 0.40 though nobody made an error.
```

**Evidence.** `t07_v3.json` ic_elimination_points: 8 pairs, the elimination point agrees with the engine for
every one. `t01_dayone.json` ic_diff: all three difference lines carry amounts. `t13_ic_disputes.json`: pairs
over the threshold raised with an owner, ageing in 30-day buckets.

**My view.** Two questions. First, a published statement cannot carry an IC_Diff line; the platform raises a
dispute but has no rule that clears a small or translation-only difference to P&L or CTA before publication.
Second, the FX case above: should a difference caused only by translation go to IC_Diff_PL at all?

### 14. Dividends — Plain

**Question.** Dividend income from a subsidiary is checked against the direct owner's share of the dividend
declared; any difference goes to IC_Diff_Dividend.

**Example.** An 80% subsidiary pays 100. The parent's income of 80 is eliminated; the NCI's 20 reduces NCI.
If the parent books 85, IC_Diff_Dividend shows 5.

**Evidence.** `t07_v3.json` dividends: income overstated caught, income with no declaration caught.

**My view.** Standard. Known gap: dividends paid up a chain of part-owned companies are not checked
(design section 12, item 2).

### 15. Unrealised profit: latest margin — Judgement

**Question.** The seller's latest margin (share of selling price) applies to all of the buyer's stock from that
seller. A change in margin is charged in the month it changes. Acceptable, or should margin be tracked by
purchase layer (FIFO)?

**Standard.** IFRS 10.B86(c). The margin method itself is practice, not a paragraph.

**Example.** Margin 25%; buyer holds 400 of stock from the seller: 100 held back. In May the margin moves to
30%: all 400 now at 30% = 120, so 20 is charged in May, even though the stock was bought at 25%.

**Evidence.** `t10_unrealised_profit.json`: 6 pairs, 7 month reads, 84 lines, 0 mismatches.

**My view.** Fine when margins are stable. Material where margins move or stock turns slowly.

### 16. Unrealised profit: who bears it — Judgement

**Question.** Upstream (subsidiary sells to parent): the seller's NCI bears its share. Downstream (parent sells
to subsidiary): the parent bears all. Charged where the profit is held back. Is this the policy you want?

**Standard.** IFRS doesn't say explicitly; allocating upstream profit to NCI is common practice. US GAAP
ASC 810-10-45-18 allows either full elimination against the parent or allocation (to confirm).

**Example.** Upstream from an 80% subsidiary, profit held back 100: parent 80, NCI 20. Downstream: parent 100.

**Evidence.** `t10_unrealised_profit.json` june_at_total: NCI_Income -1,378.46, NCI_Equity 2,802.06, exact.

**My view.** A reasonable default; it should be a per-group setting.

### 17. Unrealised profit: what is missing — May be wrong

**Question.** No deferred tax on unrealised profit; stock bought before control is treated as bought from an
outsider; stock with no margin claimed is listed (`urp_no_margin`) and not adjusted; no unrealised profit with
associates. Which of these must be fixed?

**Standard.** IAS 12 (deferred tax on the temporary difference at the buyer's rate). US GAAP ASC 740: no
deferred tax on intra-entity inventory transfers; the seller's tax is deferred (to confirm after ASU 2016-16).
IAS 28.28 (an associate's share of unrealised profit is eliminated).

**Example.** Profit held back 100, buyer's tax rate 20%: IFRS needs a deferred tax asset of 20 and the net
P&L effect is 80. The platform books 100.

**Evidence.** `t10_unrealised_profit.json` urp_no_margin lists the pair H to B.

**My view.** The missing deferred tax is the biggest gap in this area. It needs two treatments, one per GAAP.

### 18. Cash flow — Judgement

**Question.** Indirect method from the flow split; acquisitions and disposals net of cash; FX on cash separate;
each line rounded once. Is the classification of dividends paid to NCI and of interest right, and is a line
differing from a hand figure by a few rounding units acceptable?

**Standard.** IAS 7.18 to 7.20, IAS 7.31 to 7.34 (interest and dividends), IAS 7.39 and 7.42 (control obtained
or lost: investing, net of cash), IAS 7.42A (ownership changes without loss of control: financing). IFRS 18,
effective for periods from 1 January 2027, amends IAS 7 so most companies show interest paid and dividends
paid in financing. US GAAP ASC 230.

**Example.** Pay 1,200 cash for a company holding cash of 300: investing outflow 900. From the test:
acquisitions net of cash -11,816,078.00, equal to expected.

**Evidence.** `t03_acquisition.json` cfa_ok true. `t03_disposal.json` disposals_net_of_cash equal to expected.
`t08_flow_scale.json` size L: acquisition cash flow 3 cents from the expected figure, rounding bound 109 cents;
identity_ok true at every size.

**My view.** Each account's cash flow category is an attribute, so classification can change without code.
The default should follow IFRS 18 from 2027. Please confirm where dividends to NCI and partial sales land.

### 19. Rounding — Plain

**Question.** Exact fractions throughout, rounded half-even once per line at the end; an allocation split by
largest remainder so its lines add to the total. A total is the sum of rounded lines, not a rounded sum.
Acceptable?

**Example.** 100.00 split three ways: 33.33, 33.33, 33.34 (largest remainder), adding to 100.00.

**Evidence.** All tests check rounding_small; `t14_ledger_api.json` allocations: allocation_lines_add_up
true.

**My view.** Standard practice for reporting systems.

### 20. Not modelled — question only

Deferred tax on unrealised profit (item 17), Pillar Two beyond the core computation (item 25) and carve-out
statements. **Question:** which of these do first customers need on day one?

### 21. Entity merge — May be wrong

**Question.** From the merger date the merged entity's balances move into the survivor's currency at one frozen
cross rate; intercompany between the two is extinguished into a merger reserve in equity; the merged
entity's NCI keeps its share through the survivor. Should the reserve go to retained earnings? Is one cross
rate on the date acceptable?

**Standard.** IFRS 3.2(c) puts common-control combinations out of scope; group-level accounting is unchanged.
IAS 21.35 to 21.37 if the merged business's functional currency changes.

**Example.** From the test (platforms company, India merged into Singapore on 1 April 2026, cross rate
0.016149): Merger_Reserve 875.93 in the group, equal to the expected figure.

**Evidence.** `t13_merger.json` june: merger_reserve_exact true, no_ic_diff_between_merged true,
nci_equity_exact true.

**My view.** At group level a merger of two subsidiaries should change nothing except where the lines sit.
Their intercompany was already eliminated, so a non-zero reserve at group level can only come from
differences that sat on IC_Diff before the merger. Moving them into equity may hide errors. A merger reserve
belongs in the survivor's own accounts. Also, if the merged entity had outside holders, they now hold shares in
the survivor, which changes the NCI percentage: an ownership change (item 11), not "keeps its share".

### 22. Proportionate consolidation of joint operations — Judgement

**Question.** A joint operation's lines are taken at the investor's share; intercompany with it is eliminated at
that share; no NCI. Are the arrangements marked this way joint operations under IFRS 11?

**Standard.** IFRS 11.20 to 11.21 (recognise own assets, liabilities, revenue and expenses), IFRS 11.B34
(sales to a joint operation: gains only to the extent of the other parties' interests). US GAAP allows a
proportionate method only in limited industries (ASC 810-10-45-14, to confirm).

**Example.** 40% joint operation with revenue 1,000: 400 recognised. Investor sells 100 to it: 40 eliminated,
60 stays as a sale to the partners. From the test: the partner's 60% of IC revenue left is -372,600.00.

**Evidence.** `t13_proportionate.json` checks: jo_lines_are_40pct, profit_proportional_equals_full,
no_nci_from_joint_operation, all true.

**My view.** Right where the contract gives rights in line with the ownership share. IFRS 11 goes by the
contractual rights to each asset and obligation, which can differ by line.

### 23. Change of functional currency — Judgement

**Question.** Balances before the change are re-expressed at the rate on the change date and CTA stops for
them. Are the change date and rate the right ones?

**Standard.** IAS 21.35 to 21.37 (prospective; cumulative CTA stays in equity until disposal). US GAAP
ASC 830-10-45 treats a change towards the reporting currency and a change away from it differently (to confirm
paragraphs).

**Example.** From the test: a subsidiary changes currency on 1 April. CTA at March 433,614.28 and at June
433,614.28: it stops moving.

**Evidence.** `t13_currency_change.json` june: balances_at_frozen_rate true, cta_stops_at_march true.

**My view.** Right under IFRS. A US GAAP view needs the asymmetric treatment.

### 24. Hyperinflation — May be wrong for US GAAP

**Question.** Non-monetary items restated by the index from their month; gain or loss on the net monetary
position to P&L; everything translated at closing rate. Which accounts are monetary (an attribute on the
default accounts), and is the index right?

**Standard.** IAS 29.11 to 29.28; IAS 21.42 to 21.43 (closing rate; comparatives not restated when presenting in
a stable currency). US GAAP ASC 830-10-45-11: a highly inflationary economy's subsidiary is remeasured as if
its functional currency were the reporting currency; there is no IAS 29 restatement.

**Example.** Land ARS 1,000 bought when the index was 100; index now 250: restated ARS 2,500. Net monetary
assets held while prices rise produce a loss to P&L. From the test: loss on the net monetary position
7,582.90 in the group.

**Evidence.** `t13_hyperinflation.json` june: lines_equal_ias29 true, 16 lines, no_cta true; refused without
the hyperinflation event and without an index.

**My view.** Right under IAS 29 as far as tested. US GAAP is a different method. First application of IAS 29
(the adjustment to opening equity) and deferred tax on the restatement are not covered.

### 25. Pillar Two — May be wrong

**Question.** Per jurisdiction: GloBE income, covered taxes, ETR, substance-based income exclusion (payroll
9.4% and tangible assets 7.4%, the 2026 transition rates), top-up, de minimis; a QDMTT collects locally,
otherwise the parent collects under the IIR. Which simplifications matter?

**Standard.** OECD GloBE Model Rules (Article 5 for ETR and top-up, Article 9 for transition rates) and the
local laws that adopt them. A tax specialist should check them, not me.

**Example.** From the test (platforms company, Singapore):

```
 GloBE income 1,693,779.09   SBIE 227,171.89   ETR 4.81%   top-up rate 15% - 4.81% = 10.19%
 top-up = 10.19% x (1,693,779.09 - 227,171.89) = 149,481.60, collected by the parent under the IIR
 Ireland: top-up 2,786,725.17, collected locally under the QDMTT
```

**Evidence.** `t13_pillar_two.json`: four jurisdictions equal the test's reference; shape checks true.

**My view.** Core only. Not built: GloBE adjustments other than excluded dividends, the deferred tax recast at
15%, UTPR, the transitional CbCR safe harbour, and blending a jurisdiction across ownership changes in the
year. The 2026 OECD side-by-side arrangement for some parent jurisdictions is not reflected either; I'm not
sure of its exact scope, so it's a question for the tax specialist. The de minimis test is stated in euros
in the rules and the platform holds it in the reporting currency.

### 26. Close fence and totals with hidden detail — Plain (a controls question)

**Question.** A close waits for postings already open and refuses postings that arrive during it. A total read
by someone not cleared for its detail is complete, with the hidden part shown at trial balance grain. Is one
lock per scenario and period right for your close, and is showing an entity's salary total at trial balance
grain acceptable where the entity has very few employees?

**Evidence.** `t15_v7_review.json` fence: posting during close refused, close waits for open posting,
nothing in the closed period. totals: grid total complete, hidden rows have no grain, salaries total equal to
every claim.

**My view.** This is a controls and privacy question for a financial controller rather than a technical
accounting one.

---

## Part F. Not in section 13, but worth the reviewer's time

| Topic | What the platform does | Question | Evidence |
|---|---|---|---|
| Corrections to months before control | A correction to a month before an entity was controlled breaks the acquisition record's basis; no rule yet for which consolidated months move | What should happen? | design section 12 item 1; `t07_v3.json` late_correction |
| Several GAAPs from one ledger | Each GAAP view is the ledger plus its own adjustment book; a statutory legal tree beside the management tree | Can adjustment journals carry US GAAP differences in items 7, 17, 23 and 24, or do those need method switches? | `t13_multi_gaap.json` |
| Associates' losses | Equity method on read | Does the investor stop at a nil carrying amount (IAS 28.38 to 28.39)? I have not confirmed the engine does | none |
| IC dispute threshold | Disputes raised above 100.00 in the reporting currency; an agent can't resolve; the owner can't write off their own | Is a fixed threshold right, or should it scale with the pair's volume? | `t13_ic_disputes.json` |
| Transfer pricing check | Cost x share x (1 + markup) against what each recipient was charged | A check only; is that enough for the close? | `t13_transfer_pricing.json` |
| Carve-out statements | Not built | Needed for first customers? | none |

---

## Part G. Evidence index

All files are in `link-model/results/`. The test code is in `link-model/tests/` under the same number.

| Test | Result file | What it shows | Items |
|---|---|---|---|
| t01 | `t01_dayone.json` | Day-one company: all invariants true, IC difference lines posted, cash flow identity holds | 1, 13, 18 |
| t03 | `t03_acquisition.json`, `t03_disposal.json` | Goodwill and cash flow on acquisition; disposal gain equal to the IFRS 10 formula, difference 0 | 7, 12, 18 |
| t06 | `t06_regression.json` | One engine against the round 3 reference: 9,077 cells, 0 different; seven records of five kinds, 1,545 cells exact | 2, 8, 9, 10, 11 |
| t07 | `t07_v3.json` | Records frozen and checked; dividend checks; elimination points; ownership change control | 7, 11, 13, 14 |
| t08 | `t08_flow_scale.json` | Invariants and CTA by flow at 64k, 840k and 3.7M claims; acquisition cash flow within rounding | 1, 3, 8, 18 |
| t09 | `t09_prior_year.json` | Year cut at six points, 0 mismatches; continuity; restatement; lock | 2, 4, 5, 6, 9 |
| t10 | `t10_unrealised_profit.json` | Unrealised profit, 84 lines, 0 mismatches; stock with no margin listed | 3, 15, 16, 17 |
| t13 | `t13_records.json` | Every record kind on four companies; loss-of-control gain within 2 cents of the formula | 7, 9, 10, 12 |
| t13 | `t13_merger.json`, `t13_proportionate.json`, `t13_currency_change.json`, `t13_hyperinflation.json`, `t13_pillar_two.json`, `t13_multi_gaap.json`, `t13_ic_disputes.json`, `t13_transfer_pricing.json` | One file per event or method | 13, 21 to 25, F |
| t14 | `t14_ledger_api.json` | Allocation rounding by largest remainder | 19 |
| t15 | `t15_v7_review.json` | Period fence and hidden-detail totals | 26 |

Note on t07: the result file on disk from 19 December 05:43 shows its as-was check (a cost-centre reporting
view, not consolidation) failing, so the file's overall pass is false. Every consolidation part of t07
(records, dividends, elimination points, operator diff, change control) passes in that file.

---

## Part H. Answer sheet for the reviewer

| # | Item | Agree / disagree / depends | Why, or what you'd change | Standard you'd rely on |
|---|---|---|---|---|
| 1 | Translation rates | | | |
| 2 | Goodwill and uplift as subsidiary's assets | | | |
| 3 | CTA and NCI share | | | |
| 4 | Year-end close on read | | | |
| 5 | Opening balances | | | |
| 6 | Restating a closed year | | | |
| 7 | Acquisition | | | |
| 8 | Fair-value uplift | | | |
| 9 | Step acquisition | | | |
| 10 | Goodwill impairment | | | |
| 11 | Ownership change, control kept | | | |
| 12 | Loss of control | | | |
| 13 | Intercompany | | | |
| 14 | Dividends | | | |
| 15 | Unrealised profit, latest margin | | | |
| 16 | Unrealised profit, who bears it | | | |
| 17 | Unrealised profit, what is missing | | | |
| 18 | Cash flow | | | |
| 19 | Rounding | | | |
| 20 | Not modelled | | | |
| 21 | Entity merge | | | |
| 22 | Proportionate consolidation | | | |
| 23 | Functional currency change | | | |
| 24 | Hyperinflation | | | |
| 25 | Pillar Two | | | |
| 26 | Close fence and hidden totals | | | |
| F | Part F topics | | | |
