// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import type { DoctorHistoryItem } from '../data/adminStore';
import type { ChipTone } from '../components/ui/afya';
import { currentLocale, tr, type MessageKey } from './i18n/core.ts';
import { PdfDocument, textWidth, wrapText, type PdfColor, type PdfImage, type PdfPage } from './pdf.ts';

/**
 * The Doctors, Patients and Peer Navigators directories as a printed report
 * (product owner, 2026-12-26). A report holds only the texts that are
 * printed: each directory lists its columns here, one by one, so nothing else
 * a row carries can reach the file. Never medical conditions, reasons for a
 * visit, topics, notes, prescriptions, documents, outcomes, home addresses or
 * dates of birth.
 */
export type Directory = 'PATIENTS' | 'DOCTORS' | 'PEER_NAVIGATORS';
export interface ReportStatus { label: string; tone: ChipTone }
export type ReportCell = string | ReportStatus;
/** `width` is the column's share of the page; `whole` keeps dates, numbers and codes on one line. */
export interface ReportColumn { label: string; width: number; align?: 'right'; bold?: boolean; whole?: boolean }
export interface DirectoryReport {
  directory: Directory;
  title: string;
  /** "Status: Approved; Search: Kisumu", or "All patients". */
  filters: string;
  summary: { value: number; label: string }[];
  columns: ReportColumn[];
  rows: ReportCell[][];
}
/** A filter's name and its chosen value; an empty value is no filter. */
export type ReportFilter = readonly [label: string, value: string | null | undefined];

export interface PatientReportRow {
  name: string; id: string; age: number | null; gender: string;
  consultations: number; video: number; chat: number; lastVisit: string; active: boolean; status: ReportStatus;
}
export interface PeerReportRow {
  name: string; county: string; organisation: string; phone: string; email: string;
  patients: number; completed: number; chat: number; call: number; lastSession: string; approved: boolean; status: ReportStatus;
}

const NONE = '—';
const total = (values: number[]) => values.reduce((sum, v) => sum + v, 0);
/** The filters in use, or an empty text. */
export const usedFilters = (filters: readonly ReportFilter[]): string =>
  filters.filter(([, value]) => value?.trim()).map(([label, value]) => `${label}: ${value!.trim()}`).join('; ');
const filterText = (filters: readonly ReportFilter[], everyone: MessageKey): string => usedFilters(filters) || tr(everyone);

export function patientsReport(rows: readonly PatientReportRow[], filters: readonly ReportFilter[], activeDays: number): DirectoryReport {
  return {
    directory: 'PATIENTS', title: tr('ui.patientsDirectory'), filters: filterText(filters, 'directoryPdf.allPatients'),
    summary: [
      { value: rows.length, label: tr('ui.totalPatients') },
      { value: rows.filter(p => p.active).length, label: tr('tpl.activeLastDays', { days: activeDays }) },
      { value: total(rows.map(p => p.video)), label: tr('ui.videoConsultations') },
      { value: total(rows.map(p => p.chat)), label: tr('ui.chatConsultations') },
    ],
    columns: [
      { label: tr('ui.patient'), width: 190, bold: true }, { label: tr('ui.patientId'), width: 80, whole: true },
      { label: tr('directoryPdf.age'), width: 40, align: 'right' }, { label: tr('ui.gender'), width: 100 },
      { label: tr('ui.consultations'), width: 84, align: 'right' }, { label: tr('ui.video'), width: 48, align: 'right' }, { label: tr('ui.chat'), width: 48, align: 'right' },
      { label: tr('ui.lastVisit'), width: 90, whole: true }, { label: tr('ui.status'), width: 102 },
    ],
    rows: rows.map(p => [p.name, p.id, p.age === null ? NONE : String(p.age), p.gender, String(p.consultations), String(p.video), String(p.chat), p.lastVisit, p.status]),
  };
}

const DOCTOR_STATUS: Record<string, { tone: ChipTone; key: MessageKey }> = {
  VERIFIED: { tone: 'success', key: 'ui.verified' }, PENDING: { tone: 'warn', key: 'ui.pendingReview' }, REJECTED: { tone: 'danger', key: 'ui.rejected' },
  REVOKED: { tone: 'danger', key: 'withdrawal.status' },
};
export function doctorsReport(doctors: readonly DoctorHistoryItem[], filters: readonly ReportFilter[]): DirectoryReport {
  const status = (d: DoctorHistoryItem) => DOCTOR_STATUS[d.professionalVerificationStatus ?? ''];
  return {
    directory: 'DOCTORS', title: tr('ui.doctorsDirectory'), filters: filterText(filters, 'directoryPdf.allDoctors'),
    summary: [
      { value: doctors.length, label: tr('directoryPdf.totalDoctors') },
      { value: doctors.filter(d => d.professionalVerificationStatus === 'VERIFIED').length, label: tr('ui.verified') },
      { value: doctors.filter(d => d.onDuty).length, label: tr('ui2.onDuty') },
      { value: total(doctors.map(d => Number(d.kpiVisits) || 0)), label: tr('ui.videoVisits') },
      { value: total(doctors.map(d => Number(d.kpiChats) || 0)), label: tr('ui.chatSessions') },
    ],
    columns: [
      { label: tr('ui.doctor'), width: 132, bold: true }, { label: tr('directoryPdf.licence'), width: 80, whole: true }, { label: tr('ui.specialty'), width: 104 },
      { label: tr('ui.hospital'), width: 134 }, { label: tr('ui2.experience'), width: 60, whole: true }, { label: tr('common.phone'), width: 84, whole: true },
      { label: tr('ui.video'), width: 40, align: 'right' }, { label: tr('ui.chat'), width: 40, align: 'right' },
      { label: tr('ui2.onDuty'), width: 44 }, { label: tr('ui.status'), width: 64 },
    ],
    rows: doctors.map(d => [
      d.name, d.registrationNumber || NONE, d.specialty || NONE, d.hospital || NONE,
      d.experienceYears == null ? NONE : tr(d.experienceYears === 1 ? 'directoryPdf.year' : 'directoryPdf.years', { count: d.experienceYears }),
      d.phone || NONE, d.kpiVisits, d.kpiChats,
      d.onDuty == null ? NONE : tr(d.onDuty ? 'common.yes' : 'common.no'),
      status(d) ? { label: tr(status(d).key), tone: status(d).tone } : NONE,
    ]),
  };
}

export function peersReport(rows: readonly PeerReportRow[], filters: readonly ReportFilter[]): DirectoryReport {
  return {
    directory: 'PEER_NAVIGATORS', title: tr('directoryPdf.peersTitle'), filters: filterText(filters, 'directoryPdf.allPeers'),
    summary: [
      { value: rows.length, label: tr('ui.peerNavigators') },
      { value: rows.filter(p => p.approved).length, label: tr('ui.approvedAndActive') },
      { value: total(rows.map(p => p.completed)), label: tr('ui.sessionsCompleted') },
      { value: total(rows.map(p => p.patients)), label: `${tr('ui.patientsSupported')} (${tr('ui4.countedOncePerPeer').toLowerCase()})` },
    ],
    columns: [
      { label: tr('ui.peerNavigator'), width: 122, bold: true }, { label: tr('ui.county2'), width: 68 }, { label: tr('ui.organisation'), width: 108 },
      { label: tr('common.phone'), width: 80, whole: true }, { label: tr('common.email'), width: 128 },
      { label: tr('ui.patientsSupported'), width: 56, align: 'right' }, { label: tr('ui.sessionsCompleted'), width: 58, align: 'right' },
      { label: tr('ui.chat'), width: 34, align: 'right' }, { label: tr('ui.call'), width: 32, align: 'right' },
      { label: tr('ui.lastSession'), width: 62, whole: true }, { label: tr('ui.status'), width: 66 },
    ],
    rows: rows.map(p => [p.name, p.county || NONE, p.organisation || NONE, p.phone || NONE, p.email || NONE, String(p.patients), String(p.completed), String(p.chat), String(p.call), p.lastSession, p.status]),
  };
}

const FILE: Record<Directory, string> = { PATIENTS: 'patients', DOCTORS: 'doctors', PEER_NAVIGATORS: 'peer-navigators' };
/** "afyamkononi-doctors-directory-2026-12-26.pdf", with the date in Kenya. */
export const directoryFileName = (directory: Directory, now = new Date()) =>
  `afyamkononi-${FILE[directory]}-directory-${new Date(now.getTime() + 3 * 3600_000).toISOString().slice(0, 10)}.pdf`;

/* The page: A4 landscape, in points. */
export const WIDTH = 841.89, HEIGHT = 595.28, MARGIN = 30, RIGHT = WIDTH - MARGIN, INNER = WIDTH - 2 * MARGIN;
export const BOTTOM = HEIGHT - 42; // the table ends above the footer
const SIZE = 9, LEADING = 11.5, PAD_X = 5, PAD_Y = 5, HEAD_SIZE = 8, HEAD_LEADING = 10;
const AFTER_NUMBER = 14; // between a number and the text column after it

export const INK: PdfColor = [16, 36, 58], MUTED: PdfColor = [82, 98, 113], LINE: PdfColor = [220, 229, 225];
export const GREEN: PdfColor = [10, 138, 74], HEAD: PdfColor = [234, 244, 239], TILE: PdfColor = [238, 246, 242];
const TONE: Partial<Record<ChipTone, PdfColor>> = { success: [7, 107, 57], warn: [140, 84, 4], danger: [176, 32, 37] };

/**
 * The columns' widths. Each gets its share of the page, but never less than
 * its longest heading word, its longest status word and, for a `whole` column,
 * its longest text (up to a limit, so an odd value cannot push the others off
 * the page).
 */
function columnWidths(report: DirectoryReport, padding: (i: number) => number): number[] {
  const longestWord = (text: string, size: number) => text.split(' ').reduce((most, word) => Math.max(most, textWidth(word, size, 'bold')), 0);
  const least = report.columns.map((c, i) => {
    const widest = report.rows.reduce((most, { [i]: cell }) =>
      Math.max(most, typeof cell !== 'string' ? longestWord(cell.label, SIZE) : c.whole ? textWidth(cell, SIZE) : 0), longestWord(c.label, HEAD_SIZE));
    return Math.min(100, widest + 0.1) + padding(i);
  });
  const widths = new Map<number, number>();
  for (;;) {
    const free = report.columns.map((c, i) => ({ share: c.width, i })).filter(({ i }) => !widths.has(i));
    const unit = (INNER - total([...widths.values()])) / total(free.map(c => c.share));
    const narrow = free.filter(c => c.share * unit < least[c.i]);
    if (!narrow.length) return report.columns.map((c, i) => widths.get(i) ?? c.width * unit);
    narrow.forEach(c => widths.set(c.i, least[c.i]));
  }
}

/** `by`: the name and email of the Admin (`signedBy`). */
export interface MadeBy { at: Date; by?: string | null; logo?: PdfImage | null }

export function buildDirectoryPdf(report: DirectoryReport, { at, by, logo }: MadeBy): Uint8Array<ArrayBuffer> {
  const lang = currentLocale();
  const pdf = new PdfDocument({ width: WIDTH, height: HEIGHT, title: `${report.title} - AfyaMkononi`, lang, madeAt: at, image: logo });
  const madeOn = tr('directoryPdf.madeOn', {
    time: at.toLocaleString(lang === 'sw' ? 'sw-KE' : 'en-GB', { timeZone: 'Africa/Nairobi', day: 'numeric', month: 'long', year: 'numeric', hour: '2-digit', minute: '2-digit', hour12: false }),
  });
  const downloadedBy = by ? wrapText(tr('directoryPdf.downloadedBy', { who: by }), INNER / 2, 9, 'regular', 1)[0] : null;
  const after = (i: number) => report.columns[i].align === 'right' && report.columns[i + 1]?.align !== 'right' ? AFTER_NUMBER : PAD_X;
  const widths = columnWidths(report, i => PAD_X + after(i));
  let x = MARGIN;
  const columns = report.columns.map((c, i) => {
    const column = { ...c, text: c.align === 'right' ? x + widths[i] - after(i) : x + PAD_X, room: widths[i] - PAD_X - after(i) };
    x += widths[i];
    return column;
  });
  const heads = columns.map(c => wrapText(c.label, c.room, HEAD_SIZE, 'bold'));
  const headHeight = Math.max(1, ...heads.map(h => h.length)) * HEAD_LEADING + 2 * PAD_Y;

  /** The header row, repeated on every page; returns where the rows start. */
  const tableHead = (page: PdfPage, top: number): number => {
    page.box(MARGIN, top, INNER, headHeight, HEAD);
    page.line(MARGIN, top + headHeight, RIGHT, top + headHeight, GREEN, 1);
    columns.forEach((c, i) => heads[i].forEach((line, n) =>
      page.text(c.text, top + PAD_Y + 8 + n * HEAD_LEADING, line, { size: HEAD_SIZE, font: 'bold', color: INK, align: c.align })));
    return top + headHeight;
  };

  // First page: who we are, what this is, when and by whom (on the other pages too), then the totals.
  let page = pdf.addPage();
  if (logo) page.image(MARGIN, 24, 34, 34);
  page.text(MARGIN + (logo ? 42 : 0), 46, 'AfyaMkononi', { size: 16, font: 'bold', color: INK });
  const made = downloadedBy ? [madeOn, downloadedBy] : [madeOn];
  made.forEach((line, i) => page.text(RIGHT, (made.length > 1 ? 38 : 45) + i * 13, line, { size: 9, color: MUTED, align: 'right' }));
  page.line(MARGIN, 66, RIGHT, 66, GREEN, 1.5);
  page.text(MARGIN, 95, report.title, { size: 21, font: 'bold', color: INK });
  let y = 111;
  for (const line of wrapText(report.filters, INNER, 10, 'regular', 4)) { page.text(MARGIN, y, line, { size: 10, color: MUTED }); y += 13; }

  const gap = 10, tile = (INNER - gap * (report.summary.length - 1)) / report.summary.length;
  const labels = report.summary.map(item => wrapText(item.label, tile - 18, 8, 'regular', 2));
  const tileHeight = 30 + 10 * Math.max(1, ...labels.map(l => l.length));
  report.summary.forEach((item, i) => {
    const left = MARGIN + i * (tile + gap);
    page.box(left, y, tile, tileHeight, TILE);
    page.text(left + 12, y + 19, item.value.toLocaleString('en-KE'), { size: 15, font: 'bold', color: INK });
    labels[i].forEach((line, n) => page.text(left + 12, y + 32 + n * 10, line, { size: 8, color: MUTED }));
  });
  y = tableHead(page, y + tileHeight + 14);

  // Rows: each one stays whole; a row that does not fit starts the next page.
  const maxLines = Math.floor((BOTTOM - 48 - headHeight - 2 * PAD_Y) / LEADING);
  for (const row of report.rows) {
    const cells = columns.map((c, i) => {
      const cell = row[i], font = c.bold || typeof cell !== 'string' ? 'bold' as const : 'regular' as const;
      return { font, color: typeof cell === 'string' ? INK : TONE[cell.tone] ?? MUTED, lines: wrapText(typeof cell === 'string' ? cell : cell.label, c.room, SIZE, font, maxLines) };
    });
    const height = Math.max(1, ...cells.map(c => c.lines.length)) * LEADING + 2 * PAD_Y;
    if (y + height > BOTTOM) {
      page = pdf.addPage();
      page.text(MARGIN, 34, 'AfyaMkononi', { size: 9, font: 'bold', color: GREEN });
      page.text(MARGIN + textWidth('AfyaMkononi', 9, 'bold') + 8, 34, report.title, { size: 9, color: MUTED });
      page.text(RIGHT, 34, downloadedBy ? `${downloadedBy} · ${madeOn}` : madeOn, { size: 9, color: MUTED, align: 'right' });
      y = tableHead(page, 44);
    }
    cells.forEach((cell, i) => cell.lines.forEach((line, n) =>
      page.text(columns[i].text, y + PAD_Y + 8.5 + n * LEADING, line, { size: SIZE, font: cell.font, color: cell.color, align: columns[i].align })));
    y += height;
    page.line(MARGIN, y, RIGHT, y, LINE);
  }

  pdf.pages.forEach((p, i) => {
    p.line(MARGIN, HEIGHT - 34, RIGHT, HEIGHT - 34, LINE);
    p.text(MARGIN, HEIGHT - 21, tr('directoryPdf.confidential'), { size: 8, color: MUTED });
    p.text(RIGHT, HEIGHT - 21, tr('directoryPdf.page', { page: i + 1, pages: pdf.pages.length }), { size: 8, color: MUTED, align: 'right' });
  });
  return pdf.build();
}
