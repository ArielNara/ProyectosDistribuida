import http from 'k6/http';
import { check } from 'k6';
import { Counter, Rate } from 'k6/metrics';
import { buildUniqueIsbn, getConfig, waitForStartAt } from './lib/sync.js';

/**
 * Prueba de idempotencia y reintentos:
 *   1) POST /api/libros con misma Idempotency-Key (3 envíos): el 1ro crea, 2do y 3ro rebotan respuesta original sin duplicar.
 *   2) POST /api/libros/{id}/crear-inventario con misma Idempotency-Key (propagada a Inventario.Api): sin duplicados.
 *   3) POST /api/libros/lote con misma Idempotency-Key (2 envíos): sin duplicados en SqlBulkCopy.
 */
const cfg = getConfig();
const VUS = parseInt(__ENV.VUS || '10', 10);
const ITERATIONS = parseInt(__ENV.ITERATIONS || '30', 10);

const replaysDetectados = new Counter('idempotency_replays_detectados');
const fallosIdempotencia = new Rate('idempotency_tasa_fallo');

export const options = {
  scenarios: {
    idempotencia_reintentos: {
      executor: 'shared-iterations',
      vus: VUS,
      iterations: ITERATIONS,
      maxDuration: '10m',
    },
  },
  setupTimeout: '10m',
  thresholds: {
    idempotency_tasa_fallo: ['rate<0.01'],
  },
};

export function setup() {
  waitForStartAt(cfg.startAt);
  console.log(
    `[05_idempotencia_reintentos] CLIENT_ID=${cfg.clientId} LIBROS=${cfg.baseUrlLibros} VUS=${VUS} ITERATIONS=${ITERATIONS}`
  );
  return { runId: cfg.runId };
}

export default function (data) {
  // --- Caso 1: POST /api/libros con reintentos idénticos ---
  const keyLibro = `idem-lib-${cfg.clientId}-${data.runId}-${__VU}-${__ITER}`;
  const libroPayload = JSON.stringify({
    titulo: `Libro Idempotente ${cfg.clientId}-${__VU}-${__ITER}`,
    autor: `Autor Idem ${cfg.clientId}`,
    isbn: buildUniqueIsbn(cfg.clientId, data.runId, __VU, __ITER, 0),
    precio: 29.99,
    estado: true,
  });

  const headersLibro = {
    'Content-Type': 'application/json',
    'Idempotency-Key': keyLibro,
  };

  const r1 = http.post(`${cfg.baseUrlLibros}/api/libros`, libroPayload, { headers: headersLibro, timeout: '60s' });
  const r2 = http.post(`${cfg.baseUrlLibros}/api/libros`, libroPayload, { headers: headersLibro, timeout: '60s' });
  const r3 = http.post(`${cfg.baseUrlLibros}/api/libros`, libroPayload, { headers: headersLibro, timeout: '60s' });

  const id1 = r1.status === 201 ? r1.json('idLibro') : null;
  const id2 = r2.status === 201 ? r2.json('idLibro') : null;
  const id3 = r3.status === 201 ? r3.json('idLibro') : null;

  const okLibro = check(
    { r1, r2, r3 },
    {
      'libro 1er envio 201': () => r1.status === 201 && id1 > 0,
      'libro 2do envio replay mismo idLibro': () => r2.status === 201 && id2 === id1 && r2.headers['X-Idempotency-Replay'] === 'true',
      'libro 3er envio replay mismo idLibro': () => r3.status === 201 && id3 === id1 && r3.headers['X-Idempotency-Replay'] === 'true',
    }
  );

  if (r2.headers['X-Idempotency-Replay'] === 'true') replaysDetectados.add(1);
  if (r3.headers['X-Idempotency-Replay'] === 'true') replaysDetectados.add(1);

  // --- Caso 2: POST /api/libros/{id}/crear-inventario (propagación de Idempotency-Key a Inventario.Api) ---
  let okDist = true;
  if (id1 && id1 > 0) {
    const keyDist = `idem-dist-${cfg.clientId}-${data.runId}-${__VU}-${__ITER}`;
    const distPayload = JSON.stringify({
      idLibro: id1,
      stock: 40,
      stockMinimo: 5,
      ubicacion: `Pasillo-Idem-${cfg.clientId}`,
    });
    const headersDist = {
      'Content-Type': 'application/json',
      'Idempotency-Key': keyDist,
    };

    const d1 = http.post(`${cfg.baseUrlLibros}/api/libros/${id1}/crear-inventario`, distPayload, {
      headers: headersDist,
      timeout: '120s',
    });
    const d2 = http.post(`${cfg.baseUrlLibros}/api/libros/${id1}/crear-inventario`, distPayload, {
      headers: headersDist,
      timeout: '120s',
    });

    okDist = check(
      { d1, d2 },
      {
        'distribuido 1er envio 200': () => d1.status === 200,
        'distribuido 2do envio replay 200': () => d2.status === 200 && d2.headers['X-Idempotency-Replay'] === 'true',
      }
    );

    if (d2.headers['X-Idempotency-Replay'] === 'true') replaysDetectados.add(1);
  }

  // --- Caso 3: POST /api/libros/lote con reintento idéntico ---
  const keyLote = `idem-lote-${cfg.clientId}-${data.runId}-${__VU}-${__ITER}`;
  const lotePayload = JSON.stringify([
    {
      titulo: `LoteIdem A ${cfg.clientId}-${__VU}-${__ITER}`,
      autor: `Autor ${cfg.clientId}`,
      isbn: buildUniqueIsbn(cfg.clientId, data.runId, __VU, __ITER, 10),
      precio: 15.0,
      estado: true,
    },
    {
      titulo: `LoteIdem B ${cfg.clientId}-${__VU}-${__ITER}`,
      autor: `Autor ${cfg.clientId}`,
      isbn: buildUniqueIsbn(cfg.clientId, data.runId, __VU, __ITER, 11),
      precio: 16.0,
      estado: true,
    },
  ]);

  const headersLote = {
    'Content-Type': 'application/json',
    'Idempotency-Key': keyLote,
  };

  const b1 = http.post(`${cfg.baseUrlLibros}/api/libros/lote?batchSize=1000`, lotePayload, {
    headers: headersLote,
    timeout: '60s',
  });
  const b2 = http.post(`${cfg.baseUrlLibros}/api/libros/lote?batchSize=1000`, lotePayload, {
    headers: headersLote,
    timeout: '60s',
  });

  const okLote = check(
    { b1, b2 },
    {
      'lote 1er envio 201': () => b1.status === 201 && b1.json('insertados') === 2,
      'lote 2do envio replay 201 sin duplicar': () =>
        b2.status === 201 &&
        b2.json('insertados') === 2 &&
        b2.headers['X-Idempotency-Replay'] === 'true',
    }
  );

  if (b2.headers['X-Idempotency-Replay'] === 'true') replaysDetectados.add(1);

  fallosIdempotencia.add(okLibro && okDist && okLote ? 0 : 1);
}
