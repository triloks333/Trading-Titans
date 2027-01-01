#!/usr/bin/env bash
# Runs the 30-day chat clean-up against a throwaway local Postgres (16+). Nothing
# here touches the Supabase project.
#   PGHOST=/tmp PGPORT=54329 PGUSER=postgres ./supabase/tests/chat_30_days/run.sh
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
m="$here/../../migrations"
db() { psql -q -d chat_30_days_test -v ON_ERROR_STOP=1 "$@" >/dev/null; }
psql -q -c "drop database if exists chat_30_days_test" -c "create database chat_30_days_test"
psql -q -d chat_30_days_test -f "$here/../friends/stub.sql" 2>/dev/null || true   # roles may already exist
db -f "$here/stub.sql"
db -f "$m/20261222090000_chat_alerts_mentions_and_replies.sql"
db -f "$m/20261224000010_friends.sql"
db -f "$m/20261224000020_friends_chat.sql"
db -f "$m/20261225000010_friend_chats_and_word_rules.sql"
db -f "$here/data.sql"
db -f "$m/20261226000000_chat_30_days.sql"
db -f "$m/20261226000000_chat_30_days.sql"   # running it twice changes nothing
db -f "$here/test.sql"
echo "chat 30 days: all checks passed"
