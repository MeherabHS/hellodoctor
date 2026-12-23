import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';

// D11 (bug audit 2026-12-22): the top-bar search had no effect on Patients and History.
test('Patients and History follow the top-bar search', () => {
  for (const file of ['Patients', 'ConsultationHistory']) {
    const source = readFileSync(new URL(`../src/components/${file}.tsx`, import.meta.url), 'utf8');
    assert.ok(source.includes('if (search !== seenSearch) { setSeenSearch(search); setQuery(search); }'), file);
  }
});
