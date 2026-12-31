"""Runs the v3 tests, each on its own fresh database, and judges each by what it wrote, not only by how it exited.

A test passes only when it exits 0 AND every result file it wrote in this run (engine/results/<test prefix>_*.json,
changed since the test started) says "pass": true or "ok": true at the top. A file with neither, or a test that wrote
no file, fails. (Found 2026-12-19: a run judged by exit codes alone reported t07, t12 and t17 as passing while their
own result files said they failed; platform-v3.md section 12 item 65.)

Run from anywhere in the repo (or use `make test`):
    python3 engine/tests/run_all.py                 every test: t01 to t19 in three lanes, then the scale runs one at a time
    python3 engine/tests/run_all.py --functional    t01 to t19 only (what CI runs)
    python3 engine/tests/run_all.py t07 t12         just these (a name may carry arguments: "t08 S M", "t17 scale")
Needs PostgreSQL 16 at PGHOST/PGPORT (default /tmp, 5544) as PGUSER (default postgres). Exits 1 if anything failed.
Writes engine/results/run_all.json (one line per test: verdict, why, seconds, log file) and prints the same as a table.

Moved into the SolidiFi repo 2026-12-20. The only changes from the link-model copy: paths (the schema is built by
db/build_schema.sh and each database by db/setup_db.sh), UL_ROOT/PYTHONPATH passed to each test so nothing imports
from a fixed folder, and the results folder is created if missing."""
import sys, os, json, glob, time, subprocess, threading, argparse
from datetime import datetime, timezone

H = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))      # engine/: holds ulp/, packs/, tests/
REPO = os.path.dirname(H)
DB = os.path.join(REPO, 'db')
RESULTS = os.path.join(H, 'results')
TESTS = {os.path.basename(p)[:3]: os.path.basename(p)[:-3] for p in sorted(glob.glob(os.path.join(H, 'tests', 't[0-9][0-9]_*.py')))}
LANES = [['t01', 't02', 't03', 't04', 't06', 't09', 't10'],
         ['t11', 't12', 't14', 't15', 't16', 't24', 't26', 't27', 't28'],
         ['t13', 't17', 't19', 't20', 't22', 't23', 't25', 't29']]
# Tests that seal history wait for every transaction in the cluster that was open at the seal mark, other databases'
# too, so beside t12 and t13 they could time out (t07 did on GitHub, 2026-12-26). They run one at a time after the lanes.
SOLO = ['t07', 't18', 't21']
SCALE = [['t05'], ['t08', 'S', 'M'], ['t08', 'L'], ['t17', 'scale']]


def job_name(job):
    return ' '.join(job)


def verdict(prefix, since, code):
    """(passed, why, files): exit code first, then every result file the test wrote since it started."""
    files = sorted(f for f in glob.glob(os.path.join(RESULTS, prefix + '_*.json')) if os.path.getmtime(f) >= since)
    why = []
    if code != 0:
        why.append(f'exit code {code}')
    if not files:
        why.append('wrote no result file')
    for f in files:
        try:
            d = json.load(open(f))
        except Exception as x:
            why.append(f'{os.path.basename(f)} unreadable ({x})'); continue
        flag = d.get('pass', d.get('ok')) if isinstance(d, dict) else None
        if flag is None:
            why.append(f'{os.path.basename(f)} has no pass flag')
        elif flag is not True:
            failed = d.get('failed_checks') or [k for k, v in d.items() if isinstance(v, dict) and v.get('ok', v.get('pass')) is False]
            why.append(f'{os.path.basename(f)} says fail' + (f' ({", ".join(map(str, failed[:6]))})' if failed else ''))
    return not why, '; '.join(why), [os.path.basename(f) for f in files]


def run_job(job, logs, timeout, out, lock):
    t, args = job[0], job[1:]
    stem = TESTS[t]
    db = (t + ''.join(a.lower() for a in args)).replace('-', '')
    env = dict(os.environ, PGHOST=os.environ.get('PGHOST', '/tmp'), PGPORT=os.environ.get('PGPORT', '5544'),
               PGUSER=os.environ.get('PGUSER', 'postgres'), SKIP_BUILD='1', UL_ROOT=H,
               PYTHONPATH=os.pathsep.join(p for p in (H, os.environ.get('PYTHONPATH')) if p))
    log = os.path.join(logs, (stem + '_' + '_'.join(args)).rstrip('_') + '.log')
    t0 = time.time()
    with open(log, 'w') as lf:
        setup = subprocess.run(['sh', os.path.join(DB, 'setup_db.sh'), db], env=env, stdout=lf, stderr=subprocess.STDOUT)
        if setup.returncode != 0:
            code = setup.returncode
            res = (False, f'fresh database {db} could not be built', [])
        else:
            env['PGDATABASE'] = db
            since = time.time() - 1
            try:
                code = subprocess.run([sys.executable, os.path.join(H, 'tests', stem + '.py'), *args], env=env, stdout=lf,
                                      stderr=subprocess.STDOUT, timeout=timeout, cwd=H).returncode
            except subprocess.TimeoutExpired:
                code = 'timeout'
            res = verdict(t, since, 0 if code == 0 else code)
    row = dict(test=job_name(job), passed=res[0], why=res[1], result_files=res[2], seconds=round(time.time() - t0, 1), log=log, database=db)
    with lock:
        out.append(row)
        print(f"{'PASS' if row['passed'] else 'FAIL'}  {row['test']:<10} {row['seconds']:>7.1f} s  {row['why']}", flush=True)


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument('tests', nargs='*', help='tests to run, e.g. t07 "t08 S M"; default all')
    ap.add_argument('--functional', action='store_true', help='t01 to t19 only, no scale runs')
    ap.add_argument('--logs', default=None, help='folder for the logs (default /tmp/ul-runs/<time>)')
    ap.add_argument('--timeout', type=int, default=3600, help='seconds one test may take (default 3600)')
    a = ap.parse_args()
    if not TESTS:
        print('no tests found in engine/tests (the v3 code is brought in by scripts/import-v3.sh)'); sys.exit(2)
    os.makedirs(RESULTS, exist_ok=True)
    stamp = datetime.now(timezone.utc).strftime('%Y%m%dT%H%M%SZ')
    logs = a.logs or os.path.join('/tmp/ul-runs', stamp)
    os.makedirs(logs, exist_ok=True)
    built = subprocess.run(['sh', os.path.join(DB, 'build_schema.sh')], capture_output=True, text=True)
    if built.returncode != 0:
        print('schema build failed:', built.stderr); sys.exit(1)
    print(built.stdout.strip(), flush=True)
    out, lock = [], threading.Lock()
    if a.tests:
        jobs = [x.split() for x in a.tests]
        unknown = [j[0] for j in jobs if j[0] not in TESTS]
        if unknown:
            print('no such test:', ', '.join(unknown)); sys.exit(2)
        for j in jobs:
            run_job(j, logs, a.timeout, out, lock)
    else:
        lanes = [threading.Thread(target=lambda lane=lane: [run_job([t], logs, a.timeout, out, lock) for t in lane]) for lane in LANES]
        for th in lanes:
            th.start()
        for th in lanes:
            th.join()
        for t in SOLO:
            run_job([t], logs, a.timeout, out, lock)
        missing = sorted(set(TESTS) - {t for lane in LANES for t in lane} - set(SOLO) - {j[0] for j in SCALE})
        for t in missing:                       # a new test file nobody added to a lane still runs
            run_job([t], logs, a.timeout, out, lock)
        if not a.functional:
            for j in SCALE:
                run_job(j, logs, a.timeout, out, lock)
    passed = all(r['passed'] for r in out)
    summary = dict(run=stamp, schema=built.stdout.strip(), passed=passed, tests=sorted(out, key=lambda r: r['test']),
                   failed=[r['test'] for r in out if not r['passed']])
    json.dump(summary, open(os.path.join(RESULTS, 'run_all.json'), 'w'), indent=1)
    print(f"\n{sum(r['passed'] for r in out)} of {len(out)} passed" + ('' if passed else '; failed: ' + ', '.join(summary['failed'])))
    sys.exit(0 if passed else 1)


if __name__ == '__main__':
    main()
