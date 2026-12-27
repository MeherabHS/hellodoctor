//! A website session ends for good 6 hours after signing in (product owner,
//! 2026-12-27): every Admin session and the doctors' sessions on Doctor Web.
//! The phone apps keep their 7 days.

use super::*;
use chrono::{DateTime, Duration, Utc};
use serde_json::json;

const ADMIN: (&str, &str, &str) = ("admin", SEED_ADMIN_EMAIL, SEED_ADMIN_PASSWORD);
const DOCTOR: (&str, &str, &str) = ("doctor", SEED_DOCTOR1_EMAIL, SEED_DOCTOR1_PASSWORD);

async fn post_as(app: &axum::Router, client: &str, uri: &str, body: &Value) -> Value {
    let mut request = Request::builder()
        .method("POST")
        .uri(uri)
        .header("content-type", "application/json")
        .header("x-client-type", client)
        .body(Body::from(body.to_string()))
        .unwrap();
    request
        .extensions_mut()
        .insert(ConnectInfo(SocketAddr::from(([127, 0, 0, 1], 12345))));
    let response = app.clone().oneshot(request).await.unwrap();
    assert_eq!(response.status(), StatusCode::OK, "{client} {uri}");
    json_body(response).await["data"].clone()
}

/// Signs in from `client` and returns the refresh token.
async fn sign_in(app: &axum::Router, client: &str, account: (&str, &str, &str)) -> String {
    let (role, email, password) = account;
    let login = json!({ "email": email, "password": password });
    let step = post_as(app, client, &format!("/api/v1/auth/{role}/login"), &login).await;
    let code = json!({
        "session_token": step["session_token"],
        "otp_code": step["debug_otp_code"],
    });
    let verify = format!("/api/v1/auth/{role}/verify-otp");
    let done = post_as(app, client, &verify, &code).await;
    done["refresh_token"].as_str().unwrap().to_string()
}

/// The end of the session that is in use now, the only one not replaced.
async fn session_end(pool: &PgPool) -> DateTime<Utc> {
    sqlx::query_scalar("SELECT expires_at FROM auth_sessions WHERE rotated_at IS NULL ORDER BY created_at DESC LIMIT 1")
        .fetch_one(pool)
        .await
        .unwrap()
}

fn assert_lasts(end: DateTime<Utc>, expected: Duration) {
    let left = end - Utc::now();
    assert!(left <= expected, "{left} is longer than {expected}");
    assert!(left > expected - Duration::minutes(2), "{left}");
}

#[sqlx::test(migrations = "./migrations")]
async fn website_sessions_last_six_hours_and_phones_a_week(pool: PgPool) {
    let (app, pool, state) = test_app_and_state(pool).await;
    // An Admin has no phone app, so what the request calls itself is ignored.
    sign_in(&app, "ADMIN_WEB", ADMIN).await;
    assert_lasts(session_end(&pool).await, Duration::hours(6));
    expire_otp_delivery_cooldown(&state, ADMIN.1).await;
    sign_in(&app, "DOCTOR_FLUTTER", ADMIN).await;
    assert_lasts(session_end(&pool).await, Duration::hours(6));

    sign_in(&app, "DOCTOR_WEB", DOCTOR).await;
    assert_lasts(session_end(&pool).await, Duration::hours(6));
    expire_otp_delivery_cooldown(&state, DOCTOR.1).await;
    sign_in(&app, "DOCTOR_FLUTTER", DOCTOR).await;
    assert_lasts(session_end(&pool).await, Duration::days(7));
}

#[sqlx::test(migrations = "./migrations")]
async fn renewing_a_website_session_never_moves_its_end(pool: PgPool) {
    let (app, pool) = test_app(pool).await;
    let first = sign_in(&app, "DOCTOR_WEB", DOCTOR).await;
    let end = session_end(&pool).await;
    let renewed = post_as(
        &app,
        "DOCTOR_WEB",
        "/api/v1/auth/refresh",
        &json!({ "refresh_token": first }),
    )
    .await;
    assert_eq!(session_end(&pool).await, end);

    // Six hours later neither token opens anything, and it cannot be renewed.
    sqlx::query("UPDATE auth_sessions SET expires_at = NOW() - INTERVAL '1 second'")
        .execute(&pool)
        .await
        .unwrap();
    let access = renewed["access_token"].as_str().unwrap();
    let profile = get(&app, "/api/v1/doctor/profile", Some(access)).await;
    assert_eq!(profile.status(), StatusCode::UNAUTHORIZED);
    let again = post(
        &app,
        "/api/v1/auth/refresh",
        None,
        &json!({ "refresh_token": renewed["refresh_token"] }),
    )
    .await;
    assert_eq!(again.status(), StatusCode::UNAUTHORIZED);
}
