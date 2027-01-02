// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

// Incident counts for the App Errors & Incidents page, its tiles, tabs and
// filter chips, and the sidebar badges.
//
// The backend returns whole-table counts (`summary` on GET
// /admin/system-errors, services/backend/src/repository/system_error_repo.rs
// `summary`). The page loads at most one page of rows, so totals are never
// derived from those rows when the summary is available. The fallback below
// applies the same rules to the loaded rows only while an older backend
// without `summary` is still deployed.
//
// Rules, identical on both sides:
// - IGNORED rows count only towards `total` and `ignored`; never towards
//   open, actionable, critical or resolved figures, or the badges.
// - "Unresolved" is OPEN or ACKNOWLEDGED (shown as Unresolved/Investigating).
// - "Actionable" is unresolved at ERROR or CRITICAL: the severities that
//   alert every Admin. Badges show only this.
import type { AppErrorLogItem } from '../data/adminStore';

export interface IncidentSummary {
  total: number;
  open: number;
  acknowledged: number;
  resolved: number;
  ignored: number;
  unresolved: number;
  actionable_unresolved: number;
  critical_unresolved: number;
  severity_critical: number;
  severity_error: number;
  severity_warning: number;
  severity_info: number;
}

export interface IncidentCounts {
  /** Unresolved (OPEN or ACKNOWLEDGED), every severity. */
  unresolved: number;
  /** Unresolved at ERROR or CRITICAL: what the badges show. */
  actionable: number;
  total: number;
  resolved: number;
  /** Resolved share of the rows that can be resolved (IGNORED excluded); null when there are none. */
  resolvedPercent: number | null;
  /** Rows the resolved share is measured against (total minus ignored). */
  resolvable: number;
  byStatus: Record<'ALL' | AppErrorLogItem['status'], number>;
  bySeverity: Record<'ALL' | AppErrorLogItem['severity'], number>;
}

const SEVERE = new Set<AppErrorLogItem['severity']>(['ERROR', 'CRITICAL']);

/** Backend lifecycle status to the page's. IGNORED stays IGNORED (it used to be shown, and counted, as RESOLVED). */
export function storeStatus(status: 'OPEN' | 'ACKNOWLEDGED' | 'RESOLVED' | 'IGNORED'): AppErrorLogItem['status'] {
  switch (status) {
    case 'OPEN': return 'UNRESOLVED';
    case 'ACKNOWLEDGED': return 'INVESTIGATING';
    case 'RESOLVED': return 'RESOLVED';
    case 'IGNORED': return 'IGNORED';
  }
}

/** Same rules as the backend summary, over loaded rows (fallback only). */
export function summarizeLogs(logs: AppErrorLogItem[]): IncidentSummary {
  const count = (keep: (l: AppErrorLogItem) => boolean) => logs.filter(keep).length;
  const unresolved = (l: AppErrorLogItem) => l.status === 'UNRESOLVED' || l.status === 'INVESTIGATING';
  return {
    total: logs.length,
    open: count(l => l.status === 'UNRESOLVED'),
    acknowledged: count(l => l.status === 'INVESTIGATING'),
    resolved: count(l => l.status === 'RESOLVED'),
    ignored: count(l => l.status === 'IGNORED'),
    unresolved: count(unresolved),
    actionable_unresolved: count(l => unresolved(l) && SEVERE.has(l.severity)),
    critical_unresolved: count(l => unresolved(l) && l.severity === 'CRITICAL'),
    severity_critical: count(l => l.severity === 'CRITICAL'),
    severity_error: count(l => l.severity === 'ERROR'),
    severity_warning: count(l => l.severity === 'WARNING'),
    severity_info: count(l => l.severity === 'INFO'),
  };
}

/** Accepts the backend summary only when every field is a finite number. */
export function parseIncidentSummary(value: unknown): IncidentSummary | null {
  if (!value || typeof value !== 'object') return null;
  const fields: (keyof IncidentSummary)[] = [
    'total', 'open', 'acknowledged', 'resolved', 'ignored', 'unresolved', 'actionable_unresolved',
    'critical_unresolved', 'severity_critical', 'severity_error', 'severity_warning', 'severity_info',
  ];
  const record = value as Record<string, unknown>;
  if (!fields.every(f => typeof record[f] === 'number' && Number.isFinite(record[f]))) return null;
  return Object.fromEntries(fields.map(f => [f, record[f] as number])) as unknown as IncidentSummary;
}

export function incidentCounts(summary: IncidentSummary | null, logs: AppErrorLogItem[]): IncidentCounts {
  const s = summary ?? summarizeLogs(logs);
  const resolvable = s.total - s.ignored;
  return {
    unresolved: s.unresolved,
    actionable: s.actionable_unresolved,
    total: s.total,
    resolved: s.resolved,
    resolvable,
    resolvedPercent: resolvable > 0 ? Math.round((s.resolved / resolvable) * 100) : null,
    byStatus: { ALL: s.total, UNRESOLVED: s.open, INVESTIGATING: s.acknowledged, RESOLVED: s.resolved, IGNORED: s.ignored },
    bySeverity: { ALL: s.total, CRITICAL: s.severity_critical, ERROR: s.severity_error, WARNING: s.severity_warning, INFO: s.severity_info },
  };
}

/** The incidents as a file: of the person only the role, the app and a record number, no name. */
export function incidentFile(logs: AppErrorLogItem[]): string {
  return JSON.stringify(logs.map(({ user, ...log }) => ({ ...log, user: { id: user.id, role: user.role, device: user.device, appVersion: user.appVersion } })), null, 2);
}
