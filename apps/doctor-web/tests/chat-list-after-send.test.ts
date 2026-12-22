import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';

// D17 (bug audit 2026-12-22): after sending, the conversation list kept the old last-message time.
const chat = readFileSync(new URL('../src/components/Chat.tsx', import.meta.url), 'utf8');
test('sending a message or image updates that conversation row', () => {
  assert.equal(chat.split('onSent?.(message.sent_at);').length - 1, 2, 'text and image sends');
  assert.ok(chat.includes('list.setData(rows=>rows?.map(c=>c.id===id?{...c,last_message_at:at}:c))'));
});
