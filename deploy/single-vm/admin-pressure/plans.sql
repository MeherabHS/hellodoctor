-- How the database carries out the statements that cost most in pressure.py,
-- printed before the situations are played. Changes nothing.
\set ON_ERROR_STOP 1
LOAD 'auto_explain';
SET auto_explain.log_min_duration = 20;
SET auto_explain.log_analyze = on;
SET auto_explain.log_timing = on;
SET auto_explain.log_nested_statements = on;
SET client_min_messages = log;
SET statement_timeout = '60s';

\echo == The visits of one patient, as the app reads them
SELECT user_id AS patient, id AS profile FROM patient_profiles
 WHERE user_id = (SELECT id FROM users WHERE role = 'PATIENT' AND is_active ORDER BY phone_number LIMIT 1) \gset
BEGIN;
SELECT set_config('app.current_user_id', :'patient', true), set_config('app.current_role', 'PATIENT', true),
       set_config('app.current_patient_id', :'profile', true), set_config('app.current_doctor_id', '', true) \g /dev/null
SET LOCAL ROLE hellodoctor_api;
EXPLAIN (ANALYZE, BUFFERS)
SELECT a.id, s.start_time, d.full_name, c.expires_at, cs.status
  FROM appointments a
  JOIN doctor_schedule_slots s ON s.id = a.slot_id
  JOIN LATERAL (SELECT * FROM doctor_public_directory x WHERE x.id = a.doctor_id LIMIT 1) d ON true
  LEFT JOIN chat_conversations c ON c.appointment_id = a.id
  LEFT JOIN consultation_sessions cs ON cs.appointment_id = a.id
 WHERE a.patient_id = :'profile'
 ORDER BY s.start_time DESC LIMIT 50;
ROLLBACK;

BEGIN;
SELECT set_config('app.current_role', 'ADMIN', true) \g /dev/null
\echo == The results of 30 days
SELECT length(fn_admin_programme_results(now() - interval '30 days', now())::text) AS letters;
\echo == The results since the beginning
SELECT length(fn_admin_programme_results('-infinity', now())::text) AS letters;
\echo == The months
SELECT count(*) AS months FROM fn_admin_programme_months('-infinity', now());
\echo == All Peer Navigators
SELECT count(*) AS peers FROM fn_admin_peer_sessions(30);
\echo == The job that marks missed sessions
SELECT * FROM fn_mark_missed_sessions(make_interval(mins => 60));
ROLLBACK;
