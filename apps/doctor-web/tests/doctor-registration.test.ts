import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { KENYA_COUNTIES, REGISTRATION_FIELDS, dateOfBirthProblem, documentLabel, latestDateOfBirth, legalWebPagesFor, readableList, registrationBody, registrationFailure, registrationProblem } from '../src/lib/doctorRegistration.ts';

// The keys the BFF forwards for /api/auth/register (src/lib/server.ts); any
// other key is refused there with 422, so the body must never carry one.
const BFF_ALLOWED = ['full_name', 'license_number', 'phone_number', 'email', 'date_of_birth', 'password', 'primary_specialty', 'experience_years', 'current_hospital', 'qualifications', 'residential_address', 'accepted_documents', 'turnstile_token'];

const form = {
  full_name: 'Dr Amina Otieno', email: '  Amina@Example.TEST ', phone_number: '0712345678', date_of_birth: '1988-04-23',
  password: 'Str0ng!pass', confirm_password: 'Str0ng!pass', license_number: 'A12345',
  primary_specialty: 'Paediatrics', experience_years: '7', qualifications: 'MBChB, MMed , ',
  county: 'Kisumu', residential_address: ' Milimani Estate ', current_hospital: 'JOOTRH',
  turnstile_token: 'token',
};
const required = [
  { document_type: 'DOCTOR_TERMS', version: '2.0', title: 'x', body: 'x', required: true },
  { document_type: 'PRIVACY_NOTICE', version: '1.1', title: 'x', body: 'x', required: true },
];

test('fields follow the Care app sign-up order, with confirm password and county', () => {
  assert.deepEqual(REGISTRATION_FIELDS.map(f => f.name), [
    'full_name', 'email', 'phone_number', 'date_of_birth', 'password', 'confirm_password', 'license_number',
    'primary_specialty', 'experience_years', 'qualifications', 'county', 'residential_address', 'current_hospital',
  ]);
});

test('all 47 counties, no duplicates, Kisumu and Siaya included', () => {
  assert.equal(KENYA_COUNTIES.length, 47);
  assert.equal(new Set(KENYA_COUNTIES).size, 47);
  assert.ok(KENYA_COUNTIES.includes('Kisumu') && KENYA_COUNTIES.includes('Siaya'));
});

test('the body carries only keys the BFF forwards and folds the county into the address', () => {
  const body = registrationBody(form, required);
  assert.deepEqual(Object.keys(body).filter(key => !BFF_ALLOWED.includes(key)), []);
  assert.equal(body.residential_address, 'Milimani Estate, Kisumu');
  assert.equal(body.email, 'amina@example.test');
  assert.equal(body.date_of_birth, '1988-04-23');
  assert.equal(body.experience_years, 7);
  assert.deepEqual(body.qualifications, ['MBChB', 'MMed']);
  assert.equal(body.turnstile_token, 'token');
  assert.equal('confirm_password' in body, false);
  assert.equal('county' in body, false);
});

test('every required document is accepted with its server version', () => {
  assert.deepEqual(registrationBody(form, required).accepted_documents, [
    { type: 'DOCTOR_TERMS', version: '2.0' }, { type: 'PRIVACY_NOTICE', version: '1.1' },
  ]);
});

test('mismatched passwords, a missing county or no tick stop the form', () => {
  assert.equal(registrationProblem(form, true), null);
  assert.equal(registrationProblem({ ...form, confirm_password: 'other' }, true), 'Passwords do not match.');
  assert.equal(registrationProblem({ ...form, county: '' }, true), 'Select your location.');
  assert.equal(registrationProblem({ ...form, county: 'Atlantis' }, true), 'Select your location.');
  assert.match(registrationProblem(form, false) ?? '', /agree/);
});

test('the date of birth must be a real date of an adult', () => {
  const noon = Date.UTC(2026, 11, 26, 9);
  for (const [value, problem] of [
    ['', 'Enter your date of birth.'],
    ['23/04/1988', 'Enter a valid date of birth.'],
    ['1988-02-30', 'Enter a valid date of birth.'],
    ['1988-13-01', 'Enter a valid date of birth.'],
    ['1899-12-31', 'Enter a valid date of birth.'],
    ['2027-01-01', 'You must be at least 18 years old to register.'],
    ['2009-06-15', 'You must be at least 18 years old to register.'],
    ['2008-12-27', 'You must be at least 18 years old to register.'],
    ['2008-12-26', null],
    ['1988-04-23', null],
    ['1900-01-01', null],
  ] as const) assert.equal(dateOfBirthProblem(value, noon), problem, value);
  assert.equal(registrationProblem({ ...form, date_of_birth: '' }, true), 'Enter your date of birth.');
  const { date_of_birth: _none, ...without } = form; void _none;
  assert.equal(registrationProblem(without, true), 'Enter your date of birth.');
});

test('today is the date in Kenya, three hours ahead of UTC', () => {
  assert.equal(latestDateOfBirth(Date.UTC(2026, 11, 26, 20, 59)), '2008-12-26');
  assert.equal(latestDateOfBirth(Date.UTC(2026, 11, 26, 21, 0)), '2008-12-27');
});

test('29 February: an adult on 1 March, or on the day itself in a leap year', () => {
  assert.equal(dateOfBirthProblem('2008-02-29', Date.UTC(2026, 1, 28, 9)), 'You must be at least 18 years old to register.');
  assert.equal(dateOfBirthProblem('2008-02-29', Date.UTC(2026, 2, 1, 9)), null);
  // 18 years before 29 February 2028 there was none.
  assert.equal(latestDateOfBirth(Date.UTC(2028, 1, 29, 9)), '2010-02-28');
  assert.equal(dateOfBirthProblem('2010-03-01', Date.UTC(2028, 1, 29, 9)), 'You must be at least 18 years old to register.');
});

test('the field starts empty and the site forwards only a plain date', () => {
  const field = REGISTRATION_FIELDS.find(f => f.name === 'date_of_birth');
  assert.equal(field?.type, 'date');
  const form = readFileSync(new URL('../src/components/Auth.tsx', import.meta.url), 'utf8');
  const input = form.slice(form.indexOf('function BirthDateInput'), form.indexOf('export function Auth('));
  assert.match(input, /type="date"[^>]*required/);
  assert.doesNotMatch(input, /defaultValue|localStorage|sessionStorage/);
  const site = readFileSync(new URL('../src/lib/server.ts', import.meta.url), 'utf8');
  const register = site.slice(site.indexOf("if (action === 'register')"), site.indexOf("if (action === 'login')"));
  assert.match(register, /const allowed = \[[^\]]*'date_of_birth'/);
  const [, shape] = register.match(/date_of_birth !== 'string' \|\| !\/(.+?)\/\.test/) ?? [];
  assert.ok(shape, 'the date is checked before it is forwarded');
  for (const [value, ok] of [['1988-04-23', true], ['1988-04-23T00:00', false], ['23/04/1988', false], ['', false], ["1988-04-23'--", false]] as const) {
    assert.equal(new RegExp(shape).test(value), ok, value);
  }
});

test('one tick sentence names the documents like the Care app', () => {
  const labels = required.map(documentLabel);
  assert.equal(`I have read and agree to the ${readableList(labels)}.`, 'I have read and agree to the Doctor Terms of Service and Privacy Notice.');
  assert.equal(readableList(['A', 'B', 'C']), 'A, B and C');
  assert.equal(readableList(['A']), 'A');
  assert.equal(documentLabel({ document_type: 'NEW_DOC', title: 'Server title' }), 'Server title');
});

test('each Doctor document links its afyamkononi.app page', () => {
  assert.deepEqual(legalWebPagesFor('PRIVACY_NOTICE').map(p => p.url), ['https://afyamkononi.app/doctor-privacy', 'https://afyamkononi.app/data-retention']);
  assert.deepEqual(legalWebPagesFor('DOCTOR_TERMS').map(p => p.url), ['https://afyamkononi.app/doctor-terms']);
  assert.equal(legalWebPagesFor('MARKETING_COMMUNICATIONS').length, 0);
});

test('an application whose answer was lost points to signing in', () => {
  const unsure = 'We could not confirm this. Your account may already exist: try signing in.';
  assert.equal(registrationFailure(0, 'NETWORK_UNAVAILABLE', true), unsure);
  assert.equal(registrationFailure(503, 'BACKEND_UNAVAILABLE', true), unsure);
  assert.equal(registrationFailure(502, 'RESPONSE_INVALID', true), unsure);
  assert.match(registrationFailure(409, 'CONFLICT', true) ?? '', /already in use.*sign in/);
  // These never made an account, so the usual message stays.
  assert.equal(registrationFailure(0, 'NETWORK_UNAVAILABLE', false), null);
  assert.equal(registrationFailure(503, 'CAPACITY_LIMIT_REACHED', true), null);
  assert.equal(registrationFailure(422, 'VALIDATION_ERROR', true), null);
  assert.equal(registrationFailure(429, 'RATE_LIMITED', true), null);
});
