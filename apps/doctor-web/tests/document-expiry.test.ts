import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';

// D16 (bug audit 2026-12-22): the one-minute access expiry applied only to the
// first load; a Retry after expiry showed the document with no time limit.
const clinical = readFileSync(new URL('../src/components/Clinical.tsx', import.meta.url), 'utf8');
test('every successful load starts its own one-minute expiry', () => {
  const load = clinical.slice(clinical.indexOf('const load = useCallback(async () => { revoke();'));
  const body = load.slice(0, load.indexOf('}, [appointmentId'));
  assert.ok(body.includes('if (expiry.current) clearTimeout(expiry.current);'), 'old timer cleared');
  assert.ok(body.includes("expiry.current = setTimeout(() => { revoke(); setError('Secure access expired."), 'new timer on success');
});
