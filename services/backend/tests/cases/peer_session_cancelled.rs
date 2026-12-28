//! An Admin cancels an accepted peer session that cannot take place
//! (2026-12-28; migration `20261228000006_additive_peer_request_admin`): its
//! Peer Navigator was suspended or deleted, or the Patient's account is off.
use super::peer_navigators::approved_peer_with_slots;
use super::*;
use serde_json::json;

const PEER: &str = "session.peer@example.test";
const REASON: &str = "The Peer Navigator was suspended.";
const TOPIC: &str = "Synthetic topic nobody else reads";

struct Session {
    peer: String,
    peer_id: String,
    request: Uuid,
    slot: String,
}

async fn asked(app: &axum::Router, patient: &str, slot: &str) -> Uuid {
    let body = json!({"slot_id": slot, "support_type": "CHAT", "topic": TOPIC});
    let res = post(app, "/api/v1/peer-requests", Some(patient), &body).await;
    assert_eq!(res.status(), StatusCode::CREATED);
    uid(json_body(res).await["data"]["id"].as_str().unwrap())
}

async fn accepted(app: &axum::Router, pool: &PgPool, patient: &str) -> Session {
    let (peer, peer_id, slots) =
        approved_peer_with_slots(app, pool, PEER, "+254712000921", 1).await;
    let request = asked(app, patient, &slots[0]).await;
    let accept = format!("/api/v1/peer/requests/{request}/accept");
    let res = post(app, &accept, Some(&peer), &json!({})).await;
    assert_eq!(res.status(), StatusCode::OK);
    let slot = slots[0].clone();
    Session {
        peer,
        peer_id,
        request,
        slot,
    }
}

async fn cancel(app: &axum::Router, token: &str, id: Uuid, body: Value) -> (StatusCode, Value) {
    let uri = format!("/api/v1/admin/peer-sessions/{id}/cancel");
    let res = post(app, &uri, Some(token), &body).await;
    let status = res.status();
    // A request the server cannot read is refused in plain text.
    let bytes = res.into_body().collect().await.unwrap().to_bytes();
    (
        status,
        serde_json::from_slice(&bytes).unwrap_or(Value::Null),
    )
}

async fn decide(app: &axum::Router, admin: &str, peer_id: &str, action: &str) {
    let uri = format!("/api/v1/admin/peers/{peer_id}/{action}");
    let res = post(app, &uri, Some(admin), &json!({"note": "Synthetic note"})).await;
    assert_eq!(res.status(), StatusCode::OK, "{action}");
}

/// Status of the request and of its time.
async fn stored(pool: &PgPool, id: Uuid) -> (String, String) {
    sqlx::query_as(
        "SELECT r.status, s.status FROM peer_requests r \
           JOIN peer_slots s ON s.id = r.slot_id WHERE r.id=$1",
    )
    .bind(id)
    .fetch_one(pool)
    .await
    .unwrap()
}

fn is(request: &str, slot: &str) -> (String, String) {
    (request.to_string(), slot.to_string())
}

/// Who was told about the cancellation, with the title they read.
async fn told(pool: &PgPool, id: Uuid) -> Vec<(String, String)> {
    sqlx::query_as(
        "SELECT u.role::text, n.title FROM notifications n JOIN users u ON u.id = n.user_id \
          WHERE n.type='PEER_REQUEST_CANCELLED' AND n.related_entity_id=$1 ORDER BY 1",
    )
    .bind(id)
    .fetch_all(pool)
    .await
    .unwrap()
}

#[sqlx::test(migrations = "./migrations")]
async fn the_patient_of_a_suspended_peer_navigator_is_told_and_free(pool: PgPool) {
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
    let s = accepted(&app, &pool, &patient).await;
    let good = json!({"reason": REASON});

    // While both can come there is nothing to cancel.
    let (status, _) = cancel(&app, &admin, s.request, good.clone()).await;
    assert_eq!(status, StatusCode::CONFLICT);
    assert_eq!(stored(&pool, s.request).await, is("ACCEPTED", "BOOKED"));
    decide(&app, &admin, &s.peer_id, "suspend").await;

    for token in [&patient, &s.peer] {
        let (status, _) = cancel(&app, token, s.request, good.clone()).await;
        assert_eq!(status, StatusCode::FORBIDDEN);
    }
    for bad in [
        json!({}),
        json!({"reason": "short"}),
        json!({"reason": REASON, "status": "COMPLETED"}),
    ] {
        let (status, _) = cancel(&app, &admin, s.request, bad.clone()).await;
        assert!(status.is_client_error(), "{bad}");
    }
    let (status, _) = cancel(&app, &admin, Uuid::new_v4(), good.clone()).await;
    assert_eq!(status, StatusCode::NOT_FOUND);
    assert!(told(&pool, s.request).await.is_empty());

    let (status, body) = cancel(&app, &admin, s.request, good.clone()).await;
    assert_eq!(status, StatusCode::OK, "{body}");
    assert!(!body.to_string().contains(TOPIC));
    assert_eq!(stored(&pool, s.request).await, is("CANCELLED", "AVAILABLE"));
    let mine = json_body(get(&app, "/api/v1/peer-requests", Some(&patient)).await).await;
    assert_eq!(mine["data"][0]["status"], "CANCELLED");
    let call = format!("/api/v1/peer-requests/{}/rtc-token", s.request);
    let res = post(&app, &call, Some(&patient), &json!({})).await;
    assert!(res.status().is_client_error());

    // The patient is told once, in the app and by email; not the suspended
    // Peer Navigator, who cannot do anything about it.
    let title = "Support session cancelled".to_string();
    assert_eq!(
        told(&pool, s.request).await,
        [("PATIENT".to_string(), title)]
    );
    wait_for_sent_emails(&pool, &["PEER_SESSION_CANCELLED"]).await;
    let sent = emails.sent.lock().unwrap().clone();
    let about: Vec<_> = sent
        .iter()
        .filter(|(_, subject, _, _)| subject == "Your support session has been cancelled.")
        .collect();
    assert_eq!(about.len(), 1, "{sent:?}");
    assert_eq!(about[0].0, "amani@example.test");
    assert!(!about[0].3.contains(TOPIC) && !about[0].3.contains("Neema"));

    // The log keeps who and why, the timeline who.
    // The refused tries above are there as failed.
    let done: Vec<(String, Option<String>)> = sqlx::query_as(
        "SELECT action, reason FROM audit_events \
         WHERE resource_id=$1 AND actor_id=$2 AND result='SUCCESS'",
    )
    .bind(s.request)
    .bind(uid(ADMIN_USER_ID))
    .fetch_all(&pool)
    .await
    .unwrap();
    let cancelled = "ADMIN_CANCELLED_PEER_SESSION".to_string();
    assert_eq!(done, [(cancelled, Some(REASON.to_string()))]);
    let uri = format!("/api/v1/admin/peer-sessions/{}/timeline", s.request);
    let timeline = json_body(get(&app, &uri, Some(&admin)).await).await;
    let last = timeline["data"]["events"].as_array().unwrap().last();
    assert_eq!(last.unwrap()["event"], "CANCELLED");
    assert_eq!(last.unwrap()["actor"], "ADMIN");

    // A second press changes nothing.
    let (status, _) = cancel(&app, &admin, s.request, good).await;
    assert_eq!(status, StatusCode::CONFLICT);
    assert_eq!(told(&pool, s.request).await.len(), 1);

    // Back in service, the Peer Navigator has the time free again.
    decide(&app, &admin, &s.peer_id, "reinstate").await;
    let uri = format!("/api/v1/peers/{}/slots", s.peer_id);
    let open = json_body(get(&app, &uri, Some(&patient)).await).await;
    assert_eq!(open["data"][0]["id"], s.slot);
    asked(&app, &patient, &s.slot).await;
}

#[sqlx::test(migrations = "./migrations")]
async fn a_deleted_peer_navigators_session_is_cancelled_once(pool: PgPool) {
    let (app, pool) = test_app(pool).await;
    let admin = make_token(uid(ADMIN_USER_ID), "ADMIN");
    let patient = make_token(uid(PATIENT_USER_ID), "PATIENT");
    let s = accepted(&app, &pool, &patient).await;
    sqlx::query("UPDATE users SET preferred_language='sw' WHERE id=$1")
        .bind(uid(PATIENT_USER_ID))
        .execute(&pool)
        .await
        .unwrap();
    let uri = format!("/api/v1/admin/peers/{}/data-rights/erase", s.peer_id);
    let res = post(&app, &uri, Some(&admin), &json!({"reason": REASON})).await;
    assert_eq!(res.status(), StatusCode::OK);
    // The deletion does not touch what a patient has booked.
    assert_eq!(stored(&pool, s.request).await, is("ACCEPTED", "BOOKED"));

    // Two Admins, or one double click, at the same moment.
    let send = || cancel(&app, &admin, s.request, json!({"reason": REASON}));
    let (a, b) = tokio::join!(send(), send());
    let mut answers = [a.0, b.0];
    answers.sort();
    assert_eq!(answers, [StatusCode::OK, StatusCode::CONFLICT]);
    let title = "Kipindi cha msaada kimeghairiwa".to_string();
    assert_eq!(
        told(&pool, s.request).await,
        [("PATIENT".to_string(), title)]
    );
}

#[sqlx::test(migrations = "./migrations")]
async fn a_switched_off_patients_peer_navigator_is_told(pool: PgPool) {
    let (app, pool) = test_app(pool).await;
    let admin = make_token(uid(ADMIN_USER_ID), "ADMIN");
    let patient = make_token(uid(PATIENT_USER_ID), "PATIENT");
    let s = accepted(&app, &pool, &patient).await;
    sqlx::query("UPDATE users SET is_active=false WHERE id=$1")
        .bind(uid(PATIENT_USER_ID))
        .execute(&pool)
        .await
        .unwrap();
    let (status, body) = cancel(&app, &admin, s.request, json!({"reason": REASON})).await;
    assert_eq!(status, StatusCode::OK, "{body}");
    let peer_reads = ("PEER".to_string(), "Request cancelled".to_string());
    assert!(told(&pool, s.request).await.contains(&peer_reads));
    let open = json_body(get(&app, "/api/v1/peer/slots", Some(&s.peer)).await).await;
    assert_eq!(open["data"][0]["status"], "AVAILABLE");
}

/// What the server asks for does not matter: the database lets an Admin do
/// these two things to a request and nothing else.
#[sqlx::test(migrations = "./migrations")]
async fn the_database_keeps_an_admin_to_these_two_changes(pool: PgPool) {
    let (app, pool, state) = test_app_and_state(pool).await;
    let patient = make_token(uid(PATIENT_USER_ID), "PATIENT");
    let s = accepted(&app, &pool, &patient).await;
    let as_patient = isolation_ctx(UserId::from(uid(PATIENT_USER_ID)), UserRole::Patient);
    let as_admin = isolation_ctx(UserId::from(uid(ADMIN_USER_ID)), UserRole::Admin);

    let mut tx = state.begin_authed(&as_patient).await.unwrap();
    let refused = sqlx::query("SELECT * FROM fn_admin_cancel_peer_session($1)")
        .bind(s.request)
        .execute(&mut *tx)
        .await;
    assert!(refused.is_err());
    drop(tx);
    // Nobody's name goes while their account stays.
    let mut tx = state.begin_authed(&as_admin).await.unwrap();
    let refused = sqlx::query("SELECT fn_admin_forget_peer_request_names($1)")
        .bind(uid(PATIENT_PROFILE_ID))
        .execute(&mut *tx)
        .await;
    assert!(refused.is_err());
    drop(tx);

    // Even with every right on the tables.
    for change in [
        "UPDATE peer_requests SET status='COMPLETED'",
        "UPDATE peer_requests SET status='CANCELLED', topic='Another topic'",
        "UPDATE peer_requests SET patient_display_name='Someone else'",
        "UPDATE peer_requests SET missed_at=now(), topic='Another topic'",
        "UPDATE peer_requests SET missed_at=now(), status='CANCELLED'",
        "UPDATE peer_slots SET status='AVAILABLE'",
        "UPDATE peer_slots SET start_time=start_time - interval '1 hour'",
    ] {
        let mut tx = pool.begin().await.unwrap();
        sqlx::query("SELECT set_config('app.current_role', 'ADMIN', true)")
            .execute(&mut *tx)
            .await
            .unwrap();
        let refused = sqlx::query(change).execute(&mut *tx).await;
        assert!(refused.is_err(), "{change}");
    }
    assert_eq!(stored(&pool, s.request).await, is("ACCEPTED", "BOOKED"));
}
