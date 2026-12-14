import http from 'k6/http';
import { check } from 'k6';
import { Counter, Rate, Trend } from 'k6/metrics';
import { buildUniqueIsbn, getConfig, waitForStartAt } from './lib/sync.js';

const cfg = getConfig();
const VUS = parseInt(__ENV.VUS || '20', 10);
const DURATION = __ENV.DURATION || '30s';
const USE_IDEMPOTENCY = (__ENV.USE_IDEMPOTENCY || 'true').toLowerCase() === 'true';

const librosInsertados = new Counter('libros_insertados');
const tasaError = new Rate('tasa_error_post_libro');
const latenciaPost = new Trend('latencia_post_libro_ms', true);

export const options = {
  vus: VUS,
  duration: DURATION,
  setupTimeout: '10m',
  thresholds: {
    http_req_failed: ['rate<0.05'],
    http_req_duration: ['p(95)<2000'],
  },
};

export function setup() {
  waitForStartAt(cfg.startAt);
  console.log(`[01_individual_libros] CLIENT_ID=${cfg.clientId} TARGET=${cfg.baseUrlLibros} VUS=${VUS} DURATION=${DURATION}`);
  return { runId: cfg.runId };
}

export default function (data) {
  const isbn = buildUniqueIsbn(cfg.clientId, data.runId, __VU, __ITER, 0);
  const payload = JSON.stringify({
    titulo: `Libro Distribuido ${cfg.clientId}-${__VU}-${__ITER}`,
    autor: `Autor ${cfg.clientId}`,
    isbn: isbn,
    precio: Number((10 + ((__VU + __ITER) % 90) + 0.5).toFixed(2)),
    estado: true,
  });

  const headers = { 'Content-Type': 'application/json' };
  if (USE_IDEMPOTENCY) {
    headers['Idempotency-Key'] = `ind-${cfg.clientId}-${data.runId}-${__VU}-${__ITER}`;
  }

  const res = http.post(`${cfg.baseUrlLibros}/api/libros`, payload, {
    headers,
    timeout: '60s',
    tags: { endpoint: 'POST_libros_individual', client: cfg.clientId },
  });

  latenciaPost.add(res.timings.duration);

  const ok = check(res, {
    'status es 201': (r) => r.status === 201,
    'retorna idLibro > 0': (r) => {
      try {
        const body = r.json();
        return body && body.idLibro > 0;
      } catch {
        return false;
      }
    },
  });

  if (ok) {
    librosInsertados.add(1);
    tasaError.add(0);
  } else {
    tasaError.add(1);
  }
}
