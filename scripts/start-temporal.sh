#!/usr/bin/env bash
# Starts a local Temporal and the long-flow program. Optional: a normal Pix works the same without it.
# Usage, after scripts/start.sh: scripts/start-temporal.sh [environment file, default .env.mock]
set -euo pipefail
cd "$(dirname "$0")/.."
. scripts/common.sh "${1:-.env.mock}"
start temporal temporal server start-dev --headless --ip 127.0.0.1 --port "$TEMPORAL_PORT" --db-filename .data/temporal.db --log-level error
wait_port "$TEMPORAL_PORT"
start workflows bin/workflows
