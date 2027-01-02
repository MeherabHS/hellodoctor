//! The signed-in Admin's own profile page (2026-11-22): `GET /admin/me`, their
//! name and title (`PATCH /admin/me/details`, 2027-01-02), the
//! Admin profile photo (`/admin/me/photo`), and changing the password with
//! the shared `POST /auth/change-password`.
use super::*;
use serde_json::json;

fn admin_token() -> String {
    make_token(uid(ADMIN_USER_ID), "ADMIN")
}

async fn body_of(res: axum::http::Response<Body>) -> (StatusCode, Value) {
    let status = res.status();
    (status, json_body(res).await)
}

#[sqlx::test(migrations = "./migrations")]
async fn admin_sees_own_account_details_without_the_full_phone_number(pool: PgPool) {
    let (app, _pool) = test_app(pool).await;
    let (status, body) = body_of(get(&app, "/api/v1/admin/me", Some(&admin_token())).await).await;
    assert_eq!(status, StatusCode::OK, "{body}");
    assert_eq!(body["data"]["email"], SEED_ADMIN_EMAIL);
    let phone = body["data"]["phone"].as_str().unwrap();
    assert!(
        phone.starts_with("•••• ") && phone.chars().count() <= 8,
        "{phone}"
    );
    assert_eq!(body["data"]["has_photo"], false);
}

#[sqlx::test(migrations = "./migrations")]
async fn admin_photo_upload_read_replace_and_remove(pool: PgPool) {
    let (app, pool) = test_app(pool).await;
    let token = admin_token();

    let (status, _) = body_of(get(&app, "/api/v1/admin/me/photo", Some(&token)).await).await;
    assert_eq!(
        status,
        StatusCode::NOT_FOUND,
        "no photo before the first upload"
    );

    let upload = json!({"mime_type": "image/jpeg", "base64_content": minimal_jpeg_base64()});
    let (status, body) =
        body_of(post(&app, "/api/v1/admin/me/photo", Some(&token), &upload).await).await;
    assert_eq!(status, StatusCode::OK, "{body}");

    let (status, body) = body_of(get(&app, "/api/v1/admin/me/photo", Some(&token)).await).await;
    assert_eq!(status, StatusCode::OK, "{body}");
    assert_eq!(body["data"]["mime_type"], "image/jpeg");
    let bytes = STANDARD
        .decode(body["data"]["base64_content"].as_str().unwrap())
        .unwrap();
    assert!(bytes.len() <= 40 * 1024);
    assert!(image::load_from_memory(&bytes).is_ok());
    let (_, me) = body_of(get(&app, "/api/v1/admin/me", Some(&token)).await).await;
    assert_eq!(me["data"]["has_photo"], true);

    // Replacing keeps exactly one row.
    let (status, _) =
        body_of(post(&app, "/api/v1/admin/me/photo", Some(&token), &upload).await).await;
    assert_eq!(status, StatusCode::OK);
    let rows: i64 = sqlx::query_scalar("SELECT count(*) FROM admin_profile_pictures")
        .fetch_one(&pool)
        .await
        .unwrap();
    assert_eq!(rows, 1);

    let (status, _) = body_of(delete(&app, "/api/v1/admin/me/photo", Some(&token)).await).await;
    assert_eq!(status, StatusCode::OK);
    let (status, _) = body_of(get(&app, "/api/v1/admin/me/photo", Some(&token)).await).await;
    assert_eq!(status, StatusCode::NOT_FOUND);
    let (_, me) = body_of(get(&app, "/api/v1/admin/me", Some(&token)).await).await;
    assert_eq!(me["data"]["has_photo"], false);

    // Every change is in the Activity Log; removing nothing is no change.
    let again = delete(&app, "/api/v1/admin/me/photo", Some(&token)).await;
    assert_eq!(again.status(), StatusCode::OK);
    let team = "/api/v1/admin/activity?area=team";
    let (_, log) = body_of(get(&app, team, Some(&token)).await).await;
    let items = log["data"]["items"].as_array().unwrap();
    let actions: Vec<_> = items.iter().map(|i| &i["action"]).collect();
    let (changed, removed) = ("ADMIN_PHOTO_CHANGED", "ADMIN_PHOTO_REMOVED");
    assert_eq!(actions, [removed, changed, changed]);
}

async fn set_details(app: &axum::Router, token: Option<&str>, details: &Value) -> StatusCode {
    let path = "/api/v1/admin/me/details";
    let res = send(app, "PATCH", path, token, Some(details), None).await;
    res.status()
}

/// The name goes on every PDF the Admin saves, and both are in the Admin Team.
#[sqlx::test(migrations = "./migrations")]
async fn an_admin_writes_their_own_name_and_title(pool: PgPool) {
    let (app, pool) = test_app(pool).await;
    let token = admin_token();
    let (_, me) = body_of(get(&app, "/api/v1/admin/me", Some(&token)).await).await;
    assert_eq!(me["data"]["full_name"], Value::Null);
    assert_eq!(me["data"]["title"], Value::Null);

    let written = json!({"full_name": "  Achieng   Ng'ang'a ", "title": "TECHNOLOGY_MANAGER"});
    // Sent again after a lost answer: the same, and still one line in the log.
    for _ in 0..2 {
        let status = set_details(&app, Some(&token), &written).await;
        assert_eq!(status, StatusCode::OK);
    }
    let (_, me) = body_of(get(&app, "/api/v1/admin/me", Some(&token)).await).await;
    assert_eq!(me["data"]["full_name"], "Achieng Ng'ang'a");
    assert_eq!(me["data"]["title"], "TECHNOLOGY_MANAGER");
    assert_eq!(me["data"]["level"], "FOUNDING");
    let (_, team) = body_of(get(&app, "/api/v1/admin/team", Some(&token)).await).await;
    let you = &team["data"]["admins"][0];
    assert_eq!(you["full_name"], "Achieng Ng'ang'a");
    assert_eq!(you["title"], "TECHNOLOGY_MANAGER");

    let without_title = json!({"full_name": "Achieng Ng'ang'a", "title": null});
    let status = set_details(&app, Some(&token), &without_title).await;
    assert_eq!(status, StatusCode::OK);
    let (_, me) = body_of(get(&app, "/api/v1/admin/me", Some(&token)).await).await;
    assert_eq!(me["data"]["title"], Value::Null);

    let sql = "SELECT before_data, after_data FROM audit_events \
               WHERE action='ADMIN_DETAILS_CHANGED' ORDER BY created_at";
    let log: Vec<(Value, Value)> = sqlx::query_as(sql).fetch_all(&pool).await.unwrap();
    assert_eq!(log.len(), 2, "{log:?}");
    assert_eq!(log[0].0["full_name"], Value::Null);
    assert_eq!(log[0].1["title"], "TECHNOLOGY_MANAGER");
    assert_eq!(log[1].0["title"], "TECHNOLOGY_MANAGER");
    let area = "/api/v1/admin/activity?area=team";
    let (_, log) = body_of(get(&app, area, Some(&token)).await).await;
    assert_eq!(log["data"]["items"].as_array().unwrap().len(), 2);
}

#[sqlx::test(migrations = "./migrations")]
async fn a_name_or_title_that_is_none_is_refused(pool: PgPool) {
    let (app, pool) = test_app(pool).await;
    let token = admin_token();
    for wrong in [
        json!({"full_name": "coolboy76"}),
        json!({"full_name": "7amina"}),
        json!({"full_name": "   "}),
        json!({"full_name": "<b>Amina</b>"}),
        json!({"full_name": "A".repeat(101)}),
        json!({"full_name": "Amina", "title": "CEO"}),
        json!({"full_name": "Amina", "level": "FOUNDING"}),
        json!({"title": "IT_ADMIN"}),
    ] {
        let status = set_details(&app, Some(&token), &wrong).await;
        assert_eq!(status, StatusCode::UNPROCESSABLE_ENTITY, "{wrong}");
    }
    let right = json!({"full_name": "Amina Otieno", "title": "IT_ADMIN"});
    let status = set_details(&app, None, &right).await;
    assert_eq!(status, StatusCode::UNAUTHORIZED);
    for (user, role) in [(PATIENT_USER_ID, "PATIENT"), (DOCTOR1_USER_ID, "DOCTOR")] {
        let other = make_token(uid(user), role);
        let status = set_details(&app, Some(&other), &right).await;
        assert_eq!(status, StatusCode::FORBIDDEN, "{role}");
    }

    // A Content Admin has a name, and no title.
    sqlx::query("UPDATE users SET admin_level='CONTENT' WHERE id=$1")
        .bind(uid(ADMIN_USER_ID))
        .execute(&pool)
        .await
        .unwrap();
    let status = set_details(&app, Some(&token), &right).await;
    assert_eq!(status, StatusCode::FORBIDDEN);
    let name = json!({"full_name": "Amina Otieno", "title": null});
    let status = set_details(&app, Some(&token), &name).await;
    assert_eq!(status, StatusCode::OK);
    let sql = "SELECT admin_name, admin_title FROM users WHERE admin_name IS NOT NULL";
    let kept: Vec<(String, Option<String>)> = sqlx::query_as(sql).fetch_all(&pool).await.unwrap();
    assert_eq!(kept, [("Amina Otieno".to_string(), None)]);

    // The database itself keeps them to Admins.
    for column in ["admin_name='Amina'", "admin_title='IT_ADMIN'"] {
        let sql = format!("UPDATE users SET {column} WHERE role='PATIENT'");
        assert!(sqlx::query(&sql).execute(&pool).await.is_err(), "{column}");
    }
}

#[sqlx::test(migrations = "./migrations")]
async fn admin_photo_rejects_non_images(pool: PgPool) {
    let (app, _pool) = test_app(pool).await;
    let pdf = STANDARD.encode(b"%PDF-1.4\n%%EOF");
    let (status, _) = body_of(
        post(
            &app,
            "/api/v1/admin/me/photo",
            Some(&admin_token()),
            &json!({"mime_type": "application/pdf", "base64_content": pdf}),
        )
        .await,
    )
    .await;
    assert_eq!(status, StatusCode::UNPROCESSABLE_ENTITY);
}

#[sqlx::test(migrations = "./migrations")]
async fn only_admins_reach_the_admin_profile(pool: PgPool) {
    let (app, _pool) = test_app(pool).await;
    let patient = make_token(uid(PATIENT_USER_ID), "PATIENT");
    let doctor = make_token(uid(DOCTOR1_USER_ID), "DOCTOR");
    for token in [&patient, &doctor] {
        for path in ["/api/v1/admin/me", "/api/v1/admin/me/photo"] {
            let status = get(&app, path, Some(token)).await.status();
            assert_eq!(status, StatusCode::FORBIDDEN, "{path}");
        }
    }
    assert_eq!(
        get(&app, "/api/v1/admin/me", None).await.status(),
        StatusCode::UNAUTHORIZED
    );
}

#[sqlx::test(migrations = "./migrations")]
async fn admin_can_change_own_password(pool: PgPool) {
    let (app, _pool) = test_app(pool).await;
    let token = admin_token();
    let (status, body) = body_of(
        post(
            &app,
            "/api/v1/auth/change-password",
            Some(&token),
            &json!({"current_password": "not-the-password", "new_password": "Str0ng!NewPassw0rd"}),
        )
        .await,
    )
    .await;
    // 403, never 401: a 401 would make the Admin Web proxy sign the Admin out.
    assert_eq!(status, StatusCode::FORBIDDEN, "{body}");

    let (status, body) = body_of(
        post(
            &app,
            "/api/v1/auth/change-password",
            Some(&token),
            &json!({"current_password": SEED_ADMIN_PASSWORD, "new_password": "Str0ng!NewPassw0rd"}),
        )
        .await,
    )
    .await;
    assert_eq!(status, StatusCode::OK, "{body}");
}

/// The nightly dump's status card: admin-only, and "not configured" until
/// the VM mounts the status directory (BACKUP_STATUS_DIR is unset in tests).
#[sqlx::test(migrations = "./migrations")]
async fn backup_status_is_admin_only_and_reports_not_configured(pool: PgPool) {
    let (app, _pool) = test_app(pool).await;
    let (status, body) = body_of(
        get(
            &app,
            "/api/v1/admin/system/backup-status",
            Some(&admin_token()),
        )
        .await,
    )
    .await;
    assert_eq!(status, StatusCode::OK, "{body}");
    assert_eq!(body["data"]["state"], "NOT_CONFIGURED");
    assert_eq!(body["data"]["overdue_after_hours"], 26);
    let doctor = make_token(uid(DOCTOR1_USER_ID), "DOCTOR");
    assert_eq!(
        get(&app, "/api/v1/admin/system/backup-status", Some(&doctor))
            .await
            .status(),
        StatusCode::FORBIDDEN
    );
}
