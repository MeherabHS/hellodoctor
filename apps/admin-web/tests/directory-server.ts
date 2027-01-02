type Row=Record<string,unknown>;

const sortedName=(row:Row)=>String(row.full_name).normalize('NFKD').replace(/[\u0300-\u036f]/g,'').toLowerCase().replace(/[^a-z0-9]+/g,' ').trim().replace(/^(dr|prof) /,'');
const letterOf=(row:Row)=>/^[a-z]/.test(sortedName(row))?sortedName(row)[0].toUpperCase():'Z';

/**
 * What the server answers to `/admin/patient-directory?q=...&limit=20&offset=0`
 * and its two siblings, for these people in the server's order: every word has
 * to be somewhere in the person, then one part of those that are left. For a
 * PDF (`only`): how many of them each letter has, or the people without totals.
 */
export function directoryPart(url:string,people:'patients'|'doctors'|'peers'|'people',rows:readonly Row[],totals:Row={}){
  const asked=new URL(url,'http://admin.test').searchParams;
  const words=(asked.get('q')??'').toLowerCase().split(/\s+/).filter(Boolean);
  const is=(field:string,name:string)=>(row:Row)=>!asked.get(name)||row[field]===asked.get(name);
  const left=rows.filter(row=>words.every(w=>Object.values(row).some(v=>String(v).toLowerCase().includes(w)))).filter(is('gender','gender')).filter(is('approval_status','status'));
  const from=Number(asked.get('offset')),limit=Number(asked.get('limit'));
  const only=asked.get('only'),first=asked.get('names_from'),last=asked.get('names_to');
  if(only==='letters'){const letters:Record<string,number>={};for(const row of left)letters[letterOf(row)]=(letters[letterOf(row)]??0)+1;return {letters};}
  if(!(limit>=1&&limit<=5001&&from>=0)||!first!==!last||(first??'')>(last??''))throw new Error(`The server refuses ${url}`);
  const part=first?left.filter(row=>letterOf(row)>=first&&letterOf(row)<=last!):[...left];
  if(asked.get('order')==='name')part.sort((a,b)=>sortedName(a)<sortedName(b)?-1:1);
  if(only==='people')return {[people]:part.slice(from,from+limit)};
  return {totals:{[people]:rows.length,genders:[...new Set(rows.map(r=>r.gender))].sort(),...totals,matching:left.length},[people]:left.slice(from,from+limit)};
}

/** The pause after which a search is sent, and the answer. */
export const typingPause=()=>new Promise(r=>setTimeout(r,300));
