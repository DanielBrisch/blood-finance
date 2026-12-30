#!/usr/bin/env bash
# Sobe TigerBeetle, SPI simulado, API e worker em segundo plano. Saídas em .data/*.log.
# Uso: scripts/subir.sh [arquivo de ambiente, padrão .env.mock]
set -euo pipefail
cd "$(dirname "$0")/.."
. scripts/comum.sh "${1:-.env.mock}"
subir tigerbeetle scripts/tigerbeetle.sh
esperar "${TIGERBEETLE_ADDRESS##*:}"
subir spi-sim bin/spi-sim
esperar "$SPI_PORTA"
subir api bin/api
subir worker bin/worker
esperar "$API_PORTA"
