# Universal Ledger UI: independent UX/UI review

Reviewer: outside senior product designer (enterprise planning and close tools). Date: 20 Dec 2026.
Scope: the 15 boards of the "Platform UI/UX design" canvas, the generator that builds them, the section 19 build
instruction, and schema v3 as the back end the screens must sit on.

---

## 1. Summary

**Overall rating: 4.5 / 10** as a product UI for finance people who will live in it all day. As a visual concept and
a statement of intent it is a 7.

Why. The craft underneath is better than most early EPM prototypes I see: one shell built from one generator, a
small and coherent token set, semantic HTML (real tables with captions, `scope`, `aria-current`, `aria-pressed`),
tabular figures in Geist Mono, a genuinely strong provenance idea (every number opens to claims, request, staging,
file), honest "missing is blank, not zero" handling, and separation of duties written into the copy. But the
product's core loop is not designed yet. The planning grid is a click-a-cell, type-in-a-side-panel, press-Apply demo
with no keyboard model, no paste, no range selection and eight to ten visible rows on a laptop. There is no way on any
screen to change scenario, period, entity or version, because the context bar was removed and nothing replaced it.
There is no search anywhere. The editorial "paper and ink" style, which works for Home, is applied unchanged to every
work surface, so a grid sits under a 76 px headline, a band of 52 px KPIs, a dot-grid page and a graph-paper sheet.
And a schema check the spec presents as passed hides the biggest gap: the gateway role can only call 17 `ledger.*`
functions, and almost every non-grid screen needs `ul.*` functions the UI is not allowed to call.

The 3 changes that would move the rating most:

1. **Rebuild the planning grid as an instrument** (APG grid pattern, Excel keyboard parity, in-cell edit, range select
   and paste, 28 px rows, header and first column frozen to the viewport, server paging, provisional totals flagged
   as provisional). This is the screen people judge the product on. Alone: +1.5.
2. **Put a compact point-of-view bar back into the app shell** (Scenario, Version or As-of, Period, Entity, plus a
   saved-view menu), with global search / command palette (Ctrl+K). This fixes IA, the 19.13 "as-of on every number"
   rule and phone navigation in one move. +1.
3. **Split the style into two registers**: keep the editorial voice for Home, Publish and AI explainers; give every
   work surface (grid, inbox, close, consolidation, structure, studio, data in, admin) a quiet, dense "instrument"
   register: 20 to 24 px titles, no dot grid or graph paper behind numbers, no hand-drawn marks on figures, red
   reserved for "needs action / unfavourable" only. +1.

Fix the gateway surface (section 8) in parallel or none of the non-grid screens can be built as drawn.

---

## 2. How this was reviewed

- **From source, not rendered pixels.** No browser was available. I read the HTML, CSS and component JS of all 15
  `*.dc.html` boards, the shared shell in `ui/gen.py` and `ui/src/pages.json`, and reconstructed layout, type sizes,
  spacing, states and the phone layout from the CSS and media queries (`@media (max-width:860px)`).
- **Measured, not eyeballed:** colour contrast was computed from the token hex values with the WCAG formula.
  Vertical space budgets (how many grid rows fit on a laptop) are arithmetic from the declared paddings and sizes; real
  rendering (font metrics, browser chrome) will shift them by perhaps 10 to 15 percent.
- **Could not judge:** actual rendering of Geist at these sizes, anti-aliasing of the dot grid and graph paper behind
  numbers, hover/transition feel, real scroll performance, how the `x-dc` runtime renders `sc-for` / `sc-if`, and
  whether the canvas runtime adds its own focus or keyboard behaviour. I state where a finding depends on this.
- **Schema:** I did not read schema v3 whole. I used the contents table in `schema-v3.md` and grepped
  `schema-v3.sql` for every table, view and function named below. Every name in section 8 was verified by grep
  unless marked "unverified".
- **Client feedback** in `conversation.md` was read for the founder's own UI comments and weighed, not obeyed.

---

## 3. What works (keep these)

1. **One shell from one generator.** `gen.py` builds the rail, phone top bar, tab bar, banner and tokens for every
   screen. Consistency problems are cheap to fix here. Keep the approach; extend it to components (grid, table,
   drawer, toolbar), not just chrome.
2. **The provenance model.** Explain (`Variance.dc.html`) shows Cell -> Claims -> Request -> Staging -> Source file,
   with a "Detail you're not cleared for" row that still adds up to the cell. This is a real differentiator against
   Anaplan/Pigment, where lineage is weak. It maps to real functions (`ledger.explain_cell`, `ul.claim_lineage`,
   `staging_line`).
3. **Missing is blank, not zero**, shown well on Consolidation (Japan KK "No rate", "Waiting", and a sentence saying
   why it is blank). Keep this pattern everywhere.
4. **Separation of duties in the copy.** Inbox: "You submitted this unit, so you can't approve it yourself. The
   Finance director reviews it." Structure: "You drafted this, so the Finance director approves it." This is exactly
   how SoD should feel: say who it waits for, not a greyed button.
5. **Stale-preview gating on change sets.** Structure shows "Preview out of date", disables Submit, and shows the old
   vs new fingerprint. Correct and rare.
6. **AI proposal card** (Inbox, proposal `p1`): lines it would book, author, model version, prompt and context
   hashes, materiality, cited sources linking to Explain, and checks "when proposed vs now". This is the right
   anatomy. Agent accuracy beside the inbox is right too.
7. **Reports** (`Reports.dc.html`): AC / BU / FC notation, Δ and Δ%, favourable/unfavourable drawn as solid vs
   hatched (not colour only), balance sheet drawn "no direction", blank % on a zero baseline. The sample data
   reconciles (closing cash 12,320 equals the balance sheet cash for both AC and BU). Good.
8. **Tokens pass AA.** Computed: ink on paper 16.6:1, ink-2 8.6:1, mute 5.2:1 (4.8:1 on paper-2), red 5.2:1, white
   on red 5.8:1, green 6.2:1. The design system board states contrast per token. Keep.
9. **Geist + Geist Mono with tabular numbers.** A good, modern, legible pairing for finance. Keep the families; change
   the sizes and where mono is used (see 4.4).
10. **Touch targets.** Most controls are 44 px minimum. Good on phone; too generous on desktop work surfaces (see 4.4).

---

## 4. Top problems, ranked by impact

### 4.1 The planning grid is a demo, not a grid (impact: critical)

**Where:** `Grid.dc.html` (03 Planning, Opex plan); `ui/src/grid.js`, `grid.css`.

**What is wrong:**
- Every cell is a `<button class="cb">`. There is no `role="grid"`, no roving tabindex, no arrow-key handler, no
  `onKeyDown` anywhere in the canvas (verified by grep: zero `tabindex`, zero key handlers, zero `role="grid"`). At 9
  rows x 10 columns that is 90 Tab stops; at a 1,000-row server page it is 10,000.
- Editing happens only in the side panel: select cell -> type in `#amt` -> press Apply. No type-to-edit, no F2, no
  Enter/Tab to commit and move, no Escape to cancel, no Ctrl+Z (Undo is a button only), no copy, no paste of a range
  from Excel, no fill, no multi-cell selection, no spread from a parent (the schema has `ledger.spread_to_children`;
  the UI ignores it). Section 19.11 asks for "keyboard parity with Excel (F2, Ctrl+arrows, fill, range paste)". None
  of it exists.
- Density: rows are 44 px (`.g tbody td{height:44px}`), header 52 px, body text 14 to 14.5 px. Above the grid sit the
  crumb, a 76 px H1 (`.h1 clamp(38px,5.4vw,76px)`), a KPI band with 52 px numbers, and a toolbar with legend. On a
  1440 x 900 laptop the first data row starts roughly 400 px down; about 8 to 10 rows are visible. Pigment and Anaplan
  show 25 to 35 rows in the same space. A planner tabbing through 600 cost-centre lines will hate this inside a day.
- Frozen headers are frozen only inside a 620 px inner scroll box (`.gwrap max-height:620px`). On phone the media
  query sets `.gwrap{max-height:none !important}`, so the inner box no longer scrolls vertically and the sticky
  month headers scroll away with the page.
- Number formatting is hard-coded (`toLocaleString('en-US')`, `Math.round`). No scale (units vs thousands), no
  decimals setting, no negative style (minus vs parentheses), no currency per entity beyond "USD" in the crumb.
- The client computes totals, H1 and variance (`val()` sums children; `v = b - val(id,6)`). Section 19.0 says the UI
  never computes a number of record. Showing a provisional recalculation of dirty cells is fine and expected, but it
  must be labelled provisional until the receipt and re-read. It isn't.
- Variance column is "budget minus forecast" with a hard-coded "Under is +" subhead, and Var % shows `0.0%` when the
  budget is zero (`pct = b ? ... : 0`). Section 19.3.5 says favourable comes from `benefit_sign` and a zero baseline
  shows blank. Reports uses the opposite convention (actual minus baseline). Two conventions in one product.
- Cell state: of the 12 sources and 11 flags in the design system, the grid draws 3 glyphs (F, ↳, •) at 10 px and
  75 % opacity, all `aria-hidden`. The cell's `aria-label` is "Salaries, Mar, 100,800": a screen reader never hears
  "locked", "from Workforce" or "unsubmitted".
- Header actions are confused: "Send for review" is a plain link to the Inbox, "Submit N changes" is the real write,
  and "Up to date" in green sits next to them. Which one ends my work?
- No scenario, version, period or entity selector on the page. The crumb is static text.

**Why it matters:** the grid is where 70 percent of planning hours go. Buyers evaluate EPM tools by sitting a
planner in the grid for ten minutes. Today that test fails in the first minute.

**Fix:** see wireframe 6.2. Concretely: WAI-ARIA APG data grid (one tab stop, arrow keys, Home/End,
Ctrl+arrows, Shift+arrows to extend, Ctrl+Space / Shift+Space for column/row); type-to-edit and F2; Enter commits
and moves down, Tab moves right; Ctrl+C / Ctrl+V of TSV ranges with a paste preview that names cells the write path
will refuse (pre-checked against `ledger.valid_members` and locks); Ctrl+Z / Ctrl+Y over the local buffer; parent
cell edit opens a "Spread" popover backed by `ledger.spread_to_children` and `spread_profile`; 28 px rows by default
with a Comfortable (36 px) option; sticky header and first column relative to the viewport, not an inner box; virtual
rows over `ledger.pivot` pages; formatting settings (scale, decimals, negatives) per user and per grid definition;
variance columns read from the `variance` object that `ledger.pivot` already returns; dirty totals shown in italics
with a "provisional" tooltip until the re-read.

### 4.2 No global context and no search: the IA has no spine (impact: critical)

**Where:** shell (`gen.py` `ctx()` returns empty because every page has `ctx.hide: true`), every screen.

**What is wrong:**
- The founder asked on 19 Dec 19:06 that the context strip "should not be here as heading", then on 20 Dec said
  "Remove it everywhere". The objection was to a heading-sized strip. The fix removed the controls themselves. Now no
  screen lets the user change Scenario, Version, Period, Entity or Currency. In EPM this is the primary control:
  Oracle has the POV bar, Anaplan page selectors, Pigment page filters, OneStream the POV pane. Without it every
  screen is a single fixed slice.
- Section 19.13 "never show a number without its as-of context" is now unmet. 19.1 says context rests on "each
  screen's own title line", but the Grid crumb is "03 Planning · Operating expenses · Platform Engineering · US
  Parent Inc · USD": no scenario, no period, no as-of. Scenario is only implied by column subheads.
- As-of is a binary checkbox (`#past-view`) that flips between "Live" and one hard-coded point (2 Apr 09:14). The
  spec wants commit / sealed_tx / publication vN. Users will need "Budget v3 as approved" far more than "commit
  48,190".
- No search, no command palette, no recent items. The phone "Search and inbox" icon links to the Inbox. With 412
  accounts, 640 positions, 50 cost centres and dozens of definitions, users navigate by search.
- The collapsed rail shows only numbers 00 to 11. Numbers are not recognisable at a glance; nobody remembers that
  "09" is Studio. The rail opens on hover with no intent delay, so moving the mouse to the left edge (to reach a
  first column, a scrollbar, or the browser back gesture) pops a 272 px flyout over the work.
- Numbering collides with counts: the Inbox count is "06" and Publish is item "06". On the phone tab bar the Inbox
  tab shows "06" in the slot where every other tab shows its section number.
- The menu mixes two models. "Work" is by job (Inbox, Close) and by object (Applications, Reports); "Build" is by
  system part (Structure, Studio, Data in, Admin). Planning's sub-items Workforce, Revenue, Capital spending and Cash
  flow all link to `Apps.dc.html`; four of five planning areas are dead ends.

**Why it matters:** a controller doing a close moves between entity, period and scenario dozens of times an hour. If
every move is "go back to a list and pick another card", the product is slower than Excel, which is the incumbent.

**Fix:** wireframe 6.1. A 48 px top bar with: product mark, global search (Ctrl+K: members, accounts, grids,
reports, work items, commands), the POV bar (chips, each a dropdown, values persisted in the URL), the as-of control
showing "Live · tx 48,217" always (one click to pick a publication, sealed point or commit; read-only banner when not
live), notifications, user. Keep the left rail, but with icons plus labels, collapsed to icons only (not numbers),
and open on click or pin, not hover. Drop the 00-11 numbering from navigation entirely; numbers are fine as section
markers inside a long document, not as menu labels.

### 4.3 The gateway cannot serve most screens (impact: critical, but it is a back-end gap the UI exposed)

**Where:** section 19.0 vs `30-roles.sql` part of `schema-v3.sql`.

`ledger_login` (and so `ledger_gateway`) can execute only functions in schema `ledger`; it has no rights on `ul` or
`ul_cache` (grants verified at the end of `schema-v3.sql`). Schema `ledger` has 17 functions: `assume`, `submit`,
`review`, `grid`, `pivot`, `rolling`, `spread`, `spread_to_children`, `allocate`, `variance`, `account_variance`,
`explain_cell`, `valid_members`, `submit_form`, `submit_cells`, `cell_values`, `changes`.

Inbox, Close, Consolidation checks, Structure change sets, Studio activation, Data in, Publish/Certify and Admin all
need `ul.*` functions or tables: `ul.close_status`, `ul.consolidation_requirements`, `ul.currency_close_check`,
`ul.dividend_breaks`, `ul.record_breaks`, `ul.ic_dispute_ageing`, `v_agent_accuracy`, `work_item`/`event`,
`ul.cs_submit`/`ul.cs_approve`/`ul.cs_apply`, `ul.cs_fingerprint`, `ul.missing_links`, `staging_*`, `ul.stage_post`,
`ul.certify`, `ul.roll_forecast`, `ul.go_live_checks`, `ul.audit_ok`, and more. Section 19.14 lists these as "yes, in
schema v3". They exist; the UI is forbidden to reach them. Section 8 tabulates this.

**Why it matters for design:** until a gateway surface exists, the Inbox cannot list work items, no workflow button
on Close, Structure, Studio, Publish or Data in can be wired, and Approve/Reject is possible only for proposals (via
`ledger.submit` op `approve`/`reject`). The design is ahead of the API in a way the spec's own check does not show.

**Fix:** define a `ledger.*` workflow surface (sketch in section 8.3) and rewrite 19.14 to check "reachable through
the gateway", not "exists".

### 4.4 The editorial style is wrong for work surfaces (impact: high)

**Where:** shared CSS in `gen.py`; every screen.

I understand why the founder liked the keithmancuso.com direction after three rounds of generic dashboards: it has a
point of view, and "paper, ink and one red" is a memorable brand. On Home it works. On a grid used 8 hours a day it
fights the user:

- **Scale.** `.h1` is up to 76 px on every work screen ("Operating expenses.", "Inbox.", "Studio.", "Admin."), KPIs
  up to 52 px, section headings 34 px with editorial full stops ("Checks.", "By entity.", "Needs you."). The founder
  already said of the Home hero: "It should've condensed it's taking too much real estate". The same is true of every
  other page and was not carried over.
- **Texture behind numbers.** `.pg` has a 22 px dot grid; `.sheet` and `.card` add an 18 px graph-paper grid. The
  grid table sits on `.sheet` with transparent cells, so an 18 px lattice runs behind 44 px rows, out of phase. That is
  visual noise exactly where the eye needs to read digits. Graph paper behind a table of numbers is a pun, not a help.
- **Hand-drawn marks on figures.** A red scribbled circle around "−1.9%" on Home and around the variance % on the
  grid KPI band; a red strike-through through the budget figure on Home. Strike-through in finance means "void /
  superseded". A budget is neither. A circle drawn by the system on a number reads as a reviewer's annotation, which
  the product also has (comments, findings). Save drawn marks for marketing.
- **Mono for labels.** 10 to 11 px uppercase Geist Mono with 0.1 to 0.12 em tracking is used for labels, captions,
  tags, crumbs and table headers. Uppercase mono at 10 px is slow to read and all labels look alike. In the Structure
  lifecycle it drops to 9.5 px.
- **One red for everything.** `--red` means: brand accent, primary button, current nav item, "needs you", "over
  budget / unfavourable", "late", "unsubmitted edit" (grid dirty cells are `#F8E4D8` with red text), comment corner,
  "In progress" and "Not started" close tasks (`tag bad`), stale drafts, breaks, failing checks. When everything
  important is red, nothing is. Worse, a user's own pending edit looks like an error.
- **Low information density** across tables: `.t` rows 44 px, 14 px text, generous `.sec` padding (48 px). Close
  tasks show 7 of 44 tasks on a full page.

**Why it matters:** heavy users optimise for scan speed and stability. Decoration that is charming on first view
becomes friction by the hundredth.

**Fix:** two registers from one token set.

```
                    EDITORIAL register              INSTRUMENT register
Used on             Home, Publish pack cover,       Grid, Inbox, Close, Consolidation,
                    AI explainer, empty states,     Reports body, Structure, Studio,
                    marketing                       Data in, Admin, Explain drawer
Page ground         paper + dot grid                paper, no texture
Panels              graph-paper card                flat sheet, 1px rule
Title               46-76 px                        20-24 px, one line, no full stop
Section heads       34 px, "§ 01"                   13-14 px semibold, sentence case
Labels              mono uppercase 11 px            Geist 12 px sentence case, mute
Numbers             Geist Mono                      Geist Mono 13 px tabular
Row height          58 px rows                      28 px default, 36 px comfortable
Red                 accent + needs-you              unfavourable / error / needs-action only
Primary button      red + 4px ink offset shadow     ink fill, no offset shadow
Drawn marks         allowed                         never on figures
Your pending edit   n/a                             blue-ish or ink tint + dot, NOT red
```

Add a fourth semantic hue for "your pending change" (a muted blue or ink tint) and for "info/selection"; keep green
for favourable/passed and red for unfavourable/failed/needs action. Keep the paper ground and Geist; they are the
brand.

### 4.5 Workflows stop at the screen edge (impact: high)

The screens show state well and let users do very little. By workflow:

| Workflow | What the screens let you do | What is missing |
|---|---|---|
| Plan submit | Edit in side panel, Apply, Submit N changes, Undo | Submission comment, pre-submit validation list, lock-mid-edit warning (19.4), conflict "N commits since your read" via `ledger.changes`, refusal mapped to cells ("line n" in 19.4), idempotent retry state, "Send for review" as a real action (planning unit status needs `event`), local draft recovery after a crash |
| Approve / reject | Proposal: Approve, Modify, Reject with a reason code select | Approve with a failing "Now" check is one click; the override is only mentioned in a sentence. Needs an explicit "Approve anyway" with reason and comment. No free-text comment on reject. Modify only stamps a decision; there is no line editor or diff (19.8 wants diff + reason_code). Reviewer's side of a planning unit is not drawn at all (only the preparer's "waiting" view). No bulk approve, delegate, reassign or snooze |
| Close tasks | Read a table of 7 critical-path tasks, switch tabs | Mark started / done / reopen (`close_task_event` supports `started`,`done`,`reopened` with `note`), evidence attachments, preparer and reviewer sign-off, filter by entity/owner, all 44 tasks, overdue view, calendar |
| Consolidation | Read entity table and three check cards | Refresh/run, account x entity matrix, drill into eliminations and CTA, journals list, approve/lock, take snapshot, per-entity status. "Read 3.4 s" with no loading design |
| Journals | Nothing | Topside / manual journal entry and approval has no screen at all, though `journal` exists and the Close and Consolidation pages refer to journals |
| Publish / certify | Read version cards, export runs, certificate hash | Build snapshot, approve publication, export, certify, restate. Who may certify (SoD). Diff v2 vs v3 |
| Change sets | Stage view, preview tabs, stale gating, Submit | Hierarchy browser/editor (the dimension list links to `#`), approver view, Apply step, before/after tree |
| Studio | Read definitions, Activate a draft | Editor, test against sample data, diff vs active version, who may activate (SoD), impact confirmation before activation |
| Data in | Read batches, steps, two unmapped rows | Upload, mapping rules (not one-off picks), re-run, download rejects, history and filters |
| Admin | Read 5 access rows, promotion state, health | Search people, "view as" / effective access, grant/revoke via change set, approve promotion with diff, audit log viewer |

**Fix:** for each workflow draw the action, the confirmation, the success state, the refusal state and the
"waiting on someone else" state. Start with Plan submit, Proposal approve, Close task done, Journal entry.

### 4.6 Content contradictions undermine trust (impact: high, cheap to fix)

Finance users read numbers. Each of these will be noticed in a demo and will cost credibility:

1. Explain: "Customer visits moved from June to April" is attributed −3,100 of an **H1** variance. A move within
   the half year nets to zero for H1. And the `[T]` chip sits after "which the workforce plan already carries" but
   row T is "Rate per trip above budget". The narrative a `narrative_check` should refuse is on the showcase screen.
2. Consolidation: Japan KK "Revenue, local" is blank, but local revenue does not depend on the FX rate; only the
   translated column should be blank. "Balances 0.00" is green while one entity is missing. "Net income 2.17m" for
   March sits beside a Q1 net profit of 14.89m on Reports (an average of about 5m a month).
3. Counts: Home says "Six things need you" and lists 6; the rail says 06; the Inbox lists 7; AI says "3 proposals in
   your Inbox" and the Inbox has 1 proposal.
4. Inbox says "nearest due first" but lists Wed 7 Apr before "Tomorrow 09:00" and "Today 17:00".
5. Home close card puts FX on day 4; the Close page puts "Intercompany, FX rates" on day 3.
6. Home: "−1.9%" labelled "over budget" with the budget struck through. Either show +1.9% over or a signed
   favourable variance; never strike the budget.
7. Applications: "one claim store, seven models", six model cards.
8. Publish: the Q1 pack page shows v2's snapshot-to-certificate flow, with "Certified" styled as the current step
   (`st now`) though it is complete; v3 is "Building".
9. Design system "Rules every screen keeps: Every screen shows application, model, scenario, period, as-of..." while
   no screen does.
10. Close: "In progress" and "Not started" both use the failure tag (`tag bad`).

**Fix:** one fixture dataset (JSON) feeding every board through the generator, so counts and figures cannot drift.

### 4.7 Phone (impact: medium-high)

- Navigation: the rail is hidden and the tab bar has Home, Inbox, Plan, Close, Reports. Applications, Publish, AI,
  Structure, Studio, Data in and Admin are unreachable except by in-page links. There is no "More".
- The search icon opens the Inbox.
- Master-detail screens (Inbox, Studio, Grid, AI agents) collapse to one column with the detail **below** the whole
  list (`.cols{grid-template-columns:1fr !important}`). Tap an item, nothing visible happens; the detail is a long
  scroll away.
- Grid on phone: a 1,180 px table in a horizontal scroller, headers not sticky to the viewport (4.1), the cell panel
  below the grid.
- The read-only banner and clock in the top bar are done well (`.ro` sticky at `top:56px`).

**Fix:** decide what the phone is for. In this category it is review, approve, comment, and look up a number, not
bulk entry. Phone patterns: list -> full-screen detail with back; bottom sheet for cell detail; grid as "one row,
months as a vertical list" with edit per value; tab bar Home, Inbox, Search, Reports, More. See 6.3 for the Inbox.

### 4.8 Accessibility (impact: medium-high; legal exposure for enterprise buyers)

Measured against WCAG 2.2 AA and the APG grid pattern the spec itself sets (19.11):

| Area | Finding | Where | Fix |
|---|---|---|---|
| Grid pattern | No `role="grid"`, no roving tabindex, no arrow keys; every cell a button | `Grid.dc.html` | APG data grid, one tab stop |
| State not announced | Glyphs and comment corners `aria-hidden`; `aria-label` has label, month, value only | `grid.js` `aria:` | Include source and flags: "Salaries, March, 100,800, from Workforce plan, read-only" |
| Tabs | `role="tab"` with `aria-pressed` and no `aria-controls`, no arrow keys | `MasterData.dc.html` preview tabs | Proper tablist or plain segmented buttons, not both |
| Small text | 10 to 10.5 px labels and glyphs everywhere; 9.5 px in Structure lifecycle; glyphs at 75 % opacity | shared `.lab`, `.cell .gl`, grid glyph span | 12 px minimum for meaningful text; glyphs 11 px full opacity |
| Colour-only | Due dates turn red when hot with no word; Inbox kind dots carry colour but text label sits beside (ok) | Home `.hrow .due`, Inbox | Add "Overdue" / "Due today" word or icon |
| Semantic colour collision | Pending edit shares red with errors and unfavourable | Grid dirty cells | Separate hue + dot glyph |
| Focus | Custom `:focus-visible` only on `.cb`, `.rowbtn`, `.mcard`, pin; others rely on UA default | shared CSS | One visible focus ring token on every interactive element |
| Hover-only flyout | Rail opens on hover; focus-within also opens it (good), but no delay and covers content | `.railw:hover` | Click/pin to open; hover only shows tooltip labels |
| Disabled text | `#9C9384` on paper 2.7:1 (disabled is exempt, but disabled Undo is near invisible) | `.txt:disabled` | 3:1 minimum for disabled affordances anyway |
| Read-only mode | Hides by class: `.btn` and `[data-write]` disappear | `gen.py` `.pg:has(.past:checked)` | See 4.9 |
| Live regions | Only 3 `aria-live` regions in the whole canvas; submit receipts, refusals and Apply results are not announced | Grid status text | `role="status"` on save state and receipts |
| Motion | Hover transforms with no `prefers-reduced-motion` | `.btn:hover`, `.ar` | Respect reduced motion |

Contrast of the tokens is fine (section 3, item 8). The problems are structure, size and semantics, not palette.

### 4.9 Read-only mode is enforced by CSS class, and it both over- and under-hides (impact: medium)

`gen.py` hides `.btn` and `[data-write]` when `#past-view` is checked. Results, verified in the files:

- **Navigation wrongly hidden** because it is styled `.btn`: Inbox "Open consolidation →", "Open close tasks →",
  AI "3 proposals in your Inbox", Applications "Review the pack in AI".
- **Writes left visible** because they lack the attribute: AI "Reject with reason" (`btn2`), Data in mapping
  buttons "Travel_Expense" / "Choose" (`txt`), Grid "Add comment", Grid "Send for review", Structure "Preview again".

**Fix:** drive visibility from capability, not class. Each action declares `requires: write | approve | navigate`;
the shell's as-of state and the user's rights decide. Prefer showing writes disabled with the reason "Read-only:
viewing 2 Apr 09:14. Back to live" over making them vanish, because a vanished button looks like a missing feature.

### 4.10 Cell-state taxonomy is complete for engineers, heavy for users (impact: medium)

Twelve sources (fact, reported, reconciling, topside, input, spread, driver, override, bridge, calculated, received,
missing) and eleven flags, each with its own glyph or hatch (`Main.dc.html` sections 3 and 4). That is 23 things a
planner must learn to read a cell. In the grid only three are drawn. Users act on three questions: can I type here,
is this mine and unsaved, is there something to look at. Everything else belongs in the inspector.

**Fix:** three visual tiers plus four overlays.

```
TIER (fill + cursor)          OVERLAY (corner marks, max 2 visible)
editable    white cell        • pending (your unsubmitted edit)
derived     paper cell        ▲ comment (filled live / outline stale)
locked      hatched cell      ◆ finding or proposal
                              ⚑ invalid / refused
Source (12 kinds) -> shown in the inspector drawer and in the aria label, not as a glyph in every cell.
```

### 4.11 Empty, loading and error states do not exist (impact: medium)

None is drawn. Specifically missing: grid "Calculating" (19.3.1), the consolidated read taking 3.4 s (shown on the
page) against a 1 s cold budget (19.10), submit refused with "line n" mapped to a cell (19.4), network retry with the
same request id, lock arriving mid-edit, empty Inbox, no permission for a screen, stale comment, cache miss on a
calculated grid, export reconcile failure, failed load. The one good inline state is Japan "No rate".

**Fix:** a state matrix per component (grid, table, card, drawer) in the design system board: empty, loading
(skeleton rows with real column widths), partial (some entities missing, banner), stale (newer commits: "27 commits
since your view · Refresh"), error (verbatim database message + fix path), refused, read-only.

### 4.12 Schema and decision jargon leaks into the UI (impact: medium)

Captions name database objects and decision numbers: "from close_status", "consolidation_requirements",
"currency_close_check", "dividend_breaks and record_breaks", "Readiness · from missing_links", "Impact ·
v_member_impact and definition_ref", "Each holds only what it declares · decision 75", reason codes like
`checks_overridden`. Controllers do not care which view fed a table, and decision numbers are meaningless to them.

**Fix:** plain-language captions; put object names in an "About this data" disclosure or a developer mode.

---

## 5. Per-screen notes

| Screen | Rating | Keep | Fix |
|---|---|---|---|
| 00 Home | 6 | Navigation-first, "Needs you" list with filters, three status cards with a clear "Open", footer stating the commit | Strike-through on budget and scribbled circle; "−1.9% over budget" sign; counts consistent with Inbox; card for every role (a preparer's Home differs from a controller's); add Continue / recent items and search; H1 can stay editorial here |
| 01 Inbox | 5.5 | Typed work items, proposal card anatomy, checks proposed vs now, SoD message on own submission, agent accuracy, IC ageing | Approve with failing check needs explicit override + comment; Modify needs a line editor and diff; reviewer view of planning unit; bulk actions; sort really by due; due dates need a schema field (section 8); phone master-detail |
| 02 Applications | 4.5 | Text model-flow diagram, contract reconciliation per contract ("adds up to the source, to the dollar") | This is an architecture explainer, not a work surface. Move contracts to Build; turn Applications into an app switcher and model launcher. Six vs seven models. Model cards all link to the Opex grid |
| 03 Planning Opex grid | 3.5 | Frozen first column, tabular mono figures, actual months hatched, cell inspector with rule and drivers ("Headcount × average salary"), unsaved count in the submit button | Everything in 4.1. Plus: other planning areas (Workforce, Revenue, Capex, Cash) are not drawn |
| 03 Explain | 6 | Lineage steps, hidden-detail row that adds up, file rows with hash, citations that highlight attribution rows | Make it a drawer over the grid, not a page (keeps context, meets "2 clicks"); fix the H1 timing attribution and [T] citation; make the path chip a real graph route |
| 04 Close tasks | 4.5 | Five-day strip, critical path first, "waits for" column, requirements and currency tabs | Task actions, all 44 tasks, entity filter, preparer/reviewer, evidence, status colours ("In progress" is not a failure), Home/Close day mismatch |
| 04 Consolidation | 4 | Entity table with translation and eliminations, blank-not-zero for Japan with explanation, CTA reconciliation card | No drill, no account dimension, no actions; partial-group KPIs must carry a "partial: 4 of 5 entities" banner; "Balances 0.00" green while incomplete; Japan local revenue should show |
| 05 Reports | 6 | IBCS AC/BU/FC, favourable vs unfavourable without colour only, BS "no direction", zero baseline blank, data reconciles | Show liabilities and equity with display sign flipped (credit-normal lines as positive), drill to entity/account, period selector, export; mark "excl. Japan" on affected rows, not only in the caption |
| 06 Publish | 4.5 | Version chain (superseded, restates), export runs matched to snapshot, recomputable certificate | Show v3's own lifecycle; actions (build, approve, export, certify, restate) with SoD; "Total 0.00" is a weak control total (use absolute sum or hash); step styled current when done |
| 07 AI | 5 | Honest "no language model connected yet", path AI output takes, refused explanations with reasons, drafted journals marked stale | Lede and H1 are a manifesto; the screen should be the agents' work queue and settings. Goal seek is not in the SQL API (only `ulp/rules.py goal_seek`) |
| 08 Structure | 5 | Stage -> preview -> submit -> approve -> apply, effect-gated preview tabs, stale fingerprint, readiness from missing links | No hierarchy browser or tree editor, dimension list links to `#`, approver and apply views, before/after tree diff |
| 09 Studio | 4.5 | Versioned definitions, compile message with line and column, impact before activation | Read-only `<pre>`; needs an editor with syntax help, test run, diff vs active, SoD on Activate, confirmation |
| 10 Data in | 5.5 | Step-by-step control totals, unmapped rows with source names (including Japanese), reconcile card | Upload, mapping rules, batch filters/history, reject download, use names not codes ("Travel_Expense") in pickers |
| 11 Admin | 3.5 | "Security is a graph" framing, promotion dev/test/prod, audit chain health | People named by role not name; no search, no effective-access view, no actions, no audit log |
| Design system | 6.5 | Token table with contrast, source/flag catalogue, rules | States missing (empty, loading, error, focus, disabled, density); context rule contradicts the shipped screens; add component specs (grid, drawer, POV bar) |

---

## 6. Concrete redesign sketches

All sketches are desktop at 1440 px unless stated. Text only.

### 6.1 App shell: navigation + global context

```
+--------------------------------------------------------------------------------------------------------------+
| [UL]  Meridian EPM v  |  Search accounts, grids, people, actions...  Ctrl K  |   (!) 3   ?   PT v              |  48px
+------+-------------------------------------------------------------------------------------------------------+
| [=]  | Scenario: Forecast 3+9 v | Compare: Budget FY27 v | Period: Jan-Jun 2027 v | Entity: US Parent Inc v |   |
|      | Cost centre: Platform Eng v | USD, thousands v ||  As of: Live · tx 48,217 v  · 4 new commits Refresh  |  40px POV bar
| [H]  +-------------------------------------------------------------------------------------------------------+
| Home | Planning / Operating expenses                       [Saved view: My cost centres v]  [Share link]        |  page header 44px
| [I]  |                                                                                                       |
| Inbox|  (screen content)                                                                                     |
| 6    |                                                                                                       |
| [P]  |                                                                                                       |
| Plan |                                                                                                       |
| [C]  |                                                                                                       |
| Close|                                                                                                       |
| [R]  |                                                                                                       |
| Rpts |                                                                                                       |
| [U]  |                                                                                                       |
| Publ.|                                                                                                       |
| ---- |                                                                                                       |
| [A]  |                                                                                                       |
| AI   |                                                                                                       |
| ---- |                                                                                                       |
| Build|  (Structure, Studio, Data in, Admin under one "Build" group, collapsible)                             |
+------+-------------------------------------------------------------------------------------------------------+
 rail: 56px icons + 11px labels, click [=] to expand to 240px; pinned state persists per user.

When As of is not Live, the POV bar turns into the banner (same row, no extra height):

| READ-ONLY  Viewing Budget FY27, publication v3 (approved 12 Jan) · 1,204 commits since   [Back to live] |
```

Rules: POV values live in the URL (19.1). Every screen declares which POV chips apply (Admin has none; Close has
Period and Entity). Changing Structure date sits behind "More" in the POV bar, it is rare. The as-of menu lists
publications first (named), then sealed points, then "a commit...". Ctrl+K searches members by code and name,
definitions, work items, people and commands ("Submit changes", "Go to March close").

### 6.2 Planning grid

```
+--------------------------------------------------------------------------------------------------------------+
| Operating expenses                    3 changes not submitted (provisional totals)   Undo  [Submit 3 changes]  |
| Rows: Account v  Cols: Month x Scenario v   Show: Variance [x] Comments [x]   Density: Compact v   Find in grid |
+-------------------------------+--------+--------+--------+--------+--------+--------+---------+---------+-------+
| Account                       |  Jan A |  Feb A |  Mar F |  Apr F |  May F |  Jun F |   H1    | Budget  | Fav % |  <- sticky to viewport
+-------------------------------+--------+--------+--------+--------+--------+--------+---------+---------+-------+
| v Total operating expenses    | 151.5  | 151.5  | 155.6  | 155.6  | 165.3  | 165.3  |  944.8  |  926.9  | -1.9% |
|   v Personnel                 | 120.0  | 120.0  | 123.0  | 123.0  | 133.2  | 133.2  |  752.5  |  740.0  | -1.7% |
|       Salaries          =wf   |  98.4# |  98.4# | 100.8  | 100.8  | 109.2  | 109.2  |  616.8  |  606.0  | -1.8% |
|       Benefits          =wf   |  21.6# |  21.6# |  22.2  |  22.2  |  24.0  |  24.0  |  135.7  |  134.0  | -1.3% |
|   > Facilities                |  18.0# |  18.0# |  18.0  |  18.0  |  18.0  |  18.0  |  108.0  |  108.0  |   0.0 |
|   Travel and entertainment    |   6.2# |   6.2# | [7.4 ] |   7.4 ▲|   6.8  |   6.8  |   40.8  |   36.0  | -13.3%|
|   Other operating expenses    |   3.1# |   3.1# |   3.1  |   3.1 ▲|   3.1  |   3.1  |   18.6  |   18.0  | -3.3% |
|   Depreciation          =cx   |   4.2# |   4.2# |   4.2  |   4.2  |   4.2  |   4.2  |   24.9  |   24.9  |   0.0 |
+-------------------------------+--------+--------+--------+--------+--------+--------+---------+---------+-------+
| Rows 1-8 of 8 · USD thousands · Live tx 48,217                    Sum of selection: 7.4   Count 1   Avg 7.4    |
+--------------------------------------------------------------------------------------------------------------+
  # = locked actual (hatched)   =wf/=cx = received from Workforce/Capex (paper fill, not editable)
  [ ] = editing in place        • = your pending change (blue-ink tint)   ▲ = comment

Right drawer (opens with Space / i, 360px, overlays, does not reflow the grid):
+--------------------------------------------+
| Travel and entertainment · Mar 2027        |
| 7,400   editing (3 other changes pending)  |
| Input · you can edit                       |
| Budget 6,000 · Fav -1,400 (-23.3%)         |
| [Explain]  [Comment]  [History]  [Spread]  |
| Claims (3 + 1 hidden)  ... (Explain inline)|
+--------------------------------------------+

Keyboard: arrows move · type to edit · F2 edit in place · Enter commit+down · Tab commit+right · Esc cancel
Shift+arrows select · Ctrl+C/V ranges (paste preview lists refused cells) · Ctrl+Z/Y · Ctrl+D fill down
Alt+Down on a parent opens Spread (ledger.spread_to_children, profile picker) · Ctrl+Enter submit
```

Notes: totals that include pending edits render in italics and the header says "provisional" until the receipt
re-read; variance columns come from the `variance` object of `ledger.pivot` (and the favourable sign from
`benefit_sign`, see 8.2 for a bug); paging uses `ledger.pivot` pages with virtual rows; "Send for review" becomes a
status menu on the page header ("Planning unit: In progress v") once the gateway can write planning-unit events.

### 6.3 Inbox and approval flow

```
+----------------------------------------------------------------------------------------------------------------+
| Inbox                         [All 7] [Approvals 2] [Breaks 1] [Close 1] [Findings 1] [Comments 1]   Sort: Due v |
+--------------------------------------+-------------------------------------------------------------------------+
| [ ] ! Today 17:00  CLOSE TASK        | PROPOSAL · Planning agent · planner-2027.03          Due Wed 7 Apr     |
|     Intercompany matching, March     | Price per unit 125.00 for Q2 (Edge Router)                              |
| [ ] ! Tomorrow 09:00  BREAK          | Solved for June cash target 2.0m. Books nothing until approved.         |
|     Dividend difference DE -> US     |                                                                         |
| [x]   Wed 7 Apr  PROPOSAL         >  | Lines                         Product      Period    Amount             |
|     Price per unit 125.00 for Q2     | Price per unit                Edge Router  Apr-Jun   125.00              |
| [ ]   Wed 7 Apr  PLANNING UNIT       | Revenue                       Edge Router  Apr-Jun   +412,500           |
|     Platform Eng opex (you submitted)| Cash receipts                 Edge Router  May-Jul   +412,500           |
| [ ]   Thu 8 Apr  FINDING             |                                                                         |
|     Travel on retired CC-118         | Checks            When proposed   Now                                   |
| [ ]   Thu 8 Apr  VARIANCE            | Combinations      Pass            Pass                                  |
|     Travel 13.3% over, comment due   | Contracts         Pass            Pass                                  |
| [ ]   2 h ago  COMMENT               | Price +-10% list  Pass            FAIL (list moved 11:40)               |
|     Reply on Other opex, April       |                                                                         |
|                                      | Sources [L3 Q1 volume] [T cash target] [price list Apr]  Material: yes  |
| 1 selected   [Approve] [Reject]      | Hashes and model details v                                              |
|                                      | ------------------------------------------------------------------------ |
|                                      | ( ) Approve as proposed   - disabled: 1 check fails now                  |
|                                      | ( ) Approve anyway        - reason: [checks_overridden v] comment [____] |
|                                      | ( ) Modify lines          - opens editable lines, shows diff, reason      |
|                                      | ( ) Reject                - reason [v] comment [__________]             |
|                                      |                                              [Record decision]          |
|                                      | Activity: 09:12 proposed · 09:12 checks 3/3 · 11:40 price list changed   |
+--------------------------------------+-------------------------------------------------------------------------+
| Agent accuracy (90 d): Planning 18/22 · Journal 9/12 · Variance 31/33          IC disputes > 90 days: 1 (4,950) |
+----------------------------------------------------------------------------------------------------------------+
 Keyboard: j/k move · x select · a approve · r reject · e open in context · Enter open detail
 Phone: list -> full-screen detail with back arrow; decision as a bottom sheet.
```

Notes: the decision is one control with four outcomes instead of three buttons plus hidden side effects; "Approve as
proposed" is disabled with the reason while a check fails, which is a state block, not an SoD block (see 7.2). Bulk
approve is allowed only for items with all checks passing and the same kind. Agent accuracy moves to a footer strip
so the detail gets the width.

### 6.4 Home

```
+--------------------------------------------------------------------------------------------------------------+
| Good morning, Pentatope · Mon 5 Apr · March close day 3 of 5                                                  |
| Six things need you.  (editorial register stays here, 40-46px, one line)                                     |
+-----------------------------------------------------+--------------------------------------------------------+
| NEEDS YOU                         [All 6] [Close 2] | CONTINUE                                               |
|  ! Today 17:00   Intercompany matching, March     > |  Opex plan · Platform Eng · edited 2 h ago          >  |
|  ! Tomorrow 09   Dividend difference DE -> US     > |  Q1 statements · vs Budget                          >  |
|    Wed 7 Apr     Price per unit proposal (agent)  > |  CS-112 Move CC-410 · preview stale                 >  |
|    Wed 7 Apr     Platform Eng opex waiting review > |                                                        |
|    Thu 8 Apr     Travel variance needs a comment  > | SEARCH                                                 |
|    2 h ago       Reply on Other opex, April       > |  [ Find an account, cost centre, report...   Ctrl K ]  |
|  Open Inbox (7) >                                   |                                                        |
+-----------------------------------------------------+--------------------------------------------------------+
| WHERE THINGS STAND                                                                                            |
| +----------------------------+ +-----------------------------+ +------------------------------+ +-----------+ |
| | Opex H1 · Forecast vs BU   | | March close                 | | Forecast 3+9 submissions     | | Q1 pack   | |
| | 944.8k vs 926.9k           | | Day 3 of 5 [##|##|>>|  |  ] | | 34 of 50 in · 4 late         | | Building  | |
| | 1.9% over (unfavourable)   | | 31 / 44 tasks · 2 breaks    | | [#################....] due  | | waits T08 | |
| | Personnel: 2 hires in May  | | Critical: IC matching       | | Fri 9 Apr 17:00              | |           | |
| +----------------------------+ +-----------------------------+ +------------------------------+ +-----------+ |
+--------------------------------------------------------------------------------------------------------------+
 Live · tx 48,217 (from the shell's as-of control, not a footer)
```

Notes: Home keeps the editorial voice (it is the one place a big sentence earns its space) but loses the drawn circle
and strike-through. Cards are role-driven: a cost-centre owner sees "your unit: due Fri, 3 changes unsubmitted"; a
controller sees close and consolidation.

### 6.5 Explain as a drawer (bonus, smallest change with largest effect on "2 clicks")

```
grid cell  --click-->  inspector drawer  --"Explain"-->  drawer expands to 720px, grid stays visible on the left
                                                        Cell > Claims > Request > Staging > File   (breadcrumb steps)
                                                        Back returns to the cell, not to a page
```

---

## 7. Section 19 critique

### 7.1 Where the screens miss the spec

| Spec | Requirement | Screens today |
|---|---|---|
| 19.0 | UI never computes a number of record | Grid computes totals and variance in JS (fine for a prototype, but not marked provisional) |
| 19.0 | Missing is not zero | Honoured on Consolidation; but `ledger.pivot` coalesces missing to 0 inside variance (8.2) |
| 19.1 | Context on every screen, URL-shareable | Removed; as-of is a binary toggle; crumbs lack scenario/period/as-of |
| 19.2 | Grid via pivot/grid/rolling | Only Opex drawn; Workforce, Revenue, Capex, Cash and rolling forecast missing |
| 19.3.2 | Server pages, virtualise, server sort | No paging, no sort controls |
| 19.3.3 | One source + flags, glyph + pattern, never colour alone | 3 of 23 states drawn in grid; pending edit is colour + tiny dot |
| 19.3.4 | hidden_detail row in grid | Only in Explain, not in the grid |
| 19.3.5 | Variance from benefit_sign, blank on zero base | Grid hard-codes sign, shows 0.0% on zero base; Reports correct |
| 19.3.6 | Pickers from valid_members | No member pickers exist anywhere in the grid |
| 19.4 | request_id once, refusal "line n" mapped, lock before submit | None of the refusal or retry states drawn |
| 19.5 | Every number in 2 clicks | Explain is a separate page, reached from 3 places; not from Reports cells or Consolidation cells |
| 19.6 | Preview tabs gated by effects; stale banner | Done well |
| 19.7 | Hide Approve from preparer | Done in copy; Studio "Activate" and AI "Approve the pack" do not say who may |
| 19.8 | Proposal card anatomy; Modify = diff + reason | Anatomy done; Modify not implemented |
| 19.9 | Snapshot chain, certificate | Shown; no actions |
| 19.10 | Budgets | Consolidation shows "Read 3.4 s" vs "< 1 s cold": breached on the page itself; no loading design |
| 19.11 | WCAG 2.2 AA, APG grid, Excel parity, Intl | APG and Excel parity absent; Intl hard-coded en-US |
| 19.13 | Never a number without as-of | Unmet since the context row was removed; footer on Home only |

### 7.2 Where I would change the spec

1. **19.1: reverse "Remove it everywhere".** Keep the founder's real point (it must not read as a heading) and bring
   the context back as the POV bar in the shell (6.1). It is the most important control in an EPM product.
2. **19.0 + 19.14: define the gateway surface before more screens.** 19.14 should check "reachable by
   `ledger_gateway`", not "exists in schema v3". Today it reports green on objects the UI cannot call.
3. **19.2: organise "Work" by process, "Build" by object.** Work = Home, Inbox, Plan (one entry per planning model
   and the rolling forecast), Close (tasks, intercompany, journals, consolidation), Report, Publish. Add the missing
   modules: Journals (entry, approval, recurring), FX rates, Ownership, Intercompany matching workbench, Allocations
   (`ledger.allocate` exists), Workspaces / what-if.
4. **19.3.3: tier the cell taxonomy** (4.10). Keep the 12 sources in the data and the inspector; show 3 tiers and 4
   overlays in the cell.
5. **19.4: add** conflict detection (`ledger.changes` since the grid's `as_of_tx`), local draft persistence, a
   submission comment, and "provisional" styling for client-recomputed totals.
6. **19.5: Explain is a drawer**, not a destination page.
7. **19.7: split "hide" from "disable".** Hide when the role never has the action (SoD: preparer never sees
   Approve). Disable with a stated reason when state blocks it (lock, failing check, read-only as-of). The current
   rule ("hide, don't disable with a tooltip") makes state blocks look like missing features.
8. **19.10: add budgets that matter to users**: first 50 rows of a 5,000-row grid visible < 500 ms; paste of 500
   cells validated < 1 s; and a rule that any read over 1 s shows progressive rows and a cancel. Reconcile the
   consolidated read (3.0 to 3.8 s target in the DuckDB work) with the 1 s cold budget explicitly.
9. **19.13: as-of must be visible always**, not only when not Live. "Live · tx 48,217" in the shell is cheap and
   satisfies the never-rule without a banner.
10. **Add to the spec:** search and command palette; saved views and shareable links; user number formats (scale,
    decimals, negatives, display sign for credit-normal accounts); density modes; notification rules; Excel round
    trip (export with refresh, paste back as a submit with preview); empty/loading/error state standard; audit
    history per cell; phone scope (review and approve, not bulk entry); two style registers.

---

## 8. Schema check

Verified by grep in `link-model/schema-v3.sql` (2026-12-19 15:11 build, decisions to 91). "Gateway?" means callable by
`ledger_login` / `ledger_gateway`, which per `30-roles.sql` may execute only schema `ledger` functions and has no
rights on `ul` or `ul_cache`.

### 8.1 Screen element -> back end

| Screen | Element | Backing (verified) | Gateway? |
|---|---|---|---|
| Grid | Rows x months, paging, server sort | `ledger.pivot` (returns `row_no`, `row_key`, `cells` jsonb, `total_rows`, `hidden_detail`, `as_of_tx`, `read_from`) | yes |
| Grid | Variance columns, favourable | `variance` object inside `ledger.pivot` cells via `ledger.variance` + `ul.benefit_sign` | yes (see bugs 8.2) |
| Grid | Per-cell source glyph (input / fact / received...) | Not in `ledger.pivot` cells (amounts only). Row-level `origin` exists in `ledger.grid`; per-claim `kind`/`origin` in `ledger.explain_cell` | partly; not per cell |
| Grid | Locked-month flag | `data_lock` table (`level` input/all) | **no** |
| Grid | Comment corner, finding mark | `work_item` kinds `comment`, `ai_finding` with `anchor_tx`/`anchor_value` | **no** |
| Grid | Edit + Submit N changes | `ledger.submit_form(request, grid, cells)`; text/date cells `ledger.submit_cells`, `ledger.cell_values` | yes |
| Grid | Spread from a parent | `ledger.spread_to_children`, `spread_profile` definitions | yes (no UI) |
| Grid | "Send for review" | `work_item` kind `planning_unit` status `submitted` via `event` | **no** |
| Grid | "N commits since your view" | `ledger.changes(after_tx)`; NOTIFY `ul_commit` | yes (no UI on grid) |
| Grid | Cell detail "Rule: Headcount × average salary" | rule definitions (`definition` kind rule); no ledger function returns the rule for a cell | **not backed** via gateway |
| Explain | Claims list | `ledger.explain_cell` | yes |
| Explain | Request, staging steps, source rows, file hash | `receipt`, `ul.claim_lineage`, `staging_line`, `staging_step`, `import_file` | **no** (only `load_batch`, `source_row` ids come back from `explain_cell`) |
| Explain | Variance narrative with citations | `ul.narrative_check`, `ul.narrative_ok` | **no** |
| Home / Inbox | Work item list, kinds, timeline | `work_item`, `event`, `v_break`, `v_planning_unit` | **no** |
| Home / Inbox | Due dates, "nearest due first", "Today 17:00" | No due/deadline column on `work_item` (grep for due/deadline/SLA: none); close tasks have hours via `ul.close_status` | **not backed** |
| Inbox | Proposal detail, checks then vs now | `ledger.review(proposal)` | yes |
| Inbox | Approve / Modify / Reject with reason | `ledger.submit` ops `approve`, `reject` (reason_code required), modified lines via evidence `lines`; `checks_overridden` exists | yes |
| Inbox | Agent accuracy | `v_agent_accuracy`, `v_agent_rejections` | **no** |
| Inbox | IC disputes by age | `ul.ic_dispute_ageing`, `ic_dispute` | **no** |
| Home | 34 of 50 cost centres in | `v_planning_unit` | **no** |
| Close | Tasks, waits for, hours, critical | `ul.close_status`, `ul.critical_path`, `close_task_event` | **no** |
| Close | Mark task done / reopen | `close_task_event` insert (guarded by `ul.close_task_guard`) | **no** |
| Close | Requirements, currency check | `ul.consolidation_requirements`, `ul.currency_close_check`, `rate` | **no** |
| Close | Breaks | `ul.dividend_breaks`, `ul.record_breaks`, `consolidation_record` | **no** |
| Close | Roll forecast after lock | `ul.roll_forecast`, `data_lock` | **no** |
| Consolidation | Entity table translated/eliminated | engine read; `tb_total`; ownership `ownership`; method via `ul.ownership_at` | partly (`ledger.pivot` TB grids); elimination/translation breakdown **not** exposed |
| Consolidation | CTA, IC difference | `ul.ic_pair_difference`; CTA via link effect `cta` | **no** |
| Reports | IS / BS / CF vs BU / FC | `ledger.pivot` with a report grid definition; `ledger.account_variance` | yes |
| Reports | BS "no direction" | `ul.benefit_sign` null; but `ledger.pivot` defaults it to +1 (8.2) | contradicts |
| Publish | Versions, supersedes/restates | `publication`, `snapshot`, `ul.publication_at`, `v_publication_effective` | **no** |
| Publish | Export runs matched; certificate | `export_run`, `ul.export_reconcile`, `ul.certificate_hash`, `ul.certify`, `certification` | **no** |
| AI | Agents and capabilities | `ul_cache.agent_capability`, `ul.agent_scope_for`, `ul.agent_can` | **no** |
| AI | Essbase builder reconcile | `ul.essbase_reconcile`, `vendor_pack_install`, `ul.import_pack_check` | **no** |
| AI | Drafted journals stale | `journal`, `ul.snapshot_stamp_ok` (stamp check, unverified as the exact staleness test) | **no** |
| AI / Inbox | Goal seek "solved in 4 steps" | Python engine `ulp/rules.py goal_seek`; no SQL or `ledger.*` function | **not backed** in SQL |
| Structure | Staged edits, preview, submit, approve, apply | `change_set`, `ul.cs_add`/`cs_end`/`cs_move`, `ul.cs_submit`, `ul.cs_approve`, `ul.cs_apply`, `ul.cs_fingerprint`, `ul.cs_touched` | **no** |
| Structure | Preview tabs by effect | `ul.link_effect`, `ul.link_semantic` | **no** |
| Structure | Member lifecycle, readiness | `member_state`, `ul.set_state`, `ul.missing_links` | **no** |
| Structure | Hierarchy / graph | `v_graph_node`, `v_graph_edge`, `ul.neighbours`, `ul.dependents`, `ul.path_map` | **no** |
| Studio | Definitions, versions, activate | `definition`, `ul.definition_guard`, `ul.definition_activation_guard` | **no** |
| Studio | Impact | `v_member_impact`, `definition_ref`, `ul.cs_definitions` | **no** |
| Studio | Compile errors with line/column | `ul.compiled_check` (exact message format unverified) | **no** |
| Data in | Batches, steps, lines, control totals | `staging_batch`, `staging_step`, `staging_line`, `load_batch.control_totals` | **no** |
| Data in | Map unmapped rows | `mapping`, `ul.map_inbound`, `ul.stage_post` | **no** |
| Admin | Access as responsibility links | `link`, `ul.derive_security`, `ul_cache.security_allow`, `principal` | **no** |
| Admin | Promotion dev->test->prod | `promotion`, `promotion_log`, `ul.promotion_guard`, `vendor_pack_release` | **no** |
| Admin | Go-live checks, audit chain | `ul.go_live_checks`, `ul.audit_ok`, `ul.verify_chain` | **no** |
| Admin | Gateway keys | `gateway_key` (revoked from `app`, read only inside `ledger.assume`) | **no** (by design) |
| Applications | Models, contracts, unplaced amounts | `model`, `model_account`, contract definitions, `ul.contract_breaks`, `ul.publication_contracts` | **no** |
| Applications | Workspaces | `workspace` (`base_tx`, `title`) | **no** (no list or create function) |
| Shell | POV pickers (scenarios, periods, entities) | `scenario`, `period`, `member`; `ledger.valid_members` serves input cells only | **no** general listing |
| Shell | As-of: publication / sealed / commit | `publication`, `tenant.sealed_tx`, `commit_log`; reads take `p_cut` | read yes (via `p_cut`), listing **no** |

### 8.2 Back-end defects that contradict the UI spec (found while checking)

1. `ledger.pivot` builds variance with `coalesce((r.cl->>col)::numeric, 0)` for observed and baseline. That
   coalesces missing to zero, against 19.0 and decision 59. A cell with no budget gets a 100 % variance.
2. `ledger.pivot` passes `coalesce(ul.benefit_sign(...), 1)`. Accounts with no direction (balance sheet,
   statistics) are treated as "higher is favourable". 19.3.5 and the Reports screen say they must show a plain delta.
3. `ledger.pivot` cells carry amounts only. The cell taxonomy (12 sources, 11 flags) cannot be rendered without a
   per-cell call. Add a `cell_meta` object per cell (source kind, lock level, flags, comment/finding ids), computed
   from the same read.
4. Two close-task models: `work_item` kind `close_task` (statuses `todo,doing,blocked,done`) and `close_task_event`
   (`started,done,reopened`). The Close screen shows a third vocabulary ("In progress", "Not started", "Waiting").
   Pick one.
5. `attachment` links only to `work_item` or `journal`. Close evidence for `close_task_event` tasks has nowhere to go.
6. No due date, SLA or priority on `work_item`; the Inbox and Home are built around due dates.

### 8.3 Proposed gateway additions (names are suggestions)

```
ledger.work_items(kinds[], status[], owner, due_before, page)      -> list for Inbox/Home (needs due_at on work_item)
ledger.work_item(id)                                               -> detail + events + attachments
ledger.act(request, work_item, event, body, payload)               -> comment, assign, submit, approve, reject, explain, done
ledger.close_status(period, entity) / ledger.close_task(request, task, status, note)
ledger.consolidation_status(period)                                -> requirements, currency check, breaks, IC differences
ledger.change_set(...) family                                      -> open, stage, preview, submit, approve, apply
ledger.definitions(kind, status) / ledger.activate(request, definition, version)
ledger.staging(batch) / ledger.map(request, batch, source, target) / ledger.post(request, batch)
ledger.publications(...) / ledger.certify(request, publication)
ledger.context()                                                   -> scenarios, periods, entities, publications for the POV bar
ledger.search(text, kinds[])                                       -> members, definitions, work items
```

### 8.4 Schema capabilities with no screen

| Capability (verified) | What a screen would do |
|---|---|
| `ledger.allocate` | Allocation wizard (pool, targets, weights, preview) |
| `ledger.spread_to_children`, `spread_profile` | Spread from a parent cell in the grid |
| `ledger.rolling` | Rolling 12/18-month forecast view |
| `ledger.submit_cells`, `ledger.cell_values`, `cell_value` | Text, date and list columns in grids (commentary, owner, dates) |
| `ledger.changes`, NOTIFY `ul_commit` | Live "N commits since your view" and auto-refresh in every grid |
| `journal` (topside, recurring, reversing, reclass) | Journal entry and approval |
| `rate`, `ul.closing_rate`, `hyperinflationary_currency`, `price_index` | FX rate entry and review; hyperinflation settings |
| `ownership`, `entity_event`, `ul.entity_event_breaks` | Ownership and acquisitions/disposals |
| `ic_dispute`, `ic_dispute_event`, `ul.ic_dispute_move` | Intercompany dispute workbench (only ageing is shown) |
| `workspace` | Create, open, compare and merge what-if workspaces (only listed today) |
| `data_lock`, `ul.close_fence` | Period lock management |
| `member_lineage` | Renames and history in the hierarchy browser |
| `job_run` | Job monitor (loads, calcs, AI runs) |
| `access_log` | Access audit viewer |
| `attachment` | Evidence on work items and journals |
| `unit`, `unit_conversion`, `calendar`, `period` (4-4-5, 13-period) | Calendar and unit setup in Admin |
| `external_system`, `import_source`, `import_file` | Connections and source registry in Data in |
| `ul.erp_hr_reconcile` | HR to ERP reconciliation view |
| `ul.verify_chain`, `ul.seal_advance` | Audit chain detail (only a health card today) |

---

## 9. Prioritised action list

### Now (before any more screens)

| # | Action | Effort |
|---|---|---|
| 1 | Restore context as a compact POV bar in `gen.py` shell, values in URL; show "Live · tx N" always | M |
| 2 | Add global search / command palette (Ctrl+K) to the shell and phone top bar | M |
| 3 | Rebuild Opex grid with APG grid keyboard model, in-cell edit, range select, paste preview, Ctrl+Z | L |
| 4 | Grid density: 28 px rows, 20-24 px page title, KPI band collapsible, header and first column sticky to viewport | S |
| 5 | Instrument register: remove dot grid and graph paper behind tables; no drawn marks on figures; no strike-through on budgets | S |
| 6 | Give "your pending edit" its own hue; stop using red for in-progress and pending | S |
| 7 | One fixture dataset feeding all boards; fix the ten content contradictions in 4.6 | S |
| 8 | Write the gateway surface list (8.3) and change 19.14 to check reachability | M |
| 9 | Fix `ledger.pivot` variance: no coalesce to zero, no default benefit sign | S |
| 10 | Read-only by capability, not class; show writes disabled with reason | S |

### Next

| # | Action | Effort |
|---|---|---|
| 11 | Explain as a drawer over the grid; reachable from Reports and Consolidation cells too | M |
| 12 | Inbox: decision control (approve / approve anyway / modify with diff / reject with comment), bulk, j/k keys, reviewer view of planning units | M |
| 13 | Add `due_at` (and priority) to `work_item`; sort and filter by it | S |
| 14 | Close tasks: mark done/reopen with note, evidence, preparer/reviewer, all tasks, entity filter | M |
| 15 | Journal entry and approval screen | L |
| 16 | Consolidation: account x entity matrix, drill to eliminations and CTA, partial-group banner, loading state for 3 s reads | L |
| 17 | Cell taxonomy tiered to 3 tiers + 4 overlays; per-cell `cell_meta` from `ledger.pivot` | M |
| 18 | State matrix in the design system: empty, loading, partial, stale, error, refused, read-only | M |
| 19 | Phone: list -> detail navigation, bottom sheets, "More" tab, real search | M |
| 20 | Rail: icons + labels, click/pin to open, drop 00-11 numbering | S |
| 21 | Replace schema names and decision numbers in captions with plain language | S |

### Later

| # | Action | Effort |
|---|---|---|
| 22 | Remaining planning grids (Workforce, Revenue, Capex, Cash) from one grid component; rolling forecast | L |
| 23 | Allocations wizard, spread-from-parent, workspace compare/merge | L |
| 24 | Structure hierarchy browser and tree editor with before/after diff | L |
| 25 | Studio editor with syntax help, test run, diff, SoD on activate | L |
| 26 | Publish actions with SoD (build, approve, export, certify, restate) and version diff | M |
| 27 | Data in: upload, mapping rules, batch history, reject download | M |
| 28 | Admin: people search, effective access ("view as"), audit log, promotion diff and approval | M |
| 29 | User preferences: number scale, decimals, negatives, display sign for credit-normal accounts, density | M |
| 30 | Excel round trip (export with refresh, paste back as a previewed submit) | L |
| 31 | Accessibility audit with a screen reader on the rebuilt grid and inbox; reduced-motion; 12 px minimum text | M |

---

*End of review. Reviewed from source on 20 Dec 2026; no screen was rendered.*
