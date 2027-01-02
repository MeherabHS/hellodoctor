import React,{useEffect,useState} from 'react';
import test,{type TestContext} from 'node:test';
import assert from 'node:assert/strict';
import {act,create,type ReactTestInstance,type ReactTestRenderer} from 'react-test-renderer';
import {IncidentsPage} from '../src/components/operations/IncidentsPage';
import {backendSystemErrorToStoreItem} from '../src/lib/useBackendSync';
import {clearAdminRuntime,clearSoftReads} from '../src/lib/api';
import {typingPause} from './directory-server';
import {incidentFile,type IncidentSummary} from '../src/lib/incidentSummary';

const entry=(id:string,more={})=>({id,trace_id:`T-${id}`,logged_at:'2026-12-01T08:00:00Z',last_seen_at:'2026-12-01T08:00:00Z',occurrence_count:1,severity:'ERROR',subsystem:'HTTP',component:'api',action_attempted:'GET',error_code:'E500',error_message:`boom ${id}`,status:'OPEN',impacted_user_id:null,client_context:null,...more});
const row=(id:string)=>backendSystemErrorToStoreItem(entry(id) as never);
const summary=(total:number):IncidentSummary=>({total,open:total,acknowledged:0,resolved:0,ignored:0,unresolved:total,actionable_unresolved:total,critical_unresolved:0,severity_critical:0,severity_error:total,severity_warning:0,severity_info:0});
const noop=()=>{};
const words=(n:ReactTestInstance|string):string=>typeof n==='string'?n:n.children.map(words).join('');

/** The page as the site holds it, over 350 incidents on the server. */
async function open(t:TestContext,onRefresh:()=>Promise<unknown>=async()=>{}){
  clearAdminRuntime();const asked:string[]=[];let total=350,down=false;
  t.mock.method(globalThis,'fetch',async(url:string)=>{
    const path=String(url).replace('/api/proxy/admin/','');
    if(!path.startsWith('system-errors'))return new Response(JSON.stringify({success:true,data:null}));
    asked.push(path);if(down)return new Response('{}',{status:500});
    const q=new URLSearchParams(path.split('?')[1]);const from=(Number(q.get('page'))-1)*20;
    return new Response(JSON.stringify({success:true,data:{total,items:Array.from({length:Math.max(0,Math.min(20,total-from))},(_,i)=>entry(`n${from+i+1}`))}}));
  });
  const opened:string[]=[];let set!:(next:object)=>void;
  function Site(){
    const [s,setS]=useState({search:'',severity:'ALL',subsystem:'ALL',status:'ALL',round:0});useEffect(()=>{set=next=>setS(now=>({...now,...next}));},[]);const put=(name:string)=>(v:string)=>setS(now=>({...now,[name]:v}));
    return <IncidentsPage summary={summary(350)} {...s} setSearch={put('search')} setSeverity={put('severity')} setSubsystem={put('subsystem')} setStatus={put('status')} busyId={null} onInspect={log=>opened.push(log.id)} onResolve={noop} onExport={noop} onRefresh={onRefresh}/>;
  }
  let v!:ReactTestRenderer;await act(async()=>{v=create(<Site/>);});t.after(()=>act(()=>v.unmount()));
  const button=(label:string)=>v.root.findAllByType('button').find(b=>b.props['aria-label']===label||words(b).trim()===label)!;
  const rows=()=>v.root.findByType('tbody').findAllByType('tr').map(r=>/boom (n\d+)/.exec(words(r))![1]);
  return {v,asked,opened,rows,button,press:(label:string)=>act(async()=>{button(label).props.onClick({stopPropagation(){}});}),set:(next:object)=>act(async()=>set(next)),has:(n:number)=>{total=n;},fail:(is:boolean)=>{down=is;}};
}

// AW-6 (bug audit 2026-12-22): the tiles counted every incident while only the
// newest 200 could be seen. The server now cuts the pages (2027-01-02).
test('every incident can be reached, 20 at a time, searched and filtered by the server',async t=>{
  const p=await open(t);
  assert.deepEqual(p.asked,['system-errors?page=1&page_size=20']);assert.equal(p.rows().length,20);
  assert.ok(words(p.v.root).includes('Showing 1–20 of 350'));
  await p.press('Next page');assert.equal(p.asked.at(-1),'system-errors?page=2&page_size=20');assert.equal(p.rows()[0],'n21');
  await p.press('4');assert.equal(p.rows()[0],'n61');assert.ok(words(p.v.root).includes('Showing 61–80 of 350'));
  // Another filter begins on its first page; the words of this page become the server's.
  await p.set({status:'INVESTIGATING',severity:'ERROR',subsystem:'HTTP',search:' Wanjiku '});await act(typingPause);
  const q=new URLSearchParams(p.asked.at(-1)!.split('?')[1]);
  assert.deepEqual(Object.fromEntries(q),{search:'Wanjiku',severity:'ERROR',subsystem:'HTTP',status:'ACKNOWLEDGED',page:'1',page_size:'20'});
  await act(async()=>{p.v.root.findByType('tbody').findAllByType('tr')[2].props.onClick();});assert.deepEqual(p.opened,['n3']);
});

test('a round reads the same page again, and a page that is gone leads back to the first',async t=>{
  const p=await open(t);await p.press('Next page');await p.press('Next page');const n=p.asked.length;
  clearSoftReads();await p.set({round:1});assert.deepEqual(p.asked.slice(n),['system-errors?page=3&page_size=20']);assert.equal(p.rows()[0],'n41');
  p.has(30);clearSoftReads();await p.set({round:2});await act(typingPause);assert.equal(p.rows()[0],'n1');
  // A failed page says so, keeps what was there, and can be tried again.
  p.fail(true);clearSoftReads();await p.set({round:3});await act(typingPause);assert.equal(p.rows().length,20);assert.ok(words(p.v.root).includes('Refresh failed'));
  p.fail(false);await p.press('Try again');assert.ok(!words(p.v.root).includes('Refresh failed'));
});

test('the arrow of the refresh button turns until the answer is there, once round at least',async t=>{
  let answer=()=>{};let times=0;const p=await open(t,()=>{times++;return new Promise<void>(r=>{answer=r;});});
  const button=()=>p.button('Refresh');const turns=()=>p.v.root.findAllByProps({className:'afya-turning'}).length>0;
  assert.equal(turns(),false);await p.press('Refresh');assert.ok(turns()&&button().props.disabled&&button().props['aria-busy']);
  await act(()=>new Promise(r=>setTimeout(r,800)));assert.ok(turns(),'still waiting');
  await act(async()=>answer());assert.ok(!turns()&&!button().props.disabled);
  await p.press('Refresh');await act(async()=>answer());assert.ok(turns(),'a quick answer is seen too');
  await act(()=>new Promise(r=>setTimeout(r,800)));assert.ok(!turns());assert.equal(times,2);
});

// The saved file goes around by email; the log itself may name the person on the page.
test('the incident file has the role, but not the name',()=>{
  const log=row('a');log.user={...log.user,name:'Wanjiku Kamau',role:'Patient',phone:'+254700000101'};
  const file=incidentFile([log]);
  assert.ok(!file.includes('Wanjiku')&&!file.includes('+254'),file);
  assert.deepEqual(JSON.parse(file)[0].user,{id:log.user.id,role:'Patient',device:log.user.device,appVersion:log.user.appVersion});
  assert.equal(JSON.parse(file)[0].errorMessage,log.errorMessage);
});
