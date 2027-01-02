// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

//! Records error responses on the Admin incident log, by policy.
//!
//! `system_error.rs` records genuine server failures (5xx, dependency
//! outages, panics) where they happen. This outermost layer sees every
//! response with status >= 400 that its producer did not already report, and
//! decides from the producer's typed classification
//! ([`IncidentDisposition`], carried on [`ErrorResponseInfo`]) whether it is
//! an incident at all:
//!
//! - **Expected** (wrong password or code, an expired access token, a
//!   sign-in that has ended or that the server no longer knows, an
//!   incomplete profile, step-up required, validation, booking conflicts,
//!   consultation-window refusals, routine rate limiting): not an incident.
//!   Counted in `incident_suppressed_total{disposition,code,reason}` and
//!   logged at INFO with the normalized route, so it stays observable without
//!   a database write. Production evidence (2026-12-07): all 12 rows on the
//!   live incident log were such answers, recorded as INFO/WARNING.
//! - **Security** (generic 401/403: forged, tampered or missing tokens,
//!   forbidden actions): recorded at WARNING under [`SUBSYSTEM`]. Alerts for
//!   attacks come from the abuse counters (`ip_jail`), not from each refusal.
//! - **Degradation** (load shedding, capacity ceiling): WARNING under `HTTP`.
//! - **Failure** (any other 5xx): ERROR under `HTTP`, which alerts Admins.
//! - **Unclassified** (no producer classification): never suppressed. 404s
//!   are kept at INFO, other 4xx at WARNING, 5xx at ERROR.
//!
//! The decision is made from types, never from message text. Rows group by
//! method + normalized route + code (ids replaced), and store only the
//! server's own fixed message, redacted, never request bodies.
//!
//! A 404 outside `/api/v1/` (`/`, `/favicon.ico`, `/wp-login.php`) is a
//! browser or scanner opening the API address; the edge proxy answers those
//! itself and this is the fallback when it does not.
//!
//! One incident row per request: when something in this request already
//! reported an incident (a log line, a security alert), that more specific
//! row is kept and no generic row is added. (`system_error_logs.trace_id`
//! is unique; a second incident under a taken request id is stored under a
//! suffixed trace id, so a reused `X-Request-Id` cannot hide incidents.)

use crate::domain::models::ErrorSeverity;
use crate::error::{ErrorResponseInfo, IncidentDisposition};
use crate::system_error::{self, ErrorEvent};
use axum::{extract::Request, middleware::Next, response::Response};
use regex::Regex;
use std::sync::LazyLock;

/// Category of refused-request incidents on the Admin incident log.
pub const SUBSYSTEM: &str = "CLIENT_REQUEST";

/// What this layer does with one error response.
#[derive(Debug, PartialEq, Eq)]
pub enum Decision {
    /// Not an incident; the label says why (metrics only).
    Skip(&'static str),
    Record {
        subsystem: &'static str,
        severity: ErrorSeverity,
    },
}

pub async fn middleware(request: Request, next: Next) -> Response {
    let method = request.method().clone();
    let route = normalize_path(request.uri().path());
    let response = next.run(request).await;
    let status = response.status().as_u16();
    if status < 400 {
        return response;
    }
    let info = response.extensions().get::<ErrorResponseInfo>().cloned();
    if info.as_ref().is_some_and(|info| info.already_reported) {
        return response;
    }
    let (code, message, disposition, reason) = match info {
        Some(info) => (info.code, info.message, info.disposition, info.reason),
        None => (
            status_code_name(status),
            response
                .status()
                .canonical_reason()
                .unwrap_or("Error")
                .to_string(),
            fallback_disposition(status),
            None,
        ),
    };
    let endpoint = format!("{method} {route}");
    let decision = if crate::api::middleware::request_context::incident_already_reported() {
        Decision::Skip("already_recorded_for_request")
    } else {
        decide(status, disposition, &route)
    };
    let (subsystem, severity) = match decision {
        Decision::Skip(why) => {
            metrics::counter!(
                "incident_suppressed_total",
                "disposition" => why,
                "code" => code,
                "reason" => reason.unwrap_or("none")
            )
            .increment(1);
            if why == "expected" {
                tracing::info!(
                    status,
                    code,
                    reason = reason.unwrap_or(""),
                    endpoint = %endpoint,
                    "expected refusal, not an incident"
                );
            }
            return response;
        }
        Decision::Record {
            subsystem,
            severity,
        } => (subsystem, severity),
    };
    let mut event = ErrorEvent::new(
        severity,
        subsystem,
        "incident_reporting",
        code,
        format!(
            "{endpoint} answered {status}: {}",
            system_error::redact(&message)
        ),
        crate::api::middleware::request_context::request_id(),
    )
    .with_http_status(status)
    .with_endpoint(endpoint.clone());
    // The app that sent the request and the account its verified token named
    // (product owner, 2026-12-23).
    let (user, client) = crate::api::middleware::request_context::incident_origin();
    event.impacted_user_id = user;
    event.client_context = client;
    event.fingerprint_context = Some(endpoint);
    // The Admin incident log only: a refused request adds no
    // CONSULTATION_REQUEST_FAILED reference to the consultation trace (stored
    // in the background, such a reference would also briefly lock the
    // appointment row that expiry work is about to update).
    event.consultation_evidence = None;
    system_error::report(event);
    response
}

/// The policy in the module comment, as a pure function of the response's
/// status, its producer's classification and its route.
pub fn decide(status: u16, disposition: IncidentDisposition, route: &str) -> Decision {
    use IncidentDisposition::*;
    if status == 404 && !route.starts_with("/api/v1/") {
        return Decision::Skip("not_an_api_path");
    }
    let record = |subsystem, severity| Decision::Record {
        subsystem,
        severity,
    };
    match disposition {
        Expected => Decision::Skip("expected"),
        Failure => record("HTTP", ErrorSeverity::Error),
        Degradation => record("HTTP", ErrorSeverity::Warning),
        Security => record(SUBSYSTEM, ErrorSeverity::Warning),
        Unclassified => match status {
            500..=599 => record("HTTP", ErrorSeverity::Error),
            404 | 410 => record(SUBSYSTEM, ErrorSeverity::Info),
            _ => record(SUBSYSTEM, ErrorSeverity::Warning),
        },
    }
}

/// Classification of a response built without [`ErrorResponseInfo`]: axum's
/// own rejections (unknown route, wrong method, unreadable JSON) and the
/// body-size limit. A too-large body or a rate limit is a normal answer;
/// anything else stays visible.
fn fallback_disposition(status: u16) -> IncidentDisposition {
    match status {
        413 | 429 => IncidentDisposition::Expected,
        500..=599 => IncidentDisposition::Failure,
        _ => IncidentDisposition::Unclassified,
    }
}

static UUID: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(r"^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$")
        .unwrap()
});
static NUMBER: LazyLock<Regex> = LazyLock::new(|| Regex::new(r"^\d+$").unwrap());
static TOKEN: LazyLock<Regex> = LazyLock::new(|| Regex::new(r"^[A-Za-z0-9_-]{24,}$").unwrap());

/// `/api/v1/appointments/0d2c…/documents/9f1e…` → `/api/v1/appointments/:id/documents/:id`.
/// Ids, numbers and token-like segments are replaced so incidents group by
/// route and no identifier ends up in the grouping key.
pub fn normalize_path(path: &str) -> String {
    let normalized: Vec<&str> = path
        .split('/')
        .map(|segment| {
            if UUID.is_match(segment) {
                ":id"
            } else if NUMBER.is_match(segment) {
                ":n"
            } else if TOKEN.is_match(segment) {
                ":token"
            } else if segment.len() > 64 {
                ":long"
            } else {
                segment
            }
        })
        .collect();
    normalized.join("/")
}

fn status_code_name(status: u16) -> &'static str {
    match status {
        400 => "BAD_REQUEST",
        401 => "UNAUTHORIZED",
        403 => "FORBIDDEN",
        404 => "NOT_FOUND",
        405 => "METHOD_NOT_ALLOWED",
        408 => "REQUEST_TIMEOUT",
        409 => "CONFLICT",
        413 => "PAYLOAD_TOO_LARGE",
        415 => "UNSUPPORTED_MEDIA_TYPE",
        422 => "UNPROCESSABLE_ENTITY",
        429 => "TOO_MANY_REQUESTS",
        500 => "INTERNAL_SERVER_ERROR",
        502 => "BAD_GATEWAY",
        503 => "SERVICE_UNAVAILABLE",
        504 => "GATEWAY_TIMEOUT",
        other if other < 500 => "CLIENT_ERROR",
        _ => "SERVER_ERROR",
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::error::{AppError, Refusal};
    use axum::response::IntoResponse;

    const EXPECTED: Decision = Decision::Skip("expected");
    const REPORTED: Decision = Decision::Skip("already_reported");
    const NOT_API: Decision = Decision::Skip("not_an_api_path");
    const SECURITY: Decision = Decision::Record {
        subsystem: SUBSYSTEM,
        severity: ErrorSeverity::Warning,
    };
    const API: &str = "/api/v1/patients/me";

    fn level(decision: Decision) -> Option<&'static str> {
        match decision {
            Decision::Record { severity, .. } => Some(severity.as_str()),
            Decision::Skip(_) => None,
        }
    }

    /// What the layer would do with a real `AppError` response on a route.
    fn decision_for(error: AppError, route: &str) -> Decision {
        let response = error.into_response();
        let status = response.status().as_u16();
        let info = response
            .extensions()
            .get::<ErrorResponseInfo>()
            .cloned()
            .unwrap();
        if info.already_reported {
            return REPORTED;
        }
        decide(status, info.disposition, route)
    }

    fn fallback(status: u16, route: &str) -> Decision {
        decide(status, fallback_disposition(status), route)
    }

    /// Phase 8 items 1-7: the confirmed normal outcomes create no incident.
    #[test]
    fn expected_outcomes_create_no_incident() {
        let m = || "Fixed message.".to_string();
        let refusals = [
            Refusal::InvalidCredentials,
            Refusal::InvalidVerificationCode,
            Refusal::AccessTokenExpired,
            Refusal::RefreshTokenExpired,
            Refusal::ProfileIncomplete,
            Refusal::VerificationPending,
            Refusal::StepUpPasswordIncorrect,
            Refusal::NotSignedIn,
            Refusal::SessionEnded,
            Refusal::SessionUnknown,
        ];
        for reason in refusals {
            let error = AppError::refused(reason, "Fixed message.");
            assert_eq!(decision_for(error, API), EXPECTED, "{reason:?}");
        }
        let not_yet_open = AppError::JoinDenied {
            reason: "NOT_YET_OPEN",
            message: m(),
        };
        let window_closed = AppError::JoinDenied {
            reason: "WINDOW_CLOSED",
            message: m(),
        };
        for error in [
            AppError::ReauthRequired,
            AppError::Validation(m()),
            AppError::Conflict(m()),
            AppError::RateLimitExceeded(m().into()),
            AppError::AccountLocked(m().into()),
            not_yet_open,
            window_closed,
        ] {
            let shown = format!("{error:?}");
            assert_eq!(decision_for(error, API), EXPECTED, "{shown}");
        }
    }

    /// Phase 8 item 9: forged, tampered or malformed tokens stay visible. A
    /// request with no token at all is `Refusal::NotSignedIn` instead (product
    /// owner, 2026-12-23; covered above).
    #[test]
    fn forged_and_malformed_tokens_keep_security_visibility() {
        for message in [
            "Invalid or expired access token: InvalidSignature",
            "Authorization header must be a Bearer token.",
            "Malformed session identifier.",
        ] {
            let error = AppError::Unauthorized(message.into());
            assert_eq!(decision_for(error, API), SECURITY, "{message}");
        }
        let forbidden = AppError::Forbidden("Admin only.".into());
        assert_eq!(decision_for(forbidden, API), SECURITY);
    }

    /// Generic codes are not suppressed wholesale: a 404 inside the API (a
    /// broken link or cross-account access) is still recorded.
    #[test]
    fn generic_not_found_inside_the_api_stays_visible() {
        let missing = AppError::NotFound("Document not found.".into());
        let route = "/api/v1/appointments/:id/documents/:id";
        assert_eq!(level(decision_for(missing, route)), Some("INFO"));
    }

    /// Failures reported where they happen are not recorded twice; other
    /// 5xx without a producer report are ERROR.
    #[test]
    fn failures_are_actionable_and_not_double_recorded() {
        let outage = AppError::rate_limit_service_unavailable("x".into());
        assert_eq!(decision_for(outage, API), REPORTED);
        let internal = AppError::internal("x".into());
        assert_eq!(decision_for(internal, API), REPORTED);
        assert_eq!(level(fallback(502, API)), Some("ERROR"));
        let shed = decide(503, IncidentDisposition::Degradation, API);
        assert_eq!(level(shed), Some("WARNING"));
        let full = AppError::CapacityLimitReached("x".into());
        assert_eq!(level(decision_for(full, API)), Some("WARNING"));
    }

    #[test]
    fn status_only_responses_are_classified_by_status() {
        assert_eq!(fallback(429, API), EXPECTED);
        assert_eq!(fallback(413, API), EXPECTED);
        assert_eq!(level(fallback(405, API)), Some("WARNING"));
        assert_eq!(level(fallback(404, "/api/v1/nope")), Some("INFO"));
        assert_eq!(fallback(404, "/favicon.ico"), NOT_API);
        assert_eq!(fallback(404, "/"), NOT_API);
        // Outside the API only 404 is noise; a 500 there is still a failure.
        assert_eq!(level(fallback(500, "/favicon.ico")), Some("ERROR"));
    }

    #[test]
    fn ids_and_tokens_never_reach_the_grouping_key() {
        assert_eq!(
            normalize_path("/api/v1/appointments/0d2c6b1e-0000-4000-8000-000000000001/documents/9f1e6b1e-0000-4000-8000-000000000002"),
            "/api/v1/appointments/:id/documents/:id"
        );
        assert_eq!(normalize_path("/api/v1/doctors/42"), "/api/v1/doctors/:n");
        assert_eq!(
            normalize_path("/api/v1/invite/abcdefghijklmnopqrstuvwxyz0123"),
            "/api/v1/invite/:token"
        );
        assert_eq!(
            normalize_path("/api/v1/doctor/chats"),
            "/api/v1/doctor/chats"
        );
    }

    #[test]
    fn unknown_statuses_fall_back_to_their_class() {
        assert_eq!(status_code_name(418), "CLIENT_ERROR");
        assert_eq!(status_code_name(599), "SERVER_ERROR");
        assert_eq!(status_code_name(404), "NOT_FOUND");
    }
}
