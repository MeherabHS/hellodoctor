//! Runtime security acceptance using the parent suite's disposable capability
//! pools and real Redis. No provider calls or production authentication bypass.
use super::without_redis::state_without_redis;
use super::*;
use axum::http::{HeaderMap, Method, Uri};
use hellodoctor_backend::crypto;
use hellodoctor_backend::error::{AppError, Refusal};
use hellodoctor_backend::repository::session_repo;
use hellodoctor_backend::services::auth_service::{device_proof, AuthService};
use hmac::{Hmac, Mac};
use sha2::{Digest, Sha256};

const SYNTHETIC_OTP: &str = "123456";
const SYNTHETIC_WEB_AUTH_ASSERTION_SECRET: &str =
    "test-web-auth-assertion-secret-dev-only-not-real";
// Public jsonwebtoken ECDSA fixture, never an installation/production key.
const SYNTHETIC_EC_KEY: &str = "-----BEGIN PRIVATE KEY-----\nMIGHAgEAMBMGByqGSM49AgEGCCqGSM49AwEHBG0wawIBAQQgWTFfCGljY6aw3Hrt\nkHmPRiazukxPLb6ilpRAewjW8nihRANCAATDskChT+Altkm9X7MI69T3IUmrQU0L\n950IxEzvw/x5BMEINRMrXLBJhqzO9Bm+d6JbqA21YQmd1Kt4RzLJR1W+\n-----END PRIVATE KEY-----";
const KEY_X: &str = "w7JAoU_gJbZJvV-zCOvU9yFJq0FNC_edCMRM78P8eQQ";
const KEY_Y: &str = "wQg1EytcsEmGrM70Gb53oluoDbVhCZ3Uq3hHMslHVb4";

struct EnvVarOverride {
    key: &'static str,
    previous: Option<std::ffi::OsString>,
}

impl EnvVarOverride {
    fn set(key: &'static str, value: &str) -> Self {
        let previous = std::env::var_os(key);
        std::env::set_var(key, value);
        Self { key, previous }
    }
}

impl Drop for EnvVarOverride {
    fn drop(&mut self) {
        match self.previous.take() {
            Some(value) => std::env::set_var(self.key, value),
            None => std::env::remove_var(self.key),
        }
    }
}

async fn strict_admin_state(pool: PgPool) -> (PgPool, AppState) {
    let (_, pool, mut state) = test_app_and_state(pool).await;
    let mut config = (*state.config).clone();
    config.environment = "test".into();
    config.dev_auth_otp_enabled = false;
    state.config = Arc::new(config);
    (pool, state)
}

async fn admin_challenge(pool: &PgPool) -> String {
    let token = Uuid::new_v4().to_string();
    session_repo::insert_pending_challenge(
        pool,
        &token,
        UserId::from(uid(ADMIN_USER_ID)),
        &crypto::hash_code(SYNTHETIC_OTP),
        Utc::now() + Duration::minutes(5),
    )
    .await
    .unwrap();
    token
}

async fn admin_session_count(pool: &PgPool) -> i64 {
    sqlx::query_scalar("SELECT COUNT(*) FROM auth_sessions WHERE user_id=$1")
        .bind(uid(ADMIN_USER_ID))
        .fetch_one(pool)
        .await
        .unwrap()
}

/// Admin's own single-challenge OTP verification (wrong code, expired
/// challenge, attempt-count exhaustion, account/IP jail) is the exact same
/// code path `doctor_verify_otp_with_device` runs and is already covered by
/// that shared logic's own tests — nothing admin-specific remains to test
/// here now that the TOTP second factor (and the `mfa_credentials` row-lock
/// it serialized concurrent attempts through) is gone. `admin_challenge`,
/// `admin_session_count`, and `strict_admin_state` are kept for reuse by
/// `admin_web_hmac_http_exact_body_and_real_redis_nonce_replay` below.
#[sqlx::test(migrations = "./migrations")]
async fn admin_otp_verification_issues_exactly_one_session(pool: PgPool) {
    let (pool, state) = strict_admin_state(pool).await;
    let before = admin_session_count(&pool).await;
    let challenge = admin_challenge(&pool).await;
    AuthService::admin_verify_otp(&state, "192.0.2.20", &challenge, SYNTHETIC_OTP)
        .await
        .expect("a correct, unexpired, unconsumed challenge must verify");
    assert_eq!(admin_session_count(&pool).await, before + 1);
}

fn thumbprint() -> String {
    device_proof::token_binding(&format!(
        "{{\"crv\":\"P-256\",\"kty\":\"EC\",\"x\":\"{KEY_X}\",\"y\":\"{KEY_Y}\"}}"
    ))
}

/// EC-22 (edge cases 2027-01-01): the answer to a right code got lost, and the
/// same phone sends the code again. It gets in, and only its second session
/// counts. For anyone else the code stays used.
#[sqlx::test(migrations = "./migrations")]
async fn a_right_code_whose_answer_got_lost_works_again_for_the_same_phone_only(pool: PgPool) {
    let (_, pool, state) = test_app_and_state(pool).await;
    let challenge = Uuid::new_v4().to_string();
    session_repo::insert_pending_challenge(
        &pool,
        &challenge,
        UserId::from(uid(DOCTOR1_USER_ID)),
        &crypto::hash_code(SYNTHETIC_OTP),
        Utc::now() + Duration::minutes(5),
    )
    .await
    .unwrap();
    let send = |code: &'static str, key: &Option<String>| {
        let (state, challenge, key) = (state.clone(), challenge.clone(), key.clone());
        let ip = "192.0.2.22";
        async move {
            AuthService::care_any_verify_otp_with_device(&state, ip, &challenge, code, key).await
        }
    };
    let live = || async {
        sqlx::query_scalar::<_, i64>(
            "SELECT COUNT(DISTINCT token_family_id) FROM auth_sessions \
             WHERE user_id = $1 AND revoked_at IS NULL",
        )
        .bind(uid(DOCTOR1_USER_ID))
        .fetch_one(&pool)
        .await
        .unwrap()
    };
    let before = live().await;
    let mine = Some(device_proof::token_binding("this-phone"));
    let other = Some(device_proof::token_binding("another-phone"));

    let lost = send(SYNTHETIC_OTP, &mine).await.unwrap();
    assert!(send(SYNTHETIC_OTP, &other).await.is_err());
    assert!(send(SYNTHETIC_OTP, &None).await.is_err());
    assert!(send("654321", &mine).await.is_err());
    assert_eq!(live().await, before + 1);

    let received = send(SYNTHETIC_OTP, &mine).await.unwrap();
    assert_ne!(lost.refresh_token, received.refresh_token);
    assert!(received.device_bound);
    assert_eq!(live().await, before + 1, "one code, one session");

    // Signed out since: the code does not bring the session back.
    sqlx::query("UPDATE auth_sessions SET revoked_at = now() WHERE user_id = $1")
        .bind(uid(DOCTOR1_USER_ID))
        .execute(&pool)
        .await
        .unwrap();
    assert!(send(SYNTHETIC_OTP, &mine).await.is_err());
    assert_eq!(live().await, 0);
}

fn signed_proof(method: &str, path: &str, binding: &str, jti: Uuid) -> HeaderMap {
    signed_proof_at(method, path, binding, jti, Utc::now().timestamp())
}

fn signed_proof_at(method: &str, path: &str, binding: &str, jti: Uuid, iat: i64) -> HeaderMap {
    let mut header = Header::new(Algorithm::ES256);
    header.typ = Some("hd-device+jwt".into());
    header.jwk = Some(
        serde_json::from_value(serde_json::json!({"kty":"EC","crv":"P-256","x":KEY_X,"y":KEY_Y}))
            .unwrap(),
    );
    let claims = serde_json::json!({"htm":method,"htu":path,"iat":iat,"jti":jti,
        "binding":device_proof::token_binding(binding)});
    let encoded = encode(
        &header,
        &claims,
        &EncodingKey::from_ec_pem(SYNTHETIC_EC_KEY.as_bytes()).unwrap(),
    )
    .unwrap();
    let mut headers = HeaderMap::new();
    headers.insert("x-device-proof", encoded.parse().unwrap());
    headers
}

async fn bound_family(pool: &PgPool, owner: Uuid, key: &str) -> (Uuid, String) {
    let family = Uuid::new_v4();
    let raw = Uuid::new_v4().to_string();
    sqlx::query("INSERT INTO auth_sessions(id,user_id,token_family_id,refresh_token_hash,created_at,last_used_at,expires_at) VALUES($1,$2,$3,$4,now(),now(),now()+interval '1 day')")
        .bind(Uuid::new_v4()).bind(owner).bind(family).bind(crypto::hash_code(&raw)).execute(pool).await.unwrap();
    sqlx::query(
        "INSERT INTO auth_session_device_keys(token_family_id,key_thumbprint) VALUES($1,$2)",
    )
    .bind(family)
    .bind(key)
    .execute(pool)
    .await
    .unwrap();
    (family, raw)
}

async fn family_state(pool: &PgPool, family: Uuid) -> (i64, i64, i64) {
    sqlx::query_as("SELECT COUNT(*),COUNT(*) FILTER(WHERE revoked_at IS NOT NULL),COUNT(*) FILTER(WHERE revoked_at IS NULL AND rotated_at IS NULL) FROM auth_sessions WHERE token_family_id=$1")
        .bind(family).fetch_one(pool).await.unwrap()
}

#[sqlx::test(migrations = "./migrations")]
async fn device_proof_real_redis_concurrent_replay_reserves_once(pool: PgPool) {
    let (_, _, state) = test_app_and_state(pool).await;
    let jti = Uuid::new_v4();
    let proof = signed_proof("GET", "/api/v1/patients/me", "synthetic-access", jti);
    let uri: Uri = "/api/v1/patients/me".parse().unwrap();
    let expected = thumbprint();
    let method = Method::GET;
    let jobs = (0..16).map(|_| {
        device_proof::verify(
            &state,
            &proof,
            &method,
            &uri,
            "synthetic-access",
            Some(&expected),
        )
    });
    let results = futures_util::future::join_all(jobs).await;
    assert_eq!(results.iter().filter(|result| result.is_ok()).count(), 1);
    assert_eq!(
        results
            .iter()
            .filter(|result| matches!(result, Err(AppError::Unauthorized(_))))
            .count(),
        15
    );
    let mut connection = state.redis.get().await.unwrap();
    let key = format!("device-proof:{expected}:{jti}");
    let value: String = deadpool_redis::redis::cmd("GET")
        .arg(&key)
        .query_async(&mut connection)
        .await
        .unwrap();
    assert_eq!(value, "1");
    let ttl: i64 = deadpool_redis::redis::cmd("TTL")
        .arg(key)
        .query_async(&mut connection)
        .await
        .unwrap();
    // A proof counts for up to 140 s (65 s, and 75 s for a slow upload): it is
    // remembered for longer than that, and not for ever.
    assert!((141..=180).contains(&ttl), "{ttl}");
}

#[sqlx::test(migrations = "./migrations")]
async fn bound_refresh_stolen_credential_cannot_revoke_or_cross_family(pool: PgPool) {
    let (_, pool, state) = test_app_and_state(pool).await;
    let (family, raw) = bound_family(&pool, uid(PATIENT_USER_ID), &thumbprint()).await;
    let other_key = device_proof::token_binding("synthetic-other-installation-public-key");
    let (other_family, other) = bound_family(&pool, uid(DOCTOR1_USER_ID), &other_key).await;
    assert!(matches!(
        AuthService::refresh_session_with_proof(&state, &raw, None).await,
        Err(AppError::Unauthorized(_))
    ));
    let uri: Uri = "/api/v1/auth/refresh".parse().unwrap();
    let cross_token = signed_proof("POST", uri.path(), &other, Uuid::new_v4());
    assert!(matches!(
        AuthService::refresh_session_with_proof(
            &state,
            &raw,
            Some((&cross_token, &Method::POST, &uri))
        )
        .await,
        Err(AppError::Unauthorized(_))
    ));
    assert!(
        matches!(
            AuthService::refresh_session_with_proof(
                &state,
                &other,
                Some((&cross_token, &Method::POST, &uri))
            )
            .await,
            Err(AppError::Unauthorized(_))
        ),
        "a proof from another installation cannot authorize this family"
    );
    assert_eq!(family_state(&pool, family).await, (1, 0, 1));
    assert_eq!(family_state(&pool, other_family).await, (1, 0, 1));
    let valid = signed_proof("POST", uri.path(), &raw, Uuid::new_v4());
    let (_, successor) =
        AuthService::refresh_session_with_proof(&state, &raw, Some((&valid, &Method::POST, &uri)))
            .await
            .unwrap();
    assert_eq!(family_state(&pool, family).await, (2, 0, 1));
    assert!(matches!(
        AuthService::refresh_session_with_proof(&state, &raw, None).await,
        Err(AppError::Unauthorized(_))
    ));
    assert_eq!(
        family_state(&pool, family).await,
        (2, 0, 1),
        "stolen consumed credential must not trigger family revocation without its key"
    );
    // The successor is used, so the first token coming back is a copy.
    let used = signed_proof("POST", uri.path(), &successor, Uuid::new_v4());
    let (_, successor) = AuthService::refresh_session_with_proof(
        &state,
        &successor,
        Some((&used, &Method::POST, &uri)),
    )
    .await
    .unwrap();
    assert_eq!(family_state(&pool, family).await, (3, 0, 1));
    let reuse = signed_proof("POST", uri.path(), &raw, Uuid::new_v4());
    assert!(matches!(
        AuthService::refresh_session_with_proof(&state, &raw, Some((&reuse, &Method::POST, &uri)))
            .await,
        Err(AppError::Unauthorized(_))
    ));
    assert_eq!(family_state(&pool, family).await, (3, 3, 0));
    let denied = signed_proof("POST", uri.path(), &successor, Uuid::new_v4());
    assert!(matches!(
        AuthService::refresh_session_with_proof(
            &state,
            &successor,
            Some((&denied, &Method::POST, &uri))
        )
        .await,
        Err(AppError::Refused {
            reason: Refusal::SessionEnded,
            ..
        })
    ));
    assert_eq!(family_state(&pool, other_family).await, (1, 0, 1));
}

/// Renews `raw` with a fresh, valid proof from the family's own phone.
async fn renew(state: &AppState, raw: &str) -> Result<String, AppError> {
    let uri: Uri = "/api/v1/auth/refresh".parse().unwrap();
    let proof = signed_proof("POST", uri.path(), raw, Uuid::new_v4());
    AuthService::refresh_session_with_proof(state, raw, Some((&proof, &Method::POST, &uri)))
        .await
        .map(|(_, refresh)| refresh)
}

async fn theft_alerts(pool: &PgPool) -> i64 {
    tokio::time::sleep(std::time::Duration::from_millis(400)).await;
    sqlx::query_scalar(
        "SELECT COUNT(*) FROM system_error_logs \
         WHERE subsystem = 'SECURITY' AND error_message LIKE '%SESSION_REFRESH_REUSE_DETECTED%'",
    )
    .fetch_one(pool)
    .await
    .unwrap()
}

/// The renewal succeeds, its reply never arrives, and the phone asks again
/// with the token it still has: no sign-out and no theft alert, however often
/// that happens. A token that really comes back later still ends the family.
#[sqlx::test(migrations = "./migrations")]
async fn bound_refresh_survives_lost_replies(pool: PgPool) {
    let (_, pool, state) = test_app_and_state(pool).await;
    let (family, held) = bound_family(&pool, uid(PATIENT_USER_ID), &thumbprint()).await;
    let lost = renew(&state, &held).await.unwrap();
    renew(&state, &held).await.unwrap();
    let arrived = renew(&state, &held).await.unwrap();
    assert_eq!(family_state(&pool, family).await, (4, 0, 1));

    // The token that did arrive works, and its own reply may be lost too.
    renew(&state, &arrived).await.unwrap();
    let current = renew(&state, &arrived).await.unwrap();
    assert_eq!(family_state(&pool, family).await, (6, 0, 1));
    assert_eq!(theft_alerts(&pool).await, 0);

    // A token that was replaced before anyone used it is not a way in.
    assert!(matches!(
        renew(&state, &lost).await,
        Err(AppError::Unauthorized(_))
    ));
    assert_eq!(family_state(&pool, family).await, (6, 6, 0));
    assert!(matches!(
        renew(&state, &current).await,
        Err(AppError::Refused {
            reason: Refusal::SessionEnded,
            ..
        })
    ));
    assert_eq!(theft_alerts(&pool).await, 1);
}

/// The first try was only slow and reaches the server after its repeat was
/// answered: the token the phone received from the repeat keeps working.
#[sqlx::test(migrations = "./migrations")]
async fn a_late_copy_of_a_renewal_does_not_end_the_session(pool: PgPool) {
    let (_, pool, state) = test_app_and_state(pool).await;
    let (family, held) = bound_family(&pool, uid(PATIENT_USER_ID), &thumbprint()).await;
    let received = renew(&state, &held).await.unwrap();
    renew(&state, &held).await.unwrap(); // the late copy; nobody reads this reply
    let next = renew(&state, &received).await.unwrap();
    assert_eq!(family_state(&pool, family).await, (4, 0, 1));
    renew(&state, &next).await.unwrap();
    assert_eq!(theft_alerts(&pool).await, 0);

    // Once a later token was used, the earlier ones are no way in.
    assert!(renew(&state, &received).await.is_err());
    assert_eq!(family_state(&pool, family).await, (5, 5, 0));
    assert_eq!(theft_alerts(&pool).await, 1);
}

/// Signing out, expiry and a switched-off account end the session whether or
/// not the last reply was lost.
#[sqlx::test(migrations = "./migrations")]
async fn a_lost_reply_never_outlives_the_session(pool: PgPool) {
    let (_, pool, state) = test_app_and_state(pool).await;
    for (owner, ending) in [
        (
            PATIENT_USER_ID,
            "UPDATE auth_sessions SET revoked_at = now() WHERE token_family_id = $1",
        ),
        (
            PATIENT_USER_ID,
            "UPDATE auth_sessions SET expires_at = now() - interval '1 second' \
             WHERE token_family_id = $1",
        ),
        (
            DOCTOR1_USER_ID,
            "UPDATE users SET is_active = false WHERE id = \
             (SELECT user_id FROM auth_sessions WHERE token_family_id = $1 LIMIT 1)",
        ),
    ] {
        let (family, held) = bound_family(&pool, uid(owner), &thumbprint()).await;
        renew(&state, &held).await.unwrap();
        sqlx::query(ending)
            .bind(family)
            .execute(&pool)
            .await
            .unwrap();
        let refused = renew(&state, &held).await.unwrap_err();
        assert!(refused.is_unauthorized(), "{ending}: {refused:?}");
        let usable: i64 = sqlx::query_scalar(
            "SELECT COUNT(*) FROM auth_sessions WHERE token_family_id = $1 \
             AND revoked_at IS NULL AND rotated_at IS NULL AND expires_at > now()",
        )
        .bind(family)
        .fetch_one(&pool)
        .await
        .unwrap();
        assert_eq!(usable, 0, "{ending}");
    }
}

/// Two copies of one renewal from the same phone: one after the other under
/// the family lock, never two live tokens, and no false theft alert.
#[sqlx::test(migrations = "./migrations")]
async fn bound_refresh_concurrent_valid_proofs_leave_one_live_token(pool: PgPool) {
    let (_, pool, state) = test_app_and_state(pool).await;
    let (family, raw) = bound_family(&pool, uid(PATIENT_USER_ID), &thumbprint()).await;
    let (a, b) = tokio::join!(renew(&state, &raw), renew(&state, &raw));
    let (a, b) = (a.unwrap(), b.unwrap());
    assert_ne!(a, b);
    assert_eq!(family_state(&pool, family).await, (3, 0, 1));
    assert_eq!(theft_alerts(&pool).await, 0);
}

/// A server that has just started and has no Redis cannot know whether a
/// proof was used before: it renews nothing.
#[sqlx::test(migrations = "./migrations")]
async fn device_proof_dependency_loss_denies_before_refresh_mutation(pool: PgPool) {
    use axum::response::IntoResponse;
    let (_, pool, mut state) = test_app_and_state(pool).await;
    let (family, raw) = bound_family(&pool, uid(PATIENT_USER_ID), &thumbprint()).await;
    // Deny this client's connection at the fixture-owned Redis, without
    // interrupting other tests or probing an unowned service/port.
    let denied_url = test_redis_url().replacen(
        "redis://",
        "redis://:invalid-synthetic-proof-store-password@",
        1,
    );
    state.redis.pool = deadpool_redis::Config::from_url(denied_url)
        .create_pool(Some(deadpool_redis::Runtime::Tokio1))
        .unwrap();
    let started = Utc::now().timestamp();
    state.used_proofs = Arc::new(device_proof::UsedProofs::since(started));
    let uri: Uri = "/api/v1/auth/refresh".parse().unwrap();
    let proof = signed_proof("POST", uri.path(), &raw, Uuid::new_v4());
    let result = tokio::time::timeout(
        std::time::Duration::from_secs(1),
        AuthService::refresh_session_with_proof(&state, &raw, Some((&proof, &Method::POST, &uri))),
    )
    .await
    .expect("proof store failure must be bounded");
    let error = match result {
        Err(error) => error,
        Ok(_) => panic!("an unknown proof must never establish refresh authority"),
    };
    assert_eq!(
        error.into_response().status(),
        StatusCode::SERVICE_UNAVAILABLE
    );
    assert_eq!(family_state(&pool, family).await, (1, 0, 1));
}

async fn send_security_request(
    app: &axum::Router,
    method: &str,
    path: &str,
    bearer: Option<&str>,
    extra_headers: &HeaderMap,
    body: &str,
) -> axum::http::Response<Body> {
    let mut builder = Request::builder().method(method).uri(path);
    if let Some(token) = bearer {
        builder = builder.header("Authorization", format!("Bearer {token}"));
    }
    for (name, value) in extra_headers {
        builder = builder.header(name, value);
    }
    if !body.is_empty() {
        builder = builder.header("Content-Type", "application/json");
    }
    let mut request = builder.body(Body::from(body.to_owned())).unwrap();
    request.extensions_mut().insert(random_peer());
    app.clone().oneshot(request).await.unwrap()
}

#[sqlx::test(migrations = "./migrations")]
async fn device_proof_http_enforces_original_path_replay_and_logout(pool: PgPool) {
    let (app, pool, state) = test_app_and_state(pool).await;
    let (family, raw) = bound_family(&pool, uid(PATIENT_USER_ID), &thumbprint()).await;
    let access = crypto::create_access_token(
        uid(PATIENT_USER_ID),
        "PATIENT",
        family,
        &state.config.jwt_ed25519_private_key_b64,
    )
    .unwrap();
    let path = "/api/v1/patients/me";
    assert_eq!(
        send_security_request(&app, "GET", path, Some(&access), &HeaderMap::new(), "")
            .await
            .status(),
        StatusCode::UNAUTHORIZED
    );
    let wrong = signed_proof("GET", path, "another-access-token", Uuid::new_v4());
    assert_eq!(
        send_security_request(&app, "GET", path, Some(&access), &wrong, "")
            .await
            .status(),
        StatusCode::UNAUTHORIZED
    );
    let proof = signed_proof("GET", path, &access, Uuid::new_v4());
    let response = send_security_request(&app, "GET", path, Some(&access), &proof, "").await;
    assert_eq!(response.status(), StatusCode::OK);
    let body = json_body(response).await;
    assert_eq!(
        body["data"]["user_id"], PATIENT_USER_ID,
        "proof authorizes only the persisted Patient identity"
    );
    assert_eq!(
        send_security_request(&app, "GET", path, Some(&access), &proof, "")
            .await
            .status(),
        StatusCode::UNAUTHORIZED
    );
    let logout = "/api/v1/auth/logout";
    let payload = serde_json::json!({"refresh_token":raw}).to_string();
    assert_eq!(
        send_security_request(&app, "POST", logout, None, &HeaderMap::new(), &payload)
            .await
            .status(),
        StatusCode::UNAUTHORIZED
    );
    assert_eq!(family_state(&pool, family).await, (1, 0, 1));
    let logout_proof = signed_proof("POST", logout, &raw, Uuid::new_v4());
    assert_eq!(
        send_security_request(&app, "POST", logout, None, &logout_proof, &payload)
            .await
            .status(),
        StatusCode::OK
    );
    assert_eq!(family_state(&pool, family).await, (1, 1, 0));
    let fresh = signed_proof("GET", path, &access, Uuid::new_v4());
    assert_eq!(
        send_security_request(&app, "GET", path, Some(&access), &fresh, "")
            .await
            .status(),
        StatusCode::UNAUTHORIZED
    );
    // A different approved legacy unbound family remains independent.
    let legacy = make_token(uid(PATIENT_USER_ID), "PATIENT");
    assert_eq!(
        get(&app, path, Some(&legacy)).await.status(),
        StatusCode::OK
    );
}

/// While Redis does not answer, a signed-in phone reads, writes, joins its
/// call, renews its sign-in and signs out; each proof still opens one request.
#[sqlx::test(migrations = "./migrations")]
async fn a_signed_phone_goes_on_without_redis_and_each_proof_counts_once(pool: PgPool) {
    let (_, pool, mut state) = test_app_and_state(pool).await;
    // As on a server that has been running for a minute.
    let started = Utc::now().timestamp() - 60;
    state.used_proofs = Arc::new(device_proof::UsedProofs::since(started));
    let app = create_router(state.clone());
    let state = state_without_redis(state);
    let away = create_router(state.clone());

    let owner = uid(PATIENT_USER_ID);
    let (appointment, _) = book_and_confirm(&app, &make_token(owner, "PATIENT")).await;
    let conversation: Uuid =
        sqlx::query_scalar("SELECT id FROM chat_conversations WHERE appointment_id=$1")
            .bind(appointment)
            .fetch_one(&pool)
            .await
            .unwrap();
    let (family, raw) = bound_family(&pool, owner, &thumbprint()).await;
    let key = &state.config.jwt_ed25519_private_key_b64;
    let access = crypto::create_access_token(owner, "PATIENT", family, key).unwrap();
    let token = Some(access.as_str());
    let sign = |method: &str, path: &str| signed_proof(method, path, &access, Uuid::new_v4());

    // Used just before the outage, and copied.
    let list = "/api/v1/notifications";
    let proof = sign("GET", list);
    let read = send_security_request(&app, "GET", list, token, &proof, "").await;
    assert_eq!(read.status(), StatusCode::OK);
    let copied = send_security_request(&away, "GET", list, token, &proof, "").await;
    assert_eq!(copied.status(), StatusCode::UNAUTHORIZED);

    let messages = format!("/api/v1/chat/{conversation}/messages");
    let call = format!("/api/v1/consultations/{appointment}/rtc-token");
    let hello = r#"{"content":"Hello"}"#;
    for (method, path, body, expected) in [
        ("GET", "/api/v1/doctors", "", StatusCode::OK),
        ("POST", messages.as_str(), hello, StatusCode::CREATED),
        ("GET", messages.as_str(), "", StatusCode::OK),
        ("POST", call.as_str(), "{}", StatusCode::OK),
    ] {
        let proof = sign(method, path);
        let first = send_security_request(&away, method, path, token, &proof, body).await;
        assert_eq!(first.status(), expected, "{method} {path}");
        let copied = send_security_request(&away, method, path, token, &proof, body).await;
        assert_eq!(copied.status(), StatusCode::UNAUTHORIZED, "{method} {path}");
    }
    let written: i64 =
        sqlx::query_scalar("SELECT COUNT(*) FROM chat_messages WHERE conversation_id=$1")
            .bind(conversation)
            .fetch_one(&pool)
            .await
            .unwrap();
    assert_eq!(written, 1);

    // A token without its phone, or with the proof of another token.
    let other = signed_proof("GET", list, "another-access-token", Uuid::new_v4());
    for proof in [HeaderMap::new(), other] {
        let refused = send_security_request(&away, "GET", list, token, &proof, "").await;
        assert_eq!(refused.status(), StatusCode::UNAUTHORIZED);
    }

    // Many copies at once.
    let (method, uri) = (Method::GET, list.parse::<Uri>().unwrap());
    let (proof, phone) = (sign("GET", list), thumbprint());
    let copy = || device_proof::verify(&state, &proof, &method, &uri, &access, Some(&phone));
    let results = futures_util::future::join_all((0..16).map(|_| copy())).await;
    assert_eq!(results.iter().filter(|result| result.is_ok()).count(), 1);

    // Used during the outage, and copied when Redis is back.
    let back = send_security_request(&app, "GET", list, token, &proof, "").await;
    assert_eq!(back.status(), StatusCode::UNAUTHORIZED);

    let refresh = "/api/v1/auth/refresh";
    let renewal = serde_json::json!({ "refresh_token": raw }).to_string();
    let proof = signed_proof("POST", refresh, &raw, Uuid::new_v4());
    let renewed = send_security_request(&away, "POST", refresh, None, &proof, &renewal).await;
    assert_eq!(renewed.status(), StatusCode::OK);
    let copied = send_security_request(&away, "POST", refresh, None, &proof, &renewal).await;
    assert_eq!(copied.status(), StatusCode::UNAUTHORIZED);
    assert_eq!(family_state(&pool, family).await, (2, 0, 1));
    let renewed = json_body(renewed).await["data"].clone();
    let fresh = renewed["access_token"].as_str().unwrap();
    let read_again = || async {
        let proof = signed_proof("GET", list, fresh, Uuid::new_v4());
        let read = send_security_request(&away, "GET", list, Some(fresh), &proof, "").await;
        read.status()
    };
    assert_eq!(read_again().await, StatusCode::OK);

    let logout = "/api/v1/auth/logout";
    let raw = renewed["refresh_token"].as_str().unwrap();
    let own = serde_json::json!({ "refresh_token": raw }).to_string();
    let unsigned = HeaderMap::new();
    let proof = signed_proof("POST", logout, raw, Uuid::new_v4());
    for (proof, expected, ended) in [
        (&unsigned, StatusCode::UNAUTHORIZED, 0),
        (&proof, StatusCode::OK, 2),
        (&proof, StatusCode::UNAUTHORIZED, 2),
    ] {
        let left = send_security_request(&away, "POST", logout, None, proof, &own).await;
        assert_eq!(left.status(), expected);
        assert_eq!(family_state(&pool, family).await.1, ended);
    }
    assert_eq!(read_again().await, StatusCode::UNAUTHORIZED);
}

/// Without Redis a sign-in is renewed, a copied refresh token still ends it
/// and alerts the Admins, and the limit for one address still counts.
#[sqlx::test(migrations = "./migrations")]
async fn renewing_without_redis_keeps_theft_detection_and_limits(pool: PgPool) {
    let (_, pool, mut state) = test_app_and_state(pool).await;
    let mut config = (*state.config).clone();
    config.global_ip_rate_limit_per_min = 5;
    state.config = Arc::new(config);
    let away = create_router(state_without_redis(state));
    // A website's session: no device key, so its token alone is the secret.
    let (family, raw) = bound_family(&pool, uid(DOCTOR1_USER_ID), &thumbprint()).await;
    sqlx::query("DELETE FROM auth_session_device_keys WHERE token_family_id=$1")
        .bind(family)
        .execute(&pool)
        .await
        .unwrap();
    let from = |peer: ConnectInfo<SocketAddr>, path: &str, token: &str| {
        let body = serde_json::json!({ "refresh_token": token }).to_string();
        let mut request = Request::builder()
            .method("POST")
            .uri(path)
            .header("Content-Type", "application/json")
            .body(Body::from(body))
            .unwrap();
        request.extensions_mut().insert(peer);
        away.clone().oneshot(request)
    };
    let refresh = "/api/v1/auth/refresh";
    let renewed = from(random_peer(), refresh, &raw).await.unwrap();
    assert_eq!(renewed.status(), StatusCode::OK);
    assert_eq!(family_state(&pool, family).await, (2, 0, 1));

    // This server has just started: nobody signs in anew.
    let login = "/api/v1/auth/doctor/login";
    let waits = from(random_peer(), login, "").await.unwrap();
    assert_eq!(waits.status(), StatusCode::SERVICE_UNAVAILABLE);

    let copied = from(random_peer(), refresh, &raw).await.unwrap();
    assert_eq!(copied.status(), StatusCode::UNAUTHORIZED);
    assert_eq!(family_state(&pool, family).await, (2, 2, 0));
    assert_eq!(theft_alerts(&pool).await, 1);

    let one_address = random_peer();
    for n in 0..5 {
        let unknown = from(one_address, refresh, "unknown").await.unwrap();
        assert_eq!(unknown.status(), StatusCode::UNAUTHORIZED, "try {n}");
    }
    let over = from(one_address, refresh, "unknown").await.unwrap();
    assert_eq!(over.status(), StatusCode::TOO_MANY_REQUESTS);
}

/// A server that has just started cannot know what was used before. It asks
/// Redis about older proofs and opens nothing while Redis does not answer.
#[sqlx::test(migrations = "./migrations")]
async fn a_restarted_server_accepts_an_older_proof_only_with_redis(pool: PgPool) {
    let (app, pool, state) = test_app_and_state(pool).await;
    let owner = uid(PATIENT_USER_ID);
    let (family, _) = bound_family(&pool, owner, &thumbprint()).await;
    let key = &state.config.jwt_ed25519_private_key_b64;
    let access = crypto::create_access_token(owner, "PATIENT", family, key).unwrap();
    let away = create_router(state_without_redis(state.clone()));
    let list = "/api/v1/notifications";
    let signed_at = Utc::now().timestamp() - 30;
    for (server, expected) in [
        (&away, StatusCode::SERVICE_UNAVAILABLE),
        (&app, StatusCode::OK),
    ] {
        let proof = signed_proof_at("GET", list, &access, Uuid::new_v4(), signed_at);
        let read = send_security_request(server, "GET", list, Some(&access), &proof, "").await;
        assert_eq!(read.status(), expected);
    }
}

#[sqlx::test(migrations = "./migrations")]
async fn admin_web_hmac_http_exact_body_and_real_redis_nonce_replay(pool: PgPool) {
    use hellodoctor_backend::api::middleware::web_auth::WebAuthGate;
    let (_, pool, mut state) = test_app_and_state(pool).await;
    // This integration test must exercise the deployed gate with the same
    // isolated synthetic secret it uses to sign the proof. Production startup
    // still requires the real environment-managed secret; the override exists
    // only for this single-threaded test and restores the caller's environment
    // when the test exits.
    let _secret_override = EnvVarOverride::set(
        "WEB_AUTH_ASSERTION_SECRET",
        SYNTHETIC_WEB_AUTH_ASSERTION_SECRET,
    );
    let secret = SYNTHETIC_WEB_AUTH_ASSERTION_SECRET;
    assert!(secret.len() >= 32 && !secret.chars().any(char::is_whitespace));
    state.web_auth = Arc::new(WebAuthGate::new(true));
    assert!(state.web_auth.configured());
    let app = create_router(state.clone());
    let path = "/api/v1/auth/admin/login";
    let body = serde_json::json!({"email":"absent-synthetic-admin@example.invalid","password":"invalid-synthetic-password"}).to_string();
    let nonce = Uuid::new_v4().simple().to_string();
    let timestamp = Utc::now().timestamp();
    let message = format!(
        "v1\n{timestamp}\n{nonce}\nPOST\n{path}\n{}",
        hex::encode(Sha256::digest(body.as_bytes()))
    );
    let mut mac = Hmac::<Sha256>::new_from_slice(secret.as_bytes()).unwrap();
    mac.update(message.as_bytes());
    let proof = format!(
        "v1.{timestamp}.{nonce}.{}",
        hex::encode(mac.finalize().into_bytes())
    );
    let mut headers = HeaderMap::new();
    headers.insert("x-hellodoctor-web-proof", proof.parse().unwrap());
    let mut forged = HeaderMap::new();
    forged.insert(
        "x-hellodoctor-web-proof",
        format!("v1.{timestamp}.{nonce}.{}", "00".repeat(32))
            .parse()
            .unwrap(),
    );
    let before = admin_session_count(&pool).await;
    assert_eq!(
        send_security_request(&app, "POST", path, None, &HeaderMap::new(), &body)
            .await
            .status(),
        StatusCode::FORBIDDEN
    );
    assert_eq!(
        send_security_request(&app, "POST", path, None, &forged, &body)
            .await
            .status(),
        StatusCode::FORBIDDEN
    );
    let modified_body = body.replace("invalid-synthetic-password", "modified-synthetic-password");
    assert_eq!(
        send_security_request(&app, "POST", path, None, &headers, &modified_body)
            .await
            .status(),
        StatusCode::FORBIDDEN
    );
    let key = format!("auth:web-proof:{nonce}");
    let mut connection = state.redis.get().await.unwrap();
    let claimed: bool = deadpool_redis::redis::cmd("EXISTS")
        .arg(&key)
        .query_async(&mut connection)
        .await
        .unwrap();
    assert!(!claimed, "forged assertions must not consume a valid nonce");
    assert_eq!(send_security_request(&app, "POST", path, None, &headers, &body).await.status(), StatusCode::UNAUTHORIZED,
        "valid BFF proof must reach actual credential rejection, never authenticate an absent account");
    assert_eq!(
        send_security_request(&app, "POST", path, None, &headers, &body)
            .await
            .status(),
        StatusCode::FORBIDDEN
    );
    let claimed: String = deadpool_redis::redis::cmd("GET")
        .arg(&key)
        .query_async(&mut connection)
        .await
        .unwrap();
    assert_eq!(claimed, "1");
    let ttl: i64 = deadpool_redis::redis::cmd("TTL")
        .arg(&key)
        .query_async(&mut connection)
        .await
        .unwrap();
    assert!((1..=90).contains(&ttl));
    assert_eq!(admin_session_count(&pool).await, before);
}

/// The phone signs an upload before it sends it. A photo that takes long to
/// arrive is judged by the moment the request reached the server, and its
/// proof still works only once.
#[sqlx::test(migrations = "./migrations")]
async fn a_signed_photo_may_arrive_after_its_proof_has_aged(pool: PgPool) {
    let (app, pool, state) = test_app_and_state(pool).await;
    let owner = uid(PATIENT_USER_ID);
    let (appointment, _) = book_and_confirm(&app, &make_token(owner, "PATIENT")).await;
    let (family, _) = bound_family(&pool, owner, &thumbprint()).await;
    let key = &state.config.jwt_ed25519_private_key_b64;
    let access = crypto::create_access_token(owner, "PATIENT", family, key).unwrap();
    let path = format!("/api/v1/appointments/{appointment}/prescriptions");
    let body = serde_json::json!({
        "files": [{"mime_type": "image/jpeg", "base64_content": minimal_jpeg_base64()}]
    });
    let body = format!("{body}{}", " ".repeat(64 * 1024));
    let send = |proof: HeaderMap, wait: u64| {
        let (body, length) = (body.clone(), body.len());
        let slow = futures_util::stream::once(async move {
            tokio::time::sleep(std::time::Duration::from_secs(wait)).await;
            Ok::<_, std::io::Error>(body)
        });
        let mut request = Request::builder()
            .method("POST")
            .uri(&path)
            .header("Authorization", format!("Bearer {access}"))
            .header("Content-Type", "application/json")
            .header("Content-Length", length)
            .header("Idempotency-Key", Uuid::new_v4().to_string())
            .header("x-device-proof", proof["x-device-proof"].clone())
            .body(Body::from_stream(slow))
            .unwrap();
        request.extensions_mut().insert(random_peer());
        app.clone().oneshot(request)
    };
    let signed_ago = |seconds: i64| {
        let iat = Utc::now().timestamp() - seconds;
        signed_proof_at("POST", &path, &access, Uuid::new_v4(), iat)
    };

    // 50 s old on arrival, 62 s old when the last byte is in.
    let proof = signed_ago(50);
    let stored = send(proof.clone(), 12).await.unwrap();
    assert_eq!(stored.status(), StatusCode::CREATED);
    assert_eq!(intake_page_count(&pool, appointment).await, 1);

    let replayed = send(proof, 0).await.unwrap();
    assert_eq!(replayed.status(), StatusCode::UNAUTHORIZED);
    let too_old = send(signed_ago(70), 0).await.unwrap();
    assert_eq!(too_old.status(), StatusCode::UNAUTHORIZED);
    assert_eq!(intake_page_count(&pool, appointment).await, 1);
}
