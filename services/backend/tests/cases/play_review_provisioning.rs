//! `play-review.sh provision` (deploy/single-vm/play-review-provision.sql)
//! against a fully migrated database: the accounts it creates sign in through
//! the ordinary endpoints with the backend's own password check, start
//! pending, stay in the review group, and nothing else is touched; a clash
//! leaves the database unchanged.
//!
//! Runs the real script (`play-review.sh hash`, the `argon2` tool) and the
//! real SQL file through `psql`. CI installs both and sets
//! PLAY_REVIEW_PROVISION_TEST=1; elsewhere these tests are skipped.

use super::*;
use hellodoctor_backend::config::PlayReviewLogin;
use std::io::Write as _;
use std::process::{Command, Stdio};

const SCRIPT: &str = "../../deploy/single-vm/play-review.sh";
const SQL: &str = "../../deploy/single-vm/play-review-provision.sql";
const CODE: &str = "730418";

struct Account {
    role: &'static str,
    email: &'static str,
    phone: &'static str,
    password: &'static str,
}

const ACCOUNTS: [Account; 3] = [
    Account {
        role: "patient",
        email: "provision.patient@example.test",
        phone: "+254700999001",
        password: "Prov-Patient-2026!",
    },
    Account {
        role: "doctor",
        email: "provision.doctor@example.test",
        phone: "+254700999002",
        password: "Prov-Doctor-2026!",
    },
    Account {
        role: "peer",
        email: "provision.peer@example.test",
        phone: "+254700999003",
        password: "Prov-Peer-2026!",
    },
];

fn enabled() -> bool {
    let on = std::env::var("PLAY_REVIEW_PROVISION_TEST").as_deref() == Ok("1");
    if !on {
        eprintln!("PLAY_REVIEW_PROVISION_TEST not set; skipping (needs psql and argon2)");
    }
    on
}

/// `play-review.sh hash`: the exact hashing `provision` uses.
fn script_hash(password: &str) -> String {
    let mut child = Command::new("bash")
        .args([SCRIPT, "hash"])
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .spawn()
        .expect("bash");
    child
        .stdin
        .take()
        .unwrap()
        .write_all(password.as_bytes())
        .unwrap();
    let out = child.wait_with_output().unwrap();
    assert!(out.status.success(), "play-review.sh hash failed");
    String::from_utf8(out.stdout).unwrap().trim().to_string()
}

/// Runs play-review-provision.sql with psql, as `provision` does.
async fn run_provision(pool: &PgPool) -> std::process::Output {
    let db: String = sqlx::query_scalar("SELECT current_database()")
        .fetch_one(pool)
        .await
        .unwrap();
    let base = std::env::var("DATABASE_URL").unwrap();
    let url = format!("{}/{db}", base.rsplit_once('/').unwrap().0);
    let mut cmd = Command::new("psql");
    cmd.arg(url).args(["-X", "-q", "-v", "ON_ERROR_STOP=1"]);
    for a in &ACCOUNTS {
        cmd.arg("-v").arg(format!("{}_email={}", a.role, a.email));
        cmd.arg("-v").arg(format!("{}_phone={}", a.role, a.phone));
        cmd.arg("-v")
            .arg(format!("{}_hash={}", a.role, script_hash(a.password)));
    }
    cmd.arg("-f").arg(SQL).output().expect("psql")
}

/// Every account other than the three review accounts, as JSON text.
async fn other_users(pool: &PgPool) -> String {
    sqlx::query_scalar(
        "SELECT COALESCE(json_agg(u ORDER BY u.id)::text, '[]') FROM ( \
           SELECT id, phone_number, email, password_hash, role, is_active, is_verified, \
                  is_play_review, updated_at FROM users \
            WHERE lower(COALESCE(email, '')) <> ALL (ARRAY['provision.patient@example.test', \
                  'provision.doctor@example.test', 'provision.peer@example.test'])) u",
    )
    .fetch_one(pool)
    .await
    .unwrap()
}

async fn review_snapshot(pool: &PgPool) -> String {
    sqlx::query_scalar(
        "SELECT COALESCE(json_agg(u ORDER BY u.email)::text, '[]') FROM ( \
           SELECT id, email, password_hash, role, is_verified, is_play_review, updated_at \
             FROM users WHERE is_play_review) u",
    )
    .fetch_one(pool)
    .await
    .unwrap()
}

fn review_config() -> AppConfig {
    let mut config = test_config();
    config.dev_auth_otp_enabled = false;
    config.play_review = Some(PlayReviewLogin {
        emails: ACCOUNTS.iter().map(|a| a.email.to_string()).collect(),
        code: CODE.into(),
        until: Utc::now() + Duration::days(30),
    });
    config
}

fn list_ids(body: &Value) -> Vec<String> {
    body["data"]
        .as_array()
        .unwrap_or_else(|| panic!("expected a list in `data`, got: {body}"))
        .iter()
        .map(|d| d["id"].as_str().unwrap().to_string())
        .collect()
}

async fn sign_in(app: &axum::Router, account: &Account) -> Value {
    let (login, verify, token_field) = if account.role == "patient" {
        (
            "/api/v1/auth/patient/login",
            "/api/v1/auth/patient/verify-otp",
            "challenge_token",
        )
    } else {
        (
            "/api/v1/auth/care/login",
            "/api/v1/auth/care/verify-otp",
            "session_token",
        )
    };
    let started = post(
        app,
        login,
        None,
        &serde_json::json!({"email": account.email, "password": account.password}),
    )
    .await;
    assert_eq!(
        started.status(),
        StatusCode::OK,
        "{} password step",
        account.role
    );
    let started = json_body(started).await;
    let verified = post(
        app,
        verify,
        None,
        &serde_json::json!({token_field: started["data"][token_field], "otp_code": CODE}),
    )
    .await;
    assert_eq!(
        verified.status(),
        StatusCode::OK,
        "{} code step",
        account.role
    );
    json_body(verified).await["data"].clone()
}

#[sqlx::test(migrations = "./migrations")]
async fn provisioned_review_accounts_sign_in_pending_and_isolated(pool: PgPool) {
    if !enabled() {
        return;
    }
    let (_, pool, state) = test_app_and_state_with_config(pool, review_config()).await;
    let app = hellodoctor_backend::api::create_router(state);
    let others_before = other_users(&pool).await;

    let out = run_provision(&pool).await;
    assert!(
        out.status.success(),
        "provision failed: {}",
        String::from_utf8_lossy(&out.stderr)
    );

    // Created as review accounts, with the sign-up state of each role.
    let rows: Vec<(String, String, bool, bool, String)> = sqlx::query_as(
        "SELECT lower(u.email), u.role::text, u.is_verified, u.is_play_review, u.password_hash \
           FROM users u WHERE lower(u.email) LIKE 'provision.%@example.test' ORDER BY u.email",
    )
    .fetch_all(&pool)
    .await
    .unwrap();
    assert_eq!(rows.len(), 3);
    for (email, role, verified, review, hash) in &rows {
        let account = ACCOUNTS.iter().find(|a| a.email == email.as_str()).unwrap();
        assert!(*review, "{email} is a review account from creation");
        assert_eq!(role, &account.role.to_uppercase());
        assert_eq!(
            *verified,
            role == "PATIENT",
            "{email} is_verified as at sign-up"
        );
        assert!(
            hellodoctor_backend::crypto::verify_password(account.password, hash),
            "{email}: the backend accepts the script's Argon2id hash"
        );
    }
    let (doctor_id, status, doctor_verified, license): (Uuid, String, bool, String) =
        sqlx::query_as(
            "SELECT d.id, d.professional_verification_status::text, d.is_verified, d.license_number \
               FROM doctor_profiles d JOIN users u ON u.id = d.user_id \
              WHERE lower(u.email) = 'provision.doctor@example.test'",
        )
        .fetch_one(&pool)
        .await
        .unwrap();
    assert_eq!(
        (status.as_str(), doctor_verified, license.as_str()),
        ("PENDING", false, "GPLAY-REVIEW-DEMO")
    );
    let (peer_id, approval): (Uuid, String) = sqlx::query_as(
        "SELECT p.id, p.approval_status FROM peer_profiles p JOIN users u ON u.id = p.user_id \
          WHERE lower(u.email) = 'provision.peer@example.test'",
    )
    .fetch_one(&pool)
    .await
    .unwrap();
    assert_eq!(approval, "PENDING");

    // The current legal documents of each role, with the registry's hashes.
    let accepted: Vec<(String, i64, i64)> = sqlx::query_as(
        "SELECT u.role::text, count(*), count(*) FILTER (WHERE l.document_hash = d.document_hash \
                AND d.is_current) \
           FROM legal_acceptances l JOIN users u ON u.id = l.user_id \
           JOIN legal_documents d ON d.document_type = l.document_type AND d.version = l.document_version \
          WHERE u.is_play_review GROUP BY u.role ORDER BY 1",
    )
    .fetch_all(&pool)
    .await
    .unwrap();
    let required: i64 =
        sqlx::query_scalar("SELECT count(*) FROM legal_documents WHERE is_current AND required")
            .fetch_one(&pool)
            .await
            .unwrap();
    assert_eq!(
        accepted,
        vec![
            ("DOCTOR".to_string(), required, required),
            ("PATIENT".to_string(), 3, 3),
            ("PEER".to_string(), 3, 3)
        ]
    );
    let audits: i64 = sqlx::query_scalar(
        "SELECT count(*) FROM audit_events WHERE action = 'PLAY_REVIEW_ACCOUNT_PROVISIONED'",
    )
    .fetch_one(&pool)
    .await
    .unwrap();
    assert_eq!(audits, 3);

    // Ordinary accounts are untouched.
    assert_eq!(other_users(&pool).await, others_before);

    // They sign in through the ordinary endpoints with the review code.
    let patient = sign_in(&app, &ACCOUNTS[0]).await;
    assert_eq!(patient["user"]["role"], "PATIENT");
    assert_eq!(sign_in(&app, &ACCOUNTS[1]).await["user"]["role"], "DOCTOR");
    assert_eq!(sign_in(&app, &ACCOUNTS[2]).await["user"]["role"], "PEER");
    let review_patient = patient["access_token"].as_str().unwrap().to_string();

    // Approval stays with Admin; after it, only review accounts see them.
    let admin = token_for_real_role(&pool, "ADMIN").await;
    assert_eq!(
        post(
            &app,
            &format!("/api/v1/admin/doctors/{doctor_id}/verify"),
            Some(&admin),
            &serde_json::json!({"note": "Google Play review account"})
        )
        .await
        .status(),
        StatusCode::OK
    );
    assert_eq!(
        post(
            &app,
            &format!("/api/v1/admin/peers/{peer_id}/approve"),
            Some(&admin),
            &serde_json::json!({})
        )
        .await
        .status(),
        StatusCode::OK
    );
    let real_patient = make_token(uid(PATIENT_USER_ID), "PATIENT");
    let doctors = |token: String| {
        let app = app.clone();
        async move { list_ids(&json_body(get(&app, "/api/v1/doctors", Some(&token)).await).await) }
    };
    let peers = |token: String| {
        let app = app.clone();
        async move { list_ids(&json_body(get(&app, "/api/v1/peers", Some(&token)).await).await) }
    };
    assert!(!doctors(real_patient.clone())
        .await
        .contains(&doctor_id.to_string()));
    assert_eq!(
        doctors(review_patient.clone()).await,
        vec![doctor_id.to_string()]
    );
    assert!(!peers(real_patient).await.contains(&peer_id.to_string()));
    assert_eq!(peers(review_patient).await, vec![peer_id.to_string()]);

    // A second run never overwrites: it fails and changes nothing.
    let review_before = review_snapshot(&pool).await;
    let others_before = other_users(&pool).await;
    let again = run_provision(&pool).await;
    assert!(!again.status.success(), "a second run must refuse");
    assert!(
        String::from_utf8_lossy(&again.stderr).contains("already uses"),
        "{}",
        String::from_utf8_lossy(&again.stderr)
    );
    assert_eq!(review_snapshot(&pool).await, review_before);
    assert_eq!(other_users(&pool).await, others_before);
}

#[sqlx::test(migrations = "./migrations")]
async fn provisioning_is_all_or_nothing(pool: PgPool) {
    if !enabled() {
        return;
    }
    let (_, pool) = test_app_with_config(pool, review_config()).await;
    // An ordinary account already holds the doctor's phone number.
    sqlx::query("UPDATE users SET phone_number = $1 WHERE id = $2")
        .bind(ACCOUNTS[1].phone)
        .bind(uid(PATIENT_USER_ID))
        .execute(&pool)
        .await
        .unwrap();
    let others_before = other_users(&pool).await;
    let out = run_provision(&pool).await;
    assert!(!out.status.success());
    assert!(String::from_utf8_lossy(&out.stderr).contains("already uses phone"));
    let created: i64 = sqlx::query_scalar(
        "SELECT count(*) FROM users WHERE lower(email) LIKE 'provision.%@example.test'",
    )
    .fetch_one(&pool)
    .await
    .unwrap();
    assert_eq!(created, 0, "no account is created when one of them clashes");
    assert_eq!(other_users(&pool).await, others_before);
}
