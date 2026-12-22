import React from 'react';
import test from 'node:test';
import assert from 'node:assert/strict';
import {act,create,type ReactTestRenderer} from 'react-test-renderer';
import {AuditPage} from '../src/components/operations/AuditPage';
import type {ComplianceAlert} from '../src/lib/api';

// AW-2 (bug audit 2026-12-22): the Rx tab showed the patient's name beside a
// controlled-substance prescription and the doctor's notes. Even when a server
// still sends those fields, none of them may reach the screen.
test('flagged prescriptions never show the patient or the doctor notes', async () => {
  const leaked = {
    id: 'rx1', rx_number: 'RX-0001', doctor_name: 'Dr Jane Mwangi', category: 'Schedule H',
    flag_reason: 'Controlled substance', created_at: '2026-12-01T08:00:00Z', status: 'OPEN',
    patient_name: 'Amina Otieno', doctor_notes: 'morphine 10 mg for severe pain',
  } as ComplianceAlert;
  const previous = globalThis.fetch;
  globalThis.fetch = async () => new Response(JSON.stringify({success: true, data: {items: [], total: 0, counts: {}}}));
  let view: ReactTestRenderer | undefined;
  try {
    await act(async () => { view = create(<AuditPage alerts={[leaked]}/>); });
    type Node = string | {children: Node[] | null};
    const words = (n: Node): string => typeof n === 'string' ? n : (n.children ?? []).map(words).join('');
    const rxTab = view!.root.findAll(n => n.type === 'button' && n.props.role === 'tab')
      .find(n => words(n as unknown as Node).includes('Prescriptions'));
    assert.ok(rxTab, 'Prescriptions tab');
    await act(async () => { rxTab!.props.onClick(); });
    const text = JSON.stringify(view!.toJSON());
    assert.ok(text.includes('RX-0001') && text.includes('Dr Jane Mwangi'), 'the alert is listed');
    assert.ok(!text.includes('Amina Otieno'), 'no patient name');
    assert.ok(!text.includes('morphine'), 'no doctor notes');
  } finally { globalThis.fetch = previous; view?.unmount(); }
});
