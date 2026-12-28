type Row=Record<string,unknown>;

/**
 * What the server answers to `/admin/patient-directory?q=...&limit=20&offset=0`
 * and its two siblings, for these people in the server's order: every word has
 * to be somewhere in the person, then one part of those that are left.
 */
export function directoryPart(url:string,people:'patients'|'doctors'|'peers',rows:readonly Row[],totals:Row={}){
  const asked=new URL(url,'http://admin.test').searchParams;
  const words=(asked.get('q')??'').toLowerCase().split(/\s+/).filter(Boolean);
  const is=(field:string,name:string)=>(row:Row)=>!asked.get(name)||row[field]===asked.get(name);
  const left=rows.filter(row=>words.every(w=>Object.values(row).some(v=>String(v).toLowerCase().includes(w)))).filter(is('gender','gender')).filter(is('approval_status','status'));
  const from=Number(asked.get('offset')),limit=Number(asked.get('limit'));
  if(!(limit>=1&&limit<=1000&&from>=0))throw new Error(`The server refuses ${url}`);
  return {totals:{[people]:rows.length,genders:[...new Set(rows.map(r=>r.gender))].sort(),...totals,matching:left.length},[people]:left.slice(from,from+limit)};
}

/** The pause after which a search is sent, and the answer. */
export const typingPause=()=>new Promise(r=>setTimeout(r,300));
