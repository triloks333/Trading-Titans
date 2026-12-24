#!/usr/bin/env bash
# Runs the profile photo, public profile and edit profile migrations and their tests against a
# throwaway local Postgres (16+). Nothing here touches the Supabase project.
#   PGHOST=/tmp PGPORT=54329 PGUSER=postgres ./supabase/tests/profiles/run.sh
set -euo pipefail
export PGOPTIONS="-c client_min_messages=warning"
here="$(cd "$(dirname "$0")" && pwd)"
mig="$here/../../migrations"
psql -q -c "drop database if exists profiles_test" -c "create database profiles_test"
psql -q -d profiles_test -f "$here/../contests/stub.sql" 2>/dev/null || true   # roles may already exist
run() { psql -q -d profiles_test -v ON_ERROR_STOP=1 "$@"; }
for f in 20261212000000_weekly_contests 20261223000050_cup_us_stocks 20261223000100_cup_board_everyone; do
  run -f "$mig/$f.sql" >/dev/null
done
run -f "$here/stub.sql"
run -f "$mig/20261224000000_profile_photos_and_public_profiles.sql" >/dev/null
run -f "$mig/20261224000000_profile_photos_and_public_profiles.sql" >/dev/null   # safe to run twice
run -f "$mig/20261225000000_edit_profile.sql" >/dev/null
run -f "$mig/20261225000000_edit_profile.sql" >/dev/null
run -At -f "$here/test.sql" | grep '^ok'
echo "profiles: all checks passed"
