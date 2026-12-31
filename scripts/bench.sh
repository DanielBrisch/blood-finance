#!/usr/bin/env bash
# Times the CPU-bound code: messages, envelopes and ledger ids. Needs no services.
# Usage: scripts/bench.sh [save|compare]
# `save` keeps a baseline for this machine; `compare` exits with 2 if something got slower or allocates more.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .data/bench
baseline="$PWD/.data/bench/baseline.jsonl"
case "${1:-}" in
    save) rm -f "$baseline"; options=(--save "$baseline") ;;
    compare) options=(--compare "$baseline") ;;
    "") options=() ;;
    *) echo "usage: scripts/bench.sh [save|compare]" >&2; exit 1 ;;
esac
exec blood bench --slot bench "${options[@]}" pkg/iso20022 pkg/icom adapters
