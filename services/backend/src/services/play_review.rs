// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

//! Google Play review accounts (docs/PLAY_REVIEW_ACCESS.md).
//!
//! Google's reviewers cannot receive the emailed sign-in code. An account
//! that is flagged `users.is_play_review` in the database *and* listed in
//! `PLAY_REVIEW_ACCOUNTS` takes the fixed `PLAY_REVIEW_CODE` until
//! `PLAY_REVIEW_UNTIL`; nothing else about sign-in changes (password check,
//! attempt limits, account jail, code expiry). Every such sign-in step is
//! written to `audit_events`.
//!
//! Review accounts form a closed group: they only see and reach each other,
//! and real users never see them. Patient-facing lists and every action that
//! crosses between a patient and a clinician compare the two sides with
//! [`is_review_user`].

use crate::domain::ids::UserId;
use crate::domain::models::UserRole;
use crate::error::AppError;
use crate::repository::AppState;
use crate::services::audit_service::{AuditLogEntry, AuditService};
use chrono::Utc;

/// Whether `user_id` belongs to the review group. Unknown ids are `false`.
pub async fn is_review_user(state: &AppState, user_id: UserId) -> Result<bool, AppError> {
    is_review_user_in(&state.db, user_id).await
}

/// [`is_review_user`] on a connection the caller already holds, so a
/// request with an open transaction does not take a second pool connection.
pub async fn is_review_user_in<'e, E: sqlx::PgExecutor<'e>>(
    executor: E,
    user_id: UserId,
) -> Result<bool, AppError> {
    Ok(sqlx::query_scalar("SELECT is_play_review_user($1)")
        .bind(user_id)
        .fetch_one(executor)
        .await?)
}

/// The fixed sign-in code for a review account, or `None` for every other
/// account (and for review accounts once the window has closed).
/// `email` is the normalised address the caller signed in with.
pub async fn fixed_code(
    state: &AppState,
    user_id: UserId,
    email: &str,
) -> Result<Option<String>, AppError> {
    let Some(review) = state.config.play_review.as_ref() else {
        return Ok(None);
    };
    if Utc::now() >= review.until {
        return Ok(None);
    }
    let email = crate::domain::validation::normalize_email(email);
    if !review.emails.contains(&email) {
        return Ok(None);
    }
    if !is_review_user(state, user_id).await? {
        return Ok(None);
    }
    Ok(Some(review.code.clone()))
}

/// Audits a sign-in step that used the fixed code instead of an email.
/// Sign-in fails if this row cannot be written.
pub async fn audit_fixed_code(
    state: &AppState,
    user_id: UserId,
    role: UserRole,
) -> Result<(), AppError> {
    AuditService::log_in_tx(
        &state.auth_db,
        AuditLogEntry::new(
            Some(user_id),
            role,
            "PLAY_REVIEW_FIXED_CODE",
            "USER",
            Some(user_id.into_inner()),
            "SUCCESS",
        )
        .with_reason(Some(
            "Google Play review account: fixed sign-in code issued, no email sent.".into(),
        )),
    )
    .await?;
    // INFO, not WARN: WARN lines become Admin incidents, and this is an
    // expected, audited event (the PLAY_REVIEW_FIXED_CODE row above).
    tracing::info!(%user_id, ?role, "Google Play review account sign-in with the fixed code");
    Ok(())
}
