-- Admin campaigns must pop up on every phone (product owner, 2026-12-23).
-- A campaign had reached 2 of 7 accounts. The two triggers and the quiet
-- hours change below were applied to production by hand that day, so every
-- statement here can run again on a database that already has them.

-- 1. A phone belongs to the account signed in on it. Its push token is unique
--    across accounts, so while an earlier account's row held it, the next
--    account's registration was refused and that phone got no pushes.
--    SECURITY DEFINER because row security hides the earlier account's row;
--    only rows for this same phone (same id or token) are removed.
CREATE OR REPLACE FUNCTION public.claim_notification_device() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public AS $fn$
BEGIN
    DELETE FROM public.notification_device_tokens d
     WHERE d.user_id <> NEW.user_id
       AND (d.device_id = NEW.device_id OR d.push_token = NEW.push_token);
    RETURN NEW;
END $fn$;
REVOKE ALL ON FUNCTION public.claim_notification_device() FROM PUBLIC;
DROP TRIGGER IF EXISTS notification_device_claim ON public.notification_device_tokens;
CREATE TRIGGER notification_device_claim BEFORE INSERT OR UPDATE OF push_token
    ON public.notification_device_tokens FOR EACH ROW
    EXECUTE FUNCTION public.claim_notification_device();

-- 2. A campaign that ran out of retries because the account had no phone
--    registered goes out when one registers, for up to 3 days. Never one that
--    was read in the app or may already have reached a phone.
CREATE OR REPLACE FUNCTION public.requeue_missed_campaigns() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public AS $fn$
BEGIN
    UPDATE public.notifications n
       SET delivery_status = 'CREATED', delivery_attempts = 0,
           next_delivery_at = NULL, last_delivery_error = NULL
     WHERE n.user_id = NEW.user_id AND n.type = 'ADMIN_CAMPAIGN'
       AND n.delivery_status = 'FAILED' AND n.next_delivery_at IS NULL
       AND NOT n.delivery_uncertain AND n.read_at IS NULL
       AND n.created_at > clock_timestamp() - interval '3 days';
    RETURN NULL;
END $fn$;
REVOKE ALL ON FUNCTION public.requeue_missed_campaigns() FROM PUBLIC;
DROP TRIGGER IF EXISTS notification_device_requeue ON public.notification_device_tokens;
CREATE TRIGGER notification_device_requeue AFTER INSERT OR UPDATE OF push_token, device_id, enabled
    ON public.notification_device_tokens FOR EACH ROW WHEN (NEW.enabled)
    EXECUTE FUNCTION public.requeue_missed_campaigns();

-- 3. The sign-in that registered the phone, so signing out mutes that phone
--    and not the account's other phones. NULL (registered before this) counts
--    as signed out; the app registers again on its next start.
ALTER TABLE public.notification_device_tokens
    ADD COLUMN IF NOT EXISTS session_family_id UUID;

-- 4. Campaigns ignore the Announcements switch and quiet hours (product owner,
--    2026-12-24). The delivery gate skips every preference for this category;
--    other optional notices keep both.
UPDATE public.notification_type_registry
   SET category = 'TRANSACTIONAL', optional_engagement = FALSE, quiet_hours_allowed = FALSE
 WHERE notification_type = 'ADMIN_CAMPAIGN';
