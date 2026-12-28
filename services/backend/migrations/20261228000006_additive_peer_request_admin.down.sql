DROP POLICY peer_requests_not_while_deleted ON peer_requests;
DROP FUNCTION fn_admin_forget_peer_request_names(uuid);
DROP FUNCTION fn_admin_cancel_peer_session(uuid);
DROP TRIGGER peer_slot_admin_change ON peer_slots;
DROP FUNCTION guard_peer_slot_admin();
DROP TRIGGER peer_request_admin_change ON peer_requests;
DROP FUNCTION guard_peer_request_admin();
CREATE OR REPLACE TRIGGER peer_slot_transition BEFORE UPDATE ON peer_slots
    FOR EACH ROW EXECUTE FUNCTION guard_peer_slot_update();
CREATE OR REPLACE TRIGGER peer_request_transition BEFORE UPDATE ON peer_requests
    FOR EACH ROW EXECUTE FUNCTION guard_peer_request_update();
