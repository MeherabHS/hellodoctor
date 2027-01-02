// Edge cases 2027-01-01, EC-33: a refused picture took a live article away
// from patients, and a planned one lost its time.
import React from 'react';
import test from 'node:test';
import assert from 'node:assert/strict';
import {act,create,type ReactTestRenderer} from 'react-test-renderer';
import {NavigationGuard} from '../src/components/navigation/NavigationGuard';
import {ArticleEditor} from '../src/components/blogs/ArticleEditor';
import {VideoEditor} from '../src/components/blogs/VideoEditor';
import {CoverPicker} from '../src/components/blogs/CoverPicker';
import {blankArticle,type AdminArticle,type ArticleCategory} from '../src/lib/blogContent';
import {persistEntry,publishSaved} from '../src/lib/entryPublish';

const id='00000000-0000-4000-8000-000000000001';
const category={id:'prep',name_en:'PrEP',name_sw:'PrEP',sensitive:true,topic_key:'PREP'} as ArticleCategory;
const picture=()=>new File([new Uint8Array([1])],'talk.jpg',{type:'image/jpeg'});
// The browser's picture preview; not what is tested here.
(globalThis as Record<string,unknown>).FileReader??=class{result='';onload?:()=>void;readAsDataURL(){}abort(){}};
const soon=new Date(Date.now()+86_400_000).toISOString();

/** The server's rules: text or a picture makes the entry a draft. */
function server(status:string,fail:{cover?:'refused'|'lost';text?:boolean;publish?:boolean}={}){
  let a={...blankArticle(),id,title_en:'PEP',body_en:'Go now.',category_id:'prep',status,version:4,content_version:2,cover_image_id:null,
    scheduled_for:status==='SCHEDULED'?soon:null} as unknown as AdminArticle;
  const before=a;const calls:string[]=[];
  const change=(c:object)=>{a={...a,...c,version:a.version+1};};
  const answer=(s:number,data:unknown)=>new Response(JSON.stringify(s===200?{success:true,data}:{success:false,error:{code:'X',message:data}}),{status:s,headers:{'Content-Type':'application/json'}});
  const fetch=async(url:RequestInfo|URL,init?:RequestInit)=>{
    const path=String(url).replace('/api/proxy','').split('?')[0],method=init?.method||'GET';
    if(path.startsWith('/api/article-media/')&&method!=='POST')return new Response(null,{status:404});
    if(path.startsWith('/api/article-media/')){
      calls.push('picture');
      if(fail.cover==='refused')return answer(422,'Image MIME type must match JPEG or PNG bytes.');
      change({status:'DRAFT',scheduled_for:null,cover_image_id:'new'});
      if(fail.cover==='lost')throw new TypeError('fetch failed');
      return answer(200,a);
    }
    const step=path.match(/\/(submit|approve|publish|schedule|unpublish|archive)$/)?.[1];
    if(step){
      calls.push(step);if(fail.publish&&step==='publish')return answer(503,'away');const body=JSON.parse(String(init!.body));
      if(body.version!==a.version)return answer(409,'changed');
      change({status:{submit:'PENDING_REVIEW',approve:'APPROVED',publish:'PUBLISHED',schedule:'SCHEDULED',unpublish:'DRAFT',archive:'ARCHIVED'}[step],scheduled_for:body.scheduled_for??null});
      return answer(200,a);
    }
    if(method==='PATCH'){
      calls.push('text');if(fail.text)return answer(503,'away');
      change({...JSON.parse(String(init!.body)).content,status:'DRAFT',scheduled_for:null});return answer(200,a);
    }
    return answer(200,a);
  };
  return {before,calls,fetch:fetch as typeof globalThis.fetch,get now(){return a;}};
}
async function using<T>(s:{fetch:typeof globalThis.fetch},work:()=>Promise<T>){const real=globalThis.fetch;globalThis.fetch=s.fetch;try{return await work();}finally{globalThis.fetch=real;}}
const text={...blankArticle(),title_en:'PEP',body_en:'Go now. Day and night.',category_id:'prep'};

for(const status of ['PUBLISHED','SCHEDULED'])test(`${status}: a refused picture changes nothing at all`,()=>{
  const s=server(status,{cover:'refused'});
  return using(s,async()=>{
    await assert.rejects(persistEntry(id,s.before,text,true,picture()),/Nothing was changed.*not a real JPEG or PNG/);
    assert.deepEqual(s.now,s.before);
    assert.deepEqual(s.calls,['picture'],'the text was not sent either');
  });
});

test('both are saved, and the entry is back where it was',async()=>{
  for(const status of ['PUBLISHED','SCHEDULED']){
    const s=server(status);
    await using(s,async()=>publishSaved(await persistEntry(id,s.before,text,true,picture()),s.before));
    assert.equal(s.now.status,status);assert.equal(s.now.scheduled_for,s.before.scheduled_for);
    assert.equal(s.now.cover_image_id,'new');assert.equal(s.now.body_en,text.body_en);
  }
});

test('the picture is in and the text fails: the entry goes back to where it was',async()=>{
  for(const status of ['PUBLISHED','SCHEDULED']){
    const s=server(status,{text:true});
    await using(s,()=>assert.rejects(persistEntry(id,s.before,text,true,picture()),/new text is not.*still here on your screen/));
    assert.equal(s.now.status,status);assert.equal(s.now.scheduled_for,s.before.scheduled_for);assert.equal(s.now.body_en,'Go now.');
  }
});

test('an upload whose answer got lost is looked up, not repeated or denied',async()=>{
  const s=server('PUBLISHED',{cover:'lost'});
  await using(s,async()=>publishSaved(await persistEntry(id,s.before,text,true,picture()),s.before));
  assert.deepEqual(s.calls,['picture','text','submit','approve','publish']);
  assert.equal(s.now.status,'PUBLISHED');assert.equal(s.now.body_en,text.body_en);
});

test('a draft still saves its text first, so a refused picture cannot lose it',async()=>{
  const s=server('DRAFT',{cover:'refused'});
  await using(s,()=>assert.rejects(persistEntry(id,s.before,text,true,picture())));
  assert.deepEqual(s.calls,['text','picture']);assert.equal(s.now.body_en,text.body_en);
});

test('a quiz is not put back live without its questions, and the message says so',async()=>{
  const s=server('PUBLISHED',{text:true});
  await using(s,()=>assert.rejects(persistEntry(id,s.before,text,true,picture(),true),/draft now, so patients cannot see it/));
  assert.deepEqual(s.calls,['picture','text']);assert.equal(s.now.status,'DRAFT');
});

test('a live entry that could not go live again says that patients cannot see it',async()=>{
  const s=server('PUBLISHED',{publish:true});
  await using(s,async()=>{const saved=await persistEntry(id,s.before,text,true,null);await assert.rejects(publishSaved(saved,s.before),/draft now, so patients cannot see it/);});
  const d=server('DRAFT',{publish:true});
  await using(d,async()=>{const saved=await persistEntry(id,d.before,text,true,null);await assert.rejects(publishSaved(saved,d.before),e=>!/draft now/.test((e as Error).message));});
});

test('an own picture chosen while the YouTube cover loads does not lock the buttons',async()=>{
  const fetchBefore=globalThis.fetch;globalThis.fetch=(()=>new Promise(()=>{})) as typeof fetch;let view:ReactTestRenderer|undefined;
  const video={...server('PUBLISHED').before,video_url:'https://youtu.be/dQw4w9WgXcQ'} as AdminArticle;
  try{
    await act(async()=>{view=create(<NavigationGuard><VideoEditor initial={video} categories={[category]} onSaved={()=>{}} onClose={()=>{}}/></NavigationGuard>);});
    const shown=()=>JSON.stringify(view!.toJSON());
    assert.match(shown(),/Fetching the YouTube cover/);
    await act(async()=>{view!.root.findByType(CoverPicker).props.onFile(picture());});
    assert.doesNotMatch(shown(),/Fetching the YouTube cover|Working…/);assert.match(shown(),/"Update"/);
  }finally{if(view)act(()=>view!.unmount());globalThis.fetch=fetchBefore;}
});

test('in the editor the new words stay, and a good picture finishes the job',async()=>{
  const fail:{cover?:'refused'}={cover:'refused'};const s=server('PUBLISHED',fail);let closed='';
  await using(s,async()=>{
    let view!:ReactTestRenderer;
    await act(async()=>{view=create(<NavigationGuard><ArticleEditor initial={s.before} categories={[category]} onSaved={()=>{}} onClose={m=>{closed=m??'';}}/></NavigationGuard>);});
    const box=()=>view.root.findByProps({id:'art-body'});
    const update=()=>view.root.findAllByType('button').find(b=>b.children.join('')==='Update')!;
    await act(async()=>{box().props.onChange({target:{value:text.body_en}});});
    await act(async()=>{view.root.findByType(CoverPicker).props.onFile(picture());});
    await act(async()=>{await update().props.onClick();});
    assert.match(JSON.stringify(view.toJSON()),/Nothing was changed/);
    assert.equal(box().props.value,text.body_en);assert.equal(s.now.status,'PUBLISHED');
    fail.cover=undefined;
    await act(async()=>{await update().props.onClick();});
    assert.match(closed,/Published/);assert.equal(s.now.body_en,text.body_en);assert.equal(s.now.status,'PUBLISHED');
    act(()=>view.unmount());
  });
});

// Edge case EC-35: Unpublish and Archive threw away what was not saved yet.
for(const name of ['Unpublish','Archive'] as const)test(`${name} with unsaved words`,async()=>{
  const s=server('PUBLISHED');const asked:string[]=[];const windowBefore=globalThis.window;
  globalThis.window={addEventListener(){},removeEventListener(){},confirm(m:string){asked.push(m);return asked.length>1;}} as unknown as Window&typeof globalThis;
  try{await using(s,async()=>{
    let view!:ReactTestRenderer;
    await act(async()=>{view=create(<NavigationGuard><ArticleEditor initial={s.before} categories={[category]} onSaved={()=>{}} onClose={()=>{}}/></NavigationGuard>);});
    const box=()=>view.root.findByProps({id:'art-body'});
    const press=(label:string)=>act(async()=>{await view.root.findAllByType('button').find(b=>b.children.join('')===label)!.props.onClick();});
    await act(async()=>{box().props.onChange({target:{value:text.body_en}});});
    await press(name);
    if(name==='Unpublish'){
      assert.equal(s.now.status,'DRAFT');assert.equal(box().props.value,text.body_en,'still on the screen');
      assert.match(JSON.stringify(view.toJSON()),/still here but not saved yet/);
      await press('Save draft');assert.equal(s.now.body_en,text.body_en,'and can be saved');
    }else{
      // Cancel keeps both the entry and the words; only a yes archives.
      assert.match(asked[0],/changes that are not saved yet/);assert.equal(s.now.status,'PUBLISHED');assert.equal(box().props.value,text.body_en);
      await press(name);assert.equal(s.now.status,'ARCHIVED');
    }
    act(()=>view.unmount());
  });}finally{globalThis.window=windowBefore;}
});
