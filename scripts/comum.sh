# Funções dos scripts de subida. Lê o arquivo de ambiente recebido.
mkdir -p .data
set -a; . "$1"; set +a
subir() {
    if [ -f ".data/$1.pid" ] && kill -0 "$(cat ".data/$1.pid")" 2>/dev/null; then return; fi
    setsid nohup "${@:2}" >".data/$1.log" 2>&1 </dev/null &
    echo $! >".data/$1.pid"
}
esperar() {
    for _ in $(seq 150); do (exec 3<>"/dev/tcp/127.0.0.1/$1") 2>/dev/null && return; sleep 0.2; done
    echo "nada responde na porta $1" >&2; exit 1
}
