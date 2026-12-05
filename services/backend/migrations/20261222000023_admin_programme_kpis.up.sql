-- GHI Programme Dashboard (product owner, 2026-12-04): anonymised monitoring
-- of peer contacts, referrals, appointment attendance, missed appointments
-- and retention, for Peer Navigator sessions and doctor consultations.
--
-- 1. Missed sessions are RECORDED, not guessed: `missed_at` on doctor
--    appointments and peer sessions, set by the scheduler once the joining
--    window (slot end + grace) has closed and the session never took place.
--    A marker rather than a new status on purpose: the appointment status
--    drives payments, refunds and grievances, and none of that changes here.
--    If a missed session is later held after all, the marker is cleared.
-- 2. Doctor referrals (product owner boards "Peer Navigator Doctor Referral
--    Workflow" and "Dual-Sided Doctor Referral Chat"): in the peer chat the
--    Peer Navigator picks a verified doctor and writes a short reason; the
--    referral is a chat message both sides see as a card, and the patient
--    books from it. A referral SUCCEEDS only once the patient actually holds
--    a consultation with the referred doctor (booked within 30 days, then
--    attended). The reason is chat content between the two parties: Admin
--    never sees it, only counts.
-- 3. fn_admin_programme_kpis: one row of counts for the Admin dashboard, and
--    fn_admin_peer_referrals: referrals per Peer Navigator (staff names and
--    counts). No patient identifier, name, topic, reason or message leaves
--    either.
--
-- "Held": doctor consultation = both joined the call or both wrote in the
-- chat (the same rule that unlocks Smart Rx), or it reached a started or
-- finished status; peer session = marked complete, the call started, or both
-- wrote in the chat.

ALTER TABLE appointments ADD COLUMN missed_at TIMESTAMPTZ;
ALTER TABLE peer_requests ADD COLUMN missed_at TIMESTAMPTZ;

CREATE INDEX idx_appointments_missed ON appointments (missed_at) WHERE missed_at IS NOT NULL;

-- A session held after all is not missed.
CREATE FUNCTION clear_missed_when_held() RETURNS trigger
LANGUAGE plpgsql AS $$
BEGIN
    IF NEW.missed_at IS NOT NULL AND (
         (TG_TABLE_NAME = 'appointments'
            AND NEW.status::text IN ('IN_CONSULTATION', 'COMPLETED', 'PREMATURE_TERMINATION', 'DISPUTED'))
      OR (TG_TABLE_NAME = 'peer_requests' AND NEW.status::text = 'COMPLETED')) THEN
        NEW.missed_at := NULL;
    END IF;
    RETURN NEW;
END
$$;
CREATE TRIGGER appointments_clear_missed BEFORE UPDATE OF status ON appointments
    FOR EACH ROW EXECUTE FUNCTION clear_missed_when_held();
CREATE TRIGGER peer_requests_clear_missed BEFORE UPDATE OF status ON peer_requests
    FOR EACH ROW EXECUTE FUNCTION clear_missed_when_held();

-- Marks every session whose joining window closed without it being held.
-- Called by the scheduler (system context) only; idempotent.
CREATE FUNCTION fn_mark_missed_sessions(p_grace interval)
RETURNS TABLE (appointments_marked bigint, peer_sessions_marked bigint)
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public AS $$
DECLARE
    v_appointments bigint;
    v_peer bigint;
BEGIN
    IF current_setting('app.current_role', true) IS DISTINCT FROM 'ADMIN' THEN
        RAISE EXCEPTION 'Only the scheduler marks missed sessions' USING ERRCODE = '42501';
    END IF;

    UPDATE public.appointments a SET missed_at = clock_timestamp()
    FROM public.doctor_schedule_slots s, public.doctor_profiles d
    WHERE s.id = a.slot_id AND d.id = a.doctor_id
      AND a.missed_at IS NULL
      AND a.status::text IN ('CONFIRMED', 'WAITING')
      -- The same "time passed" rule the apps use (join_window::lapsed_sql):
      -- a chat that has a conversation ends when it locks or expires;
      -- everything else when the joining window closes.
      AND CASE WHEN a.modality::text = 'CHAT'
                    AND EXISTS (SELECT 1 FROM public.chat_conversations c WHERE c.appointment_id = a.id)
               THEN EXISTS (SELECT 1 FROM public.chat_conversations c
                             WHERE c.appointment_id = a.id
                               AND (c.is_locked OR c.expires_at <= clock_timestamp()))
               ELSE s.end_time + p_grace < clock_timestamp() END
      AND NOT (
            (EXISTS (SELECT 1 FROM public.consultation_sessions cs
                       JOIN public.consultation_telemetry_events e ON e.session_id = cs.id
                      WHERE cs.appointment_id = a.id AND e.event_type = 'DOCTOR_JOINED'
                        AND e.actor_perspective = 'DOCTOR')
             AND EXISTS (SELECT 1 FROM public.consultation_sessions cs
                       JOIN public.consultation_telemetry_events e ON e.session_id = cs.id
                      WHERE cs.appointment_id = a.id AND e.event_type = 'PATIENT_JOINED'
                        AND e.actor_perspective = 'PATIENT'))
         OR (EXISTS (SELECT 1 FROM public.chat_conversations c
                       JOIN public.chat_messages m ON m.conversation_id = c.id
                      WHERE c.appointment_id = a.id AND m.sender_id = d.user_id)
             AND EXISTS (SELECT 1 FROM public.chat_conversations c
                       JOIN public.chat_messages m ON m.conversation_id = c.id
                      WHERE c.appointment_id = a.id AND m.sender_id <> d.user_id)));
    GET DIAGNOSTICS v_appointments = ROW_COUNT;

    UPDATE public.peer_requests r SET missed_at = clock_timestamp()
    FROM public.peer_slots s
    WHERE s.id = r.slot_id
      AND r.missed_at IS NULL
      AND r.status = 'ACCEPTED'
      AND s.end_time + p_grace < clock_timestamp()
      AND NOT EXISTS (SELECT 1 FROM public.peer_call_sessions pc
                       WHERE pc.request_id = r.id AND pc.started_at IS NOT NULL)
      AND NOT (EXISTS (SELECT 1 FROM public.peer_conversations c
                         JOIN public.peer_messages m ON m.conversation_id = c.id
                        WHERE c.request_id = r.id AND m.sender_id = r.peer_user_id)
           AND EXISTS (SELECT 1 FROM public.peer_conversations c
                         JOIN public.peer_messages m ON m.conversation_id = c.id
                        WHERE c.request_id = r.id AND m.sender_id = r.patient_user_id));
    GET DIAGNOSTICS v_peer = ROW_COUNT;

    RETURN QUERY SELECT v_appointments, v_peer;
END
$$;
REVOKE ALL ON FUNCTION fn_mark_missed_sessions(interval) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION fn_mark_missed_sessions(interval) TO hellodoctor_system_worker;

-- Doctor referrals from a Peer Navigator, made in the peer chat.
CREATE TABLE peer_referrals (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    request_id UUID NOT NULL REFERENCES peer_requests(id) ON DELETE RESTRICT,
    peer_id UUID NOT NULL REFERENCES peer_profiles(id) ON DELETE RESTRICT,
    peer_user_id UUID NOT NULL REFERENCES users(id) ON DELETE RESTRICT,
    patient_id UUID NOT NULL REFERENCES patient_profiles(id) ON DELETE RESTRICT,
    patient_user_id UUID NOT NULL REFERENCES users(id) ON DELETE RESTRICT,
    doctor_id UUID NOT NULL REFERENCES doctor_profiles(id) ON DELETE RESTRICT,
    reason TEXT NOT NULL CHECK (char_length(btrim(reason)) BETWEEN 10 AND 250),
    created_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
    -- One referral to the same doctor per session.
    CONSTRAINT peer_referrals_one_per_doctor UNIQUE (request_id, doctor_id)
);
CREATE INDEX idx_peer_referrals_created ON peer_referrals (created_at);
CREATE INDEX idx_peer_referrals_patient_doctor ON peer_referrals (patient_id, doctor_id);
CREATE INDEX idx_peer_referrals_peer ON peer_referrals (peer_id, created_at);
ALTER TABLE peer_referrals ENABLE ROW LEVEL SECURITY;
ALTER TABLE peer_referrals FORCE ROW LEVEL SECURITY;
-- The referring peer and the referred patient see it; nobody else.
CREATE POLICY peer_referrals_read ON peer_referrals FOR SELECT TO hellodoctor_api USING (
    peer_user_id = NULLIF(current_setting('app.current_user_id', true), '')::uuid
    OR patient_user_id = NULLIF(current_setting('app.current_user_id', true), '')::uuid);
-- Only the session's own peer, for an accepted or completed session, with
-- every party copied from that session, to a verified active doctor.
CREATE POLICY peer_referrals_insert ON peer_referrals FOR INSERT TO hellodoctor_api WITH CHECK (
    current_setting('app.current_role', true) = 'PEER'
    AND peer_user_id = NULLIF(current_setting('app.current_user_id', true), '')::uuid
    AND EXISTS (SELECT 1 FROM peer_requests r
                 WHERE r.id = peer_referrals.request_id
                   AND r.peer_user_id = peer_referrals.peer_user_id
                   AND r.peer_id = peer_referrals.peer_id
                   AND r.patient_id = peer_referrals.patient_id
                   AND r.patient_user_id = peer_referrals.patient_user_id
                   AND r.status IN ('ACCEPTED', 'COMPLETED'))
    AND EXISTS (SELECT 1 FROM doctor_public_directory d
                 WHERE d.id = peer_referrals.doctor_id
                   AND d.professional_verification_status = 'VERIFIED'
                   AND d.account_active));
GRANT SELECT, INSERT ON peer_referrals TO hellodoctor_api;

-- The chat message that carries a referral card.
ALTER TABLE peer_messages ADD COLUMN referral_id UUID REFERENCES peer_referrals(id) ON DELETE RESTRICT;
CREATE UNIQUE INDEX peer_messages_one_per_referral ON peer_messages (referral_id) WHERE referral_id IS NOT NULL;

-- Booked / held for one referral: the patient booked the referred doctor
-- within 30 days of the referral (not abandoned or cancelled), and that
-- consultation took place.
CREATE FUNCTION peer_referral_outcome(p_patient uuid, p_doctor uuid, p_at timestamptz)
RETURNS TABLE (booked boolean, held boolean)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, public AS $$
    SELECT
        EXISTS (SELECT 1 FROM public.appointments a
                 WHERE a.patient_id = p_patient AND a.doctor_id = p_doctor
                   AND a.status::text NOT IN ('EXPIRED', 'CANCELLED')
                   AND a.created_at >= p_at AND a.created_at < p_at + interval '30 days'),
        EXISTS (SELECT 1 FROM public.appointments a
                 WHERE a.patient_id = p_patient AND a.doctor_id = p_doctor
                   AND a.status::text IN ('COMPLETED', 'PREMATURE_TERMINATION', 'DISPUTED')
                   AND a.created_at >= p_at AND a.created_at < p_at + interval '30 days')
$$;
REVOKE ALL ON FUNCTION peer_referral_outcome(uuid, uuid, timestamptz) FROM PUBLIC;

-- Referrals per Peer Navigator for the Admin dashboard: the navigator's own
-- name (staff) and counts only.
CREATE FUNCTION fn_admin_peer_referrals(p_from timestamptz, p_to timestamptz)
RETURNS TABLE (peer_id uuid, peer_name text, referrals bigint, booked bigint, held bigint)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = pg_catalog, public AS $$
BEGIN
    IF current_setting('app.current_role', true) IS DISTINCT FROM 'ADMIN' THEN
        RAISE EXCEPTION 'Programme indicators are for Admins only' USING ERRCODE = '42501';
    END IF;
    RETURN QUERY
    SELECT p.id, p.full_name::text, count(*)::bigint,
           count(*) FILTER (WHERE o.booked)::bigint,
           count(*) FILTER (WHERE o.held)::bigint
    FROM public.peer_referrals f
    JOIN public.peer_profiles p ON p.id = f.peer_id
    CROSS JOIN LATERAL public.peer_referral_outcome(f.patient_id, f.doctor_id, f.created_at) o
    WHERE f.created_at >= p_from AND f.created_at < p_to
    GROUP BY p.id, p.full_name
    ORDER BY count(*) FILTER (WHERE o.held) DESC, count(*) DESC, p.full_name;
END
$$;
REVOKE ALL ON FUNCTION fn_admin_peer_referrals(timestamptz, timestamptz) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION fn_admin_peer_referrals(timestamptz, timestamptz) TO hellodoctor_api;

INSERT INTO notification_type_registry(notification_type, category, optional_engagement, quiet_hours_allowed, max_per_day) VALUES
    ('PEER_REFERRAL', 'TRANSACTIONAL', false, true, 10)
ON CONFLICT (notification_type) DO NOTHING;
ALTER TABLE notifications DROP CONSTRAINT notifications_type_check;
ALTER TABLE notifications ADD CONSTRAINT notifications_type_check CHECK (type IN (
    'REGISTRATION_SUBMITTED', 'REGISTRATION_VERIFIED', 'REGISTRATION_REJECTED',
    'PROFESSIONAL_VERIFICATION_REVOKED', 'ACCOUNT_SUSPENDED', 'ACCOUNT_REACTIVATED',
    'ACCOUNT_UPDATED', 'BOOKING_HOLD_CREATED', 'BOOKING_HOLD_ONE_MINUTE',
    'BOOKING_HOLD_EXPIRED', 'BOOKING_CONFIRMED', 'BOOKING_POSTPONED',
    'BOOKING_RESCHEDULED', 'BOOKING_CANCELLED', 'PAYMENT_HOLD_UPDATED',
    'CONSULTATION_REMINDER_15M', 'CONSULTATION_READY', 'CONSULTATION_REJOIN',
    'CONSULTATION_INTERRUPTED', 'CONSULTATION_NEEDS_REVIEW',
    'CHAT_MESSAGE', 'NEW_CHAT_MESSAGE', 'DOCTOR_REPLY', 'PRESCRIPTION_AVAILABLE',
    'MEDICAL_RECORD_UPDATED', 'EARNING_CREDITED', 'PAYOUT_PAID',
    'DAILY_CONSULTATION_SUMMARY', 'PATIENT_GREETING', 'HOLIDAY_GREETING',
    'BIRTHDAY_GREETING', 'WELCOME_GREETING', 'HEALTH_EDUCATION',
    'SERVICE_ANNOUNCEMENT', 'MAINTENANCE', 'ADMIN_CAMPAIGN',
    'ARTICLE_STATUS_CHANGED',
    'REFUND_APPROVED', 'REFUND_PROCESSING', 'REFUND_COMPLETED',
    'CONSULTATION_COMPLETED', 'CONSULTATION_RECOVERY_RESOLVED',
    'DOCTOR_GREETING', 'FIRST_CONSULTATION_MILESTONE', 'NEW_ARTICLE_PUBLISHED',
    'PEER_REQUEST_NEW', 'PEER_REQUEST_ACCEPTED', 'PEER_REQUEST_DECLINED', 'PEER_REQUEST_CANCELLED',
    'RX_WINDOW_CLOSING', 'PRESCRIPTION_CORRECTED',
    'PEER_REFERRAL'
));

-- Definitions (sessions and appointments are counted by their slot start
-- inside [p_from, p_to); requests and referrals by when they were made):
--   peer contacts       peer requests made in the period (any outcome)
--   sessions held       peer requests COMPLETED
--   missed              recorded missed (missed_at) and still not held
--   referrals           referrals made by Peer Navigators in the period;
--   referrals booked    of those, booked with the referred doctor within 30
--                       days (not abandoned or cancelled);
--   referrals held      of those, the consultation took place (success)
--   retention           of the patients seen in the previous period of the
--                       same length, how many were seen again in this one
-- Doctor "attended": COMPLETED, or it started and ended early or was disputed.
CREATE FUNCTION fn_admin_programme_kpis(p_from timestamptz, p_to timestamptz)
RETURNS TABLE (
    peer_contacts bigint,
    peer_sessions_held bigint,
    peer_sessions_missed bigint,
    peer_patients_reached bigint,
    peer_referrals bigint,
    peer_referrals_booked bigint,
    peer_referrals_held bigint,
    peer_retention_cohort bigint,
    peer_retention_returned bigint,
    doctor_consultations_booked bigint,
    doctor_consultations_attended bigint,
    doctor_consultations_missed bigint,
    doctor_consultations_cancelled bigint,
    doctor_patients_reached bigint,
    doctor_retention_cohort bigint,
    doctor_retention_returned bigint,
    doctors_active bigint
)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = pg_catalog, public AS $$
DECLARE
    v_prev_from timestamptz := p_from - (p_to - p_from);
BEGIN
    IF current_setting('app.current_role', true) IS DISTINCT FROM 'ADMIN' THEN
        RAISE EXCEPTION 'Programme indicators are for Admins only' USING ERRCODE = '42501';
    END IF;
    IF p_to <= p_from THEN
        RAISE EXCEPTION 'Programme period must end after it starts' USING ERRCODE = '22023';
    END IF;

    RETURN QUERY
    WITH peer AS (
        SELECT r.patient_id, r.status, r.created_at, r.missed_at, s.start_time
        FROM public.peer_requests r
        JOIN public.peer_slots s ON s.id = r.slot_id
    ),
    peer_held AS (
        SELECT patient_id, start_time FROM peer WHERE status = 'COMPLETED'
    ),
    appt AS (
        SELECT a.patient_id, a.doctor_id, a.status::text AS status, a.created_at,
               a.missed_at, s.start_time
        FROM public.appointments a
        JOIN public.doctor_schedule_slots s ON s.id = a.slot_id
        -- Never-paid checkouts are not bookings.
        WHERE a.status::text NOT IN ('EXPIRED')
    ),
    appt_attended AS (
        SELECT patient_id, doctor_id, start_time FROM appt
        WHERE status IN ('COMPLETED', 'PREMATURE_TERMINATION', 'DISPUTED')
    ),
    referral AS (
        SELECT o.booked, o.held FROM public.peer_referrals f
        CROSS JOIN LATERAL public.peer_referral_outcome(f.patient_id, f.doctor_id, f.created_at) o
        WHERE f.created_at >= p_from AND f.created_at < p_to
    )
    SELECT
        (SELECT count(*) FROM peer WHERE created_at >= p_from AND created_at < p_to),
        (SELECT count(*) FROM peer_held WHERE start_time >= p_from AND start_time < p_to),
        (SELECT count(*) FROM peer
          WHERE missed_at IS NOT NULL AND status <> 'COMPLETED'
            AND start_time >= p_from AND start_time < p_to),
        (SELECT count(DISTINCT patient_id) FROM peer_held
          WHERE start_time >= p_from AND start_time < p_to),
        (SELECT count(*) FROM referral),
        (SELECT count(*) FROM referral WHERE booked),
        (SELECT count(*) FROM referral WHERE held),
        (SELECT count(DISTINCT patient_id) FROM peer_held
          WHERE start_time >= v_prev_from AND start_time < p_from),
        (SELECT count(DISTINCT prev.patient_id) FROM peer_held prev
          WHERE prev.start_time >= v_prev_from AND prev.start_time < p_from
            AND EXISTS (SELECT 1 FROM peer_held cur
                         WHERE cur.patient_id = prev.patient_id
                           AND cur.start_time >= p_from AND cur.start_time < p_to)),
        (SELECT count(*) FROM appt WHERE start_time >= p_from AND start_time < p_to),
        (SELECT count(*) FROM appt_attended WHERE start_time >= p_from AND start_time < p_to),
        (SELECT count(*) FROM appt
          WHERE missed_at IS NOT NULL AND status IN ('CONFIRMED', 'WAITING')
            AND start_time >= p_from AND start_time < p_to),
        (SELECT count(*) FROM appt
          WHERE status = 'CANCELLED' AND start_time >= p_from AND start_time < p_to),
        (SELECT count(DISTINCT patient_id) FROM appt_attended
          WHERE start_time >= p_from AND start_time < p_to),
        (SELECT count(DISTINCT patient_id) FROM appt_attended
          WHERE start_time >= v_prev_from AND start_time < p_from),
        (SELECT count(DISTINCT prev.patient_id) FROM appt_attended prev
          WHERE prev.start_time >= v_prev_from AND prev.start_time < p_from
            AND EXISTS (SELECT 1 FROM appt_attended cur
                         WHERE cur.patient_id = prev.patient_id
                           AND cur.start_time >= p_from AND cur.start_time < p_to)),
        (SELECT count(DISTINCT doctor_id) FROM appt_attended
          WHERE start_time >= p_from AND start_time < p_to);
END
$$;

REVOKE ALL ON FUNCTION fn_admin_programme_kpis(timestamptz, timestamptz) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION fn_admin_programme_kpis(timestamptz, timestamptz) TO hellodoctor_api;

-- History (product owner, 2026-12-04): GHI sees the indicators from the
-- first recorded programme activity onwards. The date only, never a record.
CREATE FUNCTION fn_admin_programme_first_activity()
RETURNS timestamptz
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = pg_catalog, public AS $$
BEGIN
    IF current_setting('app.current_role', true) IS DISTINCT FROM 'ADMIN' THEN
        RAISE EXCEPTION 'Programme indicators are for Admins only' USING ERRCODE = '42501';
    END IF;
    -- Sessions are counted by their slot time and requests by when they
    -- were made, so the history starts at the earliest of either.
    RETURN (SELECT min(t) FROM (
        SELECT min(least(r.created_at, s.start_time)) AS t
          FROM public.peer_requests r JOIN public.peer_slots s ON s.id = r.slot_id
        UNION ALL
        SELECT min(least(a.created_at, s.start_time))
          FROM public.appointments a JOIN public.doctor_schedule_slots s ON s.id = a.slot_id
         WHERE a.status::text NOT IN ('EXPIRED')
        UNION ALL
        SELECT min(created_at) FROM public.peer_referrals) firsts);
END
$$;
REVOKE ALL ON FUNCTION fn_admin_programme_first_activity() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION fn_admin_programme_first_activity() TO hellodoctor_api;
