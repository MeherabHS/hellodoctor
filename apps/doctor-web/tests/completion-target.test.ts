import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';

// D5/D6 (bug audit 2026-12-22): after completing, the success panel could name
// the next patient (the dialog followed the live queue), and screens still
// offered "Complete" until the next refresh, so a second completion was sent.
const app = readFileSync(new URL('../src/components/DoctorApplication.tsx', import.meta.url), 'utf8');

test('the completion dialog keeps the appointment it was opened for', () => {
  assert.ok(app.includes("setCompleting(chosen); setDialog('completion');"));
  assert.ok(app.includes("{dialog === 'completion' && completing && <Completion key={completing.id} appointment={completing}"));
  assert.ok(app.includes("onView={() => { setActive(completing); setDialog('summary'); }}"), 'View consultation opens the same patient');
  assert.ok(!app.includes("setDialog('completion')}"), 'no path opens it without pinning the appointment');
});

test('a completed appointment shows as completed on every screen before the refresh', () => {
  assert.ok(app.includes("completedIds.includes(a.id) ? { ...a, status: 'COMPLETED', queue_actionable: false } : a"));
  const render = app.slice(app.indexOf('const current = active ? done(active) : null;'));
  assert.ok(!/queue\.data|queue=\{queue\}/.test(render), 'screens read the patched list');
});
