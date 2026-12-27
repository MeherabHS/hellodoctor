//! Withdrawing a verified Doctor and putting them back (product owner,
//! 2026-12-27; migration `20261227000003_doctor_reinstatement`): booked
//! consultations stay and are listed for the Admin, the Doctor is told each
//! time, and nobody but an Admin with a fresh password and a reason can do it.

use super::free_booking::first_bookable_slot;
use super::*;
use serde_json::json;

fn uri(action: &str) -> String {
    format!("/api/v1/admin/doctors/{DOCTOR1_PROFILE_ID}/{action}")
}

/// Paced: admin routes share one budget of 20 requests a second.
async fn change(
    app: &axum::Router,
    token: Option<&str>,
    action: &str,
    body: Value,
) -> axum::http::Response<Body> {
    tokio::time::sleep(std::time::Duration::from_millis(55)).await;
    post(app, &uri(action), token, &body).await
}

/// Status, `is_verified`, `is_on_duty`, reviewer and note as stored.
async fn stored(pool: &PgPool) -> (String, bool, bool, Option<Uuid>, Option<String>) {
    sqlx::query_as(
        "SELECT professional_verification_status::text, is_verified, is_on_duty, \
                professional_verification_reviewed_by, professional_verification_note \
           FROM doctor_profiles WHERE id = $1",
    )
    .bind(uid(DOCTOR1_PROFILE_ID))
    .fetch_one(pool)
    .await
    .unwrap()
}

async fn count(pool: &PgPool, sql: &str) -> i64 {
    sqlx::query_scalar(sql).fetch_one(pool).await.unwrap()
}

const DECISIONS: &str = "SELECT count(*) FROM audit_events WHERE action IN \
    ('DOCTOR_PROFESSIONAL_REVOKE','DOCTOR_PROFESSIONAL_REINSTATE')";
const TOLD: &str = "SELECT count(*) FROM notifications WHERE type IN \
    ('PROFESSIONAL_VERIFICATION_REVOKED','REGISTRATION_VERIFIED')";

/// The bookings an Admin sees on the record.
async fn open_bookings(app: &axum::Router, admin: &str) -> Vec<Value> {
    let response = get(app, &uri("dossier"), Some(admin)).await;
    assert_eq!(response.status(), StatusCode::OK);
    json_body(response).await["data"]["open_bookings"]
        .as_array()
        .unwrap()
        .clone()
}

#[sqlx::test(migrations = "./migrations")]
async fn withdrawn_doctor_stops_at_once_and_the_booked_patient_stays_listed(pool: PgPool) {
    let (app, pool) = test_app(pool).await;
    let admin = make_token(uid(ADMIN_USER_ID), "ADMIN");
    let doctor = make_token(uid(DOCTOR1_USER_ID), "DOCTOR");
    let patient = fresh_patient_token(&pool).await;
    sqlx::query("UPDATE doctor_profiles SET is_on_duty=true WHERE id=$1")
        .bind(uid(DOCTOR1_PROFILE_ID))
        .execute(&pool)
        .await
        .unwrap();
    let before = open_bookings(&app, &admin).await.len();
    let (booking, _) = book_and_confirm(&app, &patient).await;
    let patients_told = "SELECT count(*) FROM notifications n JOIN users u ON u.id=n.user_id \
                         WHERE u.role='PATIENT'";
    let told_before = count(&pool, patients_told).await;

    let response = change(
        &app,
        Some(&admin),
        "revoke",
        json!({"reason": "KMPDC licence expired."}),
    )
    .await;
    assert_eq!(response.status(), StatusCode::OK);
    let answer = json_body(response).await["data"].clone();
    assert_eq!(answer["professional_verification_status"], "REVOKED");
    assert_eq!(answer["is_verified"], false);

    // The booking is untouched, and both the answer and the record name it.
    let listed = open_bookings(&app, &admin).await;
    assert_eq!(listed.len(), before + 1);
    assert_eq!(answer["open_bookings"], json!(listed));
    let mine = listed
        .iter()
        .find(|b| b["appointment_id"] == booking.to_string())
        .expect("the booked patient is listed");
    assert_eq!(mine["status"], "CONFIRMED");
    assert_eq!(mine["modality"], "VIDEO");
    assert!(!mine["patient_name"].as_str().unwrap().is_empty());
    let (start, end) = (mine["start_time"].as_str(), mine["end_time"].as_str());
    assert!(start.is_some() && start < end);
    assert_eq!(count(&pool, patients_told).await, told_before);

    // Off duty, no clinical access, no slots to book.
    let (status, verified, on_duty, reviewer, note) = stored(&pool).await;
    assert_eq!(
        (status.as_str(), verified, on_duty),
        ("REVOKED", false, false)
    );
    assert_eq!(reviewer, Some(uid(ADMIN_USER_ID)));
    assert_eq!(note.as_deref(), Some("KMPDC licence expired."));
    let own = "/api/v1/doctor/appointments";
    assert_eq!(
        get(&app, own, Some(&doctor)).await.status(),
        StatusCode::FORBIDDEN
    );
    let slots = get(
        &app,
        &format!("/api/v1/doctors/{DOCTOR1_PROFILE_ID}/slots"),
        Some(&patient),
    )
    .await;
    if slots.status() == StatusCode::OK {
        assert_eq!(json_body(slots).await["data"], json!([]));
    } else {
        assert_eq!(slots.status(), StatusCode::NOT_FOUND);
    }

    // Back again: verified, still off duty, bookable, and the booking is there.
    let response = change(
        &app,
        Some(&admin),
        "reinstate",
        json!({"reason": "Licence renewed."}),
    )
    .await;
    assert_eq!(response.status(), StatusCode::OK);
    let answer = json_body(response).await["data"].clone();
    assert_eq!(answer["professional_verification_status"], "VERIFIED");
    let still_open = answer["open_bookings"].as_array().unwrap().len();
    assert_eq!(still_open, before + 1);
    let (status, verified, on_duty, _, note) = stored(&pool).await;
    assert_eq!(
        (status.as_str(), verified, on_duty),
        ("VERIFIED", true, false)
    );
    assert_eq!(note.as_deref(), Some("Licence renewed."));
    assert_eq!(get(&app, own, Some(&doctor)).await.status(), StatusCode::OK);
    first_bookable_slot(&app, &patient).await;

    // A second round is a decision of its own: the Doctor is told every time.
    for action in ["revoke", "reinstate"] {
        let response = change(&app, Some(&admin), action, json!({"reason": "Again."})).await;
        assert_eq!(response.status(), StatusCode::OK, "{action}");
    }
    let told: Vec<(String, String)> = sqlx::query_as(
        "SELECT type, title FROM notifications WHERE user_id=$1 AND type IN \
         ('PROFESSIONAL_VERIFICATION_REVOKED','REGISTRATION_VERIFIED') ORDER BY type, title",
    )
    .bind(uid(DOCTOR1_USER_ID))
    .fetch_all(&pool)
    .await
    .unwrap();
    assert_eq!(told.len(), 4, "{told:?}");
    let restored = "Professional verification restored";
    assert_eq!(told.iter().filter(|(_, t)| t == restored).count(), 2);
    let audited: Vec<(String, Option<Uuid>)> = sqlx::query_as(
        "SELECT action, actor_id FROM audit_events WHERE action IN \
         ('DOCTOR_PROFESSIONAL_REVOKE','DOCTOR_PROFESSIONAL_REINSTATE') ORDER BY action",
    )
    .fetch_all(&pool)
    .await
    .unwrap();
    let names: Vec<&str> = audited.iter().map(|(a, _)| a.as_str()).collect();
    assert_eq!(
        names,
        [
            "DOCTOR_PROFESSIONAL_REINSTATE",
            "DOCTOR_PROFESSIONAL_REINSTATE",
            "DOCTOR_PROFESSIONAL_REVOKE",
            "DOCTOR_PROFESSIONAL_REVOKE"
        ]
    );
    assert!(audited.iter().all(|(_, a)| *a == Some(uid(ADMIN_USER_ID))));

    // The Activity Log lists them under People & Care, named by the Admin,
    // and finds a withdrawal by the word the screens use. The reason stays out.
    for (search, code) in [
        ("withdraw", "DOCTOR_PROFESSIONAL_REVOKE"),
        ("Withdrew", "DOCTOR_PROFESSIONAL_REVOKE"),
        ("reinstate", "DOCTOR_PROFESSIONAL_REINSTATE"),
    ] {
        tokio::time::sleep(std::time::Duration::from_millis(55)).await;
        let log = format!("/api/v1/admin/activity?area=people&search={search}");
        let response = get(&app, &log, Some(&admin)).await;
        assert_eq!(response.status(), StatusCode::OK, "{search}");
        let body = json_body(response).await;
        let items = body["data"]["items"].as_array().unwrap();
        assert_eq!(items.len(), 2, "{search}: {items:?}");
        for item in items {
            assert_eq!(item["action"], code);
            assert_eq!(item["actor_role"], "ADMIN");
            assert_eq!(item["resource_id"], DOCTOR1_PROFILE_ID);
        }
        assert!(!body.to_string().contains("Licence"));
    }
}

#[sqlx::test(migrations = "./migrations")]
async fn a_booking_whose_time_passed_is_not_open(pool: PgPool) {
    let (app, pool) = test_app(pool).await;
    let admin = make_token(uid(ADMIN_USER_ID), "ADMIN");
    let patient = fresh_patient_token(&pool).await;
    let (booking, slot) = book_and_confirm(&app, &patient).await;
    let listed = |rows: Vec<Value>| {
        rows.iter()
            .any(|b| b["appointment_id"] == booking.to_string())
    };
    assert!(listed(open_bookings(&app, &admin).await));

    sqlx::query(
        "UPDATE doctor_schedule_slots SET start_time='2020-01-01T08:00:00Z', \
         end_time='2020-01-01T08:15:00Z' WHERE id=$1",
    )
    .bind(slot)
    .execute(&pool)
    .await
    .unwrap();
    assert!(!listed(open_bookings(&app, &admin).await));
}

#[sqlx::test(migrations = "./migrations")]
async fn only_an_admin_with_a_reason_and_the_right_state_changes_anything(pool: PgPool) {
    let (app, pool) = test_app(pool).await;
    let admin = make_token(uid(ADMIN_USER_ID), "ADMIN");
    let doctor = make_token(uid(DOCTOR1_USER_ID), "DOCTOR");
    let patient = make_token(uid(PATIENT_USER_ID), "PATIENT");
    let told = count(&pool, TOLD).await;
    let reason = json!({"reason": "Synthetic reason."});

    for action in ["revoke", "reinstate"] {
        for (token, expected) in [
            (None, StatusCode::UNAUTHORIZED),
            (Some(doctor.as_str()), StatusCode::FORBIDDEN),
            (Some(patient.as_str()), StatusCode::FORBIDDEN),
        ] {
            let response = change(&app, token, action, reason.clone()).await;
            assert_eq!(response.status(), expected, "{action}");
        }
        for bad in [
            json!({}),
            json!({"reason": "   "}),
            json!({"reason": "x".repeat(1001)}),
            json!({"reason": "<script>alert(1)</script>"}),
            json!({"reason": "ok", "professional_verification_status": "VERIFIED"}),
        ] {
            let response = change(&app, Some(&admin), action, bad.clone()).await;
            assert!(response.status().is_client_error(), "{action} {bad}");
        }
    }

    // Each status accepts only its own decision.
    for (status, action) in [
        ("VERIFIED", "reinstate"),
        ("PENDING", "revoke"),
        ("PENDING", "reinstate"),
        ("REJECTED", "revoke"),
        ("REJECTED", "reinstate"),
        ("REVOKED", "revoke"),
        ("REVOKED", "verify"),
        ("REVOKED", "reject"),
    ] {
        sqlx::query(
            "UPDATE doctor_profiles SET professional_verification_status=\
             $2::professional_verification_status_enum WHERE id=$1",
        )
        .bind(uid(DOCTOR1_PROFILE_ID))
        .bind(status)
        .execute(&pool)
        .await
        .unwrap();
        let body = if ["verify", "reject"].contains(&action) {
            json!({})
        } else {
            reason.clone()
        };
        let response = change(&app, Some(&admin), action, body).await;
        assert_eq!(response.status(), StatusCode::CONFLICT, "{status} {action}");
        assert_eq!(stored(&pool).await.0, status);
    }
    assert_eq!(count(&pool, DECISIONS).await, 0);
    assert_eq!(count(&pool, TOLD).await, told);
}

#[sqlx::test(migrations = "./migrations")]
async fn both_decisions_need_a_fresh_password(pool: PgPool) {
    let mut config = test_config();
    config.admin_step_up_required = true;
    let (app, pool) = test_app_with_config(pool, config).await;
    let admin = make_token(uid(ADMIN_USER_ID), "ADMIN");
    for action in ["revoke", "reinstate"] {
        let response = change(&app, Some(&admin), action, json!({"reason": "Synthetic."})).await;
        assert_eq!(response.status(), StatusCode::FORBIDDEN, "{action}");
        let body = json_body(response).await.to_string();
        assert!(body.contains("REAUTH_REQUIRED"), "{action}: {body}");
    }
    assert_eq!(stored(&pool).await.0, "VERIFIED");
    assert_eq!(count(&pool, DECISIONS).await, 0);
}

/// Two Admins (or one double click) at the same moment: one decision counts.
#[sqlx::test(migrations = "./migrations")]
async fn two_withdrawals_at_once_are_one_withdrawal(pool: PgPool) {
    let (app, pool) = test_app(pool).await;
    let admin = make_token(uid(ADMIN_USER_ID), "ADMIN");
    let send = || change(&app, Some(&admin), "revoke", json!({"reason": "At once."}));
    let (a, b) = tokio::join!(send(), send());
    let mut answers = [a.status(), b.status()];
    answers.sort();
    assert_eq!(answers, [StatusCode::OK, StatusCode::CONFLICT]);
    assert_eq!(count(&pool, DECISIONS).await, 1);
    let told = "SELECT count(*) FROM notifications WHERE type='PROFESSIONAL_VERIFICATION_REVOKED'";
    assert_eq!(count(&pool, told).await, 1);
}

/// The database itself refuses every shortcut, whatever the server code does.
#[sqlx::test(migrations = "./migrations")]
async fn the_database_lets_only_an_admin_put_a_doctor_back(pool: PgPool) {
    let (_app, pool) = test_app(pool).await;
    sqlx::query(
        "UPDATE doctor_profiles SET professional_verification_status='REVOKED' WHERE id=$1",
    )
    .bind(uid(DOCTOR1_PROFILE_ID))
    .execute(&pool)
    .await
    .unwrap();
    // (role, signed-in user, reviewer written, allowed)
    for (role, user, reviewer, allowed) in [
        ("DOCTOR", DOCTOR1_USER_ID, DOCTOR1_USER_ID, false),
        ("PATIENT", PATIENT_USER_ID, PATIENT_USER_ID, false),
        ("ADMIN", ADMIN_USER_ID, DOCTOR1_USER_ID, false),
        ("ADMIN", ADMIN_USER_ID, ADMIN_USER_ID, true),
    ] {
        let mut tx = pool.begin().await.unwrap();
        sqlx::query("SET LOCAL ROLE hellodoctor_api")
            .execute(&mut *tx)
            .await
            .unwrap();
        sqlx::query(
            "SELECT set_config('app.current_role',$1,true), \
                    set_config('app.current_user_id',$2,true)",
        )
        .bind(role)
        .bind(uid(user).to_string())
        .execute(&mut *tx)
        .await
        .unwrap();
        let result = sqlx::query(
            "UPDATE doctor_profiles SET professional_verification_status='VERIFIED', \
             professional_verification_reviewed_at=now(), professional_verification_reviewed_by=$2 \
             WHERE id=$1",
        )
        .bind(uid(DOCTOR1_PROFILE_ID))
        .bind(uid(reviewer))
        .execute(&mut *tx)
        .await;
        let changed = result.map(|r| r.rows_affected()).unwrap_or(0) == 1;
        assert_eq!(changed, allowed, "{role} as reviewer {reviewer}");
        tx.rollback().await.unwrap();
    }
}
