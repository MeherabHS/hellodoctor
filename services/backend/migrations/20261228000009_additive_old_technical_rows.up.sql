-- Rows that only the machinery needed are deleted after a fixed time (product
-- owner, 2026-12-28): answers kept for repeated requests 7 days after they
-- expired, emails that are done 90 days, daily greetings 30 days, and closed
-- error reports 180 days. Nothing clinical, no chat, no complaint, no audit
-- record and no other notification is touched.
--
-- The periods stand here, so the server cannot shorten them.
CREATE FUNCTION purge_old_technical_rows(p_max integer) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public AS $$
DECLARE
    answers integer;
    emails integer;
    greetings integer;
    incidents integer;
BEGIN
    IF p_max IS NULL OR p_max NOT BETWEEN 1 AND 5000 THEN
        RAISE EXCEPTION 'p_max must be between 1 and 5000';
    END IF;
    DELETE FROM public.idempotency_records WHERE id IN (
        SELECT id FROM public.idempotency_records
         WHERE expires_at < now() - INTERVAL '7 days' LIMIT p_max);
    GET DIAGNOSTICS answers = ROW_COUNT;
    DELETE FROM public.email_outbox WHERE id IN (
        SELECT id FROM public.email_outbox
         WHERE delivery_status <> 'CREATED' AND updated_at < now() - INTERVAL '90 days' LIMIT p_max);
    GET DIAGNOSTICS emails = ROW_COUNT;
    DELETE FROM public.notifications WHERE id IN (
        SELECT id FROM public.notifications
         WHERE type IN ('PATIENT_GREETING', 'DOCTOR_GREETING', 'PEER_GREETING',
                        'BIRTHDAY_GREETING', 'HOLIDAY_GREETING', 'POSITIVE_MESSAGE')
           AND created_at < now() - INTERVAL '30 days' LIMIT p_max);
    GET DIAGNOSTICS greetings = ROW_COUNT;
    DELETE FROM public.system_error_logs WHERE id IN (
        SELECT id FROM public.system_error_logs
         WHERE status IN ('RESOLVED', 'IGNORED')
           AND COALESCE(resolved_at, logged_at) < now() - INTERVAL '180 days' LIMIT p_max);
    GET DIAGNOSTICS incidents = ROW_COUNT;
    RETURN jsonb_build_object('answers', answers, 'emails', emails,
                              'greetings', greetings, 'incidents', incidents);
END $$;
REVOKE ALL ON FUNCTION purge_old_technical_rows(p_max integer) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION purge_old_technical_rows(integer) TO hellodoctor_auth_worker;
