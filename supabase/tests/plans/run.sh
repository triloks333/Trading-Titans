#!/usr/bin/env bash
# Runs the plan migrations and the real payment functions against a throwaway
# local Postgres (16+) and a fake Razorpay. Nothing here touches the Supabase
# project or takes a payment. Needs deno.
#   PGHOST=/tmp PGPORT=54329 PGUSER=postgres ./supabase/tests/plans/run.sh
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
export PGDATABASE=plans_test
psql -q -d postgres -c "drop database if exists plans_test" -c "create database plans_test"
psql -q -f "$here/stub.sql" 2>/dev/null || true   # roles may already exist
for m in 20261230000000_plan_ends_and_reminder 20270101000000_prices_under_100; do
  psql -q -v ON_ERROR_STOP=1 -f "$here/../../migrations/$m.sql" >/dev/null
  psql -q -v ON_ERROR_STOP=1 -f "$here/../../migrations/$m.sql" >/dev/null   # running it twice changes nothing
done
deno test -A --no-check --no-lock --node-modules-dir=none --import-map "$here/import_map.json" "$here/plans_test.ts"
