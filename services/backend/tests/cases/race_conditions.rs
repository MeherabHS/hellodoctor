//! A request sent again with its first `Idempotency-Key` (the answer was
//! lost, or two copies arrived at once) must have one effect, and PostgreSQL
//! lock conflicts must end in a retry or a truthful "try again".
use super::peer_navigators::approved_peer_with_slots;
use super::*;

const QUESTIONS: &str = "/api/v1/patients/me/qna/questions";
const PROFILES: &str = "/api/v1/patients/me/profiles";
const GRIEVANCES: &str = "/api/v1/grievances";
const PEER_REQUESTS: &str = "/api/v1/peer-requests";
const BOOK: &str = "/api/v1/appointments/book";

async fn rows(pool: &PgPool, count: &str) -> i64 {
    sqlx::query_scalar(count).fetch_one(pool).await.unwrap()
}

/// Sends `body` twice with one key and returns the id both answers name.
async fn sent_twice(
    app: &axum::Router,
    uri: &str,
    token: &str,
    body: &Value,
    id_field: &str,
) -> String {
    let key = Uuid::new_v4().to_string();
    let first = post_idem(app, uri, Some(token), body, &key).await;
    assert_eq!(first.status(), StatusCode::CREATED, "first {uri}");
    let first = json_body(first).await;
    let again = post_idem(app, uri, Some(token), body, &key).await;
    assert_eq!(again.status(), StatusCode::CREATED, "repeat of {uri}");
    let again = json_body(again).await;
    let id = first["data"][id_field].as_str().unwrap();
    assert_eq!(again["data"][id_field], id, "the repeat of {uri} differs");
    id.to_string()
}

fn question() -> Value {
    serde_json::json!({ "question_text": "Repeat test: is a mild fever normal?" })
}

const QUESTION_ROWS: &str =
    "SELECT count(*) FROM health_questions WHERE question_text LIKE 'Repeat test:%'";

#[sqlx::test(migrations = "./migrations")]
async fn a_repeated_question_is_asked_once(pool: PgPool) {
    let (app, pool) = test_app(pool).await;
    let patient = fresh_patient_token(&pool).await;
    sent_twice(&app, QUESTIONS, &patient, &question(), "id").await;
    assert_eq!(rows(&pool, QUESTION_ROWS).await, 1);

    // Only the id is remembered: the question's text is not copied.
    let copied: i64 = rows(
        &pool,
        "SELECT count(*) FROM idempotency_records WHERE response_body LIKE '%Repeat test%'",
    )
    .await;
    assert_eq!(copied, 0);

    // Asking the same thing on purpose (a new key) is a new question.
    let other = Uuid::new_v4().to_string();
    let meant = post_idem(&app, QUESTIONS, Some(&patient), &question(), &other).await;
    assert_eq!(meant.status(), StatusCode::CREATED);
    assert_eq!(rows(&pool, QUESTION_ROWS).await, 2);

    // One key never stands for two different questions.
    let changed = serde_json::json!({ "question_text": "Repeat test: something else?" });
    let refused = post_idem(&app, QUESTIONS, Some(&patient), &changed, &other).await;
    assert_eq!(refused.status(), StatusCode::CONFLICT);
    assert_eq!(rows(&pool, QUESTION_ROWS).await, 2);

    // Another patient's identical key is their own.
    let someone = fresh_patient_token(&pool).await;
    let theirs = post_idem(&app, QUESTIONS, Some(&someone), &question(), &other).await;
    assert_eq!(theirs.status(), StatusCode::CREATED);
    assert_eq!(rows(&pool, QUESTION_ROWS).await, 3);
}

#[sqlx::test(migrations = "./migrations")]
async fn two_copies_of_a_question_at_once_ask_it_once(pool: PgPool) {
    let (app, pool) = test_app(pool).await;
    let patient = fresh_patient_token(&pool).await;
    let (key, body) = (Uuid::new_v4().to_string(), question());
    let (a, b) = tokio::join!(
        post_idem(&app, QUESTIONS, Some(&patient), &body, &key),
        post_idem(&app, QUESTIONS, Some(&patient), &body, &key),
    );
    assert_eq!(a.status(), StatusCode::CREATED);
    assert_eq!(b.status(), StatusCode::CREATED);
    assert_eq!(
        json_body(a).await["data"]["id"],
        json_body(b).await["data"]["id"]
    );
    assert_eq!(rows(&pool, QUESTION_ROWS).await, 1);
}

#[sqlx::test(migrations = "./migrations")]
async fn a_repeated_family_profile_is_added_once(pool: PgPool) {
    let (app, pool) = test_app(pool).await;
    let patient = fresh_patient_token(&pool).await;
    let child = serde_json::json!({
        "full_name": "Repeat Child",
        "date_of_birth": "2018-06-01",
        "gender": "MALE",
        "relationship": "Child"
    });
    sent_twice(&app, PROFILES, &patient, &child, "id").await;
    let added = "SELECT count(*) FROM patient_profiles WHERE full_name = 'Repeat Child'";
    assert_eq!(rows(&pool, added).await, 1);
}

#[sqlx::test(migrations = "./migrations")]
async fn a_repeated_grievance_is_filed_once(pool: PgPool) {
    let (app, pool) = test_app(pool).await;
    let patient = make_token(uid(PATIENT_USER_ID), "PATIENT");
    let (appointment, _) = book_and_confirm(&app, &patient).await;
    let session = consultation_repo::find_by_appointment(&pool, appointment)
        .await
        .unwrap()
        .unwrap();
    let claim = serde_json::json!({
        "consultation_id": session.id,
        "target": "SYSTEM",
        "category": "Repeat test",
        "claim_summary": "The call dropped"
    });
    sent_twice(&app, GRIEVANCES, &patient, &claim, "grievance_id").await;
    let filed = "SELECT count(*) FROM grievance_reports WHERE category = 'Repeat test'";
    assert_eq!(rows(&pool, filed).await, 1);
}

/// Three grievances a day are allowed. Repeating one whose answer was lost
/// uses up one try, not one for every repeat.
#[sqlx::test(migrations = "./migrations")]
async fn repeats_do_not_count_against_the_limit(pool: PgPool) {
    let (app, pool) = test_app(pool).await;
    let patient = make_token(uid(PATIENT_USER_ID), "PATIENT");
    let (appointment, _) = book_and_confirm(&app, &patient).await;
    let session = consultation_repo::find_by_appointment(&pool, appointment)
        .await
        .unwrap()
        .unwrap();
    let claim = |summary: &str| {
        serde_json::json!({
            "consultation_id": session.id,
            "target": "SYSTEM",
            "category": "Limit test",
            "claim_summary": summary
        })
    };
    let key = Uuid::new_v4().to_string();
    for _ in 0..5 {
        let sent = post_idem(&app, GRIEVANCES, Some(&patient), &claim("one"), &key).await;
        assert_eq!(sent.status(), StatusCode::CREATED);
    }
    // Two tries are left, and the limit still holds.
    for (summary, expected) in [
        ("two", StatusCode::CREATED),
        ("three", StatusCode::CREATED),
        ("four", StatusCode::TOO_MANY_REQUESTS),
    ] {
        let sent = post(&app, GRIEVANCES, Some(&patient), &claim(summary)).await;
        assert_eq!(sent.status(), expected, "{summary}");
    }
}

/// The slot is held by the patient's own first request, so the repeat used to
/// be told that the time was gone.
#[sqlx::test(migrations = "./migrations")]
async fn a_repeated_peer_request_is_made_once(pool: PgPool) {
    let (app, pool) = test_app(pool).await;
    let (_, _, slots) = approved_peer_with_slots(
        &app,
        &pool,
        "repeated.peer@example.test",
        "+254711000771",
        1,
    )
    .await;
    let patient = fresh_patient_token(&pool).await;
    let wanted = serde_json::json!({
        "slot_id": slots[0],
        "support_type": "CHAT",
        "topic": "Repeat test"
    });
    sent_twice(&app, PEER_REQUESTS, &patient, &wanted, "id").await;
    let made = "SELECT count(*) FROM peer_requests WHERE topic = 'Repeat test'";
    assert_eq!(rows(&pool, made).await, 1);
    let told = "SELECT count(*) FROM notifications WHERE type::text = 'PEER_REQUEST_NEW'";
    assert_eq!(rows(&pool, told).await, 1);

    // Someone else is still told that the time is taken.
    let other = fresh_patient_token(&pool).await;
    let key = Uuid::new_v4().to_string();
    let refused = post_idem(&app, PEER_REQUESTS, Some(&other), &wanted, &key).await;
    assert_eq!(refused.status(), StatusCode::CONFLICT);
}

/// Makes the next `times` appointment inserts fail as PostgreSQL's deadlock
/// detector does. A sequence keeps counting when the insert is rolled back.
async fn deadlock_bookings(pool: &PgPool, times: i64) {
    for statement in [
        "CREATE SEQUENCE booking_tries".to_string(),
        format!(
            "CREATE FUNCTION deadlock_booking() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER AS $$ \
             BEGIN \
               IF nextval('public.booking_tries') <= {times} THEN \
                 RAISE EXCEPTION 'deadlock detected' USING ERRCODE = '40P01'; \
               END IF; \
               RETURN NEW; \
             END $$"
        ),
        "CREATE TRIGGER deadlock_booking BEFORE INSERT ON appointments \
         FOR EACH ROW EXECUTE FUNCTION deadlock_booking()"
            .to_string(),
    ] {
        sqlx::query(&statement).execute(pool).await.unwrap();
    }
}

#[sqlx::test(migrations = "./migrations")]
async fn a_booking_survives_a_deadlock(pool: PgPool) {
    let (app, pool) = test_app(pool).await;
    let slot = schedule_slot_fixture(&app, &pool, "AVAILABLE", 0).await;
    let patient = fresh_patient_token(&pool).await;
    deadlock_bookings(&pool, 2).await;

    let key = Uuid::new_v4().to_string();
    let booked = post_idem(&app, BOOK, Some(&patient), &schedule_booking(slot), &key).await;
    assert_eq!(booked.status(), StatusCode::CREATED);
    let tries = rows(&pool, "SELECT last_value FROM booking_tries").await;
    assert_eq!(tries, 3);
    let made: i64 = sqlx::query_scalar("SELECT count(*) FROM appointments WHERE slot_id = $1")
        .bind(slot)
        .fetch_one(&pool)
        .await
        .unwrap();
    assert_eq!(made, 1);
}

#[sqlx::test(migrations = "./migrations")]
async fn a_booking_that_keeps_deadlocking_says_try_again_and_saves_nothing(pool: PgPool) {
    let (app, pool) = test_app(pool).await;
    let slot = schedule_slot_fixture(&app, &pool, "AVAILABLE", 0).await;
    let patient = fresh_patient_token(&pool).await;
    deadlock_bookings(&pool, 3).await;

    let key = Uuid::new_v4().to_string();
    let body = schedule_booking(slot);
    let busy = post_idem(&app, BOOK, Some(&patient), &body, &key).await;
    assert_eq!(busy.status(), StatusCode::SERVICE_UNAVAILABLE);
    assert_eq!(schedule_slot_status(&pool, slot).await, "AVAILABLE");

    // Trying again, as the app does with the same key, books it.
    let booked = post_idem(&app, BOOK, Some(&patient), &body, &key).await;
    assert_eq!(booked.status(), StatusCode::CREATED);
    assert_eq!(schedule_slot_status(&pool, slot).await, "BOOKED");
}

#[sqlx::test(migrations = "./migrations")]
async fn a_lock_wait_ends_with_try_again(pool: PgPool) {
    let options = pool.connect_options().as_ref().clone();
    let waiter = sqlx::postgres::PgPoolOptions::new()
        .max_connections(1)
        .connect_with(hellodoctor_backend::repository::with_lock_timeout(options))
        .await
        .unwrap();
    let limit: String = sqlx::query_scalar("SHOW lock_timeout")
        .fetch_one(&waiter)
        .await
        .unwrap();
    assert_eq!(limit, "5s");

    // The same wait, shortened for the test.
    sqlx::query("SET lock_timeout = '100ms'")
        .execute(&waiter)
        .await
        .unwrap();
    let mut holder = pool.begin().await.unwrap();
    sqlx::query("SELECT pg_advisory_xact_lock(771)")
        .execute(&mut *holder)
        .await
        .unwrap();
    let error = sqlx::query("SELECT pg_advisory_xact_lock(771)")
        .execute(&waiter)
        .await
        .unwrap_err();
    let error = hellodoctor_backend::error::AppError::from(error);
    assert!(!error.is_deadlock());
    let response = axum::response::IntoResponse::into_response(error);
    assert_eq!(response.status(), StatusCode::SERVICE_UNAVAILABLE);
    holder.rollback().await.unwrap();
    waiter.close().await;
}

/// With the limits of the live server: the clear answer comes before the
/// 10-second request limit, which would answer a bare 408.
#[sqlx::test(migrations = "./migrations")]
async fn a_booking_behind_a_stuck_one_is_answered_in_time(pool: PgPool) {
    let (app, pool) = test_app(pool).await;
    let slot = schedule_slot_fixture(&app, &pool, "AVAILABLE", 0).await;
    let patient = fresh_patient_token(&pool).await;
    let mut stuck = pool.begin().await.unwrap();
    sqlx::query("SELECT 1 FROM doctor_schedule_slots WHERE id=$1 FOR UPDATE")
        .bind(slot)
        .execute(&mut *stuck)
        .await
        .unwrap();

    let key = Uuid::new_v4().to_string();
    let body = schedule_booking(slot);
    let started = std::time::Instant::now();
    let busy = post_idem(&app, BOOK, Some(&patient), &body, &key).await;
    let waited = started.elapsed();
    assert_eq!(busy.status(), StatusCode::SERVICE_UNAVAILABLE);
    assert!(waited > std::time::Duration::from_secs(4), "{waited:?}");
    assert!(waited < std::time::Duration::from_secs(9), "{waited:?}");
    stuck.rollback().await.unwrap();
    assert_eq!(schedule_slot_status(&pool, slot).await, "AVAILABLE");

    let booked = post_idem(&app, BOOK, Some(&patient), &body, &key).await;
    assert_eq!(booked.status(), StatusCode::CREATED);
}

/// An interruption between counting a failure and setting the expiry used to
/// leave a counter that never ran out, locking the account on every mistake.
#[sqlx::test(migrations = "./migrations")]
async fn a_failed_sign_in_counter_always_expires(pool: PgPool) {
    let (_app, _pool) = test_app(pool).await;
    let redis: ShortMemory = deadpool_redis::Config::from_url(&test_config().redis_url)
        .create_pool(Some(deadpool_redis::Runtime::Tokio1))
        .unwrap()
        .into();
    let mut conn = redis.get().await.unwrap();
    for (account, left_over) in [("new", false), ("left-over", true)] {
        let account = format!("patient:{account}-{}@example.test", Uuid::new_v4());
        let key = format!("failcount:acct:{account}");
        if left_over {
            let _: () = deadpool_redis::redis::cmd("SET")
                .arg(&key)
                .arg(1)
                .query_async(&mut conn)
                .await
                .unwrap();
        }
        hellodoctor_backend::ip_jail::record_failure(&redis, "203.0.113.77", &account)
            .await
            .unwrap();
        let seconds: i64 = deadpool_redis::redis::cmd("TTL")
            .arg(&key)
            .query_async(&mut conn)
            .await
            .unwrap();
        assert!((1..=900).contains(&seconds), "{key} expires in {seconds}");
    }
}
