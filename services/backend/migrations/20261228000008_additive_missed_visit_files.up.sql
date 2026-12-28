-- A doctor opens the prescriptions and patient uploads of a consultation until
-- 20 days after it ended (20261221000002). A missed consultation never ends,
-- so there the 20 days count from the end of the booked time (product owner,
-- 2026-12-28). Everything else stays as it was.
CREATE FUNCTION doctor_missed_files_open(p_appointment uuid) RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, public AS $$
    SELECT NOT EXISTS (
        SELECT 1 FROM public.appointments a
          JOIN public.doctor_schedule_slots s ON s.id = a.slot_id
         WHERE a.id = p_appointment AND a.missed_at IS NOT NULL
           AND a.status IN ('CONFIRMED', 'WAITING', 'IN_CONSULTATION')
           AND s.end_time + INTERVAL '20 days' <= CURRENT_TIMESTAMP)
$$;
REVOKE ALL ON FUNCTION doctor_missed_files_open(p_appointment uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION doctor_missed_files_open(uuid) TO hellodoctor_api;

CREATE POLICY prescriptions_missed_window ON prescriptions AS RESTRICTIVE FOR SELECT TO hellodoctor_api
    USING (current_setting('app.current_role', true) <> 'DOCTOR' OR doctor_missed_files_open(appointment_id));
CREATE POLICY intake_documents_missed_window ON prescription_intake_documents AS RESTRICTIVE FOR SELECT TO hellodoctor_api
    USING (current_setting('app.current_role', true) <> 'DOCTOR' OR doctor_missed_files_open(appointment_id));
