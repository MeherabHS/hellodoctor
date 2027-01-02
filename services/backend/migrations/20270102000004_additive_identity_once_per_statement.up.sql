-- Who is asking? These four rules called a function for every row they
-- looked at: a patient who opened their 21 visits asked that question about
-- 80 times, and it was most of the work (simulation of 2027-01-02: 17 ms of the
-- database for one patient). The answer is the same for the whole statement,
-- so it is now asked once: PostgreSQL keeps the result of a subquery that does
-- not depend on the row.
--
-- Who may see which row does not change: an Admin; the patient, or the patient
-- whose family member it is; the doctor of the visit. The test
-- `who_sees_which_visit_has_not_changed` compares both ways of asking, row by row.

-- The caller's own profile and those of their family members: every id for
-- which fn_patient_profile_owned_by_caller(id, caller) is true.
CREATE FUNCTION fn_current_patient_profile_ids()
RETURNS uuid[]
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, public AS $$
    WITH own AS (
        SELECT p.id FROM public.patient_profiles p
         WHERE p.user_id = NULLIF(current_setting('app.current_user_id', true), '')::uuid
    )
    SELECT COALESCE(array_agg(x.id), '{}') FROM (
        SELECT own.id FROM own
        UNION
        SELECT p.id FROM public.patient_profiles p JOIN own ON p.guardian_patient_id = own.id
    ) x
$$;
-- Like fn_current_doctor_profile_id, every role may call it: the rules below are
-- read for the background jobs too. It tells only what belongs to the caller.

ALTER POLICY appointments_access ON appointments
    USING (
        current_setting('app.current_role', true) = 'ADMIN'
        OR patient_id = ANY ((SELECT fn_current_patient_profile_ids())::uuid[])
        OR doctor_id = (SELECT fn_current_doctor_profile_id())
    );

ALTER POLICY chat_conversations_access ON chat_conversations
    USING (
        current_setting('app.current_role', true) = 'ADMIN'
        OR patient_id = ANY ((SELECT fn_current_patient_profile_ids())::uuid[])
        OR doctor_id = (SELECT fn_current_doctor_profile_id())
    );

ALTER POLICY chat_messages_access ON chat_messages
    USING (
        current_setting('app.current_role', true) = 'ADMIN'
        OR EXISTS (
            SELECT 1 FROM chat_conversations c
             WHERE c.id = chat_messages.conversation_id
               AND (c.patient_id = ANY ((SELECT fn_current_patient_profile_ids())::uuid[])
                    OR c.doctor_id = (SELECT fn_current_doctor_profile_id()))
        )
    );

ALTER POLICY consultation_sessions_access ON consultation_sessions
    USING (
        current_setting('app.current_role', true) = 'ADMIN'
        OR EXISTS (
            SELECT 1 FROM appointments a
             WHERE a.id = consultation_sessions.appointment_id
               AND (a.patient_id = ANY ((SELECT fn_current_patient_profile_ids())::uuid[])
                    OR a.doctor_id = (SELECT fn_current_doctor_profile_id()))
        )
    );
