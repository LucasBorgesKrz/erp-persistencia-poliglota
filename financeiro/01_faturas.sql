-- =====================================================================
-- CONTEXTO FINANCEIRO  |  SGBD: PostgreSQL (Relacional)
-- Foco: consistência, integridade referencial e transações ACID
-- Execução: psql -U postgres -d erp_financeiro -f 01_faturas.sql
-- =====================================================================

DROP TABLE IF EXISTS faturas CASCADE;

CREATE TABLE faturas (
    id              SERIAL          PRIMARY KEY,
    numero          VARCHAR(20)     NOT NULL UNIQUE,
    cliente_id      INTEGER         NOT NULL,
    pedido_id       VARCHAR(40)     NOT NULL UNIQUE,          -- id do pedido vindo do contexto de Vendas
    valor_total     NUMERIC(12,2)   NOT NULL CHECK (valor_total > 0),
    status          VARCHAR(15)     NOT NULL DEFAULT 'EMITIDA'
                    CHECK (status IN ('EMITIDA', 'PAGA', 'CANCELADA')),
    data_emissao    TIMESTAMP       NOT NULL DEFAULT NOW(),
    data_vencimento DATE            NOT NULL
);

-- Inserção dos 2 registros dentro de uma transação (tudo ou nada)
BEGIN;

INSERT INTO faturas (numero, cliente_id, pedido_id, valor_total, status, data_vencimento)
VALUES ('FAT-2026-0001', 1, 'PED-1001', 2499.90, 'PAGA',    '2026-12-10');

INSERT INTO faturas (numero, cliente_id, pedido_id, valor_total, status, data_vencimento)
VALUES ('FAT-2026-0002', 2, 'PED-1003',   89.90, 'EMITIDA', '2026-12-15');

COMMIT;

-- Consulta: valor total faturado (desconsidera faturas canceladas)
SELECT SUM(valor_total) AS total_faturado
FROM faturas
WHERE status <> 'CANCELADA';

-- Consulta extra: total faturado por status
SELECT status, COUNT(*) AS qtd_faturas, SUM(valor_total) AS total
FROM faturas
GROUP BY status
ORDER BY status;
