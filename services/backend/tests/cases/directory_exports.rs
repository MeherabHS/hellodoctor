//! Saving the Patients, Doctors or Peer Navigators directory as a PDF in
//! Admin Web (product owner, 2026-12-26): every file needs the Admin's own
//! password and leaves an audit row (`POST /admin/audit/exports`). So does one
//! person's full record (`POST /admin/audit/record-exports`).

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
