//! What still works while Redis does not answer: signed-in people read, join
//! their call and write to each other, within the usual limits. Whatever its
//! limits protect from attack or double use stays closed.
use super::*;

fn redis_away(state: AppState) -> axum::Router {
    create_router(state_without_redis(state))
}

/// The same server with a Redis that nobody can reach.
pub(crate) fn state_without_redis(mut state: AppState) -> AppState {
    state.redis = deadpool_redis::Config::from_url("redis://127.0.0.1:1/15")
        .create_pool(Some(deadpool_redis::Runtime::Tokio1))
        .unwrap();
    state
}

#[sqlx::test(migrations = "./migrations")]
async fn a_consultation_goes_on_and_the_doors_stay_closed(pool: PgPool) {
    let (app, pool, state) = test_app_and_state(pool).await;
    let patient = make_token(uid(PATIENT_USER_ID), "PATIENT");
    let (appointment, _) = book_and_confirm(&app, &patient).await;
    let conversation: Uuid =
        sqlx::query_scalar("SELECT id FROM chat_conversations WHERE appointment_id=$1")
            .bind(appointment)
            .fetch_one(&pool)
            .await
            .unwrap();
    let app = redis_away(state);

    for path in ["/api/v1/doctors", "/api/v1/notifications"] {
        let read = get(&app, path, Some(&patient)).await;
        assert_eq!(read.status(), StatusCode::OK, "{path}");
    }
    let messages = format!("/api/v1/chat/{conversation}/messages");
    let hello = serde_json::json!({ "content": "Hello" });
    let written = post(&app, &messages, Some(&patient), &hello).await;
    assert_eq!(written.status(), StatusCode::CREATED);
    let read = get(&app, &messages, Some(&patient)).await;
    assert_eq!(read.status(), StatusCode::OK);
    let call = format!("/api/v1/consultations/{appointment}/rtc-token");
    let joined = post(&app, &call, Some(&patient), &serde_json::json!({})).await;
    assert_eq!(joined.status(), StatusCode::OK);

    // Nobody without a valid sign-in, and no new booking.
    for token in [None, Some("not-a-token")] {
        let refused = get(&app, "/api/v1/doctors", token).await;
        assert_eq!(refused.status(), StatusCode::SERVICE_UNAVAILABLE);
    }
    let booking = serde_json::json!({ "doctor_id": DOCTOR1_PROFILE_ID });
    let refused = post(&app, "/api/v1/appointments/book", Some(&patient), &booking).await;
    assert_eq!(refused.status(), StatusCode::SERVICE_UNAVAILABLE);
}

#[sqlx::test(migrations = "./migrations")]
async fn the_usual_limit_for_one_account_holds(pool: PgPool) {
    let (_, _, mut state) = test_app_and_state(pool).await;
    let mut config = (*state.config).clone();
    config.global_ip_rate_limit_per_min = 10_000;
    state.config = Arc::new(config);
    let app = redis_away(state);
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
