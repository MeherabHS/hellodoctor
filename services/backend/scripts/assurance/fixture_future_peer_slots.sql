-- Scenario fixture (-SetupSql): the canonical snapshot's peer slots were
-- generated relative to its build date (2026-11-17) and age into the past,
-- after which capacity_test refuses CAPACITY_PEER_SHARE > 0. Adds the same
-- 300 slots per capacity-test peer as seed_capacity_peers.sql, starting
-- tomorrow 06:00 UTC relative to the run. Synthetic data only.
INSERT INTO peer_slots (peer_id, start_time, end_time, status)
SELECT pp.id,
       date_trunc('day', now()) + interval '1 day 6 hours' + (i * interval '45 minutes'),
       date_trunc('day', now()) + interval '1 day 6 hours' + (i * interval '45 minutes') + interval '30 minutes',
       'AVAILABLE'
FROM peer_profiles pp
JOIN users u ON u.id = pp.user_id AND u.phone_number LIKE '+25476%'
CROSS JOIN generate_series(0, 299) AS i;
