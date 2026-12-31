#!/usr/bin/env bash
# E2E_DB_BUILD step: build the harness's new database with SignatureGate's guarded reset (e2e/database.mjs).
set -euo pipefail
root="$(cd "$(dirname "$0")/../.." && pwd)"
node "$root/e2e/database.mjs" reset
psql -X -q -v ON_ERROR_STOP=1 -f "$root/db/seeds/organization_terminology.sql" >/dev/null
node "$root/e2e/database.mjs" check
