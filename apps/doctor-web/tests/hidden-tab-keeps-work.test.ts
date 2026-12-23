import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';

// D1/D2 (bug audit 2026-12-22): hiding the tab or a brief offline spell
// replaced the whole page, which ended a live video call, discarded drafts,
// aborted uploads and sign-in requests. A short gap must leave all of that
// alone; the Shell shows an offline notice and the session is re-checked on return.
const app = readFileSync(new URL('../src/components/DoctorApplication.tsx', import.meta.url), 'utf8');
const handler = (name: string) => {
  const start = app.indexOf(`const ${name} = () => {`);
  assert.notEqual(start, -1, `expected the ${name} handler`);
  return app.slice(start, app.indexOf('};', start) + 2);
};

test('hiding the tab does not suspend, clear or close anything', () => {
  const visibility = handler('visibility');
  for (const banned of ['clearRuntime', 'setDialog(null)', 'setDocument(null)', 'setSuspended']) assert.ok(!visibility.includes(banned), banned);
  assert.ok(visibility.includes("restore('visibility-regained')"), 'the session is still re-checked on return');
});

test('going offline only shows the notice', () => {
  const offline = handler('onOffline');
  for (const banned of ['clearRuntime', 'setDialog(null)', 'setDocument(null)', 'setSuspended']) assert.ok(!offline.includes(banned), banned);
});

test('the page stays mounted while offline and data hooks stay on', () => {
  assert.ok(!app.includes('Reconnect to load patient information'), 'no full-page offline replacement');
  assert.match(app, /const enabled = isProfessionallyVerified\(profile\);/);
});
