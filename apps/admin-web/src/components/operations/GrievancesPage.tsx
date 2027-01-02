// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

'use client';
import { tr } from '@/lib/i18n';
import {AppealIcon, ComplaintIcon, DoneIcon, HourglassIcon} from '@/components/ui/smartIcons';
import {useEffect,useMemo,useState} from 'react';
import {Gavel,RotateCcw,Scale,X} from 'lucide-react';
import type {GrievanceItem} from '../../data/adminStore';
import {decideAppeal,listAppeals,recordAppeal,type GrievanceAppeal} from '../../lib/reviewApi';
import {Card,Chip,EmptyState,LoadFailed,PageHead,Pagination,SearchField,StatTile,Tabs,eatDate,type ChipTone} from '../ui/afya';

/**
 * Operations & Safety → Consultation Grievances (Operations board, panel 4):
 * complaints, adjudication queue, resolved and appeals. Adjudication keeps
 * the existing dialog and endpoints. Appeals are recorded by an Admin on the
 * patient's behalf against a warned or dismissed decision (product owner,
 * 2026-11-14). Manual "Log Complaint" and assignment have no backend.
 */
type TabId='all'|'queue'|'resolved'|'appeals';
const PAGE=20;
const STATUS:Record<GrievanceItem['status'],{tone:ChipTone;label:string}>={
  PENDING_REVIEW:{tone:'warn',get label(){return tr('ui.pendingReview')}},UNDER_INVESTIGATION:{tone:'purple',get label(){return tr('ui.underAdjudication')}},
  WARNED:{tone:'danger',get label(){return tr('ui.doctorWarned')}},DISMISSED:{tone:'neutral',get label(){return tr('ui.dismissed')}},
};
const APPEAL:Record<GrievanceAppeal['status'],{tone:ChipTone;label:string}>={OPEN:{tone:'warn',get label(){return tr('ui.open')}},UPHELD:{tone:'neutral',get label(){return tr('ui.upheld')}},OVERTURNED:{tone:'info',get label(){return tr('ui.overturned')}}};
const ACTION_LABEL:Record<string,string>={get WARNING(){return tr('ui2.doctorWarned')},get DISMISS(){return tr('ui2.dismissed')}};
const pending=(g:GrievanceItem)=>g.status==='PENDING_REVIEW'||g.status==='UNDER_INVESTIGATION';
const appealable=(g:GrievanceItem)=>g.status==='WARNED'||g.status==='DISMISSED';

export function GrievancesPage({grievances,onOpen,onChanged,failed=false,onRetry}:{failed?:boolean;onRetry?:()=>void;grievances:GrievanceItem[];onOpen:(id:string)=>void;onChanged:()=>Promise<void>|void}){
  const [tab,setTab]=useState<TabId>('all');const [search,setSearch]=useState('');const [target,setTarget]=useState('ALL');const [offset,setOffset]=useState(0);
  const [appeals,setAppeals]=useState<GrievanceAppeal[]|null>(null);const [appealError,setAppealError]=useState(false);const [revision,setRevision]=useState(0);
  const [recordFor,setRecordFor]=useState<GrievanceItem|null>(null);const [decideFor,setDecideFor]=useState<{appeal:GrievanceAppeal;decision:'UPHOLD'|'OVERTURN'}|null>(null);
  useEffect(()=>{let active=true;listAppeals().then(a=>{if(active){setAppeals(a);setAppealError(false);}}).catch(()=>{if(active)setAppealError(true);});return()=>{active=false;};},[revision]);
  const openAppealFor=useMemo(()=>new Set((appeals??[]).filter(a=>a.status==='OPEN').map(a=>a.grievance_id)),[appeals]);

  const rows=grievances.filter(g=>{
    if(tab==='queue'&&!pending(g))return false;
    if(tab==='resolved'&&pending(g))return false;
    if(target!=='ALL'&&g.target!==target)return false;
    const q=search.trim().toLowerCase();
    return !q||`${g.id} ${g.patient.name} ${g.doctor.name} ${g.doctor.registrationNumber} ${g.category} ${g.claimSummary}`.toLowerCase().includes(q);
  });
  // The last row of a page can leave the list while that page is open.
  const start=offset<rows.length?offset:0;
  const queue=grievances.filter(pending).length;const resolved=grievances.length-queue;
  const openAppeals=(appeals??[]).filter(a=>a.status==='OPEN').length;
  async function after(){setRecordFor(null);setDecideFor(null);setRevision(v=>v+1);await onChanged();}

  return <div className="afya-stack">
    <PageHead title={tr('ui.consultationGrievances')} subtitle={tr('ui4.managePatientComplaintsAdjudicateThemAnd')}/>
    <div className="afya-stat-grid">
      <StatTile icon={ComplaintIcon} tone="blue" value={grievances.length} label={tr('ui.totalComplaints')}/>
      <StatTile icon={HourglassIcon} tone="amber" value={queue} label={tr('ui.awaitingAdjudication')}/>
      <StatTile icon={DoneIcon} tone="green" value={resolved} label={tr('ui.resolved')} note={grievances.length?`${Math.round(resolved/grievances.length*100)}% of all complaints`:undefined}/>
      <StatTile icon={AppealIcon} tone="purple" value={appeals?openAppeals:'—'} label={tr('ui.openAppeals')}/>
    </div>
    <Card>
      <Tabs label={tr('ui.grievances')} value={tab} onChange={v=>{setTab(v);setOffset(0);}} items={[{id:'all',label:tr('ui.complaints'),count:grievances.length},{id:'queue',label:tr('ui.adjudicationQueue'),count:queue},{id:'resolved',label:tr('ui.resolved'),count:resolved},{id:'appeals',label:tr('ui.appeals'),count:appeals?.length}]}/>
      {tab==='appeals'?<>
        {appealError&&<div className="afya-login-error" role="alert" style={{marginBottom:12}}>{tr('ui.appealsCouldNotBeLoaded')} <button type="button" className="afya-btn-secondary" onClick={()=>setRevision(v=>v+1)}>{tr('ui.retry')}</button></div>}
        <div className="afya-table-wrap"><table className="admin-table">
          <thead><tr><th>{tr('ui.grievance')}</th><th>{tr('ui.appealedDecision')}</th><th>{tr('ui.reason')}</th><th>{tr('ui.recorded')}</th><th>{tr('ui.status')}</th><th style={{textAlign:'right'}}>{tr('ui.actions')}</th></tr></thead>
          <tbody>{(appeals??[]).map(a=><tr key={a.id}>
            <td><div style={{fontWeight:700}}>{a.grievance_number}</div><div className="afya-stat-note">{a.category} · {a.target==='DOCTOR'?tr('ui2.doctor'):tr('ui2.system')}</div></td>
            <td>{ACTION_LABEL[a.appealed_action]??a.appealed_action}<div className="afya-stat-note">{eatDate(a.appealed_at)}</div></td>
            <td style={{maxWidth:340}}>{a.reason}{a.decision_note&&<div className="afya-stat-note">{tr('mix.decisionPrefix')}{a.decision_note}</div>}</td>
            <td style={{whiteSpace:'nowrap'}}>{eatDate(a.recorded_at)}</td>
            <td><Chip tone={APPEAL[a.status].tone}>{APPEAL[a.status].label}</Chip>{a.decided_at&&<div className="afya-stat-note">{eatDate(a.decided_at)}</div>}</td>
            <td style={{textAlign:'right',whiteSpace:'nowrap'}}>{a.status==='OPEN'&&<>
              <button type="button" className="afya-btn-secondary" onClick={()=>setDecideFor({appeal:a,decision:'UPHOLD'})}>{tr('ui.uphold')}</button>
              <button type="button" className="afya-btn-primary" style={{marginLeft:8}} onClick={()=>setDecideFor({appeal:a,decision:'OVERTURN'})}><RotateCcw size={15} aria-hidden/>{tr('ui.overturn')}</button>
            </>}</td>
          </tr>)}</tbody>
        </table>{appeals&&!appeals.length&&<EmptyState title={tr('ui.noAppealsRecorded')}>{tr('ui.recordAnAppealFromAWarned')}</EmptyState>}</div>
      </>:<>
        <div className="afya-filter-bar">
          <SearchField label={tr('ui.searchComplaints')} placeholder={tr('ui.searchByComplaintIdPatientDoctor')} maxLength={150} value={search} onChange={v=>{setSearch(v);setOffset(0);}}/>
          <select className="afya-select" aria-label={tr('ui.target')} value={target} onChange={e=>{setTarget(e.target.value);setOffset(0);}}><option value="ALL">{tr('ui.allTargets')}</option><option value="DOCTOR">{tr('ui.againstADoctor')}</option><option value="SYSTEM">{tr('ui.againstTheSystem')}</option></select>
        </div>
        {failed&&<LoadFailed onRetry={onRetry}>{tr('ui.complaintsCouldNotBeLoaded')}</LoadFailed>}
        <div className="afya-table-wrap"><table className="admin-table">
          <thead><tr><th>ID</th><th>{tr('ui.patient')}</th><th>{tr('ui.complaint')}</th><th>{tr('ui.doctor')}</th><th>{tr('ui.target')}</th><th>{tr('ui.status')}</th><th style={{textAlign:'right'}}>{tr('ui.actions')}</th></tr></thead>
          <tbody>{rows.slice(start,start+PAGE).map(g=>{const s=STATUS[g.status]??{tone:'neutral' as ChipTone,label:g.status};return <tr key={g.id} className="admin-clickable-row" onClick={()=>onOpen(g.id)}>
            <td><div style={{fontWeight:700}}>{g.id}</div><div className="afya-stat-note">{g.relativeTime}</div></td>
            <td style={{fontWeight:650}}>{g.patient.name}</td>
            <td style={{maxWidth:320}}><div style={{fontWeight:650}}>{g.category}</div><div className="afya-stat-note" style={{whiteSpace:'nowrap',overflow:'hidden',textOverflow:'ellipsis'}}>{g.claimSummary}</div></td>
            <td>{g.doctor.name}<div className="afya-stat-note">{g.doctor.registrationNumber}</div></td>
            <td><Chip tone={g.target==='DOCTOR'?'danger':'info'}>{g.target==='DOCTOR'?tr('ui2.doctor'):tr('ui2.system')}</Chip></td>
            <td><Chip tone={s.tone}>{s.label}</Chip>{openAppealFor.has(g.backendId??'')&&<div style={{marginTop:4}}><Chip tone="warn">{tr('ui.appealOpen')}</Chip></div>}</td>
            <td style={{textAlign:'right',whiteSpace:'nowrap'}}>
              {appealable(g)&&g.backendId&&!openAppealFor.has(g.backendId)&&<button type="button" className="afya-btn-secondary" onClick={e=>{e.stopPropagation();setRecordFor(g);}}><Scale size={15} aria-hidden/>{tr('ui.recordAppeal')}</button>}
              <button type="button" className={pending(g)?'afya-btn-primary':'afya-btn-secondary'} style={{marginLeft:8}} onClick={e=>{e.stopPropagation();onOpen(g.id);}}>{pending(g)?<><Gavel size={15} aria-hidden/>{tr('ui.adjudicate')}</>:tr('ui2.view')}</button>
            </td>
          </tr>;})}</tbody>
        </table>{!rows.length&&!(failed&&!grievances.length)&&<EmptyState title={grievances.length?tr('ui2.noComplaintsMatchTheseFilters'):tr('ui2.noComplaintsFiled')}>{grievances.length?tr('ui2.tryAnotherTabTargetOrSearch'):tr('ui2.complaintsPatientsFileAboutAConsultation')}</EmptyState>}</div>
        <Pagination offset={start} pageSize={PAGE} total={rows.length} onChange={setOffset}/>
      </>}
    </Card>
    {recordFor&&<TextDialog title={tr('tpl.recordAppeal', { id: recordFor.id })} sub={tr('tpl.againstDecision', { decision: STATUS[recordFor.status]?.label ?? '' })} label={tr('ui.patientSReasonForAppealing')} confirm={tr('ui4.recordAppeal')}
      onClose={()=>setRecordFor(null)} onSubmit={async text=>{await recordAppeal(recordFor.backendId!,text);await after();}}/>}
    {decideFor&&<TextDialog title={decideFor.decision==='OVERTURN'?tr('tpl.overturnDecision', { id: decideFor.appeal.grievance_number }):tr('tpl.upholdDecision', { id: decideFor.appeal.grievance_number })}
      sub={decideFor.decision==='OVERTURN'?tr('ui2.theDecisionIsKeptAsHistory'):tr('ui2.theOriginalDecisionStands')}
      label={tr('ui.decisionNote')} confirm={decideFor.decision==='OVERTURN'?tr('ui2.overturn'):tr('ui2.uphold')} danger={decideFor.decision==='OVERTURN'}
      onClose={()=>setDecideFor(null)} onSubmit={async text=>{await decideAppeal(decideFor.appeal.id,decideFor.decision,text);await after();}}/>}
  </div>;
}

function TextDialog({title,sub,label,confirm,danger,onClose,onSubmit}:{title:string;sub:string;label:string;confirm:string;danger?:boolean;onClose:()=>void;onSubmit:(text:string)=>Promise<void>}){
  const [text,setText]=useState('');const [busy,setBusy]=useState(false);const [error,setError]=useState('');
  async function submit(){
    const value=text.trim();if(value.length<8){setError(tr('ui.writeAtLeast8Characters'));return;}
    setBusy(true);setError('');
    try{await onSubmit(value);}catch(e){const m=e instanceof Error?e.message:'';setError(m.includes('[409]')?tr('ui2.thisChangedInTheMeantimeClose'):tr('ui2.thisCouldNotBeSavedTry'));setBusy(false);}
  }
  return <div className="admin-modal-backdrop" role="dialog" aria-modal="true" aria-label={title} onClick={e=>{if(e.target===e.currentTarget&&!busy)onClose();}}>
    <div className="admin-modal-card" style={{maxWidth:560}}>
      <div className="afya-modal-head"><div><div className="afya-modal-title">{title}</div><div className="afya-modal-sub">{sub}</div></div>
        <button type="button" className="afya-icon-btn" aria-label={tr('ui.close')} disabled={busy} onClick={onClose}><X size={18}/></button></div>
      <div className="afya-form" style={{padding:'16px 22px'}}>
        <label htmlFor="dialog-text">{label} *</label>
        <textarea id="dialog-text" rows={4} maxLength={2000} value={text} onChange={e=>setText(e.target.value)}/>
        <span className="afya-stat-note">{tr('ui.n82000CharactersSavedToThe')}</span>
        {error&&<div className="afya-login-error" role="alert">{error}</div>}
      </div>
      <div className="afya-modal-foot">
        <button type="button" className="afya-btn-secondary" disabled={busy} onClick={onClose}>{tr('ui.cancel')}</button>
        <button type="button" className={danger?'afya-btn-danger':'afya-btn-primary'} disabled={busy} onClick={()=>void submit()}>{busy?tr('ui2.saving'):confirm}</button>
      </div>
    </div>
  </div>;
}
