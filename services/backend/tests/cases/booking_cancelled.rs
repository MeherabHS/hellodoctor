//! An Admin cancels a booking that cannot take place (2026-12-28; migration
//! `20261228000002_additive_booking_cancelled_email`): its Doctor was
//! withdrawn, or its Patient's account is switched off. The time is free
//! again for everyone, and both people are told.
use super::*;
use serde_json::json;

const REASON: &str = "The doctor was withdrawn.";

async fn cancel(app: &axum::Router, token: &str, id: Uuid, body: Value) -> (StatusCode, Value) {
    let uri = format!("/api/v1/admin/appointments/{id}/cancel");
    let res = post(app, &uri, Some(token), &body).await;
    let status = res.status();
    // A request the server cannot read is refused in plain text.
    let bytes = res.into_body().collect().await.unwrap().to_bytes();
    (
        status,
        serde_json::from_slice(&bytes).unwrap_or(Value::Null),
    )
}

async fn withdraw(pool: &PgPool) {
    sqlx::query(
        "UPDATE doctor_profiles SET professional_verification_status='REVOKED' WHERE id=$1",
    )
    .bind(uid(DOCTOR1_PROFILE_ID))
    .execute(pool)
    .await
    .unwrap();
}

/// Status of the booking and of its time.
async fn stored(pool: &PgPool, id: Uuid) -> (String, String) {
    sqlx::query_as(
        "SELECT a.status::text, s.status::text FROM appointments a \
           JOIN doctor_schedule_slots s ON s.id = a.slot_id WHERE a.id=$1",
    )
    .bind(id)
    .fetch_one(pool)
    .await
    .unwrap()
}

/// Who was told, with the title they read.
async fn told(pool: &PgPool, id: Uuid) -> Vec<(String, String)> {
    sqlx::query_as(
        "SELECT u.role::text, n.title FROM notifications n JOIN users u ON u.id = n.user_id \
          WHERE n.type='BOOKING_CANCELLED' AND n.related_entity_id=$1 ORDER BY 1",
    )
    .bind(id)
    .fetch_all(pool)
    .await
    .unwrap()
}

/// Another Doctor's free time at the same moment as the booking.
async fn same_time_elsewhere(pool: &PgPool, booking: Uuid) -> Value {
    let slot: Uuid = sqlx::query_scalar(
        "INSERT INTO doctor_schedule_slots(id,doctor_id,start_time,end_time,status,created_at) \
         SELECT gen_random_uuid(),$2,s.start_time,s.end_time,'AVAILABLE',now() \
           FROM appointments a JOIN doctor_schedule_slots s ON s.id=a.slot_id WHERE a.id=$1 \
         RETURNING id",
    )
    .bind(booking)
    .bind(uid(DOCTOR2_PROFILE_ID))
    .fetch_one(pool)
    .await
    .unwrap();
    json!({"doctor_id": DOCTOR2_PROFILE_ID, "slot_id": slot, "modality": "VIDEO"})
}

async fn book(app: &axum::Router, patient: &str, body: &Value) -> StatusCode {
    let key = Uuid::new_v4().to_string();
    let uri = "/api/v1/appointments/book";
    let res = post_idem(app, uri, Some(patient), body, &key).await;
    res.status()
}

#[sqlx::test(migrations = "./migrations")]
async fn the_patient_of_a_withdrawn_doctor_is_told_and_can_book_another(pool: PgPool) {
    let (_, pool, mut state) = test_app_and_state(pool).await;
    let emails = capture_transport();
    state.email_transport = emails.clone();
    let app = hellodoctor_backend::api::create_router(state);
    sqlx::query("UPDATE users SET email='amani@example.test' WHERE id=$1")
        .bind(uid(PATIENT_USER_ID))
        .execute(&pool)
        .await
        .unwrap();
    let admin = make_token(uid(ADMIN_USER_ID), "ADMIN");
    let patient = make_token(uid(PATIENT_USER_ID), "PATIENT");
    let (booking, _) = book_and_confirm(&app, &patient).await;
    let elsewhere = same_time_elsewhere(&pool, booking).await;
    withdraw(&pool).await;

    // The old booking blocks the same time with everyone else.
    assert_eq!(book(&app, &patient, &elsewhere).await, StatusCode::CONFLICT);
    let (status, body) = cancel(&app, &admin, booking, json!({"reason": REASON})).await;
    assert_eq!(status, StatusCode::OK, "{body}");
    assert_eq!(body["data"]["status"], "CANCELLED");
    let expected = ("CANCELLED".to_string(), "AVAILABLE".to_string());
    assert_eq!(stored(&pool, booking).await, expected);
    assert_eq!(book(&app, &patient, &elsewhere).await, StatusCode::CREATED);

    // Both are told, once; the patient also by email, which names no doctor.
    let title = "Consultation cancelled".to_string();
    assert_eq!(
        told(&pool, booking).await,
        [
            ("DOCTOR".to_string(), title.clone()),
            ("PATIENT".to_string(), title)
        ]
    );
    wait_for_sent_emails(&pool, &["CONSULTATION_CANCELLED"]).await;
    let sent = emails.sent.lock().unwrap().clone();
    let about: Vec<_> = sent
        .iter()
        .filter(|(_, subject, _, _)| subject == "Your consultation update")
        .collect();
    assert_eq!(about.len(), 1, "{sent:?}");
    assert_eq!(about[0].0, "amani@example.test");
    assert!(about[0].3.contains("has been cancelled"));
    assert!(!about[0].3.contains("Dr."));

    // The log keeps who and why; the booking's chat and call are closed.
    let (action, reason): (String, Option<String>) = sqlx::query_as(
        "SELECT action, reason FROM audit_events WHERE resource_id=$1 AND actor_id=$2",
    )
    .bind(booking)
    .bind(uid(ADMIN_USER_ID))
    .fetch_one(&pool)
    .await
    .unwrap();
    assert_eq!(action, "ADMIN_CANCELLED_APPOINTMENT");
    assert_eq!(reason.as_deref(), Some(REASON));
    let chat: Uuid =
        sqlx::query_scalar("SELECT id FROM chat_conversations WHERE appointment_id=$1")
            .bind(booking)
            .fetch_one(&pool)
            .await
            .unwrap();
    let message = post(
        &app,
        &format!("/api/v1/chat/{chat}/messages"),
        Some(&patient),
        &json!({"content": "Are you there?"}),
    )
    .await;
    assert_eq!(message.status(), StatusCode::FORBIDDEN);
    let call = post(
        &app,
        &format!("/api/v1/consultations/{booking}/rtc-token"),
        Some(&patient),
        &json!({}),
    )
    .await;
    assert!(call.status().is_client_error());

    // A second press changes nothing.
    let (status, _) = cancel(&app, &admin, booking, json!({"reason": REASON})).await;
    assert_eq!(status, StatusCode::CONFLICT);
    assert_eq!(told(&pool, booking).await.len(), 2);
}

#[sqlx::test(migrations = "./migrations")]
async fn a_switched_off_patients_time_goes_to_someone_else(pool: PgPool) {
    let (app, pool) = test_app(pool).await;
    let admin = make_token(uid(ADMIN_USER_ID), "ADMIN");
    let patient = make_token(uid(PATIENT_USER_ID), "PATIENT");
    let (booking, slot) = book_and_confirm(&app, &patient).await;
    // The doctor reads Swahili.
    sqlx::query("UPDATE users SET preferred_language='sw' WHERE id=$1")
        .bind(uid(DOCTOR1_USER_ID))
        .execute(&pool)
        .await
        .unwrap();

    // As long as both can come it is moved, not cancelled.
    let body = json!({"reason": "Misused the service."});
    let (status, answer) = cancel(&app, &admin, booking, body.clone()).await;
    assert_eq!(status, StatusCode::CONFLICT, "{answer}");
    sqlx::query("UPDATE users SET is_active=false WHERE id=$1")
        .bind(uid(PATIENT_USER_ID))
        .execute(&pool)
        .await
        .unwrap();
    // Their record lists what is still booked, until it is cancelled.
    let record = format!("/api/v1/admin/patients/{PATIENT_PROFILE_ID}/dossier");
    let open = json_body(get(&app, &record, Some(&admin)).await).await;
    let open = &open["data"];
    assert_eq!(open["account_active"], false);
    assert_eq!(open["open_bookings_count"], 1);
    let listed = &open["open_bookings"][0];
    assert_eq!(listed["appointment_id"], booking.to_string());
    assert_eq!(listed["patient_id"], PATIENT_PROFILE_ID);
    assert!(listed["doctor_name"].as_str().unwrap().starts_with("Dr."));
    assert!(listed["start_time"].is_string());
    let (status, answer) = cancel(&app, &admin, booking, body).await;
    assert_eq!(status, StatusCode::OK, "{answer}");
    let after = json_body(get(&app, &record, Some(&admin)).await).await;
    assert_eq!(after["data"]["open_bookings"], json!([]));
    let doctor_reads = ("DOCTOR".to_string(), "Ushauri umeghairiwa".to_string());
    assert_eq!(told(&pool, booking).await[0], doctor_reads);
    let someone = fresh_patient_token(&pool).await;
    assert_eq!(
        book(&app, &someone, &schedule_booking(slot)).await,
        StatusCode::CREATED
    );
}

#[sqlx::test(migrations = "./migrations")]
async fn only_a_founding_admin_and_only_what_is_still_ahead(pool: PgPool) {
    let (app, pool) = test_app(pool).await;
    let admin = make_token(uid(ADMIN_USER_ID), "ADMIN");
    let patient = make_token(uid(PATIENT_USER_ID), "PATIENT");
    let doctor = make_token(uid(DOCTOR1_USER_ID), "DOCTOR");
    let (booking, slot) = book_and_confirm(&app, &patient).await;
    withdraw(&pool).await;
    let good = json!({"reason": REASON});
    for token in [&patient, &doctor] {
        let (status, _) = cancel(&app, token, booking, good.clone()).await;
        assert_eq!(status, StatusCode::FORBIDDEN);
    }
    for bad in [
        json!({}),
        json!({"reason": "short"}),
        json!({"reason": "          "}),
        json!({"reason": "x".repeat(301)}),
        json!({"reason": "<script>alert(1)</script>"}),
        json!({"reason": REASON, "status": "COMPLETED"}),
    ] {
        let (status, _) = cancel(&app, &admin, booking, bad.clone()).await;
        assert!(status.is_client_error(), "{bad}");
    }
    let (status, _) = cancel(&app, &admin, Uuid::new_v4(), good.clone()).await;
    assert_eq!(status, StatusCode::NOT_FOUND);
    for past in ["IN_CONSULTATION", "COMPLETED", "EXPIRED"] {
        sqlx::query("UPDATE appointments SET status=$2::appointment_status_enum WHERE id=$1")
            .bind(booking)
            .bind(past)
            .execute(&pool)
            .await
            .unwrap();
        let (status, _) = cancel(&app, &admin, booking, good.clone()).await;
        assert_eq!(status, StatusCode::CONFLICT, "{past}");
        assert_eq!(stored(&pool, booking).await.0, past);
    }
    sqlx::query("UPDATE appointments SET status='CONFIRMED' WHERE id=$1")
        .bind(booking)
        .execute(&pool)
        .await
        .unwrap();
    sqlx::query(
        "UPDATE doctor_schedule_slots SET start_time='2020-01-01T08:00:00Z', \
         end_time='2020-01-01T08:15:00Z' WHERE id=$1",
    )
    .bind(slot)
    .execute(&pool)
    .await
    .unwrap();
    let (status, _) = cancel(&app, &admin, booking, good).await;
    assert_eq!(status, StatusCode::CONFLICT, "its time has passed");
    assert!(told(&pool, booking).await.is_empty());
}

/// Two Admins, or one double click, at the same moment.
#[sqlx::test(migrations = "./migrations")]
async fn two_cancellations_at_once_are_one(pool: PgPool) {
    let (app, pool) = test_app(pool).await;
    let admin = make_token(uid(ADMIN_USER_ID), "ADMIN");
    let patient = make_token(uid(PATIENT_USER_ID), "PATIENT");
    let (booking, _) = book_and_confirm(&app, &patient).await;
    withdraw(&pool).await;
    let send = || cancel(&app, &admin, booking, json!({"reason": REASON}));
    let (a, b) = tokio::join!(send(), send());
    let mut answers = [a.0, b.0];
    answers.sort();
    assert_eq!(answers, [StatusCode::OK, StatusCode::CONFLICT]);
    assert_eq!(told(&pool, booking).await.len(), 2);
}
