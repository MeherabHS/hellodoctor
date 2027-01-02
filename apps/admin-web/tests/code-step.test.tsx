// The wait that is counted down, and the note on a code screen that was
// reopened. The step itself is tested in session-security.test.tsx.
import test from 'node:test';
import assert from 'node:assert/strict';
import React from 'react';
import TestRenderer, { act } from 'react-test-renderer';
import { waitTime, waitUntil } from '../src/lib/code-step';
import { authPost } from '../src/lib/authPost';
import { AuthError, StillWorks } from '../src/components/AuthNotes';

(globalThis as Record<string, unknown>).IS_REACT_ACT_ENVIRONMENT = true;

test('only a limit makes somebody wait', async () => {
  const answer = (status: number, wait?: string) => new Response('{"success":false,"error":"x"}', { status, headers: wait ? { 'Retry-After': wait } : {} });
  assert.equal(waitUntil(answer(429, '669'), 1000), 670_000);
  assert.equal(waitUntil(answer(429), 1000), 0);
  assert.equal(waitUntil(answer(401, '669'), 1000), 0);
  assert.equal(waitUntil(answer(429, 'soon'), 1000), 0);
  assert.deepEqual([42, 75, 669, 7200].map(waitTime), ['0:42', '1:15', '11:09', '2:00:00']);
  const refused = await authPost('/x', {}, (async () => answer(429, '60')) as unknown as typeof fetch);
  assert.equal(refused.status, 429);
  assert.ok(refused.waitUntil > Date.now() + 58_000);
});

test('the wait counts down and then it is over; a wrong password shows no wait', t => {
  t.mock.timers.enable({ apis: ['Date', 'setInterval'], now: 1_000_000 });
  const text = (r: TestRenderer.ReactTestRenderer) => JSON.stringify(r.toJSON());
  let shown!: TestRenderer.ReactTestRenderer;
  act(() => { shown = TestRenderer.create(<AuthError key="1" error="Too many requests" until={1_002_000}/>); });
  assert.match(text(shown), /You can try again in 0:02\./);
  act(() => t.mock.timers.tick(1000));
  assert.match(text(shown), /You can try again in 0:01\./);
  act(() => t.mock.timers.tick(1000));
  assert.match(text(shown), /You can try again now/);
  act(() => shown.update(<AuthError key="locked" error="Paused" until={1_005_000} locked/>));
  assert.match(text(shown), /We paused sign-in.*0:03.*Forgot password\?/);
  act(() => shown.update(<AuthError key="2" error="Invalid email or password." until={0}/>));
  assert.match(text(shown), /Invalid email or password/);
  act(() => shown.update(<StillWorks key="3" until={1_003_000}/>));
  assert.match(text(shown), /It still works/);
  act(() => t.mock.timers.tick(1000));
  assert.equal(shown.toJSON(), null, 'not when the code has ended');
  act(() => shown.unmount());
});
