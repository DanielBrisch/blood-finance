#!/usr/bin/env bash
# Para o que scripts/subir.sh iniciou. Aceita nomes: scripts/parar.sh worker
cd "$(dirname "$0")/.."
for nome in "${@:-workflows temporal worker api spi-sim tigerbeetle}"; do
    for n in $nome; do
        [ -f ".data/$n.pid" ] || continue
        kill "$(cat ".data/$n.pid")" 2>/dev/null
        rm -f ".data/$n.pid"
    done
done
