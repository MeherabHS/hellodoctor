import test from 'node:test';
import assert from 'node:assert/strict';
import { isMissed } from '../src/lib/contracts.ts';

test('a consultation the server recorded as missed reads Missed, never Scheduled', () => {
  assert.equal(isMissed({ status: 'CONFIRMED', missed_at: '2026-12-01T10:16:00Z' }), true);
  assert.equal(isMissed({ status: 'WAITING', missed_at: '2026-12-01T10:16:00Z' }), true);
  assert.equal(isMissed({ status: 'CONFIRMED', missed_at: null }), false);
  assert.equal(isMissed({ status: 'CONFIRMED' }), false);
  // Held after all: the status moved on.
  assert.equal(isMissed({ status: 'COMPLETED', missed_at: '2026-12-01T10:16:00Z' }), false);
});
