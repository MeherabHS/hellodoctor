import React from 'react';
import test,{type TestContext} from 'node:test';
import assert from 'node:assert/strict';
import {act,create,type ReactTestInstance,type ReactTestRenderer} from 'react-test-renderer';
import {DoctorVerification} from '../src/components/people/DoctorVerification';
import {clearSoftReads} from '../src/lib/api';
import {setCurrentLocale} from '../src/lib/i18n/core';

// Withdrawing a verified doctor and putting them back (product owner, 2026-12-27).
type Node=string|ReactTestInstance;
const words=(n:Node):string=>typeof n==='string'?n:n.children.map(words).join('');
const flush=()=>act(async()=>{for(let i=0;i<6;i++)await new Promise(r=>setImmediate(r));});
const button=(v:ReactTestRenderer,label:string)=>v.root.findAllByType('button').find(b=>words(b).includes(label));
const click=async(n:ReactTestInstance|undefined)=>{assert.ok(n,'the button is there');await act(async()=>{n.props.onClick({stopPropagation(){}});});await flush();};
const page=(v:ReactTestRenderer)=>words(v.root);
const booking=(n:number)=>({appointment_id:`a${n}`,appointment_number:`APT-${n}`,patient_id:`p${n}`,patient_name:`Patient ${n}`,modality:n%2?'VIDEO':'CHAT',status:'CONFIRMED',start_time:`2026-12-2${n}T07:30:00Z`,end_time:`2026-12-2${n}T07:45:00Z`});

function serve(t:TestContext,{status='VERIFIED',bookings=[booking(8)] as unknown[]|undefined,refuse}:{status?:string;bookings?:unknown[];refuse?:string}={}){
  clearSoftReads();
  const doctor={id:'d1',user_id:'u1',full_name:'Dr. Achieng One',license_number:'KMPDC-1',license_authority:'KMPDC',license_country:'KE',primary_specialty:'Cardiology',experience_years:8,current_hospital:'City Hospital',residential_address:'Nairobi',verified_phone:'+254700000000',qualifications:['MBChB'],is_on_duty:true,is_verified:status==='VERIFIED',professional_verification_status:status,consultations_count:3};
  const posts:{path:string;body:unknown}[]=[];
  t.mock.method(globalThis,'fetch',async(input:string,init?:RequestInit)=>{
    const path=String(input).replace('/api/proxy','').replace(/\?.*$/,'');
    const ok=(data:unknown)=>new Response(JSON.stringify({success:true,data}));
    if(init?.method==='POST'&&/\/(revoke|reinstate)$/.test(path)){
      posts.push({path,body:JSON.parse(String(init.body))});
      if(refuse)return new Response(JSON.stringify({success:false,error:{code:'CONFLICT',message:refuse}}),{status:409});
      doctor.professional_verification_status=path.endsWith('revoke')?'REVOKED':'VERIFIED';doctor.is_on_duty=false;
      return ok({doctor_id:'d1',professional_verification_status:doctor.professional_verification_status,open_bookings:bookings});
    }
    if(path==='/admin/doctors')return ok([{...doctor}]);
    if(path.endsWith('/dossier'))return ok({...doctor,encounters:[],disciplinary_warnings:[],date_of_birth:null,open_bookings:bookings});
    return ok([]);
  });
  return posts;
}
async function open(t:TestContext,props:Partial<React.ComponentProps<typeof DoctorVerification>>={}){
  let view!:ReactTestRenderer;
  await act(async()=>{view=create(<DoctorVerification queue={[]} busy={false} focusId="d1" onDecide={async()=>false} {...props}/>);});
  t.after(()=>act(()=>view.unmount()));
  await flush();return view;
}
const write=(v:ReactTestRenderer,value:string)=>act(async()=>{v.root.findByType('textarea').props.onChange({target:{value}});});

test('a verified doctor is withdrawn with a reason, after seeing who is booked',async t=>{
  const posts=serve(t);const opened:string[]=[];let changed=0;
  const v=await open(t,{onOpenPatient:id=>opened.push(id),onStandingChanged:()=>{changed++;}});
  assert.ok(page(v).includes('Dr. Achieng One'),'the focused doctor is open');
  assert.equal(v.root.findAllByType('textarea').length,0,'nothing to confirm yet');
  await click(button(v,'Withdraw verification'));
  assert.ok(page(v).includes('Withdraw the verification of Dr. Achieng One?'));
  assert.ok(page(v).includes('1 patient is still booked'));
  assert.ok(page(v).includes('the patients are not told automatically'));
  assert.ok(page(v).includes('APT-8')&&page(v).includes('10:30'),'the time is Kenya time');
  await click(button(v,'Patient 8'));assert.deepEqual(opened,['p8']);

  await write(v,'   ');await click(button(v,'Withdraw verification'));
  assert.ok(page(v).includes('Write the reason first.'));assert.equal(posts.length,0);

  await write(v,'  Licence expired. ');await click(button(v,'Withdraw verification'));
  assert.deepEqual(posts,[{path:'/admin/doctors/d1/revoke',body:{reason:'Licence expired.'}}]);
  assert.equal(changed,1);
  assert.ok(page(v).includes('Withdrawn')&&page(v).includes('Reinstate doctor'));
  assert.ok(!button(v,'Withdraw verification')&&!v.root.findAllByType('textarea').length);
  assert.ok(page(v).includes('Patients to contact')&&page(v).includes('Patient 8'),'the booked patients stay on screen');
});

test('a withdrawn doctor is put back',async t=>{
  const posts=serve(t,{status:'REVOKED',bookings:[]});const v=await open(t);
  assert.ok(!page(v).includes('Patients to contact'));
  await click(button(v,'Reinstate doctor'));
  assert.ok(page(v).includes('Reinstate Dr. Achieng One?'));
  assert.ok(!page(v).includes('No patient is booked'),'bookings matter for a withdrawal only');
  await write(v,'Licence renewed.');await click(button(v,'Reinstate doctor'));
  assert.deepEqual(posts,[{path:'/admin/doctors/d1/reinstate',body:{reason:'Licence renewed.'}}]);
  assert.ok(button(v,'Withdraw verification'),'verified again');
});

test('a refused decision says why, keeps the reason and changes nothing',async t=>{
  const posts=serve(t,{refuse:'Only a currently verified Doctor can be revoked.'});const v=await open(t);
  await click(button(v,'Withdraw verification'));await write(v,'Licence expired.');
  await click(button(v,'Withdraw verification'));
  assert.equal(posts.length,1);
  assert.ok(page(v).includes('Only a currently verified Doctor can be revoked.'));
  assert.equal(v.root.findByType('textarea').props.value,'Licence expired.');
  assert.equal(button(v,'Withdraw verification')!.props.disabled,false,'can be tried again');
  await click(button(v,'Cancel'));
  assert.equal(v.root.findAllByType('textarea').length,0);
});

test('unknown bookings are never shown as none',async t=>{
  serve(t,{bookings:undefined});
  const answer=globalThis.fetch;
  t.mock.method(globalThis,'fetch',async(input:string,init?:RequestInit)=>String(input).includes('/dossier')?new Response('nope',{status:500}):answer(input,init));
  const v=await open(t);
  await click(button(v,'Withdraw verification'));
  assert.ok(page(v).includes('The booked patients could not be loaded.'));
  assert.ok(!page(v).includes('No patient is booked'));
});

test('several and no bookings read naturally; withdrawn doctors have a tab; Swahili has its own words',async t=>{
  serve(t,{status:'REVOKED',bookings:[booking(8),booking(9)]});
  const v=await open(t);
  assert.ok(page(v).includes('2 consultations are still booked'));
  await click(button(v,'Back to'));
  await click(v.root.findAll(n=>n.type==='button'&&words(n).startsWith('Withdrawn'))[0]);
  assert.ok(page(v).includes('Dr. Achieng One'));
  setCurrentLocale('sw');t.after(()=>setCurrentLocale('en'));
  const sw=await open(t);
  for(const shown of ['Mrejeshe daktari','Wagonjwa wa kuwasiliana nao','Imeondolewa'])assert.ok(page(sw).includes(shown),shown);
  for(const english of ['Reinstate','Withdrawn','Patients to contact'])assert.ok(!page(sw).includes(english),english);
});
