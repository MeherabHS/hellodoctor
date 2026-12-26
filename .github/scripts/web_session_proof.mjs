// Signs a request to Admin Web or Doctor Web the way the browser does
// (apps/admin-web/src/lib/session-key.ts), for checks that use curl.
//   node web_session_proof.mjs key.json POST /api/login/verify
// The key file is made on first use; a session only works with the key that
// signed in. Prints the value of the X-Session-Proof header.
import { existsSync, readFileSync, writeFileSync } from 'node:fs';
import { webcrypto } from 'node:crypto';

const [file, method, target] = process.argv.slice(2);
if (!file || !method || !target?.startsWith('/')) { console.error('usage: web_session_proof.mjs <key file> <METHOD> </path?query>'); process.exit(2); }
const { subtle } = webcrypto;
const kind = { name: 'ECDSA', namedCurve: 'P-256' };
if (!existsSync(file)) {
  const pair = await subtle.generateKey(kind, true, ['sign', 'verify']);
  writeFileSync(file, JSON.stringify(await subtle.exportKey('jwk', pair.privateKey)), { mode: 0o600 });
}
const jwk = JSON.parse(readFileSync(file, 'utf8'));
const key = await subtle.importKey('jwk', jwk, kind, false, ['sign']);
const point = Buffer.concat([Buffer.from([4]), Buffer.from(jwk.x, 'base64url'), Buffer.from(jwk.y, 'base64url')]);
const time = Date.now();
const nonce = Buffer.from(webcrypto.getRandomValues(new Uint8Array(16))).toString('base64url');
// One spelling of the query, as in session-seal.ts signedTarget.
const url = new URL(target, 'https://website.invalid');
url.searchParams.sort();
const query = url.searchParams.toString();
const text = ['afyamkononi-session-v1', method.toUpperCase(), query ? `${url.pathname}?${query}` : url.pathname, time, nonce].join('\n');
const signature = Buffer.from(await subtle.sign({ name: 'ECDSA', hash: 'SHA-256' }, key, Buffer.from(text)));
process.stdout.write([point.toString('base64url'), time, nonce, signature.toString('base64url')].join('.'));
