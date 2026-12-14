-- Reverses 20261222000027_play_review_accounts.

REVOKE SELECT (review_cohort) ON health_questions FROM hellodoctor_api;
DROP TRIGGER health_questions_review_cohort ON health_questions;
DROP FUNCTION health_questions_review_cohort();
ALTER TABLE health_questions DROP COLUMN review_cohort;

-- A view cannot lose a column through CREATE OR REPLACE, so it is recreated
-- as 20261222000024 left it, with the two policies that read it.
DROP POLICY doctor_articles_published_read ON doctor_articles;
DROP POLICY peer_referrals_insert ON peer_referrals;
DROP VIEW doctor_public_directory;
CREATE VIEW doctor_public_directory WITH (security_barrier=true) AS
 SELECT d.id,d.full_name,d.license_number,d.license_authority,d.license_country,
 d.primary_specialty,d.experience_years,d.current_hospital,d.qualifications,
 d.is_on_duty,d.is_verified,
 d.professional_verification_status,d.created_at,d.updated_at,u.is_active AS account_active,
 d.profile_picture_size_bytes,d.profile_picture_updated_at
 FROM doctor_profiles d JOIN users u ON u.id=d.user_id
 WHERE d.deleted_at IS NULL AND u.deleted_at IS NULL AND (u.is_active OR current_setting('app.current_role',true)='ADMIN')
 ;
GRANT SELECT ON doctor_public_directory TO hellodoctor_api;
CREATE POLICY doctor_articles_published_read ON doctor_articles FOR SELECT USING (
    status='PUBLISHED' AND current_setting('app.current_role',true) IN ('PATIENT','DOCTOR','ADMIN')
    AND EXISTS (SELECT 1 FROM doctor_public_directory d WHERE d.id=author_id
      AND d.professional_verification_status='VERIFIED' AND d.account_active)
);
CREATE POLICY peer_referrals_insert ON peer_referrals FOR INSERT TO hellodoctor_api WITH CHECK (
    current_setting('app.current_role', true) = 'PEER'
    AND peer_user_id = NULLIF(current_setting('app.current_user_id', true), '')::uuid
    AND EXISTS (SELECT 1 FROM peer_requests r
                 WHERE r.id = peer_referrals.request_id
                   AND r.peer_user_id = peer_referrals.peer_user_id
                   AND r.peer_id = peer_referrals.peer_id
                   AND r.patient_id = peer_referrals.patient_id
                   AND r.patient_user_id = peer_referrals.patient_user_id
                   AND r.status IN ('ACCEPTED', 'COMPLETED'))
    AND EXISTS (SELECT 1 FROM doctor_public_directory d
                 WHERE d.id = peer_referrals.doctor_id
                   AND d.professional_verification_status = 'VERIFIED'
                   AND d.account_active));

REVOKE ALL ON FUNCTION is_play_review_user(UUID) FROM hellodoctor_api, hellodoctor_auth_worker, hellodoctor_payment_worker;
DROP FUNCTION is_play_review_user(UUID);
ALTER TABLE users DROP COLUMN is_play_review;
