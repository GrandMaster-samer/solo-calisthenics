#!/usr/bin/env bash
# Runs the SQL migrations and their tests on a throwaway PostgreSQL database.
#   PGHOST=... PGPORT=... PGUSER=postgres supabase/tests/run.sh
set -euo pipefail
cd "$(dirname "$0")/.."
db="solo_test_$$"
psql -q -v ON_ERROR_STOP=1 -d postgres -c "create database $db"
trap 'psql -q -d postgres -c "drop database if exists $db" >/dev/null' EXIT
run() { psql -q -v ON_ERROR_STOP=1 -d "$db" -f "$1" >/dev/null; echo "ok  $1"; }
run tests/supabase_stub.sql
run setup.sql
run migrations/002_exercise_clips.sql
run migrations/003_community_clips.sql
psql -q -v ON_ERROR_STOP=1 -d "$db" -f tests/community_clips_test.sql -o /dev/null; echo "ok  tests/community_clips_test.sql"
# The documented first step of each rollback: empty the bucket.
psql -q -v ON_ERROR_STOP=1 -d "$db" -c "delete from storage.objects where bucket_id = 'community-uploads'"
run migrations/003_community_clips_down.sql
run migrations/003_community_clips.sql   # re-apply after rollback
psql -q -v ON_ERROR_STOP=1 -d "$db" -c "delete from storage.objects where bucket_id = 'exercise-clips'"
run migrations/002_exercise_clips_down.sql
echo "all migration tests passed"
