import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';

// Edge cases 2027-01-01, EC-06: advice travels with a page, so words typed after the last page was sent went nowhere.
test('the advice box closes once every page is sent, and says what to do instead', () => {
  const rx = readFileSync(new URL('../src/components/Rx.tsx', import.meta.url), 'utf8');
  assert.match(rx, /id="docAdviceInput"[^>]*disabled=\{disabled\|\|allUploaded\}/);
  assert.match(rx, /\{allUploaded&&<span[^>]*>[^<]*correction note/);
});
