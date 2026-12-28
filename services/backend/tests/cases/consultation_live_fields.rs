// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

//! What the Patient app shows around a video consultation (product owner,
//! 2026-12-28): "Your doctor has joined" in the waiting room, and the
//! doctor's messages after the call. Both are for display only.
use super::*;

async fn report(app: &axum::Router, appointment: Uuid, token: &str, event: &str) {
    let uri = format!("/api/v1/consultations/{appointment}/telemetry/events");
    let body = serde_json::json!({"events": [{"event_type": event}]});
    let status = post(app, &uri, Some(token), &body).await.status();
    assert!(status.is_success(), "{event}: {status}");
}

async fn detail(app: &axum::Router, appointment: Uuid, token: &str) -> Value {
    let uri = format!("/api/v1/appointments/{appointment}");
    let answer = get(app, &uri, Some(token)).await;
    assert_eq!(answer.status(), StatusCode::OK);
    json_body(answer).await["data"].clone()
}

#[sqlx::test(migrations = "./migrations")]
async fn the_waiting_room_is_told_when_the_doctor_is_in_the_call(pool: PgPool) {
    let (app, pool) = test_app(pool).await;
    let patient = make_token(uid(PATIENT_USER_ID), "PATIENT");
    let doctor = make_token(uid(DOCTOR1_USER_ID), "DOCTOR");
    let (appointment, _) = book_and_confirm(&app, &patient).await;
    open_clinical_window(&pool, appointment).await;
    let in_call = || async { detail(&app, appointment, &patient).await["doctor_in_call"].clone() };
    assert_eq!(in_call().await, false);

    // The patient cannot make the doctor appear.
    report(&app, appointment, &patient, "DOCTOR_JOINED").await;
    assert_eq!(in_call().await, false);

    // It follows the doctor's own reports; the patient's change nothing.
    for (who, event, expected) in [
        (&doctor, "DOCTOR_JOINED", true),
        (&patient, "PATIENT_JOINED", true),
        (&patient, "PATIENT_DISCONNECTED", true),
        (&doctor, "DOCTOR_RECONNECTING", false),
        (&doctor, "DOCTOR_RECONNECTED", true),
        (&doctor, "NETWORK_DEGRADED", true),
        (&doctor, "DOCTOR_DISCONNECTED", false),
        (&doctor, "DOCTOR_JOINED", true),
    ] {
        report(&app, appointment, who, event).await;
        assert_eq!(in_call().await, expected, "after {event}");
    }

    // End call counts even when the app's last report is lost, until the
    // doctor comes back.
    let end = format!("/api/v1/consultations/{appointment}/end-call");
    let ended = post(&app, &end, Some(&doctor), &serde_json::json!({})).await;
    assert_eq!(ended.status(), StatusCode::OK);
    assert_eq!(in_call().await, false);
    report(&app, appointment, &doctor, "DOCTOR_JOINED").await;
    assert_eq!(in_call().await, true);

    // A phone that died in the call does not promise a doctor for ever.
    sqlx::query(
        "UPDATE consultation_telemetry_events SET created_at = created_at - interval '31 minutes'",
    )
    .execute(&pool)
    .await
    .unwrap();
    sqlx::query("UPDATE consultation_sessions SET call_ended_at = NULL WHERE appointment_id = $1")
        .bind(appointment)
        .execute(&pool)
        .await
        .unwrap();
    assert_eq!(in_call().await, false);

    // Display only: the booking and the recovery rules are untouched.
    let now = detail(&app, appointment, &patient).await;
    assert_eq!(now["status"], "CONFIRMED");
    assert_eq!(now["doctor_present"], false);
    assert_eq!(now["consultation_recovery_state"], "NONE");

    // Nobody else learns anything about this consultation.
    let stranger = fresh_patient_token(&pool).await;
    let uri = format!("/api/v1/appointments/{appointment}");
    let refused = get(&app, &uri, Some(&stranger)).await;
    assert_eq!(refused.status(), StatusCode::NOT_FOUND);
}

/// An app that was killed cannot say that it left. The newer ones say once a
/// minute that they are still there.
#[sqlx::test(migrations = "./migrations")]
async fn a_doctor_page_that_went_quiet_is_no_longer_in_the_call(pool: PgPool) {
    let (_, pool, state) = test_app_and_state(pool).await;
    let redis = state.redis.clone();
    let app = hellodoctor_backend::api::create_router(state);
    let patient = make_token(uid(PATIENT_USER_ID), "PATIENT");
    let doctor = make_token(uid(DOCTOR1_USER_ID), "DOCTOR");
    let (appointment, _) = book_and_confirm(&app, &patient).await;
    open_clinical_window(&pool, appointment).await;
    let in_call = || async { detail(&app, appointment, &patient).await["doctor_in_call"].clone() };
    let still_here = |token: String| {
        let app = app.clone();
        async move {
            let uri = format!("/api/v1/consultations/{appointment}/telemetry/events");
            let body = serde_json::json!({"events": []});
            let status = post(&app, &uri, Some(&token), &body).await.status();
            assert!(status.is_success(), "{status}");
        }
    };
    let three_minutes_pass = || async {
        let mut redis = redis.get().await.unwrap();
        let at = chrono::Utc::now().timestamp() - 180;
        let _: () = deadpool_redis::redis::cmd("SET")
            .arg(format!("doctor-still-here:{appointment}"))
            .arg(at)
            .query_async(&mut redis)
            .await
            .unwrap();
    };

    // Saying "still here" is not joining.
    still_here(doctor.clone()).await;
    assert_eq!(in_call().await, false);
    report(&app, appointment, &doctor, "DOCTOR_JOINED").await;
    assert_eq!(in_call().await, true);
    still_here(doctor.clone()).await;
    assert_eq!(in_call().await, true);

    three_minutes_pass().await;
    assert_eq!(in_call().await, false);
    // The patient cannot say it for the doctor.
    still_here(patient.clone()).await;
    assert_eq!(in_call().await, false);
    // Back again, and also with an app that never says it.
    still_here(doctor.clone()).await;
    assert_eq!(in_call().await, true);
    three_minutes_pass().await;
    report(&app, appointment, &doctor, "DOCTOR_JOINED").await;
    assert_eq!(in_call().await, true);
}

/// Doctor Web used to say only that it had started and ended a call, and a
/// phone's "joined" can get lost: both leave a later report behind.
#[sqlx::test(migrations = "./migrations")]
async fn a_call_counts_as_joined_when_that_report_was_lost(pool: PgPool) {
    let (app, pool) = test_app(pool).await;
    let patient = make_token(uid(PATIENT_USER_ID), "PATIENT");
    let doctor = make_token(uid(DOCTOR1_USER_ID), "DOCTOR");
    let (appointment, _) = book_and_confirm(&app, &patient).await;
    open_clinical_window(&pool, appointment).await;
    let in_call = || async { detail(&app, appointment, &patient).await["doctor_in_call"].clone() };
    let rx = format!("/api/v1/consultations/{appointment}/prescription");
    let page = serde_json::json!({"base64_photo": minimal_jpeg_base64()});
    let send = || async { post(&app, &rx, Some(&doctor), &page).await.status() };
    let joined = "SELECT event_type FROM consultation_telemetry_events \
                   WHERE event_type LIKE '%\\_JOINED' ORDER BY 1";

    // A quality report says nothing about being in the call, and nobody can
    // report the other side.
    report(&app, appointment, &patient, "NETWORK_DEGRADED").await;
    report(&app, appointment, &patient, "CALL_ENDED").await;
    report(&app, appointment, &patient, "DOCTOR_RECONNECTED").await;
    assert_eq!(in_call().await, false);

    report(&app, appointment, &doctor, "CALL_INITIATED").await;
    assert_eq!(in_call().await, true);
    assert_eq!(send().await, StatusCode::CONFLICT);
    report(&app, appointment, &patient, "PATIENT_RECONNECTED").await;
    report(&app, appointment, &patient, "PATIENT_DISCONNECTED").await;
    report(&app, appointment, &doctor, "CALL_ENDED").await;
    assert_eq!(in_call().await, false);

    let rows: Vec<String> = sqlx::query_scalar(joined).fetch_all(&pool).await.unwrap();
    assert_eq!(rows, ["DOCTOR_JOINED", "PATIENT_JOINED"]);
    assert_eq!(send().await, StatusCode::CREATED);
}

/// The doctor's page counts letters, so the server does too.
#[sqlx::test(migrations = "./migrations")]
async fn prescription_notes_are_counted_in_letters(pool: PgPool) {
    let (app, pool) = test_app(pool).await;
    let patient = make_token(uid(PATIENT_USER_ID), "PATIENT");
    let doctor = make_token(uid(DOCTOR1_USER_ID), "DOCTOR");
    let (appointment, _) = book_and_confirm(&app, &patient).await;
    open_clinical_window(&pool, appointment).await;
    start_consultation(&pool, appointment).await;
    let uri = format!("/api/v1/consultations/{appointment}/prescription");
    for (letters, expected) in [
        (4001, StatusCode::UNPROCESSABLE_ENTITY),
        (4000, StatusCode::CREATED),
    ] {
        let page = serde_json::json!({
            "base64_photo": minimal_jpeg_base64(),
            "doctor_notes": "é".repeat(letters)
        });
        let status = post(&app, &uri, Some(&doctor), &page).await.status();
        assert_eq!(status, expected, "{letters}");
    }
}

#[sqlx::test(migrations = "./migrations")]
async fn the_patient_list_says_when_a_consultation_has_messages(pool: PgPool) {
    let (app, pool) = test_app(pool).await;
    let patient = make_token(uid(PATIENT_USER_ID), "PATIENT");
    let (appointment, _) = book_and_confirm(&app, &patient).await;
    open_clinical_window(&pool, appointment).await;
    let has_messages = || async {
        let answer = get(&app, "/api/v1/patients/me/appointments", Some(&patient)).await;
        assert_eq!(answer.status(), StatusCode::OK);
        let list = json_body(answer).await["data"].clone();
        let id = appointment.to_string();
        let row = list.as_array().unwrap().iter().find(|r| r["id"] == *id);
        row.unwrap()["chat_has_messages"].clone()
    };
    assert_eq!(has_messages().await, false);

    sqlx::query(
        "INSERT INTO chat_conversations(appointment_id,patient_id,doctor_id,expires_at) \
         SELECT id,patient_id,doctor_id,NOW()+INTERVAL '1 hour' FROM appointments WHERE id=$1 \
         ON CONFLICT (appointment_id) DO NOTHING",
    )
    .bind(appointment)
    .execute(&pool)
    .await
    .unwrap();
    assert_eq!(has_messages().await, false, "an empty chat is not a chat");

    sqlx::query(
        "INSERT INTO chat_messages(conversation_id,sender_id,content) \
         SELECT id,$2,'Take care' FROM chat_conversations WHERE appointment_id=$1",
    )
    .bind(appointment)
    .bind(uid(DOCTOR1_USER_ID))
    .execute(&pool)
    .await
    .unwrap();
    assert_eq!(has_messages().await, true);
}
