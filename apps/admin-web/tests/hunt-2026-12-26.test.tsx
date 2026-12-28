import React from 'react';
import test from 'node:test';
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import {act,create,type ReactTestRenderer} from 'react-test-renderer';
import {DoctorVerification} from '../src/components/people/DoctorVerification';
import {PatientsDirectory} from '../src/components/people/PatientsDirectory';
import {PatientRecord} from '../src/components/people/PatientRecord';
import {publishEntry} from '../src/lib/entryPublish';
import {ArticleEditor} from '../src/components/blogs/ArticleEditor';
import {CampaignManager} from '../src/components/campaigns/CampaignManager';
import {NavigationGuard} from '../src/components/navigation/NavigationGuard';
import {kenyaTime} from '../src/components/GrievanceInvestigation';
import {clearSoftReads,type PendingDoctorVerification} from '../src/lib/api';
import {indicatorRows,programmeFileName} from '../src/lib/programmeExport';
import {MAX_ADMIN_IMAGE_UPLOAD} from '../src/lib/imageLimits';
import type {PatientRecordItem} from '../src/data/adminStore';

// Faults found by the bug hunt of 2026-12-26, each with the behaviour it must keep.
type Node=string|{children:Node[]};
const words=(n:Node):string=>typeof n==='string'?n:n.children.map(words).join('');
const text=(v:ReactTestRenderer)=>words(v.root as unknown as Node);
const settle=()=>act(async()=>{for(let i=0;i<10;i++)await new Promise(r=>setTimeout(r,3));});
const uuid=(n:number)=>`00000000-0000-4000-8000-${String(n).padStart(12,'0')}`;
type Call={method:string;path:string;body:Record<string,unknown>};
/** Answers the page's requests; `reply` gives the data, or a status to refuse with. */
async function withServer(reply:(c:Call)=>unknown,run:(calls:Call[])=>Promise<void>){
  const before=globalThis.fetch;const calls:Call[]=[];clearSoftReads();
  globalThis.fetch=async(url,init)=>{
    const call={method:init?.method??'GET',path:String(url).replace('/api/proxy',''),body:init?.body?JSON.parse(String(init.body)):{}};calls.push(call);
    const data=reply(call);
    return typeof data==='number'?new Response(JSON.stringify({success:false,error:{code:'X',message:'x'}}),{status:data}):new Response(JSON.stringify({success:true,data:data??[]}));
  };
  try{await run(calls);}finally{globalThis.fetch=before;}
}
async function render(node:React.ReactElement){let v!:ReactTestRenderer;await act(async()=>{v=create(node);});await settle();return v;}
const button=(v:ReactTestRenderer,label:string)=>v.root.findAllByType('button').find(b=>words(b as unknown as Node).trim()===label);
async function press(v:ReactTestRenderer,label:string){const b=button(v,label);assert.ok(b,`button "${label}"`);await act(async()=>{b.props.onClick({stopPropagation(){}});});await settle();}
const rowsOf=(v:ReactTestRenderer)=>v.root.findAllByProps({className:'admin-clickable-row'});
const changes=(calls:Call[])=>calls.filter(c=>c.method!=='GET').map(c=>`${c.method} ${c.path.split('/').pop()}`);

const applicant=(n:number)=>({id:uuid(n),full_name:`Dr. Number ${n}`,license_number:`A${n}`,license_authority:'KMPDC',license_country:'KE',primary_specialty:'GP',current_hospital:'H',experience_years:1,verified_phone:'+254700000000',qualifications:[],created_at:'2026-12-01T00:00:00Z'}) as unknown as PendingDoctorVerification;

test('Approve decides the application on screen, also after another one joined the queue',async()=>{
  await withServer(()=>[],async()=>{
    const decided:string[]=[];let accept=false;
    const page=(queue:PendingDoctorVerification[])=><DoctorVerification queue={queue} busy={false} onDecide={async(action,id)=>{decided.push(`${action} ${id}`);return accept;}}/>;
    const v=await render(page([applicant(1)]));
    await act(async()=>rowsOf(v)[0].props.onClick());await settle();
    await act(async()=>v.update(page([applicant(2),applicant(1)])));await settle();
    assert.match(text(v),/Dr\. Number 1/);
    await press(v,'Approve');
    assert.deepEqual(decided,[`approve ${uuid(1)}`]);
    assert.ok(button(v,'Approve'),'a refused decision keeps the application open');
    accept=true;await press(v,'Approve');
    assert.equal(button(v,'Approve'),undefined);
    await act(async()=>v.unmount());
  });
});

test('deciding the only application of page 2 goes back to page 1, not to an empty page',async()=>{
  await withServer(()=>[],async()=>{
    const page=(n:number)=><DoctorVerification queue={Array.from({length:n},(_,i)=>applicant(i+1))} busy={false} onDecide={async()=>true}/>;
    const v=await render(page(21));
    await act(async()=>v.root.findByProps({'aria-label':'Next page'}).props.onClick());
    assert.equal(rowsOf(v).length,1);
    await act(async()=>v.update(page(20)));
    assert.equal(rowsOf(v).length,20);
    await act(async()=>v.unmount());
  });
});

test('an entry that waits for its time leaves that queue before it goes live now',async()=>{
  const steps:string[]=[];let version=4;
  await withServer(c=>{steps.push(c.path.split('/').pop()!);return {...ARTICLE,status:({unpublish:'DRAFT',submit:'PENDING_REVIEW',approve:'APPROVED',publish:'PUBLISHED'} as Record<string,string>)[steps.at(-1)!],version:++version};},async()=>{
    assert.equal((await publishEntry({...ARTICLE,status:'SCHEDULED',scheduled_for:later} as never)).status,'PUBLISHED');
  });
  assert.equal(steps[0],'unpublish');assert.equal(steps.at(-1),'publish');
});

test('a doctor whose verification was withdrawn is listed, not a crash',async()=>{
  const row={...applicant(3),phone_number:'x',professional_verification_status:'REVOKED',is_on_duty:false,consultations_count:0};
  await withServer(()=>[row],async()=>{
    const v=await render(<DoctorVerification queue={[]} busy={false} onDecide={async()=>true}/>);
    const all=v.root.findAllByProps({role:'tab'}).find(t=>/^All/.test(words(t as unknown as Node)))!;
    await act(async()=>all.props.onClick());
    assert.match(text(v),/Dr\. Number 3.*Withdrawn/);
    await act(async()=>v.unmount());
  });
});

const ARTICLE={id:uuid(1),title_en:'World AIDS Day',title_sw:'',body_en:'Text',body_sw:'',category_id:uuid(5),tags:[],featured:false,sensitive:true,video_url:'',author_id:uuid(9),author_name:'E',version:4,content_version:1,approved_version:1,published_at:null,archived_at:null,created_at:'2026-12-01T00:00:00Z',updated_at:'2026-12-01T00:00:00Z',cover_image_id:null,standalone_quiz:false};
const CATEGORY={id:uuid(5),name_en:'PrEP',name_sw:'PrEP',sensitive:true,topic_key:'PREP'};
const later='2099-01-05T06:00:00Z';
/** Changes the title of a scheduled article and presses Update. */
async function updateScheduled(when:string,refuse=''){
  let row:Record<string,unknown>={...ARTICLE,status:'SCHEDULED',scheduled_for:when};let seen:Call[]=[];let closed='';let page='';
  const to:Record<string,string>={submit:'PENDING_REVIEW',approve:'APPROVED',publish:'PUBLISHED',schedule:'SCHEDULED',unpublish:'DRAFT'};
  await withServer(c=>{
    if(c.path.endsWith('/article-categories'))return [CATEGORY];
    if(c.method==='PATCH')return row={...row,...(c.body.content as object),status:'DRAFT',scheduled_for:null,version:Number(row.version)+1};
    const step=c.path.split('/').pop()!;if(c.method!=='POST'||!to[step])return row;
    if(step===refuse)return 500;
    return row={...row,status:to[step],version:Number(row.version)+1,scheduled_for:c.body.scheduled_for??null};
  },async calls=>{
    const v=await render(<NavigationGuard><ArticleEditor initial={row as never} categories={[CATEGORY] as never} onSaved={()=>{}} onClose={(m?:string)=>{closed=m??'';}}/></NavigationGuard>);
    assert.doesNotMatch(text(v),/Live in the Patient app/);
    const title=v.root.findAllByType('input').find(i=>i.props.maxLength===160)!;
    await act(async()=>title.props.onChange({target:{value:'World AIDS Day 2026'}}));
    await press(v,'Update');seen=calls;page=text(v);
    await act(async()=>v.unmount());
  });
  return {row,steps:changes(seen),closed,page};
}
test('updating a scheduled article keeps its publishing time',async()=>{
  const r=await updateScheduled(later);
  assert.equal(r.row.status,'SCHEDULED');assert.equal(r.row.scheduled_for,later);assert.equal(r.row.title_en,'World AIDS Day 2026');
  assert.ok(!r.steps.includes('POST publish'),r.steps.join());assert.match(r.closed,/^Scheduled/);
});
test('a scheduled article whose time has passed is published, and a lost time is said',async()=>{
  const due=await updateScheduled('2026-01-01T00:00:00Z');
  assert.equal(due.row.status,'PUBLISHED');assert.match(due.closed,/^Published/);
  const lost=await updateScheduled(later,'schedule');
  assert.notEqual(lost.row.status,'PUBLISHED');assert.equal(lost.closed,'');assert.match(lost.page,/now a draft and will not be published at its time/);
});

const CAMPAIGN={id:uuid(1),created_by:uuid(9),title_en:'Free testing',title_sw:'Upimaji',body_en:'Come',body_sw:'Njoo',audience:'PATIENTS',version:4,content_version:1,approved_content_version:1,created_at:'2026-12-20T00:00:00Z',updated_at:'2026-12-20T00:00:00Z'};
async function campaign(refuse:string,run:(v:ReactTestRenderer,state:()=>Record<string,unknown>,calls:Call[])=>Promise<void>){
  const rows:Record<string,Record<string,unknown>>={[uuid(1)]:{...CAMPAIGN,status:'SCHEDULED',scheduled_for:later},[uuid(2)]:{...CAMPAIGN,id:uuid(2),title_en:'Second',status:'DRAFT',scheduled_for:null}};
  const to:Record<string,string>={submit:'PENDING_REVIEW',approve:'APPROVED',schedule:'SCHEDULED',pause:'PAUSED'};
  await withServer(c=>{
    if(/audience/.test(c.path))return {eligible_count:120};
    if(/stats/.test(c.path))return {audience_count:0,queued:0,sent_to_provider:0,deferred_by_preference_or_quiet_hours:0,retry_pending:0,permanently_failed:0};
    if(c.path.startsWith('/admin/activity')){
      const old=c.path.includes('before=');
      return {items:[{id:uuid(old?21:20),at:'2026-12-21T00:00:00Z',actor_role:'ADMIN',actor_email:'a@example.test',is_you:false,action:old?'CAMPAIGN_CREATE':'CAMPAIGN_EDIT',resource_type:'CAMPAIGN',resource_id:uuid(old?1:2),result:'SUCCESS'}],next_before:old?null:'2026-12-21T00:00:00Z'};
    }
    const [,,,key,step]=c.path.split('/');const row=rows[key];if(!row)return Object.values(rows);
    if(c.method==='PATCH')return rows[key]={...row,...(c.body.content as object),status:'DRAFT',version:Number(row.version)+1};
    if(c.method==='POST'&&step===refuse)return 500;
    if(c.method==='POST'&&to[step])return rows[key]={...row,status:to[step],version:Number(row.version)+1,...(c.body.scheduled_for?{scheduled_for:c.body.scheduled_for}:{})};
    return row;
  },async calls=>{
    const v=await render(<NavigationGuard><CampaignManager/></NavigationGuard>);
    await act(async()=>rowsOf(v)[0].props.onClick());await settle();
    await run(v,()=>rows[uuid(1)],calls);await act(async()=>v.unmount());
  });
}
const typeTitle=(v:ReactTestRenderer,value:string)=>act(async()=>v.root.findByProps({id:'cmp-title'}).props.onChange({target:{value}}));
test('saving a change in a scheduled campaign keeps it scheduled for the same time',async()=>{
  await campaign('',async(v,state)=>{
    await typeTitle(v,'Free testing Saturday');await press(v,'Save changes');
    assert.equal(state().status,'SCHEDULED');assert.equal(new Date(String(state().scheduled_for)).getTime(),Date.parse(later));assert.equal(state().title_en,'Free testing Saturday');
  });
  await campaign('schedule',async(v,state)=>{
    await typeTitle(v,'Free testing Saturday');await press(v,'Save changes');
    assert.notEqual(state().status,'SCHEDULED');assert.match(text(v),/now a draft and will not be sent/);
    assert.doesNotMatch(words(v.root.findByProps({className:'afya-page-head'}) as unknown as Node),/Scheduled for/,'a draft shows no sending time');
  });
});
test('leaving a campaign with unsaved text asks first, and its history reaches old entries',async()=>{
  await campaign('',async(v,_state,calls)=>{
    await press(v,'Show');
    assert.match(text(v),/CAMPAIGN_CREATE/);assert.doesNotMatch(text(v),/CAMPAIGN_EDIT/);
    await typeTitle(v,'Unsaved words');
    await act(async()=>v.root.findByProps({'aria-label':'Back to campaigns'}).props.onClick());await settle();
    assert.equal(v.root.findAllByProps({role:'alertdialog'}).length,1);
    assert.equal(v.root.findByProps({id:'cmp-title'}).props.value,'Unsaved words');
    await press(v,'Keep editing');await press(v,'Pause');
    assert.equal(v.root.findAllByProps({role:'alertdialog'}).length,1);assert.deepEqual(changes(calls),[]);
  });
});

const PATIENT={key:uuid(1),backendId:uuid(1),id:'#PT-1',name:'Amina Test',gender:'FEMALE',consultationsCount:3,lastConsultAt:'2026-12-20T09:00:00Z',visits:[],vaultRecords:[]} as unknown as PatientRecordItem;
test('a list or record that did not load says so and offers Retry, never "none yet"',async()=>{
  let retried=0;const retry=()=>{retried++;};let answer:unknown=404;
  await withServer(()=>answer,async calls=>{
    const list=await render(<PatientsDirectory onOpen={()=>{}}/>);
    assert.match(text(list),/Patients could not be loaded/);assert.doesNotMatch(text(list),/No patients yet/);
    answer={totals:{patients:0,active:0,video:0,chat:0,genders:[],matching:0},patients:[]};const before=calls.length;await press(list,'Retry');
    assert.equal(calls.length,before+1);assert.match(text(list),/No patients yet/);assert.doesNotMatch(text(list),/could not be loaded/);
    await act(async()=>list.unmount());
  });
  const record=await render(<PatientRecord patient={PATIENT} onBack={()=>{}} onExport={()=>{}} onErase={()=>{}} busy={false} load="failed" onRetry={retry} loadPeerSessions={async()=>[]}/>);
  assert.match(text(record),/full record could not be loaded/);assert.doesNotMatch(text(record),/No visits yet/);await press(record,'Retry');
  assert.equal(retried,1);
  const ready=await render(<PatientRecord patient={PATIENT} onBack={()=>{}} onExport={()=>{}} onErase={()=>{}} busy={false} loadPeerSessions={async()=>[]}/>);
  assert.match(text(ready),/No visits yet/);
  for(const v of [record,ready])await act(async()=>v.unmount());
});

test('exports and evidence use the days and times of Kenya',()=>{
  const from='2026-10-31T21:00:00Z',to='2026-11-30T21:00:00Z';
  const rows=indicatorRows({period:{from,to},peer:{},doctor:{}} as never,'November',null);
  assert.deepEqual(rows[1].slice(0,3),['November','2026-11-01','2026-11-30']);
  assert.equal(programmeFileName('csv',new Date('2026-12-26T22:00:00Z')),'ghi-programme-2026-12-27.csv');
  assert.match(kenyaTime('2026-12-26T21:30:00.123Z'),/27 Dec 2026.*0?0:30:00.* EAT$/);
  assert.equal(kenyaTime('CONFIRMED'),'CONFIRMED');
});

test('crash reports are sent from signed-in pages only, and large images are not cut',async()=>{
  const g=globalThis as unknown as Record<string,unknown>;const before=g.window;
  const {diagnostic}=await import('../src/lib/diagnostics');
  await withServer(()=>({}),async calls=>{
    for(const [path,sent] of [['/login',0],['/invite',0],['/forgot-password',0],['/',1]] as const){
      calls.length=0;g.window={location:{pathname:path}};
      diagnostic('render-error',new Error(`crash on ${path}`));await settle();
      assert.equal(calls.filter(c=>c.path==='/api/diagnostics').length,sent,path);
    }
  });
  if(before===undefined)delete g.window;else g.window=before;
  const limit=/proxyClientMaxBodySize: '(\d+)mb'/.exec(readFileSync(new URL('../next.config.js',import.meta.url),'utf8'));
  assert.ok(limit&&Number(limit[1])*1024*1024>MAX_ADMIN_IMAGE_UPLOAD);
});
