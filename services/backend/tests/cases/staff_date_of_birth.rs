//! The date of birth a Doctor or a Peer Navigator gives at sign-up (product
//! owner, 2026-12-26; migration `20261226000001_staff_date_of_birth`): kept on
//! the account where the app's own database role cannot read it, only for
//! adults, shown to an Admin who opens the record and to nobody else, and gone
//! when the account is erased.

use super::*;
use chrono::{Days, Months, NaiveDate};
use hellodoctor_backend::domain::kenya_time::kenya_today;

const DOCTOR: &str = "/api/v1/auth/doctor/register";
const PEER: &str = "/api/v1/auth/peer/register";

fn email(number: u32) -> String {
    format!("staff.{number}@example.test")
}

/// Signs up with everything the form asks for and `date_of_birth` as given;
/// `None` leaves it out, as versions from before do.
async fn sign_up(
    app: &axum::Router,
    pool: &PgPool,
    route: &str,
    number: u32,
    date_of_birth: Option<Value>,
) -> axum::http::Response<Body> {
    let (types, mut body) = if route == DOCTOR {
        (
            vec![
                "DOCTOR_TERMS",
                "PRIVACY_NOTICE",
                "PROFESSIONAL_VERIFICATION_DECLARATION",
                "TELEMEDICINE_PRACTITIONER_POLICY",
            ],
            serde_json::json!({
                "license_number": format!("SYNTH-KE-{number}"),
                "primary_specialty": "General Practice",
                "experience_years": 3,
                "current_hospital": "Fictional Clinic",
                "qualifications": ["MBChB"],
                "residential_address": "Nairobi"
            }),
        )
    } else {
        (
            vec![
                "PEER_TERMS",
                "PEER_PRIVACY_NOTICE",
                "PEER_CONDUCT_SAFEGUARDING",
            ],
            serde_json::json!({"county": "Kisumu", "organization": "Kisumu Youth Centre"}),
        )
    };
    let documents: Vec<(String, String)> = sqlx::query_as(
        "SELECT document_type::text, version FROM legal_documents \
         WHERE is_current AND document_type::text = ANY($1)",
    )
    .bind(&types)
    .fetch_all(pool)
    .await
    .unwrap();
    assert_eq!(documents.len(), types.len());
    body["accepted_documents"] = documents
        .into_iter()
        .map(|(kind, version)| serde_json::json!({"type": kind, "version": version}))
        .collect();
    body["full_name"] = "Synthetic Staff".into();
    body["email"] = email(number).into();
    body["phone_number"] = format!("+25471{number:07}").into();
    body["password"] = "Str0ng!Passw0rd9".into();
    if let Some(date) = date_of_birth {
        body["date_of_birth"] = date;
    }
    post(app, route, None, &body).await
}

/// The stored date of birth of each account with this address.
async fn stored(pool: &PgPool, number: u32) -> Vec<Option<NaiveDate>> {
    sqlx::query_scalar("SELECT date_of_birth FROM users WHERE email = $1")
        .bind(email(number))
        .fetch_all(pool)
        .await
        .unwrap()
}

#[sqlx::test(migrations = "./migrations")]
async fn it_is_kept_on_the_account_and_out_of_the_apps_reach(pool: PgPool) {
    let (app, pool) = test_app(pool).await;
    for (number, route) in [(1, DOCTOR), (2, PEER)] {
        let created = sign_up(&app, &pool, route, number, Some("1988-04-23".into())).await;
        assert_eq!(created.status(), StatusCode::CREATED, "{route}");
        assert!(!json_body(created).await.to_string().contains("1988-04-23"));
        assert_eq!(
            stored(&pool, number).await,
            [NaiveDate::from_ymd_opt(1988, 4, 23)]
        );
    }
    let (read, change): (bool, bool) = sqlx::query_as(
        "SELECT has_column_privilege('hellodoctor_api','users','date_of_birth','SELECT'), \
                has_column_privilege('hellodoctor_api','users','date_of_birth','UPDATE')",
    )
    .fetch_one(&pool)
    .await
    .unwrap();
    assert!(!read && !change);
}

#[sqlx::test(migrations = "./migrations")]
async fn only_an_admin_who_opens_the_record_sees_it(pool: PgPool) {
    const BORN: &str = "1988-04-23";
    let (app, pool) = test_app(pool).await;
    let admin = make_token(uid(ADMIN_USER_ID), "ADMIN");
    let mut opened = Vec::new();
    for (number, route, key, record) in [
        (1, DOCTOR, "doctor_id", "doctors/{}/dossier"),
        (2, PEER, "peer_id", "peers/{}/history"),
    ] {
        let created = json_body(sign_up(&app, &pool, route, number, Some(BORN.into())).await).await;
        let id = created["data"][key].as_str().unwrap().to_owned();
        opened.push(format!("/api/v1/admin/{}", record.replace("{}", &id)));
    }
    let views = "SELECT count(*) FROM audit_events \
                 WHERE action IN ('DOCTOR_RECORD_VIEWED', 'PEER_NAVIGATOR_HISTORY_VIEWED')";
    for (seen, uri) in opened.iter().enumerate() {
        let shown = get(&app, uri, Some(&admin)).await;
        assert_eq!(shown.status(), StatusCode::OK, "{uri}");
        assert_eq!(json_body(shown).await["data"]["date_of_birth"], BORN);
        let on_record: i64 = sqlx::query_scalar(views).fetch_one(&pool).await.unwrap();
        assert_eq!(on_record, seen as i64 + 1, "{uri}");
    }
    // An account made before the question was asked.
    let older = format!("/api/v1/admin/doctors/{DOCTOR1_PROFILE_ID}/dossier");
    let older = json_body(get(&app, &older, Some(&admin)).await).await;
    assert!(older["data"].as_object().unwrap()["date_of_birth"].is_null());

    // No list carries it, an Admin's or anybody's.
    let approve = opened[1].replace("/history", "/approve");
    let approved = post(&app, &approve, Some(&admin), &serde_json::json!({})).await;
    assert_eq!(approved.status(), StatusCode::OK);
    let patient = make_token(uid(PATIENT_USER_ID), "PATIENT");
    for (token, uri) in [
        (&admin, "/api/v1/admin/doctors"),
        (&admin, "/api/v1/admin/doctors/pending-verification"),
        (&admin, "/api/v1/admin/peers"),
        (&admin, "/api/v1/admin/peer-directory"),
        (&patient, "/api/v1/doctors"),
        (&patient, "/api/v1/peers"),
    ] {
        let list = get(&app, uri, Some(token)).await;
        assert_eq!(list.status(), StatusCode::OK, "{uri}");
        let list = json_body(list).await.to_string();
        assert!(
            !list.contains(BORN) && !list.contains("date_of_birth"),
            "{uri}"
        );
    }
    let doctor = make_token(uid(DOCTOR1_USER_ID), "DOCTOR");
    let peer = token_for_real_role(&pool, "PEER").await;
    for token in [&patient, &doctor, &peer] {
        for uri in &opened {
            let refused = get(&app, uri, Some(token)).await;
            assert_eq!(refused.status(), StatusCode::FORBIDDEN, "{uri}");
        }
    }

    // The database itself answers only an Admin, whatever the handlers do.
    let user: Uuid = sqlx::query_scalar("SELECT id FROM users WHERE email = $1")
        .bind(email(1))
        .fetch_one(&pool)
        .await
        .unwrap();
    for (role, expected) in [
        ("ADMIN", NaiveDate::from_ymd_opt(1988, 4, 23)),
        ("DOCTOR", None),
        ("PEER", None),
        ("PATIENT", None),
        ("", None),
    ] {
        let mut tx = pool.begin().await.unwrap();
        sqlx::query("SET LOCAL ROLE hellodoctor_api")
            .execute(&mut *tx)
            .await
            .unwrap();
        sqlx::query("SELECT set_config('app.current_role', $1, true)")
            .bind(role)
            .execute(&mut *tx)
            .await
            .unwrap();
        let answer: Option<NaiveDate> =
            sqlx::query_scalar("SELECT fn_admin_staff_date_of_birth($1)")
                .bind(user)
                .fetch_one(&mut *tx)
                .await
                .unwrap();
        assert_eq!(answer, expected, "{role:?}");
        let direct = sqlx::query("SELECT date_of_birth FROM users")
            .execute(&mut *tx)
            .await
            .unwrap_err();
        assert!(direct.to_string().contains("permission denied"), "{role:?}");
    }
    let (outsiders, forced): (bool, bool) = sqlx::query_as(
        "SELECT has_function_privilege('hellodoctor_system_worker', \
                    'fn_admin_staff_date_of_birth(uuid)', 'EXECUTE'), \
                relrowsecurity AND relforcerowsecurity FROM pg_class WHERE oid = 'users'::regclass",
    )
    .fetch_one(&pool)
    .await
    .unwrap();
    assert!(!outsiders && forced);
}

#[sqlx::test(migrations = "./migrations")]
async fn whoever_is_not_an_adult_gets_no_account(pool: PgPool) {
    let (app, pool) = test_app(pool).await;
    let today = kenya_today(chrono::Utc::now());
    let eighteen_today = today - Months::new(18 * 12);
    for (number, route) in [(1, DOCTOR), (2, PEER)] {
        for date in [
            eighteen_today + Days::new(1),
            today,
            today + Days::new(1),
            NaiveDate::from_ymd_opt(1890, 1, 1).unwrap(),
        ] {
            let refused = sign_up(&app, &pool, route, number, Some(date.to_string().into())).await;
            assert_eq!(
                refused.status(),
                StatusCode::UNPROCESSABLE_ENTITY,
                "{route} {date}"
            );
            assert!(json_body(refused)
                .await
                .to_string()
                .contains("at least 18 years old"));
        }
        let refused = sign_up(&app, &pool, route, number, Some("23/04/1988".into())).await;
        assert_eq!(refused.status(), StatusCode::UNPROCESSABLE_ENTITY);
        assert!(stored(&pool, number).await.is_empty(), "{route}");

        // Nothing was used up by the refusals, and 18 today is old enough.
        let date = Some(eighteen_today.to_string().into());
        let created = sign_up(&app, &pool, route, number, date).await;
        assert_eq!(created.status(), StatusCode::CREATED, "{route}");
        assert_eq!(stored(&pool, number).await, [Some(eighteen_today)]);
    }
}

#[sqlx::test(migrations = "./migrations")]
async fn versions_that_do_not_ask_still_sign_up(pool: PgPool) {
    let (app, pool) = test_app(pool).await;
    for (number, route, date) in [
        (1, DOCTOR, None),
        (2, PEER, None),
        (3, DOCTOR, Some(Value::Null)),
        (4, PEER, Some(Value::Null)),
    ] {
        let created = sign_up(&app, &pool, route, number, date).await;
        assert_eq!(created.status(), StatusCode::CREATED, "{number}");
        assert_eq!(stored(&pool, number).await, [None], "{number}");
    }
}

#[sqlx::test(migrations = "./migrations")]
async fn the_database_takes_it_only_for_adult_staff_and_erasure_clears_it(pool: PgPool) {
    let (app, pool) = test_app(pool).await;
    let too_young = (chrono::Utc::now() - chrono::Duration::days(17 * 365)).date_naive();
    let day = |year, month, day| NaiveDate::from_ymd_opt(year, month, day).unwrap();
    let set = |user: &'static str, date: NaiveDate| {
        sqlx::query("UPDATE users SET date_of_birth = $2 WHERE id = $1")
            .bind(uid(user))
            .bind(date)
            .execute(&pool)
    };
    for (user, date) in [
        (PATIENT_USER_ID, day(1988, 4, 23)),
        (ADMIN_USER_ID, day(1988, 4, 23)),
        (DOCTOR1_USER_ID, day(1899, 12, 31)),
        (DOCTOR1_USER_ID, too_young),
    ] {
        let refused = set(user, date).await.unwrap_err();
        assert!(refused.to_string().contains("users_date_of_birth_staff"));
    }
    set(DOCTOR1_USER_ID, day(1988, 4, 23)).await.unwrap();

    let admin = make_token(uid(ADMIN_USER_ID), "ADMIN");
    let erased = post(
        &app,
        &format!("/api/v1/admin/doctors/{DOCTOR1_PROFILE_ID}/data-rights/erase"),
        Some(&admin),
        &serde_json::json!({"reason": "Doctor submitted a verified §40 erasure request."}),
    )
    .await;
    assert_eq!(erased.status(), StatusCode::OK);
    let left: Option<NaiveDate> =
        sqlx::query_scalar("SELECT date_of_birth FROM users WHERE id = $1")
            .bind(uid(DOCTOR1_USER_ID))
            .fetch_one(&pool)
            .await
            .unwrap();
    assert_eq!(left, None);
}

/// Undoing the migration works until a date of birth would be lost.
#[sqlx::test(migrations = "./migrations")]
async fn the_migration_can_be_undone_until_one_is_stored(pool: PgPool) {
    const BEFORE: i64 = 20261224000002;
    let (app, pool) = test_app(pool).await;
    let migrator = &hellodoctor_backend::migration_status::MIGRATOR;
    migrator.undo(&pool, BEFORE).await.unwrap();
    let there: bool = sqlx::query_scalar(
        "SELECT EXISTS(SELECT 1 FROM information_schema.columns \
         WHERE table_schema = 'public' AND table_name = 'users' AND column_name = 'date_of_birth')",
    )
    .fetch_one(&pool)
    .await
    .unwrap();
    assert!(!there);

    migrator.run(&pool).await.unwrap();
    let created = sign_up(&app, &pool, PEER, 1, Some("1988-04-23".into())).await;
    assert_eq!(created.status(), StatusCode::CREATED);
    assert!(migrator.undo(&pool, BEFORE).await.is_err());
    assert_eq!(
        stored(&pool, 1).await,
        [NaiveDate::from_ymd_opt(1988, 4, 23)]
    );
}
