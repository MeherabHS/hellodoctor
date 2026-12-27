-- The privacy notices Doctors and Peer Navigators accept at sign-up now say
-- that their date of birth is held (asked for since 20261226000001; wording
-- approved by the product owner, 2026-12-27):
--   PRIVACY_NOTICE       1.1 -> 1.2   <- /doctor-privacy
--   PEER_PRIVACY_NOTICE  1.0 -> 1.1   <- /peer-navigator-privacy
-- Each new version is the one before it plus that item, so nothing else can
-- change. Earlier versions and every acceptance of them stay as recorded;
-- existing accounts are not asked again, as in 20261222000026.
INSERT INTO legal_documents (document_type, version, title, required, is_current, body)
SELECT earlier.document_type, later.version, earlier.title, earlier.required, false,
       replace(replace(earlier.body, later.old_label, later.label), later.anchor, later.anchor || later.item)
  FROM (VALUES
        ('PRIVACY_NOTICE', '1.1', '1.2',
         'Version 1.1 · Updated: December 8, 2026',
         'Version 1.2 · Updated: December 27, 2026',
         E'- your full name, email address and phone number;\n',
         E'- your date of birth, to confirm that you are 18 or older and to verify your identity (only AfyaMkononi Admins can see it);\n'),
        ('PEER_PRIVACY_NOTICE', '1.0', '1.1',
         'Peer Navigator Privacy Notice (v1.0)',
         'Peer Navigator Privacy Notice (v1.1)',
         'Your full name, email address, phone number, county, optional organisation and profile text; ',
         'your date of birth, to confirm that you are 18 or older and to verify your identity (only AfyaMkononi Admins can see it); ')
       ) AS later(document_type, old_version, version, old_label, label, anchor, item)
  JOIN legal_documents AS earlier
    ON earlier.document_type::text = later.document_type AND earlier.version = later.old_version
-- A version kept by a rollback because someone accepted it is the same text.
ON CONFLICT (document_type, version) DO NOTHING;

UPDATE legal_documents
   SET is_current = false
 WHERE is_current
   AND document_type IN ('PRIVACY_NOTICE', 'PEER_PRIVACY_NOTICE');

UPDATE legal_documents d
   SET is_current = true
  FROM (VALUES ('PRIVACY_NOTICE', '1.2', '%Version 1.2 · Updated: December 27, 2026%'),
               ('PEER_PRIVACY_NOTICE', '1.1', '%(v1.1)%')) AS later(document_type, version, label)
 WHERE d.document_type::text = later.document_type
   AND d.version = later.version
   AND d.body LIKE later.label
   AND d.body LIKE '%your date of birth, to confirm that you are 18 or older%';

DO $$
DECLARE
    v_current BIGINT;
BEGIN
    SELECT count(*) INTO v_current FROM legal_documents
     WHERE is_current AND document_type IN ('PRIVACY_NOTICE', 'PEER_PRIVACY_NOTICE');
    IF v_current <> 2 THEN
        RAISE EXCEPTION 'date of birth was added to % of 2 staff privacy notices', v_current;
    END IF;
END $$;
