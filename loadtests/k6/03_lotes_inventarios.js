import http from 'k6/http';
import { check } from 'k6';
import { Counter, Rate, Trend } from 'k6/metrics';
import { buildUniqueIsbn, getConfig, waitForStartAt } from './lib/sync.js';

/**
 * Carga de inventarios en 2 modos:
 *   1) MODO=directo (default): POST /api/inventario/lote?batchSize=5000 directo a Inventario.Api (:5001)
 *   2) MODO=distribuido:       POST /api/libros/{id}/crear-inventario en Libro.Api (:5000) -> Inventario.Api (:5001)
 */
const cfg = getConfig();
const MODO = (__ENV.MODO || 'directo').toLowerCase();
const TOTAL_REGISTROS = parseInt(__ENV.TOTAL_REGISTROS || (MODO === 'directo' ? '10000' : '200'), 10);
const CHUNK_SIZE = parseInt(__ENV.CHUNK_SIZE || '5000', 10);
const BATCH_SIZE = parseInt(__ENV.BATCH_SIZE || '5000', 10);
const VUS = parseInt(__ENV.VUS || (MODO === 'directo' ? '2' : '10'), 10);
const TOTAL_ITERATIONS = MODO === 'directo' ? Math.max(1, Math.ceil(TOTAL_REGISTROS / CHUNK_SIZE)) : TOTAL_REGISTROS;

const inventariosInsertados = new Counter('inventarios_insertados');
const tasaError = new Rate('tasa_error_inventarios');
const latenciaMs = new Trend('latencia_inventarios_ms', true);

export const options = {
  scenarios: {
    carga_inventarios: {
      executor: 'shared-iterations',
      vus: Math.min(VUS, TOTAL_ITERATIONS),
      iterations: TOTAL_ITERATIONS,
      maxDuration: __ENV.MAX_DURATION || '20m',
    },
  },
  setupTimeout: '10m',
  thresholds: {
    http_req_failed: ['rate<0.10'],
  },
};

export function setup() {
  // Asegurar al menos un IdLibro válido para modo directo (FK_Inventarios_Libros)
  let seedIds = [];
  const listRes = http.get(`${cfg.baseUrlLibros}/api/libros?page=1&pageSize=100`);
  if (listRes.status === 200) {
    try {
      const parsed = listRes.json();
      if (parsed && Array.isArray(parsed.items)) {
        seedIds = parsed.items.map((x) => x.idLibro).filter((id) => id > 0);
      }
    } catch {
      // ignorar
    }
  }

  if (seedIds.length === 0) {
    const seedPayload = JSON.stringify({
      titulo: `Libro Semilla Inventario ${cfg.clientId}`,
      autor: `Sistema ${cfg.clientId}`,
      isbn: buildUniqueIsbn(cfg.clientId, cfg.runId, 0, 0, 0),
      precio: 19.99,
      estado: true,
    });
    const seedRes = http.post(`${cfg.baseUrlLibros}/api/libros`, seedPayload, {
      headers: { 'Content-Type': 'application/json' },
    });
    if (seedRes.status === 201) {
      const created = seedRes.json();
      if (created && created.idLibro) {
        seedIds.push(created.idLibro);
      }
    }
  }

  waitForStartAt(cfg.startAt);
  console.log(
    `[03_lotes_inventarios] MODO=${MODO} CLIENT_ID=${cfg.clientId} TOTAL=${TOTAL_REGISTROS} SEED_IDS=${seedIds.length}`
  );
  return { runId: cfg.runId, seedIds };
}

export default function (data) {
  if (MODO === 'distribuido') {
    // 1. Crear libro nuevo en Libro.Api (:5000)
    const libroPayload = JSON.stringify({
      titulo: `Libro DistInv ${cfg.clientId}-${__VU}-${__ITER}`,
      autor: `Autor ${cfg.clientId}`,
      isbn: buildUniqueIsbn(cfg.clientId, data.runId, __VU, __ITER, 1),
      precio: 35.0,
      estado: true,
    });

    const resLibro = http.post(`${cfg.baseUrlLibros}/api/libros`, libroPayload, {
      headers: {
        'Content-Type': 'application/json',
        'Idempotency-Key': `dist-lib-${cfg.clientId}-${data.runId}-${__VU}-${__ITER}`,
      },
      timeout: '60s',
      tags: { endpoint: 'POST_libros_para_distribuido', client: cfg.clientId },
    });

    if (resLibro.status !== 201) {
      tasaError.add(1);
      return;
    }

    const idLibro = resLibro.json('idLibro');

    // 2. Llamada distribuida: Libro.Api (:5000) -> Inventario.Api (:5001)
    const invPayload = JSON.stringify({
      idLibro: idLibro,
      stock: 50,
      stockMinimo: 10,
      ubicacion: `Pasillo-${cfg.clientId}-${(__VU % 10) + 1}`,
    });

    const resDist = http.post(
      `${cfg.baseUrlLibros}/api/libros/${idLibro}/crear-inventario`,
      invPayload,
      {
        headers: {
          'Content-Type': 'application/json',
          'Idempotency-Key': `dist-inv-${cfg.clientId}-${data.runId}-${__VU}-${__ITER}`,
        },
        timeout: '120s',
        tags: { endpoint: 'POST_libros_crear_inventario', client: cfg.clientId },
      }
    );

    latenciaMs.add(resDist.timings.duration);

    const ok = check(resDist, {
      'distribuido status es 200': (r) => r.status === 200,
    });

    if (ok) {
      inventariosInsertados.add(1);
      tasaError.add(0);
    } else {
      tasaError.add(1);
    }
    return;
  }

  // MODO DIRECTO: POST /api/inventario/lote?batchSize=5000
  const seedIds = data.seedIds && data.seedIds.length > 0 ? data.seedIds : [1];
  const remaining = TOTAL_REGISTROS - __ITER * CHUNK_SIZE;
  const count = Math.min(CHUNK_SIZE, Math.max(1, remaining));

  const lote = new Array(count);
  for (let i = 0; i < count; i++) {
    lote[i] = {
      idLibro: seedIds[i % seedIds.length],
      stock: 20 + (i % 100),
      stockMinimo: 5,
      ubicacion: `Bodega-${cfg.clientId}-P${(i % 20) + 1}`,
    };
  }

  const res = http.post(
    `${cfg.baseUrlInventario}/api/inventario/lote?batchSize=${BATCH_SIZE}`,
    JSON.stringify(lote),
    {
      headers: {
        'Content-Type': 'application/json',
        'Idempotency-Key': `blk-inv-${cfg.clientId}-${data.runId}-${__VU}-${__ITER}`,
      },
      timeout: '120s',
      tags: { endpoint: 'POST_inventario_lote', batchSize: String(BATCH_SIZE), client: cfg.clientId },
    }
  );

  latenciaMs.add(res.timings.duration);

  const ok = check(res, {
    'directo lote status es 201': (r) => r.status === 201,
    'insertados coincide': (r) => {
      try {
        return r.json('insertados') === count;
      } catch {
        return false;
      }
    },
  });

  if (ok) {
    inventariosInsertados.add(count);
    tasaError.add(0);
  } else {
    tasaError.add(1);
  }
}
