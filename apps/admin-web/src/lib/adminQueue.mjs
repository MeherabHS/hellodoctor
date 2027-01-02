// The backend admits at most two of the heavier `/api/v1/admin/*` requests at a
// time (services/backend/src/admission.rs: the "Expensive" lane, `n.min(2)`)
// and answers 503 beyond that. Admin Web pages load several things at once
// (lists, counts, thumbnails, background polling), so its own calls queue
// here instead of racing into that ceiling. Reads rejected with 503 are
// retried a couple of times with a short back-off; writes are never retried.
// So are reads that waited longer than the service allows (408): what it was
// counting for them is usually ready by then, for every Admin. A page that
// shows that it waits (`wanted`) asks again for about two minutes.
// Plain .mjs (like inflight.mjs) so Node's test runner can load it directly.
import { signedFetch } from './session-key.ts';

export const ADMIN_SLOTS = 2;
let active = 0;
/** @type {(() => void)[]} */
const waiting = [];

/**
 * Runs `task` once one of the admin request slots is free.
 * @template T
 * @param {() => Promise<T>} task
 * @returns {Promise<T>}
 */
export async function withAdminSlot(task) {
  if (active >= ADMIN_SLOTS) await new Promise(resolve => waiting.push(() => resolve(undefined)));
  active++;
  try {
    return await task();
  } finally {
    active--;
    waiting.shift()?.();
  }
}

/** Longer than this site's own server waits for the service, renewing the
 * session included, so its answer normally comes first. */
export const REQUEST_LIMIT_MS = 35_000;

/**
 * A request without an answer ends after a while instead of leaving the page
 * waiting. Files have no limit here: they take as long as the connection needs.
 * @param {RequestInit} init
 * @returns {RequestInit}
 */
export function timeLimited(init, limitMs = REQUEST_LIMIT_MS) {
  if (init.signal || (init.body && typeof init.body !== 'string')) return init;
  return { ...init, signal: AbortSignal.timeout(limitMs) };
}

/** @param {number} ms */
const pause = ms => new Promise(resolve => setTimeout(resolve, ms));

const LATE_RETRIES_WHILE_WANTED = 12;

/**
 * Fetch through the admin slots. A GET/HEAD answered 503 (admission full) or
 * 408 (not ready in time) is retried up to `retries` times; anything else is
 * returned as is. With `init.wanted` a late answer is asked for again as long
 * as it says yes. What is on its way is never cancelled: the answer may bring
 * a renewed session.
 * @param {string} input
 * @param {RequestInit & {wanted?: () => boolean}} [init]
 * @param {number} [retries]
 * @param {number} [backoffMs]
 * @returns {Promise<Response>}
 */
export async function adminFetch(input, { wanted, ...init } = {}, retries = 2, backoffMs = 400) {
  const method = (init.method ?? 'GET').toUpperCase();
  const idempotent = method === 'GET' || method === 'HEAD';
  let refused = 0;
  let late = 0;
  for (;;) {
    const response = await withAdminSlot(() => {
      if (wanted && !wanted()) throw new DOMException('Nobody waits for this any more.', 'AbortError');
      return signedFetch(input, timeLimited(init));
    });
    const again = response.status === 503 ? refused++ < retries
      : response.status === 408 && late++ < (wanted ? LATE_RETRIES_WHILE_WANTED : retries);
    if (!again || !idempotent) return response;
    await pause(Math.min(backoffMs * (refused + late), 2000));
  }
}

/** For tests: current queue state. */
export const adminQueueState = () => ({ active, waiting: waiting.length });
