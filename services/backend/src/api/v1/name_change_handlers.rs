// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

//! New names of checked Doctors and Peer Navigators, for the Admins who
//! compare them with the register (`services::name_change`).

use crate::abac::{self, Action};
use crate::auth_context::AuthContext;
use crate::error::AppError;
use crate::repository::AppState;
use crate::services::{admin_step_up, name_change};
use axum::{
    extract::{Path, State},
    Json,
};
use chrono::{DateTime, Utc};
use serde::{Deserialize, Serialize};
use uuid::Uuid;

#[derive(Serialize, sqlx::FromRow)]
pub struct WaitingName {
    id: Uuid,
    /// DOCTOR or PEER, and the profile to open.
    role: String,
    profile_id: Option<Uuid>,
    old_name: String,
    new_name: String,
    created_at: DateTime<Utc>,
}

/// `GET /admin/name-changes`: those still waiting, oldest first.
pub async fn list(
    State(state): State<AppState>,
    ctx: AuthContext,
) -> Result<Json<serde_json::Value>, AppError> {
    abac::authorize(&ctx, Action::ManageProfessionalVerification)?;
    let mut tx = state.begin_authed(&ctx).await?;
    let rows: Vec<WaitingName> = sqlx::query_as(
        "SELECT r.id, u.role::text AS role, COALESCE(d.id, p.id) AS profile_id, \
                r.old_name, r.new_name, r.created_at \
           FROM name_change_requests r \
           JOIN users u ON u.id = r.user_id \
           LEFT JOIN doctor_profiles d ON d.user_id = r.user_id \
           LEFT JOIN peer_profiles p ON p.user_id = r.user_id \
          WHERE r.status = 'PENDING' ORDER BY r.created_at, r.id LIMIT 200",
    )
    .fetch_all(&mut *tx)
    .await?;
    tx.commit().await?;
    Ok(Json(serde_json::json!({ "success": true, "data": rows })))
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Decision {
    /// APPROVE or REJECT.
    decision: String,
    /// Why not; the person reads it. Needed to reject.
    #[serde(default)]
    note: String,
}

/// `POST /admin/name-changes/:id/decide`
pub async fn decide(
    State(state): State<AppState>,
    ctx: AuthContext,
    Path(id): Path<Uuid>,
    Json(body): Json<Decision>,
) -> Result<Json<serde_json::Value>, AppError> {
    abac::authorize(&ctx, Action::ManageProfessionalVerification)?;
    admin_step_up::require(&state, &ctx).await?;
    let approve = match body.decision.as_str() {
        "APPROVE" => true,
        "REJECT" => false,
        _ => {
            return Err(AppError::Validation(
                "Decision must be APPROVE or REJECT.".into(),
            ))
        }
    };
    let note = crate::domain::validation::validate_admin_text_field(&body.note, "Reason", 300)?;
    if !approve && note.is_empty() {
        return Err(AppError::Validation(
            "Write why the new name is not accepted.".into(),
        ));
    }
    let note = Some(note.as_str()).filter(|n| !n.is_empty());
    let mut tx = state.begin_authed(&ctx).await?;
    let (person, profile) = name_change::decide(&mut tx, &ctx, id, approve, note).await?;
    tx.commit().await?;
    Ok(Json(serde_json::json!({
        "success": true,
        "data": {
            "id": id, "resource": person.resource(), "profile_id": profile, "approved": approve,
        },
    })))
}
