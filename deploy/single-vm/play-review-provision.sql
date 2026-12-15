-- Provision the three Google Play review accounts (docs/PLAY_REVIEW_ACCESS.md).
--
-- Run by `play-review.sh provision` (and by the API test suite) as the
-- database owner, with psql variables:
--   patient_email doctor_email peer_email      lower-case addresses
--   patient_phone doctor_phone peer_phone      +254 and 9 digits
--   patient_hash  doctor_hash  peer_hash       Argon2id PHC strings
--
-- One transaction; any failure leaves the database unchanged.
-- * Insert only: refuses if any email, phone or the licence number exists.
-- * Rows are written as hellodoctor_auth_worker with the same per-user
--   session settings as app sign-up, so RLS and the sign-up triggers apply
--   (guard_professional_verification, guard_doctor_self_registration,
--   profile/role identity guards, guard_legal_acceptance_current).
-- * Each account accepts the current legal documents its role requires,
--   with hashes taken from legal_documents by the trigger.
-- * The doctor stays PENDING professional verification and the Peer Navigator
--   stays PENDING approval: Admin Web approves them.
-- * users.is_play_review is set by the owner inside the same transaction
--   (the API role cannot read or write that column), so no account ever
--   exists outside the review group.

\set ON_ERROR_STOP on

BEGIN;

CREATE TEMP TABLE review_accounts (
    role      text PRIMARY KEY,
    id        uuid NOT NULL DEFAULT gen_random_uuid(),
    email     text NOT NULL,
    phone     text NOT NULL,
    hash      text NOT NULL,
    full_name text NOT NULL
) ON COMMIT DROP;

INSERT INTO review_accounts (role, email, phone, hash, full_name) VALUES
    ('PATIENT', lower(btrim(:'patient_email')), btrim(:'patient_phone'), :'patient_hash',
     'Demo Patient (Google Play review)'),
    ('DOCTOR',  lower(btrim(:'doctor_email')),  btrim(:'doctor_phone'),  :'doctor_hash',
     'Demo Doctor (Google Play review)'),
    ('PEER',    lower(btrim(:'peer_email')),    btrim(:'peer_phone'),    :'peer_hash',
     'Demo Peer Navigator (Google Play review)');

GRANT SELECT ON review_accounts TO hellodoctor_auth_worker;

DO $checks$
DECLARE
    clash text;
BEGIN
    IF NOT EXISTS (SELECT 1 FROM information_schema.columns
                    WHERE table_name = 'users' AND column_name = 'is_play_review') THEN
        RAISE EXCEPTION 'Migration 20261222000027 is not applied: deploy the backend first.';
    END IF;
    IF EXISTS (SELECT 1 FROM review_accounts
                WHERE email !~ '^[a-z0-9._%+-]+@[a-z0-9.-]+\.[a-z]+$') THEN
        RAISE EXCEPTION 'Every review account needs a valid email address.';
    END IF;
    IF EXISTS (SELECT 1 FROM review_accounts WHERE phone !~ '^\+254[0-9]{9}$') THEN
        RAISE EXCEPTION 'Phone numbers must be +254 followed by 9 digits.';
    END IF;
    IF EXISTS (SELECT 1 FROM review_accounts WHERE hash !~ '^\$argon2id\$v=19\$m=19456,t=2,p=1\$') THEN
        RAISE EXCEPTION 'Password hashes must be Argon2id v19 m=19456 t=2 p=1, as the backend makes them.';
    END IF;
    IF (SELECT count(DISTINCT email) FROM review_accounts) <> 3
       OR (SELECT count(DISTINCT phone) FROM review_accounts) <> 3 THEN
        RAISE EXCEPTION 'The three review accounts need three different emails and phone numbers.';
    END IF;

    SELECT string_agg(r.role || ' ' || r.email, ', ') INTO clash
      FROM review_accounts r
     WHERE EXISTS (SELECT 1 FROM users u WHERE lower(u.email) = r.email);
    IF clash IS NOT NULL THEN
        RAISE EXCEPTION 'Not created, nothing changed: an account already uses %.', clash;
    END IF;
    SELECT string_agg(r.role || ' ' || r.phone, ', ') INTO clash
      FROM review_accounts r
     WHERE EXISTS (SELECT 1 FROM users u WHERE u.phone_number = r.phone);
    IF clash IS NOT NULL THEN
        RAISE EXCEPTION 'Not created, nothing changed: an account already uses phone %.', clash;
    END IF;
    IF EXISTS (SELECT 1 FROM doctor_profiles WHERE license_number = 'GPLAY-REVIEW-DEMO') THEN
        RAISE EXCEPTION 'Not created, nothing changed: the demo licence GPLAY-REVIEW-DEMO already exists.';
    END IF;

    IF (SELECT count(*) FROM legal_documents WHERE is_current AND document_type::text IN
            ('PATIENT_DATA_SHARING_CONSENT', 'PATIENT_TERMS', 'PATIENT_PRIVACY_NOTICE')) <> 3
       OR (SELECT count(*) FROM legal_documents WHERE is_current AND document_type::text IN
            ('PEER_TERMS', 'PEER_PRIVACY_NOTICE', 'PEER_CONDUCT_SAFEGUARDING')) <> 3
       OR NOT EXISTS (SELECT 1 FROM legal_documents WHERE is_current AND required) THEN
        RAISE EXCEPTION 'The current legal documents are not configured.';
    END IF;
END
$checks$;

-- Everything below runs as the sign-up role, like the backend.
SET LOCAL ROLE hellodoctor_auth_worker;

-- Patient (sign-up: verified email, profile with address, three documents).
DO $ctx$ BEGIN
    PERFORM set_config('app.current_user_id', (SELECT id::text FROM review_accounts WHERE role = 'PATIENT'), true);
    PERFORM set_config('app.current_role', 'PATIENT', true);
END $ctx$;
INSERT INTO users (id, phone_number, email, password_hash, role, preferred_language,
                   is_active, is_verified, created_at, updated_at, deleted_at)
SELECT id, phone, email, hash, 'PATIENT', 'en', true, true, now(), now(), NULL
  FROM review_accounts WHERE role = 'PATIENT';
INSERT INTO patient_profiles (id, user_id, full_name, date_of_birth, gender,
                              created_at, updated_at, residential_address)
SELECT gen_random_uuid(), id, full_name, DATE '1995-01-15', 'FEMALE', now(), now(),
       'Kisumu, Kenya (demo account)'
  FROM review_accounts WHERE role = 'PATIENT';
INSERT INTO legal_acceptances (id, user_id, document_type, document_version, document_hash,
                               accepted_at, request_id, session_id, ip_hash, app_version,
                               platform, locale, created_at)
SELECT gen_random_uuid(), a.id, d.document_type, d.version, d.document_hash,
       now(), NULL, NULL, NULL, NULL, NULL, NULL, now()
  FROM review_accounts a
  JOIN legal_documents d ON d.is_current AND d.document_type::text IN
       ('PATIENT_DATA_SHARING_CONSENT', 'PATIENT_TERMS', 'PATIENT_PRIVACY_NOTICE')
 WHERE a.role = 'PATIENT';

-- Doctor (sign-up: unverified, PENDING professional verification, every
-- current required document).
DO $ctx$ BEGIN
    PERFORM set_config('app.current_user_id', (SELECT id::text FROM review_accounts WHERE role = 'DOCTOR'), true);
    PERFORM set_config('app.current_role', 'DOCTOR', true);
END $ctx$;
INSERT INTO users (id, phone_number, email, password_hash, role, preferred_language,
                   is_active, is_verified, created_at, updated_at, deleted_at)
SELECT id, phone, email, hash, 'DOCTOR', 'en', true, false, now(), now(), NULL
  FROM review_accounts WHERE role = 'DOCTOR';
INSERT INTO doctor_profiles (id, user_id, full_name, license_number, license_authority,
                             license_country, primary_specialty, experience_years,
                             current_hospital, qualifications, residential_address,
                             verified_phone, is_on_duty, is_verified,
                             professional_verification_status,
                             professional_verification_reviewed_at,
                             professional_verification_reviewed_by,
                             professional_verification_note, created_at, updated_at, deleted_at)
SELECT gen_random_uuid(), id, full_name, 'GPLAY-REVIEW-DEMO', 'KMPDC', 'KE',
       'General Practice', 5, 'AfyaMkononi demo clinic (Google Play review)',
       ARRAY['Demo account for Google Play review: not a real practitioner'],
       'Kisumu, Kenya (demo account)', phone, false, false, 'PENDING',
       NULL, NULL, NULL, now(), now(), NULL
  FROM review_accounts WHERE role = 'DOCTOR';
INSERT INTO legal_acceptances (id, user_id, document_type, document_version, document_hash,
                               accepted_at, request_id, session_id, ip_hash, app_version,
                               platform, locale, created_at)
SELECT gen_random_uuid(), a.id, d.document_type, d.version, d.document_hash,
       now(), NULL, NULL, NULL, NULL, NULL, NULL, now()
  FROM review_accounts a
  JOIN legal_documents d ON d.is_current AND d.required
 WHERE a.role = 'DOCTOR';

-- Peer Navigator (sign-up: unverified, PENDING approval, three documents).
DO $ctx$ BEGIN
    PERFORM set_config('app.current_user_id', (SELECT id::text FROM review_accounts WHERE role = 'PEER'), true);
    PERFORM set_config('app.current_role', 'PEER', true);
END $ctx$;
INSERT INTO users (id, phone_number, email, password_hash, role, preferred_language,
                   is_active, is_verified, created_at, updated_at, deleted_at)
SELECT id, phone, email, hash, 'PEER', 'en', true, false, now(), now(), NULL
  FROM review_accounts WHERE role = 'PEER';
INSERT INTO peer_profiles (id, user_id, full_name, county, organization, created_at, updated_at)
SELECT gen_random_uuid(), id, full_name, 'Kisumu', 'AfyaMkononi demo (Google Play review)',
       now(), now()
  FROM review_accounts WHERE role = 'PEER';
INSERT INTO legal_acceptances (id, user_id, document_type, document_version, document_hash,
                               accepted_at, request_id, session_id, ip_hash, app_version,
                               platform, locale, created_at)
SELECT gen_random_uuid(), a.id, d.document_type, d.version, d.document_hash,
       now(), NULL, NULL, NULL, NULL, NULL, NULL, now()
  FROM review_accounts a
  JOIN legal_documents d ON d.is_current AND d.document_type::text IN
       ('PEER_TERMS', 'PEER_PRIVACY_NOTICE', 'PEER_CONDUCT_SAFEGUARDING')
 WHERE a.role = 'PEER';

-- One audit row per account (contact details stay out of it).
INSERT INTO audit_events (id, actor_id, actor_role, action, resource_type, resource_id,
                          result, reason, created_at)
SELECT gen_random_uuid(), id, role::user_role_enum, 'PLAY_REVIEW_ACCOUNT_PROVISIONED', 'USER', id,
       'SUCCESS',
       CASE role WHEN 'PATIENT' THEN 'Google Play review account created by an operator.'
                 ELSE 'Google Play review account created by an operator; awaiting Admin approval.' END,
       now()
  FROM review_accounts;

RESET ROLE;

-- The review flag, as owner, in the same transaction.
UPDATE users SET is_play_review = true WHERE id IN (SELECT id FROM review_accounts);

DO $verify$
BEGIN
    IF (SELECT count(*) FROM users u JOIN review_accounts r ON r.id = u.id
         WHERE u.is_play_review AND u.role::text = r.role) <> 3 THEN
        RAISE EXCEPTION 'Verification failed: the three review accounts were not created as expected.';
    END IF;
    IF (SELECT count(*) FROM legal_acceptances l JOIN review_accounts r ON r.id = l.user_id
         WHERE r.role IN ('PATIENT', 'PEER')) <> 6 THEN
        RAISE EXCEPTION 'Verification failed: legal acceptances are missing.';
    END IF;
END
$verify$;

SELECT r.role, u.email, u.is_active, u.is_verified, u.is_play_review,
       COALESCE(d.professional_verification_status::text, p.approval_status, '-') AS approval,
       (SELECT count(*) FROM legal_acceptances l WHERE l.user_id = u.id) AS documents_accepted
  FROM review_accounts r
  JOIN users u ON u.id = r.id
  LEFT JOIN doctor_profiles d ON d.user_id = u.id
  LEFT JOIN peer_profiles p ON p.user_id = u.id
 ORDER BY r.role;

COMMIT;
