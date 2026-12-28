-- Two Admin levels (product owner, 2026-12-28). A Founding Admin has every
-- Admin right and chooses the level of each Admin they invite. A Content
-- Admin sees the number cards and manages articles, quizzes and facilities.
--
-- The level is kept on the account. hellodoctor_api may read only the columns
-- of users granted to it one by one, of which this is not one; the sign-in
-- check reads it with every request. An Admin account without a level counts
-- as Content.
ALTER TABLE users
    ADD COLUMN admin_level TEXT,
    ADD CONSTRAINT users_admin_level CHECK (
        admin_level IS NULL
        OR (role = 'ADMIN' AND admin_level IN ('FOUNDING', 'CONTENT')));

-- Every Admin of today keeps every right. Row security would hide accounts
-- without an error, and nobody would be left to manage the others.
DO $$
BEGIN
    IF row_security_active('public.users') THEN
        RAISE EXCEPTION 'This role cannot see every account; run migrations as the owner that bypasses row security';
    END IF;
END $$;
UPDATE users SET admin_level = 'FOUNDING' WHERE role = 'ADMIN';

-- Chosen by the Founding Admin who invites. The application may only revoke
-- or accept an invitation, so its level never changes.
ALTER TABLE admin_invitations
    ADD COLUMN admin_level TEXT NOT NULL DEFAULT 'CONTENT'
        CHECK (admin_level IN ('FOUNDING', 'CONTENT'));

-- What the Doctor reads after a call that dropped for both. The Patient keeps
-- the existing text.
INSERT INTO notification_templates (template_key, locale, category, notification_type, title_template, body_template) VALUES
 ('consultation_interrupted_doctor', 'en', 'CLINICAL', 'CONSULTATION_INTERRUPTED', 'Consultation interrupted', 'The call was cut off. You can still write the prescription and finish the consultation.'),
 ('consultation_interrupted_doctor', 'sw', 'CLINICAL', 'CONSULTATION_INTERRUPTED', 'Ushauri umekatizwa', 'Simu ilikatika. Bado unaweza kuandika agizo la dawa na kukamilisha ushauri.');
