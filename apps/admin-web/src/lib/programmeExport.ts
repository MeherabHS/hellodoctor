// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import type { AdminOverview, CommandTelemetry, PeerReferrals, ProgrammeMonth, ProgrammeResults, ReferralSums, ResultCounts } from './api';
import { buildXlsx, toCsv, type Cell, type Sheet } from './xlsx';

/**
 * The programme's results as a file (product owner, 2026-12-04 and
 * 2027-01-02): the same counts as on the screen, every month, and how each
 * number is counted. No patient appears anywhere; Peer Navigators (staff) are
 * named. The files are in English in both languages.
 */
export type FileKind = 'xlsx' | 'csv' | 'json';
export interface Report { label: string; results: ProgrammeResults; months: ProgrammeMonth[]; peers: PeerReferrals[]; rightNow?: Cell[][] }

/** The day in Kenya (UTC+3 all year) of a moment the server sent in UTC. */
export const kenyaDay = (at: string | Date): string => new Date(new Date(at).getTime() + 3 * 3600_000).toISOString().slice(0, 10);

/** Below this a percentage says nothing: 1 of 1 would be 100 %. The server does the same. */
const ENOUGH = 10;
export const success = (sums: Pick<ReferralSums, 'held' | 'referrals'>): number | null =>
  sums.referrals < ENOUGH ? null : Math.round((100 * sums.held) / sums.referrals);
/** "75%", or "—" when there is too little to divide (never a misleading 0 %). */
export const percent = (value: number | null | undefined): string => (value == null ? '—' : `${value}%`);

/** Every number with what it means: docs/admin-ui/PROGRAMME_INDICATORS.md. */
const INDICATORS: [string, (r: ResultCounts) => Cell, string][] = [
  ['People reached', r => r.reached, 'Different patients with at least one visit held in the period, by a doctor or a Peer Navigator. Each person once.'],
  ['People reached by a doctor', r => r.by_doctor, 'Of these, with a doctor\'s visit.'],
  ['People reached by a Peer Navigator', r => r.by_peer, 'Of these, with a Peer Navigator\'s visit.'],
  ['People reached by both', r => r.by_both, 'Of these, with both. Doctor + Peer Navigator - both = people reached.'],
  ['New patients', r => r.new_patients, 'Patient accounts made in the period.'],
  ['Visits held', r => r.held, 'Planned for the period and completed, or joined by both sides.'],
  ['Visits missed', r => r.missed, 'Planned for the period and over, but not held, cancelled or declined.'],
  ['Attendance %', r => r.attendance, 'Held / (held + missed). Cancelled visits are left out. Empty below 10.'],
  ['Referrals', r => r.referrals, 'Doctors suggested to a patient by a Peer Navigator in the period.'],
  ['Referrals with a visit held', r => r.referrals_held, 'The patient had a visit with that doctor, booked within 30 days of the referral.'],
  ['Referrals with a visit booked', r => r.referrals_open, 'The visit is booked and still to come.'],
  ['Referrals without a visit yet', r => r.referrals_not, 'All the others.'],
  ['Of these, made less than 30 days ago', r => r.referrals_has_time, 'The patient still has time to book.'],
  ['Referral success %', r => r.referral_rate, 'Referrals with a visit held / referrals. Empty below 10.'],
  ['People who came back', r => r.came_back, 'People reached who had been seen on an earlier day too.'],
  ['People seen for the first time', r => r.first_time, 'People reached - people who came back.'],
  ['Came back %', r => r.came_back_rate, 'People who came back / people reached. Empty below 10.'],
  ['Waiting time, hours', r => r.wait_hours, 'From booking to the planned start of the visits held; half waited less (median).'],
  ['Waiting time for a doctor, hours', r => r.wait_doctor, 'The same, for doctors.'],
  ['Waiting time for a Peer Navigator, hours', r => r.wait_peer, 'The same, for Peer Navigators.'],
];

export function indicatorRows({ label, results }: Pick<Report, 'label' | 'results'>): Cell[][] {
  const { now, before } = results;
  return [
    ['Indicator', label, 'Period before', 'How it is counted'],
    ...INDICATORS.map(([name, value, how]) => [name, value(now), before && value(before), how]),
  ];
}

/** What goes on at this moment, in both counties; what has not been loaded is left out. */
export function rightNowRows(o: AdminOverview | null, t: CommandTelemetry | null): Cell[][] {
  return [
    ['Right now, in both counties', 'Number', 'What it means'],
    ...(o ? [
      ['Doctors on duty', o.on_duty_doctors, `Online now, of ${o.total_doctors} doctors.`],
      ['Approvals waiting, doctors', o.pending_professional_verification, 'Applications nobody has decided yet.'],
      ['Approvals waiting, Peer Navigators', o.pending_peers ?? 0, 'The same, for Peer Navigators.'],
      ['Oldest approval, hours', o.oldest_approval_hours ?? null, 'How long the oldest application has waited.'],
      ['Complaints open', o.pending_grievances, 'Complaints that are not closed yet.'],
      ['Oldest complaint, hours', o.oldest_complaint_hours ?? null, 'How long the oldest open complaint has waited.'],
    ] : []),
    ...(t ? [
      ['Visits going on with a doctor', t.active_sessions_count, 'Visits that are open at this moment.'],
      ['Visits going on with a Peer Navigator', t.peer_ongoing_count ?? 0, 'The same, for Peer Navigators.'],
    ] : []),
  ];
}

const visitRows = ({ visits }: ResultCounts): Cell[][] => [
  ['Service', 'Held', 'Going on now', 'Cancelled', 'Not accepted by the peer', 'Missed', 'Total'],
  ...([['Doctor', visits.doctor], ['Peer Navigator', visits.peer]] as const)
    .map(([name, v]) => [name, v.held, v.open, v.cancelled, v.unanswered, v.missed, v.all]),
];

const countyRows = ({ counties }: ProgrammeResults): Cell[][] => [
  ['County of the patient', 'People reached', 'New patients', 'Visits held', 'Visits missed', 'Attendance %'],
  ...(counties ?? []).map(c => [c.county ?? 'Not chosen yet', c.reached, c.new_patients, c.held, c.missed, c.attendance]),
];

function ageRows({ ages }: ProgrammeResults): Cell[][] {
  if (!ages) return [];
  const shown = (n: number | null) => n ?? 'small group, not shown';
  return [
    ['Age', 'Women', 'Men', 'Together'],
    ...ages.bands.map(b => [b.band, shown(b.female), shown(b.male), shown(b.female == null || b.male == null ? null : b.female + b.male)]),
    ['Other', null, null, shown(ages.other)],
    [`All groups with fewer than ${ages.fewer_than} people or hidden to protect one`, null, null, ages.small_groups],
    ['Everybody', null, null, ages.total],
  ];
}

const monthRows = (months: ProgrammeMonth[]): Cell[][] => [
  ['Month', 'People reached', 'Visits held', 'New patients'],
  ...months.map(m => [m.so_far ? `${m.month} (so far)` : m.month, m.reached, m.held, m.new_patients]),
];

export const peerRows = (peers: PeerReferrals[]): Cell[][] => [
  ['Peer Navigator', 'County', 'Visit held', 'Visit booked', 'No visit yet', 'Referrals', 'Success %'],
  ...peers.map(p => [p.peer_name, p.county, p.held, p.open, p.not, p.referrals, success(p)]),
];

export function programmeSheets(report: Report): Sheet[] {
  return [
    { name: 'Results', rows: indicatorRows(report) },
    { name: 'Right now', rows: report.rightNow ?? [] },
    { name: 'Visits', rows: visitRows(report.results.now) },
    { name: 'By county', rows: countyRows(report.results) },
    { name: 'Age and sex', rows: ageRows(report.results) },
    { name: 'By month', rows: monthRows(report.months) },
    { name: 'Referrals by peer', rows: peerRows(report.peers) },
  ].filter(sheet => sheet.rows.length > 1);
}

const TYPES: Record<FileKind, string> = {
  xlsx: 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet', csv: 'text/csv;charset=utf-8', json: 'application/json',
};

/** What `downloadFile` needs: the name, the content and its type. */
export function programmeFile(kind: FileKind, report: Report, now = new Date()): [string, Uint8Array | string, string] {
  const sheets = programmeSheets(report);
  const content = kind === 'xlsx' ? buildXlsx(sheets)
    : kind === 'csv' ? toCsv(sheets.flatMap((sheet, at) => [...(at ? [[]] : []), [sheet.name], ...sheet.rows]))
      : JSON.stringify({
        note: 'Programme results. Counts only: no patient name or identifier.',
        period: report.label, ...report.results, months: report.months, peers: report.peers,
        ...(report.rightNow && { right_now: Object.fromEntries(report.rightNow.slice(1).map(([name, value]) => [name, value])) }),
      }, null, 2);
  return [`programme-results-${kenyaDay(now)}.${kind}`, content, TYPES[kind]];
}
