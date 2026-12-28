// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

use crate::abac::{self, Action};
use crate::api::middleware::idempotency::Idempotency;
use crate::auth_context::AuthContext;
use crate::domain::models::*;
use crate::error::AppError;
use crate::rate_limit;
use crate::repository::{appointment_repo, consultation_repo, grievance_repo, AppState};
use crate::services::GrievanceService;
use axum::{
    extract::{Path, State},
    response::{IntoResponse, Response},
    Json,
};
use serde::{Deserialize, Serialize};
use uuid::Uuid;

#[derive(Debug, Deserialize)]
pub struct SubmitGrievanceRequest {
    pub consultation_id: Uuid,
    pub target: GrievanceTarget,
    pub category: String,
    pub claim_summary: String,
}

#[derive(Debug, Deserialize)]
pub struct AdjudicateRequest {
    pub audit_notes: String,
}

#[derive(Debug, Serialize)]
pub struct ApiResponse<T> {
    pub success: bool,
    pub data: T,
}

pub async fn submit_grievance(
    State(state): State<AppState>,
    ctx: AuthContext,
    idempotency: Idempotency,
    Json(payload): Json<SubmitGrievanceRequest>,
) -> Result<Response, AppError> {
    abac::authorize(&ctx, Action::SubmitGrievance)?;

    let category =
        crate::domain::validation::validate_text_field(&payload.category, "Category", 150)?;
    let claim_summary = crate::domain::validation::validate_text_field(
        &payload.claim_summary,
        "Claim summary",
        1000,
    )?;
    if category.is_empty() || claim_summary.is_empty() {
        return Err(AppError::Validation(
            "Category and claim summary must not be empty.".into(),
        ));
    }

    if let Some(id) = idempotency.created(&state, &ctx).await? {
        return sent_grievance(&state, &ctx, id).await;
    }
    // After the repeat: sending the same one again uses up no further try.
    rate_limit::check_grievance_limit(&state.redis, &ctx.user_id.to_string()).await?;

    // The consultation's own appointment already pins down which profile
    // (self or a guardianed dependent) this grievance is about — resolved
    // here rather than trusted from a client-supplied field, consistent
    // with `prescription_handlers::upload_patient_intake`. The DB trigger
    // `guard_grievance_subject` independently enforces this same
    // consistency at the database level regardless of what's passed here.
    let consultation_patient_id = {
        let mut lookup_tx = state.begin_authed(&ctx).await?;
        let consultation = consultation_repo::find_by_id(&mut *lookup_tx, payload.consultation_id)
            .await?
            .ok_or_else(|| AppError::NotFound("Consultation session not found.".into()))?;
        let appointment =
            appointment_repo::find_by_id(&mut *lookup_tx, consultation.appointment_id)
                .await?
                .ok_or_else(|| AppError::NotFound("Appointment not found.".into()))?;
        lookup_tx.commit().await?;
        appointment.patient_id
    };
    let patient_id = ctx
        .acting_patient_profile_id(&state, Some(consultation_patient_id))
        .await?;
    match GrievanceService::submit_grievance(
        &state,
        &ctx,
        patient_id,
        payload.consultation_id,
        payload.target,
        category,
        claim_summary,
        idempotency.key().as_ref(),
    )
    .await
    {
        Ok(report) => Ok(grievance_created(&report)),
        Err(error) => {
            let id = idempotency.created_or(&state, &ctx, error).await?;
            sent_grievance(&state, &ctx, id).await
        }
    }
}

fn grievance_created(report: &GrievanceReport) -> Response {
    (
        axum::http::StatusCode::CREATED,
        Json(ApiResponse {
            success: true,
            data: serde_json::json!({
                "grievance_id": report.id,
                "grievance_number": report.grievance_number,
                "status": report.status,
                "message": "Report submitted. Medical Administration is reviewing your claim."
            }),
        }),
    )
        .into_response()
}

/// The answer to a repeated request: the report its first attempt filed.
async fn sent_grievance(
    state: &AppState,
    ctx: &AuthContext,
    id: Uuid,
) -> Result<Response, AppError> {
    let mut tx = state.begin_authed(ctx).await?;
    let report = grievance_repo::find_by_id(&mut *tx, id)
        .await?
        .ok_or_else(|| AppError::NotFound("Grievance report not found.".into()))?;
    tx.commit().await?;
    Ok(grievance_created(&report))
}

pub async fn adjudicate_warn(
    State(state): State<AppState>,
    ctx: AuthContext,
    Path(id): Path<Uuid>,
    Json(payload): Json<AdjudicateRequest>,
) -> Result<impl IntoResponse, AppError> {
    abac::authorize(&ctx, Action::AdjudicateGrievance)?;
    crate::services::admin_step_up::require(&state, &ctx).await?;
    let audit_notes = crate::domain::validation::validate_admin_text_field(
        &payload.audit_notes,
        "Audit notes",
        1000,
    )?;
    let report =
        GrievanceService::adjudicate_warning(&state, &ctx, id, ctx.user_id, audit_notes).await?;

    Ok(Json(ApiResponse {
        success: true,
        data: serde_json::json!({
            "grievance_id": report.id,
            "status": report.status,
            "board_remedy": "Internal Platform Compliance Warning Logged in Doctor Dossier"
        }),
    }))
}

#[derive(Debug, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct RecordAppealRequest {
    pub reason: String,
}

#[derive(Debug, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct DecideAppealRequest {
    /// "UPHOLD" or "OVERTURN".
    pub decision: String,
    pub note: String,
}

/// Appeal reasons and decision notes: 8–2000 characters after trimming.
fn appeal_text(value: &str, field: &str) -> Result<String, AppError> {
    let text = crate::domain::validation::validate_admin_text_field(value, field, 2000)?;
    if text.chars().count() < 8 {
        return Err(AppError::Validation(format!(
            "{field} must be at least 8 characters."
        )));
    }
    Ok(text)
}

/// GET /api/v1/admin/grievances/appeals
pub async fn list_appeals(
    State(state): State<AppState>,
    ctx: AuthContext,
) -> Result<impl IntoResponse, AppError> {
    abac::authorize(&ctx, Action::ViewGrievanceQueue)?;
    let appeals = GrievanceService::list_appeals(&state, &ctx).await?;
    Ok(Json(ApiResponse {
        success: true,
        data: appeals,
    }))
}

/// POST /api/v1/admin/grievances/:id/appeals — recorded by an Admin on the
/// patient's behalf.
pub async fn record_appeal(
    State(state): State<AppState>,
    ctx: AuthContext,
    Path(id): Path<Uuid>,
    Json(payload): Json<RecordAppealRequest>,
) -> Result<impl IntoResponse, AppError> {
    abac::authorize(&ctx, Action::AdjudicateGrievance)?;
    crate::services::admin_step_up::require(&state, &ctx).await?;
    let reason = appeal_text(&payload.reason, "Appeal reason")?;
    let appeal = GrievanceService::record_appeal(&state, &ctx, id, ctx.user_id, reason).await?;
    Ok((
        axum::http::StatusCode::CREATED,
        Json(ApiResponse {
            success: true,
            data: appeal,
        }),
    ))
}

/// POST /api/v1/admin/grievance-appeals/:id/decide
pub async fn decide_appeal(
    State(state): State<AppState>,
    ctx: AuthContext,
    Path(id): Path<Uuid>,
    Json(payload): Json<DecideAppealRequest>,
) -> Result<impl IntoResponse, AppError> {
    abac::authorize(&ctx, Action::AdjudicateGrievance)?;
    crate::services::admin_step_up::require(&state, &ctx).await?;
    let overturn = match payload.decision.as_str() {
        "UPHOLD" => false,
        "OVERTURN" => true,
        _ => {
            return Err(AppError::Validation(
                "decision must be UPHOLD or OVERTURN.".into(),
            ))
        }
    };
    let note = appeal_text(&payload.note, "Decision note")?;
    let result =
        GrievanceService::decide_appeal(&state, &ctx, id, ctx.user_id, overturn, note).await?;
    Ok(Json(ApiResponse {
        success: true,
        data: result,
    }))
}

pub async fn adjudicate_dismiss(
    State(state): State<AppState>,
    ctx: AuthContext,
    Path(id): Path<Uuid>,
    Json(payload): Json<AdjudicateRequest>,
) -> Result<impl IntoResponse, AppError> {
    abac::authorize(&ctx, Action::AdjudicateGrievance)?;
    crate::services::admin_step_up::require(&state, &ctx).await?;
    let audit_notes = crate::domain::validation::validate_admin_text_field(
        &payload.audit_notes,
        "Audit notes",
        1000,
    )?;
    let report =
        GrievanceService::adjudicate_dismiss(&state, &ctx, id, ctx.user_id, audit_notes).await?;

    Ok(Json(ApiResponse {
        success: true,
        data: serde_json::json!({
            "grievance_id": report.id,
            "status": report.status,
            "board_remedy": "Claim Reviewed and Dismissed — No Compliance Action Warranted"
        }),
    }))
}
