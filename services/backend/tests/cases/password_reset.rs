//! Phase 2: Secure Email OTP Password Recovery — end-to-end security and
//! regression tests against the real HTTP handlers, the real
//! `password_reset_requests` table, and (for a subset of tests) the real
//! `email_outbox` durable-tracking table. Every test explicitly enables
//! `password_reset_enabled` on its own `AppState` clone (the shared
//! `test_config()` default is `false`, matching production's fail-closed
//! default), so this file also proves the feature stays off unless a test
//! deliberately turns it on.
use super::*;
use async_trait::async_trait;
use hellodoctor_backend::services::email_transport::{EmailMessage, EmailOutcome, EmailTransport};
use std::sync::Mutex;

struct AlwaysSendTransport {
    sent: Mutex<Vec<(String, String)>>,
}

/// An email service that is down.
struct RefusingTransport;

#[async_trait]
impl EmailTransport for RefusingTransport {
    fn is_configured(&self) -> bool {
        true
    }
    async fn send_email(&self, _message: &EmailMessage<'_>) -> EmailOutcome {
        EmailOutcome::Permanent {
            reason: "synthetic refusal".into(),
        }
    }
}

#[async_trait]
impl EmailTransport for AlwaysSendTransport {
    fn is_configured(&self) -> bool {
        true
    }
    async fn send_email(&self, message: &EmailMessage<'_>) -> EmailOutcome {
        self.sent
            .lock()
            .unwrap()
            .push((message.recipient.to_string(), message.subject.to_string()));
        EmailOutcome::SentToProvider {
            provider_message_id: None,
        }
    }
}

fn always_send() -> std::sync::Arc<AlwaysSendTransport> {
    std::sync::Arc::new(AlwaysSendTransport {
        sent: Mutex::new(Vec::new()),
    })
}

/// Enables the feature on a per-test `AppState` clone, exactly as
/// `AppConfig::validate_public_exposure` would only ever accept in
/// development/test — never mutating the shared `test_config()` default.
fn with_password_reset_enabled(state: &mut AppState) {
    let mut cfg = (*state.config).clone();
    cfg.password_reset_enabled = true;
    state.config = std::sync::Arc::new(cfg);
}

async fn outbox_row_for(pool: &PgPool, email_type: &str, recipient: &str) -> Option<String> {
    sqlx::query_scalar(
        "SELECT delivery_status FROM email_outbox \
         WHERE email_type=$1 AND recipient_email=$2 ORDER BY created_at DESC LIMIT 1",
    )
    .bind(email_type)
    .bind(recipient)
    .fetch_optional(pool)
    .await
    .unwrap()
}

/// The code email goes out after the answer: waits until its row has `status`.
async fn code_email_is(pool: &PgPool, status: &str, recipient: &str) {
    for _ in 0..100 {
        let now = outbox_row_for(pool, "PASSWORD_RESET_OTP", recipient).await;
        if now.as_deref() == Some(status) {
            return;
        }
        tokio::time::sleep(std::time::Duration::from_millis(50)).await;
    }
    panic!("the code email to {recipient} never became {status}");
}

async fn request_reset(app: &axum::Router, email: &str) -> Value {
    let response = post(
        app,
        "/api/v1/auth/password-reset/request",
        None,
        &serde_json::json!({ "email": email }),
    )
    .await;
    assert_eq!(response.status(), StatusCode::OK);
    json_body(response).await
}

async fn verify_otp(app: &axum::Router, email: &str, otp_code: &str) -> axum::http::Response<Body> {
    post(
        app,
        "/api/v1/auth/password-reset/verify-otp",
        None,
        &serde_json::json!({ "email": email, "otp_code": otp_code }),
    )
    .await
}

async fn complete_reset(
    app: &axum::Router,
    reset_authorization: &str,
    new_password: &str,
) -> axum::http::Response<Body> {
    post(
        app,
        "/api/v1/auth/password-reset/complete",
        None,
        &serde_json::json!({
            "reset_authorization": reset_authorization,
            "new_password": new_password,
        }),
    )
    .await
}

#[sqlx::test(migrations = "./migrations")]
async fn disabled_by_default_returns_not_found(pool: PgPool) {
    // No `with_password_reset_enabled` call: proves production's fail-closed
    // default (`test_config().password_reset_enabled == false`) actually
    // blocks every step of this flow, not just the request step.
    let (_, _pool, state) = test_app_and_state(pool).await;
    let app = hellodoctor_backend::api::create_router(state);

    let response = post(
        &app,
        "/api/v1/auth/password-reset/request",
        None,
        &serde_json::json!({ "email": hellodoctor_backend::seed::SEED_DOCTOR1_EMAIL }),
    )
    .await;
    assert_eq!(response.status(), StatusCode::NOT_FOUND);

    let response = verify_otp(
        &app,
        hellodoctor_backend::seed::SEED_DOCTOR1_EMAIL,
        "000000",
    )
    .await;
    assert_eq!(response.status(), StatusCode::NOT_FOUND);

    let response = complete_reset(&app, "any-authorization", "Str0ng!NewPassw0rd").await;
    assert_eq!(response.status(), StatusCode::NOT_FOUND);
}

#[sqlx::test(migrations = "./migrations")]
async fn doctor_happy_path_changes_password_and_revokes_the_old_session(pool: PgPool) {
    let (_, pool, mut state) = test_app_and_state(pool).await;
    with_password_reset_enabled(&mut state);
    let redis = state.redis.clone();
    reset_owned_redis(&redis).await;
    let app = hellodoctor_backend::api::create_router(state);

    // Establish a real, pre-reset session so we can prove it gets revoked.
    let login = post(
        &app,
        "/api/v1/auth/doctor/login",
        None,
        &serde_json::json!({
            "email": hellodoctor_backend::seed::SEED_DOCTOR1_EMAIL,
            "password": hellodoctor_backend::seed::SEED_DOCTOR1_PASSWORD,
        }),
    )
    .await;
    let login_body = json_body(login).await;
    let verify_login = post(
        &app,
        "/api/v1/auth/doctor/verify-otp",
        None,
        &serde_json::json!({
            "session_token": login_body["data"]["session_token"].as_str().unwrap(),
            "otp_code": login_body["data"]["debug_otp_code"].as_str().unwrap(),
        }),
    )
    .await;
    let verify_login_body = json_body(verify_login).await;
    let pre_reset_access = verify_login_body["data"]["access_token"]
        .as_str()
        .unwrap()
        .to_string();
    let pre_reset_refresh = verify_login_body["data"]["refresh_token"]
        .as_str()
        .unwrap()
        .to_string();
    assert_eq!(
        get(&app, "/api/v1/doctor/profile", Some(&pre_reset_access))
            .await
            .status(),
        StatusCode::OK
    );
    let phone = post(
        &app,
        "/api/v1/notifications/devices",
        Some(&pre_reset_access),
        &serde_json::json!({"platform": "android", "push_token": "phone-before-reset"}),
    )
    .await;
    assert_eq!(phone.status(), StatusCode::CREATED);

    // Somebody with the old password waits for their emailed code.
    reset_owned_redis(&redis).await;
    let waiting = post(
        &app,
        "/api/v1/auth/doctor/login",
        None,
        &serde_json::json!({
            "email": hellodoctor_backend::seed::SEED_DOCTOR1_EMAIL,
            "password": hellodoctor_backend::seed::SEED_DOCTOR1_PASSWORD,
        }),
    )
    .await;
    let waiting = json_body(waiting).await["data"].clone();

    reset_owned_redis(&redis).await;

    let requested = request_reset(&app, hellodoctor_backend::seed::SEED_DOCTOR1_EMAIL).await;
    let code = requested["data"]["debug_otp_code"]
        .as_str()
        .expect("development + DEV_AUTH_OTP_ENABLED must echo the code back")
        .to_string();

    let verified = verify_otp(&app, hellodoctor_backend::seed::SEED_DOCTOR1_EMAIL, &code).await;
    assert_eq!(verified.status(), StatusCode::OK);
    let verified_body = json_body(verified).await;
    let authorization = verified_body["data"]["reset_authorization"]
        .as_str()
        .unwrap()
        .to_string();

    let completed = complete_reset(&app, &authorization, "Str0ng!NewPassw0rd").await;
    assert_eq!(completed.status(), StatusCode::OK);
    let phone_enabled: bool = sqlx::query_scalar(
        "SELECT enabled FROM notification_device_tokens WHERE push_token='phone-before-reset'",
    )
    .fetch_one(&pool)
    .await
    .unwrap();
    assert!(
        !phone_enabled,
        "a phone signed out by the reset gets no more pushes"
    );
    let finished = post(
        &app,
        "/api/v1/auth/doctor/verify-otp",
        None,
        &serde_json::json!({
            "session_token": waiting["session_token"],
            "otp_code": waiting["debug_otp_code"],
        }),
    )
    .await;
    assert_eq!(
        finished.status(),
        StatusCode::UNAUTHORIZED,
        "a sign-in begun with the old password ends with it"
    );
    let audited: i64 = sqlx::query_scalar(
        "SELECT count(*) FROM audit_events WHERE action='PASSWORD_RESET' AND resource_id=$1",
    )
    .bind(uid(DOCTOR1_USER_ID))
    .fetch_one(&pool)
    .await
    .unwrap();
    assert_eq!(audited, 1);

    // Old password no longer works; new password does.
    let old_login = post(
        &app,
        "/api/v1/auth/doctor/login",
        None,
        &serde_json::json!({
            "email": hellodoctor_backend::seed::SEED_DOCTOR1_EMAIL,
            "password": hellodoctor_backend::seed::SEED_DOCTOR1_PASSWORD,
        }),
    )
    .await;
    assert_eq!(old_login.status(), StatusCode::UNAUTHORIZED);

    // The real per-recipient OTP-delivery cooldown (1 per 60s) would
    // otherwise reject this login's own second-factor code send, since the
    // reset OTP sent moments ago already spent it for this recipient — the
    // same rationale `a_new_request_invalidates_the_previous_one` and the
    // reference `change_password_sends_email_and_revokes_other_sessions`
    // both document.
    reset_owned_redis(&redis).await;
    let new_login = post(
        &app,
        "/api/v1/auth/doctor/login",
        None,
        &serde_json::json!({
            "email": hellodoctor_backend::seed::SEED_DOCTOR1_EMAIL,
            "password": "Str0ng!NewPassw0rd",
        }),
    )
    .await;
    assert_eq!(new_login.status(), StatusCode::OK);

    // The session that existed before the reset is now dead everywhere.
    assert_eq!(
        get(&app, "/api/v1/doctor/profile", Some(&pre_reset_access))
            .await
            .status(),
        StatusCode::UNAUTHORIZED
    );
    let refresh_attempt = post(
        &app,
        "/api/v1/auth/refresh",
        None,
        &serde_json::json!({ "refresh_token": pre_reset_refresh }),
    )
    .await;
    assert_eq!(refresh_attempt.status(), StatusCode::UNAUTHORIZED);

    let row = outbox_row_for(
        &pool,
        "PASSWORD_CHANGED",
        hellodoctor_backend::seed::SEED_DOCTOR1_EMAIL,
    )
    .await;
    assert_eq!(row, None, "no email_transport override: PASSWORD_CHANGED is attempted but has nowhere configured to go, so no outbox row for it is expected without `always_send`");
}

#[sqlx::test(migrations = "./migrations")]
async fn patient_happy_path_via_a_freshly_registered_email_account(pool: PgPool) {
    let (_, _pool, mut state) = test_app_and_state(pool).await;
    with_password_reset_enabled(&mut state);
    let redis = state.redis.clone();
    reset_owned_redis(&redis).await;
    let app = hellodoctor_backend::api::create_router(state);

    let register = post(
        &app,
        "/api/v1/auth/patient/register",
        None,
        &serde_json::json!({
            "email": "reset.fixture.patient@example.invalid",
            "phone_number": "+254711000111",
            "password": "Str0ng!OldPassw0rd",
            "full_name": "Reset Fixture Patient",
            "date_of_birth": "1992-04-01",
            "gender": "FEMALE",
            "residential_address": "Kilimani, Nairobi",
        }),
    )
    .await;
    assert_eq!(register.status(), StatusCode::OK);
    let register_body = json_body(register).await;
    let verify_register = post(
        &app,
        "/api/v1/auth/patient/verify-otp",
        None,
        &serde_json::json!({
            "challenge_token": register_body["data"]["challenge_token"].as_str().unwrap(),
            "otp_code": register_body["data"]["debug_otp_code"].as_str().unwrap(),
            "accepted_documents": [
                {"type": "PATIENT_DATA_SHARING_CONSENT", "version": "2.2"},
                {"type": "PATIENT_TERMS", "version": "2.1"},
                {"type": "PATIENT_PRIVACY_NOTICE", "version": "2.2"},
            ],
        }),
    )
    .await;
    assert_eq!(verify_register.status(), StatusCode::OK);
    reset_owned_redis(&redis).await;

    let requested = request_reset(&app, "reset.fixture.patient@example.invalid").await;
    let code = requested["data"]["debug_otp_code"]
        .as_str()
        .unwrap()
        .to_string();
    let verified = verify_otp(&app, "reset.fixture.patient@example.invalid", &code).await;
    assert_eq!(verified.status(), StatusCode::OK);
    let authorization = json_body(verified).await["data"]["reset_authorization"]
        .as_str()
        .unwrap()
        .to_string();
    assert_eq!(
        complete_reset(&app, &authorization, "Str0ng!NewPassw0rd")
            .await
            .status(),
        StatusCode::OK
    );

    let old_login = post(
        &app,
        "/api/v1/auth/patient/login",
        None,
        &serde_json::json!({
            "email": "reset.fixture.patient@example.invalid",
            "password": "Str0ng!OldPassw0rd",
        }),
    )
    .await;
    assert_eq!(old_login.status(), StatusCode::UNAUTHORIZED);

    // Same shared per-recipient OTP-delivery cooldown as
    // `doctor_happy_path_changes_password_and_revokes_the_old_session` —
    // the reset OTP just sent already spent it for this recipient.
    reset_owned_redis(&redis).await;
    let new_login = post(
        &app,
        "/api/v1/auth/patient/login",
        None,
        &serde_json::json!({
            "email": "reset.fixture.patient@example.invalid",
            "password": "Str0ng!NewPassw0rd",
        }),
    )
    .await;
    assert_eq!(new_login.status(), StatusCode::OK);
}

/// Admins can reset their own password too (product owner, 2026-11-14),
/// through the same anti-enumeration OTP flow: the old password stops
/// working, the new one signs in, and the response for an Admin looks like
/// the response for any other request.
#[sqlx::test(migrations = "./migrations")]
async fn admin_can_reset_password_through_the_same_protected_flow(pool: PgPool) {
    let (_, _pool, mut state) = test_app_and_state(pool).await;
    with_password_reset_enabled(&mut state);
    let redis = state.redis.clone();
    reset_owned_redis(&redis).await;
    let app = hellodoctor_backend::api::create_router(state);
    let email = hellodoctor_backend::seed::SEED_ADMIN_EMAIL;

    let requested = request_reset(&app, email).await;
    reset_owned_redis(&redis).await;
    let nonexistent = request_reset(&app, "no-such-account@example.invalid").await;
    assert_eq!(
        requested["data"]["message"], nonexistent["data"]["message"],
        "same generic message"
    );

    let code = requested["data"]["debug_otp_code"]
        .as_str()
        .expect("development code")
        .to_string();
    let verified = verify_otp(&app, email, &code).await;
    assert_eq!(verified.status(), StatusCode::OK);
    let authorization = json_body(verified).await["data"]["reset_authorization"]
        .as_str()
        .unwrap()
        .to_string();
    assert_eq!(
        complete_reset(&app, &authorization, "Adm1n!NewPassw0rd")
            .await
            .status(),
        StatusCode::OK
    );
    assert_eq!(
        complete_reset(&app, &authorization, "Adm1n!OtherPassw0rd")
            .await
            .status(),
        StatusCode::UNAUTHORIZED,
        "single use"
    );

    reset_owned_redis(&redis).await;
    let old_login = post(
        &app,
        "/api/v1/auth/admin/login",
        None,
        &serde_json::json!({
            "email": email, "password": hellodoctor_backend::seed::SEED_ADMIN_PASSWORD,
        }),
    )
    .await;
    assert_eq!(old_login.status(), StatusCode::UNAUTHORIZED);
    reset_owned_redis(&redis).await;
    let new_login = post(
        &app,
        "/api/v1/auth/admin/login",
        None,
        &serde_json::json!({
            "email": email, "password": "Adm1n!NewPassw0rd",
        }),
    )
    .await;
    assert_eq!(new_login.status(), StatusCode::OK);
}

#[sqlx::test(migrations = "./migrations")]
async fn wrong_otp_code_is_rejected_and_grants_no_authorization(pool: PgPool) {
    let (_, _pool, mut state) = test_app_and_state(pool).await;
    with_password_reset_enabled(&mut state);
    reset_owned_redis(&state.redis.clone()).await;
    let app = hellodoctor_backend::api::create_router(state);

    request_reset(&app, hellodoctor_backend::seed::SEED_DOCTOR1_EMAIL).await;
    let response = verify_otp(
        &app,
        hellodoctor_backend::seed::SEED_DOCTOR1_EMAIL,
        "000000",
    )
    .await;
    assert_eq!(response.status(), StatusCode::UNAUTHORIZED);
}

#[sqlx::test(migrations = "./migrations")]
async fn otp_cannot_be_reused_after_a_successful_verification(pool: PgPool) {
    let (_, _pool, mut state) = test_app_and_state(pool).await;
    with_password_reset_enabled(&mut state);
    reset_owned_redis(&state.redis.clone()).await;
    let app = hellodoctor_backend::api::create_router(state);

    let requested = request_reset(&app, hellodoctor_backend::seed::SEED_DOCTOR1_EMAIL).await;
    let code = requested["data"]["debug_otp_code"]
        .as_str()
        .unwrap()
        .to_string();

    let first = verify_otp(&app, hellodoctor_backend::seed::SEED_DOCTOR1_EMAIL, &code).await;
    assert_eq!(first.status(), StatusCode::OK);

    let replay = verify_otp(&app, hellodoctor_backend::seed::SEED_DOCTOR1_EMAIL, &code).await;
    assert_eq!(
        replay.status(),
        StatusCode::UNAUTHORIZED,
        "an already-verified request must not accept the OTP a second time"
    );
}

#[sqlx::test(migrations = "./migrations")]
async fn too_many_wrong_attempts_locks_out_the_request_even_for_the_correct_code(pool: PgPool) {
    let (_, _pool, mut state) = test_app_and_state(pool).await;
    with_password_reset_enabled(&mut state);
    reset_owned_redis(&state.redis.clone()).await;
    let app = hellodoctor_backend::api::create_router(state);

    let requested = request_reset(&app, hellodoctor_backend::seed::SEED_DOCTOR1_EMAIL).await;
    let code = requested["data"]["debug_otp_code"]
        .as_str()
        .unwrap()
        .to_string();

    for _ in 0..5 {
        let response = verify_otp(
            &app,
            hellodoctor_backend::seed::SEED_DOCTOR1_EMAIL,
            "000000",
        )
        .await;
        assert_eq!(response.status(), StatusCode::UNAUTHORIZED);
    }
    // By now the shared account-level brute-force jail (`ip_jail`,
    // independent of and in addition to this request's own 5-attempt
    // ceiling) has also tripped from the same 5 wrong attempts, so the
    // correct code is rejected at that earlier layer (the lock) rather than
    // reaching this request's own exhausted-attempts check (401) — either
    // way, the correct code must never succeed here.
    let final_attempt =
        verify_otp(&app, hellodoctor_backend::seed::SEED_DOCTOR1_EMAIL, &code).await;
    assert_eq!(
        locked_for(final_attempt).await,
        "ACCOUNT_LOCKED",
        "the correct code must still be rejected once max_attempts is exhausted"
    );
}

/// Five wrong passwords lock the account. Whoever then sets a new password
/// with an emailed code signs in with it at once, not 15 minutes later. The
/// old password stays useless and another account stays locked.
#[sqlx::test(migrations = "./migrations")]
async fn a_new_password_ends_the_lock_of_its_account(pool: PgPool) {
    use hellodoctor_backend::{crypto, ip_jail, seed, short_memory::SIGN_IN_MEMORY};
    let (_, _pool, mut state) = test_app_and_state(pool).await;
    with_password_reset_enabled(&mut state);
    let redis = state.redis.clone();
    reset_owned_redis(&redis).await;
    let app = hellodoctor_backend::api::create_router(state);
    let email = seed::SEED_DOCTOR1_EMAIL;
    let (old, new) = (seed::SEED_DOCTOR1_PASSWORD, "Str0ng!NewPassw0rd");
    let sign_in = |surface: &'static str, password: &'static str| {
        let app = app.clone();
        async move {
            let path = format!("/api/v1/auth/{surface}/login");
            let body = serde_json::json!({ "email": email, "password": password });
            post(&app, &path, None, &body).await
        }
    };
    let (ip, other) = ("203.0.113.78", "care:somebody-else@example.test");
    for _ in 0..5 {
        let wrong = sign_in("care", "wrong-password").await;
        assert_eq!(wrong.status(), StatusCode::UNAUTHORIZED);
        ip_jail::record_failure(&redis, ip, other).await.unwrap();
    }
    let locked = sign_in("care", old).await;
    assert_eq!(locked_for(locked).await, "ACCOUNT_LOCKED");

    let requested = request_reset(&app, email).await;
    let code = requested["data"]["debug_otp_code"].as_str().unwrap();
    let verified = json_body(verify_otp(&app, email, code).await).await;
    let authorization = verified["data"]["reset_authorization"].as_str().unwrap();
    // The emailed code alone opens nothing.
    let locked = sign_in("care", old).await;
    assert_eq!(locked_for(locked).await, "ACCOUNT_LOCKED");
    let done = complete_reset(&app, authorization, new).await;
    assert_eq!(done.status(), StatusCode::OK);

    let cooldown = crypto::hash_code(email);
    let cooldown = format!("ratelimit:otp-delivery:cooldown:{cooldown}");
    for surface in ["care", "doctor"] {
        let wrong = sign_in(surface, old).await;
        assert_eq!(wrong.status(), StatusCode::UNAUTHORIZED, "{surface}");
        // One emailed code a minute: as if that minute had passed.
        redis.forget(&cooldown, SIGN_IN_MEMORY).await.unwrap();
        let right = sign_in(surface, new).await;
        assert_eq!(right.status(), StatusCode::OK, "{surface}");
    }
    assert!(ip_jail::is_account_jailed(&redis, other).await.unwrap());
}

#[sqlx::test(migrations = "./migrations")]
async fn reset_authorization_cannot_be_reused_after_completion(pool: PgPool) {
    let (_, _pool, mut state) = test_app_and_state(pool).await;
    with_password_reset_enabled(&mut state);
    reset_owned_redis(&state.redis.clone()).await;
    let app = hellodoctor_backend::api::create_router(state);

    let requested = request_reset(&app, hellodoctor_backend::seed::SEED_DOCTOR1_EMAIL).await;
    let code = requested["data"]["debug_otp_code"]
        .as_str()
        .unwrap()
        .to_string();
    let verified = verify_otp(&app, hellodoctor_backend::seed::SEED_DOCTOR1_EMAIL, &code).await;
    let authorization = json_body(verified).await["data"]["reset_authorization"]
        .as_str()
        .unwrap()
        .to_string();

    assert_eq!(
        complete_reset(&app, &authorization, "Str0ng!FirstPassw0rd")
            .await
            .status(),
        StatusCode::OK
    );
    let replay = complete_reset(&app, &authorization, "Str0ng!SecondPassw0rd").await;
    assert_eq!(replay.status(), StatusCode::UNAUTHORIZED);
}

/// The answer got lost and the person taps again: the password is set, so
/// that is the answer. Nothing happens twice, and only for a few minutes.
#[sqlx::test(migrations = "./migrations")]
async fn the_same_completion_again_is_answered_as_done(pool: PgPool) {
    let (_, pool, mut state) = test_app_and_state(pool).await;
    with_password_reset_enabled(&mut state);
    let redis = state.redis.clone();
    reset_owned_redis(&redis).await;
    let app = hellodoctor_backend::api::create_router(state);
    let email = hellodoctor_backend::seed::SEED_DOCTOR1_EMAIL;
    let requested = request_reset(&app, email).await;
    let code = requested["data"]["debug_otp_code"].as_str().unwrap();
    let verified = json_body(verify_otp(&app, email, code).await).await;
    let authorization = verified["data"]["reset_authorization"].as_str().unwrap();

    let send = |password: &'static str| {
        let app = app.clone();
        async move { complete_reset(&app, authorization, password).await.status() }
    };
    assert_eq!(send("Str0ng!FirstPassw0rd").await, StatusCode::OK);
    assert_eq!(send("Str0ng!FirstPassw0rd").await, StatusCode::OK);
    assert_eq!(send("Str0ng!OtherPassw0rd").await, StatusCode::UNAUTHORIZED);
    let resets: i64 =
        sqlx::query_scalar("SELECT COUNT(*) FROM audit_events WHERE action='PASSWORD_RESET'")
            .fetch_one(&pool)
            .await
            .unwrap();
    assert_eq!(resets, 1);

    reset_owned_redis(&redis).await;
    assert_eq!(send("Str0ng!FirstPassw0rd").await, StatusCode::UNAUTHORIZED);
}

/// EC-22 (edge cases 2027-01-01): the same for the code before it. Only the
/// very same check may be repeated, and it replaces the lost authorization.
#[sqlx::test(migrations = "./migrations")]
async fn the_same_code_check_again_is_answered_again(pool: PgPool) {
    let (_, _pool, mut state) = test_app_and_state(pool).await;
    with_password_reset_enabled(&mut state);
    reset_owned_redis(&state.redis.clone()).await;
    let app = hellodoctor_backend::api::create_router(state);
    let email = hellodoctor_backend::seed::SEED_DOCTOR1_EMAIL;
    let requested = request_reset(&app, email).await;
    let code = requested["data"]["debug_otp_code"].as_str().unwrap();
    let check = |attempt: &'static str| {
        let (app, body) = (
            app.clone(),
            serde_json::json!({ "email": email, "otp_code": code }),
        );
        async move {
            post_idem(
                &app,
                "/api/v1/auth/password-reset/verify-otp",
                None,
                &body,
                attempt,
            )
            .await
        }
    };
    let lost = check("0123456789abcdef-mine").await;
    assert_eq!(lost.status(), StatusCode::OK);
    let lost = json_body(lost).await["data"]["reset_authorization"].clone();

    let other = check("0123456789abcdef-other").await;
    assert_eq!(other.status(), StatusCode::UNAUTHORIZED);
    let plain = verify_otp(&app, email, code).await;
    assert_eq!(plain.status(), StatusCode::UNAUTHORIZED);

    let again = check("0123456789abcdef-mine").await;
    assert_eq!(again.status(), StatusCode::OK);
    let again = json_body(again).await["data"]["reset_authorization"].clone();
    let password = "Str0ng!AgainPassw0rd";
    let old = complete_reset(&app, lost.as_str().unwrap(), password).await;
    assert_eq!(old.status(), StatusCode::UNAUTHORIZED);
    let new = complete_reset(&app, again.as_str().unwrap(), password).await;
    assert_eq!(new.status(), StatusCode::OK);
}

#[sqlx::test(migrations = "./migrations")]
async fn expired_otp_is_rejected(pool: PgPool) {
    let (_, pool, mut state) = test_app_and_state(pool).await;
    with_password_reset_enabled(&mut state);
    reset_owned_redis(&state.redis.clone()).await;
    let app = hellodoctor_backend::api::create_router(state);

    let requested = request_reset(&app, hellodoctor_backend::seed::SEED_DOCTOR1_EMAIL).await;
    let code = requested["data"]["debug_otp_code"]
        .as_str()
        .unwrap()
        .to_string();

    sqlx::query(
        "UPDATE password_reset_requests SET otp_expires_at = NOW() - INTERVAL '1 minute' \
         WHERE user_id = $1",
    )
    .bind(uid(hellodoctor_backend::seed::DOCTOR1_USER_ID))
    .execute(&pool)
    .await
    .unwrap();

    let response = verify_otp(&app, hellodoctor_backend::seed::SEED_DOCTOR1_EMAIL, &code).await;
    assert_eq!(response.status(), StatusCode::UNAUTHORIZED);
}

#[sqlx::test(migrations = "./migrations")]
async fn a_new_request_invalidates_the_previous_one(pool: PgPool) {
    let (_, _pool, mut state) = test_app_and_state(pool).await;
    with_password_reset_enabled(&mut state);
    let redis = state.redis.clone();
    reset_owned_redis(&redis).await;
    let app = hellodoctor_backend::api::create_router(state);

    let first = request_reset(&app, hellodoctor_backend::seed::SEED_DOCTOR1_EMAIL).await;
    let first_code = first["data"]["debug_otp_code"]
        .as_str()
        .unwrap()
        .to_string();
    // The real per-recipient OTP-delivery cooldown (1 per 60s) would
    // otherwise reject this second request for the same account within the
    // same test — correct production behavior, not something to bypass via
    // a code change (see the identical rationale in
    // `transactional_email_triggers.rs::change_password_sends_email_and_revokes_other_sessions`).
    reset_owned_redis(&redis).await;
    let second = request_reset(&app, hellodoctor_backend::seed::SEED_DOCTOR1_EMAIL).await;
    let second_code = second["data"]["debug_otp_code"]
        .as_str()
        .unwrap()
        .to_string();
    assert_ne!(first_code, second_code);

    let stale_attempt = verify_otp(
        &app,
        hellodoctor_backend::seed::SEED_DOCTOR1_EMAIL,
        &first_code,
    )
    .await;
    assert_eq!(stale_attempt.status(), StatusCode::UNAUTHORIZED);

    let fresh_attempt = verify_otp(
        &app,
        hellodoctor_backend::seed::SEED_DOCTOR1_EMAIL,
        &second_code,
    )
    .await;
    assert_eq!(fresh_attempt.status(), StatusCode::OK);
}

#[sqlx::test(migrations = "./migrations")]
async fn weak_new_password_is_rejected_at_the_complete_step(pool: PgPool) {
    let (_, _pool, mut state) = test_app_and_state(pool).await;
    with_password_reset_enabled(&mut state);
    reset_owned_redis(&state.redis.clone()).await;
    let app = hellodoctor_backend::api::create_router(state);

    let requested = request_reset(&app, hellodoctor_backend::seed::SEED_DOCTOR1_EMAIL).await;
    let code = requested["data"]["debug_otp_code"]
        .as_str()
        .unwrap()
        .to_string();
    let verified = verify_otp(&app, hellodoctor_backend::seed::SEED_DOCTOR1_EMAIL, &code).await;
    let authorization = json_body(verified).await["data"]["reset_authorization"]
        .as_str()
        .unwrap()
        .to_string();

    let response = complete_reset(&app, &authorization, "weak").await;
    assert_eq!(response.status(), StatusCode::UNPROCESSABLE_ENTITY);
}

/// Forces the real send path (no `DEV_AUTH_OTP_ENABLED` bypass), proving the
/// branded template actually reaches `email_outbox` as
/// `PASSWORD_RESET_OTP`/`SENT_TO_PROVIDER` — not just that the dev shortcut
/// makes the HTTP flow pass.
#[sqlx::test(migrations = "./migrations")]
async fn reset_otp_and_completion_emails_travel_through_the_real_outbox(pool: PgPool) {
    let (_, pool, mut state) = test_app_and_state(pool).await;
    with_password_reset_enabled(&mut state);
    reset_owned_redis(&state.redis.clone()).await;
    let mut cfg = (*state.config).clone();
    cfg.dev_auth_otp_enabled = false;
    state.config = std::sync::Arc::new(cfg);
    state.email_transport = always_send();
    let app = hellodoctor_backend::api::create_router(state);

    let requested = request_reset(&app, hellodoctor_backend::seed::SEED_DOCTOR1_EMAIL).await;
    assert!(
        requested["data"]["debug_otp_code"].is_null(),
        "with the dev bypass off, no debug code should be echoed back"
    );
    let doctor = hellodoctor_backend::seed::SEED_DOCTOR1_EMAIL;
    code_email_is(&pool, "SENT_TO_PROVIDER", doctor).await;

    // Pull the real code back out of the hashed challenge row is not
    // possible (by design); instead confirm the full completion path still
    // emits PASSWORD_CHANGED once we drive it via the known seed password
    // and a freshly reset one, using the service directly to obtain the
    // plaintext code the way a real recipient would read it from email.
    let code = hellodoctor_backend::crypto::generate_numeric_code(6);
    sqlx::query("UPDATE password_reset_requests SET code_hash = $2 WHERE user_id = $1")
        .bind(uid(hellodoctor_backend::seed::DOCTOR1_USER_ID))
        .bind(hellodoctor_backend::crypto::hash_code(&code))
        .execute(&pool)
        .await
        .unwrap();

    let verified = verify_otp(&app, hellodoctor_backend::seed::SEED_DOCTOR1_EMAIL, &code).await;
    assert_eq!(verified.status(), StatusCode::OK);
    let authorization = json_body(verified).await["data"]["reset_authorization"]
        .as_str()
        .unwrap()
        .to_string();
    assert_eq!(
        complete_reset(&app, &authorization, "Str0ng!NewPassw0rd")
            .await
            .status(),
        StatusCode::OK
    );

    let changed_row = outbox_row_for(
        &pool,
        "PASSWORD_CHANGED",
        hellodoctor_backend::seed::SEED_DOCTOR1_EMAIL,
    )
    .await;
    assert_eq!(changed_row.as_deref(), Some("SENT_TO_PROVIDER"));
}

/// With or without an account, and whatever happens to the code: every step
/// answers an address the same way.
#[sqlx::test(migrations = "./migrations")]
async fn a_reset_does_not_say_who_has_an_account(pool: PgPool) {
    let (_, pool, mut state) = test_app_and_state(pool).await;
    with_password_reset_enabled(&mut state);
    reset_owned_redis(&state.redis.clone()).await;
    let mut cfg = (*state.config).clone();
    cfg.dev_auth_otp_enabled = false;
    state.config = std::sync::Arc::new(cfg);
    state.email_transport = std::sync::Arc::new(RefusingTransport);
    let app = hellodoctor_backend::api::create_router(state);
    let known = hellodoctor_backend::seed::SEED_DOCTOR1_EMAIL;
    let unknown = "no.account@example.test";

    // Even while the email service is down.
    let answer = request_reset(&app, unknown).await;
    assert_eq!(request_reset(&app, known).await, answer);
    code_email_is(&pool, "FAILED", known).await;
    assert_eq!(
        outbox_row_for(&pool, "PASSWORD_RESET_OTP", unknown).await,
        None
    );

    // A wrong code, an expired one and one tried too often.
    let guess = |email: &'static str| {
        let app = app.clone();
        async move {
            let refused = verify_otp(&app, email, "000000").await;
            (refused.status(), json_body(refused).await["error"].clone())
        }
    };
    let answer = guess(unknown).await;
    assert_eq!(answer.0, StatusCode::UNAUTHORIZED);
    for state_of_code in [
        "attempt_count = 0",
        "otp_expires_at = NOW() - INTERVAL '1 minute'",
        "attempt_count = max_attempts",
    ] {
        let doctor = uid(hellodoctor_backend::seed::DOCTOR1_USER_ID);
        sqlx::query("DELETE FROM password_reset_requests WHERE user_id = $1")
            .bind(doctor)
            .execute(&pool)
            .await
            .unwrap();
        sqlx::query(
            "INSERT INTO password_reset_requests (token, user_id, code_hash, otp_expires_at, created_at) \
             VALUES ($1, $2, $3, NOW() + INTERVAL '5 minutes', NOW())",
        )
        .bind(Uuid::new_v4().to_string())
        .bind(doctor)
        .bind(hellodoctor_backend::crypto::hash_code("482913"))
        .execute(&pool)
        .await
        .unwrap();
        sqlx::query(&format!(
            "UPDATE password_reset_requests SET {state_of_code} WHERE user_id = $1"
        ))
        .bind(doctor)
        .execute(&pool)
        .await
        .unwrap();
        assert_eq!(guess(known).await, answer, "{state_of_code}");
    }
}

/// Atomicity regression: `request_reset`'s own invalidate-then-insert
/// (two separate statements, not one transaction) is supposed to guarantee
/// at most one live `password_reset_requests` row per user, but a race
/// between two concurrent `request_reset` calls for the same account could
/// in principle leave a second, stray row behind. `complete_reset` must
/// invalidate every outstanding row for the account inside its own
/// transaction — not just the one its authorization matched — so a stray
/// row never survives a completed reset. This directly exercises the fix
/// in `PasswordResetService::complete_reset` (password update + reset
/// authorization consumption + session revocation + invalidation of other
/// outstanding recovery challenges, all inside one `tx`).
#[sqlx::test(migrations = "./migrations")]
async fn completing_a_reset_invalidates_every_outstanding_request_row_for_the_account(
    pool: PgPool,
) {
    let (_, pool, mut state) = test_app_and_state(pool).await;
    with_password_reset_enabled(&mut state);
    reset_owned_redis(&state.redis.clone()).await;
    let app = hellodoctor_backend::api::create_router(state);

    let requested = request_reset(&app, hellodoctor_backend::seed::SEED_DOCTOR1_EMAIL).await;
    let code = requested["data"]["debug_otp_code"]
        .as_str()
        .unwrap()
        .to_string();
    let verified = verify_otp(&app, hellodoctor_backend::seed::SEED_DOCTOR1_EMAIL, &code).await;
    let authorization = json_body(verified).await["data"]["reset_authorization"]
        .as_str()
        .unwrap()
        .to_string();

    // A second row for the same account can no longer even be created — the
    // `password_reset_requests_user_id_unique` constraint
    // (migrations/20261208000001) now enforces "at most one live reset flow
    // per user" at the database level, closing the issuance race this test
    // originally simulated by directly inserting a stray row here. Proving
    // the constraint itself fires is the stronger, still-relevant half of
    // this test's original intent.
    let direct_insert_result = sqlx::query(
        "INSERT INTO password_reset_requests (token, user_id, code_hash, otp_expires_at, created_at) \
         VALUES ($1, $2, $3, NOW() + INTERVAL '5 minutes', NOW())",
    )
    .bind(Uuid::new_v4().to_string())
    .bind(uid(hellodoctor_backend::seed::DOCTOR1_USER_ID))
    .bind(hellodoctor_backend::crypto::hash_code("999999"))
    .execute(&pool)
    .await;
    assert!(
        direct_insert_result.is_err(),
        "a second row for the same user_id must be rejected by the unique constraint"
    );

    assert_eq!(
        complete_reset(&app, &authorization, "Str0ng!NewPassw0rd")
            .await
            .status(),
        StatusCode::OK
    );

    let remaining_after: i64 =
        sqlx::query_scalar("SELECT COUNT(*) FROM password_reset_requests WHERE user_id = $1")
            .bind(uid(hellodoctor_backend::seed::DOCTOR1_USER_ID))
            .fetch_one(&pool)
            .await
            .unwrap();
    assert_eq!(
        remaining_after, 0,
        "completion must invalidate every outstanding recovery challenge for the account"
    );
}

/// The issuance-race fix itself, isolated from the (separate, unrelated,
/// already-correct) per-recipient OTP-delivery rate limiter: two genuinely
/// concurrent calls to `password_reset_repo::upsert_for_user` for the same
/// user_id — the exact statement `request_reset` now uses instead of its
/// old separate invalidate-then-insert — must never leave two live rows
/// behind and must never surface the unique constraint as a raw error to
/// either caller. Calling the repo function directly (bypassing
/// `PasswordResetService::request_reset` and its HTTP handler) tests
/// precisely this fix rather than conflating it with rate-limiting, which
/// would otherwise make one of two truly concurrent HTTP calls for the same
/// recipient legitimately 429 regardless of this fix (see
/// `a_new_request_invalidates_the_previous_one`'s identical rationale for
/// why this codebase's tests already treat that cooldown as a separate
/// concern to reset around, not bypass).
#[sqlx::test(migrations = "./migrations")]
async fn concurrent_upserts_for_the_same_account_never_leave_two_live_rows(pool: PgPool) {
    let (_, pool, state) = test_app_and_state(pool).await;
    let user_id = hellodoctor_backend::domain::ids::UserId::from(uid(
        hellodoctor_backend::seed::DOCTOR1_USER_ID,
    ));

    let pool_a = state.auth_db.clone();
    let pool_b = state.auth_db.clone();
    let token_a = Uuid::new_v4().to_string();
    let token_b = Uuid::new_v4().to_string();
    let hash_a = hellodoctor_backend::crypto::hash_code("111111");
    let hash_b = hellodoctor_backend::crypto::hash_code("222222");
    let expires_at = Utc::now() + Duration::seconds(300);
    let (result_a, result_b) = tokio::join!(
        hellodoctor_backend::repository::password_reset_repo::upsert_for_user(
            &pool_a, &token_a, user_id, &hash_a, expires_at,
        ),
        hellodoctor_backend::repository::password_reset_repo::upsert_for_user(
            &pool_b, &token_b, user_id, &hash_b, expires_at,
        ),
    );
    assert!(result_a.is_ok(), "{result_a:?}");
    assert!(result_b.is_ok(), "{result_b:?}");

    let remaining: i64 =
        sqlx::query_scalar("SELECT COUNT(*) FROM password_reset_requests WHERE user_id = $1")
            .bind(user_id)
            .fetch_one(&pool)
            .await
            .unwrap();
    assert_eq!(
        remaining, 1,
        "two concurrent upserts for the same account must leave exactly one live row, never two"
    );
}

/// Concurrency/rollback regression: two requests racing to complete the
/// *same* authorization must not both succeed and must not corrupt state —
/// `find_by_authorization_hash_for_update`'s `FOR UPDATE` row lock should
/// serialize them so exactly one wins (deletes the row, updates the
/// password, revokes sessions, all inside one transaction) and the other
/// sees the row already gone (same "invalid or expired" response as any
/// other replay), never a partial or double application of either change.
#[sqlx::test(migrations = "./migrations")]
async fn concurrent_completions_of_the_same_authorization_only_one_succeeds(pool: PgPool) {
    let (_, pool, mut state) = test_app_and_state(pool).await;
    with_password_reset_enabled(&mut state);
    let redis = state.redis.clone();
    reset_owned_redis(&redis).await;
    let app = hellodoctor_backend::api::create_router(state);

    let requested = request_reset(&app, hellodoctor_backend::seed::SEED_DOCTOR1_EMAIL).await;
    let code = requested["data"]["debug_otp_code"]
        .as_str()
        .unwrap()
        .to_string();
    let verified = verify_otp(&app, hellodoctor_backend::seed::SEED_DOCTOR1_EMAIL, &code).await;
    let authorization = json_body(verified).await["data"]["reset_authorization"]
        .as_str()
        .unwrap()
        .to_string();

    let auth_a = authorization.clone();
    let auth_b = authorization.clone();
    let (status_a, status_b) = tokio::join!(
        async {
            complete_reset(&app, &auth_a, "Str0ng!RaceWinnerPassw0rd")
                .await
                .status()
        },
        async {
            complete_reset(&app, &auth_b, "Str0ng!RaceLoserPassw0rd")
                .await
                .status()
        },
    );

    let statuses = [status_a, status_b];
    assert_eq!(
        statuses.iter().filter(|s| **s == StatusCode::OK).count(),
        1,
        "exactly one of two concurrent completions of the same authorization must succeed: {statuses:?}"
    );
    assert_eq!(
        statuses
            .iter()
            .filter(|s| **s == StatusCode::UNAUTHORIZED)
            .count(),
        1,
        "the loser must be cleanly rejected, never silently ignored or double-applied: {statuses:?}"
    );

    // No stray row survives either outcome.
    let remaining: i64 =
        sqlx::query_scalar("SELECT COUNT(*) FROM password_reset_requests WHERE user_id = $1")
            .bind(uid(hellodoctor_backend::seed::DOCTOR1_USER_ID))
            .fetch_one(&pool)
            .await
            .unwrap();
    assert_eq!(remaining, 0);

    // Exactly one of the two candidate passwords now works, proving the
    // winner's password update, not some mix of both, is what committed.
    // Each successful-password login attempt spends the same shared
    // per-recipient OTP-delivery cooldown the reset flow itself used (see
    // `a_new_request_invalidates_the_previous_one`'s identical rationale),
    // so Redis must be reset immediately before each one.
    async fn try_login(
        app: &axum::Router,
        redis: &deadpool_redis::Pool,
        password: &str,
    ) -> StatusCode {
        reset_owned_redis(redis).await;
        post(
            app,
            "/api/v1/auth/doctor/login",
            None,
            &serde_json::json!({
                "email": hellodoctor_backend::seed::SEED_DOCTOR1_EMAIL,
                "password": password,
            }),
        )
        .await
        .status()
    }
    let winner_login = try_login(&app, &redis, "Str0ng!RaceWinnerPassw0rd").await;
    let loser_login = try_login(&app, &redis, "Str0ng!RaceLoserPassw0rd").await;
    let successes = [winner_login, loser_login]
        .iter()
        .filter(|s| **s == StatusCode::OK)
        .count();
    assert_eq!(
        successes, 1,
        "exactly one of the two candidate passwords must now be the account's real password"
    );
}
