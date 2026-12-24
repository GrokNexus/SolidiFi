"""Bounds on the in-process DuckDB that consolidated reads use (decision 113).

Every consolidated read copies its trial balance into a DuckDB database that lives as long as the read. Without
bounds, each one may take as much memory and as many threads as the machine has, and twenty at once can take the
process down. Here every such database is opened with a memory limit and a thread count, and a process-wide gate lets
only a few consolidated reads run at once; the others wait, and give up with an error after a set time.

Settings (environment): UL_DUCKDB_MEMORY (default 2GB), UL_DUCKDB_THREADS (default the smaller of 4 and the CPU
count), UL_DUCKDB_READS (consolidated reads at once, default 2), UL_DUCKDB_WAIT_S (seconds to wait, default 120).
Nothing spills to disk: a read that needs more memory than its limit fails instead."""
import os
import threading
from contextlib import contextmanager

MEMORY = os.environ.get('UL_DUCKDB_MEMORY', '2GB')
THREADS = int(os.environ.get('UL_DUCKDB_THREADS', str(min(4, os.cpu_count() or 1))))
READS = int(os.environ.get('UL_DUCKDB_READS', '2'))
WAIT_S = float(os.environ.get('UL_DUCKDB_WAIT_S', '120'))

_gate = threading.BoundedSemaphore(READS)
_held = threading.local()


@contextmanager
def read_slot(wait_s=None):
    """Hold one of the READS places for a consolidated read. Re-entrant within a thread: a read that calls another
    read (a comparison of two groups) holds one place, so it can never wait on itself."""
    n = getattr(_held, 'n', 0)
    if n == 0 and not _gate.acquire(timeout=WAIT_S if wait_s is None else wait_s):
        raise TimeoutError(f'{READS} consolidated reads are already running; this one waited {WAIT_S if wait_s is None else wait_s:g} s. Try again.')
    _held.n = n + 1
    try:
        yield
    finally:
        _held.n -= 1
        if _held.n == 0:
            _gate.release()


def connect():
    """An in-memory DuckDB database with the memory limit and thread count above, and no spilling to disk."""
    import duckdb
    return duckdb.connect(config={'memory_limit': MEMORY, 'threads': THREADS, 'temp_directory': ''})
