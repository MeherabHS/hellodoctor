// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

use axum::{
    http::StatusCode,
    response::{IntoResponse, Response},
    Json,
};
use serde::{Deserialize, Serialize};
use std::cell::RefCell;
use std::panic::Location;

thread_local! {
    /// The source location ("file:line") of the most recent `AppError`
    /// construction on this thread, captured via `#[track_caller]` at the
    /// `AppError::internal`/`AppError::service_unavailable` constructors and
    /// the manual `From<sqlx::Error>` impl below. Read-and-cleared by
    /// `into_response` immediately afterward.
    ///
    /// Safe despite being thread-local rather than task-local: Tokio only
    /// switches which task a worker thread is polling at an `.await` point,
    /// and there is no `.await` between an `AppError` being constructed
    /// (inside a handler/service function, synchronously) and the same
    /// task's `Result::Err` being converted via `into_response` — the
    /// conversion happens in the same synchronous continuation of polling
    /// that already-resolved future, so no other task can interleave and
    /// read a stale value.
    static LAST_ERROR_LOCATION: RefCell<Option<String>> = const { RefCell::new(None) };
}

/// Severity recorded for a 503 refused because a needed dependency is down
/// (`ServiceUnavailable`, `RateLimitServiceUnavailable`). The same as the
/// incident middleware gives any other 5xx.
pub(crate) const SERVICE_UNAVAILABLE_SEVERITY: crate::domain::models::ErrorSeverity =
    crate::domain::models::ErrorSeverity::Error;

fn take_last_error_location() -> Option<String> {
    LAST_ERROR_LOCATION.with(|cell| cell.borrow_mut().take())
}

fn record_error_location(loc: &Location<'_>) {
    LAST_ERROR_LOCATION.with(|cell| {
        *cell.borrow_mut() = Some(format!("{}:{}", loc.file(), loc.line()));
    });
}

/// A refused use of a limit, and how long until it may work again.
#[derive(Debug)]
pub struct Limited {
    pub message: String,
    /// Seconds, sent as `Retry-After`.
    pub wait: u64,
}

impl std::fmt::Display for Limited {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str(&self.message)
    }
}

/// For limits that do not know the time left: a minute.
impl<T: Into<String>> From<T> for Limited {
    fn from(message: T) -> Self {
        Self {
            message: message.into(),
            wait: 60,
        }
    }
}

#[derive(Debug, thiserror::Error)]
pub enum AppError {
    #[error("Validation failed: {0}")]
    Validation(String),

    /// Same top-level shape/status as `Validation` (`422` /
    /// `"VALIDATION_FAILED"`), but additionally carries a stable, machine-
    /// readable `(field, code)` pair in `details` so a client can map a
    /// specific error without string-matching the human-readable `message`.
    /// Purely additive — existing `Validation(String)` call sites are
    /// untouched and keep returning `details: None`.
    #[error("Validation failed on field {field}: {message}")]
    FieldValidation {
        field: &'static str,
        code: &'static str,
        message: String,
    },

    #[error("Resource not found: {0}")]
    NotFound(String),

    #[error("Conflict: {0}")]
    Conflict(String),

    #[error("Unauthorized: {0}")]
    Unauthorized(String),

    #[error("Forbidden: {0}")]
    Forbidden(String),

    /// A sensitive Admin action needs a fresh password check
    /// (`services::admin_step_up`). 403 with code `REAUTH_REQUIRED`, so Admin
    /// Web can ask for the password and retry; the session stays valid.
    #[error("Re-authentication required")]
    ReauthRequired,

    #[error("Rate limit exceeded: {0}")]
    RateLimitExceeded(Limited),

    /// The failed-attempt jail is holding this account. The lock itself was
    /// the security signal (`ip_jail` reports it). 429 with its own code, so
    /// clients count the time down and never take it for the limit on emailed
    /// codes. It was a 403, which the apps showed as "You do not have
    /// permission" (2027-01-01).
    #[error("Account locked: {0}")]
    AccountLocked(Limited),

    #[error("Rate-limit service unavailable: {0}")]
    RateLimitServiceUnavailable(String),

    #[error("Payload too large: {0}")]
    PayloadTooLarge(String),

    #[error("Unprocessable entity: {0}")]
    UnprocessableEntity(String),

    /// Consultation room join denied by the authoritative join-window policy
    /// (`domain::join_window`). `reason` is a stable machine-readable code
    /// returned as the error `code`, so Doctor Web and the Patient app can
    /// tell "too early" from "expired" from "invalid state" without
    /// string-matching the message.
    #[error("Consultation join denied ({reason}): {message}")]
    JoinDenied {
        reason: &'static str,
        message: String,
    },

    #[error("Capacity limit reached: {0}")]
    CapacityLimitReached(String),

    #[error("Internal error: {0}")]
    Internal(String),

    /// A dependency the request *needs* to proceed safely (e.g. the abuse-
    /// control store backing login rate limiting) is unreachable, and the
    /// caller deliberately fails closed rather than silently disabling the
    /// control. Distinguished from `Internal` so an operator (and monitoring)
    /// can tell "a dependency is down, by design we refuse to proceed" apart
    /// from "the server has a genuine unhandled bug" — see B-05 in
    /// docs/archive/audit/DOCTOR_SECURITY_BUG_AUDIT.md.
    #[error("Service unavailable: {0}")]
    ServiceUnavailable(String),

    /// An expected refusal named by the call site that decides it (wrong
    /// password, wrong one-time code, expired access token, ...). The
    /// response is exactly what the matching generic variant gives: the same
    /// status, `code` and `message` (see [`Refusal::status`]), so clients see
    /// no difference. Only the incident pipeline does: these are normal
    /// outcomes, kept off the Admin incident log and counted in privacy-safe
    /// metrics instead.
    #[error("Refused ({reason:?}): {message}")]
    Refused { reason: Refusal, message: String },

    /// Deliberately not `#[from] sqlx::Error` — a manual `From` impl below is
    /// used instead so `#[track_caller]` can record exactly which call site's
    /// `?` triggered the conversion (see `LAST_ERROR_LOCATION` above), giving
    /// the admin panel's system-errors view a genuine source-code reference
    /// instead of a permanently-null `stack_trace` column.
    #[error("Database error: {0}")]
    Database(#[source] sqlx::Error),
}

/// How the incident pipeline treats a failed request. Internal only: never
/// serialized, never changes a response. Decided once from the error's type
/// (`AppError::incident_disposition`), or by the component that built a
/// response without an `AppError` (admission control, the panic handler,
/// client-incident ingestion), and carried to
/// `api::middleware::incident_reporting` on [`ErrorResponseInfo`].
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum IncidentDisposition {
    /// A normal answer to a user or a policy (wrong password, validation,
    /// a booking conflict, routine rate limiting). Not an incident: counted
    /// in metrics and logged at INFO only.
    Expected,
    /// A refusal that can indicate probing or misuse (a forged token, a
    /// forbidden action). Recorded at WARNING for visibility. Admin alerts
    /// come from the abuse counters (`ip_jail`), not from each request.
    Security,
    /// A protection working under load (load shedding, a capacity ceiling).
    /// Recorded at WARNING.
    Degradation,
    /// Something actually failed (a 5xx, a dependency down). Recorded at
    /// ERROR or CRITICAL, which alerts every Admin.
    Failure,
    /// Not classified by its producer. Kept visible, never suppressed.
    Unclassified,
}

impl IncidentDisposition {
    pub fn label(self) -> &'static str {
        match self {
            IncidentDisposition::Expected => "expected",
            IncidentDisposition::Security => "security",
            IncidentDisposition::Degradation => "degradation",
            IncidentDisposition::Failure => "failure",
            IncidentDisposition::Unclassified => "unclassified",
        }
    }
}

/// Why an [`AppError::Refused`] was refused. Each reason fixes the status and
/// public code, which match the generic variant the call site used before
/// (`Unauthorized`, `Forbidden` or `NotFound`), so no client contract
/// changes. Add a reason only for an outcome that is genuinely normal; a
/// refusal that can mean an attack stays a generic variant and is recorded.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Refusal {
    /// Wrong email/password, or an unknown account given the same answer.
    /// Still counted by `ip_jail` (see `auth_abuse::credential_failure`).
    InvalidCredentials,
    /// A wrong, expired or used-up one-time code or verification session.
    InvalidVerificationCode,
    /// A genuine access token past its lifetime: every client refreshes and
    /// retries. Forged, tampered or malformed tokens are not this.
    AccessTokenExpired,
    /// A refresh token past its lifetime: the user signs in again. Reuse of a
    /// rotated refresh token is not this (it stays a security alert).
    RefreshTokenExpired,
    /// Signed in, but the role's profile does not exist yet.
    ProfileIncomplete,
    /// A Doctor whose professional verification is still pending.
    VerificationPending,
    /// The Admin step-up password was wrong. Audited as
    /// `ADMIN_REAUTH_FAILED` and limited by `admin_step_up`.
    StepUpPasswordIncorrect,
    /// The account has no profile picture: clients ask for it before
    /// knowing, and fall back to initials. Not a broken link or a probe.
    NoProfilePicture,
    /// No access token at all: every signed-out app and web scanner sends
    /// these (product owner, 2026-12-23). A forged, tampered or malformed
    /// token is not this; it stays security-visible.
    NotSignedIn,
    /// A genuine sign-in that has ended: signed out here or on another phone,
    /// after a new password, or because the account was switched off. The app
    /// asks the person to sign in again.
    SessionEnded,
    /// A refresh token the server has no record of: an app left over from a
    /// removed account or an earlier database. Many from one network are not
    /// this (see `auth_abuse::unknown_sign_in`).
    SessionUnknown,
}

impl Refusal {
    pub fn status(self) -> StatusCode {
        match self {
            Refusal::InvalidCredentials
            | Refusal::InvalidVerificationCode
            | Refusal::AccessTokenExpired
            | Refusal::RefreshTokenExpired
            | Refusal::NotSignedIn
            | Refusal::SessionEnded
            | Refusal::SessionUnknown => StatusCode::UNAUTHORIZED,
            Refusal::VerificationPending | Refusal::StepUpPasswordIncorrect => {
                StatusCode::FORBIDDEN
            }
            Refusal::ProfileIncomplete | Refusal::NoProfilePicture => StatusCode::NOT_FOUND,
        }
    }

    /// The public error code, identical to the generic variant's.
    pub fn code(self) -> &'static str {
        match self.status() {
            StatusCode::UNAUTHORIZED => "UNAUTHORIZED",
            StatusCode::FORBIDDEN => "FORBIDDEN",
            _ => "RESOURCE_NOT_FOUND",
        }
    }

    /// Bounded metric label; never contains user data.
    pub fn label(self) -> &'static str {
        match self {
            Refusal::InvalidCredentials => "invalid_credentials",
            Refusal::InvalidVerificationCode => "invalid_verification_code",
            Refusal::AccessTokenExpired => "access_token_expired",
            Refusal::RefreshTokenExpired => "refresh_token_expired",
            Refusal::ProfileIncomplete => "profile_incomplete",
            Refusal::VerificationPending => "verification_pending",
            Refusal::StepUpPasswordIncorrect => "step_up_password_incorrect",
            Refusal::NoProfilePicture => "no_profile_picture",
            Refusal::NotSignedIn => "not_signed_in",
            Refusal::SessionEnded => "session_ended",
            Refusal::SessionUnknown => "session_unknown",
        }
    }
}

/// Maps the PostgreSQL exclusion violations that enforce appointment interval
/// exclusivity (migration 20261111000001) to an intentional 409. The messages
/// are fixed strings: they never echo the conflicting appointment, the other
/// party or the offending interval.
fn schedule_conflict(e: &sqlx::Error) -> Option<AppError> {
    let db = e.as_database_error()?;
    if db.code().as_deref() != Some("23P01") {
        return None;
    }
    match db.constraint() {
        Some("appt_patient_no_overlap") => Some(AppError::Conflict(
            "This time overlaps another appointment for the same patient.".into(),
        )),
        Some("appt_doctor_no_overlap") => Some(AppError::Conflict(
            "The selected time is no longer available.".into(),
        )),
        // Two overlapping slots created at once: the second was a 500 (bug
        // audit backend 11).
        Some("peer_slot_no_overlap") => Some(AppError::Conflict(
            "This time overlaps one of your existing slots.".into(),
        )),
        Some("no_overlapping_slots") => Some(AppError::Conflict(
            "This time overlaps another slot of this doctor.".into(),
        )),
        _ => None,
    }
}

/// Two sign-ups with the same email, phone or licence number at the same
/// moment: both passed the check, and the unique index refused the second.
fn account_conflict(e: &sqlx::Error) -> Option<AppError> {
    let db = e.as_database_error()?;
    if db.code().as_deref() != Some("23505") {
        return None;
    }
    match db.constraint()? {
        "users_email_key"
        | "users_email_lower_key"
        | "users_phone_number_key"
        | "doctor_profiles_license_number_key" => Some(AppError::Conflict(
            "These registration details are already in use.".into(),
        )),
        _ => None,
    }
}

fn has_code(e: &sqlx::Error, codes: &[&str]) -> bool {
    e.as_database_error()
        .and_then(|db| db.code())
        .is_some_and(|code| codes.contains(&&*code))
}

/// PostgreSQL gave up on a lock: it broke a deadlock (40P01) or the wait
/// passed `lock_timeout` (55P03, see `repository::with_lock_timeout`). That
/// transaction was rolled back whole, so the request can be sent again.
fn is_lock_conflict(e: &sqlx::Error) -> bool {
    has_code(e, &["40P01", "55P03"])
}

/// PostgreSQL ended a statement at `statement_timeout`
/// (`repository::with_request_limits`). Also rolled back whole; reported, as a
/// query this slow needs a look.
fn is_too_slow(e: &sqlx::Error) -> bool {
    has_code(e, &["57014"])
}

impl From<sqlx::Error> for AppError {
    #[track_caller]
    fn from(e: sqlx::Error) -> Self {
        if let Some(conflict) = schedule_conflict(&e).or_else(|| account_conflict(&e)) {
            return conflict;
        }
        // PostgreSQL text cannot hold a null character. It can only come from
        // the request, so it is refused like any other bad input.
        if let sqlx::Error::Database(db) = &e {
            if matches!(db.code().as_deref(), Some("22021" | "22P05")) {
                return AppError::Validation(
                    "The text contains characters that are not allowed.".into(),
                );
            }
        }
        record_error_location(Location::caller());
        AppError::Database(e)
    }
}

const DATABASE_BUSY: &str = "Database operation is temporarily unavailable.";

impl AppError {
    /// Whether the database may have kept the work although this error came
    /// back: the connection broke, so the answer to a COMMIT can be lost
    /// after the COMMIT itself succeeded. A refusal from PostgreSQL is a
    /// certain "no", except when it was closing the connection (class 57) or
    /// reports a broken one (class 08).
    pub fn outcome_unknown(&self) -> bool {
        match self {
            AppError::Database(sqlx::Error::Database(db)) => db
                .code()
                .is_some_and(|code| code.starts_with("08") || code.starts_with("57")),
            AppError::Database(e) => matches!(
                e,
                sqlx::Error::Io(_)
                    | sqlx::Error::Tls(_)
                    | sqlx::Error::Protocol(_)
                    | sqlx::Error::WorkerCrashed
            ),
            _ => false,
        }
    }

    /// `true` when PostgreSQL ended the statement because it took too long.
    pub fn is_too_slow(&self) -> bool {
        matches!(self, AppError::Database(e) if is_too_slow(e))
    }

    /// Preferred way to construct `AppError::Internal` — captures the exact
    /// call site via `#[track_caller]` so the resulting `system_error_logs`
    /// row carries a real "file:line" `stack_trace` instead of `None`. Call
    /// sites should use this (or `.map_err(AppError::internal)`) instead of
    /// constructing the bare `AppError::Internal(...)` variant directly.
    ///
    /// Takes a concrete `String` rather than `impl Into<String>` deliberately:
    /// an `impl Trait` parameter here makes every existing `"literal".into()`
    /// call site across the codebase ambiguous (`.into()`'s target type can no
    /// longer be inferred once the parameter is generic over the `Into` bound
    /// rather than concretely `String` — confirmed by a real `cargo check`
    /// failure during this change, not a hypothetical), so callers keep their
    /// existing `.into()`/`format!()` call shape unchanged.
    #[track_caller]
    pub fn internal(msg: String) -> Self {
        record_error_location(Location::caller());
        AppError::Internal(msg)
    }

    /// Same as `internal`, for `AppError::ServiceUnavailable`.
    #[track_caller]
    pub fn service_unavailable(msg: String) -> Self {
        record_error_location(Location::caller());
        AppError::ServiceUnavailable(msg)
    }

    /// No database connection came free within the short limit of
    /// `AppState::begin_authed_as`.
    #[track_caller]
    pub fn database_busy() -> Self {
        Self::service_unavailable(DATABASE_BUSY.into())
    }

    /// `true` only for [`AppError::database_busy`].
    pub fn is_database_busy(&self) -> bool {
        matches!(self, AppError::ServiceUnavailable(msg) if msg == DATABASE_BUSY)
    }

    #[track_caller]
    pub fn rate_limit_service_unavailable(msg: String) -> Self {
        record_error_location(Location::caller());
        AppError::RateLimitServiceUnavailable(msg)
    }

    /// An expected refusal; see [`AppError::Refused`].
    pub fn refused(reason: Refusal, message: &str) -> Self {
        AppError::Refused {
            reason,
            message: message.to_string(),
        }
    }

    /// True for every 401 answer, generic or [`Refusal`]-typed.
    pub fn is_unauthorized(&self) -> bool {
        match self {
            AppError::Unauthorized(_) => true,
            AppError::Refused { reason, .. } => reason.status() == StatusCode::UNAUTHORIZED,
            _ => false,
        }
    }

    /// PostgreSQL rolled this transaction back to break a deadlock. Running
    /// the same transaction again is safe.
    pub fn is_deadlock(&self) -> bool {
        matches!(self, AppError::Database(e) if has_code(e, &["40P01"]))
    }

    /// The incident policy for this error, decided from its type alone (see
    /// [`IncidentDisposition`]). Generic `Unauthorized`/`Forbidden` stay
    /// security-visible and `NotFound` stays unclassified, because the same
    /// codes also answer forged tokens, cross-account access and broken
    /// links; only call sites that name a [`Refusal`] are suppressed.
    pub fn incident_disposition(&self) -> IncidentDisposition {
        match self {
            AppError::Validation(_)
            | AppError::FieldValidation { .. }
            | AppError::UnprocessableEntity(_)
            | AppError::Conflict(_)
            | AppError::ReauthRequired
            | AppError::RateLimitExceeded(_)
            | AppError::AccountLocked(_)
            | AppError::PayloadTooLarge(_)
            | AppError::JoinDenied { .. }
            | AppError::Refused { .. } => IncidentDisposition::Expected,
            AppError::Unauthorized(_) | AppError::Forbidden(_) => IncidentDisposition::Security,
            AppError::NotFound(_) => IncidentDisposition::Unclassified,
            AppError::CapacityLimitReached(_) => IncidentDisposition::Degradation,
            AppError::Database(e) if is_lock_conflict(e) => IncidentDisposition::Degradation,
            AppError::Internal(_)
            | AppError::Database(_)
            | AppError::ServiceUnavailable(_)
            | AppError::RateLimitServiceUnavailable(_) => IncidentDisposition::Failure,
        }
    }

    fn refusal_label(&self) -> Option<&'static str> {
        match self {
            AppError::Refused { reason, .. } => Some(reason.label()),
            AppError::AccountLocked(_) => Some("attempts_locked"),
            _ => None,
        }
    }
}

#[derive(Debug, Serialize, Deserialize)]
pub struct ErrorDetail {
    #[serde(skip_serializing_if = "Option::is_none")]
    pub field: Option<String>,
    pub issue: String,
}

#[derive(Debug, Serialize, Deserialize)]
pub struct ErrorBody {
    pub code: String,
    pub message: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub details: Option<Vec<ErrorDetail>>,
}

/// Attached to every error response so the incident-reporting middleware
/// (`api::middleware::incident_reporting`) can record it on the Admin
/// incident log with its stable code and message. `already_reported` marks
/// responses whose failure this module (or the panic handler) has already
/// reported in full, so they are not recorded twice.
#[derive(Debug, Clone)]
pub struct ErrorResponseInfo {
    pub code: &'static str,
    pub message: String,
    pub already_reported: bool,
    /// The producer's classification; see [`IncidentDisposition`].
    pub disposition: IncidentDisposition,
    /// The [`Refusal`] label of a typed refusal (metrics only).
    pub reason: Option<&'static str>,
}

impl ErrorResponseInfo {
    pub fn new(
        code: &'static str,
        message: impl Into<String>,
        disposition: IncidentDisposition,
    ) -> Self {
        Self {
            code,
            message: message.into(),
            already_reported: false,
            disposition,
            reason: None,
        }
    }

    /// Marks a response whose failure its producer already reported in full.
    pub fn reported(mut self) -> Self {
        self.already_reported = true;
        self
    }
}

#[derive(Debug, Serialize, Deserialize)]
pub struct ErrorResponse {
    pub success: bool,
    pub error: ErrorBody,
    pub meta: ResponseMeta,
}

#[derive(Debug, Serialize, Deserialize)]
pub struct ResponseMeta {
    pub timestamp: chrono::DateTime<chrono::Utc>,
    pub request_id: String,
}

impl IntoResponse for AppError {
    fn into_response(self) -> Response {
        let request_id = crate::api::middleware::request_context::request_id();
        let mut details: Option<Vec<ErrorDetail>> = None;
        let (status, code, message) = match &self {
            AppError::Validation(msg) => (
                StatusCode::UNPROCESSABLE_ENTITY,
                "VALIDATION_FAILED",
                msg.clone(),
            ),
            AppError::FieldValidation {
                field,
                code,
                message,
            } => {
                details = Some(vec![ErrorDetail {
                    field: Some(field.to_string()),
                    issue: code.to_string(),
                }]);
                (
                    StatusCode::UNPROCESSABLE_ENTITY,
                    "VALIDATION_FAILED",
                    message.clone(),
                )
            }
            AppError::NotFound(msg) => (StatusCode::NOT_FOUND, "RESOURCE_NOT_FOUND", msg.clone()),
            AppError::Conflict(msg) => (StatusCode::CONFLICT, "RESOURCE_CONFLICT", msg.clone()),
            AppError::Unauthorized(msg) => (StatusCode::UNAUTHORIZED, "UNAUTHORIZED", msg.clone()),
            AppError::Forbidden(msg) => (StatusCode::FORBIDDEN, "FORBIDDEN", msg.clone()),
            AppError::ReauthRequired => (
                StatusCode::FORBIDDEN,
                "REAUTH_REQUIRED",
                "Confirm your password to continue.".into(),
            ),
            AppError::RateLimitExceeded(limited) => (
                StatusCode::TOO_MANY_REQUESTS,
                "RATE_LIMIT_EXCEEDED",
                limited.message.clone(),
            ),
            AppError::AccountLocked(limited) => (
                StatusCode::TOO_MANY_REQUESTS,
                "ACCOUNT_LOCKED",
                limited.message.clone(),
            ),
            AppError::PayloadTooLarge(msg) => (
                StatusCode::PAYLOAD_TOO_LARGE,
                "PAYLOAD_TOO_LARGE",
                msg.clone(),
            ),
            AppError::UnprocessableEntity(msg) => (
                StatusCode::UNPROCESSABLE_ENTITY,
                "UNPROCESSABLE_ENTITY",
                msg.clone(),
            ),
            AppError::JoinDenied { reason, message } => {
                // Too early / window closed are authorization-in-time (403);
                // wrong state / needs-review are conflicts (409).
                let status = match *reason {
                    "NOT_YET_OPEN" | "WINDOW_CLOSED" | "NOT_VIDEO" => StatusCode::FORBIDDEN,
                    _ => StatusCode::CONFLICT,
                };
                (status, *reason, message.clone())
            }
            AppError::Refused { reason, message } => {
                (reason.status(), reason.code(), message.clone())
            }
            AppError::CapacityLimitReached(msg) => (
                StatusCode::SERVICE_UNAVAILABLE,
                "CAPACITY_LIMIT_REACHED",
                msg.clone(),
            ),
            AppError::ServiceUnavailable(msg) | AppError::RateLimitServiceUnavailable(msg) => {
                let code = if matches!(&self, AppError::RateLimitServiceUnavailable(_)) {
                    "RATE_LIMIT_SERVICE_UNAVAILABLE"
                } else {
                    "SERVICE_UNAVAILABLE"
                };
                // ERROR, matching the incident middleware's classification of
                // the same 503: the request was refused because a dependency
                // it needs is down. For the rate-limit and abuse-control store
                // that dependency is the abuse boundary itself, which fails
                // closed, so sign-ins are refused until it is back. This used
                // to be recorded as WARNING here, which alerted nobody.
                tracing::warn!("Service unavailable: {}", crate::system_error::redact(msg));
                let rate_limit_store = matches!(&self, AppError::RateLimitServiceUnavailable(_));
                let mut event = crate::system_error::ErrorEvent::new(
                    SERVICE_UNAVAILABLE_SEVERITY,
                    if rate_limit_store {
                        "REDIS"
                    } else {
                        "DEPENDENCY"
                    },
                    if rate_limit_store {
                        "AppError::RateLimitServiceUnavailable"
                    } else {
                        "AppError::ServiceUnavailable"
                    },
                    code,
                    msg.clone(),
                    request_id.clone(),
                )
                .with_http_status(503);
                if let Some(loc) = take_last_error_location() {
                    event = event.with_stack_trace(loc);
                }
                crate::system_error::report(event);
                (
                    StatusCode::SERVICE_UNAVAILABLE,
                    code,
                    "This action depends on a service that is temporarily unavailable. Please retry shortly.".into(),
                )
            }
            AppError::Internal(msg) => {
                // Redacted before it ever reaches the plain log stream, not
                // just before persistence — the Pass 2 fix for a real gap
                // (docs/CHECKPOINT.md §10): `system_error::report` below
                // already redacted before writing to `system_error_logs`,
                // but this `tracing::error!` line logged the raw message
                // regardless, so a secret embedded in `msg` (e.g. a Postgres
                // constraint-violation DETAIL line quoting the offending
                // value) still reached plain stdout/log aggregation.
                tracing::error!("Internal error: {}", crate::system_error::redact(msg));
                let mut event = crate::system_error::ErrorEvent::new(
                    crate::domain::models::ErrorSeverity::Error,
                    "INTERNAL",
                    "AppError::Internal",
                    "INTERNAL_ERROR",
                    msg.clone(),
                    request_id.clone(),
                )
                .with_http_status(500);
                if let Some(loc) = take_last_error_location() {
                    event = event.with_stack_trace(loc);
                }
                crate::system_error::report(event);
                (
                    StatusCode::INTERNAL_SERVER_ERROR,
                    "INTERNAL_SERVER_ERROR",
                    "An unexpected error occurred.".into(),
                )
            }
            // Busy, not broken: the client may simply try again.
            AppError::Database(e) if is_lock_conflict(e) => {
                let location = take_last_error_location().unwrap_or_default();
                tracing::warn!(
                    %location,
                    "Database lock conflict: {}",
                    crate::system_error::redact(&e.to_string())
                );
                (
                    StatusCode::SERVICE_UNAVAILABLE,
                    "SERVICE_UNAVAILABLE",
                    "The service is busy. Please try again.".into(),
                )
            }
            AppError::Database(e) => {
                tracing::error!(
                    "Database error: {}",
                    crate::system_error::redact(&e.to_string())
                );
                let (incident, answer) = if is_too_slow(e) {
                    (
                        "DB_QUERY_TOO_SLOW",
                        (
                            StatusCode::SERVICE_UNAVAILABLE,
                            "SERVICE_UNAVAILABLE",
                            "The service is busy. Please try again.".to_string(),
                        ),
                    )
                } else {
                    (
                        "DB_QUERY_FAILED",
                        (
                            StatusCode::INTERNAL_SERVER_ERROR,
                            "INTERNAL_SERVER_ERROR",
                            "An unexpected error occurred.".to_string(),
                        ),
                    )
                };
                let mut event = crate::system_error::ErrorEvent::new(
                    crate::domain::models::ErrorSeverity::Error,
                    "DATABASE",
                    "AppError::Database",
                    incident,
                    e.to_string(),
                    request_id.clone(),
                )
                .with_http_status(answer.0.as_u16());
                if let Some(loc) = take_last_error_location() {
                    event = event.with_stack_trace(loc);
                }
                crate::system_error::report(event);
                answer
            }
        };

        let body = ErrorResponse {
            success: false,
            error: ErrorBody {
                code: code.to_string(),
                message,
                details,
            },
            meta: ResponseMeta {
                timestamp: chrono::Utc::now(),
                request_id,
            },
        };

        let already_reported = match &self {
            AppError::Database(e) => !is_lock_conflict(e),
            AppError::Internal(_)
            | AppError::ServiceUnavailable(_)
            | AppError::RateLimitServiceUnavailable(_) => true,
            _ => false,
        };
        let info = ErrorResponseInfo {
            code,
            message: body.error.message.clone(),
            already_reported,
            disposition: self.incident_disposition(),
            reason: self.refusal_label(),
        };
        let mut response = (status, Json(body)).into_response();
        response.extensions_mut().insert(info);
        if status == StatusCode::TOO_MANY_REQUESTS || status == StatusCode::SERVICE_UNAVAILABLE {
            let wait = match &self {
                AppError::RateLimitExceeded(limited) | AppError::AccountLocked(limited) => {
                    limited.wait
                }
                _ => 1,
            };
            response
                .headers_mut()
                .insert(axum::http::header::RETRY_AFTER, wait.into());
        }
        response
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Proves the `#[track_caller]` location-capture mechanism actually
    /// records the real call site of `AppError::internal`, not some fixed
    /// location inside `error.rs` itself — this is the "code snippet" field
    /// the admin panel's dedicated system-errors section displays.
    #[test]
    fn internal_constructor_captures_its_own_call_site() {
        let before_line = line!() + 1;
        let _ = AppError::internal("test error for location capture".to_string());
        let loc = take_last_error_location().expect("location should have been captured");
        assert!(
            loc.ends_with(&format!("error.rs:{before_line}")),
            "expected location to point at this test's own call site, got {loc:?}"
        );
    }

    #[test]
    fn service_unavailable_constructor_captures_its_own_call_site() {
        let before_line = line!() + 1;
        let _ = AppError::service_unavailable("dependency down".to_string());
        let loc = take_last_error_location().expect("location should have been captured");
        assert!(
            loc.ends_with(&format!("error.rs:{before_line}")),
            "expected location to point at this test's own call site, got {loc:?}"
        );
    }

    /// `?`-propagated `sqlx::Error` should capture the location of the `?`
    /// use site, via the manual `From<sqlx::Error>` impl above — not via a
    /// `#[from]` attribute, which cannot be made `#[track_caller]`.
    #[test]
    fn database_from_impl_captures_the_question_mark_call_site() {
        fn fails(expected_line: &mut u32) -> Result<(), AppError> {
            *expected_line = line!() + 1;
            Err(sqlx::Error::RowNotFound)?;
            unreachable!()
        }
        let mut expected_line = 0;
        let _ = fails(&mut expected_line);
        let loc = take_last_error_location().expect("location should have been captured");
        assert!(
            loc.ends_with(&format!("error.rs:{expected_line}")),
            "expected location to point at the `?` call site, got {loc:?}"
        );
    }

    async fn parts(error: AppError) -> (StatusCode, serde_json::Value, ErrorResponseInfo) {
        let response = error.into_response();
        let status = response.status();
        let info = response
            .extensions()
            .get::<ErrorResponseInfo>()
            .cloned()
            .expect("every error response carries incident info");
        let body = axum::body::to_bytes(response.into_body(), 8192)
            .await
            .unwrap();
        (status, serde_json::from_slice(&body).unwrap(), info)
    }

    /// A typed refusal answers exactly what the generic variant it replaced
    /// answered (status, code, message, no details): the client contract does
    /// not change, only the incident classification does.
    #[tokio::test]
    async fn typed_refusals_keep_the_public_contract_of_the_generic_variant() {
        let expired = crate::crypto::EXPIRED_ACCESS_TOKEN;
        let m = "Fixed message.";
        let cases = [
            (
                Refusal::InvalidCredentials,
                AppError::Unauthorized(m.into()),
            ),
            (
                Refusal::InvalidVerificationCode,
                AppError::Unauthorized(m.into()),
            ),
            (
                Refusal::RefreshTokenExpired,
                AppError::Unauthorized(m.into()),
            ),
            (Refusal::VerificationPending, AppError::Forbidden(m.into())),
            (
                Refusal::StepUpPasswordIncorrect,
                AppError::Forbidden(m.into()),
            ),
            (Refusal::ProfileIncomplete, AppError::NotFound(m.into())),
            (Refusal::SessionEnded, AppError::Unauthorized(m.into())),
            (Refusal::SessionUnknown, AppError::Unauthorized(m.into())),
        ];
        for (reason, generic) in cases {
            let (typed_status, typed_body, typed_info) = parts(AppError::refused(reason, m)).await;
            let (generic_status, generic_body, generic_info) = parts(generic).await;
            assert_eq!(typed_status, generic_status, "{reason:?}");
            assert_eq!(typed_body["error"], generic_body["error"], "{reason:?}");
            assert_eq!(typed_body["success"], false);
            assert_eq!(typed_info.code, generic_info.code);
            assert_eq!(typed_info.disposition, IncidentDisposition::Expected);
            assert_eq!(typed_info.reason, Some(reason.label()));
            assert_ne!(generic_info.disposition, IncidentDisposition::Expected);
        }
        let (status, body, _) =
            parts(AppError::refused(Refusal::AccessTokenExpired, expired)).await;
        assert_eq!(status, StatusCode::UNAUTHORIZED);
        assert_eq!(body["error"]["code"], "UNAUTHORIZED");
        assert_eq!(body["error"]["message"], expired);
    }

    /// Generic 401/403/404 are never suppressed by type: they also answer
    /// forged tokens, forbidden actions and cross-account access.
    #[test]
    fn generic_refusals_stay_visible_and_failures_stay_actionable() {
        use IncidentDisposition::*;
        let d = |e: AppError| e.incident_disposition();
        let m = || "x".to_string();
        let join = AppError::JoinDenied {
            reason: "NOT_YET_OPEN",
            message: m(),
        };
        assert_eq!(d(AppError::Unauthorized(m())), Security);
        assert_eq!(d(AppError::Forbidden(m())), Security);
        assert_eq!(d(AppError::NotFound(m())), Unclassified);
        assert_eq!(d(AppError::Validation(m())), Expected);
        assert_eq!(d(AppError::Conflict(m())), Expected);
        assert_eq!(d(AppError::ReauthRequired), Expected);
        assert_eq!(d(AppError::RateLimitExceeded(m().into())), Expected);
        assert_eq!(d(join), Expected);
        assert_eq!(d(AppError::CapacityLimitReached(m())), Degradation);
        assert_eq!(d(AppError::Internal(m())), Failure);
        assert_eq!(d(AppError::RateLimitServiceUnavailable(m())), Failure);
        assert_eq!(d(AppError::ServiceUnavailable(m())), Failure);
    }

    /// The abuse-control store failing is recorded at an actionable severity,
    /// consistent with the incident middleware (it was WARNING here, ERROR
    /// there), and the response is still reported only once.
    #[tokio::test]
    async fn rate_limit_store_outage_is_actionable_and_reported_once() {
        assert_eq!(SERVICE_UNAVAILABLE_SEVERITY.as_str(), "ERROR");
        let outage = AppError::rate_limit_service_unavailable("store down".into());
        let (status, body, info) = parts(outage).await;
        assert_eq!(status, StatusCode::SERVICE_UNAVAILABLE);
        assert_eq!(body["error"]["code"], "RATE_LIMIT_SERVICE_UNAVAILABLE");
        assert!(info.already_reported);
        assert_eq!(info.disposition, IncidentDisposition::Failure);
    }

    /// The apps count this down. It was always 60, also when the limit had
    /// another 14 minutes to go (2027-01-01).
    #[tokio::test]
    async fn a_refused_use_says_how_long_to_wait() {
        let asked = |error: AppError| error.into_response().headers()["retry-after"].clone();
        let limited = Limited {
            message: "x".into(),
            wait: 669,
        };
        assert_eq!(asked(AppError::RateLimitExceeded(limited)), "669");
        assert_eq!(asked(AppError::RateLimitExceeded("x".into())), "60");
        let outage = AppError::rate_limit_service_unavailable("store down".into());
        assert_eq!(asked(outage), "1");
    }

    /// A locked account is told how long, under its own code, and stays off
    /// the incident log.
    #[tokio::test]
    async fn a_locked_account_says_how_long_to_wait() {
        let locked = || {
            AppError::AccountLocked(Limited {
                message: "x".into(),
                wait: 872,
            })
        };
        let response = locked().into_response();
        assert_eq!(response.headers()["retry-after"], "872");
        let (status, body, info) = parts(locked()).await;
        assert_eq!(status, StatusCode::TOO_MANY_REQUESTS);
        assert_eq!(body["error"]["code"], "ACCOUNT_LOCKED");
        assert_eq!(info.disposition, IncidentDisposition::Expected);
        assert_eq!(info.reason, Some("attempts_locked"));
        assert!(!locked().is_unauthorized());
    }

    #[test]
    fn only_401_refusals_count_as_unauthorized() {
        assert!(AppError::Unauthorized("x".into()).is_unauthorized());
        assert!(AppError::refused(Refusal::InvalidCredentials, "x").is_unauthorized());
        assert!(AppError::refused(Refusal::InvalidVerificationCode, "x").is_unauthorized());
        assert!(!AppError::Forbidden("x".into()).is_unauthorized());
        assert!(!AppError::RateLimitServiceUnavailable("x".into()).is_unauthorized());
    }

    /// A bare `AppError::Internal(...)` construction (bypassing the tracked
    /// constructor) must not fabricate a stale location from a previous,
    /// unrelated call on the same thread.
    #[test]
    fn bare_variant_construction_does_not_leave_a_stale_location() {
        let _ = AppError::internal("prime the thread-local".to_string());
        let _ = take_last_error_location();
        let _ = AppError::Internal("constructed without the tracked helper".to_string());
        assert_eq!(take_last_error_location(), None);
    }
}
