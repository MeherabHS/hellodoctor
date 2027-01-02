import React from 'react';
import test,{type TestContext} from 'node:test';
import assert from 'node:assert/strict';
import Module from 'node:module';
import {act,create,type ReactTestInstance,type ReactTestRenderer} from 'react-test-renderer';
import {DoctorVerification} from '../src/components/people/DoctorVerification';
import {directoryPart} from './directory-server';
import {PeerDirectory,PeerRecord} from '../src/components/people/PeerDirectory';
import {PeerDetail,PeerNavigators} from '../src/components/people/PeerNavigators';
import {birthDateText} from '../src/components/people/birthDate';
import {clearSoftReads,type AdminPeerDirectoryRow,type AdminPeerHistory,type PendingDoctorVerification} from '../src/lib/api';
import {backendDocToStoreItem} from '../src/lib/adminProjection';
import {setCurrentLocale} from '../src/lib/i18n/core';

// The date of birth of a Doctor or a Peer Navigator (product owner, 2026-12-26):
// on the four places an Admin opens one person, and nowhere else.
const NOW=Date.parse('2026-12-26T09:00:00Z');
type Node=string|ReactTestInstance;
const words=(n:Node):string=>typeof n==='string'?n:n.children.map(words).join('');
const flush=()=>act(async()=>{for(let i=0;i<5;i++)await new Promise(r=>setImmediate(r));});
/** What the page shows beside "Date of birth", or null when it has no such field. */
function shown(v:ReactTestRenderer):string|null{
  const label=v.root.findAll(n=>(n.type==='dt'||n.type==='span')&&/^Date of birth:?$/.test(words(n)))[0];
  return label?words(label.parent!).replace(/^Date of birth:?/,'').trim():null;
}
const button=(v:ReactTestRenderer,label:string)=>v.root.findAllByType('button').find(b=>words(b).includes(label)||b.props['aria-label']===label)!;
const click=async(n:ReactTestInstance)=>{await act(async()=>{n.props.onClick({stopPropagation(){}});});await flush();};
const openPerson=(v:ReactTestRenderer,name:string)=>click(v.root.findAllByProps({className:'admin-clickable-row'}).find(r=>words(r).includes(name))!);

const doctor=(id:string,name:string,status:string)=>({id,user_id:`u-${id}`,full_name:name,license_number:`KMPDC-${id}`,license_authority:'KMPDC',license_country:'KE',primary_specialty:'Cardiology',experience_years:8,current_hospital:'City Hospital',residential_address:'Nairobi',verified_phone:'+254700000000',qualifications:['MBChB'],is_on_duty:false,is_verified:status==='VERIFIED',professional_verification_status:status,consultations_count:0,created_at:'2026-12-20T08:00:00Z'});
const peer=(id:string,name:string,status='PENDING')=>({id,full_name:name,email:`${id}@example.test`,phone_number:'+254700000000',county:'Nairobi',organization:null,approval_status:status,approval_note:null,reviewed_at:null,created_at:'2026-12-20T08:00:00Z'});

/** A server for two people, `a1` and `b2`; the test answers each single-person request by hand. */
function serve(t:TestContext,doctorStatus='VERIFIED'){
  clearSoftReads();
  t.mock.timers.enable({apis:['Date'],now:NOW});
  const urls:string[]=[];const waiting=new Map<string,(r:Response)=>void>();
  const doctors=[doctor('a1','Dr. Achieng One',doctorStatus),doctor('b2','Dr. Barasa Two',doctorStatus)];
  const peers=[peer('a1','Achieng One'),peer('b2','Barasa Two')];
  const body=(path:string,url:string):unknown=>path==='/admin/doctors'?doctors:path==='/admin/peers/page'?directoryPart(url,'people',peers,{all:2,pending:2,approved:0,rejected:0,suspended:0})
    :path==='/admin/doctor-directory'?directoryPart(url,'doctors',doctors):path==='/admin/peer-directory/page'?directoryPart(url,'peers',peers)
    :path==='/admin/system-errors'?{items:[]}:path==='/admin/command/telemetry'?{active_specialists:0,completed_today:0,active_sessions_count:0,active_streams:[]}:path==='/admin/overview'?{}:path==='/admin/me'?{email:'admin@example.test',created_at:'2026-01-01T00:00:00Z'}:[];
  t.mock.method(globalThis,'fetch',async(input:string,init?:RequestInit)=>{
    const path=String(input).replace('/api/proxy','').replace(/\?.*$/,'');urls.push(`${init?.method??'GET'} ${path}`);
    const one=path.match(/^\/admin\/(?:doctors|peers)\/(\w+)\/(?:dossier|history)$/);
    if(one)return new Promise<Response>(resolve=>waiting.set(one[1],resolve));
    return new Response(JSON.stringify({success:true,data:body(path,String(input))}));
  });
  // A failed test must not keep one of the app's two admin request slots from the next test.
  t.after(async()=>{for(const send of waiting.values())send(new Response('nope',{status:500}));await flush();});
  /** `extra` is what the server adds to an otherwise empty record. */
  const answer=async(id:string,extra:object)=>{const send=waiting.get(id);assert.ok(send,`a request for ${id} is waiting`);waiting.delete(id);
    send(new Response(JSON.stringify({success:true,data:{...doctors.find(d=>d.id===id),encounters:[],disciplinary_warnings:[],sessions:[],status_history:[],...extra}})));await flush();};
  const fail=async(id:string)=>{waiting.get(id)!(new Response('nope',{status:500}));waiting.delete(id);await flush();};
  return {urls,answer,fail,singles:()=>urls.filter(u=>/\/admin\/(doctors|peers)\/\w+\/(dossier|history)$/.test(u)),doctors};
}

/** Just enough browser for the whole portal page; `later` holds its polling timers. */
function browser(t:TestContext){
  const names=['window','document','navigator'] as const;
  const before=names.map(n=>Object.getOwnPropertyDescriptor(globalThis,n));
  const page:{view?:ReactTestRenderer}={};const later:{run:()=>void;ms:number}[]=[];const stored:string[]=[];
  const events={addEventListener(){},removeEventListener(){}};
  const values={
    window:{...events,localStorage:{getItem:()=>null,setItem:(k:string,v:string)=>{stored.push(k+v);}},location:{origin:'https://admin.test',href:'https://admin.test/'},history:{length:1,state:null},matchMedia:()=>({matches:false,...events}),
      setTimeout:(run:()=>void,ms:number)=>{later.push({run,ms});return later.length;},clearTimeout(id:number){if(later[id-1])later[id-1].ms=-1;}},
    document:{...events,visibilityState:'visible',documentElement:{dataset:{}}},
    navigator:{onLine:true},
  };
  for(const n of names)Object.defineProperty(globalThis,n,{value:values[n],configurable:true,writable:true});
  // Unmounted first, also when a test failed: its timers would keep the process alive.
  t.after(()=>{act(()=>page.view?.unmount());names.forEach((n,i)=>{if(before[i])Object.defineProperty(globalThis,n,before[i]!);else delete (globalThis as Record<string,unknown>)[n];});});
  return Object.assign(page,{stored,poll:async()=>{for(const l of later.filter(x=>x.ms===30000)){l.ms=-1;l.run();}await flush();}});
}

/** The whole portal page, opened on the Doctors Directory. Its style sheets are not needed here (Node cannot read them). */
async function portal(t:TestContext){
  (Module as unknown as {_extensions:Record<string,()=>void>})._extensions['.css']=()=>{};
  const {default:AdminPortalPage}=await import('../src/app/page');
  const page=browser(t);const v=page.view=await render(<AdminPortalPage/>);
  await click(v.root.findByProps({'aria-controls':'adminNavGroup-people'}));await click(v.root.findByProps({id:'adminNav-doctors'}));
  return {...page,v};
}
interface Place{name:string;back:string;status?:string;mount:(t:TestContext,s:ReturnType<typeof serve>)=>Promise<ReactTestRenderer>;request:string;decide?:string[]}
const render=async(node:React.ReactElement)=>{let v!:ReactTestRenderer;await act(async()=>{v=create(node);});await flush();return v;};
const places:Place[]=[
  {name:'doctor record',back:'Close Dossier',request:'GET /admin/doctors/a1/dossier',mount:async t=>{return (await portal(t)).v;}},
  {name:'doctor application',status:'PENDING',back:'Back to Verification Queue',request:'GET /admin/doctors/a1/dossier',decide:['Reject','Approve'],
    mount:(_t,s)=>render(<DoctorVerification queue={s.doctors as unknown as PendingDoctorVerification[]} busy={false} onDecide={async()=>true}/>)},
  {name:'verified doctor',back:'Back to Doctor Verification',request:'GET /admin/doctors/a1/dossier',
    mount:async()=>{const v=await render(<DoctorVerification queue={[]} busy={false} onDecide={async()=>true}/>);await click(v.root.findAllByProps({role:'tab'}).find(b=>typeof b.type==='string'&&words(b).startsWith('Verified'))!);return v;}},
  {name:'peer record',back:'Back to Peer Directory',request:'GET /admin/peers/a1/history',mount:()=>render(<PeerDirectory/>)},
  {name:'peer application',back:'Back to Peer Navigators',request:'GET /admin/peers/a1/history',decide:['Reject','Approve'],mount:()=>render(<PeerNavigators/>)},
];

for(const p of places){
  test(`${p.name}: the date of birth and age of the opened person, asked for only when opened`,async t=>{
    const s=serve(t,p.status);const v=await p.mount(t,s);
    try{
      assert.ok(words(v.root).includes('Achieng One')&&words(v.root).includes('Barasa Two'),'both are listed');
      assert.deepEqual(s.singles(),[],'a list never asks for it');
      assert.equal(shown(v),null,'nor shows it');
      await openPerson(v,'Achieng One');
      assert.equal(shown(v),'—','nothing is claimed while loading');
      await s.answer('a1',{date_of_birth:'1990-03-05'});
      assert.equal(shown(v),'Mar 5, 1990 (36 years)');
      assert.deepEqual(s.singles(),[p.request],'one request, for that person only');
      assert.ok(!s.urls.some(u=>u.includes('1990')),'never in a URL');
    }finally{act(()=>v.unmount());}
  });

  for(const [what,extra] of [['null',{date_of_birth:null}],['a server without the field',{}]] as const){
    test(`${p.name}: "Not provided" for ${what}`,async t=>{
      const s=serve(t,p.status);const v=await p.mount(t,s);
      try{await openPerson(v,'Achieng One');await s.answer('a1',extra);assert.equal(shown(v),'Not provided');}
      finally{act(()=>v.unmount());}
    });
  }

  test(`${p.name}: a failed request claims nothing and blocks nothing`,async t=>{
    const s=serve(t,p.status);const v=await p.mount(t,s);
    try{
      await openPerson(v,'Achieng One');
      const free=()=>(p.decide??[]).map(l=>button(v,l).props.disabled);
      assert.ok(free().every(d=>d===false),'can be decided while it loads');
      await s.fail('a1');
      assert.equal(shown(v),'—');
      assert.ok(words(v.root).includes('Achieng One'),'the record stays open');
      assert.ok(free().every(d=>d===false),'and after it failed');
    }finally{act(()=>v.unmount());}
  });

  test(`${p.name}: a late answer never appears under the next person`,async t=>{
    const s=serve(t,p.status);const v=await p.mount(t,s);
    try{
      await openPerson(v,'Achieng One');
      await click(button(v,p.back));
      await openPerson(v,'Barasa Two');
      await s.answer('a1',{date_of_birth:'1990-03-05'});
      assert.equal(shown(v),'—');
      assert.ok(!words(v.root).includes('1990'));
      await s.answer('b2',{date_of_birth:'1988-12-27'});
      assert.equal(shown(v),'Dec 27, 1988 (37 years)','the birthday is tomorrow');
    }finally{act(()=>v.unmount());}
  });
}

test('a record reused for another person drops the first one\'s date of birth at once',async t=>{
  const s=serve(t);const row=(id:string,name:string)=>peer(id,name) as AdminPeerDirectoryRow;
  for(const page of [(p:AdminPeerDirectoryRow)=><PeerRecord peer={p} onBack={()=>{}}/>,(p:AdminPeerDirectoryRow)=><PeerDetail peer={p} onBack={()=>{}} onDecided={()=>{}}/>]){
    clearSoftReads();
    const v=await render(page(row('a1','Achieng One')));
    try{
      await s.answer('a1',{date_of_birth:'1990-03-05'});assert.equal(shown(v),'Mar 5, 1990 (36 years)');
      await act(async()=>{v.update(page(row('b2','Barasa Two')));});await flush();
      assert.equal(shown(v),'—');
      await s.answer('b2',{date_of_birth:null});assert.equal(shown(v),'Not provided');
      // Two answers on the way, the older one arrives last.
      clearSoftReads();await act(async()=>{v.update(page(row('a1','Achieng One')));});await flush();
      await act(async()=>{v.update(page(row('b2','Barasa Two')));});await flush();
      await s.answer('b2',{date_of_birth:'1988-12-27'});assert.equal(shown(v),'Dec 27, 1988 (37 years)');
      await s.answer('a1',{date_of_birth:'1990-03-05'});assert.equal(shown(v),'Dec 27, 1988 (37 years)');
    }finally{act(()=>v.unmount());}
  }
});

test('doctor record: survives the 30-second list refresh, is forgotten on closing and is never stored',async t=>{
  const s=serve(t);const {v,...b}=await portal(t);
  try{
    await openPerson(v,'Achieng One');await s.answer('a1',{date_of_birth:'1990-03-05'});
    const lists=()=>s.urls.filter(u=>u==='GET /admin/doctor-directory').length;const before=lists();
    clearSoftReads();await b.poll();
    assert.ok(lists()>before,'the list was read again');
    assert.equal(shown(v),'Mar 5, 1990 (36 years)');
    assert.equal(s.singles().length,1,'the refresh does not open the record again');
    await click(button(v,'Close Dossier'));assert.equal(shown(v),null);
    clearSoftReads();await openPerson(v,'Achieng One');
    assert.equal(shown(v),'—','asked for again, not remembered');
    await s.answer('a1',{date_of_birth:null});assert.equal(shown(v),'Not provided','for example after an erasure');
    assert.ok(!b.stored.some(x=>x.includes('1990')),'nothing in browser storage');
  }finally{act(()=>v.unmount());}
});

test('the peer record shows it again after Retry',async t=>{
  clearSoftReads();t.mock.timers.enable({apis:['Date'],now:NOW});
  let tries=0;const load=async():Promise<AdminPeerHistory>=>{if(!tries++)throw new Error('down');return {sessions:[],status_history:[],date_of_birth:'1990-03-05'};};
  const v=await render(<PeerRecord peer={peer('a1','Achieng One') as AdminPeerDirectoryRow} onBack={()=>{}} load={load}/>);
  try{assert.equal(shown(v),'—');await click(button(v,'Retry'));assert.equal(shown(v),'Mar 5, 1990 (36 years)');}
  finally{act(()=>v.unmount());}
});

test('a row of the doctors list has an unknown, not a missing, date of birth',()=>{
  assert.equal(backendDocToStoreItem(doctor('a1','Dr. Achieng One','VERIFIED'),0).dateOfBirth,undefined);
});

test('the same day in every time zone, and in Kiswahili',()=>{
  const zone=process.env.TZ;const offsets=new Set<number>();
  try{
    for(const tz of ['Pacific/Kiritimati','Africa/Nairobi','UTC','America/Los_Angeles','Pacific/Pago_Pago']){
      process.env.TZ=tz;offsets.add(new Date(NOW).getTimezoneOffset());
      for(const [dob,text] of [['1990-01-01','Jan 1, 1990 (36 years)'],['2000-02-29','Feb 29, 2000 (26 years)'],['1925-12-31','Dec 31, 1925 (100 years)']] as const)assert.equal(birthDateText(dob,NOW),text,`${dob} in ${tz}`);
    }
    assert.equal(offsets.size,5,'the time zone really changed');
  }finally{if(zone===undefined)delete process.env.TZ;else process.env.TZ=zone;}
  setCurrentLocale('sw');
  try{
    assert.equal(birthDateText(null,NOW),'Haijatolewa');
    assert.ok(birthDateText('1990-03-05',NOW).endsWith(' (miaka 36)'));
    assert.equal(birthDateText(undefined,NOW),'—');
  }finally{setCurrentLocale('en');}
});

// Suspending leaves booked sessions as they are, so the Admin hears of them first (2026-12-28).
test('suspending a Peer Navigator: the sessions still booked are named first',async t=>{
  const s=serve(t);
  const session=(id:string,status:string,end:string)=>({request_id:id,patient_id:'p1',patient_name:'Never Shown',support_type:'CHAT',status,start_time:'2026-12-20T09:00:00Z',end_time:end});
  const later='2026-12-27T09:10:00Z';const over='2026-12-25T09:10:00Z';
  const sessions=[session('r1','ACCEPTED',later),session('r2','ACCEPTED',later),session('r3','ACCEPTED',over),session('r4','PENDING',later),session('r5','CANCELLED',later)];
  const page=(status:string)=><PeerDetail peer={peer('a1','Achieng One',status) as AdminPeerDirectoryRow} onBack={()=>{}} onDecided={()=>{}}/>;
  for(const [status,answer,expected] of [
    ['APPROVED',sessions,'2 sessions are still booked with this Peer Navigator. The bookings stay until you cancel them. After suspending, you can cancel them in the Peer Directory.'],
    ['APPROVED',sessions.slice(1),'1 session is still booked with this Peer Navigator.'],
    ['APPROVED',sessions.slice(2),null],
    ['SUSPENDED',sessions,null],
  ] as const){
    clearSoftReads();
    const v=await render(page(status));
    try{
      assert.ok(!words(v.root).includes('still booked'),'nothing is claimed before the answer');
      await s.answer('a1',{sessions:answer});
      const text=words(v.root);
      if(expected)assert.ok(text.includes(expected),text);else assert.ok(!text.includes('still booked'),text);
      assert.ok(!text.includes('Never Shown'),'how many, not who');
    }finally{act(()=>v.unmount());}
  }
});
