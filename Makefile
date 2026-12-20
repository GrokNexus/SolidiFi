# SolidiFi: one entry point for every routine job. `make help` lists them.
SHELL := /bin/bash
PY ?= python3
export PGHOST ?= /tmp
export PGPORT ?= 5544
export PGUSER ?= postgres
PGDATA ?= $(CURDIR)/.pgdata
PGBIN ?= $(shell pg_config --bindir 2>/dev/null || echo /usr/lib/postgresql/16/bin)
T ?=

.PHONY: help deps db-local db-local-stop db-up db-down schema db test test-all scale canvas tracker check lint import-v3

help:            ## list the targets
	@grep -E '^[a-z0-9-]+:.*## ' $(MAKEFILE_LIST) | sed 's/:.*## /\t/' | expand -t 18

deps:            ## install the engine's Python dependencies (read from engine/pyproject.toml)
	$(PY) -m pip install $$($(PY) -c "import tomllib;print(' '.join(tomllib.load(open('engine/pyproject.toml','rb'))['project']['dependencies']))")

db-local:        ## start a local PostgreSQL 16 on /tmp:5544 with no Docker (data in .pgdata/)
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

canvas:          ## regenerate the design canvas pages from web/canvas/src
	cd web/canvas && $(PY) gen.py

tracker:         ## rebuild the work tracker page
	cd tools/tracker && $(PY) build.py

lint:            ## Python errors that would break at run time (ruff, real errors only)
	cd engine && $(PY) -m ruff check .

check:           ## repo rules: text diagrams only, no secrets files, scripts parse, Python compiles
	sh scripts/check-repo.sh

import-v3:       ## one-off: bring the v3 code in (SRC=/path/to/universal-ledger-vnext)
	sh scripts/import-v3.sh "$(SRC)"
