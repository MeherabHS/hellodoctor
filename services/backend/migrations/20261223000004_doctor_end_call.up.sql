-- Product owner decision (2026-12-23), following bug audit backend services
-- S-1: the Doctor's End call ends a video consultation normally. After it an
-- empty room starts no grace period and is never flagged as interrupted, so
-- the close-out can be recorded any time. A dropped call (nobody pressed End
-- call) keeps the 180 s rejoin window and the review. The Doctor rejoining
-- reopens the call (the presence update clears call_ended_at).

ALTER TABLE consultation_sessions ADD COLUMN call_ended_at TIMESTAMPTZ;

CREATE OR REPLACE FUNCTION doctor_end_call(p_appointment UUID)
RETURNS TEXT LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public AS $$
DECLARE actor UUID := NULLIF(current_setting('app.current_user_id',true),'')::uuid;
        session_row consultation_sessions%ROWTYPE;
BEGIN
    IF current_setting('app.current_role',true) <> 'DOCTOR' OR actor IS NULL THEN RETURN 'FORBIDDEN'; END IF;
    IF NOT EXISTS(SELECT 1 FROM appointments a JOIN doctor_profiles d ON d.id=a.doctor_id
                   WHERE a.id=p_appointment AND d.user_id=actor) THEN RETURN 'NOT_FOUND'; END IF;
    SELECT * INTO session_row FROM consultation_sessions WHERE appointment_id=p_appointment FOR UPDATE;
    IF NOT FOUND THEN RETURN 'NOT_FOUND'; END IF;
    -- Only a live call. A grace period that has already run out is an
    -- interrupted call and still needs review.
    IF session_row.status NOT IN ('INITIALIZED'::session_status_enum,'ACTIVE'::session_status_enum)
       OR session_row.recovery_state NOT IN ('NONE','GRACE_PERIOD')
       OR (session_row.recovery_state = 'GRACE_PERIOD'
           AND session_row.empty_room_deadline <= clock_timestamp()) THEN
        RETURN 'NOT_LIVE';
    END IF;
    UPDATE consultation_sessions
       SET call_ended_at=COALESCE(call_ended_at,clock_timestamp()),
           recovery_state='NONE',empty_room_deadline=NULL
     WHERE id=session_row.id;
    RETURN 'ENDED';
END $$;
REVOKE ALL ON FUNCTION doctor_end_call(UUID) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION doctor_end_call(UUID) TO hellodoctor_api;
