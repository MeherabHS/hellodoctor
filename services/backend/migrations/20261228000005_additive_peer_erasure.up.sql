-- A Peer Navigator's account can be deleted like a Patient's or a Doctor's
-- (2026-12-28), and from the request on they cannot write to it any more.
ALTER TABLE account_erasure_jobs DROP CONSTRAINT account_erasure_jobs_profile_kind_check;
ALTER TABLE account_erasure_jobs ADD CONSTRAINT account_erasure_jobs_profile_kind_check
    CHECK (profile_kind IN ('PATIENT', 'DOCTOR', 'PEER'));
CREATE POLICY peer_erasure_frozen ON peer_profiles AS RESTRICTIVE FOR UPDATE TO hellodoctor_api
    USING (current_setting('app.current_role', true) = 'ADMIN' OR NOT EXISTS (
        SELECT 1 FROM account_erasure_jobs j
         WHERE j.profile_kind = 'PEER' AND j.profile_id = peer_profiles.id))
    WITH CHECK (current_setting('app.current_role', true) = 'ADMIN' OR NOT EXISTS (
        SELECT 1 FROM account_erasure_jobs j
         WHERE j.profile_kind = 'PEER' AND j.profile_id = peer_profiles.id));
