// Incident reporting remediation (2026-12-07): Admin Web counts come from the
// backend's whole-table summary, IGNORED never inflates them, and the browser
// never reports an API answer as an unexpected client exception.
import test from 'node:test';
import assert from 'node:assert/strict';
import { incidentCounts, parseIncidentSummary, storeStatus, summarizeLogs } from '../src/lib/incidentSummary.ts';
import { createIncidentReporter, unexpected } from '../src/lib/client-incidents.ts';
import type { AppErrorLogItem } from '../src/data/adminStore';

function row(severity: AppErrorLogItem['severity'], status: AppErrorLogItem['status']): AppErrorLogItem {
  return { severity, status } as AppErrorLogItem;
}

// The same five rows the backend test seeds
// (services/backend/tests/cases/incident_noise.rs
// `ignored_incidents_do_not_inflate_counts_or_alerts`), and the summary the
// backend returns for them.
const ROWS = [
  row('ERROR', 'UNRESOLVED'),
  row('CRITICAL', 'INVESTIGATING'),
  row('WARNING', 'RESOLVED'),
  row('ERROR', 'IGNORED'),
  row('INFO', 'UNRESOLVED'),
];
const BACKEND_SUMMARY = {
  total: 5, open: 2, acknowledged: 1, resolved: 1, ignored: 1, unresolved: 3,
  actionable_unresolved: 2, critical_unresolved: 1,
  severity_critical: 1, severity_error: 2, severity_warning: 1, severity_info: 1,
};

test('IGNORED stays IGNORED instead of being shown as resolved', () => {
  assert.equal(storeStatus('IGNORED'), 'IGNORED');
  assert.equal(storeStatus('OPEN'), 'UNRESOLVED');
  assert.equal(storeStatus('ACKNOWLEDGED'), 'INVESTIGATING');
  assert.equal(storeStatus('RESOLVED'), 'RESOLVED');
});

test('the fallback applies exactly the backend rules', () => {
  assert.deepEqual(summarizeLogs(ROWS), BACKEND_SUMMARY);
});

test('ignored rows raise no open, actionable, critical or resolved figure', () => {
  const counts = incidentCounts(parseIncidentSummary(BACKEND_SUMMARY), ROWS);
  assert.equal(counts.unresolved, 3);
  assert.equal(counts.actionable, 2, 'badge: unresolved ERROR/CRITICAL only');
  assert.equal(counts.resolved, 1);
  assert.equal(counts.resolvable, 4, 'the resolved share excludes ignored rows');
  assert.equal(counts.resolvedPercent, 25);
  assert.deepEqual(counts.byStatus, { ALL: 5, UNRESOLVED: 2, INVESTIGATING: 1, RESOLVED: 1, IGNORED: 1 });
  assert.deepEqual(counts.bySeverity, { ALL: 5, CRITICAL: 1, ERROR: 2, WARNING: 1, INFO: 1 });
});

test('totals come from the backend summary, not from the page of rows loaded', () => {
  const firstPage = ROWS.slice(0, 2);
  const counts = incidentCounts(parseIncidentSummary(BACKEND_SUMMARY), firstPage);
  assert.equal(counts.total, 5);
  assert.equal(counts.actionable, 2);
  assert.equal(counts.byStatus.IGNORED, 1);
});

test('a malformed or missing summary falls back to the loaded rows', () => {
  assert.equal(parseIncidentSummary(undefined), null);
  assert.equal(parseIncidentSummary({ ...BACKEND_SUMMARY, total: '5' }), null);
  assert.equal(parseIncidentSummary({ total: 5 }), null);
  const counts = incidentCounts(null, ROWS);
  assert.equal(counts.total, 5);
  assert.equal(counts.actionable, 2);
  assert.equal(incidentCounts(null, []).resolvedPercent, null);
});

test('API answers are never reported as client exceptions', async () => {
  let sends = 0;
  const report = createIncidentReporter(() => true, async () => { sends++; });
  // What api.ts throws (ApiRequestError carries the status), left unhandled.
  for (const status of [400, 401, 403, 404, 409, 422, 429, 500, 503]) {
    const error = Object.assign(new Error(`API Error [${status}]: {}`), { status });
    assert.equal(await report(error), false, String(status));
  }
  assert.equal(await report(new DOMException('Timed out', 'TimeoutError')), false);
  assert.equal(sends, 0);
});

test('a 5xx the backend already recorded is not reported a second time', async () => {
  const reference = '11111111-1111-4111-8111-111111111111';
  assert.equal(unexpected({ status: 500 }, 'API_FAILURE', { backendReference: reference }), false);
  assert.equal(unexpected({ status: 500 }, 'API_FAILURE', {}), true, 'no reference: the backend may have no record');
});

test('gateway failures and runtime exceptions are still reported', async () => {
  const bodies: unknown[] = [];
  const report = createIncidentReporter(() => true, async (body) => { bodies.push(body); });
  const route = 'GET /api/v1/admin/overview';
  assert.equal(await report(new Error('GATEWAY_503'), { operation: 'transport', route }, 'GATEWAY_503'), true);
  assert.equal(await report(new Error('GATEWAY_503'), { operation: 'transport', route }, 'GATEWAY_503'), false, 'once a minute per route');
  assert.equal(await report(new TypeError('synthetic render failure')), true);
  assert.deepEqual(bodies.map((b) => (b as { error_type: string }).error_type), ['GATEWAY_503', 'TypeError']);
});
