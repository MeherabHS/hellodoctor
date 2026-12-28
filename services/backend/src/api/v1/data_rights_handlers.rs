// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

use crate::abac::{self, Action};
use crate::api::middleware::idempotency::Idempotency;
use crate::auth_context::AuthContext;
use crate::error::AppError;
use crate::rate_limit;
use crate::repository::{idempotency_repo, AppState};
use crate::services::audit_service::{AuditLogEntry, AuditService};
use axum::{
    extract::{Path, Query, State},
    Json,
};
use chrono::{DateTime, Utc};
use serde::{Deserialize, Serialize};
use uuid::Uuid;

#[derive(Serialize, sqlx::FromRow)]
pub struct DataRequest {
    id: Uuid,
    user_id: Uuid,
    request_type: String,
    details: String,
    status: String,
    response: Option<String>,
    created_at: DateTime<Utc>,
    updated_at: DateTime<Utc>,
}
/// A request with the patient it came from, for the Admins who answer it.
#[derive(Serialize, sqlx::FromRow)]
pub struct RequestForReview {
    #[serde(flatten)]
    #[sqlx(flatten)]
    request: DataRequest,
    patient_id: Option<Uuid>,
    patient_name: Option<String>,
}
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub struct ReviewQuery {
    /// The ones already answered, newest answer first; absent = still open.
    #[serde(default)]
    closed: bool,
}
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub struct CreateRequest {
    request_type: String,
    details: String,
}
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub struct ReviewRequest {
    status: String,
    response: String,
    /// The Admin's own password, for every answer.
    #[serde(default)]
    current_password: String,
}

pub async fn create(
    State(state): State<AppState>,
    ctx: AuthContext,
    idempotency: Idempotency,
    Json(body): Json<CreateRequest>,
) -> Result<Json<serde_json::Value>, AppError> {
    abac::authorize(&ctx, Action::PatientRead)?;
    if ![
        "ACCESS",
        "CORRECTION",
        "DELETION",
        "WITHDRAWAL",
        "RESTRICTION",
        "PORTABILITY",
        "COMPLAINT",
    ]
    .contains(&body.request_type.as_str())
        || body.details.trim().is_empty()
        || body.details.chars().count() > 2000
    {
        return Err(AppError::Validation(
            "Choose a valid request type and enter 1 to 2000 characters.".into(),
        ));
    }
    if let Some(id) = idempotency.created(&state, &ctx).await? {
        return sent_request(&state, &ctx, id).await;
    }
    rate_limit::check_and_increment(
        &state.redis,
        &format!("ratelimit:data-rights:{}", ctx.user_id),
        10,
        3600,
    )
    .await?;
    match submit(&state, &ctx, &body, idempotency.key().as_ref()).await {
        Ok(row) => Ok(Json(serde_json::json!({"success":true,"data":row}))),
        Err(error) => {
            let id = idempotency.created_or(&state, &ctx, error).await?;
            sent_request(&state, &ctx, id).await
        }
    }
}

/// Saves the request together with the audit event that tells every Admin
/// about it (`activity_handlers::ATTENTION_ACTIONS`): neither exists without
/// the other. The event names the kind of request, never what was written.
async fn submit(
    state: &AppState,
    ctx: &AuthContext,
    body: &CreateRequest,
    key: Option<&idempotency_repo::RequestKey>,
) -> Result<DataRequest, AppError> {
    let id = Uuid::new_v4();
    let mut tx = state.begin_authed(ctx).await?;
    idempotency_repo::record_created(&mut *tx, key, ctx.user_id, id).await?;
    let row = sqlx::query_as::<_, DataRequest>("INSERT INTO patient_data_requests(id,user_id,request_type,details) VALUES($1,$2,$3,$4) RETURNING *")
        .bind(id).bind(ctx.user_id).bind(&body.request_type).bind(body.details.trim()).fetch_one(&mut *tx).await?;
    let action = if body.request_type == "DELETION" {
        "ACCOUNT_DELETION_REQUESTED"
    } else {
        "PATIENT_DATA_REQUESTED"
    };
    AuditService::log_in_tx(
        &mut *tx,
        AuditLogEntry::new(
            Some(ctx.user_id),
            ctx.role,
            action,
            "PATIENT_DATA_REQUEST",
            Some(id),
            "SUCCESS",
        )
        .with_after(serde_json::json!({ "request_type": body.request_type })),
    )
    .await?;
    tx.commit().await?;
    Ok(row)
}

/// The answer to a repeated request: the one its first attempt saved.
async fn sent_request(
    state: &AppState,
    ctx: &AuthContext,
    id: Uuid,
) -> Result<Json<serde_json::Value>, AppError> {
    let mut tx = state.begin_authed(ctx).await?;
    let row = sqlx::query_as::<_, DataRequest>(
        "SELECT * FROM patient_data_requests WHERE id=$1 AND user_id=$2",
    )
    .bind(id)
    .bind(ctx.user_id)
    .fetch_optional(&mut *tx)
    .await?
    .ok_or_else(|| AppError::NotFound("Request not found.".into()))?;
    tx.commit().await?;
    Ok(Json(serde_json::json!({"success":true,"data":row})))
}
pub async fn list_own(
    State(state): State<AppState>,
    ctx: AuthContext,
) -> Result<Json<serde_json::Value>, AppError> {
    abac::authorize(&ctx, Action::PatientRead)?;
    let mut tx = state.begin_authed(&ctx).await?;
    let rows = sqlx::query_as::<_, DataRequest>(
        "SELECT * FROM patient_data_requests WHERE user_id=$1 ORDER BY created_at DESC LIMIT 100",
    )
    .bind(ctx.user_id)
    .fetch_all(&mut *tx)
    .await?;
    tx.commit().await?;
    Ok(Json(serde_json::json!({"success":true,"data":rows})))
}
fn authorize_review(ctx: &AuthContext) -> Result<(), AppError> {
    abac::authorize(ctx, Action::ViewLegalAcceptances)?;
    if !["ADMIN"].contains(&ctx.role.as_str()) {
        return Err(AppError::Forbidden(
            "Privacy review requires Compliance or Platform Admin.".into(),
        ));
    }
    Ok(())
}
pub async fn list_for_review(
    State(state): State<AppState>,
    ctx: AuthContext,
    Query(query): Query<ReviewQuery>,
) -> Result<Json<serde_json::Value>, AppError> {
    authorize_review(&ctx)?;
    let mut tx = state.begin_authed(&ctx).await?;
    let rows = sqlx::query_as::<_, RequestForReview>(
        "SELECT r.*, p.id AS patient_id, p.full_name AS patient_name \
         FROM patient_data_requests r LEFT JOIN patient_profiles p ON p.user_id = r.user_id \
         WHERE (r.status IN ('COMPLETED','DECLINED')) = $1 \
         ORDER BY CASE WHEN $1 THEN r.updated_at END DESC, r.created_at LIMIT 100",
    )
    .bind(query.closed)
    .fetch_all(&mut *tx)
    .await?;
    tx.commit().await?;
    Ok(Json(serde_json::json!({"success":true,"data":rows})))
}
pub async fn review(
    State(state): State<AppState>,
    ctx: AuthContext,
    Path(id): Path<Uuid>,
    Json(body): Json<ReviewRequest>,
) -> Result<Json<serde_json::Value>, AppError> {
    authorize_review(&ctx)?;
    if !["IN_REVIEW", "COMPLETED", "DECLINED"].contains(&body.status.as_str())
        || body.response.trim().is_empty()
        || body.response.chars().count() > 4000
    {
        return Err(AppError::Validation(
            "A valid status and explanatory response (1 to 4000 characters) are required.".into(),
        ));
    }
    crate::services::admin_step_up::require_password(
        &state,
        &ctx,
        &body.current_password,
        "PATIENT_DATA_REQUEST",
    )
    .await?;
    let mut tx = state.begin_authed(&ctx).await?;
    let row=sqlx::query_as::<_,DataRequest>("UPDATE patient_data_requests SET status=$2,response=$3,updated_at=NOW() WHERE id=$1 AND status IN ('SUBMITTED','IN_REVIEW') RETURNING *")
        .bind(id).bind(body.status).bind(body.response.trim()).fetch_optional(&mut *tx).await?.ok_or_else(|| AppError::Conflict("Request is unavailable or already closed.".into()))?;
    tx.commit().await?;
    Ok(Json(serde_json::json!({"success":true,"data":row})))
}
