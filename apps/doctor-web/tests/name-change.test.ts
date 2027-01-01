import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { nameWaits } from '../src/lib/contracts.ts';
import { registrationProblem } from '../src/lib/doctorRegistration.ts';
import { PERSON_NAME_PROBLEM, isPersonName } from '../src/lib/person-name.ts';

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

// Product owner, 2027-01-02. The same lists as in the server's person_name_tests.
test('a name has letters and no digits', () => {
  for (const name of ['Amina Wanjiru', " Ng'ang'a ", 'Ng’ang’a', 'Anne-Marie', 'José Óscar', 'Dr. Otieno, M. (Jr)', 'محمد']) assert.ok(isPersonName(name), name);
  for (const other of ['coolboy76', '76coolboy', 'Cool 7 Boy', 'Amina ٣', 'Amina²', 'cool_boy', '@amina', 'amina@example.test', '<b>Amina</b>', '-Amina', '...', '']) assert.ok(!isPersonName(other), other);
  for (const sign of '!"#$%&*+/:;<=>?@[\\]^_{|}~') assert.ok(!isPersonName(`Amina${sign}`), sign);
  for (const sign of "'(),-.`") assert.ok(isPersonName(`Amina${sign}`), sign);
});

test('the sign-up form and the profile page ask for a name; the name of today stays', () => {
  assert.equal(registrationProblem({ full_name: 'coolboy76' }, true), PERSON_NAME_PROBLEM);
  const page = readFileSync(new URL('../src/components/Settings.tsx', import.meta.url), 'utf8');
  assert.match(page, /name\.trim\(\) !== profile\.full_name\.trim\(\) && !isPersonName\(name\)/);
});
