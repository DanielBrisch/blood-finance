#!/usr/bin/env bash
# Stops what scripts/start.sh started. Accepts names: scripts/stop.sh worker
cd "$(dirname "$0")/.."
for names in "${@:-workflows temporal worker api spi-sim cdc tigerbeetle}"; do
    for n in $names; do
        [ -f ".data/$n.pid" ] || continue
        kill "$(cat ".data/$n.pid")" 2>/dev/null
        rm -f ".data/$n.pid"
    done
done
