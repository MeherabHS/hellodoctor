// A copied session cookie must be useless elsewhere, and a session must end
// with the browser and after 6 hours (docs/AUTH_SECURITY.md 2.2). Runs the
// real src/lib/server.ts; only the framework's cookie jar is a stand-in. The
// seal and the signature themselves are tested in admin-web, which shares them.
import test from 'node:test';
import assert from 'node:assert/strict';
import { existsSync, readFileSync } from 'node:fs';
import { createRequire, registerHooks } from 'node:module';
import { fileURLToPath, pathToFileURL } from 'node:url';

type Cookie = { value: string; options: Record<string, unknown> };
const jar = new Map<string, Cookie>();
const g = globalThis as Record<string, unknown>;
g.testCookies = { get: (name: string) => jar.get(name), delete: ({ name }: { name: string }) => { jar.delete(name); },
  set: (name: string, value: string, options: Record<string, unknown>) => { jar.set(name, { value, options }); } };
const nextServer = pathToFileURL(createRequire(import.meta.url).resolve('next/server')).href;
registerHooks({
  resolve(spec, context, next) {
    if (spec === 'next/headers') return { url: 'data:text/javascript,export const cookies=async()=>globalThis.testCookies;export const headers=async()=>new Headers();', shortCircuit: true };
    if (spec === 'next/server') return next(nextServer, context);
    if (spec.startsWith('.') && context.parentURL?.includes('/src/')) {
      const file = new URL(`${spec}.ts`, context.parentURL);
      if (existsSync(fileURLToPath(file))) return next(file.href, context);
      if (spec.endsWith('.json')) return { url: new URL(spec, context.parentURL).href, format: 'module', shortCircuit: true };
    }
    return next(spec, context);
  },
  load(url, context, next) {
    return url.endsWith('.json') ? { format: 'module', source: `export default ${readFileSync(fileURLToPath(url), 'utf8')}`, shortCircuit: true } : next(url, context);
  },
});
const ORIGIN = 'https://doctor.example.test';
Object.assign(process.env, { ENVIRONMENT: 'test', BACKEND_URL: 'http://backend.test', DOCTOR_WEB_ORIGIN: ORIGIN });
g.window = { location: { origin: ORIGIN } };
const HOUR = 3_600_000;
const { NextRequest } = await import('next/server');
const { handleAuth, handlePhoto, handleProxy } = await import('../src/lib/server.ts');
const { forgetSessionKey, keepSessionKey, newSessionKey, sessionProof } = await import('../src/lib/session-key.ts');
const { openToken } = await import('../src/lib/session-seal.ts');

/** The backend: issues tokens, and remembers what it was asked. */
function backend(family = 'refresh') {
  const calls: { path: string; bearer: string; body: Record<string, string> }[] = []; let issued = 1;
  g.fetch = async (url: string, init: RequestInit = {}) => {
    const path = new URL(url).pathname.replace('/api/v1/', '');
    calls.push({ path, bearer: new Headers(init.headers).get('Authorization') ?? '', body: init.body ? JSON.parse(String(init.body)) : {} });
    if (path === 'auth/doctor/login') return Response.json({ success: true, data: { session_token: 'challenge-1' } });
    if (path === 'auth/password-reset/verify-otp') return Response.json({ success: true, data: { reset_authorization: 'reset-1', expires_in: 600 } });
    if (path === 'auth/refresh') issued++;
    return Response.json({ success: true, data: { access_token: `access-${issued}`, refresh_token: `${family}-${issued}` } });
  };
  return calls;
}
async function request(path: string, method = 'GET', body?: object, options: { proof?: string | null; opened?: boolean } = {}) {
  const proof = options.proof === undefined ? await sessionProof(method, path) : options.proof;
  return new NextRequest(ORIGIN + path, { method, body: body && JSON.stringify(body), headers: { origin: ORIGIN, 'content-type': 'application/json',
    ...(proof ? { 'X-Session-Proof': proof } : {}), ...(options.opened ? { 'X-Page-Opened': '1' } : {}) } });
}
const auth = async (action: string, body: object = {}, proof?: string | null) => handleAuth(await request(`/api/auth/${action}`, 'POST', body, { proof }), action);
const profile = async (options = {}) => handleProxy(await request('/api/proxy/doctor/profile', 'GET', undefined, options), ['doctor', 'profile']);
/** `family`: renewals are remembered per token, and real tokens are unique. */
async function signIn(family = 'refresh') {
  jar.clear(); const calls = backend(family);
  await keepSessionKey(await newSessionKey());
  assert.equal((await auth('login', { email: 'doctor@example.test', password: 'secret', turnstile_token: '' })).status, 200);
  assert.ok(!jar.get('hd_doctor_challenge')!.value.includes('challenge-1'));
  assert.equal((await auth('verify', { otp_code: '123456' })).status, 200);
  return calls;
}

test('a refresh while waiting for the code: the step is kept in a sealed cookie, and ends with the code', async t => {
  const KEPT = 'hd_doctor_waiting', waiting = async () => (await (await auth('waiting')).json()).data;
  const form = { email: 'doctor@example.test', password: 'secret', turnstile_token: '' };
  const start = async () => { jar.clear(); backend(); await keepSessionKey(await newSessionKey()); assert.equal((await auth('login', form)).status, 200); };
  await start();
  const { value, options } = jar.get(KEPT)!;
  assert.equal(options.maxAge, undefined, 'goes with the browser'); assert.equal(options.httpOnly, true);
  assert.ok(!Buffer.from(value.split('.')[2], 'base64url').toString('latin1').includes('sign-in'), 'sealed');
  const kept = await waiting();
  assert.equal(kept.kind, 'sign-in'); assert.ok(kept.ends - Date.now() <= 300_000);
  assert.ok(!JSON.stringify(kept).includes('challenge-1'), 'the page never gets the sign-in token');
  // The page asks for a session first: nobody is signed in, and that must not
  // throw the waiting sign-in away.
  assert.equal((await profile({ opened: true })).status, 401);
  assert.equal((await waiting()).kind, 'sign-in');
  assert.equal((await auth('verify', { otp_code: '123456' })).status, 200);
  assert.equal(jar.has(KEPT), false, 'used');

  // "Use a different account", too many wrong codes, and five minutes later.
  await start(); assert.equal((await auth('waiting', { forget: true })).status, 200); assert.equal(await waiting(), null);
  await start(); const answer = g.fetch;
  g.fetch = async () => Response.json({ success: false, error: { code: 'X', message: 'Wrong.' } }, { status: 401 });
  // The server ends a code at the fifth wrong try and answers 401 to all of them.
  const { ends } = await waiting();
  for (let n = 1; n < 5; n++) { await auth('verify', { otp_code: '000000' }); assert.equal((await waiting())?.ends, ends, `wrong code ${n}: it still works, and no longer than before`); }
  await auth('verify', { otp_code: '000000' }); assert.equal(await waiting(), null, 'five wrong codes');
  g.fetch = answer; await start();
  g.fetch = async () => Response.json({ success: false, error: { code: 'RATE_LIMIT_EXCEEDED', message: 'Too many.' } }, { status: 429, headers: { 'Retry-After': '669' } });
  const refused = await auth('verify', { otp_code: '000000' });
  assert.equal(refused.headers.get('Retry-After'), '669', 'the page can count down'); assert.equal(await waiting(), null);
  g.fetch = answer;
  await start(); const later = Date.now() + 300_001; t.mock.timers.enable({ apis: ['Date'], now: later }); assert.equal(await waiting(), null); t.mock.timers.reset();

  // A new password: the email comes back, a second code is not needed.
  await auth('reset-request', { email: 'Doctor@Example.test', turnstile_token: '' });
  const reset = await waiting(); assert.deepEqual([reset.kind, reset.email], ['reset', 'doctor@example.test']);
  assert.equal((await auth('reset-verify', { email: reset.email, otp_code: '123456' })).status, 200); assert.equal(jar.has(KEPT), false, 'the code is used');
});

test('a refresh on the new password opens that step again, until the reset is over', async t => {
  const waiting = async () => (await (await auth('waiting')).json()).data, password = { new_password: 'Mango7&x' };
  const start = async () => { jar.clear(); backend(); await keepSessionKey(await newSessionKey()); assert.equal((await auth('reset-verify', { email: 'doctor@example.test', otp_code: '123456' })).status, 200); };
  await start();
  const kept = await waiting(); assert.deepEqual(Object.keys(kept).sort(), ['email', 'ends', 'kind'], 'the page never gets the reset right');
  assert.equal(kept.kind, 'new-password'); assert.ok(kept.ends - Date.now() <= 600_000);
  // The page asks for a session first: nobody is signed in, and that must not throw the step away.
  assert.equal((await profile({ opened: true })).status, 401); assert.equal((await waiting()).kind, 'new-password');
  const answer = g.fetch, no = (status: number) => { g.fetch = async () => Response.json({ success: false, error: { code: 'X', message: 'No.' } }, { status }); };
  for (const status of [422, 429, 503]) { no(status); await auth('reset-complete', password); assert.equal((await waiting()).kind, 'new-password', String(status)); }
  g.fetch = answer; assert.equal((await auth('reset-complete', password)).status, 200); assert.equal(await waiting(), null, 'used');

  await start(); no(401); assert.equal((await auth('reset-complete', password)).status, 401); assert.equal(await waiting(), null, 'the server no longer accepts it');
  await start(); await auth('waiting', { forget: true }); assert.equal(await waiting(), null, 'back to sign in');
  await start(); await auth('login', { email: 'doctor@example.test', password: 'secret', turnstile_token: '' }); assert.equal((await waiting()).kind, 'sign-in', 'the newer step counts');
  await start(); t.mock.timers.enable({ apis: ['Date'], now: Date.now() + 600_001 }); assert.equal(await waiting(), null, 'ten minutes later'); t.mock.timers.reset();
});

test('the cookies hold no usable token and are dropped when the browser closes', async () => {
  await signIn();
  assert.deepEqual([...jar.keys()].sort(), ['hd_doctor_access', 'hd_doctor_open', 'hd_doctor_refresh', 'hd_doctor_scope']);
  for (const [name, { value, options }] of jar) {
    assert.ok(!value.includes('access-1') && !value.includes('refresh-1'), name);
    assert.equal(options.maxAge, undefined, `${name} has no lifetime of its own`); assert.equal(options.httpOnly, true); assert.equal(options.sameSite, 'strict');
  }
});

test('the browser that signed in works; the same cookies anywhere else do not', async () => {
  const calls = await signIn();
  assert.equal((await profile()).status, 200); assert.equal(calls.at(-1)!.bearer, 'Bearer access-1');
  const before = calls.length, cookies = new Map(jar), thief = await newSessionKey();
  assert.equal((await profile({ proof: null })).status, 428);
  assert.equal((await profile({ proof: await sessionProof('GET', '/api/proxy/doctor/profile', thief) })).status, 428);
  assert.equal((await handlePhoto(await request('/api/photo', 'GET', undefined, { proof: null }))).status, 428);
  assert.equal((await auth('alive', { hidden: false }, null)).status, 428);
  assert.equal(calls.length, before, 'nothing reached the backend'); assert.deepEqual(jar, cookies);
  assert.equal((await profile()).status, 200, 'the doctor stays signed in');
});

test('the emailed code and the reset right only work in the browser that asked', async () => {
  const calls = await signIn();
  await auth('login', { email: 'doctor@example.test', password: 'secret', turnstile_token: '' });
  const thief = await newSessionKey(), other = (action: string) => sessionProof('POST', `/api/auth/${action}`, thief);
  assert.equal((await auth('verify', { otp_code: '123456' }, await other('verify'))).status, 428);
  assert.equal((await auth('reset-verify', { email: 'doctor@example.test', otp_code: '123456' })).status, 200);
  assert.ok(!jar.get('hd_doctor_reset')!.value.includes('reset-1'));
  const password = { new_password: 'a-long-new-password' };
  // The same least length as the server and the apps.
  assert.equal((await auth('reset-complete', { new_password: 'Seven7!' })).status, 422);
  assert.equal((await auth('reset-complete', password, await other('reset-complete'))).status, 428);
  assert.ok(!calls.some(c => c.path === 'auth/password-reset/complete'));
  assert.equal((await auth('reset-complete', password)).status, 200);
  assert.equal(calls.at(-1)!.body.reset_authorization, 'reset-1');
});

test('renewing keeps the end; after 6 hours the session is over here and on the server', async t => {
  t.mock.timers.enable({ apis: ['Date'], now: Date.now() });
  const calls = await signIn();
  const end = () => openToken('hd_doctor_refresh', jar.get('hd_doctor_refresh')?.value)!.ends; const first = end();
  t.mock.timers.tick(20 * 60_000);
  assert.equal((await profile()).status, 200);
  assert.deepEqual(calls.slice(-2).map(c => c.path), ['auth/refresh', 'doctor/profile']); assert.equal(calls.at(-1)!.bearer, 'Bearer access-2');
  assert.equal(end(), first, 'renewed, not extended');
  t.mock.timers.tick(6 * HOUR - 21 * 60_000); assert.equal((await profile()).status, 200, 'still in the last minute');
  t.mock.timers.tick(61_000); assert.equal((await profile()).status, 401); assert.equal(jar.size, 0);
});

// EC-36 (edge cases 2027-01-01): a photo that took a minute to arrive came with
// the cookies from before a renewal. Renewing with them again counts as theft:
// the doctor was signed out and every Admin got an alarm.
test('an upload that outlives a renewal neither renews again nor touches the cookies', async t => {
  t.mock.timers.enable({ apis: ['Date', 'setTimeout'], now: Date.now() });
  const calls = await signIn('upload');
  const renewals = () => calls.filter(c => c.path === 'auth/refresh').map(c => c.body.refresh_token);
  t.mock.timers.tick(14 * 60_000);
  const upload = await request('/api/proxy/doctor/profile/photo', 'POST', { photo: 'x' }); const before = new Map(jar);
  t.mock.timers.tick(60_000);
  assert.equal((await profile()).status, 200);
  const after = new Map(jar); assert.deepEqual(renewals(), ['upload-1']);
  t.mock.timers.tick(4 * 60_000 - 1000);
  jar.clear(); for (const [name, cookie] of before) jar.set(name, cookie);
  assert.equal((await handleProxy(upload, ['doctor', 'profile', 'photo'])).status, 200);
  assert.equal(calls.at(-1)!.bearer, 'Bearer access-2', 'sent with the renewed token');
  assert.deepEqual(renewals(), ['upload-1'], 'the used token is not presented again');
  assert.deepEqual(new Map(jar), before, 'the answer sets no cookies: the browser has newer ones');
  jar.clear(); for (const [name, cookie] of after) jar.set(name, cookie);
  t.mock.timers.tick(12 * 60_000);
  assert.equal((await profile()).status, 200);
  assert.deepEqual(renewals(), ['upload-1', 'upload-2'], "the next one goes on from the browser's own cookies");
});

test('opening the website after the browser was closed signs the doctor out, on the server too', async t => {
  t.mock.timers.enable({ apis: ['Date'], now: Date.now() });
  const calls = await signIn();
  assert.equal((await profile({ opened: true })).status, 200, 'a reload stays signed in');
  assert.equal((await auth('alive', { hidden: false })).status, 200);
  t.mock.timers.tick(46_000);
  assert.equal((await profile()).status, 200, 'a page that stays open through an outage keeps working');
  assert.equal((await profile({ opened: true })).status, 401);
  assert.deepEqual(calls.at(-1), { path: 'auth/logout', bearer: '', body: { refresh_token: calls.some(c => c.path === 'auth/refresh') ? 'refresh-2' : 'refresh-1' } });
  assert.equal(jar.size, 0);
});

test('signing out offline leaves nothing usable, and an old plain cookie is revoked', async () => {
  const calls = await signIn();
  await forgetSessionKey(); assert.equal((await profile()).status, 428);
  await keepSessionKey(await newSessionKey());
  jar.set('hd_doctor_refresh', { value: 'plain-old-token', options: {} });
  assert.equal((await profile()).status, 401);
  assert.deepEqual(calls.at(-1)!.body, { refresh_token: 'plain-old-token' }); assert.equal(jar.size, 0);
});

test('a prescription photo refused for its signature is signed again once, not lost', async () => {
  const { uploadPrescription } = await import('../src/lib/client.ts'); const proofs: string[] = []; let answers = [428, 200];
  class Upload {
    status = 0; responseText = ''; upload = {}; timeout = 0; onload?: () => void; proof = '';
    open() { this.proof = ''; } abort() {} setRequestHeader(name: string, value: string) { if (name === 'X-Session-Proof') this.proof = value; }
    getResponseHeader(name: string) { return name === 'Date' ? new Date(Date.now() + 600_000).toUTCString() : null; }
    send() { proofs.push(this.proof); this.status = answers.shift()!; this.responseText = JSON.stringify(this.status === 200 ? { data: { id: 'rx' } } : { error: { code: 'SESSION_PROOF_REQUIRED', message: 'x' } }); setTimeout(() => this.onload?.()); }
  }
  g.XMLHttpRequest = Upload;
  await keepSessionKey(await newSessionKey());
  // Signing again reads the newest key from the browser's store.
  const key = await newSessionKey(); const request = { result: key };
  g.indexedDB = { open() { const o: Record<string, unknown> = { result: { close() {}, transaction() { const t: Record<string, unknown> = { objectStore: () => ({ get: () => request }) }; setTimeout(() => (t.oncomplete as () => void)()); return t; } } }; setTimeout(() => (o.onsuccess as () => void)()); return o; } };
  try {
    assert.deepEqual(await uploadPrescription('a', {}, 'k', () => {}), { id: 'rx' });
    assert.ok(Number(proofs[1].split('.')[1]) - Number(proofs[0].split('.')[1]) > 590_000, 'with the time of the server');
    answers = [428, 428]; await assert.rejects(uploadPrescription('a', {}, 'k', () => {}), { status: 428 }); assert.equal(proofs.length, 4, 'never a loop');
  } finally { delete g.indexedDB; delete g.XMLHttpRequest; }
});

test('an open call says that it is still there, and losing that is no error', async () => {
  const { stillInCall } = await import('../src/lib/client.ts'); const sent: unknown[] = [];
  g.fetch = async (url: string, init: RequestInit = {}) => {
    sent.push([url, init.body]);
    if (sent.length > 1) throw new TypeError('offline');
    return Response.json({ success: true, data: { accepted: 0 } });
  };
  await keepSessionKey(await newSessionKey());
  assert.deepEqual(await stillInCall('a1'), { accepted: 0 });
  assert.equal(await stillInCall('a1'), undefined);
  assert.deepEqual(sent[0], ['/api/proxy/consultations/a1/telemetry/events', '{"events":[]}']);
});

test('Restore session asks whether a page was still open, like opening the website', () => {
  const app = readFileSync(new URL('../src/components/DoctorApplication.tsx', import.meta.url), 'utf8');
  assert.match(app, /!profileRef\.current \? \{ headers: \{ 'X-Page-Opened': '1' \} \}/);
});

test('every request to a signed route is signed', () => {
  for (const file of ['lib/client.ts', 'components/Articles.tsx', 'components/DoctorApplication.tsx']) {
    assert.doesNotMatch(readFileSync(new URL(`../src/${file}`, import.meta.url), 'utf8'), /[^a-zA-Z]fetch\(/, file);
  }
});
