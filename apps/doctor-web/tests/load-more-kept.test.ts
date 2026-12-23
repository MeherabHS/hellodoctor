import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';

// D14 (bug audit 2026-12-22): opening a dialog paused polling by re-running the
// list effect, which reset "Load more" pages back to the first page.
const queue = readFileSync(new URL('../src/components/Queue.tsx', import.meta.url), 'utf8');
test('pausing polling does not reset the loaded pages', () => {
  const reset = queue.indexOf('loadedPages.current=1;');
  const effectEnd = queue.indexOf('}, [enabled,refresh]);', reset);
  assert.ok(reset > 0 && effectEnd > reset, 'pages reset only in the effect keyed on enabled and refresh');
  assert.ok(!queue.slice(reset, effectEnd).includes('live'), 'that effect does not depend on live');
  assert.ok(queue.includes('if (!wasLive.current) void refresh();'), 'closing a dialog still catches up at once');
});
