# Django Ninja Boilerplate v1.15.0 — developer tasks
#
# The previous Makefile is kept at Makefile.legacy for anything not ported here.
# Run `just` with no arguments (or `just help`) to list every recipe.

set shell := ["bash", "-cu"]

compose := "docker compose"
dev := compose + " --profile dev"
uv := "uv"
django_service := "django"
db_service := "db"

# Image label version. Compose passes it to the Dockerfiles as a build arg.
export APP_VERSION := trim(read("VERSION"))

# Optional extras baked into the images, space-separated:
# `UV_EXTRAS="sentry" just prod-build`, or UV_EXTRAS=sentry in .env. Not
# exported here: an exported empty value would override .env. Compose and
# `just trivy` pass it to the Dockerfiles as a build arg.

# Extras the test suite imports: the task contract test loads every backend.
test_extras := "--extra dev --extra huey --extra django-q --extra django-rq --extra dramatiq --extra sentry"

# ---------------------------------------------------------------------------
# Help
# ---------------------------------------------------------------------------

# List every recipe
help:
    @just --list

# ---------------------------------------------------------------------------
# Development
# ---------------------------------------------------------------------------

# Compose profile for the task backend selected in .env. TASK_BACKEND is the
# single switch: Docker passes it to Django (env_file) and the worker services
# pin it, so changing it in .env changes both sides consistently.
backend-profile:
    #!/usr/bin/env bash
    set -euo pipefail
    name=$(grep -E '^TASK_BACKEND=' .env 2>/dev/null | tail -1 | cut -d= -f2 || true)
    case "${name:-celery}" in
        celery) echo celery ;;
        huey) echo huey ;;
        # The loader (api/tasks/loader.py) accepts only the underscore names.
        django_q) echo django-q ;;
        django_rq) echo django-rq ;;
        dramatiq) echo dramatiq ;;
        # No worker profile: the dev profile alone starts db, valkey, django.
        none) echo dev ;;
        *)
            echo "Unknown TASK_BACKEND '${name}' in .env" >&2
            echo "Expected one of: celery, huey, django_q, django_rq, dramatiq, none" >&2
            exit 1
            ;;
    esac

# Run Compose with the dev profile plus the task worker profile selected in
# .env. Every dev stack recipe goes through this one. A host port held by
# another project (for example its Postgres on 5433) moves to the next free
# port; ports held by this project's own containers stay.
_stack *args:
    #!/usr/bin/env bash
    set -euo pipefail
    profile="$(just backend-profile)"
    # Also resolve ports for profiles passed in, e.g. `--profile monitoring`.
    profiles=(--profile dev --profile "$profile")
    set -- {{ args }}
    while [ $# -gt 0 ]; do
        if [ "$1" = "--profile" ] && [ $# -gt 1 ]; then profiles+=(--profile "$2"); shift; fi
        shift
    done
    moved="$(python3 scripts/dev_ports.py --env "${profiles[@]}")"
    while IFS= read -r assignment; do
        [ -n "$assignment" ] || continue
        echo "dev ports: ${assignment%%=*} is busy; using ${assignment#*=}" >&2
        export "$assignment"
    done <<< "$moved"
    {{ compose }} --profile dev --profile "$profile" {{ args }}

# Report busy dev stack host ports and the free ports `just dev` would use
check-ports:
    python3 scripts/dev_ports.py --check --profile dev --profile monitoring --profile realtime --profile mail --profile mcp --profile graph --profile ai

# Start the dev stack: db, valkey, django, and the configured task worker.
# `--build` builds missing images and rebuilds images whose inputs changed,
# such as uv.lock after a pull. Cached builds take a few seconds.
dev:
    just _stack up -d --build

# Follow logs for the whole dev stack
dev-logs:
    {{ dev }} logs -f

# Stop the dev stack
down:
    just _stack down

# Stop the dev stack and remove its volumes
down-volumes:
    just _stack down -v

# Restart the dev stack from scratch: down, up, migrate
reset: down
    just _stack up -d --build
    just migrate

# Build the application images and the selected task worker
build:
    just _stack --profile prod --profile single build

# Start the dev stack (alias for `dev`)
up:
    just dev

# Start the dev stack with monitoring (Flower, Jaeger)
up-monitoring:
    just _stack --profile monitoring up -d --build

# Start the dev stack with Centrifugo
up-realtime:
    just _stack --profile realtime up -d --build

# Start the dev stack with Mailhog. Point EMAIL_* at mailhog in .env first;
# see the Email Settings block in .env.example.
up-mail:
    just _stack --profile mail up -d --build

# Start the dev stack with the MCP server (needs the `dev` extra and
# DJANGO_MCP_AUTH_TOKEN in .env)
up-mcp: _mcp-token
    just _stack --profile mcp up -d --build

# Start every dev service
up-full: _mcp-token
    just _stack --profile monitoring --profile realtime --profile mail --profile mcp up -d --build

# Stop every dev service
down-full:
    just _stack --profile monitoring --profile realtime --profile mail --profile mcp down

# Stop every dev service and remove volumes
down-volumes-full:
    just _stack --profile monitoring --profile realtime --profile mail --profile mcp down -v

# Follow logs for the dev stack
logs:
    {{ dev }} logs -f

# Follow Django logs
logs-django:
    {{ dev }} logs -f {{ django_service }}

# Open the Django shell with shell_plus
shell-plus:
    {{ dev }} exec {{ django_service }} {{ uv }} run python manage.py shell_plus

# Create a superuser with the project's command
create-superuser:
    {{ dev }} exec {{ django_service }} {{ uv }} run python manage.py create_superuser

# Hooks come from .pre-commit-config.yaml and go into this clone only.
# pre-commit refuses to install while core.hooksPath is set. When it only
# names this clone's default .git/hooks, the recipe unsets that local entry
# (same directory, no behavior change); any other hooks path stops the install.
# Install the pre-commit, commit-msg and pre-push (gauntlet-quick) git hooks
pre-commit-install:
    #!/usr/bin/env bash
    set -euo pipefail
    hooks_path=$(git config --local core.hooksPath || true)
    if [ -n "$hooks_path" ]; then
        default=$(git rev-parse --absolute-git-dir)/hooks
        if [ "$(cd "$hooks_path" 2>/dev/null && pwd -P)" != "$(cd "$default" && pwd -P)" ]; then
            echo "core.hooksPath is $hooks_path, not this clone's .git/hooks; not installing." >&2
            exit 1
        fi
        git config --local --unset core.hooksPath
    fi
    # Hooks are shared by every worktree of this clone, so pin them to the main checkout's venv.
    main_root=$(dirname "$(git rev-parse --path-format=absolute --git-common-dir)")
    {{ uv }} run --project "$main_root" --extra dev pre-commit install

# Create a worktree stack for BRANCH from BASE (default HEAD), with its own
# Compose project name and host port slot. See docs/WORKTREES.md.
wt-new branch *base:
    python3 scripts/wt.py new "{{ branch }}" {{ base }}

# Remove a worktree stack: stop its containers, drop its volumes, remove the worktree
wt-rm branch:
    python3 scripts/wt.py rm "{{ branch }}"

# List worktree stacks with their ports and running services
wt-ls:
    python3 scripts/wt.py ls

# Create .env with generated secrets, or generate the unset ones in an
# existing .env. Run it before the first `docker compose` call: Compose
# refuses to start any profile while a required secret is unset.
# Preview the key names it would change: just setup-env --dry-run
setup-env *args:
    #!/usr/bin/env bash
    set -euo pipefail
    if [ -f .env ]; then
        python3 scripts/env_secrets.py fill {{ args }}
    else
        python3 scripts/env_secrets.py create {{ args }}
    fi

# Format code (alias for `fmt`)
format: fmt

# Type-check with ty
ty:
    {{ uv }} run ty check .

# Run the whole suite without coverage
test-all:
    DJANGO_READ_DOT_ENV=0 {{ uv }} run {{ test_extras }} $(command -v rtk >/dev/null 2>&1 && echo rtk) pytest -q --no-cov

# Run any target from the legacy Makefile, with its arguments:
#   just legacy db-dump
# just legacy startapp APP=myapp
legacy +target:
    make -f Makefile.legacy {{ target }}

# List every legacy Makefile target
targets:
    make -f Makefile.legacy help

# ---------------------------------------------------------------------------
# Testing
# ---------------------------------------------------------------------------

# A changed test file runs itself; a changed app file runs <app>/tests; with no
# mapped change, every test runs. Pass paths to choose them yourself.
# Fast loop: test the files changed since HEAD (no coverage, stop on failure)
test *paths:
    #!/usr/bin/env bash
    set -euo pipefail
    targets="{{ paths }}"
    if [ -z "$targets" ]; then
        targets=$({{ uv }} run python scripts/changed_tests.py)
        echo "Changed test targets: ${targets:-none, running the whole suite}"
    fi
    # shellcheck disable=SC2086 # targets is a space-separated path list
    DJANGO_READ_DOT_ENV=0 {{ uv }} run {{ test_extras }} $(command -v rtk >/dev/null 2>&1 && echo rtk) pytest -x -q --no-cov $targets

# Test the flag-gated apps; the TEST-OPTIONAL gate runs this
test-optional:
    DJANGO_READ_DOT_ENV=0 WEBHOOKS_ENABLED=true FILES_ENABLED=true ORGANIZATIONS_ENABLED=true NOTIFICATIONS_ENABLED=true BILLING_ENABLED=true {{ uv }} run {{ test_extras }} pytest webhooks files organizations notifications billing -q --no-cov

# Run the suite with a coverage report (informational; there is no floor)
test-coverage:
    DJANGO_READ_DOT_ENV=0 {{ uv }} run {{ test_extras }} pytest --cov=core --cov=todos --cov-report=term-missing

# Run the full suite against Postgres, then tear down.
# Host ports are offset from the defaults so this works while a local
# Postgres (5432) or Valkey (6379) is already running.
test-integration:
    #!/usr/bin/env bash
    set -euo pipefail
    export POSTGRES_PORT="${TEST_POSTGRES_PORT:-5434}" VALKEY_PORT="${TEST_VALKEY_PORT:-6381}"
    moved="$(python3 scripts/dev_ports.py --env --profile test)"
    while IFS= read -r assignment; do
        [ -n "$assignment" ] || continue
        echo "test ports: ${assignment%%=*} is busy; using ${assignment#*=}" >&2
        export "$assignment"
    done <<< "$moved"
    pg_port="$POSTGRES_PORT"
    valkey_port="$VALKEY_PORT"
    trap 'POSTGRES_PORT=$pg_port VALKEY_PORT=$valkey_port {{ compose }} --profile test down' EXIT
    POSTGRES_PORT=$pg_port VALKEY_PORT=$valkey_port {{ compose }} --profile test up -d --wait {{ db_service }} valkey
    DJANGO_READ_DOT_ENV=1 DB_HOST=127.0.0.1 DB_PORT=$pg_port TEST_DB=postgres {{ uv }} run {{ test_extras }} pytest

# Report whether upgrading to a target Django release (6.0 or 6.1) is safe.
# Lists install blockers, declared-support gaps, deprecated first-party code,
# and django-upgrade fixes. Add --run-tests to run the suite on the target.
# Exit: 0 SAFE, 1 BLOCKED, 2 SAFE WITH WARNINGS, 3 usage. See DEPENDENCIES.md.
django-upgrade-check target *args:
    {{ uv }} run {{ test_extras }} python scripts/django_upgrade_check.py {{ target }} {{ args }}

# Run the Postgres-only tests (core.ai owner scoping, concurrent refresh) on a
# throwaway pgvector container. Also the AI-DB gauntlet gate; needs Docker.
test-ai-db *args:
    {{ uv }} run python scripts/test_ai_db.py {{ args }}

# Re-run tests whenever a Python file changes (polls, needs no extra tools)
test-watch:
    #!/usr/bin/env bash
    set -euo pipefail
    stamp=$(mktemp)
    trap 'rm -f "$stamp"' EXIT
    touch "$stamp"
    while true; do
        DJANGO_READ_DOT_ENV=0 {{ uv }} run {{ test_extras }} pytest -x -q --no-cov || true
        while :; do
            sleep 2
            changed=$(find . -path ./.venv -prune -o -name '*.py' -newer "$stamp" -print -quit)
            if [ -n "$changed" ]; then
                touch "$stamp"
                break
            fi
        done
    done

# ---------------------------------------------------------------------------
# Database
# ---------------------------------------------------------------------------

# Run Django migrations
migrate:
    {{ dev }} exec {{ django_service }} {{ uv }} run python manage.py migrate

# Create Django migrations
makemigrations:
    {{ dev }} exec {{ django_service }} {{ uv }} run python manage.py makemigrations

# Leaf check, django-safe-migrations on the diff against origin/main, no merge files.
# Migrations are linearized, never merged: never `makemigrations --merge`.
migrations-check:
    python3 scripts/db/check_migrations.py

# Fix a migration conflict: a dry run. `just migrations-renumber --apply` writes the
# renames, re-checks and migrates a scratch Postgres.
migrations-renumber *args:
    python3 scripts/db/renumber_migrations.py {{ args }}

# Open the Django shell
shell:
    {{ dev }} exec {{ django_service }} {{ uv }} run python manage.py shell

# Open a psql shell on the dev database
db-shell:
    {{ dev }} exec {{ db_service }} psql -U postgres -d boilerplate_db

# Load development sample data (users, todos)
seed:
    {{ dev }} exec {{ django_service }} {{ uv }} run python manage.py seed_data

# Regenerate the codebase atlas data file
update-architecture:
    {{ dev }} exec {{ django_service }} {{ uv }} run python manage.py atlas

# Diagnose the dev environment and run the safe repairs. --check only
# diagnoses; --yes also migrates, removes merged agent worktrees and fills
# .env secrets; --json prints a read-only report for agents
doctor *args:
    ./scripts/doctor.sh {{ args }}

# Read-only session summary for agents: git, tickets, journeys, gauntlet, OpenAPI
agent-status *args:
    {{ uv }} run python scripts/agent_status.py {{ args }}

# Compact session start for agents: worktree, stack, gauntlet and next ticket
agent-start:
    {{ uv }} -q run python scripts/agent_status.py --brief

# ---------------------------------------------------------------------------
# MCP
# ---------------------------------------------------------------------------

# Fail early when .env has no DJANGO_MCP_AUTH_TOKEN of 32+ characters. The
# container runs scripts/run_dev_mcp.py, which enforces the same rule.
_mcp-token:
    #!/usr/bin/env bash
    set -euo pipefail
    token=$(grep -E '^DJANGO_MCP_AUTH_TOKEN=' .env 2>/dev/null | tail -1 | cut -d= -f2- || true)
    if [ "${#token}" -lt 32 ]; then
        echo "Set DJANGO_MCP_AUTH_TOKEN (32+ characters) in .env: openssl rand -hex 32" >&2
        exit 1
    fi

# Start the django-ai-boost SSE server on 127.0.0.1:8001 (bearer token required)
mcp: _mcp-token
    {{ dev }} up -d --build mcp

# Follow MCP server logs
mcp-logs:
    {{ dev }} logs -f mcp

# ---------------------------------------------------------------------------
# Search
# ---------------------------------------------------------------------------

# Search the repo with ripgrep
search pattern *paths='.':
    rg --smart-case {{ pattern }} {{ paths }}

# ---------------------------------------------------------------------------
# Quality
# ---------------------------------------------------------------------------
# `--extra dev` installs the locked quality tools; plain `uv run` in a fresh
# clone would fall back to whatever ruff/mypy/bandit is on PATH.

# Lint with Ruff
lint:
    {{ uv }} run --extra dev $(command -v rtk >/dev/null 2>&1 && echo rtk) ruff check .

# Lint and apply safe fixes
lint-fix:
    {{ uv }} run --extra dev ruff check . --fix

# Format with Ruff
fmt:
    {{ uv }} run --extra dev ruff format .

# Check formatting without writing
format-check:
    {{ uv }} run --extra dev ruff format --check .

# Type-check with mypy
typecheck:
    {{ uv }} run --extra dev mypy .

# Run the quick gauntlet (skips audit and docker)
check-all:
    {{ uv }} run --extra dev python scripts/gauntlet.py --quick --verbose

# Run the quick gauntlet (one line per gate; full logs in .gauntlet/last/)
gauntlet-quick:
    {{ uv }} run --extra dev python scripts/gauntlet.py --quick

# Run every gauntlet gate
gauntlet:
    {{ uv }} run --extra dev python scripts/gauntlet.py

# Run the gauntlet in CI mode with a JSON report
gauntlet-ci:
    {{ uv }} run --extra dev python scripts/gauntlet.py --ci --report

# Run one gauntlet gate (for example: just gauntlet-gate lint)
gauntlet-gate gate:
    {{ uv }} run --extra dev python scripts/gauntlet.py --gate {{ gate }}

# Check code conventions
check-conventions:
    {{ uv }} run python scripts/check_conventions.py

# Check cross-stack consistency
check-cross-stack:
    {{ uv }} run python scripts/check_cross_stack.py

# Run every code generator in a throwaway worktree and test the output
# (the GENERATORS gate; about 2 minutes). Subset: just check-generators --only team
check-generators *args:
    {{ uv }} run python scripts/check_generators.py {{ args }}

# Check architecture constraints
check-arch:
    {{ uv }} run python scripts/check_architecture.py --all

# Check API app layout contract
check-app-shape:
    {{ uv }} run python scripts/check_app_shape.py --all

# Check that FEATURES.md, journey specs and Playwright tags agree
check-journeys:
    {{ uv }} run python scripts/check_journeys.py

# Check AGENTS.md and the skills: length, links, commands, frontmatter
# (AGENT-DOCS gate; stdlib only, so it runs without uv sync)
check-agent-docs:
    python3 scripts/check_agent_docs.py

# Check a frontend against this API: journey tests and its OpenAPI copy.
# Example: just sync-frontend ../boilerplates/react-rsbuild-boilerplate --check
sync-frontend path *args:
    {{ uv }} run python scripts/sync_frontend.py {{ path }} {{ args }}

# Ticket queue: just tickets check | next --tier small | show T-001 | claim T-001
tickets *args:
    {{ uv }} run python scripts/tickets.py {{ args }}

# One worker-loop iteration: claim, agent, verify (one retry), PR or draft PR.
# Needs WORKER_AGENT_CMD. Preview with: just worker-once --dry-run
worker-once *args:
    {{ uv }} run python scripts/worker_once.py {{ args }}

# Compare or copy portable modules into another backend: just adopt status --target ../my-api
adopt *args:
    {{ uv }} run python scripts/adopt.py {{ args }}

# Export the OpenAPI contract to docs/openapi/openapi.json (sorted keys)
openapi:
    DJANGO_SETTINGS_MODULE=api.settings.test SECRET_KEY=openapi-export-not-a-secret {{ uv }} run python manage.py export_openapi

# Fail if docs/openapi/openapi.json is stale, then check schema parity
openapi-check:
    DJANGO_SETTINGS_MODULE=api.settings.test SECRET_KEY=openapi-export-not-a-secret {{ uv }} run python manage.py export_openapi --check
    {{ uv }} run python scripts/check_schema_parity.py

# Run the security scan
security-scan:
    {{ uv }} run --extra dev bandit -c pyproject.toml -r .

# Check that tool and service versions match across pyproject, Docker, hooks
check-drift:
    {{ uv }} run python scripts/check_version_drift.py

# Audit every locked package with pip-audit (blocking; see pip-audit-allowlist.toml)
audit:
    {{ uv }} run --extra dev python scripts/audit_dependencies.py

# Pinned versions for `just security-full`. semgrep_rules_ref is a commit of
# github.com/semgrep/semgrep-rules, so the ruleset only changes when you bump it.
semgrep_version := "1.179.0"
semgrep_rules_ref := "a84ff9cc2453ca91d581380de4b8b3f272f6f4be"
cyclonedx_version := "7.5.0"
trivy_version := "0.75.0"

# Optional deep scan, not a gauntlet gate: bandit, audit, semgrep, SBOM, trivy.
# Runs every step even when one fails, then fails if any step failed.
security-full:
    #!/usr/bin/env bash
    set -uo pipefail
    failed=()
    for step in security-scan audit semgrep sbom trivy; do
        echo "==> just $step"
        just "$step" || failed+=("$step")
    done
    if [ ${#failed[@]} -gt 0 ]; then
        echo "security-full: failed steps: ${failed[*]}" >&2
        exit 1
    fi
    echo "security-full: every step passed"

# Scan with semgrep using the pinned semgrep-rules commit (Django, JWT, security)
semgrep:
    #!/usr/bin/env bash
    set -euo pipefail
    rules="${XDG_CACHE_HOME:-$HOME/.cache}/django-ninja-boilerplate/semgrep-rules-{{ semgrep_rules_ref }}"
    if [ ! -d "$rules/.git" ]; then
        git init -q "$rules"
        git -C "$rules" fetch -q --depth 1 https://github.com/semgrep/semgrep-rules.git {{ semgrep_rules_ref }}
        git -C "$rules" checkout -q FETCH_HEAD
    fi
    uvx semgrep=={{ semgrep_version }} scan --metrics=off --error \
        --config "$rules/python/django" \
        --config "$rules/python/lang/security" \
        --config "$rules/python/jwt" .

# Write a CycloneDX SBOM of every locked package to build/sbom.cdx.json
sbom:
    #!/usr/bin/env bash
    set -euo pipefail
    mkdir -p build
    requirements=$(mktemp)
    trap 'rm -f "$requirements"' EXIT
    {{ uv }} export --frozen --all-extras --no-emit-project --quiet --output-file "$requirements"
    uvx --from cyclonedx-bom=={{ cyclonedx_version }} cyclonedx-py requirements "$requirements" \
        --output-format JSON --output-file build/sbom.cdx.json
    echo "Wrote build/sbom.cdx.json"

# Build the production image on a freshly pulled base and scan it with trivy
# (HIGH/CRITICAL with a fix available fail)
trivy:
    docker build --pull --target production --build-arg APP_VERSION --build-arg UV_EXTRAS --tag django-ninja-boilerplate:scan .
    docker run --rm -v /var/run/docker.sock:/var/run/docker.sock \
        -v "$HOME/.cache/trivy:/root/.cache/trivy" aquasec/trivy:{{ trivy_version }} \
        image --exit-code 1 --severity HIGH,CRITICAL --ignore-unfixed django-ninja-boilerplate:scan

# ---------------------------------------------------------------------------
# Setup
# ---------------------------------------------------------------------------

# Configure through the CLI, then build and prepare the selected stack
setup *args:
    {{ uv }} run --project cli dnm setup {{ args }}

# Non-interactive setup stages called by `dnm setup`
setup-services:
    python3 scripts/env_secrets.py fill
    ./scripts/doctor.sh
    # --wait keeps `just migrate` from racing the container's own migrate.
    just _stack up -d --build --wait
    just migrate
    just create-superuser
    just wait-for-api

# Wait until the API answers its health check
wait-for-api:
    #!/usr/bin/env bash
    set -euo pipefail
    port="$(python3 scripts/dev_ports.py --port DJANGO_PORT)"
    for _ in $(seq 1 60); do
        if curl -fsS "http://localhost:${port}/api/health/" >/dev/null 2>&1; then
            echo "API is up: http://localhost:${port}/api/docs"
            exit 0
        fi
        sleep 1
    done
    echo "The API did not answer /api/health/ on port ${port} within 60s." >&2
    echo "Check the logs with: just logs-django" >&2
    exit 1

# Clone to running API in under two minutes
quickstart:
    ./scripts/quickstart.sh

# Quickstart with minimal seed data
quickstart-minimal:
    ./scripts/quickstart.sh --minimal

# Quickstart without Docker (local Python)
quickstart-local:
    ./scripts/quickstart.sh --no-docker

# Quickstart for CI: no browser, no prompts
quickstart-ci:
    ./scripts/quickstart.sh --ci

# ---------------------------------------------------------------------------
# Production
# ---------------------------------------------------------------------------

# Build the production images
prod-build:
    {{ compose }} --profile prod build

# Start the production stack
prod-up:
    {{ compose }} --profile prod up -d

# Stop the production stack
prod-down:
    {{ compose }} --profile prod down

# Follow production logs
prod-logs:
    {{ compose }} --profile prod logs -f

# Build the single-container production image
single-build:
    {{ compose }} --profile single build

# Start the single-container stack
single-up:
    {{ compose }} --profile single up -d

# Stop the single-container stack
single-down:
    {{ compose }} --profile single down

# Follow single-container logs
single-logs:
    {{ compose }} --profile single logs -f

# ---------------------------------------------------------------------------
# Deploy
# ---------------------------------------------------------------------------

# Deploy to the configured provider (set DEPLOY_PROVIDER in .env.deploy)
deploy:
    ./scripts/deploy.sh

# Show what deploy would do without executing
deploy-dry-run:
    ./scripts/deploy.sh --dry-run

# Deploy to a VPS over SSH
deploy-vps:
    ./scripts/deploy.sh --provider vps

# Deploy with pre-deploy lint and tests
deploy-safe:
    ./scripts/deploy.sh --provider vps --skip-checks=false

# One-time setup: install provider CLIs and authenticate
deploy-setup:
    ./scripts/deploy-setup.sh

# Bump the version, commit, and tag locally. Pass a version and --push to
# publish, for example: just release 1.12.0 --push
release *args:
    {{ uv }} run python scripts/release.py {{ args }}

# Preview the version bump without writing anything (optional X.Y.Z version)
release-dry-run *args:
    {{ uv }} run python scripts/release.py --dry-run {{ args }}

# Check deployment status for the configured provider
deploy-status:
    ./scripts/deploy.sh --status

# Tail deployment logs for the configured provider
deploy-logs:
    ./scripts/deploy.sh --logs

# Roll back to the previous deployment
deploy-rollback:
    ./scripts/deploy.sh --rollback
