import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';

// D10 (bug audit 2026-12-22): when the open room was not in the live list, the
// switcher showed the first option, another patient's name.
const room = readFileSync(new URL('../src/components/Telehealth.tsx', import.meta.url), 'utf8');
test('the open room is always one of the switcher choices', () => {
  assert.ok(room.includes('const rooms = a && !appointments.some(row => row.id === a.id) ? [a, ...appointments] : appointments;'));
  assert.ok(room.includes('{rooms.map(row =>') && !room.includes('{appointments.map(row => <option'));
});
