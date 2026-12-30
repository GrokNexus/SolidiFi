"""Application packs: the universal default and every company extension are data in one format, applied by
this one loader through DML only (role app). The loader is platform code: it knows the ten semantics and the
v2 tables, and nothing about any industry.

Pack keys (all optional except in the default):
  tenant, principals, units, calendar, fiscal_years, application, scenarios, models, flows, origins,
  dims, promote, attrs, members, trees, link_types, links, model_accounts, definitions, rates, states
A definition with lang 'ulr' carries its source in the rule language and is compiled here (ulp/rules.py).
"""
import json, re, hashlib
from .db import Session

STATEMENT = {'asset', 'liability', 'equity', 'revenue', 'expense', 'statistical'}


class Loader:
    def __init__(self, s: Session, actor=None):
        self.s, self.actor = s, actor
        self.cs = None             # the change set a live tenant's pack is staged in (catalogue step C4)
        self.app = s.one("select application_id from ul.application where tenant_id = ul.t() limit 1")
        self.tx = None
        self.counts = {}

    # ------------------------------------------------------------------ helpers
    def _n(self, k, n=1):
        self.counts[k] = self.counts.get(k, 0) + n

    def next_id(self, table, col):
        return self.s.one(f"select coalesce(max({col}), 0) + 1 from ul.{table} where tenant_id = ul.t()")

    def dim(self, code):
        r = self.s.one("select dim_id from ul.dim where tenant_id = ul.t() and application_id = %s and code = %s", (self.app, code))
        if r is None:
            raise KeyError(f'no dimension {code}')
        return r

    def member(self, dim_code, code):
        r = self.s.one("select member_id from ul.member where tenant_id = ul.t() and dim_id = %s and code = %s", (self.dim(dim_code), code))
        if r is None:
            raise KeyError(f'no member {code} in {dim_code}')
        return r

    def unit(self, code):
        return self.s.one("select unit_id from ul.unit where tenant_id = ul.t() and code = %s", (code,))

    def principal(self, name):
        return self.s.one("select principal_id from ul.principal where tenant_id = ul.t() and display_name = %s", (name,))

    def link_type(self, code):
        r = self.s.q("select link_type_id, from_dim_id, to_dim_id, qualifier_dim_id, to_kind, from_kind from ul.link_type where tenant_id = ul.t() and application_id = %s and code = %s", (self.app, code))
        if not r:
            raise KeyError(f'no link type {code}')
        return r[0]

    def dim_code(self, dim_id):
        return self.s.one("select code from ul.dim where tenant_id = ul.t() and dim_id = %s", (dim_id,))

    # ------------------------------------------------------------------ apply
    def apply(self, pack, label='', proposal=None):
        """proposal: the approved proposal (work item) this pack applies; the commit then names it."""
        s = self.s
        if 'tenant' in pack:
            t = pack['tenant']
            # one environment of an organisation (decision 80): org and env default to a test tenant of its own
            s.q("insert into ul.tenant (tenant_id, org_id, env, code) values (ul.t(), coalesce(%s::uuid, ul.t()), %s, %s)",
                (pack.get('org'), pack.get('env', 'test'), t))
            for p in pack.get('principals', []):
                s.q("insert into ul.principal (tenant_id, principal_id, kind, display_name, clearance) values (ul.t(), gen_random_uuid(), %s, %s, %s)",
                    (p.get('kind', 'person'), p['name'], p.get('clearance', 'internal')))
            self.actor = self.principal(pack['principals'][0]['name'])
        elif 'principals' in pack:
            for p in pack['principals']:
                s.q("insert into ul.principal (tenant_id, principal_id, kind, display_name, clearance) values (ul.t(), gen_random_uuid(), %s, %s, %s)",
                    (p.get('kind', 'person'), p['name'], p.get('clearance', 'internal')))
        # decision 198 (catalogue step C4): once the tenant is live a pack is not written; it becomes a submitted change
        # set of items, each carrying the pack as its evidence, for a reviewer to accept item by item and a second
        # person to approve. A live tenant's pack may add members (with their classes, attributes and states), meanings,
        # links of freely changed types, trees and definitions; anything else waits for its own change set kind.
        self.cs = None
        if 'tenant' not in pack and s.one("select live_from_tx from ul.tenant where tenant_id = ul.t()") is not None:
            other = sorted(set(pack) - {'members', 'meanings', 'links', 'trees', 'definitions'})
            if other:
                raise ValueError(f"the tenant is live: a pack becomes a change set, which can add members, meanings, links, trees and "
                                 f"definitions, not {', '.join(other)}")
            self.cs = s.one("select ul.cs_open(%s, 'onboarding', %s, current_date, %s)", (self.app, label or 'pack', self.actor))
            self.evidence = {'source': label or 'pack', 'pack_sha256': hashlib.sha256(json.dumps(pack, sort_keys=True, default=str).encode()).hexdigest()}
        # decision 105: the commit hashes the whole pack (it used to hash the first 100,000 characters)
        self.tx = s.begin(self.actor, 'config', json.dumps(pack, sort_keys=True, default=str) + label, proposal)
        # a vendor industry pack (decision 51): installed only as a published release; what it declares is the vendor's
        self.vendor = None
        self.upgrading = False
        # decision 80: a promoted package (or an author's change, _replace) makes a new version of a definition by code
        self.promoting = bool(pack.get('_promotion') or pack.get('_replace'))
        if 'vendor_pack' in pack:
            vp = pack['vendor_pack']
            self.upgrading = bool(s.one("select 1 from ul.vendor_pack_install where tenant_id = ul.t() and pack_code = %s", (vp['code'],)))
            s.q("select ul.vendor_pack_begin(%s, %s, %s::jsonb, %s)", (vp['code'], vp['version'], json.dumps(pack, sort_keys=True), self.actor))
            self.vendor = vp['code']
        # function roles (decision 181's approval by a role): {code, name, principals: [names], from}
        for r in pack.get('roles', []):
            rid = s.one("select role_id from ul.role where tenant_id = ul.t() and application_id = %s and code = %s", (self.app, r['code']))
            if rid is None:
                rid = s.one("""insert into ul.role (tenant_id, role_id, application_id, code, name)
                               select ul.t(), coalesce(max(role_id), 0) + 1, %s, %s, %s from ul.role where tenant_id = ul.t() returning role_id""",
                            (self.app, r['code'], r.get('name', r['code'])))
            for nm in r.get('principals', []):
                s.q("""insert into ul.principal_role (tenant_id, principal_id, role_id, valid, tx_from)
                       values (ul.t(), %s, %s, daterange(%s::date, null), %s)""", (self.principal(nm), rid, r.get('from'), self.tx))
        for u in pack.get('units', []):
            if self.unit(u['code']) is None:
                s.q("insert into ul.unit (tenant_id, unit_id, code, kind, scale) values (ul.t(), %s, %s, %s, %s)",
                    (self.next_id('unit', 'unit_id'), u['code'], u['kind'], u['scale']))
                self._n('units')
        if 'calendar' in pack:
            c = pack['calendar']
            s.q("insert into ul.calendar (tenant_id, calendar_id, code, pattern, fy_start_month, fy_label) values (ul.t(), 1, 'main', %s, %s, 'start_year')",
                (c['pattern'], c['fy_start_month']))
            for fy in pack.get('fiscal_years', []):
                s.q("select ul.add_fiscal_year(1, %s::smallint)", (fy,))
        if 'application' in pack:
            a = pack['application']
            s.q("insert into ul.application (tenant_id, application_id, code, name, calendar_id, reporting_unit_id) values (ul.t(), 1, %s, %s, 1, %s)",
                (a['code'], a['name'], self.unit(a['reporting_currency'])))
            self.app = 1
        for sc in pack.get('scenarios', []):
            if self.upgrading and s.one("select 1 from ul.scenario where tenant_id = ul.t() and application_id = %s and code = %s", (self.app, sc['code'])):
                continue
            s.q("insert into ul.scenario (tenant_id, scenario_id, application_id, code, scenario_class, purpose) values (ul.t(), %s, %s, %s, %s, %s)",
                (self.next_id('scenario', 'scenario_id'), self.app, sc['code'], sc['class'], sc.get('purpose', 'main')))
        for m in pack.get('models', []):
            if self.upgrading and s.one("select 1 from ul.model where tenant_id = ul.t() and application_id = %s and code = %s", (self.app, m['code'])):
                continue
            s.q("insert into ul.model (tenant_id, model_id, application_id, code, kind) values (ul.t(), %s, %s, %s, %s)",
                (self.next_id('model', 'model_id'), self.app, m['code'], m['kind']))
        for d in pack.get('dims', []):
            if self.upgrading and s.one("select 1 from ul.dim where tenant_id = ul.t() and application_id = %s and code = %s", (self.app, d['code'])):
                continue
            s.q("insert into ul.dim (tenant_id, dim_id, application_id, code, role, slot, sensitivity, identity) values (ul.t(), %s, %s, %s, %s, %s, %s, %s)",
                (self.next_id('dim', 'dim_id'), self.app, d['code'], d['role'], d.get('slot'), d.get('sensitivity', 'none'), d.get('identity', False)))
            self._n('dims')
        for p in pack.get('promote', []):
            if self.upgrading:
                continue          # a release upgrade never moves a dimension into another slot
            s.q("update ul.dim set role = 'custom', slot = %s where tenant_id = ul.t() and application_id = %s and code = %s",
                (p['slot'], self.app, p['dim']))
            self._n('promotions')
        for code in pack.get('flows', []):
            self._member('Flow', {'code': code})
        for code in pack.get('origins', []):
            self._member('Origin', {'code': code})
        for code in pack.get('engine_origins', []):
            if self.upgrading and s.one("select 1 from ul.engine_origin where tenant_id = ul.t() and origin_id = %s", (self.member('Origin', code),)):
                continue
            s.q("insert into ul.engine_origin (tenant_id, origin_id, created_tx) values (ul.t(), %s, %s)", (self.member('Origin', code), self.tx))
        for a in pack.get('attrs', []):
            if self.upgrading and s.one("select 1 from ul.attr_definition where tenant_id = ul.t() and dim_id = %s and code = %s", (self.dim(a['dim']), a['code'])):
                continue
            # decision 213: checks, a source (value, or inherit along a named tree), a default and the platform flag
            s.q("""insert into ul.attr_definition (tenant_id, attr_id, dim_id, code, data_type, allowed, sensitivity, role, required,
                                                    checks, source, inherit_tree, default_value, platform, source_system_id, owner_system_id)
                   values (ul.t(), %s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s,
                           (select system_id from ul.external_system where tenant_id = ul.t() and code = %s),
                           (select system_id from ul.external_system where tenant_id = ul.t() and code = %s))""",
                (self.next_id('attr_definition', 'attr_id'), self.dim(a['dim']), a['code'], a['type'],
                 json.dumps(a['allowed']) if 'allowed' in a else None, a.get('sensitivity', 'none'), a.get('role'),   # role 'label': decision 184
                 a.get('required', False), json.dumps(a['checks']) if 'checks' in a else None, 'inherit' if a.get('inherit') else 'value',
                 a.get('inherit'), json.dumps(a['default']) if 'default' in a else None, a.get('platform', False),
                 a.get('source_system'), a.get('owner_system')))   # decision 218: a source's own label set; the property's owner
            self._n('attrs')
        for dim_code, members in pack.get('members', {}).items():
            for m in members:
                self._member(dim_code, m if isinstance(m, dict) else {'code': m})
        for lt in pack.get('link_types', []):
            self._link_type(lt)
        for u in pack.get('link_type_updates', []):
            # only the operational settings a declared type allows to move (the trigger refuses anything else)
            sets = {k: (json.dumps(v) if k == 'observed' else v) for k, v in u.items() if k != 'code'}
            # decision 105: a pack names columns; only real, non-identity columns are accepted, and they are quoted
            bad = sorted(set(sets) - self._link_type_settable())
            if bad:
                raise ValueError(f"link_type_updates for {u['code']}: {', '.join(bad)} cannot be changed by a pack")
            from psycopg import sql
            s.q(sql.SQL("update ul.link_type set {} where tenant_id = ul.t() and application_id = %s and code = %s").format(
                    sql.SQL(', ').join(sql.SQL('{} = %s').format(sql.Identifier(k)) for k in sets)),
                (*sets.values(), self.app, u['code']))
            self._n('link_type_updates')
        for tr in pack.get('trees', []):
            self._tree(tr['type'], tr['tree'], None)
        # decision 177: the tree each model reads a dimension through, needed once a dimension has two or more trees
        for x in pack.get('model_trees', []):
            mid = s.one("select model_id from ul.model where tenant_id = ul.t() and application_id = %s and code = %s", (self.app, x['model']))
            did = s.one("select dim_id from ul.dim where tenant_id = ul.t() and application_id = %s and code = %s", (self.app, x['dim']))
            if mid is None or did is None:
                raise ValueError(f"model_trees: no model {x['model']} or dimension {x['dim']}")
            if s.one("select 1 from ul.model_dimension where tenant_id = ul.t() and model_id = %s and dim_id = %s and tx_to is null", (mid, did)):
                continue
            s.q("""insert into ul.model_dimension (tenant_id, model_id, application_id, dim_id, link_type_id, valid, tx_from)
                   values (ul.t(), %s, %s, %s, ul.lt(%s, %s), '(,)', %s)""", (mid, self.app, did, self.app, x['tree'], self.tx))
            self._n('model_trees')
        # decisions 188 and 194: per measure and qualifier, its requirement and the level a plan may be entered at
        for x in pack.get('measure_qualifiers', []):
            aid = self.member('Account', x['measure'])
            did = s.one("select dim_id from ul.dim where tenant_id = ul.t() and application_id = %s and code = %s", (self.app, x['dim']))
            if did is None:
                raise ValueError(f"measure_qualifiers: no dimension {x['dim']}")
            s.q("update ul.measure_qualifier set tx_to = %s where tenant_id = ul.t() and measure_id = %s and dim_id = %s and tx_to is null",
                (self.tx, aid, did))
            s.q("""insert into ul.measure_qualifier (tenant_id, measure_id, dim_id, requirement, input_level, source, tx_from)
                   values (ul.t(), %s, %s, %s, %s, %s, %s)""", (aid, did, x.get('requirement', 'optional'), x.get('input_level', 0),
                                                       x.get('source', 'customer'), self.tx))
            self._n('measure_qualifiers')
        for l in pack.get('links', []):
            self.link(l)
        # decision 75: what each component model holds (input, calc, receives); declared once, closed and re-declared to change
        # decision 79: the systems files come from (an ERP, a file drop); staging names one
        for x in pack.get('external_systems', []):
            if not s.one("select 1 from ul.external_system where tenant_id = ul.t() and code = %s", (x['code'],)):
                s.q("insert into ul.external_system (tenant_id, system_id, code, kind, direction) values (ul.t(), %s, %s, %s, %s)",
                    (self.next_id('external_system', 'system_id'), x['code'], x['kind'], x.get('direction', 'in')))
                self._n('external_systems')
        for mcode, by_role in pack.get('model_accounts', {}).items():
            mid = s.one("select model_id from ul.model where tenant_id = ul.t() and application_id = %s and code = %s", (self.app, mcode))
            for role, accs in by_role.items():
                for a in accs:
                    aid = self.member('Account', a)
                    if s.one("select 1 from ul.model_account where tenant_id = ul.t() and model_id = %s and account_id = %s and tx_to is null", (mid, aid)):
                        continue
                    s.q("insert into ul.model_account (tenant_id, model_id, account_id, role, tx_from) values (ul.t(), %s, %s, %s, %s)",
                        (mid, aid, role, self.tx))
                    self._n('model_accounts')
        for d in pack.get('definitions', []):
            self._definition(d)
        # decision 202: meaning cards (a measure by dim and code, a qualifier by dimension); a card that says the same is left
        for card in pack.get('meanings', []):
            if self.cs and 'code' in card and not self._exists(card['dim'], card['code']):
                self._stage('meaning', 'set', {'dim': card['dim'], 'code': card['code']},
                            dict(description=card['description'], synonyms=card.get('synonyms', []), owner=card.get('owner'), example=card.get('example')))
                continue
            kind, oid = (('member', self.member(card['dim'], card['code'])) if 'code' in card else
                         ('dim', s.one("select dim_id from ul.dim where tenant_id = ul.t() and application_id = %s and code = %s", (self.app, card['dimension']))))
            body = (card['description'], card.get('synonyms', []), card.get('owner'), card.get('example'))
            now = s.q("select description, synonyms, owner, example from ul.meaning where tenant_id = ul.t() and kind = %s and object_id = %s and tx_to is null",
                      (kind, oid))
            if now and tuple(now[0]) == body:
                continue
            if self.cs:
                self._stage('meaning', 'set', {'dim': card['dim'], 'code': card['code']} if 'code' in card else {'dimension': card['dimension']},
                            dict(description=body[0], synonyms=body[1], owner=body[2], example=body[3]))
                continue
            s.q("select ul.meaning_set(%s, %s, %s, %s, %s, %s, %s)", (kind, oid, *body, self.tx))
            self._n('meanings')
        for r in ([] if self.upgrading else pack.get('rates', [])):
            self.rate(*r)               # rates and states are data the pack seeded once; an upgrade leaves them alone
        for st in ([] if self.upgrading else pack.get('states', [])):
            s.q("select ul.set_state(%s, %s, %s, %s)", (self.member(st['dim'], st['code']), st['state'], st['from'], self.actor))
        if self.cs:
            s.q("select ul.cs_submit(%s)", (self.cs,))
            self.counts['change_set'] = str(self.cs)
        elif self.tx and s.one("""select 1 from ul.attr_definition a join ul.dim d on d.tenant_id = a.tenant_id and d.dim_id = a.dim_id
                                 where a.tenant_id = ul.t() and d.application_id = %s and a.source = 'inherit' limit 1""", (self.app,)):
            # decision 214: written directly before go-live, inherited values resolve here (a change set resolves at apply)
            self.counts['resolved'] = s.one("select ul.attr_resolve_all(%s, null, %s)", (self.app, self.tx))
        return self.counts

    def _stage(self, kind, op, key, after=None):
        """Catalogue step C4: one item of the pack's change set, with the pack as its evidence."""
        self.s.q("select ul.ci_stage(%s, %s, %s, %s, %s, null, %s, %s)",
                 (self.cs, kind, op, json.dumps(key), json.dumps(after) if after is not None else None, self.actor, json.dumps(self.evidence)))
        self._n('items')

    def _link_type_settable(self):
        """The operational settings of a link type a pack may move (decision 105); what a type means (its dims,
        semantic, weights, cycles, purpose, owner) is never changed by a pack. The table's triggers still judge the values."""
        return {'observed', 'change_control', 'max_per_from', 'min_per_from', 'max_per_to', 'sensitivity', 'effects', 'input_check'}

    def _member(self, dim_code, m):
        did = self.dim(dim_code)
        # decision 101: a way of rolling up that no reader honours is refused rather than silently summed. Decision 133:
        # ledger.pivot folds sum, avg, min, max, none and recalc; first and last wait for members to have an order
        agg_ok = ('sum', 'avg', 'min', 'max', 'none', 'recalc')
        if m.get('agg', 'sum') not in agg_ok:
            raise ValueError(f"member {dim_code}.{m['code']}: aggregation {m['agg']!r} is not supported yet ({', '.join(agg_ok)})")
        for dc, op in m.get('agg_by', {}).items():
            if op not in agg_ok:
                raise ValueError(f"member {dim_code}.{m['code']}: aggregation {op!r} over {dc} is not supported yet ({', '.join(agg_ok)})")
        old = self.s.q("""select ul.member_prop(m.member_id, 'measure_type'), ul.member_prop(m.member_id, 'default_rollup'),
                          ul.member_prop(m.member_id, 'default_unit') from ul.member m where m.tenant_id = ul.t() and m.dim_id = %s and m.code = %s""", (did, m['code']))
        if old:
            # decision 101: declaring a member again is fine only when it says the same; a different declaration was
            # ignored silently before (a pack meant to change it, and nothing changed)
            measure, agg, unit = old[0]
            diff = [k for k, a, b in (('agg', m.get('agg', agg), agg), ('unit', m.get('unit', unit), unit),
                                      ('measure', m.get('measure', measure), measure)) if a != b]
            if diff:
                raise ValueError(f"member {dim_code}.{m['code']} is already declared with another {', '.join(diff)}; "
                                 'a pack extends and never edits (change it through a change set)')
            return
        mid = self.next_id('member', 'member_id')
        unit = self.unit(m['unit']) if 'unit' in m else None
        measure = m.get('measure', 'money' if dim_code == 'Account' and m.get('class') not in (None, 'statistical') else ('count' if m.get('class') == 'statistical' else 'none'))
        if measure in ('count', 'quantity') and unit is None and dim_code == 'Account':
            unit = self.unit('EA')
        if self.cs:
            self._stage_member(dim_code, m, measure, unit)
            return
        self.s.q("insert into ul.member (tenant_id, member_id, dim_id, code, measure_type, default_unit_id, agg_op, created_tx) values (ul.t(), %s, %s, %s, %s, %s, %s, %s)",
                 (mid, did, m['code'], measure, unit, m.get('agg', 'sum'), self.tx))
        self._n('members')
        if m.get('class') in STATEMENT:
            cls = m['class']
            rate = m.get('rate') or {'asset': 'closing', 'liability': 'closing', 'equity': 'historical', 'revenue': 'average',
                                     'expense': 'average', 'statistical': None}[cls]
            tb = 'flow' if cls in ('revenue', 'expense') else ('last' if cls != 'statistical' else m.get('time', 'last'))
            self.s.q("""insert into ul.account_class (tenant_id, account_id, statement_class, time_balance, rate_type, cf_category, consol_role, ic_flag, normal_sign, valid, tx_from)
                        values (ul.t(), %s, %s, %s, %s, %s, %s, %s, %s, '(,)', %s)""",
                     (mid, cls, tb, rate, m.get('cf'), m.get('role', 'none'), m.get('role', 'none').startswith('ic_'),
                      1 if cls in ('asset', 'expense', 'statistical') else -1, self.tx))
        for k, v in m.get('attrs', {}).items():
            aid = self.s.one("select attr_id from ul.attr_definition where tenant_id = ul.t() and dim_id = %s and code = %s", (did, k))
            # a dated value is a list of {value, from, to}: a label that changes on a date (decision 184)
            for x in (v if isinstance(v, list) and v and isinstance(v[0], dict) and 'value' in v[0] else [{'value': v}]):
                self.s.q("insert into ul.member_attr (tenant_id, member_id, attr_id, value, valid, tx_from) values (ul.t(), %s, %s, %s, daterange(%s, %s), %s)",
                         (mid, aid, json.dumps(x['value']), x.get('from'), x.get('to'), self.tx))
        if 'state' in m:
            self.s.q("insert into ul.member_state values (ul.t(), %s, %s, '(,)', %s)", (mid, m['state'], self.tx))
        for dc, op in m.get('agg_by', {}).items():     # decision 133: rolled up differently along one dimension
            self.s.q("insert into ul.agg_override (tenant_id, member_id, dim_id, op, valid, tx_from) values (ul.t(), %s, %s, %s, '(,)', %s)",
                     (mid, self.dim(dc), op, self.tx))

    def _exists(self, dim_code, code):
        return self.s.one("select 1 from ul.member where tenant_id = ul.t() and dim_id = %s and code = %s", (self.dim(dim_code), code)) is not None

    def _stage_member(self, dim_code, m, measure, unit):
        """Catalogue step C4: a new member of a live tenant's pack, with its class, state and attributes, as items."""
        if m.get('agg_by'):
            raise ValueError(f"member {dim_code}.{m['code']}: a rollup by dimension is not staged in a change set yet")
        if self.s.one("""select 1 from ul.change_item where tenant_id = ul.t() and change_set_id = %s and kind = 'member'
                         and object_key = %s::jsonb""", (self.cs, json.dumps({'dim': dim_code, 'code': m['code']}))):
            return                   # declared again in the same pack (its tree names it): staged once
        after = dict(measure_type=measure, default_rollup=m.get('agg', 'sum'))
        if unit is not None:
            after['default_unit'] = self.s.one("select code from ul.unit where tenant_id = ul.t() and unit_id = %s", (unit,))
        if 'state' in m:
            after['state'] = m['state']
        if m.get('class') in STATEMENT:
            cls = m['class']
            after.update(statement_class=cls,
                         time_balance='flow' if cls in ('revenue', 'expense') else ('last' if cls != 'statistical' else m.get('time', 'last')),
                         rate_type=m.get('rate') or {'asset': 'closing', 'liability': 'closing', 'equity': 'historical', 'revenue': 'average',
                                                     'expense': 'average', 'statistical': None}[cls],
                         cf_category=m.get('cf'), consol_role=m.get('role', 'none'), normal_sign=1 if cls in ('asset', 'expense', 'statistical') else -1)
        self._stage('member', 'add', {'dim': dim_code, 'code': m['code']}, after)
        for k, v in m.get('attrs', {}).items():
            self._stage('attribute', 'set', {'dim': dim_code, 'code': m['code'], 'attr': k}, {'value': v})

    UPGRADABLE = ('min_per_from', 'sensitivity', 'observed', 'effects', 'purpose', 'change_control', 'input_check')

    def _link_type(self, lt):
        if self.vendor:
            lt = dict(lt, owner='vendor')
            old = self.s.q("select code, min_per_from, sensitivity, observed, effects, purpose, change_control, input_check from ul.link_type where tenant_id = ul.t() and application_id = %s and code = %s",
                           (self.app, lt['code']))
            if old:                  # an upgrade: only the settings a declared type may change, and only if they differ
                o = dict(zip(('code',) + self.UPGRADABLE, old[0]))
                sets = {k: lt[k] for k in self.UPGRADABLE if k in lt and lt[k] != o[k] and not (k == 'effects' and sorted(lt[k]) == sorted(o[k] or []))}
                if sets:
                    vals = [json.dumps(v) if k == 'observed' else v for k, v in sets.items()]
                    self.s.q("update ul.link_type set " + ', '.join(f"{k} = %s" for k in sets) + " where tenant_id = ul.t() and application_id = %s and code = %s",
                             (*vals, self.app, lt['code']))
                    self._n('link_type_upgrades')
                return
        fd = self.dim(lt['from']) if lt.get('from_kind', 'member') == 'member' else None
        td = self.dim(lt['to']) if lt.get('to_kind', 'member') == 'member' else None
        self.s.q("""insert into ul.link_type (tenant_id, link_type_id, application_id, code, semantic, purpose, from_kind, to_kind, from_dim_id, to_dim_id,
                      qualifier_dim_id, max_per_from, min_per_from, max_per_to, weights, cycles, sensitivity, owner, props_required, observed, effects,
                      change_control, driver_account_id, numeric_props, created_tx, vendor_pack, input_check, derived_attrs)
                    values (ul.t(), %s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s)""",
                 (self.next_id('link_type', 'link_type_id'), self.app, lt['code'], lt['semantic'], lt.get('purpose'),
                  lt.get('from_kind', 'member'), lt.get('to_kind', 'member'), fd, td,
                  self.dim(lt['qualifier']) if lt.get('qualifier') else None,
                  lt.get('max_per_from', 1 if lt['semantic'] in ('hierarchy', 'mapping', 'equivalence') else None),
                  lt.get('min_per_from', 0), lt.get('max_per_to'), lt.get('weights'), lt.get('cycles'),
                  lt.get('sensitivity', 'none'), lt.get('owner', 'tenant'), lt.get('props_required', []),
                  json.dumps(lt['observed']) if 'observed' in lt else None, lt.get('effects', []),
                  lt.get('change_control', 'free'), self.member('Account', lt['driver_account']) if lt.get('driver_account') else None,
                  lt.get('numeric_props', []), self.tx, self.vendor, lt.get('input_check', 'auto'),
                  lt.get('derived_attrs')))   # decision 182: a tree computed from list attributes, the top first
        self._n('link_types')

    def _tree(self, type_code, tree, parent):
        lt = self.link_type(type_code)
        dcode = self.dim_code(lt[1])
        for code, sub in tree.items():
            self._member(dcode, {'code': code})
            if parent is not None:
                self.link({'type': type_code, 'from': code, 'to': parent})
            if isinstance(sub, dict):
                self._tree(type_code, sub, code)
            elif isinstance(sub, (list, tuple)):
                for leaf in sub:
                    self._member(dcode, {'code': leaf})
                    self.link({'type': type_code, 'from': leaf, 'to': code})

    def definition_id(self, code):
        r = self.s.one("""select definition_id from ul.definition where tenant_id = ul.t() and application_id = %s and code = %s
                          and status = 'active' and tx_to is null order by version desc limit 1""", (self.app, code))
        if r is None:
            raise KeyError(f'no active definition {code}')
        return r

    def link(self, l, tx=None):
        if self.upgrading and self._link_exists(l):
            return                   # an upgrade re-declares the pack's own trees and links: those already there stay
        lt = self.link_type(l['type'])
        ltid, fd, td, qd, to_kind, from_kind = lt
        if self.cs:                  # catalogue step C4: a link between members named by codes, as an item
            if from_kind != 'member' or to_kind != 'member' or l.get('qualifier'):
                raise ValueError(f"link {l['type']}: only a link between two members is staged in a change set yet")
            self._stage('link', 'add', {'type': l['type'], 'from': l['from'], 'to': l['to']},
                        {k: v for k, v in dict(weight=l.get('weight'), props=l.get('props'), **{'from': l.get('from_date'), 'to': l.get('to_date')}).items() if v is not None})
            return
        f = self.member(self.dim_code(fd), l['from']) if from_kind == 'member' else None
        f_d = self.definition_id(l['from']) if from_kind == 'definition' else None
        to_m = self.member(self.dim_code(td), l['to']) if to_kind == 'member' else None
        to_p = self.principal(l['to']) if to_kind == 'principal' else None
        to_d = self.definition_id(l['to']) if to_kind == 'definition' else None
        q = self.member(self.dim_code(qd), l['qualifier']) if l.get('qualifier') else None
        self.s.q("""insert into ul.link (tenant_id, link_type_id, from_member_id, from_definition_id, qualifier_member_id, to_member_id, to_principal_id,
                                        to_definition_id, weight, props, valid, tx_from)
                    values (ul.t(), %s, %s, %s, %s, %s, %s, %s, %s, %s, daterange(%s, %s), %s)""",
                 (ltid, f, f_d, q, to_m, to_p, to_d, l.get('weight', 1), json.dumps(l.get('props', {})), l.get('from_date'), l.get('to_date'), tx or self.tx))
        self._n('links')

    def _link_exists(self, l):
        lt = self.link_type(l['type'])
        ltid, fd, td, qd, to_kind, from_kind = lt
        if from_kind != 'member' or to_kind != 'member':
            return False
        return bool(self.s.one("""select 1 from ul.link where tenant_id = ul.t() and link_type_id = %s and from_member_id = %s and to_member_id = %s
                                 and tx_to is null and change_set_id is null""",
                              (ltid, self.member(self.dim_code(fd), l['from']), self.member(self.dim_code(td), l['to']))))

    def _definition(self, d):
        if d.get('lang') == 'ulr':
            d = self._compile(d)
        body = {k: v for k, v in d.items() if k not in ('kind', 'code')}
        version = 1
        if self.promoting:
            old = self.s.q("""select definition_id, version from ul.definition where tenant_id = ul.t() and application_id = %s and kind = %s
                              and code = %s and status = 'active' and tx_to is null""", (self.app, d['kind'], d['code']))
            if old:
                self.s.q("update ul.definition set tx_to = %s where tenant_id = ul.t() and definition_id = %s", (self.tx, old[0][0]))
                version = old[0][1] + 1
                self._n('definitions_replaced')
        if self.vendor:
            body['owner'] = 'vendor'
            old = self.s.q("""select definition_id, version, body from ul.definition where tenant_id = ul.t() and application_id = %s and kind = %s
                              and code = %s and status = 'active' and tx_to is null""", (self.app, d['kind'], d['code']))
            if old:
                if old[0][2] == json.loads(json.dumps(body)):
                    return               # an upgrade that leaves this definition as it was
                self.s.q("update ul.definition set tx_to = %s where tenant_id = ul.t() and definition_id = %s", (self.tx, old[0][0]))
                version = old[0][1] + 1
                self._n('definition_upgrades')
        mid = self.s.one("select model_id from ul.model where tenant_id = ul.t() and application_id = %s and code = %s", (self.app, d['model'])) if d.get('lang') == 'ulr' else None
        self.s.q("""insert into ul.definition (tenant_id, definition_id, kind, code, version, status, owner, application_id, model_id, schema_version, body, tx_from, vendor_pack)
                    values (ul.t(), gen_random_uuid(), %s, %s, %s, 'draft', %s, %s, %s, 1, %s, %s, %s)""",
                 (d['kind'], d['code'], version, 'vendor' if self.vendor else ('tenant' if self.promoting else d.get('owner', 'tenant')), self.app, mid,
                  json.dumps(body), self.tx, self.vendor))
        self._refs(d)       # references are written while the definition is a draft; an active one's never change
        if self.cs:         # catalogue step C4: the draft stays a draft; its activation is an item of the change set
            self._stage('definition', 'activate', {'kind': d['kind'], 'code': d['code']}, {'version': version})
            return
        self.s.q("update ul.definition set status = 'active', activated_tx = %s where tenant_id = ul.t() and code = %s and kind = %s and status = 'draft'",
                 (self.tx, d['code'], d['kind']))
        self._n('definitions')

    # what a definition's body names, written to definition_ref so impact preview, the rule graph and lineage can
    # find every definition a change reaches. Keys are the pack format's, the same for every company.
    REF_LINK_TYPES = {'link_type': 'uses', 'left': 'reads', 'right': 'reads', 'roles': 'reads'}
    REF_ACCOUNTS = {'exclude_accounts': 'filter', 'accounts': 'filter', 'in_account': 'writes_to', 'out_account': 'writes_to',
                    'driver_account': 'reads'}

    def _refs(self, d):
        did = self.s.one("select definition_id from ul.definition where tenant_id = ul.t() and code = %s and kind = %s and status = 'draft'",
                         (d['code'], d['kind']))
        rows = []
        for i, code in enumerate(d.get('inputs', [])):
            rows.append((f'$.inputs[{i}]', 'reads', self.definition_id(code), None, None))
        for k, role in self.REF_LINK_TYPES.items():
            vals = d.get(k)
            for i, code in enumerate(vals if isinstance(vals, list) else ([vals] if vals else [])):
                rows.append((f'$.{k}[{i}]' if isinstance(vals, list) else f'$.{k}', role, None, None, self.link_type(code)[0]))
        for k, role in self.REF_ACCOUNTS.items():
            vals = d.get(k)
            for i, code in enumerate(vals if isinstance(vals, list) else ([vals] if vals else [])):
                rows.append((f'$.{k}[{i}]' if isinstance(vals, list) else f'$.{k}', role, None, self.member('Account', code), None))
        for path, role, to_d, to_m, to_lt in rows:
            self.s.q("""insert into ul.definition_ref (tenant_id, definition_id, path, ref_role, to_definition_id, to_member_id, to_link_type_id)
                          values (ul.t(), %s, %s, %s, %s, %s, %s)""", (did, path, role, to_d, to_m, to_lt))
        # decision 76: a compiled rule or contract names the (model, account) cells it reads and writes; the rule graph
        # (ul.rule_graph) orders definitions by them, and its cycle check refuses a loop between rules and contracts
        c = d.get('compiled')
        if c:
            tg = [c['target']] if isinstance(c['target'], dict) else c['target']
            for base, role, items in (('reads', 'reads', c['reads']), ('target', 'target', tg)):
                for i, r in enumerate(items):
                    self.s.q("""insert into ul.definition_ref (tenant_id, definition_id, path, ref_role, to_member_id) values (ul.t(), %s, %s, %s, %s)""",
                             (did, f'$.{base}[{i}].account', role, self.member('Account', r['account'])))
                    self.s.q("""insert into ul.definition_ref (tenant_id, definition_id, path, ref_role, to_model_id)
                                  values (ul.t(), %s, %s, %s, (select model_id from ul.model where tenant_id = ul.t() and application_id = %s and code = %s))""",
                             (did, f'$.{base}[{i}].model', role, self.app, r['model']))
            for i, g in enumerate(c.get('grains', [])):
                if g['link_type']:
                    self.s.q("""insert into ul.definition_ref (tenant_id, definition_id, path, ref_role, to_link_type_id) values (ul.t(), %s, %s, 'uses', %s)""",
                             (did, f'$.grains[{i}].link_type', self.link_type(g['link_type'])[0]))
            self._n('definition_refs', 2 * (len(c['reads']) + len(tg)))
        if rows:
            self._n('definition_refs', len(rows))

    def _compile(self, d):
        """A rule or contract written in the rule language: compiled against this tenant's catalog (types, dimensions,
        members, what each model holds). A rule that does not compile is refused with its line and column."""
        from .rules import Catalog, compile_source
        out = compile_source(d['source'], Catalog(self.s, self.app))
        if len(out) != 1 or out[0]['code'] != d['code'] or out[0]['kind'] != d['kind']:
            raise ValueError(f"definition {d['kind']} {d['code']}: its source must hold exactly that {d['kind'].replace('model_', '')}")
        return dict(out[0], **{k: v for k, v in d.items() if k not in ('source', 'lang')})

    def rate(self, from_cur, period_label, closing, average):
        rs = self.s.one("select scenario_id from ul.scenario where tenant_id = ul.t() and purpose = 'rate_set' limit 1")
        pid = self.s.one("select period_id from ul.period where tenant_id = ul.t() and label = %s", (period_label,))
        for typ, v in (('closing', closing), ('average', average)):
            self.s.q("insert into ul.rate (tenant_id, rate_scenario_id, from_unit_id, to_unit_id, period_id, rate_type, value, tx_from) values (ul.t(), %s, %s, %s, %s, %s, %s, %s)",
                     (rs, self.unit(from_cur), self.s.one("select reporting_unit_id from ul.application where tenant_id = ul.t() and application_id = %s", (self.app,)),
                      pid, typ, v, self.tx))


class Stager:
    """Decision 79: a file staged as it arrived, transformed in recorded steps, posted only when every row is accounted for
    and the lines add up to the file's control totals. Steps are functions on a line's values; each step names the
    transform definition that ran it. A line is a dict of codes ending as a ledger line (scenario, period, entity,
    account, flow, dims, amount, unit); the source rows behind it are kept, so lineage runs claim -> file row."""

    def __init__(self, s: Session, actor, system, contract, app=1):
        self.s, self.actor, self.app = s, actor, app
        self.system = s.one("select system_id from ul.external_system where tenant_id = ul.t() and code = %s", (system,))
        self.contract = s.one("""select definition_id from ul.definition where tenant_id = ul.t() and kind = 'data_contract' and code = %s
                                 and status = 'active' and tx_to is null""", (contract,))
        if self.system is None or self.contract is None:
            raise KeyError(f'no external system {system} or data contract {contract}')
        self.steps = []
        self.lines = []

    def stage(self, file_name, rows, control_totals, file_bytes=None):
        import hashlib
        raw = file_bytes if file_bytes is not None else json.dumps(rows, sort_keys=True, default=str).encode()
        self.file_hash = hashlib.sha256(raw).digest()
        self.id = self.s.one("select gen_random_uuid()")
        self.tx = self.s.begin(self.actor, 'load', 'stage ' + file_name)
        self.s.q("""insert into ul.staging_batch (tenant_id, staging_id, system_id, contract_id, file_name, file_hash, row_count, control_totals, staged_by, tx)
                     values (ul.t(), %s, %s, %s, %s, %s, %s, %s, %s, %s)""",
                 (self.id, self.system, self.contract, file_name, self.file_hash, len(rows), json.dumps(control_totals), self.actor, self.tx))
        self.s.q("""insert into ul.staging_row (tenant_id, staging_id, row_no, raw) select ul.t(), %s, r.n, r.v
                     from jsonb_array_elements(%s::jsonb) with ordinality r(v, n)""", (self.id, json.dumps(rows, default=str)))
        self.lines = [dict(rows=[i + 1], v=dict(r), steps=[], dropped=None) for i, r in enumerate(rows)]
        return self.id

    def _transform(self, code):
        return self.s.one("""select definition_id from ul.definition where tenant_id = ul.t() and kind = 'transform' and code = %s
                              and status = 'active' and tx_to is null""", (code,))

    @staticmethod
    def _totals(lines):
        t = {}
        for l in lines:
            if l['dropped'] is None and 'amount' in l['v'] and l['v'].get('unit'):
                t[l['v']['unit']] = t.get(l['v']['unit'], 0) + int(l['v']['amount'])
        return t

    def step(self, kind, transform, fn, detail=None):
        """fn(values) returns new values, or a string: the reason the line is dropped (filter). An exception names the row."""
        no = len(self.steps) + 1
        tid = self._transform(transform)
        if tid is None:
            raise KeyError(f'no transform {transform}')
        live = [l for l in self.lines if l['dropped'] is None]
        t_in = self._totals(self.lines)
        for l in live:
            try:
                out = fn(dict(l['v']))
            except Exception as x:
                raise ValueError(f'step {no} ({kind}, {transform}) on source row {l["rows"]}: {x}')
            if isinstance(out, str):
                l['dropped'] = out
            elif out != l['v']:
                l['v'] = out
            l['steps'].append(no)
        self.steps.append((no, kind, tid, detail or {}, len(live), sum(1 for l in self.lines if l['dropped'] is None), t_in, self._totals(self.lines)))
        return no

    def aggregate(self, transform, keys):
        """Lines with equal values on keys are added into one; the new line names every source row behind it."""
        no = len(self.steps) + 1
        tid = self._transform(transform)
        live = [l for l in self.lines if l['dropped'] is None]
        t_in = self._totals(self.lines)
        groups = {}
        for l in live:
            k = json.dumps([l['v'].get(x) for x in keys], sort_keys=True, default=str)
            if k not in groups:
                groups[k] = dict(rows=list(l['rows']), v=dict(l['v']), steps=sorted(set(l['steps'] + [no])), dropped=None)
            else:
                g = groups[k]
                g['rows'] += l['rows']
                g['v']['amount'] = int(g['v']['amount']) + int(l['v']['amount'])
                g['steps'] = sorted(set(g['steps'] + l['steps']))
        self.lines = [l for l in self.lines if l['dropped'] is not None] + list(groups.values())
        self.steps.append((no, 'aggregate', tid, {'keys': keys}, len(live), len(groups), t_in, self._totals(self.lines)))
        return no

    def map_field(self, transform, field, dim, target=None, date=None, prefix=''):
        """Map a source field through the one mapping table (inbound, this system), into target (default: the dimension)."""
        cache = {}

        def fn(v):
            code = v.get(field)
            if code in (None, ''):
                v.pop(field, None)
                return v
            if code not in cache:
                # decision 218: the mapping table first, then the source's own keys (its label set, the crosswalk)
                cache[code] = self.s.one("""select m.code from ul.member m where m.tenant_id = ul.t()
                                            and m.member_id = ul.map_inbound_member(%s, %s, %s, %s, %s)""", (self.system, field, dim, str(code), date or '2026-12-31'))
            if cache[code] is None:
                raise KeyError(f'{field} {code} has no inbound mapping')
            v.pop(field)
            if target and target.startswith('dims.'):
                v.setdefault('dims', {})[target[5:]] = cache[code]
            else:
                v[target or dim] = cache[code]
            return v
        return self.step('map', transform, fn, dict(field=field, dimension=dim, via='ul.mapping inbound, then the source keys'))

    def finish(self):
        rows = []
        for i, l in enumerate(self.lines, 1):
            v = l['v']
            line = {k: v[k] for k in ('scenario', 'period', 'entity', 'account', 'flow', 'origin', 'counterparty', 'book', 'dims', 'amount', 'unit', 'model')
                    if k in v and v[k] not in (None, {})} if ('amount' in v) else None
            if line is not None and l['dropped'] is not None:
                line = dict(source_unit=v.get('unit'), amount=int(v['amount']))
            rows.append(dict(n=i, r=l['rows'], s=l['steps'], line=line, d=l['dropped']))
        for no, kind, tid, detail, rin, rout, tin, tout in self.steps:
            self.s.q("""insert into ul.staging_step (tenant_id, staging_id, step_no, kind, transform_id, detail, rows_in, rows_out, totals_in, totals_out)
                         values (ul.t(), %s, %s, %s, %s, %s, %s, %s, %s, %s)""",
                     (self.id, no, kind, tid, json.dumps(detail), rin, rout, json.dumps(tin), json.dumps(tout)))
        self.s.q("""insert into ul.staging_line (tenant_id, staging_id, line_no, source_rows, steps, line, dropped)
                     select ul.t(), %s, x.n, array(select jsonb_array_elements_text(x.r)::int), array(select jsonb_array_elements_text(x.s)::int), x.line, x.d
                     from jsonb_to_recordset(%s) x(n int, r jsonb, s jsonb, line jsonb, d text)""", (self.id, json.dumps(rows, default=str)))
        return len(rows)

    def post(self):
        return self.s.one("select ul.stage_post(%s, %s)", (self.id, self.actor))


# ------------------------------------------------------------------------------------------- decision 80: promotion
PROMOTED_KINDS = ('rule', 'model_contract', 'check', 'allocation', 'transform', 'data_contract', 'grid', 'workflow', 'rolling_forecast',
                  'materiality', 'spread_profile', 'consolidation_settings', 'control', 'export', 'form', 'report', 'variance')


def _catalog(s, app=1):
    defs = {}
    for k, c, v, b in s.q("""select kind, code, version, body from ul.definition where tenant_id = ul.t() and application_id = %s and status = 'active'
                             and tx_to is null and kind = any(%s)""", (app, list(PROMOTED_KINDS))):
        defs[(k, c)] = (v, b)
    ma = {(m, a, r) for m, a, r in s.q("""select mo.code, x.code, ma.role from ul.model_account ma join ul.model mo on mo.tenant_id = ma.tenant_id
                                          and mo.model_id = ma.model_id join ul.member x on x.tenant_id = ma.tenant_id and x.member_id = ma.account_id
                                          where ma.tenant_id = ul.t() and ma.tx_to is null""")}
    return defs, ma


def _portable(kind, code, body):
    """A definition by code only: a rule or contract travels as its source text and is compiled again in the target."""
    if body.get('lang') == 'ulr':
        return dict(kind=kind, code=code, lang='ulr', source=body['source'])
    return dict(kind=kind, code=code, **{k: v for k, v in body.items() if k != 'owner'})


def _same(a, b):
    if a.get('lang') == 'ulr' or b.get('lang') == 'ulr':
        return a.get('source_sha256') == b.get('source_sha256')
    strip = lambda x: {k: v for k, v in x.items() if k != 'owner'}
    return strip(a) == strip(b)


def build_package(src, dst, app=1):
    """The package from src to dst: what src has that dst lacks or has otherwise (by code), as a pack, and its diff."""
    import difflib
    sd, sm = _catalog(src, app)
    dd, dm = _catalog(dst, app)
    defs, diff = [], []
    for (k, c), (v, b) in sorted(sd.items()):
        if (k, c) not in dd:
            defs.append(_portable(k, c, b)); diff.append(dict(kind=k, code=c, change='added', source_version=v))
        elif not _same(b, dd[(k, c)][1]):
            defs.append(_portable(k, c, b))
            item = dict(kind=k, code=c, change='changed', source_version=v, target_version=dd[(k, c)][0])
            if b.get('lang') == 'ulr':
                item['source_diff'] = [l for l in difflib.unified_diff(dd[(k, c)][1]['source'].split('\n'), b['source'].split('\n'), lineterm='', n=0)
                                       if not l.startswith(('---', '+++'))]
            diff.append(item)
    for (k, c) in sorted(set(dd) - set(sd)):
        diff.append(dict(kind=k, code=c, change='only in the target (left as it is)'))
    ma_new = sorted(sm - dm)
    accounts = set()
    for d in defs:
        if d.get('lang') == 'ulr':
            for m in re.findall(r'[A-Za-z_][A-Za-z_0-9]*', d['source']):
                accounts.add(m)
    accounts |= {a for m, a, r in ma_new}
    dst_acc = {c for (c,) in dst.q("""select m.code from ul.member m join ul.dim d on d.tenant_id = m.tenant_id and d.dim_id = m.dim_id
                                     where m.tenant_id = ul.t() and d.role = 'account'""")}
    members, links = [], []
    for code, cls, measure, unit, tb, agg, cf, role, parent in src.q("""
          select m.code, ac.statement_class, ul.member_prop(m.member_id, 'measure_type'), ul.member_prop(m.member_id, 'default_unit'),
                 ac.time_balance, ul.member_prop(m.member_id, 'default_rollup'), ac.cf_category, ac.consol_role,
                 (select p.code from ul.link l join ul.member p on p.tenant_id = l.tenant_id and p.member_id = l.to_member_id
                  where l.tenant_id = m.tenant_id and l.from_member_id = m.member_id and l.link_type_id = ul.lt(1, 'account_rollup') and l.tx_to is null limit 1)
          from ul.member m join ul.dim d on d.tenant_id = m.tenant_id and d.dim_id = m.dim_id and d.role = 'account'
          left join ul.account_class ac on ac.tenant_id = m.tenant_id and ac.account_id = m.member_id and ac.tx_to is null
          where m.tenant_id = ul.t() and m.code = any(%s) order by m.code""", (sorted(accounts - dst_acc),)):
        spec = dict(code=code, **{k: v for k, v in dict(cls=cls, measure=measure, unit=unit, agg=agg, cf=cf, role=role if role != 'none' else None).items() if v})
        if 'cls' in spec:
            spec['class'] = spec.pop('cls')
        if tb == 'flow' and cls == 'statistical':
            spec['time'] = 'flow'
        members.append(spec)
        diff.append(dict(kind='account', code=code, change='added'))
        if parent:
            links.append(dict(type='account_rollup', **{'from': code, 'to': parent}))
    for m, a, r in ma_new:
        diff.append(dict(kind='model_account', code=f'{m}.{a}', change=f'added as {r}'))
    by = {}
    for m, a, r in ma_new:
        by.setdefault(m, {}).setdefault(r, []).append(a)
    pack = dict(definitions=defs)
    if members:
        pack['members'] = {'Account': members}
        pack['links'] = links
    if by:
        pack['model_accounts'] = by
    return pack, diff


def request_promotion(src, dst, requester, app=1):
    pack, diff = build_package(src, dst, app)
    src_env = src.one("select env from ul.tenant where tenant_id = ul.t()")
    dst_env = dst.one("select env from ul.tenant where tenant_id = ul.t()")
    tx = dst.begin(requester, 'promotion', 'promotion request')
    pid = dst.one("""insert into ul.promotion (tenant_id, promotion_id, package_sha256, source_tenant_id, source_env, target_env, package, diff, requested_by, requested_tx)
                      values (ul.t(), gen_random_uuid(), encode(sha256(convert_to(%s::jsonb::text, 'utf8')), 'hex'), %s, %s, %s, %s, %s, %s, %s)
                      returning promotion_id""", (json.dumps(pack), src.tenant, src_env, dst_env, json.dumps(pack), json.dumps(diff), requester, tx))
    dst.commit()
    return pid, diff


def approve_promotion(dst, promotion, approver):
    tx = dst.begin(approver, 'promotion', 'promotion approval')
    dst.q("update ul.promotion set status = 'approved', approved_by = %s, decided_tx = %s where tenant_id = ul.t() and promotion_id = %s", (approver, tx, promotion))
    dst.commit()


def apply_promotion(dst, promotion, actor, app=1):
    """Apply an approved package through the loader and reconcile it, in one transaction: either it is all there and
    reconciled, or nothing changed and the promotion is marked failed with the reason."""
    pack, = dst.q("select package from ul.promotion where tenant_id = ul.t() and promotion_id = %s", (promotion,))[0]
    try:
        L = Loader(dst, actor=actor)
        L.app = app
        L.apply(dict(pack, _promotion=True), 'promotion')
        defs, ma = _catalog(dst, app)
        bad = []
        for d in pack.get('definitions', []):
            got = defs.get((d['kind'], d['code']))
            want = _portable(d['kind'], d['code'], {k: v for k, v in d.items() if k not in ('kind', 'code')})
            if got is None or _portable(d['kind'], d['code'], got[1]) != want:
                bad.append(f"{d['kind']} {d['code']}")
        for m, by in pack.get('model_accounts', {}).items():
            for r, accs in by.items():
                bad += [f'{m}.{a}' for a in accs if (m, a, r) not in ma]
        dst.q("select count(*) from ul.rule_order(%s)", (app,))
        rec = dict(ok=not bad, definitions=len(pack.get('definitions', [])), different=bad, counts=L.counts)
        if bad:
            # decision 105: a promotion whose reconciliation lists differences is not applied; nothing it loaded stays
            raise ValueError('the promotion does not reconcile: ' + ', '.join(bad))
        dst.q("update ul.promotion set status = 'applied', reconcile = %s where tenant_id = ul.t() and promotion_id = %s", (json.dumps(rec, default=str), promotion))
        dst.commit()
        return rec
    except Exception as x:
        dst.rollback()
        msg = str(x).split('\n')[0]
        tx = dst.begin(actor, 'promotion', 'promotion failed')
        dst.q("update ul.promotion set status = 'failed', error = %s, decided_tx = coalesce(decided_tx, %s) where tenant_id = ul.t() and promotion_id = %s",
              (msg, tx, promotion))
        dst.commit()
        return dict(ok=False, error=msg)
