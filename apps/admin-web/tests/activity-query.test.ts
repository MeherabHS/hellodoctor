import test from 'node:test';
import assert from 'node:assert/strict';
import {activityQuery, humanize, placePart, type ActivityItem, type ActivityPart} from '../src/lib/activityQuery.ts';

const base = {area: 'all' as const, search: '', mine: false, before: null};

test('defaults send only the limit', () => {
  assert.equal(activityQuery(base), 'limit=20');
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

// AW-7 (bug audit 2026-12-22): no event may fall between two pages while the
// log grows. Every page begins where the one before it ends.
test('pages that no longer follow each other are dropped', () => {
  const part = (before: string | null, next: string | null): ActivityPart => ({before, next, items: [{id: `${before}`} as ActivityItem]});
  const known = [part(null, 't8'), part('t8', 't6'), part('t6', 't4')];
  assert.deepEqual(placePart([], 0, known[0]), [known[0]]);
  assert.deepEqual(placePart(known.slice(0, 2), 2, known[2]), known);
  // Nothing new on page 1: the older pages stay, and are not read again.
  const same = part(null, 't8');
  assert.deepEqual(placePart(known, 0, same), [same, known[1], known[2]]);
  // New events: page 1 ends elsewhere, so page 2 is read again from there.
  const grown = part(null, 't9');
  assert.deepEqual(placePart(known, 0, grown), [grown]);
  // An answer for the old page 2 that arrives after that does not fit.
  assert.equal(placePart([grown], 1, known[1]), null);
  assert.deepEqual(placePart([grown], 1, part('t9', 't7')), [grown, part('t9', 't7')]);
});
