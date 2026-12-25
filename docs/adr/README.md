# Engineering decisions (ADRs)

Two logs, two different jobs, never the same decision in both:

| Kind of decision | Recorded in |
|---|---|
| Product and platform: what the ledger stores, how it consolidates, plans, secures, what AI may do | docs/design/platform-v3.md section 3 (decisions 1 to 116 so far, next number continues there) |
| Engineering: repo layout, CI, tooling, languages, frameworks, hosting, release process | here, one file per decision |

An ADR that rests on a platform decision names its number instead of repeating it.

| # | Decision | Status |
|---|---|---|
| [0001](0001-record-decisions.md) | How decisions are recorded | Accepted |
| [0002](0002-monorepo-layout.md) | One repo, laid out by the design's layers | Proposed (this PR) |
| [0003](0003-single-machine-first.md) | Build and test on one machine; choose hosting at the pilot | Proposed |
| [0004](0004-tests-judged-by-result-files.md) | A test passes only when its exit code and its result files agree | Accepted (carried from v3) |
| [0005](0005-ai-dev-tooling.md) | Which outside AI coding tools SolidiFi uses | Proposed |
| [0006](0006-agent-harness.md) | How Claude Code sessions are guided here | Proposed |
| [0007](0007-grid-port-then-retire.md) | The production grid: port the canvas grid's behaviour, then retire it | Proposed |
| [0008](0008-gateway-and-web-tools.md) | Gateway and web tools: FastAPI, React with Vite and TypeScript, Playwright | Accepted |

Template: [0000-template.md](0000-template.md).
