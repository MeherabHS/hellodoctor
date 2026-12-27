//! Doctor sign-up documents follow the public website (migration
//! `20261222000026_doctor_legal_website`): Doctor Terms (2.2) and the Doctor
//! Privacy Notice (1.2; 1.1 until `20261227000001_staff_privacy_date_of_birth`)
//! are the afyamkononi.app texts word for word, with no
//! payment, platform-charge or Azure wording left; the two declarations stay
//! as they were; earlier acceptances keep their own versions, and the
//! migration rolls back and re-applies cleanly.

use super::*;

const BEFORE: i64 = 20261222000025;

/// Current Doctor sign-up documents as `TYPE@version`, sorted by type.
const CURRENT_WEBSITE: &str = "DOCTOR_TERMS@2.2,PRIVACY_NOTICE@1.2,\
    PROFESSIONAL_VERIFICATION_DECLARATION@1.0-afyamkononi,\
    TELEMEDICINE_PRACTITIONER_POLICY@1.0-afyamkononi";
const CURRENT_V1_0: &str = "DOCTOR_TERMS@1.0-afyamkononi,PRIVACY_NOTICE@1.0-afyamkononi,\
    PROFESSIONAL_VERIFICATION_DECLARATION@1.0-afyamkononi,\
    TELEMEDICINE_PRACTITIONER_POLICY@1.0-afyamkononi";

async fn current_doctor_versions(pool: &PgPool) -> String {
    sqlx::query_scalar(
        "SELECT string_agg(document_type::text || '@' || version, ',' \
                           ORDER BY document_type::text) \
         FROM legal_documents \
         WHERE is_current AND required AND document_type::text IN \
             ('DOCTOR_TERMS', 'PRIVACY_NOTICE', 'PROFESSIONAL_VERIFICATION_DECLARATION', \
              'TELEMEDICINE_PRACTITIONER_POLICY')",
    )
    .fetch_one(pool)
    .await
    .unwrap()
}

/// The `accepted_documents` a sign-up form built from `GET /legal/documents`
/// sends: every current required Doctor document.
async fn current_doctor_acceptances(pool: &PgPool) -> Value {
    let rows: Vec<(String, String)> = sqlx::query_as(
        "SELECT document_type::text, version FROM legal_documents \
         WHERE is_current AND required AND document_type::text IN \
             ('DOCTOR_TERMS', 'PRIVACY_NOTICE', 'PROFESSIONAL_VERIFICATION_DECLARATION', \
              'TELEMEDICINE_PRACTITIONER_POLICY')",
    )
    .fetch_all(pool)
    .await
    .unwrap();
    Value::Array(
        rows.into_iter()
            .map(|(t, v)| serde_json::json!({"type": t, "version": v}))
            .collect(),
    )
}

fn doctor(n: &str, accepted: Value) -> Value {
    serde_json::json!({
        "full_name": "Website Terms Doctor",
        "license_number": format!("KMPDC-WEB-{n}"),
        "phone_number": format!("0718888{n}"),
        "email": format!("website.doctor.{n}@example.test"),
        "password": "A-secure-password-9001!",
        "primary_specialty": "General Practice",
        "experience_years": 4,
        "current_hospital": "Fictional Clinic",
        "qualifications": ["MBChB"],
        "residential_address": "Nairobi",
        "accepted_documents": accepted
    })
}

async fn register(app: &axum::Router, body: &Value) -> StatusCode {
    post(app, "/api/v1/auth/doctor/register", None, body)
        .await
        .status()
}

async fn users_with_email(pool: &PgPool, email: &str) -> i64 {
    sqlx::query_scalar("SELECT count(*) FROM users WHERE email = $1")
        .bind(email)
        .fetch_one(pool)
        .await
        .unwrap()
}

#[sqlx::test(migrations = "./migrations")]
async fn current_doctor_documents_are_the_website_texts(pool: PgPool) {
    assert_eq!(current_doctor_versions(&pool).await, CURRENT_WEBSITE);

    let expected = [
        (
            "DOCTOR_TERMS",
            "2.2",
            "Doctor Terms and Professional Declaration",
            "December 8, 2026",
        ),
        (
            "PRIVACY_NOTICE",
            "1.2",
            "Doctor Privacy Notice",
            "December 27, 2026",
        ),
    ];
    for (doc_type, version, title, updated) in expected {
        let row: (String, String, bool, bool) = sqlx::query_as(
            "SELECT title, body, required, \
                    document_hash = encode(sha256(convert_to(body, 'UTF8')), 'hex') \
             FROM legal_documents \
             WHERE is_current AND document_type::text = $1",
        )
        .bind(doc_type)
        .fetch_one(&pool)
        .await
        .unwrap();
        let (stored_title, body, required, hash_ok) = row;
        assert_eq!(stored_title, title, "{doc_type} title");
        assert!(required, "{doc_type} stays required at sign-up");
        let header = format!("Official Public Document · Version {version} · Updated: {updated}");
        assert!(body.starts_with(&header), "{doc_type} header");
        assert!(body.contains(&format!("\n{title}\n")), "{doc_type} heading");
        assert!(hash_ok, "{doc_type} hash is computed by Postgres");
        for stale in [
            "HelloDoctor",
            "Azure",
            "20%",
            "platform charge",
            "Earnings",
            "commercial terms",
            "IP address",
        ] {
            assert!(!body.contains(stale), "{doc_type} still says {stale:?}");
        }
    }

    // What the Doctor Terms say registration records is what it records.
    let terms: String = sqlx::query_scalar(
        "SELECT body FROM legal_documents WHERE document_type = 'DOCTOR_TERMS' AND is_current",
    )
    .fetch_one(&pool)
    .await
    .unwrap();
    let record = "Backend Acceptance Record: AM-KE-DOCTOR-TERMS-v2.2";
    assert!(terms.contains(record));
}

#[sqlx::test(migrations = "./migrations")]
async fn doctor_registration_requires_the_website_versions(pool: PgPool) {
    let (app, pool) = test_app(pool).await;

    // The 1.0 texts an older form may still hold are refused, and no
    // account is created.
    let stale = serde_json::json!([
        {"type": "DOCTOR_TERMS", "version": "1.0-afyamkononi"},
        {"type": "PRIVACY_NOTICE", "version": "1.0-afyamkononi"},
        {"type": "PROFESSIONAL_VERIFICATION_DECLARATION", "version": "1.0-afyamkononi"},
        {"type": "TELEMEDICINE_PRACTITIONER_POLICY", "version": "1.0-afyamkononi"},
    ]);
    let body = doctor("101", stale);
    assert_eq!(
        register(&app, &body).await,
        StatusCode::UNPROCESSABLE_ENTITY
    );
    let email = "website.doctor.101@example.test";
    assert_eq!(users_with_email(&pool, email).await, 0);

    // The current set creates the account, and each document is recorded
    // once with the version and hash that were current.
    let body = doctor("102", current_doctor_acceptances(&pool).await);
    assert_eq!(register(&app, &body).await, StatusCode::CREATED);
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
    .bind("website.doctor.102@example.test")
    .fetch_one(&pool)
    .await
    .unwrap();
    assert_eq!(ledger, CURRENT_WEBSITE);
}

#[sqlx::test(migrations = "./migrations")]
async fn doctor_legal_website_rolls_back_keeping_acceptances_and_reapplies(pool: PgPool) {
    let (app, pool) = test_app(pool).await;
    let body = doctor("201", current_doctor_acceptances(&pool).await);
    assert_eq!(register(&app, &body).await, StatusCode::CREATED);

    let migrator = &hellodoctor_backend::migration_status::MIGRATOR;
    migrator.undo(&pool, BEFORE).await.unwrap();
    assert_eq!(current_doctor_versions(&pool).await, CURRENT_V1_0);

    // Accepted website versions stay as evidence, no longer offered.
    let kept: i64 = sqlx::query_scalar(
        "SELECT count(*) FROM legal_documents \
         WHERE NOT is_current AND (document_type::text, version) IN \
             (('DOCTOR_TERMS', '2.2'), ('PRIVACY_NOTICE', '1.2'))",
    )
    .fetch_one(&pool)
    .await
    .unwrap();
    assert_eq!(kept, 2);

    // The 1.0 texts are current again, so a 1.0 sign-up works while rolled back.
    let body = doctor("202", current_doctor_acceptances(&pool).await);
    assert_eq!(register(&app, &body).await, StatusCode::CREATED);

    migrator.run(&pool).await.unwrap();
    assert_eq!(current_doctor_versions(&pool).await, CURRENT_WEBSITE);
    let body = doctor("203", current_doctor_acceptances(&pool).await);
    assert_eq!(register(&app, &body).await, StatusCode::CREATED);
}

#[sqlx::test(migrations = "./migrations")]
async fn doctor_legal_website_rollback_removes_versions_nobody_accepted(pool: PgPool) {
    let migrator = &hellodoctor_backend::migration_status::MIGRATOR;
    migrator.undo(&pool, BEFORE).await.unwrap();
    assert_eq!(current_doctor_versions(&pool).await, CURRENT_V1_0);
    let left: i64 = sqlx::query_scalar(
        "SELECT count(*) FROM legal_documents \
         WHERE (document_type::text, version) IN \
             (('DOCTOR_TERMS', '2.2'), ('PRIVACY_NOTICE', '1.2'))",
    )
    .fetch_one(&pool)
    .await
    .unwrap();
    assert_eq!(left, 0);

    migrator.run(&pool).await.unwrap();
    assert_eq!(current_doctor_versions(&pool).await, CURRENT_WEBSITE);
}
