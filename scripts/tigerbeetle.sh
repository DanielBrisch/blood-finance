#!/usr/bin/env bash
# Starts a local TigerBeetle with minimal memory (about 1.7 GB). Batches of up to ~1,000 items.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .data
file=.data/0.tigerbeetle
[ -f "$file" ] || tigerbeetle format --cluster=0 --replica=0 --replica-count=1 "$file"
exec tigerbeetle start --addresses=127.0.0.1:3001 --experimental --cache-grid=128MiB \
    --cache-accounts=16MiB --cache-transfers=0 --cache-transfers-pending=16MiB \
    --limit-request=128KiB --limit-pipeline-requests=8 --memory-lsm-manifest=32MiB "$file"
