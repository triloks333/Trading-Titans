#!/usr/bin/env bash
# Runs the friends migrations and their tests against a throwaway local Postgres
# (16+). Nothing here touches the Supabase project.
#   PGHOST=/tmp PGPORT=54329 PGUSER=postgres ./supabase/tests/friends/run.sh
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
m="$here/../../migrations"
db() { psql -q -d friends_test -v ON_ERROR_STOP=1 "$@" >/dev/null; }
psql -q -c "drop database if exists friends_test" -c "create database friends_test"
psql -q -d friends_test -f "$here/stub.sql" 2>/dev/null || true   # roles may already exist
db -f "$m/20261222090000_chat_alerts_mentions_and_replies.sql"
db -f "$m/20261224000000_friends.sql"
db -f "$here/friends_test.sql"
if [ -f "$m/20261224000100_friends_chat.sql" ]; then
  db -f "$m/20261224000100_friends_chat.sql"
  db -f "$here/friends_chat_test.sql"
fi
echo "friends: all checks passed"
