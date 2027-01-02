-- An Admin's own name, which every PDF they save carries beside their email,
-- and what a Founding Admin does in the organisation (product owner,
-- 2027-01-02). The title is only a word for the others to read: admin_level
-- alone decides what an Admin may do. Both stay empty until the Admin writes
-- them on their own page.
ALTER TABLE users
    ADD COLUMN admin_name TEXT,
    ADD COLUMN admin_title TEXT,
    ADD CONSTRAINT users_admin_name CHECK (
        admin_name IS NULL
        OR (role = 'ADMIN' AND char_length(admin_name) BETWEEN 1 AND 100)),
    ADD CONSTRAINT users_admin_title CHECK (
        admin_title IS NULL
        OR (role = 'ADMIN' AND admin_title IN ('TECHNOLOGY_MANAGER', 'IT_ADMIN')));
