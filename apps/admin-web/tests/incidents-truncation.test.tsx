import React from 'react';
import test from 'node:test';
import assert from 'node:assert/strict';
import {act,create,type ReactTestRenderer} from 'react-test-renderer';
import {IncidentsPage} from '../src/components/operations/IncidentsPage';
import {backendSystemErrorToStoreItem} from '../src/lib/useBackendSync';
import {incidentFile,type IncidentSummary} from '../src/lib/incidentSummary';

// AW-6 (bug audit 2026-12-22): the tiles counted every incident while the
// list held only the newest 200, with nothing saying so.
const row=(id:string)=>backendSystemErrorToStoreItem({id,trace_id:`T-${id}`,logged_at:'2026-12-01T08:00:00Z',last_seen_at:'2026-12-01T08:00:00Z',occurrence_count:1,severity:'ERROR',subsystem:'HTTP',component:'api',action_attempted:'GET',error_code:'E500',error_message:`boom ${id}`,status:'OPEN',impacted_user_id:null,client_context:null} as never);
const summary=(total:number):IncidentSummary=>({total,open:total,acknowledged:0,resolved:0,ignored:0,unresolved:total,actionable_unresolved:total,critical_unresolved:0,severity_critical:0,severity_error:total,severity_warning:0,severity_info:0});
const noop=()=>{};
async function render(total:number,logs=[row('a'),row('b')]){
  let view:ReactTestRenderer|undefined;
  await act(async()=>{view=create(<IncidentsPage logs={logs} filtered={logs} summary={summary(total)} search="" setSearch={noop} severity="ALL" setSeverity={noop} subsystem="ALL" setSubsystem={noop} status="ALL" setStatus={noop} busyId={null} onInspect={noop} onResolve={noop} onExport={noop} onRefresh={noop}/>);});
  const text=JSON.stringify(view!.toJSON());view!.unmount();return text;
}
test('a cut-short incident list says how many of the total it shows',async()=>{
  const previous=globalThis.fetch;globalThis.fetch=async()=>new Response(JSON.stringify({success:true,data:null}));
  try{
    const cut=await render(350);
    assert.ok(cut.includes('Showing the newest ')&&cut.includes('350'),'note shown');
    const whole=await render(2);
    assert.ok(!whole.includes('Showing the newest'),'no note when every incident is listed');
  }finally{globalThis.fetch=previous;}
});

// The saved file goes around by email; the log itself may name the person on the page.
test('the incident file has the role, but not the name',()=>{
  const log=row('a');log.user={...log.user,name:'Wanjiku Kamau',role:'Patient',phone:'+254700000101'};
  const file=incidentFile([log]);
  assert.ok(!file.includes('Wanjiku')&&!file.includes('+254'),file);
  assert.deepEqual(JSON.parse(file)[0].user,{id:log.user.id,role:'Patient',device:log.user.device,appVersion:log.user.appVersion});
  assert.equal(JSON.parse(file)[0].errorMessage,log.errorMessage);
});
