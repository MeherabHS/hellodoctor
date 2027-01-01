import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { catchUp } from '../src/lib/chat-catch-up.ts';

// EC-01 (edge cases 2027-01-01): the page asked only for messages newer than the last one shown, so
// one that came in just before the doctor's own message never appeared.
type M = { id: string; at: number };
const server = (stored: M[]) => async (after: M | null) => after ? stored.filter(m => m.at > after.at).slice(0, 50) : stored.slice(-50);

test('a message that came in just before an own one is brought by the next catch-up', async () => {
  const stored: M[] = [{ id: 'first', at: 1 }], ask = server(stored);
  let { known } = await catchUp<M>(null, ask);
  // The patient's message reaches the server first; the page only hears of its own.
  stored.push({ id: 'missed', at: 2 }, { id: 'own', at: 3 });
  const next = await catchUp(known, ask); known = next.known;
  assert.deepEqual(next.messages.map(m => m.id), ['missed', 'own']);
  assert.deepEqual(await catchUp(known, ask), { messages: [], known });
});

test('a long absence is caught up page by page, and an empty chat starts with its first message', async () => {
  const stored: M[] = [], ask = server(stored);
  assert.deepEqual(await catchUp<M>(null, ask), { messages: [], known: null });
  for (let at = 1; at <= 120; at++) stored.push({ id: `m${at}`, at });
  const all = await catchUp({ id: 'm1', at: 1 }, ask);
  assert.equal(all.messages.length, 119); assert.equal(all.known?.id, 'm120');
});

test('a message sent here never moves the place the page catches up from', () => {
  const chat = readFileSync(new URL('../src/components/Chat.tsx', import.meta.url), 'utf8');
  assert.deepEqual(chat.match(/known\.current=[^;]+/g), ['known.current=latest.data.at(-1)??known.current', 'known.current=news.known']);
});
