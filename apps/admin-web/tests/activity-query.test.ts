import test from 'node:test';
import assert from 'node:assert/strict';
import {activityQuery, humanize} from '../src/lib/activityQuery.ts';

const base = {area: 'all' as const, search: '', mine: false, before: null};

test('defaults send only the limit', () => {
  assert.equal(activityQuery(base), 'limit=50');
});

test('filters are encoded as query parameters', () => {
  const q = new URLSearchParams(activityQuery({...base, area: 'content', search: ' publish ', mine: true, before: '2026-11-14T08:00:00Z'}));
  assert.equal(q.get('area'), 'content');
  assert.equal(q.get('search'), 'publish');
  assert.equal(q.get('mine'), 'true');
  assert.equal(q.get('before'), '2026-11-14T08:00:00Z');
});

test('search with characters the server rejects is never sent', () => {
  for (const bad of ["<script>alert(1)</script>", "x' OR 1=1 --", '%', 'a;b']) {
    assert.equal(new URLSearchParams(activityQuery({...base, search: bad})).has('search'), false, bad);
  }
});

test('codes are humanized for display', () => {
  assert.equal(humanize('ADMIN_ARTICLE_PUBLISHED'), 'Admin article published');
  assert.equal(humanize('SUCCESS'), 'Success');
});

// AW-7 (bug audit 2026-12-22): after "Load older", a live refresh dropped the
// rows between the new first page and the older pages.
test('carryIntoOlder keeps rows that slid off the first page, newest first, once', async () => {
  const {carryIntoOlder} = await import('../src/lib/activityQuery.ts');
  const item = (id: string) => ({id, at: '2026-12-01T08:00:00Z', actor_role: 'ADMIN', actor_email: null, is_you: false, action: 'X', resource_type: 'Y', resource_id: null, result: 'SUCCESS'});
  const ids = (xs: {id: string}[]) => xs.map(x => x.id);
  // First page was e1..e3, older page e4..e5; two new events push e2 and e3 off.
  const carried = carryIntoOlder([item('e1'), item('e2'), item('e3')], [item('e4'), item('e5')]);
  assert.deepEqual(ids(carried), ['e1', 'e2', 'e3', 'e4', 'e5']);
  // A second refresh does not duplicate rows already carried.
  assert.deepEqual(ids(carryIntoOlder([item('n1'), item('e1')], carried)), ['n1', 'e1', 'e2', 'e3', 'e4', 'e5']);
  const same = [item('e4')];
  assert.equal(carryIntoOlder([item('e4')], same), same, 'nothing new, same list');
});
