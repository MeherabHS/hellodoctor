import test from 'node:test';
import assert from 'node:assert/strict';
import {backendSystemErrorToStoreItem,clientReporterRole} from '../src/lib/useBackendSync';

// AW-20 (bug audit 2026-12-22): every app incident was labelled "Doctor".
test('an app incident names the role that reported it',()=>{
  assert.equal(clientReporterRole('PATIENT_FLUTTER'),'Patient');
  assert.equal(clientReporterRole('DOCTOR_FLUTTER'),'Doctor');
  assert.equal(clientReporterRole('DOCTOR_WEB'),'Doctor');
  assert.equal(clientReporterRole('ADMIN_WEB'),'Admin');
  assert.equal(clientReporterRole(undefined),'N/A');
  const row=backendSystemErrorToStoreItem({id:'1',trace_id:'t',logged_at:'2026-12-01T08:00:00Z',last_seen_at:'2026-12-01T08:00:00Z',occurrence_count:1,severity:'ERROR',subsystem:'PATIENT_FLUTTER',component:'x',action_attempted:'x',error_code:'E',error_message:'m',status:'OPEN',impacted_user_id:'u1',
    client_context:{client:'PATIENT_FLUTTER',error_type:'x',screen:'Home',operation:'load',app_version:'1.0.0',build_number:'1',platform:'android'}} as never);
  assert.equal(row.user.role,'Patient');
});
