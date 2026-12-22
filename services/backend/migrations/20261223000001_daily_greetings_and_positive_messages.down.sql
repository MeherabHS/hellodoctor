-- Reverses 20261223000001_daily_greetings_and_positive_messages.

ALTER TABLE notification_preferences ALTER COLUMN greeting_notifications_enabled SET DEFAULT FALSE;

DELETE FROM notification_templates WHERE template_key IN (
    'patient_week_greeting', 'doctor_week_greeting', 'peer_greeting', 'peer_week_greeting'
) OR template_key LIKE 'positive\_message\_%';

UPDATE notification_templates SET title_template = 'Good morning', body_template = 'Good morning! Wishing you a healthy week ahead with AfyaMkononi.'
 WHERE template_key = 'patient_greeting' AND locale = 'en';
UPDATE notification_templates SET title_template = 'Habari za asubuhi', body_template = 'Habari za asubuhi! Tunakutakia wiki njema na yenye afya na AfyaMkononi.'
 WHERE template_key = 'patient_greeting' AND locale = 'sw';
UPDATE notification_templates SET title_template = 'Good morning, Doctor', body_template = 'Good morning! Wishing you a productive week ahead with AfyaMkononi.'
 WHERE template_key = 'doctor_greeting' AND locale = 'en';
UPDATE notification_templates SET title_template = 'Habari za asubuhi, Daktari', body_template = 'Habari za asubuhi! Tunakutakia wiki yenye mafanikio na AfyaMkononi.'
 WHERE template_key = 'doctor_greeting' AND locale = 'sw';

DELETE FROM notifications WHERE type IN ('PEER_GREETING', 'POSITIVE_MESSAGE');
ALTER TABLE notifications DROP CONSTRAINT notifications_type_check;
ALTER TABLE notifications ADD CONSTRAINT notifications_type_check CHECK (type IN (
    'REGISTRATION_SUBMITTED', 'REGISTRATION_VERIFIED', 'REGISTRATION_REJECTED',
    'PROFESSIONAL_VERIFICATION_REVOKED', 'ACCOUNT_SUSPENDED', 'ACCOUNT_REACTIVATED',
    'ACCOUNT_UPDATED', 'BOOKING_HOLD_CREATED', 'BOOKING_HOLD_ONE_MINUTE',
    'BOOKING_HOLD_EXPIRED', 'BOOKING_CONFIRMED', 'BOOKING_POSTPONED',
    'BOOKING_RESCHEDULED', 'BOOKING_CANCELLED', 'PAYMENT_HOLD_UPDATED',
    'CONSULTATION_REMINDER_15M', 'CONSULTATION_READY', 'CONSULTATION_REJOIN',
    'CONSULTATION_INTERRUPTED', 'CONSULTATION_NEEDS_REVIEW',
    'CHAT_MESSAGE', 'NEW_CHAT_MESSAGE', 'DOCTOR_REPLY', 'PRESCRIPTION_AVAILABLE',
    'MEDICAL_RECORD_UPDATED', 'EARNING_CREDITED', 'PAYOUT_PAID',
    'DAILY_CONSULTATION_SUMMARY', 'PATIENT_GREETING', 'HOLIDAY_GREETING',
    'BIRTHDAY_GREETING', 'WELCOME_GREETING', 'HEALTH_EDUCATION',
    'SERVICE_ANNOUNCEMENT', 'MAINTENANCE', 'ADMIN_CAMPAIGN',
    'ARTICLE_STATUS_CHANGED',
    'REFUND_APPROVED', 'REFUND_PROCESSING', 'REFUND_COMPLETED',
    'CONSULTATION_COMPLETED', 'CONSULTATION_RECOVERY_RESOLVED',
    'DOCTOR_GREETING', 'FIRST_CONSULTATION_MILESTONE', 'NEW_ARTICLE_PUBLISHED',
    'PEER_REQUEST_NEW', 'PEER_REQUEST_ACCEPTED', 'PEER_REQUEST_DECLINED', 'PEER_REQUEST_CANCELLED',
    'RX_WINDOW_CLOSING', 'PRESCRIPTION_CORRECTED',
    'PEER_REFERRAL'
));
DELETE FROM notification_type_registry WHERE notification_type IN ('PEER_GREETING', 'POSITIVE_MESSAGE');
