//! Going back to the previous version after an update, and seeing from outside
//! that background work has stopped (2026-12-28).
use super::*;
use hellodoctor_backend::migration_status::{self, StartError, MIGRATOR};
use hellodoctor_backend::services::notification_scheduler;

/// A change a newer version made to the database, as this version finds it.
async fn newer_change(pool: &PgPool, version: i64, name: &str) {
    sqlx::query(
        "INSERT INTO _sqlx_migrations (version, description, success, checksum, execution_time) \
         VALUES ($1, $2, TRUE, '\\x00', 0)",
    )
    .bind(version)
    .bind(name)
    .execute(pool)
    .await
    .unwrap();
}

#[sqlx::test(migrations = "./migrations")]
async fn an_older_version_starts_only_on_a_database_that_was_added_to(pool: PgPool) {
    migration_status::migrate(&pool, &MIGRATOR).await.unwrap();

    newer_change(&pool, 99990101000001, "additive later column").await;
    migration_status::migrate(&pool, &MIGRATOR).await.unwrap();
    let status = migration_status::check(&pool, &MIGRATOR).await.unwrap();
    assert!(status.schema_ready, "and it reports itself ready");

    newer_change(&pool, 99990101000002, "drop old column").await;
    let refused = migration_status::migrate(&pool, &MIGRATOR)
        .await
        .unwrap_err();
    assert!(
        matches!(&refused, StartError::TooNew(v) if *v == [99990101000002]),
        "{refused}"
    );

    // Accepting newer changes never means accepting an altered old one.
    sqlx::query("DELETE FROM _sqlx_migrations WHERE version = 99990101000002")
        .execute(&pool)
        .await
        .unwrap();
    sqlx::query(
        "UPDATE _sqlx_migrations SET checksum = '\\x00' \
          WHERE version = (SELECT min(version) FROM _sqlx_migrations)",
    )
    .execute(&pool)
    .await
    .unwrap();
    let altered = migration_status::migrate(&pool, &MIGRATOR)
        .await
        .unwrap_err();
    assert!(matches!(altered, StartError::Migration(_)), "{altered}");
}

#[sqlx::test(migrations = "./migrations")]
async fn every_background_job_finishes_and_the_page_for_the_uptime_check_is_fine(pool: PgPool) {
    let (app, _pool, state) = test_app_and_state(pool).await;
    assert!(
        notification_scheduler::run_round(&state).await,
        "a job did not finish; its name is in the log"
    );
    let page = get(&app, "/api/v1/health/background", None).await;
    assert_eq!(page.status(), StatusCode::OK);
    assert_eq!(json_body(page).await["status"], "ok");
}
