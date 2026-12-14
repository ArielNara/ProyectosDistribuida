import http from 'k6/http';
import { check } from 'k6';
import { Counter, Rate, Trend } from 'k6/metrics';
import { buildUniqueIsbn, getConfig, waitForStartAt } from './lib/sync.js';

/**
 * Concurrencia escalada: 10 -> 50 -> 100 -> 200 VUs para observar
 * latencia p95/p99, contención de locks, PAGELATCH_EX y deadlocks (1205).
 */
const cfg = getConfig();
const STAGE_DURATION = __ENV.STAGE_DURATION || '30s';

const exitos = new Counter('concurrencia_exitos');
const conflictos409 = new Counter('concurrencia_conflictos_409');
const deadlocks503 = new Counter('concurrencia_deadlocks_503');
const timeouts504 = new Counter('concurrencia_timeouts_504');
const tasaError = new Rate('concurrencia_tasa_error');
const latencia = new Trend('concurrencia_latencia_ms', true);

export const options = {
  stages: [
    { duration: STAGE_DURATION, target: 10 },
    { duration: STAGE_DURATION, target: 50 },
    { duration: STAGE_DURATION, target: 100 },
    { duration: STAGE_DURATION, target: 200 },
    { duration: '15s', target: 0 },
  ],
  setupTimeout: '10m',
  thresholds: {
    http_req_duration: ['p(95)<5000'],
    concurrencia_tasa_error: ['rate<0.10'],
  },
};

export function setup() {
  waitForStartAt(cfg.startAt);
  console.log(
    `[04_concurrencia_escalada] CLIENT_ID=${cfg.clientId} TARGET=${cfg.baseUrlLibros} STAGES=10->50->100->200 (${STAGE_DURATION} c/u)`
  );
  return { runId: cfg.runId };
}

export default function (data) {
  const isbn = buildUniqueIsbn(cfg.clientId, data.runId, __VU, __ITER, 0);
  const payload = JSON.stringify({
    titulo: `Stress Libro ${cfg.clientId}-${__VU}-${__ITER}`,
    autor: `Autor Stress ${cfg.clientId}`,
    isbn: isbn,
    precio: 42.75,
    estado: true,
  });

  const res = http.post(`${cfg.baseUrlLibros}/api/libros`, payload, {
    headers: {
      'Content-Type': 'application/json',
      'Idempotency-Key': `conc-${cfg.clientId}-${data.runId}-${__VU}-${__ITER}`,
    },
    timeout: '60s',
    tags: { endpoint: 'POST_libros_concurrencia', client: cfg.clientId },
  });

  latencia.add(res.timings.duration);

  if (res.status === 201) {
    exitos.add(1);
    tasaError.add(0);
  } else if (res.status === 409) {
    conflictos409.add(1);
    tasaError.add(1);
  } else if (res.status === 503) {
    deadlocks503.add(1);
    tasaError.add(1);
  } else if (res.status === 504) {
    timeouts504.add(1);
    tasaError.add(1);
  } else {
    tasaError.add(1);
  }

  check(res, {
    'status es 201': (r) => r.status === 201,
  });
}
