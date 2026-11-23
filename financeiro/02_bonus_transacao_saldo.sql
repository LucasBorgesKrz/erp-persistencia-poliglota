-- =====================================================================
-- BÔNUS  |  Transação financeira que FALHA se o saldo for insuficiente
-- SGBD: PostgreSQL
-- Execução: psql -U postgres -d erp_financeiro -f 02_bonus_transacao_saldo.sql
-- =====================================================================

DROP TABLE IF EXISTS movimentacoes;
DROP TABLE IF EXISTS contas;

CREATE TABLE contas (
    id          SERIAL        PRIMARY KEY,
    cliente_id  INTEGER       NOT NULL UNIQUE,
    titular     VARCHAR(100)  NOT NULL,
    saldo       NUMERIC(12,2) NOT NULL DEFAULT 0
                CHECK (saldo >= 0)          -- 2ª linha de defesa: o banco nunca aceita saldo negativo
);

CREATE TABLE movimentacoes (
    id          SERIAL        PRIMARY KEY,
    conta_id    INTEGER       NOT NULL REFERENCES contas(id),
    tipo        VARCHAR(10)   NOT NULL CHECK (tipo IN ('DEBITO', 'CREDITO')),
    valor       NUMERIC(12,2) NOT NULL CHECK (valor > 0),
    descricao   VARCHAR(200),
    criado_em   TIMESTAMP     NOT NULL DEFAULT NOW()
);

INSERT INTO contas (cliente_id, titular, saldo) VALUES
    (1, 'Ana Souza',    3000.00),
    (2, 'Bruno Lima',     50.00);

-- ---------------------------------------------------------------------
-- Procedimento de pagamento: debita a conta somente se houver saldo.
-- Em PostgreSQL, um RAISE EXCEPTION aborta a transação; quem chamou
-- precisa executar ROLLBACK (ou o cliente faz isso automaticamente).
-- ---------------------------------------------------------------------
CREATE OR REPLACE PROCEDURE pagar_fatura(p_cliente_id INTEGER, p_valor NUMERIC, p_descricao TEXT)
LANGUAGE plpgsql
AS $$
DECLARE
    v_conta_id INTEGER;
    v_saldo    NUMERIC(12,2);
BEGIN
    -- FOR UPDATE trava a linha: evita que duas transações concorrentes
    -- leiam o mesmo saldo e gastem o dinheiro duas vezes.
    SELECT id, saldo INTO v_conta_id, v_saldo
    FROM contas
    WHERE cliente_id = p_cliente_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Conta do cliente % não encontrada', p_cliente_id;
    END IF;

    IF v_saldo < p_valor THEN
        RAISE EXCEPTION 'Saldo insuficiente: saldo = %, valor solicitado = %', v_saldo, p_valor;
    END IF;

    UPDATE contas SET saldo = saldo - p_valor WHERE id = v_conta_id;

    INSERT INTO movimentacoes (conta_id, tipo, valor, descricao)
    VALUES (v_conta_id, 'DEBITO', p_valor, p_descricao);
END;
$$;

-- =====================================================================
-- CENÁRIO 1: saldo suficiente  ->  COMMIT
-- Ana tem R$ 3000,00 e paga R$ 2499,90
-- =====================================================================
BEGIN;
    CALL pagar_fatura(1, 2499.90, 'Pagamento FAT-2026-0001');
COMMIT;

-- =====================================================================
-- CENÁRIO 2: saldo insuficiente  ->  erro + ROLLBACK
-- Bruno tem R$ 50,00 e tenta pagar R$ 89,90.
-- O CALL lança exceção, a transação fica abortada e o ROLLBACK
-- desfaz qualquer alteração feita dentro dela.
-- =====================================================================
\set ON_ERROR_STOP off
BEGIN;
    CALL pagar_fatura(2, 89.90, 'Pagamento FAT-2026-0002');
ROLLBACK;
\set ON_ERROR_STOP on

-- =====================================================================
-- Versão "inline" (sem procedure), usando um bloco DO.
-- Útil para demonstrar BEGIN / COMMIT / ROLLBACK explicitamente.
-- =====================================================================
\set ON_ERROR_STOP off
BEGIN;
    -- registra a movimentação antes de validar (para provar que o ROLLBACK desfaz)
    INSERT INTO movimentacoes (conta_id, tipo, valor, descricao)
    VALUES ((SELECT id FROM contas WHERE cliente_id = 2), 'DEBITO', 500.00, 'Compra que não deveria passar');

    DO $$
    BEGIN
        IF (SELECT saldo FROM contas WHERE cliente_id = 2 FOR UPDATE) < 500.00 THEN
            RAISE EXCEPTION 'Saldo insuficiente — transação será desfeita';
        END IF;
        UPDATE contas SET saldo = saldo - 500.00 WHERE cliente_id = 2;
    END $$;
COMMIT;   -- como a transação foi abortada pelo erro, o PostgreSQL converte este COMMIT em ROLLBACK
          -- (o INSERT em movimentacoes acima também é desfeito)
\set ON_ERROR_STOP on

-- Verificação final: Ana debitada, Bruno intacto (R$ 50,00), só 1 movimentação
SELECT cliente_id, titular, saldo FROM contas ORDER BY cliente_id;
SELECT conta_id, tipo, valor, descricao FROM movimentacoes;
