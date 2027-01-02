// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

'use client';
import { tr } from '@/lib/i18n';
import {AllIcon, LiveIcon, SafetyIcon, WaitingIcon} from '@/components/ui/smartIcons';
import {useEffect,useRef,useState} from 'react';
import {getActivity,humanize,placePart,SEARCH_PATTERN,type ActivityArea,type ActivityPart} from '../../lib/activityApi';
import {pageOf,savedFileText} from '../../lib/activityText';
import {Card,Chip,EmptyState,PageHead,Pages,RefreshButton,SearchField,StatTile,Tabs,type ChipTone} from '../ui/afya';

/**
 * Activity Log (product owner, 2026-11-14): every Admin sees who did what and
 * when, across the whole platform. Page 1 is refreshed live; an older page
 * stays as it is and is read once. Admins are named by email;
 * patients and doctors appear only by role. No record contents (before/after
 * values, reasons, medical detail) are ever shown. Every value is rendered as
 * text by React.
 */
const POLL_MS = 10_000;
const AREAS: {id: ActivityArea; label: string}[] = [
  {id: 'all', get label(){return tr('ui.all')}}, {id: 'content', get label(){return tr('ui.content')}}, {id: 'people', get label(){return tr('ui.peopleCare')}},
  {id: 'operations', get label(){return tr('ui.operations')}}, {id: 'campaigns', get label(){return tr('ui.campaigns')}},
  {id: 'security', get label(){return tr('ui.signIns')}}, {id: 'team', get label(){return tr('ui.adminTeam')}},
];
const ROLE_LABEL: Record<string, string> = {get ADMIN(){return tr('ui2.admin')}, get DOCTOR(){return tr('ui2.aDoctor')}, get PATIENT(){return tr('ui2.aPatient')}, get SYSTEM(){return tr('ui2.system')}};
/** Plain-language names for actions whose codes read poorly. */
const ACTION_LABEL: Record<string, string> = {
  get ADMIN_REAUTH_FAILED(){return tr('ui2.wrongPasswordWhenConfirming')},
  get ADMIN_SIGNED_IN(){return tr('ui2.signedInToAdmin')},
  get PATIENT_RECORD_VIEWED(){return tr('ui2.openedPatientRecord')},
  get DOCTOR_RECORD_VIEWED(){return tr('ui2.openedDoctorRecord')},
  get DOCTOR_DOCUMENT_VIEWED(){return tr('ui2.viewedDoctorVerificationDocument')},
  get COMPLIANCE_ALERTS_VIEWED(){return tr('ui2.viewedRxComplianceAlerts')},
  get PEER_NAVIGATOR_RECORD_VIEWED(){return tr('ui2.openedPeerNavigatorApplication')},
  get PEER_NAVIGATOR_HISTORY_VIEWED(){return tr('ui2.openedPeerNavigatorRecord')},
  get ADMIN_RECORD_VIEWED(){return tr('ui2.viewedRecordDetails')},
  get ADMIN_ACTION(){return tr('ui2.adminAction')},
  get AUTH_ROLE_MISMATCH(){return tr('ui2.blockedForgedRoleInSession')},
  get ADMIN_INVITATION_SENT(){return tr('ui2.invitedAnAdmin')},
  get ADMIN_INVITATION_RESENT(){return tr('ui2.resentAnAdminInvitation')},
  get ADMIN_INVITATION_REVOKED(){return tr('ui2.revokedAnAdminInvitation')},
  get ADMIN_INVITATION_ACCEPTED(){return tr('ui2.acceptedAnAdminInvitation')},
  get PATIENT_DIRECTORY_EXPORTED(){return tr('directoryPdf.patientsDownloaded')},
  get DOCTOR_DIRECTORY_EXPORTED(){return tr('directoryPdf.doctorsDownloaded')},
  get PEER_DIRECTORY_EXPORTED(){return tr('directoryPdf.peersDownloaded')},
  get PATIENT_RECORD_EXPORTED(){return tr('directoryPdf.patientRecordDownloaded')},
  get DOCTOR_RECORD_EXPORTED(){return tr('directoryPdf.doctorRecordDownloaded')},
  get PROGRAMME_RESULTS_EXPORTED(){return tr('activity.resultsDownloaded')},
  get REFERRALS_BY_PEER_EXPORTED(){return tr('activity.referralsDownloaded')},
  get INCIDENT_LOG_EXPORTED(){return tr('activity.incidentsDownloaded')},
  get ADMIN_PHOTO_CHANGED(){return tr('activity.photoChanged')},
  get ADMIN_PHOTO_REMOVED(){return tr('activity.photoRemoved')},
  get ADMIN_DETAILS_CHANGED(){return tr('activity.detailsChanged')},
  get SESSION_REVOKED(){return tr('activity.signedOut')},
  get PLAY_REVIEW_FIXED_CODE(){return tr('activity.reviewSignIn')},
  get DOCTOR_PROFESSIONAL_VERIFY(){return tr('activity.doctorVerified')},
  get DOCTOR_PROFESSIONAL_REJECT(){return tr('activity.doctorRejected')},
  get DOCTOR_PROFESSIONAL_REVOKE(){return tr('activity.doctorWithdrawn')},
  get DOCTOR_PROFESSIONAL_REINSTATE(){return tr('activity.doctorReinstated')},
  get ACCOUNT_DEACTIVATED(){return tr('activity.accountOff')},
  get ACCOUNT_REACTIVATED(){return tr('activity.accountOn')},
  get NAME_CHANGE_REQUESTED(){return tr('activity.nameAsked')},
  get NAME_CHANGE_APPROVED(){return tr('activity.nameAccepted')},
  get NAME_CHANGE_REJECTED(){return tr('activity.nameKept')},
  get ADMIN_CANCELLED_APPOINTMENT(){return tr('activity.bookingCancelled')},
  get ADMIN_CANCELLED_PEER_SESSION(){return tr('activity.peerSessionCancelled')},
  get SYSTEM_ERROR_RESOLVED(){return tr('activity.incidentResolved')},
  get SYSTEM_ERROR_ACKNOWLEDGED(){return tr('activity.incidentInvestigating')},
};
/** Plain-language names for record types, matching the screen that owns them. */
const RESOURCE_LABEL: Record<string, string> = {
  get SYSTEM_ERROR_LOG(){return tr('activity.incident')},
  get SYSTEM_ERROR(){return tr('activity.incident')},
  get PROGRAMME_REPORT(){return tr('results.title')},
  get AUTH_SESSION(){return tr('activity.session')},
  get ADMIN_PROFILE(){return tr('profile.title')},
};
const RESULT_TONE: Record<string, ChipTone> = {SUCCESS: 'success', FAILURE: 'danger', DENIED: 'danger'};

const TIME = new Intl.DateTimeFormat('en-GB', {timeZone: 'Africa/Nairobi', day: '2-digit', month: 'short', year: 'numeric', hour: '2-digit', minute: '2-digit', second: '2-digit', hour12: false});
function eatTime(iso: string): string { const d = new Date(iso); return Number.isNaN(d.getTime()) ? '—' : `${TIME.format(d)} EAT`; }

export function ActivityLogPage(){
  const [area,setArea]=useState<ActivityArea>('all');
  const [search,setSearch]=useState('');const [query,setQuery]=useState('');
  const [onlyMine,setOnlyMine]=useState(false);
  // Pages are tagged with the filter they were loaded for, so a filter change
  // shows "loading" until its own first page arrives (no stale rows).
  type Known={key:string;parts:ActivityPart[]};
  const [known,setKnown]=useState<Known|null>(null);
  const [at,setAt]=useState({key:'',page:0});
  const [moving,setMoving]=useState(false);
  const [error,setError]=useState('');const [updatedAt,setUpdatedAt]=useState<Date|null>(null);
  const filterKey=`${area}|${query}|${onlyMine}`;
  const parts=known?.key===filterKey?known.parts:[];
  const page=at.key===filterKey&&at.page<parts.length?at.page:0;
  // What is on the screen now, for answers that arrive later.
  const now=useRef<{key:string;parts:ActivityPart[]}>({key:filterKey,parts:[]});
  useEffect(()=>{now.current={key:filterKey,parts:known?.key===filterKey?known.parts:[]};},[filterKey,known]);

  /** Reads page `n`. False when it does not fit any more: page 1 got new events meanwhile. */
  async function read(n:number):Promise<boolean>{
    const before=n?now.current.parts[n-1].next:null;
    const answer=await getActivity({area,search:query,mine:onlyMine,before});
    if(now.current.key!==filterKey)return true;
    const next=placePart(now.current.parts,n,{before,items:answer.items,next:answer.next_before});
    if(!next)return false;
    now.current={key:filterKey,parts:next};setKnown({key:filterKey,parts:next});setError('');setUpdatedAt(new Date());
    return true;
  }
  async function show(wanted:number){
    let n=wanted;
    if(!parts[n]){
      setMoving(true);
      // New events can shorten the pages that are known: then the last of them.
      try{do n=Math.min(wanted,now.current.parts.length);while(!await read(n));}
      catch{setError(tr('ui.olderActivityCouldNotBeLoaded'));return;}
      finally{setMoving(false);}
    }
    setAt({key:filterKey,page:n});
  }

  // Debounce typing; ignore characters the server would reject.
  const searchValid=SEARCH_PATTERN.test(search.trim());
  useEffect(()=>{const t=setTimeout(()=>{if(searchValid)setQuery(search.trim());},350);return()=>clearTimeout(t);},[search,searchValid]);

  // The newest page, refreshed live while it is the one on a visible screen.
  useEffect(()=>{
    if(page)return;
    let active=true;
    async function load(){
      try{await read(0);}catch{if(active)setError(tr('ui.theActivityLogCouldNotBe'));}
    }
    void load();
    const timer=setInterval(()=>{if(document.visibilityState==='visible')void load();},POLL_MS);
    return()=>{active=false;clearInterval(timer);};
  // eslint-disable-next-line react-hooks/exhaustive-deps -- filterKey covers area/query/onlyMine
  },[filterKey,page]);

  const loading=!parts.length;
  const rows=parts[page]?.items??[];
  const first=parts.slice(0,page).reduce((sum,p)=>sum+p.items.length,0)+1;
  const anchor=updatedAt?.getTime()??0;
  const newest=parts[0]?.items??[];
  const lastHour=newest.filter(i=>anchor-new Date(i.at).getTime()<3_600_000).length;
  const adminsActive=new Set(rows.filter(i=>i.actor_email).map(i=>i.actor_email)).size;

  return <div className="afya-stack">
    <PageHead title={tr('ui.activityLog')} subtitle={tr('ui4.whoDidWhatAndWhenAcross')} actions={<RefreshButton disabled={loading} onRefresh={async()=>{setAt({key:filterKey,page:0});await read(0).catch(()=>setError(tr('ui.theActivityLogCouldNotBe')));}}/>}/>
    <div className="afya-stat-grid">
      <StatTile icon={AllIcon} tone="green" value={loading?'—':rows.length} label={tr('ui.eventsShown')}/>
      <StatTile icon={WaitingIcon} tone="amber" value={loading?'—':`${lastHour}${lastHour===newest.length&&parts[0].next?'+':''}`} label={tr('ui.inTheLastHour')}/>
      <StatTile icon={SafetyIcon} tone="blue" value={loading?'—':adminsActive} label={tr('ui.adminsInView')}/>
      <StatTile icon={LiveIcon} tone="green" value={tr('ui4.live')} label={tr('ui.refreshesEvery10S')} note={page?tr('activity.pageStill'):updatedAt?tr('tpl.updatedAt', { time: updatedAt.toLocaleTimeString('en-GB',{timeZone:'Africa/Nairobi',hour12:false}) }):undefined}/>
    </div>

    <Card>
      <Tabs label={tr('ui.activityArea')} items={AREAS} value={area} onChange={setArea}/>
      <div className="afya-filter-bar" style={{marginTop:14,marginBottom:0}}>
        <div style={{flex:'1 1 320px'}}><SearchField value={search} onChange={setSearch} label={tr('ui.searchActions')} placeholder={tr('ui.searchActionsEGPublishVerify')} maxLength={80}/></div>
        <label style={{display:'inline-flex',alignItems:'center',gap:8,fontSize:13.5,fontWeight:600}}>
          <input type="checkbox" checked={onlyMine} onChange={e=>setOnlyMine(e.target.checked)}/> {tr('ui4.onlyMyActions')}
        </label>
      </div>
      {!searchValid&&<p className="afya-stat-note" style={{margin:'8px 0 0'}}>{tr('ui.searchUsesLettersDigitsSpacesAnd')}</p>}
    </Card>

    {error&&<div className="afya-login-error" role="alert">{error}</div>}

    <Card title={tr('ui.events')} subtitle={tr('ui4.newestFirstTimesAreEastAfrica')} padded={false}>
      <div className="afya-table-wrap"><table className="admin-table" aria-busy={moving}>
        <thead><tr><th>{tr('ui.time')}</th><th>{tr('ui.who')}</th><th>{tr('ui.action')}</th><th>{tr('activity.where')}</th><th>{tr('ui.record')}</th><th>{tr('ui.result')}</th></tr></thead>
        <tbody>{rows.map(i=><tr key={i.id}>
          <td style={{whiteSpace:'nowrap',fontVariantNumeric:'tabular-nums'}}>{eatTime(i.at)}</td>
          <td><div style={{display:'flex',alignItems:'center',gap:8,flexWrap:'wrap'}}>
            <span style={{fontWeight:650}}>{i.actor_email??ROLE_LABEL[i.actor_role]??humanize(i.actor_role)}</span>
            {i.is_you&&<Chip tone="info">{tr('ui.you')}</Chip>}
            {i.actor_email&&<Chip tone="outlined">{tr('ui.admin')}</Chip>}
          </div></td>
          <td>{ACTION_LABEL[i.action]??humanize(i.action)}{i.file&&<div className="afya-stat-note">{savedFileText(i.file)}</div>}</td>
          <td>{pageOf(i)}</td>
          <td><div>{RESOURCE_LABEL[i.resource_type]??humanize(i.resource_type)}</div>{i.resource_id&&<div className="afya-stat-note afya-mono" title={i.resource_id}>{i.resource_id.slice(0,8)}</div>}</td>
          <td><Chip tone={RESULT_TONE[i.result]??'neutral'}>{humanize(i.result)}</Chip></td>
        </tr>)}</tbody>
      </table>
      {!loading&&!rows.length&&<EmptyState title={tr('ui.noActivityMatches')}>{tr('ui.tryAnotherAreaOrSearch')}</EmptyState>}
      {loading&&<EmptyState title={tr('ui.loadingActivity')}/>}
      </div>
      {rows.length>0&&<div className="afya-pages-foot"><Pages text={tr('mix.showingSome',{from:first,to:first+rows.length-1})} current={page+1} pages={parts.length+(parts.at(-1)?.next?1:0)} busy={moving} onPage={n=>void show(n-1)}/></div>}
    </Card>
  </div>;
}
