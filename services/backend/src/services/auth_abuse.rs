// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

//! Cheap, shared auth target and delivery budgets. Origin admission runs first.
use crate::error::{AppError, Refusal};
use crate::short_memory::SIGN_IN_MEMORY;
use crate::{crypto, rate_limit, repository::AppState};

fn target_key(realm: &str, account: &str) -> String {
    let target = crypto::hash_code(&account.trim().to_lowercase());
    format!("ratelimit:auth-target:{realm}:{target}")
}

/// Proactive target control closes the concurrent failure-jail race. A successful
/// password does not reset this budget. Hashing keeps email addresses out of keys.
pub async fn target_attempt(state: &AppState, realm: &str, account: &str) -> Result<(), AppError> {
    rate_limit::check_sign_in_limit(&state.redis, &target_key(realm, account), 5, 900).await
}

/// The owner has set a new password with an emailed code: tries with the old
/// one no longer count against the account.
pub async fn forget_target(state: &AppState, realm: &str, account: &str) -> Result<(), AppError> {
    let target = target_key(realm, account);
    state.redis.forget(&target, SIGN_IN_MEMORY).await
}

/// Shared across Patient, Doctor and Admin, so changing surface cannot multiply
/// recipient cost. Reserve before challenge persistence and provider dispatch.
pub async fn otp_delivery(state: &AppState, recipient: &str) -> Result<(), AppError> {
    let target = crypto::hash_code(&recipient.trim().to_lowercase());
    rate_limit::check_otp_delivery_limit(&state.redis, &target).await
}

/// A new patient sign-up's code: also within the sign-up share of the budget,
/// so sign-ups can never use every code (bug audit backend 2).
pub async fn registration_otp_delivery(state: &AppState, recipient: &str) -> Result<(), AppError> {
    let target = crypto::hash_code(&recipient.trim().to_lowercase());
    rate_limit::check_registration_otp_delivery_limit(&state.redis, &target).await
}

/// Never punish a caller for saturation/dependency failure as a bad credential.
/// Every 401 counts, including the typed `Refusal::InvalidCredentials` and
/// `Refusal::InvalidVerificationCode` answers: keeping a wrong password off
/// the incident log must not stop it counting towards the account lock.
pub fn credential_failure(error: &AppError) -> bool {
    error.is_unauthorized()
}

/// How many unknown sign-ins one network may present in 15 minutes before
/// they count as somebody trying.
pub const UNKNOWN_SIGN_INS: u32 = 20;

/// One sign-in the server has no record of is a forgotten app, not an
/// incident. Beyond [`UNKNOWN_SIGN_INS`] the app gets the same answer, but as
/// the generic 401 that the incident log records. Attempts that cannot be
/// counted are recorded as well.
pub async fn unknown_sign_in(state: &AppState, ip: &str, error: AppError) -> AppError {
    match error {
        AppError::Refused {
            reason: Refusal::SessionUnknown,
            message,
        } => {
            let key = format!("ratelimit:unknown-sign-in:{ip}");
            match rate_limit::check_and_increment(&state.redis, &key, UNKNOWN_SIGN_INS, 900).await {
                Ok(()) => AppError::refused(Refusal::SessionUnknown, &message),
                Err(_) => AppError::Unauthorized(message),
            }
        }
        other => other,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn typed_wrong_credentials_still_count_towards_the_lock() {
        let password = AppError::refused(Refusal::InvalidCredentials, "x");
        let code = AppError::refused(Refusal::InvalidVerificationCode, "x");
        let generic = AppError::Unauthorized("x".into());
        let store_down = AppError::RateLimitServiceUnavailable("x".into());
        let full = AppError::CapacityLimitReached("x".into());
        assert!(credential_failure(&password));
        assert!(credential_failure(&code));
        assert!(credential_failure(&generic));
        assert!(!credential_failure(&store_down));
        assert!(!credential_failure(&full));
    }
}
