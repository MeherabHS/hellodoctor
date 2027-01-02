-- The Admin's programme results (product owner, 2027-01-02). Every figure is
-- counted from one list of visits in which each visit has exactly one
-- outcome, so the parts always add up to their total. The definitions, with
-- numerator and denominator, are in docs/admin-ui/PROGRAMME_INDICATORS.md.
--
-- Counts only: no name, number or message of a patient leaves these functions.

-- A period is found by the start of its visits.
CREATE INDEX idx_peer_slots_start_time ON peer_slots (start_time);
-- Also for the job that closes unanswered requests each minute: without it,
-- every slot of the day read all requests (32 seconds a time).
CREATE INDEX idx_peer_requests_slot_id ON peer_requests (slot_id);
CREATE INDEX idx_peer_requests_patient_id ON peer_requests (patient_id);

-- Both joined the call, or both wrote in the chat: the rule by which
-- fn_mark_missed_sessions decides that a visit was not missed. Needed for
-- visits that took place but that nobody marked as completed.
CREATE FUNCTION doctor_visit_took_place(p_appointment uuid, p_doctor_user uuid)
RETURNS boolean LANGUAGE sql STABLE COST 1000 AS $$
    SELECT (SELECT count(DISTINCT e.event_type) = 2
              FROM public.consultation_sessions cs
              JOIN public.consultation_telemetry_events e ON e.session_id = cs.id
             WHERE cs.appointment_id = p_appointment
               AND (e.event_type, e.actor_perspective) IN (('DOCTOR_JOINED', 'DOCTOR'), ('PATIENT_JOINED', 'PATIENT')))
        OR (SELECT count(DISTINCT m.sender_id = p_doctor_user) = 2
              FROM public.chat_conversations c
              JOIN public.chat_messages m ON m.conversation_id = c.id
             WHERE c.appointment_id = p_appointment)
$$;
CREATE FUNCTION peer_session_took_place(p_request uuid, p_peer_user uuid, p_patient_user uuid)
RETURNS boolean LANGUAGE sql STABLE COST 1000 AS $$
    SELECT EXISTS (SELECT 1 FROM public.peer_call_sessions pc
                    WHERE pc.request_id = p_request AND pc.started_at IS NOT NULL)
        OR (SELECT count(DISTINCT m.sender_id) = 2
              FROM public.peer_conversations c
              JOIN public.peer_messages m ON m.conversation_id = c.id
             WHERE c.request_id = p_request AND m.sender_id IN (p_peer_user, p_patient_user))
$$;

-- Every visit once: with a doctor or a Peer Navigator, when it was planned to
-- start, when it was asked for, and its one outcome. Not in it: bookings that
-- were never finished, and the test accounts of the app store's reviewers.
CREATE FUNCTION programme_visits()
RETURNS TABLE (service text, patient_id uuid, doctor_id uuid, start_time timestamptz, asked_at timestamptz, outcome text)
LANGUAGE sql STABLE AS $$
SELECT 'doctor'::text AS service, a.patient_id, a.doctor_id, s.start_time, a.created_at AS asked_at,
       CASE WHEN a.status IN ('COMPLETED', 'PREMATURE_TERMINATION', 'DISPUTED') THEN 'held'
            WHEN a.status = 'REFUNDED' AND a.completed_at IS NOT NULL THEN 'held'
            WHEN a.status IN ('CANCELLED', 'REFUNDED') THEN 'cancelled'
            WHEN a.missed_at IS NOT NULL THEN 'missed'
            WHEN public.doctor_visit_took_place(a.id, d.user_id) THEN 'held'
            ELSE 'open' END AS outcome
  FROM public.appointments a
  JOIN public.doctor_schedule_slots s ON s.id = a.slot_id
  JOIN public.doctor_profiles d ON d.id = a.doctor_id
  JOIN public.users u ON u.id = d.user_id
 WHERE a.status NOT IN ('PENDING_PAYMENT', 'EXPIRED') AND NOT u.is_play_review
UNION ALL
SELECT 'peer', r.patient_id, NULL, s.start_time, r.created_at,
       CASE WHEN r.status = 'COMPLETED' THEN 'held'
            WHEN r.status = 'CANCELLED' THEN 'cancelled'
            WHEN r.status = 'DECLINED' THEN 'unanswered'
            WHEN r.status = 'PENDING' THEN CASE WHEN s.start_time <= now() THEN 'unanswered' ELSE 'open' END
            WHEN r.missed_at IS NOT NULL THEN 'missed'
            WHEN public.peer_session_took_place(r.id, r.peer_user_id, r.patient_user_id) THEN 'held'
            ELSE 'open' END
  FROM public.peer_requests r
  JOIN public.peer_slots s ON s.id = r.slot_id
  JOIN public.users u ON u.id = r.peer_user_id
 WHERE NOT u.is_play_review
$$;

-- Every patient once. Family members live where the account's owner lives.
-- After an erasure neither age nor sex is known.
CREATE FUNCTION programme_patients()
RETURNS TABLE (id uuid, county text, date_of_birth date, sex text)
LANGUAGE sql STABLE AS $$
SELECT p.id, COALESCE(p.county, g.county) AS county, p.date_of_birth,
       CASE WHEN p.date_of_birth = DATE '1900-01-01' THEN 'OTHER' ELSE p.gender::text END AS sex
  FROM public.patient_profiles p
  LEFT JOIN public.patient_profiles g ON g.id = p.guardian_patient_id
$$;

-- The results of [p_from, p_to), by county. A person lives in one county, so
-- the counties add up to the whole programme; only the medians are also given
-- for everybody together.
CREATE FUNCTION fn_admin_programme_results(p_from timestamptz, p_to timestamptz)
RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = pg_catalog, public AS $$
BEGIN
    IF current_setting('app.current_role', true) IS DISTINCT FROM 'ADMIN' THEN
        RAISE EXCEPTION 'Programme results are for Admins only' USING ERRCODE = '42501';
    END IF;
    IF p_to <= p_from THEN
        RAISE EXCEPTION 'Programme period must end after it starts' USING ERRCODE = '22023';
    END IF;
    RETURN (
    WITH visit AS MATERIALIZED (
        SELECT v.service, v.outcome, v.patient_id, v.start_time, p.county, p.sex, p.date_of_birth,
               greatest(extract(epoch FROM v.start_time - v.asked_at), 0)::float8 / 3600 AS hours
          FROM programme_visits() v JOIN programme_patients() p ON p.id = v.patient_id
         WHERE v.start_time >= p_from AND v.start_time < p_to
    ), held AS (
        SELECT patient_id, county, sex, date_of_birth,
               bool_or(service = 'doctor') AS by_doctor, bool_or(service = 'peer') AS by_peer,
               (min(start_time) AT TIME ZONE 'Africa/Nairobi')::date AS first_day,
               (max(start_time) AT TIME ZONE 'Africa/Nairobi')::date AS last_day
          FROM visit WHERE outcome = 'held' GROUP BY patient_id, county, sex, date_of_birth
    ), person AS MATERIALIZED (
        SELECT held.*, date_part('year', age(first_day, date_of_birth)) AS years,
               first_day < last_day
               OR EXISTS (SELECT 1 FROM programme_visits() v
                           WHERE v.patient_id = held.patient_id AND v.start_time < p_from
                             AND v.outcome = 'held') AS came_back
          FROM held
    ), referral AS (
        SELECT f.peer_id, p.county, f.created_at > now() - interval '30 days' AS has_time,
               COALESCE(bool_or(v.outcome = 'held'), false) AS held,
               COALESCE(bool_or(v.outcome = 'open'), false) AS booked
          FROM peer_referrals f
          JOIN programme_patients() p ON p.id = f.patient_id
          JOIN users u ON u.id = f.peer_user_id AND NOT u.is_play_review
          LEFT JOIN programme_visits() v
            ON v.service = 'doctor' AND v.patient_id = f.patient_id AND v.doctor_id = f.doctor_id
           AND v.asked_at >= f.created_at AND v.asked_at < f.created_at + interval '30 days'
           -- Follows from the line above, and spares reading the visits of all other months.
           AND v.asked_at >= p_from AND v.asked_at < p_to + interval '30 days'
         WHERE f.created_at >= p_from AND f.created_at < p_to
         GROUP BY f.id, p.county
    )
    SELECT jsonb_build_object(
        'visits', (SELECT COALESCE(jsonb_agg(x), '[]') FROM (
            SELECT county, service, outcome, count(*) AS n FROM visit GROUP BY 1, 2, 3) x),
        'people', (SELECT COALESCE(jsonb_agg(x), '[]') FROM (
            SELECT county, count(*) AS reached, count(*) FILTER (WHERE by_doctor) AS by_doctor,
                   count(*) FILTER (WHERE by_peer) AS by_peer,
                   count(*) FILTER (WHERE by_doctor AND by_peer) AS by_both,
                   count(*) FILTER (WHERE came_back) AS came_back
              FROM person GROUP BY 1) x),
        'new_patients', (SELECT COALESCE(jsonb_agg(x), '[]') FROM (
            SELECT p.county, count(*) AS n
              FROM patient_profiles p JOIN users u ON u.id = p.user_id
             WHERE p.created_at >= p_from AND p.created_at < p_to AND NOT u.is_play_review
             GROUP BY 1) x),
        'waits', (SELECT jsonb_agg(x) FROM (
            SELECT GROUPING(county) = 1 AS everywhere, county,
                   percentile_cont(0.5) WITHIN GROUP (ORDER BY hours) AS hours,
                   percentile_cont(0.5) WITHIN GROUP (ORDER BY hours) FILTER (WHERE service = 'doctor') AS doctor,
                   percentile_cont(0.5) WITHIN GROUP (ORDER BY hours) FILTER (WHERE service = 'peer') AS peer
              FROM visit WHERE outcome = 'held' GROUP BY GROUPING SETS ((county), ())) x),
        'ages', (SELECT COALESCE(jsonb_agg(x), '[]') FROM (
            SELECT county, CASE WHEN sex = 'OTHER' THEN '' WHEN years < 18 THEN '0-17'
                                WHEN years < 20 THEN '18-19' WHEN years < 25 THEN '20-24'
                                WHEN years < 30 THEN '25-29' ELSE '30+' END AS band,
                   sex, count(*) AS n
              FROM person GROUP BY 1, 2, 3) x),
        'referrals', (SELECT COALESCE(jsonb_agg(x), '[]') FROM (
            SELECT peer_id, county, count(*) AS n, count(*) FILTER (WHERE held) AS held,
                   count(*) FILTER (WHERE booked AND NOT held) AS booked,
                   count(*) FILTER (WHERE has_time AND NOT booked AND NOT held) AS has_time
              FROM referral GROUP BY 1, 2) x),
        'peers', (SELECT COALESCE(jsonb_agg(x), '[]') FROM (
            SELECT p.id, p.full_name AS name, p.county
              FROM peer_profiles p JOIN users u ON u.id = p.user_id
             WHERE NOT u.is_play_review
               AND (p.approval_status = 'APPROVED' OR p.id IN (SELECT peer_id FROM referral))) x)
    ));
END
$$;

-- People reached, visits held and new patients of each Kenyan month. Somebody
-- who came in two months is counted in both.
CREATE FUNCTION fn_admin_programme_months(p_from timestamptz, p_to timestamptz)
RETURNS TABLE (month text, county text, reached bigint, held bigint, new_patients bigint)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = pg_catalog, public AS $$
BEGIN
    IF current_setting('app.current_role', true) IS DISTINCT FROM 'ADMIN' THEN
        RAISE EXCEPTION 'Programme results are for Admins only' USING ERRCODE = '42501';
    END IF;
    RETURN QUERY
    SELECT x.m, x.c, sum(x.r)::bigint, sum(x.h)::bigint, sum(x.n)::bigint
      FROM (SELECT to_char(v.start_time AT TIME ZONE 'Africa/Nairobi', 'YYYY-MM') AS m, p.county AS c,
                   count(DISTINCT v.patient_id) AS r, count(*) AS h, 0::bigint AS n
              FROM programme_visits() v JOIN programme_patients() p ON p.id = v.patient_id
             WHERE v.start_time >= p_from AND v.start_time < p_to AND v.outcome = 'held'
             GROUP BY 1, 2
            UNION ALL
            SELECT to_char(p.created_at AT TIME ZONE 'Africa/Nairobi', 'YYYY-MM'), p.county, 0, 0, count(*)
              FROM patient_profiles p JOIN users u ON u.id = p.user_id
             WHERE p.created_at >= p_from AND p.created_at < p_to AND NOT u.is_play_review
             GROUP BY 1, 2) x
     GROUP BY x.m, x.c;
END
$$;

-- None of them but the last two is for a role of the application.
REVOKE ALL ON FUNCTION doctor_visit_took_place(p_appointment uuid, p_doctor_user uuid) FROM PUBLIC;
REVOKE ALL ON FUNCTION peer_session_took_place(p_request uuid, p_peer_user uuid, p_patient_user uuid) FROM PUBLIC;
REVOKE ALL ON FUNCTION programme_visits() FROM PUBLIC;
REVOKE ALL ON FUNCTION programme_patients() FROM PUBLIC;
REVOKE ALL ON FUNCTION fn_admin_programme_results(p_from timestamptz, p_to timestamptz) FROM PUBLIC;
REVOKE ALL ON FUNCTION fn_admin_programme_months(p_from timestamptz, p_to timestamptz) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION fn_admin_programme_results(timestamptz, timestamptz),
    fn_admin_programme_months(timestamptz, timestamptz) TO hellodoctor_api;
