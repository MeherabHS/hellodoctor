import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';

// D15 (bug audit 2026-12-22): publishing availability moved to Schedule with
// no browser-history entry, so Back skipped the page the doctor came from.
const app = readFileSync(new URL('../src/components/DoctorApplication.tsx', import.meta.url), 'utf8');
test('publishing availability adds a Schedule history entry like every other navigation', () => {
  assert.ok(app.includes("if (page !== 'schedule') window.history.pushState({ doctorWebPage: 'schedule' }, '', '/'); setPage('schedule');"));
});
