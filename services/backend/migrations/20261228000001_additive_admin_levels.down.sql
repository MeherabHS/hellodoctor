-- Refuses to run while a Content Admin can sign in: without the level they
-- would have every Admin right.
DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM users WHERE role = 'ADMIN' AND is_active AND admin_level IS DISTINCT FROM 'FOUNDING') THEN
    RAISE EXCEPTION 'Content Admins can still sign in; switch their accounts off first';
  END IF;
END $$;

DELETE FROM notification_templates WHERE template_key = 'consultation_interrupted_doctor';
ALTER TABLE admin_invitations DROP COLUMN admin_level;
ALTER TABLE users
    DROP CONSTRAINT users_admin_level,
    DROP COLUMN admin_level;
