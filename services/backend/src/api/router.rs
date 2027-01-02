// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

use crate::api::middleware::{auth_middleware, global_guard_middleware, idempotency_middleware};
use crate::api::v1::*;
use crate::domain::models::ErrorSeverity;
use crate::error::{ErrorBody, ErrorResponse, ErrorResponseInfo, IncidentDisposition, ResponseMeta};
use crate::repository::AppState;
use crate::services::background;
use crate::system_error::{self, ErrorEvent};
use crate::telemetry;
use axum::{
    error_handling::HandleErrorLayer,
    extract::State,
    http::{HeaderMap, HeaderValue, Method, StatusCode},
    middleware::{from_fn, from_fn_with_state},
    response::{IntoResponse, Response},
    routing::{get, post},
    BoxError, Json, Router,
};
use metrics_exporter_prometheus::PrometheusHandle;
use std::any::Any;
use std::sync::Mutex;
use std::time::{Duration, Instant};
use tower::ServiceBuilder;
use tower_http::catch_panic::CatchPanicLayer;
use tower_http::classify::ServerErrorsFailureClass;
use tower_http::cors::CorsLayer;
use tower_http::limit::RequestBodyLimitLayer;
use tower_http::trace::TraceLayer;

/// Per-request failure logging. Deliberate load shedding (503 from admission
/// control) is counted in `admission_rejected_total` and is not an error;
/// logging each one at ERROR flooded the log during overload (2026-11-17 load
/// test). Every other 5xx is still logged at ERROR here, and AppError also
/// records genuine faults in `system_error_logs`.
fn log_request_failure(
    class: ServerErrorsFailureClass,
    latency: std::time::Duration,
    _span: &tracing::Span,
) {
    match class {
        ServerErrorsFailureClass::StatusCode(status)
            if status == axum::http::StatusCode::SERVICE_UNAVAILABLE =>
        {
            tracing::debug!(
                latency_ms = latency.as_millis() as u64,
                "request shed with 503"
            )
        }
        other => tracing::error!(
            classification = %other,
            latency_ms = latency.as_millis() as u64,
            "response failed"
        ),
    }
}

/// Hard ceiling on request bodies at the HTTP layer (prescription uploads are capped
/// well below this in application logic already; this is the backstop).
pub(crate) const MAX_REQUEST_BODY_BYTES: usize = 15 * 1024 * 1024;

/// Photo upload routes take up to the request ceiling. axum's `Json` extractor
/// otherwise refuses any body over 2 MiB before the handler runs, so two or
/// three intake photos in one request were refused (bug audit backend 3).
/// With an Idempotency-Key the idempotency layer's own 10 MiB buffer applies.
const UPLOAD_BODY_LIMIT: usize = MAX_REQUEST_BODY_BYTES;
/// Covers the work on a request. The wait for an upload's body to arrive comes
/// before it (`admission::receive_upload`).
const REQUEST_TIMEOUT_SECS: u64 = 10;

fn error_envelope(status: StatusCode, code: &'static str, message: String) -> Response {
    let body = ErrorResponse {
        success: false,
        error: ErrorBody {
            code: code.to_string(),
            message,
            details: None,
        },
        meta: ResponseMeta {
            timestamp: chrono::Utc::now(),
            request_id: crate::api::middleware::request_context::request_id(),
        },
    };
    (status, Json(body)).into_response()
}

/// Converts a timeout or load-shed rejection (the only ways this stage can fail) into
/// a real HTTP response, since axum requires the outermost service to be infallible.
/// Both are genuine backend-distress signals — something hung past
/// `REQUEST_TIMEOUT_SECS`, or the server is rejecting work outright under
/// load — so both are reported into the same `system_error_logs` pipeline
/// every other backend failure uses, instead of only ever being visible as
/// a client-side timeout with nothing to correlate it against admin-side.
pub async fn handle_overload_error(err: BoxError) -> Response {
    let (status, code, message, subsystem, severity) = if err.is::<tower::timeout::error::Elapsed>()
    {
        (
            StatusCode::REQUEST_TIMEOUT,
            "REQUEST_TIMEOUT",
            "Request timed out.".to_string(),
            "INTERNAL",
            ErrorSeverity::Error,
        )
    } else {
        (
            StatusCode::SERVICE_UNAVAILABLE,
            "SERVICE_OVERLOADED",
            "Server is under heavy load — please retry shortly.".to_string(),
            "INTERNAL",
            ErrorSeverity::Warning,
        )
    };
    tracing::warn!("Request stage failure: {code}");
    let event = ErrorEvent::new(
        severity,
        subsystem,
        "RequestStage::Overload",
        code,
        message.clone(),
        crate::api::middleware::request_context::request_id(),
    )
    .with_http_status(status.as_u16());
    system_error::report(event);
    error_envelope(status, code, message)
}

/// Converts an unwinding panic from inside any handler into a normal 500
/// response and a `system_error_logs` row, instead of the connection simply
/// dropping with nothing recorded anywhere. Every *handled* failure
/// (`AppError`'s `Internal`/`Database`/`ServiceUnavailable` variants) already
/// reports into this same pipeline (see `error.rs`) — a genuine code bug
/// (an unexpected `None`/`unwrap`, an out-of-bounds index) previously had no
/// equivalent path at all and was invisible to the admin panel.
pub fn handle_panic(payload: Box<dyn Any + Send + 'static>) -> Response {
    let message = if let Some(s) = payload.downcast_ref::<&str>() {
        s.to_string()
    } else if let Some(s) = payload.downcast_ref::<String>() {
        s.clone()
    } else {
        "Handler panicked with a non-string payload.".to_string()
    };
    tracing::error!("Handler panicked: {}", system_error::redact(&message));
    // `CatchPanicLayer`'s callback is only ever given the panic's message
    // payload — never its `PanicInfo` (confirmed by reading tower-http's own
    // source, not assumed) — so the real file:line has to come from the
    // sidecar panic hook `system_error::ensure_panic_location_capture`
    // installs, read here on this same thread immediately after
    // `catch_unwind` returns, before anything else can touch it.
    let mut event = ErrorEvent::new(
        ErrorSeverity::Critical,
        "INTERNAL",
        "HandlerPanic",
        "HANDLER_PANIC",
        message,
        crate::api::middleware::request_context::request_id(),
    )
    .with_http_status(500);
    if let Some(loc) = system_error::take_last_panic_location() {
        event = event.with_stack_trace(loc);
    }
    system_error::report(event);
    let mut response = error_envelope(
        StatusCode::INTERNAL_SERVER_ERROR,
        "INTERNAL_SERVER_ERROR",
        "An unexpected error occurred.".to_string(),
    );
    // Reported above in full; the incident-reporting layer must not add a
    // second, less detailed row.
    response.extensions_mut().insert(
        crate::error::ErrorResponseInfo::new(
            "INTERNAL_SERVER_ERROR",
            "An unexpected error occurred.",
            crate::error::IncidentDisposition::Failure,
        )
        .reported(),
    );
    response
}

pub fn create_router(state: AppState) -> Router {
    create_router_with_metrics(state, telemetry::init_metrics())
}

pub fn create_router_with_metrics(state: AppState, metrics_handle: PrometheusHandle) -> Router {
    let allowed_origins: Vec<HeaderValue> = state
        .config
        .allowed_origins
        .iter()
        .filter_map(|o| o.parse::<HeaderValue>().ok())
        .collect();

    let cors = CorsLayer::new()
        .allow_origin(allowed_origins)
        .allow_methods([
            Method::GET,
            Method::POST,
            Method::PUT,
            Method::PATCH,
            Method::DELETE,
            Method::OPTIONS,
        ])
        .allow_headers(tower_http::cors::Any);

    // Layers execute from last to first: authenticate before preparing any
    // idempotency context. Public credentials/download grants never use it.
    let protected = protected_routes()
        // Innermost: runs after auth, around the handler, so it can see
        // whether the handler wrote its own audit row.
        .route_layer(from_fn_with_state(
            state.clone(),
            crate::api::middleware::admin_audit::middleware,
        ))
        .route_layer(from_fn_with_state(
            state.clone(),
            content_cache_invalidation,
        ))
        .route_layer(from_fn_with_state(state.clone(), idempotency_middleware))
        .route_layer(from_fn_with_state(state.clone(), auth_middleware));

    let api_v1 = public_routes().merge(protected).with_state(state.clone());

    let metrics_router = Router::new()
        .route("/metrics", get(telemetry::metrics_endpoint))
        .route_layer(from_fn_with_state(
            state.clone(),
            telemetry::metrics_auth_guard,
        ))
        .with_state(metrics_handle);

    let health_router = Router::new()
        .route("/healthz", get(health_check))
        .with_state(state.clone());

    Router::new()
        .merge(health_router)
        .nest("/api/v1", api_v1)
        .merge(metrics_router)
        .layer(from_fn_with_state(state.clone(), crate::api::middleware::web_auth::middleware))
        .layer(from_fn_with_state(state.clone(), global_guard_middleware))
        .layer(from_fn_with_state(state.clone(), crate::admission::middleware))
        .layer(from_fn(crate::admission::settle_unread_rejections))
        .layer(from_fn_with_state(state.clone(), crate::api::middleware::transport_guard))
        // Inside the layers below: a request that takes too long still gets
        // its CORS headers, its request id, a metric and a line in the log.
        .layer(
            ServiceBuilder::new()
                .layer(HandleErrorLayer::new(handle_overload_error))
                .load_shed()
                .timeout(Duration::from_secs(REQUEST_TIMEOUT_SECS)),
        )
        .layer(cors)
        .layer(TraceLayer::new_for_http().make_span_with(|request: &axum::http::Request<axum::body::Body>| {
            tracing::debug_span!("request", method=%request.method(), path=request.uri().path())
        }).on_failure(log_request_failure))
        .layer(from_fn(telemetry::track_metrics))
        .layer(RequestBodyLimitLayer::new(MAX_REQUEST_BODY_BYTES))
        // Placed inside (closer to the handler than) `request_context`'s
        // layer below, so a caught panic still runs while that request's
        // task-local context is active — `handle_panic` calling
        // `request_id()` resolves the real per-request id, not a fallback.
        .layer(CatchPanicLayer::custom(handle_panic))
        // Every error response (4xx and 5xx not already reported) reaches the
        // Admin incident log. Inside `request_context` so the request id is
        // known; outside everything else so auth, rate-limit, admission,
        // unknown-route and body-limit refusals are all seen.
        .layer(from_fn(crate::api::middleware::incident_reporting::middleware))
        .layer(from_fn(crate::api::middleware::request_context::middleware))
        .layer(from_fn(default_no_store))
        .layer(from_fn_with_state(state, crate::admission::receive_upload))
}

/// Cache-poisoning and replay guard: any response that does not choose its
/// own caching policy (images do) is marked `no-store`, so no shared cache,
/// CDN or proxy ever stores or replays API data, including error pages.
async fn default_no_store(
    request: axum::extract::Request,
    next: axum::middleware::Next,
) -> axum::response::Response {
    let mut response = next.run(request).await;
    response
        .headers_mut()
        .entry(axum::http::header::CACHE_CONTROL)
        .or_insert(axum::http::HeaderValue::from_static("no-store"));
    response
}

/// Since when `/healthz` has got no answer from the database or Redis, without
/// a good check in between.
static SILENT_SINCE: Mutex<Option<Instant>> = Mutex::new(None);

/// One check without an answer is no incident: the database and Redis have a
/// quarter of a second each, and a busy moment can take longer. If the next
/// check finds the same, it is one. Checks at the same moment are one check.
const ONE_MISS: Duration = Duration::from_secs(5);

/// The health check's 503 when `part` did not answer in time.
fn no_answer(
    since: &Mutex<Option<Instant>>,
    now: Instant,
    part: &'static str,
    body: serde_json::Value,
) -> Response {
    metrics::counter!("readiness_dependency_failures_total").increment(1);
    let first = *since
        .lock()
        .unwrap_or_else(|e| e.into_inner())
        .get_or_insert(now);
    let disposition = if now.duration_since(first) < ONE_MISS {
        tracing::warn!(
            incident = system_error::log_class::EXPECTED,
            part,
            "health check got no answer in time; the next one decides"
        );
        IncidentDisposition::Expected
    } else {
        IncidentDisposition::Failure
    };
    let mut answer = (StatusCode::SERVICE_UNAVAILABLE, Json(body)).into_response();
    answer.extensions_mut().insert(ErrorResponseInfo::new(
        "SERVICE_UNAVAILABLE",
        format!("{part} did not answer the health check in time."),
        disposition,
    ));
    answer
}

/// `GET /healthz` — a real readiness check, not a static "OK". Verifies the
/// live database's applied migrations actually match what this compiled
/// binary's embedded migrator expects, and checks the required Redis dependency
/// with a bounded PING (see `migration_status` module doc
/// comment for the incident — B-01 — this closes). Never leaks raw SQL
/// errors or schema internals in the response body; any underlying DB error
/// is logged via `tracing` instead.
async fn health_check(State(state): State<AppState>) -> Response {
    match tokio::time::timeout(
        Duration::from_millis(250),
        crate::migration_status::check(&state.db, &crate::migration_status::MIGRATOR),
    )
    .await
    {
        Ok(Ok(status)) if status.schema_ready => {
            let redis_ready = matches!(
                tokio::time::timeout(Duration::from_millis(250), async {
                    let mut connection = state.redis.get().await.ok()?;
                    let reply: String = deadpool_redis::redis::cmd("PING")
                        .query_async(&mut connection)
                        .await
                        .ok()?;
                    Some(reply == "PONG")
                })
                .await,
                Ok(Some(true))
            );
            let body = serde_json::json!({
                "status": if redis_ready { "ready" } else { "not_ready" },
                "database": "ready",
                "redis": if redis_ready { "ready" } else { "unreachable" },
                "migrations": "current",
                "binary_latest_migration": status.binary_latest.to_string(),
                "database_latest_migration": status.database_latest.map(|v| v.to_string()),
            });
            if !redis_ready {
                return no_answer(&SILENT_SINCE, Instant::now(), "Redis", body);
            }
            *SILENT_SINCE.lock().unwrap_or_else(|e| e.into_inner()) = None;
            Json(body).into_response()
        }
        Ok(Ok(status)) => (
            StatusCode::SERVICE_UNAVAILABLE,
            Json(serde_json::json!({
                "status": "not_ready",
                "database": "reachable",
                "migrations": "behind",
                "binary_latest_migration": status.binary_latest.to_string(),
                "database_latest_migration": status.database_latest.map(|v| v.to_string()),
            })),
        )
            .into_response(),
        _ => {
            // A readiness probe remains cheap during an outage; do not write a
            // database error per probe or wait the full pool acquisition timeout.
            let body = serde_json::json!({
                "status": "not_ready",
                "database": "unreachable",
                "migrations": "unknown",
                "binary_latest_migration": crate::migration_status::MIGRATOR
                    .migrations
                    .iter()
                    .map(|m| m.version)
                    .max()
                    .unwrap_or(0)
                    .to_string(),
                "database_latest_migration": serde_json::Value::Null,
            });
            no_answer(&SILENT_SINCE, Instant::now(), "The database", body)
        }
    }
}

/// `GET /api/v1/health/background`: `503` when a background job (reminders,
/// pushes, emails, clean-up) has not finished for 15 minutes. Apart from
/// `/healthz` on purpose: that one decides whether this container may serve
/// people, and a late reminder must not take sign-in or calls down. The names
/// of late jobs go to the server log only.
async fn background_health() -> impl IntoResponse {
    let late = background::JOBS.late(background::LATE_AFTER);
    if late.is_empty() {
        return (StatusCode::OK, Json(serde_json::json!({"status": "ok"})));
    }
    tracing::error!(jobs = ?late, "background jobs are late");
    (
        StatusCode::SERVICE_UNAVAILABLE,
        Json(serde_json::json!({"status": "late"})),
    )
}

/// Recovery operator probe. It deliberately exposes only safe operational
/// state and is available solely with the separately issued recovery token;
/// ordinary Patient, Doctor and Admin credentials are not accepted here.
async fn recovery_status(State(state): State<AppState>, headers: HeaderMap) -> Response {
    if !crate::api::middleware::global_guard::recovery_operator_authenticated(&state, &headers) {
        return StatusCode::UNAUTHORIZED.into_response();
    }
    Json(serde_json::json!({
        "recovery_mode": state.config.recovery_mode,
        "outbound_operations": "disabled",
        "scheduler": "stopped",
        "operator_authorization": "verified"
    }))
    .into_response()
}

/// Explicit, auditable allow-list of routes reachable with no bearer token at
/// all: OTP/password login steps (there is no caller identity yet to
/// authenticate — that's the whole point), token refresh, and the Agora
/// webhook (authorized instead by its own signature check, see
/// `webhook_handlers`). Everything else lives in `protected_routes` and is
/// gated by `auth_middleware` as a group — adding a new route here is a
/// deliberate, visible choice to make it public, not an accident.
fn public_routes() -> Router<AppState> {
    Router::new()
        .route("/recovery/status", get(recovery_status))
        // Pictures in transactional emails; no sign-in (product owner,
        // 2026-12-23).
        .route("/email-assets/:name", get(crate::email_assets::serve))
        .route(
            "/documents/download",
            get(prescription_handlers::download_document),
        )
        .route(
            "/auth/patient/register",
            axum::routing::post(auth_handlers::patient_register),
        )
        .route(
            "/auth/patient/login",
            axum::routing::post(auth_handlers::patient_login),
        )
        .route(
            "/auth/patient/verify-otp",
            axum::routing::post(auth_handlers::patient_verify_otp),
        )
        .route(
            "/auth/doctor/login",
            axum::routing::post(auth_handlers::doctor_login),
        )
        .route(
            "/auth/doctor/register",
            axum::routing::post(auth_handlers::doctor_register),
        )
        .route(
            "/auth/peer/register",
            axum::routing::post(crate::api::v1::peer_handlers::register),
        )
        .route(
            "/auth/care/login",
            axum::routing::post(crate::api::v1::peer_handlers::care_login),
        )
        .route(
            "/auth/care/verify-otp",
            axum::routing::post(crate::api::v1::peer_handlers::care_verify_otp),
        )
        .route(
            "/auth/peer/login",
            axum::routing::post(crate::api::v1::peer_handlers::login),
        )
        .route(
            "/auth/peer/verify-otp",
            axum::routing::post(crate::api::v1::peer_handlers::verify_otp),
        )
        .route(
            "/legal/documents",
            get(legal_handlers::list_current_documents),
        )
        .route("/health/background", get(background_health))
        .route(
            "/auth/doctor/verify-otp",
            axum::routing::post(auth_handlers::doctor_verify_otp),
        )
        .route(
            "/auth/admin/login",
            axum::routing::post(auth_handlers::admin_login),
        )
        .route(
            "/auth/admin/verify-otp",
            axum::routing::post(auth_handlers::admin_verify_otp),
        )
        .route(
            "/auth/refresh",
            axum::routing::post(auth_handlers::refresh_token),
        )
        .route("/auth/logout", axum::routing::post(auth_handlers::logout))
        .route(
            "/auth/password-reset/request",
            axum::routing::post(auth_handlers::request_password_reset),
        )
        .route(
            "/auth/password-reset/verify-otp",
            axum::routing::post(auth_handlers::verify_password_reset_otp),
        )
        .route(
            "/auth/password-reset/complete",
            axum::routing::post(auth_handlers::complete_password_reset),
        )
        // Accepting an Admin invitation (public; the emailed token is the secret).
        .route(
            "/auth/admin/invitations/lookup",
            axum::routing::post(admin_team_handlers::lookup),
        )
        .route(
            "/auth/admin/invitations/accept",
            axum::routing::post(admin_team_handlers::accept),
        )
        .route(
            "/webhooks/agora/presence",
            axum::routing::post(webhook_handlers::handle_agora_presence_webhook),
        )
}

/// Everything else. Gated as a group by `auth_middleware` (see
/// `create_router_with_metrics`) — a route added here is authenticated
/// automatically; resource-level ownership/role checks still happen inside
/// each handler via `abac::authorize` and `AuthContext`.
/// Clears the soft content cache (`content_cache.rs`) after any successful
/// change to articles or facilities, so patients see Admin edits at once, and
/// the lists read once for everybody (`shared_answers.rs`) after an Admin's
/// change to something they show.
async fn content_cache_invalidation(
    State(state): State<AppState>,
    request: axum::extract::Request,
    next: axum::middleware::Next,
) -> axum::response::Response {
    let changes = !matches!(
        *request.method(),
        axum::http::Method::GET | axum::http::Method::HEAD | axum::http::Method::OPTIONS
    );
    let path = request.uri().path().to_owned();
    let response = next.run(request).await;
    if changes && response.status().is_success() {
        let rest = path.strip_prefix("/api/v1").unwrap_or(&path);
        if crate::shared_answers::changes_the_lists(rest) {
            state.shared_answers.renew_lists();
        }
        if crate::shared_answers::changes_the_answers(rest) {
            state.shared_answers.renew_answers();
        }
        if [
            "/admin/articles",
            "/admin/article-categories",
            "/doctor/articles",
        ]
        .iter()
        .any(|p| rest.starts_with(p))
        {
            state
                .content_cache
                .invalidate(crate::content_cache::Area::Articles);
        } else if rest.starts_with("/admin/facilities")
            || rest.starts_with("/admin/facility-services")
        {
            state
                .content_cache
                .invalidate(crate::content_cache::Area::Facilities);
        }
    }
    response
}

fn protected_routes() -> Router<AppState> {
    Router::new()
        .route(
            "/auth/change-password",
            axum::routing::post(auth_handlers::change_password),
        )
        .route("/client-errors", axum::routing::post(client_error_handlers::submit_client_error)
            .layer(axum::extract::DefaultBodyLimit::max(16 * 1024)))
        .route("/doctor/articles", get(article_handlers::list_own).post(article_handlers::create))
        .route("/doctor/articles/:id", get(article_handlers::own_detail).patch(article_handlers::update))
        .route("/doctor/articles/:id/publish", axum::routing::post(article_handlers::publish))
        .route("/doctor/articles/:id/archive", axum::routing::post(article_handlers::archive))
        .route("/doctor/verification/submissions", get(crate::api::v1::doctor_verification_handlers::own_submissions).post(crate::api::v1::doctor_verification_handlers::submit).layer(axum::extract::DefaultBodyLimit::max(crate::api::v1::doctor_verification_handlers::MAX_SUBMISSION_BODY)))
        .route("/doctor/articles/:id/cover", axum::routing::post(crate::services::article_media_service::doctor_upload).layer(axum::extract::DefaultBodyLimit::max(crate::services::article_media_service::MAX_COVER_UPLOAD * 4 / 3 + 1024)))
        .route("/articles", get(article_handlers::feed))
        .route("/articles/:id", get(article_handlers::detail))
        .route("/articles/:id/quiz", get(patient_quiz_handlers::read))
        .route("/articles/:id/quiz/check", post(patient_quiz_handlers::check).layer(axum::extract::DefaultBodyLimit::max(1024)))
        .route("/articles/:id/cover", get(crate::services::article_media_service::cover))
        // Facilities & Services: patients read published facilities only.
        .route("/facilities", get(crate::api::v1::facility_handlers::directory))
        .route("/facilities/counties", get(crate::api::v1::facility_handlers::counties))
        .route("/facilities/:id", get(crate::api::v1::facility_handlers::detail))
        .route("/facilities/:id/image", get(crate::api::v1::facility_handlers::image))
        .route("/admin/facility-services", get(crate::api::v1::facility_handlers::admin_services))
        .route("/admin/facilities", get(crate::api::v1::facility_handlers::admin_list).post(crate::api::v1::facility_handlers::admin_create).layer(axum::extract::DefaultBodyLimit::max(64 * 1024)))
        .route("/admin/facilities/:id", get(crate::api::v1::facility_handlers::admin_detail).patch(crate::api::v1::facility_handlers::admin_edit).layer(axum::extract::DefaultBodyLimit::max(64 * 1024)))
        .route("/admin/facilities/:id/image", get(crate::api::v1::facility_handlers::admin_image).post(crate::api::v1::facility_handlers::admin_upload_image).delete(crate::api::v1::facility_handlers::admin_remove_image).layer(axum::extract::DefaultBodyLimit::max(crate::api::v1::facility_handlers::MAX_IMAGE_UPLOAD)))
        .route("/admin/facilities/:id/:action", post(crate::api::v1::facility_handlers::admin_transition).layer(axum::extract::DefaultBodyLimit::max(1024)))
        .route("/admin/article-categories", get(admin_article_handlers::categories).post(admin_article_handlers::create_category))
        .route("/admin/article-categories/:id", axum::routing::patch(admin_article_handlers::edit_category).delete(admin_article_handlers::delete_category))
        .route("/admin/articles", get(admin_article_handlers::list).post(admin_article_handlers::create))
        .route("/admin/articles/:id", get(admin_article_handlers::detail).patch(admin_article_handlers::edit))
        .route("/admin/articles/:id/cover", get(crate::services::article_media_service::admin_cover).post(crate::services::article_media_service::upload).layer(axum::extract::DefaultBodyLimit::max(crate::services::article_media_service::MAX_ADMIN_IMAGE_UPLOAD)))
        .route("/admin/articles/:id/:action", post(admin_article_handlers::transition))
        .route("/admin/articles/:id/quiz", get(crate::api::v1::admin_quiz_handlers::get).patch(crate::api::v1::admin_quiz_handlers::save).layer(axum::extract::DefaultBodyLimit::max(crate::domain::article_quizzes::MAX_REQUEST_BYTES)))
        .route("/admin/articles/:id/quiz/import-preview", post(crate::api::v1::admin_quiz_handlers::import_preview).layer(axum::extract::DefaultBodyLimit::max(crate::domain::article_quizzes::MAX_REQUEST_BYTES)))
        .route("/admin/articles/:id/quiz/import", post(crate::api::v1::admin_quiz_handlers::import_confirm).layer(axum::extract::DefaultBodyLimit::max(crate::domain::article_quizzes::MAX_REQUEST_BYTES)))
        .route("/admin/articles/:id/quiz/:revision/:action", post(crate::api::v1::admin_quiz_handlers::transition).layer(axum::extract::DefaultBodyLimit::max(1024)))
        // Doctors
        .route("/doctors", get(doctor_handlers::list_doctors))
        .route("/doctors/:id", get(doctor_handlers::get_doctor))
        .route("/doctors/:id/slots", get(doctor_handlers::get_doctor_slots))
        .route("/doctors/:id/slots/:slot_id/hold", axum::routing::post(doctor_handlers::hold_slot).delete(doctor_handlers::release_slot))
        .route("/doctor/profile", get(doctor_handlers::get_own_profile).patch(doctor_handlers::update_own_profile))
        .route("/doctor/profile/photo", axum::routing::post(crate::api::v1::profile_picture_handlers::upload_doctor_photo)
            .get(crate::api::v1::profile_picture_handlers::get_own_doctor_photo)
            .delete(crate::api::v1::profile_picture_handlers::delete_doctor_photo))
        .route("/doctors/:id/photo", get(crate::api::v1::profile_picture_handlers::get_directory_doctor_photo))
        .route("/doctor/duty", get(doctor_handlers::get_own_duty).put(doctor_handlers::update_own_duty))
        .route("/doctor/slots", get(doctor_handlers::list_own_slots).post(doctor_handlers::create_own_slot))
        .route("/peer/profile", get(crate::api::v1::peer_handlers::get_profile).patch(crate::api::v1::peer_handlers::update_profile))
        .route("/peer/profile/photo", axum::routing::post(crate::api::v1::profile_picture_handlers::upload_peer_photo)
            .get(crate::api::v1::profile_picture_handlers::get_own_peer_photo)
            .delete(crate::api::v1::profile_picture_handlers::delete_peer_photo))
        .route("/peer-requests/:id/counterpart-photo", get(crate::api::v1::profile_picture_handlers::get_peer_request_counterpart_photo))
        .route("/appointments/:id/counterpart-photo", get(crate::api::v1::profile_picture_handlers::get_appointment_counterpart_photo))
        .route("/peer/slots", get(crate::api::v1::peer_handlers::list_slots).post(crate::api::v1::peer_handlers::create_slot))
        .route("/peer/slots/:slot_id", axum::routing::delete(crate::api::v1::peer_handlers::cancel_slot))
        .route("/peers", get(crate::api::v1::peer_handlers::directory))
        .route("/peers/:peer_id/slots", get(crate::api::v1::peer_handlers::peer_open_slots))
        .route("/peer-requests", get(crate::api::v1::peer_handlers::list_my_requests).post(crate::api::v1::peer_handlers::create_request))
        .route("/peer-requests/:id/cancel", axum::routing::post(crate::api::v1::peer_handlers::cancel_request))
        .route("/peer/requests", get(crate::api::v1::peer_handlers::list_inbox))
        // Live nudges for new chat messages; content stays on the HTTP routes.
        .route("/chat/live", get(crate::services::chat_live::live))
        .route("/chat/unread", get(chat_handlers::unread_chats))
        .route("/peer-chats", get(crate::api::v1::peer_chat_handlers::list))
        .route("/peer-requests/:id/call", get(crate::api::v1::peer_chat_handlers::call_state))
        .route("/peer-requests/:id/rtc-token", axum::routing::post(crate::api::v1::peer_chat_handlers::call_token))
        .route("/peer-chats/:id/messages", get(crate::api::v1::peer_chat_handlers::messages).post(crate::api::v1::peer_chat_handlers::send))
        .route("/peer-chats/:id/attachments", axum::routing::post(crate::api::v1::peer_chat_handlers::upload_image).layer(axum::extract::DefaultBodyLimit::max(UPLOAD_BODY_LIMIT)))
        .route("/peer-chats/:id/messages/:message_id/attachment", get(crate::api::v1::peer_chat_handlers::view_image))
        .route("/peer-chats/:id/read", axum::routing::post(crate::api::v1::peer_chat_handlers::mark_read))
        .route("/peer-chats/:id/referrals", axum::routing::post(crate::api::v1::peer_chat_handlers::refer))
        .route("/peer/referral-doctors", get(crate::api::v1::peer_handlers::referral_doctors))
        .route("/peer/qna/questions", get(crate::api::v1::peer_handlers::list_questions))
        .route("/peer/qna/questions/:question_id/answers", axum::routing::post(crate::api::v1::peer_handlers::answer_question))
        .route("/peer/requests/:id/:action", axum::routing::post(crate::api::v1::peer_handlers::decide_request))
        .route("/doctor/slots/:slot_id", axum::routing::delete(doctor_handlers::cancel_own_slot).patch(doctor_handlers::update_own_slot))
        .route("/doctor/appointments", get(doctor_handlers::list_own_appointments))
        .route("/appointments/:id/trace-ack", axum::routing::post(crate::api::v1::trace_handlers::acknowledge))
        .route("/admin/grievances/:id/timeline", get(crate::api::v1::trace_handlers::grievance_timeline))
        .route("/admin/appointments/:id/reschedule", axum::routing::post(crate::api::v1::trace_handlers::reschedule))
        .route("/admin/name-changes", get(crate::api::v1::name_change_handlers::list))
        .route("/admin/name-changes/:id/decide", axum::routing::post(crate::api::v1::name_change_handlers::decide))
        .route("/admin/appointments/:id/cancel", axum::routing::post(crate::api::v1::trace_handlers::cancel))
        // Notifications (own-inbox only; see notification_handlers.rs)
        .route("/notifications", get(notification_handlers::list_own_notifications))
        .route("/notifications/unread-count", get(notification_handlers::unread_count))
        .route("/notifications/read-all", axum::routing::post(notification_handlers::mark_all_read))
        .route("/notifications/:id/read", axum::routing::post(notification_handlers::mark_read))
        .route("/notifications/devices", axum::routing::post(notification_handlers::register_device))
        .route("/notifications/devices/revoke", axum::routing::post(notification_handlers::revoke_device))
        .route("/notifications/preferences", get(notification_handlers::get_preferences).put(notification_handlers::update_preferences))
        .route("/notifications/:id", get(notification_handlers::detail))
        .route("/doctor/chats", get(doctor_handlers::list_own_chats))
        .route("/doctor/appointments/:current_appointment_id/patient-history", get(doctor_handlers::list_patient_history))
        .route("/doctor/appointments/:current_appointment_id/patient-history/:historical_consultation_id", get(doctor_handlers::get_patient_history_detail))
        .route("/doctor/consultations/:appointment_id/summary", get(doctor_handlers::consultation_summary))
        .route("/doctor/qna/questions", get(doctor_handlers::list_open_questions))
        .route("/doctor/qna/questions/:question_id/answers", axum::routing::post(doctor_handlers::answer_question))
        .route("/doctor/legal/acceptances", get(legal_handlers::get_own_acceptances))
        .route(
            "/patients/legal/acceptances",
            get(legal_handlers::get_patient_acceptances),
        )
        // Patients
        .route("/patients/me/data-requests", get(crate::api::v1::data_rights_handlers::list_own).post(crate::api::v1::data_rights_handlers::create))
        .route("/admin/patient-data-requests", get(crate::api::v1::data_rights_handlers::list_for_review))
        .route("/admin/patient-data-requests/:id", axum::routing::patch(crate::api::v1::data_rights_handlers::review))
        .route("/patients/me", get(patient_handlers::get_own_profile).patch(patient_handlers::update_own_profile))
        .route("/patients/me/photo", axum::routing::post(crate::api::v1::profile_picture_handlers::upload_patient_photo)
            .get(crate::api::v1::profile_picture_handlers::get_patient_photo)
            .delete(crate::api::v1::profile_picture_handlers::delete_patient_photo))
        .route("/patients/me/appointments", get(patient_handlers::list_own_appointments))
        .route("/patients/me/documents", get(patient_handlers::list_own_documents))
        .route("/patients/me/qna/questions", get(patient_handlers::list_answered_questions).post(patient_handlers::submit_question))
        .route("/patients/me/profiles", get(patient_handlers::list_profiles).post(patient_handlers::create_dependent_profile))
        .route("/patients/me/profiles/:id", axum::routing::patch(patient_handlers::update_dependent_profile))
        .route("/config/app-version", get(config_handlers::app_version))
        // Appointments
        .route(
            "/appointments/book",
            axum::routing::post(appointment_handlers::book_appointment),
        )
        .route(
            "/appointments/:id",
            get(appointment_handlers::get_appointment),
        )
        .route(
            "/appointments/:id/conversation",
            get(appointment_handlers::get_conversation_for_appointment),
        )
        .route(
            "/appointments/:id/consultation",
            get(appointment_handlers::get_consultation_for_appointment),
        )
        .route(
            "/appointments/:id/prescriptions",
            axum::routing::post(prescription_handlers::upload_patient_intake)
                .get(prescription_handlers::list_patient_intake)
                .layer(axum::extract::DefaultBodyLimit::max(UPLOAD_BODY_LIMIT)),
        )
        .route(
            "/appointments/:id/prescriptions/:document_id",
            axum::routing::delete(prescription_handlers::remove_patient_intake),
        )
        .route(
            "/appointments/:id/documents/:document_id",
            get(prescription_handlers::get_document_download_url),
        )
        .route(
            "/appointments/:id/documents/:document_id/viewed",
            axum::routing::post(prescription_handlers::document_viewed),
        )
        .route("/chat/:id/attachments", axum::routing::post(crate::api::v1::chat_attachment_handlers::upload).layer(axum::extract::DefaultBodyLimit::max(UPLOAD_BODY_LIMIT)))
        .route("/chat/:id/messages/:message_id/attachment", get(crate::api::v1::chat_attachment_handlers::view))
        // Consultations & Agora
        .route(
            "/consultations/:appointment_id/rtc-token",
            axum::routing::post(consultation_handlers::mint_agora_token),
        )
        .route(
            "/consultations/:appointment_id/join-eligibility",
            get(consultation_handlers::join_eligibility),
        )
        .route(
            "/consultations/:appointment_id/telemetry",
            axum::routing::post(consultation_handlers::submit_telemetry),
        )
        .route(
            "/consultations/:appointment_id/telemetry/events",
            axum::routing::post(consultation_handlers::submit_telemetry_events),
        )
        .route(
            "/consultations/:appointment_id/complete",
            axum::routing::post(consultation_handlers::complete_consultation),
        )
        .route(
            "/consultations/:appointment_id/end-call",
            axum::routing::post(consultation_handlers::end_call),
        )
        .route(
            "/consultations/:appointment_id/prescription",
            axum::routing::post(prescription_handlers::upload_doctor_prescription)
                .get(prescription_handlers::list_doctor_prescription_pages)
                .layer(axum::extract::DefaultBodyLimit::max(UPLOAD_BODY_LIMIT)),
        )
        .route(
            "/consultations/:appointment_id/prescription/corrections",
            axum::routing::post(prescription_handlers::add_prescription_correction)
                .get(prescription_handlers::list_prescription_corrections),
        )
        .route(
            "/consultations/:appointment_id/complete-no-rx",
            axum::routing::post(prescription_handlers::complete_no_rx),
        )
        // 24-Hour Clinical Chat
        .route(
            "/chat/:conversation_id/messages",
            axum::routing::post(chat_handlers::send_chat_message)
                .get(chat_handlers::get_chat_messages),
        )
        .route(
            "/chat/:conversation_id/read",
            axum::routing::post(chat_handlers::mark_chat_read),
        )
        // Grievances
        .route(
            "/grievances",
            axum::routing::post(grievance_handlers::submit_grievance),
        )
        .route(
            "/admin/grievances/:id/warn",
            axum::routing::post(grievance_handlers::adjudicate_warn),
        )
        .route(
            "/admin/grievances/:id/dismiss",
            axum::routing::post(grievance_handlers::adjudicate_dismiss),
        )
        // Appeals recorded by an Admin (docs/admin-ui/ADMIN_REDESIGN_PLAN.md).
        .route("/admin/grievances/appeals", get(grievance_handlers::list_appeals))
        .route(
            "/admin/grievances/:id/appeals",
            axum::routing::post(grievance_handlers::record_appeal),
        )
        .route(
            "/admin/grievance-appeals/:id/decide",
            axum::routing::post(grievance_handlers::decide_appeal),
        )
        // Activity Log: who did what and when, for every Admin.
        .route("/admin/activity", get(activity_handlers::list_activity))
        .route("/admin/notifications", get(activity_handlers::notifications))
        .route("/admin/audit/views", axum::routing::post(activity_handlers::record_view))
        .route("/admin/audit/exports", axum::routing::post(activity_handlers::record_export).layer(axum::extract::DefaultBodyLimit::max(1024)))
        .route("/admin/audit/record-exports", axum::routing::post(activity_handlers::record_file_export).layer(axum::extract::DefaultBodyLimit::max(1024)))
        .route("/admin/audit/report-exports", axum::routing::post(activity_handlers::record_report_export).layer(axum::extract::DefaultBodyLimit::max(1024)))
        // Admin Team: invite other Admins by email.
        .route("/admin/team", get(admin_team_handlers::team))
        // The signed-in Admin's own profile page.
        .route("/admin/me", get(admin_profile_handlers::me))
        .route("/admin/me/details", axum::routing::patch(admin_profile_handlers::set_details).layer(axum::extract::DefaultBodyLimit::max(1024)))
        .route("/admin/me/photo", get(admin_profile_handlers::get_photo)
            .post(admin_profile_handlers::upload_photo)
            .delete(admin_profile_handlers::delete_photo))
        .route("/admin/reauth", axum::routing::post(admin_team_handlers::reauth).layer(axum::extract::DefaultBodyLimit::max(1024)))
        .route("/admin/team/invitations", axum::routing::post(admin_team_handlers::invite))
        .route("/admin/team/invitations/:id/resend", axum::routing::post(admin_team_handlers::resend))
        .route("/admin/team/invitations/:id/revoke", axum::routing::post(admin_team_handlers::revoke))
        // Switching an Admin's or a Patient's account off, and on again.
        .route("/admin/accounts/:id/deactivate", axum::routing::post(crate::api::v1::account_access_handlers::deactivate).layer(axum::extract::DefaultBodyLimit::max(8192)))
        .route("/admin/accounts/:id/reactivate", axum::routing::post(crate::api::v1::account_access_handlers::reactivate).layer(axum::extract::DefaultBodyLimit::max(8192)))
        // Q&A answer audit.
        .route("/admin/qna/answers", get(qna_audit_handlers::list_answers))
        .route(
            "/admin/qna/answers/:id/reviews",
            get(qna_audit_handlers::list_reviews).post(qna_audit_handlers::review_answer),
        )
        // Admin & Telemetry & Governance
        .route("/admin/overview", get(admin_handlers::get_admin_overview))
        .route("/admin/programme-results", get(crate::api::v1::programme_handlers::results))
        .route("/admin/programme-peers", get(crate::api::v1::programme_handlers::peers))
        .route("/admin/programme-months", get(crate::api::v1::programme_handlers::all_months))
        .route("/admin/peers", get(crate::api::v1::peer_handlers::admin_list))
        .route("/admin/peers/page", get(crate::api::v1::peer_handlers::admin_list_page))
        .route("/admin/peer-directory", get(crate::api::v1::peer_handlers::admin_directory))
        .route("/admin/peer-directory/page", get(crate::api::v1::peer_handlers::admin_directory_page))
        .route("/admin/patients/:id/peer-sessions", get(crate::api::v1::peer_handlers::admin_patient_sessions))
        .route("/admin/peers/:peer_id/history", get(crate::api::v1::peer_handlers::admin_history))
        .route("/admin/peer-sessions/:request_id/timeline", get(crate::api::v1::peer_handlers::admin_peer_session_timeline))
        .route("/admin/peer-sessions/:request_id/cancel", axum::routing::post(crate::api::v1::peer_handlers::admin_cancel_session))
        .route("/admin/peers/:peer_id/data-rights/erase", axum::routing::post(admin_handlers::execute_peer_data_rights))
        .route("/admin/peers/:peer_id/:action", axum::routing::post(crate::api::v1::peer_handlers::admin_decide))
        .route(
            "/admin/doctors",
            get(admin_handlers::list_admin_doctors).post(admin_handlers::create_doctor),
        )
        .route(
            "/admin/doctors/:id/dossier",
            get(admin_handlers::get_doctor_dossier),
        )
        .route(
            "/admin/command/telemetry",
            get(admin_handlers::get_command_telemetry),
        )
        .route(
            "/admin/slots",
            get(admin_handlers::list_admin_slots).post(admin_handlers::create_or_toggle_slot),
        )
        .route("/admin/patients", get(admin_handlers::list_admin_patients))
        .route("/admin/patient-directory", get(admin_handlers::get_patient_directory))
        .route("/admin/doctor-directory", get(admin_handlers::get_doctor_directory))
        .route(
            "/admin/patients/:id/dossier",
            get(admin_handlers::get_patient_dossier),
        )
        .route(
            "/admin/patients/:id/data-rights/erase",
            axum::routing::post(admin_handlers::execute_patient_data_rights),
        )
        .route(
            "/admin/doctors/:id/data-rights/erase",
            axum::routing::post(admin_handlers::execute_doctor_data_rights),
        )
        .route("/admin/doctors/pending-verification", get(admin_handlers::list_pending_doctor_verifications))
        .route(
            "/admin/doctors/:id/verify",
            axum::routing::post(admin_handlers::verify_doctor_professional_registration),
        )
        .route("/admin/doctors/:id/verification-submissions", get(crate::api::v1::doctor_verification_handlers::admin_submissions))
        .route("/admin/doctors/:id/verification-documents/:document_id", get(crate::api::v1::doctor_verification_handlers::admin_document))
        .route(
            "/admin/doctors/:id/reject",
            axum::routing::post(admin_handlers::reject_doctor_professional_registration),
        )
        .route(
            "/admin/doctors/:id/revoke",
            axum::routing::post(admin_handlers::revoke_doctor_professional_registration),
        )
        .route(
            "/admin/doctors/:id/reinstate",
            axum::routing::post(admin_handlers::reinstate_doctor_professional_registration),
        )
        .route(
            "/admin/compliance/alerts",
            get(admin_handlers::get_compliance_alerts),
        )
        .route("/admin/compliance/trace", post(admin_handlers::trace_identity))
        .route("/admin/legal/acceptances/:user_id", get(legal_handlers::admin_list_acceptances))
        .route("/admin/logs", get(admin_handlers::list_admin_logs))
        .route(
            "/admin/logs/simulate",
            axum::routing::post(admin_handlers::simulate_admin_log),
        )
        .route(
            "/admin/grievances",
            get(admin_handlers::list_admin_grievances),
        )
        .route(
            "/admin/system-errors",
            get(admin_handlers::list_system_errors),
        )
        .route(
            "/admin/system-errors/:id",
            get(admin_handlers::get_system_error),
        )
        .route(
            "/admin/system-errors/:id/acknowledge",
            axum::routing::post(admin_handlers::acknowledge_system_error),
        )
        .route(
            "/admin/system/backup-status",
            get(crate::api::v1::backup_status_handlers::backup_status),
        )
        .route(
            "/admin/system-errors/:id/resolve",
            axum::routing::post(admin_handlers::resolve_system_error),
        )
        .route(
            "/admin/system-errors/simulate",
            axum::routing::post(admin_handlers::simulate_system_error),
        )
        .route(
            "/admin/consultations/:session_id/timeline",
            get(admin_handlers::get_consultation_timeline),
        )
        .route(
            "/admin/consultations/:session_id/recovery-resolution",
            axum::routing::post(admin_handlers::resolve_consultation_recovery),
        )
        .route(
            "/admin/consultations/live-reservations/release",
            axum::routing::post(admin_handlers::release_live_reservation),
        )
        // Admin Campaigns (Milestone 6B — draft/review/approval only, no dispatch)
        .route(
            "/admin/campaigns",
            get(campaign_handlers::list).post(campaign_handlers::create),
        )
        .route(
            "/admin/campaigns/audience-preview",
            get(campaign_handlers::audience_preview),
        )
        .route(
            "/admin/campaigns/:id",
            get(campaign_handlers::detail).patch(campaign_handlers::update),
        )
        .route(
            "/admin/campaigns/:id/submit",
            axum::routing::post(campaign_handlers::submit),
        )
        .route(
            "/admin/campaigns/:id/approve",
            axum::routing::post(campaign_handlers::approve),
        )
        .route(
            "/admin/campaigns/:id/cancel",
            axum::routing::post(campaign_handlers::cancel),
        )
        .route(
            "/admin/campaigns/:id/schedule",
            axum::routing::post(campaign_handlers::schedule),
        )
        .route(
            "/admin/campaigns/:id/pause",
            axum::routing::post(campaign_handlers::pause),
        )
        .route(
            "/admin/campaigns/:id/resume",
            axum::routing::post(campaign_handlers::resume),
        )
        .route(
            "/admin/campaigns/:id/stats",
            get(campaign_handlers::stats),
        )
}

#[cfg(test)]
mod health_check_tests {
    use super::*;

    /// What the incident log does with the answer of a check that missed.
    fn miss(since: &Mutex<Option<Instant>>, now: Instant) -> IncidentDisposition {
        let answer = no_answer(since, now, "Redis", serde_json::json!({}));
        assert_eq!(answer.status(), StatusCode::SERVICE_UNAVAILABLE);
        let info = answer.extensions().get::<ErrorResponseInfo>().unwrap();
        let said = "Redis did not answer the health check in time.";
        assert_eq!(info.message, said);
        info.disposition
    }

    #[test]
    fn only_a_second_check_without_an_answer_is_an_incident() {
        let (since, start) = (Mutex::new(None), Instant::now());
        let minute = Duration::from_secs(60);
        assert_eq!(miss(&since, start), IncidentDisposition::Expected);
        let together = start + Duration::from_millis(300);
        assert_eq!(miss(&since, together), IncidentDisposition::Expected);
        for check in 1..4 {
            let later = start + minute * check;
            assert_eq!(miss(&since, later), IncidentDisposition::Failure);
        }
        // A good check in between: the next miss is a first one again.
        *since.lock().unwrap() = None;
        let much_later = start + minute * 10;
        assert_eq!(miss(&since, much_later), IncidentDisposition::Expected);
    }
}
