#!/usr/bin/env bash
# Publishes every TigerBeetle movement to RabbitMQ. If it falls, it starts again after the last confirmed event.
set -uo pipefail
cd "$(dirname "$0")/.."
address="${RABBITMQ_URL#amqp://}"
login="${address%%@*}"
address="${address#*@}"
vhost="/"
[[ "$address" != */?* ]] || vhost="${address#*/}"
until bin/loadgen declare-queues; do sleep 1; done
child=
trap 'kill "$child" 2>/dev/null; exit 0' TERM INT
while true; do
    tigerbeetle amqp --addresses="$TIGERBEETLE_ADDRESS" --cluster=0 --host="${address%%/*}" --vhost="$vhost" \
        --user="${login%%:*}" --password="${login#*:}" --publish-exchange=ledger --idle-interval-ms=10 &
    child=$!
    wait "$child"
    sleep 1
done
