-- Finishes deletions of Patients from before 2026-12-28, the way the server
-- does it for new ones. Run it once, by hand, as the database owner, on the
-- version that brought 20261228000005 and 20261228000006, after
-- old_deletions_look.sql and a fresh backup. All or nothing; a second run
-- finds nothing left to do. Visits, prescriptions and messages stay.
--
--   * Support requests no longer show the first name, initial and age range.
--   * Family members of a deleted Patient get a deletion of their own. The
--     server carries it out within minutes, with their photo, and logs it.
DO $$
DECLARE
    patient uuid;
BEGIN
    PERFORM set_config('app.current_role', 'ADMIN', true);
    FOR patient IN
        SELECT DISTINCT r.patient_id FROM peer_requests r
          JOIN account_erasure_jobs j ON j.profile_kind = 'PATIENT' AND j.profile_id = r.patient_id
         WHERE j.state = 'COMPLETED'
           AND (r.patient_display_name <> 'Deleted patient' OR r.patient_age_range IS NOT NULL)
    LOOP
        PERFORM fn_admin_forget_peer_request_names(patient);
        INSERT INTO audit_events (actor_role, action, resource_type, resource_id, result, reason)
        VALUES ('ADMIN', 'DATA_RIGHTS_OLD_NAMES_REMOVED', 'PATIENT_PROFILE', patient, 'SUCCESS',
                'Finished a deletion from before 2026-12-28.');
    END LOOP;

    INSERT INTO account_erasure_jobs (id, profile_kind, profile_id, user_id, requested_by, photo_key, photo_bucket)
    SELECT gen_random_uuid(), 'PATIENT', m.id, j.user_id, j.requested_by,
           m.profile_picture_object_key, m.profile_picture_bucket
      FROM patient_profiles m
      JOIN account_erasure_jobs j ON j.profile_kind = 'PATIENT' AND j.profile_id = m.guardian_patient_id
     WHERE j.state = 'COMPLETED'
    ON CONFLICT (profile_kind, profile_id) DO NOTHING;
END $$;
