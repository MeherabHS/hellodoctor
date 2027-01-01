// A copied session cookie must be useless elsewhere, and a session must end
// with the browser and after 6 hours (docs/AUTH_SECURITY.md 2.2).
import test from 'node:test';
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import {registerHooks} from 'node:module';
import {openPageUntil,pageIsOpen} from '../src/lib/open-page';
import {forgetSessionKey,keepSessionKey,keepSessionOpen,newSessionKey,sessionProof,signedAddress,signedFetch} from '../src/lib/session-key';
import {openToken,readProof,sealToken} from '../src/lib/session-seal';

type Cookie={value:string;options:Record<string,unknown>};
const jar=new Map<string,Cookie>();
const g=globalThis as Record<string,unknown>;
g.testCookies={get:(name:string)=>jar.get(name),set(name:string,value:string,options:Record<string,unknown>){if(options.maxAge===0)jar.delete(name);else jar.set(name,{value,options});}};
registerHooks({resolve(spec,context,next){
  if(spec!=='next/headers')return next(spec,context);
  return next(new URL('./next-headers.ts',import.meta.url).href,context);
}});
process.env.ENVIRONMENT='test';process.env.BACKEND_URL='http://backend.test';delete process.env.REDIS_URL;
const ORIGIN='https://admin.example.test';g.window={location:{origin:ORIGIN}};
const HOUR=3_600_000;

/** The backend: issues tokens, and remembers what it was asked. */
function backend(family='refresh'){
  const calls:{path:string;bearer:string;body:Record<string,string>}[]=[];let issued=1;
  g.fetch=async(url:string,init:RequestInit={})=>{
    const path=new URL(url).pathname.replace('/api/v1/','');
    calls.push({path,bearer:new Headers(init.headers).get('Authorization')??'',body:init.body?JSON.parse(String(init.body)):{}});
    if(path==='auth/refresh'){issued++;return Response.json({success:true,data:{access_token:`access-${issued}`,refresh_token:`${family}-${issued}`}});}
    return Response.json({success:true,data:{}});
  };
  return calls;
}
async function request(path:string,method='GET',proof?:string|null){
  const signed=proof===undefined?await sessionProof(method,path):proof;
  return new Request(ORIGIN+path,{method,headers:signed?{'X-Session-Proof':signed}:{}});
}
/** `family`: renewals are remembered per token, and real tokens are unique. */
async function signIn(family='refresh'){
  jar.clear();const calls=backend(family);
  const {browserKeyOf,startSession}=await import('../src/lib/session');
  await keepSessionKey(await newSessionKey());
  const key=browserKeyOf(await request('/api/login/verify','POST'));assert.equal(typeof key,'string');
  await startSession(key as string,'access-1',`${family}-1`);
  return calls;
}
/** What an Admin page does: one read through the session. */
async function read(req:Request){
  const {backendUrl,withAdminSession}=await import('../src/lib/session');
  return withAdminSession(req,access=>fetch(`${backendUrl()}/api/v1/admin/overview`,{headers:{Authorization:`Bearer ${access}`}}));
}

test('the cookies hold no usable token and are dropped when the browser closes',async()=>{
  await signIn();
  assert.deepEqual([...jar.keys()].sort(),['hd_admin_access','hd_admin_refresh','hd_admin_session']);
  for(const [name,{value,options}] of jar){
    assert.ok(!value.includes('access-1')&&!value.includes('refresh-1'),name);
    assert.equal(options.maxAge,undefined,`${name} has no lifetime of its own`);assert.equal(options.expires,undefined);
    assert.equal(options.httpOnly,true);
  }
});

test('a refresh while waiting for the code: the step is kept in a sealed cookie, and ends with the code',async t=>{
  const {NextRequest}=await import('next/server');
  const waitingRoute=await import('../src/app/api/login/waiting/route');const login=await import('../src/app/api/login/route');
  const verify=await import('../src/app/api/login/verify/route');const ask=await import('../src/app/api/password-reset/request/route');
  const KEPT='hd_admin_waiting',waiting=async()=>(await (await waitingRoute.GET()).json()).data;
  const post=async(path:string,body:unknown)=>{const proof=await sessionProof('POST',path);return new NextRequest(ORIGIN+path,{method:'POST',body:JSON.stringify(body),headers:{'content-type':'application/json',origin:ORIGIN,...(proof?{'X-Session-Proof':proof}:{})}});};
  const asked:Record<string,string>[]=[];let answer:()=>Response;
  const ok=()=>Response.json({success:true,data:{session_token:'challenge-1',access_token:'access-1',refresh_token:'refresh-1',user:{}}});
  const no=(status:number,headers={})=>()=>Response.json({success:false,error:{message:'No.'}},{status,headers});
  g.fetch=async(_url:string,init:RequestInit={})=>{asked.push(JSON.parse(String(init.body)));return answer();};
  const start=async()=>{jar.clear();answer=ok;assert.equal((await login.POST(await post('/api/login',{email:'admin@example.test',password:'secret',turnstile_token:''}))).status,200);};
  await keepSessionKey(await newSessionKey());await start();
  const {value,options}=jar.get(KEPT)!;
  assert.equal(options.maxAge,undefined,'goes with the browser');assert.equal(options.httpOnly,true);assert.ok(!value.includes('challenge-1'));
  const kept=await waiting();
  assert.deepEqual(Object.keys(kept).sort(),['email','ends','kind'],'the page never gets the sign-in token back');
  assert.deepEqual([kept.kind,kept.email],['sign-in','admin@example.test']);
  answer=no(401);await verify.POST(await post('/api/login/verify',{session_token:'',otp_code:'000000'}));assert.equal((await waiting()).kind,'sign-in','one wrong code is not the end');
  answer=ok;assert.equal((await verify.POST(await post('/api/login/verify',{session_token:'',otp_code:'123456'}))).status,200);
  assert.equal(asked.at(-1)!.session_token,'challenge-1','the kept sign-in is the one that was used');
  assert.equal(jar.has(KEPT),false,'used');
  assert.equal((await verify.POST(await post('/api/login/verify',{session_token:'',otp_code:'123456'}))).status,401,'nothing kept: nothing opens');
  assert.equal((await verify.POST(await post('/api/login/verify','text'))).status,400);

  await start();await waitingRoute.DELETE();assert.equal(await waiting(),null,'a different account');
  // The server ends a code at the fifth wrong try and answers 401 to all of them; a lock is 403.
  const wrong=async()=>{await verify.POST(await post('/api/login/verify',{session_token:'',otp_code:'000000'}));return waiting();};
  await start();const {ends}=await waiting();answer=no(401);
  for(let n=1;n<5;n++)assert.equal((await wrong())?.ends,ends,`wrong code ${n}: it still works, and no longer than before`);
  assert.equal(await wrong(),null,'five wrong codes');
  for(const status of [403,429]){await start();answer=no(status);assert.equal(await wrong(),null,String(status));}
  await start();answer=no(503);assert.equal((await wrong()).kind,'sign-in','a service that is down is not the end');
  await start();t.mock.timers.enable({apis:['Date'],now:Date.now()+300_001});assert.equal(await waiting(),null,'five minutes later');t.mock.timers.reset();
  // A new password, and a request that is refused says how long to wait.
  answer=ok;await ask.POST(await post('/api/password-reset/request',{email:'admin@example.test',turnstile_token:''}));
  const reset=await waiting();assert.deepEqual([reset.kind,reset.email],['reset','admin@example.test']);
  answer=no(429,{'Retry-After':'669'});
  assert.equal((await ask.POST(await post('/api/password-reset/request',{email:'admin@example.test',turnstile_token:''}))).headers.get('Retry-After'),'669');
  assert.equal((await login.POST(await post('/api/login',{email:'admin@example.test',password:'secret',turnstile_token:''}))).headers.get('Retry-After'),'669');
});

test('a refresh on the new password: the step is kept for this browser only, and ends with the reset',async t=>{
  const {NextRequest}=await import('next/server');
  const waitingRoute=await import('../src/app/api/login/waiting/route');const verify=await import('../src/app/api/password-reset/verify/route');
  const complete=await import('../src/app/api/password-reset/complete/route');
  const waiting=async()=>(await (await waitingRoute.GET()).json()).data;
  const post=async(step:string,body:unknown,using?:CryptoKeyPair|null)=>{const path=`/api/password-reset/${step}`;const proof=using===null?null:await sessionProof('POST',path,using);
    return (step==='verify'?verify:complete).POST(new NextRequest(ORIGIN+path,{method:'POST',body:JSON.stringify(body),headers:{'content-type':'application/json',origin:ORIGIN,...(proof?{'x-session-proof':proof}:{})}}));};
  const asked:Record<string,string>[]=[];let answer:()=>Response;
  const ok=()=>Response.json({success:true,data:{reset_authorization:'reset-authorization-1',expires_in:600}});
  const no=(status:number)=>()=>Response.json({success:false,error:{message:'No.'}},{status});
  g.fetch=async(_url:string,init:RequestInit={})=>{asked.push(JSON.parse(String(init.body)));return answer();};
  const code={email:'admin@example.test',otp_code:'123456'},password={new_password:'Mango7&x'};
  const start=async()=>{jar.clear();answer=ok;await keepSessionKey(await newSessionKey());const res=await post('verify',code);assert.equal(res.status,200);return res.text();};

  assert.ok(!(await start()).includes('reset-authorization-1'),'the page never gets the reset right');
  const {value,options}=jar.get('hd_admin_waiting')!;
  assert.equal(options.maxAge,undefined,'goes with the browser');assert.equal(options.httpOnly,true);assert.ok(!value.includes('reset-authorization-1'));
  const kept=await waiting();
  assert.deepEqual(Object.keys(kept).sort(),['email','ends','kind']);assert.deepEqual([kept.kind,kept.email],['new-password','admin@example.test']);
  // A copied cookie sets no password, with the thief's own key or with none.
  const before=asked.length;
  assert.equal((await post('complete',password,null)).status,428);
  assert.equal((await post('complete',password,await newSessionKey())).status,428);
  assert.equal((await post('verify',code,null)).status,428,'asked before the code is used up');
  assert.equal(asked.length,before,'nothing reached the backend');
  // A refused password or a service that is down is not the end of the step.
  for(const status of [422,429,503]){answer=no(status);assert.equal((await post('complete',password)).status,status);assert.equal((await waiting()).kind,'new-password',String(status));}
  answer=ok;assert.equal((await post('complete',{...password,reset_authorization:'sent-by-the-page'})).status,200);
  assert.deepEqual(asked.at(-1),{reset_authorization:'reset-authorization-1',new_password:'Mango7&x'});
  assert.equal(await waiting(),null,'used');assert.equal((await post('complete',password)).status,401,'nothing kept: nothing is set');

  await start();answer=no(401);assert.equal((await post('complete',password)).status,401);assert.equal(await waiting(),null,'the server no longer accepts it');
  await start();await waitingRoute.DELETE();assert.equal(await waiting(),null,'a different email');
  await start();t.mock.timers.enable({apis:['Date'],now:Date.now()+600_001});assert.equal(await waiting(),null,'ten minutes later');t.mock.timers.reset();
});

// EC-40 (edge cases 2027-01-01): a refresh said "not valid" although the emailed link still worked.
test('a refresh on the invitation: the link is kept for this browser only, as long as it works',async t=>{
  const {NextRequest}=await import('next/server');
  const lookup=await import('../src/app/api/invite/lookup/route');const accept=await import('../src/app/api/invite/accept/route');
  const post=async(step:string,body:unknown,using?:CryptoKeyPair|null)=>{const path=`/api/invite/${step}`;const proof=using===null?null:await sessionProof('POST',path,using);
    return (step==='lookup'?lookup:accept).POST(new NextRequest(ORIGIN+path,{method:'POST',body:JSON.stringify(body),headers:{'content-type':'application/json',origin:ORIGIN,...(proof?{'x-session-proof':proof}:{})}}));};
  const link='a1'.repeat(32),asked:Record<string,string>[]=[];let answer:()=>Response;
  const ok=()=>Response.json({success:true,data:{email:'new.admin@example.test',expires_at:new Date(Date.now()+240_000).toISOString()}});
  const no=(status:number)=>()=>Response.json({success:false,error:{message:'No.'}},{status});
  g.fetch=async(_url:string,init:RequestInit={})=>{asked.push(JSON.parse(String(init.body)));return answer();};
  const account={phone_number:'0712 345 678',password:'Mango7&x',turnstile_token:''};
  const open=async()=>{jar.clear();answer=ok;await keepSessionKey(await newSessionKey());assert.equal((await post('lookup',{token:link.toUpperCase()})).status,200);};

  await open();
  const {value,options}=jar.get('hd_admin_waiting')!;
  assert.equal(options.maxAge,undefined,'goes with the browser');assert.equal(options.httpOnly,true);assert.ok(!value.includes(link));
  const again=await post('lookup',{token:''});
  assert.equal(again.status,200,'refreshed');assert.equal((await again.json()).data.email,'new.admin@example.test');assert.deepEqual(asked.at(-1),{token:link});
  // A copied cookie opens nothing and creates nothing.
  const before=asked.length,thief=await newSessionKey();
  assert.equal((await post('lookup',{token:''},null)).status,428);assert.equal((await post('lookup',{token:''},thief)).status,404);
  assert.equal((await post('accept',account,null)).status,428);assert.equal((await post('accept',account,thief)).status,428);
  assert.equal(asked.length,before,'nothing reached the backend');
  // An answer that got lost: the same step again, and a refresh hears that it was used.
  answer=no(503);assert.equal((await post('accept',account)).status,503);
  answer=ok;assert.equal((await post('accept',{...account,token:'b'.repeat(64)})).status,200);
  assert.deepEqual(asked.at(-1),{token:link,phone_number:'0712 345 678',password:'Mango7&x'});
  answer=no(409);assert.equal((await post('lookup',{token:''})).status,409);

  await open();answer=no(401);assert.equal((await post('lookup',{token:''})).status,401);assert.equal((await post('lookup',{token:''})).status,404,'no longer valid: not kept');
  jar.clear();assert.equal((await post('lookup',{token:''})).status,404,'opened without a link');assert.equal((await post('accept',account)).status,401);
  assert.equal((await post('lookup',{token:'x'})).status,401);
  await open();t.mock.timers.enable({apis:['Date'],now:Date.now()+240_001});assert.equal((await post('lookup',{token:''})).status,404,'no longer than the link works');t.mock.timers.reset();
});

test('the browser that signed in works; the same cookies anywhere else do not',async()=>{
  const calls=await signIn();
  assert.equal((await read(await request('/api/proxy/admin/overview'))).status,200);
  assert.equal(calls.at(-1)!.bearer,'Bearer access-1','the backend gets the real token');
  const before=calls.length,cookies=new Map(jar);

  assert.equal((await read(await request('/api/proxy/admin/overview','GET',null))).status,428,'cookies alone');
  const thief=await newSessionKey();
  assert.equal((await read(await request('/api/proxy/admin/overview','GET',await sessionProof('GET','/api/proxy/admin/overview',thief)))).status,428,'cookies with the thief\'s own key');
  assert.equal(calls.length,before,'nothing reached the backend');
  assert.deepEqual(jar,cookies,'and the Admin stays signed in');
  assert.equal((await read(await request('/api/proxy/admin/overview'))).status,200);
});

test('a copied request opens nothing: one use, one address, one method, one minute',async t=>{
  await signIn();const path='/api/proxy/admin/overview?page=1';
  const proof=await sessionProof('GET',path);
  assert.equal((await read(await request(path,'GET',proof))).status,200);
  assert.equal((await read(await request(path,'GET',proof))).status,428,'used twice');
  assert.equal((await read(await request('/api/proxy/admin/patients','GET',await sessionProof('GET',path)))).status,428,'another address');
  assert.equal((await read(await request(path,'DELETE',await sessionProof('GET',path)))).status,428,'another method');
  const write=await sessionProof('POST',path);
  assert.equal((await read(await request(path,'POST',write))).status,200);
  assert.equal((await read(await request(path,'POST',write))).status,409,'a write is never asked for again');
  const old=await sessionProof('GET',path);const photo=await sessionProof('POST',path);const late=await sessionProof('POST',path);
  t.mock.timers.enable({apis:['Date'],now:Date.now()+61_000});
  assert.equal((await read(await request(path,'GET',old))).status,428,'a minute later');
  t.mock.timers.tick(3*60_000);
  assert.equal((await read(await request(path,'POST',photo))).status,200,'a photo that took four minutes to arrive');
  t.mock.timers.tick(30_000);
  assert.equal((await read(await request(path,'POST',photo))).status,409,'and it still counts only once');
  t.mock.timers.tick(31_000);
  assert.equal((await read(await request(path,'POST',late))).status,428,'five minutes later');
});

test('a service that does not answer is told to the page, and the Admin stays signed in',async()=>{
  await signIn();const cookies=new Map(jar);
  const {NextRequest}=await import('next/server');
  const {GET}=await import('../src/app/api/proxy/[...path]/route');
  const ask=async(answer:()=>Promise<Response>)=>{
    g.fetch=answer;
    const signed=await request('/api/proxy/admin/overview');
    return GET(new NextRequest(signed.url,{headers:signed.headers}),{params:Promise.resolve({path:['admin','overview']})});
  };
  for(const [error,status,code] of [
    [new TypeError('fetch failed'),503,'BACKEND_UNAVAILABLE'],
    [new DOMException('The operation timed out.','TimeoutError'),504,'BACKEND_TIMEOUT'],
  ] as const){
    const lost=await ask(async()=>{throw error;});
    assert.equal(lost.status,status);
    assert.equal((await lost.json()).error.code,code);
    // The answer starts and then breaks off.
    const broken=await ask(async()=>new Response(new ReadableStream({start:c=>c.error(error)})));
    assert.equal(broken.status,status,'broken off');
  }
  assert.deepEqual(jar,cookies);
});

test('renewing keeps the end; after 6 hours the session is over here and on the server',async t=>{
  t.mock.timers.enable({apis:['Date'],now:Date.now()});
  const calls=await signIn();const path='/api/proxy/admin/overview';
  const end=()=>openToken('hd_admin_refresh',jar.get('hd_admin_refresh')?.value)!.ends;const first=end();
  t.mock.timers.tick(20*60_000);
  assert.equal((await read(await request(path))).status,200);
  assert.deepEqual(calls.slice(-2).map(c=>c.path),['auth/refresh','admin/overview']);
  assert.equal(calls.at(-1)!.bearer,'Bearer access-2');assert.equal(end(),first,'renewed, not extended');
  t.mock.timers.tick(6*HOUR-21*60_000);
  assert.equal((await read(await request(path))).status,200,'still in the last minute');
  t.mock.timers.tick(61_000);
  assert.equal((await read(await request(path))).status,401);
  assert.equal(jar.size,0);
});

// EC-36 (edge cases 2027-01-01): a cover that took a minute to arrive came with
// the cookies from before a renewal. Renewing with them again counts as theft:
// the Admin was signed out and every Admin got an alarm.
test('an upload that outlives a renewal neither renews again nor touches the cookies',async t=>{
  t.mock.timers.enable({apis:['Date','setTimeout'],now:Date.now()});
  const calls=await signIn('upload');const path='/api/article-media/1';
  const renewals=()=>calls.filter(c=>c.path==='auth/refresh').map(c=>c.body.refresh_token);
  t.mock.timers.tick(14*60_000);
  const upload=await request(path,'POST');const before=new Map(jar);
  t.mock.timers.tick(60_000);
  assert.equal((await read(await request('/api/proxy/admin/overview'))).status,200);
  const after=new Map(jar);assert.deepEqual(renewals(),['upload-1']);
  // Four minutes later the picture has arrived, with the cookies it left with.
  t.mock.timers.tick(4*60_000-1000);
  jar.clear();for(const [name,cookie] of before)jar.set(name,cookie);
  assert.equal((await read(upload)).status,200);
  assert.equal(calls.at(-1)!.bearer,'Bearer access-2','sent with the renewed token');
  assert.deepEqual(renewals(),['upload-1'],'the used token is not presented again');
  assert.deepEqual(new Map(jar),before,'the answer sets no cookies: the browser has newer ones');
  // The next renewal goes on from the browser's own cookies.
  jar.clear();for(const [name,cookie] of after)jar.set(name,cookie);
  t.mock.timers.tick(12*60_000);
  assert.equal((await read(await request('/api/proxy/admin/overview'))).status,200);
  assert.deepEqual(renewals(),['upload-1','upload-2']);
  // Much later the old cookie is not excused any more: the service decides.
  jar.clear();for(const [name,cookie] of before)jar.set(name,cookie);
  assert.equal((await read(await request('/api/proxy/admin/overview'))).status,200);
  assert.deepEqual(renewals(),['upload-1','upload-2','upload-1']);
});

test('an open page keeps the session, and hears when it ends',async()=>{
  const calls=await signIn();const {keepPageOpen}=await import('../src/lib/session');const before=calls.length;
  const answer=await (await keepPageOpen(await request('/api/alive','POST'),false)).json();
  assert.ok(Math.abs(answer.data.ends_at-answer.data.now-6*HOUR)<5000);
  assert.equal(calls.length,before,'asks the backend nothing');
  assert.equal((await keepPageOpen(await request('/api/alive','POST',null),false)).status,428,'a copied cookie cannot keep it open');
  const now=Date.now();
  assert.equal(pageIsOpen(openPageUntil(false,now),now+44_000),true);assert.equal(pageIsOpen(openPageUntil(false,now),now+46_000),false);
  assert.equal(pageIsOpen(openPageUntil(true,now),now+74_000),true,'a hidden tab runs its timers once a minute');
  for(const wrong of [undefined,'','1','9999999999999x'])assert.equal(pageIsOpen(wrong),false,String(wrong));
});

test('a visit after the browser was closed ends the session on the server too',async()=>{
  const calls=await signIn();const {endSession}=await import('../src/lib/session');
  assert.equal(await endSession(),true);
  assert.deepEqual(calls.at(-1),{path:'auth/logout',bearer:'',body:{refresh_token:'refresh-1'}});assert.equal(jar.size,0);
  const middleware=readFileSync(new URL('../src/middleware.ts',import.meta.url),'utf8');
  assert.ok(middleware.includes('if (!pageIsOpen(req.cookies.get(SESSION_MARKER)?.value)'));
  // Cookies from before this rule hold the plain token: revoked, never used.
  jar.set('hd_admin_refresh',{value:'plain-old-token',options:{}});
  assert.equal((await read(await request('/api/proxy/admin/overview'))).status,401);
  assert.deepEqual(calls.at(-1)!.body,{refresh_token:'plain-old-token'});assert.equal(jar.size,0);
});

test('signing out offline leaves nothing usable in the browser',async()=>{
  await signIn();await forgetSessionKey();
  assert.equal(await sessionProof('GET','/api/proxy/admin/overview'),null);
  assert.equal((await read(await request('/api/proxy/admin/overview'))).status,428);
});

test('a link on another website cannot end a session in use',async()=>{
  const {NextRequest}=await import('next/server');const {GET}=await import('../src/app/api/session/route');
  const open=async(marker:string)=>(await GET(new NextRequest(ORIGIN+'/api/session',{headers:{cookie:`hd_admin_session=${marker}`}}))).headers.get('Location');
  const calls=await signIn();const before=calls.length;
  assert.equal(await open(openPageUntil(false)),ORIGIN+'/');assert.ok(jar.size>=3);assert.equal(calls.length,before);
  assert.equal(await open(String(Date.now()-1)),ORIGIN+'/login');assert.equal(jar.size,0);assert.equal(calls.at(-1)!.path,'auth/logout');
});

test('signing out in one tab ends the others, also offline',async()=>{
  const heard:string[]=[];class Channel{static all:Channel[]=[];onmessage:null|(()=>void)=null;constructor(){Channel.all.push(this);}
    postMessage(m:string){heard.push(m);for(const c of Channel.all)if(c!==this)c.onmessage?.();}close(){Channel.all=Channel.all.filter(c=>c!==this);}}
  const before=g.BroadcastChannel;const doc=g.document;g.BroadcastChannel=Channel;g.document={hidden:false,addEventListener(){},removeEventListener(){}};
  Object.assign(g.window as object,{addEventListener(){},removeEventListener(){}});
  const sent:(string|null)[]=[];g.fetch=async(_:string,init:RequestInit)=>{sent.push(new Headers(init.headers).get('X-Session-Proof'));return Response.json({},{status:sent.at(-1)?503:428});};
  const settle=()=>new Promise(r=>setTimeout(r,20));let ended=0;
  try{
    await keepSessionKey(await newSessionKey());const stop=keepSessionOpen('/api/alive',()=>{},()=>{ended++;});await settle();
    assert.ok(sent[0],'this tab signs');assert.equal(ended,0);
    new Channel().postMessage('signed-out');await settle(); // the other tab signed out
    assert.equal(sent.at(-1),null,'the key is gone here too');assert.equal(ended,1);
    await forgetSessionKey();await settle();assert.deepEqual(heard,['signed-out','signed-out']);assert.equal(ended,1,'a tab does not hear itself');
    stop();
  }finally{g.BroadcastChannel=before;g.document=doc;}
});

test('a browser that refuses to store the key does not hang the sign-in',async()=>{
  const database={close(){},transaction:()=>({objectStore:()=>({put(){throw new Error('DataCloneError');}})})};
  g.indexedDB={open(){const o:Record<string,unknown>={result:database};setTimeout(()=>(o.onsuccess as ()=>void)());return o;}};
  try{assert.equal(await Promise.race([keepSessionKey(await newSessionKey()).then(()=>'done'),new Promise(r=>setTimeout(()=>r('hangs'),500))]),'done');}
  finally{delete g.indexedDB;}
  assert.ok(await sessionProof('GET','/api/x'),'it works until the page is closed');
});

test('a query is signed the way Next hands it to a route',async()=>{
  await keepSessionKey(await newSessionKey());
  const proof=await sessionProof('GET','/api/x?b=2:3,4&a=two%20words&b=1');
  const ask=(url:string)=>readProof({method:'GET',url:ORIGIN+url,headers:new Headers({'X-Session-Proof':proof!})}).ok;
  assert.equal(ask('/api/x?b=2%3A3%2C4&b=9&a=two+words'),false,'another value');
  assert.equal(ask('/api/x?b=2%3A3%2C4&b=1&a=two+words'),true);
});

test('a sealed cookie cannot be changed, renamed or moved to another key',()=>{
  const now=Date.now(),value={token:'secret',until:now+1000,ends:now+2000};const cookie=sealToken('one','key-a',value);
  assert.equal(openToken('one',cookie)?.token,'secret');
  assert.equal(openToken('two',cookie),null);
  assert.equal(openToken('one',cookie.replace('key-a','key-b')),null);
  const last=cookie.at(-2)==='A'?'B':'A';
  assert.equal(openToken('one',cookie.slice(0,-2)+last+cookie.at(-1)),null);
  assert.equal(openToken('one',cookie,now+1000),null,'its time is over');
  for(const wrong of [undefined,'','s1.','s1.key-a.','plain-token',`${cookie}.x`])assert.equal(openToken('one',wrong),null,String(wrong));
});

test('a wrong computer clock or a newer sign-in in another tab is put right once',async()=>{
  await keepSessionKey(await newSessionKey());const sent:string[]=[];
  g.fetch=async(_:string,init:RequestInit)=>{sent.push(new Headers(init.headers).get('X-Session-Proof')??'');
    return sent.length===1?new Response('{}',{status:428,headers:{Date:new Date(Date.now()+10*60_000).toUTCString()}}):new Response('{}');};
  // This page only knows its key from memory here, so signing again keeps it.
  const key=await newSessionKey();
  assert.equal((await signedFetch('/api/x',{method:'POST',body:'{}'},key)).status,200);
  const minutes=(Number(sent[1].split('.')[1])-Number(sent[0].split('.')[1]))/60_000;
  assert.ok(minutes>9.9&&minutes<10.1,`signed with the server's time: ${minutes}`);
  g.fetch=async(_:string,init:RequestInit)=>{sent.push(String(new Headers(init.headers).get('X-Session-Proof')));return new Response('{}',{status:428,headers:{Date:new Date().toUTCString()}});};
  const count=sent.length;assert.equal((await signedFetch('/api/x',{},key)).status,401,'then it counts as signed out');assert.equal(sent.length,count+2,'never a loop');
});

test('a document opens in its own tab with an address that is good once',async()=>{
  await keepSessionKey(await newSessionKey());
  const address=await signedAddress('/api/verification-documents?doctor_id=a&document_id=b');const url=ORIGIN+address;
  assert.equal(readProof({method:'GET',url,headers:new Headers()}).ok,true);
  assert.equal(readProof({method:'GET',url,headers:new Headers()}).ok,false,'opened twice');
  const other=await signedAddress('/api/verification-documents?doctor_id=a&document_id=b');
  assert.equal(readProof({method:'GET',url:ORIGIN+other.replace('document_id=b','document_id=c'),headers:new Headers()}).ok,false,'another document');
});

test('every request of the website is signed, and both websites share these files',()=>{
  const source=(name:string)=>readFileSync(new URL(name,import.meta.url),'utf8').replaceAll('\r\n','\n');
  for(const file of ['session-seal.ts','session-key.ts','open-page.ts','code-step.ts','waiting-code.ts'])assert.equal(source(`../src/lib/${file}`),source(`../../doctor-web/src/lib/${file}`),file);
  // A plain <img> or link cannot carry the signature.
  for(const file of ['blogs/ArticlePreview.tsx','blogs/CoverPicker.tsx','facilities/FacilityEditor.tsx','people/DoctorVerification.tsx'])assert.doesNotMatch(source(`../src/components/${file}`),/<img src=\{(saved|facilityImageUrl)|href=\{`\/api\//,file);
});
