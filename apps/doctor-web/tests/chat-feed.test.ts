import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { atFeedEnd, feedTop } from '../src/lib/chat-feed.ts';

// EC-44 (edge cases 2027-01-01): a chat of 500 messages opened in the middle, new messages and the
// doctor's own ones stayed out of sight, and older ones pushed away what was being read.
const reading = { top: 900, height: 5000, first: 'm471', last: 'm520', atEnd: false };

test('a chat opens on its newest message and follows new ones from there', () => {
  assert.equal(feedTop(null, { height: 5000, first: 'm471', last: 'm520', ownLast: false }), 5000);
  assert.equal(feedTop({ ...reading, top: 4400, atEnd: true }, { height: 5100, first: 'm471', last: 'm521', ownLast: false }), 5100);
});

test('whoever reads further up keeps their place', () => {
  assert.equal(feedTop(reading, { height: 5300, first: 'm471', last: 'm523', ownLast: false }), 900, 'new ones go below');
  assert.equal(feedTop(reading, { height: 9800, first: 'm421', last: 'm520', ownLast: false }), 5700, 'older ones go above');
  assert.equal(feedTop(reading, { height: 5000, first: 'm471', last: 'm520', ownLast: true }), 900, 'an old one of their own changes nothing');
});

test('what the doctor writes is always shown', () => {
  assert.equal(feedTop(reading, { height: 5100, first: 'm471', last: 'mine', ownLast: true }), 5100);
});

test('close to the bottom counts as the bottom', () => {
  assert.equal(atFeedEnd({ scrollTop: 4450, scrollHeight: 5000, clientHeight: 500 }), true);
  assert.equal(atFeedEnd({ scrollTop: 4300, scrollHeight: 5000, clientHeight: 500 }), false);
});

test('the chat uses it, and the browser does not move the list a second time', () => {
  const chat = readFileSync(new URL('../src/components/Chat.tsx', import.meta.url), 'utf8');
  assert.match(chat, /box\.scrollTop=feedTop\(before,/);
  assert.match(chat, /onScroll=\{scrolled\}/);
  assert.match(readFileSync(new URL('../src/app/web.css', import.meta.url), 'utf8'), /\.am-feed \{[^}]*overflow-anchor: none/);
});
