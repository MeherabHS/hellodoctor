import React from 'react';
import test from 'node:test';
import assert from 'node:assert/strict';
import {act,create,type ReactTestRenderer} from 'react-test-renderer';
import {AuditPage} from '../src/components/operations/AuditPage';
import type {QnaAnswer} from '../src/lib/reviewApi';

const answer = (over: Partial<QnaAnswer>): QnaAnswer => ({
  answer_id: 'a1', question_id: 'q1', question_text: 'How do you remember your medicine?', category: 'ART',
  asked_at: '2026-12-24T08:00:00Z', answer_text: 'I set an alarm.', answered_at: '2026-12-24T09:00:00Z',
  channel: 'DOCTOR', doctor_id: null, doctor_name: null, doctor_specialty: null, peer_id: null, peer_name: null,
  audit_status: 'UNREVIEWED', audit_updated_at: null, last_review: null, ...over,
});

// Open questions for Peer Navigators (2026-12-24): an Admin reviews their
// answers on the same page and can always tell who gave them.
test('a Peer Navigator\'s answer is listed and reviewed under their name', async () => {
  const hostile = '<img src=x onerror=alert(1)>';
  const items = [
    answer({answer_id: 'a1', channel: 'PEER', peer_id: 'p1', peer_name: 'Neema Kamau', answer_text: hostile}),
    answer({answer_id: 'a2', doctor_id: 'd1', doctor_name: 'Dr Jane Mwangi', doctor_specialty: 'HIV Care'}),
  ];
  const calls: {url: string; body?: string}[] = [];
  const previous = globalThis.fetch;
  globalThis.fetch = async (input, init) => {
    const url = String(input);
    calls.push({url, body: init?.body as string | undefined});
    const data = url.includes('/reviews')
      ? init?.method === 'POST' ? {audit_status: 'FLAGGED', hidden_from_patients: true} : []
      : {items, total: 2, limit: 20, offset: 0, counts: {UNREVIEWED: 2, APPROVED: 0, FLAGGED: 0, ALL: 2}};
    return new Response(JSON.stringify({success: true, data}));
  };
  let view: ReactTestRenderer | undefined;
  type Node = string | {children: Node[] | null};
  const words = (n: Node): string => typeof n === 'string' ? n : (n.children ?? []).map(words).join(' ');
  try {
    await act(async () => { view = create(<AuditPage alerts={[]}/>); });
    await act(async () => { await new Promise(done => setTimeout(done, 260)); });
    const root = view!.root;
    const rows = root.findAll(n => n.type === 'tr' && n.props.className === 'admin-clickable-row');
    const [peer, doctor] = rows.map(r => words(r as unknown as Node));
    assert.match(peer, /Neema Kamau/);
    assert.match(peer, /Peer Navigator/);
    assert.match(doctor, /Dr Jane Mwangi/);
    assert.match(doctor, /HIV Care/);
    assert.doesNotMatch(doctor, /Peer Navigator/);

    await act(async () => { rows[0].props.onClick(); });
    const dialog = () => root.find(n => n.type === 'div' && n.props.role === 'dialog');
    assert.match(words(dialog() as unknown as Node), /Neema Kamau[\s\S]*Peer Navigator's answer/);
    // Text from the apps is shown as words, never as part of the page.
    assert.ok(peer.includes(hostile) && words(dialog() as unknown as Node).includes(hostile));
    assert.equal(root.findAll(n => n.props.dangerouslySetInnerHTML || n.props.src === 'x').length, 0);
    await act(async () => { dialog().findByType('textarea').props.onChange({target: {value: 'Gives medical advice.'}}); });
    const flag = dialog().find(n => n.type === 'button' && n.props.className === 'afya-btn-danger');
    await act(async () => { flag.props.onClick(); });
    const sent = calls.find(c => c.body);
    assert.match(sent!.url, /\/admin\/qna\/answers\/a1\/reviews$/);
    assert.deepEqual(JSON.parse(sent!.body!), {decision: 'FLAGGED', note: 'Gives medical advice.'});
  } finally { globalThis.fetch = previous; view?.unmount(); }
});
