// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

use crate::domain::ids::UserId;
use crate::domain::models::{AdminLevel, User, UserRole};
use chrono::Utc;
use sqlx::PgExecutor;
use uuid::Uuid;

/// Data-rights erasure/anonymization of the login row: scrubs every
/// personally-identifying column and deactivates the account outright.
/// `hellodoctor_api` has no grant on `users` at all beyond a column-scoped
/// `SELECT` — only `hellodoctor_auth_worker` has `UPDATE`
/// (migration 20261003000001), so every caller must run this against
/// `DbRole::AuthWorker`, never the default `Api` pool.
pub async fn anonymize_and_deactivate<'e, E: PgExecutor<'e>>(
    executor: E,
    id: UserId,
    anonymized_phone: &str,
) -> Result<(), sqlx::Error> {
    sqlx::query(
        "UPDATE users SET phone_number=$2, email=NULL, password_hash=NULL, date_of_birth=NULL, \
         admin_name=NULL, admin_title=NULL, is_active=FALSE, deleted_at=NOW(), updated_at=NOW() WHERE id=$1",
    )
    .bind(id)
    .bind(anonymized_phone)
    .execute(executor)
    .await?;
    Ok(())
}

/// Signing in with the code from an email proves the address on the account.
pub async fn confirm_email<'e, E: PgExecutor<'e>>(
    executor: E,
    id: UserId,
) -> Result<(), sqlx::Error> {
    sqlx::query("UPDATE users SET is_verified=TRUE WHERE id=$1 AND NOT is_verified")
        .bind(id)
        .execute(executor)
        .await?;
    Ok(())
}

/// Stores the date of birth a Doctor or Peer Navigator gave at sign-up. Only
/// `DbRole::AuthWorker` may, in the transaction that creates the account.
/// It is deliberately not a field of [`User`], so nothing that loads an account
/// carries it along; see [`admin_staff_date_of_birth`].
pub async fn set_date_of_birth<'e, E: PgExecutor<'e>>(
    executor: E,
    id: UserId,
    date_of_birth: chrono::NaiveDate,
) -> Result<(), sqlx::Error> {
    sqlx::query("UPDATE users SET date_of_birth = $2 WHERE id = $1")
        .bind(id)
        .bind(date_of_birth)
        .execute(executor)
        .await?;
    Ok(())
}

/// The date of birth of a Doctor or Peer Navigator, for the Admin who opened
/// their record. The database answers nobody else.
pub async fn admin_staff_date_of_birth<'e, E: PgExecutor<'e>>(
    executor: E,
    id: UserId,
) -> Result<Option<chrono::NaiveDate>, sqlx::Error> {
    sqlx::query_scalar("SELECT fn_admin_staff_date_of_birth($1)")
        .bind(id)
        .fetch_one(executor)
        .await
}

pub async fn find_by_phone<'e, E: PgExecutor<'e>>(
    executor: E,
    phone_number: &str,
) -> Result<Option<User>, sqlx::Error> {
    sqlx::query_as::<_, User>(
        "SELECT id, phone_number, email, password_hash, role, preferred_language, is_active, is_verified, created_at, updated_at, deleted_at \
         FROM users WHERE phone_number = $1 AND deleted_at IS NULL",
    )
    .bind(phone_number)
    .fetch_optional(executor)
    .await
}

pub async fn find_by_id<'e, E: PgExecutor<'e>>(
    executor: E,
    id: UserId,
) -> Result<Option<User>, sqlx::Error> {
    sqlx::query_as::<_, User>(
        "SELECT id, phone_number, email, password_hash, role, preferred_language, is_active, is_verified, created_at, updated_at, deleted_at \
         FROM users WHERE id = $1 AND deleted_at IS NULL",
    )
    .bind(id)
    .fetch_optional(executor)
    .await
}

pub async fn find_by_email<'e, E: PgExecutor<'e>>(
    executor: E,
    email: &str,
) -> Result<Option<User>, sqlx::Error> {
    sqlx::query_as::<_, User>(
        "SELECT id, phone_number, email, password_hash, role, preferred_language, is_active, is_verified, created_at, updated_at, deleted_at \
         FROM users WHERE email = $1 AND deleted_at IS NULL",
    )
    .bind(email)
    .fetch_optional(executor)
    .await
}

pub async fn create_patient_user<'e, E: PgExecutor<'e>>(
    executor: E,
    phone_number: &str,
) -> Result<User, sqlx::Error> {
    let now = Utc::now();
    sqlx::query_as::<_, User>(
        "INSERT INTO users (id, phone_number, email, password_hash, role, preferred_language, is_active, is_verified, created_at, updated_at, deleted_at) \
         VALUES ($1, $2, NULL, NULL, $3, 'en', TRUE, TRUE, $4, $4, NULL) \
         RETURNING id, phone_number, email, password_hash, role, preferred_language, is_active, is_verified, created_at, updated_at, deleted_at",
    )
    .bind(Uuid::new_v4())
    .bind(phone_number)
    .bind(UserRole::Patient)
    .bind(now)
    .fetch_one(executor)
    .await
}

pub async fn create_patient_user_with_credentials<'e, E: PgExecutor<'e>>(
    executor: E,
    email: &str,
    phone_number: &str,
    password_hash: &str,
) -> Result<User, sqlx::Error> {
    let now = Utc::now();
    sqlx::query_as::<_, User>(
        "INSERT INTO users (id, phone_number, email, password_hash, role, preferred_language, is_active, is_verified, created_at, updated_at, deleted_at) \
         VALUES ($1, $2, $3, $4, $5, 'en', TRUE, TRUE, $6, $6, NULL) \
         RETURNING id, phone_number, email, password_hash, role, preferred_language, is_active, is_verified, created_at, updated_at, deleted_at",
    )
    .bind(Uuid::new_v4())
    .bind(phone_number)
    .bind(email)
    .bind(password_hash)
    .bind(UserRole::Patient)
    .bind(now)
    .fetch_one(executor)
    .await
}

/// Total active, non-deleted user accounts — the metric `MAX_ACTIVE_USERS`
/// is checked against before admitting a brand-new registration (see
/// patient self-registration and `admin_handlers::create_doctor`). Existing users/sessions are never
/// affected by this count — it only gates new activation.
pub async fn count_active<'e, E: PgExecutor<'e>>(executor: E) -> Result<i64, sqlx::Error> {
    sqlx::query_scalar("SELECT count(*) FROM users WHERE is_active = TRUE AND deleted_at IS NULL")
        .fetch_one(executor)
        .await
}

/// `hellodoctor_api` previously had no write path to `users` at all. This is
/// the narrowest possible one: a single-column, own-row-only UPDATE grant
/// (`migrations/20261122000001_milestone3_localization_preferences`, enforced
/// by both the column-level GRANT and the `users_api_update_own_language`
/// RLS policy — neither alone is sufficient under `FORCE ROW LEVEL
/// SECURITY`). Callers must validate `language` against the allowed locale
/// set themselves; this function trusts its caller the same way every other
/// function in this module does.
/// Only `hellodoctor_auth_worker` has `UPDATE` on `users` (see
/// `anonymize_and_deactivate`'s doc comment) — callers must use
/// `DbRole::AuthWorker`, never the default `Api` pool.
pub async fn update_password_hash<'e, E: PgExecutor<'e>>(
    executor: E,
    id: UserId,
    new_password_hash: &str,
) -> Result<(), sqlx::Error> {
    sqlx::query("UPDATE users SET password_hash = $2, updated_at = NOW() WHERE id = $1")
        .bind(id)
        .bind(new_password_hash)
        .execute(executor)
        .await?;
    Ok(())
}

/// The same password with a newer hash. Only while `old_hash` is still there,
/// so a password changed in the meantime is never undone. `DbRole::AuthWorker`
/// only, like [`update_password_hash`].
pub async fn renew_password_hash<'e, E: PgExecutor<'e>>(
    executor: E,
    id: UserId,
    old_hash: &str,
    new_hash: &str,
) -> Result<(), sqlx::Error> {
    sqlx::query("UPDATE users SET password_hash = $3 WHERE id = $1 AND password_hash = $2")
        .bind(id)
        .bind(old_hash)
        .bind(new_hash)
        .execute(executor)
        .await?;
    Ok(())
}

/// Minimal, `hellodoctor_api`-safe counterpart to `find_by_id`: selects only
/// `email`, never `password_hash` — `hellodoctor_api`'s column-scoped GRANT
/// (migrations/20261026000001_canonical_user_isolation) does not include
/// `password_hash` at all, so a caller running under the ordinary `Api`
/// role (e.g. an admin reviewing a doctor's registration, which needs the
/// doctor's email to notify them of the decision) must use this, never
/// `find_by_id`, or the query fails with "permission denied for table
/// users" regardless of RLS — a column-privilege error, not a row-security
/// one, so it is silent about which column is the actual problem until you
/// already know to look here.
pub async fn find_email_by_id<'e, E: PgExecutor<'e>>(
    executor: E,
    id: UserId,
) -> Result<Option<String>, sqlx::Error> {
    sqlx::query_scalar("SELECT email FROM users WHERE id = $1 AND deleted_at IS NULL")
        .bind(id)
        .fetch_optional(executor)
        .await
}

pub async fn set_preferred_language<'e, E: PgExecutor<'e>>(
    executor: E,
    id: UserId,
    language: &str,
) -> Result<(), sqlx::Error> {
    sqlx::query("UPDATE users SET preferred_language = $2 WHERE id = $1")
        .bind(id)
        .bind(language)
        .execute(executor)
        .await?;
    Ok(())
}

/// Sets what an Admin may do. Only `DbRole::AuthWorker` may, in the
/// transaction that creates the account. Like the date of birth it is not a
/// field of [`User`]: the sign-in check reads it with every request.
pub async fn set_admin_level<'e, E: PgExecutor<'e>>(
    executor: E,
    id: UserId,
    level: AdminLevel,
) -> Result<(), sqlx::Error> {
    sqlx::query("UPDATE users SET admin_level=$2 WHERE id=$1")
        .bind(id)
        .bind(level.as_str())
        .execute(executor)
        .await?;
    Ok(())
}

/// An Admin's name and title, kept unchanged by others until the transaction
/// ends. `None` when the account is not an Admin's.
pub async fn admin_details_for_update<'e, E: PgExecutor<'e>>(
    executor: E,
    id: UserId,
) -> Result<Option<(Option<String>, Option<String>)>, sqlx::Error> {
    sqlx::query_as(
        "SELECT admin_name, admin_title FROM users \
         WHERE id=$1 AND role='ADMIN' AND deleted_at IS NULL FOR UPDATE",
    )
    .bind(id)
    .fetch_optional(executor)
    .await
}

/// Only `DbRole::AuthWorker` may, like every change of an account.
pub async fn set_admin_details<'e, E: PgExecutor<'e>>(
    executor: E,
    id: UserId,
    name: &str,
    title: Option<&str>,
) -> Result<(), sqlx::Error> {
    sqlx::query("UPDATE users SET admin_name=$2, admin_title=$3, updated_at=now() WHERE id=$1")
        .bind(id)
        .bind(name)
        .bind(title)
        .execute(executor)
        .await?;
    Ok(())
}

pub async fn insert_user<'e, E: PgExecutor<'e>>(
    executor: E,
    user: &User,
) -> Result<(), sqlx::Error> {
    sqlx::query(
        "INSERT INTO users (id, phone_number, email, password_hash, role, preferred_language, is_active, is_verified, created_at, updated_at, deleted_at) \
         VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9, $10, $11)",
    )
    .bind(user.id)
    .bind(&user.phone_number)
    .bind(&user.email)
    .bind(&user.password_hash)
    .bind(user.role)
    .bind(&user.preferred_language)
    .bind(user.is_active)
    .bind(user.is_verified)
    .bind(user.created_at)
    .bind(user.updated_at)
    .bind(user.deleted_at)
    .execute(executor)
    .await?;
    Ok(())
}
