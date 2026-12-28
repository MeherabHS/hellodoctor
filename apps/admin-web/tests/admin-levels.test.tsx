import React from 'react';
import Module from 'node:module';
import test,{type TestContext} from 'node:test';
import assert from 'node:assert/strict';
import {act,create,type ReactTestInstance,type ReactTestRenderer} from 'react-test-renderer';
import {AccountAccessDialog,type AccessChange} from '../src/components/people/AccountAccessDialog';
import {PatientRecord} from '../src/components/people/PatientRecord';
import {AdminTeamPage} from '../src/components/team/AdminTeamPage';
import type {PatientRecordItem} from '../src/data/adminStore';
import {clearSoftReads} from '../src/lib/api';
import {setCurrentLocale} from '../src/lib/i18n/core';

// Two Admin levels, and switching an account off and on (product owner, 2026-12-28).
type Node=string|ReactTestInstance;
const words=(n:Node):string=>typeof n==='string'?n:n.children.map(words).join('');
const flush=()=>act(async()=>{for(let i=0;i<8;i++)await new Promise(r=>setImmediate(r));});
const button=(v:ReactTestRenderer,label:string)=>v.root.findAllByType('button').find(b=>words(b).trim()===label);
const click=async(n:ReactTestInstance|undefined)=>{assert.ok(n,'the button is there');await act(async()=>{n.props.onClick({stopPropagation(){}});});await flush();};
const type=(n:ReactTestInstance,value:string)=>act(async()=>{n.props.onChange({target:{value}});});
const views=new Set<ReactTestRenderer>();const closeAll=()=>{for(const v of views)act(()=>v.unmount());views.clear();};
const render=async(t:TestContext,node:React.ReactElement)=>{let v!:ReactTestRenderer;await act(async()=>{v=create(node);});views.add(v);t.after(closeAll);await flush();return v;};

const METRICS={contacts:12,sessions_held:9,missed:3,attendance_percent:75,patients_reached:8,referrals:4,referrals_booked:3,referrals_held:2,referrals_held_percent:50,referrals_by_peer:[],retention_cohort:0,retention_returned:0,retention_percent:null};
const KPIS={period:{kind:'days',days:30,from:'2026-11-04T00:00:00Z',to:'2026-12-04T00:00:00Z'},peer:METRICS,
  doctor:{booked:20,attended:15,missed:5,cancelled:2,attendance_percent:75,patients_reached:14,doctors_active:3,retention_cohort:10,retention_returned:6,retention_percent:60}};
const admin=(id:string,level:string,more:object={})=>({id,level,email:`${id}@example.test`,phone:'+254700000001',is_active:true,is_you:false,created_at:'2026-12-01T08:00:00Z',invited_by:null,invited_at:null,...more});
const TEAM={admins:[admin('founder','FOUNDING',{is_you:true}),admin('editor','CONTENT'),admin('former','CONTENT',{is_active:false})],
  invitations:[{id:'i1',level:'CONTENT',email:'new@example.test',status:'PENDING',invited_by:'founder@example.test',created_at:'2026-12-01T08:00:00Z',expires_at:'2026-12-01T08:05:00Z'}]};

/** A server that answers what `me` may open and refuses the rest, like the real one. */
function serve(t:TestContext,{me,refuse}:{me?:object|null;refuse?:()=>Response|undefined}={}){
  clearSoftReads();
  const state={me,asked:[] as string[],sent:[] as {path:string;body:Record<string,unknown>}[]};
  t.mock.method(globalThis,'fetch',async(input:string,init?:RequestInit)=>{
    const path=String(input).replace('/api/proxy','').replace(/\?.*$/,'');
    const ok=(data:unknown)=>new Response(JSON.stringify({success:true,data}));
    state.asked.push(path);
    if(path==='/admin/me'&&state.me===null)return new Response('{}',{status:500});
    if(init?.method==='POST'&&path.startsWith('/admin/')){
      state.sent.push({path,body:JSON.parse(String(init.body))});
      return refuse?.()??ok({id:'x',is_active:false,open_bookings_count:0,invitation:TEAM.invitations[0],email_sent:true});
    }
    const answers:Record<string,unknown>={'/admin/me':state.me,'/admin/programme-kpis':KPIS,'/admin/programme-kpis/history':{first_activity:null,months:[]},'/admin/team':TEAM,
      '/admin/articles':{items:[],total:0},'/admin/facilities':{items:[],total:0},'/admin/facility-services':{services:[],counties:[]},'/admin/system-errors':{items:[]},'/admin/overview':{},
      '/admin/command/telemetry':{active_specialists:0,completed_today:0,active_sessions_count:0,active_streams:[]}};
    return ok(path in answers?answers[path]:[]);
  });
  return state;
}

/** Just enough of a browser for the whole portal; `leave` and `back` move to another window and back. */
function browser(t:TestContext){
  const heard=new Map<string,Set<()=>void>>();let here=true;
  const events={addEventListener:(name:string,f:()=>void)=>{heard.set(name,(heard.get(name)??new Set()).add(f));},removeEventListener:(name:string,f:()=>void)=>{heard.get(name)?.delete(f);}};
  const values={
    window:{...events,setTimeout,clearTimeout,location:{origin:'https://admin.test',href:'https://admin.test/',assign(){}},localStorage:{getItem:()=>null,setItem(){}},history:{length:1}},
    document:{...events,visibilityState:'visible',hidden:false,documentElement:{},hasFocus:()=>here},navigator:{onLine:true}};
  // The pages close first: what they clean up is in this window.
  t.after(closeAll);
  for(const [name,value] of Object.entries(values)){
    const had=Object.getOwnPropertyDescriptor(globalThis,name);Object.defineProperty(globalThis,name,{value,configurable:true,writable:true});
    t.after(()=>{if(had)Object.defineProperty(globalThis,name,had);else Reflect.deleteProperty(globalThis,name);});
  }
  const move=(to:boolean,event:string)=>act(async()=>{here=to;heard.get(event)?.forEach(f=>f());});
  return {leave:()=>move(false,'blur'),back:()=>move(true,'focus')};
}
async function portal(t:TestContext){
  // Node cannot read the page's style sheets, and they are not needed here.
  (Module as unknown as {_extensions:Record<string,()=>void>})._extensions['.css']=()=>{};
  const {default:AdminPortalPage}=await import('../src/app/page');
  return render(t,<AdminPortalPage/>);
}
const ME={email:'editor@example.test',phone:'+254700000002',created_at:'2026-12-01T08:00:00Z'};

test('a Content Admin gets the number cards and the content pages, and asks for nothing else',async t=>{
  const screen=browser(t);const s=serve(t,{me:{...ME,level:'CONTENT'}});const v=await portal(t);
  const menu=v.root.findAll(n=>n.type==='button'&&/^adminNav-/.test(String(n.props.id))).map(n=>String(n.props.id).slice(9));
  assert.deepEqual(menu.sort(),['blogs','command','facilities','quizzes','topics','videos']);
  assert.ok(words(v.root).includes('Content Admin'));
  assert.ok(words(v.root).includes('Peer navigation')&&words(v.root).includes('Doctor consultations'));
  for(const gone of ['Custom','Referrals by Peer Navigator','Download'])assert.ok(!words(v.root).includes(gone),gone);
  assert.equal(v.root.findAllByProps({id:'adminGlobalSearchInput'}).length,0);

  for(const page of ['blogs','videos','quizzes','topics','facilities'])await click(v.root.findByProps({id:`adminNav-${page}`}));
  await click(v.root.findByProps({className:'admin-user-pill'}));
  assert.ok(words(v.root).includes('My profile'));
  const allowed=/^\/(api\/alive|admin\/(me|me\/photo|programme-kpis|articles|article-categories|facilities|facility-services))$/;
  assert.deepEqual([...new Set(s.asked)].filter(path=>!allowed.test(path)),[]);

  const marks=words(v.root.findByProps({className:'admin-watermark'}));
  assert.match(marks,/editor@example\.test · \d{1,2} \w+ \d{4}, \d{2}:\d{2}/);
  const cover=()=>v.root.findAllByProps({className:'admin-away'});
  assert.equal(cover().length,0);
  await screen.leave();assert.ok(words(cover()[0]).includes('Hidden while you are in another window'));
  await screen.back();assert.equal(cover().length,0);
});

test('a Founding Admin, and an Admin of an older server, gets the whole portal',async t=>{
  browser(t);
  for(const level of ['FOUNDING',undefined]){
    const s=serve(t,{me:{...ME,level}});const v=await portal(t);
    assert.ok(words(v.root).includes('Founding Admin'));
    for(const group of ['people','operations','content','team'])assert.equal(v.root.findAllByProps({'aria-controls':`adminNavGroup-${group}`}).length,1,group);
    assert.equal(v.root.findAllByProps({id:'adminGlobalSearchInput'}).length,1);
    assert.equal(v.root.findAllByProps({className:'admin-watermark'}).length,0);
    assert.ok(s.asked.includes('/admin/overview'));
    closeAll();
  }
});

test('nothing opens until the level is known',async t=>{
  browser(t);const s=serve(t,{me:null});const v=await portal(t);
  assert.ok(words(v.root).includes('Your profile could not be loaded.'));
  assert.deepEqual([...new Set(s.asked.filter(path=>path.startsWith('/admin/')))],['/admin/me']);
  s.me={...ME,level:'CONTENT'};await click(button(v,'Retry'));
  assert.ok(words(v.root).includes('Content Admin'));
});

test('an invitation carries the chosen level, Content Admin unless chosen otherwise',async t=>{
  const s=serve(t);const v=await render(t,<AdminTeamPage/>);
  const invite=async()=>{
    await type(v.root.findByProps({'aria-label':'Email address to invite'}),'new@example.test');
    await type(v.root.findByProps({'aria-label':'Your current password'}),'Secret 1!');
    await act(async()=>{await v.root.findByType('form').props.onSubmit({preventDefault(){}});});await flush();
  };
  await invite();
  await act(async()=>v.root.findByProps({value:'FOUNDING'}).props.onChange());await invite();
  await invite();
  assert.deepEqual(s.sent.map(r=>r.body.level),['CONTENT','FOUNDING','CONTENT'],'the choice is not kept for the next one');
  assert.deepEqual(s.sent[0],{path:'/admin/team/invitations',body:{email:'new@example.test',level:'CONTENT',current_password:'Secret 1!'}});
});

test('another Admin is switched off with a reason and the password; nobody switches off their own account',async t=>{
  let reply:Response|undefined;const s=serve(t,{refuse:()=>reply});const v=await render(t,<AdminTeamPage/>);
  const row=(name:string)=>v.root.findAllByType('tr').find(r=>words(r).startsWith(`${name}@`))!;
  assert.equal(row('founder').findAllByType('button').length,0);
  assert.ok(words(row('former')).includes('Switched off')&&words(row('former')).includes('Switch on'));
  await click(row('editor').findByType('button'));
  const dialog=()=>v.root.findAllByProps({role:'dialog'}).find(n=>n.type==='section');
  const send=async(reason:string,password:string)=>{
    await type(dialog()!.findByType('textarea'),reason);await type(dialog()!.findByType('input'),password);
    await act(async()=>{await dialog()!.findByType('form').props.onSubmit({preventDefault(){}});});await flush();
  };
  assert.ok(words(dialog()!).includes('Switch off this Admin?')&&words(dialog()!).includes('editor@example.test · Content Admin'));
  await send('   ','Secret 1!');assert.equal(s.sent.length,0,'a reason is needed');
  await send('Left the team.','');assert.equal(s.sent.length,0,'and the password');

  for(const [status,text] of [[403,'That password is not correct.'],[429,'Too many wrong passwords'],[500,'']] as const){
    reply=new Response(JSON.stringify({success:false,error:{code:'X',message:'x'}}),{status});await send('Left the team.','wrong');
    const alert=dialog()!.findByProps({role:'alert'});assert.ok(words(alert).length>5&&words(alert).includes(text),String(status));
    assert.equal(dialog()!.findByType('input').props.value,'','the password is typed again');
    assert.equal(dialog()!.findByType('textarea').props.value,'Left the team.','the reason stays');
  }
  reply=undefined;s.sent.length=0;s.asked.length=0;await send(' Left the team. ','Secret 1!');
  assert.deepEqual(s.sent,[{path:'/admin/accounts/editor/deactivate',body:{reason:'Left the team.',current_password:'Secret 1!'}}]);
  assert.equal(dialog(),undefined);assert.ok(s.asked.includes('/admin/team'),'the list is loaded again');

  await click(row('former').findByType('button'));
  assert.ok(words(dialog()!).includes('Switch on this Admin?')&&words(dialog()!).includes('They can sign in again with the same password.'));
  await send('Came back.','Secret 1!');assert.equal(s.sent.at(-1)!.path,'/admin/accounts/former/reactivate');
});

test('a Patient is switched off from their record, after seeing what is still booked',async t=>{
  t.after(()=>setCurrentLocale('en'));
  const patient:PatientRecordItem={key:'p1',id:'PAT-1',backendId:'p1',userId:'u1',name:'Amina Otieno',chatActive:false,avatar:'',bgColor:'',meta:'',cohort:'',labs:'',category:'',visits:[],vaultRecords:[],accountActive:true};
  const pressed:boolean[]=[];
  const record=(more:Partial<PatientRecordItem>)=>render(t,<PatientRecord patient={{...patient,...more}} busy={false} onBack={()=>{}} onExport={()=>{}} onErase={()=>{}} onAccess={on=>pressed.push(on)} loadPeerSessions={async()=>[]}/>);
  await click(button(await record({}),'Switch off account'));
  const off=await record({accountActive:false});await click(button(off,'Switch on account'));
  assert.ok(words(off.root).includes('Switched off'));assert.deepEqual(pressed,[false,true]);
  for(const unknown of [null,undefined]){const v=await record({accountActive:unknown});assert.ok(!button(v,'Switch off account')&&!button(v,'Switch on account'),'no account, or not loaded yet');}

  const change:AccessChange={userId:'u1',kind:'PATIENT',what:'Amina Otieno · PAT-1',on:false};
  const dialog=async(more:Partial<AccessChange>)=>words((await render(t,<AccountAccessDialog change={{...change,...more}} onClose={()=>{}} onChanged={()=>{}}/>)).root);
  const one=await dialog({openBookings:1});
  assert.ok(one.includes('Switch off this account?')&&one.includes('1 consultation is still booked.')&&one.includes('They get no more messages from the app.'));
  assert.ok((await dialog({openBookings:3})).includes('3 consultations are still booked.'));
  assert.ok(!(await dialog({openBookings:0})).includes('still booked'));
  assert.ok(!(await dialog({openBookings:3,on:true})).includes('still booked'),'bookings matter for switching off only');
  setCurrentLocale('sw');assert.ok((await dialog({openBookings:1})).includes('Uzime akaunti hii?'));
});
