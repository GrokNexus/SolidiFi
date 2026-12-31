"""Local development, `make demo` and the browser test: a fresh database with the gateway test's tenant (engine/tests/t23_gateway.py
seed) and the demo company behind the Opex screen (engine/tests/demo_opex.py, milestone M1.2), the three organisations Explore
is proven on (engine/tests/explore_orgs.py, phase G1: two built from empty, one on the default model) with the
calculation service keeping their cache caught up (engine/ulp/calcd.py, decision 236), then the gateway on 127.0.0.1:<port>
serving the built web app. Synthetic data only; secrets are made at start and never written anywhere. Usage: python3 api/dev_server.py [port] (needs PostgreSQL at PGHOST/PGPORT, default /tmp:5544)."""
import os, subprocess, sys
HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.dirname(HERE)
DB = os.environ.get('SOLIDIFI_DEV_DB', 'web_dev')
os.environ.update(PGHOST=os.environ.get('PGHOST', '/tmp'), PGPORT=os.environ.get('PGPORT', '5544'), PGUSER=os.environ.get('PGUSER', 'postgres'),
                  PGDATABASE=DB, UL_ROOT=os.path.join(REPO, 'engine'), SKIP_BUILD=os.environ.get('SKIP_BUILD', '1'))
subprocess.run(['sh', os.path.join(REPO, 'db', 'setup_db.sh'), DB], check=True, stdout=subprocess.DEVNULL)
sys.path[:0] = [os.path.join(REPO, 'engine'), HERE]
os.chdir(os.path.join(REPO, 'engine'))
import uvicorn
from tests.t23_gateway import seed
from tests.demo_opex import demo_opex
from solidifi_api.app import create_app
from tests.explore_orgs import build_orgs, bind_people, second_application
from tests.t14_ledger_api import su
from ulp import calcd

s, st, ccs = seed('webdev', web_dist=os.path.join(REPO, 'web', 'app', 'dist'))
demo_opex(s)
orgs = build_orgs()
second_application(dict((d['org'], so) for d, so in orgs)['larkspur'])   # decision 237: the Library page shows two applications
a0 = su()
for doc, so in orgs:
    st.dev_logins.update(bind_people(a0, doc, so))
calcd.start([so.tenant for _, so in orgs], poll=2.0, log=lambda m: print(m, flush=True))
port = int(sys.argv[1]) if len(sys.argv) > 1 else 8765
print(f'gateway on http://127.0.0.1:{port} (database {DB})', flush=True)
uvicorn.run(create_app(st), host='127.0.0.1', port=port, log_level='warning')
