//! Saving the Patients, Doctors or Peer Navigators directory as a PDF in
//! Admin Web (product owner, 2026-12-26): every file needs the Admin's own
//! password and leaves an audit row (`POST /admin/audit/exports`). So does one
//! person's full record (`POST /admin/audit/record-exports`). A page saved as
//! a file (`POST /admin/audit/report-exports`) needs no password, but is on
//! record with what it covers (product owner, 2027-01-02).

use super::*;
use serde_json::json;

async fn export(app: &axum::Router, token: Option<&str>, body: Value) -> StatusCode {
    post(app, "/api/v1/admin/audit/exports", token, &body)
        .await
        .status()
}

fn file(directory: &str, password: &str) -> Value {
    json!({"directory": directory, "rows": 134, "current_password": password})
}

/// Each saved file on record: action, resource type, who and what.
async fn recorded(pool: &PgPool) -> Vec<(String, String, Uuid, Value)> {
    sqlx::query_as(
        "SELECT action, resource_type, actor_id, after_data FROM audit_events \
         WHERE action LIKE '%_DIRECTORY_EXPORTED' ORDER BY created_at",
    )
    .fetch_all(pool)
    .await
    .unwrap()
}

#[sqlx::test(migrations = "./migrations")]
async fn every_file_needs_the_password_and_is_on_record(pool: PgPool) {
    let (app, pool) = test_app(pool).await;
    let admin = make_token(uid(ADMIN_USER_ID), "ADMIN");
    let expected = [
        ("PATIENTS", "PATIENT_DIRECTORY_EXPORTED", "PATIENT"),
        ("DOCTORS", "DOCTOR_DIRECTORY_EXPORTED", "DOCTOR_PROFILE"),
        (
            "PEER_NAVIGATORS",
            "PEER_DIRECTORY_EXPORTED",
            "PEER_NAVIGATOR",
        ),
    ];
    for (directory, _, _) in expected {
        let status = export(&app, Some(&admin), file(directory, SEED_ADMIN_PASSWORD)).await;
        assert_eq!(status, StatusCode::OK, "{directory}");
    }
    let rows = recorded(&pool).await;
    assert_eq!(rows.len(), 3);
    for (row, (_, action, resource)) in rows.iter().zip(expected) {
        assert_eq!((row.0.as_str(), row.1.as_str()), (action, resource));
        assert_eq!(row.2, uid(ADMIN_USER_ID));
        assert_eq!(row.3, json!({"rows": 134}));
    }

    // The password that unlocks other sensitive actions for two minutes, and
    // the one given for the file before, count for nothing here.
    let unlocked = post(
        &app,
        "/api/v1/admin/reauth",
        Some(&admin),
        &json!({"current_password": SEED_ADMIN_PASSWORD}),
    )
    .await;
    assert_eq!(unlocked.status(), StatusCode::OK);
    for password in ["", "not-the-password"] {
        let status = export(&app, Some(&admin), file("PATIENTS", password)).await;
        assert_eq!(status, StatusCode::FORBIDDEN, "{password:?}");
    }
    let without = json!({"directory": "PATIENTS", "rows": 134});
    assert_eq!(
        export(&app, Some(&admin), without).await,
        StatusCode::UNPROCESSABLE_ENTITY
    );
    assert_eq!(recorded(&pool).await.len(), 3);
    let wrong: i64 = sqlx::query_scalar(
        "SELECT count(*) FROM audit_events \
         WHERE action = 'ADMIN_REAUTH_FAILED' AND resource_type = 'DIRECTORY_EXPORT'",
    )
    .fetch_one(&pool)
    .await
    .unwrap();
    assert_eq!(wrong, 1);
}

/// The Activity Log says who saved which directory, when, how many people and
/// which letters of the alphabet.
#[sqlx::test(migrations = "./migrations")]
async fn the_activity_log_shows_every_saved_directory(pool: PgPool) {
    let (app, _) = test_app(pool).await;
    let admin = make_token(uid(ADMIN_USER_ID), "ADMIN");
    for directory in ["PATIENTS", "DOCTORS", "PEER_NAVIGATORS"] {
        let mut some = file(directory, SEED_ADMIN_PASSWORD);
        some["names_from"] = json!("F");
        some["names_to"] = json!("A");
        assert_eq!(
            export(&app, Some(&admin), some.clone()).await,
            StatusCode::UNPROCESSABLE_ENTITY
        );
        some["names_from"] = json!("A");
        some["names_to"] = json!("F");
        assert_eq!(export(&app, Some(&admin), some).await, StatusCode::OK);
    }
    let everybody = file("PATIENTS", SEED_ADMIN_PASSWORD);
    assert_eq!(export(&app, Some(&admin), everybody).await, StatusCode::OK);

    let log = get(&app, "/api/v1/admin/activity?limit=100", Some(&admin)).await;
    let log = json_body(log).await["data"]["items"].clone();
    let (saved, other): (Vec<&Value>, Vec<&Value>) =
        log.as_array().unwrap().iter().partition(|i| {
            i["action"]
                .as_str()
                .unwrap()
                .ends_with("DIRECTORY_EXPORTED")
        });
    let files: Vec<&Value> = saved.iter().map(|i| &i["file"]).collect();
    let letters = json!({"rows": 134, "names": ["A", "F"]});
    assert_eq!(files, [&json!({"rows": 134}), &letters, &letters, &letters]);
    for entry in saved {
        assert!(entry["actor_email"].as_str().unwrap().contains('@'));
        assert!(entry["at"].is_string());
    }
    assert!(other.iter().all(|i| i["file"].is_null()));
}

#[sqlx::test(migrations = "./migrations")]
async fn guessing_the_password_is_stopped(pool: PgPool) {
    let (app, pool) = test_app(pool).await;
    let admin = make_token(uid(ADMIN_USER_ID), "ADMIN");
    for _ in 0..5 {
        let status = export(&app, Some(&admin), file("DOCTORS", "not-the-password")).await;
        assert_eq!(status, StatusCode::FORBIDDEN);
    }
    // The right one no longer helps until the time is over.
    let status = export(&app, Some(&admin), file("DOCTORS", SEED_ADMIN_PASSWORD)).await;
    assert_eq!(status, StatusCode::TOO_MANY_REQUESTS);
    assert!(recorded(&pool).await.is_empty());
}

#[sqlx::test(migrations = "./migrations")]
async fn only_admins_and_only_the_three_directories(pool: PgPool) {
    let (app, pool) = test_app(pool).await;
    let ask = file("PATIENTS", SEED_ADMIN_PASSWORD);
    assert_eq!(
        export(&app, None, ask.clone()).await,
        StatusCode::UNAUTHORIZED
    );
    for (user, role) in [(PATIENT_USER_ID, "PATIENT"), (DOCTOR1_USER_ID, "DOCTOR")] {
        let token = make_token(uid(user), role);
        assert_eq!(
            export(&app, Some(&token), ask.clone()).await,
            StatusCode::FORBIDDEN,
            "{role}"
        );
    }
    let peer = token_for_real_role(&pool, "PEER").await;
    assert_eq!(export(&app, Some(&peer), ask).await, StatusCode::FORBIDDEN);

    let admin = make_token(uid(ADMIN_USER_ID), "ADMIN");
    let password = SEED_ADMIN_PASSWORD;
    for body in [
        file("PRESCRIPTIONS", password),
        json!({"directory": "PATIENTS", "rows": 0, "current_password": password}),
        json!({"directory": "PATIENTS", "rows": 100_001, "current_password": password}),
        json!({"directory": "PATIENTS", "rows": -1, "current_password": password}),
        json!({"directory": "PATIENTS", "rows": 1, "current_password": password, "note": "x"}),
    ] {
        let why = body.to_string();
        assert_eq!(
            export(&app, Some(&admin), body).await,
            StatusCode::UNPROCESSABLE_ENTITY,
            "{why}"
        );
    }
    assert!(recorded(&pool).await.is_empty());
}

async fn export_record(app: &axum::Router, token: Option<&str>, body: Value) -> StatusCode {
    post(app, "/api/v1/admin/audit/record-exports", token, &body)
        .await
        .status()
}

fn record(resource_type: &str, id: Uuid, password: &str) -> Value {
    json!({"resource_type": resource_type, "resource_id": id, "current_password": password})
}

async fn recorded_people(pool: &PgPool) -> Vec<(String, String, Option<Uuid>)> {
    sqlx::query_as(
        "SELECT action, resource_type, resource_id FROM audit_events \
         WHERE action LIKE '%_RECORD_EXPORTED' ORDER BY created_at",
    )
    .fetch_all(pool)
    .await
    .unwrap()
}

#[sqlx::test(migrations = "./migrations")]
async fn one_persons_record_needs_the_password_every_time(pool: PgPool) {
    let (app, pool) = test_app(pool).await;
    let admin = make_token(uid(ADMIN_USER_ID), "ADMIN");
    let (patient, doctor) = (uid(PATIENT_PROFILE_ID), uid(DOCTOR1_PROFILE_ID));
    for (kind, id) in [("PATIENT", patient), ("DOCTOR_PROFILE", doctor)] {
        let ask = record(kind, id, SEED_ADMIN_PASSWORD);
        assert_eq!(
            export_record(&app, Some(&admin), ask).await,
            StatusCode::OK,
            "{kind}"
        );
        let wrong = record(kind, id, "not-the-password");
        assert_eq!(
            export_record(&app, Some(&admin), wrong).await,
            StatusCode::FORBIDDEN,
            "{kind}"
        );
    }
    let expected = [
        ("PATIENT_RECORD_EXPORTED", "PATIENT", patient),
        ("DOCTOR_RECORD_EXPORTED", "DOCTOR_PROFILE", doctor),
    ];
    let rows = recorded_people(&pool).await;
    assert_eq!(rows.len(), 2);
    for (row, (action, kind, id)) in rows.iter().zip(expected) {
        assert_eq!((row.0.as_str(), row.1.as_str()), (action, kind));
        assert_eq!(row.2, Some(id));
    }
}

#[sqlx::test(migrations = "./migrations")]
async fn one_persons_record_is_refused_to_others_and_for_nobody(pool: PgPool) {
    let (app, pool) = test_app(pool).await;
    let own = record("PATIENT", uid(PATIENT_PROFILE_ID), SEED_ADMIN_PASSWORD);
    assert_eq!(
        export_record(&app, None, own.clone()).await,
        StatusCode::UNAUTHORIZED
    );
    for (user, role) in [(PATIENT_USER_ID, "PATIENT"), (DOCTOR1_USER_ID, "DOCTOR")] {
        let token = make_token(uid(user), role);
        assert_eq!(
            export_record(&app, Some(&token), own.clone()).await,
            StatusCode::FORBIDDEN,
            "{role}"
        );
    }
    let peer = token_for_real_role(&pool, "PEER").await;
    assert_eq!(
        export_record(&app, Some(&peer), own).await,
        StatusCode::FORBIDDEN
    );

    let admin = make_token(uid(ADMIN_USER_ID), "ADMIN");
    // A doctor's id is not a patient's, and nobody has a made-up one.
    for id in [uid(DOCTOR1_PROFILE_ID), Uuid::new_v4()] {
        let ask = record("PATIENT", id, SEED_ADMIN_PASSWORD);
        assert_eq!(
            export_record(&app, Some(&admin), ask).await,
            StatusCode::NOT_FOUND
        );
    }
    let ask = record(
        "PEER_NAVIGATOR",
        uid(PATIENT_PROFILE_ID),
        SEED_ADMIN_PASSWORD,
    );
    assert_eq!(
        export_record(&app, Some(&admin), ask).await,
        StatusCode::UNPROCESSABLE_ENTITY
    );
    assert!(recorded_people(&pool).await.is_empty());
}

const REPORTS: &str = "/api/v1/admin/audit/report-exports";

/// The dashboard, "all peers" and the incidents: which page was saved, as what
/// and for which days and county. One word finds all files in the Activity Log.
#[sqlx::test(migrations = "./migrations")]
async fn every_page_saved_as_a_file_is_on_record(pool: PgPool) {
    let (app, _) = test_app(pool).await;
    let admin = make_token(uid(ADMIN_USER_ID), "ADMIN");
    let range = json!({"from": "2026-11-01", "to": "2026-11-30"});
    let saved = [
        (
            json!({"report": "PROGRAMME_RESULTS", "kind": "PDF", "days": 30}),
            "PROGRAMME_RESULTS_EXPORTED",
            json!({"kind": "PDF", "days": 30}),
        ),
        (
            json!({"report": "PROGRAMME_RESULTS", "kind": "XLSX", "period": "all", "county": "Kisumu"}),
            "PROGRAMME_RESULTS_EXPORTED",
            json!({"kind": "XLSX", "period": "all", "county": "Kisumu"}),
        ),
        (
            json!({"report": "REFERRALS_BY_PEER", "kind": "CSV", "rows": 12, "from": range["from"], "to": range["to"]}),
            "REFERRALS_BY_PEER_EXPORTED",
            json!({"kind": "CSV", "rows": 12, "from": range["from"], "to": range["to"]}),
        ),
        (
            json!({"report": "INCIDENT_LOG", "kind": "JSON", "rows": 13}),
            "INCIDENT_LOG_EXPORTED",
            json!({"kind": "JSON", "rows": 13}),
        ),
    ];
    for (ask, _, _) in &saved {
        let answer = post(&app, REPORTS, Some(&admin), ask).await;
        assert_eq!(answer.status(), StatusCode::OK, "{ask}");
    }
    let directory = file("DOCTORS", SEED_ADMIN_PASSWORD);
    assert_eq!(export(&app, Some(&admin), directory).await, StatusCode::OK);

    for (search, files) in [("download", 5), ("PDF", 5), ("incident log", 1)] {
        let search = search.replace(' ', "%20");
        let log = format!("/api/v1/admin/activity?search={search}");
        let log = json_body(get(&app, &log, Some(&admin)).await).await;
        let items = log["data"]["items"].as_array().unwrap();
        assert_eq!(items.len(), files, "{search}");
    }
    let log = "/api/v1/admin/activity?area=operations";
    let log = json_body(get(&app, log, Some(&admin)).await).await;
    let items = log["data"]["items"].as_array().unwrap();
    assert_eq!(items.len(), saved.len());
    for (item, (_, action, covers)) in items.iter().rev().zip(&saved) {
        assert_eq!(item["action"], *action);
        assert_eq!(item["file"], *covers);
        assert!(item["actor_email"].as_str().unwrap().contains('@'));
    }
}

#[sqlx::test(migrations = "./migrations")]
async fn a_page_is_not_put_on_record_wrongly_or_by_others(pool: PgPool) {
    let (app, pool) = test_app(pool).await;
    let admin = make_token(uid(ADMIN_USER_ID), "ADMIN");
    for wrong in [
        json!({"report": "PATIENTS", "kind": "PDF"}),
        json!({"report": "PROGRAMME_RESULTS", "kind": "DOCX", "days": 30}),
        json!({"report": "PROGRAMME_RESULTS", "kind": "PDF", "days": 0}),
        json!({"report": "PROGRAMME_RESULTS", "kind": "PDF", "days": 30, "period": "all"}),
        json!({"report": "PROGRAMME_RESULTS", "kind": "PDF", "days": 30, "county": "Mombasa"}),
        json!({"report": "INCIDENT_LOG", "kind": "JSON", "rows": -1}),
        json!({"report": "INCIDENT_LOG", "kind": "JSON", "note": "x"}),
    ] {
        let status = post(&app, REPORTS, Some(&admin), &wrong).await.status();
        assert_eq!(status, StatusCode::UNPROCESSABLE_ENTITY, "{wrong}");
    }
    let right = json!({"report": "PROGRAMME_RESULTS", "kind": "PDF", "days": 30});
    let status = post(&app, REPORTS, None, &right).await.status();
    assert_eq!(status, StatusCode::UNAUTHORIZED);
    for (user, role) in [(PATIENT_USER_ID, "PATIENT"), (DOCTOR1_USER_ID, "DOCTOR")] {
        let token = make_token(uid(user), role);
        let status = post(&app, REPORTS, Some(&token), &right).await.status();
        assert_eq!(status, StatusCode::FORBIDDEN, "{role}");
    }
    let sql = "SELECT count(*) FROM audit_events WHERE action LIKE '%_EXPORTED'";
    let recorded: i64 = sqlx::query_scalar(sql).fetch_one(&pool).await.unwrap();
    assert_eq!(recorded, 0);
}
