// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

use crate::domain::ids::UserId;
use crate::domain::models::IdempotencyRecord;
use crate::error::AppError;
use chrono::{DateTime, Utc};
use sqlx::PgExecutor;
use uuid::Uuid;

/// Hours a recorded answer can be replayed.
pub const TTL_HOURS: i64 = 24;

/// What a request's answer is recorded under: its route, its scoped key and
/// the hash of its body (set by the idempotency middleware).
#[derive(Clone, Debug)]
pub struct RequestKey {
    pub route: String,
    pub key_hash: String,
    pub request_hash: String,
}

/// Records an answer inside the transaction that produced it, so the record
/// exists exactly when the effect committed (bug audit backend 4). A plain
/// INSERT: a second request with the same key waits on the unique index and
/// then fails, which rolls its own effect back.
pub async fn record_in_tx<'e, E: PgExecutor<'e>>(
    executor: E,
    key: &RequestKey,
    user_id: UserId,
    appointment_id: Uuid,
    response_status: i16,
    response_body: &str,
) -> Result<(), sqlx::Error> {
    let now = Utc::now();
    sqlx::query(
        "INSERT INTO idempotency_records (id, key_hash, user_id, route, request_hash, response_status, response_body_ref, response_body, created_at, expires_at) \
         VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9,$10)",
    )
    .bind(Uuid::new_v4())
    .bind(&key.key_hash)
    .bind(user_id)
    .bind(&key.route)
    .bind(&key.request_hash)
    .bind(response_status)
    .bind(appointment_id)
    .bind(response_body)
    .bind(now)
    .bind(now + chrono::Duration::hours(TTL_HOURS))
    .execute(executor)
    .await?;
    Ok(())
}

/// Records which row a create request makes, inside the transaction that
/// makes it. Call it first: a second request with the same key then waits
/// here, before any other effect, and fails once the first one commits.
/// Only the id is kept, never the answer, so no personal text is copied into
/// this table; a repeat reads the row itself (`Idempotency::created`).
pub async fn record_created<'e, E: PgExecutor<'e>>(
    executor: E,
    key: Option<&RequestKey>,
    user_id: UserId,
    created_id: Uuid,
) -> Result<(), AppError> {
    let Some(key) = key else { return Ok(()) };
    record_in_tx(executor, key, user_id, created_id, 201, "")
        .await
        .map_err(|error| {
            if is_key_taken(&error) {
                AppError::Conflict("This was already sent.".into())
            } else {
                error.into()
            }
        })
}

/// `true` when an INSERT failed because the key is already recorded.
pub fn is_key_taken(error: &sqlx::Error) -> bool {
    matches!(error, sqlx::Error::Database(e) if e.constraint() == Some("idx_idempotency_key"))
}

pub async fn find<'e, E: PgExecutor<'e>>(
    executor: E,
    route: &str,
    key_hash: &str,
    user_id: UserId,
) -> Result<Option<IdempotencyRecord>, sqlx::Error> {
    sqlx::query_as::<_, IdempotencyRecord>(
        "SELECT id, key_hash, user_id, route, request_hash, response_status, response_body_ref, response_body, created_at, expires_at \
         FROM idempotency_records WHERE route = $1 AND key_hash = $2 AND user_id = $3 AND expires_at > now()",
    )
    .bind(route)
    .bind(key_hash)
    .bind(user_id)
    .fetch_optional(executor)
    .await
}

#[allow(clippy::too_many_arguments)]
pub async fn insert<'e, E: PgExecutor<'e>>(
    executor: E,
    key_hash: &str,
    user_id: UserId,
    appointment_id: Uuid,
    route: &str,
    request_hash: &str,
    response_status: i16,
    response_body: &str,
    expires_at: DateTime<Utc>,
) -> Result<(), sqlx::Error> {
    sqlx::query(
        "INSERT INTO idempotency_records (id, key_hash, user_id, route, request_hash, response_status, response_body_ref, response_body, created_at, expires_at) \
         VALUES ($1,$2,$9,$3,$4,$5,$10,$6,$7,$8) \
         ON CONFLICT (route, key_hash) DO NOTHING",
    )
    .bind(Uuid::new_v4())
    .bind(key_hash)
    .bind(route)
    .bind(request_hash)
    .bind(response_status)
    .bind(response_body)
    .bind(Utc::now())
    .bind(expires_at)
    .bind(user_id)
    .bind(appointment_id)
    .execute(executor)
    .await?;
    Ok(())
}
