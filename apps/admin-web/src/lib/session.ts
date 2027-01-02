// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

// Server-only session helpers. Tokens live exclusively in HttpOnly cookies,
// sealed so that only the browser that signed in can use them
// (session-seal.ts, docs/AUTH_SECURITY.md 2.2); client-side JavaScript never
// sees them. This is the one place that defines the cookie attributes; every
// route handler that needs a token goes through here rather than reading
// `cookies()` directly.
import { cookies, headers } from 'next/headers';
import { exposureHeaders } from './exposure';
import { openPageUntil } from './open-page';
import { coordinatedRefresh } from './refresh';
import { openWaitingCode, sealAfterRefusal, sealWaitingCode, type WaitingCode } from './waiting-code';
import { PROOF_REFUSED, SESSION_LIMIT_MS, openToken, readProof, sealToken } from './session-seal';

const ACCESS_COOKIE = 'hd_admin_access';
const REFRESH_COOKIE = 'hd_admin_refresh';
export const SESSION_MARKER = 'hd_admin_session';
const WAITING_COOKIE = 'hd_admin_waiting';

// Just under the backend's access-token lifetime
// (crypto.rs::ACCESS_TOKEN_TTL_SECONDS), so it is renewed before it is refused.
const ACCESS_TOKEN_MS = (15 * 60 - 15) * 1000;

type SignedRequest = { method: string; url: string; headers: Headers };

// No expiry on any of them: the browser drops them when it closes. The time
// limits are sealed inside, where nobody can stretch them.
const cookieOptions = {
  httpOnly: true,
  secure: process.env.NODE_ENV === 'production',
  sameSite: 'strict' as const,
  path: '/api',
};

export async function keepWaitingCode(waiting: WaitingCode, browserKey?: string, lasts?: number) {
  (await cookies()).set(WAITING_COOKIE, sealWaitingCode(WAITING_COOKIE, waiting, browserKey, lasts), cookieOptions);
}
export async function waitingCode() {
  return openWaitingCode(WAITING_COOKIE, (await cookies()).get(WAITING_COOKIE)?.value);
}
/** The server refused a code: the step stays only while that code still works. */
export async function codeRefused(status: number) {
  const left = sealAfterRefusal(WAITING_COOKIE, (await cookies()).get(WAITING_COOKIE)?.value, status);
  if (left) (await cookies()).set(WAITING_COOKIE, left, cookieOptions);
  else await dropWaitingCode();
}
export async function dropWaitingCode() {
  (await cookies()).set(WAITING_COOKIE, '', { ...cookieOptions, expires: new Date(0), maxAge: 0 });
}

async function setSessionCookies(browserKey: string, accessToken: string, refreshToken: string, ends: number) {
  const store = await cookies();
  store.set(ACCESS_COOKIE, sealToken(ACCESS_COOKIE, browserKey, { token: accessToken, until: Date.now() + ACCESS_TOKEN_MS, ends }), cookieOptions);
  store.set(REFRESH_COOKIE, sealToken(REFRESH_COOKIE, browserKey, { token: refreshToken, until: ends, ends }), cookieOptions);
}

// Page middleware cannot see /api-scoped tokens. This cookie holds no
// credential and gates only the shell. `lax`, so that a link in an email still
// finds the Admin signed in.
async function markPageOpen(hidden: boolean) {
  (await cookies()).set(SESSION_MARKER, openPageUntil(hidden), { ...cookieOptions, path: '/', sameSite: 'lax' });
}

export async function startSession(browserKey: string, accessToken: string, refreshToken: string) {
  await setSessionCookies(browserKey, accessToken, refreshToken, Date.now() + SESSION_LIMIT_MS);
  await markPageOpen(true);
}

async function clearSessionCookies() {
  const store = await cookies();
  const expired = { ...cookieOptions, expires: new Date(0), maxAge: 0 };
  store.set(ACCESS_COOKIE, '', expired);
  store.set(REFRESH_COOKIE, '', expired);
  store.set(SESSION_MARKER, '', { ...expired, path: '/' });
}

/** Ends the session here and on the server. Needs no signature: it only takes
 * access away. False when the server could not confirm it. */
export async function endSession(): Promise<boolean> {
  const cookie = (await cookies()).get(REFRESH_COOKIE)?.value;
  await clearSessionCookies();
  if (!cookie) return true;
  // Cookies from before 2026-12-27 hold the plain token.
  const token = cookie.startsWith('s1.') ? openToken(REFRESH_COOKIE, cookie)?.token : cookie;
  if (!token) return true;
  try {
    const response = await fetch(`${backendUrl()}/api/v1/auth/logout`, {
      method: 'POST', headers: { ...(await backendHeaders()), 'Content-Type': 'application/json' },
      body: JSON.stringify({ refresh_token: token }), cache: 'no-store',
      redirect: 'error', signal: AbortSignal.timeout(15000),
    });
    return response.ok;
  } catch { return false; }
}

function sessionError(status:number,error:string,code?:string) {
  return Response.json({success:false,error,...(code?{code}:{})},{status,headers:{'Cache-Control':'private, no-store',...(code==='SESSION_REFRESH_IN_PROGRESS'?{'Retry-After':'1'}:{})}});
}

/** The browser key that signed this request, or the answer that refuses it. */
export function browserKeyOf(req: SignedRequest): string | Response {
  const proof = readProof(req);
  if (proof.ok) return proof.key;
  return proof.retry ? sessionError(PROOF_REFUSED, 'This browser has to confirm the request.', 'SESSION_PROOF_REQUIRED')
    : sessionError(409, 'This request was already received.', 'SESSION_PROOF_USED');
}

type Session = { key: string; access?: string; refresh: string; ends: number };
async function currentSession(req: SignedRequest): Promise<Session | Response> {
  const store = await cookies();
  const cookie = store.get(REFRESH_COOKIE)?.value;
  if (!cookie) { await clearSessionCookies(); return sessionError(401, 'Not authenticated.'); }
  const refresh = openToken(REFRESH_COOKIE, cookie);
  // Over its 6 hours, not made here, or from before this rule.
  if (!refresh) { await endSession(); return sessionError(401, 'Not authenticated.'); }
  const key = browserKeyOf(req);
  if (typeof key !== 'string') return key;
  // Another browser's cookie, or this browser's from before a newer sign-in.
  // The cookies stay: whoever they belong to is still signed in.
  if (key !== refresh.key) return sessionError(PROOF_REFUSED, 'This browser has to confirm the request.', 'SESSION_PROOF_REQUIRED');
  const access = openToken(ACCESS_COOKIE, store.get(ACCESS_COOKIE)?.value);
  return { key, access: access?.key === key ? access.token : undefined, refresh: refresh.token, ends: refresh.ends };
}

/** An open page says so every few seconds, and hears when the session ends. */
export async function keepPageOpen(req: SignedRequest, hidden: boolean): Promise<Response> {
  const session = await currentSession(req);
  if (session instanceof Response) return session;
  await markPageOpen(hidden);
  return Response.json({ success: true, data: { ends_at: session.ends, now: Date.now() } }, { headers: { 'Cache-Control': 'private, no-store' } });
}

// Shared by JSON, private cover and clinical-grant transports. Only the Rust
// backend decides whether access/refresh credentials represent an active session.
export async function withAdminSession(req: SignedRequest, ask:(access:string)=>Promise<Response>):Promise<Response> {
  let asking=false;
  const send=async(access:string)=>{asking=true;const answer=await ask(access);asking=false;return answer;};
  try {
    const session = await currentSession(req);
    if (session instanceof Response) return session;
    let response=session.access?await send(session.access):null;
    if(response&&response.status!==401)return response;
    const refresh=session.refresh;
    const result=await coordinatedRefresh(refresh,async()=>{
      const res=await fetch(`${backendUrl()}/api/v1/auth/refresh`,{method:'POST',headers:{...(await backendHeaders()),'Content-Type':'application/json'},body:JSON.stringify({refresh_token:refresh}),cache:'no-store',redirect:'error',signal:AbortSignal.timeout(15000)});
      if(res.status===401||res.status===403)return null;
      if(!res.ok)throw new Error('Refresh service unavailable.');
      const payload=await res.json();const tokens=payload?.data;
      if(payload?.success!==true||typeof tokens?.access_token!=='string'||!tokens.access_token||typeof tokens?.refresh_token!=='string'||!tokens.refresh_token)throw new Error('Invalid refresh response.');
      return {access_token:tokens.access_token,refresh_token:tokens.refresh_token};
    });
    if(result.outcome==='raced')return sessionError(503,'Session renewal is in progress. Retry this request.','SESSION_REFRESH_IN_PROGRESS');
    if(result.outcome==='failed'){await clearSessionCookies();return sessionError(401,'Not authenticated.');}
    if(!result.late)await setSessionCookies(session.key,result.tokens.access_token,result.tokens.refresh_token,session.ends);
    response=await send(result.tokens.access_token);
    // A late answer says nothing about the cookies that the browser has now.
    if(response.status===401&&!result.late)await clearSessionCookies();
    return response;
  } catch (error) {
    // The service did not answer the request itself: each route says so.
    if (asking) throw error;
    // A timeout/dependency failure is not proof of revocation. Return no data,
    // retain cookies for recovery, and avoid turning temporary loss into logout.
    return sessionError(502,'Session or backend service temporarily unavailable.');
  }
}

export function backendUrl(): string {
  const url = process.env.BACKEND_URL;
  if (!url) {
    throw new Error('BACKEND_URL is not set (see .env.local.example).');
  }
  return url;
}

export async function backendHeaders(): Promise<Record<string, string>> {
  const incoming = await headers();
  return exposureHeaders(new Headers(incoming), { environment: process.env.ENVIRONMENT,
    origin: process.env.ADMIN_WEB_ORIGIN, proxySecret: process.env.WEB_PROXY_SECRET,
    devOtp: process.env.DEV_AUTH_OTP_ENABLED });
}
