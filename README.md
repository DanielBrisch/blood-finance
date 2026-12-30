<p align="center">
  <a href="https://blood-lang.org"><img src="docs/logos/blood-wordmark.svg" alt="Blood" width="300"></a>
</p>

<h1 align="center">Blood Finance</h1>

<table align="center">
  <tr>
    <td align="center" width="120"><a href="https://blood-lang.org"><img src="docs/logos/blood.svg" alt="Blood" width="48" height="48"><br>Blood</a></td>
    <td align="center" width="120"><a href="https://tigerbeetle.com"><img src="docs/logos/tigerbeetle.png" alt="TigerBeetle" width="48" height="48"><br>TigerBeetle</a></td>
    <td align="center" width="120"><a href="https://www.postgresql.org"><img src="docs/logos/postgresql.svg" alt="PostgreSQL" width="48" height="48"><br>PostgreSQL</a></td>
    <td align="center" width="120"><a href="https://redis.io"><img src="docs/logos/redis.svg" alt="Redis" width="48" height="48"><br>Redis</a></td>
    <td align="center" width="120"><a href="https://www.rabbitmq.com"><img src="docs/logos/rabbitmq.svg" alt="RabbitMQ" width="48" height="48"><br>RabbitMQ</a></td>
    <td align="center" width="120"><a href="https://temporal.io"><picture><source media="(prefers-color-scheme: dark)" srcset="docs/logos/temporal-dark.svg"><img src="docs/logos/temporal.svg" alt="Temporal" width="48" height="48"></picture><br>Temporal</a></td>
  </tr>
</table>

A high-volume Pix simulator, incoming and outgoing, written in [Blood](https://blood-lang.org). Pix is Brazil's instant payment system. This project plays the part of a payment provider (PSP) and ships with a simulated Central Bank settlement system (SPI) that follows the Central Bank of Brazil (Bacen) manuals.

**Everything is fictional.** Nothing connects to real systems, and there is no real money or personal data. Do not use it in production: Blood is pre-alpha, and there is no mTLS, message signing or API authentication here.

## How it works

| Piece | Role |
|---|---|
| TigerBeetle | Ledger: owns balances and reservations |
| Postgres | Requests, accounts, Pix keys and the outbox; states and statements, written from the ledger events |
| RabbitMQ | The `pix.out`, `spi.in` and `ledger.events` queues |
| Redis | Idempotency shortcut and cache for the Pix key directory (DICT) |
| Temporal | Long flows only: unanswered Pix and reconciliation |

**Outgoing Pix:** the API stores the request and answers `202`. The worker reserves the amount, sends a `pacs.008` to the SPI and only debits once the SPI confirms. If the SPI rejects it, the reservation is voided.

**Incoming Pix:** the worker stores the message in the queue before confirming it to the SPI, validates the account, makes a provisional credit and answers with a `pacs.002`. The customer only gets the money once the SPI confirms.

**Pix between accounts held here:** settles directly in the ledger, without the SPI.

**Refund (`pacs.004`):** follows the same path as a Pix, full or partial, within 90 days and never above the original amount.

**From the ledger to the database:** money moves in TigerBeetle first. Its own change data capture (`tigerbeetle amqp`) publishes each movement to RabbitMQ, and only then does the worker write the new state and the statement entries to Postgres. The rejection code travels inside the void itself. The worker writes a state directly only when no money moved, as in a Pix without funds. The request itself is stored before the movement, because the ledger does not know who is paying whom.

So `GET /v1/pix/{id}` may lag a moment behind the balance, which comes straight from TigerBeetle. If the CDC stops, Pix keep moving in the ledger, and the database catches up when it returns.

What protects the money:

- Repeating any message is safe: transfer ids derive from the Pix id, and each ledger event is stored once.
- TigerBeetle itself prevents negative balances.
- A missing answer never voids a reservation, because the SPI may already have settled. Temporal keeps asking until there is an outcome.
- Amounts are always whole cents.

## Layout

Hexagonal architecture: `core` knows nothing about databases, queues or protocols.

```
core/            domain, ports (services) and use cases
adapters/        Postgres, Redis, RabbitMQ, TigerBeetle, ICOM and HTTP (layers)
pkg/iso20022/    pacs.008, pacs.002, pacs.004 and Pix ids
pkg/icom/        multipart envelope of the ICOM, the SPI's message interface
apps/api         the PSP's HTTP API
apps/worker      consumes the queues and reads the ICOM
apps/workflows   long flows on Temporal
apps/spi-sim     simulated Central Bank
apps/loadgen     sets up accounts, generates load and checks the money
```

GitHub does not recognize Blood yet, so `.blood` files are counted as Rust.

## Running

You need Linux with glibc (or WSL2) and:

- Blood 0.0.25, `clang`, `lld` and `libssl-dev`
- Postgres, Redis and RabbitMQ running
- TigerBeetle 0.18.2, with `libtb_client.a` and `tb_client.h` in `/usr/local/lib` and `/usr/local/include`
- Temporal CLI, optional

```sh
sudo -u postgres psql -c "CREATE ROLE pix LOGIN PASSWORD 'pix_local'" -c "CREATE DATABASE pix OWNER pix"

scripts/build.sh
scripts/reset.sh             # creates the tables; deletes local data and rewrites the 1.1 GB ledger
scripts/start.sh             # uses .env.mock
scripts/start-temporal.sh    # optional
bin/loadgen setup 1000       # accounts with a fictional balance

bin/loadgen load mixed 15 64 400   # 15 s, 64 clients, 400 Pix/s
bin/loadgen check                  # database, statements, ledger and SPI must match
scripts/stop.sh
```

TigerBeetle takes about 1.7 GB of memory while running, even with the reduced settings in `scripts/tigerbeetle.sh`.

## API

Every `POST` requires the `Idempotency-Key` header. Amounts are in cents.

| Route | Body |
|---|---|
| `POST /v1/pix` | `{"account":1,"amount":1500,"key":"external-9"}` |
| `POST /v1/pix/{id}/refunds` | `{"amount":500}` |
| `GET /v1/pix/{id}` | |
| `GET /v1/accounts/{id}/balance` | |
| `GET /v1/accounts/{id}/statement` | |

The statement returns the last 100 entries, newest first. Instead of `key`, a payment accepts `"payee":{"ispb","branch","account","document","name"}`, where `ispb` is the 8-digit bank identifier. `setup` creates the keys `customer-N`, held here, and `external-N`, at another PSP.

## Simulated SPI

It serves the ICOM over HTTP: submissions of up to 10 messages with 10 operations each, reads with `PI-Pull-Next`, and `429` with `Retry-After`. It keeps its own PI accounts (the PSPs' settlement accounts) in a separate ledger. Rejections, duplicates, lost notices and delays are configurable; see [`.env.example`](.env.example).

Messages follow the schemas of the SFN Service Catalog 5.13.2, except for the signature, which is left empty.

## Tests

```sh
blood test core
blood test pkg/iso20022
blood test pkg/icom
blood test apps/spi-sim
blood test adapters          # needs the services running and leaves data behind; run scripts/reset.sh afterwards
scripts/test-failures.sh     # failing SPI, killed worker and CDC; the money must balance
```

In three consecutive runs of the failure test, with clean data and the worker and the CDC killed three times in each, every Pix (6,050 to 25,522 per run) reached an outcome and the money balanced.

## Measured throughput

Everything on a single computer (Ryzen 5 5600, 16 GB, WSL2 with 4 GB and 4 processors, Kingston A400 SATA SSD), with other programs open, in runs of 4 to 15 s:

| Load | Pix/s | p50 | p95 | p99 |
|---|---|---|---|---|
| Mixed, paced at 400/s, `stress` | 396 | 0.09 to 0.19 s | 0.6 to 1.1 s | 0.8 to 1.5 s |
| Mixed, paced at 400/s, `bacen` | 398 | 0.06 to 0.13 s | 0.2 to 0.3 s | 0.2 to 0.4 s |
| Mixed, maximum, `stress` | 2,874 | queued | | |
| Incoming only, 5,000/s offered | 2,688 | queued | | |
| Outgoing only, maximum | 1,855 | 0.44 s | 0.93 s | 1.07 s |
| Internal only, maximum | 1,677 | 0.13 s | 0.34 s | 0.44 s |

Ranges cover the three kinds of Pix. Latency runs from receipt to the final state in Postgres, so it includes the CDC. Each line is a single run on clean data, and results vary: beyond the maximum the queues grow and throughput can drop, down to 826/s in one 8 s run with 5,000/s offered.

The bottleneck is the disk, not the CPU. Postgres, TigerBeetle and RabbitMQ all wait for each write to reach the same SSD. The numbers varied a lot between runs, and another heavy program on the same disk slows everything down or stalls Temporal. Measure again on your own machine.

## Dependencies worth knowing about

- **TigerBeetle:** Blood has no client for it. We use our own, on a [branch of the fork](https://github.com/DanielBrisch/blood/tree/feat/tigerbeetle/pkg/tigerbeetle).
- **Temporal:** the [Blood SDK](https://github.com/jmeyers35/temporal-blood) is experimental and declares no license.

## License

[MIT](LICENSE)

The logos in `docs/logos` belong to their respective owners and are not covered by this license.
