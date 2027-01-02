// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

'use client';
import {useState} from 'react';
import {AllIcon, DoneIcon, UrgentIcon, WarningIcon} from '@/components/ui/smartIcons';
import {Check,Download,Eye,RefreshCw} from 'lucide-react';
import type {AppErrorLogItem} from '../../data/adminStore';
import {incidentCounts, type IncidentSummary} from '../../lib/incidentSummary';
import {BackupStatusCard} from './BackupStatusCard';
import {Card,Chip,EmptyState,PageHead,Pagination,SearchField,StatTile,Tabs,type ChipTone} from '../ui/afya';
import {tr} from '@/lib/i18n';

/**
 * Operations & Safety → App Errors & Incidents (Operations board, panel 3).
 * Real `system_error_logs` rows only. Outages, maintenance windows, manual
 * "Log Incident" and assignment have no backend and are not shown (product
 * owner, 2026-11-14). Filtering state lives in the page, as before.
 * Tiles, tab and chip counts come from the backend's whole-table summary
 * (lib/incidentSummary.ts), not from the page of rows loaded; IGNORED rows
 * never count as open or resolved.
 */
const PAGE=20;
const SUBSYSTEM_KEYS:[string,Parameters<typeof tr>[0]][]=[
  ['AGORA_RTC','extra.subAgora'],['DATABASE','extra.subDatabase'],['PATIENT_FLUTTER','extra.subPatientApp'],['DOCTOR_FLUTTER','extra.subDoctorApp'],['DOCTOR_WEB','extra.subDoctorWeb'],['ADMIN_WEB','extra.subAdminWeb'],
  ['INTERNAL','extra.subInternal'],['DEPENDENCY','extra.subDependency'],['CLINICAL_RX_ENGINE','ui.prescriptions'],['SYNC_OFFLINE_CACHE','extra.subSync'],['PROFESSIONAL_KYC_HUB','extra.subRegistration'],['AUTH_OTP_GATEWAY','extra.subAuth'],
  ['SECURITY','extra.subSecurity'],['REDIS','extra.subRateLimiter'],['HTTP','extra.subServerResponses'],['CLIENT_REQUEST','extra.subRefused'],['SERVER_LOG','extra.subServerLog'],['SERVER_LOG_WARNING','extra.subServerLogWarnings'],
];
/** Module names in the current language (bug audit AW-22). */
export const subsystems=():[string,string][]=>SUBSYSTEM_KEYS.map(([code,key])=>[code,tr(key)]);
const SEVERITY:Record<AppErrorLogItem['severity'],ChipTone>={CRITICAL:'danger',ERROR:'warn',WARNING:'info',INFO:'neutral'};
const STATUS:Record<AppErrorLogItem['status'],{tone:ChipTone;label:string}>={UNRESOLVED:{tone:'danger',get label(){return tr('extra.statusUnresolved')}},INVESTIGATING:{tone:'info',get label(){return tr('extra.statusInvestigating')}},RESOLVED:{tone:'success',get label(){return tr('ui.resolved')}},IGNORED:{tone:'neutral',get label(){return tr('extra.statusIgnored')}}};
const SEVERITY_KEY:Record<AppErrorLogItem['severity'],Parameters<typeof tr>[0]>={CRITICAL:'extra.sevCritical',ERROR:'extra.sevError',WARNING:'extra.sevWarning',INFO:'extra.sevInfo'};
const sentence=(s:string)=>s in SEVERITY_KEY?tr(SEVERITY_KEY[s as AppErrorLogItem['severity']]):s.charAt(0)+s.slice(1).toLowerCase();

export function IncidentsPage(props:{
  logs:AppErrorLogItem[];filtered:AppErrorLogItem[];summary:IncidentSummary|null;
  search:string;setSearch:(v:string)=>void;severity:string;setSeverity:(v:string)=>void;subsystem:string;setSubsystem:(v:string)=>void;status:string;setStatus:(v:string)=>void;
  busyId:string|null;onInspect:(id:string)=>void;onResolve:(id:string)=>void;onExport:()=>void;onRefresh:()=>void;
}){
  const {logs,filtered}=props;const [offset,setOffset]=useState(0);
  // The last row of a page can leave the list while that page is open.
  const start=offset<filtered.length?offset:0;
  const counts=incidentCounts(props.summary,logs);
  const resetTo=(f:()=>void)=>{f();setOffset(0);};
  const statusCount=(s:string)=>counts.byStatus[s as keyof typeof counts.byStatus]??0;

  return <div className="afya-stack">
    <PageHead title={tr('nav.logs')} subtitle={tr('extra.incidentsSubtitle')}
      actions={<>

        <button type="button" className="afya-btn-secondary" onClick={props.onExport}><Download size={16} aria-hidden/>{tr('extra.exportJson')}</button>
        <button type="button" className="afya-btn-primary" onClick={props.onRefresh}><RefreshCw size={16} aria-hidden/>{tr('common.refresh')}</button>
      </>}/>
    <BackupStatusCard/>
    <div className="afya-stat-grid">
      <StatTile icon={WarningIcon} tone="red" value={counts.unresolved} label={tr('extra.openIncidents')}/>
      <StatTile icon={UrgentIcon} tone="amber" value={counts.actionable} label={tr('extra.criticalOrErrorOpen')}/>
      <StatTile icon={AllIcon} tone="blue" value={counts.total} label={tr('extra.totalLogged')}/>
      <StatTile icon={DoneIcon} tone="green" value={counts.resolvedPercent===null?'—':`${counts.resolvedPercent}%`} label={tr('ui.resolved')} note={counts.resolvable?tr('extra.resolvedOf',{resolved:counts.resolved,total:counts.resolvable}):undefined}/>
    </div>
    <Card>
      <Tabs label={tr('extra.incidentStatus')} value={props.status} onChange={v=>resetTo(()=>props.setStatus(v))} items={['ALL','UNRESOLVED','INVESTIGATING','RESOLVED'].map(s=>({id:s,label:s==='ALL'?tr('extra.allIncidents'):STATUS[s as AppErrorLogItem['status']].label,count:statusCount(s)}))}/>
      <div className="afya-filter-bar">
        <SearchField label={tr('extra.searchIncidents')} placeholder={tr('extra.searchIncidentsPlaceholder')} maxLength={150} value={props.search} onChange={v=>resetTo(()=>props.setSearch(v))}/>
        <select className="afya-select" aria-label={tr('extra.module')} value={props.subsystem} onChange={e=>resetTo(()=>props.setSubsystem(e.target.value))}><option value="ALL">{tr('extra.allModules')}</option>{subsystems().map(([v,l])=><option key={v} value={v}>{l}</option>)}</select>
      </div>
      <div className="afya-chip-filters" role="group" aria-label={tr('extra.severity')}>
        {['ALL','CRITICAL','ERROR','WARNING','INFO'].map(s=>{const n=counts.bySeverity[s as keyof typeof counts.bySeverity];return <button key={s} type="button" aria-pressed={props.severity===s} className={`afya-chip-filter ${props.severity===s?'on':''}`} onClick={()=>resetTo(()=>props.setSeverity(s))}>
          {s!=='ALL'&&<span className={`afya-dot ${SEVERITY[s as AppErrorLogItem['severity']]}`} aria-hidden/>}{s==='ALL'?tr('common.all'):sentence(s)} {n}</button>;})}
      </div>
      {/* The counts cover every incident; the list holds the newest page the
          server sent (bug audit AW-6). Say so instead of looking complete. */}
      {counts.total>logs.length&&<p className="afya-stat-note" role="note" style={{margin:'0 0 10px'}}>{tr('extra.showingNewest',{shown:logs.length,total:counts.total})}</p>}
      <div className="afya-table-wrap">
        <table className="admin-table">
          <thead><tr><th>{tr('extra.colTraceId')}</th><th>{tr('extra.colIncident')}</th><th>{tr('extra.module')}</th><th>{tr('extra.colUser')}</th><th>{tr('extra.severity')}</th><th>{tr('ui.status')}</th><th>{tr('ui.updated')}</th><th style={{textAlign:'right'}}>{tr('ui.actions')}</th></tr></thead>
          <tbody>{filtered.slice(start,start+PAGE).map(log=><tr key={log.id} className="admin-clickable-row" onClick={()=>props.onInspect(log.id)}>
            <td><span className="afya-mono">{log.traceId}</span></td>
            <td style={{maxWidth:360}}><div style={{fontWeight:700}}>{log.errorMessage}</div><div className="afya-stat-note"><span className="afya-mono">{log.errorCode}</span>{log.occurrenceCount>1?` · ${tr('extra.occurrences',{count:log.occurrenceCount})}`:''}</div></td>
            <td><Chip tone="topic">{subsystems().find(([v])=>v===log.subsystem)?.[1]??log.subsystem}</Chip></td>
            <td><div style={{fontWeight:650}}>{log.user.name}</div><div className="afya-stat-note">{log.user.role}</div></td>
            <td><Chip tone={SEVERITY[log.severity]}>{sentence(log.severity)}</Chip></td>
            <td><Chip tone={STATUS[log.status].tone}>{STATUS[log.status].label}</Chip></td>
            <td style={{whiteSpace:'nowrap'}}>{log.timeFormatted}<div className="afya-stat-note">{log.relativeTime}</div></td>
            <td style={{textAlign:'right',whiteSpace:'nowrap'}}>
              <button type="button" className="afya-icon-btn" aria-label={tr('extra.inspectTrace',{trace:log.traceId})} onClick={e=>{e.stopPropagation();props.onInspect(log.id);}}><Eye size={17}/></button>
              {log.status!=='RESOLVED'&&log.status!=='IGNORED'&&<button type="button" className="afya-icon-btn" aria-label={tr('extra.markTraceResolved',{trace:log.traceId})} title={tr('extra.markAsResolved')} disabled={props.busyId===log.id} onClick={e=>{e.stopPropagation();props.onResolve(log.id);}}><Check size={17} color="var(--afya-success-fg)"/></button>}
            </td>
          </tr>)}</tbody>
        </table>
        {!filtered.length&&<EmptyState title={logs.length?tr('extra.noIncidentsMatch'):tr('extra.noIncidentsLogged')}>{logs.length?tr('extra.tryAnotherFilter'):tr('extra.incidentsAppearHere')}</EmptyState>}
      </div>
      <Pagination offset={start} pageSize={PAGE} total={filtered.length} onChange={setOffset}/>
    </Card>
  </div>;
}
