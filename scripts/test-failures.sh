#!/usr/bin/env bash
# Short load with the SPI failing and the worker and the CDC killed midway. In the end, the money must balance.
# Usage: scripts/test-failures.sh [load seconds] [concurrent clients]
set -euo pipefail
cd "$(dirname "$0")/.."
scripts/stop.sh workflows temporal worker api spi-sim cdc
scripts/start.sh .env.failures
scripts/start-temporal.sh .env.failures
set -a; . ./.env.failures; set +a
bin/loadgen setup 500
bin/loadgen load mixed "${1:-8}" "${2:-24}" &
load=$!
for _ in 1 2 3; do
    sleep 2
    kill -9 "$(cat .data/worker.pid)"
    rm -f .data/worker.pid
    pkill -9 -P "$(cat .data/cdc.pid)" || true
    scripts/start.sh .env.failures
done
wait "$load"
bin/loadgen check 40
