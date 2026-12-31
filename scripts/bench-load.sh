#!/usr/bin/env bash
# Measures the whole system under load. Prints a Markdown table with the median and range of the runs.
# Usage: scripts/bench-load.sh [runs, default 3] [seconds per run, default 8] [environment file, default .env.mock]
# RATES lists the loads in Pix/s, where 0 is the maximum. KIND is mixed, outgoing, incoming or internal.
# Run scripts/reset.sh first to start from clean data.
set -euo pipefail
cd "$(dirname "$0")/.."
runs="${1:-3}"
seconds="${2:-8}"
file="${3:-.env.mock}"
kind="${KIND:-mixed}"
read -ra rates <<<"${RATES:-400 1200 2000 0}"
. scripts/common.sh "$file"
mkdir -p .data/bench
name=".data/bench/$kind-$(date +%Y%m%d-%H%M%S)"
device="$(basename "$(readlink -f "$(df --output=source .data | tail -1)")")"

# Milliseconds elapsed and with the disk busy, flushes and their milliseconds, CPU ticks in total and idle.
counters() {
    date +%s%3N
    awk -v device="$device" '$3 == device { print $13, $19, $20; found = 1 } END { if (!found) print 0, 0, 0 }' /proc/diskstats
    awk '/^cpu / { print $2 + $3 + $4 + $5 + $6 + $7 + $8 + $9, $5 + $6 }' /proc/stat
}
# CPU %, disk busy % and average flush in ms since `before`, separated by commas.
usage() {
    counters | xargs echo "${before[@]}" | awk '{
        flushes = $9 - $3
        printf "%d,%d,%.1f\n", 100 - 100 * ($12 - $6) / ($11 - $5), 100 * ($8 - $2) / ($7 - $1), flushes ? ($10 - $4) / flushes : 0
    }'
}
# Writes delayed by one run would land on the next. Waits for five quiet seconds in a row, or two minutes.
settle() {
    sync
    local quiet=0 busy
    for _ in $(seq 120); do
        before=($(counters)); sleep 1; busy="$(usage | cut -d, -f2)"
        if [ "$busy" -lt 40 ]; then quiet=$((quiet + 1)); else quiet=0; fi
        [ "$quiet" -lt 5 ] || return 0
    done
    echo "the disk is still busy, so the next run may be slower" >&2
}
field() { sed -n "s/.*\"$1\":\([0-9.]*\).*/\1/p" <<<"$total"; }
summary() {
    awk -F, -v rate="$1" -v column="$2" '$1 == rate { print $column }' "$name.csv" | sort -n | awk '
        { v[NR] = $1 }
        END { m = (v[int((NR + 1) / 2)] + v[int(NR / 2) + 1]) / 2; printf " %g (%g to %g) |", m, v[1], v[NR] }'
}

scripts/stop.sh workflows temporal worker api spi-sim cdc
scripts/start.sh "$file"
bin/loadgen setup 1000
bin/loadgen load mixed 5 64 400 >/dev/null

# Each round goes through every load, so a slow moment does not fall on a single one.
echo "offered,pix_per_second,p50_ms,p99_ms,api_p99_ms,cpu_pct,disk_pct,flush_ms" >"$name.csv"
for run in $(seq "$runs"); do
    for rate in "${rates[@]}"; do
        echo "run $run of $runs, $rate Pix/s" | tee -a "$name.log" >&2
        settle
        before=($(counters))
        bin/loadgen load "$kind" "$seconds" 64 "$rate" >"$name.last"
        used="$(usage)"
        cat "$name.last" >>"$name.log"
        total="$(tail -1 "$name.last")"
        echo "$rate,$(field pix_per_second),$(field p50_ms),$(field p99_ms),$(field api_p99_ms),$used" >>"$name.csv"
    done
done
rm "$name.last"

echo "| Offered Pix/s | Settled Pix/s | p50 ms | p99 ms | API p99 ms | CPU % | Disk busy % | Flush ms |"
echo "|---|---|---|---|---|---|---|---|"
for rate in "${rates[@]}"; do
    printf '|'
    if [ "$rate" = 0 ]; then printf ' maximum |'; else printf ' %s |' "$rate"; fi
    for column in 2 3 4 5 6 7 8; do summary "$rate" "$column"; done
    echo
done
echo "Details of each run in $name.log" >&2
bin/loadgen check 20 | tee -a "$name.log" >&2
tail -1 "$name.log" | grep -q '^BALANCED'
