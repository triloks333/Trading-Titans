#!/usr/bin/env bash
# Runs the Titans Room alerts migration and its tests against a throwaway local
# Postgres (16+). Nothing here touches the Supabase project.
#   PGHOST=/tmp PGPORT=54329 PGUSER=postgres ./supabase/tests/chat_alerts/run.sh
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
mig="$here/../../migrations/20261222090000_chat_alerts_mentions_and_replies.sql"
psql -q -c "drop database if exists chat_alerts_test" -c "create database chat_alerts_test"
psql -q -d chat_alerts_test -f "$here/stub.sql" 2>/dev/null || true   # roles may already exist
psql -q -d chat_alerts_test -v ON_ERROR_STOP=1 -f "$mig" >/dev/null
psql -q -d chat_alerts_test -v ON_ERROR_STOP=1 -f "$here/test.sql"
echo "chat alerts: all checks passed"
