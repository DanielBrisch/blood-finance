# blood-finance

Simulador de Pix de alto volume, de saída e de entrada, escrito em [Blood](https://blood-lang.org). Ele faz o papel de um PSP e traz junto um Banco Central (SPI) simulado, que segue os manuais do Bacen.

**Tudo é fictício.** Nada se conecta a sistemas reais e não há dinheiro nem dados de pessoas. Não use em produção: a Blood é pré-alpha, e aqui não há mTLS, assinatura das mensagens nem autenticação na API.

## Como funciona

| Peça | Papel |
|---|---|
| TigerBeetle | Ledger: dono dos saldos e das reservas |
| Postgres | Transações, contas, chaves e a outbox |
| RabbitMQ | Filas `pix.out` e `spi.in` |
| Redis | Atalho de idempotência e cache do DICT |
| Temporal | Só fluxos longos: Pix sem resposta e conciliação |

**Pix de saída:** a API grava o pedido e responde `202`. O worker reserva o valor, envia a `pacs.008` ao SPI e só debita quando o SPI confirma. Se o SPI rejeita, a reserva é cancelada.

**Pix de entrada:** o worker guarda a mensagem na fila antes de confirmá-la ao SPI, valida a conta, faz um crédito provisório e responde com a `pacs.002`. O cliente só recebe quando o SPI confirma.

**Pix entre contas daqui:** liquida direto no ledger, sem passar pelo SPI.

**Devolução (`pacs.004`):** segue o mesmo caminho do Pix, total ou parcial, em até 90 dias e sem passar do valor original.

O que protege o dinheiro:

- Repetir qualquer mensagem é seguro: os ids das transferências derivam do id do Pix.
- Quem impede saldo negativo é a TigerBeetle.
- Falta de resposta nunca cancela uma reserva, porque o SPI pode já ter liquidado. O Temporal pergunta de novo até haver um desfecho.
- Os valores são sempre centavos inteiros.

## Estrutura

Arquitetura hexagonal: `core` não conhece nenhum banco, fila ou protocolo.

```
core/            domínio, portas (services) e casos de uso
adapters/        Postgres, Redis, RabbitMQ, TigerBeetle, ICOM e HTTP (layers)
pkg/iso20022/    pacs.008, pacs.002, pacs.004 e os ids do Pix
pkg/icom/        envelope multipart da ICOM
apps/api         API HTTP do PSP
apps/worker      consome as filas e lê a ICOM
apps/workflows   fluxos longos no Temporal
apps/spi-sim     Banco Central simulado
apps/loadgen     prepara contas, gera carga e confere o dinheiro
```

## Rodar

Precisa de Linux com glibc (ou WSL2) e:

- Blood 0.0.25, `clang`, `lld` e `libssl-dev`
- Postgres, Redis e RabbitMQ no ar
- TigerBeetle 0.18.2, com `libtb_client.a` e `tb_client.h` em `/usr/local/lib` e `/usr/local/include`
- Temporal CLI, opcional

```sh
sudo -u postgres psql -c "CREATE ROLE pix LOGIN PASSWORD 'pix_local'" -c "CREATE DATABASE pix OWNER pix"

scripts/compilar.sh
scripts/limpar.sh            # cria as tabelas; apaga os dados locais e regrava 1,1 GB do ledger
scripts/subir.sh             # usa .env.mock
scripts/subir-temporal.sh    # opcional
bin/loadgen preparar 1000    # contas com saldo fictício

bin/loadgen carga misto 15 64 400   # 15 s, 64 clientes, 400 Pix/s
bin/loadgen conferir                # banco, ledger e SPI têm de bater
scripts/parar.sh
```

A TigerBeetle ocupa cerca de 1,7 GB de memória enquanto roda, mesmo na configuração reduzida de `scripts/tigerbeetle.sh`.

## API

Os `POST` exigem o cabeçalho `Idempotency-Key`. Valores em centavos.

| Rota | Corpo |
|---|---|
| `POST /v1/pix` | `{"conta":1,"valor":1500,"chave":"externo-9"}` |
| `POST /v1/pix/{id}/devolucoes` | `{"valor":500}` |
| `GET /v1/pix/{id}` | |
| `GET /v1/contas/{id}/saldo` | |

No lugar de `chave`, o pagamento aceita `"recebedor":{"ispb","agencia","conta","documento","nome"}`. O `preparar` cria as chaves `cliente-N`, daqui, e `externo-N`, de outro PSP.

## SPI simulado

Atende a ICOM em HTTP: envio de até 10 mensagens com 10 operações cada, leitura com `PI-Pull-Next` e `429` com `Retry-After`. Mantém Contas PI próprias em um ledger separado. Rejeições, duplicações, avisos perdidos e atrasos são configuráveis; veja [`.env.example`](.env.example).

As mensagens seguem os esquemas do Catálogo de Serviços do SFN 5.13.2, exceto pela assinatura, que vai vazia.

## Testes

```sh
blood test core
blood test pkg/iso20022
blood test pkg/icom
blood test apps/spi-sim
blood test adapters          # exige os serviços no ar e deixa dados; rode scripts/limpar.sh depois
scripts/testar-falhas.sh     # SPI falhando e worker derrubado; o dinheiro tem de fechar
```

Em três rodadas seguidas do teste de falhas, com dados limpos e o worker derrubado três vezes em cada uma, cerca de 14 mil Pix por rodada chegaram a um desfecho e o dinheiro fechou.

## Volume medido

Tudo em um só computador (Ryzen 5 5600, 16 GB, WSL2 com 4 GB e 4 processadores, SSD SATA Kingston A400), com outros programas abertos, em rodadas de 4 a 15 s:

| Carga | Pix/s | p50 | p95 | p99 |
|---|---|---|---|---|
| Mista, ritmo de 400/s, `stress` | 396 | 0,13 a 0,25 s | 0,8 a 2,0 s | 1,0 a 2,4 s |
| Mista, ritmo de 400/s, `bacen` | 366 | 0,14 a 0,27 s | 1,0 a 2,1 s | 1,4 a 2,5 s |
| Mista, máxima, `stress` | 1.265 | com fila | | |
| Só entrada, máxima | 1.758 | com fila | | |
| Só interna, máxima | 1.142 | 0,16 s | 0,40 s | 0,48 s |
| Só saída, máxima | 596 | com fila | | |

As faixas são dos três tipos de Pix. A latência vai do recebimento até o estado final.

O limite é o disco, não a CPU. Postgres, TigerBeetle e RabbitMQ esperam cada gravação chegar ao mesmo SSD. Os números oscilaram muito entre rodadas, e outro programa pesado no mesmo disco derruba o ritmo ou trava o Temporal. Em outra máquina, meça de novo.

## Dependências que merecem atenção

- **TigerBeetle:** a Blood não tem client. Usamos o nosso, em um [branch do fork](https://github.com/DanielBrisch/blood/tree/feat/tigerbeetle/pkg/tigerbeetle).
- **Temporal:** o [SDK para Blood](https://github.com/jmeyers35/temporal-blood) é experimental e não declara licença.

## Licença

[MIT](LICENSE)
