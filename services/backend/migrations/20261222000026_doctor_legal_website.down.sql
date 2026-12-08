-- Acceptance evidence is immutable: a website version someone accepted is
-- kept and only stops being offered. Versions nobody accepted are removed,
-- so the up migration can insert them again.
DELETE FROM legal_documents d
 USING (VALUES ('DOCTOR_TERMS', '2.2'),
               ('PRIVACY_NOTICE', '1.1')) AS website(document_type, version)
 WHERE d.document_type::text = website.document_type
   AND d.version = website.version
   AND NOT EXISTS (
       SELECT 1 FROM legal_acceptances a
        WHERE a.document_type = d.document_type AND a.document_version = d.version);

UPDATE legal_documents
   SET is_current = false
 WHERE is_current
   AND document_type IN ('DOCTOR_TERMS', 'PRIVACY_NOTICE');

-- The versions that were current before the up migration.
UPDATE legal_documents
   SET is_current = true
 WHERE version = '1.0-afyamkononi'
   AND document_type IN ('DOCTOR_TERMS', 'PRIVACY_NOTICE');

DO $$
DECLARE
    v_restored BIGINT;
BEGIN
    SELECT count(*) INTO v_restored FROM legal_documents
     WHERE is_current AND document_type IN ('DOCTOR_TERMS', 'PRIVACY_NOTICE');
    IF v_restored <> 2 THEN
        RAISE EXCEPTION 'doctor legal rollback restored % of 2 previous versions', v_restored;
    END IF;
END $$;
