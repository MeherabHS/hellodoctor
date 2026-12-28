// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

//! A doctor or Peer Navigator signs up without proving the email address. The
//! first sign-in with the emailed code proves it (`users.is_verified`). Until
//! then somebody else's address or phone number may stand on the account, so a
//! sign-up that was never confirmed and never approved gives way after
//! [`GIVES_WAY_AFTER_DAYS`] days, once somebody signs up with the same email or
//! phone number (product owner, 2026-12-28).
//!
//! Nobody who ever signed in is touched. The abandoned account goes through the
//! ordinary account deletion, which survives a crash and a restored backup.

use super::data_rights_service;
use super::security_retention::SESSION_RETENTION_DAYS;
use crate::auth_context::AuthContext;
use crate::domain::ids::UserId;
use crate::error::AppError;
use crate::repository::{user_repo, AppState, DbRole};
use chrono::{DateTime, Utc};

pub const GIVES_WAY_AFTER_DAYS: i32 = 7;

/// The database change that came with this rule: from then on every first
/// sign-in is marked. An older account counts as never signed in only while its
/// sessions could not have been cleared away yet.
const MARKED_SINCE: i64 = 20261228000009;

/// Everyone who holds this email address or phone number, and whether that
/// sign-up may give way. Locked: a first sign-in at the same moment waits, and
/// one that was faster is seen here.
const HOLDERS: &str = "\
    SELECT u.id, \
           u.role IN ('DOCTOR','PEER') AND NOT u.is_verified \
           AND u.created_at < now() - make_interval(days => $3) \
           AND (u.created_at > now() - make_interval(days => $4) OR u.created_at > $5) \
           AND NOT EXISTS (SELECT 1 FROM auth_sessions s WHERE s.user_id = u.id) \
           AND NOT EXISTS (SELECT 1 FROM doctor_profiles d WHERE d.user_id = u.id \
                AND d.professional_verification_status NOT IN ('PENDING','REJECTED')) \
           AND NOT EXISTS (SELECT 1 FROM peer_profiles p WHERE p.user_id = u.id \
                AND p.approval_status NOT IN ('PENDING','REJECTED')) \
      FROM users u \
     WHERE (u.email = $1 OR u.phone_number = $2) AND u.deleted_at IS NULL \
     ORDER BY u.id FOR NO KEY UPDATE OF u";

/// Makes room for a new sign-up. `true` when the email address and the phone
/// number are free afterwards. If only one of them could be freed, nothing is
/// deleted: the new sign-up would be refused all the same.
pub async fn give_way(
    state: &AppState,
    email: &str,
    phone: Option<&str>,
) -> Result<bool, AppError> {
    let system = AuthContext::system();
    let mut jobs_tx = state.begin_authed(&system).await?;
    let marked_since: DateTime<Utc> =
        sqlx::query_scalar("SELECT installed_on FROM _sqlx_migrations WHERE version=$1")
            .bind(MARKED_SINCE)
            .fetch_one(&mut *jobs_tx)
            .await?;
    let mut accounts_tx = state.begin_authed_as(&system, DbRole::AuthWorker).await?;
    let holders: Vec<(UserId, bool)> = sqlx::query_as(HOLDERS)
        .bind(email)
        .bind(phone)
        .bind(GIVES_WAY_AFTER_DAYS)
        .bind(SESSION_RETENTION_DAYS)
        .bind(marked_since)
        .fetch_all(&mut *accounts_tx)
        .await?;
    if holders.iter().any(|(_, abandoned)| !abandoned) {
        return Ok(false);
    }
    let mut jobs = Vec::new();
    for (user, _) in &holders {
        let queued =
            data_rights_service::queue_abandoned_sign_up(&mut jobs_tx, &mut accounts_tx, *user)
                .await?;
        jobs.extend(queued);
    }
    jobs_tx.commit().await?;
    accounts_tx.commit().await?;
    for job in jobs {
        data_rights_service::run_job(state, job).await;
    }
    // A deletion that was interrupted is finished later. Until then the new
    // sign-up is answered like any other whose details are taken.
    let email_free = user_repo::find_by_email(&state.auth_db, email).await?;
    let phone_free = match phone {
        Some(phone) => user_repo::find_by_phone(&state.auth_db, phone).await?,
        None => None,
    };
    Ok(email_free.is_none() && phone_free.is_none())
}
