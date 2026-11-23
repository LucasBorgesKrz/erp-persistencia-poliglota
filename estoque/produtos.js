// =====================================================================
// CONTEXTO DE ESTOQUE  |  SGBD: MongoDB (NoSQL - Documentos)
// Foco: flexibilidade de esquema (cada produto tem atributos diferentes)
// Execução: mongosh "mongodb://localhost:27017" estoque/produtos.js
// =====================================================================

db = db.getSiblingDB("erp_estoque");
db.produtos.drop();

// Validação mínima: só os campos COMUNS a todo produto são obrigatórios.
// O bloco "especificacoes" é livre — cada categoria define o seu.
db.createCollection("produtos", {
  validator: {
    $jsonSchema: {
      bsonType: "object",
      required: ["sku", "nome", "categoria", "preco", "estoque"],
      properties: {
        sku:       { bsonType: "string" },
        nome:      { bsonType: "string" },
        categoria: { bsonType: "string" },
        preco:     { bsonType: ["double", "decimal", "int"], minimum: 0 },
        estoque: {
          bsonType: "object",
          required: ["quantidade"],
          properties: { quantidade: { bsonType: "int", minimum: 0 } }
        },
        especificacoes: { bsonType: "object" } // sem regras: esquema flexível
      }
    }
  }
});

db.produtos.insertMany([
  {
    sku: "CEL-XPRO-128",
    nome: "Smartphone X Pro 128GB",
    categoria: "Eletrônicos > Celulares",
    preco: 2499.90,
    estoque: { quantidade: NumberInt(35), deposito: "CD-São Luís", localizacao: "A-03-12" },
    especificacoes: {
      tela: { tamanho_pol: 6.5, tipo: "AMOLED", resolucao: "2400x1080", taxa_hz: 120 },
      processador: "Octa-core 2.8GHz",
      memoria_ram_gb: 8,
      armazenamento_gb: 128,
      bateria_mah: 5000,
      cameras: [
        { posicao: "traseira", mp: 50, tipo: "principal" },
        { posicao: "traseira", mp: 12, tipo: "ultrawide" },
        { posicao: "frontal",  mp: 16 }
      ],
      conectividade: ["5G", "Wi-Fi 6", "Bluetooth 5.3", "NFC"],
      sistema_operacional: "Android 15",
      garantia_meses: 12
    },
    tags: ["5g", "lancamento"],
    criado_em: new Date()
  },
  {
    sku: "CAM-BAS-AZ-M",
    nome: "Camiseta Básica Algodão",
    categoria: "Vestuário > Camisetas",
    preco: 89.90,
    estoque: { quantidade: NumberInt(120), deposito: "CD-São Luís" },
    especificacoes: {
      cor: "Azul-marinho",
      tamanho: "M",
      tecido: "100% algodão"
    },
    criado_em: new Date()
  },
  {
    sku: "CAPA-XPRO-TR",
    nome: "Capinha Silicone X Pro",
    categoria: "Acessórios > Capas",
    preco: 39.90,
    estoque: { quantidade: NumberInt(300) },
    especificacoes: { cor: "Transparente", compativel_com: ["CEL-XPRO-128"] },
    criado_em: new Date()
  }
]);

db.produtos.createIndex({ sku: 1 }, { unique: true });
db.produtos.createIndex({ categoria: 1 });

// ---------------------------------------------------------------------
// Consultas que comprovam a viabilidade do modelo
// ---------------------------------------------------------------------

print("\n== Todos os produtos (nome, categoria, especificações) ==");
db.produtos.find({}, { _id: 0, nome: 1, categoria: 1, especificacoes: 1 })
  .forEach(doc => printjson(doc));

print("\n== Celulares com bateria >= 4500 mAh e tela de 120Hz (consulta em campo aninhado) ==");
db.produtos.find(
  { "especificacoes.bateria_mah": { $gte: 4500 }, "especificacoes.tela.taxa_hz": 120 },
  { _id: 0, nome: 1, "especificacoes.bateria_mah": 1 }
).forEach(doc => printjson(doc));

print("\n== Produtos que possuem o atributo 'tamanho' (só existe em vestuário) ==");
db.produtos.find({ "especificacoes.tamanho": { $exists: true } }, { _id: 0, nome: 1, "especificacoes.tamanho": 1 })
  .forEach(doc => printjson(doc));

print("\n== Baixa de estoque atômica (evento VendaFinalizada: 2 unidades do celular) ==");
// O filtro $gte garante que o estoque nunca fica negativo, e a operação é atômica no documento.
const r = db.produtos.updateOne(
  { sku: "CEL-XPRO-128", "estoque.quantidade": { $gte: 2 } },
  { $inc: { "estoque.quantidade": -2 } }
);
printjson({ matched: r.matchedCount, modified: r.modifiedCount });
printjson(db.produtos.findOne({ sku: "CEL-XPRO-128" }, { _id: 0, sku: 1, "estoque.quantidade": 1 }));

print("\n== Valor total em estoque por categoria (aggregation) ==");
db.produtos.aggregate([
  { $group: {
      _id: "$categoria",
      itens: { $sum: "$estoque.quantidade" },
      valor_em_estoque: { $sum: { $multiply: ["$preco", "$estoque.quantidade"] } }
  } },
  { $sort: { valor_em_estoque: -1 } }
]).forEach(doc => printjson(doc));
