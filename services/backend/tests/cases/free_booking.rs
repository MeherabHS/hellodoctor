//! Free booking: every booking is CONFIRMED at once with no payment step
//! (`AppointmentService::book_appointment`; payment integration removed in
//! migration 20261222000024).
//! `use super::*;` pulls in `test_app`/`test_app_with_config`, `test_config`,
//! the HTTP helpers, and the seeded `DOCTOR1_*`/`PATIENT_*` identities, the
//! same way `profile_pictures.rs`/`schedule_exclusivity.rs` do.
use super::*;

#[sqlx::test(migrations = "./migrations")]
async fn test_free_booking_requires_no_gateway_and_creates_no_transaction(pool: PgPool) {
    let (app, pool) = test_app(pool).await;
    let patient_token = fresh_patient_token(&pool).await;

    let res_slots = get(
        &app,
        &format!("/api/v1/doctors/{DOCTOR1_PROFILE_ID}/slots"),
        Some(&patient_token),
    )
    .await;
    assert_eq!(res_slots.status(), StatusCode::OK);
    let slot_id = Uuid::parse_str(
        json_body(res_slots).await["data"][0]["id"]
            .as_str()
            .unwrap(),
    )
    .unwrap();

    let res_book = post_idem(
        &app,
        "/api/v1/appointments/book",
        Some(&patient_token),
        &serde_json::json!({
            "doctor_id": DOCTOR1_PROFILE_ID,
            "slot_id": slot_id,
            "modality": "VIDEO",
            "chief_complaint": "Free booking"
        }),
        &Uuid::new_v4().to_string(),
    )
    .await;
    assert_eq!(res_book.status(), StatusCode::CREATED);
    let body = json_body(res_book).await;
    assert_eq!(body["data"]["status"], "CONFIRMED");
    // The booking contract carries no payment fields at all.
    for key in [
        "payment_policy",
        "payment_session_id",
        "payment_redirect_url",
        "amount",
        "hold_expires_at",
    ] {
        assert!(
            body["data"].get(key).is_none(),
            "unexpected {key} in booking response"
        );
    }

    let apt_id = Uuid::parse_str(body["data"]["appointment_id"].as_str().unwrap()).unwrap();
    let apt = appointment_repo::find_by_id(&pool, apt_id)
        .await
        .unwrap()
        .unwrap();
    assert_eq!(apt.status, AppointmentStatus::Confirmed);

    // The payment schema is gone, not merely unused.
    let payment_tables: i64 = sqlx::query_scalar(
        "SELECT count(*) FROM pg_tables WHERE schemaname='public' AND tablename IN \
         ('transactions','doctor_wallets','payment_events','patient_payment_methods', \
          'platform_payment_methods','disbursement_items','financial_refund_requests')",
    )
    .fetch_one(&pool)
    .await
    .unwrap();
    assert_eq!(payment_tables, 0);

    let slot_status: String =
        sqlx::query_scalar("SELECT status::text FROM doctor_schedule_slots WHERE id=$1")
            .bind(slot_id)
            .fetch_one(&pool)
            .await
            .unwrap();
    assert_eq!(slot_status, "BOOKED");

    // The listing endpoint carries no fee or payment policy either.
    let res_list = get(
        &app,
        "/api/v1/patients/me/appointments?status=upcoming",
        Some(&patient_token),
    )
    .await;
    let list = json_body(res_list).await;
    let row = list["data"]
        .as_array()
        .unwrap()
        .iter()
        .find(|r| r["id"] == apt_id.to_string())
        .unwrap();
    assert_eq!(row["status"], "CONFIRMED");
    assert!(row.get("payment_policy").is_none() && row.get("consultation_fee").is_none());
}

#[sqlx::test(migrations = "./migrations")]
async fn test_free_booking_still_rejects_double_booking_the_same_slot(pool: PgPool) {
    let (app, pool) = test_app(pool).await;
    let patient_token = fresh_patient_token(&pool).await;
    let res_slots = get(
        &app,
        &format!("/api/v1/doctors/{DOCTOR1_PROFILE_ID}/slots"),
        Some(&patient_token),
    )
    .await;
    let slot_id = Uuid::parse_str(
        json_body(res_slots).await["data"][0]["id"]
            .as_str()
            .unwrap(),
    )
    .unwrap();
    let payload = serde_json::json!({
        "doctor_id": DOCTOR1_PROFILE_ID,
        "slot_id": slot_id,
        "modality": "VIDEO",
    });
    let first = post(
        &app,
        "/api/v1/appointments/book",
        Some(&patient_token),
        &payload,
    )
    .await;
    assert_eq!(first.status(), StatusCode::CREATED);
    let second = post(
        &app,
        "/api/v1/appointments/book",
        Some(&patient_token),
        &payload,
    )
    .await;
    assert_eq!(second.status(), StatusCode::CONFLICT);
}

/// Full free-booking clinical lifecycle: booking is immediately eligible
/// for Agora joining under the same existing consultation-authorization
/// rules, and completes.
#[sqlx::test(migrations = "./migrations")]
async fn test_free_booking_can_join_agora_and_complete(pool: PgPool) {
    let (app, pool) = test_app(pool).await;
    let patient_token = fresh_patient_token(&pool).await;
    let doctor1_token = make_token(uid(DOCTOR1_USER_ID), "DOCTOR");

    let res_slots = get(
        &app,
        &format!("/api/v1/doctors/{DOCTOR1_PROFILE_ID}/slots"),
        Some(&patient_token),
    )
    .await;
    let slot_id = Uuid::parse_str(
        json_body(res_slots).await["data"][0]["id"]
            .as_str()
            .unwrap(),
    )
    .unwrap();
    let res_book = post(
        &app,
        "/api/v1/appointments/book",
        Some(&patient_token),
        &serde_json::json!({"doctor_id": DOCTOR1_PROFILE_ID, "slot_id": slot_id, "modality": "VIDEO"}),
    )
    .await;
    assert_eq!(res_book.status(), StatusCode::CREATED);
    let apt_id = Uuid::parse_str(
        json_body(res_book).await["data"]["appointment_id"]
            .as_str()
            .unwrap(),
    )
    .unwrap();

    let res_rtc = post(
        &app,
        &format!("/api/v1/consultations/{apt_id}/rtc-token"),
        Some(&patient_token),
        &serde_json::json!({}),
    )
    .await;
    assert_eq!(res_rtc.status(), StatusCode::OK);
    let rtc_json = json_body(res_rtc).await;
    assert!(rtc_json["data"]["channel_name"]
        .as_str()
        .unwrap()
        .starts_with("rtc_"));

    start_consultation(&pool, apt_id).await;
    let res_comp = post(
        &app,
        &format!("/api/v1/consultations/{apt_id}/complete"),
        Some(&doctor1_token),
        &serde_json::json!({ "outcome": "COMPLETED_NO_RX" }),
    )
    .await;
    assert_eq!(res_comp.status(), StatusCode::OK);

    let apt = appointment_repo::find_by_id(&pool, apt_id)
        .await
        .unwrap()
        .unwrap();
    assert_eq!(apt.status, AppointmentStatus::Completed);

    // Retrying completion with the same outcome stays idempotent
    // (ALREADY_COMPLETED maps to a plain success).
    let res_retry = post(
        &app,
        &format!("/api/v1/consultations/{apt_id}/complete"),
        Some(&doctor1_token),
        &serde_json::json!({ "outcome": "COMPLETED_NO_RX" }),
    )
    .await;
    assert_eq!(res_retry.status(), StatusCode::OK);
}

pub(super) async fn first_bookable_slot(app: &axum::Router, token: &str) -> Uuid {
    let res = get(
        app,
        &format!("/api/v1/doctors/{DOCTOR1_PROFILE_ID}/slots"),
        Some(token),
    )
    .await;
    assert_eq!(res.status(), StatusCode::OK);
    Uuid::parse_str(json_body(res).await["data"][0]["id"].as_str().unwrap()).unwrap()
}

#[sqlx::test(migrations = "./migrations")]
async fn test_verified_doctor_is_listed_for_both_modalities_and_bookable(pool: PgPool) {
    let (app, pool) = test_app(pool).await;
    let patient_token = fresh_patient_token(&pool).await;

    let listed = get(&app, "/api/v1/doctors?modality=VIDEO", Some(&patient_token)).await;
    assert_eq!(listed.status(), StatusCode::OK);
    assert!(
        json_body(listed).await["data"]
            .as_array()
            .unwrap()
            .iter()
            .any(|d| d["id"] == DOCTOR1_PROFILE_ID),
        "a verified doctor is listed for VIDEO"
    );

    let slot_id = first_bookable_slot(&app, &patient_token).await;
    let res = post(
        &app,
        "/api/v1/appointments/book",
        Some(&patient_token),
        &serde_json::json!({"doctor_id": DOCTOR1_PROFILE_ID, "slot_id": slot_id, "modality": "VIDEO"}),
    )
    .await;
    assert_eq!(res.status(), StatusCode::CREATED);
    let body = json_body(res).await;
    assert_eq!(body["data"]["status"], "CONFIRMED");
}

#[sqlx::test(migrations = "./migrations")]
async fn test_free_booking_rejects_expired_cancelled_and_blocked_slots(pool: PgPool) {
    let (app, pool) = test_app(pool).await;
    let patient_token = fresh_patient_token(&pool).await;
    let doctor = Uuid::parse_str(DOCTOR1_PROFILE_ID).unwrap();

    // One slot per non-bookable condition, far from any seeded slot.
    let mut ids = Vec::new();
    for (offset_days, status) in [(-3i64, "AVAILABLE"), (40, "CANCELLED"), (41, "BLOCKED")] {
        let id = Uuid::new_v4();
        sqlx::query(
            "INSERT INTO doctor_schedule_slots (id, doctor_id, start_time, end_time, status, created_at) \
             VALUES ($1, $2, now() + make_interval(days => $3::int), now() + make_interval(days => $3::int, mins => 30), $4::slot_status_enum, now())",
        )
        .bind(id)
        .bind(doctor)
        .bind(offset_days as i32)
        .bind(status)
        .execute(&pool)
        .await
        .unwrap();
        ids.push(id);
    }

    // The patient-facing listing never offers any of them...
    let listing = json_body(
        get(
            &app,
            &format!("/api/v1/doctors/{DOCTOR1_PROFILE_ID}/slots"),
            Some(&patient_token),
        )
        .await,
    )
    .await;
    for id in &ids {
        assert!(!listing["data"]
            .as_array()
            .unwrap()
            .iter()
            .any(|s| s["id"] == id.to_string()));
    }
    // ...and the booking transaction itself rejects them (server-authoritative,
    // not merely hidden by the client).
    for id in ids {
        let res = post(
            &app,
            "/api/v1/appointments/book",
            Some(&patient_token),
            &serde_json::json!({"doctor_id": DOCTOR1_PROFILE_ID, "slot_id": id, "modality": "VIDEO"}),
        )
        .await;
        assert_eq!(res.status(), StatusCode::CONFLICT, "slot {id}");
    }
}

#[sqlx::test(migrations = "./migrations")]
async fn test_free_booking_requires_authentication(pool: PgPool) {
    let (app, pool) = test_app(pool).await;
    let patient_token = fresh_patient_token(&pool).await;
    let slot_id = first_bookable_slot(&app, &patient_token).await;
    let res = post(
        &app,
        "/api/v1/appointments/book",
        None,
        &serde_json::json!({"doctor_id": DOCTOR1_PROFILE_ID, "slot_id": slot_id, "modality": "VIDEO"}),
    )
    .await;
    assert_eq!(res.status(), StatusCode::UNAUTHORIZED);
}

// ---------------------------------------------------------------------------
// Consultation activation at booking (P0-B, 2026-11-13).
// `AppointmentService::ensure_consultation_activated` runs after every
// booking and in the participant-authorized repair in
// `GET /appointments/:id/conversation`.
// ---------------------------------------------------------------------------

async fn book_free(app: &axum::Router, token: &str, modality: &str) -> (Uuid, Uuid) {
    let slot_id = first_bookable_slot(app, token).await;
    let res = post_idem(
        app,
        "/api/v1/appointments/book",
        Some(token),
        &serde_json::json!({"doctor_id": DOCTOR1_PROFILE_ID, "slot_id": slot_id, "modality": modality}),
        &Uuid::new_v4().to_string(),
    )
    .await;
    assert_eq!(res.status(), StatusCode::CREATED);
    let body = json_body(res).await;
    assert_eq!(body["data"]["status"], "CONFIRMED");
    (
        Uuid::parse_str(body["data"]["appointment_id"].as_str().unwrap()).unwrap(),
        slot_id,
    )
}

/// Fixture-only: returns an appointment to the state of one confirmed before
/// booking-time activation existed (no conversation, no activation trace).
async fn remove_conversation_as_if_legacy(pool: &PgPool, apt_id: Uuid) {
    sqlx::query(
        "DELETE FROM consultation_trace_events WHERE conversation_id IN \
         (SELECT id FROM chat_conversations WHERE appointment_id = $1)",
    )
    .bind(apt_id)
    .execute(pool)
    .await
    .unwrap();
    sqlx::query("DELETE FROM chat_conversations WHERE appointment_id = $1")
        .bind(apt_id)
        .execute(pool)
        .await
        .unwrap();
}

async fn conversation_count(pool: &PgPool, apt_id: Uuid) -> i64 {
    sqlx::query_scalar("SELECT COUNT(*) FROM chat_conversations WHERE appointment_id = $1")
        .bind(apt_id)
        .fetch_one(pool)
        .await
        .unwrap()
}

async fn conversation_id_for(app: &axum::Router, token: &str, apt_id: Uuid) -> Uuid {
    let res = get(
        app,
        &format!("/api/v1/appointments/{apt_id}/conversation"),
        Some(token),
    )
    .await;
    assert_eq!(res.status(), StatusCode::OK);
    Uuid::parse_str(json_body(res).await["data"]["id"].as_str().unwrap()).unwrap()
}

#[sqlx::test(migrations = "./migrations")]
async fn test_free_chat_booking_activates_conversation_and_both_parties_exchange_messages(
    pool: PgPool,
) {
    let (app, pool) = test_app(pool).await;
    let patient = fresh_patient_token(&pool).await;
    let doctor = make_token(uid(DOCTOR1_USER_ID), "DOCTOR");

    // A verified doctor is discoverable for CHAT.
    let listed = get(&app, "/api/v1/doctors?modality=CHAT", Some(&patient)).await;
    assert!(json_body(listed).await["data"]
        .as_array()
        .unwrap()
        .iter()
        .any(|d| d["id"] == DOCTOR1_PROFILE_ID));

    let (apt_id, slot_id) = book_free(&app, &patient, "CHAT").await;
    assert_eq!(conversation_count(&pool, apt_id).await, 1);

    // A CHAT consultation can be messaged for 24 hours after its booked slot
    // ends (product owner, 2026-11-21; AppointmentService::chat_window_end).
    let (expires_at, slot_end): (chrono::DateTime<chrono::Utc>, chrono::DateTime<chrono::Utc>) =
        sqlx::query_as(
            "SELECT c.expires_at, s.end_time FROM chat_conversations c, doctor_schedule_slots s \
             WHERE c.appointment_id = $1 AND s.id = $2",
        )
        .bind(apt_id)
        .bind(slot_id)
        .fetch_one(&pool)
        .await
        .unwrap();
    assert!(expires_at >= slot_end + chrono::Duration::hours(24) - chrono::Duration::seconds(5));

    let conv = conversation_id_for(&app, &patient, apt_id).await;
    assert_eq!(conversation_id_for(&app, &doctor, apt_id).await, conv);

    for (token, text) in [(&patient, "Patient hello"), (&doctor, "Doctor reply")] {
        let res = post_idem(
            &app,
            &format!("/api/v1/chat/{conv}/messages"),
            Some(token),
            &serde_json::json!({"content": text}),
            &Uuid::new_v4().to_string(),
        )
        .await;
        assert!(res.status().is_success(), "send failed: {}", res.status());
    }
    for token in [&patient, &doctor] {
        let res = get(&app, &format!("/api/v1/chat/{conv}/messages"), Some(token)).await;
        assert_eq!(res.status(), StatusCode::OK);
        let messages = json_body(res).await["data"].as_array().unwrap().clone();
        let contents: Vec<&str> = messages
            .iter()
            .filter_map(|m| m["content"].as_str())
            .collect();
        assert!(contents.contains(&"Patient hello") && contents.contains(&"Doctor reply"));
    }
}

#[sqlx::test(migrations = "./migrations")]
async fn test_free_conversation_is_not_reachable_by_unrelated_accounts(pool: PgPool) {
    let (app, pool) = test_app(pool).await;
    let patient = fresh_patient_token(&pool).await;
    let (apt_id, _) = book_free(&app, &patient, "CHAT").await;
    let conv = conversation_id_for(&app, &patient, apt_id).await;

    let stranger = fresh_patient_token(&pool).await;
    let other_doctor = make_token(uid(DOCTOR2_USER_ID), "DOCTOR");
    for token in [&stranger, &other_doctor] {
        let lookup = get(
            &app,
            &format!("/api/v1/appointments/{apt_id}/conversation"),
            Some(token),
        )
        .await;
        assert_eq!(lookup.status(), StatusCode::NOT_FOUND);
        let read = get(&app, &format!("/api/v1/chat/{conv}/messages"), Some(token)).await;
        assert!(
            !read.status().is_success(),
            "unrelated account read the thread"
        );
        let send = post_idem(
            &app,
            &format!("/api/v1/chat/{conv}/messages"),
            Some(token),
            &serde_json::json!({"content": "intrusion"}),
            &Uuid::new_v4().to_string(),
        )
        .await;
        assert!(
            !send.status().is_success(),
            "unrelated account posted into the thread"
        );
    }
    let intrusions: i64 =
        sqlx::query_scalar("SELECT COUNT(*) FROM chat_messages WHERE conversation_id = $1")
            .bind(conv)
            .fetch_one(&pool)
            .await
            .unwrap();
    assert_eq!(intrusions, 0);
}

#[sqlx::test(migrations = "./migrations")]
async fn test_free_video_booking_gets_session_and_post_video_conversation(pool: PgPool) {
    let (app, pool) = test_app(pool).await;
    let patient = fresh_patient_token(&pool).await;
    let (apt_id, _) = book_free(&app, &patient, "VIDEO").await;
    assert_eq!(conversation_count(&pool, apt_id).await, 1);
    let sessions: i64 =
        sqlx::query_scalar("SELECT COUNT(*) FROM consultation_sessions WHERE appointment_id = $1")
            .bind(apt_id)
            .fetch_one(&pool)
            .await
            .unwrap();
    assert_eq!(sessions, 1);
    let conv = conversation_id_for(&app, &patient, apt_id).await;
    let send = post_idem(
        &app,
        &format!("/api/v1/chat/{conv}/messages"),
        Some(&patient),
        &serde_json::json!({"content": "Follow-up question after the call"}),
        &Uuid::new_v4().to_string(),
    )
    .await;
    assert!(send.status().is_success());
}

#[sqlx::test(migrations = "./migrations")]
async fn test_conversation_activation_is_idempotent_and_repairs_missing_conversations(
    pool: PgPool,
) {
    let (app, pool, state) = test_app_and_state(pool).await;
    let patient = fresh_patient_token(&pool).await;
    let (apt_id, _) = book_free(&app, &patient, "CHAT").await;

    // Simulate an appointment confirmed before booking-time activation existed.
    remove_conversation_as_if_legacy(&pool, apt_id).await;

    // An unrelated account cannot trigger activation through this appointment.
    let stranger = fresh_patient_token(&pool).await;
    let res = get(
        &app,
        &format!("/api/v1/appointments/{apt_id}/conversation"),
        Some(&stranger),
    )
    .await;
    assert_eq!(res.status(), StatusCode::NOT_FOUND);
    assert_eq!(conversation_count(&pool, apt_id).await, 0);

    // Concurrent activation converges on a single conversation.
    let (a, b, c) = tokio::join!(
        hellodoctor_backend::services::AppointmentService::ensure_consultation_activated(
            &state, apt_id
        ),
        hellodoctor_backend::services::AppointmentService::ensure_consultation_activated(
            &state, apt_id
        ),
        hellodoctor_backend::services::AppointmentService::ensure_consultation_activated(
            &state, apt_id
        ),
    );
    a.unwrap();
    b.unwrap();
    c.unwrap();
    assert_eq!(conversation_count(&pool, apt_id).await, 1);

    // The participant's lookup repairs it if missing, and is stable afterwards.
    remove_conversation_as_if_legacy(&pool, apt_id).await;
    let first = conversation_id_for(&app, &patient, apt_id).await;
    let second = conversation_id_for(&app, &patient, apt_id).await;
    assert_eq!(first, second);
    assert_eq!(conversation_count(&pool, apt_id).await, 1);
}

#[sqlx::test(migrations = "./migrations")]
async fn test_appointment_detail_carries_routing_fields_for_owner_only(pool: PgPool) {
    let (app, pool) = test_app(pool).await;
    let patient = fresh_patient_token(&pool).await;
    let (apt_id, slot_id) = book_free(&app, &patient, "CHAT").await;

    let res = get(
        &app,
        &format!("/api/v1/appointments/{apt_id}"),
        Some(&patient),
    )
    .await;
    assert_eq!(res.status(), StatusCode::OK);
    let data = json_body(res).await["data"].clone();
    assert_eq!(data["status"], "CONFIRMED");
    assert_eq!(data["modality"], "CHAT");
    assert!(data["doctor_display_name"]
        .as_str()
        .is_some_and(|s| !s.is_empty()));
    assert!(data["primary_specialty"].is_string());
    let slot_start: chrono::DateTime<chrono::Utc> =
        sqlx::query_scalar("SELECT start_time FROM doctor_schedule_slots WHERE id = $1")
            .bind(slot_id)
            .fetch_one(&pool)
            .await
            .unwrap();
    let returned = chrono::DateTime::parse_from_rfc3339(data["start_time"].as_str().unwrap())
        .unwrap()
        .with_timezone(&chrono::Utc);
    assert_eq!(returned, slot_start);
    // Chat has no RTC room: the server's own join policy says so.
    assert_eq!(data["join"]["reason"], "NOT_VIDEO");
    assert!(data["join"]["server_time"].is_string());

    let stranger = fresh_patient_token(&pool).await;
    let res = get(
        &app,
        &format!("/api/v1/appointments/{apt_id}"),
        Some(&stranger),
    )
    .await;
    assert_eq!(res.status(), StatusCode::NOT_FOUND);
}

/// The booking emails both sides: the patient's
/// confirmation and the Doctor's "new consultation booked". The Doctor's
/// email shows the time and reference, never the complaint or patient name.
#[sqlx::test(migrations = "./migrations")]
async fn test_free_booking_emails_the_patient_and_the_doctor(pool: PgPool) {
    let (_, pool, mut state) = test_app_and_state(pool).await;
    let transport = capture_transport();
    state.email_transport = transport.clone();
    let app = hellodoctor_backend::api::create_router(state);
    let patient_token = fresh_patient_token(&pool).await;
    sqlx::query(
        "UPDATE users SET email = 'free.patient@example.test' \
          WHERE id = (SELECT user_id FROM patient_profiles WHERE full_name = 'Race Test Patient' \
                      ORDER BY created_at DESC LIMIT 1)",
    )
    .execute(&pool)
    .await
    .unwrap();
    let doctor_email: String = sqlx::query_scalar(
        "SELECT u.email FROM doctor_profiles d JOIN users u ON u.id = d.user_id WHERE d.id = $1",
    )
    .bind(uid(DOCTOR1_PROFILE_ID))
    .fetch_one(&pool)
    .await
    .unwrap();
    let slot_id = first_bookable_slot(&app, &patient_token).await;
    let booked = post_idem(
        &app,
        "/api/v1/appointments/book",
        Some(&patient_token),
        &serde_json::json!({
            "doctor_id": DOCTOR1_PROFILE_ID,
            "slot_id": slot_id,
            "modality": "VIDEO",
            "chief_complaint": "Persistent cough at night"
        }),
        &Uuid::new_v4().to_string(),
    )
    .await;
    assert_eq!(booked.status(), StatusCode::CREATED);
    wait_for_sent_emails(
        &pool,
        &["CONSULTATION_CONFIRMED", "CONSULTATION_BOOKED_DOCTOR"],
    )
    .await;

    let mut queued: Vec<(String, String)> = sqlx::query_as(
        "SELECT email_type, recipient_email FROM email_outbox \
          WHERE email_type IN ('CONSULTATION_CONFIRMED', 'CONSULTATION_BOOKED_DOCTOR')",
    )
    .fetch_all(&pool)
    .await
    .unwrap();
    queued.sort();
    assert_eq!(
        queued,
        vec![
            (
                "CONSULTATION_BOOKED_DOCTOR".to_string(),
                doctor_email.clone()
            ),
            (
                "CONSULTATION_CONFIRMED".to_string(),
                "free.patient@example.test".to_string()
            ),
        ]
    );
    let sent = transport.sent.lock().unwrap().clone();
    let doctor_mail = sent
        .iter()
        .find(|m| m.0 == doctor_email)
        .expect("the Doctor's email was sent");
    assert_eq!(
        doctor_mail.1,
        "A new consultation has been booked with you."
    );
    for body in [&doctor_mail.2, &doctor_mail.3] {
        assert!(
            !body.contains("cough"),
            "no complaint in the Doctor's email"
        );
        assert!(
            !body.contains("Race Test Patient"),
            "no patient name in the Doctor's email"
        );
        assert!(body.contains("Video consultation") && body.contains("EAT"));
    }
    assert!(sent.iter().any(
        |m| m.0 == "free.patient@example.test" && m.1 == "You're booked! Your care, your way."
    ));
}

/// Several different patients press "Book" on the same slot at the
/// same instant: the slot's row lock (`doctor_repo::try_lock_slot`) admits
/// exactly one; every other attempt gets 409 (or is shed by admission
/// control before reaching the database). No duplicate appointment, and the
/// slot ends BOOKED. Added 2026-11-17: the existing double-booking test books twice as one patient, one after the
/// other, so simultaneous attempts by different patients were untested.
async fn free_simultaneous_bookings_have_one_winner(pool: PgPool, attempts: usize) {
    let (app, pool) = test_app(pool).await;
    let slot_id = schedule_slot_fixture(&app, &pool, "AVAILABLE", 0).await;
    let mut tokens = Vec::with_capacity(attempts);
    for _ in 0..attempts {
        tokens.push(fresh_patient_token(&pool).await);
    }
    // The Patient app's own payload.
    let payload = serde_json::json!({
        "doctor_id": DOCTOR1_PROFILE_ID,
        "slot_id": slot_id,
        "modality": "VIDEO",
    });

    let mut handles = Vec::with_capacity(attempts);
    for token in tokens {
        let app = app.clone();
        let payload = payload.clone();
        handles.push(tokio::spawn(async move {
            post_idem(
                &app,
                "/api/v1/appointments/book",
                Some(&token),
                &payload,
                &Uuid::new_v4().to_string(),
            )
            .await
        }));
    }
    let (mut created, mut conflicts, mut shed) = (0, 0, 0);
    for h in handles {
        let response = h.await.unwrap();
        match response.status() {
            StatusCode::CREATED => {
                let body = json_body(response).await;
                assert_eq!(body["data"]["status"], "CONFIRMED");
                created += 1;
            }
            StatusCode::CONFLICT => conflicts += 1,
            _ => {
                assert_controlled_shedding(response).await;
                shed += 1;
            }
        }
    }
    assert_eq!(
        created, 1,
        "exactly one of {attempts} simultaneous bookings wins"
    );
    assert_eq!(
        conflicts + shed,
        attempts - 1,
        "every other attempt is told the slot is taken, or shed before any work"
    );
    assert!(conflicts >= 1, "at least one loser reached the slot lock");

    let slot_status: String =
        sqlx::query_scalar("SELECT status::text FROM doctor_schedule_slots WHERE id=$1")
            .bind(slot_id)
            .fetch_one(&pool)
            .await
            .unwrap();
    assert_eq!(slot_status, "BOOKED");
    let appointments: i64 =
        sqlx::query_scalar("SELECT COUNT(*) FROM appointments WHERE slot_id=$1")
            .bind(slot_id)
            .fetch_one(&pool)
            .await
            .unwrap();
    assert_eq!(appointments, 1, "no duplicate appointment for the slot");
}

#[sqlx::test(migrations = "./migrations")]
async fn test_free_two_patients_booking_one_slot_at_once_one_wins(pool: PgPool) {
    free_simultaneous_bookings_have_one_winner(pool, 2).await;
}

#[sqlx::test(migrations = "./migrations")]
async fn test_free_fifty_patients_booking_one_slot_at_once_one_wins(pool: PgPool) {
    free_simultaneous_bookings_have_one_winner(pool, 50).await;
}

/// Sends a chat message and returns its id and server send time.
async fn send_chat(
    app: &axum::Router,
    token: &str,
    conv: Uuid,
    text: &str,
) -> (Uuid, chrono::DateTime<chrono::Utc>) {
    let res = post_idem(
        app,
        &format!("/api/v1/chat/{conv}/messages"),
        Some(token),
        &serde_json::json!({ "content": text }),
        &Uuid::new_v4().to_string(),
    )
    .await;
    assert!(res.status().is_success(), "send failed: {}", res.status());
    let body = json_body(res).await;
    (
        Uuid::parse_str(body["data"]["id"].as_str().unwrap()).unwrap(),
        body["data"]["sent_at"].as_str().unwrap().parse().unwrap(),
    )
}

/// The other party's read-up-to time from a messages poll, if any.
async fn read_up_to(
    app: &axum::Router,
    token: &str,
    conv: Uuid,
) -> Option<chrono::DateTime<chrono::Utc>> {
    let res = get(app, &format!("/api/v1/chat/{conv}/messages"), Some(token)).await;
    assert_eq!(res.status(), StatusCode::OK);
    res.headers()
        .get("x-chat-read-up-to")
        .map(|v| v.to_str().unwrap().parse().unwrap())
}

async fn mark_read(
    app: &axum::Router,
    token: &str,
    conv: Uuid,
    message: Uuid,
) -> axum::http::Response<axum::body::Body> {
    post(
        app,
        &format!("/api/v1/chat/{conv}/read"),
        Some(token),
        &serde_json::json!({ "up_to_message_id": message }),
    )
    .await
}

/// Read receipts (2026-11-17): the doctor reading the patient's message shows
/// up on the patient's next poll as a read-up-to time, carried in a header so
/// the message body is unchanged. Markers only move forward, and no message
/// row is modified (messages are immutable clinical records).
#[sqlx::test(migrations = "./migrations")]
async fn test_chat_read_receipt_reaches_the_sender_on_their_next_poll(pool: PgPool) {
    let (app, pool) = test_app(pool).await;
    let patient = fresh_patient_token(&pool).await;
    let doctor = make_token(uid(DOCTOR1_USER_ID), "DOCTOR");
    let (apt_id, _) = book_free(&app, &patient, "CHAT").await;
    let conv = conversation_id_for(&app, &patient, apt_id).await;

    let (first, first_at) = send_chat(&app, &patient, conv, "First").await;
    let (second, second_at) = send_chat(&app, &patient, conv, "Second").await;
    assert_eq!(read_up_to(&app, &patient, conv).await, None, "not read yet");

    // The doctor reads up to the second message.
    let res = mark_read(&app, &doctor, conv, second).await;
    assert_eq!(res.status(), StatusCode::OK);
    assert_eq!(read_up_to(&app, &patient, conv).await, Some(second_at));
    // The receipt is about the doctor's reading, not the patient's.
    assert_eq!(read_up_to(&app, &doctor, conv).await, None);

    // Marking an earlier message later never moves the receipt backwards.
    assert_eq!(
        mark_read(&app, &doctor, conv, first).await.status(),
        StatusCode::OK
    );
    assert_eq!(read_up_to(&app, &patient, conv).await, Some(second_at));
    assert!(first_at <= second_at);

    // The patient reading the doctor's reply is visible to the doctor.
    let (reply, reply_at) = send_chat(&app, &doctor, conv, "Reply").await;
    assert_eq!(
        mark_read(&app, &patient, conv, reply).await.status(),
        StatusCode::OK
    );
    assert_eq!(read_up_to(&app, &doctor, conv).await, Some(reply_at));

    // Message rows themselves were never modified.
    let flipped: i64 = sqlx::query_scalar(
        "SELECT count(*) FROM chat_messages WHERE conversation_id = $1 AND is_read",
    )
    .bind(conv)
    .fetch_one(&pool)
    .await
    .unwrap();
    assert_eq!(flipped, 0);
}

/// Only the conversation's own patient and doctor can record that they read
/// it, and only with a message from that conversation: an unrelated patient
/// cannot see the conversation (404), an admin viewing it never marks it read
/// (403), and a message id from another conversation is refused (404).
#[sqlx::test(migrations = "./migrations")]
async fn test_chat_read_receipts_refuse_outsiders_admins_and_foreign_messages(pool: PgPool) {
    let (app, pool) = test_app(pool).await;
    let patient = fresh_patient_token(&pool).await;
    let other = fresh_patient_token(&pool).await;
    let admin = make_token(uid(ADMIN_USER_ID), "ADMIN");
    let (apt_id, _) = book_free(&app, &patient, "CHAT").await;
    let conv = conversation_id_for(&app, &patient, apt_id).await;
    let (msg, _) = send_chat(&app, &patient, conv, "Hello").await;

    assert_eq!(
        mark_read(&app, &other, conv, msg).await.status(),
        StatusCode::NOT_FOUND
    );
    assert_eq!(
        mark_read(&app, &admin, conv, msg).await.status(),
        StatusCode::FORBIDDEN
    );

    let (other_apt, _) = book_free(&app, &other, "CHAT").await;
    let other_conv = conversation_id_for(&app, &other, other_apt).await;
    let (foreign, _) = send_chat(&app, &other, other_conv, "Elsewhere").await;
    assert_eq!(
        mark_read(&app, &patient, conv, foreign).await.status(),
        StatusCode::NOT_FOUND
    );

    let markers: i64 = sqlx::query_scalar("SELECT count(*) FROM chat_read_markers")
        .fetch_one(&pool)
        .await
        .unwrap();
    assert_eq!(markers, 0, "no refused attempt left a marker behind");
}

/// `GET /chat/unread`: the total and each conversation's number.
async fn unread(app: &axum::Router, token: &str, query: &str) -> (i64, Vec<(Uuid, Uuid, i64)>) {
    let res = get(app, &format!("/api/v1/chat/unread{query}"), Some(token)).await;
    assert_eq!(res.status(), StatusCode::OK);
    let body = json_body(res).await;
    let id = |v: &serde_json::Value| Uuid::parse_str(v.as_str().unwrap()).unwrap();
    let each: Vec<_> = body["data"]["conversations"]
        .as_array()
        .unwrap()
        .iter()
        .map(|c| {
            (
                id(&c["conversation_id"]),
                id(&c["appointment_id"]),
                c["unread_count"].as_i64().unwrap(),
            )
        })
        .collect();
    (body["data"]["total"].as_i64().unwrap(), each)
}

/// The red number in the apps (2026-12-26): only what the other party sent
/// after the caller's own read marker counts, and reading clears it.
#[sqlx::test(migrations = "./migrations")]
async fn test_chat_unread_counts_the_other_partys_messages_until_they_are_read(pool: PgPool) {
    let (app, pool) = test_app(pool).await;
    let patient = fresh_patient_token(&pool).await;
    let doctor = make_token(uid(DOCTOR1_USER_ID), "DOCTOR");
    let (apt_id, _) = book_free(&app, &patient, "CHAT").await;
    let conv = conversation_id_for(&app, &patient, apt_id).await;
    let (before, _) = unread(&app, &doctor, "").await;
    assert_eq!(unread(&app, &patient, "").await, (0, vec![]));

    // One's own messages never count for oneself.
    let (first, _) = send_chat(&app, &patient, conv, "One").await;
    let (second, _) = send_chat(&app, &patient, conv, "Two").await;
    assert_eq!(unread(&app, &patient, "").await, (0, vec![]));
    let (total, each) = unread(&app, &doctor, "").await;
    assert_eq!(total, before + 2);
    assert!(each.contains(&(conv, apt_id, 2)));

    // Read halfway, then to the end; looking at the number reads nothing.
    mark_read(&app, &doctor, conv, first).await;
    for _ in 0..2 {
        let (_, each) = unread(&app, &doctor, "").await;
        assert!(each.contains(&(conv, apt_id, 1)));
    }
    mark_read(&app, &doctor, conv, second).await;
    let (total, each) = unread(&app, &doctor, "").await;
    assert_eq!(total, before);
    assert!(each.iter().all(|(id, _, _)| *id != conv));

    // The answer counts for the patient alone, and so does what comes later.
    let (reply, _) = send_chat(&app, &doctor, conv, "Reply").await;
    assert_eq!(
        unread(&app, &patient, "").await,
        (1, vec![(conv, apt_id, 1)])
    );
    assert_eq!(unread(&app, &doctor, "").await.0, before);
    mark_read(&app, &patient, conv, reply).await;
    assert_eq!(unread(&app, &patient, "").await, (0, vec![]));
    send_chat(&app, &doctor, conv, "One more").await;
    assert_eq!(unread(&app, &patient, "").await.0, 1);

    // A conversation quiet for a month no longer keeps a number on screen.
    sqlx::query(
        "UPDATE chat_conversations SET last_message_at = now() - interval '31 days' WHERE id = $1",
    )
    .bind(conv)
    .execute(&pool)
    .await
    .unwrap();
    assert_eq!(unread(&app, &patient, "").await, (0, vec![]));
}

/// Nobody sees another person's number: not another patient, not another
/// doctor, not through someone else's profile, and not admins or anonymous
/// callers. A guardian sees a dependant's chat only when acting for them.
#[sqlx::test(migrations = "./migrations")]
async fn test_chat_unread_stays_with_the_conversations_own_parties(pool: PgPool) {
    let (app, pool) = test_app(pool).await;
    let patient = fresh_patient_token(&pool).await;
    let other = fresh_patient_token(&pool).await;
    let doctor = make_token(uid(DOCTOR1_USER_ID), "DOCTOR");
    let (apt_id, _) = book_free(&app, &patient, "CHAT").await;
    let conv = conversation_id_for(&app, &patient, apt_id).await;
    send_chat(&app, &doctor, conv, "For this patient only").await;
    let profile: Uuid = sqlx::query_scalar("SELECT patient_id FROM appointments WHERE id = $1")
        .bind(apt_id)
        .fetch_one(&pool)
        .await
        .unwrap();
    assert_eq!(
        unread(&app, &patient, &format!("?profile_id={profile}")).await,
        (1, vec![(conv, apt_id, 1)])
    );

    assert_eq!(unread(&app, &other, "").await, (0, vec![]));
    let doctor2 = make_token(uid(DOCTOR2_USER_ID), "DOCTOR");
    let theirs = unread(&app, &doctor2, "").await.1;
    assert!(theirs.iter().all(|(id, _, _)| *id != conv));

    let uri = format!("/api/v1/chat/unread?profile_id={profile}");
    assert_eq!(
        get(&app, &uri, Some(&other)).await.status(),
        StatusCode::NOT_FOUND
    );
    let admin = make_token(uid(ADMIN_USER_ID), "ADMIN");
    assert_eq!(
        get(&app, &uri, Some(&admin)).await.status(),
        StatusCode::FORBIDDEN
    );
    assert_eq!(
        get(&app, "/api/v1/chat/unread", None).await.status(),
        StatusCode::UNAUTHORIZED
    );

    // A dependant's chat: only their guardian sees it, acting for them.
    let dependant = Uuid::new_v4();
    sqlx::query(
        "INSERT INTO patient_profiles (id, user_id, guardian_patient_id, full_name, date_of_birth, gender, created_at, updated_at) \
         VALUES ($1, NULL, $2, 'Unread Dependant', '2015-01-01', 'OTHER', NOW(), NOW())",
    )
    .bind(dependant)
    .bind(profile)
    .execute(&pool)
    .await
    .unwrap();
    let slot_id = first_bookable_slot(&app, &patient).await;
    let res = post_idem(
        &app,
        "/api/v1/appointments/book",
        Some(&patient),
        &serde_json::json!({"doctor_id": DOCTOR1_PROFILE_ID, "slot_id": slot_id, "modality": "CHAT", "profile_id": dependant}),
        &Uuid::new_v4().to_string(),
    )
    .await;
    assert_eq!(res.status(), StatusCode::CREATED);
    let body = json_body(res).await;
    let theirs = Uuid::parse_str(body["data"]["appointment_id"].as_str().unwrap()).unwrap();
    let their_conv = conversation_id_for(&app, &patient, theirs).await;
    send_chat(&app, &doctor, their_conv, "For the guardian").await;
    let query = format!("?profile_id={dependant}");
    assert_eq!(
        unread(&app, &patient, &query).await,
        (1, vec![(their_conv, theirs, 1)])
    );
    assert_eq!(
        unread(&app, &patient, "").await,
        (1, vec![(conv, apt_id, 1)])
    );
    assert_eq!(
        get(&app, &format!("/api/v1/chat/unread{query}"), Some(&other))
            .await
            .status(),
        StatusCode::NOT_FOUND
    );
}
