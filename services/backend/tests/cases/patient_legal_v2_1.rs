//! Patient sign-up documents follow the public website (migration
//! `20261222000025_patient_legal_v2_1`): Terms of Service (2.1), Privacy Policy
//! (2.2) and Patient Consent (2.2) are the afyamkononi.app texts, the Data Rights
//! document is no longer offered or required, earlier acceptances keep their
//! own versions, and the migration rolls back and re-applies cleanly.

use super::*;

const BEFORE: i64 = 20261222000024;

/// Current Patient documents as `TYPE@version`, sorted by type.
const CURRENT_WEBSITE: &str =
    "PATIENT_DATA_SHARING_CONSENT@2.2,PATIENT_PRIVACY_NOTICE@2.2,PATIENT_TERMS@2.1";

/// The website versions this migration inserts, as a SQL row filter on `d`.
const WEBSITE_VERSIONS: &str = "(d.document_type::text, d.version) IN \
    (('PATIENT_TERMS', '2.1'), ('PATIENT_PRIVACY_NOTICE', '2.2'), \
     ('PATIENT_DATA_SHARING_CONSENT', '2.2'))";
const CURRENT_V1_0: &str = "PATIENT_DATA_RIGHTS@1.0,\
    PATIENT_DATA_SHARING_CONSENT@1.0-afyamkononi,\
    PATIENT_PRIVACY_NOTICE@1.0-afyamkononi,\
    PATIENT_TERMS@1.0-afyamkononi";

async fn current_patient_versions(pool: &PgPool) -> String {
    sqlx::query_scalar(
        "SELECT string_agg(document_type::text || '@' || version, ',' \
                           ORDER BY document_type::text) \
         FROM legal_documents \
         WHERE is_current AND document_type::text LIKE 'PATIENT\\_%'",
    )
    .fetch_one(pool)
    .await
    .unwrap()
}

async fn count(pool: &PgPool, sql: &str, bind: &str) -> i64 {
    sqlx::query_scalar(sql)
        .bind(bind)
        .fetch_one(pool)
        .await
        .unwrap()
}

async fn register(app: &axum::Router, email: &str, phone: &str, docs: Value) -> StatusCode {
    let started = patient_email_registration(app, email, phone).await;
    let started = json_body(started).await;
    let body = serde_json::json!({
        "challenge_token": started["data"]["challenge_token"],
        "otp_code": started["data"]["debug_otp_code"],
        "accepted_documents": docs
    });
    post(app, "/api/v1/auth/patient/verify-otp", None, &body)
        .await
        .status()
}

const USERS_WITH_EMAIL: &str = "SELECT count(*) FROM users WHERE email=$1";

#[sqlx::test(migrations = "./migrations")]
async fn current_patient_documents_are_the_website_texts(pool: PgPool) {
    // Data Rights is no longer current; the other three are the website's.
    assert_eq!(current_patient_versions(&pool).await, CURRENT_WEBSITE);

    let expected = [
        (
            "PATIENT_DATA_SHARING_CONSENT",
            "Patient Telemedicine and Health Data Consent",
            "AM-KE-PATIENT-CONSENT-v2.2",
            "Version 2.2 · Updated: December 8, 2026",
        ),
        (
            "PATIENT_PRIVACY_NOTICE",
            "AfyaMkononi Privacy Policy",
            "AM-KE-PRIVACY-v2.2",
            "Version 2.2 · Updated: December 8, 2026",
        ),
        (
            "PATIENT_TERMS",
            "AfyaMkononi Terms of Service",
            "AM-KE-TERMS-v2.1",
            "Version 2.1 · Updated: November 16, 2026",
        ),
    ];
    for (doc_type, title, document_id, version_line) in expected {
        let (stored_title, body, hash_ok): (String, String, bool) = sqlx::query_as(
            "SELECT title, body, \
                    document_hash = encode(sha256(convert_to(body, 'UTF8')), 'hex') \
             FROM legal_documents \
             WHERE is_current AND document_type::text = $1",
        )
        .bind(doc_type)
        .fetch_one(&pool)
        .await
        .unwrap();
        assert_eq!(stored_title, title, "{doc_type} title");
        let header = format!("Official Public Document · {version_line}");
        assert!(body.starts_with(&header), "{doc_type} header");
        assert!(body.contains(&format!("\n{title}\n")), "{doc_type} heading");
        let id_line = format!("Document ID: {document_id}");
        assert!(body.contains(&id_line), "{doc_type} document id");
        assert!(hash_ok, "{doc_type} hash is computed by Postgres");
        // Old brand, removed payments, the Azure hosting the platform left,
        // and audit fields registration does not record.
        for stale in [
            "HelloDoctor",
            "payment",
            "Payment",
            "development/pilot",
            "Azure",
            "Client Device IP",
            "Session Request Identifier",
        ] {
            assert!(!body.contains(stale), "{doc_type} still says {stale:?}");
        }
    }

    let privacy_len: i32 = sqlx::query_scalar(
        "SELECT char_length(body) FROM legal_documents \
         WHERE document_type = 'PATIENT_PRIVACY_NOTICE' AND version = '2.2'",
    )
    .fetch_one(&pool)
    .await
    .unwrap();
    assert!(
        privacy_len > 20000,
        "the full Privacy Policy, not a summary"
    );

    // The providers the platform runs on now are the ones named.
    let privacy: String = sqlx::query_scalar(
        "SELECT body FROM legal_documents \
         WHERE document_type = 'PATIENT_PRIVACY_NOTICE' AND is_current",
    )
    .fetch_one(&pool)
    .await
    .unwrap();
    for provider in [
        "DigitalOcean",
        "Cloudflare",
        "Resend",
        "Firebase Cloud Messaging",
    ] {
        assert!(
            privacy.contains(provider),
            "Privacy Policy names {provider}"
        );
    }
}

#[sqlx::test(migrations = "./migrations")]
async fn registration_requires_exactly_the_three_website_documents(pool: PgPool) {
    let (app, pool) = test_app(pool).await;

    // The v1.0 texts an older screen may still hold are refused, and no
    // account is created.
    let stale = serde_json::json!([
        {"type": "PATIENT_DATA_SHARING_CONSENT", "version": "1.0-afyamkononi"},
        {"type": "PATIENT_TERMS", "version": "1.0-afyamkononi"},
        {"type": "PATIENT_PRIVACY_NOTICE", "version": "1.0-afyamkononi"},
        {"type": "PATIENT_DATA_RIGHTS", "version": "1.0"},
    ]);
    let email = "stale.legal@example.test";
    let status = register(&app, email, "+254700009961", stale).await;
    assert_eq!(status, StatusCode::UNPROCESSABLE_ENTITY);
    assert_eq!(count(&pool, USERS_WITH_EMAIL, email).await, 0);

    // Two of the three are not enough.
    let partial = serde_json::json!([
        {"type": "PATIENT_TERMS", "version": "2.1"},
        {"type": "PATIENT_PRIVACY_NOTICE", "version": "2.2"},
    ]);
    let email = "partial.legal@example.test";
    let status = register(&app, email, "+254700009962", partial).await;
    assert_eq!(status, StatusCode::UNPROCESSABLE_ENTITY);
    assert_eq!(count(&pool, USERS_WITH_EMAIL, email).await, 0);

    // The three current documents, without Data Rights, create the account
    // and are recorded once each with the version and hash shown.
    let docs = current_patient_acceptances(&pool).await;
    let email = "current.legal@example.test";
    let status = register(&app, email, "+254700009963", docs).await;
    assert_eq!(status, StatusCode::OK);
    let ledger: String = sqlx::query_scalar(
        "SELECT string_agg( \
                    la.document_type::text || '@' || la.document_version \
                    || CASE WHEN la.document_hash = ld.document_hash THEN '' ELSE '!' END, \
                    ',' ORDER BY la.document_type::text) \
         FROM legal_acceptances la \
         JOIN users u ON u.id = la.user_id \
         JOIN legal_documents ld \
           ON ld.document_type = la.document_type AND ld.version = la.document_version \
         WHERE u.email = $1",
    )
    .bind(email)
    .fetch_one(&pool)
    .await
    .unwrap();
    assert_eq!(ledger, CURRENT_WEBSITE);
}

#[sqlx::test(migrations = "./migrations")]
async fn patient_legal_v2_1_rolls_back_keeping_acceptances_and_reapplies(pool: PgPool) {
    let (app, pool) = test_app(pool).await;
    let docs = current_patient_acceptances(&pool).await;
    let email = "rollback.legal@example.test";
    let status = register(&app, email, "+254700009964", docs).await;
    assert_eq!(status, StatusCode::OK);

    let migrator = &hellodoctor_backend::migration_status::MIGRATOR;
    migrator.undo(&pool, BEFORE).await.unwrap();
    assert_eq!(current_patient_versions(&pool).await, CURRENT_V1_0);

    // Accepted website versions stay as evidence, no longer offered.
    let kept: i64 = sqlx::query_scalar(&format!(
        "SELECT count(*) FROM legal_documents d \
         WHERE NOT d.is_current AND {WEBSITE_VERSIONS}"
    ))
    .fetch_one(&pool)
    .await
    .unwrap();
    assert_eq!(kept, 3);
    let accepted = count(
        &pool,
        &format!(
            "SELECT count(*) FROM legal_acceptances la \
             JOIN users u ON u.id = la.user_id \
             JOIN legal_documents d \
               ON d.document_type = la.document_type AND d.version = la.document_version \
             WHERE u.email = $1 AND {WEBSITE_VERSIONS}"
        ),
        email,
    )
    .await;
    assert_eq!(accepted, 3);

    // The 20,000-character limit is back for new text.
    let too_long = sqlx::query(
        "INSERT INTO legal_documents \
             (document_type, version, title, required, is_current, body) \
         VALUES ('PATIENT_TERMS', '9.9-test', 'Too long', false, false, repeat('x', 20001))",
    )
    .execute(&pool)
    .await;
    assert!(too_long.is_err(), "restored body limit applies to new rows");

    migrator.run(&pool).await.unwrap();
    assert_eq!(current_patient_versions(&pool).await, CURRENT_WEBSITE);
    let docs = current_patient_acceptances(&pool).await;
    let status = register(&app, "after.reapply@example.test", "+254700009965", docs).await;
    assert_eq!(status, StatusCode::OK);
}

/// New accounts are for people in Kenya (product owner, 2027-01-02): other
/// numbers are refused before a code is sent. Accounts that exist go on.
#[sqlx::test(migrations = "./migrations")]
async fn only_a_kenyan_mobile_number_signs_a_patient_up(pool: PgPool) {
    let (app, pool, state) = test_app_and_state(pool).await;
    let email = "number.outside@example.test";
    for phone in ["+8801712345678", "0999999999", "020 341 3710"] {
        let refused = patient_email_registration(&app, email, phone).await;
        let status = refused.status();
        assert_eq!(status, StatusCode::UNPROCESSABLE_ENTITY, "{phone}");
        let body = json_body(refused).await.to_string();
        assert!(body.contains("INVALID_KENYAN_PHONE"), "{phone}: {body}");
    }
    assert_eq!(count(&pool, USERS_WITH_EMAIL, email).await, 0);

    let docs = current_patient_acceptances(&pool).await;
    let email = "number.kenyan@example.test";
    let status = register(&app, email, "0112 009 966", docs).await;
    assert_eq!(status, StatusCode::OK);

    // A number from before the rule stays, and the account signs in with it.
    sqlx::query("UPDATE users SET phone_number=$2 WHERE email=$1")
        .bind(email)
        .bind("+254999000111")
        .execute(&pool)
        .await
        .unwrap();
    expire_otp_delivery_cooldown(&state, email).await;
    let again = post(
        &app,
        "/api/v1/auth/patient/login",
        None,
        &serde_json::json!({"email": email, "password": "Synthetic-Pass-2026!"}),
    )
    .await;
    assert_eq!(again.status(), StatusCode::OK);
}

#[sqlx::test(migrations = "./migrations")]
async fn patient_legal_v2_1_rollback_removes_versions_nobody_accepted(pool: PgPool) {
    let migrator = &hellodoctor_backend::migration_status::MIGRATOR;
    migrator.undo(&pool, BEFORE).await.unwrap();
    assert_eq!(current_patient_versions(&pool).await, CURRENT_V1_0);
    let left: i64 = sqlx::query_scalar(&format!(
        "SELECT count(*) FROM legal_documents d WHERE {WEBSITE_VERSIONS}"
    ))
    .fetch_one(&pool)
    .await
    .unwrap();
    assert_eq!(left, 0);

    // No over-long text is left, so the restored limit is fully validated.
    let validated: bool = sqlx::query_scalar(
        "SELECT convalidated FROM pg_constraint WHERE conname = 'legal_documents_body_check'",
    )
    .fetch_one(&pool)
    .await
    .unwrap();
    assert!(validated);

    migrator.run(&pool).await.unwrap();
    assert_eq!(current_patient_versions(&pool).await, CURRENT_WEBSITE);
}
