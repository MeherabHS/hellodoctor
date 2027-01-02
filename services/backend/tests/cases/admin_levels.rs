//! The two Admin levels, and switching an account off and on again (product
//! owner, 2026-12-28; migrations/20261228000001). The routes a Content Admin
//! can read are checked one by one in `admin_access_sweep`.
use super::*;
use serde_json::json;

const PASSWORD: &str = "InvitedAdmin!2026";
const INVITATIONS: &str = "/api/v1/admin/team/invitations";

/// Invites and accepts; returns the new Admin's id and their access token.
async fn new_admin(app: &axum::Router, pool: &PgPool, n: u32, level: Value) -> (Uuid, String) {
    let founder = make_token(uid(ADMIN_USER_ID), "ADMIN");
    let email = format!("admin{n}@example.test");
    let mut body = json!({"email": email, "current_password": SEED_ADMIN_PASSWORD});
    if !level.is_null() {
        body["level"] = level;
    }
    let res = post(app, INVITATIONS, Some(&founder), &body).await;
    assert_eq!(res.status(), StatusCode::CREATED);
    let invited = json_body(res).await;
    // A resent invitation keeps the level that was chosen.
    let id = invited["data"]["invitation"]["id"].as_str().unwrap();
    let res = post(
        app,
        &format!("{INVITATIONS}/{id}/resend"),
        Some(&founder),
        &json!({"current_password": SEED_ADMIN_PASSWORD}),
    )
    .await;
    assert_eq!(res.status(), StatusCode::OK);
    let resent = json_body(res).await;
    let url = resent["data"]["dev_invite_url"].as_str().unwrap();
    let token = url.rsplit('=').next().unwrap();
    let res = post(
        app,
        "/api/v1/auth/admin/invitations/accept",
        None,
        &json!({"token": token, "phone_number": format!("07120009{n:02}"), "password": PASSWORD}),
    )
    .await;
    assert_eq!(res.status(), StatusCode::CREATED);
    let id: Uuid = sqlx::query_scalar("SELECT id FROM users WHERE email=$1")
        .bind(&email)
        .fetch_one(pool)
        .await
        .unwrap();
    session_for(pool, id).await;
    (id, make_token(id, "ADMIN"))
}

/// The sign-in that `make_token` stands for.
async fn session_for(pool: &PgPool, id: Uuid) {
    sqlx::query(
        "INSERT INTO auth_sessions(id,user_id,token_family_id,refresh_token_hash,expires_at) \
         VALUES(gen_random_uuid(),$1,$1,gen_random_uuid()::text,now()+interval '1 day')",
    )
    .bind(id)
    .execute(pool)
    .await
    .unwrap();
}

async fn change(app: &axum::Router, by: &str, id: Uuid, to: &str) -> (StatusCode, Value) {
    let res = post(
        app,
        &format!("/api/v1/admin/accounts/{id}/{to}"),
        Some(by),
        &json!({"reason": "Left the team", "current_password": SEED_ADMIN_PASSWORD}),
    )
    .await;
    let status = res.status();
    (status, json_body(res).await)
}

async fn admin_login(app: &axum::Router, email: &str) -> StatusCode {
    let body = json!({"email": email, "password": PASSWORD});
    post(app, "/api/v1/auth/admin/login", None, &body)
        .await
        .status()
}

#[sqlx::test(migrations = "./migrations")]
async fn a_founding_admin_chooses_the_level_of_the_admins_they_invite(pool: PgPool) {
    let (app, pool) = test_app(pool).await;
    let founder = make_token(uid(ADMIN_USER_ID), "ADMIN");
    let me = json_body(get(&app, "/api/v1/admin/me", Some(&founder)).await).await;
    assert_eq!(me["data"]["level"], "FOUNDING");

    let (_, second) = new_admin(&app, &pool, 1, json!("FOUNDING")).await;
    let me = json_body(get(&app, "/api/v1/admin/me", Some(&second)).await).await;
    assert_eq!(me["data"]["level"], "FOUNDING");
    let patients = get(&app, "/api/v1/admin/patients", Some(&second)).await;
    assert_eq!(patients.status(), StatusCode::OK);

    // Without a choice the new Admin gets the content only.
    let (content_id, content) = new_admin(&app, &pool, 2, Value::Null).await;
    let me = json_body(get(&app, "/api/v1/admin/me", Some(&content)).await).await;
    assert_eq!(me["data"]["level"], "CONTENT");
    let patients = get(&app, "/api/v1/admin/patients", Some(&content)).await;
    assert_eq!(patients.status(), StatusCode::FORBIDDEN);
    // The numbers, but no names, counties, ages or months.
    let results = "/api/v1/admin/programme-results";
    let results = json_body(get(&app, results, Some(&content)).await).await;
    assert!(results["data"]["now"]["reached"].is_i64());
    let keys = results["data"].as_object().unwrap().keys();
    assert_eq!(keys.collect::<Vec<_>>(), ["before", "counted_at", "now"]);
    let invitation = json!({
        "email": "friend@example.test", "level": "FOUNDING", "current_password": PASSWORD,
    });
    let res = post(&app, INVITATIONS, Some(&content), &invitation).await;
    assert_eq!(res.status(), StatusCode::FORBIDDEN);
    let (status, _) = change(&app, &content, uid(PATIENT_USER_ID), "deactivate").await;
    assert_eq!(status, StatusCode::FORBIDDEN);

    let unknown = json!({
        "email": "other@example.test", "level": "OWNER", "current_password": "x",
    });
    let res = post(&app, INVITATIONS, Some(&founder), &unknown).await;
    assert_eq!(res.status(), StatusCode::UNPROCESSABLE_ENTITY);

    let team = json_body(get(&app, "/api/v1/admin/team", Some(&founder)).await).await;
    let admins = team["data"]["admins"].as_array().unwrap();
    let listed = admins.iter().find(|a| a["id"] == json!(content_id));
    assert_eq!(listed.unwrap()["level"], "CONTENT");
    let invitations = team["data"]["invitations"].as_array().unwrap();
    assert!(invitations.iter().any(|i| i["level"] == "FOUNDING"));
}

/// The application's own database roles cannot raise a level either.
#[sqlx::test(migrations = "./migrations")]
async fn the_database_keeps_levels_to_admins_and_away_from_the_api_role(pool: PgPool) {
    let (_app, pool, state) = test_app_and_state(pool).await;
    let patient = sqlx::query("UPDATE users SET admin_level='FOUNDING' WHERE id=$1")
        .bind(uid(PATIENT_USER_ID))
        .execute(&pool)
        .await;
    assert!(patient.is_err(), "only an Admin has a level");
    for sql in [
        "SELECT admin_level FROM users",
        "SELECT admin_name FROM users",
        "UPDATE users SET admin_title='IT_ADMIN'",
        "UPDATE users SET admin_level='FOUNDING'",
        "UPDATE admin_invitations SET admin_level='FOUNDING'",
    ] {
        let refused = sqlx::query(sql).execute(&state.db).await.unwrap_err();
        assert!(refused.to_string().contains("permission denied"), "{sql}");
    }
}

/// The other Admins hear of a saved incident log, not of results files.
#[sqlx::test(migrations = "./migrations")]
async fn a_results_file_rings_no_bell(pool: PgPool) {
    let (app, pool, _) = test_app_and_state(pool).await;
    let founder = make_token(uid(ADMIN_USER_ID), "ADMIN");
    let (_, other) = new_admin(&app, &pool, 1, json!("FOUNDING")).await;
    for (report, kind) in [("PROGRAMME_RESULTS", "PDF"), ("INCIDENT_LOG", "JSON")] {
        let body = json!({"report": report, "kind": kind});
        let path = "/api/v1/admin/audit/report-exports";
        let res = post(&app, path, Some(&other), &body).await;
        assert_eq!(res.status(), StatusCode::OK, "{report}");
    }
    let bell = get(&app, "/api/v1/admin/notifications", Some(&founder)).await;
    let bell = json_body(bell).await["data"]["items"].to_string();
    assert!(bell.contains("INCIDENT_LOG_EXPORTED"), "{bell}");
    assert!(!bell.contains("PROGRAMME_RESULTS_EXPORTED"), "{bell}");

    let (_, content) = new_admin(&app, &pool, 2, Value::Null).await;
    let body = json!({"report": "PROGRAMME_RESULTS", "kind": "PDF"});
    let path = "/api/v1/admin/audit/report-exports";
    let res = post(&app, path, Some(&content), &body).await;
    assert_eq!(res.status(), StatusCode::FORBIDDEN);
}

#[sqlx::test(migrations = "./migrations")]
async fn an_admin_is_switched_off_at_once_and_can_be_switched_on_again(pool: PgPool) {
    let (app, pool, state) = test_app_and_state(pool).await;
    let founder = make_token(uid(ADMIN_USER_ID), "ADMIN");
    let (id, token) = new_admin(&app, &pool, 1, json!("FOUNDING")).await;
    let me = "/api/v1/admin/me";
    assert_eq!(get(&app, me, Some(&token)).await.status(), StatusCode::OK);
    assert_eq!(
        admin_login(&app, "admin1@example.test").await,
        StatusCode::OK
    );

    let (status, body) = change(&app, &founder, id, "deactivate").await;
    assert_eq!(status, StatusCode::OK, "{body}");
    assert_eq!(body["data"]["is_active"], false);
    let refused = StatusCode::UNAUTHORIZED;
    assert_eq!(get(&app, me, Some(&token)).await.status(), refused);
    assert_eq!(admin_login(&app, "admin1@example.test").await, refused);
    let (status, _) = change(&app, &founder, id, "deactivate").await;
    assert_eq!(status, StatusCode::CONFLICT, "already switched off");
    let kept: (Option<String>, Option<String>, bool) =
        sqlx::query_as("SELECT email, admin_level, deleted_at IS NULL FROM users WHERE id=$1")
            .bind(id)
            .fetch_one(&pool)
            .await
            .unwrap();
    assert_eq!(kept.0.as_deref(), Some("admin1@example.test"));
    assert_eq!(kept.1.as_deref(), Some("FOUNDING"));
    assert!(kept.2, "nothing is deleted");

    // On again: they sign in anew, the old sign-in stays ended.
    let (status, _) = change(&app, &founder, id, "reactivate").await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(get(&app, me, Some(&token)).await.status(), refused);
    // One code per address each minute: the first sign-in above used this one.
    expire_otp_delivery_cooldown(&state, "admin1@example.test").await;
    assert_eq!(
        admin_login(&app, "admin1@example.test").await,
        StatusCode::OK
    );
    let log: Vec<(String, Option<Uuid>, Option<String>)> = sqlx::query_as(
        "SELECT action, actor_id, reason FROM audit_events \
          WHERE resource_id=$1 AND action LIKE 'ACCOUNT_%ACTIVATED' ORDER BY created_at",
    )
    .bind(id)
    .fetch_all(&pool)
    .await
    .unwrap();
    let actions: Vec<&str> = log.iter().map(|entry| entry.0.as_str()).collect();
    assert_eq!(actions, ["ACCOUNT_DEACTIVATED", "ACCOUNT_REACTIVATED"]);
    for (_, actor, reason) in &log {
        assert_eq!(*actor, Some(uid(ADMIN_USER_ID)));
        assert_eq!(reason.as_deref(), Some("Left the team"));
    }
}

#[sqlx::test(migrations = "./migrations")]
async fn a_patient_is_switched_off_and_the_admin_hears_about_open_bookings(pool: PgPool) {
    let (app, pool) = test_app(pool).await;
    let founder = make_token(uid(ADMIN_USER_ID), "ADMIN");
    let patient = make_token(uid(PATIENT_USER_ID), "PATIENT");
    book_and_confirm(&app, &patient).await;
    sqlx::query(
        "INSERT INTO notification_device_tokens(device_id,user_id,platform,push_token) \
         VALUES(gen_random_uuid(),$1,'ANDROID','switched-off-device')",
    )
    .bind(uid(PATIENT_USER_ID))
    .execute(&pool)
    .await
    .unwrap();

    let (status, body) = change(&app, &founder, uid(PATIENT_USER_ID), "deactivate").await;
    assert_eq!(status, StatusCode::OK, "{body}");
    assert_eq!(body["data"]["open_bookings_count"], 1);
    let mine = "/api/v1/patients/me/appointments";
    let refused = get(&app, mine, Some(&patient)).await.status();
    assert_eq!(refused, StatusCode::UNAUTHORIZED);
    let (phones, bookings): (i64, i64) = sqlx::query_as(
        "SELECT (SELECT count(*) FROM notification_device_tokens WHERE user_id=$1 AND enabled), \
                (SELECT count(*) FROM appointments WHERE status='CONFIRMED')",
    )
    .bind(uid(PATIENT_USER_ID))
    .fetch_one(&pool)
    .await
    .unwrap();
    assert_eq!((phones, bookings), (0, 1), "no messages; the booking stays");

    let (status, _) = change(&app, &founder, uid(PATIENT_USER_ID), "reactivate").await;
    assert_eq!(status, StatusCode::OK);
}

#[sqlx::test(migrations = "./migrations")]
async fn only_the_right_accounts_can_be_switched_off(pool: PgPool) {
    let mut config = test_config();
    config.admin_step_up_required = true;
    let (app, pool) = test_app_with_config(pool, config).await;
    let founder = make_token(uid(ADMIN_USER_ID), "ADMIN");
    for (id, expected) in [
        (uid(ADMIN_USER_ID), StatusCode::CONFLICT),
        (uid(DOCTOR1_USER_ID), StatusCode::CONFLICT),
        (Uuid::new_v4(), StatusCode::NOT_FOUND),
    ] {
        let (status, body) = change(&app, &founder, id, "deactivate").await;
        assert_eq!(status, expected, "{body}");
    }
    let path = format!("/api/v1/admin/accounts/{PATIENT_USER_ID}/deactivate");
    for (reason, password, expected) in [
        ("Abusive messages", "wrong", StatusCode::FORBIDDEN),
        ("  ", SEED_ADMIN_PASSWORD, StatusCode::UNPROCESSABLE_ENTITY),
    ] {
        let body = json!({"reason": reason, "current_password": password});
        let status = post(&app, &path, Some(&founder), &body).await.status();
        assert_eq!(status, expected);
    }
    let switched_off: i64 = sqlx::query_scalar("SELECT count(*) FROM users WHERE NOT is_active")
        .fetch_one(&pool)
        .await
        .unwrap();
    assert_eq!(switched_off, 0);
}

/// Two Founding Admins who switch each other off at the same moment must not
/// leave the service without one.
#[sqlx::test(migrations = "./migrations")]
async fn one_founding_admin_always_remains(pool: PgPool) {
    let (app, pool) = test_app(pool).await;
    let founder = make_token(uid(ADMIN_USER_ID), "ADMIN");
    let (id, second) = new_admin(&app, &pool, 1, json!("FOUNDING")).await;
    let (a, b) = tokio::join!(
        change(&app, &founder, id, "deactivate"),
        change(&app, &second, uid(ADMIN_USER_ID), "deactivate"),
    );
    let done = [a.0, b.0].iter().filter(|s| s.is_success()).count();
    assert_eq!(done, 1, "{a:?} {b:?}");
    let n: i64 = sqlx::query_scalar("SELECT count(*) FROM users WHERE is_active AND role='ADMIN'")
        .fetch_one(&pool)
        .await
        .unwrap();
    assert_eq!(n, 1);
}
