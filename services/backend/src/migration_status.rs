// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

//! Verifies the live database's applied migrations actually match what this
//! compiled binary's embedded migrator expects to exist.
//!
//! Closes a real incident (audit finding B-01,
//! docs/archive/DOCTOR_SYSTEM_FINAL_MULTI_AGENT_AUDIT.md §3): a long-running backend
//! process kept serving traffic for hours while the database was several
//! migrations behind the code it was executing, silently 500ing on every
//! `POST /auth/doctor/register` call. `sqlx::migrate!` only ever runs at
//! process start — nothing previously checked, while serving requests,
//! whether the schema a process is *actually* running against still matches
//! what it was compiled against. `GET /healthz` now performs that check on
//! every call.
//!
//! This module intentionally cannot fix the case where the *source
//! repository* gains new migration files after this binary was already
//! compiled and started — no running process can discover files that did
//! not exist yet when it launched. That case is a development/deployment
//! concern, handled by `scripts/verify_backend_schema.ps1`, not here.

use sqlx::migrate::Migrator;
use sqlx::PgPool;
use std::collections::BTreeSet;

/// The migrator this binary was compiled with — the single source of truth
/// for "which migrations does this process expect to exist." Never hardcode
/// a version number in application logic; derive it from here instead.
///
/// `sqlx::migrate!` re-scans `./migrations` only when this file is actually
/// recompiled; a new migration file added to disk does not by itself force
/// that (hit directly while adding 20261118000001/20261118000002 — a prior
/// `cargo build` left this macro's embedded list stale until this file's own
/// content changed too). If `/healthz` ever reports `binary_latest_migration`
/// behind the newest file on disk after a real `cargo build`, touch this
/// comment to force re-expansion rather than assuming the migration itself
/// is wrong. (Re-touched again for 20261119000001.) (Re-touched again for
/// 20261120000001.) (Re-touched again for 20261121000001.) (Re-touched again
/// for 20261122000001.) (Re-touched again after 20261122000001's own content
/// changed in place — template-render grants added — still before this
/// milestone was ever reported complete, so this is an in-flight edit of an
/// unshipped migration, not a rewrite of history.) (Re-touched again after
/// adding the `hellodoctor_finance_worker` preferred_language grant to the
/// same in-flight 20261122000001 file.) (Re-touched again after adding `id`
/// to that same grant — a column referenced only in a WHERE filter still
/// needs its own column-level GRANT, not only the columns in the SELECT
/// list.) (Re-touched again for 20261124000001 — Milestones 4+5 engagement
/// and Kenyan holiday notifications.) (Re-touched again for 20261124000002
/// — HelloDoctor -> AfyaMkononi user-facing rebrand.) (Re-touched again
/// after fixing 20261124000001's `notifications_type_check` rebuild, which
/// had accidentally dropped Milestone 2's own additions to that constraint
/// — `DROP CONSTRAINT` + `ADD CONSTRAINT` replaces the whole list, so the
/// base must always be the MOST RECENT prior owner's list, never an older
/// one.) (Re-touched again for 20261125000001/20261126000001/20261126000002
/// — Admin Campaigns, Milestones 6B+6C.) (Re-touched again after fixing
/// 20261126000002's down migration: it had hardcoded a restored constraint
/// name, `campaigns_check1`, that collided with a still-present, untouched
/// 6B constraint already auto-assigned that exact name — caught by
/// `migrator.undo()`/`migrator.run()` round-tripping in this project's own
/// migration-backfill regression tests, not assumed.)
// Re-expand for Milestone 6D's additive 20261127000001 migration, including
// the cleanup-only row-lock permission and Doctor-ID collision guard.
// Re-expand for the additive 6E quiz-revision migration, 20261128000001.
// Re-expand for 6F's restricted Patient quiz functions (20261129000001).
// Re-expand for the website Patient legal documents (20261222000025).
// Re-expand for the website Doctor legal documents (20261222000026).
// Re-expand for the Admin levels (20261228000001).
// Re-expand for cancelled bookings, the reader check on questions, reviewed
// name changes and the deletion of Peer Navigators (20261228000002-5).
// Re-expand for what an Admin may do to a peer request (20261228000006-7).
// Re-expand for the files of a missed visit and for old technical rows
// (20261228000008-9).
pub static MIGRATOR: Migrator = sqlx::migrate!("./migrations");

/// How a migration says that the release before it can go on working with the
/// changed database: its file name starts with it, for example
/// `20270101000001_additive_admin_levels.up.sql` (sqlx stores the name with
/// spaces). The rule is in docs/deployment/DIGITALOCEAN_DROPLET_RUNBOOK.md,
/// "Going back to the previous version".
const ADDITIVE: &str = "additive ";

#[derive(Debug, thiserror::Error)]
pub enum StartError {
    #[error(
        "the database holds changes {0:?} that this version does not know and that are not \
         marked as additive. Start the newer version, or restore the backup taken before it."
    )]
    TooNew(Vec<i64>),
    #[error(transparent)]
    Migration(#[from] sqlx::migrate::MigrateError),
    #[error(transparent)]
    Database(#[from] sqlx::Error),
}

/// Of the applied migrations this version does not know, those it must not
/// run with: not marked as additive, or not newer than its own latest (then
/// the histories differ, which is not a step back).
fn not_tolerated(own_latest: i64, unknown: &[(i64, String)]) -> Vec<i64> {
    unknown
        .iter()
        .filter(|(version, name)| *version <= own_latest || !name.starts_with(ADDITIVE))
        .map(|(version, _)| *version)
        .collect()
}

/// Applies this version's migrations at start-up. Going back one release must
/// work: a database that a newer release has only added to is accepted. For
/// anything else this refuses to start, as sqlx does by default. Changed or
/// half-applied migrations are refused by sqlx in both cases.
pub async fn migrate(pool: &PgPool, migrator: &Migrator) -> Result<(), StartError> {
    let known: BTreeSet<i64> = migrator.migrations.iter().map(|m| m.version).collect();
    let own_latest = known.last().copied().unwrap_or(0);
    let tracked: bool = sqlx::query_scalar("SELECT to_regclass('_sqlx_migrations') IS NOT NULL")
        .fetch_one(pool)
        .await?;
    let mut unknown: Vec<(i64, String)> = Vec::new();
    if tracked {
        unknown = sqlx::query_as("SELECT version, description FROM _sqlx_migrations ORDER BY 1")
            .fetch_all(pool)
            .await?;
        unknown.retain(|(version, _)| !known.contains(version));
    }
    let refused = not_tolerated(own_latest, &unknown);
    if !refused.is_empty() {
        return Err(StartError::TooNew(refused));
    }
    if unknown.is_empty() {
        return Ok(migrator.run(pool).await?);
    }
    tracing::warn!(
        newer_changes = unknown.len(),
        "this version is older than the database; the newer changes only add to it"
    );
    let tolerant = Migrator {
        migrations: migrator.migrations.clone(),
        ignore_missing: true,
        locking: migrator.locking,
        no_tx: migrator.no_tx,
    };
    Ok(tolerant.run(pool).await?)
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct MigrationStatus {
    /// True iff every migration this binary's embedded `MIGRATOR` expects is
    /// present (and recorded successful) in the live database.
    pub schema_ready: bool,
    pub binary_latest: i64,
    pub database_latest: Option<i64>,
}

/// Pure comparison — no network/DB access, so it's unit-testable without a
/// live Postgres. `expected` is every version this binary's migrator knows
/// about; `applied` is every version `_sqlx_migrations` records as
/// successfully applied.
///
/// A database that is *ahead* of this binary (has extra, newer versions this
/// binary's migrator has never heard of) is still considered ready **for
/// this binary's own purposes** — that situation means an operator applied
/// newer migrations without yet restarting this older process; the fix is
/// restarting the binary, not this check reporting itself unready when it
/// is, in fact, able to serve every table/column/function it was compiled
/// against. See `scripts/verify_backend_schema.ps1` for the complementary
/// check that *does* flag that situation (`BACKEND_RESTART_REQUIRED`).
pub fn schema_ready(expected: &BTreeSet<i64>, applied: &BTreeSet<i64>) -> bool {
    expected.is_subset(applied)
}

/// Queries the live database and compares it against `migrator`. Requires
/// `SELECT` on `_sqlx_migrations` (granted to `hellodoctor_api` by
/// `migrations/20261019000001_migration_status_grant.up.sql` — that table is
/// otherwise only ever touched by the superuser migrator connection, so this
/// grant did not previously exist).
pub async fn check(pool: &PgPool, migrator: &Migrator) -> Result<MigrationStatus, sqlx::Error> {
    let expected: BTreeSet<i64> = migrator.migrations.iter().map(|m| m.version).collect();
    let binary_latest = *expected.iter().max().unwrap_or(&0);

    let applied_rows: Vec<i64> = sqlx::query_scalar(
        "SELECT version FROM _sqlx_migrations WHERE success = true ORDER BY version",
    )
    .fetch_all(pool)
    .await?;
    let applied: BTreeSet<i64> = applied_rows.into_iter().collect();
    let database_latest = applied.iter().max().copied();

    Ok(MigrationStatus {
        schema_ready: schema_ready(&expected, &applied),
        binary_latest,
        database_latest,
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn ready_when_applied_matches_expected_exactly() {
        let expected: BTreeSet<i64> = [1, 2, 3].into_iter().collect();
        let applied: BTreeSet<i64> = [1, 2, 3].into_iter().collect();
        assert!(schema_ready(&expected, &applied));
    }

    #[test]
    fn not_ready_when_applied_is_missing_a_version_expected_lists() {
        // A gap in the middle, not just an outdated max — the historical
        // incident left some DDL from later files partially applied out of
        // band while `_sqlx_migrations` itself lagged, so checking only the
        // max version would have missed exactly that shape of drift.
        let expected: BTreeSet<i64> = [1, 2, 3].into_iter().collect();
        let applied: BTreeSet<i64> = [1, 3].into_iter().collect();
        assert!(!schema_ready(&expected, &applied));
    }

    #[test]
    fn ready_when_database_is_ahead_of_this_older_binary() {
        let expected: BTreeSet<i64> = [1, 2].into_iter().collect();
        let applied: BTreeSet<i64> = [1, 2, 3, 4].into_iter().collect();
        assert!(schema_ready(&expected, &applied));
    }

    #[test]
    fn only_newer_changes_that_say_they_add_are_tolerated() {
        let change = |version, name: &str| (version, name.to_string());
        assert!(not_tolerated(5, &[]).is_empty());
        let added = not_tolerated(5, &[change(6, "additive admin levels")]);
        assert!(added.is_empty());
        assert_eq!(not_tolerated(5, &[change(6, "drop old column")]), [6]);
        assert_eq!(not_tolerated(5, &[change(6, "not additive really")]), [6]);
        assert_eq!(
            not_tolerated(5, &[change(4, "additive but older")]),
            [4],
            "a gap in the past is another history, not a step back"
        );
    }

    /// What the previous version cannot live with, as far as the text of a
    /// migration shows it. The reviewer checks the rest (runbook, section 9).
    fn breaks_the_previous_version(sql: &str) -> bool {
        let code: Vec<&str> = sql
            .lines()
            .map(|line| line.split("--").next().unwrap_or(""))
            .collect();
        let code = code.join(" ").to_uppercase();
        let code = code.split_whitespace().collect::<Vec<_>>().join(" ");
        let forbidden = [
            "RENAME ",
            "TRUNCATE ",
            "SET NOT NULL",
            "SET DATA TYPE",
            "ADD VALUE",
        ];
        // Pointing a trigger at a wider guard is like replacing a check with a
        // wider one: it is the only thing a migration may replace. That it is
        // wider is for the reviewer, as with the check.
        let replaces = code
            .split("CREATE OR REPLACE ")
            .skip(1)
            .any(|replaced| !replaced.starts_with("TRIGGER "));
        let changes_type = regex::Regex::new(r"ALTER (COLUMN )?\w+ TYPE ").unwrap();
        // Replacing a check with a wider one is the only reason to drop anything.
        let drops = code
            .split("DROP ")
            .skip(1)
            .any(|dropped| !dropped.starts_with("CONSTRAINT "));
        // A new function is closed to everybody before it is opened to one role.
        // On anything older, a REVOKE takes away what the previous version uses.
        let revokes = code.split("REVOKE ").skip(1).any(|revoked| {
            let own = revoked
                .strip_prefix("ALL ON FUNCTION ")
                .and_then(|function| function.split_inclusive(')').next())
                .is_some_and(|function| code.contains(&format!("CREATE FUNCTION {function}")));
            !own
        });
        let needs_a_value = code.split(';').any(|statement| {
            statement
                .split("ADD COLUMN ")
                .skip(1)
                .any(|column| column.contains("NOT NULL") && !column.contains("DEFAULT "))
        });
        drops
            || replaces
            || needs_a_value
            || revokes
            || changes_type.is_match(&code)
            || forbidden.iter().any(|word| code.contains(word))
    }

    #[test]
    fn additive_migrations_leave_the_previous_version_working() {
        for bad in [
            "ALTER TABLE users DROP COLUMN phone;",
            "ALTER TABLE users DROP phone;",
            "drop function f();",
            "ALTER TABLE users ADD COLUMN level TEXT NOT NULL;",
            "ALTER TABLE users ALTER COLUMN level TYPE INT;",
            "ALTER TABLE users ALTER level SET NOT NULL;",
            "ALTER TABLE users RENAME TO people;",
            "REVOKE SELECT ON users FROM api;",
            "REVOKE ALL ON FUNCTION f() FROM PUBLIC;",
            "CREATE FUNCTION f(a int) RETURNS int AS ''; REVOKE ALL ON FUNCTION f() FROM PUBLIC;",
            "CREATE FUNCTION f() RETURNS int AS ''; REVOKE SELECT ON users FROM api;",
            "ALTER TYPE status ADD VALUE 'NEW';",
            "CREATE OR REPLACE FUNCTION f() RETURNS int LANGUAGE sql AS 'SELECT 1';",
            "CREATE OR REPLACE VIEW v AS SELECT 1;",
            "CREATE OR REPLACE TRIGGER t BEFORE UPDATE ON u EXECUTE FUNCTION f(); DROP TRIGGER t ON u;",
        ] {
            assert!(breaks_the_previous_version(bad), "{bad}");
        }
        for good in [
            "ALTER TABLE users ADD COLUMN level TEXT; -- drop it later",
            "ALTER TABLE users ADD COLUMN a INT NOT NULL DEFAULT 0, ADD COLUMN b TEXT;",
            "ALTER TABLE t DROP CONSTRAINT c; ALTER TABLE t ADD CONSTRAINT c CHECK (x > 0);",
            "CREATE TABLE t (id UUID PRIMARY KEY, name TEXT NOT NULL);",
            "CREATE FUNCTION f() RETURNS int AS ''; REVOKE ALL ON FUNCTION f() FROM PUBLIC;",
            "CREATE OR REPLACE TRIGGER t BEFORE UPDATE ON u FOR EACH ROW EXECUTE FUNCTION f();",
        ] {
            assert!(!breaks_the_previous_version(good), "{good}");
        }
        for m in MIGRATOR.iter() {
            if m.migration_type.is_up_migration() && m.description.starts_with(ADDITIVE) {
                assert!(!breaks_the_previous_version(&m.sql), "{}", m.version);
            }
        }
    }

    #[test]
    fn not_ready_on_a_completely_unmigrated_database() {
        let expected: BTreeSet<i64> = [1, 2, 3].into_iter().collect();
        let applied: BTreeSet<i64> = BTreeSet::new();
        assert!(!schema_ready(&expected, &applied));
    }
}
