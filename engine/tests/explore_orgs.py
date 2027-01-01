"""Phase G1 (decisions 232 to 236): the three organisations Explore is proven on, each built from its own document in
tests/orgs/ through the platform's onboarding (ulp.onboard), with no code or SQL for any one of them:

  larkspur_software.json     a software company built from empty: Department, Product; Workforce, Subscriptions, Opex, CashFlow
  ridgeline_components.json  a manufacturer built from empty: Plant, Product_Line; Production, Workforce, Capex, Operations, CashFlow
  harbor_analytics.json      an organisation that picked the default model as its template, then added its own members and plan

Used by t28 and by api/dev_server.py (`make demo`, the browser tests). Synthetic data only."""
import json, os
from ulp.onboard import create_org
from ulp.calcd import catch_up

HERE = os.path.dirname(os.path.abspath(__file__))
ORG_FILES = ('larkspur_software.json', 'ridgeline_components.json', 'harbor_analytics.json')


def org_doc(name):
    with open(os.path.join(HERE, 'orgs', name)) as f:
        return json.load(f)


def build_orgs(files=ORG_FILES):
    """Each organisation made from its document, its calculation caught up. Returns [(doc, session)]."""
    out = []
    for f in files:
        doc = org_doc(f)
        s, _ = create_org(doc)
        catch_up(s)
        out.append((doc, s))
    return out


def bind_people(su, doc, s, people=('Planner', 'Admin'), tag=''):
    """Logins for the gateway's development sign-in, bound to the organisation's people (no database role of their own:
    reached only through the gateway). Returns {"<organisation> · <person>": login}."""
    out = {}
    for p in people:
        pid = s.one("select principal_id from ul.principal where tenant_id = ul.t() and display_name = %s", (p,))
        ln = f"web_{doc['org']}_{p.lower()}_{tag}{s.tenant[:6]}"
        su.execute("insert into ul.login_binding (login_name, tenant_id, principal_id, may_approve) values (%s, %s, %s, %s)",
                   (ln, s.tenant, pid, p == 'Admin'))
        out[f"{doc['name']} · {p}"] = ln
    return out


def second_application(s):
    """Shared dimensions (decision 237): a second application in the same organisation, Larkspur Workforce, that binds the
    library's Entity, Account, Flow, Origin and Department (Department in claim column d3), and one dimension, Region, that
    sits in the library with no application yet, and a second currency (EUR). For the Library page and its browser tests."""
    unit = s.one("select reporting_unit_id from ul.application where tenant_id = ul.t() order by application_id limit 1")
    s.q("insert into ul.application (tenant_id, application_id, code, name, calendar_id, reporting_unit_id) values (ul.t(), 2, 'workforce', 'Larkspur Workforce', 1, %s)", (unit,))
    for code, slot in (('Entity', None), ('Account', None), ('Flow', None), ('Origin', None), ('Department', 3)):
        s.q("select ul.bind_dimension(2, %s, %s::smallint)", (code, slot))
    s.q("select ul.library_dimension('Region', 'custom')")
    s.q("insert into ul.unit (tenant_id, unit_id, code, kind, scale) values (ul.t(), (select max(unit_id) + 1 from ul.unit where tenant_id = ul.t()), 'EUR', 'currency', 2)")   # a second currency to pick
    s.commit()
