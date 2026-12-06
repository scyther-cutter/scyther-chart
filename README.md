# scyther-chart

Chart Helm umbrella do Scyther (serviços, RabbitMQ, Redis e observabilidade) e o ambiente local em
`docker compose`. O chart entra no passo 4 do design. Por enquanto, este repositório tem só o
ambiente local.

Design, ADRs e contratos: [`scyther-cutter/scyther-docs`](https://github.com/scyther-cutter/scyther-docs).

## Ambiente local

```sh
docker compose up -d
```

| Serviço | Endereço | Credenciais |
|---|---|---|
| PostgreSQL | `localhost:5432`, banco `scyther` | `scyther` / `scyther` |
| Redis | `localhost:6379` | — |
| RabbitMQ (AMQP) | `amqp://scyther:scyther@localhost:5672` | `scyther` / `scyther` |
| RabbitMQ (painel) | http://localhost:15672 | `scyther` / `scyther` |
| S3 (RustFS, API) | http://localhost:9000, bucket `scyther-videos` | `scyther` / `scyther-secret` |
| S3 (RustFS, console) | http://localhost:9001 | `scyther` / `scyther-secret` |
| Mailpit (SMTP) | `localhost:1025` | — |
| Mailpit (caixa de entrada) | http://localhost:8025 | — |

As portas e credenciais (só para uso local; na nuvem os segredos vêm de Kubernetes Secrets) podem
ser trocadas copiando `.env.example` para `.env`. Para apagar os
dados e recomeçar, rode `docker compose down -v`.

### RabbitMQ

A topologia é declarada em [`local/rabbitmq/definitions.json`](local/rabbitmq/definitions.json)
e carregada no boot (ADR 0005):

- A exchange `scyther.events` é do tipo topic e durável.
- Há três filas principais, todas quorum:
  - `scyther-worker.process` recebe `cmd.video.process`.
  - `scyther-api.inbox` recebe `evt.video.*`.
  - `scyther-notification.inbox` recebe `evt.video.completed` e `evt.video.failed`.
- Cada fila principal tem duas filas de espera: `<fila>.retry.5s` (depois da 1ª tentativa) e
  `<fila>.retry.30s` (depois da 2ª). São no máximo 3 tentativas. Para agendar a próxima tentativa, o consumidor publica a mensagem na
  **exchange padrão** (`""`), com a routing key da fila de espera. Quando o TTL vence, a
  mensagem volta para a fila principal.
- Cada fila principal tem uma `<fila>.dlq`. A mensagem cai nela quando é rejeitada sem requeue
  ou quando passa de `x-delivery-limit` (10 entregas, por exemplo um pod morrendo em loop).
- O dead-letter é `at-least-once`, para que nenhuma mensagem se perca no caminho.
- O usuário `guest` não existe.

### S3 (RustFS)

O MinIO não publica mais imagens Docker, por isso o S3 local é o [RustFS](https://rustfs.com),
compatível com a API do S3. O serviço `s3-init` cria o bucket e aplica:

- **Lifecycle** ([`local/s3/lifecycle.json`](local/s3/lifecycle.json)): `uploads/` e
  `outputs/` expiram em 7 dias, e multipart incompleto é abortado em 1 dia (ADR 0009).
- **CORS** ([`local/s3/cors.json`](local/s3/cors.json)): libera `GET`/`PUT`/`HEAD` só para
  `http://localhost:5173` (o front em Vite) e expõe o `ETag`, que o upload multipart precisa.

O RustFS só aceita path-style. Os clientes precisam de `forcePathStyle: true` (SDK JS) ou de
`UsePathStyle = true` (SDK Go v2).

As URLs pré-assinadas que vão para o navegador precisam ser assinadas com o endpoint público
(`http://localhost:9000`), e não com o nome interno do compose (`http://s3:9000`). A assinatura
inclui o host, e o navegador não resolve `s3`.
