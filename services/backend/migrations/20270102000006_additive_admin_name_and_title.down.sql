ALTER TABLE users
    DROP CONSTRAINT users_admin_title,
    DROP CONSTRAINT users_admin_name,
    DROP COLUMN admin_title,
    DROP COLUMN admin_name;
