-- A second lock on the Patients' questions (2026-12-28). The server already
-- answers only verified Doctors and approved Peer Navigators; now the
-- database refuses the others too, whatever the server code does. Patients
-- and Admins read what the existing rules allow them.
--
-- The function runs as its owner, so it can read the caller's own standing
-- without the caller having to see the profile tables. "(SELECT ...)" lets
-- PostgreSQL ask once per query instead of once per question.
CREATE FUNCTION fn_caller_may_answer_questions() RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, public AS $$
    SELECT CASE current_setting('app.current_role', true)
        WHEN 'DOCTOR' THEN EXISTS (
            SELECT 1 FROM public.doctor_profiles d
             WHERE d.user_id = NULLIF(current_setting('app.current_user_id', true), '')::uuid
               AND d.professional_verification_status = 'VERIFIED'
               AND d.deleted_at IS NULL)
        WHEN 'PEER' THEN EXISTS (
            SELECT 1 FROM public.peer_profiles p
             WHERE p.user_id = NULLIF(current_setting('app.current_user_id', true), '')::uuid
               AND p.approval_status = 'APPROVED')
        ELSE true
    END
$$;
REVOKE ALL ON FUNCTION fn_caller_may_answer_questions() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION fn_caller_may_answer_questions() TO hellodoctor_api;

CREATE POLICY health_questions_checked_reader ON health_questions AS RESTRICTIVE
    FOR SELECT TO hellodoctor_api
    USING ((SELECT fn_caller_may_answer_questions()));
