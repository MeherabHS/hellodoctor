// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

// Doctor Web sign-up, kept the same as the Care app's one-screen doctor
// sign-up (apps/mobile/lib/features/auth/doctor_registration_page.dart):
// same fields and order, confirm password, a county picker saved with the
// residential address, and the required Doctor documents accepted with one
// tick, each readable in a pop-up with its afyamkononi.app page under it.
// Framework-free so tests/doctor-registration.test.ts can load it directly.
import { PERSON_NAME_PROBLEM, isPersonName } from './person-name.ts';
import { serverNow } from './server-clock.ts';

/** Kenya's 47 counties, as in the Care app's picker. */
export const KENYA_COUNTIES = [
  'Baringo', 'Bomet', 'Bungoma', 'Busia', 'Elgeyo-Marakwet', 'Embu', 'Garissa',
  'Homa Bay', 'Isiolo', 'Kajiado', 'Kakamega', 'Kericho', 'Kiambu', 'Kilifi',
  'Kirinyaga', 'Kisii', 'Kisumu', 'Kitui', 'Kwale', 'Laikipia', 'Lamu',
  'Machakos', 'Makueni', 'Mandera', 'Marsabit', 'Meru', 'Migori', 'Mombasa',
  'Murang’a', 'Nairobi', 'Nakuru', 'Nandi', 'Narok', 'Nyamira', 'Nyandarua',
  'Nyeri', 'Samburu', 'Siaya', 'Taita-Taveta', 'Tana River', 'Tharaka-Nithi',
  'Trans Nzoia', 'Turkana', 'Uasin Gishu', 'Vihiga', 'Wajir', 'West Pokot',
] as const;

/** Sign-up fields in the Care app's order. `county` and `confirm_password`
 *  stay in the browser: the county is folded into the residential address
 *  and the confirmation is only compared with the password. */
export type RegistrationField = { name: string; label: string; type: 'text' | 'email' | 'tel' | 'password' | 'number' | 'date' | 'county'; hint?: string };
export const REGISTRATION_FIELDS: RegistrationField[] = [
  { name: 'full_name', label: 'Full name', type: 'text' },
  { name: 'email', label: 'Email address', type: 'email', hint: 'you@hospital.co.ke' },
  { name: 'phone_number', label: 'Phone number', type: 'tel', hint: '+254…' },
  { name: 'date_of_birth', label: 'Date of birth', type: 'date' },
  { name: 'password', label: 'Password', type: 'password', hint: '8+ characters: upper, lower, number, symbol' },
  { name: 'confirm_password', label: 'Confirm password', type: 'password' },
  { name: 'license_number', label: 'KMPDC registration number', type: 'text', hint: 'e.g. A12345' },
  { name: 'primary_specialty', label: 'Medical specialty', type: 'text', hint: 'e.g. General Practitioner' },
  { name: 'experience_years', label: 'Years of experience', type: 'number', hint: '0 to 100' },
  { name: 'qualifications', label: 'Qualifications', type: 'text', hint: 'e.g. MBChB, MMed' },
  { name: 'county', label: 'Location', type: 'county' },
  { name: 'residential_address', label: 'Residential address', type: 'text' },
  { name: 'current_hospital', label: 'Current hospital / facility', type: 'text' },
];

/** Short names on the form; the accepted record is still the server's
 *  versioned document. Unknown types fall back to the server's own title. */
const DOCUMENT_LABELS: Record<string, string> = {
  DOCTOR_TERMS: 'Doctor Terms of Service',
  PRIVACY_NOTICE: 'Privacy Notice',
  PROFESSIONAL_VERIFICATION_DECLARATION: 'Professional Verification Declaration',
  TELEMEDICINE_PRACTITIONER_POLICY: 'Telemedicine & Confidentiality Declaration',
};
export function documentLabel(doc: { document_type: string; title: string }): string {
  return DOCUMENT_LABELS[doc.document_type] ?? doc.title;
}

export type LegalWebPage = { title: string; url: string };
const page = (title: string, path: string): LegalWebPage => ({ title, url: `https://afyamkononi.app${path}` });
/** The full public versions on afyamkononi.app, shown under the server text
 *  in the pop-up (same mapping as the Care app's legal_links.dart). */
export function legalWebPagesFor(documentType: string): LegalWebPage[] {
  switch (documentType) {
    case 'DOCTOR_TERMS': return [page('Doctor Terms', '/doctor-terms')];
    case 'PRIVACY_NOTICE': return [page('Doctor Privacy Notice', '/doctor-privacy'), page('Data Retention Policy', '/data-retention')];
    case 'PROFESSIONAL_VERIFICATION_DECLARATION': return [page('Doctor Terms', '/doctor-terms#professional-declaration')];
    case 'TELEMEDICINE_PRACTITIONER_POLICY': return [page('Doctor Terms', '/doctor-terms#confidentiality')];
    default: return [];
  }
}

/** "A", "A and B", "A, B and C". */
export function readableList(items: string[]): string {
  if (items.length <= 1) return items.join('');
  return `${items.slice(0, -1).join(', ')} and ${items[items.length - 1]}`;
}

/** Mirrors the backend's validate_password_strength. */
export const STRONG_PASSWORD = '(?=.*[A-Z])(?=.*[a-z])(?=.*[0-9])(?=.*[^A-Za-z0-9]).{8,128}';
export const PASSWORD_RULE = 'At least 8 characters with an uppercase letter, a lowercase letter, a number and a symbol.';

export const EARLIEST_DATE_OF_BIRTH = '1900-01-01';
const isRealDate = (value: string) => {
  const [year, month, day] = value.split('-').map(Number);
  return /^\d{4}-\d{2}-\d{2}$/.test(value) && new Date(Date.UTC(year, month - 1, day)).toISOString().slice(0, 10) === value;
};
/** The last birth date that is 18 today. Today is Kenya's date (UTC+3, no
 *  daylight saving) by the server's clock, not the computer's own date. */
export function latestDateOfBirth(now = serverNow()): string {
  const today = new Date(now + 3 * 60 * 60 * 1000).toISOString();
  const latest = `${Number(today.slice(0, 4)) - 18}${today.slice(4, 10)}`;
  // On 29 February, 18 years ago had no such day.
  return isRealDate(latest) ? latest : latest.replace('-02-29', '-02-28');
}
/** Why [value] (YYYY-MM-DD) cannot be a doctor's date of birth, or null.
 *  Someone born on 29 February turns 18 on 1 March, as on the server. */
export function dateOfBirthProblem(value: string, now = serverNow()): string | null {
  if (!value) return 'Enter your date of birth.';
  if (!isRealDate(value) || value < EARLIEST_DATE_OF_BIRTH) return 'Enter a valid date of birth.';
  if (value > latestDateOfBirth(now)) return 'You must be at least 18 years old to register.';
  return null;
}

/** The first problem the form can see before sending, or null. The server
 *  validates everything again. */
export function registrationProblem(values: Record<string, string>, agreed: boolean): string | null {
  if (!isPersonName(values.full_name ?? '')) return PERSON_NAME_PROBLEM;
  const birthProblem = dateOfBirthProblem(values.date_of_birth ?? '');
  if (birthProblem) return birthProblem;
  if ((values.password ?? '') !== (values.confirm_password ?? '')) return 'Passwords do not match.';
  if (!KENYA_COUNTIES.includes((values.county ?? '') as (typeof KENYA_COUNTIES)[number])) return 'Select your location.';
  if (!agreed) return 'You must agree to the Doctor legal terms and notices before submitting.';
  return null;
}

/** What to say when sending the application did not end well, the same as in the
 *  Care app; null leaves it to the usual message. Without an answer the account
 *  may be there: signing in finds out. */
export function registrationFailure(status: number, code: string, online: boolean): string | null {
  if (status === 409) return 'Those registration details are already in use. If they are yours, sign in.';
  if (code === 'CAPACITY_LIMIT_REACHED' || (status === 0 && !online)) return null;
  if (status === 0 || status >= 500) return 'We could not confirm this. Your account may already exist: try signing in.';
  return null;
}

type Accepted = { document_type: string; version: string };
/** The body sent to the BFF: backend fields plus `turnstile_token` (the BFF
 *  verifies and removes it, and rejects any other key), the county saved
 *  with the address as the Care app does, and every required document
 *  returned by GET /legal/documents. */
export function registrationBody(values: Record<string, string>, requiredDocuments: Accepted[]): Record<string, unknown> {
  const { confirm_password: _confirm, county, ...rest } = values;
  void _confirm;
  return {
    ...rest,
    email: String(rest.email ?? '').trim().toLowerCase(),
    experience_years: Number(rest.experience_years),
    qualifications: String(rest.qualifications ?? '').split(',').map(value => value.trim()).filter(Boolean),
    residential_address: `${String(rest.residential_address ?? '').trim()}, ${county}`,
    accepted_documents: requiredDocuments.map(doc => ({ type: doc.document_type, version: doc.version })),
  };
}
