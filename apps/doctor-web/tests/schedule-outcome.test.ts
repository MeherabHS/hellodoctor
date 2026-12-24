import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { consultationOver } from '../src/lib/contracts.ts';
import { callStatusText } from '../src/lib/call-status.ts';
import type { Appointment } from '../src/lib/contracts.ts';

const now = Date.parse('2026-12-24T09:00:00Z');
const at = (minutes: number) => new Date(now + minutes * 60000).toISOString();
const video = (over: object) => ({ modality: 'VIDEO', status: 'CONFIRMED', ...over });
const source = (file: string) => readFileSync(new URL(`../src/components/${file}.tsx`, import.meta.url), 'utf8');

// 2026-12-24: the schedule showed finished and missed consultations as "Booked"
// with a "Not open yet" button.
test('a finished or missed consultation has nothing left to start', () => {
  for (const status of ['COMPLETED', 'CANCELLED', 'EXPIRED', 'PREMATURE_TERMINATION', 'DISPUTED'])
    assert.equal(consultationOver(video({ status }), now), true, status);
  assert.equal(consultationOver(video({ missed_at: at(-5) }), now), true);
  assert.equal(consultationOver({ modality: 'CHAT', status: 'CONFIRMED', chat_expires_at: at(-1) }, now), true);
  assert.equal(consultationOver({ modality: 'CHAT', status: 'CONFIRMED', chat_locked: true }, now), true);
});

test('one still to come, open now or in progress is not over', () => {
  assert.equal(consultationOver(video({}), now), false);
  assert.equal(consultationOver({ modality: 'CHAT', status: 'CONFIRMED', chat_expires_at: at(30) }, now), false);
  // Running past its slot is still in progress, never "over".
  assert.equal(consultationOver(video({ status: 'IN_CONSULTATION' }), now), false);
});

test('the room calls a missed consultation missed, not upcoming', () => {
  const a = { status: 'CONFIRMED', missed_at: at(-5) } as Appointment;
  assert.equal(callStatusText(a, false, 'idle', false), 'Consultation missed');
  assert.equal(callStatusText({ ...a, missed_at: null }, false, 'idle', false), 'Upcoming appointment');
  assert.equal(callStatusText({ ...a, status: 'COMPLETED' }, false, 'idle', false), 'Consultation completed');
});

test('ending a live call and publishing an answer ask first', () => {
  const room = source('Telehealth');
  // The only ways out of a live call go through the question.
  assert.match(room, /onClick=\{\(\) => setEnding\('leave'\)\}/);
  assert.match(room, /if \(callActive\) setEnding\('complete'\)/);
  assert.match(room, /ending && callActive && <Confirm /);
  // Inside the stage element, or it is invisible in full screen.
  assert.ok(room.indexOf('ref={stage}') < room.indexOf('<Confirm ') && room.indexOf('<Confirm ') < room.indexOf('className="am-controls"'));
  const qna = source('Qna');
  assert.match(qna, /onClick=\{\(\) => setAsking\(true\)\}/);
  assert.equal(qna.match(/void publish\(\)/g)?.length, 1);
});

test('a typed answer is kept when another question is opened', () => {
  const qna = source('Qna');
  assert.match(qna, /answer=\{drafts\[selected\.id\] \?\? ''\}/);
  assert.doesNotMatch(qna, /useState\(''\); const \[busy/);
});
