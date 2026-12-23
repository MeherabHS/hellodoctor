import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';

// D4 (bug audit 2026-12-22): every chat-list refresh jumped back to the last
// opened appointment's conversation, undoing the doctor's own choice.
const chat = readFileSync(new URL('../src/components/Chat.tsx', import.meta.url), 'utf8');
test('the requested conversation is focused once per appointment, not on every refresh', () => {
  assert.ok(chat.includes("if (!selectedAppointment || focusedFor.current===selectedAppointment) return;"));
  assert.equal(chat.split('focusedFor.current=selectedAppointment;').length - 1, 2, 'marked as done on both paths');
});
