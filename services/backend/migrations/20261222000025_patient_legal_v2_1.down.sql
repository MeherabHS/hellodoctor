-- Acceptance evidence is immutable: a website version someone accepted is
-- kept and only stops being offered. Versions nobody accepted are removed,
-- so the up migration can insert them again.
DELETE FROM legal_documents d
 USING (VALUES ('PATIENT_TERMS', '2.1'),
               ('PATIENT_PRIVACY_NOTICE', '2.2'),
               ('PATIENT_DATA_SHARING_CONSENT', '2.2')) AS website(document_type, version)
 WHERE d.document_type::text = website.document_type
   AND d.version = website.version
   AND NOT EXISTS (
       SELECT 1 FROM legal_acceptances a
        WHERE a.document_type = d.document_type AND a.document_version = d.version);

UPDATE legal_documents
   SET is_current = false
 WHERE is_current
   AND document_type IN ('PATIENT_TERMS', 'PATIENT_PRIVACY_NOTICE',
                         'PATIENT_DATA_SHARING_CONSENT', 'PATIENT_DATA_RIGHTS');

-- The versions that were current before the up migration.
UPDATE legal_documents d
   SET is_current = true
  FROM (VALUES ('PATIENT_TERMS', '1.0-afyamkononi'),
               ('PATIENT_PRIVACY_NOTICE', '1.0-afyamkononi'),
               ('PATIENT_DATA_SHARING_CONSENT', '1.0-afyamkononi'),
               ('PATIENT_DATA_RIGHTS', '1.0')) AS previous(document_type, version)
 WHERE d.document_type::text = previous.document_type
   AND d.version = previous.version;

DO $$
DECLARE
    v_restored BIGINT;
BEGIN
    SELECT count(*) INTO v_restored FROM legal_documents
     WHERE is_current
       AND document_type IN ('PATIENT_TERMS', 'PATIENT_PRIVACY_NOTICE',
                             'PATIENT_DATA_SHARING_CONSENT', 'PATIENT_DATA_RIGHTS');
    IF v_restored <> 4 THEN
        RAISE EXCEPTION 'patient legal rollback restored % of 4 previous versions', v_restored;
    END IF;
END $$;

-- Back to the 20,000-character limit. A kept (accepted) 2.2 Privacy Policy is
-- longer, so the restored check then applies to new rows only.
ALTER TABLE legal_documents DROP CONSTRAINT legal_documents_body_check;
DO $$
BEGIN
    IF EXISTS (SELECT 1 FROM legal_documents WHERE char_length(body) > 20000) THEN
        ALTER TABLE legal_documents ADD CONSTRAINT legal_documents_body_check
            CHECK (char_length(body) BETWEEN 1 AND 20000) NOT VALID;
    ELSE
        ALTER TABLE legal_documents ADD CONSTRAINT legal_documents_body_check
            CHECK (char_length(body) BETWEEN 1 AND 20000);
    END IF;
END $$;
