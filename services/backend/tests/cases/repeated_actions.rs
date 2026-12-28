//! The same action twice, two people at once, and answers that got lost
//! (2026-12-28): one effect, a true answer, and no stored file removed while
//! the database may have kept its record.
use super::peer_navigators::approved_peer_with_slots;
use super::*;
use serde_json::json;

const PEER: &str = "repeat.peer@example.test";

async fn asked(app: &axum::Router, patient: &str, slot: &str) -> axum::http::Response<Body> {
    let body = json!({"slot_id": slot, "support_type": "CHAT", "topic": "Synthetic topic"});
    post(app, "/api/v1/peer-requests", Some(patient), &body).await
}

async fn asked_id(app: &axum::Router, patient: &str, slot: &str) -> Uuid {
    let res = asked(app, patient, slot).await;
    assert_eq!(res.status(), StatusCode::CREATED);
    uid(json_body(res).await["data"]["id"].as_str().unwrap())
}

async fn answer(app: &axum::Router, peer: &str, id: Uuid, action: &str) -> (StatusCode, Value) {
    let uri = format!("/api/v1/peer/requests/{id}/{action}");
    let res = post(app, &uri, Some(peer), &json!({})).await;
    (res.status(), json_body(res).await)
}

async fn count(pool: &PgPool, sql: &str) -> i64 {
    sqlx::query_scalar(sql).fetch_one(pool).await.unwrap()
}

#[sqlx::test(migrations = "./migrations")]
async fn a_peer_navigators_repeated_answer_is_the_same_answer(pool: PgPool) {
    let (app, pool) = test_app(pool).await;
    let (peer, _, slots) = approved_peer_with_slots(&app, &pool, PEER, "+254712000931", 2).await;
    let patient = make_token(uid(PATIENT_USER_ID), "PATIENT");
    let yes = asked_id(&app, &patient, &slots[0]).await;
    let no = asked_id(&app, &patient, &slots[1]).await;

    let first = answer(&app, &peer, yes, "accept").await;
    let again = answer(&app, &peer, yes, "accept").await;
    assert_eq!(first.0, StatusCode::OK);
    assert_eq!(again, first);
    assert_eq!(first.1["data"]["status"], "ACCEPTED");
    for _ in 0..2 {
        let (status, body) = answer(&app, &peer, no, "decline").await;
        assert_eq!(status, StatusCode::OK);
        assert_eq!(body["data"]["status"], "DECLINED");
    }
    // Another answer than the first one is still refused.
    assert_eq!(
        answer(&app, &peer, no, "accept").await.0,
        StatusCode::CONFLICT
    );
    assert_eq!(
        answer(&app, &peer, yes, "decline").await.0,
        StatusCode::CONFLICT
    );
    for _ in 0..2 {
        let (status, body) = answer(&app, &peer, yes, "complete").await;
        assert_eq!(status, StatusCode::OK);
        assert_eq!(body["data"]["status"], "COMPLETED");
    }
    let once = [
        "SELECT count(*) FROM peer_conversations",
        "SELECT count(*) FROM notifications WHERE type='PEER_REQUEST_ACCEPTED'",
        "SELECT count(*) FROM notifications WHERE type='PEER_REQUEST_DECLINED'",
        "SELECT count(*) FROM email_outbox WHERE email_type='PEER_SESSION_BOOKED'",
    ];
    for sql in once {
        assert_eq!(count(&pool, sql).await, 1, "{sql}");
    }
}

#[sqlx::test(migrations = "./migrations")]
async fn a_session_is_not_complete_before_it_can_begin(pool: PgPool) {
    let (app, pool) = test_app(pool).await;
    let (peer, _, _) = approved_peer_with_slots(&app, &pool, PEER, "+254712000932", 0).await;
    let patient = make_token(uid(PATIENT_USER_ID), "PATIENT");
    let start = (Utc::now() + Duration::days(10)).to_rfc3339();
    let made = post(
        &app,
        "/api/v1/peer/slots",
        Some(&peer),
        &json!({"start_time": start}),
    )
    .await;
    let slot = json_body(made).await["data"]["id"].clone();
    let request = asked_id(&app, &patient, slot.as_str().unwrap()).await;
    answer(&app, &peer, request, "accept").await;
    let (status, _) = answer(&app, &peer, request, "complete").await;
    assert_eq!(status, StatusCode::CONFLICT);
    let open = "SELECT count(*) FROM peer_requests WHERE status='ACCEPTED'";
    assert_eq!(count(&pool, open).await, 1);
}

#[sqlx::test(migrations = "./migrations")]
async fn requests_sent_together_do_not_pass_the_limit(pool: PgPool) {
    let (app, pool) = test_app(pool).await;
    let (_, _, slots) = approved_peer_with_slots(&app, &pool, PEER, "+254712000933", 4).await;
    let patient = make_token(uid(PATIENT_USER_ID), "PATIENT");
    asked_id(&app, &patient, &slots[0]).await;
    asked_id(&app, &patient, &slots[1]).await;
    let (one, two) = tokio::join!(
        asked(&app, &patient, &slots[2]),
        asked(&app, &patient, &slots[3])
    );
    let mut statuses = [one.status().as_u16(), two.status().as_u16()];
    statuses.sort();
    assert_eq!(statuses, [201, 409]);
    let waiting = "SELECT count(*) FROM peer_requests WHERE status='PENDING'";
    assert_eq!(count(&pool, waiting).await, 3);
}

#[sqlx::test(migrations = "./migrations")]
async fn two_admins_deciding_at_once_make_one_decision(pool: PgPool) {
    let (app, pool) = test_app(pool).await;
    let (_, peer_id, _) = approved_peer_with_slots(&app, &pool, PEER, "+254712000934", 0).await;
    let mut tx = pool.begin().await.unwrap();
    for sql in [
        "SELECT set_config('app.current_role','ADMIN',true)",
        "UPDATE peer_profiles SET approval_status='PENDING'",
    ] {
        sqlx::query(sql).execute(&mut *tx).await.unwrap();
    }
    tx.commit().await.unwrap();
    let before = count(&pool, "SELECT count(*) FROM email_outbox").await;
    let admin = make_token(uid(ADMIN_USER_ID), "ADMIN");
    let body = json!({"note": "Synthetic note"});
    let approve = format!("/api/v1/admin/peers/{peer_id}/approve");
    let reject = format!("/api/v1/admin/peers/{peer_id}/reject");
    let (one, two) = tokio::join!(
        post(&app, &approve, Some(&admin), &body),
        post(&app, &reject, Some(&admin), &body)
    );
    let statuses = [one.status(), two.status()];
    let made = statuses.iter().filter(|s| **s == StatusCode::OK).count() as i64;
    // Two only when one came wholly after the other: approving somebody just
    // rejected is allowed.
    assert!(made >= 1, "{statuses:?}");
    for status in statuses {
        assert!(status == StatusCode::OK || status == StatusCode::CONFLICT);
    }
    let sent = count(&pool, "SELECT count(*) FROM email_outbox").await - before;
    assert_eq!(sent, made);

    // A decision taken on a status that is no longer true changes nothing.
    let stale = hellodoctor_backend::repository::peer_repo::set_approval(
        &pool,
        uid(&peer_id),
        "PENDING",
        "SUSPENDED",
        None,
        UserId::from(uid(ADMIN_USER_ID)),
    )
    .await
    .unwrap();
    assert!(!stale);
}

#[sqlx::test(migrations = "./migrations")]
async fn a_new_time_clears_the_missed_mark(pool: PgPool) {
    let (app, pool) = test_app(pool).await;
    let patient = make_token(uid(PATIENT_USER_ID), "PATIENT");
    let admin = make_token(uid(ADMIN_USER_ID), "ADMIN");
    let (appointment, _) = book_and_confirm(&app, &patient).await;
    sqlx::query("UPDATE appointments SET missed_at=now() WHERE id=$1")
        .bind(appointment)
        .execute(&pool)
        .await
        .unwrap();
    let missed = "SELECT count(*) FROM appointments WHERE missed_at IS NOT NULL";
    assert_eq!(count(&pool, missed).await, 1);
    let slot = Uuid::new_v4();
    sqlx::query(
        "INSERT INTO doctor_schedule_slots (id, doctor_id, start_time, end_time, status) \
         VALUES ($1, $2, now() + interval '9 days', now() + interval '9 days 15 minutes', 'AVAILABLE')",
    )
    .bind(slot)
    .bind(uid(DOCTOR1_PROFILE_ID))
    .execute(&pool)
    .await
    .unwrap();
    let moved = post(
        &app,
        &format!("/api/v1/admin/appointments/{appointment}/reschedule"),
        Some(&admin),
        &json!({"slot_id": slot, "reason": "Synthetic doctor emergency"}),
    )
    .await;
    assert_eq!(moved.status(), StatusCode::OK);
    assert_eq!(count(&pool, missed).await, 0);
}

#[sqlx::test(migrations = "./migrations")]
async fn conflicts_are_answered_as_conflicts(pool: PgPool) {
    let (app, pool) = test_app(pool).await;
    let admin = make_token(uid(ADMIN_USER_ID), "ADMIN");
    let start = Utc::now() + Duration::days(30);
    let slot = json!({
        "doctor_id": DOCTOR1_PROFILE_ID,
        "start_time": start.to_rfc3339(),
        "end_time": (start + Duration::minutes(15)).to_rfc3339(),
        "action": "CREATE"
    });
    let made = post(&app, "/api/v1/admin/slots", Some(&admin), &slot).await;
    assert_eq!(made.status(), StatusCode::OK);
    let again = post(&app, "/api/v1/admin/slots", Some(&admin), &slot).await;
    assert_eq!(again.status(), StatusCode::CONFLICT);

    // Two accounts with one phone number: the unique index has the last word.
    let mut conn = pool.acquire().await.unwrap();
    let error = sqlx::query(
        "INSERT INTO users (id, phone_number, role) \
         SELECT gen_random_uuid(), phone_number, 'PATIENT' FROM users LIMIT 1",
    )
    .execute(&mut *conn)
    .await
    .unwrap_err();
    let error = hellodoctor_backend::error::AppError::from(error);
    assert!(
        matches!(error, hellodoctor_backend::error::AppError::Conflict(_)),
        "{error:?}"
    );
    // The start-up notice about the missing push settings is a warning line.
    let incidents: Vec<(String, Option<String>)> = sqlx::query_as(
        "SELECT subsystem, error_code FROM system_error_logs \
          WHERE subsystem <> 'SERVER_LOG_WARNING'",
    )
    .fetch_all(&pool)
    .await
    .unwrap();
    assert!(incidents.is_empty(), "{incidents:?}");
}

#[sqlx::test(migrations = "./migrations")]
async fn a_resolved_problem_keeps_who_resolved_it(pool: PgPool) {
    let (app, pool) = test_app(pool).await;
    let admin = make_token(uid(ADMIN_USER_ID), "ADMIN");
    let other = token_for_real_role(&pool, "ADMIN").await;
    let id = Uuid::new_v4();
    sqlx::query(
        "INSERT INTO system_error_logs \
         (id, trace_id, subsystem, component, severity, action_attempted, error_message, \
          error_code, fingerprint, occurrence_count, first_seen_at, last_seen_at, status, logged_at) \
         VALUES ($1, 'req-repeat', 'TEST', 'test::repeat', 'ERROR', 'test::repeat', 'synthetic', \
          'TEST_REPEAT', 'fp-test-repeat', 1, now(), now(), 'OPEN', now())",
    )
    .bind(id)
    .execute(&pool)
    .await
    .unwrap();
    let acknowledge = format!("/api/v1/admin/system-errors/{id}/acknowledge");
    let resolve = format!("/api/v1/admin/system-errors/{id}/resolve");
    let note = json!({"resolution_note": "first"});
    let steps = [
        (&admin, &acknowledge, StatusCode::OK),
        (&other, &acknowledge, StatusCode::OK),
        (&admin, &resolve, StatusCode::OK),
        (&admin, &resolve, StatusCode::OK),
        (&other, &resolve, StatusCode::CONFLICT),
        (&other, &acknowledge, StatusCode::CONFLICT),
    ];
    for (at, (token, uri, wanted)) in steps.into_iter().enumerate() {
        let res = post(&app, uri, Some(token), &note).await;
        assert_eq!(res.status(), wanted, "step {at}");
    }
    let by: (Uuid, Uuid) = sqlx::query_as(
        "SELECT acknowledged_by, resolved_by FROM system_error_logs WHERE status='RESOLVED'",
    )
    .fetch_one(&pool)
    .await
    .unwrap();
    assert_eq!(by, (uid(ADMIN_USER_ID), uid(ADMIN_USER_ID)));
    let rows = "SELECT count(*) FROM audit_events WHERE result='SUCCESS' \
                AND action IN ('SYSTEM_ERROR_ACKNOWLEDGED','SYSTEM_ERROR_RESOLVED')";
    assert_eq!(count(&pool, rows).await, 2);
}

#[sqlx::test(migrations = "./migrations")]
async fn reading_a_patients_support_sessions_leaves_one_trace(pool: PgPool) {
    let (app, pool) = test_app(pool).await;
    let admin = make_token(uid(ADMIN_USER_ID), "ADMIN");
    let patient: Uuid = sqlx::query_scalar("SELECT id FROM patient_profiles WHERE user_id=$1")
        .bind(uid(PATIENT_USER_ID))
        .fetch_one(&pool)
        .await
        .unwrap();
    let uri = format!("/api/v1/admin/patients/{patient}/peer-sessions");
    for _ in 0..2 {
        let read = get(&app, &uri, Some(&admin)).await;
        assert_eq!(read.status(), StatusCode::OK);
    }
    let traces: i64 = sqlx::query_scalar(
        "SELECT count(*) FROM audit_events WHERE action='PATIENT_RECORD_VIEWED' \
            AND resource_id=$1 AND actor_id=$2",
    )
    .bind(patient)
    .bind(uid(ADMIN_USER_ID))
    .fetch_one(&pool)
    .await
    .unwrap();
    assert_eq!(traces, 1);
}

/// Makes every COMMIT that stores a peer message fail: refused by the
/// database, or with the connection gone before an answer.
async fn fail_message_commits(pool: &PgPool, how: &str) {
    let function = format!(
        "CREATE OR REPLACE FUNCTION test_fail_commit() RETURNS trigger LANGUAGE plpgsql \
         SECURITY DEFINER AS $$ BEGIN {how} RETURN NULL; END $$"
    );
    for sql in [
        function.as_str(),
        "DROP TRIGGER IF EXISTS test_fail_commit ON peer_messages",
        "CREATE CONSTRAINT TRIGGER test_fail_commit AFTER INSERT ON peer_messages \
         DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION test_fail_commit()",
    ] {
        sqlx::query(sql).execute(pool).await.unwrap();
    }
}

#[sqlx::test(migrations = "./migrations")]
async fn a_photo_stays_while_its_message_may_exist(pool: PgPool) {
    use futures_util::StreamExt;
    let (app, pool) = test_app(pool).await;
    let (peer, _, slots) = approved_peer_with_slots(&app, &pool, PEER, "+254712000935", 1).await;
    let patient = make_token(uid(PATIENT_USER_ID), "PATIENT");
    let request = asked_id(&app, &patient, &slots[0]).await;
    answer(&app, &peer, request, "accept").await;
    let chat: Uuid = sqlx::query_scalar("SELECT id FROM peer_conversations")
        .fetch_one(&pool)
        .await
        .unwrap();
    let uri = format!("/api/v1/peer-chats/{chat}/attachments");
    let photo = json!({"mime_type": "image/jpeg", "base64_content": minimal_jpeg_base64()});
    let prefix = object_store::path::Path::from(format!("peer-chat/{chat}"));
    let stored = || async { test_object_storage().list(Some(&prefix)).count().await };

    fail_message_commits(&pool, "RAISE EXCEPTION 'synthetic refusal';").await;
    let refused = post(&app, &uri, Some(&patient), &photo).await;
    assert!(refused.status().is_server_error());
    assert_eq!(stored().await, 0, "certainly not kept: the photo goes");

    let cut = "PERFORM pg_terminate_backend(pg_backend_pid()); PERFORM pg_sleep(5);";
    fail_message_commits(&pool, cut).await;
    let unknown = post(&app, &uri, Some(&patient), &photo).await;
    assert!(unknown.status().is_server_error());
    assert_eq!(stored().await, 1, "no answer: the photo stays");
}

/// Two taps on "Create", and the same facility after it was changed.
#[sqlx::test(migrations = "./migrations")]
async fn a_facility_sent_twice_is_one_facility(pool: PgPool) {
    let (app, pool) = test_app(pool).await;
    let admin = make_token(uid(ADMIN_USER_ID), "ADMIN");
    let content = super::facilities::complete("Siaya County Hospital", "Siaya", &["PREP"]);
    let mut body = json!({"content": content});
    let uri = "/api/v1/admin/facilities";
    let (one, two) = tokio::join!(
        post(&app, uri, Some(&admin), &body),
        post(&app, uri, Some(&admin), &body)
    );
    let (one, two) = (json_body(one).await, json_body(two).await);
    assert_eq!(one["data"]["id"], two["data"]["id"], "{one} {two}");
    let made = "SELECT count(*) FROM health_facilities WHERE name LIKE 'Siaya County%'";
    let before = count(&pool, made).await;
    body["content"]["location_text"] = json!("Another street, Siaya");
    let other = post(&app, uri, Some(&admin), &body).await;
    assert_eq!(other.status(), StatusCode::OK);
    assert_eq!(count(&pool, made).await, before + 1);
}
