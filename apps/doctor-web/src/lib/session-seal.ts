// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

// Server only, and the same file in Admin Web and Doctor Web
// (docs/AUTH_SECURITY.md 2.2). A session cookie copied out of a browser is
// useless elsewhere, for two reasons:
//  - the token inside is sealed, so it can never be sent to the API directly;
//  - the seal names one browser key, and every request has to be signed with
//    that key, which the browser never hands out (session-key.ts).
import { createCipheriv, createDecipheriv, createHash, createPublicKey, hkdfSync, randomBytes, verify } from 'node:crypto';

/** Nobody stays signed in longer than this, however active they are. */
export const SESSION_LIMIT_MS = 6 * 60 * 60 * 1000;
export const PROOF_HEADER = 'x-session-proof';
/** The same proof in the address, for a file the browser opens in its own tab. */
export const PROOF_QUERY = 'session_proof';
/** Asks the browser to sign again: its clock was off, or another tab signed in. */
export const PROOF_REFUSED = 428;
const READ_WINDOW_MS = 60_000;
/** A write is signed before it is sent and checked once all of it has arrived:
 * a photo on a slow connection takes minutes. It still counts only once. */
const WRITE_WINDOW_MS = 5 * 60_000;
/** How far a browser's clock may run ahead. */
const AHEAD_MS = 60_000;

export type SealedToken = { token: string; until: number; ends: number };
export type Proof = { ok: true; key: string } | { ok: false; retry: boolean };

const memory = globalThis as typeof globalThis & { sessionSealKey?: Buffer; sessionProofsSeen?: Map<string, number> };

function sealKey(): Buffer {
  const secret = process.env.WEB_PROXY_SECRET ?? '';
  if (secret.length >= 32) return Buffer.from(hkdfSync('sha256', secret, '', 'afyamkononi-session-cookie-v1', 32));
  // The public deployment refuses every request without that secret
  // (exposure.ts). A local one gets a key that lasts until it restarts.
  if (!['development', 'test'].includes(process.env.ENVIRONMENT ?? '')) throw new Error('WEB_PROXY_SECRET is required.');
  return memory.sessionSealKey ??= randomBytes(32);
}

/** `s1.<browser key>.<sealed>`. The cookie's name is part of the seal, so one
 * cookie can never stand in for another. */
export function sealToken(name: string, browserKey: string, value: SealedToken): string {
  const iv = randomBytes(12);
  const cipher = createCipheriv('aes-256-gcm', sealKey(), iv);
  cipher.setAAD(Buffer.from(`${name}\n${browserKey}`));
  const sealed = Buffer.concat([cipher.update(JSON.stringify(value), 'utf8'), cipher.final()]);
  return `s1.${browserKey}.${Buffer.concat([iv, cipher.getAuthTag(), sealed]).toString('base64url')}`;
}

/** Null when the cookie was not made here, was changed, or its time is over.
 * Says nothing about who sent it: that is `readProof`. */
export function openToken(name: string, cookie: string | undefined, now = Date.now()): (SealedToken & { key: string }) | null {
  const [version, key, body, extra] = (cookie ?? '').split('.');
  if (version !== 's1' || !key || !body || extra !== undefined) return null;
  try {
    const raw = Buffer.from(body, 'base64url');
    const decipher = createDecipheriv('aes-256-gcm', sealKey(), raw.subarray(0, 12), { authTagLength: 16 });
    decipher.setAAD(Buffer.from(`${name}\n${key}`));
    decipher.setAuthTag(raw.subarray(12, 28));
    const value = JSON.parse(Buffer.concat([decipher.update(raw.subarray(28)), decipher.final()]).toString('utf8')) as SealedToken;
    return value.until > now && value.ends > now ? { ...value, key } : null;
  } catch { return null; }
}

/** The address as it is signed. Next rewrites a query before a route sees it
 * (`%20` becomes `+`, repeated names move together), so both sides sign one
 * spelling of it. */
export function signedTarget(path: string, query: URLSearchParams): string {
  const same = new URLSearchParams(query);
  same.sort();
  return same.size ? `${path}?${same}` : path;
}
/** What the browser signs. session-key.ts builds the same text. */
export function proofText(method: string, target: string, time: number, nonce: string): string {
  return ['afyamkononi-session-v1', method.toUpperCase(), target, time, nonce].join('\n');
}

function firstUse(id: string, now: number): boolean {
  const seen = memory.sessionProofsSeen ??= new Map();
  for (const [key, until] of seen) { if (until > now) break; seen.delete(key); }
  if (seen.has(id)) return false;
  seen.set(id, now + AHEAD_MS + WRITE_WINDOW_MS);
  return true;
}

/** Checks that this request was signed, just now and only once, and says by
 * which browser key. */
export function readProof(req: { method: string; url: string; headers: Headers }, now = Date.now()): Proof {
  const url = new URL(req.url);
  const query = url.searchParams;
  let proof = req.headers.get(PROOF_HEADER);
  if (!proof && req.method === 'GET') { proof = query.get(PROOF_QUERY); query.delete(PROOF_QUERY); }
  const [point, time, nonce, signature, extra] = (proof ?? '').split('.');
  if (!point || !/^\d{13}$/.test(time ?? '') || !/^[\w-]{22}$/.test(nonce ?? '') || !signature || extra !== undefined) return { ok: false, retry: true };
  const age = now - Number(time);
  if (age < -AHEAD_MS || age > (req.method === 'GET' ? READ_WINDOW_MS : WRITE_WINDOW_MS)) return { ok: false, retry: true };
  try {
    const raw = Buffer.from(point, 'base64url');
    if (raw.length !== 65 || raw[0] !== 4) return { ok: false, retry: true };
    const key = createPublicKey({ format: 'jwk', key: { kty: 'EC', crv: 'P-256', x: raw.subarray(1, 33).toString('base64url'), y: raw.subarray(33).toString('base64url') } });
    const signed = Buffer.from(proofText(req.method, signedTarget(url.pathname, query), Number(time), nonce));
    if (!verify('sha256', signed, { key, dsaEncoding: 'ieee-p1363' }, Buffer.from(signature, 'base64url'))) return { ok: false, retry: true };
    const id = createHash('sha256').update(raw).digest('base64url');
    // A second delivery of a write is refused for good: the first one counted.
    return firstUse(`${id}.${nonce}`, now) ? { ok: true, key: id } : { ok: false, retry: req.method === 'GET' };
  } catch { return { ok: false, retry: true }; }
}
