# File Ingestor (LocalStack)

Pipeline local usando LocalStack com S3, DynamoDB, Lambda e API Gateway.

## Objetivo
1. Upload de arquivo no bucket S3 `ingestor-raw`.
2. Lambda Ingest acionada por `ObjectCreated`: lê metadados (size, ETag, ContentType), calcula checksum (sha256) e grava item em DynamoDB (`status=RAW`).
3. Lambda move o arquivo para `ingestor-processed`, atualiza item (`status=PROCESSED`, `processedAt`).
4. API (API Gateway + Lambdas) expõe:
   - `GET /files` → lista paginada (até 100) com filtros opcionais `status`, `from`, `to`.
   - `GET /files/{id}` → retorna item por `pk`.

## Stack
- LocalStack (S3, DynamoDB, Lambda, API Gateway)
- Docker + docker compose
- Lambdas em Python 3.11

## Estrutura
- `docker-compose.yml` → sobe LocalStack.
- `lambdas/ingest/handler.py` → processa evento S3, calcula checksum, atualiza Dynamo e move arquivo.
- `lambdas/api_list/handler.py` → lista itens com paginação e filtros.
- `lambdas/api_get/handler.py` → retorna item por `pk`.
- `scripts/up.ps1` → sobe LocalStack e provisiona recursos.
- `scripts/test.ps1` → executa fluxo de teste completo.
- `scripts/down.ps1` → derruba LocalStack e limpa volumes.

## Dependências
- Docker e docker compose
- Windows PowerShell (para os scripts `.ps1`)

## Subida e Teste (comando único)
- Subir todo ambiente e provisionar (aguarde "Concluído"):
  
  ```powershell
  .\scripts\up.ps1
  ```

- Testar fluxo (upload → logs/espera → Dynamo → API):
  
  ```powershell
  .\scripts\test.ps1
  ```

- Derrubar:
  
  ```powershell
  .\scripts\down.ps1
  ```

## API
- Base URL salva em `dist/state.json` após `up.ps1`.
- Formato LocalStack REST: `http://localhost:4566/restapis/{apiId}/{stage}/_user_request_`.

### GET /files
- Query params:
  - `limit` (<=100, default 100)
  - `status` (ex.: `RAW` ou `PROCESSED`)
  - `from`/`to` (ISO8601 UTC, ex.: `2024-01-01T00:00:00Z`)
  - `nextToken` (string JSON do `LastEvaluatedKey`)
- Resposta:
  ```json
  { "items": [ {"pk": "file#...", "bucket": "...", ... } ], "nextToken": "..." }
  ```

### GET /files/{id}
- `id` é o valor de `pk` (ex.: `file#hello.txt`).

## DynamoDB: Tabela `files`
- PK: `pk` (string), padrão `file#{object_key}`.
- Atributos: `bucket`, `key`, `size`, `etag`, `status` (RAW→PROCESSED), `processedAt` (datetime ISO), `contentType`, `checksum`.

## Decisões
- Uso de `copy+delete` para mover objetos entre buckets (preserva ETag/metadata conforme S3).
- `processedAt` em ISO UTC para facilitar filtros lexicográficos no Dynamo.
- Integração API Gateway → Lambda em modo `AWS_PROXY` (Lambda Proxy), simplificando mapping.
- Scripts em PowerShell para experiência “one-command up/down/test” no Windows.

## Troubleshooting
- Se `up.ps1` travar esperando saúde, verifique `docker logs localstack`.
- Se o upload não acionar a Lambda, revalide permissões e notificação do bucket (`scripts/up.ps1` reaplica com arquivo JSON dentro do container).
- Para ver logs de Lambda: `docker exec localstack awslocal logs tail /aws/lambda/ingest --follow`.

## Entrega
- Repositório público com estes arquivos.
- GIF/screenshots do fluxo:
  1) `docker compose up` -> saúde ok.
  2) Upload no RAW.
  3) Item no Dynamo e arquivo no processed.
  4) API respondendo `/files` e `/files/{id}`.