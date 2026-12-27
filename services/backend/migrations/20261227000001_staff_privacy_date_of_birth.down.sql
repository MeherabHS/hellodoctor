-- Acceptance evidence is immutable: a version someone accepted is kept and
-- only stops being offered; one that nobody accepted is removed.
DELETE FROM legal_documents d
 USING (VALUES ('PRIVACY_NOTICE', '1.2'),
               ('PEER_PRIVACY_NOTICE', '1.1')) AS later(document_type, version)
 WHERE d.document_type::text = later.document_type
   AND d.version = later.version
   AND NOT EXISTS (
       SELECT 1 FROM legal_acceptances a
        WHERE a.document_type = d.document_type AND a.document_version = d.version);

UPDATE legal_documents
   SET is_current = false
 WHERE is_current
   AND document_type IN ('PRIVACY_NOTICE', 'PEER_PRIVACY_NOTICE');

UPDATE legal_documents d
   SET is_current = true
  FROM (VALUES ('PRIVACY_NOTICE', '1.1'),
               ('PEER_PRIVACY_NOTICE', '1.0')) AS earlier(document_type, version)
 WHERE d.document_type::text = earlier.document_type
   AND d.version = earlier.version;

DO $$
DECLARE
    v_restored BIGINT;
BEGIN
    SELECT count(*) INTO v_restored FROM legal_documents
     WHERE is_current AND document_type IN ('PRIVACY_NOTICE', 'PEER_PRIVACY_NOTICE');
    IF v_restored <> 2 THEN
        RAISE EXCEPTION 'staff privacy rollback restored % of 2 previous versions', v_restored;
    END IF;
END $$;
