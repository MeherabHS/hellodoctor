// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import {tr, type MessageKey} from './i18n/core.ts';
import {fileText} from './directoryFile.ts';
import type {ActivityItem, SavedFile} from './activityQuery.ts';

/** "PDF, last 30 days, Nairobi" or "48 people, names A to F". */
export function savedFileText(file: SavedFile): string {
  if (!file.kind) return fileText(file.rows ?? 0, file.names);
  const period = file.days ? tr('activity.lastDays', {days: file.days})
    : file.period ? tr('results.allTime')
    : file.from && file.to ? tr('directoryPdf.fromTo', {from: file.from, to: file.to}) : '';
  const rows = file.rows == null ? '' : tr('activity.lines', {count: file.rows.toLocaleString('en-KE')});
  return [file.kind === 'XLSX' ? 'Excel' : file.kind, period, period && (file.county ?? tr('results.bothCounties')), rows].filter(Boolean).join(', ');
}

/** Where a file was saved from. */
const FILE_PAGE: Record<string, MessageKey> = {
  PROGRAMME_RESULTS_EXPORTED: 'nav.dashboard',
  REFERRALS_BY_PEER_EXPORTED: 'activity.dashboardPeers',
  INCIDENT_LOG_EXPORTED: 'nav.logs',
  PATIENT_DIRECTORY_EXPORTED: 'nav.patients', PATIENT_RECORD_EXPORTED: 'nav.patients',
  DOCTOR_DIRECTORY_EXPORTED: 'nav.doctors', DOCTOR_RECORD_EXPORTED: 'nav.doctors',
  PEER_DIRECTORY_EXPORTED: 'nav.peerDirectory',
};
/** The page that owns each kind of record. */
const RECORD_PAGE: Record<string, MessageKey> = {
  ADMIN_SIGN_IN: 'activity.signInPage', AUTH_SESSION: 'activity.signInPage', ADMIN_PROFILE: 'profile.title', ADMIN_INVITATION: 'nav.admins',
  PATIENT: 'nav.patients', PATIENT_PROFILE: 'nav.patients', PATIENT_HISTORY: 'nav.patients', ERASURE_JOB: 'nav.dataRequests',
  DATA_RIGHTS_REQUEST: 'nav.dataRequests', PATIENT_DATA_REQUEST: 'nav.dataRequests',
  DOCTOR_PROFILE: 'nav.verification', PEER_NAVIGATOR: 'nav.peers',
  SCHEDULE_SLOT: 'nav.slots', APPOINTMENT: 'nav.slots', PEER_REQUEST: 'nav.slots',
  SYSTEM_ERROR: 'nav.logs', SYSTEM_ERROR_LOG: 'nav.logs', GRIEVANCE_REPORT: 'nav.grievances', CONSULTATION_SESSION: 'nav.grievances',
  PRESCRIPTION: 'nav.compliance', HEALTH_ANSWER: 'nav.compliance',
  ADMIN_ARTICLE: 'nav.blogs', DOCTOR_ARTICLE: 'nav.blogs', ARTICLE_QUIZ: 'nav.quizzes', ARTICLE_CATEGORY: 'nav.topics', HEALTH_FACILITY: 'nav.facilities',
  CAMPAIGN: 'nav.campaigns', NOTIFICATION_CAMPAIGN: 'nav.campaigns',
};
/** The Admin page an Admin's action belongs to; nothing for the apps. */
export function pageOf(item: Pick<ActivityItem, 'action' | 'resource_type' | 'actor_role'>): string {
  const page = item.actor_role === 'ADMIN' ? FILE_PAGE[item.action] ?? RECORD_PAGE[item.resource_type] : undefined;
  return page ? tr(page) : '—';
}
