#!/usr/bin/env bash
# Starts TigerBeetle, its CDC, the simulated SPI, the API and the worker in the background. Output is appended to .data/*.log.
# Usage: scripts/start.sh [environment file, default .env.mock]
set -euo pipefail
cd "$(dirname "$0")/.."
. scripts/common.sh "${1:-.env.mock}"
start tigerbeetle scripts/tigerbeetle.sh
wait_port "${TIGERBEETLE_ADDRESS##*:}"
start cdc scripts/cdc.sh
start spi-sim bin/spi-sim
wait_port "$SPI_PORT"
start api bin/api
start worker bin/worker
wait_port "$API_PORT"
