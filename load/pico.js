// Pico de pedidos com prova de "zero perda": solicitados = concluídos + falhos.
//
// MODE=broker (padrão): publica cmd.video.process direto no RabbitMQ, todos apontando para o
// mesmo vídeo já enviado ao S3 (load/seed.sh), com chave no formato do contrato. Exercita worker, KEDA e notification sem a API.
// MODE=api: fluxo do usuário pela API (login, POST /videos, PUT das partes, complete).
//
// A contagem final não confia no k6: uma fila temporária ligada a evt.video.completed e
// evt.video.failed recebe uma cópia de cada evento final, e o teardown espera ela chegar ao
// número de pedidos aceitos.

import http from 'k6/http';
import { check, fail, sleep } from 'k6';
import { Counter } from 'k6/metrics';
import encoding from 'k6/encoding';

const MODE = __ENV.MODE || 'broker';
const VIDEOS = Number(__ENV.VIDEOS || 200);
const RATE = Number(__ENV.RATE || 20); // pedidos por segundo
const DRAIN_TIMEOUT_S = Number(__ENV.DRAIN_TIMEOUT_S || 900);

const RABBIT = __ENV.RABBITMQ_URL || 'http://localhost:15672';
const RABBIT_AUTH = encoding.b64encode(`${__ENV.RABBITMQ_USER || 'scyther'}:${__ENV.RABBITMQ_PASSWORD || 'scyther'}`);
const API = __ENV.API_URL || 'http://localhost:3000';
const SOURCE_KEY = __ENV.SOURCE_KEY || 'uploads/00000000-0000-4000-8000-000000000000/00000000-0000-4000-8000-00000000ca7a/source';
const USER_ID = '00000000-0000-4000-8000-000000000000';
const USER_EMAIL = __ENV.USER_EMAIL || 'carga@scyther.local';
const VERIFY_QUEUE = 'k6.verificacao';

const accepted = new Counter('pedidos_aceitos');
const video = open('./sample.mp4', 'b');

export const options = {
  scenarios: {
    pico: {
      executor: 'shared-iterations',
      // Cada VU faz um pedido por segundo: RATE VUs dão RATE pedidos/s até completar VIDEOS.
      vus: Math.min(VIDEOS, RATE),
      iterations: VIDEOS,
      maxDuration: '10m',
    },
  },
  setupTimeout: '2m',
  teardownTimeout: `${DRAIN_TIMEOUT_S + 60}s`,
  thresholds: {
    checks: ['rate==1'],
  },
};

const rabbitHeaders = { Authorization: `Basic ${RABBIT_AUTH}`, 'Content-Type': 'application/json' };

function rabbit(method, path, body) {
  return http.request(method, `${RABBIT}/api${path}`, body ? JSON.stringify(body) : null, { headers: rabbitHeaders });
}

// As estatísticas da API de gestão chegam a cada ~5 s; antes disso o campo `messages` não vem.
function verifyQueueDepth() {
  const res = rabbit('GET', `/queues/%2F/${VERIFY_QUEUE}`);
  if (res.status !== 200) return -1;
  return res.json('messages') ?? 0;
}

export function setup() {
  rabbit('DELETE', `/queues/%2F/${VERIFY_QUEUE}`);
  const created = rabbit('PUT', `/queues/%2F/${VERIFY_QUEUE}`, { durable: false, auto_delete: false, arguments: {} });
  if (created.status >= 300) fail(`não criou a fila de verificação: ${created.status} ${created.body}`);
  for (const key of ['evt.video.completed', 'evt.video.failed']) {
    const bound = rabbit('POST', `/bindings/%2F/e/scyther.events/q/${VERIFY_QUEUE}`, { routing_key: key });
    if (bound.status >= 300) fail(`não ligou ${key}: ${bound.status}`);
  }

  if (MODE !== 'api') return {};
  const email = `carga-${Date.now()}@scyther.local`;
  const password = 'senha-de-carga-123';
  http.post(`${API}/auth/register`, JSON.stringify({ name: 'Carga', email, password }), { headers: { 'Content-Type': 'application/json' } });
  const login = http.post(`${API}/auth/login`, JSON.stringify({ email, password }), { headers: { 'Content-Type': 'application/json' } });
  if (login.status !== 200) fail(`login falhou: ${login.status} ${login.body}`);
  return { token: login.json('token') };
}

function traceparent() {
  const hex = (n) => crypto.randomUUID().replace(/-/g, '').slice(0, n);
  return `00-${hex(32)}-${hex(16)}-01`;
}

function viaBroker() {
  const videoId = crypto.randomUUID();
  const messageId = crypto.randomUUID();
  const envelope = {
    messageId,
    type: 'cmd.video.process',
    version: 1,
    occurredAt: new Date().toISOString(),
    correlationId: videoId,
    attempt: 1,
    payload: {
      videoId,
      userId: USER_ID,
      userEmail: USER_EMAIL,
      sourceKey: SOURCE_KEY,
      fps: 1,
      frameFormat: 'JPEG',
      originalFilename: `carga-${__ITER}.mp4`,
    },
  };
  const res = rabbit('POST', '/exchanges/%2F/scyther.events/publish', {
    routing_key: 'cmd.video.process',
    payload: JSON.stringify(envelope),
    payload_encoding: 'string',
    properties: {
      delivery_mode: 2,
      content_type: 'application/json',
      message_id: messageId,
      type: 'cmd.video.process',
      correlation_id: videoId,
      headers: { traceparent: traceparent() },
    },
  });
  return check(res, { 'pedido roteado para a fila': (r) => r.status === 200 && r.json('routed') === true });
}

function viaApi(token) {
  const auth = { Authorization: `Bearer ${token}`, 'Content-Type': 'application/json' };
  const created = http.post(
    `${API}/videos`,
    JSON.stringify({ filename: `carga-${__ITER}.mp4`, sizeBytes: video.byteLength, contentType: 'video/mp4', fps: 1, frameFormat: 'JPEG' }),
    { headers: auth },
  );
  if (!check(created, { 'vídeo criado': (r) => r.status === 201 })) return false;
  const id = created.json('video.id');
  const parts = created.json('upload.parts').map((part) => {
    const put = http.put(part.url, video, { headers: { 'Content-Type': 'video/mp4' } });
    check(put, { 'parte enviada ao S3': (r) => r.status === 200 });
    return { partNumber: part.partNumber, etag: put.headers.Etag || put.headers.ETag };
  });
  const done = http.post(`${API}/videos/${id}/complete`, JSON.stringify({ parts }), { headers: auth });
  return check(done, { 'upload confirmado e enfileirado': (r) => r.status === 200 });
}

export default function (data) {
  const ok = MODE === 'api' ? viaApi(data.token) : viaBroker();
  if (ok) accepted.add(1);
  sleep(1);
}

export function teardown() {
  // O k6 não expõe o valor do Counter no teardown: o total aceito é VIDEOS quando checks == 100%.
  const expected = VIDEOS;
  const deadline = Date.now() + DRAIN_TIMEOUT_S * 1000;
  let finished = verifyQueueDepth();
  while (finished < expected && Date.now() < deadline) {
    sleep(5);
    finished = verifyQueueDepth();
    console.log(`eventos finais: ${finished}/${expected}`);
  }
  rabbit('DELETE', `/queues/%2F/${VERIFY_QUEUE}`);
  console.log(`solicitados=${expected} finalizados=${finished} (concluídos + falhos)`);
  check(finished, { 'zero perda: solicitados = concluídos + falhos': (n) => n === expected });
}
