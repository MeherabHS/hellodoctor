export function createInflightReads() {
 /** @type {Map<string,Promise<unknown>>} */
 const jobs=new Map();
 return {
  /** @template T @param {string} key @param {()=>Promise<T>} load @returns {Promise<T>} */
  run(key,load) {
   const found=jobs.get(key);if(found)return /** @type {Promise<T>} */ (found);
   const work=Promise.resolve().then(load).finally(()=>{if(jobs.get(key)===work)jobs.delete(key);});
   jobs.set(key,work);return work;
  },
  clear(){jobs.clear();}
 };
}

/**
 * Answers this tab keeps for `ttlMs`, at most `most` of them. `get` finds one
 * without waiting, so a page can show it at once. An answer that was on its
 * way during a `clear` is given to its caller but not kept.
 * @template T @param {number} ttlMs @param {number} most @param {() => number} [now]
 */
export function createKeptAnswers(ttlMs, most, now = () => Date.now()) {
 /** @type {Map<string,{at:number,value:T}>} */
 const kept=new Map();
 let generation=0;
 return {
  /** @param {string} key @returns {T|undefined} */
  get(key){const hit=kept.get(key);return hit&&now()-hit.at<ttlMs?hit.value:undefined;},
  /** @param {string} key @param {()=>Promise<T>} load @returns {Promise<T>} */
  async load(key,load){
   const started=generation;const value=await load();
   if(started===generation){
    kept.delete(key);
    if(kept.size>=most)kept.delete(/** @type {string} */ (kept.keys().next().value));
    kept.set(key,{at:now(),value});
   }
   return value;
  },
  /** @param {string} key */
  drop(key){kept.delete(key);},
  clear(){generation++;kept.clear();}
 };
}

/**
 * Soft read cache (2026-11-14): a successful GET is reused for `ttlMs` so
 * the same read fired by several components, tab switches or quick
 * navigation does not reach the server again. Failures are never cached.
 * Callers clear it on every write, sign-out and account change. Values live
 * only in this tab's memory and are deep-copied on every hit, so no caller
 * can change another caller's data.
 * @param {number} ttlMs @param {() => number} [now]
 */
export function createSoftReads(ttlMs, now = () => Date.now()) {
 /** @type {Map<string,{at:number,value:unknown}>} */
 const done=new Map();
 const inflight=createInflightReads();
 let generation=0;
 const copy=(/** @type {unknown} */ v)=>typeof structuredClone==='function'?structuredClone(v):JSON.parse(JSON.stringify(v));
 return {
  /** @template T @param {string} key @param {()=>Promise<T>} load @returns {Promise<T>} */
  run(key,load) {
   const hit=done.get(key);
   if(hit&&now()-hit.at<ttlMs)return Promise.resolve(/** @type {T} */ (copy(hit.value)));
   if(hit)done.delete(key);
   const started=generation;
   return inflight.run(key,async()=>{
    const value=await load();
    if(started===generation){
     if(done.size>=200)done.delete(done.keys().next().value);
     done.set(key,{at:now(),value:copy(value)});
    }
    return value;
   });
  },
  clear(){generation++;done.clear();inflight.clear();}
 };
}
