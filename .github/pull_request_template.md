## What changes

Before:

After:

## Where it lives in the design

- Decision number(s) in docs/design/platform-v3.md section 3 this adds or changes (or "none"):
- platform-v3.md updated in place in this PR: yes / not needed

## How it is proven

- Test(s) that prove it (t-number and check name):
- `make test` result:

## Checklist

- [ ] One design: no second copy of a file, schema part, engine or doc; changes made in place
- [ ] Missing stays missing (null is never turned into 0); amounts are integers in minor units
- [ ] Separation of duties kept (preparer never approves; agents only propose)
- [ ] Diagrams, if any, are text
- [ ] ROADMAP.md updated if a milestone item moved
