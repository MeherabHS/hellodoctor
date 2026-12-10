// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

use crate::abac::{self, Action};
use crate::auth_context::AuthContext;
use crate::repository::AppState;
use axum::{extract::State, response::IntoResponse, Json};
use serde::Serialize;

#[derive(Debug, Serialize)]
pub struct ApiResponse<T> {
    pub success: bool,
    pub data: T,
}

#[derive(Debug, Serialize)]
pub struct AppVersionPolicy {
    /// Oldest Care (doctor) app build still supported; 0 = no minimum.
    pub doctor_app_min_build: i64,
}

/// `GET /config/app-version` — the Care app asks the doctor to update when
/// its build is older than this (`DOCTOR_APP_MIN_BUILD`).
pub async fn app_version(
    State(state): State<AppState>,
    ctx: AuthContext,
) -> Result<impl IntoResponse, crate::error::AppError> {
    abac::authorize(&ctx, Action::AnyAuthenticated)?;
    Ok(Json(ApiResponse {
        success: true,
        data: AppVersionPolicy {
            doctor_app_min_build: state.config.doctor_app_min_build.max(0),
        },
    }))
}
