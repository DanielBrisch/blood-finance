#!/usr/bin/env bash
# Sobe o Temporal local e o programa de fluxos longos. Opcional: sem ele o Pix normal funciona igual.
# Uso, depois de scripts/subir.sh: scripts/subir-temporal.sh [arquivo de ambiente, padrão .env.mock]
set -euo pipefail
cd "$(dirname "$0")/.."
. scripts/comum.sh "${1:-.env.mock}"
subir temporal temporal server start-dev --headless --ip 127.0.0.1 --port "$TEMPORAL_PORTA" --db-filename .data/temporal.db --log-level error
esperar "$TEMPORAL_PORTA"
subir workflows bin/workflows
