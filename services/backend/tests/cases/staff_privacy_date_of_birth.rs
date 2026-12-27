//! The privacy notices Doctors and Peer Navigators accept at sign-up say that
//! their date of birth is held (migration
//! `20261227000001_staff_privacy_date_of_birth`): each is the version before it
//! plus that item, only new sign-ups accept it, and earlier acceptances and a
//! rollback keep what was accepted.

use super::*;

const BEFORE: i64 = 20261226000001;
const ITEM: &str = "your date of birth, to confirm that you are 18 or older and to verify \
                    your identity (only AfyaMkononi Admins can see it);";

async fn body_of(pool: &PgPool, kind: &str, version: &str) -> String {
    sqlx::query_scalar(
        "SELECT body FROM legal_documents WHERE document_type::text = $1 AND version = $2",
    )
    .bind(kind)
    .bind(version)
    .fetch_one(pool)
    .await
    .unwrap()
}

/// Both staff notices as `TYPE@version`, `!` for a wrong hash or a changed
/// `required`; only the current ones, or only those no longer offered. The
/// Doctors' 1.0 texts, from before the website's, are left out.
async fn notices(pool: &PgPool, current: bool) -> String {
    sqlx::query_scalar(
        "SELECT COALESCE(string_agg(document_type::text || '@' || version || \
                    CASE WHEN document_hash = encode(sha256(convert_to(body, 'UTF8')), 'hex') \
                          AND required = (document_type = 'PRIVACY_NOTICE') \
                         THEN '' ELSE '!' END, \
                    ',' ORDER BY document_type::text, version), '') \
         FROM legal_documents \
         WHERE is_current = $1 \
           AND document_type::text IN ('PRIVACY_NOTICE', 'PEER_PRIVACY_NOTICE') \
           AND NOT (document_type = 'PRIVACY_NOTICE' AND version LIKE '1.0%')",
    )
    .bind(current)
    .fetch_one(pool)
    .await
    .unwrap()
}

async fn peer_sign_up(app: &axum::Router, number: u32, notice: &str) -> StatusCode {
    let body = serde_json::json!({
        "full_name": "Synthetic Peer",
        "email": format!("notice.{number}@example.test"),
        "phone_number": format!("+25472{number:07}"),
        "password": "Str0ng!Passw0rd9",
        "county": "Kisumu",
        "organization": "Kisumu Youth Centre",
        "accepted_documents": [
            {"type": "PEER_TERMS", "version": "1.0"},
            {"type": "PEER_PRIVACY_NOTICE", "version": notice},
            {"type": "PEER_CONDUCT_SAFEGUARDING", "version": "1.0"}
        ]
    });
    post(app, "/api/v1/auth/peer/register", None, &body)
        .await
        .status()
}

#[sqlx::test(migrations = "./migrations")]
async fn each_notice_is_the_one_before_it_plus_the_date_of_birth(pool: PgPool) {
    assert_eq!(
        notices(&pool, true).await,
        "PEER_PRIVACY_NOTICE@1.1,PRIVACY_NOTICE@1.2"
    );
    for (kind, old, new, label, item) in [
        (
            "PRIVACY_NOTICE",
            ("1.1", "Version 1.1 · Updated: December 8, 2026"),
            "1.2",
            "Version 1.2 · Updated: December 27, 2026",
            format!("- {ITEM}\n"),
        ),
        (
            "PEER_PRIVACY_NOTICE",
            ("1.0", "(v1.0)"),
            "1.1",
            "(v1.1)",
            format!("{ITEM} "),
        ),
    ] {
        let (old, old_label) = old;
        let now = body_of(&pool, kind, new).await;
        assert_eq!(now.matches(&item).count(), 1, "{kind}");
        assert_eq!(now.matches(label).count(), 1, "{kind}");
        assert_eq!(
            now.replacen(&item, "", 1).replacen(label, old_label, 1),
            body_of(&pool, kind, old).await,
            "{kind}: nothing else changed"
        );
    }
}

#[sqlx::test(migrations = "./migrations")]
async fn new_sign_ups_accept_it_and_a_rollback_keeps_what_was_accepted(pool: PgPool) {
    let (app, pool) = test_app(pool).await;
    // A form still holding the earlier text is refused.
    assert_eq!(
        peer_sign_up(&app, 1, "1.0").await,
        StatusCode::UNPROCESSABLE_ENTITY
    );
    assert_eq!(peer_sign_up(&app, 1, "1.1").await, StatusCode::CREATED);

    let migrator = &hellodoctor_backend::migration_status::MIGRATOR;
    migrator.undo(&pool, BEFORE).await.unwrap();
    assert_eq!(
        notices(&pool, true).await,
        "PEER_PRIVACY_NOTICE@1.0,PRIVACY_NOTICE@1.1"
    );
    // Accepted, so kept; nobody accepted the Doctors' one.
    assert_eq!(notices(&pool, false).await, "PEER_PRIVACY_NOTICE@1.1");
    assert_eq!(peer_sign_up(&app, 2, "1.0").await, StatusCode::CREATED);

    migrator.run(&pool).await.unwrap();
    assert_eq!(
        notices(&pool, true).await,
        "PEER_PRIVACY_NOTICE@1.1,PRIVACY_NOTICE@1.2"
    );
    assert_eq!(
        notices(&pool, false).await,
        "PEER_PRIVACY_NOTICE@1.0,PRIVACY_NOTICE@1.1"
    );
    assert_eq!(peer_sign_up(&app, 3, "1.1").await, StatusCode::CREATED);
}
