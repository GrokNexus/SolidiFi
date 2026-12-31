# SolidiFi: one entry point for every routine job. `make help` lists them.
SHELL := /bin/bash
PY ?= python3
export PGHOST ?= /tmp
export PGPORT ?= 5544
export PGUSER ?= postgres
PGDATA ?= $(CURDIR)/.pgdata
PGBIN ?= $(shell pg_config --bindir 2>/dev/null || echo /usr/lib/postgresql/16/bin)
T ?=

.PHONY: web web-e2e demo gateway-dev deps-gateway check-rls check-migrations help deps deps-parquet deps-dev db-local db-local-stop db-up db-down schema db test test-all scale test-harness canvas tracker check lint ci import-v3

help:            ## list the targets
	@grep -E '^[a-z0-9-]+:.*## ' $(MAKEFILE_LIST) | sed 's/:.*## /\t/' | expand -t 18

deps:            ## install the engine's Python dependencies (read from engine/pyproject.toml)
	$(PY) -m pip install $$($(PY) -c "import tomllib;print(' '.join(tomllib.load(open('engine/pyproject.toml','rb'))['project']['dependencies']))")

deps-parquet:    ## install pyarrow, the engine's parquet extra, for t18's Parquet export check (decision 128; CI installs it)
	$(PY) -m pip install $$($(PY) -c "import tomllib;print(' '.join(tomllib.load(open('engine/pyproject.toml','rb'))['project']['optional-dependencies']['parquet']))")

deps-dev:        ## install the lint tool (ruff)
	$(PY) -m pip install "ruff>=0.5"

deps-gateway:    ## install the gateway's Python dependencies, pinned so api/openapi.json is the same everywhere (ADR 0008)
	$(PY) -m pip install "fastapi==0.168.5" "pydantic==2.13.5" "pydantic-core==2.46.5" "starlette==1.7.0" "uvicorn==0.55.0" "httpx==0.29.0"

web:             ## build the web app (generated client checked, types checked) and run its unit checks (ADR 0008)
	cd web/app && npm ci && npm run build && node --experimental-strip-types tests/grid_unit.ts

web-e2e:         ## browser test: a fresh database, the gateway serving the built app, Playwright (after make web)
	cd web/app && npx playwright test

demo:            ## the Opex demo (M1): a fresh database, the gateway on 127.0.0.1:8765 serving the built app (after make web)
	$(PY) api/dev_server.py 8765

gateway-dev:     ## the gateway on 127.0.0.1:8765 over a fresh demo database, serving the built web app
	$(PY) api/dev_server.py 8765

db-local:        ## start PostgreSQL 16 on /tmp:5544 with no Docker (data in .pgdata/; as a normal user, not root)
	@if [ "$$(id -u)" = "0" ]; then echo "db-local: PostgreSQL will not run as root. Use a normal user, or make db-up (Docker)."; exit 1; fi
	@[ -d "$(PGDATA)" ] || $(PGBIN)/initdb -D "$(PGDATA)" -U postgres -A trust >/dev/null
	@$(PGBIN)/pg_ctl -D "$(PGDATA)" -o "-p 5544 -k /tmp -c listen_addresses=''" -l "$(PGDATA)/server.log" -w status >/dev/null 2>&1 \
	  || $(PGBIN)/pg_ctl -D "$(PGDATA)" -o "-p 5544 -k /tmp -c listen_addresses=''" -l "$(PGDATA)/server.log" -w start
	@echo "PostgreSQL 16 on /tmp:5544"

db-local-stop:   ## stop the local server
	$(PGBIN)/pg_ctl -D "$(PGDATA)" stop

db-up:           ## start PostgreSQL 16 in Docker on localhost:5544 (then: export PGHOST=localhost)
	docker compose up -d --wait db

db-down:         ## stop the Docker database
	docker compose down

schema:          ## build db/build/schema-v3.sql from db/parts/
	sh db/build_schema.sh

db: schema       ## fresh database "lm" loaded with the schema
	SKIP_BUILD=1 sh db/setup_db.sh lm

test:            ## functional tests t01 to t19, each on its own database (T=t07 for one, T="t08 S M" with arguments)
	$(PY) engine/tests/run_all.py $(if $(T),"$(T)",--functional)

test-all:        ## functional tests, then the scale runs (long: up to an hour each)
	$(PY) engine/tests/run_all.py

scale:           ## only the scale runs
	$(PY) engine/tests/run_all.py t05 "t08 S M" "t08 L" "t17 scale"

test-harness:    ## test the repo's own machinery: hooks, and the import plus run_all on a stand-in (needs the database)
	$(PY) scripts/test_hooks.py
	sh scripts/test_import.sh

canvas:          ## regenerate the design canvas pages from web/canvas/src
	@if [ ! -f web/canvas/gen.py ]; then echo "canvas: web/canvas/gen.py arrives with the v3 import (ROADMAP M0.2)"; exit 2; fi
	cd web/canvas && $(PY) gen.py

tracker:         ## rebuild the work tracker page (reads platform-v3.md and engine/results/run_all.json)
	@if [ ! -f tools/tracker/build.py ]; then echo "tracker: tools/tracker/build.py arrives with the v3 import (ROADMAP M0.2)"; exit 2; fi
	cd tools/tracker && $(PY) build.py

lint:            ## Python errors that would break at run time (ruff, real errors only; make deps-dev first)
	@if ! $(PY) -m ruff --version >/dev/null 2>&1; then echo "lint: ruff is not installed; run make deps-dev"; exit 2; fi
	$(PY) -m ruff check --config engine/pyproject.toml engine api scripts .claude/hooks

check:           ## repo rules: text diagrams only, one design, no secrets, links, decisions have tests, code compiles
	sh scripts/check-repo.sh
	$(PY) scripts/check_decisions.py

check-rls:       ## tenant isolation holds when a non-superuser owner builds the schema (needs the database)
	sh scripts/check_rls.sh

check-migrations: ## baseline + db/migrations == a fresh build from db/parts (needs the database and git history)
	sh scripts/check_migrations.sh

ci:              ## what CI runs, locally: check, lint, harness tests, then the schema and the functional tests
	$(MAKE) check
	$(MAKE) lint
	$(MAKE) test-harness
	$(MAKE) db
	$(MAKE) test

import-v3:       ## one-off: bring the v3 code in (SRC=/path/to/universal-ledger-vnext)
	sh scripts/import-v3.sh "$(SRC)"
