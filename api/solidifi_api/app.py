"""Decision 131: the gateway. FastAPI over the ledger API, nothing else (ADR 0008).

Every request runs in one database transaction as the gateway's own login (a member of ledger_gateway): it signs a
token for the person signed in, naming that transaction (decision 110), calls ledger.assume once (decision 86), then
one ledger.* function, and commits. It never reads or writes ul.* and never computes a number of record: amounts come
back from the database as it gave them (integers in minor units, null kept as null). A refusal keeps the database's
message, its error code and the line or cell it names, so the screen can point at the cell.

Configuration is read from the environment only; no secret is ever in the repo or a log:
  SOLIDIFI_PG                 libpq connection string without a user (host, port, dbname), default host=/tmp port=5544
  SOLIDIFI_GATEWAY_LOGIN      the gateway's database login
  SOLIDIFI_GATEWAY_KEY_ID     the id of its row in ul.gateway_key
  SOLIDIFI_GATEWAY_SECRET     that key's secret, hex
  SOLIDIFI_SESSION_SECRET     hex, signs the session cookie
  SOLIDIFI_DEV_LOGINS         local development only: JSON {"Planner": "<login>", ...}; turns on POST /v1/dev/sign-in
  SOLIDIFI_WEB_DIST           optional: a built web/app folder served at /
"""
import base64, csv, datetime, hashlib, hmac, io, json, logging, os, re, time, uuid
from dataclasses import dataclass, field
from typing import Any, Optional, Union

import psycopg
from fastapi import Body, Depends, FastAPI, Query, Request, Response
from fastapi.responses import JSONResponse
from pydantic import BaseModel, Field

log = logging.getLogger('solidifi.gateway')
COOKIE = 'solidifi_session'
SESSION_LIFE = 8 * 3600
LINE = re.compile(r'\b(?:line|cell) (\d+)\b')


@dataclass
class Settings:
    pg: str = 'host=/tmp port=5544 dbname=lm'
    gateway_login: str = ''
    key_id: str = ''
    secret: bytes = b''
    session_secret: bytes = b''
    dev_logins: dict = field(default_factory=dict)
    web_dist: Optional[str] = None

    @classmethod
    def from_env(cls):
        e = os.environ
        return cls(pg=e.get('SOLIDIFI_PG', 'host=/tmp port=5544 dbname=lm'), gateway_login=e.get('SOLIDIFI_GATEWAY_LOGIN', ''),
                   key_id=e.get('SOLIDIFI_GATEWAY_KEY_ID', ''), secret=bytes.fromhex(e.get('SOLIDIFI_GATEWAY_SECRET', '')),
                   session_secret=bytes.fromhex(e.get('SOLIDIFI_SESSION_SECRET', '')) or os.urandom(32),
                   dev_logins=json.loads(e.get('SOLIDIFI_DEV_LOGINS', '{}')), web_dist=e.get('SOLIDIFI_WEB_DIST'))


class Refusal(Exception):
    def __init__(self, status, message, code=None, line=None, detail=None):
        super().__init__(message)
        self.status, self.message, self.code, self.line, self.detail = status, message, code, line, detail


class Problem(BaseModel):
    message: str = Field(description="the database's message, as written")
    code: Optional[str] = Field(None, description='SQLSTATE or the ledger error code')
    line: Optional[int] = Field(None, description='the line or cell of the request the message names, counted from 1')
    detail: Optional[dict[str, Any]] = Field(None, description="the refusal's DETAIL as the database wrote it, when it is JSON. For a "
                                             "conflict (409, decision 164): read_at, now_at, newest_tx and conflicts, one per cell: cell, "
                                             "row, column, yours, read, now, changed_by, commit, and hidden: true when a change is one the caller may not read")
    request_id: str


class SignIn(BaseModel):
    person: str = Field(description='one of the people the development sign-in offers')


class Person(BaseModel):
    person: Optional[str]
    people: list[str] = Field(description='who the development sign-in offers; empty when it is off')


class GridPage(BaseModel):
    grid: str
    columns: list[str]
    rows: list[dict[str, Any]]


class SubmitForm(BaseModel):
    request_id: uuid.UUID = Field(description='made once per batch by the client; a retry sends the same id and gets the same commit')
    cells: list[dict[str, Any]] = Field(min_length=1, max_length=5000)
    read_at: int = Field(ge=0, description='the commit the grid was read at (as_of_tx); a cell changed since is refused. Required: '
                                          'every write names the commit it was read at (decision 163)')


class Commit(BaseModel):
    commit: int


class GridView(BaseModel):
    """Decision 147: what the screen asks of a grid. Every field is optional; the definition gives the rest."""
    context: dict[str, str] = Field(default_factory=dict, description='dimension code to the member the grid reads at')
    rows: Optional[list[str]] = Field(None, description="the dimensions on the rows, from the grid's own dimensions")
    columns: Optional[list[str]] = Field(None, description="the dimensions on the columns, from the grid's own dimensions")
    expanded: dict[str, list[str]] = Field(default_factory=dict, description='dimension code to the members shown open')
    from_: Optional[str] = Field(None, alias='from', description='first period of the span')
    to: Optional[str] = Field(None, description='last period of the span')
    suppress: Optional[str] = Field(None, description='"empty" hides rows with no value')
    cut: Optional[int] = Field(None, description='read as at this commit (a page of an earlier read)')
    structure: Optional[Union[str, dict[str, str]]] = Field(None, description='decision 175: the tree totals roll up through: '
                                                            '"as_was" (each period\'s own), "as_of" (the span\'s end), "as_is" (today) '
                                                            'or {"as_of": "YYYY-MM-DD"}')
    lens: Optional[dict[str, list[str]]] = Field(None, description='decision 207: {"with": [change set, ...]}: read through unapplied change sets in order (the later wins where two move the same member)')
    compare: Optional[dict[str, list[str]]] = Field(None, description='decision 208: {"with": [change set, ...]}: today with after (through the sets in order) and change per cell')
    page: int = Field(1, ge=1)
    page_size: Optional[int] = Field(None, ge=1, le=1000)


class GridPageV2(BaseModel):
    """One page of a grid (ledger.grid_view): row and column headers, values as text in minor units (null is
    missing), a state per cell, and each unit's scale. The screen computes no number of record (decision 156: it previews a
    total before a save, never sends it)."""
    grid: str
    version: int
    title: Optional[str] = None
    model: Optional[str] = None
    source: str
    writable: bool
    scenarios: list[str] = Field(default_factory=list, description='the scenarios the grid may read')
    as_of_tx: Optional[int] = None
    hidden_as_of: Optional[dict[str, Any]] = None
    read_from: Optional[str] = None
    compare: Optional[dict[str, Any]] = Field(None, description='decision 208: with (the request), after and change per cell aligned with values, '
                                                                'cells_changed and rows_only_after')
    structure: Optional[dict[str, Any]] = Field(None, description='decision 175: basis (as_was, as_of or as_is), date (null for as_was) '
                                                                  'and trees (how many trees the span read through)')
    context: list[dict[str, Any]]
    axes: dict[str, list[str]]
    page: int
    page_size: int
    total_rows: int
    rows: list[dict[str, Any]]
    columns: list[dict[str, Any]]
    values: list[list[Optional[str]]]
    states: list[list[dict[str, Any]]]
    units: dict[str, dict[str, Any]]
    empty_rows: Optional[str] = Field(None, description="decision 155: 'shown' (a form lists the rows a person could fill), "
                                                         "'capped' (too many combinations to list) or 'not_shown'")


class ExploreView(BaseModel):
    """Decisions 233 to 236: a view over the whole application (no grid definition). Every field is optional."""
    rows: Optional[list[str]] = Field(None, description='the dimensions on the rows, outer first (default: Account)')
    columns: Optional[list[str]] = Field(None, description='the dimensions on the columns (default: Period)')
    pov: dict[str, str] = Field(default_factory=dict, description='dimension code to the member every cell reads at; a dimension not '
                                                                  'named sits at its top (Scenario at the default, Model at "*": each measure from its one source)')
    expanded: dict[str, Union[list[str], str]] = Field(default_factory=dict, description='dimension code to the members shown open, or "all"')
    from_: Optional[str] = Field(None, alias='from', description='first month of the span')
    to: Optional[str] = Field(None, description='last month of the span')
    cut: Optional[int] = Field(None, description='read as at this commit')
    suppress: Optional[str] = Field(None, pattern='^(missing|none)$', description='"missing" (default) hides rows with nothing in them')
    page: int = Field(1, ge=1)
    page_size: Optional[int] = Field(None, ge=1, le=1000)


class ExplorePage(BaseModel):
    """One page of the application (ledger.explore): values as text in minor units (null: missing or not applicable),
    one state per cell as an index into states (source: input, received, rule, total, stored, missing or n/a; editable;
    why; via; unit), and calculating when the numbers rules and contracts make are not yet caught up with the newest
    commit (read again)."""
    as_of_tx: int
    calculating: bool
    from_: str = Field(alias='from')
    to: str
    structure: dict[str, Any]
    axes: dict[str, list[str]]
    pov: list[dict[str, Any]]
    rows: list[dict[str, Any]]
    columns: list[dict[str, Any]]
    values: list[list[Optional[str]]]
    cells: list[list[int]]
    states: list[dict[str, Any]]
    units: dict[str, dict[str, Any]]
    total_rows: int
    page: int
    page_size: int
    read_ms: int


class GridCell(BaseModel):
    row: dict[str, str] = Field(description="the row's key: dimension code to member code")
    column: dict[str, str] = Field(description="the column's key")
    value: Optional[str] = Field(description='the new value as text of a whole number in minor units, or null to empty the cell '
                                             '(decision 154: its input is retracted, so it reads missing again, never 0)')


class SubmitCells(BaseModel):
    """Decision 149: a save by new values; the database works the change from what the cell held at read_at."""
    request_id: uuid.UUID = Field(description='made once per batch by the client; a retry sends the same id and gets the same commit')
    read_at: int = Field(ge=0, description='the commit the page was read at (as_of_tx). Required (decision 163): a cell changed '
                                          'since is refused with both numbers (decision 164); Keep mine sends again with read_at = now_at')
    context: dict[str, str] = Field(default_factory=dict, description="the page's context members")
    cells: list[GridCell] = Field(min_length=1, max_length=5000)


class SpreadPreview(BaseModel):
    """Decision 165: a total typed on a parent, previewed. Nothing is booked; the values are saved through /cells."""
    cell: dict[str, Any] = Field(description='the parent cell: scenario, period, entity, account, dims (the parent member among '
                                             'them) and over, the dimension spread across')
    total: str = Field(pattern=r'^-?\d+$', description='the new total as text of a whole number in minor units')
    profile: Optional[str] = Field(None, description='a spread profile; without one, in proportion to what the children hold')
    holds: list[str] = Field(default_factory=list, max_length=5000, description='members under the parent that keep their value')


class AdjustPreview(BaseModel):
    """Decision 165: an adjustment of chosen cells, previewed. Nothing is booked; the values are saved through /cells."""
    cells: list[dict[str, Any]] = Field(min_length=1, max_length=5000, description='scenario, period, entity, account, dims per cell')
    op: str = Field(pattern='^(percent|amount|set)$')
    value: str = Field(pattern=r'^-?\d+(\.\d+)?$', description='a percent, or an amount or value in minor units')
    holds: list[int] = Field(default_factory=list, description='positions of cells in "cells" that keep their value')


class ChangeOpStage(BaseModel):
    """Decision 215: one operation: the members a selector picks, and what to do to each."""
    dimension: str = Field(min_length=1)
    selector: str = Field(min_length=1, max_length=200000, description='a selector (decision 225), or "list:" and pasted codes or labels')
    action: dict[str, Any] = Field(description='{"set": {"attr", "value"}}, {"formula": {"attr", "case": [{"when", "then"}], "else"}}, {"clear": attr}, {"copy": {"from", "to"}}, {"lookup": {"attr", "table"}}, {"rename": {"attr", "pattern", "replace"}}, {"retire": true}, {"add_like": {"code"}}, {"move_under": {"parent", "tree"}}, {"reparent": {"tree", "table"}}, {"insert_level": {"tree", "code", "parent"}}, {"remove_level": {"tree"}} or {"copy_subtree": {"from_tree", "to_tree", "parent"}}')


class ChangeSetOpen(BaseModel):
    """Decision 201: a change set to the catalogue, a model or a structure, opened by its author."""
    kind: str = Field(pattern='^(catalogue|model|structure)$')
    title: str = Field(min_length=1, max_length=200)
    effective: Optional[datetime.date] = None


class ChangeSetRef(BaseModel):
    change_set: uuid.UUID


class ChangeItemStage(BaseModel):
    """Decision 198: one change item, validated as it is staged."""
    kind: str = Field(min_length=1, max_length=40)
    op: str = Field(pattern='^(add|set|end|activate)$')
    key: dict[str, Any]
    after: Optional[dict[str, Any]] = None
    reason: Optional[str] = Field(None, max_length=1000)
    evidence: Optional[dict[str, Any]] = None


class ChangeItemRef(BaseModel):
    item: int


class ChangeItemDecide(BaseModel):
    outcome: str = Field(pattern='^(accepted|rejected)$')


class ChangeSetApprove(BaseModel):
    fingerprint: str = Field(pattern='^[0-9a-f]{64}$', description="the preview's fingerprint, as the preview gave it")


class ModelStage(BaseModel):
    """Decision 196: a changed model document, staged as change items against the hash it was read at."""
    document: dict[str, Any]
    read_hash: str = Field(pattern='^[0-9a-f]{64}$')


class Rows(BaseModel):
    columns: list[str]
    rows: list[dict[str, Any]]


class NewApplication(BaseModel):
    """Decision 238: an application made by an administrator, with the library dimensions it uses."""
    code: str = Field(description='lower-case letters, digits or _, starting with a letter')
    name: str
    dimensions: list[str] = Field(default_factory=list, description='library dimension codes; entity, account, flow and origin are always bound')
    calendar: str = Field(description='one of the organisation\'s calendars, by code')
    currency: str = Field(description='the reporting currency, one of the organisation\'s currencies, by code')
    model: str = Field(description='the code of the first model, which carries every bound dimension')
    model_kind: str = Field('plan', description='"plan", "close" or "report"')
    scenario: str = Field('Plan', description='the code of the first scenario, so Explore opens the application')
    scenario_class: str = Field('plan', description='"plan", "forecast" or "actual"')


class NewDimension(BaseModel):
    """Decision 237: a dimension added to the organisation's library (custom role), used by no application yet."""
    code: str


class DimensionLink(BaseModel):
    """Decision 238: a library dimension linked to an application; a custom one takes the application's next free claim column."""
    application: str
    dimension: str


class PlanFile(BaseModel):
    """Decision 79: a plan file to load into the application the caller is in."""
    file_name: str = Field(min_length=1, max_length=200)
    csv: str = Field(max_length=2_000_000, description='comma separated with a header row: Account, Entity, Period (FY2027 P01), Amount '
                                                        '(in the account\'s unit, as shown), optional Scenario, and one column per other dimension')
    preview: bool = Field(False, description='run every check and show what would post, keeping nothing')


class FileMapping(BaseModel):
    dimension: str = Field(description="the dimension's code, as the file's column (Account, Entity, Product ...)")
    code: str = Field(min_length=1, max_length=200, description="the other system's code, as the file has it")
    member: str = Field(description='the member it means in this application')
    match: Optional[str] = Field(None, pattern='^(exact|prefix|range)$', description='exact (default), prefix (61 maps every code that starts 61) or range')
    to: Optional[str] = Field(None, max_length=200, description="for a range, the last code it covers (6100 to 6199)")


class FileMappingKey(BaseModel):
    dimension: str
    code: str
    match: str = Field('exact', pattern='^(exact|prefix|range)$')
    to: Optional[str] = None


class FileMappings(BaseModel):
    """Pentatope's "Start mapping": codes from a file mapped to members, kept for every later file."""
    mappings: list[FileMapping] = Field(min_length=1, max_length=2000)


def plan_file_rows(text: str) -> list[dict[str, str]]:
    """The file's rows as text, keyed account, entity, period, amount, scenario and the other dimensions' codes."""
    reader = csv.DictReader(io.StringIO(text.lstrip('\ufeff')))
    if not reader.fieldnames:
        raise ValueError('the file is empty')
    names = {h: (h.strip().lower() if h.strip().lower() in ('account', 'entity', 'period', 'amount', 'scenario') else h.strip())
             for h in reader.fieldnames}
    # Period and Amount, or one column per month (FY2027 P01 ...), which the database reads against the calendar
    need = [c for c in ('account', 'entity') if c not in names.values()]
    wide = 'period' not in names.values() and 'amount' not in names.values()
    if not wide:
        need += [c for c in ('period', 'amount') if c not in names.values()]
    if need:
        raise ValueError('the file needs the columns Account, Entity, and Period and Amount or one column per month; it has no '
                         + ', '.join(c.title() for c in need))
    rows = [{names[k]: (v or '').strip() for k, v in r.items() if k is not None} for r in reader]
    rows = [r for r in rows if any(r.values())]
    if not rows:
        raise ValueError('the file has a header but no rows')
    return rows


class TreeImport(BaseModel):
    """Decision 185: a tree file to diff into one change request."""
    date: Optional[str] = Field(None, description='the date the file describes, YYYY-MM-DD (today by default); the request takes effect then')
    title: Optional[str] = None
    layout: str = Field('parent_child', description='"parent_child" (columns member and parent) or "levels" (one column per level, the top first)')
    csv: str = Field(description='the file, comma separated with a header row; members named by code or by a label of any set')
    absent: str = Field('keep', description='"keep" members the file leaves out, or "end" their place in the tree')


def tree_rows(layout: str, text: str) -> list[dict[str, Optional[str]]]:
    """Decision 185: a parent-child or one-column-per-level file as parent-child rows, each member once."""
    rd = list(csv.reader(io.StringIO(text)))
    if not rd:
        return []
    head, body = [h.strip().lower() for h in rd[0]], [r for r in rd[1:] if any(c.strip() for c in r)]
    out: dict[str, Optional[str]] = {}
    if layout == 'parent_child':
        if 'member' not in head:
            raise ValueError('a parent-child file has a member column (and a parent column)')
        im, ip = head.index('member'), head.index('parent') if 'parent' in head else None
        for r in body:
            m = r[im].strip()
            p = r[ip].strip() if ip is not None and ip < len(r) and r[ip].strip() else None
            if m:
                out[m] = p
    elif layout == 'levels':
        for r in body:
            path = [c.strip() for c in r if c.strip()]
            for i, m in enumerate(path):
                out.setdefault(m, path[i - 1] if i else None)
    else:
        raise ValueError('layout is parent_child or levels')
    return [{'member': m, 'parent': p} for m, p in out.items()]


def _plain(v):
    """No float ever leaves the gateway: a numeric is an integer when it is one, otherwise its exact text."""
    from decimal import Decimal
    if isinstance(v, Decimal):
        return int(v) if v == v.to_integral_value() else str(v)
    if isinstance(v, float):
        raise Refusal(500, 'the database returned a float; amounts are integers in minor units')
    return v


def _cell(text):
    try:
        v = json.loads(text)
    except ValueError:
        raise Refusal(422, 'cell must be a JSON object of dimension to member code')
    if not isinstance(v, dict) or not all(isinstance(k, str) and isinstance(x, str) for k, x in v.items()):
        raise Refusal(422, 'cell must be a JSON object of dimension to member code')
    return v


def create_app(settings: Settings) -> FastAPI:
    app = FastAPI(title='SolidiFi gateway', version='0.1.0',
                  description='The only door from the screens into the record. Every call is one ledger.* function '
                              'run as the person signed in (decisions 86, 110, 131).')

    def sign(payload: bytes, key: bytes) -> str:
        return hmac.new(key, payload, hashlib.sha256).hexdigest()

    def session_of(request: Request) -> Optional[str]:
        raw = request.cookies.get(COOKIE)
        if not raw or '.' not in raw:
            return None
        pl, sig = raw.rsplit('.', 1)
        if not hmac.compare_digest(sign(pl.encode(), settings.session_secret), sig):
            return None
        try:
            d = json.loads(base64.urlsafe_b64decode(pl.encode()))
        except ValueError:
            return None
        return d['login'] if d.get('exp', 0) > time.time() else None

    def who(request: Request) -> str:
        login = session_of(request)
        if not login:
            raise Refusal(401, 'not signed in')
        return login

    def call(request: Request, login: str, sql: str, args=()):
        """One transaction: sign a token for this transaction, assume the person, run one ledger call, commit."""
        rid = request.state.rid
        try:
            with psycopg.connect(settings.pg, user=settings.gateway_login, autocommit=False) as c:
                xid = c.execute('select pg_current_xact_id()::text').fetchone()[0]
                now = time.time()
                pl = base64.b64encode(json.dumps(dict(key=settings.key_id, login=login, iat=now, exp=now + 60,
                                                      nonce=str(uuid.uuid4()), xid=xid)).encode()).decode()
                c.execute('select ledger.assume(%s)', (pl + '.' + sign(pl.encode(), settings.secret),))
                cur = c.execute(sql, args)
                cols = [d.name for d in cur.description] if cur.description else []
                rows = [dict(zip(cols, map(_plain, r))) for r in cur.fetchall()] if cols else []
                c.commit()
                return cols, rows
        except psycopg.errors.Error as x:
            d = getattr(x, 'diag', None)
            msg = (d.message_primary if d and d.message_primary else str(x)).strip()
            m = LINE.search(msg)
            code = d.sqlstate if d else None
            status = 409 if code == 'UL409' or 'conflict' in msg or (code or '').startswith('40') else 403 if code == '42501' else 422
            try:
                detail = json.loads(d.message_detail) if d and d.message_detail else None
            except ValueError:
                detail = None
            log.info(json.dumps(dict(request_id=rid, refused=True, code=code)))
            raise Refusal(status, msg, code, int(m.group(1)) if m else None, detail if isinstance(detail, dict) else None)

    @app.middleware('http')
    async def request_id(request: Request, call_next):
        rid = request.headers.get('x-request-id') or str(uuid.uuid4())
        request.state.rid = rid
        t0 = time.time()
        resp = await call_next(request)
        resp.headers['x-request-id'] = rid
        log.info(json.dumps(dict(request_id=rid, method=request.method, path=request.url.path, status=resp.status_code,
                                 ms=round((time.time() - t0) * 1000, 1))))
        return resp

    @app.exception_handler(Refusal)
    async def refusal(request: Request, x: Refusal):
        return JSONResponse(status_code=x.status, content=Problem(message=x.message, code=x.code, line=x.line, detail=x.detail,
                                                                  request_id=request.state.rid).model_dump())

    # descriptions written out: Python's own phrase for 422 differs between versions, and the contract must not
    R = {401: {'model': Problem, 'description': 'Not signed in'}, 403: {'model': Problem, 'description': 'Not allowed'},
         409: {'model': Problem, 'description': 'Conflict: a cell changed since it was read'},
         422: {'model': Problem, 'description': 'Refused by the ledger, or the request is not valid'}}

    @app.get('/v1/health', tags=['service'])
    def health() -> dict:
        return {'ok': True}

    @app.get('/v1/me', tags=['identity'], response_model=Person)
    def me(request: Request):
        login = session_of(request)
        name = next((p for p, l in settings.dev_logins.items() if l == login), None) if login else None
        return Person(person=name, people=sorted(settings.dev_logins))

    @app.post('/v1/dev/sign-in', tags=['identity'], response_model=Person, responses=R)
    def dev_sign_in(body: SignIn, response: Response):
        """Local development only: sign in as one of the pack's people. Off unless SOLIDIFI_DEV_LOGINS is set."""
        if not settings.dev_logins:
            raise Refusal(404, 'development sign-in is off')
        login = settings.dev_logins.get(body.person)
        if not login:
            raise Refusal(422, f'no such person: {body.person}')
        pl = base64.urlsafe_b64encode(json.dumps(dict(login=login, exp=time.time() + SESSION_LIFE)).encode()).decode()
        response.set_cookie(COOKIE, pl + '.' + sign(pl.encode(), settings.session_secret), httponly=True, samesite='strict')
        return Person(person=body.person, people=sorted(settings.dev_logins))

    @app.post('/v1/sign-out', tags=['identity'])
    def sign_out(response: Response) -> dict:
        response.delete_cookie(COOKIE)
        return {'ok': True}

    @app.get('/v1/grids/{grid}', tags=['grid'], response_model=GridPage, responses=R)
    def read_grid(request: Request, grid: str, params: str = Query('{}', description='JSON: grid parameters, cursor'),
                  sort: str = Query('[]', description='JSON sort list'), page: int = Query(1, ge=1),
                  page_size: Optional[int] = Query(None, ge=1, le=1000), login: str = Depends(who)):
        try:
            p, so = json.loads(params), json.loads(sort)
        except ValueError:
            raise Refusal(422, 'params and sort are JSON')
        cols, rows = call(request, login, 'select * from ledger.pivot(%s, %s, %s, %s, %s)',
                          (grid, json.dumps(p), json.dumps(so), page, page_size))
        return GridPage(grid=grid, columns=cols, rows=rows)

    @app.get('/v1/valid-members', tags=['grid'], response_model=Rows, responses=R)
    def valid_members(request: Request, period: str, dimension: str, cell: str = Query(..., description='JSON object'),
                      login: str = Depends(who)):
        cols, rows = call(request, login, 'select * from ledger.valid_members(%s, %s, %s)', (period, json.dumps(_cell(cell)), dimension))
        return Rows(columns=cols, rows=rows)

    @app.post('/v1/grids/{grid}/submit', tags=['grid'], response_model=Commit, responses=R)
    def submit(request: Request, grid: str, body: SubmitForm = Body(...), login: str = Depends(who)):
        _, rows = call(request, login, 'select ledger.submit_form(%s, %s, %s, %s) as commit',
                       (str(body.request_id), grid, json.dumps(body.cells), body.read_at))
        return Commit(commit=rows[0]['commit'])

    @app.get('/v1/model', tags=['grid'], responses=R)
    def model(request: Request, login: str = Depends(who)) -> dict[str, Any]:
        """Decision 148: the application's dimensions, hierarchies, scenarios, periods, units and grids."""
        _, rows = call(request, login, 'select ledger.grid_model() as m')
        return rows[0]['m']

    @app.get('/v1/members', tags=['grid'], response_model=Rows, responses=R)
    def members(request: Request, dimension: str, parent: Optional[str] = None, search: Optional[str] = None,
                hierarchy: Optional[str] = None,
                labels: Optional[str] = Query(None, description="decision 184: the label set to show (such as name); a search matches every set"),
                date: Optional[str] = Query(None, description='decision 184: the date the tree and labels are read at, YYYY-MM-DD (today by default)'),
                login: str = Depends(who)):
        """Decision 148: a picker's members: a parent's children, the top of the hierarchy, or a search."""
        cols, rows = call(request, login, 'select * from ledger.members(%s, %s, %s, %s, %s, %s::date)',
                          (dimension, parent, search, hierarchy, labels, date))
        return Rows(columns=cols, rows=rows)

    @app.get('/v1/trees/{tree}/export', tags=['grid'], responses=R)
    def tree_export(request: Request, tree: str, date: Optional[str] = None, tx: Optional[int] = None, labels: Optional[str] = None,
                    layout: str = Query('parent_child', description='parent_child or levels'),
                    format: str = Query('json', description='json or csv'), login: str = Depends(who)):
        """Decision 185: a tree as of a date (and a commit), parent-child or one column per level, as JSON rows or a CSV file."""
        cols, rows = call(request, login, 'select * from ledger.structure_export(%s, %s::date, %s, %s)', (tree, date, tx, labels))
        if layout not in ('parent_child', 'levels') or format not in ('json', 'csv'):
            return JSONResponse(status_code=422, content={'error': 'layout is parent_child or levels, and format json or csv'})
        if layout == 'levels':
            width = max((len(r['path']) for r in rows), default=0)
            cols = [f'level_{i + 1}' for i in range(width)]
            rows = [dict(zip(cols, r['path'])) for r in rows]
        if format == 'csv':
            buf = io.StringIO()
            w = csv.DictWriter(buf, fieldnames=cols if layout == 'levels' else ['member', 'parent', 'label'], extrasaction='ignore')
            w.writeheader(); w.writerows(rows)
            return Response(content=buf.getvalue(), media_type='text/csv')
        return Rows(columns=cols, rows=rows)

    @app.get('/v1/trees/{tree}/compare', tags=['structure'], response_model=Rows, responses=R)
    def tree_compare(request: Request, tree: str, from_: str = Query(..., alias='from', description='YYYY-MM-DD'),
                     to: str = Query(..., description='YYYY-MM-DD'), tx: Optional[int] = None, login: str = Depends(who)):
        """Decision 175's screens (DH5): one tree on two dates, each member that moved, was added or left."""
        cols, rows = call(request, login, 'select * from ledger.structure_compare(%s, %s::date, %s::date, %s)', (tree, from_, to, tx))
        return Rows(columns=cols, rows=rows)

    @app.get('/v1/members/select', tags=['structure'], response_model=Rows, responses=R)
    def member_select(request: Request, dimension: str, expr: str = Query(..., description='decision 225: a selector, such as leaf and region = "EMEA"'),
                      date: Optional[str] = None, hierarchy: Optional[str] = None, login: str = Depends(who)):
        """Decision 225: the members a selector picks on a date (member fields, properties and the set functions)."""
        cols, rows = call(request, login, 'select * from ledger.member_select(%s, %s, %s::date, %s)', (dimension, expr, date, hierarchy))
        return Rows(columns=cols, rows=rows)

    @app.get('/v1/members/match', tags=['structure'], response_model=Rows, responses=R)
    def member_match(request: Request, dimension: str, code: Optional[str] = None, name: Optional[str] = None, system: Optional[str] = None,
                     key: Optional[str] = None, date: Optional[str] = None, login: str = Depends(who)):
        """Decision 219: candidates for a new member before it is added: by a source key, a normalised name and the code's pattern."""
        cols, rows = call(request, login, 'select * from ledger.match_candidates(%s, %s, %s, %s, %s, %s::date)', (dimension, code, name, system, key, date))
        return Rows(columns=cols, rows=rows)

    @app.get('/v1/structure/dimensions', tags=['structure'], responses=R)
    def structure_dimensions(request: Request, date: Optional[str] = None, login: str = Depends(who)) -> list[dict[str, Any]]:
        """The Structure workspace's dimension list: members, label sets and trees with their coverage (decisions 179, 182, 184)."""
        _, rows = call(request, login, 'select ledger.structure_dimensions(%s::date) d', (date,))
        return rows[0]['d']

    @app.get('/v1/library', tags=['structure'], responses=R)
    def library(request: Request, login: str = Depends(who)) -> dict[str, Any]:
        """The organisation's library (decision 237): every dimension, whose it is, its members and the applications that use it."""
        _, rows = call(request, login, 'select ledger.library() l')
        return rows[0]['l']

    @app.post('/v1/applications', tags=['structure'], responses=R)
    def create_application(request: Request, body: NewApplication = Body(...), login: str = Depends(who)) -> dict[str, Any]:
        """Decision 238: create an application and pick its dimensions from the library; returns the library as it now stands."""
        _, rows = call(request, login, 'select ledger.create_application(%s, %s, %s, %s, %s, %s, %s, %s, %s) l',
                       (body.code, body.name, body.dimensions, body.calendar, body.currency, body.model, body.model_kind,
                        body.scenario, body.scenario_class))
        return rows[0]['l']

    @app.post('/v1/library/dimensions', tags=['structure'], responses=R)
    def create_dimension(request: Request, body: NewDimension = Body(...), login: str = Depends(who)) -> dict[str, Any]:
        """Decision 237: an administrator adds a dimension to the organisation's library; returns the library."""
        _, rows = call(request, login, 'select ledger.create_dimension(%s) l', (body.code,))
        return rows[0]['l']

    @app.post('/v1/library/links', tags=['structure'], responses=R)
    def link_dimension(request: Request, body: DimensionLink = Body(...), login: str = Depends(who)) -> dict[str, Any]:
        """Decision 238: an administrator links a library dimension to an application; returns the library."""
        _, rows = call(request, login, 'select ledger.link_dimension(%s, %s) l', (body.application, body.dimension))
        return rows[0]['l']

    @app.get('/v1/applications/mine', tags=['structure'], responses=R)
    def my_applications(request: Request, login: str = Depends(who)) -> dict[str, Any]:
        """Decision 238: the application the person is in and the applications they may switch to."""
        _, rows = call(request, login, 'select ledger.my_applications() a')
        return rows[0]['a']

    @app.post('/v1/applications/{code}/switch', tags=['structure'], responses=R)
    def switch_application(request: Request, code: str, login: str = Depends(who)) -> dict[str, Any]:
        """Decision 238: move the person's sign-in to another application they may use; every later call reads that one."""
        _, rows = call(request, login, 'select ledger.switch_application(%s) a', (code,))
        return rows[0]['a']

    @app.get('/v1/dimensions/{dimension}/members/{code}', tags=['structure'], responses=R)
    def member_page(request: Request, dimension: str, code: str, date: Optional[str] = None, login: str = Depends(who)) -> dict[str, Any]:
        """A member's page: state, labels, dated attributes, its parent and placements in each tree, open requests."""
        _, rows = call(request, login, 'select ledger.member_page(%s, %s, %s::date) p', (dimension, code, date))
        return rows[0]['p']

    @app.post('/v1/trees/{tree}/import', tags=['grid'], responses=R)
    def tree_import(request: Request, tree: str, body: TreeImport = Body(...), login: str = Depends(who)) -> dict[str, Any]:
        """Decision 185: a tree file diffed against the tree on its date into one change request (a draft to submit)."""
        try:
            rows = tree_rows(body.layout, body.csv)
        except (ValueError, csv.Error) as x:
            return JSONResponse(status_code=422, content={'error': str(x)})
        _, out = call(request, login, 'select ledger.structure_import(%s, %s::date, %s, %s, %s) as r',
                      (tree, body.date, json.dumps(rows), body.title, body.absent))
        return out[0]['r']

    @app.post('/v1/apps/{app_code}/files', tags=['grid'], responses=R)
    def load_file(request: Request, app_code: str, body: PlanFile = Body(...), login: str = Depends(who)) -> dict[str, Any]:
        """Decision 79: load a plan file into the application: every row staged, posted with its lineage, or the whole file
        refused naming the row. With preview, the same checks run and nothing is kept: the lines that would post come back."""
        _app_bound(request, login, app_code)
        try:
            rows = plan_file_rows(body.csv)
        except (ValueError, csv.Error) as x:   # shaped like every other refusal, so the screen shows the sentence
            return JSONResponse(status_code=422, content={'message': str(x), 'code': 'UL422', 'line': None, 'detail': None, 'request_id': ''})
        _, out = call(request, login, 'select ledger.load_file(%s, %s, %s) as r', (body.file_name, json.dumps(rows), body.preview))
        return out[0]['r']

    @app.post('/v1/apps/{app_code}/file-mappings', tags=['grid'], responses=R)
    def save_file_mappings(request: Request, app_code: str, body: FileMappings = Body(...), login: str = Depends(who)) -> dict[str, Any]:
        """Decision 79: an administrator maps a file's codes to members; a code mapped again replaces its mapping."""
        _app_bound(request, login, app_code)
        _, out = call(request, login, 'select ledger.save_file_mappings(%s) as r', (json.dumps([m.model_dump() for m in body.mappings]),))
        return out[0]['r']

    @app.get('/v1/file-mappings', tags=['structure'], responses=R)
    def file_mappings(request: Request, login: str = Depends(who)) -> dict[str, Any]:
        """Decision 79: the FILE drop's mappings as they stand, with the members each dimension offers."""
        _, out = call(request, login, 'select ledger.file_mappings() as r', ())
        return out[0]['r']

    @app.post('/v1/file-mappings/end', tags=['structure'], responses=R)
    def end_file_mapping(request: Request, body: FileMappingKey = Body(...), login: str = Depends(who)) -> dict[str, Any]:
        """Decision 79: an administrator ends a mapping; the code has no match again from this commit on."""
        _, out = call(request, login, 'select ledger.end_file_mapping(%s, %s, %s, %s) as r', (body.dimension, body.code, body.match, body.to))
        return out[0]['r']

    @app.get('/v1/apps/{app_code}/loads', tags=['grid'], responses=R)
    def recent_loads(request: Request, app_code: str, login: str = Depends(who)) -> list[dict[str, Any]]:
        """Decision 79: the plan files loaded into the application, newest first, and whether each was undone."""
        _app_bound(request, login, app_code)
        _, out = call(request, login, 'select ledger.recent_loads() as r', ())
        return out[0]['r']

    @app.post('/v1/apps/{app_code}/loads/{load}/undo', tags=['grid'], responses=R)
    def undo_load(request: Request, app_code: str, load: uuid.UUID, login: str = Depends(who)) -> dict[str, Any]:
        """Decision 79: take back every number a file posted; the load and its lineage stay in the record."""
        _app_bound(request, login, app_code)
        _, out = call(request, login, 'select ledger.undo_load(%s) as r', (str(load),))
        return out[0]['r']

    @app.post('/v1/file-mappings', tags=['structure'], responses=R)
    def change_file_mappings(request: Request, body: FileMappings = Body(...), login: str = Depends(who)) -> dict[str, Any]:
        """Decision 79: an administrator saves or changes mappings from the Library's list."""
        _, out = call(request, login, 'select ledger.save_file_mappings(%s) as r', (json.dumps([m.model_dump() for m in body.mappings]),))
        return out[0]['r']

    @app.post('/v1/grids/{grid}/view', tags=['grid'], response_model=GridPageV2, responses=R)
    def grid_view(request: Request, grid: str, body: GridView = Body(...), login: str = Depends(who)):
        """Decision 147: one page of any grid: context, rows and columns of any of its dimensions, open members."""
        v = body.model_dump(by_alias=True, exclude_none=True)
        _, rows = call(request, login, 'select ledger.grid_view(%s, %s) as p', (grid, json.dumps(v)))
        return GridPageV2(**rows[0]['p'])

    @app.post('/v1/grids/{grid}/cells', tags=['grid'], response_model=Commit, responses=R)
    def submit_cells(request: Request, grid: str, body: SubmitCells = Body(...), login: str = Depends(who)):
        """Decision 149: save new values; a refusal names the cell of this request."""
        _, rows = call(request, login, 'select ledger.submit_grid(%s, %s, %s, %s, %s) as commit',
                       (str(body.request_id), grid, json.dumps([c.model_dump() for c in body.cells]), body.read_at, json.dumps(body.context)))
        return Commit(commit=rows[0]['commit'])

    def _app_bound(request: Request, login: str, app_code: str):
        a = call(request, login, 'select ledger.application() a')[1][0]['a']
        if not a or a['code'] != app_code:
            raise Refusal(404, f'no application {app_code}')

    @app.get('/v1/apps/{app_code}/catalogue', tags=['explore'], responses=R)
    def explore_catalogue(request: Request, app_code: str, login: str = Depends(who)) -> dict[str, Any]:
        """Decision 233: what a screen needs to open the application with no grid chosen: every dimension with its top and
        members in tree order, the scenarios, the models, and the view it opens on."""
        _, rows = call(request, login, 'select ledger.explore_catalogue() c')
        if rows[0]['c']['application']['code'] != app_code:
            raise Refusal(404, f'no application {app_code}')
        return rows[0]['c']

    @app.post('/v1/apps/{app_code}/query', tags=['explore'], response_model=ExplorePage, responses=R)
    def explore_query(request: Request, app_code: str, body: ExploreView = Body(...), login: str = Depends(who)):
        """Decisions 233 to 236: one page of the whole application: any dimension on rows or columns, the rest in the point
        of view, every model's measures together, read in one pass at one commit."""
        v = body.model_dump(by_alias=True, exclude_none=True)
        _, rows = call(request, login, 'select ledger.explore(%s) as p', (json.dumps(v),))
        p = rows[0]['p']
        if p.pop('application', None) != app_code:
            raise Refusal(404, f'no application {app_code}')
        return ExplorePage(**p)

    @app.post('/v1/apps/{app_code}/cells', tags=['explore'], response_model=Commit, responses=R)
    def explore_cells(request: Request, app_code: str, body: SubmitCells = Body(...), login: str = Depends(who)):
        """Decision 236: save values typed in Explore through the one door (ledger.submit_grid with no grid); each cell
        goes to the model its measure is typed into, or the Model its key names."""
        _app_bound(request, login, app_code)
        _, rows = call(request, login, 'select ledger.submit_grid(%s, null, %s, %s, %s) as commit',
                       (str(body.request_id), json.dumps([c.model_dump() for c in body.cells]), body.read_at, json.dumps(body.context)))
        return Commit(commit=rows[0]['commit'])

    @app.post('/v1/grids/{grid}/spread-preview', tags=['grid'], responses=R)
    def spread_preview(request: Request, grid: str, body: SpreadPreview = Body(...), login: str = Depends(who)) -> dict[str, Any]:
        """Decision 165 (WP1): the new value of each leaf under the parent, and each kept leaf with its reason. It books
        nothing; the screen puts the values in its buffer and saves them through /cells with the page's read commit."""
        _, rows = call(request, login, 'select ledger.spread_preview(%s, %s, %s, %s) p',
                       (json.dumps(body.cell), int(body.total), body.profile, json.dumps(body.holds)))
        return rows[0]['p']

    @app.post('/v1/grids/{grid}/adjust-preview', tags=['grid'], responses=R)
    def adjust_preview(request: Request, grid: str, body: AdjustPreview = Body(...), login: str = Depends(who)) -> dict[str, Any]:
        """Decision 165 (WP1): each chosen cell's new value by a percent, an amount or a set value; kept cells named."""
        _, rows = call(request, login, 'select ledger.adjust_preview(%s, %s, %s) p',
                       (json.dumps(body.cells), json.dumps(dict(op=body.op, value=body.value)), json.dumps([str(h) for h in body.holds])))
        return rows[0]['p']

    @app.get('/v1/explain', tags=['grid'], response_model=Rows, responses=R)
    def explain(request: Request, scenario: str, period: str, cell: str = Query(..., description='JSON object'),
                cut: Optional[int] = None, limit: int = Query(1000, ge=1, le=1000), login: str = Depends(who)):
        cols, rows = call(request, login, 'select * from ledger.explain_cell(%s, %s, %s, %s, %s)',
                          (scenario, period, json.dumps(_cell(cell)), cut, limit))
        return Rows(columns=cols, rows=rows)

    # milestone M1.6: a received cell explained by the contracts that move into it and the source cells behind them
    @app.get('/v1/explain-received', tags=['grid'], responses=R)
    def explain_received(request: Request, scenario: str, period: str, cell: str = Query(..., description='JSON object'),
                         login: str = Depends(who)) -> dict[str, Any]:
        _, rows = call(request, login, 'select ledger.explain_received(%s, %s, %s) x', (scenario, period, json.dumps(_cell(cell))))
        return rows[0]['x']

    @app.get('/v1/changes', tags=['feed'], response_model=Rows, responses=R)
    def changes(request: Request, after: int = Query(0, ge=0), limit: int = Query(100, ge=1, le=1000), login: str = Depends(who)):
        cols, rows = call(request, login, 'select * from ledger.changes(%s, %s)', (after, limit))
        return Rows(columns=cols, rows=rows)

    # decision 201 (catalogue step C3): the catalogue's kinds, search by code, synonym or meaning, and model health
    @app.get('/v1/catalogue/kinds', tags=['catalogue'], response_model=Rows, responses=R)
    def catalogue_kinds(request: Request, login: str = Depends(who)):
        _, rows = call(request, login, 'select k from ledger.catalogue_kinds() k')
        return Rows(columns=['kind'], rows=[r['k'] for r in rows])

    @app.get('/v1/catalogue/search', tags=['catalogue'], response_model=Rows, responses=R)
    def catalogue_search(request: Request, q: str = Query(..., min_length=1, max_length=200), limit: int = Query(20, ge=1, le=200),
                         login: str = Depends(who)):
        _, rows = call(request, login, 'select x from ledger.catalogue_search(%s, %s) x', (q, limit))
        return Rows(columns=['kind', 'dimension', 'code', 'description', 'match', 'rank'], rows=[r['x'] for r in rows])

    @app.get('/v1/catalogue/health', tags=['catalogue'], response_model=Rows, responses=R)
    def catalogue_health(request: Request, login: str = Depends(who)):
        _, rows = call(request, login, 'select x from ledger.catalogue_health() x')
        return Rows(columns=['severity', 'finding', 'kind', 'object', 'detail', 'fix'], rows=[r['x'] for r in rows])

    # decisions 201 and 203 (catalogue step C4): change sets through the API. People and agents draft and preview;
    # an agent never decides, approves or applies. The approver signs the fingerprint of the preview they read.
    @app.post('/v1/change-sets', tags=['catalogue'], response_model=ChangeSetRef, responses=R)
    def cs_open(request: Request, body: ChangeSetOpen = Body(...), login: str = Depends(who)):
        _, rows = call(request, login, 'select ledger.cs_open(%s, %s, %s) cs', (body.kind, body.title, body.effective))
        return ChangeSetRef(change_set=rows[0]['cs'])

    @app.get('/v1/change-sets', tags=['catalogue'], response_model=Rows, responses=R)
    def cs_list(request: Request, login: str = Depends(who)):
        _, rows = call(request, login, 'select x from ledger.cs_list() x')
        return Rows(columns=['change_set', 'kind', 'title', 'status', 'author', 'mine', 'items'], rows=[r['x'] for r in rows])

    @app.post('/v1/change-sets/{cs}/items', tags=['catalogue'], response_model=ChangeItemRef, responses=R)
    def cs_stage(request: Request, cs: uuid.UUID, body: ChangeItemStage = Body(...), login: str = Depends(who)):
        _, rows = call(request, login, 'select ledger.cs_stage(%s, %s, %s, %s, %s, %s, %s) n',
                       (cs, body.kind, body.op, json.dumps(body.key), None if body.after is None else json.dumps(body.after),
                        body.reason, None if body.evidence is None else json.dumps(body.evidence)))
        return ChangeItemRef(item=rows[0]['n'])

    @app.post('/v1/change-sets/{cs}/operations', tags=['catalogue'], responses=R)
    def cs_stage_op(request: Request, cs: uuid.UUID, body: ChangeOpStage = Body(...), login: str = Depends(who)) -> dict[str, Any]:
        """Decision 215: stage one operation (a selector and an action) as one item per member it picks."""
        _, rows = call(request, login, 'select ledger.cs_stage_op(%s, %s, %s, %s) r', (cs, body.dimension, body.selector, json.dumps(body.action)))
        return rows[0]['r']

    @app.post('/v1/change-sets/{cs}/findings/{item}/{check}/acknowledge', tags=['catalogue'], response_model=Commit, responses=R)
    def cs_acknowledge(request: Request, cs: uuid.UUID, item: int, check: str, note: Optional[str] = None, login: str = Depends(who)):
        """Decision 226: acknowledge a warning on an item, recorded with who and when; an error is fixed, not acknowledged."""
        _, rows = call(request, login, 'select ledger.cs_acknowledge(%s, %s, %s, %s) t', (cs, item, check, note))
        return Commit(commit=rows[0]['t'])

    @app.put('/v1/me/label-set', tags=['identity'], responses=R)
    def set_label_set(request: Request, set_: Optional[str] = Query(None, alias='set', description='a label set of this application; empty clears it'),
                      login: str = Depends(who)):
        """Decision 184: the reader's own label set, used by every read that asks for none."""
        _, rows = call(request, login, 'select ledger.set_label_set(%s) s', (set_ or None,))
        return {'label_set': rows[0]['s']}

    @app.get('/v1/trees/{tree}/members/{root}/certification', tags=['structure'], response_model=Rows, responses=R)
    def cert_diff(request: Request, tree: str, root: str, login: str = Depends(who)):
        """Decision 227: a subtree's changes since its owner last certified it, each with its request and approver."""
        cols, rows = call(request, login, 'select * from ledger.cert_diff(%s, %s)', (tree, root))
        return Rows(columns=cols, rows=rows)

    @app.post('/v1/trees/{tree}/members/{root}/certification', tags=['structure'], responses=R)
    def certify(request: Request, tree: str, root: str, answer: str = Query(..., pattern='^(attested|question)$'),
                note: Optional[str] = None, login: str = Depends(who)) -> dict[str, Any]:
        """Decision 227: the owner attests the subtree's changes or raises a question (a note), recorded with the diff's hash."""
        _, rows = call(request, login, 'select ledger.certify(%s, %s, %s, %s) c', (tree, root, answer, note))
        return {'certification': rows[0]['c']}

    @app.get('/v1/change-sets/{cs}/consumers', tags=['catalogue'], response_model=Rows, responses=R)
    def cs_consumers(request: Request, cs: uuid.UUID, login: str = Depends(who)):
        """Decision 228: the systems and extracts a change set reaches."""
        cols, rows = call(request, login, 'select * from ledger.cs_consumers(%s)', (cs,))
        return Rows(columns=cols, rows=rows)

    @app.post('/v1/consumers/{consumer}/runs', tags=['catalogue'], responses=R)
    def consumer_run(request: Request, consumer: str, login: str = Depends(who)) -> dict[str, Any]:
        """Decision 228: the changes since the consumer's watermark, with action codes; the run is recorded and the watermark advances."""
        _, rows = call(request, login, 'select ledger.consumer_run(%s) r', (consumer,))
        return rows[0]['r']

    @app.get('/v1/my-issues', tags=['catalogue'], response_model=Rows, responses=R)
    def my_issues(request: Request, login: str = Depends(who)):
        """Decision 226: the open findings in the change sets this person wrote."""
        cols, rows = call(request, login, 'select * from ledger.my_issues()')
        return Rows(columns=cols, rows=rows)

    @app.get('/v1/change-sets/{cs}', tags=['catalogue'], responses=R)
    def cs_preview(request: Request, cs: uuid.UUID, login: str = Depends(who)) -> dict[str, Any]:
        _, rows = call(request, login, 'select ledger.cs_preview(%s) p', (cs,))
        return rows[0]['p']

    @app.post('/v1/change-sets/{cs}/submit', tags=['catalogue'], response_model=ChangeSetRef, responses=R)
    def cs_submit(request: Request, cs: uuid.UUID, login: str = Depends(who)):
        call(request, login, 'select ledger.cs_submit(%s)', (cs,))
        return ChangeSetRef(change_set=cs)

    @app.post('/v1/change-sets/{cs}/items/{item}/decide', tags=['catalogue'], response_model=ChangeItemRef, responses=R)
    def cs_decide(request: Request, cs: uuid.UUID, item: int, body: ChangeItemDecide = Body(...), login: str = Depends(who)):
        call(request, login, 'select ledger.cs_decide(%s, %s, %s)', (cs, item, body.outcome))
        return ChangeItemRef(item=item)

    @app.post('/v1/change-sets/{cs}/approve', tags=['catalogue'], response_model=ChangeSetRef, responses=R)
    def cs_approve(request: Request, cs: uuid.UUID, body: ChangeSetApprove = Body(...), login: str = Depends(who)):
        call(request, login, 'select ledger.cs_approve(%s, %s)', (cs, body.fingerprint))
        return ChangeSetRef(change_set=cs)

    @app.post('/v1/change-sets/{cs}/apply', tags=['catalogue'], response_model=Commit, responses=R)
    def cs_apply(request: Request, cs: uuid.UUID, login: str = Depends(who)):
        _, rows = call(request, login, 'select ledger.cs_apply(%s) t', (cs,))
        return Commit(commit=rows[0]['t'])

    # decision 196: the model document, produced from the catalogue tables and read back as change items
    @app.get('/v1/models/{model}', tags=['catalogue'], responses=R)
    def model_document(request: Request, model: str, login: str = Depends(who)) -> dict[str, Any]:
        _, rows = call(request, login, 'select ledger.model_get(%s) d', (model,))
        return rows[0]['d']

    @app.post('/v1/change-sets/{cs}/model', tags=['catalogue'], response_model=ChangeItemRef, responses=R)
    def model_stage(request: Request, cs: uuid.UUID, body: ModelStage = Body(...), login: str = Depends(who)):
        _, rows = call(request, login, 'select ledger.model_stage(%s, %s, %s) n', (cs, json.dumps(body.document), body.read_hash))
        return ChangeItemRef(item=rows[0]['n'])

    if settings.web_dist and os.path.isdir(settings.web_dist):
        from fastapi.staticfiles import StaticFiles
        app.mount('/', StaticFiles(directory=settings.web_dist, html=True), name='web')
    return app


def openapi_text() -> str:
    """The HTTP contract, written to api/openapi.json; the web client is generated from that file."""
    return json.dumps(create_app(Settings()).openapi(), indent=1, sort_keys=True) + '\n'


if __name__ == '__main__':          # python -m solidifi_api.app > api/openapi.json
    print(openapi_text(), end='')
