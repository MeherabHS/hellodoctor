//! Admin pages whose lists grow for years, and queries that take too long
//! (2026-12-28).
use super::*;
use hellodoctor_backend::repository::with_request_limits;

/// A hundred slots of a quarter of an hour, one after the other.
async fn add_slots(pool: &PgPool, first: &str) {
    sqlx::query(
        "INSERT INTO doctor_schedule_slots(id, doctor_id, start_time, end_time, status) \
         SELECT gen_random_uuid(), $1, t, t + interval '15 minutes', 'AVAILABLE' \
         FROM generate_series($2::timestamptz, $2::timestamptz + interval '1485 minutes', \
                              interval '15 minutes') t",
    )
    .bind(uid(DOCTOR2_PROFILE_ID))
    .bind(first.parse::<DateTime<Utc>>().unwrap())
    .execute(pool)
    .await
    .unwrap();
}

async fn slots(app: &axum::Router, query: &str) -> Vec<Value> {
    let admin = make_token(uid(ADMIN_USER_ID), "ADMIN");
    let page = get(app, &format!("/api/v1/admin/slots{query}"), Some(&admin)).await;
    assert_eq!(page.status(), StatusCode::OK);
    json_body(page).await["data"].as_array().unwrap().clone()
}

#[sqlx::test(migrations = "./migrations")]
async fn the_slot_page_reads_one_kenyan_day(pool: PgPool) {
    let (app, pool) = test_app(pool).await;
    let everything = slots(&app, "").await.len();
    add_slots(&pool, "2025-03-04T00:00:00Z").await;
    add_slots(&pool, "2035-03-04T00:00:00Z").await;

    // Midnight in Nairobi is 21:00 UTC: 84 slots before it, 16 after.
    let day = slots(&app, "?date=2025-03-04").await;
    assert_eq!(day.len(), 84);
    assert_eq!(slots(&app, "?date=2025-03-05").await.len(), 16);
    assert!(slots(&app, "?date=2025-03-06").await.is_empty());
    let name: String = sqlx::query_scalar("SELECT full_name FROM doctor_profiles WHERE id=$1")
        .bind(uid(DOCTOR2_PROFILE_ID))
        .fetch_one(&pool)
        .await
        .unwrap();
    assert_eq!(day[0]["doctor_name"], name);
    assert_eq!(day[0]["status"], "AVAILABLE");
    // Without a day: nothing older than a month, and all that is to come.
    assert_eq!(slots(&app, "").await.len(), everything + 100);
}

#[sqlx::test(migrations = "./migrations")]
async fn a_query_that_takes_too_long_is_ended_and_answered(pool: PgPool) {
    let limits = with_request_limits(pool.connect_options().as_ref().clone());
    let mut conn = sqlx::ConnectOptions::connect(&limits).await.unwrap();
    for (setting, value) in [
        ("statement_timeout", "8s"),
        ("idle_in_transaction_session_timeout", "30s"),
    ] {
        let now: String = sqlx::query_scalar("SELECT current_setting($1)")
            .bind(setting)
            .fetch_one(&mut conn)
            .await
            .unwrap();
        assert_eq!(now, value, "{setting}");
    }
    sqlx::query("SET statement_timeout = '50ms'")
        .execute(&mut conn)
        .await
        .unwrap();
    let error = sqlx::query("SELECT pg_sleep(5)")
        .execute(&mut conn)
        .await
        .unwrap_err();
    let answer = hellodoctor_backend::error::AppError::from(error);
    let answer = axum::response::IntoResponse::into_response(answer);
    assert_eq!(answer.status(), StatusCode::SERVICE_UNAVAILABLE);
    // The connection is free for the next request.
    let next: i32 = sqlx::query_scalar("SELECT 1")
        .fetch_one(&mut conn)
        .await
        .unwrap();
    assert_eq!(next, 1);
}
