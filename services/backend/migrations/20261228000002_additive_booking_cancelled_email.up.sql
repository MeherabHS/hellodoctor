-- An Admin can cancel the booking of a withdrawn Doctor, or of a Patient
-- whose account is switched off (2026-12-28). The Patient hears of it in the
-- app and by email; this allows the email. Every kind of before stays.
ALTER TABLE email_outbox DROP CONSTRAINT email_outbox_email_type_check;
ALTER TABLE email_outbox ADD CONSTRAINT email_outbox_email_type_check
    CHECK (email_type IN (
        'PATIENT_OTP', 'DOCTOR_OTP', 'ADMIN_OTP', 'PASSWORD_RESET_OTP', 'PEER_OTP',
        'PATIENT_WELCOME',
        'DOCTOR_APPLICATION_RECEIVED', 'DOCTOR_APPROVED', 'DOCTOR_REJECTED',
        'PEER_APPLICATION_RECEIVED', 'PEER_APPROVED', 'PEER_REJECTED',
        'PEER_SUSPENDED', 'PEER_REINSTATED',
        'CONSULTATION_CONFIRMED', 'CONSULTATION_RESCHEDULED', 'CONSULTATION_CANCELLED',
        'CONSULTATION_BOOKED_DOCTOR',
        'PEER_SESSION_REQUESTED', 'PEER_SESSION_BOOKED', 'PEER_SESSION_CANCELLED',
        'PEER_SESSION_CONFIRMED', 'PEER_SESSION_DECLINED',
        'PAYMENT_CONFIRMED', 'REFUND_PROCESSED',
        'PASSWORD_CHANGED',
        'ADMIN_INVITATION'
    ));
