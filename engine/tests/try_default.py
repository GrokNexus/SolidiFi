import sys, uuid; sys.path.insert(0, __import__('os').environ.get('UL_ROOT', '.'))
from ulp.db import Session, catalog_fingerprint
from ulp.pack import Loader
from packs.default import PACK
fp0 = catalog_fingerprint()
t = uuid.uuid4(); s = Session(t)
p = dict(PACK, tenant='blank', principals=[{'name': 'Admin'}, {'name': 'Approver'}])
L = Loader(s); print(L.apply(p, 'default')); s.commit()
print(s.q("select * from ul.run_checks(1, '2026-06-30')"))
print(fp0 == catalog_fingerprint())
