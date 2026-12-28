import React from 'react';
import test from 'node:test';
import assert from 'node:assert/strict';
import {act,create,type ReactTestRenderer} from 'react-test-renderer';
import {PatientsDirectory} from '../src/components/people/PatientsDirectory';
import {clearSoftReads} from '../src/lib/api';
import {directoryPart,typingPause} from './directory-server';

// AW-11 (bug audit 2026-12-22): the header search did nothing on Patients.
const patient=(n:number,name:string)=>({id:`0000${n}000-0000-4000-8000-000000000001`,user_id:`u${n}`,full_name:name,date_of_birth:'2001-01-01',gender:'FEMALE',consultations_count:0,video_count:0,chat_count:0,last_consult_at:null,created_at:'2026-11-01T08:00:00Z'});
const patients=[patient(1,'Amina Otieno'),patient(2,'Brian Kiptoo')];
test('the header search narrows the patient list, together with the page\'s own search',async()=>{
  const before=globalThis.fetch;const asked:string[]=[];clearSoftReads();
  globalThis.fetch=async url=>{asked.push(new URL(String(url),'http://admin.test').searchParams.get('q')??'');return new Response(JSON.stringify({success:true,data:directoryPart(String(url),'patients',patients)}));};
  let v:ReactTestRenderer|undefined;const shown=()=>JSON.stringify(v!.toJSON());
  const page=(topSearch?:string)=><PatientsDirectory onOpen={()=>{}} topSearch={topSearch}/>;
  try{
    await act(async()=>{v=create(page());});await act(typingPause);
    assert.ok(shown().includes('Amina Otieno')&&shown().includes('Brian Kiptoo'));
    // Letters typed quickly are one question to the server.
    for(const letters of ['b','br','brian'])await act(async()=>{v!.update(page(letters));});
    await act(typingPause);
    assert.ok(shown().includes('Brian Kiptoo')&&!shown().includes('Amina Otieno'));
    await act(async()=>{v!.root.findByProps({type:'search'}).props.onChange({target:{value:'kiptoo'}});});await act(typingPause);
    assert.deepEqual(asked,['','brian','brian kiptoo']);
  }finally{await act(async()=>v?.unmount());globalThis.fetch=before;}
});
