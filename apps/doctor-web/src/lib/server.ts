// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import { refreshOutcome } from './refresh-outcome';
import { openPageUntil, pageIsOpen } from './open-page';
import { PROOF_REFUSED, SESSION_LIMIT_MS, openToken, readProof, sealToken } from './session-seal';
import { openWaitingCode, sealAfterRefusal, sealWaitingCode, type WaitingCode } from './waiting-code';
import { cookies, headers } from 'next/headers';
import { exposureHeaders, developmentOtpAllowed } from './exposure';
import { NextRequest, NextResponse } from 'next/server';
import { safeBackendPath, allowedProxyQuery } from './contracts';
import { safeIncident, sanitizedStack } from './client-incidents';
import { isRtcTokenMint, sanitize, sanitizeRtcTokenResponse } from './sanitize';
import { verifyChallenge, readAuthBody, AuthBodyError } from './turnstile';
import { validateAcceptedDocumentsShape } from './legalConsent';
import packageInfo from '../../package.json';
import { readFileSync } from 'node:fs';

function webBuildNumber() {
  if (process.env.DOCTOR_WEB_BUILD_NUMBER) return process.env.DOCTOR_WEB_BUILD_NUMBER;
  try { return readFileSync('.next/BUILD_ID','utf8').trim(); }
  catch { return 'development'; }
}

const ACCESS = 'hd_doctor_access';
const REFRESH = 'hd_doctor_refresh';
const CHALLENGE = 'hd_doctor_challenge';
const SCOPE = 'hd_doctor_scope';
/** Says that a page is open right now; holds no secret (open-page.ts). */
const OPEN = 'hd_doctor_open';
/** Password reset authorization (2026-11-14): server-held, never sent to the browser. */
const RESET = 'hd_doctor_reset';
/** Waiting for an emailed code, after a refresh or a closed tab (waiting-code.ts). */
const WAITING = 'hd_doctor_waiting';
// No expiry: the browser drops them when it closes. The time limits are sealed
// inside, where nobody can stretch them (session-seal.ts, docs/AUTH_SECURITY.md 2.2).
const cookieOptions = { httpOnly: true, secure: process.env.NODE_ENV === 'production', sameSite: 'strict' as const, path: '/api' };
type Renewed = { access_token: string; refresh_token: string };
type Renewal = { answer: Promise<Renewed | null>; late: boolean };
const rotations = new Map<string, Renewal>();
// A write carries the cookies of the moment it was signed, and a photo on a
// slow connection may arrive minutes later (session-seal.ts WRITE_WINDOW_MS and
// AHEAD_MS: 6 minutes, and here half a one to spare). Renewing with its old
// cookie was taken for theft: the doctor was signed out and every Admin alarmed
// (edge cases 2027-01-01, EC-36). Well within the 15 minutes of an access token.
const RENEWED_KEPT_MS = 6.5 * 60_000;
const revoked = new Map<string, number>();
class PayloadLimit extends Error {}
async function readBody(req: NextRequest, maximum: number) {
  if (Number(req.headers.get('content-length')) > maximum) throw new PayloadLimit();
  const reader = req.body?.getReader();
  if (!reader) return '';
  const chunks: Uint8Array[] = [];let length = 0;
  while (true) {
    const { done, value } = await reader.read();
    if (done) break;
    length += value.byteLength;
    if (length > maximum) { await reader.cancel(); throw new PayloadLimit(); }
    chunks.push(value);
  }
  return Buffer.concat(chunks).toString('utf8');
}
function isRevoked(scope: string) {
  for (const [key, until] of revoked) if (until < Date.now()) revoked.delete(key);
  return revoked.has(scope);
}
export async function clearSession() { for (const name of [ACCESS, REFRESH, CHALLENGE, WAITING, SCOPE, OPEN]) (await cookies()).delete({ name, path: '/api' }); }
/** Seals one value for the browser key that signed the request. */
async function setSealed(name: string, key: string, token: string, until: number, ends = until) {
  (await cookies()).set(name, sealToken(name, key, { token, until, ends }), cookieOptions);
}
// Only one of the two steps can be open: waiting for a code, or the new password after it.
async function keepWaiting(waiting: WaitingCode) { await dropWaiting(); (await cookies()).set(WAITING, sealWaitingCode(WAITING, waiting), cookieOptions); }
/** The server refused a code: the step stays only while that code still works. */
async function codeRefused(status: number) {
  const left = sealAfterRefusal(WAITING, (await cookies()).get(WAITING)?.value, status);
  if (left) (await cookies()).set(WAITING, left, cookieOptions); else await dropWaiting();
}
async function dropWaiting() { for (const name of [WAITING, RESET]) (await cookies()).delete({ name, path: '/api' }); }
async function sealed(name: string) { return openToken(name, (await cookies()).get(name)?.value); }
async function setTokens(key: string, data: { access_token: string; refresh_token: string }, ends: number) {
  // Just under the 15 minutes of an access token, so it is renewed before it is refused.
  await setSealed(ACCESS, key, data.access_token, Date.now() + 885_000, ends);
  await setSealed(REFRESH, key, data.refresh_token, ends);
}
async function markPageOpen(hidden: boolean) { (await cookies()).set(OPEN, openPageUntil(hidden), cookieOptions); }
/** What revoking needs: the refresh token, also from a cookie of before 2026-12-27. */
async function refreshToRevoke() {
  const cookie = (await cookies()).get(REFRESH)?.value;
  return cookie && !cookie.startsWith('s1.') ? cookie : (await sealed(REFRESH))?.token;
}
function backend() {
  const configured = process.env.BACKEND_URL;
  if (!configured) throw new Error('BACKEND_CONFIGURATION_REQUIRED');
  const url = new URL(configured);
  if (!['http:', 'https:'].includes(url.protocol) || url.username || url.password || url.search || url.hash) throw new Error('BACKEND_CONFIGURATION_REQUIRED');
  return url.origin;
}
export function sameOrigin(req: NextRequest) {
  const origin = req.headers.get('origin');
  const site = req.headers.get('sec-fetch-site');
  const expected = process.env.DOCTOR_WEB_ORIGIN;
  return !!expected && origin === expected && (!site || site === 'same-origin' || site === 'none');
}
function failure(status: number, code: string, message: string, requestId?: string, more: Record<string, string> = {}) {
  return NextResponse.json({ success: false, error: { code, message }, meta: { request_id: requestId ?? crypto.randomUUID() } }, { status, headers: { 'Cache-Control': 'private, no-store', ...more } });
}
async function forwardingHeaders() {
  return exposureHeaders(new Headers(await headers()), { environment: process.env.ENVIRONMENT,
    origin: process.env.DOCTOR_WEB_ORIGIN, proxySecret: process.env.WEB_PROXY_SECRET, devOtp: process.env.DEV_AUTH_OTP_ENABLED });
}
async function upstream(path: string, method = 'GET', body?: string, token?: string, key?: string) {
  return fetch(`${backend()}/api/v1/${path}`, { method, body, cache: 'no-store', redirect: 'error', signal: AbortSignal.timeout((path.endsWith('prescription') || path.endsWith('attachments')) ? 60000 : 15000), headers: { ...(await forwardingHeaders()), 'Content-Type': 'application/json', 'X-Request-Id':(await headers()).get('X-Request-Id')||crypto.randomUUID(),'X-Client-Type':'DOCTOR_WEB','X-Client-Build':packageInfo.version, ...(token ? { Authorization: `Bearer ${token}` } : {}), ...(key ? { 'Idempotency-Key': key } : {}) } });
}
/// GET-only, unauthenticated by design: a prospective Doctor reads the
/// current legal documents before any session exists at all (the same
/// backend endpoint, GET /api/v1/legal/documents, that the backend's own
/// doctor_register handler already treats as the pre-session source of
/// truth for required document type/version pairs). No user input is
/// accepted here, so there is nothing to validate or forward -- this is a
/// pure passthrough of the backend's public registry response.
export async function handleLegalDocuments() {
  try {
    return responseFor(await upstream('legal/documents', 'GET'));
  } catch {
    return failure(503, 'BACKEND_UNAVAILABLE', 'Unable to reach the service. Please retry.');
  }
}
export async function handleDiagnostics(req: NextRequest) {
  if (!sameOrigin(req)) return failure(403, 'CSRF_REJECTED', 'Request origin is not permitted.');
  try {
    // No refresh/login/session mutation from best-effort error delivery.
    const jar = await cookies();
    const scope = jar.get(SCOPE)?.value;
    const session = await sealed(ACCESS);
    if (!scope || isRevoked(scope) || !session) return failure(401, 'SESSION_EXPIRED', 'Doctor session required.');
    const key = browserKeyOf(req);
    if (typeof key !== 'string') return key;
    if (key !== session.key) return failure(PROOF_REFUSED, 'SESSION_PROOF_REQUIRED', 'This browser has to confirm the request.');
    const data = JSON.parse(await readBody(req, 16384));
    const allowed = ['client','error_type','message','stack_trace','screen','operation','platform','occurred_at','backend_reference','route'];
    if (!data || typeof data !== 'object' || Array.isArray(data) || Object.keys(data).some(k=>!allowed.includes(k))) return failure(422,'VALIDATION_FAILED','Unsupported incident fields.');
    if (['error_type','message','stack_trace','screen','operation','occurred_at'].some(k=>typeof data[k]!=='string') || data.message.length>2000 || data.stack_trace.length>6000 || data.error_type.length>64 || data.screen.length>32 || data.operation.length>40) return failure(422,'VALIDATION_FAILED','Incident exceeds field limits.');
    const safe = safeIncident(undefined,{screen:data.screen,operation:data.operation,backendReference:data.backend_reference,route:data.route},data.error_type);
    const payload = {...safe, stack_trace:sanitizedStack(data.stack_trace),
      app_version:packageInfo.version, build_number:webBuildNumber()};
    const res = await fetch(`${backend()}/api/v1/client-errors`, {method:'POST',cache:'no-store',redirect:'error',
      signal:AbortSignal.timeout(2500),headers:{...(await forwardingHeaders()),'Content-Type':'application/json',Authorization:`Bearer ${session.token}`},body:JSON.stringify(payload)});
    if (isRevoked(scope)) return failure(401,'SESSION_EXPIRED','Doctor session required.');
    return responseFor(res);
  } catch (error) {
    if (error instanceof PayloadLimit) return failure(413,'PAYLOAD_TOO_LARGE','Incident is too large.');
    if (error instanceof SyntaxError) return failure(422,'VALIDATION_FAILED','A valid incident is required.');
    // Never recurse or log arbitrary error data from this endpoint.
    return failure(503,'INCIDENT_UNAVAILABLE','Incident delivery unavailable.');
  }
}
async function responseFor(res: Response, rtcMint = false) {
  const raw = await res.text();
  let data;
  try { data = JSON.parse(raw); } catch {
    const status = res.ok ? 502 : res.status;
    const requestId = crypto.randomUUID();
    // Server-side diagnostic only: status, content-type and body length
    // correlate this with backend/proxy logs without ever recording the raw
    // body (which, for a non-JSON upstream rejection, can itself be an
    // unredacted stack trace or field-level detail) or any request content
    // (password, OTP, cookie, token, PII never touch this log line).
    console.error('[doctor-web] non-JSON upstream response', {
      requestId, status,
      contentType: res.headers.get('content-type'),
      bodyLength: raw.length,
    });
    const message = status === 409
      ? 'This operation conflicts with an existing submission. Refresh and retry.'
      : status >= 500
        ? 'The service is temporarily unavailable. Please try again shortly.'
        : `Your request could not be processed. Please check the form and try again, or contact support with reference ${requestId} if this continues.`;
    return failure(status, `HTTP_${res.status}`, message, requestId);
  }
  if (!res.ok) {
    const status = res.status;
    // How long a refused request has to wait, for the page to count down.
    const wait = status === 429 ? res.headers.get('Retry-After') : null;
    return failure(status, data.error?.code ?? `HTTP_${status}`, status >= 500 ? (status === 503 ? (String(data.error?.message).includes('STORAGE_UNAVAILABLE') ? 'STORAGE_UNAVAILABLE' : 'Service temporarily unavailable. Please retry.') : 'Unable to complete this request. Use the reference ID when contacting support.') : data.error?.message ?? 'Request could not be completed.', data.meta?.request_id, wait ? { 'Retry-After': wait } : {});
  }
  const readUpTo = res.headers.get('X-Chat-Read-Up-To');
  return NextResponse.json(rtcMint ? sanitizeRtcTokenResponse(data) : sanitize(data), { status: res.status, headers: { 'Cache-Control': 'private, no-store', 'X-Request-Id':res.headers.get('X-Request-Id')||'', ...(readUpTo ? { 'X-Chat-Read-Up-To': readUpTo } : {}) } });
}
/** The browser key that signed this request, or the answer that refuses it. */
function browserKeyOf(req: NextRequest): string | NextResponse {
  const proof = readProof(req);
  if (proof.ok) return proof.key;
  return proof.retry ? failure(PROOF_REFUSED, 'SESSION_PROOF_REQUIRED', 'This browser has to confirm the request.')
    : failure(409, 'SESSION_PROOF_USED', 'This request was already received. Refresh to see its result.');
}
/** The signed-in session, or the answer that refuses the request: a session
 * cookie only counts together with the browser key it was sealed for. */
async function currentSession(req: NextRequest): Promise<{ key: string; scope: string; ends: number } | NextResponse> {
  const scope = (await cookies()).get(SCOPE)?.value;
  if (!scope || isRevoked(scope)) return failure(401, 'SESSION_EXPIRED', 'Please sign in again.');
  const refresh = await sealed(REFRESH);
  // Over its 6 hours, not made here, or from before this rule. Or no page was
  // open any more when this one was loaded: the browser was closed or the
  // computer was off, and the browser brought its last session back.
  if (!refresh || (req.headers.get('X-Page-Opened') === '1' && !pageIsOpen((await cookies()).get(OPEN)?.value))) {
    await endSession();
    return failure(401, 'SESSION_EXPIRED', 'Please sign in again.');
  }
  const key = browserKeyOf(req);
  if (typeof key !== 'string') return key;
  if (key !== refresh.key) return failure(PROOF_REFUSED, 'SESSION_PROOF_REQUIRED', 'This browser has to confirm the request.');
  return { key, scope, ends: refresh.ends };
}
async function access(req: NextRequest): Promise<{ token: string; scope: string } | NextResponse> {
  const session = await currentSession(req);
  if (session instanceof NextResponse) return session;
  const current = await sealed(ACCESS);
  if (current?.key === session.key) return { token: current.token, scope: session.scope };
  const refreshed = await rotate(session.scope);
  return refreshed ? { token: refreshed.access_token, scope: session.scope } : failure(401, 'SESSION_EXPIRED', 'Please sign in again.');
}
/** Ends the session here and on the server. Needs no signature: it only takes
 * access away. False when the server could not confirm it. */
async function endSession(): Promise<boolean> {
  const refresh = await refreshToRevoke();
  await invalidateCurrentScope();
  await clearSession();
  if (!refresh) return true;
  try { return (await upstream('auth/logout', 'POST', JSON.stringify({ refresh_token: refresh }))).ok; }
  catch { return false; }
}
async function rotate(scope: string) {
  const session = await sealed(REFRESH);
  if (!session || isRevoked(scope)) return null;
  const refresh = session.token;
  let renewal = rotations.get(refresh);
  if (!renewal) {
    const answer = (async (): Promise<Renewed | null> => {
      const res = await upstream('auth/refresh', 'POST', JSON.stringify({ refresh_token: refresh }));
      const outcome = refreshOutcome(res.status);
      // Thrown, not "signed out": the callers answer 503 and the cookies stay.
      if (outcome === 'unavailable') throw new Error('Session refresh is unavailable.');
      if (outcome === 'ended') return null;
      const data = (await res.json()).data;
      return { access_token: data.access_token as string, refresh_token: data.refresh_token as string };
    })();
    const entry: Renewal = { answer, late: false };
    renewal = entry;
    rotations.set(refresh, entry);
    // Requests sent together with the old cookie share one answer.
    answer.then(data => {
      setTimeout(() => { entry.late = true; }, 5000).unref();
      setTimeout(() => rotations.delete(refresh), data ? RENEWED_KEPT_MS : 5000).unref();
      // Only an answer is shared; after a failure the next request asks again.
    }, () => rotations.delete(refresh));
  }
  const data = await renewal.answer;
  if (!data || isRevoked(scope)) { await clearSession(); return null; }
  // Late: the browser has had the new cookies for a while.
  if (!renewal.late) await setTokens(session.key, data, session.ends);
  return data;
}
async function invalidateCurrentScope() {
  const scope = (await cookies()).get(SCOPE)?.value;
  if (scope) revoked.set(scope, Date.now() + SESSION_LIMIT_MS);
}
export async function handleAuth(req: NextRequest, action: string) {
  if (!sameOrigin(req)) return failure(403, 'CSRF_REJECTED', 'Request origin is not permitted.');
  try {
    if (action === 'logout') {
      if (!await endSession()) return failure(503, 'LOGOUT_REVOCATION_UNCONFIRMED', 'Signed out locally. Server revocation could not be confirmed.');
      return NextResponse.json({ success: true, data: { logged_out: true } });
    }
    // An open page says so every few seconds, and hears when the session ends.
    if (action === 'alive') {
      const session = await currentSession(req);
      if (session instanceof NextResponse) return session;
      const beat = JSON.parse(await readBody(req, 100));
      await markPageOpen(beat?.hidden === true);
      return NextResponse.json({ success: true, data: { ends_at: session.ends, now: Date.now() } }, { headers: { 'Cache-Control': 'private, no-store' } });
    }
    // A page that was refreshed or opened again asks which code it waits for, or
    // whether the new password is still to be chosen.
    if (action === 'waiting') {
      const asked = JSON.parse(await readBody(req, 100));
      if (asked?.forget === true) { await dropWaiting(); return NextResponse.json({ success: true, data: null }, { headers: { 'Cache-Control': 'private, no-store' } }); }
      const reset = await sealed(RESET);
      const waiting = reset ? { kind: 'new-password', email: '', ends: reset.ends } : openWaitingCode(WAITING, (await cookies()).get(WAITING)?.value);
      return NextResponse.json({ success: true, data: waiting && { kind: waiting.kind, email: waiting.email, ends: waiting.ends } }, { headers: { 'Cache-Control': 'private, no-store' } });
    }
    // Signing in and choosing a new password only work with the browser that
    // started them. Checked first: the browser may have to sign again, and the
    // bot challenge and the emailed code can be used only once.
    const key = ['login', 'verify', 'reset-verify', 'reset-complete'].includes(action) ? browserKeyOf(req) : '';
    if (typeof key !== 'string') return key;
    const body = await readAuthBody(req);
    if (!body || typeof body !== 'object' || Array.isArray(body)) return failure(422, 'VALIDATION_FAILED', 'A valid form is required.');
    if (action === 'login' || action === 'register') {
      if (typeof body.email !== 'string' || !body.email || body.email.length > 254 ||
          typeof body.password !== 'string' || !body.password || body.password.length > 128) {
        return failure(422, 'VALIDATION_FAILED', 'A valid email and password are required.');
      }
      const challenge = await verifyChallenge(body.turnstile_token, `doctor_${action}`, {
        environment: process.env.ENVIRONMENT, origin: process.env.DOCTOR_WEB_ORIGIN,
        secret: process.env.TURNSTILE_SECRET_KEY,
      });
      if (!challenge.ok) {
        const response = failure(challenge.status, 'SIGN_IN_UNAVAILABLE', "We couldn't complete sign-in. Please try again.");
        if (challenge.status === 503) response.headers.set('Retry-After', '5');
        return response;
      }
      delete body.turnstile_token;
    }
    // Forgot password (Doctor Web redesign, 2026-11-14). Same backend flow as the apps:
    // email code -> verify -> new password. The backend answers identically whether or not
    // the email has an account. The reset authorization stays in an HttpOnly cookie.
    if (action === 'reset-request') {
      const email = typeof body.email === 'string' ? body.email.trim().toLowerCase() : '';
      if (!/^[A-Za-z0-9._%+-]{1,64}@[A-Za-z0-9.-]{3,253}$/.test(email)) return failure(422, 'VALIDATION_FAILED', 'Enter a valid email address.');
      const challenge = await verifyChallenge(body.turnstile_token, 'doctor_password_reset', {
        environment: process.env.ENVIRONMENT, origin: process.env.DOCTOR_WEB_ORIGIN, secret: process.env.TURNSTILE_SECRET_KEY,
      });
      if (!challenge.ok) return failure(challenge.status, 'RESET_UNAVAILABLE', "We couldn't verify this browser. Please try again.");
      const res = await upstream('auth/password-reset/request', 'POST', JSON.stringify({ email }));
      if (!res.ok) return responseFor(res);
      const data = (await res.json()).data;
      await keepWaiting({ kind: 'reset', email });
      return NextResponse.json({ success: true, data: { message: data?.message, development_otp: developmentOtpAllowed({ environment: process.env.ENVIRONMENT, devOtp: process.env.DEV_AUTH_OTP_ENABLED }) ? data?.debug_otp_code ?? null : null } });
    }
    if (action === 'reset-verify') {
      const email = typeof body.email === 'string' ? body.email.trim().toLowerCase() : '';
      if (!email || typeof body.otp_code !== 'string' || !/^[0-9]{6}$/.test(body.otp_code)) return failure(422, 'VALIDATION_FAILED', 'Enter the 6-digit code.');
      const res = await upstream('auth/password-reset/verify-otp', 'POST', JSON.stringify({ email, otp_code: body.otp_code }));
      if (!res.ok) { await codeRefused(res.status); return responseFor(res); }
      await dropWaiting();
      const data = (await res.json()).data;
      if (typeof data?.reset_authorization !== 'string') return failure(502, 'RESPONSE_INVALID', 'The service returned an unexpected response.');
      const maxAge = Math.min(900, Math.max(60, Number(data.expires_in) || 600));
      await setSealed(RESET, key, data.reset_authorization, Date.now() + maxAge * 1000);
      return NextResponse.json({ success: true, data: { verified: true } });
    }
    if (action === 'reset-complete') {
      const reset = await sealed(RESET);
      if (!reset) return failure(401, 'RESET_EXPIRED', 'Your reset session expired. Request a new code.');
      if (key !== reset.key) return failure(PROOF_REFUSED, 'SESSION_PROOF_REQUIRED', 'This browser has to confirm the request.');
      if (typeof body.new_password !== 'string' || body.new_password.length < 8 || body.new_password.length > 128) return failure(422, 'VALIDATION_FAILED', 'Use a password of 8 to 128 characters.');
      const res = await upstream('auth/password-reset/complete', 'POST', JSON.stringify({ reset_authorization: reset.token, new_password: body.new_password }));
      // Used, or no longer accepted: either way this step is over.
      if (res.ok || res.status === 401) await dropWaiting();
      return responseFor(res);
    }
    if (action === 'register') {
      const allowed = ['full_name','license_number','phone_number','email','date_of_birth','password','primary_specialty','experience_years','current_hospital','qualifications','residential_address','accepted_documents'];
      if (Object.keys(body).some(key => !allowed.includes(key))) return failure(422, 'VALIDATION_FAILED', 'Registration contains unsupported fields.');
      if (body.date_of_birth !== undefined && (typeof body.date_of_birth !== 'string' || !/^\d{4}-\d{2}-\d{2}$/.test(body.date_of_birth))) return failure(422, 'VALIDATION_FAILED', 'Enter a valid date of birth.');
      if (!validateAcceptedDocumentsShape(body.accepted_documents)) {
        return failure(422, 'VALIDATION_FAILED', 'Every current required legal document must be accepted.');
      }
      return responseFor(await upstream('auth/doctor/register', 'POST', JSON.stringify(body)));
    }
    if (action === 'login') {
      // Revoke the previous account before starting a new interactive identity boundary.
      if (!await endSession()) return failure(503, 'LOGOUT_REVOCATION_UNCONFIRMED', 'Signed out locally. Previous session revocation could not be confirmed.');
      const res = await upstream('auth/doctor/login', 'POST', JSON.stringify({ email: String(body.email ?? '').trim().toLowerCase(), password: body.password }));
      if (!res.ok) return responseFor(res);
      const data = (await res.json()).data;
      await setSealed(CHALLENGE, key, data.session_token, Date.now() + 300_000);
      await keepWaiting({ kind: 'sign-in', email: '' });
      // MFA always visible; never silently bypass it. Development code is transient and labelled.
      return NextResponse.json({ success: true, data: { requires_otp: true, development_otp: developmentOtpAllowed({ environment: process.env.ENVIRONMENT, devOtp: process.env.DEV_AUTH_OTP_ENABLED }) ? data.debug_otp_code ?? null : null } });
    }
    if (action === 'verify') {
      const challenge = await sealed(CHALLENGE);
      if (!challenge) return failure(401, 'MFA_EXPIRED', 'Sign in again to request a verification code.');
      if (key !== challenge.key) return failure(PROOF_REFUSED, 'SESSION_PROOF_REQUIRED', 'This browser has to confirm the request.');
      const res = await upstream('auth/doctor/verify-otp', 'POST', JSON.stringify({ session_token: challenge.token, otp_code: body.otp_code }));
      if (!res.ok) { await codeRefused(res.status); return responseFor(res); }
      await dropWaiting();
      const data = (await res.json()).data;
      await setTokens(key, data, Date.now() + SESSION_LIMIT_MS);
      await markPageOpen(true);
      (await cookies()).delete({ name: CHALLENGE, path: '/api' });
      const scope = crypto.randomUUID();
      (await cookies()).set(SCOPE, scope, cookieOptions);
      return NextResponse.json({ success: true, data: { signed_in: true, scope } });
    }
    return failure(404, 'NOT_FOUND', 'Action not found.');
  } catch (error) { if (error instanceof AuthBodyError) return failure(error.status, 'INVALID_FORM', 'A valid form is required.'); if (error instanceof PayloadLimit) return failure(413, 'PAYLOAD_TOO_LARGE', 'Form is too large.'); if (error instanceof SyntaxError) return failure(422, 'VALIDATION_FAILED', 'A valid form is required.'); return failure(503, 'BACKEND_UNAVAILABLE', 'Unable to reach the service. Please retry.'); }
}
export async function handleProxy(req: NextRequest, segments: string[]) {
  const path = segments.join('/');
  if (!safeBackendPath(path, req.method)) return failure(404, 'NOT_FOUND', 'Endpoint not available.');
  if (req.method !== 'GET' && !sameOrigin(req)) return failure(403, 'CSRF_REJECTED', 'Request origin is not permitted.');
  try {
    let session = await access(req);
    if (session instanceof NextResponse) return session;
    if (!allowedProxyQuery(path,req.nextUrl.searchParams)) return failure(422, 'VALIDATION_FAILED', 'Unsupported query field.');
    const query = req.nextUrl.search;
    const body = req.method === 'GET' || req.method === 'DELETE' ? undefined : await readBody(req, 10 * 1024 * 1024);
    if (body && Buffer.byteLength(body) > 10 * 1024 * 1024) return failure(413, 'PAYLOAD_TOO_LARGE', 'Prescription page is too large.');
    const browserKey = req.headers.get('Idempotency-Key') ?? undefined;
    if (browserKey && !/^[0-9a-f-]{36}$/i.test(browserKey)) return failure(422, 'VALIDATION_FAILED', 'Invalid request key.');
    const requestKey = browserKey ? `${session.scope}:${browserKey}` : undefined;
    let res = await upstream(path + query, req.method, body, session.token, requestKey);
    if (res.status === 401) {
      const data = await rotate(session.scope);
      if (!data) { await clearSession(); return failure(401, 'SESSION_EXPIRED', 'Please sign in again.'); }
      session = { token: data.access_token, scope: session.scope };
      res = await upstream(path + query, req.method, body, session.token, requestKey);
    }
    if (isRevoked(session.scope)) return failure(401, 'SESSION_EXPIRED', 'Please sign in again.');
    const response = await responseFor(res, isRtcTokenMint(path, req.method));
    response.headers.set('X-Doctor-Scope', session.scope);
    return response;
  } catch (error) { if (error instanceof PayloadLimit) return failure(413, 'PAYLOAD_TOO_LARGE', 'Prescription page is too large.'); return failure(503, 'BACKEND_UNAVAILABLE', 'Unable to reach the service. Please retry.'); }
}
export async function handleDocument(req: NextRequest, appointment: string, document: string) {
  if (!/^[0-9a-f-]{36}$/i.test(appointment) || !/^[0-9a-f-]{36}$/i.test(document)) return failure(404, 'NOT_FOUND', 'Document not found.');
  try {
    let session = await access(req);
    if (session instanceof NextResponse) return session;
    const current = req.nextUrl.searchParams.get('current_appointment_id') ?? appointment;
    if (!/^[0-9a-f-]{36}$/i.test(current)) return failure(422, 'VALIDATION_FAILED', 'Invalid appointment context.');
    let grant = await upstream(`appointments/${appointment}/documents/${document}?current_appointment_id=${current}`, 'GET', undefined, session.token);
    if (grant.status === 401) {
      const refreshed = await rotate(session.scope);
      if (!refreshed) { await clearSession(); return failure(401, 'SESSION_EXPIRED', 'Please sign in again.'); }
      session = { token: refreshed.access_token, scope: session.scope };
      grant = await upstream(`appointments/${appointment}/documents/${document}?current_appointment_id=${current}`, 'GET', undefined, session.token);
    }
    if (!grant.ok) return responseFor(grant);
    const path = (await grant.json()).data.download_url;
    if (!/^\/api\/v1\/documents\/download\?token=[a-f0-9]{64}$/.test(path)) return failure(502, 'DOCUMENT_UNAVAILABLE', 'Document access is unavailable.');
    const file = await fetch(backend() + path, { cache: 'no-store', redirect: 'error', signal: AbortSignal.timeout(15000), headers: await forwardingHeaders() });
    if (!file.ok) return responseFor(file);
    if (isRevoked(session.scope)) return failure(401, 'SESSION_EXPIRED', 'Please sign in again.');
    const mime = file.headers.get('content-type')?.split(';')[0] ?? '';
    if (!['image/png','image/jpeg','image/webp','application/pdf'].includes(mime)) return failure(422, 'DOCUMENT_TYPE_UNSUPPORTED', 'This file type cannot be displayed.');
    return new NextResponse(await file.arrayBuffer(), { headers: { 'Content-Type': mime, 'Cache-Control': 'private, no-store', 'X-Content-Type-Options': 'nosniff', 'Content-Disposition': 'attachment; filename="clinical-document"', 'X-Doctor-Scope': session.scope } });
  } catch { return failure(503, 'DOCUMENT_UNAVAILABLE', 'Document service is temporarily unavailable.'); }
}
/** Binary images the JSON proxy cannot carry (Doctor Web redesign 2026-11-14): the
 * Doctor's own profile photo and article covers. Mirrors handleDocument's session,
 * refresh and revocation checks; images are never cached. */
async function handleImage(req: NextRequest, path: string) {
  try {
    let session = await access(req);
    if (session instanceof NextResponse) return session;
    let res = await upstream(path, 'GET', undefined, session.token);
    if (res.status === 401) {
      const refreshed = await rotate(session.scope);
      if (!refreshed) { await clearSession(); return failure(401, 'SESSION_EXPIRED', 'Please sign in again.'); }
      session = { token: refreshed.access_token, scope: session.scope };
      res = await upstream(path, 'GET', undefined, session.token);
    }
    if (!res.ok) return responseFor(res);
    if (isRevoked(session.scope)) return failure(401, 'SESSION_EXPIRED', 'Please sign in again.');
    const mime = res.headers.get('content-type')?.split(';')[0] ?? '';
    if (!['image/png', 'image/jpeg', 'image/webp'].includes(mime)) return failure(422, 'IMAGE_TYPE_UNSUPPORTED', 'This image cannot be displayed.');
    return new NextResponse(await res.arrayBuffer(), { headers: { 'Content-Type': mime, 'Cache-Control': 'private, no-store', 'X-Content-Type-Options': 'nosniff', 'X-Doctor-Scope': session.scope } });
  } catch { return failure(503, 'IMAGE_UNAVAILABLE', 'Image service is temporarily unavailable.'); }
}
export async function handlePhoto(req: NextRequest) { return handleImage(req, 'doctor/profile/photo'); }
export async function handleArticleCover(req: NextRequest, id: string) {
  if (!/^[0-9a-f-]{36}$/i.test(id)) return failure(404, 'NOT_FOUND', 'Cover not found.');
  return handleImage(req, `articles/${id}/cover`);
}
