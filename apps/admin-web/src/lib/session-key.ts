// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

// Browser only, and the same file in Admin Web and Doctor Web
// (docs/AUTH_SECURITY.md 2.2). Signing in makes a key that the browser can use
// but never show, not even to this page. Every request is signed with it, so a
// session cookie copied to another computer opens nothing there.
const DATABASE = 'afyamkononi-session';
const STORE = 'keys';
const CURRENT = 'current';
const REFUSED = 428; // session-seal.ts PROOF_REFUSED
const encoder = new TextEncoder();

let current: Promise<CryptoKeyPair | null> | undefined;
let clockOffset = 0;
/** Tells the other tabs that this browser signed out. */
let otherTabs: BroadcastChannel | null = null;
const openTabs = () => typeof BroadcastChannel === 'undefined' ? null : new BroadcastChannel(DATABASE);

function stored<T>(mode: IDBTransactionMode, run: (keys: IDBObjectStore) => IDBRequest<T>): Promise<T> {
  return new Promise((resolve, reject) => {
    const open = indexedDB.open(DATABASE, 1);
    open.onupgradeneeded = () => open.result.createObjectStore(STORE);
    open.onerror = () => reject(open.error);
    open.onsuccess = () => {
      const database = open.result;
      // Some browsers refuse to store a key by throwing here.
      try {
        const transaction = database.transaction(STORE, mode);
        const request = run(transaction.objectStore(STORE));
        transaction.oncomplete = () => { database.close(); resolve(request.result); };
        transaction.onabort = () => { database.close(); reject(transaction.error); };
      } catch (error) { database.close(); reject(error); }
    };
  });
}
function savedKey(): Promise<CryptoKeyPair | null> {
  if (typeof indexedDB === 'undefined') return Promise.resolve(null);
  return stored<CryptoKeyPair | undefined>('readonly', keys => keys.get(CURRENT)).then(key => key ?? null, () => null);
}

/** A new key for a new sign-in. It replaces the old one only through `keepSessionKey`. */
export function newSessionKey(): Promise<CryptoKeyPair> {
  return crypto.subtle.generateKey({ name: 'ECDSA', namedCurve: 'P-256' }, false, ['sign', 'verify']);
}
export async function keepSessionKey(key: CryptoKeyPair): Promise<void> {
  current = Promise.resolve(key);
  // A browser that cannot store it (some private windows) keeps it in this
  // page only: a reload then asks to sign in again.
  await stored('readwrite', keys => keys.put(key, CURRENT)).catch(() => {});
}
/** Signing out: without the key the cookies are worthless at once, in every tab
 * and also when the server cannot be reached. */
export async function forgetSessionKey(): Promise<void> {
  current = Promise.resolve(null);
  if (typeof indexedDB !== 'undefined') await stored('readwrite', keys => keys.delete(CURRENT)).catch(() => {});
  // Only now: a tab that is told earlier would read the old key again.
  const tabs = otherTabs ?? openTabs();
  tabs?.postMessage('signed-out');
  if (tabs !== otherTabs) tabs?.close();
}
/** The server refused the signature before anything happened: this computer's
 * clock is off, or another tab signed in since. The next one takes the
 * server's time and the newest key. */
export function signatureRefused(serverDate: string | null): void {
  const server = Date.parse(serverDate ?? '');
  if (Number.isFinite(server)) clockOffset = server - Date.now();
  current = undefined;
}

function base64url(bytes: ArrayBuffer | Uint8Array): string {
  return btoa(String.fromCharCode(...new Uint8Array(bytes))).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');
}
/** Null when this browser holds no key: nobody is signed in here. */
export async function sessionProof(method: string, address: string, using?: CryptoKeyPair): Promise<string | null> {
  const key = using ?? await (current ??= savedKey());
  if (!key) return null;
  const url = new URL(address, window.location.origin);
  const time = Date.now() + clockOffset;
  const nonce = base64url(crypto.getRandomValues(new Uint8Array(16)));
  // The same text as session-seal.ts signedTarget and proofText.
  url.searchParams.sort();
  const query = url.searchParams.toString();
  const text = ['afyamkononi-session-v1', method.toUpperCase(), query ? `${url.pathname}?${query}` : url.pathname, time, nonce].join('\n');
  const signature = await crypto.subtle.sign({ name: 'ECDSA', hash: 'SHA-256' }, key.privateKey, encoder.encode(text));
  return [base64url(await crypto.subtle.exportKey('raw', key.publicKey)), time, nonce, base64url(signature)].join('.');
}

/** `fetch` for this website's own `/api`, signed. */
export async function signedFetch(address: string, init: RequestInit = {}, using?: CryptoKeyPair): Promise<Response> {
  const send = async () => {
    const proof = await sessionProof(init.method ?? 'GET', address, using);
    if (!proof) return fetch(address, init);
    const headers = new Headers(init.headers);
    headers.set('X-Session-Proof', proof);
    return fetch(address, { ...init, headers });
  };
  let response = await send();
  if (response.status !== REFUSED) return response;
  signatureRefused(response.headers.get('Date'));
  response = await send();
  return response.status === REFUSED ? new Response(response.body, { status: 401, headers: response.headers }) : response;
}

/** The address of a file that opens in its own tab, good for one minute and one visit. */
export async function signedAddress(address: string): Promise<string> {
  const proof = await sessionProof('GET', address);
  return proof ? `${address}${address.includes('?') ? '&' : '?'}session_proof=${proof}` : address;
}

/** Tells the server that this page is open, and hears when the session ends.
 * Once it stops (browser closed, computer off) the next visit has to sign in. */
export function keepSessionOpen(address: string, onEnds: (endsAt: number, serverNow: number) => void, onEnded: () => void): () => void {
  if (typeof window === 'undefined') return () => {};
  let stopped = false;
  const beat = async () => {
    try {
      const response = await signedFetch(address, { method: 'POST', credentials: 'same-origin', cache: 'no-store',
        headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ hidden: document.hidden }), signal: AbortSignal.timeout(10_000) });
      if (stopped) return;
      if (response.status === 401) { onEnded(); return; }
      if (!response.ok) return;
      const { data } = await response.json();
      if (!stopped) onEnds(data.ends_at, data.now);
    } catch { /* A dropped connection ends nothing: the next beat tries again. */ }
  };
  const again = () => void beat();
  void beat();
  const timer = setInterval(again, 10_000);
  const tabs = otherTabs = openTabs();
  if (tabs) tabs.onmessage = () => { current = Promise.resolve(null); again(); };
  document.addEventListener('visibilitychange', again);
  window.addEventListener('online', again);
  return () => {
    stopped = true;
    clearInterval(timer);
    tabs?.close();
    if (otherTabs === tabs) otherTabs = null;
    document.removeEventListener('visibilitychange', again);
    window.removeEventListener('online', again);
  };
}
