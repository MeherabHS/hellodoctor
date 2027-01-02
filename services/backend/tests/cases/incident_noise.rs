//! Incident reporting remediation (2026-12-07). Normal answers to users create
//! no incident; security events, failures and escalations stay visible and
//! alert; counts agree across statuses. Disposable test databases and
//! synthetic accounts only.
use super::*;
use hellodoctor_backend::error::AppError;
use hellodoctor_backend::services::background::{Jobs, JOB_LIMIT};
use hellodoctor_backend::services::consultation_trace;
use hellodoctor_backend::system_error::{log_class, report_sync, ErrorEvent};

/// Lets the background incident writer drain.
async fn settle() {
    tokio::time::sleep(std::time::Duration::from_millis(400)).await;
}

type IncidentRow = (String, String, Option<String>, Option<String>, String);

/// Rows that a refused request, a security event or a dependency failure
/// produces (log-line warnings from app start-up are not counted).
async fn request_incidents(pool: &PgPool) -> Vec<IncidentRow> {
    sqlx::query_as(
        "SELECT subsystem, severity, error_code, endpoint, error_message \
         FROM system_error_logs \
         WHERE subsystem IN ('CLIENT_REQUEST', 'HTTP', 'SECURITY', 'REDIS', 'DEPENDENCY') \
         ORDER BY logged_at",
    )
    .fetch_all(pool)
    .await
    .unwrap()
}

fn has_endpoint(rows: &[IncidentRow], endpoint: &str) -> bool {
    rows.iter().any(|r| r.3.as_deref() == Some(endpoint))
}

fn expired_patient_token() -> String {
    let past = Utc::now().timestamp() as usize - 600;
    let claims = Claims {
        sub: PATIENT_USER_ID.to_string(),
        user_id: PATIENT_USER_ID.to_string(),
        sid: PATIENT_USER_ID.to_string(),
        role: "PATIENT".into(),
        permissions: vec![],
        iss: "hellodoctor-backend".into(),
        aud: "hellodoctor-mobile".into(),
        exp: past,
        iat: past - 900,
    };
    let key = EncodingKey::from_ed_der(&STANDARD.decode(TEST_JWT_PRIVATE_KEY_B64).unwrap());
    encode(&Header::new(Algorithm::EdDSA), &claims, &key).unwrap()
}

/// Phase 8 items 1, 2, 3, 5, 6 and 7: wrong passwords, wrong or unknown
/// codes, an expired access token, an incomplete profile, validation,
/// a booking conflict and routine rate limiting create no incident.
#[sqlx::test(migrations = "./migrations")]
async fn expected_refusals_create_no_incident(pool: PgPool) {
    let (app, pool) = test_app(pool).await;
    give_seed_patient_email_credentials(&pool).await;

    // 1. Incorrect credentials (twice: below the account lock).
    let wrong =
        serde_json::json!({"email": SEED_PATIENT_TEST_EMAIL, "password": "Not-The-Password-1!"});
    for _ in 0..2 {
        let res = post(&app, "/api/v1/auth/patient/login", None, &wrong).await;
        assert_eq!(res.status(), StatusCode::UNAUTHORIZED);
        let body = json_body(res).await;
        assert_eq!(body["error"]["code"], "UNAUTHORIZED");
        assert_eq!(body["error"]["message"], "Invalid email or password.");
    }

    // 2. A wrong code, then an unknown verification session.
    let (challenge, _) =
        patient_email_challenge(&app, SEED_PATIENT_TEST_EMAIL, SEED_PATIENT_TEST_PASSWORD).await;
    let wrong_code = serde_json::json!({"challenge_token": challenge, "otp_code": "000000"});
    let res = post(&app, "/api/v1/auth/patient/verify-otp", None, &wrong_code).await;
    assert_eq!(res.status(), StatusCode::UNAUTHORIZED);
    let unknown =
        serde_json::json!({"challenge_token": Uuid::new_v4().to_string(), "otp_code": "123456"});
    let res = post(&app, "/api/v1/auth/patient/verify-otp", None, &unknown).await;
    assert_eq!(res.status(), StatusCode::UNAUTHORIZED);
    let body = json_body(res).await;
    assert_eq!(
        body["error"]["message"],
        "Invalid or expired verification session."
    );

    // 5. A genuine access token that has expired.
    let expired = expired_patient_token();
    let res = get(&app, "/api/v1/patients/me", Some(&expired)).await;
    assert_eq!(res.status(), StatusCode::UNAUTHORIZED);

    // 3. Signed in, profile not created yet.
    let bare = Uuid::new_v4();
    sqlx::query(
        "INSERT INTO users(id, phone_number, role, is_active, is_verified) \
         VALUES($1, $2, 'PATIENT', true, true)",
    )
    .bind(bare)
    .bind("+254700009911")
    .execute(&pool)
    .await
    .unwrap();
    fixture_session(&pool, bare).await;
    let bare_token = make_token(bare, "PATIENT");
    let res = get(&app, "/api/v1/patients/me", Some(&bare_token)).await;
    assert_eq!(res.status(), StatusCode::NOT_FOUND);
    let body = json_body(res).await;
    assert_eq!(body["error"]["code"], "RESOURCE_NOT_FOUND");

    // 6. Ordinary validation and a scheduling conflict.
    let invalid = serde_json::json!({
        "full_name": "X", "date_of_birth": "1990-05-01", "gender": "FEMALE",
        "residential_address": "Kilimani, Nairobi", "email": "validation.synthetic@example.test",
        "phone_number": "+254700009912", "password": "Synthetic-Pass-2026!"
    });
    let res = post(&app, "/api/v1/auth/patient/register", None, &invalid).await;
    assert_eq!(res.status(), StatusCode::UNPROCESSABLE_ENTITY);
    let patient = make_token(uid(PATIENT_USER_ID), "PATIENT");
    let slots_uri = format!("/api/v1/doctors/{DOCTOR1_PROFILE_ID}/slots");
    let slots = json_body(get(&app, &slots_uri, Some(&patient)).await).await;
    let slot_id = slots["data"][0]["id"].as_str().unwrap().to_string();
    let booking = serde_json::json!({
        "doctor_id": DOCTOR1_PROFILE_ID, "slot_id": slot_id,
        "modality": "VIDEO", "chief_complaint": "x"
    });
    let first = post_idem(
        &app,
        "/api/v1/appointments/book",
        Some(&patient),
        &booking,
        "noise-1",
    )
    .await;
    assert_eq!(first.status(), StatusCode::CREATED);
    let second = post_idem(
        &app,
        "/api/v1/appointments/book",
        Some(&patient),
        &booking,
        "noise-2",
    )
    .await;
    assert_eq!(second.status(), StatusCode::CONFLICT);

    // 7. Routine rate limiting (the client-incident ceiling is 12 a minute).
    let doctor = make_token(uid(DOCTOR1_USER_ID), "DOCTOR");
    let report = client_incident_fixture("DOCTOR_WEB");
    let mut last = StatusCode::OK;
    for _ in 0..13 {
        last = post(&app, "/api/v1/client-errors", Some(&doctor), &report)
            .await
            .status();
    }
    assert_eq!(last, StatusCode::TOO_MANY_REQUESTS);

    settle().await;
    let rows = request_incidents(&pool).await;
    assert!(rows.is_empty(), "expected outcomes recorded: {rows:?}");
}

/// Phase 8 item 4: step-up required is a normal answer; a wrong step-up
/// password is not an incident either, but its audit row is kept.
#[sqlx::test(migrations = "./migrations")]
async fn reauth_required_creates_no_incident_and_keeps_its_audit(pool: PgPool) {
    let mut config = test_config();
    config.admin_step_up_required = true;
    let (app, pool) = test_app_with_config(pool, config).await;
    let admin = make_token(uid(ADMIN_USER_ID), "ADMIN");
    let trace = serde_json::json!({
        "target_type": "USER", "target_id": ADMIN_USER_ID, "reason": "Incident policy check"
    });
    let res = post(&app, "/api/v1/admin/compliance/trace", Some(&admin), &trace).await;
    assert_eq!(res.status(), StatusCode::FORBIDDEN);
    assert_eq!(json_body(res).await["error"]["code"], "REAUTH_REQUIRED");

    let wrong = serde_json::json!({"current_password": "definitely-not-the-password"});
    let res = post(&app, "/api/v1/admin/reauth", Some(&admin), &wrong).await;
    assert_eq!(res.status(), StatusCode::FORBIDDEN);

    settle().await;
    let rows = request_incidents(&pool).await;
    assert!(rows.is_empty(), "step-up answers recorded: {rows:?}");
    let audited: i64 = sqlx::query_scalar(
        "SELECT COUNT(*) FROM audit_events WHERE action = 'ADMIN_REAUTH_FAILED'",
    )
    .fetch_one(&pool)
    .await
    .unwrap();
    assert_eq!(audited, 1, "wrong-password audit kept");
}

/// Phase 8 item 8: a tampered token stays visible. Repeated wrong passwords
/// still lock the account, but a lock on one account is not an incident
/// (product owner, 2026-12-23): a user who forgot their password locks their
/// own account the same way. One address failing across many accounts still
/// alerts every Admin (the address-breadth jail).
#[sqlx::test(migrations = "./migrations")]
async fn tampered_tokens_stay_visible_but_one_lock_is_not_an_incident(pool: PgPool) {
    let (app, pool) = test_app(pool).await;
    let tampered = format!("{}x", make_token(uid(PATIENT_USER_ID), "PATIENT"));
    let res = get(&app, "/api/v1/patients/me", Some(&tampered)).await;
    assert_eq!(res.status(), StatusCode::UNAUTHORIZED);

    give_seed_patient_email_credentials(&pool).await;
    let wrong =
        serde_json::json!({"email": SEED_PATIENT_TEST_EMAIL, "password": "Not-The-Password-1!"});
    for _ in 0..5 {
        let res = post(&app, "/api/v1/auth/patient/login", None, &wrong).await;
        assert_eq!(res.status(), StatusCode::UNAUTHORIZED);
    }
    // Locked now: refused before the password is checked, as before.
    let res = post(&app, "/api/v1/auth/patient/login", None, &wrong).await;
    assert_eq!(locked_for(res).await, "ACCOUNT_LOCKED");

    settle().await;
    let rows = request_incidents(&pool).await;
    let token_row = rows
        .iter()
        .find(|r| r.0 == "CLIENT_REQUEST" && r.3.as_deref() == Some("GET /api/v1/patients/me"))
        .unwrap_or_else(|| panic!("the tampered token is recorded: {rows:?}"));
    assert_eq!(token_row.1, "WARNING");
    assert!(
        rows.iter().all(|r| r.0 != "SECURITY"),
        "a lock on one account is not an incident: {rows:?}"
    );
    assert!(
        !has_endpoint(&rows, "POST /api/v1/auth/patient/login"),
        "the wrong passwords themselves are not incidents: {rows:?}"
    );
}

/// Product owner (2026-12-23): a request with no token at all (a signed-out
/// app, a web scanner) gets the same 401 as before and creates no incident.
#[sqlx::test(migrations = "./migrations")]
async fn a_request_without_a_token_is_not_an_incident(pool: PgPool) {
    let (app, pool) = test_app(pool).await;
    let res = get(&app, "/api/v1/patients/me", None).await;
    assert_eq!(res.status(), StatusCode::UNAUTHORIZED);
    let body = json_body(res).await;
    assert_eq!(body["error"]["code"], "UNAUTHORIZED");
    assert_eq!(body["error"]["message"], "Missing Authorization header.");

    settle().await;
    let rows = request_incidents(&pool).await;
    assert!(
        !has_endpoint(&rows, "GET /api/v1/patients/me"),
        "no incident for a request without a token: {rows:?}"
    );
}

/// Product owner (2026-12-29): a sign-in that has ended, or that the server no
/// longer knows, gets the same 401 as before and creates no incident.
#[sqlx::test(migrations = "./migrations")]
async fn a_finished_sign_in_is_not_an_incident(pool: PgPool) {
    let (app, pool) = test_app(pool).await;
    let login = seed_patient_email_login(&app, &pool).await;
    let access = login["access_token"].as_str().unwrap();
    let body = serde_json::json!({"refresh_token": login["refresh_token"]});
    let left = post(&app, "/api/v1/auth/logout", None, &body).await;
    assert!(left.status().is_success());

    // The phone still holds both tokens and tries them.
    let res = get(&app, "/api/v1/patients/me", Some(access)).await;
    assert_eq!(res.status(), StatusCode::UNAUTHORIZED);
    let answer = json_body(res).await;
    assert_eq!(answer["error"]["code"], "UNAUTHORIZED");
    assert_eq!(
        answer["error"]["message"],
        "This session is no longer available. Please sign in again."
    );
    let ended = post(&app, "/api/v1/auth/refresh", None, &body).await;
    assert_eq!(ended.status(), StatusCode::UNAUTHORIZED);
    let answer = json_body(ended).await;
    assert_eq!(
        answer["error"]["message"],
        "Refresh token has been revoked."
    );

    // An app left over from an account that is gone.
    let body = serde_json::json!({"refresh_token": "a-token-of-another-time"});
    let unknown = post(&app, "/api/v1/auth/refresh", None, &body).await;
    assert_eq!(unknown.status(), StatusCode::UNAUTHORIZED);
    assert_eq!(json_body(unknown).await["error"]["code"], "UNAUTHORIZED");

    settle().await;
    let rows = request_incidents(&pool).await;
    assert!(
        rows.iter().all(|row| row.0 != "CLIENT_REQUEST"),
        "normal answers, no incidents: {rows:?}"
    );
}

/// Many unknown sign-ins from one network are somebody trying: from the 21st
/// within 15 minutes they are recorded, with the same answer to the caller.
/// Another network is not affected.
#[sqlx::test(migrations = "./migrations")]
async fn many_unknown_sign_ins_from_one_network_are_recorded(pool: PgPool) {
    let (app, pool) = test_app(pool).await;
    let network = random_peer();
    let attempt = |peer: ConnectInfo<SocketAddr>| {
        let body = serde_json::json!({"refresh_token": Uuid::new_v4().to_string()});
        let mut request = Request::builder()
            .method("POST")
            .uri("/api/v1/auth/refresh")
            .header("Content-Type", "application/json")
            .body(Body::from(body.to_string()))
            .unwrap();
        request.extensions_mut().insert(peer);
        app.clone().oneshot(request)
    };
    let endpoint = "POST /api/v1/auth/refresh";
    let mut answers = Vec::new();
    for _ in 0..20 {
        answers.push(attempt(network).await.unwrap());
    }
    settle().await;
    let rows = request_incidents(&pool).await;
    assert!(!has_endpoint(&rows, endpoint), "20 are none: {rows:?}");

    answers.push(attempt(network).await.unwrap());
    settle().await;
    let rows = request_incidents(&pool).await;
    let recorded: Vec<_> = rows
        .iter()
        .filter(|row| row.3.as_deref() == Some(endpoint))
        .collect();
    assert_eq!(recorded.len(), 1, "{rows:?}");
    assert_eq!(recorded[0].0, "CLIENT_REQUEST");
    assert_eq!(recorded[0].1, "WARNING");
    for answer in answers {
        assert_eq!(answer.status(), StatusCode::UNAUTHORIZED);
        let answer = json_body(answer).await;
        assert_eq!(
            answer["error"]["message"],
            "Refresh token is invalid, expired, or has been revoked."
        );
    }

    attempt(random_peer()).await.unwrap();
    settle().await;
    let occurrences: i32 =
        sqlx::query_scalar("SELECT occurrence_count FROM system_error_logs WHERE endpoint = $1")
            .bind(endpoint)
            .fetch_one(&pool)
            .await
            .unwrap();
    assert_eq!(occurrences, 1, "another network starts at zero");
}

/// Product owner (2026-12-23): an incident for a refused request names the app
/// that sent it and the account its validly signed token belonged to, and the
/// Admin list shows that account the way the console already names it.
#[sqlx::test(migrations = "./migrations")]
async fn a_refused_request_names_its_app_and_account(pool: PgPool) {
    let (app, pool) = test_app(pool).await;
    // A Patient asks for something only an Admin may see.
    let token = make_token(uid(PATIENT_USER_ID), "PATIENT");
    let mut request = Request::builder()
        .method("GET")
        .uri("/api/v1/admin/system-errors")
        .header("Authorization", format!("Bearer {token}"))
        .header("x-client-type", "PATIENT_FLUTTER")
        .header("x-client-build", "1019")
        .body(Body::empty())
        .unwrap();
    request
        .extensions_mut()
        .insert(ConnectInfo(SocketAddr::from(([127, 0, 0, 1], 12345))));
    let response = app.clone().oneshot(request).await.unwrap();
    assert_eq!(response.status(), StatusCode::FORBIDDEN);

    settle().await;
    let row: (Option<Uuid>, Option<serde_json::Value>) = sqlx::query_as(
        "SELECT impacted_user_id, client_context FROM system_error_logs WHERE endpoint = $1",
    )
    .bind("GET /api/v1/admin/system-errors")
    .fetch_one(&pool)
    .await
    .unwrap();
    assert_eq!(row.0, Some(uid(PATIENT_USER_ID)));
    let client = row.1.expect("the app is recorded");
    assert_eq!(client["client"], "PATIENT_FLUTTER");
    assert_eq!(client["build_number"], "1019");

    let admin = make_token(uid(ADMIN_USER_ID), "ADMIN");
    let res = get(&app, "/api/v1/admin/system-errors", Some(&admin)).await;
    let list = json_body(res).await;
    let account = &list["data"]["impacted_accounts"][PATIENT_USER_ID];
    assert_eq!(account["role"], "PATIENT", "{list}");
    assert!(
        account["name"].as_str().is_some_and(|n| !n.is_empty()),
        "{account}"
    );
}

/// Phase 8 item 10: reuse of a rotated refresh token is an Admin alert (ERROR
/// under SECURITY, on the notification feed), recorded once for the request.
#[sqlx::test(migrations = "./migrations")]
async fn refresh_token_reuse_is_an_actionable_security_alert(pool: PgPool) {
    let (app, pool) = test_app(pool).await;
    let login = seed_patient_email_login(&app, &pool).await;
    let original = login["refresh_token"].as_str().unwrap().to_string();
    let body = serde_json::json!({"refresh_token": original});
    let rotated = post(&app, "/api/v1/auth/refresh", None, &body).await;
    assert_eq!(rotated.status(), StatusCode::OK);
    let reused = post(&app, "/api/v1/auth/refresh", None, &body).await;
    assert_eq!(reused.status(), StatusCode::UNAUTHORIZED);

    settle().await;
    let alert: (Uuid, String, Option<String>) = sqlx::query_as(
        "SELECT id, severity, error_code FROM system_error_logs \
         WHERE subsystem = 'SECURITY' AND error_message LIKE '%SESSION_REFRESH_REUSE_DETECTED%'",
    )
    .fetch_one(&pool)
    .await
    .unwrap();
    assert_eq!(alert.1, "ERROR");
    assert_eq!(alert.2.as_deref(), Some("SECURITY_ALERT"));
    let duplicates: i64 = sqlx::query_scalar(
        "SELECT COUNT(*) FROM system_error_logs WHERE endpoint = 'POST /api/v1/auth/refresh'",
    )
    .fetch_one(&pool)
    .await
    .unwrap();
    assert_eq!(duplicates, 0, "the alert is the only row");

    let admin = make_token(uid(ADMIN_USER_ID), "ADMIN");
    let feed = json_body(get(&app, "/api/v1/admin/notifications", Some(&admin)).await).await;
    let alerted = feed["data"]["items"]
        .as_array()
        .unwrap()
        .iter()
        .any(|item| item["kind"] == "incident" && item["id"] == alert.0.to_string());
    assert!(alerted, "every Admin is notified: {feed}");
}

/// Phase 8 item 11: the rate-limit store failing is recorded at ERROR.
#[sqlx::test(migrations = "./migrations")]
async fn redis_rate_limit_outage_is_actionable(pool: PgPool) {
    let (_, pool, mut state) = test_app_and_state(pool).await;
    let config = deadpool_redis::Config::from_url("redis://127.0.0.1:1/15");
    state.redis.pool = config
        .create_pool(Some(deadpool_redis::Runtime::Tokio1))
        .unwrap();
    let app = create_router(state);
    let body = serde_json::json!({});
    for _ in 0..3 {
        let res = post(&app, "/api/v1/auth/patient/login", None, &body).await;
        assert_eq!(res.status(), StatusCode::SERVICE_UNAVAILABLE);
    }
    settle().await;
    let severities: Vec<String> = sqlx::query_scalar(
        "SELECT severity FROM system_error_logs WHERE error_code = 'RATE_LIMIT_SERVICE_UNAVAILABLE'",
    )
    .fetch_all(&pool)
    .await
    .unwrap();
    assert!(!severities.is_empty(), "the outage is recorded");
    assert!(
        severities.iter().all(|s| s == "ERROR"),
        "a security-critical dependency failure is actionable: {severities:?}"
    );
}

/// Phase 8 item 12 (database half; the panic half is
/// `test_handler_panic_reports_to_system_error_logs`): a PostgreSQL failure
/// is still reported at ERROR.
#[sqlx::test(migrations = "./migrations")]
async fn database_failures_are_still_reported(pool: PgPool) {
    let (app, pool) = test_app(pool).await;
    let app = app.route(
        "/__test_db_failure",
        axum::routing::get(|| async {
            Err::<axum::Json<Value>, _>(hellodoctor_backend::error::AppError::from(
                sqlx::Error::PoolTimedOut,
            ))
        }),
    );
    let res = get(&app, "/__test_db_failure", None).await;
    assert_eq!(res.status(), StatusCode::INTERNAL_SERVER_ERROR);
    settle().await;
    let row: (String, String) = sqlx::query_as(
        "SELECT subsystem, severity FROM system_error_logs WHERE error_code = 'DB_QUERY_FAILED'",
    )
    .fetch_one(&pool)
    .await
    .unwrap();
    assert_eq!(row, ("DATABASE".to_string(), "ERROR".to_string()));
}

/// Phase 8 items 13 and 17: background failures stay visible; a line marked
/// expected never becomes an incident, so expected outcomes cannot come back
/// in through the logging layer; classified security lines alert.
#[sqlx::test(migrations = "./migrations")]
async fn log_lines_follow_their_incident_class(pool: PgPool) {
    let (_app, pool) = test_app(pool).await;
    tracing::warn!(
        target: "hellodoctor_backend::services::incident_probe",
        incident = log_class::EXPECTED,
        "probe: expected outcome"
    );
    tracing::error!(
        target: "hellodoctor_backend::services::incident_probe",
        incident = log_class::EXPECTED,
        "probe: expected outcome at error level"
    );
    tracing::warn!(
        target: "hellodoctor_backend::services::incident_probe",
        incident = log_class::SECURITY_ALERT,
        "probe: security alert"
    );
    tracing::error!(
        target: "hellodoctor_backend::services::incident_probe",
        job = "probe",
        "probe: background job failed"
    );
    settle().await;
    let rows: Vec<(String, String, String)> = sqlx::query_as(
        "SELECT subsystem, severity, error_message FROM system_error_logs \
         WHERE component = 'hellodoctor_backend::services::incident_probe' ORDER BY subsystem",
    )
    .fetch_all(&pool)
    .await
    .unwrap();
    assert_eq!(rows.len(), 2, "{rows:?}");
    let expected_logged = rows.iter().any(|r| r.2.contains("expected outcome"));
    assert!(!expected_logged, "{rows:?}");
    let first = (rows[0].0.as_str(), rows[0].1.as_str());
    let second = (rows[1].0.as_str(), rows[1].1.as_str());
    assert_eq!(first, ("SECURITY", "ERROR"));
    assert_eq!(second, ("SERVER_LOG", "ERROR"));
    assert!(!rows[0].2.contains("incident="), "class not stored as text");
}

fn probe(severity: ErrorSeverity, request: &str) -> ErrorEvent {
    ErrorEvent::new(
        severity,
        "INTERNAL",
        "test::escalation_probe",
        "TEST_ESCALATION",
        "synthetic escalation probe",
        request,
    )
}

async fn occurrences(pool: &PgPool, id: Uuid) -> (i32, String, String) {
    sqlx::query_as("SELECT occurrence_count, severity, status FROM system_error_logs WHERE id = $1")
        .bind(id)
        .fetch_one(pool)
        .await
        .unwrap()
}

/// Phase 8 item 16 and Phase 5: repeats aggregate, an escalation is not lost
/// in deduplication, an acknowledged incident absorbs its repeats, a
/// resolved one that recurs is visible again, and concurrent reports become
/// one row.
#[sqlx::test(migrations = "./migrations")]
async fn repeated_incidents_aggregate_and_escalate(pool: PgPool) {
    let (_app, pool, state) = test_app_and_state(pool).await;
    let db = &state.system_db;
    let first = report_sync(db, probe(ErrorSeverity::Warning, "esc-1"))
        .await
        .unwrap();
    let again = report_sync(db, probe(ErrorSeverity::Warning, "esc-2"))
        .await
        .unwrap();
    assert_eq!(first, again);
    assert_eq!(occurrences(&pool, first).await.0, 2);

    let escalated = report_sync(db, probe(ErrorSeverity::Error, "esc-3"))
        .await
        .unwrap();
    assert_ne!(escalated, first, "an escalation gets its own row");
    assert_eq!(occurrences(&pool, escalated).await.1, "ERROR");
    let lower = report_sync(db, probe(ErrorSeverity::Warning, "esc-4"))
        .await
        .unwrap();
    assert_eq!(lower, escalated, "later repeats count on the newer row");
    assert_eq!(occurrences(&pool, escalated).await.0, 2);

    sqlx::query("UPDATE system_error_logs SET status = 'ACKNOWLEDGED' WHERE id = $1")
        .bind(escalated)
        .execute(&pool)
        .await
        .unwrap();
    let investigating = report_sync(db, probe(ErrorSeverity::Error, "esc-5"))
        .await
        .unwrap();
    assert_eq!(investigating, escalated, "no duplicate OPEN row");
    assert_eq!(
        occurrences(&pool, escalated).await,
        (3, "ERROR".to_string(), "ACKNOWLEDGED".to_string())
    );

    sqlx::query("UPDATE system_error_logs SET status = 'RESOLVED' WHERE id = $1")
        .bind(escalated)
        .execute(&pool)
        .await
        .unwrap();
    let regression = report_sync(db, probe(ErrorSeverity::Error, "esc-6"))
        .await
        .unwrap();
    assert_ne!(regression, escalated, "recurs after resolution: new row");

    let jobs = (0..8).map(|i| {
        let event = ErrorEvent::new(
            ErrorSeverity::Error,
            "INTERNAL",
            "test::concurrent_probe",
            "TEST_CONCURRENT",
            "synthetic concurrent probe",
            format!("concurrent-{i}"),
        );
        report_sync(db, event)
    });
    let ids = futures_util::future::join_all(jobs).await;
    let first_id = ids[0].as_ref().unwrap();
    assert!(ids.iter().all(|id| id.as_ref().unwrap() == first_id));
    assert_eq!(occurrences(&pool, *first_id).await.0, 8);
}

async fn seed_incident(pool: &PgPool, severity: &str, status: &str) -> Uuid {
    let id = Uuid::new_v4();
    sqlx::query(
        "INSERT INTO system_error_logs \
         (id, trace_id, subsystem, component, severity, action_attempted, error_message, \
          error_code, fingerprint, occurrence_count, first_seen_at, last_seen_at, status, logged_at) \
         VALUES ($1, $1::text, 'TEST', 'test::counts', $2, 'test::counts', 'synthetic row', \
          'TEST_COUNTS', $1::text, 1, now(), now(), $3, now())",
    )
    .bind(id)
    .bind(severity)
    .bind(status)
    .execute(pool)
    .await
    .unwrap();
    id
}

/// The Admin page shows 20 incidents at a time (product owner, 2027-01-02):
/// the server searches all of them, also by the name of the account.
#[sqlx::test(migrations = "./migrations")]
async fn incidents_are_searched_and_paged_by_the_server(pool: PgPool) {
    let (app, pool) = test_app(pool).await;
    settle().await;
    let clear = "DELETE FROM system_error_logs";
    sqlx::query(clear).execute(&pool).await.unwrap();
    let doctor = uid(DOCTOR1_USER_ID);
    let mut ids = Vec::new();
    for n in 0..5 {
        let id = seed_incident(&pool, "ERROR", if n < 3 { "OPEN" } else { "RESOLVED" }).await;
        // All at the same instant: the order has to be the same on every page.
        let set = "UPDATE system_error_logs SET last_seen_at = '2027-01-01T08:00:00Z', \
                   error_message = 'Slow answer 100% no. ' || $2::int, \
                   impacted_user_id = CASE WHEN $2::int = 4 THEN $3::uuid END WHERE id = $1";
        let change = sqlx::query(set).bind(id).bind(n).bind(doctor);
        change.execute(&pool).await.unwrap();
        ids.push(id.to_string());
    }
    let name = "UPDATE doctor_profiles SET full_name = 'Achieng Odhiambo' WHERE user_id = $1";
    let name = sqlx::query(name).bind(doctor);
    name.execute(&pool).await.unwrap();

    let admin = make_token(uid(ADMIN_USER_ID), "ADMIN");
    let find = |query: &'static str| {
        let (app, admin) = (app.clone(), admin.clone());
        async move {
            let uri = format!("/api/v1/admin/system-errors?{query}");
            let body = json_body(get(&app, &uri, Some(&admin)).await).await;
            let items = body["data"]["items"].as_array().unwrap().clone();
            let found = items.iter().map(|i| i["id"].as_str().unwrap().to_string());
            let found: Vec<String> = found.collect();
            (found, body["data"]["total"].as_i64().unwrap())
        }
    };
    let mut seen = Vec::new();
    let pages = [
        "page=1&page_size=2",
        "page=2&page_size=2",
        "page=3&page_size=2",
    ];
    for page in pages {
        let (found, total) = find(page).await;
        assert_eq!(total, 5);
        seen.extend(found);
    }
    seen.sort();
    ids.sort();
    assert_eq!(seen, ids, "each one once");

    for (query, expected) in [
        ("search=slow%20ANSWER", 5),
        ("search=no.%203", 1),
        ("search=test_counts&status=OPEN", 3),
        ("search=achieng", 1),
        ("search=%20%20", 5),
        // Signs with a meaning in SQL are only letters here.
        ("search=100%25", 5),
        ("search=_____________________________________", 0),
        ("search=%27%20OR%201%3D1--", 0),
    ] {
        assert_eq!(find(query).await.1, expected, "{query}");
    }
    let long = format!("/api/v1/admin/system-errors?search={}", "a".repeat(151));
    let refused = get(&app, &long, Some(&admin)).await.status();
    assert_eq!(refused, StatusCode::UNPROCESSABLE_ENTITY);
}

/// Phase 8 items 18 and 19: IGNORED rows raise no open, actionable, critical
/// or resolved figure and no alert; the whole-table summary is what Admin
/// Web shows, independent of the page of rows loaded.
#[sqlx::test(migrations = "./migrations")]
async fn ignored_incidents_do_not_inflate_counts_or_alerts(pool: PgPool) {
    let (app, pool) = test_app(pool).await;
    settle().await;
    sqlx::query("DELETE FROM system_error_logs")
        .execute(&pool)
        .await
        .unwrap();
    let open_error = seed_incident(&pool, "ERROR", "OPEN").await;
    let acknowledged = seed_incident(&pool, "CRITICAL", "ACKNOWLEDGED").await;
    seed_incident(&pool, "WARNING", "RESOLVED").await;
    let ignored = seed_incident(&pool, "ERROR", "IGNORED").await;
    let info = seed_incident(&pool, "INFO", "OPEN").await;

    let admin = make_token(uid(ADMIN_USER_ID), "ADMIN");
    let uri = "/api/v1/admin/system-errors?page_size=2";
    let body = json_body(get(&app, uri, Some(&admin)).await).await;
    let data = &body["data"];
    assert_eq!(data["items"].as_array().unwrap().len(), 2, "one page only");
    let summary = &data["summary"];
    for (field, expected) in [
        ("total", 5),
        ("open", 2),
        ("acknowledged", 1),
        ("resolved", 1),
        ("ignored", 1),
        ("unresolved", 3),
        ("actionable_unresolved", 2),
        ("critical_unresolved", 1),
        ("severity_critical", 1),
        ("severity_error", 2),
        ("severity_warning", 1),
        ("severity_info", 1),
    ] {
        assert_eq!(summary[field], expected, "{field}: {summary}");
    }
    assert_eq!(data["open_count"], 2);

    let feed = json_body(get(&app, "/api/v1/admin/notifications", Some(&admin)).await).await;
    let alerted: Vec<String> = feed["data"]["items"]
        .as_array()
        .unwrap()
        .iter()
        .filter(|item| item["kind"] == "incident")
        .map(|item| item["id"].as_str().unwrap().to_string())
        .collect();
    assert!(alerted.contains(&open_error.to_string()), "{alerted:?}");
    assert!(alerted.contains(&acknowledged.to_string()), "{alerted:?}");
    assert!(!alerted.contains(&ignored.to_string()), "{alerted:?}");
    assert!(!alerted.contains(&info.to_string()), "{alerted:?}");
}

/// Phase 8 items 14 and 15: a gateway failure and an app exception alert; one
/// device's timeout and a 5xx the backend already recorded do not.
#[sqlx::test(migrations = "./migrations")]
async fn client_reports_alert_only_without_a_backend_record(pool: PgPool) {
    let (app, pool) = test_app(pool).await;
    let doctor = make_token(uid(DOCTOR1_USER_ID), "DOCTOR");
    let cases = [
        ("CLIENT_TIMEOUT", false, "INFO"),
        ("API_FAILURE", true, "INFO"),
        ("GATEWAY_502", false, "ERROR"),
        ("TypeError", false, "ERROR"),
        ("PUSH_UNREACHABLE", false, "WARNING"),
    ];
    let mut ids = Vec::new();
    for (kind, with_reference, _) in cases {
        let mut report = client_incident_fixture("DOCTOR_WEB");
        report["error_type"] = serde_json::json!(kind);
        if kind == "PUSH_UNREACHABLE" {
            report["screen"] = serde_json::json!("Notifications");
            report["operation"] = serde_json::json!("push_init");
        } else if kind != "TypeError" {
            report["operation"] = serde_json::json!("transport");
            report["route"] = serde_json::json!("GET /api/v1/doctors");
        }
        if with_reference {
            report["backend_reference"] = serde_json::json!(Uuid::new_v4().to_string());
        }
        let res = post(&app, "/api/v1/client-errors", Some(&doctor), &report).await;
        assert_eq!(res.status(), StatusCode::ACCEPTED, "{kind}");
        ids.push(json_body(res).await["data"]["incident_id"].clone());
    }
    for ((kind, _, expected), id) in cases.iter().zip(&ids) {
        let severity: String =
            sqlx::query_scalar("SELECT severity FROM system_error_logs WHERE id = $1::uuid")
                .bind(id.as_str().unwrap())
                .fetch_one(&pool)
                .await
                .unwrap();
        assert_eq!(&severity, expected, "{kind}");
    }
    let admin = make_token(uid(ADMIN_USER_ID), "ADMIN");
    let feed = json_body(get(&app, "/api/v1/admin/notifications", Some(&admin)).await).await;
    let alerted: Vec<Value> = feed["data"]["items"]
        .as_array()
        .unwrap()
        .iter()
        .filter(|item| item["kind"] == "incident")
        .map(|item| item["id"].clone())
        .collect();
    assert!(!alerted.contains(&ids[0]), "a timeout is not an outage");
    assert!(!alerted.contains(&ids[1]), "the backend already alerted");
    assert!(alerted.contains(&ids[2]), "a gateway failure alerts");
    assert!(alerted.contains(&ids[3]), "an app exception alerts");
    assert!(!alerted.contains(&ids[4]), "one phone keeps trying itself");
    let said: String =
        sqlx::query_scalar("SELECT error_message FROM system_error_logs WHERE id = $1::uuid")
            .bind(ids[4].as_str().unwrap())
            .fetch_one(&pool)
            .await
            .unwrap();
    assert!(said.contains("Screen: Notifications, action: push_init."));
}

/// Reports that Google refused the app on this account's phone; returns the
/// incident's id, severity and text.
async fn push_refused(
    app: &axum::Router,
    pool: &PgPool,
    client: &str,
    token: &str,
) -> (Uuid, String, String) {
    let mut report = client_incident_fixture(client);
    report["error_type"] = serde_json::json!("PUSH_REFUSED");
    report["screen"] = serde_json::json!("Notifications");
    report["operation"] = serde_json::json!("push_init");
    let res = post(app, "/api/v1/client-errors", Some(token), &report).await;
    assert_eq!(res.status(), StatusCode::ACCEPTED);
    let body = json_body(res).await;
    let id = uid(body["data"]["incident_id"].as_str().unwrap());
    let (severity, said): (String, String) =
        sqlx::query_as("SELECT severity, error_message FROM system_error_logs WHERE id = $1")
            .bind(id)
            .fetch_one(pool)
            .await
            .unwrap();
    (id, severity, said)
}

/// The app stores' own test phones have no working notification service, and
/// every new version is tried on them. What else goes wrong there still counts.
#[sqlx::test(migrations = "./migrations")]
async fn a_store_test_phone_without_notices_is_no_incident(pool: PgPool) {
    let (app, pool) = test_app(pool).await;
    let sql = "UPDATE users SET is_play_review = true WHERE id = ANY($1)";
    let store = vec![uid(DOCTOR1_USER_ID), uid(DOCTOR2_USER_ID)];
    sqlx::query(sql).bind(&store).execute(&pool).await.unwrap();
    let care = "DOCTOR_FLUTTER";
    for kind in ["PUSH_REFUSED", "PUSH_FAILED"] {
        for user in [DOCTOR1_USER_ID, DOCTOR2_USER_ID] {
            let mut report = client_incident_fixture(care);
            report["error_type"] = serde_json::json!(kind);
            report["screen"] = serde_json::json!("Notifications");
            report["operation"] = serde_json::json!("push_init");
            let token = make_token(uid(user), "DOCTOR");
            let res = post(&app, "/api/v1/client-errors", Some(&token), &report).await;
            assert_eq!(res.status(), StatusCode::ACCEPTED);
            let body = json_body(res).await;
            assert_eq!(body["data"]["incident_id"], Value::Null, "{kind}");
        }
    }
    let logged = "SELECT count(*) FROM system_error_logs WHERE subsystem = 'DOCTOR_FLUTTER'";
    let count = || sqlx::query_scalar::<_, i64>(logged).fetch_one(&pool);
    assert_eq!(count().await.unwrap(), 0);

    let report = client_incident_fixture(care);
    let token = make_token(uid(DOCTOR1_USER_ID), "DOCTOR");
    let res = post(&app, "/api/v1/client-errors", Some(&token), &report).await;
    assert_eq!(res.status(), StatusCode::ACCEPTED);
    assert_eq!(count().await.unwrap(), 1, "another fault is kept");
}

/// Google refusing the app on one phone is that phone's fault as a rule: a
/// warning. Refused on a second account's phone within a day, the app's key
/// may be wrong: that alerts.
#[sqlx::test(migrations = "./migrations")]
async fn google_refusing_a_second_phone_alerts(pool: PgPool) {
    let (app, pool) = test_app(pool).await;
    let first = make_token(uid(DOCTOR1_USER_ID), "DOCTOR");
    let second = make_token(uid(DOCTOR2_USER_ID), "DOCTOR");
    let patient = make_token(uid(PATIENT_USER_ID), "PATIENT");
    let care = "DOCTOR_FLUTTER";

    let (alone, severity, said) = push_refused(&app, &pool, care, &first).await;
    assert_eq!(severity, "WARNING");
    assert!(said.contains("on this phone"), "{said}");
    let again = push_refused(&app, &pool, care, &first).await;
    assert_eq!((again.0, again.1.as_str()), (alone, "WARNING"));
    let other_app = push_refused(&app, &pool, "PATIENT_FLUTTER", &patient).await;
    assert_eq!(other_app.1, "WARNING", "another app has another key");

    // The first phone's report is more than a day old.
    sqlx::query(
        "UPDATE system_error_logs SET last_seen_at = now() - interval '25 hours' WHERE id = $1",
    )
    .bind(alone)
    .execute(&pool)
    .await
    .unwrap();
    let later = push_refused(&app, &pool, care, &second).await;
    assert_eq!(later.1, "WARNING");

    // Both within a day: an incident of its own, and the Admin is alerted.
    let (both, severity, said) = push_refused(&app, &pool, care, &first).await;
    assert_eq!(severity, "ERROR");
    assert!(said.contains("more than one phone"), "{said}");
    assert!(said.ends_with("action: push_init."), "{said}");
    let admin = make_token(uid(ADMIN_USER_ID), "ADMIN");
    let feed = json_body(get(&app, "/api/v1/admin/notifications", Some(&admin)).await).await;
    let alerted = |id: Uuid| {
        let (items, id) = (feed["data"]["items"].as_array().unwrap(), id.to_string());
        items.iter().any(|item| item["id"] == id)
    };
    assert!(alerted(both), "{feed}");
    assert!(!alerted(later.0) && !alerted(other_app.0), "{feed}");

    // Set aside by an Admin, earlier refusals no longer count.
    sqlx::query("UPDATE system_error_logs SET status = 'IGNORED' WHERE subsystem = $1")
        .bind(care)
        .execute(&pool)
        .await
        .unwrap();
    let after = push_refused(&app, &pool, care, &second).await;
    assert_eq!(after.1, "WARNING");
}

/// A missing profile picture is an ordinary answer (the apps fall back to
/// initials): still 404 RESOURCE_NOT_FOUND with the same message, but no
/// incident (production showed it in the Admin incident list, 2026-12-15).
#[sqlx::test(migrations = "./migrations")]
async fn missing_profile_picture_creates_no_incident(pool: PgPool) {
    let (app, pool) = test_app(pool).await;
    let patient = make_token(uid(PATIENT_USER_ID), "PATIENT");
    let response = get(&app, "/api/v1/patients/me/photo", Some(&patient)).await;
    assert_eq!(response.status(), StatusCode::NOT_FOUND);
    let body = json_body(response).await;
    assert_eq!(body["error"]["code"], "RESOURCE_NOT_FOUND");
    assert_eq!(body["error"]["message"], "No profile picture is set.");
    settle().await;
    assert!(!has_endpoint(
        &request_incidents(&pool).await,
        "GET /api/v1/patients/me/photo"
    ));
}

// Bug audit backend 6 (2026-12-23): incidents are stored under their request
// id, which a client chooses (X-Request-Id). Sending one id on every request
// made every later incident's insert fail, hiding it and its alert.
#[sqlx::test(migrations = "./migrations")]
async fn a_reused_request_id_does_not_hide_later_incidents(pool: PgPool) {
    let (_app, pool, state) = test_app_and_state(pool).await;
    let reused = Uuid::new_v4().to_string();
    let event = |code: &'static str| {
        ErrorEvent::new(
            ErrorSeverity::Error,
            "SECURITY",
            "test::reused_request_id",
            code,
            "synthetic incident under a reused request id",
            reused.clone(),
        )
    };
    let first = report_sync(&state.system_db, event("TEST_REUSED_ID_A"))
        .await
        .unwrap();
    let second = report_sync(&state.system_db, event("TEST_REUSED_ID_B"))
        .await
        .expect("a later incident under the same request id is stored");
    assert_ne!(first, second);
    let traces: Vec<String> =
        sqlx::query_scalar("SELECT trace_id FROM system_error_logs WHERE id = ANY($1)")
            .bind(vec![first, second])
            .fetch_all(&pool)
            .await
            .unwrap();
    assert_eq!(traces.len(), 2);
    assert!(traces.iter().all(|t| t.starts_with(&reused)), "{traces:?}");
}

/// Runs the clean-up of old chats once while every connection of the
/// background jobs is taken, and returns whether it finished.
async fn run_while_busy(jobs: &Jobs, state: &AppState) -> bool {
    let mut taken = Vec::new();
    for _ in 0..state.system_db.options().get_max_connections() {
        taken.push(state.system_db.acquire().await.unwrap());
    }
    run_clean_up(jobs, state).await
}

async fn run_clean_up(jobs: &Jobs, state: &AppState) -> bool {
    let work = consultation_trace::maintenance(state);
    jobs.run("consultation_trace", JOB_LIMIT, work).await
}

async fn job_incidents(pool: &PgPool) -> Vec<(String, String, i32)> {
    settle().await;
    sqlx::query_as(
        "SELECT severity, error_message, occurrence_count FROM system_error_logs \
         WHERE component = 'hellodoctor_backend::services::background' ORDER BY logged_at",
    )
    .fetch_all(pool)
    .await
    .unwrap()
}

/// A background job that finds no free database connection runs again a minute
/// later: one missed round is no incident, a second one in a row is. Every
/// other failure is recorded the first time.
#[sqlx::test(migrations = "./migrations")]
async fn one_round_without_a_connection_is_not_an_incident(pool: PgPool) {
    let (_app, pool, state) = test_app_and_state(pool).await;
    let jobs = Jobs::new();

    assert!(!run_while_busy(&jobs, &state).await);
    assert!(job_incidents(&pool).await.is_empty());
    assert!(run_clean_up(&jobs, &state).await, "the next round works");
    assert!(!run_while_busy(&jobs, &state).await);
    assert!(job_incidents(&pool).await.is_empty(), "again a single one");

    assert!(!run_while_busy(&jobs, &state).await);
    let rows = job_incidents(&pool).await;
    assert_eq!(rows.len(), 1, "{rows:?}");
    assert_eq!((rows[0].0.as_str(), rows[0].2), ("ERROR", 1));
    assert!(rows[0].1.contains("consultation_trace"), "{rows:?}");

    let broken = async { Err::<(), _>(AppError::internal("synthetic".into())) };
    assert!(!jobs.run("another_job", JOB_LIMIT, broken).await);
    let rows = job_incidents(&pool).await;
    let recorded: i32 = rows.iter().map(|r| r.2).sum();
    assert_eq!(recorded, 2, "{rows:?}");
}
