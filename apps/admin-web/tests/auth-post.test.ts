import test from 'node:test';
import assert from 'node:assert/strict';
import { authPost } from '../src/lib/authPost.ts';

// AW-15 (bug audit 2026-12-22): a failed request left the password-reset and
// invitation pages stuck on "busy" with no message.
test('authPost never throws: no answer comes back as unreachable with a message', async () => {
  const offline = (async () => { throw new TypeError('Failed to fetch'); }) as unknown as typeof fetch;
  const r = await authPost('/api/password-reset/request', { email: 'a@b.co' }, offline);
  assert.equal(r.ok, false);
  assert.equal(r.unreachable, true);
  assert.equal(r.error, 'Could not reach the server. Please try again.');
});

test('authPost reports a server answer as before', async () => {
  const answer = (body: unknown, status = 200) => (async () => new Response(JSON.stringify(body), { status })) as unknown as typeof fetch;
  const good = await authPost('/x', {}, answer({ success: true, data: { email: 'a@b.co' } }));
  assert.deepEqual([good.ok, good.unreachable, good.data.email], [true, false, 'a@b.co']);
  const refused = await authPost('/x', {}, answer({ success: false, error: 'nope' }, 400));
  assert.deepEqual([refused.ok, refused.unreachable], [false, false]);
  assert.ok(refused.error.length > 0);
});
