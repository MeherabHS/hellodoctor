-- Bug audit backend item 4 (2026-12-23): the idempotency key hash a booking
-- was made with. Booking runs under the payment-worker role, which cannot
-- write idempotency_records, so a retry whose recorded answer was lost finds
-- its own booking by this key instead of being told the slot is taken. Only
-- the same key matches: another booking attempt for the slot is still a
-- conflict.

ALTER TABLE appointments ADD COLUMN booking_key_hash TEXT;
