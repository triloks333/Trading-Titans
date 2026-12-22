#!/usr/bin/env bash
# Runs the push token migration and its tests against a throwaway local
# Postgres (16+). Nothing here touches the Supabase project.
#   PGHOST=/tmp PGPORT=54329 PGUSER=postgres ./supabase/tests/push_tokens/run.sh
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
mig="$here/../../migrations/20261222150000_push_token_follows_account.sql"
psql -q -c "drop database if exists push_tokens_test" -c "create database push_tokens_test"
psql -q -d push_tokens_test -f "$here/stub.sql" 2>/dev/null || true   # roles may already exist
psql -q -d push_tokens_test -v ON_ERROR_STOP=1 -f "$mig" >/dev/null
psql -q -d push_tokens_test -v ON_ERROR_STOP=1 -f "$here/test.sql"
echo "push tokens: all checks passed"
