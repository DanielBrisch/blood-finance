# Functions for the start scripts. Reads the given environment file.
mkdir -p .data
set -a; . "$1"; set +a
start() {
    if [ -f ".data/$1.pid" ] && kill -0 "$(cat ".data/$1.pid")" 2>/dev/null; then return; fi
    echo "--- $(date -u +%FT%TZ) starting $1" >>".data/$1.log"
    setsid nohup "${@:2}" >>".data/$1.log" 2>&1 </dev/null &
    echo $! >".data/$1.pid"
}
wait_port() {
    for _ in $(seq 150); do (exec 3<>"/dev/tcp/127.0.0.1/$1") 2>/dev/null && return; sleep 0.2; done
    echo "nothing answers on port $1" >&2; exit 1
}
