import React from 'react';
import test,{type TestContext} from 'node:test';
import assert from 'node:assert/strict';
import {act,create,type ReactTestInstance,type ReactTestRenderer} from 'react-test-renderer';
import {AdminSidebar} from '../src/components/shell/AdminSidebar';
import {ActivityLogPage} from '../src/components/team/ActivityLogPage';
import {labelCells} from '../src/components/ui/TableLabels';
import {setCurrentLocale} from '../src/lib/i18n/core';

// The Admin website on a phone (product owner, 2026-12-27): the sidebar is a
// menu over the page and a table row is a card.
type Node=string|ReactTestInstance;
const words=(n:Node):string=>typeof n==='string'?n:n.children.map(words).join('');

/** Just enough of a browser for the menu; `press` and `widen` act like a person. */
function browser(t:TestContext){
  const keys=new Set<(e:{key:string})=>void>();const widths=new Set<()=>void>();const page=new Set<string>();const focused:string[]=[];
  const stub=(name:string,value:unknown)=>{const had=Object.getOwnPropertyDescriptor(globalThis,name);Object.defineProperty(globalThis,name,{value,configurable:true,writable:true});t.after(()=>{if(had)Object.defineProperty(globalThis,name,had);else Reflect.deleteProperty(globalThis,name);});};
  stub('document',{activeElement:{focus:()=>focused.push('before')},getElementById:(id:string)=>id==='adminMain'?{setAttribute:(a:string)=>page.add(a),removeAttribute:(a:string)=>page.delete(a)}:null,
    addEventListener:(_:string,f:(e:{key:string})=>void)=>keys.add(f),removeEventListener:(_:string,f:(e:{key:string})=>void)=>keys.delete(f)});
  stub('window',{matchMedia:()=>({addEventListener:(_:string,f:()=>void)=>widths.add(f),removeEventListener:(_:string,f:()=>void)=>widths.delete(f)})});
  return {page,focused,listeners:()=>keys.size+widths.size,press:(key:string)=>keys.forEach(f=>f({key})),widen:()=>widths.forEach(f=>f())};
}
function Shell({onNavigate=()=>{}}:{onNavigate?:(p:string)=>void}){
  const [open,setOpen]=React.useState(false);
  return <><button id="opener" onClick={()=>setOpen(true)}/><AdminSidebar active="command" onNavigate={p=>{setOpen(false);onNavigate(p);}} menuOpen={open} onCloseMenu={()=>setOpen(false)} footer={<i>language</i>}/></>;
}

test('the phone menu blocks the page while open and closes in every way',async t=>{
  const b=browser(t);let v!:ReactTestRenderer;const went:string[]=[];
  await act(async()=>{v=create(<Shell onNavigate={p=>went.push(p)}/>,{createNodeMock:()=>({focus:()=>b.focused.push('close')})});});
  t.after(()=>act(()=>v.unmount()));
  const isOpen=()=>String(v.root.findByType('aside').props.className).split(' ').includes('open');
  const open=()=>act(async()=>v.root.findByProps({id:'opener'}).props.onClick());
  assert.ok(!isOpen()&&!b.page.has('inert')&&b.listeners()===0,'closed at first');

  const ways:[string,()=>void][]=[
    ['Escape',()=>b.press('Escape')],
    ['the page behind it',()=>v.root.findByProps({className:'admin-menu-backdrop'}).props.onClick()],
    ['the close button',()=>v.root.findByProps({className:'admin-menu-close'}).props.onClick()],
    ['a wider window',()=>b.widen()],
    ['choosing a page',()=>v.root.findByProps({id:'adminNav-campaigns'}).props.onClick()],
  ];
  for(const [name,close] of ways){
    b.focused.length=0;await open();
    assert.ok(isOpen()&&b.page.has('inert'),`open before ${name}`);
    assert.deepEqual(b.focused,['close']);
    await act(async()=>b.press('a'));assert.ok(isOpen(),'other keys do nothing');
    await act(async()=>close());
    assert.ok(!isOpen()&&!b.page.has('inert')&&b.listeners()===0,`closed by ${name}`);
    assert.deepEqual(b.focused,['close','before'],'the focus goes back');
  }
  assert.deepEqual(went,['campaigns']);
});

test('each cell carries the name of its column, and only that',()=>{
  const cell=(colSpan=1)=>({colSpan,dataset:{} as Record<string,string>});
  const rows=[[cell(),cell(),cell()],[cell(3)]];
  const table={querySelectorAll:(q:string)=>q==='thead th'?[{textContent:' Patient '},{textContent:'Status'},{textContent:null}]:rows.map(cells=>({cells}))};
  labelCells({querySelectorAll:()=>[table]} as unknown as ParentNode);
  assert.deepEqual(rows.map(r=>r.map(c=>c.dataset.label)),[['Patient','Status',''],['']]);
});

test('the Activity Log names every decision about a doctor in both languages',async t=>{
  browser(t);
  const codes=['VERIFY','REJECT','REVOKE','REINSTATE'];
  t.mock.method(globalThis,'fetch',async()=>new Response(JSON.stringify({success:true,data:{next_before:null,items:codes.map((c,i)=>({id:`${i}`,at:'2026-12-27T07:30:00Z',actor_role:'ADMIN',actor_email:'grace.admin@example.test',is_you:false,action:`DOCTOR_PROFESSIONAL_${c}`,resource_type:'DOCTOR_PROFILE',resource_id:'d0000000-0000-4000-8000-000000000001',result:'SUCCESS'}))}})));
  t.after(()=>setCurrentLocale('en'));
  for(const [locale,expected] of [
    ['en',['Verified a doctor',"Rejected a doctor's application","Withdrew a doctor's verification",'Reinstated a doctor']],
    ['sw',['Alimthibitisha daktari','Alikataa ombi la daktari','Aliondoa uthibitisho wa daktari','Alimrejesha daktari']],
  ] as const){
    setCurrentLocale(locale);let v!:ReactTestRenderer;
    await act(async()=>{v=create(<ActivityLogPage/>);});
    await act(async()=>{for(let i=0;i<6;i++)await new Promise(r=>setImmediate(r));});
    const shown=v.root.findByType('tbody').findAllByType('tr').map(r=>words(r.findAllByType('td')[2]));
    act(()=>v.unmount());
    assert.deepEqual(shown,expected);
  }
});
