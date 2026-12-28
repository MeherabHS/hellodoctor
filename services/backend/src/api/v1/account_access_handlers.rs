// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

//! Switching an account off, and on again (product owner, 2026-12-28): an
//! Admin who left, or a Patient who abuses the service. Only a Founding Admin
//! may, with their password and a reason. The person is signed out everywhere
//! at once and cannot sign in; nothing of theirs is deleted. Doctors are
//! withdrawn and Peer Navigators suspended on their own pages instead.

use crate::abac::{self, Action};
use crate::auth_context::AuthContext;
use crate::domain::ids::UserId;
use crate::error::AppError;
use crate::repository::{session_repo, AppState, DbRole};
use crate::services::{admin_step_up, data_rights_service, AuditLogEntry, AuditService};
use axum::{
    extract::{Path, State},
    Json,
};
use serde::Deserialize;
use uuid::Uuid;

/// One change at a time: of two Founding Admins who switch each other off at
/// the same moment, one stays.
const LOCK_KEY: &str = "account-access";

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub struct AccessRequest {
    pub reason: String,
    pub current_password: String,
}

/// `POST /admin/accounts/:id/deactivate`; `:id` is the account (`users.id`).
pub async fn deactivate(
    State(state): State<AppState>,
    ctx: AuthContext,
    Path(id): Path<Uuid>,
    Json(body): Json<AccessRequest>,
) -> Result<Json<serde_json::Value>, AppError> {
    set_access(&state, &ctx, UserId::from(id), body, false).await
}

/// `POST /admin/accounts/:id/reactivate`
pub async fn reactivate(
    State(state): State<AppState>,
    ctx: AuthContext,
    Path(id): Path<Uuid>,
    Json(body): Json<AccessRequest>,
) -> Result<Json<serde_json::Value>, AppError> {
    set_access(&state, &ctx, UserId::from(id), body, true).await
}

async fn set_access(
    state: &AppState,
    ctx: &AuthContext,
    id: UserId,
    body: AccessRequest,
    active: bool,
) -> Result<Json<serde_json::Value>, AppError> {
    abac::authorize(ctx, Action::ManageAccountAccess)?;
    let reason =
        crate::domain::validation::validate_admin_text_field(&body.reason, "Reason", 1000)?;
    if reason.trim().is_empty() {
        return Err(AppError::Validation("Reason is required.".into()));
    }
    admin_step_up::require_password(state, ctx, &body.current_password, "USER").await?;
    if id == ctx.user_id {
        return Err(AppError::Conflict(
            "You cannot switch your own account off or on.".into(),
        ));
    }

    let mut tx = state.begin_authed_as(ctx, DbRole::AuthWorker).await?;
    sqlx::query("SELECT pg_advisory_xact_lock(hashtext($1))")
        .bind(LOCK_KEY)
        .execute(&mut *tx)
        .await?;
    // The request passed the sign-in check before it waited for the lock. A
    // Founding Admin who is still active and cannot switch themselves off is
    // also why one always remains.
    let still_allowed: bool = sqlx::query_scalar(
        "SELECT EXISTS(SELECT 1 FROM users \
          WHERE id=$1 AND is_active AND deleted_at IS NULL AND admin_level='FOUNDING')",
    )
    .bind(ctx.user_id)
    .fetch_one(&mut *tx)
    .await?;
    if !still_allowed {
        return Err(AppError::Forbidden(
            "Your account can no longer do this.".into(),
        ));
    }
    let account: Option<(String, bool)> = sqlx::query_as(
        "SELECT role::text, is_active FROM users WHERE id=$1 AND deleted_at IS NULL FOR UPDATE",
    )
    .bind(id)
    .fetch_optional(&mut *tx)
    .await?;
    let Some((role, was_active)) = account else {
        return Err(AppError::NotFound("Account not found.".into()));
    };
    if role != "ADMIN" && role != "PATIENT" {
        return Err(AppError::Conflict(
            "Withdraw a doctor, or suspend a Peer Navigator, on their own page.".into(),
        ));
    }
    if was_active == active {
        let already = if active { "on" } else { "off" };
        return Err(AppError::Conflict(format!(
            "This account is already switched {already}."
        )));
    }
    sqlx::query("UPDATE users SET is_active=$2, updated_at=now() WHERE id=$1")
        .bind(id)
        .bind(active)
        .execute(&mut *tx)
        .await?;
    let sessions_ended = if active {
        0
    } else {
        // Their phones stop showing the account's messages, too.
        data_rights_service::disable_device_tokens(state, id).await?;
        session_repo::revoke_all_sessions_for_user(&mut *tx, id).await?
    };
    AuditService::log_in_tx(
        &mut *tx,
        AuditLogEntry::new(
            Some(ctx.user_id),
            ctx.role,
            if active {
                "ACCOUNT_REACTIVATED"
            } else {
                "ACCOUNT_DEACTIVATED"
            },
            "USER",
            Some(id.into_inner()),
            "SUCCESS",
        )
        .with_reason(Some(reason))
        .with_before(serde_json::json!({ "is_active": was_active }))
        .with_after(serde_json::json!({
            "is_active": active, "role": role, "sessions_ended": sessions_ended,
        })),
    )
    .await?;
    tx.commit().await?;

    let open_bookings = open_bookings(state, ctx, id).await?;
    Ok(Json(serde_json::json!({
        "success": true,
        "data": {
            "id": id, "role": role, "is_active": active,
            // The Doctors who would wait for this Patient or their family.
            "open_bookings_count": open_bookings,
        },
    })))
}

/// Consultations of the account and its family that are still ahead.
pub(crate) async fn open_bookings(
    state: &AppState,
    ctx: &AuthContext,
    id: UserId,
) -> Result<i64, AppError> {
    let lapsed = crate::domain::join_window::lapsed_sql("$2");
    let mut tx = state.begin_authed(ctx).await?;
    let count = sqlx::query_scalar(&format!(
        "SELECT count(*) FROM appointments a \
           JOIN doctor_schedule_slots s ON s.id = a.slot_id \
           JOIN patient_profiles p ON p.id = a.patient_id \
           LEFT JOIN patient_profiles g ON g.id = p.guardian_patient_id \
           LEFT JOIN chat_conversations c ON c.appointment_id = a.id \
          WHERE COALESCE(p.user_id, g.user_id) = $1 \
            AND a.status::text IN ('CONFIRMED','WAITING','IN_CONSULTATION') \
            AND NOT {lapsed}"
    ))
    .bind(id)
    .bind(state.config.agora_token_window_after_mins)
    .fetch_one(&mut *tx)
    .await?;
    tx.commit().await?;
    Ok(count)
}
