-- What an Admin may do to a peer request (2026-12-28): cancel an accepted
-- session that cannot take place any more, and take a deleted Patient's first
-- name and age range out of their old requests.
--
-- Nothing changes for Patients and Peer Navigators: their own guards go on as
-- they are, for everyone but an Admin. An Admin gets separate ones that allow
-- these two things only. Both functions answer an Admin's session alone and
-- never return the topic a Patient wrote.
CREATE OR REPLACE TRIGGER peer_request_transition BEFORE UPDATE ON peer_requests
    FOR EACH ROW WHEN (current_setting('app.current_role', true) IS DISTINCT FROM 'ADMIN')
    EXECUTE FUNCTION guard_peer_request_update();
CREATE OR REPLACE TRIGGER peer_slot_transition BEFORE UPDATE ON peer_slots
    FOR EACH ROW WHEN (current_setting('app.current_role', true) IS DISTINCT FROM 'ADMIN')
    EXECUTE FUNCTION guard_peer_slot_update();

CREATE FUNCTION guard_peer_request_admin() RETURNS trigger
LANGUAGE plpgsql SET search_path = pg_catalog, public AS $$
BEGIN
    -- An accepted session that cannot take place.
    IF OLD.status = 'ACCEPTED' AND NEW.status = 'CANCELLED'
       AND to_jsonb(NEW) - '{status,cancelled_at}'::text[]
         = to_jsonb(OLD) - '{status,cancelled_at}'::text[] THEN
        RETURN NEW;
    END IF;
    -- The name of a Patient whose account is being deleted.
    IF NEW.patient_display_name = 'Deleted patient' AND NEW.patient_age_range IS NULL
       AND to_jsonb(NEW) - '{patient_display_name,patient_age_range}'::text[]
         = to_jsonb(OLD) - '{patient_display_name,patient_age_range}'::text[]
       AND EXISTS (SELECT 1 FROM public.account_erasure_jobs j
                    WHERE j.profile_kind = 'PATIENT' AND j.profile_id = OLD.patient_id) THEN
        RETURN NEW;
    END IF;
    RAISE EXCEPTION 'An Admin cannot change a peer request like this' USING ERRCODE = '42501';
END $$;
CREATE TRIGGER peer_request_admin_change BEFORE UPDATE ON peer_requests
    FOR EACH ROW WHEN (current_setting('app.current_role', true) = 'ADMIN')
    EXECUTE FUNCTION guard_peer_request_admin();

CREATE FUNCTION guard_peer_slot_admin() RETURNS trigger
LANGUAGE plpgsql SET search_path = pg_catalog, public AS $$
BEGIN
    IF OLD.status = 'BOOKED' AND NEW.status = 'AVAILABLE'
       AND to_jsonb(NEW) - 'status' = to_jsonb(OLD) - 'status'
       AND NOT EXISTS (SELECT 1 FROM public.peer_requests r
                        WHERE r.slot_id = OLD.id
                          AND r.status IN ('PENDING', 'ACCEPTED', 'COMPLETED')) THEN
        RETURN NEW;
    END IF;
    RAISE EXCEPTION 'An Admin cannot change a peer slot like this' USING ERRCODE = '42501';
END $$;
CREATE TRIGGER peer_slot_admin_change BEFORE UPDATE ON peer_slots
    FOR EACH ROW WHEN (current_setting('app.current_role', true) = 'ADMIN')
    EXECUTE FUNCTION guard_peer_slot_admin();

-- Cancels an accepted session that has not ended yet, if one of the two can
-- no longer attend. No row: there is no such request. The emails about it that
-- were not sent yet are no longer true, so they are not sent at all.
CREATE FUNCTION fn_admin_cancel_peer_session(p_request uuid)
RETURNS TABLE (outcome text, patient uuid, peer uuid, patient_here boolean, peer_here boolean)
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public AS $$
DECLARE
    req public.peer_requests%ROWTYPE;
    ends timestamptz;
BEGIN
    IF current_setting('app.current_role', true) IS DISTINCT FROM 'ADMIN' THEN
        RAISE EXCEPTION 'Only an Admin can cancel a peer session' USING ERRCODE = '42501';
    END IF;
    SELECT * INTO req FROM public.peer_requests r WHERE r.id = p_request FOR UPDATE;
    IF NOT FOUND THEN
        RETURN;
    END IF;
    patient := req.patient_user_id;
    peer := req.peer_user_id;
    SELECT u.is_active AND u.deleted_at IS NULL INTO patient_here
      FROM public.users u WHERE u.id = patient;
    -- Locked, so that a Peer Navigator who is reinstated meanwhile waits.
    SELECT s.end_time, p.approval_status = 'APPROVED' AND u.is_active AND u.deleted_at IS NULL
      INTO ends, peer_here
      FROM public.peer_slots s
      JOIN public.peer_profiles p ON p.id = s.peer_id
      JOIN public.users u ON u.id = p.user_id
     WHERE s.id = req.slot_id
       FOR SHARE OF p;
    outcome := CASE
        WHEN req.status <> 'ACCEPTED' OR ends <= clock_timestamp() THEN 'NOT_OPEN'
        WHEN patient_here AND peer_here THEN 'BOTH_CAN_ATTEND'
        ELSE 'CANCELLED' END;
    IF outcome = 'CANCELLED' THEN
        UPDATE public.peer_requests SET status = 'CANCELLED', cancelled_at = clock_timestamp()
         WHERE id = p_request;
        UPDATE public.peer_slots SET status = 'AVAILABLE' WHERE id = req.slot_id;
        UPDATE public.email_outbox SET delivery_status = 'SUPERSEDED', updated_at = now()
         WHERE delivery_status = 'CREATED' AND related_entity_type = 'PEER_REQUEST'
           AND related_entity_id = p_request;
    END IF;
    RETURN NEXT;
END $$;
REVOKE ALL ON FUNCTION fn_admin_cancel_peer_session(p_request uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION fn_admin_cancel_peer_session(uuid) TO hellodoctor_api;

-- Takes the first name, initial and age range out of a deleted Patient's
-- requests. The guard above refuses it for a Patient who is not being deleted.
CREATE FUNCTION fn_admin_forget_peer_request_names(p_patient uuid) RETURNS void
LANGUAGE sql SECURITY DEFINER SET search_path = pg_catalog, public AS $$
    UPDATE public.peer_requests
       SET patient_display_name = 'Deleted patient', patient_age_range = NULL
     WHERE patient_id = p_patient
       AND current_setting('app.current_role', true) = 'ADMIN'
       AND (patient_display_name <> 'Deleted patient' OR patient_age_range IS NOT NULL)
$$;
REVOKE ALL ON FUNCTION fn_admin_forget_peer_request_names(p_patient uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION fn_admin_forget_peer_request_names(uuid) TO hellodoctor_api;

-- A request that was let in just before the deletion would bring the name back.
CREATE POLICY peer_requests_not_while_deleted ON peer_requests AS RESTRICTIVE
    FOR INSERT TO hellodoctor_api
    WITH CHECK (NOT EXISTS (SELECT 1 FROM account_erasure_jobs j
                             WHERE j.profile_kind = 'PATIENT' AND j.profile_id = peer_requests.patient_id));
