// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

//! Multi-dimensional abuse tracking for password-based logins (doctor/admin).
//!
//! A pure IP-keyed jail (the previous design here) is unsafe for Kenya mobile traffic: carrier-grade NAT means hundreds of unrelated real
//! users can share one public IP, so one attacker's — or even one confused
//! legitimate user's — failed attempts could lock out everyone behind that
//! address. This module instead tracks two independent dimensions:
//!
//! - **Account-level**: has *this specific account* (license number / admin
//!   email) failed enough recent attempts to warrant a temporary lock,
//!   regardless of which IP the attempts came from? This is the primary
//!   brute-force defense, and it's carrier-NAT-safe by construction — it
//!   never penalizes a device for another user's mistakes, and it still
//!   stops a distributed attack against one account from many IPs.
//! - **IP-breadth-level**: has *this IP* recently failed logins against many
//!   DISTINCT accounts (a credential-stuffing/scanning signature, not normal
//!   user behavior — a real carrier-NAT IP's legitimate traffic fails its own
//!   small set of accounts' passwords sometimes, it does not fail dozens of
//!   different accounts in a quarter hour)? Only this breadth pattern flags
//!   the IP itself, for longer because it's a stronger signal.
//!
//! A flagged IP is slowed, not shut out (product owner, 2026-12-28: twenty
//! mistakes on one carrier address stopped everyone behind it, signed in or
//! not, for half an hour). [`check_network`] lets a few sign-in attempts a
//! minute through, so scanning crawls while a real person waits a minute at
//! most; every request that is not a sign-in is untouched. The account lock,
//! the emailed code and the Admin alert are unchanged.
//!
//! Every failure is counted in Redis and in this process (`short_memory`), so
//! locks and flags outlast an outage of Redis and guessing never starts again
//! from zero. A server that restarted while Redis is away cannot know who was
//! locked: it fails **closed** for half an hour.

use crate::error::{AppError, Limited};
use crate::short_memory::{ShortMemory, SIGN_IN_MEMORY};

const ACCOUNT_FAILURE_THRESHOLD: u32 = 5;
const ACCOUNT_FAILURE_WINDOW_SECS: u64 = 900; // 15 minutes
const ACCOUNT_JAIL_COOLDOWN_SECS: u64 = 900; // 15 minutes

/// How many distinct accounts one IP may fail logins against before the IP
/// itself (not just those accounts) gets flagged. Set well above what a real
/// carrier-NAT IP's organic traffic would ever produce in the same window.
const IP_BREADTH_THRESHOLD: u32 = 20;
const IP_BREADTH_WINDOW_SECS: u64 = 900; // 15 minutes
/// Longer than the account cooldown: IP breadth is a stronger, rarer signal
/// (scanning/credential-stuffing).
const IP_FLAG_SECS: u64 = 1800; // 30 minutes
/// Sign-in attempts a flagged IP still gets, right or wrong, password and
/// emailed code together.
pub const FLAGGED_NETWORK_ATTEMPTS_PER_MIN: u32 = 10;

/// The sign-in surface of an account key (`patient`, `doctor`, `peer`,
/// `admin`, `password-reset`), never the address after it.
fn account_realm(account_key: &str) -> &str {
    account_key.split(':').next().unwrap_or("account")
}

/// A short, stable reference for correlating one account's lock events
/// without storing its address.
fn account_ref(account_key: &str) -> String {
    crate::crypto::hash_code(account_key)[..12].to_string()
}

/// True if this specific account has recently failed enough attempts to be
/// locked out, independent of IP. An `Err` must refuse the request.
pub async fn is_account_jailed(redis: &ShortMemory, account_key: &str) -> Result<bool, AppError> {
    let lock = format!("jailed:acct:{account_key}");
    redis.has(&lock, SIGN_IN_MEMORY).await
}

const ACCOUNT_LOCKED: &str =
    "We paused this account for a short while to keep it safe. Please wait, then try again.";

/// Refuses while this account is locked, and says how long that lasts.
pub async fn check_account(redis: &ShortMemory, account_key: &str) -> Result<(), AppError> {
    if !is_account_jailed(redis, account_key).await? {
        return Ok(());
    }
    Err(AppError::AccountLocked(Limited {
        message: ACCOUNT_LOCKED.into(),
        wait: redis.left(&format!("jailed:acct:{account_key}")).await,
    }))
}

/// Ends this account's lock and its count of failures. Only for somebody who
/// has just proved to be its owner (a new password set with an emailed code).
pub async fn lift_lock(redis: &ShortMemory, account_key: &str) -> Result<(), AppError> {
    let lock = format!("jailed:acct:{account_key}");
    redis.forget(&lock, SIGN_IN_MEMORY).await?;
    record_success(redis, account_key).await
}

/// True if this IP has recently shown a credential-stuffing/scanning pattern
/// (failed logins against many distinct accounts). Sign-in uses
/// [`check_network`]; only Admin invitation links refuse a flagged IP
/// outright.
pub async fn is_ip_jailed(redis: &ShortMemory, ip: &str) -> Result<bool, AppError> {
    let flag = format!("jailed:ip:{ip}");
    redis.has(&flag, SIGN_IN_MEMORY).await
}

const FLAGGED_NETWORK_REFUSAL: &str =
    "Too many sign-ins from this network right now. Please wait a minute and try again.";

/// Called by every sign-in step before it looks at a password or code. An
/// ordinary IP passes; a flagged one gets
/// [`FLAGGED_NETWORK_ATTEMPTS_PER_MIN`].
pub async fn check_network(redis: &ShortMemory, ip: &str) -> Result<(), AppError> {
    if !is_ip_jailed(redis, ip).await? {
        return Ok(());
    }
    match crate::rate_limit::check_sign_in_limit(
        redis,
        &format!("ratelimit:login-flagged:{ip}"),
        FLAGGED_NETWORK_ATTEMPTS_PER_MIN,
        60,
    )
    .await
    {
        Err(AppError::RateLimitExceeded(limited)) => Err(AppError::RateLimitExceeded(Limited {
            message: FLAGGED_NETWORK_REFUSAL.into(),
            ..limited
        })),
        other => other,
    }
}

/// Records a failed login attempt against `account_key` from `ip`. Updates
/// both dimensions independently: the account's own failure counter (jailing
/// just that account past the threshold), and the IP's set of distinct
/// targeted accounts in the current window (flagging the IP itself only once
/// its breadth — not raw volume — crosses the threshold).
pub async fn record_failure(
    redis: &ShortMemory,
    ip: &str,
    account_key: &str,
) -> Result<(), AppError> {
    let failures = redis
        .count(
            &format!("failcount:acct:{account_key}"),
            ACCOUNT_FAILURE_WINDOW_SECS,
            SIGN_IN_MEMORY,
        )
        .await?;
    if failures >= ACCOUNT_FAILURE_THRESHOLD {
        let lock = format!("jailed:acct:{account_key}");
        redis
            .keep(&lock, "1", ACCOUNT_JAIL_COOLDOWN_SECS, SIGN_IN_MEMORY)
            .await?;
        // A lock on one account is the protection working: a user who forgot
        // their password locks their own account the same way, so it is not
        // an incident (product owner, 2026-12-23); it goes to the server log
        // only. The credential-stuffing signal is the address-breadth jail
        // below, which alerts every Admin. The account is named only by its
        // realm and a short hash: the key embeds the email address, which
        // must not reach the server log.
        tracing::info!(
            realm = account_realm(account_key),
            account_ref = %account_ref(account_key),
            failures,
            "account temporarily locked after repeated authentication failures"
        );
    }

    // The window runs from the first failure: restarting it at each one let
    // ordinary mistakes on a busy carrier IP add up all day. Only the failure
    // that raises the flag reports it, so one wave is one alert.
    let distinct_accounts = redis
        .count_names(
            &format!("ip_targets:{ip}"),
            account_key,
            IP_BREADTH_WINDOW_SECS,
            SIGN_IN_MEMORY,
        )
        .await?;
    let flag = format!("jailed:ip:{ip}");
    if distinct_accounts >= IP_BREADTH_THRESHOLD
        && redis.first(&flag, IP_FLAG_SECS, SIGN_IN_MEMORY).await?
    {
        // Security alert (ERROR, every Admin is notified): one address failing
        // against IP_BREADTH_THRESHOLD different accounts in 15 minutes is
        // the credential-stuffing signature, set well above what carrier-NAT
        // traffic produces. The address is kept so an Admin can act on it at
        // the edge.
        tracing::warn!(
            incident = crate::system_error::log_class::SECURITY_ALERT,
            ip = %ip,
            distinct_accounts,
            "Sign-in slowed for an address after a credential-stuffing-shaped failure pattern"
        );
    }

    Ok(())
}

/// Clears only this account's own failure counter on a successful login —
/// never clears the IP breadth set, which remains valid attack evidence
/// regardless of whether one of the targeted accounts eventually succeeded
/// (e.g. the legitimate owner logging in while an attacker is also probing).
pub async fn record_success(redis: &ShortMemory, account_key: &str) -> Result<(), AppError> {
    let failures = format!("failcount:acct:{account_key}");
    redis.forget(&failures, SIGN_IN_MEMORY).await
}

#[cfg(test)]
mod tests {
    use super::*;

    /// The lock event names the surface and a stable reference, never the
    /// email address embedded in the key.
    #[test]
    fn lock_events_never_carry_the_address() {
        let key = "patient:jane.synthetic@example.test";
        assert_eq!(account_realm(key), "patient");
        let reference = account_ref(key);
        assert_eq!(reference.len(), 12);
        assert!(!reference.contains('@') && !reference.contains("jane"));
        assert_eq!(reference, account_ref(key));
        assert_ne!(reference, account_ref("patient:other@example.test"));
    }
}
