// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

// useBackendSync.ts — Fetches live data from the Axum backend and converts
// it into the exact same shapes that page.tsx already consumes, so we can
// merge backend records into the stores WITHOUT touching any UI markup.

import { useEffect, useCallback, useRef } from 'react';
import { refreshAfterInFlight, startScheduleSync } from './polling';
import { tr } from './i18n/core';
import type {
  DoctorHistoryItem,
  PatientRecordItem,
  AppErrorLogItem,
  GrievanceItem,
} from '@/data/adminStore';
import {
  getAdminDoctors,
  getDoctorDossier,
  getAdminPatients,
  getPatientDossier,
  getSystemErrors,
  getAdminGrievances,
  getAdminOverview,
  getCommandTelemetry,
  getPendingDoctorVerifications,
  getComplianceAlerts,
  AdminOverview,
  CommandTelemetry,
  PendingDoctorVerification,
  ComplianceAlert,
  IncidentAccount,
  SystemErrorLog,
} from '@/lib/api';
import { backendDocToStoreItem, backendPatientToStoreItem, backendGrievanceToStoreItem } from './adminProjection';
import { parseIncidentSummary, storeStatus, type IncidentSummary } from './incidentSummary';

export { backendDocToStoreItem, backendPatientToStoreItem, backendGrievanceToStoreItem } from './adminProjection';

// Maps the backend's dedicated `system_error_logs` row (genuine crashes and
// exceptions — see `services/backend/src/system_error.rs`) into the shape
// the "App Error & Incident Logs" admin page already renders. Deliberately
// NOT derived from `/admin/logs` (the separate `audit_events` administrator
// action trail) — the two domains are kept apart end to end, per
// `docs/CHECKPOINT.md` §8's explicit "never merge the two domains" rule.
// `subsystem`/`component` are the panel's "codename" fields; `stack_trace`
// (when the backend could capture one via `#[track_caller]`) is the "code
// snippet" field.
/** Who reported a client incident. The backend accepts a report only from the
 *  matching role (client_error_handlers.rs submit_client_error), so the client
 *  names it (bug audit AW-20: every app incident was labelled Doctor). */
export function clientReporterRole(client: string | undefined): string {
  switch (client) {
    case 'DOCTOR_FLUTTER': case 'DOCTOR_WEB': return tr('ui.doctor');
    case 'PATIENT_FLUTTER': return tr('ui.patient');
    case 'ADMIN_WEB': return tr('ui.admin');
    default: return client ? tr('extra.appUser') : 'N/A';
  }
}

/** The app an incident came from, by name (product owner, 2026-12-23). */
export function clientAppName(client: string | undefined): string {
  switch (client) {
    case 'PATIENT_FLUTTER': return tr('extra.appPatient');
    case 'DOCTOR_FLUTTER': return tr('extra.appCare');
    case 'DOCTOR_WEB': return tr('extra.appDoctorWeb');
    case 'ADMIN_WEB': return tr('extra.appAdminWeb');
    default: return client || tr('extra.notCaptured');
  }
}

function accountRole(role: string): string {
  switch (role) {
    case 'PATIENT': return tr('ui.patient');
    case 'DOCTOR': return tr('ui.doctor');
    case 'PEER': return tr('ui.peerNavigator');
    default: return role;
  }
}

export function backendSystemErrorToStoreItem(log: SystemErrorLog, accounts?: Record<string, IncidentAccount>): AppErrorLogItem {
  const account = log.impacted_user_id ? accounts?.[log.impacted_user_id] : undefined;
  const client = log.client_context;
  const appVersion = client?.app_version
    ? `${client.app_version} (build ${client.build_number})`
    : client?.build_number ? tr('extra.buildOnly', { build: client.build_number }) : tr('extra.notCaptured');
  return {
    id: log.id,
    traceId: log.trace_id,
    timestamp: log.logged_at,
    timeFormatted: new Date(log.logged_at).toLocaleTimeString(),
    relativeTime: log.occurrence_count > 1 ? `${log.occurrence_count}x, last ${new Date(log.last_seen_at).toLocaleString()}` : tr('extra.live'),
    user: {
      id: log.impacted_user_id || 'USR-SYS',
      name: account?.name || (log.impacted_user_id ? tr('extra.userShort', { id: log.impacted_user_id.slice(0, 8) }) : tr('extra.systemUnauthenticated')),
      ageGender: 'N/A',
      role: account ? accountRole(account.role) : clientReporterRole(log.client_context?.client),
      phone: tr('ui2.notProvided'),
      avatar: log.impacted_user_id ? 'U' : 'SYS',
      avatarBg: log.impacted_user_id ? '#2563EB' : '#059669',
      device: client ? [clientAppName(client.client), client.platform].filter(Boolean).join(' / ') : 'Core Backend Cluster',
      appVersion,
      network: tr('extra.notCaptured'),
      ip: tr('extra.notCaptured'),
    },
    severity: log.severity,
    subsystem: log.subsystem,
    component: log.component,
    actionAttempted: log.action_attempted,
    failedPart: client?.screen ? `${client.screen} / ${client.operation}` : log.endpoint || log.subsystem,
    errorCode: log.error_code || log.status,
    errorMessage: log.error_message + (log.client_context?.source === 'deferred_startup_report' ? ' Deferred startup report; associated doctor is the uploader.' : '') + (typeof log.client_context?.startup_reference === 'string' ? ` Startup reference: ${log.client_context.startup_reference}` : ''),
    stackTrace: log.stack_trace || '(no source-code location was captured for this incident)',
    status: storeStatus(log.status),
    resolvedAt: log.resolved_at,
    resolutionNote: log.resolution_note,
    occurrenceCount: log.occurrence_count,
    httpStatus: log.http_status,
    endpoint: log.endpoint,
    fingerprint: log.fingerprint,
  };
}

export interface ModalitySplit {
  videoCount: number;
  chatCount: number;
}

// ─── Main Hook ──────────────────────────────────────────────────────────────

/** The lists whose pages say so when they could not be loaded. */
export type SyncedList = 'doctors' | 'patients' | 'grievances' | 'verification';
export type LoadState = 'loading' | 'ready' | 'failed';

interface BackendSyncCallbacks {
  onDoctorsUpdate: (merge: Record<string, DoctorHistoryItem>) => void;
  onPatientsUpdate: (merge: Record<string, PatientRecordItem>) => void;
  /** Rows for the page, and the whole-table counts (null from a backend without them). */
  onLogsUpdate: (logs: AppErrorLogItem[], summary: IncidentSummary | null) => void;
  onGrievancesUpdate: (grvs: GrievanceItem[]) => void;
  onOverviewUpdate: (overview: AdminOverview) => void;
  onCommandTelemetryUpdate: (telemetry: CommandTelemetry) => void;
  onVerificationQueueUpdate: (doctors: PendingDoctorVerification[]) => void;
  onModalitySplitUpdate: (split: ModalitySplit) => void;
  onComplianceAlertsUpdate: (alerts: ComplianceAlert[]) => void;
  onListState: (list: SyncedList, failed: boolean) => void;
  /** The full record of the opened doctor or patient. */
  onRecordState: (record: 'doctor' | 'patient', state: LoadState) => void;
}

export function useBackendSync(callbacks:BackendSyncCallbacks,activePage='doctors',selectedDoctor:string|null=null,selectedPatient:string|null=null,recordAttempt=0) {
 const cbRef=useRef(callbacks);
 useEffect(()=>{cbRef.current=callbacks;},[callbacks]);
 const epoch=useRef(0),pending=useRef<Promise<boolean>|null>(null),roundFailed=useRef(false);
 const rawDoctors=useRef<Record<string,any>>({}),rawPatients=useRef<Record<string,any>>({});
 const doctors=useRef<Record<string,DoctorHistoryItem>>({}),patients=useRef<Record<string,PatientRecordItem>>({});
 // Resolves true only when every part of the round loaded (bug audit AW-10:
 // callers could not tell a failed refresh from a good one).
 const fetchPage=useCallback(():Promise<boolean>=>{
  if(document.visibilityState!=='visible'||!navigator.onLine)return Promise.resolve(false);
  if(pending.current)return pending.current;
  const version=epoch.current;
  roundFailed.current=false;
  let failed=false;
  const apply=(job:()=>Promise<void>)=>job().catch(()=>{ failed=true; roundFailed.current=true; /* Keep the last successful snapshot; protected actions still reauthorize. */ });
  const current=()=>version===epoch.current;
  const jobs:Array<()=>Promise<void>>=[];
  const list=(name:SyncedList,job:()=>Promise<void>)=>jobs.push(async()=>{
   try{await job();if(current())cbRef.current.onListState(name,false);}
   catch(e){if(current())cbRef.current.onListState(name,true);throw e;}
  });
  if(['doctors','command'].includes(activePage))jobs.push(async()=>{
   const overview=await getAdminOverview();if(!current())return;
   cbRef.current.onOverviewUpdate(overview);
   if(overview.modality_split)cbRef.current.onModalitySplitUpdate({videoCount:overview.modality_split.videoCount,chatCount:overview.modality_split.chatCount});
  });
  if(activePage==='doctors')list('doctors',async()=>{
   const rows=await getAdminDoctors();if(!current())return;
   rawDoctors.current=Object.fromEntries(rows.map(row=>[row.id,row]));
   doctors.current=Object.fromEntries(rows.map((row,index)=>{const mapped=backendDocToStoreItem(rawDoctors.current[row.id],index);const previous=doctors.current[row.id];return [row.id,{...mapped,encounters:previous?.encounters??mapped.encounters,dateOfBirth:previous?.dateOfBirth}];}));
   cbRef.current.onDoctorsUpdate(doctors.current);
  });
  if(activePage==='patients')list('patients',async()=>{
   const rows=await getAdminPatients();if(!current())return;
   rawPatients.current=Object.fromEntries(rows.map(row=>[row.id,row]));
   patients.current=Object.fromEntries(rows.map((row,index)=>{const mapped=backendPatientToStoreItem(row,index);const previous=patients.current[row.id];return [row.id,{...mapped,encounters:previous?.encounters??mapped.encounters,visits:previous?.visits?.length?previous.visits:mapped.visits,vaultRecords:previous?.vaultRecords??mapped.vaultRecords,accountActive:previous?.accountActive,openBookings:previous?.openBookings}];}));
   cbRef.current.onPatientsUpdate(patients.current);
  });
  // Unconditional, not gated by activePage: the sidebar's unresolved-error
  // badge (adminLogsNavBadge) is always rendered regardless of which page is
  // open, but was only ever populated while actively viewing the Logs or
  // Command page — on every other page it silently showed a false "All
  // Clear" default rather than the real count. This keeps that badge (and
  // any other consumer of the logs feed) accurate everywhere, matching the
  // backend's own system_error_logs state rather than whatever page the
  // admin last happened to visit.
  jobs.push(async()=>{const feed=await getSystemErrors();if(current())cbRef.current.onLogsUpdate(feed.items.map((log) => backendSystemErrorToStoreItem(log, feed.impacted_accounts)),parseIncidentSummary(feed.summary));});
  // Unconditional, same reasoning: the sidebar's grievance and Operations
  // badges are on every page (bug audit AW-8: they stayed empty until the
  // Grievances page was opened).
  list('grievances',async()=>{const rows=await getAdminGrievances();if(current())cbRef.current.onGrievancesUpdate(rows.map(backendGrievanceToStoreItem));});
  if(activePage==='command')jobs.push(async()=>{const result=await getCommandTelemetry();if(current())cbRef.current.onCommandTelemetryUpdate(result);});
  // Unconditional, same reasoning as the system-errors job above: the
  // sidebar nav badge and the header notification bell both need the real
  // pending-verification count on every page, not only while the admin has
  // the Verification tab itself open.
  list('verification',async()=>{const result=await getPendingDoctorVerifications();if(current())cbRef.current.onVerificationQueueUpdate(result);});
  if(activePage==='compliance')jobs.push(async()=>{const result=await getComplianceAlerts();if(current())cbRef.current.onComplianceAlertsUpdate(result);});
  const work=Promise.all(jobs.map(apply)).then(()=>!failed).finally(()=>{if(pending.current===work)pending.current=null;});
  pending.current=work;return work;
 },[activePage]);
 useEffect(()=>{
  const activeEpoch=epoch;
  epoch.current++;pending.current=null;
  const stop=startScheduleSync(()=>fetchPage().then(()=>{}),{
   window,document,online:()=>navigator.onLine,
   every:(callback,ms)=>window.setTimeout(callback,ms),cancel:timer=>window.clearTimeout(timer as number),
  },30000,{hasError:()=>roundFailed.current,initial:true});
  return()=>{activeEpoch.current++;stop();};
 },[fetchPage]);
 useEffect(()=>{
  if(!selectedDoctor)return;let active=true;cbRef.current.onRecordState('doctor','loading');
  getDoctorDossier(selectedDoctor).then(dossier=>{if(!active)return;const mapped=backendDocToStoreItem({...rawDoctors.current[selectedDoctor],...dossier,date_of_birth:dossier.date_of_birth??null},0);doctors.current={...doctors.current,[selectedDoctor]:mapped};cbRef.current.onDoctorsUpdate(doctors.current);cbRef.current.onRecordState('doctor','ready');}).catch(()=>{if(active)cbRef.current.onRecordState('doctor','failed');});
  return()=>{
   active=false;
   // The date of birth is kept only while the record is open (it may since have been erased).
   const closed=doctors.current[selectedDoctor];
   if(closed?.dateOfBirth===undefined)return;
   doctors.current={...doctors.current,[selectedDoctor]:{...closed,dateOfBirth:undefined}};cbRef.current.onDoctorsUpdate(doctors.current);
  };
 },[selectedDoctor,recordAttempt]);
 useEffect(()=>{
  if(!selectedPatient)return;let active=true;cbRef.current.onRecordState('patient','loading');
  getPatientDossier(selectedPatient).then(dossier=>{if(!active)return;const mapped=backendPatientToStoreItem({...rawPatients.current[selectedPatient],...(dossier.patient||{}),encounters:dossier.encounters||[],vault_records:dossier.vault_records||[],account_active:dossier.account_active,open_bookings_count:dossier.open_bookings_count},0);patients.current={...patients.current,[selectedPatient]:mapped};cbRef.current.onPatientsUpdate(patients.current);cbRef.current.onRecordState('patient','ready');}).catch(()=>{if(active)cbRef.current.onRecordState('patient','failed');});
  return()=>{active=false;};
 },[selectedPatient,recordAttempt]);
 // Actions and the Refresh buttons use this: never a round that started earlier.
 return useCallback(()=>refreshAfterInFlight(pending.current,fetchPage),[fetchPage]);
}
