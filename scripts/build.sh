#!/usr/bin/env bash
# Builds the programs into bin/, two at a time so they do not take over the machine.
# Usage: scripts/build.sh [names, default all]
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p bin
export BLOOD_JOBS="${BLOOD_JOBS:-2}"
[ $# -gt 0 ] || set -- api worker spi-sim loadgen workflows
# Each program uses its own cache: concurrent builds on the same cache cancel each other.
printf '%s\n' "$@" | xargs -P 2 -I{} blood build --release --slot {} -o bin/{} apps/{}
