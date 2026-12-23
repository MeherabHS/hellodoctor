-- Reverses 20261224000001_campaign_push_every_phone.
-- To go back to the previous image only, do not run this: that image works
-- with these objects in place, and phones would again be refused. Delete the
-- version's row from _sqlx_migrations, so that image starts.

UPDATE public.notification_type_registry
   SET category = 'ENGAGEMENT', optional_engagement = TRUE, quiet_hours_allowed = TRUE
 WHERE notification_type = 'ADMIN_CAMPAIGN';
ALTER TABLE public.notification_device_tokens DROP COLUMN IF EXISTS session_family_id;
DROP TRIGGER IF EXISTS notification_device_requeue ON public.notification_device_tokens;
DROP TRIGGER IF EXISTS notification_device_claim ON public.notification_device_tokens;
DROP FUNCTION IF EXISTS public.requeue_missed_campaigns();
DROP FUNCTION IF EXISTS public.claim_notification_device();
