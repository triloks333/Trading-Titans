#!/usr/bin/env bash
# Runs the order migration and the real order functions against a throwaway local
# Postgres (16+). Nothing here touches the Supabase project. Needs deno.
#   PGHOST=/tmp PGPORT=54329 PGUSER=postgres ./supabase/tests/orders/run.sh
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
psql -q -d postgres -c "drop database if exists orders_test" -c "create database orders_test"
psql -q -d orders_test -f "$here/stub.sql" 2>/dev/null || true   # roles may already exist
psql -q -d orders_test -v ON_ERROR_STOP=1 -f "$here/../../migrations/20261222000000_orders_wait_stop_loss_amount.sql" >/dev/null
psql -q -d orders_test -v ON_ERROR_STOP=1 -f "$here/../../migrations/20261223000000_option_vols.sql" >/dev/null
psql -q -d orders_test -v ON_ERROR_STOP=1 -f "$here/../../migrations/20261223000200_option_vols_new_app_only.sql" >/dev/null
deno test -A --no-check --no-lock --node-modules-dir=none --import-map "$here/import_map.json" "$here/orders_test.ts"
