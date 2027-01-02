-- Three questions that read a whole table every time they were asked.

-- The Activity Log shows the newest entries, and its table only ever grows.
CREATE INDEX idx_audit_events_newest ON audit_events (created_at DESC, id DESC);

-- Every minute the scheduler looks for accepted peer sessions nobody came to.
-- Only those still open are in here: a handful, however many there have been.
CREATE INDEX idx_peer_requests_open ON peer_requests (slot_id)
    WHERE status = 'ACCEPTED' AND missed_at IS NULL;

-- The visits completed today, on the Admin's dashboard.
CREATE INDEX idx_appointments_completed_at ON appointments (completed_at)
    WHERE status = 'COMPLETED';
