import { sleep } from 'k6';

/**
 * Lee las variables de entorno estándar usadas en las laptops L2..L6.
 */
export function getConfig() {
  const baseUrlLibros = (__ENV.BASE_URL_LIBROS || 'http://localhost:5000').replace(/\/+$/, '');
  const baseUrlInventario = (__ENV.BASE_URL_INVENTARIO || 'http://localhost:5001').replace(/\/+$/, '');
  const clientId = (__ENV.CLIENT_ID || 'L2').trim().toUpperCase().replace(/[^A-Z0-9]/g, '').slice(0, 4) || 'L2';
  const startAt = (__ENV.START_AT || '').trim();
  const runId = (__ENV.RUN_ID || String(Date.now()).slice(-6)).replace(/[^A-Za-z0-9]/g, '').slice(0, 6);

  return {
    baseUrlLibros,
    baseUrlInventario,
    clientId,
    startAt,
    runId,
  };
}

/**
 * Sincronización por reloj: si se pasa -e START_AT="HH:mm:ss",
 * espera en setup() hasta la hora exacta para disparar la carga
 * simultáneamente desde las 5 laptops cliente.
 */
export function waitForStartAt(startAt) {
  if (!startAt) {
    return;
  }

  const match = /^(\d{1,2}):(\d{2})(?::(\d{2}))?$/.exec(startAt);
  if (!match) {
    console.warn(`[SYNC] Formato inválido para START_AT="${startAt}". Use HH:mm:ss (ej. 15:30:00).`);
    return;
  }

  const hours = parseInt(match[1], 10);
  const minutes = parseInt(match[2], 10);
  const seconds = match[3] ? parseInt(match[3], 10) : 0;

  const now = new Date();
  const target = new Date(
    now.getFullYear(),
    now.getMonth(),
    now.getDate(),
    hours,
    minutes,
    seconds,
    0
  );

  const diffMs = target.getTime() - now.getTime();
  if (diffMs <= 0) {
    console.log(`[SYNC] START_AT=${startAt} ya pasó (${Math.abs(diffMs)} ms atrás). Iniciando de inmediato.`);
    return;
  }

  const waitSec = diffMs / 1000;
  console.log(`[SYNC] Esperando ${waitSec.toFixed(2)}s hasta START_AT=${startAt} para disparo sincronizado...`);
  sleep(waitSec);
  console.log(`[SYNC] ¡Disparo sincronizado iniciado a ${new Date().toTimeString().slice(0, 8)}!`);
}

/**
 * Genera un ISBN único <= 32 caracteres con prefijo CLIENT_ID para evitar
 * colisiones accidentales entre L2, L3, L4, L5 y L6.
 */
export function buildUniqueIsbn(clientId, runId, vu, iter, idx = 0) {
  const isbn = `${clientId}-${runId}-${vu}-${iter}-${idx}`;
  return isbn.length <= 32 ? isbn : isbn.slice(0, 32);
}
