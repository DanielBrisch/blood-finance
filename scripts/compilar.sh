#!/usr/bin/env bash
# Compila os programas em bin/, dois por vez para não ocupar a máquina toda.
# Uso: scripts/compilar.sh [nomes, padrão todos]
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p bin
export BLOOD_JOBS="${BLOOD_JOBS:-2}"
[ $# -gt 0 ] || set -- api worker spi-sim loadgen workflows
# Cada programa usa o seu cache: builds simultâneos no mesmo cache cancelam um ao outro.
printf '%s\n' "$@" | xargs -P 2 -I{} blood build --release --slot {} -o bin/{} apps/{}
