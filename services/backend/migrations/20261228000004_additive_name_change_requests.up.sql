-- A new name of a checked person waits for an Admin (2026-12-28). Until now a
-- verified Doctor or approved Peer Navigator could rename themselves, and
-- Patients saw the new name at once although nobody had compared it with the
-- register. The old name stays visible until the decision.
CREATE TABLE name_change_requests (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    user_id UUID NOT NULL REFERENCES users(id) ON DELETE RESTRICT,
    old_name TEXT NOT NULL,
    new_name TEXT NOT NULL CHECK (char_length(btrim(new_name)) BETWEEN 2 AND 120),
    status TEXT NOT NULL DEFAULT 'PENDING' CHECK (status IN ('PENDING', 'APPROVED', 'REJECTED')),
    decided_by UUID REFERENCES users(id) ON DELETE RESTRICT,
    decided_at TIMESTAMPTZ,
    note TEXT CHECK (char_length(note) <= 500),
    created_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
    CHECK ((status = 'PENDING') = (decided_at IS NULL))
);
CREATE UNIQUE INDEX one_open_name_change ON name_change_requests (user_id) WHERE status = 'PENDING';

ALTER TABLE name_change_requests ENABLE ROW LEVEL SECURITY;
ALTER TABLE name_change_requests FORCE ROW LEVEL SECURITY;
CREATE POLICY name_change_read ON name_change_requests FOR SELECT TO hellodoctor_api USING (
    user_id = NULLIF(current_setting('app.current_user_id', true), '')::uuid
    OR current_setting('app.current_role', true) = 'ADMIN');
CREATE POLICY name_change_ask ON name_change_requests FOR INSERT TO hellodoctor_api WITH CHECK (
    user_id = NULLIF(current_setting('app.current_user_id', true), '')::uuid
    AND status = 'PENDING');
CREATE POLICY name_change_decide ON name_change_requests FOR UPDATE TO hellodoctor_api
    USING (current_setting('app.current_role', true) = 'ADMIN' AND status = 'PENDING')
    WITH CHECK (current_setting('app.current_role', true) = 'ADMIN');
-- For the deletion of an account only: both names go with it.
CREATE POLICY name_change_erase ON name_change_requests FOR DELETE TO hellodoctor_api
    USING (current_setting('app.current_role', true) = 'ADMIN');
GRANT SELECT, INSERT, DELETE ON name_change_requests TO hellodoctor_api;
GRANT UPDATE (status, decided_by, decided_at, note) ON name_change_requests TO hellodoctor_api;

-- The database keeps the name too, whatever the server code does.
CREATE FUNCTION guard_checked_name() RETURNS trigger
LANGUAGE plpgsql SET search_path = pg_catalog, public AS $$
BEGIN
    IF NEW.full_name IS DISTINCT FROM OLD.full_name
       AND current_setting('app.current_role', true) IS DISTINCT FROM 'ADMIN'
       AND COALESCE(to_jsonb(OLD) ->> 'professional_verification_status',
                    to_jsonb(OLD) ->> 'approval_status') IN ('VERIFIED', 'APPROVED') THEN
        RAISE EXCEPTION 'The name of a checked person changes only after review' USING ERRCODE = '42501';
    END IF;
    RETURN NEW;
END $$;
CREATE TRIGGER doctor_checked_name BEFORE UPDATE OF full_name ON doctor_profiles
    FOR EACH ROW EXECUTE FUNCTION guard_checked_name();
CREATE TRIGGER peer_checked_name BEFORE UPDATE OF full_name ON peer_profiles
    FOR EACH ROW EXECUTE FUNCTION guard_checked_name();
