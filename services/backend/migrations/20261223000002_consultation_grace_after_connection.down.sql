-- Reverses 20261223000002_consultation_grace_after_connection.

CREATE OR REPLACE FUNCTION doctor_complete_consultation(p_appointment UUID,p_outcome TEXT)
RETURNS TEXT LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public AS $$
DECLARE appointment_row appointments%ROWTYPE;
        session_row consultation_sessions%ROWTYPE;
        actor UUID := NULLIF(current_setting('app.current_user_id',true),'')::uuid;
        completed_time TIMESTAMPTZ;
BEGIN
    IF current_setting('app.current_role',true) <> 'DOCTOR' OR actor IS NULL THEN RETURN 'FORBIDDEN'; END IF;
    IF p_outcome NOT IN ('COMPLETED_WITH_RX','COMPLETED_NO_RX','REFERRED','ESCALATED') THEN RETURN 'INVALID_OUTCOME'; END IF;
    SELECT a.* INTO appointment_row FROM appointments a JOIN doctor_profiles d ON d.id=a.doctor_id WHERE a.id=p_appointment AND d.user_id=actor;
    IF NOT FOUND THEN RETURN 'NOT_FOUND'; END IF;
    IF NOT EXISTS(SELECT 1 FROM doctor_profiles d JOIN users u ON u.id=d.user_id
        WHERE d.id=appointment_row.doctor_id AND d.is_verified AND u.is_active AND u.deleted_at IS NULL) THEN RETURN 'FORBIDDEN'; END IF;

    -- Lock the authoritative rows before checking eligibility. The B4 expiry
    -- worker locks this session row before moving it to NEEDS_REVIEW, so one
    -- of the two operations wins deterministically and the loser observes the
    -- committed state.
    SELECT * INTO appointment_row FROM appointments WHERE id=p_appointment FOR UPDATE;
    SELECT * INTO session_row FROM consultation_sessions WHERE appointment_id=p_appointment FOR UPDATE;
    IF NOT FOUND THEN RETURN 'SESSION_NOT_FOUND'; END IF;

    -- Repeated completion of a genuinely completed session remains idempotent.
    IF appointment_row.status='COMPLETED' THEN
        IF session_row.status <> 'COMPLETED'::session_status_enum OR session_row.recovery_state <> 'NONE' THEN
            RETURN 'INVALID_SESSION_STATE';
        END IF;
    ELSIF session_row.status NOT IN ('INITIALIZED'::session_status_enum,'ACTIVE'::session_status_enum)
          OR session_row.recovery_state <> 'NONE' THEN
        RETURN 'INVALID_SESSION_STATE';
    END IF;

    IF appointment_row.status NOT IN ('CONFIRMED','IN_CONSULTATION','COMPLETED') THEN RETURN 'INVALID_STATE'; END IF;
    IF appointment_row.status='COMPLETED' AND appointment_row.clinical_outcome IS DISTINCT FROM p_outcome THEN RETURN 'INVALID_STATE'; END IF;
    IF appointment_row.status='COMPLETED' THEN RETURN 'ALREADY_COMPLETED'; END IF;

    completed_time := COALESCE(appointment_row.completed_at,NOW());
    UPDATE appointments SET status='COMPLETED',clinical_outcome=p_outcome,completed_at=completed_time,updated_at=NOW() WHERE id=p_appointment;
    UPDATE consultation_sessions SET status='COMPLETED',ended_at=COALESCE(ended_at,completed_time) WHERE appointment_id=p_appointment;
    RETURN 'COMPLETED';
END $$;
REVOKE ALL ON FUNCTION doctor_complete_consultation(UUID,TEXT) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION doctor_complete_consultation(UUID,TEXT) TO hellodoctor_api;

ALTER TABLE peer_call_sessions DROP COLUMN connected_at;
ALTER TABLE consultation_sessions DROP COLUMN connected_at;
