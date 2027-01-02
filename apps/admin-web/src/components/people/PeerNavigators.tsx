// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

'use client';
import { tr, type MessageKey } from '@/lib/i18n';
import {ApprovedIcon, CrowdIcon, RefusedIcon, WaitingIcon} from '@/components/ui/smartIcons';
import {useEffect,useState,type ReactNode} from 'react';
import {ArrowLeft,Ban,CalendarCheck,Eye,MapPin,RotateCcw,UserCheck,XCircle} from 'lucide-react';
import {decideAdminPeer,getAdminPeerHistory,getPeerApplications,recordAdminView,type AdminPeer,type PeerApprovalStatus,type PeerDecision} from '../../lib/api';
import {blogErrorMessage} from '../../lib/blogErrors';
import {DIRECTORY_PAGE,useDirectory} from '../../lib/useDirectory';
import {Card,Chip,EmptyState,PageHead,Pagination,SearchField,StatTile,Tabs,eatDate,type ChipTone} from '../ui/afya';
import {NameChanges} from './NameChanges';
import {initialsOf} from './PatientsDirectory';
import {openSessions} from './PeerDirectory';
import {birthDateIn,birthDateText,usePersonRecord} from './birthDate';

/**
 * People & Care → Peer Navigators (docs/peer-navigator/PEER_NAVIGATOR_PLAN.md,
 * Phase 6). Same layout as Doctor Verification, without KMPDC. Peers sign up in
 * the Care app; an Admin approves before patients can see or book them.
 * Rejecting or suspending needs a note (the backend enforces it too). Admins
 * never see peer chat content or the patients a peer supports.
 */
type TabId=PeerApprovalStatus|'ALL';
const STATUS:Record<PeerApprovalStatus,{tone:ChipTone;label:string}>={
  PENDING:{tone:'warn',get label(){return tr('ui.pendingReview')}},APPROVED:{tone:'success',get label(){return tr('ui.approved')}},
  REJECTED:{tone:'danger',get label(){return tr('ui.rejected')}},SUSPENDED:{tone:'neutral',get label(){return tr('ui.suspended')}}};
const NOTE_MAX=500;
/** Which decisions each status allows, mirroring `admin_decide` in the backend. */
export const PEER_ACTIONS:Record<PeerApprovalStatus,PeerDecision[]>={PENDING:['reject','approve'],APPROVED:['suspend'],REJECTED:['approve'],SUSPENDED:['reinstate']};
export const peerDecisionNeedsNote=(a:PeerDecision)=>a==='reject'||a==='suspend';
const ACTION_LABEL:Record<PeerDecision,string>={get approve(){return tr('ui2.approve')},get reject(){return tr('ui2.reject')},get suspend(){return tr('ui2.suspend')},get reinstate(){return tr('ui2.reinstate')}};

function Field({label,children}:{label:string;children:ReactNode}){return <div><dt>{label}</dt><dd>{children||'—'}</dd></div>;}

export function PeerNavigators({onChanged}:{onChanged?:(pending:number)=>void}){
  const [revision,setRevision]=useState(0);
  const [tab,setTab]=useState<TabId>('PENDING');const [search,setSearch]=useState('');
  const [open,setOpen]=useState<AdminPeer|null>(null);
  // The server searches and cuts the page; who has waited longest comes first.
  const list=useDirectory(getPeerApplications,{q:search.trim(),status:tab==='ALL'?'':tab},revision);
  const {totals}=list;const pending=totals?.pending;
  useEffect(()=>{if(pending!==undefined)onChanged?.(pending);},[pending,onChanged]);

  if(open)return <PeerDetail peer={open} onBack={()=>setOpen(null)} onDecided={()=>{setOpen(null);setRevision(v=>v+1);}}/>;

  const value=(n:number|undefined)=>n??'—';
  return <div className="afya-stack">
    <PageHead title={tr('tpl.peersPending', { count: value(pending) })} subtitle={tr('ui4.approvePeerNavigatorsBeforePatientsCan')}/>
    <div className="afya-stat-grid">
      <StatTile icon={CrowdIcon} tone="blue" value={value(totals?.all)} label={tr('ui.totalApplications')}/>
      <StatTile icon={WaitingIcon} tone="amber" value={value(pending)} label={tr('ui.pendingReview')}/>
      <StatTile icon={ApprovedIcon} tone="green" value={value(totals?.approved)} label={tr('ui.approved')}/>
      <StatTile icon={RefusedIcon} tone="red" value={value(totals?totals.rejected+totals.suspended:undefined)} label={tr('ui.rejectedOrSuspended')}/>
    </div>
    <NameChanges role="PEER" onDecided={()=>setRevision(v=>v+1)}/>
    <section className="admin-card">
      <Tabs label={tr('ui.peerStatus')} value={tab} onChange={setTab} items={[
        {id:'PENDING',label:tr('ui.pendingReview'),count:pending},{id:'APPROVED',label:tr('ui.approved'),count:totals?.approved},
        {id:'REJECTED',label:tr('ui.rejected'),count:totals?.rejected},{id:'SUSPENDED',label:tr('ui.suspended'),count:totals?.suspended},
        {id:'ALL',label:tr('ui.all'),count:totals?.all}]}/>
      <div className="afya-filter-bar"><SearchField label={tr('ui.searchPeerNavigators')} placeholder={tr('ui.searchByNameCountyOrganisationOr')} value={search} onChange={setSearch}/></div>
      {list.failed&&<div className="afya-login-error" role="alert" style={{marginBottom:12}}>{tr('ui.peerNavigatorsCouldNotBeLoaded')} <button type="button" className="afya-btn-secondary" onClick={list.retry}>{tr('ui.retry')}</button></div>}
      <div className="afya-table-wrap">
        <table className="admin-table">
          <thead><tr><th>{tr('ui.applicant')}</th><th>{tr('ui.county2')}</th><th>{tr('ui.organisation')}</th><th>{tr('ui.applied')}</th><th>{tr('ui.status')}</th><th style={{textAlign:'right'}}>{tr('ui.actions')}</th></tr></thead>
          <tbody>{list.people.map(r=><tr key={r.id} className="admin-clickable-row" onClick={()=>{setOpen(r);void recordAdminView('PEER_NAVIGATOR',r.id);}}>
            <td><div style={{display:'flex',alignItems:'center',gap:10}}><span className="afya-avatar" aria-hidden>{initialsOf(r.full_name)}</span><span style={{fontWeight:700}}>{r.full_name}</span></div></td>
            <td>{r.county}</td><td>{r.organization||'—'}</td>
            <td style={{whiteSpace:'nowrap'}}>{eatDate(r.created_at)}</td>
            <td><Chip tone={STATUS[r.approval_status].tone}>{STATUS[r.approval_status].label}</Chip></td>
            <td style={{textAlign:'right'}}><button type="button" className="afya-btn-secondary" onClick={e=>{e.stopPropagation();setOpen(r);void recordAdminView('PEER_NAVIGATOR',r.id);}}><Eye size={15} aria-hidden/>{r.approval_status==='PENDING'?tr('ui2.review'):tr('ui2.view')}</button></td>
          </tr>)}</tbody>
        </table>
        {totals&&!list.people.length&&<EmptyState title={tab==='PENDING'?tr('ui2.noApplicationsAwaitingReview'):tr('ui2.noPeerNavigatorsHere')}>{tab==='PENDING'?tr('ui2.newPeerNavigatorSignUpsFrom'):tr('ui2.tryAnotherTabOrSearch')}</EmptyState>}
        {!totals&&!list.failed&&<EmptyState title={tr('ui.loading')}/>}
      </div>
      <Pagination offset={list.offset} pageSize={DIRECTORY_PAGE} total={totals?.matching??0} busy={list.busy} onChange={list.show}/>
    </section>
  </div>;
}

export function PeerDetail({peer,onBack,onDecided}:{peer:AdminPeer;onBack:()=>void;onDecided:()=>void}){
  const [note,setNote]=useState('');const [busy,setBusy]=useState(false);const [error,setError]=useState<string|null>(null);
  const actions=PEER_ACTIONS[peer.approval_status];
  const record=usePersonRecord(peer.id,getAdminPeerHistory);
  const dob=birthDateIn(record);
  const [now]=useState(()=>Date.now());
  // Suspending leaves them as they are, so the Admin hears of them first.
  const booked=actions.includes('suspend')?openSessions(record?.sessions??[],now).length:0;
  async function decide(action:PeerDecision){
    if(peerDecisionNeedsNote(action)&&!note.trim()){setError(tr(`tpl.peerNote.${action}` as MessageKey));return;}
    setBusy(true);setError(null);
    try{await decideAdminPeer(peer.id,action,note);onDecided();}
    catch(e){setError(blogErrorMessage(e));}
    finally{setBusy(false);}
  }
  const icon:Record<PeerDecision,ReactNode>={approve:<UserCheck size={16} aria-hidden/>,reject:<XCircle size={16} aria-hidden/>,suspend:<Ban size={16} aria-hidden/>,reinstate:<RotateCcw size={16} aria-hidden/>};
  return <div className="afya-stack">
    <button type="button" className="afya-back-link" onClick={onBack}><ArrowLeft size={16} aria-hidden/>{tr('ui.backToPeerNavigators')}</button>
    <section className="admin-card afya-profile-head">
      <span className="afya-avatar lg" aria-hidden>{initialsOf(peer.full_name)}</span>
      <div style={{flex:1,minWidth:0}}>
        <div style={{display:'flex',alignItems:'center',gap:10,flexWrap:'wrap'}}><h2 style={{margin:0,fontSize:22,fontWeight:800}}>{peer.full_name}</h2><Chip tone={STATUS[peer.approval_status].tone}>{STATUS[peer.approval_status].label}</Chip></div>
        <div className="afya-profile-meta"><span>{tr('ui.peerNavigator')}</span><span><MapPin size={14} aria-hidden/>{peer.county}</span></div>
      </div>
    </section>
    <div className="afya-two-col" style={{gridTemplateColumns:'repeat(auto-fit,minmax(min(100%,300px),1fr))'}}>
      <Card title={tr('ui.application')}><dl className="afya-dl">
        <Field label={tr('ui.fullName')}>{peer.full_name}</Field>
        <Field label={tr('ui.dateOfBirth')}>{birthDateText(dob)}</Field>
        <Field label={tr('ui.county2')}>{peer.county}</Field>
        <Field label={tr('ui.organisation')}>{peer.organization}</Field>
        <Field label={tr('ui.applied')}>{eatDate(peer.created_at)}</Field>
      </dl></Card>
      <Card title={tr('ui.contactReview')}><dl className="afya-dl">
        <Field label={tr('ui.email2')}>{peer.email}</Field>
        <Field label={tr('ui.phone2')}>{peer.phone_number}</Field>
        <Field label={tr('ui.lastReviewed')}>{peer.reviewed_at?eatDate(peer.reviewed_at):tr('ui2.notYetReviewed')}</Field>
        <Field label={tr('ui.reviewNote2')}>{peer.approval_note}</Field>
      </dl></Card>
    </div>
    <p className="afya-stat-note" style={{margin:0}}>{tr('ui.theApplicantAcceptedThePeerNavigator')}</p>
    {actions.length>0&&<Card title={tr('ui.decision')}>
      {booked>0&&<div className="afya-notice" role="status" style={{marginBottom:14,color:'inherit',fontSize:13.5}}>
        <CalendarCheck size={18} aria-hidden style={{flexShrink:0}}/>
        <span><strong style={{display:'inline',color:'inherit'}}>{booked===1?tr('withdrawal.sessionsOne'):tr('withdrawal.sessionsMany',{count:booked})}</strong> {tr('withdrawal.sessionsStay')}</span>
      </div>}
      <div className="afya-form">
        <label htmlFor="peer-note" className="afya-field-label">{tr(actions.some(peerDecisionNeedsNote)?'mix.noteRequired':'mix.noteOptional')}</label>
        <textarea id="peer-note" rows={3} maxLength={NOTE_MAX} value={note} onChange={e=>setNote(e.target.value)} placeholder={tr('ui.shownToThePeerNavigatorIn')}/>
      </div>
      {error&&<div className="afya-login-error" role="alert" style={{marginTop:10}}>{error}</div>}
      <div style={{display:'flex',justifyContent:'flex-end',gap:10,marginTop:12}}>
        {actions.map(a=><button key={a} type="button" className={peerDecisionNeedsNote(a)?'afya-btn-danger':'afya-btn-primary'} disabled={busy} onClick={()=>decide(a)}>{icon[a]}{busy?tr('ui2.working'):ACTION_LABEL[a]}</button>)}
      </div>
    </Card>}
  </div>;
}
