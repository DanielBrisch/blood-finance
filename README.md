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
| RabbitMQ | The `pix.out`, `spi.in` and `ledger.events` queues, and `worker.dead` for what could not be processed |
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

### When a message fails

- **A service does not answer** (Postgres, TigerBeetle, the SPI or RabbitMQ): the messages go back to their queue and are tried again every second, for as long as it takes. Any error that leaves doubt counts as this case.
- **A service answers that the data itself is wrong** (a Postgres error of class 22 or 23, or a 400, 413 or 422 from the SPI): the worker isolates the message, tries it five times and moves it to the `worker.dead` queue. The rest keeps flowing.
- **The message cannot be read:** it goes to `spi.invalid` or `ledger.invalid` at once.

A message from the SPI is moved whole, with its up to 10 operations. The headers of a message in `worker.dead` say which `queue` it came from, the `error` and the number of `attempts`. Nothing reads that queue. The money stays where TigerBeetle has it, reservations included, until someone fixes the cause and publishes the body to the original queue again, which is always safe.

The worker reports failures in `.data/worker.log`: one line for each message set aside, and, while a service is down, one line per consumer every 30 seconds. TigerBeetle's client follows the same interval for its connection warnings, once per process. Logs are kept when a program restarts.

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
blood test apps/loadgen
blood test adapters          # needs the services running, but not the worker, and leaves data behind; run scripts/reset.sh afterwards
scripts/test-failures.sh     # failing SPI, killed worker and CDC; the money must balance
scripts/lint.sh              # fails on warnings that are not in scripts/lint-baseline.txt
```

GitHub Actions runs the linter and the first five packages on every pull request and on pushes to `main`. The `adapters` tests and the failure test need the services, so run them by hand.

In three consecutive runs of the failure test, with clean data and the worker and the CDC killed three times in each, every Pix (6,050 to 25,522 per run) reached an outcome and the money balanced.

## Benchmarks

```sh
scripts/bench.sh             # CPU-bound code only, no services needed, about a minute
scripts/bench.sh save        # keeps a baseline for this machine
scripts/bench.sh compare     # exits with 2 if something got slower or allocates more

scripts/reset.sh
scripts/bench-load.sh        # the whole system: every load three times, 4 minutes or more
KIND=outgoing RATES="400 0" scripts/bench-load.sh 5 10   # 5 runs of 10 s, paced at 400/s and at the maximum
```

`scripts/bench-load.sh` prints the median and range of the runs and keeps the details in `.data/bench`. Compare two results only if their flush times are similar.

All figures below come from a single computer (Ryzen 5 5600, 16 GB, WSL2 with 4 GB and 4 processors, Kingston A400 SATA SSD), with other programs open. Measure again on your own machine.

### Whole system

Mixed load, `stress` profile, three runs of 8 s for each row, as median (minimum to maximum):

| Offered Pix/s | Settled Pix/s | p50 ms | p99 ms | API p99 ms | CPU % | Disk busy % | Flush ms |
|---|---|---|---|---|---|---|---|
| 400 | 395 (364 to 397) | 176 (163 to 575) | 2426 (391 to 2564) | 98 (24 to 118) | 38 (31 to 47) | 93 (90 to 93) | 1.5 (1.3 to 1.6) |
| 1200 | 1181 (1082 to 1186) | 284 (252 to 565) | 1679 (1477 to 2257) | 141 (122 to 231) | 60 (54 to 67) | 92 (87 to 92) | 1.7 (1.7 to 1.9) |
| 2000 | 1856 (1731 to 1940) | 890 (805 to 1150) | 2846 (2363 to 2954) | 265 (136 to 369) | 67 (65 to 68) | 84 (83 to 85) | 2 (1.8 to 2) |
| maximum | 2858 (2696 to 2899) | 6130 (5178 to 6779) | 8168 (6800 to 8413) | 215 (142 to 224) | 71 (69 to 74) | 60 (47 to 68) | 2.2 (1.6 to 2.3) |

- **Latency** runs from when each Pix was due to be sent to its final state in Postgres, so it includes the queues, the simulated SPI and the CDC. A slow system cannot hide the wait by delaying the generator.
- **API** also runs from when the Pix was due, until the `202`. It covers only the Pix sent through the API.
- **Settled** counts from the first Pix due to the last one settled, so the time to empty the queues lowers it.
- **CPU** includes the load generator and the simulated SPI.

At low load the disk is the limit: Postgres, TigerBeetle and RabbitMQ all wait for each write to reach the same SSD, and concurrent Pix share those writes better as the load grows. At the maximum the CPU is also heavily used. The state of the disk matters more than anything else: with this SSD saturated, a flush took 14 to 19 ms instead of about 2 ms, and 400/s offered settled only 71 to 92/s.

Each kind alone was only measured in single runs, before this script: up to 1,855/s outgoing, 1,677/s internal and 2,688/s incoming.

### Code

| Operation | Time | Instructions |
|---|---|---|
| Read a `pacs.008` with 10 Pix | 29 µs | 402,000 |
| Write a `pacs.008` with 10 Pix | 8.3 µs | 111,000 |
| Read a `pacs.002` with 10 statuses | 6.6 µs | 92,000 |
| Write a `pacs.002` with 10 statuses | 2.2 µs | 33,000 |
| Join 10 messages of 9 kB into an ICOM envelope | 3.0 µs | 25,000 |
| Split an ICOM envelope with 10 messages of 9 kB | 73 µs | 1,224,000 |
| Derive a ledger transfer id | 0.12 µs | 1,100 |
| Derive a ledger reference | 0.37 µs | 3,900 |

Times vary with whatever else is running. Instruction counts barely change, so `compare` relies on them first.

## Dependencies worth knowing about

- **TigerBeetle:** Blood has no client for it. We use our own, on a [branch of the fork](https://github.com/DanielBrisch/blood/tree/feat/tigerbeetle/pkg/tigerbeetle).
- **Temporal:** the [Blood SDK](https://github.com/jmeyers35/temporal-blood) is experimental and declares no license.

## License

[MIT](LICENSE)

The logos in `docs/logos` belong to their respective owners and are not covered by this license.
