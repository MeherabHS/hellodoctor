// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

//! Rate limiting, implementing the per-scope matrix from
//! `docs/AUTH_SECURITY.md` §9 (global per-IP, OTP, login, booking, uploads, grievances).
//!
//! Fixed-window counters rather than a true sliding log — adequate for
//! abuse/brute-force protection at this scale and far cheaper. `short_memory`
//! counts them in Redis and in this process, so every limit also holds while
//! Redis does not answer.

use crate::error::{AppError, Limited};
use crate::repository::AppState;
use crate::short_memory::{ShortMemory, Underway, ANY_MEMORY, SIGN_IN_MEMORY};
use deadpool_redis::Pool;

/// Redis refuses every write once it is full (`noeviction`), as if it were
/// away. An operator hears of it well before.
const MEMORY_ALERT_PERCENT: u64 = 70;

/// `used_memory` of the reply to `INFO memory` in percent of `maxmemory`;
/// `None` when Redis has no limit.
fn memory_percent(info: &str) -> Option<u64> {
    let value = |name: &str| {
        info.lines().find_map(|line| {
            let value = line.strip_prefix(name)?.strip_prefix(':')?;
            value.trim().parse::<u64>().ok()
        })
    };
    let (used, limit) = (value("used_memory")?, value("maxmemory")?);
    (limit > 0).then(|| used.saturating_mul(100) / limit)
}

/// Background job. An outage is reported where a request meets it, so it is
/// no failure of this job.
pub async fn watch_memory(pool: &Pool) -> Result<(), AppError> {
    let Ok(mut conn) = pool.get().await else {
        return Ok(());
    };
    let info: Result<String, _> = deadpool_redis::redis::cmd("INFO")
        .arg("memory")
        .query_async(&mut conn)
        .await;
    let Some(percent) = info.ok().as_deref().and_then(memory_percent) else {
        return Ok(());
    };
    metrics::gauge!("redis_memory_percent").set(percent as f64);
    if percent >= MEMORY_ALERT_PERCENT {
        crate::system_error::report(crate::system_error::ErrorEvent::new(
            crate::domain::models::ErrorSeverity::Error,
            "REDIS",
            "RateLimitStore",
            "REDIS_MEMORY_HIGH",
            "The memory service (Redis) is nearly full; when it is, it stops working.",
            crate::api::middleware::request_context::request_id(),
        ));
    }
    Ok(())
}

/// Share of the shared code budget (30 a minute) that new patient sign-ups
/// may use (bug audit backend 2, 2026-12-23). Sign-ups come from anyone with
/// any made-up email, so without a share of their own a flood of them used
/// every code and existing patients could not sign in.
pub const REGISTRATION_OTP_DELIVERIES_PER_MIN: u32 = 15;

/// New patient sign-ups allowed per IP address per 15 minutes. Kenyan mobile
/// carriers put many people behind one public address (see
/// `LOGIN_ATTEMPTS_PER_IP_PER_15_MIN`), so this is a volume backstop for one
/// address, not the 5 used for Doctor and Peer Navigator applications.
pub const PATIENT_REGISTRATIONS_PER_IP_PER_15_MIN: u32 = 20;

/// Reserve one delivery across all four budgets atomically. A rejected recipient
/// must not spend the shared provider budget or partially consume other windows.
/// A successful reservation is deliberately retained if dispatch later fails.
pub async fn check_otp_delivery_limit(
    redis: &ShortMemory,
    recipient_hash: &str,
) -> Result<(), AppError> {
    reserve_otp_delivery(redis, recipient_hash, false).await
}

/// As [`check_otp_delivery_limit`], and also within the sign-up share
/// ([`REGISTRATION_OTP_DELIVERIES_PER_MIN`]), in the same atomic reservation.
pub async fn check_registration_otp_delivery_limit(
    redis: &ShortMemory,
    recipient_hash: &str,
) -> Result<(), AppError> {
    reserve_otp_delivery(redis, recipient_hash, true).await
}

async fn reserve_otp_delivery(
    redis: &ShortMemory,
    recipient_hash: &str,
    registration: bool,
) -> Result<(), AppError> {
    let mut budgets = vec![
        ("ratelimit:otp-delivery:global".to_owned(), 30u32, 60u64),
        (
            format!("ratelimit:otp-delivery:cooldown:{recipient_hash}"),
            1,
            60,
        ),
        (
            format!("ratelimit:otp-delivery:rolling:{recipient_hash}"),
            3,
            900,
        ),
        (
            format!("ratelimit:otp-delivery:daily:{recipient_hash}"),
            20,
            86_400,
        ),
    ];
    if registration {
        budgets.push((
            "ratelimit:otp-delivery:global:registration".to_owned(),
            REGISTRATION_OTP_DELIVERIES_PER_MIN,
            60,
        ));
    }
    match redis.reserve(&budgets, SIGN_IN_MEMORY).await? {
        0 => Ok(()),
        wait => Err(too_many(wait)),
    }
}

fn too_many(wait: u64) -> AppError {
    AppError::RateLimitExceeded(Limited {
        message: "Too many requests — please slow down and try again shortly.".into(),
        wait,
    })
}

/// One use of a limit that stops one person from using too much.
pub async fn check_and_increment(
    redis: &ShortMemory,
    key: &str,
    limit: u32,
    window_secs: u64,
) -> Result<(), AppError> {
    let count = redis.count(key, window_secs, ANY_MEMORY).await?;
    if count > limit {
        // The limits of a minute are the ones a flood hits: no second question
        // to Redis for those.
        let wait = if window_secs > 60 {
            redis.left(key).await
        } else {
            60
        };
        return Err(too_many(wait));
    }
    Ok(())
}

/// As [`check_and_increment`], for a limit that stops guessing: a server that
/// restarted while Redis is away refuses until it knows enough again.
pub async fn check_sign_in_limit(
    redis: &ShortMemory,
    key: &str,
    limit: u32,
    window_secs: u64,
) -> Result<(), AppError> {
    let count = redis.count(key, window_secs, SIGN_IN_MEMORY).await?;
    if count > limit {
        return Err(too_many(redis.left(key).await));
    }
    Ok(())
}

/// Failure-only lockout (e.g. re-entering a password to confirm a sensitive
/// action): successes never count, so honest use is never throttled, while
/// guessing stops after `limit` wrong answers per window.
pub async fn ensure_failures_below(
    redis: &ShortMemory,
    key: &str,
    limit: u32,
) -> Result<(), AppError> {
    if redis.counted(key, SIGN_IN_MEMORY).await? >= limit {
        return Err(AppError::RateLimitExceeded(Limited {
            message: "Too many wrong attempts. Try again in 15 minutes.".into(),
            wait: redis.left(key).await,
        }));
    }
    Ok(())
}

/// Records one failure for [`ensure_failures_below`].
pub async fn record_failure(
    redis: &ShortMemory,
    key: &str,
    window_secs: u64,
) -> Result<(), AppError> {
    redis
        .count(key, window_secs, SIGN_IN_MEMORY)
        .await
        .map(drop)
}

/// Global per-IP ceiling applied to every request (120 req/min/IP per §9 by
/// default). An outage of Redis never disables it.
///
/// Configurable (`GLOBAL_IP_RATE_LIMIT_PER_MIN`, default 120) specifically so
/// a single-origin load-testing tool (`examples/load_test.rs`) — which,
/// unlike real distributed user traffic, necessarily sends every simulated
/// user's requests from the one real IP of the machine running it — can be
/// pointed at a deliberately raised ceiling to measure the *application's*
/// throughput ceiling instead of immediately re-measuring this already-known,
/// already-deliberate control. The production default is unchanged.
pub async fn check_global_ip_limit(state: &AppState, ip: &str) -> Result<(), AppError> {
    let key = format!("ratelimit:global:{ip}");
    let limit = state.config.global_ip_rate_limit_per_min;
    check_and_increment(&state.redis, &key, limit, 60).await
}

/// Sign-in and password-reset attempts allowed per IP address per 15 minutes,
/// successful or not (2026-11-18; was 5). Mobile carriers in Kenya put many
/// users behind one public IP (CGNAT), so 5 locked out everyone behind a
/// busy carrier address after a handful of ordinary sign-ins. Brute force is
/// stopped by `ip_jail` instead, unchanged: an account locks after 5 failed
/// attempts from any IP, and an IP that fails against 20 different accounts
/// is slowed to a few sign-ins a minute. This remains a volume backstop for
/// one address.
pub const LOGIN_ATTEMPTS_PER_IP_PER_15_MIN: u32 = 300;

/// Volume backstop per IP for sign-in endpoints.
pub async fn check_login_attempt_limit(redis: &ShortMemory, ip: &str) -> Result<(), AppError> {
    check_sign_in_limit(
        redis,
        &format!("ratelimit:login:{ip}"),
        LOGIN_ATTEMPTS_PER_IP_PER_15_MIN,
        900,
    )
    .await
}

/// Resource-exhaustion guard.
pub async fn check_booking_limit(redis: &ShortMemory, user_id: &str) -> Result<(), AppError> {
    check_and_increment(redis, &format!("ratelimit:booking:{user_id}"), 10, 3600).await
}

/// Tapping times while choosing one. Over the limit a time is simply not
/// kept while the patient confirms; booking has its own limit.
pub async fn check_slot_hold_limit(redis: &ShortMemory, user_id: &str) -> Result<(), AppError> {
    check_and_increment(redis, &format!("ratelimit:slothold:{user_id}"), 30, 600).await
}

/// Resource-exhaustion guard.
pub async fn check_upload_limit(redis: &ShortMemory, user_id: &str) -> Result<(), AppError> {
    check_and_increment(redis, &format!("ratelimit:upload:{user_id}"), 10, 600).await
}

/// Bounds how many upload requests from the SAME account can be *in flight*
/// at once — distinct from `check_upload_limit`'s count-over-a-window
/// budget, which does nothing to stop a single account from firing several
/// of its own allotted requests concurrently. Without this, one low-
/// privilege account could occupy all of `UploadSecurityService`'s
/// process-wide 4-permit sanitize semaphore by itself
/// (h03-upload-tx-lock-held-across-semaphore-throttled-sanitize). The place is
/// free again when the returned value is dropped.
pub async fn acquire_upload_concurrency(
    redis: &ShortMemory,
    user_id: &str,
    max_concurrent: u32,
) -> Result<Underway, AppError> {
    let key = format!("ratelimit:upload:inflight:{user_id}");
    let (uploads, upload) = redis.begin(key, 120).await?;
    if uploads > max_concurrent {
        return Err(AppError::RateLimitExceeded(
            "Too many uploads in progress for this account — please wait for earlier uploads to finish.".into(),
        ));
    }
    Ok(upload)
}

/// Resource-exhaustion guard.
pub async fn check_grievance_limit(redis: &ShortMemory, user_id: &str) -> Result<(), AppError> {
    check_and_increment(redis, &format!("ratelimit:grievance:{user_id}"), 3, 86400).await
}

/// Resource-exhaustion / spam guard for the 24-hour clinical chat. Added
/// after a security audit found `send_chat_message` was the only
/// patient/doctor-facing write endpoint with no rate limiter at all — unlike
/// `check_booking_limit`/`check_grievance_limit` this is a genuinely
/// interactive, two-way channel (a real consultation can reasonably involve
/// several dozen short back-and-forth messages), so a tight hourly cap in
/// the style of booking (10/3600s) would break ordinary clinical use. 40
/// messages per 5-minute window comfortably covers real human typing pace
/// (well under 1 message every 7.5s sustained) while still bounding a
/// scripted flood that would otherwise cheaply spam the other party and
/// burn DB/storage writes for the 24h duration of a conversation. Keyed by
/// sender, not by conversation, since a sender could otherwise spread the
/// same flood across several of their own conversations.
pub async fn check_chat_message_limit(state: &AppState, user_id: &str) -> Result<(), AppError> {
    check_and_increment(&state.redis, &format!("ratelimit:chat:{user_id}"), 40, 300).await
}

/// Patient question submissions are durable writes, unlike browsing the feed.
/// Key by account so switching dependent profiles cannot multiply the budget.
pub async fn check_question_submission_limit(
    redis: &ShortMemory,
    user_id: &str,
) -> Result<(), AppError> {
    check_and_increment(redis, &format!("ratelimit:question:{user_id}"), 10, 3600).await
}

/// Bound creation of family profiles independently from ordinary profile edits.
pub async fn check_dependent_creation_limit(
    redis: &ShortMemory,
    user_id: &str,
) -> Result<(), AppError> {
    check_and_increment(redis, &format!("ratelimit:dependent:{user_id}"), 10, 3600).await
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_reply_about_memory_is_read_in_percent() {
        let info = "used_memory:47185920\r\nused_memory_human:45.00M\r\nmaxmemory:67108864\r\n";
        assert_eq!(memory_percent(info), Some(70));
        assert_eq!(memory_percent("used_memory:5\r\nmaxmemory:0\r\n"), None);
        assert_eq!(memory_percent(""), None);
    }
}
