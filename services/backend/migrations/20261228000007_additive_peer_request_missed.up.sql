-- Recording a missed peer session (2026-12-28). The scheduler marks it with
-- `missed_at` in the system context, which counts as an Admin. That mark is
-- none of the two things an Admin may do, so it stays with the guard that has
-- always checked it: nothing but the mark may change.
CREATE OR REPLACE TRIGGER peer_request_transition BEFORE UPDATE ON peer_requests
    FOR EACH ROW WHEN (current_setting('app.current_role', true) IS DISTINCT FROM 'ADMIN'
                       OR NEW.missed_at IS DISTINCT FROM OLD.missed_at)
    EXECUTE FUNCTION guard_peer_request_update();
CREATE OR REPLACE TRIGGER peer_request_admin_change BEFORE UPDATE ON peer_requests
    FOR EACH ROW WHEN (current_setting('app.current_role', true) = 'ADMIN'
                       AND NEW.missed_at IS NOT DISTINCT FROM OLD.missed_at)
    EXECUTE FUNCTION guard_peer_request_admin();
