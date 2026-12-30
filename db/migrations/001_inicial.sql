-- Estados: 0 Criada, 1 Pendente, 2 Liquidada, 3 Rejeitada. Valores sempre em centavos.
BEGIN;

CREATE TABLE contas (
    id         bigint PRIMARY KEY CHECK (id > 0),
    agencia    text NOT NULL,
    conta      text NOT NULL,
    documento  text NOT NULL,
    nome       text NOT NULL,
    ativa      boolean NOT NULL DEFAULT true,
    -- Dinheiro fictício de abertura, que não veio de nenhum Pix.
    aporte     bigint NOT NULL DEFAULT 0,
    UNIQUE (agencia, conta)
);

-- DICT simulado: chaves de qualquer PSP.
CREATE TABLE chaves (
    chave      text PRIMARY KEY,
    ispb       text NOT NULL,
    agencia    text NOT NULL,
    conta      text NOT NULL,
    documento  text NOT NULL,
    nome       text NOT NULL
);

CREATE TABLE transacoes (
    id                  text PRIMARY KEY,
    id_original         text NOT NULL DEFAULT '',
    tipo                smallint NOT NULL,
    direcao             smallint NOT NULL,
    conta               bigint NOT NULL,
    contra_conta        bigint NOT NULL DEFAULT 0,
    valor               bigint NOT NULL CHECK (valor > 0),
    devolvido           bigint NOT NULL DEFAULT 0,
    pagador             json NOT NULL,
    recebedor           json NOT NULL,
    chave               text NOT NULL DEFAULT '',
    estado              smallint NOT NULL DEFAULT 0,
    motivo              text NOT NULL DEFAULT '',
    criada_em           bigint NOT NULL,
    chave_idempotencia  text UNIQUE,
    recebida_em         timestamptz NOT NULL DEFAULT clock_timestamp(),
    pendente_em         timestamptz,
    final_em            timestamptz,
    CHECK (devolvido BETWEEN 0 AND valor)
);
CREATE INDEX transacoes_abertas ON transacoes (recebida_em) WHERE estado < 2;
CREATE INDEX transacoes_conta ON transacoes (conta, criada_em DESC);

-- O que falta publicar na fila, gravado junto com a transação.
CREATE TABLE outbox (seq bigserial PRIMARY KEY, id text NOT NULL);

CREATE TYPE linha AS (
    id text, id_original text, tipo smallint, direcao smallint, conta bigint, contra_conta bigint,
    valor bigint, devolvido bigint, pagador json, recebedor json, chave text, estado smallint,
    motivo text, criada_em bigint
);

-- Reserva parte do valor original para uma devolução, sem passar do total.
CREATE FUNCTION consumir_original(original text, quanto bigint) RETURNS boolean LANGUAGE sql AS $$
    WITH u AS (
        UPDATE transacoes SET devolvido = devolvido + quanto
        WHERE id = original AND estado = 2 AND devolvido + quanto <= valor RETURNING 1
    ) SELECT EXISTS (SELECT 1 FROM u)
$$;

-- Responde '' quando criou, 'EXCEDE' ou o id já criado com a mesma chave.
CREATE FUNCTION criar_transacao(dados json, idempotencia text) RETURNS text LANGUAGE plpgsql AS $$
DECLARE
    x linha := json_populate_record(NULL::linha, dados);
    antes text;
BEGIN
    INSERT INTO transacoes (id, id_original, tipo, direcao, conta, contra_conta, valor, pagador, recebedor, chave, criada_em, chave_idempotencia)
    VALUES (x.id, x.id_original, x.tipo, x.direcao, x.conta, x.contra_conta, x.valor, x.pagador, x.recebedor, x.chave, x.criada_em, idempotencia)
    ON CONFLICT (chave_idempotencia) DO NOTHING;
    IF NOT FOUND THEN
        SELECT id INTO antes FROM transacoes WHERE chave_idempotencia = idempotencia;
        RETURN antes;
    END IF;
    IF x.tipo = 1 AND NOT consumir_original(x.id_original, x.valor) THEN
        DELETE FROM transacoes WHERE id = x.id;
        RETURN 'EXCEDE';
    END IF;
    INSERT INTO outbox (id) VALUES (x.id);
    RETURN '';
END $$;

-- Cria várias de uma vez, para dividirem a mesma gravação em disco. A ordem por chave evita que
-- dois lotes travem um ao outro.
CREATE FUNCTION criar_transacoes(dados json) RETURNS json LANGUAGE sql AS $$
    SELECT json_agg(r.resposta ORDER BY r.n) FROM (
        SELECT x.n, criar_transacao(x.item->'dados', x.item->>'chave') AS resposta
        FROM (SELECT item, n FROM json_array_elements(dados) WITH ORDINALITY AS e(item, n) ORDER BY item->>'chave' OFFSET 0) x
    ) r
$$;

-- Grava o que chegou do SPI. Quem já existe fica como está.
CREATE FUNCTION registrar_transacoes(dados json) RETURNS void LANGUAGE plpgsql AS $$
DECLARE
    x linha;
BEGIN
    INSERT INTO transacoes (id, id_original, tipo, direcao, conta, valor, pagador, recebedor, chave, estado, motivo, criada_em, final_em)
    SELECT id, id_original, tipo, direcao, conta, valor, pagador, recebedor, chave, estado, motivo, criada_em,
           CASE WHEN estado = 3 THEN clock_timestamp() END
    FROM json_populate_recordset(NULL::linha, dados) WHERE tipo = 0 ORDER BY id
    ON CONFLICT (id) DO NOTHING;
    FOR x IN SELECT * FROM json_populate_recordset(NULL::linha, dados) d WHERE d.tipo = 1 ORDER BY d.id_original, d.id LOOP
        INSERT INTO transacoes (id, id_original, tipo, direcao, conta, valor, pagador, recebedor, estado, motivo, criada_em)
        VALUES (x.id, x.id_original, x.tipo, x.direcao, x.conta, x.valor, x.pagador, x.recebedor, x.estado, x.motivo, x.criada_em)
        ON CONFLICT (id) DO NOTHING;
        IF FOUND AND x.estado < 2 AND NOT consumir_original(x.id_original, x.valor) THEN
            UPDATE transacoes SET estado = 3, motivo = 'AM09', final_em = clock_timestamp() WHERE id = x.id;
        END IF;
    END LOOP;
END $$;

-- Avança estados e nunca volta. A devolução rejeitada libera o valor do original.
CREATE FUNCTION avancar_transacoes(dados json) RETURNS void LANGUAGE plpgsql AS $$
BEGIN
    -- Perder um 'Pendente' em uma queda não faz mal: o desfecho ainda chega pela fila. Só estados
    -- finais precisam esperar o disco.
    IF NOT EXISTS (SELECT 1 FROM json_to_recordset(dados) AS x(estado smallint) WHERE estado > 1) THEN
        SET LOCAL synchronous_commit = off;
    END IF;
    PERFORM 1 FROM transacoes WHERE id IN (SELECT x.id FROM json_to_recordset(dados) AS x(id text)) ORDER BY id FOR UPDATE;
    WITH x AS (
        SELECT DISTINCT ON (id) * FROM json_to_recordset(dados) AS d(id text, estado smallint, motivo text) ORDER BY id, estado DESC
    ), u AS (
        UPDATE transacoes t SET estado = x.estado, motivo = x.motivo,
            pendente_em = CASE WHEN x.estado = 1 THEN clock_timestamp() ELSE t.pendente_em END,
            final_em = CASE WHEN x.estado > 1 THEN clock_timestamp() END
        FROM x WHERE t.id = x.id AND t.estado < 2 AND t.estado < x.estado
        RETURNING t.tipo, t.estado, t.id_original, t.valor
    )
    UPDATE transacoes o SET devolvido = o.devolvido - d.valor
    FROM (SELECT id_original, sum(valor) AS valor FROM u WHERE tipo = 1 AND estado = 3 GROUP BY id_original) d
    WHERE o.id = d.id_original;
END $$;

COMMIT;
