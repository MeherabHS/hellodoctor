// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

'use client';
import {useEffect,useMemo,useState} from 'react';
import {CalendarCheck,CalendarX,Download,HeartHandshake,Repeat,Send,Stethoscope,Users} from 'lucide-react';
import {tr} from '@/lib/i18n';
import {getProgrammeHistory,getProgrammeKpis,type ProgrammeHistory,type ProgrammeKpis,type ProgrammePeriodQuery} from '../../lib/api';
import {apiErrorMessage} from '@/lib/i18n/apiErrors';
import {buildXlsx,downloadFile,toCsv} from '../../lib/xlsx';
import {indicatorRows,kenyaDay,programmeFileName,programmeJson,programmeSheets} from '../../lib/programmeExport';
import {Card,Notice,StatTile,Tabs} from '../ui/afya';

/**
 * GHI Programme Dashboard (product owner, 2026-12-04): the first thing an
 * Admin sees after signing in. Anonymised monitoring of peer contacts,
 * referrals, appointment attendance, missed appointments and retention, for
 * Peer Navigator sessions and doctor consultations. The backend returns
 * counts only (fn_admin_programme_kpis), so nothing here can identify a
 * patient. History: the last 7/30/90 days, all time from the first record,
 * any date range, and one row per month; every figure downloads as Excel,
 * CSV or JSON. `cardsOnly` is a Content Admin's view (product owner,
 * 2026-12-28): the number cards, without names, months or downloads, which the
 * server keeps from them as well.
 */
type Period='7'|'30'|'90'|'all'|'custom';

/** "75%", or "—" when there is nothing to divide (never a misleading 0 %). */
export const pct=(value:number|null|undefined)=>value==null?'—':`${value}%`;

/** Today's Kenya calendar date (UTC+3) as YYYY-MM-DD. */
export const kenyaToday=(now=new Date())=>kenyaDay(now);

const heading:React.CSSProperties={margin:'22px 0 10px',fontSize:13,textTransform:'uppercase',letterSpacing:'.04em'};

export function ProgrammeDashboard({cardsOnly=false}:{cardsOnly?:boolean}){
  const today=kenyaToday();
  const [period,setPeriod]=useState<Period>('30');
  const [range,setRange]=useState({from:'',to:today});
  const [applied,setApplied]=useState<{from:string;to:string}|null>(null);
  // Results are tagged with the period they were loaded for, so another
  // period never shows them under its own label (bug audit AW-9).
  const [loaded,setLoaded]=useState<{key:string;kpis:ProgrammeKpis|null;error:string|null}|null>(null);
  const [history,setHistory]=useState<ProgrammeHistory|null>(null);

  const query:ProgrammePeriodQuery|null=period==='all'?{all:true}
    :period==='custom'?(applied?{from:applied.from,to:applied.to}:null)
    :{days:Number(period)};
  const queryKey=JSON.stringify(query);
  const data=loaded?.key===queryKey?loaded.kpis:null;
  const error=loaded?.key===queryKey?loaded.error:null;

  useEffect(()=>{
    if(!query)return;
    let live=true;
    getProgrammeKpis(query)
      .then(k=>{if(live)setLoaded({key:queryKey,kpis:k,error:null});})
      .catch(e=>{if(live)setLoaded({key:queryKey,kpis:null,error:apiErrorMessage(e,tr('programme.loadFailed'))});});
    return()=>{live=false;};
  // eslint-disable-next-line react-hooks/exhaustive-deps
  },[queryKey]);

  useEffect(()=>{
    if(cardsOnly)return;
    let live=true;
    getProgrammeHistory().then(h=>{if(live)setHistory(h);}).catch(()=>{if(live)setHistory(null);});
    return()=>{live=false;};
  },[cardsOnly]);

  const periodLabel=useMemo(()=>period==='all'?tr('programme.allTime')
    :period==='custom'?(applied?tr('programme.rangeLabel',{from:applied.from,to:applied.to}):tr('programme.custom'))
    :tr('programme.lastDays',{days:period}),[period,applied]);

  const p=data?.peer,d=data?.doctor;
  const retentionNote=(returned:number|undefined,cohort:number|undefined)=>cohort
    ?tr('programme.retentionNote',{returned:returned??0,cohort})
    :tr('programme.retentionNonePeriod');
  const rangeValid=!!range.from&&!!range.to&&range.from<=range.to&&range.to<=today;

  function download(kind:'xlsx'|'csv'|'json'){
    if(!data)return;
    if(kind==='xlsx')downloadFile(programmeFileName('xlsx'),buildXlsx(programmeSheets(data,periodLabel,history)),'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet');
    else if(kind==='csv')downloadFile(programmeFileName('csv'),toCsv(indicatorRows(data,periodLabel,history)),'text/csv;charset=utf-8');
    else downloadFile(programmeFileName('json'),programmeJson(data,periodLabel,history),'application/json');
  }

  return <Card title={tr('programme.title')} subtitle={tr('programme.subtitle')}
    actions={<Tabs label={tr('programme.period')} value={period} onChange={setPeriod} items={[
      {id:'7',label:tr('programme.days7')},{id:'30',label:tr('programme.days30')},{id:'90',label:tr('programme.days90')},
      {id:'all',label:tr('programme.allTime')},...(cardsOnly?[]:[{id:'custom' as const,label:tr('programme.custom')}])]}/>}>
    {period==='custom'&&<form className="afya-programme-range" style={{display:'flex',flexWrap:'wrap',gap:12,alignItems:'flex-end',marginBottom:16}}
      onSubmit={e=>{e.preventDefault();if(rangeValid)setApplied({...range});}}>
      <label className="afya-stat-note" style={{display:'grid',gap:4}}>{tr('programme.from')}
        <input type="date" aria-label={tr('programme.from')} value={range.from} max={range.to||today} onChange={e=>setRange(r=>({...r,from:e.target.value}))} className="admin-input"/></label>
      <label className="afya-stat-note" style={{display:'grid',gap:4}}>{tr('programme.to')}
        <input type="date" aria-label={tr('programme.to')} value={range.to} min={range.from||undefined} max={today} onChange={e=>setRange(r=>({...r,to:e.target.value}))} className="admin-input"/></label>
      <button type="submit" className="afya-btn-primary" disabled={!rangeValid}>{tr('programme.apply')}</button>
      {!applied&&<span className="afya-stat-note">{tr('programme.pickRange')}</span>}
    </form>}
    {error&&<div style={{marginBottom:16}}><Notice title={tr('programme.loadFailed')}>{error}</Notice></div>}
    {data&&!cardsOnly&&<div style={{display:'flex',flexWrap:'wrap',gap:10,alignItems:'center',justifyContent:'space-between',marginBottom:6}}>
      <span className="afya-stat-note">{period==='all'&&data.period.first_activity
        ?tr('programme.sinceFirst',{date:kenyaDay(data.period.first_activity)})
        :tr('programme.showing',{label:periodLabel})}</span>
      <span style={{display:'inline-flex',gap:8,alignItems:'center'}}>
        <Download size={16} aria-hidden/>
        <button type="button" className="afya-btn-secondary" onClick={()=>download('xlsx')}>{tr('programme.excel')}</button>
        <button type="button" className="afya-btn-secondary" onClick={()=>download('csv')}>CSV</button>
        <button type="button" className="afya-btn-secondary" onClick={()=>download('json')}>JSON</button>
      </span>
    </div>}
    <h3 className="afya-stat-label" style={{...heading,margin:'8px 0 10px'}}>{tr('programme.peerHeading')}</h3>
    <div className="afya-stat-grid">
      <StatTile icon={HeartHandshake} tone="green" value={p?.contacts??'—'} label={tr('programme.peerContacts')} note={p?tr('programme.peerContactsNote',{patients:p.patients_reached}):undefined}/>
      <StatTile icon={Send} tone="blue" value={p?.referrals??'—'} label={tr('programme.referrals')} note={p?tr('programme.referralsNote',{held:p.referrals_held,rate:pct(p.referrals_held_percent),booked:p.referrals_booked}):undefined}/>
      <StatTile icon={CalendarCheck} tone="teal" value={pct(p?.attendance_percent)} label={tr('programme.attendance')} note={p?tr('programme.attendanceNote',{held:p.sessions_held,due:p.sessions_held+p.missed}):undefined}/>
      <StatTile icon={CalendarX} tone="red" value={p?.missed??'—'} label={tr('programme.missed')} note={tr('programme.missedNote')}/>
      <StatTile icon={Repeat} tone="purple" value={pct(p?.retention_percent)} label={tr('programme.retention')} note={p?retentionNote(p.retention_returned,p.retention_cohort):undefined}/>
    </div>
    {!cardsOnly&&<><h3 className="afya-stat-label" style={{...heading,margin:'22px 0 6px'}}>{tr('programme.byPeerTitle')}</h3>
    <p className="afya-stat-note" style={{margin:'0 0 10px'}}>{tr('programme.byPeerSubtitle')}</p>
    {p&&!p.referrals_by_peer.length?<p className="afya-stat-note" style={{margin:'0 0 6px'}}>{tr('programme.byPeerEmpty')}</p>:
    <div className="afya-table-wrap"><table className="admin-table" aria-label={tr('programme.byPeerTitle')}>
      <thead><tr><th>{tr('programme.colPeer')}</th><th style={{textAlign:'right'}}>{tr('programme.colReferrals')}</th><th style={{textAlign:'right'}}>{tr('programme.colBooked')}</th><th style={{textAlign:'right'}}>{tr('programme.colHeld')}</th><th style={{textAlign:'right'}}>{tr('programme.colSuccess')}</th></tr></thead>
      <tbody>{(p?.referrals_by_peer??[]).map(r=><tr key={r.peer_id}>
        <td style={{fontWeight:700}}>{r.peer_name}</td>
        <td style={{textAlign:'right'}}>{r.referrals}</td>
        <td style={{textAlign:'right'}}>{r.booked}</td>
        <td style={{textAlign:'right'}}>{r.held}</td>
        <td style={{textAlign:'right'}}>{pct(r.held_percent)}</td>
      </tr>)}</tbody>
    </table></div>}</>}
    <h3 className="afya-stat-label" style={heading}>{tr('programme.doctorHeading')}</h3>
    <div className="afya-stat-grid">
      <StatTile icon={Stethoscope} tone="green" value={d?.booked??'—'} label={tr('programme.doctorBooked')} note={d?tr('programme.doctorBookedNote',{cancelled:d.cancelled}):undefined}/>
      <StatTile icon={Users} tone="blue" value={d?.patients_reached??'—'} label={tr('programme.doctorPatients')} note={d?tr('programme.doctorPatientsNote',{doctors:d.doctors_active}):undefined}/>
      <StatTile icon={CalendarCheck} tone="teal" value={pct(d?.attendance_percent)} label={tr('programme.attendance')} note={d?tr('programme.attendanceNote',{held:d.attended,due:d.attended+d.missed}):undefined}/>
      <StatTile icon={CalendarX} tone="red" value={d?.missed??'—'} label={tr('programme.missed')} note={tr('programme.missedNote')}/>
      <StatTile icon={Repeat} tone="purple" value={pct(d?.retention_percent)} label={tr('programme.retention')} note={d?retentionNote(d.retention_returned,d.retention_cohort):undefined}/>
    </div>
    {!cardsOnly&&<><h3 className="afya-stat-label" style={{...heading,margin:'22px 0 6px'}}>{tr('programme.historyTitle')}</h3>
    <p className="afya-stat-note" style={{margin:'0 0 10px'}}>{history?.first_activity
      ?tr('programme.historySubtitle',{date:kenyaDay(history.first_activity)})
      :tr('programme.historyEmpty')}</p>
    {!!history?.months?.length&&<div className="afya-table-wrap"><table className="admin-table" aria-label={tr('programme.historyTitle')}>
      <thead><tr>
        <th>{tr('programme.colMonth')}</th>
        <th style={{textAlign:'right'}}>{tr('programme.peerContacts')}</th>
        <th style={{textAlign:'right'}}>{tr('programme.colPeerHeld')}</th>
        <th style={{textAlign:'right'}}>{tr('programme.colPeerMissed')}</th>
        <th style={{textAlign:'right'}}>{tr('programme.colReferralsHeld')}</th>
        <th style={{textAlign:'right'}}>{tr('programme.doctorBooked')}</th>
        <th style={{textAlign:'right'}}>{tr('programme.colAttended')}</th>
        <th style={{textAlign:'right'}}>{tr('programme.colDoctorMissed')}</th>
      </tr></thead>
      <tbody>{history.months.map((m)=><tr key={m.month}>
        <td style={{fontWeight:700}}>{m.month}{m.in_progress&&<span className="afya-stat-note"> {tr('programme.soFar')}</span>}</td>
        <td style={{textAlign:'right'}}>{m.peer.contacts}</td>
        <td style={{textAlign:'right'}}>{m.peer.sessions_held}</td>
        <td style={{textAlign:'right'}}>{m.peer.missed}</td>
        <td style={{textAlign:'right'}}>{m.peer.referrals_held} / {m.peer.referrals}</td>
        <td style={{textAlign:'right'}}>{m.doctor.booked}</td>
        <td style={{textAlign:'right'}}>{m.doctor.attended}</td>
        <td style={{textAlign:'right'}}>{m.doctor.missed}</td>
      </tr>)}</tbody>
    </table></div>}
    <p className="afya-stat-note" style={{marginTop:14}}>{tr('programme.anonymised')}</p></>}
  </Card>;
}
