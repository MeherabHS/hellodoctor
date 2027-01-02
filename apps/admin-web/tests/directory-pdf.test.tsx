import {tabInside} from '../src/lib/tabInside';
import React from 'react';
import test from 'node:test';
import assert from 'node:assert/strict';
import {act,create,type ReactTestRenderer} from 'react-test-renderer';
import {DirectoryPdfButton} from '../src/components/people/DirectoryPdfButton';
import {DoctorsDirectory} from '../src/components/people/DoctorsDirectory';
import {PatientsDirectory} from '../src/components/people/PatientsDirectory';
import {PeerDirectory} from '../src/components/people/PeerDirectory';
import {ActivityLogPage} from '../src/components/team/ActivityLogPage';
import {backendDocToStoreItem} from '../src/lib/adminProjection';
import {clearSoftReads} from '../src/lib/api';
import {buildDirectoryPdf,directoryFileName,doctorsReport,patientsReport,peersReport,type PeerReportRow} from '../src/lib/directoryPdf';
import {setCurrentLocale} from '../src/lib/i18n/core';
import {registerStepUpPrompt,setStepUpExpiry,clearStepUpExpiry} from '../src/lib/stepUp.mjs';
import {directoryPart,typingPause} from './directory-server';
import {allText,readPdf,type ReadPdf} from './pdf-reader';

const PASSWORD='Correct horse 9!';
type Node=string|{children:Node[]};
const words=(n:Node):string=>typeof n==='string'?n:n.children.map(words).join('');
const text=(v:ReactTestRenderer)=>words(v.root as unknown as Node);
const buttons=(v:ReactTestRenderer,label:string)=>v.root.findAllByType('button').filter(b=>words(b as unknown as Node).trim()===label);
const field=(v:ReactTestRenderer)=>v.root.findAllByProps({type:'password'}).filter(n=>n.type==='input')[0];
const answer=(status:number,body:unknown)=>new Response(JSON.stringify(body),{status});
const recorded=()=>answer(200,{success:true,data:{recorded:true}});

/** A stand-in browser: keeps what would be saved, and every request. */
function browser(reply:()=>Response|Promise<Response>,reads:(url:string)=>unknown=()=>[]){
  const saved:{name:string;blob:Blob}[]=[];const posts:{url:string;body:Record<string,unknown>}[]=[];
  const before={fetch:globalThis.fetch,document:(globalThis as Record<string,unknown>).document,make:URL.createObjectURL,drop:URL.revokeObjectURL};
  let blob:Blob|null=null;
  URL.createObjectURL=b=>{blob=b as Blob;return 'blob:test';};URL.revokeObjectURL=()=>{};
  (globalThis as Record<string,unknown>).document={visibilityState:'visible',createElement:()=>({href:'',download:'',click(){saved.push({name:this.download,blob:blob!});},remove(){}}),body:{appendChild(){}}};
  globalThis.fetch=async(url,init)=>{
    if(init?.method!=='POST')return answer(200,{success:true,data:reads(String(url))});
    posts.push({url:String(url),body:JSON.parse(String(init.body))});return reply();
  };
  return {saved,posts,pdf:async(i=0):Promise<ReadPdf>=>readPdf(new Uint8Array(await saved[i].blob.arrayBuffer())),
    restore(){globalThis.fetch=before.fetch;URL.createObjectURL=before.make;URL.revokeObjectURL=before.drop;if(before.document===undefined)delete (globalThis as Record<string,unknown>).document;else (globalThis as Record<string,unknown>).document=before.document;}};
}
const settle=()=>act(async()=>{for(let i=0;i<8;i++)await new Promise(r=>setTimeout(r,2));});
async function render(node:React.ReactElement){let v:ReactTestRenderer|undefined;clearSoftReads();await act(async()=>{v=create(node);});await settle();return v!;}
const openDialog=async(v:ReactTestRenderer)=>{await act(async()=>{buttons(v,'Download PDF')[0].props.onClick();});await settle();};
const pause=async()=>{await act(typingPause);await settle();};
const type=(v:ReactTestRenderer,value:string)=>act(async()=>{field(v).props.onChange({target:{value}});});
const send=(v:ReactTestRenderer)=>act(async()=>{await v.root.findByType('form').props.onSubmit({preventDefault(){}});});
async function download(v:ReactTestRenderer,password=PASSWORD){await openDialog(v);await type(v,password);await send(v);}

const DAY=86_400_000;
/** A row as the server sends it, with facts it must never print should it send them one day. */
const patient=(n:number)=>({id:`000${String(n).padStart(2,'0')}000-0000-4000-8000-000000000001`,user_id:`u${n}`,full_name:`Person ${String(n).padStart(2,'0')}`,
  date_of_birth:'1999-03-14',gender:n%2?'FEMALE':'MALE',consultations_count:n+2,video_count:n,chat_count:2,created_at:'2026-11-01T08:00:00Z',last_consult_at:new Date(Date.now()-n*DAY).toISOString(),
  phone_number:'+254711999888',blood_group:'O-SECRET',condition:'SECRET hypertension',reason:'SECRET reason',notes:'SECRET note',
  encounters:[{doctor_name:'Dr SECRET',modality:'VIDEO',clinical_outcome:'COMPLETED_WITH_RX',created_at:'2026-01-01T00:00:00Z'}],vault_records:[{id:'v'}]});
const patients=Array.from({length:60},(_,i)=>patient(i+1));
const FORBIDDEN=/SECRET|1999|03-14|Mar 14|254711999888|COMPLETED_WITH_RX|hypertension|vault/i;

test('patients: every matching person in the page\'s order, with the filters, and nothing clinical',async()=>{
  const asked:string[]=[];const b=browser(recorded,url=>{asked.push(url);return directoryPart(url,'patients',patients);});const v=await render(<PatientsDirectory onOpen={()=>{}} topSearch="person"/>);
  try{
    await act(async()=>{v.root.findByProps({'aria-label':'Gender'}).props.onChange({target:{value:'FEMALE'}});});await pause();
    assert.ok(text(v).includes('Showing 1–20 of 30'),'one page of 20 is shown');
    await openDialog(v);
    assert.match(asked.at(-1)!,/patient-directory\?q=person&gender=FEMALE&only=letters$/,'only the letters are counted when the window opens');
    assert.ok(text(v).includes('Search (top bar): person; Gender: Female')&&text(v).includes('In the file: 30 people, sorted A to Z'),text(v));
    assert.equal(b.posts.length,0,'nothing is sent before the password');
    const before=asked.length;await type(v,PASSWORD);await send(v);
    assert.deepEqual(asked.slice(before).map(url=>url.split('?')[1]),['q=person&gender=FEMALE&order=name&only=people&limit=5001'],'one request for everybody');
    assert.deepEqual(b.posts,[{url:'/api/proxy/admin/audit/exports',body:{directory:'PATIENTS',rows:30,current_password:PASSWORD}}]);
    assert.match(b.saved[0].name,/^afyamkononi-patients-directory-\d{4}-\d\d-\d\d\.pdf$/);assert.equal(b.saved[0].blob.type,'application/pdf');
    const pdf=await b.pdf();const all=allText(pdf);
    // By name: persons 1, 3, 5 ... 59.
    assert.deepEqual(all.match(/Person \d\d/g),Array.from({length:30},(_,i)=>`Person ${String(i*2+1).padStart(2,'0')}`));
    assert.ok(all.includes('Search (top bar): person; Gender: Female; Order: A to Z')&&!all.includes('All patients'));
    // The totals describe the 30 listed people, not all 60.
    const first=pdf.pages[0].map(t=>t.text);
    assert.equal(first[first.indexOf('Total patients')-1],'30');assert.equal(first[first.indexOf('Video consultations')-1],'900');assert.equal(first[first.indexOf('Chat consultations')-1],'60');
    assert.equal(first[first.indexOf('Active (last 30 days)')-1],'15');
    for(const shown of ['#PT-00001','Female','No recent visit'])assert.ok(all.includes(shown),shown);
    assert.ok(!FORBIDDEN.test(all),FORBIDDEN.exec(all)?.[0]);assert.ok(!pdf.raw.includes(PASSWORD));
    assert.ok(!v.root.findAllByProps({role:'dialog'}).length,'the dialog closes');
  }finally{await act(async()=>v.unmount());b.restore();}
});

test('peers: the listed Peer Navigators with their search and status, and no notes, topics or birth dates',async()=>{
  clearSoftReads();
  const peer=(n:number)=>({id:`p${n}`,full_name:`Peer ${String(n).padStart(2,'0')}`,email:`peer${n}@example.test`,phone_number:'+254700000001',county:n%2?'Kisumu':'Nairobi',organization:n===1?null:'Youth Centre',approval_status:n%4===1?'APPROVED':'SUSPENDED',approval_note:'SECRET note',
    reviewed_at:null,created_at:'2026-11-01T08:00:00Z',date_of_birth:'1999-03-14',topic:'SECRET topic',patients_supported:2,sessions_completed:3,chat_sessions:2,call_sessions:1,messages:9,last_session_at:`2026-11-${String(30-Math.floor(n/4)).padStart(2,'0')}T07:00:00Z`});
  const b=browser(recorded,url=>directoryPart(url,'peers',Array.from({length:99},(_,i)=>peer(i+1))));const v=await render(<PeerDirectory/>);
  try{
    await act(async()=>{v.root.findByProps({'aria-label':'Status'}).props.onChange({target:{value:'APPROVED'}});});
    await act(async()=>{v.root.findByProps({type:'search'}).props.onChange({target:{value:'Kisumu'}});});await pause();
    await download(v);
    assert.deepEqual(b.posts.map(p=>p.body),[{directory:'PEER_NAVIGATORS',rows:25,current_password:PASSWORD}]);
    assert.match(b.saved[0].name,/^afyamkononi-peer-navigators-directory-/);
    const all=allText(await b.pdf());
    assert.ok(all.includes('Search: Kisumu; Status: Approved'));
    assert.deepEqual(all.match(/Peer \d\d/g),Array.from({length:25},(_,i)=>`Peer ${String(i*4+1).padStart(2,'0')}`));
    assert.ok(all.includes('peer97@example.test')||all.includes('peer97@'));assert.ok(!all.includes('Suspended')&&!all.includes('Nairobi '));
    assert.ok(!FORBIDDEN.test(all),FORBIDDEN.exec(all)?.[0]);
  }finally{await act(async()=>v.unmount());b.restore();}
});

test('doctors: the listed facts from the server\'s own row, never the home address, birth date or outcomes',async()=>{
  const row=(n:number)=>({id:`d${n}`,full_name:`Dr. ${n===1?"Ng'ang'a (Jr) \\ José":`Doctor ${n}`}`,license_number:`KMPDC/${1000+n}`,license_authority:'KMPDC',primary_specialty:'Internal Medicine',experience_years:n,current_hospital:'Coast General Hospital',residential_address:'SECRET home, Plot 7',
    verified_phone:'+254722000111',email:'doctor@example.test',qualifications:['SECRET degree'],is_on_duty:n%2===1,professional_verification_status:['VERIFIED','PENDING','REJECTED'][n%3],video_count:4,chat_count:5,date_of_birth:'1999-03-14',
    encounters:[{created_at:'2026-01-01T00:00:00Z',patient_name:'SECRET patient',modality:'VIDEO',clinical_outcome:'SECRET outcome'}]});
  const doctors=Array.from({length:45},(_,i)=>backendDocToStoreItem(row(i+1),i));
  const b=browser(recorded);const v=await render(<DirectoryPdfButton count={doctors.length} madeBy="admin@example.test" pdf={{title:'Doctors Directory',filters:[['Search','']],letters:async()=>({D:45}),report:async(_,filters)=>doctorsReport(doctors,filters)}}/>);
  try{
    await openDialog(v);
    assert.ok(!text(v).includes('Order'),'the list of doctors is by name already');
    await type(v,PASSWORD);await send(v);
    assert.deepEqual(b.posts.map(p=>p.body),[{directory:'DOCTORS',rows:45,current_password:PASSWORD}]);
    const pdf=await b.pdf();const all=allText(pdf);
    for(const shown of ['Doctors Directory','All doctors','Order: A to Z',"Dr. Ng'ang'a (Jr) \\ José",'KMPDC/1001','Internal Medicine','Coast General Hospital','1 year','45 years','+254722000111','Verified','Pending review','Rejected','Yes','No'])assert.ok(all.includes(shown),shown);
    assert.equal(all.match(/KMPDC\/\d{4}/g)!.length,45);
    assert.ok(pdf.count>1);
    for(const page of pdf.pages){const said=page.map(t=>t.text).join(' ');assert.ok(said.includes('Downloaded by admin@example.test')&&/Made on \d+ \w+ \d{4}/.test(said),'who and when, on every page');}
    assert.ok(!FORBIDDEN.test(all)&&!all.includes('Plot'),FORBIDDEN.exec(all)?.[0]);
  }finally{await act(async()=>v.unmount());b.restore();}
});

const peerRow=(n:number,name=`Peer ${n}`):PeerReportRow=>({name,county:'Kisumu',organisation:'Lakeside Peer Support Network of Western Kenya',phone:'+254700000001',email:'someone.with.a.long.name@example.test',patients:1,completed:3,chat:2,call:1,lastSession:'Dec 26, 2026',approved:true,status:{label:'Approved',tone:'success'}});
const at=new Date('2026-12-26T21:30:00Z');

test('several pages: the header row and "Page x of y" on each, and no row is split or leaves the page',()=>{
  const rows=Array.from({length:60},(_,i)=>peerRow(i+1,i===20?'A very long name '.repeat(12).trim():`Peer ${i+1}`));
  const pdf=readPdf(buildDirectoryPdf(peersReport(rows,[]),{at}));
  assert.ok(pdf.count>=5);let listed=0;
  pdf.pages.forEach((page,i)=>{
    const has=(t:string)=>page.some(p=>p.text===t);
    for(const head of ['Peer Navigator','County','Organisation','Email','Status'])assert.equal(page.filter(p=>p.text===head&&p.font==='bold'&&p.size===8).length,1,`${head} on page ${i+1}`);
    assert.ok(has(`Page ${i+1} of ${pdf.count}`)&&has('Confidential. Contains personal information.'),`footer on page ${i+1}`);
    assert.ok(page.every(p=>p.x>=29.9&&p.x<812&&p.y>15&&p.y<580),'inside the page');
    const table=page.filter(p=>p.size===9&&p.y<540);
    assert.ok(table.every(p=>p.y>42),'the rows end above the footer');
    // One county and one status per row, side by side: a split row would leave them on different pages.
    const counties=page.filter(p=>p.text==='Kisumu'),states=page.filter(p=>p.text==='Approved');
    assert.deepEqual(counties.map(p=>p.y),states.map(p=>p.y));listed+=counties.length;
  });
  assert.equal(listed,60);
  assert.equal(allText(pdf).match(/A very/g)!.length,12,'a long name is wrapped, not cut');
  assert.ok(allText(pdf).includes('27 December 2026')&&allText(pdf).includes('00:30'),'Kenya time');
  assert.equal(directoryFileName('PEER_NAVIGATORS',at),'afyamkononi-peer-navigators-directory-2026-12-27.pdf','Kenya date');
  assert.equal(directoryFileName('DOCTORS',new Date('2026-12-26T11:00:00Z')),'afyamkononi-doctors-directory-2026-12-26.pdf');
});

test('an empty list cannot be downloaded',async()=>{
  const b=browser(recorded,url=>directoryPart(url,'patients',patients));const v=await render(<PatientsDirectory onOpen={()=>{}} topSearch="nobody has this name"/>);
  try{
    const button=buttons(v,'Download PDF')[0];assert.equal(button.props.disabled,true);
    await act(async()=>{button.props.onClick();});
    assert.equal(v.root.findAllByProps({role:'dialog'}).length,0);assert.equal(b.posts.length,0);
  }finally{await act(async()=>v.unmount());b.restore();}
});

const named=(id:number,full_name:string,daysAgo:number)=>({...patient(id),full_name,last_consult_at:new Date(Date.now()-daysAgo*DAY).toISOString()});
const somebody=[named(1,'Zawadi One',1),named(2,'Caleb Two',2),named(3,'Amina Three',3),named(4,'Brian Four',4)];
const order=async(b:ReturnType<typeof browser>,i=0)=>allText(await b.pdf(i)).match(/(Zawadi|Caleb|Amina|Brian) /g)!.map(n=>n.trim());
const choose=(v:ReactTestRenderer,label:string,value:string)=>act(async()=>{v.root.findByProps({'aria-label':label}).props.onChange({target:{value}});});
const radio=(v:ReactTestRenderer,name:string,i:number)=>v.root.findAllByProps({type:'radio',name})[i];
const confirm=(v:ReactTestRenderer)=>v.root.findAllByProps({type:'submit'}).filter(n=>n.type==='button')[0];

test('only the chosen letters are read, recorded and printed; a second try reads nothing again',async()=>{
  const asked:string[]=[];let reply=()=>answer(403,{success:false,error:{code:'FORBIDDEN',message:'x'}});
  const b=browser(()=>reply(),url=>{asked.push(url);return directoryPart(url,'patients',somebody);});const v=await render(<PatientsDirectory onOpen={()=>{}}/>);
  try{
    await openDialog(v);await type(v,PASSWORD);
    await choose(v,'First letter','D');await choose(v,'Last letter','C');
    assert.ok(text(v).includes('Nobody has a name with these letters.')&&confirm(v).props.disabled);
    await send(v);assert.equal(b.posts.length,0);
    await choose(v,'First letter','B');
    assert.ok(text(v).includes('In the file: 2 people, names B to C, sorted A to Z')&&!confirm(v).props.disabled,text(v));
    const before=asked.length;await send(v);
    assert.equal(b.saved.length,0,'wrong password');
    reply=recorded;await type(v,PASSWORD);await send(v);
    assert.deepEqual(asked.slice(before).map(url=>url.split('?')[1]),['names_from=B&names_to=C&order=name&only=people&limit=5001'],'read once');
    assert.deepEqual(b.posts[1].body,{directory:'PATIENTS',rows:2,names_from:'B',names_to:'C',current_password:PASSWORD});
    assert.deepEqual(await order(b),['Brian','Caleb']);
    assert.ok(allText(await b.pdf()).includes('Names: B to C; Order: A to Z'));
  }finally{await act(async()=>v.unmount());b.restore();}
});

test('from A to Z, or in the page\'s own order',async()=>{
  const b=browser(recorded,url=>directoryPart(url,'patients',somebody));const v=await render(<PatientsDirectory onOpen={()=>{}}/>);
  try{
    await download(v);
    await openDialog(v);await act(async()=>{radio(v,'pdf-order',1).props.onChange();});
    assert.ok(text(v).includes('In the file: 4 people, newest visit first'),text(v));
    await type(v,PASSWORD);await send(v);
    assert.deepEqual(await order(b),['Amina','Brian','Caleb','Zawadi']);assert.deepEqual(await order(b,1),['Zawadi','Caleb','Amina','Brian']);
    assert.ok(allText(await b.pdf(1)).includes('All patients; Order: Newest visit first'));
  }finally{await act(async()=>v.unmount());b.restore();}
});

test('more than 5,000 people: one part after the other, never everybody in one file',async()=>{
  const row=(n:number)=>({id:`d${n}`,full_name:`Dr. ${n%2?'Brian':'Moses'} ${n}`,license_number:`KMPDC/${n}`,license_authority:'KMPDC',primary_specialty:'Internal Medicine',experience_years:n,current_hospital:'Coast General Hospital',is_on_duty:true,professional_verification_status:'VERIFIED',video_count:0,chat_count:0});
  const doctors=Array.from({length:20},(_,i)=>row(i));
  const b=browser(recorded,url=>url.includes('only=letters')?{letters:{B:3000,M:2500,Z:5001}}:directoryPart(url,'doctors',doctors));
  const v=await render(<DoctorsDirectory search="" onSearch={()=>{}} onOpen={()=>{}}/>);
  try{
    await openDialog(v);await type(v,PASSWORD);
    assert.ok(radio(v,'pdf-who',0).props.disabled&&confirm(v).props.disabled);
    assert.ok(text(v).includes('One file holds up to 5,000 people.')&&text(v).includes('Choose who goes into the file.'));
    // A letter that is too long alone cannot be cut.
    await act(async()=>{buttons(v,'Z · 5,001')[0].props.onClick();});
    assert.ok(text(v).includes('Make the list shorter with the search')&&confirm(v).props.disabled);
    await act(async()=>{buttons(v,'A to L · 3,000')[0].props.onClick();});
    assert.equal(buttons(v,'A to L · 3,000')[0].props['aria-pressed'],true);
    await send(v);
    assert.deepEqual(b.posts.map(p=>p.body),[{directory:'DOCTORS',rows:10,names_from:'A',names_to:'L',current_password:PASSWORD}]);
    assert.ok(!allText(await b.pdf()).includes('Moses'));
  }finally{await act(async()=>v.unmount());b.restore();}
});

const button=()=><DirectoryPdfButton count={1} pdf={{title:'Peer Navigators Directory',filters:[],newest:'directoryPdf.newestSession',letters:async()=>({P:1}),report:async(_,filters)=>peersReport([peerRow(1)],filters)}}/>;

test('no file on a wrong password, 429, a server error, an unconfirmed answer or no network',async()=>{
  let reply:()=>Response|Promise<Response>=recorded;const b=browser(()=>reply());const v=await render(button());
  const cases:[()=>Response|Promise<Response>,string][]=[
    [()=>answer(403,{success:false,error:{code:'FORBIDDEN',message:'Wrong password.'}}),'That password is not correct.'],
    [()=>answer(429,{success:false,error:{code:'RATE_LIMIT_EXCEEDED',message:'x'}}),'Too many wrong passwords. Try again in 15 minutes.'],
    [()=>answer(500,{success:false,error:{code:'INTERNAL_SERVER_ERROR',message:'x'}}),'The download could not be recorded, so no file was made. Try again.'],
    [()=>answer(200,{success:true,data:{recorded:false}}),'The download could not be recorded, so no file was made. Try again.'],
    [()=>{throw new TypeError('Failed to fetch');},'The download could not be recorded, so no file was made. Try again.'],
  ];
  try{
    await openDialog(v);
    for(const [next,message] of cases){
      reply=next;await type(v,'wrong one');await send(v);
      assert.equal(b.saved.length,0,message);
      assert.equal(words(v.root.findByProps({role:'alert'}) as unknown as Node),message);
      assert.equal(field(v).props.value,'','the field is cleared and the dialog stays');
    }
    assert.equal(b.posts.length,cases.length,'never repeated on its own');
    reply=recorded;await type(v,PASSWORD);await send(v);
    assert.equal(b.saved.length,1,'the right password then works');
  }finally{await act(async()=>v.unmount());b.restore();}
});

test('Cancel and Escape send nothing and forget the password',async()=>{
  const b=browser(recorded);const v=await render(button());
  try{
    await openDialog(v);await type(v,PASSWORD);await act(async()=>{buttons(v,'Cancel')[0].props.onClick();});
    assert.equal(v.root.findAllByProps({role:'dialog'}).length,0);
    await openDialog(v);assert.equal(field(v).props.value,'');await type(v,PASSWORD);
    await act(async()=>{v.root.findByProps({className:'admin-modal-backdrop'}).props.onKeyDown({key:'Escape'});});
    assert.equal(v.root.findAllByProps({role:'dialog'}).length,0);
    await openDialog(v);await send(v);
    assert.equal(b.posts.length,0,'nothing is sent without a password');assert.equal(b.saved.length,0);
  }finally{await act(async()=>v.unmount());b.restore();}
});

test('every download asks for the password again, whatever was unlocked before',async()=>{
  let prompts=0;const stop=registerStepUpPrompt(()=>{prompts++;return Promise.resolve(true);});setStepUpExpiry(120);
  let reply=recorded;const b=browser(()=>reply());const v=await render(button());
  try{
    await download(v);
    await openDialog(v);
    assert.equal(field(v).props.value,'','asked again, empty');assert.equal(field(v).props.autoComplete,'current-password');assert.equal(field(v).props.maxLength,128);
    await type(v,'Second typing 2!');await send(v);
    assert.deepEqual(b.posts.map(p=>p.body.current_password),[PASSWORD,'Second typing 2!']);
    assert.ok(b.posts.every(p=>!p.url.includes('?')&&!p.url.includes('Correct')));
    assert.equal(b.saved.length,2);
    // With a window the shared request helper would open its own dialog on this answer.
    reply=()=>answer(403,{success:false,error:{code:'REAUTH_REQUIRED',message:'x'}});
    (globalThis as Record<string,unknown>).window={};
    try{await download(v);}finally{delete (globalThis as Record<string,unknown>).window;}
    assert.equal(b.saved.length,2);assert.equal(prompts,0,'the 2-minute dialog is never used here');
  }finally{await act(async()=>v.unmount());b.restore();stop();clearStepUpExpiry();}
});

test('a double press sends one request and makes one file; the window is busy meanwhile',async()=>{
  // Every waiting request is answered, even when the test fails: one left open would block the later tests.
  const waiting:((r:Response)=>void)[]=[];const b=browser(()=>new Promise<Response>(r=>{waiting.push(r);}));const answerNow=()=>waiting.splice(0).forEach(r=>r(recorded()));
  const v=await render(button());
  try{
    await openDialog(v);await type(v,PASSWORD);
    const submit=v.root.findByType('form').props.onSubmit;
    let sent:Promise<unknown>=Promise.resolve();
    await act(async()=>{sent=Promise.all([submit({preventDefault(){}}),submit({preventDefault(){}})]);await new Promise(r=>setTimeout(r,20));});
    assert.equal(b.posts.length,1);assert.equal(b.saved.length,0,'no file before the server has answered');
    assert.equal(buttons(v,'Preparing PDF…').length,1);assert.ok(buttons(v,'Preparing PDF…')[0].props.disabled&&buttons(v,'Cancel')[0].props.disabled);
    await act(async()=>{v.root.findByProps({className:'admin-modal-backdrop'}).props.onKeyDown({key:'Escape'});buttons(v,'Download PDF')[0].props.onClick();});
    assert.equal(v.root.findAllByProps({role:'dialog'}).length,1,'it neither closes nor opens twice');
    await act(async()=>{answerNow();await sent;});
    assert.equal(b.posts.length,1);assert.equal(b.saved.length,1);
  }finally{answerNow();await act(async()=>v.unmount());b.restore();}
});

test('the file and its record count the people who are there when it is made',async()=>{
  let there=[patient(1),patient(2)];const b=browser(recorded,url=>directoryPart(url,'patients',there));const v=await render(<PatientsDirectory onOpen={()=>{}}/>);
  try{
    await openDialog(v);
    assert.ok(text(v).includes('In the file: 2 people'));
    there=[patient(2),patient(8),patient(1)];
    await type(v,PASSWORD);await send(v);
    assert.equal(b.posts[0].body.rows,3);assert.deepEqual(allText(await b.pdf()).match(/Person \d\d/g),['Person 01','Person 02','Person 08']);
    // Everybody left meanwhile: nothing is recorded and no file is made.
    await openDialog(v);there=[];clearSoftReads();await type(v,PASSWORD);await send(v);
    assert.equal(words(v.root.findByProps({role:'alert'}) as unknown as Node),'Nobody has a name with these letters.');
    assert.equal(b.posts.length,1);assert.equal(b.saved.length,1);
  }finally{await act(async()=>v.unmount());b.restore();}
});

test('in Kiswahili the file and the dialog are in Kiswahili',async()=>{
  setCurrentLocale('sw');const b=browser(recorded,url=>directoryPart(url,'patients',[patient(1)]));const v=await render(<PatientsDirectory onOpen={()=>{}}/>);
  try{
    await act(async()=>{buttons(v,'Pakua PDF')[0].props.onClick();});await settle();
    assert.ok(text(v).includes('Orodha ya Wagonjwa')&&text(v).includes('Kwenye faili: mtu 1, yamepangwa A hadi Z'),text(v));
    await type(v,PASSWORD);await send(v);
    const all=allText(await b.pdf());
    for(const shown of ['Orodha ya Wagonjwa','Wagonjwa wote; Mpangilio: A hadi Z','Umri','Mwanamke','Ukurasa 1 kati ya 1','Siri. Ina taarifa binafsi.'])assert.ok(all.includes(shown),shown);
    for(const english of ['Patients','Female','Page','Confidential','Status','Made'])assert.ok(!all.includes(english),english);
  }finally{await act(async()=>v.unmount());b.restore();setCurrentLocale('en');}
});

test('the Activity Log names each download in both languages',async()=>{
  const items=['PATIENT_DIRECTORY','DOCTOR_DIRECTORY','PEER_DIRECTORY','PATIENT_RECORD','DOCTOR_RECORD'].map((k,i)=>({id:`${i}`,at:'2026-12-26T08:00:00Z',actor_role:'ADMIN',actor_email:'a@example.test',is_you:true,action:`${k}_EXPORTED`,resource_type:'PATIENT',resource_id:null,result:'SUCCESS',file:[{rows:1234},{rows:48,names:['A','F']},{rows:1,names:['M','M']}][i]??null}));
  const b=browser(recorded,()=>({items,next_before:null,server_time:'2026-12-26T08:00:00Z'}));
  try{
    for(const [locale,names] of [['en',['Downloaded the patients directory','Downloaded the doctors directory','Downloaded the Peer Navigators directory',"Downloaded a patient's full record","Downloaded a doctor's full record"]],['sw',['Alipakua orodha ya wagonjwa','Alipakua orodha ya madaktari','Alipakua orodha ya Waelekezi Rika','Alipakua rekodi kamili ya mgonjwa','Alipakua rekodi kamili ya daktari']]] as const){
      const files=locale==='en'?['1,234 people','48 people, names A to F','1 person, names M']:['watu 1,234','watu 48, majina A hadi F','mtu 1, majina M'];
      setCurrentLocale(locale);const v=await render(<ActivityLogPage/>);let shown='';try{shown=text(v);}finally{await act(async()=>v.unmount());}
      for(const name of [...names,...files])assert.ok(shown.includes(name),name);
    }
  }finally{b.restore();setCurrentLocale('en');}
});

test('the Activity Log says what was saved, and from which page',async()=>{
  const row=(action:string,resource_type:string,file:unknown=null,actor_role='ADMIN')=>({id:action,at:'2027-01-02T08:00:00Z',actor_role,actor_email:actor_role==='ADMIN'?'a@example.test':null,is_you:false,action,resource_type,resource_id:null,result:'SUCCESS',file});
  const items=[row('PROGRAMME_RESULTS_EXPORTED','PROGRAMME_REPORT',{kind:'PDF',days:30}),row('REFERRALS_BY_PEER_EXPORTED','PROGRAMME_REPORT',{kind:'XLSX',from:'2026-11-01',to:'2026-11-30',county:'Kisumu',rows:12}),
    row('INCIDENT_LOG_EXPORTED','SYSTEM_ERROR_LOG',{kind:'JSON',rows:13}),row('PATIENT_DIRECTORY_EXPORTED','PATIENT',{rows:48,names:['A','F']}),row('SESSION_REVOKED','AUTH_SESSION'),row('PLAY_REVIEW_FIXED_CODE','USER',null,'DOCTOR')];
  const b=browser(recorded,()=>({items,next_before:null}));
  try{
    for(const [locale,expected] of [['en',[
      ['Downloaded the programme resultsPDF, last 30 days, Both counties','Dashboard'],['Downloaded the referrals by peerExcel, 2026-11-01 to 2026-11-30, Kisumu, 12 rows','Dashboard, all peers'],
      ['Downloaded the incident logJSON, 13 rows','App Errors & Incidents'],['Downloaded the patients directory48 people, names A to F','Patients Directory'],['Signed out','Sign-in page'],['Signed in with the store review code','—']]],
      ['sw',[['Alipakua matokeo ya programuPDF, siku 30 zilizopita, Kaunti zote mbili','Dashibodi']]]] as [string,string[][]][]){
      setCurrentLocale(locale as 'en'|'sw');const v=await render(<ActivityLogPage/>);
      const shown=v.root.findByType('tbody').findAllByType('tr').map(r=>r.findAllByType('td').slice(2,4).map(c=>words(c as unknown as Node)));await act(async()=>v.unmount());
      assert.deepEqual(shown.slice(0,expected.length),expected);
    }
  }finally{b.restore();setCurrentLocale('en');}
});

test('5,000 people are laid out quickly',()=>{
  const rows=Array.from({length:5000},(_,i)=>({name:`Person number ${i}`,id:'#PT-00001',age:30,gender:'Female',consultations:3,video:1,chat:2,lastVisit:'Dec 26, 2026',active:true,status:{label:'Active',tone:'success' as const}}));
  const start=performance.now();const file=buildDirectoryPdf(patientsReport(rows,[],30),{at});const took=performance.now()-start;
  assert.ok(took<5000,`${Math.round(took)} ms`);
  assert.equal(allText(readPdf(file)).match(/Person number/g)!.length,5000);
});

test('Tab goes round inside the password window and never reaches the page behind it',()=>{
  const g=globalThis as Record<string,unknown>;const before=g.document;
  const stop=(name:string)=>({name,focus(){page.activeElement=this;}});const stops=[stop('password'),stop('cancel'),stop('confirm')];
  const page:{activeElement:unknown}={activeElement:stops[0]};g.document=page;
  let kept=0;const press=(shiftKey=false)=>{tabInside({key:'Tab',shiftKey,currentTarget:{querySelectorAll:()=>stops},preventDefault(){kept++;}} as never);return (page.activeElement as {name:string}).name;};
  try{
    press(true);assert.equal((page.activeElement as {name:string}).name,'confirm','back from the first is the last');
    assert.equal(press(),'password','on from the last is the first');
    page.activeElement=stops[1];kept=0;press();assert.equal(kept,0,'in between the browser moves by itself');
    page.activeElement={name:'the window itself'};assert.equal(press(),'password');page.activeElement={name:'the window itself'};assert.equal(press(true),'confirm');
    // Round buttons: only the chosen one of a group is a stop.
    const round=(name:string,checked:boolean)=>({...stop(name),type:'radio',name:'who',label:name,checked});
    const chosen=round('some',true);stops.unshift(round('everyone',false) as never,chosen as never);
    page.activeElement=chosen;press(true);assert.equal((page.activeElement as {name:string}).name,'confirm','back from the chosen one is the last');
    press();assert.equal(page.activeElement,chosen);
  }finally{g.document=before;}
});
