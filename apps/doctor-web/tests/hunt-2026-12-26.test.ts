import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { hasMoreRows, withNextPage } from '../src/lib/paging.ts';
import { heldConsultation } from '../src/lib/open-consultation.ts';
import { refreshOutcome } from '../src/lib/refresh-outcome.ts';
import { publishSlots, type SlotBatch } from '../src/lib/slot-batch.ts';
import { pendingSignOut } from '../src/lib/pending-sign-out.ts';

// Faults found by the bug hunt of 2026-12-26.
const source = (path: string) => readFileSync(new URL(`../src/${path}`, import.meta.url), 'utf8').replaceAll('\r\n', '\n');
const rows = (from: number, to: number) => Array.from({ length: to - from }, (_, i) => ({ id: String(from + i) }));

test('a busy or failing server does not sign the doctor out', () => {
  for (const status of [500, 502, 503, 504, 429, 408]) assert.equal(refreshOutcome(status), 'unavailable', String(status));
  for (const status of [400, 401, 403, 404, 422]) assert.equal(refreshOutcome(status), 'ended', String(status));
  assert.equal(refreshOutcome(200), 'renewed');
  const server = source('lib/server.ts');
  const thrown = server.indexOf("if (outcome === 'unavailable') throw");
  assert.ok(thrown > 0 && thrown < server.indexOf("if (outcome === 'ended') return null;"));
});

test('the open consultation follows what the server says about it', () => {
  const opened = { id: 'a', queue_actionable: true, rx: { allowed: false } };
  const now = { id: 'a', queue_actionable: true, rx: { allowed: true } };
  assert.equal(heldConsultation(opened, [now], true, []), now);
  // It left the list at the end of its slot: kept as last seen.
  assert.equal(heldConsultation(now, [{ id: 'b', queue_actionable: true, rx: { allowed: false } }], true, []), now);
  assert.equal(heldConsultation(now, [], false, []), now);
  const app = source('components/DoctorApplication.tsx');
  assert.ok(app.includes("heldConsultation(active, queue.data, page === 'telehealth', completedIds); if (held !== active) setActive(held);"));
  assert.match(app, /const queue = useAppointments\(enabled, [^;]*\? 'all' : 'upcoming', dialog === null && document === null\);/, 'every page asks again, the chat page too (EC-42)');
});

test('a room opened without choosing keeps the first live consultation', () => {
  const missed = { id: 'm', queue_actionable: false }, amina = { id: 'a', queue_actionable: true }, brian = { id: 'b', queue_actionable: true };
  assert.equal(heldConsultation(null, [missed, amina, brian], true, []), amina);
  assert.equal(heldConsultation(null, [missed, amina, brian], true, ['a']), brian, 'not one completed a moment ago');
  assert.equal(heldConsultation(null, [missed], true, []), null, 'nothing live: nothing is held');
  assert.equal(heldConsultation(null, [amina], false, []), null, 'only in the room');
});

test('every row of a long list can be reached, also after Refresh', () => {
  let list = rows(0, 100), end: number | null = null;
  const load = (to: number) => { const next = rows(list.length, to); list = withNextPage(list, next); end = next.length < 100 ? list.length : null; };
  assert.equal(hasMoreRows(list.length, end), true);
  load(200); assert.equal(hasMoreRows(list.length, end), true);
  load(260); assert.equal(list.length, 260); assert.equal(hasMoreRows(list.length, end), false);
  list = rows(0, 100); // Refresh reads the first page again
  assert.equal(hasMoreRows(list.length, end), true);
  load(200); load(200); assert.equal(hasMoreRows(list.length, end), false, 'exactly two full pages end too');
  assert.equal(hasMoreRows(99, null), false); assert.equal(hasMoreRows(0, null), false);
});

test('a row that moved to the next page is shown once', () => {
  assert.deepEqual(withNextPage(rows(0, 3), rows(2, 5)).map(row => row.id), ['0', '1', '2', '3', '4']);
});

test('the four long lists use the same rule', () => {
  for (const name of ['Chat', 'Qna', 'ConsultationHistory', 'Appointments']) {
    const text = source(`components/${name}.tsx`);
    assert.match(text, /hasMoreRows\(/, name); assert.match(text, /withNextPage\(/, name);
    assert.doesNotMatch(text, /setHasMore|setMore\(next\.length|done: next\.length/, name);
  }
});

const batch = (count: number): SlotBatch => ({ ranges: rows(0, count).map((_, i) => [new Date(i * 600000), new Date((i + 1) * 600000)]), keys: rows(0, count).map(row => `k${row.id}`), saved: [], taken: 0 });
const taken = (e: unknown) => e instanceof Error && e.message === 'taken';

test('times that already have a slot are passed over, the rest is published', async () => {
  const job = batch(5), asked: string[] = [];
  const finished = await publishSlots(job, async (from, _to, key) => { asked.push(key); if ([1, 2].includes(from.getTime() / 600000)) throw new Error('taken'); return `slot-${key}`; }, taken, () => true, () => {});
  assert.equal(finished, true);
  assert.deepEqual(job.saved, ['slot-k0', 'slot-k3', 'slot-k4']); assert.equal(job.taken, 2);
  assert.deepEqual(asked, ['k0', 'k1', 'k2', 'k3', 'k4'], 'each once');
});

test('after another failure Retry goes on with the same time and key', async () => {
  const job = batch(4), asked: string[] = []; let broken = true;
  const create = async (_from: Date, _to: Date, key: string) => { asked.push(key); if (key === 'k0') throw new Error('taken'); if (key === 'k2' && broken) throw new Error('offline'); return key; };
  await assert.rejects(publishSlots(job, create, taken, () => true, () => {}), /offline/);
  broken = false;
  assert.equal(await publishSlots(job, create, taken, () => true, () => {}), true);
  assert.deepEqual(asked, ['k0', 'k1', 'k2', 'k2', 'k3']); assert.deepEqual(job.saved, ['k1', 'k2', 'k3']);
});

test('publishing stops when the page is left', async () => {
  const job = batch(4); let open = true, shown = 0;
  assert.equal(await publishSlots(job, async (_from, _to, key) => { if (key === 'k1') open = false; return key; }, taken, () => open, () => { shown++; }), false);
  assert.deepEqual(job.saved, ['k0', 'k1']); assert.equal(shown, 1);
});

test('only an overlap counts as taken, and a window waits for its request', () => {
  const clinical = source('components/Clinical.tsx'), app = source('components/DoctorApplication.tsx');
  assert.ok(clinical.includes('e => e instanceof ApiError && e.status === 409,'));
  assert.equal(clinical.split('useHold(hold, busy);').length, 3, 'completion and availability');
  assert.ok(app.includes('onClose={() => { if (!holdDialog.current) close(); }}'));
});

test('a call that failed after joining leaves the channel', () => {
  const failure = source('lib/agora-client.ts').split('const diagnostic = callFailureDiagnostic(stage, error);')[1].split('} finally {')[0];
  assert.ok(failure.includes('if (this.client) { try { await this.client.leave(); }'));
  assert.ok(!failure.includes("stage === 'client_join' &&"));
});

test('signing out offline is remembered by the tab and done before a session is restored', () => {
  const history = { state: { doctorWebPage: 'chat' } as Record<string, unknown>, replaceState(state: Record<string, unknown>) { this.state = state; } };
  Object.assign(globalThis, { window: { history, location: { href: 'https://doctor.example.test/' } } });
  assert.equal(pendingSignOut.is(), false);
  pendingSignOut.set(); assert.equal(pendingSignOut.is(), true); assert.equal(history.state.doctorWebPage, 'chat');
  pendingSignOut.clear(); assert.equal(pendingSignOut.is(), false);
  delete (globalThis as { window?: unknown }).window;
  const app = source('components/DoctorApplication.tsx');
  const restore = app.slice(app.indexOf('const restore = useCallback('));
  assert.ok(restore.indexOf('if (pendingSignOut.is())') < restore.indexOf("api<Profile>('doctor/profile'"));
  assert.ok(app.includes('pendingSignOut.set(); await forgetSessionKey(); try { await signOutOnServer();'));
});

test('typed text is not thrown away', () => {
  const client = source('lib/client.ts'), chat = source('components/Chat.tsx'), articles = source('components/Articles.tsx');
  assert.ok(client.slice(client.indexOf('export function clearRuntime')).split('}')[0].includes('chatDrafts.clear();'), 'gone with the session');
  assert.ok(chat.includes("useState(()=>chatDrafts.get(chat.id)??'')"));
  assert.ok(articles.includes("back={{ label: 'My articles', onClick: back }}"));
});
