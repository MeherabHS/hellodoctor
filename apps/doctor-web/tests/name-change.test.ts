import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { nameWaits } from '../src/lib/contracts.ts';

// A verified doctor's new name waits for an Admin (2026-12-28); the server
// answers it as `pending_name` and goes on sending the name patients see.
const now = 'Dr. Amani Rehearsal', next = 'Dr. Amani Rehearsal Mwangi';

test('a name is only called saved when patients see it', () => {
  assert.equal(nameWaits({ full_name: now, pending_name: next }, ` ${next} `), true);
  assert.equal(nameWaits({ full_name: now, pending_name: next }, now), false, 'the name of today asked for nothing');
  assert.equal(nameWaits({ full_name: next, pending_name: null }, next), false, 'not checked yet: saved at once');
  assert.equal(nameWaits({ full_name: next }, next), false, 'a server without the check');
});

test('the profile page says which name waits, and stops at the length the server takes', () => {
  const page = readFileSync(new URL('../src/components/Settings.tsx', import.meta.url), 'utf8').replaceAll('\r\n', '\n');
  assert.match(page, /\{profile\.pending_name && <div className="am-callout blue" role="status">/);
  assert.match(page, /Patients see your current name until then\./);
  assert.match(page, /done === 'sent' \? 'Sent for review' : 'Profile updated'/);
  assert.match(page, /id="settingsDisplayName"[^>]*maxLength=\{120\}/);
  assert.doesNotMatch(page, /150/);
});
