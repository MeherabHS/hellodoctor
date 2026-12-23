// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

use crate::auth_context::AuthContext;
use axum::{extract::Request, middleware::Next, response::Response};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};
use uuid::Uuid;

#[derive(Clone)]
pub struct RequestContext {
    pub id: String,
    pub client_type: Option<String>,
    pub client_build: Option<String>,
    pub evidence: Arc<Mutex<RequestEvidence>>,
    /// Set when anything in this request reported an incident under this
    /// request's id (see `system_error::report`). The incident middleware
    /// then adds no second, generic row for the same request.
    pub incident_reported: Arc<AtomicBool>,
}

/// Records that an incident carrying `request_id` was reported while this
/// request's context is active.
pub fn mark_incident_reported(request_id: &str) {
    if let Some(context) = current() {
        if context.id == request_id {
            context.incident_reported.store(true, Ordering::Relaxed);
        }
    }
}

/// True when this request already reported an incident of its own.
pub fn incident_already_reported() -> bool {
    current().is_some_and(|context| context.incident_reported.load(Ordering::Relaxed))
}
#[derive(Clone, Debug, Default)]
pub struct RequestEvidence {
    pub actor: Option<AuthContext>,
    pub appointment: Option<Uuid>,
    pub conversation: Option<Uuid>,
    pub retention_days: u32,
    /// The account a validly signed access token names; see
    /// [`bind_token_user`].
    pub token_user: Option<Uuid>,
}
/// Records the account a validly signed access token names, before the
/// session and device-proof checks, so an incident for a refused request can
/// name the account it affected (product owner, 2026-12-23). Only ever called
/// after the token's signature verified; a forged token names no one.
pub fn bind_token_user(user_id: Uuid) {
    if let Some(context) = current() {
        if let Ok(mut evidence) = context.evidence.lock() {
            evidence.token_user = Some(user_id);
        }
    }
}
/// Where an incident's request came from: the account a verified token named
/// and the app that sent it (the allowlisted `x-client-type` and its build).
pub fn incident_origin() -> (Option<Uuid>, Option<serde_json::Value>) {
    let Some(context) = current() else {
        return (None, None);
    };
    let user = context.evidence.lock().ok().and_then(|e| e.token_user);
    let mut client = None;
    if let Some(app) = context.client_type {
        client = Some(serde_json::json!({
            "client": app,
            "build_number": context.client_build,
            "source": "request",
        }));
    }
    (user, client)
}
pub fn bind_actor(actor: &AuthContext, retention_days: u32) {
    if let Some(context) = current() {
        if let Ok(mut evidence) = context.evidence.lock() {
            evidence.actor = Some(actor.clone());
            evidence.retention_days = retention_days;
        }
    }
}
pub fn bind_consultation(appointment: Uuid, conversation: Option<Uuid>) {
    if let Some(context) = current() {
        if let Ok(mut evidence) = context.evidence.lock() {
            evidence.appointment = Some(appointment);
            if conversation.is_some() {
                evidence.conversation = conversation;
            }
        }
    }
}
pub fn evidence() -> Option<RequestEvidence> {
    let context = current()?;
    let scope = context.evidence.lock().ok()?.clone();
    if scope.actor.is_some() && scope.appointment.is_some() {
        Some(scope)
    } else {
        None
    }
}
tokio::task_local! { pub static REQUEST_CONTEXT: RequestContext; }
pub fn current() -> Option<RequestContext> {
    REQUEST_CONTEXT.try_with(Clone::clone).ok()
}
pub fn request_id() -> String {
    current().map_or_else(|| Uuid::new_v4().to_string(), |c| c.id)
}
pub async fn middleware(request: Request, next: Next) -> Response {
    let (id, client_type, client_build) = {
        let header = |name: &str| {
            request
                .headers()
                .get(name)
                .and_then(|v| v.to_str().ok())
                .map(str::to_owned)
        };
        let id = header("x-request-id")
            .and_then(|s| Uuid::parse_str(&s).ok())
            .unwrap_or_else(Uuid::new_v4)
            .to_string();
        let client_type = header("x-client-type").filter(|s| {
            [
                "PATIENT_FLUTTER",
                "DOCTOR_FLUTTER",
                "DOCTOR_WEB",
                "ADMIN_WEB",
            ]
            .contains(&s.as_str())
        });
        let client_build = header("x-client-build").filter(|s| {
            s.len() <= 40
                && s.bytes()
                    .all(|b| b.is_ascii_alphanumeric() || b == b'.' || b == b'-')
        });
        (id, client_type, client_build)
    };
    REQUEST_CONTEXT
        .scope(
            RequestContext {
                id: id.clone(),
                client_type,
                client_build,
                evidence: Arc::new(Mutex::new(RequestEvidence::default())),
                incident_reported: Arc::new(AtomicBool::new(false)),
            },
            async move {
                let mut response = next.run(request).await;
                if let Ok(value) = id.parse() {
                    response.headers_mut().insert("x-request-id", value);
                }
                response
            },
        )
        .await
}
