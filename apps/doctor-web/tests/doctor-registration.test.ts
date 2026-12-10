import test from 'node:test';
import assert from 'node:assert/strict';
import { KENYA_COUNTIES, REGISTRATION_FIELDS, documentLabel, legalWebPagesFor, readableList, registrationBody, registrationProblem } from '../src/lib/doctorRegistration.ts';

// The keys the BFF forwards for /api/auth/register (src/lib/server.ts); any
// other key is refused there with 422, so the body must never carry one.
const BFF_ALLOWED = ['full_name', 'license_number', 'phone_number', 'email', 'password', 'primary_specialty', 'experience_years', 'current_hospital', 'qualifications', 'residential_address', 'accepted_documents', 'turnstile_token'];

const form = {
  full_name: 'Dr Amina Otieno', email: '  Amina@Example.TEST ', phone_number: '0712345678',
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
    'full_name', 'email', 'phone_number', 'password', 'confirm_password', 'license_number',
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
