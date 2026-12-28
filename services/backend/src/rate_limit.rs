// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

//! Redis-backed rate limiting, implementing the per-scope matrix from
//! `docs/AUTH_SECURITY.md` §9 (global per-IP, OTP, login, booking, uploads, grievances).
//!
//! Fixed-window counters (INCR + EXPIRE-once) rather than a true sliding log — adequate
//! for abuse/brute-force protection at this scale and far cheaper than a sorted-set
//! sliding window per request.

use crate::error::AppError;
use crate::repository::AppState;
use deadpool_redis::Pool;
use parking_lot::Mutex;
use std::collections::HashMap;
use std::time::{Duration, Instant};

/// The same limits, counted in this process for the few requests that keep
/// working while Redis does not answer (`admission::WithoutRedis`). One
/// backend process serves everyone, so this counts as strictly as Redis does;
/// with more of them each would count for itself.
#[derive(Default)]
pub struct LocalLimits {
    /// Uses so far and the end of the window, per key.
    counts: Mutex<HashMap<String, (u32, Instant)>>,
    redis_rests_until: Mutex<Option<Instant>>,
}

/// With more keys than this in one window, further ones are refused.
const LOCAL_KEYS: usize = 20_000;
/// After a failure, requests that can do without Redis stop waiting for it
/// for this long. All others keep asking it.
const REDIS_REST: Duration = Duration::from_secs(2);

impl LocalLimits {
    pub fn redis_failed(&self) {
        *self.redis_rests_until.lock() = Some(Instant::now() + REDIS_REST);
    }

    pub fn redis_rests(&self) -> bool {
        let until = *self.redis_rests_until.lock();
        until.is_some_and(|until| Instant::now() < until)
    }

    pub fn take(&self, key: &str, limit: u32, window_secs: u64) -> Result<(), AppError> {
        self.take_at(Instant::now(), key, limit, window_secs)
    }

    fn take_at(
        &self,
        now: Instant,
        key: &str,
        limit: u32,
        window_secs: u64,
    ) -> Result<(), AppError> {
        let mut counts = self.counts.lock();
        if counts.len() >= LOCAL_KEYS && !counts.contains_key(key) {
            counts.retain(|_, (_, ends)| *ends > now);
            if counts.len() >= LOCAL_KEYS {
                return Err(AppError::rate_limit_service_unavailable(
                    "Too many keys to count without Redis.".into(),
                ));
            }
        }
        let fresh = (0, now + Duration::from_secs(window_secs));
        let entry = counts.entry(key.to_owned()).or_insert(fresh);
        if entry.1 <= now {
            *entry = fresh;
        }
        entry.0 = entry.0.saturating_add(1);
        if entry.0 > limit {
            return Err(AppError::RateLimitExceeded(
                "Too many requests — please slow down and try again shortly.".into(),
            ));
        }
        Ok(())
    }
}

/// Redis refuses every write once it is full (`noeviction`): sign-ins,
/// bookings and uploads would stop. An operator hears of it well before.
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
            "The memory service (Redis) is nearly full; when it is, sign-ins stop.",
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
pub async fn check_otp_delivery_limit(pool: &Pool, recipient_hash: &str) -> Result<(), AppError> {
    reserve_otp_delivery(pool, recipient_hash, false).await
}

/// As [`check_otp_delivery_limit`], and also within the sign-up share
/// ([`REGISTRATION_OTP_DELIVERIES_PER_MIN`]), in the same atomic reservation.
pub async fn check_registration_otp_delivery_limit(
    pool: &Pool,
    recipient_hash: &str,
) -> Result<(), AppError> {
    reserve_otp_delivery(pool, recipient_hash, true).await
}

async fn reserve_otp_delivery(
    pool: &Pool,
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
    let reserve = async {
        let mut conn = pool.get().await.map_err(|e| {
            AppError::rate_limit_service_unavailable(format!("Rate limiter store unavailable: {e}"))
        })?;
        let mut command = deadpool_redis::redis::cmd("EVAL");
        command
            .arg(
                r#"
local n = #KEYS
for i = 1, n do
    local value = redis.call('GET', KEYS[i])
    local count = 0
    if value then count = tonumber(value) end
    if not count or count < 0 or count ~= math.floor(count) then
        return redis.error_reply('Invalid delivery budget counter')
    end
    if count >= tonumber(ARGV[i]) then return 0 end
end
for i = 1, n do
    local count = redis.call('INCR', KEYS[i])
    if count == 1 then redis.call('EXPIRE', KEYS[i], tonumber(ARGV[n + i])) end
end
return 1
"#,
            )
            .arg(budgets.len());
        for (key, _, _) in &budgets {
            command.arg(key);
        }
        for (_, limit, _) in &budgets {
            command.arg(*limit);
        }
        for (_, _, window) in &budgets {
            command.arg(*window);
        }
        let accepted: i64 = command.query_async(&mut conn).await.map_err(|e| {
            AppError::rate_limit_service_unavailable(format!("Rate limiter store error: {e}"))
        })?;
        if accepted != 1 {
            return Err(AppError::RateLimitExceeded(
                "Too many requests — please slow down and try again shortly.".into(),
            ));
        }
        Ok(())
    };
    tokio::time::timeout(std::time::Duration::from_millis(250), reserve)
        .await
        .map_err(|_| {
            AppError::rate_limit_service_unavailable("Rate limiter deadline exceeded.".into())
        })?
}

pub async fn check_and_increment(
    pool: &Pool,
    key: &str,
    limit: u32,
    window_secs: u64,
) -> Result<(), AppError> {
    tokio::time::timeout(
        std::time::Duration::from_millis(250),
        increment_inner(pool, key, limit, window_secs),
    )
    .await
    .map_err(|_| {
        AppError::rate_limit_service_unavailable("Rate limiter deadline exceeded.".into())
    })?
}

async fn increment_inner(
    pool: &Pool,
    key: &str,
    limit: u32,
    window_secs: u64,
) -> Result<(), AppError> {
    let mut conn = pool.get().await.map_err(|e| {
        AppError::rate_limit_service_unavailable(format!("Rate limiter store unavailable: {e}"))
    })?;

    let count: u32 = deadpool_redis::redis::cmd("EVAL").arg(
        "local n=redis.call('INCR',KEYS[1]); if n==1 then redis.call('EXPIRE',KEYS[1],ARGV[1]) end; return n"
    ).arg(1).arg(key).arg(window_secs).query_async(&mut conn).await
     .map_err(|e| AppError::rate_limit_service_unavailable(format!("Rate limiter store error: {e}")))?;

    if count > limit {
        return Err(AppError::RateLimitExceeded(
            "Too many requests — please slow down and try again shortly.".into(),
        ));
    }

    Ok(())
}

/// Failure-only lockout (e.g. re-entering a password to confirm a sensitive
/// action): successes never count, so honest use is never throttled, while
/// guessing stops after `limit` wrong answers per window. Fails closed when
/// Redis is unavailable.
pub async fn ensure_failures_below(pool: &Pool, key: &str, limit: u32) -> Result<(), AppError> {
    let read = async {
        let mut conn = pool.get().await.map_err(|e| {
            AppError::rate_limit_service_unavailable(format!("Rate limiter store unavailable: {e}"))
        })?;
        let count: Option<u32> = deadpool_redis::redis::cmd("GET")
            .arg(key)
            .query_async(&mut conn)
            .await
            .map_err(|e| {
                AppError::rate_limit_service_unavailable(format!("Rate limiter store error: {e}"))
            })?;
        if count.unwrap_or(0) >= limit {
            return Err(AppError::RateLimitExceeded(
                "Too many wrong attempts. Try again in 15 minutes.".into(),
            ));
        }
        Ok(())
    };
    tokio::time::timeout(std::time::Duration::from_millis(250), read)
        .await
        .map_err(|_| {
            AppError::rate_limit_service_unavailable("Rate limiter deadline exceeded.".into())
        })?
}

/// Records one failure for [`ensure_failures_below`].
pub async fn record_failure(pool: &Pool, key: &str, window_secs: u64) -> Result<(), AppError> {
    // The limit is enforced by `ensure_failures_below`; this only counts.
    match check_and_increment(pool, key, u32::MAX, window_secs).await {
        Err(AppError::RateLimitExceeded(_)) | Ok(()) => Ok(()),
        Err(e) => Err(e),
    }
}

/// Global per-IP ceiling applied to every request (120 req/min/IP per §9 by
/// default). Fails closed with RATE_LIMIT_SERVICE_UNAVAILABLE (503) when
/// Redis is unavailable; an outage never disables the abuse boundary. Only
/// the requests of `without_redis` go on, counted in this process.
///
/// Configurable (`GLOBAL_IP_RATE_LIMIT_PER_MIN`, default 120) specifically so
/// a single-origin load-testing tool (`examples/load_test.rs`) — which,
/// unlike real distributed user traffic, necessarily sends every simulated
/// user's requests from the one real IP of the machine running it — can be
/// pointed at a deliberately raised ceiling to measure the *application's*
/// throughput ceiling instead of immediately re-measuring this already-known,
/// already-deliberate control. The production default is unchanged.
pub async fn check_global_ip_limit(
    state: &AppState,
    ip: &str,
    without_redis: &crate::admission::WithoutRedis<'_>,
) -> Result<(), AppError> {
    let key = format!("ratelimit:global:{ip}");
    let limit = state.config.global_ip_rate_limit_per_min;
    state
        .admission
        .check_budget(&state.redis, &key, limit, 60, without_redis)
        .await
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

/// Volume backstop per IP for sign-in endpoints: fails closed, same principle
/// as `ip_jail`.
pub async fn check_login_attempt_limit(pool: &Pool, ip: &str) -> Result<(), AppError> {
    check_and_increment(
        pool,
        &format!("ratelimit:login:{ip}"),
        LOGIN_ATTEMPTS_PER_IP_PER_15_MIN,
        900,
    )
    .await
}

/// Resource-exhaustion guard: fails closed when the store is unavailable.
pub async fn check_booking_limit(pool: &Pool, user_id: &str) -> Result<(), AppError> {
    check_and_increment(pool, &format!("ratelimit:booking:{user_id}"), 10, 3600).await
}

/// Tapping times while choosing one. Over the limit a time is simply not
/// kept while the patient confirms; booking has its own limit.
pub async fn check_slot_hold_limit(pool: &Pool, user_id: &str) -> Result<(), AppError> {
    check_and_increment(pool, &format!("ratelimit:slothold:{user_id}"), 30, 600).await
}

/// Resource-exhaustion guard: fails closed when the store is unavailable.
pub async fn check_upload_limit(pool: &Pool, user_id: &str) -> Result<(), AppError> {
    check_and_increment(pool, &format!("ratelimit:upload:{user_id}"), 10, 600).await
}

/// Releases an `acquire_upload_concurrency` slot on drop. Best-effort: if the
/// decrement can't reach Redis (pool exhausted, outage), the counter key's
/// own short TTL (refreshed on every acquire) self-heals within that window
/// rather than permanently wedging the account's upload budget.
pub struct UploadConcurrencyGuard {
    pool: Pool,
    key: String,
}

impl Drop for UploadConcurrencyGuard {
    fn drop(&mut self) {
        let pool = self.pool.clone();
        let key = std::mem::take(&mut self.key);
        tokio::spawn(async move {
            if let Ok(mut conn) = pool.get().await {
                let _: Result<i64, _> = deadpool_redis::redis::cmd("DECR")
                    .arg(&key)
                    .query_async(&mut conn)
                    .await;
            }
        });
    }
}

/// Bounds how many upload requests from the SAME account can be *in flight*
/// at once — distinct from `check_upload_limit`'s count-over-a-window
/// budget, which does nothing to stop a single account from firing several
/// of its own allotted requests concurrently. Without this, one low-
/// privilege account could occupy all of `UploadSecurityService`'s
/// process-wide 4-permit sanitize semaphore by itself
/// (h03-upload-tx-lock-held-across-semaphore-throttled-sanitize). Fails
/// closed when the store is unavailable, consistent with every other limiter
/// in this module.
pub async fn acquire_upload_concurrency(
    pool: &Pool,
    user_id: &str,
    max_concurrent: u32,
) -> Result<UploadConcurrencyGuard, AppError> {
    let key = format!("ratelimit:upload:inflight:{user_id}");
    let mut conn = pool.get().await.map_err(|e| {
        AppError::rate_limit_service_unavailable(format!("Rate limiter store unavailable: {e}"))
    })?;
    // Refresh the TTL on every acquire (not just the first), so the key
    // never outlives the longest plausible single upload call by more than
    // this window even if a release is missed.
    let count: i64 = deadpool_redis::redis::cmd("EVAL")
        .arg("local n=redis.call('INCR',KEYS[1]); redis.call('EXPIRE',KEYS[1],ARGV[1]); return n")
        .arg(1)
        .arg(&key)
        .arg(120)
        .query_async(&mut conn)
        .await
        .map_err(|e| {
            AppError::rate_limit_service_unavailable(format!("Rate limiter store error: {e}"))
        })?;
    if count > max_concurrent as i64 {
        let _: Result<i64, _> = deadpool_redis::redis::cmd("DECR")
            .arg(&key)
            .query_async(&mut conn)
            .await;
        return Err(AppError::RateLimitExceeded(
            "Too many uploads in progress for this account — please wait for earlier uploads to finish.".into(),
        ));
    }
    Ok(UploadConcurrencyGuard {
        pool: pool.clone(),
        key,
    })
}

/// Resource-exhaustion guard: fails closed when the store is unavailable.
pub async fn check_grievance_limit(pool: &Pool, user_id: &str) -> Result<(), AppError> {
    check_and_increment(pool, &format!("ratelimit:grievance:{user_id}"), 3, 86400).await
}

/// Resource-exhaustion / spam guard for the 24-hour clinical chat, fails
/// closed. Added after a security audit found `send_chat_message` was the
/// only patient/doctor-facing write endpoint with no rate limiter at all —
/// unlike `check_booking_limit`/`check_grievance_limit` this is a genuinely
/// interactive, two-way channel (a real consultation can reasonably involve
/// several dozen short back-and-forth messages), so a tight hourly cap in
/// the style of booking (10/3600s) would break ordinary clinical use. 40
/// messages per 5-minute window comfortably covers real human typing pace
/// (well under 1 message every 7.5s sustained) while still bounding a
/// scripted flood that would otherwise cheaply spam the other party and
/// burn DB/storage writes for the 24h duration of a conversation. Keyed by
/// sender, not by conversation, since a sender could otherwise spread the
/// same flood across several of their own conversations.
///
/// Counted in this process while Redis is away: people in the middle of a
/// consultation can still write to each other.
pub async fn check_chat_message_limit(state: &AppState, user_id: &str) -> Result<(), AppError> {
    let key = format!("ratelimit:chat:{user_id}");
    let goes_on = crate::admission::WithoutRedis::GoesOn;
    state
        .admission
        .check_budget(&state.redis, &key, 40, 300, &goes_on)
        .await
}

/// Patient question submissions are durable writes, unlike browsing the feed.
/// Key by account so switching dependent profiles cannot multiply the budget.
pub async fn check_question_submission_limit(pool: &Pool, user_id: &str) -> Result<(), AppError> {
    check_and_increment(pool, &format!("ratelimit:question:{user_id}"), 10, 3600).await
}

/// Bound creation of family profiles independently from ordinary profile edits.
pub async fn check_dependent_creation_limit(pool: &Pool, user_id: &str) -> Result<(), AppError> {
    check_and_increment(pool, &format!("ratelimit:dependent:{user_id}"), 10, 3600).await
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_limit_holds_without_redis_and_starts_again_after_its_window() {
        let limits = LocalLimits::default();
        let start = Instant::now();
        let take = |seconds, key| limits.take_at(start + Duration::from_secs(seconds), key, 3, 60);
        for _ in 0..3 {
            take(0, "one").unwrap();
        }
        assert!(matches!(
            take(59, "one"),
            Err(AppError::RateLimitExceeded(_))
        ));
        take(59, "another").unwrap();
        take(60, "one").unwrap();
    }

    #[test]
    fn counting_without_redis_needs_a_fixed_amount_of_memory() {
        let limits = LocalLimits::default();
        let start = Instant::now();
        for n in 0..LOCAL_KEYS {
            limits.take_at(start, &n.to_string(), 3, 60).unwrap();
        }
        assert!(matches!(
            limits.take_at(start, "one more", 3, 60),
            Err(AppError::RateLimitServiceUnavailable(_))
        ));
        limits.take_at(start, "0", 3, 60).unwrap();
        let later = start + Duration::from_secs(61);
        limits.take_at(later, "one more", 3, 60).unwrap();
        assert_eq!(limits.counts.lock().len(), 1);
    }

    #[test]
    fn the_reply_about_memory_is_read_in_percent() {
        let info = "used_memory:47185920\r\nused_memory_human:45.00M\r\nmaxmemory:67108864\r\n";
        assert_eq!(memory_percent(info), Some(70));
        assert_eq!(memory_percent("used_memory:5\r\nmaxmemory:0\r\n"), None);
        assert_eq!(memory_percent(""), None);
    }
}
