#!/usr/bin/env bash
# Runs the Weekly Contests migrations and their tests against a throwaway local
# Postgres (16+). Nothing here touches the Supabase project.
#   PGHOST=/tmp PGPORT=54329 PGUSER=postgres ./supabase/tests/contests/run.sh
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
mig="$here/../../migrations/20261212000000_weekly_contests.sql"
psql -q -c "drop database if exists contests_test" -c "create database contests_test"
psql -q -d contests_test -f "$here/stub.sql" 2>/dev/null || true   # roles may already exist
psql -q -d contests_test -v ON_ERROR_STOP=1 -f "$mig" >/dev/null
psql -q -d contests_test -v ON_ERROR_STOP=1 -f "$here/../../migrations/20261223000050_cup_us_stocks.sql" >/dev/null
psql -q -d contests_test -v ON_ERROR_STOP=1 -f "$here/../../migrations/20261223000100_cup_board_everyone.sql" >/dev/null
psql -q -d contests_test -v ON_ERROR_STOP=1 -f "$here/../../migrations/20261224010000_cup_prize_and_trade_reminder.sql" >/dev/null
# The production wallet statement trigger, so the prize's label is tested for real.
sed -n '/^CREATE OR REPLACE FUNCTION public.record_wallet_transaction/,/^\$\$;/p;/^CREATE TRIGGER trg_wallet_tx_on_balance_change/,/;/p' \
  "$here/../../migrations/20260821000000_wallet_transactions_ledger.sql" | psql -q -d contests_test -v ON_ERROR_STOP=1
psql -q -d contests_test -v ON_ERROR_STOP=1 -f "$here/test.sql"
psql -q -d contests_test -v ON_ERROR_STOP=1 -f "$here/us_stocks_test.sql"
psql -q -d contests_test -v ON_ERROR_STOP=1 -f "$here/board_test.sql"
psql -q -d contests_test -v ON_ERROR_STOP=1 -f "$here/prize_test.sql"
echo "contests: all checks passed"
