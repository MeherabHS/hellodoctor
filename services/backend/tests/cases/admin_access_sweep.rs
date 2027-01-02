//! Admin privilege sweep (product owner, 2026-11-14): nobody gets Admin access
//! by editing a link, a token or a role claim.
//!
//! The route list is read from `src/api/router.rs` at compile time, so every
//! `/admin/...` route added later is covered automatically.
use super::*;
use serde_json::json;

const ROUTER_SOURCE: &str = include_str!("../../src/api/router.rs");

/// Every distinct `/admin/...` path in the router.
fn admin_paths() -> Vec<String> {
    paths_in(ROUTER_SOURCE, "/admin/")
}

/// Every distinct path in this part of the router that starts with `prefix`,
/// with path parameters filled in (random ids, so nothing real is targeted).
fn paths_in(source: &str, prefix: &str) -> Vec<String> {
    let mut paths: Vec<String> = source
        .split('"')
        .filter(|s| s.starts_with(prefix))
        .map(|p| {
            p.split('/')
                .map(|seg| match seg {
                    ":action" => "publish".to_string(),
                    ":revision" => "1".to_string(),
                    s if s.starts_with(':') => Uuid::new_v4().to_string(),
                    s => s.to_string(),
                })
                .collect::<Vec<_>>()
                .join("/")
        })
        .map(|p| format!("/api/v1{p}"))
        .collect();
    paths.sort();
    paths.dedup();
    paths
}

/// The server's own throughput limits (an in-process token bucket per lane)
/// answer 429 when ~650 requests arrive back to back. Wait and retry like a
/// client would, so the final status is the authorisation decision itself.
pub(super) async fn settled<F, Fut>(send: F) -> StatusCode
where
    F: Fn() -> Fut,
    Fut: std::future::Future<Output = axum::http::Response<Body>>,
{
    settled_answer(send).await.status()
}

/// Like [`settled`], with the whole answer.
async fn settled_answer<F, Fut>(send: F) -> axum::http::Response<Body>
where
    F: Fn() -> Fut,
    Fut: std::future::Future<Output = axum::http::Response<Body>>,
{
    for _ in 0..10 {
        let answer = send().await;
        let status = answer.status();
        if status != StatusCode::TOO_MANY_REQUESTS && status != StatusCode::SERVICE_UNAVAILABLE {
            return answer;
        }
        tokio::time::sleep(std::time::Duration::from_millis(1100)).await;
    }
    send().await
}

pub(super) async fn clear_rate_limits(redis: &deadpool_redis::Pool) {
    let mut conn = redis.get().await.unwrap();
    let _: i64 = deadpool_redis::redis::cmd("EVAL")
        .arg("local n=0 for _,k in ipairs(redis.call('KEYS','ratelimit:*')) do redis.call('DEL',k) n=n+1 end return n")
        .arg(0)
        .query_async(&mut conn)
        .await
        .unwrap();
}

/// A Content Admin (product owner, 2026-12-28) reads the number cards and the
/// content, and nothing else on any route that needs a signed-in person.
#[sqlx::test(migrations = "./migrations")]
async fn a_content_admin_reads_only_the_numbers_and_the_content(pool: PgPool) {
    let mut config = test_config();
    config.global_ip_rate_limit_per_min = 100_000;
    let redis = deadpool_redis::Config::from_url(&config.redis_url)
        .create_pool(Some(deadpool_redis::Runtime::Tokio1))
        .unwrap();
    let (app, pool) = test_app_with_config(pool, config).await;
    let admin = make_token(uid(ADMIN_USER_ID), "ADMIN");
    let content = [
        "articles",
        "article-categories",
        "facilities",
        "facility-services",
        "me/",
    ];
    let open = |path: &str| {
        let path = path.trim_start_matches("/api/v1/admin/");
        ["overview", "programme-results", "me"].contains(&path)
            || content.iter().any(|start| path.starts_with(start))
    };

    let mut founding = Vec::new();
    for path in admin_paths() {
        clear_rate_limits(&redis).await;
        let status = settled(|| get(&app, &path, Some(&admin))).await;
        if status.is_success() {
            founding.push(path);
        }
    }
    assert!(founding.len() >= 20, "a Founding Admin reads {founding:?}");

    // The same person and the same access token, from the next request.
    sqlx::query("UPDATE users SET admin_level='CONTENT' WHERE id=$1")
        .bind(uid(ADMIN_USER_ID))
        .execute(&pool)
        .await
        .unwrap();
    for path in &founding {
        clear_rate_limits(&redis).await;
        let status = settled(|| get(&app, path, Some(&admin))).await;
        if open(path) {
            assert!(status.is_success(), "{path} returned {status}");
        } else {
            assert_eq!(status, StatusCode::FORBIDDEN, "{path}");
        }
    }
    let start = ROUTER_SOURCE.find("fn protected_routes()").unwrap();
    let every_path = paths_in(&ROUTER_SOURCE[start..], "/");
    assert!(every_path.len() >= 120, "found {}", every_path.len());
    for path in every_path.iter().filter(|path| !open(path)) {
        clear_rate_limits(&redis).await;
        let empty = json!({});
        for status in [
            settled(|| get(&app, path, Some(&admin))).await,
            settled(|| post(&app, path, Some(&admin), &empty)).await,
        ] {
            assert!(status.is_client_error(), "{path} returned {status}");
        }
    }
    let me = settled(|| get(&app, "/api/v1/admin/me", Some(&admin))).await;
    assert_eq!(me, StatusCode::OK, "still signed in at the end");
}

/// Admin never sees medical details or where a file is kept, whatever the
/// database holds. A route added later is covered by itself.
#[sqlx::test(migrations = "./migrations")]
async fn no_admin_answer_holds_medical_fields_or_storage_names(pool: PgPool) {
    let mut config = test_config();
    config.global_ip_rate_limit_per_min = 100_000;
    let redis = deadpool_redis::Config::from_url(&config.redis_url)
        .create_pool(Some(deadpool_redis::Runtime::Tokio1))
        .unwrap();
    let (app, pool) = test_app_with_config(pool, config).await;
    let admin = make_token(uid(ADMIN_USER_ID), "ADMIN");
    let patient = make_token(uid(PATIENT_USER_ID), "PATIENT");
    book_and_confirm(&app, &patient).await;
    sqlx::query("UPDATE patient_profiles SET blood_group='AB-', weight_kg=61.5")
        .execute(&pool)
        .await
        .unwrap();
    let mut paths = admin_paths();
    for kind in ["patient", "doctor"] {
        let query = format!("SELECT id FROM {kind}_profiles");
        let ids: Vec<Uuid> = sqlx::query_scalar(&query).fetch_all(&pool).await.unwrap();
        for id in ids {
            paths.push(format!("/api/v1/admin/{kind}s/{id}/dossier"));
        }
    }

    let (mut read, mut dossiers) = (0, 0);
    for path in &paths {
        clear_rate_limits(&redis).await;
        let answer = settled_answer(|| get(&app, path, Some(&admin))).await;
        if !answer.status().is_success() {
            continue;
        }
        read += 1;
        dossiers += usize::from(path.ends_with("/dossier"));
        let bytes = answer.into_body().collect().await.unwrap().to_bytes();
        let text = String::from_utf8_lossy(&bytes);
        for word in [
            "blood_group",
            "weight_kg",
            "\"AB-\"",
            "object_key",
            "object_bucket",
            "password_hash",
        ] {
            assert!(!text.contains(word), "{path} holds {word}");
        }
    }
    assert!(read >= 20, "read {read} answers");
    assert!(dossiers >= 2, "read {dossiers} dossiers");
}

#[sqlx::test(migrations = "./migrations")]
async fn non_admins_are_refused_on_every_admin_route(pool: PgPool) {
    // Rate limits (per IP and per account) would start answering 429 long
    // before ~650 requests finish, hiding whether authorisation itself holds.
    // The IP ceiling is raised and the counters in this test's own Redis are
    // cleared after each route, so every route is checked for real.
    let mut config = test_config();
    config.global_ip_rate_limit_per_min = 100_000;
    let redis = deadpool_redis::Config::from_url(&config.redis_url)
        .create_pool(Some(deadpool_redis::Runtime::Tokio1))
        .unwrap();
    let (app, _pool) = test_app_with_config(pool, config).await;
    let paths = admin_paths();
    assert!(
        paths.len() >= 60,
        "router parsing found {} admin routes",
        paths.len()
    );
    let patient = make_token(uid(PATIENT_USER_ID), "PATIENT");
    let doctor = make_token(uid(DOCTOR1_USER_ID), "DOCTOR");
    for path in &paths {
        clear_rate_limits(&redis).await;
        for (who, token) in [
            ("patient", Some(patient.as_str())),
            ("doctor", Some(doctor.as_str())),
            ("anonymous", None),
            ("garbage token", Some("not.a.jwt")),
        ] {
            let g = settled(|| get(&app, path, token)).await;
            let empty = json!({});
            let p = settled(|| post(&app, path, token, &empty)).await;
            for (method, status) in [("GET", g), ("POST", p)] {
                assert!(
                    matches!(
                        status,
                        StatusCode::UNAUTHORIZED
                            | StatusCode::FORBIDDEN
                            | StatusCode::NOT_FOUND
                            | StatusCode::METHOD_NOT_ALLOWED
                            | StatusCode::BAD_REQUEST
                            | StatusCode::UNPROCESSABLE_ENTITY
                            | StatusCode::UNSUPPORTED_MEDIA_TYPE
                    ),
                    "{who} {method} {path} returned {status}"
                );
                if token.is_none() || token == Some("not.a.jwt") {
                    assert!(
                        matches!(
                            status,
                            StatusCode::UNAUTHORIZED | StatusCode::METHOD_NOT_ALLOWED
                        ),
                        "{who} {method} {path} reached past authentication ({status})"
                    );
                }
            }
        }
    }
}

#[sqlx::test(migrations = "./migrations")]
async fn forged_admin_role_claim_is_rejected_and_audited(pool: PgPool) {
    let (app, pool) = test_app(pool).await;
    // A correctly signed token for a patient account that claims ADMIN: the
    // backend re-reads the real role from the database and refuses.
    let forged = make_token(uid(PATIENT_USER_ID), "ADMIN");
    for path in [
        "/api/v1/admin/team",
        "/api/v1/admin/patients",
        "/api/v1/admin/patient-directory",
        "/api/v1/admin/doctor-directory",
        "/api/v1/admin/peer-directory/page",
        "/api/v1/admin/activity",
    ] {
        assert_eq!(
            get(&app, path, Some(&forged)).await.status(),
            StatusCode::UNAUTHORIZED,
            "{path}"
        );
    }
    let res = post(
        &app,
        "/api/v1/admin/team/invitations",
        Some(&forged),
        &json!({"email": "x@example.test"}),
    )
    .await;
    assert_eq!(res.status(), StatusCode::UNAUTHORIZED);
    let invitations: i64 = sqlx::query_scalar("SELECT count(*) FROM admin_invitations")
        .fetch_one(&pool)
        .await
        .unwrap();
    assert_eq!(invitations, 0, "nothing was created");
    let mismatches: i64 = sqlx::query_scalar(
        "SELECT count(*) FROM audit_events WHERE action='AUTH_ROLE_MISMATCH' AND actor_id=$1 AND result='DENIED'",
    )
    .bind(uid(PATIENT_USER_ID))
    .fetch_one(&pool)
    .await
    .unwrap();
    assert!(
        mismatches >= 1,
        "the forgery attempt is recorded in the audit trail"
    );

    // A doctor token claiming ADMIN is refused the same way.
    let forged_doctor = make_token(uid(DOCTOR1_USER_ID), "ADMIN");
    assert_eq!(
        get(&app, "/api/v1/admin/team", Some(&forged_doctor))
            .await
            .status(),
        StatusCode::UNAUTHORIZED
    );
}

#[sqlx::test(migrations = "./migrations")]
async fn deactivated_or_deleted_admin_loses_access_immediately(pool: PgPool) {
    let (app, pool) = test_app(pool).await;
    let admin = make_token(uid(ADMIN_USER_ID), "ADMIN");
    assert_eq!(
        get(&app, "/api/v1/admin/team", Some(&admin)).await.status(),
        StatusCode::OK
    );

    sqlx::query("UPDATE users SET is_active=false WHERE id=$1")
        .bind(uid(ADMIN_USER_ID))
        .execute(&pool)
        .await
        .unwrap();
    assert_eq!(
        get(&app, "/api/v1/admin/team", Some(&admin)).await.status(),
        StatusCode::UNAUTHORIZED,
        "a still-valid token stops working once the account is deactivated"
    );
    sqlx::query("UPDATE users SET is_active=true, deleted_at=NOW() WHERE id=$1")
        .bind(uid(ADMIN_USER_ID))
        .execute(&pool)
        .await
        .unwrap();
    assert_eq!(
        get(&app, "/api/v1/admin/team", Some(&admin)).await.status(),
        StatusCode::UNAUTHORIZED
    );
}

#[sqlx::test(migrations = "./migrations")]
async fn revoked_admin_session_cannot_be_reused(pool: PgPool) {
    let (app, pool) = test_app(pool).await;
    let admin = make_token(uid(ADMIN_USER_ID), "ADMIN");
    assert_eq!(
        get(&app, "/api/v1/admin/team", Some(&admin)).await.status(),
        StatusCode::OK
    );
    sqlx::query("UPDATE auth_sessions SET revoked_at=NOW() WHERE user_id=$1")
        .bind(uid(ADMIN_USER_ID))
        .execute(&pool)
        .await
        .unwrap();
    assert_eq!(
        get(&app, "/api/v1/admin/team", Some(&admin)).await.status(),
        StatusCode::UNAUTHORIZED,
        "signing out (or a password reset) ends every copy of the token"
    );
}

#[sqlx::test(migrations = "./migrations")]
async fn api_responses_are_never_cacheable_by_shared_caches(pool: PgPool) {
    let (app, _pool) = test_app(pool).await;
    let admin = make_token(uid(ADMIN_USER_ID), "ADMIN");
    for res in [
        get(&app, "/api/v1/admin/team", Some(&admin)).await,
        get(&app, "/api/v1/admin/team", None).await,
        get(
            &app,
            "/api/v1/facilities",
            Some(&make_token(uid(PATIENT_USER_ID), "PATIENT")),
        )
        .await,
    ] {
        assert_eq!(
            res.headers()
                .get(axum::http::header::CACHE_CONTROL)
                .and_then(|v| v.to_str().ok()),
            Some("no-store"),
            "status {}",
            res.status()
        );
    }
}
