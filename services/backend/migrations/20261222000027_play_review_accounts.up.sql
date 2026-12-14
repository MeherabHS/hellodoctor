-- Google Play review accounts (docs/PLAY_REVIEW_ACCESS.md).
--
-- Google's reviewers sign in to both apps on production but cannot receive
-- the emailed sign-in code. A few named accounts, flagged here by a direct
-- database update and also listed in the server's PLAY_REVIEW_ACCOUNTS, take
-- a fixed code until PLAY_REVIEW_UNTIL. Those accounts form a closed group:
-- they only see and reach each other, and real users never see them.

-- 1. The flag. Column grants on users are explicit
--    (20261026000001_canonical_user_isolation), so the API role can neither
--    read nor set it; it is read only through is_play_review_user().
ALTER TABLE users ADD COLUMN is_play_review BOOLEAN NOT NULL DEFAULT false;

CREATE FUNCTION is_play_review_user(target UUID) RETURNS BOOLEAN
LANGUAGE sql STABLE SECURITY DEFINER SET search_path=pg_catalog,public AS $$
    SELECT COALESCE((SELECT u.is_play_review FROM public.users u WHERE u.id = target), false)
$$;
REVOKE ALL ON FUNCTION is_play_review_user(UUID) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION is_play_review_user(UUID)
    TO hellodoctor_api, hellodoctor_auth_worker, hellodoctor_payment_worker;

-- 2. The public doctor directory carries the flag as its last column, so
--    patient-facing queries can keep the two groups apart. Appending a column
--    keeps the view's existing columns and the policies that read it intact.
CREATE OR REPLACE VIEW doctor_public_directory WITH (security_barrier=true) AS
 SELECT d.id,d.full_name,d.license_number,d.license_authority,d.license_country,
 d.primary_specialty,d.experience_years,d.current_hospital,d.qualifications,
 d.is_on_duty,d.is_verified,
 d.professional_verification_status,d.created_at,d.updated_at,u.is_active AS account_active,
 d.profile_picture_size_bytes,d.profile_picture_updated_at,
 u.is_play_review AS review_account
 FROM doctor_profiles d JOIN users u ON u.id=d.user_id
 WHERE d.deleted_at IS NULL AND u.deleted_at IS NULL AND (u.is_active OR current_setting('app.current_role',true)='ADMIN')
 ;

-- 3. Health questions are anonymous (the API role cannot read the author), so
--    each question records at insert which group its author belongs to. The
--    trigger sets it from the author's account (a dependent profile through
--    its guardian) and never lets it change afterwards.
ALTER TABLE health_questions ADD COLUMN review_cohort BOOLEAN NOT NULL DEFAULT false;

CREATE FUNCTION health_questions_review_cohort() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public AS $$
BEGIN
    IF TG_OP = 'UPDATE' THEN
        NEW.review_cohort := OLD.review_cohort;
        RETURN NEW;
    END IF;
    NEW.review_cohort := COALESCE((
        SELECT u.is_play_review
          FROM public.patient_profiles p
          LEFT JOIN public.patient_profiles g ON g.id = p.guardian_patient_id
          JOIN public.users u ON u.id = COALESCE(p.user_id, g.user_id)
         WHERE p.id = NEW.author_patient_id), false);
    RETURN NEW;
END $$;
REVOKE ALL ON FUNCTION health_questions_review_cohort() FROM PUBLIC;
CREATE TRIGGER health_questions_review_cohort BEFORE INSERT OR UPDATE ON health_questions
    FOR EACH ROW EXECUTE FUNCTION health_questions_review_cohort();
GRANT SELECT (review_cohort) ON health_questions TO hellodoctor_api;
