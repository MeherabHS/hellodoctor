import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';

// D13 (bug audit 2026-12-22): error banners stayed after the problem had gone.
const chat = readFileSync(new URL('../src/components/Chat.tsx', import.meta.url), 'utf8');
const clinical = readFileSync(new URL('../src/components/Clinical.tsx', import.meta.url), 'utf8');
test('a good refresh or a Retry clears the error it replaces', () => {
  assert.ok(chat.includes("if(!stopped)setPollError('');"), 'poll success clears the poll error');
  assert.ok(!chat.includes('if(!stopped)setError(errorText(e));lastRefreshFailed=true;'), 'poll errors no longer share the send error');
  assert.ok(chat.includes("retry={()=>{setError('');setPollError('');void messages.refresh();}}"));
  assert.ok(chat.includes("retry={()=>{setMoreError('');void list.refresh();}}"));
  assert.ok(clinical.includes("retry={() => { setError(''); void history.refresh(); }}"));
});
