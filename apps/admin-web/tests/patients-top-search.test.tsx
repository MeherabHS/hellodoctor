import React from 'react';
import test from 'node:test';
import assert from 'node:assert/strict';
import {act,create,type ReactTestRenderer} from 'react-test-renderer';
import {PatientsDirectory} from '../src/components/people/PatientsDirectory';
import type {PatientRecordItem} from '../src/data/adminStore';

// AW-11 (bug audit 2026-12-22): the header search did nothing on Patients.
const patient=(n:number,name:string)=>({key:`k${n}`,backendId:`0b1c2d3e-0000-4000-8000-00000000000${n}`,id:`#PT-0000${n}`,name,chatActive:false,avatar:'',bgColor:'',meta:'',cohort:'',labs:'',category:'',
  dateOfBirth:'2001-01-01',gender:'FEMALE',consultationsCount:0,videoVisits:0,chatSessions:0,registeredAt:'2026-11-01T08:00:00Z',lastConsultAt:null,visits:[],vaultRecords:[]}) as unknown as PatientRecordItem;
const patients=[patient(1,'Amina Otieno'),patient(2,'Brian Kiptoo')];
async function shown(topSearch?:string){
  let v:ReactTestRenderer|undefined;
  await act(async()=>{v=create(<PatientsDirectory patients={patients} onOpen={()=>{}} topSearch={topSearch}/>);});
  const t=JSON.stringify(v!.toJSON());v!.unmount();return t;
}
test('the header search narrows the patient list',async()=>{
  const all=await shown();
  assert.ok(all.includes('Amina Otieno')&&all.includes('Brian Kiptoo'));
  const one=await shown('brian');
  assert.ok(one.includes('Brian Kiptoo')&&!one.includes('Amina Otieno'));
});
