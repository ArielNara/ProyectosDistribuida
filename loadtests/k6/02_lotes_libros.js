import http from 'k6/http';
import { check } from 'k6';
import { Counter, Rate, Trend } from 'k6/metrics';
import { buildUniqueIsbn, getConfig, waitForStartAt } from './lib/sync.js';

/**
 * Inserción masiva de libros vía POST /api/libros/lote?batchSize=5000 (SqlBulkCopy).
 * Ejemplos:
 *   10k:  k6 run -e TOTAL_REGISTROS=10000  -e CHUNK_SIZE=5000  -e BATCH_SIZE=5000  -e VUS=2  02_lotes_libros.js
 *   100k: k6 run -e TOTAL_REGISTROS=100000 -e CHUNK_SIZE=5000  -e BATCH_SIZE=5000  -e VUS=4  02_lotes_libros.js
 *   1M:   k6 run -e TOTAL_REGISTROS=1000000 -e CHUNK_SIZE=10000 -e BATCH_SIZE=10000 -e VUS=5  02_lotes_libros.js
 */
const cfg = getConfig();
const TOTAL_REGISTROS = parseInt(__ENV.TOTAL_REGISTROS || '10000', 10);
const CHUNK_SIZE = parseInt(__ENV.CHUNK_SIZE || '5000', 10);
const BATCH_SIZE = parseInt(__ENV.BATCH_SIZE || '5000', 10);
const VUS = parseInt(__ENV.VUS || '2', 10);
const TOTAL_LOTES = Math.max(1, Math.ceil(TOTAL_REGISTROS / CHUNK_SIZE));

const filasInsertadas = new Counter('libros_lote_filas_insertadas');
const lotesExitosos = new Counter('libros_lotes_exitosos');
const tasaError = new Rate('tasa_error_lote_libros');
const duracionLote = new Trend('duracion_lote_libros_ms', true);

export const options = {
  scenarios: {
    carga_masiva_libros: {
      executor: 'shared-iterations',
      vus: Math.min(VUS, TOTAL_LOTES),
      iterations: TOTAL_LOTES,
      maxDuration: __ENV.MAX_DURATION || '30m',
    },
  },
  setupTimeout: '10m',
  thresholds: {
    http_req_failed: ['rate<0.05'],
  },
};

export function setup() {
  waitForStartAt(cfg.startAt);
  console.log(
    `[02_lotes_libros] CLIENT_ID=${cfg.clientId} TOTAL=${TOTAL_REGISTROS} CHUNK=${CHUNK_SIZE} BATCH=${BATCH_SIZE} LOTES=${TOTAL_LOTES} VUS=${Math.min(VUS, TOTAL_LOTES)}`
  );
  return { runId: cfg.runId };
}

export default function (data) {
  const iterGlobal = __ITER;
  const remaining = TOTAL_REGISTROS - iterGlobal * CHUNK_SIZE;
  const count = Math.min(CHUNK_SIZE, Math.max(1, remaining));

  const lote = new Array(count);
  for (let i = 0; i < count; i++) {
    lote[i] = {
      titulo: `BulkLibro ${cfg.clientId}-${__VU}-${iterGlobal}-${i}`,
      autor: `Autor Bulk ${cfg.clientId}`,
      isbn: buildUniqueIsbn(cfg.clientId, data.runId, __VU, iterGlobal, i),
      precio: 25.5,
      estado: true,
    };
  }

  const res = http.post(
    `${cfg.baseUrlLibros}/api/libros/lote?batchSize=${BATCH_SIZE}`,
    JSON.stringify(lote),
    {
      headers: {
        'Content-Type': 'application/json',
        'Idempotency-Key': `blk-lib-${cfg.clientId}-${data.runId}-${__VU}-${iterGlobal}`,
      },
      timeout: '120s',
      tags: { endpoint: 'POST_libros_lote', batchSize: String(BATCH_SIZE), client: cfg.clientId },
    }
  );

  duracionLote.add(res.timings.duration);

  const ok = check(res, {
    'status es 201': (r) => r.status === 201,
    'insertados coincide con lote': (r) => {
      try {
        const body = r.json();
        return body && body.insertados === count;
      } catch {
        return false;
      }
    },
  });

  if (ok) {
    lotesExitosos.add(1);
    filasInsertadas.add(count);
    tasaError.add(0);
  } else {
    tasaError.add(1);
  }
}
