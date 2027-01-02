import test from 'node:test';
import assert from 'node:assert/strict';
import { createInflightReads, createKeptAnswers, createSoftReads } from '../src/lib/inflight.mjs';
test('equivalent in-flight reads share one transport and completed reads refetch',async()=>{
 const reads=createInflightReads();let calls=0;let finish=()=>{};
 const load=()=>{calls++;return new Promise<void>(resolve=>{finish=resolve;});};
 const a=reads.run('account1/queue',load),b=reads.run('account1/queue',load);assert.equal(a,b);await Promise.resolve();assert.equal(calls,1);
 finish();await a;const c=reads.run('account1/queue',load);await Promise.resolve();assert.equal(calls,2);finish();await c;
});
test('different account, route and cursor reads stay separate',async()=>{
 const reads=createInflightReads();let calls=0;const load=async()=>++calls;
 const results=await Promise.all(['a/chat?after=1','a/chat?after=2','b/chat?after=1','a/queue'].map(key=>reads.run(key,load)));
 assert.equal(calls,4);assert.deepEqual(results,[1,2,3,4]);
});
test('failed reads remain failed and subsequent retry is not cached',async()=>{
 const reads=createInflightReads();let calls=0;const load=async()=>{calls++;throw new Error('Denied');};
 await assert.rejects(reads.run('protected',load),/Denied/);await assert.rejects(reads.run('protected',load),/Denied/);assert.equal(calls,2);
});
test('logout clears coalescing namespace without late completion deleting new work',async()=>{
 const reads=createInflightReads();let finishOld=()=>{},finishNew=()=>{};
 const a=reads.run('protected',()=>new Promise<void>(resolve=>{finishOld=resolve;}));await Promise.resolve();reads.clear();
 const b=reads.run('protected',()=>new Promise<void>(resolve=>{finishNew=resolve;}));await Promise.resolve();assert.notEqual(a,b);
 finishOld();await a;assert.equal(reads.run('protected',async()=>{}),b);finishNew();await b;
});

test('kept answers: found at once until they are too old, never more than allowed',async()=>{
 let clock=0;const kept=createKeptAnswers<number>(300,2,()=>clock);
 assert.equal(kept.get('a'),undefined);
 await kept.load('a',async()=>1);clock=100;await kept.load('b',async()=>2);assert.deepEqual([kept.get('a'),kept.get('b')],[1,2]);
 clock=299;assert.equal(kept.get('a'),1);clock=300;assert.deepEqual([kept.get('a'),kept.get('b')],[undefined,2]);
 await kept.load('a',async()=>3);await kept.load('c',async()=>4);assert.deepEqual(['a','b','c'].map(kept.get),[3,undefined,4],'the oldest one goes');
 await assert.rejects(kept.load('a',async()=>{throw new Error('503');}));assert.equal(kept.get('a'),3);
 let finish=()=>{};const slow=kept.load('b',()=>new Promise<number>(resolve=>{finish=()=>resolve(5);}));
 kept.clear();finish();assert.equal(await slow,5);assert.deepEqual(['a','b','c'].map(kept.get),[undefined,undefined,undefined]);
});

test('soft reads reuse a completed answer briefly, as an independent copy',async()=>{
 let clock=0;const reads=createSoftReads(3000,()=>clock);let calls=0;
 const load=async()=>({n:++calls,items:[1]});
 const a=await reads.run('k',load);clock=2999;const b=await reads.run('k',load);
 assert.equal(calls,1);assert.deepEqual(a,b);b.items.push(2);
 const c=await reads.run('k',load);assert.deepEqual(c.items,[1],'a caller cannot change what others receive');
 clock=3000;await reads.run('k',load);assert.equal(calls,2,'expired answers are refetched');
});
test('soft reads: clear drops answers and a load in flight during clear is not stored',async()=>{
 let clock=0;const reads=createSoftReads(3000,()=>clock);let calls=0;let finish=()=>{};
 await reads.run('k',async()=>++calls);reads.clear();await reads.run('k',async()=>++calls);assert.equal(calls,2);
 const slow=reads.run('s',()=>new Promise(resolve=>{finish=()=>resolve(++calls);}));await Promise.resolve();reads.clear();finish();await slow;
 await reads.run('s',async()=>++calls);assert.equal(calls,4,'a pre-clear answer is never reused');
});
test('soft reads never cache failures',async()=>{
 const reads=createSoftReads(3000,()=>0);let calls=0;
 await assert.rejects(reads.run('x',async()=>{calls++;throw new Error('503');}));
 await assert.rejects(reads.run('x',async()=>{calls++;throw new Error('503');}));assert.equal(calls,2);
});
