// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

'use client';
import {useEffect,useRef,useState,type ReactNode} from 'react';
import {CrowdIcon, NewPersonIcon, OnlineVisitIcon, ReferralIcon, ReturningPatientIcon, type SmartIcon, WaitingIcon} from '@/components/ui/smartIcons';
import {Download} from 'lucide-react';
import {tr,type MessageKey} from '@/lib/i18n';
import {getProgrammeMonths,getProgrammePeers,getProgrammeResults,recordReportExport,refreshProgrammeResults,seenResults,type ProgrammeResults,type ResultsQuery,type VisitGroups} from '../../lib/api';
import {kenyaDay,percent,programmeFile,success,type FileKind} from '../../lib/programmeExport';
import {buildProgrammePdf} from '../../lib/programmePdf';
import {loadLogo} from '../../lib/pdfLogo';
import {downloadFile,type Cell} from '../../lib/xlsx';
import {TYPING_PAUSE_MS} from '../../lib/useDirectory';
import {Card,MenuButton,Notice,RefreshButton,Segments,Waiting,dateLocale} from '../ui/afya';

/**
 * Programme results (product owner, 2027-01-02): the first thing an Admin sees.
 * Every figure comes from one count of the server (docs/admin-ui/
 * PROGRAMME_INDICATORS.md) and every total is the sum of the parts written
 * beside it. Counts only: no patient can be recognised here. `cardsOnly` is a
 * Content Admin's view: the numbers at the top, without names, months or
 * downloads, which the server keeps from them as well.
 */
type Period='7'|'30'|'90'|'all'|'custom';
type County=''|'Kisumu'|'Nairobi';
type Group=keyof Omit<VisitGroups,'all'>;

const GROUPS:{id:Group;label:MessageKey;colour:string}[]=[
  {id:'held',label:'results.groupHeld',colour:'var(--res-held)'},
  {id:'open',label:'results.groupOpen',colour:'var(--res-open)'},
  {id:'cancelled',label:'results.groupCancelled',colour:'var(--res-cancelled)'},
  {id:'unanswered',label:'results.groupUnanswered',colour:'var(--res-unanswered)'},
  {id:'missed',label:'results.groupMissed',colour:'var(--res-missed)'},
];
const WOMEN='var(--res-held)',MEN='var(--res-men)';
const n=(value:number)=>value.toLocaleString('en-KE');
/** Today in Kenya as YYYY-MM-DD. */
export const kenyaToday=(now=new Date())=>kenyaDay(now);
const share=(part:number,whole:number)=>whole?`${Math.round(100*part/whole)}%`:'—';
/** 42.3 hours as "1 day 18 h". */
export function waiting(hours:number|null){
  if(hours==null)return '—';
  const h=Math.round(hours),d=Math.floor(h/24);
  const rest=tr('results.hours',{n:d?h%24:h});
  if(!d)return rest;
  return `${d===1?tr('results.oneDay'):tr('results.manyDays',{n:d})}${h%24?` ${rest}`:''}`;
}
const monthName=(m:string,long=false)=>new Date(`${m}-15T00:00:00Z`).toLocaleDateString(dateLocale(),{month:'short',...(long?{year:'numeric'}:{}),timeZone:'UTC'});

/** More or less than the period before. `good` says which way is better. */
function Change({now,before,good='up',say=n}:{now:number|null;before:number|null|undefined;good?:'up'|'down';say?:(v:number)=>string}){
  if(now==null||before==null)return null;
  const d=Math.round((now-before)*10)/10;
  const was=tr('results.before',{before:say(before)});
  if(d===0)return <div className="res-change"><b className="same">{tr('results.noChange')}</b> ({was})</div>;
  const change=say(Math.abs(d));
  return <div className="res-change">
    <b className={(d>0)===(good==='up')?'better':'worse'}>{d>0?'▲':'▼'} {d>0?tr('results.more',{change}):tr('results.less',{change})}</b> ({was})
  </div>;
}

function Result({icon:Icon,tone,label,value,change,children}:{icon:SmartIcon;tone:string;label:string;value:ReactNode;change:ReactNode;children:ReactNode}){
  return <div className="res-tile">
    <div className="res-tile-head"><span className={`afya-stat-icon afya-tone-${tone}`}><Icon size={32}/></span><span>{label}</span></div>
    <div className="res-value">{value}</div>
    {change}
    <div className="res-parts">{children}</div>
  </div>;
}

function VisitRow({name,v,strong,groups}:{name:string;v:VisitGroups;strong?:boolean;groups:typeof GROUPS}){
  return <tr className={strong?'res-sum':undefined}>
    <td style={{fontWeight:700}}>{name}</td>
    <td className="res-bar-cell"><div className="res-split" role="img" aria-label={GROUPS.map(g=>`${tr(g.label)} ${v[g.id]}`).join(', ')}>
      {GROUPS.filter(g=>v[g.id]>0).map(g=><span key={g.id} title={`${tr(g.label)}: ${n(v[g.id])} (${share(v[g.id],v.all)})`} style={{flexGrow:v[g.id],background:g.colour}}/>)}
    </div></td>
    {groups.map(g=><td key={g.id} className="num">{n(v[g.id])}</td>)}
    <td className="num res-total">{n(v.all)}</td>
  </tr>;
}

export function ResultsDashboard({children,rightNow,onAllPeers,madeBy,cardsOnly=false}:{madeBy?:string|null;children?:ReactNode;rightNow?:()=>Cell[][];onAllPeers?:(query:ResultsQuery,label:string)=>void;cardsOnly?:boolean}){
  const today=kenyaToday();
  const [range,setRange]=useState({from:'',to:today});
  const [applied,setApplied]=useState<{from:string;to:string}|null>(null);
  const rangeValid=!!range.from&&!!range.to&&range.from<=range.to&&range.to<=today;
  const [period,setPeriod]=useState<Period>('30');
  const [county,setCounty]=useState<County>('');
  const [attempt,setAttempt]=useState(0);
  const [loaded,setLoaded]=useState<{key:string;data:ProgrammeResults|null}|null>(null);
  const [making,setMaking]=useState(false);
  const [noFile,setNoFile]=useState(false);
  const [notFresh,setNotFresh]=useState(false);
  const dates=period==='all'?{period:'all' as const}:period==='custom'?applied:{days:Number(period)};
  const query:ResultsQuery|null=dates&&{...dates,...(county?{county}:{})};
  // Results are tagged with what they were loaded for, so another period never
  // shows them under its own label (bug audit AW-9). A new day asks again.
  const key=`${today} ${JSON.stringify(query)}`;
  // Seen a moment ago: on the screen at once, without a question or a spinner.
  const seen=query&&loaded?.key!==key?seenResults(key):undefined;
  if(seen)setLoaded({key,data:seen});
  const before=useRef(key);
  useEffect(()=>{
    if(!query||(loaded?.key===key&&loaded.data)){before.current=key;return;}
    let live=true;
    const read=()=>{getProgrammeResults(key,query,()=>live).then(data=>{if(live)setLoaded({key,data});}).catch(()=>{if(live)setLoaded({key,data:null});});};
    const clicked=before.current!==key;before.current=key;
    if(!clicked){read();return()=>{live=false;};}
    // Somebody who clicks through the periods asks only for the last one.
    const timer=setTimeout(read,TYPING_PAUSE_MS);
    return()=>{live=false;clearTimeout(timer);};
  // eslint-disable-next-line react-hooks/exhaustive-deps
  },[key,attempt]);
  const data=loaded?.key===key?loaded.data:undefined;
  const c=data?.now,b=data?.before;
  const both=(a:VisitGroups,x:VisitGroups)=>Object.fromEntries([...GROUPS.map(g=>[g.id,a[g.id]+x[g.id]]),['all',a.all+x.all]]) as unknown as VisitGroups;
  // A group nobody is in (no visit going on right now) gets no empty column.
  const groups=c?GROUPS.filter(g=>c.visits.doctor[g.id]+c.visits.peer[g.id]>0):GROUPS;
  const where={county:county||tr('results.inBoth')};
  const label=period==='all'?tr('results.labelAll',where)
    :period==='custom'?tr('results.labelRange',{...where,from:applied?.from??'',to:applied?.to??''})
    :tr('results.labelDays',{...where,days:period});
  const compared=period==='all'?tr('results.allSince')
    :period==='custom'?(applied?tr('results.rangeCompared',applied):tr('results.pickRange'))
    :tr('results.daysCompared',{days:period});
  const top=Math.max(1,...(data?.months??[]).map(m=>m.reached));
  const most=Math.max(1,...(data?.ages?.bands??[]).flatMap(x=>[x.female??0,x.male??0]));
  const tooFew=tr('results.tooFew',{few:10});

  // The figures stay on the screen meanwhile, also when no newer ones come.
  async function refresh(){
    if(!query)return;
    setNotFresh(false);
    try{const fresh=await refreshProgrammeResults(key,query);setLoaded(now=>now?.key===key?{key,data:fresh}:now);}catch{setNotFresh(true);}
  }

  // The months and the names of all peers are only read for a file, and the
  // Activity Log has the file before it is made (product owner, 2027-01-02).
  async function download(kind:FileKind|'pdf'){
    if(!data||!query)return;
    setMaking(true);setNoFile(false);
    try{
      const [months,peers]=await Promise.all([getProgrammeMonths(),getProgrammePeers({...query,sort:'name',limit:5000,offset:0})]);
      const report={label,results:data,months,peers:peers.people,rightNow:rightNow?.()};const at=new Date();
      await recordReportExport('PROGRAMME_RESULTS',kind,query);
      if(kind==='pdf')downloadFile(`programme-results-${kenyaDay(at)}.pdf`,buildProgrammePdf(report,{at,by:madeBy,logo:await loadLogo()}),'application/pdf');
      else downloadFile(...programmeFile(kind,report,at));
    }catch{setNoFile(true);}finally{setMaking(false);}
  }

  return <div className="afya-stack">
    <div className="res-bar">
      <div><h2>{tr('results.title')}</h2><p>{compared}{data&&<> {tr('results.countedAt',{time:new Date(data.counted_at).toLocaleTimeString('en-GB',{timeZone:'Africa/Nairobi',hour:'2-digit',minute:'2-digit'})})}</>}</p></div>
      <div style={{display:'flex',gap:10,flexWrap:'wrap'}}>
        <RefreshButton disabled={!data} onRefresh={refresh}/>
        {!cardsOnly&&<MenuButton icon={Download} label={making?tr('results.making'):tr('results.export')} busy={making} disabled={!data} onChoose={kind=>void download(kind)} items={[
          {id:'pdf',label:'PDF',note:tr('results.pdfNote')},{id:'xlsx',label:'Excel',note:tr('results.excelNote')},{id:'csv',label:'CSV',note:tr('results.csvNote')},{id:'json',label:'JSON',note:tr('results.jsonNote')}]}/>}
      </div>
      <div className="res-filters">
        <Segments label={tr('results.county')} value={county} onChange={setCounty} items={[{id:'',label:tr('results.bothCounties')},{id:'Kisumu',label:'Kisumu'},{id:'Nairobi',label:'Nairobi'}]}/>
        <Segments label={tr('results.period')} value={period} onChange={setPeriod} items={[{id:'7',label:tr('results.days7')},{id:'30',label:tr('results.days30')},{id:'90',label:tr('results.days90')},
          {id:'all',label:tr('results.allTime')},...(cardsOnly?[]:[{id:'custom' as const,label:tr('results.custom')}])]}/>
        {period==='custom'&&<form className="res-dates" onSubmit={e=>{e.preventDefault();if(rangeValid)setApplied({...range});}}>
          <label>{tr('results.from')}<input type="date" value={range.from} max={range.to||today} onChange={e=>setRange(r=>({...r,from:e.target.value}))}/></label>
          <label>{tr('results.to')}<input type="date" value={range.to} min={range.from||undefined} max={today} onChange={e=>setRange(r=>({...r,to:e.target.value}))}/></label>
          <button type="submit" className="afya-btn-secondary" disabled={!rangeValid}>{tr('results.apply')}</button>
        </form>}
      </div>
    </div>
    {noFile&&<div className="afya-login-error" role="alert">{tr('results.fileFailed')}</div>}
    {notFresh&&<div className="afya-login-error" role="alert">{tr('results.failed')}</div>}
    {query&&data===undefined&&<Waiting key={key} title={tr('results.counting')} longer={tr('results.countingLonger')}/>}
    {data===null&&<Notice title={tr('results.failed')}><button type="button" className="afya-btn-secondary" onClick={()=>{setLoaded(null);setAttempt(x=>x+1);}}>{tr('results.tryAgain')}</button></Notice>}
    {c&&<div className="res-grid">
      <Result icon={CrowdIcon} tone="green" label={tr('results.reached')} value={n(c.reached)} change={<Change now={c.reached} before={b?.reached}/>}>
        {tr('results.reachedParts',{doctor:n(c.by_doctor),peer:n(c.by_peer),both:n(c.by_both)})}
      </Result>
      <Result icon={NewPersonIcon} tone="blue" label={tr('results.newPatients')} value={n(c.new_patients)} change={<Change now={c.new_patients} before={b?.new_patients}/>}>
        {tr('results.newPatientsNote')}
      </Result>
      <Result icon={OnlineVisitIcon} tone="teal" label={tr('results.held')} value={n(c.held)} change={<Change now={c.held} before={b?.held}/>}>
        <span title={c.attendance==null?tooFew:undefined}>{tr('results.heldParts',{held:n(c.held),missed:n(c.missed),due:n(c.held+c.missed),rate:percent(c.attendance)})}</span>
      </Result>
      <Result icon={ReferralIcon} tone="purple" label={tr('results.led')} value={<>{n(c.referrals_held)} <small>{tr('results.of',{all:n(c.referrals)})}</small></>} change={<Change now={c.referrals_held} before={b?.referrals_held}/>}>
        {tr('results.ledParts',{held:n(c.referrals_held),open:n(c.referrals_open),not:n(c.referrals_not),all:n(c.referrals)})}
        {c.referrals_has_time>0&&<><br/>{tr('results.hasTime',{n:n(c.referrals_has_time)})}</>}
      </Result>
      <Result icon={ReturningPatientIcon} tone="amber" label={tr('results.cameBack')} value={<>{n(c.came_back)} <small>{c.came_back_rate==null?'':`${c.came_back_rate}%`}</small></>} change={<Change now={c.came_back} before={b?.came_back}/>}>
        {tr('results.cameBackParts',{back:n(c.came_back),first:n(c.first_time),all:n(c.reached)})}
      </Result>
      <Result icon={WaitingIcon} tone="blue" label={tr('results.wait')} value={waiting(c.wait_hours)} change={<Change now={c.wait_hours} before={b?.wait_hours} good="down" say={waiting}/>}>
        {tr('results.waitParts',{doctor:waiting(c.wait_doctor),peer:waiting(c.wait_peer)})}
      </Result>
    </div>}
    {children}

    {c&&data&&!cardsOnly&&<>
      <Card title={tr('results.visitsTitle')} subtitle={tr('results.visitsSubtitle')}>
        <div className="res-legend">{groups.map(g=><span key={g.id}><i style={{background:g.colour}}/>{tr(g.label)}</span>)}</div>
        <div className="afya-table-wrap"><table className="admin-table res-table" aria-label={tr('results.visitsTitle')}>
          <thead><tr><th>{tr('results.service')}</th><th aria-label={tr('results.shares')}/>{groups.map(g=><th key={g.id} className="num">{tr(g.label)}</th>)}<th className="num">{tr('results.total')}</th></tr></thead>
          <tbody>
            <VisitRow name={tr('results.doctor')} v={c.visits.doctor} groups={groups}/>
            <VisitRow name={tr('results.peer')} v={c.visits.peer} groups={groups}/>
            <VisitRow name={tr('results.together')} v={both(c.visits.doctor,c.visits.peer)} groups={groups} strong/>
          </tbody>
        </table></div>
      </Card>

      <div className="res-two">
        {data.months&&<Card title={tr('results.monthsTitle')} subtitle={tr('results.monthsSubtitle')}>
          <div className="res-months" role="img" aria-label={data.months.map(m=>`${monthName(m.month,true)} ${m.reached}`).join(', ')}>
            {[...data.months].reverse().map(m=><div key={m.month} title={tr('results.monthTip',{month:monthName(m.month,true),reached:n(m.reached),held:n(m.held),new:n(m.new_patients)})}>
              <div><span>{n(m.reached)}</span><i style={{height:`${Math.max(1,85*m.reached/top)}%`,opacity:m.so_far?0.45:1}}/></div><em>{monthName(m.month)}{m.so_far&&<small>{tr('results.soFar')}</small>}</em>
            </div>)}
          </div>
        </Card>}
        {data.ages&&<Card title={tr('results.agesTitle')} subtitle={tr('results.agesSubtitle',{n:n(data.ages.total)})}>
          <div className="res-legend"><span><i style={{background:WOMEN}}/>{tr('results.women')}</span><span><i style={{background:MEN}}/>{tr('results.men')}</span></div>
          <div className="res-ages">{data.ages.bands.map(x=><div key={x.band}><b>{x.band.replace('-','–')}</b><div>
            {([[tr('results.women'),x.female,WOMEN],[tr('results.men'),x.male,MEN]] as const).map(([who,v,colour])=><p key={colour} title={`${who} ${x.band}: ${v??tr('results.smallGroup')}`}>
              {v==null?<em>{tr('results.smallGroup')}</em>:<><i style={{width:`${84*v/most}%`,background:colour}}/><span>{n(v)}</span></>}</p>)}
          </div></div>)}</div>
          {!!data.ages.other&&<p className="afya-stat-note" style={{margin:'12px 0 0'}}>{tr('results.otherPeople',{n:n(data.ages.other)})}</p>}
          {data.ages.small_groups>0&&<p className="afya-stat-note" style={{margin:'12px 0 0'}}>{tr('results.smallNote',{few:data.ages.fewer_than,n:n(data.ages.small_groups)})}</p>}
        </Card>}
      </div>

      {!county&&data.counties&&<Card title={tr('results.countyTitle')} subtitle={tr('results.countySubtitle')}>
        <div className="afya-table-wrap"><table className="admin-table res-table" aria-label={tr('results.countyTitle')}>
          <thead><tr><th>{tr('results.county')}</th><th className="num">{tr('results.reached')}</th><th className="num">{tr('results.newPatients')}</th><th className="num">{tr('results.held')}</th><th className="num">{tr('results.groupMissed')}</th><th className="num">{tr('results.attendance')}</th></tr></thead>
          <tbody>{[...data.counties,{...c,county:undefined}].map(x=><tr key={x.county??String(x.county)} className={x.county===undefined?'res-sum':undefined}>
            <td style={{fontWeight:700}}>{x.county===undefined?tr('results.together'):x.county??<>{tr('results.notChosen')}<div className="afya-stat-note" style={{fontWeight:500}}>{tr('results.notChosenNote')}</div></>}</td>
            <td className="num">{n(x.reached)}</td><td className="num">{n(x.new_patients)}</td><td className="num">{n(x.held)}</td><td className="num">{n(x.missed)}</td><td className="num" title={x.attendance==null?tooFew:undefined}>{percent(x.attendance)}</td></tr>)}
          </tbody>
        </table></div>
      </Card>}

      {data.peers&&<Card title={tr('results.byPeerTitle')} subtitle={tr('results.byPeerSubtitle')}
        actions={data.peers.others.count>0&&<button type="button" className="afya-btn-secondary" onClick={()=>onAllPeers?.(query!,label)}>{tr('results.seeAll',{n:n(data.peers.all)})}</button>}>
        <p className="res-line">{tr('results.madeReferrals',{some:n(data.peers.all-data.peers.without),all:n(data.peers.all),none:n(data.peers.without)})}</p>
        {!!data.peers.top.length&&<div className="afya-table-wrap"><table className="admin-table res-table" aria-label={tr('results.byPeerTitle')}>
          <thead><tr><th>{tr('results.peer')}</th><th className="num">{tr('results.colHeld')}</th><th className="num">{tr('results.colBooked')}</th><th className="num">{tr('results.colNot')}</th><th className="num">{tr('results.colReferrals')}</th><th className="num">{tr('results.colSuccess')}</th></tr></thead>
          <tbody>{[...data.peers.top,
            ...(data.peers.others.count?[{...data.peers.others,id:'others',peer_name:tr('results.others',{n:n(data.peers.others.count)})}]:[]),
            {id:'sum',peer_name:tr('results.together'),held:c.referrals_held,open:c.referrals_open,not:c.referrals_not,referrals:c.referrals},
          ].map(x=><tr key={x.id} className={x.id==='sum'?'res-sum':undefined}><td style={{fontWeight:700,color:x.id==='others'?'var(--afya-muted)':undefined}}>{x.peer_name}</td><td className="num">{n(x.held)}</td><td className="num">{n(x.open)}</td><td className="num">{n(x.not)}</td><td className="num res-total">{n(x.referrals)}</td>
            <td className="num" title={success(x)==null?tooFew:undefined}>{percent(success(x))}</td></tr>)}
          </tbody>
        </table></div>}
      </Card>}

      <p className="afya-stat-note">{tr('results.counts')}</p>
    </>}
  </div>;
}
