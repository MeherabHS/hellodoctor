-- What deletions from before 2026-12-28 left behind; changes nothing. Shows
-- four counts and no name. The last one needs no action: such addresses go
-- with the rows they stand in, 90 days after the email.
SELECT
    (SELECT count(*) FROM account_erasure_jobs
      WHERE profile_kind = 'PATIENT' AND state = 'COMPLETED') AS deleted_patients,
    (SELECT count(*) FROM peer_requests r
       JOIN account_erasure_jobs j ON j.profile_kind = 'PATIENT' AND j.profile_id = r.patient_id
      WHERE j.state = 'COMPLETED'
        AND (r.patient_display_name <> 'Deleted patient' OR r.patient_age_range IS NOT NULL)) AS requests_with_a_name,
    (SELECT count(*) FROM patient_profiles m
       JOIN account_erasure_jobs j ON j.profile_kind = 'PATIENT' AND j.profile_id = m.guardian_patient_id
      WHERE j.state = 'COMPLETED'
        AND NOT EXISTS (SELECT 1 FROM account_erasure_jobs own
                         WHERE own.profile_kind = 'PATIENT' AND own.profile_id = m.id)) AS family_members,
    (SELECT count(*) FROM email_outbox e
      WHERE e.recipient_email <> ''
        AND NOT EXISTS (SELECT 1 FROM users u WHERE lower(u.email) = lower(e.recipient_email))) AS addresses_without_an_account;
