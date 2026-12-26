// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import type { ProgrammeHistory, ProgrammeKpis } from './api';
import type { Cell, Sheet } from './xlsx';

/**
 * GHI Programme Dashboard downloads (product owner, 2026-12-04): the same
 * anonymised counts as the screen, as Excel, CSV or JSON. No patient
 * appears anywhere; Peer Navigators (staff) are named in the referral sheet.
 */
const HEADER: Cell[] = [
  'Period', 'From', 'To',
  'Peer contacts', 'Peer sessions held', 'Peer sessions missed', 'Peer attendance %',
  'Patients reached (peer)', 'Referrals', 'Referrals booked', 'Referrals held', 'Referral success %',
  'Peer retention %', 'Consultations booked', 'Consultations attended', 'Consultations missed',
  'Consultations cancelled', 'Consultation attendance %', 'Patients seen (doctor)', 'Doctors active',
  'Doctor retention %',
];

/** The day in Kenya (UTC+3 all year) of a moment the server sent in UTC. */
export const kenyaDay = (at: string | Date): string => new Date(new Date(at).getTime() + 3 * 3600_000).toISOString().slice(0, 10);
/** A period ends at midnight, before the first moment of the next day. */
const lastDay = (end: string): string => kenyaDay(new Date(new Date(end).getTime() - 1));

type Peer = Omit<ProgrammeKpis['peer'], 'referrals_by_peer'>;
const row = (label: string, from: string, to: string, p: Peer, d: ProgrammeKpis['doctor']): Cell[] => [
  label, kenyaDay(from), lastDay(to),
  p.contacts, p.sessions_held, p.missed, p.attendance_percent,
  p.patients_reached, p.referrals, p.referrals_booked, p.referrals_held, p.referrals_held_percent,
  p.retention_percent, d.booked, d.attended, d.missed,
  d.cancelled, d.attendance_percent, d.patients_reached, d.doctors_active,
  d.retention_percent,
];

/** The selected period first, then every month (newest first). */
export function indicatorRows(current: ProgrammeKpis, periodLabel: string, history: ProgrammeHistory | null): Cell[][] {
  return [
    HEADER,
    row(periodLabel, current.period.from, current.period.to, current.peer, current.doctor),
    ...(history?.months ?? []).map(m => row(m.in_progress ? `${m.month} (so far)` : m.month, m.from, m.to, m.peer, m.doctor)),
  ];
}

export function peerReferralRows(current: ProgrammeKpis): Cell[][] {
  return [
    ['Peer Navigator', 'Referrals', 'Booked', 'Held', 'Success %'],
    ...current.peer.referrals_by_peer.map(r => [r.peer_name, r.referrals, r.booked, r.held, r.held_percent]),
  ];
}

export function programmeSheets(current: ProgrammeKpis, periodLabel: string, history: ProgrammeHistory | null): Sheet[] {
  const [header, selected, ...months] = indicatorRows(current, periodLabel, history);
  return [
    { name: 'Selected period', rows: [header, selected] },
    { name: 'Monthly history', rows: [header, ...months] },
    { name: 'Referrals by Peer Navigator', rows: peerReferralRows(current) },
  ];
}

export function programmeJson(current: ProgrammeKpis, periodLabel: string, history: ProgrammeHistory | null): string {
  return JSON.stringify({
    exported_at: new Date().toISOString(),
    note: 'GHI Programme Dashboard. Counts only: no patient name or identifier.',
    selected_period: { label: periodLabel, ...current },
    monthly_history: history?.months ?? [],
  }, null, 2);
}

export const programmeFileName = (ext: string, now = new Date()) =>
  `ghi-programme-${kenyaDay(now)}.${ext}`;
