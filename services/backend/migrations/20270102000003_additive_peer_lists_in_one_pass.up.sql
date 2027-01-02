-- The Admin's Peer Navigator directory and the live list of peer sessions
-- counted the messages of every session one by one: 4 to 5 seconds each time
-- with 80,000 sessions (simulation of 2027-01-02). Now all messages are
-- counted in one pass. Everything else in the two functions is as before.
CREATE OR REPLACE FUNCTION fn_admin_peer_directory()
RETURNS TABLE (
    peer_id uuid,
    requests bigint,
    sessions_completed bigint,
    sessions_upcoming bigint,
    patients_supported bigint,
    chat_sessions bigint,
    call_sessions bigint,
    messages bigint,
    last_session_at timestamptz
)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, public AS $$
    SELECT p.id,
           count(r.id),
           count(r.id) FILTER (WHERE r.status = 'COMPLETED'),
           count(r.id) FILTER (WHERE r.status = 'ACCEPTED'),
           count(DISTINCT r.patient_id) FILTER (WHERE r.status IN ('ACCEPTED', 'COMPLETED')),
           count(r.id) FILTER (WHERE r.status IN ('ACCEPTED', 'COMPLETED') AND r.support_type = 'CHAT'),
           count(r.id) FILTER (WHERE r.status IN ('ACCEPTED', 'COMPLETED') AND r.support_type = 'CALL'),
           COALESCE(sum(m.n), 0)::bigint,
           max(s.start_time) FILTER (WHERE r.status IN ('ACCEPTED', 'COMPLETED'))
    FROM public.peer_profiles p
    LEFT JOIN public.peer_requests r ON r.peer_id = p.id
    LEFT JOIN public.peer_slots s ON s.id = r.slot_id
    LEFT JOIN (
        SELECT c.request_id, count(*) AS n FROM public.peer_conversations c
        JOIN public.peer_messages pm ON pm.conversation_id = c.id
        GROUP BY c.request_id
    ) m ON m.request_id = r.id
    WHERE current_setting('app.current_role', true) = 'ADMIN'
    GROUP BY p.id
$$;

CREATE OR REPLACE FUNCTION fn_admin_peer_tracking(p_days integer)
RETURNS TABLE (
    request_id uuid,
    peer_id uuid,
    peer_name text,
    patient_name text,
    support_type text,
    status text,
    start_time timestamptz,
    end_time timestamptz,
    requested_at timestamptz,
    decided_at timestamptz,
    completed_at timestamptz,
    cancelled_at timestamptz,
    messages bigint,
    last_message_at timestamptz,
    call_status text,
    call_started_at timestamptz,
    call_ended_at timestamptz,
    patient_present boolean,
    peer_present boolean,
    last_activity_at timestamptz
)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, public AS $$
    SELECT * FROM (
        SELECT r.id AS request_id, r.peer_id AS peer_id, pp.full_name AS peer_name,
               pt.full_name AS patient_name, r.support_type AS support_type, r.status AS status,
               s.start_time AS start_time, s.end_time AS end_time, r.created_at AS requested_at,
               r.decided_at AS decided_at, r.completed_at AS completed_at, r.cancelled_at AS cancelled_at,
               COALESCE(m.n, 0)::bigint AS messages, m.last_at AS last_message_at,
               cs.status AS call_status, cs.started_at AS call_started_at, cs.ended_at AS call_ended_at,
               COALESCE(cs.patient_present, false) AS patient_present,
               COALESCE(cs.peer_present, false) AS peer_present,
               GREATEST(r.created_at, r.decided_at, r.completed_at, r.cancelled_at, m.last_at,
                        cs.started_at, cs.ended_at,
                        CASE WHEN s.end_time <= clock_timestamp() THEN s.end_time END) AS last_activity_at
        FROM public.peer_requests r
        JOIN public.peer_slots s ON s.id = r.slot_id
        JOIN public.peer_profiles pp ON pp.id = r.peer_id
        JOIN public.patient_profiles pt ON pt.id = r.patient_id
        LEFT JOIN public.peer_call_sessions cs ON cs.request_id = r.id
        LEFT JOIN (
            SELECT c.request_id, count(*) AS n, max(pm.sent_at) AS last_at
            FROM public.peer_conversations c
            JOIN public.peer_messages pm ON pm.conversation_id = c.id
            GROUP BY c.request_id
        ) m ON m.request_id = r.id
        WHERE r.decided_at IS NOT NULL
          AND r.status IN ('ACCEPTED', 'COMPLETED', 'CANCELLED')
          AND current_setting('app.current_role', true) = 'ADMIN'
    ) t
    WHERE t.last_activity_at > clock_timestamp() - make_interval(days => GREATEST(p_days, 1))
    ORDER BY (t.call_status = 'ACTIVE') DESC NULLS LAST, t.last_activity_at DESC
    LIMIT 200
$$;
