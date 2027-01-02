import test from 'node:test';
import assert from 'node:assert/strict';
import { arrivedPage, uploadPrescriptionPages } from '../src/lib/rx-upload.ts';
import type { RxPage } from '../src/lib/contracts.ts';
const page=(key:string)=>({key,state:'LOCAL',requestKey:key} as RxPage);
test('partial page failure preserves confirmed pages and retry reuses request key and frozen notes',async()=>{
  const attempts:string[]=[];const states:string[][]=[];
  const first=await uploadPrescriptionPages([page('one'),page('two')],'original',undefined,async p=>{attempts.push(p.requestKey);if(p.key==='two')throw new Error('unavailable');return {id:'server-one'};},rows=>states.push(rows.map(p=>p.state)),()=>true,()=> 'STORAGE_UNAVAILABLE');
  assert.deepEqual(first.map(p=>p.state),['UPLOADED','FAILED']);assert.equal(first[0].documentId,'server-one');
  const retried=await uploadPrescriptionPages(first,'edited after failure','two',async p=>{attempts.push(p.requestKey);assert.equal(p.uploadNotes,'original');return {id:'server-two'};},()=>{},()=>true,String);
  assert.deepEqual(attempts,['one','two','two']);assert.deepEqual(retried.map(p=>p.state),['UPLOADED','UPLOADED']);assert.deepEqual(states[0],['UPLOADING','LOCAL']);
});
// Edge cases 2027-01-01, EC-09: a page whose answer got lost was removed and replaced; the patient had both.
test('a page without a clear answer is unsure; a refused one is not',async()=>{
  const send=async(status:number,sent:boolean)=>(await uploadPrescriptionPages([page('one')],'',undefined,async(_,progress)=>{if(sent)progress(1);throw Object.assign(new Error('x'),{status});},()=>{},()=>true,String))[0].unsure;
  assert.equal(await send(0,true),true);assert.equal(await send(504,true),true);
  assert.equal(await send(0,false),false);assert.equal(await send(422,true),false);
  const again=await uploadPrescriptionPages([{...page('one'),unsure:true}],'',undefined,async()=>{throw Object.assign(new Error('x'),{status:0});},()=>{},()=>true,String);
  assert.equal(again[0].unsure,true,'a later try that never left does not undo it');
});
test('which failed page reached the patient',()=>{
  const lost=(key:string,storedBefore?:string[])=>({...page(key),state:'FAILED',unsure:true,storedBefore} as RxPage);
  const sent=(key:string,documentId:string)=>({...page(key),state:'UPLOADED',documentId} as RxPage);
  const one=lost('one',[]);
  assert.equal(arrivedPage(one,[one],['a']),'a');
  assert.equal(arrivedPage(one,[one],[]),'');
  assert.equal(arrivedPage(one,[one,sent('two','b')],['b']),'');
  assert.equal(arrivedPage(one,[one,lost('two',[])],['a']),null,'one of the two');
  assert.equal(arrivedPage(lost('old',['a']),[lost('old',['a'])],['a']),'');
  assert.equal(arrivedPage(one,[one],undefined),null);
  assert.equal(arrivedPage(lost('x'),[lost('x')],['a']),null,'it may be an older page');
});
test('account boundary during an upload prevents late result and remaining page dispatch',async()=>{
  let active=true;let calls=0;const updates:RxPage[][]=[];
  await assert.rejects(uploadPrescriptionPages([page('one'),page('two')],'',undefined,async()=>{calls++;active=false;return {id:'late'};},rows=>updates.push(rows),()=>active,String),{name:'AbortError'});
  assert.equal(calls,1);assert.equal(updates.length,1);assert.equal(updates[0][0].state,'UPLOADING');
});
test('100% transfer is still UPLOADING until confirmed; failure remains retryable and resets progress',async()=>{
  const updates:RxPage[][]=[];
  const failed=await uploadPrescriptionPages([page('one')],'notes',undefined,async(p,progress)=>{
    progress(0.3);progress(1);
    assert.equal(updates.at(-1)?.[0].state,'UPLOADING');assert.equal(updates.at(-1)?.[0].documentId,undefined);
    throw new Error('storage unavailable');
  },rows=>updates.push(rows),()=>true,String);
  assert.equal(failed[0].state,'FAILED');assert.equal(failed[0].uploadProgress,1);assert.equal(failed[0].documentId,undefined);
  const retried=await uploadPrescriptionPages(failed,'changed','one',async(p,progress)=>{
    assert.equal(p.uploadProgress,null);assert.equal(p.uploadNotes,'notes');assert.equal(p.requestKey,'one');progress(0.5);return {id:'confirmed'};
  },()=>{},()=>true,String);
  assert.equal(retried[0].state,'UPLOADED');assert.equal(retried[0].uploadProgress,1);
});
test('late progress across an account boundary cannot update another Doctor state',async()=>{
  let active=true;let count=0;
  await assert.rejects(uploadPrescriptionPages([page('one')],'',undefined,async(p,progress)=>{
    active=false;progress(0.75);return {id:'late'};
  },()=>count++,()=>active,String),{name:'AbortError'});
  assert.equal(count,1);
});
