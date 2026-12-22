import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';

// D7 (bug audit 2026-12-22): the dashboard agenda and counts loaded once and never refreshed.
const dashboard = readFileSync(new URL('../src/components/Dashboard.tsx', import.meta.url), 'utf8');
test('the dashboard agenda refreshes on a schedule and when the live queue changes', () => {
  assert.match(dashboard, /startScheduleSync\(refreshAll, [^]*?60000\)/);
  assert.ok(dashboard.includes('void refreshAll();'));
});
