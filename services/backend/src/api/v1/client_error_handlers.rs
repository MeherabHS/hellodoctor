// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

//! Authenticated doctor-only, best-effort ingestion into the existing error service.
//! Never retain arbitrary exception prose: it can embed clinical data even after
//! token/phone regex redaction. Source frames and bounded vocabulary carry diagnostics.
use crate::{
    auth_context::AuthContext,
    domain::models::{ErrorSeverity, UserRole},
    error::{ErrorResponseInfo, IncidentDisposition},
    repository::{system_error_repo, AppState},
    services::play_review,
    system_error::{self, ErrorEvent},
};
use axum::{
    extract::State,
    http::StatusCode,
    response::{IntoResponse, Response},
    Json,
};
use chrono::{DateTime, Utc};
use regex::Regex;
use serde::Deserialize;
use std::sync::LazyLock;
use uuid::Uuid;

#[derive(Debug, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct ClientErrorRequest {
    pub client: String,
    pub error_type: String,
    pub message: String,
    pub stack_trace: String,
    pub screen: String,
    pub operation: String,
    pub app_version: String,
    pub build_number: String,
    pub platform: String,
    pub occurred_at: DateTime<Utc>,
    pub backend_reference: Option<Uuid>,
    pub release_sha: Option<String>,
    pub startup_reference: Option<String>,
    /// `METHOD /api/v1/...` of a request the backend never answered (transport
    /// failures only). Normalised server-side; ids become `:id`.
    #[serde(default)]
    pub route: Option<String>,
}

const TYPES: &[&str] = &[
    "Exception",
    "Error",
    "TypeError",
    "StateError",
    "FormatException",
    "NoSuchMethodError",
    "RangeError",
    "AssertionError",
    "PlatformException",
    "SyntaxError",
    "ReferenceError",
    "API_FAILURE",
    "RESPONSE_INVALID",
    // Google gave the phone no address for notifications.
    "PUSH_UNREACHABLE",
    "PUSH_REFUSED",
    "PUSH_UNSUPPORTED",
    "PUSH_FAILED",
    // Transport failures: the request never reached a backend handler.
    "GATEWAY_502",
    "GATEWAY_503",
    "GATEWAY_504",
    "CLIENT_TIMEOUT",
];
const TRANSPORT_TYPES: &[&str] = &[
    "GATEWAY_502",
    "GATEWAY_503",
    "GATEWAY_504",
    "CLIENT_TIMEOUT",
];
static WEB_BUILD: LazyLock<Regex> = LazyLock::new(|| Regex::new(r"^[a-zA-Z0-9_-]{1,64}$").unwrap());
/// Every name the four clients use for a place or an action. A name missing
/// here is stored as "Application" or "unhandled_async" and says nothing.
const SCREENS: &[&str] = &[
    "Application",
    "Auth",
    "Queue",
    "Chat",
    "SmartRx",
    "Schedule",
    "Qna",
    "Telehealth",
    "Settings",
    "Notifications",
    "Patients",
    "Appointment",
    "Blogs",
    "Booking",
    "Consultation",
    "ConsultationHistory",
    "Directory",
    "DoctorProfile",
    "Facilities",
    "FamilyProfiles",
    "Grievance",
    "HealthVault",
    "Home",
    "Intake",
    "Messages",
    "NotificationSettings",
    "PeerNavigator",
    "Profile",
    "Services",
    "Vault",
    "Video",
    "WaitingRoom",
];
const OPERATIONS: &[&str] = &[
    "render",
    "unhandled_async",
    "browser_error",
    "load",
    "send_message",
    "create_slot",
    "block_slot",
    "cancel_slot",
    "book_appointment",
    "login",
    "verify_login",
    "load_consultation",
    "upload_prescription",
    "complete_consultation",
    "call_telemetry",
    "mint_rtc_token",
    "load_document",
    "update",
    "response_parse",
    "startup",
    "transport",
    "cancel_appointment",
    "create_dependent",
    "delete_photo",
    "detail",
    "discover",
    "end_call",
    "fetch_document_bytes",
    "fetch_photo",
    "join_eligibility",
    "list",
    "list_intake",
    "load_detail",
    "load_messages",
    "load_slots",
    "local_init",
    "poll_appointment",
    "prescription_correction",
    "push_init",
    "register_device",
    "remove_intake",
    "request_otp",
    "resolve",
    "resolve_consultation",
    "resolve_conversation",
    "resolve_download_url",
    "revoke_device",
    "search",
    "submit",
    "submit_grievance",
    "submit_question",
    "update_dependent",
    "update_profile",
    "update_slot_status",
    "upload_image",
    "upload_intake",
    "upload_photo",
    "verify_otp",
];
static VERSION: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r"^\d{1,4}\.\d{1,4}\.\d{1,4}(?:-[a-zA-Z0-9.]{1,20})?$").unwrap());
static FRAME: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(
    r"(?:package:(?:hellodoctor_mobile|flutter)/[a-zA-Z0-9_./-]+\.dart:\d{1,7}:\d{1,7}|dart:[a-z_]+/[a-zA-Z0-9_./-]+\.dart:\d{1,7}:\d{1,7}|/_next/static/(?:chunks|webpack)/[a-zA-Z0-9_./%\[\]-]+\.(?:js|tsx?):\d{1,7}:\d{1,7})"
).unwrap()
});

static ROUTE: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(r"^(GET|POST|PUT|PATCH|DELETE) (/api/v1/[A-Za-z0-9/_.-]{0,160})$").unwrap()
});

/// `METHOD /api/v1/path` with every id-like segment (digits, UUIDs, long
/// tokens) replaced by `:id`; anything else is dropped rather than stored.
fn safe_route(raw: &str) -> Option<String> {
    let caps = ROUTE.captures(raw)?;
    let path = caps[2]
        .split('/')
        .map(|segment| {
            // Numeric ids, UUIDs and long tokens; short segments such as
            // `v1` are part of the route, not an id.
            let has_digit = segment.bytes().any(|b| b.is_ascii_digit());
            let id_like = (!segment.is_empty() && segment.bytes().all(|b| b.is_ascii_digit()))
                || (segment.len() >= 8 && has_digit)
                || (segment.len() > 24
                    && segment
                        .bytes()
                        .all(|b| b.is_ascii_alphanumeric() || b == b'-'));
            if id_like {
                ":id"
            } else {
                segment
            }
        })
        .collect::<Vec<_>>()
        .join("/");
    Some(format!("{} {path}", &caps[1]))
}

/// What happened, in words an operator can act on. Built only from
/// allow-listed values (type, screen, operation, normalised route), never
/// from client-supplied text.
fn describe(kind: &str, screen: &str, operation: &str, route: Option<&str>) -> String {
    let at = route.map_or_else(String::new, |r| format!(" on {r}"));
    let what = match kind {
        "GATEWAY_502" => format!(
            "The app could not reach the backend{at}: the proxy answered 502 Bad Gateway \
             (backend down, restarting or crashed)"
        ),
        "GATEWAY_503" => format!(
            "The app could not reach the backend{at}: the proxy answered 503 Service Unavailable \
             (backend not accepting connections)"
        ),
        "GATEWAY_504" => format!(
            "The app could not reach the backend{at}: the proxy answered 504 Gateway Timeout \
             (backend too slow or hung)"
        ),
        "CLIENT_TIMEOUT" => {
            format!("The app gave up waiting for the backend{at} (request timed out)")
        }
        "API_FAILURE" => format!("The app received a server error (5xx){at}"),
        "RESPONSE_INVALID" => format!("The app received a response it could not read{at}"),
        "PUSH_REFUSED" => PUSH_REFUSED.into(),
        "PUSH_UNSUPPORTED" => PUSH_UNSUPPORTED.into(),
        _ if no_push_address(kind, operation) => NO_PUSH_ADDRESS.into(),
        other => format!("Unexpected client exception ({other}); message omitted for privacy"),
    };
    format!("{what}. Screen: {screen}, action: {operation}.")
}

pub fn safe_stack(raw: &str) -> String {
    // Only source locations survive; no exception headers, URLs, arguments or
    // arbitrary function names (which can contain user-supplied strings).
    FRAME
        .find_iter(raw)
        .take(24)
        .map(|m| m.as_str())
        .collect::<Vec<_>>()
        .join("\n")
}

const NO_PUSH_ADDRESS: &str = "Google's notification service gave this phone no address. The app \
     keeps trying; until then no notice appears while the app is closed";
const PUSH_REFUSED: &str = "Google's notification service refused the app on this phone. A single \
     phone usually has a fault in its own Google services; until that is gone, no notice appears \
     on it while the app is closed";
const PUSH_REFUSED_AGAIN: &str = "Google's notification service refused this app on more than one \
     phone. Check its key and signing certificate: such phones get no notice while the app is \
     closed";
const PUSH_UNSUPPORTED: &str = "This phone has no working Google Play services, so no notice can \
     appear while the app is closed";

/// Whether a phone got no address for notifications. Apps up to build 1030
/// send Google's answer as a plain "Exception".
fn no_push_address(kind: &str, operation: &str) -> bool {
    matches!(kind, "PUSH_UNREACHABLE" | "PUSH_FAILED")
        || (kind == "Exception" && operation == "push_init")
}

/// How much a client report needs an operator.
/// - `CLIENT_TIMEOUT`: one device gave up waiting. Usually its own network;
///   a real backend slowdown shows up server-side (request timeouts, load
///   shedding) and through gateway reports. Telemetry only: INFO.
/// - `API_FAILURE` carrying the backend's request id: the backend already
///   recorded that 5xx with full detail and alerted on it. The client row is
///   kept for correlation at INFO so it never alerts a second time. Current
///   web clients no longer send these; older app builds still may.
/// - Gateway failures (the proxy answered because the backend did not),
///   unreadable responses and app exceptions: the backend has no record of
///   these, so they are real failures: ERROR.
/// - One phone without an address for notifications: it keeps trying by
///   itself, so WARNING. That includes a phone Google refuses; when a second
///   one is refused too, the app itself is at fault: ERROR, see
///   [`raise_if_refused_elsewhere`].
fn client_severity(kind: &str, operation: &str, has_backend_reference: bool) -> ErrorSeverity {
    match kind {
        "CLIENT_TIMEOUT" => ErrorSeverity::Info,
        "API_FAILURE" if has_backend_reference => ErrorSeverity::Info,
        "PUSH_UNSUPPORTED" | "PUSH_REFUSED" => ErrorSeverity::Warning,
        _ if no_push_address(kind, operation) => ErrorSeverity::Warning,
        _ => ErrorSeverity::Error,
    }
}

/// Makes a refusal by Google an ERROR when it also refused the same app on
/// another account's phone within a day. A check that fails counts as refused
/// elsewhere: a fault that concerns every phone must not stay a warning.
async fn raise_if_refused_elsewhere(state: &AppState, user: Uuid, event: &mut ErrorEvent) {
    let elsewhere =
        system_error_repo::push_refused_elsewhere(&state.system_db, event.subsystem, user)
            .await
            .unwrap_or(true);
    if elsewhere {
        event.severity = ErrorSeverity::Error;
        let said = &event.error_message;
        event.error_message = said.replacen(PUSH_REFUSED, PUSH_REFUSED_AGAIN, 1);
    }
}

fn normalize(p: &ClientErrorRequest, user: Uuid) -> Result<ErrorEvent, &'static str> {
    if p.message.len() > 2000
        || p.stack_trace.len() > 6000
        || p.error_type.len() > 64
        || p.screen.len() > 32
        || p.operation.len() > 40
        || p.app_version.len() > 40
        || p.build_number.len() > 64
        || p.platform.len() > 16
    {
        return Err("Client incident exceeds field limits.");
    }
    let (subsystem, component) = match p.client.as_str() {
        "DOCTOR_FLUTTER" => ("DOCTOR_FLUTTER", "FlutterExceptionBoundary"),
        "PATIENT_FLUTTER" => ("PATIENT_FLUTTER", "FlutterExceptionBoundary"),
        "DOCTOR_WEB" => ("DOCTOR_WEB", "DoctorWebRuntime"),
        "ADMIN_WEB" => ("ADMIN_WEB", "AdminWebRuntime"),
        _ => return Err("Unsupported client."),
    };
    if !VERSION.is_match(&p.app_version)
        || p.build_number.is_empty()
        || !(p.build_number.bytes().all(|c| c.is_ascii_digit())
            || (matches!(p.client.as_str(), "DOCTOR_WEB" | "ADMIN_WEB")
                && WEB_BUILD.is_match(&p.build_number)))
        || !["android", "ios", "web", "windows", "macos", "linux"].contains(&p.platform.as_str())
    {
        return Err("Invalid release metadata.");
    }
    if p.release_sha
        .as_ref()
        .is_some_and(|s| s.len() != 40 || !s.bytes().all(|c| c.is_ascii_hexdigit()))
    {
        return Err("Invalid release SHA.");
    }
    if let Some(reference) = &p.startup_reference {
        if p.client != "DOCTOR_FLUTTER"
            || p.operation != "startup"
            || reference.len() != 8
            || !reference
                .bytes()
                .all(|c| c.is_ascii_digit() || (b'A'..=b'F').contains(&c))
        {
            return Err("Invalid startup reference.");
        }
    }
    let kind = if TYPES.contains(&p.error_type.as_str()) {
        p.error_type.as_str()
    } else {
        "Exception"
    };
    let screen = if SCREENS.contains(&p.screen.as_str()) {
        p.screen.as_str()
    } else {
        "Application"
    };
    let operation = if OPERATIONS.contains(&p.operation.as_str()) {
        p.operation.as_str()
    } else {
        "unhandled_async"
    };
    let transport = TRANSPORT_TYPES.contains(&kind);
    let route = if transport {
        p.route.as_deref().and_then(safe_route)
    } else {
        None
    };
    let severity = client_severity(kind, operation, p.backend_reference.is_some());
    let mut event = ErrorEvent::new(
        severity,
        subsystem,
        component,
        if transport {
            "CLIENT_TRANSPORT_FAILURE"
        } else if p.operation == "startup" {
            "CLIENT_STARTUP_EXCEPTION"
        } else {
            "CLIENT_EXCEPTION"
        },
        describe(kind, screen, operation, route.as_deref()),
        crate::api::middleware::request_context::request_id(),
    )
    .with_user(user)
    .with_endpoint(
        route
            .clone()
            .unwrap_or_else(|| "/api/v1/client-errors".into()),
    );
    event.action_attempted = operation.into();
    event.stack_trace = Some(safe_stack(&p.stack_trace));
    event.client_context = Some(serde_json::json!({
        "client": subsystem, "error_type": kind, "screen": screen, "operation": operation,
        "app_version": p.app_version, "build_number": p.build_number, "platform": p.platform,
        "occurred_at": p.occurred_at, "backend_reference": p.backend_reference, "release_sha": p.release_sha,
        "source": if p.operation == "startup" { "deferred_startup_report" } else { "authenticated_client_report" },
        "startup_reference": p.startup_reference, "measurements_verified": false
    }));
    // Keep distinct doctors/builds/errors separate. The existing backend grouping
    // remains unchanged. No raw message, timestamp, JWT or client-owned fingerprint.
    event.fingerprint_context = Some(format!(
        "{user}:{}:{}:{}:{kind}:{screen}:{operation}:{}",
        p.app_version,
        p.build_number,
        p.platform,
        route.as_deref().unwrap_or("")
    ));
    Ok(event)
}

/// A refused or failed submission never becomes an incident of its own: the
/// response tells the incident middleware so, by type. Its 422/429 answers
/// are normal outcomes; a wrong-role caller stays security-visible; an
/// unavailable store is reported once, independently, below.
fn rejected(
    status: StatusCode,
    message: &'static str,
    disposition: IncidentDisposition,
    already_reported: bool,
) -> Response {
    let mut response = (
        status,
        Json(serde_json::json!({"success": false,
            "error": {"code": "CLIENT_INCIDENT_REJECTED", "message": message}})),
    )
        .into_response();
    let info = ErrorResponseInfo::new("CLIENT_INCIDENT_REJECTED", message, disposition);
    let info = if already_reported {
        info.reported()
    } else {
        info
    };
    response.extensions_mut().insert(info);
    response
}

pub async fn submit_client_error(
    State(state): State<AppState>,
    ctx: AuthContext,
    Json(payload): Json<ClientErrorRequest>,
) -> Response {
    // Peer Navigators use the Care app, which reports as DOCTOR_FLUTTER
    // (bug audit backend 9).
    if !matches!(
        (ctx.role, payload.client.as_str()),
        (UserRole::Doctor, "DOCTOR_WEB" | "DOCTOR_FLUTTER")
            | (UserRole::Peer, "DOCTOR_FLUTTER")
            | (UserRole::Patient, "PATIENT_FLUTTER")
            | (UserRole::Admin, "ADMIN_WEB")
    ) {
        return rejected(
            StatusCode::FORBIDDEN,
            "Patient, Doctor, Peer Navigator or Admin session required.",
            IncidentDisposition::Security,
            false,
        );
    }
    let user: Uuid = ctx.user_id.into();
    let mut event = match normalize(&payload, user) {
        Ok(event) => event,
        Err(message) => {
            return rejected(
                StatusCode::UNPROCESSABLE_ENTITY,
                message,
                IncidentDisposition::Expected,
                false,
            )
        }
    };
    // Dedicated per-actor ceiling, fail closed. A reporting-store failure is not
    // recursively converted into another operational incident.
    match crate::rate_limit::check_and_increment(
        &state.redis,
        &format!("ratelimit:client-errors:{}", ctx.user_id),
        12,
        60,
    )
    .await
    {
        Ok(()) => {}
        Err(crate::error::AppError::RateLimitExceeded(_)) => {
            return rejected(
                StatusCode::TOO_MANY_REQUESTS,
                "Incident rate limit reached.",
                IncidentDisposition::Expected,
                false,
            )
        }
        Err(_) => {
            // The check itself reports an outage, once per 30 s.
            return rejected(
                StatusCode::SERVICE_UNAVAILABLE,
                "Incident reporting unavailable.",
                IncidentDisposition::Failure,
                true,
            );
        }
    }
    // The app stores try every new version on phones without a working
    // notification service, signed in to the accounts kept for them
    // (services::play_review). Nobody misses a notice there, and two of their
    // accounts on one phone would look like two phones that Google refuses.
    if payload.error_type.starts_with("PUSH_")
        && play_review::is_review_user(&state, ctx.user_id)
            .await
            .unwrap_or(false)
    {
        metrics::counter!(
            "incident_suppressed_total",
            "disposition" => "expected",
            "code" => "STORE_TEST_PHONE",
            "reason" => "none"
        )
        .increment(1);
        return (
            StatusCode::ACCEPTED,
            Json(serde_json::json!({"success": true, "data": {"incident_id": null}})),
        )
            .into_response();
    }
    let store = async {
        if payload.error_type == "PUSH_REFUSED" {
            raise_if_refused_elsewhere(&state, user, &mut event).await;
        }
        system_error::report_sync(&state.system_db, event).await
    };
    match tokio::time::timeout(std::time::Duration::from_secs(2), store).await {
        Ok(Ok(id)) => (
            StatusCode::ACCEPTED,
            Json(serde_json::json!({"success": true, "data": {"incident_id": id}})),
        )
            .into_response(),
        outcome => {
            // Incident storage itself failed or was too slow. Monitored
            // independently of this request: this line goes through the
            // background writer (grouped per hour), never back through this
            // endpoint, so a storage outage cannot multiply its own rows.
            tracing::error!(
                incident = crate::system_error::log_class::FAILURE,
                timed_out = outcome.is_err(),
                "a client incident report could not be stored"
            );
            rejected(
                StatusCode::SERVICE_UNAVAILABLE,
                "Incident reporting unavailable.",
                IncidentDisposition::Failure,
                true,
            )
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn route_is_normalised_and_anything_else_dropped() {
        assert_eq!(
            safe_route("GET /api/v1/consultations/7c9e6679-7425-40de-944b-e07fc1f90ae7/messages")
                .as_deref(),
            Some("GET /api/v1/consultations/:id/messages")
        );
        assert_eq!(
            safe_route("POST /api/v1/appointments/12345").as_deref(),
            Some("POST /api/v1/appointments/:id")
        );
        for bad in [
            "GET https://evil.example/api/v1/x",
            "GET /api/v1/doctors?name=Jane",
            "TRACE /api/v1/doctors",
            "GET /other/path",
            "GET /api/v1/a b",
        ] {
            assert_eq!(safe_route(bad), None, "{bad}");
        }
    }

    #[test]
    fn descriptions_say_what_happened_and_where() {
        let d = describe(
            "GATEWAY_502",
            "Chat",
            "load",
            Some("GET /api/v1/chat/:id/messages"),
        );
        assert!(
            d.contains("502 Bad Gateway") && d.contains("GET /api/v1/chat/:id/messages"),
            "{d}"
        );
        assert!(d.contains("Screen: Chat, action: load"), "{d}");
        assert!(
            describe("CLIENT_TIMEOUT", "Booking", "book_appointment", None).contains("timed out")
        );
        let exception = describe("TypeError", "Queue", "render", None);
        assert!(
            exception.contains("TypeError") && exception.contains("omitted for privacy"),
            "{exception}"
        );
    }
    /// Phase 8 items 14-15: gateway failures and app exceptions stay
    /// actionable; one device's timeout and a 5xx the backend already
    /// recorded do not alert anyone a second time.
    #[test]
    fn client_reports_alert_only_when_the_backend_has_no_record() {
        let level = |kind, reference| client_severity(kind, "load", reference).as_str();
        assert_eq!(level("CLIENT_TIMEOUT", false), "INFO");
        assert_eq!(level("API_FAILURE", true), "INFO");
        assert_eq!(level("API_FAILURE", false), "ERROR");
        assert_eq!(level("GATEWAY_502", false), "ERROR");
        assert_eq!(level("GATEWAY_503", true), "ERROR");
        assert_eq!(level("GATEWAY_504", false), "ERROR");
        assert_eq!(level("RESPONSE_INVALID", false), "ERROR");
        assert_eq!(level("TypeError", false), "ERROR");
    }

    /// One phone that Google gives no address keeps trying by itself. A
    /// fault of our own in the same step alerts.
    #[test]
    fn a_phone_without_a_notification_address_is_a_warning() {
        let level = |kind, operation| client_severity(kind, operation, false).as_str();
        assert_eq!(level("PUSH_UNREACHABLE", "push_init"), "WARNING");
        assert_eq!(level("PUSH_FAILED", "push_init"), "WARNING");
        assert_eq!(level("PUSH_UNSUPPORTED", "push_init"), "WARNING");
        assert_eq!(level("Exception", "push_init"), "WARNING");
        assert_eq!(level("PUSH_REFUSED", "push_init"), "WARNING");
        assert_eq!(level("TypeError", "push_init"), "ERROR");
        assert_eq!(level("Exception", "register_device"), "ERROR");
        assert_eq!(level("Exception", "unhandled_async"), "ERROR");

        let waiting = describe("Exception", "Notifications", "push_init", None);
        assert!(waiting.contains("gave this phone no address"), "{waiting}");
        assert!(waiting.ends_with("action: push_init."));
        let refused = describe("PUSH_REFUSED", "Notifications", "push_init", None);
        assert!(refused.contains("on this phone"), "{refused}");
    }

    /// The names in the clients' own lists all arrive.
    #[test]
    fn every_name_the_clients_send_is_known_here() {
        let quoted = Regex::new(r"'([A-Za-z_0-9]+)'").unwrap();
        let dart = "lib/core/network/client_error_reporter.dart";
        let web = "src/lib/client-incidents.ts";
        let in_dart = ["String safeClientScreen", "String safeClientOperation"];
        let in_web = ["const screens", "const operations"];
        for (app, path, starts) in [
            ("mobile", dart, in_dart),
            ("mobile_patient", dart, in_dart),
            ("doctor-web", web, in_web),
            ("admin-web", web, in_web),
        ] {
            let file = format!("{}/../../apps/{app}/{path}", env!("CARGO_MANIFEST_DIR"));
            let text = std::fs::read_to_string(&file).expect(&file);
            for (start, known) in starts.into_iter().zip([SCREENS, OPERATIONS]) {
                let list = text.split_once(start).expect(start).1;
                let list = list.split(['}', ']']).next().unwrap();
                let names: Vec<&str> = quoted
                    .captures_iter(list)
                    .map(|found| found.get(1).unwrap().as_str())
                    .collect();
                assert!(names.len() > 3, "{app}: {names:?}");
                for name in names {
                    assert!(known.contains(&name), "{app} sends {name}, unknown here");
                }
            }
        }
    }

    #[test]
    fn stack_keeps_source_locations_only() {
        let result = safe_stack("patient=Jane diagnosis=asthma token=secret\n#0 load (package:hellodoctor_mobile/features/doctor/doctor_repository.dart:33:7)\n at send (https://example.org/_next/static/chunks/app/page.js:22:8)\nhttps://documents.test/private?token=secret");
        assert_eq!(result, "package:hellodoctor_mobile/features/doctor/doctor_repository.dart:33:7\n/_next/static/chunks/app/page.js:22:8");
    }
}
