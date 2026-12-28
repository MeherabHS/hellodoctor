//! Many people share one mobile-carrier address. Failed sign-ins from it may
//! slow the next sign-ins down, but must never cut off the people behind it
//! (product owner, 2026-12-28).
use super::*;
use hellodoctor_backend::ip_jail;

fn redis() -> deadpool_redis::Pool {
    deadpool_redis::Config::from_url(&test_config().redis_url)
        .create_pool(Some(deadpool_redis::Runtime::Tokio1))
        .unwrap()
}

/// A carrier address (100.64.0.0/10) no other test uses.
fn carrier_address() -> [u8; 4] {
    let mut rng = rand::thread_rng();
    [100, rng.gen_range(64..128), rng.gen(), rng.gen()]
}

fn text(address: [u8; 4]) -> String {
    std::net::Ipv4Addr::from(address).to_string()
}

async fn fail_against(redis: &deadpool_redis::Pool, ip: &str, accounts: std::ops::Range<u32>) {
    for i in accounts {
        ip_jail::record_failure(redis, ip, &format!("patient:{ip}-{i}@example.test"))
            .await
            .unwrap();
    }
}

async fn seconds_left(redis: &deadpool_redis::Pool, key: &str) -> i64 {
    let mut conn = redis.get().await.unwrap();
    deadpool_redis::redis::cmd("TTL")
        .arg(key)
        .query_async(&mut conn)
        .await
        .unwrap()
}

async fn shorten(redis: &deadpool_redis::Pool, key: &str, seconds: i64) {
    let mut conn = redis.get().await.unwrap();
    let _: i64 = deadpool_redis::redis::cmd("EXPIRE")
        .arg(key)
        .arg(seconds)
        .query_async(&mut conn)
        .await
        .unwrap();
}

async fn from(
    app: &axum::Router,
    address: [u8; 4],
    method: &str,
    uri: &str,
    token: Option<&str>,
    body: Option<&Value>,
) -> axum::http::Response<Body> {
    let mut request = Request::builder()
        .method(method)
        .uri(uri)
        .header("content-type", "application/json");
    if let Some(token) = token {
        request = request.header("authorization", format!("Bearer {token}"));
    }
    let mut request = request
        .body(body.map_or_else(Body::empty, |body| Body::from(body.to_string())))
        .unwrap();
    request
        .extensions_mut()
        .insert(ConnectInfo(SocketAddr::from((address, 40000))));
    app.clone().oneshot(request).await.unwrap()
}

#[sqlx::test(migrations = "./migrations")]
async fn a_flagged_network_slows_sign_in_and_nothing_else(pool: PgPool) {
    let (app, pool) = test_app(pool).await;
    give_seed_patient_email_credentials(&pool).await;
    let redis = redis();
    let address = carrier_address();
    let ip = text(address);
    fail_against(&redis, &ip, 0..20).await;
    assert!(ip_jail::is_ip_jailed(&redis, &ip).await.unwrap());

    // Someone already signed in behind the same address notices nothing.
    let token = make_token(uid(PATIENT_USER_ID), "PATIENT");
    let profile = "/api/v1/patients/me";
    for _ in 0..3 {
        let response = from(&app, address, "GET", profile, Some(&token), None).await;
        assert_eq!(response.status(), StatusCode::OK);
    }

    // Someone with the right password still gets in.
    let login = "/api/v1/auth/patient/login";
    let right = serde_json::json!({
        "email": SEED_PATIENT_TEST_EMAIL, "password": SEED_PATIENT_TEST_PASSWORD
    });
    let response = from(&app, address, "POST", login, None, Some(&right)).await;
    assert_eq!(response.status(), StatusCode::OK);

    // Scanning runs into the per-minute allowance (one was used above).
    for _ in 1..ip_jail::FLAGGED_NETWORK_ATTEMPTS_PER_MIN {
        ip_jail::check_network(&redis, &ip).await.unwrap();
    }
    let guess =
        serde_json::json!({"email": "someone.else@example.test", "password": "Guess-1234!"});
    let response = from(&app, address, "POST", login, None, Some(&guess)).await;
    assert_eq!(response.status(), StatusCode::TOO_MANY_REQUESTS);
    let body = json_body(response).await;
    assert_eq!(body["error"]["code"], "RATE_LIMIT_EXCEEDED");
    assert!(body["error"]["message"]
        .as_str()
        .unwrap()
        .contains("wait a minute"));
    let wait = seconds_left(&redis, &format!("ratelimit:login-flagged:{ip}")).await;
    assert!((1..=60).contains(&wait), "the wait is {wait} s");

    // Even then, the signed-in person goes on, and other networks sign in.
    let response = from(&app, address, "GET", profile, Some(&token), None).await;
    assert_eq!(response.status(), StatusCode::OK);
    let elsewhere = from(&app, carrier_address(), "POST", login, None, Some(&guess)).await;
    assert_eq!(elsewhere.status(), StatusCode::UNAUTHORIZED);
}

/// The window used to start again at every failure, so ordinary mistakes on a
/// busy address added up all day, and every further failure alerted Admins.
#[sqlx::test(migrations = "./migrations")]
async fn a_wave_of_failures_has_a_fixed_window_and_one_alert(pool: PgPool) {
    let (_app, pool) = test_app(pool).await;
    let redis = redis();
    let ip = text(carrier_address());
    let (window, flag) = (format!("ip_targets:{ip}"), format!("jailed:ip:{ip}"));

    fail_against(&redis, &ip, 0..1).await;
    assert!((1..=900).contains(&seconds_left(&redis, &window).await));
    shorten(&redis, &window, 120).await;
    fail_against(&redis, &ip, 1..19).await;
    assert!((1..=120).contains(&seconds_left(&redis, &window).await));
    assert!(!ip_jail::is_ip_jailed(&redis, &ip).await.unwrap());

    fail_against(&redis, &ip, 19..20).await;
    assert!(ip_jail::is_ip_jailed(&redis, &ip).await.unwrap());
    shorten(&redis, &flag, 600).await;
    fail_against(&redis, &ip, 20..25).await;
    assert!(
        (1..=600).contains(&seconds_left(&redis, &flag).await),
        "more failures must not keep the address flagged for ever"
    );

    tokio::time::sleep(std::time::Duration::from_millis(400)).await;
    let alerts: i64 = sqlx::query_scalar(
        "SELECT COALESCE(SUM(occurrence_count), 0)::bigint FROM system_error_logs \
         WHERE subsystem = 'SECURITY' AND error_message LIKE '%Sign-in slowed%'",
    )
    .fetch_one(&pool)
    .await
    .unwrap();
    assert_eq!(alerts, 1);
}
