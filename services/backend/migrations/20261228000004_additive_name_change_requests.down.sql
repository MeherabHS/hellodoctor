-- Names already approved stay; what still waits is dropped with the table.
DROP TRIGGER peer_checked_name ON peer_profiles;
DROP TRIGGER doctor_checked_name ON doctor_profiles;
DROP FUNCTION guard_checked_name();
DROP TABLE name_change_requests;
