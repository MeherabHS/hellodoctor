import React from 'react';
import Module from 'node:module';
import test from 'node:test';
import assert from 'node:assert/strict';
import {act,create,type ReactTestRenderer} from 'react-test-renderer';
import {clearSoftReads} from '../src/lib/api';
import {clearStepUpExpiry,setStepUpExpiry} from '../src/lib/stepUp.mjs';
import {directoryPart,typingPause} from './directory-server';
import {allText,readPdf} from './pdf-reader';

// The real Admin page with a stand-in browser and server: a person's full
// record (JSON) needs the Admin's password every time, and is only loaded
// after the server has recorded the download.
const PASSWORD='Correct horse 9!';
const PATIENTS=[1,2].map(n=>({id:`aaaaaaa${n}-0000-4000-8000-000000000001`,full_name:['Amina Otieno','Brian Kiptoo'][n-1],date_of_birth:'2001-01-01',gender:'FEMALE',consultations_count:1,video_count:1,chat_count:0,last_consult_at:'2026-12-01T08:00:00Z',created_at:'2026-11-01T08:00:00Z'}));
const DOCTORS=[1,2].map(n=>({id:`ddddddd${n}-0000-4000-8000-000000000001`,full_name:['Dr. Cate Wairimu','Dr. David Kamau'][n-1],license_number:`KMPDC/${n}`,primary_specialty:'Dermatology',current_hospital:'Coast General',residential_address:'SECRET home',verified_phone:'+254700000001',experience_years:4,is_on_duty:true,professional_verification_status:'VERIFIED',video_count:1,chat_count:2}));

type Node=string|{children:Node[]};
const words=(n:Node):string=>typeof n==='string'?n:n.children.map(words).join('');
const say=(status:number,body:unknown)=>new Response(JSON.stringify(body),{status});
const g=globalThis as unknown as Record<string,unknown>;

async function page(){
  // Node cannot read the page's style sheets, and they are not needed here.
  (Module as unknown as {_extensions:Record<string,()=>void>})._extensions['.css']=()=>{};
  const {default:AdminPortalPage}=await import('../src/app/page');clearSoftReads();
  const requests:{method:string;path:string;body:Record<string,unknown>|null}[]=[];const saved:{name:string;blob:Blob}[]=[];
  const site={requests,saved,reply:()=>say(200,{success:true,data:{recorded:true}}),dossier:()=>200,view:null as unknown as ReactTestRenderer};
  const before={fetch:globalThis.fetch,make:URL.createObjectURL,drop:URL.revokeObjectURL,window:g.window,document:g.document,online:Object.getOwnPropertyDescriptor(navigator,'onLine')};
  const nothing=()=>{};let blob:Blob|null=null;
  URL.createObjectURL=b=>{blob=b as Blob;return 'blob:test';};URL.revokeObjectURL=nothing;
  Object.defineProperty(navigator,'onLine',{value:true,configurable:true});
  g.window={addEventListener:nothing,removeEventListener:nothing,setTimeout,clearTimeout,location:{origin:'http://admin.test',href:'http://admin.test/',assign:nothing},localStorage:{getItem:()=>null,setItem:nothing},history:{length:1},matchMedia:()=>({matches:false,addEventListener:nothing,removeEventListener:nothing})};
  g.document={visibilityState:'visible',documentElement:{dataset:{}},addEventListener:nothing,removeEventListener:nothing,body:{appendChild:nothing},createElement:()=>({href:'',download:'',click(){saved.push({name:this.download,blob:blob!});},remove:nothing})};
  globalThis.fetch=async(url,init)=>{
    const path=String(url).replace('/api/proxy','');const method=init?.method??'GET';
    requests.push({method,path,body:init?.body?JSON.parse(String(init.body)):null});
    if(path.startsWith('/admin/audit/exports')||path.startsWith('/admin/audit/record-exports'))return site.reply();
    const dossier=/^\/admin\/(patients|doctors)\/([^/]+)\/dossier$/.exec(path);
    if(dossier){
      if(site.dossier()!==200)return say(site.dossier(),{success:false,error:{code:'INTERNAL_SERVER_ERROR',message:'x'}});
      const row=[...PATIENTS,...DOCTORS].find(p=>p.id===dossier[2])!;
      return say(200,{success:true,data:dossier[1]==='patients'?{patient:row,encounters:[],vault_records:[]}:{...row,date_of_birth:'1980-05-06',encounters:[]}});
    }
    const lists:Record<string,unknown>={'/admin/system-errors':{items:[]},'/admin/overview':{},'/admin/me':{email:'admin@example.test',created_at:'2026-01-01T00:00:00Z'},
      '/admin/command/telemetry':{active_specialists:0,completed_today:0,active_sessions_count:0,active_streams:[]}};
    if(path.startsWith('/admin/patient-directory'))return say(200,{success:true,data:directoryPart(path,'patients',PATIENTS)});
    if(path.startsWith('/admin/doctor-directory'))return say(200,{success:true,data:directoryPart(path,'doctors',DOCTORS)});
    return say(200,{success:true,data:lists[path.replace(/\?.*$/,'')]??[]});
  };
  await act(async()=>{site.view=create(<AdminPortalPage/>);});await settle();
  return {site,requests,saved,close:async()=>{
    await act(async()=>site.view.unmount());globalThis.fetch=before.fetch;URL.createObjectURL=before.make;URL.revokeObjectURL=before.drop;
    if(before.online)Object.defineProperty(navigator,'onLine',before.online);else delete (navigator as unknown as Record<string,unknown>).onLine;
    for(const key of ['window','document'] as const)if(before[key]===undefined)delete g[key];else g[key]=before[key];
  }};
}
const settle=()=>act(async()=>{for(let i=0;i<8;i++)await new Promise(r=>setTimeout(r,5));});
const button=(v:ReactTestRenderer,label:string)=>v.root.findAllByType('button').find(b=>words(b as unknown as Node).trim()===label);
async function press(v:ReactTestRenderer,label:string){const b=button(v,label);assert.ok(b,`button "${label}"`);await act(async()=>{b.props.onClick({stopPropagation(){}});});await settle();}
async function openPerson(v:ReactTestRenderer,name:string){const row=v.root.findAllByProps({className:'admin-clickable-row'}).find(r=>words(r as unknown as Node).includes(name));assert.ok(row,name);await act(async()=>{row.props.onClick();});await settle();}
/** Opens a page from the sidebar, opening its group first when that is closed. */
async function go(v:ReactTestRenderer,label:string){
  if(!button(v,label))await act(async()=>{v.root.findAllByType('button').filter(b=>b.props['aria-expanded']===false&&words(b as unknown as Node).includes('People')).forEach(b=>b.props.onClick());});
  await press(v,label);
}
const dialog=(v:ReactTestRenderer)=>v.root.findAllByProps({'aria-labelledby':'export-password-title'}).filter(n=>n.type==='section')[0];
const field=(v:ReactTestRenderer)=>dialog(v).findAllByType('input').filter(n=>n.props.type==='password')[0];
async function send(v:ReactTestRenderer,password=PASSWORD){
  await act(async()=>{field(v).props.onChange({target:{value:password}});});
  await act(async()=>{await dialog(v).findByType('form').props.onSubmit({preventDefault(){}});});
}

for(const [kind,sidebar,label,type,people,path,file] of [
  ['patient','Patients Directory','Export data (JSON)','PATIENT',PATIENTS,'patients','hellodoctor-patient-aaaaaaa1-export-'],
  ['doctor','Doctors Directory','Export Data (JSON)','DOCTOR_PROFILE',DOCTORS,'doctors','hellodoctor-doctor-ddddddd1-export-'],
] as const){
  const load=`/admin/${path}/${people[0].id}/dossier`;
  test(`${kind} record: password first, then the audit row, then the record and the file; every time`,async()=>{
    const p=await page();const v=p.site.view;setStepUpExpiry(120);
    try{
      await go(v,sidebar);await openPerson(v,people[0].full_name);
      p.requests.length=0;await press(v,label);
      assert.ok(words(dialog(v) as unknown as Node).includes(`${people[0].full_name}, one person's full record`));
      assert.ok(!p.requests.some(r=>r.path===load||r.method==='POST'),'nothing is asked before the password');
      for(const password of [PASSWORD,'Second typing 2!']){
        if(!dialog(v))await press(v,label);
        assert.equal(field(v).props.value,'');p.requests.length=0;await send(v,password);
        const own=p.requests.filter(r=>r.method==='POST'||r.path===load);
        assert.deepEqual(own.map(r=>r.path),['/admin/audit/record-exports',load],'recorded first, loaded after');
        assert.deepEqual(own[0].body,{resource_type:type,resource_id:people[0].id,current_password:password});
        assert.equal(dialog(v),undefined);
      }
      assert.equal(p.saved.length,2);assert.ok(p.saved[0].name.startsWith(file),p.saved[0].name);
      const json=await p.saved[0].blob.text();assert.ok(json.includes(people[0].full_name)&&!json.includes(PASSWORD));
    }finally{clearStepUpExpiry();await p.close();}
  });

  test(`${kind} record: nothing is loaded or saved when it is refused, fails or is cancelled`,async()=>{
    const p=await page();const v=p.site.view;
    try{
      await go(v,sidebar);await openPerson(v,people[0].full_name);await press(v,label);p.requests.length=0;
      const refused:[()=>Response,string][]=[
        [()=>say(403,{success:false,error:{code:'FORBIDDEN',message:'x'}}),'That password is not correct.'],
        [()=>say(429,{success:false,error:{code:'RATE_LIMIT_EXCEEDED',message:'x'}}),'Too many wrong passwords. Try again in 15 minutes.'],
        [()=>say(404,{success:false,error:{code:'RESOURCE_NOT_FOUND',message:'x'}}),'This record no longer exists.'],
        [()=>say(500,{success:false,error:{code:'INTERNAL_SERVER_ERROR',message:'x'}}),'could not be recorded'],
        [()=>{throw new TypeError('Failed to fetch');},'could not be recorded'],
      ];
      for(const [reply,message] of refused){
        p.site.reply=reply;await send(v,'wrong one');
        assert.ok(words(dialog(v).findByProps({role:'alert'}) as unknown as Node).includes(message),message);assert.equal(field(v).props.value,'');
      }
      assert.ok(!p.requests.some(r=>r.path===load),'the record was never loaded');
      await act(async()=>{field(v).props.onChange({target:{value:PASSWORD}});});const sent=p.requests.length;await press(v,'Cancel');
      assert.equal(dialog(v),undefined);assert.equal(p.requests.length,sent,'Cancel sends nothing');
      // Recorded, but the record does not load: no file, and the window says so.
      p.site.reply=()=>say(200,{success:true,data:{recorded:true}});p.site.dossier=()=>500;
      await press(v,label);await send(v);
      assert.ok(words(dialog(v).findByProps({role:'alert'}) as unknown as Node).includes('The file could not be made. Try again.'));
      assert.equal(p.saved.length,0);
    }finally{await p.close();}
  });

  test(`${kind} record: the person is the one shown when the button was pressed`,async()=>{
    const p=await page();const v=p.site.view;
    try{
      await go(v,sidebar);await openPerson(v,people[0].full_name);await press(v,label);
      // Another record is opened behind the window before the password is sent.
      if(kind==='patient'){await act(async()=>{v.root.findByProps({className:'afya-back-link'}).props.onClick();});await settle();}
      await openPerson(v,people[1].full_name);
      assert.ok(words(dialog(v) as unknown as Node).includes(people[0].full_name));p.requests.length=0;await send(v);
      assert.equal(p.requests.find(r=>r.method==='POST')!.body!.resource_id,people[0].id);
      const json=await p.saved[0].blob.text();assert.ok(json.includes(people[0].full_name)&&!json.includes(people[1].full_name));
    }finally{await p.close();}
  });
}

test('an opened patient keeps the full record while the lists are refreshed, and closes without a trace',async()=>{
  const p=await page();const v=p.site.view;const shown=()=>words(v.root as unknown as Node);
  try{
    await go(v,'Patients Directory');await openPerson(v,'Amina Otieno');
    assert.ok(shown().includes('Back to Patients Directory')&&!shown().includes('Brian Kiptoo'));
    // The person's visits come with the full record, never with a list.
    assert.equal(p.requests.filter(r=>r.path===`/admin/patients/${PATIENTS[0].id}/dossier`).length,1);
    assert.ok(!p.requests.some(r=>r.path==='/admin/patients'||r.path==='/admin/doctors'),'no list is read whole');
    await act(async()=>{v.root.findByProps({className:'afya-back-link'}).props.onClick();});await settle();
    assert.ok(shown().includes('Brian Kiptoo')&&!shown().includes('Back to Patients Directory'));
  }finally{await p.close();}
});

test('the Doctors page downloads its own list, with the search and the signed-in Admin',async()=>{
  const p=await page();const v=p.site.view;
  try{
    await go(v,'Doctors Directory');
    await act(async()=>{v.root.findByProps({placeholder:'Search doctor, Professional registration #, specialty, method...'}).props.onChange({target:{value:'kamau'}});});await act(typingPause);await settle();
    p.requests.length=0;await press(v,'Download PDF');await send(v);
    assert.deepEqual(p.requests.filter(r=>r.method==='POST').map(r=>[r.path,r.body]),[['/admin/audit/exports',{directory:'DOCTORS',rows:1,current_password:PASSWORD}]]);
    const all=allText(readPdf(new Uint8Array(await p.saved[0].blob.arrayBuffer())));
    for(const shown of ['Search: kamau','Dr. David Kamau','KMPDC/2','4 years','Downloaded by admin@example.test'])assert.ok(all.includes(shown),shown);
    assert.ok(!all.includes('Cate')&&!all.includes('SECRET'));
  }finally{await p.close();}
});
