// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

//! Centralized System Error Service.
//!
//! `system_error_logs` existed in the schema with zero writers anywhere in the
//! application until this module (confirmed via a live audit — see
//! `docs/archive/CAPACITY_EVIDENCE_REPORT.md` §8.7: 0 rows, 0 call sites). This is the
//! one place genuine backend failures get reported from, deliberately kept
//! separate from `grievance_reports` (clinical/service complaints) and
//! `audit_events` (administrator accountability) — see `docs/CHECKPOINT.md` §8.
//!
//! Reporting is fire-and-forget over a bounded channel: `report()` never
//! blocks the request it's describing, and a failure to persist the log row
//! itself falls back to a plain structured `tracing::error!` line rather than
//! recursing into another `report()` call.

use crate::domain::models::ErrorSeverity;
use crate::repository::system_error_repo;
use chrono::{Duration as ChronoDuration, Utc};
use regex::Regex;
use sha2::{Digest, Sha256};
use sqlx::PgPool;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{LazyLock, RwLock};
use tokio::sync::mpsc::{self, error::TrySendError, Sender};
use uuid::Uuid;

static SENDER: RwLock<Option<Sender<ErrorEvent>>> = RwLock::new(None);
const DEDUP_WINDOW_MINUTES: i64 = 60;
/// Events waiting for the single background writer. It was unbounded: during
/// a database outage every failing request queued another event that could
/// not be written, so memory grew for as long as the outage lasted and the
/// writer then replayed the backlog into a recovering database. A full queue
/// now drops the new event, counted in `system_error_reports_dropped_total`.
/// 1024 covers bursts far above the incident log's observed volume; events
/// beyond it during a storm are repeats that deduplication would have folded
/// into existing rows anyway.
const QUEUE_CAPACITY: usize = 1024;
static DROPPED: AtomicU64 = AtomicU64::new(0);

/// Values of the structured `incident` field a log line may carry, read by
/// [`IncidentLogLayer`]. Classification is explicit at the line that knows,
/// never inferred from message text:
///
/// ```ignore
/// tracing::warn!(incident = log_class::SECURITY_ALERT, "...");
/// ```
///
/// A WARN or ERROR line without the field is still recorded at its level, so
/// an unclassified line can never disappear.
pub mod log_class {
    /// An expected outcome logged for diagnosis only: stays in the server log
    /// at its level, never becomes an incident.
    pub const EXPECTED: &str = "expected";
    /// Security-relevant: recorded under `SECURITY` at WARNING.
    pub const SECURITY: &str = "security";
    /// Security event an operator must look at now: `SECURITY` at ERROR,
    /// which alerts every Admin.
    pub const SECURITY_ALERT: &str = "security_alert";
    /// A genuine failure, whatever the log level: ERROR.
    pub const FAILURE: &str = "failure";
}

/// Category of security events recorded from classified log lines.
pub const SECURITY: &str = "SECURITY";

thread_local! {
    /// Mirrors `error.rs`'s `LAST_ERROR_LOCATION` pattern for the one case
    /// `#[track_caller]` cannot reach: a genuine unwinding panic. `router.rs`'s
    /// `CatchPanicLayer::custom(handle_panic)` callback only ever receives the
    /// panic's message payload (`Box<dyn Any + Send + 'static>`) — tower-http
    /// gives it no access to `PanicInfo::location()` at all (confirmed by
    /// reading `catch_panic.rs` directly, not assumed) — so without this, a
    /// real code bug would be logged with a message but no file:line, a
    /// strictly worse result than every handled `AppError` already gets.
    /// Safe despite being thread-local rather than task-local for the exact
    /// reason `LAST_ERROR_LOCATION` is: the panic hook below runs
    /// synchronously, on the same OS thread, in the same call stack frame
    /// that `catch_unwind` returns from — no `.await` point separates the
    /// hook firing from `handle_panic` reading this immediately after.
    static LAST_PANIC_LOCATION: std::cell::RefCell<Option<String>> = const { std::cell::RefCell::new(None) };
}
static PANIC_HOOK_INSTALLED: std::sync::Once = std::sync::Once::new();

/// Installs a panic hook that records the panic's real source location
/// before delegating to whatever hook was already installed (the default
/// one in production, so the familiar "thread '...' panicked at file:line"
/// stderr line callers already rely on — this test suite's own output
/// included — is never lost; this only adds a side channel, not a
/// replacement). Idempotent: safe to call from every `init()` call across
/// every test in this process, but only ever installs once.
fn ensure_panic_location_capture() {
    PANIC_HOOK_INSTALLED.call_once(|| {
        let previous = std::panic::take_hook();
        std::panic::set_hook(Box::new(move |info| {
            if let Some(location) = info.location() {
                LAST_PANIC_LOCATION.with(|cell| {
                    *cell.borrow_mut() = Some(format!(
                        "{}:{}:{}",
                        location.file(),
                        location.line(),
                        location.column()
                    ));
                });
            }
            previous(info);
        }));
    });
}

/// Read-and-clear, matching `error.rs`'s `take_last_error_location` —
/// called by `router.rs`'s `handle_panic` immediately after `catch_unwind`
/// returns on this same thread.
pub fn take_last_panic_location() -> Option<String> {
    LAST_PANIC_LOCATION.with(|cell| cell.borrow_mut().take())
}

#[derive(Debug, Clone)]
pub struct ErrorEvent {
    pub severity: ErrorSeverity,
    /// Coarse category — AUTH, DATABASE, PAYMENT, RTC, INTERNAL, etc.
    pub subsystem: &'static str,
    /// Which part of the backend raised this — e.g. "AppError::Database".
    pub component: &'static str,
    pub action_attempted: String,
    /// Raw message — redacted before persistence, never returned to clients.
    pub error_message: String,
    pub error_code: Option<&'static str>,
    pub http_status: Option<u16>,
    pub endpoint: Option<String>,
    pub request_id: String,
    pub impacted_user_id: Option<Uuid>,
    /// A source-code location ("file:line") pointing at the exact call site
    /// that raised this error — the admin panel's "code snippet" field. Real
    /// `AppError::internal`/`AppError::service_unavailable`/`?`-propagated
    /// `sqlx::Error` conversions capture this automatically via
    /// `#[track_caller]` (see `error.rs`); it is `None` only for call sites
    /// that still construct the bare enum variant directly.
    pub stack_trace: Option<String>,
    /// Sanitized, bounded client metadata. Backend events leave this empty.
    pub client_context: Option<serde_json::Value>,
    pub fingerprint_context: Option<String>,
    pub consultation_evidence: Option<crate::api::middleware::request_context::RequestEvidence>,
}

impl ErrorEvent {
    pub fn new(
        severity: ErrorSeverity,
        subsystem: &'static str,
        component: &'static str,
        error_code: &'static str,
        error_message: impl Into<String>,
        request_id: impl Into<String>,
    ) -> Self {
        Self {
            severity,
            subsystem,
            component,
            action_attempted: component.to_string(),
            error_message: error_message.into(),
            error_code: Some(error_code),
            http_status: None,
            endpoint: None,
            request_id: request_id.into(),
            impacted_user_id: None,
            stack_trace: None,
            client_context: None,
            fingerprint_context: None,
            consultation_evidence: crate::api::middleware::request_context::evidence(),
        }
    }

    pub fn with_http_status(mut self, status: u16) -> Self {
        self.http_status = Some(status);
        self
    }

    pub fn with_endpoint(mut self, endpoint: impl Into<String>) -> Self {
        self.endpoint = Some(endpoint.into());
        self
    }

    pub fn with_user(mut self, user_id: Uuid) -> Self {
        self.impacted_user_id = Some(user_id);
        self
    }

    pub fn with_stack_trace(mut self, stack_trace: impl Into<String>) -> Self {
        self.stack_trace = Some(stack_trace.into());
        self
    }
}

/// Call once at startup (see `main.rs`) with a pool for the
/// `hellodoctor_system_worker` role — matching the pre-existing
/// `GRANT SELECT, INSERT ON system_error_logs TO hellodoctor_system_worker`
/// design intent from the RLS migration, rather than inventing a sixth role.
///
/// Safe to call again: each `#[sqlx::test]` gets its own throwaway database
/// and can call this once to point reporting at it; the old channel's sender
/// is dropped, so the old consumer task drains whatever was already queued
/// and exits cleanly rather than leaking.
pub fn init(pool: PgPool) {
    ensure_panic_location_capture();
    let (tx, mut rx) = mpsc::channel::<ErrorEvent>(QUEUE_CAPACITY);
    *SENDER.write().unwrap() = Some(tx);

    tokio::spawn(async move {
        while let Some(event) = rx.recv().await {
            if let Err(e) = persist(&pool, event).await {
                tracing::error!(error = ?e, "failed to persist a system_error_logs row (not retried, not recursively reported)");
            }
        }
    });
}

/// Non-blocking. If `init` was never called, the event is silently dropped —
/// diagnostics must never be able to crash or stall the request they describe.
pub fn report(event: ErrorEvent) {
    crate::api::middleware::request_context::mark_incident_reported(&event.request_id);
    let guard = SENDER.read().unwrap_or_else(|e| e.into_inner());
    if let Some(tx) = guard.as_ref() {
        enqueue(tx, event);
    }
}

/// What happened to one event offered to the writer queue.
#[derive(Debug, PartialEq, Eq)]
pub enum Enqueued {
    Queued,
    /// The queue was full: counted, and kept in the server log if it was an
    /// ERROR or CRITICAL.
    Dropped,
    /// The writer has stopped (shutdown or a replaced test writer).
    Closed,
}

/// Total events dropped because the writer queue was full, since start-up.
pub fn dropped_reports() -> u64 {
    DROPPED.load(Ordering::Relaxed)
}

/// Offers one event to the bounded writer queue without waiting. A full
/// queue drops the event, but never silently:
/// - every drop is counted in `system_error_reports_dropped_total{severity}`
///   and in [`dropped_reports`];
/// - a dropped CRITICAL (a panic) is written to the server log every time,
///   and a dropped ERROR on the first drop and every thousandth after, with
///   its category and code (never its message), so a failure that could not
///   reach the incident log stays in the container log;
/// - WARNING and INFO drops are only counted.
///
/// This module's own log lines are never forwarded back into `report()`.
pub fn enqueue(tx: &Sender<ErrorEvent>, event: ErrorEvent) -> Enqueued {
    let event = match tx.try_send(event) {
        Ok(()) => return Enqueued::Queued,
        Err(TrySendError::Closed(_)) => return Enqueued::Closed,
        Err(TrySendError::Full(event)) => event,
    };
    let severity = event.severity.as_str();
    metrics::counter!("system_error_reports_dropped_total", "severity" => severity).increment(1);
    let dropped = DROPPED.fetch_add(1, Ordering::Relaxed);
    let critical = matches!(event.severity, ErrorSeverity::Critical);
    let error = matches!(event.severity, ErrorSeverity::Error);
    if critical || (error && dropped.is_multiple_of(1000)) {
        tracing::error!(
            queue_capacity = QUEUE_CAPACITY,
            dropped_total = dropped + 1,
            severity,
            subsystem = event.subsystem,
            error_code = event.error_code.unwrap_or(""),
            request_id = %event.request_id,
            "incident queue full; this incident was not stored"
        );
    }
    Enqueued::Dropped
}

/// Synchronous variant of `report()` — persists immediately and returns the
/// affected row's id, instead of queuing onto the background channel. Used
/// by the dev/staging-only admin simulator and bounded authenticated client
/// ingestion, which need the persisted row's ID in the acceptance response.
pub async fn report_sync(pool: &PgPool, event: ErrorEvent) -> Result<Uuid, sqlx::Error> {
    crate::api::middleware::request_context::mark_incident_reported(&event.request_id);
    persist(pool, event).await
}

/// Orders the four severities for escalation: INFO < WARNING < ERROR < CRITICAL.
fn severity_rank(severity: &str) -> u8 {
    match severity {
        "CRITICAL" => 3,
        "ERROR" => 2,
        "WARNING" => 1,
        _ => 0,
    }
}

async fn persist(pool: &PgPool, event: ErrorEvent) -> Result<Uuid, sqlx::Error> {
    let safe_message = redact(&event.error_message);
    let mut fp = fingerprint(event.subsystem, event.component, event.error_code);
    if let Some(context) = &event.fingerprint_context {
        let mut hasher = Sha256::new();
        hasher.update(fp.as_bytes());
        hasher.update(context.as_bytes());
        fp = hex::encode(hasher.finalize());
    }
    // Transaction-scoped evidence context must never leak through the system pool.
    let mut tx = pool.begin().await?;
    // Serializes find-then-insert per fingerprint for every writer (the
    // background writer, client ingestion, other backend instances), so two
    // concurrent reports of one failure become one row with a count of two.
    // It used to be taken for client reports only.
    sqlx::query("SELECT pg_advisory_xact_lock(hashtextextended($1,0))")
        .bind(&fp)
        .execute(&mut *tx)
        .await?;
    let scope = event.consultation_evidence.clone();
    let request = event.request_id.clone();
    let code = event.error_code;
    let id = persist_row(&mut tx, event, safe_message, fp).await?;
    if let Some(scope) = scope {
        if let (Some(actor), Some(appointment)) = (scope.actor, scope.appointment) {
            sqlx::query("SELECT set_config('app.current_user_id',$1,true),set_config('app.current_role',$2,true),set_config('app.current_session_id',$3,true),set_config('app.current_request_id',$4,true),set_config('app.trace_retention_days',$5,true)")
              .bind(actor.user_id.to_string()).bind(actor.role.as_str()).bind(actor.session_id.map(|s|s.to_string()).unwrap_or_default()).bind(&request).bind(scope.retention_days.clamp(3,5).to_string()).execute(&mut *tx).await?;
            // Failed booking transactions may have rolled back the appointment;
            // no trace reference is created for a resource that never committed.
            sqlx::query("INSERT INTO consultation_trace_events(appointment_id,conversation_id,actor_role,event_type,resource_type,resource_id,result,reason_code) SELECT id,$2,'SYSTEM','CONSULTATION_REQUEST_FAILED','SYSTEM_ERROR',$3,'REJECTED',$4 FROM appointments WHERE id=$1")
              .bind(appointment).bind(scope.conversation).bind(id).bind(code).execute(&mut *tx).await?;
        }
    }
    tx.commit().await?;
    Ok(id)
}

async fn persist_row(
    connection: &mut sqlx::PgConnection,
    event: ErrorEvent,
    safe_message: String,
    fp: String,
) -> Result<Uuid, sqlx::Error> {
    let now = Utc::now();
    let since = now - ChronoDuration::minutes(DEDUP_WINDOW_MINUTES);

    if let Some(existing) =
        system_error_repo::find_open_by_fingerprint(&mut *connection, &fp, since).await?
    {
        // A recurrence at the same or a lower severity is one more occurrence
        // of the same incident. A more severe recurrence is an escalation: it
        // gets its own row at the higher severity, so the Admin alert for a
        // new ERROR/CRITICAL row fires instead of the escalation being folded
        // into a WARNING row nobody is alerted about. Later recurrences then
        // count on that newer row (the most recently seen).
        if severity_rank(&existing.severity) >= severity_rank(event.severity.as_str()) {
            system_error_repo::bump_occurrence(&mut *connection, existing.id, now).await?;
            return Ok(existing.id);
        }
    }

    let id = Uuid::new_v4();
    system_error_repo::insert(
        &mut *connection,
        id,
        &event.request_id,
        event.subsystem,
        event.component,
        event.severity.as_str(),
        &event.action_attempted,
        &safe_message,
        event.stack_trace.as_deref(),
        event.impacted_user_id,
        event.error_code,
        &fp,
        event.http_status.map(|s| s as i16),
        event.endpoint.as_deref(),
        event.client_context.as_ref(),
        now,
    )
    .await?;
    Ok(id)
}

/// Stable grouping key — category + component + error code only, **never**
/// the raw message, which may embed variable IDs that would otherwise
/// fragment one recurring failure into thousands of distinct fingerprints.
fn fingerprint(subsystem: &str, component: &str, error_code: Option<&str>) -> String {
    let mut hasher = Sha256::new();
    hasher.update(subsystem.as_bytes());
    hasher.update(b":");
    hasher.update(component.as_bytes());
    hasher.update(b":");
    hasher.update(error_code.unwrap_or("").as_bytes());
    hex::encode(hasher.finalize())
}

static BEARER_RE: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r"(?i)bearer\s+[A-Za-z0-9\-_.]+").unwrap());
static JWT_RE: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(r"[A-Za-z0-9\-_]{10,}\.[A-Za-z0-9\-_]{10,}\.[A-Za-z0-9\-_]{10,}").unwrap()
});
static KV_SECRET_RE: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(r#"(?i)(password|secret|token|api[_-]?key|authorization)\s*[=:]\s*\S+"#).unwrap()
});
const MAX_MESSAGE_LEN: usize = 2000;

/// First, real redaction pass — not a promise every possible secret shape is
/// caught, but a meaningful default rather than none: strips bearer tokens,
/// JWT-shaped strings, and common `key=value`/`key: value` secret patterns
/// before a message is ever persisted. Callers should still avoid putting
/// raw secrets into `error_message` in the first place; this is defense in
/// depth, not the only layer.
pub(crate) fn redact(message: &str) -> String {
    let mut out = BEARER_RE
        .replace_all(message, "[REDACTED_BEARER]")
        .into_owned();
    out = JWT_RE.replace_all(&out, "[REDACTED_JWT]").into_owned();
    out = KV_SECRET_RE.replace_all(&out, "[REDACTED]").into_owned();
    if out.len() > MAX_MESSAGE_LEN {
        out.truncate(
            out.char_indices()
                .nth(MAX_MESSAGE_LEN)
                .map_or(out.len(), |(i, _)| i),
        );
        out.push_str("...[truncated]");
    }
    out
}

/// Forwards every WARN and ERROR the backend logs to the Admin incident log
/// (product owner, 2026-11-20: "every error incident has to be reported").
///
/// Request failures already reach the log through `AppError`, the panic
/// handler and the incident-reporting middleware. Background work — the
/// notification scheduler, email dispatch, uploads and erasure clean-ups,
/// payment-hold sweeps, campaign fan-out and the rest — only ever wrote to
/// the server log, so a failing job was invisible to Admins. This layer
/// closes that gap for every current and future log line in the crate.
///
/// Rows group per log line (file:line) and level, so a recurring failure is
/// one incident with an occurrence count. ERROR lines are stored under
/// [`SERVER_LOG`], WARN lines under [`SERVER_LOG_WARNING`]. The message is
/// redacted with the same rules as every other incident. Modules that
/// already report their failures in full, and this module itself (so a
/// failure to store an incident can never loop), are skipped.
///
/// A line may classify itself with the structured `incident` field (see
/// [`log_class`]): `expected` keeps it in the server log only, `security`
/// and `security_alert` record it under [`SECURITY`] at WARNING or ERROR,
/// `failure` records it at ERROR whatever its level. The decision is made
/// from that field, never from the message text; a line without it (or with
/// an unknown value) is recorded at its level as before.
pub struct IncidentLogLayer;

/// What [`IncidentLogLayer`] does with one WARN/ERROR line, from its level
/// and its `incident` field. `None`: not an incident.
pub fn log_line_policy(
    level: &tracing::Level,
    class: Option<&str>,
) -> Option<(ErrorSeverity, &'static str, &'static str)> {
    let by_level = match *level {
        tracing::Level::ERROR => (ErrorSeverity::Error, SERVER_LOG, "LOGGED_ERROR"),
        tracing::Level::WARN => (ErrorSeverity::Warning, SERVER_LOG_WARNING, "LOGGED_WARNING"),
        _ => return None,
    };
    match class {
        Some(log_class::EXPECTED) => None,
        Some(log_class::SECURITY) => Some((ErrorSeverity::Warning, SECURITY, "SECURITY_EVENT")),
        Some(log_class::SECURITY_ALERT) => Some((ErrorSeverity::Error, SECURITY, "SECURITY_ALERT")),
        Some(log_class::FAILURE) => Some((ErrorSeverity::Error, SERVER_LOG, "LOGGED_ERROR")),
        _ => Some(by_level),
    }
}

pub const SERVER_LOG: &str = "SERVER_LOG";
pub const SERVER_LOG_WARNING: &str = "SERVER_LOG_WARNING";

const ALREADY_REPORTED: &[&str] = &[
    "hellodoctor_backend::system_error",
    "hellodoctor_backend::error",
    "hellodoctor_backend::api::router",
    "hellodoctor_backend::api::middleware::incident_reporting",
    "hellodoctor_backend::admission",
];

impl<S: tracing::Subscriber> tracing_subscriber::Layer<S> for IncidentLogLayer {
    fn on_event(
        &self,
        event: &tracing::Event<'_>,
        _ctx: tracing_subscriber::layer::Context<'_, S>,
    ) {
        let meta = event.metadata();
        if *meta.level() > tracing::Level::WARN {
            return;
        }
        let target = meta.target();
        if !target.starts_with("hellodoctor_backend")
            || ALREADY_REPORTED
                .iter()
                .any(|skip| target == *skip || target.starts_with(&format!("{skip}::")))
        {
            return;
        }
        struct Text {
            text: String,
            class: Option<String>,
        }
        impl tracing::field::Visit for Text {
            fn record_str(&mut self, field: &tracing::field::Field, value: &str) {
                if field.name() == "incident" {
                    self.class = Some(value.to_string());
                } else {
                    self.record_debug(field, &value);
                }
            }
            fn record_debug(&mut self, field: &tracing::field::Field, value: &dyn std::fmt::Debug) {
                if field.name() == "incident" {
                    self.class = Some(format!("{value:?}").trim_matches('"').to_string());
                    return;
                }
                if self.text.len() > 600 {
                    return;
                }
                if !self.text.is_empty() {
                    self.text.push_str("; ");
                }
                if field.name() == "message" {
                    self.text.push_str(&format!("{value:?}"));
                } else {
                    self.text.push_str(&format!("{}={value:?}", field.name()));
                }
            }
        }
        let mut text = Text {
            text: String::new(),
            class: None,
        };
        event.record(&mut text);
        let Some((severity, subsystem, code)) =
            log_line_policy(meta.level(), text.class.as_deref())
        else {
            return;
        };
        let text = text.text;
        let location = match (meta.file(), meta.line()) {
            (Some(file), Some(line)) => format!("{file}:{line}"),
            _ => meta.name().to_string(),
        };
        let mut incident = ErrorEvent::new(
            severity,
            subsystem,
            target,
            code,
            redact(&text),
            crate::api::middleware::request_context::request_id(),
        )
        .with_stack_trace(location.clone());
        incident.fingerprint_context = Some(location);
        // A log line is not a failed request: it must never add a
        // CONSULTATION_REQUEST_FAILED reference to the consultation whose
        // request happened to log it. Stored in the background, such a
        // reference also briefly locked the appointment row, so a payment-hold
        // sweep running at that moment skipped it (FOR UPDATE SKIP LOCKED).
        incident.consultation_evidence = None;
        report(incident);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn redacts_bearer_tokens() {
        let msg = "request failed, Authorization: Bearer eyJhbGciOiJFZERTQSJ9.eyJzdWIiOiIxMjMifQ.abc123signature";
        let out = redact(msg);
        assert!(!out.contains("eyJhbGciOiJFZERTQSJ9"));
        assert!(out.contains("REDACTED"));
    }

    #[test]
    fn redacts_key_value_secrets() {
        let msg = "connect failed: password=hunter2 host=localhost";
        let out = redact(msg);
        assert!(!out.contains("hunter2"));
    }

    #[test]
    fn fingerprint_ignores_message_variable_ids() {
        let a = fingerprint("DATABASE", "AppError::Database", Some("DB_QUERY_FAILED"));
        let b = fingerprint("DATABASE", "AppError::Database", Some("DB_QUERY_FAILED"));
        assert_eq!(a, b);
        let c = fingerprint("PAYMENT", "AppError::Database", Some("DB_QUERY_FAILED"));
        assert_ne!(a, c);
    }

    /// Log-line classification comes from the structured `incident` field
    /// only; a line without it keeps its level-based visibility.
    #[test]
    fn log_lines_are_classified_by_their_incident_field() {
        use tracing::Level;
        let policy = |level, class| {
            log_line_policy(&level, class).map(|(s, sub, code)| (s.as_str(), sub, code))
        };
        assert_eq!(policy(Level::WARN, Some(log_class::EXPECTED)), None);
        assert_eq!(policy(Level::ERROR, Some(log_class::EXPECTED)), None);
        assert_eq!(
            policy(Level::WARN, Some(log_class::SECURITY)),
            Some(("WARNING", SECURITY, "SECURITY_EVENT"))
        );
        assert_eq!(
            policy(Level::WARN, Some(log_class::SECURITY_ALERT)),
            Some(("ERROR", SECURITY, "SECURITY_ALERT"))
        );
        assert_eq!(
            policy(Level::WARN, Some(log_class::FAILURE)),
            Some(("ERROR", SERVER_LOG, "LOGGED_ERROR"))
        );
        assert_eq!(
            policy(Level::WARN, None),
            Some(("WARNING", SERVER_LOG_WARNING, "LOGGED_WARNING"))
        );
        assert_eq!(
            policy(Level::ERROR, None),
            Some(("ERROR", SERVER_LOG, "LOGGED_ERROR"))
        );
        // An unknown value never hides a line.
        assert_eq!(
            policy(Level::ERROR, Some("whatever")),
            Some(("ERROR", SERVER_LOG, "LOGGED_ERROR"))
        );
        assert_eq!(policy(Level::INFO, Some(log_class::SECURITY_ALERT)), None);
    }

    fn queued(severity: ErrorSeverity) -> ErrorEvent {
        ErrorEvent::new(severity, "TEST", "test::queue", "TEST_QUEUE", "x", "req")
    }

    /// Counts ERROR lines written to the server log.
    struct ErrorLines(std::sync::Arc<AtomicU64>);

    impl<S: tracing::Subscriber> tracing_subscriber::Layer<S> for ErrorLines {
        fn on_event(
            &self,
            event: &tracing::Event<'_>,
            _ctx: tracing_subscriber::layer::Context<'_, S>,
        ) {
            if *event.metadata().level() == tracing::Level::ERROR {
                self.0.fetch_add(1, Ordering::Relaxed);
            }
        }
    }

    /// A saturated queue drops without blocking, counts every drop, keeps a
    /// dropped CRITICAL in the server log, and accepts again once drained.
    #[test]
    fn a_full_queue_drops_counts_and_keeps_critical_events_visible() {
        use tracing_subscriber::layer::SubscriberExt;
        use ErrorSeverity::*;
        let (tx, mut rx) = mpsc::channel::<ErrorEvent>(2);
        assert_eq!(enqueue(&tx, queued(Error)), Enqueued::Queued);
        assert_eq!(enqueue(&tx, queued(Warning)), Enqueued::Queued);
        let before = dropped_reports();
        let lines = std::sync::Arc::new(AtomicU64::new(0));
        let subscriber = tracing_subscriber::registry().with(ErrorLines(lines.clone()));
        tracing::subscriber::with_default(subscriber, || {
            assert_eq!(enqueue(&tx, queued(Warning)), Enqueued::Dropped);
            assert_eq!(enqueue(&tx, queued(Info)), Enqueued::Dropped);
            assert_eq!(lines.load(Ordering::Relaxed), 0, "counted only");
            assert_eq!(enqueue(&tx, queued(Critical)), Enqueued::Dropped);
            assert_eq!(lines.load(Ordering::Relaxed), 1, "CRITICAL logged");
        });
        assert!(dropped_reports() >= before + 3);
        assert!(rx.try_recv().is_ok());
        assert_eq!(enqueue(&tx, queued(Critical)), Enqueued::Queued);
        drop(rx);
        assert_eq!(enqueue(&tx, queued(Error)), Enqueued::Closed);
    }

    #[test]
    fn escalation_order_matches_the_severity_vocabulary() {
        assert!(severity_rank("CRITICAL") > severity_rank("ERROR"));
        assert!(severity_rank("ERROR") > severity_rank("WARNING"));
        assert!(severity_rank("WARNING") > severity_rank("INFO"));
    }
}
