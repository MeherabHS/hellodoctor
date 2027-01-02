ALTER POLICY appointments_access ON appointments
    USING (
        current_setting('app.current_role', true) = ANY (ARRAY['ADMIN','ADMIN','ADMIN','ADMIN','ADMIN'])
        OR fn_patient_profile_owned_by_caller(patient_id, NULLIF(current_setting('app.current_user_id', true), '')::uuid)
        OR doctor_id = fn_current_doctor_profile_id()
    );

ALTER POLICY chat_conversations_access ON chat_conversations
    USING (
        current_setting('app.current_role', true) = ANY (ARRAY['ADMIN','ADMIN','ADMIN','ADMIN','ADMIN'])
        OR fn_patient_profile_owned_by_caller(patient_id, NULLIF(current_setting('app.current_user_id', true), '')::uuid)
        OR doctor_id = fn_current_doctor_profile_id()
    );

ALTER POLICY chat_messages_access ON chat_messages
    USING (
        current_setting('app.current_role', true) = ANY (ARRAY['ADMIN','ADMIN','ADMIN','ADMIN','ADMIN'])
        OR EXISTS (
            SELECT 1 FROM chat_conversations c WHERE c.id = chat_messages.conversation_id
                AND (
                    fn_patient_profile_owned_by_caller(c.patient_id, NULLIF(current_setting('app.current_user_id', true), '')::uuid)
                    OR c.doctor_id = fn_current_doctor_profile_id()
                )
        )
    );

ALTER POLICY consultation_sessions_access ON consultation_sessions
    USING (
        current_setting('app.current_role', true) = ANY (ARRAY['ADMIN','ADMIN','ADMIN','ADMIN','ADMIN'])
        OR EXISTS (
            SELECT 1 FROM appointments a WHERE a.id = consultation_sessions.appointment_id
                AND (
                    fn_patient_profile_owned_by_caller(a.patient_id, NULLIF(current_setting('app.current_user_id', true), '')::uuid)
                    OR a.doctor_id = fn_current_doctor_profile_id()
                )
        )
    );

DROP FUNCTION fn_current_patient_profile_ids();
