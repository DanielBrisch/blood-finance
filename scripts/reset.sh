#!/usr/bin/env bash
# Stops everything and deletes local data: ledger, `pix` database, cache and this project's queues.
# Usage: scripts/reset.sh [environment file, default .env.mock]
set -euo pipefail
cd "$(dirname "$0")/.."
set -a; . "${1:-.env.mock}"; set +a
scripts/stop.sh
sleep 0.5
rm -f .data/0.tigerbeetle .data/temporal.db*
psql -q "$POSTGRES_URL" -v ON_ERROR_STOP=1 -c 'SET client_min_messages = warning' -c 'DROP SCHEMA public CASCADE' -c 'CREATE SCHEMA public'
for m in db/migrations/*.sql; do psql -q "$POSTGRES_URL" -v ON_ERROR_STOP=1 -f "$m"; done
redis-cli -u "$REDIS_URL" --scan --pattern 'idem:*' | xargs -r -n 500 redis-cli -u "$REDIS_URL" del >/dev/null
redis-cli -u "$REDIS_URL" --scan --pattern 'dict:*' | xargs -r -n 500 redis-cli -u "$REDIS_URL" del >/dev/null
[ ! -x bin/loadgen ] || bin/loadgen purge-queues
