import React from 'react';
import test, {type TestContext} from 'node:test';
import assert from 'node:assert/strict';
import {act, create, type ReactTestInstance, type ReactTestRenderer} from 'react-test-renderer';
import {DataRequestsPage} from '../src/components/operations/DataRequestsPage';
import {clearSoftReads} from '../src/lib/api';
import {setCurrentLocale} from '../src/lib/i18n/core';

// Patients' requests about their account and data (product owner, 2026-12-28).
type Node = string | ReactTestInstance;
const words = (n: Node): string => typeof n === 'string' ? n : n.children.map(words).join('');
const flush = () => act(async () => { for (let i = 0; i < 6; i++) await new Promise(r => setImmediate(r)); });
const button = (v: ReactTestRenderer, label: string) => v.root.findAllByType('button').find(b => words(b).includes(label));
const click = async (n: ReactTestInstance | undefined) => { assert.ok(n, 'the button is there'); await act(async () => { n.props.onClick({stopPropagation() {}}); }); await flush(); };
const page = (v: ReactTestRenderer) => words(v.root);

function serve(t: TestContext, {fail = false, refuse = 0} = {}) {
  clearSoftReads(); // The page's reads are shared for 3 s, so the last test's answer would be shown.
  const state = {fail, refuse};
  const rows = [{
    id: 'r1', request_type: 'DELETION', details: 'Please delete my account.', status: 'SUBMITTED', response: null as string | null,
    created_at: new Date(Date.now() - 3 * 86_400_000).toISOString(), updated_at: '2026-12-25T08:00:00Z', patient_id: 'p1', patient_name: 'Patient One',
  }];
  const sent: {path: string; method?: string; body: unknown}[] = [];
  t.mock.method(globalThis, 'fetch', async (input: string, init?: RequestInit) => {
    const path = String(input).replace('/api/proxy', '');
    if (init?.method === 'PATCH') {
      const body = JSON.parse(String(init.body));
      sent.push({path, method: init.method, body});
      if (state.refuse) return new Response(JSON.stringify({success: false, error: {code: state.refuse === 409 ? 'RESOURCE_CONFLICT' : 'FORBIDDEN', message: 'refused'}}), {status: state.refuse});
      Object.assign(rows[0], {status: body.status, response: body.response});
      return new Response(JSON.stringify({success: true, data: rows[0]}));
    }
    if (state.fail) return new Response(JSON.stringify({success: false}), {status: 500});
    const closed = path.endsWith('?closed=true');
    return new Response(JSON.stringify({success: true, data: rows.filter(r => ['COMPLETED', 'DECLINED'].includes(r.status) === closed)}));
  });
  return {sent, state};
}
async function open(t: TestContext) {
  const opened: string[] = [], counts: number[] = [];
  let view!: ReactTestRenderer;
  await act(async () => { view = create(<DataRequestsPage onOpenPatient={id => opened.push(id)} onOpenCount={n => counts.push(n)} />); });
  t.after(() => act(() => view.unmount()));
  await flush();
  return {v: view, opened, counts};
}
const typePassword = (v: ReactTestRenderer, value: string) => act(async () => { v.root.findByProps({id: 'data-request-password'}).props.onChange({target: {value}}); });
const change = (v: ReactTestRenderer, type: 'textarea' | 'select', value: string) => act(async () => { v.root.findByType(type).props.onChange({target: {value}}); });

test('a waiting request is shown, taken up, answered and leaves the list', async t => {
  const {sent} = serve(t);
  const {v, opened, counts} = await open(t);
  for (const shown of ['Delete account', 'Patient One', 'Please delete my account.', 'waiting 3 days', 'New']) assert.ok(page(v).includes(shown), shown);
  assert.deepEqual(counts, [1]);
  await click(button(v, 'Open record')); assert.deepEqual(opened, ['p1']);

  await click(v.root.findAllByType('button').find(b => words(b) === 'Answer'));
  assert.ok(!page(v).includes("Delete the account from the patient's record first"));
  await click(button(v, 'Send answer'));
  assert.ok(page(v).includes('Write an answer first.')); assert.equal(sent.length, 0);

  await change(v, 'select', 'COMPLETED');
  assert.ok(page(v).includes("Delete the account from the patient's record first"));
  await change(v, 'textarea', '  Your account is deleted. ');
  await click(button(v, 'Send answer'));
  assert.ok(page(v).includes('Enter your password.')); assert.equal(sent.length, 0);
  await typePassword(v, 'my password');
  await click(button(v, 'Send answer'));
  assert.deepEqual(sent, [{path: '/admin/patient-data-requests/r1', method: 'PATCH', body: {status: 'COMPLETED', response: 'Your account is deleted.', current_password: 'my password'}}]);
  assert.equal(v.root.findAllByType('textarea').length, 0, 'the dialog is closed');
  assert.ok(page(v).includes('No requests are waiting')); assert.deepEqual(counts, [1, 0]);

  await click(v.root.findAllByProps({role: 'tab'}).find(b => words(b) === 'Answered'));
  assert.ok(page(v).includes('Our answer:') && page(v).includes('Your account is deleted.') && page(v).includes('Done'));
  assert.deepEqual(counts, [1, 0], 'answered requests are not counted as waiting');
});

test('a wrong password or another Admin answering first is said, and the text stays', async t => {
  const {state} = serve(t, {refuse: 403});
  const {v} = await open(t);
  await click(v.root.findAllByType('button').find(b => words(b) === 'Answer'));
  await change(v, 'textarea', 'We will call you.');
  await typePassword(v, 'wrong');
  await click(button(v, 'Send answer'));
  assert.ok(page(v).includes('That password is not correct.'));
  assert.equal(v.root.findByProps({id: 'data-request-password'}).props.value, '');
  state.refuse = 409;
  await typePassword(v, 'my password');
  await click(button(v, 'Send answer'));
  assert.ok(page(v).includes('This changed in the meantime.'));
  assert.equal(v.root.findByType('textarea').props.value, 'We will call you.');
});

test('a list that did not load never looks empty', async t => {
  const {state} = serve(t, {fail: true});
  const {v, counts} = await open(t);
  assert.ok(page(v).includes('The requests could not be loaded.'));
  assert.ok(!page(v).includes('No requests are waiting')); assert.deepEqual(counts, []);
  state.fail = false;
  await click(button(v, 'Retry'));
  assert.ok(page(v).includes('Patient One') && !page(v).includes('could not be loaded'));
});

test('the page is in Kiswahili in Kiswahili mode', async t => {
  serve(t);
  setCurrentLocale('sw');
  t.after(() => setCurrentLocale('en'));
  const {v} = await open(t);
  for (const shown of ['Maombi ya Akaunti na Data', 'Kufuta akaunti', 'Fungua rekodi', 'siku 3 za kusubiri']) assert.ok(page(v).includes(shown), shown);
  for (const english of ['Delete account', 'Open record', 'waiting']) assert.ok(!page(v).includes(english), english);
});
