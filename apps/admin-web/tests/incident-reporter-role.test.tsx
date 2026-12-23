import test from 'node:test';
import assert from 'node:assert/strict';
import {backendSystemErrorToStoreItem,clientAppName,clientReporterRole} from '../src/lib/useBackendSync';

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

// Product owner (2026-12-23): a refused request names its app, its build and
// the account it was for.
test('a refused request shows the app, its build and the account',()=>{
  const row=backendSystemErrorToStoreItem({id:'2',trace_id:'t2',logged_at:'2026-12-23T05:32:54Z',last_seen_at:'2026-12-23T05:32:54Z',occurrence_count:1,severity:'WARNING',subsystem:'CLIENT_REQUEST',component:'incident_reporting',action_attempted:'x',error_code:'UNAUTHORIZED',error_message:'POST /api/v1/patients/me/photo answered 401: Session proof is invalid.',status:'OPEN',impacted_user_id:'u-1',endpoint:'POST /api/v1/patients/me/photo',
    client_context:{client:'PATIENT_FLUTTER',build_number:'1019',source:'request'}} as never,{'u-1':{role:'PATIENT',name:'Mr Cube'}});
  assert.equal(row.user.name,'Mr Cube');
  assert.equal(row.user.role,'Patient');
  assert.equal(row.user.device,'Patient app');
  assert.equal(row.user.appVersion,'build 1019');
  assert.equal(row.failedPart,'POST /api/v1/patients/me/photo');
  const unknown=backendSystemErrorToStoreItem({id:'3',trace_id:'t3',logged_at:'2026-12-23T05:32:54Z',last_seen_at:'2026-12-23T05:32:54Z',occurrence_count:1,severity:'ERROR',subsystem:'HTTP',component:'x',action_attempted:'x',error_code:'E',error_message:'m',status:'OPEN',impacted_user_id:null} as never);
  assert.equal(unknown.user.name,'System / unauthenticated');
  assert.equal(unknown.user.device,'Core Backend Cluster');
});

test('each app has a readable name',()=>{
  assert.equal(clientAppName('PATIENT_FLUTTER'),'Patient app');
  assert.equal(clientAppName('DOCTOR_FLUTTER'),'Care app');
  assert.equal(clientAppName('DOCTOR_WEB'),'Doctor Web');
  assert.equal(clientAppName('ADMIN_WEB'),'Admin Web');
});
