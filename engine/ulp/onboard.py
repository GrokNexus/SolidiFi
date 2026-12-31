"""Decision 232: an organisation starts empty. Platform code: names no company, dimension or measure of a customer.

create_org makes a new organisation (a tenant) with nothing in it but what the platform itself needs to hold a number:
its people, a calendar and an application, the platform's own qualifier roles (owner, measure, flow, origin) with the
platform's flow and origin members, one reporting unit, and a way to load a plan file (the FILE drop and the plan_lines
data contract, decision 79). No dimension of the organisation's own, no model, no measure, no scenario. The universal
default model (packs/default.py) is a template the organisation may pick, at creation or later; it is never there unless
picked.

An organisation's own model is a document (JSON): the same keys a pack has (units, scenarios, models, dims, members,
trees, link_types, links, model_accounts, measure_qualifiers, definitions written in the rule language), applied by the
loader through the one write path (ulp.pack.Loader), and its plan data is a file of ledger lines staged under the
plan_lines contract with control totals and posted (ul.stage_post), so every number has lineage to its file row. No
code or SQL is written for any one organisation.

Plan file rows: {model, scenario, entity, account, dims: {dimension: member}, unit, period, amount} with amount in display
units as text ("8200.00"), or a run of months: {..., from: "FY2027 P01", values: ["8200.00", ...]}. Amounts become
integers in the unit's minor units; a value with more decimals than the unit has is refused, never rounded."""
import json, uuid
from decimal import Decimal
from ulp.db import Session
from ulp.pack import Loader, Stager

ESSENTIAL_DIMS = [{'code': 'Entity', 'role': 'entity'}, {'code': 'Account', 'role': 'account'},
                  {'code': 'Flow', 'role': 'flow'}, {'code': 'Origin', 'role': 'origin'}]
# an owner's currency: the unit its money and prices are booked in (ul.line_unit)
ESSENTIAL_ATTRS = [{'dim': 'Entity', 'code': 'currency', 'type': 'text'}]
PLAN_CONTRACT = {'kind': 'data_contract', 'code': 'plan_lines', 'fields': ['model', 'scenario', 'period', 'entity', 'account', 'dims', 'unit', 'amount'],
                 'control_totals': ['rows', 'amount_by_unit'], 'owner': 'vendor'}
# the template's own keys that describe a new tenant rather than the model; create_org has already written them
_TENANT_KEYS = ('calendar', 'fiscal_years', 'application', 'tenant', 'principals')


def template(name):
    """A model template an organisation may pick. 'default': the universal default model (decision 11, 232)."""
    if name == 'default':
        from packs.default import PACK
        essential = {d['code'] for d in ESSENTIAL_DIMS}
        out = {k: v for k, v in PACK.items() if k not in _TENANT_KEYS}
        out['dims'] = [d for d in PACK['dims'] if d['code'] not in essential]
        out['attrs'] = [a for a in PACK['attrs'] if (a['dim'], a['code']) not in {(x['dim'], x['code']) for x in ESSENTIAL_ATTRS}]
        return out
    raise KeyError(f'no model template {name}')


def create_org(doc, session=None):
    """Make an organisation from its document: {"org": code, "name", "people": [{"name", "clearance"}], "calendar":
    {"fy_start_month"}, "fiscal_years": [...], "reporting_currency", optional "template": "default", optional "model"
    (pack keys) and "plan_files": [{"file", "rows"}]}. Returns (session, counts). Without a template and a model the
    organisation is empty."""
    t = uuid.uuid4()
    s = session or Session(t, clearance='restricted')   # the platform service onboarding writes every sensitivity
    people = doc.get('people') or [{'name': 'Admin'}]
    cur = doc.get('reporting_currency', 'USD')
    L = Loader(s)
    counts = {'essentials': L.apply({
        'tenant': f"{doc['org']}-{str(t)[:8]}", 'principals': [{'name': p['name'], 'clearance': p.get('clearance', 'internal')} for p in people],
        'units': [{'code': cur, 'kind': 'currency', 'scale': 2}],
        'calendar': {'pattern': 'month_12', 'fy_start_month': doc.get('calendar', {}).get('fy_start_month', 1)},
        'fiscal_years': doc.get('fiscal_years', []),
        'application': {'code': 'main', 'name': doc.get('name', doc['org']), 'reporting_currency': cur},
        'dims': ESSENTIAL_DIMS, 'flows': ['F_MVT'], 'origins': ['O_LEDGER'], 'attrs': ESSENTIAL_ATTRS,
        'external_systems': [{'code': 'FILE', 'kind': 'file_drop'}], 'definitions': [PLAN_CONTRACT]}, 'organisation created empty')}
    s.commit()
    if doc.get('template'):
        counts['template'] = L.apply(template(doc['template']), f"model template {doc['template']}")
        s.commit()
    if doc.get('model'):
        counts['model'] = L.apply(doc['model'], 'organisation model')
        s.commit()
    # who may read and write what follows from the organisation's own responsibility links (decision 63)
    s.q("select ul.derive_security(1, %s)", (s.one("select max(ends) from ul.period where tenant_id = ul.t()"),))
    s.commit()
    for f in doc.get('plan_files', []):
        counts[f['file']] = load_plan_file(s, f['file'], f['rows'], f.get('control_totals'))
    return s, counts


def _minor(s, unit, text, where):
    scale = s.one("select scale from ul.unit where tenant_id = ul.t() and code = %s", (unit,))
    if scale is None:
        raise ValueError(f'{where}: no unit {unit}')
    q = Decimal(str(text)) * (10 ** scale)
    if q != q.to_integral_value():
        raise ValueError(f'{where}: {text} has more decimals than {unit} keeps ({scale})')
    return int(q)


def plan_rows(s, rows):
    """A plan file's rows as ledger lines, one per month and cell, amounts in minor units (a run of months unrolled)."""
    labels = [r[0] for r in s.q("select label from ul.period where tenant_id = ul.t() and grain = 'period' order by starts")]
    out = []
    for i, r in enumerate(rows, 1):
        base = {k: r[k] for k in ('model', 'scenario', 'entity', 'account', 'unit') if k in r}
        if r.get('dims'):
            base['dims'] = r['dims']
        if 'values' in r:
            if r['from'] not in labels:
                raise ValueError(f"row {i}: no period {r['from']}")
            k = labels.index(r['from'])
            if k + len(r['values']) > len(labels):
                raise ValueError(f"row {i}: {len(r['values'])} months from {r['from']} run past the calendar")
            for j, v in enumerate(r['values']):
                if v is not None:
                    out.append(dict(base, period=labels[k + j], amount=_minor(s, r['unit'], v, f'row {i}')))
        else:
            out.append(dict(base, period=r['period'], amount=_minor(s, r['unit'], r['amount'], f'row {i}')))
    return out


def load_plan_file(s, file_name, rows, control_totals=None):
    """Stage a plan file under the plan_lines contract and post it (decision 79): every line is a claim with lineage to
    its row. The control totals are the file's (rows and amount by unit); a file that gives none is checked against its
    own lines, which still proves that every row reached a line."""
    lines = plan_rows(s, rows)
    totals = {}
    for x in lines:
        totals[x['unit']] = totals.get(x['unit'], 0) + x['amount']
    ct = control_totals or {'rows': len(lines), 'amount_by_unit': totals}
    admin = s.one("select principal_id from ul.principal where tenant_id = ul.t() order by display_name = 'Admin' desc, display_name limit 1")
    st = Stager(s, admin, 'FILE', 'plan_lines')
    st.stage(file_name, lines, ct, json.dumps(rows, sort_keys=True).encode())
    st.finish()
    r = st.post()
    s.commit()
    return r
