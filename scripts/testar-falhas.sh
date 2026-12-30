#!/usr/bin/env bash
# Carga curta com o SPI falhando e o worker derrubado no meio. No fim, o dinheiro tem de fechar.
# Uso: scripts/testar-falhas.sh [segundos de carga] [clientes simultâneos]
set -euo pipefail
cd "$(dirname "$0")/.."
scripts/parar.sh workflows temporal worker api spi-sim
scripts/subir.sh .env.falhas
scripts/subir-temporal.sh .env.falhas
set -a; . ./.env.falhas; set +a
bin/loadgen preparar 500
bin/loadgen carga misto "${1:-8}" "${2:-24}" &
carga=$!
for _ in 1 2 3; do
    sleep 2
    kill -9 "$(cat .data/worker.pid)"
    rm -f .data/worker.pid
    scripts/subir.sh .env.falhas
done
wait "$carga"
bin/loadgen conferir 40
