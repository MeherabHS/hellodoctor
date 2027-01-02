//! Peer Navigator, Phase 1 (docs/peer-navigator/PEER_NAVIGATOR_PLAN.md;
//! migrations `20261222000001_peer_role`, `20261222000002_peer_navigators`):
//! sign-up and sign-in, Admin approval, 10-minute slots, the approved-peer
//! list patients see, and role isolation.

use super::*;

const PEER_EMAIL: &str = "neema.peer@example.test";
const PEER_PASSWORD: &str = "Peer-Navigator-2026!";

async fn register_peer(
    app: &axum::Router,
    docs: &Value,
    email: &str,
    phone: &str,
) -> axum::http::Response<Body> {
    post(
        app,
        "/api/v1/auth/peer/register",
        None,
        &serde_json::json!({
            "full_name": "Neema Kamau",
            "email": email,
            "phone_number": phone,
            "password": PEER_PASSWORD,
            "county": "Kisumu",
            "organization": "Kenyatta Youth Centre",
            "accepted_documents": docs
        }),
    )
    .await
}

async fn peer_login(app: &axum::Router) -> String {
    let started = post(
        app,
        "/api/v1/auth/peer/login",
        None,
        &serde_json::json!({"email": PEER_EMAIL, "password": PEER_PASSWORD}),
    )
    .await;
    assert_eq!(started.status(), StatusCode::OK);
    let started = json_body(started).await;
    let verified = post(
        app,
        "/api/v1/auth/peer/verify-otp",
        None,
        &serde_json::json!({
            "session_token": started["data"]["session_token"],
            "otp_code": started["data"]["debug_otp_code"]
        }),
    )
    .await;
    assert_eq!(verified.status(), StatusCode::OK);
    let body = json_body(verified).await;
    assert_eq!(body["data"]["user"]["role"], "PEER");
    body["data"]["access_token"].as_str().unwrap().to_string()
}

/// The current Peer documents, as sign-up must accept them.
async fn peer_docs(pool: &PgPool) -> Value {
    let rows: Vec<(String, String)> = sqlx::query_as(
        "SELECT document_type::text, version FROM legal_documents WHERE is_current          AND document_type::text IN ('PEER_TERMS','PEER_PRIVACY_NOTICE','PEER_CONDUCT_SAFEGUARDING')",
    )
    .fetch_all(pool)
    .await
    .unwrap();
    assert_eq!(rows.len(), 3, "the three Peer documents are seeded");
    Value::Array(
        rows.into_iter()
            .map(|(t, v)| serde_json::json!({"type": t, "version": v}))
            .collect(),
    )
}

fn in_minutes(minutes: i64) -> String {
    (chrono::Utc::now() + chrono::Duration::minutes(minutes)).to_rfc3339()
}

#[sqlx::test(migrations = "./migrations")]
async fn peer_signs_up_waits_for_approval_then_opens_slots_patients_can_see(pool: PgPool) {
    let (app, pool) = test_app(pool).await;
    // Sign-up is refused until all three Peer documents are accepted.
    let docs = peer_docs(&pool).await;
    let partial = Value::Array(docs.as_array().unwrap()[..2].to_vec());
    assert_eq!(
        register_peer(&app, &partial, PEER_EMAIL, "+254711220001")
            .await
            .status(),
        StatusCode::UNPROCESSABLE_ENTITY
    );
    // Peers serve Kisumu or Siaya only.
    let elsewhere = post(
        &app,
        "/api/v1/auth/peer/register",
        None,
        &serde_json::json!({
            "full_name": "Neema Kamau",
            "email": PEER_EMAIL,
            "phone_number": "+254711220001",
            "password": PEER_PASSWORD,
            "county": "Nairobi",
            "organization": "Kenyatta Youth Centre",
            "accepted_documents": peer_docs(&pool).await
        }),
    )
    .await;
    assert_eq!(elsewhere.status(), StatusCode::UNPROCESSABLE_ENTITY);
    let created = register_peer(&app, &peer_docs(&pool).await, PEER_EMAIL, "+254711220001").await;
    assert_eq!(created.status(), StatusCode::CREATED);
    let created = json_body(created).await;
    assert_eq!(created["data"]["approval_status"], "PENDING");
    let peer_id = created["data"]["peer_id"].as_str().unwrap().to_string();
    let accepted: i64 = sqlx::query_scalar(
        "SELECT count(*) FROM legal_acceptances la JOIN peer_profiles p ON p.user_id = la.user_id          WHERE p.id = $1 AND la.document_type::text LIKE 'PEER_%'",
    )
    .bind(Uuid::parse_str(&peer_id).unwrap())
    .fetch_one(&pool)
    .await
    .unwrap();
    assert_eq!(accepted, 3, "each Peer document acceptance is recorded");
    // The same email cannot register twice, and the answer does not say so.
    let again = register_peer(&app, &peer_docs(&pool).await, PEER_EMAIL, "+254711220002").await;
    assert_eq!(again.status(), StatusCode::CREATED);
    let accounts: Vec<String> =
        sqlx::query_scalar("SELECT phone_number FROM users WHERE email = $1 OR phone_number = $2")
            .bind(PEER_EMAIL)
            .bind("+254711220002")
            .fetch_all(&pool)
            .await
            .unwrap();
    assert_eq!(accounts, ["+254711220001"], "the first account only");

    let peer = peer_login(&app).await;
    let profile = json_body(get(&app, "/api/v1/peer/profile", Some(&peer)).await).await;
    assert_eq!(profile["data"]["approval_status"], "PENDING");
    assert_eq!(profile["data"]["full_name"], "Neema Kamau");
    assert_eq!(profile["data"]["county"], "Kisumu");
    // The picture chosen while signing up is sent while an Admin reviews.
    let photo = serde_json::json!({
        "mime_type": "image/jpeg",
        "base64_content": minimal_jpeg_base64()
    });
    let sent = post(&app, "/api/v1/peer/profile/photo", Some(&peer), &photo).await;
    assert_eq!(sent.status(), StatusCode::OK);
    // A profile edit cannot move the peer outside Kisumu or Siaya, and the
    // county is stored in its canonical spelling.
    let moved = send(
        &app,
        "PATCH",
        "/api/v1/peer/profile",
        Some(&peer),
        Some(&serde_json::json!({"county": "Nairobi"})),
        None,
    )
    .await;
    assert_eq!(moved.status(), StatusCode::UNPROCESSABLE_ENTITY);
    let moved = send(
        &app,
        "PATCH",
        "/api/v1/peer/profile",
        Some(&peer),
        Some(&serde_json::json!({"county": " siaya "})),
        None,
    )
    .await;
    assert_eq!(moved.status(), StatusCode::OK);
    assert_eq!(json_body(moved).await["data"]["county"], "Siaya");
    let cleared = send(
        &app,
        "PATCH",
        "/api/v1/peer/profile",
        Some(&peer),
        Some(&serde_json::json!({"organization": ""})),
        None,
    )
    .await;
    assert_eq!(cleared.status(), StatusCode::UNPROCESSABLE_ENTITY);

    // Pending: no slots, and patients do not see the peer.
    let slot = serde_json::json!({"start_time": in_minutes(120)});
    assert_eq!(
        post(&app, "/api/v1/peer/slots", Some(&peer), &slot)
            .await
            .status(),
        StatusCode::FORBIDDEN
    );
    let patient = make_token(uid(PATIENT_USER_ID), "PATIENT");
    let listed = json_body(get(&app, "/api/v1/peers", Some(&patient)).await).await;
    assert!(listed["data"].as_array().unwrap().is_empty());

    // Admin approves.
    let admin = token_for_real_role(&pool, "ADMIN").await;
    let pending =
        json_body(get(&app, "/api/v1/admin/peers?status=PENDING", Some(&admin)).await).await;
    assert_eq!(pending["data"][0]["id"], peer_id.as_str());
    assert_eq!(pending["data"][0]["email"], PEER_EMAIL);
    let approved = post(
        &app,
        &format!("/api/v1/admin/peers/{peer_id}/approve"),
        Some(&admin),
        &serde_json::json!({}),
    )
    .await;
    assert_eq!(approved.status(), StatusCode::OK);

    // Slots are 10 minutes and cannot overlap or start in the past.
    let made = post(&app, "/api/v1/peer/slots", Some(&peer), &slot).await;
    assert_eq!(made.status(), StatusCode::CREATED);
    let made = json_body(made).await;
    let slot_id = made["data"]["id"].as_str().unwrap().to_string();
    let start =
        chrono::DateTime::parse_from_rfc3339(made["data"]["start_time"].as_str().unwrap()).unwrap();
    let end =
        chrono::DateTime::parse_from_rfc3339(made["data"]["end_time"].as_str().unwrap()).unwrap();
    assert_eq!((end - start).num_minutes(), 10);
    assert_eq!(
        post(
            &app,
            "/api/v1/peer/slots",
            Some(&peer),
            &serde_json::json!({"start_time": in_minutes(125)})
        )
        .await
        .status(),
        StatusCode::CONFLICT
    );
    assert_eq!(
        post(
            &app,
            "/api/v1/peer/slots",
            Some(&peer),
            &serde_json::json!({"start_time": in_minutes(-5)})
        )
        .await
        .status(),
        StatusCode::UNPROCESSABLE_ENTITY
    );
    let own = json_body(get(&app, "/api/v1/peer/slots", Some(&peer)).await).await;
    assert_eq!(own["data"].as_array().unwrap().len(), 1);

    // Patients now see the peer (display fields only) and the open slot.
    let listed = json_body(get(&app, "/api/v1/peers", Some(&patient)).await).await;
    let entry = &listed["data"][0];
    assert_eq!(entry["id"], peer_id.as_str());
    assert!(entry["next_available"].is_string());
    assert!(entry.get("email").is_none() && entry.get("phone_number").is_none());
    let open = json_body(
        get(
            &app,
            &format!("/api/v1/peers/{peer_id}/slots"),
            Some(&patient),
        )
        .await,
    )
    .await;
    assert_eq!(open["data"][0]["id"], slot_id.as_str());

    // Removing the open slot hides it from patients.
    assert_eq!(
        delete(&app, &format!("/api/v1/peer/slots/{slot_id}"), Some(&peer))
            .await
            .status(),
        StatusCode::OK
    );
    let open = json_body(
        get(
            &app,
            &format!("/api/v1/peers/{peer_id}/slots"),
            Some(&patient),
        )
        .await,
    )
    .await;
    assert!(open["data"].as_array().unwrap().is_empty());

    // Suspending needs a note and removes the peer from the patient list.
    assert_eq!(
        post(
            &app,
            &format!("/api/v1/admin/peers/{peer_id}/suspend"),
            Some(&admin),
            &serde_json::json!({})
        )
        .await
        .status(),
        StatusCode::UNPROCESSABLE_ENTITY
    );
    assert_eq!(
        post(
            &app,
            &format!("/api/v1/admin/peers/{peer_id}/suspend"),
            Some(&admin),
            &serde_json::json!({"note": "Paused pending refresher training."})
        )
        .await
        .status(),
        StatusCode::OK
    );
    let listed = json_body(get(&app, "/api/v1/peers", Some(&patient)).await).await;
    assert!(listed["data"].as_array().unwrap().is_empty());
    let audit: Vec<(String, String)> = sqlx::query_as(
        "SELECT action, result FROM audit_events WHERE resource_type='PEER_NAVIGATOR' AND resource_id=$1 \
         ORDER BY created_at",
    )
    .bind(Uuid::parse_str(&peer_id).unwrap())
    .fetch_all(&pool)
    .await
    .unwrap();
    // Sign-up, approve and suspend, plus the refused suspend without a note
    // (recorded as a failed Admin action).
    let audit: Vec<(&str, &str)> = audit
        .iter()
        .map(|(a, r)| (a.as_str(), r.as_str()))
        .collect();
    assert_eq!(
        audit,
        [
            ("PEER_NAVIGATOR_CREATED", "SUCCESS"),
            ("PEER_NAVIGATOR_APPROVED", "SUCCESS"),
            ("ADMIN_ACTION", "FAILED"),
            ("PEER_NAVIGATOR_SUSPENDED", "SUCCESS"),
        ]
    );
    // The sign-up row tells Admins a new application is waiting, without PII.
    let created: serde_json::Value = sqlx::query_scalar(
        "SELECT after_data FROM audit_events WHERE resource_type='PEER_NAVIGATOR'          AND resource_id=$1 AND action='PEER_NAVIGATOR_CREATED'",
    )
    .bind(Uuid::parse_str(&peer_id).unwrap())
    .fetch_one(&pool)
    .await
    .unwrap();
    assert_eq!(created["approval_status"], "PENDING");
    assert!(created.get("full_name").is_none() && created.get("email").is_none());
}

#[sqlx::test(migrations = "./migrations")]
async fn peer_endpoints_are_isolated_by_role(pool: PgPool) {
    let (app, pool) = test_app(pool).await;
    assert_eq!(
        register_peer(&app, &peer_docs(&pool).await, PEER_EMAIL, "+254711220003")
            .await
            .status(),
        StatusCode::CREATED
    );
    let peer = peer_login(&app).await;
    let patient = make_token(uid(PATIENT_USER_ID), "PATIENT");
    let doctor = make_token(uid(DOCTOR1_USER_ID), "DOCTOR");
    let admin = token_for_real_role(&pool, "ADMIN").await;

    for token in [&patient, &doctor, &admin] {
        assert_eq!(
            get(&app, "/api/v1/peer/profile", Some(token))
                .await
                .status(),
            StatusCode::FORBIDDEN
        );
    }
    for token in [&peer, &doctor, &patient] {
        assert_eq!(
            get(&app, "/api/v1/admin/peers", Some(token)).await.status(),
            StatusCode::FORBIDDEN
        );
    }
    // A peer is not a patient or a doctor.
    assert_eq!(
        get(&app, "/api/v1/peers", Some(&peer)).await.status(),
        StatusCode::FORBIDDEN
    );
    assert_eq!(
        get(&app, "/api/v1/doctor/slots", Some(&peer))
            .await
            .status(),
        StatusCode::FORBIDDEN
    );
    // A doctor's password cannot sign in as a peer.
    let wrong = post(
        &app,
        "/api/v1/auth/peer/login",
        None,
        &serde_json::json!({"email": SEED_DOCTOR1_EMAIL, "password": SEED_DOCTOR1_PASSWORD}),
    )
    .await;
    assert_eq!(wrong.status(), StatusCode::UNAUTHORIZED);

    // Approval columns are Admin-only even if a peer writes the row directly.
    let peer_id: Uuid = sqlx::query_scalar("SELECT id FROM peer_profiles LIMIT 1")
        .fetch_one(&pool)
        .await
        .unwrap();
    let mut tx = pool.begin().await.unwrap();
    sqlx::query("SELECT set_config('app.current_role','PEER',true)")
        .execute(&mut *tx)
        .await
        .unwrap();
    let forged = sqlx::query("UPDATE peer_profiles SET approval_status='APPROVED' WHERE id=$1")
        .bind(peer_id)
        .execute(&mut *tx)
        .await;
    assert!(forged.is_err(), "a peer cannot approve themself");
}

/// An approved peer with `n` open slots; returns (peer token, peer id, slot ids).
pub(super) async fn approved_peer_with_slots(
    app: &axum::Router,
    pool: &PgPool,
    email: &str,
    phone: &str,
    n: i64,
) -> (String, String, Vec<String>) {
    let created = post(
        app,
        "/api/v1/auth/peer/register",
        None,
        &serde_json::json!({
            "full_name": "Neema Kamau",
            "email": email,
            "phone_number": phone,
            "password": PEER_PASSWORD,
            "county": "Kisumu",
            "organization": "Kisumu Youth Centre",
            "accepted_documents": peer_docs(pool).await
        }),
    )
    .await;
    assert_eq!(created.status(), StatusCode::CREATED);
    let peer_id = json_body(created).await["data"]["peer_id"]
        .as_str()
        .unwrap()
        .to_string();
    let admin = token_for_real_role(pool, "ADMIN").await;
    let approved = post(
        app,
        &format!("/api/v1/admin/peers/{peer_id}/approve"),
        Some(&admin),
        &serde_json::json!({}),
    )
    .await;
    assert_eq!(approved.status(), StatusCode::OK);
    let started = json_body(
        post(
            app,
            "/api/v1/auth/peer/login",
            None,
            &serde_json::json!({"email": email, "password": PEER_PASSWORD}),
        )
        .await,
    )
    .await;
    let token = json_body(
        post(
            app,
            "/api/v1/auth/peer/verify-otp",
            None,
            &serde_json::json!({
                "session_token": started["data"]["session_token"],
                "otp_code": started["data"]["debug_otp_code"]
            }),
        )
        .await,
    )
    .await["data"]["access_token"]
        .as_str()
        .unwrap()
        .to_string();
    let mut slots = Vec::new();
    for i in 0..n {
        let made = post(
            app,
            "/api/v1/peer/slots",
            Some(&token),
            &serde_json::json!({"start_time": in_minutes(120 + i * 15)}),
        )
        .await;
        assert_eq!(made.status(), StatusCode::CREATED);
        slots.push(
            json_body(made).await["data"]["id"]
                .as_str()
                .unwrap()
                .to_string(),
        );
    }
    (token, peer_id, slots)
}

async fn request_slot(app: &axum::Router, patient: &str, slot: &str) -> axum::http::Response<Body> {
    post(
        app,
        "/api/v1/peer-requests",
        Some(patient),
        &serde_json::json!({
            "slot_id": slot,
            "support_type": "CHAT",
            "topic": "Staying on track with my PrEP"
        }),
    )
    .await
}

#[sqlx::test(migrations = "./migrations")]
async fn patient_requests_peer_accepts_declines_and_patient_cancels(pool: PgPool) {
    let (app, pool) = test_app(pool).await;
    let (peer, peer_id, slots) =
        approved_peer_with_slots(&app, &pool, PEER_EMAIL, "+254711220011", 3).await;
    let patient = make_token(uid(PATIENT_USER_ID), "PATIENT");

    // Request: PENDING, slot held, peer notified without the topic.
    let made = request_slot(&app, &patient, &slots[0]).await;
    assert_eq!(made.status(), StatusCode::CREATED);
    let made = json_body(made).await;
    assert_eq!(made["data"]["status"], "PENDING");
    assert_eq!(made["data"]["peer_name"], "Neema Kamau");
    let first = made["data"]["id"].as_str().unwrap().to_string();
    assert_eq!(
        request_slot(&app, &patient, &slots[0]).await.status(),
        StatusCode::CONFLICT,
        "a held slot cannot be requested again"
    );
    let open = json_body(
        get(
            &app,
            &format!("/api/v1/peers/{peer_id}/slots"),
            Some(&patient),
        )
        .await,
    )
    .await;
    assert_eq!(open["data"].as_array().unwrap().len(), 2);

    // The peer sees a display name and age band, never the patient's identity.
    let inbox =
        json_body(get(&app, "/api/v1/peer/requests?status=PENDING", Some(&peer)).await).await;
    let item = &inbox["data"][0];
    assert_eq!(item["id"], first.as_str());
    assert_eq!(item["patient_display_name"], "Patient U.");
    assert!(item["patient_age_range"].is_string());
    assert_eq!(item["topic"], "Staying on track with my PrEP");
    assert!(item.get("patient_id").is_none() && item.get("patient_user_id").is_none());
    let note: (String, String) = sqlx::query_as(
        "SELECT title, body FROM notifications WHERE type='PEER_REQUEST_NEW' AND related_entity_id=$1",
    )
    .bind(Uuid::parse_str(&first).unwrap())
    .fetch_one(&pool)
    .await
    .unwrap();
    assert!(
        !note.0.contains("PrEP") && !note.1.contains("PrEP"),
        "no topic in notifications"
    );

    // Accept: slot booked, patient told.
    let accepted = post(
        &app,
        &format!("/api/v1/peer/requests/{first}/accept"),
        Some(&peer),
        &serde_json::json!({}),
    )
    .await;
    assert_eq!(accepted.status(), StatusCode::OK);
    assert_eq!(json_body(accepted).await["data"]["status"], "ACCEPTED");
    let status: String = sqlx::query_scalar("SELECT status FROM peer_slots WHERE id=$1")
        .bind(Uuid::parse_str(&slots[0]).unwrap())
        .fetch_one(&pool)
        .await
        .unwrap();
    assert_eq!(status, "BOOKED");
    let told: i64 = sqlx::query_scalar(
        "SELECT count(*) FROM notifications WHERE type='PEER_REQUEST_ACCEPTED' AND user_id=$1",
    )
    .bind(uid(PATIENT_USER_ID))
    .fetch_one(&pool)
    .await
    .unwrap();
    assert_eq!(told, 1);
    assert_eq!(
        post(
            &app,
            &format!("/api/v1/peer-requests/{first}/cancel"),
            Some(&patient),
            &serde_json::json!({})
        )
        .await
        .status(),
        StatusCode::CONFLICT,
        "an accepted request is not cancelled from here"
    );

    // Decline with a note frees the slot.
    let second = json_body(request_slot(&app, &patient, &slots[1]).await).await["data"]["id"]
        .as_str()
        .unwrap()
        .to_string();
    let declined = post(
        &app,
        &format!("/api/v1/peer/requests/{second}/decline"),
        Some(&peer),
        &serde_json::json!({"note": "I'm away at that time, please pick another."}),
    )
    .await;
    assert_eq!(declined.status(), StatusCode::OK);
    let mine = json_body(get(&app, "/api/v1/peer-requests", Some(&patient)).await).await;
    let declined_row = mine["data"]
        .as_array()
        .unwrap()
        .iter()
        .find(|r| r["id"] == second.as_str())
        .unwrap()
        .clone();
    assert_eq!(declined_row["status"], "DECLINED");
    assert_eq!(
        declined_row["decline_note"],
        "I'm away at that time, please pick another."
    );
    let open = json_body(
        get(
            &app,
            &format!("/api/v1/peers/{peer_id}/slots"),
            Some(&patient),
        )
        .await,
    )
    .await;
    assert!(open["data"]
        .as_array()
        .unwrap()
        .iter()
        .any(|s| s["id"] == slots[1].as_str()));

    // The patient cancels a waiting request; it cannot then be accepted.
    let third = json_body(request_slot(&app, &patient, &slots[2]).await).await["data"]["id"]
        .as_str()
        .unwrap()
        .to_string();
    let cancelled = post(
        &app,
        &format!("/api/v1/peer-requests/{third}/cancel"),
        Some(&patient),
        &serde_json::json!({}),
    )
    .await;
    assert_eq!(cancelled.status(), StatusCode::OK);
    assert_eq!(json_body(cancelled).await["data"]["status"], "CANCELLED");
    assert_eq!(
        post(
            &app,
            &format!("/api/v1/peer/requests/{third}/accept"),
            Some(&peer),
            &serde_json::json!({})
        )
        .await
        .status(),
        StatusCode::CONFLICT
    );
    let open = json_body(
        get(
            &app,
            &format!("/api/v1/peers/{peer_id}/slots"),
            Some(&patient),
        )
        .await,
    )
    .await;
    assert!(open["data"]
        .as_array()
        .unwrap()
        .iter()
        .any(|s| s["id"] == slots[2].as_str()));
}

#[sqlx::test(migrations = "./migrations")]
async fn peer_requests_are_limited_and_isolated(pool: PgPool) {
    let (app, pool) = test_app(pool).await;
    let (_peer, _peer_id, slots) =
        approved_peer_with_slots(&app, &pool, PEER_EMAIL, "+254711220021", 4).await;
    let (other_peer, _, _) =
        approved_peer_with_slots(&app, &pool, "other.peer@example.test", "+254711220022", 0).await;
    let patient = make_token(uid(PATIENT_USER_ID), "PATIENT");

    let mut ids = Vec::new();
    for slot in &slots[..3] {
        let made = request_slot(&app, &patient, slot).await;
        assert_eq!(made.status(), StatusCode::CREATED);
        ids.push(
            json_body(made).await["data"]["id"]
                .as_str()
                .unwrap()
                .to_string(),
        );
    }
    assert_eq!(
        request_slot(&app, &patient, &slots[3]).await.status(),
        StatusCode::CONFLICT,
        "at most three requests may wait at once"
    );

    // Another peer cannot answer it, and a patient cannot accept it.
    assert_eq!(
        post(
            &app,
            &format!("/api/v1/peer/requests/{}/accept", ids[0]),
            Some(&other_peer),
            &serde_json::json!({})
        )
        .await
        .status(),
        StatusCode::NOT_FOUND
    );
    assert_eq!(
        post(
            &app,
            &format!("/api/v1/peer/requests/{}/accept", ids[0]),
            Some(&patient),
            &serde_json::json!({})
        )
        .await
        .status(),
        StatusCode::FORBIDDEN
    );
    let other_inbox = json_body(get(&app, "/api/v1/peer/requests", Some(&other_peer)).await).await;
    assert!(other_inbox["data"].as_array().unwrap().is_empty());

    // The database refuses a patient forging acceptance.
    let mut tx = pool.begin().await.unwrap();
    sqlx::query("SELECT set_config('app.current_role','PATIENT',true), set_config('app.current_user_id',$1,true)")
        .bind(PATIENT_USER_ID)
        .execute(&mut *tx)
        .await
        .unwrap();
    let forged = sqlx::query("UPDATE peer_requests SET status='ACCEPTED' WHERE id=$1")
        .bind(Uuid::parse_str(&ids[0]).unwrap())
        .execute(&mut *tx)
        .await;
    assert!(forged.is_err(), "a patient cannot accept their own request");
}

#[test]
fn peer_sees_only_a_display_name_and_age_band() {
    use hellodoctor_backend::api::v1::peer_handlers::{peer_age_range, peer_display_name};
    assert_eq!(peer_display_name("Amina Wanjiru Otieno"), "Amina O.");
    assert_eq!(peer_display_name("amina"), "amina");
    let today = chrono::NaiveDate::from_ymd_opt(2026, 11, 14).unwrap();
    let born = |y, m, d| chrono::NaiveDate::from_ymd_opt(y, m, d).unwrap();
    assert_eq!(
        peer_age_range(born(2008, 11, 15), today).as_deref(),
        Some("15-19")
    );
    assert_eq!(
        peer_age_range(born(2004, 1, 1), today).as_deref(),
        Some("20-24")
    );
    assert_eq!(
        peer_age_range(born(1980, 1, 1), today).as_deref(),
        Some("40+")
    );
}

#[sqlx::test(migrations = "./migrations")]
async fn accepted_request_opens_a_chat_that_never_closes(pool: PgPool) {
    let (app, pool) = test_app(pool).await;
    let (peer, _peer_id, slots) =
        approved_peer_with_slots(&app, &pool, PEER_EMAIL, "+254711220031", 1).await;
    let (other_peer, _, _) =
        approved_peer_with_slots(&app, &pool, "other.peer@example.test", "+254711220032", 0).await;
    let patient = make_token(uid(PATIENT_USER_ID), "PATIENT");
    let doctor = make_token(uid(DOCTOR1_USER_ID), "DOCTOR");

    let request = json_body(request_slot(&app, &patient, &slots[0]).await).await["data"]["id"]
        .as_str()
        .unwrap()
        .to_string();
    // No chat before acceptance.
    let none = json_body(get(&app, "/api/v1/peer-chats", Some(&patient)).await).await;
    assert!(none["data"].as_array().unwrap().is_empty());
    post(
        &app,
        &format!("/api/v1/peer/requests/{request}/accept"),
        Some(&peer),
        &serde_json::json!({}),
    )
    .await;
    let mine = json_body(get(&app, "/api/v1/peer-requests", Some(&patient)).await).await;
    let chat = mine["data"][0]["conversation_id"]
        .as_str()
        .unwrap()
        .to_string();

    // Patient writes; the send is idempotent by key.
    let msg = serde_json::json!({"content": "Hi Neema, thanks for accepting."});
    let sent = send(
        &app,
        "POST",
        &format!("/api/v1/peer-chats/{chat}/messages"),
        Some(&patient),
        Some(&msg),
        Some("k-1"),
    )
    .await;
    assert_eq!(sent.status(), StatusCode::CREATED);
    let first_id = json_body(sent).await["data"]["id"].clone();
    let replay = send(
        &app,
        "POST",
        &format!("/api/v1/peer-chats/{chat}/messages"),
        Some(&patient),
        Some(&msg),
        Some("k-1"),
    )
    .await;
    assert_eq!(json_body(replay).await["data"]["id"], first_id);

    // The peer sees it as unread, with the patient's display name only.
    let peer_list = json_body(get(&app, "/api/v1/peer-chats", Some(&peer)).await).await;
    assert_eq!(peer_list["data"][0]["counterpart_name"], "Patient U.");
    assert_eq!(peer_list["data"][0]["unread_count"], 1);
    let patient_list = json_body(get(&app, "/api/v1/peer-chats", Some(&patient)).await).await;
    assert_eq!(patient_list["data"][0]["counterpart_name"], "Neema Kamau");
    let notice: String = sqlx::query_scalar(
        "SELECT body FROM notifications WHERE type='NEW_CHAT_MESSAGE' AND related_entity_type='PEER_CHAT' LIMIT 1",
    )
    .fetch_one(&pool)
    .await
    .unwrap();
    assert!(
        !notice.contains("thanks for accepting"),
        "no message text in notifications"
    );

    // Read receipt clears the unread count.
    assert_eq!(
        post(
            &app,
            &format!("/api/v1/peer-chats/{chat}/read"),
            Some(&peer),
            &serde_json::json!({})
        )
        .await
        .status(),
        StatusCode::OK
    );
    let peer_list = json_body(get(&app, "/api/v1/peer-chats", Some(&peer)).await).await;
    assert_eq!(peer_list["data"][0]["unread_count"], 0);

    // Marking the session complete keeps the chat open (no lock).
    assert_eq!(
        post(
            &app,
            &format!("/api/v1/peer/requests/{request}/complete"),
            Some(&peer),
            &serde_json::json!({})
        )
        .await
        .status(),
        StatusCode::OK
    );
    let later = send(
        &app,
        "POST",
        &format!("/api/v1/peer-chats/{chat}/messages"),
        Some(&peer),
        Some(&serde_json::json!({"content": "Reach out any time."})),
        None,
    )
    .await;
    assert_eq!(later.status(), StatusCode::CREATED);
    let thread = json_body(
        get(
            &app,
            &format!("/api/v1/peer-chats/{chat}/messages"),
            Some(&patient),
        )
        .await,
    )
    .await;
    assert_eq!(thread["data"].as_array().unwrap().len(), 2);

    // An image goes through the same compression and encrypted storage.
    let image = post(
        &app,
        &format!("/api/v1/peer-chats/{chat}/attachments"),
        Some(&patient),
        &serde_json::json!({"mime_type": "image/jpeg", "base64_content": minimal_jpeg_base64()}),
    )
    .await;
    assert_eq!(image.status(), StatusCode::CREATED);
    let image_id = json_body(image).await["data"]["id"]
        .as_str()
        .unwrap()
        .to_string();
    let viewed = get(
        &app,
        &format!("/api/v1/peer-chats/{chat}/messages/{image_id}/attachment"),
        Some(&peer),
    )
    .await;
    assert_eq!(viewed.status(), StatusCode::OK);
    assert_eq!(viewed.headers()["cache-control"], "no-store, private");

    // Nobody else can read or write it.
    assert_eq!(
        get(
            &app,
            &format!("/api/v1/peer-chats/{chat}/messages"),
            Some(&other_peer)
        )
        .await
        .status(),
        StatusCode::NOT_FOUND
    );
    assert_eq!(
        get(
            &app,
            &format!("/api/v1/peer-chats/{chat}/messages"),
            Some(&doctor)
        )
        .await
        .status(),
        StatusCode::FORBIDDEN
    );
    let other_list = json_body(get(&app, "/api/v1/peer-chats", Some(&other_peer)).await).await;
    assert!(other_list["data"].as_array().unwrap().is_empty());

    // Admin Peer Directory: counts and who was supported, never the topic
    // or any message.
    let peer_id = _peer_id;
    let admin = token_for_real_role(&pool, "ADMIN").await;
    let stored_messages: i64 = sqlx::query_scalar("SELECT count(*) FROM peer_messages")
        .fetch_one(&pool)
        .await
        .unwrap();
    let directory = json_body(get(&app, "/api/v1/admin/peer-directory", Some(&admin)).await).await;
    let row = directory["data"]
        .as_array()
        .unwrap()
        .iter()
        .find(|r| r["id"] == peer_id.as_str())
        .expect("the peer is listed")
        .clone();
    assert_eq!(row["patients_supported"], 1);
    assert_eq!(row["sessions_completed"], 1);
    assert_eq!(row["chat_sessions"], 1);
    assert_eq!(row["messages"], stored_messages);
    let history = get(
        &app,
        &format!("/api/v1/admin/peers/{peer_id}/history"),
        Some(&admin),
    )
    .await;
    assert_eq!(history.status(), StatusCode::OK);
    let history = json_body(history).await;
    let session = &history["data"]["sessions"][0];
    assert_eq!(session["request_id"], request.as_str());
    assert!(!session["patient_name"].as_str().unwrap().is_empty());
    assert_eq!(session["messages"], stored_messages);
    assert!(session.get("topic").is_none());
    let raw = history.to_string();
    assert!(!raw.contains("thanks for accepting"), "no message content");
    let events: Vec<&str> = history["data"]["status_history"]
        .as_array()
        .unwrap()
        .iter()
        .map(|e| e["event"].as_str().unwrap())
        .collect();
    assert_eq!(events, ["CREATED", "APPROVED"]);
    // Peers and patients cannot use the Admin views.
    for token in [&peer, &patient] {
        assert_eq!(
            get(&app, "/api/v1/admin/peer-directory", Some(token))
                .await
                .status(),
            StatusCode::FORBIDDEN
        );
    }
    let viewed: i64 = sqlx::query_scalar(
        "SELECT count(*) FROM audit_events WHERE action = 'PEER_NAVIGATOR_HISTORY_VIEWED'",
    )
    .fetch_one(&pool)
    .await
    .unwrap();
    assert_eq!(viewed, 1, "viewing a peer's history is audited");
}

async fn peer_presence(
    state: &AppState,
    channel: &str,
    uid: u32,
    id: &str,
    joined: bool,
    seq: i64,
) -> bool {
    use hellodoctor_backend::services::consultation_presence_service::{
        apply_provider_event, ProviderPresenceEvent, ProviderPresenceKind,
    };
    apply_provider_event(
        state,
        ProviderPresenceEvent {
            provider_event_id: id.into(),
            channel_name: channel.into(),
            participant_uid: uid,
            kind: if joined {
                ProviderPresenceKind::Joined
            } else {
                ProviderPresenceKind::Left
            },
            provider_sequence: seq,
            provider_event_at: chrono::Utc::now(),
        },
    )
    .await
    .unwrap()
}

#[sqlx::test(migrations = "./migrations")]
async fn peer_call_uses_the_doctor_join_window_and_empty_room_rules(pool: PgPool) {
    use hellodoctor_backend::services::agora_token_service::derive_uid;
    use hellodoctor_backend::services::peer_call_service::PeerCallService;
    let (app, pool, state) = test_app_and_state(pool).await;
    let (peer, _peer_id, slots) =
        approved_peer_with_slots(&app, &pool, PEER_EMAIL, "+254711220041", 1).await;
    let (other_peer, _, _) =
        approved_peer_with_slots(&app, &pool, "other.peer@example.test", "+254711220042", 0).await;
    let patient = make_token(uid(PATIENT_USER_ID), "PATIENT");
    let request = json_body(
        post(
            &app,
            "/api/v1/peer-requests",
            Some(&patient),
            &serde_json::json!({"slot_id": slots[0], "support_type": "CALL", "topic": "Talking things through"}),
        )
        .await,
    )
    .await["data"]["id"]
        .as_str()
        .unwrap()
        .to_string();

    // Not joinable until the peer accepts.
    let call = json_body(
        get(
            &app,
            &format!("/api/v1/peer-requests/{request}/call"),
            Some(&patient),
        )
        .await,
    )
    .await;
    assert_eq!(call["data"]["join"]["eligible"], false);
    assert_eq!(call["data"]["join"]["reason"], "INVALID_STATE");
    assert_eq!(
        post(
            &app,
            &format!("/api/v1/peer-requests/{request}/rtc-token"),
            Some(&patient),
            &serde_json::json!({})
        )
        .await
        .status(),
        StatusCode::CONFLICT
    );
    post(
        &app,
        &format!("/api/v1/peer/requests/{request}/accept"),
        Some(&peer),
        &serde_json::json!({}),
    )
    .await;

    // Inside the window both parties get tokens for the same peer_ channel.
    let call = json_body(
        get(
            &app,
            &format!("/api/v1/peer-requests/{request}/call"),
            Some(&patient),
        )
        .await,
    )
    .await;
    assert_eq!(call["data"]["join"]["eligible"], true);
    let patient_token = json_body(
        post(
            &app,
            &format!("/api/v1/peer-requests/{request}/rtc-token"),
            Some(&patient),
            &serde_json::json!({}),
        )
        .await,
    )
    .await;
    let peer_token = json_body(
        post(
            &app,
            &format!("/api/v1/peer-requests/{request}/rtc-token"),
            Some(&peer),
            &serde_json::json!({}),
        )
        .await,
    )
    .await;
    let channel = patient_token["data"]["channel_name"]
        .as_str()
        .unwrap()
        .to_string();
    assert!(channel.starts_with("peer_"));
    assert_eq!(peer_token["data"]["channel_name"], channel.as_str());
    assert_ne!(patient_token["data"]["uid"], peer_token["data"]["uid"]);
    assert!(patient_token["data"]["token"].as_str().unwrap().len() > 20);
    assert_eq!(
        post(
            &app,
            &format!("/api/v1/peer-requests/{request}/rtc-token"),
            Some(&other_peer),
            &serde_json::json!({})
        )
        .await
        .status(),
        StatusCode::NOT_FOUND,
        "nobody else can join"
    );

    // Presence from the Agora webhook: both join, both leave -> grace period.
    let peer_user: Uuid = sqlx::query_scalar("SELECT peer_user_id FROM peer_requests WHERE id=$1")
        .bind(Uuid::parse_str(&request).unwrap())
        .fetch_one(&pool)
        .await
        .unwrap();
    let patient_uid = derive_uid(&channel, uid(PATIENT_USER_ID).into());
    let peer_uid = derive_uid(&channel, peer_user.into());
    assert!(peer_presence(&state, &channel, patient_uid, "e1", true, 1).await);
    assert!(peer_presence(&state, &channel, peer_uid, "e2", true, 1).await);
    assert!(
        !peer_presence(&state, &channel, peer_uid, "e2-dup", true, 1).await,
        "out-of-order ignored"
    );
    let status: String =
        sqlx::query_scalar("SELECT status FROM peer_call_sessions WHERE channel_name=$1")
            .bind(&channel)
            .fetch_one(&pool)
            .await
            .unwrap();
    assert_eq!(status, "ACTIVE");
    assert!(peer_presence(&state, &channel, patient_uid, "e3", false, 2).await);
    assert!(peer_presence(&state, &channel, peer_uid, "e4", false, 2).await);
    let (recovery, seconds): (String, f64) = sqlx::query_as(
        "SELECT recovery_state, extract(epoch FROM empty_room_deadline - clock_timestamp())::float8 \
         FROM peer_call_sessions WHERE channel_name=$1",
    )
    .bind(&channel)
    .fetch_one(&pool)
    .await
    .unwrap();
    assert_eq!(recovery, "GRACE_PERIOD");
    assert!(
        (170.0..=181.0).contains(&seconds),
        "the doctor 180-second grace: {seconds}"
    );

    // A rejoin inside the grace keeps the room.
    assert!(peer_presence(&state, &channel, peer_uid, "e5", true, 3).await);
    let recovery: String =
        sqlx::query_scalar("SELECT recovery_state FROM peer_call_sessions WHERE channel_name=$1")
            .bind(&channel)
            .fetch_one(&pool)
            .await
            .unwrap();
    assert_eq!(recovery, "NONE");
    assert!(peer_presence(&state, &channel, peer_uid, "e6", false, 4).await);

    // Past the grace the sweep ends the room; no new call token, chat stays open.
    sqlx::query("UPDATE peer_call_sessions SET empty_room_deadline = clock_timestamp() - interval '1 second' WHERE channel_name=$1")
        .bind(&channel)
        .execute(&pool)
        .await
        .unwrap();
    assert_eq!(
        PeerCallService::expire_empty_rooms(&state).await.unwrap(),
        1
    );
    let call = json_body(
        get(
            &app,
            &format!("/api/v1/peer-requests/{request}/call"),
            Some(&patient),
        )
        .await,
    )
    .await;
    assert_eq!(call["data"]["session_status"], "ENDED");
    assert_eq!(call["data"]["join"]["eligible"], false);
    assert_eq!(
        post(
            &app,
            &format!("/api/v1/peer-requests/{request}/rtc-token"),
            Some(&patient),
            &serde_json::json!({})
        )
        .await
        .status(),
        StatusCode::FORBIDDEN
    );
    let chat: Uuid = sqlx::query_scalar("SELECT id FROM peer_conversations WHERE request_id=$1")
        .bind(Uuid::parse_str(&request).unwrap())
        .fetch_one(&pool)
        .await
        .unwrap();
    assert_eq!(
        post(
            &app,
            &format!("/api/v1/peer-chats/{chat}/messages"),
            Some(&patient),
            &serde_json::json!({"content": "Thanks for the call."})
        )
        .await
        .status(),
        StatusCode::CREATED
    );
}

async fn care_sign_in(
    app: &axum::Router,
    email: &str,
    password: &str,
) -> axum::http::Response<Body> {
    let started = post(
        app,
        "/api/v1/auth/care/login",
        None,
        &serde_json::json!({"email": email, "password": password}),
    )
    .await;
    if started.status() != StatusCode::OK {
        return started;
    }
    let started = json_body(started).await;
    post(
        app,
        "/api/v1/auth/care/verify-otp",
        None,
        &serde_json::json!({
            "session_token": started["data"]["session_token"],
            "otp_code": started["data"]["debug_otp_code"]
        }),
    )
    .await
}

#[sqlx::test(migrations = "./migrations")]
async fn one_care_sign_in_serves_doctors_and_peers(pool: PgPool) {
    let (app, pool, state) = test_app_and_state(pool).await;
    approved_peer_with_slots(&app, &pool, PEER_EMAIL, "+254711220051", 0).await;
    expire_otp_delivery_cooldown(&state, PEER_EMAIL).await;
    let peer = care_sign_in(&app, PEER_EMAIL, PEER_PASSWORD).await;
    assert_eq!(peer.status(), StatusCode::OK);
    assert_eq!(json_body(peer).await["data"]["user"]["role"], "PEER");
    let doctor = care_sign_in(&app, SEED_DOCTOR1_EMAIL, SEED_DOCTOR1_PASSWORD).await;
    assert_eq!(doctor.status(), StatusCode::OK);
    assert_eq!(json_body(doctor).await["data"]["user"]["role"], "DOCTOR");
    assert_eq!(
        care_sign_in(&app, PEER_EMAIL, "Wrong-Password-1!")
            .await
            .status(),
        StatusCode::UNAUTHORIZED
    );
    give_seed_patient_email_credentials(&pool).await;
    assert_eq!(
        care_sign_in(&app, SEED_PATIENT_TEST_EMAIL, SEED_PATIENT_TEST_PASSWORD)
            .await
            .status(),
        StatusCode::UNAUTHORIZED,
        "patients cannot use the Care app sign-in"
    );
}

/// Peer account emails are queued with the business event: sign-up
/// ("application received") and each Admin decision. Names in account
/// emails resolve for every role (they used to come back empty, so doctors
/// were greeted "Dr. Colleague").
#[sqlx::test(migrations = "./migrations")]
async fn peer_emails_are_queued_and_account_names_resolve(pool: PgPool) {
    let (app, pool, state) = test_app_and_state(pool).await;
    let created = register_peer(&app, &peer_docs(&pool).await, PEER_EMAIL, "+254711220091").await;
    assert_eq!(created.status(), StatusCode::CREATED);
    let peer_id = Uuid::parse_str(
        json_body(created).await["data"]["peer_id"]
            .as_str()
            .unwrap(),
    )
    .unwrap();
    let queued = |pool: PgPool| async move {
        let rows: Vec<(String, String)> = sqlx::query_as(
            "SELECT email_type, recipient_email FROM email_outbox              WHERE related_entity_type = 'PEER_NAVIGATOR' AND related_entity_id = $1              ORDER BY created_at",
        )
        .bind(peer_id)
        .fetch_all(&pool)
        .await
        .unwrap();
        rows
    };
    assert_eq!(
        queued(pool.clone()).await,
        vec![(
            "PEER_APPLICATION_RECEIVED".to_string(),
            PEER_EMAIL.to_string()
        )]
    );

    let admin = token_for_real_role(&pool, "ADMIN").await;
    for (action, note) in [
        ("approve", None),
        ("suspend", Some("Paused for refresher training.")),
        ("reinstate", None),
    ] {
        let decided = post(
            &app,
            &format!("/api/v1/admin/peers/{peer_id}/{action}"),
            Some(&admin),
            &serde_json::json!({ "note": note }),
        )
        .await;
        assert_eq!(decided.status(), StatusCode::OK, "{action}");
    }
    let types: Vec<String> = queued(pool.clone())
        .await
        .into_iter()
        .map(|r| r.0)
        .collect();
    assert_eq!(
        types,
        [
            "PEER_APPLICATION_RECEIVED",
            "PEER_APPROVED",
            "PEER_SUSPENDED",
            "PEER_REINSTATED"
        ]
    );

    // The dispatch worker's pool can read the peer it renders for.
    let rendered_from =
        hellodoctor_backend::repository::peer_repo::find_by_id(&state.system_db, peer_id)
            .await
            .unwrap()
            .expect("system worker reads peer_profiles");
    assert_eq!(rendered_from.full_name, "Neema Kamau");

    // Account-email greetings resolve for peers, doctors and patients.
    let first_name = |user_id: Uuid| {
        let state = state.clone();
        async move {
            let user = hellodoctor_backend::repository::user_repo::find_by_id(
                &state.system_db,
                user_id.into(),
            )
            .await
            .unwrap()
            .unwrap();
            hellodoctor_backend::services::password_reset_service::account_first_name(&state, &user)
                .await
        }
    };
    assert_eq!(
        first_name(rendered_from.user_id.into_inner()).await,
        "Neema"
    );
    // A verified doctor's name changes only as an Admin.
    let mut tx = pool.begin().await.unwrap();
    sqlx::query("SELECT set_config('app.current_role','ADMIN',true)")
        .execute(&mut *tx)
        .await
        .unwrap();
    let doctor_user: Uuid = sqlx::query_scalar(
        "UPDATE doctor_profiles SET full_name = 'Dr. Jane Mwangi'          WHERE id = (SELECT id FROM doctor_profiles WHERE deleted_at IS NULL LIMIT 1) RETURNING user_id",
    )
    .fetch_one(&mut *tx)
    .await
    .unwrap();
    tx.commit().await.unwrap();
    assert_eq!(first_name(doctor_user).await, "Jane");
    let (patient_user, patient_name): (Uuid, String) = sqlx::query_as(
        "SELECT user_id, full_name FROM patient_profiles          WHERE user_id IS NOT NULL AND guardian_patient_id IS NULL LIMIT 1",
    )
    .fetch_one(&pool)
    .await
    .unwrap();
    assert_eq!(
        first_name(patient_user).await,
        patient_name.split_whitespace().next().unwrap()
    );
}

/// Every Admin action is audited: handlers that write their own row are not
/// doubled; record reads and changes without one get a generic row; opening
/// a record the console already loaded is recorded through
/// `/admin/audit/views`. The patient record lists peer sessions.
#[sqlx::test(migrations = "./migrations")]
async fn admin_actions_and_record_views_are_audited(pool: PgPool) {
    let (app, pool) = test_app(pool).await;
    let (_peer, peer_id, slots) =
        approved_peer_with_slots(&app, &pool, PEER_EMAIL, "+254711220071", 1).await;
    let patient = make_token(uid(PATIENT_USER_ID), "PATIENT");
    let request = json_body(request_slot(&app, &patient, &slots[0]).await).await["data"]["id"]
        .as_str()
        .unwrap()
        .to_string();
    let admin = token_for_real_role(&pool, "ADMIN").await;
    let count = |pool: PgPool, action: &'static str| async move {
        sqlx::query_scalar::<_, i64>("SELECT count(*) FROM audit_events WHERE action = $1")
            .bind(action)
            .fetch_one(&pool)
            .await
            .unwrap()
    };

    // The approval (in approved_peer_with_slots) wrote its own row only.
    assert_eq!(count(pool.clone(), "PEER_NAVIGATOR_APPROVED").await, 1);
    assert_eq!(count(pool.clone(), "ADMIN_ACTION").await, 0);

    // A record read without its own audit row gets a generic one.
    let patient_id: Uuid = sqlx::query_scalar("SELECT patient_id FROM peer_requests WHERE id = $1")
        .bind(Uuid::parse_str(&request).unwrap())
        .fetch_one(&pool)
        .await
        .unwrap();
    let dossier = get(
        &app,
        &format!("/api/v1/admin/patients/{patient_id}/dossier"),
        Some(&admin),
    )
    .await;
    assert!(dossier.status().is_success() || dossier.status().is_client_error());
    let (route, resource): (Value, Option<Uuid>) = sqlx::query_as(
        "SELECT after_data, resource_id FROM audit_events WHERE action = 'PATIENT_RECORD_VIEWED' \
         ORDER BY created_at DESC LIMIT 1",
    )
    .fetch_one(&pool)
    .await
    .unwrap();
    assert_eq!(route["route"], "/admin/patients/:id/dossier");
    assert_eq!(resource, Some(patient_id));

    // Lists are not recorded.
    let before = count(pool.clone(), "PATIENT_RECORD_VIEWED").await;
    get(&app, "/api/v1/admin/patients", Some(&admin)).await;
    assert_eq!(count(pool.clone(), "PATIENT_RECORD_VIEWED").await, before);

    // Opening records already loaded in the console.
    for (kind, id, action, expected) in [
        (
            "PATIENT",
            patient_id.to_string(),
            "PATIENT_RECORD_VIEWED",
            2,
        ),
        (
            "PEER_NAVIGATOR",
            peer_id.clone(),
            "PEER_NAVIGATOR_RECORD_VIEWED",
            1,
        ),
    ] {
        let viewed = post(
            &app,
            "/api/v1/admin/audit/views",
            Some(&admin),
            &serde_json::json!({"resource_type": kind, "resource_id": id}),
        )
        .await;
        assert_eq!(viewed.status(), StatusCode::OK);
        assert_eq!(count(pool.clone(), action).await, expected, "{action}");
    }
    assert_eq!(
        post(
            &app,
            "/api/v1/admin/audit/views",
            Some(&admin),
            &serde_json::json!({"resource_type": "WHATEVER", "resource_id": peer_id}),
        )
        .await
        .status(),
        StatusCode::UNPROCESSABLE_ENTITY
    );
    assert_eq!(
        post(
            &app,
            "/api/v1/admin/audit/views",
            Some(&patient),
            &serde_json::json!({"resource_type": "PATIENT", "resource_id": patient_id}),
        )
        .await
        .status(),
        StatusCode::FORBIDDEN
    );
    // Successful views audited themselves; only the rejected attempt got a
    // generic row, marked FAILED with its status.
    let failed: Vec<(String, Value)> =
        sqlx::query_as("SELECT result, after_data FROM audit_events WHERE action = 'ADMIN_ACTION'")
            .fetch_all(&pool)
            .await
            .unwrap();
    assert_eq!(failed.len(), 1);
    assert_eq!(failed[0].0, "FAILED");
    assert_eq!(failed[0].1["status"], 422);

    // The patient record lists peer sessions, without topic or messages.
    let sessions = get(
        &app,
        &format!("/api/v1/admin/patients/{patient_id}/peer-sessions"),
        Some(&admin),
    )
    .await;
    assert_eq!(sessions.status(), StatusCode::OK);
    let sessions = json_body(sessions).await;
    assert_eq!(sessions["data"][0]["request_id"], request.as_str());
    assert_eq!(sessions["data"][0]["peer_name"], "Neema Kamau");
    assert_eq!(sessions["data"][0]["status"], "PENDING");
    assert!(sessions["data"][0].get("topic").is_none());
    assert_eq!(
        get(
            &app,
            &format!("/api/v1/admin/patients/{patient_id}/peer-sessions"),
            Some(&patient),
        )
        .await
        .status(),
        StatusCode::FORBIDDEN
    );
}

/// Hostile input is refused or stored as plain text; peer chat takes photos
/// only.
#[sqlx::test(migrations = "./migrations")]
async fn peer_inputs_reject_spoofing_files_and_treat_sql_as_text(pool: PgPool) {
    let (app, pool) = test_app(pool).await;
    // A bidirectional override in a name is refused.
    let spoofed = post(
        &app,
        "/api/v1/auth/peer/register",
        None,
        &serde_json::json!({
            "full_name": "Neema \u{202E}Kamau",
            "email": "spoof.peer@example.test",
            "phone_number": "+254711220081",
            "password": PEER_PASSWORD,
            "county": "Kisumu",
            "organization": "Kisumu Youth Centre",
            "accepted_documents": peer_docs(&pool).await
        }),
    )
    .await;
    assert_eq!(spoofed.status(), StatusCode::UNPROCESSABLE_ENTITY);
    // The facility is required at sign-up.
    let no_facility = post(
        &app,
        "/api/v1/auth/peer/register",
        None,
        &serde_json::json!({
            "full_name": "Neema Kamau",
            "email": "nofacility.peer@example.test",
            "phone_number": "+254711220083",
            "password": PEER_PASSWORD,
            "county": "Siaya",
            "organization": "  ",
            "accepted_documents": peer_docs(&pool).await
        }),
    )
    .await;
    assert_eq!(no_facility.status(), StatusCode::UNPROCESSABLE_ENTITY);

    let (peer, _peer_id, slots) =
        approved_peer_with_slots(&app, &pool, PEER_EMAIL, "+254711220082", 1).await;
    let patient = make_token(uid(PATIENT_USER_ID), "PATIENT");
    // SQL in a topic is just text: stored verbatim, nothing executed.
    let injection = "x'); DROP TABLE peer_requests; --";
    let made = post(
        &app,
        "/api/v1/peer-requests",
        Some(&patient),
        &serde_json::json!({"slot_id": slots[0], "support_type": "CHAT", "topic": injection}),
    )
    .await;
    assert_eq!(made.status(), StatusCode::CREATED);
    let request = json_body(made).await["data"]["id"]
        .as_str()
        .unwrap()
        .to_string();
    let stored: String = sqlx::query_scalar("SELECT topic FROM peer_requests WHERE id = $1")
        .bind(Uuid::parse_str(&request).unwrap())
        .fetch_one(&pool)
        .await
        .unwrap();
    assert_eq!(stored, injection);

    // Accept, then try to send a PDF and a script renamed as a photo.
    let accepted = post(
        &app,
        &format!("/api/v1/peer/requests/{request}/accept"),
        Some(&peer),
        &serde_json::json!({}),
    )
    .await;
    assert_eq!(accepted.status(), StatusCode::OK);
    let mine = json_body(get(&app, "/api/v1/peer-requests", Some(&patient)).await).await;
    let chat = mine["data"][0]["conversation_id"]
        .as_str()
        .unwrap()
        .to_string();
    for (mime, bytes) in [
        (
            "application/pdf",
            b"%PDF-1.4\n1 0 obj << >> endobj\n%%EOF".as_slice(),
        ),
        ("text/plain", b"hello".as_slice()),
        ("image/png", b"<script>alert(1)</script>".as_slice()),
    ] {
        let sent = post(
            &app,
            &format!("/api/v1/peer-chats/{chat}/attachments"),
            Some(&patient),
            &serde_json::json!({"mime_type": mime, "base64_content": STANDARD.encode(bytes)}),
        )
        .await;
        assert_eq!(sent.status(), StatusCode::UNPROCESSABLE_ENTITY, "{mime}");
    }
}

/// Peer-support sessions email both sides like a consultation does: the peer
/// on a new request, a booking and a cancellation; the patient on a
/// confirmation and a decline. No email carries the topic or, to the peer,
/// the patient's name.
#[sqlx::test(migrations = "./migrations")]
async fn peer_session_emails_reach_both_sides_without_the_topic(pool: PgPool) {
    let (_, pool, mut state) = test_app_and_state(pool).await;
    let transport = capture_transport();
    state.email_transport = transport.clone();
    let app = hellodoctor_backend::api::create_router(state);
    let patient_email = "session.patient@example.test";
    sqlx::query("UPDATE users SET email = $1 WHERE id = $2")
        .bind(patient_email)
        .bind(uid(PATIENT_USER_ID))
        .execute(&pool)
        .await
        .unwrap();
    let (peer, _peer_id, slots) =
        approved_peer_with_slots(&app, &pool, PEER_EMAIL, "+254711220051", 3).await;
    let patient = make_token(uid(PATIENT_USER_ID), "PATIENT");
    let mut ids = Vec::new();
    for slot in &slots {
        let made = request_slot(&app, &patient, slot).await;
        assert_eq!(made.status(), StatusCode::CREATED);
        ids.push(
            json_body(made).await["data"]["id"]
                .as_str()
                .unwrap()
                .to_string(),
        );
    }
    for (path, token) in [
        (format!("/api/v1/peer/requests/{}/accept", ids[0]), &peer),
        (format!("/api/v1/peer/requests/{}/decline", ids[1]), &peer),
        (format!("/api/v1/peer-requests/{}/cancel", ids[2]), &patient),
    ] {
        let response = post(&app, &path, Some(token), &serde_json::json!({})).await;
        assert_eq!(response.status(), StatusCode::OK, "{path}");
    }
    let types = [
        "PEER_SESSION_REQUESTED",
        "PEER_SESSION_BOOKED",
        "PEER_SESSION_CANCELLED",
        "PEER_SESSION_CONFIRMED",
        "PEER_SESSION_DECLINED",
    ];
    wait_for_sent_emails(&pool, &types).await;

    let mut queued: Vec<(String, String)> = sqlx::query_as(
        "SELECT email_type, recipient_email FROM email_outbox WHERE email_type LIKE 'PEER_SESSION_%'",
    )
    .fetch_all(&pool)
    .await
    .unwrap();
    queued.sort();
    let mut expected: Vec<(String, String)> = [
        ("PEER_SESSION_BOOKED", PEER_EMAIL),
        ("PEER_SESSION_CANCELLED", PEER_EMAIL),
        ("PEER_SESSION_CONFIRMED", patient_email),
        ("PEER_SESSION_DECLINED", patient_email),
        ("PEER_SESSION_REQUESTED", PEER_EMAIL),
        ("PEER_SESSION_REQUESTED", PEER_EMAIL),
        ("PEER_SESSION_REQUESTED", PEER_EMAIL),
    ]
    .iter()
    .map(|(t, r)| (t.to_string(), r.to_string()))
    .collect();
    expected.sort();
    assert_eq!(queued, expected);

    let sent = transport.sent.lock().unwrap().clone();
    let subjects: Vec<&str> = sent.iter().map(|m| m.1.as_str()).collect();
    for subject in [
        "You have a new support request.",
        "Your support session is booked.",
        "A support request was cancelled.",
        "Your support session is confirmed.",
        "Your support request wasn't accepted.",
    ] {
        assert!(subjects.contains(&subject), "missing: {subject}");
    }
    for (recipient, subject, html, text) in sent
        .iter()
        .filter(|m| m.1.contains("support session") || m.1.contains("support request"))
    {
        for body in [html, text] {
            assert!(
                !body.contains("PrEP"),
                "{subject}: the topic never reaches an email"
            );
            assert!(body.contains("EAT"), "{subject}: the session time is shown");
            if recipient == PEER_EMAIL {
                assert!(
                    !body.contains("Patient User"),
                    "{subject}: no patient name to the peer"
                );
            }
        }
    }
    let confirmed = sent
        .iter()
        .find(|m| m.1 == "Your support session is confirmed.")
        .unwrap();
    assert!(confirmed.3.contains("Hello Patient,") && confirmed.3.contains("Neema"));
}

/// Once an accepted session's call window has passed, every list both sides
/// read says the call is closed, so neither app offers "Start call" for it.
#[sqlx::test(migrations = "./migrations")]
async fn a_past_peer_session_reports_its_call_as_closed_on_every_list(pool: PgPool) {
    let (app, pool, _state) = test_app_and_state(pool).await;
    let (peer, _peer_id, slots) =
        approved_peer_with_slots(&app, &pool, PEER_EMAIL, "+254711220043", 1).await;
    let patient = make_token(uid(PATIENT_USER_ID), "PATIENT");
    let request = json_body(request_slot(&app, &patient, &slots[0]).await).await["data"]["id"]
        .as_str()
        .unwrap()
        .to_string();
    post(
        &app,
        &format!("/api/v1/peer/requests/{request}/accept"),
        Some(&peer),
        &serde_json::json!({}),
    )
    .await;

    let closed = |app: &axum::Router, path: &'static str, token: String, key: &'static str| {
        let app = app.clone();
        let request = request.clone();
        async move {
            let body = json_body(get(&app, path, Some(&token)).await).await;
            body["data"]
                .as_array()
                .unwrap()
                .iter()
                .find(|r| r[key] == request.as_str())
                .unwrap_or_else(|| panic!("{path} lists the request"))["call_closed"]
                .clone()
        }
    };
    assert_eq!(
        closed(&app, "/api/v1/peer-requests", patient.clone(), "id").await,
        false
    );
    assert_eq!(
        closed(&app, "/api/v1/peer/requests", peer.clone(), "id").await,
        false
    );
    assert_eq!(
        closed(&app, "/api/v1/peer-chats", patient.clone(), "request_id").await,
        false
    );

    // The call was held and hung up: the room cannot be reopened. (The
    // time-based close is unit-tested in peer_repo; slot times are immutable.)
    sqlx::query(
        "INSERT INTO peer_call_sessions (request_id, channel_name, patient_user_id, peer_user_id, status, ended_at)          SELECT r.id, 'peer_' || replace(r.id::text, '-', ''), r.patient_user_id, r.peer_user_id, 'ENDED', now()          FROM peer_requests r WHERE r.id = $1",
    )
    .bind(Uuid::parse_str(&request).unwrap())
    .execute(&pool)
    .await
    .unwrap();
    assert_eq!(
        closed(&app, "/api/v1/peer-requests", patient.clone(), "id").await,
        true
    );
    assert_eq!(
        closed(&app, "/api/v1/peer/requests", peer.clone(), "id").await,
        true
    );
    assert_eq!(
        closed(&app, "/api/v1/peer-chats", patient.clone(), "request_id").await,
        true
    );
    assert_eq!(
        closed(&app, "/api/v1/peer-chats", peer.clone(), "request_id").await,
        true
    );
}

fn tiny_png_base64() -> String {
    let img = image::RgbImage::from_pixel(2, 2, image::Rgb([20, 160, 90]));
    let mut buf = std::io::Cursor::new(Vec::new());
    image::DynamicImage::ImageRgb8(img)
        .write_to(&mut buf, image::ImageFormat::Png)
        .unwrap();
    STANDARD.encode(buf.into_inner())
}

async fn photo_bytes(app: &axum::Router, url: &str, token: &str) -> (StatusCode, Vec<u8>) {
    let res = get(app, url, Some(token)).await;
    let status = res.status();
    (
        status,
        res.into_body().collect().await.unwrap().to_bytes().to_vec(),
    )
}

/// Migration `20261222000014_counterpart_photos`: a peer saves a photo, the
/// peer of a request sees its patient's photo (and the patient the peer's),
/// and nobody else sees either.
#[sqlx::test(migrations = "./migrations")]
async fn peer_photo_and_request_counterpart_photos(pool: PgPool) {
    let (app, pool) = test_app(pool).await;
    let (peer, _peer_id, slots) =
        approved_peer_with_slots(&app, &pool, PEER_EMAIL, "+254711220101", 1).await;
    let (other_peer, _, _) =
        approved_peer_with_slots(&app, &pool, "other.peer@example.test", "+254711220102", 0).await;
    let patient = make_token(uid(PATIENT_USER_ID), "PATIENT");
    let doctor = make_token(uid(DOCTOR1_USER_ID), "DOCTOR");

    // Own peer photo: none, upload, read back, remove.
    let own = "/api/v1/peer/profile/photo";
    assert_eq!(photo_bytes(&app, own, &peer).await.0, StatusCode::NOT_FOUND);
    let body = serde_json::json!({"mime_type": "image/png", "base64_content": tiny_png_base64()});
    assert_eq!(
        post(&app, own, Some(&peer), &body).await.status(),
        StatusCode::OK
    );
    let (status, peer_photo) = photo_bytes(&app, own, &peer).await;
    assert_eq!(status, StatusCode::OK);
    assert!(image::load_from_memory(&peer_photo).is_ok());
    assert_eq!(
        post(&app, own, Some(&patient), &body).await.status(),
        StatusCode::FORBIDDEN,
        "only a peer has a peer photo"
    );

    // The patient saves a photo and requests the peer.
    let up = post(&app, "/api/v1/patients/me/photo", Some(&patient), &body).await;
    assert_eq!(up.status(), StatusCode::OK);
    let (_, patient_photo) = photo_bytes(&app, "/api/v1/patients/me/photo", &patient).await;
    let request = json_body(request_slot(&app, &patient, &slots[0]).await).await["data"]["id"]
        .as_str()
        .unwrap()
        .to_string();
    let url = format!("/api/v1/peer-requests/{request}/counterpart-photo");

    // Only asked for: the patient sees the peer's photo, the peer none.
    assert_eq!(
        photo_bytes(&app, &url, &peer).await.0,
        StatusCode::NOT_FOUND
    );
    assert_eq!(photo_bytes(&app, &url, &patient).await.0, StatusCode::OK);

    // Accepted: both see each other.
    let accept = format!("/api/v1/peer/requests/{request}/accept");
    let accepted = post(&app, &accept, Some(&peer), &serde_json::json!({})).await;
    assert_eq!(accepted.status(), StatusCode::OK);
    let (status, bytes) = photo_bytes(&app, &url, &peer).await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(bytes, patient_photo);
    let (status, bytes) = photo_bytes(&app, &url, &patient).await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(bytes, peer_photo);

    // Another peer, a doctor and an Admin see nothing.
    assert_eq!(
        photo_bytes(&app, &url, &other_peer).await.0,
        StatusCode::NOT_FOUND
    );
    assert_eq!(
        photo_bytes(&app, &url, &doctor).await.0,
        StatusCode::NOT_FOUND
    );
    let admin = token_for_real_role(&pool, "ADMIN").await;
    assert_eq!(
        photo_bytes(&app, &url, &admin).await.0,
        StatusCode::NOT_FOUND
    );

    // Any other state hides the patient's photo from the peer again.
    for state in ["DECLINED", "CANCELLED", "COMPLETED"] {
        let mut changed = pool.begin().await.unwrap();
        for sql in [
            "SET LOCAL session_replication_role = replica".to_string(),
            format!("UPDATE peer_requests SET status='{state}' WHERE id='{request}'"),
        ] {
            sqlx::query(&sql).execute(&mut *changed).await.unwrap();
        }
        changed.commit().await.unwrap();
        assert_eq!(
            photo_bytes(&app, &url, &peer).await.0,
            StatusCode::NOT_FOUND,
            "{state}"
        );
    }

    // Removing the peer photo turns the patient's view back into a 404.
    let removed = send(&app, "DELETE", own, Some(&peer), None, None).await;
    assert_eq!(removed.status(), StatusCode::OK);
    assert_eq!(
        photo_bytes(&app, &url, &patient).await.0,
        StatusCode::NOT_FOUND
    );
}

/// Admin dashboard peer tracking: an accepted peer session appears in the
/// telemetry with counts only, and its timeline shows who acted and when,
/// never the topic or message text.
#[sqlx::test(migrations = "./migrations")]
async fn admin_dashboard_tracks_peer_sessions_without_content(pool: PgPool) {
    let (app, _pool) = test_app(pool).await;
    let (peer, _peer_id, slots) =
        approved_peer_with_slots(&app, &_pool, PEER_EMAIL, "+254711220201", 1).await;
    let patient = make_token(uid(PATIENT_USER_ID), "PATIENT");
    let admin = make_token(uid(ADMIN_USER_ID), "ADMIN");
    let request = json_body(request_slot(&app, &patient, &slots[0]).await).await["data"]["id"]
        .as_str()
        .unwrap()
        .to_string();

    // Not tracked before the peer accepts: it is not a session yet.
    let body = json_body(get(&app, "/api/v1/admin/command/telemetry", Some(&admin)).await).await;
    assert!(
        body["data"]["peer_sessions"].as_array().unwrap().is_empty(),
        "{body}"
    );

    post(
        &app,
        &format!("/api/v1/peer/requests/{request}/accept"),
        Some(&peer),
        &serde_json::json!({}),
    )
    .await;
    let mine = json_body(get(&app, "/api/v1/peer-requests", Some(&patient)).await).await;
    let chat = mine["data"][0]["conversation_id"]
        .as_str()
        .unwrap()
        .to_string();
    let sent = send(
        &app,
        "POST",
        &format!("/api/v1/peer-chats/{chat}/messages"),
        Some(&patient),
        Some(&serde_json::json!({"content": "A private message the Admin must never see."})),
        Some("track-1"),
    )
    .await;
    assert_eq!(sent.status(), StatusCode::CREATED);

    let body = json_body(get(&app, "/api/v1/admin/command/telemetry", Some(&admin)).await).await;
    let rows = body["data"]["peer_sessions"].as_array().unwrap();
    let row = rows
        .iter()
        .find(|r| r["request_id"] == request.as_str())
        .expect("tracked");
    assert_eq!(row["messages"], 1);
    assert!(row["tracked_until"].is_string());
    let text = body.to_string();
    assert!(
        !text.contains("private message"),
        "no message text on the dashboard"
    );

    let timeline = get(
        &app,
        &format!("/api/v1/admin/peer-sessions/{request}/timeline"),
        Some(&admin),
    )
    .await;
    assert_eq!(timeline.status(), StatusCode::OK);
    let timeline = json_body(timeline).await;
    let events: Vec<String> = timeline["data"]["events"]
        .as_array()
        .unwrap()
        .iter()
        .map(|e| {
            format!(
                "{}:{}",
                e["actor"].as_str().unwrap(),
                e["event"].as_str().unwrap()
            )
        })
        .collect();
    for expected in ["PATIENT:REQUESTED", "PEER:ACCEPTED", "PATIENT:MESSAGE_SENT"] {
        assert!(
            events.iter().any(|e| e == expected),
            "{expected} in {events:?}"
        );
    }
    assert!(!timeline.to_string().contains("private message"));

    // Only Admins.
    assert_eq!(
        get(
            &app,
            &format!("/api/v1/admin/peer-sessions/{request}/timeline"),
            Some(&peer)
        )
        .await
        .status(),
        StatusCode::FORBIDDEN
    );
}

/// A doctor appointment in any status at `start`, for the programme indicators.
async fn programme_appointment(
    pool: &PgPool,
    patient: Uuid,
    start: DateTime<Utc>,
    status: &str,
) -> Uuid {
    let (_, appointment) =
        insert_confirmed_appointment_for(pool, uid(DOCTOR1_PROFILE_ID), patient, start).await;
    if status != "CONFIRMED" {
        sqlx::query("UPDATE appointments SET status = $2::appointment_status_enum WHERE id = $1")
            .bind(appointment)
            .bind(status)
            .execute(pool)
            .await
            .unwrap();
    }
    appointment
}

/// A peer session for `patient` at `start`, requested a day before it.
async fn programme_peer_session(
    pool: &PgPool,
    peer_id: Uuid,
    patient: Uuid,
    start: DateTime<Utc>,
    status: &str,
) -> Uuid {
    let slot: Uuid = sqlx::query_scalar(
        "INSERT INTO peer_slots (peer_id, start_time, end_time, status) VALUES ($1, $2, $3, 'BOOKED') RETURNING id",
    )
    .bind(peer_id)
    .bind(start)
    .bind(start + Duration::minutes(30))
    .fetch_one(pool)
    .await
    .unwrap();
    sqlx::query_scalar(
        "INSERT INTO peer_requests (patient_id, patient_user_id, peer_id, peer_user_id, slot_id, support_type, topic, \
         patient_display_name, status, created_at, decided_at, completed_at) \
         SELECT $1, pt.user_id, p.id, p.user_id, $3, 'CHAT', 'Programme indicator fixture', 'Client', $4, \
                $5 - interval '1 day', $5 - interval '1 day', CASE WHEN $4 = 'COMPLETED' THEN $5 END \
         FROM patient_profiles pt, peer_profiles p WHERE pt.id = $1 AND p.id = $2 RETURNING id",
    )
    .bind(patient)
    .bind(peer_id)
    .bind(slot)
    .bind(status)
    .bind(start)
    .fetch_one(pool)
    .await
    .unwrap()
}

/// Edge cases 2027-01-01, EC-15: these boxes have several lines, but Enter in
/// them was refused with "must contain 3-300 characters".
#[sqlx::test(migrations = "./migrations")]
async fn texts_of_several_lines_are_kept_as_written(pool: PgPool) {
    let (app, pool) = test_app(pool).await;
    let (peer, _, slots) =
        approved_peer_with_slots(&app, &pool, "peer.lines@example.test", "+254711239002", 1).await;
    let patient = make_token(uid(PATIENT_USER_ID), "PATIENT");
    let topic = "I forget my tablets on weekends.\nCan we talk about it?";
    let ask = |topic: &str| {
        serde_json::json!({
            "slot_id": slots[0].clone(), "support_type": "CHAT", "topic": topic
        })
    };
    for too_short in [" \n \n ", "a\n", "\u{0}\u{202E}ab"] {
        let refused = post(
            &app,
            "/api/v1/peer-requests",
            Some(&patient),
            &ask(too_short),
        )
        .await;
        assert_eq!(refused.status(), StatusCode::UNPROCESSABLE_ENTITY);
    }
    let made = post(
        &app,
        "/api/v1/peer-requests",
        Some(&patient),
        &ask(&format!(" {topic}\u{202E}\n")),
    )
    .await;
    assert_eq!(made.status(), StatusCode::CREATED);
    let request = json_body(made).await["data"]["id"]
        .as_str()
        .unwrap()
        .to_string();
    let inbox = json_body(get(&app, "/api/v1/peer/requests", Some(&peer)).await).await;
    assert_eq!(inbox["data"][0]["topic"], topic);

    let declined = post(
        &app,
        &format!("/api/v1/peer/requests/{request}/decline"),
        Some(&peer),
        &serde_json::json!({"note": "I am away that day.\nPlease choose another time."}),
    )
    .await;
    assert_eq!(declined.status(), StatusCode::OK);
}

/// Edge cases 2027-01-01, EC-13: with 300 finished sessions, one accepted
/// today was missing from the peer's own list.
#[sqlx::test(migrations = "./migrations")]
async fn a_busy_peer_still_sees_the_latest_session(pool: PgPool) {
    let (app, pool) = test_app(pool).await;
    let (peer, peer_id, _) =
        approved_peer_with_slots(&app, &pool, "peer.busy@example.test", "+254711239001", 0).await;
    let peer_id = uid(&peer_id);
    sqlx::query(
        "WITH s AS (INSERT INTO peer_slots (peer_id, start_time, end_time, status) \
           SELECT $1, t, t + interval '10 minutes', 'BOOKED' \
             FROM generate_series(1, 300) n, LATERAL (SELECT now() - n * interval '1 day' AS t) d \
           RETURNING id, start_time) \
         INSERT INTO peer_requests (patient_id, patient_user_id, peer_id, peer_user_id, slot_id, \
                support_type, topic, patient_display_name, status, decided_at, completed_at) \
         SELECT $2, $3, p.id, p.user_id, s.id, 'CHAT', 'A topic', 'A.', 'COMPLETED', now(), now() \
           FROM s, peer_profiles p WHERE p.id = $1",
    )
    .bind(peer_id)
    .bind(uid(PATIENT_PROFILE_ID))
    .bind(uid(PATIENT_USER_ID))
    .execute(&pool)
    .await
    .unwrap();
    let soon = Utc::now() + Duration::hours(3);
    let accepted =
        programme_peer_session(&pool, peer_id, uid(PATIENT_PROFILE_ID), soon, "ACCEPTED").await;
    let inbox = json_body(get(&app, "/api/v1/peer/requests", Some(&peer)).await).await;
    let rows = inbox["data"].as_array().unwrap();
    assert_eq!(rows.len(), 300);
    assert_eq!(
        rows[299]["id"],
        accepted.to_string(),
        "by time, the latest last"
    );
    let times: Vec<&str> = rows
        .iter()
        .map(|r| r["start_time"].as_str().unwrap())
        .collect();
    assert!(times.windows(2).all(|t| t[0] <= t[1]));
}

async fn missed_at(pool: &PgPool, table: &str, id: Uuid) -> Option<DateTime<Utc>> {
    sqlx::query_scalar(&format!("SELECT missed_at FROM {table} WHERE id = $1"))
        .bind(id)
        .fetch_one(pool)
        .await
        .unwrap()
}

/// GHI Programme Dashboard (product owner, 2026-12-04): missed sessions are
/// recorded by the scheduler, referrals are made explicitly by the Peer
/// Navigator, and the Admin indicators are counts only.
#[sqlx::test(migrations = "./migrations")]
async fn programme_kpis_record_missed_sessions_and_explicit_referrals(pool: PgPool) {
    use hellodoctor_backend::services::notification_scheduler::run_missed_session_pass;
    let (app, pool, state) = test_app_and_state(pool).await;
    let (peer, peer_id, _) =
        approved_peer_with_slots(&app, &pool, PEER_EMAIL, "+254711220041", 0).await;
    let (other_peer, _, _) =
        approved_peer_with_slots(&app, &pool, "other.peer@example.test", "+254711220042", 0).await;
    let peer_id: Uuid = peer_id.parse().unwrap();
    let now = Utc::now();
    let day = Duration::days(1);
    let a = uid(PATIENT_PROFILE_ID);
    let (b, c, d, e, f, g, h, x) = (
        fresh_patient_profile_id(&pool).await,
        fresh_patient_profile_id(&pool).await,
        fresh_patient_profile_id(&pool).await,
        fresh_patient_profile_id(&pool).await,
        fresh_patient_profile_id(&pool).await,
        fresh_patient_profile_id(&pool).await,
        fresh_patient_profile_id(&pool).await,
        fresh_patient_profile_id(&pool).await,
    );

    // Doctor consultations. Previous 30 days: A and B attended. This period:
    // A came back; C and X never joined; E cancelled. D is next week.
    programme_appointment(&pool, a, now - day * 40, "COMPLETED").await;
    programme_appointment(&pool, b, now - day * 50, "COMPLETED").await;
    programme_appointment(&pool, a, now - day * 10, "COMPLETED").await;
    let missed_c = programme_appointment(&pool, c, now - day * 5, "CONFIRMED").await;
    let late_x = programme_appointment(&pool, x, now - day * 6, "CONFIRMED").await;
    let future_d = programme_appointment(&pool, d, now + day * 2, "CONFIRMED").await;
    let cancelled_e = programme_appointment(&pool, e, now - day * 3, "CANCELLED").await;

    // Peer sessions. Previous period: A. This period: A again, F held, G
    // accepted but nothing happened. H's request is pending for next week.
    programme_peer_session(&pool, peer_id, a, now - day * 40, "COMPLETED").await;
    let a_session = programme_peer_session(&pool, peer_id, a, now - day * 10, "COMPLETED").await;
    programme_peer_session(&pool, peer_id, f, now - day * 20, "COMPLETED").await;
    let missed_g = programme_peer_session(&pool, peer_id, g, now - day * 2, "ACCEPTED").await;
    let pending_h = programme_peer_session(&pool, peer_id, h, now + day, "PENDING").await;

    // The scheduler records what was missed, once.
    assert_eq!(run_missed_session_pass(&state).await.unwrap(), (2, 1));
    assert_eq!(
        run_missed_session_pass(&state).await.unwrap(),
        (0, 0),
        "idempotent"
    );
    assert!(missed_at(&pool, "appointments", missed_c).await.is_some());
    assert!(missed_at(&pool, "peer_requests", missed_g).await.is_some());
    for untouched in [future_d, cancelled_e] {
        assert!(missed_at(&pool, "appointments", untouched).await.is_none());
    }
    assert!(missed_at(&pool, "peer_requests", pending_h).await.is_none());
    let status_after: String =
        sqlx::query_scalar("SELECT status::text FROM appointments WHERE id = $1")
            .bind(missed_c)
            .fetch_one(&pool)
            .await
            .unwrap();
    assert_eq!(
        status_after, "CONFIRMED",
        "the marker never changes the appointment status"
    );
    // X was held after all (e.g. recovered by an Admin): the marker clears.
    sqlx::query("UPDATE appointments SET status = 'COMPLETED' WHERE id = $1")
        .bind(late_x)
        .execute(&pool)
        .await
        .unwrap();
    assert!(missed_at(&pool, "appointments", late_x).await.is_none());

    // The doctor's history and the peer's inbox say it was missed.
    let doctor = make_token(uid(DOCTOR1_USER_ID), "DOCTOR");
    let history = json_body(
        get(
            &app,
            "/api/v1/doctor/appointments?view=history&limit=100",
            Some(&doctor),
        )
        .await,
    )
    .await;
    let row = history["data"]
        .as_array()
        .unwrap()
        .iter()
        .find(|r| r["id"] == missed_c.to_string().as_str())
        .expect("missed appointment in history")
        .clone();
    assert!(row["missed_at"].is_string());

    // Doctor referral from the chat (product owner boards): only the chat's
    // own peer, a verified doctor, a real reason, once per doctor per
    // session; the patient sees the card and is notified once.
    let chat_a: Uuid = sqlx::query_scalar(
        "INSERT INTO peer_conversations (request_id, patient_user_id, peer_user_id) \
         SELECT id, patient_user_id, peer_user_id FROM peer_requests WHERE id = $1 RETURNING id",
    )
    .bind(a_session)
    .fetch_one(&pool)
    .await
    .unwrap();
    let doctors =
        json_body(get(&app, "/api/v1/peer/referral-doctors?search=a", Some(&peer)).await).await;
    assert!(doctors["data"]
        .as_array()
        .unwrap()
        .iter()
        .any(|d| d["id"] == DOCTOR1_PROFILE_ID));
    let patient_token = make_token(uid(PATIENT_USER_ID), "PATIENT");
    assert_eq!(
        get(&app, "/api/v1/peer/referral-doctors", Some(&patient_token))
            .await
            .status(),
        StatusCode::FORBIDDEN,
        "the referral list is for Peer Navigators"
    );
    let reason = "Persistent symptoms, needs medical assessment and management.";
    let refer = |token: &str, chat: Uuid, reason: &str| {
        let app = app.clone();
        let token = token.to_owned();
        let body = serde_json::json!({"doctor_id": DOCTOR1_PROFILE_ID, "reason": reason});
        async move {
            post(
                &app,
                &format!("/api/v1/peer-chats/{chat}/referrals"),
                Some(&token),
                &body,
            )
            .await
        }
    };
    assert_eq!(
        refer(&peer, chat_a, "too short").await.status(),
        StatusCode::UNPROCESSABLE_ENTITY,
        "a reason is required"
    );
    assert_eq!(
        refer(&other_peer, chat_a, reason).await.status(),
        StatusCode::NOT_FOUND
    );
    let sent = refer(&peer, chat_a, reason).await;
    assert_eq!(sent.status(), StatusCode::CREATED);
    let sent = json_body(sent).await;
    assert_eq!(sent["data"]["referral"]["doctor_id"], DOCTOR1_PROFILE_ID);
    assert_eq!(sent["data"]["referral"]["reason"], reason);
    assert_eq!(sent["data"]["referral"]["recommended_within_days"], 7);
    assert_eq!(
        refer(&peer, chat_a, reason).await.status(),
        StatusCode::CONFLICT,
        "not twice to the same doctor in one session"
    );
    // The patient's chat shows the same card, from their peer navigator.
    let thread = json_body(
        get(
            &app,
            &format!("/api/v1/peer-chats/{chat_a}/messages"),
            Some(&patient_token),
        )
        .await,
    )
    .await;
    let card = thread["data"]
        .as_array()
        .unwrap()
        .iter()
        .find_map(|m| m["referral"].as_object().cloned())
        .expect("referral card in the patient's chat");
    assert_eq!(card["reason"], reason);
    assert_eq!(card["peer_name"], "Neema Kamau");
    let notified: i64 = sqlx::query_scalar(
        "SELECT count(*) FROM notifications n JOIN patient_profiles p ON p.user_id = n.user_id \
         WHERE p.id = $1 AND n.type = 'PEER_REFERRAL' AND n.related_entity_type = 'PEER_CHAT'",
    )
    .bind(a)
    .fetch_one(&pool)
    .await
    .unwrap();
    assert_eq!(notified, 1, "one referral notice, opening the chat");
    let new_message_notices: i64 = sqlx::query_scalar(
        "SELECT count(*) FROM notifications n JOIN patient_profiles p ON p.user_id = n.user_id \
         WHERE p.id = $1 AND n.type = 'NEW_CHAT_MESSAGE'",
    )
    .bind(a)
    .fetch_one(&pool)
    .await
    .unwrap();
    assert_eq!(
        new_message_notices, 0,
        "not also a generic new-message notice"
    );
    let inbox = json_body(get(&app, "/api/v1/peer/requests", Some(&peer)).await).await;
    let find = |id: Uuid| {
        inbox["data"]
            .as_array()
            .unwrap()
            .iter()
            .find(|r| r["id"] == id.to_string().as_str())
            .unwrap()
            .clone()
    };
    assert!(find(missed_g)["missed_at"].is_string());
    assert!(find(a_session)["referred_at"].is_string());
    assert!(find(pending_h)["referred_at"].is_null());

    let admin = token_for_real_role(&pool, "ADMIN").await;
    let referral_counts = |admin: String| {
        let app = app.clone();
        async move {
            let body =
                json_body(get(&app, "/api/v1/admin/programme-kpis?days=30", Some(&admin)).await)
                    .await;
            let peer = body["data"]["peer"].clone();
            (
                peer["referrals"].as_i64().unwrap(),
                peer["referrals_booked"].as_i64().unwrap(),
                peer["referrals_held"].as_i64().unwrap(),
                peer["referrals_by_peer"].clone(),
            )
        }
    };
    // Not booked yet: a referral, but no success.
    let (made, booked, held, _) = referral_counts(admin.clone()).await;
    assert_eq!((made, booked, held), (1, 0, 0));
    // A books the referred doctor: booked, still not held.
    let follow_up = programme_appointment(&pool, a, now + day * 3, "CONFIRMED").await;
    let (_, booked, held, _) = referral_counts(admin.clone()).await;
    assert_eq!((booked, held), (1, 0));
    // The consultation took place: the referral succeeded.
    sqlx::query("UPDATE appointments SET status = 'COMPLETED' WHERE id = $1")
        .bind(follow_up)
        .execute(&pool)
        .await
        .unwrap();
    let (_, booked, held, by_peer) = referral_counts(admin.clone()).await;
    assert_eq!((booked, held), (1, 1));
    let row = &by_peer.as_array().unwrap()[0];
    assert_eq!(row["peer_name"], "Neema Kamau");
    assert_eq!(row["referrals"], 1);
    assert_eq!(row["held"], 1);
    assert_eq!(row["held_percent"], 100);

    let response = get(&app, "/api/v1/admin/programme-kpis?days=30", Some(&admin)).await;
    assert_eq!(response.status(), StatusCode::OK);
    let body = json_body(response).await;
    let k = &body["data"];
    assert_eq!(k["period"]["days"], 30);

    let peer_kpis = &k["peer"];
    assert_eq!(
        peer_kpis["contacts"], 4,
        "requests made in the period (H's included, A's older one not)"
    );
    assert_eq!(peer_kpis["sessions_held"], 2);
    assert_eq!(peer_kpis["missed"], 1);
    assert_eq!(peer_kpis["attendance_percent"], 67);
    assert_eq!(peer_kpis["patients_reached"], 2);
    assert_eq!(peer_kpis["referrals"], 1);
    assert_eq!(peer_kpis["referrals_booked"], 1);
    assert_eq!(peer_kpis["referrals_held"], 1);
    assert_eq!(peer_kpis["referrals_held_percent"], 100);
    assert_eq!(peer_kpis["retention_cohort"], 1);
    assert_eq!(peer_kpis["retention_returned"], 1);
    assert_eq!(peer_kpis["retention_percent"], 100);

    let doctor_kpis = &k["doctor"];
    assert_eq!(
        doctor_kpis["booked"], 4,
        "A, C, X and E; D and A's follow-up are in the future"
    );
    assert_eq!(doctor_kpis["attended"], 2);
    assert_eq!(doctor_kpis["missed"], 1);
    assert_eq!(doctor_kpis["cancelled"], 1);
    assert_eq!(doctor_kpis["attendance_percent"], 67);
    assert_eq!(doctor_kpis["patients_reached"], 2);
    assert_eq!(doctor_kpis["doctors_active"], 1);
    assert_eq!(doctor_kpis["retention_cohort"], 2);
    assert_eq!(doctor_kpis["retention_returned"], 1);
    assert_eq!(doctor_kpis["retention_percent"], 50);

    // Anonymised: no patient identifier, name, topic or referral reason.
    // Peer Navigators are staff: the per-peer referral table names them.
    let raw = body.to_string();
    for id in [
        a, b, c, d, e, f, g, h, x, missed_c, missed_g, a_session, chat_a,
    ] {
        assert!(!raw.contains(&id.to_string()), "identifier {id} leaked");
    }
    for text in [
        "Client",
        "Programme indicator fixture",
        "Reminder Scheduler Test Patient",
        reason,
    ] {
        assert!(!raw.contains(text), "{text} leaked");
    }

    // A 7-day window: G missed, nothing held; C missed and X attended; A
    // (seen 10 days ago by both) is last week's cohort and has not come back.
    let week =
        json_body(get(&app, "/api/v1/admin/programme-kpis?days=7", Some(&admin)).await).await;
    assert_eq!(week["data"]["peer"]["missed"], 1);
    assert_eq!(week["data"]["peer"]["attendance_percent"], 0);
    assert_eq!(week["data"]["peer"]["retention_cohort"], 1);
    assert_eq!(week["data"]["peer"]["retention_percent"], 0);
    assert_eq!(week["data"]["doctor"]["booked"], 3);
    assert_eq!(week["data"]["doctor"]["attendance_percent"], 50);
    assert_eq!(week["data"]["doctor"]["retention_cohort"], 1);
    assert_eq!(week["data"]["doctor"]["retention_percent"], 0);

    // History (product owner, 2026-12-04): all time from the first record,
    // any date range, and one row per month to the current one.
    let all = json_body(
        get(
            &app,
            "/api/v1/admin/programme-kpis?period=all",
            Some(&admin),
        )
        .await,
    )
    .await;
    assert_eq!(all["data"]["period"]["kind"], "all");
    assert!(all["data"]["period"]["first_activity"].is_string());
    assert_eq!(
        all["data"]["doctor"]["booked"], 6,
        "every past booking: A twice, B, C, X and E"
    );
    let kenya_today = (Utc::now() + Duration::hours(3)).date_naive();
    let range = json_body(
        get(
            &app,
            &format!(
                "/api/v1/admin/programme-kpis?from={}&to={}",
                kenya_today - Duration::days(12),
                kenya_today
            ),
            Some(&admin),
        )
        .await,
    )
    .await;
    assert_eq!(range["data"]["period"]["kind"], "range");
    assert_eq!(range["data"]["doctor"]["booked"], 4, "A, C, X and E");
    let history =
        json_body(get(&app, "/api/v1/admin/programme-kpis/history", Some(&admin)).await).await;
    let months = history["data"]["months"].as_array().unwrap();
    assert!(months.len() >= 2, "the data spans about 50 days");
    assert_eq!(
        months[0]["in_progress"], true,
        "newest month first, still running"
    );
    let booked_by_month: i64 = months
        .iter()
        .map(|m| m["doctor"]["booked"].as_i64().unwrap())
        .sum();
    assert_eq!(booked_by_month, 6, "months add up to all time");
    assert!(!history.to_string().contains(&a.to_string()), "counts only");
    for bad in [
        "period=ever",
        "days=7&period=all",
        "from=2026-12-05&to=2026-12-01",
        "from=2026-12-01",
    ] {
        let refused = get(
            &app,
            &format!("/api/v1/admin/programme-kpis?{bad}"),
            Some(&admin),
        )
        .await;
        assert!(
            refused.status().is_client_error(),
            "{bad}: {}",
            refused.status()
        );
    }
    for token in [&peer, &doctor] {
        assert_eq!(
            get(&app, "/api/v1/admin/programme-kpis/history", Some(token))
                .await
                .status(),
            StatusCode::FORBIDDEN
        );
    }

    // Out-of-range periods are refused; only Admins may read the indicators.
    for days in ["0", "366", "x"] {
        let refused = get(
            &app,
            &format!("/api/v1/admin/programme-kpis?days={days}"),
            Some(&admin),
        )
        .await;
        assert!(
            refused.status().is_client_error(),
            "days={days}: {}",
            refused.status()
        );
    }
    let patient = token_for_real_role(&pool, "PATIENT").await;
    for token in [&peer, &patient, &doctor] {
        assert_eq!(
            get(&app, "/api/v1/admin/programme-kpis", Some(token))
                .await
                .status(),
            StatusCode::FORBIDDEN
        );
    }
    // The database refuses both functions outside their context too.
    let mut tx = pool.begin().await.unwrap();
    sqlx::query("SELECT set_config('app.current_role', 'PATIENT', true)")
        .execute(&mut *tx)
        .await
        .unwrap();
    let denied =
        sqlx::query("SELECT * FROM fn_admin_programme_kpis(now() - interval '30 days', now())")
            .execute(&mut *tx)
            .await;
    assert!(denied.unwrap_err().to_string().contains("Admins only"));
    drop(tx);
    let mut tx = pool.begin().await.unwrap();
    sqlx::query("SELECT set_config('app.current_role', 'PEER', true)")
        .execute(&mut *tx)
        .await
        .unwrap();
    let denied = sqlx::query("SELECT * FROM fn_mark_missed_sessions(interval '1 hour')")
        .execute(&mut *tx)
        .await;
    assert!(denied
        .unwrap_err()
        .to_string()
        .contains("Only the scheduler"));
}

// Bug audit backend 7 (2026-12-23): a suspended Peer Navigator could still
// message, send photos, refer, complete a session and join its call.
#[sqlx::test(migrations = "./migrations")]
async fn a_suspended_peer_can_no_longer_act_or_read(pool: PgPool) {
    let (app, pool) = test_app(pool).await;
    let (peer, peer_id, slots) =
        approved_peer_with_slots(&app, &pool, PEER_EMAIL, "+254711220051", 1).await;
    let patient = make_token(uid(PATIENT_USER_ID), "PATIENT");
    let admin = make_token(uid(ADMIN_USER_ID), "ADMIN");
    let request = json_body(request_slot(&app, &patient, &slots[0]).await).await["data"]["id"]
        .as_str()
        .unwrap()
        .to_string();
    post(
        &app,
        &format!("/api/v1/peer/requests/{request}/accept"),
        Some(&peer),
        &serde_json::json!({}),
    )
    .await;
    let mine = json_body(get(&app, "/api/v1/peer-requests", Some(&patient)).await).await;
    let chat = mine["data"][0]["conversation_id"]
        .as_str()
        .unwrap()
        .to_string();
    let messages = format!("/api/v1/peer-chats/{chat}/messages");
    let msg = serde_json::json!({"content": "Hello, I am here to help."});
    let before = send(
        &app,
        "POST",
        &messages,
        Some(&peer),
        Some(&msg),
        Some("s-1"),
    )
    .await;
    assert_eq!(before.status(), StatusCode::CREATED);
    let picture = json_body(
        post(
            &app,
            &format!("/api/v1/peer-chats/{chat}/attachments"),
            Some(&patient),
            &serde_json::json!({"mime_type": "image/png", "base64_content": tiny_png_base64()}),
        )
        .await,
    )
    .await["data"]["id"]
        .as_str()
        .unwrap()
        .to_string();
    let pages = [
        "/api/v1/peer/requests".to_string(),
        "/api/v1/peer-chats".to_string(),
        messages.clone(),
        format!("/api/v1/peer-chats/{chat}/messages/{picture}/attachment"),
        format!("/api/v1/peer-requests/{request}/call"),
    ];
    for uri in &pages {
        let status = get(&app, uri, Some(&peer)).await.status();
        assert_eq!(status, StatusCode::OK, "{uri}");
    }

    let suspended = post(
        &app,
        &format!("/api/v1/admin/peers/{peer_id}/suspend"),
        Some(&admin),
        &serde_json::json!({"note": "Paused pending refresher training."}),
    )
    .await;
    assert_eq!(suspended.status(), StatusCode::OK);
    let photo_of_patient = format!("/api/v1/peer-requests/{request}/counterpart-photo");
    for uri in pages.iter().chain([&photo_of_patient]) {
        let status = get(&app, uri, Some(&peer)).await.status();
        assert_eq!(status, StatusCode::FORBIDDEN, "{uri}");
    }
    // Their own profile says why, and the patient keeps their side.
    let own = get(&app, "/api/v1/peer/profile", Some(&peer)).await;
    assert_eq!(own.status(), StatusCode::OK);
    assert_eq!(
        get(&app, &messages, Some(&patient)).await.status(),
        StatusCode::OK
    );

    let photo = serde_json::json!({"mime_type": "image/png", "base64_content": tiny_png_base64()});
    let referral = serde_json::json!({
        "doctor_id": DOCTOR1_PROFILE_ID,
        "reason": "Persistent symptoms, needs medical assessment."
    });
    let attempts = [
        (format!("/api/v1/peer-chats/{chat}/attachments"), photo),
        (format!("/api/v1/peer-chats/{chat}/referrals"), referral),
        (
            format!("/api/v1/peer-chats/{chat}/read"),
            serde_json::json!({}),
        ),
        (
            format!("/api/v1/peer/requests/{request}/complete"),
            serde_json::json!({}),
        ),
        (
            format!("/api/v1/peer-requests/{request}/rtc-token"),
            serde_json::json!({}),
        ),
    ];
    let message = send(
        &app,
        "POST",
        &messages,
        Some(&peer),
        Some(&msg),
        Some("s-2"),
    )
    .await;
    assert_eq!(message.status(), StatusCode::FORBIDDEN, "message");
    for (uri, body) in attempts {
        let status = post(&app, &uri, Some(&peer), &body).await.status();
        assert_eq!(status, StatusCode::FORBIDDEN, "{uri}");
    }
    let stored: i64 =
        sqlx::query_scalar("SELECT COUNT(*) FROM peer_messages WHERE conversation_id = $1::uuid")
            .bind(&chat)
            .fetch_one(&pool)
            .await
            .unwrap();
    assert_eq!(stored, 2, "nothing was stored after the suspension");

    let back = post(
        &app,
        &format!("/api/v1/admin/peers/{peer_id}/reinstate"),
        Some(&admin),
        &serde_json::json!({}),
    )
    .await;
    assert_eq!(back.status(), StatusCode::OK);
    for uri in &pages {
        let status = get(&app, uri, Some(&peer)).await.status();
        assert_eq!(status, StatusCode::OK, "{uri} after the account is back");
    }
}

// Bug audit backend 9 (2026-12-23): Peer Navigators use the Care app, which
// reports as DOCTOR_FLUTTER; their crash reports were refused and filed as
// security incidents.
#[sqlx::test(migrations = "./migrations")]
async fn a_peer_care_app_crash_report_is_accepted(pool: PgPool) {
    let (app, pool) = test_app(pool).await;
    let (peer, _peer_id, _) =
        approved_peer_with_slots(&app, &pool, PEER_EMAIL, "+254711220061", 0).await;
    let payload = client_incident_fixture("DOCTOR_FLUTTER");
    let response = post(&app, "/api/v1/client-errors", Some(&peer), &payload).await;
    assert_eq!(response.status(), StatusCode::ACCEPTED);
}

// Bug audit backend 10 (2026-12-23): peer chat photo uploads had no
// per-account in-flight limit.
#[sqlx::test(migrations = "./migrations")]
async fn peer_chat_photo_uploads_respect_the_in_flight_limit(pool: PgPool) {
    let (app, pool, state) = test_app_and_state(pool).await;
    let (peer, _peer_id, slots) =
        approved_peer_with_slots(&app, &pool, PEER_EMAIL, "+254711220071", 1).await;
    let patient = make_token(uid(PATIENT_USER_ID), "PATIENT");
    let request = json_body(request_slot(&app, &patient, &slots[0]).await).await["data"]["id"]
        .as_str()
        .unwrap()
        .to_string();
    post(
        &app,
        &format!("/api/v1/peer/requests/{request}/accept"),
        Some(&peer),
        &serde_json::json!({}),
    )
    .await;
    let mine = json_body(get(&app, "/api/v1/peer-requests", Some(&patient)).await).await;
    let chat = mine["data"][0]["conversation_id"]
        .as_str()
        .unwrap()
        .to_string();
    // Two uploads already in flight for this account.
    let in_flight = format!("ratelimit:upload:inflight:{}", uid(PATIENT_USER_ID));
    let mut redis = state.redis.get().await.unwrap();
    let _: () = deadpool_redis::redis::cmd("SET")
        .arg(&in_flight)
        .arg(2)
        .arg("EX")
        .arg(60)
        .query_async(&mut redis)
        .await
        .unwrap();
    drop(redis);
    let photo = serde_json::json!({
        "mime_type": "image/png",
        "base64_content": tiny_png_base64()
    });
    let response = post(
        &app,
        &format!("/api/v1/peer-chats/{chat}/attachments"),
        Some(&patient),
        &photo,
    )
    .await;
    assert_eq!(response.status(), StatusCode::TOO_MANY_REQUESTS);
}

// Bug audit backend 11 (2026-12-23): two overlapping slots created at once
// passed the overlap check together, and the database refusal of the second
// was answered 500.
#[sqlx::test(migrations = "./migrations")]
async fn overlapping_slots_created_at_once_get_a_conflict(pool: PgPool) {
    let (app, pool) = test_app(pool).await;
    let (peer, _peer_id, _) =
        approved_peer_with_slots(&app, &pool, PEER_EMAIL, "+254711220081", 0).await;
    let slot = serde_json::json!({"start_time": in_minutes(180)});
    let (one, two) = tokio::join!(
        post(&app, "/api/v1/peer/slots", Some(&peer), &slot),
        post(&app, "/api/v1/peer/slots", Some(&peer), &slot)
    );
    let mut statuses = [one.status().as_u16(), two.status().as_u16()];
    statuses.sort();
    assert_eq!(statuses, [201, 409]);
}

// Bug audit backend 13 (2026-12-23): a photo sent with an invalid
// Idempotency-Key was stored before the key was checked, and the refusal
// left it behind in storage.
#[sqlx::test(migrations = "./migrations")]
async fn a_peer_photo_with_an_invalid_key_leaves_nothing_stored(pool: PgPool) {
    use futures_util::StreamExt;
    let (app, pool) = test_app(pool).await;
    let (peer, _peer_id, slots) =
        approved_peer_with_slots(&app, &pool, PEER_EMAIL, "+254711220091", 1).await;
    let patient = make_token(uid(PATIENT_USER_ID), "PATIENT");
    let request = json_body(request_slot(&app, &patient, &slots[0]).await).await["data"]["id"]
        .as_str()
        .unwrap()
        .to_string();
    post(
        &app,
        &format!("/api/v1/peer/requests/{request}/accept"),
        Some(&peer),
        &serde_json::json!({}),
    )
    .await;
    let mine = json_body(get(&app, "/api/v1/peer-requests", Some(&patient)).await).await;
    let chat = mine["data"][0]["conversation_id"]
        .as_str()
        .unwrap()
        .to_string();
    let photo = serde_json::json!({
        "mime_type": "image/png",
        "base64_content": tiny_png_base64()
    });
    let response = send(
        &app,
        "POST",
        &format!("/api/v1/peer-chats/{chat}/attachments"),
        Some(&patient),
        Some(&photo),
        Some(""),
    )
    .await;
    assert_eq!(response.status(), StatusCode::UNPROCESSABLE_ENTITY);
    let prefix = object_store::path::Path::from(format!("peer-chat/{chat}"));
    let stored = test_object_storage().list(Some(&prefix)).count().await;
    assert_eq!(stored, 0, "no photo is left in storage");
}

// Bug audit backend services S-3 (2026-12-23): one person joining a support
// call early and leaving started the empty-room grace period, and the sweep
// then ended the call before the other person had joined.
#[sqlx::test(migrations = "./migrations")]
async fn a_lone_early_peer_call_join_does_not_end_the_call(pool: PgPool) {
    use hellodoctor_backend::services::agora_token_service::derive_uid;
    use hellodoctor_backend::services::peer_call_service::PeerCallService;
    let (app, pool, state) = test_app_and_state(pool).await;
    let (peer, _peer_id, slots) =
        approved_peer_with_slots(&app, &pool, PEER_EMAIL, "+254711220101", 1).await;
    let patient = make_token(uid(PATIENT_USER_ID), "PATIENT");
    let request = json_body(
        post(
            &app,
            "/api/v1/peer-requests",
            Some(&patient),
            &serde_json::json!({"slot_id": slots[0], "support_type": "CALL", "topic": "Talking things through"}),
        )
        .await,
    )
    .await["data"]["id"]
        .as_str()
        .unwrap()
        .to_string();
    post(
        &app,
        &format!("/api/v1/peer/requests/{request}/accept"),
        Some(&peer),
        &serde_json::json!({}),
    )
    .await;
    let call_token = json_body(
        post(
            &app,
            &format!("/api/v1/peer-requests/{request}/rtc-token"),
            Some(&patient),
            &serde_json::json!({}),
        )
        .await,
    )
    .await;
    let channel = call_token["data"]["channel_name"]
        .as_str()
        .unwrap()
        .to_string();
    let patient_uid = derive_uid(&channel, uid(PATIENT_USER_ID).into());
    assert!(peer_presence(&state, &channel, patient_uid, "lone-1", true, 1).await);
    assert!(peer_presence(&state, &channel, patient_uid, "lone-2", false, 2).await);
    let (status, recovery): (String, String) = sqlx::query_as(
        "SELECT status, recovery_state FROM peer_call_sessions WHERE channel_name=$1",
    )
    .bind(&channel)
    .fetch_one(&pool)
    .await
    .unwrap();
    assert_eq!(status, "ACTIVE");
    assert_eq!(recovery, "NONE");
    assert_eq!(
        PeerCallService::expire_empty_rooms(&state).await.unwrap(),
        0
    );
}

/// A request nobody answered expires at its start time (product owner,
/// 2026-12-28): the patient is told once, it no longer counts as waiting, and
/// it can't be answered or cancelled any more.
#[sqlx::test(migrations = "./migrations")]
async fn an_unanswered_request_expires_at_its_start_time(pool: PgPool) {
    use hellodoctor_backend::services::notification_scheduler::run_unanswered_peer_request_pass;
    let (app, pool, state) = test_app_and_state(pool).await;
    let (peer, peer_id, slots) =
        approved_peer_with_slots(&app, &pool, PEER_EMAIL, "+254711220051", 1).await;
    let peer_id: Uuid = peer_id.parse().unwrap();
    let patient = make_token(uid(PATIENT_USER_ID), "PATIENT");
    let me = uid(PATIENT_PROFILE_ID);
    let now = Utc::now();
    let hour = Duration::hours(1);
    let late = programme_peer_session(&pool, peer_id, me, now - hour, "PENDING").await;
    let old = programme_peer_session(&pool, peer_id, me, now - hour * 50, "PENDING").await;
    let older = programme_peer_session(&pool, peer_id, me, now - hour * 60, "PENDING").await;
    let answered = programme_peer_session(&pool, peer_id, me, now - hour * 3, "ACCEPTED").await;
    let waiting = programme_peer_session(&pool, peer_id, me, now + hour * 3, "PENDING").await;

    let mine = json_body(get(&app, "/api/v1/peer-requests", Some(&patient)).await).await;
    let status = |id: Uuid| {
        let id = id.to_string();
        let mine = mine["data"].as_array().unwrap();
        mine.iter().find(|r| r["id"] == *id).unwrap()["status"].clone()
    };
    for expired in [late, old, older] {
        assert_eq!(status(expired), "EXPIRED");
    }
    assert_eq!(status(answered), "ACCEPTED");
    assert_eq!(status(waiting), "PENDING");

    // The peer sees it apart from the requests still waiting.
    for (filter, count) in [("PENDING", 1), ("EXPIRED", 3)] {
        let uri = format!("/api/v1/peer/requests?status={filter}");
        let inbox = json_body(get(&app, &uri, Some(&peer)).await).await;
        assert_eq!(inbox["data"].as_array().unwrap().len(), count, "{filter}");
    }
    let nothing = serde_json::json!({});
    for (uri, token) in [
        (format!("/api/v1/peer/requests/{late}/accept"), &peer),
        (format!("/api/v1/peer/requests/{late}/decline"), &peer),
        (format!("/api/v1/peer-requests/{late}/cancel"), &patient),
    ] {
        let refused = post(&app, &uri, Some(token), &nothing).await;
        assert_eq!(refused.status(), StatusCode::CONFLICT, "{uri}");
    }

    // Three expired requests don't use up the limit of three waiting ones.
    let asked = post(
        &app,
        "/api/v1/peer-requests",
        Some(&patient),
        &serde_json::json!({"slot_id": slots[0], "support_type": "CHAT", "topic": "Asking again"}),
    )
    .await;
    assert_eq!(asked.status(), StatusCode::CREATED);

    // Told once, about the recent one only.
    let told = run_unanswered_peer_request_pass(&state, now).await.unwrap();
    assert_eq!(told, 1);
    let told = run_unanswered_peer_request_pass(&state, now).await.unwrap();
    assert_eq!(told, 0, "told twice");
    let about: Vec<(Uuid, String)> = sqlx::query_as(
        "SELECT related_entity_id, title FROM notifications \
          WHERE user_id = $1 AND dedup_key LIKE 'peer_request_expired:%'",
    )
    .bind(uid(PATIENT_USER_ID))
    .fetch_all(&pool)
    .await
    .unwrap();
    assert_eq!(about, [(late, "No reply in time".to_string())]);
}
