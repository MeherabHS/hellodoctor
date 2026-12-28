-- The older server cannot finish a Peer Navigator's deletion, and a finished
-- one is a record that must stay.
DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM account_erasure_jobs WHERE profile_kind = 'PEER') THEN
    RAISE EXCEPTION 'Peer Navigators were deleted with this version; their records would be lost';
  END IF;
END $$;
DROP POLICY peer_erasure_frozen ON peer_profiles;
ALTER TABLE account_erasure_jobs DROP CONSTRAINT account_erasure_jobs_profile_kind_check;
ALTER TABLE account_erasure_jobs ADD CONSTRAINT account_erasure_jobs_profile_kind_check
    CHECK (profile_kind IN ('PATIENT', 'DOCTOR'));
