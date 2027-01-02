import React from 'react';
import test,{type TestContext} from 'node:test';
import assert from 'node:assert/strict';
import {act,create,type ReactTestInstance,type ReactTestRenderer} from 'react-test-renderer';
import {ActivityLogPage} from '../src/components/team/ActivityLogPage';
import {clearAdminRuntime,clearSoftReads} from '../src/lib/api';
import {setCurrentLocale} from '../src/lib/i18n/core';

const words=(n:ReactTestInstance|string):string=>typeof n==='string'?n:n.children.map(words).join('');
const START=Date.parse('2027-01-02T12:00:00Z');
const at=(n:number)=>new Date(START+n*1000).toISOString();

/** A log with `size` events, one each second, that can grow while it is read. */
async function open(t:TestContext,size:number){
  setCurrentLocale('en');clearAdminRuntime();const asked:string[]=[];let wait:Promise<void>|null=null;
  const g=globalThis as {document?:unknown};const had=g.document;g.document={visibilityState:'visible'};t.after(()=>{g.document=had;});
  t.mock.timers.enable({apis:['setInterval','Date'],now:START+size*1000});
  t.mock.method(globalThis,'fetch',async(url:string)=>{
    const q=new URLSearchParams(String(url).split('?')[1]);const before=q.get('before');asked.push(before?`before ${(Date.parse(before)-START)/1000}`:'newest');
    const all=Array.from({length:size},(_,i)=>size-i).filter(n=>!before||at(n)<before);const rows=all.slice(0,Number(q.get('limit')));
    const data={items:rows.map(n=>({id:`e${n}`,at:at(n),actor_role:'PATIENT',actor_email:null,is_you:false,action:'SESSION_REVOKED',resource_type:'AUTH_SESSION',resource_id:`e${n}`,result:'SUCCESS'})),next_before:all.length>rows.length?at(rows.at(-1)!):null};
    if(before&&wait)await wait;
    return new Response(JSON.stringify({success:true,data}));
  });
  let v!:ReactTestRenderer;await act(async()=>{v=create(<ActivityLogPage/>);});t.after(()=>act(()=>v.unmount()));
  const find=(label:string)=>v.root.findAllByType('button').find(b=>b.props['aria-label']===label||words(b).trim()===label)!;
  return {asked,find,text:()=>words(v.root),
    press:(label:string)=>act(async()=>{find(label).props.onClick();}),
    rows:()=>{const ids=v.root.findAllByProps({className:'afya-stat-note afya-mono'}).map(words);return ids.length?`${ids[0]}-${ids.at(-1)}`:'';},
    grow:(by:number)=>{size+=by;},tick:()=>act(async()=>{clearSoftReads();t.mock.timers.tick(10_000);}),hold:(p:Promise<void>|null)=>{wait=p;}};
}

test('the Activity Log has pages of 20; an older page is read once and not again every 10 s',async t=>{
  const p=await open(t,70);
  assert.equal(p.rows(),'e70-e51');assert.ok(p.text().includes('Showing 1–20'));assert.equal(p.find('3'),undefined,'only pages that are known to exist');
  await p.press('Next page');assert.equal(p.rows(),'e50-e31');assert.ok(p.text().includes('Showing 21–40')&&p.text().includes('Page 1 refreshes by itself'));
  await p.press('3');assert.equal(p.rows(),'e30-e11');
  const n=p.asked.length;await p.tick();await p.tick();assert.equal(p.asked.length,n,'nothing is asked while an older page is open');
  await p.press('Next page');assert.equal(p.rows(),'e10-e1');assert.ok(p.text().includes('Showing 61–70'));assert.equal(p.find('Next page').props.disabled,true);
  await p.press('2');assert.equal(p.rows(),'e50-e31');assert.equal(p.asked.length,n+1,'pages that were seen ask nothing');
  await p.press('1');assert.equal(p.rows(),'e70-e51');assert.equal(p.asked.length,n+2,'the first page is live again');
});

test('no event is lost between two pages while the log grows',async t=>{
  const p=await open(t,70);await p.press('Next page');await p.press('Previous page');
  p.grow(5);await p.tick();assert.equal(p.rows(),'e75-e56');
  await p.press('Next page');assert.equal(p.rows(),'e55-e36');
  // Five more arrive on page 1 while page 2 is on its way: it is asked again from the new end.
  await p.press('Previous page');p.grow(5);await p.tick();let go=()=>{};p.hold(new Promise(r=>{go=r;}));
  await p.press('Next page');p.grow(5);await p.tick();assert.equal(p.rows(),'e85-e66');
  p.hold(null);await act(async()=>go());await act(()=>new Promise(r=>setTimeout(r,20)));assert.equal(p.rows(),'e65-e46');
});

test('the last hour is never said to be less than it is, and Refresh leads to the newest events',async t=>{
  const p=await open(t,70);assert.ok(p.text().includes('20+In the last hour'));
  await p.press('Next page');p.grow(3);clearSoftReads();await p.press('Refresh');assert.equal(p.rows(),'e73-e54');
});

test('a short log has one page and its own count of the last hour',async t=>{
  const few=await open(t,7);assert.ok(few.text().includes('7In the last hour'));assert.equal(few.find('Next page').props.disabled,true);
});
