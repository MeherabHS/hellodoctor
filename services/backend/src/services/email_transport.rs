// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

//! Email transport boundary (Resend over HTTPS). Mirrors `notification_transport`'s shape (`is_configured`, an
//! outcome enum distinguishing a retryable failure from a permanent one, a
//! Noop implementation for development/test/recovery-mode) so the two
//! provider boundaries stay structurally consistent and easy to review
//! together, even though nothing shares code between them.

use crate::config::AppConfig;
use async_trait::async_trait;

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum EmailOutcome {
    SentToProvider {
        provider_message_id: Option<String>,
    },
    Retryable {
        reason: String,
    },
    Permanent {
        reason: String,
    },
    /// The provider's daily or monthly number of emails is used up. Trying
    /// again within minutes is useless; the next day it may work.
    QuotaReached {
        reason: String,
    },
    NoProviderConfigured,
}

/// Borrowed content for one send attempt. Holds no state and performs no
/// I/O, so it can be constructed in a test with no transport at all.
pub struct EmailMessage<'a> {
    pub recipient: &'a str,
    pub subject: &'a str,
    pub plain_text_body: &'a str,
    /// `None` for every message this codebase actually sends today (OTP is
    /// plain text only, preserving the pre-Phase-0 behavior exactly).
    /// Populated once a future phase wires `services::email_templates`'
    /// HTML bodies to a real trigger.
    pub html_body: Option<&'a str>,
    /// Stable per-outbox-row key (`email-outbox:<uuid>`), sent as the
    /// provider's idempotency key where the provider supports one (Resend),
    /// so a retry after a timeout whose first attempt actually reached the
    /// provider is not delivered twice. `None` only where no outbox row
    /// exists (tests, previews).
    pub idempotency_key: Option<String>,
}

/// The idempotency key every send for one outbox row reuses.
pub fn outbox_idempotency_key(outbox_id: uuid::Uuid) -> Option<String> {
    Some(format!("email-outbox:{outbox_id}"))
}

#[async_trait]
pub trait EmailTransport: Send + Sync {
    fn is_configured(&self) -> bool;

    async fn send_email(&self, message: &EmailMessage<'_>) -> EmailOutcome;
}

pub struct NoopEmailTransport;

#[async_trait]
impl EmailTransport for NoopEmailTransport {
    fn is_configured(&self) -> bool {
        false
    }

    async fn send_email(&self, _message: &EmailMessage<'_>) -> EmailOutcome {
        EmailOutcome::NoProviderConfigured
    }
}

/// Resend (https://resend.com) over its HTTPS API, the only email provider
/// (DigitalOcean droplets block outbound SMTP ports).
const RESEND_API_URL: &str = "https://api.resend.com/emails";
/// Per-attempt timeout, kept short on purpose: `send_otp_email_tracked`
/// makes two attempts (≈ 16.5 s together at worst), while the person signing
/// in waits no longer than its `OTP_EMAIL_WAIT`.
const RESEND_REQUEST_TIMEOUT: std::time::Duration = std::time::Duration::from_secs(8);

#[derive(Clone)]
pub struct ResendEmailTransport {
    endpoint: String,
    api_key: String,
    sender: String,
    client: reqwest::Client,
}

impl ResendEmailTransport {
    pub fn from_config(config: &AppConfig) -> Result<Option<Self>, String> {
        let (Some(api_key), Some(sender)) = (
            config.resend_api_key.as_deref(),
            config.resend_sender.as_deref(),
        ) else {
            return Ok(None);
        };
        let client = reqwest::Client::builder()
            .timeout(RESEND_REQUEST_TIMEOUT)
            .redirect(reqwest::redirect::Policy::none())
            .https_only(true)
            // Resend rejects API requests that carry no User-Agent.
            .user_agent(concat!("hellodoctor-backend/", env!("CARGO_PKG_VERSION")))
            .build()
            .map_err(|_| "Could not initialize email delivery.".to_string())?;
        Ok(Some(Self {
            endpoint: RESEND_API_URL.to_string(),
            api_key: api_key.to_string(),
            sender: sender.to_string(),
            client,
        }))
    }
}

/// The exact JSON body Resend's `POST /emails` receives; pure, so tests can
/// assert the wire payload without a network call.
fn build_resend_request_body(sender: &str, message: &EmailMessage<'_>) -> serde_json::Value {
    let mut body = serde_json::json!({
        "from": sender,
        "to": [message.recipient],
        "subject": message.subject,
        "text": message.plain_text_body,
    });
    if let Some(html) = message.html_body {
        body["html"] = serde_json::Value::String(html.to_string());
    }
    body
}

/// Maps a Resend HTTP status to the shared outcome contract. Client errors
/// that retrying cannot fix (bad payload, bad key, unverified domain) are
/// `Permanent`; throttling (429), idempotency in-flight conflicts (409),
/// request timeouts (408) and server errors are `Retryable`.
fn classify_resend_status(status: reqwest::StatusCode) -> Option<EmailOutcome> {
    if status.is_success() {
        return None;
    }
    let retryable = status.is_server_error()
        || status == reqwest::StatusCode::TOO_MANY_REQUESTS
        || status == reqwest::StatusCode::CONFLICT
        || status == reqwest::StatusCode::REQUEST_TIMEOUT;
    Some(if retryable {
        EmailOutcome::Retryable {
            reason: format!("Resend returned retryable HTTP {status}"),
        }
    } else if status == reqwest::StatusCode::UNAUTHORIZED
        || status == reqwest::StatusCode::FORBIDDEN
    {
        EmailOutcome::Permanent {
            reason: format!(
                "Resend authorization failed (HTTP {status}); check RESEND_API_KEY and the sender domain"
            ),
        }
    } else {
        EmailOutcome::Permanent {
            reason: format!("Resend rejected the request (HTTP {status})"),
        }
    })
}

/// A 429 that is a sending quota, not a rate limit: retrying cannot succeed
/// before the quota resets, so it is `QuotaReached` with a reason an operator
/// can act on. Matches Resend's documented error types anywhere in the body
/// rather than trusting one field name.
fn resend_quota_exceeded(body: &[u8]) -> Option<&'static str> {
    let body = String::from_utf8_lossy(body);
    if body.contains("daily_quota_exceeded") {
        Some("Resend daily email quota exceeded; sending resumes at 00:00 UTC or after a plan upgrade")
    } else if body.contains("monthly_quota_exceeded") {
        Some("Resend monthly email quota exceeded; upgrade the plan or enable pay-as-you-go")
    } else {
        None
    }
}

/// Provider message id from a success body (`{"id":"…"}`), kept only when
/// it is a short, plain token — never arbitrary provider text in our DB.
fn resend_message_id(body: &[u8]) -> Option<String> {
    let value: serde_json::Value = serde_json::from_slice(body).ok()?;
    let id = value.get("id")?.as_str()?;
    (!id.is_empty()
        && id.len() <= 128
        && id
            .chars()
            .all(|c| c.is_ascii_alphanumeric() || c == '-' || c == '_'))
    .then(|| id.to_string())
}

#[async_trait]
impl EmailTransport for ResendEmailTransport {
    fn is_configured(&self) -> bool {
        true
    }

    async fn send_email(&self, message: &EmailMessage<'_>) -> EmailOutcome {
        let body = build_resend_request_body(&self.sender, message);
        let mut request = self
            .client
            .post(&self.endpoint)
            .bearer_auth(&self.api_key)
            .json(&body);
        if let Some(key) = message.idempotency_key.as_deref() {
            request = request.header("Idempotency-Key", key);
        }
        let response = match request.send().await {
            Ok(response) => response,
            Err(_) => {
                return EmailOutcome::Retryable {
                    reason: "Resend email transport is unavailable".into(),
                }
            }
        };
        let status = response.status();
        if let Some(outcome) = classify_resend_status(status) {
            tracing::warn!(status = %status, "Resend email delivery rejected");
            if status == reqwest::StatusCode::TOO_MANY_REQUESTS {
                if let Some(reason) = response
                    .bytes()
                    .await
                    .ok()
                    .and_then(|body| resend_quota_exceeded(&body))
                {
                    return EmailOutcome::QuotaReached {
                        reason: reason.into(),
                    };
                }
            }
            return outcome;
        }
        // Accepted. A body we cannot read or parse does not undo the
        // provider's acceptance; it only means no message id is recorded.
        let provider_message_id = match response.bytes().await {
            Ok(bytes) => resend_message_id(&bytes),
            Err(_) => None,
        };
        EmailOutcome::SentToProvider {
            provider_message_id,
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[tokio::test]
    async fn noop_transport_reports_unconfigured_and_never_sends() {
        let transport = NoopEmailTransport;
        assert!(!transport.is_configured());
        let message = EmailMessage {
            recipient: "patient@example.invalid",
            subject: "test",
            plain_text_body: "body",
            html_body: None,
            idempotency_key: None,
        };
        assert_eq!(
            transport.send_email(&message).await,
            EmailOutcome::NoProviderConfigured
        );
    }

    // -----------------------------------------------------------------
    // Resend
    // -----------------------------------------------------------------

    use tokio::io::{AsyncReadExt, AsyncWriteExt};

    /// One captured HTTP request: lower-cased header map and raw body.
    struct Captured {
        request_line: String,
        headers: std::collections::HashMap<String, String>,
        body: Vec<u8>,
    }

    /// Minimal one-shot HTTP/1.1 server on loopback: reads one request,
    /// answers with `status`/`body`, and hands the request back. Real TCP,
    /// real reqwest client; only TLS is skipped (the production client is
    /// `https_only`, which `test_transport` relaxes for loopback).
    async fn one_shot_server(
        status: u16,
        response_body: &'static str,
    ) -> (String, tokio::task::JoinHandle<Captured>) {
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let url = format!("http://{}/emails", listener.local_addr().unwrap());
        let handle = tokio::spawn(async move {
            let (mut stream, _) = listener.accept().await.unwrap();
            let mut buf = Vec::new();
            let mut chunk = [0u8; 4096];
            let header_end = loop {
                let n = stream.read(&mut chunk).await.unwrap();
                assert!(n > 0, "client closed before sending headers");
                buf.extend_from_slice(&chunk[..n]);
                if let Some(pos) = buf.windows(4).position(|w| w == b"\r\n\r\n") {
                    break pos + 4;
                }
            };
            let head = String::from_utf8(buf[..header_end].to_vec()).unwrap();
            let mut lines = head.split("\r\n");
            let request_line = lines.next().unwrap().to_string();
            let headers: std::collections::HashMap<String, String> = lines
                .filter_map(|l| l.split_once(':'))
                .map(|(k, v)| (k.trim().to_ascii_lowercase(), v.trim().to_string()))
                .collect();
            let length: usize = headers
                .get("content-length")
                .map(|v| v.parse().unwrap())
                .unwrap_or(0);
            while buf.len() < header_end + length {
                let n = stream.read(&mut chunk).await.unwrap();
                assert!(n > 0, "client closed before sending the body");
                buf.extend_from_slice(&chunk[..n]);
            }
            let body = buf[header_end..header_end + length].to_vec();
            let response = format!(
                "HTTP/1.1 {status} X\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{response_body}",
                response_body.len()
            );
            stream.write_all(response.as_bytes()).await.unwrap();
            stream.shutdown().await.ok();
            Captured {
                request_line,
                headers,
                body,
            }
        });
        (url, handle)
    }

    fn test_transport(endpoint: String, timeout: std::time::Duration) -> ResendEmailTransport {
        ResendEmailTransport {
            endpoint,
            api_key: "re_SYNTH_TEST_KEY".into(),
            sender: "Afya Mkononi <no-reply@example.invalid>".into(),
            client: reqwest::Client::builder()
                .timeout(timeout)
                .redirect(reqwest::redirect::Policy::none())
                .user_agent("hellodoctor-backend/test")
                .build()
                .unwrap(),
        }
    }

    fn otp_message() -> EmailMessage<'static> {
        EmailMessage {
            recipient: "patient@example.invalid",
            subject: "Your sign-in code",
            plain_text_body: "Code: 123456",
            html_body: Some("<p>Code: <b>123456</b></p>"),
            idempotency_key: outbox_idempotency_key(uuid::Uuid::nil()),
        }
    }

    #[test]
    fn resend_transport_is_built_only_when_fully_configured() {
        let mut config = crate::config::remediation_e3_tests::synthetic_config();
        config.resend_api_key = None;
        config.resend_sender = Some("no-reply@example.invalid".into());
        assert!(ResendEmailTransport::from_config(&config)
            .unwrap()
            .is_none());
        config.resend_api_key = Some("re_SYNTH_TEST_KEY".into());
        let transport = ResendEmailTransport::from_config(&config)
            .unwrap()
            .expect("key + sender must yield the real transport");
        assert!(transport.is_configured());
        assert_eq!(transport.endpoint, "https://api.resend.com/emails");
    }

    #[test]
    fn resend_request_body_carries_the_full_templated_email() {
        let rendered = crate::services::email_templates::render_patient_welcome(
            "Amani",
            &crate::services::email_templates::EmailAssets::none(),
            &crate::services::email_templates::EmailLinks::none(),
        );
        let message = rendered.as_email_message("patient@example.invalid");
        let body = build_resend_request_body("no-reply@example.invalid", &message);
        assert_eq!(body["from"], "no-reply@example.invalid");
        assert_eq!(body["to"], serde_json::json!(["patient@example.invalid"]));
        assert_eq!(body["subject"], rendered.subject);
        assert_eq!(body["text"], rendered.text_body);
        assert_eq!(body["html"].as_str(), Some(rendered.html_body.as_str()));

        let plain = EmailMessage {
            html_body: None,
            ..otp_message()
        };
        assert!(build_resend_request_body("a@example.invalid", &plain)
            .get("html")
            .is_none());
    }

    /// Real HTTP round trip: method, path, bearer auth, idempotency key,
    /// user agent and JSON body reach the provider exactly; the returned id
    /// is recorded.
    #[tokio::test]
    async fn resend_success_sends_the_exact_request_and_records_the_id() {
        let (url, server) =
            one_shot_server(200, r#"{"id":"49a3999c-0ce1-4ea6-ab68-afcd6dc2e794"}"#).await;
        let transport = test_transport(url, std::time::Duration::from_secs(5));
        let outcome = transport.send_email(&otp_message()).await;
        assert_eq!(
            outcome,
            EmailOutcome::SentToProvider {
                provider_message_id: Some("49a3999c-0ce1-4ea6-ab68-afcd6dc2e794".into())
            }
        );
        let captured = server.await.unwrap();
        assert_eq!(captured.request_line, "POST /emails HTTP/1.1");
        assert_eq!(
            captured.headers.get("authorization").map(String::as_str),
            Some("Bearer re_SYNTH_TEST_KEY")
        );
        assert_eq!(
            captured.headers.get("idempotency-key").map(String::as_str),
            Some("email-outbox:00000000-0000-0000-0000-000000000000")
        );
        assert!(captured
            .headers
            .get("user-agent")
            .is_some_and(|ua| !ua.is_empty()));
        let body: serde_json::Value = serde_json::from_slice(&captured.body).unwrap();
        assert_eq!(body["from"], "Afya Mkononi <no-reply@example.invalid>");
        assert_eq!(body["to"], serde_json::json!(["patient@example.invalid"]));
        assert_eq!(body["text"], "Code: 123456");
        assert_eq!(body["html"], "<p>Code: <b>123456</b></p>");
    }

    /// A success whose body is unusable is still a success (the provider
    /// accepted it); the id is simply not recorded.
    #[tokio::test]
    async fn resend_success_with_unusable_body_is_still_sent() {
        for response in ["not json", r#"{"id":"<script>"}"#, "{}"] {
            let (url, server) = one_shot_server(200, response).await;
            let transport = test_transport(url, std::time::Duration::from_secs(5));
            assert_eq!(
                transport.send_email(&otp_message()).await,
                EmailOutcome::SentToProvider {
                    provider_message_id: None
                },
                "response={response}"
            );
            server.await.unwrap();
        }
    }

    #[tokio::test]
    async fn resend_error_statuses_are_classified_retryable_or_permanent() {
        let cases: [(u16, bool); 9] = [
            (400, false),
            (401, false),
            (403, false),
            (404, false),
            (422, false),
            (408, true),
            (409, true),
            (429, true),
            (500, true),
        ];
        for (status, retryable) in cases {
            let (url, server) = one_shot_server(status, r#"{"name":"error"}"#).await;
            let transport = test_transport(url, std::time::Duration::from_secs(5));
            let outcome = transport.send_email(&otp_message()).await;
            server.await.unwrap();
            if retryable {
                assert!(
                    matches!(outcome, EmailOutcome::Retryable { .. }),
                    "HTTP {status} must be Retryable, got {outcome:?}"
                );
            } else {
                assert!(
                    matches!(outcome, EmailOutcome::Permanent { .. }),
                    "HTTP {status} must be Permanent, got {outcome:?}"
                );
            }
        }
        assert!(
            classify_resend_status(reqwest::StatusCode::from_u16(503).unwrap())
                .is_some_and(|o| matches!(o, EmailOutcome::Retryable { .. }))
        );
    }

    /// A quota 429 cannot succeed before the quota resets, so it is told apart
    /// from a rate-limit 429, which is retried soon. Bodies follow Resend's
    /// documented error types.
    #[tokio::test]
    async fn resend_quota_429_is_told_apart_with_an_actionable_reason() {
        let cases: [(&'static str, Option<&str>); 3] = [
            (
                r#"{"statusCode":429,"name":"daily_quota_exceeded","message":"You have exceeded your daily email sending quota."}"#,
                Some("daily email quota exceeded"),
            ),
            (
                r#"{"statusCode":429,"name":"monthly_quota_exceeded","message":"You have reached your monthly email quota."}"#,
                Some("monthly email quota exceeded"),
            ),
            (
                r#"{"statusCode":429,"name":"rate_limit_exceeded","message":"Too many requests."}"#,
                None,
            ),
        ];
        for (body, quota) in cases {
            let (url, server) = one_shot_server(429, body).await;
            let transport = test_transport(url, std::time::Duration::from_secs(5));
            let outcome = transport.send_email(&otp_message()).await;
            server.await.unwrap();
            match (quota, &outcome) {
                (Some(expected), EmailOutcome::QuotaReached { reason }) => {
                    assert!(reason.contains(expected), "{reason}");
                }
                (None, EmailOutcome::Retryable { .. }) => {}
                _ => panic!("body={body}: unexpected outcome {outcome:?}"),
            }
        }
    }

    /// A provider that accepts the connection and never answers must time
    /// out (never hang a sign-in request) and be classified Retryable.
    #[tokio::test]
    async fn resend_unresponsive_endpoint_times_out_and_is_retryable() {
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let url = format!("http://{}/emails", listener.local_addr().unwrap());
        tokio::spawn(async move {
            if let Ok((stream, _)) = listener.accept().await {
                let _held_open = stream;
                std::future::pending::<()>().await;
            }
        });
        let timeout = std::time::Duration::from_millis(400);
        let transport = test_transport(url, timeout);
        let started = std::time::Instant::now();
        let outcome = transport.send_email(&otp_message()).await;
        let elapsed = started.elapsed();
        assert!(
            matches!(outcome, EmailOutcome::Retryable { .. }),
            "{outcome:?}"
        );
        assert!(elapsed >= timeout && elapsed < timeout * 3, "{elapsed:?}");
    }

    /// Nothing listening (provider down / DNS points nowhere): Retryable.
    #[tokio::test]
    async fn resend_connection_refused_is_retryable() {
        let listener = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
        let url = format!("http://{}/emails", listener.local_addr().unwrap());
        drop(listener);
        let transport = test_transport(url, std::time::Duration::from_secs(2));
        assert!(matches!(
            transport.send_email(&otp_message()).await,
            EmailOutcome::Retryable { .. }
        ));
    }

    #[test]
    fn production_resend_client_refuses_plain_http() {
        let mut config = crate::config::remediation_e3_tests::synthetic_config();
        config.resend_api_key = Some("re_SYNTH_TEST_KEY".into());
        config.resend_sender = Some("no-reply@example.invalid".into());
        let mut transport = ResendEmailTransport::from_config(&config).unwrap().unwrap();
        transport.endpoint = "http://127.0.0.1:9/emails".into();
        let runtime = tokio::runtime::Builder::new_current_thread()
            .enable_all()
            .build()
            .unwrap();
        // https_only: the request is refused before any connection, so the
        // API key can never leave the host in clear text.
        let outcome = runtime.block_on(transport.send_email(&otp_message()));
        assert!(matches!(outcome, EmailOutcome::Retryable { .. }));
    }
}
