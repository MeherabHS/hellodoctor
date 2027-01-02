import React from 'react';
import test,{type TestContext} from 'node:test';
import assert from 'node:assert/strict';
import {act,create,type ReactTestInstance,type ReactTestRenderer} from 'react-test-renderer';
import {ThemeSwitch} from '../src/components/shell/ThemeSwitch';
import {AdminProfilePage} from '../src/components/team/AdminProfilePage';
import {roleOf,signedBy} from '../src/lib/adminTitle';
import {setCurrentLocale} from '../src/lib/i18n/core';
import * as relay from '../src/app/api/proxy/[...path]/route';
import type {MyDetails} from '../src/lib/profileApi';
import {normalizeTheme} from '../src/lib/theme';

// An Admin's name and job title, and light or dark (product owner, 2027-01-02).
type Node=string|ReactTestInstance;
const words=(n:Node):string=>typeof n==='string'?n:n.children.map(words).join('');
const flush=()=>act(async()=>{for(let i=0;i<8;i++)await new Promise(r=>setImmediate(r));});
const render=async(t:TestContext,node:React.ReactElement)=>{let v!:ReactTestRenderer;await act(async()=>{v=create(node);});t.after(()=>act(()=>v.unmount()));await flush();return v;};
const give=(t:TestContext,values:Record<string,unknown>)=>{for(const [name,value] of Object.entries(values)){
  const had=Object.getOwnPropertyDescriptor(globalThis,name);Object.defineProperty(globalThis,name,{value,configurable:true,writable:true});
  t.after(()=>{if(had)Object.defineProperty(globalThis,name,had);else Reflect.deleteProperty(globalThis,name);});}};

const ME={email:'founder@example.test',phone:'+254700000001',created_at:'2026-12-01T08:00:00Z',level:'FOUNDING',full_name:null,title:null};
async function profile(t:TestContext,me:object,answer=()=>new Response(JSON.stringify({success:true,data:{}}))){
  const sent:{path:string;method?:string;body:unknown}[]=[];const saved:MyDetails[]=[];
  t.mock.method(globalThis,'fetch',async(input:string,init?:RequestInit)=>{
    const path=String(input).replace('/api/proxy','').replace(/\?.*$/,'');
    if(!init?.method||init.method==='GET')return new Response(JSON.stringify({success:true,data:me}));
    sent.push({path,method:init.method,body:JSON.parse(String(init.body))});return answer();
  });
  const v=await render(t,<AdminProfilePage email="founder@example.test" photo={null} onPhotoChanged={()=>{}} onDetailsChanged={d=>{saved.push(d);}}/>);
  const field=(id:string)=>v.root.findAllByProps({id}).find(n=>typeof n.type==='string');
  const form=()=>v.root.findAllByType('form').find(f=>f.findAllByProps({id:'profile-name'}).length)!;
  return {v,sent,saved,field,write:(id:string,value:string)=>act(async()=>{field(id)!.props.onChange({target:{value}});}),
    submit:async()=>{await act(async()=>{form().props.onSubmit({preventDefault(){}});});await flush();},can:()=>!form().findByType('button').props.disabled};
}

test('an Admin gives their own name and job title; a name has no numbers',async t=>{
  const p=await profile(t,ME);
  assert.equal(p.can(),false,'nothing to save yet');
  for(const wrong of ['coolboy76','7 Wanjiru','admin@example.test']){await p.write('profile-name',wrong);await p.submit();assert.ok(words(p.v.root).includes('letters only'),wrong);}
  assert.deepEqual(p.sent,[]);
  await p.write('profile-name','  Wanjiru   Otieno ');await p.write('profile-title','TECHNOLOGY_MANAGER');await p.submit();
  const details={full_name:'Wanjiru Otieno',title:'TECHNOLOGY_MANAGER'};
  assert.deepEqual(p.sent,[{path:'/admin/me/details',method:'PATCH',body:details}]);assert.deepEqual(p.saved,[details]);
  // The site's relay to the server must know the method, or the server never hears of it.
  for(const {method} of p.sent)assert.equal(typeof (relay as Record<string,unknown>)[method!],'function',method);
  assert.ok(words(p.v.root).includes('Saved'));assert.equal(p.can(),false);
});

test('a refused change says so, is not shown as saved and can be sent again',async t=>{
  const p=await profile(t,ME,()=>new Response('{}',{status:503}));
  await p.write('profile-name','Wanjiru Otieno');await p.submit();
  assert.deepEqual(p.saved,[]);assert.ok(!words(p.v.root).includes('Saved'));
  assert.ok(p.v.root.findAllByProps({role:'alert'}).some(n=>words(n)));assert.equal(p.can(),true);
});

test('a Content Admin has a name but chooses no title',async t=>{
  const p=await profile(t,{...ME,level:'CONTENT'});
  assert.ok(p.field('profile-name'));assert.equal(p.field('profile-title'),undefined);
});

test('the title is shown instead of the level, and a PDF is signed with name and email',()=>{
  setCurrentLocale('en');
  assert.equal(roleOf({level:'FOUNDING',title:'TECHNOLOGY_MANAGER'}),'Technology Manager');assert.equal(roleOf({level:'FOUNDING',title:'IT_ADMIN'}),'IT Admin');
  assert.equal(roleOf({level:'FOUNDING'}),'Founding Admin');
  assert.equal(signedBy({full_name:'Wanjiru Otieno',email:'a@example.test'}),'Wanjiru Otieno (a@example.test)');
  // No name yet, or an older server: the email alone. A very long name never pushes the email out.
  assert.equal(signedBy({full_name:null,email:'a@example.test'}),'a@example.test');assert.equal(signedBy({email:'a@example.test'}),'a@example.test');
  const long=signedBy({full_name:'Wanjiru '.repeat(12),email:'a@example.test'})!;assert.ok(long.length<60&&long.endsWith('… (a@example.test)'),long);
});

test('the site follows the computer until this browser chooses, and follows it again after',async t=>{
  setCurrentLocale('en');
  const heard=new Map<string,Set<()=>void>>();const on=(k:string)=>({addEventListener:(n:string,f:()=>void)=>{heard.set(k+n,(heard.get(k+n)??new Set()).add(f));},removeEventListener:(n:string,f:()=>void)=>{heard.get(k+n)?.delete(f);}});
  const fire=(k:string)=>act(async()=>{heard.get(k)?.forEach(f=>f());});
  const media={matches:false,...on('media:')};const page={documentElement:{dataset:{} as {theme?:string}},cookie:''};
  give(t,{window:{...on(''),matchMedia:()=>media,dispatchEvent:(e:Event)=>{heard.get(e.type)?.forEach(f=>f());return true;}},document:page,location:{protocol:'https:'}});
  const v=await render(t,<ThemeSwitch/>);const button=()=>v.root.findByType('button');const dark=()=>button().props['aria-checked'];
  const press=()=>act(async()=>{button().props.onClick({currentTarget:{getBoundingClientRect:()=>({left:900,top:10,width:64,height:34})}});});
  assert.deepEqual([button().props.role,button().props['aria-label'],dark()],['switch','Dark mode',false]);
  media.matches=true;await fire('media:change');assert.equal(dark(),true);assert.equal(page.cookie,'','nothing is kept unless chosen');
  await press();assert.equal(dark(),false);assert.equal(page.documentElement.dataset.theme,'light');assert.match(page.cookie,/^afya_admin_theme=light; path=\/; max-age=31536000; samesite=lax; secure$/);
  await press();assert.equal(dark(),true);assert.equal(page.documentElement.dataset.theme,undefined);assert.match(page.cookie,/^afya_admin_theme=; path=\/; max-age=0;/);
  // The new colours open as a circle from the switch to the farthest corner, unless less motion is wanted.
  const drawn:unknown[][]=[];Object.assign(page,{startViewTransition:(change:()=>void)=>{change();return {ready:Promise.resolve()};}});
  Object.assign(page.documentElement,{animate:(...how:unknown[])=>{drawn.push(how);}});give(t,{innerWidth:1000,innerHeight:800});
  await press();assert.equal(dark(),false,'this computer asks for less motion too');assert.equal(drawn.length,0);
  media.matches=false;await press();assert.equal(dark(),true);assert.equal(drawn.length,1);
  assert.deepEqual(drawn[0][0],{clipPath:['circle(0 at 932px 27px)',`circle(${Math.hypot(932,773)}px at 932px 27px)`]});
  assert.equal((drawn[0][1] as {pseudoElement:string}).pseudoElement,'::view-transition-new(root)');
  await act(async()=>v.unmount());assert.ok([...heard.values()].every(f=>f.size===0),'nothing listens on after the page');
  for(const odd of [undefined,'','blue','dark"><script>'])assert.equal(normalizeTheme(odd),undefined);
});
