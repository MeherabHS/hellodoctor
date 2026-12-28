import React from 'react';
import test,{type TestContext} from 'node:test';
import assert from 'node:assert/strict';
import {act,create,type ReactTestInstance,type ReactTestRenderer} from 'react-test-renderer';
import {DoctorVerification} from '../src/components/people/DoctorVerification';
import {NameChanges} from '../src/components/people/NameChanges';
import {PeerDirectory,PeerRecord,sessionChip} from '../src/components/people/PeerDirectory';
import {PatientRecord} from '../src/components/people/PatientRecord';
import {PeerNavigators} from '../src/components/people/PeerNavigators';
import type {PatientRecordItem} from '../src/data/adminStore';
import {backendPatientToStoreItem,keepOpenedRecord} from '../src/lib/adminProjection';
import {clearSoftReads} from '../src/lib/api';
import {setCurrentLocale} from '../src/lib/i18n/core';
import {executePeerDataRights} from '../src/lib/peopleApi';

// New names to check, bookings that cannot take place, and deleting a Peer
// Navigator's account (product owner, 2026-12-28).
type Node=string|ReactTestInstance;
const words=(n:Node):string=>typeof n==='string'?n:n.children.map(words).join('');
const page=(v:ReactTestRenderer)=>words(v.root);
const flush=()=>act(async()=>{for(let i=0;i<8;i++)await new Promise(r=>setImmediate(r));});
const button=(v:ReactTestRenderer,label:string)=>v.root.findAllByType('button').find(b=>words(b).trim()===label);
const click=async(n:ReactTestInstance|undefined)=>{assert.ok(n,'the button is there');await act(async()=>{n.props.onClick({stopPropagation(){}});});await flush();};
const dialog=(v:ReactTestRenderer)=>v.root.findAllByProps({role:'dialog'})[0];
const write=(v:ReactTestRenderer,value:string)=>act(async()=>{v.root.findByType('textarea').props.onChange({target:{value}});});
const send=async(v:ReactTestRenderer)=>{await act(async()=>{await dialog(v).findByType('form').props.onSubmit({preventDefault(){}});});await flush();};
const render=async(t:TestContext,node:React.ReactElement)=>{let v!:ReactTestRenderer;await act(async()=>{v=create(node);});t.after(()=>act(()=>v.unmount()));await flush();return v;};

const doctor=(status='VERIFIED')=>({id:'d1',user_id:'u1',full_name:'Dr. Achieng One',license_number:'KMPDC-1',license_authority:'KMPDC',license_country:'KE',primary_specialty:'Cardiology',experience_years:8,current_hospital:'City Hospital',residential_address:'Nairobi',verified_phone:'+254700000000',qualifications:['MBChB'],is_on_duty:false,is_verified:status==='VERIFIED',professional_verification_status:status,consultations_count:3});
const peer={id:'p1',full_name:'Grace Wanjiku',email:'p1@example.test',phone_number:'+254700000000',county:'Nairobi',organization:null,approval_status:'APPROVED',approval_note:null,reviewed_at:null,created_at:'2026-12-01T08:00:00Z'};
const waiting=(id:string,role:string,profile:string,from:string,to:string)=>({id,role,profile_id:profile,old_name:from,new_name:to,created_at:'2026-12-27T22:30:00Z'});
const NAMES=[waiting('n1','DOCTOR','d1','Dr. Achieng One','Dr. Achieng One Mwangi'),waiting('n2','PEER','p1','Grace Wanjiku','Grace Wanjiku Njeri')];
const booking=(n:number)=>({appointment_id:`a${n}`,appointment_number:`APT-${n}`,patient_id:`q${n}`,patient_name:`Patient ${n}`,modality:'VIDEO',status:'CONFIRMED',start_time:`2026-12-2${n}T07:30:00Z`,end_time:`2026-12-2${n}T07:45:00Z`});
const refusal=(message:string)=>new Response(JSON.stringify({success:false,error:{code:'CONFLICT',message}}),{status:409});

function serve(t:TestContext,{status,names=NAMES,answer}:{status?:string;names?:typeof NAMES|null;answer?:()=>Response|undefined}={}){
  clearSoftReads();
  const state={names,asked:[] as string[],sent:[] as {path:string;body:unknown}[]};
  t.mock.method(globalThis,'fetch',async(input:string,init?:RequestInit)=>{
    const path=String(input).replace('/api/proxy','').replace(/\?.*$/,'');
    const ok=(data:unknown)=>new Response(JSON.stringify({success:true,data}));
    if(init?.method==='POST'){
      state.sent.push({path,body:JSON.parse(String(init.body))});
      const other=answer?.();if(other)return other;
      const name=path.match(/^\/admin\/name-changes\/(\w+)\/decide$/)?.[1];
      if(name)state.names=state.names!.filter(n=>n.id!==name);
      return ok({});
    }
    state.asked.push(path);
    if(path==='/admin/name-changes')return state.names?ok(state.names):new Response('{}',{status:500});
    if(path==='/admin/doctors')return ok([doctor(status)]);
    if(path.endsWith('/dossier'))return ok({...doctor(status),encounters:[],disciplinary_warnings:[],date_of_birth:null,open_bookings:[booking(8),booking(9)]});
    if(path.endsWith('/history'))return ok({sessions:[],status_history:[]});
    return ok(path==='/admin/peers'||path==='/admin/peer-directory'?[peer]:[]);
  });
  return state;
}

test('a doctor\'s new name is shown beside the old one and accepted',async t=>{
  const s=serve(t);let changed=0;
  const v=await render(t,<DoctorVerification queue={[]} busy={false} onDecide={async()=>false} onStandingChanged={()=>{changed++;}}/>);
  const text=page(v);
  assert.ok(text.includes('New names to check (1)'),'the Peer Navigator\'s name is on the other page');
  assert.ok(text.includes('Dr. Achieng One Mwangi')&&!text.includes('Grace Wanjiku Njeri'));
  assert.ok(text.includes('KMPDC-1'),'the number to look up in the register');
  assert.ok(text.includes('Dec 28, 2026'),'the day in Kenya');
  assert.ok(text.includes('Patients see the old name until you accept.'));
  await click(button(v,'Accept'));
  assert.deepEqual(s.sent,[{path:'/admin/name-changes/n1/decide',body:{decision:'APPROVE',note:''}}]);
  assert.ok(!page(v).includes('New names to check'),'nothing waits any more');
  assert.equal(changed,1);
});

test('keeping the old name needs a reason, which the doctor reads',async t=>{
  const s=serve(t);let decided=0;
  const v=await render(t,<NameChanges role="DOCTOR" onDecided={()=>{decided++;}}/>);
  await click(button(v,'Keep the old name'));
  const asked=words(dialog(v));
  assert.ok(asked.includes('Dr. Achieng One → Dr. Achieng One Mwangi'));
  for(const line of ['Patients go on seeing the old name.','The doctor is told, with your reason.','They can ask again.','Reason (the doctor reads it)'])assert.ok(asked.includes(line),line);
  await write(v,'   ');await send(v);
  assert.equal(s.sent.length,0,'spaces are no reason');
  await write(v,' Not in the register. ');await send(v);
  assert.deepEqual(s.sent,[{path:'/admin/name-changes/n1/decide',body:{decision:'REJECT',note:'Not in the register.'}}]);
  assert.equal(dialog(v),undefined);assert.equal(decided,1);
  assert.ok(!page(v).includes('Mwangi'));
});

test('a Peer Navigator\'s new name has its own words and no register',async t=>{
  serve(t);const v=await render(t,<PeerNavigators/>);const text=page(v);
  assert.ok(text.includes('New names to check (1)')&&text.includes('Grace Wanjiku Njeri'));
  assert.ok(!text.includes('Dr. Achieng One')&&!text.includes('KMPDC'));
  await click(button(v,'Keep the old name'));
  assert.ok(words(dialog(v)).includes('The Peer Navigator is told, with your reason.'));
  await click(button(v,'Cancel'));
  assert.equal(dialog(v),undefined);
});

test('a name another Admin decided first says so and leaves the list',async t=>{
  const s=serve(t,{answer:()=>{s.names=[];return refusal('This name change is no longer waiting for a decision.');}});
  const v=await render(t,<NameChanges role="DOCTOR" onDecided={()=>assert.fail('nothing was decided here')}/>);
  await click(button(v,'Accept'));
  assert.equal(words(v.root.findByProps({role:'alert'})),'This name change is no longer waiting for a decision.');
  assert.ok(!page(v).includes('Mwangi')&&!v.root.findAllByType('table').length);
});

test('no waiting name shows nothing; a failed load can be tried again',async t=>{
  const none=serve(t,{names:[]});
  const v=await render(t,<NameChanges role="DOCTOR" onDecided={()=>{}}/>);
  assert.equal(v.toJSON(),null);assert.deepEqual(none.asked,['/admin/name-changes']);
  t.mock.reset();
  const s=serve(t,{names:null});
  const failed=await render(t,<NameChanges role="DOCTOR" onDecided={()=>{}}/>);
  assert.ok(page(failed).includes('The new names to check could not be loaded.'));
  s.names=NAMES;await click(failed.root.findAllByType('button')[0]);
  assert.ok(page(failed).includes('Dr. Achieng One Mwangi'));
});

test('a withdrawn doctor\'s booking is cancelled with a reason of eight characters',async t=>{
  const s=serve(t,{status:'REVOKED',names:[]});
  const v=await render(t,<DoctorVerification queue={[]} busy={false} focusId="d1" onDecide={async()=>false}/>);
  assert.ok(page(v).includes('2 consultations are still booked')&&page(v).includes('A patient is told as soon as you cancel.'));
  await click(button(v,'Cancel booking'));
  const asked=words(dialog(v));
  assert.ok(asked.includes('Cancel this booking?')&&asked.includes('Patient 8')&&asked.includes('APT-8')&&asked.includes('10:30'),'which one, in Kenya time');
  assert.ok(asked.includes('The patient does not see it.'));
  await click(button(v,'Go back'));
  assert.equal(dialog(v),undefined);assert.equal(s.sent.length,0);

  await click(button(v,'Cancel booking'));
  await write(v,'Expired');await send(v);
  assert.equal(words(v.root.findByProps({role:'alert'})),'Write at least 8 characters.');assert.equal(s.sent.length,0);
  await write(v,'Licence expired.');await send(v);
  assert.deepEqual(s.sent,[{path:'/admin/appointments/a8/cancel',body:{reason:'Licence expired.'}}]);
  assert.equal(dialog(v),undefined);
  assert.ok(!page(v).includes('Patient 8')&&page(v).includes('Patient 9')&&page(v).includes('1 patient is still booked'));
});

test('a refused cancellation keeps the booking, the reason and says why',async t=>{
  serve(t,{status:'REVOKED',names:[],answer:()=>refusal('Only a consultation that has not started yet can be cancelled.')});
  const v=await render(t,<DoctorVerification queue={[]} busy={false} focusId="d1" onDecide={async()=>false}/>);
  await click(button(v,'Cancel booking'));await write(v,'Licence expired.');await send(v);
  assert.equal(words(v.root.findByProps({role:'alert'})),'Only a consultation that has not started yet can be cancelled.');
  assert.equal(v.root.findByType('textarea').props.value,'Licence expired.');
  assert.ok(page(v).includes('2 consultations are still booked'));
});

test('the withdrawal form of a verified doctor cancels nothing by itself',async t=>{
  serve(t,{names:[]});
  const v=await render(t,<DoctorVerification queue={[]} busy={false} focusId="d1" onDecide={async()=>false}/>);
  await click(button(v,'Withdraw verification'));
  assert.ok(page(v).includes('2 consultations are still booked')&&page(v).includes('the patients are not told automatically'));
  assert.equal(button(v,'Cancel booking'),undefined);
});

test('a Peer Navigator\'s record offers the deletion; the record closes only when it was taken on',async t=>{
  const s=serve(t);const erased:string[]=[];let taken=false;
  const v=await render(t,<PeerDirectory onErase={async(id,name)=>{erased.push(`${id} ${name}`);if(taken)await executePeerDataRights(id,'Asked to be deleted.');return taken;}}/>);
  const open=()=>click(v.root.findAllByProps({className:'admin-clickable-row'})[0]);
  await open();await click(button(v,'Erase / anonymize'));
  assert.deepEqual(erased,['p1 Grace Wanjiku']);
  assert.ok(page(v).includes('Back to Peer Directory'),'not deleted: the record stays');
  const loads=s.asked.filter(p=>p==='/admin/peer-directory').length;
  taken=true;await click(button(v,'Erase / anonymize'));
  assert.ok(!page(v).includes('Back to Peer Directory'));
  assert.deepEqual(s.sent,[{path:'/admin/peers/p1/data-rights/erase',body:{reason:'Asked to be deleted.'}}]);
  assert.ok(s.asked.filter(p=>p==='/admin/peer-directory').length>loads,'the list is read again');
});

const patientRecord=(more:Partial<PatientRecordItem>={}):PatientRecordItem=>({key:'q8',backendId:'q8',userId:'u8',name:'Amina Otieno',id:'PAT-8',chatActive:false,avatar:'',bgColor:'',meta:'',cohort:'',labs:'',category:'',encounters:[],accountActive:false,openBookings:2,
  bookings:[{...booking(8),doctor_name:'Dr. Baraka Two'},{...booking(9),patient_name:'Juma Otieno',doctor_name:'Dr. Chausiku Three'}],...more});
const nothing=()=>{};

test('a switched-off patient\'s bookings are listed with their doctors and cancelled one by one',async t=>{
  const s=serve(t);let again=0;
  const v=await render(t,<PatientRecord patient={patientRecord()} onBack={nothing} onExport={nothing} onErase={nothing} onRetry={()=>{again++;}} busy={false} loadPeerSessions={async()=>[]}/>);
  const text=page(v);
  assert.ok(text.includes('Booked consultations')&&text.includes('2 consultations are still booked.')&&text.includes('The doctor is told as soon as you cancel.'));
  assert.ok(text.includes('Dr. Baraka Two')&&!text.includes('Dr. Baraka Two ·'),'their own booking names the doctor');
  assert.ok(text.includes('Dr. Chausiku Three · Juma Otieno'),'a family member\'s booking names them, too');
  await click(button(v,'Cancel booking'));
  const asked=words(dialog(v));
  assert.ok(asked.includes('Dr. Baraka Two')&&asked.includes('10:30')&&asked.includes('APT-8')&&asked.includes('The patient gets an email.'));
  await write(v,'Misused the service.');await send(v);
  assert.deepEqual(s.sent,[{path:'/admin/appointments/a8/cancel',body:{reason:'Misused the service.'}}]);
  assert.equal(dialog(v),undefined);assert.equal(again,1,'the record is read again');
  assert.ok(!page(v).includes('Dr. Baraka Two')&&page(v).includes('1 consultation is still booked.'));
});

const session=(n:number,more={})=>({request_id:`r${n}`,patient_id:`q${n}aaaaaa`,patient_name:`Patient ${n}`,support_type:'CALL' as const,status:'ACCEPTED' as const,start_time:`2099-12-2${n}T07:30:00Z`,end_time:`2099-12-2${n}T07:40:00Z`,requested_at:'2026-12-20T07:00:00Z',decided_at:'2026-12-20T08:00:00Z',completed_at:null,cancelled_at:null,messages:0,call_started_at:null,call_ended_at:null,...more});

test('the booked sessions of a suspended Peer Navigator are cancelled one by one',async t=>{
  const s=serve(t);const opened:string[]=[];let reads=0;
  // Newest first, as the server sends them; one is over, one was never answered.
  let sessions:ReturnType<typeof session>[]=[session(9),session(8),session(7,{start_time:'2026-12-01T07:30:00Z',end_time:'2026-12-01T07:40:00Z'}),session(6,{status:'PENDING',decided_at:null})];
  const load=async()=>{reads++;return {sessions,status_history:[]};};
  const row={...peer,approval_status:'SUSPENDED' as const};
  const v=await render(t,<PeerRecord peer={row} onBack={nothing} onOpenPatient={id=>opened.push(id)} load={load}/>);
  assert.ok(page(v).includes('Booked support sessions')&&page(v).includes('2 sessions are still booked with this Peer Navigator.'));
  await click(button(v,'Patient 8'));assert.deepEqual(opened,['q8aaaaaa'],'opens the patient');
  await click(button(v,'Cancel booking'));
  const asked=words(dialog(v));
  assert.ok(asked.includes('Patient 8')&&asked.includes('10:30')&&asked.includes('#PT-Q8AAA')&&asked.includes('can choose another time or Peer Navigator.'));
  await write(v,'Too few');await send(v);assert.equal(s.sent.length,0,'eight characters');
  sessions=[session(9),session(8,{status:'CANCELLED',cancelled_at:'2026-12-28T08:00:00Z'})];
  await write(v,'No longer with us.');await send(v);
  assert.deepEqual(s.sent,[{path:'/admin/peer-sessions/r8/cancel',body:{reason:'No longer with us.'}}]);
  assert.equal(dialog(v),undefined);assert.equal(reads,2,'the record is read again');
  assert.ok(page(v).includes('1 session is still booked with this Peer Navigator.')&&page(v).includes('Cancelled by an Admin'));
});

test('an approved Peer Navigator\'s sessions are not offered for cancelling',async t=>{
  serve(t);
  const v=await render(t,<PeerRecord peer={{...peer,approval_status:'APPROVED'}} onBack={nothing} load={async()=>({sessions:[session(8)],status_history:[]})}/>);
  assert.ok(page(v).includes('Patient 8')&&!page(v).includes('Booked support sessions')&&!button(v,'Cancel booking'));
});

test('a cancelled session says who cancelled it, where that is known',()=>{
  const at={status:'CANCELLED' as const,start_time:'2026-12-20T07:30:00Z'};
  assert.equal(sessionChip({...at,decided_at:null}).label,'Cancelled by patient');
  assert.equal(sessionChip({...at,decided_at:'2026-12-19T07:30:00Z'}).label,'Cancelled by an Admin');
  assert.equal(sessionChip(at).label,'Cancelled');
});

test('bookings are only listed while the account is off, and only when there are some',async t=>{
  serve(t);
  const off:Partial<PatientRecordItem>[]=[{accountActive:true},{accountActive:null},{accountActive:undefined},{bookings:[]},{bookings:undefined}];
  for(const more of off){
    const v=await render(t,<PatientRecord patient={patientRecord(more)} onBack={nothing} onExport={nothing} onErase={nothing} busy={false} loadPeerSessions={async()=>[]}/>);
    assert.ok(!page(v).includes('Booked consultations')&&!button(v,'Cancel booking'),JSON.stringify(more));
  }
});

test('the 30-second refresh of the list keeps the bookings of the opened record',()=>{
  const row={id:'q8',user_id:'u8',full_name:'Amina Otieno',created_at:'2026-12-01T08:00:00Z'};
  const opened=backendPatientToStoreItem({...row,encounters:[],vault_records:[],account_active:false,open_bookings_count:1,open_bookings:[booking(8)]},0);
  const after=keepOpenedRecord(backendPatientToStoreItem({...row,full_name:'Amina A. Otieno'},0),opened);
  assert.equal(after.name,'Amina A. Otieno','the list is newer');
  assert.deepEqual([after.accountActive,after.openBookings,after.bookings],[false,1,[booking(8)]]);
  assert.equal(keepOpenedRecord(backendPatientToStoreItem(row,0)).bookings,undefined,'never opened');
});

test('the new cards are in Swahili, too',async t=>{
  setCurrentLocale('sw');t.after(()=>setCurrentLocale('en'));
  serve(t);const v=await render(t,<NameChanges role="DOCTOR" onDecided={()=>{}}/>);
  assert.ok(page(v).includes('Majina mapya ya kukagua (1)'));
  await click(button(v,'Baki na jina la zamani'));
  assert.ok(words(dialog(v)).includes('Daktari anaarifiwa, pamoja na sababu yako.'));
});
