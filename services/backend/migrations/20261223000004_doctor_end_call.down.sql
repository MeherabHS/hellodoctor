-- Reverses 20261223000004_doctor_end_call.

DROP FUNCTION doctor_end_call(UUID);
ALTER TABLE consultation_sessions DROP COLUMN call_ended_at;
