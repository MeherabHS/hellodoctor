//! One email belongs to one account and so to one role (product-owner
//! instruction 2026-11-15): the same address can't be a Patient and a
//! Doctor, or a Peer Navigator and either, in any letter case, including
//! when a patient's emailed-code sign-up finishes after another role took
//! the address (migration `20261222000011_users_email_one_account`).
//! Since 2026-12-28 the answer to such a sign-up is the same as to any other;
//! only an email to the address itself says that it already has an account.

use super::*;
use async_trait::async_trait;
use hellodoctor_backend::services::email_transport::{EmailMessage, EmailOutcome, EmailTransport};
use std::sync::Mutex;

/// Keeps who was sent which subject.
#[derive(Default)]
struct Mailbox(Mutex<Vec<(String, String)>>);

#[async_trait]
impl EmailTransport for Mailbox {
    fn is_configured(&self) -> bool {
        true
    }
    async fn send_email(&self, message: &EmailMessage<'_>) -> EmailOutcome {
        let mail = (message.recipient.to_string(), message.subject.to_string());
        self.0.lock().unwrap().push(mail);
        EmailOutcome::SentToProvider {
            provider_message_id: None,
        }
    }
}

impl Mailbox {
    /// The subject of the next email to `address`, which may still be on its
    /// way after the answer.
    async fn next_to(&self, address: &str) -> String {
        for _ in 0..100 {
            let subject = {
                let mut mails = self.0.lock().unwrap();
                let at = mails.iter().position(|(to, _)| to == address);
                at.map(|at| mails.remove(at).1)
            };
            if let Some(subject) = subject {
                return subject;
            }
            tokio::time::sleep(std::time::Duration::from_millis(50)).await;
        }
        panic!("no email to {address}");
    }
}

/// An answer without what differs between any two sign-ups: ids and codes.
async fn outline(response: axum::http::Response<Body>) -> (StatusCode, Value) {
    fn blank(value: &Value) -> Value {
        match value {
            Value::Object(fields) => fields
                .iter()
                .map(|(name, value)| (name.clone(), blank(value)))
                .collect(),
            Value::String(text) if Uuid::parse_str(text).is_ok() => "an id".into(),
            Value::String(text) if text.len() == 6 => "a code".into(),
            other => other.clone(),
        }
    }
    let status = response.status();
    (status, blank(&json_body(response).await))
}

fn doctor_payload(email: &str, phone: &str, license: &str) -> Value {
    serde_json::json!({
        "full_name": "Dr. Synthetic Unique",
        "license_number": license,
        "phone_number": phone,
        "email": email,
        "password": "Str0ng!Passw0rd9",
        "primary_specialty": "General Practice",
        "experience_years": 3,
        "current_hospital": "Fictional Clinic",
        "qualifications": ["MBChB"],
        "residential_address": "Nairobi",
        "accepted_documents": [
            {"type": "DOCTOR_TERMS", "version": "2.2"},
            {"type": "PRIVACY_NOTICE", "version": "1.2"},
            {"type": "PROFESSIONAL_VERIFICATION_DECLARATION", "version": "1.0-afyamkononi"},
            {"type": "TELEMEDICINE_PRACTITIONER_POLICY", "version": "1.0-afyamkononi"}
        ]
    })
}

async fn peer_payload(pool: &PgPool, email: &str, phone: &str) -> Value {
    let rows: Vec<(String, String)> = sqlx::query_as(
        "SELECT document_type::text, version FROM legal_documents WHERE is_current \
         AND document_type::text IN ('PEER_TERMS','PEER_PRIVACY_NOTICE','PEER_CONDUCT_SAFEGUARDING')",
    )
    .fetch_all(pool)
    .await
    .unwrap();
    serde_json::json!({
        "full_name": "Synthetic Peer",
        "email": email,
        "phone_number": phone,
        "password": "Peer-Navigator-2026!",
        "county": "Kisumu",
        "organization": "Kisumu Youth Centre",
        "accepted_documents": rows.into_iter()
            .map(|(t, v)| serde_json::json!({"type": t, "version": v}))
            .collect::<Vec<_>>()
    })
}

async fn accounts_with(pool: &PgPool, email: &str) -> i64 {
    sqlx::query_scalar("SELECT count(*) FROM users WHERE lower(email) = lower($1)")
        .bind(email)
        .fetch_one(pool)
        .await
        .unwrap()
}

async fn finish_patient_signup(app: &axum::Router, pool: &PgPool, started: &Value) -> StatusCode {
    post(
        app,
        "/api/v1/auth/patient/verify-otp",
        None,
        &serde_json::json!({
            "challenge_token": started["data"]["challenge_token"],
            "otp_code": started["data"]["debug_otp_code"],
            "accepted_documents": current_patient_acceptances(pool).await
        }),
    )
    .await
    .status()
}

#[sqlx::test(migrations = "./migrations")]
async fn one_email_is_one_account_across_patient_doctor_and_peer(pool: PgPool) {
    let (app, pool) = test_app(pool).await;

    // A Doctor's email can't become a Patient or a Peer, in any case.
    let doctor_email = "one.role.doctor@example.test";
    let created = post(
        &app,
        "/api/v1/auth/doctor/register",
        None,
        &doctor_payload(doctor_email, "0719999101", "SYNTH-KE-1101"),
    )
    .await;
    assert_eq!(created.status(), StatusCode::CREATED);
    let patient =
        patient_email_registration(&app, "One.Role.Doctor@Example.test", "+254719999102").await;
    assert_eq!(patient.status(), StatusCode::OK);
    // The code shown in development is worth nothing here.
    let started = json_body(patient).await;
    assert_eq!(
        finish_patient_signup(&app, &pool, &started).await,
        StatusCode::UNAUTHORIZED
    );
    let peer = post(
        &app,
        "/api/v1/auth/peer/register",
        None,
        &peer_payload(&pool, "ONE.ROLE.DOCTOR@EXAMPLE.TEST", "0719999103").await,
    )
    .await;
    assert_eq!(peer.status(), StatusCode::CREATED);
    assert_eq!(accounts_with(&pool, doctor_email).await, 1);

    // A Peer's email can't become a Doctor or a Patient.
    let peer_email = "one.role.peer@example.test";
    let peer = post(
        &app,
        "/api/v1/auth/peer/register",
        None,
        &peer_payload(&pool, peer_email, "0719999104").await,
    )
    .await;
    assert_eq!(peer.status(), StatusCode::CREATED);
    let doctor = post(
        &app,
        "/api/v1/auth/doctor/register",
        None,
        &doctor_payload("One.Role.Peer@example.test", "0719999105", "SYNTH-KE-1105"),
    )
    .await;
    assert_eq!(doctor.status(), StatusCode::CREATED);
    let patient = patient_email_registration(&app, peer_email, "+254719999106").await;
    assert_eq!(patient.status(), StatusCode::OK);
    assert_eq!(accounts_with(&pool, peer_email).await, 1);

    // A Patient's email (once sign-up completes) can't become a Doctor or Peer.
    let patient_email = "one.role.patient@example.test";
    let started =
        json_body(patient_email_registration(&app, patient_email, "+254719999107").await).await;
    assert_eq!(
        finish_patient_signup(&app, &pool, &started).await,
        StatusCode::OK
    );
    let doctor = post(
        &app,
        "/api/v1/auth/doctor/register",
        None,
        &doctor_payload(patient_email, "0719999108", "SYNTH-KE-1108"),
    )
    .await;
    assert_eq!(doctor.status(), StatusCode::CREATED);
    let peer = post(
        &app,
        "/api/v1/auth/peer/register",
        None,
        &peer_payload(&pool, patient_email, "0719999109").await,
    )
    .await;
    assert_eq!(peer.status(), StatusCode::CREATED);
    assert_eq!(accounts_with(&pool, patient_email).await, 1);

    // Only the first of each left anything behind.
    let accounts: i64 =
        sqlx::query_scalar("SELECT count(*) FROM users WHERE phone_number LIKE '%7199991__'")
            .fetch_one(&pool)
            .await
            .unwrap();
    assert_eq!(accounts, 3);
}

/// Known or not, an email address and a phone number get the same answer on
/// every sign-up; the difference reaches only the mailbox.
#[sqlx::test(migrations = "./migrations")]
async fn a_sign_up_does_not_say_who_has_an_account(pool: PgPool) {
    let (_, pool, mut state) = test_app_and_state(pool).await;
    let mut config = (*state.config).clone();
    config.dev_auth_otp_enabled = false;
    state.config = std::sync::Arc::new(config);
    let mailbox = std::sync::Arc::new(Mailbox::default());
    state.email_transport = mailbox.clone();
    let app = hellodoctor_backend::api::create_router(state);
    let (known, phone) = ("known.address@example.test", "0719999401");
    const HAS_ACCOUNT: &str = "You already have an AfyaMkononi account.";
    const NOT_FINISHED: &str = "Your AfyaMkononi sign-up is not finished.";

    let doctor = |email: &str, phone: &str, licence: &str| {
        let form = doctor_payload(email, phone, licence);
        let app = app.clone();
        async move { outline(post(&app, "/api/v1/auth/doctor/register", None, &form).await).await }
    };
    let new = doctor(known, phone, "SYNTH-KE-1401").await;
    assert_eq!(new.0, StatusCode::CREATED);
    mailbox.next_to(known).await;
    assert_eq!(doctor(known, "0719999402", "SYNTH-KE-1402").await, new);
    assert_eq!(mailbox.next_to(known).await, HAS_ACCOUNT);
    let other = "other.doctor@example.test";
    assert_eq!(doctor(other, phone, "SYNTH-KE-1403").await, new);
    assert_eq!(mailbox.next_to(other).await, NOT_FINISHED);

    let peer = |email: &str, phone: &str| {
        let (app, pool) = (app.clone(), pool.clone());
        let (email, phone) = (email.to_string(), phone.to_string());
        async move {
            let form = peer_payload(&pool, &email, &phone).await;
            outline(post(&app, "/api/v1/auth/peer/register", None, &form).await).await
        }
    };
    let new = peer("new.peer@example.test", "0719999404").await;
    assert_eq!(new.0, StatusCode::CREATED);
    assert_eq!(peer(known, "0719999405").await, new);
    assert_eq!(mailbox.next_to(known).await, HAS_ACCOUNT);
    let other = "other.peer@example.test";
    assert_eq!(peer(other, phone).await, new);
    assert_eq!(mailbox.next_to(other).await, NOT_FINISHED);

    let fresh = "new.patient@example.test";
    let new = outline(patient_email_registration(&app, fresh, "+254719999406").await).await;
    assert_eq!(new.0, StatusCode::OK);
    let taken = patient_email_registration(&app, known, "+254719999407").await;
    assert_eq!(outline(taken).await, new);
    assert_eq!(mailbox.next_to(known).await, HAS_ACCOUNT);
    let other = "other.patient@example.test";
    let taken = patient_email_registration(&app, other, "+254719999401").await;
    let taken = json_body(taken).await;
    assert_eq!(mailbox.next_to(other).await, NOT_FINISHED);
    // A wrong code gets the usual answer, too.
    let guess = serde_json::json!({
        "challenge_token": taken["data"]["challenge_token"],
        "otp_code": "000000",
        "accepted_documents": current_patient_acceptances(&pool).await
    });
    let refused = post(&app, "/api/v1/auth/patient/verify-otp", None, &guess).await;
    assert_eq!(refused.status(), StatusCode::UNAUTHORIZED);
    assert_eq!(accounts_with(&pool, known).await, 1);
    for address in [
        other,
        "other.peer@example.test",
        "other.doctor@example.test",
    ] {
        assert_eq!(accounts_with(&pool, address).await, 0);
    }
}

/// Anyone can type any address into the form, so its owner hears it only a
/// few times a day.
#[sqlx::test(migrations = "./migrations")]
async fn an_address_is_told_three_times_a_day_at_most(pool: PgPool) {
    use hellodoctor_backend::email_delivery::{tell_sign_up_not_finished, TransactionalEmailKind};
    use hellodoctor_backend::services::email_templates::AlreadyTaken;

    let (_, _pool, mut state) = test_app_and_state(pool).await;
    let mailbox = std::sync::Arc::new(Mailbox::default());
    state.email_transport = mailbox.clone();
    let kind = TransactionalEmailKind::PeerApplicationReceived;
    let address = "often.typed@example.test";
    for _ in 0..3 {
        tell_sign_up_not_finished(&state, address.into(), AlreadyTaken::Email, kind);
        mailbox.next_to(address).await;
    }
    tell_sign_up_not_finished(&state, address.into(), AlreadyTaken::Email, kind);
    tokio::time::sleep(std::time::Duration::from_millis(500)).await;
    assert!(mailbox.0.lock().unwrap().is_empty());
}

#[sqlx::test(migrations = "./migrations")]
async fn patient_code_finishing_after_another_role_took_the_email_is_refused(pool: PgPool) {
    let (app, pool) = test_app(pool).await;
    let email = "race.one.role@example.test";
    // The patient starts sign-up; no account exists until the code is entered.
    let started = json_body(patient_email_registration(&app, email, "+254719999201").await).await;
    // Meanwhile a Doctor registers with the same address.
    let doctor = post(
        &app,
        "/api/v1/auth/doctor/register",
        None,
        &doctor_payload(email, "0719999202", "SYNTH-KE-1202"),
    )
    .await;
    assert_eq!(doctor.status(), StatusCode::CREATED);
    // Finishing the patient sign-up is a clean conflict, not a server error.
    assert_eq!(
        finish_patient_signup(&app, &pool, &started).await,
        StatusCode::CONFLICT
    );
    let roles: Vec<String> =
        sqlx::query_scalar("SELECT role::text FROM users WHERE lower(email) = $1")
            .bind(email)
            .fetch_all(&pool)
            .await
            .unwrap();
    assert_eq!(roles, ["DOCTOR"]);
}

#[sqlx::test(migrations = "./migrations")]
async fn the_database_refuses_the_same_email_in_another_case(pool: PgPool) {
    let sql = "INSERT INTO users (id, email, phone_number, role, preferred_language, is_active, is_verified) \
               VALUES ($1, $2, $3, 'PATIENT', 'en', true, true)";
    sqlx::query(sql)
        .bind(Uuid::new_v4())
        .bind("case.check@example.test")
        .bind("+254719999301")
        .execute(&pool)
        .await
        .unwrap();
    let duplicate = sqlx::query(sql)
        .bind(Uuid::new_v4())
        .bind("Case.Check@Example.Test")
        .bind("+254719999302")
        .execute(&pool)
        .await
        .expect_err("a different-case copy of an email must be refused");
    assert_eq!(
        duplicate
            .as_database_error()
            .and_then(|e| e.code())
            .as_deref(),
        Some("23505")
    );
}

/// The account that holds this email address or phone number now.
async fn holder(pool: &PgPool, email_or_phone: &str) -> Uuid {
    sqlx::query_scalar(
        "SELECT id FROM users WHERE deleted_at IS NULL AND (email=$1 OR phone_number=$1)",
    )
    .bind(email_or_phone)
    .fetch_one(pool)
    .await
    .unwrap()
}

async fn signed_up_days_ago(pool: &PgPool, user: Uuid, days: i32) {
    sqlx::query("UPDATE users SET created_at=NOW()-make_interval(days=>$2) WHERE id=$1")
        .bind(user)
        .bind(days)
        .execute(pool)
        .await
        .unwrap();
}

async fn register_doctor(app: &axum::Router, email: &str, phone: &str, licence: &str) {
    let form = doctor_payload(email, phone, licence);
    let answer = post(app, "/api/v1/auth/doctor/register", None, &form).await;
    assert_eq!(answer.status(), StatusCode::CREATED);
}

/// Nobody proved the address of this sign-up, so after a week it no longer
/// keeps the person who owns it, or their phone number or licence, out.
#[sqlx::test(migrations = "./migrations")]
async fn a_sign_up_nobody_confirmed_gives_way_after_a_week(pool: PgPool) {
    let (app, pool) = test_app(pool).await;
    let (email, phone) = ("never.confirmed@example.test", "0719999501");
    register_doctor(&app, email, phone, "SYNTH-KE-1501").await;
    let first = holder(&pool, email).await;

    // Within the week it stays, whatever the new form says.
    signed_up_days_ago(&pool, first, 6).await;
    register_doctor(&app, email, "0719999502", "SYNTH-KE-1502").await;
    assert_eq!(holder(&pool, email).await, first);

    // Afterwards the same email, phone and licence make a new account.
    signed_up_days_ago(&pool, first, 8).await;
    register_doctor(&app, email, phone, "SYNTH-KE-1501").await;
    let second = holder(&pool, email).await;
    assert_ne!(second, first);
    let owners: Vec<Uuid> = sqlx::query_scalar(
        "SELECT user_id FROM doctor_profiles WHERE license_number='SYNTH-KE-1501'",
    )
    .fetch_all(&pool)
    .await
    .unwrap();
    assert_eq!(owners, [second]);
    let old: (bool, bool, Option<String>, Option<String>) = sqlx::query_as(
        "SELECT is_active, deleted_at IS NOT NULL, email, password_hash FROM users WHERE id=$1",
    )
    .bind(first)
    .fetch_one(&pool)
    .await
    .unwrap();
    assert_eq!(old, (false, true, None, None));
    let jobs: Vec<String> =
        sqlx::query_scalar("SELECT state FROM account_erasure_jobs WHERE user_id=$1")
            .bind(first)
            .fetch_all(&pool)
            .await
            .unwrap();
    assert_eq!(jobs, ["COMPLETED"]);
    let notes: i64 = sqlx::query_scalar(
        "SELECT COUNT(*) FROM audit_events a JOIN account_erasure_jobs j ON j.id=a.resource_id \
          WHERE j.user_id=$1 AND a.action='DATA_RIGHTS_ERASURE_REQUESTED' AND a.actor_id IS NULL",
    )
    .bind(first)
    .fetch_one(&pool)
    .await
    .unwrap();
    assert_eq!(notes, 1);

    // A Peer Navigator's phone number, wanted by a patient.
    let form = peer_payload(&pool, "never.confirmed.peer@example.test", "0719999503").await;
    let peer = post(&app, "/api/v1/auth/peer/register", None, &form).await;
    assert_eq!(peer.status(), StatusCode::CREATED);
    let peer = holder(&pool, "+254719999503").await;
    signed_up_days_ago(&pool, peer, 8).await;
    let patient = "patient.with.that.phone@example.test";
    let started = json_body(patient_email_registration(&app, patient, "+254719999503").await).await;
    assert_eq!(
        finish_patient_signup(&app, &pool, &started).await,
        StatusCode::OK
    );
    assert_eq!(
        holder(&pool, "+254719999503").await,
        holder(&pool, patient).await
    );
}

/// Whoever signed in once, or was approved by an Admin, keeps the account
/// however old it is. So does an account that may have signed in before first
/// sign-ins were marked.
#[sqlx::test(migrations = "./migrations")]
async fn a_confirmed_or_approved_account_never_gives_way(pool: PgPool) {
    let (app, pool) = test_app(pool).await;

    // Signed in with the emailed code; the sessions are long cleared away.
    let (email, phone) = ("signed.in.once@example.test", "0719999601");
    register_doctor(&app, email, phone, "SYNTH-KE-1601").await;
    let signed_in = holder(&pool, email).await;
    let password = serde_json::json!({"email": email, "password": "Str0ng!Passw0rd9"});
    let started = post(&app, "/api/v1/auth/doctor/login", None, &password).await;
    let started = json_body(started).await;
    let code = serde_json::json!({
        "session_token": started["data"]["session_token"],
        "otp_code": started["data"]["debug_otp_code"]
    });
    let done = post(&app, "/api/v1/auth/doctor/verify-otp", None, &code).await;
    assert_eq!(done.status(), StatusCode::OK);
    let confirmed: bool = sqlx::query_scalar("SELECT is_verified FROM users WHERE id=$1")
        .bind(signed_in)
        .fetch_one(&pool)
        .await
        .unwrap();
    assert!(confirmed);
    sqlx::query("DELETE FROM auth_sessions WHERE user_id=$1")
        .bind(signed_in)
        .execute(&pool)
        .await
        .unwrap();
    signed_up_days_ago(&pool, signed_in, 30).await;
    register_doctor(&app, "someone.else@example.test", phone, "SYNTH-KE-1602").await;
    assert_eq!(holder(&pool, email).await, signed_in);

    // Approved before the first sign-in.
    let approved_email = "approved.peer@example.test";
    let form = peer_payload(&pool, approved_email, "0719999603").await;
    let created = post(&app, "/api/v1/auth/peer/register", None, &form).await;
    let peer_id = json_body(created).await["data"]["peer_id"]
        .as_str()
        .unwrap()
        .to_string();
    let admin = token_for_real_role(&pool, "ADMIN").await;
    let approve = format!("/api/v1/admin/peers/{peer_id}/approve");
    let answer = post(&app, &approve, Some(&admin), &serde_json::json!({})).await;
    assert_eq!(answer.status(), StatusCode::OK);
    let approved = holder(&pool, approved_email).await;
    signed_up_days_ago(&pool, approved, 30).await;

    // Never confirmed, but the new form also names the approved one's phone:
    // it would be refused anyway, so nothing is deleted.
    let abandoned_email = "abandoned@example.test";
    register_doctor(&app, abandoned_email, "0719999604", "SYNTH-KE-1604").await;
    let abandoned = holder(&pool, abandoned_email).await;
    signed_up_days_ago(&pool, abandoned, 30).await;
    register_doctor(&app, abandoned_email, "0719999603", "SYNTH-KE-1605").await;
    assert_eq!(holder(&pool, abandoned_email).await, abandoned);
    assert_eq!(holder(&pool, approved_email).await, approved);

    // Older than the sessions are kept, and older than the marking: it cannot
    // be told whether they ever signed in, so it stays.
    signed_up_days_ago(&pool, abandoned, 120).await;
    let patient = patient_email_registration(&app, abandoned_email, "+254719999606").await;
    assert_eq!(patient.status(), StatusCode::OK);
    assert_eq!(holder(&pool, abandoned_email).await, abandoned);
}
