CREATE OR REPLACE TRIGGER peer_request_admin_change BEFORE UPDATE ON peer_requests
    FOR EACH ROW WHEN (current_setting('app.current_role', true) = 'ADMIN')
    EXECUTE FUNCTION guard_peer_request_admin();
CREATE OR REPLACE TRIGGER peer_request_transition BEFORE UPDATE ON peer_requests
    FOR EACH ROW WHEN (current_setting('app.current_role', true) IS DISTINCT FROM 'ADMIN')
    EXECUTE FUNCTION guard_peer_request_update();
