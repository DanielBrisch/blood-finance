#!/usr/bin/env bash
# Sobe a TigerBeetle local com o mínimo de memória (cerca de 1,7 GB). Lotes de até ~1.000 itens.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .data
arquivo=.data/0.tigerbeetle
[ -f "$arquivo" ] || tigerbeetle format --cluster=0 --replica=0 --replica-count=1 "$arquivo"
exec tigerbeetle start --addresses=127.0.0.1:3001 --experimental --cache-grid=128MiB \
    --cache-accounts=16MiB --cache-transfers=0 --cache-transfers-pending=16MiB \
    --limit-request=128KiB --limit-pipeline-requests=8 --memory-lsm-manifest=32MiB "$arquivo"
