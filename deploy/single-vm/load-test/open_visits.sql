-- Visits that are open during the load test, so that chats, calls and peer
-- chats are really used: the invented people of
-- services/backend/scripts/seed_capacity_*.sql have free times from tomorrow
-- on only. The load program books the earliest times first, so each of its
-- first :visits patients gets one of these.
--
-- A visit can be joined from 15 minutes before its start until an hour after
-- its end: from the first moment of the test to its last.
BEGIN;

INSERT INTO users (phone_number, email, password_hash, role, preferred_language, is_active, is_verified, created_at, updated_at)
SELECT '+25471' || lpad((1000 + n)::text, 7, '0'), 'open.doctor.' || n || '@example.invalid', NULL,
       'DOCTOR', 'en', TRUE, TRUE, now() - interval '60 days', now()
FROM generate_series(1, :visits) AS n;

INSERT INTO doctor_profiles (user_id, full_name, license_number, license_authority, license_country,
    primary_specialty, experience_years, current_hospital, qualifications, residential_address, verified_phone,
    is_on_duty, is_verified, professional_verification_status, created_at, updated_at)
SELECT id, 'Dr. Open Visit ' || right(phone_number, 4), 'SYNTH-KE-CAP-' || right(phone_number, 6), 'KMPDC', 'KE',
       'General Medicine', 8, 'Load Test Hospital', ARRAY['MBBS'], 'Synthetic Nairobi, Kenya', phone_number,
       TRUE, TRUE, 'VERIFIED', now() - interval '60 days', now()
FROM users WHERE phone_number LIKE '+254710001%';

INSERT INTO doctor_schedule_slots (doctor_id, start_time, end_time, status)
SELECT id, now() + interval '14 minutes', now() + interval '29 minutes', 'AVAILABLE'
FROM doctor_profiles WHERE license_number LIKE 'SYNTH-KE-CAP-001%';

INSERT INTO users (phone_number, email, password_hash, role, preferred_language, is_active, is_verified, created_at, updated_at)
SELECT '+25476' || lpad((1000 + n)::text, 7, '0'), 'open.peer.' || n || '@example.invalid', NULL,
       'PEER', 'en', TRUE, TRUE, now() - interval '60 days', now()
FROM generate_series(1, :visits) AS n;

INSERT INTO peer_profiles (user_id, full_name, county, approval_status, reviewed_at, created_at, updated_at)
SELECT id, 'Open Peer ' || right(phone_number, 4), 'Nairobi', 'APPROVED',
       now() - interval '59 days', now() - interval '60 days', now()
FROM users WHERE phone_number LIKE '+254760001%';

-- Longer than the usual ten minutes, so that no session ends during the test.
INSERT INTO peer_slots (peer_id, start_time, end_time)
SELECT p.id, now() + interval '14 minutes', now() + interval '104 minutes'
FROM peer_profiles p JOIN users u ON u.id = p.user_id WHERE u.phone_number LIKE '+254760001%';

COMMIT;
ANALYZE;
