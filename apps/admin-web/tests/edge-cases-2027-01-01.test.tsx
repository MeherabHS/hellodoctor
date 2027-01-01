import React from 'react';
import test from 'node:test';
import assert from 'node:assert/strict';
import {act,create,type ReactTestRenderer} from 'react-test-renderer';
import {CampaignManager} from '../src/components/campaigns/CampaignManager';
import {NavigationGuard} from '../src/components/navigation/NavigationGuard';

// Edge cases found on 2027-01-01, each with the behaviour it must keep.
type Node=string|{children:Node[]};
const words=(n:Node):string=>typeof n==='string'?n:n.children.map(words).join('');
const settle=()=>act(async()=>{for(let i=0;i<10;i++)await new Promise(r=>setTimeout(r,3));});
const rows=(v:ReactTestRenderer)=>v.root.findAllByProps({className:'admin-clickable-row'}).map(r=>words(r as unknown as Node));

test('EC-37: every campaign is reachable, also an old draft below many newer ones',async()=>{
  const before=globalThis.fetch;const asked:string[]=[];
  let all=Array.from({length:120},(_,i)=>({id:`c-${i}`,title_en:i===119?'Free testing day':`Tip ${i}`,title_sw:'',body_en:'',body_sw:'',audience:'PATIENTS',
    status:i===119?'DRAFT':'COMPLETED',version:1,created_at:'2026-01-01T00:00:00Z',updated_at:'2026-01-01T00:00:00Z',scheduled_for:null}));
  globalThis.fetch=async url=>{
    const at=new URL(String(url).replace('/api/proxy',''),'http://x');asked.push(at.search);
    const offset=Number(at.searchParams.get('offset')??0),limit=Math.min(50,Number(at.searchParams.get('limit')??20));
    const data=all.slice(offset,offset+limit);
    // Another Admin makes one while the first page is read: the rest moves down.
    if(!offset)all=[{...all[0],id:'c-new',title_en:'Made meanwhile'},...all];
    return new Response(JSON.stringify({success:true,data}));
  };
  try{
    let v!:ReactTestRenderer;await act(async()=>{v=create(<NavigationGuard><CampaignManager/></NavigationGuard>);});await settle();
    assert.equal(asked.length,3);assert.equal(rows(v).length,120,'each once');
    await act(async()=>v.root.findByProps({'aria-label':'Status'}).props.onChange({target:{value:'DRAFT'}}));await settle();
    assert.equal(rows(v).length,1);assert.match(rows(v)[0],/Free testing day/);
    await act(async()=>v.unmount());
  }finally{globalThis.fetch=before;}
});
