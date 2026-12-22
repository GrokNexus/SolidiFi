---
paths:
  - ".github/**"
  - "Makefile"
  - "compose.yaml"
  - "scripts/**"
---
# CI and tooling rules (load when touching CI, the Makefile, compose or scripts)

- CI order: repo rules, then schema build and functional tests on PostgreSQL 16. Scale runs only by hand.
- Never make a CI step optional, skipped or allowed to fail to get green; that is a gate change and the owner's call.
- Pin action and image major versions; Dependabot keeps them current.
- Secrets only through the platform's secret store, never in workflow files.
- Anything that adds recurring cost or touches a hosted environment needs the owner's yes.
