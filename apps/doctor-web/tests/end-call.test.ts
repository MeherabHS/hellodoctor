// Product owner decision (2026-12-23): the Doctor's End call tells the server
// the call ended normally, so the empty room is not flagged as an interrupted
// call that needs review. Best effort: a failed report never blocks leaving.
import test from 'node:test';
import assert from 'node:assert/strict';
import { reportCallEnded } from '../src/lib/end-call.ts';

test('ending the call posts end-call for that consultation', async () => {
  const posted: string[] = [];
  await reportCallEnded('apt-1', async path => { posted.push(path); });
  assert.deepEqual(posted, ['consultations/apt-1/end-call']);
});

test('a failed end-call report does not stop the call ending', async () => {
  await assert.doesNotReject(
    reportCallEnded('apt-1', async () => { throw new Error('offline'); }),
  );
});
