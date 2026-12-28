import React,{useEffect} from 'react';
import test from 'node:test';
import assert from 'node:assert/strict';
import {act,create,type ReactTestRenderer} from 'react-test-renderer';
import {clearSoftReads,type DirectoryPart,type PartAsked} from '../src/lib/api';
import {useDirectory} from '../src/lib/useDirectory';
import {typingPause} from './directory-server';

// The directories of patients, doctors and Peer Navigators show one page that
// the server searched, filtered and sorted.
type Person={id:string};type Query={q?:string};
type Answer=DirectoryPart<Person,{people:number}>;
const people=(from:number,to:number):Person[]=>Array.from({length:Math.max(0,to-from)},(_,i)=>({id:`p${from+i}`}));
const some=(all:number)=>(asked:PartAsked):Answer=>({totals:{people:all,matching:all},people:people(asked.offset,Math.min(all,asked.offset+asked.limit))});
const settle=()=>act(async()=>{for(let i=0;i<5;i++)await new Promise(r=>setTimeout(r,2));});

/** A page around the hook; the test answers each question to the server. */
async function mount(answer:(asked:Query&PartAsked)=>Answer|Promise<Answer>){
  clearSoftReads();
  type List=ReturnType<typeof useDirectory<Query,Person,{people:number}>>;
  const asked:(Query&PartAsked)[]=[];let list!:List;const keep=(now:List)=>{list=now;};
  const load=async(query:Query&PartAsked)=>{asked.push(query);return answer(query);};
  function Page({q='',round=0}:{q?:string;round?:number}){const now=useDirectory<Query,Person,{people:number}>(load,{q},round);useEffect(()=>{keep(now);});return null;}
  let view!:ReactTestRenderer;await act(async()=>{view=create(<Page/>);});await settle();
  return {asked,get list(){return list;},show:async(props:{q?:string;round?:number})=>{await act(async()=>view.update(<Page {...props}/>));},close:()=>act(async()=>view.unmount())};
}

test('one page of 20 at a time; another search starts on its first page',async()=>{
  const p=await mount(some(45));
  assert.deepEqual([p.list.people.length,p.list.offset,p.list.totals?.matching,p.list.busy],[20,0,45,false]);
  await act(async()=>p.list.show(40));await settle();
  assert.deepEqual([p.list.people.map(x=>x.id),p.list.offset],[['p40','p41','p42','p43','p44'],40]);
  await p.show({q:'amina'});
  assert.equal(p.list.offset,40,'the old page stays until the answer is there');assert.equal(p.list.busy,true);
  await act(typingPause);
  assert.equal(p.list.offset,0);
  assert.deepEqual(p.asked,[{q:'',limit:20,offset:0},{q:'',limit:20,offset:40},{q:'amina',limit:20,offset:0}]);
  await p.close();
});

test('an answer that comes too late never replaces a newer one',async()=>{
  const waiting:((a:Answer)=>void)[]=[];
  const p=await mount(()=>new Promise(r=>{waiting.push(r);}));
  await p.show({q:'new'});await act(typingPause);
  assert.equal(waiting.length,2);
  waiting[1]({totals:{people:9,matching:1},people:[{id:'new'}]});await settle();
  waiting[0]({totals:{people:9,matching:1},people:[{id:'old'}]});await settle();
  assert.deepEqual(p.list.people,[{id:'new'}]);
  await p.close();
});

test('a refresh reads the same page again and an emptied page goes back to the first',async()=>{
  let all=45;const p=await mount(asked=>some(all)(asked));
  await act(async()=>p.list.show(40));await settle();
  await p.show({round:1});await settle();
  assert.deepEqual([p.asked.at(-1)!.offset,p.list.offset],[40,40]);
  all=30;await p.show({round:2});await settle();
  assert.deepEqual([p.list.offset,p.list.people.length,p.list.totals?.matching],[0,20,30]);
  await p.close();
});

test('a failed page says so, keeps what is on screen and can be tried again',async()=>{
  let down=false;const p=await mount(asked=>{if(down)throw new Error('down');return some(45)(asked);});
  down=true;await act(async()=>p.list.show(20));await settle();
  assert.deepEqual([p.list.failed,p.list.busy,p.list.offset,p.list.people.length],[true,false,0,20]);
  down=false;await act(async()=>p.list.show(20));await settle();
  assert.deepEqual([p.list.failed,p.list.offset],[false,20],'the same page button works again');
  await p.close();
});

test('everybody is read in parts of 1,000, each person once, also when the list moves meanwhile',async()=>{
  let moved=false;
  const p=await mount(asked=>{
    // One person joins at the top after the first part: everybody else moves down by one.
    if(asked.limit===1000&&asked.offset===1000&&!moved){moved=true;return {totals:{people:2501,matching:2501},people:people(999,1999)};}
    return some(moved?2501:2500)(asked);
  });
  p.asked.length=0;let got:Person[]=[];await act(async()=>{got=await p.list.everyone();});
  assert.equal(got.length,2501);assert.equal(new Set(got.map(x=>x.id)).size,2501);
  assert.deepEqual(p.asked.map(a=>a.offset),[0,1000,2000,0,1000,2000],'read a second time');
  await p.close();
});

test('a list that never holds still makes no file',async()=>{
  const p=await mount(asked=>({totals:{people:3,matching:3},people:people(0,asked.limit===1000?2:3)}));
  await assert.rejects(p.list.everyone());
  await p.close();
});
