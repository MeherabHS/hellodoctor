//! A doctor's time is kept for the patient who tapped it for two minutes at
//! most (product owner, 2026-12-28; `services::slot_hold`).
use super::*;
use deadpool_redis::redis::cmd;

const BOOK: &str = "/api/v1/appointments/book";

fn hold_uri(slot: Uuid) -> String {
    format!("/api/v1/doctors/{DOCTOR1_PROFILE_ID}/slots/{slot}/hold")
}

/// (status, seconds left) of one tap on a time.
async fn hold(app: &axum::Router, patient: &str, slot: Uuid) -> (String, i64) {
    let answer = post(app, &hold_uri(slot), Some(patient), &serde_json::json!({})).await;
    assert_eq!(answer.status(), StatusCode::OK);
    let data = json_body(answer).await["data"].clone();
    (
        data["status"].as_str().unwrap().to_string(),
        data["seconds_left"].as_i64().unwrap(),
    )
}

/// Whether this patient is offered the time.
async fn offered(app: &axum::Router, patient: &str, slot: Uuid) -> bool {
    let uri = format!("/api/v1/doctors/{DOCTOR1_PROFILE_ID}/slots");
    let answer = get(app, &uri, Some(patient)).await;
    assert_eq!(answer.status(), StatusCode::OK);
    let slots = json_body(answer).await["data"].clone();
    let slot = slot.to_string();
    slots.as_array().unwrap().iter().any(|s| s["id"] == *slot)
}

/// Leaves the hold on `slot` this many seconds, as if time had passed.
async fn seconds_left(slot: Uuid, seconds: i64) {
    let redis = deadpool_redis::Config::from_url(&test_config().redis_url)
        .create_pool(Some(deadpool_redis::Runtime::Tokio1))
        .unwrap();
    let mut conn = redis.get().await.unwrap();
    let changed: i64 = cmd("EXPIRE")
        .arg(format!("slothold:slot:{slot}"))
        .arg(seconds)
        .query_async(&mut conn)
        .await
        .unwrap();
    assert_eq!(changed, 1, "the time is not held");
}

#[sqlx::test(migrations = "./migrations")]
async fn a_held_time_is_kept_for_the_patient_who_tapped_it(pool: PgPool) {
    let (app, pool) = test_app(pool).await;
    let slot = schedule_slot_fixture(&app, &pool, "AVAILABLE", 0).await;
    let first = fresh_patient_token(&pool).await;
    let second = fresh_patient_token(&pool).await;

    let (status, left) = hold(&app, &first, slot).await;
    assert_eq!(status, "HELD");
    assert!((110..=120).contains(&left), "{left} seconds");
    assert!(offered(&app, &first, slot).await);
    assert!(!offered(&app, &second, slot).await);

    // Someone else can neither take over the time nor open it.
    let (status, left) = hold(&app, &second, slot).await;
    assert_eq!(status, "BUSY");
    assert!((1..=120).contains(&left), "{left} seconds");
    let released = delete(&app, &hold_uri(slot), Some(&second)).await;
    assert_eq!(released.status(), StatusCode::OK);
    let refused = post(&app, BOOK, Some(&second), &schedule_booking(slot)).await;
    assert_eq!(refused.status(), StatusCode::CONFLICT);
    assert_eq!(schedule_slot_status(&pool, slot).await, "AVAILABLE");

    let booked = post(&app, BOOK, Some(&first), &schedule_booking(slot)).await;
    assert_eq!(booked.status(), StatusCode::CREATED);
    assert_eq!(schedule_slot_status(&pool, slot).await, "BOOKED");
    assert_eq!(hold(&app, &second, slot).await, ("TAKEN".to_string(), 0));
}

#[sqlx::test(migrations = "./migrations")]
async fn a_hold_ends_by_itself_and_tapping_again_does_not_stretch_it(pool: PgPool) {
    let (app, pool) = test_app(pool).await;
    let slot = schedule_slot_fixture(&app, &pool, "AVAILABLE", 0).await;
    let first = fresh_patient_token(&pool).await;
    let second = fresh_patient_token(&pool).await;
    hold(&app, &first, slot).await;

    seconds_left(slot, 40).await;
    let (status, left) = hold(&app, &first, slot).await;
    assert_eq!(status, "HELD");
    assert!(left <= 40, "the hold grew to {left} seconds");

    seconds_left(slot, 1).await;
    tokio::time::sleep(std::time::Duration::from_millis(1300)).await;
    assert!(offered(&app, &second, slot).await);
    let booked = post(&app, BOOK, Some(&second), &schedule_booking(slot)).await;
    assert_eq!(booked.status(), StatusCode::CREATED);
}

#[sqlx::test(migrations = "./migrations")]
async fn a_patient_holds_one_time_and_leaving_opens_it(pool: PgPool) {
    let (app, pool) = test_app(pool).await;
    let early = schedule_slot_fixture(&app, &pool, "AVAILABLE", 0).await;
    let late = schedule_slot_fixture(&app, &pool, "AVAILABLE", 30).await;
    let first = fresh_patient_token(&pool).await;
    let second = fresh_patient_token(&pool).await;

    hold(&app, &first, early).await;
    hold(&app, &first, late).await;
    assert!(offered(&app, &second, early).await);
    assert!(!offered(&app, &second, late).await);

    // Also when the time they moved on to is someone else's.
    hold(&app, &second, early).await;
    assert_eq!(hold(&app, &first, early).await.0, "BUSY");
    assert!(offered(&app, &second, late).await);

    let left = delete(&app, &hold_uri(early), Some(&second)).await;
    assert_eq!(left.status(), StatusCode::OK);
    assert!(offered(&app, &first, early).await);
}

#[sqlx::test(migrations = "./migrations")]
async fn two_patients_tapping_at_once_give_one_holder(pool: PgPool) {
    let (app, pool) = test_app(pool).await;
    let slot = schedule_slot_fixture(&app, &pool, "AVAILABLE", 0).await;
    let first = fresh_patient_token(&pool).await;
    let second = fresh_patient_token(&pool).await;
    let (a, b) = tokio::join!(hold(&app, &first, slot), hold(&app, &second, slot));
    let mut both = [a.0, b.0];
    both.sort();
    assert_eq!(both, ["BUSY", "HELD"]);
}

#[sqlx::test(migrations = "./migrations")]
async fn only_patients_hold_times_and_booking_needs_no_hold(pool: PgPool) {
    let (app, pool) = test_app(pool).await;
    let slot = schedule_slot_fixture(&app, &pool, "AVAILABLE", 0).await;
    let doctor = make_token(uid(DOCTOR1_USER_ID), "DOCTOR");
    let nothing = serde_json::json!({});
    let refused = post(&app, &hold_uri(slot), Some(&doctor), &nothing).await;
    assert_eq!(refused.status(), StatusCode::FORBIDDEN);

    // Older app versions book without holding.
    let patient = fresh_patient_token(&pool).await;
    let booked = post(&app, BOOK, Some(&patient), &schedule_booking(slot)).await;
    assert_eq!(booked.status(), StatusCode::CREATED);
}
