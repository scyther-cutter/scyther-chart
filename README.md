# scyther-chart

Chart Helm umbrella do Scyther (serviços, RabbitMQ, Redis e observabilidade), o ambiente local em
`docker compose` e o teste de pico com k6.

| O quê | Onde |
|---|---|
| Infra local (Postgres, Redis, RabbitMQ, S3, Mailpit) | `compose.yaml`, incluído pelo compose de cada serviço |
| Tudo local: infra + serviços + observabilidade | `compose.full.yaml` |
| Chart Helm | `charts/scyther` |
| Teste de pico | `load/peak.js` |

Design, ADRs e contratos: [`scyther-cutter/scyther-docs`](https://github.com/scyther-cutter/scyther-docs).

## Ambiente local

```sh
docker compose up -d                                   # só a infraestrutura
docker compose -f compose.full.yaml up -d --build      # + worker, notification e observabilidade
docker compose -f compose.full.yaml --profile api --profile web up -d --build   # + API e front
docker compose -f compose.full.yaml up -d --scale worker=3
```

O `compose.full.yaml` constrói os serviços dos repositórios irmãos (`../scyther-worker`,
`../scyther-notification`, `../scyther-api`, `../scyther-web`). A API e o front ficam em perfis
até as imagens deles estarem prontas.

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
| Grafana (só no `compose.full.yaml`) | http://localhost:3001, dashboard "Scyther — Operations" | `admin` / `scyther` |
| Prometheus (só no `compose.full.yaml`) | http://localhost:9090 | — |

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

## Observabilidade

A mesma stack nos dois ambientes (Alloy, Prometheus, Loki, Tempo, Grafana) e o mesmo dashboard,
[`charts/scyther/files/dashboards/scyther-operations.json`](charts/scyther/files/dashboards/scyther-operations.json).

- **Métricas:** o Prometheus raspa `/metrics` do worker, do notification e da API, e o plugin
  `rabbitmq_prometheus` com métricas por fila (`prometheus.return_per_object_metrics`).
- **Trace:** os serviços mandam OTLP/HTTP para o Alloy (`http://alloy:4318`), que entrega ao Tempo.
  O `traceparent` atravessa o RabbitMQ, então API → worker → notification é um trace só.
- **Logs:** o Alloy lê os logs dos contêineres (Docker no compose, API do Kubernetes no cluster) com
  o label `service`. No Grafana, o `traceId` de uma linha de log abre o trace no Tempo.
- **Alertas** ([`local/observability/prometheus/alerts.yml`](local/observability/prometheus/alerts.yml)):
  mensagem em DLQ, taxa de falha acima de 20%, fila com mensagens e nenhum vídeo em processamento,
  outbox parada e e-mail que esgotou as tentativas. Cada alerta tem `runbook_url` para o runbook no
  `scyther-docs`; limiares e justificativas em `docs/observability/slos.md`.

Para reenviar uma DLQ depois de corrigir a causa: `scripts/requeue-dlq.py <fila>.dlq` (ver o
runbook de DLQ antes: a cópia de um vídeo que esgotou as tentativas não deve ser reenviada).

## Teste de pico (k6)

[`load/peak.js`](load/peak.js) dispara N pedidos e prova "zero perda": uma fila temporária ligada a
`evt.video.completed` e `evt.video.failed` recebe uma cópia de cada evento final, e o teste só passa
quando ela chega ao número de pedidos aceitos.

```sh
docker compose -f compose.full.yaml up -d --build
VIDEOS=200 RATE=20 docker compose -f compose.full.yaml --profile carga run --rm carga
```

- `MODE=broker` (padrão): publica `cmd.video.process` direto no RabbitMQ, todos apontando para o
  vídeo de [`load/sample.mp4`](load/sample.mp4) no S3. Exercita worker, KEDA e notification sem a API.
- `MODE=api`: o fluxo do usuário (cadastro, login, `POST /videos`, PUT das partes, `complete`).
- Para ver o KEDA escalar, o vídeo precisa demorar alguns segundos: troque `load/sample.mp4` por um
  de 1 a 2 minutos (ex. `ffmpeg -f lavfi -i testsrc2=size=1280x720:rate=30 -t 120 -pix_fmt yuv420p load/sample.mp4`).

Contra um cluster, rode o k6 com `RABBITMQ_URL` apontando para um port-forward do painel do
RabbitMQ (`kubectl port-forward svc/scyther-rabbitmq 15672`). Com `MODE=api`, `API_URL` é o endereço público
terminado em `/api` (`http://<host>/api`): a API não fica exposta direto, e quem a repassa é o front.

O Swagger (`/docs`), o `/metrics` e o `/ready` não passam pelo front. No cluster, use
`kubectl port-forward svc/scyther-api 3000`.

## Chart Helm

```
charts/scyther/
  values.yaml          padrão (EKS do Academy)
  values-aws.yaml      referência dos values que o scyther-infra gera
  values-kind.yaml     cluster local com kind
  files/rabbitmq/      topologia gerada de local/rabbitmq/definitions.json (make sync)
  files/dashboards/    dashboards do Grafana
  templates/           api (+ job de migration), worker (+ KEDA), notification, web, ingress,
                       rabbitmq, redis, postgres (só local), mailpit, secret, dashboards
```

| Componente | Como roda |
|---|---|
| API | Deployment + HPA (mín. 2). Job de migration como hook (`post-install`, `pre-upgrade`) |
| Worker | Deployment + `ScaledObject` do KEDA pela profundidade de `scyther-worker.process` (1 a 6 réplicas, 2 mensagens por réplica). `emptyDir` com limite em `/work`, `terminationGracePeriodSeconds` = `SHUTDOWN_TIMEOUT` + 30 s. Sem o CRD do KEDA, fica com `worker.replicas` |
| Notification | Deployment + HPA por CPU |
| Web | Deployment (nginx sem root) com 2 réplicas, porque todo o tráfego passa por ele. O ingress manda tudo para o front, que repassa `/api/auth`, `/api/me` e `/api/videos` para a API sem o prefixo (`API_URL`). `emptyDir` em `/tmp`, `/var/cache/nginx` e `/etc/nginx/conf.d`, os diretórios em que o nginx escreve |
| RabbitMQ | StatefulSet com a topologia do compose; usuário e hash da senha vêm dos values |
| Redis, Mailpit | Deployment, sem persistência |
| Postgres | Só em cluster local; na AWS é o RDS |
| Observabilidade | Subcharts `prometheus`, `loki`, `tempo`, `grafana` e `alloy`, uma réplica cada, retenção de 3 dias |

Todo serviço roda sem root (UID numérico), com root filesystem somente leitura e sem capabilities.

### Segredos

Um Secret com `DATABASE_URL`, `AMQP_URL`, `REDIS_URL`, `JWT_SECRET` e, se houver, credenciais de
SMTP e S3. Na AWS o Secret vem do `scyther-infra` (`scyther-secrets`) e o chart só o referencia
por `secrets.existingSecret`, para a senha do RDS não ficar em arquivo. A `AMQP_URL` usa o FQDN (`scyther-rabbitmq.<namespace>.svc`) porque o
operador do KEDA a lê de outro namespace.

A senha do RabbitMQ aparece em dois lugares: em texto no Secret (clientes) e como hash nas
definitions (servidor), porque o RabbitMQ não cria o usuário padrão quando importa definitions no
boot. Para trocar:

```sh
scripts/rabbitmq-password-hash.py 'nova-senha'   # vai em rabbitmq.passwordHash
```

### Front e API

O chart precisa de uma imagem do `scyther-web` que repasse `/api`. Uma imagem mais antiga serve as telas, mas toda
chamada à API recebe o HTML do front. O front também não sobe com `api.enabled=false`, porque o nginx resolve o
endereço da API ao iniciar.

### Cookie de sessão

`api.cookieSecure` (padrão `true`) define o `COOKIE_SECURE` da API. Num endereço HTTP o navegador descarta um
cookie `Secure`, e o login não se mantém. Por isso o valor é `false` no compose, no kind e na AWS enquanto o
NLB não tiver TLS.

### Cluster local (kind)

```sh
make kind-up      # cria o cluster, instala o KEDA, constrói e carrega as imagens, instala o chart
make kind-down
```

Precisa de `kind`, `helm`, `kubectl` e dos repositórios irmãos. `SERVICES="worker notification api web"`
inclui a API e o front quando eles tiverem imagem (com `--set api.enabled=true,web.enabled=true`).

### Deploy na AWS

O [`scyther-infra`](https://github.com/scyther-cutter/scyther-infra) cria o cluster, instala KEDA,
Traefik, metrics-server e Cluster Autoscaler e gera os values deste ambiente (registro do ECR,
bucket, Secret, senha do RabbitMQ e o hash dela, endereço do NLB):

```sh
cd ../scyther-infra
make apply
make chart-secret   # grava os values no secret HELM_VALUES_AWS deste repositório
```

Depois, o workflow manual `Deploy` faz `helm upgrade` no EKS com a tag escolhida. Ele precisa,
no environment `academy`, dos secrets da sessão (`AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY`,
`AWS_SESSION_TOKEN`) e do `HELM_VALUES_AWS`. Para instalar da sua máquina:

```sh
cd ../scyther-infra && make kubeconfig values && cd -
helm upgrade --install scyther charts/scyther -n scyther \
  -f ../scyther-infra/values-aws.local.yaml --set images.tag=<tag> --wait --timeout 15m
```

## Manutenção

```sh
make sync     # regenera charts/scyther/files/rabbitmq/topology.json a partir do compose
make check    # falha se a topologia ou os alertas do chart divergirem do ambiente local
make lint     # check + helm lint
```

O CI roda `make check`, `make lint`, kubeconform nos manifests renderizados e valida os compose.
