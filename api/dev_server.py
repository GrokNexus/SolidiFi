"""Local development and the browser test: a fresh database with the gateway test's tenant (engine/tests/t23_gateway.py
seed), then the gateway on 127.0.0.1:<port> serving the built web app. Synthetic data only; secrets are made at start and
never written anywhere. Usage: python3 api/dev_server.py [port] (needs PostgreSQL at PGHOST/PGPORT, default /tmp:5544)."""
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
from solidifi_api.app import create_app

s, st, ccs = seed('webdev', web_dist=os.path.join(REPO, 'web', 'app', 'dist'))
port = int(sys.argv[1]) if len(sys.argv) > 1 else 8765
print(f'gateway on http://127.0.0.1:{port} (database {DB})', flush=True)
uvicorn.run(create_app(st), host='127.0.0.1', port=port, log_level='warning')
