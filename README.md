# ERP com Persistência Poliglota: Vendas, Estoque e Financeiro

Projeto da disciplina de **Arquitetura de Software** (CEUMA): análise de um ERP de varejo (loja de eletrônicos e vestuário com venda online) dividido em **contextos delimitados** (*Bounded Contexts*, do Domain-Driven Design), com a escolha e a justificativa de um SGBD diferente para cada contexto e os scripts que comprovam a viabilidade técnica de cada escolha.

| Contexto | SGBD | Modelo | Prioridade (CAP) | Script |
|---|---|---|---|---|
| **Financeiro** | PostgreSQL | Relacional | Consistência (CP) | [`financeiro/`](financeiro) |
| **Estoque** | MongoDB | Documentos | Flexibilidade de esquema | [`estoque/`](estoque) |
| **Vendas** | Redis | Chave-valor / cache | Disponibilidade e latência (AP) | [`vendas/`](vendas) |

```
.
├── README.md
├── financeiro/
│   ├── 01_faturas.sql                 # Parte 2: tabela faturas, 2 inserts e SUM
│   └── 02_bonus_transacao_saldo.sql   # Parte 3 (bônus): transação que falha sem saldo
├── estoque/
│   └── produtos.js                    # Parte 2: coleção produtos com atributos variáveis
└── vendas/
    └── carrinho.redis                 # Parte 2: sessão do carrinho com TTL
```

---

## Parte 1: Desenho da Arquitetura e Contextos

### Visão geral

```mermaid
flowchart LR
    U((Cliente)) -->|navega e monta carrinho| V

    subgraph V[Contexto de Vendas]
        R[(Redis<br/>sessão + carrinho)]
    end

    subgraph E[Contexto de Estoque]
        M[(MongoDB<br/>catálogo + saldo físico)]
    end

    subgraph F[Contexto Financeiro]
        P[(PostgreSQL<br/>faturas + contas)]
    end

    V -- "evento VendaFinalizada" --> B{{Broker de eventos<br/>Kafka / RabbitMQ / Redis Streams}}
    B --> E
    B --> F
    E -- "consulta de preço/disponibilidade (API)" --> V
```

Cada contexto é **dono dos próprios dados**: nenhum serviço lê diretamente o banco de outro. A comunicação acontece por **API** (consultas síncronas) ou por **eventos** (mudanças de estado, de forma assíncrona). Isso permite que cada contexto use o banco mais adequado ao seu problema.

### Limites de cada contexto

| | Vendas | Estoque | Financeiro |
|---|---|---|---|
| **Responsabilidade** | Sessão do cliente, carrinho, checkout e geração do pedido | Catálogo de produtos, especificações, quantidade disponível, reservas e baixas | Faturamento, contas a receber, pagamentos, saldo do cliente |
| **Não é responsável por** | Guardar o catálogo ou dar baixa no estoque; cobrar o cliente | Preço de venda final, cobrança | Saber o que tem no carrinho ou quais atributos um produto possui |
| **Entidades principais** | `Sessao`, `Carrinho`, `ItemCarrinho`, `Pedido` | `Produto`, `Especificacao`, `SaldoEstoque`, `MovimentacaoEstoque` | `Fatura`, `Conta`, `Movimentacao`, `Pagamento` |
| **Eventos que publica** | `VendaFinalizada` | `EstoqueBaixado`, `EstoqueInsuficiente` | `FaturaEmitida`, `PagamentoConfirmado`, `PagamentoRecusado` |
| **Eventos que consome** | `EstoqueInsuficiente`, `PagamentoRecusado` | `VendaFinalizada`, `PagamentoRecusado` (devolve reserva) | `VendaFinalizada` |

> Observação de DDD: a palavra **"Produto"** tem significados diferentes em cada contexto. No Estoque, é um documento rico com dezenas de especificações; nas Vendas, é só `sku + quantidade + preço` dentro do carrinho; no Financeiro, aparece apenas como linha de valor na fatura. Isso é a *linguagem ubíqua* de cada contexto, e o motivo pelo qual não faz sentido um único modelo de dados para tudo.

### Escolha do SGBD e justificativa

#### Financeiro → PostgreSQL (relacional)

- **Transações ACID são obrigatórias.** Debitar o saldo, registrar a movimentação e marcar a fatura como paga precisa acontecer *tudo ou nada*. Um pagamento registrado pela metade é um erro contábil.
- **Integridade garantida pelo próprio banco.** `CHECK (saldo >= 0)`, `FOREIGN KEY`, `UNIQUE (numero)` impedem dados inválidos mesmo que a aplicação tenha um bug.
- **Controle de concorrência.** `SELECT ... FOR UPDATE` trava a linha da conta e impede que duas compras simultâneas usem o mesmo saldo (*double spending*).
- **Dados estáveis e bem estruturados.** Uma fatura sempre tem número, cliente, valor, vencimento e status. O esquema rígido aqui é vantagem, não limitação.
- **Relatórios e auditoria.** `SUM`, `GROUP BY` e `JOIN` resolvem fechamento de caixa, DRE e conciliação, com SQL padrão e de fácil auditoria.
- **CAP:** prioriza **Consistência (CP)**. É preferível recusar um pagamento por indisponibilidade a aceitar um pagamento com saldo errado.

**Entidades:** `Fatura (id, numero, cliente_id, pedido_id, valor_total, status, data_emissao, data_vencimento)`, `Conta (id, cliente_id, titular, saldo)`, `Movimentacao (id, conta_id, tipo, valor, descricao, criado_em)`.

#### Estoque → MongoDB (documentos)

- **Produtos heterogêneos.** Um celular tem mais de 20 atributos (tela, processador, RAM, câmeras, bateria, conectividade); uma camiseta tem 3 (cor, tamanho, tecido); uma capinha tem 2. No modelo relacional isso exigiria uma tabela por categoria ou um modelo EAV (`produto_atributo(produto_id, nome, valor)`), com muitos `JOIN`s e perda de tipagem. No modelo de documentos, cada produto guarda **as suas** especificações em um subdocumento, sem alterar esquema.
- **Novas categorias sem migração.** Começar a vender notebooks não exige `ALTER TABLE`, basta inserir documentos com novos campos.
- **Leitura do produto inteiro em uma consulta.** A tela de detalhes do produto lê um único documento, sem `JOIN`.
- **Consultas em campos aninhados e índices.** É possível filtrar por `especificacoes.bateria_mah >= 4500` e criar índices nesses campos.
- **Operações atômicas no documento.** A baixa de estoque com `updateOne({sku, "estoque.quantidade": {$gte: n}}, {$inc: ...})` é atômica e nunca deixa o estoque negativo, que é a consistência que esse contexto precisa.
- **Escala horizontal** (*sharding*) para catálogos com milhões de SKUs.
- O esquema não fica "solto": um `$jsonSchema` valida os **campos comuns** (`sku`, `nome`, `categoria`, `preco`, `estoque`), e só `especificacoes` é livre.

**Entidades:** `Produto (sku, nome, categoria, preco, estoque{quantidade, deposito, localizacao}, especificacoes{...variável...}, tags)`.

#### Vendas → Redis (chave-valor em memória)

- **Latência de sub-milissegundo.** Cada clique de "adicionar ao carrinho" lê e grava a sessão. Com o dado em memória, a resposta é imediata mesmo em picos (Black Friday).
- **TTL nativo.** Carrinhos abandonados expiram sozinhos (`EXPIRE 1800`), sem *job* de limpeza e sem acumular lixo no banco.
- **Estruturas prontas para o problema.** Um `HASH` `carrinho:{sessao}` mapeia `sku → quantidade`; `HINCRBY` altera a quantidade de forma atômica, sem ler-e-gravar.
- **O dado é temporário e reconstruível.** Se um carrinho for perdido, o impacto é baixo (o cliente refaz). Por isso faz sentido abrir mão de durabilidade forte em troca de velocidade. O que é permanente (o **pedido** finalizado) segue para os outros contextos via evento.
- **Redis Streams** podem servir como fila de eventos (`XADD eventos:vendas`), ajudando a integração da Parte 3.
- **CAP:** prioriza **Disponibilidade e performance (AP)**. É melhor o carrinho funcionar sempre, mesmo que uma réplica esteja um instante desatualizada.

**Entidades:** `Sessao (cliente_id, nome, canal, criada_em)`, `Carrinho (sku → quantidade)`, `PrecoCarrinho (sku → preço no momento da adição)`, `Pedido` (gerado no checkout e publicado como evento).

---

## Parte 2: Mini Projeto (Modelagem e Scripts)

### Financeiro: [`financeiro/01_faturas.sql`](financeiro/01_faturas.sql)

Cria a tabela `faturas` com restrições (`CHECK`, `UNIQUE`, `NOT NULL`), insere 2 faturas dentro de um `BEGIN ... COMMIT` e calcula o total faturado com `SUM`.

```bash
createdb erp_financeiro
psql -d erp_financeiro -f financeiro/01_faturas.sql
```

Resultado:

```
 total_faturado
----------------
        2589.80
```

### Estoque: [`estoque/produtos.js`](estoque/produtos.js)

Cria a coleção `produtos` com validação apenas dos campos comuns e insere um **celular** (tela, câmeras, bateria, conectividade...), uma **camiseta** (cor, tamanho, tecido) e uma **capinha** (cor, compatibilidade). Depois executa consultas que provam o modelo: filtro em campo aninhado, `$exists` em atributo que só algumas categorias têm, baixa de estoque atômica e agregação de valor em estoque por categoria.

```bash
mongosh "mongodb://localhost:27017" estoque/produtos.js
```

### Vendas: [`vendas/carrinho.redis`](vendas/carrinho.redis)

Cria a sessão, adiciona/altera/remove itens do carrinho, recupera tudo com `HGETALL`, mostra o `TTL`, renova a expiração a cada interação (*sliding expiration*) e, no checkout, publica o evento `VendaFinalizada` e apaga o carrinho em um único `MULTI/EXEC`.

```bash
# o redis-cli não aceita linhas de comentário, então elas são filtradas
grep -v '^#' vendas/carrinho.redis | grep -v '^\s*$' | redis-cli
```

Trecho do resultado:

```
HGETALL carrinho:abc123   -> CEL-XPRO-128 1  CAPA-XPRO-TR 3
TTL sessao:abc123         -> 1800
EXISTS carrinho:abc123    -> 0   (apagado após o checkout)
```

---

## Parte 3: Tarefa de Casa (Desafio)

### Integração assíncrona entre os contextos

Os bancos **nunca conversam diretamente**. Cada contexto tem seu serviço, e os serviços trocam **eventos** por um *message broker* (Kafka, RabbitMQ ou Redis Streams). O fluxo de uma venda é uma **Saga coreografada**:

```mermaid
sequenceDiagram
    autonumber
    participant C as Cliente
    participant V as Vendas (Redis)
    participant B as Broker de eventos
    participant E as Estoque (MongoDB)
    participant F as Financeiro (PostgreSQL)

    C->>V: Finalizar compra
    V->>V: Lê carrinho (HGETALL), gera pedido_id
    V->>B: publica VendaFinalizada {pedido_id, itens, valor_total}
    V->>V: DEL carrinho (MULTI/EXEC)
    V-->>C: "Pedido recebido, processando"

    par Consumidores independentes
        B->>E: VendaFinalizada
        E->>E: updateOne com $inc negativo e filtro $gte (atômico)
        E->>B: EstoqueBaixado ou EstoqueInsuficiente
    and
        B->>F: VendaFinalizada
        F->>F: BEGIN, INSERT fatura, CALL pagar_fatura, COMMIT/ROLLBACK
        F->>B: PagamentoConfirmado ou PagamentoRecusado
    end

    alt Pagamento recusado ou sem estoque
        B->>E: PagamentoRecusado → devolve a quantidade (compensação)
        B->>V: notifica cliente do cancelamento
    end
```

**Passo a passo:**

1. **Vendas (Redis):** ao clicar em "Finalizar compra", o serviço lê o carrinho, monta o pedido e publica o evento `VendaFinalizada` com `pedido_id`, `cliente_id`, itens (`sku`, `qtd`, `preço`) e `valor_total`. Em seguida apaga o carrinho. O cliente recebe a resposta na hora, sem esperar Estoque e Financeiro.
2. **Estoque (MongoDB):** um consumidor recebe o evento e, para cada item, executa a baixa atômica `updateOne({sku, "estoque.quantidade": {$gte: qtd}}, {$inc: {"estoque.quantidade": -qtd}})`. Se `modifiedCount = 0`, não havia estoque e ele publica `EstoqueInsuficiente`. Caso contrário publica `EstoqueBaixado`.
3. **Financeiro (PostgreSQL):** outro consumidor recebe o mesmo evento e, dentro de uma transação, insere a `fatura` e debita o cliente (`pagar_fatura`). O Financeiro também assina `EstoqueInsuficiente`, para cancelar a fatura quando faltar estoque. Se o saldo não bastar, a transação faz `ROLLBACK` e o serviço publica `PagamentoRecusado`. Se der certo, `COMMIT` e `PagamentoConfirmado`.
4. **Compensação (Saga):** como não existe transação ACID entre três bancos diferentes, as falhas são tratadas com **ações compensatórias**: se o pagamento for recusado, o Estoque devolve a quantidade (`$inc` positivo) e Vendas avisa o cliente. Se faltar estoque, o Financeiro cancela/estorna a fatura.

**Cuidados para funcionar em produção:**

- **Consistência eventual:** por alguns milissegundos o estoque e o financeiro ainda não refletem a venda. Isso é aceitável e é o preço do desacoplamento.
- **Idempotência:** o broker pode entregar o mesmo evento duas vezes. Cada consumidor registra o `pedido_id` já processado (ex.: `UNIQUE (pedido_id)` em `faturas`) para não faturar ou baixar estoque em dobro.
- **Transactional Outbox:** para não perder um evento se o serviço cair entre "gravar no banco" e "publicar no broker", o evento é gravado numa tabela/coleção `outbox` na **mesma transação** dos dados e um processo separado o publica.
- **Retentativas e *dead-letter queue*:** mensagens que falham repetidamente vão para uma fila separada, para análise sem travar o fluxo.

### Bônus: [`financeiro/02_bonus_transacao_saldo.sql`](financeiro/02_bonus_transacao_saldo.sql)

Transação que **falha se o saldo do cliente for insuficiente**. O script cria `contas` e `movimentacoes` e uma *procedure* `pagar_fatura` que:

1. trava a conta com `SELECT ... FOR UPDATE` (evita gasto duplo em compras simultâneas);
2. lança `RAISE EXCEPTION 'Saldo insuficiente'` se `saldo < valor`;
3. caso contrário, debita o saldo e registra a movimentação.

```sql
-- Cenário 1: Ana tem R$ 3000,00 e paga R$ 2499,90 -> COMMIT
BEGIN;
    CALL pagar_fatura(1, 2499.90, 'Pagamento FAT-2026-0001');
COMMIT;

-- Cenário 2: Bruno tem R$ 50,00 e tenta pagar R$ 89,90 -> erro + ROLLBACK
BEGIN;
    CALL pagar_fatura(2, 89.90, 'Pagamento FAT-2026-0002');
ROLLBACK;
```

O script também traz uma versão sem *procedure* (bloco `DO`) que insere uma movimentação **antes** de validar o saldo, para mostrar que o `ROLLBACK` desfaz até o que já tinha sido gravado. Como segunda linha de defesa, a tabela tem `CHECK (saldo >= 0)`.

Resultado final (executado em PostgreSQL):

```
ERROR:  Saldo insuficiente: saldo = 50.00, valor solicitado = 89.90
ROLLBACK
 cliente_id |  titular   | saldo
------------+------------+--------
          1 | Ana Souza  | 500.10   <- debitado
          2 | Bruno Lima |  50.00   <- intacto
```

---

## Parte 4: Reflexão

### O que é *Polyglot Persistence* e por que grandes sistemas não usam um único banco?

**Persistência poliglota** é usar **diferentes tecnologias de armazenamento dentro do mesmo sistema**, escolhendo para cada parte o banco que melhor atende ao seu tipo de dado, padrão de acesso e necessidade de consistência. O termo foi popularizado por Martin Fowler e Pramod Sadalage, por analogia à "programação poliglota" (usar a linguagem certa para cada problema).

Grandes sistemas como ERPs e e-commerces não usam um único banco para tudo porque **cada tipo de dado se comporta de um jeito diferente**:

| Dado | Padrão de acesso | Necessidade | Banco adequado |
|---|---|---|---|
| Fatura, pagamento, saldo | Escritas críticas, relatórios com `SUM`/`JOIN` | Consistência forte, ACID, auditoria | Relacional |
| Catálogo de produtos | Muitas leituras do objeto inteiro, atributos diferentes por categoria | Flexibilidade de esquema | Documentos |
| Carrinho e sessão | Milhares de leituras/escritas por segundo, vida curta | Latência mínima, expiração automática | Chave-valor em memória |
| Recomendações ("quem comprou X comprou Y") | Navegar relacionamentos | Travessia de grafo | Grafos (Neo4j) |
| Busca textual no catálogo | Busca por relevância, erros de digitação | Índice invertido | Elasticsearch |

Forçar tudo em um só banco gera problemas concretos:

- **Gargalos de performance:** colocar sessões de carrinho no PostgreSQL enche o banco transacional de escritas efêmeras, disputando recursos com o faturamento, que é crítico.
- **Modelagem artificial:** atributos variáveis de produto viram dezenas de tabelas ou um modelo EAV difícil de consultar e validar.
- **Garantias desnecessárias (ou insuficientes):** pagar o custo de ACID num carrinho descartável desperdiça recursos; aceitar consistência eventual no saldo do cliente é inaceitável.
- **Escala uniforme:** o catálogo e o carrinho precisam escalar muito mais (e de forma horizontal) do que o financeiro.

Usar **o banco certo para o problema certo** evita esses gargalos e simplifica a modelagem, porque cada contexto trabalha com um modelo natural ao seu domínio.

**O custo** é real e precisa ser assumido conscientemente: mais tecnologias para operar, monitorar e fazer backup; a equipe precisa dominar mais ferramentas; e não existe transação única entre os bancos, o que exige **consistência eventual**, eventos, Sagas e idempotência (Parte 3). Por isso a persistência poliglota combina naturalmente com **DDD e Bounded Contexts**: os limites de contexto definem onde um banco termina e o outro começa, e cada contexto é dono exclusivo dos seus dados.

---

## Como executar tudo

Requisitos: PostgreSQL 13+, MongoDB 6+ com `mongosh`, Redis 6+.

```bash
# Financeiro
createdb erp_financeiro
psql -d erp_financeiro -f financeiro/01_faturas.sql
psql -d erp_financeiro -f financeiro/02_bonus_transacao_saldo.sql

# Estoque
mongosh "mongodb://localhost:27017" estoque/produtos.js

# Vendas
grep -v '^#' vendas/carrinho.redis | grep -v '^\s*$' | redis-cli
```

Alternativa com Docker para subir os três bancos (os clientes podem ser usados de dentro dos contêineres, por exemplo `docker exec -i pg psql -U postgres`):

```bash
docker run -d --name pg    -e POSTGRES_PASSWORD=postgres -p 5432:5432 postgres:16
docker run -d --name mongo -p 27017:27017 mongo:7
docker run -d --name redis -p 6379:6379 redis:7
```

## Referências

- EVANS, Eric. *Domain-Driven Design: Atacando as complexidades no coração do software*. Alta Books, 2016.
- SADALAGE, Pramod J.; FOWLER, Martin. *NoSQL Essencial: um guia conciso para o mundo emergente da persistência poliglota*. Novatec, 2013.
- FOWLER, Martin. *PolyglotPersistence*. martinfowler.com, 2011.
- RICHARDSON, Chris. *Microservices Patterns* (padrões Saga e Transactional Outbox). Manning, 2018.
- Documentação oficial: PostgreSQL, MongoDB e Redis.
