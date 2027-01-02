-- Ten months of an invented programme on top of services/backend/scripts/
-- seed_capacity_*.sql: 500 Peer Navigators, about 300 doctors, 100,000 doctor
-- visits, 80,000 peer sessions, about 50,000 referrals, 300,000 lines in the
-- Activity Log and 20,000 answered questions. Every person is invented.
-- For GitHub's throwaway machine only (run.sh).
BEGIN;
-- History is written as it is, without the rules for new bookings.
SET LOCAL session_replication_role = replica;

CREATE TEMP TABLE names AS
SELECT row_number() OVER (ORDER BY md5(a || b)) AS n, a || ' ' || b AS name
  FROM unnest(ARRAY['Achieng','Brian','Faith','Joy','Kevin','Mercy','Akinyi','Otieno','Wanjiku','Kamau','Njeri','Mutua','Atieno','Omondi','Chebet','Kiprop','Wambui','Odhiambo','Nekesa','Barasa','Moraa','Ochieng','Zainab','Hassan','Lilian','Dennis','Esther','Collins','Purity','Victor']) a,
       unnest(ARRAY['Odhiambo','Otieno','Wanjiku','Achieng','Mutua','Atieno','Kamau','Njoroge','Wafula','Cheruiyot','Owino','Maina','Kariuki','Auma','Okoth','Mwangi','Kiptoo','Barasa','Nyambura','Ouma']) b
 WHERE a <> b;
CREATE FUNCTION pg_temp.name(bigint) RETURNS text LANGUAGE sql AS
  'SELECT name FROM names WHERE n = 1 + $1 % (SELECT count(*) FROM names)';

CREATE TEMP TABLE patients AS
SELECT id, user_id, row_number() OVER (ORDER BY id) - 1 AS n FROM patient_profiles WHERE user_id IS NOT NULL;
CREATE UNIQUE INDEX ON patients (n);
CREATE TEMP TABLE new_names AS SELECT id, pg_temp.name(n) AS name FROM patients;
UPDATE patient_profiles p SET full_name = x.name FROM new_names x WHERE x.id = p.id;

INSERT INTO users (phone_number, email, password_hash, role, preferred_language, is_active, is_verified, created_at, updated_at)
SELECT '+25471' || lpad((5000 + n)::text, 7, '0'), 'pressure.doctor.' || n || '@example.invalid', NULL,
       'DOCTOR', 'en', TRUE, TRUE, now() - interval '300 days', now()
  FROM generate_series(1, 260) AS n;
INSERT INTO doctor_profiles (user_id, full_name, license_number, license_authority, license_country,
    primary_specialty, experience_years, current_hospital, qualifications, residential_address, verified_phone,
    is_on_duty, is_verified, professional_verification_status, created_at, updated_at)
SELECT id, 'Dr. ' || pg_temp.name(right(phone_number, 4)::int), 'SYNTH-KE-PRS-' || right(phone_number, 6), 'KMPDC', 'KE',
       (ARRAY['General Medicine','HIV Care','Mental Health','Gynaecology'])[1 + right(phone_number, 4)::int % 4],
       8, 'Load Test Hospital', ARRAY['MBBS'], 'Synthetic Nairobi, Kenya', phone_number,
       right(phone_number, 4)::int % 3 = 0, TRUE, 'VERIFIED', now() - interval '300 days', now()
  FROM users WHERE phone_number LIKE '+254710005%';

INSERT INTO users (phone_number, email, password_hash, role, preferred_language, is_active, is_verified, created_at, updated_at)
SELECT '+25476' || lpad((5000 + n)::text, 7, '0'), 'pressure.peer.' || n || '@example.invalid', NULL,
       'PEER', 'en', TRUE, TRUE, now() - interval '300 days', now()
  FROM generate_series(1, 540) AS n;
INSERT INTO peer_profiles (user_id, full_name, county, organization, approval_status, reviewed_at, created_at, updated_at)
SELECT id, pg_temp.name(7 * right(phone_number, 4)::int), (ARRAY['Kisumu','Nairobi'])[1 + right(phone_number, 4)::int % 2],
       'Synthetic Youth Group', CASE WHEN right(phone_number, 4)::int % 8 = 0 THEN 'PENDING' ELSE 'APPROVED' END,
       CASE WHEN right(phone_number, 4)::int % 8 = 0 THEN NULL ELSE now() - interval '299 days' END,
       now() - interval '300 days', now()
  FROM users WHERE phone_number LIKE '+254760005%';

INSERT INTO users (phone_number, email, password_hash, role, admin_level, preferred_language, is_active, is_verified, created_at, updated_at)
SELECT '+25474' || lpad((5000 + n)::text, 7, '0'), 'pressure.admin.' || n || '@example.invalid', NULL,
       'ADMIN', 'FOUNDING', 'en', TRUE, TRUE, now() - interval '300 days', now()
  FROM generate_series(1, 20) AS n;

-- Doctor visits: every doctor one every 20 hours, each patient about ten.
CREATE TEMP TABLE visits AS
SELECT gen_random_uuid() AS id, gen_random_uuid() AS slot_id, d.id AS doctor_id, p.id AS patient_id,
       x.n, x.start_time, x.start_time - interval '2 days' AS asked, abs(hashtext('v' || x.n)) % 100 AS r
  FROM (SELECT d, i, (i * 260 + d) AS n, date_trunc('hour', now()) - i * interval '20 hours' AS start_time
          FROM generate_series(0, 259) AS d, generate_series(1, 385) AS i) x
  JOIN (SELECT id, row_number() OVER (ORDER BY created_at, id) - 1 AS n FROM doctor_profiles
         WHERE license_number LIKE 'SYNTH-KE-PRS-%') d ON d.n = x.d
  JOIN patients p ON p.n = (x.n::bigint * 7919) % (SELECT count(*) FROM patients);
INSERT INTO doctor_schedule_slots (id, doctor_id, start_time, end_time, status, created_at)
SELECT slot_id, doctor_id, start_time + interval '11 minutes', start_time + interval '26 minutes', 'BOOKED', asked FROM visits;
INSERT INTO appointments (id, appointment_number, patient_id, doctor_id, slot_id, slot_period, modality, status,
    clinical_outcome, completed_at, missed_at, created_at, updated_at)
SELECT id, 'PRS-' || n, patient_id, doctor_id, slot_id, tstzrange(start_time + interval '11 minutes', start_time + interval '26 minutes', '[)'),
       (ARRAY['VIDEO','CHAT'])[1 + n % 2]::modality_enum,
       (CASE WHEN r < 74 THEN 'COMPLETED' WHEN r < 76 THEN 'PREMATURE_TERMINATION' WHEN r < 88 THEN 'CONFIRMED' ELSE 'CANCELLED' END)::appointment_status_enum,
       CASE WHEN r < 74 THEN 'COMPLETED_NO_RX' END, CASE WHEN r < 76 THEN start_time + interval '30 minutes' END,
       CASE WHEN r BETWEEN 76 AND 87 THEN start_time + interval '90 minutes' END, asked, start_time
  FROM visits;
CREATE INDEX ON visits (patient_id, asked);
ANALYZE visits;

-- Peer sessions: every peer one every 42 hours, most of them with a referral.
CREATE TEMP TABLE sessions AS
SELECT gen_random_uuid() AS id, gen_random_uuid() AS slot_id, gen_random_uuid() AS chat_id, e.id AS peer_id, e.user_id AS peer_user_id,
       p.id AS patient_id, p.user_id AS patient_user_id, x.n, x.start_time, abs(hashtext('s' || x.n)) % 100 AS r
  FROM (SELECT e, i, (i * 500 + e) AS n, date_trunc('hour', now()) - i * interval '42 hours' AS start_time
          FROM generate_series(0, 499) AS e, generate_series(1, 160) AS i) x
  JOIN (SELECT id, user_id, row_number() OVER (ORDER BY created_at, id) - 1 AS n
          FROM peer_profiles WHERE approval_status = 'APPROVED') e ON e.n = x.e
  JOIN patients p ON p.n = (x.n::bigint * 6007) % (SELECT count(*) FROM patients);
INSERT INTO peer_slots (id, peer_id, start_time, end_time, status, created_at)
SELECT slot_id, peer_id, start_time, start_time + interval '10 minutes', 'BOOKED', start_time - interval '3 days' FROM sessions;
INSERT INTO peer_requests (id, patient_id, patient_user_id, peer_id, peer_user_id, slot_id, support_type, topic,
    patient_display_name, status, created_at, decided_at, completed_at, missed_at)
SELECT id, patient_id, patient_user_id, peer_id, peer_user_id, slot_id, (ARRAY['CHAT','CALL'])[1 + n % 2], 'Synthetic topic', 'Synthetic P.',
       CASE WHEN r < 78 THEN 'COMPLETED' WHEN r < 88 THEN 'ACCEPTED' WHEN r < 94 THEN 'DECLINED' ELSE 'CANCELLED' END,
       start_time - interval '2 days', start_time - interval '1 day', CASE WHEN r < 78 THEN start_time + interval '10 minutes' END,
       CASE WHEN r BETWEEN 78 AND 87 THEN start_time + interval '70 minutes' END
  FROM sessions;
INSERT INTO peer_conversations (id, request_id, patient_user_id, peer_user_id, created_at, last_message_at)
SELECT chat_id, id, patient_user_id, peer_user_id, start_time, start_time + interval '4 minutes' FROM sessions WHERE r < 78;
INSERT INTO peer_messages (conversation_id, sender_id, content, is_read, sent_at)
SELECT chat_id, CASE WHEN m % 2 = 0 THEN patient_user_id ELSE peer_user_id END, 'Synthetic message ' || m, TRUE, start_time + m * interval '1 minute'
  FROM sessions, generate_series(1, 4) AS m WHERE r < 78;
INSERT INTO peer_referrals (request_id, peer_id, peer_user_id, patient_id, patient_user_id, doctor_id, reason, created_at)
SELECT s.id, s.peer_id, s.peer_user_id, s.patient_id, s.patient_user_id,
       COALESCE(v.doctor_id, (SELECT id FROM doctor_profiles ORDER BY id LIMIT 1)), 'Synthetic reason', s.start_time + interval '8 minutes'
  FROM sessions s
  LEFT JOIN LATERAL (SELECT doctor_id FROM visits v WHERE v.patient_id = s.patient_id AND v.asked >= s.start_time + interval '8 minutes'
                      ORDER BY v.asked LIMIT 1) v ON true
 WHERE s.r < 64;

-- The Activity Log, with one action that is hardly ever there.
INSERT INTO audit_events (actor_id, actor_role, action, resource_type, resource_id, created_at)
SELECT p.user_id, 'PATIENT', CASE WHEN k % 60000 = 0 THEN 'PRESSURE_RARE' ELSE 'PRESSURE_' || (ARRAY['SIGN_IN','VISIT_BOOKED','RECORD_VIEWED','CHAT_OPENED','FILE_ADDED'])[1 + k % 5] END,
       (ARRAY['USER','APPOINTMENT','PATIENT_PROFILE'])[1 + k % 3], p.id, now() - k * interval '80 seconds'
  FROM generate_series(1, 300000) AS k JOIN patients p ON p.n = (k::bigint * 7919) % (SELECT count(*) FROM patients);

CREATE TEMP TABLE questions AS
SELECT gen_random_uuid() AS id, n, now() - n * interval '20 minutes' AS at FROM generate_series(1, 20000) AS n;
INSERT INTO health_questions (id, question_text, category, status, created_at, updated_at)
SELECT id, 'Synthetic question ' || n || ' ' || repeat('about staying healthy ', 8), 'General', 'ANSWERED', at, at FROM questions;
INSERT INTO health_answers (id, question_id, doctor_id, answer_text, created_at, updated_at)
SELECT gen_random_uuid(), q.id, d.id, 'Synthetic answer ' || q.n || ' ' || repeat('drink water and rest ', 20), q.at, q.at
  FROM questions q JOIN (SELECT id, row_number() OVER (ORDER BY id) - 1 AS n FROM doctor_profiles) d ON d.n = q.n % 200;

-- Signed in, without the sign-in itself.
INSERT INTO auth_sessions (id, user_id, token_family_id, refresh_token_hash, created_at, last_used_at, expires_at)
SELECT gen_random_uuid(), id, id, 'pressure-' || id, now(), now(), now() + interval '1 day' FROM users WHERE is_active
ON CONFLICT DO NOTHING;
COMMIT;

SELECT (SELECT count(*) FROM patient_profiles) AS patients, (SELECT count(*) FROM doctor_profiles) AS doctors,
       (SELECT count(*) FROM peer_profiles) AS peers, (SELECT count(*) FROM appointments) AS visits,
       (SELECT count(*) FROM peer_requests) AS peer_sessions, (SELECT count(*) FROM peer_referrals) AS referrals;
