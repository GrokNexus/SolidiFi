"""The catalogue service (decision 200, metadata catalogue step C2).

Every Python reader asks here for the catalogue as known at its commit instead of reading the catalogue tables itself:
ul.catalogue_image_at gives the compiled image of the newest metadata commit at or before it, and this module keeps
each image it has read in memory, keyed by tenant, application and metadata commit, so a second reader at a commit
with no metadata change after it pays one small query. An image never changes once compiled (catalogue_image is
append only), so the cache needs no invalidation: a new metadata commit is a new key.
"""
import json
from collections import OrderedDict, defaultdict
from datetime import date

_CACHE = OrderedDict()
_MAX = 64


def _range_has(r, d):
    """Whether a daterange in PostgreSQL's text form ('[2026-01-01,)', '(,)', 'empty') holds date d."""
    if r == 'empty':
        return False
    lo, hi = r[1:-1].split(',')
    return (not lo or date.fromisoformat(lo) <= d) and (not hi or d < date.fromisoformat(hi))


class Image:
    """One compiled image. Members keep what they were created with; member_prop applies the dated changes."""

    def __init__(self, meta_tx, hash_, body):
        self.meta_tx, self.hash, self.body = meta_tx, bytes(hash_), body
        self.dims = {d[0]: dict(code=d[1], role=d[2], slot=d[3]) for d in body['dims']}
        self.units = {u[0]: dict(code=u[1], kind=u[2], scale=u[3]) for u in body['units']}
        self.unit_by_code = {u['code']: i for i, u in self.units.items()}
        self.members = {m[0]: dict(dim=m[1], code=m[2], measure_type=m[3], default_unit=self.units.get(m[4], {}).get('code'),
                                   default_rollup=m[5]) for m in body['members']}
        self.props = defaultdict(list)          # (member, prop) -> [(valid, value)]
        for mid, prop, valid, value in body['member_props']:
            self.props[(mid, prop)].append((valid, value))
        self.classes = defaultdict(list)        # account -> [(valid, row)]
        for a, valid, sc, tb, rt, cf, role, sign in body['account_classes']:
            self.classes[a].append((valid, dict(cls=sc, time_balance=tb, rate=rt, cf=cf, role=role, sign=sign)))

    def member_prop(self, member, prop, on=None):
        """A member's measure_type, default_unit or default_rollup valid on date `on` (today when None)."""
        on = on or date.today()
        for valid, value in self.props.get((member, prop), ()):
            if _range_has(valid, on):
                return value
        m = self.members.get(member)
        return m[prop] if m else None

    def account_classes(self, on=None):
        """{account: class row} valid on date `on`; with no date, each account's newest valid range (what Engine read
        from the current rows before C2)."""
        out = {}
        for a, rows in self.classes.items():
            hit = [r for v, r in rows if _range_has(v, on)] if on else [r for v, r in rows]
            if hit:
                out[a] = hit[-1]
        return out


def image(s, app=1, tx=None):
    """The catalogue image a reader at commit tx (None: now) reads."""
    meta = s.one("select ul.catalogue_last_change(%s, %s)", (app, tx))
    key = (str(s.tenant), app, meta)
    hit = _CACHE.get(key)
    if hit is not None:
        _CACHE.move_to_end(key)
        return hit
    meta_tx, h, body = s.q("select meta_tx, hash, body from ul.catalogue_image_at(%s, %s)", (app, tx))[0]
    img = Image(meta_tx, h, body if isinstance(body, dict) else json.loads(body))
    _CACHE[key] = img
    if len(_CACHE) > _MAX:
        _CACHE.popitem(last=False)
    return img


def clear():
    _CACHE.clear()
