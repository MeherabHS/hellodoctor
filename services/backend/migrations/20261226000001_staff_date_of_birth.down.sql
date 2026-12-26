-- Refuses to run while a date of birth is stored: going back would lose it.
DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM users WHERE date_of_birth IS NOT NULL) THEN
    RAISE EXCEPTION 'Dates of birth are stored; removing the column would lose them';
  END IF;
END $$;

DROP FUNCTION fn_admin_staff_date_of_birth(uuid);
ALTER TABLE users
    DROP CONSTRAINT users_date_of_birth_staff,
    DROP COLUMN date_of_birth;
