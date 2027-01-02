// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import { BOTTOM, GREEN, HEAD, HEIGHT, INK, INNER, LINE, MARGIN, MUTED, RIGHT, TILE, WIDTH } from './directoryPdf';
import { PdfDocument, textWidth, wrapText, type PdfImage } from './pdf';
import { programmeSheets, type Report } from './programmeExport';
import type { Cell, Sheet } from './xlsx';

/**
 * The programme's results on paper (product owner, 2027-01-02): the six
 * results first, then every table of the Excel file, from the same rows, so
 * the two never disagree. In English in both languages, like the other files.
 */
const SIZE = 9, LEADING = 11.5, PAD = 5, FIRST = 200, NUMBER = 92;

const n = (value: number) => value.toLocaleString('en-KE');
const shown = (cell: Cell | undefined) => (cell == null || cell === '' ? '—' : typeof cell === 'number' ? n(cell) : String(cell));
/** 42.3 hours as "1 day 18 h". */
const time = (hours: number | null) => {
  if (hours == null) return '—';
  const h = Math.round(hours), d = Math.floor(h / 24);
  return [d && `${d} ${d === 1 ? 'day' : 'days'}`, (h % 24 || !d) && `${h % 24} h`].filter(Boolean).join(' ');
};
const kenya = (at: string | Date) => new Date(at).toLocaleString('en-GB', {
  timeZone: 'Africa/Nairobi', day: 'numeric', month: 'long', year: 'numeric', hour: '2-digit', minute: '2-digit', hour12: false,
});

function tiles({ results: { now: c, before: b } }: Report): { label: string; value: string; change: string; parts: string }[] {
  const change = (now: number | null, before: number | null | undefined, say = n) => {
    if (now == null || before == null) return '';
    const more = Math.round((now - before) * 10) / 10;
    return `${more ? `${say(Math.abs(more))} ${more > 0 ? 'more' : 'less'}` : 'No change'} (${say(before)} before)`;
  };
  const rate = (value: number | null) => (value == null ? '' : ` (${value}%)`);
  return [
    { label: 'People reached', value: n(c.reached), change: change(c.reached, b?.reached), parts: `${n(c.by_doctor)} by a doctor + ${n(c.by_peer)} by a peer - ${n(c.by_both)} by both` },
    { label: 'New patients', value: n(c.new_patients), change: change(c.new_patients, b?.new_patients), parts: 'Accounts made in this period' },
    { label: 'Visits held', value: n(c.held), change: change(c.held, b?.held), parts: `${n(c.held)} held + ${n(c.missed)} missed = ${n(c.held + c.missed)} due${c.attendance == null ? '' : `. Attendance ${c.attendance}%`}` },
    { label: 'Referrals that led to a doctor\'s visit', value: `${n(c.referrals_held)} of ${n(c.referrals)}${rate(c.referral_rate)}`, change: change(c.referrals_held, b?.referrals_held), parts: `${n(c.referrals_held)} visits held + ${n(c.referrals_open)} booked + ${n(c.referrals_not)} no visit yet` },
    { label: 'People who came back', value: `${n(c.came_back)}${rate(c.came_back_rate)}`, change: change(c.came_back, b?.came_back), parts: `${n(c.came_back)} came back + ${n(c.first_time)} first time = ${n(c.reached)} people` },
    { label: 'Waiting time', value: time(c.wait_hours), change: change(c.wait_hours, b?.wait_hours, time), parts: `Half waited less. Doctor ${time(c.wait_doctor)}, peer ${time(c.wait_peer)}` },
  ];
}

/** The tables that add up get their sum; a percentage is never added, only counted again. */
function sumRow({ name, rows }: Sheet, { results: { now } }: Report): Cell[] | null {
  const rates: Record<string, number | null> = { Visits: null, 'By county': now.attendance, 'Referrals by peer': now.referral_rate };
  if (!(name in rates)) return null;
  return rows[0].map((head, i) => {
    if (!i) return 'Together';
    if (String(head).endsWith('%')) return rates[name];
    const values = rows.slice(1).map(row => row[i]);
    return values.some(v => typeof v === 'string') ? ' ' : values.reduce<number>((sum, v) => sum + Number(v ?? 0), 0);
  });
}

export function buildProgrammePdf(asked: Report, { at, logo }: { at: Date; logo?: PdfImage | null }): Uint8Array<ArrayBuffer> {
  // Everybody who made a referral has a line; the others share one. The Excel file names them all.
  const report = { ...asked, label: asked.label.replace(/\.$/, ''), peers: asked.peers.filter(p => p.referrals) };
  const none = asked.peers.length - report.peers.length;
  // The period's name stands in every page's title; in this heading it would only take three lines.
  const sheets = programmeSheets({ ...report, label: 'This period' }).map(sheet =>
    none && sheet.name === 'Referrals by peer' ? { ...sheet, rows: [...sheet.rows, [`${n(none)} others made no referral`, ' ', 0, 0, 0, 0, null]] } : sheet);
  // What goes on right now fits under the results, on the first page.
  sheets.sort((a, b) => Number(b.name === 'Right now') - Number(a.name === 'Right now'));
  const pdf = new PdfDocument({ width: WIDTH, height: HEIGHT, title: 'Programme results - AfyaMkononi', lang: 'en', madeAt: at, image: logo });
  const made = `Made on ${kenya(at)}, Kenya time`;

  let page = pdf.addPage();
  if (logo) page.image(MARGIN, 24, 34, 34);
  page.text(MARGIN + (logo ? 42 : 0), 46, 'AfyaMkononi', { size: 16, font: 'bold', color: INK });
  page.text(RIGHT, 45, made, { size: 9, color: MUTED, align: 'right' });
  page.line(MARGIN, 66, RIGHT, 66, GREEN, 1.5);
  page.text(MARGIN, 95, 'Programme results', { size: 21, font: 'bold', color: INK });
  page.text(MARGIN, 111, `${report.label}. Counted on ${kenya(report.results.counted_at)}.`, { size: 10, color: MUTED });
  let y = 124;

  const gap = 10, wide = (INNER - 2 * gap) / 3, tall = 74;
  tiles(report).forEach((tile, i) => {
    const left = MARGIN + (i % 3) * (wide + gap), top = y + Math.floor(i / 3) * (tall + gap);
    page.box(left, top, wide, tall, TILE);
    page.text(left + 12, top + 16, tile.label, { size: 9, font: 'bold', color: MUTED });
    page.text(left + 12, top + 36, tile.value, { size: 17, font: 'bold', color: INK });
    page.text(left + 12, top + 49, tile.change, { size: 8, color: INK });
    wrapText(tile.parts, wide - 20, 8, 'regular', 1).forEach(line => page.text(left + 12, top + 63, line, { size: 8, color: MUTED }));
  });
  y += 2 * tall + gap;

  const nextPage = () => {
    page = pdf.addPage();
    page.text(MARGIN, 34, 'AfyaMkononi', { size: 9, font: 'bold', color: GREEN });
    page.text(MARGIN + textWidth('AfyaMkononi', 9, 'bold') + 8, 34, `Programme results · ${report.label}`, { size: 9, color: MUTED });
    page.text(RIGHT, 34, made, { size: 9, color: MUTED, align: 'right' });
    y = 44;
  };

  for (const sheet of sheets) {
    const [head, ...rows] = sheet.rows;
    const text = head.map((_, i) => !i || (rows.some(r => typeof r[i] === 'string') && !rows.some(r => typeof r[i] === 'number')));
    // The last column explains the numbers and takes the room that is left.
    const explains = text[head.length - 1];
    let x = MARGIN;
    const columns = head.map((_, i) => {
      const width = !i ? FIRST : explains && i === head.length - 1 ? RIGHT - x : NUMBER;
      const column = { left: x + PAD, room: width - 2 * PAD - (text[i] ? 0 : 6), at: text[i] ? x + PAD : x + width - PAD - 6, align: text[i] ? 'left' as const : 'right' as const };
      x += width;
      return column;
    });
    const end = x;
    const months = sheet.name === 'By month';
    const most = months ? Math.max(1, ...rows.map(r => Number(r[1]))) : 1;

    const height = (cells: string[][]) => Math.max(1, ...cells.map(c => c.length)) * LEADING + 2 * PAD;
    const draw = (cells: string[][], bold: (i: number) => boolean) => cells.forEach((lines, i) => lines.forEach((line, at) =>
      page.text(columns[i].at, y + PAD + 8.5 + at * LEADING, line, { size: SIZE, font: bold(i) ? 'bold' : 'regular', color: INK, align: columns[i].align })));
    const lay = (row: Cell[], bold: (i: number) => boolean) => columns.map((c, i) => wrapText(shown(row[i]), c.room, SIZE, bold(i) ? 'bold' : 'regular', 6));
    const all = () => true;
    const headCells = lay(head, all), headHeight = height(headCells);
    const tableHead = () => {
      page.box(MARGIN, y, months ? INNER : end - MARGIN, headHeight, HEAD);
      draw(headCells, all);
      if (months) page.text(end + 20, y + PAD + 8.5, 'People reached, as a bar', { size: SIZE, font: 'bold', color: INK });
      y += headHeight;
      page.line(MARGIN, y, months ? RIGHT : end, y, GREEN, 1);
    };

    const sum = sumRow(sheet, report);
    const lines = (sum ? [...rows, sum] : rows).map(row => {
      const bold = (i: number) => !i || row === sum;
      const cells = lay(row, bold);
      return { row, bold, cells, high: height(cells) };
    });
    // A table that fits on one page is not cut; of a longer one, some lines stay with its title.
    const whole = 34 + headHeight + lines.reduce((all, line) => all + line.high, 0);
    const needed = whole <= BOTTOM - 44 ? whole : 34 + headHeight + 3 * (LEADING + 2 * PAD);
    if (y + needed > BOTTOM) nextPage();
    page.text(MARGIN, y + 25, sheet.name, { size: 13, font: 'bold', color: INK });
    y += 34;
    tableHead();
    for (const { row, bold, cells, high } of lines) {
      if (y + high > BOTTOM) { nextPage(); tableHead(); }
      draw(cells, bold);
      if (months) page.box(end + 20, y + 5, Math.max(1, ((RIGHT - end - 20) * Number(row[1])) / most), 11, GREEN);
      y += high;
      page.line(MARGIN, y, months ? RIGHT : end, y, LINE);
    }
  }

  pdf.pages.forEach((p, i) => {
    p.line(MARGIN, HEIGHT - 34, RIGHT, HEIGHT - 34, LINE);
    p.text(MARGIN, HEIGHT - 21, 'Counts only: no patient name or identifier. Peer Navigators are staff and are named.', { size: 8, color: MUTED });
    p.text(RIGHT, HEIGHT - 21, `Page ${i + 1} of ${pdf.pages.length}`, { size: 8, color: MUTED, align: 'right' });
  });
  return pdf.build();
}
