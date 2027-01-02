import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { rxCandidates } from '../src/lib/contracts.ts';

const source = (file: string) => readFileSync(new URL(`../src/${file}`, import.meta.url), 'utf8');
const css = source('app/web.css'), app = source('components/DoctorApplication.tsx');

// 2026-12-24: "Consultation ready" floated over Quick actions, schedule rows and the Send button.
test('the ready bar sits in the page and covers nothing', () => {
  const bar = css.slice(css.indexOf('.am-ready {'), css.indexOf('}', css.indexOf('.am-ready {')));
  assert.match(bar, /position: sticky/);
  assert.doesNotMatch(css, /\.am-toast/);
  assert.ok(app.indexOf('<ReadyToast') < app.indexOf('</Shell>'), 'inside the page, not over it');
});

// Edge cases 2027-01-01, EC-42: the list behind the notice was loaded on some pages only.
test('a patient who is ready is announced on every page', () => {
  const app = source('components/DoctorApplication.tsx');
  assert.match(app, /const queue = useAppointments\(enabled, [^\n]*, dialog === null && document === null\);/);
  assert.match(app, /ready && !\['telehealth', 'chat', 'dashboard', 'appointments'\]\.includes\(page\) && <ReadyToast/, 'those four have their own Start button');
});

test('lists use the full width until something is opened beside them', () => {
  for (const file of ['Qna', 'Patients', 'ConsultationHistory'])
    assert.match(source(`components/${file}.tsx`), /selected \? 'am-grid main-side align-start' : 'am-stack'\}>/);
});

test('a booking still to come is not a last consultation', () => {
  const patients = source('components/Patients.tsx');
  assert.match(patients, /held = visits\.filter\(a => Date\.parse\(a\.start_time\) <= now\)/);
  assert.match(patients, /const last = p\.held\[0\]/);
});

test('prescriptions still due come soonest first and leave out decided ones', () => {
  const now = Date.parse('2026-12-24T09:00:00Z'), ended = (h: number) => new Date(now - h * 3600000).toISOString();
  const visit = (id: string, h: number, over = {}) => ({ id, modality: 'VIDEO', status: 'COMPLETED', start_time: ended(h), end_time: ended(h), completed_at: ended(h), clinical_outcome: null, ...over });
  const due = rxCandidates([visit('new', 1), visit('old', 23), visit('closed', 25), visit('sent', 2, { clinical_outcome: 'COMPLETED_WITH_RX' })], null, now);
  assert.deepEqual(due.map(a => a.id), ['old', 'new']);
});

test('completing with a prescription says the pages come first', () => {
  const clinical = source('components/Clinical.tsx');
  assert.doesNotMatch(clinical, /or will be, uploaded/);
  assert.match(clinical, /onClick=\{onPrescribe\}/);
});

test('grey text reads on cards and on the page', () => {
  const lum = (hex: string) => { const [r, g, b] = [1, 3, 5].map(i => parseInt(hex.slice(i, i + 2), 16) / 255).map(v => v <= .03928 ? v / 12.92 : ((v + .055) / 1.055) ** 2.4); return .2126 * r + .7152 * g + .0722 * b; };
  const token = (name: string) => new RegExp(`--am-${name}: (#[0-9a-f]{6})`).exec(css)![1];
  for (const ink of ['muted', 'faint', 'text']) for (const behind of ['#ffffff', token('bg')])
    assert.ok((lum(behind) + .05) / (lum(token(ink)) + .05) >= 4.5, `${ink} on ${behind}`);
});
