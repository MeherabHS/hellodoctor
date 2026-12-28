// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

'use client';
import { tr } from '@/lib/i18n';
import {useEffect,useMemo,useState,type ReactNode} from 'react';
import {ArrowLeft,Download,FileText,HeartHandshake,Power,ShieldAlert} from 'lucide-react';
import type {PatientRecordItem} from '../../data/adminStore';
import {getAdminPatientPeerSessions,type AdminPatientPeerSession,type OpenBooking} from '../../lib/api';
import {BookingRows,CancelBooking} from './DoctorStanding';
import {SESSION_STATUS,sessionStatus} from './PeerDirectory';
import type {LoadState} from '../../lib/useBackendSync';
import {Card,Chip,EmptyState,LoadFailed,Tabs,eatDate,type ChipTone} from '../ui/afya';
import {ACTIVITY_CHIP,activityOf,ageFrom,genderLabel,initialsOf} from './PatientsDirectory';

/**
 * People & Care → patient record (People & Care board, panel 2): profile,
 * visit timeline, consultations and uploaded documents. No conditions, care
 * plan, risk level, prescriptions or chat (product owner, 2026-11-14).
 * Peer Navigator sessions are listed with the doctor consultations
 * (2026-11-15): date, peer, chat or call, status. Never the topic the patient
 * wrote or any message. While the account is switched off, the consultations
 * still booked are listed and can be cancelled (2026-12-28). Opening the record is audited by the server when it
 * loads the patient's dossier.
 */
type Tab='timeline'|'consultations'|'attachments';
const OUTCOME:Record<string,{tone:ChipTone;label:string}>={
  COMPLETED_WITH_RX:{tone:'success',get label(){return tr('ui.completedPrescriptionIssued')}},
  COMPLETED_NO_RX:{tone:'success',get label(){return tr('ui.completedNoPrescription')}},
  REFERRED:{tone:'info',get label(){return tr('ui.referred')}},
  ESCALATED:{tone:'warn',get label(){return tr('ui.escalated')}},
};
const STATUS_TONE:Record<string,ChipTone>={COMPLETED:'success',CANCELLED:'neutral',NO_SHOW:'danger',CONFIRMED:'info',WAITING:'info',IN_CONSULTATION:'purple'};
const title=(s:string)=>s?s.charAt(0)+s.slice(1).toLowerCase().replaceAll('_',' '):'—';
const modality=(m:string)=>m==='VIDEO'?tr('ui2.videoConsultation'):m==='CHAT'?'24h chat consultation':title(m);

export function PatientRecord({patient,onBack,onExport,onErase,onAccess,busy,load='ready',onRetry,loadPeerSessions=getAdminPatientPeerSessions}:{patient:PatientRecordItem;onBack:()=>void;onExport:()=>void;onErase:()=>void;/** Switch the account on (true) or off. */onAccess?:(on:boolean)=>void;busy:boolean;load?:LoadState;onRetry?:()=>void;loadPeerSessions?:(patientId:string)=>Promise<AdminPatientPeerSession[]>}){
  const [tab,setTab]=useState<Tab>('timeline');
  const patientId=patient.backendId??patient.key;
  const [peerSessions,setPeerSessions]=useState<AdminPatientPeerSession[]>([]);
  const [peerError,setPeerError]=useState(false);
  useEffect(()=>{let active=true;loadPeerSessions(patientId).then(r=>{if(active){setPeerSessions(r);setPeerError(false);}}).catch(()=>{if(active)setPeerError(true);});return()=>{active=false;};},[patientId,loadPeerSessions]);
  const visits=[...(patient.visits??[])].sort((a,b)=>(b.createdAt??'').localeCompare(a.createdAt??''));
  // Doctor consultations and peer sessions on one timeline, newest first.
  const timeline=useMemo(()=>[
    ...visits.map(v=>({kind:'doctor' as const,at:v.createdAt??'',v})),
    ...peerSessions.map(p=>({kind:'peer' as const,at:p.start_time,p})),
  ].sort((a,b)=>b.at.localeCompare(a.at)),[visits,peerSessions]);
  const peerDone=peerSessions.filter(p=>p.status==='COMPLETED').length;
  const docs=patient.vaultRecords??[];
  // "Nothing yet" is only said once the record has really been loaded.
  const known=load==='ready';
  const [now]=useState(()=>Date.now());
  const age=ageFrom(patient.dateOfBirth,now);const activity=ACTIVITY_CHIP[activityOf(patient,now)];
  const off=patient.accountActive===false;
  const [cancelling,setCancelling]=useState<OpenBooking|null>(null);const [cancelled,setCancelled]=useState<string[]>([]);
  const booked=off?(patient.bookings??[]).filter(b=>!cancelled.includes(b.appointment_id)):[];
  // A family member's booking carries their name, too.
  const withWhom=(b:OpenBooking)=>[b.doctor_name??tr('ui.doctor'),...(b.patient_id===patientId?[]:[b.patient_name])].join(' · ');
  const summary:[string,ReactNode][]=[
    [tr('ui.patientId'),patient.id],[tr('ui.gender'),genderLabel(patient.gender)],[tr('ui.dateOfBirth'),patient.dateOfBirth?`${eatDate(patient.dateOfBirth)}${age!==null?tr('tpl.ageYears', { age }):''}`:'—'],
    [tr('ui.registered'),eatDate(patient.registeredAt)],[tr('ui.lastVisit'),eatDate(patient.lastConsultAt)],
    [tr('ui.consultations'),tr('tpl.consultationsBreakdown', { total: patient.consultationsCount??0, video: patient.videoVisits??0, chat: patient.chatSessions??0 })],[tr('ui.peerSessions'),tr('tpl.peerBreakdown', { total: peerSessions.length, done: peerDone })],[tr('ui.documents'),String(docs.length)],
  ];

  return <div className="afya-stack">
    <button type="button" className="afya-back-link" onClick={onBack}><ArrowLeft size={16} aria-hidden/>{tr('ui.backToPatientsDirectory')}</button>
    <section className="admin-card afya-profile-head">
      <span className="afya-avatar lg" aria-hidden>{initialsOf(patient.name)}</span>
      <div style={{flex:1,minWidth:0}}>
        <div style={{display:'flex',alignItems:'center',gap:10,flexWrap:'wrap'}}><h2 style={{margin:0,fontSize:22,fontWeight:800}}>{patient.name}</h2>{off?<Chip tone="danger">{tr('access.switchedOff')}</Chip>:<Chip tone={activity.tone}>{activity.label}</Chip>}</div>
        <div className="afya-profile-meta"><span>{patient.id}</span><span>{genderLabel(patient.gender)}{age!==null?tr('mix.ageSuffix', { age }):''}</span><span>{tr('mix.registeredOn', { date: eatDate(patient.registeredAt) })}</span></div>
      </div>
      <div style={{display:'flex',gap:8,flexWrap:'wrap'}}>
        {/* A family member has no account; until the record is loaded nobody knows. */}
        {onAccess&&patient.userId&&typeof patient.accountActive==='boolean'&&<button type="button" className={off?'afya-btn-secondary':'afya-btn-danger'} disabled={busy} onClick={()=>onAccess(off)}><Power size={15} aria-hidden/>{tr(off?'access.onAccount':'access.offAccount')}</button>}
        <button type="button" className="afya-btn-secondary" disabled={busy} onClick={onExport}><Download size={16} aria-hidden/>{busy?tr('ui2.working'):tr('ui2.exportDataJson2')}</button>
        <button type="button" className="afya-btn-danger" disabled={busy} onClick={onErase}><ShieldAlert size={16} aria-hidden/>{tr('ui.eraseAnonymize')}</button>
      </div>
    </section>
    {booked.length>0&&<Card title={tr('access.bookedTitle')}>
      <p style={{margin:'0 0 10px',fontSize:13.5}}><strong>{booked.length===1?tr('access.bookedOne'):tr('access.bookedMany',{count:booked.length})}</strong> {tr('access.bookedCancel')}</p>
      <BookingRows bookings={booked} who={withWhom} onCancel={setCancelling}/>
    </Card>}
    {cancelling&&<CancelBooking booking={cancelling} who={withWhom(cancelling)} told={tr('access.cancelTold')} onClose={()=>setCancelling(null)} onCancelled={id=>{setCancelled(list=>[...list,id]);onRetry?.();}}/>}

    <div className="afya-two-col afya-record">
      <Card title={tr('ui.patientSummary')}>
        <dl className="afya-dl">{summary.map(([k,v])=><div key={k}><dt>{k}</dt><dd>{v}</dd></div>)}</dl>
      </Card>
      <section className="admin-card">
        <Tabs label={tr('ui.patientRecord')} value={tab} onChange={setTab} items={[{id:'timeline',label:tr('ui.visitsTimeline')},{id:'consultations',label:tr('ui.consultations'),count:visits.length+peerSessions.length},{id:'attachments',label:tr('ui.attachments'),count:docs.length}]}/>
        {load==='failed'&&<LoadFailed onRetry={onRetry}>{tr('ui.recordCouldNotBeLoaded')}</LoadFailed>}
        {load==='loading'&&!visits.length&&<EmptyState title={tr('ui.loading')}/>}
        {tab==='timeline'&&(timeline.length?<ol className="afya-timeline">{timeline.map(item=>{if(item.kind==='peer'){const p=item.p;const st=SESSION_STATUS[sessionStatus(p)];return <li key={`peer-${p.request_id}`}>
          <div className="afya-timeline-head"><strong style={{display:'inline-flex',alignItems:'center',gap:6}}><HeartHandshake size={15} aria-hidden/>{eatDate(p.start_time)} · Peer support {p.support_type==='CALL'?'call':'chat'}</strong><Chip tone={st.tone}>{st.label}</Chip></div>
          <div className="afya-stat-note">{tr('mix.withPeer', { name: p.peer_name })}{p.messages?tr('mix.messagesCount', { count: p.messages }):''}</div>
        </li>;}const v=item.v;const out=v.outcome?OUTCOME[v.outcome]:null;return <li key={v.appointmentId}>
          <div className="afya-timeline-head"><strong>{eatDate(v.createdAt)} · {modality(v.modality)}</strong>{out?<Chip tone={out.tone}>{out.label}</Chip>:<Chip tone={STATUS_TONE[v.status]??'neutral'}>{title(v.status)}</Chip>}</div>
          <div className="afya-stat-note">{tr('mix.withName', { name: v.doctor })}{v.appointmentNumber?` · ${v.appointmentNumber}`:''}</div>
        </li>;})}</ol>:known&&<EmptyState title={tr('ui.noVisitsYet')}>{tr('ui.consultationsAndPeerSupportSessionsAppea')}</EmptyState>)}
        {tab==='consultations'&&<div className="afya-table-wrap"><table className="admin-table">
          <thead><tr><th>{tr('ui.date')}</th><th>{tr('ui.reference')}</th><th>{tr('ui.doctor')}</th><th>{tr('ui.type')}</th><th>{tr('ui.status')}</th><th>{tr('ui.outcome')}</th></tr></thead>
          <tbody>{visits.map(v=><tr key={v.appointmentId}><td style={{whiteSpace:'nowrap'}}>{eatDate(v.createdAt)}</td><td>{v.appointmentNumber||'—'}</td><td>{v.doctor}</td><td>{v.modality==='VIDEO'?tr('ui2.video'):v.modality==='CHAT'?tr('ui2.chat'):title(v.modality)}</td><td><Chip tone={STATUS_TONE[v.status]??'neutral'}>{title(v.status)}</Chip></td><td>{v.outcome?OUTCOME[v.outcome]?.label??title(v.outcome):'—'}</td></tr>)}</tbody>
        </table>{!visits.length&&known&&<EmptyState title={tr('ui.noConsultationsYet')}/>}
        <h3 className="afya-subhead" style={{margin:'20px 0 8px',fontSize:15,fontWeight:800}}>{tr('ui.peerSupportSessions')}</h3>
        {peerError&&<div className="afya-login-error" role="alert">{tr('ui.peerSessionsCouldNotBeLoaded')}</div>}
        <table className="admin-table">
          <thead><tr><th>{tr('ui.date')}</th><th>{tr('ui.peerNavigator')}</th><th>{tr('ui.type')}</th><th>{tr('ui.status')}</th><th>{tr('ui.messages')}</th></tr></thead>
          <tbody>{peerSessions.map(p=><tr key={p.request_id}><td style={{whiteSpace:'nowrap'}}>{eatDate(p.start_time)}</td><td>{p.peer_name}</td><td>{p.support_type==='CALL'?tr('ui2.call'):tr('ui2.chat')}</td><td><Chip tone={SESSION_STATUS[sessionStatus(p)].tone}>{SESSION_STATUS[sessionStatus(p)].label}</Chip></td><td>{p.messages}</td></tr>)}</tbody>
        </table>{!peerSessions.length&&!peerError&&<EmptyState title={tr('ui.noPeerSupportSessionsYet')}/>}</div>}
        {tab==='attachments'&&(docs.length?<div className="afya-doc-grid">{docs.map(d=><div key={d.id} className="afya-doc">
          <FileText size={22} aria-hidden color="var(--afya-danger-fg)"/>
          <div style={{flex:1,minWidth:0}}><div style={{fontWeight:700}}>{d.mimeType==='application/pdf'?tr('ui2.pdfDocument'):tr('ui2.image')} · {(d.fileSizeBytes/1024).toFixed(0)} KB</div>
            <div className="afya-stat-note">{tr('mix.uploadedOn', { date: eatDate(d.createdAt) })}</div></div>
          {/* Admin sees that a document exists, never its contents (product owner, 2026-11-24). */}
          {d.securityStatus==='CLEAN'?<Chip tone="neutral">{tr('mix.uploadedNotViewable')}</Chip>:<Chip tone="danger">{tr('ui.notClearedForViewing')}</Chip>}
        </div>)}</div>:known&&<EmptyState title={tr('ui.noDocuments')}>{tr('ui.prescriptionOrLabPhotosThePatient')}</EmptyState>)}
      </section>
    </div>
    <p className="afya-stat-note" style={{margin:0}}>{tr('ui.confidentialRecordAccessIsAudited')}</p>
  </div>;
}
