-- Date of birth of a Doctor or a Peer Navigator, asked by the Care app at
-- sign-up (product owner, 2026-12-26). Accounts made before, and by versions
-- that do not ask, have none.
--
-- It is kept on the account, not on the profile. Patients may read the row of
-- an approved Peer Navigator, while users has forced row security and
-- hellodoctor_api may read only the columns granted to it one by one, of
-- which this is not one.
--
-- Only an adult's date can be stored, whatever the application does: 18 on
-- the day the account was made, by Kenya's date.
ALTER TABLE users
    ADD COLUMN date_of_birth DATE,
    ADD CONSTRAINT users_date_of_birth_staff CHECK (
        date_of_birth IS NULL
        OR (role IN ('DOCTOR', 'PEER')
            AND date_of_birth >= DATE '1900-01-01'
            AND date_of_birth <= (created_at AT TIME ZONE 'Africa/Nairobi')::date - INTERVAL '18 years'));

-- The one way for the application to read it: an Admin, one person at a time,
-- from the two record views that leave an audit row.
CREATE FUNCTION fn_admin_staff_date_of_birth(p_user uuid)
RETURNS date
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, public AS $$
    SELECT u.date_of_birth FROM public.users u
    WHERE u.id = p_user AND current_setting('app.current_role', true) = 'ADMIN'
$$;
REVOKE ALL ON FUNCTION fn_admin_staff_date_of_birth(uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION fn_admin_staff_date_of_birth(uuid) TO hellodoctor_api;
