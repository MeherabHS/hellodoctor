import test from 'node:test';
import assert from 'node:assert/strict';
import {ADMIN_SLOTS,adminFetch,adminQueueState,timeLimited,withAdminSlot} from '../src/lib/adminQueue.mjs';
import {outcomeUnknown} from '../src/lib/i18n/apiErrors.ts';

test('no more than two admin requests run at once and every queued task completes', async () => {
  let running = 0; let peak = 0;
  const task = (ms: number) => withAdminSlot(async () => {
    running++; peak = Math.max(peak, running);
    await new Promise(r => setTimeout(r, ms));
    running--; return ms;
  });
  const results = await Promise.all([30, 10, 20, 5, 15, 25].map(task));
  assert.equal(ADMIN_SLOTS, 2);
  assert.equal(peak, 2);
  assert.deepEqual(results, [30, 10, 20, 5, 15, 25]);
  assert.deepEqual(adminQueueState(), {active: 0, waiting: 0});
});

test('a failed task frees its slot', async () => {
  await assert.rejects(withAdminSlot(async () => { throw new Error('boom'); }));
  assert.deepEqual(adminQueueState(), {active: 0, waiting: 0});
});

test('reads turned away with 503 are retried; writes and other errors are not', async () => {
  const before = globalThis.fetch;
  try {
    let calls = 0;
    globalThis.fetch = async () => new Response('', {status: ++calls < 3 ? 503 : 200});
    assert.equal((await adminFetch('/api/proxy/admin/x', {}, 2, 1)).status, 200);
    assert.equal(calls, 3);

    calls = 0;
    globalThis.fetch = async () => { calls++; return new Response('', {status: 503}); };
    assert.equal((await adminFetch('/api/proxy/admin/x', {method: 'POST'}, 2, 1)).status, 503);
    assert.equal(calls, 1, 'a write is sent once');

    calls = 0;
    globalThis.fetch = async () => { calls++; return new Response('', {status: 500}); };
    assert.equal((await adminFetch('/api/proxy/admin/x', {}, 2, 1)).status, 500);
    assert.equal(calls, 1, 'an error is not asked for again');

    // A count that took longer than the service lets anybody wait.
    calls = 0;
    globalThis.fetch = async () => new Response('', {status: ++calls < 2 ? 408 : 200});
    assert.equal((await adminFetch('/api/proxy/admin/x', {}, 2, 1)).status, 200);
    calls = 0;
    globalThis.fetch = async () => { calls++; return new Response('', {status: 408}); };
    assert.equal((await adminFetch('/api/proxy/admin/x', {method: 'POST'}, 2, 1)).status, 408);
    assert.equal(calls, 1, 'a late write is never sent twice');

    // A page that shows that it waits asks on, until nobody waits any more.
    calls = 0;
    const wanted = () => calls < 6;
    await assert.rejects(adminFetch('/api/proxy/admin/x', {wanted}, 2, 1), {name: 'AbortError'});
    assert.equal(calls, 6);
    calls = 0;
    assert.equal((await adminFetch('/api/proxy/admin/x', {wanted: () => true}, 2, 1)).status, 408);
    assert.equal(calls, 13, 'not for ever');
    assert.deepEqual(adminQueueState(), {active: 0, waiting: 0});

    calls = 0;
    globalThis.fetch = async () => { calls++; return new Response('', {status: 503}); };
    assert.equal((await adminFetch('/api/proxy/admin/x', {}, 2, 1)).status, 503);
    assert.equal(calls, 3, 'gives up after the retry budget');
  } finally { globalThis.fetch = before; }
});

test('a request without an answer ends by itself; files and own signals keep theirs', async () => {
  const limited = timeLimited({method: 'POST', body: '{}'}, 10);
  assert.ok(limited.signal);
  await new Promise(r => setTimeout(r, 40));
  assert.equal(limited.signal.aborted, true);
  assert.equal(limited.signal.reason.name, 'TimeoutError');

  assert.equal(timeLimited({body: new Uint8Array(2)}, 10).signal, undefined);
  const own = new AbortController().signal;
  assert.equal(timeLimited({signal: own}, 10).signal, own);
});

test('only an answer about the request itself says that nothing was done', () => {
  for (const unknown of [
    new TypeError('Failed to fetch'),
    new DOMException('The operation timed out.', 'TimeoutError'),
    new Error('API Error [503]: {"error":{"message":"unavailable"}}'),
    new Error('API Error [409]: {"error":{"message":"Already approved."}}'),
  ]) assert.equal(outcomeUnknown(unknown), true, String(unknown));
  for (const refused of [
    new Error('API Error [422]: {"error":{"message":"Add a reason."}}'),
    new Error('API Error [403]: {"error":{"message":"Not allowed."}}'),
  ]) assert.equal(outcomeUnknown(refused), false, String(refused));
});
