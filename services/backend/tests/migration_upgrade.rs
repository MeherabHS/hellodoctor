// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

//! Incremental upgrade from the production schema to this build.
//!
//! The `api_tests` suite applies every migration to an empty database, which
//! cannot notice an applied migration whose bytes changed: production then
//! refuses to start with `VersionMismatch` (2026-12-14). This test replays the
//! migration files production actually applied (directory in
//! `MIGRATION_BASELINE_DIR`, taken from the commit production runs), adds
//! seed data, checks SQLx's checksum rule against this binary's embedded
//! migrations, then upgrades with this binary's migrator exactly as the
//! backend does at startup.
//!
//! Skipped unless `MIGRATION_BASELINE_DIR` and `DATABASE_URL` (a superuser
//! connection that may create databases) are set; CI sets both.

use sqlx::migrate::Migrator;
use sqlx::postgres::{PgConnectOptions, PgPoolOptions};
use sqlx::{Connection, PgConnection, PgPool};
use std::collections::BTreeMap;
use std::path::Path;

async fn count(pool: &PgPool, table: &str) -> i64 {
    sqlx::query_scalar(&format!("SELECT count(*) FROM {table}"))
        .fetch_one(pool)
        .await
        .unwrap()
}

async fn applied(pool: &PgPool) -> BTreeMap<i64, Vec<u8>> {
    sqlx::query_as::<_, (i64, Vec<u8>)>(
        "SELECT version, checksum FROM _sqlx_migrations WHERE success ORDER BY version",
    )
    .fetch_all(pool)
    .await
    .unwrap()
    .into_iter()
    .collect()
}

#[tokio::test]
async fn production_schema_upgrades_to_this_build() {
    let (Ok(baseline_dir), Ok(admin_url)) = (
        std::env::var("MIGRATION_BASELINE_DIR"),
        std::env::var("DATABASE_URL"),
    ) else {
        eprintln!("MIGRATION_BASELINE_DIR or DATABASE_URL not set; skipping the upgrade test");
        return;
    };

    let db = format!("upgrade_{}", uuid::Uuid::new_v4().simple());
    let admin_options: PgConnectOptions = admin_url.parse().unwrap();
    let mut admin = PgConnection::connect_with(&admin_options).await.unwrap();
    sqlx::query(&format!("CREATE DATABASE {db}"))
        .execute(&mut admin)
        .await
        .unwrap();
    let pool = PgPoolOptions::new()
        .max_connections(2)
        .connect_with(admin_options.clone().database(&db))
        .await
        .unwrap();

    // 1. The production schema, from production's own migration files.
    let baseline = Migrator::new(Path::new(&baseline_dir)).await.unwrap();
    baseline
        .run(&pool)
        .await
        .expect("baseline migrations apply");
    // The baseline's own last migration is the one production has applied.
    let production_latest = baseline
        .iter()
        .filter(|m| !m.migration_type.is_down_migration())
        .map(|m| m.version)
        .max()
        .expect("the baseline has migrations");
    let before = applied(&pool).await;
    assert_eq!(
        before.keys().next_back(),
        Some(&production_latest),
        "every baseline migration applies"
    );
    println!(
        "baseline: {} migrations applied, latest {production_latest}",
        before.len()
    );

    // 2. Production-like rows written under the old schema.
    hellodoctor_backend::seed::seed_dev_data(&pool)
        .await
        .expect("seed data under the baseline schema");
    sqlx::query(
        "INSERT INTO health_questions (id, question_text, status, created_at, updated_at) \
         VALUES (gen_random_uuid(), 'Synthetic pre-upgrade question', 'OPEN', now(), now())",
    )
    .execute(&pool)
    .await
    .unwrap();
    let tables = [
        "users",
        "patient_profiles",
        "doctor_profiles",
        "doctor_schedule_slots",
        "legal_documents",
        "health_questions",
    ];
    let mut counts = Vec::new();
    for table in tables {
        counts.push(count(&pool, table).await);
    }

    // 3. SQLx's startup rule: every applied version must carry exactly the
    //    checksum this binary embeds for it.
    let current = &hellodoctor_backend::migration_status::MIGRATOR;
    let embedded: BTreeMap<i64, Vec<u8>> = current
        .iter()
        .filter(|m| !m.migration_type.is_down_migration())
        .map(|m| (m.version, m.checksum.to_vec()))
        .collect();
    let mismatched: Vec<i64> = before
        .iter()
        .filter(|(version, checksum)| embedded.get(*version) != Some(*checksum))
        .map(|(version, _)| *version)
        .collect();
    assert!(
        mismatched.is_empty(),
        "applied migrations whose bytes changed (production would fail with VersionMismatch): {mismatched:?}"
    );
    println!(
        "checksums: all {} applied migrations match this build",
        before.len()
    );

    // 4. The upgrade, as the backend runs it at startup; a restart is a no-op.
    current.run(&pool).await.expect("upgrade to this build");
    current.run(&pool).await.expect("second start is a no-op");
    let after = applied(&pool).await;
    let pending: Vec<i64> = after
        .keys()
        .filter(|v| !before.contains_key(*v))
        .copied()
        .collect();
    assert_eq!(after.keys().next_back(), embedded.keys().next_back());
    for (version, checksum) in &before {
        assert_eq!(
            after.get(version),
            Some(checksum),
            "migration {version} was re-recorded"
        );
    }
    println!(
        "upgrade: applied {pending:?}; latest {:?}",
        after.keys().next_back()
    );

    // 5. Existing data is intact and the new columns default correctly.
    for (table, expected) in tables.iter().zip(counts) {
        // 20261227000001 adds a version of each of the two staff privacy
        // notices beside the earlier ones.
        let added = if *table == "legal_documents" && pending.contains(&20261227000001) {
            2
        } else {
            0
        };
        assert_eq!(
            count(&pool, table).await,
            expected + added,
            "{table} rows changed"
        );
    }
    let flagged: i64 = sqlx::query_scalar("SELECT count(*) FROM users WHERE is_play_review")
        .fetch_one(&pool)
        .await
        .unwrap();
    assert_eq!(flagged, 0, "no existing account becomes a review account");
    let levels: Vec<Option<String>> =
        sqlx::query_scalar("SELECT admin_level FROM users WHERE role = 'ADMIN'")
            .fetch_all(&pool)
            .await
            .unwrap();
    assert_eq!(
        levels,
        [Some("FOUNDING".to_string())],
        "an existing Admin keeps every right"
    );
    let named: i64 = sqlx::query_scalar(
        "SELECT count(*) FROM users WHERE admin_name IS NOT NULL OR admin_title IS NOT NULL",
    )
    .fetch_one(&pool)
    .await
    .unwrap();
    assert_eq!(named, 0, "nobody is given a name or a title");
    let review_doctors: i64 =
        sqlx::query_scalar("SELECT count(*) FROM doctor_public_directory WHERE review_account")
            .fetch_one(&pool)
            .await
            .unwrap();
    assert_eq!(review_doctors, 0);
    let review_questions: i64 =
        sqlx::query_scalar("SELECT count(*) FROM health_questions WHERE review_cohort")
            .fetch_one(&pool)
            .await
            .unwrap();
    assert_eq!(
        review_questions, 0,
        "existing questions stay visible to real users"
    );
    let moved: i64 =
        sqlx::query_scalar("SELECT count(*) FROM health_questions WHERE channel <> 'DOCTOR'")
            .fetch_one(&pool)
            .await
            .unwrap();
    assert_eq!(moved, 0, "existing questions stay with the doctors");
    println!("data: row counts unchanged; no account, doctor or question in the review group");

    pool.close().await;
    sqlx::query(&format!("DROP DATABASE {db}"))
        .execute(&mut admin)
        .await
        .unwrap();
}
