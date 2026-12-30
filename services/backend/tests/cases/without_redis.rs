//! While Redis does not answer, the server goes on from its own memory
//! (`short_memory`): everything works, and no limit, lock or one-time ticket
//! starts again from zero. Only a server that has just started knows too
//! little to let anybody sign in.
use super::*;
use hellodoctor_backend::error::AppError;
use hellodoctor_backend::services::auth_service::{abuse, device_proof::UsedProofs};
use hellodoctor_backend::short_memory::{Here, ANY_MEMORY};
use hellodoctor_backend::{ip_jail, rate_limit};

/// The same server with a Redis that nobody can reach. What it remembers
/// itself is shared with the state it was made from.
pub(crate) fn state_without_redis(mut state: AppState) -> AppState {
    state.redis.pool = deadpool_redis::Config::from_url("redis://127.0.0.1:1/15")
        .create_pool(Some(deadpool_redis::Runtime::Tokio1))
        .unwrap();
    state
}

/// As if the server had been running for an hour.
pub(crate) fn running_for_an_hour(mut state: AppState) -> AppState {
    let started = std::time::Instant::now() - std::time::Duration::from_secs(3600);
    state.redis.here = Arc::new(Here::since(started));
    state.used_proofs = Arc::new(UsedProofs::since(Utc::now().timestamp() - 3600));
    state
}

/// After a failure Redis is not asked again for two seconds.
async fn until_redis_is_asked_again() {
    tokio::time::sleep(std::time::Duration::from_millis(2_100)).await;
}

fn is_over_the_limit<T>(answer: Result<T, AppError>) -> bool {
    matches!(answer, Err(AppError::RateLimitExceeded(_)))
}

/// Signing in, booking, uploading, opening a document and signing out.
#[sqlx::test(migrations = "./migrations")]
async fn nothing_stops_while_redis_is_away(pool: PgPool) {
    let (_, pool, state) = test_app_and_state(pool).await;
    let app = create_router(state_without_redis(running_for_an_hour(state)));

    let signed_in = seed_patient_email_login(&app, &pool).await;
    let patient = signed_in["access_token"].as_str().unwrap();
    let (appointment, _) = book_and_confirm(&app, patient).await;
    let intake = serde_json::json!({
        "files": [{"mime_type": "image/jpeg", "base64_content": minimal_jpeg_base64()}]
    });
    let path = format!("/api/v1/appointments/{appointment}/prescriptions");
    let uploaded = post(&app, &path, Some(patient), &intake).await;
    assert_eq!(uploaded.status(), StatusCode::CREATED);

    let doctor = make_token(uid(DOCTOR1_USER_ID), "DOCTOR");
    open_clinical_window(&pool, appointment).await;
    start_consultation(&pool, appointment).await;
    let page = serde_json::json!({
        "base64_photo": minimal_jpeg_base64(), "mime_type": "image/jpeg"
    });
    let path = format!("/api/v1/consultations/{appointment}/prescription");
    let written = post(&app, &path, Some(&doctor), &page).await;
    assert_eq!(written.status(), StatusCode::CREATED);
    let page = json_body(written).await["data"]["id"].clone();
    let path = format!(
        "/api/v1/appointments/{appointment}/documents/{}",
        page.as_str().unwrap()
    );
    let ticket = get(&app, &path, Some(&doctor)).await;
    assert_eq!(ticket.status(), StatusCode::OK);
    let ticket = json_body(ticket).await["data"]["download_url"].clone();
    for expected in [StatusCode::OK, StatusCode::NOT_FOUND] {
        let opened = get(&app, ticket.as_str().unwrap(), None).await;
        assert_eq!(opened.status(), expected);
    }

    let own = serde_json::json!({ "refresh_token": signed_in["refresh_token"] });
    let left = post(&app, "/api/v1/auth/logout", None, &own).await;
    assert_eq!(left.status(), StatusCode::OK);
    let read = get(&app, "/api/v1/notifications", Some(patient)).await;
    assert_eq!(read.status(), StatusCode::UNAUTHORIZED);
}

/// A server that has just started without Redis cannot know who was locked
/// out. Those who are signed in go on; everyone else waits for Redis.
#[sqlx::test(migrations = "./migrations")]
async fn after_a_restart_a_consultation_goes_on_and_nobody_signs_in(pool: PgPool) {
    let (app, pool, state) = test_app_and_state(pool).await;
    let patient = make_token(uid(PATIENT_USER_ID), "PATIENT");
    let (appointment, _) = book_and_confirm(&app, &patient).await;
    let conversation: Uuid =
        sqlx::query_scalar("SELECT id FROM chat_conversations WHERE appointment_id=$1")
            .bind(appointment)
            .fetch_one(&pool)
            .await
            .unwrap();
    let away = create_router(state_without_redis(state));

    for path in ["/api/v1/doctors", "/api/v1/notifications"] {
        let read = get(&away, path, Some(&patient)).await;
        assert_eq!(read.status(), StatusCode::OK, "{path}");
    }
    let messages = format!("/api/v1/chat/{conversation}/messages");
    let hello = serde_json::json!({ "content": "Hello" });
    let written = post(&away, &messages, Some(&patient), &hello).await;
    assert_eq!(written.status(), StatusCode::CREATED);
    let read = get(&away, &messages, Some(&patient)).await;
    assert_eq!(read.status(), StatusCode::OK);
    let call = format!("/api/v1/consultations/{appointment}/rtc-token");
    let joined = post(&away, &call, Some(&patient), &serde_json::json!({})).await;
    assert_eq!(joined.status(), StatusCode::OK);

    for token in [None, Some("not-a-token")] {
        let refused = get(&away, "/api/v1/doctors", token).await;
        assert_eq!(refused.status(), StatusCode::UNAUTHORIZED);
    }
    give_seed_patient_email_credentials(&pool).await;
    let right = serde_json::json!({
        "email": SEED_PATIENT_TEST_EMAIL, "password": SEED_PATIENT_TEST_PASSWORD
    });
    for (server, expected) in [
        (&away, StatusCode::SERVICE_UNAVAILABLE),
        (&app, StatusCode::OK),
    ] {
        let login = post(server, "/api/v1/auth/patient/login", None, &right).await;
        assert_eq!(login.status(), expected);
    }
}

/// What was tried before an outage counts during it, and what was tried
/// during it counts afterwards.
#[sqlx::test(migrations = "./migrations")]
async fn an_outage_gives_nobody_new_tries(pool: PgPool) {
    let (_, pool, state) = test_app_and_state(pool).await;
    let state = running_for_an_hour(state);
    let away = state_without_redis(state.clone());
    let ip = "100.64.7.7";
    let account = |n: u32| format!("patient:guessed-{n}@example.test");
    let someone = "someone@example.test";

    for n in [0, 0, 0].into_iter().chain(0..19) {
        ip_jail::record_failure(&state.redis, ip, &account(n))
            .await
            .unwrap();
    }
    abuse::otp_delivery(&state, someone).await.unwrap();
    for _ in 0..10 {
        rate_limit::check_booking_limit(&state.redis, someone)
            .await
            .unwrap();
    }

    // Four mistakes at one account and nineteen accounts from one address.
    // The next one of each is one too many.
    for redis in [&state.redis, &away.redis] {
        let locked = ip_jail::is_account_jailed(redis, &account(0)).await;
        assert!(!locked.unwrap());
        assert!(!ip_jail::is_ip_jailed(redis, ip).await.unwrap());
    }
    for n in [0, 19] {
        ip_jail::record_failure(&away.redis, ip, &account(n))
            .await
            .unwrap();
    }
    let locked = ip_jail::is_account_jailed(&away.redis, &account(0)).await;
    assert!(locked.unwrap());
    let other = ip_jail::is_account_jailed(&away.redis, &account(1)).await;
    assert!(!other.unwrap());
    for _ in 0..ip_jail::FLAGGED_NETWORK_ATTEMPTS_PER_MIN {
        ip_jail::check_network(&away.redis, ip).await.unwrap();
    }
    assert!(is_over_the_limit(
        ip_jail::check_network(&away.redis, ip).await
    ));
    assert!(is_over_the_limit(abuse::otp_delivery(&away, someone).await));
    assert!(is_over_the_limit(
        rate_limit::check_booking_limit(&away.redis, someone).await
    ));

    // Redis is back and knows nothing of what happened meanwhile.
    until_redis_is_asked_again().await;
    let locked = ip_jail::is_account_jailed(&state.redis, &account(0)).await;
    assert!(locked.unwrap());
    assert!(is_over_the_limit(
        ip_jail::check_network(&state.redis, ip).await
    ));
    assert!(is_over_the_limit(
        abuse::otp_delivery(&state, someone).await
    ));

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

/// Tickets, nonces and places for uploads, across the start and the end of an
/// outage.
#[sqlx::test(migrations = "./migrations")]
async fn what_works_once_works_once_across_an_outage(pool: PgPool) {
    let (_, _, state) = test_app_and_state(pool).await;
    let away = state_without_redis(state.clone()).redis;
    let redis = state.redis;
    redis.keep("early", "file", 300, ANY_MEMORY).await.unwrap();
    assert!(redis.first("nonce", 90, ANY_MEMORY).await.unwrap());

    let early = away.take("early").await.unwrap();
    assert_eq!(early.as_deref(), Some("file"));
    assert!(!away.first("nonce", 90, ANY_MEMORY).await.unwrap());
    assert!(away.first("later", 90, ANY_MEMORY).await.unwrap());
    away.keep("late", "page", 300, ANY_MEMORY).await.unwrap();
    let place = |redis| rate_limit::acquire_upload_concurrency(redis, "someone", 2);
    let (one, two) = (place(&away).await.unwrap(), place(&away).await.unwrap());
    assert!(is_over_the_limit(place(&away).await));
    drop((one, two));

    // Redis is back and still holds the ticket that was used without it.
    until_redis_is_asked_again().await;
    assert_eq!(redis.take("early").await.unwrap(), None);
    assert!(!redis.first("later", 90, ANY_MEMORY).await.unwrap());
    let late = redis.take("late").await.unwrap();
    assert_eq!(late.as_deref(), Some("page"));
    assert_eq!(redis.take("late").await.unwrap(), None);
    let _held = (place(&redis).await.unwrap(), place(&redis).await.unwrap());
    assert!(is_over_the_limit(place(&redis).await));
}

#[sqlx::test(migrations = "./migrations")]
async fn the_usual_limit_for_one_account_holds(pool: PgPool) {
    let (_, _, mut state) = test_app_and_state(pool).await;
    let mut config = (*state.config).clone();
    config.global_ip_rate_limit_per_min = 10_000;
    state.config = Arc::new(config);
    let app = create_router(state_without_redis(state));
    let patient = make_token(uid(PATIENT_USER_ID), "PATIENT");
    let doctor = make_token(uid(DOCTOR1_USER_ID), "DOCTOR");
    for n in 0..120 {
        let read = get(&app, "/api/v1/notifications", Some(&patient)).await;
        assert_eq!(read.status(), StatusCode::OK, "request {n}");
    }
    let over = get(&app, "/api/v1/notifications", Some(&patient)).await;
    assert_eq!(over.status(), StatusCode::TOO_MANY_REQUESTS);
    let other = get(&app, "/api/v1/notifications", Some(&doctor)).await;
    assert_eq!(other.status(), StatusCode::OK);
}
