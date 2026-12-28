"""Decision 200's speed gate for the catalogue image (metadata catalogue step C2): compile at most 2 s at 100k members
and 200 rules; load at most 50 ms warm and 500 ms cold; at most 50 MB at 1M members.

Builds the default pack on a fresh tenant, adds synthetic cost centres (100k, then 1M in total) and 200 active
definitions, and measures ul.catalogue_compile, the stored image's size, a cold load (a new connection: one query and
the Image object) and a warm load (the in-process cache). Synthetic data only.
Usage: PGDATABASE=<a fresh database with the schema> python3 benchmarks/catalogue/bench.py"""
import os, sys, time, uuid, json
H = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
sys.path.insert(0, os.path.join(H, 'engine'))
from ulp.db import Session
from ulp.pack import Loader
from ulp import catalogue
from packs.default import PACK

t = uuid.uuid4()
s = Session(t)
L = Loader(s)
L.apply(dict(PACK, tenant=f'bench-{str(t)[:8]}', principals=[{'name': 'Admin'}]), 'default'); s.commit()
A = s.one("select principal_id from ul.principal where tenant_id = ul.t()")
cc = s.one("select dim_id from ul.dim where tenant_id = ul.t() and code = 'CostCentre'")
tx = s.begin(A)
s.q("""insert into ul.definition (tenant_id, definition_id, kind, code, version, status, owner, application_id, schema_version, body, tx_from, activated_tx)
       select ul.t(), gen_random_uuid(), 'materiality', 'm' || g, 1, 'active', 'tenant', 1, 1, jsonb_build_object('threshold', g), %s, %s
       from generate_series(1, 200) g""", (tx, tx))
s.commit()
out = {}
have = 0
for target in (100_000, 1_000_000):
    tx = s.begin(A)
    s.q("""insert into ul.member (tenant_id, member_id, dim_id, code, created_tx)
           select ul.t(), 1000000 + g, %s, 'CC' || g, %s from generate_series(%s, %s) g""", (cc, tx, have + 1, target))
    s.commit(); have = target
    meta = s.one("select ul.catalogue_last_change(1, null)")
    t0 = time.perf_counter(); s.one("select ul.catalogue_compile(1, %s) is not null", (meta,)); comp = time.perf_counter() - t0
    s.one("select ul.catalogue_publish(1, %s)", (meta,)); s.commit()
    size = s.one("select bytes from ul.catalogue_image where tenant_id = ul.t() and application_id = 1 and meta_tx = %s", (meta,))
    catalogue.clear()
    s2 = Session(t)
    t0 = time.perf_counter(); catalogue.image(s2, 1); cold = time.perf_counter() - t0
    t0 = time.perf_counter(); catalogue.image(s2, 1); warm = time.perf_counter() - t0
    s2.close()
    out[target] = dict(compile_s=round(comp, 3), image_mb=round(size / 1e6, 1), cold_load_ms=round(cold * 1000, 1), warm_load_ms=round(warm * 1000, 2))
    print(target, out[target], flush=True)
gate = dict(compile_100k_under_2s=out[100_000]['compile_s'] <= 2, warm_under_50ms=out[100_000]['warm_load_ms'] <= 50,
            cold_100k_under_500ms=out[100_000]['cold_load_ms'] <= 500, size_1m_under_50mb=out[1_000_000]['image_mb'] <= 50)
print(json.dumps(dict(results=out, gate=gate), indent=1))
