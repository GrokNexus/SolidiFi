"""Structured logs for the engine (decision 116): one JSON line per operation, on the standard logger "ulp".

    from ulp.log import op
    with op('calc', scenario=sc) as f:
        ...
        f['rows'] = n

Each line has the event, its duration in milliseconds, what the caller added (rows, as_of_tx, receipt tx), the request
id set for the work (the gateway sets it per HTTP request), and, when the operation fails, the error class, its
SQLSTATE if it came from PostgreSQL, and its first line. Nothing is logged unless the application gives the "ulp"
logger a handler; values are ids and counts, never amounts or member names. UL_LOG=1 sends the lines to stderr."""
import json
import logging
import os
import sys
import time
from contextlib import contextmanager
from contextvars import ContextVar

log = logging.getLogger('ulp')
request_id = ContextVar('ulp_request_id', default=None)
if os.environ.get('UL_LOG') == '1' and not log.handlers:
    h = logging.StreamHandler(sys.stderr)
    h.setFormatter(logging.Formatter('%(message)s'))
    log.addHandler(h)
    log.setLevel(logging.INFO)


@contextmanager
def op(event, **fields):
    rec = dict(fields)
    t0 = time.perf_counter()
    try:
        yield rec
        rec['ok'] = True
    except Exception as x:
        rec.update(ok=False, error=type(x).__name__, sqlstate=getattr(x, 'sqlstate', None), message=str(x).split('\n')[0][:300])
        raise
    finally:
        if log.isEnabledFor(logging.INFO):
            line = dict(event=event, ms=round((time.perf_counter() - t0) * 1000, 1), request=request_id.get(), **rec)
            log.info(json.dumps(line, default=str, sort_keys=True))
