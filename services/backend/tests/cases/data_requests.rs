// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

//! "Delete my account" and the other data requests: saved once, seen by every
//! Admin until answered, and the answer reaches the patient.
use super::*;
use serde_json::json;

const MINE: &str = "/api/v1/patients/me/data-requests";
const REVIEW: &str = "/api/v1/admin/patient-data-requests";
const FEED: &str = "/api/v1/admin/notifications";

async fn read(app: &axum::Router, uri: &str, token: &str) -> Value {
    let res = get(app, uri, Some(token)).await;
    assert_eq!(res.status(), StatusCode::OK, "{uri}");
    json_body(res).await["data"].clone()
}

async fn answer(app: &axum::Router, id: &str, token: &str, body: &Value) -> StatusCode {
    let uri = format!("{REVIEW}/{id}");
    send(app, "PATCH", &uri, Some(token), Some(body), None)
        .await
        .status()
}

#[sqlx::test(migrations = "./migrations")]
async fn a_deletion_request_reaches_every_admin_and_its_answer_the_patient(pool: PgPool) {
    let (app, pool) = test_app(pool).await;
    let patient = make_token(uid(PATIENT_USER_ID), "PATIENT");
    let admin = make_token(uid(ADMIN_USER_ID), "ADMIN");
    assert_eq!(read(&app, FEED, &admin).await["open_data_requests"], 0);

    // Its first answer is lost, so the app sends it again.
    let body = json!({ "request_type": "DELETION", "details": "Private words" });
    let key = Uuid::new_v4().to_string();
    let mut ids = Vec::new();
    for _ in 0..2 {
        let res = post_idem(&app, MINE, Some(&patient), &body, &key).await;
        assert_eq!(res.status(), StatusCode::OK);
        ids.push(json_body(res).await["data"]["id"].clone());
    }
    assert_eq!(ids[0], ids[1]);
    let id = ids[0].as_str().unwrap();
    // The same key with other words is refused, not answered with the first.
    let other = json!({ "request_type": "ACCESS", "details": "Something else" });
    let res = post_idem(&app, MINE, Some(&patient), &other, &key).await;
    assert_eq!(res.status(), StatusCode::CONFLICT);

    // One notice, without the patient's words.
    let feed = read(&app, FEED, &admin).await;
    assert_eq!(feed["open_data_requests"], 1);
    let notices = feed["items"]
        .as_array()
        .unwrap()
        .iter()
        .filter(|i| i["action"] == "ACCOUNT_DELETION_REQUESTED")
        .count();
    assert_eq!(notices, 1);
    assert!(!feed.to_string().contains("Private words"));

    // The list says who asked, and opening it leaves a trace.
    let open = read(&app, REVIEW, &admin).await;
    assert_eq!(open.as_array().unwrap().len(), 1);
    assert_eq!(open[0]["details"], "Private words");
    let (profile, name): (Uuid, String) =
        sqlx::query_as("SELECT id, full_name FROM patient_profiles WHERE user_id = $1")
            .bind(uid(PATIENT_USER_ID))
            .fetch_one(&pool)
            .await
            .unwrap();
    assert_eq!(open[0]["patient_id"], profile.to_string());
    assert_eq!(open[0]["patient_name"], name);
    let viewed: i64 = sqlx::query_scalar(
        "SELECT count(*) FROM audit_events WHERE after_data->>'route' = '/admin/patient-data-requests'",
    )
    .fetch_one(&pool)
    .await
    .unwrap();
    assert_eq!(viewed, 1);

    // Taken up, it still waits; answered, it leaves the open list for good.
    let taken = json!({ "status": "IN_REVIEW", "response": "We are looking into it." });
    assert_eq!(answer(&app, id, &admin, &taken).await, StatusCode::OK);
    assert_eq!(read(&app, FEED, &admin).await["open_data_requests"], 1);
    let done = json!({ "status": "COMPLETED", "response": "Your account is deleted." });
    assert_eq!(answer(&app, id, &admin, &done).await, StatusCode::OK);
    assert_eq!(answer(&app, id, &admin, &done).await, StatusCode::CONFLICT);
    assert_eq!(read(&app, FEED, &admin).await["open_data_requests"], 0);
    assert_eq!(read(&app, REVIEW, &admin).await, json!([]));
    let closed = read(&app, &format!("{REVIEW}?closed=true"), &admin).await;
    assert_eq!(closed[0]["id"], id);

    let mine = read(&app, MINE, &patient).await;
    assert_eq!(mine.as_array().unwrap().len(), 1);
    assert_eq!(mine[0]["status"], "COMPLETED");
    assert_eq!(mine[0]["response"], "Your account is deleted.");
}

#[sqlx::test(migrations = "./migrations")]
async fn data_requests_are_private_to_the_patient_and_the_admins(pool: PgPool) {
    let (app, pool) = test_app(pool).await;
    let patient = make_token(uid(PATIENT_USER_ID), "PATIENT");
    let stranger = fresh_patient_token(&pool).await;
    let body = json!({ "request_type": "ACCESS", "details": "A copy, please" });
    let res = post(&app, MINE, Some(&patient), &body).await;
    let id = json_body(res).await["data"]["id"].clone();

    assert_eq!(read(&app, MINE, &stranger).await, json!([]));
    let reply = json!({ "status": "DECLINED", "response": "No" });
    for token in [&patient, &stranger] {
        let res = get(&app, REVIEW, Some(token)).await;
        assert_eq!(res.status(), StatusCode::FORBIDDEN);
        assert_eq!(
            answer(&app, id.as_str().unwrap(), token, &reply).await,
            StatusCode::FORBIDDEN
        );
    }
    assert_eq!(read(&app, MINE, &patient).await[0]["status"], "SUBMITTED");
}

/// Product owner, 2026-12-28: answering a patient's request and deleting
/// their account ask for the password every time.
#[sqlx::test(migrations = "./migrations")]
async fn what_is_done_to_a_patients_data_needs_the_password_every_time(pool: PgPool) {
    let mut config = test_config();
    config.admin_step_up_required = true;
    let (app, pool) = test_app_with_config(pool, config).await;
    let patient = make_token(uid(PATIENT_USER_ID), "PATIENT");
    let admin = make_token(uid(ADMIN_USER_ID), "ADMIN");
    let body = json!({ "request_type": "ACCESS", "details": "A copy, please" });
    let res = post(&app, MINE, Some(&patient), &body).await;
    let id = json_body(res).await["data"]["id"].clone();
    let id = id.as_str().unwrap();

    // The two-minute unlock of other decisions does not count here.
    let unlock = json!({ "current_password": SEED_ADMIN_PASSWORD });
    let res = post(&app, "/api/v1/admin/reauth", Some(&admin), &unlock).await;
    assert_eq!(res.status(), StatusCode::OK);
    let erase = format!("/api/v1/admin/patients/{PATIENT_PROFILE_ID}/data-rights/erase");
    for password in ["", "not-the-password"] {
        let reply = json!({
            "status": "COMPLETED", "response": "Here it is.", "current_password": password
        });
        assert_eq!(
            answer(&app, id, &admin, &reply).await,
            StatusCode::FORBIDDEN
        );
        let gone = json!({ "reason": "Synthetic erasure check", "current_password": password });
        let res = post(&app, &erase, Some(&admin), &gone).await;
        assert_eq!(res.status(), StatusCode::FORBIDDEN);
    }
    assert_eq!(read(&app, MINE, &patient).await[0]["status"], "SUBMITTED");
    let active: bool = sqlx::query_scalar("SELECT is_active FROM users WHERE id = $1")
        .bind(uid(PATIENT_USER_ID))
        .fetch_one(&pool)
        .await
        .unwrap();
    assert!(active);

    // With it each answer goes through, and the next one asks again.
    let mut reply = json!({
        "status": "IN_REVIEW", "response": "On it.", "current_password": SEED_ADMIN_PASSWORD
    });
    assert_eq!(answer(&app, id, &admin, &reply).await, StatusCode::OK);
    reply["current_password"] = json!("");
    assert_eq!(
        answer(&app, id, &admin, &reply).await,
        StatusCode::FORBIDDEN
    );
}
