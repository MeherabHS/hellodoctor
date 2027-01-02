// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

'use client';
import {AllIcon, DoneIcon, UrgentIcon, WarningIcon} from '@/components/ui/smartIcons';
import {Check,Download,Eye} from 'lucide-react';
import type {AppErrorLogItem} from '../../data/adminStore';
import {getIncidentPage} from '../../lib/incidentPage';
import {incidentCounts, type IncidentSummary} from '../../lib/incidentSummary';
import {DIRECTORY_PAGE, useDirectory} from '../../lib/useDirectory';
import {BackupStatusCard} from './BackupStatusCard';
import {Card,Chip,EmptyState,Notice,PageHead,Pagination,RefreshButton,SearchField,StatTile,Tabs,type ChipTone} from '../ui/afya';
import {tr} from '@/lib/i18n';

/**
 * Operations & Safety → App Errors & Incidents (Operations board, panel 3).
 * Real `system_error_logs` rows only. Outages, maintenance windows, manual
 * "Log Incident" and assignment have no backend and are not shown (product
 * owner, 2026-11-14). The server searches, filters and cuts the page, so every
 * incident can be reached and the browser holds 20 (2027-01-02).
 * Tiles, tab and chip counts come from the backend's whole-table summary
 * (lib/incidentSummary.ts); IGNORED rows never count as open or resolved.
 */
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
  summary:IncidentSummary|null;/** Another one reads the page again. */round:number;
  search:string;setSearch:(v:string)=>void;severity:string;setSeverity:(v:string)=>void;subsystem:string;setSubsystem:(v:string)=>void;status:string;setStatus:(v:string)=>void;
  busyId:string|null;onInspect:(log:AppErrorLogItem)=>void;onResolve:(id:string)=>void;onExport:()=>void;onRefresh:()=>Promise<unknown>;
}){
  const {search,severity,subsystem,status}=props;
  const list=useDirectory(getIncidentPage,{search,severity,subsystem,status},props.round);
  const counts=incidentCounts(props.summary,[]);
  const statusCount=(s:string)=>counts.byStatus[s as keyof typeof counts.byStatus]??0;

  return <div className="afya-stack">
    <PageHead title={tr('nav.logs')} subtitle={tr('extra.incidentsSubtitle')}
      actions={<>

        <button type="button" className="afya-btn-secondary" onClick={props.onExport}><Download size={16} aria-hidden/>{tr('extra.exportJson')}</button>
        <RefreshButton primary onRefresh={props.onRefresh}/>
      </>}/>
    <BackupStatusCard/>
    <div className="afya-stat-grid">
      <StatTile icon={WarningIcon} tone="red" value={counts.unresolved} label={tr('extra.openIncidents')}/>
      <StatTile icon={UrgentIcon} tone="amber" value={counts.actionable} label={tr('extra.criticalOrErrorOpen')}/>
      <StatTile icon={AllIcon} tone="blue" value={counts.total} label={tr('extra.totalLogged')}/>
      <StatTile icon={DoneIcon} tone="green" value={counts.resolvedPercent===null?'—':`${counts.resolvedPercent}%`} label={tr('ui.resolved')} note={counts.resolvable?tr('extra.resolvedOf',{resolved:counts.resolved,total:counts.resolvable}):undefined}/>
    </div>
    <Card>
      <Tabs label={tr('extra.incidentStatus')} value={props.status} onChange={props.setStatus} items={['ALL','UNRESOLVED','INVESTIGATING','RESOLVED'].map(s=>({id:s,label:s==='ALL'?tr('extra.allIncidents'):STATUS[s as AppErrorLogItem['status']].label,count:statusCount(s)}))}/>
      <div className="afya-filter-bar">
        <SearchField label={tr('extra.searchIncidents')} placeholder={tr('extra.searchIncidentsPlaceholder')} maxLength={150} value={props.search} onChange={props.setSearch}/>
        <select className="afya-select" aria-label={tr('extra.module')} value={props.subsystem} onChange={e=>props.setSubsystem(e.target.value)}><option value="ALL">{tr('extra.allModules')}</option>{subsystems().map(([v,l])=><option key={v} value={v}>{l}</option>)}</select>
      </div>
      <div className="afya-chip-filters" role="group" aria-label={tr('extra.severity')}>
        {['ALL','CRITICAL','ERROR','WARNING','INFO'].map(s=>{const n=counts.bySeverity[s as keyof typeof counts.bySeverity];return <button key={s} type="button" aria-pressed={props.severity===s} className={`afya-chip-filter ${props.severity===s?'on':''}`} onClick={()=>props.setSeverity(s)}>
          {s!=='ALL'&&<span className={`afya-dot ${SEVERITY[s as AppErrorLogItem['severity']]}`} aria-hidden/>}{s==='ALL'?tr('common.all'):sentence(s)} {n}</button>;})}
      </div>
      {list.failed&&<Notice title={tr('extra.refreshFailedTitle')}><button type="button" className="afya-btn-secondary" onClick={list.retry}>{tr('results.tryAgain')}</button></Notice>}
      <div className="afya-table-wrap">
        <table className="admin-table" aria-busy={list.busy}>
          <thead><tr><th>{tr('extra.colTraceId')}</th><th>{tr('extra.colIncident')}</th><th>{tr('extra.module')}</th><th>{tr('extra.colUser')}</th><th>{tr('extra.severity')}</th><th>{tr('ui.status')}</th><th>{tr('ui.updated')}</th><th style={{textAlign:'right'}}>{tr('ui.actions')}</th></tr></thead>
          <tbody>{list.people.map(log=><tr key={log.id} className="admin-clickable-row" onClick={()=>props.onInspect(log)}>
            <td><span className="afya-mono">{log.traceId}</span></td>
            <td style={{maxWidth:360}}><div style={{fontWeight:700}}>{log.errorMessage}</div><div className="afya-stat-note"><span className="afya-mono">{log.errorCode}</span>{log.occurrenceCount>1?` · ${tr('extra.occurrences',{count:log.occurrenceCount})}`:''}</div></td>
            <td><Chip tone="topic">{subsystems().find(([v])=>v===log.subsystem)?.[1]??log.subsystem}</Chip></td>
            <td><div style={{fontWeight:650}}>{log.user.name}</div><div className="afya-stat-note">{log.user.role}</div></td>
            <td><Chip tone={SEVERITY[log.severity]}>{sentence(log.severity)}</Chip></td>
            <td><Chip tone={STATUS[log.status].tone}>{STATUS[log.status].label}</Chip></td>
            <td style={{whiteSpace:'nowrap'}}>{log.timeFormatted}<div className="afya-stat-note">{log.relativeTime}</div></td>
            <td style={{textAlign:'right',whiteSpace:'nowrap'}}>
              <button type="button" className="afya-icon-btn" aria-label={tr('extra.inspectTrace',{trace:log.traceId})} onClick={e=>{e.stopPropagation();props.onInspect(log);}}><Eye size={17}/></button>
              {log.status!=='RESOLVED'&&log.status!=='IGNORED'&&<button type="button" className="afya-icon-btn" aria-label={tr('extra.markTraceResolved',{trace:log.traceId})} title={tr('extra.markAsResolved')} disabled={props.busyId===log.id} onClick={e=>{e.stopPropagation();props.onResolve(log.id);}}><Check size={17} color="var(--afya-success-fg)"/></button>}
            </td>
          </tr>)}</tbody>
        </table>
        {!list.people.length&&!list.failed&&(list.busy?<EmptyState title={tr('ui2.loading')}/>
          :<EmptyState title={counts.total?tr('extra.noIncidentsMatch'):tr('extra.noIncidentsLogged')}>{counts.total?tr('extra.tryAnotherFilter'):tr('extra.incidentsAppearHere')}</EmptyState>)}
      </div>
      <Pagination offset={list.offset} pageSize={DIRECTORY_PAGE} total={list.totals?.matching??0} busy={list.busy} onChange={list.show}/>
    </Card>
  </div>;
}
