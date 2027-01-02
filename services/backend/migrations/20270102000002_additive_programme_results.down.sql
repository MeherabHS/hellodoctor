DROP FUNCTION fn_admin_programme_months(timestamptz, timestamptz);
DROP FUNCTION fn_admin_programme_results(timestamptz, timestamptz);
DROP VIEW programme_patients;
DROP VIEW programme_visits;
DROP FUNCTION peer_session_took_place(uuid, uuid, uuid);
DROP FUNCTION doctor_visit_took_place(uuid, uuid);
DROP INDEX idx_peer_requests_patient_id;
DROP INDEX idx_peer_requests_slot_id;
DROP INDEX idx_peer_slots_start_time;
