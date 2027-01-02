import test from 'node:test';
import assert from 'node:assert/strict';
import { chatLocked, safeBackendPath, upcomingFirst } from '../src/lib/contracts.ts';
import type { Appointment, Conversation } from '../src/lib/contracts.ts';

const appointment=(id:string,status:string,time:string)=>({id,status,doctor_lifecycle:status,start_time:time} as Appointment);
test('default Queue is nearest active/upcoming first, then terminal history',()=>{
  const rows=[appointment('done','COMPLETED','2026-10-08T13:00:00Z'),appointment('late','CONFIRMED','2026-10-08T16:00:00Z'),appointment('cancel','CANCELLED','2026-10-08T08:00:00Z'),appointment('early','CONFIRMED','2026-10-08T09:00:00Z'),appointment('middle','CONFIRMED','2026-10-08T10:30:00Z')];
  assert.deepEqual(upcomingFirst(rows).map(a=>a.id),['early','middle','late','done','cancel']);
  assert.equal(rows[0].id,'done');
});
test('locked, expired and invalid expiry chat cannot be editable',()=>{
  const chat={is_locked:false,expires_at:'2026-10-08T09:00:00Z'} as Conversation;
  assert.equal(chatLocked(chat,Date.parse('2026-10-08T08:59:59Z')),false);
  assert.equal(chatLocked(chat,Date.parse(chat.expires_at)),true);
  assert.equal(chatLocked({...chat,is_locked:true},0),true);
  assert.equal(chatLocked({...chat,expires_at:''},0),true);
});
test('BFF blocks admin endpoints, arbitrary patient lookup, traversal, methods and token routes',()=>{
  const id='11111111-1111-4111-8111-111111111111';
  assert.equal(safeBackendPath(`doctor/appointments/${id}/patient-history`,'GET'),true);
  assert.equal(safeBackendPath(`doctor/slots/${id}`,'DELETE'),true);
  for(const path of ['admin/doctors','auth/refresh','doctor/slots/../profile',`patients/${id}/history`,'doctor/appointments?token=secret','doctor/wallet/summary','config/booking-policy'])assert.equal(safeBackendPath(path,'GET'),false);
});
test('notification BFF admits only own-inbox operations supported by current Rust routes',()=>{
  const id='11111111-1111-4111-8111-111111111111';
  assert.equal(safeBackendPath('notifications','GET'),true);
  assert.equal(safeBackendPath('notifications/unread-count','GET'),true);
  assert.equal(safeBackendPath(`notifications/${id}/read`,'POST'),true);
  assert.equal(safeBackendPath('notifications/read-all','POST'),true);
  assert.equal(safeBackendPath('notifications','POST'),false);
  assert.equal(safeBackendPath('notifications/devices','POST'),false);
  assert.equal(safeBackendPath(`notifications/${id}/read`,'GET'),false);
});

// D3 (bug audit 2026-12-22): the Rx correction note was refused by this
// allowlist before it ever reached the backend.
test('the prescription correction note passes the BFF allowlist (POST only)', async () => {
  const { safeBackendPath: allowed } = await import('../src/lib/contracts.ts');
  const id = '0b1c2d3e-0000-4000-8000-000000000001';
  assert.equal(allowed(`consultations/${id}/prescription`, 'GET'), true);
  assert.equal(allowed(`consultations/${id}/prescription`, 'DELETE'), false);
  assert.equal(allowed(`consultations/${id}/prescription/corrections`, 'POST'), true);
  assert.equal(allowed(`consultations/${id}/prescription/corrections`, 'DELETE'), false);
  assert.equal(allowed(`consultations/${id}/prescription/corrections/x`, 'POST'), false);
});

// Product owner decision (2026-12-23): the Doctor's End call reaches the
// backend (POST only).
test('the end-call report passes the BFF allowlist (POST only)', async () => {
  const { safeBackendPath: allowed } = await import('../src/lib/contracts.ts');
  const id = '0b1c2d3e-0000-4000-8000-000000000001';
  assert.equal(allowed(`consultations/${id}/end-call`, 'POST'), true);
  assert.equal(allowed(`consultations/${id}/end-call`, 'GET'), false);
  assert.equal(allowed(`consultations/${id}/end-call/x`, 'POST'), false);
});
