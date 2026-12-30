-- States: 0 Created, 1 Pending, 2 Settled, 3 Rejected. Amounts are always in cents.
BEGIN;

CREATE TABLE accounts (
    id        bigint PRIMARY KEY CHECK (id > 0),
    branch    text NOT NULL,
    account   text NOT NULL,
    document  text NOT NULL,
    name      text NOT NULL,
    active    boolean NOT NULL DEFAULT true,
    -- Fictional opening money, which did not come from any Pix.
    funding   bigint NOT NULL DEFAULT 0,
    UNIQUE (branch, account)
);

-- Simulated DICT: keys from any PSP.
CREATE TABLE keys (
    key       text PRIMARY KEY,
    ispb      text NOT NULL,
    branch    text NOT NULL,
    account   text NOT NULL,
    document  text NOT NULL,
    name      text NOT NULL
);

CREATE TABLE transactions (
    id               text PRIMARY KEY,
    original_id      text NOT NULL DEFAULT '',
    kind             smallint NOT NULL,
    direction        smallint NOT NULL,
    account          bigint NOT NULL,
    counter_account  bigint NOT NULL DEFAULT 0,
    amount           bigint NOT NULL CHECK (amount > 0),
    refunded         bigint NOT NULL DEFAULT 0,
    payer            json NOT NULL,
    payee            json NOT NULL,
    key              text NOT NULL DEFAULT '',
    state            smallint NOT NULL DEFAULT 0,
    reason           text NOT NULL DEFAULT '',
    created_at       bigint NOT NULL,
    -- How the ledger events name this transaction.
    ledger_ref       numeric(39) NOT NULL UNIQUE,
    idempotency_key  text UNIQUE,
    received_at      timestamptz NOT NULL DEFAULT clock_timestamp(),
    pending_at       timestamptz,
    final_at         timestamptz,
    CHECK (refunded BETWEEN 0 AND amount)
);
CREATE INDEX transactions_unsettled ON transactions (received_at) WHERE state < 2;
CREATE INDEX transactions_account ON transactions (account, created_at DESC);

-- What still has to be published to the queue, stored together with the transaction.
CREATE TABLE outbox (seq bigserial PRIMARY KEY, id text NOT NULL);

-- Account statements, written only from the ledger events. `seq` is the ledger's timestamp.
CREATE TABLE entries (
    account         bigint NOT NULL,
    seq             bigint NOT NULL,
    transaction_id  text NOT NULL DEFAULT '',
    amount          bigint NOT NULL,
    balance         bigint NOT NULL,
    PRIMARY KEY (account, seq)
);

CREATE TYPE transaction_row AS (
    id text, original_id text, kind smallint, direction smallint, account bigint, counter_account bigint,
    amount bigint, refunded bigint, payer json, payee json, key text, state smallint,
    reason text, created_at bigint, ledger_ref numeric
);

-- Takes part of the original amount for a refund, without exceeding the total. A refund from the SPI may
-- arrive before the event that settles the original.
CREATE FUNCTION take_from_original(original text, taken bigint) RETURNS boolean LANGUAGE sql AS $$
    WITH u AS (
        UPDATE transactions SET refunded = refunded + taken
        WHERE id = original AND state <> 3 AND refunded + taken <= amount RETURNING 1
    ) SELECT EXISTS (SELECT 1 FROM u)
$$;

-- Answers '' when created, 'EXCEEDS', or the id already created with the same key.
CREATE FUNCTION create_transaction(data json, idem_key text) RETURNS text LANGUAGE plpgsql AS $$
DECLARE
    x transaction_row := json_populate_record(NULL::transaction_row, data);
    previous text;
BEGIN
    INSERT INTO transactions (id, original_id, kind, direction, account, counter_account, amount, payer, payee, key, created_at, ledger_ref, idempotency_key)
    VALUES (x.id, x.original_id, x.kind, x.direction, x.account, x.counter_account, x.amount, x.payer, x.payee, x.key, x.created_at, x.ledger_ref, idem_key)
    ON CONFLICT (idempotency_key) DO NOTHING;
    IF NOT FOUND THEN
        SELECT id INTO previous FROM transactions WHERE idempotency_key = idem_key;
        RETURN previous;
    END IF;
    IF x.kind = 1 AND NOT take_from_original(x.original_id, x.amount) THEN
        DELETE FROM transactions WHERE id = x.id;
        RETURN 'EXCEEDS';
    END IF;
    INSERT INTO outbox (id) VALUES (x.id);
    RETURN '';
END $$;

-- Creates several at once, so they share a single disk write. Ordering by key keeps two batches from
-- locking each other.
CREATE FUNCTION create_transactions(data json) RETURNS json LANGUAGE sql AS $$
    SELECT json_agg(r.reply ORDER BY r.n) FROM (
        SELECT x.n, create_transaction(x.item->'data', x.item->>'key') AS reply
        FROM (SELECT item, n FROM json_array_elements(data) WITH ORDINALITY AS e(item, n) ORDER BY item->>'key' OFFSET 0) x
    ) r
$$;

-- Stores what arrived from the SPI. Whatever exists stays as it is.
CREATE FUNCTION record_transactions(data json) RETURNS void LANGUAGE plpgsql AS $$
DECLARE
    x transaction_row;
BEGIN
    INSERT INTO transactions (id, original_id, kind, direction, account, amount, payer, payee, key, state, reason, created_at, ledger_ref, final_at)
    SELECT id, original_id, kind, direction, account, amount, payer, payee, key, state, reason, created_at, ledger_ref,
           CASE WHEN state = 3 THEN clock_timestamp() END
    FROM json_populate_recordset(NULL::transaction_row, data) WHERE kind = 0 ORDER BY id
    ON CONFLICT (id) DO NOTHING;
    FOR x IN SELECT * FROM json_populate_recordset(NULL::transaction_row, data) d WHERE d.kind = 1 ORDER BY d.original_id, d.id LOOP
        INSERT INTO transactions (id, original_id, kind, direction, account, amount, payer, payee, state, reason, created_at, ledger_ref)
        VALUES (x.id, x.original_id, x.kind, x.direction, x.account, x.amount, x.payer, x.payee, x.state, x.reason, x.created_at, x.ledger_ref)
        ON CONFLICT (id) DO NOTHING;
        IF FOUND AND x.state < 2 AND NOT take_from_original(x.original_id, x.amount) THEN
            UPDATE transactions SET state = 3, reason = 'AM09', final_at = clock_timestamp() WHERE id = x.id;
        END IF;
    END LOOP;
END $$;

-- Moves states forward, never back. A rejected refund releases the original's amount.
CREATE FUNCTION advance_transactions(data json) RETURNS void LANGUAGE plpgsql AS $$
BEGIN
    -- Losing a 'Pending' in a crash does no harm: the outcome still arrives through the queue. Only final
    -- states need to wait for the disk.
    IF NOT EXISTS (SELECT 1 FROM json_to_recordset(data) AS x(state smallint) WHERE state > 1) THEN
        SET LOCAL synchronous_commit = off;
    END IF;
    PERFORM 1 FROM transactions WHERE id IN (SELECT x.id FROM json_to_recordset(data) AS x(id text)) ORDER BY id FOR UPDATE;
    WITH x AS (
        SELECT DISTINCT ON (id) * FROM json_to_recordset(data) AS d(id text, state smallint, reason text) ORDER BY id, state DESC
    ), u AS (
        UPDATE transactions t SET state = x.state, reason = x.reason,
            pending_at = CASE WHEN x.state = 1 THEN clock_timestamp() ELSE t.pending_at END,
            final_at = CASE WHEN x.state > 1 THEN clock_timestamp() END
        FROM x WHERE t.id = x.id AND t.state < 2 AND t.state < x.state
        RETURNING t.kind, t.state, t.original_id, t.amount
    )
    UPDATE transactions o SET refunded = o.refunded - d.amount
    FROM (SELECT original_id, sum(amount) AS amount FROM u WHERE kind = 1 AND state = 3 GROUP BY original_id) d
    WHERE o.id = d.original_id;
END $$;

-- Stores what the ledger moved: the entries of both accounts and the state of the transaction.
CREATE FUNCTION apply_movements(data json) RETURNS void LANGUAGE plpgsql AS $$
DECLARE
    changes json;
BEGIN
    WITH m AS MATERIALIZED (
        SELECT x.*, t.id FROM json_to_recordset(data) AS x(seq bigint, ref numeric, state smallint, reason text,
            debit bigint, credit bigint, amount bigint, debit_balance bigint, credit_balance bigint)
        LEFT JOIN transactions t ON t.ledger_ref = x.ref
    ), e AS (
        INSERT INTO entries (account, seq, transaction_id, amount, balance)
        SELECT s.account, m.seq, coalesce(m.id, ''), s.amount, s.balance
        FROM m CROSS JOIN LATERAL (VALUES (m.debit, -m.amount, m.debit_balance), (m.credit, m.amount, m.credit_balance)) AS s(account, amount, balance)
        WHERE m.state = 2 ORDER BY 1, 2
        ON CONFLICT DO NOTHING
    )
    SELECT json_agg(json_build_object('id', m.id, 'state', m.state, 'reason', m.reason)) INTO changes FROM m WHERE m.id IS NOT NULL;
    IF changes IS NOT NULL THEN
        PERFORM advance_transactions(changes);
    END IF;
END $$;

COMMIT;
